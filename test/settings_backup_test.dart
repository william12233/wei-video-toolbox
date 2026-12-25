import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:wei_video_toolbox/core/settings/settings_backup.dart';
import 'package:wei_video_toolbox/core/settings/settings_store.dart';

void main() {
  group('settings backup', () {
    test('round-trips whitelist keys only', () {
      final text = encodeSettingsBackup({
        'language': 'en',
        'dedupScope': 'session',
        'copyConcurrency': 3,
        'dedupStorePreview': false,
        // Non-whitelist data must never enter the file.
        'libraryRoots': '/home/user/Videos',
        'history': ['secret.mkv'],
      });
      expect(text, isNot(contains('libraryRoots')));
      expect(text, isNot(contains('secret.mkv')));
      final parsed = parseSettingsBackup(text);
      expect(parsed.values, {
        'language': 'en',
        'dedupScope': 'session',
        'copyConcurrency': 3,
        'dedupStorePreview': false,
      });
      expect(parsed.ignoredKeys, 0);
    });

    test('unknown keys are ignored, known keys still apply', () {
      final parsed = parseSettingsBackup(
        jsonEncode({
          'app': 'WVT',
          'kind': 'settings-backup',
          'version': 1,
          'settings': {'language': 'zhTw', 'futureSetting': true},
        }),
      );
      expect(parsed.values, {'language': 'zhTw'});
      expect(parsed.ignoredKeys, 1);
    });

    test('bad files are rejected whole, nothing partial', () {
      for (final bad in [
        'not json',
        '{"app":"WMP","kind":"settings-backup","version":1,"settings":{}}',
        '{"app":"WVT","kind":"settings-backup","version":1,"settings":{"language":"fr"}}',
        '{"app":"WVT","kind":"settings-backup","version":1,"settings":{"copyConcurrency":99}}',
        '{"app":"WVT","kind":"settings-backup","version":1,"settings":{"dedupScope":true}}',
        '{"app":"WVT","kind":"settings-backup","version":1,"settings":{}}',
      ]) {
        expect(
          () => parseSettingsBackup(bad),
          throwsA(isA<SettingsBackupException>()),
          reason: bad,
        );
      }
    });

    test('newer backup version is reported separately', () {
      expect(
        () => parseSettingsBackup(
          '{"app":"WVT","kind":"settings-backup","version":99,'
          '"settings":{"language":"en"}}',
        ),
        throwsA(
          isA<SettingsBackupException>().having(
            (e) => e.error,
            'error',
            BackupError.versionTooNew,
          ),
        ),
      );
    });

    test('applyValues merges and keeps absent keys', () async {
      final store = SettingsStore.inMemory({
        'language': 'zhTw',
        'updateChannel': 'preview',
      });
      await store.applyValues({'language': 'en'});
      expect(store.stringOf('language', ''), 'en');
      expect(store.stringOf('updateChannel', ''), 'preview');
      expect(store.snapshot['language'], 'en');
    });
  });
}
