import 'dart:math' as math;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import '../liquid_theme.dart';

/// Controller for [LiquidPinField] to trigger error shake + haptic vibration + auto-reset to 0.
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

  /// Vibrates, shakes the 6 PIN boxes in crimson, and resets input back to 0 digits.
  void triggerError(String message) {
    _errorMessage = message;
    HapticFeedback.heavyImpact();
    Future.delayed(const Duration(milliseconds: 90), () {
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

/// Luxury 6-Digit Liquid Glass PIN Input:
/// - Strictly capped at [length] digits (default 6) — cannot enter more than 6 digits.
/// - Auto-fires [onCompleted] immediately on the 6th digit.
/// - On wrong PIN ([controller.triggerError]): vibrates, plays damped horizontal shake,
///   highlights boxes in error red, and automatically resets input back to 0 digits.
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
      duration: const Duration(milliseconds: 420),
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
            fontSize: 12,
            fontWeight: FontWeight.w700,
            color: LiquidColors.muted,
            letterSpacing: 0.2,
          ),
        ),
        const SizedBox(height: 8),
        GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTap: () => _focusNode.requestFocus(),
          child: AnimatedBuilder(
            animation: _shakeCtrl,
            builder: (context, child) {
              final t = _shakeCtrl.value;
              final dx = math.sin(t * math.pi * 6) * (1.0 - t) * 14.0;
              return Transform.translate(offset: Offset(dx, 0), child: child);
            },
            child: Stack(
              alignment: Alignment.center,
              children: [
                // 6 Visual Liquid Glass PIN Slots
                Row(
                  mainAxisAlignment: MainAxisAlignment.spaceBetween,
                  children: List.generate(widget.length, (i) {
                    final filled = i < value.length;
                    final isActive = focused && i == value.length && !_isErrorFlash;
                    final borderColor = _isErrorFlash
                        ? LiquidColors.danger
                        : (isActive
                            ? LiquidColors.lime
                            : (filled ? LiquidColors.lime.withValues(alpha: 0.55) : LiquidColors.glassBorderSoft));
                    return Expanded(
                      child: Container(
                        height: 52,
                        margin: EdgeInsets.symmetric(horizontal: i == 0 || i == widget.length - 1 ? 2 : 3.5),
                        decoration: BoxDecoration(
                          color: _isErrorFlash
                              ? LiquidColors.danger.withValues(alpha: 0.14)
                              : const Color(0x8A070905),
                          borderRadius: BorderRadius.circular(14),
                          border: Border.all(
                            color: borderColor,
                            width: (_isErrorFlash || isActive) ? 1.8 : 1.1,
                          ),
                          boxShadow: isActive
                              ? [
                                  BoxShadow(
                                    color: LiquidColors.lime.withValues(alpha: 0.22),
                                    blurRadius: 12,
                                  ),
                                ]
                              : null,
                        ),
                        alignment: Alignment.center,
                        child: AnimatedScale(
                          scale: filled ? 1.0 : 0.0,
                          duration: const Duration(milliseconds: 140),
                          curve: Curves.easeOutBack,
                          child: Container(
                            width: 12,
                            height: 12,
                            decoration: BoxDecoration(
                              shape: BoxShape.circle,
                              color: _isErrorFlash ? LiquidColors.danger : LiquidColors.lime,
                              boxShadow: [
                                BoxShadow(
                                  color: (_isErrorFlash ? LiquidColors.danger : LiquidColors.lime)
                                      .withValues(alpha: 0.5),
                                  blurRadius: 8,
                                ),
                              ],
                            ),
                          ),
                        ),
                      ),
                    );
                  }),
                ),
                // Hidden native numeric input capturing keyboard & paste strictly up to [length] digits
                Opacity(
                  opacity: 0.01,
                  child: SizedBox(
                    height: 52,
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
            padding: const EdgeInsets.only(top: 7),
            child: Row(
              children: [
                const Icon(Icons.error_outline_rounded, size: 14, color: LiquidColors.danger),
                const SizedBox(width: 5),
                Expanded(
                  child: Text(
                    err,
                    style: const TextStyle(
                      color: LiquidColors.danger,
                      fontSize: 12,
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                ),
              ],
            ),
          )
        else if (widget.helperText != null)
          Padding(
            padding: const EdgeInsets.only(top: 6),
            child: Text(
              widget.helperText!,
              style: const TextStyle(fontSize: 11.5, color: LiquidColors.muted),
            ),
          ),
      ],
    );
  }
}
