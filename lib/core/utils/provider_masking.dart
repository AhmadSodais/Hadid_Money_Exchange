/// Keeps the name of the cloud provider (and its host names) out of anything a
/// user can read: toasts, banners, history rows and console logs.
///
/// The server link is a business secret, so any text that could carry the
/// provider's name or one of its addresses goes through this before it is
/// shown or printed.
String hideProviderName(String text) {
  return text
      .replaceAll(
        RegExp(
          r'(https?://)?[\w.-]*(firebaseio\.com|firebasedatabase\.app|googleapis\.com)\S*',
          caseSensitive: false,
        ),
        'server',
      )
      .replaceAll(RegExp(r'فایر\s?بیس'), 'سرور')
      .replaceAll(RegExp(r'firebase\w*', caseSensitive: false), 'سرور');
}
