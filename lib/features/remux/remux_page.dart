/// Remux tool page: file list with probed specs, target
/// container drawer, per-track keep/drop/convert decisions for
/// tracks that do not fit, batch submission to the job queue.
library;

import 'package:material_ui/material_ui.dart';

import '../../app/design_tokens.dart';
import '../../app/file_intake.dart';
import '../../app/shared_widgets.dart';
import '../../app/tool_registry.dart';
import '../../core/crash_log.dart';
import '../../core/engine/engine_locator.dart';
import '../../core/engine/process_runner.dart';
import '../../core/fs/output_naming.dart';
import '../../core/jobs/job_queue.dart';
import '../../core/l10n.dart';
import '../../core/probe/media_probe.dart';
import 'remux_logic.dart';

class _RemuxEntry {
  _RemuxEntry(this.path);
  final String path;
  MediaInfo? info;
  String? error;
  List<TrackPlan> plans = [];

  String get fileName => fileNameOf(path);
}

class RemuxPage extends StatefulWidget {
  const RemuxPage({super.key, required this.services});
  final ToolServices services;

  @override
  State<RemuxPage> createState() => _RemuxPageState();
}

class _RemuxPageState extends State<RemuxPage> {
  final List<_RemuxEntry> _entries = [];
  MediaContainer _target = MediaContainer.mp4;
  String? _customDir;
  int? _expanded;

  bool get _recursive => widget.services.settings.boolOf('recursiveScan', true);

  @override
  void initState() {
    super.initState();
    widget.services.intake.addListener(_onIntake);
  }

  @override
  void dispose() {
    widget.services.intake.removeListener(_onIntake);
    super.dispose();
  }

  void _onIntake() {
    if (widget.services.activeToolId.value != 'remux') return;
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
      final entry = _RemuxEntry(path);
      _entries.add(entry);
      _probe(entry);
    }
    if (mounted) setState(() {});
  }

  Future<void> _probe(_RemuxEntry entry) async {
    try {
      final info = await MediaProbe.probe(entry.path);
      entry.info = info;
      entry.plans = planRemux(_target, info);
    } catch (e, st) {
      CrashLog.write('probe failed: ${entry.path}', e, st);
      entry.error = '$e';
    }
    if (mounted) setState(() {});
  }

  void _setTarget(MediaContainer target) {
    setState(() {
      _target = target;
      for (final entry in _entries) {
        if (entry.info != null) entry.plans = planRemux(target, entry.info!);
      }
    });
  }

  int get _undecidedCount => _entries
      .expand((e) => e.plans)
      .where((p) => p.action == TrackAction.undecided)
      .length;

  bool get _canStart =>
      _entries.isNotEmpty &&
      _entries.every((e) => e.info != null && planReady(e.plans));

  void _bulkAction(TrackAction action) {
    setState(() {
      for (final entry in _entries) {
        for (final plan in entry.plans) {
          if (plan.action != TrackAction.undecided) continue;
          plan.action =
              action == TrackAction.convert && plan.convertCodec == null
                  ? TrackAction.drop
                  : action;
        }
      }
    });
  }

  void _start() {
    final jobs = widget.services.jobs;
    for (final entry in _entries) {
      final info = entry.info!;
      final plans = entry.plans;
      final outDir = outputDirFor(entry.path, _customDir);
      final base = baseNameNoExt(entry.path);
      final sameMediaContainer = info.extension == _target.extension;
      final finalPath = uniqueOutputPath(
        outDir,
        sameMediaContainer ? '$base-remux' : base,
        _target.extension,
      );
      final jobId = jobs.nextId();
      jobs.submit(
        title: trf('封裝轉換：{0}', [entry.fileName]),
        kind: planNeedsEncode(plans) ? JobKind.encode : JobKind.copy,
        outputDir: outDir,
        run: (ctx) async {
          final ffmpeg = EngineLocator.locate(Engine.ffmpeg);
          if (ffmpeg == null) {
            throw EngineException(EngineError.engineMissing, '', 'ffmpeg');
          }
          return produceVerifiedOutput(
            ctx: ctx,
            jobId: jobId,
            finalPath: finalPath,
            estimatedBytes: info.sizeBytes,
            produce: (tempPath) async {
              await ProcessRunner.run(
                ffmpeg,
                buildRemuxArgs(
                  inputPath: entry.path,
                  outputPath: tempPath,
                  target: _target,
                  plans: plans,
                ),
                onStarted: ctx.attach,
                onLine: (line) {
                  ctx.log(line);
                  final f = ffmpegProgressFraction(line, info.durationSeconds);
                  if (f != null) ctx.progress(f);
                },
              );
            },
            verify: (tempPath) async {
              final out = await MediaProbe.probe(tempPath);
              final kept = plans
                  .where(
                    (p) =>
                        p.action == TrackAction.copy ||
                        p.action == TrackAction.convert,
                  )
                  .length;
              if (out.tracks.length != kept) return false;
              final inDur = info.durationSeconds;
              final outDur = out.durationSeconds;
              if (inDur != null && outDur != null) {
                if ((inDur - outDur).abs() > 2.0) return false;
              }
              return true;
            },
          );
        },
      );
    }
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Padding(
      padding: const EdgeInsets.all(space14),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              Text(tr('封裝轉換'), style: Theme.of(context).textTheme.titleLarge),
              HelpIcon(
                '封裝是裝影片的盒子（MKV、MP4…）。換盒子不動裡面的影像與聲音，所以無損又快；但有些編碼裝不進某些盒子，那些軌道要捨棄或轉換。',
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
            tr('只換封裝、不重新編碼，畫質不變。裝不進目標容器的軌道會先列出來讓你選。'),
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
                : () => setState(() => _entries.clear()),
          ),
          const SizedBox(height: space12),
          SettingsCard(
            children: [
              DrawerRow<MediaContainer>(
                label: '目標容器',
                value: _target,
                options: MediaContainer.values,
                labelOf: (c) => c.label,
                onChanged: _setTarget,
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
          if (_undecidedCount > 0) ...[
            const SizedBox(height: space12),
            Card(
              color: scheme.errorContainer,
              child: Padding(
                padding: const EdgeInsets.all(space12),
                child: Row(
                  children: [
                    Icon(
                      Icons.warning_amber_outlined,
                      size: 18,
                      color: scheme.onErrorContainer,
                    ),
                    const SizedBox(width: space8),
                    Expanded(
                      child: Text(
                        trf('{0} 條軌道裝不進 {1}，請選擇處理方式', [
                          _undecidedCount,
                          _target.label,
                        ]),
                        style: TextStyle(
                          fontSize: 12.5,
                          color: scheme.onErrorContainer,
                        ),
                      ),
                    ),
                    TextButton(
                      onPressed: () => _bulkAction(TrackAction.drop),
                      child: Text(tr('全部捨棄')),
                    ),
                    TextButton(
                      onPressed: () => _bulkAction(TrackAction.convert),
                      child: Text(tr('全部轉換')),
                    ),
                  ],
                ),
              ),
            ),
          ],
          const SizedBox(height: space12),
          Expanded(
            child: _entries.isEmpty
                ? EmptyState(
                    icon: Icons.swap_horiz,
                    text: '把影片或資料夾拖進來，或用上方按鈕加入',
                  )
                : ListView.separated(
                    itemCount: _entries.length,
                    separatorBuilder: (context, index) =>
                        const SizedBox(height: space8),
                    itemBuilder: (context, i) => _entryCard(_entries[i], i),
                  ),
          ),
          const SizedBox(height: space12),
          Row(
            mainAxisAlignment: MainAxisAlignment.end,
            children: [
              FilledButton.icon(
                onPressed: _canStart ? _start : null,
                icon: const Icon(Icons.play_arrow, size: 17),
                label: Text(tr('開始轉換')),
              ),
            ],
          ),
        ],
      ),
    );
  }

  Widget _entryCard(_RemuxEntry entry, int index) {
    final scheme = Theme.of(context).colorScheme;
    final info = entry.info;
    final expanded = _expanded == index;
    return Card(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          InkWell(
            borderRadius: BorderRadius.circular(cardRadius),
            onTap: () => setState(() => _expanded = expanded ? null : index),
            child: Padding(
              padding: const EdgeInsets.symmetric(
                horizontal: space12,
                vertical: 9,
              ),
              child: Row(
                children: [
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          entry.fileName,
                          overflow: TextOverflow.ellipsis,
                          style: const TextStyle(fontSize: 13),
                        ),
                        const SizedBox(height: 2),
                        Text(
                          entry.error != null
                              ? tr('讀不到這個檔案的規格')
                              : info == null
                                  ? tr('讀取中…')
                                  : '${info.extension.toUpperCase()} → '
                                      '${_target.label} · '
                                      '${formatDuration(info.durationSeconds)} · '
                                      '${formatBytes(info.sizeBytes)}'
                                      '${info.firstVideo != null ? ' · ${info.firstVideo!.spec}' : ''}',
                          style: TextStyle(
                            fontSize: 11.5,
                            color: entry.error != null
                                ? scheme.error
                                : scheme.onSurfaceVariant,
                          ),
                        ),
                      ],
                    ),
                  ),
                  Icon(
                    expanded ? Icons.expand_less : Icons.expand_more,
                    size: 18,
                    color: scheme.onSurfaceVariant,
                  ),
                  SmallIconButton(
                    icon: Icons.close,
                    onPressed: () => setState(() => _entries.remove(entry)),
                  ),
                ],
              ),
            ),
          ),
          if (expanded && info != null)
            Padding(
              padding: const EdgeInsets.fromLTRB(space12, 0, space12, 10),
              child: Column(
                children: [for (final plan in entry.plans) _trackRow(plan)],
              ),
            ),
        ],
      ),
    );
  }

  Widget _trackRow(TrackPlan plan) {
    final scheme = Theme.of(context).colorScheme;
    final track = plan.track;
    final typeLabel = switch (track.type) {
      TrackType.video => tr('影片'),
      TrackType.audio => tr('音訊'),
      TrackType.subtitle => tr('字幕'),
      TrackType.attachment => tr('附件'),
      _ => tr('資料'),
    };
    final fits = trackFits(_target, track);
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 3),
      child: Row(
        children: [
          SizedBox(
            width: 52,
            child: Text(
              typeLabel,
              style: TextStyle(fontSize: 12, color: scheme.onSurfaceVariant),
            ),
          ),
          Expanded(
            child: Text(
              '${track.spec}${track.title != null ? ' · ${track.title}' : ''}'
              '${track.isDefault ? ' · ${tr('預設')}' : ''}'
              '${track.isForced ? ' · ${tr('強制')}' : ''}',
              overflow: TextOverflow.ellipsis,
              style: const TextStyle(fontSize: 12.5),
            ),
          ),
          if (fits)
            Checkbox(
              value: plan.action == TrackAction.copy,
              visualDensity: VisualDensity.compact,
              onChanged: (keep) => setState(
                () => plan.action =
                    keep == true ? TrackAction.copy : TrackAction.drop,
              ),
            )
          else if (plan.convertCodec == null)
            Text(
              tr('此軌道無法轉換，只能捨棄'),
              style: TextStyle(fontSize: 11.5, color: scheme.error),
            )
          else
            SegmentedButton<TrackAction>(
              showSelectedIcon: false,
              segments: [
                ButtonSegment(value: TrackAction.drop, label: Text(tr('捨棄'))),
                ButtonSegment(
                  value: TrackAction.convert,
                  label: Text(tr('轉換（有損）')),
                ),
              ],
              selected: plan.action == TrackAction.undecided
                  ? const {}
                  : {plan.action},
              emptySelectionAllowed: true,
              onSelectionChanged: (selection) => setState(
                () => plan.action =
                    selection.isEmpty ? TrackAction.undecided : selection.first,
              ),
            ),
        ],
      ),
    );
  }
}
