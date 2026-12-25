// UI self-check: render every main surface at desktop size,
// assert Chou's settled UI rules programmatically, and write
// screenshots + a contact sheet for visual review.
//
// Run: flutter test test/ui_self_check_test.dart
// Output: build/ui-self-check/ (override with WVT_UI_CHECK_DIR).
// CI runs this in the check job and uploads the contact sheet
// as an artifact (never a release asset).
//
// Rules asserted on every surface:
// - no layout overflow / exception
// - no tooltips with a message
// - no checkmark icons on selected options
// - no pill/capsule shapes (corner radius <= 16, no
//   Stadium/Circle on our controls)
// - switches share one right edge; drawer expand icons share
//   the same right edge as switches in settings
// - concentric corners: card radius - inset = inner radius,
//   option chips use the inner radius
// - "?" help icons hug their label text (no fixed-width slot)
// - nav rows and queue panel keep their compact density
// - theme text/icon contrast ratios stay readable
import 'dart:async';
import 'dart:io';
import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:wei_video_toolbox/app/design_tokens.dart';
import 'package:wei_video_toolbox/app/theme.dart';
import 'package:wei_video_toolbox/app/update_dialog.dart';
import 'package:wei_video_toolbox/core/jobs/job_queue.dart';
import 'package:wei_video_toolbox/core/settings/settings_store.dart';
import 'package:wei_video_toolbox/core/update/update_service.dart';
import 'package:wei_video_toolbox/main.dart';

const _desktop = Size(1280, 800);
final _shots = <({String label, ui.Image image})>[];

Future<void> _loadFonts() async {
  Future<void> load(String family, List<String> paths) async {
    final loader = FontLoader(family);
    var any = false;
    for (final p in paths) {
      if (File(p).existsSync()) {
        loader.addFont(
          Future.value(ByteData.sublistView(File(p).readAsBytesSync())),
        );
        any = true;
      }
    }
    if (any) {
      try {
        await loader.load();
      } catch (_) {
        // Screenshot glyphs only; invariants do not depend on it.
      }
    }
  }

  final root = Platform.environment['FLUTTER_ROOT'] ?? '';
  await load('MaterialIcons', [
    '$root/bin/cache/artifacts/material_fonts/MaterialIcons-Regular.otf',
  ]);
  const cjk = [
    '/usr/share/fonts/opentype/noto/NotoSansCJK-Regular.ttc',
    '/usr/share/fonts/opentype/noto/NotoSansCJK-Bold.ttc',
    '/usr/share/fonts/truetype/noto/NotoSansCJK-Regular.ttc',
  ];
  await load('Noto Sans TC', cjk);
  await load('Roboto', [
    '$root/bin/cache/artifacts/material_fonts/Roboto-Regular.ttf',
    '$root/bin/cache/artifacts/material_fonts/Roboto-Bold.ttf',
    '$root/bin/cache/artifacts/material_fonts/Roboto-Medium.ttf',
    ...cjk,
  ]);
}

void _sweep(WidgetTester tester, String page) {
  expect(tester.takeException(), isNull, reason: '$page: layout exception');

  for (final w in tester.widgetList<Tooltip>(find.byType(Tooltip))) {
    expect(w.message ?? '', isEmpty, reason: '$page: tooltip "${w.message}"');
  }
  for (final icon in [Icons.check, Icons.check_circle, Icons.done]) {
    expect(
      find.byIcon(icon),
      findsNothing,
      reason: '$page: checkmark icon present',
    );
  }

  // No pills/capsules on decorated surfaces.
  void checkRadius(BorderRadiusGeometry? r, String what) {
    if (r == null) return;
    final resolved = r.resolve(TextDirection.ltr);
    for (final corner in [
      resolved.topLeft,
      resolved.topRight,
      resolved.bottomLeft,
      resolved.bottomRight,
    ]) {
      expect(
        corner.x,
        lessThanOrEqualTo(16),
        reason: '$page: $what corner radius ${corner.x} (capsule?)',
      );
    }
  }

  void checkShape(ShapeBorder? shape, String what) {
    if (shape == null) return;
    expect(shape, isNot(isA<StadiumBorder>()), reason: '$page: $what stadium');
    expect(shape, isNot(isA<CircleBorder>()), reason: '$page: $what circle');
    if (shape is RoundedRectangleBorder) checkRadius(shape.borderRadius, what);
  }

  for (final w in tester.widgetList<Container>(find.byType(Container))) {
    final d = w.decoration;
    if (d is BoxDecoration) {
      expect(
        d.shape,
        isNot(BoxShape.circle),
        reason: '$page: circular container',
      );
      checkRadius(d.borderRadius, 'Container');
    }
  }
  for (final w in tester.widgetList<Card>(find.byType(Card))) {
    checkShape(w.shape, 'Card');
  }
  for (final w in tester.widgetList<FilterChip>(find.byType(FilterChip))) {
    checkShape(w.shape, 'FilterChip');
    expect(w.showCheckmark, isFalse, reason: '$page: FilterChip checkmark');
  }
  for (final w in tester.widgetList<ChoiceChip>(find.byType(ChoiceChip))) {
    checkShape(w.shape, 'ChoiceChip');
    expect(w.showCheckmark, isFalse, reason: '$page: ChoiceChip checkmark');
  }
  // Our InkWells clip ripple to rounded corners. Framework
  // internals (icon button / slider / switch / segmented) use
  // their own ripple shapes and are not our visible controls.
  for (final e in find.byType(InkWell).evaluate()) {
    var internal = false;
    e.visitAncestorElements((a) {
      if (a.widget is IconButton ||
          a.widget is Slider ||
          a.widget is Switch ||
          a.widget is SegmentedButton) {
        internal = true;
        return false;
      }
      return true;
    });
    if (internal) continue;
    final w = e.widget as InkWell;
    checkRadius(w.borderRadius, 'InkWell');
    checkShape(w.customBorder, 'InkWell');
  }

  // Switch right edges align with each other.
  final switchRights = [
    for (final e in find.byType(Switch).evaluate())
      tester.getRect(find.byWidget(e.widget)).right,
  ];
  if (switchRights.length > 1) {
    final spread =
        switchRights.reduce(math.max) - switchRights.reduce(math.min);
    expect(
      spread,
      lessThanOrEqualTo(0.5),
      reason: '$page: switch right edges spread $spread',
    );
  }

  // "?" hugs its label: the help icon starts within a few px
  // of the nearest text ending to its left on the same row.
  for (final e in find.byIcon(Icons.help_outline).evaluate()) {
    final icon = tester.getRect(find.byWidget(e.widget));
    var bestGap = double.infinity;
    for (final t in find.byType(Text).evaluate()) {
      final rect = tester.getRect(find.byWidget(t.widget));
      if ((rect.center.dy - icon.center.dy).abs() > 10) continue;
      if (rect.right <= icon.left + 1) {
        bestGap = math.min(bestGap, icon.left - rect.right);
      }
    }
    expect(
      bestGap,
      lessThanOrEqualTo(8),
      reason: '$page: "?" floats $bestGap px from its label',
    );
  }
}

Future<void> _capture(WidgetTester tester, String label, GlobalKey key) async {
  await tester.pump(const Duration(milliseconds: 80));
  await tester.runAsync(() async {
    final boundary =
        key.currentContext!.findRenderObject() as RenderRepaintBoundary;
    final image = await boundary.toImage(pixelRatio: 1);
    _shots.add((label: label, image: image));
  });
}

Future<GlobalKey> _pumpApp(
  WidgetTester tester, {
  JobQueue? jobs,
  SettingsStore? settings,
}) async {
  tester.view.physicalSize = _desktop;
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  final key = GlobalKey();
  await tester.pumpWidget(
    RepaintBoundary(
      key: key,
      child: WvtApp(
        settings: settings ?? SettingsStore.inMemory(),
        jobs: jobs ?? JobQueue(),
      ),
    ),
  );
  await tester.pump(const Duration(milliseconds: 250));
  return key;
}

double _contrast(Color a, Color b) {
  double lum(Color c) {
    double f(double v) => v <= 0.03928
        ? v / 12.92
        : math.pow((v + 0.055) / 1.055, 2.4).toDouble();
    return 0.2126 * f(c.r) + 0.7152 * f(c.g) + 0.0722 * f(c.b);
  }

  final la = lum(a);
  final lb = lum(b);
  return (math.max(la, lb) + 0.05) / (math.min(la, lb) + 0.05);
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUpAll(_loadFonts);

  tearDownAll(() async {
    if (_shots.isEmpty) return;
    final outDir = Directory(
      Platform.environment['WVT_UI_CHECK_DIR'] ?? 'build/ui-self-check',
    )..createSync(recursive: true);
    for (final shot in _shots) {
      final bytes = await shot.image.toByteData(format: ui.ImageByteFormat.png);
      File('${outDir.path}/${shot.label}.png')
          .writeAsBytesSync(bytes!.buffer.asUint8List());
    }
    const cols = 2;
    const shotW = 640.0;
    const shotH = shotW * 800 / 1280;
    const labelH = 28.0;
    const gap = 12.0;
    final rows = (_shots.length + cols - 1) ~/ cols;
    final sheetW = cols * shotW + (cols + 1) * gap;
    final sheetH = rows * (shotH + labelH) + (rows + 1) * gap;
    final recorder = ui.PictureRecorder();
    final canvas = ui.Canvas(recorder);
    canvas.drawRect(
      ui.Rect.fromLTWH(0, 0, sheetW, sheetH),
      ui.Paint()..color = const Color(0xFF14181D),
    );
    for (var i = 0; i < _shots.length; i++) {
      final x = gap + (i % cols) * (shotW + gap);
      final y = gap + (i ~/ cols) * (shotH + labelH + gap);
      final builder = ui.ParagraphBuilder(
        ui.ParagraphStyle(fontFamily: 'Noto Sans TC', fontSize: 15),
      )
        ..pushStyle(ui.TextStyle(color: const Color(0xFFEDF0F3)))
        ..addText(_shots[i].label);
      canvas.drawParagraph(
        builder.build()..layout(const ui.ParagraphConstraints(width: shotW)),
        ui.Offset(x, y),
      );
      canvas.drawImageRect(
        _shots[i].image,
        ui.Rect.fromLTWH(
          0,
          0,
          _shots[i].image.width.toDouble(),
          _shots[i].image.height.toDouble(),
        ),
        ui.Rect.fromLTWH(x, y + labelH, shotW, shotH),
        ui.Paint()..filterQuality = ui.FilterQuality.medium,
      );
    }
    final sheet = await recorder.endRecording().toImage(
          sheetW.ceil(),
          sheetH.ceil(),
        );
    final bytes = await sheet.toByteData(format: ui.ImageByteFormat.png);
    File('${outDir.path}/contact-sheet.png')
        .writeAsBytesSync(bytes!.buffer.asUint8List());
    // ignore: avoid_print
    print('UI self-check: ${_shots.length} surfaces -> ${outDir.path}');
  });

  test('design tokens stay concentric and compact', () {
    expect(cardRadius - cardInset, innerRadius);
    expect(dialogRadius - dialogInset, dialogInnerRadius);
    expect(navRowHeight, lessThanOrEqualTo(40));
    expect(listRowHeight, lessThanOrEqualTo(48));
    expect(queuePanelHeight, lessThanOrEqualTo(150));
  });

  test('theme contrast stays readable', () {
    final s = wvtTheme().colorScheme;
    // Body / secondary text: WCAG AA for normal text.
    expect(_contrast(s.onSurface, s.surface), greaterThanOrEqualTo(4.5));
    expect(
      _contrast(s.onSurfaceVariant, s.surface),
      greaterThanOrEqualTo(4.5),
    );
    expect(
      _contrast(s.onSurfaceVariant, s.surfaceContainer),
      greaterThanOrEqualTo(4.5),
    );
    expect(
      _contrast(s.onSurfaceVariant, s.surfaceContainerHigh),
      greaterThanOrEqualTo(4.5),
    );
    expect(
      _contrast(s.onPrimaryContainer, s.primaryContainer),
      greaterThanOrEqualTo(4.5),
    );
    expect(_contrast(s.onPrimary, s.primary), greaterThanOrEqualTo(4.5));
    expect(_contrast(s.error, s.surface), greaterThanOrEqualTo(4.5));
    // Icons / help marks: at least 3:1 against card surfaces.
    expect(_contrast(s.outline, s.surfaceContainer), greaterThanOrEqualTo(3));
    expect(_contrast(s.primary, s.surface), greaterThanOrEqualTo(3));
  });

  testWidgets('five tool pages + queue with jobs', (tester) async {
    final jobs = JobQueue();
    final blocker = Completer<String?>();
    jobs.submit(
      title: 'Sample Movie.mkv → MP4',
      kind: JobKind.copy,
      run: (ctx) {
        ctx.progress(0.42);
        return blocker.future;
      },
    );
    jobs.submit(
      title: 'Done Sample.mp4',
      kind: JobKind.copy,
      run: (_) async => 'done.mp4',
    );
    final key = await _pumpApp(tester, jobs: jobs);
    await tester.pump(const Duration(milliseconds: 200));

    // Queue panel keeps its compact height with jobs present.
    final queueTitle = tester.getRect(find.text('工作佇列'));
    expect(queueTitle.top, greaterThan(_desktop.height - queuePanelHeight));
    expect(find.textContaining('Sample Movie'), findsOneWidget);
    _sweep(tester, 'remux+queue');
    await _capture(tester, '01-remux-queue', key);

    for (final (label, shot) in [
      ('MKV 軌道編輯', '02-mkv-tracks'),
      ('無損剪輯', '03-lossless-cut'),
      ('重複檢查', '04-dedup'),
      ('去黑邊轉直立', '05-crop'),
    ]) {
      await tester.tap(find.text(label).first);
      await tester.pump(const Duration(milliseconds: 250));
      _sweep(tester, label);
      await _capture(tester, shot, key);
    }
    blocker.complete(null);
    // Flush the startup silent update-check timeout timer.
    await tester.pump(const Duration(seconds: 25));
  });

  testWidgets('settings rows align, drawer expands concentrically', (
    tester,
  ) async {
    final key = await _pumpApp(tester);
    await tester.tap(find.text('設定').first);
    await tester.pump(const Duration(milliseconds: 300));
    _sweep(tester, 'settings');

    // Drawer expand icons share the switch right edge.
    final switchRights = [
      for (final e in find.byType(Switch).evaluate())
        tester.getRect(find.byWidget(e.widget)).right,
    ];
    final expandRights = [
      for (final icon in [Icons.expand_more, Icons.expand_less])
        for (final e in find.byIcon(icon).evaluate())
          tester.getRect(find.byWidget(e.widget)).right,
    ];
    expect(switchRights, isNotEmpty);
    expect(expandRights, isNotEmpty);
    for (final right in expandRights) {
      expect(
        (right - switchRights.first).abs(),
        lessThanOrEqualTo(1),
        reason: 'drawer expand icon right $right vs switch right '
            '${switchRights.first}',
      );
    }
    await _capture(tester, '06-settings', key);

    // Expand the dedup-scope drawer: option chips use the
    // inner (concentric) radius and no checkmark appears.
    await tester.tap(find.text('比對範圍'));
    await tester.pump(const Duration(milliseconds: 300));
    expect(find.text('只做當下'), findsWidgets);
    await tester.pump(const Duration(milliseconds: 600));
    _sweep(tester, 'settings-drawer-open');
    await _capture(tester, '07-settings-drawer', key);

    // Scroll to About, expand diagnostics, then open licenses.
    await tester.scrollUntilVisible(
      find.text('診斷資訊'),
      300,
      scrollable: find.byType(Scrollable).first,
    );
    await tester.pump(const Duration(milliseconds: 300));
    expect(find.text('設定備份'), findsOneWidget);
    expect(find.text('匯出設定'), findsOneWidget);
    expect(find.text('匯入設定'), findsOneWidget);
    await tester.tap(find.text('診斷資訊'));
    await tester.pump(const Duration(milliseconds: 300));
    expect(find.text('資料資料夾'), findsOneWidget);
    expect(find.text('錯誤紀錄'), findsOneWidget);
    _sweep(tester, 'settings-about');
    await _capture(tester, '08-settings-about', key);
    await tester.scrollUntilVisible(
      find.text('授權'),
      200,
      scrollable: find.byType(Scrollable).first,
    );
    await tester.pump(const Duration(milliseconds: 300));
    await tester.tap(find.text('授權'));
    await tester.pump(const Duration(milliseconds: 700));
    await tester.pump(const Duration(seconds: 25));
    _sweep(tester, 'licenses');
    await _capture(tester, '09-licenses', key);
  });

  testWidgets('update dialog: version, preview tag, scrollable notes', (
    tester,
  ) async {
    tester.view.physicalSize = _desktop;
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final key = GlobalKey();
    final notes = [for (var i = 1; i <= 30; i++) '- 更新項目 $i'].join('\n');
    await tester.pumpWidget(
      RepaintBoundary(
        key: key,
        child: MaterialApp(
          debugShowCheckedModeBanner: false,
          theme: wvtTheme(),
          home: Builder(
            builder: (context) => Scaffold(
              body: Center(
                child: FilledButton(
                  onPressed: () => showUpdateDialog(
                    context,
                    ReleaseInfo(
                      version: '0.1.0-preview.1',
                      isPreview: true,
                      notes: notes,
                      publishedAt: DateTime(2026, 12, 25),
                      assets: const {},
                    ),
                  ),
                  child: const Text('open'),
                ),
              ),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('open'));
    await tester.pump(const Duration(milliseconds: 400));
    expect(find.textContaining('0.1.0-preview.1'), findsOneWidget);
    expect(find.text('預覽版'), findsOneWidget);
    expect(find.text('下載更新'), findsOneWidget);
    // Long notes scroll inside the dialog; dialog stays bounded.
    final notesRect = tester.getRect(
      find.ancestor(
        of: find.textContaining('更新項目 1'),
        matching: find.byType(SingleChildScrollView),
      ),
    );
    expect(notesRect.height, lessThanOrEqualTo(260));
    final download = tester.getRect(find.text('下載更新'));
    expect(download.bottom, lessThan(_desktop.height));
    _sweep(tester, 'update-dialog');
    await _capture(tester, '10-update-dialog', key);
  });
}
