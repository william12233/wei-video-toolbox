/// Output naming, collision handling, folder expansion and
/// disk-space checks. The original file is never overwritten:
/// collisions get a numeric suffix, and outputs are written to
/// a temp file first, verified, then renamed into place.
library;

import 'dart:io';

const videoExtensions = {
  'mkv',
  'mp4',
  'mov',
  'webm',
  'ts',
  'm2ts',
  'mts',
  'avi',
  'wmv',
  'flv',
  'm4v',
  'mpg',
  'mpeg',
  'vob',
  'ogv',
  '3gp',
  'rmvb',
};
const subtitleExtensions = {'srt', 'ass', 'ssa', 'vtt', 'sup'};
const fontExtensions = {'ttf', 'otf', 'ttc'};

/// Base name of a path, accepting both separators (paths can
/// mix them on Windows).
String fileNameOf(String path) => path.split(RegExp(r'[/\\]')).last;

String fileExtension(String path) {
  final name = fileNameOf(path);
  final dot = name.lastIndexOf('.');
  return dot < 0 ? '' : name.substring(dot + 1).toLowerCase();
}

String baseNameNoExt(String path) {
  final name = fileNameOf(path);
  final dot = name.lastIndexOf('.');
  return dot < 0 ? name : name.substring(0, dot);
}

String dirName(String path) => File(path).parent.path;

String joinPath(String dir, String name) =>
    '$dir${Platform.pathSeparator}$name';

/// First free path for `<dir>/<base>.<ext>`, adding ` (2)`,
/// ` (3)`… on collision. [exists] is injectable for tests.
String uniqueOutputPath(
  String dir,
  String base,
  String ext, {
  bool Function(String path)? exists,
}) {
  final check = exists ?? (p) => File(p).existsSync();
  var candidate = joinPath(dir, '$base.$ext');
  var n = 2;
  while (check(candidate)) {
    candidate = joinPath(dir, '$base ($n).$ext');
    n++;
  }
  return candidate;
}

/// Temp path beside the final output (same volume, so the
/// final rename is atomic). Hidden-ish name, unique per job.
String tempOutputPath(String finalPath, String jobId) {
  final dir = dirName(finalPath);
  final ext = fileExtension(finalPath);
  return joinPath(dir, '.wvt-tmp-$jobId.$ext');
}

/// Expand dropped/picked paths into files with the given
/// extensions. Folders are walked (recursively when asked);
/// other files are ignored. Order is stable, duplicates removed.
Future<List<String>> expandPaths(
  List<String> paths, {
  required Set<String> extensions,
  bool recursive = true,
}) async {
  final out = <String>[];
  final seen = <String>{};
  void add(String path) {
    if (extensions.contains(fileExtension(path)) && seen.add(path)) {
      out.add(path);
    }
  }

  for (final path in paths) {
    final type = await FileSystemEntity.type(path);
    if (type == FileSystemEntityType.file) {
      add(path);
    } else if (type == FileSystemEntityType.directory) {
      final entries = await Directory(path)
          .list(recursive: recursive, followLinks: false)
          .toList();
      final files = entries.whereType<File>().map((f) => f.path).toList()
        ..sort();
      files.forEach(add);
    }
  }
  return out;
}

/// Parse `Win32_LogicalDisk` free-space output (bytes).
int? parseFreeSpace(String output) {
  final m = RegExp(r'(\d{6,})').firstMatch(output);
  return m == null ? null : int.tryParse(m.group(1)!);
}

/// Free bytes on the volume holding [dir], or null when it
/// cannot be determined (then the caller proceeds and lets the
/// engine report a real disk-full error if it happens).
Future<int?> freeSpaceBytes(String dir) async {
  try {
    if (Platform.isWindows) {
      final drive = dir.length >= 2 && dir[1] == ':'
          ? dir.substring(0, 2).toUpperCase()
          : null;
      if (drive == null) return null;
      final result = await Process.run('powershell', [
        '-NoProfile',
        '-Command',
        "(Get-CimInstance Win32_LogicalDisk -Filter \"DeviceID='$drive'\").FreeSpace",
      ]).timeout(const Duration(seconds: 10));
      return parseFreeSpace('${result.stdout}');
    }
    final result = await Process.run('df', [
      '-k',
      '--output=avail',
      dir,
    ]).timeout(const Duration(seconds: 10));
    final lines = '${result.stdout}'.trim().split('\n');
    if (lines.length < 2) return null;
    final kb = int.tryParse(lines[1].trim());
    return kb == null ? null : kb * 1024;
  } catch (_) {
    // Free-space probe is advisory; unknown means "do not block".
    return null;
  }
}

/// Human file size, e.g. `1.4 GB`.
String formatBytes(int? bytes) {
  if (bytes == null) return '—';
  const units = ['B', 'KB', 'MB', 'GB', 'TB'];
  var value = bytes.toDouble();
  var unit = 0;
  while (value >= 1024 && unit < units.length - 1) {
    value /= 1024;
    unit++;
  }
  final text = value >= 100 || unit == 0
      ? value.toStringAsFixed(0)
      : value.toStringAsFixed(1);
  return '$text ${units[unit]}';
}

/// Human duration, e.g. `1:23:45` or `12:34`.
String formatDuration(double? seconds) {
  if (seconds == null || seconds.isNaN) return '—';
  final total = seconds.round();
  final h = total ~/ 3600;
  final m = (total % 3600) ~/ 60;
  final s = total % 60;
  final mm = h > 0 ? m.toString().padLeft(2, '0') : '$m';
  return '${h > 0 ? '$h:' : ''}$mm:${s.toString().padLeft(2, '0')}';
}
