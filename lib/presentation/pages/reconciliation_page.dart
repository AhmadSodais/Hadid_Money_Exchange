// ignore_for_file: unused_local_variable

import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../../application/read_models.dart';
import '../../application/reconciliation_service.dart';
import '../../core/theme/app_colors.dart';
import '../../core/theme/app_radius.dart';
import '../../core/theme/app_typography.dart';
import '../../core/utils/app_calendar.dart';
import '../../core/widgets/widgets.dart';
import '../../domain/money/currency.dart';
import '../../domain/security/permissions.dart';
import '../../domain/shared/business_date.dart';
import '../format/money_format.dart';
import '../providers/app_settings_provider.dart';
import '../session/app_session.dart';
import '../widgets/app_shell.dart';
import '../widgets/daily_balance_dialog.dart';
import '../widgets/exchange_ui.dart';
import '../widgets/settings_kit.dart';

/// اخذ بیلانس روزانه. Expected = opening + inflows − outflows (from the
/// ledger); difference = counted − expected. Saving a count sets the drawer
/// cash to the physical amount by posting that difference.
///
/// Balances are entered one currency at a time through [DailyBalanceDialog],
/// for any past day, so a forgotten day can be recorded later.
class ReconciliationPage extends StatefulWidget {
  const ReconciliationPage({super.key});

  @override
  State<ReconciliationPage> createState() => _ReconciliationPageState();
}

/// How far back the "missed days" panel looks.
const int _missingLookbackDays = 30;

/// Missed days shown before the rest are summarized.
const int _missingShown = 8;

class _Row {
  _Row(this.currency, this.snapshot, this.record, {required this.adjustmentPosted});

  final Currency currency;
  final ReconciliationSnapshot snapshot;
  final ReconciliationRecord? record;

  /// The count has a posted cash adjustment, so the drawer already matches it.
  final bool adjustmentPosted;

  bool get closed => record?.status == 'closed';

  /// A later transaction changed the day after the count. The adjustment that
  /// brought cash in line with the count is not itself a later transaction.
  bool get stale {
    final rec = record;
    if (rec == null || closed) return false;
    final broughtInLine = adjustmentPosted ? rec.differenceMinor : 0;
    return snapshot.expectedMinor != rec.expectedMinor + broughtInLine;
  }

  bool get pendingDifference {
    final rec = record;
    return rec != null && !closed && rec.differenceMinor != 0 && !adjustmentPosted;
  }

  /// The day has a cash difference (shortage or surplus, including one from
  /// an earlier count) that no authorized user has accepted yet.
  bool get unacknowledged {
    final rec = record;
    return rec != null && !closed && rec.openDifferenceMinor != 0;
  }

  /// Has cash, movement or a count on this day; other currencies are counted
  /// through «افزودن بیلانس».
  bool get relevant =>
      record != null || snapshot.openingMinor != 0 || snapshot.inflowMinor != 0 || snapshot.outflowMinor != 0;
}

enum _Action { count, recount, edit, remove, adjust, acknowledge, close, reopen }

class _ReconciliationPageState extends State<ReconciliationPage> with RevisionReload {
  final _scroll = ScrollController();
  int? _drawerId;
  BusinessDate _date = BusinessDate.today();
  DateFilterValue _dateFilter = DateFilterValue.today();
  bool _loading = true;
  List<_Row> _rows = const [];
  List<ReconciliationRecord> _history = const [];
  List<({BusinessDate date, String currency})> _missing = const [];

  @override
  void dispose() {
    _scroll.dispose();
    super.dispose();
  }

  @override
  Future<void> reload() async {
    final s = session;
    _drawerId ??= () {
      final settings = context.read<AppSettingsProvider>();
      final drawers = s.activeDrawers;
      return drawers.any((d) => d.id == settings.selectedDrawerId)
          ? settings.selectedDrawerId
          : (drawers.isEmpty ? null : drawers.first.id);
    }();
    final drawer = _drawerId;
    if (drawer == null) {
      if (mounted) setState(() => _loading = false);
      return;
    }
    final svc = s.services.reconciliation;
    final rows = <_Row>[];
    for (final c in s.activeCurrencies) {
      final snap = await svc.compute(drawer, c.code, _date);
      final rec = await svc.active(drawer, c.code, _date);
      var adjustmentPosted = false;
      if (rec?.adjustmentTransactionId != null) {
        final adj = await s.services.posting.transactionById(rec!.adjustmentTransactionId!);
        adjustmentPosted = adj?.status == TransactionStatus.posted;
      }
      rows.add(_Row(c, snap, rec, adjustmentPosted: adjustmentPosted));
    }
    final history = await svc.records(drawerId: drawer);
    final today = BusinessDate.today();
    final missing = await svc.missingCounts(drawer, from: today.addDays(-_missingLookbackDays), to: today.addDays(-1));
    if (!mounted) return;
    setState(() {
      _rows = rows;
      _history = history.take(60).toList();
      _missing = missing;
      _loading = false;
    });
  }

  /// Keeps the header filter in step with a day chosen from history or a missed day.
  DateFilterValue _filterForDay(BusinessDate date) {
    final today = BusinessDate.today();
    if (date == today) return DateFilterValue.today();
    if (date == today.addDays(-1)) return DateFilterValue.yesterday();
    final day = date.toDateTime();
    return DateFilterValue.custom(from: day, to: day);
  }

  void _goToDate(BusinessDate date) {
    final today = BusinessDate.today();
    final next = date.isAfter(today) ? today : date;
    _date = next;
    _dateFilter = _filterForDay(next);
    reload();
    if (_scroll.hasClients) {
      _scroll.animateTo(0, duration: const Duration(milliseconds: 250), curve: Curves.easeOut);
    }
  }

  /// The balance is one day. A range uses its last day, and never a future day.
  void _onDateFilter(DateFilterValue value) {
    var day = BusinessDate.fromDateTime(value.to.toLocal());
    final today = BusinessDate.today();
    if (day.isAfter(today)) day = today;
    _dateFilter = value;
    _date = day;
    reload();
    if (_scroll.hasClients) {
      _scroll.animateTo(0, duration: const Duration(milliseconds: 250), curve: Curves.easeOut);
    }
  }

  Future<void> _addBalance({Currency? currency, BusinessDate? date}) async {
    final drawer = _drawerId;
    if (drawer == null) {
      GfToast.error(context, 'صندوق فعالی وجود ندارد.');
      return;
    }
    final rec = await DailyBalanceDialog.show(context, drawerId: drawer, date: date ?? _date, currency: currency);
    if (rec != null && mounted && rec.businessDate != _date) _goToDate(rec.businessDate);
  }

  Future<void> _remove(ReconciliationRecord rec, Currency c) async {
    final reason = await askReason(
      context,
      title: 'حذف شمارش ${c.nameFa}',
      subtitle: null,
      confirmLabel: 'حذف شمارش',
    );
    if (reason == null || !mounted) return;
    final s = context.read<AppSession>();
    await runAction(
      context,
      () => s.services.reconciliation.voidCount(rec.id, reason, s.actor),
      success: 'شمارش ${c.nameFa} حذف شد.',
    );
  }

  Future<void> _adjust(ReconciliationRecord rec, Currency c) async {
    final reason = await askReason(
      context,
      title: 'اصلاح اختلاف ${c.nameFa}',
      message:
          'یک سند اصلاح صندوق به مبلغ ${MoneyFormat.withName(rec.differenceMinor.abs(), c)} '
          '(${rec.differenceMinor > 0 ? 'اضافه' : 'کسری'}) با تاریخ ${DateFormatFa.business(rec.businessDate)} ثبت می‌شود '
          'تا موجودی دفتر با پول شمارش‌شده برابر شود.',
      confirmLabel: 'ثبت اصلاح',
    );
    if (reason == null || !mounted) return;
    final s = context.read<AppSession>();
    await runAction(
      context,
      () => s.services.reconciliation.postAdjustment(rec.id, reason, s.actor),
      success: 'اصلاح صندوق ثبت شد.',
    );
  }

  Future<void> _acknowledge(ReconciliationRecord rec, Currency c) async {
    final reason = await askReason(
      context,
      title: 'تأیید اختلاف ${c.nameFa}',
      subtitle: 'علت کسری یا اضافه بودن صندوق را بنویسید.',
      confirmLabel: 'تأیید اختلاف',
      danger: false,
    );
    if (reason == null || !mounted) return;
    final s = context.read<AppSession>();
    await runAction(
      context,
      () => s.services.reconciliation.acknowledgeDifference(rec.id, reason, s.actor),
      success: 'اختلاف ${c.nameFa} تأیید شد؛ اکنون می‌توانید روز را ببندید.',
    );
  }

  Future<void> _close(ReconciliationRecord rec) async {
    final s = context.read<AppSession>();
    await runAction(
      context,
      () => s.services.reconciliation.close(rec.id, s.actor),
      success: 'بیلانس روز بسته شد؛ ثبت، ویرایش یا حذف معامله با این تاریخ برای این ارز قفل است.',
    );
  }

  Future<void> _reopen(ReconciliationRecord rec) async {
    final reason = await askReason(
      context,
      title: 'بازگشایی روز بسته‌شده',
      message: 'با بازگشایی، ثبت، ویرایش و حذف معاملات این تاریخ دوباره ممکن می‌شود.',
      confirmLabel: 'بازگشایی',
    );
    if (reason == null || !mounted) return;
    final s = context.read<AppSession>();
    await runAction(
      context,
      () => s.services.reconciliation.reopen(rec.id, reason, s.actor),
      success: 'روز بازگشایی شد.',
    );
  }

  void _run(_Action action, _Row r) {
    if (r.closed && (action == _Action.edit || action == _Action.remove)) {
      GfToast.error(context, 'برای ویرایش یا حذف، ابتدا روز را بازگشایی کنید.');
      return;
    }
    switch (action) {
      case _Action.count || _Action.recount || _Action.edit:
        _addBalance(currency: r.currency);
      case _Action.remove:
        _remove(r.record!, r.currency);
      case _Action.adjust:
        _adjust(r.record!, r.currency);
      case _Action.acknowledge:
        _acknowledge(r.record!, r.currency);
      case _Action.close:
        _close(r.record!);
      case _Action.reopen:
        _reopen(r.record!);
    }
  }

  List<_Action> _actionsFor(_Row r, bool canAdjust, bool canReopen, bool canCount) {
    final rec = r.record;
    if (rec == null) return const [_Action.count];
    // The first action is the button. Edit and the other row actions stay in
    // the menu, including after the count has already adjusted the cash.
    if (r.closed) {
      return [if (canReopen) _Action.reopen, _Action.edit, _Action.remove];
    }
    if (r.stale) return [_Action.recount, _Action.edit, _Action.remove];
    // An unaccepted difference blocks closing; whoever counts the drawer accepts it.
    if (r.unacknowledged) {
      return [
        canCount ? _Action.acknowledge : _Action.close,
        _Action.edit,
        _Action.remove,
      ];
    }
    return [
      if (r.pendingDifference && canAdjust) _Action.adjust else _Action.close,
      _Action.edit,
      _Action.remove,
      if (r.pendingDifference && canAdjust) _Action.close,
    ];
  }

  static String _actionLabel(_Action a) => switch (a) {
    _Action.count => 'ثبت بیلانس',
    _Action.recount => 'شمارش مجدد',
    _Action.edit => 'ویرایش',
    _Action.remove => 'حذف شمارش',
    _Action.adjust => 'اصلاح اختلاف',
    _Action.acknowledge => 'تأیید اختلاف',
    _Action.close => 'بستن روز',
    _Action.reopen => 'بازگشایی روز',
  };

  static IconData _actionIcon(_Action a) => switch (a) {
    _Action.count => Icons.add_rounded,
    _Action.recount || _Action.edit => Icons.edit_outlined,
    _Action.remove => Icons.delete_outline_rounded,
    _Action.adjust => Icons.tune,
    _Action.acknowledge => Icons.verified_outlined,
    _Action.close => Icons.lock_outline,
    _Action.reopen => Icons.lock_open,
  };

  static String _statusLabel(ReconciliationRecord? rec) {
    if (rec == null) return 'ثبت نشده';
    if (rec.status == 'closed') return 'بسته شد';
    if (rec.openDifferenceMinor != 0) return 'تأیید نشده';
    if (rec.adjustmentTransactionId != null) return 'اختلاف اصلاح شد';
    return rec.differenceMinor == 0 ? 'برابر — آماده بستن' : 'دارای اختلاف';
  }

  static Color _statusColor(ReconciliationRecord? rec) {
    if (rec == null) return AppColors.textMuted;
    if (rec.status == 'closed') return AppColors.success;
    if (rec.openDifferenceMinor != 0) return AppColors.warning;
    if (rec.adjustmentTransactionId != null || rec.differenceMinor == 0) return AppColors.info;
    return AppColors.warning;
  }

  String _longDate(BusinessDate d) => '${AppCalendar.weekdayName(d.toDateTime())} ${DateFormatFa.business(d)}';

  // ---------------------------------------------------------- balance table

  /// Width of the currency column: the header or the longest name, plus the
  /// cell padding, so the text is fully visible and the column does not grow.
  double _currencyColumnWidth(List<_Row> rows) {
    double measure(String text, TextStyle style) {
      final painter = TextPainter(
        text: TextSpan(text: text, style: style),
        textDirection: TextDirection.rtl,
        maxLines: 1,
      )..layout();
      return painter.width;
    }

    final nameStyle = AppTypography.bodySemiBold.copyWith(fontFamily: AppTypography.fontFamily);
    var textWidth = measure(
      'ارز',
      AppTypography.caption.copyWith(fontFamily: AppTypography.fontFamily, fontWeight: FontWeight.w500, fontSize: 13),
    );
    for (final r in rows) {
      final width = measure(r.currency.nameFa, nameStyle);
      if (width > textWidth) textWidth = width;
    }
    // Extra room so a longer name such as «پوند» is not ellipsized.
    return textWidth + kGfCellPadding * 2 + 28;
  }

  Widget _balanceTable(List<_Row> relevant, bool canAdjust, bool canReopen, bool canCount) {
    final dash = Text('—', style: AppTypography.body.copyWith(color: AppColors.textMuted));
    Widget difference(_Row r) {
      final rec = r.record;
      if (rec == null) return dash;
      if (r.stale) {
        return Text('شمارش مجدد', style: AppTypography.bodyMedium.copyWith(color: AppColors.warning));
      }
      // Shows the whole open amount, including a shortage from an earlier count.
      if (r.unacknowledged) return _DifferenceText(rec.openDifferenceMinor, r.currency);
      if (r.adjustmentPosted) {
        return Text('اصلاح شد', style: AppTypography.bodyMedium.copyWith(color: AppColors.success));
      }
      return _DifferenceText(rec.differenceMinor, r.currency);
    }

    return LedgerTable(
      shrinkWrap: true,
      showRowNumbers: false,
      title: 'موجودی صندوق به تفکیک ارز',
      minWidth: 640,
      emptyText: 'در این روز هیچ ارزی موجودی یا معامله ندارد.',
      emptyHint: 'برای ثبت شمارش، «افزودن بیلانس» را بزنید.',
      columns: [
        LedgerColumn('ارز', width: _currencyColumnWidth(relevant)),
        const LedgerColumn.amount('باید باشد'),
        const LedgerColumn.amount('شمارش‌شده'),
        const LedgerColumn('اختلاف', flex: GfColumnFlex.primary, numeric: true),
        const LedgerColumn.actions(width: 248),
      ],
      rows: [
        for (final r in relevant)
          [
            Text(r.currency.nameFa, style: AppTypography.bodySemiBold),
            AmountText(r.snapshot.expectedMinor, r.currency, bold: true),
            r.record == null ? dash : AmountText(r.record!.countedMinor, r.currency, bold: true),
            difference(r),
            _RowActions(
              actions: _actionsFor(r, canAdjust, canReopen, canCount),
              canCount: canCount,
              onAction: (a) => _run(a, r),
            ),
          ],
      ],
    );
  }

  // ------------------------------------------------------------ missed days

  Widget _missedDays(AppSession s) {
    final byDate = <BusinessDate, List<String>>{};
    for (final x in _missing) {
      (byDate[x.date] ??= []).add(x.currency);
    }
    final dates = byDate.keys.toList();
    final shown = dates.take(_missingShown).toList();
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
      decoration: BoxDecoration(
        color: AppColors.warningBg,
        borderRadius: AppRadius.card,
        border: Border.all(color: AppColors.warning.withValues(alpha: 0.35)),
      ),
      child: Wrap(
        spacing: 8,
        runSpacing: 8,
        crossAxisAlignment: WrapCrossAlignment.center,
        children: [
          Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(Icons.event_busy_outlined, size: 18, color: AppColors.warning),
              const SizedBox(width: 8),
              Text('بیلانس ${dates.length} روز ثبت نشده:', style: AppTypography.bodySemiBold),
            ],
          ),
          for (final d in shown)
            ActionChip(
              label: Text(DateFormatFa.business(d), style: AppTypography.caption),
              tooltip:
                  '${_longDate(d)} — ${[for (final code in byDate[d]!) s.currency(code)?.nameFa ?? code].join('، ')}',
              onPressed: () => _goToDate(d),
              backgroundColor: AppColors.card,
              side: BorderSide(color: AppColors.warning.withValues(alpha: 0.4)),
              visualDensity: VisualDensity.compact,
            ),
          if (dates.length > shown.length)
            Text(
              'و ${dates.length - shown.length} روز دیگر',
              style: AppTypography.caption.copyWith(color: AppColors.textMuted),
            ),
        ],
      ),
    );
  }

  // ---------------------------------------------------------------- history

  Widget _historyTable(AppSession s) {
    return LedgerTable(
        title: 'سابقه بیلانس‌ها',
        subtitle: 'روی هر ردیف بزنید تا همان روز باز شود.',
        minWidth: 900,
        itemLabel: 'بیلانس',
        emptyText: 'هنوز بیلانسی ثبت نشده است.',
        onTapRow: (i) => _goToDate(_history[i].businessDate),
        columns: const [
          LedgerColumn.date(),
          LedgerColumn.text('ارز'),
          LedgerColumn.amount('باید باشد'),
          LedgerColumn.amount('شمارش‌شده'),
          LedgerColumn.amount('اختلاف'),
          LedgerColumn.status(),
        ],
        rows: [
          for (final h in _history)
            [
              Tooltip(
                message: _longDate(h.businessDate),
                child: Text(DateFormatFa.business(h.businessDate), style: AppTypography.body),
              ),
              Text(s.currency(h.currency)?.nameFa ?? h.currency, style: AppTypography.bodyMedium),
              AmountText(h.expectedMinor, s.currency(h.currency)),
              AmountText(h.countedMinor, s.currency(h.currency), bold: true),
              _DifferenceText(
                h.status == 'closed' ? h.differenceMinor : h.adjustmentTotalMinor,
                s.currency(h.currency),
              ),
              GfStatusBadge(label: _statusLabel(h), color: _statusColor(h), compact: true),
            ],
        ],
    );
  }

  @override
  Widget build(BuildContext context) {
    final s = context.watch<AppSession>();
    final canReopen = s.can(Permissions.reconciliationReopen);
    final canAdjust = s.can(Permissions.adjustmentsPost);
    final canCount = s.can(Permissions.reconciliationPerform);
    final relevant = _rows.where((r) => r.relevant).toList();
    return PageScaffold(
      title: 'بیلانس روزانه صندوق',
      actions: [
        Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            if (canCount) ...[
              GfPrimaryButton(
                label: 'افزودن بیلانس',
                icon: Icons.add_rounded,
                onPressed: _loading ? null : () => _addBalance(),
              ),
              const SizedBox(width: 8),
            ],
            GfDateFilter(value: _dateFilter, onChanged: _onDateFilter),
          ],
        ),
      ],
      body: _loading
          ? const GfPageLoader()
          : LayoutBuilder(
              builder: (context, constraints) {
                final m = SettingsMetrics.of(constraints.maxWidth);
                return Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    if (_missing.isNotEmpty) ...[_missedDays(s), SizedBox(height: m.gap)],
                    _balanceTable(relevant, canAdjust, canReopen, canCount),
                    SizedBox(height: m.gap),
                    Expanded(child: _historyTable(s)),
                  ],
                );
              },
            ),
    );
  }
}

// ----------------------------------------------------------------- widgets

/// The next step as one compact button; the remaining actions in a menu.
class _RowActions extends StatelessWidget {
  const _RowActions({required this.actions, required this.canCount, required this.onAction});

  final List<_Action> actions;
  final bool canCount;
  final ValueChanged<_Action> onAction;

  bool _allowed(_Action a) => canCount || a == _Action.reopen || a == _Action.adjust;

  @override
  Widget build(BuildContext context) {
    if (actions.isEmpty) return const SizedBox.shrink();
    final main = actions.first;
    final label = _ReconciliationPageState._actionLabel(main);
    final icon = _ReconciliationPageState._actionIcon(main);
    final onPressed = _allowed(main) ? () => onAction(main) : null;
    final rest = actions.skip(1).where(_allowed).toList();
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        Flexible(
          child: main == _Action.reopen
              ? GfSecondaryButton(label: label, icon: icon, compact: true, onPressed: onPressed)
              : GfPrimaryButton(label: label, icon: icon, compact: true, onPressed: onPressed),
        ),
        if (rest.isNotEmpty) ...[
          const SizedBox(width: 4),
          LedgerRowMenu(
            items: [
              for (final a in rest)
                PopupMenuItem(
                  value: a.name,
                  child: Row(
                    children: [
                      Icon(
                        _ReconciliationPageState._actionIcon(a),
                        size: 18,
                        color: a == _Action.remove ? AppColors.error : AppColors.textSecondary,
                      ),
                      const SizedBox(width: 10),
                      Text(
                        _ReconciliationPageState._actionLabel(a),
                        style: AppTypography.body.copyWith(color: a == _Action.remove ? AppColors.error : null),
                      ),
                    ],
                  ),
                ),
            ],
            onSelected: (name) => onAction(_Action.values.byName(name)),
          ),
        ],
      ],
    );
  }
}

class _DifferenceText extends StatelessWidget {
  const _DifferenceText(this.minor, this.currency);

  final int minor;
  final Currency? currency;

  @override
  Widget build(BuildContext context) {
    if (minor == 0) {
      return Text('برابر', style: AppTypography.body.copyWith(color: AppColors.success));
    }
    final color = minor > 0 ? AppColors.warning : AppColors.error;
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        Text(minor > 0 ? 'اضافه' : 'کسری', style: AppTypography.caption.copyWith(color: color)),
        const SizedBox(width: 6),
        Text(
          MoneyFormat.amount(minor.abs(), currency),
          textDirection: TextDirection.ltr,
          style: AppTypography.bodySemiBold.copyWith(
            color: color,
            fontFeatures: const [FontFeature.tabularFigures()],
          ),
        ),
      ],
    );
  }
}
