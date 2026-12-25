/// Settings backup file format (JSON), same approach as WMP.
///
/// Only preference keys on the whitelist below are exported or
/// imported. Fingerprint history, paths and diagnostics never
/// enter the file, so a backup carries no personal data and is
/// safe to move between machines. Import validates the whole
/// file before anything is applied: a bad file changes nothing.
library;

import 'dart:convert';

const int settingsBackupVersion = 1;

enum BackupValueType { boolean, string, integer }

class BackupKey {
  const BackupKey(this.type, {this.allowed, this.min, this.max});
  final BackupValueType type;

  /// Allowed values for enum-like string keys; null = any string.
  final Set<String>? allowed;
  final int? min;
  final int? max;
}

/// Every user-facing setting key in the app. When a new setting
/// is added, add it here too or it will not survive a backup.
const Map<String, BackupKey> settingsBackupKeys = {
  'language': BackupKey(
    BackupValueType.string,
    allowed: {'system', 'zhTw', 'en'},
  ),
  'recursiveScan': BackupKey(BackupValueType.boolean),
  'copyConcurrency': BackupKey(BackupValueType.integer, min: 1, max: 4),
  'encodeConcurrency': BackupKey(BackupValueType.integer, min: 1, max: 2),
  'updateChannel': BackupKey(
    BackupValueType.string,
    allowed: {'stable', 'preview'},
  ),
  'propeditBackup': BackupKey(BackupValueType.boolean),
  'dedupScope': BackupKey(
    BackupValueType.string,
    allowed: {'lifetime', 'session'},
  ),
  'dedupStorePreview': BackupKey(BackupValueType.boolean),
  'dedupWorkers': BackupKey(BackupValueType.integer, min: 1, max: 16),
  'dedupMaxRecords': BackupKey(BackupValueType.integer, min: 100, max: 100000),
  'dedupMaxBytesMB': BackupKey(BackupValueType.integer, min: 16, max: 16384),
};

/// Why a backup file was rejected. The UI maps these to
/// localized messages; [detail] is for the crash log only.
enum BackupError { notJson, notBackup, versionTooNew, invalidValue, empty }

class SettingsBackupException implements Exception {
  const SettingsBackupException(this.error, [this.detail = '']);
  final BackupError error;
  final String detail;
  @override
  String toString() => 'SettingsBackupException($error, $detail)';
}

class ParsedSettingsBackup {
  const ParsedSettingsBackup(this.values, {this.ignoredKeys = 0});

  /// Validated whitelist values, ready to apply.
  final Map<String, Object> values;

  /// Unknown keys skipped (e.g. from a newer minor version).
  final int ignoredKeys;
}

/// Encode [stored] (raw setting values) into backup JSON. Only
/// whitelist keys with a valid value are written; anything else
/// in [stored] is dropped.
String encodeSettingsBackup(
  Map<String, Object?> stored, {
  DateTime? exportedAt,
}) {
  final settings = <String, Object>{};
  for (final entry in settingsBackupKeys.entries) {
    final value = stored[entry.key];
    if (value == null) continue;
    if (_isValid(entry.value, value)) settings[entry.key] = value;
  }
  return const JsonEncoder.withIndent('  ').convert({
    'app': 'WVT',
    'kind': 'settings-backup',
    'version': settingsBackupVersion,
    'exportedAt': (exportedAt ?? DateTime.now()).toIso8601String(),
    'settings': settings,
  });
}

/// Parse and fully validate backup JSON. Throws
/// [SettingsBackupException] without returning partial data, so
/// callers can apply the result atomically.
ParsedSettingsBackup parseSettingsBackup(String text) {
  Object? decoded;
  try {
    decoded = jsonDecode(text);
  } on FormatException catch (e) {
    throw SettingsBackupException(BackupError.notJson, e.message);
  }
  if (decoded is! Map) {
    throw const SettingsBackupException(BackupError.notBackup, 'root');
  }
  if (decoded['app'] != 'WVT' || decoded['kind'] != 'settings-backup') {
    throw const SettingsBackupException(BackupError.notBackup, 'kind');
  }
  final version = decoded['version'];
  if (version is! int || version < 1) {
    throw const SettingsBackupException(BackupError.notBackup, 'version');
  }
  if (version > settingsBackupVersion) {
    throw SettingsBackupException(
      BackupError.versionTooNew,
      'version $version',
    );
  }
  final raw = decoded['settings'];
  if (raw is! Map) {
    throw const SettingsBackupException(BackupError.notBackup, 'settings');
  }
  final values = <String, Object>{};
  var ignored = 0;
  for (final entry in raw.entries) {
    final key = entry.key;
    final spec = key is String ? settingsBackupKeys[key] : null;
    if (spec == null) {
      ignored++;
      continue;
    }
    final value = entry.value;
    if (!_isValid(spec, value)) {
      throw SettingsBackupException(BackupError.invalidValue, '$key');
    }
    values[key as String] = value as Object;
  }
  if (values.isEmpty) {
    throw const SettingsBackupException(BackupError.empty, 'no known keys');
  }
  return ParsedSettingsBackup(values, ignoredKeys: ignored);
}

bool _isValid(BackupKey spec, Object? value) {
  return switch (spec.type) {
    BackupValueType.boolean => value is bool,
    BackupValueType.string => value is String &&
        (spec.allowed == null || spec.allowed!.contains(value)),
    BackupValueType.integer => value is int &&
        (spec.min == null || value >= spec.min!) &&
        (spec.max == null || value <= spec.max!),
  };
}
