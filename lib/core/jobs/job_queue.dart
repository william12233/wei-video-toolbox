/// The shared job queue every tool submits work to.
///
/// Copy-class jobs (remux / mux / cut) are disk-bound and run
/// [copyConcurrency] at a time; encode-class jobs run
/// [encodeConcurrency] at a time. A failing job never stops the
/// batch. Outputs go to a temp file, are verified, then renamed
/// into place — a cancelled or failed job leaves no half-file,
/// and the original is never overwritten.
library;

import 'dart:async';
import 'dart:io';

import 'package:material_ui/material_ui.dart';

import '../engine/process_runner.dart';
import '../fs/output_naming.dart';

enum JobKind { copy, encode }

enum JobStatus { queued, running, done, failed, cancelled }

class JobContext {
  JobContext(this._job);
  final Job _job;

  void progress(double fraction) => _job._setProgress(fraction);
  void log(String line) => _job._appendLog(line);
  bool get cancelRequested => _job._cancelRequested;

  /// Register the running engine process so cancel kills it.
  void attach(RunningProcess process) => _job._attach(process);
}

typedef JobRun = Future<String?> Function(JobContext ctx);

class Job {
  Job({
    required this.id,
    required this.title,
    required this.kind,
    required this.run,
    this.outputDir,
  });

  final String id;
  final String title;
  final JobKind kind;
  final JobRun run;
  final String? outputDir;

  JobStatus status = JobStatus.queued;
  double? progressFraction;
  EngineError? error;
  String? errorDetail;
  String? outputPath;
  final StringBuffer _log = StringBuffer();
  bool _cancelRequested = false;
  RunningProcess? _running;
  final _listeners = <void Function()>[];

  String get log => _log.toString();
  bool get isFinished =>
      status == JobStatus.done ||
      status == JobStatus.failed ||
      status == JobStatus.cancelled;

  void addListener(void Function() fn) => _listeners.add(fn);
  void removeListener(void Function() fn) => _listeners.remove(fn);
  void _notify() {
    for (final fn in List.of(_listeners)) {
      fn();
    }
  }

  void _setProgress(double fraction) {
    progressFraction = fraction.clamp(0.0, 1.0);
    _notify();
  }

  void _appendLog(String line) {
    _log.writeln(line);
    // Keep the log bounded; the tail is what matters.
    if (_log.length > 200000) {
      final tail = _log.toString().substring(_log.length - 100000);
      _log
        ..clear()
        ..write(tail);
    }
  }

  void _attach(RunningProcess process) {
    _running = process;
    if (_cancelRequested) process.cancel();
  }

  Future<void> cancel() async {
    _cancelRequested = true;
    await _running?.cancel();
    _notify();
  }
}

class JobQueue extends ChangeNotifier {
  JobQueue({this.copyConcurrency = 2, this.encodeConcurrency = 1});

  int copyConcurrency;
  int encodeConcurrency;

  final List<Job> jobs = [];
  int _seq = 0;

  String nextId() => 'job${++_seq}';

  Job submit({
    required String title,
    required JobKind kind,
    required JobRun run,
    String? outputDir,
  }) {
    final job = Job(
      id: nextId(),
      title: title,
      kind: kind,
      run: run,
      outputDir: outputDir,
    );
    job.addListener(notifyListeners);
    jobs.add(job);
    notifyListeners();
    _pump();
    return job;
  }

  int _runningOf(JobKind kind) =>
      jobs.where((j) => j.kind == kind && j.status == JobStatus.running).length;

  void _pump() {
    for (final job in jobs) {
      if (job.status != JobStatus.queued) continue;
      final limit =
          job.kind == JobKind.copy ? copyConcurrency : encodeConcurrency;
      if (_runningOf(job.kind) >= limit) continue;
      _start(job);
    }
  }

  Future<void> _start(Job job) async {
    job.status = JobStatus.running;
    notifyListeners();
    try {
      job.outputPath = await job.run(JobContext(job));
      job.status = job._cancelRequested ? JobStatus.cancelled : JobStatus.done;
      if (job.status == JobStatus.done) job.progressFraction = 1;
    } on EngineException catch (e) {
      job.error = e.error;
      job.errorDetail = e.detail;
      job._appendLog(e.log);
      job.status = e.error == EngineError.cancelled || job._cancelRequested
          ? JobStatus.cancelled
          : JobStatus.failed;
    } catch (e) {
      job.error = EngineError.unknown;
      job._appendLog('$e');
      job.status =
          job._cancelRequested ? JobStatus.cancelled : JobStatus.failed;
    }
    notifyListeners();
    _pump();
  }

  Future<void> cancelJob(Job job) async {
    if (job.status == JobStatus.queued) {
      job._cancelRequested = true;
      job.status = JobStatus.cancelled;
      notifyListeners();
      return;
    }
    await job.cancel();
  }

  void clearFinished() {
    jobs.removeWhere((j) => j.isFinished);
    notifyListeners();
  }

  bool get hasRunning => jobs.any((j) => j.status == JobStatus.running);
}

/// Run [produce] writing to a temp file beside [finalPath],
/// verify with [verify], then rename into place. On any failure
/// the temp file is removed. Returns the final path (which may
/// gain a numeric suffix if a collision appeared meanwhile).
Future<String> produceVerifiedOutput({
  required JobContext ctx,
  required String jobId,
  required String finalPath,
  required int? estimatedBytes,
  required Future<void> Function(String tempPath) produce,
  required Future<bool> Function(String tempPath) verify,
}) async {
  final dir = dirName(finalPath);
  await Directory(dir).create(recursive: true);
  if (estimatedBytes != null) {
    final free = await freeSpaceBytes(dir);
    if (free != null && free < estimatedBytes) {
      throw EngineException(EngineError.diskFull, 'free=$free');
    }
  }
  final tempPath = tempOutputPath(finalPath, jobId);
  try {
    await produce(tempPath);
    if (ctx.cancelRequested) {
      throw EngineException(EngineError.cancelled, '');
    }
    final ok = await verify(tempPath);
    if (!ok) {
      throw EngineException(EngineError.verifyFailed, tempPath);
    }
    // Re-check collision at rename time; never overwrite.
    var target = finalPath;
    if (File(target).existsSync()) {
      target = uniqueOutputPath(
        dir,
        baseNameNoExt(finalPath),
        fileExtension(finalPath),
      );
    }
    await File(tempPath).rename(target);
    return target;
  } catch (_) {
    try {
      final temp = File(tempPath);
      if (await temp.exists()) await temp.delete();
    } catch (_) {
      // Temp cleanup is best-effort; the original error below
      // is the one the user sees.
    }
    rethrow;
  }
}
