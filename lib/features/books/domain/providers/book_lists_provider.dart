import 'dart:convert';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:uuid/uuid.dart';

import '../../../progress/domain/providers/manual_read_status_provider.dart';
import '../../../progress/domain/providers/reading_progress_provider.dart';
import '../../../settings/data/settings_provider.dart' show sharedPrefs;

enum BookReadingStatus {
  unread('unread'),
  planned('planned'),
  reading('reading'),
  onHold('on_hold'),
  completed('completed'),
  dropped('dropped');

  const BookReadingStatus(this.storageValue);

  final String storageValue;

  static BookReadingStatus? tryParse(Object? raw) {
    if (raw is! String) return null;
    for (final value in values) {
      if (value.storageValue == raw) return value;
    }
    return null;
  }
}

/// Computes the displayed reading status from an explicit shelf status, saved
/// progress percentage, and the legacy manual completion marker.
BookReadingStatus effectiveBookReadingStatus({
  required BookReadingStatus? explicitStatus,
  required double percentage,
  required bool isManuallyRead,
}) {
  if (explicitStatus != null) return explicitStatus;
  if (isManuallyRead || percentage >= 100) return BookReadingStatus.completed;
  if (percentage > 0) return BookReadingStatus.reading;
  return BookReadingStatus.unread;
}

/// Computes the automatic status transition caused by opening/reading a book.
/// Never overwrites `onHold` or `dropped`.
BookReadingStatus? autoTransitionBookStatus({
  required BookReadingStatus? currentStatus,
  required double percentage,
}) {
  if (currentStatus == BookReadingStatus.onHold ||
      currentStatus == BookReadingStatus.dropped) {
    return null;
  }
  if (percentage >= 100) {
    return currentStatus == BookReadingStatus.completed
        ? null
        : BookReadingStatus.completed;
  }
  if (percentage > 0 &&
      (currentStatus == null ||
          currentStatus == BookReadingStatus.unread ||
          currentStatus == BookReadingStatus.planned)) {
    return BookReadingStatus.reading;
  }
  return null;
}

class BookCollection {
  BookCollection({
    required this.id,
    required this.name,
    required Iterable<String> bookIds,
    required this.createdAt,
  }) : bookIds = Set.unmodifiable(bookIds);

  final String id;
  final String name;
  final Set<String> bookIds;
  final DateTime createdAt;

  BookCollection copyWith({String? name, Iterable<String>? bookIds}) =>
      BookCollection(
        id: id,
        name: name ?? this.name,
        bookIds: bookIds ?? this.bookIds,
        createdAt: createdAt,
      );

  Map<String, dynamic> toJson() => {
    'id': id,
    'name': name,
    'bookIds': bookIds.toList(),
    'createdAt': createdAt.toUtc().toIso8601String(),
  };

  static BookCollection? tryFromJson(Object? raw) {
    if (raw is! Map) return null;
    final id = raw['id'];
    final name = raw['name'];
    if (id is! String || id.isEmpty || name is! String) return null;
    final normalizedName = normalizeCollectionName(name);
    if (normalizedName.isEmpty) return null;
    final rawBooks = raw['bookIds'];
    final bookIds = <String>{};
    if (rawBooks is List) {
      for (final item in rawBooks) {
        if (item is String && item.isNotEmpty) bookIds.add(item);
      }
    }
    final createdAt =
        DateTime.tryParse('${raw['createdAt']}')?.toUtc() ??
        DateTime.fromMillisecondsSinceEpoch(0, isUtc: true);
    return BookCollection(
      id: id,
      name: normalizedName,
      bookIds: bookIds,
      createdAt: createdAt,
    );
  }
}

final _whitespace = RegExp(r'\s+');

String normalizeCollectionName(String raw) =>
    raw.trim().replaceAll(_whitespace, ' ');

final bookStatusesProvider =
    StateNotifierProvider<BookStatusesNotifier, Map<String, BookReadingStatus>>(
      (ref) => BookStatusesNotifier(sharedPrefs),
    );

final explicitBookStatusProvider = Provider.autoDispose
    .family<BookReadingStatus?, String>(
      (ref, bookId) =>
          ref.watch(bookStatusesProvider.select((map) => map[bookId])),
    );

final effectiveBookStatusProvider = Provider.autoDispose
    .family<BookReadingStatus, String>((ref, bookId) {
      final explicit = ref.watch(explicitBookStatusProvider(bookId));
      final progress = ref
          .watch(readingProgressControllerProvider(bookId))
          .valueOrNull;
      final isManuallyRead = ref.watch(isBookManuallyReadProvider(bookId));
      final percentage = progress?.percentage.isFinite == true
          ? progress!.percentage
          : 0.0;
      return effectiveBookReadingStatus(
        explicitStatus: explicit,
        percentage: percentage,
        isManuallyRead: isManuallyRead,
      );
    });

class BookStatusesNotifier
    extends StateNotifier<Map<String, BookReadingStatus>> {
  BookStatusesNotifier(this._prefs) : super(_load(_prefs)) {
    _lastPersisted = state;
  }

  static const storageKey = 'book_reading_statuses_v1';
  final SharedPreferences _prefs;
  Future<void> _pendingWrite = Future<void>.value();
  late Map<String, BookReadingStatus> _lastPersisted;

  static Map<String, BookReadingStatus> _load(SharedPreferences prefs) {
    final raw = prefs.getString(storageKey);
    if (raw == null || raw.isEmpty) return const {};
    try {
      final decoded = jsonDecode(raw);
      if (decoded is! Map) return const {};
      final statuses = <String, BookReadingStatus>{};
      for (final entry in decoded.entries) {
        if (entry.key is! String || (entry.key as String).isEmpty) continue;
        final status = BookReadingStatus.tryParse(entry.value);
        if (status != null) {
          statuses[entry.key as String] = status;
        }
      }
      return Map.unmodifiable(statuses);
    } catch (_) {
      return const {};
    }
  }

  Future<void> setStatus(String bookId, BookReadingStatus status) {
    if (state[bookId] == status) return _pendingWrite;
    state = Map.unmodifiable({...state, bookId: status});
    return _persist();
  }

  Future<void> clearBook(String bookId) {
    if (!state.containsKey(bookId)) return _pendingWrite;
    final next = {...state}..remove(bookId);
    state = Map.unmodifiable(next);
    return _persist();
  }

  Future<void> syncProgressTransition(String bookId, double percentage) {
    final next = autoTransitionBookStatus(
      currentStatus: state[bookId],
      percentage: percentage,
    );
    if (next == null) return _pendingWrite;
    return setStatus(bookId, next);
  }

  Future<void> _persist() {
    final snapshot = state;
    final write = _pendingWrite.then((_) async {
      try {
        final saved = snapshot.isEmpty
            ? await _prefs.remove(storageKey)
            : await _prefs.setString(
                storageKey,
                jsonEncode({
                  for (final entry in snapshot.entries)
                    entry.key: entry.value.storageValue,
                }),
              );
        if (!saved) {
          throw StateError('Could not save book reading statuses');
        }
        _lastPersisted = snapshot;
      } catch (_) {
        try {
          await _prefs.reload();
        } catch (_) {}
        if (mounted && identical(state, snapshot)) state = _lastPersisted;
        rethrow;
      }
    });
    _pendingWrite = write.then<void>(
      (_) {},
      onError: (Object _, StackTrace __) {},
    );
    return write;
  }
}

final bookCollectionsProvider =
    StateNotifierProvider<BookCollectionsNotifier, List<BookCollection>>(
      (ref) => BookCollectionsNotifier(sharedPrefs),
    );

final bookCollectionsForBookProvider = Provider.autoDispose
    .family<List<BookCollection>, String>(
      (ref, bookId) => ref.watch(
        bookCollectionsProvider.select(
          (collections) => [
            for (final collection in collections)
              if (collection.bookIds.contains(bookId)) collection,
          ],
        ),
      ),
    );

class BookCollectionsNotifier extends StateNotifier<List<BookCollection>> {
  BookCollectionsNotifier(this._prefs) : super(_load(_prefs)) {
    _lastPersisted = state;
  }

  static const storageKey = 'book_collections_v1';
  final SharedPreferences _prefs;
  Future<void> _pendingWrite = Future<void>.value();
  late List<BookCollection> _lastPersisted;

  static List<BookCollection> _load(SharedPreferences prefs) {
    final raw = prefs.getString(storageKey);
    if (raw == null || raw.isEmpty) return const [];
    try {
      final decoded = jsonDecode(raw);
      if (decoded is! List) return const [];
      final seenIds = <String>{};
      final collections = <BookCollection>[];
      for (final item in decoded) {
        final collection = BookCollection.tryFromJson(item);
        if (collection != null && seenIds.add(collection.id)) {
          collections.add(collection);
        }
      }
      return List.unmodifiable(collections);
    } catch (_) {
      return const [];
    }
  }

  Future<BookCollection> createCollection(
    String rawName, {
    String? initialBookId,
  }) async {
    final name = normalizeCollectionName(rawName);
    if (name.isEmpty) {
      throw const FormatException('Collection name cannot be empty');
    }
    final existing = state.where(
      (collection) => collection.name.toLowerCase() == name.toLowerCase(),
    );
    if (existing.isNotEmpty) {
      final target = existing.first;
      if (initialBookId != null && !target.bookIds.contains(initialBookId)) {
        await toggleBook(target.id, initialBookId);
      }
      return state.firstWhere((c) => c.id == target.id);
    }
    final created = BookCollection(
      id: const Uuid().v4(),
      name: name,
      bookIds: initialBookId == null ? const [] : [initialBookId],
      createdAt: DateTime.now().toUtc(),
    );
    state = List.unmodifiable([...state, created]);
    await _persist();
    return created;
  }

  Future<void> renameCollection(String collectionId, String rawName) async {
    final name = normalizeCollectionName(rawName);
    if (name.isEmpty) {
      throw const FormatException('Collection name cannot be empty');
    }
    final duplicate = state.any(
      (collection) =>
          collection.id != collectionId &&
          collection.name.toLowerCase() == name.toLowerCase(),
    );
    if (duplicate) {
      throw const FormatException('Collection already exists');
    }
    var changed = false;
    final next = [
      for (final collection in state)
        if (collection.id == collectionId && collection.name != name)
          (() {
            changed = true;
            return collection.copyWith(name: name);
          })()
        else
          collection,
    ];
    if (!changed) return;
    state = List.unmodifiable(next);
    await _persist();
  }

  Future<void> deleteCollection(String collectionId) async {
    final next = [
      for (final collection in state)
        if (collection.id != collectionId) collection,
    ];
    if (next.length == state.length) return;
    state = List.unmodifiable(next);
    await _persist();
  }

  Future<void> toggleBook(String collectionId, String bookId) async {
    var changed = false;
    final next = [
      for (final collection in state)
        if (collection.id == collectionId)
          (() {
            changed = true;
            final ids = {...collection.bookIds};
            if (!ids.add(bookId)) ids.remove(bookId);
            return collection.copyWith(bookIds: ids);
          })()
        else
          collection,
    ];
    if (!changed) return;
    state = List.unmodifiable(next);
    await _persist();
  }

  Future<void> removeBookFromAll(String bookId) async {
    var changed = false;
    final next = [
      for (final collection in state)
        if (collection.bookIds.contains(bookId))
          (() {
            changed = true;
            return collection.copyWith(
              bookIds: collection.bookIds.where((id) => id != bookId),
            );
          })()
        else
          collection,
    ];
    if (!changed) return;
    state = List.unmodifiable(next);
    await _persist();
  }

  Future<void> _persist() {
    final snapshot = state;
    final write = _pendingWrite.then((_) async {
      try {
        final saved = snapshot.isEmpty
            ? await _prefs.remove(storageKey)
            : await _prefs.setString(
                storageKey,
                jsonEncode([
                  for (final collection in snapshot) collection.toJson(),
                ]),
              );
        if (!saved) {
          throw StateError('Could not save book collections');
        }
        _lastPersisted = snapshot;
      } catch (_) {
        try {
          await _prefs.reload();
        } catch (_) {}
        if (mounted && identical(state, snapshot)) state = _lastPersisted;
        rethrow;
      }
    });
    _pendingWrite = write.then<void>(
      (_) {},
      onError: (Object _, StackTrace __) {},
    );
    return write;
  }
}
