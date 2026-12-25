/// Update dialog: version + scrollable changelog bullets +
/// live download progress. Download only after user confirms;
/// SHA-256 failure cancels the install.
library;

import 'package:material_ui/material_ui.dart';

import '../core/crash_log.dart';
import '../core/l10n.dart';
import '../core/settings/settings_store.dart';
import '../core/update/update_service.dart';
import 'design_tokens.dart';

UpdateChannel channelOf(SettingsStore settings) =>
    settings.stringOf('updateChannel', 'stable') == 'preview'
        ? UpdateChannel.stableAndPreview
        : UpdateChannel.stable;

/// Check silently; show the dialog only when an update exists.
/// Used at startup (never while jobs are running — the caller
/// checks that).
Future<void> checkUpdateSilently(
  BuildContext context,
  SettingsStore settings,
) async {
  try {
    final release = await UpdateService.check(channelOf(settings));
    if (release == null || !context.mounted) return;
    await showUpdateDialog(context, release);
  } catch (e, st) {
    // Silent in the UI at startup; trace goes to the crash log.
    CrashLog.write('silent update check failed', e, st);
  }
}

/// Manual check from Settings: always shows a result.
Future<void> checkUpdateManually(
  BuildContext context,
  SettingsStore settings,
) async {
  showDialog<void>(
    context: context,
    barrierDismissible: false,
    builder: (context) => AlertDialog(
      content: Row(
        children: [
          const SizedBox(
            width: 18,
            height: 18,
            child: CircularProgressIndicator(strokeWidth: 2),
          ),
          const SizedBox(width: space12),
          Text(tr('檢查中…')),
        ],
      ),
    ),
  );
  try {
    final release = await UpdateService.check(channelOf(settings));
    if (!context.mounted) return;
    Navigator.of(context).pop();
    if (release == null) {
      await _message(context, tr('已是最新版本'));
    } else {
      await showUpdateDialog(context, release);
    }
  } catch (e, st) {
    CrashLog.write('manual update check failed', e, st);
    if (!context.mounted) return;
    Navigator.of(context).pop();
    await _message(context, tr('檢查更新失敗'));
  }
}

Future<void> _message(BuildContext context, String text) {
  return showDialog<void>(
    context: context,
    builder: (context) => AlertDialog(
      content: Text(text),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(context).pop(),
          child: Text(tr('關閉')),
        ),
      ],
    ),
  );
}

Future<void> showUpdateDialog(BuildContext context, ReleaseInfo release) {
  return showDialog<void>(
    context: context,
    builder: (context) => _UpdateDialog(release: release),
  );
}

class _UpdateDialog extends StatefulWidget {
  const _UpdateDialog({required this.release});
  final ReleaseInfo release;

  @override
  State<_UpdateDialog> createState() => _UpdateDialogState();
}

class _UpdateDialogState extends State<_UpdateDialog> {
  double? _progress;
  String? _status;
  bool _busy = false;

  Future<void> _download() async {
    setState(() {
      _busy = true;
      _progress = 0;
      _status = null;
    });
    try {
      final file = await UpdateService.downloadVerified(
        widget.release,
        onProgress: (f) => setState(() => _progress = f),
      );
      if (!mounted) return;
      setState(() => _status = tr('安裝中，程式即將關閉…'));
      await UpdateService.installAndExit(file);
    } catch (e, st) {
      CrashLog.write('update download/install failed', e, st);
      if (!mounted) return;
      setState(() {
        _busy = false;
        _progress = null;
        _status = tr('下載檔案驗證失敗，已取消安裝');
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final release = widget.release;
    return AlertDialog(
      title: Row(
        children: [
          Expanded(child: Text(trf('有新版本 {0}', [release.version]))),
          if (release.isPreview)
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
              decoration: BoxDecoration(
                color: scheme.primaryContainer,
                borderRadius: BorderRadius.circular(chipRadius),
              ),
              child: Text(
                tr('預覽版'),
                style: TextStyle(
                  fontSize: 11.5,
                  color: scheme.onPrimaryContainer,
                ),
              ),
            ),
        ],
      ),
      content: SizedBox(
        width: 440,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            ConstrainedBox(
              constraints: const BoxConstraints(maxHeight: 260),
              child: SingleChildScrollView(
                child: Text(
                  release.notes.trim(),
                  style: const TextStyle(fontSize: 12.5, height: 1.5),
                ),
              ),
            ),
            if (_progress != null) ...[
              const SizedBox(height: space12),
              LinearProgressIndicator(value: _progress),
              const SizedBox(height: space4),
              Text(
                trf('下載中 {0}%', [(_progress! * 100).round()]),
                style: TextStyle(fontSize: 12, color: scheme.onSurfaceVariant),
              ),
            ],
            if (_status != null) ...[
              const SizedBox(height: space8),
              Text(
                _status!,
                style: TextStyle(fontSize: 12.5, color: scheme.error),
              ),
            ],
          ],
        ),
      ),
      actions: [
        TextButton(
          onPressed: _busy ? null : () => Navigator.of(context).pop(),
          child: Text(tr('關閉')),
        ),
        FilledButton(
          onPressed: _busy ? null : _download,
          child: Text(tr('下載更新')),
        ),
      ],
    );
  }
}
