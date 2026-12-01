import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:hadid_exchange/application/customer_service.dart';
import 'package:hadid_exchange/application/firebase_sync.dart';
import 'package:hadid_exchange/application/ledger_events.dart';
import 'package:hadid_exchange/application/posting_service.dart';
import 'package:hadid_exchange/application/user_management_service.dart';
import 'package:hadid_exchange/domain/money/currency.dart';
import 'package:hadid_exchange/domain/money/decimal.dart';
import 'package:hadid_exchange/domain/transactions/financial_command.dart';
import 'package:hadid_exchange/infrastructure/sync/firebase_rest.dart';
import 'package:hadid_exchange/infrastructure/sync/ledger_snapshot.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../support/harness.dart';

// ---------------------------------------------------------------- fake RTDB

/// A Realtime Database stand-in that enforces what the real service enforces
/// on `users/{uid}` (per-table keys): key rules, depth, no `null` or empty
/// children, no array-like keys, the validation rule from
/// `firebase/database.rules.json`, and ETag compare-and-set.
final class _Rtdb {
  _Rtdb(this.config);

  final FirebaseConfig config;
  int version = 0;
  Object? stored;
  int writes = 0;
  int reads = 0;
  final List<String> rejected = [];

  Future<({Object? value, String etag})> read() async {
    reads++;
    return (
      value: stored == null ? null : jsonDecode(jsonEncode(stored)),
      etag: '$version',
    );
  }

  Future<void> write(Object? data, String etag) async {
    if (etag != '$version') {
      throw const FirebaseFailure('Conflict', status: 412);
    }
    if (data == null) {
      stored = null;
    } else {
      final problems = rtdbProblems(data);
      if (problems.isNotEmpty) {
        rejected.addAll(problems);
        throw FirebaseFailure('Rejected: ${problems.first}', status: 400);
      }
      stored = jsonDecode(jsonEncode(data));
    }
    version++;
    writes++;
  }

  /// Everything Firebase would refuse for the POS-style `users/{uid}` layout
  /// (arrays with a leading null slot are intentional, like the other project).
  static List<String> rtdbProblems(Object? root) {
    final problems = <String>[];
    void walk(Object? node, String path, int depth, {bool inArray = false}) {
      if (depth > 32) problems.add('$path: deeper than 32 levels');
      switch (node) {
        case null:
          if (!inArray) problems.add('$path: null value (Firebase drops it)');
        case Map():
          if (node.isEmpty) problems.add('$path: empty object (Firebase drops it)');
          for (final entry in node.entries) {
            final key = '${entry.key}';
            final here = '$path/$key';
            if (entry.key is! String) problems.add('$here: non-string key');
            if (key.isEmpty ||
                utf8.encode(key).length > 768 ||
                RegExp(r'[.$#\[\]/\x00-\x1F\x7F]').hasMatch(key)) {
              problems.add('$here: illegal key');
            }
            walk(entry.value, here, depth + 1);
          }
        case List():
          if (node.isEmpty) problems.add('$path: empty list');
          for (var i = 0; i < node.length; i++) {
            walk(node[i], '$path/$i', depth + 1, inArray: true);
          }
        case String():
          if (utf8.encode(node).length > 10 * 1024 * 1024) {
            problems.add('$path: string above 10 MB');
          }
        case num():
          if (node is double && !node.isFinite) problems.add('$path: not finite');
        case bool():
          break;
        default:
          problems.add('$path: unsupported ${node.runtimeType}');
      }
    }

    walk(root, 'users/\$uid', 1);
    // ".validate" of database.rules.json (meta only; tables are POS arrays).
    if (root is! Map ||
        root['schema'] is! num ||
        root['format'] != LedgerSnapshot.cloudFormat ||
        root['digest'] is! String ||
        root['revision'] is! String ||
        root['uploadedAt'] is! String) {
      problems.add('users/\$uid: fails the database rules validation');
    }
    for (final table in LedgerSnapshot.tables.keys) {
      final node = root is Map ? root[table] : null;
      if (node == null) continue;
      if (node is! List && node is! Map) {
        problems.add('users/\$uid/$table: must be a list or map of rows');
      }
    }
    return problems;
  }
}

final class _Session implements FirebaseRemote {
  _Session(this.cloud);

  final _Rtdb cloud;

  @override
  FirebaseConfig get config => cloud.config;

  @override
  String? uid;

  @override
  Future<String> signIn(String email, String password) async {
    uid = 'hadid-owner';
    return email;
  }

  @override
  Future<bool> isEmailVerified() async => true;

  @override
  Future<({Object? value, String etag})> read() => cloud.read();

  @override
  Future<void> write(Object? data, String etag) => cloud.write(data, etag);
}

/// A separate preferences store per simulated PC.
final class _Prefs implements SharedPreferences {
  final Map<String, Object> values = {};

  @override
  List<String>? getStringList(String key) =>
      (values[key] as List?)?.cast<String>();

  @override
  Future<bool> setStringList(String key, List<String> value) async {
    values[key] = List<String>.of(value);
    return true;
  }

  @override
  String? getString(String key) => values[key] as String?;

  @override
  Future<bool> setString(String key, String value) async {
    values[key] = value;
    return true;
  }

  @override
  Future<bool> remove(String key) async {
    values.remove(key);
    return true;
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

/// One PC: its own database, preferences and Firebase session.
final class _Pc {
  _Pc._(this.name, this.h, this.sync, this.prefs, this.events);

  final String name;
  final Harness h;
  final FirebaseSync sync;
  final SharedPreferences prefs;
  final List<LedgerChange> events;

  static Future<_Pc> open(String name, _Rtdb cloud, {bool auto = false}) async {
    final h = await Harness.create();
    final prefs = _Prefs()
      ..values['firebase.config'] = [
        cloud.config.database.origin,
        cloud.config.apiKey,
      ];
    final sync = FirebaseSync(
      h.app,
      prefs,
      remoteFactory: (_) => _Session(cloud),
    );
    await sync.signIn('owner@example.com', 'secret');
    if (auto) await sync.setEnabled(h.owner, true);
    final events = <LedgerChange>[];
    h.app.events.stream.listen(events.add);
    return _Pc._(name, h, sync, prefs, events);
  }

  Future<SnapshotTables> capture() => h.app.db.transaction(LedgerSnapshot.capture);

  Future<String> digest() async => LedgerSnapshot.digest(await capture());

  Future<void> dispose() async {
    sync.dispose();
    await h.dispose();
  }
}

Future<void> until(
  bool Function() condition, {
  Duration timeout = const Duration(seconds: 20),
  String reason = 'condition',
}) async {
  final end = DateTime.now().add(timeout);
  while (!condition()) {
    if (DateTime.now().isAfter(end)) fail('Timed out waiting for $reason');
    await Future<void>.delayed(const Duration(milliseconds: 40));
  }
}

// ------------------------------------------------------------ the scenario

/// One step per app section that writes data that must reach the cloud.
final class _Step {
  const _Step(this.section, this.run);
  final String section;
  final Future<void> Function() run;
}

List<_Step> _steps(Harness h) {
  late int karim;
  late int zahra;
  late int walkIn;
  late int sellId;
  late int recId;
  final date = '2026-10-05';
  return [
    _Step('settings: exchange name', () async {
      await h.app.catalog.putSetting('business.name', 'صرافی حدید ☺ ‌ZWNJ', h.owner);
    }),
    _Step('settings: posting policy', () async {
      await h.app.catalog.putSetting('posting.max_backdate_days', '400', h.owner);
    }),
    _Step('currencies: add', () async {
      await h.app.catalog.addCurrency(
        const Currency(
          code: 'GBP',
          nameFa: 'پوند',
          symbol: '£',
          precision: 2,
          rateScale: 4,
          rounding: RoundingMode.halfUp,
          sortOrder: 9,
        ),
        h.owner,
      );
    }),
    _Step('currencies: edit', () async {
      await h.app.catalog.updateCurrency(
        const Currency(
          code: 'GBP',
          nameFa: 'پوند',
          symbol: '£',
          precision: 2,
          rateScale: 4,
          rounding: RoundingMode.halfUp,
          sortOrder: 9,
        ),
        h.owner,
      );
    }),
    _Step('cash drawers: rename', () async {
      await h.app.catalog.updateDrawer(
        1,
        name: 'صندوق فرعی',
        isActive: true,
        actor: h.owner,
      );
    }),
    _Step('customers: create', () async {
      karim = (await h.app.customers.create(
        const CustomerInput(
          name: 'کریم‌خان 🙂',
          phone: '0700 000 111',
          idDocument: 'ID-1',
          address: 'کابل',
          notes: 'یادداشت',
        ),
        h.owner,
      )).id;
      zahra = (await h.customer('زهرا')).id;
      walkIn = await h.walkInId();
    }),
    _Step('customers: edit', () async {
      await h.app.customers.update(
        karim,
        const CustomerInput(name: 'کریم‌خان', phone: '0700 999 999'),
        h.owner,
      );
    }),
    _Step('customers: deactivate and reactivate', () async {
      await h.app.customers.setActive(zahra, false, h.owner);
      await h.app.customers.setActive(zahra, true, h.owner);
    }),
    _Step('rates: board', () async {
      await h.app.rates.setRate(
        base: 'USD',
        quote: 'AFN',
        buyRate: Decimal.parse('70.125'),
        sellRate: Decimal.parse('71.875'),
        actor: h.owner,
      );
      await h.app.rates.setRate(
        base: 'USD',
        quote: 'PKR',
        buyRate: Decimal.parse('278.5'),
        sellRate: Decimal.parse('280'),
        actor: h.owner,
      );
    }),
    _Step('capital: opening cash and injection', () async {
      await h.openingCash('AFN', afn(500000), date: '2026-10-01');
      await h.openingCash('USD', usd(20000), date: '2026-10-01');
      await h.openingCash('AFN', afn(1000), date: '2026-10-02');
    }),
    _Step('customers: opening balance', () async {
      await h.app.posting.post(
        OpeningCustomerCommand(
          idempotencyKey: h.key(),
          effectiveDate: Harness.d('2026-10-01'),
          customerId: zahra,
          currency: 'AFN',
          signedMinor: afn(300),
          drawerId: 1,
        ),
        h.owner,
      );
    }),
    _Step('exchange: buy', () async {
      await h.exchange(
        direction: ExchangeDirection.buy,
        base: 'USD',
        quote: 'AFN',
        baseMinor: usd(100),
        rate: '70.125',
        customerId: karim,
        date: date,
      );
    }),
    _Step('exchange: sell with fee and customer settlement', () async {
      sellId = (await h.exchange(
        direction: ExchangeDirection.sell,
        base: 'USD',
        quote: 'AFN',
        baseMinor: usd(50),
        rate: '71.875',
        customerId: walkIn,
        date: date,
        quoteSettlement: Settlement.cash,
        fee: const ExchangeFee(currency: 'AFN', amountMinor: 5000),
      )).id;
    }),
    _Step('cash: receipt and payment', () async {
      recId = (await h.receipt(karim, 'AFN', afn(1000), date: '2026-10-06')).id;
      await h.payment(karim, 'AFN', afn(200), date: '2026-10-06');
    }),
    _Step('expenses', () async {
      await h.app.posting.post(
        ExpenseCommand(
          idempotencyKey: h.key(),
          effectiveDate: Harness.d('2026-10-06'),
          description: 'کرایه دفتر',
          drawerId: 1,
          currency: 'AFN',
          amountMinor: afn(150),
        ),
        h.owner,
      );
    }),
    _Step('adjustments: cash and customer', () async {
      await h.app.posting.post(
        CashAdjustmentCommand(
          idempotencyKey: h.key(),
          effectiveDate: Harness.d('2026-10-06'),
          drawerId: 1,
          currency: 'AFN',
          signedMinor: afn(5),
          reason: 'اصلاح',
        ),
        h.owner,
      );
      await h.app.posting.post(
        CustomerAdjustmentCommand(
          idempotencyKey: h.key(),
          effectiveDate: Harness.d('2026-10-06'),
          customerId: karim,
          currency: 'AFN',
          signedMinor: afn(10),
          reason: 'اصلاح حساب',
        ),
        h.owner,
      );
    }),
    _Step('journal: edit (correct) a transaction', () async {
      final extra = await h.receipt(karim, 'AFN', afn(30), date: '2026-10-06');
      await h.app.posting.correct(
        transactionId: extra.id,
        replacement: ReceiptCommand(
          idempotencyKey: h.key(),
          effectiveDate: Harness.d('2026-10-06'),
          customerId: karim,
          drawerId: 1,
          currency: 'AFN',
          amountMinor: afn(35),
        ),
        reason: 'اصلاح مبلغ',
        actor: h.owner,
      );
    }),
    _Step('journal: reverse a transaction', () async {
      await h.reverse(sellId, date: '2026-10-07');
    }),
    _Step('journal: delete a transaction', () async {
      await h.app.posting.delete(
        transactionId: recId,
        reason: 'ورودی اشتباه',
        actor: h.owner,
        idempotencyKey: h.key(),
      );
    }),
    _Step('reconciliation: count, adjust, close, reopen', () async {
      final r = await h.app.reconciliation.saveCount(
        drawerId: 1,
        currency: 'USD',
        date: Harness.d('2026-10-08'),
        countedMinor: usd(19990),
        actor: h.owner,
        notes: 'شمارش',
      );
      await h.app.reconciliation.postAdjustment(r.id, 'کسری', h.owner);
      await h.app.reconciliation.acknowledgeDifference(r.id, 'کسری', h.owner);
      await h.app.reconciliation.close(r.id, h.owner);
      await h.app.reconciliation.reopen(r.id, 'بازبینی', h.owner);
    }),
    _Step('reconciliation: void a count', () async {
      final r = await h.app.reconciliation.saveCount(
        drawerId: 1,
        currency: 'AFN',
        date: Harness.d('2026-10-09'),
        countedMinor: afn(1),
        actor: h.owner,
      );
      await h.app.reconciliation.voidCount(r.id, 'اشتباه', h.owner);
    }),
    _Step('customers: anonymize', () async {
      final erased = (await h.customer('حذف‌شونده')).id;
      await h.app.customers.anonymize(erased, h.owner, reason: 'درخواست مشتری');
    }),
  ];
}

Future<void> _runAll(Harness h) async {
  for (final step in _steps(h)) {
    await step.run();
  }
}

// ------------------------------------------------------------------- tests

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late _Rtdb cloud;
  final pcs = <_Pc>[];

  Future<_Pc> openPc(String name, {bool auto = false}) async {
    final pc = await _Pc.open(name, cloud, auto: auto);
    pcs.add(pc);
    return pc;
  }

  setUp(() {
    cloud = _Rtdb(
      FirebaseConfig('https://hadid-test.firebaseio.com', 'test-key'),
    );
  });

  tearDown(() async {
    for (final pc in pcs) {
      await pc.dispose();
    }
    pcs.clear();
  });

  group('structure on the server', () {
    test('every section produces a snapshot Firebase accepts unchanged', () async {
      final a = await openPc('A');
      await _runAll(a.h);
      await a.sync.syncNow(a.h.owner);

      expect(cloud.rejected, isEmpty);
      final root = cloud.stored as Map;
      expect(
        rtdbProblemsOf(root),
        isEmpty,
        reason: 'what the server holds must obey every Firebase storage rule',
      );
      expect(
        root.keys.toSet(),
        {
          ...LedgerSnapshot.metaKeys,
          ...LedgerSnapshot.tables.keys,
        },
      );
      expect(root['format'], LedgerSnapshot.cloudFormat);

      // Round trip through the server changes nothing.
      final decoded = LedgerSnapshot.decode(root);
      expect(LedgerSnapshot.digest(decoded), root['digest']);
      expect(LedgerSnapshot.digest(decoded), await a.digest());

      // POS-style: each non-empty table is a list with a leading null slot.
      for (final table in LedgerSnapshot.tables.keys) {
        final rows = root[table];
        if (rows == null) continue;
        expect(rows, isA<List>(), reason: table);
        final list = rows as List;
        expect(list, isNotEmpty, reason: table);
        expect(list.first, isNull, reason: '$table[0] unused like POS');
        for (var i = 1; i < list.length; i++) {
          final row = list[i];
          if (row == null) continue; // sparse id gap
          expect(row, isA<Map>(), reason: '$table/$i');
          expect(
            (row as Map).values,
            everyElement(isNotNull),
            reason: '$table/$i must omit null fields',
          );
        }
      }
      // The scenario really exercised the ledger.
      for (final table in [
        'currencies',
        'customers',
        'cash_drawers',
        'accounts',
        'exchange_rates',
        'transactions',
        'journal_entries',
        'journal_lines',
        'opening_balances',
        'reconciliation_records',
        'transaction_corrections',
      ]) {
        expect(decoded[table], isNotEmpty, reason: '$table should have rows');
      }
    });

    test('the Firebase rules file matches what the app writes', () async {
      final rules = jsonDecode(
        await File('firebase/database.rules.json').readAsString(),
      ) as Map;
      final uid = (rules['rules'] as Map)['users'][r'$uid'] as Map;
      expect(uid['.read'], contains(r'auth.uid === $uid'));
      expect(uid['.write'], contains(r'auth.uid === $uid'));
      final validate = uid['.validate'] as String;

      final a = await openPc('A');
      await a.h.customer('نمونه');
      await a.sync.syncNow(a.h.owner);
      for (final key in LedgerSnapshot.metaKeys) {
        expect(validate, contains("'$key'"), reason: 'rules must know "$key"');
      }
      // Write rules apply on the uid node itself (POS table arrays are free-form).
      expect(uid.keys.where((k) => !'$k'.startsWith('.')), isEmpty);
    });

    test('no row appears twice and primary keys are unique', () async {
      final a = await openPc('A');
      await _runAll(a.h);
      final data = await a.capture();
      for (final entry in LedgerSnapshot.tables.entries) {
        final seen = <Object?>{};
        for (final encoded in data[entry.key]!) {
          final row = jsonDecode(encoded) as Map;
          expect(
            seen.add(row[entry.value]),
            isTrue,
            reason: 'duplicate ${entry.key}.${entry.value}=${row[entry.value]}',
          );
        }
        expect(
          data[entry.key]!.toSet().length,
          data[entry.key]!.length,
          reason: 'identical rows in ${entry.key}',
        );
      }
    });

    test('secrets and machine-local data never leave this PC', () async {
      final a = await openPc('A');
      await a.h.app.users.createUser(
        UserInput(
          username: 'teller@example.com',
          displayName: 'صندوقدار',
          roleId: (await a.h.app.users.roles()).firstWhere((r) => r.code == 'cashier').id,
        ),
        password: 'very-secret-1',
        actor: a.h.owner,
      );
      await a.h.app.catalog.putSetting('backup.auto_enabled', '1', a.h.owner);
      await a.h.app.catalog.putSetting('excel.auto_enabled', '1', a.h.owner);
      await _runAll(a.h);
      await a.sync.syncNow(a.h.owner);

      final text = jsonEncode(cloud.stored);
      for (final secret in [
        'password_hash',
        'password_salt',
        'very-secret-1',
        'teller@example.com',
        'backup.auto',
        'excel.auto',
        'idToken',
        'refreshToken',
        'secret',
      ]) {
        expect(text, isNot(contains(secret)), reason: secret);
      }
      final stored = cloud.stored as Map;
      for (final local in [
        'users',
        'roles',
        'permissions',
        'role_permissions',
        'user_permissions',
        'audit_logs',
        'backup_history',
        'excel_export_history',
        'legacy_import_runs',
        'migration_issues',
        'schema_migrations',
      ]) {
        expect(stored.containsKey(local), isFalse, reason: local);
      }
      expect(
        stored.keys.where((k) => !LedgerSnapshot.metaKeys.contains(k)),
        everyElement(isIn(LedgerSnapshot.tables.keys)),
      );
      final settings = (LedgerSnapshot.decode(cloud.stored)['application_settings']!)
          .map((row) => (jsonDecode(row) as Map)['key'] as String);
      expect(
        settings,
        everyElement(predicate<String>((k) => k.startsWith('business.') || k.startsWith('posting.'))),
      );
    });

    test('exact values survive the server: decimals, big numbers, Persian text, nulls', () async {
      final a = await openPc('A');
      await a.h.app.catalog.putSetting('business.name', 'صرافی «حدید» ☺ ‌', a.h.owner);
      final c = await a.h.app.customers.create(
        const CustomerInput(name: 'کریم‌خان 🙂\n"quote" \\ slash', notes: null),
        a.h.owner,
      );
      await a.h.app.rates.setRate(
        base: 'USD',
        quote: 'AFN',
        buyRate: Decimal.parse('70.125'),
        sellRate: Decimal.parse('71.875'),
        actor: a.h.owner,
      );
      await a.h.openingCash('AFN', 90071992547409, date: '2026-10-01');
      await a.h.receipt(c.id, 'AFN', 9007199254740, date: '2026-10-02');
      await a.sync.syncNow(a.h.owner);

      final local = await a.capture();
      final remote = LedgerSnapshot.decode(cloud.stored);
      expect(
        LedgerSnapshot.digest(remote),
        LedgerSnapshot.digest(local),
        reason: 'server copy matches local after RTDB omits null fields',
      );
      final customer = remote['customers']!
          .map((r) => jsonDecode(r) as Map)
          .firstWhere((r) => (r['name'] as String).contains('quote'));
      expect(customer['name'], 'کریم‌خان 🙂\n"quote" \\ slash');
      expect(customer['notes'], isNull);
      final rate = jsonDecode(remote['exchange_rates']!.single) as Map;
      expect(rate['buy_rate'], '70.125');
      expect(rate['sell_rate'], '71.875');
      final lines = remote['journal_lines']!.map((r) => jsonDecode(r) as Map);
      expect(
        lines.map((l) => (l['debit_minor'] as int) + (l['credit_minor'] as int)),
        contains(90071992547409),
      );
    });
  });

  group('no duplicate or lost uploads', () {
    test('syncing again with no change does not upload again', () async {
      final a = await openPc('A');
      await _runAll(a.h);
      await a.sync.syncNow(a.h.owner);
      final version = cloud.version;
      final revision = (cloud.stored as Map)['revision'];
      for (var i = 0; i < 4; i++) {
        await a.sync.syncNow(a.h.owner);
      }
      expect(cloud.version, version);
      expect(cloud.writes, 1);
      expect((cloud.stored as Map)['revision'], revision);
      expect(a.sync.pending, isFalse);
      expect(a.sync.status, CloudStatus.synced);
    });

    test('restarting the app does not re-upload data the server already has', () async {
      final a = await openPc('A');
      await _runAll(a.h);
      await a.sync.syncNow(a.h.owner);
      expect(cloud.writes, 1);

      // A fresh FirebaseSync over the same database and the same saved
      // preferences, exactly like launching the app again.
      final again = FirebaseSync(
        a.h.app,
        a.prefs,
        remoteFactory: (_) => _Session(cloud),
      );
      addTearDown(again.dispose);
      await again.signIn('owner@example.com', 'secret');
      await again.setEnabled(a.h.owner, true);
      again.wake();
      await Future<void>.delayed(const Duration(milliseconds: 500));
      expect(cloud.writes, 1, reason: 'unchanged ledger must not be sent again');
      expect(again.status, isNot(CloudStatus.failed));
    });

    test('a burst of changes ends with one consistent copy', () async {
      final a = await openPc('A', auto: true);
      final before = cloud.writes;
      for (var i = 0; i < 12; i++) {
        await a.h.customer('مشتری $i');
      }
      await until(
        () => a.sync.status == CloudStatus.synced && cloud.writes > before,
        reason: 'automatic upload',
      );
      await until(
        () => !a.sync.busy && !a.sync.pending,
        reason: 'idle',
      );
      expect(cloud.writes - before, lessThanOrEqualTo(3),
          reason: 'changes are batched, not uploaded one by one');
      expect(LedgerSnapshot.digest(LedgerSnapshot.decode(cloud.stored)), await a.digest());
      final customers = LedgerSnapshot.decode(cloud.stored)['customers']!;
      expect(
        customers.map((r) => (jsonDecode(r) as Map)['name']).where((n) => RegExp(r'^مشتری \d+$').hasMatch('$n')),
        hasLength(12),
      );
    });

    test('five parallel wake-ups never overlap or double-write', () async {
      final a = await openPc('A', auto: true);
      await a.h.customer('نخست');
      for (var i = 0; i < 5; i++) {
        a.sync.wake();
      }
      await until(() => cloud.writes >= 1 && !a.sync.busy, reason: 'first upload');
      await Future<void>.delayed(const Duration(milliseconds: 300));
      expect(cloud.writes, 1);
      expect(a.sync.status, CloudStatus.synced);
    });

    test('revision changes only when data changes', () async {
      final a = await openPc('A');
      await a.h.customer('یک');
      await a.sync.syncNow(a.h.owner);
      final first = (cloud.stored as Map)['revision'];
      await a.h.customer('دو');
      await a.sync.syncNow(a.h.owner);
      final second = (cloud.stored as Map)['revision'];
      expect(second, isNot(first));
      expect(cloud.writes, 2);
    });
  });

  group('every section reaches the server on its own', () {
    test('each write announces a change and an automatic upload follows', () async {
      final a = await openPc('A', auto: true);
      // Let the enable-time upload settle first.
      a.sync.wake();
      await until(() => !a.sync.busy && !a.sync.pending, reason: 'initial sync');

      for (final step in _steps(a.h)) {
        final before = await a.digest();
        a.events.clear();
        await step.run();
        final after = await a.digest();
        if (before != after) {
          expect(
            a.events.where((e) => e != LedgerChange.export),
            isNotEmpty,
            reason: '${step.section}: data changed but nothing told the sync',
          );
        }
        a.sync.wake();
        await until(
          () {
            final remote = cloud.stored;
            return !a.sync.busy &&
                remote is Map &&
                remote['digest'] == after;
          },
          reason: '${step.section} to reach the server',
        );
        expect(cloud.rejected, isEmpty, reason: step.section);
      }
      expect(a.sync.status, CloudStatus.synced);
      expect(await a.h.app.queries.integrityProblems(), isEmpty);
    });
  });

  group('two PCs share one server copy', () {
    test('another PC restores everything exactly and keeps working', () async {
      final a = await openPc('A');
      await _runAll(a.h);
      await a.sync.syncNow(a.h.owner);

      final b = await openPc('B');
      await b.h.customer('محلی که باید جایگزین شود');
      await b.sync.fetch(b.h.owner);

      expect(await b.capture(), await a.capture());
      expect(await b.digest(), await a.digest());
      expect(await b.h.app.queries.integrityProblems(), isEmpty);
      expect(await b.h.app.queries.ledgerFingerprint(), await a.h.app.queries.ledgerFingerprint());
      for (final table in LedgerSnapshot.tables.keys.where((t) => t != 'sqlite_sequence')) {
        expect(await b.h.count(table), await a.h.count(table), reason: table);
      }
      // Restoring twice is harmless and adds nothing.
      await b.sync.fetch(b.h.owner);
      expect(await b.digest(), await a.digest());
      expect(await b.h.count('transactions'), await a.h.count('transactions'));
      expect(cloud.writes, 1, reason: 'restoring never writes to the server');
    });

    test('numbers continue without collisions after a restore', () async {
      final a = await openPc('A');
      await _runAll(a.h);
      await a.sync.syncNow(a.h.owner);
      final b = await openPc('B');
      await b.sync.fetch(b.h.owner);

      final k = (await b.h.app.customers.create(const CustomerInput(name: 'جدید'), b.h.owner)).id;
      // Real forms use random keys; the harness counter would repeat A's keys.
      final tx = await b.h.app.posting.post(
        ReceiptCommand(
          idempotencyKey: PostingService.newIdempotencyKey(),
          effectiveDate: Harness.d('2026-10-10'),
          customerId: k,
          drawerId: 1,
          currency: 'AFN',
          amountMinor: afn(5),
        ),
        b.h.owner,
      );
      final rows = await b.h.app.db.query('transactions', columns: ['id', 'reference_no', 'document_no', 'uuid']);
      for (final column in ['id', 'reference_no', 'uuid']) {
        final values = rows.map((r) => r[column]).toList();
        expect(values.toSet().length, values.length, reason: 'duplicate $column after restore');
      }
      // An edit deliberately keeps the document number of the entry it replaces.
      final documents = rows.map((r) => r['document_no']).toList();
      expect(
        documents.toSet().length,
        documents.length - await b.h.count('transaction_corrections'),
        reason: 'document_no repeats only through edits',
      );
      expect(tx.id, rows.map((r) => r['id'] as int).reduce((x, y) => x > y ? x : y));
      expect(await b.h.app.queries.integrityProblems(), isEmpty);
    });

    test('the other PC edits, this PC is stopped by a conflict and then catches up', () async {
      final a = await openPc('A');
      await a.h.customer('پایه');
      await a.sync.syncNow(a.h.owner);
      final b = await openPc('B');
      await b.sync.fetch(b.h.owner);

      await b.h.customer('از B');
      await b.sync.syncNow(b.h.owner);
      final serverDigest = (cloud.stored as Map)['digest'];

      await a.h.customer('از A');
      await expectLater(a.sync.syncNow(a.h.owner), throwsA(isA<FirebaseFailure>()));
      expect(a.sync.status, CloudStatus.conflict);
      expect((cloud.stored as Map)['digest'], serverDigest, reason: 'conflict must not overwrite');

      // A keeps its own copy on purpose.
      await a.sync.syncNow(a.h.owner, keepLocal: true);
      expect((cloud.stored as Map)['digest'], await a.digest());
      expect(a.sync.status, CloudStatus.synced);

      // B now sees A's newer copy as a conflict and restores it.
      await b.h.customer('دوباره از B');
      await expectLater(b.sync.syncNow(b.h.owner), throwsA(isA<FirebaseFailure>()));
      await b.sync.fetch(b.h.owner);
      expect(await b.digest(), await a.digest());
    });

    test('staff users unknown on this PC are restored as disabled placeholders', () async {
      final a = await openPc('A');
      final cashier = (await a.h.app.users.roles()).firstWhere((r) => r.code == 'cashier').id;
      final staffId = await a.h.app.users.createUser(
        UserInput(username: 'teller', displayName: 'صندوقدار', roleId: cashier),
        password: 'teller-pass-1',
        actor: a.h.owner,
      );
      final teller = await a.h.app.security.actorFor(staffId);
      final customer = await a.h.customer('مشتری');
      await a.h.app.posting.post(
        OpeningCashCommand(
          idempotencyKey: a.h.key(),
          effectiveDate: Harness.d('2026-10-01'),
          drawerId: 1,
          currency: 'AFN',
          amountMinor: afn(1000),
        ),
        a.h.owner,
      );
      await a.h.app.posting.post(
        ReceiptCommand(
          idempotencyKey: a.h.key(),
          effectiveDate: Harness.d('2026-10-02'),
          customerId: customer.id,
          drawerId: 1,
          currency: 'AFN',
          amountMinor: afn(10),
        ),
        teller,
      );
      await a.sync.syncNow(a.h.owner);

      final b = await openPc('B');
      await b.sync.fetch(b.h.owner);
      expect(await b.digest(), await a.digest());

      final users = await b.h.app.db.query('users', where: 'username = ?', whereArgs: ['teller']);
      expect(users, hasLength(1));
      expect(users.single['is_active'], 0, reason: 'a placeholder can never sign in');
      expect(users.single['password_hash'], isNull);
      await expectLater(
        b.h.app.security.login('teller', 'teller-pass-1'),
        throwsA(anything),
      );
      expect(await b.h.app.security.hasStaffAccount('teller'), isFalse);
    });
  });

  group('server problems never damage local data', () {
    test('a tampered server copy is refused and local data is untouched', () async {
      final a = await openPc('A');
      await a.h.customer('درست');
      await a.sync.syncNow(a.h.owner);
      final b = await openPc('B');
      await b.h.customer('محلی');
      final before = await b.digest();

      final envelope = cloud.stored as Map;
      final customers = envelope['customers'] as List;
      final first = Map<String, Object?>.from(customers[1] as Map);
      first['injected'] = 1;
      customers[1] = first;
      await expectLater(b.sync.fetch(b.h.owner), throwsA(isA<FirebaseFailure>()));
      expect(await b.digest(), before);
      expect(b.sync.status, CloudStatus.failed);
    });

    test('an incompatible or incomplete server copy is refused', () async {
      final a = await openPc('A');
      await a.h.customer('درست');
      await a.sync.syncNow(a.h.owner);
      final b = await openPc('B');
      await b.h.customer('محلی');
      final before = await b.digest();

      for (final damage in <void Function(Map)>[
        (m) => m['format'] = 99,
        (m) => m['schema'] = 999,
        (m) => m['customers'] = 'not-a-list',
        (m) {
          // Drop a required row field so digest fails after decode.
          final rows = m['customers'] as List;
          final row = Map<String, Object?>.from(rows[1] as Map)..remove('code');
          rows[1] = row;
        },
      ]) {
        final copy = jsonDecode(jsonEncode(cloud.stored)) as Map;
        damage(copy);
        final probe = _Rtdb(cloud.config)..stored = copy;
        final c = await openPcWith('C', probe);
        await expectLater(c.sync.fetch(c.h.owner), throwsA(isA<FirebaseFailure>()));
      }
      expect(await b.digest(), before);
    });

    test('a server that rejects the write leaves the PC pending, not lost', () async {
      final a = await openPc('A');
      await a.h.customer('مهم');
      cloud.version = 0;
      final rejecting = _RejectingSession(cloud);
      final sync = FirebaseSync(
        a.h.app,
        _Prefs()
          ..values['firebase.config'] = [
            cloud.config.database.origin,
            cloud.config.apiKey,
          ],
        remoteFactory: (_) => rejecting,
      );
      addTearDown(sync.dispose);
      await sync.signIn('owner@example.com', 'secret');
      await expectLater(sync.syncNow(a.h.owner), throwsA(isA<FirebaseFailure>()));
      expect(sync.status, CloudStatus.failed);
      expect(sync.pending, isTrue);
      expect(cloud.stored, isNull);
      rejecting.reject = false;
      await sync.syncNow(a.h.owner);
      expect(sync.status, CloudStatus.synced);
      expect(cloud.stored, isNotNull);
    });

    test('clearing the server removes the copy and the next sync sends a complete new one', () async {
      final a = await openPc('A');
      await _runAll(a.h);
      await a.sync.syncNow(a.h.owner);
      final revision = (cloud.stored as Map)['revision'];

      await a.sync.clearServer(a.h.owner);
      expect(cloud.stored, isNull);
      expect(await a.h.count('customers'), greaterThan(1), reason: 'local data stays');

      await a.sync.syncNow(a.h.owner);
      final fresh = cloud.stored as Map;
      expect(fresh['revision'], isNot(revision));
      expect(
        LedgerSnapshot.digest(LedgerSnapshot.decode(fresh)),
        await a.digest(),
      );
    });
  });

  group('Excel and backup replacements reach the server', () {
    test('import from Excel and the next sync leave server equal to local', () async {
      final a = await openPc('A', auto: true);
      await _runAll(a.h);
      a.sync.wake();
      await until(() => !a.sync.busy && !a.sync.pending, reason: 'first sync');

      final file = '${a.h.dir.path}${Platform.pathSeparator}export.xlsx';
      await a.h.app.transfer.exportTo(file, a.h.owner);
      await a.h.customer('بعد از خروجی');
      a.sync.wake();
      await until(() => !a.sync.busy && !a.sync.pending, reason: 'second sync');

      await a.h.app.transfer.importFrom(file, a.h.owner);
      a.sync.wake();
      final expected = await a.digest();
      await until(
        () => !a.sync.busy && (cloud.stored as Map)['digest'] == expected,
        reason: 'import to be published',
      );
      expect(await a.h.app.queries.integrityProblems(), isEmpty);
    });
  });
}

List<String> rtdbProblemsOf(Object? root) => _Rtdb.rtdbProblems(root);

Future<_Pc> openPcWith(String name, _Rtdb rtdb) async {
  final pc = await _Pc.open(name, rtdb);
  addTearDown(pc.dispose);
  return pc;
}

/// Session whose server refuses writes until [reject] is turned off.
final class _RejectingSession implements FirebaseRemote {
  _RejectingSession(this.cloud);

  final _Rtdb cloud;
  bool reject = true;

  @override
  FirebaseConfig get config => cloud.config;

  @override
  String? uid;

  @override
  Future<String> signIn(String email, String password) async {
    uid = 'hadid-owner';
    return email;
  }

  @override
  Future<bool> isEmailVerified() async => true;

  @override
  Future<({Object? value, String etag})> read() => cloud.read();

  @override
  Future<void> write(Object? data, String etag) {
    if (reject) {
      throw const FirebaseFailure('درخواست Firebase ناموفق بود (HTTP 400).', status: 400);
    }
    return cloud.write(data, etag);
  }
}
