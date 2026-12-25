/// Duplicate-check page: scan a batch for duplicates among
/// themselves (and, in lifetime scope, against history), or
/// compare new files against the lifetime history including
/// deleted old files. Nothing is deleted without an explicit
/// selection and a permanent-delete confirmation.
library;

import 'dart:io';
import 'dart:typed_data';

import 'package:material_ui/material_ui.dart';

import '../../app/design_tokens.dart';
import '../../app/file_intake.dart';
import '../../app/shared_widgets.dart';
import '../../app/tool_registry.dart';
import '../../core/fs/output_naming.dart';
import '../../core/l10n.dart';
import '../../core/settings/settings_store.dart';
import 'dedup_history.dart';
import 'dedup_logic.dart';
import 'dedup_preview.dart';
import 'dedup_service.dart';

part 'dedup_page_rows.dart';

/// Default parallel extraction workers: 4–8 by CPU cores.
int defaultDedupWorkers() {
  final cores = Platform.numberOfProcessors;
  return cores < 4 ? 4 : (cores > 8 ? 8 : cores);
}

DedupService dedupServiceFromSettings(SettingsStore settings) {
  return DedupService(
    scope: settings.stringOf('dedupScope', 'lifetime') == 'session'
        ? DedupScope.session
        : DedupScope.lifetime,
    workers: settings.intOf('dedupWorkers', defaultDedupWorkers()),
    storePreview: settings.boolOf('dedupStorePreview', true),
    maxRecords: settings.intOf('dedupMaxRecords', 10000),
    maxBytes: settings.intOf('dedupMaxBytesMB', 512) * 1024 * 1024,
    store: DedupHistoryStore(AppPaths.dataDir),
  );
}

enum _Mode { scan, compare }

class DedupPage extends StatefulWidget {
  const DedupPage({super.key, required this.services});
  final ToolServices services;

  @override
  State<DedupPage> createState() => _DedupPageState();
}

class _DedupPageState extends State<DedupPage> {
  final List<String> _paths = [];
  _Mode _mode = _Mode.scan;
  bool _running = false;
  bool _cancelRequested = false;
  bool _completing = false;
  int _done = 0;
  int _total = 0;
  String _phase = '';
  String? _notice;
  DedupScanResult? _result;
  List<HistoryCompareItem> _compareItems = [];
  List<DedupFailure> _compareFailures = [];
  final Set<String> _selected = {};
  DedupService? _service;

  SettingsStore get _settings => widget.services.settings;
  bool get _lifetime =>
      _settings.stringOf('dedupScope', 'lifetime') != 'session';
  bool get _recursive => _settings.boolOf('recursiveScan', true);

  @override
  void initState() {
    super.initState();
    widget.services.intake.addListener(_onIntake);
  }

  @override
  void dispose() {
    widget.services.intake.removeListener(_onIntake);
    _cancelRequested = true;
    super.dispose();
  }

  void _onIntake() {
    if (widget.services.activeToolId.value != 'dedup') return;
    final paths = widget.services.intake.value;
    if (paths.isNotEmpty) _addPaths(paths);
  }

  Future<void> _addPaths(List<String> paths) async {
    final files = await expandVideoPaths(paths, recursive: _recursive);
    for (final file in files) {
      if (!_paths.contains(file)) _paths.add(file);
    }
    if (mounted) setState(() {});
  }

  void _progress(int done, int total, String phase) {
    if (!mounted) return;
    setState(() {
      _done = done;
      _total = total;
      _phase = phase;
    });
  }

  Future<void> _run() async {
    if (_paths.isEmpty || _running) return;
    final service = dedupServiceFromSettings(_settings);
    _service = service;
    setState(() {
      _running = true;
      _cancelRequested = false;
      _notice = null;
      _selected.clear();
      _done = 0;
      _total = 0;
      _phase = '';
    });
    try {
      if (_mode == _Mode.scan) {
        final result = await service.scan(
          List.of(_paths),
          onProgress: _progress,
          isCancelled: () => _cancelRequested,
        );
        if (!mounted) return;
        setState(() {
          _result = result;
          _selected.addAll([
            for (final g in result.groups) ...g.suggestedDeletePaths,
          ]);
          if (result.historyCorrupted) {
            _notice = tr('之前的指紋紀錄損壞，已備份為 .bak 並重新開始');
          } else if (result.cancelled) {
            _notice = tr('已取消，以下是取消前檢查完的結果');
          }
        });
        // Finish storing complete evidence in the background;
        // results above are already final.
        if (service.isLifetime && !result.cancelled) {
          setState(() => _completing = true);
          await service.completeDense(
            result.records,
            onProgress: _progress,
            isCancelled: () => _cancelRequested,
          );
          if (mounted) setState(() => _completing = false);
        }
      } else {
        final outcome = await service.compareHistory(
          List.of(_paths),
          onProgress: _progress,
          isCancelled: () => _cancelRequested,
        );
        if (!mounted) return;
        setState(() {
          _compareItems = outcome.items;
          _compareFailures = outcome.failures;
        });
      }
    } catch (e) {
      if (mounted) setState(() => _notice = trf('檢查失敗：{0}', [e]));
    } finally {
      if (mounted) {
        setState(() {
          _running = false;
          _completing = false;
        });
      }
    }
  }

  String _dateLabel(int ms) {
    if (ms <= 0) return tr('未知日期');
    final d = DateTime.fromMillisecondsSinceEpoch(ms);
    return '${d.year}-${d.month.toString().padLeft(2, '0')}-'
        '${d.day.toString().padLeft(2, '0')}';
  }

  String _matchLine(DuplicateMatch match) {
    final short = match.shorter;
    final long = match.longer;
    final evidence = trf('匹配 {0}/{1} 個取樣畫面，', [match.matched, match.usable]) +
        trf('覆蓋短版 {0}%', [(match.coverage * 100).round()]);
    return switch (match.kind) {
      DuplicateKind.exactFile =>
        trf('「{0}」與「{1}」檔案內容完全相同', [short.name, long.name]),
      DuplicateKind.sameContent =>
        '${trf('同內容重複（長度 {0} / ', [formatDuration(short.durationSec)])}'
            '${formatDuration(long.durationSec)}），$evidence',
      DuplicateKind.contained =>
        trf('短版「{0}」（{1}）', [short.name, formatDuration(short.durationSec)]) +
            trf('被長版「{0}」（{1}）包含；',
                [long.name, formatDuration(long.durationSec)]) +
            trf('短版從長版 {0} 開始，',
                [formatDuration(match.offsetSec.clamp(0, long.durationSec))]) +
            trf('長版多出 {0}。{1}', [
              formatDuration(long.durationSec - short.durationSec),
              evidence
            ]),
      DuplicateKind.speedVariant => '${trf('同內容，速度不同：短版「{0}」', [short.name])}'
            '${trf('（{0}）與長版「{1}」', [
              formatDuration(short.durationSec),
              long.name
            ])}'
            '（${formatDuration(long.durationSec)}）。$evidence',
      DuplicateKind.suspected =>
        trf('疑似重複：短版「{0}」與「{1}」，{2}。', [short.name, long.name, evidence]) +
            tr('證據未達確認門檻，刪除前請先播放確認'),
    };
  }

  Future<void> _preview(VideoFingerprint record) async {
    if (!File(record.path).existsSync()) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text(tr('這個檔案已不在原位置'))),
      );
      return;
    }
    await showDialog<void>(
      context: context,
      builder: (_) => DedupPreviewDialog(record: record),
    );
  }

  Future<void> _deleteSelected(List<VideoFingerprint> pool) async {
    final targets = pool.where((r) => _selected.contains(r.path)).toList();
    if (targets.isEmpty) return;
    final totalBytes = targets.fold<int>(0, (sum, r) => sum + r.size);
    final ok = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: Text(trf('永久刪除 {0} 支影片', [targets.length])),
        content: SizedBox(
          width: 460,
          child: SingleChildScrollView(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: [
                for (final r in targets.take(12))
                  Padding(
                    padding: const EdgeInsets.only(bottom: 4),
                    child: Text('・${r.name}',
                        style: const TextStyle(fontSize: 12.5)),
                  ),
                if (targets.length > 12)
                  Text(trf('…還有 {0} 支', [targets.length - 12]),
                      style: const TextStyle(fontSize: 12.5)),
                const SizedBox(height: space12),
                Text(
                  trf('共 {0}。這是永久刪除，不進資源回收筒，刪除後不可復原。',
                          [formatBytes(totalBytes)]) +
                      (_lifetime ? tr('指紋紀錄會保留，之後又出現相同影片時會提醒你。') : ''),
                  style: const TextStyle(fontSize: 12.5),
                ),
              ],
            ),
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dialogContext, false),
            child: Text(tr('取消')),
          ),
          FilledButton(
            style: FilledButton.styleFrom(
                backgroundColor: Theme.of(context).colorScheme.error),
            onPressed: () => Navigator.pop(dialogContext, true),
            child: Text(tr('永久刪除')),
          ),
        ],
      ),
    );
    if (ok != true || !mounted) return;
    var deleted = 0;
    final failed = <String>[];
    for (final target in targets) {
      try {
        await File(target.path).delete();
        if (File(target.path).existsSync()) {
          failed.add(target.name);
        } else {
          deleted++;
          _service?.markDeleted(target.path);
          _selected.remove(target.path);
          _paths.remove(target.path);
        }
      } catch (_) {
        failed.add(target.name);
      }
    }
    if (!mounted) return;
    setState(() {
      final result = _result;
      if (result != null) {
        final remaining =
            result.records.where((r) => File(r.path).existsSync()).toList();
        final matches = [
          for (final g in result.groups)
            ...g.matches.where((m) =>
                remaining.any((r) => r.path == m.shorter.path) &&
                remaining.any((r) => r.path == m.longer.path)),
        ];
        _result = DedupScanResult(
          records: remaining,
          groups: groupDuplicates(remaining, matches),
          historyMatches: result.historyMatches
              .where((h) => remaining.any((r) => r.path == h.current.path))
              .toList(),
          failures: result.failures,
          fromCache: result.fromCache,
          elapsedMs: result.elapsedMs,
          cancelled: result.cancelled,
          historyCorrupted: result.historyCorrupted,
        );
      }
      _compareItems = _compareItems
          .where((item) => File(item.current.path).existsSync())
          .toList();
    });
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(
      content: Text(failed.isEmpty
          ? trf('已刪除 {0} 支影片', [deleted])
          : trf('已刪除 {0} 支，{1} 支失敗', [deleted, failed.length])),
    ));
  }

  void _update(VoidCallback fn) => setState(fn);

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final result = _result;
    final pool = <VideoFingerprint>[
      if (_mode == _Mode.scan && result != null) ...result.records,
      if (_mode == _Mode.compare)
        for (final item in _compareItems) item.current,
    ];
    final selectedBytes = pool
        .where((r) => _selected.contains(r.path))
        .fold<int>(0, (sum, r) => sum + r.size);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Expanded(
          child: CustomScrollView(
            slivers: [
              SliverPadding(
                padding:
                    const EdgeInsets.fromLTRB(space14, space14, space14, 0),
                sliver: SliverToBoxAdapter(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      Text(tr('重複檢查'),
                          style: Theme.of(context).textTheme.titleLarge),
                      const SizedBox(height: space8),
                      // Current scope, always visible: never let the
                      // user think history is being kept when it is not.
                      SettingsCard(
                        children: [
                          Padding(
                            padding: const EdgeInsets.symmetric(
                                horizontal: space8, vertical: 6),
                            child: Row(
                              children: [
                                _badge(
                                  _lifetime ? tr('生涯去重') : tr('只做當下'),
                                  strong: true,
                                ),
                                const SizedBox(width: space8),
                                Expanded(
                                  child: Text(
                                    _lifetime
                                        ? tr('掃過的影片會記住完整指紋，之後跟全部舊紀錄（含已刪除）比對')
                                        : tr('只比這次選的檔案，不讀也不寫指紋紀錄'),
                                    style: TextStyle(
                                        fontSize: 12,
                                        color: scheme.onSurfaceVariant),
                                  ),
                                ),
                              ],
                            ),
                          ),
                        ],
                      ),
                      const SizedBox(height: space12),
                      Align(
                        alignment: Alignment.centerLeft,
                        child: SegmentedButton<_Mode>(
                          showSelectedIcon: false,
                          segments: [
                            ButtonSegment(
                                value: _Mode.scan, label: Text(tr('檢查這批檔案'))),
                            ButtonSegment(
                              value: _Mode.compare,
                              label: Text(tr('比對舊紀錄')),
                              enabled: _lifetime,
                            ),
                          ],
                          selected: {_mode},
                          onSelectionChanged: _running
                              ? null
                              : (selection) =>
                                  setState(() => _mode = selection.first),
                        ),
                      ),
                      if (!_lifetime) ...[
                        const SizedBox(height: space8),
                        Text(
                          tr('「比對舊紀錄」需要生涯去重：只做當下不保存指紋，沒有舊紀錄可比。到設定把比對範圍改成生涯去重即可使用。'),
                          style: TextStyle(
                              fontSize: 12, color: scheme.onSurfaceVariant),
                        ),
                      ],
                      const SizedBox(height: space12),
                      IntakeButtons(
                        onAddFiles: () async {
                          final files =
                              await pickFiles(videoExtensions.toList());
                          if (files.isNotEmpty) _addPaths(files);
                        },
                        onAddFolder: () async {
                          final folder = await pickFolder();
                          if (folder != null) _addPaths([folder]);
                        },
                        onClear: _paths.isEmpty || _running
                            ? null
                            : () => setState(() {
                                  _paths.clear();
                                  _result = null;
                                  _compareItems = [];
                                  _selected.clear();
                                }),
                        extra: [
                          FilledButton.icon(
                            onPressed: _paths.isEmpty || _running ? null : _run,
                            icon: const Icon(Icons.search, size: 17),
                            label: Text(
                                _mode == _Mode.scan ? tr('開始檢查') : tr('開始比對')),
                          ),
                          if (_running)
                            TextButton(
                              onPressed: _cancelRequested
                                  ? null
                                  : () =>
                                      setState(() => _cancelRequested = true),
                              child: Text(
                                  _cancelRequested ? tr('取消中…') : tr('取消')),
                            ),
                        ],
                      ),
                      const SizedBox(height: space8),
                      Text(
                        _paths.isEmpty
                            ? tr('把影片或資料夾拖進來，或用上方按鈕加入')
                            : trf('已加入 {0} 支影片', [_paths.length]),
                        style: TextStyle(
                            fontSize: 12.5, color: scheme.onSurfaceVariant),
                      ),
                      if (_running || _completing) ...[
                        const SizedBox(height: space12),
                        LinearProgressIndicator(
                          value: _total > 0 ? _done / _total : null,
                        ),
                        const SizedBox(height: space8),
                        Text(
                          _completing
                              ? trf('結果已完成，正在補齊完整指紋（為了之後比對舊紀錄）{0}/{1}',
                                  [_done, _total])
                              : trf('{0} {1}/{2}', [_phase, _done, _total]),
                          style: const TextStyle(fontSize: 12.5),
                        ),
                      ],
                      if (_notice != null) ...[
                        const SizedBox(height: space12),
                        Text(_notice!,
                            style:
                                TextStyle(fontSize: 12.5, color: scheme.error)),
                      ],
                    ],
                  ),
                ),
              ),
              if (_mode == _Mode.scan && result != null && !_running)
                ..._scanResultSlivers(result),
              if (_mode == _Mode.compare && !_running)
                ..._compareResultSlivers(),
              const SliverToBoxAdapter(child: SizedBox(height: space20)),
            ],
          ),
        ),
        if (_selected.isNotEmpty)
          Container(
            padding:
                const EdgeInsets.fromLTRB(space14, space8, space14, space12),
            decoration: BoxDecoration(
              border: Border(top: BorderSide(color: scheme.outlineVariant)),
            ),
            child: Row(
              children: [
                Expanded(
                  child: Text(
                    trf('已選 {0} 支 · {1}',
                        [_selected.length, formatBytes(selectedBytes)]),
                    style: const TextStyle(fontSize: 13),
                  ),
                ),
                FilledButton(
                  style: FilledButton.styleFrom(backgroundColor: scheme.error),
                  onPressed: () => _deleteSelected(pool),
                  child: Text(tr('刪除選取')),
                ),
              ],
            ),
          ),
      ],
    );
  }

  Widget _padSliver(Widget child, {double top = 0}) {
    return SliverPadding(
      padding: EdgeInsets.fromLTRB(space14, top, space14, 0),
      sliver: SliverToBoxAdapter(child: child),
    );
  }

  /// Result sections as slivers: group/history/compare cards
  /// build lazily so large folders scroll without building
  /// every card up front.
  List<Widget> _scanResultSlivers(DedupScanResult result) {
    final scheme = Theme.of(context).colorScheme;
    return [
      _padSliver(
        Text(
          trf('檢查 {0} 支 · 重複 {1} 組 · 與舊紀錄重複 {2} 支 · 無法完整檢查 {3} 支', [
                result.records.length + result.failures.length,
                result.groups.length,
                result.historyMatches.length,
                result.failures.length,
              ]) +
              (result.fromCache > 0
                  ? trf('（{0} 支沿用指紋紀錄）', [result.fromCache])
                  : ''),
          style: TextStyle(fontSize: 12.5, color: scheme.onSurfaceVariant),
        ),
        top: space12,
      ),
      if (result.groups.isNotEmpty) ...[
        _padSliver(SectionTitle(tr('這批檔案裡重複')), top: space12),
        SliverPadding(
          padding: const EdgeInsets.symmetric(horizontal: space14),
          sliver: SliverList.builder(
            itemCount: result.groups.length,
            itemBuilder: (_, i) {
              final group = result.groups[i];
              return Card(
                margin: const EdgeInsets.only(bottom: space12),
                child: Padding(
                  padding: const EdgeInsets.fromLTRB(10, 10, 10, 6),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      for (final match in group.matches)
                        Padding(
                          padding: const EdgeInsets.only(bottom: 5),
                          child: Text(_matchLine(match),
                              style: const TextStyle(
                                  fontSize: 12.5, height: 1.45)),
                        ),
                      for (final record in group.records)
                        _fileRow(record, group: group),
                      Align(
                        alignment: Alignment.centerRight,
                        child: TextButton(
                          onPressed: () async {
                            final service = _service;
                            if (service != null) {
                              for (final match in group.matches) {
                                await service.ignorePair(
                                    match.shorter, match.longer);
                              }
                            }
                            if (!mounted) return;
                            setState(() {
                              _selected
                                  .removeAll(group.records.map((r) => r.path));
                              final matches = [
                                for (final g in result.groups)
                                  if (!identical(g, group)) ...g.matches,
                              ];
                              _result = DedupScanResult(
                                records: result.records,
                                groups:
                                    groupDuplicates(result.records, matches),
                                historyMatches: result.historyMatches,
                                failures: result.failures,
                                fromCache: result.fromCache,
                                elapsedMs: result.elapsedMs,
                                cancelled: result.cancelled,
                                historyCorrupted: result.historyCorrupted,
                              );
                            });
                            ScaffoldMessenger.of(context).showSnackBar(SnackBar(
                              content: Text(tr('已忽略這組，之後不再提醒')),
                            ));
                          },
                          child: Text(tr('不是重複，忽略這組')),
                        ),
                      ),
                    ],
                  ),
                ),
              );
            },
          ),
        ),
      ],
      if (result.historyMatches.isNotEmpty) ...[
        _padSliver(SectionTitle(tr('與舊紀錄重複')), top: space12),
        SliverPadding(
          padding: const EdgeInsets.symmetric(horizontal: space14),
          sliver: SliverList.builder(
            itemCount: result.historyMatches.length,
            itemBuilder: (_, i) {
              final item = result.historyMatches[i];
              return Card(
                margin: const EdgeInsets.only(bottom: space12),
                child: Padding(
                  padding: const EdgeInsets.fromLTRB(10, 10, 10, 6),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      _historyInfo(item),
                      _fileRow(item.current),
                      _storedContactRow(item.history, tr('舊影片預覽')),
                      Align(
                        alignment: Alignment.centerRight,
                        child: TextButton(
                          onPressed: () async {
                            await _service?.ignorePair(
                                item.current, item.history);
                            if (!mounted) return;
                            setState(() {
                              _result = DedupScanResult(
                                records: result.records,
                                groups: result.groups,
                                historyMatches: result.historyMatches
                                    .where((h) => !identical(h, item))
                                    .toList(),
                                failures: result.failures,
                                fromCache: result.fromCache,
                                elapsedMs: result.elapsedMs,
                                cancelled: result.cancelled,
                                historyCorrupted: result.historyCorrupted,
                              );
                            });
                          },
                          child: Text(tr('不再提醒這組')),
                        ),
                      ),
                    ],
                  ),
                ),
              );
            },
          ),
        ),
      ],
      if (result.groups.isEmpty && result.historyMatches.isEmpty)
        _padSliver(
          Padding(
            padding: const EdgeInsets.symmetric(vertical: 28),
            child: Center(child: Text(tr('沒有發現重複影片'))),
          ),
        ),
      if (result.failures.isNotEmpty) ...[
        _padSliver(SectionTitle(tr('無法完整檢查')), top: space12),
        _padSliver(
          Text(
            tr('以下影片指紋不完整，不會被當成「確定不重複」；下次檢查會再試。'),
            style: TextStyle(fontSize: 11.5, color: scheme.onSurfaceVariant),
          ),
        ),
        SliverPadding(
          padding: const EdgeInsets.fromLTRB(space14, space8, space14, 0),
          sliver: SliverList.builder(
            itemCount: result.failures.length,
            itemBuilder: (_, i) {
              final failure = result.failures[i];
              return Padding(
                padding: const EdgeInsets.only(bottom: 5),
                child: Text(
                  trf('{0}（{1}）', [failure.name, tr(failure.error)]),
                  style: const TextStyle(fontSize: 12.5),
                ),
              );
            },
          ),
        ),
      ],
    ];
  }

  List<Widget> _compareResultSlivers() {
    if (_compareItems.isEmpty && _compareFailures.isEmpty) return const [];
    return [
      _padSliver(SectionTitle(tr('比對結果')), top: space12),
      SliverPadding(
        padding: const EdgeInsets.symmetric(horizontal: space14),
        sliver: SliverList.builder(
          itemCount: _compareItems.length,
          itemBuilder: (_, i) {
            final item = _compareItems[i];
            return Card(
              margin: const EdgeInsets.only(bottom: space12),
              child: Padding(
                padding: const EdgeInsets.fromLTRB(10, 10, 10, 10),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    if (item.verdict == HistoryVerdict.none)
                      _badge(tr('與舊紀錄無重複'), strong: true),
                    _fileRow(item.current),
                    if (item.best != null) ...[
                      _historyInfo(item.best!),
                      const SizedBox(height: space8),
                      _storedContactRow(item.best!.history, tr('舊影片預覽')),
                      const SizedBox(height: space8),
                      _contactRow(item.contactFrames, tr('這支影片預覽')),
                      Align(
                        alignment: Alignment.centerRight,
                        child: TextButton(
                          onPressed: () async {
                            await _service?.ignorePair(
                                item.current, item.best!.history);
                            if (!mounted) return;
                            setState(() {
                              _compareItems = [
                                for (final other in _compareItems)
                                  if (identical(other, item))
                                    HistoryCompareItem(
                                      current: other.current,
                                      verdict: HistoryVerdict.none,
                                      contactFrames: other.contactFrames,
                                    )
                                  else
                                    other,
                              ];
                            });
                          },
                          child: Text(tr('不再提醒這組')),
                        ),
                      ),
                    ],
                  ],
                ),
              ),
            );
          },
        ),
      ),
      SliverPadding(
        padding: const EdgeInsets.symmetric(horizontal: space14),
        sliver: SliverList.builder(
          itemCount: _compareFailures.length,
          itemBuilder: (_, i) {
            final failure = _compareFailures[i];
            return Padding(
              padding: const EdgeInsets.only(bottom: 5),
              child: Text(
                trf('{0}（{1}）', [failure.name, tr(failure.error)]),
                style: const TextStyle(fontSize: 12.5),
              ),
            );
          },
        ),
      ),
    ];
  }
}
