import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../../application/posting_service.dart';
import '../../application/read_models.dart';
import '../../core/theme/app_colors.dart';
import '../../core/theme/app_spacing.dart';
import '../../core/theme/app_typography.dart';
import '../../core/widgets/widgets.dart';
import '../../domain/money/currency.dart';
import '../../domain/shared/business_date.dart';
import '../../domain/transactions/financial_command.dart';
import '../format/money_format.dart';
import '../providers/app_settings_provider.dart';
import '../session/app_session.dart';
import '../widgets/app_shell.dart';
import '../widgets/exchange_ui.dart';
import '../widgets/settings_kit.dart';
import '../widgets/transaction_detail_dialog.dart';
import '../widgets/workbench_kit.dart';

enum _CashKind { receipt, payment }

/// رسید (cash received from a customer) and برد (cash paid to a customer).
class CashTransactionPage extends StatefulWidget {
  const CashTransactionPage({super.key});

  @override
  State<CashTransactionPage> createState() => _CashTransactionPageState();
}

class _CashTransactionPageState extends State<CashTransactionPage> with RevisionReload {
  final _amount = TextEditingController();
  final _description = TextEditingController();

  _CashKind _kind = _CashKind.receipt;
  CustomerRecord? _customer;
  int? _drawerId;
  Currency? _currency;
  BusinessDate _date = BusinessDate.today();
  bool _saving = false;
  String _key = PostingService.newIdempotencyKey();
  PostedTransaction? _last;

  List<CustomerBalance> _balances = const [];
  Map<String, int> _cash = const {};

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      final s = context.read<AppSession>();
      final settings = context.read<AppSettingsProvider>();
      final drawers = s.activeDrawers;
      setState(() {
        _drawerId = drawers.any((d) => d.id == settings.selectedDrawerId)
            ? settings.selectedDrawerId
            : (drawers.isEmpty ? null : drawers.first.id);
        final currencies = s.activeCurrencies;
        _currency = currencies.isEmpty ? null : currencies.first;
      });
      reload();
    });
  }

  @override
  void dispose() {
    _amount.dispose();
    _description.dispose();
    super.dispose();
  }

  @override
  Future<void> reload() async {
    final s = session.services;
    final customer = _customer;
    final balances =
        customer == null ? const <CustomerBalance>[] : await s.queries.customerBalances(customer.id);
    final cash = _drawerId == null
        ? const <String, int>{}
        : await s.queries.cashBalances(drawerId: _drawerId);
    if (!mounted) return;
    setState(() {
      _balances = balances;
      _cash = cash;
    });
  }

  String get _title => switch (_kind) {
        _CashKind.receipt => 'رسید',
        _CashKind.payment => 'برد',
      };

  int? get _minor {
    final c = _currency;
    if (c == null) return null;
    final minor = MoneyFormat.tryParse(_amount.text, c);
    return minor == null || minor <= 0 ? null : minor;
  }

  Future<void> _submit() async {
    final currency = _currency, drawer = _drawerId;
    if (currency == null || drawer == null) {
      GfToast.error(context, 'صندوق اصلی و ارز را انتخاب کنید.');
      return;
    }
    final minor = MoneyFormat.tryParse(_amount.text, currency);
    if (minor == null || minor <= 0) {
      GfToast.error(context,
          'مبلغ معتبر نیست (حداکثر ${currency.precision} رقم اعشار برای ${currency.nameFa}).');
      return;
    }
    final description = _description.text.trim();
    final customer = _customer;
    if (customer == null) {
      GfToast.error(context, 'مشتری را انتخاب کنید.');
      return;
    }

    final what = switch (_kind) {
      _CashKind.receipt => 'دریافت ${MoneyFormat.withName(minor, currency)} نقد از ${customer.name}',
      _CashKind.payment => 'پرداخت ${MoneyFormat.withName(minor, currency)} نقد به ${customer.name}',
    };
    final ok = await GfConfirmDialog.show(
      context,
      title: 'تأیید $_title',
      message: '$what\nتاریخ: ${DateFormatFa.business(_date)}\n'
          'پس از ثبت، از روزنامچه قابل ویرایش یا حذف است.',
      confirmLabel: 'ثبت نهایی',
      cancelLabel: 'انصراف',
    );
    if (!ok || !mounted) return;

    final FinancialCommand cmd = switch (_kind) {
      _CashKind.receipt => ReceiptCommand(
          idempotencyKey: _key,
          effectiveDate: _date,
          description: description.isEmpty ? null : description,
          customerId: customer.id,
          drawerId: drawer,
          currency: currency.code,
          amountMinor: minor,
        ),
      _CashKind.payment => PaymentCommand(
          idempotencyKey: _key,
          effectiveDate: _date,
          description: description.isEmpty ? null : description,
          customerId: customer.id,
          drawerId: drawer,
          currency: currency.code,
          amountMinor: minor,
        ),
    };

    setState(() => _saving = true);
    final s = context.read<AppSession>();
    final posted = await runAction(context, () => s.services.posting.post(cmd, s.actor));
    if (!mounted) return;
    setState(() {
      _saving = false;
      if (posted != null) {
        _last = posted;
        _key = PostingService.newIdempotencyKey();
        _amount.clear();
        _description.clear();
      }
    });
    if (posted != null) {
      GfToast.success(context, '$_title ثبت شد — شماره سند ${posted.referenceNo}');
    }
  }

  // ------------------------------------------------------------------ form

  Widget _partySection(SettingsMetrics m, AppSession s) {
    final drawer = DrawerPicker(
      value: _drawerId,
      onChanged: (id) {
        setState(() => _drawerId = id);
        context.read<AppSettingsProvider>().setSelectedDrawerId(id);
        reload();
      },
    );
    final date = BusinessDateField(value: _date, onChanged: (d) => setState(() => _date = d));
    return WorkbenchSection(
      step: 1,
      title: 'مشتری و صندوق اصلی',
      subtitle: switch (_kind) {
        _CashKind.receipt => 'نقد از کدام مشتری دریافت و به صندوق اصلی مشترک اضافه می‌شود؟',
        _CashKind.payment => 'نقد به کدام مشتری از صندوق اصلی مشترک پرداخت می‌شود؟ (حداکثر تا موجودی کل صندوق)',
      },
      padding: m.cardPadding,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          WorkbenchPartyFields(
            gap: m.fieldGap,
            customer: CustomerPickerField(
              selected: _customer,
              onSelected: (c) {
                setState(() => _customer = c);
                reload();
              },
            ),
            drawer: drawer,
            date: date,
          ),
          if (_customer != null) ...[
            SizedBox(height: m.fieldGap),
            Wrap(
              spacing: 8,
              runSpacing: 8,
              crossAxisAlignment: WrapCrossAlignment.center,
              children: [
                Text('مانده فعلی حساب:', style: AppTypography.caption.copyWith(color: AppColors.textSecondary)),
                if (_balances.isEmpty)
                  GfStatusBadge(label: 'تسویه', color: AppColors.textMuted, compact: true)
                else
                  for (final b in _balances)
                    GfStatusBadge(
                      label: MoneyFormat.position(b.positionMinor, s.currency(b.currency)),
                      color: b.positionMinor > 0 ? AppColors.success : AppColors.error,
                      compact: true,
                    ),
              ],
            ),
          ],
        ],
      ),
    );
  }

  /// [extra] is the spare page height below the form; the description field
  /// grows into it so the card reaches the bottom of the page.
  Widget _amountSection(SettingsMetrics m, double extra) {
    final currency = _currency;
    return WorkbenchSection(
      step: 2,
      title: 'مبلغ و شرح',
      subtitle: 'شرح برای رسید و برد اختیاری است.',
      padding: m.cardPadding,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          SettingsFormRow(
            gap: m.fieldGap,
            left: CurrencyPicker(value: currency, onChanged: (c) => setState(() => _currency = c)),
            right: AmountField(
              controller: _amount,
              label: 'مبلغ ${currency?.nameFa ?? ''}',
              onChanged: (_) => setState(() {}),
            ),
          ),
          SizedBox(height: m.fieldGap),
          GfTextField(
            label: 'شرح (اختیاری)',
            controller: _description,
            onChanged: (_) => setState(() {}),
            minLines: 1,
            maxLines: 2,
            expands: extra > 0,
            height: extra > 0 ? AppSpacing.controlHeightOf(context) + extra : null,
          ),
        ],
      ),
    );
  }

  // --------------------------------------------------------------- summary

  Widget _summary(AppSession s, double panelHeight) {
    final currency = _currency;
    final minor = _minor;
    final customer = _customer;
    final incoming = _kind == _CashKind.receipt;
    final ready = currency != null && _drawerId != null && minor != null && customer != null;

    final children = <Widget>[];
    final bottom = <Widget>[];
    final placeholder = currency == null || minor == null || customer == null;
    if (placeholder) {
      children.add(WorkbenchHint(
        icon: Icons.receipt_long_outlined,
        text: 'مشتری، ارز و مبلغ را وارد کنید.',
      ));
    } else {
      final cash = _cash[currency.code] ?? 0;
      final cashAfter = incoming ? cash + minor : cash - minor;
      var position = 0;
      for (final b in _balances) {
        if (b.currency == currency.code) position = b.positionMinor;
      }
      final positionAfter = incoming ? position + minor : position - minor;
      String? drawerName;
      for (final d in s.activeDrawers) {
        if (d.id == _drawerId) drawerName = d.nameFa;
      }

      children.addAll([
        WorkbenchDealCard(
          legs: [
            WorkbenchDealLeg(
              incoming: incoming,
              label: incoming ? 'دریافت' : 'پرداخت',
              amount: MoneyFormat.withName(minor, currency),
              tag: 'نقد',
              note: _description.text.trim().isEmpty ? null : _description.text.trim(),
              amountColor: cashAfter < 0 ? AppColors.error : null,
            ),
          ],
        ),
        WorkbenchInfoTiles(
          items: [
            ('صندوق', drawerName ?? '—'),
            ('تاریخ', DateFormatFa.business(_date)),
          ],
        ),
        if (cashAfter < 0)
          const InfoBanner('موجودی صندوق کافی نیست.', tone: BannerTone.error),
      ]);

      // Result of the operation, pinned above the register button.
      bottom.addAll([
        WorkbenchBalanceChange(
          flat: true,
          icon: Icons.point_of_sale_outlined,
          label: 'موجودی صندوق (${currency.nameFa})',
          before: MoneyFormat.amount(cash, currency),
          after: MoneyFormat.amount(cashAfter, currency),
          afterColor: cashAfter < 0 ? AppColors.error : (incoming ? AppColors.success : null),
        ),
        WorkbenchBalanceChange(
          flat: true,
          icon: Icons.account_balance_wallet_outlined,
          label: 'حساب مشتری (${currency.nameFa})',
          before: MoneyFormat.positionShort(position, currency),
          after: MoneyFormat.positionShort(positionAfter, currency),
          afterColor: positionAfter < 0 ? AppColors.error : AppColors.success,
        ),
      ]);
    }

    return WorkbenchSummaryPanel(
      icon: incoming ? Icons.south_west_rounded : Icons.north_east_rounded,
      title: 'خلاصه $_title',
      subtitle: _customer?.name,
      accent: incoming ? AppColors.success : AppColors.info,
      // Fixed size, so the panel does not change height with its content.
      height: panelHeight,
      centerChildren: placeholder,
      // Always clickable and visible: while incomplete it is dimmed and a
      // click explains what is missing (toast from _submit); while saving
      // it shows the spinner.
      footer: Opacity(
        opacity: ready || _saving ? 1 : 0.6,
        child: GfPrimaryButton(
          label: 'ثبت $_title',
          icon: Icons.check,
          expanded: true,
          isLoading: _saving,
          onPressed: _saving ? null : _submit,
        ),
      ),
      children: children,
      bottom: bottom,
    );
  }

  Widget _lastCard(AppSession s, SettingsMetrics m) {
    final last = _last!;
    return SettingsSectionCard(
      icon: Icons.history,
      title: 'آخرین سند ثبت‌شده',
      padding: m.cardPadding,
      trailing: GfStatusBadge(label: last.referenceNo, color: AppColors.success, compact: true),
      actions: [
        GfSecondaryButton(
          label: 'جزئیات',
          icon: Icons.receipt_long_outlined,
          compact: true,
          onPressed: () => TransactionDetailDialog.show(context, last.id),
        ),
      ],
      child: Text(
        '${last.type.labelFa} ${MoneyFormat.withName(last.sourceAmountMinor ?? 0, s.currency(last.sourceCurrency))}'
        '${last.customerName == null ? '' : ' — ${last.customerName}'}',
        style: AppTypography.body,
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final s = context.watch<AppSession>();
    return PageScaffold(
      title: 'رسید و برد',
      body: WorkbenchLayout(
        main: (m) => [
          WorkbenchModeSelector<_CashKind>(
            gap: m.fieldGap,
            value: _kind,
            onChanged: (v) => setState(() => _kind = v),
            options: [
              WorkbenchModeOption(
                _CashKind.receipt,
                'رسید',
                'دریافت نقد از مشتری؛ به طلب مشتری افزوده می‌شود.',
                Icons.south_west_rounded,
                color: AppColors.success,
              ),
              WorkbenchModeOption(
                _CashKind.payment,
                'برد',
                'پرداخت نقد به مشتری؛ از طلب مشتری کم می‌شود.',
                Icons.north_east_rounded,
                color: AppColors.info,
              ),
            ],
          ),
          _partySection(m, s),
        ],
        last: (m, extra) => _amountSection(m, extra),
        side: (m, h) => [
          _summary(s, h),
          if (_last != null) _lastCard(s, m),
        ],
      ),
    );
  }
}
