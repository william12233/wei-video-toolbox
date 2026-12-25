/// In-app preview dialog for verifying a suspected duplicate
/// with the shared libmpv preview player.
library;

import 'package:material_ui/material_ui.dart';

import '../../app/design_tokens.dart';
import '../../app/shared_widgets.dart';
import '../../core/fs/output_naming.dart';
import '../../core/l10n.dart';
import '../../preview/preview.dart';
import 'dedup_logic.dart';

/// In-app preview for verifying a suspected duplicate.
class DedupPreviewDialog extends StatefulWidget {
  const DedupPreviewDialog({super.key, required this.record});
  final VideoFingerprint record;

  @override
  State<DedupPreviewDialog> createState() => _DedupPreviewDialogState();
}

class _DedupPreviewDialogState extends State<DedupPreviewDialog> {
  final PreviewPlayerController _controller = PreviewPlayerController();

  @override
  void initState() {
    super.initState();
    _controller.open(widget.record.path);
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final record = widget.record;
    return AlertDialog(
      title: Text(record.name,
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          style: const TextStyle(fontSize: 14)),
      content: SizedBox(
        width: 720,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            PreviewView(
              controller: _controller,
              aspectRatio: record.height > 0
                  ? record.width / record.height
                  : null,
              onTapVideo: _controller.playOrPause,
            ),
            const SizedBox(height: space8),
            AnimatedBuilder(
              animation: _controller,
              builder: (context, _) {
                final duration = _controller.durationSeconds;
                final position = _controller.positionSeconds;
                return Row(
                  children: [
                    SmallIconButton(
                      icon: _controller.playing
                          ? Icons.pause
                          : Icons.play_arrow,
                      onPressed:
                          _controller.isReady ? _controller.playOrPause : null,
                    ),
                    Expanded(
                      child: Slider(
                        value: duration > 0
                            ? (position / duration).clamp(0.0, 1.0)
                            : 0,
                        onChanged: duration > 0
                            ? (v) => _controller.seekTo(v * duration)
                            : null,
                      ),
                    ),
                    Text(
                      '${formatDuration(position)} / ${formatDuration(duration)}',
                      style: const TextStyle(fontSize: 12),
                    ),
                  ],
                );
              },
            ),
          ],
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: Text(tr('關閉')),
        ),
      ],
    );
  }
}
