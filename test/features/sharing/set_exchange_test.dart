import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:tikky_takka/core/domain/domain.dart';
import 'package:tikky_takka/core/sync/sync_file.dart';
import 'package:tikky_takka/features/sharing/set_exchange.dart';

import '../../support/test_env.dart';

/// Two devices that only ever exchange files.
class _Pair {
  _Pair() : a = TestEnv(idPrefix: 'a'), b = TestEnv(idPrefix: 'b');

  final TestEnv a;
  final TestEnv b;
  late final xa = SetExchange(a.sync);
  late final xb = SetExchange(b.sync);

  late TrackSet set;
  late Person krille;
  late Person jacke;
  late Substance bier;

  Future<void> seed() async {
    set = await a.makeSet('Festival');
    krille = await a.people.createPerson(name: 'Krille');
    jacke = await a.people.createPerson(name: 'Jacke');
    bier = await a.people.createSubstance(name: 'Bier');
    await a.sets.updateScene(
      set.id,
      personIds: [krille.id, jacke.id],
      substanceIds: [bier.id],
    );
  }

  /// The file of [from] as text, the way it arrives on another device.
  Future<String> fileOf(TestEnv from) async {
    final x = identical(from, a) ? xa : xb;
    return utf8.decode((await x.buildFile(set.id)).bytes);
  }

  /// Sends the whole state of [from] to [to] and takes it in there.
  Future<void> send(TestEnv from, TestEnv to) async {
    final x = identical(to, a) ? xa : xb;
    await x.take(await x.read(await fileOf(from)));
  }

  Future<List<String>> entries(TestEnv e) async {
    final persons = {
      for (final p in await e.people.getPersons(includeArchived: true))
        p.id: p.name,
    };
    final things = {
      for (final t in await e.people.getSubstances(includeArchived: true))
        t.id: t.name,
    };
    return [
      for (final x in await e.entries.getAll())
        '${x.id} ${persons[x.personId]} ${things[x.substanceId]}',
    ]..sort();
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

  test('a set that is not shared has no file', () async {
    expect(() => pair.xa.buildFile(pair.set.id), throwsStateError);
  });

  test('the file is named after the set and holds its whole state', () async {
    final a = pair.a;
    await a.sync.share(pair.set.id);
    final e = await a.entries.add(
      personId: pair.krille.id,
      substanceId: pair.bier.id,
      setId: pair.set.id,
    );
    await a.entries.delete(e.id);
    final built = await pair.xa.buildFile(pair.set.id);
    expect(built.fileName, 'Festival.tikky');
    final file = SyncFile.decode(utf8.decode(built.bytes));
    expect(file.setId, pair.set.id);
    expect(file.secret, (await a.sync.getShared(pair.set.id))!.secret);
    expect(file.setName, 'Festival');
    // The deleted entry is in the file, as a deletion.
    expect(
      [
        for (final r in file.records)
          if (r.id == e.id) r.deleted,
      ],
      [true],
    );
  });

  test('the file is the invitation: the other device joins with it', () async {
    final a = pair.a;
    final b = pair.b;
    await a.sync.share(pair.set.id);
    await a.entries.add(
      personId: pair.krille.id,
      substanceId: pair.bier.id,
      setId: pair.set.id,
    );

    final read = await pair.xb.read(await pair.fileOf(a));
    expect(read.name, 'Festival');
    expect(read.known, isFalse);
    expect(read.sameNamed, isEmpty);
    expect(read.file.entryCount, 1);
    // Reading alone changes nothing.
    expect(await b.sets.getSet(pair.set.id), isNull);

    await pair.xb.take(read);
    final joined = (await b.sets.getSet(pair.set.id))!;
    expect(joined.name, 'Festival');
    expect(joined.scenePersonIds, [pair.krille.id, pair.jacke.id]);
    expect(await pair.entries(b), await pair.entries(a));
    expect(
      (await b.sync.getShared(pair.set.id))!.secret,
      (await a.sync.getShared(pair.set.id))!.secret,
    );
  });

  test('there and back: both devices stand the same', () async {
    final a = pair.a;
    final b = pair.b;
    await a.sync.share(pair.set.id);
    await pair.send(a, b);

    // Both write without seeing each other.
    final onA = await a.entries.add(
      personId: pair.krille.id,
      substanceId: pair.bier.id,
      setId: pair.set.id,
    );
    b.clock.advance(const Duration(minutes: 1));
    await b.entries.add(
      personId: pair.jacke.id,
      substanceId: pair.bier.id,
      setId: pair.set.id,
    );

    await pair.send(a, b);
    final read = await pair.xa.read(await pair.fileOf(b));
    expect(read.known, isTrue);
    await pair.xa.take(read);

    expect(await pair.entries(a), hasLength(2));
    expect(await pair.entries(b), await pair.entries(a));

    // The same file once more changes nothing.
    final again = await pair.xa.take(await pair.xa.read(await pair.fileOf(b)));
    expect(again.taken, 0);

    // A deleted entry does not come back with an older file.
    final old = await pair.fileOf(b);
    a.clock.advance(const Duration(minutes: 5));
    await a.entries.delete(onA.id);
    await pair.xa.take(await pair.xa.read(old));
    expect(await pair.entries(a), hasLength(1));
    await pair.send(a, b);
    expect(await pair.entries(b), await pair.entries(a));
  });

  test('a name that exists here already is asked about, not merged', () async {
    final a = pair.a;
    final b = pair.b;
    // B knows a "jacke" and a "Bier" of its own, with entries.
    final ownJacke = await b.people.createPerson(name: ' jacke');
    final ownBier = await b.people.createSubstance(name: 'BIER');
    final other = await b.people.createPerson(name: 'Kim');
    final before = await b.entries.add(
      personId: ownJacke.id,
      substanceId: ownBier.id,
    );
    await b.entries.add(personId: other.id, substanceId: ownBier.id);

    await a.sync.share(pair.set.id);
    final read = await pair.xb.read(await pair.fileOf(a));
    expect(
      [
        for (final s in read.sameNamed)
          '${s.person ? 'person' : 'thing'} ${s.name} '
              '${s.localId}>${s.sharedId} ${s.localEntries}',
      ],
      [
        'person Jacke ${ownJacke.id}>${pair.jacke.id} 1',
        'thing Bier ${ownBier.id}>${pair.bier.id} 2',
      ],
    );

    // "Jacke" is the same, "Bier" is another one.
    await pair.xb.take(read, same: [read.sameNamed.first]);
    final persons = await b.people.getPersons(includeArchived: true);
    expect([for (final p in persons) p.name]..sort(), [
      'Jacke',
      'Kim',
      'Krille',
    ]);
    final things = await b.people.getSubstances(includeArchived: true);
    expect([for (final t in things) t.name]..sort(), ['BIER', 'Bier']);
    final moved = (await b.entries.getAll()).firstWhere(
      (e) => e.id == before.id,
    );
    expect(moved.personId, pair.jacke.id);
    expect(moved.substanceId, ownBier.id);

    // The moved entry stays private: A never hears of it.
    await pair.send(b, a);
    expect(await pair.entries(a), isEmpty);

    // Asked again, only the open question is left.
    final later = await pair.xb.read(await pair.fileOf(a));
    expect([for (final s in later.sameNamed) s.name], ['Bier']);
  });

  test('not a set file: nothing happens', () async {
    await expectLater(pair.xb.read('{"sets": []}'), throwsFormatException);
    expect(await pair.b.sync.getAllShared(), isEmpty);
  });
}
