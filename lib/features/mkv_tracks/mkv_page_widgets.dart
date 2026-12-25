/// Language picker and flag toggle rows for the MKV track
/// editor (part of mkv_page.dart).
part of 'mkv_page.dart';

class _LanguagePicker extends StatelessWidget {
  const _LanguagePicker({required this.value, required this.onChanged});
  final String value;
  final ValueChanged<String> onChanged;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final options = commonLanguages.contains(value)
        ? commonLanguages
        : [value, ...commonLanguages];
    return PopupMenuButton<String>(
      initialValue: value,
      onSelected: onChanged,
      itemBuilder: (context) => [
        for (final code in options)
          PopupMenuItem<String>(
            value: code,
            height: 34,
            child: Text(
              languageDisplayName(code),
              style: const TextStyle(fontSize: 12.5),
            ),
          ),
      ],
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 7),
        decoration: BoxDecoration(
          color: scheme.surfaceContainerHighest,
          borderRadius: BorderRadius.circular(innerRadius),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Text(
              languageDisplayName(value),
              style: const TextStyle(fontSize: 12.5),
            ),
            Icon(Icons.expand_more, size: 15, color: scheme.onSurfaceVariant),
          ],
        ),
      ),
    );
  }
}

/// Localized display name for a language code. The code itself
/// is what gets written into the file.
String languageDisplayName(String code) {
  return switch (code) {
    'und' => tr('未指定'),
    'zh-TW' => tr('繁體中文'),
    'zh-CN' => tr('簡體中文'),
    'ja' => tr('日文'),
    'en' => tr('英文'),
    'ko' => tr('韓文'),
    'yue' => tr('粵語'),
    'fr' => tr('法文'),
    'de' => tr('德文'),
    'es' => tr('西班牙文'),
    'pt' => tr('葡萄牙文'),
    'ru' => tr('俄文'),
    'it' => tr('義大利文'),
    'th' => tr('泰文'),
    'vi' => tr('越南文'),
    'id' => tr('印尼文'),
    'ms' => tr('馬來文'),
    'hi' => tr('印地文'),
    'ar' => tr('阿拉伯文'),
    _ => code,
  };
}

class _FlagToggle extends StatelessWidget {
  const _FlagToggle({
    required this.label,
    required this.value,
    required this.onChanged,
    this.helpText,
  });
  final String label;
  final bool value;
  final ValueChanged<bool> onChanged;
  final String? helpText;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        Material(
          color:
              value ? scheme.primaryContainer : scheme.surfaceContainerHighest,
          borderRadius: BorderRadius.circular(chipRadius),
          clipBehavior: Clip.antiAlias,
          child: InkWell(
            onTap: () => onChanged(!value),
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 5),
              child: Text(
                label,
                style: TextStyle(
                  fontSize: 11.5,
                  fontWeight: value ? FontWeight.w600 : FontWeight.w400,
                  color: value
                      ? scheme.onPrimaryContainer
                      : scheme.onSurfaceVariant,
                ),
              ),
            ),
          ),
        ),
        if (helpText != null) HelpIcon(helpText!),
        const SizedBox(width: 4),
      ],
    );
  }
}
