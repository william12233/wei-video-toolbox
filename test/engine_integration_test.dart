/// Synthetic-media integration tests: generate real files with
/// ffmpeg, run the actual remux / mkvmerge / mkvpropedit / cut
/// commands the app builds, and verify outputs with ffprobe /
/// mkvmerge identification. Skipped when engines are absent
/// (CI provides pinned engines via WVT_ENGINE_DIR).
library;

import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:wei_video_toolbox/core/engine/engine_locator.dart';
import 'package:wei_video_toolbox/core/engine/process_runner.dart';
import 'package:wei_video_toolbox/core/jobs/job_queue.dart';
import 'package:wei_video_toolbox/core/probe/keyframe_probe.dart';
import 'package:wei_video_toolbox/core/probe/media_probe.dart';
import 'package:wei_video_toolbox/features/lossless_cut/cut_export.dart';
import 'package:wei_video_toolbox/features/lossless_cut/cut_logic.dart';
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

  Future<String> makeCutSource() async {
    final ffmpeg = EngineLocator.locate(Engine.ffmpeg)!;
    final srt = File('${dir.path}/cut.srt');
    await srt.writeAsString(
      '1\n00:00:05,000 --> 00:00:07,000\nInside segment\n',
    );
    final out = '${dir.path}/cut-src.mkv';
    // 30s, keyframe every 2s exactly (GOP 48 @24fps, no
    // scene-cut keyframes) so alignment expectations are exact.
    await ProcessRunner.run(ffmpeg, [
      '-hide_banner',
      '-nostdin',
      '-y',
      '-f',
      'lavfi',
      '-i',
      'testsrc2=size=320x240:rate=24:duration=30',
      '-f',
      'lavfi',
      '-i',
      'sine=frequency=440:duration=30',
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
      '-g',
      '48',
      '-keyint_min',
      '48',
      '-sc_threshold',
      '0',
      '-c:a',
      'aac',
      '-c:s',
      'ass',
      '-t',
      '30',
      out,
    ]);
    return out;
  }

  Future<Job> runJob(JobQueue queue, JobRun run) async {
    final job = queue.submit(title: 'it', kind: JobKind.copy, run: run);
    final deadline = DateTime.now().add(const Duration(minutes: 2));
    while (!job.isFinished) {
      if (DateTime.now().isAfter(deadline)) {
        fail('job did not finish: ${job.log}');
      }
      await Future<void>.delayed(const Duration(milliseconds: 50));
    }
    return job;
  }

  test('lossless cut aligns to keyframes and merges', () async {
    if (!hasFfmpeg) {
      markTestSkipped('ffmpeg/ffprobe not available');
      return;
    }
    final source = await makeCutSource();
    final info = await MediaProbe.probe(source);
    final duration = info.durationSeconds!;
    final keyframes = await KeyframeProbe.keyframes(source);
    expect(keyframes.length, 15);
    expect(keyframes.first, 0);
    expect(keyframes[1], closeTo(2, 0.01));
    expect(keyframes.last, closeTo(28, 0.01));

    // Requested ranges deliberately miss keyframes; actual cuts
    // must land on the surrounding keyframes (4-12 and 14-20).
    final segments = [
      alignSegment(
        CutSegment(id: 'a', requestedStart: 5.3, requestedEnd: 11.1),
        keyframes,
        duration,
      ),
      alignSegment(
        CutSegment(id: 'b', requestedStart: 15, requestedEnd: 19.2),
        keyframes,
        duration,
      ),
    ];
    expect(segments[0].actualStart, closeTo(4, 0.01));
    expect(segments[0].actualEnd, closeTo(12, 0.01));
    expect(segments[1].actualStart, closeTo(14, 0.01));
    expect(segments[1].actualEnd, closeTo(20, 0.01));

    final queue = JobQueue();
    for (var i = 0; i < segments.length; i++) {
      final aligned = segments[i];
      final finalPath = '${dir.path}/cut-out-$i.mkv';
      final jobId = queue.nextId();
      final job = await runJob(
        queue,
        (ctx) => exportCutSegment(
          ctx: ctx,
          jobId: jobId,
          inputPath: source,
          info: info,
          aligned: aligned,
          sourceDuration: duration,
          container: 'mkv',
          finalPath: finalPath,
        ),
      );
      expect(job.status, JobStatus.done, reason: job.log);
      final out = await MediaProbe.probe(finalPath);
      expect(out.tracks.length, 3);
      // Tight bound: an extra GOP (the plain -ss copy bug) would
      // make the first segment ~10.3s instead of ~8.05s.
      expect(
        (out.durationSeconds! - aligned.actualDuration).abs(),
        lessThan(0.6),
      );
    }

    final mergedPath = '${dir.path}/cut-merged.mkv';
    final mergeJobId = queue.nextId();
    final mergeJob = await runJob(
      queue,
      (ctx) => exportCutMerged(
        ctx: ctx,
        jobId: mergeJobId,
        inputPath: source,
        info: info,
        segments: segments,
        sourceDuration: duration,
        container: 'mkv',
        finalPath: mergedPath,
      ),
    );
    expect(mergeJob.status, JobStatus.done, reason: mergeJob.log);
    final merged = await MediaProbe.probe(mergedPath);
    expect(merged.tracks.length, 3);
    expect((merged.durationSeconds! - 14).abs(), lessThan(0.8));
  }, timeout: const Timeout(Duration(minutes: 3)));
}
