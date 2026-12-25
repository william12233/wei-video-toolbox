part of 'dedup_logic.dart';

enum DuplicateKind {
  /// Byte-identical content (sampled-bytes hash + size match).
  exactFile,

  /// Same content, about the same length (re-encode/resolution).
  sameContent,

  /// The longer video contains the shorter one.
  contained,

  /// Same content played at a different speed.
  speedVariant,

  /// Evidence is real but below the confirmed bar.
  suspected,
}

class DuplicateMatch {
  const DuplicateMatch({
    required this.shorter,
    required this.longer,
    required this.kind,
    required this.coverage,
    required this.matched,
    required this.usable,
    required this.span,
    required this.offsetSec,
    required this.scale,
    required this.meanDistance,
  });

  final VideoFingerprint shorter;
  final VideoFingerprint longer;
  final DuplicateKind kind;

  /// Fraction of the shorter video's usable frames that matched.
  final double coverage;
  final int matched;
  final int usable;

  /// Fraction of the shorter video's timeline the matches span.
  final double span;

  /// Where the shorter video starts inside the longer one.
  final double offsetSec;

  /// Time scale: 1 = same speed, >1 = longer is slower.
  final double scale;

  /// Mean 128-bit hash distance of matched frames (0 = identical).
  final double meanDistance;

  bool get confirmed => kind == DuplicateKind.exactFile || coverage >= 0.72;

  DuplicateMatch withKind(DuplicateKind kind) => DuplicateMatch(
        shorter: shorter,
        longer: longer,
        kind: kind,
        coverage: coverage,
        matched: matched,
        usable: usable,
        span: span,
        offsetSec: offsetSec,
        scale: scale,
        meanDistance: meanDistance,
      );
}

bool _framesMatch(FrameSample a, FrameSample b, int distance) {
  if (distance > 26) return false;
  if (distance <= 14) return true;
  return hammingHex(a.color, b.color) <= 22;
}

/// Best duplicate evidence between two fingerprints, even when
/// it is below the reporting bar (same algorithm as WMP). The
/// sample grids of two cuts can be offset by up to half a
/// sample interval, so a real containment whose scenes change
/// fast may only match a few grid frames; that weaker evidence
/// still identifies a candidate pair worth verifying with
/// exactly-aligned frame extraction.
DuplicateMatch? bestDuplicateEvidence(VideoFingerprint a, VideoFingerprint b) {
  if (a.path == b.path) return null;
  final shorter = a.durationSec <= b.durationSec ? a : b;
  final longer = identical(shorter, a) ? b : a;
  final exact = a.size > 0 &&
      a.size == b.size &&
      a.quickHash.isNotEmpty &&
      a.quickHash == b.quickHash;
  final usableShort = shorter.usable;
  final usableLong = longer.usable;
  if (exact) {
    return DuplicateMatch(
      shorter: shorter,
      longer: longer,
      kind: DuplicateKind.exactFile,
      coverage: 1,
      matched: usableShort.length,
      usable: usableShort.length,
      span: 1,
      offsetSec: 0,
      scale: 1,
      meanDistance: 0,
    );
  }
  if (usableShort.length < 3 || usableLong.length < 3) return null;
  if (shorter.durationSec <= 0 || longer.durationSec <= 0) return null;

  final ratio = longer.durationSec / shorter.durationSec;
  final scales = <double>[1, if (ratio > 1.02) ratio];
  final interval = shorter.durationSec / math.max(1, usableShort.length);
  final tolerance = math.max(3.0, interval * 0.65);

  // All frame pairs that look like the same picture.
  final pairs = <({FrameSample s, FrameSample l, int dist})>[];
  for (final s in usableShort) {
    for (final l in usableLong) {
      final dist = hammingHex(s.hash, l.hash);
      if (_framesMatch(s, l, dist)) pairs.add((s: s, l: l, dist: dist));
    }
  }
  if (pairs.isEmpty) return null;

  ({
    double coverage,
    int matched,
    double span,
    double offset,
    double scale,
    double mean
  })? best;
  final bestByScale = <double, double>{};
  for (final scale in scales) {
    // For each candidate offset, count distinct shorter frames
    // that match a distinct longer frame at that offset.
    for (final anchor in pairs) {
      final offset = anchor.l.t - scale * anchor.s.t;
      final candidates = pairs
          .where((p) => (p.l.t - scale * p.s.t - offset).abs() <= tolerance)
          .toList()
        ..sort((x, y) => x.dist.compareTo(y.dist));
      final usedShort = <double>{};
      final usedLong = <double>{};
      final chosen = <({FrameSample s, FrameSample l, int dist})>[];
      for (final p in candidates) {
        if (usedShort.contains(p.s.t) || usedLong.contains(p.l.t)) {
          continue;
        }
        usedShort.add(p.s.t);
        usedLong.add(p.l.t);
        chosen.add(p);
      }
      if (chosen.isEmpty) continue;
      final coverage = chosen.length / usableShort.length;
      final times = chosen.map((p) => p.s.t).toList()..sort();
      final span = chosen.length > 1
          ? (times.last - times.first) / shorter.durationSec
          : 0.0;
      final mean =
          chosen.fold<int>(0, (sum, p) => sum + p.dist) / chosen.length;
      // Median offset of the chosen pairs is stabler than the anchor.
      final offsets = chosen.map((p) => p.l.t - scale * p.s.t).toList()..sort();
      final medianOffset = offsets[offsets.length ~/ 2];
      final score = (
        coverage: coverage,
        matched: chosen.length,
        span: span,
        offset: medianOffset,
        scale: scale,
        mean: mean,
      );
      if (coverage > (bestByScale[scale] ?? 0)) {
        bestByScale[scale] = coverage;
      }
      if (best == null ||
          score.coverage > best.coverage ||
          (score.coverage == best.coverage && score.mean < best.mean)) {
        best = score;
      }
    }
  }
  if (best == null) return null;

  final durationDiff = longer.durationSec - shorter.durationSec;
  final sameLength = durationDiff <= math.max(2.0, shorter.durationSec * 0.015);
  final speedLike = best.scale != 1 &&
      best.coverage >= (bestByScale[1] ?? 0) + 0.15 &&
      best.offset.abs() <= math.max(5.0, longer.durationSec * 0.03);
  final kind = best.coverage < 0.72
      ? DuplicateKind.suspected
      : speedLike
          ? DuplicateKind.speedVariant
          : sameLength
              ? DuplicateKind.sameContent
              : DuplicateKind.contained;
  return DuplicateMatch(
    shorter: shorter,
    longer: longer,
    kind: kind,
    coverage: best.coverage,
    matched: best.matched,
    usable: usableShort.length,
    span: best.span,
    offsetSec: best.offset,
    scale: best.scale,
    meanDistance: best.mean,
  );
}

/// Final verdict between two dense fingerprints (WMP bar):
/// null when the evidence does not reach the suspected bar.
DuplicateMatch? matchFingerprints(VideoFingerprint a, VideoFingerprint b) {
  final evidence = bestDuplicateEvidence(a, b);
  if (evidence == null) return null;
  if (evidence.kind == DuplicateKind.exactFile) return evidence;
  final minMatched = evidence.usable <= 6 ? 3 : 4;
  if (evidence.matched < minMatched ||
      evidence.coverage < 0.5 ||
      evidence.span < 0.45 ||
      evidence.meanDistance > 18) {
    return null;
  }
  return evidence;
}

/// A dense pair worth verifying with aligned extraction, or
/// reporting as suspected when verification is impossible (the
/// earlier file is gone and the stored record is sparse).
/// Weaker than [matchFingerprints], still far above chance.
DuplicateMatch? duplicateCandidate(VideoFingerprint a, VideoFingerprint b) {
  final evidence = bestDuplicateEvidence(a, b);
  if (evidence == null) return null;
  if (evidence.matched < 3 ||
      evidence.coverage < 0.3 ||
      evidence.span < 0.4 ||
      evidence.meanDistance > 18) {
    return null;
  }
  return evidence.coverage < 0.72
      ? evidence.withKind(DuplicateKind.suspected)
      : evidence;
}

/// Sparse first-pass candidate bar — deliberately looser than
/// [duplicateCandidate] so a real duplicate is never filtered
/// out before dense verification. Only decides "worth a dense
/// look", never the verdict. Records passed here should be
/// sparse views (see [VideoFingerprint.sparseView]).
DuplicateMatch? sparseCandidate(VideoFingerprint a, VideoFingerprint b) {
  final evidence = bestDuplicateEvidence(a, b);
  if (evidence == null) return null;
  if (evidence.kind == DuplicateKind.exactFile) return evidence;
  final minMatched = evidence.usable <= 6 ? 2 : 3;
  if (evidence.matched < minMatched ||
      evidence.coverage < 0.25 ||
      evidence.span < 0.35 ||
      evidence.meanDistance > 20) {
    return null;
  }
  return evidence.withKind(DuplicateKind.suspected);
}

/// Score exactly-aligned frame pairs from verification
/// extraction: [shortSamples] and [longSamples] are
/// index-aligned (same content time in each video), nulls are
/// failed extractions. Same scoring as WMP.
({int matched, int attempted, double coverage, double meanDistance})
    scoreAlignedSamples(
        List<FrameSample> shortSamples, List<FrameSample?> longSamples) {
  var matched = 0;
  var attempted = 0;
  var distSum = 0;
  for (var i = 0; i < shortSamples.length && i < longSamples.length; i++) {
    final other = longSamples[i];
    if (other == null || other.weak) continue;
    attempted++;
    final dist = hammingHex(shortSamples[i].hash, other.hash);
    if (_framesMatch(shortSamples[i], other, dist)) {
      matched++;
      distSum += dist;
    }
  }
  return (
    matched: matched,
    attempted: attempted,
    coverage: attempted == 0 ? 0 : matched / attempted,
    meanDistance: matched == 0 ? 128 : distSum / matched,
  );
}

String duplicatePairKey(VideoFingerprint a, VideoFingerprint b) {
  final keys = [a.contentSignature, b.contentSignature]..sort();
  return keys.join('~');
}

/// The same file moved/renamed: identical bytes and mtime, old
/// path gone. That is not a new duplicate to warn about; the
/// record just follows the file. A re-downloaded copy has a
/// fresh mtime and is reported as seen before.
bool isMovedCopy(VideoFingerprint current, VideoFingerprint history) =>
    current.path != history.path &&
    current.size == history.size &&
    current.size > 0 &&
    current.mtimeMs == history.mtimeMs &&
    current.quickHash.isNotEmpty &&
    current.quickHash == history.quickHash;

class DuplicateGroup {
  const DuplicateGroup({
    required this.records,
    required this.matches,
    required this.keepPath,
    required this.suggestedDeletePaths,
  });

  final List<VideoFingerprint> records;
  final List<DuplicateMatch> matches;

  /// The copy worth keeping (longest, then best quality).
  final String keepPath;

  /// Pre-selected for deletion: confirmed duplicates only, and
  /// never a copy whose quality is clearly better than the keeper.
  final Set<String> suggestedDeletePaths;

  bool get confirmed => matches.any((m) => m.confirmed);
}

/// Group records by duplicate edges (connected components of
/// two or more). [matches] are the already-decided edges
/// (dense verdicts + aligned verifications); grouping itself
/// never re-judges evidence.
List<DuplicateGroup> groupDuplicates(
  List<VideoFingerprint> records,
  List<DuplicateMatch> matches,
) {
  final parent = {for (final r in records) r.path: r.path};
  String find(String p) {
    var root = p;
    while (parent[root] != root) {
      root = parent[root]!;
    }
    while (parent[p] != root) {
      final next = parent[p]!;
      parent[p] = root;
      p = next;
    }
    return root;
  }

  for (final m in matches) {
    if (!parent.containsKey(m.shorter.path) ||
        !parent.containsKey(m.longer.path)) {
      continue;
    }
    parent[find(m.shorter.path)] = find(m.longer.path);
  }
  final byRoot = <String, List<VideoFingerprint>>{};
  for (final r in records) {
    byRoot.putIfAbsent(find(r.path), () => []).add(r);
  }
  final groups = <DuplicateGroup>[];
  for (final members in byRoot.values) {
    if (members.length < 2) continue;
    final paths = members.map((r) => r.path).toSet();
    final groupMatches = matches
        .where((m) =>
            paths.contains(m.shorter.path) && paths.contains(m.longer.path))
        .toList();
    if (groupMatches.isEmpty) continue;
    // Keeper: longest first (a contained shorter cut is
    // redundant), then resolution, then bitrate.
    final sorted = [...members]..sort((a, b) {
        final byDuration = b.durationSec.compareTo(a.durationSec);
        if ((a.durationSec - b.durationSec).abs() >
            math.max(2.0, a.durationSec * 0.015)) {
          return byDuration;
        }
        final byPixels = b.pixels.compareTo(a.pixels);
        if (byPixels != 0) return byPixels;
        return b.bitrate.compareTo(a.bitrate);
      });
    final keep = sorted.first;
    final suggested = <String>{};
    for (final member in members) {
      if (member.path == keep.path) continue;
      final edge = groupMatches.where(
          (m) => m.shorter.path == member.path || m.longer.path == member.path);
      if (!edge.any((m) => m.confirmed)) continue;
      // Never pre-select a clearly better-quality copy: a 4K
      // short cut is not redundant next to a 480p long cut.
      final betterQuality =
          (keep.pixels > 0 && member.pixels >= keep.pixels * 1.8) ||
              (member.pixels >= keep.pixels &&
                  keep.bitrate > 0 &&
                  member.bitrate >= keep.bitrate * 2.5);
      if (!betterQuality) suggested.add(member.path);
    }
    members.sort((a, b) => b.durationSec.compareTo(a.durationSec));
    groups.add(DuplicateGroup(
      records: members,
      matches: groupMatches,
      keepPath: keep.path,
      suggestedDeletePaths: suggested,
    ));
  }
  groups.sort((a, b) => b.records.length.compareTo(a.records.length));
  return groups;
}

/// Sampled-bytes hash (head/middle/tail) for exact-file
/// detection. Same as WMP.
Future<String> quickFileHash(String path, int size) async {
  if (size <= 0) return '';
  final file = File(path);
  final raf = await file.open();
  try {
    const chunk = 256 * 1024;
    final starts = <int>{
      0,
      math.max(0, size ~/ 2 - chunk ~/ 2),
      math.max(0, size - chunk),
    };
    var h1 = 0xcbf29ce484222325;
    var h2 = 5381;
    for (final start in starts) {
      await raf.setPosition(start);
      final bytes = await raf.read(math.min(chunk, size - start));
      for (final byte in bytes) {
        h1 ^= byte;
        h1 *= 0x100000001b3;
        h2 = ((h2 << 5) + h2) ^ byte;
      }
    }
    return '${_hex64(h1)}${_hex64(h2)}';
  } finally {
    await raf.close();
  }
}

/// Hash-band bucket index for candidate generation: usable
/// samples are indexed under 8 bands of 16 hash bits. A
/// matching frame pair (distance ≤ 26, in practice far less
/// for the same picture) shares clean bands, and a real
/// duplicate has many matching frames — so candidate pairs
/// surface without an O(n²) all-pairs comparison, while
/// unrelated videos almost never share a 16-bit band. The
/// bucket stage only proposes pairs; [sparseCandidate] and
/// the dense verdict decide.
class FingerprintIndex {
  FingerprintIndex(List<VideoFingerprint> records, {bool indexDense = false})
      : records = records {
    for (var i = 0; i < records.length; i++) {
      final record = records[i];
      if (record.quickHash.isNotEmpty && record.size > 0) {
        _exact.putIfAbsent('${record.size}|${record.quickHash}', () => [])
            .add(i);
      }
      final sparse = indexDense ? record.usable : record.sparseSubset();
      for (var s = 0; s < sparse.length; s++) {
        final sample = sparse[s];
        if (sample.weak) continue;
        for (var band = 0; band < 8; band++) {
          final key = '$band:${sample.hash.substring(band * 4, band * 4 + 4)}';
          _buckets.putIfAbsent(key, () => []).add((record: i, sample: s));
        }
      }
    }
  }

  final List<VideoFingerprint> records;
  final Map<String, List<({int record, int sample})>> _buckets = {};
  final Map<String, List<int>> _exact = {};

  /// Indices of records that may duplicate [query] (which need
  /// not be in the index), best first. Requires band hits from
  /// at least two distinct query samples and two distinct
  /// record samples, so one similar frame cannot propose a pair.
  List<int> candidateIndices(VideoFingerprint query,
      {String? excludePath, bool queryDense = false}) {
    final hits = <int, ({Set<int> querySamples, Set<int> recordSamples})>{};
    void note(int recordIndex, int querySample, int recordSample) {
      if (records[recordIndex].path == (excludePath ?? query.path)) return;
      final entry = hits.putIfAbsent(
        recordIndex,
        () => (querySamples: <int>{}, recordSamples: <int>{}),
      );
      entry.querySamples.add(querySample);
      entry.recordSamples.add(recordSample);
    }

    if (query.quickHash.isNotEmpty && query.size > 0) {
      for (final i in _exact['${query.size}|${query.quickHash}'] ?? const []) {
        // Exact-file hit: propose unconditionally.
        note(i, -1, -1);
        note(i, -2, -2);
      }
    }
    final sparse = queryDense ? query.usable : query.sparseSubset();
    for (var s = 0; s < sparse.length; s++) {
      final sample = sparse[s];
      if (sample.weak) continue;
      for (var band = 0; band < 8; band++) {
        final key = '$band:${sample.hash.substring(band * 4, band * 4 + 4)}';
        for (final hit in _buckets[key] ?? const []) {
          note(hit.record, s, hit.sample);
        }
      }
    }
    final out = hits.entries
        .where((e) =>
            e.value.querySamples.length >= 2 &&
            e.value.recordSamples.length >= 2)
        .toList()
      ..sort((a, b) => b.value.querySamples.length
          .compareTo(a.value.querySamples.length));
    return [for (final e in out) e.key];
  }
}
