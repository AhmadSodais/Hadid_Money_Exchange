import 'package:easy_localization/easy_localization.dart' hide TextDirection;
import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../../application/firebase_sync.dart';
import '../../core/utils/provider_masking.dart';
import '../../core/theme/app_colors.dart';
import '../../core/theme/app_typography.dart';
import '../../core/widgets/gf_button.dart';
import '../../core/widgets/gf_text_field.dart';
import '../../domain/errors/domain_errors.dart';
import '../../domain/security/permissions.dart';
import '../../infrastructure/sync/firebase_rest.dart';
import '../providers/device_authorization_provider.dart';
import '../widgets/auth_screen_frame.dart';

/// Signs in with the Firebase email and password. A correct pair opens the
/// app; the device itself is already vetted by the MAC check before this
/// screen is reachable.
class LoginPage extends StatefulWidget {
  const LoginPage({
    super.key,
    required this.firebase,
    required this.onSignedIn,
  });

  final FirebaseSync firebase;
  final Future<void> Function(Actor actor) onSignedIn;

  @override
  State<LoginPage> createState() => _LoginPageState();
}

class _LoginPageState extends State<LoginPage> {
  /// Taller, rounder fields than the shared default for the sign-in card.
  static const double _fieldHeight = 54;
  static const BorderRadius _fieldRadius = BorderRadius.all(Radius.circular(16));

  final _email = TextEditingController();
  final _password = TextEditingController();
  final _emailFocus = FocusNode();
  final _passwordFocus = FocusNode();
  bool _obscure = true;
  bool _busy = false;
  String? _error;

  @override
  void dispose() {
    _email.dispose();
    _password.dispose();
    _emailFocus.dispose();
    _passwordFocus.dispose();
    super.dispose();
  }

  Future<void> _submit() async {
    if (_busy) return;
    final email = _email.text.trim();
    final password = _password.text;
    if (email.isEmpty || password.isEmpty) {
      setState(() => _error = 'ایمیل و رمز عبور را وارد کنید.');
      return;
    }
    if (!email.contains('@')) {
      setState(() => _error = 'ایمیل واردشده معتبر نیست.');
      return;
    }
    await _signIn(() => widget.firebase.signIn(email, password));
  }

  /// Opens the account that last signed in online on this PC, without the
  /// internet and without typing a password. Allowed only on an authorized
  /// device (MAC address) once an online sign-in has happened here.
  Future<void> _submitOffline() async {
    if (_busy) return;
    if (!context.read<DeviceAuthorizationProvider>().isAuthorized) {
      setState(() => _error = 'این دستگاه مجاز نیست.');
      return;
    }
    await _signIn(widget.firebase.signInOffline);
  }

  Future<void> _signIn(Future<Actor> Function() signIn) async {
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      final actor = await signIn();
      if (mounted) await widget.onSignedIn(actor);
    } on FirebaseFailure catch (e) {
      if (!mounted) return;
      _password.clear();
      setState(
        () => _error = e.showAtSignIn
            ? e.message
            : 'ورود انجام نشد. اتصال اینترنت را بررسی کنید و دوباره تلاش کنید.',
      );
    } on DomainError catch (e) {
      if (!mounted) return;
      _password.clear();
      setState(() => _error = e.message);
      _passwordFocus.requestFocus();
    } catch (e) {
      debugPrint('[Hadid auth] Could not open the app (${e.runtimeType}).');
      if (!mounted) return;
      setState(() => _error = 'login.failed'.tr());
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }
  @override
  Widget build(BuildContext context) {
    final deviceAuthorized = context.watch<DeviceAuthorizationProvider>().isAuthorized;
    final signedInBefore = widget.firebase.canSignInOffline;
    return AuthScreenFrame(
      emblemIcon: Icons.person_rounded,
      showBranding: false,
      cardChildren: [
        AuthBadge(
          label: 'login.badge'.tr(),
          icon: Icons.verified_user_outlined,
          tone: AppColors.primary,
        ),
        const SizedBox(height: 14),
        AuthHeadline(title: 'login.title'.tr()),
        const SizedBox(height: 26),
        AuthSectionDivider(label: 'login.sectionTitle'.tr()),
        const SizedBox(height: 20),
        GfTextField(
          controller: _email,
          focusNode: _emailFocus,
          label: 'ایمیل',
          hint: 'ایمیل خود را وارد کنید',
          prefixIcon: Icons.email_outlined,
          keyboardType: TextInputType.emailAddress,
          height: _fieldHeight,
          borderRadius: _fieldRadius,
          autofocus: true,
          enabled: !_busy,
          textInputAction: TextInputAction.next,
          onSubmitted: (_) => _passwordFocus.requestFocus(),
        ),
        const SizedBox(height: 18),
        GfTextField(
          controller: _password,
          focusNode: _passwordFocus,
          label: 'login.password'.tr(),
          hint: 'login.passwordHint'.tr(),
          prefixIcon: Icons.lock_outline_rounded,
          obscureText: _obscure,
          height: _fieldHeight,
          borderRadius: _fieldRadius,
          enabled: !_busy,
          suffixIconWidget: _VisibilityToggle(
            obscure: _obscure,
            onTap: () => setState(() => _obscure = !_obscure),
          ),
          textInputAction: TextInputAction.done,
          onSubmitted: (_) => _submit(),
        ),
        AnimatedSize(
          duration: const Duration(milliseconds: 220),
          curve: Curves.easeOutCubic,
          alignment: Alignment.topCenter,
          child: _error == null
              ? const SizedBox(width: double.infinity)
              : Padding(
                  padding: const EdgeInsets.only(top: 16),
                  child: _ErrorBanner(message: _error!),
                ),
        ),
        const SizedBox(height: 24),
        GfPrimaryButton(
          label: 'ورود',
          icon: Icons.login_rounded,
          expanded: true,
          isLoading: _busy,
          onPressed: _busy ? null : _submit,
        ),
        const SizedBox(height: 12),
        GfSecondaryButton(
          label: 'ادامه در حالت آفلاین',
          icon: Icons.cloud_off_rounded,
          expanded: true,
          onPressed: (_busy || !signedInBefore || !deviceAuthorized)
              ? null
              : _submitOffline,
        ),
        if (!signedInBefore)
          Padding(
            padding: const EdgeInsets.only(top: 10),
            child: Text(
              'حالت آفلاین پس از یک بار ورود با اینترنت فعال می‌شود.',
              textAlign: TextAlign.center,
              style: AppTypography.localize(
                AppTypography.caption,
                context: context,
              ).copyWith(color: AppColors.textMuted),
            ),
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
        child: Center(
          widthFactor: 1,
          heightFactor: 1,
          child: Icon(
            obscure ? Icons.visibility_outlined : Icons.visibility_off_outlined,
            size: 20,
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
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
      decoration: BoxDecoration(
        color: tone.withValues(alpha: 0.10),
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: tone.withValues(alpha: 0.30)),
      ),
      child: Row(
        children: [
          Icon(Icons.error_outline_rounded, size: 18, color: tone),
          const SizedBox(width: 8),
          Expanded(
            child: Text(
              hideProviderName(message),
              style: AppTypography.localize(
                AppTypography.caption,
                context: context,
              ).copyWith(color: tone, fontWeight: FontWeight.w600),
            ),
          ),
        ],
      ),
    );
  }
}
