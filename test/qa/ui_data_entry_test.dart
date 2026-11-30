import 'package:easy_localization/easy_localization.dart' hide TextDirection;
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:hadid_exchange/application/firebase_sync.dart';
import 'package:hadid_exchange/application/security_service.dart';
import 'package:hadid_exchange/core/constants/app_routes.dart';
import 'package:hadid_exchange/core/routing/app_router.dart';
import 'package:hadid_exchange/core/snackbar/snackbar_viewmodel.dart';
import 'package:hadid_exchange/core/widgets/gf_dropdown.dart';
import 'package:hadid_exchange/core/widgets/gf_snackbar.dart';
import 'package:hadid_exchange/core/widgets/gf_text_field.dart';
import 'package:hadid_exchange/core/widgets/gf_toast.dart';
import 'package:hadid_exchange/domain/money/decimal.dart';
import 'package:hadid_exchange/domain/transactions/financial_command.dart';
import 'package:hadid_exchange/presentation/format/money_format.dart';
import 'package:hadid_exchange/presentation/providers/app_lock_provider.dart';
import 'package:hadid_exchange/presentation/providers/app_settings_provider.dart';
import 'package:hadid_exchange/presentation/session/app_session.dart';
import 'package:persian_datetime_picker/persian_datetime_picker.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../support/harness.dart';
import '../support/oracle.dart';

/// QA layer 6 - data entry through the real screens.
///
/// A human-style script: type into the real form fields, tap the real buttons,
/// confirm the real dialogs, then read the database and compare with numbers
/// worked out by hand / by the independent oracle.
///
/// Opening state (today): cash AFN 100,000 and USD 2,000; customer "کریم" with a
/// USD 100 receipt; one walk-in "buy 50 USD @ 70" => cash AFN 96,500, USD 2,150.
void main() {
  late Harness h;
  late AppSession session;
  late SharedPreferences prefs;
  late int karim;

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    prefs = await SharedPreferences.getInstance();
    EasyLocalization.logger.enableBuildModes = const [];
    await EasyLocalization.ensureInitialized();
    h = await Harness.create(clock: DateTime.now);
    final t = DateTime.now();
    final today = '${t.year.toString().padLeft(4, '0')}-${t.month.toString().padLeft(2, '0')}-${t.day.toString().padLeft(2, '0')}';
    await h.openingCash('AFN', afn(100000), date: today);
    await h.openingCash('USD', usd(2000), date: today);
    karim = (await h.customer('کریم')).id;
    await h.receipt(karim, 'USD', usd(100), date: today);
    await h.exchange(
        direction: ExchangeDirection.buy, base: 'USD', quote: 'AFN', baseMinor: usd(50), rate: '70', date: today);
    await h.app.rates.setRate(
        base: 'USD', quote: 'AFN', buyRate: Decimal.parse('70'), sellRate: Decimal.parse('71'), actor: h.owner);
    session = await AppSession.start(h.app, SecurityService.ownerUserId);
  });

  tearDown(() async {
    session.dispose();
    await h.dispose();
  });

  Future<void> settle(WidgetTester tester) async {
    for (var i = 0; i < 12; i++) {
      await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 120)));
      await tester.pump(const Duration(milliseconds: 100));
    }
  }

  Finder textField(String label) => find.descendant(
        of: find.byWidgetPredicate((w) => w is GfTextField && w.label == label),
        matching: find.byType(TextField),
      );
  Finder amountField() => find.descendant(
        of: find.byWidgetPredicate(
            (w) => w is GfTextField && (w.label ?? '').startsWith('مبلغ') && !(w.label ?? '').contains('محاسبه')),
        matching: find.byType(TextField),
      );

  testWidgets('typing real data into the real screens produces the right ledger', (tester) async {
    tester.view.physicalSize = const Size(1600, 1100);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    final GoRouter router = createAppRouter();
    await tester.pumpWidget(
      EasyLocalization(
        supportedLocales: const [Locale('fa')],
        startLocale: const Locale('fa'),
        fallbackLocale: const Locale('fa'),
        path: 'assets/lang',
        saveLocale: false,
        child: MultiProvider(
          providers: [
            ChangeNotifierProvider(create: (_) => AppSettingsProvider(prefs)),
            ChangeNotifierProvider(create: (_) => AppLockProvider(prefs)),
            ChangeNotifierProvider(create: (_) => FirebaseSync(h.app, prefs)),
            ChangeNotifierProvider.value(value: session),
            ChangeNotifierProvider(create: (_) {
              final vm = SnackbarViewModel();
              GfToast.bind(vm);
              return vm;
            }),
          ],
          child: Builder(
            builder: (context) => MaterialApp.router(
              routerConfig: router,
              locale: context.locale,
              supportedLocales: context.supportedLocales,
              localizationsDelegates: [
                DariMaterialLocalizations.delegate,
                DariCupertinoLocalizations.delegate,
                ...context.localizationDelegates,
              ],
              builder: (context, child) => GfSnackbarHost(child: child!),
            ),
          ),
        ),
      ),
    );
    await settle(tester);

    Future<T> db<T>(Future<T> Function() f) async => (await tester.runAsync(f))!;
    Future<Map<String, int>> cash() => db(() => h.app.queries.cashBalances(drawerId: 1));
    Future<int> txCount() => db(() => h.count('transactions'));
    Future<void> go(String route) async {
      router.go(route);
      await settle(tester);
    }

    /// Closes anything still open (dialogs, pickers) so sections stay independent.
    Future<void> cleanUp() async {
      for (var i = 0; i < 4; i++) {
        final nav = tester.element(find.byType(Scaffold).first);
        if (!Navigator.of(nav, rootNavigator: true).canPop()) break;
        Navigator.of(nav, rootNavigator: true).pop();
        await settle(tester);
      }
    }

    final failures = <String>[];
    var passed = 0;
    Future<void> section(String name, Future<void> Function() body) async {
      try {
        await body();
        final ex = tester.takeException();
        if (ex != null) throw ex;
        passed++;
        // ignore: avoid_print
        print('  PASS  $name');
      } catch (e) {
        failures.add('$name -> $e');
        // ignore: avoid_print
        print('  FAIL  $name -> $e');
        tester.takeException();
        try {
          await cleanUp();
        } catch (_) {}
      }
    }


    /// Presses a register button. Toasts from the previous action sit exactly on
    /// top of that button for ~4-6 s (see report), so wait for them to expire first.
    Future<void> tapSubmit(String label) async {
      await tester.pump(const Duration(seconds: 7));
      await tester.pump();
      await tester.tap(find.text(label));
      await settle(tester);
    }
    Future<void> confirmFinal() async {
      expect(find.text('ثبت نهایی'), findsOneWidget, reason: 'confirmation dialog must appear');
      await tester.tap(find.text('ثبت نهایی'));
      await settle(tester);
    }

    // ------------------------------------------------------------------ exchange
    await go(AppRoutes.exchange);

    await section('exchange: opening balances are what the script assumes', () async {
      final c = await cash();
      expect(c['AFN'], afn(96500));
      expect(c['USD'], usd(2150));
    });

    await section('exchange: BUY 100 USD @ board rate 70 (walk-in) -> AFN -7,000 / USD +100', () async {
      expect(find.text('ثبت خرید'), findsOneWidget);
      await tester.enterText(amountField(), '100');
      await settle(tester);
      // The auto-calculated field shows 100 x 70 = 7,000 AFN before anything is saved.
      final afnCur = session.currency('AFN');
      expect(find.text(MoneyFormat.amount(afn(7000), afnCur)), findsWidgets, reason: 'live result 7,000');
      final before = await txCount();
      await tapSubmit('ثبت خرید');
      await settle(tester);
      await confirmFinal();
      expect(await txCount(), before + 1);
      final c = await cash();
      expect(c['AFN'], afn(96500 - 7000));
      expect(c['USD'], usd(2150 + 100));
      final row = (await db(() => h.app.db.query('transactions', orderBy: 'id DESC', limit: 1))).first;
      expect(row['type'], 'buy');
      expect(row['source_currency'], 'USD');
      expect(row['source_amount_minor'], usd(100));
      expect(row['dest_currency'], 'AFN');
      expect(row['dest_amount_minor'], afn(7000));
      // The form is cleared for the next entry.
      expect(tester.widget<TextField>(amountField()).controller!.text, isEmpty);
    });

    await section('exchange: SELL 10 USD @ board sell rate 71 -> USD -10 / AFN +710', () async {
      await tester.tap(find.text('فروش ارز'));
      await settle(tester);
      expect(tester.widget<TextField>(textField('نرخ')).controller!.text, '71', reason: 'sell board rate pre-filled');
      await tester.enterText(amountField(), '10');
      await settle(tester);
      final before = await cash();
      await tapSubmit('ثبت فروش');
      await settle(tester);
      await confirmFinal();
      final after = await cash();
      expect(after['USD']! - before['USD']!, -usd(10));
      expect(after['AFN']! - before['AFN']!, afn(710));
    });

    await section('exchange: a hand-typed rate with decimals is applied exactly (3 USD @ 70.5 -> 211.50 AFN)', () async {
      await tester.enterText(amountField(), '3');
      await tester.enterText(textField('نرخ'), '70.5');
      await settle(tester);
      final expectedMinor = oracleConvertText(usd(3), session.currency('USD')!, session.currency('AFN')!, '70.5').toInt();
      expect(expectedMinor, 21150);
      expect(find.text(MoneyFormat.amount(expectedMinor, session.currency('AFN'))), findsWidgets);
      final before = await cash();
      await tapSubmit('ثبت فروش');
      await settle(tester);
      await confirmFinal();
      final after = await cash();
      expect(after['AFN']! - before['AFN']!, 21150);
      expect(after['USD']! - before['USD']!, -usd(3));
    });

    await section('exchange: empty form is refused and nothing is written', () async {
      await tester.enterText(amountField(), '');
      await settle(tester);
      final before = await txCount();
      await tapSubmit('ثبت فروش');
      await settle(tester);
      expect(find.text('ثبت نهایی'), findsNothing, reason: 'no confirmation for an incomplete form');
      expect(await txCount(), before);
    });

    await section('exchange: selling more USD than the cashbox holds is flagged and rejected', () async {
      await tester.enterText(amountField(), '1000000');
      await settle(tester);
      expect(find.text('موجودی صندوق کافی نیست.'), findsOneWidget);
      final before = await txCount();
      final cashBefore = await cash();
      await tapSubmit('ثبت فروش');
      await settle(tester);
      if (find.text('ثبت نهایی').evaluate().isNotEmpty) {
        await confirmFinal();
      }
      expect(await txCount(), before, reason: 'overdraft must not post');
      expect(await cash(), cashBefore);
      await cleanUp();
    });

    await section('exchange: a rate with more than 6 decimals is refused', () async {
      await tester.enterText(amountField(), '5');
      await tester.enterText(textField('نرخ'), '70.1234567');
      await settle(tester);
      final before = await txCount();
      await tapSubmit('ثبت فروش');
      await settle(tester);
      expect(find.text('ثبت نهایی'), findsNothing);
      expect(await txCount(), before);
    });

    await section('exchange: zero amount is refused', () async {
      await tester.enterText(amountField(), '0');
      await tester.enterText(textField('نرخ'), '70');
      await settle(tester);
      final before = await txCount();
      await tapSubmit('ثبت فروش');
      await settle(tester);
      expect(find.text('ثبت نهایی'), findsNothing);
      expect(await txCount(), before);
    });

    await section('exchange: cancelling the confirmation writes nothing', () async {
      await tester.enterText(amountField(), '4');
      await tester.enterText(textField('نرخ'), '71');
      await settle(tester);
      final before = await txCount();
      await tapSubmit('ثبت فروش');
      await settle(tester);
      expect(find.text('بازگشت'), findsOneWidget);
      await tester.tap(find.text('بازگشت'));
      await settle(tester);
      expect(await txCount(), before);
    });

    // ------------------------------------------------------------------ cash page
    await go(AppRoutes.cash);

    Future<void> pickKarim() async {
      final picker = find.byWidgetPredicate((w) => w is GfDropdown<dynamic> && w.label == 'مشتری');
      expect(picker, findsOneWidget);
      await tester.tap(picker);
      await settle(tester);
      await tester.tap(find.textContaining('کریم').last);
      await settle(tester);
    }

    await section('cash: RECEIPT 500 AFN from کریم -> cashbox +500, customer position +500', () async {
      await pickKarim();
      await tester.enterText(amountField(), '500');
      await settle(tester);
      final c0 = await cash();
      final before = await txCount();
      await tapSubmit('ثبت رسید');
      await settle(tester);
      await confirmFinal();
      expect(await txCount(), before + 1);
      expect((await cash())['AFN']! - c0['AFN']!, afn(500));
      final bal = await db(() => h.app.queries.customerBalances(karim));
      expect(bal.firstWhere((b) => b.currency == 'AFN').positionMinor, afn(500));
    });

    await section('cash: PAYMENT 200 AFN to کریم -> cashbox -200, customer position 300', () async {
      await tester.tap(find.text('برد').first);
      await settle(tester);
      await tester.enterText(amountField(), '200');
      await settle(tester);
      final c0 = await cash();
      await tapSubmit('ثبت برد');
      await settle(tester);
      await confirmFinal();
      expect((await cash())['AFN']! - c0['AFN']!, -afn(200));
      final bal = await db(() => h.app.queries.customerBalances(karim));
      expect(bal.firstWhere((b) => b.currency == 'AFN').positionMinor, afn(300));
    });

    await section('cash: PAYMENT larger than the cashbox is rejected, nothing changes', () async {
      await tester.enterText(amountField(), '99999999');
      await settle(tester);
      final before = await txCount();
      final c0 = await cash();
      await tapSubmit('ثبت برد');
      await settle(tester);
      if (find.text('ثبت نهایی').evaluate().isNotEmpty) await confirmFinal();
      expect(await txCount(), before);
      expect(await cash(), c0);
      await cleanUp();
    });

    await section('cash: an amount with too many decimals is refused (AFN has 2)', () async {
      await tester.enterText(amountField(), '10.999');
      await settle(tester);
      final before = await txCount();
      await tapSubmit('ثبت برد');
      await settle(tester);
      expect(find.text('ثبت نهایی'), findsNothing);
      expect(await txCount(), before);
    });

    // ------------------------------------------------------------------ customers
    await go(AppRoutes.customers);

    await section('customers: add a customer through the dialog', () async {
      await tester.tap(find.text('افزودن مشتری'));
      await settle(tester);
      await tester.enterText(textField('نام کامل'), 'عبدالله احمدی');
      await tester.enterText(textField('شماره تماس'), '0700123456');
      await tester.tap(find.text('ذخیره'));
      await settle(tester);
      final found = await db(() => h.app.customers.search('عبدالله'));
      expect(found, hasLength(1));
      expect(found.first.phone, '0700123456');
      expect(find.textContaining('عبدالله احمدی'), findsWidgets, reason: 'new customer shows in the table');
    });

    await section('customers: saving with an empty name is refused', () async {
      final before = (await db(() => h.app.customers.search(''))).length;
      await tester.tap(find.text('افزودن مشتری'));
      await settle(tester);
      await tester.tap(find.text('ذخیره'));
      await settle(tester);
      expect((await db(() => h.app.customers.search(''))).length, before);
      await cleanUp();
    });

    // ------------------------------------------------------------------ final cross-check
    await section('ledger stays balanced and consistent after all the UI entries', () async {
      final r = await db(() async {
        final rows = await h.app.db.rawQuery(
            'SELECT currency_code, SUM(debit_minor) d, SUM(credit_minor) c FROM journal_lines GROUP BY currency_code');
        return rows;
      });
      for (final row in r) {
        expect(row['d'], row['c'], reason: 'debits == credits in ${row['currency_code']}');
      }
      final problems = await db(() => h.app.queries.integrityProblems());
      expect(problems, isEmpty, reason: 'integrity check: $problems');
    });

    // ignore: avoid_print
    print('UI data-entry sections: $passed passed, ${failures.length} failed');
    expect(failures, isEmpty, reason: failures.join('\n'));

    await tester.pumpWidget(const SizedBox.shrink());
    await settle(tester);
  });
}
