import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../../application/firebase_sync.dart';
import '../../application/security_service.dart';
import '../../core/widgets/widgets.dart';
import '../../infrastructure/sync/firebase_rest.dart';
import '../session/app_session.dart';
import 'exchange_ui.dart';
import 'settings_kit.dart';
import 'user_dialogs.dart' show PasswordField;

/// Server link and access key. Both are secrets, so the fields stay hidden
/// until the eye icon is pressed. Lives behind the "سیستم" password.
class FirebaseSyncCard extends StatefulWidget {
  const FirebaseSyncCard({super.key, required this.metrics});

  final SettingsMetrics metrics;

  @override
  State<FirebaseSyncCard> createState() => _FirebaseSyncCardState();
}

class _FirebaseSyncCardState extends State<FirebaseSyncCard> {
  final _url = TextEditingController();
  final _key = TextEditingController();

  @override
  void initState() {
    super.initState();
    final config = context.read<FirebaseSync>().config;
    if (config != null) {
      _url.text = config.serverLink;
      _key.text = config.apiKey;
    }
  }

  @override
  void dispose() {
    for (final controller in [_url, _key]) {
      controller.dispose();
    }
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final sync = context.watch<FirebaseSync>();
    final actor = context.watch<AppSession>().actor;
    final connection = sync.config;
    final canConfigure = actor.userId == SecurityService.ownerUserId;
    final busy = sync.busy;
    final editable = canConfigure && !busy;
    return SettingsSectionCard(
      icon: Icons.cloud_outlined,
      title: 'لینک سرور',
      padding: widget.metrics.cardPadding,
      actions: [
        if (sync.signedIn)
          GfSecondaryButton(
            label: 'خروج از سرور',
            icon: Icons.logout,
            onPressed: busy ? null : () => runAction(context, () => sync.signOut(actor)),
          ),
        GfSecondaryButton(
          label: 'بازگشت به پیش‌فرض',
          icon: Icons.restart_alt,
          // Without a built-in link, resetting would remove the only way to
          // sign in again, so it stays disabled.
          onPressed: !editable || connection == null || FirebaseConfig.builtIn() == null
              ? null
              : () async {
                  await runAction(context, () => sync.reset(actor));
                  if (mounted && sync.config == null) {
                    _url.clear();
                    _key.clear();
                  }
                },
        ),
        GfPrimaryButton(
          label: 'ذخیره',
          icon: Icons.save_outlined,
          isLoading: busy,
          onPressed: !editable
              ? null
              : () => runAction(
                    context,
                    () => sync.configure(actor, FirebaseConfig.fromServerLink(_url.text, _key.text)),
                    success: 'لینک سرور ذخیره شد.',
                  ),
        ),
      ],
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          SettingsStatusLine(
            icon: sync.signedIn ? Icons.verified_user_outlined : Icons.person_outline,
            label: 'حساب سرور',
            value: sync.signedIn ? '\u200e${sync.email}\u200e' : 'وارد نشده',
            ok: sync.signedIn,
          ),
          SizedBox(height: widget.metrics.fieldGap),
          AbsorbPointer(
            absorbing: !editable,
            child: Opacity(
              opacity: editable ? 1 : 0.55,
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  PasswordField(controller: _url, label: 'لینک سرور'),
                  SizedBox(height: widget.metrics.fieldGap),
                  PasswordField(controller: _key, label: 'کلید دسترسی سرور'),
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }
}
