/// Shared preview player (libmpv via media_kit).
///
/// Deliberately small: open one file, play/pause, scrub, frame
/// step. Used by lossless cut now, dedup/crop verification in
/// phase 3. Core-path rules:
/// - Opening a new file resets every piece of state first, so
///   nothing from the previous file leaks into the next.
/// - Operations are serialised through one queue; rapid
///   open/close/step cannot race the native player.
/// - A failed open lands in an explicit error state with retry,
///   never a silent black surface.
/// - Dispose waits for the native player to actually release.
library;

import 'dart:async';

import 'package:material_ui/material_ui.dart';
import 'package:media_kit/media_kit.dart';
import 'package:media_kit_video/media_kit_video.dart';

import '../core/crash_log.dart';

enum PreviewStatus { idle, loading, ready, error }

class PreviewPlayerController extends ChangeNotifier {
  PreviewPlayerController();

  Player? _player;
  VideoController? _videoController;
  final List<StreamSubscription<Object?>> _subs = [];

  PreviewStatus status = PreviewStatus.idle;
  String? path;
  String? errorDetail;
  Duration position = Duration.zero;
  Duration duration = Duration.zero;
  bool playing = false;
  bool buffering = false;
  bool completed = false;

  int _generation = 0;
  bool _disposed = false;
  Future<void> _queue = Future<void>.value();

  VideoController? get videoController => _videoController;
  bool get hasFile => path != null;
  bool get isReady => status == PreviewStatus.ready;

  double get positionSeconds => position.inMilliseconds / 1000;
  double get durationSeconds => duration.inMilliseconds / 1000;

  Player _ensurePlayer() {
    var player = _player;
    if (player != null) return player;
    player = Player(
      configuration: const PlayerConfiguration(
        // Preview only: keep buffering modest so scrubbing a
        // huge file does not try to cache it all.
        bufferSize: 32 * 1024 * 1024,
      ),
    );
    _player = player;
    _videoController = VideoController(player);
    _subs.add(
      player.stream.position.listen((v) {
        if (_disposed) return;
        position = v;
        notifyListeners();
      }),
    );
    _subs.add(
      player.stream.duration.listen((v) {
        if (_disposed) return;
        duration = v;
        if (v > Duration.zero && status == PreviewStatus.loading) {
          status = PreviewStatus.ready;
        }
        notifyListeners();
      }),
    );
    _subs.add(
      player.stream.playing.listen((v) {
        if (_disposed) return;
        playing = v;
        if (v) completed = false;
        notifyListeners();
      }),
    );
    _subs.add(
      player.stream.buffering.listen((v) {
        if (_disposed) return;
        buffering = v;
        notifyListeners();
      }),
    );
    _subs.add(
      player.stream.completed.listen((v) {
        if (_disposed) return;
        completed = v;
        if (v) playing = false;
        notifyListeners();
      }),
    );
    _subs.add(
      player.stream.error.listen((v) {
        if (_disposed) return;
        CrashLog.write('PreviewPlayer', v, null);
        // Errors while loading mean the file cannot be previewed;
        // mid-playback errors are recorded but do not tear down a
        // working preview.
        if (status == PreviewStatus.loading) {
          status = PreviewStatus.error;
          errorDetail = v;
          notifyListeners();
        }
      }),
    );
    return player;
  }

  Future<void> _serial(Future<void> Function() op) {
    final run = _queue.then((_) async {
      if (_disposed) return;
      await op();
    });
    _queue = run.catchError((Object e, StackTrace st) {
      CrashLog.write('PreviewPlayer.queue', e, st);
    });
    return run;
  }

  void _resetFor(String? newPath) {
    path = newPath;
    errorDetail = null;
    position = Duration.zero;
    duration = Duration.zero;
    playing = false;
    buffering = false;
    completed = false;
  }

  /// Open [newPath] paused at the start. Safe to call rapidly:
  /// only the latest call wins.
  Future<void> open(String newPath) {
    final gen = ++_generation;
    status = PreviewStatus.loading;
    _resetFor(newPath);
    notifyListeners();
    return _serial(() async {
      if (gen != _generation) return;
      try {
        final player = _ensurePlayer();
        await player
            .open(Media(newPath), play: false)
            .timeout(const Duration(seconds: 20));
        if (gen != _generation || _disposed) return;
        // open() can complete before duration is known; give the
        // demuxer a short grace period, then call it an error
        // instead of showing a black surface forever.
        for (var i = 0; i < 25 && duration == Duration.zero; i++) {
          if (status == PreviewStatus.error) return;
          await Future<void>.delayed(const Duration(milliseconds: 200));
          if (gen != _generation || _disposed) return;
        }
        if (duration == Duration.zero) {
          status = PreviewStatus.error;
          errorDetail = 'duration unknown';
        } else {
          status = PreviewStatus.ready;
        }
        notifyListeners();
      } catch (e, st) {
        CrashLog.write('PreviewPlayer.open', e, st);
        if (gen != _generation || _disposed) return;
        status = PreviewStatus.error;
        errorDetail = '$e';
        notifyListeners();
      }
    });
  }

  /// Retry the current file after an error.
  Future<void> retry() async {
    final current = path;
    if (current == null) return;
    await open(current);
  }

  /// Stop and forget the current file (back to idle).
  Future<void> close() {
    ++_generation;
    status = PreviewStatus.idle;
    _resetFor(null);
    notifyListeners();
    return _serial(() async {
      try {
        await _player?.stop().timeout(const Duration(seconds: 5));
      } catch (e, st) {
        CrashLog.write('PreviewPlayer.close', e, st);
      }
    });
  }

  Future<void> playOrPause() {
    return _serial(() async {
      final player = _player;
      if (player == null || !isReady) return;
      if (completed) {
        await player.seek(Duration.zero);
        completed = false;
      }
      await player.playOrPause();
    });
  }

  Future<void> pause() {
    return _serial(() async {
      if (playing) await _player?.pause();
    });
  }

  /// Seek, clamped to the known duration. Rapid scrub calls are
  /// serialised; the last one wins because each seek is cheap
  /// and they run in order.
  Future<void> seekTo(double seconds) {
    return _serial(() async {
      final player = _player;
      if (player == null || !isReady) return;
      var target = seconds;
      if (target < 0) target = 0;
      final max = durationSeconds;
      if (max > 0 && target > max) target = max;
      completed = false;
      await player.seek(Duration(milliseconds: (target * 1000).round()));
    });
  }

  Future<void> seekBy(double deltaSeconds) =>
      seekTo(positionSeconds + deltaSeconds);

  /// Exactly one frame forward/back (mpv frame-step), pausing
  /// first so rapid taps cannot drift. Returns false when the
  /// engine cannot do it; the UI then says so instead of faking
  /// it with a timed seek.
  Future<bool> frameStep({required bool forward}) async {
    var ok = false;
    await _serial(() async {
      final player = _player;
      if (player == null || !isReady) return;
      final platform = player.platform;
      if (platform is! NativePlayer) return;
      try {
        await player.pause();
        await platform
            .command([forward ? 'frame-step' : 'frame-back-step']).timeout(
                const Duration(seconds: 2));
        ok = true;
      } catch (e, st) {
        CrashLog.write('PreviewPlayer.frameStep', e, st);
      }
    });
    return ok;
  }

  /// Awaited teardown: the native player must actually release
  /// before the page goes away (rapid reopen crashed WMP when
  /// this was fire-and-forget).
  Future<void> disposeAsync() async {
    if (_disposed) return;
    _disposed = true;
    ++_generation;
    for (final sub in _subs) {
      await sub.cancel();
    }
    _subs.clear();
    final player = _player;
    _player = null;
    _videoController = null;
    if (player != null) {
      try {
        await player.dispose().timeout(const Duration(seconds: 3));
      } catch (e, st) {
        CrashLog.write('PreviewPlayer.dispose', e, st);
      }
    }
    super.dispose();
  }

  // super.dispose() runs at the end of disposeAsync(), after the
  // native player has actually released.
  @override
  // ignore: must_call_super
  void dispose() {
    // Fire-and-forget fallback; owners should prefer
    // disposeAsync() and await it.
    unawaited(disposeAsync());
  }
}
