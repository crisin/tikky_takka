import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../adaptive/adaptive.dart';
import '../../core/core.dart';
import '../../core/sync/sync_client.dart';
import '../../core/sync/sync_file.dart';
import '../../l10n/formatters.dart';
import '../../l10n/strings.dart';
import '../../theme/theme.dart';
import 'join_sheet.dart';
import 'set_exchange.dart';
import 'sharing_strings.dart';
import 'sharing_widgets.dart';
import 'sync_settings.dart';

/// Keys of the sheet "Teilen" (for tests).
abstract final class ShareSheetKeys {
  static const close = ValueKey('share-sheet-close');
  static const fromNow = ValueKey('share-sheet-from-now');
  static const withEvening = ValueKey('share-sheet-with-evening');
  static const sendFile = ValueKey('share-sheet-send-file');
  static const inviteLink = ValueKey('share-sheet-invite-link');
  static const state = ValueKey('share-sheet-state');
  static const readFile = ValueKey('share-sheet-read-file');
  static const stop = ValueKey('share-sheet-stop');
  static const done = ValueKey('share-sheet-done');
}

/// Opens "Teilen" for [set]: the first time with the question what goes
/// along (draft 6.1), for a shared set with what can be done with it
/// (draft 6.2). What happened is told on [context] once the sheet is
/// closed.
Future<void> showShareSheet(BuildContext context, TrackSet set) async {
  final message = await showAdaptiveSheet<String>(
    context,
    builder: (_) => _ShareSheet(setId: set.id),
  );
  if (message != null && context.mounted) showInfoSnackBar(context, message);
}

/// Picks a set file and takes it in: joins a new set (and makes it the
/// active one) or merges into a known one. With names that exist here
/// already the sheet "Beitreten" asks first.
///
/// Returns what to tell the user, or `null` when nothing happened or the
/// failure was shown already.
Future<String?> importSetFile(BuildContext context, WidgetRef ref) async {
  final service = ref.read(exportServiceProvider);
  final exchange = ref.read(setExchangeProvider);
  try {
    final source = await service.pickSetFile();
    if (source == null) return null;
    final read = await exchange.read(source);
    if (!context.mounted) return null;
    return await _takeIn(context, ref, read);
  } on FormatException {
    if (context.mounted) {
      await showAdaptiveAlert(
        context,
        title: SharingStrings.readFailed,
        message: SharingStrings.notASetFile,
      );
    }
    return null;
  } catch (_) {
    if (context.mounted) {
      await showAdaptiveAlert(
        context,
        title: SharingStrings.readFailed,
        message: Strings.errorGeneric,
      );
    }
    return null;
  }
}

/// Joins a shared set with an invitation link ([text]: the link, or what
/// was pasted around it): fetches the set from its server and takes it in
/// like a file. From then on the set is kept in step by itself.
///
/// Returns what to tell the user, or `null` when nothing happened or the
/// failure was shown already.
Future<String?> joinWithLink(
  BuildContext context,
  WidgetRef ref,
  String text,
) async {
  final service = ref.read(syncServiceProvider);
  final exchange = ref.read(setExchangeProvider);
  Future<void> fail(String message) async {
    if (!context.mounted) return;
    await showAdaptiveAlert(
      context,
      title: SharingStrings.joinFailed,
      message: message,
    );
  }

  final invite = SyncInvite.parse(text);
  if (invite == null) {
    await fail(SharingStrings.notAnInvite);
    return null;
  }
  try {
    final read = await exchange.inspect(
      SyncFile(
        setId: invite.setId,
        secret: invite.secret,
        serverUrl: invite.serverUrl,
        records: await service.fetch(invite),
      ),
      fromLink: true,
    );
    if (!context.mounted) return null;
    return await _takeIn(context, ref, read);
  } catch (error) {
    await fail(switch (SyncService.failureOf(error)) {
      SyncFailure.offline => SharingStrings.serverUnreachable,
      SyncFailure.rejected => SharingStrings.inviteUnknown,
      _ => Strings.errorGeneric,
    });
    return null;
  }
}

/// Takes [read] in, after asking about names that exist here already.
/// `null` when the user cancelled.
Future<String?> _takeIn(
  BuildContext context,
  WidgetRef ref,
  ReadSetFile read,
) async {
  final exchange = ref.read(setExchangeProvider);
  final active = ref.read(activeSetIdProvider.notifier);
  var same = const <SameNamed>[];
  if (read.sameNamed.isNotEmpty) {
    final answer = await showJoinSheet(context, read);
    if (answer == null) return null;
    same = answer;
  }
  final report = await exchange.take(read, same: same);
  if (read.known) return SharingStrings.merged(read.name, report.taken);
  await active.select(read.file.setId);
  return SharingStrings.joined(read.name);
}

class _ShareSheet extends ConsumerStatefulWidget {
  const _ShareSheet({required this.setId});

  final String setId;

  @override
  ConsumerState<_ShareSheet> createState() => _ShareSheetState();
}

class _ShareSheetState extends ConsumerState<_ShareSheet> {
  /// "Heutigen Abend mitgeben"; asked once, before the set is shared.
  bool _withEvening = false;
  bool _busy = false;

  /// How many entries "Heutigen Abend mitgeben" would take along.
  int? _eveningCount;

  int get _eveningStartMs {
    final minutes = ref.read(uiPrefsProvider).dayStartMinutes;
    final now = ref.read(clockProvider).nowMs();
    return logicalDayStartMs(logicalDayOf(now, minutes), minutes);
  }

  @override
  void initState() {
    super.initState();
    _countEvening();
    // Whoever opens the sheet wants to know where things stand.
    unawaited(ref.read(syncRunnerProvider).syncNow(widget.setId));
  }

  Future<void> _countEvening() async {
    final count = await ref
        .read(syncRepositoryProvider)
        .countBoardEntriesFrom(widget.setId, _eveningStartMs);
    if (mounted) setState(() => _eveningCount = count);
  }

  /// Where the share popover is anchored on tablets: the tapped row.
  static Rect? _originOf(BuildContext rowContext) {
    final box = rowContext.findRenderObject();
    if (box is! RenderBox || !box.hasSize) return null;
    return box.localToGlobal(Offset.zero) & box.size;
  }

  Future<void> _send(BuildContext rowContext) async {
    if (_busy) return;
    final sync = ref.read(syncRepositoryProvider);
    final exchange = ref.read(setExchangeProvider);
    final service = ref.read(exportServiceProvider);
    final origin = _originOf(rowContext);
    setState(() => _busy = true);
    final first = await sync.getShared(widget.setId) == null;
    try {
      if (first) {
        await sync.share(
          widget.setId,
          includeEntriesFromMs: _withEvening ? _eveningStartMs : null,
        );
      }
      final file = await exchange.buildFile(widget.setId);
      final delivered = await service.deliver(
        file,
        sharePositionOrigin: origin,
      );
      // Cancelled the first time: nothing has left the device, so the set
      // is not shared either.
      if (!delivered && first) await sync.unshare(widget.setId);
      if (delivered && mounted) _closeWith(SharingStrings.sent);
    } catch (_) {
      if (first) await sync.unshare(widget.setId);
      if (!mounted) return;
      await showAdaptiveAlert(
        context,
        title: SharingStrings.sendFailed,
        message: Strings.errorGeneric,
      );
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  /// Puts the set on the server (the first time) and copies the link that
  /// invites to it.
  Future<void> _invite() async {
    if (_busy) return;
    final sync = ref.read(syncRepositoryProvider);
    final service = ref.read(syncServiceProvider);
    final runner = ref.read(syncRunnerProvider);
    final account = ref.read(syncAccountProvider);
    final base = ref.read(inviteBaseUrlProvider);
    final before = await sync.getShared(widget.setId);
    final first = before == null;
    final rejected =
        runner.statuses[widget.setId]?.failure == SyncFailure.rejected;
    final server = before?.serverUrl ?? account.serverUrl;
    final apiToken = account.apiToken;
    // A set that is on its server needs no account to hand out its link.
    final publish = before?.serverUrl == null || (rejected && apiToken != null);
    if (!mounted) return;
    if (server == null || (publish && apiToken == null)) {
      await showAdaptiveAlert(
        context,
        title: SharingStrings.inviteLink,
        message: SharingStrings.needsServer,
      );
      return;
    }
    setState(() => _busy = true);
    try {
      final shared =
          before ??
          await sync.share(
            widget.setId,
            includeEntriesFromMs: _withEvening ? _eveningStartMs : null,
          );
      if (publish) {
        await service.publish(
          setId: widget.setId,
          server: server,
          apiToken: apiToken!,
        );
        unawaited(runner.syncNow(widget.setId));
      }
      final link = SyncInvite(
        setId: widget.setId,
        secret: shared.secret,
        serverUrl: server,
      ).link(base);
      await Clipboard.setData(ClipboardData(text: link));
      if (mounted) _closeWith(SharingStrings.linkCopied);
    } catch (error) {
      // Nothing has left the device: the set is not shared either.
      if (first) await sync.unshare(widget.setId);
      if (!mounted) return;
      await showAdaptiveAlert(
        context,
        title: SharingStrings.inviteFailed,
        message: _publishFailure(error),
      );
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  static String _publishFailure(Object error) {
    if (error is SyncApiException) {
      if (error.unauthorized) return SharingStrings.tokenRefused;
      if (error.code == 'TIKKY_LIST_EXISTS') return SharingStrings.listTaken;
      if (error.code == 'TIKKY_LIST_LIMIT') return SharingStrings.listLimit;
    }
    return SyncService.failureOf(error) == SyncFailure.offline
        ? SharingStrings.serverUnreachable
        : Strings.errorGeneric;
  }

  /// A snackbar would hide behind the sheet: closing it tells instead.
  void _closeWith(String message) => Navigator.of(context).pop(message);

  Future<void> _read() async {
    if (_busy) return;
    setState(() => _busy = true);
    try {
      final message = await importSetFile(context, ref);
      if (message != null && mounted) _closeWith(message);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _stop(String name) async {
    final confirmed = await showAdaptiveConfirm(
      context,
      title: SharingStrings.stopQuestion(name),
      message: SharingStrings.stopBody,
      confirmLabel: SharingStrings.stop,
      destructive: true,
    );
    if (!confirmed || !mounted) return;
    await ref.read(syncRepositoryProvider).unshare(widget.setId);
    if (mounted) _closeWith(SharingStrings.stopped);
  }

  @override
  Widget build(BuildContext context) {
    final t = context.tikky;
    final set = ref.watch(setProvider(widget.setId));
    final shared = ref.watch(sharedSetsProvider).value?[widget.setId];
    final name = set?.name ?? Strings.sharedSetFallbackName;
    final gap = SizedBox(height: t.space.md);

    Widget label(String text) => Padding(
      padding: EdgeInsets.only(bottom: t.space.sm),
      child: Text(text, style: t.text.caption),
    );
    Widget sendRow(String hint) => Builder(
      builder: (rowContext) => SharingRow(
        key: ShareSheetKeys.sendFile,
        icon: AdaptiveIcons.export(context),
        title: SharingStrings.sendFile,
        subtitle: hint,
        onTap: _busy ? null : () => _send(rowContext),
      ),
    );

    Widget linkRow(String hint) => SharingRow(
      key: ShareSheetKeys.inviteLink,
      icon: AdaptiveIcons.link(context),
      title: SharingStrings.inviteLink,
      subtitle: hint,
      onTap: _busy ? null : _invite,
    );

    final List<Widget> body;
    if (shared == null) {
      final persons = ref.watch(personsByIdProvider);
      final who = [
        for (final id in set?.scenePersonIds ?? const <String>[])
          if (persons[id] != null) persons[id]!.name,
      ];
      final things = set?.sceneSubstanceIds.length ?? 0;
      final since = Fmt.time(_eveningStartMs, use24h: t.prefs.use24h);
      body = [
        SharingSheetHead(
          title: SharingStrings.shareTitle(name),
          subtitle: who.isEmpty && things == 0
              ? SharingStrings.emptyScene
              : [
                  if (who.isNotEmpty) who.join(', '),
                  SharingStrings.things(things),
                ].join(' · '),
          closeKey: ShareSheetKeys.close,
          onClose: () => Navigator.of(context).pop(),
        ),
        gap,
        Text(SharingStrings.shareIntro, style: t.text.caption),
        gap,
        label(SharingStrings.whatGoes),
        SharingRows(
          children: [
            SharingRow(
              key: ShareSheetKeys.fromNow,
              title: SharingStrings.fromNow,
              subtitle: SharingStrings.fromNowHint,
              checked: !_withEvening,
              onTap: () => setState(() => _withEvening = false),
            ),
            SharingRow(
              key: ShareSheetKeys.withEvening,
              title: SharingStrings.withEvening,
              subtitle: SharingStrings.eveningHint(_eveningCount ?? 0, since),
              checked: _withEvening,
              onTap: () => setState(() => _withEvening = true),
            ),
          ],
        ),
        gap,
        label(SharingStrings.how),
        SharingRows(
          children: [
            sendRow(SharingStrings.sendFileFirstHint),
            linkRow(SharingStrings.inviteLinkFirstHint),
          ],
        ),
        gap,
        Text(SharingStrings.notEncrypted, style: t.text.caption),
      ];
    } else {
      body = [
        SharingSheetHead(
          title: SharingStrings.sharedTitle(name),
          subtitle: SharingStrings.sharedSince(
            Fmt.dateTime(shared.sharedSince, use24h: t.prefs.use24h),
          ),
          closeKey: ShareSheetKeys.close,
          onClose: () => Navigator.of(context).pop(),
        ),
        if (shared.serverUrl != null) ...[
          gap,
          SharingRows(children: [_StateRow(setId: widget.setId)]),
        ],
        gap,
        SharingRows(
          children: [
            linkRow(SharingStrings.inviteLinkHint),
            sendRow(SharingStrings.sendFileHint),
            SharingRow(
              key: ShareSheetKeys.readFile,
              icon: AdaptiveIcons.import(context),
              title: SharingStrings.readFile,
              subtitle: SharingStrings.readFileHint,
              onTap: _busy ? null : _read,
            ),
          ],
        ),
        gap,
        Text(SharingStrings.bothWays, style: t.text.caption),
        gap,
        Text(SharingStrings.stopHint, style: t.text.caption),
        gap,
        Row(
          children: [
            SharingDangerButton(
              key: ShareSheetKeys.stop,
              label: SharingStrings.stop,
              onPressed: _busy ? null : () => _stop(name),
            ),
            const Spacer(),
            PillButton(
              key: ShareSheetKeys.done,
              label: Strings.done,
              onPressed: () => Navigator.of(context).pop(),
            ),
          ],
        ),
      ];
    }

    return Center(
      heightFactor: 1,
      child: ConstrainedBox(
        constraints: BoxConstraints(maxWidth: t.sizes.sheetMaxWidth),
        child: SingleChildScrollView(
          padding: EdgeInsets.fromLTRB(
            t.space.page,
            0,
            t.space.page,
            t.space.lg,
          ),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: body,
          ),
        ),
      ),
    );
  }
}

/// "Abgeglichen vor 12 s / Nichts wartet.": where the exchange with the
/// server stands. Only in here; the board shows nothing of it.
class _StateRow extends ConsumerWidget {
  const _StateRow({required this.setId});

  final String setId;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final status = ref.watch(syncStatusesProvider).value?[setId];
    final pending = ref.watch(_pendingProvider(setId)).value ?? 0;
    final clock = ref.watch(clockProvider);
    return ListenableBuilder(
      // The shared ticker keeps "vor 12 s" moving.
      listenable: ref.watch(nowTickerProvider),
      builder: (context, _) {
        final syncedAt = status?.syncedAt;
        final title = switch (status?.failure) {
          SyncFailure.offline => SharingStrings.offline,
          SyncFailure.rejected => SharingStrings.rejected,
          SyncFailure.full => SharingStrings.full,
          SyncFailure.failed => SharingStrings.failed,
          null =>
            syncedAt != null
                ? SharingStrings.syncedAgo(clock.nowMs() - syncedAt)
                : status?.busy ?? false
                ? SharingStrings.syncing
                : SharingStrings.neverSynced,
        };
        return SharingStateRow(
          key: ShareSheetKeys.state,
          title: title,
          subtitle: SharingStrings.waiting(pending),
        );
      },
    );
  }
}

final _pendingProvider = StreamProvider.autoDispose.family<int, String>(
  (ref, setId) => ref.watch(syncRepositoryProvider).watchPendingCount(setId),
);
