/// Cut timeline: thumbnail strip, keyframe ticks, segment
/// ranges (actual aligned range solid, requested range outlined
/// when they differ), pending in/out markers, playhead.
/// Tap/drag scrubs. Rendering only — state lives in the page.
library;

import 'package:material_ui/material_ui.dart';

import '../../app/design_tokens.dart';
import '../../app/theme.dart';
import 'cut_logic.dart';
import 'thumbnail_strip.dart';

class CutTimeline extends StatelessWidget {
  const CutTimeline({
    super.key,
    required this.durationSeconds,
    required this.positionSeconds,
    required this.keyframes,
    required this.segments,
    required this.thumbnails,
    required this.pendingIn,
    required this.pendingOut,
    required this.onScrub,
  });

  final double durationSeconds;
  final double positionSeconds;
  final List<double> keyframes;
  final List<AlignedSegment> segments;
  final List<TimelineThumbnail> thumbnails;
  final double? pendingIn;
  final double? pendingOut;
  final ValueChanged<double> onScrub;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return LayoutBuilder(
      builder: (context, constraints) {
        final width = constraints.maxWidth;
        double x(double t) =>
            durationSeconds <= 0 ? 0 : (t / durationSeconds * width);
        double timeAt(double dx) => durationSeconds <= 0
            ? 0
            : (dx / width * durationSeconds).clamp(0, durationSeconds);
        // Cap tick density so long files stay readable.
        final tickStep = keyframes.length <= width / 3
            ? 1
            : (keyframes.length / (width / 3)).ceil();
        return GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTapDown: (d) => onScrub(timeAt(d.localPosition.dx)),
          onHorizontalDragUpdate: (d) => onScrub(timeAt(d.localPosition.dx)),
          child: ClipRRect(
            borderRadius: BorderRadius.circular(innerRadius),
            child: Container(
              height: 64,
              color: scheme.surfaceContainerHighest,
              child: Stack(
                children: [
                  // Thumbnail strip background.
                  if (thumbnails.isNotEmpty)
                    Positioned.fill(
                      child: Row(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          for (final thumb in thumbnails)
                            Expanded(
                              child: Image.file(
                                thumb.file,
                                fit: BoxFit.cover,
                                gaplessPlayback: true,
                                errorBuilder: (context, error, stack) =>
                                    const SizedBox.shrink(),
                              ),
                            ),
                        ],
                      ),
                    ),
                  // Darken slightly so markers stay readable.
                  Positioned.fill(
                    child:
                        ColoredBox(color: Colors.black.withValues(alpha: 0.25)),
                  ),
                  // Segment ranges: actual (solid) + requested
                  // outline when alignment moved the cut.
                  for (final seg in segments) ...[
                    Positioned(
                      left: x(seg.actualStart),
                      width: (x(seg.actualEnd) - x(seg.actualStart))
                          .clamp(2, width),
                      top: 0,
                      bottom: 0,
                      child: ColoredBox(
                        color: accentMint.withValues(alpha: 0.28),
                      ),
                    ),
                    if (seg.startShift > 0.05 || seg.endShift > 0.05)
                      Positioned(
                        left: x(seg.segment.requestedStart),
                        width: (x(seg.segment.requestedEnd) -
                                x(seg.segment.requestedStart))
                            .clamp(2, width),
                        top: 0,
                        bottom: 0,
                        child: DecoratedBox(
                          decoration: BoxDecoration(
                            border: Border.all(
                              color: Colors.white.withValues(alpha: 0.75),
                              width: 1,
                            ),
                          ),
                        ),
                      ),
                  ],
                  // Pending in/out range.
                  if (pendingIn != null && pendingOut != null)
                    Positioned(
                      left: x(pendingIn!),
                      width: (x(pendingOut!) - x(pendingIn!)).clamp(2, width),
                      top: 0,
                      bottom: 0,
                      child: ColoredBox(
                        color: Colors.white.withValues(alpha: 0.18),
                      ),
                    ),
                  // Keyframe ticks along the bottom.
                  for (var i = 0; i < keyframes.length; i += tickStep)
                    Positioned(
                      left: x(keyframes[i]),
                      bottom: 0,
                      child: Container(
                        width: 1,
                        height: 8,
                        color: Colors.white.withValues(alpha: 0.55),
                      ),
                    ),
                  // Pending markers.
                  if (pendingIn != null)
                    _marker(x(pendingIn!), scheme.primary, isIn: true),
                  if (pendingOut != null)
                    _marker(x(pendingOut!), scheme.primary, isIn: false),
                  // Playhead.
                  Positioned(
                    left: x(positionSeconds) - 1,
                    top: 0,
                    bottom: 0,
                    child: Container(width: 2, color: Colors.white),
                  ),
                ],
              ),
            ),
          ),
        );
      },
    );
  }

  Widget _marker(double left, Color color, {required bool isIn}) {
    return Positioned(
      left: isIn ? left : left - 3,
      top: 0,
      bottom: 0,
      child: Container(width: 3, color: color),
    );
  }
}
