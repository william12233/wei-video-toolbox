import 'package:flutter_test/flutter_test.dart';
import 'package:wei_video_toolbox/core/probe/media_probe.dart';
import 'package:wei_video_toolbox/features/mkv_tracks/mkv_logic.dart';

const identificationJson = '''
{
  "container": {"type": "Matroska", "properties": {"duration": 60000000000}},
  "tracks": [
    {"id": 0, "type": "video", "codec": "AVC/H.264",
     "properties": {"pixel_dimensions": "1920x1080", "default_track": true}},
    {"id": 1, "type": "audio", "codec": "AAC",
     "properties": {"audio_channels": 2, "language": "jpn",
                    "language_ietf": "ja", "default_track": true}},
    {"id": 2, "type": "subtitles", "codec": "SubRip/SRT",
     "properties": {"language": "chi", "language_ietf": "zh-TW",
                    "track_name": "繁中", "forced_track": false}}
  ],
  "attachments": [{"id": 1}],
  "chapters": [{"num_entries": 3}]
}
''';

void main() {
  final info = parseMkvmergeIdentification('in.mkv', identificationJson);

  test('parses identification', () {
    expect(info.isMatroska, isTrue);
    expect(info.durationSeconds, 60);
    expect(info.tracks.length, 3);
    expect(info.tracks[0].type, TrackType.video);
    expect(info.tracks[0].spec, '1920×1080');
    expect(info.tracks[1].language, 'ja');
    expect(info.tracks[2].title, '繁中');
    expect(info.attachmentCount, 1);
    expect(info.hasChapters, isTrue);
  });

  test('tag-only edit can propedit; adding subtitle cannot', () {
    final edits = [for (final t in info.tracks) TrackEdit.fromTrack(t)];
    edits[2].isDefault = true;
    expect(
      canPropedit(
          info: info,
          edits: edits,
          subtitles: const [],
          fonts: const [],
          orderChanged: false),
      isTrue,
    );
    expect(
      canPropedit(
          info: info,
          edits: edits,
          subtitles: [SubtitleInput('a.srt')],
          fonts: const [],
          orderChanged: false),
      isFalse,
    );
    edits[1].include = false;
    expect(
      canPropedit(
          info: info,
          edits: edits,
          subtitles: const [],
          fonts: const [],
          orderChanged: false),
      isFalse,
    );
  });

  test('propedit args only include changed tracks', () {
    final edits = [for (final t in info.tracks) TrackEdit.fromTrack(t)];
    edits[2].language = 'zh-CN';
    edits[2].isForced = true;
    final args = buildPropeditArgs('in.mkv', edits);
    expect(args.first, 'in.mkv');
    expect(args, containsAllInOrder(['--edit', 'track:3']));
    expect(args, contains('language=zh-CN'));
    expect(args, contains('flag-forced=1'));
    expect(args, isNot(contains('track:1')));
  });

  test('mkvmerge args: selection, tags, subtitle, font, order', () {
    final edits = [for (final t in info.tracks) TrackEdit.fromTrack(t)];
    edits[2].include = false;
    final sub = SubtitleInput('new.ass')
      ..language = 'zh-TW'
      ..title = '繁體'
      ..isDefault = true;
    final args = buildMkvmergeArgs(
      inputPath: 'in.mkv',
      outputPath: 'out.mkv',
      edits: edits,
      subtitles: [sub],
      fonts: ['font.ttf'],
    );
    expect(args, containsAllInOrder(['--output', 'out.mkv']));
    expect(args, containsAllInOrder(['--video-tracks', '0']));
    expect(args, containsAllInOrder(['--audio-tracks', '1']));
    expect(args, contains('--no-subtitles'));
    expect(args, contains('1:ja'));
    expect(args, contains('0:zh-TW'));
    expect(args, containsAllInOrder(['--attach-file', 'font.ttf']));
    expect(args, containsAllInOrder(['--track-order', '0:0,0:1,1:0']));
    // Source file comes before the subtitle input.
    expect(args.indexOf('in.mkv'), lessThan(args.indexOf('new.ass')));
  });
}
