/// Preview surface widget: video, loading, and an explicit
/// error state with retry. No built-in controls — each tool
/// draws its own transport row in the app style.
library;

import 'package:material_ui/material_ui.dart';
import 'package:media_kit_video/media_kit_video.dart';

import '../app/design_tokens.dart';
import '../app/shared_widgets.dart';
import '../core/l10n.dart';
import 'preview_player.dart';

class PreviewView extends StatelessWidget {
  const PreviewView({
    super.key,
    required this.controller,
    this.aspectRatio,
    this.onTapVideo,
  });

  final PreviewPlayerController controller;

  /// From ffprobe; null falls back to 16:9.
  final double? aspectRatio;
  final VoidCallback? onTapVideo;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return AnimatedBuilder(
      animation: controller,
      builder: (context, _) {
        final videoController = controller.videoController;
        Widget body;
        switch (controller.status) {
          case PreviewStatus.idle:
            body = EmptyState(
              icon: Icons.movie_outlined,
              text: '把影片拖進來，或用上方按鈕開啟一支影片',
            );
          case PreviewStatus.loading:
            body = const Center(child: CircularProgressIndicator());
          case PreviewStatus.error:
            body = Center(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Icon(
                    Icons.error_outline,
                    size: 36,
                    color: scheme.error,
                  ),
                  const SizedBox(height: space12),
                  Text(
                    tr('預覽播放失敗，這支影片可能損壞或格式不支援'),
                    style: TextStyle(fontSize: 13, color: scheme.onSurface),
                    textAlign: TextAlign.center,
                  ),
                  const SizedBox(height: space12),
                  FilledButton.tonal(
                    onPressed: controller.retry,
                    child: Text(tr('重試')),
                  ),
                ],
              ),
            );
          case PreviewStatus.ready:
            body = Stack(
              fit: StackFit.expand,
              children: [
                if (videoController != null)
                  Video(
                    controller: videoController,
                    controls: null,
                    fit: BoxFit.contain,
                    fill: Colors.black,
                    wakelock: false,
                    pauseUponEnteringBackgroundMode: false,
                  ),
                if (controller.buffering && controller.playing)
                  const Center(child: CircularProgressIndicator()),
              ],
            );
        }
        return ClipRRect(
          borderRadius: BorderRadius.circular(cardRadius),
          child: Container(
            color: Colors.black,
            child: AspectRatio(
              aspectRatio: aspectRatio ?? 16 / 9,
              child: GestureDetector(
                behavior: HitTestBehavior.opaque,
                onTap: controller.isReady ? onTapVideo : null,
                child: body,
              ),
            ),
          ),
        );
      },
    );
  }
}
