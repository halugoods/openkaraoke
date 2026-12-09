import 'dart:ui';
import 'package:flutter/material.dart';

/// Samhao HM Neon Green (#D4FF1A / #C2FA0C) × Apple Liquid Glass Design System.
class LiquidColors {
  static const bg = Color(0xFF070905);
  static const bgElevated = Color(0xFF11150C);
  static const lime = Color(0xFFD4FF1A);
  static const limeGlow = Color(0xFFC2FA0C);
  static const limeSoft = Color(0x28D4FF1A);
  static const limePale = Color(0xFFF3FFC4);
  static const ink = Color(0xFFF8FAFC);
  static const inkDark = Color(0xFF070905);
  static const muted = Color(0x99F8FAFC);
  static const glassBorder = Color(0x38FFFFFF);
  static const glassBorderSoft = Color(0x1FFFFFFF);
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

/// True Apple Liquid Glass surface: BackdropFilter blur + specular top rim + smoked depth.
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
              begin: Alignment.topLeft,
              end: Alignment.bottomRight,
              colors: tint != null
                  ? [tint!.withValues(alpha: 0.30), tint!.withValues(alpha: 0.14)]
                  : const [
                      Color(0x28FFFFFF),
                      Color(0x9A13180E),
                      Color(0xBD090C06),
                    ],
            ),
            border: border ?? Border.all(color: LiquidColors.glassBorder, width: 1.0),
            boxShadow: const [
              BoxShadow(
                color: Color(0x66000000),
                blurRadius: 32,
                offset: Offset(0, 14),
              ),
            ],
          ),
          child: child,
        ),
      ),
    );
  }
}

/// Circular frosted glass button (matches Reference 1 top-right action circles).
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

/// Painterly Samhao HM Neon Green × Obsidian ambient canvas with optional blurred album artwork glow.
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
                opacity: 0.34,
                child: Image.network(
                  artworkUrl!,
                  fit: BoxFit.cover,
                  errorBuilder: (_, __, ___) => const SizedBox.shrink(),
                ),
              ),
            ),
          ),
        // Top-left luminous Samhao HM Neon Green + gallery-white silk wash (Ref 1 + Samhao Green)
        Positioned.fill(
          child: DecoratedBox(
            decoration: BoxDecoration(
              gradient: RadialGradient(
                center: const Alignment(-0.85, -0.95),
                radius: 1.05,
                colors: [
                  const Color(0x70FFFFFF),
                  LiquidColors.limeGlow.withValues(alpha: 0.42),
                  LiquidColors.limeGlow.withValues(alpha: 0.12),
                  Colors.transparent,
                ],
                stops: const [0.0, 0.24, 0.56, 1.0],
              ),
            ),
          ),
        ),
        // Soft bottom-right acid chartreuse atmosphere
        Positioned.fill(
          child: DecoratedBox(
            decoration: BoxDecoration(
              gradient: RadialGradient(
                center: const Alignment(0.92, 0.88),
                radius: 0.95,
                colors: [
                  LiquidColors.lime.withValues(alpha: 0.16),
                  Colors.transparent,
                ],
              ),
            ),
          ),
        ),
        // Gentle vertical vignette so white typography stays AAA sharp
        const Positioned.fill(
          child: DecoratedBox(
            decoration: BoxDecoration(
              gradient: LinearGradient(
                begin: Alignment.topCenter,
                end: Alignment.bottomCenter,
                colors: [
                  Color(0x18070905),
                  Color(0x78070905),
                  Color(0xDA070905),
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

/// Clean form input following NUSA standard (label outside/above container, 14px radius, lime focus).
class LiquidFormField extends StatelessWidget {
  final String label;
  final TextEditingController controller;
  final String? hint;
  final bool obscureText;
  final TextInputType? keyboardType;
  final int maxLines;
  final Widget? suffix;
  final ValueChanged<String>? onSubmitted;

  const LiquidFormField({
    super.key,
    required this.label,
    required this.controller,
    this.hint,
    this.obscureText = false,
    this.keyboardType,
    this.maxLines = 1,
    this.suffix,
    this.onSubmitted,
  });

  @override
  Widget build(BuildContext context) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: [
        Text(
          label,
          style: const TextStyle(
            fontSize: 12.5,
            fontWeight: FontWeight.w600,
            color: LiquidColors.muted,
          ),
        ),
        const SizedBox(height: 6),
        TextField(
          controller: controller,
          obscureText: obscureText,
          keyboardType: keyboardType,
          maxLines: maxLines,
          onSubmitted: onSubmitted,
          style: const TextStyle(color: LiquidColors.ink, fontSize: 14.5),
          decoration: InputDecoration(
            hintText: hint,
            hintStyle: const TextStyle(color: Color(0x66F8FAFC), fontSize: 14),
            filled: true,
            fillColor: const Color(0x880B0E08),
            suffixIcon: suffix,
            contentPadding: const EdgeInsets.symmetric(horizontal: 14, vertical: 13),
            enabledBorder: OutlineInputBorder(
              borderRadius: BorderRadius.circular(14),
              borderSide: const BorderSide(color: LiquidColors.glassBorderSoft, width: 1.1),
            ),
            focusedBorder: OutlineInputBorder(
              borderRadius: BorderRadius.circular(14),
              borderSide: const BorderSide(color: LiquidColors.lime, width: 1.6),
            ),
          ),
        ),
      ],
    );
  }
}
