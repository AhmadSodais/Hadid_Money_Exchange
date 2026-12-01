import 'package:desktop_updater/desktop_updater.dart';
import 'package:flutter/material.dart';
import 'package:go_router/go_router.dart';

import '../core/constants/app_constants.dart';
import '../core/constants/app_routes.dart';
import '../core/widgets/gf_toast.dart';

/// Quiet launch-time update check. Runs once per process: if the published
/// manifest lists a newer `shortVersion`, a snackbar tells the user. Network
/// and missing-manifest failures stay silent so offline launches are quiet.
abstract final class AppUpdateCheck {
  static bool _ranThisLaunch = false;

  /// Call after the signed-in shell is on screen (toast host ready).
  static Future<void> notifyIfAvailable(BuildContext context) async {
    if (_ranThisLaunch) return;
    _ranThisLaunch = true;
    try {
      final item = await DesktopUpdater().versionCheck(
        appArchiveUrl: AppConstants.updateManifestUrl,
      );
      if (item == null || !context.mounted) return;
      final version = item.version.trim();
      GfToast.action(
        context,
        title: 'به‌روزرسانی جدید موجود است',
        message: version.isEmpty
            ? 'نسخه جدیدی از برنامه منتشر شده است. از تنظیمات دانلود کنید.'
            : 'نسخه $version آماده دانلود است. از تنظیمات دانلود کنید.',
        actionLabel: 'مشاهده',
        duration: const Duration(seconds: 8),
        onAction: () {
          if (context.mounted) context.go(AppRoutes.settings);
        },
      );
    } catch (e, st) {
      debugPrint('Startup update check failed: $e\n$st');
    }
  }
}
