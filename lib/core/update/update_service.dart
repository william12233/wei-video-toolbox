/// In-app update via GitHub Releases, dual channel (same
/// scheme as WMP): stable tags `vX.Y.Z` are formal releases,
/// preview tags `vX.Y.Z-preview.N` are prereleases with
/// not-yet-confirmed builds. Both channels share one identity
/// (AppId / exe name / data folder) and overlay-update each
/// other; the user picks the channel in Settings. Downloads
/// are SHA-256 verified against the release's SHA256SUMS.txt
/// and never installed when verification fails.
library;

import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:http/http.dart' as http;

import '../settings/settings_store.dart';

/// App version, injected by CI from the git tag.
const String appVersion = String.fromEnvironment(
  'WVT_VERSION',
  defaultValue: '0.1.0',
);
const String appBuild = String.fromEnvironment(
  'WVT_BUILD',
  defaultValue: 'dev',
);

const String _repo = 'william12233/wei-video-toolbox';

enum UpdateChannel { stable, stableAndPreview }

class ReleaseInfo {
  const ReleaseInfo({
    required this.version,
    required this.isPreview,
    required this.notes,
    required this.publishedAt,
    required this.assets,
  });

  /// Version without the leading `v`, e.g. `0.1.0-preview.2`.
  final String version;
  final bool isPreview;
  final String notes;
  final DateTime publishedAt;

  /// Asset name -> download URL.
  final Map<String, String> assets;
}

/// Parse a version into (core parts, preview number or null).
({List<int> core, int? preview}) parseVersion(String version) {
  final v = version.startsWith('v') ? version.substring(1) : version;
  final dash = v.indexOf('-preview.');
  final coreText = dash < 0 ? v : v.substring(0, dash);
  final preview = dash < 0
      ? null
      : int.tryParse(v.substring(dash + '-preview.'.length));
  final core = coreText.split('.').map((p) => int.tryParse(p) ?? 0).toList();
  while (core.length < 3) {
    core.add(0);
  }
  return (core: core, preview: preview);
}

/// Negative when [a] is older than [b]. Same core: stable is
/// newer than any preview; previews compare by number.
int compareVersions(String a, String b) {
  final pa = parseVersion(a);
  final pb = parseVersion(b);
  for (var i = 0; i < 3; i++) {
    if (pa.core[i] != pb.core[i]) return pa.core[i].compareTo(pb.core[i]);
  }
  if (pa.preview == null && pb.preview == null) return 0;
  if (pa.preview == null) return 1;
  if (pb.preview == null) return -1;
  return pa.preview!.compareTo(pb.preview!);
}

/// Pick the newest release visible to [channel] that is newer
/// than [currentVersion], or null. Same core version: the
/// later-published build is newer (stable published after a
/// preview supersedes it; a stable published before the
/// installed preview is not offered, preventing downgrades).
/// Pure function for tests.
ReleaseInfo? pickUpdate(
  List<ReleaseInfo> releases,
  UpdateChannel channel,
  String currentVersion,
) {
  DateTime? currentPublished;
  for (final r in releases) {
    if (r.version == currentVersion) currentPublished = r.publishedAt;
  }
  bool isNewer(ReleaseInfo r) {
    final cmp = compareVersions(r.version, currentVersion);
    final sameCore =
        parseVersion(r.version).core.toString() ==
        parseVersion(currentVersion).core.toString();
    if (!sameCore) return cmp > 0;
    if (currentPublished != null) {
      return r.publishedAt.isAfter(currentPublished);
    }
    return cmp > 0;
  }

  final visible = releases.where(
    (r) => channel == UpdateChannel.stableAndPreview || !r.isPreview,
  );
  ReleaseInfo? best;
  for (final release in visible) {
    if (!isNewer(release)) continue;
    if (best == null || release.publishedAt.isAfter(best.publishedAt)) {
      best = release;
    }
  }
  return best;
}

/// Parse SHA256SUMS.txt content into name -> lowercase hash.
Map<String, String> parseSha256Sums(String text) {
  final out = <String, String>{};
  for (final line in text.split('\n')) {
    final m = RegExp(r'^([0-9a-fA-F]{64})\s+\*?(.+)$').firstMatch(line.trim());
    if (m != null) out[m.group(2)!.trim()] = m.group(1)!.toLowerCase();
  }
  return out;
}

/// Asset to download for this build flavour.
String? pickAsset(Map<String, String> assets, {required bool portable}) {
  for (final name in assets.keys) {
    if (portable && name.endsWith('-windows-portable.zip')) return name;
    if (!portable && name.endsWith('-setup.exe')) return name;
  }
  return null;
}

class UpdateService {
  UpdateService._();

  static Future<List<ReleaseInfo>> fetchReleases() async {
    final response = await http
        .get(
          Uri.parse('https://api.github.com/repos/$_repo/releases?per_page=30'),
          headers: {'Accept': 'application/vnd.github+json'},
        )
        .timeout(const Duration(seconds: 20));
    if (response.statusCode != 200) {
      throw HttpException('GitHub API ${response.statusCode}');
    }
    final decoded = jsonDecode(response.body) as List<Object?>;
    final releases = <ReleaseInfo>[];
    for (final raw in decoded) {
      final r = raw as Map<String, Object?>;
      if (r['draft'] == true) continue;
      final tag = r['tag_name'] as String? ?? '';
      if (!tag.startsWith('v')) continue;
      final assets = <String, String>{};
      for (final rawAsset in (r['assets'] as List<Object?>? ?? const [])) {
        final a = rawAsset as Map<String, Object?>;
        assets[a['name'] as String] = a['browser_download_url'] as String;
      }
      releases.add(
        ReleaseInfo(
          version: tag.substring(1),
          isPreview: r['prerelease'] == true || tag.contains('-preview.'),
          notes: (r['body'] as String?) ?? '',
          publishedAt:
              DateTime.tryParse(r['published_at'] as String? ?? '') ??
              DateTime.fromMillisecondsSinceEpoch(0),
          assets: assets,
        ),
      );
    }
    return releases;
  }

  static Future<ReleaseInfo?> check(UpdateChannel channel) async {
    final releases = await fetchReleases();
    return pickUpdate(releases, channel, appVersion);
  }

  /// Download [release]'s package for this flavour, verify its
  /// SHA-256 against the release checksums, and return the
  /// downloaded file. Throws on any verification failure; the
  /// caller must not install in that case.
  static Future<File> downloadVerified(
    ReleaseInfo release, {
    required void Function(double fraction) onProgress,
  }) async {
    final portable = AppPaths.isPortable;
    final assetName = pickAsset(release.assets, portable: portable);
    final sumsUrl = release.assets['SHA256SUMS.txt'];
    if (assetName == null || sumsUrl == null) {
      throw const HttpException('release assets incomplete');
    }
    final sumsResponse = await http
        .get(Uri.parse(sumsUrl))
        .timeout(const Duration(seconds: 30));
    if (sumsResponse.statusCode != 200) {
      throw HttpException('checksums ${sumsResponse.statusCode}');
    }
    final expected = parseSha256Sums(sumsResponse.body)[assetName];
    if (expected == null) {
      throw const HttpException('checksum entry missing');
    }

    final dir = Directory(
      '${AppPaths.dataDir.path}${Platform.pathSeparator}updates',
    );
    await dir.create(recursive: true);
    final file = File('${dir.path}${Platform.pathSeparator}$assetName');
    final request = http.Request('GET', Uri.parse(release.assets[assetName]!));
    final response = await http.Client().send(request);
    if (response.statusCode != 200) {
      throw HttpException('download ${response.statusCode}');
    }
    final total = response.contentLength ?? 0;
    var received = 0;
    final sink = file.openWrite();
    await for (final chunk in response.stream) {
      sink.add(chunk);
      received += chunk.length;
      if (total > 0) onProgress(received / total);
    }
    await sink.close();

    final digest = await sha256.bind(file.openRead()).first;
    if (digest.toString().toLowerCase() != expected) {
      await file.delete();
      throw const HttpException('sha256 mismatch');
    }
    return file;
  }

  /// Launch the installer (silent in-place upgrade, same AppId)
  /// or the portable self-replace script, then exit. The caller
  /// confirms with the user before calling this.
  static Future<void> installAndExit(File package) async {
    if (!AppPaths.isPortable) {
      await Process.start(package.path, [
        '/SILENT',
        '/NORESTART',
      ], mode: ProcessStartMode.detached);
      exit(0);
    }
    // Portable: a helper script waits for this process to exit,
    // extracts the zip over the program folder (keeping data/
    // and portable.txt), and relaunches.
    final exeDir = AppPaths.exeDir;
    final script = File(
      '${AppPaths.dataDir.path}${Platform.pathSeparator}update.ps1',
    );
    await script.writeAsString('''
\$pidToWait = $pid
while (Get-Process -Id \$pidToWait -ErrorAction SilentlyContinue) {
  Start-Sleep -Milliseconds 300
}
\$tmp = Join-Path \$env:TEMP "wvt-update"
if (Test-Path \$tmp) { Remove-Item \$tmp -Recurse -Force }
Expand-Archive -Path "${package.path}" -DestinationPath \$tmp -Force
\$src = Get-ChildItem \$tmp -Directory | Select-Object -First 1
if (-not \$src) { \$src = Get-Item \$tmp }
Get-ChildItem \$src.FullName -Force | Where-Object {
  \$_.Name -ne "data" -and \$_.Name -ne "portable.txt"
} | ForEach-Object {
  Copy-Item \$_.FullName -Destination "$exeDir" -Recurse -Force
}
Start-Process (Join-Path "$exeDir" "WVT.exe")
''');
    await Process.start('powershell', [
      '-NoProfile',
      '-ExecutionPolicy',
      'Bypass',
      '-File',
      script.path,
    ], mode: ProcessStartMode.detached);
    exit(0);
  }
}
