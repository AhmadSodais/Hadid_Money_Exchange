import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../../application/ledger_queries.dart';
import '../../application/read_models.dart';
import '../../core/constants/app_assets.dart';
import '../../core/theme/app_colors.dart';
import '../../core/theme/app_radius.dart';
import '../../core/theme/app_spacing.dart';
import '../../core/theme/app_typography.dart';
import '../../core/widgets/widgets.dart';
import '../../domain/money/currency.dart';
import '../../domain/security/permissions.dart';
import '../../domain/shared/business_date.dart';
import '../../domain/transactions/financial_command.dart';
import '../format/money_format.dart';
import '../session/app_session.dart';
import '../widgets/app_shell.dart';
import '../widgets/exchange_ui.dart';
import '../widgets/expense_dialog.dart';
import '../widgets/transaction_actions.dart';
import '../widgets/transaction_detail_dialog.dart';

/// مصارف: operating expenses paid from the shared main drawer. New expenses
/// and edits go through [ExpenseDialog]; delete reverses on the original date
/// via [TransactionActions], so balances stay consistent and history is kept.
class ExpensesPage extends StatefulWidget {
  const ExpensesPage({super.key});

  @override
  State<ExpensesPage> createState() => _ExpensesPageState();
}

enum _RowAction { details, edit, delete }

class _ExpensesPageState extends State<ExpensesPage> with RevisionReload {
  final _search = TextEditingController();
  DateFilterValue _dateFilter = DateFilterValue.thisMonth();
  Currency? _currency;
  bool _loading = true;
  List<PostedTransaction> _rows = const [];

  @override
  void dispose() {
    _search.dispose();
    super.dispose();
  }

  @override
  Future<void> reload() async {
    final rows = await session.services.queries.journal(
      JournalFilter(
        from: BusinessDate.fromDateTime(_dateFilter.from),
        to: BusinessDate.fromDateTime(_dateFilter.to),
        types: const {TransactionType.expense},
        activeOnly: true,
        currency: _currency?.code,
        text: _search.text,
      ),
      limit: 10000,
    );
    if (!mounted) return;
    setState(() {
      _rows = rows;
      _loading = false;
    });
  }

  Map<String, int> get _totals {
    final totals = <String, int>{};
    for (final t in _rows) {
      final code = t.sourceCurrency;
      if (code == null) continue;
      totals[code] = (totals[code] ?? 0) + (t.sourceAmountMinor ?? 0);
    }
    return totals;
  }

  Future<void> _runRow(_RowAction action, PostedTransaction t) async {
    switch (action) {
      case _RowAction.details:
        await TransactionDetailDialog.show(context, t.id);
      case _RowAction.edit:
        await ExpenseDialog.show(context, original: t);
      case _RowAction.delete:
        await TransactionActions.delete(context, t);
    }
  }

  Widget _rowMenu(PostedTransaction t, AppSession s) {
    return LedgerRowMenu(
      onSelected: (v) => _runRow(_RowAction.values.byName(v), t),
      items: [
        gfPopupMenuItem(value: _RowAction.details.name, label: 'جزئیات'),
        if (TransactionActions.canEdit(t, s)) gfPopupMenuItem(value: _RowAction.edit.name, label: 'ویرایش'),
        if (TransactionActions.canDelete(t, s))
          gfPopupMenuItem(value: _RowAction.delete.name, label: 'حذف', danger: true),
      ],
    );
  }

  @override
  Widget build(BuildContext context) {
    final s = context.watch<AppSession>();
    final totals = _totals;
    return PageScaffold(
      title: 'مصارف',
      subtitle: 'مصارف صرافی (کرایه، معاش، برق…) که از صندوق اصلی مشترک پرداخت می‌شوند',
      searchController: _search,
      searchHint: 'شماره سند یا شرح مصرف',
      onSearch: (_) => reload(),
      actions: [
        GfDateFilter(
          value: _dateFilter,
          onChanged: (v) {
            setState(() => _dateFilter = v);
            reload();
          },
        ),
        if (s.can(Permissions.transactionsPost))
          GfPrimaryButton(
            label: 'مصرف جدید',
            icon: Icons.add,
            onPressed: () => ExpenseDialog.show(context),
          ),
      ],
      body: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Wrap(
            spacing: 12,
            runSpacing: 8,
            children: [
              GfCountBox(label: 'تعداد مصارف', count: _rows.length, icon: AppAssets.expensesFilled),
              for (final e in totals.entries)
                _TotalBox(
                  label: 'مجموع ${s.currency(e.key)?.nameFa ?? e.key}',
                  value: MoneyFormat.amount(e.value, s.currency(e.key)),
                ),
            ],
          ),
          const SizedBox(height: AppSpacing.md),
          Expanded(
            child: LedgerTable(
              title: 'مصارف ثبت‌شده',
              titleCount: _rows.length,
              subtitle: 'برای جزئیات روی ردیف کلیک کنید؛ ویرایش و حذف از منوی ⋮ انتهای ردیف.',
              isLoading: _loading,
              minWidth: 760,
              itemLabel: 'مصرف',
              emptyText: 'مصرفی یافت نشد.',
              emptyHint: 'بازه تاریخ را تغییر دهید یا با «مصرف جدید» یک مصرف ثبت کنید.',
              actions: [
                GfMenuFilter<String?>(
                  value: _currency?.code,
                  width: 160,
                  options: [
                    const GfMenuFilterOption(
                      value: null,
                      label: 'همه ارزها',
                      icon: Icons.public_rounded,
                      subtitle: 'مصارف همه ارزها',
                    ),
                    for (final c in s.activeCurrencies)
                      GfMenuFilterOption(
                        value: c.code,
                        label: c.nameFa,
                        icon: Icons.payments_outlined,
                        subtitle: c.code,
                      ),
                  ],
                  onChanged: (code) {
                    setState(() => _currency = s.currency(code));
                    reload();
                  },
                ),
              ],
              columns: const [
                LedgerColumn.date(),
                LedgerColumn.reference(),
                LedgerColumn.description('شرح'),
                LedgerColumn.amount('مبلغ'),
                LedgerColumn.actions(),
              ],
              rows: [
                for (final t in _rows)
                  [
                    Text(DateFormatFa.business(t.effectiveDate), style: AppTypography.body),
                    Text(t.referenceNo, style: AppTypography.body),
                    Text(t.description ?? '—', style: AppTypography.body),
                    AmountText(
                      t.sourceAmountMinor ?? 0,
                      s.currency(t.sourceCurrency),
                      showName: true,
                      bold: true,
                    ),
                    _rowMenu(t, s),
                  ],
              ],
              onTapRow: (i) => TransactionDetailDialog.show(context, _rows[i].id),
            ),
          ),
        ],
      ),
    );
  }
}

/// Total amount of one currency, styled like [GfCountBox].
class _TotalBox extends StatelessWidget {
  const _TotalBox({required this.label, required this.value});

  final String label;
  final String value;

  @override
  Widget build(BuildContext context) {
    final color = transactionTypeColor(TransactionType.expense);
    return Container(
      constraints: const BoxConstraints(minWidth: 140),
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
      decoration: BoxDecoration(
        color: AppColors.card,
        borderRadius: AppRadius.card,
        border: Border.all(color: AppColors.border),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Text(label, style: AppTypography.label.copyWith(fontSize: 11)),
          const SizedBox(width: AppSpacing.sm),
          Text(
            value,
            textDirection: TextDirection.ltr,
            style: AppTypography.kpiValue.copyWith(fontSize: 20, color: color),
          ),
        ],
      ),
    );
  }
}
