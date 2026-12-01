import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:easy_localization/easy_localization.dart';
import 'package:flutter/material.dart';

import '../constants/app_assets.dart';
import '../theme/app_colors.dart';
import '../theme/app_typography.dart';

/// Animated GlassFlow loader with dual rings, orbiting coins, and soft bloom.
///
/// Use for page / section / dialog loading — **not** for button spinners.
class GfLoader extends StatefulWidget {
  const GfLoader({
    super.key,
    this.size = 64,
    this.color,
    this.message,
    this.messageStyle,
    this.showLogo = false,
  });

  /// Compact loader for dense UI (tables, dialogs).
  const GfLoader.compact({
    super.key,
    this.color,
    this.message,
    this.messageStyle,
  })  : size = 32,
        showLogo = false;

  /// Large hero loader (auth / full-screen checks).
  const GfLoader.hero({
    super.key,
    this.color,
    this.message,
    this.messageStyle,
  })  : size = 96,
        showLogo = true;

  final double size;
  final Color? color;
  final String? message;
  final TextStyle? messageStyle;
  final bool showLogo;

  @override
  State<GfLoader> createState() => _GfLoaderState();
}

class _GfLoaderState extends State<GfLoader> with TickerProviderStateMixin {
  late final AnimationController _spin;
  late final AnimationController _counter;
  late final AnimationController _pulse;
  late final AnimationController _enter;
  late final AnimationController _shimmer;

  @override
  void initState() {
    super.initState();
    _spin = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 1800),
    )..repeat();
    _counter = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 2600),
    )..repeat();
    _pulse = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 1200),
    )..repeat(reverse: true);
    _enter = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 520),
    )..forward();
    _shimmer = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 1600),
    )..repeat();
  }

  @override
  void dispose() {
    _spin.dispose();
    _counter.dispose();
    _pulse.dispose();
    _enter.dispose();
    _shimmer.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final color = widget.color ?? AppColors.primary;
    final reduce = MediaQuery.maybeOf(context)?.disableAnimations ?? false;
    final isHero = widget.size >= 80;
    final showLogo = widget.showLogo || isHero;

    final loader = SizedBox(
      width: widget.size,
      height: widget.size,
      child: reduce
          ? CircularProgressIndicator(
              strokeWidth: widget.size < 40 ? 2.5 : 3.5,
              color: color,
            )
          : AnimatedBuilder(
              animation: Listenable.merge([_spin, _counter, _pulse]),
              builder: (context, _) {
                return CustomPaint(
                  painter: _GfLoaderPainter(
                    progress: _spin.value,
                    counter: _counter.value,
                    pulse: Curves.easeInOut.transform(_pulse.value),
                    color: color,
                    accent: AppColors.info,
                  ),
                  child: showLogo
                      ? Center(
                          child: _LoaderEmblem(
                            size: widget.size * 0.34,
                            pulse: Curves.easeInOut.transform(_pulse.value),
                          ),
                        )
                      : null,
                );
              },
            ),
    );

    final messageStyle = widget.messageStyle ??
        (isHero
            ? AppTypography.localize(
                AppTypography.sectionTitle,
                context: context,
              ).copyWith(
                color: AppColors.textPrimary,
                fontSize: 18,
                height: 1.35,
                fontWeight: FontWeight.w600,
              )
            : AppTypography.localize(
                AppTypography.subtitle,
                context: context,
              ).copyWith(
                color: AppColors.textSecondary,
                fontSize: 15,
              ));

    final content = Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        loader,
        if (widget.message != null && widget.message!.trim().isNotEmpty) ...[
          SizedBox(height: isHero ? 24 : (widget.size < 40 ? 10 : 16)),
          ConstrainedBox(
            constraints: BoxConstraints(maxWidth: isHero ? 340 : 260),
            child: reduce
                ? Text(
                    widget.message!,
                    style: messageStyle,
                    textAlign: TextAlign.center,
                  )
                : _ShimmerMessage(
                    text: widget.message!,
                    style: messageStyle,
                    animation: _shimmer,
                  ),
          ),
        ],
      ],
    );

    if (reduce) return content;

    return FadeTransition(
      opacity: CurvedAnimation(parent: _enter, curve: Curves.easeOut),
      child: ScaleTransition(
        scale: Tween<double>(begin: 0.88, end: 1).animate(
          CurvedAnimation(parent: _enter, curve: Curves.easeOutBack),
        ),
        child: content,
      ),
    );
  }
}

class _LoaderEmblem extends StatelessWidget {
  const _LoaderEmblem({required this.size, required this.pulse});

  final double size;
  final double pulse;

  @override
  Widget build(BuildContext context) {
    return Transform.scale(
      scale: 0.94 + pulse * 0.06,
      child: Container(
        width: size,
        height: size,
        decoration: BoxDecoration(
          shape: BoxShape.circle,
          color: AppColors.card,
          border: Border.all(
            color: AppColors.primary.withValues(alpha: 0.22 + pulse * 0.18),
            width: 1.4,
          ),
          boxShadow: [
            BoxShadow(
              color: AppColors.primary.withValues(alpha: 0.16 + pulse * 0.12),
              blurRadius: 14 + pulse * 8,
              spreadRadius: 0.5,
            ),
          ],
        ),
        padding: EdgeInsets.all(size * 0.16),
        child: Image.asset(
          AppAssets.hadidLogo,
          fit: BoxFit.contain,
          errorBuilder: (_, __, ___) => Icon(
            Icons.currency_exchange_rounded,
            size: size * 0.45,
            color: AppColors.primary,
          ),
        ),
      ),
    );
  }
}

class _ShimmerMessage extends StatelessWidget {
  const _ShimmerMessage({
    required this.text,
    required this.style,
    required this.animation,
  });

  final String text;
  final TextStyle style;
  final Animation<double> animation;

  @override
  Widget build(BuildContext context) {
    return AnimatedBuilder(
      animation: animation,
      builder: (context, _) {
        final t = animation.value;
        return ShaderMask(
          blendMode: BlendMode.srcIn,
          shaderCallback: (bounds) {
            return ui.Gradient.linear(
              Offset(bounds.width * (t * 1.6 - 0.4), 0),
              Offset(bounds.width * (t * 1.6 + 0.15), bounds.height),
              [
                (style.color ?? AppColors.textSecondary).withValues(alpha: 0.45),
                style.color ?? AppColors.textPrimary,
                (style.color ?? AppColors.textSecondary).withValues(alpha: 0.45),
              ],
              const [0.0, 0.5, 1.0],
            );
          },
          child: Text(
            text,
            style: style.copyWith(color: Colors.white),
            textAlign: TextAlign.center,
          ),
        );
      },
    );
  }
}

/// Centered page / section loading body.
class GfPageLoader extends StatelessWidget {
  const GfPageLoader({
    super.key,
    this.message,
    this.size = 64,
    this.hero = false,
  });

  /// Full-viewport branded loader used during app restore / auth checks.
  const GfPageLoader.startup({
    super.key,
    this.message,
  })  : size = 96,
        hero = true;

  final String? message;
  final double size;
  final bool hero;

  @override
  Widget build(BuildContext context) {
    final label = message ?? (hero ? 'common.loading'.tr() : null);
    return Center(
      child: hero
          ? GfLoader.hero(message: label)
          : GfLoader(size: size, message: label),
    );
  }
}

class _GfLoaderPainter extends CustomPainter {
  _GfLoaderPainter({
    required this.progress,
    required this.counter,
    required this.pulse,
    required this.color,
    required this.accent,
  });

  final double progress;
  final double counter;
  final double pulse;
  final Color color;
  final Color accent;

  @override
  void paint(Canvas canvas, Size size) {
    final center = Offset(size.width / 2, size.height / 2);
    final radius = size.shortestSide / 2;

    // Soft expanding bloom
    final bloomPaint = Paint()
      ..color = color.withValues(alpha: 0.07 + pulse * 0.08)
      ..style = PaintingStyle.fill;
    canvas.drawCircle(center, radius * (0.78 + pulse * 0.1), bloomPaint);

    // Outer dashed orbit track
    final trackPaint = Paint()
      ..color = color.withValues(alpha: 0.14)
      ..style = PaintingStyle.stroke
      ..strokeWidth = radius * 0.045
      ..strokeCap = StrokeCap.round;
    canvas.drawCircle(center, radius * 0.78, trackPaint);

    // Outer sweeping arc
    final outerSweep = Paint()
      ..shader = SweepGradient(
        colors: [
          color.withValues(alpha: 0.0),
          color,
          accent.withValues(alpha: 0.85),
          color.withValues(alpha: 0.0),
        ],
        stops: const [0.0, 0.35, 0.55, 1.0],
        transform: GradientRotation(progress * math.pi * 2),
      ).createShader(Rect.fromCircle(center: center, radius: radius))
      ..style = PaintingStyle.stroke
      ..strokeWidth = radius * 0.09
      ..strokeCap = StrokeCap.round;
    canvas.drawArc(
      Rect.fromCircle(center: center, radius: radius * 0.78),
      progress * math.pi * 2,
      math.pi * 1.05,
      false,
      outerSweep,
    );

    // Inner counter-rotating arc
    final innerSweep = Paint()
      ..shader = SweepGradient(
        colors: [
          accent.withValues(alpha: 0.0),
          accent,
          color.withValues(alpha: 0.7),
          accent.withValues(alpha: 0.0),
        ],
        stops: const [0.0, 0.4, 0.65, 1.0],
        transform: GradientRotation(-counter * math.pi * 2),
      ).createShader(Rect.fromCircle(center: center, radius: radius))
      ..style = PaintingStyle.stroke
      ..strokeWidth = radius * 0.07
      ..strokeCap = StrokeCap.round;
    canvas.drawArc(
      Rect.fromCircle(center: center, radius: radius * 0.58),
      -counter * math.pi * 2,
      math.pi * 0.9,
      false,
      innerSweep,
    );

    // Orbiting "coin" dots (currency-exchange feel)
    const coins = 4;
    for (var i = 0; i < coins; i++) {
      final t = (progress + i / coins) % 1.0;
      final angle = t * math.pi * 2;
      final orbit = radius * (0.78 + (i.isEven ? pulse * 0.03 : -pulse * 0.02));
      final pos = Offset(
        center.dx + math.cos(angle) * orbit,
        center.dy + math.sin(angle) * orbit,
      );
      final coinR = radius * (0.095 - i * 0.012) * (0.88 + pulse * 0.18);
      canvas.drawCircle(
        pos,
        coinR + 1.5,
        Paint()..color = color.withValues(alpha: 0.18),
      );
      canvas.drawCircle(
        pos,
        coinR,
        Paint()..color = i.isEven ? color : accent,
      );
      canvas.drawCircle(
        pos.translate(-coinR * 0.22, -coinR * 0.22),
        coinR * 0.28,
        Paint()..color = Colors.white.withValues(alpha: 0.45),
      );
    }

    // Inner breathing core (hidden when a logo emblem sits on top)
    final corePaint = Paint()
      ..color = color.withValues(alpha: 0.12 + pulse * 0.1);
    canvas.drawCircle(center, radius * (0.22 + pulse * 0.04), corePaint);
  }

  @override
  bool shouldRepaint(covariant _GfLoaderPainter oldDelegate) {
    return oldDelegate.progress != progress ||
        oldDelegate.counter != counter ||
        oldDelegate.pulse != pulse ||
        oldDelegate.color != color ||
        oldDelegate.accent != accent;
  }
}
