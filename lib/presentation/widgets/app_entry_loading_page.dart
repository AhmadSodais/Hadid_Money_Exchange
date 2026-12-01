import 'package:flutter/material.dart';

import '../../core/theme/app_colors.dart';
import '../../core/widgets/gf_loader.dart';

/// Full-screen branded loading shown before the main app entrance animation.
class AppEntryLoadingPage extends StatelessWidget {
  const AppEntryLoadingPage({super.key, this.message});

  final String? message;

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: AppColors.background,
      body: GfPageLoader.startup(
        message: message ?? 'در حال آماده‌سازی…',
      ),
    );
  }
}
