/// Owner login for Hadid / GlassFlow. There is no sign-up: only this account
/// and the staff accounts created in Settings → «کاربران و نقش‌ها» can sign in.
///
/// These values are written to the owner account only while it has no
/// password yet (fresh install or upgrade). Changing them afterwards does not
/// change an existing password.
abstract final class AuthorizedLogin {
  static const String ownerUsername = 'admin';
  static const String ownerPassword = 'Hadid@2026';
}
