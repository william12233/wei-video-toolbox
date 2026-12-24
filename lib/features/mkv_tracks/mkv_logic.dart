/// MKV track editing: mkvmerge identification model, edit
/// model, and command building for mkvmerge (add/remove tracks,
/// writes a new file) and mkvpropedit (tag-only, in place).
/// Pure logic, unit-tested.
library;

import 'dart:convert';

import '../../core/probe/media_probe.dart';

/// One track as identified by `mkvmerge -J`.
class MkvTrack {
  const MkvTrack({
    required this.id,
    required this.type,
    required this.codec,
    this.language,
    this.title,
    this.isDefault = false,
    this.isForced = false,
    this.spec = '',
  });

  /// mkvmerge track ID (used in --track-order and selectors).
  final int id;
  final TrackType type;
  final String codec;
  final String? language;
  final String? title;
  final bool isDefault;
  final bool isForced;

  /// Short human spec built from identification properties.
  final String spec;
}

class MkvIdentification {
  const MkvIdentification({
    required this.path,
    required this.tracks,
    required this.isMatroska,
    this.durationSeconds,
    this.attachmentCount = 0,
    this.hasChapters = false,
  });

  final String path;
  final List<MkvTrack> tracks;
  final bool isMatroska;
  final double? durationSeconds;
  final int attachmentCount;
  final bool hasChapters;
}

TrackType _mkvType(String? type) => switch (type) {
  'video' => TrackType.video,
  'audio' => TrackType.audio,
  'subtitles' => TrackType.subtitle,
  _ => TrackType.unknown,
};

/// Parse `mkvmerge -J <file>` JSON. Pure function for tests.
MkvIdentification parseMkvmergeIdentification(String path, String jsonText) {
  final decoded = jsonDecode(jsonText) as Map<String, Object?>;
  final container = (decoded['container'] as Map<String, Object?>?) ?? const {};
  final containerProps =
      (container['properties'] as Map<String, Object?>?) ?? const {};
  final tracks = <MkvTrack>[];
  for (final raw in (decoded['tracks'] as List<Object?>? ?? const [])) {
    final t = raw as Map<String, Object?>;
    final props = (t['properties'] as Map<String, Object?>?) ?? const {};
    final type = _mkvType(t['type'] as String?);
    final specParts = <String>[];
    final dims = props['pixel_dimensions'] as String?;
    if (dims != null) specParts.add(dims.replaceAll('x', '×'));
    final channels = props['audio_channels'];
    if (channels != null) specParts.add('${channels}ch');
    tracks.add(
      MkvTrack(
        id: (t['id'] as num?)?.toInt() ?? tracks.length,
        type: type,
        codec: (t['codec'] as String?) ?? 'unknown',
        language:
            (props['language_ietf'] as String?) ??
            (props['language'] as String?),
        title: props['track_name'] as String?,
        isDefault: props['default_track'] == true,
        isForced: props['forced_track'] == true,
        spec: specParts.join(' · '),
      ),
    );
  }
  final durationNs = containerProps['duration'];
  return MkvIdentification(
    path: path,
    tracks: tracks,
    isMatroska: container['type'] == 'Matroska',
    durationSeconds: durationNs is num ? durationNs / 1e9 : null,
    attachmentCount:
        (decoded['attachments'] as List<Object?>? ?? const []).length,
    hasChapters: (decoded['chapters'] as List<Object?>? ?? const []).isNotEmpty,
  );
}

/// Editable state for one existing track.
class TrackEdit {
  TrackEdit.fromTrack(this.source)
    : include = true,
      language = source.language ?? 'und',
      title = source.title ?? '',
      isDefault = source.isDefault,
      isForced = source.isForced;

  final MkvTrack source;
  bool include;
  String language;
  String title;
  bool isDefault;
  bool isForced;

  bool get tagsChanged =>
      language != (source.language ?? 'und') ||
      title != (source.title ?? '') ||
      isDefault != source.isDefault ||
      isForced != source.isForced;
}

/// An external subtitle file to mux in.
class SubtitleInput {
  SubtitleInput(this.path)
    : language = 'und',
      title = '',
      isDefault = false,
      isForced = false;

  final String path;
  String language;
  String title;
  bool isDefault;
  bool isForced;
}

/// Common subtitle/audio languages: BCP-47 code written into
/// the file, display name localized in the UI by code.
const commonLanguages = <String>[
  'und',
  'zh-TW',
  'zh-CN',
  'ja',
  'en',
  'ko',
  'yue',
  'fr',
  'de',
  'es',
  'pt',
  'ru',
  'it',
  'th',
  'vi',
  'id',
  'ms',
  'hi',
  'ar',
];

/// Whether the edit can be done in place with mkvpropedit:
/// Matroska source, no track added/removed/reordered, no
/// external subtitles or font attachments.
bool canPropedit({
  required MkvIdentification info,
  required List<TrackEdit> edits,
  required List<SubtitleInput> subtitles,
  required List<String> fonts,
  required bool orderChanged,
}) {
  return info.isMatroska &&
      subtitles.isEmpty &&
      fonts.isEmpty &&
      !orderChanged &&
      edits.every((e) => e.include);
}

bool anyTagChange(List<TrackEdit> edits) => edits.any((e) => e.tagsChanged);

/// mkvpropedit arguments for tag-only edits. Track selectors
/// use the 1-based position among all tracks (`track:n`), which
/// matches the order mkvmerge identification lists them.
List<String> buildPropeditArgs(String path, List<TrackEdit> edits) {
  final args = <String>[path];
  for (var i = 0; i < edits.length; i++) {
    final edit = edits[i];
    if (!edit.tagsChanged) continue;
    args.addAll(['--edit', 'track:${i + 1}']);
    args.addAll(['--set', 'language=${edit.language}']);
    if (edit.title.isEmpty) {
      args.addAll(['--delete', 'name']);
    } else {
      args.addAll(['--set', 'name=${edit.title}']);
    }
    args.addAll(['--set', 'flag-default=${edit.isDefault ? 1 : 0}']);
    args.addAll(['--set', 'flag-forced=${edit.isForced ? 1 : 0}']);
  }
  return args;
}

/// mkvmerge arguments writing a new file. Existing tracks keep
/// the user-chosen order; external subtitles append after them.
List<String> buildMkvmergeArgs({
  required String inputPath,
  required String outputPath,
  required List<TrackEdit> edits,
  required List<SubtitleInput> subtitles,
  required List<String> fonts,
}) {
  final args = <String>['--output', outputPath];

  // Track selection per type for the source file.
  String idsOf(TrackType type) => edits
      .where((e) => e.include && e.source.type == type)
      .map((e) => '${e.source.id}')
      .join(',');
  final video = idsOf(TrackType.video);
  final audio = idsOf(TrackType.audio);
  final subs = idsOf(TrackType.subtitle);
  args.addAll(video.isEmpty ? ['--no-video'] : ['--video-tracks', video]);
  args.addAll(audio.isEmpty ? ['--no-audio'] : ['--audio-tracks', audio]);
  args.addAll(subs.isEmpty ? ['--no-subtitles'] : ['--subtitle-tracks', subs]);

  // Per-track tags for kept source tracks.
  for (final edit in edits.where((e) => e.include)) {
    final id = edit.source.id;
    args.addAll(['--language', '$id:${edit.language}']);
    args.addAll(['--track-name', '$id:${edit.title}']);
    args.addAll([
      '--default-track-flag',
      '$id:${edit.isDefault ? 'yes' : 'no'}',
    ]);
    args.addAll([
      '--forced-display-flag',
      '$id:${edit.isForced ? 'yes' : 'no'}',
    ]);
  }
  args.add(inputPath);

  // External subtitles: each is its own input file, track 0.
  for (final sub in subtitles) {
    args.addAll(['--language', '0:${sub.language}']);
    args.addAll(['--track-name', '0:${sub.title}']);
    args.addAll(['--default-track-flag', '0:${sub.isDefault ? 'yes' : 'no'}']);
    args.addAll(['--forced-display-flag', '0:${sub.isForced ? 'yes' : 'no'}']);
    args.addAll(['--sub-charset', '0:UTF-8']);
    args.add(sub.path);
  }

  // Font attachments (for ASS rendering).
  for (final font in fonts) {
    args.addAll(['--attach-file', font]);
  }

  // Track order: source tracks in edit order, then subtitles.
  // File IDs: source = 0, subtitles = 1..n in input order.
  final order = <String>[
    for (final edit in edits.where((e) => e.include)) '0:${edit.source.id}',
    for (var i = 0; i < subtitles.length; i++) '${i + 1}:0',
  ];
  if (order.isNotEmpty) {
    args.addAll(['--track-order', order.join(',')]);
  }
  return args;
}
