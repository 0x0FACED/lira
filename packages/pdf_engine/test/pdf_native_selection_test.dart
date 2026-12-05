import 'dart:async';
import 'dart:io';

import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pdf_engine/pdf_engine.dart';
import 'package:pdfrx/pdfrx.dart';

import 'support/pdf_fixture.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final modulePath = Platform.environment['PDFIUM_PATH'];
  final nativeRequirement = modulePath == null
      ? 'Set PDFIUM_PATH to the real platform PDFium module; no plugin mocks are used'
      : false;

  test(
    'native PDF text selection survives locator persistence with page geometry',
    () async {
      Pdfrx.pdfiumModulePath = modulePath;
      final document = await PdfDocument.openData(
        readerPdfFixtureBytes(),
        useProgressiveLoading: false,
      );
      addTearDown(document.dispose);
      expect(document.pages.length, 3);
      expect((await document.loadOutline()).single.dest!.pageNumber, 3);
      final text = await document.pages[2].loadText();
      final start = text.fullText.indexOf('Bottom target text');
      expect(start, greaterThanOrEqualTo(0));
      final selected = PdfReaderSelection.fromTextSelections([
        PdfTextRanges(
          pageText: text,
          ranges: [
            PdfTextRange(
              start: start,
              end: start + 'Bottom target text'.length,
            ),
          ],
        ),
      ])!;
      final restored = PdfReaderLocation.tryParse(selected.location.encode())!;
      expect(selected.text, 'Bottom target text');
      expect(restored.pageNumber, 3);
      final range = restored.selections.single.ranges.single;
      expect(
        text.fullText.substring(range.start, range.end),
        'Bottom target text',
      );
      final geometry = restored.targetRect!;
      expect(geometry.left, inInclusiveRange(29, 40));
      expect(geometry.right, inInclusiveRange(120, 200));
      expect(geometry.top, inInclusiveRange(100, 120));
      expect(geometry.bottom, inInclusiveRange(85, 105));
      expect(restored.rectsForPage(2), isEmpty);
    },
    skip: nativeRequirement,
  );

  testWidgets(
    'saved PDF highlight taps respect paint order, native gestures and links',
    (tester) async {
      Pdfrx.pdfiumModulePath = modulePath;
      final data = readerPdfFixtureBytes();
      final document = (await tester.runAsync(
        () => PdfDocument.openData(data, useProgressiveLoading: false),
      ))!;
      addTearDown(document.dispose);
      final text = (await tester.runAsync(document.pages.first.loadText))!;
      PdfTextRange range(String value) {
        final start = text.fullText.indexOf(value);
        expect(start, greaterThanOrEqualTo(0));
        return PdfTextRange(start: start, end: start + value.length);
      }

      String location(List<PdfTextRange> ranges) =>
          PdfReaderSelection.fromTextSelections([
            PdfTextRanges(pageText: text, ranges: ranges),
          ])!.location.encode();
      final alpha = range('alpha');
      final phrase = range('Highlight this sentence');
      final savedLocation = location([alpha, phrase]);
      var highlights = <Map<String, dynamic>>[
        {
          'highlightId': 'under',
          'location': savedLocation,
          'color': '#FFFF00',
          'editable': true,
        },
        {
          'highlightId': 'top',
          'location': savedLocation,
          'color': '#00FF00',
          'editable': true,
        },
        {
          'highlightId': 'search-overlap',
          'location': savedLocation,
          'color': '#FFAA00',
        },
        {
          'highlightId': 'search-only',
          'location': location([range('bravo')]),
          'color': '#FFAA00',
        },
        {
          'highlightId': 'link-highlight',
          'location': location([range('Jump to final page')]),
          'color': '#FFFF00',
          'editable': true,
        },
      ];
      final controller = PdfViewerController();
      final taps = <({String id, Rect anchor})>[];
      var centerTaps = 0;
      var selectedText = '';
      var enabled = true;
      Future<void> mount() => tester.pumpWidget(
        MaterialApp(
          theme: ThemeData(platform: TargetPlatform.macOS),
          home: PdfViewerWidget(
            data: data,
            controller: controller,
            highlights: highlights,
            onTextSelected: (text, _) => selectedText = text,
            onCenterTapped: () => centerTaps++,
            onHighlightTapped: enabled
                ? (id, anchor) => taps.add((id: id, anchor: anchor))
                : null,
          ),
        ),
      );
      Future<void> pumpUntil(bool Function() ready) async {
        for (var i = 0; i < 100; i++) {
          await tester.runAsync(
            () => Future<void>.delayed(const Duration(milliseconds: 20)),
          );
          await tester.pump(const Duration(milliseconds: 50));
          if (ready()) return;
        }
        fail('Real PDF viewer did not reach the expected state');
      }

      await mount();
      await pumpUntil(() => controller.isReady);
      final overlay = find.byWidgetPredicate(
        (widget) => widget is PdfPageTextOverlay && widget.page.pageNumber == 1,
      );
      await pumpUntil(
        () =>
            overlay.evaluate().isNotEmpty &&
            tester
                .widget<PdfPageTextOverlay>(overlay)
                .selectables
                .containsKey(1),
      );
      Rect documentRect(PdfTextRange value) =>
          controller.calcRectForRectInsidePage(
            pageNumber: 1,
            rect: value.toTextRangeWithFragments(text)!.bounds,
          );
      Offset point(PdfTextRange value) =>
          controller.documentToGlobal(documentRect(value).center)!;
      final mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
      final epoch = tester.binding.clock.now();
      Duration pointerTime() => tester.binding.clock.now().difference(epoch);
      await mouse.addPointer(location: Offset.zero, timeStamp: pointerTime());
      addTearDown(() => mouse.removePointer(timeStamp: pointerTime()));
      Future<void> click(Offset position) async {
        await mouse.moveTo(position, timeStamp: pointerTime());
        await tester.pump();
        await mouse.down(position, timeStamp: pointerTime());
        await tester.pump(const Duration(milliseconds: 10));
        await mouse.up(timeStamp: pointerTime());
      }

      await click(point(alpha));
      await pumpUntil(() => taps.length == 1);
      expect(taps.single.id, 'top');
      expect(taps.single.anchor.contains(point(alpha)), isTrue);
      expect(taps.single.anchor.height, lessThan(40));
      expect(centerTaps, 0);
      expect(selectedText, isEmpty);

      final zoom = controller.currentZoom * 1.4;
      controller.value = controller.calcMatrixFor(
        documentRect(alpha).center,
        zoom: zoom,
      );
      await tester.pumpAndSettle();
      await tester.pump(kDoubleTapTimeout);
      await click(point(alpha));
      await pumpUntil(() => taps.length == 2);
      expect(taps.last.anchor.contains(point(alpha)), isTrue);
      expect(controller.currentZoom, closeTo(zoom, 0.000001));
      final top = controller.visibleRect.top;
      await tester.sendEventToBinding(
        PointerScrollEvent(
          position: point(alpha),
          scrollDelta: const Offset(0, 60),
          kind: PointerDeviceKind.mouse,
        ),
      );
      await tester.pump(kDoubleTapTimeout);
      expect(controller.visibleRect.top, greaterThan(top));
      expect(taps.length, 2);
      expect(centerTaps, 0);
      expect(controller.currentZoom, closeTo(zoom, 0.000001));
      controller.value = controller.calcMatrixFor(
        documentRect(alpha).center,
        zoom: zoom,
      );
      await tester.pumpAndSettle();
      await click(point(alpha));
      await tester.pump(const Duration(milliseconds: 70));
      await click(point(alpha));
      await tester.pump(const Duration(milliseconds: 400));
      expect(taps.length, 2);
      expect(centerTaps, 0);

      // The confirmed highlight tap still uses native selection clearing.
      await click(point(alpha));
      await pumpUntil(() => taps.length == 3 && selectedText.isEmpty);
      expect(taps.last.id, 'top');
      await tester.pump(kDoubleTapTimeout);
      await click(point(range('bravo')));
      await pumpUntil(() => centerTaps == 1);
      expect(taps.length, 3);

      // A PDF annotation wins even when saved highlight geometry overlaps it.
      await tester.pump(kDoubleTapTimeout);
      await click(point(range('Jump to final page')));
      await pumpUntil(() => controller.pageNumber == 3);
      expect(taps.length, 3);
      expect(centerTaps, 1);

      unawaited(controller.goToPage(pageNumber: 1, duration: Duration.zero));
      await pumpUntil(() => controller.pageNumber == 1);
      highlights = highlights
          .where((value) => value['highlightId'] != 'top')
          .toList();
      await mount();
      await tester.pumpAndSettle();
      await tester.pump(kDoubleTapTimeout);
      await click(point(alpha));
      await pumpUntil(() => taps.length == 4);
      expect(taps.last.id, 'under');
      enabled = false;
      await mount();
      await tester.pump(kDoubleTapTimeout);
      await click(point(alpha));
      await pumpUntil(() => centerTaps == 2);
      expect(taps.length, 4);
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 50)),
      );
    },
    skip: modulePath == null,
  );
}
