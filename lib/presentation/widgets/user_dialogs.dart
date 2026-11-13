import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../../application/read_models.dart';
import '../../application/security_service.dart';
import '../../application/user_management_service.dart';
import '../../core/theme/app_colors.dart';
import '../../core/theme/app_radius.dart';
import '../../core/theme/app_typography.dart';
import '../../core/widgets/widgets.dart';
import '../../domain/security/permissions.dart';
import '../session/app_session.dart';
import 'exchange_ui.dart';

/// Password input with a show / hide toggle.
class PasswordField extends StatefulWidget {
  const PasswordField({
    super.key,
    required this.controller,
    required this.label,
    this.hint,
    this.autofocus = false,
    this.onSubmitted,
  });

  final TextEditingController controller;
  final String label;
  final String? hint;
  final bool autofocus;
  final ValueChanged<String>? onSubmitted;

  @override
  State<PasswordField> createState() => _PasswordFieldState();
}

class _PasswordFieldState extends State<PasswordField> {
  bool _obscure = true;

  @override
  Widget build(BuildContext context) {
    return GfTextField(
      controller: widget.controller,
      label: widget.label,
      hint: widget.hint,
      required: true,
      autofocus: widget.autofocus,
      prefixIcon: Icons.lock_outline_rounded,
      obscureText: _obscure,
      onSubmitted: widget.onSubmitted,
      suffix: Tooltip(
        message: _obscure ? 'نمایش رمز' : 'پنهان کردن رمز',
        child: InkWell(
          onTap: () => setState(() => _obscure = !_obscure),
          borderRadius: BorderRadius.circular(8),
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
            child: Icon(
              _obscure ? Icons.visibility_outlined : Icons.visibility_off_outlined,
              size: 18,
              color: AppColors.textMuted,
            ),
          ),
        ),
      ),
    );
  }
}

/// Returns an error message when the two passwords are unusable, else null.
String? passwordProblem(String password, String repeat) {
  if (password.length < SecurityService.minPasswordLength) {
    return 'رمز عبور باید حداقل ${SecurityService.minPasswordLength} کاراکتر باشد.';
  }
  if (password != repeat) return 'رمز عبور و تکرار آن یکسان نیستند.';
  return null;
}

// -------------------------------------------------------------------- user

/// Creates a staff account, or edits [existing]. The password is asked only
/// when creating; later changes go through [UserPasswordDialog].
class UserEditDialog extends StatefulWidget {
  const UserEditDialog({super.key, required this.roles, this.existing});

  final List<RoleRecord> roles;
  final UserRecord? existing;

  static Future<void> show(BuildContext context, {required List<RoleRecord> roles, UserRecord? existing}) {
    return showDialog<void>(
      context: context,
      builder: (_) => ChangeNotifierProvider.value(
        value: context.read<AppSession>(),
        child: UserEditDialog(roles: roles, existing: existing),
      ),
    );
  }

  @override
  State<UserEditDialog> createState() => _UserEditDialogState();
}

class _UserEditDialogState extends State<UserEditDialog> {
  late final _name = TextEditingController(text: widget.existing?.displayName);
  late final _username = TextEditingController(text: widget.existing?.username);
  late final _phone = TextEditingController(text: widget.existing?.phone);
  final _password = TextEditingController();
  final _repeat = TextEditingController();
  RoleRecord? _role;
  late final Set<String> _extras = {...?widget.existing?.extraPermissions};
  late bool _moreAccess = _extras.isNotEmpty;
  bool _saving = false;

  @override
  void initState() {
    super.initState();
    final existing = widget.existing;
    _role = existing == null
        ? widget.roles.where((r) => !r.isAdmin).firstOrNull ?? widget.roles.firstOrNull
        : widget.roles.where((r) => r.id == existing.roleId).firstOrNull;
  }

  @override
  void dispose() {
    for (final c in [_name, _username, _phone, _password, _repeat]) {
      c.dispose();
    }
    super.dispose();
  }

  /// Why the role cannot be changed here, or null when it can.
  String? _roleLock(AppSession s) {
    final existing = widget.existing;
    if (existing == null) return null;
    if (existing.id == SecurityService.ownerUserId) return 'مالک برنامه همیشه نقش مدیر را دارد.';
    if (existing.id == s.actor.userId) return 'نقش حساب خودتان را نمی‌توانید تغییر دهید.';
    return null;
  }

  Future<void> _save() async {
    final role = _role;
    if (role == null) {
      GfToast.error(context, 'نقش کاربر را انتخاب کنید.');
      return;
    }
    final existing = widget.existing;
    if (existing == null) {
      final problem = passwordProblem(_password.text, _repeat.text);
      if (problem != null) {
        GfToast.error(context, problem);
        return;
      }
    }
    final s = context.read<AppSession>();
    final input = UserInput(
      username: _username.text,
      displayName: _name.text,
      phone: _phone.text,
      roleId: role.id,
      extraPermissions: _moreAccess ? _extras.difference(role.permissions) : const {},
    );
    setState(() => _saving = true);
    final done = await runAction<bool>(
      context,
      () async {
        if (existing == null) {
          await s.services.users.createUser(input, password: _password.text, actor: s.actor);
        } else {
          await s.services.users.updateUser(existing.id, input, s.actor);
        }
        return true;
      },
      success: existing == null ? 'کاربر «${_name.text.trim()}» ساخته شد.' : 'مشخصات کاربر ذخیره شد.',
    );
    if (!mounted) return;
    setState(() => _saving = false);
    if (done == true) Navigator.of(context).pop();
  }

  @override
  Widget build(BuildContext context) {
    final s = context.watch<AppSession>();
    final existing = widget.existing;
    final lock = _roleLock(s);
    final role = _role;
    return GfDialogShell(
      icon: existing == null ? Icons.person_add_alt : Icons.manage_accounts_outlined,
      iconColor: AppColors.primary,
      title: existing == null ? 'کاربر جدید' : 'ویرایش کاربر',
      subtitle: existing == null
          ? 'کاربر با نام ورود و رمز خودش وارد برنامه می‌شود و فقط دسترسی‌های نقشش را دارد.'
          : 'نام ورود فعلی: ${existing.username}',
      cancelLabel: 'انصراف',
      onCancel: () => Navigator.of(context).pop(),
      primaryLabel: existing == null ? 'ساختن کاربر' : 'ذخیره',
      primaryIcon: Icons.save_outlined,
      onPrimary: _save,
      saving: _saving,
      maxWidth: 560,
      maxHeight: 780,
      body: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          DialogResponsiveRow(children: [
            GfTextField(
              label: 'نام کامل',
              hint: 'نامی که در برنامه نمایش داده می‌شود',
              prefixIcon: Icons.person_outline,
              controller: _name,
              required: true,
              autofocus: true,
            ),
            GfTextField(
              label: 'شماره تماس',
              hint: 'مثلاً 0700123456',
              prefixIcon: Icons.phone_outlined,
              controller: _phone,
              keyboardType: TextInputType.phone,
            ),
          ]),
          const SizedBox(height: 14),
          GfTextField(
            label: 'نام ورود (یوزرنیم)',
            hint: 'مثلاً ahmad یا cashier1',
            prefixIcon: Icons.alternate_email_rounded,
            controller: _username,
            required: true,
            textAlign: TextAlign.left,
          ),
          const SizedBox(height: 14),
          GfDropdown<RoleRecord>(
            label: 'نقش',
            required: true,
            prefixIcon: Icons.admin_panel_settings_outlined,
            items: widget.roles,
            value: role,
            enabled: lock == null,
            labelBuilder: (r) => r.name,
            onChanged: (r) => setState(() => _role = r),
          ),
          if (lock != null) ...[
            const SizedBox(height: 6),
            Text(lock, style: AppTypography.caption.copyWith(color: AppColors.textSecondary)),
          ],
          if (role != null) ...[
            const SizedBox(height: 10),
            RolePermissionSummary(role: role),
            if (!role.isAdmin) ...[
              const SizedBox(height: 12),
              _MoreAccessSection(
                role: role,
                enabled: _moreAccess,
                extras: _extras,
                onEnabled: (on) => setState(() => _moreAccess = on),
                onToggle: (code, on) => setState(() => on ? _extras.add(code) : _extras.remove(code)),
                onToggleAll: (codes, on) => setState(() => on ? _extras.addAll(codes) : _extras.removeAll(codes)),
              ),
            ],
          ],
          if (existing == null) ...[
            const SizedBox(height: 14),
            DialogResponsiveRow(children: [
              PasswordField(controller: _password, label: 'رمز عبور', hint: 'حداقل ۶ کاراکتر'),
              PasswordField(controller: _repeat, label: 'تکرار رمز عبور', onSubmitted: (_) => _save()),
            ]),
            const SizedBox(height: 14),
            const DialogInfoBanner(
              message: 'رمز را به کاربر بدهید؛ او می‌تواند بعداً از بخش «حساب کاربری» در تنظیمات، رمز خودش را تغییر دهد.',
            ),
          ],
        ],
      ),
    );
  }
}

/// Switch plus checklist for giving one user permissions beyond their role.
class _MoreAccessSection extends StatelessWidget {
  const _MoreAccessSection({
    required this.role,
    required this.enabled,
    required this.extras,
    required this.onEnabled,
    required this.onToggle,
    required this.onToggleAll,
  });

  final RoleRecord role;
  final bool enabled;
  final Set<String> extras;
  final ValueChanged<bool> onEnabled;
  final void Function(String code, bool on) onToggle;
  final void Function(List<String> codes, bool on) onToggleAll;

  @override
  Widget build(BuildContext context) {
    final added = extras.difference(role.permissions).length;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Material(
          color: enabled ? AppColors.primarySoft : AppColors.card,
          shape: RoundedRectangleBorder(
            borderRadius: AppRadius.input,
            side: BorderSide(color: enabled ? AppColors.primary : AppColors.border),
          ),
          child: SwitchListTile(
            value: enabled,
            onChanged: onEnabled,
            activeThumbColor: AppColors.primary,
            secondary: Icon(Icons.add_moderator_outlined, color: AppColors.primary),
            title: Text('دسترسی بیشتر برای این کاربر', style: AppTypography.bodySemiBold),
            subtitle: Text(
              enabled
                  ? (added == 0
                      ? 'دسترسی‌هایی را که علاوه بر نقش «${role.name}» لازم است تیک بزنید.'
                      : '$added دسترسی علاوه بر نقش «${role.name}» داده می‌شود.')
                  : 'بدون تغییر نقش، فقط به همین کاربر دسترسی‌های اضافه بدهید.',
              style: AppTypography.caption.copyWith(color: AppColors.textSecondary),
            ),
          ),
        ),
        if (enabled) ...[
          const SizedBox(height: 10),
          for (final group in Permissions.groups.entries) ...[
            _PermissionGroup(
              title: group.key,
              codes: group.value,
              granted: extras,
              inherited: role.permissions,
              enabled: true,
              onToggle: onToggle,
              onToggleAll: (on) => onToggleAll(
                group.value.where((c) => !role.permissions.contains(c)).toList(),
                on,
              ),
            ),
            const SizedBox(height: 8),
          ],
        ],
      ],
    );
  }
}

/// Permissions of [role] as small chips, for previewing a role choice.
class RolePermissionSummary extends StatelessWidget {
  const RolePermissionSummary({super.key, required this.role});

  final RoleRecord role;

  @override
  Widget build(BuildContext context) {
    final granted = [
      for (final code in Permissions.all.keys)
        if (role.permissions.contains(code)) code,
    ];
    return Container(
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: AppColors.input,
        borderRadius: AppRadius.input,
        border: Border.all(color: AppColors.border),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text(
            'دسترسی‌های نقش «${role.name}» (${granted.length} از ${Permissions.all.length})',
            style: AppTypography.caption.copyWith(color: AppColors.textSecondary),
          ),
          const SizedBox(height: 8),
          if (granted.isEmpty)
            Text(
              'فقط مشاهده داشبورد، مشتریان و نرخ‌ها؛ هیچ عملیاتی مجاز نیست.',
              style: AppTypography.caption,
            )
          else
            Wrap(
              spacing: 6,
              runSpacing: 6,
              children: [
                for (final code in granted)
                  GfStatusBadge(label: Permissions.all[code]!, color: AppColors.primary, compact: true),
              ],
            ),
        ],
      ),
    );
  }
}

/// Sets a new password for [user] (also lifts a lockout).
class UserPasswordDialog extends StatefulWidget {
  const UserPasswordDialog({super.key, required this.user});

  final UserRecord user;

  static Future<void> show(BuildContext context, UserRecord user) {
    return showDialog<void>(
      context: context,
      builder: (_) => ChangeNotifierProvider.value(
        value: context.read<AppSession>(),
        child: UserPasswordDialog(user: user),
      ),
    );
  }

  @override
  State<UserPasswordDialog> createState() => _UserPasswordDialogState();
}

class _UserPasswordDialogState extends State<UserPasswordDialog> {
  final _password = TextEditingController();
  final _repeat = TextEditingController();
  bool _saving = false;

  @override
  void dispose() {
    _password.dispose();
    _repeat.dispose();
    super.dispose();
  }

  Future<void> _save() async {
    final problem = passwordProblem(_password.text, _repeat.text);
    if (problem != null) {
      GfToast.error(context, problem);
      return;
    }
    final s = context.read<AppSession>();
    setState(() => _saving = true);
    final done = await runAction<bool>(
      context,
      () async {
        await s.services.users.resetPassword(widget.user.id, _password.text, s.actor);
        return true;
      },
      success: 'رمز عبور «${widget.user.displayName}» تغییر کرد.',
    );
    if (!mounted) return;
    setState(() => _saving = false);
    if (done == true) Navigator.of(context).pop();
  }

  @override
  Widget build(BuildContext context) {
    final u = widget.user;
    return GfDialogShell(
      icon: Icons.password_rounded,
      iconColor: AppColors.primary,
      title: 'تعیین رمز جدید',
      subtitle: '${u.displayName} — نام ورود: ${u.username}',
      cancelLabel: 'انصراف',
      onCancel: () => Navigator.of(context).pop(),
      primaryLabel: 'ذخیره رمز',
      primaryIcon: Icons.save_outlined,
      onPrimary: _save,
      saving: _saving,
      maxWidth: 460,
      body: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          PasswordField(controller: _password, label: 'رمز جدید', hint: 'حداقل ۶ کاراکتر', autofocus: true),
          const SizedBox(height: 14),
          PasswordField(controller: _repeat, label: 'تکرار رمز جدید', onSubmitted: (_) => _save()),
          const SizedBox(height: 14),
          const DialogInfoBanner(
            message: 'با ذخیره، رمز قبلی دیگر کار نمی‌کند و اگر حساب به‌خاطر تلاش‌های ناموفق قفل شده باشد، باز می‌شود.',
          ),
        ],
      ),
    );
  }
}

// -------------------------------------------------------------------- role

/// Creates a role (optionally pre-filled from [copyOf]) or edits [existing]:
/// its name and a grouped checklist of permissions.
class RoleEditDialog extends StatefulWidget {
  const RoleEditDialog({super.key, this.existing, this.copyOf});

  final RoleRecord? existing;
  final RoleRecord? copyOf;

  static Future<void> show(BuildContext context, {RoleRecord? existing, RoleRecord? copyOf}) {
    return showDialog<void>(
      context: context,
      builder: (_) => ChangeNotifierProvider.value(
        value: context.read<AppSession>(),
        child: RoleEditDialog(existing: existing, copyOf: copyOf),
      ),
    );
  }

  @override
  State<RoleEditDialog> createState() => _RoleEditDialogState();
}

class _RoleEditDialogState extends State<RoleEditDialog> {
  late final _name = TextEditingController(
    text: widget.existing?.name ?? (widget.copyOf == null ? '' : '${widget.copyOf!.name} (کپی)'),
  );
  late final Set<String> _granted = {...?(widget.existing ?? widget.copyOf)?.permissions};
  bool _saving = false;

  bool get _locked => widget.existing?.isAdmin ?? false;

  @override
  void dispose() {
    _name.dispose();
    super.dispose();
  }

  void _toggle(String code, bool on) => setState(() => on ? _granted.add(code) : _granted.remove(code));

  void _toggleGroup(List<String> codes, bool on) =>
      setState(() => on ? _granted.addAll(codes) : _granted.removeAll(codes));

  Future<void> _save() async {
    final s = context.read<AppSession>();
    final existing = widget.existing;
    setState(() => _saving = true);
    final done = await runAction<bool>(
      context,
      () async {
        if (existing == null) {
          await s.services.users.createRole(name: _name.text, permissions: _granted, actor: s.actor);
        } else {
          await s.services.users.updateRole(existing.id, name: _name.text, permissions: _granted, actor: s.actor);
        }
        return true;
      },
      success: existing == null ? 'نقش «${_name.text.trim()}» ساخته شد.' : 'نقش و دسترسی‌هایش ذخیره شد.',
    );
    if (!mounted) return;
    setState(() => _saving = false);
    if (done == true) Navigator.of(context).pop();
  }

  @override
  Widget build(BuildContext context) {
    final existing = widget.existing;
    final total = Permissions.all.length;
    return GfDialogShell(
      icon: existing == null ? Icons.add_moderator_outlined : Icons.admin_panel_settings_outlined,
      iconColor: AppColors.primary,
      title: existing == null ? 'نقش جدید' : 'ویرایش نقش — ${existing.name}',
      subtitle: 'دسترسی‌هایی را که کاربران این نقش باید داشته باشند انتخاب کنید.',
      cancelLabel: 'انصراف',
      onCancel: () => Navigator.of(context).pop(),
      primaryLabel: existing == null ? 'ساختن نقش' : 'ذخیره',
      primaryIcon: Icons.save_outlined,
      onPrimary: _save,
      saving: _saving,
      maxWidth: 640,
      maxHeight: 820,
      body: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          GfTextField(
            label: 'نام نقش',
            hint: 'مثلاً صندوقدار شیفت شب',
            prefixIcon: Icons.badge_outlined,
            controller: _name,
            required: true,
            autofocus: existing == null,
          ),
          const SizedBox(height: 14),
          if (_locked) ...[
            const DialogInfoBanner(
              message: 'نقش مدیر همیشه همه دسترسی‌ها را دارد تا همیشه کسی بتواند برنامه را مدیریت کند. فقط نامش قابل تغییر است.',
            ),
            const SizedBox(height: 14),
          ] else if (existing != null && existing.userCount > 0) ...[
            DialogInfoBanner(
              message: 'تغییرات بلافاصله برای ${existing.userCount} کاربرِ دارای این نقش اعمال می‌شود.',
              tone: DialogBannerTone.warning,
            ),
            const SizedBox(height: 14),
          ],
          Row(
            children: [
              Expanded(
                child: Text(
                  'دسترسی‌ها (${_granted.length} از $total)',
                  style: AppTypography.label,
                ),
              ),
              if (!_locked) ...[
                GfSecondaryButton(
                  label: 'انتخاب همه',
                  icon: Icons.done_all_rounded,
                  compact: true,
                  onPressed: () => _toggleGroup(Permissions.all.keys.toList(), true),
                ),
                const SizedBox(width: 8),
                GfSecondaryButton(
                  label: 'هیچ‌کدام',
                  icon: Icons.remove_done_rounded,
                  compact: true,
                  onPressed: () => _toggleGroup(Permissions.all.keys.toList(), false),
                ),
              ],
            ],
          ),
          const SizedBox(height: 6),
          for (final group in Permissions.groups.entries) ...[
            _PermissionGroup(
              title: group.key,
              codes: group.value,
              granted: _granted,
              enabled: !_locked,
              onToggle: _toggle,
              onToggleAll: (on) => _toggleGroup(group.value, on),
            ),
            const SizedBox(height: 10),
          ],
        ],
      ),
    );
  }
}

class _PermissionGroup extends StatelessWidget {
  const _PermissionGroup({
    required this.title,
    required this.codes,
    required this.granted,
    required this.enabled,
    required this.onToggle,
    required this.onToggleAll,
    this.inherited = const {},
  });

  final String title;
  final List<String> codes;
  final Set<String> granted;
  final bool enabled;
  final void Function(String code, bool on) onToggle;
  final ValueChanged<bool> onToggleAll;

  /// Codes that come from elsewhere (the user's role): shown checked and
  /// not toggleable.
  final Set<String> inherited;

  @override
  Widget build(BuildContext context) {
    bool has(String code) => granted.contains(code) || inherited.contains(code);
    final count = codes.where(has).length;
    final all = count == codes.length;
    final groupEnabled = enabled && codes.any((c) => !inherited.contains(c));
    return Container(
      clipBehavior: Clip.antiAlias,
      decoration: BoxDecoration(
        color: AppColors.card,
        borderRadius: AppRadius.input,
        border: Border.all(color: AppColors.border),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Material(
            color: AppColors.primary.withValues(alpha: 0.06),
            child: InkWell(
              onTap: groupEnabled ? () => onToggleAll(!all) : null,
              child: Padding(
                padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
                child: Row(
                  children: [
                    Checkbox(
                      tristate: true,
                      value: all ? true : (count == 0 ? false : null),
                      activeColor: AppColors.primary,
                      onChanged: groupEnabled ? (_) => onToggleAll(!all) : null,
                    ),
                    Expanded(child: Text(title, style: AppTypography.bodySemiBold)),
                    Text(
                      '$count / ${codes.length}',
                      style: AppTypography.caption.copyWith(color: AppColors.textSecondary),
                    ),
                    const SizedBox(width: 8),
                  ],
                ),
              ),
            ),
          ),
          for (final code in codes)
            Builder(builder: (context) {
              final locked = !enabled || inherited.contains(code);
              return InkWell(
                onTap: locked ? null : () => onToggle(code, !granted.contains(code)),
                child: Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
                  child: Row(
                    children: [
                      Checkbox(
                        value: has(code),
                        activeColor: AppColors.primary,
                        onChanged: locked ? null : (v) => onToggle(code, v ?? false),
                      ),
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(Permissions.all[code]!, style: AppTypography.bodyMedium),
                            if (Permissions.hints[code] case final hint?)
                              Text(hint, style: AppTypography.caption.copyWith(color: AppColors.textSecondary)),
                          ],
                        ),
                      ),
                      if (inherited.contains(code))
                        Padding(
                          padding: const EdgeInsetsDirectional.only(end: 8),
                          child: GfStatusBadge(label: 'از نقش', color: AppColors.textMuted, compact: true),
                        ),
                    ],
                  ),
                ),
              );
            }),
        ],
      ),
    );
  }
}
