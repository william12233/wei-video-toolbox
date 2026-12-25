/// Lifetime fingerprint history: compact binary records plus
/// contact-sheet preview images stored as separate files.
///
/// The history is the evidence base for "compare against old
/// records": each record stores the complete dense fingerprint
/// (when completion finished) and a few representative frames,
/// so a duplicate can be confirmed even after the old file is
/// deleted. A record whose dense completion never finished is
/// flagged sparse and can only raise a suspicion.
///
/// File layout (`dedup_history.bin` in the app data dir):
/// magic `WVTF`, version, records, ignored pairs, SHA-256 of
/// everything before it. A corrupt file is moved aside to
/// `.bak` and reported — never silently treated as "nothing
/// was ever scanned". Preview frames live in `dedup_previews/`
/// so loading the history never pulls megabytes of images
/// into memory.
library;

import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';

import 'dedup_logic.dart';

/// How many representative frames a contact sheet holds.
const int contactSheetFrames = 6;

class DedupHistory {
  DedupHistory({List<VideoFingerprint>? records, Set<String>? ignored})
      : records = records ?? [],
        ignoredPairs = ignored ?? {};

  final List<VideoFingerprint> records;
  final Set<String> ignoredPairs;

  VideoFingerprint? byPath(String path) {
    for (final r in records) {
      if (r.path == path) return r;
    }
    return null;
  }

  /// Insert/replace a record, following moved files so a rename
  /// does not leave a ghost record that later warns about
  /// itself. Returns records that were displaced (their preview
  /// files may need cleanup when the key changed).
  List<VideoFingerprint> upsert(VideoFingerprint record) {
    var merged = record;
    for (final r in records) {
      if (r.path == record.path ||
          (isMovedCopy(record, r) && !File(r.path).existsSync())) {
        merged = record.copyWith(firstSeenMs: r.effectiveFirstSeenMs);
        break;
      }
    }
    final displaced = <VideoFingerprint>[];
    records.removeWhere((r) {
      final drop = r.path == record.path ||
          (isMovedCopy(record, r) && !File(r.path).existsSync());
      if (drop) displaced.add(r);
      return drop;
    });
    records.add(merged);
    return displaced;
  }

  /// Approximate stored size of one record (binary record +
  /// preview files), for cap accounting.
  static int recordBytes(VideoFingerprint r) =>
      120 +
      r.path.length * 2 +
      r.name.length * 2 +
      r.samples.length * 27 +
      r.previewBytes;

  int get totalBytes => records.fold(0, (sum, r) => sum + recordBytes(r));

  /// Keep the history bounded: oldest-seen records go first,
  /// records from the scan in progress are never pruned.
  /// Returns the pruned records (delete their preview files).
  List<VideoFingerprint> prune({
    required int maxRecords,
    required int maxBytes,
    Set<String> protectPaths = const {},
  }) {
    records.sort((a, b) => a.lastSeenMs.compareTo(b.lastSeenMs));
    final pruned = <VideoFingerprint>[];
    var bytes = totalBytes;
    while (records.length > maxRecords || bytes > maxBytes) {
      final index = records.indexWhere((r) => !protectPaths.contains(r.path));
      if (index < 0) break;
      final removed = records.removeAt(index);
      bytes -= recordBytes(removed);
      pruned.add(removed);
    }
    return pruned;
  }
}

// ---------------------------------------------------------------------------
// Binary codec
// ---------------------------------------------------------------------------

class _Writer {
  final BytesBuilder _out = BytesBuilder();

  void bytes(List<int> b) => _out.add(b);
  void u8(int v) => _out.addByte(v & 0xff);
  void u16(int v) {
    final d = ByteData(2)..setUint16(0, v, Endian.little);
    _out.add(d.buffer.asUint8List());
  }

  void u32(int v) {
    final d = ByteData(4)..setUint32(0, v, Endian.little);
    _out.add(d.buffer.asUint8List());
  }

  void u64(int v) {
    final d = ByteData(8)..setUint64(0, v, Endian.little);
    _out.add(d.buffer.asUint8List());
  }

  void i64(int v) {
    final d = ByteData(8)..setInt64(0, v, Endian.little);
    _out.add(d.buffer.asUint8List());
  }

  void string(String s) {
    final encoded = utf8.encode(s);
    u16(encoded.length);
    _out.add(encoded);
  }

  void hexBytes(String hex) {
    u8(hex.length ~/ 2);
    for (var i = 0; i + 2 <= hex.length; i += 2) {
      _out.addByte(int.parse(hex.substring(i, i + 2), radix: 16));
    }
  }

  Uint8List finish() => _out.toBytes();
}

class _Reader {
  _Reader(this._bytes);
  final Uint8List _bytes;
  int _pos = 0;

  void _need(int n) {
    if (_pos + n > _bytes.length) {
      throw const FormatException('truncated history');
    }
  }

  Uint8List bytes(int n) {
    _need(n);
    final out = Uint8List.sublistView(_bytes, _pos, _pos + n);
    _pos += n;
    return out;
  }

  int u8() {
    _need(1);
    return _bytes[_pos++];
  }

  int u16() {
    _need(2);
    final v = ByteData.sublistView(_bytes, _pos, _pos + 2)
        .getUint16(0, Endian.little);
    _pos += 2;
    return v;
  }

  int u32() {
    _need(4);
    final v = ByteData.sublistView(_bytes, _pos, _pos + 4)
        .getUint32(0, Endian.little);
    _pos += 4;
    return v;
  }

  int u64() {
    _need(8);
    final v = ByteData.sublistView(_bytes, _pos, _pos + 8)
        .getUint64(0, Endian.little);
    _pos += 8;
    return v;
  }

  int i64() {
    _need(8);
    final v =
        ByteData.sublistView(_bytes, _pos, _pos + 8).getInt64(0, Endian.little);
    _pos += 8;
    return v;
  }

  String string() => utf8.decode(bytes(u16()));

  String hexBytes() {
    final n = u8();
    final raw = bytes(n);
    return raw.map((b) => b.toRadixString(16).padLeft(2, '0')).join();
  }

  bool get atEnd => _pos >= _bytes.length;
}

Uint8List encodeHistory(DedupHistory history) {
  final w = _Writer();
  w.bytes(ascii.encode('WVTF'));
  w.u8(1); // version
  w.u32(history.records.length);
  for (final r in history.records) {
    w.u8((r.denseComplete ? 1 : 0) | (r.previewKey != null ? 2 : 0));
    w.string(r.path);
    w.string(r.name);
    w.u64(r.size);
    w.i64(r.mtimeMs);
    w.u32((r.durationSec * 1000).round());
    w.u16(r.width);
    w.u16(r.height);
    w.i64(r.lastSeenMs);
    w.i64(r.effectiveFirstSeenMs);
    w.hexBytes(r.quickHash);
    w.string(r.previewKey ?? '');
    w.u32(r.previewBytes);
    w.u16(r.samples.length);
    for (final s in r.samples) {
      w.u32((s.t * 1000).round());
      // hash is 32 hex chars (16 bytes), color 12 (6 bytes).
      for (var i = 0; i < 32; i += 2) {
        w.u8(int.parse(s.hash.substring(i, i + 2), radix: 16));
      }
      for (var i = 0; i < 12; i += 2) {
        w.u8(int.parse(s.color.substring(i, i + 2), radix: 16));
      }
      w.u8(s.weak ? 1 : 0);
    }
  }
  w.u32(history.ignoredPairs.length);
  for (final pair in history.ignoredPairs) {
    w.string(pair);
  }
  final body = w.finish();
  final digest = sha256.convert(body).bytes;
  return Uint8List.fromList([...body, ...digest]);
}

DedupHistory decodeHistory(Uint8List raw) {
  if (raw.length < 4 + 1 + 4 + 4 + 32) {
    throw const FormatException('history too small');
  }
  final body = Uint8List.sublistView(raw, 0, raw.length - 32);
  final digest = sha256.convert(body).bytes;
  for (var i = 0; i < 32; i++) {
    if (raw[raw.length - 32 + i] != digest[i]) {
      throw const FormatException('history checksum mismatch');
    }
  }
  final r = _Reader(body);
  if (ascii.decode(r.bytes(4)) != 'WVTF') {
    throw const FormatException('bad history magic');
  }
  final version = r.u8();
  if (version != 1) {
    throw FormatException('unknown history version $version');
  }
  final count = r.u32();
  final records = <VideoFingerprint>[];
  String hexOf(int bytes) =>
      r.bytes(bytes).map((b) => b.toRadixString(16).padLeft(2, '0')).join();
  for (var i = 0; i < count; i++) {
    final flags = r.u8();
    final path = r.string();
    final name = r.string();
    final size = r.u64();
    final mtimeMs = r.i64();
    final durationSec = r.u32() / 1000;
    final width = r.u16();
    final height = r.u16();
    final lastSeenMs = r.i64();
    final firstSeenMs = r.i64();
    final quickHash = r.hexBytes();
    final previewKey = r.string();
    final previewBytes = r.u32();
    final sampleCount = r.u16();
    final samples = <FrameSample>[];
    for (var s = 0; s < sampleCount; s++) {
      final t = r.u32() / 1000;
      final hash = hexOf(16);
      final color = hexOf(6);
      final weak = r.u8() != 0;
      samples.add(FrameSample(t: t, hash: hash, color: color, weak: weak));
    }
    records.add(VideoFingerprint(
      path: path,
      name: name,
      size: size,
      mtimeMs: mtimeMs,
      durationSec: durationSec,
      width: width,
      height: height,
      lastSeenMs: lastSeenMs,
      firstSeenMs: firstSeenMs,
      quickHash: quickHash,
      samples: samples,
      denseComplete: flags & 1 != 0,
      previewKey: previewKey.isEmpty ? null : previewKey,
      previewBytes: previewBytes,
    ));
  }
  final ignoredCount = r.u32();
  final ignored = <String>{};
  for (var i = 0; i < ignoredCount; i++) {
    ignored.add(r.string());
  }
  return DedupHistory(records: records, ignored: ignored);
}

// ---------------------------------------------------------------------------
// Store
// ---------------------------------------------------------------------------

class DedupHistoryStore {
  DedupHistoryStore(this.dataDir);

  /// App data dir (portable: beside exe `data/`, installed:
  /// AppData) — same location rule as settings.
  final Directory dataDir;

  File get historyFile =>
      File('${dataDir.path}${Platform.pathSeparator}dedup_history.bin');

  Directory get previewsDir =>
      Directory('${dataDir.path}${Platform.pathSeparator}dedup_previews');

  bool get exists => historyFile.existsSync();

  /// Load history. On corruption the file is moved aside to
  /// `.bak` and [corrupted] is true so the UI can say so.
  Future<({DedupHistory history, bool corrupted})> load() async {
    final file = historyFile;
    if (!await file.exists()) {
      return (history: DedupHistory(), corrupted: false);
    }
    try {
      final history = decodeHistory(await file.readAsBytes());
      return (history: history, corrupted: false);
    } catch (_) {
      try {
        var bak = File('${file.path}.bak');
        if (await bak.exists()) {
          bak =
              File('${file.path}.${DateTime.now().millisecondsSinceEpoch}.bak');
        }
        await file.rename(bak.path);
      } catch (_) {
        // If even the rename fails, still report corruption.
      }
      return (history: DedupHistory(), corrupted: true);
    }
  }

  /// Prune to caps, write atomically (temp + rename), and
  /// delete preview files of pruned/displaced records.
  Future<void> save(
    DedupHistory history, {
    required int maxRecords,
    required int maxBytes,
    Set<String> protectPaths = const {},
    List<VideoFingerprint> displaced = const [],
  }) async {
    final pruned = history.prune(
      maxRecords: maxRecords,
      maxBytes: maxBytes,
      protectPaths: protectPaths,
    );
    await dataDir.create(recursive: true);
    final tmp = File('${historyFile.path}.tmp');
    await tmp.writeAsBytes(encodeHistory(history), flush: true);
    await tmp.rename(historyFile.path);
    final liveKeys = {
      for (final r in history.records)
        if (r.previewKey != null) r.previewKey!,
    };
    for (final gone in [...pruned, ...displaced]) {
      final key = gone.previewKey;
      if (key != null && !liveKeys.contains(key)) {
        await deletePreview(key);
      }
    }
  }

  /// Remove the history file and every preview image. Throws
  /// when something could not be deleted, so the UI never
  /// claims the history is gone when it is not.
  Future<void> clearAll() async {
    Object? failure;
    try {
      if (await historyFile.exists()) await historyFile.delete();
    } catch (e) {
      failure = e;
    }
    try {
      if (await previewsDir.exists()) {
        await previewsDir.delete(recursive: true);
      }
    } catch (e) {
      failure ??= e;
    }
    if (failure != null) throw failure;
  }

  File _previewFile(String key, int index) =>
      File('${previewsDir.path}${Platform.pathSeparator}${key}_$index.jpg');

  /// Write contact-sheet frames; returns total bytes written.
  Future<int> writePreview(String key, List<Uint8List> frames) async {
    await previewsDir.create(recursive: true);
    var total = 0;
    for (var i = 0; i < frames.length; i++) {
      await _previewFile(key, i).writeAsBytes(frames[i], flush: true);
      total += frames[i].length;
    }
    return total;
  }

  /// Existing contact-sheet frames in order (may be empty).
  Future<List<Uint8List>> readPreview(String key) async {
    final out = <Uint8List>[];
    for (var i = 0; i < contactSheetFrames; i++) {
      final file = _previewFile(key, i);
      if (await file.exists()) {
        try {
          out.add(await file.readAsBytes());
        } catch (_) {
          // One unreadable preview frame: show the rest.
        }
      }
    }
    return out;
  }

  Future<void> deletePreview(String key) async {
    for (var i = 0; i < contactSheetFrames; i++) {
      try {
        final file = _previewFile(key, i);
        if (await file.exists()) await file.delete();
      } catch (_) {
        // Preview cache cleanup is best-effort.
      }
    }
  }
}

/// Stable preview key for one file version.
String previewKeyFor(VideoFingerprint record) {
  final seed =
      '${record.path}|${record.size}|${record.mtimeMs}|${record.quickHash}';
  return sha256.convert(utf8.encode(seed)).toString().substring(0, 24);
}
