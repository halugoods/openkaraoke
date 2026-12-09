import 'dart:math' as math;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import '../liquid_theme.dart';

/// Controller for [LiquidPinField]: triggers subtle shake + vibration + auto-reset to 0.
class LiquidPinController extends ChangeNotifier {
  final TextEditingController textController = TextEditingController();
  VoidCallback? _onShake;
  String? _errorMessage;

  String get text => textController.text;
  String? get errorMessage => _errorMessage;

  void _attach(VoidCallback onShake) {
    _onShake = onShake;
  }

  void _detach() {
    _onShake = null;
  }

  /// Vibrates, plays subtle horizontal shake, and resets input back to 0 digits.
  void triggerError(String message) {
    _errorMessage = message;
    HapticFeedback.heavyImpact();
    Future.delayed(const Duration(milliseconds: 80), () {
      HapticFeedback.vibrate();
    });
    _onShake?.call();
    notifyListeners();
  }

  void clearError() {
    if (_errorMessage != null) {
      _errorMessage = null;
      notifyListeners();
    }
  }

  void clear() {
    textController.clear();
    notifyListeners();
  }

  @override
  void dispose() {
    textController.dispose();
    super.dispose();
  }
}

/// Clean, understated 6-digit PIN field:
/// - Strictly capped at [length] digits (default 6) — cannot type or paste > 6 digits.
/// - Minimal single-capsule iOS-style dot indicator (zero flashy neon boxes).
/// - Auto-fires [onCompleted] on the 6th digit; on error vibrates, shakes, and resets to 0.
class LiquidPinField extends StatefulWidget {
  final String label;
  final String? helperText;
  final int length;
  final LiquidPinController controller;
  final ValueChanged<String>? onCompleted;
  final bool autofocus;

  const LiquidPinField({
    super.key,
    required this.label,
    required this.controller,
    this.helperText,
    this.length = 6,
    this.onCompleted,
    this.autofocus = false,
  });

  @override
  State<LiquidPinField> createState() => _LiquidPinFieldState();
}

class _LiquidPinFieldState extends State<LiquidPinField> with SingleTickerProviderStateMixin {
  late final AnimationController _shakeCtrl;
  final FocusNode _focusNode = FocusNode();
  bool _isErrorFlash = false;
  bool _lockedDuringReset = false;

  @override
  void initState() {
    super.initState();
    _shakeCtrl = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 380),
    );
    _shakeCtrl.addStatusListener((status) {
      if (status == AnimationStatus.completed && mounted) {
        widget.controller.textController.clear();
        setState(() {
          _isErrorFlash = false;
          _lockedDuringReset = false;
        });
        _focusNode.requestFocus();
      }
    });
    widget.controller._attach(_runShakeAndReset);
    widget.controller.textController.addListener(_handleTextChange);
    widget.controller.addListener(_onControllerUpdate);
    _focusNode.addListener(_onFocusChange);
  }

  @override
  void dispose() {
    widget.controller._detach();
    widget.controller.textController.removeListener(_handleTextChange);
    widget.controller.removeListener(_onControllerUpdate);
    _focusNode.removeListener(_onFocusChange);
    _focusNode.dispose();
    _shakeCtrl.dispose();
    super.dispose();
  }

  void _onControllerUpdate() {
    if (mounted) setState(() {});
  }

  void _onFocusChange() {
    if (mounted) setState(() {});
  }

  void _runShakeAndReset() {
    if (!mounted) return;
    setState(() {
      _isErrorFlash = true;
      _lockedDuringReset = true;
    });
    _shakeCtrl.forward(from: 0);
  }

  void _handleTextChange() {
    if (!mounted) return;
    final raw = widget.controller.textController.text;
    final digits = raw.replaceAll(RegExp(r'[^0-9]'), '');
    final clamped = digits.length > widget.length ? digits.substring(0, widget.length) : digits;
    if (clamped != raw) {
      widget.controller.textController.value = TextEditingValue(
        text: clamped,
        selection: TextSelection.collapsed(offset: clamped.length),
      );
      return;
    }

    if (clamped.isNotEmpty && !_isErrorFlash) {
      widget.controller.clearError();
    }
    setState(() {});

    if (clamped.length == widget.length && !_lockedDuringReset) {
      HapticFeedback.selectionClick();
      widget.onCompleted?.call(clamped);
    }
  }

  @override
  Widget build(BuildContext context) {
    final value = widget.controller.textController.text;
    final err = widget.controller.errorMessage;
    final focused = _focusNode.hasFocus;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: [
        Text(
          widget.label,
          style: const TextStyle(
            fontSize: 12.5,
            fontWeight: FontWeight.w700,
            color: LiquidColors.ink,
          ),
        ),
        const SizedBox(height: 6),
        GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTap: () => _focusNode.requestFocus(),
          child: AnimatedBuilder(
            animation: _shakeCtrl,
            builder: (context, child) {
              final t = _shakeCtrl.value;
              final dx = math.sin(t * math.pi * 6) * (1.0 - t) * 10.0;
              return Transform.translate(offset: Offset(dx, 0), child: child);
            },
            child: Stack(
              alignment: Alignment.center,
              children: [
                // Clean, minimal single input container with 6 understated dots
                Container(
                  height: 48,
                  padding: const EdgeInsets.symmetric(horizontal: 16),
                  decoration: BoxDecoration(
                    color: const Color(0x66070905),
                    borderRadius: BorderRadius.circular(14),
                    border: Border.all(
                      color: _isErrorFlash
                          ? LiquidColors.danger
                          : (focused ? LiquidColors.lime : LiquidColors.glassBorderSoft),
                      width: (_isErrorFlash || focused) ? 1.4 : 1.0,
                    ),
                  ),
                  child: Row(
                    mainAxisAlignment: MainAxisAlignment.center,
                    children: List.generate(widget.length, (i) {
                      final filled = i < value.length;
                      return Container(
                        width: 11,
                        height: 11,
                        margin: const EdgeInsets.symmetric(horizontal: 9),
                        decoration: BoxDecoration(
                          shape: BoxShape.circle,
                          color: filled
                              ? (_isErrorFlash ? LiquidColors.danger : LiquidColors.ink)
                              : Colors.transparent,
                          border: Border.all(
                            color: _isErrorFlash
                                ? LiquidColors.danger
                                : (filled ? LiquidColors.ink : const Color(0x4DFFFFFF)),
                            width: 1.4,
                          ),
                        ),
                      );
                    }),
                  ),
                ),
                // Hidden native numeric TextField enforcing strict 6-digit cap
                Opacity(
                  opacity: 0.01,
                  child: SizedBox(
                    height: 48,
                    child: TextField(
                      controller: widget.controller.textController,
                      focusNode: _focusNode,
                      autofocus: widget.autofocus,
                      readOnly: _lockedDuringReset,
                      keyboardType: TextInputType.number,
                      enableInteractiveSelection: false,
                      showCursor: false,
                      maxLength: widget.length,
                      inputFormatters: [
                        FilteringTextInputFormatter.digitsOnly,
                        LengthLimitingTextInputFormatter(widget.length),
                      ],
                      decoration: const InputDecoration(
                        counterText: '',
                        border: InputBorder.none,
                        contentPadding: EdgeInsets.zero,
                      ),
                    ),
                  ),
                ),
              ],
            ),
          ),
        ),
        if (err != null && err.isNotEmpty)
          Padding(
            padding: const EdgeInsets.only(top: 6),
            child: Text(
              err,
              style: const TextStyle(
                color: LiquidColors.danger,
                fontSize: 12,
                fontWeight: FontWeight.w600,
              ),
            ),
          )
        else if (widget.helperText != null)
          Padding(
            padding: const EdgeInsets.only(top: 5),
            child: Text(
              widget.helperText!,
              style: const TextStyle(fontSize: 11.5, color: LiquidColors.muted),
            ),
          ),
      ],
    );
  }
}
