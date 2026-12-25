/// Dedup scope/verdict/result types shared by the service
/// and the page.
library;

import '../../core/fs/output_naming.dart';
import 'dart:typed_data';

import 'dedup_logic.dart';

enum DedupScope { session, lifetime }

enum HistoryVerdict { confirmed, suspected, none }

class DedupFailure {
  const DedupFailure(this.path, this.error);
  final String path;

  /// Traditional Chinese source string; UI translates via tr().
  final String error;
  String get name => fileNameOf(path);
}

/// One current file matching a history record.
class HistoryMatch {
  const HistoryMatch({
    required this.current,
    required this.history,
    required this.match,
    required this.historyExists,
    required this.verdict,
  });
  final VideoFingerprint current;
  final VideoFingerprint history;
  final DuplicateMatch match;
  final bool historyExists;
  final HistoryVerdict verdict;
}

/// One file in a history-comparison run.
class HistoryCompareItem {
  const HistoryCompareItem({
    required this.current,
    required this.verdict,
    this.best,
    this.contactFrames = const [],
  });
  final VideoFingerprint current;
  final HistoryVerdict verdict;
  final HistoryMatch? best;

  /// This file's representative frames, shown beside the old
  /// record's stored contact sheet.
  final List<Uint8List> contactFrames;
}

class DedupScanResult {
  const DedupScanResult({
    required this.records,
    required this.groups,
    required this.historyMatches,
    required this.failures,
    required this.fromCache,
    required this.elapsedMs,
    required this.cancelled,
    required this.historyCorrupted,
  });
  final List<VideoFingerprint> records;
  final List<DuplicateGroup> groups;
  final List<HistoryMatch> historyMatches;
  final List<DedupFailure> failures;
  final int fromCache;

  /// Sparse pass + verdicts, excluding dense completion.
  final int elapsedMs;
  final bool cancelled;
  final bool historyCorrupted;
}

typedef DedupProgress = void Function(int done, int total, String phase);

