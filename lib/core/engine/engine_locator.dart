/// Locates the bundled engine binaries (ffmpeg/ffprobe/
/// mkvmerge/mkvpropedit). Packaged builds ship them under
/// `engines/` beside the exe (CI downloads pinned versions and
/// verifies SHA-256, see tool/engines.json). Development builds
/// fall back to PATH. `WVT_ENGINE_DIR` overrides both (CI tests).
library;

import 'dart:io';

import '../settings/settings_store.dart';

enum Engine { ffmpeg, ffprobe, mkvmerge, mkvpropedit }

extension EngineName on Engine {
  String get binaryName => switch (this) {
        Engine.ffmpeg => 'ffmpeg',
        Engine.ffprobe => 'ffprobe',
        Engine.mkvmerge => 'mkvmerge',
        Engine.mkvpropedit => 'mkvpropedit',
      };
}

class EngineLocator {
  EngineLocator._();

  static final Map<Engine, String?> _cache = {};

  /// Absolute path to the engine, or null when not found.
  /// PATH fallback returns the bare binary name (the OS resolves
  /// it at spawn time); existence is then proven by running it.
  static String? locate(Engine engine) {
    if (_cache.containsKey(engine)) return _cache[engine];
    final name = engine.binaryName;
    final exe = Platform.isWindows ? '$name.exe' : name;
    final candidates = <String>[];
    final override = Platform.environment['WVT_ENGINE_DIR'];
    if (override != null && override.isNotEmpty) {
      candidates.add('$override${Platform.pathSeparator}$exe');
      candidates.add(
        '$override${Platform.pathSeparator}'
        'mkvtoolnix${Platform.pathSeparator}$exe',
      );
    }
    candidates.add('${AppPaths.enginesDir.path}${Platform.pathSeparator}$exe');
    // MKVToolNix keeps its DLLs beside the exes; the packaging
    // step preserves that layout under engines/mkvtoolnix/.
    candidates.add(
      '${AppPaths.enginesDir.path}${Platform.pathSeparator}'
      'mkvtoolnix${Platform.pathSeparator}$exe',
    );
    String? found;
    for (final path in candidates) {
      if (File(path).existsSync()) {
        found = path;
        break;
      }
    }
    found ??= name; // PATH fallback for development
    _cache[engine] = found;
    return found;
  }

  /// First line of `<engine> -version`-style output, or null
  /// when the engine cannot be run at all.
  static Future<String?> versionLine(Engine engine) async {
    final path = locate(engine);
    if (path == null) return null;
    final args = switch (engine) {
      Engine.ffmpeg || Engine.ffprobe => ['-version'],
      Engine.mkvmerge || Engine.mkvpropedit => ['--version'],
    };
    try {
      final result = await Process.run(
        path,
        args,
      ).timeout(const Duration(seconds: 10));
      final out = '${result.stdout}'.trim();
      if (out.isEmpty) return null;
      return out.split('\n').first.trim();
    } catch (_) {
      // Missing/broken engine: settings shows 找不到, which is
      // the user-facing signal; probing must not throw.
      return null;
    }
  }
}
