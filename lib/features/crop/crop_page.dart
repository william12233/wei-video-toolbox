/// Black-bar crop page: batch-detect left/right black bars
/// from 13 sampled frames, only high-consistency videos
/// pre-selected, preview with manual boundary sliders, export
/// re-encoded H.264 MP4 into a 「裁切結果」 subfolder through
/// the job queue. Originals are never modified; subtitle
/// tracks are not kept (stated on the page).
library;

import 'dart:io';
import 'dart:typed_data';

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
import '../dedup/dedup_scanner.dart';
import '../dedup/dedup_service.dart' show expandVideoPaths;
import 'crop_logic.dart';

class _CropItem {
  _CropItem(this.path);
  final String path;
  String get name => fileNameOf(path);
  int size = 0;
  double durationSec = 0;
  int width = 0;
  int height = 0;
  bool hasAudio = false;
  CropDecision decision = CropDecision();
  Uint8List? previewJpeg;

  /// '', 'exporting', 'exported', 'failed'
  String status = '';
  String? encoder;
  String? exportError;
}

class CropPage extends StatefulWidget {
  const CropPage({super.key, required this.services});
  final ToolServices services;

  @override
  State<CropPage> createState() => _CropPageState();
}

class _CropPageState extends State<CropPage> {
  final List<String> _paths = [];
  List<_CropItem> _items = [];
  bool _scanning = false;
  bool _cancelRequested = false;
  int _done = 0;
  int _total = 0;
  String? _notice;

  bool get _recursive => widget.services.settings.boolOf('recursiveScan', true);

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
    if (widget.services.activeToolId.value != 'crop') return;
    final paths = widget.services.intake.value;
    if (paths.isNotEmpty) _addPaths(paths);
  }

  Future<void> _addPaths(List<String> paths) async {
    final files = await expandVideoPaths(
      paths,
      recursive: _recursive,
      skipCropOutput: true,
    );
    for (final file in files) {
      if (!_paths.contains(file)) _paths.add(file);
    }
    if (mounted) setState(() {});
  }

  Future<void> _scan() async {
    if (_paths.isEmpty || _scanning) return;
    setState(() {
      _scanning = true;
      _cancelRequested = false;
      _done = 0;
      _total = _paths.length;
      _items = [];
      _notice = null;
    });
    final items = <_CropItem>[];
    var next = 0;
    Future<void> worker() async {
      while (!_cancelRequested) {
        final index = next++;
        if (index >= _paths.length) return;
        final path = _paths[index];
        final item = _CropItem(path);
        try {
          item.size = await File(path).length();
          final info = await MediaProbe.probe(path);
          final video = info.firstVideo;
          item.durationSec = info.durationSeconds ?? 0;
          item.width = video?.width ?? 0;
          item.height = video?.height ?? 0;
          item.hasAudio = info.ofType(TrackType.audio).isNotEmpty;
          if (video == null || item.durationSec <= 0) {
            item.decision =
                CropDecision(kind: CropKind.review, note: tr('讀不到影片，請手動確認'));
          } else {
            final positions = <({double left, double right})>[];
            final times = cropSampleTimes(item.durationSec);
            // Extract the 13 frames with limited parallelism.
            final frames = List<({int w, int h, Uint8List rgb})?>.filled(
                times.length, null);
            var frameNext = 0;
            Future<void> frameWorker() async {
              while (!_cancelRequested) {
                final i = frameNext++;
                if (i >= times.length) return;
                final frame = await extractFrameRgb(
                  path,
                  times[i],
                  isCancelled: () => _cancelRequested,
                  box: 384,
                );
                if (frame != null) {
                  frames[i] = (w: frame.width, h: frame.height, rgb: frame.rgb);
                }
              }
            }

            await Future.wait([for (var i = 0; i < 4; i++) frameWorker()]);
            for (final frame in frames) {
              if (frame == null) continue;
              final measured =
                  detectBordersFromRgb(frame.w, frame.h, frame.rgb);
              if (measured != null) positions.add(measured);
            }
            item.decision = decideCrop(
              positions,
              durationSec: item.durationSec,
              width: item.width,
              height: item.height,
            );
            item.previewJpeg = await extractPreviewJpeg(
              path,
              item.durationSec / 2,
              isCancelled: () => _cancelRequested,
            );
          }
        } catch (_) {
          item.decision =
              CropDecision(kind: CropKind.review, note: tr('偵測失敗，請手動確認'));
        }
        items.add(item);
        if (mounted) {
          setState(() {
            _done++;
            _items = [...items]..sort((a, b) => a.path.compareTo(b.path));
          });
        }
      }
    }

    await Future.wait([for (var i = 0; i < 4; i++) worker()]);
    if (mounted) {
      setState(() {
        _scanning = false;
        if (_cancelRequested) _notice = tr('已取消偵測');
      });
    }
  }

  void _exportSelected() {
    final targets = _items
        .where((item) => item.decision.selected && item.decision.cropped)
        .toList();
    if (targets.isEmpty) return;
    final jobs = widget.services.jobs;
    for (final item in targets) {
      final outDir = joinPath(dirName(item.path), tr('裁切結果'));
      final finalPath = uniqueOutputPath(
        outDir,
        '${baseNameNoExt(item.path)}_直立', // l10n-ok: output suffix data
        'mp4',
      );
      final jobId = jobs.nextId();
      setState(() {
        item.status = 'exporting';
        item.exportError = null;
        item.encoder = null;
      });
      jobs.submit(
        title: trf('去黑邊轉直立：{0}', [item.name]),
        kind: JobKind.encode,
        outputDir: outDir,
        run: (ctx) async {
          try {
            final output = await _exportOne(ctx, item, finalPath, jobId);
            if (mounted) setState(() => item.status = 'exported');
            return output;
          } catch (e) {
            if (mounted) {
              setState(() {
                item.status = 'failed';
                item.exportError =
                    e is EngineException ? _errorText(e) : trf('轉檔失敗：{0}', [e]);
              });
            }
            rethrow;
          }
        },
      );
    }
  }

  String _errorText(EngineException e) => switch (e.error) {
        EngineError.cancelled => tr('已取消'),
        EngineError.diskFull => tr('磁碟空間不足'),
        EngineError.permission => tr('沒有寫入權限'),
        EngineError.engineMissing => tr('找不到 ffmpeg 引擎'),
        EngineError.verifyFailed => tr('輸出驗證失敗'),
        _ => tr('轉檔失敗'),
      };

  /// One cropped export with encoder fallback: an encoder that
  /// cannot get going (fails before 5% progress) falls through
  /// to the next; a deep failure is a decode problem every
  /// encoder would hit. The actual encoder is shown on the row.
  Future<String> _exportOne(
    JobContext ctx,
    _CropItem item,
    String finalPath,
    String jobId,
  ) async {
    final ffmpeg = EngineLocator.locate(Engine.ffmpeg);
    if (ffmpeg == null) {
      throw EngineException(EngineError.engineMissing, '', 'ffmpeg');
    }
    final crop = cropPixels(item.decision, item.width);
    EngineException? lastError;
    for (final encoder in cropEncoders) {
      if (ctx.cancelRequested) {
        throw EngineException(EngineError.cancelled, '');
      }
      var maxProgress = 0.0;
      try {
        final output = await produceVerifiedOutput(
          ctx: ctx,
          jobId: '$jobId-${encoder.name}',
          finalPath: finalPath,
          estimatedBytes: item.size,
          produce: (tempPath) async {
            if (mounted) setState(() => item.encoder = encoder.name);
            await ProcessRunner.run(
              ffmpeg,
              buildCropArgs(
                inputPath: item.path,
                outputPath: tempPath,
                encoder: encoder.name,
                encoderOptions: encoder.options,
                cropX: crop.x,
                cropW: crop.w,
                height: item.height,
                hasAudio: item.hasAudio,
              ),
              onStarted: ctx.attach,
              onLine: (line) {
                ctx.log(line);
                final fraction = ffmpegProgressFraction(line, item.durationSec);
                if (fraction != null) {
                  if (fraction > maxProgress) maxProgress = fraction;
                  ctx.progress(fraction);
                }
              },
            );
          },
          verify: (tempPath) async {
            try {
              final info = await MediaProbe.probe(tempPath);
              final video = info.firstVideo;
              if (video == null) return false;
              if (video.width != crop.w || video.height != item.height) {
                return false;
              }
              final duration = info.durationSeconds ?? 0;
              return (duration - item.durationSec).abs() <=
                  item.durationSec * 0.05 + 2;
            } catch (_) {
              return false;
            }
          },
        );
        return output;
      } on EngineException catch (e) {
        if (e.error == EngineError.cancelled || ctx.cancelRequested) {
          rethrow;
        }
        lastError = e;
        // Only fall through when the encoder could not start.
        if (maxProgress >= 0.05) break;
      }
    }
    throw lastError ?? EngineException(EngineError.unknown, '');
  }

  Future<void> _preview(_CropItem item) async {
    var left = item.decision.left;
    var right = item.decision.right;
    final ok = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => StatefulBuilder(
        builder: (context, setDialogState) {
          final scheme = Theme.of(context).colorScheme;
          return AlertDialog(
            title: Text(item.name,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: const TextStyle(fontSize: 14)),
            content: SizedBox(
              width: 680,
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  if (item.previewJpeg != null)
                    LayoutBuilder(
                      builder: (context, constraints) {
                        final w = constraints.maxWidth;
                        final h = item.width > 0
                            ? w * item.height / item.width
                            : w * 9 / 16;
                        return SizedBox(
                          width: w,
                          height: h,
                          child: Stack(
                            fit: StackFit.expand,
                            children: [
                              Image.memory(item.previewJpeg!, fit: BoxFit.fill),
                              Positioned(
                                left: 0,
                                width: w * left,
                                top: 0,
                                bottom: 0,
                                child: Container(
                                    color:
                                        scheme.primary.withValues(alpha: 0.35)),
                              ),
                              Positioned(
                                right: 0,
                                width: w * right,
                                top: 0,
                                bottom: 0,
                                child: Container(
                                    color:
                                        scheme.primary.withValues(alpha: 0.35)),
                              ),
                            ],
                          ),
                        );
                      },
                    )
                  else
                    Text(tr('沒有預覽圖'),
                        style: TextStyle(color: scheme.onSurfaceVariant)),
                  const SizedBox(height: space12),
                  Row(
                    children: [
                      SizedBox(
                          width: 72,
                          child: Text(tr('左邊界'),
                              style: const TextStyle(fontSize: 12.5))),
                      Expanded(
                        child: Slider(
                          value: left.clamp(0, 0.45),
                          max: 0.45,
                          onChanged: (v) => setDialogState(() => left = v),
                        ),
                      ),
                      SizedBox(
                        width: 52,
                        child: Text('${(left * 100).toStringAsFixed(1)}%',
                            style: const TextStyle(fontSize: 12.5)),
                      ),
                    ],
                  ),
                  Row(
                    children: [
                      SizedBox(
                          width: 72,
                          child: Text(tr('右邊界'),
                              style: const TextStyle(fontSize: 12.5))),
                      Expanded(
                        child: Slider(
                          value: right.clamp(0, 0.45),
                          max: 0.45,
                          onChanged: (v) => setDialogState(() => right = v),
                        ),
                      ),
                      SizedBox(
                        width: 52,
                        child: Text('${(right * 100).toStringAsFixed(1)}%',
                            style: const TextStyle(fontSize: 12.5)),
                      ),
                    ],
                  ),
                  Text(
                    trf('裁切後約 {0}×{1}', [
                      cropPixels(CropDecision(left: left, right: right),
                              item.width)
                          .w,
                      item.height,
                    ]),
                    style:
                        TextStyle(fontSize: 12, color: scheme.onSurfaceVariant),
                  ),
                ],
              ),
            ),
            actions: [
              TextButton(
                onPressed: () => Navigator.pop(dialogContext, false),
                child: Text(tr('取消')),
              ),
              FilledButton(
                onPressed: () => Navigator.pop(dialogContext, true),
                child: Text(tr('套用')),
              ),
            ],
          );
        },
      ),
    );
    if (ok == true && mounted) {
      setState(() {
        item.decision = item.decision.copyWith(
          left: left,
          right: right,
          selected: left > 0.015 || right > 0.015,
        );
      });
    }
  }

  Widget _badge(String text, {bool strong = false}) {
    final scheme = Theme.of(context).colorScheme;
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
      decoration: BoxDecoration(
        color:
            strong ? scheme.primaryContainer : scheme.surfaceContainerHighest,
        borderRadius: BorderRadius.circular(chipRadius),
        border: Border.all(color: scheme.outlineVariant, width: 0.6),
      ),
      child: Text(
        text,
        style: TextStyle(
          fontSize: 10.5,
          fontWeight: strong ? FontWeight.w700 : FontWeight.w500,
          color: strong ? scheme.onPrimaryContainer : scheme.onSurfaceVariant,
        ),
      ),
    );
  }

  Widget _itemRow(_CropItem item) {
    final scheme = Theme.of(context).colorScheme;
    final decision = item.decision;
    final selectable = decision.cropped && item.width > 0;
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 2, vertical: 6),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Checkbox(
            value: decision.selected,
            onChanged: selectable
                ? (v) => setState(() {
                      item.decision = decision.copyWith(selected: v ?? false);
                    })
                : null,
          ),
          SizedBox(
            width: 92,
            height: 52,
            child: item.previewJpeg != null
                ? ClipRRect(
                    borderRadius: BorderRadius.circular(chipRadius),
                    child: Image.memory(item.previewJpeg!,
                        fit: BoxFit.cover, gaplessPlayback: true),
                  )
                : Container(
                    decoration: BoxDecoration(
                      color: scheme.surfaceContainerHighest,
                      borderRadius: BorderRadius.circular(chipRadius),
                    ),
                    child: Icon(Icons.movie_outlined,
                        size: 20, color: scheme.onSurfaceVariant),
                  ),
          ),
          const SizedBox(width: space12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  item.name,
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(
                      fontSize: 13, fontWeight: FontWeight.w500, height: 1.3),
                ),
                const SizedBox(height: 3),
                Text(
                  '${formatDuration(item.durationSec)} · '
                  '${formatBytes(item.size)}'
                  '${item.height > 0 ? ' · ${item.width}×${item.height}' : ''}'
                  '${decision.cropped ? ' · ${trf('黑邊左 {0}% 右 {1}%', [
                          (decision.left * 100).toStringAsFixed(1),
                          (decision.right * 100).toStringAsFixed(1)
                        ])}' : ''}',
                  style:
                      TextStyle(fontSize: 11.5, color: scheme.onSurfaceVariant),
                ),
                Text(
                  decision.note,
                  style:
                      TextStyle(fontSize: 11.5, color: scheme.onSurfaceVariant),
                ),
                if (item.status.isNotEmpty)
                  Text(
                    switch (item.status) {
                      'exporting' => trf('轉檔中{0}',
                          [item.encoder == null ? '' : ' · ${item.encoder}']),
                      'exported' => trf('已輸出{0}',
                          [item.encoder == null ? '' : ' · ${item.encoder}']),
                      _ => item.exportError ?? tr('轉檔失敗'),
                    },
                    style: TextStyle(
                      fontSize: 11.5,
                      color: item.status == 'failed'
                          ? scheme.error
                          : scheme.primary,
                    ),
                  ),
                const SizedBox(height: 5),
                Wrap(spacing: 5, runSpacing: 5, children: [
                  if (decision.kind == CropKind.auto)
                    _badge(tr('建議裁切'), strong: true),
                  if (decision.kind == CropKind.review) _badge(tr('需確認')),
                  if (decision.kind == CropKind.none) _badge(tr('不裁切')),
                ]),
              ],
            ),
          ),
          SmallIconButton(
            icon: Icons.tune,
            onPressed: item.width > 0 ? () => _preview(item) : null,
          ),
        ],
      ),
    );
  }

  /// One result section as slivers: rows build lazily, so a
  /// folder with thousands of videos scrolls without building
  /// every row up front.
  List<Widget> _sectionSlivers(String title, List<_CropItem> items) {
    if (items.isEmpty) return const [];
    return [
      SliverPadding(
        padding: const EdgeInsets.fromLTRB(space14, space12, space14, 0),
        sliver: SliverToBoxAdapter(child: SectionTitle(title)),
      ),
      SliverPadding(
        padding: const EdgeInsets.symmetric(horizontal: space14),
        sliver: SliverList.builder(
          itemCount: items.length,
          itemBuilder: (context, i) => Card(
            margin: const EdgeInsets.only(bottom: space8),
            child: Padding(
              padding: const EdgeInsets.fromLTRB(10, 6, 10, 6),
              child: _itemRow(items[i]),
            ),
          ),
        ),
      ),
    ];
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final selectedCount =
        _items.where((i) => i.decision.selected && i.decision.cropped).length;
    return CustomScrollView(
      slivers: [
        SliverPadding(
          padding: const EdgeInsets.fromLTRB(space14, space14, space14, 0),
          sliver: SliverToBoxAdapter(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Text(tr('去黑邊轉直立'),
                    style: Theme.of(context).textTheme.titleLarge),
                const SizedBox(height: space8),
                Text(
                  tr('偵測左右純黑邊並裁成直立 MP4，輸出到來源資料夾的「裁切結果」，原始檔不動。字幕軌不保留進輸出檔。'),
                  style:
                      TextStyle(fontSize: 12.5, color: scheme.onSurfaceVariant),
                ),
                const SizedBox(height: space12),
                IntakeButtons(
                  onAddFiles: () async {
                    final files = await pickFiles(videoExtensions.toList());
                    if (files.isNotEmpty) _addPaths(files);
                  },
                  onAddFolder: () async {
                    final folder = await pickFolder();
                    if (folder != null) _addPaths([folder]);
                  },
                  onClear: _paths.isEmpty || _scanning
                      ? null
                      : () => setState(() {
                            _paths.clear();
                            _items = [];
                          }),
                  extra: [
                    FilledButton.icon(
                      onPressed: _paths.isEmpty || _scanning ? null : _scan,
                      icon: const Icon(Icons.search, size: 17),
                      label: Text(tr('開始偵測')),
                    ),
                    if (_scanning)
                      TextButton(
                        onPressed: _cancelRequested
                            ? null
                            : () => setState(() => _cancelRequested = true),
                        child: Text(_cancelRequested ? tr('取消中…') : tr('取消')),
                      ),
                    FilledButton.icon(
                      onPressed: selectedCount == 0 ? null : _exportSelected,
                      icon: const Icon(Icons.crop, size: 17),
                      label: Text(trf('裁切選取（{0}）', [selectedCount])),
                    ),
                  ],
                ),
                const SizedBox(height: space8),
                Text(
                  _paths.isEmpty
                      ? tr('把影片或資料夾拖進來，或用上方按鈕加入')
                      : trf('已加入 {0} 支影片', [_paths.length]),
                  style:
                      TextStyle(fontSize: 12.5, color: scheme.onSurfaceVariant),
                ),
                if (_scanning) ...[
                  const SizedBox(height: space12),
                  LinearProgressIndicator(
                      value: _total > 0 ? _done / _total : null),
                  const SizedBox(height: space8),
                  Text(trf('偵測黑邊 {0}/{1}', [_done, _total]),
                      style: const TextStyle(fontSize: 12.5)),
                ],
                if (_notice != null) ...[
                  const SizedBox(height: space12),
                  Text(_notice!,
                      style: TextStyle(fontSize: 12.5, color: scheme.error)),
                ],
              ],
            ),
          ),
        ),
        ..._sectionSlivers(
          tr('建議裁切'),
          _items.where((i) => i.decision.kind == CropKind.auto).toList(),
        ),
        ..._sectionSlivers(
          tr('需確認'),
          _items.where((i) => i.decision.kind == CropKind.review).toList(),
        ),
        ..._sectionSlivers(
          tr('不裁切'),
          _items.where((i) => i.decision.kind == CropKind.none).toList(),
        ),
        const SliverToBoxAdapter(child: SizedBox(height: space20)),
      ],
    );
  }
}
