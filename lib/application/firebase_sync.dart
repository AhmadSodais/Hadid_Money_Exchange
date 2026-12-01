import 'dart:async';
import 'dart:convert';
import 'dart:math';

import 'package:crypto/crypto.dart';
import 'package:flutter/widgets.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../domain/errors/domain_errors.dart';
import '../domain/security/permissions.dart';
import '../infrastructure/sync/firebase_rest.dart';
import '../infrastructure/sync/ledger_snapshot.dart';
import 'app_services.dart';
import 'audit_writer.dart';
import 'ledger_events.dart';
import 'security_service.dart';

enum CloudStatus { idle, pending, synced, failed, conflict }

enum CloudOperation { sync, replace, restore, clear }

final class CloudActivity {
  const CloudActivity(
    this.id,
    this.time,
    this.operation,
    this.status, {
    this.revision,
    this.message,
  });

  final int id;
  final DateTime time;
  final CloudOperation operation;
  final CloudStatus status;
  final String? revision;
  final String? message;

  factory CloudActivity.decode(String source) {
    final row = jsonDecode(source) as Map<String, dynamic>;
    return CloudActivity(
      row['id'] as int,
      DateTime.parse(row['time'] as String),
      CloudOperation.values.byName(row['operation'] as String),
      CloudStatus.values.byName(row['status'] as String),
      revision: row['revision'] as String?,
      message: row['message'] as String?,
    );
  }

  String encode() => jsonEncode({
    'id': id,
    'time': time.toIso8601String(),
    'operation': operation.name,
    'status': status.name,
    'revision': revision,
    'message': message,
  });
}

/// The committed SQLite state is the durable source of pending changes.
/// One upload can acknowledge many local commits without acknowledging any
/// edits made while the upload is in flight.
final class FirebaseSync extends ChangeNotifier {
  FirebaseSync(
    this._app,
    this._prefs, {
    FirebaseRemote Function(FirebaseConfig)? remoteFactory,
    this.offlineOnly = false,
  }) : _remoteFactory = remoteFactory ?? FirebaseRest.new {
    if (offlineOnly) {
      // Local-only installs never open a cloud session or schedule uploads.
      enabled = false;
      _remote = null;
      return;
    }
    final stored = _prefs.getStringList('firebase.config');
    if (stored != null && stored.length >= 2) {
      // Current: [origin, apiKey]. Legacy: [origin, root, apiKey].
      final apiKey = stored.length >= 3 ? stored[2] : stored[1];
      try {
        _remote = _remoteFactory(FirebaseConfig(stored[0], apiKey));
      } on FormatException {
        _remote = _builtInRemote();
      }
    } else {
      _remote = _builtInRemote();
    }
    _events = _app.events.stream.listen((event) {
      if (event != LedgerChange.export) _schedule();
    });
    _poll = Timer.periodic(const Duration(minutes: 2), (_) => wake());
    _lifecycle = AppLifecycleListener(onResume: wake);
  }

  final AppServices _app;
  final SharedPreferences _prefs;
  final FirebaseRemote Function(FirebaseConfig) _remoteFactory;

  /// When true, cloud sign-in and sync are permanently off for this process.
  final bool offlineOnly;

  StreamSubscription<LedgerChange>? _events;
  Timer? _poll;
  AppLifecycleListener? _lifecycle;
  Timer? _scheduled;
  Timer? _retryTimer;
  FirebaseRemote? _remote;
  DateTime? _retryAt;
  bool _rescan = false;
  bool _disconnectAfterRun = false;
  bool _closed = false;
  bool enabled = false;
  bool busy = false;
  bool pending = false;
  int failures = 0;
  CloudStatus status = CloudStatus.idle;
  String? error;
  String? email;
  String? lastPush;
  String? lastRestore;
  List<CloudActivity> _activity = const [];

  FirebaseRemote? _builtInRemote() {
    final builtIn = FirebaseConfig.builtIn();
    return builtIn == null ? null : _remoteFactory(builtIn);
  }

  FirebaseConfig? get config => _remote?.config;
  bool get signedIn => !_disconnectAfterRun && _remote?.uid != null;
  List<CloudActivity> get activity => _activity;

  Future<void> configure(Actor actor, FirebaseConfig config) {
    _requireOwner(actor);
    return _run(() async {
      if (config.database.origin == this.config?.database.origin &&
          config.apiKey == this.config?.apiKey)
        return;
      await _enable(false);
      await _persist(
        _prefs.setStringList('firebase.config', [
          config.database.origin,
          config.apiKey,
        ]),
      );
      _remote = _remoteFactory(config);
      _activity = const [];
      _resetSession();
    });
  }

  Future<void> reset(Actor actor) {
    _requireOwner(actor);
    return _run(() async {
      await _enable(false);
      await _persist(_prefs.remove('firebase.config'));
      _remote = _builtInRemote();
      _activity = const [];
      _resetSession();
    });
  }

  /// Opens the app for any account that Firebase accepts. An email that is a
  /// staff username signs in as that staff user (its email must be verified);
  /// every other valid account signs in as the owner.
  Future<Actor> signIn(String address, String password) async {
    if (offlineOnly) {
      throw const AuthorizationError(
        'auth.offlineOnly',
        'برنامه فعلاً فقط به‌صورت آفلاین کار می‌کند.',
      );
    }
    late Actor actor;
    await _run(() async {
      final configuration = config;
      if (configuration == null) {
        throw const FirebaseFailure(
          'اتصال سرور تنظیم نشده است. با مدیر برنامه تماس بگیرید.',
          showAtSignIn: true,
        );
      }
      final next = _remoteFactory(configuration);
      debugPrint('[Hadid auth] Starting online sign-in.');
      final String accountEmail;
      try {
        accountEmail = await next.signIn(address, password);
      } on FirebaseFailure catch (e) {
        debugPrint(
          '[Hadid auth] Online authentication failed (HTTP ${e.status ?? 'unavailable'}).',
        );
        rethrow;
      }
      final uid = next.uid;
      if (uid == null || uid.isEmpty) {
        debugPrint(
          '[Hadid auth] Authentication response did not identify an account.',
        );
        throw const FirebaseFailure(
          'پاسخ سرویس ورود معتبر نیست.',
          showAtSignIn: true,
        );
      }
      debugPrint('[Hadid auth] Online credentials accepted.');
      actor = await _localActor(next, accountEmail);
      await _rememberOffline(accountEmail);
      _remote = next;
      _resetSession();
      // Cloud sync is automatic for every signed-in account that may back up.
      enabled =
          actor.can(Permissions.settingsManage) &&
          actor.can(Permissions.backupCreate);
      email = accountEmail;
      _readHistory();
      _readActivity();
      pending = true;
      status = CloudStatus.pending;
      debugPrint('[Hadid auth] Online sign-in completed.');
    });
    _schedule();
    return actor;
  }

  Future<Actor> _localActor(FirebaseRemote remote, String address) async {
    if (!await _app.security.hasStaffAccount(address)) {
      return _app.security.loginFromFirebase();
    }
    // A staff email only proves itself once Firebase has verified it.
    if (!await remote.isEmailVerified()) {
      throw const FirebaseFailure(
        'ایمیل این کاربر هنوز تأیید نشده است.',
        showAtSignIn: true,
      );
    }
    return _app.security.loginFromFirebase(verifiedStaffEmail: address);
  }

  // ---- Offline sign-in ----------------------------------------------------
  //
  // After every successful online sign-in this PC remembers which account it
  // was (its email and whether it is a staff account; never a password). The
  // offline button then opens that account without the internet. The caller
  // must first check that this device is authorized.

  static const _offlineKey = 'auth.lastOnlineAccount';
  static const _oldOfflineKey = 'auth.offlineCredentials';

  ({String email, bool staff})? _lastOnlineAccount() {
    final stored = _prefs.getStringList(_offlineKey);
    if (stored == null || stored.length != 2 || stored[0].isEmpty) return null;
    return (email: stored[0], staff: stored[1] == 'staff');
  }

  /// True once an account has signed in online on this device.
  bool get canSignInOffline => _lastOnlineAccount() != null;

  Future<void> _rememberOffline(String email) async {
    try {
      final staff = await _app.security.hasStaffAccount(email);
      await _persist(
        _prefs.setStringList(_offlineKey, [email.trim(), staff ? 'staff' : 'owner']),
      );
      // Earlier versions kept a password hash here; it is no longer needed.
      await _prefs.remove(_oldOfflineKey);
    } catch (e) {
      // Offline sign-in is a convenience; it must never block an online login.
      debugPrint('[Hadid auth] Could not save offline sign-in (${e.runtimeType}).');
    }
  }

  /// Opens the account that last signed in online on this device, without the
  /// internet. Cloud sync stays off until the next online sign-in.
  Future<Actor> signInOffline() async {
    if (offlineOnly) {
      throw const AuthorizationError(
        'auth.offlineOnly',
        'برنامه فعلاً فقط به‌صورت آفلاین کار می‌کند.',
      );
    }
    final account = _lastOnlineAccount();
    if (account == null) {
      throw const AuthorizationError(
        'auth.offlineUnavailable',
        'حالت آفلاین پس از یک بار ورود با اینترنت فعال می‌شود.',
      );
    }
    // A staff account stays a staff account: if it was deactivated since, it
    // must not fall back to the owner.
    if (account.staff) {
      if (!await _app.security.hasStaffAccount(account.email)) {
        throw const AuthorizationError('auth.inactiveUser', 'کاربر فعال نیست.');
      }
      return _app.security.loginFromFirebase(
        verifiedStaffEmail: account.email,
        method: 'offline',
      );
    }
    return _app.security.loginFromFirebase(method: 'offline');
  }

  Future<void> signOut(Actor actor) {
    _require(actor, Permissions.settingsManage);
    return _run(() async => _disconnect());
  }

  /// Stops syncing for this login without changing the saved preferences.
  void continueOffline() {
    _scheduled?.cancel();
    _retryTimer?.cancel();
    if (busy) {
      _disconnectAfterRun = true;
      enabled = false;
    } else {
      _disconnect();
    }
    notifyListeners();
  }

  void _disconnect() {
    final configuration = config;
    _remote = configuration == null ? null : _remoteFactory(configuration);
    _resetSession();
    error = null;
  }

  void _resetSession() {
    enabled = false;
    email = null;
    lastPush = null;
    lastRestore = null;
    pending = false;
    status = CloudStatus.idle;
    failures = 0;
    _retryAt = null;
    _retryTimer?.cancel();
  }

  Future<void> setEnabled(Actor actor, bool value) async {
    if (offlineOnly) {
      throw const AuthorizationError(
        'auth.offlineOnly',
        'همگام‌سازی ابری در حالت آفلاین غیرفعال است.',
      );
    }
    _require(actor, Permissions.settingsManage);
    if (value) _require(actor, Permissions.backupCreate);
    await _run(() => _enable(value));
    if (value) _schedule();
  }

  Future<void> _enable(bool value) async {
    await _persist(
      value
          ? _prefs.setString('firebase.autoDestination', _markerKey)
          : _prefs.remove('firebase.autoDestination'),
    );
    enabled = value;
  }

  void wake() => _schedule(delay: Duration.zero);

  void _schedule({Duration delay = const Duration(seconds: 2)}) {
    if (offlineOnly || _closed || !signedIn) return;
    if (busy) {
      _rescan = true;
      return;
    }
    _scheduled?.cancel();
    _scheduled = Timer(delay, () async {
      if (_closed || !signedIn) return;
      try {
        await _sync(background: true);
      } catch (_) {
        // _run records the failure for Sync Center.
      }
    });
  }

  Future<void> syncNow(Actor actor, {bool keepLocal = false}) {
    _require(actor, Permissions.backupCreate);
    return _sync(force: keepLocal);
  }

  Future<void> _sync({bool background = false, bool force = false}) {
    if (background && busy) return Future.value();
    CloudOperation? attempt;
    return _run(
      () async {
        final remote = _session();
        final marker = _marker;
        final database = _app.db;
        final local = await database.transaction(LedgerSnapshot.capture);
        if (_disconnectAfterRun) return;
        final digest = LedgerSnapshot.digest(local);
        pending = marker.digest != digest;
        if (background) {
          if (!pending && status == CloudStatus.pending)
            status = CloudStatus.synced;
          if (!enabled ||
              !pending ||
              status == CloudStatus.conflict ||
              (_retryAt != null && DateTime.now().isBefore(_retryAt!))) {
            if (status == CloudStatus.idle && pending)
              status = CloudStatus.pending;
            return;
          }
        }
        attempt = force ? CloudOperation.replace : CloudOperation.sync;
        final cloud = await remote.read();
        if (_disconnectAfterRun) return;
        final revision = _revision(cloud.value);
        final envelope = cloud.value;
        final currentFormat = envelope is Map &&
            envelope['format'] == LedgerSnapshot.cloudFormat;
        final sameDigest =
            envelope is Map && envelope['digest'] == digest;
        if (envelope is Map && currentFormat && sameDigest && revision != null) {
          LedgerSnapshot.decode(envelope);
          await _acknowledge(
            digest,
            revision,
            pushed: envelope['uploadedAt'] as String?,
          );
        } else {
          // Allow overwrite when: forced, cloud empty, format is outdated
          // (structure migration), or the local marker was lost after a path
          // change but cloud is still an old layout we must rewrite.
          final formatMigration = envelope is Map && !currentFormat;
          final knownRevision =
              revision == null || revision == marker.revision;
          if (!force &&
              !formatMigration &&
              !knownRevision &&
              envelope != null) {
            throw const FirebaseFailure(
              'نسخهٔ ابری متفاوت است. بازیابی کنید یا با تأیید، نسخهٔ محلی را نگه دارید.',
              status: 412,
            );
          }
          // A local Excel import or file restore may have replaced the connection.
          if (!identical(database, _app.db) || !database.isOpen) {
            _rescan = true;
            throw const FirebaseFailure(
              'پایگاه محلی تغییر کرد. دوباره تلاش کنید.',
              retryable: true,
            );
          }
          final random = Random.secure();
          final next = base64UrlEncode(
            List<int>.generate(18, (_) => random.nextInt(256)),
          );
          final now = DateTime.now().toUtc().toIso8601String();
          await remote.write({
            ...LedgerSnapshot.encode(local),
            'revision': next,
            'uploadedAt': now,
          }, cloud.etag);
          await _acknowledge(digest, next, pushed: now);
        }
      },
      preserveError: background,
      activity: () => attempt,
    );
  }

  Future<void> fetch(Actor actor) {
    _require(actor, Permissions.backupRestore);
    return _run(() async {
      final remote = _session();
      final database = _app.db;
      final before = LedgerSnapshot.digest(
        await database.transaction(LedgerSnapshot.capture),
      );
      final cloud = await remote.read();
      final envelope = cloud.value;
      final revision = _revision(envelope);
      if (revision == null)
        throw StateError('نسخهٔ قابل بازیابی در سرور پیدا نشد.');
      final snapshot = LedgerSnapshot.decode(envelope);
      final backup = await _app.backups.create(kind: 'pre_restore');
      if (!identical(database, _app.db))
        throw StateError('پایگاه محلی تغییر کرد.');
      await database.transaction((txn) async {
        if (LedgerSnapshot.digest(await LedgerSnapshot.capture(txn)) !=
            before) {
          throw StateError(
            'داده‌های محلی تغییر کردند. بازیابی را دوباره آغاز کنید.',
          );
        }
        await LedgerSnapshot.restore(txn, snapshot);
        await AuditWriter.write(
          txn,
          actor: actor,
          action: 'cloud.restore',
          entityType: 'ledger',
          entityId: revision,
          after: {'backup': backup.databaseFile.path},
        );
      });
      _app.events.notify(LedgerChange.restore);
      await _acknowledge(
        LedgerSnapshot.digest(snapshot),
        revision,
        restored: DateTime.now().toUtc().toIso8601String(),
      );
    }, activity: () => CloudOperation.restore);
  }

  Future<void> clearServer(Actor actor) {
    _require(actor, Permissions.backupRestore);
    return _run(() async {
      final remote = _session();
      final cloud = await remote.read();
      if (cloud.value != null) await remote.write(null, cloud.etag);
      await _enable(false);
      status = CloudStatus.pending;
      pending = true;
      await _persist(_prefs.remove(_markerKey));
      lastPush = null;
      lastRestore = null;
      failures = 0;
      _retryAt = null;
    }, activity: () => CloudOperation.clear);
  }

  static String? _revision(Object? value) =>
      value is Map && value['revision'] is String
      ? value['revision'] as String
      : null;

  FirebaseRemote _session() {
    final remote = _remote;
    if (remote == null || remote.uid == null) {
      throw StateError('ابتدا وارد حساب خود شوید.');
    }
    return remote;
  }

  String get _markerKey {
    final remote = _session();
    final destination = '${remote.config.database.origin}/${remote.uid}';
    return 'firebase.sync.${sha256.convert(utf8.encode(destination))}';
  }

  /// Pre-flatten installs stored markers under `…/{uid}/hadid`.
  String get _legacyMarkerKey {
    final remote = _session();
    final destination =
        '${remote.config.database.origin}/${remote.uid}/hadid';
    return 'firebase.sync.${sha256.convert(utf8.encode(destination))}';
  }

  List<String>? get _markerRow {
    final current = _prefs.getStringList(_markerKey);
    if (current != null) return current;
    final legacy = _prefs.getStringList(_legacyMarkerKey);
    return legacy;
  }

  ({String? digest, String? revision}) get _marker {
    final stored = _markerRow;
    return (digest: stored?.firstOrNull, revision: stored?.elementAtOrNull(1));
  }

  void _readHistory() {
    final stored = _markerRow;
    final push = stored?.elementAtOrNull(2);
    final restore = stored?.elementAtOrNull(3);
    lastPush = push == '' ? null : push;
    lastRestore = restore == '' ? null : restore;
  }

  String get _activityKey => '${_markerKey}.activity';

  String get _legacyActivityKey => '${_legacyMarkerKey}.activity';

  void _readActivity() {
    final rows = <CloudActivity>[];
    final saved =
        _prefs.getStringList(_activityKey) ??
        _prefs.getStringList(_legacyActivityKey) ??
        const <String>[];
    for (final row in saved) {
      try {
        rows.add(CloudActivity.decode(row));
      } on Object {
        // Ignore an unreadable history row and keep the remaining activity.
      }
    }
    _activity = List.unmodifiable(rows);
  }

  Future<void> _recordActivity(
    String key,
    CloudOperation operation,
    CloudStatus outcome,
  ) async {
    final previous = _activity.firstOrNull;
    final row = CloudActivity(
      (previous?.id ?? 0) + 1,
      _app.now().toUtc(),
      operation,
      outcome,
      revision:
          outcome == CloudStatus.synced && operation != CloudOperation.clear
          ? _marker.revision
          : null,
      message: outcome == CloudStatus.synced ? null : error,
    );
    _activity = List.unmodifiable([row, ..._activity.take(199)]);
    try {
      await _persist(
        _prefs.setStringList(
          key,
          _activity.map((row) => row.encode()).toList(),
        ),
      );
    } on Object {
      debugPrint('Could not save sync history.');
    }
  }

  Future<void> _acknowledge(
    String digest,
    String revision, {
    String? pushed,
    String? restored,
  }) async {
    await _persist(
      _prefs.setStringList(_markerKey, [
        digest,
        revision,
        pushed ?? lastPush ?? '',
        restored ?? lastRestore ?? '',
      ]),
    );
    // Drop the pre-flatten marker/activity keys after a successful bind.
    await _prefs.remove(_legacyMarkerKey);
    final legacyActivity = _prefs.getStringList(_legacyActivityKey);
    if (legacyActivity != null && _prefs.getStringList(_activityKey) == null) {
      await _prefs.setStringList(_activityKey, legacyActivity);
    }
    await _prefs.remove(_legacyActivityKey);
    _readHistory();
    pending = false;
    error = null;
    status = CloudStatus.synced;
    failures = 0;
    _retryAt = null;
    _retryTimer?.cancel();
  }

  Future<void> _run(
    Future<void> Function() operation, {
    bool preserveError = false,
    CloudOperation? Function()? activity,
  }) async {
    if (busy) throw StateError('عملیات دیگری در حال اجراست.');
    final activityKey = activity != null && signedIn ? _activityKey : null;
    var outcome = CloudStatus.synced;
    busy = true;
    if (!preserveError) error = null;
    notifyListeners();
    try {
      await operation();
    } catch (e) {
      final failure = e is FirebaseFailure ? e : null;
      error = e is StateError
          ? '${e.message}'
          : e is FormatException
          ? e.message
          : e is DomainError
          ? e.message
          : failure?.message ?? 'عملیات سرور ناموفق بود.';
      status = failure?.status == 412
          ? CloudStatus.conflict
          : CloudStatus.failed;
      outcome = status;
      if (failure?.retryable ?? false) {
        failures++;
        final delay = Duration(seconds: 15 * (1 << min(failures - 1, 5)));
        _retryAt = DateTime.now().add(delay);
        if (enabled && !_closed) {
          _retryTimer?.cancel();
          _retryTimer = Timer(delay, wake);
        }
      } else if (preserveError) {
        _retryAt = DateTime.now().add(const Duration(minutes: 8));
      }
      throw FirebaseFailure(
        error!,
        status: failure?.status,
        retryable: failure?.retryable ?? false,
        showAtSignIn: failure?.showAtSignIn ?? false,
      );
    } finally {
      final attempted = activity?.call();
      if (activityKey != null && attempted != null && !_disconnectAfterRun) {
        await _recordActivity(activityKey, attempted, outcome);
      }
      busy = false;
      if (_disconnectAfterRun) {
        _disconnectAfterRun = false;
        _disconnect();
      }
      if (!_closed) notifyListeners();
      if (_rescan) {
        _rescan = false;
        _schedule();
      }
    }
  }

  static void _require(Actor actor, String permission) {
    if (!actor.can(permission))
      throw StateError('اجازهٔ انجام این عملیات را ندارید.');
  }

  static void _requireOwner(Actor actor) {
    _require(actor, Permissions.settingsManage);
    if (actor.userId != SecurityService.ownerUserId) {
      throw StateError(
        'فقط مالک حدید می‌تواند تنظیمات سرور را تغییر دهد.',
      );
    }
  }

  static Future<void> _persist(Future<bool> operation) async {
    if (!await operation)
      throw StateError('ذخیرهٔ تنظیمات سرور ناموفق بود.');
  }

  @override
  void dispose() {
    _closed = true;
    _scheduled?.cancel();
    _poll?.cancel();
    _retryTimer?.cancel();
    _lifecycle?.dispose();
    final events = _events;
    if (events != null) unawaited(events.cancel());
    super.dispose();
  }
}
