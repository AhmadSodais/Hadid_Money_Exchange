import 'dart:isolate';

import 'package:sqflite_common_ffi/sqflite_ffi.dart';

import '../core/security/app_lock_crypto.dart';
import '../domain/errors/domain_errors.dart';
import '../domain/security/permissions.dart';
import '../domain/money/decimal.dart';
import 'audit_writer.dart';
import 'ledger_events.dart';

/// Staff accounts, password verification, and permission resolution.
///
/// Passwords are stored as salted PBKDF2-HMAC-SHA256 hashes with a per-user
/// iteration count; plaintext is never stored or logged.
final class SecurityService {
  SecurityService(this._db, this._events);

  final Database _db;
  final LedgerEvents _events;

  static const int passwordIterations = 120000;
  static const int minPasswordLength = 6;
  static const int maxFailedAttempts = 5;
  static const Duration lockoutDuration = Duration(minutes: 5);
  static const int ownerUserId = 1;

  Future<Actor> actorFor(int userId) async {
    final rows = await _db.rawQuery('''
      SELECT u.display_name, u.is_active, r.name_fa AS role_name
      FROM users u JOIN roles r ON r.id = u.role_id
      WHERE u.id = ?
    ''', [userId]);
    if (rows.isEmpty || rows.first['is_active'] != 1) {
      throw const AuthorizationError('auth.inactiveUser', 'کاربر فعال نیست.');
    }
    final grants = await _db.rawQuery('''
      SELECT rp.permission_code FROM users u JOIN role_permissions rp ON rp.role_id = u.role_id
      WHERE u.id = ?
      UNION
      SELECT permission_code FROM user_permissions WHERE user_id = ?
    ''', [userId, userId]);
    return Actor(
      userId: userId,
      displayName: rows.first['display_name'] as String,
      roleName: rows.first['role_name'] as String,
      permissions: {for (final g in grants) g['permission_code'] as String},
    );
  }

  Future<({String displayName, String? phone})> profile(int userId) async {
    final rows = await _db.query('users', columns: ['display_name', 'phone'], where: 'id = ?', whereArgs: [userId]);
    if (rows.isEmpty) throw const NotFoundError('user.notFound', 'کاربر پیدا نشد.');
    return (displayName: rows.first['display_name'] as String, phone: rows.first['phone'] as String?);
  }

  /// Updates the name shown in the app and the user's own phone number.
  Future<void> updateProfile(int userId, {required String displayName, String? phone, required Actor actor}) async {
    if (actor.userId != userId && !actor.can(Permissions.usersManage)) {
      throw const AuthorizationError('auth.denied', 'اجازه ویرایش مشخصات این کاربر را ندارید.');
    }
    final name = cleanDisplayName(displayName);
    final cleanPhone = SecurityService.cleanPhone(phone);
    await _db.transaction((txn) async {
      final rows = await txn.query('users', columns: ['display_name', 'phone'], where: 'id = ?', whereArgs: [userId]);
      if (rows.isEmpty) throw const NotFoundError('user.notFound', 'کاربر پیدا نشد.');
      await txn.update(
        'users',
        {'display_name': name, 'phone': cleanPhone, 'updated_at': DateTime.now().toUtc().toIso8601String()},
        where: 'id = ?',
        whereArgs: [userId],
      );
      await AuditWriter.write(txn,
          actor: actor,
          action: 'user.profileUpdate',
          entityType: 'user',
          entityId: '$userId',
          before: {'display_name': rows.first['display_name'], 'phone': rows.first['phone']},
          after: {'display_name': name, 'phone': cleanPhone});
    });
    _events.notify(LedgerChange.reference);
  }

  /// Trimmed name shown in the app; throws when empty or longer than 60.
  static String cleanDisplayName(String displayName) {
    final name = displayName.trim();
    if (name.isEmpty) {
      throw const ValidationError('user.name', 'نام کاربری الزامی است.', field: 'displayName');
    }
    if (name.length > 60) {
      throw const ValidationError('user.name', 'نام کاربری حداکثر ۶۰ حرف باشد.', field: 'displayName');
    }
    return name;
  }

  /// Phone number with Latin digits, or null when blank; throws when invalid.
  static String? cleanPhone(String? phone) {
    final clean = phone == null || phone.trim().isEmpty ? null : Decimal.normalizeDigits(phone.trim());
    if (clean != null && !RegExp(r'^\+?[0-9 \-]{6,20}$').hasMatch(clean)) {
      throw const ValidationError('user.phone', 'شماره تماس معتبر نیست.', field: 'phone');
    }
    return clean;
  }

  /// Rejects passwords that are too short to set.
  static void validatePassword(String password) {
    if (password.length < minPasswordLength) {
      throw const ValidationError('password.short', 'رمز عبور باید حداقل ۶ کاراکتر باشد.',
          field: 'password');
    }
  }

  Future<void> setPassword(int userId, String password, Actor actor) async {
    if (actor.userId != userId && !actor.can(Permissions.usersManage)) {
      throw const AuthorizationError('auth.denied', 'اجازه تغییر رمز این کاربر را ندارید.');
    }
    validatePassword(password);
    final salt = AppLockCrypto.newSalt();
    final hash = await hashPassword(password, salt, passwordIterations);
    await _db.transaction((txn) async {
      final updated = await txn.update('users', {
        'password_hash': hash,
        'password_salt': salt,
        'password_iterations': passwordIterations,
        'failed_attempts': 0,
        'locked_until': null,
        'updated_at': DateTime.now().toUtc().toIso8601String(),
      }, where: 'id = ?', whereArgs: [userId]);
      if (updated == 0) throw const NotFoundError('user.notFound', 'کاربر پیدا نشد.');
      await AuditWriter.write(txn,
          actor: actor, action: 'user.passwordChange', entityType: 'user', entityId: '$userId');
    });
  }

  /// Changes the signed-in user's own password after checking the current one.
  Future<void> changeOwnPassword(Actor actor, {required String current, required String next}) async {
    final rows = await _db.query('users',
        columns: ['password_hash', 'password_salt', 'password_iterations'],
        where: 'id = ?',
        whereArgs: [actor.userId],
        limit: 1);
    if (rows.isEmpty) throw const NotFoundError('user.notFound', 'کاربر پیدا نشد.');
    final u = rows.first;
    final salt = u['password_salt'] as String?;
    final stored = u['password_hash'] as String?;
    if (salt != null && stored != null) {
      final hash = await hashPassword(current, salt, u['password_iterations'] as int);
      if (!AppLockCrypto.constantTimeEquals(hash, stored)) {
        throw const AuthorizationError('auth.invalid', 'رمز عبور فعلی نادرست است.');
      }
    }
    if (current == next) {
      throw const ValidationError('password.same', 'رمز جدید باید با رمز فعلی فرق داشته باشد.',
          field: 'password');
    }
    await setPassword(actor.userId, next, actor);
  }

  /// Gives the owner its first username and password. Does nothing once the
  /// owner has a password.
  Future<void> ensureOwnerCredentials({required String username, required String password}) async {
    final rows = await _db.query('users',
        columns: ['password_hash'], where: 'id = ?', whereArgs: [ownerUserId], limit: 1);
    if (rows.isEmpty || rows.first['password_hash'] != null) return;
    final salt = AppLockCrypto.newSalt();
    final hash = await hashPassword(password, salt, passwordIterations);
    await _db.transaction((txn) async {
      await txn.update('users', {
        'username': username.trim(),
        'password_hash': hash,
        'password_salt': salt,
        'password_iterations': passwordIterations,
        'failed_attempts': 0,
        'locked_until': null,
        'updated_at': DateTime.now().toUtc().toIso8601String(),
      }, where: 'id = ? AND password_hash IS NULL', whereArgs: [ownerUserId]);
      await AuditWriter.write(txn,
          actor: null, action: 'user.passwordChange', entityType: 'user', entityId: '$ownerUserId');
    });
  }

  /// Returns the actor on success; throws on invalid credentials or lockout.
  Future<Actor> login(String username, String password) async {
    final rows = await _db.query('users',
        where: 'username = ? AND is_active = 1', whereArgs: [username.trim()], limit: 1);
    if (rows.isEmpty) {
      throw const AuthorizationError('auth.invalid', 'نام کاربری یا رمز عبور نادرست است.');
    }
    final u = rows.first;
    final id = u['id'] as int;
    final lockedUntil = u['locked_until'] as String?;
    if (lockedUntil != null && DateTime.parse(lockedUntil).isAfter(DateTime.now().toUtc())) {
      throw const AuthorizationError('auth.locked', 'به دلیل تلاش‌های ناموفق، حساب موقتاً قفل است.');
    }
    final salt = u['password_salt'] as String?;
    final stored = u['password_hash'] as String?;
    if (salt == null || stored == null) {
      throw const AuthorizationError('auth.noPassword', 'برای این کاربر رمز تعیین نشده است.');
    }
    final hash = await hashPassword(password, salt, u['password_iterations'] as int);
    if (!AppLockCrypto.constantTimeEquals(hash, stored)) {
      final failures = (u['failed_attempts'] as int) + 1;
      await _db.update('users', {
        'failed_attempts': failures >= maxFailedAttempts ? 0 : failures,
        'locked_until': failures >= maxFailedAttempts
            ? DateTime.now().toUtc().add(lockoutDuration).toIso8601String()
            : null,
      }, where: 'id = ?', whereArgs: [id]);
      await AuditWriter.write(_db,
          actor: null,
          action: 'user.login',
          entityType: 'user',
          entityId: '$id',
          success: false);
      throw const AuthorizationError('auth.invalid', 'نام کاربری یا رمز عبور نادرست است.');
    }
    await _db.update('users', {'failed_attempts': 0, 'locked_until': null},
        where: 'id = ?', whereArgs: [id]);
    final actor = await actorFor(id);
    await AuditWriter.write(_db,
        actor: actor, action: 'user.login', entityType: 'user', entityId: '$id');
    return actor;
  }

  Future<void> logout(Actor actor) => AuditWriter.write(_db,
      actor: actor, action: 'user.logout', entityType: 'user', entityId: '${actor.userId}');

  /// True when [email] is the username of an active staff (non-owner) user.
  Future<bool> hasStaffAccount(String email) async {
    final rows = await _db.query('users', columns: ['id'],
        where: 'username = ? AND id != ? AND is_active = 1',
        whereArgs: [email.trim(), ownerUserId], limit: 1);
    return rows.isNotEmpty;
  }

  /// Called after Firebase accepted the email and password. Without
  /// [verifiedStaffEmail] it opens the owner account; with it, the matching
  /// staff user.
  Future<Actor> loginFromFirebase({String? verifiedStaffEmail, String method = 'online'}) async {
    final owner = verifiedStaffEmail == null;
    final rows = await _db.query('users', columns: ['id'],
        where: owner ? 'id = ? AND is_active = 1' : 'username = ? AND id != ? AND is_active = 1',
        whereArgs: owner ? [ownerUserId] : [verifiedStaffEmail, ownerUserId], limit: 1);
    if (rows.isEmpty) {
      throw const AuthorizationError('auth.accountUnlinked',
          'این ایمیل به هیچ کاربر فعال حدید متصل نیست.');
    }
    final id = rows.single['id'] as int;
    final actor = await actorFor(id);
    await AuditWriter.write(_db,
        actor: actor, action: 'user.login', entityType: 'user', entityId: '$id',
        after: {'method': method});
    return actor;
  }

  static Future<String> hashPassword(String secret, String salt, int iterations) =>
      Isolate.run(() => AppLockCrypto.hash(secret, salt, iterationCount: iterations));
}
