/// ffmpeg frame extraction for fingerprints and contact
/// sheets. Each sample is one input-seeked single frame decoded
/// to PPM (raw RGB, no JPEG round-trip); the actual frame pts
/// is read back from showinfo and stored with the hash, so
/// keyframe-seek time error is recorded, not hidden. Modern
/// ffmpeg input seek is frame-accurate (it discards up to the
/// requested timestamp), which the aligned verification relies
/// on.
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import '../../core/crash_log.dart';
import '../../core/engine/engine_locator.dart';
import 'dedup_history.dart';
import 'dedup_logic.dart';

String? _ffmpeg() => EngineLocator.locate(Engine.ffmpeg);

/// Parse a binary PPM (P6) image. Returns null on garbage.
({int width, int height, Uint8List rgb})? parsePpm(Uint8List bytes) {
  var pos = 0;
  String? token() {
    // Skip whitespace and comments.
    while (pos < bytes.length) {
      final c = bytes[pos];
      if (c == 0x23) {
        // '#': comment to end of line.
        while (pos < bytes.length && bytes[pos] != 0x0a) {
          pos++;
        }
      } else if (c == 0x20 || c == 0x09 || c == 0x0a || c == 0x0d) {
        pos++;
      } else {
        break;
      }
    }
    final start = pos;
    while (pos < bytes.length &&
        bytes[pos] != 0x20 &&
        bytes[pos] != 0x09 &&
        bytes[pos] != 0x0a &&
        bytes[pos] != 0x0d) {
      pos++;
    }
    if (start == pos) return null;
    return ascii.decode(bytes.sublist(start, pos));
  }

  if (token() != 'P6') return null;
  final width = int.tryParse(token() ?? '');
  final height = int.tryParse(token() ?? '');
  final maxVal = int.tryParse(token() ?? '');
  if (width == null || height == null || maxVal == null) return null;
  if (width <= 0 || height <= 0 || maxVal != 255) return null;
  pos++; // single whitespace after maxval
  final need = width * height * 3;
  if (pos + need > bytes.length) return null;
  return (
    width: width,
    height: height,
    rgb: Uint8List.sublistView(bytes, pos, pos + need),
  );
}

/// Run ffmpeg collecting binary stdout; null on failure,
/// timeout or cancellation.
Future<({Uint8List stdout, String stderr})?> _runBinary(
  List<String> args, {
  required bool Function() isCancelled,
  Duration timeout = const Duration(seconds: 30),
}) async {
  final exe = _ffmpeg();
  if (exe == null) return null;
  Process process;
  try {
    process = await Process.start(exe, args);
  } catch (e, st) {
    CrashLog.write('dedup frame extraction start failed', e, st);
    return null;
  }
  final outChunks = <List<int>>[];
  final errBuf = StringBuffer();
  final outDone = process.stdout.listen(outChunks.add).asFuture<void>();
  final errDone = process.stderr
      .transform(utf8.decoder)
      .listen(errBuf.write)
      .asFuture<void>();
  var killed = false;
  final timer = Timer.periodic(const Duration(milliseconds: 150), (timer) {
    if (isCancelled()) {
      killed = true;
      process.kill(ProcessSignal.sigkill);
      timer.cancel();
    }
  });
  int code;
  try {
    code = await process.exitCode.timeout(timeout, onTimeout: () {
      killed = true;
      process.kill(ProcessSignal.sigkill);
      return -1;
    });
  } finally {
    timer.cancel();
  }
  await Future.wait([outDone, errDone]).timeout(
    const Duration(seconds: 2),
    onTimeout: () => <void>[],
  );
  if (killed || code != 0) return null;
  final total = outChunks.fold<int>(0, (sum, c) => sum + c.length);
  final stdout = Uint8List(total);
  var offset = 0;
  for (final chunk in outChunks) {
    stdout.setRange(offset, offset + chunk.length, chunk);
    offset += chunk.length;
  }
  return (stdout: stdout, stderr: errBuf.toString());
}

final _ptsPattern = RegExp(r'pts_time:([0-9]+(?:\.[0-9]+)?)');

/// Extract one frame at [t] scaled to fit [box]x[box], as raw
/// RGB plus the actual frame timestamp.
Future<({double actualT, int width, int height, Uint8List rgb})?>
    extractFrameRgb(
  String path,
  double t, {
  required bool Function() isCancelled,
  int box = 160,
}) async {
  final result = await _runBinary(
    [
      '-hide_banner',
      '-nostdin',
      '-loglevel',
      'info',
      '-copyts',
      '-ss',
      t.toStringAsFixed(3),
      '-i',
      path,
      '-frames:v',
      '1',
      '-vf',
      'scale=$box:$box:force_original_aspect_ratio=decrease,showinfo',
      '-f',
      'image2pipe',
      '-vcodec',
      'ppm',
      '-',
    ],
    isCancelled: isCancelled,
  );
  if (result == null) return null;
  final ppm = parsePpm(result.stdout);
  if (ppm == null) return null;
  final pts = _ptsPattern.firstMatch(result.stderr);
  final actualT = pts == null ? t : (double.tryParse(pts.group(1)!) ?? t);
  return (actualT: actualT, width: ppm.width, height: ppm.height, rgb: ppm.rgb);
}

/// Extract fingerprint samples at [times], [concurrency] ffmpeg
/// processes at a time. Failed samples are simply absent.
Future<List<FrameSample>> extractSamples(
  String path,
  List<double> times, {
  required int concurrency,
  required bool Function() isCancelled,
  void Function()? onSampleDone,
}) async {
  final results = List<FrameSample?>.filled(times.length, null);
  var next = 0;
  Future<void> worker() async {
    while (!isCancelled()) {
      final index = next++;
      if (index >= times.length) return;
      final frame =
          await extractFrameRgb(path, times[index], isCancelled: isCancelled);
      if (frame != null) {
        results[index] = frameSampleFromRgb(
          frame.actualT,
          frame.width,
          frame.height,
          frame.rgb,
        );
      }
      onSampleDone?.call();
    }
  }

  final workers = concurrency.clamp(1, 8);
  await Future.wait([for (var i = 0; i < workers; i++) worker()]);
  final out = results.whereType<FrameSample>().toList()
    ..sort((a, b) => a.t.compareTo(b.t));
  return out;
}

/// Extract frames at exact content [times] for aligned
/// verification, index-aligned with [times] (null = failed).
Future<List<FrameSample?>> extractAtTimes(
  String path,
  List<double> times, {
  required int concurrency,
  required bool Function() isCancelled,
}) async {
  final results = List<FrameSample?>.filled(times.length, null);
  var next = 0;
  Future<void> worker() async {
    while (!isCancelled()) {
      final index = next++;
      if (index >= times.length) return;
      final frame =
          await extractFrameRgb(path, times[index], isCancelled: isCancelled);
      if (frame != null) {
        // Aligned scoring pairs by index; keep the requested
        // content time as the sample time.
        results[index] = frameSampleFromRgb(
          times[index],
          frame.width,
          frame.height,
          frame.rgb,
        );
      }
    }
  }

  final workers = concurrency.clamp(1, 8);
  await Future.wait([for (var i = 0; i < workers; i++) worker()]);
  return results;
}

/// Representative contact-sheet frames (JPEG bytes) spread over
/// the video, for eyeball comparison against history records.
Future<List<Uint8List>> extractContactFrames(
  String path,
  double durationSec, {
  required int concurrency,
  required bool Function() isCancelled,
}) async {
  if (durationSec <= 0) return const [];
  final times = [
    for (var i = 0; i < contactSheetFrames; i++)
      durationSec * (0.08 + 0.84 * i / (contactSheetFrames - 1)),
  ];
  final results = List<Uint8List?>.filled(times.length, null);
  var next = 0;
  Future<void> worker() async {
    while (!isCancelled()) {
      final index = next++;
      if (index >= times.length) return;
      final result = await _runBinary(
        [
          '-hide_banner',
          '-nostdin',
          '-loglevel',
          'error',
          '-ss',
          times[index].toStringAsFixed(3),
          '-i',
          path,
          '-frames:v',
          '1',
          '-vf',
          'scale=192:-2',
          '-q:v',
          '6',
          '-f',
          'image2pipe',
          '-vcodec',
          'mjpeg',
          '-',
        ],
        isCancelled: isCancelled,
      );
      if (result != null && result.stdout.isNotEmpty) {
        results[index] = result.stdout;
      }
    }
  }

  final workers = concurrency.clamp(1, 8);
  await Future.wait([for (var i = 0; i < workers; i++) worker()]);
  return results.whereType<Uint8List>().toList();
}

/// One representative frame (JPEG) for crop preview.
Future<Uint8List?> extractPreviewJpeg(
  String path,
  double t, {
  required bool Function() isCancelled,
  int width = 640,
}) async {
  final result = await _runBinary(
    [
      '-hide_banner',
      '-nostdin',
      '-loglevel',
      'error',
      '-ss',
      t.toStringAsFixed(3),
      '-i',
      path,
      '-frames:v',
      '1',
      '-vf',
      'scale=$width:-2',
      '-q:v',
      '5',
      '-f',
      'image2pipe',
      '-vcodec',
      'mjpeg',
      '-',
    ],
    isCancelled: isCancelled,
  );
  if (result == null || result.stdout.isEmpty) return null;
  return result.stdout;
}
