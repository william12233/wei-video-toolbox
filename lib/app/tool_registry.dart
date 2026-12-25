/// Tool registry: each feature module exposes one registration
/// object; the shell builds navigation from this list. Adding a
/// tool = new module + one entry here, no shell changes.
/// Unimplemented tools are registered with [available] false and
/// shown honestly as coming soon — never fake UI.
library;

import 'package:material_ui/material_ui.dart';

import '../core/jobs/job_queue.dart';
import '../core/settings/settings_store.dart';
import '../features/lossless_cut/cut_page.dart';
import '../features/mkv_tracks/mkv_page.dart';
import '../features/crop/crop_page.dart';
import '../features/dedup/dedup_page.dart';
import '../features/remux/remux_page.dart';

/// Services handed to tool pages.
class ToolServices {
  const ToolServices({
    required this.settings,
    required this.jobs,
    required this.intake,
    required this.activeToolId,
  });
  final SettingsStore settings;
  final JobQueue jobs;

  /// Paths dropped onto the window, routed to the current tool.
  /// Only the page whose id matches [activeToolId] may consume
  /// them (all pages stay alive in the shell's IndexedStack).
  final ValueNotifier<List<String>> intake;

  /// Id of the tool currently shown ('settings' for settings).
  final ValueNotifier<String> activeToolId;
}

class ToolRegistration {
  const ToolRegistration({
    required this.id,
    required this.icon,
    required this.nameKey,
    required this.available,
    this.builder,
  });

  final String id;
  final IconData icon;

  /// Traditional Chinese source string, translated via tr().
  final String nameKey;
  final bool available;
  final Widget Function(ToolServices services)? builder;
}

final List<ToolRegistration> toolRegistry = [
  ToolRegistration(
    id: 'remux',
    icon: Icons.swap_horiz,
    nameKey: '封裝轉換',
    available: true,
    builder: (s) => RemuxPage(services: s),
  ),
  ToolRegistration(
    id: 'mkv_tracks',
    icon: Icons.subtitles_outlined,
    nameKey: 'MKV 軌道編輯',
    available: true,
    builder: (s) => MkvPage(services: s),
  ),
  ToolRegistration(
    id: 'lossless_cut',
    icon: Icons.content_cut,
    nameKey: '無損剪輯',
    available: true,
    builder: (s) => LosslessCutPage(services: s),
  ),
  ToolRegistration(
    id: 'dedup',
    icon: Icons.copy_all_outlined,
    nameKey: '重複檢查',
    available: true,
    builder: (s) => DedupPage(services: s),
  ),
  ToolRegistration(
    id: 'crop',
    icon: Icons.crop,
    nameKey: '去黑邊轉直立',
    available: true,
    builder: (s) => CropPage(services: s),
  ),
];
