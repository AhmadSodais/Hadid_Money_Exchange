import 'currency.dart';
import 'decimal.dart';

/// Widely used world currencies with ready-made, correct settings.
///
/// Adding a currency in the app means picking one of these; every parameter
/// (decimals, rate decimals, rounding, symbol) comes from here.
abstract final class CurrencyCatalog {
  static Currency _c(
    String code,
    String nameFa,
    String symbol, {
    int precision = 2,
    int rateScale = 6,
  }) =>
      Currency(
        code: code,
        nameFa: nameFa,
        symbol: symbol,
        precision: precision,
        rateScale: rateScale,
        rounding: RoundingMode.halfUp,
      );

  static final List<Currency> all = List.unmodifiable([
    SeedCurrencies.afn,
    SeedCurrencies.usd,
    SeedCurrencies.eur,
    SeedCurrencies.irt,
    SeedCurrencies.pkr,
    _c('IRB', 'تومان بانکی', 'T', precision: 0, rateScale: 8),
    _c('GBP', 'پوند', '£'),
    _c('AED', 'درهم امارات', 'د.إ'),
    _c('SAR', 'ریال سعودی', '﷼'),
    _c('TRY', 'لیر ترکیه', '₺'),
    _c('INR', 'روپیه هند', '₹'),
    _c('CNY', 'یوآن چین', '¥'),
    _c('JPY', 'ین جاپان', '¥', precision: 0),
    _c('CAD', 'دالر کانادا', r'C$'),
    _c('AUD', 'دالر آسترالیا', r'A$'),
    _c('CHF', 'فرانک سویس', 'Fr'),
    _c('KWD', 'دینار کویت', 'د.ك', precision: 3),
    _c('QAR', 'ریال قطر', 'ر.ق'),
    _c('BHD', 'دینار بحرین', '.د.ب', precision: 3),
    _c('OMR', 'ریال عمان', 'ر.ع', precision: 3),
    _c('JOD', 'دینار اردن', 'د.ا', precision: 3),
    _c('IQD', 'دینار عراق', 'ع.د', precision: 0),
    _c('EGP', 'پوند مصر', 'E£'),
    _c('RUB', 'روبل روسیه', '₽'),
    _c('UZS', 'سوم ازبکستان', 'soʻm'),
    _c('TJS', 'سامانی تاجیکستان', 'SM'),
    _c('TMT', 'منات ترکمنستان', 'm'),
    _c('SEK', 'کرون سویدن', 'kr'),
    _c('KRW', 'وون کوریا', '₩', precision: 0),
    _c('MYR', 'رینگیت مالزیا', 'RM'),
    _c('SGD', 'دالر سنگاپور', r'S$'),
  ]);

  static Currency? byCode(String code) {
    for (final c in all) {
      if (c.code == code) return c;
    }
    return null;
  }
}
