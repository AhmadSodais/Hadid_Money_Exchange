import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hadid_exchange/application/firebase_sync.dart';
import 'package:hadid_exchange/application/user_management_service.dart';
import 'package:hadid_exchange/core/constants/app_constants.dart';
import 'package:hadid_exchange/core/security/authorized_devices.dart';
import 'package:hadid_exchange/core/security/device_mac_service.dart';
import 'package:hadid_exchange/core/widgets/gf_button.dart';
import 'package:hadid_exchange/core/widgets/gf_text_field.dart';
import 'package:hadid_exchange/domain/errors/domain_errors.dart';
import 'package:hadid_exchange/domain/money/decimal.dart';
import 'package:hadid_exchange/domain/security/permissions.dart';
import 'package:hadid_exchange/infrastructure/sync/firebase_rest.dart';
import 'package:hadid_exchange/infrastructure/sync/ledger_snapshot.dart';
import 'package:hadid_exchange/presentation/pages/login_page.dart';
import 'package:hadid_exchange/presentation/providers/device_authorization_provider.dart';
import 'package:path/path.dart' as p;
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../support/harness.dart';

final class _Cloud {
  _Cloud(this.config);

  final FirebaseConfig config;
  int version = 0;
  Object? snapshot;
  bool offline = false;
  bool emailVerified = true;
  String accountUid = 'hadid-owner';
  Future<void> Function()? beforeRead;
  void Function()? onWrite;

  Future<({Object? value, String etag})> read() async {
    await beforeRead?.call();
    if (offline) throw const FirebaseFailure('Offline', retryable: true);
    return (value: snapshot, etag: '$version');
  }

  Future<void> write(Object? data, String etag) async {
    onWrite?.call();
    if (etag != '$version')
      throw const FirebaseFailure('Conflict', status: 412);
    snapshot = data;
    version++;
  }
}

final class _CloudSession implements FirebaseRemote {
  _CloudSession(this.cloud);

  final _Cloud cloud;

  @override
  FirebaseConfig get config => cloud.config;

  @override
  String? uid;

  @override
  Future<String> signIn(String email, String password) async {
    uid = cloud.accountUid;
    return email;
  }

  @override
  Future<bool> isEmailVerified() async => cloud.emailVerified;

  @override
  Future<({Object? value, String etag})> read() => cloud.read();

  @override
  Future<void> write(Object? data, String etag) => cloud.write(data, etag);
}

final class _FakeMacs extends DeviceMacService {
  _FakeMacs(this.macs);

  final List<String> macs;

  @override
  Future<List<String>> readLocalMacs() async => macs;
}

/// A device check that reports an authorized or an unknown workstation.
DeviceAuthorizationProvider _device({required bool authorized}) =>
    DeviceAuthorizationProvider(
      macService: _FakeMacs(
        authorized ? [AuthorizedDevices.macAddresses.first] : ['00:00:00:00:00:01'],
      ),
    );

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late Harness h;
  late _Cloud cloud;
  late FirebaseSync sync;

  test(
    'online sign-in explains configuration and credential errors without exposing raw responses',
    () {
      FirebaseFailure failure(String code, {int status = 400}) =>
          FirebaseFailure.fromSignInResponse(status, {
            'error': {'message': code},
          });
      final disabled = failure('OPERATION_NOT_ALLOWED');
      expect(disabled.showAtSignIn, isTrue);
      expect(disabled.message, contains('فعال نیست'));
      expect(failure('INVALID_LOGIN_CREDENTIALS').message, contains('نادرست'));
      expect(failure('API_KEY_INVALID').message, contains('کلید API'));
      expect(
        failure('internal diagnostic details').message,
        isNot(contains('diagnostic')),
      );
    },
  );

  test('server link accepts the default root or a single custom folder', () {
    const origin = 'https://hadid-test.firebaseio.com';
    expect(FirebaseConfig.fromServerLink('$origin/', 'test-key').root, 'hadid');
    final custom = FirebaseConfig.fromServerLink(
      '$origin/exchange/',
      'test-key',
    );
    expect(custom.database.origin, origin);
    expect(custom.serverLink, '$origin/exchange');
    for (final link in [
      '$origin/users/store',
      '$origin?auth=value',
      'http://example.org',
    ]) {
      expect(
        () => FirebaseConfig.fromServerLink(link, 'test-key'),
        throwsFormatException,
      );
    }
  });

  setUp(() async {
    h = await Harness.create();
    cloud = _Cloud(
      FirebaseConfig('https://hadid-test.firebaseio.com', 'hadid', 'test-key'),
    );
    SharedPreferences.setMockInitialValues({
      'firebase.config': [
        cloud.config.database.origin,
        cloud.config.root,
        cloud.config.apiKey,
      ],
    });
    sync = FirebaseSync(
      h.app,
      await SharedPreferences.getInstance(),
      remoteFactory: (_) => _CloudSession(cloud),
    );
    await sync.signIn('owner@example.com', 'test-password');
  });

  tearDown(() async {
    sync.dispose();
    await h.dispose();
  });

  testWidgets('login offers email, password, a sign-in button and an offline button', (
    tester,
  ) async {
    await tester.pumpWidget(
      ChangeNotifierProvider.value(
        value: _device(authorized: true),
        child: MaterialApp(
          home: Directionality(
            textDirection: TextDirection.rtl,
            child: LoginPage(firebase: sync, onSignedIn: (_) async {}),
          ),
        ),
      ),
    );
    await tester.pump(const Duration(seconds: 2));
    expect(find.byType(GfTextField), findsNWidgets(2));
    expect(find.text('ایمیل'), findsOneWidget);
    expect(find.text('ورود'), findsOneWidget);
    expect(find.text('ادامه در حالت آفلاین'), findsOneWidget);
    expect(find.text('ایجاد حساب سرور'), findsNothing);
    expect(find.text('تأیید ورود آنلاین'), findsNothing);
    expect(find.textContaining('Firebase'), findsNothing);
    expect(find.text(AppConstants.appName), findsNothing);
    expect(find.text(AppConstants.appNameLatin), findsNothing);

    // Taller, rounder fields than the shared default.
    for (final field in tester.widgetList<GfTextField>(
      find.byType(GfTextField),
    )) {
      expect(field.height, 54);
      expect(field.borderRadius, BorderRadius.circular(16));
    }
    final eye = find.byIcon(Icons.visibility_outlined);
    final password = find.byType(TextField).last;
    expect(tester.getCenter(eye).dy, closeTo(tester.getCenter(password).dy, 1));
    expect(tester.getCenter(eye).dx, lessThan(tester.getCenter(password).dx));
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('a correct email and password enters the app', (tester) async {
    await sync.signOut(h.owner);
    var mainPage = false;
    await tester.pumpWidget(
      ChangeNotifierProvider.value(
        value: _device(authorized: true),
        child: MaterialApp(
          home: StatefulBuilder(
            builder: (context, setPage) => mainPage
                ? const Scaffold(body: Text('Main page'))
                : LoginPage(
                    firebase: sync,
                    onSignedIn: (actor) async {
                      expect(actor.userId, h.owner.userId);
                      setPage(() => mainPage = true);
                    },
                  ),
          ),
        ),
      ),
    );
    await tester.pump(const Duration(seconds: 2));
    final fields = find.byType(TextField);
    await tester.enterText(fields.at(0), 'anyone@example.com');
    await tester.enterText(fields.at(1), 'test-password');
    final submit = find.text('ورود');
    await tester.ensureVisible(submit);
    await tester.tap(submit);
    for (var i = 0; i < 100 && !mainPage; i++) {
      await tester.pump(const Duration(milliseconds: 50));
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 100)),
      );
    }
    await tester.pump();
    expect(find.text('Main page'), findsOneWidget);
    expect(sync.signedIn, isTrue);
    sync.continueOffline();
  });

  test('offline sign-in opens the account that last signed in online', () async {
    await sync.signOut(h.owner);
    expect(sync.canSignInOffline, isTrue);
    final actor = await sync.signInOffline();
    expect(actor.userId, h.owner.userId);
    // Cloud sync stays off until the next online sign-in.
    expect(sync.signedIn, isFalse);
  });

  test('offline sign-in is refused until an account has signed in online here', () async {
    SharedPreferences.setMockInitialValues({
      'firebase.config': [
        cloud.config.database.origin,
        cloud.config.root,
        cloud.config.apiKey,
      ],
    });
    final fresh = FirebaseSync(
      h.app,
      await SharedPreferences.getInstance(),
      remoteFactory: (_) => _CloudSession(cloud),
    );
    addTearDown(fresh.dispose);
    expect(fresh.canSignInOffline, isFalse);
    await expectLater(
      fresh.signInOffline(),
      throwsA(
        isA<AuthorizationError>().having((e) => e.code, 'code', 'auth.offlineUnavailable'),
      ),
    );
  });

  test('no password is kept on this PC for offline sign-in', () async {
    final prefs = await SharedPreferences.getInstance();
    final stored = prefs
        .getKeys()
        .where((k) => k.startsWith('auth.'))
        .map((k) => '$k=${prefs.get(k)}')
        .join(' ');
    expect(stored, contains('owner@example.com'));
    expect(stored, isNot(contains('test-password')));
    expect(stored, isNot(contains('hash')));
  });
  testWidgets('the offline button needs an authorized device and an earlier online sign-in', (
    tester,
  ) async {
    Widget page(DeviceAuthorizationProvider device, FirebaseSync firebase) =>
        ChangeNotifierProvider.value(
          value: device,
          child: MaterialApp(
            home: Directionality(
              textDirection: TextDirection.rtl,
              child: LoginPage(firebase: firebase, onSignedIn: (_) async {}),
            ),
          ),
        );
    VoidCallback? offlineAction() =>
        tester.widget<GfSecondaryButton>(find.byType(GfSecondaryButton)).onPressed;

    // Authorized device and an earlier online sign-in: enabled.
    await tester.pumpWidget(page(_device(authorized: true), sync));
    await tester.pump(const Duration(seconds: 2));
    expect(offlineAction(), isNotNull);

    // Unknown device: disabled.
    await tester.pumpWidget(page(_device(authorized: false), sync));
    await tester.pump(const Duration(seconds: 2));
    expect(offlineAction(), isNull);

    // Nobody has signed in online on this device yet: disabled, with a hint.
    SharedPreferences.setMockInitialValues({
      'firebase.config': [
        cloud.config.database.origin,
        cloud.config.root,
        cloud.config.apiKey,
      ],
    });
    // Built outside the fake clock: FirebaseSync starts a periodic timer.
    final fresh = (await tester.runAsync(
      () async => FirebaseSync(
        h.app,
        await SharedPreferences.getInstance(),
        remoteFactory: (_) => _CloudSession(cloud),
      ),
    ))!;
    addTearDown(fresh.dispose);
    expect(fresh.canSignInOffline, isFalse);
    await tester.pumpWidget(page(_device(authorized: true), fresh));
    await tester.pump(const Duration(seconds: 2));
    expect(offlineAction(), isNull);
    expect(find.textContaining('پس از یک بار ورود'), findsOneWidget);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('the offline button signs in without the internet', (tester) async {
    await sync.signOut(h.owner);
    cloud.offline = true;
    var mainPage = false;
    await tester.pumpWidget(
      ChangeNotifierProvider.value(
        value: _device(authorized: true),
        child: MaterialApp(
          home: StatefulBuilder(
            builder: (context, setPage) => mainPage
                ? const Scaffold(body: Text('Main page'))
                : LoginPage(
                    firebase: sync,
                    onSignedIn: (actor) async {
                      expect(actor.userId, h.owner.userId);
                      setPage(() => mainPage = true);
                    },
                  ),
          ),
        ),
      ),
    );
    await tester.pump(const Duration(seconds: 2));
    // No email or password is typed: the MAC check plus an earlier online
    // sign-in are enough.
    final offline = find.text('ادامه در حالت آفلاین');
    await tester.ensureVisible(offline);
    await tester.tap(offline);
    for (var i = 0; i < 100 && !mainPage; i++) {
      await tester.pump(const Duration(milliseconds: 50));
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 100)),
      );
    }
    await tester.pump();
    expect(find.text('Main page'), findsOneWidget);
    expect(sync.signedIn, isFalse);
  });

  test('any account Firebase accepts opens the owner, even unverified', () async {
    await sync.signOut(h.owner);
    cloud.accountUid = 'some-other-uid';
    cloud.emailVerified = false;
    final actor = await sync.signIn('other@example.com', 'test-password');
    expect(actor.userId, h.owner.userId);
    expect(actor.permissions, h.owner.permissions);
    expect(sync.signedIn, isTrue);
  });

  test('a staff email opens that staff user once Firebase verified it', () async {
    final cashier = (await h.app.users.roles())
        .firstWhere((r) => r.code == 'cashier')
        .id;
    final staffId = await h.app.users.createUser(
      UserInput(
        username: 'staff@example.com',
        displayName: 'کارمند',
        roleId: cashier,
      ),
      password: 'pass-123',
      actor: h.owner,
    );
    await sync.signOut(h.owner);
    cloud.emailVerified = false;
    await expectLater(
      sync.signIn('Staff@example.com', 'test-password'),
      throwsA(
        isA<FirebaseFailure>().having(
          (error) => error.showAtSignIn,
          'showAtSignIn',
          isTrue,
        ),
      ),
    );
    expect(sync.signedIn, isFalse);
    cloud.emailVerified = true;
    final actor = await sync.signIn('staff@example.com', 'test-password');
    expect(actor.userId, staffId);
    expect(actor.can(Permissions.usersManage), isFalse);
  });

  test('sign-in explains when no server connection is configured', () async {
    sync.dispose();
    SharedPreferences.setMockInitialValues({});
    sync = FirebaseSync(
      h.app,
      await SharedPreferences.getInstance(),
      remoteFactory: (_) => _CloudSession(cloud),
    );
    expect(sync.config, isNull);
    await expectLater(
      sync.signIn('owner@example.com', 'test-password'),
      throwsA(
        isA<FirebaseFailure>()
            .having((error) => error.showAtSignIn, 'showAtSignIn', isTrue)
            .having((error) => error.message, 'message', contains('سرور')),
      ),
    );
  });

  test(
    'continue offline stops a pending upload and keeps the saved connection',
    () async {
      await sync.setEnabled(h.owner, true);
      final reading = Completer<void>();
      final releaseRead = Completer<void>();
      cloud.beforeRead = () {
        reading.complete();
        return releaseRead.future;
      };
      final upload = sync.syncNow(h.owner);
      await reading.future.timeout(const Duration(seconds: 5));
      sync.continueOffline();
      expect(sync.signedIn, isFalse);
      expect(sync.enabled, isFalse);
      releaseRead.complete();
      await upload;
      expect(cloud.version, 0);
      expect(sync.signedIn, isFalse);
      expect(sync.config?.serverLink, cloud.config.serverLink);

      cloud.beforeRead = null;
      await sync.signIn('owner@example.com', 'test-password');
      expect(sync.enabled, isTrue);
      await sync.syncNow(h.owner);
      expect(cloud.version, 1);
    },
  );

  test(
    'automatic sync publishes a committed Excel import after the database is rebound',
    () async {
      await h.customer('from workbook');
      final workbook = p.join(h.dir.path, 'import.xlsx');
      await h.app.transfer.exportTo(workbook, h.owner);
      await h.customer('removed by import');
      await sync.syncNow(h.owner);
      final version = cloud.version;
      final uploaded = Completer<void>();
      sync.addListener(() {
        if (!uploaded.isCompleted &&
            cloud.version > version &&
            sync.status == CloudStatus.synced) {
          uploaded.complete();
        }
      });
      await sync.setEnabled(h.owner, true);
      await h.app.transfer.importFrom(workbook, h.owner);
      await uploaded.future.timeout(const Duration(seconds: 15));
      expect(LedgerSnapshot.decode(cloud.snapshot)['customers'], hasLength(2));
    },
  );

  test(
    'restores linked postings and rates while preserving local accounts and safety backup',
    () async {
      final customer = await h.customer('کریم');
      final receipt = await h.receipt(customer.id, 'AFN', afn(200));
      await h.app.posting.delete(
        transactionId: receipt.id,
        reason: 'correction',
        actor: h.owner,
        idempotencyKey: h.key(),
      );
      await h.app.rates.setRate(
        base: 'USD',
        quote: 'AFN',
        buyRate: Decimal.parse('70.125'),
        sellRate: Decimal.parse('71.875'),
        actor: h.owner,
      );
      final ledger = await h.app.queries.ledgerFingerprint();
      final users = await h.app.db.query('users');
      await sync.syncNow(h.owner);
      final snapshot = LedgerSnapshot.decode(cloud.snapshot);
      expect(snapshot['exchange_rates']!.single, contains('70.125'));
      expect(snapshot, isNot(contains('users')));
      final extra = await h.customer('later');
      await h.receipt(extra.id, 'AFN', afn(50));
      await sync.fetch(h.owner);
      expect(await h.app.queries.ledgerFingerprint(), ledger);
      expect(await h.app.db.query('users'), users);
      expect(await h.app.queries.integrityProblems(), isEmpty);
      expect(
        await h.app.backups.history(),
        contains(containsPair('kind', 'pre_restore')),
      );
      expect(sync.pending, isFalse);
      expect(sync.lastRestore, isNotNull);
      final version = cloud.version;
      await sync.syncNow(h.owner);
      expect(cloud.version, version);
    },
  );

  test('retains offline edits and blocks a concurrent server write', () async {
    await sync.syncNow(h.owner);
    await h.customer('offline change');
    cloud.offline = true;
    await expectLater(sync.syncNow(h.owner), throwsA(isA<FirebaseFailure>()));
    expect(sync.pending, isTrue);
    expect(sync.status, CloudStatus.failed);
    cloud.offline = false;
    cloud.onWrite = () {
      cloud.version++;
      cloud.snapshot = {...cloud.snapshot as Map, 'revision': 'other-device'};
    };
    await expectLater(sync.syncNow(h.owner), throwsA(isA<FirebaseFailure>()));
    expect(sync.status, CloudStatus.conflict);
    cloud.onWrite = null;
    await expectLater(sync.syncNow(h.owner), throwsA(isA<FirebaseFailure>()));
    await sync.syncNow(h.owner, keepLocal: true);
    expect(sync.status, CloudStatus.synced);
    expect(LedgerSnapshot.decode(cloud.snapshot)['customers'], hasLength(2));
    final ledger = await h.app.queries.ledgerFingerprint();
    await sync.clearServer(h.owner);
    expect(cloud.snapshot, isNull);
    expect(sync.enabled, isFalse);
    expect(await h.app.queries.ledgerFingerprint(), ledger);
    expect(sync.activity.map((entry) => entry.status), [
      CloudStatus.synced,
      CloudStatus.synced,
      CloudStatus.conflict,
      CloudStatus.conflict,
      CloudStatus.failed,
      CloudStatus.synced,
    ]);
    expect(sync.activity.first.operation, CloudOperation.clear);
    expect(sync.activity[1].revision, isNotEmpty);
    final ids = sync.activity.map((entry) => entry.id).toList();
    await sync.signOut(h.owner);
    await sync.signIn('owner@example.com', 'test-password');
    expect(sync.activity.map((entry) => entry.id), ids);
  });
}
