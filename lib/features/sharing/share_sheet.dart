import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../adaptive/adaptive.dart';
import '../../core/core.dart';
import '../../l10n/formatters.dart';
import '../../l10n/strings.dart';
import '../../theme/theme.dart';
import 'join_sheet.dart';
import 'set_exchange.dart';
import 'sharing_strings.dart';
import 'sharing_widgets.dart';

/// Keys of the sheet "Teilen" (for tests).
abstract final class ShareSheetKeys {
  static const close = ValueKey('share-sheet-close');
  static const fromNow = ValueKey('share-sheet-from-now');
  static const withEvening = ValueKey('share-sheet-with-evening');
  static const sendFile = ValueKey('share-sheet-send-file');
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
  final active = ref.read(activeSetIdProvider.notifier);
  try {
    final source = await service.pickSetFile();
    if (source == null) return null;
    final read = await exchange.read(source);
    var same = const <SameNamed>[];
    if (read.sameNamed.isNotEmpty) {
      if (!context.mounted) return null;
      final answer = await showJoinSheet(context, read);
      if (answer == null) return null;
      same = answer;
    }
    final report = await exchange.take(read, same: same);
    if (read.known) return SharingStrings.merged(read.name, report.taken);
    await active.select(read.file.setId);
    return SharingStrings.joined(read.name);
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
        SharingRows(children: [sendRow(SharingStrings.sendFileFirstHint)]),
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
        gap,
        SharingRows(
          children: [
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
