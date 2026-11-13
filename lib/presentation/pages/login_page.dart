import 'package:easy_localization/easy_localization.dart' hide TextDirection;
import 'package:flutter/material.dart';

import '../../application/security_service.dart';
import '../../core/theme/app_colors.dart';
import '../../core/theme/app_typography.dart';
import '../../core/widgets/gf_button.dart';
import '../../core/widgets/gf_text_field.dart';
import '../../domain/errors/domain_errors.dart';
import '../../domain/security/permissions.dart';
import '../widgets/auth_screen_frame.dart';

/// Sign-in screen shown at every launch and after signing out or choosing
/// another user. There is no sign-up; only existing accounts can enter.
class LoginPage extends StatefulWidget {
  const LoginPage({super.key, required this.security, required this.onSignedIn});

  final SecurityService security;
  final Future<void> Function(Actor actor) onSignedIn;

  @override
  State<LoginPage> createState() => _LoginPageState();
}

class _LoginPageState extends State<LoginPage> {
  final _username = TextEditingController();
  final _password = TextEditingController();
  final _passwordFocus = FocusNode();
  bool _obscure = true;
  bool _busy = false;
  String? _error;

  @override
  void dispose() {
    _username.dispose();
    _password.dispose();
    _passwordFocus.dispose();
    super.dispose();
  }

  Future<void> _submit() async {
    if (_busy) return;
    final username = _username.text.trim();
    final password = _password.text;
    if (username.isEmpty || password.isEmpty) {
      setState(() => _error = 'login.required'.tr());
      return;
    }
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      final actor = await widget.security.login(username, password);
      await widget.onSignedIn(actor);
    } on DomainError catch (e) {
      if (!mounted) return;
      _password.clear();
      setState(() => _error = e.message);
      _passwordFocus.requestFocus();
    } catch (e, st) {
      debugPrint('Login failed: $e\n$st');
      if (!mounted) return;
      setState(() => _error = 'login.failed'.tr());
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    return AuthScreenFrame(
      emblemIcon: Icons.person_rounded,
      cardChildren: [
        AuthBadge(label: 'login.badge'.tr(), icon: Icons.verified_user_outlined, tone: AppColors.primary),
        const SizedBox(height: 14),
        AuthHeadline(title: 'login.title'.tr(), message: 'login.message'.tr()),
        const SizedBox(height: 26),
        AuthSectionDivider(label: 'login.sectionTitle'.tr()),
        const SizedBox(height: 18),
        GfTextField(
          controller: _username,
          label: 'login.username'.tr(),
          hint: 'login.usernameHint'.tr(),
          prefixIcon: Icons.person_outline_rounded,
          autofocus: true,
          enabled: !_busy,
          textInputAction: TextInputAction.next,
          onSubmitted: (_) => _passwordFocus.requestFocus(),
        ),
        const SizedBox(height: 14),
        GfTextField(
          controller: _password,
          focusNode: _passwordFocus,
          label: 'login.password'.tr(),
          hint: 'login.passwordHint'.tr(),
          prefixIcon: Icons.lock_outline_rounded,
          obscureText: _obscure,
          enabled: !_busy,
          suffix: _VisibilityToggle(
            obscure: _obscure,
            onTap: () => setState(() => _obscure = !_obscure),
          ),
          onSubmitted: (_) => _submit(),
        ),
        AnimatedSize(
          duration: const Duration(milliseconds: 220),
          curve: Curves.easeOutCubic,
          alignment: Alignment.topCenter,
          child: _error == null
              ? const SizedBox(width: double.infinity)
              : Padding(
                  padding: const EdgeInsets.only(top: 14),
                  child: _ErrorBanner(message: _error!),
                ),
        ),
        const SizedBox(height: 22),
        GfPrimaryButton(
          label: 'login.submit'.tr(),
          icon: Icons.login_rounded,
          expanded: true,
          isLoading: _busy,
          onPressed: _submit,
        ),
      ],
    );
  }
}

class _VisibilityToggle extends StatelessWidget {
  const _VisibilityToggle({required this.obscure, required this.onTap});

  final bool obscure;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return Tooltip(
      message: (obscure ? 'login.showPassword' : 'login.hidePassword').tr(),
      child: InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(8),
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
          child: Icon(
            obscure ? Icons.visibility_outlined : Icons.visibility_off_outlined,
            size: 18,
            color: AppColors.textMuted,
          ),
        ),
      ),
    );
  }
}

class _ErrorBanner extends StatelessWidget {
  const _ErrorBanner({required this.message});

  final String message;

  @override
  Widget build(BuildContext context) {
    final tone = AppColors.error;
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
      decoration: BoxDecoration(
        color: tone.withValues(alpha: 0.10),
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: tone.withValues(alpha: 0.30)),
      ),
      child: Row(
        children: [
          Icon(Icons.error_outline_rounded, size: 18, color: tone),
          const SizedBox(width: 8),
          Expanded(
            child: Text(
              message,
              style: AppTypography.localize(AppTypography.caption, context: context).copyWith(
                color: tone,
                fontWeight: FontWeight.w600,
              ),
            ),
          ),
        ],
      ),
    );
  }
}
