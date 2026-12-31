import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../../core/theme/app_tokens.dart';
import '../../../core/widgets/app_components.dart';
import '../../../l10n/app_localizations.dart';
import '../../progress/domain/models/reading_progress_dto.dart';
import '../../progress/domain/providers/manual_read_status_provider.dart';
import '../../progress/domain/providers/reading_progress_provider.dart';
import '../domain/models/book_dto.dart';
import '../domain/providers/book_lists_provider.dart';
import '../domain/providers/book_organization_provider.dart';
import '../domain/providers/books_provider.dart';
import '../domain/providers/favorite_books_provider.dart';
import '../domain/providers/library_layout_provider.dart';
import 'book_actions.dart';
import 'book_export.dart';
import 'widgets/book_card.dart';
import 'widgets/responsive_grid_delegate.dart';

class LibraryScreen extends ConsumerStatefulWidget {
  const LibraryScreen({super.key});

  @override
  ConsumerState<LibraryScreen> createState() => _LibraryScreenState();
}

enum _Shelf {
  all,
  favorites,
  reading,
  planned,
  unread,
  onHold,
  finished,
  dropped,
}

enum _BookAction {
  statusAndLists,
  exportFile,
  copyFile,
  toggleFavorite,
  toggleReadMark,
  delete,
}

typedef _Label = ({bool genre, String key});

class _LibraryScreenState extends ConsumerState<LibraryScreen> {
  final _searchController = TextEditingController();
  String _query = '';
  _Shelf _shelf = _Shelf.all;
  String? _collectionId;
  String? _format;
  _Label? _label;

  @override
  void dispose() {
    _searchController.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context)!;
    final colors = Theme.of(context).colorScheme;
    final books = ref.watch(booksControllerProvider);
    final progress = ref.watch(libraryReadingProgressProvider);
    final favorites = ref.watch(favoriteBookIdsProvider);
    final organizations = ref.watch(bookOrganizationsProvider);
    final statuses = ref.watch(bookStatusesProvider);
    final manualReads = ref.watch(manuallyReadBookIdsProvider);
    final collections = ref.watch(bookCollectionsProvider);
    final sort = ref.watch(librarySortProvider);
    final listView = ref.watch(libraryListViewProvider);
    final columns = ref.watch(libraryColumnsProvider);
    final media = MediaQuery.of(context);
    final isPhone =
        (defaultTargetPlatform == TargetPlatform.android ||
            defaultTargetPlatform == TargetPlatform.iOS) &&
        media.size.shortestSide < 600;
    final wide = media.size.width >= AppLayout.desktopBreakpoint;
    final gutter = AppLayout.pageGutter(context);

    Widget initialControls() =>
        _controls(context, l10n, sort, gutter: gutter, wide: wide);

    return Scaffold(
      body: SafeArea(
        bottom: false,
        child: Center(
          child: ConstrainedBox(
            constraints: const BoxConstraints(
              maxWidth: AppLayout.contentMaxWidth,
            ),
            child: CustomScrollView(
              slivers: [
                SliverToBoxAdapter(
                  child: AppPageHeader(
                    title: l10n.library,
                    keepActionsInline: media.textScaler.scale(28) <= 45,
                    actions: [
                      _layoutAction(l10n, isPhone, columns, listView),
                      IconButton.filled(
                        tooltip: l10n.importBook,
                        style: IconButton.styleFrom(
                          backgroundColor: colors.primary,
                          foregroundColor: colors.onPrimary,
                        ),
                        icon: const Icon(Icons.add),
                        onPressed: () => _importBook(context),
                      ),
                    ],
                  ),
                ),
                ...books.when(
                  data: (items) => _shelfSlivers(
                    context,
                    l10n,
                    items,
                    organizations,
                    statuses,
                    manualReads,
                    collections,
                    progress,
                    favorites,
                    sort,
                    gutter: gutter,
                    wide: wide,
                    columns: isPhone ? columns : null,
                    listView: listView,
                  ),
                  loading: () => [
                    initialControls(),
                    _stateSliver(
                      const Padding(
                        padding: EdgeInsets.all(AppSpacing.compact),
                        child: CircularProgressIndicator(),
                      ),
                    ),
                  ],
                  error: (error, _) => [
                    initialControls(),
                    _stateSliver(
                      AppEmptyState(
                        icon: Icons.error_outline,
                        iconColor: colors.error,
                        title: l10n.errorLoadingBook,
                        description: '$error',
                      ),
                    ),
                  ],
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Widget _layoutAction(
    AppLocalizations l10n,
    bool isPhone,
    int columns,
    bool listView,
  ) {
    final view = ref.read(libraryListViewProvider.notifier);
    final icon = listView
        ? Icons.view_list_outlined
        : columns == 3 && isPhone
        ? Icons.view_module_outlined
        : Icons.grid_view_outlined;
    if (!isPhone) {
      return IconButton(
        tooltip: listView ? l10n.libraryGridView : l10n.libraryListView,
        icon: Icon(
          listView ? Icons.grid_view_outlined : Icons.view_list_outlined,
        ),
        onPressed: () => view.setListView(!listView),
      );
    }
    return PopupMenuButton<int>(
      tooltip: l10n.libraryLayout,
      initialValue: listView ? 0 : columns,
      icon: Icon(icon),
      onSelected: (value) async {
        final density = ref.read(libraryColumnsProvider.notifier);
        if (value != 0) await density.setColumns(value);
        await view.setListView(value == 0);
      },
      itemBuilder: (_) => [
        CheckedPopupMenuItem(
          value: 2,
          checked: !listView && columns == 2,
          child: Text(l10n.libraryTwoBooksPerRow),
        ),
        CheckedPopupMenuItem(
          value: 3,
          checked: !listView && columns == 3,
          child: Text(l10n.libraryThreeBooksPerRow),
        ),
        CheckedPopupMenuItem(
          value: 0,
          checked: listView,
          child: Text(l10n.libraryListView),
        ),
      ],
    );
  }

  Future<void> _importBook(BuildContext context) async {
    try {
      await ref.read(booksControllerProvider.notifier).importBook();
    } catch (error) {
      if (!context.mounted) return;
      final colors = Theme.of(context).colorScheme;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text('$error', style: TextStyle(color: colors.onError)),
          backgroundColor: colors.error,
        ),
      );
    }
  }

  List<Widget> _shelfSlivers(
    BuildContext context,
    AppLocalizations l10n,
    List<BookDto> books,
    Map<String, BookOrganization> organizations,
    Map<String, BookReadingStatus> statuses,
    Set<String> manualReads,
    List<BookCollection> collections,
    AsyncValue<Map<String, ReadingProgressDto>> progress,
    Set<String> favorites,
    LibrarySort sort, {
    required double gutter,
    required bool wide,
    required int? columns,
    required bool listView,
  }) {
    if (books.isEmpty) {
      return [
        _controls(
          context,
          l10n,
          sort,
          gutter: gutter,
          wide: wide,
          collections: collections,
        ),
        _stateSliver(
          AppEmptyState(
            icon: Icons.local_library_outlined,
            title: l10n.noBooks,
            description: l10n.noBooksHint,
          ),
        ),
      ];
    }
    final formats = <String>{
      for (final book in books)
        if (book.format.trim().isNotEmpty) book.format.trim().toLowerCase(),
    }.toList()..sort();
    final activeFormat = formats.contains(_format) ? _format : null;
    final activeCollection = collections
        .where((c) => c.id == _collectionId)
        .firstOrNull;
    final labels = <_Label, String>{};
    for (final book in books) {
      final organization = organizations[book.id];
      if (organization == null) continue;
      for (final value in organization.genres) {
        labels.putIfAbsent((
          genre: true,
          key: value.toLowerCase(),
        ), () => value);
      }
      for (final value in organization.tags) {
        labels.putIfAbsent((
          genre: false,
          key: value.toLowerCase(),
        ), () => value);
      }
    }
    final activeLabel = labels.containsKey(_label) ? _label : null;
    final savedProgress = progress.valueOrNull;
    final needsProgress =
        (_shelf != _Shelf.all && _shelf != _Shelf.favorites) ||
        sort == LibrarySort.recent ||
        sort == LibrarySort.progress;
    final List<BookDto>? visible = needsProgress && savedProgress == null
        ? null
        : _visibleBooks(
            books,
            organizations,
            statuses,
            manualReads,
            activeCollection,
            savedProgress ?? const {},
            favorites,
            activeFormat,
            activeLabel,
            sort,
          );
    final emptyFavorites =
        _shelf == _Shelf.favorites &&
        _query.isEmpty &&
        activeCollection == null &&
        activeFormat == null &&
        activeLabel == null;

    return [
      _controls(
        context,
        l10n,
        sort,
        gutter: gutter,
        wide: wide,
        formats: formats,
        activeFormat: activeFormat,
        collections: collections,
        activeCollection: activeCollection,
        labels: labels,
        activeLabel: activeLabel,
        bookCount: visible?.length,
      ),
      if (visible == null)
        _stateSliver(
          progress.hasError
              ? AppEmptyState(
                  icon: Icons.error_outline,
                  title: l10n.errorLoadingProgress,
                )
              : const CircularProgressIndicator(),
        )
      else if (visible.isEmpty)
        _stateSliver(
          Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              AppEmptyState(
                icon: emptyFavorites
                    ? Icons.favorite_border
                    : Icons.search_off_rounded,
                title: _query.isNotEmpty
                    ? l10n.searchNoResults
                    : emptyFavorites
                    ? l10n.libraryNoFavorites
                    : l10n.libraryNoMatchingBooks,
              ),
              TextButton(
                onPressed: _clearFilters,
                child: Text(
                  emptyFavorites
                      ? l10n.libraryAllBooks
                      : l10n.libraryClearFilters,
                ),
              ),
            ],
          ),
        )
      else
        _bookSliver(
          context,
          visible,
          savedProgress ?? const {},
          favorites,
          gutter,
          wide,
          columns,
          listView,
        ),
    ];
  }

  Widget _controls(
    BuildContext context,
    AppLocalizations l10n,
    LibrarySort sort, {
    required double gutter,
    required bool wide,
    List<String> formats = const [],
    String? activeFormat,
    List<BookCollection> collections = const [],
    BookCollection? activeCollection,
    Map<_Label, String> labels = const {},
    _Label? activeLabel,
    int? bookCount,
  }) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final hasFilter =
        activeFormat != null || activeLabel != null || activeCollection != null;
    final search = Row(
      spacing: AppSpacing.sm,
      children: [
        Expanded(
          child: AppSearchField(
            controller: _searchController,
            hintText: l10n.searchLibrary,
            onChanged: (value) => setState(() => _query = _fold(value.trim())),
          ),
        ),
        IconButton(
          tooltip: l10n.librarySortAndFilters,
          onPressed: () =>
              _showSortAndFilters(context, l10n, sort, formats, labels),
          icon: Icon(
            Icons.filter_alt_outlined,
            color: hasFilter ? colors.primary : null,
          ),
        ),
      ],
    );
    final shelfOptions = [
      for (final shelf in _Shelf.values)
        ChoiceChip(
          label: Text(_shelfTitle(shelf, l10n)),
          selected: _shelf == shelf,
          showCheckmark: false,
          labelPadding: const EdgeInsets.symmetric(horizontal: AppSpacing.xs),
          onSelected: (_) => setState(() => _shelf = shelf),
        ),
      for (final collection in collections)
        ChoiceChip(
          avatar: const Icon(Icons.playlist_play_rounded, size: 16),
          label: Text(collection.name),
          selected: activeCollection?.id == collection.id,
          showCheckmark: false,
          labelPadding: const EdgeInsets.symmetric(horizontal: AppSpacing.xs),
          onSelected: (selected) => setState(() {
            _collectionId = selected ? collection.id : null;
          }),
        ),
    ];
    final filterChips = [
      if (activeCollection != null)
        InputChip(
          avatar: const Icon(Icons.playlist_play_rounded, size: 16),
          backgroundColor: colors.secondaryContainer,
          deleteButtonTooltipMessage: l10n.libraryClearListFilter,
          label: Text(
            activeCollection.name,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
          ),
          onDeleted: () => setState(() => _collectionId = null),
        ),
      if (activeFormat != null)
        InputChip(
          avatar: const Icon(Icons.description_outlined, size: 16),
          backgroundColor: colors.secondaryContainer,
          deleteButtonTooltipMessage: l10n.libraryClearFormatFilter,
          label: Text(activeFormat.toUpperCase()),
          onDeleted: () => setState(() => _format = null),
        ),
      if (activeLabel != null)
        InputChip(
          avatar: Icon(
            activeLabel.genre ? Icons.bookmark_border : Icons.label_outline,
            size: 16,
          ),
          backgroundColor: colors.secondaryContainer,
          deleteButtonTooltipMessage: l10n.libraryClearLabelFilter,
          label: Text(
            labels[activeLabel]!,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
          ),
          onDeleted: () => setState(() => _label = null),
        ),
    ];
    final Widget content;
    if (wide) {
      final shelves = Wrap(
        spacing: AppSpacing.xs,
        runSpacing: AppSpacing.xs,
        crossAxisAlignment: WrapCrossAlignment.center,
        children: [...shelfOptions, ...filterChips],
      );
      content = AppSurface(
        color: colors.surface,
        radius: AppRadius.md,
        padding: const EdgeInsets.all(AppSpacing.compact),
        child: LayoutBuilder(
          builder: (context, constraints) {
            final inline =
                constraints.maxWidth >=
                MediaQuery.textScalerOf(context).scale(800);
            if (!inline) {
              return Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                spacing: AppSpacing.xs,
                children: [search, shelves],
              );
            }
            return Row(
              spacing: AppSpacing.md,
              children: [
                SizedBox(width: constraints.maxWidth * 0.38, child: search),
                Expanded(child: shelves),
                if (bookCount != null)
                  Text(
                    l10n.libraryBookCount(bookCount),
                    style: theme.textTheme.bodySmall,
                  ),
              ],
            );
          },
        ),
      );
    } else {
      content = Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        spacing: AppSpacing.sm,
        children: [
          search,
          SingleChildScrollView(
            scrollDirection: Axis.horizontal,
            child: Row(spacing: AppSpacing.xs, children: shelfOptions),
          ),
          if (filterChips.isNotEmpty)
            Wrap(
              spacing: AppSpacing.xs,
              runSpacing: AppSpacing.xs,
              children: filterChips,
            ),
        ],
      );
    }
    return SliverToBoxAdapter(
      child: Padding(
        padding: EdgeInsets.fromLTRB(gutter, 0, gutter, AppSpacing.md),
        child: content,
      ),
    );
  }

  Future<void> _showSortAndFilters(
    BuildContext context,
    AppLocalizations l10n,
    LibrarySort sort,
    List<String> formats,
    Map<_Label, String> labels,
  ) {
    final ordered = labels.entries.toList()
      ..sort((a, b) => _fold(a.value).compareTo(_fold(b.value)));
    return showAppBottomSheet<void>(
      context: context,
      builder: (sheet) {
        final text = Theme.of(sheet).textTheme;
        return SafeArea(
          top: false,
          child: SingleChildScrollView(
            padding: const EdgeInsets.fromLTRB(
              AppSpacing.lg,
              AppSpacing.md,
              AppSpacing.lg,
              AppSpacing.lg,
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Semantics(
                  header: true,
                  child: Text(
                    l10n.librarySortAndFilters,
                    style: text.titleLarge,
                  ),
                ),
                const SizedBox(height: AppSpacing.md),
                Text(l10n.librarySortBy, style: text.titleMedium),
                const SizedBox(height: AppSpacing.xs),
                Wrap(
                  spacing: AppSpacing.sm,
                  runSpacing: AppSpacing.xs,
                  children: [
                    for (final option in LibrarySort.values)
                      ChoiceChip(
                        label: Text(_sortTitle(option, l10n)),
                        selected: option == sort,
                        onSelected: (_) {
                          Navigator.pop(sheet);
                          ref
                              .read(librarySortProvider.notifier)
                              .setSort(option);
                        },
                      ),
                  ],
                ),
                if (formats.isNotEmpty) ...[
                  const SizedBox(height: AppSpacing.md),
                  Text(l10n.libraryFormat, style: text.titleMedium),
                  const SizedBox(height: AppSpacing.xs),
                  Wrap(
                    spacing: AppSpacing.sm,
                    runSpacing: AppSpacing.xs,
                    children: [
                      for (final format in formats)
                        ChoiceChip(
                          label: Text(format.toUpperCase()),
                          selected: format == _format,
                          onSelected: (selected) {
                            setState(() {
                              _format = selected ? format : null;
                            });
                            Navigator.pop(sheet);
                          },
                        ),
                    ],
                  ),
                ],
                const SizedBox(height: AppSpacing.md),
                _ListsFilterSection(
                  selectedCollectionId: _collectionId,
                  onSelectCollection: (id) {
                    setState(() => _collectionId = id);
                    Navigator.pop(sheet);
                  },
                ),
                const SizedBox(height: AppSpacing.md),
                if (ordered.isEmpty) ...[
                  Text(l10n.libraryLabels, style: text.titleMedium),
                  const SizedBox(height: AppSpacing.sm),
                  Text(l10n.bookLabelsEmpty),
                ],
                for (final genre in [true, false])
                  if (ordered.any((entry) => entry.key.genre == genre)) ...[
                    const SizedBox(height: AppSpacing.compact),
                    Text(
                      genre ? l10n.bookGenres : l10n.bookTags,
                      style: text.titleSmall,
                    ),
                    const SizedBox(height: AppSpacing.xs),
                    Wrap(
                      spacing: AppSpacing.sm,
                      runSpacing: AppSpacing.xs,
                      children: [
                        for (final entry in ordered)
                          if (entry.key.genre == genre)
                            ChoiceChip(
                              label: Text(entry.value),
                              selected: entry.key == _label,
                              onSelected: (selected) {
                                setState(() {
                                  _label = selected ? entry.key : null;
                                });
                                Navigator.pop(sheet);
                              },
                            ),
                      ],
                    ),
                  ],
              ],
            ),
          ),
        );
      },
    );
  }

  Future<void> _showBookActions(BuildContext cardContext, BookDto book) async {
    final l10n = AppLocalizations.of(context)!;
    final exportLabel = bookExportActionLabel(context);
    final progress = ref
        .read(libraryReadingProgressProvider)
        .valueOrNull?[book.id];
    final status = effectiveBookReadingStatus(
      explicitStatus: ref.read(bookStatusesProvider)[book.id],
      percentage: progress?.percentage ?? 0,
      isManuallyRead: ref.read(isBookManuallyReadProvider(book.id)),
    );
    final isRead = status == BookReadingStatus.completed;
    final isFavorite = ref.read(isBookFavoriteProvider(book.id));
    final markLabel = isRead ? l10n.bookUnmarkRead : l10n.bookMarkRead;
    final favoriteLabel = isFavorite
        ? l10n.bookRemoveFavorite
        : l10n.bookAddFavorite;
    final anchor = cardContext.findRenderObject();
    final origin = anchor is RenderBox && anchor.hasSize
        ? anchor.localToGlobal(Offset.zero) & anchor.size
        : null;
    final action = await showAppBottomSheet<_BookAction>(
      context: context,
      builder: (sheet) => SafeArea(
        top: false,
        child: SingleChildScrollView(
          padding: const EdgeInsets.fromLTRB(
            AppSpacing.md,
            0,
            AppSpacing.md,
            AppSpacing.md,
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Padding(
                padding: const EdgeInsets.all(AppSpacing.md),
                child: Text(
                  book.title,
                  style: Theme.of(sheet).textTheme.titleLarge,
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                ),
              ),
              ListTile(
                leading: const Icon(Icons.playlist_add_outlined),
                title: Text(l10n.bookStatusAndLists),
                onTap: () => Navigator.pop(sheet, _BookAction.statusAndLists),
              ),
              ListTile(
                leading: const Icon(Icons.ios_share_outlined),
                title: Text(exportLabel),
                onTap: () => Navigator.pop(sheet, _BookAction.exportFile),
              ),
              if (bookFileClipboardAvailable)
                ListTile(
                  leading: const Icon(Icons.copy_outlined),
                  title: Text(l10n.bookCopyFile),
                  onTap: () => Navigator.pop(sheet, _BookAction.copyFile),
                ),
              ListTile(
                leading: Icon(
                  isFavorite ? Icons.favorite : Icons.favorite_border,
                ),
                title: Text(favoriteLabel),
                onTap: () => Navigator.pop(sheet, _BookAction.toggleFavorite),
              ),
              ListTile(
                leading: Icon(
                  isRead ? Icons.remove_done : Icons.check_circle_outline,
                ),
                title: Text(markLabel),
                onTap: () => Navigator.pop(sheet, _BookAction.toggleReadMark),
              ),
              ListTile(
                leading: const Icon(Icons.delete_outline),
                title: Text(l10n.deleteBook),
                textColor: Theme.of(sheet).colorScheme.error,
                iconColor: Theme.of(sheet).colorScheme.error,
                onTap: () => Navigator.pop(sheet, _BookAction.delete),
              ),
            ],
          ),
        ),
      ),
    );
    if (!mounted) return;
    switch (action) {
      case _BookAction.statusAndLists:
        await showBookStatusAndListsSheet(context, book);
      case _BookAction.exportFile:
        await exportBook(context, book, shareOrigin: origin);
      case _BookAction.copyFile:
        await copyBookToClipboard(context, book);
      case _BookAction.toggleFavorite:
        await setBookFavorite(context, ref, book.id, !isFavorite);
      case _BookAction.toggleReadMark:
        await setBookReadMark(context, ref, book, !isRead);
      case _BookAction.delete:
        if (!await confirmBookDeletion(context, book) || !mounted) return;
        try {
          await ref.read(booksControllerProvider.notifier).removeBook(book.id);
        } catch (_) {
          if (!mounted) return;
          ScaffoldMessenger.of(
            context,
          ).showSnackBar(SnackBar(content: Text(l10n.bookDeleteError)));
        }
      case null:
        break;
    }
  }

  List<BookDto> _visibleBooks(
    List<BookDto> books,
    Map<String, BookOrganization> organizations,
    Map<String, BookReadingStatus> statuses,
    Set<String> manualReads,
    BookCollection? activeCollection,
    Map<String, ReadingProgressDto> progress,
    Set<String> favorites,
    String? format,
    _Label? label,
    LibrarySort sort,
  ) {
    final visible = <BookDto>[];
    for (final book in books) {
      final percentage = progress[book.id]?.percentage ?? 0;
      final status = effectiveBookReadingStatus(
        explicitStatus: statuses[book.id],
        percentage: percentage,
        isManuallyRead: manualReads.contains(book.id),
      );
      if (!switch (_shelf) {
        _Shelf.all => true,
        _Shelf.favorites => favorites.contains(book.id),
        _Shelf.reading => status == BookReadingStatus.reading,
        _Shelf.planned => status == BookReadingStatus.planned,
        _Shelf.unread => status == BookReadingStatus.unread,
        _Shelf.onHold => status == BookReadingStatus.onHold,
        _Shelf.finished => status == BookReadingStatus.completed,
        _Shelf.dropped => status == BookReadingStatus.dropped,
      })
        continue;
      if (activeCollection != null &&
          !activeCollection.bookIds.contains(book.id)) {
        continue;
      }
      if (format != null && book.format.trim().toLowerCase() != format) {
        continue;
      }
      final organization = organizations[book.id];
      if (label != null && !_hasLabel(organization, label)) continue;
      if (_query.isNotEmpty &&
          !_fold(book.title).contains(_query) &&
          !_fold(book.author).contains(_query) &&
          !(organization?.genres.any(
                (value) => _fold(value).contains(_query),
              ) ??
              false) &&
          !(organization?.tags.any((value) => _fold(value).contains(_query)) ??
              false)) {
        continue;
      }
      visible.add(book);
    }
    final names = switch (sort) {
      LibrarySort.title => {
        for (final book in visible) book.id: _fold(book.title),
      },
      LibrarySort.author => {
        for (final book in visible) book.id: _authorSortKey(book.author),
      },
      _ => const <String, String>{},
    };
    visible.sort((a, b) {
      final primary = switch (sort) {
        LibrarySort.added => 0,
        LibrarySort.recent => _latestFirst(
          progress[a.id]?.updatedAt,
          progress[b.id]?.updatedAt,
        ),
        LibrarySort.progress => (progress[b.id]?.percentage ?? -1).compareTo(
          progress[a.id]?.percentage ?? -1,
        ),
        LibrarySort.title ||
        LibrarySort.author => _nameOrder(names[a.id]!, names[b.id]!),
      };
      if (primary != 0) return primary;
      final added = b.createdAt.compareTo(a.createdAt);
      return added != 0 ? added : a.id.compareTo(b.id);
    });
    return visible;
  }

  Widget _bookSliver(
    BuildContext context,
    List<BookDto> books,
    Map<String, ReadingProgressDto> progress,
    Set<String> favorites,
    double gutter,
    bool wide,
    int? columns,
    bool listView,
  ) {
    final indices = <String, int>{
      for (var i = 0; i < books.length; i++) books[i].id: i,
    };
    final delegate = SliverChildBuilderDelegate(
      (context, index) {
        final book = books[index];
        final saved = progress[book.id];
        return BookCard(
          key: ValueKey(book.id),
          book: book,
          compact: listView,
          readingPercentage: saved?.percentage,
          readingLocation: saved?.location,
          isFavorite: favorites.contains(book.id),
          onTap: () => context.push('/book-detail', extra: book),
          onLongPress: (cardContext) => _showBookActions(cardContext, book),
        );
      },
      childCount: books.length,
      findChildIndexCallback: (key) => indices[(key as ValueKey<String>).value],
    );
    const extraHit = 2 * BookCard.hitInset;
    Widget sliver;
    if (listView) {
      sliver = SliverList(delegate: delegate);
    } else {
      final metadataExtent =
          BookCard.metadataExtent(context) +
          extraHit -
          extraHit / BookCard.coverAspectRatio;
      sliver = SliverGrid(
        gridDelegate: ResponsiveGridDelegate(
          crossAxisCount: columns,
          minCrossAxisExtent:
              (wide
                  ? AppLayout.bookCardMinWidthDesktop
                  : AppLayout.bookCardMinWidth) +
              extraHit,
          maxCrossAxisExtent: AppLayout.bookCardMaxWidth + extraHit,
          crossAxisSpacing: (wide ? AppSpacing.lg : AppSpacing.md) - extraHit,
          mainAxisSpacing: (wide ? AppSpacing.xl : AppSpacing.lg) - extraHit,
          childAspectRatio: BookCard.coverAspectRatio,
          mainAxisExtraExtentForWidth: (_) => metadataExtent,
        ),
        delegate: delegate,
      );
    }
    Widget inset(double horizontal) => SliverPadding(
      padding: EdgeInsets.fromLTRB(horizontal, 0, horizontal, AppSpacing.xl),
      sliver: sliver,
    );

    final minInset = gutter - BookCard.hitInset;
    if (wide && listView) {
      return SliverLayoutBuilder(
        builder: (context, constraints) {
          final centeredInset =
              (constraints.crossAxisExtent - AppLayout.formMaxWidth) / 2;
          return inset(centeredInset > minInset ? centeredInset : minInset);
        },
      );
    }
    return inset(minInset);
  }

  void _clearFilters() {
    _searchController.clear();
    setState(() {
      _query = '';
      _shelf = _Shelf.all;
      _collectionId = null;
      _format = null;
      _label = null;
    });
  }

  Widget _stateSliver(Widget child) => SliverFillRemaining(
    hasScrollBody: false,
    child: Center(child: AppStateTransition(child: child)),
  );
}

String _fold(String value) => value.toLowerCase().replaceAll('ё', 'е');

String _authorSortKey(String author) {
  final name = author.trim();
  return name == 'Unknown Author' ? '' : _fold(name);
}

bool _hasLabel(BookOrganization? organization, _Label label) =>
    (label.genre ? organization?.genres : organization?.tags)?.any(
      (value) => value.toLowerCase() == label.key,
    ) ??
    false;

int _latestFirst(DateTime? a, DateTime? b) => a == null
    ? (b == null ? 0 : 1)
    : b == null
    ? -1
    : b.compareTo(a);

int _nameOrder(String a, String b) => a.isEmpty
    ? (b.isEmpty ? 0 : 1)
    : b.isEmpty
    ? -1
    : a.compareTo(b);

String _shelfTitle(_Shelf shelf, AppLocalizations l10n) => switch (shelf) {
  _Shelf.all => l10n.libraryAllBooks,
  _Shelf.favorites => l10n.libraryFavorites,
  _Shelf.reading => l10n.libraryInProgress,
  _Shelf.planned => l10n.bookStatusPlanned,
  _Shelf.unread => l10n.libraryUnread,
  _Shelf.onHold => l10n.bookStatusOnHold,
  _Shelf.finished => l10n.libraryFinished,
  _Shelf.dropped => l10n.bookStatusDropped,
};

String _sortTitle(LibrarySort sort, AppLocalizations l10n) => switch (sort) {
  LibrarySort.added => l10n.librarySortAdded,
  LibrarySort.recent => l10n.librarySortRecent,
  LibrarySort.progress => l10n.librarySortProgress,
  LibrarySort.title => l10n.librarySortTitle,
  LibrarySort.author => l10n.librarySortAuthor,
};

class _ListsFilterSection extends ConsumerWidget {
  const _ListsFilterSection({
    required this.selectedCollectionId,
    required this.onSelectCollection,
  });

  final String? selectedCollectionId;
  final ValueChanged<String?> onSelectCollection;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l10n = AppLocalizations.of(context)!;
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final collections = ref.watch(bookCollectionsProvider);

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Row(
          children: [
            Expanded(
              child: Text(
                l10n.bookListsTitle,
                style: theme.textTheme.titleMedium,
              ),
            ),
            TextButton.icon(
              onPressed: () async {
                final name = await promptBookListName(
                  context,
                  title: l10n.bookCreateList,
                );
                if (name == null || !context.mounted) return;
                try {
                  await ref
                      .read(bookCollectionsProvider.notifier)
                      .createCollection(name);
                } catch (_) {
                  if (!context.mounted) return;
                  ScaffoldMessenger.of(context).showSnackBar(
                    SnackBar(content: Text(l10n.bookListSaveError)),
                  );
                }
              },
              icon: const Icon(Icons.add, size: 18),
              label: Text(l10n.bookCreateList),
            ),
          ],
        ),
        const SizedBox(height: AppSpacing.xs),
        if (collections.isEmpty)
          Text(
            l10n.bookListsEmpty,
            style: theme.textTheme.bodySmall?.copyWith(
              color: colors.onSurfaceVariant,
            ),
          )
        else
          Wrap(
            spacing: AppSpacing.sm,
            runSpacing: AppSpacing.xs,
            children: [
              for (final collection in collections)
                InputChip(
                  avatar: const Icon(Icons.playlist_play_rounded, size: 16),
                  label: Text('${collection.name} (${collection.bookIds.length})'),
                  selected: collection.id == selectedCollectionId,
                  onPressed: () => onSelectCollection(
                    collection.id == selectedCollectionId ? null : collection.id,
                  ),
                  deleteIcon: const Icon(Icons.more_horiz, size: 16),
                  onDeleted: () => _manageCollection(context, ref, collection),
                ),
            ],
          ),
      ],
    );
  }

  Future<void> _manageCollection(
    BuildContext context,
    WidgetRef ref,
    BookCollection collection,
  ) async {
    final l10n = AppLocalizations.of(context)!;
    final action = await showAppDialog<String>(
      context: context,
      builder: (dialog) => SimpleDialog(
        title: Text(collection.name),
        children: [
          SimpleDialogOption(
            onPressed: () => Navigator.pop(dialog, 'rename'),
            child: ListTile(
              contentPadding: EdgeInsets.zero,
              leading: const Icon(Icons.edit_outlined),
              title: Text(l10n.bookListRename),
            ),
          ),
          SimpleDialogOption(
            onPressed: () => Navigator.pop(dialog, 'delete'),
            child: ListTile(
              contentPadding: EdgeInsets.zero,
              leading: Icon(
                Icons.delete_outline,
                color: Theme.of(dialog).colorScheme.error,
              ),
              title: Text(
                l10n.bookListDelete,
                style: TextStyle(color: Theme.of(dialog).colorScheme.error),
              ),
            ),
          ),
        ],
      ),
    );
    if (!context.mounted || action == null) return;
    if (action == 'rename') {
      final renamed = await promptBookListName(
        context,
        title: l10n.bookListRename,
        initialValue: collection.name,
      );
      if (renamed == null || !context.mounted) return;
      try {
        await ref
            .read(bookCollectionsProvider.notifier)
            .renameCollection(collection.id, renamed);
      } on FormatException {
        if (!context.mounted) return;
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text(l10n.bookListNameExists)),
        );
      } catch (_) {
        if (!context.mounted) return;
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text(l10n.bookListSaveError)),
        );
      }
    } else if (action == 'delete') {
      final confirmed = await showAppDialog<bool>(
        context: context,
        builder: (dialog) => AlertDialog(
          scrollable: true,
          title: Text(l10n.bookListDelete),
          content: Text(l10n.bookListDeleteConfirm(collection.name)),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(dialog, false),
              child: Text(l10n.cancel),
            ),
            TextButton(
              style: TextButton.styleFrom(
                foregroundColor: Theme.of(dialog).colorScheme.error,
              ),
              onPressed: () => Navigator.pop(dialog, true),
              child: Text(l10n.delete),
            ),
          ],
        ),
      );
      if (confirmed == true && context.mounted) {
        if (selectedCollectionId == collection.id) {
          onSelectCollection(null);
        }
        await ref
            .read(bookCollectionsProvider.notifier)
            .deleteCollection(collection.id);
      }
    }
  }
}
