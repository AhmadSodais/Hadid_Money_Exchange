// QA layer 1 - pure math. Every result of the app's Decimal / ExchangeRate code
// is compared with an independent oracle that uses only BigInt floor division
// (the app code uses truncating division + remainder, so a shared bug is
// unlikely).
import 'dart:math';

import 'package:flutter_test/flutter_test.dart';
import 'package:hadid_exchange/domain/errors/domain_errors.dart';
import 'package:hadid_exchange/domain/exchange/exchange_rate.dart';
import 'package:hadid_exchange/domain/money/currency.dart';
import 'package:hadid_exchange/domain/money/decimal.dart';

import '../support/oracle.dart';

final _ten = BigInt.from(10);

String _rateText(Random rnd, int maxDecimals) {
  final intPart = rnd.nextInt(3) == 0 ? 0 : 1 + rnd.nextInt(rnd.nextBool() ? 200 : 100000);
  final decimals = rnd.nextInt(maxDecimals + 1);
  final frac = [for (var i = 0; i < decimals; i++) rnd.nextInt(10)].join();
  var text = decimals == 0 ? '$intPart' : '$intPart.$frac';
  if (RegExp(r'^0(\.0*)?$').hasMatch(text)) text = '0.${'0' * max(0, maxDecimals - 1)}1';
  return text;
}

void main() {
  group('Decimal parsing', () {
    const valid = <String, String>{
      '1': '1',
      '1.50': '1.5',
      '1,234,567.89': '1234567.89',
      '1٬234٫5': '1234.5', // Arabic thousands / decimal separators
      '۱۲۳٫۴۵': '123.45', // Persian digits
      '١٢٣': '123', // Arabic-Indic digits
      '-5': '-5',
      '+5': '5',
      '\u22125.5': '-5.5', // Unicode minus
      '.5': '0.5',
      '5.': '5',
      '0.000001': '0.000001',
      ' 12 ': '12',
      '1 000': '1000',
    };
    valid.forEach((input, canonical) {
      test('accepts "$input" -> $canonical', () {
        expect(Decimal.parse(input).toCanonical(), canonical);
      });
    });

    const invalid = ['', ' ', '.', '-', '+', '1e5', '1E5', 'NaN', 'Infinity', '1.2.3', '--5', '5-', 'abc', '1/2', '0x10', '1_000', '٫'];
    for (final input in invalid) {
      test('rejects "$input"', () {
        expect(Decimal.tryParse(input), isNull);
        expect(() => Decimal.parse(input), throwsA(isA<ValidationError>()));
      });
    }

    test('no binary float artefacts: 0.1 + 0.2 == 0.3 exactly', () {
      expect(Decimal.parse('0.1') + Decimal.parse('0.2'), Decimal.parse('0.3'));
      expect((Decimal.parse('0.1') + Decimal.parse('0.2')).toCanonical(), '0.3');
    });

    test('canonical text round-trips for 5000 random values', () {
      final rnd = Random(11);
      for (var i = 0; i < 5000; i++) {
        final scale = rnd.nextInt(10);
        final digits = [for (var k = 0; k < 1 + rnd.nextInt(20); k++) rnd.nextInt(10)].join();
        var u = BigInt.parse(digits);
        if (rnd.nextBool()) u = -u;
        final d = Decimal.fromBigInt(u, scale);
        expect(Decimal.parse(d.toCanonical()), d, reason: '${d.toFixedString()}');
        expect(Decimal.parse(d.toFixedString()), d);
      }
    });
  });

  group('Decimal arithmetic vs BigInt oracle', () {
    test('add / subtract / multiply / compare on 5000 random pairs', () {
      final rnd = Random(21);
      Decimal gen(int scale) {
        var u = BigInt.from(rnd.nextInt(1 << 30)) * BigInt.from(rnd.nextInt(1 << 30)) + BigInt.from(rnd.nextInt(100));
        if (rnd.nextBool()) u = -u;
        return Decimal.fromBigInt(u, scale);
      }

      for (var i = 0; i < 5000; i++) {
        final a = gen(rnd.nextInt(8)), b = gen(rnd.nextInt(8));
        final s = max(a.scale, b.scale);
        final au = a.unscaled * _ten.pow(s - a.scale), bu = b.unscaled * _ten.pow(s - b.scale);
        expect((a + b).unscaled * _ten.pow(s - (a + b).scale), au + bu);
        expect((a - b).unscaled * _ten.pow(s - (a - b).scale), au - bu);
        final m = a * b;
        expect(m.unscaled, a.unscaled * b.unscaled);
        expect(m.scale, a.scale + b.scale);
        expect(a.compareTo(b), au.compareTo(bu));
        expect(a == b, au == bu);
        if (a == b) expect(a.hashCode, b.hashCode);
      }
    });

    for (final mode in RoundingMode.values) {
      test('rescale ${mode.name} matches the oracle (incl. negatives and exact ties)', () {
        final rnd = Random(31 + mode.index);
        for (var i = 0; i < 4000; i++) {
          final scale = 1 + rnd.nextInt(8);
          final target = rnd.nextInt(scale);
          var u = BigInt.from(rnd.nextInt(1 << 31)) * BigInt.from(1 + rnd.nextInt(1000));
          // Force exact ties on a third of the samples.
          if (i % 3 == 0) {
            final unit = _ten.pow(scale - target);
            u = (u ~/ unit) * unit + unit ~/ BigInt.two;
          }
          if (rnd.nextBool()) u = -u;
          final d = Decimal.fromBigInt(u, scale);
          final expected = oracleRound(u, _ten.pow(scale - target), mode);
          final actual = d.rescale(target, mode);
          expect(actual.scale, target);
          expect(actual.unscaled, expected, reason: '${d.toFixedString()} -> $target ${mode.name}');
        }
      });

      test('divide ${mode.name} matches the oracle', () {
        final rnd = Random(41 + mode.index);
        for (var i = 0; i < 3000; i++) {
          final a = Decimal.fromBigInt(BigInt.from(rnd.nextInt(1 << 30) + 1), rnd.nextInt(5));
          var bu = BigInt.from(rnd.nextInt(100000) + 1);
          if (rnd.nextBool()) bu = -bu;
          final b = Decimal.fromBigInt(bu, rnd.nextInt(5));
          final rs = rnd.nextInt(7);
          // a/b * 10^rs  =  au * 10^(rs - as + bs) / bu
          final shift = rs - a.scale + b.scale;
          var n = a.unscaled, d = b.unscaled;
          if (shift >= 0) {
            n *= _ten.pow(shift);
          } else {
            d *= _ten.pow(-shift);
          }
          if (d.isNegative) {
            n = -n;
            d = -d;
          }
          final expected = oracleRound(n, d, mode);
          expect(a.divide(b, rs, mode).unscaled, expected, reason: '$a / $b @$rs ${mode.name}');
        }
      });
    }

    test('divide by zero is a ValidationError', () {
      expect(() => Decimal.one.divide(Decimal.zero, 2, RoundingMode.halfUp), throwsA(isA<ValidationError>()));
    });

    test('toMinor rejects over-precise and over-large values, accepts the boundary', () {
      expect(Decimal.parse('1.234').toMinor(2, mode: RoundingMode.halfUp), 123);
      expect(() => Decimal.parse('1.234').toMinor(2), throwsA(isA<ValidationError>()));
      expect(Decimal.parse('1.230').toMinor(2), 123); // trailing zero is not extra precision
      final max = Decimal.fromMinor(Decimal.maxMinor, 2);
      expect(max.toMinor(2), Decimal.maxMinor);
      expect(() => Decimal.fromMinor(Decimal.maxMinor + 1, 2).toMinor(2), throwsA(isA<ValidationError>()));
      expect(() => Decimal.fromMinor(-Decimal.maxMinor - 1, 2).toMinor(2), throwsA(isA<ValidationError>()));
    });
  });

  group('Exchange conversion vs oracle', () {
    final currencies = SeedCurrencies.all;

    test('every ordered pair of the 5 currencies, 600 random trades each', () {
      final rnd = Random(51);
      var checked = 0, capped = 0;
      for (final base in currencies) {
        for (final quote in currencies) {
          if (base == quote) continue;
          for (var i = 0; i < 600; i++) {
            final text = _rateText(rnd, base.rateScale);
            final rate = Decimal.parse(text);
            final baseMinor = switch (rnd.nextInt(4)) {
              0 => 1 + rnd.nextInt(100),
              1 => 1 + rnd.nextInt(100000),
              2 => 1 + rnd.nextInt(1 << 30),
              _ => 100 * (1 + rnd.nextInt(100000)),
            };
            final expected = oracleConvert(baseMinor, base, quote, rate.unscaled, rate.scale);
            final er = ExchangeRate.of(base, quote, rate);
            final reason = '$baseMinor ${base.code} @ $text -> ${quote.code}';
            if (expected > BigInt.from(Decimal.maxMinor)) {
              // Beyond the 10^15 storage cap the app must refuse, never wrap or truncate.
              expect(() => er.convert(baseMinor), throwsA(isA<ValidationError>().having((e) => e.code, 'code', 'amount.tooLarge')),
                  reason: reason);
              capped++;
            } else {
              expect(BigInt.from(er.convert(baseMinor)), expected, reason: reason);
            }
            checked++;
          }
        }
      }
      expect(checked, 12000);
      expect(capped, greaterThan(0), reason: 'the generator should also hit the size cap');
    });

    test('hand-computed examples (the figures a cashier would check by calculator)', () {
      const usd = SeedCurrencies.usd, afn = SeedCurrencies.afn, irt = SeedCurrencies.irt, eur = SeedCurrencies.eur;
      int conv(Currency b, Currency q, String amount, String rate) =>
          ExchangeRate.of(b, q, Decimal.parse(rate)).convert(b.parseAmount(amount));
      expect(conv(usd, afn, '100', '70.5'), 705000); // 7,050.00 AFN
      expect(conv(usd, afn, '0.01', '70.5'), 71); // 0.705 -> 0.71 (half up)
      expect(conv(usd, afn, '0.01', '70.4'), 70); // 0.704 -> 0.70
      expect(conv(afn, usd, '7050', '0.014184'), 10000); // 7050 * 0.014184 = 99.9972 -> 100.00
      expect(conv(usd, irt, '100', '58500.25'), 5850025); // IRT has 0 decimals
      expect(conv(usd, irt, '0.01', '58500.25'), 585); // 585.0025 -> 585
      expect(conv(eur, usd, '250', '1.085'), 27125); // 271.25
      expect(conv(irt, afn, '1000000', '0.0012'), 120000); // 1,200.00 AFN
    });

    test('rate validation: zero, negative, same pair, too precise, too large', () {
      const usd = SeedCurrencies.usd, afn = SeedCurrencies.afn;
      ValidationError err(String r, [Currency b = usd, Currency q = afn]) {
        try {
          ExchangeRate.of(b, q, Decimal.parse(r));
        } on ValidationError catch (e) {
          return e;
        }
        fail('expected a ValidationError for $r');
      }

      expect(err('0').code, 'rate.notPositive');
      expect(err('-1').code, 'rate.notPositive');
      expect(err('1.1234567').code, 'rate.tooPrecise'); // 7 decimals > USD rateScale 6
      expect(err('1000000001').code, 'rate.tooLarge');
      expect(err('70', usd, usd).code, 'rate.samePair');
      expect(ExchangeRate.of(usd, afn, Decimal.parse('1000000000')).rate, Decimal.parse('1000000000'));
      expect(ExchangeRate.of(usd, afn, Decimal.parse('0.000001')).rate, Decimal.parse('0.000001'));
      expect(ExchangeRate.of(SeedCurrencies.irt, afn, Decimal.parse('0.00000001')).rate, isNotNull); // IRT scale 8
    });

    test('splitting a trade in two changes the total by at most one minor unit (rounding only)', () {
      const usd = SeedCurrencies.usd, afn = SeedCurrencies.afn;
      final rnd = Random(61);
      for (var i = 0; i < 2000; i++) {
        final r = Decimal.parse(_rateText(rnd, 6));
        final amt = 1 + rnd.nextInt(1 << 28);
        final er = ExchangeRate.of(usd, afn, r);
        final half = amt ~/ 2;
        final split = er.convert(half) + er.convert(amt - half);
        expect((split - er.convert(amt)).abs(), lessThanOrEqualTo(1), reason: '$amt @ $r');
      }
    });

    test('reciprocal is within one rate-scale unit of the true inverse', () {
      const usd = SeedCurrencies.usd, afn = SeedCurrencies.afn;
      final rnd = Random(71);
      for (var i = 0; i < 1000; i++) {
        final r = Decimal.parse(_rateText(rnd, 6));
        ExchangeRate inv;
        try {
          inv = ExchangeRate.of(usd, afn, r).reciprocal();
        } on ValidationError {
          continue; // too small to represent at the quote's scale - allowed to refuse
        }
        // r * inv ~ 1 within 1 unit of the quote scale relative to r
        final product = r * inv.rate;
        final tolerance = r * Decimal.fromBigInt(BigInt.one, afn.rateScale);
        expect((product - Decimal.one).abs() <= tolerance, isTrue, reason: '$r -> ${inv.rate}');
      }
    });
  });
}

