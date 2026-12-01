import 'dart:async';
import 'dart:convert';
import 'dart:io';

import '../../core/constants/app_constants.dart';

final class FirebaseConfig {
  /// The server link and Web API key compiled into the app
  /// (`AppConstants.firebaseDatabaseUrl` / `firebaseWebApiKey`). Null while
  /// either value is empty or invalid, so a fresh install never guesses.
  static FirebaseConfig? builtIn() {
    if (AppConstants.firebaseDatabaseUrl.trim().isEmpty ||
        AppConstants.firebaseWebApiKey.trim().isEmpty) {
      return null;
    }
    try {
      return FirebaseConfig.fromServerLink(
        AppConstants.firebaseDatabaseUrl,
        AppConstants.firebaseWebApiKey,
      );
    } on FormatException {
      return null;
    }
  }

  /// Accepts the Realtime Database origin only
  /// (`https://<project>.firebaseio.com` or `.firebasedatabase.app`).
  /// Extra path segments from older installs are ignored.
  factory FirebaseConfig.fromServerLink(String link, String apiKey) {
    final uri = Uri.tryParse(link.trim());
    if (uri == null ||
        uri.scheme != 'https' ||
        uri.host.isEmpty ||
        uri.userInfo.isNotEmpty ||
        uri.hasPort ||
        uri.hasQuery ||
        uri.hasFragment) {
      throw const FormatException('لینک سرور معتبر نیست.');
    }
    return FirebaseConfig(uri.origin, apiKey);
  }

  FirebaseConfig(String databaseUrl, String apiKey)
    : database = Uri.parse(databaseUrl.trim()),
      apiKey = apiKey.trim() {
    final host = database.host;
    if (database.scheme != 'https' ||
        !(host.endsWith('.firebaseio.com') ||
            host.endsWith('.firebasedatabase.app')) ||
        database.hasPort ||
        database.userInfo.isNotEmpty ||
        database.hasQuery ||
        database.hasFragment ||
        (database.path.isNotEmpty && database.path != '/') ||
        !RegExp(r'^[A-Za-z0-9_-]+$').hasMatch(this.apiKey)) {
      throw const FormatException(
        'نشانی سرور یا کلید دسترسی معتبر نیست.',
      );
    }
  }

  final Uri database;
  final String apiKey;

  String get serverLink => database.origin;
}

final class FirebaseFailure implements Exception {
  const FirebaseFailure(
    this.message, {
    this.status,
    this.retryable = false,
    this.showAtSignIn = false,
  });
  final String message;
  final int? status;
  final bool retryable;
  final bool showAtSignIn;

  factory FirebaseFailure.fromSignInResponse(int status, Object? body) {
    final error = body is Map ? body['error'] : null;
    final details = error is Map ? error['details'] : null;
    final reasons = details is List
        ? {for (final detail in details.whereType<Map>()) detail['reason']}
        : const <Object?>{};
    final raw = error is Map ? error['message'] : null;
    final code = raw is String ? raw.split(' ').first : null;
    final String message;
    if (status == 429 || code == 'TOO_MANY_ATTEMPTS_TRY_LATER') {
      message = 'تلاش‌های ورود زیاد بوده است. کمی صبر کنید و دوباره تلاش کنید.';
    } else if (status == 403 ||
        code == 'API_KEY_INVALID' ||
        reasons.contains('API_KEY_INVALID')) {
      message =
          'کلید API نامعتبر است یا اجازهٔ ورود ندارد. تنظیمات لینک سرور را بررسی کنید.';
    } else {
      message = switch (code) {
        'OPERATION_NOT_ALLOWED' || 'CONFIGURATION_NOT_FOUND' =>
          'ورود با ایمیل و رمز عبور در تنظیمات پروژه فعال نیست.',
        'INVALID_EMAIL' => 'نشانی ایمیل معتبر نیست.',
        'EMAIL_NOT_FOUND' ||
        'INVALID_PASSWORD' ||
        'INVALID_LOGIN_CREDENTIALS' ||
        'INVALID_CREDENTIAL' => 'ایمیل یا رمز عبور نادرست است.',
        'USER_DISABLED' => 'این حساب غیرفعال است.',
        _ => 'سرویس ورود در دسترس نیست. دوباره تلاش کنید یا آفلاین وارد شوید.',
      };
    }
    return FirebaseFailure(message, status: status, showAtSignIn: true);
  }

  @override
  String toString() => message;
}

abstract interface class FirebaseRemote {
  FirebaseConfig get config;
  String? get uid;
  Future<String> signIn(String email, String password);
  Future<bool> isEmailVerified();
  Future<({Object? value, String etag})> read();
  Future<void> write(Object? data, String etag);
}

final class FirebaseRest implements FirebaseRemote {
  FirebaseRest(this.config);

  @override
  final FirebaseConfig config;
  String? _uid;
  String? _accountEmail;
  String? _token;
  String? _refresh;
  DateTime? _expires;

  @override
  String? get uid => _uid;

  @override
  Future<String> signIn(String email, String password) async {
    final result = await _request(
      'POST',
      Uri.https(
        'identitytoolkit.googleapis.com',
        '/v1/accounts:signInWithPassword',
        {'key': config.apiKey},
      ),
      body: {'email': email, 'password': password, 'returnSecureToken': true},
    );
    final value = result.value;
    if (value is! Map ||
        value['localId'] is! String ||
        (value['localId'] as String).isEmpty ||
        value['email'] is! String ||
        (value['email'] as String).isEmpty) {
      throw const FirebaseFailure(
        'پاسخ سرویس ورود معتبر نیست.',
        showAtSignIn: true,
      );
    }
    _setTokens(value['idToken'], value['refreshToken'], value['expiresIn']);
    _uid = value['localId'] as String;
    return _accountEmail = value['email'] as String;
  }

  @override
  Future<bool> isEmailVerified() async {
    final lookup = await _request(
      'POST',
      Uri.https('identitytoolkit.googleapis.com', '/v1/accounts:lookup', {
        'key': config.apiKey,
      }),
      body: {'idToken': await _idToken()},
    );
    final account =
        ((lookup.value as Map)['users'] as List?)?.singleOrNull as Map?;
    return account?['localId'] == _uid &&
        account?['email'] == _accountEmail &&
        account?['emailVerified'] == true;
  }

  void _setTokens(Object? token, Object? refresh, Object? seconds) {
    _token = token as String;
    _refresh = refresh as String;
    _expires = DateTime.now().add(
      Duration(seconds: int.parse('$seconds') - 60),
    );
  }

  Future<String> _idToken() async {
    if (_uid == null || _expires == null) {
      throw const FirebaseFailure('ابتدا وارد حساب خود شوید.');
    }
    if (DateTime.now().isAfter(_expires!)) {
      final result = await _request(
        'POST',
        Uri.https('securetoken.googleapis.com', '/v1/token', {
          'key': config.apiKey,
        }),
        form:
            'grant_type=refresh_token&refresh_token=${Uri.encodeQueryComponent(_refresh!)}',
      );
      final value = result.value as Map;
      if (value['user_id'] != _uid) {
        throw const FirebaseFailure(
          'نشست ورود معتبر نیست. دوباره وارد شوید.',
        );
      }
      _setTokens(
        value['id_token'],
        value['refresh_token'],
        value['expires_in'],
      );
    }
    return _token!;
  }

  Future<Uri> _uri(List<String> path) async => config.database.replace(
    pathSegments: path,
    queryParameters: {'auth': await _idToken()},
  );

  /// Canonical path: table keys live directly under `users/{uid}`.
  Future<Uri> _userUri() => _uri(['users', '$_uid.json']);

  Future<Uri> _legacyLedgerUri() => _uri(['users', _uid!, 'ledger.json']);

  Future<Uri> _legacySnapshotUri() =>
      _uri(['users', _uid!, 'hadid', 'ledger_snapshot.json']);

  @override
  Future<({Object? value, String etag})> read() async {
    final current = await _request('GET', await _userUri(), etag: true);
    if (current.etag == null) {
      throw const FirebaseFailure('سرور شناسهٔ نسخه را برنگرداند.');
    }
    if (_hasCloudPayload(current.value)) {
      return (value: current.value, etag: current.etag!);
    }
    // One-time bridges for older layouts until the next push rewrites them.
    for (final uri in [await _legacyLedgerUri(), await _legacySnapshotUri()]) {
      try {
        final legacy = await _request('GET', uri, etag: true);
        if (_hasCloudPayload(legacy.value)) {
          return (value: legacy.value, etag: current.etag!);
        }
      } on FirebaseFailure {
        // Missing legacy path is normal for new installs.
      }
    }
    return (value: current.value, etag: current.etag!);
  }

  static bool _hasCloudPayload(Object? value) {
    if (value is! Map) return false;
    if (value['format'] != null) return true;
    final ledger = value['ledger'];
    return ledger is Map && ledger['format'] != null;
  }

  @override
  Future<void> write(Object? data, String etag) async {
    await _request(
      data == null ? 'DELETE' : 'PUT',
      await _userUri(),
      body: data,
      match: etag,
      discardBody: true,
    );
    if (data != null) {
      for (final uri in [await _legacyLedgerUri(), await _legacySnapshotUri()]) {
        try {
          await _request('DELETE', uri, discardBody: true);
        } on FirebaseFailure {
          // Old path may already be empty; table keys under uid are canonical.
        }
      }
    }
  }

  Future<({Object? value, String? etag})> _request(
    String method,
    Uri uri, {
    Object? body,
    String? form,
    String? match,
    bool etag = false,
    bool discardBody = false,
  }) async {
    const timeout = Duration(seconds: 25);
    final isAuth = uri.host == 'identitytoolkit.googleapis.com';
    final client = HttpClient()..connectionTimeout = timeout;
    try {
      return await (() async {
        final request = await client.openUrl(method, uri);
        request.followRedirects = false;
        if (etag) request.headers.set('X-Firebase-ETag', 'true');
        if (match != null) request.headers.set('If-Match', match);
        if (form != null) {
          request.headers.contentType = ContentType(
            'application',
            'x-www-form-urlencoded',
          );
          request.write(form);
        } else if (method == 'POST' || method == 'PUT') {
          request.headers.contentType = ContentType.json;
          request.add(utf8.encode(jsonEncode(body)));
        }
        final response = await request.close();
        final code = response.statusCode;
        if (code < 200 || code >= 300) {
          if (isAuth) {
            Object? payload;
            try {
              payload = jsonDecode(await utf8.decoder.bind(response).join());
            } on FormatException {
              // Some proxies return an HTML error. The status still applies.
            }
            throw FirebaseFailure.fromSignInResponse(code, payload);
          }
          final message = switch (code) {
            412 => 'نسخهٔ ابری تغییر کرده است.',
            401 ||
            403 => 'دسترسی به سرور رد شد. حساب و تنظیمات سرور را بررسی کنید.',
            413 => 'حجم نسخه پشتیبان از محدودیت سرور بیشتر است.',
            _ => 'درخواست به سرور ناموفق بود (کد $code).',
          };
          throw FirebaseFailure(
            message,
            status: code,
            retryable: code == 408 || code == 429 || code >= 500,
          );
        }
        if (discardBody) {
          await response.drain<void>();
          return (value: null, etag: null);
        }
        final content = await utf8.decoder.bind(response).join();
        return (
          value: jsonDecode(content),
          etag: response.headers.value('etag'),
        );
      })().timeout(timeout);
    } on TimeoutException {
      throw FirebaseFailure(
        'زمان ارتباط با سرور به پایان رسید.',
        retryable: true,
        showAtSignIn: isAuth,
      );
    } on IOException {
      throw FirebaseFailure(
        'ارتباط با سرور برقرار نشد. اتصال اینترنت را بررسی کنید.',
        retryable: true,
        showAtSignIn: isAuth,
      );
    } finally {
      client.close(force: true);
    }
  }
}
