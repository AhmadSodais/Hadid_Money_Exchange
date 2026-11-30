import 'package:flutter/material.dart';

import '../../core/theme/app_colors.dart';
import '../../core/theme/app_radius.dart';
import '../../core/theme/app_typography.dart';
import 'settings_kit.dart';

/// Desk layout for data-entry screens: numbered form steps on the start side
/// and a live summary panel on the end side. Below [breakpoint] the panel
/// stacks under the form.
///
/// On the wide layout both columns end at the bottom of the page: the summary
/// panel gets the full page height, and the form's [last] section receives
/// the height that is still unused below the other sections (`extra`) so it
/// can grow into it.
class WorkbenchLayout extends StatefulWidget {
  const WorkbenchLayout({
    super.key,
    required this.main,
    required this.side,
    this.last,
    this.sideWidth = 380,
    this.compactSideWidth = 330,
    this.breakpoint = 900,
  });

  final List<Widget> Function(SettingsMetrics metrics) main;

  /// Receives the height the end-side column can fill, so a summary panel
  /// can use the whole page height instead of leaving the bottom empty.
  final List<Widget> Function(SettingsMetrics metrics, double height) side;

  /// Last form section. `extra` is the spare height (px) below the form on
  /// the wide layout (always 0 on the stacked layout); the section should
  /// spend it on something that can grow, e.g. a multi-line field.
  final Widget Function(SettingsMetrics metrics, double extra)? last;
  final double sideWidth;

  /// Panel width used while the screen is narrower than 1280.
  final double compactSideWidth;
  final double breakpoint;

  @override
  State<WorkbenchLayout> createState() => _WorkbenchLayoutState();
}

class _WorkbenchLayoutState extends State<WorkbenchLayout> {
  final _contentKey = GlobalKey();
  double _extra = 0;

  /// After layout: compare the form column with the viewport and adjust the
  /// spare height. Converges in one step (the relation is linear).
  void _fit(double viewportHeight) {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      final box = _contentKey.currentContext?.findRenderObject();
      if (box is! RenderBox || !box.hasSize) return;
      final next = (_extra + (viewportHeight - box.size.height)).clamp(0.0, 1200.0).toDouble();
      if ((next - _extra).abs() > 0.5) setState(() => _extra = next);
    });
  }

  @override
  Widget build(BuildContext context) {
    return LayoutBuilder(
      builder: (context, constraints) {
        final m = SettingsMetrics.of(constraints.maxWidth);
        List<Widget> spaced(List<Widget> items) => [
              for (var i = 0; i < items.length; i++) ...[
                if (i > 0) SizedBox(height: m.gap),
                items[i],
              ],
            ];
        if (constraints.maxWidth < widget.breakpoint) {
          return ListView(
            children: spaced([
              ...widget.main(m),
              if (widget.last != null) widget.last!(m, 0),
              ...widget.side(m, 640),
            ]),
          );
        }
        final bounded = constraints.maxHeight.isFinite;
        final sideHeight = bounded ? constraints.maxHeight.clamp(560.0, 1400.0).toDouble() : 640.0;
        if (bounded && widget.last != null) _fit(constraints.maxHeight);
        return Row(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Expanded(
              child: SingleChildScrollView(
                child: Column(
                  key: _contentKey,
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: spaced([
                    ...widget.main(m),
                    if (widget.last != null) widget.last!(m, _extra),
                  ]),
                ),
              ),
            ),
            SizedBox(width: m.gap),
            SizedBox(
              width: constraints.maxWidth < 1280 ? widget.compactSideWidth : widget.sideWidth,
              child: ListView(children: spaced(widget.side(m, sideHeight))),
            ),
          ],
        );
      },
    );
  }
}

class WorkbenchModeOption<T> {
  const WorkbenchModeOption(this.value, this.title, this.description, this.icon, {this.color});

  final T value;
  final String title;
  final String description;
  final IconData icon;
  final Color? color;
}

/// Large selectable cards for the screen's main mode (e.g. buy / sell).
class WorkbenchModeSelector<T> extends StatelessWidget {
  const WorkbenchModeSelector({
    super.key,
    required this.options,
    required this.value,
    required this.onChanged,
    this.gap = 12,
  });

  final List<WorkbenchModeOption<T>> options;
  final T value;
  final ValueChanged<T> onChanged;
  final double gap;

  @override
  Widget build(BuildContext context) {
    return LayoutBuilder(
      builder: (context, constraints) {
        final tiles = [
          for (final o in options)
            _ModeTile(option: o, selected: o.value == value, onTap: () => onChanged(o.value)),
        ];
        if (constraints.maxWidth < 180.0 * options.length) {
          return Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              for (var i = 0; i < tiles.length; i++) ...[
                if (i > 0) SizedBox(height: gap),
                tiles[i],
              ],
            ],
          );
        }
        return IntrinsicHeight(
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              for (var i = 0; i < tiles.length; i++) ...[
                if (i > 0) SizedBox(width: gap),
                Expanded(child: tiles[i]),
              ],
            ],
          ),
        );
      },
    );
  }
}

class _ModeTile<T> extends StatelessWidget {
  const _ModeTile({required this.option, required this.selected, required this.onTap});

  final WorkbenchModeOption<T> option;
  final bool selected;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final accent = option.color ?? AppColors.primary;
    return Material(
      color: selected ? AppColors.primarySoft : AppColors.card,
      shape: RoundedRectangleBorder(
        borderRadius: AppRadius.card,
        side: BorderSide(color: selected ? AppColors.primary : AppColors.border, width: selected ? 1.5 : 1),
      ),
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        onTap: onTap,
        hoverColor: AppColors.hover,
        child: Padding(
          padding: const EdgeInsets.all(14),
          child: Row(
            children: [
              Container(
                width: 44,
                height: 44,
                decoration: BoxDecoration(
                  color: accent.withValues(alpha: selected ? 0.18 : 0.10),
                  borderRadius: AppRadius.input,
                ),
                child: Icon(option.icon, size: 22, color: accent),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  mainAxisAlignment: MainAxisAlignment.center,
                  children: [
                    Row(
                      children: [
                        Expanded(
                          child: Text(
                            option.title,
                            style: AppTypography.bodySemiBold.copyWith(
                              color: selected ? AppColors.primary : AppColors.textPrimary,
                            ),
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                          ),
                        ),
                        if (selected) Icon(Icons.check_circle_rounded, size: 18, color: AppColors.primary),
                      ],
                    ),
                    const SizedBox(height: 4),
                    Text(
                      option.description,
                      style: AppTypography.caption.copyWith(color: AppColors.textSecondary),
                      maxLines: 3,
                      overflow: TextOverflow.ellipsis,
                    ),
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// Customer / drawer / date fields: one row when wide, customer on its own
/// row above drawer and date when medium, fully stacked when narrow.
class WorkbenchPartyFields extends StatelessWidget {
  const WorkbenchPartyFields({
    super.key,
    this.customer,
    required this.drawer,
    required this.date,
    this.gap = 16,
  });

  final Widget? customer;
  final Widget drawer;
  final Widget date;
  final double gap;

  @override
  Widget build(BuildContext context) {
    return LayoutBuilder(
      builder: (context, constraints) {
        final w = constraints.maxWidth;
        Widget pair() => Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Expanded(child: drawer),
                SizedBox(width: gap),
                Expanded(child: date),
              ],
            );
        if (w < 400) {
          return Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              if (customer != null) ...[customer!, SizedBox(height: gap)],
              drawer,
              SizedBox(height: gap),
              date,
            ],
          );
        }
        if (customer == null) return pair();
        if (w < 760) {
          return Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [customer!, SizedBox(height: gap), pair()],
          );
        }
        return Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Expanded(flex: 3, child: customer!),
            SizedBox(width: gap),
            Expanded(flex: 2, child: drawer),
            SizedBox(width: gap),
            Expanded(flex: 2, child: date),
          ],
        );
      },
    );
  }
}

/// Section card whose header carries a step number, so the form reads as an
/// ordered sequence.
class WorkbenchSection extends StatelessWidget {
  const WorkbenchSection({
    super.key,
    required this.step,
    required this.title,
    required this.child,
    this.subtitle,
    this.trailing,
    this.padding = 20,
  });

  final int step;
  final String title;
  final String? subtitle;
  final Widget child;
  final Widget? trailing;
  final double padding;

  @override
  Widget build(BuildContext context) {
    return Container(
      width: double.infinity,
      padding: EdgeInsets.all(padding),
      decoration: BoxDecoration(
        color: AppColors.card,
        borderRadius: AppRadius.card,
        border: Border.all(color: AppColors.border),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              WorkbenchStepBadge(step: step),
              const SizedBox(width: 10),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(title, style: AppTypography.sectionTitle, maxLines: 1, overflow: TextOverflow.ellipsis),
                    if (subtitle != null)
                      Text(
                        subtitle!,
                        style: AppTypography.caption.copyWith(color: AppColors.textSecondary),
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                      ),
                  ],
                ),
              ),
              ?trailing,
            ],
          ),
          SizedBox(height: padding * 0.8),
          child,
        ],
      ),
    );
  }
}

class WorkbenchStepBadge extends StatelessWidget {
  const WorkbenchStepBadge({super.key, required this.step, this.done = false});

  final int step;
  final bool done;

  @override
  Widget build(BuildContext context) {
    final color = done ? AppColors.success : AppColors.primary;
    return Container(
      width: 28,
      height: 28,
      alignment: Alignment.center,
      decoration: BoxDecoration(
        color: done ? color : color.withValues(alpha: 0.12),
        shape: BoxShape.circle,
      ),
      child: done
          ? Icon(Icons.check_rounded, size: 16, color: AppColors.onPrimary)
          : Text('$step', style: AppTypography.bodySemiBold.copyWith(color: color, height: 1)),
    );
  }
}

/// End-side panel: tinted header, body, and a footer for the main action.
///
/// With [height] the panel keeps that size whatever its content: the body
/// scrolls when it overflows and [centerChildren] centers a short body (e.g.
/// a placeholder hint).
class WorkbenchSummaryPanel extends StatelessWidget {
  const WorkbenchSummaryPanel({
    super.key,
    required this.icon,
    required this.title,
    required this.children,
    this.subtitle,
    this.accent,
    this.footer,
    this.height,
    this.centerChildren = false,
    this.bottom = const [],
  });

  final IconData icon;
  final String title;
  final String? subtitle;
  final Color? accent;
  final List<Widget> children;

  /// Result rows (e.g. [WorkbenchBalanceChange] with `flat: true`) pinned in
  /// a strip right above the [footer], so the panel's lower part is used and
  /// does not stay empty. Not scrolled with [children].
  final List<Widget> bottom;
  final Widget? footer;
  final double? height;
  final bool centerChildren;

  @override
  Widget build(BuildContext context) {
    final color = accent ?? AppColors.primary;
    const bodyPadding = 16.0;
    final items = [
      for (var i = 0; i < children.length; i++) ...[
        if (i > 0) const SizedBox(height: 14),
        children[i],
      ],
    ];
    final Widget? bottomStrip = bottom.isEmpty
        ? null
        : Container(
            padding: const EdgeInsets.all(bodyPadding),
            decoration: BoxDecoration(
              color: AppColors.input,
              border: Border(top: BorderSide(color: AppColors.divider)),
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              mainAxisSize: MainAxisSize.min,
              children: [
                for (var i = 0; i < bottom.length; i++) ...[
                  if (i > 0) Divider(height: 25, thickness: 1, color: AppColors.divider),
                  bottom[i],
                ],
              ],
            ),
          );
    final Widget body = height == null
        ? Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Padding(
                padding: const EdgeInsets.all(bodyPadding),
                child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: items),
              ),
              if (bottomStrip != null) bottomStrip,
            ],
          )
        : Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Expanded(
                  child: LayoutBuilder(
                    builder: (context, constraints) => SingleChildScrollView(
                      padding: const EdgeInsets.all(bodyPadding),
                      child: ConstrainedBox(
                        constraints: BoxConstraints(
                          minHeight: (constraints.maxHeight - bodyPadding * 2).clamp(0, double.infinity),
                        ),
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.stretch,
                          mainAxisAlignment: centerChildren ? MainAxisAlignment.center : MainAxisAlignment.start,
                          children: items,
                        ),
                      ),
                    ),
                  ),
                ),
                if (bottomStrip != null)
                  // Never take more than ~45% of the panel; scroll inside.
                  ConstrainedBox(
                    constraints: BoxConstraints(maxHeight: height! * 0.45),
                    child: SingleChildScrollView(child: bottomStrip),
                  ),
              ],
            ),
          );
    return Container(
      height: height,
      clipBehavior: Clip.antiAlias,
      decoration: BoxDecoration(
        color: AppColors.card,
        borderRadius: AppRadius.card,
        border: Border.all(color: AppColors.border),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Container(
            padding: const EdgeInsets.all(16),
            decoration: BoxDecoration(
              color: color.withValues(alpha: 0.08),
              border: Border(bottom: BorderSide(color: AppColors.divider)),
            ),
            child: Row(
              children: [
                Container(
                  width: 40,
                  height: 40,
                  decoration: BoxDecoration(color: color.withValues(alpha: 0.16), borderRadius: AppRadius.input),
                  child: Icon(icon, size: 20, color: color),
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(title, style: AppTypography.sectionTitle, maxLines: 1, overflow: TextOverflow.ellipsis),
                      if (subtitle != null)
                        Text(
                          subtitle!,
                          style: AppTypography.caption.copyWith(color: AppColors.textSecondary),
                          maxLines: 2,
                          overflow: TextOverflow.ellipsis,
                        ),
                    ],
                  ),
                ),
              ],
            ),
          ),
          body,
          if (footer != null)
            Container(
              padding: const EdgeInsets.all(16),
              decoration: BoxDecoration(border: Border(top: BorderSide(color: AppColors.divider))),
              child: footer,
            ),
        ],
      ),
    );
  }
}

/// One money movement of a deal: incoming (green) or outgoing (red).
class WorkbenchDealLeg {
  const WorkbenchDealLeg({
    required this.incoming,
    required this.label,
    required this.amount,
    this.tag,
    this.note,
    this.amountColor,
  });

  final bool incoming;

  /// Short verb, e.g. «دریافت» / «پرداخت».
  final String label;
  final String amount;

  /// Short pill next to the label (e.g. «نقد»).
  final String? tag;

  /// Muted line under the amount.
  final String? note;
  final Color? amountColor;
}

/// The heart of a summary: every money movement of the deal in one card,
/// joined by an arrow, with the exchange rate (when there is one) as the
/// card's footer.
class WorkbenchDealCard extends StatelessWidget {
  const WorkbenchDealCard({super.key, required this.legs, this.rate});

  final List<WorkbenchDealLeg> legs;

  /// e.g. «۱ دالر = ۷۰ افغانی».
  final String? rate;

  Widget _leg(WorkbenchDealLeg leg) {
    final color = leg.incoming ? AppColors.success : AppColors.error;
    return Container(
      color: color.withValues(alpha: 0.06),
      padding: const EdgeInsets.fromLTRB(14, 14, 14, 14),
      child: Row(
        children: [
          Container(
            width: 42,
            height: 42,
            decoration: BoxDecoration(color: color.withValues(alpha: 0.16), shape: BoxShape.circle),
            child: Icon(leg.incoming ? Icons.south_west_rounded : Icons.north_east_rounded, size: 22, color: color),
          ),
          const SizedBox(width: 14),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: [
                Row(
                  children: [
                    Text(
                      leg.label,
                      style: AppTypography.bodySemiBold.copyWith(color: color, fontSize: 14),
                    ),
                    if (leg.tag != null) ...[
                      const SizedBox(width: 8),
                      Container(
                        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 1),
                        decoration: BoxDecoration(
                          color: color.withValues(alpha: 0.14),
                          borderRadius: AppRadius.pill,
                        ),
                        child: Text(
                          leg.tag!,
                          style: AppTypography.caption.copyWith(
                            color: color,
                            fontWeight: FontWeight.w600,
                            fontSize: 11.5,
                          ),
                        ),
                      ),
                    ],
                  ],
                ),
                const SizedBox(height: 6),
                FittedBox(
                  fit: BoxFit.scaleDown,
                  alignment: AlignmentDirectional.centerStart,
                  child: Text(
                    leg.amount,
                    textDirection: TextDirection.ltr,
                    maxLines: 1,
                    style: AppTypography.kpiValue.copyWith(
                      fontSize: 24,
                      fontWeight: FontWeight.w700,
                      color: leg.amountColor ?? AppColors.textPrimary,
                    ),
                  ),
                ),
                if (leg.note != null) ...[
                  const SizedBox(height: 2),
                  Text(
                    leg.note!,
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    style: AppTypography.caption.copyWith(color: AppColors.textMuted),
                  ),
                ],
              ],
            ),
          ),
        ],
      ),
    );
  }

  /// Hairline with a small arrow badge sitting on it.
  Widget _joint() {
    return SizedBox(
      height: 32,
      child: Row(
        children: [
          Expanded(child: Divider(height: 1, thickness: 1, color: AppColors.divider)),
          Container(
            width: 26,
            height: 26,
            margin: const EdgeInsets.symmetric(horizontal: 10),
            decoration: BoxDecoration(
              color: AppColors.card,
              shape: BoxShape.circle,
              border: Border.all(color: AppColors.border),
            ),
            child: Icon(Icons.arrow_downward_rounded, size: 15, color: AppColors.textSecondary),
          ),
          Expanded(child: Divider(height: 1, thickness: 1, color: AppColors.divider)),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    return Container(
      clipBehavior: Clip.antiAlias,
      decoration: BoxDecoration(
        color: AppColors.input,
        borderRadius: AppRadius.card,
        border: Border.all(color: AppColors.border),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          for (var i = 0; i < legs.length; i++) ...[
            if (i > 0) _joint(),
            _leg(legs[i]),
          ],
          if (rate != null)
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
              decoration: BoxDecoration(border: Border(top: BorderSide(color: AppColors.divider))),
              child: Row(
                children: [
                  Icon(Icons.sell_outlined, size: 16, color: AppColors.textSecondary),
                  const SizedBox(width: 8),
                  Text('نرخ', style: AppTypography.caption.copyWith(color: AppColors.textSecondary)),
                  const SizedBox(width: 12),
                  Expanded(
                    child: Text(rate!, textAlign: TextAlign.end, style: AppTypography.bodySemiBold),
                  ),
                ],
              ),
            ),
        ],
      ),
    );
  }
}

/// Two or three small label-over-value tiles on one row (drawer, date…).
class WorkbenchInfoTiles extends StatelessWidget {
  const WorkbenchInfoTiles({super.key, required this.items});

  /// `(label, value)` pairs.
  final List<(String, String)> items;

  @override
  Widget build(BuildContext context) {
    // Stretch needs a bounded height; the panel body scrolls (unbounded), so
    // size the row to its tallest tile instead.
    return IntrinsicHeight(
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          for (var i = 0; i < items.length; i++) ...[
            if (i > 0) const SizedBox(width: 10),
            Expanded(
              child: Container(
                padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
                decoration: BoxDecoration(
                  color: AppColors.input,
                  borderRadius: AppRadius.card,
                  border: Border.all(color: AppColors.border),
                ),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Text(items[i].$1, style: AppTypography.caption.copyWith(color: AppColors.textMuted)),
                    const SizedBox(height: 3),
                    Text(
                      items[i].$2,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: AppTypography.bodySemiBold,
                    ),
                  ],
                ),
              ),
            ),
          ],
        ],
      ),
    );
  }
}

/// Label / value line inside a summary panel.
class WorkbenchValueRow extends StatelessWidget {
  const WorkbenchValueRow({
    super.key,
    required this.label,
    required this.value,
    this.valueColor,
    this.ltr = false,
    this.bold = false,
  });

  final String label;
  final String value;
  final Color? valueColor;
  final bool ltr;
  final bool bold;

  @override
  Widget build(BuildContext context) {
    return Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(label, style: AppTypography.caption.copyWith(color: AppColors.textSecondary)),
        const SizedBox(width: 12),
        Expanded(
          child: Text(
            value,
            textAlign: TextAlign.end,
            textDirection: ltr ? TextDirection.ltr : null,
            style: (bold ? AppTypography.bodySemiBold : AppTypography.bodyMedium).copyWith(color: valueColor),
          ),
        ),
      ],
    );
  }
}

/// Before → after balance, used to preview the effect of a transaction.
class WorkbenchBalanceChange extends StatelessWidget {
  const WorkbenchBalanceChange({
    super.key,
    required this.label,
    required this.before,
    required this.after,
    this.afterColor,
    this.icon,
    this.flat = false,
  });

  final String label;
  final String before;
  final String after;
  final Color? afterColor;
  final IconData? icon;

  /// No own box: for use inside [WorkbenchSummaryPanel.bottom].
  final bool flat;

  @override
  Widget build(BuildContext context) {
    final rtl = Directionality.of(context) == TextDirection.rtl;
    return Container(
      padding: flat ? EdgeInsets.zero : const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
      decoration: flat
          ? null
          : BoxDecoration(
              color: AppColors.input,
              borderRadius: AppRadius.card,
              border: Border.all(color: AppColors.border),
            ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              if (icon != null) ...[
                Icon(icon, size: 16, color: AppColors.textSecondary),
                const SizedBox(width: 8),
              ],
              Expanded(
                child: Text(label, style: AppTypography.caption.copyWith(color: AppColors.textSecondary)),
              ),
            ],
          ),
          const SizedBox(height: 10),
          // Two equal halves with the arrow between them: before | after.
          IntrinsicHeight(
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Expanded(child: _pill(before, AppColors.textSecondary, muted: true)),
                Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 8),
                  child: Center(
                    child: Icon(rtl ? Icons.west_rounded : Icons.east_rounded, size: 16, color: AppColors.textMuted),
                  ),
                ),
                Expanded(child: _pill(after, afterColor ?? AppColors.textPrimary)),
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget _pill(String text, Color color, {bool muted = false}) {
    return Container(
      alignment: Alignment.center,
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 7),
      decoration: BoxDecoration(
        color: color.withValues(alpha: muted ? 0.08 : 0.12),
        borderRadius: AppRadius.input,
      ),
      child: Text(
        text,
        maxLines: 2,
        overflow: TextOverflow.ellipsis,
        textAlign: TextAlign.center,
        style: (muted ? AppTypography.body : AppTypography.bodySemiBold).copyWith(color: color, fontSize: 13.5),
      ),
    );
  }
}

/// Muted placeholder shown in a summary panel before the form is complete.
class WorkbenchHint extends StatelessWidget {
  const WorkbenchHint({super.key, required this.icon, required this.text});

  final IconData icon;
  final String text;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 18),
      child: Column(
        children: [
          Icon(icon, size: 36, color: AppColors.textMuted),
          const SizedBox(height: 10),
          Text(
            text,
            textAlign: TextAlign.center,
            style: AppTypography.caption.copyWith(color: AppColors.textSecondary),
          ),
        ],
      ),
    );
  }
}
