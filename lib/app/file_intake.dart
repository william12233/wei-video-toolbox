/// Shared file intake controls: add files / add folder buttons
/// and the output-folder selector every tool uses the same way.
library;

import 'package:file_picker/file_picker.dart';
import 'package:material_ui/material_ui.dart';

import '../core/fs/output_naming.dart';
import '../core/l10n.dart';
import 'design_tokens.dart';
import 'shared_widgets.dart';

Future<List<String>> pickFiles(List<String> extensions) async {
  final files = await FilePicker.pickFiles(
    type: FileType.custom,
    allowedExtensions: extensions,
  );
  return [
    for (final f in files)
      if (f.path != null) f.path!
  ];
}

Future<String?> pickFolder() async {
  final uri = await FilePicker.pickDirectory();
  return uri?.toFilePath();
}

class IntakeButtons extends StatelessWidget {
  const IntakeButtons({
    super.key,
    required this.onAddFiles,
    required this.onAddFolder,
    this.onClear,
    this.extra = const [],
  });

  final VoidCallback onAddFiles;
  final VoidCallback onAddFolder;
  final VoidCallback? onClear;
  final List<Widget> extra;

  @override
  Widget build(BuildContext context) {
    return Wrap(
      spacing: space8,
      runSpacing: space8,
      crossAxisAlignment: WrapCrossAlignment.center,
      children: [
        FilledButton.tonalIcon(
          onPressed: onAddFiles,
          icon: const Icon(Icons.note_add_outlined, size: 17),
          label: Text(tr('加入檔案')),
        ),
        FilledButton.tonalIcon(
          onPressed: onAddFolder,
          icon: const Icon(Icons.folder_open_outlined, size: 17),
          label: Text(tr('加入資料夾')),
        ),
        ...extra,
        if (onClear != null)
          TextButton(
            onPressed: onClear,
            child: Text(tr('全部清除')),
          ),
      ],
    );
  }
}

/// Output location: same folder as source, or a custom folder.
/// [customDir] null means same-folder mode.
class OutputFolderRow extends StatelessWidget {
  const OutputFolderRow({
    super.key,
    required this.customDir,
    required this.onChanged,
  });

  final String? customDir;
  final ValueChanged<String?> onChanged;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Row(
      children: [
        Text(tr('輸出資料夾'), style: const TextStyle(fontSize: 13)),
        const SizedBox(width: space12),
        SegmentedButton<bool>(
          showSelectedIcon: false,
          segments: [
            ButtonSegment(value: false, label: Text(tr('與來源相同資料夾'))),
            ButtonSegment(value: true, label: Text(tr('自訂資料夾'))),
          ],
          selected: {customDir != null},
          onSelectionChanged: (selection) async {
            if (selection.first) {
              final dir = await pickFolder();
              if (dir != null) onChanged(dir);
            } else {
              onChanged(null);
            }
          },
        ),
        if (customDir != null) ...[
          const SizedBox(width: space8),
          Expanded(
            child: Text(
              customDir!,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(fontSize: 12, color: scheme.onSurfaceVariant),
            ),
          ),
          SmallIconButton(
            icon: Icons.folder_open_outlined,
            onPressed: () async {
              final dir = await pickFolder();
              if (dir != null) onChanged(dir);
            },
          ),
        ],
      ],
    );
  }
}

/// Resolve the output directory for one source file.
String outputDirFor(String sourcePath, String? customDir) =>
    customDir ?? dirName(sourcePath);
