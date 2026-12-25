/// WVT entry point. This file only wires modules together.
/// Module map: docs/architecture.md. New feature code goes in
/// its feature module, never here.
library;

import 'dart:async';

import 'package:material_ui/material_ui.dart';
import 'package:media_kit/media_kit.dart';

import 'app/home_shell.dart';
import 'app/theme.dart';
import 'core/crash_log.dart';
import 'core/jobs/job_queue.dart';
import 'core/l10n.dart';
import 'core/settings/settings_store.dart';

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  try {
    MediaKit.ensureInitialized();
  } catch (e, st) {
    // Preview (libmpv) failing to start must not block the
    // other tools; the preview page shows its error state.
    CrashLog.write('MediaKit.ensureInitialized', e, st);
  }
  FlutterError.onError = (details) {
    CrashLog.write('FlutterError', details.exception, details.stack);
    FlutterError.presentError(details);
  };
  final settings = await SettingsStore.load();
  L10n.setLanguage(switch (settings.stringOf('language', 'zhTw')) {
    'system' => AppLanguage.system,
    'en' => AppLanguage.en,
    _ => AppLanguage.zhTw,
  });
  final jobs = JobQueue(
    copyConcurrency: settings.intOf('copyConcurrency', 2),
    encodeConcurrency: settings.intOf('encodeConcurrency', 1),
  );
  runZonedGuarded(
    () => runApp(WvtApp(settings: settings, jobs: jobs)),
    (error, stack) => CrashLog.write('Uncaught', error, stack),
  );
}

class WvtApp extends StatefulWidget {
  const WvtApp({super.key, required this.settings, required this.jobs});
  final SettingsStore settings;
  final JobQueue jobs;

  @override
  State<WvtApp> createState() => _WvtAppState();
}

class _WvtAppState extends State<WvtApp> {
  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      title: 'Wei Video Toolbox',
      debugShowCheckedModeBanner: false,
      theme: wvtTheme(),
      locale: L10n.locale,
      supportedLocales: const [Locale('zh', 'TW'), Locale('en')],
      localizationsDelegates: GlobalMaterialLocalizations.delegates,
      home: HomeShell(
        settings: widget.settings,
        jobs: widget.jobs,
        onLanguageChanged: () => setState(() {}),
      ),
    );
  }
}
