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
import 'workbench_kit.dart';

/// تبدیل ارز: converts part of a customer's balance from one currency into
/// another (e.g. the customer's Afghanis into Dollars).
///
/// Posted as an ordinary buy/sell whose two legs both settle on the
/// customer's account: no cash moves, and the deal can be edited or deleted
/// like any other exchange.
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

typedef _Preview = ({int? fromMinor, int? toMinor, int? baseMinor, Decimal? rate, String? error});

class _CurrencyConversionDialogState extends State<CurrencyConversionDialog> {
  final _fromAmount = TextEditingController();
  final _toAmount = TextEditingController();
  final _rate = TextEditingController();
  final _description = TextEditingController();

  Currency? _from;
  Currency? _to;

  /// Rate quoted as `1 from = rate to` (the exchange buys [_from]) when
  /// true, otherwise `1 to = rate from` (the exchange sells [_to]).
  bool _fromIsBase = false;
  _Side _driver = _Side.from;
  BoardRate? _board;
  bool _rateEdited = false;
  BusinessDate _date = BusinessDate.today();
  bool _saving = false;
  final String _key = PostingService.newIdempotencyKey();

  @override
  void initState() {
    super.initState();
    final s = context.read<AppSession>();
    final currencies = s.activeCurrencies;
    Currency? active(String? code) {
      final c = s.currency(code);
      return c != null && c.isActive ? c : null;
    }

    _from = active(widget.initialFrom);
    for (final b in widget.balances) {
      if (_from != null) break;
      if (b.positionMinor > 0) _from = active(b.currency);
    }
    _from ??= currencies.firstOrNull;
    _to = currencies.where((c) => c != _from).firstOrNull;
    WidgetsBinding.instance.addPostFrameCallback((_) => _loadRate());
  }

  @override
  void dispose() {
    _fromAmount.dispose();
    _toAmount.dispose();
    _rate.dispose();
    _description.dispose();
    super.dispose();
  }

  Currency? get _base => _fromIsBase ? _from : _to;
  Currency? get _quote => _fromIsBase ? _to : _from;

  Decimal? get _boardRate {
    final b = _board;
    if (b == null) return null;
    return _fromIsBase ? b.buyRate : b.sellRate;
  }

  int _position(String code) {
    var total = 0;
    for (final b in widget.balances) {
      if (b.currency == code) total += b.positionMinor;
    }
    return total;
  }

  /// Loads the board rate of the current pair. Without [flip] the quote
  /// direction is chosen by where a board rate exists, preferring
  /// `1 to = ? from` (e.g. `1 USD = ? AFN` when converting Afghanis to
  /// Dollars); with [flip] the current direction is reversed.
  Future<void> _loadRate({bool flip = false}) async {
    final from = _from, to = _to;
    if (from == null || to == null || from == to) {
      setState(() {
        _board = null;
        _rateEdited = false;
        _rate.clear();
        _syncOther();
      });
      return;
    }
    final rates = context.read<AppSession>().services.rates;
    final bool fromIsBase;
    final BoardRate? board;
    if (flip) {
      fromIsBase = !_fromIsBase;
      board = fromIsBase ? await rates.latest(from.code, to.code) : await rates.latest(to.code, from.code);
    } else {
      final sell = await rates.latest(to.code, from.code);
      final buy = sell == null ? await rates.latest(from.code, to.code) : null;
      fromIsBase = sell == null && buy != null;
      board = sell ?? buy;
    }
    if (!mounted || from != _from || to != _to) return;
    final typed = Decimal.tryParse(_rate.text.replaceAll(',', ''));
    setState(() {
      _fromIsBase = fromIsBase;
      _board = board;
      final boardRate = _boardRate;
      if (boardRate != null) {
        _rateEdited = false;
        _rate.text = boardRate.toCanonical();
      } else if (flip && typed != null && typed.isPositive) {
        _rate.text = Decimal.one.divide(typed, _base!.rateScale, RoundingMode.halfUp).toCanonical();
      } else {
        _rateEdited = false;
        _rate.clear();
      }
      _syncOther();
    });
  }

  void _useBoardRate() {
    setState(() {
      _rateEdited = false;
      _rate.text = _boardRate?.toCanonical() ?? '';
      _syncOther();
    });
  }

  void _swapCurrencies() {
    final fromText = _fromAmount.text;
    setState(() {
      final from = _from;
      _from = _to;
      _to = from;
      _fromAmount.text = _toAmount.text;
      _toAmount.text = fromText;
      _driver = _driver == _Side.from ? _Side.to : _Side.from;
    });
    _loadRate();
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
      final baseMinor = driverCurrency == base
          ? driverMinor
          : quote.toDecimal(driverMinor).divide(rate, base.precision, RoundingMode.halfUp).toMinor(base.precision);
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

  Future<void> _save() async {
    final p = _preview();
    final from = _from, to = _to, base = _base, quote = _quote;
    if (p.error != null || p.baseMinor == null || from == null || to == null || base == null || quote == null) {
      GfToast.error(context, p.error ?? 'ارز، مبلغ و نرخ را کامل وارد کنید.');
      return;
    }
    final s = context.read<AppSession>();
    final drawerId = s.activeDrawers.firstOrNull?.id;
    if (drawerId == null) {
      GfToast.error(context, 'صندوق اصلی فعال پیدا نشد.');
      return;
    }
    final description = _description.text.trim();
    final cmd = ExchangeCommand(
      idempotencyKey: _key,
      effectiveDate: _date,
      description: description.isEmpty ? 'تبدیل ${from.nameFa} به ${to.nameFa}' : description,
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
      success: 'تبدیل ارز ثبت شد.',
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
    final board = _boardRate;

    final currencyRow = Row(
      crossAxisAlignment: CrossAxisAlignment.end,
      children: [
        Expanded(
          child: CurrencyPicker(
            label: 'از ارز (برداشت از حساب)',
            value: from,
            onChanged: (c) {
              setState(() => _from = c);
              _loadRate();
            },
          ),
        ),
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: 8),
          child: GfIconButton(
            icon: Icons.swap_horiz_rounded,
            tooltip: 'جابه‌جایی ارزها',
            onPressed: _swapCurrencies,
          ),
        ),
        Expanded(
          child: CurrencyPicker(
            label: 'به ارز (واریز به حساب)',
            value: to,
            onChanged: (c) {
              setState(() => _to = c);
              _loadRate();
            },
          ),
        ),
      ],
    );

    final amountRow = DialogResponsiveRow(
      children: [
        AmountField(
          controller: _fromAmount,
          label: 'مبلغ ${from?.nameFa ?? ''} که تبدیل می‌شود',
          onChanged: (_) => setState(() {
            _driver = _Side.from;
            _syncOther();
          }),
        ),
        AmountField(
          controller: _toAmount,
          label: 'مبلغ ${to?.nameFa ?? ''} که دریافت می‌کند',
          onChanged: (_) => setState(() {
            _driver = _Side.to;
            _syncOther();
          }),
        ),
      ],
    );

    final rateRow = Row(
      crossAxisAlignment: CrossAxisAlignment.end,
      children: [
        Expanded(
          child: GfTextField(
            label: 'نرخ (۱ ${base?.nameFa ?? ''} = ? ${quote?.nameFa ?? ''})',
            hint: '۱ ${base?.nameFa ?? ''} = ? ${quote?.nameFa ?? ''}',
            controller: _rate,
            required: true,
            textAlign: TextAlign.end,
            keyboardType: const TextInputType.numberWithOptions(decimal: true),
            inputFormatters: const [ThousandsSeparatorInputFormatter()],
            onChanged: (_) => setState(() {
              _rateEdited = true;
              _syncOther();
            }),
          ),
        ),
        const SizedBox(width: 8),
        GfIconButton(
          icon: Icons.sync_alt_rounded,
          tooltip: 'معکوس کردن جهت نرخ',
          onPressed: from == null || to == null || from == to ? null : () => _loadRate(flip: true),
        ),
      ],
    );

    final rateHint = Row(
      children: [
        Icon(Icons.info_outline, size: 14, color: AppColors.textMuted),
        const SizedBox(width: 6),
        Expanded(
          child: Text(
            board == null
                ? 'برای این جفت ارز نرخ تابلو ثبت نشده است؛ نرخ را دستی وارد کنید.'
                : 'نرخ تابلو (${_fromIsBase ? 'خرید' : 'فروش'}): ۱ ${base?.nameFa ?? ''} = '
                    '${MoneyFormat.decimal(board)} ${quote?.nameFa ?? ''}',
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

    final preview = <Widget>[];
    if (p.error != null) {
      preview.add(InfoBanner(p.error!, tone: BannerTone.error));
    } else if (p.fromMinor != null && p.toMinor != null && from != null && to != null) {
      final fromBefore = _position(from.code);
      final fromAfter = fromBefore - p.fromMinor!;
      final toBefore = _position(to.code);
      final toAfter = toBefore + p.toMinor!;
      preview.addAll([
        DialogResponsiveRow(
          children: [
            WorkbenchBalanceChange(
              icon: Icons.north_east_rounded,
              label: 'حساب ${from.nameFa} — برداشت ${MoneyFormat.withName(p.fromMinor!, from)}',
              before: MoneyFormat.position(fromBefore, from),
              after: MoneyFormat.position(fromAfter, from),
              afterColor: fromAfter < 0 ? AppColors.error : AppColors.success,
            ),
            WorkbenchBalanceChange(
              icon: Icons.south_west_rounded,
              label: 'حساب ${to.nameFa} — واریز ${MoneyFormat.withName(p.toMinor!, to)}',
              before: MoneyFormat.position(toBefore, to),
              after: MoneyFormat.position(toAfter, to),
              afterColor: toAfter < 0 ? AppColors.error : AppColors.success,
            ),
          ],
        ),
        if (fromAfter < 0)
          InfoBanner(
            'طلب ${from.nameFa} مشتری برای این تبدیل کافی نیست؛ پس از ثبت، مشتری '
            '${MoneyFormat.withName(-fromAfter, from)} بدهکار می‌شود.',
            tone: BannerTone.warning,
          ),
      ]);
    }

    return GfDialogShell(
      icon: Icons.currency_exchange_rounded,
      iconColor: AppColors.primary,
      title: 'تبدیل ارز حساب مشتری',
      subtitle: '${widget.customer.name}  ·  ${widget.customer.code}',
      cancelLabel: 'انصراف',
      onCancel: () => Navigator.of(context).pop(),
      primaryLabel: 'ثبت تبدیل',
      primaryIcon: Icons.save_outlined,
      onPrimary: _save,
      saving: _saving,
      maxWidth: 640,
      body: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        mainAxisSize: MainAxisSize.min,
        children: [
          Wrap(
            spacing: 8,
            runSpacing: 8,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              Text('مانده فعلی حساب:', style: AppTypography.caption.copyWith(color: AppColors.textSecondary)),
              if (widget.balances.every((b) => b.positionMinor == 0))
                GfStatusBadge(label: 'تسویه', color: AppColors.textMuted, compact: true)
              else
                for (final b in widget.balances)
                  if (b.positionMinor != 0)
                    GfStatusBadge(
                      label: MoneyFormat.position(b.positionMinor, s.currency(b.currency)),
                      color: b.positionMinor > 0 ? AppColors.success : AppColors.error,
                      compact: true,
                    ),
            ],
          ),
          const SizedBox(height: 14),
          currencyRow,
          const SizedBox(height: 14),
          amountRow,
          const SizedBox(height: 14),
          rateRow,
          const SizedBox(height: 6),
          rateHint,
          const SizedBox(height: 14),
          DialogResponsiveRow(
            children: [
              BusinessDateField(value: _date, onChanged: (d) => setState(() => _date = d)),
              GfTextField(
                label: 'شرح (اختیاری)',
                hint: from == null || to == null ? null : 'تبدیل ${from.nameFa} به ${to.nameFa}',
                controller: _description,
              ),
            ],
          ),
          if (preview.isNotEmpty) ...[
            const SizedBox(height: 14),
            for (var i = 0; i < preview.length; i++) ...[
              if (i > 0) const SizedBox(height: 10),
              preview[i],
            ],
          ],
          const SizedBox(height: 14),
          const DialogInfoBanner(
            message: 'تبدیل فقط حساب مشتری را تغییر می‌دهد: مبلغ ارز مبدأ از حساب مشتری برداشت و معادل آن '
                'به ارز مقصد به حسابش واریز می‌شود؛ موجودی نقد صندوق تغییر نمی‌کند. سند به‌صورت خرید/فروش '
                'ارز ثبت می‌شود و بعداً از همین صفحه یا روزنامچه قابل ویرایش و حذف است.',
          ),
        ],
      ),
    );
  }
}
