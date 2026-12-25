/// Licenses page: WVT itself is GPLv3; bundled engines and
/// their versions/sources are listed here (pinned in
/// tool/engines.json, verified by SHA-256 at packaging time).
library;

import 'package:material_ui/material_ui.dart';

import '../core/l10n.dart';
import 'design_tokens.dart';
import 'shared_widgets.dart';

class _LicenseEntry {
  const _LicenseEntry(this.name, this.detail);
  final String name;
  final String detail;
}

const _entries = <_LicenseEntry>[
  _LicenseEntry(
    'Wei Video Toolbox',
    'GPL-3.0-or-later\nhttps://github.com/william12233/wei-video-toolbox',
  ),
  _LicenseEntry(
    'FFmpeg 9.1 (essentials build, gyan.dev)',
    'GPL-3.0\nhttps://www.gyan.dev/ffmpeg/builds/\n'
        'https://ffmpeg.org/download.html',
  ),
  _LicenseEntry('MKVToolNix 104.0', 'GPL-2.0\nhttps://mkvtoolnix.download/'),
  _LicenseEntry(
    'media_kit / media_kit_video / media_kit_libs_windows_video',
    'MIT\nhttps://github.com/media-kit/media-kit',
  ),
  _LicenseEntry(
    'libmpv (preview playback)',
    'LGPL-2.1-or-later\nhttps://mpv.io',
  ),
  _LicenseEntry(
    'ANGLE (OpenGL ES translation, via media_kit)',
    'BSD-3-Clause\nhttps://chromium.googlesource.com/angle/angle',
  ),
  _LicenseEntry('Flutter / Dart', 'BSD-3-Clause\nhttps://flutter.dev'),
  _LicenseEntry(
      'material_ui', 'BSD-3-Clause\nhttps://pub.dev/packages/material_ui'),
  _LicenseEntry('file_picker', 'MIT\nhttps://pub.dev/packages/file_picker'),
  _LicenseEntry(
    'desktop_drop',
    'Apache-2.0\nhttps://pub.dev/packages/desktop_drop',
  ),
  _LicenseEntry('http', 'BSD-3-Clause\nhttps://pub.dev/packages/http'),
  _LicenseEntry('crypto', 'BSD-3-Clause\nhttps://pub.dev/packages/crypto'),
];

class LicensesPage extends StatelessWidget {
  const LicensesPage({super.key});

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Scaffold(
      appBar: AppBar(
        // Explicit leading: the framework back button carries a
        // tooltip, and this app has no tooltips anywhere.
        leading: SmallIconButton(
          icon: Icons.arrow_back,
          onPressed: () => Navigator.of(context).maybePop(),
        ),
        title: Text(tr('授權')),
      ),
      body: ListView.separated(
        padding: const EdgeInsets.all(space14),
        itemCount: _entries.length,
        separatorBuilder: (context, index) => const SizedBox(height: space8),
        itemBuilder: (context, i) {
          final entry = _entries[i];
          return Card(
            child: Padding(
              padding: const EdgeInsets.all(space12),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    entry.name,
                    style: const TextStyle(
                      fontSize: 13,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                  const SizedBox(height: space4),
                  SelectableText(
                    entry.detail,
                    style: TextStyle(
                      fontSize: 12,
                      color: scheme.onSurfaceVariant,
                    ),
                  ),
                ],
              ),
            ),
          );
        },
      ),
    );
  }
}
