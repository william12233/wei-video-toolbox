import 'dart:ui' as ui;

import '../l10n_strings.dart';

/// UI language. [system] follows the device locale; the app
/// default (never chosen) is Traditional Chinese.
enum AppLanguage { system, zhTw, en }

/// Gettext-style localization (same approach as WMP): the
/// Traditional Chinese source string is the key, translations
/// live in ARB files under lib/l10n/ and are compiled into
/// l10n_strings.dart by tool/gen_l10n.py. Display text must go
/// through [tr]/[trf]; no hard-coded display strings elsewhere
/// (CI enforces this with tool/check_l10n.py).
class L10n {
  L10n._();

  static AppLanguage _language = AppLanguage.zhTw;

  static AppLanguage get language => _language;

  static AppLanguage resolve(AppLanguage choice, [ui.Locale? device]) {
    if (choice != AppLanguage.system) return choice;
    final locale = device ?? ui.PlatformDispatcher.instance.locale;
    return locale.languageCode == 'en' ? AppLanguage.en : AppLanguage.zhTw;
  }

  static void setLanguage(AppLanguage choice) {
    _language = resolve(choice);
  }

  static ui.Locale get locale => _language == AppLanguage.en
      ? const ui.Locale('en')
      : const ui.Locale('zh', 'TW');

  static String translate(String source) {
    if (_language == AppLanguage.en) return enStrings[source] ?? source;
    return source;
  }
}

/// Translate a display string (source = Traditional Chinese).
String tr(String source) => L10n.translate(source);

/// Translate a template with `{0}`, `{1}`… placeholders.
String trf(String source, List<Object?> args) {
  var out = L10n.translate(source);
  for (var i = 0; i < args.length; i++) {
    out = out.replaceAll('{$i}', '${args[i]}');
  }
  return out;
}
