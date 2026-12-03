import 'dart:convert';
import 'dart:math';

import 'package:drift/drift.dart';

import '../../l10n/strings.dart';
import '../clock.dart';
import '../db/app_database.dart';
import '../domain/domain.dart';
import '../sync/sync_merge.dart';
import '../sync/sync_record.dart';
import 'mappers.dart';
import 'models.dart';
import 'settings_store.dart';
import 'sync_journal.dart';
import 'watch.dart';

/// A set this device shares with others.
final class SharedSet {
  const SharedSet({
    required this.setId,
    required this.secret,
    this.serverUrl,
    this.pulledSeq = 0,
    this.sharedSince = 0,
  });

  final String setId;

  /// The invite secret: who has it can read and write the set.
  final String secret;

  /// `null` = shared by file only.
  final String? serverUrl;

  /// The last server sequence number pulled.
  final int pulledSeq;
  final int sharedSince;

  @override
  bool operator ==(Object other) =>
      other is SharedSet &&
      other.setId == setId &&
      other.secret == secret &&
      other.serverUrl == serverUrl &&
      other.pulledSeq == pulledSeq &&
      other.sharedSince == sharedSince;

  @override
  int get hashCode => Object.hash(setId, secret, serverUrl, pulledSeq);
}

/// What [SyncRepository.apply] did with the records it was given.
final class SyncApplyReport {
  const SyncApplyReport({
    this.taken = 0,
    this.kept = 0,
    this.restamped = 0,
    this.unknown = 0,
  });

  /// Records that replaced what was here (or were new).
  final int taken;

  /// Records that were the same as, or older than, what is here.
  final int kept;

  /// Same instant, the state here won and was written again.
  final int restamped;

  /// Records of a kind this version does not know.
  final int unknown;
}

/// A person or thing of this device that has the same name as one of a
/// shared set: maybe the same, the user decides (see [SyncRepository.adopt]).
final class SameNamed {
  const SameNamed({
    required this.person,
    required this.sharedId,
    required this.localId,
    required this.name,
    required this.localEntries,
  });

  /// A person; otherwise a thing.
  final bool person;
  final String sharedId;
  final String localId;

  /// The name as the shared set has it.
  final String name;

  /// How many entries of this device belong to the local one.
  final int localEntries;
}

/// Sharing a set: what is shared, the records to send, taking in records
/// from other devices. Knows nothing about files, servers or encryption;
/// both ways of exchange go through [records] and [apply].
class SyncRepository {
  SyncRepository(this._db, this._clock, this._newId, {Random? random})
    : _random = random ?? Random.secure();

  final AppDatabase _db;
  final Clock _clock;
  final IdGenerator _newId;
  final Random _random;
  late final SyncJournal _journal = SyncJournal(_db, _clock);

  String? _deviceId;

  /// The id of this installation, made on first use.
  Future<String> deviceId() async {
    final cached = _deviceId;
    if (cached != null) return cached;
    return _db.transaction(() async {
      final row = await (_db.select(
        _db.settings,
      )..where((s) => s.key.equals(SettingsKeys.deviceId))).getSingleOrNull();
      if (row != null && row.value.isNotEmpty) return _deviceId = row.value;
      final id = _newId();
      await _db
          .into(_db.settings)
          .insertOnConflictUpdate(
            SettingRow(
              key: SettingsKeys.deviceId,
              value: id,
              updatedAt: _clock.nowMs(),
            ),
          );
      return _deviceId = id;
    });
  }

  // ---------------------------------------------------------- shared sets

  Future<SharedSet?> getShared(String setId) async {
    final row = await (_db.select(
      _db.sharedSets,
    )..where((s) => s.setId.equals(setId))).getSingleOrNull();
    return row == null ? null : _toShared(row);
  }

  Future<List<SharedSet>> getAllShared() async => [
    for (final r in await _db.select(_db.sharedSets).get()) _toShared(r),
  ];

  Stream<List<SharedSet>> watchAllShared() =>
      watchTables(_db, [_db.sharedSets], getAllShared);

  SharedSet _toShared(SharedSetRow r) => SharedSet(
    setId: r.setId,
    secret: r.secret,
    serverUrl: r.serverUrl,
    pulledSeq: r.pulledSeq,
    sharedSince: r.sharedSince,
  );

  /// Starts sharing [setId]: its name, its scene and the persons and
  /// things on it. Entries made on its board from now on are shared.
  ///
  /// [includeEntriesFromMs]: also share the existing entries from that
  /// instant on whose person and thing are both in the scene ("Heutigen
  /// Abend mitgeben"). Anything earlier never leaves the device.
  ///
  /// Sharing a set that is shared already changes nothing.
  Future<SharedSet> share(
    String setId, {
    int? includeEntriesFromMs,
    String? serverUrl,
  }) {
    return _db.transaction(() async {
      final existing = await getShared(setId);
      if (existing != null) return existing;
      final set = await _set(setId);
      if (set == null) throw StateError('No set $setId');
      final now = _clock.nowMs();
      final row = SharedSetRow(
        setId: setId,
        secret: _newSecret(),
        serverUrl: serverUrl,
        pulledSeq: 0,
        sharedSince: now,
        createdAt: now,
      );
      await _db.into(_db.sharedSets).insert(row);
      await _journal.put(setId, SyncKind.set, setId);
      await _journal.writeScene(set);
      if (includeEntriesFromMs != null) {
        for (final id in await _boardEntriesFrom(set, includeEntriesFromMs)) {
          await _journal.ensure(setId, SyncKind.entry, id);
        }
      }
      return _toShared(row);
    });
  }

  /// How many entries [share] would take along with
  /// `includeEntriesFromMs: fromMs`.
  Future<int> countBoardEntriesFrom(String setId, int fromMs) async {
    final set = await _set(setId);
    if (set == null) return 0;
    return (await _boardEntriesFrom(set, fromMs)).length;
  }

  /// Ids of the entries from [fromMs] on whose person and thing are both
  /// on the board of [set].
  Future<List<String>> _boardEntriesFrom(TrackSet set, int fromMs) async {
    final persons = set.scenePersonIds;
    final things = set.sceneSubstanceIds;
    if (persons.isEmpty || things.isEmpty) return const [];
    final rows =
        await (_db.select(_db.entries)..where(
              (e) =>
                  e.at.isBiggerOrEqualValue(fromMs) &
                  e.personId.isIn(persons) &
                  e.substanceId.isIn(things),
            ))
            .get();
    return [for (final r in rows) r.id];
  }

  /// Stops sharing [setId] from this device. Everything stays here; other
  /// devices are not told.
  Future<void> unshare(String setId) =>
      _db.transaction(() => _journal.forget(setId));

  Future<void> setServerUrl(String setId, String? serverUrl) async {
    await (_db.update(_db.sharedSets)..where((s) => s.setId.equals(setId)))
        .write(SharedSetsCompanion(serverUrl: Value(serverUrl)));
  }

  /// Connects the shared set [setId] to the list on [serverUrl], which
  /// knows nothing of this device yet: everything waits to be sent and
  /// everything is fetched again.
  Future<void> attachServer(String setId, String serverUrl) {
    return _db.transaction(() async {
      await (_db.update(
        _db.sharedSets,
      )..where((s) => s.setId.equals(setId))).write(
        SharedSetsCompanion(
          serverUrl: Value(serverUrl),
          pulledSeq: const Value(0),
        ),
      );
      await (_db.update(_db.syncItems)..where((i) => i.setId.equals(setId)))
          .write(const SyncItemsCompanion(dirty: Value(true)));
    });
  }

  Future<void> setPulledSeq(String setId, int seq) async {
    await (_db.update(_db.sharedSets)..where((s) => s.setId.equals(setId)))
        .write(SharedSetsCompanion(pulledSeq: Value(seq)));
  }

  String _newSecret() {
    final bytes = [for (var i = 0; i < 32; i++) _random.nextInt(256)];
    return base64Url.encode(bytes).replaceAll('=', '');
  }

  // -------------------------------------------------------------- records

  /// The state of [setId] as records: everything, or with [onlyDirty] what
  /// has not been sent yet.
  Future<List<SyncRecord>> records(
    String setId, {
    bool onlyDirty = false,
  }) async {
    final query = _db.select(_db.syncItems)
      ..where((i) => i.setId.equals(setId))
      ..orderBy([
        (i) => OrderingTerm.asc(i.kind),
        (i) => OrderingTerm.asc(i.id),
      ]);
    if (onlyDirty) query.where((i) => i.dirty.equals(true));
    final own = await deviceId();
    final result = <SyncRecord>[];
    for (final row in await query.get()) {
      final record = await _recordOf(row, own);
      if (record != null) result.add(record);
    }
    return result;
  }

  /// How many records of [setId] still wait to be sent.
  Future<int> pendingCount(String setId) async {
    final count = _db.syncItems.id.count();
    final query = _db.selectOnly(_db.syncItems)
      ..addColumns([count])
      ..where(
        _db.syncItems.setId.equals(setId) & _db.syncItems.dirty.equals(true),
      );
    return (await query.map((r) => r.read(count)).getSingle()) ?? 0;
  }

  Stream<int> watchPendingCount(String setId) =>
      watchTables(_db, [_db.syncItems], () => pendingCount(setId));

  /// How many records wait to be sent, per shared set; sets with none are
  /// left out.
  Future<Map<String, int>> pendingCounts() async {
    final count = _db.syncItems.id.count();
    final query = _db.selectOnly(_db.syncItems)
      ..addColumns([_db.syncItems.setId, count])
      ..where(_db.syncItems.dirty.equals(true))
      ..groupBy([_db.syncItems.setId]);
    return {
      for (final row in await query.get())
        row.read(_db.syncItems.setId)!: row.read(count) ?? 0,
    };
  }

  Stream<Map<String, int>> watchPendingCounts() =>
      watchTables(_db, [_db.syncItems], pendingCounts);

  /// Marks [sent] as delivered. A record that changed again since it was
  /// read stays waiting.
  Future<void> markSent(String setId, Iterable<SyncRecord> sent) async {
    await _db.transaction(() async {
      for (final r in sent) {
        await (_db.update(_db.syncItems)..where(
              (i) =>
                  i.setId.equals(setId) &
                  i.kind.equals(r.kind) &
                  i.id.equals(r.id) &
                  i.updatedAt.equals(r.updatedAt),
            ))
            .write(const SyncItemsCompanion(dirty: Value(false)));
      }
    });
  }

  /// The record of one row of `sync_items`, or `null` when its content is
  /// missing here (nothing to say about it then).
  Future<SyncRecord?> _recordOf(SyncItemRow row, String own) async {
    final device = row.device ?? own;
    if (row.deleted) {
      return SyncRecord(
        kind: row.kind,
        id: row.id,
        updatedAt: row.updatedAt,
        device: device,
        deleted: true,
      );
    }
    final JsonMap? data;
    switch (row.kind) {
      case SyncKind.set:
        final set = await _set(row.id);
        data = set == null ? null : {'name': set.name};
      case SyncKind.person:
        final p = await (_db.select(
          _db.persons,
        )..where((t) => t.id.equals(row.id))).getSingleOrNull();
        data = p == null ? null : _personData(p.toDomain());
      case SyncKind.thing:
        final s = await (_db.select(
          _db.substances,
        )..where((t) => t.id.equals(row.id))).getSingleOrNull();
        data = s == null ? null : _thingData(s.toDomain());
      case SyncKind.scene:
        data = decodeJsonMap(row.dataJson);
      case SyncKind.entry:
        final e = await (_db.select(
          _db.entries,
        )..where((t) => t.id.equals(row.id))).getSingleOrNull();
        data = e == null ? null : _entryData(e.toDomain());
      default:
        data = null;
    }
    if (data == null) return null;
    return SyncRecord(
      kind: row.kind,
      id: row.id,
      updatedAt: row.updatedAt,
      device: device,
      data: data,
    );
  }

  // Sorting and archiving stay out: they are each device's own business.
  static JsonMap _personData(Person p) => {
    'name': p.name,
    'color': p.color,
    'note': p.note,
    'createdAt': p.createdAt,
    'extra': p.extra,
  };

  static JsonMap _thingData(Substance s) => {
    'name': s.name,
    'color': s.color,
    'lockoutMs': s.lockoutMs,
    'note': s.note,
    'createdAt': s.createdAt,
    'extra': s.extra,
  };

  static JsonMap _entryData(Entry e) => {
    'at': e.at,
    'personId': e.personId,
    'substanceId': e.substanceId,
    'amount': e.amount,
    'note': e.note,
    'createdAt': e.createdAt,
    'extra': e.extra,
  };

  // ---------------------------------------------------------------- apply

  /// Joins a shared set from an invitation (a file or a link): creates the
  /// set here if it is new, then takes in [records].
  Future<SyncApplyReport> join({
    required String setId,
    required String secret,
    String? serverUrl,
    Iterable<SyncRecord> records = const [],
  }) {
    return _db.transaction(() async {
      final now = _clock.nowMs();
      if (await _set(setId) == null) {
        var name = Strings.sharedSetFallbackName;
        for (final r in records) {
          if (r.kind == SyncKind.set && r.id == setId && !r.deleted) {
            final given = jsonString(r.data['name'], '').trim();
            if (given.isNotEmpty) name = given;
          }
        }
        final maxSort = _db.trackSets.sortIndex.max();
        final currentMax = await (_db.selectOnly(
          _db.trackSets,
        )..addColumns([maxSort])).map((r) => r.read(maxSort)).getSingle();
        await _db
            .into(_db.trackSets)
            .insert(
              TrackSet(
                id: setId,
                name: name,
                sortIndex: (currentMax ?? -1) + 1,
                createdAt: now,
                updatedAt: now,
              ).toRow(),
            );
      }
      final shared = await getShared(setId);
      if (shared == null) {
        await _db
            .into(_db.sharedSets)
            .insert(
              SharedSetRow(
                setId: setId,
                secret: secret,
                serverUrl: serverUrl,
                pulledSeq: 0,
                sharedSince: now,
                createdAt: now,
              ),
            );
      } else if (shared.serverUrl == null &&
          serverUrl != null &&
          shared.secret == secret) {
        // Shared by file so far, and the invitation names a server.
        await attachServer(setId, serverUrl);
      }
      return apply(setId, records);
    });
  }

  /// Takes in records of [setId] from another device. Any number of times,
  /// in any order: the result is the same.
  ///
  /// Nothing of this device is lost by it: an entry deleted elsewhere goes,
  /// a person or thing deleted elsewhere is only archived here, because
  /// entries that were never shared may still refer to it.
  Future<SyncApplyReport> apply(String setId, Iterable<SyncRecord> records) {
    return _db.transaction(() async {
      if (await getShared(setId) == null) {
        throw StateError('Set $setId is not shared');
      }
      final own = await deviceId();
      var taken = 0;
      var kept = 0;
      var restamped = 0;
      var unknown = 0;
      var rebuildScene = false;
      for (final record in records) {
        if (!SyncKind.all.contains(record.kind) || record.id.isEmpty) {
          unknown++;
          continue;
        }
        if (record.kind == SyncKind.set && record.id != setId) {
          unknown++;
          continue;
        }
        final row = await _journal.item(setId, record.kind, record.id);
        final current = row == null ? null : await _recordOf(row, own);
        switch (syncDecide(current, record)) {
          case SyncVerdict.keep:
            kept++;
          case SyncVerdict.restamp:
            restamped++;
            await (_db.update(_db.syncItems)..where(
                  (i) =>
                      i.setId.equals(setId) &
                      i.kind.equals(record.kind) &
                      i.id.equals(record.id),
                ))
                .write(
                  SyncItemsCompanion(
                    updatedAt: Value(row!.updatedAt + 1),
                    dirty: const Value(true),
                  ),
                );
          case SyncVerdict.take:
            taken++;
            final wasDeleted = row?.deleted ?? false;
            await _db
                .into(_db.syncItems)
                .insertOnConflictUpdate(
                  SyncItemRow(
                    setId: setId,
                    kind: record.kind,
                    id: record.id,
                    updatedAt: record.updatedAt,
                    deleted: record.deleted,
                    dirty: false,
                    device: record.device.isEmpty || record.device == own
                        ? null
                        : record.device,
                    dataJson: record.kind == SyncKind.scene && !record.deleted
                        ? jsonEncode(record.data)
                        : row?.dataJson,
                  ),
                );
            await _materialize(setId, record, wasDeleted: wasDeleted);
            if (record.kind != SyncKind.entry && record.kind != SyncKind.set) {
              rebuildScene = true;
            }
        }
      }
      if (rebuildScene) await _rebuildScene(setId);
      return SyncApplyReport(
        taken: taken,
        kept: kept,
        restamped: restamped,
        unknown: unknown,
      );
    });
  }

  /// Writes the content of an accepted record into its own table.
  Future<void> _materialize(
    String setId,
    SyncRecord record, {
    required bool wasDeleted,
  }) async {
    final data = record.data;
    switch (record.kind) {
      case SyncKind.set:
        if (record.deleted) return;
        final name = jsonString(data['name'], '').trim();
        if (name.isEmpty) return;
        await (_db.update(
          _db.trackSets,
        )..where((s) => s.id.equals(setId))).write(
          TrackSetsCompanion(
            name: Value(name),
            updatedAt: Value(_clock.nowMs()),
          ),
        );
      case SyncKind.entry:
        if (record.deleted) {
          if (await _liveElsewhere(setId, record)) return;
          await (_db.delete(
            _db.entries,
          )..where((e) => e.id.equals(record.id))).go();
          return;
        }
        final entry = Entry.fromJson({
          ...data,
          'id': record.id,
          'updatedAt': record.updatedAt,
        });
        if (entry.personId.isEmpty || entry.substanceId.isEmpty) return;
        await _db.into(_db.entries).insertOnConflictUpdate(entry.toRow());
      case SyncKind.person:
        final existing = await (_db.select(
          _db.persons,
        )..where((p) => p.id.equals(record.id))).getSingleOrNull();
        if (record.deleted) {
          if (existing == null || await _liveElsewhere(setId, record)) return;
          await (_db.update(
            _db.persons,
          )..where((p) => p.id.equals(record.id))).write(
            PersonsCompanion(
              archived: const Value(true),
              updatedAt: Value(_clock.nowMs()),
            ),
          );
          return;
        }
        final incoming = Person.fromJson({...data, 'id': record.id});
        if (existing == null) {
          final count = await _db.persons.count().getSingle();
          await _db
              .into(_db.persons)
              .insert(
                incoming
                    .copyWith(sortIndex: count, updatedAt: record.updatedAt)
                    .toRow(),
              );
        } else {
          final local = existing.toDomain();
          await _db
              .update(_db.persons)
              .replace(
                incoming
                    .copyWith(
                      sortIndex: local.sortIndex,
                      // Back from a deletion elsewhere: back in view here.
                      archived: wasDeleted ? false : local.archived,
                      updatedAt: record.updatedAt,
                    )
                    .toRow(),
              );
        }
      case SyncKind.thing:
        final existing = await (_db.select(
          _db.substances,
        )..where((s) => s.id.equals(record.id))).getSingleOrNull();
        if (record.deleted) {
          if (existing == null || await _liveElsewhere(setId, record)) return;
          await (_db.update(
            _db.substances,
          )..where((s) => s.id.equals(record.id))).write(
            SubstancesCompanion(
              archived: const Value(true),
              updatedAt: Value(_clock.nowMs()),
            ),
          );
          return;
        }
        final incoming = Substance.fromJson({...data, 'id': record.id});
        if (existing == null) {
          final count = await _db.substances.count().getSingle();
          await _db
              .into(_db.substances)
              .insert(
                incoming
                    .copyWith(sortIndex: count, updatedAt: record.updatedAt)
                    .toRow(),
              );
        } else {
          final local = existing.toDomain();
          await _db
              .update(_db.substances)
              .replace(
                incoming
                    .copyWith(
                      sortIndex: local.sortIndex,
                      archived: wasDeleted ? false : local.archived,
                      updatedAt: record.updatedAt,
                    )
                    .toRow(),
              );
        }
      case SyncKind.scene:
        // The place lives in sync_items; the set's lists follow from it.
        break;
    }
  }

  /// Whether another shared set still holds [record]'s thing alive: then a
  /// deletion in this set must not take it away from that one.
  Future<bool> _liveElsewhere(String setId, SyncRecord record) async {
    final rows =
        await (_db.select(_db.syncItems)
              ..where(
                (i) =>
                    i.kind.equals(record.kind) &
                    i.id.equals(record.id) &
                    i.setId.equals(setId).not() &
                    i.deleted.equals(false),
              )
              ..limit(1))
            .get();
    return rows.isNotEmpty;
  }

  /// Rebuilds the scene lists of the set from its scene records: by place,
  /// then by id, so every device gets the same order. A place whose person
  /// or thing is not here (yet), or is deleted, is left out.
  Future<void> _rebuildScene(String setId) async {
    final set = await _set(setId);
    if (set == null) return;
    final rows = await (_db.select(
      _db.syncItems,
    )..where((i) => i.setId.equals(setId) & i.deleted.equals(false))).get();
    final alive = {
      for (final r in rows)
        if (r.kind == SyncKind.person || r.kind == SyncKind.thing)
          '${r.kind}:${r.id}',
    };
    final persons = <(int, String)>[];
    final things = <(int, String)>[];
    for (final r in rows) {
      if (r.kind != SyncKind.scene) continue;
      final ref = parseSceneItemId(r.id);
      if (ref == null) continue;
      final kind = ref.person ? SyncKind.person : SyncKind.thing;
      if (!alive.contains('$kind:${ref.refId}')) continue;
      if (!await _refExists(ref.refId, person: ref.person)) continue;
      final pos = jsonInt(decodeJsonMap(r.dataJson)['pos'], 0);
      (ref.person ? persons : things).add((pos, ref.refId));
    }
    int byPlace((int, String) a, (int, String) b) {
      final byPos = a.$1.compareTo(b.$1);
      return byPos != 0 ? byPos : a.$2.compareTo(b.$2);
    }

    persons.sort(byPlace);
    things.sort(byPlace);
    final next = set.copyWith(
      scenePersonIds: [for (final p in persons) p.$2],
      sceneSubstanceIds: [for (final t in things) t.$2],
    );
    if (jsonListEquals(next.scenePersonIds, set.scenePersonIds) &&
        jsonListEquals(next.sceneSubstanceIds, set.sceneSubstanceIds)) {
      return;
    }
    await (_db.update(_db.trackSets)..where((s) => s.id.equals(setId))).write(
      TrackSetsCompanion(
        extraJson: Value(encodeSetExtra(next)),
        updatedAt: Value(_clock.nowMs()),
      ),
    );
  }

  Future<bool> _refExists(String id, {required bool person}) async {
    if (person) {
      final row = await (_db.select(
        _db.persons,
      )..where((p) => p.id.equals(id))).getSingleOrNull();
      return row != null;
    }
    final row = await (_db.select(
      _db.substances,
    )..where((s) => s.id.equals(id))).getSingleOrNull();
    return row != null;
  }

  Future<TrackSet?> _set(String id) async {
    final row = await (_db.select(
      _db.trackSets,
    )..where((s) => s.id.equals(id))).getSingleOrNull();
    return row?.toDomain();
  }

  // ------------------------------------------------- same name: the same?

  /// Persons and things of this device that are not part of [setId] but
  /// carry the name of one that is. Compared without case and without
  /// spaces at the ends. Archived ones are left alone.
  Future<List<SameNamed>> sameNamed(String setId) async {
    final items =
        await (_db.select(_db.syncItems)..where(
              (i) =>
                  i.setId.equals(setId) &
                  i.deleted.equals(false) &
                  i.kind.isIn(const [SyncKind.person, SyncKind.thing]),
            ))
            .get();
    final personIds = {
      for (final i in items)
        if (i.kind == SyncKind.person) i.id,
    };
    final thingIds = {
      for (final i in items)
        if (i.kind == SyncKind.thing) i.id,
    };
    return _sameNamed(
      persons: {
        for (final p in await _db.select(_db.persons).get())
          if (personIds.contains(p.id)) p.id: p.name,
      },
      things: {
        for (final s in await _db.select(_db.substances).get())
          if (thingIds.contains(s.id)) s.id: s.name,
      },
    );
  }

  /// The same question before joining: persons and things of this device
  /// that carry the name of one in [records] (a file, an invitation) and
  /// are not that one. Nothing is written.
  Future<List<SameNamed>> sameNamedIn(Iterable<SyncRecord> records) {
    final persons = <String, String>{};
    final things = <String, String>{};
    for (final r in records) {
      if (r.deleted) continue;
      final name = jsonString(r.data['name'], '');
      if (name.trim().isEmpty) continue;
      if (r.kind == SyncKind.person) persons[r.id] = name;
      if (r.kind == SyncKind.thing) things[r.id] = name;
    }
    return _sameNamed(persons: persons, things: things);
  }

  /// [persons] and [things]: id -> name of the shared ones.
  Future<List<SameNamed>> _sameNamed({
    required Map<String, String> persons,
    required Map<String, String> things,
  }) async {
    final result = <SameNamed>[];

    Future<void> match({
      required bool person,
      required Map<String, String> shared,
      required List<({String id, String name, bool archived})> local,
    }) async {
      final sharedByName = <String, ({String id, String name})>{};
      for (final id in shared.keys.toList()..sort()) {
        sharedByName.putIfAbsent(
          _normal(shared[id]!),
          () => (id: id, name: shared[id]!),
        );
      }
      for (final r in local) {
        if (shared.containsKey(r.id) || r.archived) continue;
        final hit = sharedByName[_normal(r.name)];
        if (hit == null) continue;
        final count = _db.entries.id.count();
        final query = _db.selectOnly(_db.entries)
          ..addColumns([count])
          ..where(
            person
                ? _db.entries.personId.equals(r.id)
                : _db.entries.substanceId.equals(r.id),
          );
        result.add(
          SameNamed(
            person: person,
            sharedId: hit.id,
            localId: r.id,
            name: hit.name,
            localEntries:
                (await query.map((x) => x.read(count)).getSingle()) ?? 0,
          ),
        );
      }
    }

    await match(
      person: true,
      shared: persons,
      local: [
        for (final p in await _db.select(_db.persons).get())
          (id: p.id, name: p.name, archived: p.archived),
      ],
    );
    await match(
      person: false,
      shared: things,
      local: [
        for (final s in await _db.select(_db.substances).get())
          (id: s.id, name: s.name, archived: s.archived),
      ],
    );
    return result;
  }

  static String _normal(String name) => name.trim().toLowerCase();

  /// "Yes, that is the same one": moves everything of the local person or
  /// thing [localId] over to the shared [sharedId] and removes the local
  /// one. Returns how many entries moved.
  ///
  /// The moved entries do NOT become shared: they were made before and
  /// stay on this device. There is no undo.
  Future<int> adopt({
    required String localId,
    required String sharedId,
    required bool person,
  }) {
    return _db.transaction(() async {
      if (localId == sharedId) return 0;
      if (!await _refExists(localId, person: person) ||
          !await _refExists(sharedId, person: person)) {
        return 0;
      }
      final now = _clock.nowMs();
      final rows =
          await (_db.select(_db.entries)..where(
                (e) => person
                    ? e.personId.equals(localId)
                    : e.substanceId.equals(localId),
              ))
              .get();
      for (final row in rows) {
        final entry = row.toDomain();
        final moved = person
            ? entry.copyWith(personId: sharedId, updatedAt: now)
            : entry.copyWith(substanceId: sharedId, updatedAt: now);
        await _db.update(_db.entries).replace(moved.toRow());
        // Only does something for an entry another shared set holds.
        await _journal.entryChanged(moved);
      }
      for (final setRow in await _db.select(_db.trackSets).get()) {
        final set = setRow.toDomain();
        final ids = person ? set.scenePersonIds : set.sceneSubstanceIds;
        if (!ids.contains(localId)) continue;
        final replaced = <String>[];
        for (final id in ids) {
          final next = id == localId ? sharedId : id;
          if (!replaced.contains(next)) replaced.add(next);
        }
        final next = person
            ? set.copyWith(scenePersonIds: replaced)
            : set.copyWith(sceneSubstanceIds: replaced);
        await (_db.update(
          _db.trackSets,
        )..where((s) => s.id.equals(set.id))).write(
          TrackSetsCompanion(
            extraJson: Value(encodeSetExtra(next)),
            updatedAt: Value(now),
          ),
        );
        await _journal.sceneChanged(set, next);
      }
      if (person) {
        await (_db.delete(
          _db.persons,
        )..where((p) => p.id.equals(localId))).go();
      } else {
        await (_db.delete(
          _db.substances,
        )..where((s) => s.id.equals(localId))).go();
      }
      await _journal.refDeleted(localId, person: person);
      return rows.length;
    });
  }
}
