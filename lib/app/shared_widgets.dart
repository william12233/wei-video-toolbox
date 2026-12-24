/// Shared WMP-style controls: drawer rows (never dropdown
/// menus), switch rows, section titles, and the "?" help icon
/// that hugs its label and only appears where a technical
/// option genuinely needs explaining. Right edges align across
/// rows; ripple is clipped to the rounded corners.
library;

import 'package:material_ui/material_ui.dart';

import '../core/l10n.dart';
import 'design_tokens.dart';

class SectionTitle extends StatelessWidget {
  const SectionTitle(this.text, {super.key, this.helpText});
  final String text;
  final String? helpText;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Padding(
      padding: const EdgeInsets.only(bottom: space8),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Text(
            text,
            style: TextStyle(
              fontSize: 13,
              fontWeight: FontWeight.w600,
              color: scheme.onSurfaceVariant,
            ),
          ),
          if (helpText != null) HelpIcon(helpText!),
        ],
      ),
    );
  }
}

/// Small "?" that opens an explanation dialog. Sits directly
/// beside the label text (no reserved fixed-width slot).
class HelpIcon extends StatelessWidget {
  const HelpIcon(this.text, {super.key});
  final String text;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return InkWell(
      borderRadius: BorderRadius.circular(chipRadius),
      onTap: () => showDialog<void>(
        context: context,
        builder: (context) => AlertDialog(
          content: Text(tr(text)),
          actions: [
            TextButton(
              onPressed: () => Navigator.of(context).pop(),
              child: Text(tr('關閉')),
            ),
          ],
        ),
      ),
      child: Padding(
        padding: const EdgeInsets.all(3),
        child: Icon(Icons.help_outline, size: 14, color: scheme.outline),
      ),
    );
  }
}

/// A settings card with concentric corners: outer card radius
/// 14, inner controls inset by 6 with radius 8.
class SettingsCard extends StatelessWidget {
  const SettingsCard({super.key, required this.children});
  final List<Widget> children;

  @override
  Widget build(BuildContext context) {
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(cardInset),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: children,
        ),
      ),
    );
  }
}

/// Drawer row: label left, current value right, expands in
/// place to reveal the choices (never a native dropdown).
/// The selected choice is an accent container, no checkmark.
class DrawerRow<T> extends StatefulWidget {
  const DrawerRow({
    super.key,
    required this.label,
    required this.value,
    required this.options,
    required this.labelOf,
    required this.onChanged,
    this.helpText,
  });

  final String label;
  final T value;
  final List<T> options;
  final String Function(T) labelOf;
  final ValueChanged<T> onChanged;
  final String? helpText;

  @override
  State<DrawerRow<T>> createState() => _DrawerRowState<T>();
}

class _DrawerRowState<T> extends State<DrawerRow<T>> {
  bool _open = false;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        InkWell(
          borderRadius: BorderRadius.circular(innerRadius),
          onTap: () => setState(() => _open = !_open),
          child: Padding(
            padding: const EdgeInsets.symmetric(
              horizontal: space8,
              vertical: 9,
            ),
            child: Row(
              children: [
                Text(tr(widget.label), style: const TextStyle(fontSize: 13)),
                if (widget.helpText != null) HelpIcon(widget.helpText!),
                const Spacer(),
                Text(
                  widget.labelOf(widget.value),
                  style: TextStyle(
                    fontSize: 13,
                    color: scheme.onSurfaceVariant,
                  ),
                ),
                Icon(
                  _open ? Icons.expand_less : Icons.expand_more,
                  size: 18,
                  color: scheme.onSurfaceVariant,
                ),
              ],
            ),
          ),
        ),
        if (_open)
          Padding(
            padding: const EdgeInsets.fromLTRB(space8, 0, space8, space8),
            child: Wrap(
              spacing: space8,
              runSpacing: space8,
              children: [
                for (final option in widget.options)
                  _OptionChip(
                    label: widget.labelOf(option),
                    selected: option == widget.value,
                    onTap: () {
                      widget.onChanged(option);
                      setState(() => _open = false);
                    },
                  ),
              ],
            ),
          ),
      ],
    );
  }
}

class _OptionChip extends StatelessWidget {
  const _OptionChip({
    required this.label,
    required this.selected,
    required this.onTap,
  });
  final String label;
  final bool selected;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Material(
      color: selected
          ? scheme.primaryContainer
          : scheme.surfaceContainerHighest,
      borderRadius: BorderRadius.circular(innerRadius),
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        onTap: onTap,
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 7),
          child: Text(
            label,
            style: TextStyle(
              fontSize: 12.5,
              fontWeight: selected ? FontWeight.w600 : FontWeight.w400,
              color: selected ? scheme.onPrimaryContainer : scheme.onSurface,
            ),
          ),
        ),
      ),
    );
  }
}

/// On/off row: switch on the right edge, aligned with every
/// other row's right edge.
class SwitchRow extends StatelessWidget {
  const SwitchRow({
    super.key,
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
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: space8, vertical: 4),
      child: Row(
        children: [
          Text(tr(label), style: const TextStyle(fontSize: 13)),
          if (helpText != null) HelpIcon(helpText!),
          const Spacer(),
          Switch(value: value, onChanged: onChanged),
        ],
      ),
    );
  }
}

/// Small icon-only button (32px, icon 18). No tooltip, ever.
class SmallIconButton extends StatelessWidget {
  const SmallIconButton({
    super.key,
    required this.icon,
    required this.onPressed,
    this.color,
  });
  final IconData icon;
  final VoidCallback? onPressed;
  final Color? color;

  @override
  Widget build(BuildContext context) {
    return SizedBox(
      width: iconButtonSize,
      height: iconButtonSize,
      child: IconButton(
        icon: Icon(icon, size: 18, color: color),
        onPressed: onPressed,
        padding: EdgeInsets.zero,
        constraints: const BoxConstraints(),
      ),
    );
  }
}

/// Empty state: icon + one line + the next step. Never a blank
/// wall.
class EmptyState extends StatelessWidget {
  const EmptyState({super.key, required this.icon, required this.text});
  final IconData icon;
  final String text;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Center(
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(icon, size: 40, color: scheme.outline),
          const SizedBox(height: space12),
          Text(
            tr(text),
            style: TextStyle(fontSize: 13, color: scheme.onSurfaceVariant),
            textAlign: TextAlign.center,
          ),
        ],
      ),
    );
  }
}
