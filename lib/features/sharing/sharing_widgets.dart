import 'package:flutter/material.dart';

import '../../adaptive/adaptive.dart';
import '../../l10n/strings.dart';
import '../../theme/theme.dart';

/// The head of a sharing sheet: title, a line below it, "Schließen".
class SharingSheetHead extends StatelessWidget {
  const SharingSheetHead({
    required this.title,
    required this.subtitle,
    required this.onClose,
    this.closeLabel = Strings.close,
    this.closeKey,
    super.key,
  });

  final String title;
  final String subtitle;
  final VoidCallback onClose;
  final String closeLabel;
  final Key? closeKey;

  @override
  Widget build(BuildContext context) {
    final t = context.tikky;
    return Row(
      children: [
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Semantics(
                header: true,
                child: Text(
                  title,
                  style: t.text.sheetTitle,
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                ),
              ),
              SizedBox(height: t.space.xxs),
              Text(subtitle, style: t.text.caption),
            ],
          ),
        ),
        SizedBox(width: t.space.sm),
        HeaderRoundButton(
          key: closeKey,
          icon: AdaptiveIcons.close(context),
          label: closeLabel,
          color: t.colors.background,
          onPressed: onClose,
        ),
      ],
    );
  }
}

/// The box around the rows of a sheet, with hairlines between them.
class SharingRows extends StatelessWidget {
  const SharingRows({required this.children, super.key});

  final List<Widget> children;

  @override
  Widget build(BuildContext context) {
    final t = context.tikky;
    return DecoratedBox(
      decoration: BoxDecoration(
        color: t.colors.background,
        borderRadius: t.radii.smallAll,
        border: t.sizes.hairline > 0
            ? Border.all(color: t.colors.border, width: t.sizes.hairline)
            : null,
      ),
      child: ClipRRect(
        borderRadius: t.radii.smallAll,
        child: Material(
          type: MaterialType.transparency,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              for (var i = 0; i < children.length; i++) ...[
                if (i > 0)
                  Divider(
                    height: t.sizes.hairline,
                    thickness: t.sizes.hairline,
                    color: t.colors.border,
                  ),
                children[i],
              ],
            ],
          ),
        ),
      ),
    );
  }
}

/// One row of [SharingRows]: an optional icon, a name with a line below
/// it, and at the end a chevron (an action) or a tick (a choice).
class SharingRow extends StatelessWidget {
  const SharingRow({
    required this.title,
    required this.subtitle,
    required this.onTap,
    this.icon,
    this.checked,
    super.key,
  });

  final String title;
  final String subtitle;
  final VoidCallback? onTap;
  final IconData? icon;

  /// `null`: an action with a chevron. Otherwise one of a group of
  /// choices: ticked or not.
  final bool? checked;

  @override
  Widget build(BuildContext context) {
    final t = context.tikky;
    final checked = this.checked;
    final Widget end;
    if (checked == null) {
      end = Icon(
        AdaptiveIcons.chevronRight(context),
        size: t.sizes.iconSm,
        color: t.colors.text,
      );
    } else {
      end = SizedBox.square(
        dimension: t.sizes.iconMd,
        child: checked
            ? Icon(
                AdaptiveIcons.check(context),
                size: t.sizes.iconMd,
                color: t.colors.text,
              )
            : null,
      );
    }
    return Semantics(
      button: checked == null,
      inMutuallyExclusiveGroup: checked != null ? true : null,
      checked: checked,
      enabled: onTap != null,
      label: '$title, $subtitle',
      excludeSemantics: true,
      onTap: onTap,
      child: InkWell(
        splashFactory: isCupertino(context) ? NoSplash.splashFactory : null,
        onTap: onTap,
        child: ConstrainedBox(
          constraints: BoxConstraints(minHeight: t.sizes.sheetRow),
          child: Padding(
            padding: EdgeInsets.symmetric(
              horizontal: t.space.md,
              vertical: t.space.sm,
            ),
            child: Row(
              children: [
                if (icon != null) ...[
                  Icon(icon, size: t.sizes.iconMd, color: t.colors.text),
                  SizedBox(width: t.space.md),
                ],
                Expanded(
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        title,
                        style: checked ?? false
                            ? t.text.rowValue
                            : t.text.headline,
                      ),
                      Text(subtitle, style: t.text.caption),
                    ],
                  ),
                ),
                SizedBox(width: t.space.md),
                end,
              ],
            ),
          ),
        ),
      ),
    );
  }
}

/// A row of [SharingRows] that only tells: where the exchange with the
/// server stands. Read out again when it changes.
class SharingStateRow extends StatelessWidget {
  const SharingStateRow({
    required this.title,
    required this.subtitle,
    super.key,
  });

  final String title;
  final String subtitle;

  @override
  Widget build(BuildContext context) {
    final t = context.tikky;
    return Semantics(
      liveRegion: true,
      label: '$title, $subtitle',
      excludeSemantics: true,
      child: ConstrainedBox(
        constraints: BoxConstraints(minHeight: t.sizes.sheetRow),
        child: Padding(
          padding: EdgeInsets.symmetric(
            horizontal: t.space.md,
            vertical: t.space.sm,
          ),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            mainAxisAlignment: MainAxisAlignment.center,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(title, style: t.text.rowValue),
              Text(subtitle, style: t.text.caption),
            ],
          ),
        ),
      ),
    );
  }
}

/// A word in the danger colour as a button ("Teilen beenden").
class SharingDangerButton extends StatelessWidget {
  const SharingDangerButton({
    required this.label,
    required this.onPressed,
    super.key,
  });

  final String label;
  final VoidCallback? onPressed;

  @override
  Widget build(BuildContext context) {
    final t = context.tikky;
    return Semantics(
      button: true,
      enabled: onPressed != null,
      label: label,
      excludeSemantics: true,
      onTap: onPressed,
      child: InkWell(
        borderRadius: t.radii.pillAll,
        onTap: onPressed,
        child: ConstrainedBox(
          constraints: BoxConstraints(
            minHeight: t.sizes.minTapTarget,
            minWidth: t.sizes.minTapTarget,
          ),
          child: Padding(
            padding: EdgeInsets.symmetric(horizontal: t.space.sm),
            child: Center(
              widthFactor: 1,
              child: Text(
                label,
                style: t.text.labelStrong.copyWith(color: t.colors.danger),
              ),
            ),
          ),
        ),
      ),
    );
  }
}
