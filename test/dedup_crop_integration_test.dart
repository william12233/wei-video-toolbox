/// Synthetic-media integration tests for phase 3: duplicate
/// variants (re-encode / resolution / black bars / contained /
/// speed / different / shared intro), history comparison after
/// the old file is deleted, session scope writing nothing, and
/// black-bar detection + crop export. Skipped without ffmpeg.
library;

import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:wei_video_toolbox/core/engine/engine_locator.dart';
import 'package:wei_video_toolbox/core/engine/process_runner.dart';
import 'package:wei_video_toolbox/core/probe/media_probe.dart';
import 'package:wei_video_toolbox/features/crop/crop_logic.dart';
import 'package:wei_video_toolbox/features/dedup/dedup_history.dart';
import 'package:wei_video_toolbox/features/dedup/dedup_logic.dart';
import 'package:wei_video_toolbox/features/dedup/dedup_scanner.dart';
import 'package:wei_video_toolbox/features/dedup/dedup_service.dart';

Future<bool> _runnable(Engine engine) async =>
    await EngineLocator.versionLine(engine) != null;

void main() {
  late Directory dir;
  late bool hasFfmpeg;
  late String base;

  Future<void> ffmpeg(List<String> args) async {
    await ProcessRunner.run(EngineLocator.locate(Engine.ffmpeg)!, [
      '-hide_banner',
      '-nostdin',
      '-y',
      ...args,
    ]);
  }

  setUpAll(() async {
    dir = await Directory.systemTemp.createTemp('wvt-p3-');
    hasFfmpeg =
        await _runnable(Engine.ffmpeg) && await _runnable(Engine.ffprobe);
    if (!hasFfmpeg) return;
    base = '${dir.path}/base.mp4';
    // 64s of moving, colour-rotating test pattern: distinct
    // picture at every sample time.
    await ffmpeg([
      '-f', 'lavfi',
      '-i', 'mandelbrot=size=320x180:rate=12',
      '-f', 'lavfi',
      '-i', 'sine=frequency=440:duration=64',
      '-map', '0:v', '-map', '1:a',
      '-t', '64', '-vf', 'hue=h=t*8',
      '-c:v', 'libx264', '-pix_fmt', 'yuv420p',
      '-g', '24', '-keyint_min', '24', '-sc_threshold', '0',
      '-c:a', 'aac', '-shortest',
      base,
    ]);
  });

  tearDownAll(() async {
    if (await dir.exists()) await dir.delete(recursive: true);
  });

  Future<String> variant(String name, List<String> args) async {
    final out = '${dir.path}/$name';
    await ffmpeg(['-i', base, ...args, out]);
    return out;
  }

  test('duplicate variants judged like WMP thresholds', () async {
    if (!hasFfmpeg) {
      markTestSkipped('ffmpeg/ffprobe not available');
      return;
    }
    final reencode = await variant('reencode.mp4', [
      '-vf', 'scale=192:108',
      '-c:v', 'libx264', '-crf', '32', '-pix_fmt', 'yuv420p',
      '-g', '24', '-sc_threshold', '0',
      '-c:a', 'aac',
    ]);
    final boxed = await variant('boxed.mp4', [
      '-vf', 'pad=426:180:53:0:black',
      '-c:v', 'libx264', '-crf', '26', '-pix_fmt', 'yuv420p',
      '-g', '24', '-sc_threshold', '0',
      '-c:a', 'aac',
    ]);
    final contained = await variant('contained.mp4', [
      '-ss', '16', '-t', '32',
      '-c:v', 'libx264', '-crf', '26', '-pix_fmt', 'yuv420p',
      '-g', '24', '-sc_threshold', '0',
      '-c:a', 'aac',
    ]);
    final speed = await variant('speed.mp4', [
      '-vf', 'setpts=PTS/1.25', '-af', 'atempo=1.25',
      '-c:v', 'libx264', '-crf', '26', '-pix_fmt', 'yuv420p',
      '-g', '24', '-sc_threshold', '0',
      '-c:a', 'aac',
    ]);
    final different = '${dir.path}/different.mp4';
    await ffmpeg([
      '-f', 'lavfi',
      '-i', 'life=size=320x180:rate=12:ratio=0.3:seed=99',
      '-f', 'lavfi',
      '-i', 'sine=frequency=880:duration=64',
      '-map', '0:v', '-map', '1:a',
      '-t', '64',
      '-c:v', 'libx264', '-pix_fmt', 'yuv420p',
      '-g', '24', '-sc_threshold', '0',
      '-c:a', 'aac', '-shortest',
      different,
    ]);
    // Shared 8s intro, then different content: must not match.
    final sharedIntro = '${dir.path}/shared-intro.mp4';
    await ffmpeg([
      '-i', base,
      '-f', 'lavfi',
      '-i', 'testsrc2=size=320x180:rate=12:duration=56',
      '-filter_complex',
      '[0:v]trim=0:8,setpts=PTS-STARTPTS[intro];'
          '[1:v]trim=0:56,setpts=PTS-STARTPTS[rest];'
          '[intro][rest]concat=n=2:v=1:a=0[v]',
      '-map', '[v]',
      '-c:v', 'libx264', '-pix_fmt', 'yuv420p',
      '-g', '24', '-sc_threshold', '0',
      '-an',
      sharedIntro,
    ]);

    final service = DedupService(
      scope: DedupScope.session,
      workers: 4,
      storePreview: false,
      maxRecords: 10000,
      maxBytes: 512 * 1024 * 1024,
    );
    final paths = [base, reencode, boxed, contained, speed, different, sharedIntro];
    final result = await service.scan(paths, isCancelled: () => false);
    // ignore: avoid_print
    print('dedup scan: ${paths.length} files, '
        '${result.elapsedMs}ms, failures=${result.failures.length}');
    for (final group in result.groups) {
      // ignore: avoid_print
      print('group: ${group.records.map((r) => r.name).join(', ')} '
          'keep=${group.keepPath.split('/').last} '
          'kinds=${group.matches.map((m) => '${m.kind.name}:${m.coverage.toStringAsFixed(2)}').join(',')}');
    }
    final byName = {for (final r in result.records) r.name: r};
    for (final name in ['reencode.mp4', 'boxed.mp4', 'contained.mp4', 'speed.mp4', 'different.mp4', 'shared-intro.mp4']) {
      final ev = bestDuplicateEvidence(byName['base.mp4']!, byName[name]!);
      // ignore: avoid_print
      print('pair base vs $name: kind=${ev?.kind} coverage=${ev?.coverage} '
          'matched=${ev?.matched}/${ev?.usable} span=${ev?.span} '
          'offset=${ev?.offsetSec} scale=${ev?.scale} mean=${ev?.meanDistance} '
          'usableBase=${byName['base.mp4']!.usable.length} usableOther=${byName[name]!.usable.length}');
    }
    expect(result.failures, isEmpty);
    expect(result.groups.length, 1);
    final members = result.groups.single.records.map((r) => r.name).toSet();
    expect(
      members,
      containsAll(
          ['base.mp4', 'reencode.mp4', 'boxed.mp4', 'contained.mp4', 'speed.mp4']),
    );
    expect(members, isNot(contains('different.mp4')));
    expect(members, isNot(contains('shared-intro.mp4')));
    expect(result.groups.single.confirmed, isTrue);
    // Contained pair reports the shorter name and offset.
    final containedMatch = result.groups.single.matches
        .where((m) => m.shorter.name == 'contained.mp4')
        .toList();
    expect(containedMatch, isNotEmpty);
    expect(
      containedMatch.any((m) => (m.offsetSec - 16).abs() <= 4),
      isTrue,
      reason: 'contained offset should be about 16s: '
          '${containedMatch.map((m) => m.offsetSec)}',
    );
  }, timeout: const Timeout(Duration(minutes: 5)));

  test('history comparison confirms after old file deleted; '
      'session scope writes nothing', () async {
    if (!hasFfmpeg) {
      markTestSkipped('ffmpeg/ffprobe not available');
      return;
    }
    final dataDir = Directory('${dir.path}/data')..createSync();
    final store = DedupHistoryStore(dataDir);
    final oldPath = '${dir.path}/old.mp4';
    await File(base).copy(oldPath);

    final lifetime = DedupService(
      scope: DedupScope.lifetime,
      workers: 4,
      storePreview: true,
      maxRecords: 10000,
      maxBytes: 512 * 1024 * 1024,
      store: store,
    );
    final scan = await lifetime.scan([oldPath], isCancelled: () => false);
    expect(scan.failures, isEmpty);
    final completed =
        await lifetime.completeDense(scan.records, isCancelled: () => false);
    expect(completed.single.denseComplete, isTrue);
    expect(completed.single.previewKey, isNotNull);
    expect(store.exists, isTrue);
    final historyBytes = await store.historyFile.length();
    // ignore: avoid_print
    print('history record file bytes=$historyBytes '
        'previewBytes=${completed.single.previewBytes} '
        'samples=${completed.single.samples.length}');

    // Delete the old file, then compare a re-encoded copy.
    await File(oldPath).delete();
    final reencode = '${dir.path}/reencode.mp4';
    final outcome =
        await lifetime.compareHistory([reencode], isCancelled: () => false);
    expect(outcome.failures, isEmpty);
    expect(outcome.items.single.verdict, HistoryVerdict.confirmed);
    expect(outcome.items.single.best!.historyExists, isFalse);
    expect(outcome.items.single.best!.history.name, 'old.mp4');
    expect(outcome.items.single.contactFrames, isNotEmpty);
    final storedPreview =
        await store.readPreview(completed.single.previewKey!);
    expect(storedPreview, isNotEmpty);

    // Session scope must not read or write history.
    final sessionDir = Directory('${dir.path}/session-data')..createSync();
    final sessionStore = DedupHistoryStore(sessionDir);
    final session = DedupService(
      scope: DedupScope.session,
      workers: 4,
      storePreview: true,
      maxRecords: 10000,
      maxBytes: 512 * 1024 * 1024,
      store: sessionStore,
    );
    final sessionResult =
        await session.scan([base, reencode], isCancelled: () => false);
    expect(sessionResult.groups.length, 1);
    expect(sessionStore.exists, isFalse);
    expect(await sessionDir.list().toList(), isEmpty);
  }, timeout: const Timeout(Duration(minutes: 5)));

  test('black-bar detection and crop export', () async {
    if (!hasFfmpeg) {
      markTestSkipped('ffmpeg/ffprobe not available');
      return;
    }
    final boxedPath = '${dir.path}/pillarbox.mp4';
    await ffmpeg([
      '-f', 'lavfi',
      '-i', 'testsrc2=size=360x360:rate=12:duration=20',
      '-f', 'lavfi',
      '-i', 'sine=frequency=440:duration=20',
      '-map', '0:v', '-map', '1:a',
      '-vf', 'pad=640:360:140:0:black',
      '-c:v', 'libx264', '-pix_fmt', 'yuv420p',
      '-c:a', 'aac', '-shortest',
      boxedPath,
    ]);
    final before = await File(boxedPath).stat();
    final info = await MediaProbe.probe(boxedPath);
    expect(info.firstVideo!.width, 640);
    final positions = <({double left, double right})>[];
    for (final t in cropSampleTimes(info.durationSeconds!)) {
      final frame = await extractFrameRgb(
        boxedPath,
        t,
        isCancelled: () => false,
        box: 384,
      );
      expect(frame, isNotNull);
      final measured = detectBordersFromRgb(frame!.width, frame.height, frame.rgb);
      if (measured != null) positions.add(measured);
    }
    expect(positions.length, greaterThanOrEqualTo(9));
    final decision = decideCrop(
      positions,
      durationSec: info.durationSeconds!,
      width: 640,
      height: 360,
    );
    // ignore: avoid_print
    print('crop decision left=${decision.left} right=${decision.right} '
        'kind=${decision.kind}');
    expect(decision.kind, CropKind.auto);
    expect(decision.left, closeTo(140 / 640, 0.02));
    expect(decision.right, closeTo(140 / 640, 0.02));

    final crop = cropPixels(decision, 640);
    final out = '${dir.path}/pillarbox_直立.mp4';
    await ProcessRunner.run(
      EngineLocator.locate(Engine.ffmpeg)!,
      buildCropArgs(
        inputPath: boxedPath,
        outputPath: out,
        encoder: 'libx264',
        encoderOptions: const ['-preset', 'medium', '-crf', '20'],
        cropX: crop.x,
        cropW: crop.w,
        height: 360,
        hasAudio: true,
      ),
    );
    final probed = await MediaProbe.probe(out);
    expect(probed.firstVideo!.width, crop.w);
    expect(probed.firstVideo!.height, 360);
    expect(probed.ofType(TrackType.subtitle), isEmpty);
    final after = await File(boxedPath).stat();
    expect(after.size, before.size);
    expect(after.modified, before.modified);
  }, timeout: const Timeout(Duration(minutes: 5)));
}
