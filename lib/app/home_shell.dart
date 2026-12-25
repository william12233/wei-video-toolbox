/// App shell: left tool navigation, center workspace, resident
/// job queue panel at the bottom. Window-wide drag & drop
/// routes files to the current tool. Mouse back/forward
/// buttons move between tools.
library;

import 'dart:io';

import 'package:desktop_drop/desktop_drop.dart';
import 'package:flutter/gestures.dart'
    show kBackMouseButton, kForwardMouseButton;
import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../core/engine/process_runner.dart';
import '../core/jobs/job_queue.dart';
import '../core/l10n.dart';
import '../core/settings/settings_store.dart';
import 'design_tokens.dart';
import 'settings_page.dart';
import 'shared_widgets.dart';
import 'tool_registry.dart';
import 'update_dialog.dart';

class HomeShell extends StatefulWidget {
  const HomeShell({
    super.key,
    required this.settings,
    required this.jobs,
    required this.onLanguageChanged,
  });

  final SettingsStore settings;
  final JobQueue jobs;
  final VoidCallback onLanguageChanged;

  @override
  State<HomeShell> createState() => _HomeShellState();
}

class _HomeShellState extends State<HomeShell> {
  int _index = 0;
  bool _settingsOpen = false;
  final List<int> _history = [0];
  int _historyPos = 0;
  final ValueNotifier<List<String>> _intake = ValueNotifier(const []);
  final ValueNotifier<String> _activeToolId = ValueNotifier('remux');
  late final ToolServices _services;
  final Map<String, Widget> _pages = {};

  @override
  void initState() {
    super.initState();
    _services = ToolServices(
      settings: widget.settings,
      jobs: widget.jobs,
      intake: _intake,
      activeToolId: _activeToolId,
    );
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!widget.jobs.hasRunning) {
        checkUpdateSilently(context, widget.settings);
      }
    });
  }

  void _select(int index, {bool record = true}) {
    final tool = toolRegistry[index];
    if (!tool.available) return;
    _activeToolId.value = tool.id;
    setState(() {
      _index = index;
      _settingsOpen = false;
      if (record) {
        _history.removeRange(_historyPos + 1, _history.length);
        _history.add(index);
        _historyPos = _history.length - 1;
      }
    });
  }

  void _historyMove(int delta) {
    final next = _historyPos + delta;
    if (next < 0 || next >= _history.length) return;
    _historyPos = next;
    _select(_history[next], record: false);
  }

  Widget _pageFor(ToolRegistration tool) {
    return _pages.putIfAbsent(tool.id, () => tool.builder!(_services));
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final shell = Scaffold(
      body: Row(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          _navigation(scheme),
          VerticalDivider(width: 1, color: scheme.outlineVariant),
          Expanded(
            child: Column(
              children: [
                Expanded(
                  child: _settingsOpen
                      ? SettingsPage(
                          settings: widget.settings,
                          jobs: widget.jobs,
                          onLanguageChanged: widget.onLanguageChanged,
                        )
                      : IndexedStack(
                          index: _index,
                          children: [
                            for (final tool in toolRegistry)
                              tool.available
                                  ? _pageFor(tool)
                                  : _ComingSoonPage(tool: tool),
                          ],
                        ),
                ),
                Divider(height: 1, color: scheme.outlineVariant),
                _QueuePanel(jobs: widget.jobs),
              ],
            ),
          ),
        ],
      ),
    );
    final withMouse = Listener(
      onPointerDown: (event) {
        if (event.buttons == kBackMouseButton) _historyMove(-1);
        if (event.buttons == kForwardMouseButton) _historyMove(1);
      },
      child: shell,
    );
    if (!Platform.isWindows && !Platform.isLinux && !Platform.isMacOS) {
      return withMouse;
    }
    return DropTarget(
      onDragDone: (details) {
        final paths = [for (final f in details.files) f.path];
        if (paths.isEmpty) return;
        if (_settingsOpen || !toolRegistry[_index].available) {
          _select(0);
        }
        // New list instance so listeners fire even for repeats.
        _intake.value = List.of(paths);
      },
      child: withMouse,
    );
  }

  Widget _navigation(ColorScheme scheme) {
    return Container(
      width: navWidth,
      color: scheme.surfaceContainerLow,
      padding: const EdgeInsets.all(space8),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(space8, space8, space8, space12),
            child: Row(
              children: [
                ClipRRect(
                  borderRadius: BorderRadius.circular(chipRadius),
                  child: Image.asset('assets/icon.png', width: 28, height: 28),
                ),
                const SizedBox(width: space8),
                const Expanded(
                  child: Text(
                    'Wei Video Toolbox',
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      fontSize: 13.5,
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                ),
              ],
            ),
          ),
          for (var i = 0; i < toolRegistry.length; i++)
            _navRow(toolRegistry[i], i, scheme),
          const Spacer(),
          _settingsRow(scheme),
        ],
      ),
    );
  }

  Widget _navRow(ToolRegistration tool, int index, ColorScheme scheme) {
    final selected = !_settingsOpen && _index == index;
    final enabled = tool.available;
    return Padding(
      padding: const EdgeInsets.only(bottom: 2),
      child: Material(
        color: selected ? scheme.primaryContainer : Colors.transparent,
        borderRadius: BorderRadius.circular(innerRadius),
        clipBehavior: Clip.antiAlias,
        child: InkWell(
          onTap: enabled ? () => _select(index) : null,
          child: SizedBox(
            height: navRowHeight,
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: space12),
              child: Row(
                children: [
                  Icon(
                    tool.icon,
                    size: 18,
                    color: !enabled
                        ? scheme.outline
                        : selected
                        ? scheme.onPrimaryContainer
                        : scheme.onSurface,
                  ),
                  const SizedBox(width: space8),
                  Expanded(
                    child: Text(
                      tr(tool.nameKey),
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        fontSize: 13,
                        fontWeight: selected
                            ? FontWeight.w600
                            : FontWeight.w400,
                        color: !enabled
                            ? scheme.outline
                            : selected
                            ? scheme.onPrimaryContainer
                            : scheme.onSurface,
                      ),
                    ),
                  ),
                  if (!enabled)
                    Text(
                      tr('尚未推出'),
                      style: TextStyle(fontSize: 10.5, color: scheme.outline),
                    ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }

  Widget _settingsRow(ColorScheme scheme) {
    final selected = _settingsOpen;
    return Material(
      color: selected ? scheme.primaryContainer : Colors.transparent,
      borderRadius: BorderRadius.circular(innerRadius),
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        onTap: () {
            _activeToolId.value = 'settings';
            setState(() => _settingsOpen = true);
          },
        child: SizedBox(
          height: navRowHeight,
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: space12),
            child: Row(
              children: [
                Icon(
                  Icons.settings_outlined,
                  size: 18,
                  color: selected
                      ? scheme.onPrimaryContainer
                      : scheme.onSurface,
                ),
                const SizedBox(width: space8),
                Text(
                  tr('設定'),
                  style: TextStyle(
                    fontSize: 13,
                    fontWeight: selected ? FontWeight.w600 : FontWeight.w400,
                    color: selected
                        ? scheme.onPrimaryContainer
                        : scheme.onSurface,
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class _ComingSoonPage extends StatelessWidget {
  const _ComingSoonPage({required this.tool});
  final ToolRegistration tool;

  @override
  Widget build(BuildContext context) {
    return EmptyState(icon: tool.icon, text: '這個工具還在開發中，之後的版本會加入。');
  }
}

/// Resident job queue: every job with status, progress,
/// cancel, and plain-language failure reason.
class _QueuePanel extends StatelessWidget {
  const _QueuePanel({required this.jobs});
  final JobQueue jobs;

  String _errorText(Job job) {
    return switch (job.error) {
      EngineError.fileDamaged => tr('檔案損壞或格式不支援'),
      EngineError.codecUnsupported => tr('目標容器不支援這個編碼'),
      EngineError.diskFull => tr('磁碟空間不足'),
      EngineError.permission => tr('沒有寫入權限'),
      EngineError.engineMissing => trf('找不到引擎程式（{0}）', [job.errorDetail ?? '']),
      EngineError.verifyFailed => tr('輸出驗證未通過，已刪除半成品'),
      EngineError.cancelled => tr('已取消'),
      EngineError.sourceMissing => tr('來源檔案不存在'),
      _ => tr('處理失敗，請看紀錄'),
    };
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return AnimatedBuilder(
      animation: jobs,
      builder: (context, _) {
        return Container(
          height: queuePanelHeight,
          color: scheme.surfaceContainerLow,
          padding: const EdgeInsets.fromLTRB(space14, space8, space14, space8),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Row(
                children: [
                  Text(
                    tr('工作佇列'),
                    style: TextStyle(
                      fontSize: 13,
                      fontWeight: FontWeight.w600,
                      color: scheme.onSurfaceVariant,
                    ),
                  ),
                  const Spacer(),
                  if (jobs.jobs.any((j) => j.isFinished))
                    TextButton(
                      onPressed: jobs.clearFinished,
                      child: Text(tr('清除已結束')),
                    ),
                ],
              ),
              Expanded(
                child: jobs.jobs.isEmpty
                    ? Align(
                        alignment: Alignment.centerLeft,
                        child: Text(
                          tr('沒有工作'),
                          style: TextStyle(
                            fontSize: 12.5,
                            color: scheme.onSurfaceVariant,
                          ),
                        ),
                      )
                    : ListView.builder(
                        itemCount: jobs.jobs.length,
                        itemBuilder: (context, i) =>
                            _jobRow(context, jobs.jobs[i], scheme),
                      ),
              ),
            ],
          ),
        );
      },
    );
  }

  Widget _jobRow(BuildContext context, Job job, ColorScheme scheme) {
    final statusText = switch (job.status) {
      JobStatus.queued => tr('等待中'),
      JobStatus.running => tr('處理中'),
      JobStatus.done => tr('完成'),
      JobStatus.failed => _errorText(job),
      JobStatus.cancelled => tr('已取消'),
    };
    final statusColor = switch (job.status) {
      JobStatus.done => scheme.primary,
      JobStatus.failed => scheme.error,
      _ => scheme.onSurfaceVariant,
    };
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 3),
      child: Row(
        children: [
          Expanded(
            flex: 3,
            child: Text(
              job.title,
              overflow: TextOverflow.ellipsis,
              style: const TextStyle(fontSize: 12.5),
            ),
          ),
          const SizedBox(width: space12),
          Expanded(
            flex: 2,
            child:
                job.status == JobStatus.running ||
                    job.status == JobStatus.queued
                ? LinearProgressIndicator(
                    value: job.status == JobStatus.running
                        ? job.progressFraction
                        : 0,
                    minHeight: 5,
                    borderRadius: BorderRadius.circular(chipRadius),
                  )
                : const SizedBox.shrink(),
          ),
          const SizedBox(width: space12),
          SizedBox(
            width: 180,
            child: Text(
              statusText,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(fontSize: 12, color: statusColor),
            ),
          ),
          if (job.status == JobStatus.running || job.status == JobStatus.queued)
            SmallIconButton(
              icon: Icons.close,
              onPressed: () => jobs.cancelJob(job),
            ),
          if (job.isFinished && job.log.isNotEmpty)
            SmallIconButton(
              icon: Icons.content_copy_outlined,
              onPressed: () async {
                await Clipboard.setData(ClipboardData(text: job.log));
                if (context.mounted) {
                  ScaffoldMessenger.of(context)
                      .showSnackBar(SnackBar(content: Text(tr('紀錄已複製'))));
                }
              },
            ),
          if (job.status == JobStatus.done && job.outputDir != null)
            SmallIconButton(
              icon: Icons.folder_open_outlined,
              onPressed: () {
                if (Platform.isWindows) {
                  Process.start('explorer.exe', [job.outputDir!]);
                }
              },
            ),
        ],
      ),
    );
  }
}
