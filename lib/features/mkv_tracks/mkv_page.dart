/// MKV track editor page: file list, per-track editing
/// (include / language / title / default / forced / order),
/// external subtitles and font attachments, batch rule apply.
/// Tag-only edits run mkvpropedit in place (with backup);
/// anything else runs mkvmerge into a new file.
library;

import 'dart:io';

import 'package:material_ui/material_ui.dart';

import '../../app/design_tokens.dart';
import '../../app/file_intake.dart';
import '../../app/shared_widgets.dart';
import '../../app/tool_registry.dart';
import '../../core/engine/engine_locator.dart';
import '../../core/engine/process_runner.dart';
import '../../core/fs/output_naming.dart';
import '../../core/jobs/job_queue.dart';
import '../../core/l10n.dart';
import '../../core/probe/media_probe.dart';
import 'mkv_logic.dart';

class _MkvEntry {
  _MkvEntry(this.path);
  final String path;
  MkvIdentification? info;
  String? error;
  List<TrackEdit> edits = [];
  bool orderChanged = false;

  String get fileName => path.split(Platform.pathSeparator).last;
}

class MkvPage extends StatefulWidget {
  const MkvPage({super.key, required this.services});
  final ToolServices services;

  @override
  State<MkvPage> createState() => _MkvPageState();
}

class _MkvPageState extends State<MkvPage> {
  final List<_MkvEntry> _entries = [];
  final List<SubtitleInput> _subtitles = [];
  final List<String> _fonts = [];
  int _selected = 0;
  String? _customDir;
  late bool _backup;

  bool get _recursive => widget.services.settings.boolOf('recursiveScan', true);

  @override
  void initState() {
    super.initState();
    _backup = widget.services.settings.boolOf('propeditBackup', true);
    widget.services.intake.addListener(_onIntake);
  }

  @override
  void dispose() {
    widget.services.intake.removeListener(_onIntake);
    super.dispose();
  }

  void _onIntake() {
    if (widget.services.activeToolId.value != 'mkv_tracks') return;
    final paths = widget.services.intake.value;
    if (paths.isNotEmpty) _addPaths(paths);
  }

  Future<void> _addPaths(List<String> paths) async {
    final files = await expandPaths(
      paths,
      extensions: videoExtensions,
      recursive: _recursive,
    );
    for (final path in files) {
      if (_entries.any((e) => e.path == path)) continue;
      final entry = _MkvEntry(path);
      _entries.add(entry);
      _identify(entry);
    }
    if (mounted) setState(() {});
  }

  Future<void> _identify(_MkvEntry entry) async {
    try {
      final mkvmerge = EngineLocator.locate(Engine.mkvmerge);
      if (mkvmerge == null) {
        throw EngineException(EngineError.engineMissing, '', 'mkvmerge');
      }
      final result = await ProcessRunner.run(mkvmerge, ['-J', entry.path]);
      final info = parseMkvmergeIdentification(entry.path, result.stdout);
      if (info.tracks.isEmpty) {
        throw EngineException(EngineError.fileDamaged, result.stderr);
      }
      entry.info = info;
      entry.edits = [for (final t in info.tracks) TrackEdit.fromTrack(t)];
    } catch (e) {
      entry.error = '$e';
    }
    if (mounted) setState(() {});
  }

  _MkvEntry? get _current => _entries.isEmpty
      ? null
      : _entries[_selected.clamp(0, _entries.length - 1)];

  bool _entryCanPropedit(_MkvEntry entry) =>
      entry.info != null &&
      canPropedit(
        info: entry.info!,
        edits: entry.edits,
        subtitles: _subtitles,
        fonts: _fonts,
        orderChanged: entry.orderChanged,
      );

  bool _entryHasWork(_MkvEntry entry) {
    if (entry.info == null) return false;
    if (_subtitles.isNotEmpty || _fonts.isNotEmpty) return true;
    if (entry.orderChanged) return true;
    if (entry.edits.any((e) => !e.include)) return true;
    return anyTagChange(entry.edits);
  }

  bool get _canStart => _entries.isNotEmpty && _entries.every(_entryHasWork);

  void _applyToAll() {
    final source = _current;
    if (source == null) return;
    setState(() {
      for (final entry in _entries) {
        if (identical(entry, source)) continue;
        for (var i = 0; i < entry.edits.length; i++) {
          if (i >= source.edits.length) break;
          final from = source.edits[i];
          final to = entry.edits[i];
          if (from.source.type != to.source.type) continue;
          to.include = from.include;
          to.language = from.language;
          to.title = from.title;
          to.isDefault = from.isDefault;
          to.isForced = from.isForced;
        }
      }
    });
  }

  void _start() {
    final jobs = widget.services.jobs;
    for (final entry in _entries) {
      final info = entry.info!;
      final edits = entry.edits;
      final subtitles = List.of(_subtitles);
      final fonts = List.of(_fonts);
      final outDir = outputDirFor(entry.path, _customDir);
      final title = trf('MKV 軌道編輯：{0}', [entry.fileName]);
      if (_entryCanPropedit(entry)) {
        jobs.submit(
          title: title,
          kind: JobKind.copy,
          outputDir: dirName(entry.path),
          run: (ctx) async {
            final propedit = EngineLocator.locate(Engine.mkvpropedit);
            if (propedit == null) {
              throw EngineException(
                EngineError.engineMissing,
                '',
                'mkvpropedit',
              );
            }
            if (_backup) {
              final backupPath = uniqueOutputPath(
                dirName(entry.path),
                '${baseNameNoExt(entry.path)}-backup',
                'mkv',
              );
              await File(entry.path).copy(backupPath);
              ctx.log('backup: $backupPath');
            }
            await ProcessRunner.run(
              propedit,
              buildPropeditArgs(entry.path, edits),
              onStarted: ctx.attach,
              onLine: ctx.log,
            );
            // Re-identify to confirm the tags landed.
            final mkvmerge = EngineLocator.locate(Engine.mkvmerge)!;
            final result = await ProcessRunner.run(mkvmerge, [
              '-J',
              entry.path,
            ]);
            final after = parseMkvmergeIdentification(
              entry.path,
              result.stdout,
            );
            for (var i = 0; i < edits.length; i++) {
              final track = after.tracks[i];
              if ((track.language ?? 'und') != edits[i].language &&
                  edits[i].tagsChanged) {
                throw EngineException(
                  EngineError.verifyFailed,
                  'track $i language',
                );
              }
            }
            return entry.path;
          },
        );
      } else {
        final base = baseNameNoExt(entry.path);
        final finalPath = uniqueOutputPath(outDir, base, 'mkv');
        final jobId = jobs.nextId();
        jobs.submit(
          title: title,
          kind: JobKind.copy,
          outputDir: outDir,
          run: (ctx) async {
            final mkvmerge = EngineLocator.locate(Engine.mkvmerge);
            if (mkvmerge == null) {
              throw EngineException(EngineError.engineMissing, '', 'mkvmerge');
            }
            return produceVerifiedOutput(
              ctx: ctx,
              jobId: jobId,
              finalPath: finalPath,
              estimatedBytes: await File(entry.path).length(),
              produce: (tempPath) async {
                await ProcessRunner.run(
                  mkvmerge,
                  buildMkvmergeArgs(
                    inputPath: entry.path,
                    outputPath: tempPath,
                    edits: edits,
                    subtitles: subtitles,
                    fonts: fonts,
                  ),
                  // mkvmerge exit 1 = warnings only.
                  okExitCodes: const {0, 1},
                  onStarted: ctx.attach,
                  onLine: (line) {
                    ctx.log(line);
                    final f = mkvmergeProgressFraction(line);
                    if (f != null) ctx.progress(f);
                  },
                );
              },
              verify: (tempPath) async {
                final result = await ProcessRunner.run(mkvmerge, [
                  '-J',
                  tempPath,
                ]);
                final out = parseMkvmergeIdentification(
                  tempPath,
                  result.stdout,
                );
                final expected =
                    edits.where((e) => e.include).length + subtitles.length;
                return out.tracks.length == expected &&
                    out.attachmentCount >= info.attachmentCount + fonts.length;
              },
            );
          },
        );
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final current = _current;
    return Padding(
      padding: const EdgeInsets.all(space14),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              Text(
                tr('MKV 軌道編輯'),
                style: Theme.of(context).textTheme.titleLarge,
              ),
              HelpIcon(
                '只改語言、標題、預設/強制旗標時，直接改檔案裡的標籤，不重寫整個檔案，所以很快。過程中斷電有損壞風險，建議開備份。',
              ),
              const Spacer(),
              if (_entries.isNotEmpty)
                Text(
                  trf('{0} 個檔案', [_entries.length]),
                  style: TextStyle(
                    fontSize: 12,
                    color: scheme.onSurfaceVariant,
                  ),
                ),
            ],
          ),
          const SizedBox(height: space4),
          Text(
            tr('字幕封裝、增刪軌道、語言與旗標編輯。只改標籤時原地修改，其餘輸出新檔。'),
            style: TextStyle(fontSize: 12.5, color: scheme.onSurfaceVariant),
          ),
          const SizedBox(height: space12),
          IntakeButtons(
            onAddFiles: () async =>
                _addPaths(await pickFiles(videoExtensions.toList())),
            onAddFolder: () async {
              final dir = await pickFolder();
              if (dir != null) _addPaths([dir]);
            },
            onClear: _entries.isEmpty
                ? null
                : () => setState(() {
                    _entries.clear();
                    _selected = 0;
                  }),
            extra: [
              FilledButton.tonalIcon(
                onPressed: () async {
                  final paths = await pickFiles(subtitleExtensions.toList());
                  setState(
                    () => _subtitles.addAll(paths.map(SubtitleInput.new)),
                  );
                },
                icon: const Icon(Icons.subtitles_outlined, size: 17),
                label: Text(tr('加入字幕檔')),
              ),
              FilledButton.tonalIcon(
                onPressed: () async {
                  final paths = await pickFiles(fontExtensions.toList());
                  setState(() => _fonts.addAll(paths));
                },
                icon: const Icon(Icons.font_download_outlined, size: 17),
                label: Text(tr('加入字型附件')),
              ),
            ],
          ),
          const SizedBox(height: space12),
          Expanded(
            child: _entries.isEmpty
                ? EmptyState(
                    icon: Icons.subtitles_outlined,
                    text: '把影片或資料夾拖進來，或用上方按鈕加入',
                  )
                : Row(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      SizedBox(
                        width: 300,
                        child: ListView.separated(
                          itemCount: _entries.length,
                          separatorBuilder: (context, index) =>
                              const SizedBox(height: space8),
                          itemBuilder: (context, i) =>
                              _fileCard(_entries[i], i),
                        ),
                      ),
                      const SizedBox(width: space12),
                      Expanded(
                        child: current == null
                            ? EmptyState(
                                icon: Icons.touch_app_outlined,
                                text: '先在左邊選一個檔案',
                              )
                            : _editor(current),
                      ),
                    ],
                  ),
          ),
          const SizedBox(height: space12),
          SettingsCard(
            children: [
              SwitchRow(
                label: '修改前先備份一份',
                value: _backup,
                helpText:
                    '只改語言、標題、預設/強制旗標時，直接改檔案裡的標籤，不重寫整個檔案，所以很快。過程中斷電有損壞風險，建議開備份。',
                onChanged: (v) {
                  setState(() => _backup = v);
                  widget.services.settings.set('propeditBackup', v);
                },
              ),
              Padding(
                padding: const EdgeInsets.symmetric(
                  horizontal: space8,
                  vertical: 6,
                ),
                child: OutputFolderRow(
                  customDir: _customDir,
                  onChanged: (dir) => setState(() => _customDir = dir),
                ),
              ),
            ],
          ),
          const SizedBox(height: space12),
          Row(
            mainAxisAlignment: MainAxisAlignment.end,
            children: [
              if (_entries.length > 1)
                TextButton(onPressed: _applyToAll, child: Text(tr('套用到全部檔案'))),
              const SizedBox(width: space8),
              FilledButton.icon(
                onPressed: _canStart ? _start : null,
                icon: const Icon(Icons.play_arrow, size: 17),
                label: Text(tr('開始處理')),
              ),
            ],
          ),
        ],
      ),
    );
  }

  Widget _fileCard(_MkvEntry entry, int index) {
    final scheme = Theme.of(context).colorScheme;
    final selected = index == _selected;
    final info = entry.info;
    return Card(
      color: selected ? scheme.primaryContainer : null,
      child: InkWell(
        borderRadius: BorderRadius.circular(cardRadius),
        onTap: () => setState(() => _selected = index),
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: space12, vertical: 9),
          child: Row(
            children: [
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      entry.fileName,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        fontSize: 13,
                        fontWeight: selected
                            ? FontWeight.w600
                            : FontWeight.w400,
                        color: selected
                            ? scheme.onPrimaryContainer
                            : scheme.onSurface,
                      ),
                    ),
                    const SizedBox(height: 2),
                    Text(
                      entry.error != null
                          ? tr('讀不到這個檔案的規格')
                          : info == null
                          ? tr('讀取中…')
                          : '${formatDuration(info.durationSeconds)} · '
                                '${trf('{0} 條軌道', [info.tracks.length])}'
                                ' · ${_entryCanPropedit(entry) ? tr('只改標籤：原地修改，不產生新檔') : tr('增刪軌道：輸出新檔，原始檔不動')}',
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        fontSize: 11.5,
                        color: entry.error != null
                            ? scheme.error
                            : selected
                            ? scheme.onPrimaryContainer
                            : scheme.onSurfaceVariant,
                      ),
                    ),
                  ],
                ),
              ),
              SmallIconButton(
                icon: Icons.close,
                onPressed: () => setState(() {
                  _entries.remove(entry);
                  if (_selected >= _entries.length) {
                    _selected = _entries.isEmpty ? 0 : _entries.length - 1;
                  }
                }),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _editor(_MkvEntry entry) {
    final scheme = Theme.of(context).colorScheme;
    if (entry.info == null) {
      return EmptyState(
        icon: Icons.hourglass_empty,
        text: entry.error != null ? '讀不到這個檔案的規格' : '讀取中…',
      );
    }
    return ListView(
      children: [
        SectionTitle(tr('軌道')),
        Card(
          child: Padding(
            padding: const EdgeInsets.all(cardInset),
            child: Column(
              children: [
                for (var i = 0; i < entry.edits.length; i++)
                  _trackEditor(entry, i),
              ],
            ),
          ),
        ),
        if (_subtitles.isNotEmpty) ...[
          const SizedBox(height: space12),
          SectionTitle(tr('外部字幕（套用到每個檔案）')),
          Card(
            child: Padding(
              padding: const EdgeInsets.all(cardInset),
              child: Column(
                children: [for (final sub in _subtitles) _subtitleEditor(sub)],
              ),
            ),
          ),
        ],
        if (_fonts.isNotEmpty) ...[
          const SizedBox(height: space12),
          SectionTitle(tr('字型附件')),
          Card(
            child: Padding(
              padding: const EdgeInsets.all(cardInset),
              child: Column(
                children: [
                  for (final font in _fonts)
                    Row(
                      children: [
                        const Icon(Icons.font_download_outlined, size: 16),
                        const SizedBox(width: space8),
                        Expanded(
                          child: Text(
                            font.split(Platform.pathSeparator).last,
                            overflow: TextOverflow.ellipsis,
                            style: const TextStyle(fontSize: 12.5),
                          ),
                        ),
                        SmallIconButton(
                          icon: Icons.close,
                          onPressed: () => setState(() => _fonts.remove(font)),
                        ),
                      ],
                    ),
                ],
              ),
            ),
          ),
        ],
        const SizedBox(height: space8),
        Text(
          _entryCanPropedit(entry)
              ? tr('只改標籤：原地修改，不產生新檔')
              : tr('增刪軌道：輸出新檔，原始檔不動'),
          style: TextStyle(fontSize: 12, color: scheme.onSurfaceVariant),
        ),
      ],
    );
  }

  String _typeLabel(TrackType type) => switch (type) {
    TrackType.video => tr('影片'),
    TrackType.audio => tr('音訊'),
    TrackType.subtitle => tr('字幕'),
    TrackType.attachment => tr('附件'),
    _ => tr('資料'),
  };

  Widget _trackEditor(_MkvEntry entry, int index) {
    final scheme = Theme.of(context).colorScheme;
    final edit = entry.edits[index];
    final track = edit.source;
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 4),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Checkbox(
            value: edit.include,
            visualDensity: VisualDensity.compact,
            onChanged: (v) => setState(() => edit.include = v ?? true),
          ),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  '${_typeLabel(track.type)} · ${track.codec}'
                  '${track.spec.isNotEmpty ? ' · ${track.spec}' : ''}',
                  style: TextStyle(
                    fontSize: 12.5,
                    color: edit.include
                        ? scheme.onSurface
                        : scheme.onSurfaceVariant,
                  ),
                ),
                const SizedBox(height: 4),
                Row(
                  children: [
                    _LanguagePicker(
                      value: edit.language,
                      onChanged: (v) => setState(() => edit.language = v),
                    ),
                    const SizedBox(width: space8),
                    Expanded(
                      child: TextFormField(
                        key: ValueKey('title-${entry.path}-$index'),
                        initialValue: edit.title,
                        style: const TextStyle(fontSize: 12.5),
                        decoration: InputDecoration(
                          hintText: tr('標題'),
                          isDense: true,
                        ),
                        onChanged: (v) => edit.title = v,
                      ),
                    ),
                    const SizedBox(width: space8),
                    _FlagToggle(
                      label: tr('預設'),
                      value: edit.isDefault,
                      onChanged: (v) => setState(() => edit.isDefault = v),
                    ),
                    _FlagToggle(
                      label: tr('強制'),
                      value: edit.isForced,
                      helpText: '強制字幕會在播放器不顯示一般字幕時仍被顯示，常用於外語對白翻譯。',
                      onChanged: (v) => setState(() => edit.isForced = v),
                    ),
                  ],
                ),
              ],
            ),
          ),
          Column(
            children: [
              SmallIconButton(
                icon: Icons.keyboard_arrow_up,
                onPressed: index == 0
                    ? null
                    : () => setState(() {
                        final item = entry.edits.removeAt(index);
                        entry.edits.insert(index - 1, item);
                        entry.orderChanged = true;
                      }),
              ),
              SmallIconButton(
                icon: Icons.keyboard_arrow_down,
                onPressed: index == entry.edits.length - 1
                    ? null
                    : () => setState(() {
                        final item = entry.edits.removeAt(index);
                        entry.edits.insert(index + 1, item);
                        entry.orderChanged = true;
                      }),
              ),
            ],
          ),
        ],
      ),
    );
  }

  Widget _subtitleEditor(SubtitleInput sub) {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 4),
      child: Row(
        children: [
          const Icon(Icons.subtitles_outlined, size: 16),
          const SizedBox(width: space8),
          Expanded(
            flex: 2,
            child: Text(
              sub.path.split(Platform.pathSeparator).last,
              overflow: TextOverflow.ellipsis,
              style: const TextStyle(fontSize: 12.5),
            ),
          ),
          _LanguagePicker(
            value: sub.language,
            onChanged: (v) => setState(() => sub.language = v),
          ),
          const SizedBox(width: space8),
          Expanded(
            child: TextFormField(
              initialValue: sub.title,
              style: const TextStyle(fontSize: 12.5),
              decoration: InputDecoration(hintText: tr('標題'), isDense: true),
              onChanged: (v) => sub.title = v,
            ),
          ),
          _FlagToggle(
            label: tr('預設'),
            value: sub.isDefault,
            onChanged: (v) => setState(() => sub.isDefault = v),
          ),
          _FlagToggle(
            label: tr('強制'),
            value: sub.isForced,
            onChanged: (v) => setState(() => sub.isForced = v),
          ),
          SmallIconButton(
            icon: Icons.close,
            onPressed: () => setState(() => _subtitles.remove(sub)),
          ),
        ],
      ),
    );
  }
}

/// Language selector: expanding chip row in a dialog-free
/// popup anchored to the button; writes BCP-47 codes.
class _LanguagePicker extends StatelessWidget {
  const _LanguagePicker({required this.value, required this.onChanged});
  final String value;
  final ValueChanged<String> onChanged;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final options = commonLanguages.contains(value)
        ? commonLanguages
        : [value, ...commonLanguages];
    return PopupMenuButton<String>(
      initialValue: value,
      onSelected: onChanged,
      itemBuilder: (context) => [
        for (final code in options)
          PopupMenuItem<String>(
            value: code,
            height: 34,
            child: Text(
              languageDisplayName(code),
              style: const TextStyle(fontSize: 12.5),
            ),
          ),
      ],
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 7),
        decoration: BoxDecoration(
          color: scheme.surfaceContainerHighest,
          borderRadius: BorderRadius.circular(innerRadius),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Text(
              languageDisplayName(value),
              style: const TextStyle(fontSize: 12.5),
            ),
            Icon(Icons.expand_more, size: 15, color: scheme.onSurfaceVariant),
          ],
        ),
      ),
    );
  }
}

/// Localized display name for a language code. The code itself
/// is what gets written into the file.
String languageDisplayName(String code) {
  return switch (code) {
    'und' => tr('未指定'),
    'zh-TW' => tr('繁體中文'),
    'zh-CN' => tr('簡體中文'),
    'ja' => tr('日文'),
    'en' => tr('英文'),
    'ko' => tr('韓文'),
    'yue' => tr('粵語'),
    'fr' => tr('法文'),
    'de' => tr('德文'),
    'es' => tr('西班牙文'),
    'pt' => tr('葡萄牙文'),
    'ru' => tr('俄文'),
    'it' => tr('義大利文'),
    'th' => tr('泰文'),
    'vi' => tr('越南文'),
    'id' => tr('印尼文'),
    'ms' => tr('馬來文'),
    'hi' => tr('印地文'),
    'ar' => tr('阿拉伯文'),
    _ => code,
  };
}

class _FlagToggle extends StatelessWidget {
  const _FlagToggle({
    required this.label,
    required this.value,
    required this.onChanged,
    this.helpText,
  });
  final String label;
  final bool value;
  final ValueChanged<bool> onChanged;
  final String? helpText;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        Material(
          color: value
              ? scheme.primaryContainer
              : scheme.surfaceContainerHighest,
          borderRadius: BorderRadius.circular(chipRadius),
          clipBehavior: Clip.antiAlias,
          child: InkWell(
            onTap: () => onChanged(!value),
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 5),
              child: Text(
                label,
                style: TextStyle(
                  fontSize: 11.5,
                  fontWeight: value ? FontWeight.w600 : FontWeight.w400,
                  color: value
                      ? scheme.onPrimaryContainer
                      : scheme.onSurfaceVariant,
                ),
              ),
            ),
          ),
        ),
        if (helpText != null) HelpIcon(helpText!),
        const SizedBox(width: 4),
      ],
    );
  }
}
