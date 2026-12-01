import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../../application/posting_service.dart';
import '../../application/rate_service.dart';
import '../../application/read_models.dart';
import '../../core/theme/app_colors.dart';
import '../../core/theme/app_typography.dart';
import '../../core/utils/formatters.dart';
import '../../core/widgets/widgets.dart';
import '../../domain/errors/domain_errors.dart';
import '../../domain/exchange/exchange_rate.dart';
import '../../domain/money/currency.dart';
import '../../domain/money/decimal.dart';
import '../../domain/shared/business_date.dart';
import '../../domain/transactions/financial_command.dart';
import '../format/money_format.dart';
import '../session/app_session.dart';
import 'exchange_ui.dart';

/// Start of the note stored on a conversion that pays off a debt (see
/// [CurrencyConversionDialog]); lists use it to tell the two kinds apart.
const kDebtPaymentNote = 'پرداخت بدهی';

/// تبدیل ارز: converts part of a customer's balance from one currency into
/// another (e.g. 10,000 AFN → USD at the dollar rate). A second mode pays a
/// debt with a held currency.
///
/// Convert flow: enter source amount + rate → destination amount is filled
/// and stays editable (editing it recalculates the rate).
class CurrencyConversionDialog extends StatefulWidget {
  const CurrencyConversionDialog({
    super.key,
    required this.customer,
    required this.balances,
    this.initialFrom,
  });

  final CustomerRecord customer;
  final List<CustomerBalance> balances;
  final String? initialFrom;

  static Future<void> show(
    BuildContext context, {
    required CustomerRecord customer,
    required List<CustomerBalance> balances,
    String? initialFrom,
  }) {
    return showDialog<void>(
      context: context,
      builder: (_) => ChangeNotifierProvider.value(
        value: context.read<AppSession>(),
        child: CurrencyConversionDialog(customer: customer, balances: balances, initialFrom: initialFrom),
      ),
    );
  }

  @override
  State<CurrencyConversionDialog> createState() => _CurrencyConversionDialogState();
}

enum _Mode { convert, settle }

typedef _Preview = ({int? fromMinor, int? toMinor, int? baseMinor, Decimal? rate, String? error});

class _CurrencyConversionDialogState extends State<CurrencyConversionDialog> {
  /// Primary amount — in convert: held currency; in settle: debt currency.
  final _amount = TextEditingController();

  /// Editable result — in convert: received currency; in settle: withdrawal.
  final _result = TextEditingController();
  final _rate = TextEditingController();

  _Mode _mode = _Mode.convert;

  /// Currency leaving the customer's held balance.
  Currency? _from;

  /// Currency credited (convert) or debt currency being paid (settle).
  Currency? _to;

  /// Rate as `1 base = rate quote`. Prefer `1 foreign = ? local`.
  bool _fromIsBase = false;
  bool _rateEdited = false;
  bool _resultEdited = false;
  BoardRate? _board;
  BusinessDate _date = BusinessDate.today();
  bool _saving = false;
  final String _key = PostingService.newIdempotencyKey();

  @override
  void initState() {
    super.initState();
    final s = context.read<AppSession>();
    final held = _heldCurrencies(s.activeCurrencies);
    _from = held.where((c) => c.code == widget.initialFrom).firstOrNull ?? held.firstOrNull;
    final toChoices = _toChoices(s.activeCurrencies);
    _to = toChoices.where((c) => c.code == 'USD').firstOrNull ?? toChoices.firstOrNull;
    WidgetsBinding.instance.addPostFrameCallback((_) => _loadRate());
  }

  @override
  void dispose() {
    _amount.dispose();
    _result.dispose();
    _rate.dispose();
    super.dispose();
  }

  int _position(String code) {
    var total = 0;
    for (final b in widget.balances) {
      if (b.currency == code) total += b.positionMinor;
    }
    return total;
  }

  List<Currency> _heldCurrencies(List<Currency> all) => [
        for (final c in all)
          if (_position(c.code) > 0) c,
      ];

  List<Currency> _debtCurrencies(List<Currency> all) => [
        for (final c in all)
          if (_position(c.code) < 0) c,
      ];

  List<Currency> _toChoices(List<Currency> all) => _mode == _Mode.settle
      ? _debtCurrencies(all)
      : [
          for (final c in all)
            if (c != _from) c,
        ];

  int _fullDebtMinor(Currency? to) {
    if (to == null) return 0;
    final position = _position(to.code);
    return position < 0 ? -position : 0;
  }

  Currency? get _base => _fromIsBase ? _from : _to;
  Currency? get _quote => _fromIsBase ? _to : _from;

  Currency? get _amountCurrency => _mode == _Mode.settle ? _to : _from;
  Currency? get _resultCurrency => _mode == _Mode.settle ? _from : _to;

  Decimal? get _boardRate {
    final b = _board;
    if (b == null) return null;
    return _fromIsBase ? b.buyRate : b.sellRate;
  }

  void _setMode(_Mode mode) {
    if (mode == _mode) return;
    final all = context.read<AppSession>().activeCurrencies;
    setState(() {
      _mode = mode;
      _rateEdited = false;
      _resultEdited = false;
      _amount.clear();
      _result.clear();
      _to = _toChoices(all).firstOrNull;
      if (mode == _Mode.settle) {
        final debt = _fullDebtMinor(_to);
        if (_to != null && debt > 0) _amount.text = MoneyFormat.amount(debt, _to!);
      }
    });
    _loadRate();
  }

  Future<void> _loadRate() async {
    final from = _from, to = _to;
    if (from == null || to == null || from == to) {
      setState(() {
        _board = null;
        if (!_rateEdited) _rate.clear();
        _syncResultFromRate();
      });
      return;
    }
    final rates = context.read<AppSession>().services.rates;
    var fromIsBase = from.sortOrder > to.sortOrder;
    var board = fromIsBase ? await rates.latest(from.code, to.code) : await rates.latest(to.code, from.code);
    if (board == null) {
      final opposite = fromIsBase ? await rates.latest(to.code, from.code) : await rates.latest(from.code, to.code);
      if (opposite != null) {
        board = opposite;
        fromIsBase = !fromIsBase;
      }
    }
    if (!mounted || from != _from || to != _to) return;
    setState(() {
      _fromIsBase = fromIsBase;
      _board = board;
      if (!_rateEdited) {
        _rate.text = _boardRate?.toCanonical() ?? '';
        _resultEdited = false;
      }
      if (_mode == _Mode.settle && !_resultEdited) {
        final debt = _fullDebtMinor(to);
        if (debt > 0 && _amount.text.trim().isEmpty) {
          _amount.text = MoneyFormat.amount(debt, to);
        }
      }
      _syncResultFromRate();
    });
  }

  void _useBoardRate() {
    setState(() {
      _rateEdited = false;
      _resultEdited = false;
      _rate.text = _boardRate?.toCanonical() ?? '';
      _syncResultFromRate();
    });
  }

  /// Fills the result from `مبلغ × نرخ`, like خرید ارز.
  void _syncResultFromRate() {
    if (_resultEdited) return;
    final p = _preview();
    final currency = _resultCurrency;
    final minor = _mode == _Mode.settle ? p.fromMinor : p.toMinor;
    _result.text = minor == null || currency == null ? '' : MoneyFormat.amount(minor, currency);
  }

  /// Derives the rate from amount ÷ result so a typed total sticks.
  void _syncRateFromResult() {
    final amountCur = _amountCurrency, resultCur = _resultCurrency;
    final base = _base, quote = _quote;
    if (amountCur == null || resultCur == null || base == null || quote == null) return;
    final amountMinor = MoneyFormat.tryParse(_amount.text, amountCur);
    final resultMinor = MoneyFormat.tryParse(_result.text, resultCur);
    if (amountMinor == null || amountMinor <= 0 || resultMinor == null || resultMinor <= 0) return;

    final fromMinor = _mode == _Mode.settle ? resultMinor : amountMinor;
    final toMinor = _mode == _Mode.settle ? amountMinor : resultMinor;
    final baseMinor = _fromIsBase ? fromMinor : toMinor;
    final quoteMinor = _fromIsBase ? toMinor : fromMinor;
    try {
      final rate = quote
          .toDecimal(quoteMinor)
          .divide(base.toDecimal(baseMinor), base.rateScale, RoundingMode.halfUp);
      if (!rate.isPositive) return;
      _rate.text = rate.toCanonical();
      _rateEdited = true;
    } on DomainError {
      // Preview shows the validation message.
    }
  }

  _Preview _preview() {
    const empty = (fromMinor: null, toMinor: null, baseMinor: null, rate: null, error: null);
    _Preview fail(String message) =>
        (fromMinor: null, toMinor: null, baseMinor: null, rate: null, error: message);
    final from = _from, to = _to, base = _base, quote = _quote;
    if (from == null || to == null || base == null || quote == null) return empty;
    if (from == to) return fail('ارز مبدأ و مقصد نباید یکی باشند.');
    if (_amount.text.trim().isEmpty || _rate.text.trim().isEmpty) return empty;
    try {
      final rate = Decimal.parse(_rate.text.replaceAll(',', ''));
      final exchangeRate = ExchangeRate.of(base, quote, rate);
      final amountCur = _amountCurrency!;
      final amountMinor = MoneyFormat.parse(_amount.text, amountCur);
      if (amountMinor <= 0) return fail('مبلغ باید بزرگتر از صفر باشد.');

      // Settle keeps the debt exact; convert keeps the source amount exact.
      final divideMode = _mode == _Mode.settle ? RoundingMode.up : RoundingMode.halfUp;
      final int baseMinor;
      final int quoteMinor;
      if (amountCur == base) {
        baseMinor = amountMinor;
        quoteMinor = exchangeRate.convert(baseMinor);
      } else {
        baseMinor = quote.toDecimal(amountMinor).divide(rate, base.precision, divideMode).toMinor(base.precision);
        quoteMinor = baseMinor <= 0 ? 0 : exchangeRate.convert(baseMinor);
      }
      if (quoteMinor <= 0) return fail('مبلغ معادل پس از گرد کردن صفر می‌شود.');
      return (
        fromMinor: _fromIsBase ? baseMinor : quoteMinor,
        toMinor: _fromIsBase ? quoteMinor : baseMinor,
        baseMinor: baseMinor,
        rate: rate,
        error: null,
      );
    } on DomainError catch (e) {
      return fail(e.message);
    }
  }

  String? _overBalanceError(_Preview p) {
    final from = _from;
    if (from == null || p.fromMinor == null) return null;
    final held = _position(from.code);
    if (p.fromMinor! <= held) return null;
    return 'مشتری فقط ${MoneyFormat.withName(held, from)} دارد و بیشتر از آن قابل تبدیل نیست.';
  }

  Future<void> _save() async {
    final p = _preview();
    final from = _from, to = _to, base = _base, quote = _quote;
    if (p.error != null || p.baseMinor == null || from == null || to == null || base == null || quote == null) {
      GfToast.error(context, p.error ?? 'ارز، مبلغ و نرخ را کامل وارد کنید.');
      return;
    }
    final over = _overBalanceError(p);
    if (over != null) {
      GfToast.error(context, over);
      return;
    }
    if (_mode == _Mode.settle) {
      final debt = _fullDebtMinor(to);
      final paying = MoneyFormat.tryParse(_amount.text, to) ?? 0;
      if (debt > 0 && paying > debt) {
        GfToast.error(context, 'مقدار بدهی بیشتر از بدهی مشتری است.');
        return;
      }
    }
    final s = context.read<AppSession>();
    final drawerId = s.activeDrawers.firstOrNull?.id;
    if (drawerId == null) {
      GfToast.error(context, 'صندوق اصلی فعال پیدا نشد.');
      return;
    }
    final settle = _mode == _Mode.settle;
    final cmd = ExchangeCommand(
      idempotencyKey: _key,
      effectiveDate: _date,
      description: settle
          ? '$kDebtPaymentNote ${to.nameFa} با ${from.nameFa}'
          : 'تبدیل ${from.nameFa} به ${to.nameFa}',
      direction: _fromIsBase ? ExchangeDirection.buy : ExchangeDirection.sell,
      customerId: widget.customer.id,
      drawerId: drawerId,
      baseCurrency: base.code,
      quoteCurrency: quote.code,
      baseAmountMinor: p.baseMinor!,
      rate: p.rate!,
      baseSettlement: Settlement.customer,
      quoteSettlement: Settlement.customer,
    );
    setState(() => _saving = true);
    final posted = await runAction(
      context,
      () => s.services.posting.post(cmd, s.actor),
      success: settle ? 'بدهی پرداخت شد.' : 'تبدیل ارز ثبت شد.',
    );
    if (!mounted) return;
    setState(() => _saving = false);
    if (posted != null) Navigator.of(context).pop();
  }

  @override
  Widget build(BuildContext context) {
    final s = context.watch<AppSession>();
    final from = _from, to = _to;
    final amountCur = _amountCurrency;
    final resultCur = _resultCurrency;
    final p = _preview();
    final settle = _mode == _Mode.settle;
    final held = _heldCurrencies(s.activeCurrencies);
    final debts = _debtCurrencies(s.activeCurrencies);
    final board = _boardRate;

    final notes = <Widget>[];
    if (held.isEmpty) {
      notes.add(const InfoBanner('این مشتری ارزی ندارد که تبدیل شود.', tone: BannerTone.warning));
    } else if (p.error != null) {
      notes.add(InfoBanner(p.error!, tone: BannerTone.error));
    } else {
      final over = _overBalanceError(p);
      if (over != null) {
        notes.add(InfoBanner(over, tone: BannerTone.error));
      } else if (settle && p.toMinor != null && to != null) {
        final after = _position(to.code) + p.toMinor!;
        notes.add(
          after < 0
              ? InfoBanner('${MoneyFormat.withName(-after, to)} بدهی باقی می‌ماند.')
              : InfoBanner(
                  after == 0
                      ? 'بدهی کامل پرداخت می‌شود و حساب صاف می‌شود.'
                      : 'بدهی کامل پرداخت می‌شود و ${MoneyFormat.withName(after, to)} طلب مشتری باقی می‌ماند.',
                  tone: BannerTone.success,
                ),
        );
      }
    }

    final leftPicker = CurrencyPicker(
      label: settle ? 'ارز بدهی' : 'ارز مبدأ',
      value: settle ? to : from,
      currencies: settle ? debts : held,
      onChanged: (c) {
        setState(() {
          _rateEdited = false;
          _resultEdited = false;
          _result.clear();
          if (settle) {
            _to = c;
            final debt = _fullDebtMinor(c);
            _amount.text = debt > 0 ? MoneyFormat.amount(debt, c) : '';
          } else {
            _from = c;
            if (_to == c) _to = _toChoices(s.activeCurrencies).firstOrNull;
            _amount.clear();
          }
        });
        _loadRate();
      },
    );
    final rightPicker = CurrencyPicker(
      label: settle ? 'ارز موجودی' : 'ارز مقصد',
      value: settle ? from : to,
      currencies: settle ? held : _toChoices(s.activeCurrencies),
      onChanged: (c) {
        setState(() {
          _rateEdited = false;
          _resultEdited = false;
          _result.clear();
          if (settle) {
            _from = c;
          } else {
            _to = c;
          }
        });
        _loadRate();
      },
    );

    final amountIsBase = amountCur != null && amountCur == _base;
    final convertHint = amountCur == null || resultCur == null || _base == null || _quote == null
        ? 'مبلغ مقصد از روی مبلغ و نرخ حساب می‌شود و قابل ویرایش است.'
        : amountIsBase
            ? 'مبلغ ${resultCur.nameFa} = مبلغ ${amountCur.nameFa} × نرخ. با تغییر مبلغ ${resultCur.nameFa}، نرخ تنظیم می‌شود.'
            : 'مبلغ ${resultCur.nameFa} = مبلغ ${amountCur.nameFa} ÷ نرخ '
                '(نرخ: ۱ ${_base!.nameFa} = ? ${_quote!.nameFa}). با تغییر مبلغ ${resultCur.nameFa}، نرخ تنظیم می‌شود.';

    final amountField = AmountField(
      controller: _amount,
      label: settle
          ? 'مبلغ بدهی ${amountCur?.nameFa ?? ''}'
          : 'مبلغ ${amountCur?.nameFa ?? ''}',
      hint: settle ? '0' : (from == null ? '0' : MoneyFormat.amount(_position(from.code), from)),
      onChanged: (_) => setState(() {
        _resultEdited = false;
        _syncResultFromRate();
      }),
    );
    final rateField = GfTextField(
      label: _base == null || _quote == null
          ? 'نرخ'
          : 'هر ۱ ${_base!.nameFa} چند ${_quote!.nameFa}؟',
      hint: '0',
      controller: _rate,
      required: true,
      textAlign: TextAlign.end,
      keyboardType: const TextInputType.numberWithOptions(decimal: true),
      inputFormatters: const [ThousandsSeparatorInputFormatter()],
      onChanged: (_) => setState(() {
        _rateEdited = true;
        _resultEdited = false;
        _syncResultFromRate();
      }),
    );
    final resultField = AmountField(
      controller: _result,
      label: settle
          ? 'مبلغ برداشت ${resultCur?.nameFa ?? ''}'
          : 'مبلغ ${resultCur?.nameFa ?? ''} (نتیجه)',
      hint: 'قابل ویرایش',
      onChanged: (_) => setState(() {
        _resultEdited = true;
        _syncRateFromResult();
      }),
    );

    final rateHint = Row(
      children: [
        Icon(Icons.info_outline, size: 14, color: AppColors.textMuted),
        const SizedBox(width: 6),
        Expanded(
          child: Text(
            board == null
                ? 'برای این جفت ارز نرخ تابلو ثبت نشده است.'
                : 'نرخ تابلو: ۱ ${_base?.nameFa ?? ''} = ${MoneyFormat.decimal(board)} ${_quote?.nameFa ?? ''}',
            style: AppTypography.caption.copyWith(color: AppColors.textSecondary),
          ),
        ),
        if (board != null && _rateEdited && _rate.text != board.toCanonical())
          TextButton.icon(
            onPressed: _useBoardRate,
            icon: const Icon(Icons.restart_alt, size: 16),
            label: const Text('استفاده از نرخ تابلو'),
          ),
      ],
    );

    return GfDialogShell(
      icon: Icons.currency_exchange_rounded,
      iconColor: AppColors.primary,
      title: 'تبدیل ارز حساب مشتری',
      subtitle: '${widget.customer.name}  ·  ${widget.customer.code}',
      cancelLabel: 'انصراف',
      onCancel: () => Navigator.of(context).pop(),
      primaryLabel: settle ? 'پرداخت بدهی' : 'ثبت تبدیل',
      primaryIcon: Icons.save_outlined,
      onPrimary: _save,
      saving: _saving,
      maxWidth: 560,
      body: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        mainAxisSize: MainAxisSize.min,
        children: [
          if (debts.isNotEmpty) ...[
            GfChoiceChips<_Mode>(
              expand: true,
              value: _mode,
              onChanged: _setMode,
              options: const [
                GfChoiceOption(_Mode.convert, 'تبدیل ارز', icon: Icons.currency_exchange_rounded),
                GfChoiceOption(_Mode.settle, 'پرداخت بدهی با موجودی', icon: Icons.account_balance_wallet_outlined),
              ],
            ),
            const SizedBox(height: 12),
          ],
          DialogStepCard(
            number: 1,
            title: settle ? 'ارز بدهی و موجودی' : 'ارز مبدأ و مقصد',
            child: DialogResponsiveRow(children: [leftPicker, rightPicker]),
          ),
          const SizedBox(height: 12),
          DialogStepCard(
            number: 2,
            title: settle ? 'مبلغ و نرخ' : 'تبدیل مبلغ',
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              mainAxisSize: MainAxisSize.min,
              children: [
                Text(
                  settle
                      ? 'مبلغ مقابل = مبلغ × نرخ. با تغییر مبلغ مقابل، نرخ خودکار تنظیم می‌شود.'
                      : convertHint,
                  style: AppTypography.caption.copyWith(color: AppColors.textSecondary),
                ),
                const SizedBox(height: 12),
                DialogResponsiveRow(children: [amountField, rateField, resultField]),
                const SizedBox(height: 8),
                rateHint,
                if (from != null) ...[
                  const SizedBox(height: 8),
                  Text(
                    settle
                        ? 'موجودی قابل برداشت: ${MoneyFormat.withName(_position(from.code), from)}'
                        : 'موجودی قابل تبدیل: ${MoneyFormat.withName(_position(from.code), from)}',
                    style: AppTypography.caption.copyWith(color: AppColors.textSecondary),
                  ),
                ],
              ],
            ),
          ),
          const SizedBox(height: 12),
          DialogStepCard(
            number: 3,
            title: 'تاریخ',
            child: BusinessDateField(value: _date, onChanged: (d) => setState(() => _date = d)),
          ),
          for (final w in notes) ...[
            const SizedBox(height: 12),
            w,
          ],
        ],
      ),
    );
  }
}
