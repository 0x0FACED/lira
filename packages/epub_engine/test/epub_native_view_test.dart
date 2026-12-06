import 'dart:async';
import 'dart:convert';
import 'dart:ui' as ui;

import 'package:archive/archive.dart';
import 'package:epub_engine/epub_engine.dart';
import 'package:flutter/material.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:flutter_svg/flutter_svg.dart';

ParsedEpub _book() => ParsedEpub(
  title: 'Reader regression book',
  author: 'Lira',
  chapters: [
    for (final name in ['FIRST', 'SECOND', 'THIRD'])
      EpubChapter(
        title: name,
        fileName: '${name.toLowerCase()}.xhtml',
        htmlContent:
            '<html><body><h1>$name CHAPTER</h1>'
            '${List.generate(12, (i) => '<p>$name paragraph $i. ${'Readable content. ' * 8}</p>').join()}'
            '</body></html>',
      ),
  ],
  toc: const [],
  images: const {},
);

class _ObservedChapter extends EpubChapter {
  final VoidCallback onRead;

  _ObservedChapter({
    required super.title,
    required super.fileName,
    required super.htmlContent,
    required this.onRead,
  });

  @override
  String get htmlContent {
    onRead();
    return super.htmlContent;
  }
}

class _ObservedImageCompleter extends OneFrameImageStreamCompleter {
  int addedListeners = 0;

  _ObservedImageCompleter(super.image);

  @override
  void addListener(ImageStreamListener listener) {
    addedListeners++;
    super.addListener(listener);
  }
}

ParsedEpub _paginationBook() => ParsedEpub(
  title: 'Incremental pagination',
  author: 'Lira',
  chapters: [
    for (var chapter = 0; chapter < 8; chapter++)
      EpubChapter(
        title: 'Chapter $chapter',
        fileName: 'chapter$chapter.xhtml',
        htmlContent:
            '<p>${List.generate(160, (unit) => '[C$chapter:${unit.toString().padLeft(3, '0')}] 😀 á readable content. ').join()}</p>',
      ),
  ],
  toc: const [],
  images: const {},
);

EpubLocation _paginationLocation(ParsedEpub book, int chapter, String marker) {
  final text = XhtmlParser(
    html: book.chapters[chapter].htmlContent,
    images: const {},
    baseStyle: const TextStyle(fontSize: 18),
  ).parse().whereType<TextBlock>().single.span.toPlainText();
  final offset = text.indexOf(marker);
  expect(offset, greaterThanOrEqualTo(0));
  return EpubLocation.fromPosition(
    chapterIndex: chapter,
    charOffset: offset,
    hasExactCharOffset: true,
  );
}

String _renderedText(WidgetTester tester) => tester
    .widgetList<RichText>(find.byType(RichText))
    .map((widget) => widget.text.toPlainText())
    .join('\n');

Widget _frame(Widget child, {Size size = const Size(600, 400)}) => MaterialApp(
  home: Align(
    alignment: Alignment.topLeft,
    child: SizedBox(width: size.width, height: size.height, child: child),
  ),
);

Future<ParsedEpub> _encodedHrefBook() async {
  final files = <String, String>{
    'mimetype': 'application/epub+zip',
    'META-INF/container.xml':
        '<container xmlns="urn:oasis:names:tc:opendocument:xmlns:container">'
        '<rootfiles><rootfile full-path="OEBPS/content.opf" '
        'media-type="application/oebps-package+xml"/></rootfiles></container>',
    'OEBPS/content.opf':
        '<package xmlns="http://www.idpf.org/2007/opf" version="3.0">'
        '<metadata xmlns:dc="http://purl.org/dc/elements/1.1/">'
        '<dc:title>Encoded links</dc:title></metadata><manifest>'
        '<item id="first" href="text%20dir/first%20chapter.xhtml" media-type="application/xhtml+xml"/>'
        '<item id="second" href="text%20dir/second%20chapter.xhtml" media-type="application/xhtml+xml"/>'
        '</manifest><spine><itemref idref="first"/><itemref idref="second"/></spine></package>',
    'OEBPS/text dir/first chapter.xhtml':
        '<html><body><p>'
        '<a href="../text%20dir/second%20chapter.xhtml#deep%20anchor">'
        'Open destination</a></p></body></html>',
    'OEBPS/text dir/second chapter.xhtml':
        '<html><body>'
        '<p>${'Before destination. ' * 100}</p>'
        '<p id="deep anchor">DEEP DESTINATION</p></body></html>',
  };
  final archive = Archive();
  for (final entry in files.entries) {
    final bytes = utf8.encode(entry.value);
    archive.addFile(ArchiveFile(entry.key, bytes.length, bytes));
  }
  return EpubParser.parse(Uint8List.fromList(ZipEncoder().encode(archive)!));
}

String _topVisibleText(WidgetTester tester) {
  RenderParagraph? first;
  var firstTop = double.infinity;
  for (final element in find.byType(RichText).evaluate()) {
    final render = element.renderObject! as RenderParagraph;
    final top = render.localToGlobal(Offset.zero).dy;
    if (top + render.size.height <= 24 || top >= 400 || top >= firstTop)
      continue;
    first = render;
    firstTop = top;
  }
  if (first == null) return '';
  final position = first.getPositionForOffset(
    Offset(0, (24 - firstTop).clamp(0.0, double.infinity)),
  );
  final text = first.text.toPlainText();
  final sourceOffset = readerSourceOffset(first.text, position.offset);
  final end = (sourceOffset + 200).clamp(0, text.length);
  return text.substring(sourceOffset, end);
}

ParsedEpub _htmlBook(String html, {Map<String, Uint8List> images = const {}}) =>
    ParsedEpub(
      title: 'Layout regressions',
      author: 'Lira',
      chapters: [
        EpubChapter(
          title: 'Chapter',
          fileName: 'OEBPS/text/chapter.xhtml',
          htmlContent: '<html><body>$html</body></html>',
        ),
      ],
      toc: const [],
      images: images,
    );

RenderParagraph _paragraph(WidgetTester tester, String text) =>
    tester.renderObject<RenderParagraph>(
      find.descendant(of: find.text(text), matching: find.byType(RichText)),
    );

Iterable<RenderParagraph> _visibleParagraphs(
  WidgetTester tester,
  Rect viewport,
) sync* {
  for (final element in find.byType(RichText).evaluate()) {
    final render = element.renderObject;
    if (render is! RenderParagraph || !render.attached || !render.hasSize) {
      continue;
    }
    final bounds = MatrixUtils.transformRect(
      render.getTransformTo(null),
      Offset.zero & render.size,
    );
    if (bounds.overlaps(viewport)) yield render;
  }
}

TextSelection _sourceSelection(RenderParagraph paragraph, int start, int end) =>
    TextSelection(
      baseOffset: readerDisplayOffset(paragraph.text, start),
      extentOffset: readerDisplayOffset(paragraph.text, end),
    );

TextStyle _renderedStyleAt(RenderParagraph paragraph, int sourceOffset) {
  TextStyle visit(InlineSpan span, int offset, TextStyle inherited) {
    final style = inherited.merge(span.style);
    if (span is! TextSpan) return style;
    final ownLength = span.text?.length ?? 0;
    if (offset < ownLength) return style;
    offset -= ownLength;
    for (final child in span.children ?? const <InlineSpan>[]) {
      final length = child.toPlainText(includeSemanticsLabels: false).length;
      if (offset < length) return visit(child, offset, style);
      offset -= length;
    }
    return style;
  }

  return visit(
    paragraph.text,
    readerDisplayOffset(paragraph.text, sourceOffset),
    const TextStyle(),
  );
}

void _expectFragmentVisible(
  WidgetTester tester,
  String fragment,
  Rect viewport,
) {
  final boxes = <Rect>[];
  for (final paragraph in _visibleParagraphs(tester, viewport)) {
    final index = paragraph.text.toPlainText().indexOf(fragment);
    if (index < 0) continue;
    boxes.addAll(
      paragraph
          .getBoxesForSelection(
            _sourceSelection(paragraph, index, index + fragment.length),
          )
          .map(
            (box) => MatrixUtils.transformRect(
              paragraph.getTransformTo(null),
              box.toRect(),
            ),
          ),
    );
  }
  expect(
    boxes.any((box) => box.overlaps(viewport)),
    isTrue,
    reason: 'The saved text must be painted in every transitional frame',
  );
}

Future<void> _pumpEveryFrame(WidgetTester tester, VoidCallback check) async {
  var frames = 0;
  do {
    await tester.pump(const Duration(milliseconds: 16));
    check();
    frames++;
    expect(
      frames,
      lessThan(30),
      reason: 'Reflow must settle without a frame loop',
    );
  } while (tester.binding.hasScheduledFrame);
}

Future<void> _pumpUntilExactPageReport(
  WidgetTester tester,
  List<({int current, int total})?> reports, {
  bool Function(({int current, int total}) value)? matches,
}) async {
  for (var frame = 0; frame < 2000; frame++) {
    await tester.pump(const Duration(milliseconds: 16));
    final latest = reports.isEmpty ? null : reports.last;
    if (latest != null &&
        (matches == null || matches(latest)) &&
        !tester.binding.hasScheduledFrame) {
      return;
    }
  }
  fail('An exact page report must arrive within 32 seconds of fake time');
}

Future<void> _tapFirstGlyph(WidgetTester tester, String text) {
  final paragraph = _paragraph(tester, text);
  final box = paragraph
      .getBoxesForSelection(_sourceSelection(paragraph, 0, 1))
      .first;
  return tester.tapAt(paragraph.localToGlobal(box.toRect().center));
}

Rect _cellRect(WidgetTester tester, String text) => tester.getRect(
  find.ancestor(of: find.text(text), matching: find.byType(Positioned)).first,
);

Future<Uint8List> _rasterBytes(int width, int height) async {
  final recorder = ui.PictureRecorder();
  ui.Canvas(recorder).drawRect(
    Rect.fromLTWH(0, 0, width.toDouble(), height.toDouble()),
    ui.Paint()..color = const Color(0xffff0000),
  );
  final picture = recorder.endRecording();
  final image = await picture.toImage(width, height);
  final data = await image.toByteData(format: ui.ImageByteFormat.png);
  image.dispose();
  picture.dispose();
  return data!.buffer.asUint8List(data.offsetInBytes, data.lengthInBytes);
}

Future<void> _selectTextRange(
  WidgetTester tester,
  String startText,
  String endText, {
  bool reverse = false,
}) async {
  final start = _paragraph(tester, startText);
  final end = _paragraph(tester, endText);
  Rect glyph(RenderParagraph paragraph, String text, bool last) {
    final index = last ? text.length - 1 : 0;
    return paragraph
        .getBoxesForSelection(_sourceSelection(paragraph, index, index + 1))
        .first
        .toRect();
  }

  Offset edge(Rect box, bool last) =>
      Offset(last ? box.right - 1 : box.left + 1, box.center.dy);

  final first = glyph(start, startText, reverse);
  final last = glyph(end, endText, !reverse);
  final gesture = await tester.startGesture(
    start.localToGlobal(edge(first, reverse)),
    kind: PointerDeviceKind.mouse,
  );
  await tester.pump();
  await gesture.moveTo(end.localToGlobal(edge(last, !reverse)));
  await tester.pump();
  await gesture.up();
  await tester.pumpAndSettle();
}

void main() {
  testWidgets(
    'deep vertical restore builds only nearby paragraph ranges and stays put',
    (tester) async {
      final paragraphs = [
        for (var i = 0; i < 817; i++)
          '😀 á [P${i.toString().padLeft(4, '0')}] '
              '${'Readable content. ' * 10}',
      ];
      final html = paragraphs.map((text) => '<p>$text</p>').join();
      final blocks = XhtmlParser(
        html: html,
        images: const {},
        baseStyle: const TextStyle(fontSize: 18),
      ).parse();
      final target = EpubLocation.fromPosition(
        chapterIndex: 1,
        charOffset: blocks[650].charStart + paragraphs[650].indexOf('[P0650]'),
        hasExactCharOffset: true,
      );
      final book = ParsedEpub(
        title: 'Long opening chapter',
        author: 'Lira',
        chapters: [
          EpubChapter(
            title: 'Other chapter',
            fileName: 'other.xhtml',
            htmlContent: '<p>WRONG OPENING CHAPTER</p>',
          ),
          EpubChapter(
            title: 'Long chapter',
            fileName: 'long.xhtml',
            htmlContent: html,
          ),
        ],
        toc: const [],
        images: const {},
      );
      final key = GlobalKey<EpubNativeViewState>();
      var settings = const ReaderSettings();
      EpubLocation? latest;
      late StateSetter rebuild;
      await tester.pumpWidget(
        StatefulBuilder(
          builder: (context, setState) {
            rebuild = setState;
            return _frame(
              EpubNativeView(
                key: key,
                epub: book,
                initialLocation: target,
                settings: settings,
                theme: ThemeData.dark(),
                onPositionBeforeProgress: (location) => latest = location,
              ),
            );
          },
        ),
      );
      // Check the first content frame, not merely the eventual scroll target.
      expect(_topVisibleText(tester), contains('[P0650]'));
      expect(latest!.chapterIndex, target.chapterIndex);
      expect(latest!.charOffset, target.charOffset);
      expect(_renderedText(tester), isNot(contains('[P0000]')));
      expect(_renderedText(tester), isNot(contains('[P0816]')));
      expect(find.byType(SelectionArea), findsOneWidget);
      await tester.pumpAndSettle();
      final opening = _topVisibleText(tester);
      rebuild(() {});
      await tester.pumpAndSettle();
      expect(_topVisibleText(tester), opening);

      await tester.drag(find.byType(EpubNativeView), const Offset(0, -420));
      await tester.pumpAndSettle();
      final scrolled = _topVisibleText(tester);
      final saved = latest!;
      expect(scrolled, isNot(opening));
      expect(saved.charOffset, greaterThan(target.charOffset));
      rebuild(() {});
      await tester.pumpAndSettle();
      expect(_topVisibleText(tester), scrolled);

      rebuild(() => settings = settings.copyWith(fontSize: 22));
      await tester.pump();
      expect(_renderedText(tester), isNot(contains('WRONG OPENING CHAPTER')));
      expect(latest!.chapterIndex, saved.chapterIndex);
      expect(latest!.charOffset, saved.charOffset);
      await tester.pumpAndSettle();

      key.currentState!.goToLocation(target);
      await tester.pump();
      expect(_topVisibleText(tester), contains('[P0650]'));
      expect(latest!.charOffset, target.charOffset);
    },
  );

  testWidgets('selection spans vertical parts in the same chapter', (
    tester,
  ) async {
    final paragraphs = [for (var i = 0; i < 10; i++) 'PART $i selectable'];
    final book = _htmlBook(paragraphs.map((text) => '<p>$text</p>').join());
    final elements = XhtmlParser(
      html: book.chapters.single.htmlContent,
      images: const {},
      baseStyle: const TextStyle(fontSize: 18),
    ).parse();
    String? selected;
    EpubLocation? selection;
    await tester.pumpWidget(
      _frame(
        EpubNativeView(
          epub: book,
          settings: const ReaderSettings(
            fontSize: 14,
            lineHeight: 1,
            paragraphSpacing: 0,
          ),
          theme: ThemeData.dark(),
          onTextSelected: (text, location) {
            if (text.isNotEmpty) {
              selected = text;
              selection = EpubLocation.fromJson(location);
            }
          },
        ),
      ),
    );
    await tester.pumpAndSettle();
    for (final reverse in [false, true]) {
      await _selectTextRange(
        tester,
        reverse ? paragraphs[9] : paragraphs[6],
        reverse ? paragraphs[6] : paragraphs[9],
        reverse: reverse,
      );
      expect(selected, contains(paragraphs[6]));
      expect(selected, contains(paragraphs[9]));
      expect(selection!.chapterIndex, 0);
      expect(selection!.startOffset, elements[6].charStart);
      expect(selection!.endOffset, elements[9].charEnd);
    }
  });

  testWidgets('horizontal opening paints before parsing its first demand', (
    tester,
  ) async {
    var reads = 0;
    final book = ParsedEpub(
      title: 'Deferred first pagination',
      author: 'Lira',
      chapters: [
        _ObservedChapter(
          title: 'Chapter',
          fileName: 'chapter.xhtml',
          htmlContent: '<p>FIRST CONTENT ${'Readable content. ' * 100}</p>',
          onRead: () => reads++,
        ),
      ],
      toc: const [],
      images: const {},
    );
    await tester.pumpWidget(
      _frame(
        EpubNativeView(
          epub: book,
          settings: const ReaderSettings(
            readingMode: ReadingMode.horizontal,
            enableDualPageSpread: false,
          ),
          theme: ThemeData.dark(),
        ),
      ),
    );
    expect(reads, 0);
    expect(find.byType(CircularProgressIndicator), findsOneWidget);
    expect(_renderedText(tester), isNot(contains('FIRST CONTENT')));
    await tester.pumpAndSettle();
    expect(reads, greaterThan(0));
    expect(_renderedText(tester), contains('FIRST CONTENT'));
  });

  testWidgets(
    'selection anchors follow the active edge in both reading modes',
    (tester) async {
      for (final mode in ReadingMode.values) {
        Rect? anchor;
        final notifications = <String>[];
        await tester.pumpWidget(
          _frame(
            Padding(
              padding: const EdgeInsets.only(left: 20, top: 16),
              child: EpubNativeView(
                key: ValueKey(mode),
                epub: _htmlBook('<p>FIRST EDGE</p><p>SECOND EDGE</p>'),
                settings: ReaderSettings(
                  readingMode: mode,
                  enableDualPageSpread: false,
                ),
                theme: ThemeData.dark(),
                onTextSelected: (text, _) {
                  if (text.isNotEmpty) notifications.add('text');
                },
                onSelectionAnchorChanged: (value) {
                  anchor = value;
                  if (value != null) notifications.add('anchor');
                },
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();
        await _selectTextRange(tester, 'FIRST EDGE', 'SECOND EDGE');
        final second = _paragraph(tester, 'SECOND EDGE');
        final secondBounds = second.localToGlobal(Offset.zero) & second.size;
        expect(anchor, isNotNull, reason: '$mode');
        expect(
          anchor!.center.dy,
          inInclusiveRange(secondBounds.top, secondBounds.bottom),
        );
        expect(anchor!.width, lessThanOrEqualTo(1.01));
        expect(
          notifications.indexOf('text'),
          lessThan(notifications.indexOf('anchor')),
        );

        await _selectTextRange(
          tester,
          'SECOND EDGE',
          'FIRST EDGE',
          reverse: true,
        );
        final first = _paragraph(tester, 'FIRST EDGE');
        final firstBounds = first.localToGlobal(Offset.zero) & first.size;
        expect(anchor, isNotNull, reason: 'Reverse drag in $mode');
        expect(
          anchor!.center.dy,
          inInclusiveRange(firstBounds.top, firstBounds.bottom),
        );

        final container = tester.widget<SelectionContainer>(
          find
              .ancestor(
                of: find.text('FIRST EDGE'),
                matching: find.byType(SelectionContainer),
              )
              .first,
        );
        final delegate = container.delegate!;
        // The two native handle identities are not sorted by screen position.
        // Moving the start handle must anchor the start, not the selection box.
        final start = first
            .getBoxesForSelection(_sourceSelection(first, 1, 2))
            .first
            .toRect();
        delegate.dispatchSelectionEvent(
          SelectionEdgeUpdateEvent.forStart(
            globalPosition: first.localToGlobal(start.center),
          ),
        );
        await tester.pumpAndSettle();
        expect(anchor, isNotNull);
        expect(
          anchor!.center.dy,
          inInclusiveRange(firstBounds.top, firstBounds.bottom),
        );
        delegate.dispatchSelectionEvent(const ClearSelectionEvent());
        await tester.pumpAndSettle();
        expect(anchor, isNull);
      }
    },
  );

  testWidgets(
    'native touch selection publishes an anchor without a text callback',
    (tester) async {
      for (final mode in ReadingMode.values) {
        Rect? anchor;
        await tester.pumpWidget(
          _frame(
            EpubNativeView(
              key: ValueKey(mode),
              epub: _htmlBook('<p>Native touch selection</p>'),
              settings: ReaderSettings(
                readingMode: mode,
                enableDualPageSpread: false,
              ),
              theme: ThemeData.dark(),
              onSelectionAnchorChanged: (value) => anchor = value,
            ),
          ),
        );
        await tester.pumpAndSettle();
        final paragraph = _paragraph(tester, 'Native touch selection');
        final glyph = paragraph
            .getBoxesForSelection(_sourceSelection(paragraph, 0, 1))
            .first
            .toRect();
        await tester.longPressAt(paragraph.localToGlobal(glyph.center));
        await tester.pumpAndSettle();
        expect(anchor, isNotNull, reason: '$mode');
        expect(
          anchor!.center.dy,
          inInclusiveRange(
            paragraph.localToGlobal(Offset.zero).dy,
            paragraph.localToGlobal(Offset(0, paragraph.size.height)).dy,
          ),
        );
      }
    },
  );

  testWidgets(
    'vertical chapter-boundary selections anchor the actual drag direction',
    (tester) async {
      Rect? anchor;
      await tester.pumpWidget(
        _frame(
          EpubNativeView(
            epub: ParsedEpub(
              title: 'Selection across chapters',
              author: 'Lira',
              chapters: [
                for (final label in ['FIRST EDGE', 'SECOND EDGE'])
                  EpubChapter(
                    title: label,
                    fileName: '$label.xhtml',
                    htmlContent: '<p>$label</p>',
                  ),
              ],
              toc: const [],
              images: const {},
            ),
            settings: const ReaderSettings(),
            theme: ThemeData.dark(),
            // No text callback: geometry is independently observable.
            onSelectionAnchorChanged: (value) => anchor = value,
          ),
        ),
      );
      await tester.pumpAndSettle();
      for (final reverse in [false, true]) {
        await _selectTextRange(
          tester,
          reverse ? 'SECOND EDGE' : 'FIRST EDGE',
          reverse ? 'FIRST EDGE' : 'SECOND EDGE',
          reverse: reverse,
        );
        final target = _paragraph(
          tester,
          reverse ? 'FIRST EDGE' : 'SECOND EDGE',
        );
        final bounds = target.localToGlobal(Offset.zero) & target.size;
        expect(anchor, isNotNull);
        expect(anchor!.center.dy, inInclusiveRange(bounds.top, bounds.bottom));
      }
    },
  );

  testWidgets(
    'oversized horizontal-page scrolling hides an offscreen active edge',
    (tester) async {
      Rect? anchor;
      var geometryChanges = 0;
      await tester.pumpWidget(
        _frame(
          EpubNativeView(
            epub: _htmlBook(
              '<table><tr><td><p>VISIBLE EDGE</p>'
              '<p>${'Tall content. ' * 300}</p></td></tr></table>',
            ),
            settings: const ReaderSettings(
              readingMode: ReadingMode.horizontal,
              enableDualPageSpread: false,
            ),
            theme: ThemeData.dark(),
            onSelectionAnchorChanged: (value) {
              anchor = value;
              geometryChanges++;
            },
          ),
        ),
      );
      await tester.pumpAndSettle();
      await _selectTextRange(tester, 'VISIBLE EDGE', 'VISIBLE EDGE');
      expect(anchor, isNotNull);
      final before = anchor!;
      final scroll = tester
          .widget<SingleChildScrollView>(find.byType(SingleChildScrollView))
          .controller!;
      final beforeScroll = geometryChanges;
      scroll.jumpTo(5);
      await tester.pumpAndSettle();
      expect(anchor, isNotNull);
      expect(anchor!.top, closeTo(before.top - 5, 0.01));
      expect(geometryChanges, greaterThan(beforeScroll));
      scroll.jumpTo(250);
      await tester.pumpAndSettle();
      expect(anchor, isNull);
    },
  );

  testWidgets(
    'deep resume reports the saved locator before the exact percentage',
    (tester) async {
      final reads = List.filled(40, 0);
      final html = [
        for (var chapter = 0; chapter < reads.length; chapter++)
          '<p>CHAPTER $chapter. ${'Readable content. ' * (100 + chapter)}</p>',
      ];
      final weights = [
        for (final source in html)
          XhtmlParser(
            html: source,
            images: const {},
            baseStyle: const TextStyle(fontSize: 18),
          ).parse().last.charEnd,
      ];
      final book = ParsedEpub(
        title: 'Scalar progress index',
        author: 'Lira',
        chapters: [
          for (var chapter = 0; chapter < reads.length; chapter++)
            _ObservedChapter(
              title: 'Chapter $chapter',
              fileName: '$chapter.xhtml',
              htmlContent: html[chapter],
              onRead: () => reads[chapter]++,
            ),
        ],
        toc: const [],
        images: const {},
      );
      final reports = <(EpubLocation, double)>[];
      final earlyPositions = <EpubLocation>[];
      await tester.pumpWidget(
        _frame(
          EpubNativeView(
            epub: book,
            initialLocation: EpubLocation.fromPosition(
              chapterIndex: 30,
              charOffset: 100,
              hasExactCharOffset: true,
            ),
            settings: const ReaderSettings(enableDualPageSpread: false),
            theme: ThemeData.dark(),
            onLocationChanged: (location, value) =>
                reports.add((location, value)),
            onPositionBeforeProgress: earlyPositions.add,
          ),
        ),
      );
      expect(reads.first, 0, reason: 'Deep resume must not parse chapter zero');
      expect(
        reports,
        isEmpty,
        reason: 'Never publish a provisional percentage',
      );
      expect(earlyPositions, hasLength(1));
      expect(earlyPositions.single.chapterIndex, 30);
      expect(earlyPositions.single.charOffset, 100);
      expect(
        earlyPositions.single.scrollFraction,
        closeTo(100 / weights[30], 1e-9),
      );
      await tester.pumpAndSettle();
      final expected =
          (weights.take(30).fold(0, (sum, weight) => sum + weight) + 100) /
          weights.fold(0, (sum, weight) => sum + weight) *
          100;
      expect(reports, isNotEmpty);
      for (final (location, percentage) in reports) {
        expect(location.chapterIndex, 30);
        expect(location.charOffset, 100);
        expect(percentage, closeTo(expected, 1e-9));
      }
    },
  );

  for (final mode in ReadingMode.values) {
    testWidgets('legacy weighted restoration waits for exact index in $mode', (
      tester,
    ) async {
      final book = ParsedEpub(
        title: 'Legacy weighted fraction',
        author: 'Lira',
        chapters: [
          for (var chapter = 0; chapter < 5; chapter++)
            EpubChapter(
              title: 'Chapter $chapter',
              fileName: '$chapter.xhtml',
              htmlContent:
                  '<p style="display:none">${'Hidden text. ' * 100}</p>'
                  '<p>CHAPTER $chapter. ${'Readable content. ' * (100 + chapter * 50)}</p>',
            ),
        ],
        toc: const [],
        images: const {},
      );
      final weights = [
        for (final chapter in book.chapters)
          XhtmlParser(
            html: chapter.htmlContent,
            images: const {},
            baseStyle: const TextStyle(fontSize: 18),
          ).parse().last.charEnd,
      ];
      final total = weights.fold(0, (sum, weight) => sum + weight);
      final absolute = (total * 0.6).round();
      var chapter = 0;
      var preceding = 0;
      while (absolute >= preceding + weights[chapter]) {
        preceding += weights[chapter++];
      }
      final reports = <(EpubLocation, double)>[];
      await tester.pumpWidget(
        _frame(
          EpubNativeView(
            epub: book,
            initialLocation: EpubLocation.fromPosition(
              chapterIndex: 0,
              bookScrollFraction: 0.6,
            ),
            settings: ReaderSettings(
              readingMode: mode,
              enableDualPageSpread: false,
            ),
            theme: ThemeData.dark(),
            onLocationChanged: (location, value) =>
                reports.add((location, value)),
          ),
        ),
      );
      expect(_renderedText(tester), isNot(contains('CHAPTER 0')));
      expect(reports, isEmpty);
      await tester.pumpAndSettle();
      expect(reports, isNotEmpty);
      for (final (location, percentage) in reports) {
        expect(location.hasExactCharOffset, isTrue);
        expect(location.chapterIndex, chapter);
        expect(location.charOffset, absolute - preceding);
        expect(percentage, closeTo(absolute / total * 100, 1e-9));
      }
    });
  }

  testWidgets('preview without progress consumer does not index the book', (
    tester,
  ) async {
    final reads = List.filled(20, 0);
    await tester.pumpWidget(
      _frame(
        EpubNativeView(
          epub: ParsedEpub(
            title: 'Preview',
            author: 'Lira',
            chapters: [
              for (var chapter = 0; chapter < reads.length; chapter++)
                _ObservedChapter(
                  title: 'Chapter $chapter',
                  fileName: '$chapter.xhtml',
                  htmlContent: '<p>${'Chapter $chapter content. ' * 200}</p>',
                  onRead: () => reads[chapter]++,
                ),
            ],
            toc: const [],
            images: const {},
          ),
          initialLocation: EpubLocation.fromPosition(
            chapterIndex: 18,
            hasExactCharOffset: true,
          ),
          settings: const ReaderSettings(),
          theme: ThemeData.dark(),
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(reads.first, 0);
    expect(reads[10], 0);
    expect(reads[18], 1);
  });

  testWidgets('replacing or disposing a book cancels pending progress slices', (
    tester,
  ) async {
    final reads = List.filled(40, 0);
    final oldBook = ParsedEpub(
      title: 'Old index',
      author: 'Lira',
      chapters: [
        for (var chapter = 0; chapter < reads.length; chapter++)
          _ObservedChapter(
            title: 'Old $chapter',
            fileName: '$chapter.xhtml',
            htmlContent: '<p>${'Old $chapter content. ' * 100}</p>',
            onRead: () => reads[chapter]++,
          ),
      ],
      toc: const [],
      images: const {},
    );
    final newBook = _book();
    final reports = <EpubLocation>[];
    final key = GlobalKey<EpubNativeViewState>();
    Widget view(ParsedEpub book, int chapter) => _frame(
      EpubNativeView(
        key: key,
        epub: book,
        initialLocation: EpubLocation.fromPosition(
          chapterIndex: chapter,
          hasExactCharOffset: true,
        ),
        settings: const ReaderSettings(),
        theme: ThemeData.dark(),
        onLocationChanged: (location, _) => reports.add(location),
      ),
    );
    await tester.pumpWidget(view(oldBook, 30));
    expect(reports, isEmpty);
    await tester.pumpWidget(view(newBook, 1));
    final afterReplacement = List.of(reads);
    await tester.pumpAndSettle();
    expect(reads, afterReplacement);
    expect(reports, isNotEmpty);
    expect(reports.every((location) => location.chapterIndex == 1), isTrue);

    reports.clear();
    await tester.pumpWidget(view(oldBook, 30));
    await tester.pumpWidget(const SizedBox.shrink());
    final afterDisposal = List.of(reads);
    await tester.pumpAndSettle();
    expect(reads, afterDisposal);
    expect(reports, isEmpty);
  });

  testWidgets('reflow during indexing reports the newest exact navigation', (
    tester,
  ) async {
    final book = ParsedEpub(
      title: 'Pending progress navigation',
      author: 'Lira',
      chapters: [
        for (var chapter = 0; chapter < 40; chapter++)
          EpubChapter(
            title: 'Chapter $chapter',
            fileName: '$chapter.xhtml',
            htmlContent:
                '<p>${'Chapter $chapter readable content. ' * 150}</p>',
          ),
      ],
      toc: const [],
      images: const {},
    );
    final key = GlobalKey<EpubNativeViewState>();
    final early = <EpubLocation>[];
    final reports = <EpubLocation>[];
    var settings = const ReaderSettings();
    late StateSetter rebuild;
    await tester.pumpWidget(
      _frame(
        StatefulBuilder(
          builder: (context, setState) {
            rebuild = setState;
            return EpubNativeView(
              key: key,
              epub: book,
              initialLocation: EpubLocation.fromPosition(
                chapterIndex: 30,
                charOffset: 100,
                hasExactCharOffset: true,
              ),
              settings: settings,
              theme: ThemeData.dark(),
              onPositionBeforeProgress: early.add,
              onLocationChanged: (location, _) => reports.add(location),
            );
          },
        ),
      ),
    );
    expect(early.single.chapterIndex, 30);
    expect(reports, isEmpty);
    key.currentState!.goToLocation(
      EpubLocation.fromPosition(
        chapterIndex: 25,
        charOffset: 140,
        hasExactCharOffset: true,
      ),
    );
    rebuild(() {
      settings = settings.copyWith(fontSize: 22, lineHeight: 1.8);
    });
    await tester.pumpAndSettle();
    expect(reports, isNotEmpty);
    for (final location in reports) {
      expect(location.hasExactCharOffset, isTrue);
      expect(location.chapterIndex, 25);
      expect(location.charOffset, 140);
    }
  });

  for (final mode in ReadingMode.values) {
    testWidgets('end of long book reaches 100 in $mode', (tester) async {
      final book = _book();
      final key = GlobalKey<EpubNativeViewState>();
      EpubLocation? latest;
      double? percentage;
      await tester.pumpWidget(
        _frame(
          EpubNativeView(
            key: key,
            epub: book,
            initialLocation: EpubLocation.fromPosition(
              chapterIndex: 2,
              hasExactCharOffset: true,
            ),
            settings: ReaderSettings(
              readingMode: mode,
              enableDualPageSpread: false,
            ),
            theme: ThemeData.dark(),
            onLocationChanged: (location, value) {
              latest = location;
              percentage = value;
            },
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(percentage, lessThan(100));
      for (var step = 0; step < 40 && percentage != 100; step++) {
        if (mode == ReadingMode.horizontal) {
          await tester.sendKeyEvent(LogicalKeyboardKey.pageDown);
        } else {
          await tester.dragFrom(const Offset(300, 320), const Offset(0, -280));
        }
        await tester.pumpAndSettle();
      }
      expect(percentage, 100);
      final saved = latest!;
      final end = XhtmlParser(
        html: book.chapters.last.htmlContent,
        images: const {},
        baseStyle: const TextStyle(fontSize: 18),
      ).parse().last.charEnd;
      expect(saved.charOffset, lessThan(end));
      key.currentState!.goToLocation(saved);
      await tester.pumpAndSettle();
      expect(percentage, 100);
      expect(latest!.charOffset, saved.charOffset);
      if (mode == ReadingMode.horizontal) {
        await tester.sendKeyEvent(LogicalKeyboardKey.pageUp);
      } else {
        await tester.dragFrom(const Offset(300, 80), const Offset(0, 300));
      }
      await tester.pumpAndSettle();
      expect(percentage, lessThan(100));
    });

    testWidgets('short book ignores empty trailing chapters in $mode', (
      tester,
    ) async {
      double? percentage;
      final book = _htmlBook('<p>THE END</p>');
      await tester.pumpWidget(
        _frame(
          EpubNativeView(
            epub: ParsedEpub(
              title: book.title,
              author: book.author,
              toc: book.toc,
              images: book.images,
              chapters: [
                ...book.chapters,
                EpubChapter(
                  title: 'Empty',
                  fileName: 'empty.xhtml',
                  htmlContent: '',
                ),
              ],
            ),
            settings: ReaderSettings(readingMode: mode),
            theme: ThemeData.dark(),
            onLocationChanged: (_, value) => percentage = value,
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(percentage, 100);
    });
  }

  testWidgets('an oversized final table must be scrolled before completion', (
    tester,
  ) async {
    double? percentage;
    await tester.pumpWidget(
      _frame(
        EpubNativeView(
          epub: _htmlBook(
            '<table><tr><td>'
            '${List.generate(20, (i) => '<p>OVERSIZED $i. ${'Readable content. ' * 8}</p>').join()}'
            '</td></tr></table>',
          ),
          settings: const ReaderSettings(
            readingMode: ReadingMode.horizontal,
            enableDualPageSpread: false,
          ),
          theme: ThemeData.dark(),
          onLocationChanged: (_, value) => percentage = value,
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(percentage, lessThan(100));
    for (var step = 0; step < 40 && percentage != 100; step++) {
      await tester.dragFrom(const Offset(300, 320), const Offset(0, -280));
      await tester.pumpAndSettle();
    }
    expect(percentage, 100);
    final last = tester.getRect(find.textContaining('OVERSIZED 19.').first);
    expect(last.bottom, lessThanOrEqualTo(376.5));
    expect(last.bottom, greaterThan(24));
  });

  testWidgets('overlapping highlights preserve the original text exactly', (
    tester,
  ) async {
    const text = '0123456789ABCDEFGHIJKLMNOPQRSTUVWXYZ';
    final book = ParsedEpub(
      title: 'Highlights',
      author: 'Lira',
      chapters: [
        EpubChapter(
          title: 'Chapter',
          fileName: 'chapter.xhtml',
          htmlContent: '<p>$text</p>',
        ),
      ],
      toc: const [],
      images: const {},
    );
    await tester.pumpWidget(
      MaterialApp(
        home: EpubNativeView(
          epub: book,
          settings: const ReaderSettings(),
          theme: ThemeData.dark(),
          highlights: const [
            {
              'chapterIndex': 0,
              'startOffset': 2,
              'endOffset': 10,
              'color': '#FFEB3B',
            },
            {
              'chapterIndex': 0,
              'startOffset': 6,
              'endOffset': 15,
              'color': '#42A5F5',
            },
          ],
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(_renderedText(tester).trim(), text);
  });

  for (final mode in ReadingMode.values) {
    for (final kind in [PointerDeviceKind.touch, PointerDeviceKind.mouse]) {
      testWidgets(
        'saved highlight taps map hyphenated source text in $mode with $kind',
        (tester) async {
          final book = ParsedEpub(
            title: 'Highlight coordinates',
            author: 'Lira',
            language: 'en',
            chapters: [
              EpubChapter(
                title: 'Other chapter',
                fileName: 'other.xhtml',
                htmlContent: '<p>preceding</p>',
              ),
              EpubChapter(
                title: 'Current chapter',
                fileName: 'current.xhtml',
                htmlContent: '<p>associate</p>',
              ),
            ],
            toc: const [],
            images: const {},
          );
          final hits = <(String, Rect)>[];
          var centerTaps = 0;
          await tester.pumpWidget(
            _frame(
              EpubNativeView(
                epub: book,
                initialLocation: EpubLocation.fromPosition(
                  chapterIndex: 1,
                  hasExactCharOffset: true,
                ),
                settings: ReaderSettings(
                  readingMode: mode,
                  enableDualPageSpread: false,
                  hyphenation: true,
                ),
                theme: ThemeData.dark(),
                highlights: const [
                  {
                    'highlightId': 'wrong-chapter',
                    'editable': true,
                    'chapterIndex': 0,
                    'startOffset': 8,
                    'endOffset': 9,
                    'color': '#FFEB3B',
                  },
                  {
                    'highlightId': 'saved',
                    'editable': true,
                    'chapterIndex': 1,
                    'startOffset': 8,
                    'endOffset': 9,
                    'color': '#42A5F5',
                  },
                ],
                onHighlightTapped: (id, rect) => hits.add((id, rect)),
                onCenterTapped: () => centerTaps++,
              ),
              size: const Size(160, 300),
            ),
          );
          await tester.pumpAndSettle();
          final paragraph = _paragraph(tester, 'associate');
          expect(readerDisplayOffset(paragraph.text, 8), greaterThan(8));
          final glyph = paragraph
              .getBoxesForSelection(_sourceSelection(paragraph, 8, 9))
              .single
              .toRect();
          final expected = glyph.shift(paragraph.localToGlobal(Offset.zero));
          await tester.tapAt(expected.center, kind: kind);
          expect(hits, isEmpty, reason: 'A second tap may select the word');
          await tester.pump(const Duration(milliseconds: 300));
          expect(hits.single.$1, 'saved');
          expect(hits.single.$2, expected);
          expect(
            tester
                .getRect(find.byType(EpubNativeView))
                .contains(expected.center),
            isTrue,
          );
          expect(centerTaps, 0);
        },
      );
    }
  }

  testWidgets(
    'highlight overlap follows paint order and skips synthetic marks',
    (tester) async {
      const text = 'ABCDEFGHIJKLMNOPQRSTUVWXYZ';
      final hits = <String>[];
      var centerTaps = 0;
      await tester.pumpWidget(
        _frame(
          EpubNativeView(
            epub: _htmlBook('<p>$text</p>'),
            settings: const ReaderSettings(),
            theme: ThemeData.dark(),
            highlights: const [
              {
                'highlightId': 'older',
                'editable': true,
                'chapterIndex': 0,
                'startOffset': 0,
                'endOffset': 10,
                'color': '#FFEB3B',
              },
              {
                'highlightId': 'top',
                'editable': true,
                'chapterIndex': 0,
                'startOffset': 4,
                'endOffset': 14,
                'color': '#42A5F5',
              },
              {
                'highlightId': 'search',
                'editable': false,
                'chapterIndex': 0,
                'startOffset': 14,
                'endOffset': 18,
                'color': '#FFEB3B',
              },
              {
                'highlightId': 'not-explicitly-editable',
                'chapterIndex': 0,
                'startOffset': 14,
                'endOffset': 18,
                'color': '#42A5F5',
              },
            ],
            onHighlightTapped: (id, _) => hits.add(id),
            onCenterTapped: () => centerTaps++,
          ),
        ),
      );
      await tester.pumpAndSettle();
      final paragraph = _paragraph(tester, text);
      Future<void> tap(int index) async {
        final glyph = paragraph
            .getBoxesForSelection(_sourceSelection(paragraph, index, index + 1))
            .single;
        await tester.tapAt(paragraph.localToGlobal(glyph.toRect().center));
        await tester.pump(const Duration(milliseconds: 300));
      }

      await tap(6);
      expect(hits, ['top']);
      await tap(16);
      expect(hits, ['top']);
      expect(centerTaps, 1);
      final blank = paragraph.localToGlobal(
        Offset(paragraph.size.width - 1, paragraph.size.height / 2),
      );
      await tester.tapAt(blank);
      await tester.pump(const Duration(milliseconds: 300));
      expect(hits, ['top']);
      expect(centerTaps, 2);
    },
  );

  for (final action in [
    'double tap',
    'long press',
    'drag',
    'swipe',
    'cancel',
  ]) {
    testWidgets('$action on a highlight does not edit it', (tester) async {
      final hits = <String>[];
      await tester.pumpWidget(
        _frame(
          EpubNativeView(
            epub: _htmlBook('<p>associate ${'readable content ' * 200}</p>'),
            settings: ReaderSettings(
              readingMode: action == 'swipe'
                  ? ReadingMode.horizontal
                  : ReadingMode.vertical,
              enableDualPageSpread: false,
            ),
            theme: ThemeData.dark(),
            highlights: const [
              {
                'highlightId': 'saved',
                'editable': true,
                'chapterIndex': 0,
                'startOffset': 0,
                'endOffset': 9,
                'color': '#FFEB3B',
              },
            ],
            onHighlightTapped: (id, _) => hits.add(id),
          ),
        ),
      );
      await tester.pumpAndSettle();
      final paragraph =
          _visibleParagraphs(
            tester,
            tester.getRect(find.byType(EpubNativeView)),
          ).firstWhere(
            (render) => render.text.toPlainText().startsWith('associate'),
          );
      final glyph = paragraph
          .getBoxesForSelection(_sourceSelection(paragraph, 0, 1))
          .first;
      final point = paragraph.localToGlobal(glyph.toRect().center);
      if (action == 'double tap') {
        await tester.tapAt(point);
        await tester.pump(const Duration(milliseconds: 80));
        await tester.tapAt(point);
      } else {
        final gesture = await tester.startGesture(point);
        if (action == 'long press') {
          await tester.pump(const Duration(milliseconds: 600));
        } else if (action == 'drag' || action == 'swipe') {
          await gesture.moveBy(
            action == 'swipe' ? const Offset(-100, 0) : const Offset(0, -100),
          );
          await tester.pump();
        }
        if (action == 'cancel') {
          await gesture.cancel();
        } else {
          await gesture.up(
            timeStamp: action == 'long press'
                ? const Duration(milliseconds: 600)
                : Duration.zero,
          );
        }
      }
      await tester.pumpAndSettle();
      expect(hits, isEmpty);
    });
  }

  testWidgets(
    'a highlighted internal link opens without editing its highlight',
    (tester) async {
      final hits = <String>[];
      EpubLocation? latest;
      final book = await _encodedHrefBook();
      await tester.pumpWidget(
        _frame(
          EpubNativeView(
            epub: book,
            settings: const ReaderSettings(
              readingMode: ReadingMode.horizontal,
              enableDualPageSpread: false,
            ),
            theme: ThemeData.dark(),
            highlights: const [
              {
                'highlightId': 'linked-highlight',
                'editable': true,
                'chapterIndex': 0,
                'startOffset': 0,
                'endOffset': 16,
                'color': '#FFEB3B',
              },
            ],
            onHighlightTapped: (id, _) => hits.add(id),
            onLocationChanged: (location, _) => latest = location,
          ),
        ),
      );
      await tester.pumpAndSettle();
      await _tapFirstGlyph(tester, 'Open destination');
      await tester.pumpAndSettle();
      expect(latest!.chapterIndex, 1);
      expect(hits, isEmpty);
    },
  );

  testWidgets(
    'continued page highlights use chapter offsets and line anchors',
    (tester) async {
      final text = List.generate(
        100,
        (index) => '[${index.toString().padLeft(3, '0')}] associate text. ',
      ).join();
      final book = _htmlBook('<p>$text</p>');
      var highlights = <Map<String, dynamic>>[];
      final hits = <(String, Rect)>[];
      late StateSetter rebuild;
      await tester.pumpWidget(
        StatefulBuilder(
          builder: (context, setState) {
            rebuild = setState;
            return _frame(
              EpubNativeView(
                epub: book,
                initialLocation: EpubLocation.fromPosition(
                  chapterIndex: 0,
                  charOffset: text.indexOf('[070]'),
                  hasExactCharOffset: true,
                ),
                settings: const ReaderSettings(
                  readingMode: ReadingMode.horizontal,
                  enableDualPageSpread: false,
                  hyphenation: true,
                ),
                theme: ThemeData.dark(),
                highlights: highlights,
                onHighlightTapped: (id, rect) => hits.add((id, rect)),
              ),
              size: const Size(220, 220),
            );
          },
        ),
      );
      await tester.pumpAndSettle();
      final viewport = tester.getRect(find.byType(EpubNativeView));
      final paragraph = _visibleParagraphs(tester, viewport).first;
      final fragment = paragraph.text.toPlainText();
      final fragmentStart = text.indexOf(fragment);
      expect(fragmentStart, greaterThan(0));
      final localOffset = fragment.lastIndexOf('text');
      expect(localOffset, greaterThanOrEqualTo(0));
      rebuild(() {
        highlights = [
          {
            'highlightId': 'continued',
            'editable': true,
            'chapterIndex': 0,
            'startOffset': fragmentStart + localOffset,
            'endOffset': fragmentStart + localOffset + 4,
            'color': '#42A5F5',
          },
        ];
      });
      await tester.pumpAndSettle();
      final current = _visibleParagraphs(tester, viewport).first;
      final box = current
          .getBoxesForSelection(
            _sourceSelection(current, localOffset, localOffset + 4),
          )
          .last
          .toRect();
      final expected = box.shift(current.localToGlobal(Offset.zero));
      await tester.tapAt(expected.center);
      await tester.pump(const Duration(milliseconds: 300));
      expect(hits.single.$1, 'continued');
      expect(hits.single.$2, expected.intersect(viewport));
      expect(hits.single.$2.height, lessThan(current.size.height));
    },
  );

  testWidgets('a null highlight callback preserves tap-to-chrome behavior', (
    tester,
  ) async {
    var centerTaps = 0;
    await tester.pumpWidget(
      _frame(
        EpubNativeView(
          epub: _htmlBook('<p>associate</p>'),
          settings: const ReaderSettings(),
          theme: ThemeData.dark(),
          highlights: const [
            {
              'id': 'saved',
              'editable': true,
              'chapterIndex': 0,
              'startOffset': 0,
              'endOffset': 9,
              'color': '#FFEB3B',
            },
          ],
          onCenterTapped: () => centerTaps++,
        ),
      ),
    );
    await tester.pumpAndSettle();
    await _tapFirstGlyph(tester, 'associate');
    await tester.pumpAndSettle();
    expect(centerTaps, 1);
  });

  testWidgets('switching to horizontal preserves the current chapter', (
    tester,
  ) async {
    final book = _book();
    final location = EpubLocation.fromPosition(chapterIndex: 1);
    final settings = ValueNotifier(const ReaderSettings());
    addTearDown(settings.dispose);
    await tester.pumpWidget(
      MaterialApp(
        home: ValueListenableBuilder<ReaderSettings>(
          valueListenable: settings,
          builder: (context, value, _) => EpubNativeView(
            epub: book,
            initialLocation: location,
            settings: value,
            theme: ThemeData.dark(),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(_renderedText(tester), contains('SECOND CHAPTER'));
    settings.value = settings.value.copyWith(
      readingMode: ReadingMode.horizontal,
      enableDualPageSpread: false,
    );
    await tester.pumpAndSettle();
    expect(_renderedText(tester), contains('SECOND CHAPTER'));
    expect(_renderedText(tester), isNot(contains('FIRST CHAPTER')));
  });

  testWidgets(
    'logical text position survives reflow, resize and persisted updates',
    (tester) async {
      final book = _book();
      final blocks = XhtmlParser(
        html: book.chapters[1].htmlContent,
        images: const {},
        baseStyle: const TextStyle(fontSize: 18),
      ).parse().whereType<TextBlock>();
      final offset = blocks
          .firstWhere(
            (block) =>
                block.span.toPlainText().startsWith('SECOND paragraph 6.'),
          )
          .charStart;
      final key = GlobalKey<EpubNativeViewState>();
      var settings = const ReaderSettings(
        readingMode: ReadingMode.horizontal,
        enableDualPageSpread: false,
      );
      var size = const Size(600, 400);
      var initial = EpubLocation.fromPosition(chapterIndex: 0);
      EpubLocation? latest;
      late StateSetter rebuild;
      await tester.pumpWidget(
        StatefulBuilder(
          builder: (context, setState) {
            rebuild = setState;
            return _frame(
              EpubNativeView(
                key: key,
                epub: book,
                initialLocation: initial,
                settings: settings,
                theme: ThemeData.dark(),
                onLocationChanged: (location, _) => latest = location,
              ),
              size: size,
            );
          },
        ),
      );
      await tester.pumpAndSettle();
      key.currentState!.goToLocation(
        EpubLocation.fromPosition(
          hasExactCharOffset: true,
          chapterIndex: 1,
          charOffset: offset,
        ),
      );
      await tester.pumpAndSettle();
      expect(_renderedText(tester), contains('SECOND paragraph 6.'));
      for (final updated in [
        settings.copyWith(fontSize: 25),
        settings.copyWith(fontFamily: 'serif'),
        settings.copyWith(fontSize: 25, lineHeight: 1.8),
        settings.copyWith(horizontalPadding: 56),
        settings.copyWith(readingMode: ReadingMode.vertical),
        settings.copyWith(readingMode: ReadingMode.horizontal),
        settings.copyWith(enableDualPageSpread: true),
      ]) {
        rebuild(() => settings = updated);
        await tester.pumpAndSettle();
        expect(latest!.chapterIndex, 1);
        expect(latest!.charOffset, offset);
        expect(_renderedText(tester), contains('SECOND paragraph 6.'));
      }
      rebuild(() => size = const Size(750, 500));
      await tester.pumpAndSettle();
      expect(latest!.charOffset, offset);
      expect(_renderedText(tester), contains('SECOND paragraph 6.'));
      rebuild(() => initial = EpubLocation.fromPosition(chapterIndex: 2));
      await tester.pumpAndSettle();
      expect(latest!.chapterIndex, 1);
      expect(_renderedText(tester), isNot(contains('THIRD CHAPTER')));
    },
  );

  testWidgets(
    'opening a deep saved horizontal position never reports an earlier chapter',
    (tester) async {
      final book = _paginationBook();
      final target = EpubLocation.fromJson(
        _paginationLocation(book, 7, '[C7:120]').toJson(),
      )!;
      final reports = <EpubLocation>[];
      await tester.pumpWidget(
        _frame(
          EpubNativeView(
            epub: book,
            initialLocation: target,
            settings: const ReaderSettings(
              readingMode: ReadingMode.horizontal,
              enableDualPageSpread: false,
            ),
            theme: ThemeData.dark(),
            onLocationChanged: (location, _) {
              reports.add(location);
              expect(location.hasExactCharOffset, isTrue);
              expect(location.chapterIndex, target.chapterIndex);
              expect(location.charOffset, target.charOffset);
            },
          ),
          size: const Size(360, 400),
        ),
      );
      await tester.pumpAndSettle();
      expect(reports, isNotEmpty);
      _expectFragmentVisible(
        tester,
        '[C7:120]',
        const Rect.fromLTWH(0, 24, 360, 352),
      );
      expect(_renderedText(tester), isNot(contains('[C0:')));
    },
  );

  testWidgets(
    'backward turn from a reopened chapter reaches the prior last page',
    (tester) async {
      EpubLocation? latest;
      await tester.pumpWidget(
        _frame(
          EpubNativeView(
            epub: _paginationBook(),
            initialLocation: EpubLocation.fromPosition(
              chapterIndex: 7,
              hasExactCharOffset: true,
            ),
            settings: const ReaderSettings(
              readingMode: ReadingMode.horizontal,
              enableDualPageSpread: false,
            ),
            theme: ThemeData.dark(),
            onLocationChanged: (location, _) => latest = location,
          ),
          size: const Size(360, 400),
        ),
      );
      await tester.pumpAndSettle();
      expect(latest!.chapterIndex, 7);
      expect(latest!.charOffset, 0);
      await tester.sendKeyEvent(LogicalKeyboardKey.pageUp);
      await tester.pumpAndSettle();
      expect(latest!.chapterIndex, 6);
      expect(latest!.charOffset, greaterThan(0));
      expect(_renderedText(tester), contains('[C6:159]'));
      expect(_renderedText(tester), isNot(contains('[C6:000]')));
      await tester.sendKeyEvent(LogicalKeyboardKey.pageDown);
      await tester.pumpAndSettle();
      expect(latest!.chapterIndex, 7);
      expect(latest!.charOffset, 0);
      expect(_renderedText(tester), contains('[C7:000]'));
    },
  );

  testWidgets('empty spine documents do not skip their readable neighbours', (
    tester,
  ) async {
    final book = ParsedEpub(
      title: 'Empty spine neighbours',
      author: 'Lira',
      chapters: [
        for (var chapter = 0; chapter < 4; chapter++)
          EpubChapter(
            title: 'Chapter $chapter',
            fileName: 'chapter$chapter.xhtml',
            htmlContent: chapter.isEven
                ? '<p>READABLE CHAPTER $chapter</p>'
                : '<html><body></body></html>',
          ),
      ],
      toc: const [],
      images: const {},
    );
    for (final chapter in [1, 3]) {
      EpubLocation? latest;
      await tester.pumpWidget(
        _frame(
          EpubNativeView(
            key: ValueKey(chapter),
            epub: book,
            initialLocation: EpubLocation.fromPosition(
              chapterIndex: chapter,
              hasExactCharOffset: true,
            ),
            settings: const ReaderSettings(
              readingMode: ReadingMode.horizontal,
              enableDualPageSpread: false,
            ),
            theme: ThemeData.dark(),
            onLocationChanged: (location, _) => latest = location,
          ),
          size: const Size(360, 400),
        ),
      );
      await tester.pumpAndSettle();
      expect(latest!.chapterIndex, 2);
      expect(find.text('READABLE CHAPTER 2'), findsOneWidget);
      await tester.sendKeyEvent(LogicalKeyboardKey.pageUp);
      await tester.pumpAndSettle();
      expect(latest!.chapterIndex, 0);
      expect(find.text('READABLE CHAPTER 0'), findsOneWidget);
      await tester.sendKeyEvent(LogicalKeyboardKey.pageDown);
      await tester.pumpAndSettle();
      expect(latest!.chapterIndex, 2);
      expect(find.text('READABLE CHAPTER 2'), findsOneWidget);
    }
  });

  testWidgets(
    'latest navigation and settings survive interrupted horizontal reflows',
    (tester) async {
      final book = _paginationBook();
      final key = GlobalKey<EpubNativeViewState>();
      var expected = _paginationLocation(book, 7, '[C7:100]');
      final initial = expected;
      final reports = <EpubLocation>[];
      var settings = const ReaderSettings(
        readingMode: ReadingMode.horizontal,
        enableDualPageSpread: false,
      );
      var size = const Size(600, 400);
      late StateSetter rebuild;
      await tester.pumpWidget(
        StatefulBuilder(
          builder: (context, setState) {
            rebuild = setState;
            return _frame(
              EpubNativeView(
                key: key,
                epub: book,
                initialLocation: initial,
                settings: settings,
                theme: ThemeData.dark(),
                onLocationChanged: (location, _) {
                  reports.add(location);
                  expect(location.hasExactCharOffset, isTrue);
                  expect(location.chapterIndex, expected.chapterIndex);
                  expect(location.charOffset, expected.charOffset);
                },
              ),
              size: size,
            );
          },
        ),
      );
      expected = _paginationLocation(book, 2, '[C2:075]');
      key.currentState!.goToLocation(expected);
      await tester.pump();
      rebuild(() {
        size = const Size(520, 420);
        settings = settings.copyWith(fontSize: 22, lineHeight: 1.8);
      });
      await tester.pump();
      expected = _paginationLocation(book, 6, '[C6:105]');
      key.currentState!.goToLocation(expected);
      rebuild(() {
        size = const Size(700, 480);
        settings = settings.copyWith(
          readingMode: ReadingMode.vertical,
          fontSize: 30,
        );
      });
      await tester.pump();
      rebuild(() {
        size = const Size(480, 360);
        settings = settings.copyWith(
          readingMode: ReadingMode.horizontal,
          fontFamily: 'serif',
          fontSize: 24,
          lineHeight: 1.7,
          horizontalPadding: 36,
        );
      });
      await tester.pumpAndSettle();
      expect(reports, isNotEmpty);
      expect(reports.last.chapterIndex, expected.chapterIndex);
      expect(reports.last.charOffset, expected.charOffset);
      const viewport = Rect.fromLTWH(0, 24, 480, 312);
      _expectFragmentVisible(tester, '[C6:105]', viewport);
      final paragraph = _visibleParagraphs(tester, viewport).singleWhere(
        (paragraph) => paragraph.text.toPlainText().contains('[C6:105]'),
      );
      final text = paragraph.text.toPlainText();
      final style = _renderedStyleAt(paragraph, text.indexOf('[C6:105]'));
      expect(style.fontSize, 24);
      expect(style.fontFamily, 'serif');
      expect(paragraph.size.width, closeTo(408, .01));
      expect(paragraph.localToGlobal(Offset.zero).dx, closeTo(36, .01));
      expect(text, isNot(contains('[C6:000]')));
    },
  );

  testWidgets(
    'reflow shows the saved text or loading without reporting chapter zero',
    (tester) async {
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = const Size(1400, 900);
      addTearDown(tester.view.resetDevicePixelRatio);
      addTearDown(tester.view.resetPhysicalSize);
      final book = _book();
      final blocks = XhtmlParser(
        html: book.chapters[1].htmlContent,
        images: const {},
        baseStyle: const TextStyle(fontSize: 18),
      ).parse().whereType<TextBlock>();
      final offset = blocks
          .firstWhere(
            (block) =>
                block.span.toPlainText().startsWith('SECOND paragraph 6.'),
          )
          .charStart;
      final target = EpubLocation.fromPosition(
        chapterIndex: 1,
        charOffset: offset,
        hasExactCharOffset: true,
      );
      final reports = <EpubLocation>[];
      var settings = const ReaderSettings();
      var size = const Size(1200, 500);
      late StateSetter rebuild;
      void checkFrame() {
        final viewport = Rect.fromLTWH(0, 24, size.width, size.height - 48);
        if (find.byType(CircularProgressIndicator).evaluate().isEmpty) {
          _expectFragmentVisible(tester, 'SECOND paragraph 6.', viewport);
        } else {
          expect(_visibleParagraphs(tester, viewport), isEmpty);
        }
        for (final paragraph in _visibleParagraphs(tester, viewport)) {
          expect(
            paragraph.text.toPlainText(),
            isNot(contains('FIRST CHAPTER')),
          );
        }
        for (final report in reports) {
          expect(report.hasExactCharOffset, isTrue);
          expect(report.chapterIndex, target.chapterIndex);
          expect(report.charOffset, target.charOffset);
        }
      }

      Future<void> checkReflow() async {
        await _pumpEveryFrame(tester, checkFrame);
        expect(find.byType(CircularProgressIndicator), findsNothing);
        checkFrame();
      }

      await tester.pumpWidget(
        StatefulBuilder(
          builder: (context, setState) {
            rebuild = setState;
            return _frame(
              EpubNativeView(
                epub: book,
                initialLocation: target,
                settings: settings,
                theme: ThemeData.dark(),
                onLocationChanged: (location, _) => reports.add(location),
              ),
              size: size,
            );
          },
        ),
      );
      checkFrame();
      await checkReflow();
      for (final mode in [
        (ReadingMode.vertical, false),
        (ReadingMode.horizontal, false),
        (ReadingMode.horizontal, true),
        (ReadingMode.vertical, false),
      ]) {
        rebuild(() {
          settings = settings.copyWith(
            readingMode: mode.$1,
            enableDualPageSpread: mode.$2,
          );
        });
        await checkReflow();
        for (final update in [
          settings.copyWith(fontSize: 25),
          settings.copyWith(fontFamily: 'serif'),
          settings.copyWith(lineHeight: 1.9),
          settings.copyWith(horizontalPadding: 120),
          settings.copyWith(horizontalPadding: 240),
        ]) {
          rebuild(() => settings = update);
          await checkReflow();
        }
        for (final width in [440.0, 140.0, 1200.0]) {
          rebuild(() => size = Size(width, 500));
          await checkReflow();
        }
      }
      expect(reports, isNotEmpty);
      expect(settings.horizontalPadding, 240);
    },
  );

  for (final mode in [
    (ReadingMode.vertical, false, 'vertical'),
    (ReadingMode.horizontal, false, 'single page'),
    (ReadingMode.horizontal, true, 'spread'),
  ]) {
    testWidgets('reader typography controls actual ${mode.$3} line metrics', (
      tester,
    ) async {
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = const Size(1400, 900);
      addTearDown(tester.view.resetDevicePixelRatio);
      addTearDown(tester.view.resetPhysicalSize);
      final book = _htmlBook(
        '<style>body { line-height: 1.45; font-family: publisher; }'
        'p { font-size: 16px !important; line-height: 12px !important; }</style>'
        '<p>Metric probe. ${'readable metric content. ' * 180}</p>',
      );
      var settings = ReaderSettings(
        readingMode: mode.$1,
        enableDualPageSpread: mode.$2,
        fontSize: 18,
        lineHeight: 1.2,
        horizontalPadding: 20,
      );
      var size = const Size(1200, 500);
      late StateSetter rebuild;
      await tester.pumpWidget(
        StatefulBuilder(
          builder: (context, setState) {
            rebuild = setState;
            return _frame(
              EpubNativeView(
                epub: book,
                settings: settings,
                theme: ThemeData.dark(),
              ),
              size: size,
            );
          },
        ),
      );
      await tester.pumpAndSettle();
      for (final typography in [
        (18.0, 1.2, 20.0),
        (24.0, 1.2, 20.0),
        (24.0, 1.9, 20.0),
        (24.0, 1.9, 120.0),
        (24.0, 1.9, 240.0),
      ]) {
        rebuild(() {
          settings = settings.copyWith(
            fontSize: typography.$1,
            lineHeight: typography.$2,
            horizontalPadding: typography.$3,
          );
        });
        await tester.pumpAndSettle();
        final pageWidth = mode.$2 ? size.width * .48 : 800.0;
        final effectivePadding = typography.$3.clamp(
          0.0,
          (pageWidth - 160) / 2,
        );
        final paragraphs =
            _visibleParagraphs(
                  tester,
                  Rect.fromLTWH(0, 24, size.width, size.height - 48),
                )
                .where(
                  (paragraph) =>
                      paragraph.text.toPlainText().contains('metric content'),
                )
                .toList();
        expect(paragraphs.length, mode.$2 ? 2 : 1);
        for (var index = 0; index < paragraphs.length; index++) {
          final paragraph = paragraphs[index];
          expect(
            paragraph.size.width,
            closeTo(pageWidth - effectivePadding * 2, .01),
          );
          final pageLeft = mode.$2
              ? index * (pageWidth + size.width * .04)
              : (size.width - pageWidth) / 2;
          expect(
            paragraph.localToGlobal(Offset.zero).dx - pageLeft,
            closeTo(effectivePadding, .01),
          );
          final painter = TextPainter(
            text: paragraph.text,
            textDirection: TextDirection.ltr,
            textScaler: TextScaler.noScaling,
            textHeightBehavior: const TextHeightBehavior(),
          )..layout(maxWidth: paragraph.size.width);
          final lines = painter.computeLineMetrics();
          expect(lines.length, greaterThan(1));
          expect(painter.height, closeTo(paragraph.size.height, .01));
          expect(
            lines[1].baseline - lines[0].baseline,
            closeTo(typography.$1 * typography.$2, 1.01),
          );
          painter.dispose();
        }
      }
      // A saved desktop margin survives narrowing, but the rendered page
      // always retains 160px (or the full viewport when it is even narrower).
      for (final width in [440.0, 140.0]) {
        rebuild(() => size = Size(width, 500));
        await tester.pumpAndSettle();
        final paragraphs =
            _visibleParagraphs(tester, Rect.fromLTWH(0, 24, width, 452))
                .where(
                  (paragraph) =>
                      paragraph.text.toPlainText().contains('metric content'),
                )
                .toList();
        expect(paragraphs, isNotEmpty);
        expect(
          paragraphs.first.size.width,
          closeTo(width < 160 ? width : 160, .01),
        );
        expect(settings.horizontalPadding, 240);
      }
    });
  }

  for (final spread in [false, true]) {
    testWidgets(
      'short SVG packs between text on one ${spread ? 'spread' : 'single'} page',
      (tester) async {
        tester.view.devicePixelRatio = 1;
        tester.view.physicalSize = const Size(1200, 800);
        addTearDown(tester.view.resetDevicePixelRatio);
        addTearDown(tester.view.resetPhysicalSize);
        final size = Size(spread ? 1000 : 360, 600);
        final book = _htmlBook(
          '<p style="margin: 0">BEFORE SVG</p>'
          '<img src="../images/wide.svg"/>'
          '<p style="margin: 0">AFTER SVG</p>',
          images: {
            'OEBPS/images/wide.svg': Uint8List.fromList(
              utf8.encode(
                '<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 400 100">'
                '<rect width="400" height="100" fill="red"/></svg>',
              ),
            ),
          },
        );
        EpubLocation? latest;
        await tester.pumpWidget(
          _frame(
            EpubNativeView(
              epub: book,
              settings: ReaderSettings(
                readingMode: ReadingMode.horizontal,
                enableDualPageSpread: spread,
                horizontalPadding: 20,
              ),
              theme: ThemeData.dark(),
              onLocationChanged: (location, _) => latest = location,
            ),
            size: size,
          ),
        );
        await tester.pumpAndSettle();
        final before = tester.getRect(find.text('BEFORE SVG'));
        final image = tester.getRect(find.byType(SvgPicture));
        final after = tester.getRect(find.text('AFTER SVG'));
        final pageWidth = spread ? size.width * .48 : size.width;
        expect(before.width, closeTo(pageWidth - 40, .01));
        expect(image.width, closeTo(before.width, .01));
        expect(image.height, closeTo(image.width / 4, .01));
        expect(image.left, closeTo(before.left, .01));
        expect(after.left, closeTo(before.left, .01));
        expect(after.right, closeTo(before.right, .01));
        expect(before.top, greaterThanOrEqualTo(24));
        expect(image.top, greaterThanOrEqualTo(before.bottom));
        expect(after.top, greaterThanOrEqualTo(image.bottom));
        expect(after.bottom, lessThanOrEqualTo(size.height - 24));
        final offset = latest!.charOffset;
        await tester.sendKeyEvent(LogicalKeyboardKey.pageDown);
        await tester.pumpAndSettle();
        expect(latest!.charOffset, offset);
        expect(find.text('BEFORE SVG'), findsOneWidget);
        expect(find.text('AFTER SVG'), findsOneWidget);
      },
    );
  }

  testWidgets(
    'spread margins constrain tables and images to the same page boxes',
    (tester) async {
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = const Size(1400, 900);
      addTearDown(tester.view.resetDevicePixelRatio);
      addTearDown(tester.view.resetPhysicalSize);
      final book = _htmlBook(
        '<table><tr><td>LEFT CELL</td><td>RIGHT CELL</td></tr></table>'
        '<img src="../images/diagram.svg"/>',
        images: {
          'OEBPS/images/diagram.svg': Uint8List.fromList(
            utf8.encode(
              '<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 160 80">'
              '<rect width="160" height="80" fill="red"/></svg>',
            ),
          ),
        },
      );
      var settings = const ReaderSettings(
        readingMode: ReadingMode.horizontal,
        enableDualPageSpread: true,
      );
      late StateSetter rebuild;
      await tester.pumpWidget(
        StatefulBuilder(
          builder: (context, setState) {
            rebuild = setState;
            return _frame(
              EpubNativeView(
                epub: book,
                settings: settings,
                theme: ThemeData.dark(),
              ),
              size: const Size(1200, 500),
            );
          },
        ),
      );
      await tester.pumpAndSettle();
      for (final requested in [20.0, 120.0, 240.0]) {
        rebuild(() {
          settings = settings.copyWith(horizontalPadding: requested);
        });
        await tester.pumpAndSettle();
        final padding = requested.clamp(0.0, (576 - 160) / 2);
        final table = _cellRect(
          tester,
          'LEFT CELL',
        ).expandToInclude(_cellRect(tester, 'RIGHT CELL'));
        final image = tester.getRect(find.byType(SvgPicture));
        expect(table.width, closeTo(576 - padding * 2, .01));
        expect(image.width, closeTo(table.width, .01));
        expect(table.left, closeTo(padding, .01));
        final imagePage = [
          const Rect.fromLTWH(0, 24, 576, 452),
          const Rect.fromLTWH(624, 24, 576, 452),
        ].singleWhere((page) => page.contains(image.center));
        expect(image.left, closeTo(imagePage.left + padding, .01));
        expect(image.right, lessThanOrEqualTo(imagePage.right - padding + .01));
        expect(image.top, greaterThanOrEqualTo(imagePage.top));
        expect(image.bottom, lessThanOrEqualTo(imagePage.bottom));
        expect(image.height, closeTo(image.width / 2, .01));
      }
    },
  );

  testWidgets(
    'a fitting styled paragraph uses the current page before continuing',
    (tester) async {
      final firstLines = List.generate(12, (index) => 'FIRST $index');
      final secondLines = List.generate(
        12,
        (index) => 'B${index.toString().padLeft(2, '0')} 😀 á 👩‍💻',
      );
      final firstText = firstLines.join('\n');
      final secondText = secondLines.join('\n');
      final book = _htmlBook(
        '<p style="margin: 0">${firstLines.join('<br/>')}</p>'
        '<p style="margin: 0">'
        '${secondLines.map((line) => '<b>$line</b>').join('<br/>')}</p>',
      );
      EpubLocation? latest;
      const viewport = Rect.fromLTWH(0, 24, 360, 552);
      await tester.pumpWidget(
        _frame(
          EpubNativeView(
            epub: book,
            settings: const ReaderSettings(
              readingMode: ReadingMode.horizontal,
              enableDualPageSpread: false,
              fontSize: 18,
              lineHeight: 1.5,
              horizontalPadding: 20,
            ),
            theme: ThemeData.dark(),
            onLocationChanged: (location, _) => latest = location,
          ),
          size: const Size(360, 600),
        ),
      );
      await tester.pumpAndSettle();
      final firstPage = _visibleParagraphs(tester, viewport).toList();
      expect(firstPage, hasLength(2));
      expect(firstPage.first.text.toPlainText(), firstText);
      final beginning = firstPage.last.text.toPlainText();
      expect(beginning, startsWith(secondLines.first));
      expect(beginning.length, lessThan(secondText.length));
      expect(secondText, startsWith(beginning));
      final fullParagraph = TextPainter(
        text: TextSpan(style: firstPage.last.text.style, text: secondText),
        textDirection: TextDirection.ltr,
        textScaler: TextScaler.noScaling,
        textHeightBehavior: const TextHeightBehavior(),
      )..layout(maxWidth: firstPage.last.size.width);
      expect(fullParagraph.height, lessThan(viewport.height));
      expect(
        fullParagraph.height,
        greaterThan(viewport.height - firstPage.first.size.height),
      );
      fullParagraph.dispose();
      void checkFragments() {
        var styledUnicode = false;
        for (final paragraph in _visibleParagraphs(tester, viewport)) {
          final rect = paragraph.localToGlobal(Offset.zero) & paragraph.size;
          expect(rect.top, greaterThanOrEqualTo(viewport.top));
          expect(rect.bottom, lessThanOrEqualTo(viewport.bottom + .01));
          final text = paragraph.text.toPlainText();
          for (
            var index = text.indexOf('😀');
            index >= 0;
            index = text.indexOf('😀', index + 2)
          ) {
            expect(
              _renderedStyleAt(paragraph, index).fontWeight,
              FontWeight.bold,
            );
            styledUnicode = true;
          }
        }
        expect(styledUnicode, isTrue);
      }

      checkFragments();
      final firstPageText = firstPage
          .map((paragraph) => paragraph.text.toPlainText())
          .join();
      await tester.sendKeyEvent(LogicalKeyboardKey.pageDown);
      await tester.pumpAndSettle();
      expect(latest!.hasExactCharOffset, isTrue);
      expect(latest!.charOffset, firstPageText.length);
      final continuation = _visibleParagraphs(
        tester,
        viewport,
      ).map((paragraph) => paragraph.text.toPlainText()).join();
      expect(firstPageText + continuation, firstText + secondText);
      checkFragments();
      final endOffset = latest!.charOffset;
      await tester.sendKeyEvent(LogicalKeyboardKey.pageDown);
      await tester.pumpAndSettle();
      expect(latest!.charOffset, endOffset);
      await tester.sendKeyEvent(LogicalKeyboardKey.pageUp);
      await tester.pumpAndSettle();
      expect(latest!.charOffset, 0);
      expect(
        _visibleParagraphs(
          tester,
          viewport,
        ).map((paragraph) => paragraph.text.toPlainText()).join(),
        firstPageText,
      );
    },
  );

  testWidgets('a page with less than one line left advances without clipping', (
    tester,
  ) async {
    final lines = List.generate(13, (index) => 'BOUNDARY $index');
    final firstText = lines.join('\n');
    EpubLocation? latest;
    await tester.pumpWidget(
      _frame(
        EpubNativeView(
          epub: _htmlBook(
            '<p style="margin: 0">${lines.join('<br/>')}</p>'
            '<p style="margin: 0">NEXT FULL LINE</p>',
          ),
          settings: const ReaderSettings(
            readingMode: ReadingMode.horizontal,
            enableDualPageSpread: false,
            fontSize: 18,
            lineHeight: 1.5,
            horizontalPadding: 20,
            paragraphSpacing: 0,
          ),
          theme: ThemeData.dark(),
          onLocationChanged: (location, _) => latest = location,
        ),
        size: const Size(360, 400),
      ),
    );
    await tester.pumpAndSettle();
    expect(_renderedText(tester), firstText);
    await tester.sendKeyEvent(LogicalKeyboardKey.pageDown);
    await tester.pumpAndSettle();
    expect(_renderedText(tester), 'NEXT FULL LINE');
    expect(latest!.hasExactCharOffset, isTrue);
    expect(latest!.charOffset, firstText.length);
    final nextLine = tester.getRect(find.text('NEXT FULL LINE'));
    expect(nextLine.top, greaterThanOrEqualTo(24));
    expect(nextLine.bottom, lessThanOrEqualTo(376.01));
    final offset = latest!.charOffset;
    await tester.sendKeyEvent(LogicalKeyboardKey.pageDown);
    await tester.pumpAndSettle();
    expect(latest!.charOffset, offset);
  });

  testWidgets('styled paragraph pages concatenate to exact original text', (
    tester,
  ) async {
    final pieces = List.generate(
      100,
      (index) => '[$index] readable 😀 á content. ',
    );
    final book = ParsedEpub(
      title: 'Pagination',
      author: 'Lira',
      chapters: [
        EpubChapter(
          title: 'Chapter',
          fileName: 'chapter.xhtml',
          htmlContent:
              '<blockquote style="margin: 0">'
              '<p style="text-align: right; margin: 10px 24px 16px 32px">'
              '${List.generate(pieces.length, (index) => '<span style="font-size: ${index.isEven ? 22 : 30}px">'
                  '<b>${pieces[index]}</b></span>').join()}</p></blockquote>',
        ),
      ],
      toc: const [],
      images: const {},
    );
    var offset = -1;
    await tester.pumpWidget(
      _frame(
        EpubNativeView(
          epub: book,
          settings: const ReaderSettings(
            readingMode: ReadingMode.horizontal,
            enableDualPageSpread: false,
          ),
          theme: ThemeData.dark(),
          onLocationChanged: (location, _) => offset = location.charOffset,
        ),
        size: const Size(560, 360),
      ),
    );
    await tester.pumpAndSettle();
    final text = StringBuffer();
    double? paragraphLeft;
    double? paragraphWidth;
    for (var page = 0; page < 200; page++) {
      final paragraphs = tester.widgetList<RichText>(find.byType(RichText));
      text.write(paragraphs.map((widget) => widget.text.toPlainText()).join());
      for (final element in find.byType(RichText).evaluate()) {
        final paragraph = element.renderObject! as RenderParagraph;
        final rect = paragraph.localToGlobal(Offset.zero) & paragraph.size;
        paragraphLeft ??= rect.left;
        paragraphWidth ??= rect.width;
        expect(paragraph.textAlign, TextAlign.right);
        expect(rect.left, closeTo(paragraphLeft, 0.01));
        expect(rect.width, closeTo(paragraphWidth, 0.01));
        expect(rect.top, greaterThanOrEqualTo(24));
        expect(rect.bottom, lessThanOrEqualTo(336.01));
        if (paragraph.text.toPlainText().endsWith(pieces.last)) {
          expect(rect.bottom, lessThanOrEqualTo(320.01));
        }
      }
      final previous = offset;
      await tester.sendKeyEvent(LogicalKeyboardKey.pageDown);
      await tester.pumpAndSettle();
      if (offset == previous) break;
    }
    expect(text.toString(), pieces.join());
  });

  testWidgets('right-page fragment remains the logical spread destination', (
    tester,
  ) async {
    final book = ParsedEpub(
      title: 'Spread',
      author: 'Lira',
      chapters: [
        EpubChapter(
          title: 'First',
          fileName: 'OEBPS/text/first.xhtml',
          htmlContent: '<p>FIRST CHAPTER</p>',
        ),
        EpubChapter(
          title: 'Second',
          fileName: 'OEBPS/text/second.xhtml',
          htmlContent: '<p>SECOND CHAPTER</p><p id="target">Destination</p>',
        ),
      ],
      toc: const [],
      images: const {},
    );
    final key = GlobalKey<EpubNativeViewState>();
    var settings = const ReaderSettings(
      readingMode: ReadingMode.horizontal,
      enableDualPageSpread: true,
    );
    EpubLocation? latest;
    late StateSetter rebuild;
    tester.view.physicalSize = const Size(1200, 600);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await tester.pumpWidget(
      StatefulBuilder(
        builder: (context, setState) {
          rebuild = setState;
          return _frame(
            EpubNativeView(
              key: key,
              epub: book,
              settings: settings,
              theme: ThemeData.dark(),
              onLocationChanged: (location, _) => latest = location,
            ),
            size: const Size(1200, 500),
          );
        },
      ),
    );
    await tester.pumpAndSettle();
    key.currentState!.scrollToChapter('OEBPS/text/second.xhtml#target');
    await tester.pumpAndSettle();
    expect(latest!.chapterIndex, 1);
    expect(latest!.anchor, 'target');
    expect(latest!.charOffset, 'SECOND CHAPTER'.length);
    rebuild(() => settings = settings.copyWith(enableDualPageSpread: false));
    await tester.pumpAndSettle();
    expect(_renderedText(tester), contains('Destination'));
    expect(_renderedText(tester), isNot(contains('FIRST CHAPTER')));
    expect(latest!.chapterIndex, 1);
  });

  for (final spread in [false, true]) {
    testWidgets(
      'chapter-boundary turns preserve every source unit in ${spread ? 'spreads' : 'single pages'}',
      (tester) async {
        tester.view.devicePixelRatio = 1;
        tester.view.physicalSize = const Size(1200, 800);
        addTearDown(tester.view.resetDevicePixelRatio);
        addTearDown(tester.view.resetPhysicalSize);
        final chapterTexts = [
          for (var chapter = 0; chapter < 5; chapter++)
            '${chapter == 1 ? 'RIGHT DESTINATION. ' : ''}'
                '${List.generate([1, 80, 1, 65, 1][chapter], (unit) => 'C$chapter[$unit] 😀 á content. ').join()}',
        ];
        final book = ParsedEpub(
          title: 'Chapter boundaries',
          author: 'Lira',
          chapters: [
            for (var chapter = 0; chapter < chapterTexts.length; chapter++)
              EpubChapter(
                title: 'Chapter $chapter',
                fileName: 'chapter$chapter.xhtml',
                htmlContent:
                    '<p id="right" style="margin: 0">${chapterTexts[chapter]}</p>',
              ),
          ],
          toc: const [],
          images: const {},
        );
        final key = GlobalKey<EpubNativeViewState>();
        var settings = ReaderSettings(
          readingMode: ReadingMode.horizontal,
          enableDualPageSpread: spread,
        );
        var size = Size(spread ? 1200 : 360, 400);
        final reports = <EpubLocation>[];
        late StateSetter rebuild;
        String visibleText() {
          final paragraphs =
              _visibleParagraphs(
                tester,
                Rect.fromLTWH(0, 24, size.width, size.height - 48),
              ).toList()..sort((a, b) {
                final left = a.localToGlobal(Offset.zero);
                final right = b.localToGlobal(Offset.zero);
                final column = left.dx.compareTo(right.dx);
                return column == 0 ? left.dy.compareTo(right.dy) : column;
              });
          return paragraphs
              .map((paragraph) => paragraph.text.toPlainText())
              .join();
        }

        await tester.pumpWidget(
          StatefulBuilder(
            builder: (context, setState) {
              rebuild = setState;
              return _frame(
                EpubNativeView(
                  key: key,
                  epub: book,
                  settings: settings,
                  theme: ThemeData.dark(),
                  onLocationChanged: (location, _) => reports.add(location),
                ),
                size: size,
              );
            },
          ),
        );
        await tester.pumpAndSettle();
        final pages = <String>[];
        for (var turn = 0; turn < 100; turn++) {
          final text = visibleText();
          expect(text, isNotEmpty);
          pages.add(text);
          await tester.sendKeyEvent(LogicalKeyboardKey.pageDown);
          await tester.pumpAndSettle();
          if (visibleText() == text) break;
        }
        expect(pages.join(), chapterTexts.join());
        for (final text in pages.reversed.skip(1)) {
          await tester.sendKeyEvent(LogicalKeyboardKey.pageUp);
          await tester.pumpAndSettle();
          expect(visibleText(), text);
        }
        await tester.sendKeyEvent(LogicalKeyboardKey.pageUp);
        await tester.pumpAndSettle();
        expect(visibleText(), pages.first);

        if (spread) {
          reports.clear();
          key.currentState!.scrollToChapter('chapter1.xhtml#right');
          await tester.pumpAndSettle();
          expect(visibleText(), startsWith(chapterTexts.first));
          final rightPage =
              _visibleParagraphs(
                tester,
                const Rect.fromLTWH(0, 24, 1200, 352),
              ).singleWhere(
                (paragraph) =>
                    paragraph.text.toPlainText().contains('RIGHT DESTINATION.'),
              );
          expect(
            rightPage.localToGlobal(Offset.zero).dx,
            greaterThan(size.width / 2),
          );
          rebuild(() {
            size = const Size(1000, 420);
            settings = settings.copyWith(fontSize: 22);
          });
          await tester.pumpAndSettle();
          rebuild(() {
            settings = settings.copyWith(enableDualPageSpread: false);
          });
          await tester.pumpAndSettle();
          expect(visibleText(), startsWith('RIGHT DESTINATION.'));
          expect(visibleText(), isNot(contains('C0[0]')));
          expect(reports, isNotEmpty);
          for (final location in reports) {
            expect(location.hasExactCharOffset, isTrue);
            expect(location.chapterIndex, 1);
            expect(location.charOffset, 0);
            expect(location.anchor, 'right');
          }
        }
      },
    );
  }

  testWidgets(
    'relative internal links decode paths and fragments without center tap',
    (tester) async {
      final book = await _encodedHrefBook();
      expect(book.chapters[1].fileName, contains('second chapter.xhtml'));
      var centerTaps = 0;
      EpubLocation? latest;
      await tester.pumpWidget(
        _frame(
          EpubNativeView(
            epub: book,
            settings: const ReaderSettings(
              readingMode: ReadingMode.horizontal,
              enableDualPageSpread: false,
            ),
            theme: ThemeData.dark(),
            onCenterTapped: () => centerTaps++,
            onLocationChanged: (location, _) => latest = location,
          ),
        ),
      );
      await tester.pumpAndSettle();
      await _tapFirstGlyph(tester, 'Open destination');
      await tester.pumpAndSettle();
      expect(centerTaps, 0);
      expect(latest!.chapterIndex, 1);
      expect(latest!.anchor, 'deep anchor');
      expect(_renderedText(tester), contains('DEEP DESTINATION'));
    },
  );

  testWidgets(
    'legacy HTML offsets and v2 content offsets restore differently',
    (tester) async {
      final parts = List.generate(
        100,
        (index) => '[${index.toString().padLeft(3, '0')}] text body. ',
      );
      final text = parts.join();
      final html = '<p data-metadata="${'x' * 8000}">$text</p>';
      final book = ParsedEpub(
        title: 'Location versions',
        author: 'Lira',
        chapters: [
          EpubChapter(
            title: 'Chapter',
            fileName: 'chapter.xhtml',
            htmlContent: html,
          ),
        ],
        toc: const [],
        images: const {},
      );
      final exact = parts.first.length * 20;
      final oldOffset = html.length ~/ 2;
      for (final entry in <(String, int)>[
        ('{"s":0,"c":999999,"f":0.6}', (text.length * 0.6).round()),
        (
          '{"s":0,"c":$oldOffset,"f":0}',
          (oldOffset / html.length * text.length).round(),
        ),
        ('{"v":2,"s":0,"c":$exact,"f":0.8}', exact),
        ('{"s":0,"c":999999,"f":0.8,"so":$exact,"eo":${exact + 5}}', exact),
      ]) {
        EpubLocation? latest;
        await tester.pumpWidget(
          _frame(
            EpubNativeView(
              key: ValueKey(entry.$1),
              epub: book,
              initialLocation: EpubLocation.fromJson(entry.$1),
              settings: const ReaderSettings(
                readingMode: ReadingMode.horizontal,
                enableDualPageSpread: false,
              ),
              theme: ThemeData.dark(),
              onLocationChanged: (location, _) => latest = location,
            ),
          ),
        );
        await tester.pumpAndSettle();
        expect(latest!.charOffset, entry.$2);
        expect(latest!.hasExactCharOffset, isTrue);
        final index = entry.$2 ~/ parts.first.length;
        expect(
          _renderedText(tester),
          contains('[${index.toString().padLeft(3, '0')}]'),
        );
      }
    },
  );

  testWidgets('link boxes include emoji and trailing halves of final glyphs', (
    tester,
  ) async {
    for (final label in ['😀', 'W']) {
      final book = ParsedEpub(
        title: 'Glyph links',
        author: 'Lira',
        chapters: [
          EpubChapter(
            title: 'Source',
            fileName: 'source.xhtml',
            htmlContent: '<p><a href="target.xhtml#dest">$label</a></p>',
          ),
          EpubChapter(
            title: 'Target',
            fileName: 'target.xhtml',
            htmlContent: '<p id="dest">DESTINATION</p>',
          ),
        ],
        toc: const [],
        images: const {},
      );
      var centerTaps = 0;
      EpubLocation? latest;
      await tester.pumpWidget(
        _frame(
          EpubNativeView(
            key: ValueKey(label),
            epub: book,
            settings: const ReaderSettings(
              readingMode: ReadingMode.horizontal,
              enableDualPageSpread: false,
            ),
            theme: ThemeData.dark(),
            onCenterTapped: () => centerTaps++,
            onLocationChanged: (location, _) => latest = location,
          ),
        ),
      );
      await tester.pumpAndSettle();
      final rich = find.descendant(
        of: find.text(label),
        matching: find.byType(RichText),
      );
      final paragraph = tester.renderObject<RenderParagraph>(rich);
      final box = paragraph
          .getBoxesForSelection(_sourceSelection(paragraph, 0, label.length))
          .single;
      await tester.tapAt(
        paragraph.localToGlobal(
          Offset(
            box.left + (box.right - box.left) * 0.8,
            (box.top + box.bottom) / 2,
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(centerTaps, 0);
      expect(latest!.chapterIndex, 1);
      expect(_renderedText(tester), contains('DESTINATION'));
    }
  });

  testWidgets('block-wrapping XHTML links remain actionable', (tester) async {
    for (final prefix in ['<html><body>', '<html><body><br>']) {
      final book = ParsedEpub(
        title: 'Block links',
        author: 'Lira',
        chapters: [
          EpubChapter(
            title: 'Chapter',
            fileName: 'chapter.xhtml',
            htmlContent:
                '$prefix<a href="#destination"><div>Open block link</div></a>'
                '<p>${'Before target. ' * 200}</p>'
                '<p id="destination">BLOCK DESTINATION</p></body></html>',
          ),
        ],
        toc: const [],
        images: const {},
      );
      await tester.pumpWidget(
        _frame(
          EpubNativeView(
            key: ValueKey(prefix),
            epub: book,
            settings: const ReaderSettings(
              readingMode: ReadingMode.horizontal,
              enableDualPageSpread: false,
            ),
            theme: ThemeData.dark(),
          ),
        ),
      );
      await tester.pumpAndSettle();
      await _tapFirstGlyph(tester, 'Open block link');
      await tester.pumpAndSettle();
      expect(_renderedText(tester), contains('BLOCK DESTINATION'));
    }
  });

  testWidgets('an interior paragraph position stays visibly restored', (
    tester,
  ) async {
    final units = List.generate(
      800,
      (index) => '[${index.toString().padLeft(4, '0')}] readable content. ',
    );
    final text = units.join();
    final book = ParsedEpub(
      title: 'Interior position',
      author: 'Lira',
      chapters: [
        EpubChapter(
          title: 'Chapter',
          fileName: 'chapter.xhtml',
          htmlContent: '<p>$text</p>',
        ),
      ],
      toc: const [],
      images: const {},
    );
    var settings = const ReaderSettings();
    var size = const Size(600, 400);
    var readerId = 0;
    EpubLocation initial = EpubLocation.fromPosition(
      chapterIndex: 0,
      charOffset: units.first.length * 300,
      hasExactCharOffset: true,
    );
    EpubLocation? latest;
    late StateSetter rebuild;
    await tester.pumpWidget(
      StatefulBuilder(
        builder: (context, setState) {
          rebuild = setState;
          return _frame(
            EpubNativeView(
              key: ValueKey(readerId),
              epub: book,
              initialLocation: initial,
              settings: settings,
              theme: ThemeData.dark(),
              onLocationChanged: (location, _) => latest = location,
            ),
            size: size,
          );
        },
      ),
    );
    await tester.pumpAndSettle();
    expect(_topVisibleText(tester), contains('[0300]'));
    final beforeDrag = _topVisibleText(tester);
    await tester.drag(find.byType(EpubNativeView), const Offset(0, -420));
    await tester.pumpAndSettle();
    expect(_topVisibleText(tester), isNot(beforeDrag));
    final saved = latest!;
    expect(saved.charOffset, greaterThan(initial.charOffset));
    final marker = RegExp(
      r'\[\d{4}\]',
    ).firstMatch(text.substring(saved.charOffset))!.group(0)!;
    rebuild(() {
      initial = EpubLocation.fromJson(saved.toJson())!;
      readerId++;
    });
    await tester.pumpAndSettle();
    expect(_topVisibleText(tester), contains(marker));
    for (final update in [
      settings.copyWith(fontSize: 23, lineHeight: 1.8),
      settings.copyWith(horizontalPadding: 45),
    ]) {
      rebuild(() => settings = update);
      await tester.pumpAndSettle();
      expect(_topVisibleText(tester), contains(marker));
    }
    rebuild(() => size = const Size(700, 400));
    await tester.pumpAndSettle();
    expect(_topVisibleText(tester), contains(marker));
    rebuild(
      () => settings = settings.copyWith(
        readingMode: ReadingMode.horizontal,
        enableDualPageSpread: false,
      ),
    );
    await tester.pumpAndSettle();
    expect(_renderedText(tester), contains(marker));
    rebuild(
      () => settings = settings.copyWith(readingMode: ReadingMode.vertical),
    );
    await tester.pumpAndSettle();
    expect(_topVisibleText(tester), contains(marker));
  });

  testWidgets(
    'cached chapter jumps keep mounted selection scopes independent',
    (tester) async {
      final key = GlobalKey<EpubNativeViewState>();
      String? selected;
      EpubLocation? selection;
      final book = ParsedEpub(
        title: 'Cached chapters',
        author: 'Lira',
        chapters: [
          for (final name in ['FIRST', 'SECOND', 'THIRD'])
            EpubChapter(
              title: name,
              fileName: '$name.xhtml',
              htmlContent: '<p>$name selectable words</p>',
            ),
        ],
        toc: const [],
        images: const {},
      );
      await tester.pumpWidget(
        _frame(
          EpubNativeView(
            key: key,
            epub: book,
            settings: const ReaderSettings(),
            theme: ThemeData.dark(),
            onTextSelected: (text, location) {
              if (text.isNotEmpty) {
                selected = text;
                selection = EpubLocation.fromJson(location);
              }
            },
          ),
        ),
      );
      await tester.pumpAndSettle();
      key.currentState!.scrollToChapter('SECOND.xhtml');
      await tester.pumpAndSettle();
      final paragraph = tester.renderObject<RenderParagraph>(
        find.descendant(
          of: find.text('SECOND selectable words'),
          matching: find.byType(RichText),
        ),
      );
      final box = paragraph
          .getBoxesForSelection(_sourceSelection(paragraph, 0, 6))
          .single;
      final gesture = await tester.startGesture(
        paragraph.localToGlobal(
          Offset(box.left + 1, (box.top + box.bottom) / 2),
        ),
        kind: PointerDeviceKind.mouse,
      );
      await gesture.moveTo(
        paragraph.localToGlobal(
          Offset(box.right - 1, (box.top + box.bottom) / 2),
        ),
      );
      await gesture.up();
      await tester.pumpAndSettle();
      expect(selected, 'SECOND');
      expect(selection!.chapterIndex, 1);
      expect(selection!.startOffset, 0);
      expect(selection!.endOffset, 6);
    },
  );

  testWidgets(
    'empty spine targets finish restoring before later page navigation',
    (tester) async {
      final book = ParsedEpub(
        title: 'Empty spine chapter',
        author: 'Lira',
        chapters: [
          EpubChapter(
            title: 'First',
            fileName: 'first.xhtml',
            htmlContent: '<p>${'FIRST content. ' * 100}</p>',
          ),
          EpubChapter(
            title: 'Empty',
            fileName: 'empty.xhtml',
            htmlContent: '<html><body></body></html>',
          ),
          EpubChapter(
            title: 'Third',
            fileName: 'third.xhtml',
            htmlContent: '<p>THIRD</p>',
          ),
          EpubChapter(
            title: 'Fourth',
            fileName: 'fourth.xhtml',
            htmlContent: '<p>FOURTH</p><p>${'Fourth content. ' * 100}</p>',
          ),
        ],
        toc: const [],
        images: const {},
      );
      var settings = const ReaderSettings(
        readingMode: ReadingMode.horizontal,
        enableDualPageSpread: false,
      );
      EpubLocation? latest;
      late StateSetter rebuild;
      await tester.pumpWidget(
        StatefulBuilder(
          builder: (context, setState) {
            rebuild = setState;
            return _frame(
              EpubNativeView(
                epub: book,
                initialLocation: EpubLocation.fromPosition(chapterIndex: 1),
                settings: settings,
                theme: ThemeData.dark(),
                onLocationChanged: (location, _) => latest = location,
              ),
            );
          },
        ),
      );
      await tester.pumpAndSettle();
      expect(latest!.chapterIndex, 2);
      expect(_renderedText(tester), contains('THIRD'));
      await tester.sendKeyEvent(LogicalKeyboardKey.pageDown);
      await tester.pumpAndSettle();
      expect(latest!.chapterIndex, 3);
      rebuild(
        () => settings = settings.copyWith(readingMode: ReadingMode.vertical),
      );
      await tester.pumpAndSettle();
      expect(latest!.chapterIndex, 3);
      expect(_topVisibleText(tester), contains('FOURTH'));
    },
  );

  testWidgets(
    'table grid retains spans, borders and wrapped cells in both modes',
    (tester) async {
      const leftText = 'Left column text wraps over several readable lines.';
      final book = _htmlBook(
        '<table>'
        '<tr><th colspan="2">Wide heading</th></tr>'
        '<tr><td rowspan="2"><p>$leftText</p></td><td>Upper right</td></tr>'
        '<tr><td>Lower right</td></tr>'
        '</table>',
      );
      for (final mode in ReadingMode.values) {
        await tester.pumpWidget(
          _frame(
            EpubNativeView(
              key: ValueKey(mode),
              epub: book,
              settings: ReaderSettings(
                readingMode: mode,
                enableDualPageSpread: false,
              ),
              theme: ThemeData.dark(),
            ),
            size: const Size(600, 500),
          ),
        );
        await tester.pumpAndSettle();
        final heading = _cellRect(tester, 'Wide heading');
        final left = _cellRect(tester, leftText);
        final upper = _cellRect(tester, 'Upper right');
        final lower = _cellRect(tester, 'Lower right');
        expect(heading.width, closeTo(left.width + upper.width, 0.01));
        expect(left.top, closeTo(upper.top, 0.01));
        expect(left.right, closeTo(upper.left, 0.01));
        expect(upper.bottom, closeTo(lower.top, 0.01));
        expect(left.height, closeTo(upper.height + lower.height, 0.01));
        expect(
          _paragraph(tester, leftText)
              .getBoxesForSelection(
                _sourceSelection(
                  _paragraph(tester, leftText),
                  0,
                  leftText.length,
                ),
              )
              .length,
          greaterThan(1),
        );
        expect(
          _renderedStyleAt(_paragraph(tester, 'Wide heading'), 0).fontWeight,
          FontWeight.bold,
        );
        final borders = tester
            .widgetList<DecoratedBox>(
              find.descendant(
                of: find.byType(EpubNativeView),
                matching: find.byType(DecoratedBox),
              ),
            )
            .where((box) {
              final decoration = box.decoration;
              return decoration is BoxDecoration && decoration.border != null;
            });
        expect(borders, hasLength(4));
      }
    },
  );

  testWidgets(
    'table pages cover every source cell without splitting rowspans',
    (tester) async {
      final expected = <String>[];
      final rows = StringBuffer('<table>');
      for (var group = 0; group < 10; group++) {
        for (var row = 0; row < 3; row++) {
          rows.write('<tr>');
          if (row == 0) {
            expected.add('GROUP $group');
            rows.write('<td rowspan="3">GROUP $group</td>');
          }
          final label = 'ROW $group.$row';
          expected.add(label);
          rows.write('<td>$label</td></tr>');
        }
      }
      rows.write('</table>');
      var offset = -1;
      await tester.pumpWidget(
        _frame(
          EpubNativeView(
            epub: _htmlBook(rows.toString()),
            settings: const ReaderSettings(
              readingMode: ReadingMode.horizontal,
              enableDualPageSpread: false,
            ),
            theme: ThemeData.dark(),
            onLocationChanged: (location, _) => offset = location.charOffset,
          ),
          size: const Size(600, 360),
        ),
      );
      await tester.pumpAndSettle();
      final actual = <String>[];
      final pagesByLabel = <String, int>{};
      var pageCount = 0;
      for (var page = 0; page < 50; page++) {
        pageCount++;
        final labels = tester
            .widgetList<RichText>(find.byType(RichText))
            .map((text) => text.text.toPlainText())
            .toList();
        actual.addAll(labels);
        for (final label in labels) {
          pagesByLabel[label] = page;
        }
        final previous = offset;
        await tester.sendKeyEvent(LogicalKeyboardKey.pageDown);
        await tester.pumpAndSettle();
        if (offset == previous) break;
      }
      expect(pageCount, greaterThan(1));
      expect(actual, expected);
      for (var group = 0; group < 10; group++) {
        for (var row = 0; row < 3; row++) {
          expect(pagesByLabel['ROW $group.$row'], pagesByLabel['GROUP $group']);
        }
      }
    },
  );

  testWidgets(
    'oversized table cells scroll and their links reveal deep anchors',
    (tester) async {
      final key = GlobalKey<EpubNativeViewState>();
      EpubLocation? latest;
      await tester.pumpWidget(
        _frame(
          EpubNativeView(
            key: key,
            epub: _htmlBook(
              '<table><tr><td><p>${'Tall cell content. ' * 100}</p>'
              '<p id="deep">DEEP CELL</p></td>'
              '<td><a href="#deep">Jump deep</a></td></tr></table>',
            ),
            settings: const ReaderSettings(
              readingMode: ReadingMode.horizontal,
              enableDualPageSpread: false,
            ),
            theme: ThemeData.dark(),
            onLocationChanged: (location, _) => latest = location,
          ),
        ),
      );
      await tester.pumpAndSettle();
      final scrollable = tester.state<ScrollableState>(
        find.byType(Scrollable).first,
      );
      expect(scrollable.position.maxScrollExtent, greaterThan(400));
      expect(tester.getTopLeft(find.text('DEEP CELL')).dy, greaterThan(400));
      await tester.drag(
        find.byType(SingleChildScrollView),
        const Offset(0, -220),
      );
      await tester.pumpAndSettle();
      expect(scrollable.position.pixels, greaterThan(0));
      scrollable.position.jumpTo(0);
      await tester.pumpAndSettle();
      await _tapFirstGlyph(tester, 'Jump deep');
      await tester.pumpAndSettle();
      expect(latest!.anchor, 'deep');
      expect(latest!.charOffset, greaterThan(500));
      final target = tester.getRect(find.text('DEEP CELL'));
      expect(target.top, greaterThanOrEqualTo(24));
      expect(target.bottom, lessThanOrEqualTo(376.01));
    },
  );

  testWidgets('rowspan cell selections and highlights retain source offsets', (
    tester,
  ) async {
    String? selected;
    EpubLocation? location;
    await tester.pumpWidget(
      _frame(
        EpubNativeView(
          epub: _htmlBook(
            '<p>Before</p><table><tr>'
            '<td rowspan="2"><p>Left heading</p><p>CHOSEN</p></td>'
            '<td>Upper right</td></tr><tr><td>Lower right</td></tr></table>',
          ),
          settings: const ReaderSettings(),
          theme: ThemeData.dark(),
          highlights: const [
            {
              'chapterIndex': 0,
              'startOffset': 18,
              'endOffset': 24,
              'color': '#FFEB3B',
            },
          ],
          onTextSelected: (text, json) {
            if (text.isNotEmpty) {
              selected = text;
              location = EpubLocation.fromJson(json);
            }
          },
        ),
      ),
    );
    await tester.pumpAndSettle();
    final paragraph = _paragraph(tester, 'CHOSEN');
    expect(
      _renderedStyleAt(paragraph, 0).backgroundColor,
      const Color(0xffffeb3b).withAlpha(90),
    );
    final box = paragraph
        .getBoxesForSelection(_sourceSelection(paragraph, 0, 6))
        .single;
    final gesture = await tester.startGesture(
      paragraph.localToGlobal(Offset(box.left + 1, (box.top + box.bottom) / 2)),
      kind: PointerDeviceKind.mouse,
    );
    await gesture.moveTo(
      paragraph.localToGlobal(
        Offset(box.right - 1, (box.top + box.bottom) / 2),
      ),
    );
    await gesture.up();
    await tester.pumpAndSettle();
    expect(selected, 'CHOSEN');
    expect(location!.startOffset, 18);
    expect(location!.endOffset, 24);
  });

  testWidgets('linked SVG covers remain contained on their horizontal page', (
    tester,
  ) async {
    EpubLocation? latest;
    final bytes = Uint8List.fromList(
      utf8.encode(
        '<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 300 900">'
        '<rect width="300" height="900" fill="#ff0000"/></svg>',
      ),
    );
    await tester.pumpWidget(
      _frame(
        EpubNativeView(
          epub: _htmlBook(
            '<a href="#end"><img src="../images/cover.svg"/></a>'
            '<p id="end">END OF COVER</p>',
            images: {'OEBPS/images/cover.svg': bytes},
          ),
          settings: const ReaderSettings(
            readingMode: ReadingMode.horizontal,
            enableDualPageSpread: false,
          ),
          theme: ThemeData.dark(),
          onLocationChanged: (location, _) => latest = location,
        ),
      ),
    );
    await tester.pumpAndSettle();
    final cover = tester.getRect(find.byType(SvgPicture));
    expect(cover.top, greaterThanOrEqualTo(24));
    expect(cover.bottom, lessThanOrEqualTo(376));
    expect(cover.left, greaterThanOrEqualTo(0));
    expect(cover.right, lessThanOrEqualTo(600));
    await tester.tap(find.byType(SvgPicture));
    await tester.pumpAndSettle();
    expect(latest!.anchor, 'end');
    expect(_renderedText(tester), contains('END OF COVER'));
  });
  testWidgets(
    'escaped percent filenames and space filenames stay distinct in links',
    (tester) async {
      final book = ParsedEpub(
        title: 'Distinct paths',
        author: 'Lira',
        chapters: [
          EpubChapter(
            title: 'Links',
            fileName: 'OPS/chapter.xhtml',
            htmlContent:
                '<p><a href="figure%2520one.xhtml">Literal percent</a></p>'
                '<p><a href="figure%20one.xhtml">Space</a></p>',
          ),
          EpubChapter(
            title: 'Percent',
            fileName: 'OPS/figure%20one.xhtml',
            htmlContent: '<p>LITERAL PERCENT DOCUMENT</p>',
          ),
          EpubChapter(
            title: 'Space',
            fileName: 'OPS/figure one.xhtml',
            htmlContent: '<p>SPACE DOCUMENT</p>',
          ),
        ],
        toc: const [],
        images: const {},
      );
      for (final mode in ReadingMode.values) {
        final key = GlobalKey<EpubNativeViewState>();
        EpubLocation? latest;
        await tester.pumpWidget(
          _frame(
            EpubNativeView(
              key: key,
              epub: book,
              settings: ReaderSettings(
                readingMode: mode,
                enableDualPageSpread: false,
              ),
              theme: ThemeData.light(),
              onLocationChanged: (value, _) => latest = value,
            ),
          ),
        );
        await tester.pumpAndSettle();
        await _tapFirstGlyph(tester, 'Literal percent');
        await tester.pumpAndSettle();
        expect(latest!.chapterIndex, 1);
        expect(_renderedText(tester), contains('LITERAL PERCENT DOCUMENT'));
        key.currentState!.goToLocation(
          EpubLocation.fromPosition(chapterIndex: 0),
        );
        await tester.pumpAndSettle();
        await _tapFirstGlyph(tester, 'Space');
        await tester.pumpAndSettle();
        expect(latest!.chapterIndex, 2);
        expect(_renderedText(tester), contains('SPACE DOCUMENT'));
      }
    },
  );

  testWidgets(
    'upper-right cell selection uses geometry while copied ranges use source order',
    (tester) async {
      final book = _htmlBook(
        '<p>Before</p><table><tr>'
        '<td rowspan="2"><p>Left heading</p><p>SECOND LEFT</p></td>'
        '<td>UPPER RIGHT</td></tr><tr><td>LOWER RIGHT</td></tr></table>',
      );
      for (final mode in ReadingMode.values) {
        String? selected;
        EpubLocation? location;
        await tester.pumpWidget(
          _frame(
            EpubNativeView(
              key: ValueKey(mode),
              epub: book,
              settings: ReaderSettings(
                readingMode: mode,
                enableDualPageSpread: false,
              ),
              theme: ThemeData.dark(),
              onTextSelected: (text, json) {
                if (text.isEmpty) return;
                selected = text;
                location = EpubLocation.fromJson(json);
              },
            ),
          ),
        );
        await tester.pumpAndSettle();
        await _selectTextRange(tester, 'UPPER RIGHT', 'UPPER RIGHT');
        final rightStart = 'BeforeLeft headingSECOND LEFT'.length;
        expect(selected, 'UPPER RIGHT', reason: '$mode');
        expect(location!.startOffset, rightStart);
        expect(location!.endOffset, rightStart + 'UPPER RIGHT'.length);
        await _selectTextRange(tester, 'Left heading', 'UPPER RIGHT');
        expect(selected, 'Left headingSECOND LEFTUPPER RIGHT');
        expect(location!.startOffset, 'Before'.length);
        expect(location!.endOffset, rightStart + 'UPPER RIGHT'.length);
      }
    },
  );

  testWidgets(
    'manual oversized-page scrolling survives reflow, resize, modes and reopening',
    (tester) async {
      final text = List.generate(
        300,
        (i) => '[${i.toString().padLeft(4, '0')}] sample ',
      ).join();
      final book = _htmlBook(
        '<table><tr><td><p>$text</p></td><td>SIDE CELL</td></tr></table>',
      );
      var settings = const ReaderSettings(
        readingMode: ReadingMode.horizontal,
        enableDualPageSpread: false,
      );
      var size = const Size(600, 400);
      var readerId = 0;
      EpubLocation? initial;
      EpubLocation? latest;
      late StateSetter rebuild;
      await tester.pumpWidget(
        StatefulBuilder(
          builder: (context, setState) {
            rebuild = setState;
            return _frame(
              EpubNativeView(
                key: ValueKey(readerId),
                epub: book,
                initialLocation: initial,
                settings: settings,
                theme: ThemeData.dark(),
                onLocationChanged: (location, _) => latest = location,
              ),
              size: size,
            );
          },
        ),
      );
      await tester.pumpAndSettle();
      await tester.drag(
        find.byType(SingleChildScrollView),
        const Offset(0, -600),
      );
      await tester.pumpAndSettle();
      final saved = latest!;
      expect(saved.hasExactCharOffset, isTrue);
      expect(saved.charOffset, greaterThan(100));
      final marker = RegExp(
        r'\[\d{4}\]',
      ).firstMatch(text.substring(saved.charOffset))!.group(0)!;
      expect(_topVisibleText(tester), contains(marker));
      void checkSavedFrame() {
        expect(_topVisibleText(tester), contains(marker));
        expect(latest!.chapterIndex, saved.chapterIndex);
        expect(latest!.charOffset, saved.charOffset);
      }

      rebuild(() {
        initial = EpubLocation.fromJson(saved.toJson());
        readerId++;
      });
      await _pumpEveryFrame(tester, () {
        if (find.byType(CircularProgressIndicator).evaluate().isEmpty) {
          checkSavedFrame();
        } else {
          expect(latest!.charOffset, saved.charOffset);
        }
      });
      checkSavedFrame();
      rebuild(
        () => settings = settings.copyWith(fontSize: 23, lineHeight: 1.8),
      );
      await _pumpEveryFrame(tester, checkSavedFrame);
      rebuild(() => size = const Size(700, 400));
      await _pumpEveryFrame(tester, checkSavedFrame);
      rebuild(
        () => settings = settings.copyWith(readingMode: ReadingMode.vertical),
      );
      await _pumpEveryFrame(tester, checkSavedFrame);
      rebuild(
        () => settings = settings.copyWith(readingMode: ReadingMode.horizontal),
      );
      await _pumpEveryFrame(tester, checkSavedFrame);
    },
  );

  testWidgets('table rows use constrained SVG and cached raster aspect ratios', (
    tester,
  ) async {
    final wideRaster = await tester.runAsync(() => _rasterBytes(8, 1));
    final portraitRaster = await tester.runAsync(() => _rasterBytes(1, 8));
    for (final mode in ReadingMode.values) {
      for (final svg in [true, false]) {
        final heights = <double>[];
        for (final portrait in [false, true]) {
          final bytes = svg
              ? Uint8List.fromList(
                  utf8.encode(
                    '<svg xmlns="http://www.w3.org/2000/svg" '
                    'viewBox="0 0 ${portrait ? 100 : 800} ${portrait ? 800 : 100}">'
                    '<rect width="100%" height="100%" fill="red"/></svg>',
                  ),
                )
              : (portrait ? portraitRaster! : wideRaster!);
          final path = 'OEBPS/images/figure.${svg ? 'svg' : 'png'}';
          await tester.pumpWidget(
            _frame(
              EpubNativeView(
                key: ValueKey((mode, svg, portrait)),
                epub: _htmlBook(
                  '<table><tr><td><img src="../images/${path.split('/').last}"/>'
                  '</td><td>IMAGE ROW</td></tr></table>'
                  '<p>AFTER IMAGE</p>',
                  images: {path: bytes},
                ),
                settings: ReaderSettings(
                  readingMode: mode,
                  enableDualPageSpread: false,
                ),
                theme: ThemeData.dark(),
              ),
            ),
          );
          if (!svg) {
            await tester.runAsync(
              () => precacheImage(
                MemoryImage(bytes),
                tester.element(find.byType(EpubNativeView)),
              ),
            );
          }
          await tester.pumpAndSettle();
          heights.add(_cellRect(tester, 'IMAGE ROW').height);
          if (!portrait) {
            expect(heights.last, lessThan(140));
            final after = tester.getRect(find.text('AFTER IMAGE'));
            expect(after.top, greaterThanOrEqualTo(24));
            expect(after.bottom, lessThanOrEqualTo(376));
          }
        }
        expect(heights.first, lessThan(heights.last / 2));
      }
    }
  });

  testWidgets(
    'raster SVG covers retain their viewport ratio inside table cells',
    (tester) async {
      final raster = (await tester.runAsync(() => _rasterBytes(1, 8)))!;
      final svg = utf8.encode(
        '<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 400 200">'
        '<image href="portrait.png" width="400" height="200"/></svg>',
      );
      for (final mode in ReadingMode.values) {
        await tester.pumpWidget(
          _frame(
            EpubNativeView(
              key: ValueKey(mode),
              epub: _htmlBook(
                '<table><tr><td><img src="../images/cover.svg"/></td>'
                '<td>VIEWPORT ROW</td></tr></table><p>AFTER VIEWPORT</p>',
                images: {
                  'OEBPS/images/cover.svg': svg,
                  'OEBPS/images/portrait.png': raster,
                },
              ),
              settings: ReaderSettings(
                readingMode: mode,
                enableDualPageSpread: false,
              ),
              theme: ThemeData.light(),
            ),
          ),
        );
        await tester.runAsync(
          () => precacheImage(
            MemoryImage(raster),
            tester.element(find.byType(EpubNativeView)),
          ),
        );
        await tester.pumpAndSettle();
        final row = _cellRect(tester, 'VIEWPORT ROW');
        expect(row.height, closeTo(172, 0.1));
        expect(
          tester.getRect(find.text('AFTER VIEWPORT')).bottom,
          lessThan(376),
        );
      }
    },
  );

  testWidgets(
    'late raster dimensions pack with text without losing a restored target',
    (tester) async {
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = const Size(1200, 800);
      addTearDown(tester.view.resetDevicePixelRatio);
      addTearDown(tester.view.resetPhysicalSize);
      for (final layout in [
        (inTable: true, spread: false),
        (inTable: false, spread: false),
        (inTable: false, spread: true),
      ]) {
        final bytes = (await tester.runAsync(() => _rasterBytes(16, 1)))!;
        final figure = layout.inTable
            ? '<table><tr><td><img src="../images/wide.png"/></td>'
                  '<td>RASTER ROW</td></tr></table>'
            : '<img src="../images/wide.png"/>';
        final book = _htmlBook(
          '<p style="margin: 0">BEFORE RASTER</p>$figure'
          '<p id="after" style="margin: 0">AFTER RASTER</p>',
          images: {'OEBPS/images/wide.png': bytes},
        );
        final leaves = contentLeaves(
          XhtmlParser(
            html: book.chapters.single.htmlContent,
            images: book.images,
            documentPath: book.chapters.single.fileName,
            baseStyle: const TextStyle(fontSize: 18),
          ).parse(),
        );
        final offset = leaves.whereType<TextBlock>().last.charStart;
        final size = layout.inTable
            ? const Size(600, 400)
            : Size(layout.spread ? 1000 : 360, 600);
        final viewport = Rect.fromLTWH(0, 24, size.width, size.height - 48);
        final reports = <EpubLocation>[];
        void checkFrame() {
          _expectFragmentVisible(tester, 'AFTER RASTER', viewport);
          for (final report in reports) {
            expect(report.hasExactCharOffset, isTrue);
            expect(report.chapterIndex, 0);
            expect(report.charOffset, offset);
          }
        }

        await tester.pumpWidget(
          _frame(
            EpubNativeView(
              key: ValueKey(layout),
              epub: book,
              initialLocation: EpubLocation.fromPosition(
                chapterIndex: 0,
                charOffset: offset,
                hasExactCharOffset: true,
              ),
              settings: ReaderSettings(
                readingMode: ReadingMode.horizontal,
                enableDualPageSpread: layout.spread,
                horizontalPadding: 20,
              ),
              theme: ThemeData.dark(),
              onLocationChanged: (value, _) => reports.add(value),
            ),
            size: size,
          ),
        );
        await _pumpEveryFrame(tester, () {
          if (find.byType(CircularProgressIndicator).evaluate().isEmpty) {
            checkFrame();
          } else {
            expect(reports, isEmpty);
          }
        });
        checkFrame();
        await tester.runAsync(
          () => precacheImage(
            MemoryImage(bytes),
            tester.element(find.byType(EpubNativeView)),
          ),
        );
        await _pumpEveryFrame(tester, checkFrame);
        expect(reports, isNotEmpty);
        final before = tester.getRect(find.text('BEFORE RASTER'));
        final target = tester.getRect(find.text('AFTER RASTER'));
        expect(before.top, greaterThanOrEqualTo(viewport.top));
        expect(target.bottom, lessThanOrEqualTo(viewport.bottom));
        expect(target.left, closeTo(before.left, .01));
        expect(target.right, closeTo(before.right, .01));
        if (layout.inTable) {
          expect(_cellRect(tester, 'RASTER ROW').height, lessThan(140));
        } else {
          final image = tester.getRect(find.byType(Image));
          expect(image.width, closeTo(before.width, .01));
          expect(image.height, closeTo(image.width / 16, .01));
          expect(image.left, closeTo(before.left, .01));
          expect(image.top, greaterThanOrEqualTo(before.bottom));
          expect(target.top, greaterThanOrEqualTo(image.bottom));
        }
      }
    },
  );

  testWidgets(
    'linked cover padding and contained-image gutters do not activate links',
    (tester) async {
      final raster = (await tester.runAsync(() => _rasterBytes(1, 3)))!;
      for (final svg in [true, false]) {
        var centerTaps = 0;
        EpubLocation? latest;
        final bytes = svg
            ? Uint8List.fromList(
                utf8.encode(
                  '<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 300 900">'
                  '<rect width="300" height="900" fill="red"/></svg>',
                ),
              )
            : raster;
        final path = 'cover.${svg ? 'svg' : 'png'}';
        await tester.pumpWidget(
          _frame(
            EpubNativeView(
              key: ValueKey(svg),
              epub: ParsedEpub(
                title: 'Cover gutters',
                author: 'Lira',
                chapters: [
                  EpubChapter(
                    title: 'Cover',
                    fileName: 'cover.xhtml',
                    htmlContent:
                        '<a href="target.xhtml"><img src="$path"/></a>',
                  ),
                  EpubChapter(
                    title: 'Next',
                    fileName: 'next.xhtml',
                    htmlContent: '<p>NEXT PAGE</p>',
                  ),
                  EpubChapter(
                    title: 'Link target',
                    fileName: 'target.xhtml',
                    htmlContent: '<p>LINK TARGET</p>',
                  ),
                ],
                toc: const [],
                images: {path: bytes},
              ),
              settings: const ReaderSettings(
                readingMode: ReadingMode.horizontal,
                enableDualPageSpread: false,
              ),
              theme: ThemeData.dark(),
              onCenterTapped: () => centerTaps++,
              onLocationChanged: (value, _) => latest = value,
            ),
          ),
        );
        if (!svg) {
          await tester.runAsync(
            () => precacheImage(
              MemoryImage(bytes),
              tester.element(find.byType(EpubNativeView)),
            ),
          );
        }
        await tester.pumpAndSettle();
        await tester.tapAt(const Offset(300, 25));
        await tester.pumpAndSettle();
        expect(centerTaps, 1);
        expect(latest!.chapterIndex, 0);
        await tester.tapAt(const Offset(550, 180));
        await tester.pumpAndSettle();
        expect(latest!.chapterIndex, 1);
        expect(_renderedText(tester), contains('NEXT PAGE'));
        expect(_renderedText(tester), isNot(contains('LINK TARGET')));
      }
    },
  );

  testWidgets(
    'terminal anchors reveal the final caret inside an oversized table row',
    (tester) async {
      final text = '${'Tall terminal content. ' * 120}TERMINAL WORD';
      EpubLocation? latest;
      await tester.pumpWidget(
        _frame(
          EpubNativeView(
            epub: _htmlBook(
              '<table><tr><td><a href="#terminal">Jump terminal</a></td>'
              '<td><p>$text<span id="terminal"></span></p></td>'
              '</tr></table>',
            ),
            settings: const ReaderSettings(
              readingMode: ReadingMode.horizontal,
              enableDualPageSpread: false,
            ),
            theme: ThemeData.dark(),
            onLocationChanged: (value, _) => latest = value,
          ),
        ),
      );
      await tester.pumpAndSettle();
      await _tapFirstGlyph(tester, 'Jump terminal');
      await tester.pumpAndSettle();
      expect(latest!.charOffset, 'Jump terminal'.length + text.length);
      final paragraph = _paragraph(tester, text);
      final last = paragraph
          .getBoxesForSelection(
            _sourceSelection(
              paragraph,
              text.length - 'TERMINAL WORD'.length,
              text.length,
            ),
          )
          .last
          .toRect();
      final top = paragraph.localToGlobal(last.topLeft).dy;
      final bottom = paragraph.localToGlobal(last.bottomRight).dy;
      expect(top, greaterThanOrEqualTo(24));
      expect(bottom, lessThanOrEqualTo(376));
    },
  );

  testWidgets(
    'escaped package TOC locators distinguish percent and space filenames',
    (tester) async {
      final book = ParsedEpub(
        title: 'TOC paths',
        author: 'Lira',
        chapters: [
          EpubChapter(
            title: 'Start',
            fileName: 'OPS/start.xhtml',
            htmlContent: '<p>START</p>',
          ),
          EpubChapter(
            title: 'Percent',
            fileName: 'OPS/figure%20one.xhtml',
            htmlContent: '<p>LITERAL PERCENT DOCUMENT</p>',
          ),
          EpubChapter(
            title: 'Space',
            fileName: 'OPS/figure one.xhtml',
            htmlContent: '<p>SPACE DOCUMENT</p>',
          ),
        ],
        toc: const [],
        images: const {},
      );
      for (final mode in ReadingMode.values) {
        final key = GlobalKey<EpubNativeViewState>();
        EpubLocation? latest;
        await tester.pumpWidget(
          _frame(
            EpubNativeView(
              key: key,
              epub: book,
              settings: ReaderSettings(
                readingMode: mode,
                enableDualPageSpread: false,
              ),
              theme: ThemeData.dark(),
              onLocationChanged: (value, _) => latest = value,
            ),
          ),
        );
        await tester.pumpAndSettle();
        for (final index in [2, 1]) {
          key.currentState!.scrollToChapter(
            Uri(
              pathSegments: book.chapters[index].fileName.split('/'),
            ).toString(),
          );
          await tester.pumpAndSettle();
          expect(latest!.chapterIndex, index);
          expect(
            _renderedText(tester),
            contains(
              index == 1 ? 'LITERAL PERCENT DOCUMENT' : 'SPACE DOCUMENT',
            ),
          );
        }
      }
    },
  );

  testWidgets('deferred raster decode preserves a visible horizontal turn', (
    tester,
  ) async {
    final bytes = (await tester.runAsync(() => _rasterBytes(16, 1)))!;
    final decoded = Completer<ImageInfo>();
    final provider = MemoryImage(bytes);
    PaintingBinding.instance.imageCache.putIfAbsent(
      provider,
      () => OneFrameImageStreamCompleter(decoded.future),
    );
    addTearDown(() => PaintingBinding.instance.imageCache.evict(provider));
    final book = _htmlBook(
      [
        for (var index = 0; index < 140; index++)
          '<p>PAGE $index ${'Readable railway observations. ' * 14}</p>'
              '<img src="../images/deferred.png"/>',
      ].join(),
      images: {'OEBPS/images/deferred.png': bytes},
    );
    final elements = XhtmlParser(
      html: book.chapters.single.htmlContent,
      images: book.images,
      documentPath: book.chapters.single.fileName,
      baseStyle: const TextStyle(fontSize: 18),
    ).parse();
    final target = elements.whereType<TextBlock>().firstWhere(
      (block) => block.span.toPlainText().startsWith('PAGE 120 '),
    );
    EpubLocation? latest;
    await tester.pumpWidget(
      _frame(
        EpubNativeView(
          epub: book,
          initialLocation: EpubLocation.fromPosition(
            chapterIndex: 0,
            charOffset: target.charStart,
            hasExactCharOffset: true,
          ),
          settings: const ReaderSettings(
            readingMode: ReadingMode.horizontal,
            enableDualPageSpread: false,
          ),
          theme: ThemeData.light(),
          onLocationChanged: (value, _) => latest = value,
        ),
      ),
    );
    await tester.pumpAndSettle();
    final before = latest!;
    expect(find.byType(CircularProgressIndicator), findsNothing);
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowRight);
    await tester.pump(const Duration(milliseconds: 16));
    final image = await tester.runAsync(() async {
      final codec = await ui.instantiateImageCodec(bytes);
      final frame = await codec.getNextFrame();
      codec.dispose();
      return frame.image;
    });
    decoded.complete(ImageInfo(image: image!));
    for (var frame = 0; frame < 36; frame++) {
      await tester.pump(const Duration(milliseconds: 16));
      expect(
        find.byType(CircularProgressIndicator),
        findsNothing,
        reason: 'Decode must not blank visible frame $frame',
      );
      expect(find.byType(RichText), findsWidgets);
    }
    await tester.pumpAndSettle();
    expect(latest!.charOffset, greaterThan(before.charOffset));
    expect(tester.takeException(), isNull);
  });

  testWidgets(
    'horizontal page height grows upward while preserving the passage',
    (tester) async {
      final book = _paginationBook();
      final key = GlobalKey<EpubNativeViewState>();
      var fraction = ReaderSettings.minPageHeightFraction;
      EpubLocation? latest;
      late StateSetter rebuild;
      await tester.pumpWidget(
        StatefulBuilder(
          builder: (context, setState) {
            rebuild = setState;
            return _frame(
              EpubNativeView(
                key: key,
                epub: book,
                initialLocation: _paginationLocation(book, 0, '[C0:060]'),
                settings: ReaderSettings(
                  readingMode: ReadingMode.horizontal,
                  enableDualPageSpread: false,
                  pageHeightFraction: fraction,
                ),
                theme: ThemeData.light(),
                onLocationChanged: (value, _) => latest = value,
              ),
            );
          },
        ),
      );
      await tester.pumpAndSettle();
      Rect pageRect() => tester.getRect(find.byType(SingleChildScrollView));
      final smaller = pageRect();
      final location = latest!;
      rebuild(() => fraction = ReaderSettings.maxPageHeightFraction);
      await tester.pump();
      expect(find.byType(CircularProgressIndicator), findsNothing);
      await tester.pumpAndSettle();
      final larger = pageRect();
      expect(larger.bottom, closeTo(smaller.bottom, 0.1));
      expect(larger.top, lessThan(smaller.top));
      expect(larger.height, greaterThan(smaller.height));
      expect(latest!.chapterIndex, location.chapterIndex);
      expect(latest!.charOffset, location.charOffset);
      expect(_renderedText(tester), contains('[C0:060]'));
    },
  );

  testWidgets(
    'exact page reports cover every chapter and match actual page turns',
    (tester) async {
      final book = _book();
      final key = GlobalKey<EpubNativeViewState>();
      final reports = <({int current, int total})?>[];
      final visitedChapters = <int>{};
      late StateSetter rebuild;
      void report(({int current, int total})? value) {
        rebuild(() => reports.add(value));
      }

      await tester.pumpWidget(
        StatefulBuilder(
          builder: (context, setState) {
            rebuild = setState;
            return _frame(
              MediaQuery(
                data: const MediaQueryData(disableAnimations: true),
                child: EpubNativeView(
                  key: key,
                  epub: book,
                  initialLocation: EpubLocation.fromPosition(
                    chapterIndex: 1,
                    hasExactCharOffset: true,
                  ),
                  settings: const ReaderSettings(
                    readingMode: ReadingMode.horizontal,
                    enableDualPageSpread: false,
                  ),
                  theme: ThemeData.light(),
                  onPaginatedPageChanged: report,
                  onPositionBeforeProgress: (location) {
                    visitedChapters.add(location.chapterIndex);
                  },
                ),
              ),
            );
          },
        ),
      );
      await _pumpUntilExactPageReport(tester, reports);
      expect(reports.first, isNull);
      expect(reports.last!.current, greaterThan(1));
      expect(key.currentState!.parsedChapterAnchors(0), isNull);
      final total = reports.last!.total;
      expect(total, greaterThan(book.chapters.length));
      key.currentState!.goToLocation(
        EpubLocation.fromPosition(chapterIndex: 0, hasExactCharOffset: true),
      );
      await _pumpUntilExactPageReport(
        tester,
        reports,
        matches: (value) => value == (current: 1, total: total),
      );
      expect(reports.last, (current: 1, total: total));
      for (var current = 2; current <= total; current++) {
        await tester.sendKeyEvent(LogicalKeyboardKey.arrowRight);
        await _pumpUntilExactPageReport(
          tester,
          reports,
          matches: (value) => value == (current: current, total: total),
        );
        expect(reports.last, (current: current, total: total));
      }
      expect(visitedChapters, {0, 1, 2});
      final reportCount = reports.length;
      await tester.sendKeyEvent(LogicalKeyboardKey.arrowRight);
      await _pumpUntilExactPageReport(tester, reports);
      expect(reports.length, reportCount);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets('hidden page numbers stay lazy and reflow discards old totals', (
    tester,
  ) async {
    var precedingReads = 0;
    final book = ParsedEpub(
      title: 'Lazy exact page labels',
      author: 'Lira',
      chapters: [
        _ObservedChapter(
          title: 'Unvisited',
          fileName: 'before.xhtml',
          htmlContent: '<p>${'Unvisited preceding chapter. ' * 500}</p>',
          onRead: () => precedingReads++,
        ),
        EpubChapter(
          title: 'Current',
          fileName: 'current.xhtml',
          htmlContent: '<p>${'Current chapter text. ' * 300}</p>',
        ),
      ],
      toc: const [],
      images: const {},
    );
    final reports = <({int current, int total})?>[];
    var enabled = false;
    var size = const Size(600, 400);
    late StateSetter rebuild;
    void report(({int current, int total})? value) {
      rebuild(() => reports.add(value));
    }

    await tester.pumpWidget(
      StatefulBuilder(
        builder: (context, setState) {
          rebuild = setState;
          return _frame(
            MediaQuery(
              data: const MediaQueryData(disableAnimations: true),
              child: EpubNativeView(
                epub: book,
                initialLocation: EpubLocation.fromPosition(
                  chapterIndex: 1,
                  hasExactCharOffset: true,
                ),
                settings: const ReaderSettings(
                  readingMode: ReadingMode.horizontal,
                  enableDualPageSpread: false,
                ),
                theme: ThemeData.light(),
                onPaginatedPageChanged: enabled ? report : null,
              ),
            ),
            size: size,
          );
        },
      ),
    );
    await _pumpEveryFrame(tester, () {});
    expect(precedingReads, 0);
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowRight);
    await _pumpEveryFrame(tester, () {});
    expect(precedingReads, 0);
    rebuild(() => enabled = true);
    await tester.pump();
    expect(reports, [null]);
    expect(find.byType(CircularProgressIndicator), findsNothing);
    await _pumpUntilExactPageReport(tester, reports);
    expect(reports.last!.current, greaterThan(2));
    expect(precedingReads, 1);
    final previousTotal = reports.last!.total;
    rebuild(() => enabled = false);
    await tester.pump();
    reports.clear();
    rebuild(() => size = const Size(420, 300));
    await _pumpEveryFrame(tester, () {});
    expect(reports, isEmpty);
    expect(precedingReads, 1);
    rebuild(() => enabled = true);
    await tester.pump();
    expect(reports, [null]);
    await _pumpUntilExactPageReport(tester, reports);
    expect(reports.last!.total, greaterThan(previousTotal));
    expect(precedingReads, 2);
    expect(tester.takeException(), isNull);
  });

  testWidgets(
    'resize and typography invalidate totals while the passage stays rendered',
    (tester) async {
      final book = _book();
      final reports = <({int current, int total})?>[];
      var size = const Size(600, 400);
      var fontSize = 18.0;
      late StateSetter rebuild;
      void report(({int current, int total})? value) {
        reports.add(value);
      }

      await tester.pumpWidget(
        StatefulBuilder(
          builder: (context, setState) {
            rebuild = setState;
            return _frame(
              EpubNativeView(
                epub: book,
                settings: ReaderSettings(
                  readingMode: ReadingMode.horizontal,
                  enableDualPageSpread: false,
                  fontSize: fontSize,
                ),
                theme: ThemeData.light(),
                onPaginatedPageChanged: report,
              ),
              size: size,
            );
          },
        ),
      );
      await _pumpUntilExactPageReport(tester, reports);
      final wideTotal = reports.last!.total;
      reports.clear();
      rebuild(() => size = const Size(420, 300));
      await tester.pump();
      expect(reports.first, isNull);
      expect(find.byType(CircularProgressIndicator), findsNothing);
      expect(find.byType(RichText), findsWidgets);
      await _pumpUntilExactPageReport(tester, reports);
      final narrowTotal = reports.last!.total;
      expect(narrowTotal, greaterThan(wideTotal));
      reports.clear();
      rebuild(() => fontSize = 26);
      await tester.pump();
      expect(reports.first, isNull);
      expect(find.byType(CircularProgressIndicator), findsNothing);
      await _pumpUntilExactPageReport(tester, reports);
      expect(reports.last!.total, greaterThan(narrowTotal));
      expect(reports.last!.current, 1);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets('a spread reports its first visible page, not its spread index', (
    tester,
  ) async {
    await tester.binding.setSurfaceSize(const Size(1100, 650));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    final reports = <({int current, int total})?>[];
    final book = _book();
    var dualPage = true;
    late StateSetter rebuild;
    await tester.pumpWidget(
      StatefulBuilder(
        builder: (context, setState) {
          rebuild = setState;
          return _frame(
            MediaQuery(
              data: const MediaQueryData(
                size: Size(1100, 650),
                disableAnimations: true,
              ),
              child: EpubNativeView(
                epub: book,
                settings: ReaderSettings(
                  readingMode: ReadingMode.horizontal,
                  enableDualPageSpread: dualPage,
                ),
                theme: ThemeData.light(),
                onPaginatedPageChanged: reports.add,
              ),
            ),
            size: const Size(1000, 400),
          );
        },
      ),
    );
    await _pumpUntilExactPageReport(tester, reports);
    final total = reports.last!.total;
    expect(reports.last!.current, 1);
    for (var current = 3; current <= total; current += 2) {
      await tester.sendKeyEvent(LogicalKeyboardKey.arrowRight);
      await _pumpUntilExactPageReport(
        tester,
        reports,
        matches: (value) => value == (current: current, total: total),
      );
      expect(reports.last, (current: current, total: total));
    }
    rebuild(() => dualPage = false);
    await tester.pump();
    expect(reports.last, isNull);
    expect(find.byType(CircularProgressIndicator), findsNothing);
    await _pumpUntilExactPageReport(tester, reports);
    expect(reports.last!.total, lessThan(total));
    expect(tester.takeException(), isNull);
  });

  testWidgets(
    'navigation and weighted progress do not wait for a pending page count',
    (tester) async {
      final book = _paginationBook();
      final reports = <({int current, int total})?>[];
      var enabled = true;
      EpubLocation? latest;
      double? percentage;
      late StateSetter rebuild;
      await tester.pumpWidget(
        StatefulBuilder(
          builder: (context, setState) {
            rebuild = setState;
            return _frame(
              MediaQuery(
                data: const MediaQueryData(disableAnimations: true),
                child: EpubNativeView(
                  epub: book,
                  settings: const ReaderSettings(
                    readingMode: ReadingMode.horizontal,
                    enableDualPageSpread: false,
                  ),
                  theme: ThemeData.light(),
                  onPaginatedPageChanged: enabled ? reports.add : null,
                  onPositionBeforeProgress: (location) => latest = location,
                  onLocationChanged: (location, value) {
                    latest = location;
                    percentage = value;
                  },
                ),
              ),
            );
          },
        ),
      );
      for (
        var frame = 0;
        frame < 60 &&
            find.byType(CircularProgressIndicator).evaluate().isNotEmpty;
        frame++
      ) {
        await tester.pump(const Duration(milliseconds: 16));
      }
      expect(find.byType(CircularProgressIndicator), findsNothing);
      expect(reports.last, isNull);
      await tester.sendKeyEvent(LogicalKeyboardKey.arrowRight);
      await tester.pump(const Duration(milliseconds: 16));
      expect(latest!.charOffset, greaterThan(0));
      expect(find.byType(CircularProgressIndicator), findsNothing);
      rebuild(() => enabled = false);
      await _pumpEveryFrame(tester, () {});
      expect(reports.whereType<({int current, int total})>(), isEmpty);
      expect(percentage, isNotNull);
      expect(percentage, greaterThan(0));
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets('counting header-sized images does not resolve their decoders', (
    tester,
  ) async {
    final bytes = (await tester.runAsync(() => _rasterBytes(16, 1)))!;
    final decoded = Completer<ImageInfo>();
    final completer = _ObservedImageCompleter(decoded.future);
    final provider = MemoryImage(bytes);
    PaintingBinding.instance.imageCache.putIfAbsent(provider, () => completer);
    addTearDown(() => PaintingBinding.instance.imageCache.evict(provider));
    final initialListeners = completer.addedListeners;
    final reports = <({int current, int total})?>[];
    final book = ParsedEpub(
      title: 'Header dimensions',
      author: 'Lira',
      chapters: [
        EpubChapter(
          title: 'Visible',
          fileName: 'visible.xhtml',
          htmlContent: '<p>${'VISIBLE FIRST CHAPTER. ' * 300}</p>',
        ),
        EpubChapter(
          title: 'Images',
          fileName: 'images.xhtml',
          htmlContent: '<p>UNVISITED IMAGE</p><img src="wide.png"/>',
        ),
      ],
      toc: const [],
      images: {'wide.png': bytes},
    );
    await tester.pumpWidget(
      _frame(
        EpubNativeView(
          epub: book,
          settings: const ReaderSettings(
            readingMode: ReadingMode.horizontal,
            enableDualPageSpread: false,
          ),
          theme: ThemeData.light(),
          onPaginatedPageChanged: reports.add,
        ),
      ),
    );
    await _pumpUntilExactPageReport(tester, reports);
    expect(reports.last, isNotNull);
    expect(completer.addedListeners, initialListeners);
    expect(tester.takeException(), isNull);
  });

  testWidgets('late image dimensions invalidate the exact fallback total', (
    tester,
  ) async {
    final bytes = Uint8List.fromList([0, 1, 2, 3]);
    final decoded = Completer<ImageInfo>();
    final provider = MemoryImage(bytes);
    PaintingBinding.instance.imageCache.putIfAbsent(
      provider,
      () => OneFrameImageStreamCompleter(decoded.future),
    );
    addTearDown(() => PaintingBinding.instance.imageCache.evict(provider));
    final reports = <({int current, int total})?>[];
    final key = GlobalKey<EpubNativeViewState>();
    final book = ParsedEpub(
      title: 'Late dimensions',
      author: 'Lira',
      chapters: [
        EpubChapter(
          title: 'Visible',
          fileName: 'visible.xhtml',
          htmlContent: '<p>${'VISIBLE FIRST CHAPTER. ' * 300}</p>',
        ),
        EpubChapter(
          title: 'Images',
          fileName: 'images.xhtml',
          htmlContent: [
            for (var image = 0; image < 10; image++)
              '<p>IMAGE $image</p><img src="unknown.bin"/>',
          ].join(),
        ),
      ],
      toc: const [],
      images: {'unknown.bin': bytes},
    );
    await tester.pumpWidget(
      _frame(
        EpubNativeView(
          key: key,
          epub: book,
          settings: const ReaderSettings(
            readingMode: ReadingMode.horizontal,
            enableDualPageSpread: false,
          ),
          theme: ThemeData.light(),
          onPaginatedPageChanged: reports.add,
        ),
      ),
    );
    await _pumpUntilExactPageReport(tester, reports);
    final fallbackTotal = reports.last!.total;
    key.currentState!.goToLocation(
      EpubLocation.fromPosition(chapterIndex: 1, hasExactCharOffset: true),
    );
    await _pumpUntilExactPageReport(
      tester,
      reports,
      matches: (value) => value.current > 1,
    );
    reports.clear();
    final image = await tester.runAsync(() async {
      final validBytes = await _rasterBytes(16, 1);
      final codec = await ui.instantiateImageCodec(validBytes);
      final frame = await codec.getNextFrame();
      codec.dispose();
      return frame.image;
    });
    decoded.complete(ImageInfo(image: image!));
    await _pumpUntilExactPageReport(tester, reports);
    expect(reports, contains(null));
    expect(reports.last!.total, lessThan(fallbackTotal));
    expect(reports.last!.current, greaterThan(1));
    expect(find.byType(CircularProgressIndicator), findsNothing);
    expect(_renderedText(tester), contains('IMAGE'));
    expect(tester.takeException(), isNull);
  });

  testWidgets('exact page counting waits for panel animation to become idle', (
    tester,
  ) async {
    var distantReads = 0;
    final book = ParsedEpub(
      title: 'Idle page counting',
      author: 'Lira',
      chapters: [
        EpubChapter(
          title: 'Visible',
          fileName: 'visible.xhtml',
          htmlContent: '<p>${'VISIBLE READING CONTENT. ' * 300}</p>',
        ),
        for (var chapter = 1; chapter < 3; chapter++)
          EpubChapter(
            title: 'Neighbour $chapter',
            fileName: 'neighbour$chapter.xhtml',
            htmlContent: '<p>NEIGHBOUR $chapter</p>',
          ),
        _ObservedChapter(
          title: 'Distant',
          fileName: 'distant.xhtml',
          htmlContent: [
            for (var paragraph = 0; paragraph < 400; paragraph++)
              '<p>DISTANT $paragraph '
                  '${'Unvisited chapter content. ' * 8}</p>',
          ].join(),
          onRead: () => distantReads++,
        ),
      ],
      toc: const [],
      images: const {},
    );
    final reports = <({int current, int total})?>[];
    EpubLocation? latest;
    final panel = AnimationController(
      vsync: tester,
      duration: const Duration(milliseconds: 600),
    )..repeat(reverse: true);
    addTearDown(panel.dispose);
    await tester.pumpWidget(
      _frame(
        Stack(
          children: [
            Positioned.fill(
              child: MediaQuery(
                data: const MediaQueryData(disableAnimations: true),
                child: EpubNativeView(
                  epub: book,
                  settings: const ReaderSettings(
                    readingMode: ReadingMode.horizontal,
                    enableDualPageSpread: false,
                  ),
                  theme: ThemeData.light(),
                  onPaginatedPageChanged: reports.add,
                  onPositionBeforeProgress: (value) => latest = value,
                ),
              ),
            ),
            Positioned(
              top: 0,
              right: 0,
              child: FadeTransition(
                opacity: panel,
                child: const SizedBox(
                  width: 80,
                  height: 16,
                  child: ColoredBox(color: Colors.black),
                ),
              ),
            ),
          ],
        ),
      ),
    );
    for (
      var frame = 0;
      frame < 60 &&
          find.byType(CircularProgressIndicator).evaluate().isNotEmpty;
      frame++
    ) {
      await tester.pump(const Duration(milliseconds: 16));
      expect(distantReads, 0);
      expect(reports.whereType<({int current, int total})>(), isEmpty);
    }
    expect(find.byType(CircularProgressIndicator), findsNothing);
    expect(latest!.chapterIndex, 0);
    expect(latest!.charOffset, 0);
    for (var frame = 0; frame < 45; frame++) {
      if (frame == 20) {
        await tester.sendKeyEvent(LogicalKeyboardKey.arrowRight);
      }
      await tester.pump(const Duration(milliseconds: 16));
      expect(tester.binding.transientCallbackCount, greaterThan(0));
      expect(tester.binding.hasScheduledFrame, isTrue);
      expect(distantReads, 0);
      expect(reports.whereType<({int current, int total})>(), isEmpty);
      expect(find.byType(CircularProgressIndicator), findsNothing);
      expect(_renderedText(tester), contains('VISIBLE READING CONTENT.'));
    }
    expect(latest!.chapterIndex, 0);
    expect(latest!.charOffset, greaterThan(0));
    panel.stop();
    await _pumpUntilExactPageReport(tester, reports);
    expect(distantReads, 1);
    expect(reports.first, isNull);
    expect(reports.whereType<({int current, int total})>(), hasLength(1));
    expect(reports.last!.current, 2);
    expect(reports.last!.total, greaterThan(book.chapters.length));
    expect(find.byType(CircularProgressIndicator), findsNothing);
    expect(_renderedText(tester), contains('VISIBLE READING CONTENT.'));
    expect(tester.takeException(), isNull);
  });
}
