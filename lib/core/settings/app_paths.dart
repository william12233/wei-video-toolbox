/// App data locations.
///
/// Data location rule (decided 2026-12-25): the portable build
/// (a `portable.txt` marker beside the exe) keeps its data in a
/// `data/` folder beside the program; the installed build keeps
/// data under `%APPDATA%/Wei Video Toolbox`. The identity (exe
/// name, AppId, data folder) never changes across versions or
/// channels, so stable and preview overlay-update each other.
library;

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
