import 'dart:async';
import 'dart:io';

import 'package:desktop_updater/desktop_updater.dart';
import 'package:desktop_updater/updater_controller.dart';
import 'package:flutter/material.dart';

import '../../core/constants/app_assets.dart';
import '../../core/constants/app_constants.dart';
import '../../core/theme/app_colors.dart';
import '../../core/theme/app_radius.dart';
import '../../core/theme/app_typography.dart';
import '../../core/widgets/widgets.dart';

enum _CheckState { notChecked, upToDate, failed, available }

/// Settings → «به‌روزرسانی برنامه»: manual check + custom download UI.
///
/// The updater is deliberately *not* armed at startup: the controller is
/// created with a null archive URL, so the (offline-first) app never touches
/// the network on launch. Pressing «بررسی به‌روزرسانی» first runs a safe
/// check through [DesktopUpdater.versionCheck]; only when a newer release is
/// actually published is the controller recreated with the manifest URL.
class AppUpdateCard extends StatefulWidget {
  const AppUpdateCard({super.key, required this.padding});

  final double padding;

  @override
  State<AppUpdateCard> createState() => _AppUpdateCardState();
}

class _AppUpdateCardState extends State<AppUpdateCard> {
  static const _localization = DesktopUpdateLocalization(
    updateAvailableText: 'به‌روزرسانی موجود است',
    newVersionAvailableText: '{} {} آماده دانلود است',
    newVersionLongText:
        'نسخه جدید آماده دانلود است. با دکمه زیر دانلود آغاز می‌شود؛ '
        'این دانلود حدود {} مگابایت داده مصرف می‌کند.',
    restartText: 'راه‌اندازی مجدد برای به‌روزرسانی',
    warningTitleText: 'راه‌اندازی مجدد؟',
    restartWarningText:
        'برای کامل شدن نصب به‌روزرسانی، برنامه باید دوباره راه‌اندازی شود.\n'
        'تغییرات ذخیره‌نشده از دست می‌رود. اکنون دوباره راه‌اندازی شود؟',
    warningCancelText: 'فعلاً نه',
    warningConfirmText: 'راه‌اندازی مجدد',
    skipThisVersionText: 'رد کردن این نسخه',
    downloadText: 'دانلود به‌روزرسانی',
  );

  late DesktopUpdaterController _updater;
  bool _checking = false;
  bool _restarting = false;
  _CheckState _state = _CheckState.notChecked;
  String? _foundVersion;
  String? _failureMessage;

  @override
  void initState() {
    super.initState();
    _updater = DesktopUpdaterController(
      appArchiveUrl: null,
      localization: _localization,
    )..addListener(_onUpdaterChanged);
  }

  @override
  void dispose() {
    _updater.removeListener(_onUpdaterChanged);
    _updater.dispose();
    super.dispose();
  }

  void _onUpdaterChanged() {
    if (mounted) setState(() {});
  }

  String get _currentVersionLabel =>
      '${AppConstants.appVersion}+${AppConstants.appBuildNumber}';

  bool get _updateVisible =>
      (_updater.needUpdate || _state == _CheckState.available) &&
      !_updater.skipUpdate;

  String _mb(double bytes) => (bytes / 1024 / 1024).toStringAsFixed(2);

  Future<void> _check() async {
    if (_checking) return;
    setState(() => _checking = true);
    try {
      final item = await DesktopUpdater().versionCheck(
        appArchiveUrl: AppConstants.updateManifestUrl,
      );
      if (!mounted) return;
      if (item == null) {
        setState(() => _state = _CheckState.upToDate);
        GfToast.success(
          context,
          'برنامه به‌روز است؛ نسخه جدیدی منتشر نشده است.',
        );
      } else {
        setState(() {
          _state = _CheckState.available;
          _foundVersion = item.version;
        });
        _armUpdater();
        GfToast.success(
          context,
          'نسخه جدید ${item.version} یافت شد؛ از کارت زیر آن را دانلود کنید.',
        );
      }
    } catch (e) {
      if (!mounted) return;
      final text = e.toString();
      final message = switch (e) {
        _ when text.contains('HTTP 404') =>
          'فایل به‌روزرسانی هنوز در مخزن برنامه منتشر نشده است (app-archive.json یافت نشد).',
        _
            when e is SocketException ||
                text.contains('SocketException') ||
                text.contains('Failed host lookup') =>
          'بررسی به‌روزرسانی انجام نشد؛ به اینترنت دسترسی نیست.',
        _ => 'بررسی به‌روزرسانی انجام نشد. دوباره تلاش کنید.',
      };
      setState(() {
        _state = _CheckState.failed;
        _failureMessage = message;
      });
      GfToast.error(context, message);
    } finally {
      if (mounted) setState(() => _checking = false);
    }
  }

  void _armUpdater() {
    if (_updater.appArchiveUrl != null) return;
    DesktopUpdaterController? next;
    runZonedGuarded(() {
      next = DesktopUpdaterController(
        appArchiveUrl: Uri.parse(AppConstants.updateManifestUrl),
        localization: _localization,
      );
    }, (error, stack) => debugPrint('desktop_updater check failed: $error'));
    final created = next;
    if (created == null) return;
    _updater.removeListener(_onUpdaterChanged);
    _updater.dispose();
    _updater = created..addListener(_onUpdaterChanged);
    if (mounted) setState(() {});
  }

  Future<void> _download() async {
    try {
      await _updater.downloadUpdate();
    } catch (e) {
      if (!mounted) return;
      GfToast.error(context, 'دانلود به‌روزرسانی انجام نشد. دوباره تلاش کنید.');
    }
  }

  Future<void> _restart() async {
    final ok = await GfConfirmDialog.show(
      context,
      title: _localization.warningTitleText!,
      message: _localization.restartWarningText!,
      confirmLabel: _localization.warningConfirmText,
      cancelLabel: _localization.warningCancelText,
    );
    if (!ok || !mounted) return;
    setState(() => _restarting = true);
    try {
      await _updater.restartApp();
    } catch (e) {
      if (!mounted) return;
      setState(() => _restarting = false);
      GfToast.error(context, 'راه‌اندازی مجدد انجام نشد.');
    }
  }

  void _showNotes() {
    final notes = _updater.releaseNotes
            ?.whereType<ChangeModel>()
            .map((e) => e.message.trim())
            .where((m) => m.isNotEmpty)
            .toList() ??
        const <String>[];
    showDialog<void>(
      context: context,
      builder: (context) => GfDialogShell(
        icon: Icons.notes_rounded,
        title: 'یادداشت‌های نسخه',
        cancelLabel: 'بستن',
        onCancel: () => Navigator.of(context).pop(),
        maxWidth: 480,
        maxHeight: 420,
        body: notes.isEmpty
            ? Text(
                'یادداشتی برای این نسخه ثبت نشده است.',
                style: AppTypography.body.copyWith(color: AppColors.textSecondary),
              )
            : ListView.separated(
                shrinkWrap: true,
                itemCount: notes.length,
                separatorBuilder: (_, __) => const SizedBox(height: 10),
                itemBuilder: (context, i) => Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Padding(
                      padding: const EdgeInsets.only(top: 7),
                      child: Icon(Icons.circle, size: 6, color: AppColors.primary),
                    ),
                    const SizedBox(width: 10),
                    Expanded(
                      child: Text(notes[i], style: AppTypography.body),
                    ),
                  ],
                ),
              ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    return Container(
      width: double.infinity,
      padding: EdgeInsets.all(widget.padding),
      decoration: BoxDecoration(
        color: AppColors.card,
        borderRadius: AppRadius.card,
        border: Border.all(color: AppColors.border),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          _Header(
            currentVersion: _currentVersionLabel,
            checking: _checking,
            onCheck: _check,
            status: _headerStatus(),
          ),
          SizedBox(height: widget.padding * 0.85),
          if (_updateVisible)
            _UpdateOfferPanel(
              currentVersion: _currentVersionLabel,
              newVersion: _updater.appVersion ?? _foundVersion ?? '—',
              appName: _updater.appName ?? AppConstants.appName,
              sizeMb: _mb(_updater.downloadSize ?? 0),
              isDownloading: _updater.isDownloading,
              isDownloaded: _updater.isDownloaded,
              progress: _updater.downloadProgress,
              downloadedMb: _mb(_updater.downloadedSize),
              totalMb: _mb(_updater.downloadSize ?? 0),
              isMandatory: _updater.isMandatory,
              restarting: _restarting,
              onDownload: _download,
              onSkip: _updater.makeSkipUpdate,
              onRestart: _restart,
              onNotes: _showNotes,
            )
          else
            _IdleStatusPanel(
              state: _state,
              failureMessage: _failureMessage,
              checking: _checking,
            ),
        ],
      ),
    );
  }

  _HeaderStatus _headerStatus() {
    if (_updateVisible) {
      final v = _updater.appVersion ?? _foundVersion;
      return _HeaderStatus(
        label: v == null || v.isEmpty ? 'نسخه جدید' : 'نسخه جدید $v',
        color: AppColors.info,
        icon: Icons.new_releases_outlined,
      );
    }
    return switch (_state) {
      _CheckState.upToDate => _HeaderStatus(
          label: 'به‌روز است',
          color: AppColors.success,
          icon: Icons.verified_outlined,
        ),
      _CheckState.failed => _HeaderStatus(
          label: 'بررسی نشد',
          color: AppColors.warning,
          icon: Icons.warning_amber_rounded,
        ),
      _ => const _HeaderStatus(
          label: 'آماده بررسی',
          color: null,
          icon: Icons.system_update_alt_outlined,
        ),
    };
  }
}

class _HeaderStatus {
  const _HeaderStatus({
    required this.label,
    required this.color,
    required this.icon,
  });

  final String label;
  final Color? color;
  final IconData icon;
}

class _Header extends StatelessWidget {
  const _Header({
    required this.currentVersion,
    required this.checking,
    required this.onCheck,
    required this.status,
  });

  final String currentVersion;
  final bool checking;
  final VoidCallback onCheck;
  final _HeaderStatus status;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(
        color: AppColors.input,
        borderRadius: AppRadius.card,
        border: Border.all(color: AppColors.border),
      ),
      child: Row(
        children: [
          Container(
            width: 56,
            height: 56,
            padding: const EdgeInsets.all(8),
            decoration: BoxDecoration(
              color: AppColors.card,
              borderRadius: AppRadius.input,
              border: Border.all(color: AppColors.border),
            ),
            child: Image.asset(
              AppAssets.hadidLogo,
              fit: BoxFit.contain,
              errorBuilder: (_, __, ___) => Icon(
                Icons.system_update_alt_outlined,
                color: AppColors.primary,
              ),
            ),
          ),
          const SizedBox(width: 14),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  'به‌روزرسانی برنامه',
                  style: AppTypography.sectionTitle.copyWith(fontSize: 18),
                ),
                const SizedBox(height: 4),
                Wrap(
                  spacing: 8,
                  runSpacing: 6,
                  crossAxisAlignment: WrapCrossAlignment.center,
                  children: [
                    Text(
                      'نسخه فعلی',
                      style: AppTypography.caption.copyWith(
                        color: AppColors.textSecondary,
                      ),
                    ),
                    _Chip(
                      text: currentVersion,
                      ltr: true,
                      emphasized: true,
                    ),
                    if (status.color != null)
                      GfStatusBadge(label: status.label, color: status.color)
                    else
                      _Chip(text: status.label),
                  ],
                ),
              ],
            ),
          ),
          const SizedBox(width: 12),
          GfPrimaryButton(
            label: checking ? 'در حال بررسی…' : 'بررسی به‌روزرسانی',
            icon: Icons.refresh_rounded,
            isLoading: checking,
            onPressed: checking ? null : onCheck,
          ),
        ],
      ),
    );
  }
}

class _Chip extends StatelessWidget {
  const _Chip({
    required this.text,
    this.ltr = false,
    this.emphasized = false,
  });

  final String text;
  final bool ltr;
  final bool emphasized;

  @override
  Widget build(BuildContext context) {
    final tint = AppColors.primary;
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
      decoration: BoxDecoration(
        color: emphasized
            ? tint.withValues(alpha: 0.14)
            : AppColors.card,
        borderRadius: AppRadius.pill,
        border: Border.all(
          color: emphasized ? tint.withValues(alpha: 0.35) : AppColors.border,
        ),
      ),
      child: Text(
        text,
        textDirection: ltr ? TextDirection.ltr : null,
        style: AppTypography.caption.copyWith(
          color: emphasized ? tint : AppColors.textSecondary,
          fontWeight: emphasized ? FontWeight.w700 : FontWeight.w500,
          letterSpacing: ltr ? 0.2 : 0,
        ),
      ),
    );
  }
}

class _IdleStatusPanel extends StatelessWidget {
  const _IdleStatusPanel({
    required this.state,
    required this.failureMessage,
    required this.checking,
  });

  final _CheckState state;
  final String? failureMessage;
  final bool checking;

  @override
  Widget build(BuildContext context) {
    final (icon, title, body, color) = switch (state) {
      _CheckState.upToDate => (
          Icons.verified_rounded,
          'برنامه شما به‌روز است',
          'نسخه جدیدی منتشر نشده است. هر زمان خواستید دوباره بررسی کنید.',
          AppColors.success,
        ),
      _CheckState.failed => (
          Icons.wifi_off_rounded,
          'بررسی انجام نشد',
          failureMessage ?? 'اتصال یا مخزن به‌روزرسانی در دسترس نیست.',
          AppColors.warning,
        ),
      _ => (
          Icons.cloud_download_outlined,
          checking ? 'در حال بررسی…' : 'برای یافتن نسخه جدید بررسی کنید',
          'با دکمه «بررسی به‌روزرسانی» آخرین نسخه منتشرشده را از سرور بگیرید.',
          AppColors.primary,
        ),
    };

    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 22, vertical: 28),
      decoration: BoxDecoration(
        color: color.withValues(alpha: 0.08),
        borderRadius: AppRadius.card,
        border: Border.all(color: color.withValues(alpha: 0.22)),
      ),
      child: Row(
        children: [
          Container(
            width: 64,
            height: 64,
            decoration: BoxDecoration(
              shape: BoxShape.circle,
              color: color.withValues(alpha: 0.14),
              border: Border.all(color: color.withValues(alpha: 0.28)),
            ),
            child: checking
                ? Padding(
                    padding: const EdgeInsets.all(16),
                    child: CircularProgressIndicator(
                      strokeWidth: 2.6,
                      color: color,
                    ),
                  )
                : Icon(icon, size: 30, color: color),
          ),
          const SizedBox(width: 18),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  title,
                  style: AppTypography.sectionTitle.copyWith(fontSize: 17),
                ),
                const SizedBox(height: 6),
                Text(
                  body,
                  style: AppTypography.body.copyWith(
                    color: AppColors.textSecondary,
                    height: 1.45,
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

class _UpdateOfferPanel extends StatelessWidget {
  const _UpdateOfferPanel({
    required this.currentVersion,
    required this.newVersion,
    required this.appName,
    required this.sizeMb,
    required this.isDownloading,
    required this.isDownloaded,
    required this.progress,
    required this.downloadedMb,
    required this.totalMb,
    required this.isMandatory,
    required this.restarting,
    required this.onDownload,
    required this.onSkip,
    required this.onRestart,
    required this.onNotes,
  });

  final String currentVersion;
  final String newVersion;
  final String appName;
  final String sizeMb;
  final bool isDownloading;
  final bool isDownloaded;
  final double progress;
  final String downloadedMb;
  final String totalMb;
  final bool isMandatory;
  final bool restarting;
  final VoidCallback onDownload;
  final VoidCallback onSkip;
  final VoidCallback onRestart;
  final VoidCallback onNotes;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.all(20),
      decoration: BoxDecoration(
        gradient: LinearGradient(
          begin: Alignment.topRight,
          end: Alignment.bottomLeft,
          colors: [
            AppColors.primary.withValues(alpha: 0.14),
            AppColors.info.withValues(alpha: 0.08),
            AppColors.input,
          ],
        ),
        borderRadius: AppRadius.card,
        border: Border.all(color: AppColors.primary.withValues(alpha: 0.28)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              Container(
                width: 52,
                height: 52,
                decoration: BoxDecoration(
                  color: AppColors.primary.withValues(alpha: 0.16),
                  borderRadius: AppRadius.input,
                ),
                child: Icon(
                  isDownloaded
                      ? Icons.restart_alt_rounded
                      : Icons.system_update_alt_rounded,
                  color: AppColors.primary,
                  size: 26,
                ),
              ),
              const SizedBox(width: 14),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      isDownloaded
                          ? 'دانلود کامل شد'
                          : isDownloading
                              ? 'در حال دانلود…'
                              : 'به‌روزرسانی موجود است',
                      style: AppTypography.sectionTitle.copyWith(fontSize: 17),
                    ),
                    const SizedBox(height: 4),
                    Text(
                      isDownloaded
                          ? 'برای نصب نسخه $newVersion برنامه را دوباره راه‌اندازی کنید.'
                          : '$appName نسخه $newVersion آماده دانلود است.',
                      style: AppTypography.body.copyWith(
                        color: AppColors.textSecondary,
                        height: 1.4,
                      ),
                    ),
                  ],
                ),
              ),
              IconButton(
                tooltip: 'یادداشت‌های نسخه',
                onPressed: onNotes,
                icon: Icon(
                  Icons.description_outlined,
                  color: AppColors.textMuted,
                ),
              ),
            ],
          ),
          const SizedBox(height: 18),
          Wrap(
            spacing: 10,
            runSpacing: 10,
            children: [
              _VersionPill(
                label: 'فعلی',
                value: currentVersion,
                muted: true,
              ),
              Padding(
                padding: const EdgeInsets.symmetric(horizontal: 2, vertical: 10),
                child: Icon(
                  Icons.arrow_back_rounded,
                  size: 18,
                  color: AppColors.primary,
                ),
              ),
              _VersionPill(
                label: 'جدید',
                value: newVersion,
                muted: false,
              ),
              _MetaPill(
                icon: Icons.sd_storage_outlined,
                label: '$sizeMb مگابایت',
              ),
              if (isMandatory)
                _MetaPill(
                  icon: Icons.lock_outline_rounded,
                  label: 'اجباری',
                  color: AppColors.warning,
                ),
            ],
          ),
          if (isDownloading && !isDownloaded) ...[
            const SizedBox(height: 18),
            _DownloadProgress(
              progress: progress,
              label: '${(progress * 100).clamp(0, 100).toInt()}٪  ·  $downloadedMb / $totalMb مگابایت',
            ),
          ],
          const SizedBox(height: 20),
          Align(
            alignment: Alignment.centerLeft,
            child: Wrap(
              spacing: 10,
              runSpacing: 8,
              children: [
                if (isDownloaded)
                  GfPrimaryButton(
                    label: restarting
                        ? 'در حال راه‌اندازی…'
                        : 'راه‌اندازی مجدد برای به‌روزرسانی',
                    icon: Icons.restart_alt_rounded,
                    isLoading: restarting,
                    onPressed: restarting ? null : onRestart,
                  )
                else if (isDownloading)
                  GfPrimaryButton(
                    label: 'در حال دانلود… ${(progress * 100).clamp(0, 100).toInt()}٪',
                    icon: Icons.download_rounded,
                    isLoading: true,
                    onPressed: null,
                  )
                else ...[
                  GfPrimaryButton(
                    label: 'دانلود به‌روزرسانی',
                    icon: Icons.download_rounded,
                    onPressed: onDownload,
                  ),
                  if (!isMandatory)
                    GfSecondaryButton(
                      label: 'رد کردن این نسخه',
                      icon: Icons.close_rounded,
                      onPressed: onSkip,
                    ),
                ],
              ],
            ),
          ),
        ],
      ),
    );
  }
}

class _VersionPill extends StatelessWidget {
  const _VersionPill({
    required this.label,
    required this.value,
    required this.muted,
  });

  final String label;
  final String value;
  final bool muted;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
      decoration: BoxDecoration(
        color: muted
            ? AppColors.card.withValues(alpha: 0.7)
            : AppColors.primary.withValues(alpha: 0.16),
        borderRadius: AppRadius.input,
        border: Border.all(
          color: muted
              ? AppColors.border
              : AppColors.primary.withValues(alpha: 0.35),
        ),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            label,
            style: AppTypography.caption.copyWith(
              color: muted ? AppColors.textMuted : AppColors.primary,
              fontSize: 11,
            ),
          ),
          const SizedBox(height: 2),
          Text(
            value,
            textDirection: TextDirection.ltr,
            style: AppTypography.bodyMedium.copyWith(
              fontWeight: FontWeight.w700,
              color: muted ? AppColors.textSecondary : AppColors.textPrimary,
            ),
          ),
        ],
      ),
    );
  }
}

class _MetaPill extends StatelessWidget {
  const _MetaPill({
    required this.icon,
    required this.label,
    this.color,
  });

  final IconData icon;
  final String label;
  final Color? color;

  @override
  Widget build(BuildContext context) {
    final tint = color ?? AppColors.textSecondary;
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 12),
      decoration: BoxDecoration(
        color: AppColors.card.withValues(alpha: 0.65),
        borderRadius: AppRadius.input,
        border: Border.all(color: AppColors.border),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(icon, size: 16, color: tint),
          const SizedBox(width: 8),
          Text(
            label,
            style: AppTypography.caption.copyWith(
              color: tint,
              fontWeight: FontWeight.w600,
            ),
          ),
        ],
      ),
    );
  }
}

class _DownloadProgress extends StatelessWidget {
  const _DownloadProgress({
    required this.progress,
    required this.label,
  });

  final double progress;
  final String label;

  @override
  Widget build(BuildContext context) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        ClipRRect(
          borderRadius: AppRadius.pill,
          child: LinearProgressIndicator(
            value: progress.clamp(0.0, 1.0),
            minHeight: 8,
            backgroundColor: AppColors.card,
            color: AppColors.primary,
          ),
        ),
        const SizedBox(height: 8),
        Text(
          label,
          textAlign: TextAlign.center,
          style: AppTypography.caption.copyWith(color: AppColors.textSecondary),
        ),
      ],
    );
  }
}
