/// JSON settings store. Settings only — no media data, no
/// credentials ever go in here. Data locations live in
/// app_paths.dart.
library;

import 'dart:convert';
import 'dart:io';

import '../crash_log.dart';
import 'app_paths.dart';

export 'app_paths.dart';

class SettingsStore {
  SettingsStore(this._file, this._values);

  final File _file;
  final Map<String, Object?> _values;

  /// In-memory store for tests.
  factory SettingsStore.inMemory([Map<String, Object?> values = const {}]) {
    return SettingsStore(
      File(
        '${Directory.systemTemp.path}${Platform.pathSeparator}'
        'wvt-settings-test-${DateTime.now().microsecondsSinceEpoch}.json',
      ),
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
        if (decoded is Map<String, Object?>) {
          values = decoded;
        } else {
          CrashLog.write('settings.json is not a JSON object; defaults used');
        }
      }
    } catch (e, st) {
      // Corrupt settings fall back to defaults; never block
      // startup, but leave a trace in the crash log.
      CrashLog.write('settings.json unreadable; defaults used', e, st);
    }
    return SettingsStore(file, values);
  }

  /// Raw values snapshot (for settings backup export).
  Map<String, Object?> get snapshot => Map<String, Object?>.of(_values);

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
    await _persist();
  }

  /// Apply validated backup values in one write. Keys absent
  /// from [values] keep their current setting.
  Future<void> applyValues(Map<String, Object> values) async {
    _values.addAll(values);
    await _persist();
  }

  Future<void> _persist() async {
    try {
      await _file.parent.create(recursive: true);
      // Write-then-rename so a crash mid-write cannot truncate
      // the only settings file.
      final tmp = File('${_file.path}.tmp');
      await tmp.writeAsString(
        const JsonEncoder.withIndent('  ').convert(_values),
        flush: true,
      );
      await tmp.rename(_file.path);
    } catch (e, st) {
      // A failed settings write must not crash the app.
      CrashLog.write('settings write failed', e, st);
    }
  }
}
