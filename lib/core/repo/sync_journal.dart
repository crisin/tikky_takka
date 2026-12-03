import 'dart:convert';

import 'package:drift/drift.dart';

import '../clock.dart';
import '../db/app_database.dart';
import '../domain/domain.dart';
import '../sync/sync_record.dart';

/// Keeps `sync_items` in step with what the repositories write.
///
/// Every method is called by a repository right after its own write, inside
/// the same transaction. With no shared set every method is one cheap
/// statement that touches nothing.
///
/// A state written here is always later than the one it replaces, even
/// when the clock did not move in between (delete and undo within the same
/// millisecond): other devices must see them in the order they happened.
class SyncJournal {
  SyncJournal(this._db, this._clock);

  final AppDatabase _db;
  final Clock _clock;

  Future<bool> isShared(String setId) async {
    final row = await (_db.select(
      _db.sharedSets,
    )..where((s) => s.setId.equals(setId))).getSingleOrNull();
    return row != null;
  }

  /// The shared sets that hold [id] of [kind] (deleted states included).
  Future<List<String>> setsOf(String kind, String id) async {
    final rows = await (_db.select(
      _db.syncItems,
    )..where((i) => i.kind.equals(kind) & i.id.equals(id))).get();
    return [for (final r in rows) r.setId];
  }

  Future<SyncItemRow?> item(String setId, String kind, String id) =>
      (_db.select(_db.syncItems)..where(
            (i) =>
                i.setId.equals(setId) & i.kind.equals(kind) & i.id.equals(id),
          ))
          .getSingleOrNull();

  /// Writes a new state of one record of [setId], creating it if needed.
  /// Without [dataJson] the stored one stays.
  Future<void> put(
    String setId,
    String kind,
    String id, {
    bool deleted = false,
    String? dataJson,
  }) async {
    final now = _clock.nowMs();
    final existing = await item(setId, kind, id);
    if (existing == null) {
      await _db
          .into(_db.syncItems)
          .insert(
            SyncItemRow(
              setId: setId,
              kind: kind,
              id: id,
              updatedAt: now,
              deleted: deleted,
              dirty: true,
              dataJson: dataJson,
            ),
          );
      return;
    }
    final next = existing.updatedAt + 1;
    await (_db.update(_db.syncItems)..where(
          (i) => i.setId.equals(setId) & i.kind.equals(kind) & i.id.equals(id),
        ))
        .write(
          SyncItemsCompanion(
            updatedAt: Value(now > next ? now : next),
            deleted: Value(deleted),
            dirty: const Value(true),
            device: const Value(null),
            dataJson: dataJson == null ? const Value.absent() : Value(dataJson),
          ),
        );
  }

  /// Makes [id] part of [setId] if it is not yet; changes nothing if it is.
  Future<void> ensure(String setId, String kind, String id) async {
    if (await item(setId, kind, id) != null) return;
    await put(setId, kind, id);
  }

  /// Writes a new state of [id] in every shared set that holds it.
  Future<void> touch(String kind, String id, {bool deleted = false}) async {
    await _db.customUpdate(
      'UPDATE sync_items SET updated_at = MAX(updated_at + 1, ?), '
      'deleted = ?, dirty = 1, device = NULL WHERE kind = ? AND id = ?',
      variables: [
        Variable.withInt(_clock.nowMs()),
        Variable.withBool(deleted),
        Variable.withString(kind),
        Variable.withString(id),
      ],
      updates: {_db.syncItems},
      updateKind: UpdateKind.update,
    );
  }

  // --------------------------------------------------------------- entries

  /// A new entry. It becomes part of [setId] when that set is shared, and
  /// of every shared set that holds [likeEntryId] ("Nochmal").
  Future<void> entryAdded(
    Entry entry, {
    String? setId,
    String? likeEntryId,
  }) async {
    final sets = <String>{
      if (setId != null && await isShared(setId)) setId,
      if (likeEntryId != null) ...await _liveSetsOf(likeEntryId),
    };
    for (final id in sets) {
      await _ensureRefs(id, entry);
      await put(id, SyncKind.entry, entry.id);
    }
  }

  /// An entry was edited, or put back by "Rückgängig".
  Future<void> entryChanged(Entry entry) async {
    for (final setId in await setsOf(SyncKind.entry, entry.id)) {
      await _ensureRefs(setId, entry);
    }
    await touch(SyncKind.entry, entry.id);
  }

  Future<void> entryDeleted(String id) =>
      touch(SyncKind.entry, id, deleted: true);

  Future<List<String>> _liveSetsOf(String entryId) async {
    final rows =
        await (_db.select(_db.syncItems)..where(
              (i) =>
                  i.kind.equals(SyncKind.entry) &
                  i.id.equals(entryId) &
                  i.deleted.equals(false),
            ))
            .get();
    return [for (final r in rows) r.setId];
  }

  /// The other devices need the person and the thing of a shared entry,
  /// also when they are not on the board ("Andere", "Anderes").
  Future<void> _ensureRefs(String setId, Entry entry) async {
    await ensure(setId, SyncKind.person, entry.personId);
    await ensure(setId, SyncKind.thing, entry.substanceId);
  }

  // ----------------------------------------------------- persons and things

  /// Name, colour, note or lockout of a person or thing changed. Sorting
  /// and archiving are this device's own business and do not come here.
  Future<void> refChanged(String id, {required bool person}) =>
      touch(person ? SyncKind.person : SyncKind.thing, id);

  Future<void> refDeleted(String id, {required bool person}) =>
      touch(person ? SyncKind.person : SyncKind.thing, id, deleted: true);

  // ------------------------------------------------------------------ sets

  Future<void> setRenamed(String setId) => touch(SyncKind.set, setId);

  /// The scene of a set went from [before] to [after].
  Future<void> sceneChanged(TrackSet before, TrackSet after) async {
    if (!await isShared(after.id)) return;
    if (!jsonListEquals(before.scenePersonIds, after.scenePersonIds)) {
      await _sceneList(after.id, after.scenePersonIds, person: true);
    }
    if (!jsonListEquals(before.sceneSubstanceIds, after.sceneSubstanceIds)) {
      await _sceneList(after.id, after.sceneSubstanceIds, person: false);
    }
  }

  /// Writes the whole scene of [set] (when sharing starts).
  Future<void> writeScene(TrackSet set) async {
    await _sceneList(set.id, set.scenePersonIds, person: true);
    await _sceneList(set.id, set.sceneSubstanceIds, person: false);
  }

  /// Brings the scene records of one list in line with [ids]. One record
  /// per place: two devices adding at the same time both keep theirs.
  Future<void> _sceneList(
    String setId,
    List<String> ids, {
    required bool person,
  }) async {
    final prefix = person ? 'p:' : 't:';
    final rows =
        await (_db.select(_db.syncItems)..where(
              (i) =>
                  i.setId.equals(setId) &
                  i.kind.equals(SyncKind.scene) &
                  i.id.like('$prefix%'),
            ))
            .get();
    final existing = {for (final r in rows) r.id: r};
    final wanted = <String>{};
    for (var i = 0; i < ids.length; i++) {
      final itemId = sceneItemId(ids[i], person: person);
      wanted.add(itemId);
      final data = jsonEncode({'pos': i});
      final row = existing[itemId];
      if (row == null || row.deleted || row.dataJson != data) {
        await put(setId, SyncKind.scene, itemId, dataJson: data);
      }
      await ensure(setId, person ? SyncKind.person : SyncKind.thing, ids[i]);
    }
    for (final row in rows) {
      if (row.deleted || wanted.contains(row.id)) continue;
      await put(setId, SyncKind.scene, row.id, deleted: true);
    }
  }

  /// Forgets everything about [setId]: it is no longer shared from here.
  /// The set, its persons, things and entries stay.
  Future<void> forget(String setId) async {
    await (_db.delete(_db.syncItems)..where((i) => i.setId.equals(setId))).go();
    await (_db.delete(
      _db.sharedSets,
    )..where((s) => s.setId.equals(setId))).go();
  }
}
