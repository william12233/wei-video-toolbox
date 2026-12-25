/// Duplicate-check orchestration: sparse candidate pass,
/// dense verdicts, aligned verification, lifetime history
/// completion and history comparison.
///
/// Scope rules (Chou's top dedup setting):
/// - session （只做當下）: compare only the files in this scan;
///   history is neither read nor written.
/// - lifetime （生涯去重， default): every scanned video's
///   complete fingerprint + contact sheet is stored, and each
///   scan also compares against all past records, including
///   files that have since been deleted.
library;

import 'dart:io';
import 'dart:math' as math;

import '../../core/crash_log.dart';
import '../../core/fs/output_naming.dart';
import '../../core/l10n.dart';
import '../../core/probe/media_probe.dart';
import 'dedup_history.dart';
import 'dedup_logic.dart';
import 'dedup_scanner.dart';
import 'dedup_types.dart';

export 'dedup_types.dart';

class DedupService {
  DedupService({
    required this.scope,
    required this.workers,
    required this.storePreview,
    required this.maxRecords,
    required this.maxBytes,
    this.store,
  });

  final DedupScope scope;
  final int workers;
  final bool storePreview;
  final int maxRecords;
  final int maxBytes;
  final DedupHistoryStore? store;

  DedupHistory? _history;
  bool _historyCorrupted = false;
  final Map<String, VideoFingerprint> _sessionCache = {};
  final Set<String> _deletedThisSession = {};
  final Set<String> _sessionIgnored = {};
  final List<VideoFingerprint> _displaced = [];

  bool get isLifetime => scope == DedupScope.lifetime;
  DedupHistory? get history => _history;

  void markDeleted(String path) => _deletedThisSession.add(path);

  Future<DedupHistory> _loadHistory() async {
    if (_history != null) return _history!;
    final loaded = await store!.load();
    _history = loaded.history;
    _historyCorrupted = loaded.corrupted;
    return _history!;
  }

  Future<void> _saveHistory({Set<String> protectPaths = const {}}) async {
    if (!isLifetime || _history == null || store == null) return;
    await store!.save(
      _history!,
      maxRecords: maxRecords,
      maxBytes: maxBytes,
      protectPaths: protectPaths,
      displaced: _displaced,
    );
    _displaced.clear();
  }

  /// Probe + stat + quick hash for one file. Null record with
  /// an error string when the file cannot be fingerprinted.
  Future<({VideoFingerprint? record, String? error, bool fromCache})> _prepare(
    String path,
    Map<String, VideoFingerprint> cacheByPath,
  ) async {
    try {
      final stat = await File(path).stat();
      final cached = cacheByPath[path];
      if (cached != null &&
          cached.size == stat.size &&
          cached.mtimeMs == stat.modified.millisecondsSinceEpoch &&
          cached.reusable) {
        return (
          record: cached.copyWith(
              lastSeenMs: DateTime.now().millisecondsSinceEpoch),
          error: null,
          fromCache: true,
        );
      }
      final info = await MediaProbe.probe(path);
      final video = info.firstVideo;
      final duration = info.durationSeconds ?? 0;
      if (video == null || duration <= 1) {
        return (record: null, error: tr('讀不到影片或影片太短'), fromCache: false);
      }
      final quick = await quickFileHash(path, stat.size);
      final now = DateTime.now().millisecondsSinceEpoch;
      final record = VideoFingerprint(
        path: path,
        name: fileNameOf(path),
        size: stat.size,
        mtimeMs: stat.modified.millisecondsSinceEpoch,
        durationSec: duration,
        width: video.width ?? 0,
        height: video.height ?? 0,
        lastSeenMs: now,
        firstSeenMs: cached?.effectiveFirstSeenMs ?? now,
        quickHash: quick,
        samples: const [],
      );
      return (record: record, error: null, fromCache: false);
    } catch (e, st) {
      CrashLog.write('dedup scan failed for $path', e, st);
      return (record: null, error: tr('讀不到這個檔案'), fromCache: false);
    }
  }

  /// Run [task] over [items] with [workers] parallelism.
  Future<void> _pool<T>(
    List<T> items,
    Future<void> Function(T item) task,
    bool Function() isCancelled,
  ) async {
    var next = 0;
    Future<void> worker() async {
      while (!isCancelled()) {
        final index = next++;
        if (index >= items.length) return;
        await task(items[index]);
      }
    }

    await Future.wait([
      for (var i = 0; i < workers.clamp(1, 8); i++) worker(),
    ]);
  }

  /// Extract the dense grid for [record], reusing samples it
  /// already has (sparse points sit on the dense grid).
  Future<VideoFingerprint> _ensureDense(
    VideoFingerprint record,
    bool Function() isCancelled,
  ) async {
    if (record.denseComplete) return record;
    final denseTimes = fingerprintSampleTimes(record.durationSec);
    final have = {for (final s in record.samples) (s.t * 10).round()};
    // Sparse samples carry actual pts, which can sit a frame
    // off the requested grid time; treat a dense time as
    // covered when an existing sample is within half the grid
    // interval (the matcher's tolerance absorbs the rest).
    final interval = denseTimes.length > 1
        ? denseTimes[1] - denseTimes[0]
        : record.durationSec;
    bool covered(double t) {
      if (have.contains((t * 10).round())) return true;
      for (final s in record.samples) {
        if ((s.t - t).abs() <= interval * 0.5) return true;
      }
      return false;
    }

    final missing = [
      for (final t in denseTimes)
        if (!covered(t)) t
    ];
    final extracted = await extractSamples(
      record.path,
      missing,
      concurrency: workers,
      isCancelled: isCancelled,
    );
    final samples = [...record.samples, ...extracted]
      ..sort((a, b) => a.t.compareTo(b.t));
    return record.copyWith(
      samples: samples,
      denseComplete: !isCancelled(),
    );
  }

  /// Aligned verification of a candidate pair (WMP logic and
  /// thresholds): refine the offset with anchors, then extract
  /// the longer video at the shorter's exact content times.
  /// Returns the verified match, null when conclusively not a
  /// duplicate, or the original evidence when inconclusive.
  Future<DuplicateMatch?> _verifyCandidate(
    DuplicateMatch evidence,
    bool Function() isCancelled,
  ) async {
    final shorter = evidence.shorter;
    final longer = evidence.longer;
    final usable = shorter.usable;
    if (usable.length < 5) return evidence;
    List<FrameSample> pick(int count) {
      if (usable.length <= count) return usable;
      return [
        for (var i = 0; i < count; i++)
          usable[(i * usable.length / count).floor()],
      ];
    }

    final anchors = pick(3);
    final offsets = [
      for (final delta in [-2.0, -1.0, 0.0, 1.0, 2.0])
        evidence.offsetSec + delta,
    ];
    final anchorTimes = [
      for (final offset in offsets)
        for (final anchor in anchors) offset + evidence.scale * anchor.t,
    ];
    final anchorFrames = await extractAtTimes(
      longer.path,
      anchorTimes,
      concurrency: workers,
      isCancelled: isCancelled,
    );
    if (isCancelled()) return evidence;
    var bestOffset = evidence.offsetSec;
    var bestAnchorScore = -1;
    var bestAnchorMean = 128.0;
    for (var i = 0; i < offsets.length; i++) {
      final score = scoreAlignedSamples(
        anchors,
        anchorFrames.sublist(i * anchors.length, (i + 1) * anchors.length),
      );
      if (score.matched > bestAnchorScore ||
          (score.matched == bestAnchorScore &&
              score.meanDistance < bestAnchorMean)) {
        bestAnchorScore = score.matched;
        bestAnchorMean = score.meanDistance;
        bestOffset = offsets[i];
      }
    }

    final verifySamples = pick(16);
    final verifyTimes = [
      for (final sample in verifySamples)
        bestOffset + evidence.scale * sample.t,
    ];
    final verifyFrames = await extractAtTimes(
      longer.path,
      verifyTimes,
      concurrency: workers,
      isCancelled: isCancelled,
    );
    if (isCancelled()) return evidence;
    final score = scoreAlignedSamples(verifySamples, verifyFrames);
    if (score.attempted < 5) return evidence;
    if (score.matched < 5 || score.coverage < 0.6) return null;
    final durationDiff = longer.durationSec - shorter.durationSec;
    final sameLength =
        durationDiff <= math.max(2.0, shorter.durationSec * 0.015);
    return DuplicateMatch(
      shorter: shorter,
      longer: longer,
      kind: evidence.scale != 1
          ? DuplicateKind.speedVariant
          : sameLength
              ? DuplicateKind.sameContent
              : DuplicateKind.contained,
      coverage: score.coverage,
      matched: score.matched,
      usable: score.attempted,
      span: evidence.span,
      offsetSec: bestOffset,
      scale: evidence.scale,
      meanDistance: score.meanDistance,
    );
  }

  /// Scan [paths] for duplicates among themselves (and, in
  /// lifetime scope, against history). Results come from the
  /// sparse pass + dense verdicts; call [completeDense] after
  /// to finish storing complete evidence for the future.
  Future<DedupScanResult> scan(
    List<String> paths, {
    DedupProgress? onProgress,
    required bool Function() isCancelled,
  }) async {
    final stopwatch = Stopwatch()..start();
    DedupHistory? history;
    var snapshot = <VideoFingerprint>[];
    if (isLifetime) {
      history = await _loadHistory();
      snapshot = [...history.records];
    }
    final cacheByPath =
        isLifetime ? {for (final r in snapshot) r.path: r} : _sessionCache;

    // Phase 1: probe + cache lookup.
    final prepared = List<VideoFingerprint?>.filled(paths.length, null);
    final failures = <DedupFailure>[];
    var fromCache = 0;
    var done = 0;
    await _pool(
      [for (var i = 0; i < paths.length; i++) i],
      (i) async {
        final result = await _prepare(paths[i], cacheByPath);
        if (result.record != null) {
          prepared[i] = result.record;
          if (result.fromCache) fromCache++;
        } else {
          failures.add(DedupFailure(paths[i], result.error!));
        }
        onProgress?.call(++done, paths.length, tr('讀取影片資訊'));
      },
      isCancelled,
    );
    var records = prepared.whereType<VideoFingerprint>().toList();

    // Phase 2: extraction for uncached records. Small scans go
    // straight to the dense grid: with few files there is no
    // speed reason to accept any sparse-stage recall risk
    // (e.g. a contained cut whose offset misses the sparse
    // grid). Large scans use the sparse first pass and only
    // dense-verify candidates. A file whose sparse frames are
    // mostly weak is upgraded to dense immediately — never
    // judged on thin evidence.
    final denseFirst = paths.length <= 48;
    final needSparse = [
      for (final r in records)
        if (r.samples.isEmpty) r,
    ];
    done = 0;
    final sparseDone = <String, VideoFingerprint>{};
    await _pool(
      needSparse,
      (record) async {
        final times = denseFirst
            ? fingerprintSampleTimes(record.durationSec)
            : sparseSampleTimes(record.durationSec);
        final samples = await extractSamples(
          record.path,
          times,
          concurrency: 2,
          isCancelled: isCancelled,
        );
        var updated = record.copyWith(
          samples: samples,
          denseComplete:
              times.length >= fingerprintSampleTimes(record.durationSec).length,
        );
        final usable = updated.usable.length;
        if (!updated.denseComplete &&
            (usable < 6 || usable < samples.length * 0.5)) {
          updated = await _ensureDense(updated, isCancelled);
        }
        sparseDone[record.path] = updated;
        onProgress?.call(++done, needSparse.length, tr('擷取畫面指紋'));
      },
      isCancelled,
    );
    records = [
      for (final r in records) sparseDone[r.path] ?? r,
    ];
    for (final r in records) {
      if (r.usable.length < 4 && r.quickHash.isEmpty) {
        failures.add(DedupFailure(r.path, tr('無法擷取畫面指紋')));
      } else if (r.usable.length < 4) {
        failures.add(
          DedupFailure(r.path, tr('可用畫面太少（太暗或擷取失敗）')),
        );
      }
    }

    // Phase 3: candidate pairs among current records via the
    // bucket index, then dense verdicts.
    final ignored = history?.ignoredPairs ?? _sessionIgnored;
    final index = FingerprintIndex(records, indexDense: denseFirst);
    final candidatePairs = <(int, int)>{};
    for (var i = 0; i < records.length; i++) {
      for (final j
          in index.candidateIndices(records[i], queryDense: denseFirst)) {
        if (j == i) continue;
        candidatePairs.add(i < j ? (i, j) : (j, i));
      }
    }
    final matches = <DuplicateMatch>[];
    var attempts = 0;
    done = 0;
    for (final (i, j) in candidatePairs) {
      if (isCancelled()) break;
      onProgress?.call(++done, candidatePairs.length, tr('比對重複'));
      var a = records[i];
      var b = records[j];
      if (ignored.contains(duplicatePairKey(a, b))) continue;
      if (!denseFirst) {
        final sparse = sparseCandidate(a.sparseView(), b.sparseView());
        if (sparse == null) continue;
        if (sparse.kind == DuplicateKind.exactFile) {
          matches.add(sparse.copyWithRecords(a, b));
          continue;
        }
      } else if (a.size > 0 &&
          a.size == b.size &&
          a.quickHash.isNotEmpty &&
          a.quickHash == b.quickHash) {
        final exact = matchFingerprints(a, b);
        if (exact != null) matches.add(exact);
        continue;
      }
      if (attempts >= 200) continue;
      attempts++;
      a = await _ensureDense(a, isCancelled);
      b = await _ensureDense(b, isCancelled);
      records[i] = a;
      records[j] = b;
      final verdict = matchFingerprints(a, b);
      if (verdict != null) {
        matches.add(verdict);
        continue;
      }
      final candidate = duplicateCandidate(a, b);
      if (candidate == null) continue;
      final verified = await _verifyCandidate(candidate, isCancelled);
      if (verified == null) continue;
      // Inconclusive verification keeps the suspected evidence;
      // it is never pre-selected for deletion.
      matches.add(verified);
    }
    final groups = groupDuplicates(records, matches);

    // Phase 4 (lifetime): compare against the history snapshot.
    final historyMatches = <HistoryMatch>[];
    if (isLifetime && !isCancelled()) {
      final scannedPaths = paths.toSet();
      final historyIndex = FingerprintIndex(snapshot, indexDense: true);
      for (var i = 0; i < records.length; i++) {
        if (isCancelled()) break;
        var record = records[i];
        final candidates = <HistoryMatch>[];
        for (final j in historyIndex.candidateIndices(record)) {
          final old = snapshot[j];
          if (old.path == record.path) continue;
          if (scannedPaths.contains(old.path)) continue;
          if (_deletedThisSession.contains(old.path)) continue;
          if (isMovedCopy(record, old)) continue;
          // Only warn when this file is new relative to the old
          // record; the deliberately kept copy must not warn
          // against the deleted copy on every later scan.
          if (record.effectiveFirstSeenMs <= old.lastSeenMs + 1000) {
            continue;
          }
          if (ignored.contains(duplicatePairKey(record, old))) continue;
          if (sparseCandidate(record.sparseView(), old.sparseView()) == null) {
            continue;
          }
          record = await _ensureDense(record, isCancelled);
          records[i] = record;
          final item = await _judgeAgainstHistory(
            record,
            old,
            isCancelled,
          );
          if (item != null) candidates.add(item);
        }
        candidates.sort(
          (a, b) => b.match.coverage.compareTo(a.match.coverage),
        );
        historyMatches.addAll(candidates.take(3));
      }
      historyMatches.sort(
        (a, b) => b.match.coverage.compareTo(a.match.coverage),
      );
    }

    // Persist what we have (sparse records included, flagged);
    // dense completion saves again when it finishes.
    if (isLifetime && history != null) {
      for (final record in records) {
        _displaced.addAll(history.upsert(record));
      }
      await _saveHistory(protectPaths: paths.toSet());
    } else {
      for (final record in records) {
        _sessionCache[record.path] = record;
      }
    }

    stopwatch.stop();
    return DedupScanResult(
      records: records,
      groups: groups,
      historyMatches: historyMatches,
      failures: failures,
      fromCache: fromCache,
      elapsedMs: stopwatch.elapsedMilliseconds,
      cancelled: isCancelled(),
      historyCorrupted: _historyCorrupted,
    );
  }

  /// Judge one dense current record against one history record.
  /// Confirmation requires complete stored evidence (dense
  /// history record) or an exact-file hit; a sparse history
  /// record caps the verdict at suspected.
  Future<HistoryMatch?> _judgeAgainstHistory(
    VideoFingerprint current,
    VideoFingerprint old,
    bool Function() isCancelled,
  ) async {
    final exists = File(old.path).existsSync();
    final verdict = matchFingerprints(current, old);
    if (verdict != null) {
      final confirmed = verdict.kind == DuplicateKind.exactFile ||
          (verdict.confirmed && old.denseComplete);
      return HistoryMatch(
        current: current,
        history: old,
        match: confirmed ? verdict : verdict.withKind(DuplicateKind.suspected),
        historyExists: exists,
        verdict:
            confirmed ? HistoryVerdict.confirmed : HistoryVerdict.suspected,
      );
    }
    final candidate = duplicateCandidate(current, old);
    if (candidate == null) return null;
    if (exists) {
      // The old file is still there: settle it with aligned
      // extraction, exactly like a current-folder pair.
      final verified = await _verifyCandidate(candidate, isCancelled);
      if (verified == null) return null;
      return HistoryMatch(
        current: current,
        history: old,
        match: verified,
        historyExists: true,
        verdict: verified.confirmed
            ? HistoryVerdict.confirmed
            : HistoryVerdict.suspected,
      );
    }
    // Gone file + below-bar evidence: suspected, never confirmed.
    return HistoryMatch(
      current: current,
      history: old,
      match: candidate.withKind(DuplicateKind.suspected),
      historyExists: false,
      verdict: HistoryVerdict.suspected,
    );
  }

  /// Finish storing complete evidence for [records]: dense
  /// grid + contact sheet (when enabled), then save history.
  /// Runs after scan results are shown; cancellable, in which
  /// case unfinished records stay flagged sparse.
  Future<List<VideoFingerprint>> completeDense(
    List<VideoFingerprint> records, {
    DedupProgress? onProgress,
    required bool Function() isCancelled,
  }) async {
    if (!isLifetime) return records;
    final history = await _loadHistory();
    final updated = <String, VideoFingerprint>{};
    final todo = [
      for (final r in records)
        if (!r.denseComplete ||
            (storePreview && r.previewKey == null && r.reusable))
          r,
    ];
    var done = 0;
    await _pool(
      todo,
      (record) async {
        var current = await _ensureDense(record, isCancelled);
        if (storePreview &&
            current.previewKey == null &&
            current.reusable &&
            !isCancelled()) {
          final frames = await extractContactFrames(
            current.path,
            current.durationSec,
            concurrency: 2,
            isCancelled: isCancelled,
          );
          if (frames.isNotEmpty && store != null) {
            final key = previewKeyFor(current);
            final bytes = await store!.writePreview(key, frames);
            current = current.copyWith(previewKey: key, previewBytes: bytes);
          }
        }
        updated[record.path] = current;
        _displaced.addAll(history.upsert(current));
        onProgress?.call(++done, todo.length, tr('補齊完整指紋'));
      },
      isCancelled,
    );
    await _saveHistory(
      protectPaths: records.map((r) => r.path).toSet(),
    );
    return [for (final r in records) updated[r.path] ?? r];
  }

  /// Compare [paths] against the lifetime history only
  /// (including deleted old files). New files are fingerprinted
  /// densely and remembered, like any lifetime scan.
  Future<({List<HistoryCompareItem> items, List<DedupFailure> failures})>
      compareHistory(
    List<String> paths, {
    DedupProgress? onProgress,
    required bool Function() isCancelled,
  }) async {
    final history = await _loadHistory();
    final snapshot = [...history.records];
    final cacheByPath = {for (final r in snapshot) r.path: r};
    final index = FingerprintIndex(snapshot, indexDense: true);
    final items = <HistoryCompareItem>[];
    final failures = <DedupFailure>[];
    var done = 0;
    await _pool(
      paths,
      (path) async {
        final prepared = await _prepare(path, cacheByPath);
        if (prepared.record == null) {
          failures.add(DedupFailure(path, prepared.error!));
          onProgress?.call(++done, paths.length, tr('比對舊紀錄'));
          return;
        }
        var record = prepared.record!;
        if (!record.denseComplete) {
          record = await _ensureDense(record, isCancelled);
        }
        final candidates = <HistoryMatch>[];
        for (final j in index.candidateIndices(record, queryDense: true)) {
          final old = snapshot[j];
          if (old.path == record.path) continue;
          if (isMovedCopy(record, old)) continue;
          if (history.ignoredPairs.contains(duplicatePairKey(record, old))) {
            continue;
          }
          if (sparseCandidate(record.sparseView(), old.sparseView()) == null) {
            continue;
          }
          final item = await _judgeAgainstHistory(
            record,
            old,
            isCancelled,
          );
          if (item != null) candidates.add(item);
        }
        candidates.sort((a, b) {
          final byVerdict = a.verdict.index.compareTo(b.verdict.index);
          if (byVerdict != 0) return byVerdict;
          return b.match.coverage.compareTo(a.match.coverage);
        });
        final best = candidates.firstOrNull;
        final contact = await extractContactFrames(
          record.path,
          record.durationSec,
          concurrency: 2,
          isCancelled: isCancelled,
        );
        // Remember this file too (lifetime): complete evidence
        // for the next comparison.
        var stored = record;
        if (storePreview && stored.previewKey == null && stored.reusable) {
          if (contact.isNotEmpty && store != null) {
            final key = previewKeyFor(stored);
            final bytes = await store!.writePreview(key, contact);
            stored = stored.copyWith(previewKey: key, previewBytes: bytes);
          }
        }
        _displaced.addAll(history.upsert(stored));
        items.add(HistoryCompareItem(
          current: stored,
          verdict: best?.verdict ?? HistoryVerdict.none,
          best: best,
          contactFrames: contact,
        ));
        onProgress?.call(++done, paths.length, tr('比對舊紀錄'));
      },
      isCancelled,
    );
    await _saveHistory(protectPaths: paths.toSet());
    items.sort((a, b) => a.verdict.index.compareTo(b.verdict.index));
    return (items: items, failures: failures);
  }

  /// Ignore a pair forever (lifetime only; session mode keeps
  /// the ignore in memory for this run).
  Future<void> ignorePair(VideoFingerprint a, VideoFingerprint b) async {
    if (isLifetime) {
      final history = await _loadHistory();
      history.ignoredPairs.add(duplicatePairKey(a, b));
      await _saveHistory();
    } else {
      _sessionIgnored.add(duplicatePairKey(a, b));
    }
  }

  Set<String> get ignoredPairs => _history?.ignoredPairs ?? _sessionIgnored;

  Future<void> clearHistory() async {
    _history = DedupHistory();
    _displaced.clear();
    await store?.clearAll();
  }
}

extension on DuplicateMatch {
  /// Rebind an exact-file match (found on sparse views) to the
  /// full records.
  DuplicateMatch copyWithRecords(VideoFingerprint a, VideoFingerprint b) {
    final shorter = a.durationSec <= b.durationSec ? a : b;
    final longer = identical(shorter, a) ? b : a;
    return DuplicateMatch(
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
}

/// Expand intake paths to video files for dedup/crop, skipping
/// the crop output folder so exports are never re-scanned.
Future<List<String>> expandVideoPaths(
  List<String> paths, {
  required bool recursive,
  bool skipCropOutput = false,
}) async {
  final files = await expandPaths(
    paths,
    extensions: videoExtensions,
    recursive: recursive,
  );
  if (!skipCropOutput) return files;
  return files.where((path) {
    final parts = path.split(Platform.pathSeparator);
    return !parts.contains('裁切結果') && // l10n-ok: folder name data
        !parts.contains('Cropped results');
  }).toList();
}
