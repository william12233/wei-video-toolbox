/// Lossless cut: segment model, keyframe alignment, and ffmpeg
/// command building. Pure logic, unit-tested.
///
/// Honest cut points: stream copy can only start a segment on a
/// keyframe, so the requested in-point aligns DOWN to the
/// previous keyframe and the out-point aligns UP to the next
/// keyframe. The UI always shows these actual cut times; it
/// never pretends frame accuracy. Export uses input seeking to
/// just before the actual start plus the segment muxer, which
/// splits exactly on keyframes (verified frame-for-frame
/// against the source; plain `-ss … -c copy` either keeps an
/// extra GOP before the start or drops the start GOP).
library;

import '../../core/probe/keyframe_probe.dart' show KeyframeCollector;
import '../../core/probe/media_probe.dart';

/// One requested segment of the source video.
class CutSegment {
  CutSegment({
    required this.id,
    required this.requestedStart,
    required this.requestedEnd,
    this.name = '',
  });

  final String id;

  /// What the user picked on the timeline (seconds).
  double requestedStart;
  double requestedEnd;

  /// Optional user name; used in the output file name.
  String name;

  double get requestedDuration => requestedEnd - requestedStart;
}

/// A segment with its actual (keyframe-aligned) cut times.
class AlignedSegment {
  const AlignedSegment({
    required this.segment,
    required this.actualStart,
    required this.actualEnd,
  });

  final CutSegment segment;
  final double actualStart;
  final double actualEnd;

  double get actualDuration => actualEnd - actualStart;

  /// How much earlier than requested the segment really starts.
  double get startShift => segment.requestedStart - actualStart;

  /// How much later than requested the segment really ends.
  double get endShift => actualEnd - segment.requestedEnd;
}

const double _eps = 0.001;

/// Largest keyframe time <= [t] (the actual start for a
/// requested in-point). Falls back to the first keyframe when
/// [t] is before it, and to 0 when there are no keyframes.
double alignStartToKeyframe(double t, List<double> keyframes) {
  if (keyframes.isEmpty) return 0;
  var best = keyframes.first;
  for (final kf in keyframes) {
    if (kf <= t + _eps) {
      best = kf;
    } else {
      break;
    }
  }
  return best;
}

/// Smallest keyframe time >= [t] (the actual end for a
/// requested out-point: the segment includes everything up to
/// that keyframe). Falls back to [duration] past the last
/// keyframe.
double alignEndToKeyframe(
  double t,
  List<double> keyframes,
  double duration,
) {
  for (final kf in keyframes) {
    if (kf >= t - _eps) return kf;
  }
  return duration;
}

AlignedSegment alignSegment(
  CutSegment segment,
  List<double> keyframes,
  double duration,
) {
  final start = alignStartToKeyframe(segment.requestedStart, keyframes);
  var end = alignEndToKeyframe(segment.requestedEnd, keyframes, duration);
  if (end <= start) end = duration > start ? duration : start;
  return AlignedSegment(segment: segment, actualStart: start, actualEnd: end);
}

/// Parse ffprobe packet CSV lines (`pts_time,flags`) keeping
/// only keyframe times, sorted and de-duplicated. Pure function
/// for unit tests; the streaming probe feeds it line by line
/// via [KeyframeCollector] instead.
List<double> parseKeyframeCsv(Iterable<String> lines) {
  final collector = KeyframeCollector();
  for (final line in lines) {
    collector.addLine(line);
  }
  return collector.finish();
}

/// Containers a cut can be written to directly (same as the
/// source by default). Anything else falls back to MKV.
const cutContainers = {'mkv', 'mp4', 'mov', 'webm', 'ts', 'm2ts', 'avi', 'm4v'};

String cutContainerFor(String sourceExtension) {
  final ext = sourceExtension.toLowerCase();
  if (ext == 'm4v') return 'mp4';
  return cutContainers.contains(ext) ? ext : 'mkv';
}

/// Make a user segment name safe for a Windows file name.
String sanitizeSegmentName(String name) {
  final cleaned = name
      .replaceAll(RegExp(r'[<>:"/\\|?*\x00-\x1f]'), '_')
      .replaceAll(RegExp(r'\s+'), ' ')
      .trim()
      .replaceAll(RegExp(r'[. ]+$'), '');
  return cleaned.length > 60 ? cleaned.substring(0, 60).trim() : cleaned;
}

/// Output base name (no extension) for one segment file.
String segmentOutputBase(String sourceBase, AlignedSegment aligned, int index) {
  final name = sanitizeSegmentName(aligned.segment.name);
  if (name.isNotEmpty) return '${sourceBase}_$name';
  return '${sourceBase}_cut${(index + 1).toString().padLeft(2, '0')}';
}

String mergedOutputBase(String sourceBase) => '${sourceBase}_merged';

/// How far before the actual start the export seek lands. The
/// segment muxer then splits exactly on the actual-start
/// keyframe regardless of where the container seek landed.
double cutSeekMargin(double actualStart) =>
    actualStart < 30 ? actualStart : 30.0;

/// Which segment file the muxer writes the wanted part to
/// (0 when the segment starts at the very beginning).
int cutWantedSegmentIndex(AlignedSegment aligned) =>
    aligned.actualStart <= _eps ? 0 : 1;

/// Build the ffmpeg args that cut [aligned] out of [inputPath]
/// into segment files matching [patternPath] (must contain
/// `%03d`). The wanted part is segment
/// [cutWantedSegmentIndex]; neighbours are discarded by the
/// caller. [info] decides which streams are mapped (video /
/// audio / subtitle always; attachments only into MKV).
List<String> buildCutSegmentArgs({
  required String inputPath,
  required String patternPath,
  required String container,
  required MediaInfo info,
  required AlignedSegment aligned,
  required double sourceDuration,
}) {
  final margin = cutSeekMargin(aligned.actualStart);
  final seekTarget = aligned.actualStart - margin;
  final splitTimes = <double>[];
  if (aligned.actualStart > _eps) splitTimes.add(margin);
  final endIsFileEnd = aligned.actualEnd >= sourceDuration - 0.05;
  if (!endIsFileEnd) splitTimes.add(margin + aligned.actualDuration);
  final args = <String>[
    '-hide_banner',
    '-nostdin',
    '-y',
    if (seekTarget > 0) ...['-ss', seekTarget.toStringAsFixed(3)],
    '-i',
    inputPath,
    // Stop reading shortly after the wanted part ends.
    '-t',
    (margin + aligned.actualDuration + 1).toStringAsFixed(3),
  ];
  for (final track in info.tracks) {
    final keep = track.type == TrackType.video ||
        track.type == TrackType.audio ||
        track.type == TrackType.subtitle ||
        (track.type == TrackType.attachment && container == 'mkv');
    if (keep) args.addAll(['-map', '0:${track.index}']);
  }
  args.addAll(['-c', 'copy', '-map_chapters', '-1']);
  if ((container == 'mp4' || container == 'mov') &&
      info.tracks.any(
        (t) => t.type == TrackType.video && t.codec == 'hevc',
      )) {
    args.addAll(['-tag:v', 'hvc1']);
  }
  args.addAll([
    '-f',
    'segment',
    '-segment_format',
    container == 'ts' || container == 'm2ts' ? 'mpegts' : container,
    if (splitTimes.isNotEmpty) ...[
      '-segment_times',
      splitTimes.map((t) => t.toStringAsFixed(3)).join(','),
    ],
    '-reset_timestamps',
    '1',
    '-progress',
    'pipe:1',
    '-nostats',
    patternPath,
  ]);
  return args;
}

/// Total seconds the cut command reads (for progress mapping).
double cutReadSeconds(AlignedSegment aligned) =>
    cutSeekMargin(aligned.actualStart) + aligned.actualDuration + 1;

/// Second pass for MP4/MOV: move the moov atom to the front.
/// Stream copy, so still lossless.
List<String> buildFaststartArgs({
  required String inputPath,
  required String outputPath,
  required MediaInfo info,
}) {
  return [
    '-hide_banner',
    '-nostdin',
    '-y',
    '-i',
    inputPath,
    '-map',
    '0',
    '-c',
    'copy',
    '-map_chapters',
    '-1',
    if (info.tracks.any(
      (t) => t.type == TrackType.video && t.codec == 'hevc',
    )) ...['-tag:v', 'hvc1'],
    '-movflags',
    '+faststart',
    '-progress',
    'pipe:1',
    '-nostats',
    outputPath,
  ];
}

/// Concat-demuxer merge of already-cut segment files.
List<String> buildConcatArgs({
  required String listPath,
  required String outputPath,
  required String container,
  required MediaInfo info,
}) {
  return [
    '-hide_banner',
    '-nostdin',
    '-y',
    '-f',
    'concat',
    '-safe',
    '0',
    '-i',
    listPath,
    '-map',
    '0',
    '-c',
    'copy',
    '-map_chapters',
    '-1',
    if ((container == 'mp4' || container == 'mov') &&
        info.tracks.any(
          (t) => t.type == TrackType.video && t.codec == 'hevc',
        )) ...['-tag:v', 'hvc1'],
    if (container == 'mp4' || container == 'mov') ...[
      '-movflags',
      '+faststart'
    ],
    if (container == 'ts' || container == 'm2ts') ...['-f', 'mpegts'],
    '-progress',
    'pipe:1',
    '-nostats',
    outputPath,
  ];
}

/// Stream signature used to decide whether segment files can be
/// concat-merged with stream copy.
String streamSignature(MediaInfo info) {
  final parts = <String>[];
  for (final t in info.tracks) {
    if (t.type == TrackType.data || t.type == TrackType.unknown) continue;
    parts.add(
      '${t.type.name}:${t.codec}:${t.width ?? 0}x${t.height ?? 0}'
      ':${t.channels ?? 0}:${t.sampleRate ?? 0}',
    );
  }
  return parts.join('|');
}

/// True when every segment file has identical stream parameters
/// (segments cut from one source normally do; verified anyway
/// before merging, never forced).
bool mergeCompatible(List<MediaInfo> segmentInfos) {
  if (segmentInfos.length < 2) return true;
  final first = streamSignature(segmentInfos.first);
  return segmentInfos.every((info) => streamSignature(info) == first);
}

/// Expected output duration check with an honest tolerance
/// (audio priming / container rounding shift things slightly).
bool durationMatches(double? actual, double expected, {int segments = 1}) {
  if (actual == null || actual <= 0) return false;
  final tolerance = 1.5 + 0.5 * (segments - 1);
  return (actual - expected).abs() <= tolerance;
}

/// Format seconds as `m:ss.mmm` / `h:mm:ss.mmm` for cut points.
String formatCutTime(double seconds) {
  if (seconds.isNaN || seconds < 0) seconds = 0;
  final totalMs = (seconds * 1000).round();
  final ms = totalMs % 1000;
  final s = (totalMs ~/ 1000) % 60;
  final m = (totalMs ~/ 60000) % 60;
  final h = totalMs ~/ 3600000;
  final mm = h > 0 ? m.toString().padLeft(2, '0') : '$m';
  return '${h > 0 ? '$h:' : ''}$mm:${s.toString().padLeft(2, '0')}'
      '.${ms.toString().padLeft(3, '0')}';
}
