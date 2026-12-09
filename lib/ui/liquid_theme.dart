import 'dart:ui';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

/// OpenKaraoke — Symmetric Apple Liquid Glass × Neon Green (#D4FF1A) Design System.
/// Pure vertical top-lit architectural lighting (zero slanted diagonal gradients).
class LiquidColors {
  static const bg = Color(0xFF070905);
  static const bgElevated = Color(0xFF11150C);
  static const lime = Color(0xFFD4FF1A);
  static const limeGlow = Color(0xFFC2FA0C);
  static const limeSoft = Color(0x28D4FF1A);
  static const limePale = Color(0xFFE7FF8A);
  static const ink = Color(0xFFF8FAFC);
  static const inkDark = Color(0xFF070905);
  static const muted = Color(0x99F8FAFC);
  static const glassBorder = Color(0x36FFFFFF);
  static const glassBorderSoft = Color(0x1EFFFFFF);
  static const danger = Color(0xFFFB7185);
}

String formatRupiah(int amount) {
  final s = amount.abs().toString();
  final buf = StringBuffer();
  for (int i = 0; i < s.length; i++) {
    if (i > 0 && (s.length - i) % 3 == 0) buf.write('.');
    buf.write(s[i]);
  }
  return '${amount < 0 ? '-' : ''}Rp $buf';
}

String formatDuration(Duration d) {
  final m = d.inMinutes;
  final s = (d.inSeconds % 60).toString().padLeft(2, '0');
  return '$m:$s';
}

ThemeData buildLiquidKaraokeTheme() {
  return ThemeData(
    brightness: Brightness.dark,
    scaffoldBackgroundColor: LiquidColors.bg,
    colorScheme: const ColorScheme.dark(
      primary: LiquidColors.lime,
      onPrimary: LiquidColors.inkDark,
      surface: LiquidColors.bgElevated,
      onSurface: LiquidColors.ink,
    ),
    useMaterial3: true,
  );
}

/// Top-lit Apple Liquid Glass surface (pure vertical sheen — zero diagonal tilt).
class LiquidGlassBox extends StatelessWidget {
  final Widget child;
  final double borderRadius;
  final EdgeInsetsGeometry? padding;
  final double blur;
  final Color? tint;
  final Border? border;

  const LiquidGlassBox({
    super.key,
    required this.child,
    this.borderRadius = 24,
    this.padding,
    this.blur = 24,
    this.tint,
    this.border,
  });

  @override
  Widget build(BuildContext context) {
    return ClipRRect(
      borderRadius: BorderRadius.circular(borderRadius),
      child: BackdropFilter(
        filter: ImageFilter.blur(sigmaX: blur, sigmaY: blur),
        child: Container(
          padding: padding,
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(borderRadius),
            gradient: LinearGradient(
              begin: Alignment.topCenter,
              end: Alignment.bottomCenter,
              colors: tint != null
                  ? [tint!.withValues(alpha: 0.28), tint!.withValues(alpha: 0.14)]
                  : const [
                      Color(0x24FFFFFF),
                      Color(0xA613170F),
                      Color(0xCC090B07),
                    ],
              stops: tint != null ? null : const [0.0, 0.36, 1.0],
            ),
            border: border ?? Border.all(color: LiquidColors.glassBorder, width: 1.0),
            boxShadow: const [
              BoxShadow(
                color: Color(0x66000000),
                blurRadius: 28,
                offset: Offset(0, 12),
              ),
            ],
          ),
          child: child,
        ),
      ),
    );
  }
}

/// Crisp Apple Liquid Glass Segmented Tab Switch (used for Karaoke|Vokal and Auto|Manual).
class LiquidSegmentedSwitch<T> extends StatelessWidget {
  final T value;
  final List<(T, String, IconData?)> options;
  final ValueChanged<T> onChanged;
  final bool compact;

  const LiquidSegmentedSwitch({
    super.key,
    required this.value,
    required this.options,
    required this.onChanged,
    this.compact = false,
  });

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.all(3.5),
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(999),
        color: const Color(0x990C1009),
        border: Border.all(color: LiquidColors.glassBorderSoft),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: options.map((opt) {
          final (val, label, icon) = opt;
          final active = val == value;
          return GestureDetector(
            onTap: () {
              if (!active) {
                HapticFeedback.selectionClick();
                onChanged(val);
              }
            },
            child: AnimatedContainer(
              duration: const Duration(milliseconds: 200),
              curve: Curves.easeOutCubic,
              padding: EdgeInsets.symmetric(
                horizontal: compact ? 12 : 16,
                vertical: compact ? 6 : 8,
              ),
              decoration: BoxDecoration(
                borderRadius: BorderRadius.circular(999),
                color: active ? LiquidColors.lime : Colors.transparent,
              ),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  if (icon != null) ...[
                    Icon(
                      icon,
                      size: compact ? 14 : 15,
                      color: active ? LiquidColors.inkDark : LiquidColors.muted,
                    ),
                    const SizedBox(width: 5),
                  ],
                  Text(
                    label,
                    style: TextStyle(
                      fontSize: compact ? 12 : 13,
                      fontWeight: FontWeight.w800,
                      color: active ? LiquidColors.inkDark : LiquidColors.ink,
                    ),
                  ),
                ],
              ),
            ),
          );
        }).toList(),
      ),
    );
  }
}

/// Circular frosted glass button.
class GlassCircleButton extends StatelessWidget {
  final IconData icon;
  final VoidCallback onTap;
  final double size;
  final bool highlighted;
  final String? tooltip;

  const GlassCircleButton({
    super.key,
    required this.icon,
    required this.onTap,
    this.size = 44,
    this.highlighted = false,
    this.tooltip,
  });

  @override
  Widget build(BuildContext context) {
    final btn = GestureDetector(
      onTap: onTap,
      child: ClipOval(
        child: BackdropFilter(
          filter: ImageFilter.blur(sigmaX: 18, sigmaY: 18),
          child: Container(
            width: size,
            height: size,
            decoration: BoxDecoration(
              shape: BoxShape.circle,
              color: highlighted ? LiquidColors.lime : const Color(0x22FFFFFF),
              border: Border.all(
                color: highlighted ? LiquidColors.lime : LiquidColors.glassBorder,
                width: 1,
              ),
            ),
            child: Icon(
              icon,
              size: size * 0.48,
              color: highlighted ? LiquidColors.inkDark : LiquidColors.ink,
            ),
          ),
        ),
      ),
    );
    return tooltip != null ? Tooltip(message: tooltip!, child: btn) : btn;
  }
}

/// Symmetric overhead Neon Green × Obsidian ambient canvas (ZERO diagonal bias!).
class NeonAmbientBackground extends StatelessWidget {
  final String? artworkUrl;
  final Widget child;

  const NeonAmbientBackground({
    super.key,
    this.artworkUrl,
    required this.child,
  });

  @override
  Widget build(BuildContext context) {
    return Stack(
      fit: StackFit.expand,
      children: [
        const ColoredBox(color: LiquidColors.bg),
        if (artworkUrl != null && artworkUrl!.isNotEmpty)
          Positioned.fill(
            child: ImageFiltered(
              imageFilter: ImageFilter.blur(sigmaX: 54, sigmaY: 54),
              child: Opacity(
                opacity: 0.28,
                child: Image.network(
                  artworkUrl!,
                  fit: BoxFit.cover,
                  errorBuilder: (_, __, ___) => const SizedBox.shrink(),
                ),
              ),
            ),
          ),
        // Centered symmetric top-overhead neon stage glow
        Positioned.fill(
          child: DecoratedBox(
            decoration: BoxDecoration(
              gradient: RadialGradient(
                center: const Alignment(0.0, -1.12),
                radius: 1.15,
                colors: [
                  LiquidColors.limeGlow.withValues(alpha: 0.26),
                  LiquidColors.lime.withValues(alpha: 0.08),
                  Colors.transparent,
                ],
                stops: const [0.0, 0.44, 1.0],
              ),
            ),
          ),
        ),
        // Clean vertical vignette for crisp white text contrast
        const Positioned.fill(
          child: DecoratedBox(
            decoration: BoxDecoration(
              gradient: LinearGradient(
                begin: Alignment.topCenter,
                end: Alignment.bottomCenter,
                colors: [
                  Color(0x14070905),
                  Color(0x70070905),
                  Color(0xE6070905),
                ],
              ),
            ),
          ),
        ),
        child,
      ],
    );
  }
}

/// Clean form input with label strictly above field.
class LiquidFormField extends StatelessWidget {
  final String label;
  final TextEditingController controller;
  final String? hint;
  final bool obscureText;
  final TextInputType? keyboardType;
  final int maxLines;

  const LiquidFormField({
    super.key,
    required this.label,
    required this.controller,
    this.hint,
    this.obscureText = false,
    this.keyboardType,
    this.maxLines = 1,
  });

  @override
  Widget build(BuildContext context) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          label,
          style: const TextStyle(
            fontSize: 12.5,
            fontWeight: FontWeight.w700,
            color: LiquidColors.ink,
          ),
        ),
        const SizedBox(height: 6),
        TextField(
          controller: controller,
          obscureText: obscureText,
          keyboardType: keyboardType,
          maxLines: maxLines,
          style: const TextStyle(color: LiquidColors.ink, fontSize: 14),
          decoration: InputDecoration(
            hintText: hint,
            hintStyle: const TextStyle(color: LiquidColors.muted, fontSize: 13),
            filled: true,
            fillColor: const Color(0x88070905),
            contentPadding: const EdgeInsets.symmetric(horizontal: 14, vertical: 13),
            enabledBorder: OutlineInputBorder(
              borderRadius: BorderRadius.circular(14),
              borderSide: const BorderSide(color: LiquidColors.glassBorderSoft),
            ),
            focusedBorder: OutlineInputBorder(
              borderRadius: BorderRadius.circular(14),
              borderSide: const BorderSide(color: LiquidColors.lime, width: 1.5),
            ),
          ),
        ),
      ],
    );
  }
}
