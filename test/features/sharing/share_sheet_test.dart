import 'dart:convert';

import 'package:drift/drift.dart' show driftRuntimeOptions;
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:tikky_takka/app_wiring.dart';
import 'package:tikky_takka/core/core.dart';
import 'package:tikky_takka/core/services/export_service_impl.dart';
import 'package:tikky_takka/core/sync/sync_file.dart';
import 'package:tikky_takka/features/sharing/join_sheet.dart';
import 'package:tikky_takka/features/sharing/set_exchange.dart';
import 'package:tikky_takka/features/sharing/share_sheet.dart';
import 'package:tikky_takka/features/sharing/sharing_strings.dart';
import 'package:tikky_takka/features/tracks/set_switcher.dart';
import 'package:tikky_takka/features/tracks/tracks_strings.dart';
import 'package:tikky_takka/l10n/strings.dart';

import '../../support/test_app.dart';
import '../../support/test_env.dart';

/// Stands in for the share sheet and the file dialog of the OS.
class _Delivery implements ExportDelivery {
  final List<ExportFile> delivered = [];
  bool accept = true;
  String? setFile;

  @override
  Future<bool> deliver(ExportFile file, {Rect? sharePositionOrigin}) async {
    if (accept) delivered.add(file);
    return accept;
  }

  @override
  Future<String?> pickJsonFile() async => null;

  @override
  Future<String?> pickSetFile() async => setFile;
}

class _Harness {
  _Harness(this.tester, this.app, this.delivery);

  final WidgetTester tester;
  final TestApp app;
  final _Delivery delivery;

  static Future<_Harness> start(WidgetTester tester) async {
    final delivery = _Delivery();
    final app = await TestApp.create(
      tester,
      extraOverrides: featureWiringOverrides(exportDelivery: delivery),
    );
    await app.pumpApp(tester);
    return _Harness(tester, app, delivery);
  }

  ProviderContainer get container => ProviderScope.containerOf(
    tester.element(find.byType(SetSwitcherButton, skipOffstage: false)),
  );

  TrackSet get activeSet => container.read(activeSetProvider)!;

  Future<T> run<T>(Future<T> Function() body) async {
    final result = await tester.runAsync(body);
    await settle();
    return result as T;
  }

  Future<void> settle() async {
    await app.settle(tester);
    await tester.pump(const Duration(milliseconds: 500));
    await app.settle(tester);
  }

  Future<void> tap(Finder finder) async {
    await tester.tap(finder);
    await settle();
  }

  /// "Sets" -> options of the active set -> "Teilen".
  Future<void> openShare() async {
    await tap(find.byType(SetSwitcherButton));
    await tap(find.byTooltip('${TracksStrings.setOptions}: ${activeSet.name}'));
    await tap(find.text(SharingStrings.share));
  }

  Future<bool> isShared(String setId) async =>
      await run(
        () => container.read(syncRepositoryProvider).getShared(setId),
      ) !=
      null;
}

void main() {
  // The app and a second device each have a database of their own.
  setUp(() => driftRuntimeOptions.dontWarnAboutMultipleDatabases = true);

  testWidgets('sharing for the first time sends a file of the set', (
    tester,
  ) async {
    final h = await _Harness.start(tester);
    final set = h.activeSet;
    await h.openShare();

    expect(find.text(SharingStrings.shareTitle(set.name)), findsOneWidget);
    expect(find.text(SharingStrings.fromNow), findsOneWidget);
    expect(find.text(SharingStrings.withEvening), findsOneWidget);
    expect(find.text(SharingStrings.notEncrypted), findsOneWidget);
    // Looking at the sheet shares nothing.
    expect(await h.isShared(set.id), isFalse);

    await h.tap(find.byKey(ShareSheetKeys.sendFile));

    expect(h.delivery.delivered, hasLength(1));
    final file = h.delivery.delivered.single;
    expect(file.fileName, SyncFile.fileName(set.name));
    final decoded = SyncFile.decode(utf8.decode(file.bytes));
    expect(decoded.setId, set.id);
    expect(decoded.setName, set.name);
    expect(await h.isShared(set.id), isTrue);
    // The sheet has closed and says what happened.
    expect(find.text(SharingStrings.shareTitle(set.name)), findsNothing);
    expect(find.text(SharingStrings.sent), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('cancelled the first time: the set is not shared', (
    tester,
  ) async {
    final h = await _Harness.start(tester);
    final set = h.activeSet;
    h.delivery.accept = false;
    await h.openShare();
    await h.tap(find.byKey(ShareSheetKeys.sendFile));

    expect(await h.isShared(set.id), isFalse);
    // Still the first sheet, for another try.
    expect(find.text(SharingStrings.shareTitle(set.name)), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('"Heutigen Abend mitgeben" takes the entries of today along', (
    tester,
  ) async {
    final h = await _Harness.start(tester);
    final set = h.activeSet;
    final entry = await h.run(() async {
      final people = h.container.read(peopleRepositoryProvider);
      final kim = await people.createPerson(name: 'Kim');
      final tee = await people.createSubstance(name: 'Tee');
      await h.container
          .read(setRepositoryProvider)
          .updateScene(set.id, personIds: [kim.id], substanceIds: [tee.id]);
      return h.container
          .read(entryRepositoryProvider)
          .add(personId: kim.id, substanceId: tee.id);
    });
    await h.openShare();
    expect(find.textContaining('1 Eintrag seit'), findsOneWidget);

    await h.tap(find.byKey(ShareSheetKeys.withEvening));
    await h.tap(find.byKey(ShareSheetKeys.sendFile));

    final decoded = SyncFile.decode(
      utf8.decode(h.delivery.delivered.single.bytes),
    );
    expect(
      [
        for (final r in decoded.records)
          if (r.kind == 'entry') r.id,
      ],
      [entry.id],
    );
    expect(tester.takeException(), isNull);
  });

  testWidgets('a shared set shows it and can stop being shared', (
    tester,
  ) async {
    final h = await _Harness.start(tester);
    final set = h.activeSet;
    await h.run(() => h.container.read(syncRepositoryProvider).share(set.id));

    // The word under the title, not only a sign.
    expect(find.textContaining(SharingStrings.shared), findsOneWidget);

    await h.openShare();
    expect(find.text(SharingStrings.sharedTitle(set.name)), findsOneWidget);
    expect(find.byKey(ShareSheetKeys.readFile), findsOneWidget);
    expect(find.text(SharingStrings.fromNow), findsNothing);

    await h.tap(find.byKey(ShareSheetKeys.stop));
    expect(find.text(SharingStrings.stopQuestion(set.name)), findsOneWidget);
    await h.tap(find.text(SharingStrings.stop).last);

    expect(await h.isShared(set.id), isFalse);
    expect(find.text(SharingStrings.stopped), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('reading a file joins; a known name is asked about first', (
    tester,
  ) async {
    final h = await _Harness.start(tester);
    final own = h.activeSet;

    // Another device with a set "Festival", "Jacke" on its board.
    final other = TestEnv(idPrefix: 'other');
    addTearDown(other.dispose);
    final (festival, jacke, source) = (await tester.runAsync(() async {
      final festival = await other.makeSet('Festival');
      final jacke = await other.people.createPerson(name: 'Jacke');
      final bier = await other.people.createSubstance(name: 'Bier');
      await other.sets.updateScene(
        festival.id,
        personIds: [jacke.id],
        substanceIds: [bier.id],
      );
      await other.sync.share(festival.id);
      await other.entries.add(
        personId: jacke.id,
        substanceId: bier.id,
        setId: festival.id,
      );
      final file = await SetExchange(other.sync).buildFile(festival.id);
      return (festival, jacke, utf8.decode(file.bytes));
    }))!;

    // Here "Jacke" exists already, with an entry.
    final ownJacke = await h.run(() async {
      final people = h.container.read(peopleRepositoryProvider);
      final p = await people.createPerson(name: 'Jacke');
      final s = await people.createSubstance(name: 'Wasser');
      await h.container
          .read(entryRepositoryProvider)
          .add(personId: p.id, substanceId: s.id);
      await h.container.read(syncRepositoryProvider).share(own.id);
      return p;
    });

    h.delivery.setFile = source;
    await h.openShare();
    await h.tap(find.byKey(ShareSheetKeys.readFile));

    expect(find.text(SharingStrings.joinTitle('Festival')), findsOneWidget);
    expect(find.text(SharingStrings.namesKnown(1)), findsOneWidget);
    expect(find.text(SharingStrings.open(1)), findsOneWidget);

    // Not answered: "Beitreten" does nothing.
    await h.tap(find.byKey(JoinSheetKeys.join));
    expect(find.text(SharingStrings.joinTitle('Festival')), findsOneWidget);
    expect(h.activeSet.id, own.id);

    await h.tap(find.byKey(JoinSheetKeys.same(ownJacke.id)));
    expect(find.text(SharingStrings.open(1)), findsNothing);
    await h.tap(find.byKey(JoinSheetKeys.join));

    // Joined, and the new set is the active one.
    expect(h.activeSet.id, festival.id);
    expect(h.activeSet.name, 'Festival');
    expect(find.text(SharingStrings.joined('Festival')), findsOneWidget);
    final persons = await h.run(
      () => h.container
          .read(peopleRepositoryProvider)
          .getPersons(includeArchived: true),
    );
    expect(
      [
        for (final p in persons)
          if (p.name == 'Jacke') p.id,
      ],
      [jacke.id],
    );
    final entries = await h.run(
      () => h.container.read(entryRepositoryProvider).getAll(),
    );
    expect(entries, hasLength(2));
    expect({for (final e in entries) e.personId}, {jacke.id});
    expect(tester.takeException(), isNull);
  });

  testWidgets('cancelling the question takes nothing in', (tester) async {
    final h = await _Harness.start(tester);
    final own = h.activeSet;
    final other = TestEnv(idPrefix: 'other');
    addTearDown(other.dispose);
    final source = (await tester.runAsync(() async {
      final festival = await other.makeSet('Festival');
      final jacke = await other.people.createPerson(name: 'Jacke');
      await other.sets.updateScene(
        festival.id,
        personIds: [jacke.id],
        substanceIds: const [],
      );
      await other.sync.share(festival.id);
      final file = await SetExchange(other.sync).buildFile(festival.id);
      return utf8.decode(file.bytes);
    }))!;
    await h.run(() async {
      await h.container
          .read(peopleRepositoryProvider)
          .createPerson(name: 'Jacke');
      await h.container.read(syncRepositoryProvider).share(own.id);
    });

    h.delivery.setFile = source;
    await h.openShare();
    await h.tap(find.byKey(ShareSheetKeys.readFile));
    await h.tap(find.byKey(JoinSheetKeys.cancel));

    final shared = await h.run(
      () => h.container.read(syncRepositoryProvider).getAllShared(),
    );
    expect([for (final s in shared) s.setId], [own.id]);
    expect(h.activeSet.id, own.id);
    expect(tester.takeException(), isNull);
  });

  testWidgets('a file that is no set file is refused with a word', (
    tester,
  ) async {
    final h = await _Harness.start(tester);
    final own = h.activeSet;
    await h.run(() => h.container.read(syncRepositoryProvider).share(own.id));
    h.delivery.setFile = '{"schemaVersion": 3}';
    await h.openShare();
    await h.tap(find.byKey(ShareSheetKeys.readFile));

    expect(find.text(SharingStrings.notASetFile), findsOneWidget);
    await h.tap(find.text(Strings.ok));
    expect(find.text(SharingStrings.sharedTitle(own.name)), findsOneWidget);
    expect(tester.takeException(), isNull);
  });
}
