/// Duplicate-video fingerprint logic, ported from WMP's
/// duplicate check with the same evidence thresholds (Chou:
/// speed must never cost accuracy).
///
/// A fingerprint is a sequence of perceptual frame hashes
/// sampled through the video: the same content re-encoded at
/// another resolution/bitrate still matches, and a longer cut
/// that contains a shorter one matches with a time offset.
/// The sparse first pass (about 12–16 samples) only finds
/// candidates with a deliberately loose bar; the final verdict
/// always uses the dense fingerprint and the WMP thresholds:
/// at least half of the shorter video's usable frames matched,
/// spanning at least 45% of its timeline, mean hash distance
/// small. Sharing an opening sequence is not enough.
library;

import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';

part 'dedup_match.dart';

class FrameSample {
  const FrameSample({
    required this.t,
    required this.hash,
    required this.color,
    this.weak = false,
  });

  /// Seconds from the start of the video (actual frame pts).
  final double t;

  /// 128-bit perceptual hash (horizontal + vertical dHash), hex.
  final String hash;

  /// 48-bit coarse quadrant colour hash, hex.
  final String color;

  /// Near-blank frame (black/white/flat): stored, but never used
  /// as matching evidence.
  final bool weak;
}

class VideoFingerprint {
  const VideoFingerprint({
    required this.path,
    required this.name,
    required this.size,
    required this.mtimeMs,
    required this.durationSec,
    required this.width,
    required this.height,
    required this.lastSeenMs,
    this.firstSeenMs = 0,
    required this.quickHash,
    required this.samples,
    this.denseComplete = false,
    this.previewKey,
    this.previewBytes = 0,
  });

  final String path;
  final String name;
  final int size;
  final int mtimeMs;
  final double durationSec;
  final int width;
  final int height;
  final int lastSeenMs;

  /// When this file first entered the history. A duplicate
  /// warning against an old record only fires for files first
  /// seen after that record was last seen, so the copy the user
  /// deliberately kept does not warn against the copy they
  /// deleted, scan after scan. 0 means "same as lastSeenMs".
  final int firstSeenMs;
  int get effectiveFirstSeenMs => firstSeenMs == 0 ? lastSeenMs : firstSeenMs;

  /// Sampled-bytes hash: identical files match even when frame
  /// extraction fails for a format.
  final String quickHash;
  final List<FrameSample> samples;

  /// True when [samples] is the full dense grid. A sparse-only
  /// record can raise a suspicion against history but can never
  /// confirm one — the evidence was not stored completely.
  final bool denseComplete;

  /// Contact-sheet preview files live beside the history file
  /// under this key (see dedup_history.dart); null when previews
  /// are off or not generated yet.
  final String? previewKey;
  final int previewBytes;

  List<FrameSample> get usable =>
      samples.where((s) => !s.weak).toList(growable: false);

  int get pixels => width * height;
  double get bitrate => durationSec > 0 ? size * 8 / durationSec : 0;

  /// Path-independent identity of the content, for ignore pairs.
  String get contentSignature {
    final hashes = usable.map((s) => s.hash).join(',');
    return '${durationSec.round()}|${_fnvHex(hashes)}|$quickHash';
  }

  /// A cached fingerprint may be reused only when it actually
  /// captured enough usable frames; a failed extraction must be
  /// retried on the next scan, never served as "unique" forever.
  bool get reusable => usable.length >= 4;

  VideoFingerprint copyWith({
    String? path,
    String? name,
    int? lastSeenMs,
    int? firstSeenMs,
    List<FrameSample>? samples,
    bool? denseComplete,
    String? previewKey,
    int? previewBytes,
    bool clearPreview = false,
  }) =>
      VideoFingerprint(
        path: path ?? this.path,
        name: name ?? this.name,
        size: size,
        mtimeMs: mtimeMs,
        durationSec: durationSec,
        width: width,
        height: height,
        lastSeenMs: lastSeenMs ?? this.lastSeenMs,
        firstSeenMs: firstSeenMs ?? this.firstSeenMs,
        quickHash: quickHash,
        samples: samples ?? this.samples,
        denseComplete: denseComplete ?? this.denseComplete,
        previewKey: clearPreview ? null : (previewKey ?? this.previewKey),
        previewBytes: clearPreview ? 0 : (previewBytes ?? this.previewBytes),
      );

  /// Evenly-spaced subset of at most [count] samples, used for
  /// candidate bucketing and sparse evidence. Always includes
  /// the first and last sample so the span check stays honest.
  List<FrameSample> sparseSubset() {
    if (samples.length <= sparseSampleCount) return samples;
    final picked = <FrameSample>[];
    for (final t in sparseSampleTimes(durationSec)) {
      FrameSample? best;
      for (final sample in samples) {
        if (best == null || (sample.t - t).abs() < (best.t - t).abs()) {
          best = sample;
        }
      }
      if (best != null && !picked.contains(best)) picked.add(best);
    }
    return picked.isEmpty ? samples : picked;
  }

  /// A copy carrying only the sparse subset (candidate stage).
  VideoFingerprint sparseView() => copyWith(samples: sparseSubset());
}

/// Dense sample times for a video of [durationSec] seconds
/// (same plan as WMP). Short clips are sampled densely. Longer
/// videos use a power-of-two interval anchored to absolute time
/// (4s, 8s, 16s, ...), capped at about 90 frames: two cuts of
/// similar length share the same grid, and a grid that doubles
/// is a subset of the finer one, so a short cut still aligns
/// with a longer cut that crossed a bucket.
List<double> fingerprintSampleTimes(double durationSec) {
  if (durationSec <= 1) return const [];
  if (durationSec < 24) {
    final n = math.max(6, math.min(12, (durationSec / 2).ceil()));
    return [for (var i = 0; i < n; i++) (i + 0.5) * durationSec / n];
  }
  var interval = 4.0;
  while (durationSec / interval > 90 && interval < 256) {
    interval *= 2;
  }
  return [
    for (var t = interval; t < durationSec - 1.5; t += interval) t,
  ];
}

/// Sparse first-pass sample count. Only finds candidates; the
/// verdict always comes from the dense grid.
const int sparseSampleCount = 16;

/// Sparse first-pass times on an absolute grid: the dense
/// interval doubled until at most [sparseSampleCount] points
/// remain. Absolute anchoring means two cuts of similar
/// length share sparse times exactly, and sparser grids are
/// subsets of finer ones — candidate recall does not depend
/// on where a cut starts. Small scans skip the sparse stage
/// entirely (see dedup_service.dart), so the sparse stage
/// only has to be loose, never the final word.
List<double> sparseSampleTimes(double durationSec) {
  final dense = fingerprintSampleTimes(durationSec);
  if (dense.length <= sparseSampleCount) return dense;
  var interval = 4.0;
  while (durationSec / interval > 90 && interval < 256) {
    interval *= 2;
  }
  while (durationSec / interval > sparseSampleCount) {
    interval *= 2;
  }
  return [
    for (var t = interval; t < durationSec - 1.5; t += interval) t,
  ];
}

String _hex64(int v) {
  final hi = (v >> 32) & 0xffffffff;
  final lo = v & 0xffffffff;
  return hi.toRadixString(16).padLeft(8, '0') +
      lo.toRadixString(16).padLeft(8, '0');
}

String _fnvHex(String input) {
  var h = 0xcbf29ce484222325;
  for (final unit in input.codeUnits) {
    h ^= unit;
    h *= 0x100000001b3;
  }
  return _hex64(h);
}

/// Hamming distance between two equal-length hex hashes.
int hammingHex(String a, String b) {
  final n = math.min(a.length, b.length);
  var dist = (a.length - b.length).abs() * 4;
  for (var i = 0; i + 4 <= n; i += 4) {
    var x = int.parse(a.substring(i, i + 4), radix: 16) ^
        int.parse(b.substring(i, i + 4), radix: 16);
    while (x != 0) {
      dist += x & 1;
      x >>= 1;
    }
  }
  return dist;
}

/// Perceptual hash of one decoded RGB frame (3 bytes/pixel,
/// ffmpeg `ppm` output). Same algorithm and thresholds as WMP's
/// RGBA version. Near-black borders (letterbox/pillarbox bars
/// baked into one cut but not the other) are trimmed before
/// hashing, as long as the remaining picture is still most of
/// the frame — a dark scene must not be cropped down to its
/// one bright object.
FrameSample frameSampleFromRgb(double t, int w, int h, Uint8List rgb) {
  final lum = Float64List(w * h);
  var sum = 0.0;
  for (var i = 0; i < w * h; i++) {
    final o = i * 3;
    final v = (rgb[o] * 299 + rgb[o + 1] * 587 + rgb[o + 2] * 114) / 1000;
    lum[i] = v;
    sum += v;
  }
  final mean = sum / (w * h);
  var varSum = 0.0;
  for (final v in lum) {
    varSum += (v - mean) * (v - mean);
  }
  final std = math.sqrt(varSum / (w * h));
  final weak = std < 5 || mean < 7 || mean > 248;

  // Trim near-black borders.
  bool rowBright(int y) {
    var bright = 0;
    for (var x = 0; x < w; x += 2) {
      if (lum[y * w + x] > 18) bright++;
    }
    return bright > (w / 2) * 0.02;
  }

  bool colBright(int x) {
    var bright = 0;
    for (var y = 0; y < h; y += 2) {
      if (lum[y * w + x] > 18) bright++;
    }
    return bright > (h / 2) * 0.02;
  }

  var top = 0, bottom = h - 1, left = 0, right = w - 1;
  while (top < bottom && !rowBright(top)) {
    top++;
  }
  while (bottom > top && !rowBright(bottom)) {
    bottom--;
  }
  while (left < right && !colBright(left)) {
    left++;
  }
  while (right > left && !colBright(right)) {
    right--;
  }
  // Only accept the trim when it keeps most of the picture.
  if (right - left + 1 < w * 0.4) {
    left = 0;
    right = w - 1;
  }
  if (bottom - top + 1 < h * 0.4) {
    top = 0;
    bottom = h - 1;
  }
  final cw = right - left + 1;
  final ch = bottom - top + 1;

  double sampleLum(double fx, double fy) {
    final x = (left + fx * (cw - 1)).clamp(0, w - 1).toDouble();
    final y = (top + fy * (ch - 1)).clamp(0, h - 1).toDouble();
    final x0 = x.floor(), y0 = y.floor();
    final x1 = math.min(x0 + 1, w - 1), y1 = math.min(y0 + 1, h - 1);
    final dx = x - x0, dy = y - y0;
    return lum[y0 * w + x0] * (1 - dx) * (1 - dy) +
        lum[y0 * w + x1] * dx * (1 - dy) +
        lum[y1 * w + x0] * (1 - dx) * dy +
        lum[y1 * w + x1] * dx * dy;
  }

  // Horizontal dHash: 9x8 grid, left brighter than right.
  var hHash = 0;
  for (var y = 0; y < 8; y++) {
    var prev = sampleLum(0, y / 7);
    for (var x = 1; x < 9; x++) {
      final v = sampleLum(x / 8, y / 7);
      hHash = (hHash << 1) | (prev > v ? 1 : 0);
      prev = v;
    }
  }
  // Vertical dHash: 8x9 grid, above brighter than below.
  var vHash = 0;
  for (var x = 0; x < 8; x++) {
    var prev = sampleLum(x / 7, 0);
    for (var y = 1; y < 9; y++) {
      final v = sampleLum(x / 7, y / 8);
      vHash = (vHash << 1) | (prev > v ? 1 : 0);
      prev = v;
    }
  }

  // Coarse quadrant colour: 4 quadrants x RGB x 4 bits.
  final color = StringBuffer();
  for (var qy = 0; qy < 2; qy++) {
    for (var qx = 0; qx < 2; qx++) {
      var r = 0, g = 0, b = 0, count = 0;
      final x0 = left + (cw * qx ~/ 2);
      final x1 = left + (cw * (qx + 1) ~/ 2);
      final y0 = top + (ch * qy ~/ 2);
      final y1 = top + (ch * (qy + 1) ~/ 2);
      for (var y = y0; y < y1; y += 2) {
        for (var x = x0; x < x1; x += 2) {
          final o = (y * w + x) * 3;
          r += rgb[o];
          g += rgb[o + 1];
          b += rgb[o + 2];
          count++;
        }
      }
      if (count == 0) count = 1;
      color
        ..write((r ~/ count >> 4).toRadixString(16))
        ..write((g ~/ count >> 4).toRadixString(16))
        ..write((b ~/ count >> 4).toRadixString(16));
    }
  }

  return FrameSample(
    t: t,
    hash: _hex64(hHash) + _hex64(vHash),
    color: color.toString(),
    weak: weak,
  );
}

