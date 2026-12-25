import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:wei_video_toolbox/app/theme.dart';
import 'package:wei_video_toolbox/core/jobs/job_queue.dart';
import 'package:wei_video_toolbox/core/settings/settings_store.dart';
import 'package:wei_video_toolbox/main.dart';

void main() {
  testWidgets('shell shows tools, coming-soon marks, and queue', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(1280, 800);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      WvtApp(settings: SettingsStore.inMemory(), jobs: JobQueue()),
    );
    await tester.pump();
    expect(find.text('封裝轉換'), findsWidgets);
    expect(find.text('MKV 軌道編輯'), findsWidgets);
    expect(find.text('尚未推出'), findsNWidgets(2));
    expect(find.text('工作佇列'), findsOneWidget);
    expect(find.text('沒有工作'), findsOneWidget);
    // Lossless cut is available and opens its real page.
    await tester.tap(find.text('無損剪輯'));
    await tester.pump();
    expect(find.text('開啟影片'), findsOneWidget);
    // Coming-soon tools are not tappable into a fake page.
    await tester.tap(find.text('重複檢查'));
    await tester.pump();
    expect(find.text('開啟影片'), findsOneWidget);
    // Switch to MKV tool.
    await tester.tap(find.text('MKV 軌道編輯').first);
    await tester.pump();
    expect(find.text('開始處理'), findsOneWidget);
  });

  test('theme uses mint accent on graphite', () {
    final theme = wvtTheme();
    expect(theme.colorScheme.primary, accentMint);
    expect(theme.tooltipTheme.triggerMode, TooltipTriggerMode.manual);
  });
}
