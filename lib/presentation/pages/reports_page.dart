import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../../application/read_models.dart';
import '../../core/theme/app_colors.dart';
import '../../core/theme/app_radius.dart';
import '../../core/theme/app_typography.dart';
import '../../core/utils/app_calendar.dart';
import '../../core/widgets/widgets.dart';
import '../../domain/shared/business_date.dart';
import '../format/money_format.dart';
import '../session/app_session.dart';
import '../widgets/app_shell.dart';
import '../widgets/exchange_ui.dart';

/// Every report reads posted journal lines only. Amounts of different
/// currencies are never added together, and no profit is computed without
/// an approved cost-basis policy.
class ReportsPage extends StatelessWidget {
  const ReportsPage({super.key});

  static const _tabs = [
    'گزارش روزانه',
    'حسابات مشتریان',
    'فعالیت تبادله',
    'عواید و مصارف',
  ];

  @override
  Widget build(BuildContext context) {
    return DefaultTabController(
      length: _tabs.length,
      child: PageScaffold(
        title: 'گزارش‌ها',
        headerExtra: TabBar(
          isScrollable: true,
          tabAlignment: TabAlignment.start,
          tabs: [for (final t in _tabs) Tab(text: t)],
        ),
        body: const TabBarView(
          children: [
            _DailyReport(),
            _CustomerBalancesReport(),
            _ExchangeActivityReport(),
            _IncomeExpenseReport(),
          ],
        ),
      ),
    );
  }
}

// ----------------------------------------------------------------- shared

/// "As of" date button for balance-type reports (inclusive end date).
class _AsOfButton extends StatelessWidget {
  const _AsOfButton({required this.value, required this.onChanged});

  final BusinessDate value;
  final ValueChanged<BusinessDate> onChanged;

  @override
  Widget build(BuildContext context) {
    return GfSecondaryButton(
      label: 'تا تاریخ ${DateFormatFa.business(value)}',
      icon: Icons.event_outlined,
      onPressed: () async {
        final picked = await AppCalendar.pickDate(context, initial: value.toDateTime(), title: 'تا تاریخ');
        if (picked != null) onChanged(BusinessDate.fromDateTime(picked));
      },
    );
  }
}

String _cur(AppSession s, String code) => s.currency(code)?.nameFa ?? code;

/// Base state for report tabs: period / as-of date + reload on every
/// committed change.
abstract class _ReportState<T extends StatefulWidget> extends State<T> with RevisionReload {
  DateFilterValue period = DateFilterValue.today();
  BusinessDate asOf = BusinessDate.today();
  bool loading = true;

  BusinessDate get from => BusinessDate.fromDateTime(period.from);
  BusinessDate get to => BusinessDate.fromDateTime(period.to);

  Widget periodFilter() => GfDateFilter(
    value: period,
    onChanged: (v) {
      setState(() => period = v);
      reload();
    },
  );

  Widget asOfFilter() => _AsOfButton(
    value: asOf,
    onChanged: (d) {
      setState(() => asOf = d);
      reload();
    },
  );
}

// ------------------------------------------------------------------- daily

enum _DailyView { cash, byType }

class _DailyReport extends StatefulWidget {
  const _DailyReport();

  @override
  State<_DailyReport> createState() => _DailyReportState();
}

class _DailyReportState extends _ReportState<_DailyReport> {
  List<CashMovement> _cash = const [];
  List<DailyTypeSummary> _types = const [];
  _DailyView _view = _DailyView.cash;

  @override
  Future<void> reload() async {
    final q = session.services.queries;
    final cash = await q.cashMovement(from, to);
    final types = await q.typeSummary(from, to);
    if (!mounted) return;
    setState(() {
      _cash = cash;
      _types = types;
      loading = false;
    });
  }

  @override
  Widget build(BuildContext context) {
    final s = context.watch<AppSession>();
    final cash = _view == _DailyView.cash;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Expanded(
          child: LedgerTable(
            title: cash ? 'کل گردش نقد: ${_cash.length}' : 'کل معاملات: ${_types.length}',
            isLoading: loading,
            minWidth: cash ? 860 : 720,
            itemLabel: 'رکورد',
            stackActions: false,
            emptyText: cash ? 'گردشی ثبت نشده است.' : 'معامله‌ای ثبت نشده است.',
            actions: [
              GfMenuFilter<_DailyView>(
                value: _view,
                width: 180,
                options: const [
                  GfMenuFilterOption(
                    value: _DailyView.cash,
                    label: 'گردش نقد',
                    icon: Icons.account_balance_wallet_outlined,
                    subtitle: 'صندوق‌ها',
                  ),
                  GfMenuFilterOption(
                    value: _DailyView.byType,
                    label: 'معاملات',
                    icon: Icons.swap_horiz_rounded,
                    subtitle: 'به تفکیک نوع',
                  ),
                ],
                onChanged: (v) => setState(() => _view = v),
              ),
              periodFilter(),
            ],
            columns: cash
                ? const [
                    LedgerColumn.primary('ارز'),
                    LedgerColumn.amount('مانده اول'),
                    LedgerColumn.amount('ورودی'),
                    LedgerColumn.amount('خروجی'),
                    LedgerColumn.amount('مانده پایان'),
                  ]
                : const [
                    LedgerColumn.text('نوع'),
                    LedgerColumn.primary('ارز'),
                    LedgerColumn.number('تعداد'),
                    LedgerColumn.amount('مجموع'),
                  ],
            rows: cash
                ? [
                    for (final m in _cash)
                      [
                        Text(_cur(s, m.currency), style: AppTypography.bodyMedium),
                        AmountText(m.openingMinor, s.currency(m.currency)),
                        AmountText(m.inflowMinor, s.currency(m.currency)),
                        AmountText(m.outflowMinor, s.currency(m.currency)),
                        AmountText(m.closingMinor, s.currency(m.currency), bold: true),
                      ],
                  ]
                : [
                    for (final t in _types)
                      [
                        TransactionTypeBadge(t.type),
                        Text(_cur(s, t.currency), style: AppTypography.bodyMedium),
                        Text('${t.count}', style: AppTypography.body),
                        AmountText(t.totalMinor, s.currency(t.currency)),
                      ],
                  ],
          ),
        ),
      ],
    );
  }
}

// --------------------------------------------------------- customer totals

class _CustomerBalancesReport extends StatefulWidget {
  const _CustomerBalancesReport();

  @override
  State<_CustomerBalancesReport> createState() => _CustomerBalancesReportState();
}

class _CustomerBalancesReportState extends _ReportState<_CustomerBalancesReport> {
  Map<int, Map<String, int>> _positions = const {};
  Map<int, CustomerRecord> _customers = const {};

  @override
  Future<void> reload() async {
    final s = session.services;
    final positions = await s.queries.allCustomerPositions(asOf: asOf);
    final list = await s.customers.search('', includeInactive: true, includeWalkIn: true, limit: 1000000);
    if (!mounted) return;
    setState(() {
      _positions = positions;
      _customers = {for (final c in list) c.id: c};
      loading = false;
    });
  }

  List<String> _codes(AppSession s) {
    final codes = <String>{for (final m in _positions.values) ...m.keys}.toList()
      ..sort((a, b) => (s.currency(a)?.sortOrder ?? 99).compareTo(s.currency(b)?.sortOrder ?? 99));
    return codes;
  }

  @override
  Widget build(BuildContext context) {
    final s = context.watch<AppSession>();
    final codes = _codes(s);
    final ids = _positions.keys.toList()
      ..sort((a, b) => (_customers[a]?.name ?? '').compareTo(_customers[b]?.name ?? ''));
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Expanded(
          child: LedgerTable(
            title: 'کل حسابات: ${ids.length}',
            isLoading: loading,
            minWidth: 300.0 + codes.length * 160,
            itemLabel: 'رکورد',
            actions: [
              asOfFilter(),
            ],
            emptyText: 'حسابی یافت نشد.',
            columns: [
              const LedgerColumn.primary('مشتری'),
              for (final c in codes) LedgerColumn.amount(_cur(s, c)),
            ],
            rows: [
              for (final id in ids)
                [
                  Text(_customers[id]?.name ?? '$id', style: AppTypography.bodyMedium),
                  for (final c in codes)
                    _positions[id]![c] == null
                        ? const Text('')
                        : AmountText(_positions[id]![c]!, s.currency(c), signColor: true),
                ],
            ],
          ),
        ),
      ],
    );
  }
}

// -------------------------------------------------------- exchange activity

class _ExchangeActivityReport extends StatefulWidget {
  const _ExchangeActivityReport();

  @override
  State<_ExchangeActivityReport> createState() => _ExchangeActivityReportState();
}

class _ExchangeActivityReportState extends _ReportState<_ExchangeActivityReport> {
  List<ExchangeActivityRow> _rows = const [];

  @override
  Future<void> reload() async {
    final rows = await session.services.queries.exchangeActivity(from, to);
    if (!mounted) return;
    setState(() {
      _rows = rows;
      loading = false;
    });
  }

  @override
  Widget build(BuildContext context) {
    final s = context.watch<AppSession>();
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Expanded(
          child: LedgerTable(
            title: 'کل تبادله: ${_rows.length}',
            isLoading: loading,
            minWidth: 1000,
            itemLabel: 'رکورد',
            actions: [
              periodFilter(),
            ],
            emptyText: 'تبادله‌ای یافت نشد.',
            columns: const [
              LedgerColumn.text('نوع'),
              LedgerColumn.text('ارز'),
              LedgerColumn.text('ارز مقابل'),
              LedgerColumn.number('تعداد'),
              LedgerColumn.amount('مجموع ارز'),
              LedgerColumn.amount('مجموع مقابل'),
              LedgerColumn.amount('نرخ'),
            ],
            rows: [
              for (final r in _rows)
                [
                  TransactionTypeBadge(r.type),
                  Text(_cur(s, r.baseCurrency), style: AppTypography.bodyMedium),
                  Text(_cur(s, r.quoteCurrency), style: AppTypography.bodyMedium),
                  Text('${r.count}', style: AppTypography.body),
                  AmountText(r.baseTotalMinor, s.currency(r.baseCurrency)),
                  AmountText(r.quoteTotalMinor, s.currency(r.quoteCurrency)),
                  Text(
                    '${MoneyFormat.rate(r.minRate)} – ${MoneyFormat.rate(r.maxRate)}',
                    style: AppTypography.body,
                    textDirection: TextDirection.ltr,
                  ),
                ],
            ],
          ),
        ),
      ],
    );
  }
}

// ---------------------------------------------------------- income/expense

class _IncomeExpenseReport extends StatefulWidget {
  const _IncomeExpenseReport();

  @override
  State<_IncomeExpenseReport> createState() => _IncomeExpenseReportState();
}

class _IncomeExpenseReportState extends _ReportState<_IncomeExpenseReport> {
  List<TrialBalanceRow> _rows = const [];

  @override
  Future<void> reload() async {
    final rows = await session.services.queries.incomeAndExpense(from, to);
    if (!mounted) return;
    setState(() {
      _rows = rows;
      loading = false;
    });
  }

  @override
  Widget build(BuildContext context) {
    final s = context.watch<AppSession>();
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Expanded(
          child: LedgerTable(
            title: 'کل عواید و مصارف: ${_rows.length}',
            isLoading: loading,
            minWidth: 900,
            itemLabel: 'رکورد',
            actions: [
              periodFilter(),
            ],
            emptyText: 'عاید یا مصرفی یافت نشد.',
            columns: const [
              LedgerColumn.text('نوع'),
              LedgerColumn.code(),
              LedgerColumn.primary('حساب'),
              LedgerColumn.text('ارز'),
              LedgerColumn.amount('مبلغ'),
            ],
            rows: [
              for (final r in _rows) _row(s, r),
            ],
          ),
        ),
      ],
    );
  }

  List<Widget> _row(AppSession s, TrialBalanceRow r) {
    final d = describeIncomeExpenseRow(r);
    return [
      _KindBadge(label: d.typeLabel, color: d.color),
      Text(r.accountCode, style: AppTypography.caption),
      Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(d.title, style: AppTypography.bodyMedium, maxLines: 1, overflow: TextOverflow.ellipsis),
          if (d.hint != null)
            Text(
              d.hint!,
              style: AppTypography.caption.copyWith(color: d.color),
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
            ),
        ],
      ),
      Text(_cur(s, r.currency), style: AppTypography.bodyMedium),
      Text(
        MoneyFormat.amount(d.amount, s.currency(r.currency)),
        textDirection: TextDirection.ltr,
        style: AppTypography.bodySemiBold.copyWith(
          color: d.color,
          fontFeatures: const [FontFeature.tabularFigures()],
        ),
      ),
    ];
  }
}

/// How one income/expense row is presented: its type label, colour, the
/// plain-language account title and hint, and the amount to show (always a
/// positive size for cash over/short, whose direction is in the label).
typedef IncomeExpenseDisplay = ({
  String typeLabel,
  Color color,
  String title,
  String? hint,
  int amount,
});

/// Colours are fixed per meaning so the same kind looks the same everywhere:
/// income green, expense amber, cash shortage red, cash surplus blue.
IncomeExpenseDisplay describeIncomeExpenseRow(TrialBalanceRow r) {
  // 5200 (cash over/short): debit balance = cash was short of the book
  // amount; credit balance = cash was over the book amount.
  if (r.accountCode == '5200') {
    final net = r.netMinor;
    if (net > 0) {
      return (
        typeLabel: 'کسر صندوق',
        color: AppColors.error,
        title: 'کمبود نقد (کسر صندوق)',
        hint: 'موجودی واقعی صندوق کمتر از موجودی دفتری بود',
        amount: net,
      );
    }
    if (net < 0) {
      return (
        typeLabel: 'اضافه صندوق',
        color: AppColors.info,
        title: 'مازاد نقد (اضافه صندوق)',
        hint: 'موجودی واقعی صندوق بیشتر از موجودی دفتری بود',
        amount: -net,
      );
    }
    return (
      typeLabel: 'بدون اختلاف',
      color: AppColors.textSecondary,
      title: 'کسر و اضافه صندوق',
      hint: 'در این بازه کسر و اضافه صندوق خنثی شده است',
      amount: 0,
    );
  }
  if (r.accountType == 'revenue') {
    return (
      typeLabel: 'عاید',
      color: AppColors.success,
      title: r.accountName,
      hint: null,
      amount: -r.netMinor,
    );
  }
  return (
    typeLabel: 'مصرف',
    color: AppColors.warning,
    title: r.accountName,
    hint: null,
    amount: r.netMinor,
  );
}

/// Coloured pill used for the report's type column and legend.
class _KindBadge extends StatelessWidget {
  const _KindBadge({required this.label, required this.color});

  final String label;
  final Color color;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 3),
      decoration: BoxDecoration(
        color: color.withValues(alpha: 0.12),
        borderRadius: AppRadius.pill,
        border: Border.all(color: color.withValues(alpha: 0.4)),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Container(
            width: 7,
            height: 7,
            decoration: BoxDecoration(color: color, shape: BoxShape.circle),
          ),
          const SizedBox(width: 6),
          Flexible(
            child: Text(
              label,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: AppTypography.caption.copyWith(color: color, fontWeight: FontWeight.w700),
            ),
          ),
        ],
      ),
    );
  }
}