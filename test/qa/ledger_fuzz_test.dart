// QA layers 2-4 - the whole money engine against an independent model.
//
// A second, hand-written bookkeeping model (its posting rules are written here
// from the accounting policy, NOT imported from lib/) is driven by the same
// random operations as the real app: receipts, payments, buy/sell in all 5
// currencies with every settlement mix and optional fee, expenses, cash and
// customer adjustments, capital injections, reversals, deletes, edits,
// idempotent replays and deliberately invalid inputs.
//
// After EVERY step the real ledger must equal the model: integrity check,
// trial balance per account and currency, cash, every customer position, the
// exchange position and row counts. At the end every report query (cash
// movement, reconciliation expectation, income/expense, exchange activity,
// type summary, customer statements, journal filters, customer totals) is
// compared with figures recomputed from the model.
import 'dart:math';

import 'package:flutter_test/flutter_test.dart';
import 'package:hadid_exchange/application/ledger_queries.dart';
import 'package:hadid_exchange/application/read_models.dart';
import 'package:hadid_exchange/domain/errors/domain_errors.dart';
import 'package:hadid_exchange/domain/money/currency.dart';
import 'package:hadid_exchange/domain/money/decimal.dart';
import 'package:hadid_exchange/domain/shared/business_date.dart';
import 'package:hadid_exchange/domain/shared/ids.dart';
import 'package:hadid_exchange/domain/transactions/financial_command.dart';

import '../support/harness.dart';
import '../support/oracle.dart';

const _dates = ['2026-10-01', '2026-10-03', '2026-10-05', '2026-10-08', '2026-10-11'];
const _today = '2026-10-11'; // Harness.fixedNow
const _caps = {'AFN': 20000000, 'USD': 300000, 'EUR': 300000, 'IRT': 300000000, 'PKR': 3000000};
const _capital = {'AFN': 50000000, 'USD': 500000, 'EUR': 500000, 'IRT': 500000000, 'PKR': 5000000};

// ------------------------------------------------------------------ model

class L {
  const L(this.acct, this.cur, this.dr, this.cr);
  final String acct, cur;
  final int dr, cr;
  L flip() => L(acct, cur, cr, dr);
}

class Tx {
  Tx({
    required this.id,
    required this.type,
    required this.date,
    required this.lines,
    required this.srcCur,
    required this.srcAmt,
    this.destCur,
    this.destAmt,
    this.rate,
    this.customerId,
    this.isReversal = false,
  });
  final int id;
  final String type; // TransactionType.name
  final String date;
  final List<L> lines;
  final String srcCur;
  final int srcAmt;
  final String? destCur;
  final int? destAmt;
  final String? rate;
  final int? customerId;
  final bool isReversal;
  String status = 'posted';
  bool get live => status == 'posted' && !isReversal;
}

String _code(String acct) => switch (acct) {
      'cash' => Ids.cashAccount(1),
      'equity' => '3100',
      'adjust' => '3200',
      'pos' => '3300',
      'fee' => '4100',
      'exp' => '5100',
      'os' => '5200',
      _ => Ids.customerAccount(int.parse(acct.substring(1))),
    };

class Model {
  final txs = <Tx>[];
  final all = <(String date, L line)>[];

  void add(Tx t) {
    txs.add(t);
    for (final l in t.lines) {
      all.add((t.date, l));
    }
  }

  Iterable<L> lines({String? acct, String? cur, bool Function(String date)? when}) => [
        for (final (d, l) in all)
          if ((acct == null || l.acct == acct) && (cur == null || l.cur == cur) && (when == null || when(d))) l
      ];

  int net(String acct, String cur) => lines(acct: acct, cur: cur).fold(0, (s, l) => s + l.dr - l.cr);

  Map<String, int> netByCur(String acct) {
    final out = <String, int>{};
    for (final l in lines(acct: acct)) {
      out.update(l.cur, (v) => v + l.dr - l.cr, ifAbsent: () => l.dr - l.cr);
    }
    return out;
  }

  Map<String, Map<String, int>> netByAccount() {
    final out = <String, Map<String, int>>{};
    for (final (_, l) in all) {
      out.putIfAbsent(l.acct, () => {}).update(l.cur, (v) => v + l.dr - l.cr, ifAbsent: () => l.dr - l.cr);
    }
    return out;
  }

  Map<String, int> cashByDate(String cur) {
    final out = <String, int>{};
    for (final (d, l) in all) {
      if (l.acct == 'cash' && l.cur == cur) out.update(d, (v) => v + l.dr - l.cr, ifAbsent: () => l.dr - l.cr);
    }
    return out;
  }

  /// True if applying [changes] would push the pooled cash of any currency
  /// below zero at any date (the app's absolute withdrawal limit).
  bool wouldGoNegative(List<(String, List<L>)> changes) {
    final delta = <String, Map<String, int>>{};
    for (final (date, lines) in changes) {
      for (final l in lines) {
        if (l.acct != 'cash') continue;
        delta.putIfAbsent(l.cur, () => {}).update(date, (v) => v + l.dr - l.cr, ifAbsent: () => l.dr - l.cr);
      }
    }
    for (final MapEntry(key: cur, value: d) in delta.entries) {
      if (d.values.every((v) => v >= 0)) continue;
      final timeline = {...cashByDate(cur)};
      d.forEach((date, v) => timeline.update(date, (x) => x + v, ifAbsent: () => v));
      var run = 0;
      for (final date in timeline.keys.toList()..sort()) {
        run += timeline[date]!;
        if (run < 0) return true;
      }
    }
    return false;
  }
}

Map<K, int> _nz<K>(Map<K, int> m) => {for (final e in m.entries) if (e.value != 0) e.key: e.value};

// -------------------------------------------------------------- generators

final _stats = <String, int>{};
void _count(String k) => _stats[k] = (_stats[k] ?? 0) + 1;

class Fuzz {
  Fuzz(this.h, this.rnd);
  final Harness h;
  final Random rnd;
  final m = Model();
  late int walkIn;
  late List<int> named;
  int step = 0;
  String lastOp = 'init';
  FinancialCommand? lastCmd;
  PostedTransaction? lastTx;

  String get ctx => 'step $step ($lastOp)';
  Currency pickCur() => SeedCurrencies.all[rnd.nextInt(5)];
  String pickDate() => _dates[rnd.nextInt(_dates.length)];

  int amountFor(Currency c) => switch (rnd.nextInt(5)) {
        0 => 1 + rnd.nextInt(50),
        1 => 1 + rnd.nextInt(1000),
        _ => 1 + rnd.nextInt(_caps[c.code]!),
      };

  String rateText(Currency base) {
    final intPart = rnd.nextInt(4) == 0 ? 0 : 1 + rnd.nextInt(rnd.nextBool() ? 100 : 100000);
    final decimals = rnd.nextInt(base.rateScale + 1);
    final frac = [for (var i = 0; i < decimals; i++) rnd.nextInt(10)].join();
    final text = decimals == 0 ? '$intPart' : '$intPart.$frac';
    return Decimal.parse(text).isZero ? '0.${'0' * (base.rateScale - 1)}1' : text;
  }

  Future<void> init() async {
    walkIn = await h.walkInId();
    named = [for (var i = 0; i < 3; i++) (await h.customer('مشتری ${i + 1}')).id];
    for (final c in SeedCurrencies.all) {
      final t = await h.openingCash(c.code, _capital[c.code]!, date: _dates.first);
      m.add(Tx(
        id: t.id,
        type: 'openingCash',
        date: _dates.first,
        lines: [L('cash', c.code, _capital[c.code]!, 0), L('equity', c.code, 0, _capital[c.code]!)],
        srcCur: c.code,
        srcAmt: _capital[c.code]!,
      ));
    }
    await verify();
  }

  // ---- expectation + execution helpers

  Future<PostedTransaction?> run(String? expectedCode, Future<PostedTransaction> Function() act) async {
    if (expectedCode == null) return act();
    try {
      await act();
    } on DomainError catch (e) {
      expect(e.code, expectedCode, reason: '$ctx: wrong rejection reason');
      _count('rejected:$expectedCode');
      return null;
    }
    fail('$ctx: expected rejection "$expectedCode" but the operation succeeded');
  }

  void checkLines(PostedTransaction t, List<L> expected) {
    String key(String code, String cur, int dr, int cr) => '$code|$cur|$dr|$cr';
    final got = [for (final l in t.lines) key(l.accountCode, l.currency, l.debitMinor, l.creditMinor)]..sort();
    final want = [for (final l in expected) key(_code(l.acct), l.cur, l.dr, l.cr)]..sort();
    expect(got, want, reason: '$ctx: journal lines of ${t.referenceNo}');
  }

  // ---- operations

  Future<void> opExchange() async {
    lastOp = 'exchange';
    final base = pickCur();
    Currency quote;
    do {
      quote = pickCur();
    } while (quote == base);
    final buy = rnd.nextBool();
    final isWalk = rnd.nextInt(100) < 35;
    final cid = isWalk ? walkIn : named[rnd.nextInt(named.length)];
    Settlement pick() => isWalk
        ? (rnd.nextInt(12) == 0 ? Settlement.customer : Settlement.cash)
        : (rnd.nextBool() ? Settlement.cash : Settlement.customer);
    final baseS = pick(), quoteS = pick();
    final baseMinor = amountFor(base);
    final rate = rateText(base);
    ExchangeFee? fee;
    if (rnd.nextInt(100) < 35) {
      final fc = rnd.nextBool() ? base : quote;
      fee = ExchangeFee(currency: fc.code, amountMinor: 1 + rnd.nextInt(max(1, _caps[fc.code]! ~/ 50)), settlement: pick());
    }
    final date = pickDate();
    final spec = ExSpec(buy, cid, base, quote, baseMinor, rate, baseS, quoteS, fee, walkIn);
    final plan = spec.plan();
    String? failure = plan.failure;
    if (failure == null && m.wouldGoNegative([(date, plan.lines)])) failure = 'cash.insufficient';
    final cmd = ExchangeCommand(
      idempotencyKey: h.key(),
      effectiveDate: Harness.d(date),
      direction: buy ? ExchangeDirection.buy : ExchangeDirection.sell,
      customerId: cid,
      drawerId: 1,
      baseCurrency: base.code,
      quoteCurrency: quote.code,
      baseAmountMinor: baseMinor,
      rate: Decimal.parse(rate),
      baseSettlement: baseS,
      quoteSettlement: quoteS,
      fee: fee,
    );
    final t = await run(failure, () => h.app.posting.post(cmd, h.owner));
    if (t == null) return;
    expect(t.type, buy ? TransactionType.buy : TransactionType.sell, reason: ctx);
    expect(t.sourceAmountMinor, baseMinor, reason: ctx);
    expect(t.destAmountMinor, plan.quote, reason: '$ctx: ${base.code}→${quote.code} $baseMinor @ $rate');
    expect(t.rate, Decimal.parse(rate).toCanonical(), reason: ctx);
    checkLines(t, plan.lines);
    m.add(Tx(
      id: t.id,
      type: buy ? 'buy' : 'sell',
      date: date,
      lines: plan.lines,
      srcCur: base.code,
      srcAmt: baseMinor,
      destCur: quote.code,
      destAmt: plan.quote,
      rate: Decimal.parse(rate).toCanonical(),
      customerId: cid,
    ));
    lastCmd = cmd;
    lastTx = t;
    _count(buy ? 'buy' : 'sell');
    if (fee != null) _count('exchange+fee');
    if (baseS == Settlement.customer || quoteS == Settlement.customer) _count('exchange+customerLeg');
  }

  Future<void> opReceiptPayment() async {
    final receipt = rnd.nextBool();
    lastOp = receipt ? 'receipt' : 'payment';
    final cur = pickCur();
    final amt = amountFor(cur);
    final cid = rnd.nextInt(100) < 10 ? walkIn : named[rnd.nextInt(named.length)];
    final date = pickDate();
    final lines = receipt
        ? [L('cash', cur.code, amt, 0), L('c$cid', cur.code, 0, amt)]
        : [L('c$cid', cur.code, amt, 0), L('cash', cur.code, 0, amt)];
    String? failure = cid == walkIn ? 'customer.walkInNotAllowed' : null;
    if (failure == null && m.wouldGoNegative([(date, lines)])) failure = 'cash.insufficient';
    final key = h.key();
    final FinancialCommand cmd = receipt
        ? ReceiptCommand(idempotencyKey: key, effectiveDate: Harness.d(date), customerId: cid, drawerId: 1, currency: cur.code, amountMinor: amt)
        : PaymentCommand(idempotencyKey: key, effectiveDate: Harness.d(date), customerId: cid, drawerId: 1, currency: cur.code, amountMinor: amt);
    final t = await run(failure, () => h.app.posting.post(cmd, h.owner));
    if (t == null) return;
    checkLines(t, lines);
    m.add(Tx(id: t.id, type: receipt ? 'receipt' : 'payment', date: date, lines: lines, srcCur: cur.code, srcAmt: amt, customerId: cid));
    lastCmd = cmd;
    lastTx = t;
    _count(receipt ? 'receipt' : 'payment');
  }

  Future<void> opExpense() async {
    lastOp = 'expense';
    final cur = pickCur();
    final amt = amountFor(cur);
    final blank = rnd.nextInt(10) == 0;
    final date = pickDate();
    final lines = [L('exp', cur.code, amt, 0), L('cash', cur.code, 0, amt)];
    String? failure = blank ? 'description.required' : null;
    if (failure == null && m.wouldGoNegative([(date, lines)])) failure = 'cash.insufficient';
    final cmd = ExpenseCommand(
      idempotencyKey: h.key(),
      effectiveDate: Harness.d(date),
      description: blank ? '   ' : 'کرایه و مصارف ${rnd.nextInt(99)}',
      drawerId: 1,
      currency: cur.code,
      amountMinor: amt,
    );
    final t = await run(failure, () => h.app.posting.post(cmd, h.owner));
    if (t == null) return;
    checkLines(t, lines);
    m.add(Tx(id: t.id, type: 'expense', date: date, lines: lines, srcCur: cur.code, srcAmt: amt));
    lastCmd = cmd;
    lastTx = t;
    _count('expense');
  }

  Future<void> opAdjustment() async {
    final cash = rnd.nextBool();
    lastOp = cash ? 'cashAdjustment' : 'customerAdjustment';
    final cur = pickCur();
    final amt = amountFor(cur);
    final signed = rnd.nextBool() ? amt : -amt;
    final blankReason = rnd.nextInt(12) == 0;
    final cid = rnd.nextInt(100) < 10 ? walkIn : named[rnd.nextInt(named.length)];
    final date = pickDate();
    final a = signed.abs();
    final lines = cash
        ? (signed > 0 ? [L('cash', cur.code, a, 0), L('os', cur.code, 0, a)] : [L('os', cur.code, a, 0), L('cash', cur.code, 0, a)])
        : (signed > 0 ? [L('adjust', cur.code, a, 0), L('c$cid', cur.code, 0, a)] : [L('c$cid', cur.code, a, 0), L('adjust', cur.code, 0, a)]);
    String? failure = blankReason ? 'reason.required' : null;
    if (failure == null && !cash && cid == walkIn) failure = 'customer.walkInNotAllowed';
    if (failure == null && m.wouldGoNegative([(date, lines)])) failure = 'cash.insufficient';
    final reason = blankReason ? ' ' : 'اصلاح آزمایشی';
    final FinancialCommand cmd = cash
        ? CashAdjustmentCommand(idempotencyKey: h.key(), effectiveDate: Harness.d(date), drawerId: 1, currency: cur.code, signedMinor: signed, reason: reason)
        : CustomerAdjustmentCommand(idempotencyKey: h.key(), effectiveDate: Harness.d(date), customerId: cid, currency: cur.code, signedMinor: signed, reason: reason);
    final t = await run(failure, () => h.app.posting.post(cmd, h.owner));
    if (t == null) return;
    expect(t.signedAmountMinor, signed, reason: ctx);
    checkLines(t, lines);
    m.add(Tx(id: t.id, type: cash ? 'cashAdjustment' : 'customerAdjustment', date: date, lines: lines, srcCur: cur.code, srcAmt: a, customerId: cash ? null : cid));
    lastCmd = cmd;
    lastTx = t;
    _count(cash ? 'cashAdjustment' : 'customerAdjustment');
  }

  Future<void> opCapital() async {
    lastOp = 'capitalInjection';
    final cur = pickCur();
    final amt = amountFor(cur);
    final date = pickDate();
    final lines = [L('cash', cur.code, amt, 0), L('equity', cur.code, 0, amt)];
    final t = await h.app.posting.post(
      OpeningCashCommand(idempotencyKey: h.key(), effectiveDate: Harness.d(date), drawerId: 1, currency: cur.code, amountMinor: amt),
      h.owner,
    );
    checkLines(t, lines);
    m.add(Tx(id: t.id, type: 'openingCash', date: date, lines: lines, srcCur: cur.code, srcAmt: amt));
    _count('capitalInjection');
  }

  /// A single deliberate defect; the app must refuse it and change nothing.
  Future<void> opInvalid() async {
    final kinds = <String, Future<void> Function()>{
      'amount.notPositive/receipt': () => h.app.posting.post(
          ReceiptCommand(idempotencyKey: h.key(), effectiveDate: Harness.d(_today), customerId: named[0], drawerId: 1, currency: 'AFN', amountMinor: 0),
          h.owner),
      'amount.notPositive/payment': () => h.app.posting.post(
          PaymentCommand(idempotencyKey: h.key(), effectiveDate: Harness.d(_today), customerId: named[0], drawerId: 1, currency: 'USD', amountMinor: -500),
          h.owner),
      'amount.notPositive/expense': () => h.app.posting.post(
          ExpenseCommand(idempotencyKey: h.key(), effectiveDate: Harness.d(_today), description: 'x', drawerId: 1, currency: 'AFN', amountMinor: 0),
          h.owner),
      'amount.notPositive/exchange': () => h.exchange(direction: ExchangeDirection.buy, base: 'USD', quote: 'AFN', baseMinor: 0, rate: '70'),
      'rate.samePair': () => h.exchange(direction: ExchangeDirection.buy, base: 'USD', quote: 'USD', baseMinor: 100, rate: '1'),
      'rate.notPositive': () => h.exchange(direction: ExchangeDirection.sell, base: 'USD', quote: 'AFN', baseMinor: 100, rate: '0'),
      'rate.tooPrecise': () => h.exchange(direction: ExchangeDirection.sell, base: 'USD', quote: 'AFN', baseMinor: 100, rate: '70.1234567'),
      'rate.tooLarge': () => h.exchange(direction: ExchangeDirection.buy, base: 'USD', quote: 'AFN', baseMinor: 100, rate: '1000000001'),
      'amount.zero/cashAdjustment': () => h.app.posting.post(
          CashAdjustmentCommand(idempotencyKey: h.key(), effectiveDate: Harness.d(_today), drawerId: 1, currency: 'AFN', signedMinor: 0, reason: 'r'),
          h.owner),
      'date.future': () => h.receipt(named[1], 'AFN', 100, date: '2026-10-12'),
      'date.tooOld': () => h.receipt(named[1], 'AFN', 100, date: '2026-08-01'),
      'currency.unknown': () => h.receipt(named[1], 'XYZ', 100),
      'drawer.inactive': () => h.app.posting.post(
          ReceiptCommand(idempotencyKey: h.key(), effectiveDate: Harness.d(_today), customerId: named[0], drawerId: 99, currency: 'AFN', amountMinor: 100),
          h.owner),
      'customer.notFound': () => h.receipt(9999, 'AFN', 100),
    };
    final entry = kinds.entries.elementAt(rnd.nextInt(kinds.length));
    lastOp = 'invalid:${entry.key}';
    final code = entry.key.split('/').first;
    try {
      await entry.value();
    } on DomainError catch (e) {
      expect(e.code, code, reason: '$ctx: wrong rejection reason');
      _count('rejected:$code');
      return;
    }
    fail('$ctx: invalid input "${entry.key}" was accepted');
  }

  Tx? pickLive(bool Function(Tx t) test) {
    final c = m.txs.where((t) => t.live && test(t)).toList();
    return c.isEmpty ? null : c[rnd.nextInt(c.length)];
  }

  Future<void> opReverse({required bool delete}) async {
    lastOp = delete ? 'delete' : 'reverse';
    final orig = pickLive((_) => true);
    if (orig == null) return;
    final date = delete ? orig.date : _today;
    final lines = [for (final l in orig.lines) l.flip()];
    final failure = m.wouldGoNegative([(date, lines)]) ? 'cash.insufficient' : null;
    PostedTransaction? rev;
    if (delete) {
      rev = await run(failure, () => h.app.posting.delete(transactionId: orig.id, reason: 'حذف آزمایشی', actor: h.owner, idempotencyKey: h.key()));
    } else {
      rev = await run(failure, () => h.app.posting.reverse(transactionId: orig.id, reason: 'برگشت آزمایشی', actor: h.owner, idempotencyKey: h.key()));
    }
    if (rev == null) return;
    expect(rev.type, TransactionType.reversal, reason: ctx);
    expect(rev.effectiveDate.iso, date, reason: ctx);
    checkLines(rev, lines);
    orig.status = 'reversed';
    m.add(Tx(
        id: rev.id,
        type: 'reversal',
        date: date,
        lines: lines,
        srcCur: orig.srcCur,
        srcAmt: orig.srcAmt,
        customerId: orig.customerId,
        isReversal: true));
    _count(delete ? 'delete' : 'reverse');
    // The original must now read as reversed, and a second reversal must be refused.
    expect((await h.app.posting.transactionById(orig.id))!.status, TransactionStatus.reversed, reason: ctx);
    await expectLater(
      h.app.posting.reverse(transactionId: orig.id, reason: 'تکرار', actor: h.owner, idempotencyKey: h.key()),
      throwsA(isA<BusinessRuleError>().having((e) => e.code, 'code', 'reversal.repeated')),
    );
    await expectLater(
      h.app.posting.reverse(transactionId: rev.id, reason: 'برگشت برگشت', actor: h.owner, idempotencyKey: h.key()),
      throwsA(isA<BusinessRuleError>().having((e) => e.code, 'code', 'reversal.ofReversal')),
    );
  }

  Future<void> opEdit() async {
    lastOp = 'edit';
    final orig = pickLive((t) => const {'buy', 'sell', 'receipt', 'payment'}.contains(t.type));
    if (orig == null) return;
    final date = rnd.nextInt(5) == 0 ? pickDate() : orig.date;
    final cid = orig.customerId!;
    final isWalk = cid == walkIn;
    final key = h.key();
    FinancialCommand cmd;
    List<L> lines;
    String? planFailure;
    int? quote;
    Currency? baseCur;
    String? rate;
    String newType;
    if (orig.type == 'buy' || orig.type == 'sell') {
      baseCur = SeedCurrencies.all.firstWhere((c) => c.code == orig.srcCur);
      final quoteCur = SeedCurrencies.all.firstWhere((c) => c.code == orig.destCur);
      final buy = rnd.nextBool(); // direction may be swapped by an edit
      newType = buy ? 'buy' : 'sell';
      final baseMinor = amountFor(baseCur);
      rate = rateText(baseCur);
      Settlement pick() => isWalk ? Settlement.cash : (rnd.nextBool() ? Settlement.cash : Settlement.customer);
      final bs = pick(), qs = pick();
      final spec = ExSpec(buy, cid, baseCur, quoteCur, baseMinor, rate, bs, qs, null, walkIn);
      final plan = spec.plan();
      planFailure = plan.failure;
      lines = plan.lines;
      quote = plan.quote;
      cmd = ExchangeCommand(
        idempotencyKey: key,
        effectiveDate: Harness.d(date),
        direction: buy ? ExchangeDirection.buy : ExchangeDirection.sell,
        customerId: cid,
        drawerId: 1,
        baseCurrency: baseCur.code,
        quoteCurrency: quoteCur.code,
        baseAmountMinor: baseMinor,
        rate: Decimal.parse(rate),
        baseSettlement: bs,
        quoteSettlement: qs,
      );
    } else {
      final cur = SeedCurrencies.all.firstWhere((c) => c.code == orig.srcCur);
      final receipt = rnd.nextBool();
      newType = receipt ? 'receipt' : 'payment';
      final amt = amountFor(cur);
      lines = receipt ? [L('cash', cur.code, amt, 0), L('c$cid', cur.code, 0, amt)] : [L('c$cid', cur.code, amt, 0), L('cash', cur.code, 0, amt)];
      cmd = receipt
          ? ReceiptCommand(idempotencyKey: key, effectiveDate: Harness.d(date), customerId: cid, drawerId: 1, currency: cur.code, amountMinor: amt)
          : PaymentCommand(idempotencyKey: key, effectiveDate: Harness.d(date), customerId: cid, drawerId: 1, currency: cur.code, amountMinor: amt);
    }
    final reversal = [for (final l in orig.lines) l.flip()];
    String? failure = planFailure;
    if (failure == null && m.wouldGoNegative([(orig.date, reversal), (date, lines)])) failure = 'cash.insufficient';
    final t = await run(failure, () => h.app.posting.correct(transactionId: orig.id, replacement: cmd, reason: 'اصلاح اشتباه ثبت', actor: h.owner));
    if (t == null) return;
    expect(t.replacesTransactionId, orig.id, reason: ctx);
    if (quote != null) expect(t.destAmountMinor, quote, reason: ctx);
    checkLines(t, lines);
    final original = (await h.app.posting.transactionById(orig.id))!;
    expect(original.status, TransactionStatus.reversed, reason: ctx);
    final revId = original.reversedByTransactionId!;
    orig.status = 'reversed';
    m.add(Tx(
        id: revId,
        type: 'reversal',
        date: orig.date,
        lines: reversal,
        srcCur: orig.srcCur,
        srcAmt: orig.srcAmt,
        customerId: orig.customerId,
        isReversal: true));
    m.add(Tx(
      id: t.id,
      type: newType,
      date: date,
      lines: lines,
      srcCur: t.sourceCurrency!,
      srcAmt: t.sourceAmountMinor!,
      destCur: t.destCurrency,
      destAmt: t.destAmountMinor,
      rate: rate == null ? null : Decimal.parse(rate).toCanonical(),
      customerId: cid,
    ));
    _count('edit');
  }

  Future<void> opReplay() async {
    lastOp = 'replay';
    final cmd = lastCmd, tx = lastTx;
    if (cmd == null || tx == null) return;
    final before = m.txs.length;
    final again = await h.app.posting.post(cmd, h.owner);
    expect(again.id, tx.id, reason: '$ctx: replaying an idempotency key must return the same transaction');
    expect(m.txs.length, before);
    _count('replay');
  }

  Future<void> randomStep() async {
    step++;
    final r = rnd.nextInt(100);
    if (r < 33) {
      await opExchange();
    } else if (r < 47) {
      await opReceiptPayment();
    } else if (r < 55) {
      await opExpense();
    } else if (r < 62) {
      await opAdjustment();
    } else if (r < 66) {
      await opCapital();
    } else if (r < 73) {
      await opReverse(delete: false);
    } else if (r < 78) {
      await opReverse(delete: true);
    } else if (r < 85) {
      await opEdit();
    } else if (r < 89) {
      await opReplay();
    } else {
      await opInvalid();
    }
    await verify();
  }

  // ------------------------------------------------------- verification

  Future<void> verify() async {
    final q = h.app.queries;
    expect(await q.integrityProblems(), isEmpty, reason: ctx);

    // Trial balance: every account and currency equals the model; each currency sums to zero.
    final tb = await q.trialBalance();
    final got = <String, Map<String, int>>{};
    final perCur = <String, int>{};
    for (final r in tb) {
      got.putIfAbsent(r.accountCode, () => {})[r.currency] = r.netMinor;
      perCur.update(r.currency, (v) => v + r.netMinor, ifAbsent: () => r.netMinor);
    }
    expect(perCur.values.every((v) => v == 0), isTrue, reason: '$ctx: trial balance does not sum to zero: $perCur');
    final want = {for (final e in m.netByAccount().entries) _code(e.key): _nz(e.value)};
    expect({for (final e in got.entries) e.key: _nz(e.value)}..removeWhere((_, v) => v.isEmpty),
        want..removeWhere((_, v) => v.isEmpty),
        reason: '$ctx: trial balance by account');

    expect(_nz(await q.cashBalances()), _nz(m.netByCur('cash')), reason: '$ctx: cash');
    for (final cid in [walkIn, ...named]) {
      final actual = {for (final b in await q.customerBalances(cid)) b.currency: b.positionMinor};
      // customer position is credit-positive = -(dr-cr)
      expect(_nz(actual), _nz({for (final e in m.netByCur('c$cid').entries) e.key: -e.value}), reason: '$ctx: customer $cid');
    }
    expect(_nz(await q.exchangePosition()), _nz({for (final e in m.netByCur('pos').entries) e.key: -e.value}), reason: '$ctx: position');
    expect(await h.count('transactions'), m.txs.length, reason: '$ctx: transaction rows');
    expect(await h.count('journal_lines'), m.all.length, reason: '$ctx: journal lines');
    // Cash can never be negative on any date.
    for (final c in SeedCurrencies.all) {
      var run = 0;
      final byDate = m.cashByDate(c.code);
      for (final d in byDate.keys.toList()..sort()) {
        run += byDate[d]!;
        expect(run, greaterThanOrEqualTo(0), reason: '$ctx: ${c.code} cash negative on $d');
      }
    }
  }

  Future<void> verifyReports() async {
    final q = h.app.queries;
    final ranges = [('2026-10-01', '2026-10-11'), ('2026-10-03', '2026-10-08'), ('2026-10-05', '2026-10-05'), ('2026-10-09', '2026-10-11')];
    bool inRange(String d, String f, String t) => d.compareTo(f) >= 0 && d.compareTo(t) <= 0;

    for (final (f, t) in ranges) {
      // Cash movement (opening / inflow / outflow per currency).
      final mv = {for (final r in await q.cashMovement(BusinessDate.parse(f), BusinessDate.parse(t))) r.currency: r};
      for (final c in SeedCurrencies.all) {
        final opening = m.lines(acct: 'cash', cur: c.code, when: (d) => d.compareTo(f) < 0).fold(0, (s, l) => s + l.dr - l.cr);
        final inflow = m.lines(acct: 'cash', cur: c.code, when: (d) => inRange(d, f, t)).fold(0, (s, l) => s + l.dr);
        final outflow = m.lines(acct: 'cash', cur: c.code, when: (d) => inRange(d, f, t)).fold(0, (s, l) => s + l.cr);
        final r = mv[c.code];
        expect(r?.openingMinor ?? 0, opening, reason: 'cashMovement $f..$t ${c.code} opening');
        expect(r?.inflowMinor ?? 0, inflow, reason: 'cashMovement $f..$t ${c.code} inflow');
        expect(r?.outflowMinor ?? 0, outflow, reason: 'cashMovement $f..$t ${c.code} outflow');
        expect(r?.closingMinor ?? 0, opening + inflow - outflow, reason: 'cashMovement closing');
      }

      // Income and expense accounts (fees 4100, expenses 5100, over/short 5200).
      final ie = await q.incomeAndExpense(BusinessDate.parse(f), BusinessDate.parse(t));
      final gotIe = {for (final r in ie) '${r.accountCode}|${r.currency}': (r.debitMinor, r.creditMinor)};
      final wantIe = <String, (int, int)>{};
      for (final acct in ['fee', 'exp', 'os']) {
        for (final c in SeedCurrencies.all) {
          final ls = m.lines(acct: acct, cur: c.code, when: (d) => inRange(d, f, t)).toList();
          if (ls.isEmpty) continue;
          wantIe['${_code(acct)}|${c.code}'] = (ls.fold(0, (s, l) => s + l.dr), ls.fold(0, (s, l) => s + l.cr));
        }
      }
      expect(gotIe, wantIe, reason: 'incomeAndExpense $f..$t');

      // Exchange activity (only live buys/sells).
      final act = await q.exchangeActivity(BusinessDate.parse(f), BusinessDate.parse(t));
      final groups = <String, List<Tx>>{};
      for (final x in m.txs.where((x) => x.live && (x.type == 'buy' || x.type == 'sell') && inRange(x.date, f, t))) {
        groups.putIfAbsent('${x.type}|${x.srcCur}|${x.destCur}', () => []).add(x);
      }
      expect(act.length, groups.length, reason: 'exchangeActivity groups $f..$t');
      for (final row in act) {
        final xs = groups['${row.type.name}|${row.baseCurrency}|${row.quoteCurrency}']!;
        expect(row.count, xs.length, reason: 'activity count');
        expect(row.baseTotalMinor, xs.fold(0, (s, x) => s + x.srcAmt), reason: 'activity base total');
        expect(row.quoteTotalMinor, xs.fold(0, (s, x) => s + x.destAmt!), reason: 'activity quote total');
        final rates = xs.map((x) => Decimal.parse(x.rate!)).toList()..sort();
        expect(Decimal.parse(row.minRate), rates.first, reason: 'activity min rate');
        expect(Decimal.parse(row.maxRate), rates.last, reason: 'activity max rate');
      }

      // Type summary (every status; reversals counted as their own type).
      final ts = await q.typeSummary(BusinessDate.parse(f), BusinessDate.parse(t));
      final gotTs = {for (final r in ts) '${r.type.name}|${r.currency}': (r.count, r.totalMinor)};
      final wantTs = <String, (int, int)>{};
      for (final x in m.txs.where((x) => inRange(x.date, f, t))) {
        final k = '${x.type}|${x.srcCur}';
        final (c, s) = wantTs[k] ?? (0, 0);
        wantTs[k] = (c + 1, s + x.srcAmt);
      }
      expect(gotTs, wantTs, reason: 'typeSummary $f..$t');
    }

    // Reconciliation expectation per currency and date.
    for (final c in SeedCurrencies.all) {
      for (final d in _dates) {
        final snap = await h.app.reconciliation.compute(1, c.code, BusinessDate.parse(d));
        expect(snap.openingMinor, m.lines(acct: 'cash', cur: c.code, when: (x) => x.compareTo(d) < 0).fold(0, (s, l) => s + l.dr - l.cr), reason: 'recon opening ${c.code} $d');
        expect(snap.inflowMinor, m.lines(acct: 'cash', cur: c.code, when: (x) => x == d).fold(0, (s, l) => s + l.dr), reason: 'recon inflow ${c.code} $d');
        expect(snap.outflowMinor, m.lines(acct: 'cash', cur: c.code, when: (x) => x == d).fold(0, (s, l) => s + l.cr), reason: 'recon outflow ${c.code} $d');
        expect(snap.expectedMinor, m.lines(acct: 'cash', cur: c.code, when: (x) => x.compareTo(d) <= 0).fold(0, (s, l) => s + l.dr - l.cr), reason: 'recon expected ${c.code} $d');
      }
    }

    // Customer statements: running balance, opening for a mid-range start, line counts.
    for (final cid in named) {
      final rec = (await h.app.customers.byId(cid))!;
      for (final c in SeedCurrencies.all) {
        final st = await q.customerStatement(rec, c.code);
        final modelLines = [for (final (d, l) in m.all) if (l.acct == 'c$cid' && l.cur == c.code) (d, l)];
        expect(st.lines.length, modelLines.length, reason: 'statement lines customer $cid ${c.code}');
        var run = 0;
        for (final line in st.lines) {
          run += line.creditMinor - line.debitMinor;
          expect(line.runningPositionMinor, run, reason: 'statement running balance customer $cid ${c.code}');
        }
        expect(st.closingPositionMinor, -m.net('c$cid', c.code), reason: 'statement closing customer $cid ${c.code}');
        final mid = await q.customerStatement(rec, c.code, from: BusinessDate.parse('2026-10-05'));
        final openMid = -m.lines(acct: 'c$cid', cur: c.code, when: (d) => d.compareTo('2026-10-05') < 0).fold(0, (s, l) => s + l.dr - l.cr);
        expect(mid.openingPositionMinor, openMid, reason: 'statement opening customer $cid ${c.code}');
        expect(mid.closingPositionMinor, st.closingPositionMinor, reason: 'statement from/to consistency');
      }
    }

    // Journal filters.
    expect(await q.journalCount(const JournalFilter()), m.txs.length, reason: 'journal total');
    expect(await q.journalCount(const JournalFilter(activeOnly: true)), m.txs.where((t) => t.live).length, reason: 'journal active');
    expect(await q.journalCount(const JournalFilter(status: TransactionStatus.reversed)), m.txs.where((t) => t.status == 'reversed').length, reason: 'journal reversed');
    for (final type in TransactionType.values) {
      expect(await q.journalCount(JournalFilter(types: {type})), m.txs.where((t) => t.type == type.name).length, reason: 'journal type ${type.name}');
    }
    for (final cid in named) {
      expect(await q.journalCount(JournalFilter(customerId: cid)), m.txs.where((t) => t.customerId == cid).length,
          reason: 'journal customer $cid');
    }

    // Customer totals: liabilities and receivables per currency.
    final totals = await q.customerTotals();
    for (final c in SeedCurrencies.all) {
      var liab = 0, recv = 0;
      for (final cid in [walkIn, ...named]) {
        final pos = -m.net('c$cid', c.code);
        if (pos > 0) liab += pos;
        if (pos < 0) recv -= pos;
      }
      expect(totals[c.code]?.liabilities ?? 0, liab, reason: 'liabilities ${c.code}');
      expect(totals[c.code]?.receivables ?? 0, recv, reason: 'receivables ${c.code}');
    }
    // Cashbox availability equals cash (pooled fund).
    final avail = await q.cashAvailability();
    for (final c in SeedCurrencies.all) {
      expect(avail[c.code]?.availableMinor ?? 0, m.net('cash', c.code), reason: 'availability ${c.code}');
    }
  }
}

// -------------------------------------------------------- exchange planning

class ExSpec {
  ExSpec(this.buy, this.cid, this.base, this.quote, this.baseMinor, this.rate, this.baseS, this.quoteS, this.fee, this.walkIn);
  final bool buy;
  final int cid;
  final Currency base, quote;
  final int baseMinor;
  final String rate;
  final Settlement baseS, quoteS;
  final ExchangeFee? fee;
  final int walkIn;

  ({String? failure, List<L> lines, int quote}) plan() {
    final q = oracleConvertText(baseMinor, base, quote, rate);
    if (q > BigInt.from(Decimal.maxMinor)) return (failure: 'amount.tooLarge', lines: const [], quote: 0);
    if (q <= BigInt.zero) return (failure: 'amount.convertedZero', lines: const [], quote: 0);
    final qm = q.toInt();
    final usesCustomer = baseS == Settlement.customer || quoteS == Settlement.customer || fee?.settlement == Settlement.customer;
    if (cid == walkIn && usesCustomer) return (failure: 'customer.walkInNotAllowed', lines: const [], quote: qm);
    String acct(Settlement s) => s == Settlement.cash ? 'cash' : 'c$cid';
    final lines = buy
        ? [
            L(acct(baseS), base.code, baseMinor, 0),
            L('pos', base.code, 0, baseMinor),
            L('pos', quote.code, qm, 0),
            L(acct(quoteS), quote.code, 0, qm),
          ]
        : [
            L('pos', base.code, baseMinor, 0),
            L(acct(baseS), base.code, 0, baseMinor),
            L(acct(quoteS), quote.code, qm, 0),
            L('pos', quote.code, 0, qm),
          ];
    final f = fee;
    if (f != null) {
      lines
        ..add(L(acct(f.settlement), f.currency, f.amountMinor, 0))
        ..add(L('fee', f.currency, 0, f.amountMinor));
    }
    return (failure: null, lines: lines, quote: qm);
  }
}

// -------------------------------------------------------------------- main

void main() {
  late Harness h;
  setUp(() async => h = await Harness.create());
  tearDown(() => h.dispose());

  final ops = int.tryParse(const String.fromEnvironment('QA_OPS')) ?? 90;
  for (final seed in const [1, 2, 3, 5, 8, 13]) {
    test('seed $seed: $ops random operations match the independent model after every step', () async {
      final fz = Fuzz(h, Random(seed));
      await fz.init();
      for (var i = 0; i < ops; i++) {
        await fz.randomStep();
      }
      await fz.verifyReports();
    }, timeout: const Timeout(Duration(minutes: 10)));
  }

  tearDownAll(() {
    // ignore: avoid_print
    print('QA coverage of the random runs: ${(_stats.entries.toList()..sort((a, b) => a.key.compareTo(b.key))).map((e) => '${e.key}=${e.value}').join(', ')}');
    for (final k in ['buy', 'sell', 'receipt', 'payment', 'expense', 'cashAdjustment', 'customerAdjustment', 'capitalInjection', 'reverse', 'delete', 'edit', 'replay', 'exchange+fee', 'exchange+customerLeg', 'rejected:cash.insufficient', 'rejected:customer.walkInNotAllowed', 'rejected:amount.convertedZero']) {
      expect(_stats[k] ?? 0, greaterThan(0), reason: 'the random runs never exercised "$k"');
    }
  });
}
