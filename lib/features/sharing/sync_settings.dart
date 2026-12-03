import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../adaptive/adaptive.dart';
import '../../core/core.dart';
import 'share_sheet.dart';
import 'sharing_strings.dart';

/// The account this device creates the lists of shared sets with: the
/// server and the personal API token there. Both stay on the device.
@immutable
final class SyncAccount {
  const SyncAccount({this.serverUrl, this.apiToken});

  final String? serverUrl;
  final String? apiToken;

  /// Both are there: this device can invite by link.
  bool get complete => serverUrl != null && apiToken != null;
}

class SyncAccountController extends Notifier<SyncAccount> {
  @override
  SyncAccount build() {
    final store = ref.watch(settingsStoreProvider);
    String? read(String key) {
      final value = store.getString(key);
      return value == null || value.isEmpty ? null : value;
    }

    return SyncAccount(
      serverUrl: read(SettingsKeys.syncServerUrl),
      apiToken: read(SettingsKeys.syncApiToken),
    );
  }

  /// [serverUrl] in its stored form (see `normalizeServerUrl`); `null`
  /// removes it.
  Future<void> setServerUrl(String? serverUrl) =>
      _write(SettingsKeys.syncServerUrl, serverUrl);

  Future<void> setApiToken(String? apiToken) =>
      _write(SettingsKeys.syncApiToken, apiToken);

  Future<void> _write(String key, String? value) async {
    final store = ref.read(settingsStoreProvider);
    if (value == null || value.isEmpty) {
      await store.remove(key);
    } else {
      await store.setString(key, value);
    }
    ref.invalidateSelf();
  }
}

final syncAccountProvider =
    NotifierProvider<SyncAccountController, SyncAccount>(
      SyncAccountController.new,
    );

/// Where the web app lives: the address an invitation link opens.
const publicWebAppUrl = 'https://crisin.github.io/tikky_takka/';

/// The address invitation links start with. In the browser the app's own
/// address, so a link made on a test build opens that build.
final inviteBaseUrlProvider = Provider<String>((ref) {
  if (!kIsWeb) return publicWebAppUrl;
  final here = Uri.base;
  return '${here.origin}${here.path}';
});

/// An invitation the app was opened with (the web app, from a link);
/// taken in once the app is up.
final pendingInviteProvider = Provider<String?>((ref) => null);

/// The rows of "Einstellungen → Daten" for sharing: joining with a link,
/// and the server and token this device invites with.
List<Widget> syncSettingsTiles(BuildContext context) => const [
  SyncJoinTile(),
  SyncServerTile(),
  SyncTokenTile(),
];

class SyncJoinTile extends ConsumerWidget {
  const SyncJoinTile({super.key = const ValueKey('settings.sync.join')});

  Future<void> _join(BuildContext context, WidgetRef ref) async {
    final text = await showAdaptiveTextPrompt(
      context,
      title: SharingStrings.pasteLink,
      confirmLabel: SharingStrings.join,
    );
    if (text == null || !context.mounted) return;
    final message = await joinWithLink(context, ref, text);
    if (message != null && context.mounted) showInfoSnackBar(context, message);
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) => AdaptiveTile(
    leading: Icon(AdaptiveIcons.link(context)),
    title: SharingStrings.joinByLink,
    subtitle: SharingStrings.joinByLinkHint,
    onTap: () => _join(context, ref),
  );
}

class SyncServerTile extends ConsumerWidget {
  const SyncServerTile({super.key = const ValueKey('settings.sync.server')});

  Future<void> _edit(BuildContext context, WidgetRef ref) async {
    final text = await showAdaptiveTextPrompt(
      context,
      title: SharingStrings.serverPrompt,
      initialValue: ref.read(syncAccountProvider).serverUrl,
      hint: 'https://',
      allowEmpty: true,
    );
    if (text == null) return;
    final notifier = ref.read(syncAccountProvider.notifier);
    if (text.isEmpty) return notifier.setServerUrl(null);
    final url = normalizeServerUrl(text);
    if (url == null) {
      if (context.mounted) {
        await showAdaptiveAlert(
          context,
          title: SharingStrings.server,
          message: SharingStrings.serverInvalid,
        );
      }
      return;
    }
    await notifier.setServerUrl(url);
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final server = ref.watch(syncAccountProvider).serverUrl;
    return AdaptiveTile(
      title: SharingStrings.server,
      subtitle: server == null ? null : Uri.parse(server).host,
      value: server == null ? SharingStrings.serverNone : null,
      onTap: () => _edit(context, ref),
    );
  }
}

class SyncTokenTile extends ConsumerWidget {
  const SyncTokenTile({super.key = const ValueKey('settings.sync.token')});

  Future<void> _edit(BuildContext context, WidgetRef ref) async {
    // The stored token is never shown again; saving an empty field
    // removes it.
    final text = await showAdaptiveTextPrompt(
      context,
      title: SharingStrings.token,
      allowEmpty: true,
    );
    if (text == null) return;
    await ref.read(syncAccountProvider.notifier).setApiToken(text);
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final token = ref.watch(syncAccountProvider).apiToken;
    return AdaptiveTile(
      title: SharingStrings.token,
      subtitle: SharingStrings.tokenHint,
      value: token == null ? SharingStrings.tokenNone : SharingStrings.tokenSet,
      onTap: () => _edit(context, ref),
    );
  }
}
