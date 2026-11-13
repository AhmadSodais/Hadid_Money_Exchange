import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../../application/read_models.dart';
import '../../application/security_service.dart';
import '../../core/theme/app_colors.dart';
import '../../core/theme/app_typography.dart';
import '../../core/widgets/widgets.dart';
import '../../domain/security/permissions.dart';
import '../session/app_session.dart';
import 'exchange_ui.dart';
import 'user_dialogs.dart';

/// Staff accounts in Settings → «کاربران و نقش‌ها»: create, edit, change
/// role, set a new password, unlock, activate or deactivate.
class UsersTableCard extends StatefulWidget {
  const UsersTableCard({super.key});

  @override
  State<UsersTableCard> createState() => _UsersTableCardState();
}

class _UsersTableCardState extends State<UsersTableCard> with RevisionReload {
  bool _loading = true;
  List<UserRecord> _users = const [];
  List<RoleRecord> _roles = const [];

  @override
  Future<void> reload() async {
    final users = await session.services.users.users();
    final roles = await session.services.users.roles();
    if (!mounted) return;
    setState(() {
      _users = users;
      _roles = roles;
      _loading = false;
    });
  }

  Future<void> _onAction(String action, UserRecord u) async {
    final s = context.read<AppSession>();
    switch (action) {
      case 'edit':
        await UserEditDialog.show(context, roles: _roles, existing: u);
      case 'password':
        await UserPasswordDialog.show(context, u);
      case 'unlock':
        await runAction(context, () => s.services.users.unlock(u.id, s.actor),
            success: 'قفل حساب «${u.displayName}» باز شد.');
      case 'toggle':
        if (u.isActive) {
          final ok = await GfConfirmDialog.show(
            context,
            title: 'غیرفعال کردن کاربر',
            message: '«${u.displayName}» دیگر نمی‌تواند وارد برنامه شود. '
                'اسنادی که ثبت کرده و سوابقش حفظ می‌شوند و هر وقت بخواهید می‌توانید دوباره فعالش کنید.',
            confirmLabel: 'غیرفعال کردن',
            cancelLabel: 'انصراف',
            danger: true,
          );
          if (!ok || !mounted) return;
        }
        if (!mounted) return;
        await runAction(
          context,
          () => s.services.users.setActive(u.id, !u.isActive, s.actor),
          success: u.isActive ? 'کاربر غیرفعال شد.' : 'کاربر فعال شد.',
        );
    }
  }

  Widget _status(UserRecord u) {
    final (label, color) = !u.isActive
        ? ('غیرفعال', AppColors.textMuted)
        : u.isLocked
            ? ('قفل موقت', AppColors.error)
            : !u.hasPassword
                ? ('بدون رمز', AppColors.warning)
                : ('فعال', AppColors.success);
    return GfStatusBadge(label: label, color: color, compact: true);
  }

  @override
  Widget build(BuildContext context) {
    final me = context.watch<AppSession>().actor.userId;
    return LedgerTable(
      title: 'کاربران',
      titleCount: _users.length,
      subtitle: 'برای ویرایش روی ردیف کلیک کنید؛ تغییر رمز، رفع قفل و غیرفعال کردن از منوی ⋮.',
      isLoading: _loading,
      minWidth: 860,
      itemLabel: 'کاربر',
      emptyText: 'کاربری یافت نشد.',
      emptyHint: 'با «کاربر جدید» برای هر کارمند یک حساب جداگانه بسازید.',
      actions: [
        GfPrimaryButton(
          label: 'کاربر جدید',
          icon: Icons.person_add_alt,
          compact: true,
          onPressed: _loading ? null : () => UserEditDialog.show(context, roles: _roles),
        ),
      ],
      columns: const [
        LedgerColumn.code('نام ورود'),
        LedgerColumn.primary('نام'),
        LedgerColumn.text('نقش'),
        LedgerColumn.text('شماره تماس'),
        LedgerColumn.status(),
        LedgerColumn.actions(),
      ],
      rows: [
        for (final u in _users)
          [
            Text(u.username, textDirection: TextDirection.ltr, style: AppTypography.caption),
            Text.rich(
              TextSpan(children: [
                TextSpan(text: u.displayName),
                if (u.id == SecurityService.ownerUserId)
                  TextSpan(text: '  مالک برنامه', style: AppTypography.caption.copyWith(color: AppColors.primary)),
                if (u.id == me)
                  TextSpan(text: '  (شما)', style: AppTypography.caption.copyWith(color: AppColors.textSecondary)),
              ]),
              style: AppTypography.bodyMedium,
            ),
            u.extraPermissions.isEmpty
                ? Text(u.roleName, style: AppTypography.body)
                : Tooltip(
                    message: [
                      'دسترسی‌های اضافه:',
                      for (final code in Permissions.all.keys)
                        if (u.extraPermissions.contains(code)) '• ${Permissions.all[code]}',
                    ].join('\n'),
                    child: Text.rich(
                      TextSpan(children: [
                        TextSpan(text: u.roleName),
                        TextSpan(
                          text: '  (${u.extraPermissions.length} دسترسی اضافه)',
                          style: AppTypography.caption.copyWith(color: AppColors.primary, fontWeight: FontWeight.w600),
                        ),
                      ]),
                      style: AppTypography.body,
                    ),
                  ),
            Text(u.phone ?? '—', textDirection: TextDirection.ltr, style: AppTypography.body),
            _status(u),
            LedgerRowMenu(
              onSelected: (a) => _onAction(a, u),
              items: [
                gfPopupMenuItem(value: 'edit', label: 'ویرایش'),
                gfPopupMenuItem(value: 'password', label: 'تعیین رمز جدید'),
                if (u.isLocked) gfPopupMenuItem(value: 'unlock', label: 'باز کردن قفل حساب'),
                if (u.id != SecurityService.ownerUserId && u.id != me)
                  gfPopupMenuItem(
                    value: 'toggle',
                    label: u.isActive ? 'غیرفعال کردن' : 'فعال کردن',
                    danger: u.isActive,
                  ),
              ],
            ),
          ],
      ],
      onTapRow: (i) => UserEditDialog.show(context, roles: _roles, existing: _users[i]),
    );
  }
}

/// Roles in Settings → «کاربران و نقش‌ها»: create, copy, rename, edit the
/// permission checklist, delete unused custom roles.
class RolesTableCard extends StatefulWidget {
  const RolesTableCard({super.key});

  @override
  State<RolesTableCard> createState() => _RolesTableCardState();
}

class _RolesTableCardState extends State<RolesTableCard> with RevisionReload {
  bool _loading = true;
  List<RoleRecord> _roles = const [];

  @override
  Future<void> reload() async {
    final roles = await session.services.users.roles();
    if (!mounted) return;
    setState(() {
      _roles = roles;
      _loading = false;
    });
  }

  Future<void> _onAction(String action, RoleRecord r) async {
    final s = context.read<AppSession>();
    switch (action) {
      case 'edit':
        await RoleEditDialog.show(context, existing: r);
      case 'copy':
        await RoleEditDialog.show(context, copyOf: r);
      case 'delete':
        final ok = await GfConfirmDialog.show(
          context,
          title: 'حذف نقش',
          message: 'نقش «${r.name}» حذف می‌شود. این کار برگشت‌پذیر نیست.',
          confirmLabel: 'حذف',
          cancelLabel: 'انصراف',
          danger: true,
        );
        if (!ok || !mounted) return;
        await runAction(context, () => s.services.users.deleteRole(r.id, s.actor), success: 'نقش حذف شد.');
    }
  }

  @override
  Widget build(BuildContext context) {
    final total = Permissions.all.length;
    return LedgerTable(
      title: 'نقش‌ها و دسترسی‌ها',
      titleCount: _roles.length,
      subtitle: 'برای تعیین دسترسی‌ها روی ردیف کلیک کنید. نقش‌های پیش‌فرض حذف نمی‌شوند اما دسترسی‌هایشان قابل تغییر است.',
      isLoading: _loading,
      minWidth: 780,
      itemLabel: 'نقش',
      emptyText: 'نقشی یافت نشد.',
      actions: [
        GfPrimaryButton(
          label: 'نقش جدید',
          icon: Icons.add_moderator_outlined,
          compact: true,
          onPressed: () => RoleEditDialog.show(context),
        ),
      ],
      columns: const [
        LedgerColumn.primary('نام نقش'),
        LedgerColumn.text('نوع'),
        LedgerColumn.number('دسترسی‌ها'),
        LedgerColumn.number('کاربران'),
        LedgerColumn.actions(),
      ],
      rows: [
        for (final r in _roles)
          [
            Text(r.name, style: AppTypography.bodyMedium),
            Text(
              r.isAdmin ? 'مدیر (همه دسترسی‌ها)' : (r.isSystem ? 'پیش‌فرض' : 'سفارشی'),
              style: AppTypography.caption.copyWith(color: r.isAdmin ? AppColors.primary : AppColors.textSecondary),
            ),
            Text('${r.permissions.length} از $total', style: AppTypography.body),
            Text('${r.userCount}', style: AppTypography.body),
            LedgerRowMenu(
              onSelected: (a) => _onAction(a, r),
              items: [
                gfPopupMenuItem(value: 'edit', label: r.isAdmin ? 'ویرایش نام' : 'ویرایش دسترسی‌ها'),
                gfPopupMenuItem(value: 'copy', label: 'ساختن نقش جدید از روی این نقش'),
                if (!r.isSystem && r.userCount == 0) gfPopupMenuItem(value: 'delete', label: 'حذف', danger: true),
              ],
            ),
          ],
      ],
      onTapRow: (i) => RoleEditDialog.show(context, existing: _roles[i]),
    );
  }
}
