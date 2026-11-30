import 'package:flutter_test/flutter_test.dart';
import 'package:hadid_exchange/application/customer_service.dart';
import 'package:hadid_exchange/application/security_service.dart';
import 'package:hadid_exchange/application/user_management_service.dart';
import 'package:hadid_exchange/domain/errors/domain_errors.dart';
import 'package:hadid_exchange/domain/money/decimal.dart';
import 'package:hadid_exchange/domain/security/permissions.dart';
import 'package:hadid_exchange/domain/transactions/financial_command.dart';

import '../support/harness.dart';

/// QA layer 5 - authorisation and authentication.
///
/// For every sensitive service call two actors are used:
///   * "all but X": holds every permission except the one the call needs,
///     so the call MUST be denied and MUST leave the ledger untouched;
///   * "only X": holds just that permission, so the call must NOT be denied.
void main() {
  late Harness h;
  late int cust;
  late int target; // an existing receipt that can be reversed / deleted / corrected

  setUp(() async {
    h = await Harness.create();
    await h.openingCash('USD', usd(10000));
    await h.openingCash('AFN', afn(1000000));
    cust = (await h.customer('مشتری آزمایشی')).id;
    target = (await h.receipt(cust, 'USD', usd(10))).id;
  });
  tearDown(() => h.dispose());

  Actor allBut(String p) => Actor(
        userId: 1,
        displayName: 'all-but-$p',
        permissions: Permissions.all.keys.where((k) => k != p).toSet(),
      );
  Actor only(String p) => Actor(userId: 1, displayName: 'only-$p', permissions: {p});

  Future<int> ledgerSize() async => (await h.count('journal_lines')) * 1000 + await h.count('transactions');

  /// name -> (needed permission, call). `correct` also needs the post
  /// permission for its replacement, so it only takes part in the "denied" half.
  final ops = <String, (String, Future<Object?> Function(Actor a))>{
    'receipt': (
      Permissions.transactionsPost,
      (a) => h.app.posting.post(
            ReceiptCommand(
                idempotencyKey: h.key(),
                effectiveDate: Harness.d('2026-10-06'),
                customerId: cust,
                drawerId: 1,
                currency: 'USD',
                amountMinor: usd(1)),
            a)
    ),
    'payment': (
      Permissions.transactionsPost,
      (a) => h.app.posting.post(
            PaymentCommand(
                idempotencyKey: h.key(),
                effectiveDate: Harness.d('2026-10-06'),
                customerId: cust,
                drawerId: 1,
                currency: 'USD',
                amountMinor: usd(1)),
            a)
    ),
    'exchange': (
      Permissions.transactionsPost,
      (a) async => h.app.posting.post(
            ExchangeCommand(
                idempotencyKey: h.key(),
                effectiveDate: Harness.d('2026-10-06'),
                direction: ExchangeDirection.buy,
                customerId: await h.walkInId(),
                drawerId: 1,
                baseCurrency: 'USD',
                quoteCurrency: 'AFN',
                baseAmountMinor: usd(10),
                rate: Decimal.parse('70')),
            a)
    ),
    'expense': (
      Permissions.transactionsPost,
      (a) => h.app.posting.post(
            ExpenseCommand(
                idempotencyKey: h.key(),
                effectiveDate: Harness.d('2026-10-06'),
                description: 'چای',
                drawerId: 1,
                currency: 'AFN',
                amountMinor: afn(5)),
            a)
    ),
    'cashAdjustment': (
      Permissions.adjustmentsPost,
      (a) => h.app.posting.post(
            CashAdjustmentCommand(
                idempotencyKey: h.key(),
                effectiveDate: Harness.d('2026-10-06'),
                drawerId: 1,
                currency: 'AFN',
                signedMinor: afn(1),
                reason: 'اضافه'),
            a)
    ),
    'customerAdjustment': (
      Permissions.adjustmentsPost,
      (a) => h.app.posting.post(
            CustomerAdjustmentCommand(
                idempotencyKey: h.key(),
                effectiveDate: Harness.d('2026-10-06'),
                customerId: cust,
                currency: 'AFN',
                signedMinor: afn(1),
                reason: 'اصلاح'),
            a)
    ),
    'openingCash': (
      Permissions.openingBalancesPost,
      (a) => h.app.posting.post(
            OpeningCashCommand(
                idempotencyKey: h.key(),
                effectiveDate: Harness.d('2026-10-06'),
                drawerId: 1,
                currency: 'EUR',
                amountMinor: 100),
            a)
    ),
    'openingCustomer': (
      Permissions.openingBalancesPost,
      (a) => h.app.posting.post(
            OpeningCustomerCommand(
                idempotencyKey: h.key(),
                effectiveDate: Harness.d('2026-10-06'),
                customerId: cust,
                currency: 'AFN',
                signedMinor: afn(5),
                drawerId: 1),
            a)
    ),
    'reverse': (
      Permissions.transactionsReverse,
      (a) => h.app.posting.reverse(
          transactionId: target, reason: 'x', actor: a, idempotencyKey: h.key())
    ),
    'delete': (
      Permissions.transactionsReverse,
      (a) => h.app.posting.delete(
          transactionId: target, reason: 'x', actor: a, idempotencyKey: h.key())
    ),
    'rate': (
      Permissions.ratesManage,
      (a) => h.app.rates.setRate(
          base: 'USD',
          quote: 'AFN',
          buyRate: Decimal.parse('70'),
          sellRate: Decimal.parse('71'),
          actor: a)
    ),
    'customer.create': (
      Permissions.customersManage,
      (a) => h.app.customers.create(CustomerInput(name: 'جدید'), a)
    ),
    'customer.update': (
      Permissions.customersManage,
      (a) => h.app.customers.update(cust, CustomerInput(name: 'تغییر'), a)
    ),
    'customer.setActive': (
      Permissions.customersManage,
      (a) => h.app.customers.setActive(cust, false, a)
    ),
    'recon.saveCount': (
      Permissions.reconciliationPerform,
      (a) => h.app.reconciliation.saveCount(
          drawerId: 1,
          currency: 'AFN',
          date: Harness.d('2026-10-06'),
          countedMinor: afn(1000000), // equals the expected cash: no adjustment needed
          actor: a)
    ),
    'catalog.putSetting': (
      Permissions.settingsManage,
      (a) => h.app.catalog.putSetting('qa.key', 'v', a)
    ),
    'catalog.updateDrawer': (
      Permissions.settingsManage,
      (a) => h.app.catalog.updateDrawer(1, name: 'صندوق', isActive: true, actor: a)
    ),
  };

  group('every sensitive operation is denied without its permission', () {
    for (final e in ops.entries) {
      test(e.key, () async {
        final (need, call) = e.value;
        final before = await ledgerSize();
        await expectLater(
          call(allBut(need)),
          throwsA(isA<AuthorizationError>().having((x) => x.code, 'code', 'auth.denied')),
          reason: '${e.key} must require $need',
        );
        expect(await ledgerSize(), before, reason: 'a denied ${e.key} must not write to the ledger');
      });
    }
  });

  group('the single required permission is enough (no hidden extra requirement)', () {
    for (final e in ops.entries) {
      test(e.key, () async {
        final (need, call) = e.value;
        try {
          await call(only(need));
        } on AuthorizationError catch (x) {
          fail('${e.key} should be allowed with only $need but was denied: ${x.code}');
        } on DomainError {
          // Any other business rejection is fine; only authorisation matters here.
        }
      });
    }
  });

  test('correct() needs the reverse permission and the post permission', () async {
    final replacement = ReceiptCommand(
        idempotencyKey: h.key(),
        effectiveDate: Harness.d('2026-10-06'),
        customerId: cust,
        drawerId: 1,
        currency: 'USD',
        amountMinor: usd(11));
    final before = await ledgerSize();
    await expectLater(
        h.app.posting.correct(transactionId: target, replacement: replacement, reason: 'x', actor: allBut(Permissions.transactionsReverse)),
        throwsA(isA<AuthorizationError>()));
    await expectLater(
        h.app.posting.correct(transactionId: target, replacement: replacement, reason: 'x', actor: allBut(Permissions.transactionsPost)),
        throwsA(isA<AuthorizationError>()));
    expect(await ledgerSize(), before);
  });

  test('a zero-permission actor can do nothing at all', () async {
    const nobody = Actor(userId: 1, displayName: 'nobody', permissions: {});
    for (final e in ops.entries) {
      final before = await ledgerSize();
      await expectLater(e.value.$2(nobody), throwsA(isA<AuthorizationError>()), reason: e.key);
      expect(await ledgerSize(), before, reason: e.key);
    }
  });

  test('user management requires users.manage', () async {
    final roles = await h.app.users.roles();
    final cashier = roles.firstWhere((r) => r.code == 'cashier').id;
    await expectLater(
      h.app.users.createUser(UserInput(username: 'evil', displayName: 'x', roleId: cashier),
          password: 'pass-1234', actor: allBut(Permissions.usersManage)),
      throwsA(isA<AuthorizationError>()),
    );
  });

  group('seeded roles grant exactly their documented powers (via real login)', () {
    Future<Actor> loginAs(String role) async {
      final roleId = (await h.app.users.roles()).firstWhere((r) => r.code == role).id;
      await h.app.users.createUser(
        UserInput(username: 'u_$role', displayName: role, roleId: roleId),
        password: 'pass-$role-1',
        actor: h.owner,
      );
      return h.app.security.login('u_$role', 'pass-$role-1');
    }

    test('auditor: read-only, cannot post or reverse', () async {
      final a = await loginAs('auditor');
      await expectLater(ops['receipt']!.$2(a), throwsA(isA<AuthorizationError>()));
      await expectLater(ops['reverse']!.$2(a), throwsA(isA<AuthorizationError>()));
      await expectLater(ops['rate']!.$2(a), throwsA(isA<AuthorizationError>()));
      expect(a.can(Permissions.auditView), isTrue);
    });

    test('cashier: can post and create customers, cannot reverse / adjust / change rates / open balances', () async {
      final a = await loginAs('cashier');
      await ops['receipt']!.$2(a);
      await ops['customer.create']!.$2(a);
      for (final name in ['reverse', 'delete', 'cashAdjustment', 'customerAdjustment', 'openingCash', 'rate', 'catalog.putSetting']) {
        await expectLater(ops[name]!.$2(a), throwsA(isA<AuthorizationError>()), reason: name);
      }
    });

    test('accountant: can reverse, adjust and set rates, cannot reopen days, change settings or manage users', () async {
      final a = await loginAs('accountant');
      await ops['reverse']!.$2(a);
      await ops['cashAdjustment']!.$2(a);
      await ops['rate']!.$2(a);
      await expectLater(ops['catalog.putSetting']!.$2(a), throwsA(isA<AuthorizationError>()));
      expect(a.can(Permissions.reconciliationReopen), isFalse);
      expect(a.can(Permissions.usersManage), isFalse);
      expect(a.can(Permissions.backupRestore), isFalse);
    });
  });


  group('daily count with a cash difference (role interplay)', () {
    Future<Actor> cashierLogin() async {
      final roleId = (await h.app.users.roles()).firstWhere((r) => r.code == 'cashier').id;
      await h.app.users.createUser(
        UserInput(username: 'u_cashier', displayName: 'cashier', roleId: roleId),
        password: 'pass-cashier-1',
        actor: h.owner,
      );
      return h.app.security.login('u_cashier', 'pass-cashier-1');
    }

    test('cashier can save and close a count that matches the expected cash', () async {
      final c = await cashierLogin();
      final rec = await h.app.reconciliation.saveCount(
          drawerId: 1, currency: 'AFN', date: Harness.d('2026-10-06'), countedMinor: afn(1000000), actor: c);
      expect(rec.differenceMinor, 0);
      await h.app.reconciliation.close(rec.id, c);
    });

    test('KNOWN ISSUE: cashier counting a DIFFERENT amount is denied (adjustments.post) after the count was already saved', () async {
      final c = await cashierLogin();
      Object? error;
      try {
        await h.app.reconciliation.saveCount(
            drawerId: 1, currency: 'AFN', date: Harness.d('2026-10-06'), countedMinor: afn(999990), actor: c);
      } on AuthorizationError catch (e) {
        error = e;
      }
      // Characterises today's behaviour so a future fix is a conscious change.
      expect(error, isA<AuthorizationError>(), reason: 'cashier cannot post the difference');
      final rows = await h.app.db.query('reconciliation_records');
      expect(rows, hasLength(1), reason: 'the count itself WAS persisted before the error');
      expect(rows.first['difference_minor'], -afn(10));
      expect(rows.first['adjustment_transaction_id'], isNull, reason: 'but no adjustment exists, so the day can never close for a cashier');
    });
  });
  group('login and lockout', () {
    late int userId;
    const pw = 'Correct-Pass-1';

    setUp(() async {
      final role = (await h.app.users.roles()).firstWhere((r) => r.code == 'cashier').id;
      userId = await h.app.users.createUser(
        UserInput(username: 'sara', displayName: 'سارا', roleId: role),
        password: pw,
        actor: h.owner,
      );
    });

    Future<String> codeOf(Future<Object?> f) async {
      try {
        await f;
      } on AuthorizationError catch (e) {
        return e.code;
      }
      return 'OK';
    }

    test('right password signs in; wrong password and unknown user give the SAME message (no user enumeration)', () async {
      expect(await codeOf(h.app.security.login('sara', pw)), 'OK');
      Object? wrong;
      Object? unknown;
      try {
        await h.app.security.login('sara', 'nope');
      } on AuthorizationError catch (e) {
        wrong = e;
      }
      try {
        await h.app.security.login('ghost', 'nope');
      } on AuthorizationError catch (e) {
        unknown = e;
      }
      expect((wrong as AuthorizationError).code, 'auth.invalid');
      expect((unknown as AuthorizationError).code, 'auth.invalid');
      expect(wrong.message, unknown.message);
    });

    test('5 wrong passwords lock the account, even for the right password', () async {
      for (var i = 0; i < SecurityService.maxFailedAttempts; i++) {
        expect(await codeOf(h.app.security.login('sara', 'bad-$i')), 'auth.invalid');
      }
      expect(await codeOf(h.app.security.login('sara', pw)), 'auth.locked');
      // A different user is unaffected.
      expect(await codeOf(h.app.security.login('ghost', pw)), 'auth.invalid');
    });

    test('4 failures then a success resets the counter (no lock afterwards)', () async {
      for (var i = 0; i < SecurityService.maxFailedAttempts - 1; i++) {
        await codeOf(h.app.security.login('sara', 'bad'));
      }
      expect(await codeOf(h.app.security.login('sara', pw)), 'OK');
      for (var i = 0; i < SecurityService.maxFailedAttempts - 1; i++) {
        await codeOf(h.app.security.login('sara', 'bad'));
      }
      expect(await codeOf(h.app.security.login('sara', pw)), 'OK');
    });

    test('the lock expires', () async {
      for (var i = 0; i < SecurityService.maxFailedAttempts; i++) {
        await codeOf(h.app.security.login('sara', 'bad'));
      }
      expect(await codeOf(h.app.security.login('sara', pw)), 'auth.locked');
      await h.app.db.update(
        'users',
        {'locked_until': DateTime.now().toUtc().subtract(const Duration(seconds: 1)).toIso8601String()},
        where: 'id = ?',
        whereArgs: [userId],
      );
      expect(await codeOf(h.app.security.login('sara', pw)), 'OK');
    });

    test('a deactivated user cannot sign in', () async {
      await h.app.users.setActive(userId, false, h.owner);
      expect(await codeOf(h.app.security.login('sara', pw)), 'auth.invalid');
    });

    test('passwords are stored salted+hashed, never in clear text, and differ per user', () async {
      final role = (await h.app.users.roles()).firstWhere((r) => r.code == 'cashier').id;
      await h.app.users.createUser(UserInput(username: 'omid', displayName: 'امید', roleId: role),
          password: pw, actor: h.owner);
      final rows = await h.app.db.query('users', columns: ['username', 'password_hash', 'password_salt'], where: "username IN ('sara','omid')");
      expect(rows, hasLength(2));
      for (final r in rows) {
        expect(r['password_hash'], isNot(pw));
        expect((r['password_hash'] as String).contains(pw), isFalse);
        expect(r['password_salt'], isNotNull);
      }
      expect(rows[0]['password_salt'], isNot(rows[1]['password_salt']), reason: 'same password, different salt');
      expect(rows[0]['password_hash'], isNot(rows[1]['password_hash']));
    });

    test('weak passwords are refused', () async {
      final role = (await h.app.users.roles()).firstWhere((r) => r.code == 'cashier').id;
      for (final weak in ['', '1', '12345']) {
        await expectLater(
          h.app.users.createUser(UserInput(username: 'weak$weak', displayName: 'w', roleId: role),
              password: weak, actor: h.owner),
          throwsA(isA<ValidationError>()),
          reason: 'password "$weak"',
        );
      }
    });

    test('changing your own password needs the current one and invalidates the old one', () async {
      final actor = await h.app.security.login('sara', pw);
      await expectLater(
          h.app.security.changeOwnPassword(actor, current: 'wrong', next: 'New-Pass-123'),
          throwsA(isA<DomainError>()));
      await h.app.security.changeOwnPassword(actor, current: pw, next: 'New-Pass-123');
      expect(await codeOf(h.app.security.login('sara', pw)), 'auth.invalid');
      expect(await codeOf(h.app.security.login('sara', 'New-Pass-123')), 'OK');
    });

    test('failed and successful logins are audited', () async {
      await codeOf(h.app.security.login('sara', 'bad'));
      await codeOf(h.app.security.login('sara', pw));
      final rows = await h.app.db.query('audit_logs', where: "action = 'user.login'", orderBy: 'id');
      expect(rows.length, greaterThanOrEqualTo(2));
      final outcomes = rows.map((r) => r['outcome']).toSet();
      expect(outcomes, contains('success'));
      expect(outcomes.length, 2, reason: 'a failed attempt is recorded differently: $outcomes');
    });

    test('the default owner account (admin) signs in only after credentials are provisioned', () async {
      expect(await codeOf(h.app.security.login('admin', 'Hadid@2026')), isNot('OK'));
      await h.app.security.ensureOwnerCredentials(username: 'admin', password: 'Hadid@2026');
      expect(await codeOf(h.app.security.login('admin', 'Hadid@2026')), 'OK');
      expect(await codeOf(h.app.security.login('admin', 'hadid@2026')), 'auth.invalid', reason: 'case-sensitive password');
      // Provisioning is one-shot: it never overwrites an existing password.
      await h.app.security.ensureOwnerCredentials(username: 'admin', password: 'Other-Pass-9');
      expect(await codeOf(h.app.security.login('admin', 'Other-Pass-9')), 'auth.invalid');
      expect(await codeOf(h.app.security.login('admin', 'Hadid@2026')), 'OK');
    });

    test('INFO: username case handling', () async {
      final r = await codeOf(h.app.security.login('SARA', pw));
      // ignore: avoid_print
      print('QA-INFO login("SARA") for user created as "sara" -> $r');
    });
  });
}
