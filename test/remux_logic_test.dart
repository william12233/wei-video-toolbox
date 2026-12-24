import 'package:flutter_test/flutter_test.dart';
import 'package:wei_video_toolbox/core/probe/media_probe.dart';
import 'package:wei_video_toolbox/features/remux/remux_logic.dart';

MediaTrack track(int index, TrackType type, String codec) =>
    MediaTrack(index: index, type: type, codec: codec);

MediaInfo info(List<MediaTrack> tracks) =>
    MediaInfo(path: 'in.mkv', tracks: tracks, durationSeconds: 60);

void main() {
  group('compatibility', () {
    test('h264+aac fits mp4, ass does not but converts to mov_text', () {
      final plans = planRemux(
        MediaContainer.mp4,
        info([
          track(0, TrackType.video, 'h264'),
          track(1, TrackType.audio, 'aac'),
          track(2, TrackType.subtitle, 'ass'),
        ]),
      );
      expect(plans[0].action, TrackAction.copy);
      expect(plans[1].action, TrackAction.copy);
      expect(plans[2].action, TrackAction.undecided);
      expect(plans[2].convertCodec, 'mov_text');
      expect(planReady(plans), isFalse);
    });

    test('truehd into mp4 is undecided with aac conversion', () {
      final plans = planRemux(
        MediaContainer.mp4,
        info([track(0, TrackType.audio, 'truehd')]),
      );
      expect(plans.single.action, TrackAction.undecided);
      expect(plans.single.convertCodec, 'aac');
    });

    test('image subtitle into mp4 can only be dropped', () {
      final plans = planRemux(
        MediaContainer.mp4,
        info([track(0, TrackType.subtitle, 'hdmv_pgs_subtitle')]),
      );
      expect(plans.single.action, TrackAction.drop);
      expect(plans.single.convertCodec, isNull);
    });

    test('everything fits mkv except data tracks', () {
      final plans = planRemux(
        MediaContainer.mkv,
        info([
          track(0, TrackType.video, 'hevc'),
          track(1, TrackType.audio, 'truehd'),
          track(2, TrackType.subtitle, 'ass'),
          track(3, TrackType.attachment, 'ttf'),
          track(4, TrackType.data, 'bin_data'),
        ]),
      );
      expect(plans.take(4).every((p) => p.action == TrackAction.copy), isTrue);
      expect(plans[4].action, TrackAction.drop);
    });

    test('hevc does not fit webm, converts to vp9', () {
      final plans = planRemux(
        MediaContainer.webm,
        info([track(0, TrackType.video, 'hevc')]),
      );
      expect(plans.single.convertCodec, 'libvpx-vp9');
    });
  });

  group('command building', () {
    test('mp4 remux: maps, copy, faststart, hvc1 for hevc', () {
      final plans = planRemux(
        MediaContainer.mp4,
        info([
          track(0, TrackType.video, 'hevc'),
          track(1, TrackType.audio, 'aac'),
        ]),
      );
      final args = buildRemuxArgs(
        inputPath: 'in.mkv',
        outputPath: 'out.mp4',
        target: MediaContainer.mp4,
        plans: plans,
      );
      expect(args, containsAllInOrder(['-map', '0:0', '-map', '0:1']));
      expect(args, containsAllInOrder(['-c', 'copy']));
      expect(args, containsAllInOrder(['-tag:v', 'hvc1']));
      expect(args, containsAllInOrder(['-movflags', '+faststart']));
      expect(args.last, 'out.mp4');
    });

    test('converted subtitle gets per-stream codec override', () {
      final plans = planRemux(
        MediaContainer.mp4,
        info([
          track(0, TrackType.video, 'h264'),
          track(1, TrackType.subtitle, 'ass'),
        ]),
      );
      plans[1].action = TrackAction.convert;
      final args = buildRemuxArgs(
        inputPath: 'in.mkv',
        outputPath: 'out.mp4',
        target: MediaContainer.mp4,
        plans: plans,
      );
      expect(args, containsAllInOrder(['-c:s:0', 'mov_text']));
    });

    test('dropped tracks are not mapped', () {
      final plans = planRemux(
        MediaContainer.mp4,
        info([
          track(0, TrackType.video, 'h264'),
          track(1, TrackType.subtitle, 'hdmv_pgs_subtitle'),
        ]),
      );
      final args = buildRemuxArgs(
        inputPath: 'in.mkv',
        outputPath: 'out.mp4',
        target: MediaContainer.mp4,
        plans: plans,
      );
      expect(args, isNot(contains('0:1')));
    });

    test('ts target forces mpegts format', () {
      final plans = planRemux(
        MediaContainer.ts,
        info([track(0, TrackType.video, 'h264')]),
      );
      final args = buildRemuxArgs(
        inputPath: 'in.mkv',
        outputPath: 'out.ts',
        target: MediaContainer.ts,
        plans: plans,
      );
      expect(args, containsAllInOrder(['-f', 'mpegts']));
    });
  });
}
