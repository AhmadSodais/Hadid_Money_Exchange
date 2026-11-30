import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../../application/posting_service.dart';
import '../../application/rate_service.dart';
import '../../application/read_models.dart';
import '../../core/theme/app_colors.dart';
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
/// another (e.g. the customer's Afghanis into Dollars).
///
/// A second mode, پرداخت بدهی با موجودی, uses a currency the customer holds
/// to pay off a debt in another currency: the held amount is converted at
/// the rate and lands on the debt account, which clears the debt; anything
/// left over stays as the customer's credit, and an exact match leaves the
/// account at zero.
///
/// Posted as an ordinary buy/sell whose two legs both settle on the
/// customer's account: no cash moves, and the deal can be edited or deleted
/// like any other exchange.
///
/// The form is laid out as simple numbered steps.
class CurrencyConversionDialog extends StatefulWidget {
  const CurrencyConversionDialog({
    super.key,
    required this.customer,
    required this.balances,
    this.initialFrom,
  });

  final CustomerRecord customer;
  final List<CustomerBalance> balances;

  /// Currency to convert from; defaults to one the customer holds.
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

/// The amount field the user typed in; the other one is computed from it.
enum _Side { from, to }

/// Plain currency conversion, or paying a debt with a held currency.
enum _Mode { convert, settle }

typedef _Preview = ({int? fromMinor, int? toMinor, int? baseMinor, Decimal? rate, String? error});

class _CurrencyConversionDialogState extends State<CurrencyConversionDialog> {
  final _fromAmount = TextEditingController();
  final _toAmount = TextEditingController();
  final _rate = TextEditingController();

  /// Read-only display of the debt being paid (settle mode).
  final _debtView = TextEditingController();

  _Mode _mode = _Mode.convert;
  Currency? _from;
  Currency? _to;

  /// Rate quoted as `1 from = rate to` (the exchange buys [_from]) when
  /// true, otherwise `1 to = rate from` (the exchange sells [_to]).
  bool _fromIsBase = false;
  _Side _driver = _Side.from;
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
    _setTo(_toChoices(s.activeCurrencies).firstOrNull);
    WidgetsBinding.instance.addPostFrameCallback((_) => _loadRate());
  }

  @override
  void dispose() {
    _fromAmount.dispose();
    _toAmount.dispose();
    _rate.dispose();
    _debtView.dispose();
    super.dispose();
  }

  int _position(String code) {
    var total = 0;
    for (final b in widget.balances) {
      if (b.currency == code) total += b.positionMinor;
    }
    return total;
  }

  /// Currencies the customer actually holds (positive balance): the only
  /// ones that can be converted from.
  List<Currency> _heldCurrencies(List<Currency> all) => [
        for (final c in all)
          if (_position(c.code) > 0) c,
      ];

  /// Currencies the customer owes (negative balance).
  List<Currency> _debtCurrencies(List<Currency> all) => [
        for (final c in all)
          if (_position(c.code) < 0) c,
      ];

  /// What can be converted into: in settle mode only the currencies the
  /// customer owes, otherwise any currency except the one converted from.
  List<Currency> _toChoices(List<Currency> all) => _mode == _Mode.settle
      ? _debtCurrencies(all)
      : [
          for (final c in all)
            if (c != _from) c,
        ];

  void _setTo(Currency? c) {
    _to = c;
    _debtView.text = c == null || _position(c.code) >= 0 ? '' : MoneyFormat.amount(-_position(c.code), c);
  }

  void _setMode(_Mode mode) {
    if (mode == _mode) return;
    final all = context.read<AppSession>().activeCurrencies;
    setState(() {
      _mode = mode;
      _driver = _Side.from;
      _fromAmount.clear();
      _toAmount.clear();
      _setTo(_toChoices(all).firstOrNull);
    });
    _loadRate();
  }

  Currency? get _base => _fromIsBase ? _from : _to;
  Currency? get _quote => _fromIsBase ? _to : _from;

  Decimal? get _boardRate {
    final b = _board;
    if (b == null) return null;
    return _fromIsBase ? b.buyRate : b.sellRate;
  }

  /// Loads the board rate of the current pair and fills the rate field.
  ///
  /// The rate is always shown the natural way, `1 foreign = ? local`
  /// (e.g. `1 USD = ? AFN`): the currency that comes later in the currency
  /// order is the base. Only when a board rate exists solely for the
  /// opposite direction is that one used instead.
  Future<void> _loadRate() async {
    final from = _from, to = _to;
    if (from == null || to == null || from == to) {
      setState(() {
        _board = null;
        _rate.clear();
        _refreshAmounts();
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
      _rate.text = _boardRate?.toCanonical() ?? '';
      _refreshAmounts();
    });
  }

  /// Recomputes the amounts after the currencies or the rate changed.
  /// In settle mode the amount is first set to exactly what clears the debt
  /// (or everything the customer holds, when that is not enough).
  void _refreshAmounts() {
    final from = _from, to = _to;
    if (_mode == _Mode.settle && from != null && to != null) {
      final debt = -_position(to.code);
      if (debt > 0) {
        _driver = _Side.to;
        _toAmount.text = MoneyFormat.amount(debt, to);
        _syncOther();
        final needed = _preview().fromMinor;
        final held = _position(from.code);
        if (needed != null && needed > held) {
          _driver = _Side.from;
          _fromAmount.text = MoneyFormat.amount(held, from);
          _syncOther();
        }
        return;
      }
    }
    _syncOther();
  }

  _Preview _preview() {
    const empty = (fromMinor: null, toMinor: null, baseMinor: null, rate: null, error: null);
    _Preview fail(String message) =>
        (fromMinor: null, toMinor: null, baseMinor: null, rate: null, error: message);
    final from = _from, to = _to, base = _base, quote = _quote;
    if (from == null || to == null || base == null || quote == null) return empty;
    if (from == to) return fail('ارز مبدأ و مقصد نباید یکی باشند.');
    final driverText = (_driver == _Side.from ? _fromAmount : _toAmount).text.trim();
    if (driverText.isEmpty || _rate.text.trim().isEmpty) return empty;
    try {
      final rate = Decimal.parse(_rate.text.replaceAll(',', ''));
      final exchangeRate = ExchangeRate.of(base, quote, rate);
      final driverCurrency = _driver == _Side.from ? from : to;
      final driverMinor = MoneyFormat.parse(driverText, driverCurrency);
      if (driverMinor <= 0) return fail('مبلغ باید بزرگتر از صفر باشد.');
      // When the target amount is fixed (clearing a debt) round the source
      // amount up, so the debt is never left short by a rounding unit.
      final divideMode = _mode == _Mode.settle && _driver == _Side.to ? RoundingMode.up : RoundingMode.halfUp;
      final baseMinor = driverCurrency == base
          ? driverMinor
          : quote.toDecimal(driverMinor).divide(rate, base.precision, divideMode).toMinor(base.precision);
      final quoteMinor = baseMinor <= 0 ? 0 : exchangeRate.convert(baseMinor);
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

  /// Fills the amount field the user is not typing in with its equivalent.
  void _syncOther() {
    final p = _preview();
    final fromDriven = _driver == _Side.from;
    final currency = fromDriven ? _to : _from;
    final minor = fromDriven ? p.toMinor : p.fromMinor;
    (fromDriven ? _toAmount : _fromAmount).text =
        minor == null || currency == null ? '' : MoneyFormat.amount(minor, currency);
  }

  /// Error text when the amount to convert exceeds what the customer holds.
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
    final from = _from, to = _to, base = _base, quote = _quote;
    final p = _preview();
    final settle = _mode == _Mode.settle;
    final held = _heldCurrencies(s.activeCurrencies);
    final debts = _debtCurrencies(s.activeCurrencies);

    // Only the outcome of a debt payment and real problems are shown below
    // the steps; no explanatory text otherwise.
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

    final fromPicker = CurrencyPicker(
      label: settle ? 'ارز موجودی' : 'ارز',
      value: from,
      currencies: held,
      onChanged: (c) {
        setState(() {
          _from = c;
          if (!settle && _to == c) _setTo(_toChoices(s.activeCurrencies).firstOrNull);
        });
        _loadRate();
      },
    );
    final fromAmountField = AmountField(
      controller: _fromAmount,
      label: settle ? 'مبلغ برداشت' : 'مبلغ',
      onChanged: (_) => setState(() {
        _driver = _Side.from;
        _syncOther();
      }),
    );

    final Widget step1;
    final Widget step2;
    if (settle) {
      step1 = DialogStepCard(
        number: 1,
        title: 'کدام بدهی پرداخت شود؟',
        child: DialogResponsiveRow(
          children: [
            CurrencyPicker(
              label: 'ارز بدهی',
              value: to,
              currencies: debts,
              onChanged: (c) {
                setState(() => _setTo(c));
                _loadRate();
              },
            ),
            AmountField(controller: _debtView, label: 'مقدار بدهی', enabled: false),
          ],
        ),
      );
      step2 = DialogStepCard(
        number: 2,
        title: 'با کدام موجودی پرداخت شود؟',
        child: DialogResponsiveRow(children: [fromPicker, fromAmountField]),
      );
    } else {
      step1 = DialogStepCard(
        number: 1,
        title: 'چه ارزی از حساب مشتری کم شود؟',
        child: DialogResponsiveRow(children: [fromPicker, fromAmountField]),
      );
      step2 = DialogStepCard(
        number: 2,
        title: 'به چه ارزی تبدیل شود؟',
        child: DialogResponsiveRow(
          children: [
            CurrencyPicker(
              label: 'ارز',
              value: to,
              currencies: _toChoices(s.activeCurrencies),
              onChanged: (c) {
                setState(() => _setTo(c));
                _loadRate();
              },
            ),
            AmountField(
              controller: _toAmount,
              label: 'مبلغ دریافتی',
              onChanged: (_) => setState(() {
                _driver = _Side.to;
                _syncOther();
              }),
            ),
          ],
        ),
      );
    }

    final step3 = DialogStepCard(
      number: 3,
      title: 'نرخ و تاریخ',
      child: DialogResponsiveRow(
        children: [
          GfTextField(
            label: 'هر ۱ ${base?.nameFa ?? ''} چند ${quote?.nameFa ?? ''}؟',
            controller: _rate,
            required: true,
            textAlign: TextAlign.end,
            keyboardType: const TextInputType.numberWithOptions(decimal: true),
            inputFormatters: const [ThousandsSeparatorInputFormatter()],
            onChanged: (_) => setState(_refreshAmounts),
          ),
          BusinessDateField(value: _date, onChanged: (d) => setState(() => _date = d)),
        ],
      ),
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
          // The debt option only makes sense for a customer who owes something.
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
          step1,
          const SizedBox(height: 12),
          step2,
          const SizedBox(height: 12),
          step3,
          for (final w in notes) ...[
            const SizedBox(height: 12),
            w,
          ],
        ],
      ),
    );
  }
}
