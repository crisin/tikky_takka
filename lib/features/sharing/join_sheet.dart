import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../adaptive/adaptive.dart';
import '../../core/core.dart';
import '../../l10n/strings.dart';
import '../../theme/theme.dart';
import '../protocol/entry_edit_sheet.dart' show SheetChip;
import 'set_exchange.dart';
import 'sharing_strings.dart';
import 'sharing_widgets.dart';

/// Keys of the sheet "Beitreten" (for tests).
abstract final class JoinSheetKeys {
  static const cancel = ValueKey('join-sheet-cancel');
  static const join = ValueKey('join-sheet-join');
  static ValueKey<String> same(String localId) =>
      ValueKey('join-sheet-same-$localId');
  static ValueKey<String> other(String localId) =>
      ValueKey('join-sheet-other-$localId');
}

/// Asks, for every name of [read] that exists on this device already,
/// whether it is the same person or thing (draft 6.3).
///
/// Returns the ones answered with "the same" (maybe none), or `null` when
/// the user cancelled: then nothing may be taken in.
Future<List<SameNamed>?> showJoinSheet(BuildContext context, ReadSetFile read) {
  return showAdaptiveSheet<List<SameNamed>>(
    context,
    builder: (_) => _JoinSheet(read: read),
  );
}

class _JoinSheet extends ConsumerStatefulWidget {
  const _JoinSheet({required this.read});

  final ReadSetFile read;

  @override
  ConsumerState<_JoinSheet> createState() => _JoinSheetState();
}

class _JoinSheetState extends ConsumerState<_JoinSheet> {
  /// Local id -> "the same". Nothing is chosen in advance: moving entries
  /// over cannot be taken back.
  final _answers = <String, bool>{};

  void _answer(SameNamed hit, {required bool same}) {
    ref.read(hapticsProvider).selection();
    setState(() => _answers[hit.localId] = same);
  }

  @override
  Widget build(BuildContext context) {
    final t = context.tikky;
    final read = widget.read;
    final hits = read.sameNamed;
    final open = [
      for (final h in hits)
        if (!_answers.containsKey(h.localId)) h,
    ].length;
    final gap = SizedBox(height: t.space.md);

    TextSpan lead(String lead, String body) => TextSpan(
      children: [
        TextSpan(
          text: lead,
          style: t.text.caption.copyWith(
            color: t.colors.text,
            fontWeight: t.text.labelStrong.fontWeight,
          ),
        ),
        TextSpan(text: body),
      ],
    );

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
            children: [
              SharingSheetHead(
                title: read.known
                    ? SharingStrings.mergeTitle(read.name)
                    : SharingStrings.joinTitle(read.name),
                subtitle: read.fromLink
                    ? SharingStrings.fromLink(read.file.entryCount)
                    : SharingStrings.fromFile(read.file.entryCount),
                closeLabel: Strings.cancel,
                closeKey: JoinSheetKeys.cancel,
                onClose: () => Navigator.of(context).pop(),
              ),
              gap,
              Semantics(
                header: true,
                child: Text(
                  SharingStrings.namesKnown(hits.length),
                  style: t.text.headline,
                ),
              ),
              SizedBox(height: t.space.xxs),
              Text(SharingStrings.sameQuestion, style: t.text.caption),
              gap,
              SharingRows(
                children: [
                  for (final hit in hits)
                    _HitRow(
                      hit: hit,
                      answer: _answers[hit.localId],
                      onAnswer: (same) => _answer(hit, same: same),
                    ),
                ],
              ),
              gap,
              Text.rich(
                lead(SharingStrings.sameLead, SharingStrings.sameBody),
                style: t.text.caption,
              ),
              SizedBox(height: t.space.sm),
              Text.rich(
                lead(SharingStrings.otherLead, SharingStrings.otherBody),
                style: t.text.caption,
              ),
              gap,
              Row(
                children: [
                  Expanded(
                    child: open == 0
                        ? const SizedBox.shrink()
                        : Semantics(
                            liveRegion: true,
                            child: Text(
                              SharingStrings.open(open),
                              style: t.text.caption,
                            ),
                          ),
                  ),
                  SizedBox(width: t.space.sm),
                  PillButton(
                    key: JoinSheetKeys.join,
                    label: read.known
                        ? SharingStrings.merge
                        : SharingStrings.join,
                    onPressed: open > 0
                        ? null
                        : () => Navigator.of(context).pop([
                            for (final h in hits)
                              if (_answers[h.localId] ?? false) h,
                          ]),
                  ),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// "J  Jacke / 12 Einträge   [Dieselbe] [Andere]".
class _HitRow extends ConsumerWidget {
  const _HitRow({
    required this.hit,
    required this.answer,
    required this.onAnswer,
  });

  final SameNamed hit;

  /// `null`: not answered yet.
  final bool? answer;
  final ValueChanged<bool> onAnswer;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final t = context.tikky;
    final int? color = hit.person
        ? ref.watch(personsByIdProvider)[hit.localId]?.color
        : ref.watch(substancesByIdProvider)[hit.localId]?.color;
    final roles = color == null ? null : t.roles(Color(color));
    final initial = hit.name.isEmpty
        ? ''
        : hit.name.characters.first.toUpperCase();
    return Padding(
      padding: EdgeInsets.symmetric(
        horizontal: t.space.md,
        vertical: t.space.sm,
      ),
      child: Row(
        children: [
          // A person in a circle, a thing in a rounded square: the shape
          // tells them apart, not only the colour.
          ExcludeSemantics(
            child: Container(
              width: t.sizes.personAvatar,
              height: t.sizes.personAvatar,
              alignment: Alignment.center,
              decoration: BoxDecoration(
                color: roles?.solid ?? t.colors.textMuted,
                borderRadius: hit.person ? t.radii.pillAll : t.radii.smallAll,
              ),
              child: Text(
                initial,
                style: t.text.laneLabel.copyWith(
                  color: roles?.on ?? t.onColor(t.colors.textMuted),
                ),
              ),
            ),
          ),
          SizedBox(width: t.space.md),
          Expanded(
            child: Semantics(
              label: SharingStrings.rowSemantics(
                hit.name,
                hit.localEntries,
                person: hit.person,
              ),
              excludeSemantics: true,
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    hit.name,
                    style: t.text.rowValue,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                  ),
                  Text(
                    SharingStrings.localEntries(hit.localEntries),
                    style: t.text.caption,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                  ),
                ],
              ),
            ),
          ),
          SizedBox(width: t.space.sm),
          SheetChip(
            key: JoinSheetKeys.same(hit.localId),
            label: hit.person
                ? SharingStrings.samePerson
                : SharingStrings.sameThing,
            semanticLabel:
                '${hit.name}: ${hit.person ? SharingStrings.samePerson : SharingStrings.sameThing}',
            selected: answer ?? false,
            onTap: () => onAnswer(true),
          ),
          SizedBox(width: t.space.xs),
          SheetChip(
            key: JoinSheetKeys.other(hit.localId),
            label: hit.person
                ? SharingStrings.otherPerson
                : SharingStrings.otherThing,
            semanticLabel:
                '${hit.name}: ${hit.person ? SharingStrings.otherPerson : SharingStrings.otherThing}',
            selected: answer == false,
            onTap: () => onAnswer(false),
          ),
        ],
      ),
    );
  }
}
