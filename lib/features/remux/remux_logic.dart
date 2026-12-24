/// Lossless container remux: compatibility rules and ffmpeg
/// command building. Pure logic, unit-tested.
///
/// A track that fits the target container is always stream
/// copied. A track that does not fit is never silently dropped
/// or converted: the UI lists it and the user chooses drop or
/// convert (lossy, labelled as such). Some tracks (image
/// subtitles into MP4, attachments outside MKV) cannot be
/// converted at all and can only be dropped.
library;

import '../../core/probe/media_probe.dart';

enum MediaContainer {
  mp4('mp4'),
  mkv('mkv'),
  mov('mov'),
  webm('webm'),
  ts('ts'),
  m2ts('m2ts'),
  avi('avi');

  const MediaContainer(this.extension);
  final String extension;
  String get label => extension.toUpperCase();
}

enum TrackAction { copy, drop, convert, undecided }

class TrackPlan {
  TrackPlan(this.track, {this.action = TrackAction.copy, this.convertCodec});
  final MediaTrack track;
  TrackAction action;

  /// Encoder to use when [action] is convert.
  final String? convertCodec;

  bool get fits => convertCodec == null && action != TrackAction.drop;
}

const _imageSubtitles = {
  'hdmv_pgs_subtitle',
  'dvd_subtitle',
  'dvb_subtitle',
  'xsub',
  'pgssub'
};
const _textSubtitles = {
  'subrip',
  'ass',
  'ssa',
  'webvtt',
  'mov_text',
  'text',
  'srt',
};

bool _isImageSubtitle(String codec) => _imageSubtitles.contains(codec);
bool _isTextSubtitle(String codec) => _textSubtitles.contains(codec);

/// Codecs that stream-copy cleanly into each container.
/// MKV accepts (almost) everything.
const Map<MediaContainer, Map<TrackType, Set<String>>> _copyable = {
  MediaContainer.mp4: {
    TrackType.video: {'h264', 'hevc', 'av1', 'mpeg4', 'vp9', 'mjpeg'},
    TrackType.audio: {'aac', 'mp3', 'ac3', 'eac3', 'alac'},
    TrackType.subtitle: {'mov_text'},
  },
  MediaContainer.mov: {
    TrackType.video: {
      'h264',
      'hevc',
      'av1',
      'mpeg4',
      'mjpeg',
      'prores',
      'dnxhd'
    },
    TrackType.audio: {
      'aac',
      'mp3',
      'ac3',
      'eac3',
      'alac',
      'flac',
      'pcm_s16le',
      'pcm_s24le',
      'pcm_s32le',
      'pcm_f32le'
    },
    TrackType.subtitle: {'mov_text'},
  },
  MediaContainer.webm: {
    TrackType.video: {'vp8', 'vp9', 'av1'},
    TrackType.audio: {'opus', 'vorbis'},
    TrackType.subtitle: {'webvtt'},
  },
  MediaContainer.ts: {
    TrackType.video: {'h264', 'hevc', 'mpeg2video', 'mpeg1video', 'vc1'},
    TrackType.audio: {'aac', 'mp3', 'ac3', 'eac3', 'dts', 'mp2'},
    TrackType.subtitle: {'dvb_subtitle'},
  },
  MediaContainer.m2ts: {
    TrackType.video: {'h264', 'hevc', 'mpeg2video', 'vc1'},
    TrackType.audio: {
      'aac',
      'ac3',
      'eac3',
      'dts',
      'truehd',
      'pcm_s16le',
      'pcm_s24le'
    },
    TrackType.subtitle: {'hdmv_pgs_subtitle'},
  },
  MediaContainer.avi: {
    TrackType.video: {'h264', 'mpeg4', 'mjpeg', 'mpeg2video', 'msmpeg4v3'},
    TrackType.audio: {'mp3', 'ac3', 'aac', 'pcm_s16le'},
    TrackType.subtitle: <String>{},
  },
};

/// Encoder used when the user chooses to convert a track that
/// does not fit, or null when conversion is not possible.
String? convertCodecFor(MediaContainer target, MediaTrack track) {
  switch (track.type) {
    case TrackType.video:
      return switch (target) {
        MediaContainer.webm => 'libvpx-vp9',
        MediaContainer.avi => 'mpeg4',
        _ => 'libx264',
      };
    case TrackType.audio:
      return switch (target) {
        MediaContainer.webm => 'libopus',
        MediaContainer.avi => 'libmp3lame',
        MediaContainer.ts || MediaContainer.m2ts => 'ac3',
        _ => 'aac',
      };
    case TrackType.subtitle:
      if (_isImageSubtitle(track.codec)) return null;
      if (!_isTextSubtitle(track.codec)) return null;
      return switch (target) {
        MediaContainer.mp4 || MediaContainer.mov => 'mov_text',
        MediaContainer.webm => 'webvtt',
        MediaContainer.mkv => 'srt',
        MediaContainer.ts => 'dvb_subtitle',
        _ => null, // avi / m2ts: no text subtitle support
      };
    case TrackType.attachment:
    case TrackType.data:
    case TrackType.unknown:
      return null;
  }
}

bool trackFits(MediaContainer target, MediaTrack track) {
  if (target == MediaContainer.mkv) {
    return track.type != TrackType.data && track.type != TrackType.unknown;
  }
  final allowed = _copyable[target]?[track.type];
  if (allowed == null) return false;
  return allowed.contains(track.codec);
}

/// Initial plan for one file: fitting tracks copy; non-fitting
/// tracks start undecided so the user must choose (the UI offers
/// bulk drop / bulk convert). Attachments/data outside MKV can
/// only be dropped, so they start as drop but are still listed.
List<TrackPlan> planRemux(MediaContainer target, MediaInfo info) {
  return [
    for (final track in info.tracks)
      if (trackFits(target, track))
        TrackPlan(track)
      else
        TrackPlan(
          track,
          action: convertCodecFor(target, track) == null
              ? TrackAction.drop
              : TrackAction.undecided,
          convertCodec: convertCodecFor(target, track),
        ),
  ];
}

bool planReady(List<TrackPlan> plans) =>
    plans.every((p) => p.action != TrackAction.undecided) &&
    plans.any(
        (p) => p.action == TrackAction.copy || p.action == TrackAction.convert);

bool planNeedsEncode(List<TrackPlan> plans) =>
    plans.any((p) => p.action == TrackAction.convert);

/// Build the ffmpeg argument list. [outputPath] is the temp
/// file; progress goes to stdout via `-progress pipe:1`.
List<String> buildRemuxArgs({
  required String inputPath,
  required String outputPath,
  required MediaContainer target,
  required List<TrackPlan> plans,
}) {
  final kept = plans
      .where((p) =>
          p.action == TrackAction.copy || p.action == TrackAction.convert)
      .toList();
  final args = <String>[
    '-hide_banner',
    '-nostdin',
    '-y',
    '-i',
    inputPath,
  ];
  for (final plan in kept) {
    args.addAll(['-map', '0:${plan.track.index}']);
  }
  args.addAll(['-c', 'copy']);
  // Per-stream codec overrides for converted tracks. Output
  // stream specifiers count within each type.
  final counters = <TrackType, int>{};
  for (final plan in kept) {
    final n = counters[plan.track.type] ?? 0;
    counters[plan.track.type] = n + 1;
    if (plan.action != TrackAction.convert) continue;
    final kind = switch (plan.track.type) {
      TrackType.video => 'v',
      TrackType.audio => 'a',
      TrackType.subtitle => 's',
      _ => null,
    };
    if (kind == null) continue;
    args.addAll(['-c:$kind:$n', plan.convertCodec!]);
    if (plan.convertCodec == 'libx264') {
      args.addAll(['-preset', 'medium', '-crf', '18']);
    }
    if (plan.convertCodec == 'aac') {
      args.addAll(['-b:a:$n', '192k']);
    }
  }
  // HEVC in MP4/MOV needs the hvc1 tag for player compatibility.
  if ((target == MediaContainer.mp4 || target == MediaContainer.mov) &&
      kept.any(
          (p) => p.track.type == TrackType.video && p.track.codec == 'hevc')) {
    args.addAll(['-tag:v', 'hvc1']);
  }
  if (target == MediaContainer.mp4 || target == MediaContainer.mov) {
    args.addAll(['-movflags', '+faststart']);
  }
  if (target == MediaContainer.ts || target == MediaContainer.m2ts) {
    args.addAll(['-f', 'mpegts']);
  }
  args.addAll(['-progress', 'pipe:1', '-nostats', outputPath]);
  return args;
}
