import 'package:injectable/injectable.dart';
import 'package:drift/drift.dart';

import '../../../../core/database/app_database.dart';
import '../../../../core/database/sync_change_tracker.dart';
import '../../domain/models/highlight_dto.dart';

@injectable
class HighlightsLocalRepository {
  final AppDatabase _db;

  HighlightsLocalRepository(this._db);

  Future<void> saveHighlight(HighlightDto highlight) async {
    await _db.transaction(() async {
      await _db
          .into(_db.highlights)
          .insertOnConflictUpdate(
            HighlightsCompanion.insert(
              id: highlight.id,
              bookId: highlight.bookId,
              textContent: highlight.text,
              color: Value(highlight.color),
              location: highlight.location,
              note: Value(highlight.note),
              createdAt: highlight.createdAt,
            ),
          );
      await SyncChangeTracker(_db).captureHighlight(highlight.id);
    });
  }

  Future<List<HighlightDto>> getHighlightsForBook(String bookId) async {
    final query = _db.select(_db.highlights)
      ..where((t) => t.bookId.equals(bookId))
      ..orderBy([(t) => OrderingTerm.desc(t.createdAt)]);
    final entries = await query.get();
    return entries
        .map(
          (e) => HighlightDto(
            id: e.id,
            bookId: e.bookId,
            text: e.textContent,
            color: e.color,
            location: e.location,
            note: e.note,
            createdAt: e.createdAt,
          ),
        )
        .toList();
  }

  Future<void> updateHighlightNote(String id, String? note) async {
    await _db.transaction(() async {
      await (_db.update(_db.highlights)..where((t) => t.id.equals(id))).write(
        HighlightsCompanion(note: Value(note)),
      );
      await SyncChangeTracker(_db).captureHighlight(id);
    });
  }

  Future<void> updateHighlightColor(String id, String color) async {
    await _db.transaction(() async {
      final changed =
          await (_db.update(_db.highlights)
                ..where((t) => t.id.equals(id) & t.color.equals(color).not()))
              .write(HighlightsCompanion(color: Value(color)));
      if (changed > 0) await SyncChangeTracker(_db).captureHighlight(id);
    });
  }

  Future<void> deleteHighlight(String id) async {
    await _db.transaction(() async {
      await SyncChangeTracker(_db).captureHighlight(id, deleted: true);
      await (_db.delete(_db.highlights)..where((t) => t.id.equals(id))).go();
    });
  }
}
