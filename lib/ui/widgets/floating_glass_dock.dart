import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import '../liquid_theme.dart';

/// Luxury Icon-Only Symmetric Top-Lit Liquid Glass Navigation Pill.
/// Zero text labels for a sleek, minimal flagship feel (with semantic tooltips).
///  0: Beranda | 1: Pemutar | 2: Playlist | 3: Lirik Virtual | 4: Kuota & Pengaturan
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

  @override
  Widget build(BuildContext context) {
    if (vertical) {
      return LiquidGlassBox(
        borderRadius: 999,
        blur: 30,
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
        constraints: const BoxConstraints(maxWidth: 368),
        child: LiquidGlassBox(
          borderRadius: 999,
          blur: 30,
          padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 7),
          child: Row(
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            children: List.generate(_items.length, (i) => _buildOrb(i, size: 52)),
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
            duration: const Duration(milliseconds: 220),
            curve: Curves.easeOutCubic,
            width: size,
            height: size,
            decoration: BoxDecoration(
              shape: BoxShape.circle,
              color: active ? LiquidColors.lime : Colors.transparent,
              boxShadow: active
                  ? [
                      BoxShadow(
                        color: LiquidColors.lime.withValues(alpha: 0.34),
                        blurRadius: 18,
                        offset: const Offset(0, 4),
                      ),
                    ]
                  : null,
            ),
            child: Stack(
              clipBehavior: Clip.none,
              alignment: Alignment.center,
              children: [
                Icon(
                  icon,
                  size: active ? 25 : 23,
                  color: active ? LiquidColors.inkDark : LiquidColors.ink.withValues(alpha: 0.88),
                ),
                if (badgeText != null)
                  Positioned(
                    top: 4,
                    right: 4,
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
