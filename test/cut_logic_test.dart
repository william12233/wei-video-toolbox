import 'package:flutter_test/flutter_test.dart';
import 'package:wei_video_toolbox/core/probe/media_probe.dart';
import 'package:wei_video_toolbox/features/lossless_cut/cut_logic.dart';
import 'package:wei_video_toolbox/features/lossless_cut/thumbnail_strip.dart';

MediaInfo _info({
  String ext = 'mkv',
  List<MediaTrack> tracks = const [
    MediaTrack(
      index: 0,
      type: TrackType.video,
      codec: 'h264',
      width: 1920,
      height: 1080,
      fps: 24,
    ),
    MediaTrack(
      index: 1,
      type: TrackType.audio,
      codec: 'aac',
      channels: 2,
      sampleRate: 48000,
    ),
    MediaTrack(index: 2, type: TrackType.subtitle, codec: 'ass'),
  ],
}) {
  return MediaInfo(
    path: '/tmp/movie.$ext',
    tracks: tracks,
    durationSeconds: 30,
    sizeBytes: 1000000,
  );
}

void main() {
  const keyframes = [0.0, 2.0, 4.0, 6.0, 8.0, 10.0, 12.0, 14.0];

  group('keyframe alignment (honest cut points)', () {
    test('in-point aligns down, out-point aligns up', () {
      final aligned = alignSegment(
        CutSegment(id: 'a', requestedStart: 5.3, requestedEnd: 11.1),
        keyframes,
        30,
      );
      expect(aligned.actualStart, 4.0);
      expect(aligned.actualEnd, 12.0);
      expect(aligned.actualDuration, 8.0);
      expect(aligned.startShift, closeTo(1.3, 0.001));
      expect(aligned.endShift, closeTo(0.9, 0.001));
    });

    test('exact keyframe requests do not shift', () {
      final aligned = alignSegment(
        CutSegment(id: 'a', requestedStart: 4, requestedEnd: 12),
        keyframes,
        30,
      );
      expect(aligned.actualStart, 4.0);
      expect(aligned.actualEnd, 12.0);
      expect(aligned.startShift, 0);
      expect(aligned.endShift, 0);
    });

    test('past the last keyframe ends at file duration', () {
      expect(alignEndToKeyframe(29.5, keyframes, 30), 30);
      expect(alignStartToKeyframe(29.5, keyframes), 14.0);
    });

    test('no keyframes falls back to file bounds', () {
      expect(alignStartToKeyframe(5, const []), 0);
      expect(alignEndToKeyframe(5, const [], 30), 30);
    });
  });

  group('keyframe csv parsing', () {
    test('keeps only K-flagged packets, sorted, deduped', () {
      final times = parseKeyframeCsv([
        '2.000000,K__',
        '2.167000,___',
        '0.000000,K__',
        '4.000000,K__',
        '4.000400,K__',
        'garbage',
        'N/A,K__',
      ]);
      expect(times, [0.0, 2.0, 4.0]);
    });
  });

  group('naming', () {
    test('container defaults to source, unknown falls back to mkv', () {
      expect(cutContainerFor('mp4'), 'mp4');
      expect(cutContainerFor('MKV'), 'mkv');
      expect(cutContainerFor('m4v'), 'mp4');
      expect(cutContainerFor('rmvb'), 'mkv');
    });

    test('segment names are sanitised for Windows file names', () {
      expect(sanitizeSegmentName('a/b:c*d?e'), 'a_b_c_d_e');
      expect(sanitizeSegmentName('  name.  '), 'name');
      expect(sanitizeSegmentName(''), '');
    });

    test('output base uses name or sequence number', () {
      final named = AlignedSegment(
        segment: CutSegment(
          id: 'a',
          requestedStart: 0,
          requestedEnd: 2,
          name: 'intro',
        ),
        actualStart: 0,
        actualEnd: 2,
      );
      final unnamed = AlignedSegment(
        segment: CutSegment(id: 'b', requestedStart: 2, requestedEnd: 4),
        actualStart: 2,
        actualEnd: 4,
      );
      expect(segmentOutputBase('movie', named, 0), 'movie_intro');
      expect(segmentOutputBase('movie', unnamed, 1), 'movie_cut02');
      expect(mergedOutputBase('movie'), 'movie_merged');
    });
  });

  group('export command building', () {
    test('segment muxer splits at aligned keyframes', () {
      final aligned = alignSegment(
        CutSegment(id: 'a', requestedStart: 5.3, requestedEnd: 11.1),
        keyframes,
        30,
      );
      final args = buildCutSegmentArgs(
        inputPath: '/tmp/movie.mkv',
        patternPath: '/tmp/work/seg%03d.mkv',
        container: 'mkv',
        info: _info(),
        aligned: aligned,
        sourceDuration: 30,
      );
      // Seek lands margin (4s) before actual start 4 => seek 0,
      // splits at 4 and 12 relative to the seek point.
      expect(args, containsAllInOrder(['-f', 'segment']));
      final splitIndex = args.indexOf('-segment_times');
      expect(args[splitIndex + 1], '4.000,12.000');
      expect(args, containsAllInOrder(['-c', 'copy']));
      expect(cutWantedSegmentIndex(aligned), 1);
    });

    test('segment from file start wants segment 0, no start split', () {
      final aligned = alignSegment(
        CutSegment(id: 'a', requestedStart: 0.5, requestedEnd: 5),
        keyframes,
        30,
      );
      expect(aligned.actualStart, 0);
      expect(aligned.actualEnd, 6);
      expect(cutWantedSegmentIndex(aligned), 0);
      final args = buildCutSegmentArgs(
        inputPath: '/tmp/movie.mkv',
        patternPath: '/tmp/work/seg%03d.mkv',
        container: 'mkv',
        info: _info(),
        aligned: aligned,
        sourceDuration: 30,
      );
      final splitIndex = args.indexOf('-segment_times');
      expect(args[splitIndex + 1], '6.000');
      expect(args, isNot(contains('-ss')));
    });

    test('long-file segment seeks to 30s before actual start', () {
      final aligned = AlignedSegment(
        segment: CutSegment(id: 'a', requestedStart: 100, requestedEnd: 120),
        actualStart: 98,
        actualEnd: 122,
      );
      final args = buildCutSegmentArgs(
        inputPath: '/tmp/movie.mkv',
        patternPath: '/tmp/work/seg%03d.mkv',
        container: 'mkv',
        info: _info(),
        aligned: aligned,
        sourceDuration: 300,
      );
      final seekIndex = args.indexOf('-ss');
      expect(args[seekIndex + 1], '68.000');
      final splitIndex = args.indexOf('-segment_times');
      expect(args[splitIndex + 1], '30.000,54.000');
    });

    test('attachments mapped only into MKV', () {
      final info = _info(
        tracks: const [
          MediaTrack(index: 0, type: TrackType.video, codec: 'h264'),
          MediaTrack(index: 1, type: TrackType.attachment, codec: 'ttf'),
        ],
      );
      final aligned = AlignedSegment(
        segment: CutSegment(id: 'a', requestedStart: 0, requestedEnd: 2),
        actualStart: 0,
        actualEnd: 2,
      );
      final mkv = buildCutSegmentArgs(
        inputPath: '/tmp/movie.mkv',
        patternPath: '/tmp/work/seg%03d.mkv',
        container: 'mkv',
        info: info,
        aligned: aligned,
        sourceDuration: 30,
      );
      final mp4 = buildCutSegmentArgs(
        inputPath: '/tmp/movie.mp4',
        patternPath: '/tmp/work/seg%03d.mp4',
        container: 'mp4',
        info: info,
        aligned: aligned,
        sourceDuration: 30,
      );
      expect(mkv, contains('0:1'));
      expect(mp4, isNot(contains('0:1')));
    });

    test('concat args copy with faststart for mp4', () {
      final args = buildConcatArgs(
        listPath: '/tmp/list.txt',
        outputPath: '/tmp/out.mp4',
        container: 'mp4',
        info: _info(ext: 'mp4'),
      );
      expect(args, containsAllInOrder(['-f', 'concat']));
      expect(args, containsAllInOrder(['-c', 'copy']));
      expect(args, contains('+faststart'));
    });
  });

  group('merge compatibility', () {
    test('identical stream parameters merge, different do not', () {
      expect(mergeCompatible([_info(), _info()]), isTrue);
      final other = _info(
        tracks: const [
          MediaTrack(
            index: 0,
            type: TrackType.video,
            codec: 'hevc',
            width: 1280,
            height: 720,
          ),
        ],
      );
      expect(mergeCompatible([_info(), other]), isFalse);
      expect(mergeCompatible([_info()]), isTrue);
    });

    test('duration tolerance is honest but bounded', () {
      expect(durationMatches(8.05, 8), isTrue);
      expect(durationMatches(10.26, 8), isFalse);
      expect(durationMatches(null, 8), isFalse);
      expect(durationMatches(14.4, 14, segments: 2), isTrue);
    });
  });

  group('thumbnails', () {
    test('count clamps to 12..40', () {
      expect(thumbnailCountFor(60), 12);
      expect(thumbnailCountFor(600), 40);
      expect(thumbnailCountFor(3600), 40);
      expect(thumbnailCountFor(0), 0);
    });

    test('times are segment centres', () {
      expect(thumbnailTime(100, 0, 10), 5);
      expect(thumbnailTime(100, 9, 10), 95);
    });
  });

  test('cut time formatting', () {
    expect(formatCutTime(0), '0:00.000');
    expect(formatCutTime(65.25), '1:05.250');
    expect(formatCutTime(3661.5), '1:01:01.500');
  });
}
