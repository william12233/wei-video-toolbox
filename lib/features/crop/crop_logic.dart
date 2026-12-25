/// Black-bar crop to portrait, ported from WMP (which ported
/// Chou's VideoKeeper): sample 13 frames across the video,
/// measure the pure black side bars, and only auto-select when
/// the measurements are consistent. Export re-encodes to
/// H.264 + AAC MP4 in a 「裁切結果」 subfolder; originals are
/// never touched and subtitle tracks are not kept (the UI says
/// so). Encoding is ffmpeg now: hardware encoders first
/// (NVENC → QSV → AMF), libx264 last.
library;

import 'dart:math' as math;
import 'dart:typed_data';

import '../../core/l10n.dart';

enum CropKind { auto, review, none }

class CropDecision {
  CropDecision({
    this.left = 0,
    this.right = 0,
    this.kind = CropKind.none,
    String? note,
    this.selected = false,
  }) : _note = note;

  /// Black-bar share of the frame width, 0..1 each side.
  final double left;
  final double right;
  final CropKind kind;
  final String? _note;
  String get note => _note ?? tr('尚未分析');
  final bool selected;

  bool get cropped => left > 0.015 || right > 0.015;

  CropDecision copyWith({
    double? left,
    double? right,
    CropKind? kind,
    String? note,
    bool? selected,
  }) =>
      CropDecision(
        left: left ?? this.left,
        right: right ?? this.right,
        kind: kind ?? this.kind,
        note: note ?? this.note,
        selected: selected ?? this.selected,
      );
}

/// 13 sample times spread over 8%..92% of the duration
/// (VideoKeeper's plan, same as WMP).
List<double> cropSampleTimes(double durationSec) {
  if (durationSec <= 0) return const [];
  return [
    for (var i = 0; i < 13; i++) (0.08 + 0.84 * i / 12) * durationSec,
  ];
}

/// Measure left/right black-bar shares in one RGB frame
/// (3 bytes/pixel), or null when ambiguous. Same thresholds as
/// VideoKeeper/WMP: a column counts as bar when nearly every
/// sampled row is near black; bars under 5.5% or over 80%
/// combined are rejected, as are almost-black scenes.
({double left, double right})? detectBordersFromRgb(
  int width,
  int height,
  Uint8List rgb,
) {
  if (width < 80 || height < 50 || width <= height) return null;
  final ys = [
    for (var i = 0; i < 21; i++) ((0.1 + 0.8 * i / 20) * (height - 1)).toInt(),
  ];
  bool darkColumn(int x) {
    var dark = 0;
    for (final y in ys) {
      final o = (y * width + x) * 3;
      final r = rgb[o], g = rgb[o + 1], b = rgb[o + 2];
      if (math.max(r, math.max(g, b)) <= 37 && (r * 3 + g * 6 + b) <= 260) {
        dark++;
      }
    }
    return dark >= 19;
  }

  final limit = (width * 0.44).toInt();
  var l = 0;
  while (l < limit && darkColumn(l)) {
    l++;
  }
  var r = 0;
  while (r < limit && darkColumn(width - 1 - r)) {
    r++;
  }
  if (l < width * 0.055 || r < width * 0.055 || l + r > width * 0.8) {
    return null;
  }
  // Reject almost-black scenes mistaken for pillarboxing.
  var brightness = 0;
  var count = 0;
  for (var i = 0; i < ys.length; i += 2) {
    final y = ys[i];
    for (var x = l + 3; x < width - r - 3; x += 7) {
      final o = (y * width + x) * 3;
      brightness += (rgb[o] + rgb[o + 1] + rgb[o + 2]) ~/ 3;
      count++;
    }
  }
  if (count == 0 || brightness / count < 25) return null;
  return (left: l / width, right: r / width);
}

/// Aggregate per-frame measurements into a decision (same as
/// WMP): median bars, stability across samples, balanced
/// sides, sane proportions. Only high-consistency results are
/// pre-selected.
CropDecision decideCrop(
  List<({double left, double right})> positions, {
  required double durationSec,
  required int width,
  required int height,
}) {
  if (durationSec < 1.2) {
    return CropDecision(kind: CropKind.review, note: tr('影片太短，請手動確認'));
  }
  if (width > 0 && height > 0 && width <= height) {
    return CropDecision(note: tr('影片本身已是直式'));
  }
  if (positions.length < 5) {
    return CropDecision(note: tr('沒有找到穩定的左右純黑邊'));
  }
  double median(List<double> values) {
    final sorted = [...values]..sort();
    return sorted[sorted.length ~/ 2];
  }

  final left = median([for (final p in positions) p.left]);
  final right = median([for (final p in positions) p.right]);
  final stable = positions
      .where((p) =>
          (p.left - left).abs() < 0.035 && (p.right - right).abs() < 0.035)
      .length;
  final balanced = (left - right).abs() <= 0.065;
  final safe = left >= 0.055 &&
      left <= 0.43 &&
      right >= 0.055 &&
      right <= 0.43 &&
      left + right < 0.80;
  if (!safe) {
    return CropDecision(
      left: left,
      right: right,
      kind: CropKind.review,
      note: tr('黑邊比例異常，需人工確認'),
    );
  }
  final auto = stable >= 8 && positions.length >= 9 && balanced;
  return CropDecision(
    left: left,
    right: right,
    kind: auto ? CropKind.auto : CropKind.review,
    note: auto ? tr('多時間點偵測一致，建議裁切') : tr('偵測到黑邊，但一致性不足，請預覽確認'),
    selected: auto,
  );
}

/// Pixel crop rectangle for [decision] in a [width]x[height]
/// frame, even-aligned for H.264.
({int x, int w}) cropPixels(CropDecision decision, int width) {
  var x = (width * decision.left).round();
  var w = width - x - (width * decision.right).round();
  x -= x % 2;
  w -= w % 2;
  if (w < 2) w = 2;
  if (x + w > width) x = math.max(0, width - w);
  return (x: x, w: w);
}

/// Encoder fallback order with ffmpeg option sets (same
/// quality targets as WMP's libmpv export).
const List<({String name, List<String> options})> cropEncoders = [
  (
    name: 'h264_nvenc',
    options: ['-preset', 'p5', '-rc', 'vbr', '-cq', '23'],
  ),
  (
    name: 'h264_qsv',
    options: ['-global_quality', '23'],
  ),
  (
    name: 'h264_amf',
    options: [
      '-quality',
      'balanced',
      '-rc',
      'cqp',
      '-qp_i',
      '23',
      '-qp_p',
      '23',
    ],
  ),
  (
    name: 'libx264',
    options: ['-preset', 'medium', '-crf', '20'],
  ),
];

/// ffmpeg arguments for one cropped export attempt. Only the
/// first video and first audio track are kept — subtitles are
/// deliberately not carried over (the UI states this).
List<String> buildCropArgs({
  required String inputPath,
  required String outputPath,
  required String encoder,
  required List<String> encoderOptions,
  required int cropX,
  required int cropW,
  required int height,
  required bool hasAudio,
}) {
  return [
    '-hide_banner',
    '-nostdin',
    '-y',
    '-i',
    inputPath,
    '-map',
    '0:v:0',
    if (hasAudio) ...['-map', '0:a:0'],
    '-vf',
    'crop=$cropW:$height:$cropX:0,format=yuv420p',
    '-c:v',
    encoder,
    ...encoderOptions,
    if (hasAudio) ...['-c:a', 'aac', '-b:a', '192k'] else '-an',
    '-movflags',
    '+faststart',
    '-progress',
    'pipe:1',
    outputPath,
  ];
}
