/// Synthetic-media integration tests: generate real files with
/// ffmpeg, run the actual remux / mkvmerge / mkvpropedit
/// commands the app builds, and verify outputs with ffprobe /
/// mkvmerge identification. Skipped when engines are absent
/// (CI provides pinned engines via WVT_ENGINE_DIR).
library;

import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:wei_video_toolbox/core/engine/engine_locator.dart';
import 'package:wei_video_toolbox/core/engine/process_runner.dart';
import 'package:wei_video_toolbox/core/probe/media_probe.dart';
import 'package:wei_video_toolbox/features/mkv_tracks/mkv_logic.dart';
import 'package:wei_video_toolbox/features/remux/remux_logic.dart';

Future<bool> _runnable(Engine engine) async =>
    await EngineLocator.versionLine(engine) != null;

void main() {
  late Directory dir;
  late bool hasFfmpeg;
  late bool hasMkv;

  setUpAll(() async {
    dir = await Directory.systemTemp.createTemp('wvt-it-');
    hasFfmpeg =
        await _runnable(Engine.ffmpeg) && await _runnable(Engine.ffprobe);
    hasMkv =
        await _runnable(Engine.mkvmerge) && await _runnable(Engine.mkvpropedit);
  });

  tearDownAll(() async {
    if (await dir.exists()) await dir.delete(recursive: true);
  });

  Future<String> makeSampleMkv() async {
    final ffmpeg = EngineLocator.locate(Engine.ffmpeg)!;
    final srt = File('${dir.path}/sample.srt');
    await srt.writeAsString('1\n00:00:00,000 --> 00:00:01,500\nHello\n');
    final out = '${dir.path}/sample.mkv';
    await ProcessRunner.run(ffmpeg, [
      '-hide_banner',
      '-nostdin',
      '-y',
      '-f',
      'lavfi',
      '-i',
      'testsrc2=size=320x240:rate=24:duration=2',
      '-f',
      'lavfi',
      '-i',
      'sine=frequency=440:duration=2',
      '-i',
      srt.path,
      '-map',
      '0:v',
      '-map',
      '1:a',
      '-map',
      '2:s',
      '-c:v',
      'libx264',
      '-pix_fmt',
      'yuv420p',
      '-c:a',
      'aac',
      '-c:s',
      'ass',
      '-metadata:s:a:0',
      'language=jpn',
      '-metadata:s:s:0',
      'language=chi',
      '-shortest',
      out,
    ]);
    return out;
  }

  test('remux mkv -> mp4 converts ASS subtitle, copies A/V', () async {
    if (!hasFfmpeg) {
      markTestSkipped('ffmpeg/ffprobe not available');
      return;
    }
    final sample = await makeSampleMkv();
    final info = await MediaProbe.probe(sample);
    expect(info.tracks.length, 3);
    final plans = planRemux(MediaContainer.mp4, info);
    final sub = plans.firstWhere((p) => p.track.type == TrackType.subtitle);
    expect(sub.action, TrackAction.undecided);
    sub.action = TrackAction.convert;
    final out = '${dir.path}/sample.mp4';
    await ProcessRunner.run(
      EngineLocator.locate(Engine.ffmpeg)!,
      buildRemuxArgs(
        inputPath: sample,
        outputPath: out,
        target: MediaContainer.mp4,
        plans: plans,
      ),
    );
    final probed = await MediaProbe.probe(out);
    expect(probed.tracks.length, 3);
    expect(probed.firstVideo!.codec, 'h264');
    expect(probed.ofType(TrackType.subtitle).single.codec, 'mov_text');
    expect(
      (probed.durationSeconds! - info.durationSeconds!).abs(),
      lessThan(2),
    );
  }, timeout: const Timeout(Duration(minutes: 2)));

  test('mkvmerge muxes external subtitle; propedit retags', () async {
    if (!hasFfmpeg || !hasMkv) {
      markTestSkipped('ffmpeg or MKVToolNix not available');
      return;
    }
    final sample = await makeSampleMkv();
    final mkvmerge = EngineLocator.locate(Engine.mkvmerge)!;
    final identified = parseMkvmergeIdentification(
      sample,
      (await ProcessRunner.run(mkvmerge, ['-J', sample])).stdout,
    );
    final edits = [for (final t in identified.tracks) TrackEdit.fromTrack(t)];
    final extra = File('${dir.path}/extra.srt');
    await extra.writeAsString('1\n00:00:00,000 --> 00:00:01,000\nExtra\n');
    final sub = SubtitleInput(extra.path)
      ..language = 'en'
      ..title = 'English'
      ..isDefault = true;
    final out = '${dir.path}/muxed.mkv';
    await ProcessRunner.run(
      mkvmerge,
      buildMkvmergeArgs(
        inputPath: sample,
        outputPath: out,
        edits: edits,
        subtitles: [sub],
        fonts: const [],
      ),
      okExitCodes: const {0, 1},
    );
    var after = parseMkvmergeIdentification(
      out,
      (await ProcessRunner.run(mkvmerge, ['-J', out])).stdout,
    );
    expect(after.tracks.length, identified.tracks.length + 1);
    final added = after.tracks.last;
    expect(added.type, TrackType.subtitle);
    expect(added.language, 'en');
    expect(added.title, 'English');
    expect(added.isDefault, isTrue);

    // Tag-only edit in place: change the added subtitle language.
    final edits2 = [for (final t in after.tracks) TrackEdit.fromTrack(t)];
    edits2.last.language = 'ko';
    edits2.last.isForced = true;
    await ProcessRunner.run(
      EngineLocator.locate(Engine.mkvpropedit)!,
      buildPropeditArgs(out, edits2),
    );
    after = parseMkvmergeIdentification(
      out,
      (await ProcessRunner.run(mkvmerge, ['-J', out])).stdout,
    );
    expect(after.tracks.last.language, 'ko');
    expect(after.tracks.last.isForced, isTrue);
  }, timeout: const Timeout(Duration(minutes: 2)));
}
