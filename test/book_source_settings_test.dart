import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:lira/features/discover/domain/discover_source.dart';
import 'package:lira/features/discover/domain/discover_sources_provider.dart';
import 'package:lira/features/search/domain/models/search_result_item.dart';
import 'package:lira/features/search/domain/providers/book_source_clients.dart';
import 'package:lira/features/search/domain/providers/download_provider.dart';
import 'package:lira/features/search/domain/providers/search_provider.dart';
import 'package:lira/features/search/domain/providers/zlibrary_mirrors_provider.dart';
import 'package:lira/features/search/presentation/book_search_results.dart';
import 'package:lira/features/search/presentation/widgets/search_book_card.dart';
import 'package:lira/features/search/presentation/zlibrary_mirrors_screen.dart';
import 'package:lira/l10n/app_localizations.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:zlibrary_api/zlibrary_api.dart';

const _searchBook = SearchResultItem(
  id: 'first',
  title: 'Short title',
  author: 'Known author',
  format: 'epub',
  size: '1 MB',
  imgUrl: '',
  source: SearchResultSource.zlibrary,
  originalObject: null,
);

void main() {
  test(
    'approved mirror edits preserve priority and survive reopening without readding removed defaults',
    () async {
      SharedPreferences.setMockInitialValues({});
      final prefs = await SharedPreferences.getInstance();
      final notifier = ZLibraryMirrorsNotifier(prefs);
      addTearDown(notifier.dispose);
      await notifier.setMirrors([
        'z-library.biz',
        'https://Z-LIB.SK/',
        'https://z-library.biz',
      ]);
      final reopened = ZLibraryMirrorsNotifier(prefs);
      addTearDown(reopened.dispose);
      expect(reopened.state, ['https://z-library.biz', 'https://z-lib.sk']);
      await reopened.setMirrors(['https://z-lib.sk']);
      final afterRemoval = ZLibraryMirrorsNotifier(prefs);
      addTearDown(afterRemoval.dispose);
      expect(afterRemoval.state, ['https://z-lib.sk']);
    },
  );

  test('unsafe mirror edits cannot replace the approved list', () async {
    SharedPreferences.setMockInitialValues({
      ZLibraryMirrorsNotifier.storageKey: ['https://z-library.biz'],
    });
    final notifier = ZLibraryMirrorsNotifier(
      await SharedPreferences.getInstance(),
    );
    addTearDown(notifier.dispose);
    for (final value in [
      'http://z-library.biz',
      'https://user:password@z-library.biz',
      'https://z-library.biz/search',
      'https://z-library.biz?token=secret',
    ]) {
      expect(() => notifier.setMirrors([value]), throwsFormatException);
      expect(notifier.state, ['https://z-library.biz']);
    }
    expect(() => notifier.setMirrors([]), throwsFormatException);
  });

  test(
    'a failed participating source retains its identity and original error',
    () async {
      final source = discoverSourceCatalog.singleWhere(
        (source) => source.id == DiscoverSourceIds.zlibrary,
      );
      final api = ZLibraryApi(
        mirrors: const ['https://z-library.test'],
        client: MockClient(
          (_) async => http.Response('Access Denied', 517),
        ),
      );
      addTearDown(api.close);
      final container = ProviderContainer(
        overrides: [
          enabledDiscoverSourcesProvider.overrideWithValue([source]),
          zLibraryApiProvider.overrideWithValue(api),
        ],
      );
      addTearDown(container.dispose);

      final result = await container.read(
        bookSearchProvider((query: 'offline', sourceId: null)).future,
      );

      expect(result.books, isEmpty);
      expect(result.failures, hasLength(1));
      expect(result.failures.single.source, same(source));
      expect(result.failures.single.error, isA<ZLibraryException>());
    },
  );

  for (final language in ['en', 'ru']) {
    for (final partial in [false, true]) {
      testWidgets(
        '$language ${partial ? 'partial' : 'global'} failure recovers the failed Z-Library source',
        (tester) async {
          SharedPreferences.setMockInitialValues({});
          final prefs = await SharedPreferences.getInstance();
          final source = discoverSourceCatalog.singleWhere(
            (source) => source.id == DiscoverSourceIds.zlibrary,
          );
          var attempts = 0;
          final container = ProviderContainer(
            overrides: [
              zLibraryMirrorPreferencesProvider.overrideWithValue(prefs),
              bookSearchProvider((query: 'books', sourceId: null)).overrideWith(
                (ref) async {
                  attempts++;
                  if (attempts > 1) return const BookSearchResult();
                  return BookSearchResult(
                    books: partial ? const [_searchBook] : const [],
                    failures: [
                      BookSearchFailure(
                        source: source,
                        error: StateError('transport fixture'),
                      ),
                    ],
                  );
                },
              ),
            ],
          );
          addTearDown(container.dispose);
          await tester.pumpWidget(
            UncontrolledProviderScope(
              container: container,
              child: MaterialApp(
                locale: Locale(language),
                localizationsDelegates: AppLocalizations.localizationsDelegates,
                supportedLocales: AppLocalizations.supportedLocales,
                home: const Scaffold(body: BookSearchResults(query: 'books')),
              ),
            ),
          );
          await tester.pumpAndSettle();
          final l10n = AppLocalizations.of(
            tester.element(find.byType(BookSearchResults)),
          )!;
          final recovery = find.widgetWithText(
            TextButton,
            l10n.zLibraryMirrors,
          );
          expect(recovery, findsOneWidget);
          expect(find.textContaining('transport fixture'), findsNothing);

          await tester.tap(recovery);
          await tester.pumpAndSettle();
          expect(find.byType(ZLibraryMirrorsScreen), findsOneWidget);
          Navigator.of(
            tester.element(find.byType(ZLibraryMirrorsScreen)),
          ).pop();
          await tester.pumpAndSettle();
          await tester.tap(find.text(l10n.searchRetry));
          await tester.pumpAndSettle();
          expect(attempts, 2);
          expect(find.byIcon(Icons.cloud_off_outlined), findsNothing);
          expect(find.byType(SearchBookCard), findsNothing);
        },
      );
    }
  }

  testWidgets(
    'scaled search captions align and downloading keeps cancellation usable',
    (tester) async {
      tester.view.physicalSize = const Size(1100, 1100);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      const other = SearchResultItem(
        id: 'second',
        title: 'A long title that wraps over two lines in the search shelf',
        author: '',
        format: 'pdf',
        size: '10 MB',
        imgUrl: '',
        source: SearchResultSource.zlibrary,
        originalObject: null,
      );
      final container = ProviderContainer(
        overrides: [
          bookSearchProvider((query: 'books', sourceId: null)).overrideWith(
            (ref) async => const BookSearchResult(books: [_searchBook, other]),
          ),
        ],
      );
      addTearDown(container.dispose);
      await tester.pumpWidget(
        UncontrolledProviderScope(
          container: container,
          child: MaterialApp(
            localizationsDelegates: AppLocalizations.localizationsDelegates,
            supportedLocales: AppLocalizations.supportedLocales,
            builder: (context, child) => MediaQuery(
              data: MediaQuery.of(
                context,
              ).copyWith(textScaler: TextScaler.linear(1.8)),
              child: child!,
            ),
            home: const Scaffold(body: BookSearchResults(query: 'books')),
          ),
        ),
      );
      await tester.pumpAndSettle();
      final l10n = AppLocalizations.of(
        tester.element(find.byType(BookSearchResults)),
      )!;
      final firstTitle = find.text(_searchBook.title).last;
      final secondTitle = find.text(other.title).last;
      expect(
        tester.getTopLeft(firstTitle).dy,
        tester.getTopLeft(secondTitle).dy,
      );
      expect(
        tester.getTopLeft(find.text(_searchBook.author).last).dy,
        tester.getTopLeft(find.text(l10n.bookAuthorUnknown).last).dy,
      );
      expect(
        tester.getTopLeft(find.text('EPUB · Z-Lib · 1 MB')).dy,
        tester.getTopLeft(find.text('PDF · Z-Lib · 10 MB')).dy,
      );
      final before = tester.getTopLeft(firstTitle);
      final downloads = container.read(downloadNotifierProvider.notifier);
      final token = downloads.startDownload(_searchBook.id);
      downloads.setProgress(_searchBook.id, 0.5);
      await tester.pumpAndSettle();
      expect(tester.getTopLeft(firstTitle), before);
      await tester.tap(find.bySemanticsLabel(l10n.cancelDownload));
      await tester.pumpAndSettle();
      expect(token.isCancelled, isTrue);
      expect(find.bySemanticsLabel(l10n.cancelDownload), findsNothing);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets('FB2 filter chip shows FB2 and FB2.ZIP search results', (
    tester,
  ) async {
    const fb2 = SearchResultItem(
      id: 'fb2-1',
      title: 'Thinking, Fast and Slow',
      author: 'Daniel Kahneman',
      format: 'fb2',
      size: '2.7 MB',
      imgUrl: '',
      source: SearchResultSource.zlibrary,
      originalObject: null,
    );
    final container = ProviderContainer(
      overrides: [
        bookSearchProvider((
          query: 'kahneman',
          sourceId: null,
        )).overrideWith((ref) async => const BookSearchResult(books: [_searchBook, fb2])),
      ],
    );
    addTearDown(container.dispose);
    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: const MaterialApp(
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          home: Scaffold(body: BookSearchResults(query: 'kahneman')),
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('Short title'), findsWidgets);
    expect(find.text('Thinking, Fast and Slow'), findsWidgets);

    await tester.tap(find.widgetWithText(ChoiceChip, 'FB2'));
    await tester.pumpAndSettle();
    expect(find.text('Short title'), findsNothing);
    expect(find.text('Thinking, Fast and Slow'), findsWidgets);
  });
}
