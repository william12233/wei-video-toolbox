/// Keyframe time list via ffprobe packet flags.
///
/// Packets are streamed line by line (no decode), so even a
/// multi-hour file stays cheap: only keyframe times are kept.
/// The caller can abandon the read at any time via the
/// generation check; the process is killed, never left running.
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import '../engine/engine_locator.dart';
import '../engine/process_runner.dart';

const double _eps = 0.001;

class KeyframeCollector {
  final List<double> _times = [];

  void addLine(String line) {
    final comma = line.indexOf(',');
    if (comma <= 0) return;
    final flags = line.substring(comma + 1);
    if (!flags.contains('K')) return;
    final t = double.tryParse(line.substring(0, comma));
    if (t != null && t >= 0) _times.add(t);
  }

  List<double> finish() {
    _times.sort();
    final out = <double>[];
    for (final t in _times) {
      if (out.isEmpty || (t - out.last).abs() > _eps) out.add(t);
    }
    return out;
  }
}

class KeyframeProbe {
  KeyframeProbe._();

  /// All video keyframe times in [path], ascending. Throws
  /// [EngineException] when ffprobe is missing or fails.
  /// [isCancelled] is polled while streaming; when it turns
  /// true the process is killed and an empty list returns.
  static Future<List<double>> keyframes(
    String path, {
    bool Function()? isCancelled,
  }) async {
    final exe = EngineLocator.locate(Engine.ffprobe);
    if (exe == null) {
      throw EngineException(EngineError.engineMissing, '', 'ffprobe');
    }
    Process process;
    try {
      process = await Process.start(exe, [
        '-hide_banner',
        '-v',
        'error',
        '-select_streams',
        'v:0',
        '-show_entries',
        'packet=pts_time,flags',
        '-of',
        'csv=p=0',
        path,
      ]);
    } on ProcessException catch (e) {
      throw EngineException(EngineError.engineMissing, '$e', exe);
    }
    final collector = KeyframeCollector();
    final stderrBuf = StringBuffer();
    final stderrDone = process.stderr
        .transform(utf8.decoder)
        .listen(stderrBuf.write)
        .asFuture<void>();
    var cancelled = false;
    try {
      await for (final line in process.stdout
          .transform(utf8.decoder)
          .transform(const LineSplitter())) {
        collector.addLine(line);
        if (isCancelled?.call() ?? false) {
          cancelled = true;
          process.kill(ProcessSignal.sigkill);
          break;
        }
      }
    } finally {
      await process.exitCode;
      await stderrDone;
    }
    if (cancelled) return const [];
    final times = collector.finish();
    if (times.isEmpty) {
      throw EngineException(
        EngineError.fileDamaged,
        stderrBuf.toString(),
        path,
      );
    }
    return times;
  }
}
