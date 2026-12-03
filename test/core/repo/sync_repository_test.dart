import 'package:flutter_test/flutter_test.dart';
import 'package:tikky_takka/core/domain/domain.dart';
import 'package:tikky_takka/core/repo/repo.dart';
import 'package:tikky_takka/core/sync/sync_record.dart';

import '../../support/test_env.dart';

const _minute = 60 * 1000;

/// Two devices and what a test needs to move records between them.
class _Pair {
  _Pair() : a = TestEnv(idPrefix: 'a'), b = TestEnv(idPrefix: 'b');

  final TestEnv a;
  final TestEnv b;

  late TrackSet set;
  late Person krille;
  late Person jacke;
  late Substance bier;

  /// A has a set with two persons and a thing on the board.
  Future<void> seed() async {
    set = await a.makeSet('Abend');
    krille = await a.people.createPerson(name: 'Krille');
    jacke = await a.people.createPerson(name: 'Jacke');
    bier = await a.people.createSubstance(name: 'Bier', lockoutMs: 5);
    await a.sets.updateScene(
      set.id,
      personIds: [krille.id, jacke.id],
      substanceIds: [bier.id],
    );
  }

  /// A shares, B joins with everything A has.
  Future<void> shareAndJoin({int? includeEntriesFromMs}) async {
    final shared = await a.sync.share(
      set.id,
      includeEntriesFromMs: includeEntriesFromMs,
    );
    await b.sync.join(
      setId: set.id,
      secret: shared.secret,
      records: await a.sync.records(set.id),
    );
  }

  /// Sends what [from] has not sent yet to [to].
  Future<SyncApplyReport> send(TestEnv from, TestEnv to) async {
    final records = await from.sync.records(set.id, onlyDirty: true);
    final report = await to.sync.apply(set.id, records);
    await from.sync.markSent(set.id, records);
    return report;
  }

  /// Both ways until nothing waits any more.
  Future<void> settle() async {
    for (var i = 0; i < 5; i++) {
      await send(a, b);
      await send(b, a);
      if (await a.sync.pendingCount(set.id) == 0 &&
          await b.sync.pendingCount(set.id) == 0) {
        return;
      }
    }
    fail('The two devices do not settle');
  }

  /// What a device shows of the shared set, comparable between devices.
  Future<Map<String, Object?>> view(TestEnv e) async {
    final s = (await e.sets.getSet(set.id))!;
    final persons = {
      for (final p in await e.people.getPersons(includeArchived: true)) p.id: p,
    };
    final things = {
      for (final t in await e.people.getSubstances(includeArchived: true))
        t.id: t,
    };
    return {
      'name': s.name,
      'persons': [for (final id in s.scenePersonIds) persons[id]?.name],
      'things': [
        for (final id in s.sceneSubstanceIds)
          '${things[id]?.name}/${things[id]?.lockoutMs}',
      ],
      // Sorted: two entries of the same instant have no order of their own.
      'entries': [
        for (final x in await e.entries.getAll())
          '${x.id} ${persons[x.personId]?.name} '
              '${things[x.substanceId]?.name} @${x.at} ${x.amount}',
      ]..sort(),
    };
  }

  Future<void> expectSame() async {
    expect(await view(b), await view(a));
  }

  Future<void> dispose() async {
    await a.dispose();
    await b.dispose();
  }
}

void main() {
  late _Pair pair;
  setUp(() async {
    pair = _Pair();
    await pair.seed();
  });
  tearDown(() => pair.dispose());

  test('without a shared set nothing is recorded', () async {
    final a = pair.a;
    final entry = await a.entries.add(
      personId: pair.krille.id,
      substanceId: pair.bier.id,
      setId: pair.set.id,
    );
    await a.entries.delete(entry.id);
    await a.people.updatePerson(pair.krille.copyWith(name: 'K'));
    await a.sets.renameSet(pair.set.id, 'Anders');
    expect(await a.db.select(a.db.syncItems).get(), isEmpty);
    expect(await a.sync.getAllShared(), isEmpty);
  });

  test('sharing sends the set, its board and nothing older', () async {
    final a = pair.a;
    await a.entries.add(
      personId: pair.krille.id,
      substanceId: pair.bier.id,
      setId: pair.set.id,
    );
    final shared = await a.sync.share(pair.set.id);
    expect(shared.secret.length, greaterThanOrEqualTo(43));
    expect(await a.sync.share(pair.set.id), shared);

    final records = await a.sync.records(pair.set.id);
    expect(
      {for (final r in records) r.key},
      {
        'set:${pair.set.id}',
        'person:${pair.krille.id}',
        'person:${pair.jacke.id}',
        'thing:${pair.bier.id}',
        'scene:p:${pair.krille.id}',
        'scene:p:${pair.jacke.id}',
        'scene:t:${pair.bier.id}',
      },
    );
    final device = await a.sync.deviceId();
    expect(records.every((r) => r.device == device), isTrue);
    expect(await a.sync.deviceId(), device);
    expect(await a.sync.pendingCount(pair.set.id), records.length);
  });

  test('"Heutigen Abend mitgeben" shares entries of the scene only', () async {
    final a = pair.a;
    final other = await a.people.createPerson(name: 'Gast');
    final now = a.clock.nowMs();
    await a.entries.add(
      personId: pair.krille.id,
      substanceId: pair.bier.id,
      at: now - 100 * _minute,
    );
    final tonight = await a.entries.add(
      personId: pair.jacke.id,
      substanceId: pair.bier.id,
      at: now - 10 * _minute,
    );
    await a.entries.add(
      personId: other.id,
      substanceId: pair.bier.id,
      at: now - 5 * _minute,
    );
    await pair.shareAndJoin(includeEntriesFromMs: now - 60 * _minute);

    final got = await pair.b.entries.getAll();
    expect([for (final e in got) e.id], [tonight.id]);
    expect(
      (await pair.b.people.getPersons()).map((p) => p.name),
      unorderedEquals(['Krille', 'Jacke']),
    );
  });

  test('joining builds the same set on the other device', () async {
    await pair.shareAndJoin();
    await pair.expectSame();
    final b = pair.b;
    expect((await b.sets.getSet(pair.set.id))!.name, 'Abend');
    expect((await b.people.getSubstances()).single.lockoutMs, 5);
    // Nothing of what came in waits to be sent back.
    expect(await b.sync.pendingCount(pair.set.id), 0);
    // Joining again with the same records changes nothing.
    final again = await b.sync.join(
      setId: pair.set.id,
      secret: 'ignored',
      records: await pair.a.sync.records(pair.set.id),
    );
    expect(again.taken, 0);
    expect((await b.sync.getShared(pair.set.id))!.secret, isNot('ignored'));
  });

  test('entries from both devices end up on both, none merged', () async {
    await pair.shareAndJoin();
    await pair.send(pair.a, pair.b);
    final a = pair.a;
    final b = pair.b;
    // The same real event, typed on both phones: stays two entries.
    await a.entries.add(
      personId: pair.jacke.id,
      substanceId: pair.bier.id,
      setId: pair.set.id,
    );
    await b.entries.add(
      personId: pair.jacke.id,
      substanceId: pair.bier.id,
      setId: pair.set.id,
    );
    await pair.settle();
    expect((await a.entries.getAll()).length, 2);
    await pair.expectSame();
  });

  test('an entry made outside a shared board stays private', () async {
    await pair.shareAndJoin();
    await pair.send(pair.a, pair.b);
    final other = await pair.a.makeSet('Privat');
    await pair.a.entries.add(
      personId: pair.krille.id,
      substanceId: pair.bier.id,
      setId: other.id,
    );
    await pair.a.entries.add(
      personId: pair.krille.id,
      substanceId: pair.bier.id,
    );
    await pair.settle();
    expect(await pair.b.entries.getAll(), isEmpty);
  });

  test('a deleted entry does not come back, undo brings it back', () async {
    await pair.shareAndJoin();
    final a = pair.a;
    final b = pair.b;
    final entry = await a.entries.add(
      personId: pair.krille.id,
      substanceId: pair.bier.id,
      setId: pair.set.id,
    );
    await pair.settle();
    expect((await b.entries.getAll()).single.id, entry.id);

    // Deleted on B; A sends its whole state again (a file): still gone.
    final deleted = await b.entries.delete(entry.id);
    await a.sync.apply(pair.set.id, await b.sync.records(pair.set.id));
    await b.sync.apply(pair.set.id, await a.sync.records(pair.set.id));
    expect(await a.entries.getAll(), isEmpty);
    expect(await b.entries.getAll(), isEmpty);

    // "Rückgängig" in the same millisecond still counts as later.
    await b.entries.restore(deleted!);
    await pair.settle();
    expect((await a.entries.getAll()).single.id, entry.id);
    await pair.expectSame();
  });

  test('an edit travels, the later edit wins', () async {
    await pair.shareAndJoin();
    final a = pair.a;
    final b = pair.b;
    final entry = await a.entries.add(
      personId: pair.krille.id,
      substanceId: pair.bier.id,
      setId: pair.set.id,
    );
    await pair.settle();

    a.clock.advanceMs(1000);
    await a.entries.update(entry.copyWith(amount: () => 'klein'));
    b.clock.advanceMs(2000);
    final onB = (await b.entries.get(entry.id))!;
    await b.entries.update(onB.copyWith(amount: () => 'groß'));
    await pair.settle();
    expect((await a.entries.get(entry.id))!.amount, 'groß');
    await pair.expectSame();
  });

  test('the same instant on both devices settles on one state', () async {
    await pair.shareAndJoin();
    await pair.settle();
    final a = pair.a;
    final b = pair.b;
    a.clock.advanceMs(1000);
    b.clock.advanceMs(1000);
    await a.sets.renameSet(pair.set.id, 'Aaa');
    await b.sets.renameSet(pair.set.id, 'Bbb');
    await pair.settle();
    await pair.expectSame();
    expect((await a.sets.getSet(pair.set.id))!.name, 'Bbb');
  });

  test('two devices adding to the board at once both keep theirs', () async {
    await pair.shareAndJoin();
    await pair.settle();
    final a = pair.a;
    final b = pair.b;
    final wasser = await a.people.createSubstance(name: 'Wasser');
    final gast = await b.people.createPerson(name: 'Gast');
    a.clock.advanceMs(1000);
    b.clock.advanceMs(1500);
    await a.sets.updateScene(
      pair.set.id,
      personIds: [pair.krille.id, pair.jacke.id],
      substanceIds: [pair.bier.id, wasser.id],
    );
    await b.sets.updateScene(
      pair.set.id,
      personIds: [pair.krille.id, pair.jacke.id, gast.id],
      substanceIds: [pair.bier.id],
    );
    await pair.settle();
    final view = await pair.view(a);
    expect(view['persons'], ['Krille', 'Jacke', 'Gast']);
    expect(view['things'], ['Bier/5', 'Wasser/null']);
    await pair.expectSame();

    // Taking someone off the board travels too.
    a.clock.advanceMs(1000);
    await a.sets.updateScene(
      pair.set.id,
      personIds: [pair.jacke.id, gast.id],
      substanceIds: [pair.bier.id, wasser.id],
    );
    await pair.settle();
    expect((await pair.view(b))['persons'], ['Jacke', 'Gast']);
    await pair.expectSame();
  });

  test('an entry for someone not on the board brings the person', () async {
    await pair.shareAndJoin();
    await pair.settle();
    final gast = await pair.a.people.createPerson(name: 'Gast');
    await pair.a.entries.add(
      personId: gast.id,
      substanceId: pair.bier.id,
      setId: pair.set.id,
    );
    await pair.settle();
    final persons = await pair.b.people.getPersons();
    expect(persons.map((p) => p.name), contains('Gast'));
    expect((await pair.view(pair.b))['persons'], ['Krille', 'Jacke']);
    await pair.expectSame();
  });

  test('"Nochmal" shares the copy where the original is shared', () async {
    await pair.shareAndJoin();
    final entry = await pair.a.entries.add(
      personId: pair.krille.id,
      substanceId: pair.bier.id,
      setId: pair.set.id,
    );
    await pair.a.entries.add(
      personId: entry.personId,
      substanceId: entry.substanceId,
      likeEntryId: entry.id,
    );
    await pair.settle();
    expect((await pair.b.entries.getAll()).length, 2);
  });

  test('renaming a person travels; sorting and archiving do not', () async {
    await pair.shareAndJoin();
    await pair.settle();
    final a = pair.a;
    final b = pair.b;
    a.clock.advanceMs(1000);
    await a.people.updatePerson(pair.krille.copyWith(name: 'Kristian'));
    // Later on B, but only this device's own order and view.
    b.clock.advanceMs(5000);
    await b.people.reorderPersons([pair.jacke.id, pair.krille.id]);
    await b.people.setPersonArchived(pair.jacke.id, archived: true);
    expect(await b.sync.pendingCount(pair.set.id), 0);
    await pair.settle();

    final onB = await b.people.getPersons(includeArchived: true);
    expect(onB.map((p) => p.name).toList(), ['Jacke', 'Kristian']);
    expect(onB.first.archived, isTrue);
    final onA = await a.people.getPersons();
    expect(onA.map((p) => p.name).toList(), ['Kristian', 'Jacke']);
  });

  test('a person deleted elsewhere is archived here, and comes back', () async {
    await pair.shareAndJoin();
    await pair.settle();
    final a = pair.a;
    final b = pair.b;
    // B has an entry of its own for Jacke that was never shared.
    await b.entries.add(personId: pair.jacke.id, substanceId: pair.bier.id);

    a.clock.advanceMs(1000);
    final deleted = await a.people.deletePerson(pair.jacke.id);
    await pair.settle();
    final jacke = (await b.people.getPersons(includeArchived: true))
        .singleWhere((p) => p.id == pair.jacke.id);
    expect(jacke.archived, isTrue);
    expect((await pair.view(b))['persons'], ['Krille']);
    expect((await b.entries.getAll()).length, 1);

    a.clock.advanceMs(1000);
    await a.people.restorePerson(deleted!);
    await pair.settle();
    expect((await pair.view(b))['persons'], ['Krille', 'Jacke']);
    expect(
      (await b.people.getPersons()).map((p) => p.id),
      contains(pair.jacke.id),
    );
    // B's own entry was never shared.
    expect(await a.entries.getAll(), isEmpty);
    expect((await b.entries.getAll()).length, 1);
  });

  test('records of an unknown kind are skipped', () async {
    await pair.shareAndJoin();
    final report = await pair.b.sync.apply(pair.set.id, const [
      SyncRecord(kind: 'track', id: 't1', updatedAt: 1, data: {'name': 'x'}),
      SyncRecord(kind: SyncKind.set, id: 'other-set', updatedAt: 1),
      SyncRecord(kind: SyncKind.person, id: '', updatedAt: 1),
    ]);
    expect(report.unknown, 3);
    expect(report.taken, 0);
  });

  test('applying to a set that is not shared is refused', () async {
    expect(() => pair.b.sync.apply('nope', const []), throwsStateError);
    expect(() => pair.a.sync.share('nope'), throwsStateError);
  });

  test('the same name on the joining device: found, adopted', () async {
    final b = pair.b;
    // B knows a "jacke " and a "Bier" already, with entries and a scene.
    final mine = await b.makeSet('Meins');
    final localJacke = await b.people.createPerson(name: ' jacke ');
    final localBier = await b.people.createSubstance(name: 'BIER');
    final ich = await b.people.createPerson(name: 'Ich');
    await b.sets.updateScene(
      mine.id,
      personIds: [ich.id, localJacke.id],
      substanceIds: [localBier.id],
    );
    await b.entries.add(personId: localJacke.id, substanceId: localBier.id);
    await b.entries.add(personId: ich.id, substanceId: localBier.id);

    await pair.shareAndJoin();
    final same = await b.sync.sameNamed(pair.set.id);
    expect(same.length, 2);
    final person = same.singleWhere((s) => s.person);
    expect(person.localId, localJacke.id);
    expect(person.sharedId, pair.jacke.id);
    expect(person.name, 'Jacke');
    expect(person.localEntries, 1);
    final thing = same.singleWhere((s) => !s.person);
    expect(thing.localEntries, 2);

    expect(
      await b.sync.adopt(
        localId: person.localId,
        sharedId: person.sharedId,
        person: true,
      ),
      1,
    );
    expect(
      await b.sync.adopt(
        localId: thing.localId,
        sharedId: thing.sharedId,
        person: false,
      ),
      2,
    );
    expect(await b.sync.sameNamed(pair.set.id), isEmpty);

    // No entry and no scene points at the old ids any more.
    final entries = await b.entries.getAll();
    expect(entries.map((e) => e.personId), isNot(contains(localJacke.id)));
    expect(entries.every((e) => e.substanceId == pair.bier.id), isTrue);
    final scene = (await b.sets.getSet(mine.id))!;
    expect(scene.scenePersonIds, [ich.id, pair.jacke.id]);
    expect(scene.sceneSubstanceIds, [pair.bier.id]);
    final persons = await b.people.getPersons(includeArchived: true);
    expect(persons.map((p) => p.id), isNot(contains(localJacke.id)));

    // The old entries stay private.
    await pair.settle();
    expect(await pair.a.entries.getAll(), isEmpty);
    expect(await b.sync.adopt(localId: 'x', sharedId: 'y', person: true), 0);
  });

  test('unsharing and deleting the set forget the sharing only', () async {
    await pair.shareAndJoin();
    final b = pair.b;
    await b.entries.add(
      personId: pair.krille.id,
      substanceId: pair.bier.id,
      setId: pair.set.id,
    );
    await b.sync.unshare(pair.set.id);
    expect(await b.sync.getShared(pair.set.id), isNull);
    expect(await b.db.select(b.db.syncItems).get(), isEmpty);
    expect((await b.entries.getAll()).length, 1);
    expect(await b.sets.getSet(pair.set.id), isNotNull);

    await pair.a.sets.deleteSet(pair.set.id);
    expect(await pair.a.sync.getAllShared(), isEmpty);
    expect(await pair.a.db.select(pair.a.db.syncItems).get(), isEmpty);
  });

  test('a backup carries neither the secret nor the device id back', () async {
    final shared = await pair.a.sync.share(pair.set.id);
    final device = await pair.a.sync.deviceId();
    final data = await pair.a.backup.readAll(includeProtocol: true);
    final json = data.toJson().toString();
    expect(json, isNot(contains(shared.secret)));

    await pair.b.sync.deviceId();
    await pair.b.backup.merge(data, overwriteSettings: true);
    expect(await pair.b.sync.deviceId(), isNot(device));
    expect(await pair.b.sync.getAllShared(), isEmpty);
  });
}
