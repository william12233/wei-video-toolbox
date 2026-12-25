/// Lossless cut tool page: preview + timeline + segments.
///
/// One file at a time; batching is at segment level. Cut points
/// align to keyframes and the actual aligned times are always
/// shown next to the requested ones — never frame-accurate
/// theatre.
library;

import 'dart:async';

import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../../app/design_tokens.dart';
import '../../app/file_intake.dart';
import '../../app/shared_widgets.dart';
import '../../app/tool_registry.dart';
import '../../core/crash_log.dart';
import '../../core/fs/output_naming.dart';
import '../../core/jobs/job_queue.dart';
import '../../core/l10n.dart';
import '../../core/probe/keyframe_probe.dart';
import '../../core/probe/media_probe.dart';
import '../../preview/preview_player.dart';
import '../../preview/preview_view.dart';
import 'cut_export.dart';
import 'cut_logic.dart';
import 'cut_timeline.dart';
import 'thumbnail_strip.dart';

enum _ExportMode { separate, merged }

class LosslessCutPage extends StatefulWidget {
  const LosslessCutPage({super.key, required this.services});
  final ToolServices services;

  @override
  State<LosslessCutPage> createState() => _LosslessCutPageState();
}

class _LosslessCutPageState extends State<LosslessCutPage> {
  final PreviewPlayerController _preview = PreviewPlayerController();
  final FocusNode _focusNode = FocusNode();
  final Map<String, TextEditingController> _nameControllers = {};

  MediaInfo? _info;
  String? _path;
  String? _probeError;
  List<double> _keyframes = const [];
  bool _keyframesLoading = false;
  String? _keyframesError;
  List<TimelineThumbnail> _thumbnails = const [];
  final List<CutSegment> _segments = [];
  double? _pendingIn;
  double? _pendingOut;
  _ExportMode _exportMode = _ExportMode.separate;
  String? _customDir;
  int _generation = 0;
  int _segmentSeq = 0;
  Timer? _scrubTimer;
  double? _scrubTarget;

  double get _duration => _info?.durationSeconds ?? _preview.durationSeconds;

  List<AlignedSegment> get _aligned => [
        for (final s in _segments) alignSegment(s, _keyframes, _duration),
      ];

  @override
  void initState() {
    super.initState();
    widget.services.intake.addListener(_onIntake);
    widget.services.activeToolId.addListener(_onActiveToolChanged);
  }

  @override
  void dispose() {
    widget.services.intake.removeListener(_onIntake);
    widget.services.activeToolId.removeListener(_onActiveToolChanged);
    _scrubTimer?.cancel();
    for (final c in _nameControllers.values) {
      c.dispose();
    }
    _focusNode.dispose();
    unawaited(_preview.disposeAsync());
    super.dispose();
  }

  void _onActiveToolChanged() {
    // Leaving the tool pauses the preview; audio must not keep
    // playing from a hidden page.
    if (widget.services.activeToolId.value != 'lossless_cut') {
      unawaited(_preview.pause());
    }
  }

  void _onIntake() {
    if (widget.services.activeToolId.value != 'lossless_cut') return;
    final paths = widget.services.intake.value;
    if (paths.isNotEmpty) unawaited(_openPaths(paths));
  }

  Future<void> _openPaths(List<String> paths) async {
    final files = await expandPaths(
      paths,
      extensions: videoExtensions,
      recursive: widget.services.settings.boolOf('recursiveScan', true),
    );
    if (files.isEmpty) return;
    await _openFile(files.first);
  }

  Future<void> _openFile(String path) async {
    final gen = ++_generation;
    setState(() {
      _path = path;
      _info = null;
      _probeError = null;
      _keyframes = const [];
      _keyframesError = null;
      _keyframesLoading = true;
      _thumbnails = const [];
      _segments.clear();
      _pendingIn = null;
      _pendingOut = null;
      for (final c in _nameControllers.values) {
        c.dispose();
      }
      _nameControllers.clear();
    });
    unawaited(_preview.open(path));
    try {
      final info = await MediaProbe.probe(path);
      if (gen != _generation || !mounted) return;
      setState(() => _info = info);
      final duration = info.durationSeconds ?? 0;
      if (duration > 0) {
        unawaited(
          ThumbnailStrip.generate(
            path: path,
            durationSeconds: duration,
            isCancelled: () => gen != _generation,
            onThumb: (thumb) {
              if (gen != _generation || !mounted) return;
              setState(() {
                _thumbnails = [..._thumbnails, thumb]
                  ..sort((a, b) => a.timeSeconds.compareTo(b.timeSeconds));
              });
            },
          ),
        );
      }
    } catch (e, st) {
      CrashLog.write('cut probe failed: $path', e, st);
      if (gen != _generation || !mounted) return;
      setState(() => _probeError = '$e');
    }
    try {
      final keyframes = await KeyframeProbe.keyframes(
        path,
        isCancelled: () => gen != _generation,
      );
      if (gen != _generation || !mounted) return;
      setState(() {
        _keyframes = keyframes;
        _keyframesLoading = false;
      });
    } catch (e, st) {
      CrashLog.write('keyframe probe failed: $path', e, st);
      if (gen != _generation || !mounted) return;
      setState(() {
        _keyframesLoading = false;
        _keyframesError = '$e';
      });
    }
  }

  Future<void> _closeFile() async {
    ++_generation;
    setState(() {
      _path = null;
      _info = null;
      _probeError = null;
      _keyframes = const [];
      _keyframesLoading = false;
      _keyframesError = null;
      _thumbnails = const [];
      _segments.clear();
      _pendingIn = null;
      _pendingOut = null;
    });
    await _preview.close();
  }

  void _scrub(double seconds) {
    _scrubTarget = seconds;
    if (_scrubTimer?.isActive ?? false) return;
    _scrubTimer = Timer(const Duration(milliseconds: 60), () {
      final target = _scrubTarget;
      _scrubTarget = null;
      if (target != null) unawaited(_preview.seekTo(target));
    });
    unawaited(_preview.seekTo(seconds));
  }

  void _setIn() {
    setState(() {
      _pendingIn = _preview.positionSeconds;
      if (_pendingOut != null && _pendingOut! <= _pendingIn!) {
        _pendingOut = null;
      }
    });
  }

  void _setOut() {
    setState(() {
      _pendingOut = _preview.positionSeconds;
      if (_pendingIn != null && _pendingIn! >= _pendingOut!) {
        _pendingIn = null;
      }
    });
  }

  bool get _canAddSegment =>
      _pendingIn != null &&
      _pendingOut != null &&
      _pendingOut! > _pendingIn! &&
      _keyframes.isNotEmpty;

  void _addSegment() {
    if (!_canAddSegment) return;
    final segment = CutSegment(
      id: 'seg${++_segmentSeq}',
      requestedStart: _pendingIn!,
      requestedEnd: _pendingOut!,
    );
    _nameControllers[segment.id] = TextEditingController();
    setState(() {
      _segments.add(segment);
      // Consecutive cutting: next segment starts where this ended.
      _pendingIn = _pendingOut;
      _pendingOut = null;
    });
  }

  void _removeSegment(int index) {
    setState(() {
      final removed = _segments.removeAt(index);
      _nameControllers.remove(removed.id)?.dispose();
    });
  }

  void _moveSegment(int index, int delta) {
    final target = index + delta;
    if (target < 0 || target >= _segments.length) return;
    setState(() {
      final segment = _segments.removeAt(index);
      _segments.insert(target, segment);
    });
  }

  Future<void> _frameStep(bool forward) async {
    final ok = await _preview.frameStep(forward: forward);
    if (!ok && mounted) {
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(SnackBar(content: Text(tr('這支影片無法逐幀步進'))));
    }
  }

  bool get _canExport =>
      _path != null &&
      _info != null &&
      _segments.isNotEmpty &&
      _keyframes.isNotEmpty &&
      _duration > 0;

  void _export() {
    if (!_canExport) return;
    final path = _path!;
    final info = _info!;
    final duration = _duration;
    final container = cutContainerFor(info.extension);
    final outDir = outputDirFor(path, _customDir);
    final base = baseNameNoExt(path);
    final aligned = _aligned;
    final jobs = widget.services.jobs;
    if (_exportMode == _ExportMode.separate) {
      for (var i = 0; i < aligned.length; i++) {
        final segment = aligned[i];
        final finalPath = uniqueOutputPath(
          outDir,
          segmentOutputBase(base, segment, i),
          container,
        );
        final jobId = jobs.nextId();
        jobs.submit(
          title: trf('無損剪輯：{0}', [fileNameOf(finalPath)]),
          kind: JobKind.copy,
          outputDir: outDir,
          run: (ctx) => exportCutSegment(
            ctx: ctx,
            jobId: jobId,
            inputPath: path,
            info: info,
            aligned: segment,
            sourceDuration: duration,
            container: container,
            finalPath: finalPath,
          ),
        );
      }
    } else {
      final finalPath = uniqueOutputPath(
        outDir,
        mergedOutputBase(base),
        container,
      );
      final jobId = jobs.nextId();
      jobs.submit(
        title: trf('無損剪輯合併：{0}', [info.fileName]),
        kind: JobKind.copy,
        outputDir: outDir,
        run: (ctx) => exportCutMerged(
          ctx: ctx,
          jobId: jobId,
          inputPath: path,
          info: info,
          segments: aligned,
          sourceDuration: duration,
          container: container,
          finalPath: finalPath,
        ),
      );
    }
  }

  KeyEventResult _onKey(FocusNode node, KeyEvent event) {
    // The page stays alive in the shell's IndexedStack; never
    // steal transport keys while another tool is shown.
    if (widget.services.activeToolId.value != 'lossless_cut') {
      return KeyEventResult.ignored;
    }
    if (event is! KeyDownEvent && event is! KeyRepeatEvent) {
      return KeyEventResult.ignored;
    }
    // Typing a segment name must not trigger transport keys.
    final focusContext = FocusManager.instance.primaryFocus?.context;
    if (focusContext?.widget is EditableText) {
      return KeyEventResult.ignored;
    }
    final key = event.logicalKey;
    if (key == LogicalKeyboardKey.space) {
      unawaited(_preview.playOrPause());
    } else if (key == LogicalKeyboardKey.arrowLeft) {
      unawaited(_preview.seekBy(-5));
    } else if (key == LogicalKeyboardKey.arrowRight) {
      unawaited(_preview.seekBy(5));
    } else if (key == LogicalKeyboardKey.comma) {
      unawaited(_frameStep(false));
    } else if (key == LogicalKeyboardKey.period) {
      unawaited(_frameStep(true));
    } else if (key == LogicalKeyboardKey.keyI) {
      _setIn();
    } else if (key == LogicalKeyboardKey.keyO) {
      _setOut();
    } else if (key == LogicalKeyboardKey.home) {
      unawaited(_preview.seekTo(0));
    } else if (key == LogicalKeyboardKey.end) {
      unawaited(_preview.seekTo(_duration));
    } else {
      return KeyEventResult.ignored;
    }
    return KeyEventResult.handled;
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Focus(
      focusNode: _focusNode,
      autofocus: true,
      onKeyEvent: _onKey,
      child: GestureDetector(
        behavior: HitTestBehavior.translucent,
        onTap: () => _focusNode.requestFocus(),
        child: ListView(
          padding: const EdgeInsets.all(space14),
          children: [
            Row(
              children: [
                Text(
                  tr('無損剪輯'),
                  style: Theme.of(context).textTheme.titleLarge,
                ),
                HelpIcon(
                  '無損剪輯不重新編碼，所以切點只能落在關鍵幀上：入點會提前到前一個關鍵幀、出點延後到下一個關鍵幀。畫面顯示的「實際」時間就是真正會剪出的範圍。',
                ),
                const Spacer(),
                if (_path != null)
                  TextButton(
                    onPressed: _closeFile,
                    child: Text(tr('關閉檔案')),
                  ),
              ],
            ),
            const SizedBox(height: space4),
            Text(
              tr('選段、剪出或合併，串流複製不重新編碼。一次剪一支影片。'),
              style: TextStyle(fontSize: 12.5, color: scheme.onSurfaceVariant),
            ),
            const SizedBox(height: space12),
            Row(
              children: [
                FilledButton.tonalIcon(
                  onPressed: () async {
                    final files = await pickFiles(videoExtensions.toList());
                    if (files.isNotEmpty) await _openFile(files.first);
                  },
                  icon: const Icon(Icons.movie_outlined, size: 17),
                  label: Text(tr('開啟影片')),
                ),
                const SizedBox(width: space12),
                Expanded(child: _fileSummary(scheme)),
              ],
            ),
            const SizedBox(height: space12),
            Center(
              child: ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 780),
                child: PreviewView(
                  controller: _preview,
                  aspectRatio: _aspectRatio,
                  onTapVideo: () => unawaited(_preview.playOrPause()),
                ),
              ),
            ),
            const SizedBox(height: space8),
            _transport(scheme),
            const SizedBox(height: space8),
            AnimatedBuilder(
              animation: _preview,
              builder: (context, _) => CutTimeline(
                durationSeconds: _duration,
                positionSeconds: _preview.positionSeconds,
                keyframes: _keyframes,
                segments: _aligned,
                thumbnails: _thumbnails,
                pendingIn: _pendingIn,
                pendingOut: _pendingOut,
                onScrub: _scrub,
              ),
            ),
            const SizedBox(height: space4),
            _timelineStatus(scheme),
            const SizedBox(height: space12),
            _segmentsHeader(scheme),
            const SizedBox(height: space8),
            if (_segments.isEmpty)
              Text(
                tr('還沒有段落：移到入點按 I、出點按 O，再加入段落。'),
                style: TextStyle(
                  fontSize: 12.5,
                  color: scheme.onSurfaceVariant,
                ),
              )
            else
              for (var i = 0; i < _segments.length; i++) _segmentRow(i, scheme),
            const SizedBox(height: space12),
            SettingsCard(
              children: [
                Padding(
                  padding: const EdgeInsets.symmetric(
                    horizontal: space8,
                    vertical: 4,
                  ),
                  child: Row(
                    children: [
                      Text(tr('匯出方式'), style: const TextStyle(fontSize: 13)),
                      const SizedBox(width: space12),
                      SegmentedButton<_ExportMode>(
                        showSelectedIcon: false,
                        segments: [
                          ButtonSegment(
                            value: _ExportMode.separate,
                            label: Text(tr('每段一個檔')),
                          ),
                          ButtonSegment(
                            value: _ExportMode.merged,
                            label: Text(tr('合併一個檔')),
                          ),
                        ],
                        selected: {_exportMode},
                        onSelectionChanged: (selection) =>
                            setState(() => _exportMode = selection.first),
                      ),
                      const Spacer(),
                      FilledButton(
                        onPressed: _canExport ? _export : null,
                        child: Text(tr('開始匯出')),
                      ),
                    ],
                  ),
                ),
                Padding(
                  padding: const EdgeInsets.symmetric(
                    horizontal: space8,
                    vertical: 4,
                  ),
                  child: OutputFolderRow(
                    customDir: _customDir,
                    onChanged: (dir) => setState(() => _customDir = dir),
                  ),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }

  double? get _aspectRatio {
    final video = _info?.firstVideo;
    if (video?.width == null || video?.height == null || video!.height == 0) {
      return null;
    }
    return video.width! / video.height!;
  }

  Widget _fileSummary(ColorScheme scheme) {
    if (_path == null) {
      return Text(
        tr('把影片拖進來，或用上方按鈕開啟一支影片'),
        style: TextStyle(fontSize: 12.5, color: scheme.onSurfaceVariant),
      );
    }
    final info = _info;
    final name = fileNameOf(_path!);
    final detail = _probeError != null
        ? tr('讀不到這個檔案的規格')
        : info == null
            ? tr('讀取中…')
            : [
                if (info.firstVideo != null) info.firstVideo!.spec,
                formatDuration(info.durationSeconds),
                formatBytes(info.sizeBytes),
              ].join(' · ');
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          name,
          overflow: TextOverflow.ellipsis,
          style: const TextStyle(fontSize: 13, fontWeight: FontWeight.w600),
        ),
        Text(
          detail,
          overflow: TextOverflow.ellipsis,
          style: TextStyle(fontSize: 12, color: scheme.onSurfaceVariant),
        ),
      ],
    );
  }

  Widget _transport(ColorScheme scheme) {
    return AnimatedBuilder(
      animation: _preview,
      builder: (context, _) {
        final ready = _preview.isReady;
        return Row(
          children: [
            SmallIconButton(
              icon: Icons.skip_previous_outlined,
              onPressed: ready ? () => _frameStep(false) : null,
            ),
            SmallIconButton(
              icon: Icons.replay_5_outlined,
              onPressed: ready ? () => unawaited(_preview.seekBy(-5)) : null,
            ),
            SmallIconButton(
              icon: _preview.playing
                  ? Icons.pause_outlined
                  : Icons.play_arrow_outlined,
              onPressed: ready ? () => unawaited(_preview.playOrPause()) : null,
            ),
            SmallIconButton(
              icon: Icons.forward_5_outlined,
              onPressed: ready ? () => unawaited(_preview.seekBy(5)) : null,
            ),
            SmallIconButton(
              icon: Icons.skip_next_outlined,
              onPressed: ready ? () => _frameStep(true) : null,
            ),
            const SizedBox(width: space8),
            Text(
              '${formatCutTime(_preview.positionSeconds)} / '
              '${formatCutTime(_duration)}',
              style: TextStyle(fontSize: 12.5, color: scheme.onSurfaceVariant),
            ),
            const Spacer(),
            TextButton(
              onPressed: ready ? _setIn : null,
              child: Text(tr('設入點 (I)')),
            ),
            TextButton(
              onPressed: ready ? _setOut : null,
              child: Text(tr('設出點 (O)')),
            ),
            FilledButton.tonal(
              onPressed: _canAddSegment ? _addSegment : null,
              child: Text(tr('加入段落')),
            ),
          ],
        );
      },
    );
  }

  Widget _timelineStatus(ColorScheme scheme) {
    final style = TextStyle(fontSize: 12, color: scheme.onSurfaceVariant);
    if (_path == null) return const SizedBox.shrink();
    if (_keyframesLoading) {
      return Text(tr('讀取關鍵幀中…'), style: style);
    }
    if (_keyframesError != null) {
      return Text(
        tr('讀不到關鍵幀，無法剪輯這支影片'),
        style: TextStyle(fontSize: 12, color: scheme.error),
      );
    }
    final parts = <String>[
      trf('{0} 個關鍵幀', [_keyframes.length]),
      if (_pendingIn != null) trf('入點 {0}', [formatCutTime(_pendingIn!)]),
      if (_pendingOut != null) trf('出點 {0}', [formatCutTime(_pendingOut!)]),
      if (_canAddSegment) _pendingActualText(),
    ];
    return Text(parts.join(' · '), style: style);
  }

  String _pendingActualText() {
    final aligned = alignSegment(
      CutSegment(
        id: 'pending',
        requestedStart: _pendingIn!,
        requestedEnd: _pendingOut!,
      ),
      _keyframes,
      _duration,
    );
    return trf('實際剪出 {0} – {1}', [
      formatCutTime(aligned.actualStart),
      formatCutTime(aligned.actualEnd),
    ]);
  }

  Widget _segmentsHeader(ColorScheme scheme) {
    return Row(
      children: [
        SectionTitle(trf('段落（{0}）', [_segments.length])),
        const Spacer(),
        if (_segments.isNotEmpty)
          Text(
            trf('總長 {0}', [
              formatDuration(
                _aligned.fold<double>(0, (s, a) => s + a.actualDuration),
              ),
            ]),
            style: TextStyle(fontSize: 12, color: scheme.onSurfaceVariant),
          ),
      ],
    );
  }

  Widget _segmentRow(int index, ColorScheme scheme) {
    final segment = _segments[index];
    final aligned = _aligned[index];
    final shiftNote = aligned.startShift > 0.05 || aligned.endShift > 0.05
        ? trf('（入點提前 {0} 秒、出點延後 {1} 秒到關鍵幀）', [
            aligned.startShift.toStringAsFixed(1),
            aligned.endShift.toStringAsFixed(1),
          ])
        : '';
    return Padding(
      padding: const EdgeInsets.only(bottom: space8),
      child: Card(
        child: Padding(
          padding: const EdgeInsets.fromLTRB(space12, space8, space8, space8),
          child: Row(
            children: [
              Text(
                '${index + 1}',
                style: TextStyle(
                  fontSize: 13,
                  fontWeight: FontWeight.w600,
                  color: scheme.onSurfaceVariant,
                ),
              ),
              const SizedBox(width: space12),
              SizedBox(
                width: 150,
                child: TextField(
                  controller: _nameControllers[segment.id],
                  style: const TextStyle(fontSize: 12.5),
                  decoration: InputDecoration(hintText: tr('段落名稱（可空）')),
                  onChanged: (value) => segment.name = value,
                ),
              ),
              const SizedBox(width: space12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      trf('實際 {0} – {1}（{2}）', [
                        formatCutTime(aligned.actualStart),
                        formatCutTime(aligned.actualEnd),
                        formatDuration(aligned.actualDuration),
                      ]),
                      style: const TextStyle(fontSize: 12.5),
                    ),
                    Text(
                      '${trf('選取 {0} – {1}', [
                            formatCutTime(segment.requestedStart),
                            formatCutTime(segment.requestedEnd)
                          ])}$shiftNote',
                      style: TextStyle(
                        fontSize: 11.5,
                        color: scheme.onSurfaceVariant,
                      ),
                    ),
                  ],
                ),
              ),
              SmallIconButton(
                icon: Icons.play_circle_outline,
                onPressed: () =>
                    unawaited(_preview.seekTo(aligned.actualStart)),
              ),
              SmallIconButton(
                icon: Icons.arrow_upward_outlined,
                onPressed: index > 0 ? () => _moveSegment(index, -1) : null,
              ),
              SmallIconButton(
                icon: Icons.arrow_downward_outlined,
                onPressed: index < _segments.length - 1
                    ? () => _moveSegment(index, 1)
                    : null,
              ),
              SmallIconButton(
                icon: Icons.close,
                onPressed: () => _removeSegment(index),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
