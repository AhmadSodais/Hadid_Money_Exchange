import 'package:flutter_test/flutter_test.dart';
import 'package:hadid_exchange/application/security_service.dart';
import 'package:hadid_exchange/application/user_management_service.dart';
import 'package:hadid_exchange/domain/errors/domain_errors.dart';
import 'package:hadid_exchange/domain/security/permissions.dart';

import '../support/harness.dart';

void main() {
  late Harness h;

  setUp(() async => h = await Harness.create());
  tearDown(() => h.dispose());

  Future<int> roleId(String code) async =>
      (await h.app.users.roles()).firstWhere((r) => r.code == code).id;

  test('the owner holds every permission, including user management', () async {
    expect(h.owner.permissions, Permissions.all.keys.toSet());
    expect(h.owner.roleName, 'مدیر');
  });

  test('a new user signs in with the permissions of their role', () async {
    final cashier = await roleId('cashier');
    final id = await h.app.users.createUser(
      UserInput(username: 'Kabir', displayName: 'کبیر', roleId: cashier),
      password: 'pass-123',
      actor: h.owner,
    );

    final actor = await h.app.security.login('kabir', 'pass-123');
    expect(actor.userId, id);
    expect(actor.roleName, 'صندوقدار');
    expect(actor.permissions, Permissions.roleDefaults['cashier']!.toSet());
    expect(actor.can(Permissions.usersManage), isFalse);

    await expectLater(
      h.app.users.createUser(
        UserInput(username: 'KABIR', displayName: 'دیگر', roleId: cashier),
        password: 'pass-123',
        actor: h.owner,
      ),
      throwsA(isA<ValidationError>()),
    );
  });

  test('custom roles can be created, edited, and deleted only when unused', () async {
    final id = await h.app.users.createRole(
      name: 'نرخ‌گذار',
      permissions: {Permissions.ratesManage, Permissions.reportsView},
      actor: h.owner,
    );
    final userId = await h.app.users.createUser(
      UserInput(username: 'rates1', displayName: 'نرخ', roleId: id),
      password: 'pass-123',
      actor: h.owner,
    );
    expect((await h.app.security.actorFor(userId)).permissions, {Permissions.ratesManage, Permissions.reportsView});

    await h.app.users.updateRole(id, name: 'نرخ‌گذار ارشد', permissions: {Permissions.ratesManage}, actor: h.owner);
    final updated = await h.app.security.actorFor(userId);
    expect(updated.permissions, {Permissions.ratesManage});
    expect(updated.roleName, 'نرخ‌گذار ارشد');

    await expectLater(h.app.users.deleteRole(id, h.owner), throwsA(isA<BusinessRuleError>()));
    await h.app.users.updateUser(
      userId,
      UserInput(username: 'rates1', displayName: 'نرخ', roleId: await roleId('auditor')),
      h.owner,
    );
    await h.app.users.deleteRole(id, h.owner);
    expect((await h.app.users.roles()).any((r) => r.id == id), isFalse);

    await expectLater(h.app.users.deleteRole(await roleId('cashier'), h.owner), throwsA(isA<BusinessRuleError>()));
    await expectLater(
      h.app.users.createRole(name: 'مدیر', permissions: const {}, actor: h.owner),
      throwsA(isA<ValidationError>()),
    );
    expect(await h.app.db.query('audit_logs', where: "action LIKE 'role.%'"), hasLength(3));
  });

  test('the owner and the administrator role cannot be locked out', () async {
    final admin = await roleId('admin');
    await expectLater(
      h.app.users.updateRole(admin, name: 'مدیر', permissions: {Permissions.reportsView}, actor: h.owner),
      throwsA(isA<BusinessRuleError>()),
    );
    await h.app.users.updateRole(admin, name: 'مدیر کل', permissions: Permissions.all.keys.toSet(), actor: h.owner);

    await expectLater(
      h.app.users.updateUser(
        SecurityService.ownerUserId,
        UserInput(username: 'owner', displayName: 'مالک', roleId: await roleId('cashier')),
        h.owner,
      ),
      throwsA(isA<BusinessRuleError>()),
    );
    await expectLater(
      h.app.users.setActive(SecurityService.ownerUserId, false, h.owner),
      throwsA(isA<BusinessRuleError>()),
    );
  });

  test('a manager cannot remove user management from their own role or change their own role', () async {
    final managers = await h.app.users.createRole(
      name: 'مدیر شعبه',
      permissions: {Permissions.usersManage, Permissions.reportsView},
      actor: h.owner,
    );
    final id = await h.app.users.createUser(
      UserInput(username: 'branch', displayName: 'شعبه', roleId: managers),
      password: 'pass-123',
      actor: h.owner,
    );
    final manager = await h.app.security.actorFor(id);

    await expectLater(
      h.app.users.updateRole(managers, name: 'مدیر شعبه', permissions: {Permissions.reportsView}, actor: manager),
      throwsA(isA<BusinessRuleError>()),
    );
    await expectLater(
      h.app.users.updateUser(
        id,
        UserInput(username: 'branch', displayName: 'شعبه', roleId: await roleId('auditor')),
        manager,
      ),
      throwsA(isA<BusinessRuleError>()),
    );
    await expectLater(h.app.users.setActive(id, false, manager), throwsA(isA<BusinessRuleError>()));
  });

  test('only user managers can manage users and roles', () async {
    final cashier = await h.app.users.createUser(
      UserInput(username: 'cash1', displayName: 'صندوق', roleId: await roleId('cashier')),
      password: 'pass-123',
      actor: h.owner,
    );
    final actor = await h.app.security.actorFor(cashier);
    await expectLater(
      h.app.users.createRole(name: 'x1', permissions: const {}, actor: actor),
      throwsA(isA<AuthorizationError>()),
    );
    await expectLater(h.app.users.resetPassword(SecurityService.ownerUserId, 'hacked-1', actor),
        throwsA(isA<AuthorizationError>()));
    await expectLater(h.app.users.setActive(SecurityService.ownerUserId, false, actor),
        throwsA(isA<AuthorizationError>()));
  });

  test('deactivated users cannot sign in; reset and unlock restore access', () async {
    final id = await h.app.users.createUser(
      UserInput(username: 'temp', displayName: 'موقت', roleId: await roleId('auditor')),
      password: 'pass-123',
      actor: h.owner,
    );
    await h.app.users.setActive(id, false, h.owner);
    await expectLater(h.app.security.login('temp', 'pass-123'), throwsA(isA<AuthorizationError>()));
    await h.app.users.setActive(id, true, h.owner);

    for (var i = 0; i < SecurityService.maxFailedAttempts; i++) {
      await expectLater(h.app.security.login('temp', 'wrong'), throwsA(isA<AuthorizationError>()));
    }
    expect((await h.app.users.users()).firstWhere((u) => u.id == id).isLocked, isTrue);
    await h.app.users.unlock(id, h.owner);
    expect((await h.app.users.users()).firstWhere((u) => u.id == id).isLocked, isFalse);

    await h.app.users.resetPassword(id, 'new-pass-1', h.owner);
    expect((await h.app.security.login('temp', 'new-pass-1')).userId, id);
  });

  test('a user changes their own password only with the current one', () async {
    final id = await h.app.users.createUser(
      UserInput(username: 'self', displayName: 'خود', roleId: await roleId('cashier')),
      password: 'pass-123',
      actor: h.owner,
    );
    final actor = await h.app.security.actorFor(id);
    await expectLater(
      h.app.security.changeOwnPassword(actor, current: 'wrong', next: 'next-456'),
      throwsA(isA<AuthorizationError>()),
    );
    await h.app.security.changeOwnPassword(actor, current: 'pass-123', next: 'next-456');
    expect((await h.app.security.login('self', 'next-456')).userId, id);
  });

  test('a user can get extra permissions on top of their role', () async {
    final cashier = await roleId('cashier');
    final id = await h.app.users.createUser(
      UserInput(
        username: 'senior',
        displayName: 'ارشد',
        roleId: cashier,
        extraPermissions: {Permissions.ratesManage, Permissions.transactionsPost},
      ),
      password: 'pass-123',
      actor: h.owner,
    );

    final user = (await h.app.users.users()).firstWhere((u) => u.id == id);
    expect(user.extraPermissions, {Permissions.ratesManage}, reason: 'codes the role grants are not stored');
    final actor = await h.app.security.actorFor(id);
    expect(actor.permissions, {...Permissions.roleDefaults['cashier']!, Permissions.ratesManage});

    await h.app.users.updateUser(
      id,
      UserInput(username: 'senior', displayName: 'ارشد', roleId: cashier, extraPermissions: {Permissions.auditView}),
      h.owner,
    );
    expect((await h.app.security.actorFor(id)).permissions,
        {...Permissions.roleDefaults['cashier']!, Permissions.auditView});

    await h.app.users.updateUser(id, UserInput(username: 'senior', displayName: 'ارشد', roleId: cashier), h.owner);
    expect((await h.app.security.actorFor(id)).permissions, Permissions.roleDefaults['cashier']!.toSet());

    await expectLater(
      h.app.users.updateUser(
        id,
        UserInput(username: 'senior', displayName: 'ارشد', roleId: cashier, extraPermissions: {'nope'}),
        h.owner,
      ),
      throwsA(isA<ValidationError>()),
    );
  });

  test('a manager through extra permissions cannot remove it from themselves', () async {
    final auditor = await roleId('auditor');
    final id = await h.app.users.createUser(
      UserInput(username: 'mgr', displayName: 'مدیر', roleId: auditor, extraPermissions: {Permissions.usersManage}),
      password: 'pass-123',
      actor: h.owner,
    );
    final manager = await h.app.security.actorFor(id);
    expect(manager.can(Permissions.usersManage), isTrue);

    await expectLater(
      h.app.users.updateUser(id, UserInput(username: 'mgr', displayName: 'مدیر', roleId: auditor), manager),
      throwsA(isA<BusinessRuleError>()),
    );
    await h.app.users.updateRole(auditor, name: 'ممیز', permissions: {Permissions.reportsView}, actor: manager);
  });

  test('clearing all data keeps users, roles, and passwords', () async {
    final role = await h.app.users.createRole(name: 'ویژه', permissions: {Permissions.reportsView}, actor: h.owner);
    final id = await h.app.users.createUser(
      UserInput(username: 'keep', displayName: 'ماندگار', roleId: role, extraPermissions: {Permissions.auditView}),
      password: 'pass-123',
      actor: h.owner,
    );

    await h.app.transfer.clearAll(h.owner);

    final actor = await h.app.security.login('keep', 'pass-123');
    expect(actor.userId, id);
    expect(actor.permissions, {Permissions.reportsView, Permissions.auditView});
    expect(actor.roleName, 'ویژه');
  });
}