import 'package:drift/drift.dart' show driftRuntimeOptions;
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:tikky_takka/app_wiring.dart';
import 'package:tikky_takka/core/core.dart';
import 'package:tikky_takka/core/sync/sync_client.dart';
import 'package:tikky_takka/features/sharing/join_sheet.dart';
import 'package:tikky_takka/features/sharing/share_sheet.dart';
import 'package:tikky_takka/features/sharing/sharing_strings.dart';
import 'package:tikky_takka/features/sharing/sync_settings.dart';
import 'package:tikky_takka/features/tracks/set_switcher.dart';
import 'package:tikky_takka/features/tracks/tracks_strings.dart';

import '../../support/fake_sync_server.dart';
import '../../support/shell_nav.dart';
import '../../support/test_app.dart';
import '../../support/test_env.dart';

const _base = 'https://app.test/tikky/';

class _Harness {
  _Harness(this.tester, this.app, this.server);

  final WidgetTester tester;
  final TestApp app;
  final FakeSyncServer server;

  /// What the app last put on the clipboard.
  String? clipboard;

  /// [account]: this device knows the server and its token already.
  /// [invite]: the app is opened with this invitation (the web app).
  static Future<_Harness> start(
    WidgetTester tester, {
    FakeSyncServer? server,
    bool account = true,
    String? apiToken,
    String? invite,
  }) async {
    final fake = server ?? FakeSyncServer();
    final app = await TestApp.create(
      tester,
      extraOverrides: [
        ...featureWiringOverrides(),
        syncHttpClientProvider.overrideWithValue(fake.client),
        inviteBaseUrlProvider.overrideWithValue(_base),
        pendingInviteProvider.overrideWithValue(invite),
      ],
    );
    if (account) {
      await tester.runAsync(() async {
        await app.settings.setString(
          SettingsKeys.syncServerUrl,
          FakeSyncServer.url,
        );
        await app.settings.setString(
          SettingsKeys.syncApiToken,
          apiToken ?? fake.apiToken,
        );
      });
    }
    final h = _Harness(tester, app, fake);
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
      SystemChannels.platform,
      (call) async {
        if (call.method == 'Clipboard.setData') {
          h.clipboard = (call.arguments as Map)['text'] as String?;
        }
        return null;
      },
    );
    addTearDown(
      () => tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
        SystemChannels.platform,
        null,
      ),
    );
    await app.pumpApp(tester);
    await h.settle();
    h.container;
    return h;
  }

  /// Looked up once: the board is not in the tree behind every page.
  late final ProviderContainer container = ProviderScope.containerOf(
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

  Future<SharedSet?> shared(String setId) =>
      run(() => container.read(syncRepositoryProvider).getShared(setId));
}

/// Another device that has a set on [server] and invites to it.
class _Other {
  _Other(FakeSyncServer server)
    : env = TestEnv(idPrefix: 'b'),
      _server = server {
    service = SyncService(env.sync, SyncClient(server.client));
  }

  final TestEnv env;
  final FakeSyncServer _server;
  late final SyncService service;
  late TrackSet set;
  late Person jacke;
  late Substance bier;

  /// Returns the invitation link.
  Future<String> publish() async {
    set = await env.makeSet('Festival');
    jacke = await env.people.createPerson(name: 'Jacke');
    bier = await env.people.createSubstance(name: 'Bier');
    await env.sets.updateScene(
      set.id,
      personIds: [jacke.id],
      substanceIds: [bier.id],
    );
    final shared = await env.sync.share(set.id);
    await service.publish(
      setId: set.id,
      server: FakeSyncServer.url,
      apiToken: _server.apiToken,
    );
    await env.entries.add(
      personId: jacke.id,
      substanceId: bier.id,
      setId: set.id,
    );
    await service.syncSet(set.id);
    return SyncInvite(
      setId: set.id,
      secret: shared.secret,
      serverUrl: FakeSyncServer.url,
    ).link(_base);
  }
}

void main() {
  setUp(() => driftRuntimeOptions.dontWarnAboutMultipleDatabases = true);

  testWidgets('inviting by link puts the set on the server and copies it', (
    tester,
  ) async {
    final h = await _Harness.start(tester);
    final set = h.activeSet;
    await h.openShare();

    await h.tap(find.byKey(ShareSheetKeys.inviteLink));

    final shared = (await h.shared(set.id))!;
    expect(shared.serverUrl, FakeSyncServer.url);
    expect(h.server.lists.keys, [set.id]);
    final invite = SyncInvite.parse(h.clipboard!)!;
    expect(h.clipboard, startsWith('$_base#join='));
    expect(invite.setId, set.id);
    expect(invite.secret, shared.secret);
    expect(invite.serverUrl, FakeSyncServer.url);
    // The sheet has closed and says what happened.
    expect(find.text(SharingStrings.linkCopied), findsOneWidget);

    // The set went up by itself, and the sheet of the shared set says so.
    await h.settle();
    expect(h.server.lists[set.id]!.records, isNotEmpty);
    // Back to the board: the sheet "Sets" is still open underneath.
    tester
        .state<NavigatorState>(find.byType(Navigator).first)
        .popUntil((route) => route.isFirst);
    await h.settle();
    await h.openShare();
    expect(find.text(SharingStrings.sharedTitle(set.name)), findsOneWidget);
    expect(find.byKey(ShareSheetKeys.state), findsOneWidget);
    expect(find.text(SharingStrings.waiting(0)), findsOneWidget);
    expect(find.textContaining('Abgeglichen vor'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('without server and token the link row says what is missing', (
    tester,
  ) async {
    final h = await _Harness.start(tester, account: false);
    final set = h.activeSet;
    await h.openShare();

    await h.tap(find.byKey(ShareSheetKeys.inviteLink));

    expect(find.text(SharingStrings.needsServer), findsOneWidget);
    expect(await h.shared(set.id), isNull);
    expect(h.server.requests, isEmpty);
    expect(h.clipboard, isNull);
    expect(tester.takeException(), isNull);
  });

  testWidgets('a token the server refuses leaves the set unshared', (
    tester,
  ) async {
    final h = await _Harness.start(tester, apiToken: 'falsch');
    final set = h.activeSet;
    await h.openShare();

    await h.tap(find.byKey(ShareSheetKeys.inviteLink));

    expect(find.text(SharingStrings.tokenRefused), findsOneWidget);
    expect(await h.shared(set.id), isNull);
    expect(h.server.lists, isEmpty);
    expect(h.clipboard, isNull);
    expect(tester.takeException(), isNull);
  });

  testWidgets('a server that cannot be reached leaves the set unshared', (
    tester,
  ) async {
    final h = await _Harness.start(tester);
    final set = h.activeSet;
    h.server.offline = true;
    await h.openShare();

    await h.tap(find.byKey(ShareSheetKeys.inviteLink));

    expect(find.text(SharingStrings.serverUnreachable), findsOneWidget);
    expect(await h.shared(set.id), isNull);
    expect(tester.takeException(), isNull);
  });

  testWidgets('opened with an invitation the app joins the set', (
    tester,
  ) async {
    final server = FakeSyncServer();
    final other = _Other(server);
    addTearDown(other.env.dispose);
    final link = (await tester.runAsync(other.publish))!;

    final h = await _Harness.start(tester, server: server, invite: link);
    await h.settle();

    expect(h.activeSet.id, other.set.id);
    expect(h.activeSet.name, 'Festival');
    expect(find.text(SharingStrings.joined('Festival')), findsOneWidget);
    final shared = (await h.shared(other.set.id))!;
    expect(shared.serverUrl, FakeSyncServer.url);
    final entries = await h.run(
      () => h.container.read(entryRepositoryProvider).getAll(),
    );
    expect(entries, hasLength(1));
    expect(tester.takeException(), isNull);
  });

  testWidgets('joining with a link from the settings; a known name is asked '
      'about first', (tester) async {
    final server = FakeSyncServer();
    final other = _Other(server);
    addTearDown(other.env.dispose);
    final link = (await tester.runAsync(other.publish))!;
    final h = await _Harness.start(tester, server: server, account: false);
    final local = await h.run(
      () => h.container
          .read(peopleRepositoryProvider)
          .createPerson(name: 'jacke'),
    );

    await openSettingsPage(tester);
    await h.settle();
    final tile = find.text(SharingStrings.joinByLink);
    // Built first (the list is lazy), then brought onto the screen.
    await tester.scrollUntilVisible(tile, 200);
    await tester.ensureVisible(tile);
    await h.settle();
    await h.tap(tile);
    await tester.enterText(find.byType(EditableText), 'Komm dazu: $link');
    await h.tap(find.text(SharingStrings.join));

    // Nothing is taken in before the question is answered.
    expect(find.text(SharingStrings.joinTitle('Festival')), findsOneWidget);
    expect(find.text(SharingStrings.fromLink(1)), findsOneWidget);
    expect(await h.shared(other.set.id), isNull);

    await h.tap(find.byKey(JoinSheetKeys.other(local.id)));
    await h.tap(find.byKey(JoinSheetKeys.join));

    expect(await h.shared(other.set.id), isNotNull);
    expect(h.activeSet.id, other.set.id);
    expect(tester.takeException(), isNull);
  });

  testWidgets('a link opened in the running app joins too', (tester) async {
    final server = FakeSyncServer();
    final other = _Other(server);
    addTearDown(other.env.dispose);
    final link = (await tester.runAsync(other.publish))!;
    final h = await _Harness.start(tester, server: server, account: false);

    // What the browser reports when the address changes to the link.
    final route = link.substring(link.indexOf('#') + 1);
    final handled = await tester.binding.handlePushRoute(route);
    await h.settle();

    expect(handled, isTrue);
    expect(h.activeSet.id, other.set.id);
    expect(find.text(SharingStrings.joined('Festival')), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('what is not an invitation is refused with a word', (
    tester,
  ) async {
    final h = await _Harness.start(tester, invite: '#join=kaputt');
    await h.settle();

    expect(find.text(SharingStrings.notAnInvite), findsOneWidget);
    expect(
      await h.run(
        () => h.container.read(syncRepositoryProvider).getAllShared(),
      ),
      isEmpty,
    );
    expect(tester.takeException(), isNull);
  });
}
