/// Temporary local-only mode for Hadid Money Exchange.
///
/// While [enabled] is true:
/// - the login / Firebase auth screen is skipped
/// - the app opens directly as the local owner account
/// - cloud sync stays off; all data is kept in the local SQLite database
/// - device MAC authorization is not enforced
///
/// Flip to `false` when cloud login and sync should be restored.
abstract final class AppOfflineMode {
  static const bool enabled = true;
}
