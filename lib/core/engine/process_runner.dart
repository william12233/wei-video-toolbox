/// External process execution with progress parsing, cancel
/// (kills the whole process tree), and plain-language error
/// classification. Pure parsing/classification helpers are
/// top-level so unit tests can import them directly.
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';

/// Plain-language error categories shown to the user. The raw
/// engine output is kept in the job log for reporting.
enum EngineError {
  unknown,
  fileDamaged,
  codecUnsupported,
  diskFull,
  permission,
  engineMissing,
  verifyFailed,
  cancelled,
  sourceMissing,
}

class EngineException implements Exception {
  EngineException(this.error, this.log, [this.detail]);
  final EngineError error;
  final String log;
  final String? detail;
  @override
  String toString() => 'EngineException($error, $detail)';
}

/// Classify raw engine stderr into a plain-language category.
EngineError classifyEngineError(String stderr, int exitCode) {
  final s = stderr.toLowerCase();
  if (s.contains('no space left') ||
      s.contains('not enough space') ||
      s.contains('disk full')) {
    return EngineError.diskFull;
  }
  if (s.contains('permission denied') ||
      s.contains('access is denied') ||
      s.contains('operation not permitted')) {
    return EngineError.permission;
  }
  if (s.contains('no such file') ||
      s.contains('does not exist') ||
      s.contains('could not open') && s.contains('input')) {
    return EngineError.sourceMissing;
  }
  if (s.contains('could not find tag for codec') ||
      s.contains('not supported in') ||
      s.contains('unsupported codec') ||
      s.contains('codec not currently supported') ||
      s.contains('cannot be written') ||
      s.contains('is not supported')) {
    return EngineError.codecUnsupported;
  }
  if (s.contains('invalid data') ||
      s.contains('moov atom not found') ||
      s.contains('error reading') ||
      s.contains('truncated') ||
      s.contains('invalid argument')) {
    return EngineError.fileDamaged;
  }
  return EngineError.unknown;
}

/// Parse an ffmpeg `-progress` block value `out_time_ms=...`
/// (microseconds despite the name) into a 0..1 fraction.
double? ffmpegProgressFraction(String line, double? totalSeconds) {
  if (totalSeconds == null || totalSeconds <= 0) return null;
  final m = RegExp(r'out_time_(?:ms|us)=(\d+)').firstMatch(line);
  if (m == null) return null;
  final micros = int.parse(m.group(1)!);
  final fraction = micros / 1e6 / totalSeconds;
  return fraction.clamp(0.0, 1.0);
}

/// Parse mkvmerge progress output (`Progress: 42%`).
double? mkvmergeProgressFraction(String line) {
  final m = RegExp(r'Progress:\s*(\d+)%').firstMatch(line);
  if (m == null) return null;
  return (int.parse(m.group(1)!) / 100).clamp(0.0, 1.0);
}

class ProcessResult2 {
  ProcessResult2(this.exitCode, this.stdout, this.stderr);
  final int exitCode;
  final String stdout;
  final String stderr;
}

/// A running engine process that can be cancelled.
class RunningProcess {
  RunningProcess(this._process, this._done);
  final Process _process;
  final Future<ProcessResult2> _done;
  bool _cancelled = false;
  bool get cancelled => _cancelled;
  Future<ProcessResult2> get done => _done;

  Future<void> cancel() async {
    _cancelled = true;
    final pid = _process.pid;
    try {
      if (Platform.isWindows) {
        // Kill the whole tree: engines may spawn children.
        await Process.run('taskkill', ['/PID', '$pid', '/T', '/F']);
      } else {
        _process.kill(ProcessSignal.sigterm);
        await Future<void>.delayed(const Duration(milliseconds: 300));
        _process.kill(ProcessSignal.sigkill);
      }
    } catch (_) {
      // taskkill itself failed (process may already be gone);
      // fall back to killing the direct child.
      _process.kill(ProcessSignal.sigkill);
    }
  }
}

class ProcessRunner {
  ProcessRunner._();

  /// Start [exe] with [args]. [onLine] receives every stdout and
  /// stderr line (for progress parsing). Throws [EngineException]
  /// with [EngineError.engineMissing] when the binary is absent.
  static Future<RunningProcess> start(
    String exe,
    List<String> args, {
    void Function(String line)? onLine,
  }) async {
    Process process;
    try {
      process = await Process.start(exe, args);
    } on ProcessException catch (e) {
      throw EngineException(EngineError.engineMissing, '$e', exe);
    }
    final stdoutBuf = StringBuffer();
    final stderrBuf = StringBuffer();
    final stdoutDone = process.stdout
        .transform(utf8.decoder)
        .transform(const LineSplitter())
        .listen((line) {
      stdoutBuf.writeln(line);
      onLine?.call(line);
    }).asFuture<void>();
    final stderrDone = process.stderr
        .transform(utf8.decoder)
        .transform(const LineSplitter())
        .listen((line) {
      stderrBuf.writeln(line);
      onLine?.call(line);
    }).asFuture<void>();
    final done = () async {
      final code = await process.exitCode;
      await Future.wait([stdoutDone, stderrDone]);
      return ProcessResult2(code, stdoutBuf.toString(), stderrBuf.toString());
    }();
    return RunningProcess(process, done);
  }

  /// Run to completion; throws [EngineException] on non-zero
  /// exit (mkvmerge exit code 1 is warnings only — pass
  /// [okExitCodes] to accept it).
  static Future<ProcessResult2> run(
    String exe,
    List<String> args, {
    void Function(String line)? onLine,
    Set<int> okExitCodes = const {0},
    void Function(RunningProcess)? onStarted,
  }) async {
    final running = await start(exe, args, onLine: onLine);
    onStarted?.call(running);
    final result = await running.done;
    if (running.cancelled) {
      throw EngineException(EngineError.cancelled, result.stderr);
    }
    if (!okExitCodes.contains(result.exitCode)) {
      throw EngineException(
        classifyEngineError(result.stderr, result.exitCode),
        result.stderr,
      );
    }
    return result;
  }
}
