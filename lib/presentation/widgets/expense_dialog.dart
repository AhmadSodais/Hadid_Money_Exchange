import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../../application/posting_service.dart';
import '../../application/read_models.dart';
import '../../core/theme/app_colors.dart';
import '../../core/theme/app_typography.dart';
import '../../core/widgets/widgets.dart';
import '../../domain/money/currency.dart';
import '../../domain/shared/business_date.dart';
import '../../domain/transactions/financial_command.dart';
import '../format/money_format.dart';
import '../providers/app_settings_provider.dart';
import '../session/app_session.dart';
import 'exchange_ui.dart';

/// Creates a new expense, or edits [original] through
/// [PostingService.correct] (reversal on the original date plus the corrected
/// version). Returns the posted transaction, or null when cancelled.
class ExpenseDialog extends StatefulWidget {
  const ExpenseDialog({super.key, this.original});

  final PostedTransaction? original;

  static Future<PostedTransaction?> show(BuildContext context, {PostedTransaction? original}) {
    return showDialog<PostedTransaction>(
      context: context,
      builder: (_) => ChangeNotifierProvider.value(
        value: context.read<AppSession>(),
        child: ExpenseDialog(original: original),
      ),
    );
  }

  @override
  State<ExpenseDialog> createState() => _ExpenseDialogState();
}

class _ExpenseDialogState extends State<ExpenseDialog> {
  final _amount = TextEditingController();
  final _description = TextEditingController();
  final _reason = TextEditingController();
  final String _key = PostingService.newIdempotencyKey();

  int? _drawerId;
  Currency? _currency;
  late BusinessDate _date;
  late final String _initial;
  bool _saving = false;
  Map<String, int> _cash = const {};

  PostedTransaction? get _o => widget.original;
  bool get _editing => _o != null;

  @override
  void initState() {
    super.initState();
    final s = context.read<AppSession>();
    final drawers = s.activeDrawers;
    final pref = context.read<AppSettingsProvider>().selectedDrawerId;
    final fallbackDrawer = drawers.any((d) => d.id == pref) ? pref : drawers.firstOrNull?.id;
    final o = _o;
    if (o == null) {
      _drawerId = fallbackDrawer;
      _currency = s.activeCurrencies.firstOrNull;
      _date = BusinessDate.today();
    } else {
      _drawerId = o.drawerId ?? fallbackDrawer;
      _currency = s.currency(o.sourceCurrency);
      _date = o.effectiveDate;
      final c = _currency;
      if (c != null) _amount.text = MoneyFormat.editable(o.sourceAmountMinor ?? 0, c);
      _description.text = o.description ?? '';
    }
    _initial = _signature();
    _loadCash();
  }

  @override
  void dispose() {
    _amount.dispose();
    _description.dispose();
    _reason.dispose();
    super.dispose();
  }

  Future<void> _loadCash() async {
    final drawer = _drawerId;
    if (drawer == null) return;
    final cash = await context.read<AppSession>().services.queries.cashBalances(drawerId: drawer);
    if (mounted) setState(() => _cash = cash);
  }

  String _signature() => [
        _date.iso,
        _drawerId,
        _currency?.code,
        _currency == null ? _amount.text : MoneyFormat.tryParse(_amount.text, _currency!),
        _description.text.trim(),
      ].join('|');

  /// Cash this expense may use: the drawer balance, plus the original amount
  /// when editing (it is reversed in the same database transaction).
  int? _available() {
    final c = _currency;
    if (c == null || _drawerId == null) return null;
    var cash = _cash[c.code] ?? 0;
    final o = _o;
    if (o != null && o.isActive && o.drawerId == _drawerId && o.sourceCurrency == c.code) {
      cash += o.sourceAmountMinor ?? 0;
    }
    return cash;
  }

  Future<void> _save() async {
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
    if (description.isEmpty) {
      GfToast.error(context, 'شرح مصرف الزامی است.');
      return;
    }
    final reason = _reason.text.trim();
    if (_editing) {
      if (_signature() == _initial) {
        GfToast.info(context, 'تغییری ایجاد نشده است.');
        return;
      }
      if (reason.isEmpty) {
        GfToast.error(context, 'دلیل ویرایش را بنویسید (برای سوابق ممیزی الزامی است).');
        return;
      }
    }

    final cmd = ExpenseCommand(
      idempotencyKey: _key,
      effectiveDate: _date,
      description: description,
      drawerId: drawer,
      currency: currency.code,
      amountMinor: minor,
    );

    setState(() => _saving = true);
    final s = context.read<AppSession>();
    final o = _o;
    final PostedTransaction? result = o == null
        ? await runAction(context, () => s.services.posting.post(cmd, s.actor))
        : await runAction(
            context,
            () => s.services.posting.correct(
              transactionId: o.id,
              replacement: cmd,
              reason: reason,
              actor: s.actor,
            ),
          );
    if (!mounted) return;
    setState(() => _saving = false);
    if (result == null) return;
    GfToast.success(
      context,
      o == null ? 'مصرف ثبت شد — شماره سند ${result.referenceNo}' : 'مصرف ${o.referenceNo} ویرایش شد.',
    );
    Navigator.of(context).pop(result);
  }

  @override
  Widget build(BuildContext context) {
    final currency = _currency;
    final available = _available();
    final minor = currency == null ? null : MoneyFormat.tryParse(_amount.text, currency);
    final over = available != null && minor != null && minor > available;
    final o = _o;
    return GfDialogShell(
      icon: o == null ? Icons.add_card_outlined : Icons.edit_note_outlined,
      iconColor: transactionTypeColor(TransactionType.expense),
      title: o == null ? 'ثبت مصرف جدید' : 'ویرایش مصرف — ${o.referenceNo}',
      subtitle: o == null
          ? 'پرداخت هزینه‌های صرافی (کرایه، معاش، برق…) از صندوق اصلی مشترک'
          : 'ثبت اصلی: ${DateFormatFa.business(o.effectiveDate)}',
      cancelLabel: 'انصراف',
      onCancel: () => Navigator.of(context).pop(),
      primaryLabel: o == null ? 'ثبت مصرف' : 'ذخیره ویرایش',
      primaryIcon: Icons.save_outlined,
      onPrimary: _save,
      saving: _saving,
      maxWidth: 560,
      maxHeight: 760,
      body: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        mainAxisSize: MainAxisSize.min,
        children: [
          if (o != null) ...[
            const InfoBanner(
              'با ذخیره، اثر سند قبلی در همان تاریخ خنثی و نسخه اصلاح‌شده ثبت می‌شود. '
              'موجودی صندوق و بیلانس روزها خودکار دوباره محاسبه می‌شوند و سابقه برای ممیزی حفظ می‌شود.',
            ),
            const SizedBox(height: 14),
          ],
          DialogResponsiveRow(children: [
            DrawerPicker(
              value: _drawerId,
              onChanged: (id) {
                setState(() => _drawerId = id);
                _loadCash();
              },
            ),
            BusinessDateField(value: _date, onChanged: (d) => setState(() => _date = d)),
          ]),
          const SizedBox(height: 12),
          DialogResponsiveRow(children: [
            CurrencyPicker(value: currency, onChanged: (c) => setState(() => _currency = c)),
            AmountField(
              controller: _amount,
              label: 'مبلغ ${currency?.nameFa ?? ''}',
              onChanged: (_) => setState(() {}),
            ),
          ]),
          if (available != null && currency != null) ...[
            const SizedBox(height: 8),
            Text(
              'موجودی قابل برداشت ${currency.nameFa}: ${MoneyFormat.amount(available, currency)}',
              style: AppTypography.caption.copyWith(
                color: over ? AppColors.error : AppColors.textSecondary,
              ),
            ),
          ],
          if (over) ...[
            const SizedBox(height: 8),
            const InfoBanner(
              'مبلغ مصرف نمی‌تواند از موجودی صندوق اصلی مشترک بیشتر باشد.',
              tone: BannerTone.error,
            ),
          ],
          const SizedBox(height: 12),
          GfTextField(
            label: 'شرح مصرف',
            hint: 'مثلاً کرایه دفتر، برق، معاش…',
            required: true,
            controller: _description,
            onChanged: (_) => setState(() {}),
            minLines: 2,
            maxLines: 3,
          ),
          if (o != null) ...[
            const SizedBox(height: 12),
            GfTextField(
              label: 'دلیل ویرایش',
              hint: 'مثلاً مبلغ اشتباه وارد شده بود',
              required: true,
              controller: _reason,
              minLines: 1,
              maxLines: 2,
            ),
          ],
        ],
      ),
    );
  }
}
