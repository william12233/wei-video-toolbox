/// Settings page: drawer rows and switches only (no dropdown
/// menus), right edges aligned, "?" only where needed.
library;

import 'dart:convert';
import 'dart:io';

import 'package:file_picker/file_picker.dart';
import 'package:material_ui/material_ui.dart';

import '../core/crash_log.dart';
import '../core/engine/engine_locator.dart';
import '../core/jobs/job_queue.dart';
import '../core/l10n.dart';
import '../core/settings/settings_backup.dart';
import '../core/settings/settings_store.dart';
import '../core/fs/output_naming.dart';
import '../core/update/update_service.dart';
import '../features/dedup/dedup_history.dart';
import 'design_tokens.dart';
import 'licenses_page.dart';
import 'shared_widgets.dart';
import 'update_dialog.dart';

class SettingsPage extends StatefulWidget {
  const SettingsPage({
    super.key,
    required this.settings,
    required this.jobs,
    required this.onLanguageChanged,
  });

  final SettingsStore settings;
  final JobQueue jobs;
  final VoidCallback onLanguageChanged;

  @override
  State<SettingsPage> createState() => _SettingsPageState();
}

class _SettingsPageState extends State<SettingsPage> {
  final Map<Engine, String?> _engineVersions = {};
  bool _diagnosticsOpen = false;
  int? _historyCount;
  int? _historyBytes;

  Future<void> _loadHistoryInfo() async {
    final store = DedupHistoryStore(AppPaths.dataDir);
    if (!store.exists) {
      if (mounted) {
        setState(() {
          _historyCount = 0;
          _historyBytes = 0;
        });
      }
      return;
    }
    final loaded = await store.load();
    if (mounted) {
      setState(() {
        _historyCount = loaded.history.records.length;
        _historyBytes = loaded.history.totalBytes;
      });
    }
  }

  Future<void> _clearHistory() async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: Text(tr('清除指紋紀錄')),
        content: Text(tr('之後掃描過的影片不會再被記住，新出現的相同影片也不會提醒。影片檔案本身不受影響。')),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dialogContext, false),
            child: Text(tr('取消')),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(dialogContext, true),
            child: Text(tr('清除')),
          ),
        ],
      ),
    );
    if (ok != true) return;
    try {
      await DedupHistoryStore(AppPaths.dataDir).clearAll();
      await _loadHistoryInfo();
      _snack(tr('指紋紀錄已清除'));
    } catch (e, st) {
      CrashLog.write('clear dedup history failed', e, st);
      await _loadHistoryInfo();
      _snack(tr('清除失敗，紀錄可能還在'));
    }
  }

  void _snack(String text) {
    if (!mounted) return;
    ScaffoldMessenger.of(
      context,
    ).showSnackBar(SnackBar(content: Text(text)));
  }

  Future<void> _exportSettings() async {
    try {
      final uri = await FilePicker.saveFile(
        fileName: 'wvt-settings-backup.json',
        bytes: utf8.encode(encodeSettingsBackup(widget.settings.snapshot)),
        mimeType: 'application/json',
      );
      if (uri != null) _snack(tr('設定已匯出'));
    } catch (e, st) {
      CrashLog.write('settings export failed', e, st);
      _snack(tr('匯出失敗'));
    }
  }

  Future<void> _importSettings() async {
    final files = await FilePicker.pickFiles(
      type: FileType.custom,
      allowedExtensions: const ['json'],
    );
    final path = files.isEmpty ? null : files.first.path;
    if (path == null) return;
    try {
      // Validate the whole file before applying anything.
      final parsed = parseSettingsBackup(await File(path).readAsString());
      await widget.settings.applyValues(parsed.values);
      widget.jobs.copyConcurrency = widget.settings.intOf(
        'copyConcurrency',
        2,
      );
      widget.jobs.encodeConcurrency = widget.settings.intOf(
        'encodeConcurrency',
        1,
      );
      L10n.setLanguage(_language);
      widget.onLanguageChanged();
      if (mounted) setState(() {});
      _snack(tr('設定已匯入'));
    } on SettingsBackupException catch (e) {
      CrashLog.write('settings import rejected: ${e.error} ${e.detail}');
      _snack(switch (e.error) {
        BackupError.versionTooNew => tr('這個備份檔是較新版本產生的，請先更新程式'),
        BackupError.empty => tr('備份檔裡沒有可用的設定'),
        _ => tr('備份檔格式不對，沒有套用任何設定'),
      });
    } catch (e, st) {
      CrashLog.write('settings import failed', e, st);
      _snack(tr('匯入失敗'));
    }
  }

  String get _errorLogText {
    final file = CrashLog.file;
    if (!file.existsSync()) return tr('沒有錯誤紀錄');
    return formatBytes(file.lengthSync());
  }

  @override
  void initState() {
    super.initState();
    for (final engine in Engine.values) {
      EngineLocator.versionLine(engine).then((line) {
        if (mounted) setState(() => _engineVersions[engine] = line);
      });
    }
    _loadHistoryInfo();
  }

  AppLanguage get _language =>
      switch (widget.settings.stringOf('language', 'zhTw')) {
        'system' => AppLanguage.system,
        'en' => AppLanguage.en,
        _ => AppLanguage.zhTw,
      };

  Widget _diagnosticRow(String label, String value) {
    final scheme = Theme.of(context).colorScheme;
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 3),
      child: Row(
        children: [
          SizedBox(
            width: 92,
            child: Text(
              label,
              style: TextStyle(fontSize: 12, color: scheme.onSurfaceVariant),
            ),
          ),
          Expanded(
            child: SelectableText(
              value,
              style: const TextStyle(fontSize: 12),
            ),
          ),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final settings = widget.settings;
    return SingleChildScrollView(
      padding: const EdgeInsets.all(space14),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text(tr('設定'), style: Theme.of(context).textTheme.titleLarge),
          const SizedBox(height: space12),
          SectionTitle(tr('一般')),
          SettingsCard(
            children: [
              DrawerRow<AppLanguage>(
                label: '介面語言',
                value: _language,
                options: AppLanguage.values,
                labelOf: (lang) => switch (lang) {
                  AppLanguage.system => tr('跟隨系統'),
                  AppLanguage.zhTw => tr('繁體中文'),
                  AppLanguage.en => 'English',
                },
                onChanged: (lang) async {
                  await settings.set('language', lang.name);
                  L10n.setLanguage(lang);
                  widget.onLanguageChanged();
                  if (mounted) setState(() {});
                },
              ),
              SwitchRow(
                label: '加入資料夾時包含子資料夾',
                value: settings.boolOf('recursiveScan', true),
                onChanged: (v) async {
                  await settings.set('recursiveScan', v);
                  if (mounted) setState(() {});
                },
              ),
              DrawerRow<int>(
                label: '同時處理（複製類）',
                value: settings.intOf('copyConcurrency', 2),
                options: const [1, 2, 3, 4],
                labelOf: (n) => '$n',
                onChanged: (n) async {
                  await settings.set('copyConcurrency', n);
                  widget.jobs.copyConcurrency = n;
                  if (mounted) setState(() {});
                },
              ),
              DrawerRow<int>(
                label: '同時處理（編碼類）',
                value: settings.intOf('encodeConcurrency', 1),
                options: const [1, 2],
                labelOf: (n) => '$n',
                onChanged: (n) async {
                  await settings.set('encodeConcurrency', n);
                  widget.jobs.encodeConcurrency = n;
                  if (mounted) setState(() {});
                },
              ),
            ],
          ),
          const SizedBox(height: space20),
          SectionTitle(tr('重複檢查')),
          SettingsCard(
            children: [
              DrawerRow<String>(
                label: '比對範圍',
                value: settings.stringOf('dedupScope', 'lifetime'),
                options: const ['lifetime', 'session'],
                labelOf: (scope) =>
                    scope == 'session' ? tr('只做當下') : tr('生涯去重'),
                helpText:
                    '生涯去重會記住每支掃過影片的完整指紋，之後跟全部舊紀錄（含已刪除的舊影片）比對；只做當下只比這次選的檔案，不讀也不寫紀錄。切換不會刪掉既有紀錄。',
                onChanged: (scope) async {
                  await settings.set('dedupScope', scope);
                  if (mounted) setState(() {});
                },
              ),
              SwitchRow(
                label: '保存舊影片預覽圖',
                value: settings.boolOf('dedupStorePreview', true),
                helpText: '每支影片存幾張代表畫面，舊檔刪除後還能用眼睛對照。關閉可省空間，但比對舊紀錄時沒有預覽圖。',
                onChanged: (v) async {
                  await settings.set('dedupStorePreview', v);
                  if (mounted) setState(() {});
                },
              ),
              DrawerRow<int>(
                label: '同時掃描支數',
                value: settings.intOf(
                    'dedupWorkers', Platform.numberOfProcessors.clamp(4, 8)),
                options: const [2, 4, 6, 8],
                labelOf: (n) => '$n',
                onChanged: (n) async {
                  await settings.set('dedupWorkers', n);
                  if (mounted) setState(() {});
                },
              ),
              DrawerRow<int>(
                label: '指紋紀錄上限（支）',
                value: settings.intOf('dedupMaxRecords', 10000),
                options: const [3000, 10000, 30000],
                labelOf: (n) => '$n',
                helpText: '超過上限時刪最舊的紀錄，這次掃描的影片不會被刪。',
                onChanged: (n) async {
                  await settings.set('dedupMaxRecords', n);
                  if (mounted) setState(() {});
                },
              ),
              DrawerRow<int>(
                label: '指紋紀錄上限（容量）',
                value: settings.intOf('dedupMaxBytesMB', 512),
                options: const [128, 512, 2048],
                labelOf: (n) => n >= 1024 ? '${n ~/ 1024} GB' : '$n MB',
                onChanged: (n) async {
                  await settings.set('dedupMaxBytesMB', n);
                  if (mounted) setState(() {});
                },
              ),
              Padding(
                padding: const EdgeInsets.symmetric(
                  horizontal: space8,
                  vertical: 6,
                ),
                child: Row(
                  children: [
                    Text(tr('目前指紋紀錄'), style: const TextStyle(fontSize: 13)),
                    const Spacer(),
                    Text(
                      _historyCount == null
                          ? tr('讀取中…')
                          : trf('{0} 支 · 約 {1}', [
                              _historyCount,
                              formatBytes(_historyBytes),
                            ]),
                      style: TextStyle(
                        fontSize: 12.5,
                        color: scheme.onSurfaceVariant,
                      ),
                    ),
                    const SizedBox(width: space12),
                    TextButton(
                      onPressed:
                          (_historyCount ?? 0) == 0 ? null : _clearHistory,
                      child: Text(tr('清除全部歷史')),
                    ),
                  ],
                ),
              ),
            ],
          ),
          const SizedBox(height: space20),
          SectionTitle(tr('更新')),
          SettingsCard(
            children: [
              DrawerRow<String>(
                label: '更新通道',
                value: settings.stringOf('updateChannel', 'stable'),
                options: const ['stable', 'preview'],
                labelOf: (channel) =>
                    channel == 'preview' ? tr('正式＋預覽') : tr('正式版'),
                helpText: '預覽版是還沒確認的版本，可能有問題；正式版只收確認過的版本。',
                onChanged: (channel) async {
                  await settings.set('updateChannel', channel);
                  if (mounted) setState(() {});
                },
              ),
              Padding(
                padding: const EdgeInsets.symmetric(
                  horizontal: space8,
                  vertical: 6,
                ),
                child: Row(
                  children: [
                    Text(tr('版本'), style: const TextStyle(fontSize: 13)),
                    const Spacer(),
                    Text(
                      '$appVersion ($appBuild)',
                      style: TextStyle(
                        fontSize: 13,
                        color: scheme.onSurfaceVariant,
                      ),
                    ),
                    const SizedBox(width: space12),
                    FilledButton.tonal(
                      onPressed: () => checkUpdateManually(context, settings),
                      child: Text(tr('檢查更新')),
                    ),
                  ],
                ),
              ),
            ],
          ),
          const SizedBox(height: space20),
          SectionTitle(tr('關於')),
          SettingsCard(
            children: [
              Padding(
                padding: const EdgeInsets.symmetric(
                  horizontal: space8,
                  vertical: 6,
                ),
                child: Row(
                  children: [
                    Text(tr('資料位置'), style: const TextStyle(fontSize: 13)),
                    const Spacer(),
                    Flexible(
                      child: Text(
                        AppPaths.isPortable
                            ? tr('可攜版（資料在程式旁邊）')
                            : tr('安裝版（資料在 AppData）'),
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          fontSize: 12.5,
                          color: scheme.onSurfaceVariant,
                        ),
                      ),
                    ),
                    const SizedBox(width: space8),
                    SmallIconButton(
                      icon: Icons.folder_open_outlined,
                      onPressed: () async {
                        await AppPaths.dataDir.create(recursive: true);
                        if (Platform.isWindows) {
                          await Process.start('explorer.exe', [
                            AppPaths.dataDir.path,
                          ]);
                        }
                      },
                    ),
                  ],
                ),
              ),
              for (final engine in Engine.values)
                Padding(
                  padding: const EdgeInsets.symmetric(
                    horizontal: space8,
                    vertical: 6,
                  ),
                  child: Row(
                    children: [
                      Text(
                        engine.binaryName,
                        style: const TextStyle(fontSize: 13),
                      ),
                      const Spacer(),
                      Flexible(
                        child: Text(
                          _engineVersions[engine] ?? tr('找不到'),
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            fontSize: 12,
                            color: scheme.onSurfaceVariant,
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
              Padding(
                padding: const EdgeInsets.symmetric(
                  horizontal: space8,
                  vertical: 6,
                ),
                child: Row(
                  children: [
                    Text(tr('設定備份'), style: const TextStyle(fontSize: 13)),
                    HelpIcon(
                      '只匯出設定本身，不含指紋紀錄、路徑或任何個人資料。匯入時整個檔案驗證通過才套用，壞檔不會改到任何設定。',
                    ),
                    const Spacer(),
                    TextButton(
                      onPressed: _exportSettings,
                      child: Text(tr('匯出設定')),
                    ),
                    TextButton(
                      onPressed: _importSettings,
                      child: Text(tr('匯入設定')),
                    ),
                  ],
                ),
              ),
              InkWell(
                borderRadius: BorderRadius.circular(innerRadius),
                onTap: () =>
                    setState(() => _diagnosticsOpen = !_diagnosticsOpen),
                child: Padding(
                  padding: const EdgeInsets.symmetric(
                    horizontal: space8,
                    vertical: 9,
                  ),
                  child: Row(
                    children: [
                      Text(tr('診斷資訊'), style: const TextStyle(fontSize: 13)),
                      const Spacer(),
                      Icon(
                        _diagnosticsOpen
                            ? Icons.expand_less
                            : Icons.expand_more,
                        size: 18,
                        color: scheme.onSurfaceVariant,
                      ),
                    ],
                  ),
                ),
              ),
              if (_diagnosticsOpen)
                Padding(
                  padding: const EdgeInsets.fromLTRB(space8, 0, space8, space8),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      _diagnosticRow(tr('資料資料夾'), AppPaths.dataDir.path),
                      _diagnosticRow(tr('錯誤紀錄'), _errorLogText),
                      _diagnosticRow('engines', AppPaths.enginesDir.path),
                    ],
                  ),
                ),
              InkWell(
                borderRadius: BorderRadius.circular(innerRadius),
                onTap: () => Navigator.of(context).push(
                  MaterialPageRoute<void>(builder: (_) => const LicensesPage()),
                ),
                child: Padding(
                  padding: const EdgeInsets.symmetric(
                    horizontal: space8,
                    vertical: 9,
                  ),
                  child: Row(
                    children: [
                      Text(tr('授權'), style: const TextStyle(fontSize: 13)),
                      const Spacer(),
                      Icon(
                        Icons.chevron_right,
                        size: 18,
                        color: scheme.onSurfaceVariant,
                      ),
                    ],
                  ),
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }
}
