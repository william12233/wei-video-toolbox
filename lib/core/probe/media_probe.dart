/// Media probing via ffprobe: the model every tool shares.
/// Displayed specs always come from here (real probed values,
/// never guessed or hard-coded).
library;

import 'dart:convert';
import 'dart:io';

import '../engine/engine_locator.dart';
import '../engine/process_runner.dart';

enum TrackType { video, audio, subtitle, attachment, data, unknown }

TrackType trackTypeOf(String? codecType) => switch (codecType) {
  'video' => TrackType.video,
  'audio' => TrackType.audio,
  'subtitle' => TrackType.subtitle,
  'attachment' => TrackType.attachment,
  'data' => TrackType.data,
  _ => TrackType.unknown,
};

class MediaTrack {
  const MediaTrack({
    required this.index,
    required this.type,
    required this.codec,
    this.width,
    this.height,
    this.fps,
    this.channels,
    this.sampleRate,
    this.language,
    this.title,
    this.isDefault = false,
    this.isForced = false,
    this.bitRate,
  });

  /// Stream index inside the source file (ffprobe `index`).
  final int index;
  final TrackType type;
  final String codec;
  final int? width;
  final int? height;
  final double? fps;
  final int? channels;
  final int? sampleRate;
  final String? language;
  final String? title;
  final bool isDefault;
  final bool isForced;
  final int? bitRate;

  /// Short human spec, e.g. `1920×1080 · h264 · 23.98fps`.
  String get spec {
    final parts = <String>[];
    if (width != null && height != null) parts.add('$width×$height');
    parts.add(codec);
    if (fps != null && fps! > 0) {
      parts.add('${fps!.toStringAsFixed(fps! % 1 == 0 ? 0 : 2)}fps');
    }
    if (channels != null) parts.add('${channels}ch');
    if (language != null && language!.isNotEmpty) parts.add(language!);
    return parts.join(' · ');
  }
}

class MediaInfo {
  const MediaInfo({
    required this.path,
    required this.tracks,
    this.formatName,
    this.durationSeconds,
    this.sizeBytes,
    this.bitRate,
  });

  final String path;
  final List<MediaTrack> tracks;
  final String? formatName;
  final double? durationSeconds;
  final int? sizeBytes;
  final int? bitRate;

  String get fileName => path.split(Platform.pathSeparator).last;
  String get extension {
    final name = fileName;
    final dot = name.lastIndexOf('.');
    return dot < 0 ? '' : name.substring(dot + 1).toLowerCase();
  }

  List<MediaTrack> ofType(TrackType type) =>
      tracks.where((t) => t.type == type).toList();

  MediaTrack? get firstVideo {
    final videos = ofType(TrackType.video);
    return videos.isEmpty ? null : videos.first;
  }
}

double? _parseFps(String? rate) {
  if (rate == null) return null;
  final parts = rate.split('/');
  if (parts.length == 2) {
    final num = double.tryParse(parts[0]);
    final den = double.tryParse(parts[1]);
    if (num != null && den != null && den != 0) return num / den;
    return null;
  }
  return double.tryParse(rate);
}

/// Parse ffprobe `-show_streams -show_format -of json` output.
/// Pure function for unit tests.
MediaInfo parseFfprobeJson(String path, String jsonText) {
  final decoded = jsonDecode(jsonText) as Map<String, Object?>;
  final streams = (decoded['streams'] as List<Object?>? ?? const []);
  final tracks = <MediaTrack>[];
  for (final raw in streams) {
    final s = raw as Map<String, Object?>;
    final tags = (s['tags'] as Map<String, Object?>?) ?? const {};
    final disposition = (s['disposition'] as Map<String, Object?>?) ?? const {};
    tracks.add(
      MediaTrack(
        index: (s['index'] as num?)?.toInt() ?? tracks.length,
        type: trackTypeOf(s['codec_type'] as String?),
        codec: (s['codec_name'] as String?) ?? 'unknown',
        width: (s['width'] as num?)?.toInt(),
        height: (s['height'] as num?)?.toInt(),
        fps:
            _parseFps(s['avg_frame_rate'] as String?) ??
            _parseFps(s['r_frame_rate'] as String?),
        channels: (s['channels'] as num?)?.toInt(),
        sampleRate: int.tryParse('${s['sample_rate'] ?? ''}'),
        language: tags['language'] as String?,
        title: tags['title'] as String?,
        isDefault: disposition['default'] == 1,
        isForced: disposition['forced'] == 1,
        bitRate: int.tryParse('${s['bit_rate'] ?? ''}'),
      ),
    );
  }
  final format = (decoded['format'] as Map<String, Object?>?) ?? const {};
  return MediaInfo(
    path: path,
    tracks: tracks,
    formatName: format['format_name'] as String?,
    durationSeconds: double.tryParse('${format['duration'] ?? ''}'),
    sizeBytes: int.tryParse('${format['size'] ?? ''}'),
    bitRate: int.tryParse('${format['bit_rate'] ?? ''}'),
  );
}

class MediaProbe {
  MediaProbe._();

  static Future<MediaInfo> probe(String path) async {
    final exe = EngineLocator.locate(Engine.ffprobe);
    if (exe == null) {
      throw EngineException(EngineError.engineMissing, '', 'ffprobe');
    }
    final result = await ProcessRunner.run(exe, [
      '-hide_banner',
      '-v',
      'error',
      '-show_streams',
      '-show_format',
      '-of',
      'json',
      path,
    ]);
    final info = parseFfprobeJson(path, result.stdout);
    if (info.tracks.isEmpty) {
      throw EngineException(EngineError.fileDamaged, result.stderr, path);
    }
    return info;
  }
}
