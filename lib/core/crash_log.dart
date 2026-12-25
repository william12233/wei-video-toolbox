/// Crash / error log in the data folder. Best-effort only:
/// logging must never crash the app.
library;

import 'dart:io';

import 'settings/app_paths.dart';

class CrashLog {
  CrashLog._();

  static File get file =>
      File('${AppPaths.dataDir.path}${Platform.pathSeparator}crash.log');

  static File get _file => file;

  static void write(String message, [Object? error, StackTrace? stack]) {
    try {
      final dir = AppPaths.dataDir;
      if (!dir.existsSync()) dir.createSync(recursive: true);
      final stamp = DateTime.now().toIso8601String();
      _file.writeAsStringSync(
        '[$stamp] $message${error != null ? '\n$error' : ''}'
        '${stack != null ? '\n$stack' : ''}\n',
        mode: FileMode.append,
      );
    } catch (_) {
      // ignore
    }
  }
}
