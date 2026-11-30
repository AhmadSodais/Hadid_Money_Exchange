// Independent arithmetic used by the QA tests to check the app's own money
// code. It deliberately uses a different method (BigInt floor division) from
// lib/domain/money/decimal.dart (truncating division + remainder), so a bug
// shared by both is very unlikely.
import 'package:hadid_exchange/domain/money/currency.dart';
import 'package:hadid_exchange/domain/money/decimal.dart';

final BigInt _ten = BigInt.from(10);

/// floor(n / d) for d > 0 (Dart's `%` is always non-negative).
BigInt floorDiv(BigInt n, BigInt d) => (n - (n % d)) ~/ d;

/// Rounds the rational n/d (d > 0) to an integer with [mode].
BigInt oracleRound(BigInt n, BigInt d, RoundingMode mode) {
  final floor = floorDiv(n, d);
  final rem = n - floor * d; // 0 <= rem < d
  if (rem == BigInt.zero) return floor;
  final ceil = floor + BigInt.one;
  final twice = rem * BigInt.two;
  switch (mode) {
    case RoundingMode.down: // toward zero
      return n.isNegative ? ceil : floor;
    case RoundingMode.up: // away from zero
      return n.isNegative ? floor : ceil;
    case RoundingMode.halfUp: // ties away from zero
      if (twice > d) return ceil;
      if (twice < d) return floor;
      return n.isNegative ? floor : ceil;
    case RoundingMode.halfEven:
      if (twice > d) return ceil;
      if (twice < d) return floor;
      return floor.isEven ? floor : ceil;
  }
}

/// Minor units of [quote] for [baseMinor] minor units of [base] at
/// `1 base = rate quote`, where rate = [rateUnscaled] * 10^-[rateScale].
BigInt oracleConvert(int baseMinor, Currency base, Currency quote, BigInt rateUnscaled, int rateScale) {
  final num = BigInt.from(baseMinor) * rateUnscaled * _ten.pow(quote.precision);
  final den = _ten.pow(base.precision + rateScale);
  return oracleRound(num, den, quote.rounding);
}

/// Convenience: parse the rate text with the app's parser, convert with the oracle.
BigInt oracleConvertText(int baseMinor, Currency base, Currency quote, String rateText) {
  final r = Decimal.parse(rateText);
  return oracleConvert(baseMinor, base, quote, r.unscaled, r.scale);
}
