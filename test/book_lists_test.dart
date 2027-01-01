import 'dart:convert';

import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:lira/core/database/app_database.dart';
import 'package:lira/core/di/injection.dart';
import 'package:lira/core/theme/app_theme.dart';
import 'package:lira/features/books/data/repositories/books_local_repository.dart';
import 'package:lira/features/books/domain/models/book_dto.dart';
import 'package:lira/features/books/domain/providers/book_lists_provider.dart';
import 'package:lira/features/books/presentation/book_detail_screen.dart';
import 'package:lira/features/books/presentation/library_screen.dart';
import 'package:lira/features/progress/data/repositories/reading_progress_local_repository.dart';
import 'package:lira/features/settings/data/settings_provider.dart';
import 'package:lira/l10n/app_localizations.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('status derivation and auto transitions respect onHold and dropped', () {
    expect(
      effectiveBookReadingStatus(
        explicitStatus: null,
        percentage: 0,
        isManuallyRead: false,
      ),
      BookReadingStatus.unread,
    );
    expect(
      effectiveBookReadingStatus(
        explicitStatus: null,
        percentage: 25,
        isManuallyRead: false,
      ),
      BookReadingStatus.reading,
    );
    expect(
      effectiveBookReadingStatus(
        explicitStatus: null,
        percentage: 100,
        isManuallyRead: false,
      ),
      BookReadingStatus.completed,
    );
    expect(
      effectiveBookReadingStatus(
        explicitStatus: BookReadingStatus.planned,
        percentage: 0,
        isManuallyRead: false,
      ),
      BookReadingStatus.planned,
    );

    expect(
      autoTransitionBookStatus(
        currentStatus: BookReadingStatus.planned,
        percentage: 5,
      ),
      BookReadingStatus.reading,
    );
    expect(
      autoTransitionBookStatus(
        currentStatus: BookReadingStatus.reading,
        percentage: 100,
      ),
      BookReadingStatus.completed,
    );
    expect(
      autoTransitionBookStatus(
        currentStatus: BookReadingStatus.onHold,
        percentage: 100,
      ),
      isNull,
    );
    expect(
      autoTransitionBookStatus(
        currentStatus: BookReadingStatus.dropped,
        percentage: 40,
      ),
      isNull,
    );
  });

  test('statuses and collections persist, tolerate malformed data and clean up', () async {
    SharedPreferences.setMockInitialValues({
      BookStatusesNotifier.storageKey: jsonEncode({
        'b1': 'planned',
        'bad': 'unknown_status',
      }),
      BookCollectionsNotifier.storageKey: jsonEncode([
        {
          'id': 'c1',
          'name': '  Summer   Reads ',
          'bookIds': ['b1', 'b2'],
          'createdAt': '2026-12-31T00:00:00Z',
        },
        {'id': '', 'name': 'invalid'},
      ]),
    });
    final prefs = await SharedPreferences.getInstance();
    final statuses = BookStatusesNotifier(prefs);
    final collections = BookCollectionsNotifier(prefs);
    addTearDown(statuses.dispose);
    addTearDown(collections.dispose);

    expect(statuses.state, {'b1': BookReadingStatus.planned});
    expect(collections.state, hasLength(1));
    expect(collections.state.single.name, 'Summer Reads');
    expect(collections.state.single.bookIds, {'b1', 'b2'});

    await statuses.syncProgressTransition('b1', 12);
    expect(statuses.state['b1'], BookReadingStatus.reading);

    await statuses.setStatus('b1', BookReadingStatus.onHold);
    await statuses.syncProgressTransition('b1', 100);
    expect(statuses.state['b1'], BookReadingStatus.onHold);

    final created = await collections.createCollection(
      '  Psychology  ',
      initialBookId: 'b1',
    );
    expect(created.name, 'Psychology');
    expect(collections.state, hasLength(2));

    await collections.renameCollection(created.id, 'Cognitive Science');
    expect(
      collections.state.firstWhere((c) => c.id == created.id).name,
      'Cognitive Science',
    );

    await collections.removeBookFromAll('b1');
    await statuses.clearBook('b1');

    await prefs.reload();
    final reopenedStatuses = BookStatusesNotifier(prefs);
    final reopenedCollections = BookCollectionsNotifier(prefs);
    addTearDown(reopenedStatuses.dispose);
    addTearDown(reopenedCollections.dispose);
    expect(reopenedStatuses.state, isEmpty);
    expect(
      reopenedCollections.state.firstWhere((c) => c.id == 'c1').bookIds,
      {'b2'},
    );
    expect(
      reopenedCollections.state.firstWhere((c) => c.id == created.id).bookIds,
      isEmpty,
    );
  });

  testWidgets(
    'BookDetailScreen updates status/lists and LibraryScreen filters by status and list',
    (tester) async {
      SharedPreferences.setMockInitialValues({});
      sharedPrefs = await SharedPreferences.getInstance();
      final database = AppDatabase.forTesting(NativeDatabase.memory());
      final booksRepo = BooksLocalRepository(database);
      final progressRepo = ReadingProgressLocalRepository(database);
      getIt.registerSingleton<BooksLocalRepository>(booksRepo);
      getIt.registerSingleton<ReadingProgressLocalRepository>(progressRepo);
      addTearDown(() async {
        await getIt.reset();
        await database.close();
      });

      final bookA = BookDto(
        id: 'book-a',
        title: 'Thinking Fast',
        author: 'Daniel Kahneman',
        format: 'fb2',
        pageCount: 300,
        createdAt: DateTime(2026, 12, 1),
      );
      final bookB = BookDto(
        id: 'book-b',
        title: 'Deep Work',
        author: 'Cal Newport',
        format: 'epub',
        pageCount: 250,
        createdAt: DateTime(2026, 12, 2),
      );
      await booksRepo.saveBook(bookA);
      await booksRepo.saveBook(bookB);

      await tester.pumpWidget(
        ProviderScope(
          child: MaterialApp(
            locale: const Locale('ru'),
            theme: AppTheme.darkTheme,
            localizationsDelegates: AppLocalizations.localizationsDelegates,
            supportedLocales: AppLocalizations.supportedLocales,
            home: BookDetailScreen(book: bookA),
          ),
        ),
      );
      await tester.pumpAndSettle();

      final l10n = AppLocalizations.of(
        tester.element(find.byType(BookDetailScreen)),
      )!;
      expect(
        tester
            .widget<Text>(find.byKey(const ValueKey('book-detail-status-label')))
            .data,
        l10n.bookStatusUnread,
      );

      final statusFinder = find.byKey(const ValueKey('book-detail-status-label'));
      await tester.ensureVisible(statusFinder);
      await tester.pump();
      await tester.tap(statusFinder);
      await tester.pumpAndSettle();
      await tester.tap(find.widgetWithText(ChoiceChip, l10n.bookStatusPlanned));
      await tester.pumpAndSettle();

      await tester.tap(find.text(l10n.bookCreateList));
      await tester.pumpAndSettle();
      await tester.enterText(find.byType(TextField), 'Психология');
      await tester.pump();
      await tester.tap(find.widgetWithText(FilledButton, l10n.save));
      await tester.pumpAndSettle();

      Navigator.of(
        tester.element(find.widgetWithText(ChoiceChip, l10n.bookStatusPlanned)),
      ).pop();
      await tester.pumpAndSettle();

      expect(
        tester.widget<Text>(statusFinder).data,
        l10n.bookStatusPlanned,
      );
      expect(find.widgetWithText(InputChip, 'Психология'), findsOneWidget);

      await tester.pumpWidget(
        ProviderScope(
          child: MaterialApp(
            locale: const Locale('ru'),
            theme: AppTheme.darkTheme,
            localizationsDelegates: AppLocalizations.localizationsDelegates,
            supportedLocales: AppLocalizations.supportedLocales,
            home: const LibraryScreen(),
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.text('Thinking Fast'), findsWidgets);
      expect(find.text('Deep Work'), findsWidgets);

      final plannedChip = find.widgetWithText(ChoiceChip, l10n.bookStatusPlanned);
      await tester.ensureVisible(plannedChip);
      await tester.tap(plannedChip);
      await tester.pumpAndSettle();
      expect(find.text('Thinking Fast'), findsWidgets);
      expect(find.text('Deep Work'), findsNothing);

      final allChip = find.widgetWithText(ChoiceChip, l10n.libraryAllBooks);
      await tester.ensureVisible(allChip);
      await tester.tap(allChip);
      await tester.pumpAndSettle();
      final listChip = find.widgetWithText(ChoiceChip, 'Психология');
      await tester.ensureVisible(listChip);
      await tester.tap(listChip);
      await tester.pumpAndSettle();
      expect(find.text('Thinking Fast'), findsWidgets);
      expect(find.text('Deep Work'), findsNothing);

      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump(Duration.zero);
    },
  );
}
