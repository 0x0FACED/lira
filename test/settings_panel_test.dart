import 'dart:convert';

import 'package:epub_engine/epub_engine.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:intl/intl.dart';
import 'package:lira/core/theme/app_theme.dart';
import 'package:lira/features/settings/data/reader_theme_catalog.dart';
import 'package:lira/features/settings/data/settings_provider.dart';
import 'package:lira/features/settings/presentation/settings_panel.dart';
import 'package:lira/features/settings/presentation/settings_screen.dart';
import 'package:lira/l10n/app_localizations.dart';
import 'package:package_info_plus/package_info_plus.dart';
import 'package:shared_preferences/shared_preferences.dart';

Future<ProviderContainer> _openSettings(
  WidgetTester tester, {
  required ReaderSettings settings,
  Locale locale = const Locale('en'),
  Size size = const Size(1200, 1000),
  Size? panelSize,
  double textScale = 1,
}) async {
  tester.view.devicePixelRatio = 1;
  tester.view.physicalSize = size;
  addTearDown(tester.view.resetDevicePixelRatio);
  addTearDown(tester.view.resetPhysicalSize);
  SharedPreferences.setMockInitialValues({
    'reader_settings': jsonEncode(settings.toJson()),
  });
  final prefs = await SharedPreferences.getInstance();
  await tester.pumpWidget(
    ProviderScope(
      overrides: [
        readerSettingsProvider.overrideWith(
          (ref) => ReaderSettingsNotifier(prefs),
        ),
      ],
      child: MaterialApp(
        locale: locale,
        theme: AppTheme.lightTheme,
        builder: (context, child) => MediaQuery(
          data: MediaQuery.of(
            context,
          ).copyWith(textScaler: TextScaler.linear(textScale)),
          child: child!,
        ),
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        home: Scaffold(
          body: Align(
            alignment: Alignment.topLeft,
            child: SizedBox(
              width: panelSize?.width,
              height: panelSize?.height,
              child: const SettingsPanel(),
            ),
          ),
        ),
      ),
    ),
  );
  await tester.pumpAndSettle();
  return ProviderScope.containerOf(tester.element(find.byType(SettingsPanel)));
}

Finder _sliderFinder(String label) => find.descendant(
  of: find.byWidgetPredicate(
    (widget) => widget is Semantics && widget.properties.label == label,
  ),
  matching: find.byType(Slider),
);

Slider _slider(WidgetTester tester, String label) =>
    tester.widget<Slider>(_sliderFinder(label));

DropdownButton<String> _fontSelector(WidgetTester tester) =>
    tester.widget<DropdownButton<String>>(find.byType(DropdownButton<String>));

Future<void> _selectCategory(WidgetTester tester, String label) async {
  final category = find.text(label);
  await tester.ensureVisible(category);
  await tester.tap(category);
  await tester.pumpAndSettle();
}

void main() {
  test(
    'legacy settings keep full page height and round-trip custom height',
    () {
      final legacy = ReaderSettings.fromJson({
        'fontSize': 22.0,
        'readingMode': 'horizontal',
      });
      expect(legacy.pageHeightFraction, 1);
      expect(legacy.fontSize, 22);
      expect(legacy.readingMode, ReadingMode.horizontal);
      final custom = legacy.copyWith(pageHeightFraction: 0.8);
      expect(ReaderSettings.fromJson(custom.toJson()), custom);
    },
  );

  test('page number defaults and all positions round-trip', () {
    final legacy = ReaderSettings.fromJson({'fontSize': 22.0});
    expect(legacy.showPageNumber, isTrue);
    expect(legacy.pageNumberAlignment, ReaderPageNumberAlignment.center);
    for (final alignment in ReaderPageNumberAlignment.values) {
      for (final show in [false, true]) {
        final custom = legacy.copyWith(
          showPageNumber: show,
          pageNumberAlignment: alignment,
        );
        expect(ReaderSettings.fromJson(custom.toJson()), custom);
      }
    }
  });

  for (final locale in [const Locale('en'), const Locale('ru')]) {
    testWidgets(
      'page height is adjustable and persisted on a narrow phone in $locale',
      (tester) async {
        final russian = locale.languageCode == 'ru';
        final label = russian ? 'Высота страницы' : 'Page height';
        final horizontal = russian ? 'Горизонтально' : 'Horizontal';
        final vertical = russian ? 'Вертикально' : 'Vertical';
        final percent = NumberFormat.percentPattern(locale.toLanguageTag());
        final container = await _openSettings(
          tester,
          locale: locale,
          settings: const ReaderSettings(fontSize: 22),
          size: const Size(320, 640),
          panelSize: const Size(320, 440),
          textScale: 1.6,
        );
        await _selectCategory(tester, russian ? 'Макет' : 'Layout');
        expect(_sliderFinder(label), findsNothing);
        await tester.tap(find.text(horizontal));
        await tester.pumpAndSettle();
        final slider = _sliderFinder(label);
        await tester.ensureVisible(slider);
        expect(_slider(tester, label).min, 0.65);
        expect(_slider(tester, label).max, 1);
        expect(_slider(tester, label).label, percent.format(1));
        final gesture = await tester.startGesture(tester.getCenter(slider));
        await gesture.moveBy(const Offset(-400, 0));
        await tester.pump();
        expect(container.read(readerSettingsProvider).pageHeightFraction, 0.65);
        expect(_slider(tester, label).label, percent.format(0.65));
        await gesture.up();
        await tester.pumpAndSettle();
        expect(container.read(readerSettingsProvider).fontSize, 22);
        await container.read(readerSettingsProvider.notifier).flush();
        final prefs = await SharedPreferences.getInstance();
        expect(
          ReaderSettings.fromJson(
            jsonDecode(prefs.getString('reader_settings')!),
          ).pageHeightFraction,
          0.65,
        );
        await tester.ensureVisible(find.text(vertical));
        await tester.tap(find.text(vertical));
        await tester.pumpAndSettle();
        expect(_sliderFinder(label), findsNothing);
        await tester.tap(find.text(horizontal));
        await tester.pumpAndSettle();
        expect(_slider(tester, label).value, 0.65);
        expect(tester.takeException(), isNull);
      },
    );
    testWidgets(
      'page number controls are compact, conditional and persisted in $locale',
      (tester) async {
        final russian = locale.languageCode == 'ru';
        final showLabel = russian
            ? 'Показывать номер страницы'
            : 'Show page number';
        final positionLabel = russian
            ? 'Положение номера страницы'
            : 'Page number position';
        final labels = russian
            ? [
                'Номер страницы слева',
                'Номер страницы по центру',
                'Номер страницы справа',
              ]
            : [
                'Page number on the left',
                'Page number in the center',
                'Page number on the right',
              ];
        final container = await _openSettings(
          tester,
          locale: locale,
          settings: const ReaderSettings(
            showPageNumber: false,
            pageNumberAlignment: ReaderPageNumberAlignment.right,
            fontSize: 22,
          ),
          size: const Size(320, 640),
          panelSize: const Size(320, 440),
          textScale: 2,
        );
        await _selectCategory(tester, russian ? 'Макет' : 'Layout');
        final toggle = find.widgetWithText(SwitchListTile, showLabel);
        final selector = find.byType(
          SegmentedButton<ReaderPageNumberAlignment>,
        );
        expect(selector, findsNothing);
        expect(find.text(positionLabel), findsNothing);
        await tester.ensureVisible(toggle);
        await tester.tap(toggle);
        await tester.pumpAndSettle();
        expect(selector, findsOneWidget);
        expect(find.text(positionLabel), findsOneWidget);
        expect(
          tester
              .widget<SegmentedButton<ReaderPageNumberAlignment>>(selector)
              .selected,
          {ReaderPageNumberAlignment.right},
        );
        for (var index = 0; index < labels.length; index++) {
          final option = find.byTooltip(labels[index]);
          await tester.ensureVisible(option);
          await tester.tap(option);
          await tester.pumpAndSettle();
          expect(
            tester
                .widget<SegmentedButton<ReaderPageNumberAlignment>>(selector)
                .selected,
            {ReaderPageNumberAlignment.values[index]},
          );
        }
        final panelRect = tester.getRect(find.byType(SettingsPanel));
        final selectorRect = tester.getRect(selector);
        expect(selectorRect.left, greaterThanOrEqualTo(panelRect.left));
        expect(selectorRect.right, lessThanOrEqualTo(panelRect.right));
        await container.read(readerSettingsProvider.notifier).flush();
        final prefs = await SharedPreferences.getInstance();
        final saved = ReaderSettings.fromJson(
          jsonDecode(prefs.getString('reader_settings')!),
        );
        expect(saved.showPageNumber, isTrue);
        expect(saved.pageNumberAlignment, ReaderPageNumberAlignment.right);
        await tester.ensureVisible(toggle);
        await tester.tap(toggle);
        await tester.pumpAndSettle();
        expect(selector, findsNothing);
        expect(find.text(positionLabel), findsNothing);
        await tester.tap(toggle);
        await tester.pumpAndSettle();
        expect(
          tester
              .widget<SegmentedButton<ReaderPageNumberAlignment>>(selector)
              .selected,
          {ReaderPageNumberAlignment.right},
        );
      },
    );
  }

  for (final width in [360.0, 640.0]) {
    testWidgets(
      'enlarged palette controls stack and remain usable at $width pixels',
      (tester) async {
        final container = await _openSettings(
          tester,
          settings: const ReaderSettings(),
          size: Size(width, 360),
          textScale: 1.6,
        );
        await _selectCategory(tester, 'Colors');
        final day = find.widgetWithText(TextButton, 'Day');
        final paper = find.widgetWithText(TextButton, 'Paper');
        expect(tester.getRect(day).left, tester.getRect(paper).left);
        expect(
          tester.getRect(paper).top,
          greaterThanOrEqualTo(tester.getRect(day).bottom),
        );
        final evening = find.widgetWithText(TextButton, 'Warm evening');
        await tester.ensureVisible(evening);
        await tester.tap(evening);
        await tester.pumpAndSettle();
        expect(
          container.read(readerSettingsProvider).backgroundColor,
          readerThemePalettes.last.backgroundColor,
        );
        expect(tester.takeException(), isNull);
      },
    );
  }

  testWidgets('external reset updates every category without reopening', (
    tester,
  ) async {
    final container = await _openSettings(
      tester,
      locale: const Locale('ru'),
      settings: const ReaderSettings(
        fontSize: 28,
        fontWeight: 700,
        lineHeight: 2.2,
        horizontalPadding: 200,
        paragraphIndent: 2,
        paragraphSpacing: 1.5,
        brightness: 0.7,
        textContrast: 0.8,
      ),
    );
    expect(_slider(tester, 'Размер шрифта').value, 28);
    expect(_slider(tester, 'Насыщенность шрифта').value, 700);
    expect(_slider(tester, 'Межстрочный интервал').value, 2.2);
    await _selectCategory(tester, 'Макет');
    expect(_slider(tester, 'Отступы страницы').value, 200);
    expect(_slider(tester, 'Красная строка').value, 2);
    expect(_slider(tester, 'Интервал между абзацами').value, 1.5);
    await _selectCategory(tester, 'Цвета');
    expect(
      _slider(tester, 'Дополнительное затемнение').value,
      closeTo(0.3, 0.001),
    );
    expect(_slider(tester, 'Контраст текста').value, 0.8);

    container.read(readerSettingsProvider.notifier).resetSettings();
    await tester.pumpAndSettle();
    final defaults = container.read(readerSettingsProvider);
    expect(
      _slider(tester, 'Дополнительное затемнение').value,
      closeTo(1 - defaults.brightness, 0.001),
    );
    expect(_slider(tester, 'Контраст текста').value, defaults.textContrast);
    await _selectCategory(tester, 'Макет');
    expect(
      _slider(tester, 'Отступы страницы').value,
      defaults.horizontalPadding,
    );
    expect(_slider(tester, 'Красная строка').value, defaults.paragraphIndent);
    expect(
      _slider(tester, 'Интервал между абзацами').value,
      defaults.paragraphSpacing,
    );
    await _selectCategory(tester, 'Шрифт');
    expect(_slider(tester, 'Размер шрифта').value, defaults.fontSize);
    expect(_slider(tester, 'Насыщенность шрифта').value, defaults.fontWeight);
    expect(_slider(tester, 'Межстрочный интервал').value, defaults.lineHeight);
  });

  testWidgets(
    'phone range clamps display without rewriting saved wide margins',
    (tester) async {
      final container = await _openSettings(
        tester,
        settings: const ReaderSettings(horizontalPadding: 200),
        size: const Size(390, 844),
      );
      await _selectCategory(tester, 'Layout');
      expect(_slider(tester, 'Page margins').max, 64);
      expect(_slider(tester, 'Page margins').value, 64);
      expect(container.read(readerSettingsProvider).horizontalPadding, 200);

      tester.view.physicalSize = const Size(1000, 800);
      await tester.pumpAndSettle();
      expect(_slider(tester, 'Page margins').max, 240);
      expect(_slider(tester, 'Page margins').value, 200);
      expect(container.read(readerSettingsProvider).horizontalPadding, 200);

      tester.view.physicalSize = const Size(390, 844);
      await tester.pumpAndSettle();
      expect(_slider(tester, 'Page margins').value, 64);
      _slider(tester, 'Page margins').onChanged!(48);
      await tester.pumpAndSettle();
      expect(_slider(tester, 'Page margins').value, 48);
      expect(container.read(readerSettingsProvider).horizontalPadding, 48);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'a saved system font remains selectable on Android until replaced',
    (tester) async {
      final container = await _openSettings(
        tester,
        settings: const ReaderSettings(fontFamily: 'Georgia'),
        size: const Size(390, 844),
      );
      expect(_fontSelector(tester).value, 'Georgia');
      expect(
        _fontSelector(tester).items!.any((item) => item.value == 'Georgia'),
        isTrue,
      );
      _fontSelector(tester).onChanged!('Lora');
      await tester.pumpAndSettle();
      expect(container.read(readerSettingsProvider).fontFamily, 'Lora');
      expect(_fontSelector(tester).value, 'Lora');
      expect(
        _fontSelector(tester).items!.any((item) => item.value == 'Georgia'),
        isFalse,
      );
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets('font size updates while the slider is still being dragged', (
    tester,
  ) async {
    final container = await _openSettings(
      tester,
      settings: const ReaderSettings(fontSize: 22),
      size: const Size(390, 844),
      panelSize: const Size(390, 420),
    );
    final slider = _sliderFinder('Font size');
    final gesture = await tester.startGesture(tester.getCenter(slider));
    await gesture.moveBy(const Offset(80, 0));
    await tester.pump();
    final changedSize = container.read(readerSettingsProvider).fontSize;
    expect(changedSize, greaterThan(22));
    expect(_slider(tester, 'Font size').value, changedSize);
    await gesture.up();
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
  });

  testWidgets('each palette sets all colors without changing extra dimming', (
    tester,
  ) async {
    final container = await _openSettings(
      tester,
      settings: const ReaderSettings(
        brightness: 0.6,
        textContrast: 0.4,
        fontSize: 26,
      ),
      panelSize: const Size(360, 520),
    );
    await _selectCategory(tester, 'Colors');
    const labels = ['Day', 'Paper', 'Readable dark', 'Warm evening'];
    for (var index = 0; index < readerThemePalettes.length; index++) {
      final palette = readerThemePalettes[index];
      await tester.tap(find.text(labels[index]));
      await tester.pumpAndSettle();
      final settings = container.read(readerSettingsProvider);
      expect(settings.backgroundColor, palette.backgroundColor);
      expect(settings.textColor, palette.textColor);
      expect(settings.linkColor, palette.linkColor);
      expect(settings.selectionColor, palette.selectionColor);
      expect(settings.textContrast, 1);
      expect(settings.brightness, 0.6);
      expect(settings.fontSize, 26);
    }
    expect(tester.takeException(), isNull);
  });

  testWidgets('custom text and background colors can be edited independently', (
    tester,
  ) async {
    final container = await _openSettings(
      tester,
      settings: const ReaderSettings(
        backgroundColor: 0xFFEAEAEA,
        textColor: 0xFF202020,
        brightness: 0.7,
      ),
      size: const Size(390, 844),
      panelSize: const Size(390, 420),
    );
    await _selectCategory(tester, 'Colors');
    final backgroundEditor = find.widgetWithText(TextButton, '#EAEAEA');
    await tester.ensureVisible(backgroundEditor);
    await tester.tap(backgroundEditor);
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextFormField), '#F3E7D8');
    await tester.tap(find.widgetWithText(FilledButton, 'Save'));
    await tester.pumpAndSettle();
    expect(container.read(readerSettingsProvider).backgroundColor, 0xFFF3E7D8);
    expect(container.read(readerSettingsProvider).textColor, 0xFF202020);

    final textEditor = find.widgetWithText(TextButton, '#202020');
    await tester.ensureVisible(textEditor);
    await tester.tap(textEditor);
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextFormField), '392A20');
    await tester.tap(find.widgetWithText(FilledButton, 'Save'));
    await tester.pumpAndSettle();
    final settings = container.read(readerSettingsProvider);
    expect(settings.textColor, 0xFF392A20);
    expect(settings.backgroundColor, 0xFFF3E7D8);
    expect(settings.brightness, 0.7);
    expect(tester.takeException(), isNull);
  });

  test('formatAppDisplayVersion appends (Preview) only for preview builds', () {
    final prod = PackageInfo(
      appName: 'lira',
      packageName: 'dev.u0xfaced.lira',
      version: '0.9.4',
      buildNumber: '29',
    );
    final previewByPackage = PackageInfo(
      appName: 'Lira Preview',
      packageName: 'dev.u0xfaced.lira.preview',
      version: '0.9.4',
      buildNumber: '29',
    );
    expect(
      formatAppDisplayVersion(prod, isPreviewOverride: false),
      '0.9.4',
    );
    expect(
      formatAppDisplayVersion(prod, isPreviewOverride: true),
      '0.9.4 (Preview)',
    );
    expect(
      formatAppDisplayVersion(previewByPackage, isPreviewOverride: false),
      '0.9.4 (Preview)',
    );
  });
}
