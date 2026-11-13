import 'package:sqflite_common_ffi/sqflite_ffi.dart';

import '../core/security/app_lock_crypto.dart';
import '../domain/errors/domain_errors.dart';
import '../domain/money/decimal.dart';
import '../domain/security/permissions.dart';
import 'audit_writer.dart';
import 'ledger_events.dart';
import 'read_models.dart';
import 'security_service.dart';

/// Account fields editable in user management (the password is separate).
final class UserInput {
  const UserInput({
    required this.username,
    required this.displayName,
    required this.roleId,
    this.phone,
    this.extraPermissions = const {},
  });

  final String username;
  final String displayName;
  final int roleId;
  final String? phone;

  /// Permissions for this user on top of those of the role. Codes the role
  /// already grants are ignored.
  final Set<String> extraPermissions;
}

/// Roles, their permissions, and staff accounts.
///
/// A user's permissions are those of their role plus their own extra
/// permissions.
///
/// Every operation requires [Permissions.usersManage]. To keep at least one
/// administrator able to sign in: the owner always keeps the administrator
/// role and stays active, the administrator role always holds every
/// permission, and nobody can change their own role, deactivate themselves,
/// or remove user management from themselves.
final class UserManagementService {
  UserManagementService(this._db, this._security, this._events);

  final Database _db;
  final SecurityService _security;
  final LedgerEvents _events;

  static final _usernamePattern = RegExp(r'^[A-Za-z0-9._@-]{3,32}$');

  // ----------------------------------------------------------------- queries

  Future<List<RoleRecord>> roles() async {
    final roles = await _db.rawQuery('''
      SELECT r.id, r.code, r.name_fa, r.is_system,
        (SELECT COUNT(*) FROM users u WHERE u.role_id = r.id) AS user_count
      FROM roles r ORDER BY r.is_system DESC, r.id
    ''');
    final grants = await _db.query('role_permissions');
    final byRole = <int, Set<String>>{};
    for (final g in grants) {
      byRole.putIfAbsent(g['role_id'] as int, () => {}).add(g['permission_code'] as String);
    }
    return [
      for (final r in roles)
        RoleRecord(
          id: r['id'] as int,
          code: r['code'] as String,
          name: r['name_fa'] as String,
          isSystem: r['is_system'] == 1,
          permissions: byRole[r['id']] ?? const {},
          userCount: r['user_count'] as int,
        ),
    ];
  }

  Future<List<UserRecord>> users() async {
    final rows = await _db.rawQuery('''
      SELECT u.id, u.username, u.display_name, u.phone, u.role_id, r.name_fa AS role_name,
        u.is_active, u.password_hash, u.locked_until, u.created_at
      FROM users u JOIN roles r ON r.id = u.role_id
      ORDER BY u.id
    ''');
    final extras = <int, Set<String>>{};
    for (final g in await _db.query('user_permissions')) {
      extras.putIfAbsent(g['user_id'] as int, () => {}).add(g['permission_code'] as String);
    }
    return [
      for (final r in rows) UserRecord.fromRow(r, extraPermissions: extras[r['id']] ?? const {}),
    ];
  }

  // ------------------------------------------------------------------- roles

  Future<int> createRole({required String name, required Set<String> permissions, required Actor actor}) async {
    _require(actor);
    final cleanName = _roleName(name);
    final granted = _permissions(permissions);
    final id = await _db.transaction((txn) async {
      await _ensureUniqueRoleName(txn, cleanName);
      final id = await txn.insert('roles', {
        'code': 'pending-${AppLockCrypto.newSalt()}',
        'name_fa': cleanName,
        'is_system': 0,
      });
      await txn.update('roles', {'code': 'role_$id'}, where: 'id = ?', whereArgs: [id]);
      for (final p in granted) {
        await txn.insert('role_permissions', {'role_id': id, 'permission_code': p});
      }
      await AuditWriter.write(txn,
          actor: actor,
          action: 'role.create',
          entityType: 'role',
          entityId: '$id',
          after: {'name': cleanName, 'permissions': granted.toList()..sort()});
      return id;
    });
    _events.notify(LedgerChange.reference);
    return id;
  }

  Future<void> updateRole(int roleId,
      {required String name, required Set<String> permissions, required Actor actor}) async {
    _require(actor);
    final cleanName = _roleName(name);
    final granted = _permissions(permissions);
    await _db.transaction((txn) async {
      final role = await _role(txn, roleId);
      final before = await _grants(txn, roleId);
      if (role['code'] == Permissions.adminRole && granted.length != Permissions.all.length) {
        throw const BusinessRuleError('role.adminPermissions', 'نقش مدیر همیشه همه دسترسی‌ها را دارد.');
      }
      if (!granted.contains(Permissions.usersManage) &&
          await _actorRoleId(txn, actor) == roleId &&
          !(await _userGrants(txn, actor.userId)).contains(Permissions.usersManage)) {
        throw const BusinessRuleError(
            'role.selfLockout', 'نمی‌توانید دسترسی «مدیریت کاربران و نقش‌ها» را از نقش خودتان بردارید.');
      }
      await _ensureUniqueRoleName(txn, cleanName, exceptId: roleId);
      await txn.update('roles', {'name_fa': cleanName}, where: 'id = ?', whereArgs: [roleId]);
      await txn.delete('role_permissions', where: 'role_id = ?', whereArgs: [roleId]);
      for (final p in granted) {
        await txn.insert('role_permissions', {'role_id': roleId, 'permission_code': p});
      }
      await AuditWriter.write(txn,
          actor: actor,
          action: 'role.update',
          entityType: 'role',
          entityId: '$roleId',
          before: {'name': role['name_fa'], 'permissions': before.toList()..sort()},
          after: {'name': cleanName, 'permissions': granted.toList()..sort()});
    });
    _events.notify(LedgerChange.reference);
  }

  /// Deletes a custom role that no user holds. Built-in roles are kept.
  Future<void> deleteRole(int roleId, Actor actor) async {
    _require(actor);
    await _db.transaction((txn) async {
      final role = await _role(txn, roleId);
      if (role['is_system'] == 1) {
        throw const BusinessRuleError('role.system', 'نقش‌های پیش‌فرض برنامه حذف نمی‌شوند.');
      }
      final holders = (await txn.rawQuery('SELECT COUNT(*) AS n FROM users WHERE role_id = ?', [roleId]))
          .first['n'] as int;
      if (holders > 0) {
        throw BusinessRuleError('role.inUse',
            'این نقش به $holders کاربر داده شده است؛ ابتدا نقش آن کاربران را تغییر دهید.');
      }
      final before = await _grants(txn, roleId);
      await txn.delete('roles', where: 'id = ?', whereArgs: [roleId]);
      await AuditWriter.write(txn,
          actor: actor,
          action: 'role.delete',
          entityType: 'role',
          entityId: '$roleId',
          before: {'name': role['name_fa'], 'permissions': before.toList()..sort()});
    });
    _events.notify(LedgerChange.reference);
  }

  // ------------------------------------------------------------------- users

  Future<int> createUser(UserInput input, {required String password, required Actor actor}) async {
    _require(actor);
    final values = _userValues(input);
    final requested = _permissions(input.extraPermissions);
    SecurityService.validatePassword(password);
    final salt = AppLockCrypto.newSalt();
    final hash = await SecurityService.hashPassword(password, salt, SecurityService.passwordIterations);
    final now = DateTime.now().toUtc().toIso8601String();
    final id = await _db.transaction((txn) async {
      await _role(txn, input.roleId);
      await _ensureUniqueUsername(txn, values['username'] as String);
      final extras = requested.difference(await _grants(txn, input.roleId));
      final id = await txn.insert('users', {
        ...values,
        'password_hash': hash,
        'password_salt': salt,
        'password_iterations': SecurityService.passwordIterations,
        'is_active': 1,
        'failed_attempts': 0,
        'created_at': now,
        'updated_at': now,
      });
      await _writeUserGrants(txn, id, extras);
      await AuditWriter.write(txn,
          actor: actor,
          action: 'user.create',
          entityType: 'user',
          entityId: '$id',
          after: {...values, 'extra_permissions': extras.toList()..sort()});
      return id;
    });
    _events.notify(LedgerChange.reference);
    return id;
  }

  Future<void> updateUser(int userId, UserInput input, Actor actor) async {
    _require(actor);
    final values = _userValues(input);
    final requested = _permissions(input.extraPermissions);
    await _db.transaction((txn) async {
      final user = await _user(txn, userId);
      final role = await _role(txn, input.roleId);
      if (input.roleId != user['role_id']) {
        if (userId == SecurityService.ownerUserId && role['code'] != Permissions.adminRole) {
          throw const BusinessRuleError('user.ownerRole', 'مالک برنامه همیشه نقش مدیر را دارد.');
        }
        if (userId == actor.userId) {
          throw const BusinessRuleError('user.selfRole', 'نمی‌توانید نقش حساب خودتان را تغییر دهید.');
        }
      }
      final roleGrants = await _grants(txn, input.roleId);
      final extras = requested.difference(roleGrants);
      if (userId == actor.userId && !roleGrants.contains(Permissions.usersManage) &&
          !extras.contains(Permissions.usersManage)) {
        throw const BusinessRuleError(
            'user.selfLockout', 'نمی‌توانید دسترسی «مدیریت کاربران و نقش‌ها» را از خودتان بردارید.');
      }
      final extrasBefore = await _userGrants(txn, userId);
      await _ensureUniqueUsername(txn, values['username'] as String, exceptId: userId);
      await txn.update('users', {...values, 'updated_at': DateTime.now().toUtc().toIso8601String()},
          where: 'id = ?', whereArgs: [userId]);
      await _writeUserGrants(txn, userId, extras);
      await AuditWriter.write(txn,
          actor: actor,
          action: 'user.update',
          entityType: 'user',
          entityId: '$userId',
          before: {for (final k in values.keys) k: user[k], 'extra_permissions': extrasBefore.toList()..sort()},
          after: {...values, 'extra_permissions': extras.toList()..sort()});
    });
    _events.notify(LedgerChange.reference);
  }

  /// Activates or deactivates an account. Inactive users cannot sign in.
  Future<void> setActive(int userId, bool active, Actor actor) async {
    _require(actor);
    if (!active && userId == SecurityService.ownerUserId) {
      throw const BusinessRuleError('user.ownerActive', 'حساب مالک برنامه غیرفعال نمی‌شود.');
    }
    if (!active && userId == actor.userId) {
      throw const BusinessRuleError('user.selfActive', 'نمی‌توانید حساب خودتان را غیرفعال کنید.');
    }
    await _db.transaction((txn) async {
      await _user(txn, userId);
      await txn.update('users', {
        'is_active': active ? 1 : 0,
        'updated_at': DateTime.now().toUtc().toIso8601String(),
      }, where: 'id = ?', whereArgs: [userId]);
      await AuditWriter.write(txn,
          actor: actor,
          action: active ? 'user.activate' : 'user.deactivate',
          entityType: 'user',
          entityId: '$userId');
    });
    _events.notify(LedgerChange.reference);
  }

  /// Sets a new password for another user; clears any lockout.
  Future<void> resetPassword(int userId, String password, Actor actor) async {
    _require(actor);
    await _security.setPassword(userId, password, actor);
    _events.notify(LedgerChange.reference);
  }

  /// Lifts the temporary lockout after too many failed sign-ins.
  Future<void> unlock(int userId, Actor actor) async {
    _require(actor);
    await _db.transaction((txn) async {
      await _user(txn, userId);
      await txn.update('users', {'failed_attempts': 0, 'locked_until': null},
          where: 'id = ?', whereArgs: [userId]);
      await AuditWriter.write(txn, actor: actor, action: 'user.unlock', entityType: 'user', entityId: '$userId');
    });
    _events.notify(LedgerChange.reference);
  }

  // ----------------------------------------------------------------- helpers

  static void _require(Actor actor) {
    if (!actor.can(Permissions.usersManage)) {
      throw const AuthorizationError('auth.denied', 'اجازه مدیریت کاربران و نقش‌ها را ندارید.');
    }
  }

  static String _roleName(String name) {
    final clean = name.trim();
    if (clean.length < 2) {
      throw const ValidationError('role.name', 'نام نقش حداقل ۲ حرف باشد.', field: 'name');
    }
    if (clean.length > 40) {
      throw const ValidationError('role.name', 'نام نقش حداکثر ۴۰ حرف باشد.', field: 'name');
    }
    return clean;
  }

  static Set<String> _permissions(Set<String> permissions) {
    final unknown = permissions.where((p) => !Permissions.all.containsKey(p));
    if (unknown.isNotEmpty) {
      throw ValidationError('role.permission', 'دسترسی ناشناخته: ${unknown.join('، ')}', field: 'permissions');
    }
    return {...permissions};
  }

  static Map<String, Object?> _userValues(UserInput input) {
    final username = Decimal.normalizeDigits(input.username.trim());
    if (!_usernamePattern.hasMatch(username)) {
      throw const ValidationError(
        'user.username',
        'نام ورود باید ۳ تا ۳۲ حرف انگلیسی، عدد یا . _ - @ باشد (بدون فاصله).',
        field: 'username',
      );
    }
    return {
      'username': username,
      'display_name': SecurityService.cleanDisplayName(input.displayName),
      'phone': SecurityService.cleanPhone(input.phone),
      'role_id': input.roleId,
    };
  }

  static Future<Map<String, Object?>> _role(DatabaseExecutor db, int roleId) async {
    final rows = await db.query('roles', where: 'id = ?', whereArgs: [roleId], limit: 1);
    if (rows.isEmpty) throw const NotFoundError('role.notFound', 'نقش پیدا نشد.');
    return rows.first;
  }

  static Future<Map<String, Object?>> _user(DatabaseExecutor db, int userId) async {
    final rows = await db.query('users',
        columns: ['id', 'username', 'display_name', 'phone', 'role_id'],
        where: 'id = ?',
        whereArgs: [userId],
        limit: 1);
    if (rows.isEmpty) throw const NotFoundError('user.notFound', 'کاربر پیدا نشد.');
    return rows.first;
  }

  static Future<Set<String>> _grants(DatabaseExecutor db, int roleId) async => {
        for (final r in await db.query('role_permissions',
            columns: ['permission_code'], where: 'role_id = ?', whereArgs: [roleId]))
          r['permission_code'] as String,
      };

  static Future<Set<String>> _userGrants(DatabaseExecutor db, int userId) async => {
        for (final r in await db.query('user_permissions',
            columns: ['permission_code'], where: 'user_id = ?', whereArgs: [userId]))
          r['permission_code'] as String,
      };

  static Future<void> _writeUserGrants(DatabaseExecutor db, int userId, Set<String> codes) async {
    await db.delete('user_permissions', where: 'user_id = ?', whereArgs: [userId]);
    for (final code in codes) {
      await db.insert('user_permissions', {'user_id': userId, 'permission_code': code});
    }
  }

  static Future<int?> _actorRoleId(DatabaseExecutor db, Actor actor) async {
    final rows = await db.query('users', columns: ['role_id'], where: 'id = ?', whereArgs: [actor.userId]);
    return rows.isEmpty ? null : rows.first['role_id'] as int;
  }

  static Future<void> _ensureUniqueRoleName(DatabaseExecutor db, String name, {int? exceptId}) async {
    final rows = await db.rawQuery(
      'SELECT 1 FROM roles WHERE lower(name_fa) = lower(?) AND id IS NOT ? LIMIT 1',
      [name, exceptId],
    );
    if (rows.isNotEmpty) {
      throw const ValidationError('role.duplicate', 'نقشی با این نام از قبل وجود دارد.', field: 'name');
    }
  }

  static Future<void> _ensureUniqueUsername(DatabaseExecutor db, String username, {int? exceptId}) async {
    final rows = await db.rawQuery(
      'SELECT 1 FROM users WHERE username = ? COLLATE NOCASE AND id IS NOT ? LIMIT 1',
      [username, exceptId],
    );
    if (rows.isNotEmpty) {
      throw const ValidationError('user.duplicate', 'این نام ورود قبلاً به کاربر دیگری داده شده است.',
          field: 'username');
    }
  }
}
