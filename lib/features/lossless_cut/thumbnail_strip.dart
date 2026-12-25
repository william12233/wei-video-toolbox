/// Timeline thumbnail strip via ffmpeg single-frame extracts.
///
/// Each thumbnail is an input-seeked single frame (decode is
/// frame-accurate for one frame), extracted with limited
/// parallelism and cached on disk keyed by path+size+mtime.
/// Generation is fully asynchronous and cancellable; failure
/// just leaves the plain timeline — never fake thumbnails.
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';

import '../../core/engine/engine_locator.dart';
import '../../core/engine/process_runner.dart';
import '../../core/settings/settings_store.dart';

class TimelineThumbnail {
  const TimelineThumbnail({required this.timeSeconds, required this.file});
  final double timeSeconds;
  final File file;
}

/// How many thumbnails for a given duration (12..40).
int thumbnailCountFor(double durationSeconds) {
  if (durationSeconds <= 0) return 0;
  final n = (durationSeconds / 15).ceil();
  return n < 12 ? 12 : (n > 40 ? 40 : n);
}

/// Centre time of thumbnail [index] out of [count].
double thumbnailTime(double durationSeconds, int index, int count) =>
    durationSeconds * (index + 0.5) / count;

class ThumbnailStrip {
  ThumbnailStrip._();

  static Directory _cacheDir(String path, int size, int mtimeMs) {
    final key = sha256.convert(utf8.encode('$path|$size|$mtimeMs')).toString();
    return Directory(
      '${AppPaths.dataDir.path}${Platform.pathSeparator}thumbs'
      '${Platform.pathSeparator}${key.substring(0, 24)}',
    );
  }

  /// Generate (or load from cache) thumbnails for [path],
  /// reporting each finished one through [onThumb] in time
  /// order as they complete. [isCancelled] stops new extracts
  /// and kills running ones. Returns whatever completed.
  static Future<List<TimelineThumbnail>> generate({
    required String path,
    required double durationSeconds,
    required void Function(TimelineThumbnail thumb) onThumb,
    required bool Function() isCancelled,
  }) async {
    final ffmpeg = EngineLocator.locate(Engine.ffmpeg);
    if (ffmpeg == null || durationSeconds <= 0) return const [];
    final stat = await File(path).stat();
    final dir =
        _cacheDir(path, stat.size, stat.modified.millisecondsSinceEpoch);
    await dir.create(recursive: true);
    final count = thumbnailCountFor(durationSeconds);
    final done = <TimelineThumbnail>[];
    var next = 0;

    Future<void> worker() async {
      while (!isCancelled()) {
        final index = next++;
        if (index >= count) return;
        final time = thumbnailTime(durationSeconds, index, count);
        final file = File(
          '${dir.path}${Platform.pathSeparator}'
          't${index.toString().padLeft(3, '0')}.jpg',
        );
        if (!await file.exists() || await file.length() == 0) {
          final temp = File('${file.path}.tmp.jpg');
          try {
            await ProcessRunner.run(
              ffmpeg,
              [
                '-hide_banner',
                '-nostdin',
                '-y',
                '-ss',
                time.toStringAsFixed(3),
                '-i',
                path,
                '-frames:v',
                '1',
                '-vf',
                'scale=192:-2',
                '-q:v',
                '6',
                temp.path,
              ],
              onStarted: (running) {
                // Poll cancellation while this extract runs.
                final timer = Timer.periodic(
                  const Duration(milliseconds: 200),
                  (timer) {
                    if (isCancelled()) {
                      running.cancel();
                      timer.cancel();
                    }
                  },
                );
                running.done.whenComplete(timer.cancel).ignore();
              },
            );
            if (await temp.exists() && await temp.length() > 0) {
              await temp.rename(file.path);
            }
          } catch (_) {
            // One failed thumbnail must not fail the strip.
            try {
              if (await temp.exists()) await temp.delete();
            } catch (_) {
              // Best-effort temp cleanup; strip continues.
            }
            continue;
          }
        }
        if (isCancelled()) return;
        if (await file.exists()) {
          final thumb = TimelineThumbnail(timeSeconds: time, file: file);
          done.add(thumb);
          onThumb(thumb);
        }
      }
    }

    await Future.wait([for (var i = 0; i < 4; i++) worker()]);
    done.sort((a, b) => a.timeSeconds.compareTo(b.timeSeconds));
    return done;
  }
}
