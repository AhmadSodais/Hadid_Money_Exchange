import 'package:easy_localization/easy_localization.dart' hide TextDirection;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../core/security/authorized_devices.dart';
import '../../core/theme/app_colors.dart';
import '../../core/theme/app_typography.dart';
import '../../core/widgets/gf_toast.dart';
import 'auth_screen_frame.dart';

/// Full-screen block when this workstation is not allowed to open the app.
class UnauthorizedDeviceScreen extends StatelessWidget {
  const UnauthorizedDeviceScreen({super.key});

  @override
  Widget build(BuildContext context) {
    return AuthScreenFrame(
      emblemIcon: Icons.lock_person_rounded,
      cardChildren: [
        AuthBadge(label: 'deviceAuth.badge'.tr(), icon: Icons.shield_outlined, tone: AppColors.warning),
        const SizedBox(height: 14),
        AuthHeadline(title: 'deviceAuth.title'.tr(), message: 'deviceAuth.message'.tr()),
        const SizedBox(height: 26),
        AuthSectionDivider(label: 'deviceAuth.contactTitle'.tr()),
        const SizedBox(height: 18),
        const _ContactTile(
          name: AuthorizedDevices.supportName,
          phone: AuthorizedDevices.supportPhone,
        ),
      ],
    );
  }
}

class _ContactTile extends StatelessWidget {
  const _ContactTile({required this.name, required this.phone});

  final String name;
  final String phone;

  Future<void> _copy(BuildContext context) async {
    await Clipboard.setData(ClipboardData(text: phone));
    if (!context.mounted) return;
    GfToast.success(context, 'deviceAuth.phoneCopied'.tr());
  }

  @override
  Widget build(BuildContext context) {
    final accent = AppColors.primary;
    final radius = BorderRadius.circular(16);
    return Material(
      color: accent.withValues(alpha: 0.08),
      shape: RoundedRectangleBorder(
        borderRadius: radius,
        side: BorderSide(color: accent.withValues(alpha: 0.22)),
      ),
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        onTap: () => _copy(context),
        child: Padding(
          padding: const EdgeInsets.fromLTRB(14, 14, 14, 14),
          child: Row(
            children: [
              Container(
                width: 48,
                height: 48,
                decoration: BoxDecoration(
                  shape: BoxShape.circle,
                  color: accent.withValues(alpha: 0.16),
                ),
                child: Icon(Icons.support_agent_rounded, color: accent, size: 26),
              ),
              const SizedBox(width: 14),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      name,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: AppTypography.localize(AppTypography.bodySemiBold, context: context)
                          .copyWith(color: AppColors.textSecondary),
                    ),
                    const SizedBox(height: 4),
                    Text(
                      phone,
                      textDirection: TextDirection.ltr,
                      style: AppTypography.localize(AppTypography.kpiValue, context: context).copyWith(
                        fontSize: 22,
                        fontWeight: FontWeight.w800,
                        color: AppColors.textPrimary,
                        letterSpacing: 1.2,
                      ),
                    ),
                  ],
                ),
              ),
              const SizedBox(width: 10),
              FilledButton.icon(
                onPressed: () => _copy(context),
                style: FilledButton.styleFrom(
                  backgroundColor: accent,
                  foregroundColor: AppColors.onPrimary,
                  padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
                  shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
                ),
                icon: const Icon(Icons.copy_rounded, size: 16),
                label: Text(
                  'deviceAuth.copyPhone'.tr(),
                  style: AppTypography.localize(AppTypography.button, context: context),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
