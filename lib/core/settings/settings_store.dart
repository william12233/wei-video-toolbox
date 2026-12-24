/// App paths + JSON settings.
///
/// Data location rule (decided 2026-12-25): the portable build
/// (a `portable.txt` marker beside the exe) keeps its data in a
/// `data/` folder beside the program; the installed build keeps
/// data under `%APPDATA%/Wei Video Toolbox`. The identity (exe
/// name, AppId, data folder) never changes across versions or
/// channels, so stable and preview overlay-update each other.
library;

import 'dart:convert';
import 'dart:io';

class AppPaths {
  AppPaths._();

  static String get exeDir => File(Platform.resolvedExecutable).parent.path;

  static bool get isPortable =>
      File('$exeDir${Platform.pathSeparator}portable.txt').existsSync();

  /// Test/dev override.
  static String? get _override => Platform.environment['WVT_DATA_DIR'];

  static Directory get dataDir {
    final override = _override;
    if (override != null && override.isNotEmpty) return Directory(override);
    if (isPortable) {
      return Directory('$exeDir${Platform.pathSeparator}data');
    }
    final appData = Platform.environment['APPDATA'];
    if (Platform.isWindows && appData != null && appData.isNotEmpty) {
      return Directory('$appData${Platform.pathSeparator}Wei Video Toolbox');
    }
    final home = Platform.environment['HOME'] ?? '.';
    return Directory('$home/.local/share/wei-video-toolbox');
  }

  static Directory get enginesDir =>
      Directory('$exeDir${Platform.pathSeparator}engines');
}

/// Tiny JSON settings store. Settings only — no media data, no
/// credentials ever go in here.
class SettingsStore {
  SettingsStore(this._file, this._values);

  final File _file;
  final Map<String, Object?> _values;

  /// In-memory store for tests.
  factory SettingsStore.inMemory([Map<String, Object?> values = const {}]) {
    return SettingsStore(
      File('settings-test.json'),
      Map<String, Object?>.of(values),
    );
  }

  static Future<SettingsStore> load() async {
    final dir = AppPaths.dataDir;
    await dir.create(recursive: true);
    final file = File('${dir.path}${Platform.pathSeparator}settings.json');
    var values = <String, Object?>{};
    try {
      if (await file.exists()) {
        final decoded = jsonDecode(await file.readAsString());
        if (decoded is Map<String, Object?>) values = decoded;
      }
    } catch (_) {
      // Corrupt settings fall back to defaults; never block startup.
    }
    return SettingsStore(file, values);
  }

  String stringOf(String key, String fallback) {
    final v = _values[key];
    return v is String ? v : fallback;
  }

  bool boolOf(String key, bool fallback) {
    final v = _values[key];
    return v is bool ? v : fallback;
  }

  int intOf(String key, int fallback) {
    final v = _values[key];
    return v is int ? v : fallback;
  }

  Future<void> set(String key, Object? value) async {
    _values[key] = value;
    try {
      await _file.parent.create(recursive: true);
      await _file.writeAsString(
        const JsonEncoder.withIndent('  ').convert(_values),
      );
    } catch (_) {
      // A failed settings write must not crash the app.
    }
  }
}
