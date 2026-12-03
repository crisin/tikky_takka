import 'package:fake_async/fake_async.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:tikky_takka/core/domain/domain.dart';
import 'package:tikky_takka/core/repo/repo.dart';
import 'package:tikky_takka/core/sync/sync_client.dart';
import 'package:tikky_takka/core/sync/sync_invite.dart';
import 'package:tikky_takka/core/sync/sync_service.dart';

import '../../support/fake_sync_server.dart';
import '../../support/test_env.dart';

/// Two devices that share a set through the fake server.
class _Pair {
  _Pair({int pageSize = 500})
    : a = TestEnv(idPrefix: 'a'),
      b = TestEnv(idPrefix: 'b'),
      server = FakeSyncServer(pageSize: pageSize) {
    serviceA = SyncService(a.sync, SyncClient(server.client));
    serviceB = SyncService(b.sync, SyncClient(server.client));
  }

  final TestEnv a;
  final TestEnv b;
  final FakeSyncServer server;
  late final SyncService serviceA;
  late final SyncService serviceB;

  late TrackSet set;
  late Person krille;
  late Substance bier;
  late SharedSet shared;

  /// A has a set with a person and a thing on the board, shares it and
  /// puts it on the server.
  Future<void> publish() async {
    set = await a.makeSet('Abend');
    krille = await a.people.createPerson(name: 'Krille');
    bier = await a.people.createSubstance(name: 'Bier');
    await a.sets.updateScene(
      set.id,
      personIds: [krille.id],
      substanceIds: [bier.id],
    );
    shared = await a.sync.share(set.id);
    await serviceA.publish(
      setId: set.id,
      server: FakeSyncServer.url,
      apiToken: server.apiToken,
    );
    await serviceA.syncSet(set.id);
  }

  SyncInvite get invite => SyncInvite(
    setId: set.id,
    secret: shared.secret,
    serverUrl: FakeSyncServer.url,
  );

  /// B joins with the link.
  Future<void> join() async {
    await b.sync.join(
      setId: invite.setId,
      secret: invite.secret,
      serverUrl: invite.serverUrl,
      records: await serviceB.fetch(invite),
    );
  }

  Future<Entry> add(TestEnv env) =>
      env.entries.add(personId: krille.id, substanceId: bier.id, setId: set.id);

  Future<List<String>> entryIds(TestEnv env) async =>
      [for (final e in await env.entries.getRange(0, 1 << 52)) e.id]..sort();

  Future<void> dispose() async {
    await a.dispose();
    await b.dispose();
  }
}

void main() {
  late _Pair pair;

  setUp(() => pair = _Pair());
  tearDown(() => pair.dispose());

  group('SyncService', () {
    test('publishing sends the whole set and leaves nothing waiting', () async {
      await pair.publish();

      final list = pair.server.lists[pair.set.id]!;
      // The set, a person, a thing and their two places on the board.
      expect(list.records, hasLength(5));
      expect(await pair.a.sync.pendingCount(pair.set.id), 0);
      expect((await pair.a.sync.getShared(pair.set.id))!.pulledSeq, list.head);
    });

    test('joining by link brings the set, the board and the entries', () async {
      await pair.publish();
      await pair.add(pair.a);
      await pair.serviceA.syncSet(pair.set.id);

      await pair.join();

      final set = (await pair.b.sets.getSet(pair.set.id))!;
      expect(set.name, 'Abend');
      expect(set.scenePersonIds, [pair.krille.id]);
      expect(set.sceneSubstanceIds, [pair.bier.id]);
      expect(await pair.entryIds(pair.b), await pair.entryIds(pair.a));
      expect(
        (await pair.b.sync.getShared(pair.set.id))!.serverUrl,
        FakeSyncServer.url,
      );
    });

    test('entries of both devices arrive on the other', () async {
      await pair.publish();
      await pair.join();

      final fromA = await pair.add(pair.a);
      final fromB = await pair.add(pair.b);
      await pair.serviceA.syncSet(pair.set.id);
      await pair.serviceB.syncSet(pair.set.id);
      await pair.serviceA.syncSet(pair.set.id);

      final ids = [fromA.id, fromB.id]..sort();
      expect(await pair.entryIds(pair.a), ids);
      expect(await pair.entryIds(pair.b), ids);
      expect(await pair.a.sync.pendingCount(pair.set.id), 0);
      expect(await pair.b.sync.pendingCount(pair.set.id), 0);
    });

    test('a deleted entry goes on the other device and stays gone', () async {
      await pair.publish();
      await pair.join();
      final entry = await pair.add(pair.a);
      await pair.serviceA.syncSet(pair.set.id);
      await pair.serviceB.syncSet(pair.set.id);
      expect(await pair.entryIds(pair.b), [entry.id]);

      pair.b.clock.advanceMs(1000);
      await pair.b.entries.delete(entry.id);
      await pair.serviceB.syncSet(pair.set.id);
      await pair.serviceA.syncSet(pair.set.id);
      await pair.serviceB.syncSet(pair.set.id);

      expect(await pair.entryIds(pair.a), isEmpty);
      expect(await pair.entryIds(pair.b), isEmpty);
    });

    test('without the server nothing is lost: it goes out later', () async {
      await pair.publish();
      await pair.join();

      pair.server.offline = true;
      final entry = await pair.add(pair.b);
      await expectLater(
        pair.serviceB.syncSet(pair.set.id),
        throwsA(
          predicate(
            (Object e) => SyncService.failureOf(e) == SyncFailure.offline,
          ),
        ),
      );
      expect(await pair.b.sync.pendingCount(pair.set.id), greaterThan(0));

      pair.server.offline = false;
      await pair.serviceB.syncSet(pair.set.id);
      await pair.serviceA.syncSet(pair.set.id);

      expect(await pair.b.sync.pendingCount(pair.set.id), 0);
      expect(await pair.entryIds(pair.a), [entry.id]);
    });

    test('more than one page is fetched and sent in full', () async {
      await pair.dispose();
      pair = _Pair(pageSize: 3);
      await pair.publish();
      for (var i = 0; i < 8; i++) {
        await pair.add(pair.a);
      }
      await pair.serviceA.syncSet(pair.set.id);

      await pair.join();
      await pair.serviceB.syncSet(pair.set.id);

      expect(await pair.entryIds(pair.b), hasLength(8));
      expect(
        (await pair.b.sync.getShared(pair.set.id))!.pulledSeq,
        pair.server.lists[pair.set.id]!.head,
      );
    });

    test('a set shared by file moves to the server with the link', () async {
      pair.set = await pair.a.makeSet('Abend');
      pair.krille = await pair.a.people.createPerson(name: 'Krille');
      pair.bier = await pair.a.people.createSubstance(name: 'Bier');
      await pair.a.sets.updateScene(
        pair.set.id,
        personIds: [pair.krille.id],
        substanceIds: [pair.bier.id],
      );
      pair.shared = await pair.a.sync.share(pair.set.id);
      // By file first: B has the set, neither knows a server.
      await pair.b.sync.join(
        setId: pair.set.id,
        secret: pair.shared.secret,
        records: await pair.a.sync.records(pair.set.id),
      );
      final fromB = await pair.add(pair.b);

      await pair.serviceA.publish(
        setId: pair.set.id,
        server: FakeSyncServer.url,
        apiToken: pair.server.apiToken,
      );
      await pair.serviceA.syncSet(pair.set.id);
      await pair.join();
      await pair.serviceB.syncSet(pair.set.id);
      await pair.serviceA.syncSet(pair.set.id);

      expect(await pair.entryIds(pair.a), [fromB.id]);
      expect(await pair.b.sync.pendingCount(pair.set.id), 0);
    });

    test('a list made anew on the server gets everything again', () async {
      await pair.publish();
      await pair.add(pair.a);
      await pair.serviceA.syncSet(pair.set.id);
      final before = pair.server.lists[pair.set.id]!.records.length;

      pair.server.lists.remove(pair.set.id);
      await expectLater(
        pair.serviceA.syncSet(pair.set.id),
        throwsA(
          predicate(
            (Object e) => SyncService.failureOf(e) == SyncFailure.rejected,
          ),
        ),
      );
      await pair.serviceA.publish(
        setId: pair.set.id,
        server: FakeSyncServer.url,
        apiToken: pair.server.apiToken,
      );
      await pair.serviceA.syncSet(pair.set.id);

      expect(pair.server.lists[pair.set.id]!.records, hasLength(before));
    });

    test('publishing needs the right account', () async {
      pair.set = await pair.a.makeSet('Abend');
      await pair.a.sync.share(pair.set.id);

      await expectLater(
        pair.serviceA.publish(
          setId: pair.set.id,
          server: FakeSyncServer.url,
          apiToken: 'falsch',
        ),
        throwsA(isA<SyncApiException>()),
      );
      expect((await pair.a.sync.getShared(pair.set.id))!.serverUrl, isNull);
    });

    test('a link to a list the server does not know is refused', () async {
      await pair.publish();
      final wrong = SyncInvite(
        setId: pair.set.id,
        secret: '${pair.shared.secret}x',
        serverUrl: FakeSyncServer.url,
      );

      await expectLater(
        pair.serviceB.fetch(wrong),
        throwsA(
          predicate(
            (Object e) => SyncService.failureOf(e) == SyncFailure.rejected,
          ),
        ),
      );
    });
  });

  group('SyncRunner', () {
    /// Runs [body] with a runner for device A on fake time.
    void run(Future<void> Function(FakeAsync async, SyncRunner runner) body) {
      fakeAsync((async) {
        late SyncRunner runner;
        var done = false;
        () async {
          await pair.publish();
          runner = SyncRunner(pair.serviceA, pair.a.sync, pair.a.clock)
            ..start();
          await body(async, runner);
          runner.dispose();
          done = true;
        }();
        for (var i = 0; i < 6000 && !done; i++) {
          async.flushMicrotasks();
          async.elapse(const Duration(milliseconds: 50));
        }
        expect(done, isTrue, reason: 'the test body did not finish');
      });
    }

    /// Fake time passes while the body waits: the loop above moves it.
    Future<void> wait(FakeAsync async, Duration time) =>
        Future<void>.delayed(time + const Duration(milliseconds: 60));

    test('a change goes out two seconds later, not before', () {
      run((async, runner) async {
        await wait(async, const Duration(seconds: 1));
        final before = pair.server.syncCalls;

        await pair.add(pair.a);
        await wait(async, const Duration(seconds: 1));
        expect(pair.server.syncCalls, before);
        expect(await pair.a.sync.pendingCount(pair.set.id), greaterThan(0));

        await wait(async, const Duration(seconds: 2));
        expect(await pair.a.sync.pendingCount(pair.set.id), 0);
        expect(runner.statuses[pair.set.id]?.failure, isNull);
        expect(runner.statuses[pair.set.id]?.syncedAt, isNotNull);
      });
    });

    test('the open set is asked every ten seconds, others are not', () {
      run((async, runner) async {
        await wait(async, const Duration(seconds: 1));
        final idle = pair.server.syncCalls;
        await wait(async, const Duration(seconds: 30));
        expect(pair.server.syncCalls, idle);

        runner.openSetId = pair.set.id;
        await wait(async, const Duration(seconds: 31));
        expect(pair.server.syncCalls, idle + 3);

        runner.foreground = false;
        final paused = pair.server.syncCalls;
        await wait(async, const Duration(seconds: 30));
        expect(pair.server.syncCalls, paused);

        runner.foreground = true;
        await wait(async, const Duration(milliseconds: 100));
        expect(pair.server.syncCalls, paused + 1);
      });
    });

    test('after a failure the next try waits, then catches up', () {
      run((async, runner) async {
        await wait(async, const Duration(seconds: 1));
        pair.server.offline = true;
        await pair.add(pair.a);
        await wait(async, const Duration(seconds: 3));
        expect(runner.statuses[pair.set.id]?.failure, SyncFailure.offline);

        pair.server.offline = false;
        await wait(async, const Duration(seconds: 5));
        expect(await pair.a.sync.pendingCount(pair.set.id), greaterThan(0));

        await wait(async, const Duration(seconds: 6));
        expect(await pair.a.sync.pendingCount(pair.set.id), 0);
        expect(runner.statuses[pair.set.id]?.failure, isNull);
      });
    });
  });
}
