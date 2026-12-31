import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/theme/app_tokens.dart';
import '../../../core/widgets/app_components.dart';
import '../../../l10n/app_localizations.dart';
import '../../progress/domain/providers/manual_read_status_provider.dart';
import '../../progress/domain/providers/reading_progress_provider.dart';
import '../domain/models/book_dto.dart';
import '../domain/providers/book_lists_provider.dart';
import '../domain/providers/favorite_books_provider.dart';

String bookReadingStatusLabel(BookReadingStatus status, AppLocalizations l10n) =>
    switch (status) {
      BookReadingStatus.unread => l10n.bookStatusUnread,
      BookReadingStatus.planned => l10n.bookStatusPlanned,
      BookReadingStatus.reading => l10n.bookStatusReading,
      BookReadingStatus.onHold => l10n.bookStatusOnHold,
      BookReadingStatus.completed => l10n.bookStatusCompleted,
      BookReadingStatus.dropped => l10n.bookStatusDropped,
    };

IconData bookReadingStatusIcon(BookReadingStatus status) => switch (status) {
  BookReadingStatus.unread => Icons.radio_button_unchecked,
  BookReadingStatus.planned => Icons.bookmark_outline,
  BookReadingStatus.reading => Icons.auto_stories_outlined,
  BookReadingStatus.onHold => Icons.pause_circle_outline,
  BookReadingStatus.completed => Icons.check_circle_outline,
  BookReadingStatus.dropped => Icons.cancel_outlined,
};

Color bookReadingStatusColor(BookReadingStatus status, ColorScheme colors) =>
    switch (status) {
      BookReadingStatus.unread => colors.onSurfaceVariant,
      BookReadingStatus.planned => colors.tertiary,
      BookReadingStatus.reading => colors.primary,
      BookReadingStatus.onHold => colors.onSurfaceVariant,
      BookReadingStatus.completed => colors.secondary,
      BookReadingStatus.dropped => colors.error,
    };

Future<bool> confirmBookDeletion(BuildContext context, BookDto book) async {
  final l10n = AppLocalizations.of(context)!;
  final confirmed = await showAppDialog<bool>(
    context: context,
    builder: (dialog) => AlertDialog(
      scrollable: true,
      title: Text(l10n.deleteBook),
      content: Text(l10n.bookDeleteWarning(book.title)),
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
  return confirmed == true;
}

Future<void> setBookReadMark(
  BuildContext context,
  WidgetRef ref,
  BookDto book,
  bool marked,
) async {
  try {
    final current = await ref.read(
      readingProgressControllerProvider(book.id).future,
    );
    final controller = ref.read(
      readingProgressControllerProvider(book.id).notifier,
    );
    final location = marked
        ? (book.format.toLowerCase() == 'pdf' && book.pageCount > 0
              ? book.pageCount.toString()
              : (current?.location ?? ''))
        : '';
    await controller.saveProgress(
      location: location,
      percentage: marked ? 100.0 : 0.0,
    );
    await controller.flush();
    await ref
        .read(bookStatusesProvider.notifier)
        .setStatus(
          book.id,
          marked ? BookReadingStatus.completed : BookReadingStatus.unread,
        );
  } catch (_) {
    if (!context.mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(content: Text(AppLocalizations.of(context)!.bookReadMarkError)),
    );
  }
}

Future<void> setBookReadingStatus(
  BuildContext context,
  WidgetRef ref,
  BookDto book,
  BookReadingStatus status,
) async {
  try {
    await ref.read(bookStatusesProvider.notifier).setStatus(book.id, status);
    await ref
        .read(manuallyReadBookIdsProvider.notifier)
        .setRead(book.id, status == BookReadingStatus.completed);
  } catch (_) {
    if (!context.mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(AppLocalizations.of(context)!.bookStatusSaveError),
      ),
    );
  }
}

/// Toggles [bookId] in favorites and displays a snackbar on failure.
Future<void> setBookFavorite(
  BuildContext context,
  WidgetRef ref,
  String bookId,
  bool isFavorite,
) async {
  try {
    await ref
        .read(favoriteBookIdsProvider.notifier)
        .setFavorite(bookId, isFavorite);
  } catch (_) {
    if (!context.mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(content: Text(AppLocalizations.of(context)!.bookFavoriteError)),
    );
  }
}

Future<String?> promptBookListName(
  BuildContext context, {
  required String title,
  String initialValue = '',
}) => showAppDialog<String>(
  context: context,
  builder: (_) => _BookListNameDialog(
    title: title,
    initialValue: initialValue,
  ),
);

class _BookListNameDialog extends StatefulWidget {
  const _BookListNameDialog({required this.title, required this.initialValue});

  final String title;
  final String initialValue;

  @override
  State<_BookListNameDialog> createState() => _BookListNameDialogState();
}

class _BookListNameDialogState extends State<_BookListNameDialog> {
  late final TextEditingController _controller = TextEditingController(
    text: widget.initialValue,
  );

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context)!;
    return AlertDialog(
      scrollable: true,
      title: Text(widget.title),
      content: TextField(
        controller: _controller,
        autofocus: true,
        textCapitalization: TextCapitalization.sentences,
        decoration: InputDecoration(labelText: l10n.bookCreateListHint),
        onSubmitted: (value) {
          final normalized = normalizeCollectionName(value);
          if (normalized.isNotEmpty) Navigator.pop(context, normalized);
        },
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: Text(l10n.cancel),
        ),
        ValueListenableBuilder<TextEditingValue>(
          valueListenable: _controller,
          builder: (context, value, _) {
            final normalized = normalizeCollectionName(value.text);
            return FilledButton(
              onPressed: normalized.isEmpty
                  ? null
                  : () => Navigator.pop(context, normalized),
              child: Text(l10n.save),
            );
          },
        ),
      ],
    );
  }
}

Future<void> showBookStatusAndListsSheet(
  BuildContext context,
  BookDto book,
) => showAppBottomSheet<void>(
  context: context,
  builder: (_) => _BookStatusAndListsSheet(book: book),
);

class _BookStatusAndListsSheet extends ConsumerWidget {
  const _BookStatusAndListsSheet({required this.book});

  final BookDto book;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l10n = AppLocalizations.of(context)!;
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final status = ref.watch(effectiveBookStatusProvider(book.id));
    final collections = ref.watch(bookCollectionsProvider);

    return SafeArea(
      top: false,
      child: SingleChildScrollView(
        padding: const EdgeInsets.fromLTRB(
          AppSpacing.lg,
          0,
          AppSpacing.lg,
          AppSpacing.lg,
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text(
              book.title,
              style: theme.textTheme.titleLarge,
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
            ),
            const SizedBox(height: AppSpacing.md),
            Text(l10n.bookStatusLabel, style: theme.textTheme.titleMedium),
            const SizedBox(height: AppSpacing.sm),
            Wrap(
              spacing: AppSpacing.sm,
              runSpacing: AppSpacing.sm,
              children: [
                for (final option in BookReadingStatus.values)
                  ChoiceChip(
                    avatar: Icon(
                      bookReadingStatusIcon(option),
                      size: 16,
                      color: status == option
                          ? colors.onSecondaryContainer
                          : bookReadingStatusColor(option, colors),
                    ),
                    label: Text(bookReadingStatusLabel(option, l10n)),
                    selected: status == option,
                    showCheckmark: false,
                    onSelected: (_) =>
                        setBookReadingStatus(context, ref, book, option),
                  ),
              ],
            ),
            const SizedBox(height: AppSpacing.lg),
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
                          .createCollection(name, initialBookId: book.id);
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
              for (final collection in collections)
                CheckboxListTile(
                  contentPadding: EdgeInsets.zero,
                  value: collection.bookIds.contains(book.id),
                  title: Text(collection.name),
                  secondary: const Icon(Icons.playlist_play_rounded),
                  onChanged: (_) async {
                    try {
                      await ref
                          .read(bookCollectionsProvider.notifier)
                          .toggleBook(collection.id, book.id);
                    } catch (_) {
                      if (!context.mounted) return;
                      ScaffoldMessenger.of(context).showSnackBar(
                        SnackBar(content: Text(l10n.bookListSaveError)),
                      );
                    }
                  },
                ),
          ],
        ),
      ),
    );
  }
}
