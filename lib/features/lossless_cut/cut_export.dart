/// Cut export job bodies: segment extraction and merge,
/// running on the shared job queue (progress / cancel / temp
/// file + verified atomic rename / never overwrite).
library;

import 'dart:io';

import '../../core/engine/engine_locator.dart';
import '../../core/engine/process_runner.dart';
import '../../core/fs/output_naming.dart';
import '../../core/jobs/job_queue.dart';
import '../../core/probe/media_probe.dart';
import 'cut_logic.dart';

String _ffmpeg() {
  final exe = EngineLocator.locate(Engine.ffmpeg);
  if (exe == null) {
    throw EngineException(EngineError.engineMissing, '', 'ffmpeg');
  }
  return exe;
}

int _mappedTrackCount(MediaInfo info, String container) {
  return info.tracks.where((t) {
    return t.type == TrackType.video ||
        t.type == TrackType.audio ||
        t.type == TrackType.subtitle ||
        (t.type == TrackType.attachment && container == 'mkv');
  }).length;
}

Future<void> _runFfmpeg(
  JobContext ctx,
  List<String> args,
  double totalSeconds,
  void Function(double fraction) onFraction,
) async {
  await ProcessRunner.run(
    _ffmpeg(),
    args,
    onStarted: ctx.attach,
    onLine: (line) {
      ctx.log(line);
      final f = ffmpegProgressFraction(line, totalSeconds);
      if (f != null) onFraction(f);
    },
  );
  if (ctx.cancelRequested) {
    throw EngineException(EngineError.cancelled, '');
  }
}

/// Cut one segment into [workDir], returning the wanted segment
/// file. Neighbour segment files are removed.
Future<File> _extractSegment({
  required JobContext ctx,
  required Directory workDir,
  required String inputPath,
  required MediaInfo info,
  required AlignedSegment aligned,
  required double sourceDuration,
  required String container,
  required void Function(double fraction) onFraction,
}) async {
  final pattern = '${workDir.path}${Platform.pathSeparator}seg%03d.$container';
  await _runFfmpeg(
    ctx,
    buildCutSegmentArgs(
      inputPath: inputPath,
      patternPath: pattern,
      container: container,
      info: info,
      aligned: aligned,
      sourceDuration: sourceDuration,
    ),
    cutReadSeconds(aligned),
    onFraction,
  );
  final wantedIndex = cutWantedSegmentIndex(aligned);
  final wanted = File(
    '${workDir.path}${Platform.pathSeparator}'
    'seg${wantedIndex.toString().padLeft(3, '0')}.$container',
  );
  if (!await wanted.exists() || await wanted.length() == 0) {
    throw EngineException(EngineError.verifyFailed, wanted.path);
  }
  return wanted;
}

Future<Directory> _workDir(String finalPath, String jobId) async {
  final dir = Directory(
    '${dirName(finalPath)}${Platform.pathSeparator}.wvt-cut-$jobId',
  );
  await dir.create(recursive: true);
  return dir;
}

Future<void> _cleanup(Directory dir) async {
  try {
    if (await dir.exists()) await dir.delete(recursive: true);
  } catch (_) {
    // Best-effort temp-dir cleanup after export.
  }
}

int? _estimatedBytes(MediaInfo info, double seconds, double sourceDuration) {
  final size = info.sizeBytes;
  if (size == null || sourceDuration <= 0) return null;
  return (size * seconds / sourceDuration * 1.1).ceil();
}

/// Export one segment as its own file. Returns the final path.
Future<String> exportCutSegment({
  required JobContext ctx,
  required String jobId,
  required String inputPath,
  required MediaInfo info,
  required AlignedSegment aligned,
  required double sourceDuration,
  required String container,
  required String finalPath,
}) {
  return produceVerifiedOutput(
    ctx: ctx,
    jobId: jobId,
    finalPath: finalPath,
    estimatedBytes: _estimatedBytes(
      info,
      aligned.actualDuration,
      sourceDuration,
    ),
    produce: (tempPath) async {
      final work = await _workDir(finalPath, jobId);
      try {
        final wanted = await _extractSegment(
          ctx: ctx,
          workDir: work,
          inputPath: inputPath,
          info: info,
          aligned: aligned,
          sourceDuration: sourceDuration,
          container: container,
          onFraction: (f) => ctx.progress(f * 0.9),
        );
        if (container == 'mp4' || container == 'mov') {
          await _runFfmpeg(
            ctx,
            buildFaststartArgs(
              inputPath: wanted.path,
              outputPath: tempPath,
              info: info,
            ),
            aligned.actualDuration,
            (f) => ctx.progress(0.9 + f * 0.1),
          );
        } else {
          await wanted.copy(tempPath);
          ctx.progress(1);
        }
      } finally {
        await _cleanup(work);
      }
    },
    verify: (tempPath) async {
      final out = await MediaProbe.probe(tempPath);
      if (out.tracks.length != _mappedTrackCount(info, container)) {
        return false;
      }
      return durationMatches(out.durationSeconds, aligned.actualDuration);
    },
  );
}

/// Export all segments merged into one file (concat demuxer,
/// stream copy). Segment stream parameters are verified
/// identical before merging; a mismatch fails plainly instead
/// of producing a broken file.
Future<String> exportCutMerged({
  required JobContext ctx,
  required String jobId,
  required String inputPath,
  required MediaInfo info,
  required List<AlignedSegment> segments,
  required double sourceDuration,
  required String container,
  required String finalPath,
}) {
  final totalDuration = segments.fold<double>(
    0,
    (sum, s) => sum + s.actualDuration,
  );
  return produceVerifiedOutput(
    ctx: ctx,
    jobId: jobId,
    finalPath: finalPath,
    estimatedBytes: _estimatedBytes(info, totalDuration, sourceDuration),
    produce: (tempPath) async {
      final work = await _workDir(finalPath, jobId);
      try {
        final partFiles = <File>[];
        final partInfos = <MediaInfo>[];
        for (var i = 0; i < segments.length; i++) {
          if (ctx.cancelRequested) {
            throw EngineException(EngineError.cancelled, '');
          }
          final partDir = Directory(
            '${work.path}${Platform.pathSeparator}part$i',
          );
          await partDir.create(recursive: true);
          final wanted = await _extractSegment(
            ctx: ctx,
            workDir: partDir,
            inputPath: inputPath,
            info: info,
            aligned: segments[i],
            sourceDuration: sourceDuration,
            container: container,
            onFraction: (f) => ctx.progress(0.8 * (i + f) / segments.length),
          );
          partFiles.add(wanted);
          partInfos.add(await MediaProbe.probe(wanted.path));
        }
        if (!mergeCompatible(partInfos)) {
          throw EngineException(
            EngineError.codecUnsupported,
            'segment stream parameters differ',
          );
        }
        final listFile = File(
          '${work.path}${Platform.pathSeparator}concat.txt',
        );
        await listFile.writeAsString(
          partFiles
              .map((f) => "file '${f.path.replaceAll("'", "'\\''")}'")
              .join('\n'),
        );
        await _runFfmpeg(
          ctx,
          buildConcatArgs(
            listPath: listFile.path,
            outputPath: tempPath,
            container: container,
            info: info,
          ),
          totalDuration,
          (f) => ctx.progress(0.8 + f * 0.2),
        );
      } finally {
        await _cleanup(work);
      }
    },
    verify: (tempPath) async {
      final out = await MediaProbe.probe(tempPath);
      if (out.tracks.length != _mappedTrackCount(info, container)) {
        return false;
      }
      return durationMatches(
        out.durationSeconds,
        totalDuration,
        segments: segments.length,
      );
    },
  );
}
