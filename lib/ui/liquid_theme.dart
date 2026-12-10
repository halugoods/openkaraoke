import 'dart:ui';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

/// OpenKaraoke — Adaptive Optical Apple Liquid Glass × Neon Green (#D4FF1A) Design System.
/// Pure translucent glass refraction that adapts seamlessly to active artwork & dark studio canvas.
class LiquidColors {
  static const bg = Color(0xFF070905);
  static const bgElevated = Color(0xFF11150E);
  static const lime = Color(0xFFD4FF1A);
  static const limeGlow = Color(0xFFC2FA0C);
  static const limeSoft = Color(0x22D4FF1A);
  static const limePale = Color(0xFFE7FF8A);
  static const ink = Color(0xFFF8FAFC);
  static const inkDark = Color(0xFF070905);
  static const muted = Color(0x99F8FAFC);
  static const glassFill = Color(0x46121810);
  static const glassBorder = Color(0x30FFFFFF);
  static const glassBorderSoft = Color(0x1AFFFFFF);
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

/// Pure Optical Translucent Apple Liquid Glass surface (ZERO flat/band gradients).
/// Uses Flutter's [BackdropGroup] (`BackdropFilter.grouped`) when inside a shared group
/// so 100% real-time frosted blur stays active across all cards with only 1 GPU blur pass.
class LiquidGlassBox extends StatelessWidget {
  final Widget child;
  final double borderRadius;
  final EdgeInsetsGeometry? padding;
  final double blur;
  final Color? tint;
  final Border? border;
  final bool useSharedGroup;

  const LiquidGlassBox({
    super.key,
    required this.child,
    this.borderRadius = 24,
    this.padding,
    this.blur = 11,
    this.tint,
    this.border,
    this.useSharedGroup = true,
  });

  @override
  Widget build(BuildContext context) {
    final effectiveBlur = blur >= 22 ? 12.0 : blur.clamp(6.0, 12.0);
    final filter = ImageFilter.blur(
      sigmaX: effectiveBlur,
      sigmaY: effectiveBlur,
      tileMode: TileMode.mirror,
    );
    final box = Container(
      padding: padding,
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(borderRadius),
        color: tint != null ? tint!.withValues(alpha: 0.24) : const Color(0x8E131911),
        border: border ?? Border.all(color: LiquidColors.glassBorder, width: 0.9),
        boxShadow: const [
          BoxShadow(
            color: Color(0x3D000000),
            blurRadius: 16,
            offset: Offset(0, 6),
          ),
        ],
      ),
      child: child,
    );
    final group = useSharedGroup ? BackdropGroup.of(context) : null;
    return RepaintBoundary(
      child: ClipRRect(
        borderRadius: BorderRadius.circular(borderRadius),
        child: group != null
            ? BackdropFilter.grouped(filter: filter, child: box)
            : BackdropFilter(filter: filter, child: box),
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
        color: const Color(0x7A0C0F0A),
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

/// Circular frosted glass button (lightweight specular finish — zero per-button GPU blur overhead).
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
      behavior: HitTestBehavior.opaque,
      onTap: onTap,
      child: Container(
        width: size,
        height: size,
        decoration: BoxDecoration(
          shape: BoxShape.circle,
          color: highlighted ? LiquidColors.lime : const Color(0x28FFFFFF),
          border: Border.all(
            color: highlighted ? LiquidColors.lime : LiquidColors.glassBorder,
            width: 0.9,
          ),
        ),
        child: Icon(
          icon,
          size: size * 0.48,
          color: highlighted ? LiquidColors.inkDark : LiquidColors.ink,
        ),
      ),
    );
    return tooltip != null ? Tooltip(message: tooltip!, child: btn) : btn;
  }
}

/// Adaptive Ambient Background:
/// Softly refracts active track artwork through deep frosted obsidian so Liquid Glass panels
/// naturally pick up elegant color tones from the playing music without harsh gradient bands.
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
    final hasArt = artworkUrl != null && artworkUrl!.isNotEmpty;
    return Stack(
      fit: StackFit.expand,
      children: [
        const ColoredBox(color: Color(0xFF0A0E08)),
        // Organic multi-orb atmospheric light pools so frosted Liquid Glass panels & navbar
        // refract living botanical depth even when idle (ZERO diagonal streaks, ZERO flat bands)
        Positioned.fill(
          child: DecoratedBox(
            decoration: BoxDecoration(
              gradient: RadialGradient(
                center: const Alignment(-0.36, -0.76),
                radius: 1.05,
                colors: [
                  LiquidColors.limeGlow.withValues(alpha: hasArt ? 0.14 : 0.28),
                  Color.fromRGBO(96, 128, 22, hasArt ? 0.08 : 0.16),
                  Colors.transparent,
                ],
                stops: const [0.0, 0.46, 1.0],
              ),
            ),
          ),
        ),
        Positioned.fill(
          child: DecoratedBox(
            decoration: BoxDecoration(
              gradient: RadialGradient(
                center: const Alignment(0.86, 0.08),
                radius: 0.98,
                colors: [
                  Color.fromRGBO(52, 211, 153, hasArt ? 0.10 : 0.20),
                  Color.fromRGBO(20, 83, 45, hasArt ? 0.06 : 0.12),
                  Colors.transparent,
                ],
                stops: const [0.0, 0.48, 1.0],
              ),
            ),
          ),
        ),
        Positioned.fill(
          child: DecoratedBox(
            decoration: BoxDecoration(
              gradient: RadialGradient(
                center: const Alignment(-0.52, 0.92),
                radius: 0.96,
                colors: [
                  Color.fromRGBO(163, 230, 53, hasArt ? 0.12 : 0.22),
                  Color.fromRGBO(39, 57, 18, hasArt ? 0.07 : 0.13),
                  Colors.transparent,
                ],
                stops: const [0.0, 0.50, 1.0],
              ),
            ),
          ),
        ),
        if (hasArt)
          Positioned.fill(
            child: RepaintBoundary(
              child: Opacity(
                opacity: 0.36,
                child: Image.network(
                  artworkUrl!,
                  cacheWidth: 36,
                  cacheHeight: 36,
                  filterQuality: FilterQuality.low,
                  fit: BoxFit.cover,
                  errorBuilder: (_, __, ___) => const SizedBox.shrink(),
                ),
              ),
            ),
          ),
        const Positioned.fill(
          child: ColoredBox(color: Color(0x28070905)),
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
            fillColor: const Color(0x66070905),
            contentPadding: const EdgeInsets.symmetric(horizontal: 14, vertical: 13),
            enabledBorder: OutlineInputBorder(
              borderRadius: BorderRadius.circular(14),
              borderSide: const BorderSide(color: LiquidColors.glassBorderSoft),
            ),
            focusedBorder: OutlineInputBorder(
              borderRadius: BorderRadius.circular(14),
              borderSide: const BorderSide(color: LiquidColors.lime, width: 1.4),
            ),
          ),
        ),
      ],
    );
  }
}
