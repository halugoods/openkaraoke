import 'dart:ui';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import '../liquid_theme.dart';

/// Pure Optical Apple Liquid Glass Navigation Pill (ZERO gradients, icon-only).
/// Lets scrolling content & artwork softly refract underneath.
class FloatingGlassDock extends StatelessWidget {
  final int currentIndex;
  final int queueCount;
  final int remainingSongs;
  final bool vertical;
  final ValueChanged<int> onSelect;

  const FloatingGlassDock({
    super.key,
    required this.currentIndex,
    required this.queueCount,
    required this.remainingSongs,
    required this.onSelect,
    this.vertical = false,
  });

  static const _items = [
    (Icons.home_rounded, 'Beranda'),
    (Icons.play_circle_outline_rounded, 'Pemutar'),
    (Icons.queue_music_rounded, 'Playlist'),
    (Icons.qr_code_rounded, 'Lirik Virtual'),
    (Icons.account_balance_wallet_outlined, 'Kuota'),
  ];

  Widget _pureGlassPill({required Widget child, required EdgeInsets padding}) {
    return RepaintBoundary(
      child: ClipRRect(
        borderRadius: BorderRadius.circular(999),
        child: BackdropFilter(
          filter: ImageFilter.blur(sigmaX: 11, sigmaY: 11, tileMode: TileMode.mirror),
          child: Container(
            padding: padding,
            decoration: BoxDecoration(
              borderRadius: BorderRadius.circular(999),
              color: const Color(0x9E0D100C),
              border: Border.all(color: const Color(0x30FFFFFF), width: 0.9),
              boxShadow: const [
                BoxShadow(
                  color: Color(0x40000000),
                  blurRadius: 18,
                  offset: Offset(0, 8),
                ),
              ],
            ),
            child: child,
          ),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    if (vertical) {
      return _pureGlassPill(
        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 10),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: List.generate(_items.length, (i) {
            return Padding(
              padding: EdgeInsets.only(bottom: i == _items.length - 1 ? 0 : 8),
              child: _buildOrb(i, size: 48),
            );
          }),
        ),
      );
    }

    return Center(
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 360),
        child: _pureGlassPill(
          padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 7),
          child: Row(
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            children: List.generate(_items.length, (i) => _buildOrb(i, size: 50)),
          ),
        ),
      ),
    );
  }

  Widget _buildOrb(int i, {required double size}) {
    final active = currentIndex == i;
    final (icon, tooltip) = _items[i];
    final badgeText = i == 2 && queueCount > 0 && !active
        ? '$queueCount'
        : (i == 4 && remainingSongs > 0 && !active ? '$remainingSongs' : null);

    return Tooltip(
      message: tooltip,
      child: Semantics(
        label: tooltip,
        selected: active,
        button: true,
        child: GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTap: () {
            HapticFeedback.selectionClick();
            onSelect(i);
          },
          child: AnimatedContainer(
            duration: const Duration(milliseconds: 200),
            curve: Curves.easeOutCubic,
            width: size,
            height: size,
            decoration: BoxDecoration(
              shape: BoxShape.circle,
              color: active ? LiquidColors.lime : Colors.transparent,
            ),
            child: Stack(
              clipBehavior: Clip.none,
              alignment: Alignment.center,
              children: [
                Icon(
                  icon,
                  size: active ? 24 : 22,
                  color: active ? LiquidColors.inkDark : LiquidColors.ink.withValues(alpha: 0.88),
                ),
                if (badgeText != null)
                  Positioned(
                    top: 3,
                    right: 3,
                    child: _badge(badgeText),
                  ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Widget _badge(String text) {
    return Container(
      constraints: const BoxConstraints(minWidth: 17, minHeight: 17),
      padding: const EdgeInsets.symmetric(horizontal: 4),
      decoration: BoxDecoration(
        color: LiquidColors.lime,
        borderRadius: BorderRadius.circular(999),
        border: Border.all(color: LiquidColors.bg, width: 1.5),
      ),
      alignment: Alignment.center,
      child: Text(
        text,
        style: const TextStyle(
          fontSize: 9.5,
          fontWeight: FontWeight.w900,
          color: LiquidColors.inkDark,
        ),
      ),
    );
  }
}
