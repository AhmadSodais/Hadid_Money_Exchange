import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../../core/widgets/gf_confirm_dialog.dart';

/// Ends the current login and shows the login page again. Provided above
/// the app by the root widget.
final class SignOut {
  const SignOut(this._run);

  final Future<void> Function() _run;

  Future<void> call() => _run();
}

enum SessionAction {
  /// Back to the login page at once so another user can sign in.
  switchUser,

  /// Sign out after confirmation.
  logout,
}

Future<void> runSessionAction(BuildContext context, SessionAction action) async {
  final signOut = context.read<SignOut>();
  if (action == SessionAction.logout) {
    final confirmed = await GfConfirmDialog.show(
      context,
      title: 'خروج از حساب',
      message: 'آیا می‌خواهید از حساب خود خارج شوید؟ برای ورود دوباره، نام کاربری و رمز عبور لازم است.',
      confirmLabel: 'خروج',
      cancelLabel: 'انصراف',
    );
    if (!confirmed) return;
  }
  await signOut();
}
