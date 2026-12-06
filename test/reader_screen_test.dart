import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:ui' as ui;
import 'package:archive/archive.dart';
import 'package:epub_engine/epub_engine.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart'
    show RenderParagraph, RenderRepaintBoundary;
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:lira/core/di/injection.dart';
import 'package:lira/core/theme/app_tokens.dart';
import 'package:lira/features/bookmarks/data/repositories/bookmarks_local_repository.dart';
import 'package:lira/features/bookmarks/domain/models/bookmark_dto.dart';
import 'package:lira/features/books/domain/models/book_dto.dart';
import 'package:lira/features/highlights/data/repositories/highlights_local_repository.dart';
import 'package:lira/features/highlights/domain/models/highlight_dto.dart';
import 'package:lira/features/progress/data/repositories/reading_progress_local_repository.dart';
import 'package:lira/features/progress/domain/models/reading_progress_dto.dart';
import 'package:lira/features/reader/presentation/reader_screen.dart';
import 'package:lira/features/reader/presentation/reader_annotations_panel.dart';
import 'package:lira/features/reader/presentation/reader_search_panel.dart';
import 'package:lira/features/settings/data/settings_provider.dart';
import 'package:lira/l10n/app_localizations.dart';

class _ProgressStore implements ReadingProgressLocalRepository {
  ReadingProgressDto? persisted;
  bool failWrites = false;
  Completer<void>? writeGate;

  @override
  Stream<Map<String, ReadingProgressDto>> watchLibraryProgress() =>
      throw UnsupportedError('The isolated reader does not watch the library');

  @override
  Future<ReadingProgressDto?> getProgress(String bookId) async => persisted;
  @override
  Future<void> saveProgress(ReadingProgressDto progress) async {
    if (failWrites) throw StateError('Storage unavailable');
    if (writeGate != null) await writeGate!.future;
    persisted = progress;
  }
}

class _HighlightsStore implements HighlightsLocalRepository {
  final values = <String, HighlightDto>{};
  @override
  Future<List<HighlightDto>> getHighlightsForBook(String bookId) async =>
      values.values.where((value) => value.bookId == bookId).toList();
  @override
  Future<void> saveHighlight(HighlightDto highlight) async {
    values[highlight.id] = highlight;
  }

  @override
  Future<void> updateHighlightNote(String id, String? note) async {
    final highlight = values[id];
    if (highlight != null) values[id] = highlight.copyWith(note: note);
  }

  @override
  Future<void> updateHighlightColor(String id, String color) async {
    final highlight = values[id];
    if (highlight != null) values[id] = highlight.copyWith(color: color);
  }

  @override
  Future<void> deleteHighlight(String id) async {
    values.remove(id);
  }
}

class _BookmarksStore implements BookmarksLocalRepository {
  final values = <String, BookmarkDto>{};

  @override
  Future<List<BookmarkDto>> getBookmarksForBook(String bookId) async =>
      values.values.where((value) => value.bookId == bookId).toList();

  @override
  Future<void> saveBookmark(BookmarkDto bookmark) async {
    if (values.values.any(
      (value) =>
          value.bookId == bookmark.bookId &&
          value.location == bookmark.location,
    )) {
      return;
    }
    values[bookmark.id] = bookmark;
  }

  @override
  Future<void> deleteBookmark(String id) async {
    values.remove(id);
  }
}

Widget _app(BookDto book, {Locale locale = const Locale('en')}) =>
    ProviderScope(
      child: MaterialApp(
        locale: locale,
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        home: Builder(
          builder: (context) => Scaffold(
            body: Center(
              child: FilledButton(
                onPressed: () => Navigator.of(context).push(
                  MaterialPageRoute<void>(
                    builder: (_) => Builder(
                      builder: (context) => Scaffold(
                        body: Center(
                          child: FilledButton(
                            onPressed: () => Navigator.of(context).push(
                              MaterialPageRoute<void>(
                                builder: (_) => ReaderScreen(book: book),
                              ),
                            ),
                            child: const Text('Open reader'),
                          ),
                        ),
                      ),
                    ),
                  ),
                ),
                child: const Text('Open library'),
              ),
            ),
          ),
        ),
      ),
    );

Future<void> _open(WidgetTester tester, BookDto book) async {
  await tester.pumpWidget(_app(book));
  await tester.tap(find.text('Open library'));
  await tester.pumpAndSettle();
  await _openReader(tester);
}

Future<void> _openReader(WidgetTester tester) async {
  await tester.tap(find.text('Open reader'));
  await tester.pump();
  // File IO needs the real event loop; pumping fake frames alone starves it.
  for (var frame = 0; frame < 100; frame++) {
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 20)),
    );
    await tester.pump(const Duration(milliseconds: 50));
    if (find.byType(CircularProgressIndicator).evaluate().isEmpty) {
      await tester.pumpAndSettle();
      return;
    }
  }
  fail('Reader did not finish loading its local file');
}

Future<void> _waitForSearchResults(WidgetTester tester, int count) async {
  final results = find.descendant(
    of: find.byType(ReaderSearchPanel),
    matching: find.byType(ListTile),
  );
  final resultCount = find.descendant(
    of: find.byType(ReaderSearchPanel),
    matching: find.text(
      AppLocalizations.of(
        tester.element(find.byType(ReaderSearchPanel)),
      )!.readerSearchCount(count),
    ),
  );
  // Isolate replies need the real event loop; debounce and matching yields use
  // the fake clock. Alternate both until actual result rows are rendered.
  for (var frame = 0; frame < 100; frame++) {
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 20)),
    );
    await tester.pump(const Duration(milliseconds: 50));
    if (resultCount.evaluate().isNotEmpty && results.evaluate().isNotEmpty) {
      await tester.pumpAndSettle();
      expect(resultCount, findsOneWidget);
      expect(results, findsWidgets);
      return;
    }
  }
  fail('Search did not render results with count $count');
}

void _expectSavedTextVisible(WidgetTester tester, EpubLocation location) {
  final reader = find.byType(EpubNativeView);
  final view = tester.widget<EpubNativeView>(reader);
  final viewport = tester.getRect(reader);
  final blocks = contentLeaves(
    XhtmlParser(
      html: view.epub.chapters[location.chapterIndex].htmlContent,
      images: view.epub.images,
      documentPath: view.epub.chapters[location.chapterIndex].fileName,
      stylesheets: view.epub.stylesheets,
      baseStyle: TextStyle(fontSize: view.settings.fontSize),
    ).parse(),
  ).whereType<TextBlock>();
  final block = blocks.firstWhere(
    (block) =>
        block.charStart <= location.charOffset &&
        location.charOffset < block.charEnd,
  );
  final visibleCarets = <Offset>[];
  for (final element
      in find
          .descendant(of: reader, matching: find.byType(RichText))
          .evaluate()) {
    final paragraph = element.renderObject;
    if (paragraph is! RenderParagraph ||
        paragraph.text.toPlainText() != block.span.toPlainText())
      continue;
    final caret = paragraph.getOffsetForCaret(
      TextPosition(
        offset: readerDisplayOffset(
          paragraph.text,
          location.charOffset - block.charStart,
        ),
      ),
      Rect.zero,
    );
    final point = paragraph.localToGlobal(
      caret + Offset(1, view.settings.fontSize / 2),
    );
    if (tester
        .hitTestOnBinding(point)
        .path
        .any((entry) => identical(entry.target, paragraph)))
      visibleCarets.add(point);
  }
  expect(
    visibleCarets.any(
      (point) =>
          point.dy >= viewport.top &&
          point.dy <=
              viewport.top +
                  view.settings.fontSize * view.settings.lineHeight * 3,
    ),
    isTrue,
    reason: 'The saved text must reopen near the reading edge: $visibleCarets',
  );
}

List<(String, double)> _visibleParagraphs(WidgetTester tester) {
  final reader = find.byType(EpubNativeView);
  final viewport = tester.getRect(reader);
  final paragraphs = <(String, double)>[];
  for (final element
      in find
          .descendant(of: reader, matching: find.byType(RichText))
          .evaluate()) {
    final render = element.renderObject;
    if (render is! RenderParagraph) continue;
    final rect = render.localToGlobal(Offset.zero) & render.size;
    if (rect.bottom > viewport.top && rect.top < viewport.bottom) {
      paragraphs.add((render.text.toPlainText(), rect.top));
    }
  }
  paragraphs.sort((a, b) => a.$2.compareTo(b.$2));
  return paragraphs;
}

int _chromeTapCount = 0;

Offset _chromeTapPosition(WidgetTester tester) {
  // Distinct center-zone taps are not a native double-tap selection gesture.
  final dx = (_chromeTapCount++).isEven ? -40.0 : 40.0;
  return tester.getCenter(find.byType(EpubNativeView)) + Offset(dx, 0);
}

Future<void> _showControls(WidgetTester tester) async {
  await tester.tapAt(_chromeTapPosition(tester));
  await tester.pumpAndSettle();
}

Future<void> _openAnnotations(WidgetTester tester) async {
  await tester.tap(find.byIcon(Icons.collections_bookmark_outlined));
  await tester.pumpAndSettle();
}

void main() {
  late Directory directory;
  late _ProgressStore progress;
  late _HighlightsStore highlights;
  late _BookmarksStore bookmarks;
  late BookDto readable;
  late BookDto corrupt;
  late BookDto plainFb2;
  late BookDto zippedFb2;
  const fb2Passage =
      'The footbridge crosses the narrow river before turning toward the old mill.';

  setUpAll(() async {
    SharedPreferences.setMockInitialValues({});
    sharedPrefs = await SharedPreferences.getInstance();
    directory = Directory.systemTemp.createTempSync('lira-reader-tests-');
    final archive = Archive();
    void add(String path, String text) {
      final bytes = utf8.encode(text);
      archive.addFile(ArchiveFile(path, bytes.length, bytes));
    }

    add('mimetype', 'application/epub+zip');
    add(
      'META-INF/container.xml',
      '<container><rootfiles><rootfile full-path="content.opf"/></rootfiles></container>',
    );
    add(
      'content.opf',
      '<package><metadata><title>Reader fixture</title><creator>Lira</creator></metadata><manifest><item id="chapter" href="chapter.xhtml" media-type="application/xhtml+xml"/><item id="nav" href="nav.xhtml" media-type="application/xhtml+xml" properties="nav"/></manifest><spine><itemref idref="chapter"/></spine></package>',
    );
    add(
      'nav.xhtml',
      '<html><body><nav><ol>'
          '<li><a href="chapter.xhtml">Root branch</a><ol>'
          '<li><a href="chapter.xhtml#paragraph-2">Child leaf</a></li>'
          '<li><a href="chapter.xhtml#paragraph-4">Child branch</a><ol>'
          '<li><a href="chapter.xhtml#paragraph-6">Grandchild leaf</a></li>'
          '</ol></li></ol></li>'
          '<li><a href="chapter.xhtml#paragraph-8">Root leaf</a></li>'
          '</ol></nav></body></html>',
    );
    add(
      'chapter.xhtml',
      '<html><body>${List.generate(60, (i) => '<p id="paragraph-$i">Paragraph $i. ${'Readable text for position restoration. ' * 8}</p>').join()}</body></html>',
    );
    final file = File('${directory.path}/readable.epub')
      ..writeAsBytesSync(ZipEncoder().encode(archive)!);
    final invalid = File('${directory.path}/invalid.epub')
      ..writeAsStringSync('Not an EPUB');
    readable = BookDto(
      id: 'readable',
      title: 'Reader fixture',
      format: 'epub',
      fileUrl: file.path,
      createdAt: DateTime(2026),
    );
    corrupt = BookDto(
      id: 'invalid',
      title: 'Invalid fixture',
      format: 'epub',
      fileUrl: invalid.path,
      createdAt: DateTime(2026),
    );
    const fb2Markup =
        '''<?xml version="1.0" encoding="utf-8"?>
<FictionBook xmlns="http://www.gribuser.ru/xml/fictionbook/2.0">
  <description><title-info><book-title>River walk</book-title><lang>en</lang></title-info></description>
  <body><section><title><p>The river</p></title><p>$fb2Passage</p></section>
  <section><title><p>The mill</p></title><p>The mill is closed for winter.</p></section></body>
</FictionBook>''';
    final fb2Bytes = utf8.encode(fb2Markup);
    final fb2File = File('${directory.path}/river.fb2')
      ..writeAsBytesSync(fb2Bytes);
    final fb2Zip = Archive()
      ..addFile(ArchiveFile('nested/river.fb2', fb2Bytes.length, fb2Bytes));
    final zipFile = File('${directory.path}/river.fb2.zip')
      ..writeAsBytesSync(ZipEncoder().encode(fb2Zip)!);
    plainFb2 = readable.copyWith(
      id: 'plain-fb2',
      title: 'River walk',
      format: 'fb2',
      fileUrl: fb2File.path,
    );
    zippedFb2 = plainFb2.copyWith(
      id: 'zipped-fb2',
      format: 'fb2.zip',
      fileUrl: zipFile.path,
    );
  });

  tearDownAll(() => directory.deleteSync(recursive: true));
  setUp(() async {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(
          const MethodChannel('dev.u0xfaced.lira/reader_chrome'),
          (_) async => null,
        );
    _chromeTapCount = 0;
    await sharedPrefs.clear();
    progress = _ProgressStore();
    getIt.registerSingleton<ReadingProgressLocalRepository>(progress);
    highlights = _HighlightsStore();
    bookmarks = _BookmarksStore();
    getIt.registerSingleton<HighlightsLocalRepository>(highlights);
    getIt.registerSingleton<BookmarksLocalRepository>(bookmarks);
  });
  tearDown(() async {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(
          const MethodChannel('dev.u0xfaced.lira/reader_chrome'),
          null,
        );
    await getIt.reset();
  });

  testWidgets(
    'mixed toc levels align and expansion stays separate from navigation',
    (tester) async {
      await _open(tester, readable);
      await _showControls(tester);
      final readerState = tester.state(find.byType(EpubNativeView));
      final visibleBefore = _visibleParagraphs(tester);
      await tester.tap(find.byIcon(Icons.format_list_bulleted));
      await tester.pumpAndSettle();
      final drawer = find.byType(Drawer);
      Finder title(String value) =>
          find.descendant(of: drawer, matching: find.text(value));
      Finder expand(String value) => find.descendant(
        of: find.ancestor(of: title(value), matching: find.byType(Row)).first,
        matching: find.byType(IconButton),
      );
      expect(
        tester.getTopLeft(title('Root branch')).dx,
        tester.getTopLeft(title('Root leaf')).dx,
      );
      await tester.tap(expand('Root branch'));
      await tester.pumpAndSettle();
      expect(drawer, findsOneWidget);
      expect(_visibleParagraphs(tester), visibleBefore);
      final rootX = tester.getTopLeft(title('Root branch')).dx;
      final childX = tester.getTopLeft(title('Child branch')).dx;
      expect(childX, greaterThan(rootX));
      expect(tester.getTopLeft(title('Child leaf')).dx, childX);
      await tester.tap(expand('Child branch'));
      await tester.pumpAndSettle();
      expect(
        tester.getTopLeft(title('Grandchild leaf')).dx,
        greaterThan(childX),
      );
      await tester.tap(title('Child branch'));
      await tester.pumpAndSettle();
      expect(drawer, findsNothing);
      expect(tester.state(find.byType(EpubNativeView)), same(readerState));
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox.shrink());
    },
  );

  testWidgets(
    'chrome percentage follows locale without recreating the reader',
    (tester) async {
      await _open(tester, readable);
      await _showControls(tester);
      final readerState = tester.state(find.byType(EpubNativeView));
      final viewport = tester.getRect(find.byType(EpubNativeView));
      final bottomBar = find.byKey(const ValueKey('reader-bottom-bar'));
      expect(
        find.descendant(of: bottomBar, matching: find.text('0.0%')),
        findsOneWidget,
      );
      await tester.pumpWidget(_app(readable, locale: const Locale('ru')));
      await tester.pumpAndSettle();
      expect(
        find.descendant(of: bottomBar, matching: find.text('0,0%')),
        findsOneWidget,
      );
      expect(tester.state(find.byType(EpubNativeView)), same(readerState));
      expect(tester.getRect(find.byType(EpubNativeView)), viewport);
      await tester.pumpWidget(const SizedBox.shrink());
    },
  );

  testWidgets(
    'annotation filtering keyboard does not resize or move the book',
    (tester) async {
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = const Size(360, 640);
      addTearDown(tester.view.resetDevicePixelRatio);
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetViewInsets);
      highlights.values['saved'] = HighlightDto(
        id: 'saved',
        bookId: readable.id,
        text: 'Saved passage',
        color: '#FFEB3B',
        location: EpubLocation.fromPosition(
          chapterIndex: 0,
          charOffset: 0,
          hasExactCharOffset: true,
        ).toJson(),
        createdAt: DateTime(2026),
      );
      await _open(tester, readable);
      await _showControls(tester);
      final readerState = tester.state(find.byType(EpubNativeView));
      final viewport = tester.getRect(find.byType(EpubNativeView));
      final visibleBefore = _visibleParagraphs(tester);
      await _openAnnotations(tester);
      final filter = find.byKey(const ValueKey('annotations-search'));
      await tester.ensureVisible(filter);
      await tester.pumpAndSettle();
      await tester.enterText(filter, 'Saved');
      for (final inset in [120.0, 400.0, 180.0, 0.0]) {
        tester.view.viewInsets = FakeViewPadding(bottom: inset);
        await tester.pumpAndSettle();
        expect(tester.state(find.byType(EpubNativeView)), same(readerState));
        expect(tester.getRect(find.byType(EpubNativeView)), viewport);
        expect(_visibleParagraphs(tester), visibleBefore);
        expect(tester.takeException(), isNull);
      }
      await tester.pumpWidget(const SizedBox.shrink());
    },
  );

  for (final size in [const Size(390, 844), const Size(1200, 800)]) {
    testWidgets(
      'settings and sample preserve the current passage at ${size.width}px',
      (tester) async {
        tester.view.devicePixelRatio = 1;
        tester.view.physicalSize = size;
        addTearDown(tester.view.resetDevicePixelRatio);
        addTearDown(tester.view.resetPhysicalSize);
        await _open(tester, readable);
        await tester.drag(find.byType(EpubNativeView), const Offset(0, -700));
        await tester.pumpAndSettle();
        await tester.pump(const Duration(seconds: 1));
        final saved = EpubLocation.fromJson(progress.persisted!.location)!;
        final fullViewport = tester.getRect(find.byType(EpubNativeView));
        await _showControls(tester);
        final readingSettings = find.byTooltip('Reader Settings');
        await tester.tap(readingSettings);
        await tester.pumpAndSettle();
        final panel = tester.getRect(
          find.byKey(const ValueKey('reader-settings-surface')),
        );
        final bookViewport = tester.getRect(find.byType(EpubNativeView));
        if (size.width >= 760) {
          expect(panel.left, 0);
          expect(bookViewport.left, greaterThanOrEqualTo(panel.right));
        } else {
          expect(bookViewport, fullViewport);
          expect(panel.top, greaterThan(bookViewport.top + 160));
        }
        _expectSavedTextVisible(tester, saved);
        await tester.tap(find.text('Sample book'));
        for (var attempt = 0; attempt < 50; attempt++) {
          await tester.runAsync(
            () => Future<void>.delayed(const Duration(milliseconds: 20)),
          );
          await tester.pump(const Duration(milliseconds: 50));
          if (find.byType(CircularProgressIndicator).evaluate().isEmpty) break;
        }
        await tester.pumpAndSettle();
        expect(
          find.textContaining('A Quiet Page', findRichText: true),
          findsWidgets,
        );
        await tester.tap(find.widgetWithIcon(IconButton, Icons.close));
        await tester.pumpAndSettle();
        final sampleBeforeScroll = _visibleParagraphs(tester);
        await tester.drag(find.byType(EpubNativeView), const Offset(0, -500));
        await tester.pumpAndSettle();
        expect(_visibleParagraphs(tester), isNot(sampleBeforeScroll));
        await tester.tap(find.widgetWithIcon(IconButton, Icons.settings));
        await tester.pumpAndSettle();
        await tester.tap(find.text('Current book'));
        await tester.pumpAndSettle();
        _expectSavedTextVisible(tester, saved);
        await tester.tap(find.widgetWithIcon(IconButton, Icons.close));
        await tester.pumpAndSettle();
        await _showControls(tester);
        _expectSavedTextVisible(tester, saved);
        await tester.pumpWidget(const SizedBox.shrink());
      },
    );
  }

  for (final mode in ReadingMode.values) {
    testWidgets(
      '$mode note editor keeps the book fixed while the keyboard opens and closes',
      (tester) async {
        final highlight = HighlightDto(
          id: 'annotated-passage',
          bookId: readable.id,
          text: 'Paragraph 0.',
          location: EpubLocation.fromPosition(
            chapterIndex: 0,
            charOffset: 0,
            hasExactCharOffset: true,
            startOffset: 0,
            endOffset: 12,
          ).toJson(),
          createdAt: DateTime(2026),
        );
        highlights.values[highlight.id] = highlight;
        await _open(tester, readable);
        final container = ProviderScope.containerOf(
          tester.element(find.byType(ReaderScreen)),
        );
        final settings = container.read(readerSettingsProvider);
        await container
            .read(readerSettingsProvider.notifier)
            .updateSettings(
              settings.copyWith(readingMode: mode, enableDualPageSpread: false),
            );
        await tester.pumpAndSettle();
        if (mode == ReadingMode.vertical) {
          await tester.drag(find.byType(EpubNativeView), const Offset(0, -900));
          await tester.pumpAndSettle();
        } else {
          for (var page = 0; page < 4; page++) {
            await tester.sendKeyEvent(LogicalKeyboardKey.pageDown);
            await tester.pumpAndSettle();
          }
        }
        await tester.pump(const Duration(seconds: 1));
        await tester.pumpAndSettle();
        final locationBefore = progress.persisted!.location;
        expect(
          EpubLocation.fromJson(locationBefore)!.charOffset,
          greaterThan(0),
        );
        final viewport = tester.getRect(find.byType(EpubNativeView));
        final readerState = tester.state(find.byType(EpubNativeView));
        final paragraphs = _visibleParagraphs(tester);
        await _showControls(tester);
        await _openAnnotations(tester);
        final addNote = find.descendant(
          of: find.byType(ReaderAnnotationsPanel),
          matching: find.widgetWithIcon(IconButton, Icons.note_add_outlined),
        );
        await tester.scrollUntilVisible(
          addNote,
          100,
          scrollable: find.descendant(
            of: find.byType(ReaderAnnotationsPanel),
            matching: find.byWidgetPredicate(
              (widget) =>
                  widget is Scrollable &&
                  widget.axisDirection == AxisDirection.down,
            ),
          ),
        );
        await tester.pumpAndSettle();
        expect(addNote.hitTestable(), findsOneWidget);
        await tester.tap(addNote);
        await tester.pumpAndSettle();
        final noteField = find.descendant(
          of: find.byType(AlertDialog),
          matching: find.byType(TextField),
        );
        expect(noteField, findsOneWidget);
        addTearDown(tester.view.resetViewInsets);
        for (final inset in [120.0, 300.0, 180.0]) {
          tester.view.viewInsets = FakeViewPadding(
            bottom: inset * tester.view.devicePixelRatio,
          );
          for (var frame = 0; frame < 4; frame++) {
            await tester.pump(const Duration(milliseconds: 16));
            expect(tester.getRect(find.byType(EpubNativeView)), viewport);
            expect(
              tester.state(find.byType(EpubNativeView)),
              same(readerState),
            );
            expect(_visibleParagraphs(tester), paragraphs);
          }
        }
        await tester.ensureVisible(noteField);
        await tester.pumpAndSettle();
        expect(noteField.hitTestable(), findsOneWidget);
        await tester.enterText(noteField, 'Contextual note $mode');
        expect(
          find.widgetWithText(FilledButton, 'Save').hitTestable(),
          findsOneWidget,
        );
        await tester.tap(find.text('Save'));
        await tester.pump();
        tester.view.resetViewInsets();
        for (var frame = 0; frame < 20; frame++) {
          await tester.pump(const Duration(milliseconds: 16));
          expect(tester.getRect(find.byType(EpubNativeView)), viewport);
          expect(tester.state(find.byType(EpubNativeView)), same(readerState));
          expect(_visibleParagraphs(tester), paragraphs);
        }
        await tester.pumpAndSettle();
        expect(highlights.values[highlight.id]!.note, 'Contextual note $mode');
        expect(progress.persisted!.location, locationBefore);
        await tester.pumpWidget(const SizedBox.shrink());
      },
    );
  }

  testWidgets(
    'search leaves reading fixed until selection, navigates matches and returns without saving annotations',
    (tester) async {
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = const Size(360, 640);
      addTearDown(tester.view.resetDevicePixelRatio);
      addTearDown(tester.view.resetPhysicalSize);
      await _open(tester, readable);
      await tester.drag(find.byType(EpubNativeView), const Offset(0, -600));
      await tester.pumpAndSettle();
      await tester.pump(const Duration(seconds: 1));
      await tester.pumpAndSettle();
      final origin = progress.persisted!.location;
      final viewport = tester.getRect(find.byType(EpubNativeView));
      final visibleBefore = _visibleParagraphs(tester);
      final readerState = tester.state(find.byType(EpubNativeView));

      await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
      await tester.sendKeyEvent(LogicalKeyboardKey.keyF);
      await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
      await tester.pumpAndSettle();
      expect(find.byType(ReaderSearchPanel), findsOneWidget);
      final field = find.descendant(
        of: find.byType(ReaderSearchPanel),
        matching: find.byType(TextField),
      );
      await tester.enterText(field, 'Paragraph 4');
      await tester.pump(const Duration(milliseconds: 300));
      await _waitForSearchResults(tester, 11);
      expect(_visibleParagraphs(tester), visibleBefore);
      expect(progress.persisted!.location, origin);

      addTearDown(tester.view.resetViewInsets);
      tester.view.viewInsets = FakeViewPadding(
        bottom: 400 * tester.view.devicePixelRatio,
      );
      await tester.pumpAndSettle();
      expect(tester.getRect(find.byType(EpubNativeView)), viewport);
      expect(tester.state(find.byType(EpubNativeView)), same(readerState));
      expect(_visibleParagraphs(tester), visibleBefore);
      expect(tester.takeException(), isNull);
      await tester.ensureVisible(field);
      await tester.pumpAndSettle();
      expect(field.hitTestable(), findsOneWidget);
      expect(tester.getBottomLeft(field).dy, lessThanOrEqualTo(240));
      final close = find.descendant(
        of: find.byType(ReaderSearchPanel),
        matching: find.widgetWithIcon(IconButton, Icons.close),
      );
      await tester.ensureVisible(close);
      await tester.pumpAndSettle();
      expect(close.hitTestable(), findsOneWidget);
      expect(tester.getBottomLeft(close).dy, lessThanOrEqualTo(240));
      await tester.tap(close);
      await tester.pumpAndSettle();
      expect(find.byType(ReaderSearchPanel), findsNothing);
      expect(tester.getRect(find.byType(EpubNativeView)), viewport);
      expect(tester.state(find.byType(EpubNativeView)), same(readerState));
      expect(_visibleParagraphs(tester), visibleBefore);
      expect(progress.persisted!.location, origin);
      await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
      await tester.sendKeyEvent(LogicalKeyboardKey.keyF);
      await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
      await tester.pumpAndSettle();
      expect(tester.widget<TextField>(field).controller!.text, 'Paragraph 4');
      final result = find
          .descendant(
            of: find.byType(ReaderSearchPanel),
            matching: find.byType(ListTile),
          )
          .first;
      // Long excerpts can exceed the keyboard viewport. Scroll to the result's
      // title and activate its visible hit target, not the whole tile's center.
      final resultTitle = find
          .descendant(of: result, matching: find.byType(Text))
          .first;
      await tester.ensureVisible(resultTitle);
      await tester.pumpAndSettle();
      expect(resultTitle.hitTestable(), findsOneWidget);
      expect(tester.getBottomLeft(resultTitle).dy, lessThanOrEqualTo(240));
      await tester.tap(resultTitle);
      tester.view.resetViewInsets();
      await tester.pumpAndSettle();
      expect(
        _visibleParagraphs(
          tester,
        ).any((paragraph) => paragraph.$1.startsWith('Paragraph 4.')),
        isTrue,
      );
      await tester.tap(find.byIcon(Icons.keyboard_arrow_down));
      await tester.pumpAndSettle();
      expect(
        _visibleParagraphs(
          tester,
        ).any((paragraph) => paragraph.$1.startsWith('Paragraph 40.')),
        isTrue,
      );
      expect(highlights.values, isEmpty);
      expect(bookmarks.values, isEmpty);
      await tester.tap(find.text('Return to reading'));
      await tester.pumpAndSettle();
      _expectSavedTextVisible(tester, EpubLocation.fromJson(origin)!);
      expect(find.byType(ReaderSearchNavigation), findsNothing);
      expect(tester.state(find.byType(EpubNativeView)), same(readerState));
      expect(
        tester.widget<EpubNativeView>(find.byType(EpubNativeView)).highlights,
        isEmpty,
      );
      await tester.pump(const Duration(seconds: 1));
      await tester.pumpAndSettle();
      expect(progress.persisted!.location, origin);
      await tester.pumpWidget(const SizedBox.shrink());
    },
  );

  testWidgets('both reader bars slide out before leaving the viewport', (
    tester,
  ) async {
    await _open(tester, readable);
    await _showControls(tester);
    final viewport = tester.getRect(find.byType(EpubNativeView));
    final top = find.byKey(const ValueKey('reader-top-bar'));
    final bottom = find.byKey(const ValueKey('reader-bottom-bar'));
    final shownTop = tester.getRect(top);
    final shownBottom = tester.getRect(bottom);
    final duration = AppMotion.duration(tester.element(top));
    await tester.tapAt(_chromeTapPosition(tester));
    await tester.pump();
    await tester.pump(duration * 0.25);
    final hidingTop = tester.getRect(top);
    final hidingBottom = tester.getRect(bottom);
    expect(hidingTop.top, lessThan(shownTop.top));
    expect(hidingTop.bottom, greaterThan(viewport.top));
    expect(hidingBottom.top, greaterThan(shownBottom.top));
    expect(hidingBottom.top, lessThan(viewport.bottom));
    await tester.pumpAndSettle();
    expect(tester.getRect(top).bottom, lessThanOrEqualTo(viewport.top));
    expect(tester.getRect(bottom).top, greaterThanOrEqualTo(viewport.bottom));
    await tester.pumpWidget(const SizedBox.shrink());
  });

  for (final phase in [0.25, 0.65]) {
    testWidgets(
      'vertical Android chrome ignores changing bottom insets at animation phase $phase',
      (tester) async {
        tester.view.devicePixelRatio = 1;
        tester.view.physicalSize = const Size(390, 844);
        tester.view.padding = const FakeViewPadding();
        tester.view.viewPadding = const FakeViewPadding();
        addTearDown(tester.view.resetDevicePixelRatio);
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetPadding);
        addTearDown(tester.view.resetViewPadding);
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
            .setMockMethodCallHandler(
              const MethodChannel('dev.u0xfaced.lira/reader_chrome'),
              (call) async =>
                  call.method == 'getReaderBarInsets' ? [32.0, 24.0] : null,
            );
        await sharedPrefs.setString(
          'reader_settings',
          jsonEncode(
            const ReaderSettings(readingMode: ReadingMode.vertical).toJson(),
          ),
        );
        await _open(tester, readable.copyWith(pageCount: 240));
        final book = find.byType(EpubNativeView);
        await tester.drag(book, const Offset(0, -700));
        await tester.pumpAndSettle();
        final viewport = tester.getRect(book);
        final screen = find.byType(ReaderScreen);
        final screenBounds = tester.getRect(screen);
        final readerState = tester.state(book);
        final paragraphs = _visibleParagraphs(tester);
        final bottom = find.byKey(const ValueKey('reader-bottom-bar'));
        final contents = [
          find.descendant(
            of: bottom,
            matching: find.byIcon(Icons.format_list_bulleted),
          ),
          find.descendant(
            of: bottom,
            matching: find.byTooltip('Reader Settings'),
          ),
          find.descendant(of: bottom, matching: find.textContaining('%')),
        ];
        final duration = AppMotion.duration(tester.element(bottom));
        for (final opening in [true, false]) {
          await tester.tapAt(_chromeTapPosition(tester));
          await tester.pump();
          await tester.pump(duration * phase);
          final barBounds = tester.getRect(bottom);
          final contentBounds = [
            for (final content in contents) tester.getRect(content),
          ];
          final labels = [
            for (final text in tester.widgetList<Text>(
              find.descendant(of: bottom, matching: find.byType(Text)),
            ))
              text.data,
          ];

          final systemBars = opening
              ? const FakeViewPadding(bottom: 24)
              : const FakeViewPadding();
          tester.view.padding = systemBars;
          tester.view.viewPadding = systemBars;
          // Rebuild at the same fake-clock timestamp: any displacement is an
          // inset jump, not the toolbar's intentional slide animation.
          for (var frame = 0; frame < 2; frame++) {
            await tester.pump();
            expect(tester.getRect(bottom), barBounds);
            expect([
              for (final content in contents) tester.getRect(content),
            ], contentBounds);
            expect([
              for (final text in tester.widgetList<Text>(
                find.descendant(of: bottom, matching: find.byType(Text)),
              ))
                text.data,
            ], labels);
            expect(tester.getRect(screen), screenBounds);
            expect(tester.getRect(book), viewport);
            expect(tester.state(book), same(readerState));
            expect(_visibleParagraphs(tester), paragraphs);
          }
          await tester.pumpAndSettle();
          expect(tester.getRect(book), viewport);
          expect(_visibleParagraphs(tester), paragraphs);
          if (opening) {
            expect(tester.getRect(bottom).bottom, screenBounds.bottom);
            expect(
              tester.getRect(contents[1]).bottom,
              lessThanOrEqualTo(screenBounds.bottom - 24),
            );
          } else {
            expect(
              tester.getRect(bottom).top,
              greaterThanOrEqualTo(screenBounds.bottom),
            );
          }
        }
        await tester.pumpWidget(const SizedBox.shrink());
      },
      variant: TargetPlatformVariant.only(TargetPlatform.android),
    );
  }

  testWidgets(
    'vertical EPUB folio floats over the book without a footer strip or reflow',
    (tester) async {
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = const Size(390, 844);
      addTearDown(tester.view.resetDevicePixelRatio);
      addTearDown(tester.view.resetPhysicalSize);
      const settings = ReaderSettings(
        readingMode: ReadingMode.vertical,
        backgroundColor: 0xFFFFCF80,
        textColor: 0xFF102840,
        textContrast: 0.7,
        brightness: 0.5,
      );
      await sharedPrefs.setString(
        'reader_settings',
        jsonEncode(settings.toJson()),
      );
      final captureKey = GlobalKey();
      await tester.pumpWidget(
        RepaintBoundary(
          key: captureKey,
          child: _app(readable.copyWith(pageCount: 240)),
        ),
      );
      await tester.tap(find.text('Open library'));
      await tester.pumpAndSettle();
      await _openReader(tester);
      final book = find.byType(EpubNativeView);
      await tester.drag(book, const Offset(0, -700));
      await tester.pumpAndSettle();
      final viewport = tester.getRect(find.byKey(captureKey));
      final readingArea = tester.getRect(book);
      final readerState = tester.state(book);
      final paragraphs = _visibleParagraphs(tester);
      final folio = find.byKey(const ValueKey('reader-page-number'));
      expect(folio, findsOneWidget);
      final bounds = tester.getRect(folio);
      expect(readingArea, viewport);
      expect(readingArea.contains(bounds.topLeft), isTrue);
      expect(readingArea.contains(bounds.bottomRight), isTrue);

      Future<List<int>> footerPixelsOutsideChip() async {
        final boundary =
            captureKey.currentContext!.findRenderObject()!
                as RenderRepaintBoundary;
        final pixels = await tester.runAsync(() async {
          final image = await boundary.toImage(pixelRatio: 1);
          try {
            return await image.toByteData(format: ui.ImageByteFormat.rawRgba);
          } finally {
            image.dispose();
          }
        });
        expect(pixels, isNotNull);
        final bytes = pixels!.buffer.asUint8List(
          pixels.offsetInBytes,
          pixels.lengthInBytes,
        );
        final width = viewport.width.round();
        final result = <int>[];
        // Leave room for the chip's padding and rounded edge, but compare the
        // actual composited book on both sides throughout the footer band.
        final chip = bounds.inflate(32).shift(-viewport.topLeft);
        for (
          var y = chip.top.floor().clamp(0, viewport.height.round()).toInt();
          y < viewport.height.round();
          y++
        ) {
          for (var x = 0; x < width; x++) {
            if (x >= chip.left && x < chip.right) continue;
            final offset = (y * width + x) * 4;
            result.addAll(bytes.getRange(offset, offset + 4));
          }
        }
        expect(result, isNotEmpty);
        return result;
      }

      final withFolio = await footerPixelsOutsideChip();
      final container = ProviderScope.containerOf(tester.element(book));
      final notifier = container.read(readerSettingsProvider.notifier);
      await notifier.updateSettings(settings.copyWith(showPageNumber: false));
      await tester.pumpAndSettle();
      expect(folio, findsNothing);
      expect(tester.getRect(book), readingArea);
      expect(tester.state(book), same(readerState));
      expect(_visibleParagraphs(tester), paragraphs);
      expect(await footerPixelsOutsideChip(), orderedEquals(withFolio));

      await notifier.updateSettings(settings);
      await tester.pumpAndSettle();
      expect(folio, findsOneWidget);
      expect(tester.getRect(folio), bounds);
      expect(tester.getRect(book), readingArea);
      expect(_visibleParagraphs(tester), paragraphs);
      await _showControls(tester);
      expect(folio, findsNothing);
      expect(tester.getRect(book), readingArea);
      expect(_visibleParagraphs(tester), paragraphs);
      await _showControls(tester);
      expect(folio, findsOneWidget);
      expect(tester.getRect(folio), bounds);
      expect(tester.getRect(book), readingArea);
      expect(tester.state(book), same(readerState));
      expect(_visibleParagraphs(tester), paragraphs);
      await tester.pumpWidget(const SizedBox.shrink());
    },
  );

  testWidgets(
    'paginated prose stays between both bars when Android insets appear and hide',
    (tester) async {
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(
            const MethodChannel('dev.u0xfaced.lira/reader_chrome'),
            (call) async =>
                call.method == 'getReaderBarInsets' ? [32.0, 24.0] : null,
          );
      await _open(tester, readable);
      final screen = find.byType(ReaderScreen);
      final container = ProviderScope.containerOf(tester.element(screen));
      final settings = container.read(readerSettingsProvider);
      await container
          .read(readerSettingsProvider.notifier)
          .updateSettings(
            settings.copyWith(readingMode: ReadingMode.horizontal),
          );
      await tester.pumpAndSettle();
      final book = find.byType(EpubNativeView);
      final before = tester.getRect(book);
      final lines = _visibleParagraphs(tester);
      final title = find.byKey(const ValueKey('reader-current-chapter'));
      final titleBounds = tester.getRect(title);
      expect(titleBounds.bottom, lessThanOrEqualTo(before.top));
      expect(lines.first.$2 - titleBounds.bottom, lessThan(AppSpacing.lg));
      final systemBars = FakeViewPadding(
        top: 32 * tester.view.devicePixelRatio,
        bottom: 24 * tester.view.devicePixelRatio,
      );
      addTearDown(tester.view.resetPadding);
      addTearDown(tester.view.resetViewPadding);

      await _showControls(tester);
      tester.view.padding = systemBars;
      tester.view.viewPadding = systemBars;
      await tester.pumpAndSettle();
      final topBar = find.byKey(const ValueKey('reader-top-bar'));
      final bottomBar = find.byKey(const ValueKey('reader-bottom-bar'));
      expect(tester.getRect(book), before);
      expect(before.top, greaterThanOrEqualTo(tester.getRect(topBar).bottom));
      expect(before.bottom, lessThanOrEqualTo(tester.getRect(bottomBar).top));
      expect(tester.getRect(topBar).contains(titleBounds.center), isTrue);
      expect(_visibleParagraphs(tester), lines);

      await _showControls(tester);
      tester.view.padding = const FakeViewPadding();
      tester.view.viewPadding = const FakeViewPadding();
      await tester.pumpAndSettle();
      expect(tester.getRect(book), before);
      expect(_visibleParagraphs(tester), lines);
      await tester.pumpWidget(const SizedBox.shrink());
    },
    variant: TargetPlatformVariant.only(TargetPlatform.android),
  );

  testWidgets(
    'paged EPUB keeps dimmed paper in exposed top and bottom bands without folio',
    (tester) async {
      const settings = ReaderSettings(
        readingMode: ReadingMode.horizontal,
        enableDualPageSpread: false,
        backgroundColor: 0xFFFFCF80,
        textColor: 0xFF102840,
        textContrast: 0.7,
        brightness: 0.5,
      );
      await sharedPrefs.setString(
        'reader_settings',
        jsonEncode(settings.toJson()),
      );
      final systemBars = FakeViewPadding(
        top: 32 * tester.view.devicePixelRatio,
        bottom: 24 * tester.view.devicePixelRatio,
      );
      tester.view.padding = systemBars;
      tester.view.viewPadding = systemBars;
      addTearDown(tester.view.resetPadding);
      addTearDown(tester.view.resetViewPadding);

      final captureKey = GlobalKey();
      await tester.pumpWidget(
        RepaintBoundary(
          key: captureKey,
          child: _app(readable.copyWith(pageCount: 240)),
        ),
      );
      await tester.tap(find.text('Open library'));
      await tester.pumpAndSettle();
      await _openReader(tester);
      expect(find.byKey(const ValueKey('reader-page-number')), findsOneWidget);

      final container = ProviderScope.containerOf(
        tester.element(find.byType(ReaderScreen)),
      );
      await container
          .read(readerSettingsProvider.notifier)
          .updateSettings(settings.copyWith(showPageNumber: false));
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('reader-page-number')), findsNothing);

      final viewport = tester.getRect(find.byKey(captureKey));
      final book = tester.getRect(find.byType(EpubNativeView));
      expect(book.top, greaterThan(viewport.top + 32));
      expect(book.bottom, lessThan(viewport.bottom - 24));
      expect(
        tester.getRect(find.byKey(const ValueKey('reader-top-bar'))).bottom,
        lessThanOrEqualTo(viewport.top),
      );
      expect(
        tester.getRect(find.byKey(const ValueKey('reader-bottom-bar'))).top,
        greaterThanOrEqualTo(viewport.bottom),
      );

      final boundary =
          captureKey.currentContext!.findRenderObject()!
              as RenderRepaintBoundary;
      // Rasterization needs the real event loop, not the widget fake clock.
      final pixels = await tester.runAsync(() async {
        final image = await boundary.toImage(pixelRatio: 1);
        try {
          return await image.toByteData(format: ui.ImageByteFormat.rawRgba);
        } finally {
          image.dispose();
        }
      });
      expect(pixels, isNotNull);
      final paper = Color.alphaBlend(
        Colors.black.withAlpha(100),
        Color(settings.backgroundColor),
      );
      final expectedRgba = [
        (paper.toARGB32() >> 16) & 0xFF,
        (paper.toARGB32() >> 8) & 0xFF,
        paper.toARGB32() & 0xFF,
        0xFF,
      ];
      // Sample actual composited pixels in both system insets and the vacant
      // toolbar rows; checking Scaffold.backgroundColor alone misses overlays.
      for (final y in [
        8,
        (book.top - viewport.top - 8).round(),
        (book.bottom - viewport.top + 8).round(),
        viewport.height.round() - 8,
      ]) {
        final offset = (y * viewport.width.round() + 4) * 4;
        expect(
          pixels!.buffer.asUint8List(pixels.offsetInBytes + offset, 4),
          orderedEquals(expectedRgba),
          reason: 'Exposed reader band at y=$y must match dimmed paper',
        );
      }
      await tester.pumpWidget(const SizedBox.shrink());
    },
    variant: TargetPlatformVariant.only(TargetPlatform.android),
  );

  testWidgets('paged EPUB shows an estimate, then the exact passive folio', (
    tester,
  ) async {
    await sharedPrefs.setString(
      'reader_settings',
      jsonEncode(
        const ReaderSettings(
          readingMode: ReadingMode.horizontal,
          enableDualPageSpread: false,
        ).toJson(),
      ),
    );
    await _open(tester, readable.copyWith(pageCount: 240));
    final folio = find.byKey(const ValueKey('reader-page-number'));
    final book = find.byType(EpubNativeView);
    final readingArea = tester.getRect(book);
    String? displayed() => tester.widget<Text>(folio).data;
    expect(displayed(), '≈1/240');
    final provisionalBounds = tester.getRect(folio);
    for (var tick = 0; tick < 150 && displayed()!.startsWith('≈'); tick++) {
      await tester.pump(const Duration(milliseconds: 16));
    }
    expect(displayed(), matches(r'^1/[1-9]\d*$'));
    final total = int.parse(displayed()!.split('/').last);
    expect(tester.widget<Text>(folio).semanticsLabel, 'Page 1 of $total');
    final bounds = tester.getRect(folio);
    expect(bounds.top, greaterThanOrEqualTo(readingArea.bottom));
    expect(bounds.center, provisionalBounds.center);
    expect(bounds.center.dx, closeTo(readingArea.center.dx, 0.5));

    await tester.sendKeyEvent(LogicalKeyboardKey.arrowRight);
    await tester.pumpAndSettle();
    expect(displayed(), '2/$total');
    expect(tester.getRect(folio).center, bounds.center);
    expect(tester.getRect(book), readingArea);

    await tester.sendKeyEvent(LogicalKeyboardKey.arrowLeft);
    await tester.pumpAndSettle();
    expect(displayed(), '1/$total');

    final container = ProviderScope.containerOf(tester.element(book));
    final initial = container.read(readerSettingsProvider);
    final notifier = container.read(readerSettingsProvider.notifier);
    await notifier.updateSettings(
      initial.copyWith(pageNumberAlignment: ReaderPageNumberAlignment.left),
    );
    await tester.pumpAndSettle();
    expect(tester.getCenter(folio).dx, lessThan(readingArea.center.dx));
    expect(displayed(), '1/$total');
    expect(tester.getRect(book), readingArea);

    await notifier.updateSettings(
      initial.copyWith(pageNumberAlignment: ReaderPageNumberAlignment.right),
    );
    await tester.pumpAndSettle();
    expect(tester.getCenter(folio).dx, greaterThan(readingArea.center.dx));
    expect(displayed(), '1/$total');
    expect(tester.getRect(book), readingArea);

    await notifier.updateSettings(initial.copyWith(showPageNumber: false));
    await tester.pumpAndSettle();
    expect(folio, findsNothing);
    expect(tester.getRect(book).bottom, greaterThan(readingArea.bottom));
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('a raw FB2 opens with working chapter navigation', (
    tester,
  ) async {
    await _open(tester, plainFb2);
    expect(
      _visibleParagraphs(tester).map((line) => line.$1),
      contains(fb2Passage),
    );
    await _showControls(tester);
    await tester.tap(find.byIcon(Icons.format_list_bulleted));
    await tester.pumpAndSettle();
    await tester.tap(
      find.descendant(of: find.byType(Drawer), matching: find.text('The mill')),
    );
    await tester.pumpAndSettle();
    expect(
      tester
          .widgetList<RichText>(find.byType(RichText))
          .map((text) => text.text.toPlainText()),
      contains('The mill is closed for winter.'),
    );
    await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
    await tester.sendKeyEvent(LogicalKeyboardKey.keyF);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
    await tester.pumpAndSettle();
    final panel = find.byType(ReaderSearchPanel);
    await tester.enterText(
      find.descendant(of: panel, matching: find.byType(TextField)),
      'narrow river',
    );
    await tester.pump(const Duration(milliseconds: 350));
    await _waitForSearchResults(tester, 1);
    final match = find.descendant(of: panel, matching: find.byType(ListTile));
    expect(match, findsOneWidget);
    await tester.tap(match);
    await tester.pumpAndSettle();
    expect(
      _visibleParagraphs(tester).map((line) => line.$1),
      contains(fb2Passage),
    );
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('edit the saved highlight directly in a paginated FB2.ZIP', (
    tester,
  ) async {
    await sharedPrefs.setString(
      'reader_settings',
      jsonEncode(
        const ReaderSettings(readingMode: ReadingMode.horizontal).toJson(),
      ),
    );
    final parsed = await tester.runAsync(
      () async => Fb2Parser.parse(
        await File(zippedFb2.fileUrl!).readAsBytes(),
        zipped: true,
      ),
    );
    final first = parsed!.chapters.first;
    final paragraph =
        contentLeaves(
          XhtmlParser(
            html: first.htmlContent,
            images: parsed.images,
            documentPath: first.fileName,
            baseStyle: const TextStyle(),
          ).parse(),
        ).whereType<TextBlock>().firstWhere(
          (block) => block.span.toPlainText() == fb2Passage,
        );
    final highlight = HighlightDto(
      id: 'river-highlight',
      bookId: zippedFb2.id,
      text: fb2Passage,
      location: EpubCfi(
        spineIndex: 0,
        startOffset: paragraph.charStart,
        endOffset: paragraph.charEnd,
        hasExactCharOffset: true,
      ).toJson(),
      color: '#FFEB3B',
      createdAt: DateTime(2026),
    );
    highlights.values[highlight.id] = highlight;
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(390, 844);
    addTearDown(tester.view.resetDevicePixelRatio);
    addTearDown(tester.view.resetPhysicalSize);
    await _open(tester, zippedFb2);
    final book = find.byType(EpubNativeView);
    final originalArea = tester.getRect(book);
    final menu = find.byKey(const ValueKey('reader-highlight-actions'));
    Finder action(String label) =>
        find.descendant(of: menu, matching: find.byTooltip(label));
    Offset glyph(int offset) {
      final render = find
          .descendant(of: book, matching: find.byType(RichText))
          .evaluate()
          .map((element) => element.renderObject)
          .whereType<RenderParagraph>()
          .firstWhere((render) => render.text.toPlainText() == fb2Passage);
      return render.localToGlobal(
        render
            .getBoxesForSelection(
              TextSelection(
                baseOffset: readerDisplayOffset(render.text, offset),
                extentOffset: readerDisplayOffset(render.text, offset + 1),
              ),
            )
            .first
            .toRect()
            .center,
      );
    }

    Future<void> openAt(int offset) async {
      await tester.tapAt(glyph(offset));
      await tester.pump(const Duration(milliseconds: 350));
      await tester.pumpAndSettle();
      expect(menu, findsOneWidget);
    }

    await openAt(4);
    expect(tester.getRect(menu).intersect(originalArea).height, greaterThan(0));
    expect(tester.getRect(menu).contains(glyph(4)), isFalse);
    await tester.tapAt(originalArea.center);
    await tester.pumpAndSettle();
    expect(menu, findsNothing);
    await openAt(4);
    await tester.tap(action('Highlight color: Blue'));
    await tester.pumpAndSettle();
    expect(
      highlights.values.values.single,
      highlight.copyWith(color: '#42A5F5'),
    );
    await tester.tap(action('Add note'));
    await tester.pumpAndSettle();
    final dialog = find.byType(AlertDialog);
    await tester.enterText(
      find.descendant(of: dialog, matching: find.byType(TextField)),
      'Cross here on the way back.',
    );
    await tester.tap(find.widgetWithText(FilledButton, 'Save'));
    await tester.pumpAndSettle();
    expect(highlights.values.values.single.note, 'Cross here on the way back.');
    await openAt(18);
    expect(action('Edit note'), findsOneWidget);
    await tester.tap(action('Delete highlight'));
    await tester.pumpAndSettle();
    expect(highlights.values.containsKey(highlight.id), isTrue);
    await tester.tap(find.widgetWithText(FilledButton, 'Delete'));
    await tester.pumpAndSettle();
    expect(highlights.values, isEmpty);
    expect(menu, findsNothing);
    expect(tester.getRect(book), originalArea);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets(
    'bookmarks survive reopening and navigate separately from highlights',
    (tester) async {
      await _open(tester, readable);
      await tester.drag(find.byType(EpubNativeView), const Offset(0, -800));
      await tester.pumpAndSettle();
      await _showControls(tester);
      await tester.tap(find.byIcon(Icons.bookmark_add_outlined));
      await tester.pumpAndSettle();
      final bookmark = bookmarks.values.values.single;
      final saved = EpubLocation.fromJson(bookmark.location)!;
      expect(saved.charOffset, greaterThan(0));
      await tester.tap(find.byIcon(Icons.arrow_back));
      await tester.pumpAndSettle();
      await _openReader(tester);
      await tester.drag(find.byType(EpubNativeView), const Offset(0, -900));
      await tester.pumpAndSettle();
      await _showControls(tester);
      await _openAnnotations(tester);
      final panel = find.byType(ReaderAnnotationsPanel);
      expect(
        find.descendant(of: panel, matching: find.byType(ListTile)),
        findsNothing,
      );
      await tester.tap(find.text('Bookmarks'));
      await tester.pumpAndSettle();
      await tester.tap(
        find.descendant(of: panel, matching: find.byType(ListTile)),
      );
      await tester.pumpAndSettle();
      _expectSavedTextVisible(tester, saved);
      await _showControls(tester);
      await _openAnnotations(tester);
      await tester.tap(find.text('Bookmarks'));
      await tester.pumpAndSettle();
      await tester.tap(
        find.descendant(of: panel, matching: find.byIcon(Icons.delete_outline)),
      );
      await tester.pumpAndSettle();
      expect(bookmarks.values, isEmpty);
      expect(
        find.descendant(of: panel, matching: find.byType(ListTile)),
        findsNothing,
      );
      await tester.pumpWidget(const SizedBox.shrink());
    },
  );

  testWidgets('a nearby bookmark removes the original saved target', (
    tester,
  ) async {
    await _open(tester, readable);
    await _showControls(tester);
    await tester.tap(find.byIcon(Icons.bookmark_add_outlined));
    await tester.pumpAndSettle();
    final saved = bookmarks.values.values.single;
    final savedLocation = saved.location;
    expect(EpubLocation.fromJson(savedLocation)!.charOffset, 0);

    await tester.drag(find.byType(EpubNativeView), const Offset(0, -70));
    await tester.pumpAndSettle();
    await tester.pump(const Duration(seconds: 1));
    await tester.pumpAndSettle();
    final nearby = EpubLocation.fromJson(progress.persisted!.location)!;
    expect(nearby.charOffset, inInclusiveRange(1, 400));
    expect(bookmarks.values.values.single.location, savedLocation);
    expect(find.byIcon(Icons.bookmark), findsOneWidget);

    await tester.tap(find.byIcon(Icons.bookmark));
    await tester.pumpAndSettle();
    expect(bookmarks.values, isEmpty);
    expect(find.byIcon(Icons.bookmark_add_outlined), findsOneWidget);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('an invalid EPUB mounts no reader and preserves saved progress', (
    tester,
  ) async {
    final existing = ReadingProgressDto(
      bookId: corrupt.id,
      percentage: 42,
      location: 'saved-before-error',
      updatedAt: DateTime(2026),
    );
    progress.persisted = existing;
    await _open(tester, corrupt);
    expect(find.byType(EpubNativeView), findsNothing);
    expect(progress.persisted, existing);
    await tester.tap(find.byType(BackButton));
    await tester.pumpAndSettle();
    expect(find.text('Open reader'), findsOneWidget);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets(
    'closing and reopening restores the saved text near the reading edge',
    (tester) async {
      await _open(tester, readable);
      await tester.drag(find.byType(EpubNativeView), const Offset(0, -500));
      await tester.pumpAndSettle();
      await tester.tapAt(tester.getCenter(find.byType(EpubNativeView)));
      await tester.pumpAndSettle();
      await tester.tap(find.byIcon(Icons.arrow_back));
      await tester.pumpAndSettle();
      expect(progress.persisted?.percentage, greaterThan(0));
      final location = EpubLocation.fromJson(progress.persisted!.location)!;
      expect(find.text('Open reader'), findsOneWidget);
      await _openReader(tester);
      _expectSavedTextVisible(tester, location);
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump();
    },
  );

  testWidgets(
    'a save failure keeps the book readable and the position retryable',
    (tester) async {
      await _open(tester, readable);
      progress.failWrites = true;
      await tester.drag(find.byType(EpubNativeView), const Offset(0, -500));
      await tester.pumpAndSettle();
      await tester.pump(const Duration(seconds: 1));
      await tester.pump();
      expect(find.byType(EpubNativeView), findsOneWidget);
      progress.failWrites = false;
      await tester.tapAt(tester.getCenter(find.byType(EpubNativeView)));
      await tester.pumpAndSettle();
      await tester.tap(find.byIcon(Icons.arrow_back));
      await tester.pumpAndSettle();
      expect(progress.persisted?.percentage, greaterThan(0));
      expect(find.text('Open reader'), findsOneWidget);
      await tester.pumpWidget(const SizedBox.shrink());
    },
  );

  testWidgets(
    'a slow toolbar close cannot pop the previous route after system back',
    (tester) async {
      await _open(tester, readable);
      progress.writeGate = Completer<void>();
      await tester.drag(find.byType(EpubNativeView), const Offset(0, -500));
      await tester.pumpAndSettle();
      await tester.tapAt(tester.getCenter(find.byType(EpubNativeView)));
      await tester.pumpAndSettle();
      await tester.tap(find.byIcon(Icons.arrow_back));
      await tester.pump();
      tester.state<NavigatorState>(find.byType(Navigator)).pop();
      await tester.pump(const Duration(milliseconds: 100));
      progress.writeGate!.complete();
      await tester.pumpAndSettle();
      expect(find.text('Open reader'), findsOneWidget);
      expect(find.text('Open library'), findsNothing);
      expect(progress.persisted?.percentage, greaterThan(0));
      await tester.pumpWidget(const SizedBox.shrink());
    },
  );
}
