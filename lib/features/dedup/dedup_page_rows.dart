part of 'dedup_page.dart';

/// Row builders for the dedup page (file rows, badges,
/// contact sheets, history evidence).
extension _DedupRows on _DedupPageState {
  Widget _badge(String text, {bool strong = false, bool danger = false}) {
    final scheme = Theme.of(context).colorScheme;
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
      decoration: BoxDecoration(
        color: danger
            ? scheme.errorContainer
            : strong
                ? scheme.primaryContainer
                : scheme.surfaceContainerHighest,
        borderRadius: BorderRadius.circular(chipRadius),
        border: Border.all(color: scheme.outlineVariant, width: 0.6),
      ),
      child: Text(
        text,
        style: TextStyle(
          fontSize: 10.5,
          fontWeight: strong ? FontWeight.w700 : FontWeight.w500,
          color: danger
              ? scheme.onErrorContainer
              : strong
                  ? scheme.onPrimaryContainer
                  : scheme.onSurfaceVariant,
        ),
      ),
    );
  }

  Widget _contactRow(List<Uint8List> frames, String label) {
    final scheme = Theme.of(context).colorScheme;
    if (frames.isEmpty) {
      return Text(
        trf('{0}：沒有預覽圖', [label]),
        style: TextStyle(fontSize: 11.5, color: scheme.onSurfaceVariant),
      );
    }
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(label,
            style:
                TextStyle(fontSize: 11.5, color: scheme.onSurfaceVariant)),
        const SizedBox(height: space4),
        Wrap(
          spacing: space4,
          runSpacing: space4,
          children: [
            for (final frame in frames)
              ClipRRect(
                borderRadius: BorderRadius.circular(chipRadius),
                child: Image.memory(
                  frame,
                  width: 96,
                  height: 54,
                  fit: BoxFit.cover,
                  gaplessPlayback: true,
                ),
              ),
          ],
        ),
      ],
    );
  }

  Widget _storedContactRow(VideoFingerprint record, String label) {
    final key = record.previewKey;
    if (key == null) return _contactRow(const [], label);
    return FutureBuilder<List<Uint8List>>(
      future: DedupHistoryStore(AppPaths.dataDir).readPreview(key),
      builder: (context, snapshot) =>
          _contactRow(snapshot.data ?? const [], label),
    );
  }

  Widget _fileRow(VideoFingerprint record, {DuplicateGroup? group}) {
    final scheme = Theme.of(context).colorScheme;
    final badges = <Widget>[];
    if (group != null) {
      if (record.path == group.keepPath) {
        badges.add(_badge(tr('建議保留'), strong: true));
      }
      if (group.suggestedDeletePaths.contains(record.path)) {
        badges.add(_badge(tr('建議刪除')));
      }
      final isShorter = group.matches.any((m) => m.shorter.path == record.path);
      final isLonger = group.matches.any((m) => m.longer.path == record.path);
      if (isShorter && !isLonger) badges.add(_badge(tr('短版')));
      if (isLonger && !isShorter) badges.add(_badge(tr('長版')));
    }
    if (!record.denseComplete) badges.add(_badge(tr('稀疏紀錄')));
    return InkWell(
      borderRadius: BorderRadius.circular(innerRadius),
      onTap: () => _preview(record),
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 2, vertical: 6),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Checkbox(
              value: _selected.contains(record.path),
              onChanged: (v) => _update(() {
                if (v == true) {
                  _selected.add(record.path);
                } else {
                  _selected.remove(record.path);
                }
              }),
            ),
            Container(
              width: 92,
              height: 52,
              decoration: BoxDecoration(
                color: scheme.surfaceContainerHighest,
                borderRadius: BorderRadius.circular(chipRadius),
              ),
              child: Icon(Icons.movie_outlined,
                  size: 20, color: scheme.onSurfaceVariant),
            ),
            const SizedBox(width: space12),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    record.name,
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(
                        fontSize: 13, fontWeight: FontWeight.w500, height: 1.3),
                  ),
                  const SizedBox(height: 3),
                  Text(
                    '${formatDuration(record.durationSec)} · '
                    '${formatBytes(record.size)}'
                    '${record.height > 0 ? ' · ${record.width}×${record.height}' : ''}',
                    style: TextStyle(
                        fontSize: 11.5, color: scheme.onSurfaceVariant),
                  ),
                  Text(
                    record.path,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                        fontSize: 11, color: scheme.onSurfaceVariant),
                  ),
                  if (badges.isNotEmpty) ...[
                    const SizedBox(height: 5),
                    Wrap(spacing: 5, runSpacing: 5, children: badges),
                  ],
                ],
              ),
            ),
            if (Platform.isWindows)
              SmallIconButton(
                icon: Icons.folder_open_outlined,
                onPressed: () =>
                    Process.start('explorer.exe', ['/select,${record.path}']),
              ),
          ],
        ),
      ),
    );
  }

  Widget _historyInfo(HistoryMatch item) {
    final scheme = Theme.of(context).colorScheme;
    final old = item.history;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Wrap(spacing: 5, runSpacing: 5, children: [
          _badge(
            item.verdict == HistoryVerdict.confirmed
                ? tr('確認與舊影片重複')
                : tr('疑似與舊影片重複'),
            strong: item.verdict == HistoryVerdict.confirmed,
            danger: item.verdict != HistoryVerdict.confirmed,
          ),
          _badge(item.historyExists ? tr('舊檔還在') : tr('舊檔已刪除')),
          if (!old.denseComplete) _badge(tr('稀疏紀錄')),
        ]),
        const SizedBox(height: space8),
        Text(_matchLine(item.match),
            style: const TextStyle(fontSize: 12.5, height: 1.45)),
        const SizedBox(height: space4),
        Text(
          '${trf('舊紀錄：{0}', [old.name])}'
              '\n${formatDuration(old.durationSec)} · ${formatBytes(old.size)}'
              '${old.height > 0 ? ' · ${old.width}×${old.height}' : ''}\n'
              '${old.path}\n'
              '${trf('首次見到 {0} · 最後見到 {1}', [
                _dateLabel(old.effectiveFirstSeenMs),
                _dateLabel(old.lastSeenMs),
              ])}',
          style: TextStyle(
              fontSize: 11.5, height: 1.45, color: scheme.onSurfaceVariant),
        ),
      ],
    );
  }

}
