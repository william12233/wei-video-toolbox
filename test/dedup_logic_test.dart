import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:wei_video_toolbox/features/crop/crop_logic.dart';
import 'package:wei_video_toolbox/features/dedup/dedup_history.dart';
import 'package:wei_video_toolbox/features/dedup/dedup_logic.dart';
import 'package:wei_video_toolbox/features/dedup/dedup_scanner.dart';

/// Synthetic fingerprint: frame i has a distinct hash derived
/// from i, so videos built from overlapping frame ranges
/// behave like real cuts of the same content (same fixture as
/// WMP's duplicate tests).
VideoFingerprint fakeVideo(
  String path, {
  required double duration,
  required int firstFrame,
  double frameStep = 4,
  int width = 1920,
  int height = 1080,
  int size = 100 * 1024 * 1024,
  String quickHash = '',
  bool denseComplete = true,
}) {
  String hex(int v) =>
      ((v >> 32) & 0xffffffff).toRadixString(16).padLeft(8, '0') +
      (v & 0xffffffff).toRadixString(16).padLeft(8, '0');
  final samples = <FrameSample>[];
  final count = (duration / frameStep).floor();
  for (var i = 0; i < count; i++) {
    final frame = firstFrame + i;
    var h = frame * 0x9e3779b97f4a7c15;
    h ^= h >> 29;
    h *= 0xbf58476d1ce4e5b9;
    h ^= h >> 32;
    samples.add(FrameSample(
      t: (i + 1) * frameStep,
      hash: hex(h) + hex(h ^ 0x5555555555555555),
      color: hex(h).substring(0, 12),
    ));
  }
  return VideoFingerprint(
    path: path,
    name: path.split('/').last,
    size: size,
    mtimeMs: 1000,
    durationSec: duration,
    width: width,
    height: height,
    lastSeenMs: 1000,
    firstSeenMs: 1000,
    quickHash: quickHash,
    samples: samples,
    denseComplete: denseComplete,
  );
}

Uint8List rgbFrame(int w, int h, int Function(int x, int y) shade,
    {int barLeft = 0, int barRight = 0, int barTop = 0, int barBottom = 0}) {
  final bytes = Uint8List(w * h * 3);
  for (var y = 0; y < h; y++) {
    for (var x = 0; x < w; x++) {
      final o = (y * w + x) * 3;
      final inBar =
          x < barLeft || x >= w - barRight || y < barTop || y >= h - barBottom;
      final v = inBar ? 0 : shade(x, y);
      bytes[o] = v;
      bytes[o + 1] = (v * 0.8).round();
      bytes[o + 2] = (v * 0.6).round();
    }
  }
  return bytes;
}

void main() {
  group('sample plan', () {
    test('dense grid caps at about 90 on an absolute grid', () {
      final times = fingerprintSampleTimes(3600);
      expect(times.length, lessThanOrEqualTo(90));
      final interval = times.first;
      for (final t in times) {
        expect(t / interval, closeTo((t / interval).round(), 0.001));
      }
    });

    test('sparse times are a subset of the dense grid, ≤16', () {
      for (final duration in [30.0, 240.0, 3600.0, 7200.0]) {
        final dense = fingerprintSampleTimes(duration).toSet();
        final sparse = sparseSampleTimes(duration);
        expect(sparse.length, lessThanOrEqualTo(sparseSampleCount));
        expect(sparse.every(dense.contains), isTrue, reason: '$duration');
      }
    });
  });

  group('frame hash', () {
    test('same picture identical, inverted far, blank weak', () {
      final a = frameSampleFromRgb(
          0, 64, 36, rgbFrame(64, 36, (x, y) => (x * 4 + y * 2) % 256));
      final b = frameSampleFromRgb(
          0, 64, 36, rgbFrame(64, 36, (x, y) => (x * 4 + y * 2) % 256));
      final inverted = frameSampleFromRgb(
          0, 64, 36, rgbFrame(64, 36, (x, y) => 255 - ((x * 4 + y * 2) % 256)));
      expect(hammingHex(a.hash, b.hash), 0);
      expect(hammingHex(a.hash, inverted.hash), greaterThan(60));
      expect(a.weak, isFalse);
      final black =
          frameSampleFromRgb(0, 32, 18, rgbFrame(32, 18, (_, __) => 0));
      expect(black.weak, isTrue);
    });

    test('letterbox bars do not change the hash much', () {
      final plain = frameSampleFromRgb(
          0, 64, 36, rgbFrame(64, 36, (x, y) => (x * 3 + y * 5) % 256));
      final boxed = frameSampleFromRgb(
          0,
          64,
          36,
          rgbFrame(64, 36, (x, y) => (x * 3 + y * 5) % 256,
              barTop: 6, barBottom: 6));
      expect(hammingHex(plain.hash, boxed.hash), lessThanOrEqualTo(26));
    });
  });

  group('matching thresholds (WMP bar)', () {
    test('re-encoded same-length duplicate confirms', () {
      final a = fakeVideo('/v/a.mp4', duration: 240, firstFrame: 0);
      final b = fakeVideo('/v/b.mp4',
          duration: 240, firstFrame: 0, width: 640, height: 360);
      final match = matchFingerprints(a, b);
      expect(match, isNotNull);
      expect(match!.kind, DuplicateKind.sameContent);
      expect(match.confirmed, isTrue);
    });

    test('longer contains shorter with offset', () {
      final shorter = fakeVideo('/v/short.mp4', duration: 240, firstFrame: 10);
      final longerSamples = <FrameSample>[
        for (var i = 0; i < 10; i++)
          FrameSample(
              t: (i + 1) * 4,
              hash: 'aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa',
              color: 'aaaaaaaaaaaa'),
        for (final s in shorter.samples)
          FrameSample(t: s.t + 40, hash: s.hash, color: s.color),
        for (var i = 0; i < 10; i++)
          FrameSample(
              t: 284 + i * 4,
              hash: 'bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb',
              color: 'bbbbbbbbbbbb'),
      ];
      final longer = VideoFingerprint(
        path: '/v/long.mp4',
        name: 'long.mp4',
        size: shorter.size,
        mtimeMs: 1,
        durationSec: 320,
        width: 1920,
        height: 1080,
        lastSeenMs: 1,
        quickHash: '',
        samples: longerSamples,
        denseComplete: true,
      );
      final match = matchFingerprints(shorter, longer);
      expect(match, isNotNull);
      expect(match!.kind, DuplicateKind.contained);
      expect(match.shorter.name, 'short.mp4');
      expect(match.offsetSec, closeTo(40, 3));
    });

    test('shared opening only is not a duplicate', () {
      final a = fakeVideo('/v/ep1.mp4', duration: 1440, firstFrame: 0);
      final bSamples = <FrameSample>[
        ...a.samples.where((s) => s.t <= 90),
        for (var i = 0; i < 330; i++)
          FrameSample(
            t: 96 + i * 4,
            hash: (i * 7919).toRadixString(16).padLeft(32, 'f'),
            color: '123456789abc',
          ),
      ];
      final b = VideoFingerprint(
        path: '/v/ep2.mp4',
        name: 'ep2.mp4',
        size: a.size,
        mtimeMs: 1,
        durationSec: 1440,
        width: 1920,
        height: 1080,
        lastSeenMs: 1,
        quickHash: '',
        samples: bSamples,
        denseComplete: true,
      );
      expect(matchFingerprints(a, b), isNull);
      // Sparse stage must not confirm it either (span check).
      expect(
        sparseCandidate(a.sparseView(), b.sparseView()),
        isNull,
      );
    });

    test('different videos do not match at any stage', () {
      final a = fakeVideo('/v/a.mp4', duration: 240, firstFrame: 0);
      final b = fakeVideo('/v/b.mp4', duration: 240, firstFrame: 10000);
      expect(matchFingerprints(a, b), isNull);
      expect(sparseCandidate(a.sparseView(), b.sparseView()), isNull);
    });

    test('sparse candidate still finds a contained pair', () {
      final shorter = fakeVideo('/v/short.mp4', duration: 240, firstFrame: 8);
      final longer = fakeVideo('/v/long.mp4', duration: 480, firstFrame: 0);
      // Shorter content sits in the longer at +32s, on the
      // absolute sparse grid of both durations.
      expect(
        sparseCandidate(shorter.sparseView(), longer.sparseView()),
        isNotNull,
      );
    });
  });

  group('bucket index', () {
    test('proposes duplicate pairs without proposing strangers', () {
      final records = [
        fakeVideo('/v/a.mp4', duration: 240, firstFrame: 0),
        fakeVideo('/v/b.mp4', duration: 240, firstFrame: 0),
        fakeVideo('/v/c.mp4', duration: 240, firstFrame: 50000),
        fakeVideo('/v/d.mp4', duration: 480, firstFrame: 90000),
      ];
      final index = FingerprintIndex(records);
      expect(index.candidateIndices(records[0]), contains(1));
      expect(index.candidateIndices(records[0]), isNot(contains(2)));
      expect(index.candidateIndices(records[2]), isNot(contains(0)));
    });
  });

  group('grouping and delete suggestion', () {
    test('confirmed duplicate pre-selected, better quality not', () {
      final keep = fakeVideo('/v/keep.mp4', duration: 240, firstFrame: 0);
      final dup = fakeVideo('/v/dup.mp4',
          duration: 240, firstFrame: 0, width: 640, height: 360);
      final match = matchFingerprints(keep, dup)!;
      final groups = groupDuplicates([keep, dup], [match]);
      expect(groups.single.keepPath, '/v/keep.mp4');
      expect(groups.single.suggestedDeletePaths, {'/v/dup.mp4'});
    });

    test('suspected edge never pre-selects', () {
      final a = fakeVideo('/v/a.mp4', duration: 240, firstFrame: 0);
      final b = fakeVideo('/v/b.mp4', duration: 240, firstFrame: 0);
      final suspected = DuplicateMatch(
        shorter: a,
        longer: b,
        kind: DuplicateKind.suspected,
        coverage: 0.55,
        matched: 30,
        usable: 59,
        span: 0.9,
        offsetSec: 0,
        scale: 1,
        meanDistance: 10,
      );
      final groups = groupDuplicates([a, b], [suspected]);
      expect(groups.single.suggestedDeletePaths, isEmpty);
    });
  });

  group('history binary format', () {
    test('round-trips records, flags and ignored pairs', () {
      final record = fakeVideo('/v/影片 a.mp4', duration: 240, firstFrame: 0)
          .copyWith(previewKey: 'abc123', previewBytes: 43210);
      final sparse =
          fakeVideo('/v/b.mp4', duration: 120, firstFrame: 7, denseComplete: false);
      final history = DedupHistory(
        records: [record, sparse],
        ignored: {'x~y'},
      );
      final decoded = decodeHistory(encodeHistory(history));
      expect(decoded.records.length, 2);
      final first = decoded.records.first;
      expect(first.path, '/v/影片 a.mp4');
      expect(first.denseComplete, isTrue);
      expect(first.previewKey, 'abc123');
      expect(first.previewBytes, 43210);
      expect(first.samples.length, record.samples.length);
      expect(first.samples.first.hash, record.samples.first.hash);
      expect(first.samples.first.color, record.samples.first.color);
      expect(first.samples.first.t, closeTo(record.samples.first.t, 0.001));
      expect(decoded.records.last.denseComplete, isFalse);
      expect(decoded.ignoredPairs, {'x~y'});
    });

    test('dense record is a few KB', () {
      final record =
          fakeVideo('/v/a.mp4', duration: 3600, firstFrame: 0, frameStep: 40);
      final bytes = encodeHistory(DedupHistory(records: [record])).length;
      // 90 samples * 27B + header/checksum.
      expect(bytes, lessThan(4096));
    });

    test('corrupt file is moved to .bak and reported', () async {
      final dir = await Directory.systemTemp.createTemp('wvt-hist-');
      addTearDown(() => dir.delete(recursive: true));
      final store = DedupHistoryStore(dir);
      await store.historyFile.writeAsBytes([1, 2, 3, 4, 5]);
      final loaded = await store.load();
      expect(loaded.corrupted, isTrue);
      expect(loaded.history.records, isEmpty);
      expect(await File('${store.historyFile.path}.bak').exists(), isTrue);
    });

    test('prune drops oldest, protects current scan', () {
      final history = DedupHistory(records: [
        for (var i = 0; i < 5; i++)
          fakeVideo('/v/$i.mp4', duration: 120, firstFrame: i * 100)
              .copyWith(lastSeenMs: 1000 + i),
      ]);
      final pruned = history.prune(
        maxRecords: 3,
        maxBytes: 1 << 30,
        protectPaths: {'/v/0.mp4'},
      );
      expect(history.records.length, 3);
      expect(history.records.any((r) => r.path == '/v/0.mp4'), isTrue);
      expect(pruned.length, 2);
    });
  });

  group('ppm parsing', () {
    test('parses P6 with comments', () {
      final header = 'P6\n# comment\n2 1\n255\n'.codeUnits;
      final bytes = Uint8List.fromList(
          [...header, 255, 0, 0, 0, 255, 0]);
      final ppm = parsePpm(bytes);
      expect(ppm, isNotNull);
      expect(ppm!.width, 2);
      expect(ppm.height, 1);
      expect(ppm.rgb, [255, 0, 0, 0, 255, 0]);
      expect(parsePpm(Uint8List.fromList([1, 2, 3])), isNull);
    });
  });

  group('crop logic', () {
    test('detects symmetric side bars', () {
      // 320x180, 60px bars each side (18.75%).
      final frame = rgbFrame(320, 180, (x, y) => 60 + (x + y) % 160,
          barLeft: 60, barRight: 60);
      final measured = detectBordersFromRgb(320, 180, frame);
      expect(measured, isNotNull);
      expect(measured!.left, closeTo(60 / 320, 0.01));
      expect(measured.right, closeTo(60 / 320, 0.01));
    });

    test('no bars or portrait returns null', () {
      final frame = rgbFrame(320, 180, (x, y) => 60 + (x + y) % 160);
      expect(detectBordersFromRgb(320, 180, frame), isNull);
      final portrait = rgbFrame(180, 320, (x, y) => 120);
      expect(detectBordersFromRgb(180, 320, portrait), isNull);
    });

    test('consistent measurements auto-select, inconsistent review', () {
      final good = [
        for (var i = 0; i < 13; i++) (left: 0.1875, right: 0.1875),
      ];
      final decision =
          decideCrop(good, durationSec: 60, width: 1920, height: 1080);
      expect(decision.kind, CropKind.auto);
      expect(decision.selected, isTrue);

      final shaky = [
        for (var i = 0; i < 13; i++)
          (left: i.isEven ? 0.1 : 0.25, right: i.isEven ? 0.25 : 0.1),
      ];
      final review =
          decideCrop(shaky, durationSec: 60, width: 1920, height: 1080);
      expect(review.kind, CropKind.review);
      expect(review.selected, isFalse);
    });

    test('crop pixels are even-aligned', () {
      final decision = CropDecision(left: 0.1875, right: 0.1875);
      final crop = cropPixels(decision, 1920);
      expect(crop.x % 2, 0);
      expect(crop.w % 2, 0);
      expect(crop.x + crop.w, lessThanOrEqualTo(1920));
    });

    test('export args keep only first video/audio, no subtitles', () {
      final args = buildCropArgs(
        inputPath: 'in.mkv',
        outputPath: 'out.mp4',
        encoder: 'libx264',
        encoderOptions: const ['-preset', 'medium', '-crf', '20'],
        cropX: 360,
        cropW: 1200,
        height: 1080,
        hasAudio: true,
      );
      expect(args, contains('0:v:0'));
      expect(args, contains('0:a:0'));
      expect(args.any((a) => a.contains('0:s')), isFalse);
      expect(args.join(' '), contains('crop=1200:1080:360:0'));
    });
  });
}
