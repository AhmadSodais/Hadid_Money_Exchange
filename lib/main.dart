import 'dart:async';

import 'package:easy_localization/easy_localization.dart' hide TextDirection;
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:go_router/go_router.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import 'package:persian_datetime_picker/persian_datetime_picker.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'application/app_services.dart';
import 'application/app_update_check.dart';
import 'application/firebase_sync.dart';
import 'application/security_service.dart';
import 'core/utils/provider_masking.dart';
import 'core/constants/app_constants.dart';
import 'core/routing/app_router.dart';
import 'core/security/app_offline_mode.dart';
import 'core/security/authorized_login.dart';
import 'core/snackbar/snackbar_viewmodel.dart';
import 'core/theme/app_colors.dart';
import 'core/theme/app_theme.dart';
import 'core/theme/app_typography.dart';
import 'core/theme/day_night_transition.dart';
import 'core/utils/app_calendar.dart';
import 'core/utils/gf_scale.dart';
import 'core/utils/shamsi_dates.dart';
import 'core/utils/window_title_bar.dart';
import 'core/widgets/gf_scroll_behavior.dart';
import 'core/widgets/gf_shamsi_date_field.dart';
import 'core/widgets/gf_snackbar.dart';
import 'core/widgets/gf_toast.dart';
import 'domain/security/permissions.dart';
import 'presentation/pages/login_page.dart';
import 'presentation/providers/app_lock_provider.dart';
import 'presentation/providers/app_settings_provider.dart';
import 'presentation/providers/device_authorization_provider.dart';
import 'presentation/session/app_session.dart';
import 'presentation/session/sign_out.dart';
import 'presentation/widgets/app_entry_loading_page.dart';
import 'presentation/widgets/app_lock_gate.dart';
import 'presentation/widgets/device_auth_gate.dart';
import 'presentation/widgets/full_screen_shortcut_host.dart';

bool _isWindowsKeyboardGlitch(Object error) {
  final text = error.toString();
  return text.contains('keysPressed') ||
      text.contains('RawKeyDownEvent') ||
      text.contains('RawKeyUpEvent') ||
      text.contains('KeyDownEvent') ||
      text.contains('KeyUpEvent') ||
      text.contains('Unable to parse JSON message') ||
      text.contains('The document is empty');
}

void _installWindowsKeyboardGuards() {
  final previousOnError = FlutterError.onError;
  FlutterError.onError = (details) {
    if (_isWindowsKeyboardGlitch(details.exception)) return;
    previousOnError?.call(details);
  };

  final previousPlatformOnError = PlatformDispatcher.instance.onError;
  PlatformDispatcher.instance.onError = (error, stack) {
    if (_isWindowsKeyboardGlitch(error)) return true;
    return previousPlatformOnError?.call(error, stack) ?? false;
  };
}

void _scheduleAutoExcelExport(AppServices services) {
  Future<void> check() async {
    try {
      await services.transfer.autoExportIfDue();
    } catch (e, st) {
      debugPrint('Auto Excel export failed: $e\n$st');
    }
  }

  unawaited(check());
  Timer.periodic(const Duration(minutes: 15), (_) => check());
}

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  // Logs and error dumps never carry the cloud provider's name or addresses.
  debugPrint = (String? message, {int? wrapWidth}) =>
      debugPrintThrottled(message == null ? null : hideProviderName(message), wrapWidth: wrapWidth);
  _installWindowsKeyboardGuards();
  ShamsiDates.bindPicker(GfShamsiDatePicker.show);
  EasyLocalization.logger.enableBuildModes = const [];
  await EasyLocalization.ensureInitialized();
  final prefs = await SharedPreferences.getInstance();
  await prefs.remove('locale');
  AppCalendar.apply(AppCalendarType.solar);
  AppServices? services;
  String? startupError;
  String? startupWarning;
  int? restoreUserId;
  try {
    final support = await getApplicationSupportDirectory();
    final opened = await AppServices.open(
      databasePath: p.join(support.path, AppConstants.dataFolderName, 'hadid_exchange.db'),
      backupDirectory: p.join(support.path, AppConstants.backupFolderName),
      excelExportDirectory: p.join(support.path, AppConstants.excelExportFolderName),
    );
    try {
      await opened.backups.autoBackupIfDue();
    } catch (e, st) {
      startupWarning = 'پشتیبان خودکار انجام نشد: $e';
      debugPrint('Auto backup failed: $e\n$st');
    }
    await opened.security.ensureOwnerCredentials(
      username: AuthorizedLogin.ownerUsername,
      password: AuthorizedLogin.ownerPassword,
    );
    // Offline mode always opens as the local owner. Otherwise the signed-in
    // user stays signed in across launches until they sign out or switch user
    // (see _AppRootState._signOut).
    restoreUserId = AppOfflineMode.enabled
        ? SecurityService.ownerUserId
        : prefs.getInt(AppConstants.prefSignedInUserId);
    _scheduleAutoExcelExport(opened);
    services = opened;
  } catch (e, st) {
    startupError = e.toString();
    debugPrint('Database init failed: $e\n$st');
  }

  runApp(
    EasyLocalization(
      supportedLocales: const [Locale('fa')],
      startLocale: const Locale('fa'),
      fallbackLocale: const Locale('fa'),
      path: 'assets/lang',
      saveLocale: false,
      child: MultiProvider(
        providers: [
          ChangeNotifierProvider(create: (_) => DeviceAuthorizationProvider(), lazy: false),
          ChangeNotifierProvider(create: (_) => AppSettingsProvider(prefs)),
          ChangeNotifierProvider(create: (_) => AppLockProvider(prefs)),
          if (services != null)
            ChangeNotifierProvider(
              create: (_) => FirebaseSync(
                services!,
                prefs,
                offlineOnly: AppOfflineMode.enabled,
              ),
              lazy: false,
            ),
          ChangeNotifierProvider(
            create: (_) {
              final vm = SnackbarViewModel();
              GfToast.bind(vm);
              return vm;
            },
          ),
        ],
        child: _AppRoot(
          services: services,
          prefs: prefs,
          restoreUserId: restoreUserId,
          startupError: startupError,
          startupWarning: startupWarning,
        ),
      ),
    ),
  );
}

/// Shows the login page when nobody is signed in. The signed-in user is kept
/// across launches (restored at startup) until they sign out or switch user.
class _AppRoot extends StatefulWidget {
  const _AppRoot({
    required this.services,
    required this.prefs,
    this.restoreUserId,
    this.startupError,
    this.startupWarning,
  });

  /// Null when the database could not be opened; only the error screen is shown.
  final AppServices? services;
  final SharedPreferences prefs;
  /// User id saved by the last sign-in that has not been signed out yet.
  final int? restoreUserId;
  final String? startupError;
  final String? startupWarning;

  @override
  State<_AppRoot> createState() => _AppRootState();
}

class _AppRootState extends State<_AppRoot> {
  static const _entryLoadingDuration = Duration(seconds: 4);

  AppSession? _session;
  GoRouter? _router;
  late String? _startupWarning = widget.startupWarning;
  late final SignOut _signOutAction = SignOut(_signOut);
  late bool _restoring = widget.restoreUserId != null && widget.services != null;

  /// Full-screen branded loading before the main-app entrance animation.
  bool _entryLoading = false;

  /// Bumps whenever the entrance reveal should play from the start.
  int _entranceId = 0;

  @override
  void initState() {
    super.initState();
    final userId = widget.restoreUserId;
    if (_restoring && userId != null) {
      unawaited(_restore(userId));
    } else if (AppOfflineMode.enabled && widget.services != null) {
      _restoring = true;
      unawaited(_restore(SecurityService.ownerUserId));
    }
  }

  Future<void> _waitEntryLoading(DateTime started) async {
    final elapsed = DateTime.now().difference(started);
    if (elapsed < _entryLoadingDuration) {
      await Future<void>.delayed(_entryLoadingDuration - elapsed);
    }
  }

  /// Holds the branded loading page, then reveals the main app with entrance motion.
  Future<void> _presentMain(AppSession session) async {
    final started = DateTime.now();
    setState(() {
      _session = session;
      _router = createAppRouter();
      _restoring = false;
      _entryLoading = true;
    });
    await _waitEntryLoading(started);
    if (!mounted) return;
    setState(() {
      _entryLoading = false;
      _entranceId++;
    });
  }

  /// Reopens the saved session without the login page. If that user is no
  /// longer active (or the record is gone), the saved id is dropped and the
  /// login page is shown instead — except in offline mode, which always
  /// retries as the local owner.
  Future<void> _restore(int userId) async {
    final started = DateTime.now();
    try {
      final session = await AppSession.start(widget.services!, userId);
      if (!mounted) {
        session.dispose();
        return;
      }
      if (AppOfflineMode.enabled) {
        await widget.prefs.setInt(AppConstants.prefSignedInUserId, userId);
      }
      // Keep the entry loading page up for the full 4s, then entrance-reveal.
      setState(() {
        _session = session;
        _router = createAppRouter();
        _restoring = false;
        _entryLoading = true;
      });
      await _waitEntryLoading(started);
      if (!mounted) return;
      setState(() {
        _entryLoading = false;
        _entranceId++;
      });
    } catch (e, st) {
      debugPrint('Session restore failed: $e\n$st');
      if (!AppOfflineMode.enabled) {
        await widget.prefs.remove(AppConstants.prefSignedInUserId);
      }
      if (!mounted) return;
      if (AppOfflineMode.enabled && userId != SecurityService.ownerUserId) {
        unawaited(_restore(SecurityService.ownerUserId));
        return;
      }
      setState(() {
        _restoring = false;
        _entryLoading = false;
      });
    }
  }

  Future<void> _signOut() async {
    if (AppOfflineMode.enabled) return;
    final session = _session;
    final router = _router;
    if (session == null) return;
    context.read<FirebaseSync>().continueOffline();
    try {
      await session.services.security.logout(session.actor);
    } catch (e, st) {
      debugPrint('Logout audit failed: $e\n$st');
    }
    await widget.prefs.remove(AppConstants.prefSignedInUserId);
    if (!mounted) return;
    setState(() {
      _session = null;
      _router = null;
      _startupWarning = null;
      _entryLoading = false;
    });
    // The outgoing app still holds both until this frame has unmounted it.
    WidgetsBinding.instance.addPostFrameCallback((_) {
      router?.dispose();
      session.dispose();
    });
  }

  Future<void> _signIn(Actor actor) async {
    final session = await AppSession.start(widget.services!, actor.userId);
    if (!mounted) {
      session.dispose();
      return;
    }
    await widget.prefs.setInt(AppConstants.prefSignedInUserId, actor.userId);
    await _presentMain(session);
  }

  @override
  Widget build(BuildContext context) {
    final services = widget.services;
    final session = _session;
    if (services == null) {
      return HadidExchangeApp(home: _StartupErrorScreen(error: widget.startupError ?? ''));
    }
    if (session == null && _restoring) {
      // Entry loading while the saved session is being reopened; no login flash.
      return const HadidExchangeApp(home: AppEntryLoadingPage());
    }
    if (session == null) {
      // Offline mode never shows the cloud login screen.
      if (AppOfflineMode.enabled) {
        return HadidExchangeApp(
          home: _restoring
              ? const AppEntryLoadingPage()
              : Scaffold(
                  backgroundColor: AppColors.background,
                  body: Center(
                    child: Text(
                      'ورود محلی برقرار نشد. برنامه را ببندید و دوباره باز کنید.',
                      style: AppTypography.body.copyWith(color: AppColors.textSecondary),
                      textAlign: TextAlign.center,
                    ),
                  ),
                ),
        );
      }
      return HadidExchangeApp(
        home: LoginPage(
          firebase: context.read<FirebaseSync>(),
          onSignedIn: _signIn,
        ),
      );
    }
    if (_entryLoading) {
      return const HadidExchangeApp(home: AppEntryLoadingPage());
    }
    return MultiProvider(
      providers: [
        ChangeNotifierProvider.value(value: session),
        Provider.value(value: _signOutAction),
      ],
      child: _EntranceReveal(
        key: ValueKey(_entranceId),
        enabled: !context.read<AppSettingsProvider>().reducedMotion,
        child: HadidExchangeApp(router: _router, startupWarning: _startupWarning),
      ),
    );
  }
}

/// Plays once when the main app first appears after sign-in / entry loading:
/// the whole app glides down from the top edge while fading in and settling.
class _EntranceReveal extends StatelessWidget {
  const _EntranceReveal({super.key, required this.child, required this.enabled});

  final Widget child;
  final bool enabled;

  static const _duration = Duration(milliseconds: 900);

  @override
  Widget build(BuildContext context) {
    if (!enabled) return child;
    return ColoredBox(
      color: AppColors.background,
      child: ClipRect(
        child: TweenAnimationBuilder<double>(
          tween: Tween(begin: 0, end: 1),
          duration: _duration,
          curve: Curves.easeOutCubic,
          child: child,
          builder: (context, t, child) {
            // Fade finishes earlier than the motion so the glide stays visible.
            final opacity = Curves.easeOut.transform((t * 1.6).clamp(0.0, 1.0));
            return Opacity(
              opacity: opacity,
              child: FractionalTranslation(
                translation: Offset(0, -0.12 * (1 - t)),
                child: Transform.scale(
                  scale: 0.97 + 0.03 * t,
                  alignment: Alignment.topCenter,
                  child: child,
                ),
              ),
            );
          },
        ),
      ),
    );
  }
}

class HadidExchangeApp extends StatelessWidget {
  const HadidExchangeApp({super.key, this.router, this.home, this.startupWarning})
      : assert(router != null || home != null);

  /// The signed-in app. When null, [home] is shown on its own (login or error).
  final GoRouter? router;
  final Widget? home;
  final String? startupWarning;

  @override
  Widget build(BuildContext context) {
    final langCode = context.locale.languageCode;
    final settings = context.watch<AppSettingsProvider>();
    AppCalendar.apply(settings.calendarType);
    AppTypography.applyLanguage(langCode);

    return DayNightThemeTransition(
      variant: settings.themeVariant,
      reduceMotion: settings.reducedMotion,
      builder: (context, variant) => _buildApp(context, langCode, variant),
    );
  }

  Widget _buildApp(BuildContext context, String langCode, AppThemeVariant variant) {
    AppColors.applyDarkPalette(variant.darkPalette);
    final delegates = <LocalizationsDelegate<dynamic>>[
      DariMaterialLocalizations.delegate,
      DariCupertinoLocalizations.delegate,
      ...context.localizationDelegates,
    ];
    final theme = AppLightTheme.lightForLanguage(langCode);
    final darkTheme = AppDarkTheme.darkForLanguage(langCode);

    final router = this.router;
    if (router == null) {
      return MaterialApp(
        title: AppConstants.appName,
        debugShowCheckedModeBanner: false,
        scrollBehavior: const GfScrollBehavior(),
        theme: theme,
        darkTheme: darkTheme,
        themeMode: variant.themeMode,
        themeAnimationDuration: Duration.zero,
        localizationsDelegates: delegates,
        supportedLocales: context.supportedLocales,
        locale: context.locale,
        builder: (context, child) => _frame(
          context,
          (themed) => themed(child ?? const SizedBox.shrink()),
        ),
        home: home,
      );
    }

    return MaterialApp.router(
      title: AppConstants.appName,
      debugShowCheckedModeBanner: false,
      scrollBehavior: const GfScrollBehavior(),
      theme: theme,
      darkTheme: darkTheme,
      themeMode: variant.themeMode,
      themeAnimationDuration: Duration.zero,
      localizationsDelegates: delegates,
      supportedLocales: context.supportedLocales,
      locale: context.locale,
      routerConfig: router,
      builder: (context, child) => _frame(
        context,
        (themed) => AppLockGate(
          child: themed(
            _StartupNotice(
              warning: startupWarning,
              child: child ?? const SizedBox.shrink(),
            ),
          ),
        ),
      ),
    );
  }

  /// Applies the app font, colors, and window chrome, and blocks
  /// unauthorized devices. [content] receives the wrapper for themed screens.
  Widget _frame(BuildContext context, Widget Function(Widget Function(Widget) themed) content) {
    final localeCode = context.locale.languageCode;
    final brightness = Theme.of(context).brightness;
    AppColors.applyBrightness(brightness);
    WindowTitleBar.sync(
      background: AppColors.background,
      foreground: AppColors.textPrimary,
      brightness: brightness,
    );
    AppTypography.applyLanguage(localeCode);
    final family = AppTypography.fontFamilyByLanguage(localeCode);

    ThemeData withAppFont(ThemeData base) {
      final textTheme = base.textTheme.apply(fontFamily: family);
      final primaryTextTheme = base.primaryTextTheme.apply(fontFamily: family);
      final body = AppTypography.body.copyWith(fontFamily: family);
      final label = AppTypography.label.copyWith(fontFamily: family);
      final caption = AppTypography.caption.copyWith(fontFamily: family);
      return base.copyWith(
        textTheme: textTheme,
        primaryTextTheme: primaryTextTheme,
        inputDecorationTheme: base.inputDecorationTheme.copyWith(
          hintStyle: (base.inputDecorationTheme.hintStyle ?? body).copyWith(fontFamily: family),
          labelStyle: (base.inputDecorationTheme.labelStyle ?? label).copyWith(fontFamily: family),
          errorStyle: (base.inputDecorationTheme.errorStyle ?? caption).copyWith(fontFamily: family),
          helperStyle: caption.copyWith(fontFamily: family),
          floatingLabelStyle: label.copyWith(fontFamily: family),
          prefixStyle: body.copyWith(fontFamily: family),
          suffixStyle: body.copyWith(fontFamily: family),
          counterStyle: caption.copyWith(fontFamily: family),
        ),
      );
    }

    Widget themed(Widget screen) => Theme(
          data: withAppFont(Theme.of(context)),
          child: DefaultTextStyle.merge(
            style: TextStyle(fontFamily: family, color: AppColors.textPrimary),
            child: GfSnackbarHost(child: screen),
          ),
        );

    return FullScreenShortcutHost(
      child: GfScaleHost(
        child: AppOfflineMode.enabled
            ? content(themed)
            : DeviceAuthGate(
                frame: themed,
                child: content(themed),
              ),
      ),
    );
  }
}

class _StartupNotice extends StatefulWidget {
  const _StartupNotice({required this.warning, required this.child});

  final String? warning;
  final Widget child;

  @override
  State<_StartupNotice> createState() => _StartupNoticeState();
}

class _StartupNoticeState extends State<_StartupNotice> {
  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      final warning = widget.warning;
      if (warning != null) {
        GfToast.warning(context, warning, duration: const Duration(seconds: 10));
      }
      // Quiet network check; snackbar only when a newer release is published.
      unawaited(AppUpdateCheck.notifyIfAvailable(context));
    });
  }

  @override
  Widget build(BuildContext context) => widget.child;
}

class _StartupErrorScreen extends StatelessWidget {
  const _StartupErrorScreen({required this.error});

  final String error;

  @override
  Widget build(BuildContext context) {
    return Directionality(
      textDirection: TextDirection.rtl,
      child: Material(
        color: AppColors.background,
        child: Center(
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 640),
            child: Padding(
              padding: const EdgeInsets.all(24),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Icon(Icons.storage_rounded, size: 48, color: AppColors.error),
                  const SizedBox(height: 16),
                  Text('پایگاه داده صرافی باز نشد.', style: AppTypography.sectionTitle, textAlign: TextAlign.center),
                  const SizedBox(height: 12),
                  Text(
                    'هیچ داده‌ای تغییر داده نشده است. برنامه را ببندید و دوباره باز کنید. '
                    'اگر مشکل ادامه داشت، پیش از هر اقدامی از پوشه داده‌ها کپی بگیرید و '
                    'طبق راهنمای بازیابی، آخرین پشتیبان معتبر را بازیابی کنید.',
                    textAlign: TextAlign.center,
                    style: AppTypography.body.copyWith(color: AppColors.textSecondary),
                  ),
                  const SizedBox(height: 16),
                  SelectableText(
                    error,
                    textDirection: TextDirection.ltr,
                    textAlign: TextAlign.center,
                    style: AppTypography.caption.copyWith(color: AppColors.textMuted),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}
