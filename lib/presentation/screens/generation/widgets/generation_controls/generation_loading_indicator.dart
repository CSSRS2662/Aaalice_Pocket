import 'package:flutter/material.dart';

import '../../../../providers/generation/generation_models.dart';

class GenerationLoadingIndicator extends StatefulWidget {
  const GenerationLoadingIndicator({super.key, required this.style});

  final GenerationLoadingStyle style;

  @override
  State<GenerationLoadingIndicator> createState() =>
      _GenerationLoadingIndicatorState();
}

class _GenerationLoadingIndicatorState extends State<GenerationLoadingIndicator>
    with SingleTickerProviderStateMixin {
  late final _clock = AnimationController(vsync: this);

  Duration get _period => switch (widget.style) {
    GenerationLoadingStyle.dots => const Duration(milliseconds: 1300),
    GenerationLoadingStyle.focus => const Duration(milliseconds: 1650),
    GenerationLoadingStyle.bars => const Duration(milliseconds: 1150),
  };

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (MediaQuery.disableAnimationsOf(context)) {
      _clock.stop();
    } else if (!_clock.isAnimating) {
      _clock.repeat(period: _period);
    }
  }

  @override
  void didUpdateWidget(covariant GenerationLoadingIndicator oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.style != oldWidget.style && _clock.isAnimating) {
      _clock.repeat(period: _period);
    }
  }

  @override
  Widget build(BuildContext context) => RepaintBoundary(
    child: CustomPaint(
      size: const Size.square(18),
      painter: _LoadingPainter(
        style: widget.style,
        color: Theme.of(context).colorScheme.primary,
        clock: MediaQuery.disableAnimationsOf(context) ? null : _clock,
      ),
    ),
  );

  @override
  void dispose() {
    _clock.dispose();
    super.dispose();
  }
}

class _LoadingPainter extends CustomPainter {
  _LoadingPainter({
    required this.style,
    required this.color,
    required this.clock,
  }) : super(repaint: clock);

  final GenerationLoadingStyle style;
  final Color color;
  final Animation<double>? clock;
  final Paint _paint = Paint()
    ..strokeWidth = 1
    ..strokeCap = StrokeCap.round;

  static final _sparkle = Path()
    ..moveTo(0, -4.5)
    ..quadraticBezierTo(0.9, -0.9, 4.5, 0)
    ..quadraticBezierTo(0.9, 0.9, 0, 4.5)
    ..quadraticBezierTo(-0.9, 0.9, -4.5, 0)
    ..quadraticBezierTo(-0.9, -0.9, 0, -4.5)
    ..close();

  @override
  void paint(Canvas canvas, Size size) {
    final phase = clock?.value ?? 0.30;
    canvas.save();
    canvas.translate(size.width / 2, size.height / 2);
    switch (style) {
      case GenerationLoadingStyle.dots:
        _paintDots(canvas, phase);
      case GenerationLoadingStyle.focus:
        _paintFocus(canvas, phase);
      case GenerationLoadingStyle.bars:
        _paintBars(canvas, phase);
    }
    canvas.restore();
  }

  void _paintDots(Canvas canvas, double phase) {
    for (var row = 0; row < 2; row++) {
      for (var column = 0; column < 3; column++) {
        final wave = _pulse(
          phase - (column * 100 + row * 250) / 1300,
          peak: 0.33,
          end: 0.75,
        );
        _paint.color = color.withValues(alpha: 0.40 + 0.60 * wave);
        canvas.drawCircle(
          Offset((column - 1) * 5.0, (row - 0.5) * 5),
          1.2 + 0.7 * wave,
          _paint,
        );
      }
    }
  }

  void _paintFocus(Canvas canvas, double phase) {
    final approach = _ease(phase / 0.42);
    final reappear = _ease((phase - 0.70) / 0.30);
    final edge = phase < 0.70 ? 7 - approach * 2 : 7.0;
    _paint.color = color.withValues(alpha: 0.65 * (1 - approach + reappear));
    for (final x in const [-1.0, 1.0]) {
      for (final y in const [-1.0, 1.0]) {
        final corner = Offset(x * edge, y * edge);
        canvas.drawLine(corner, corner - Offset(x * 3, 0), _paint);
        canvas.drawLine(corner, corner - Offset(0, y * 3), _paint);
      }
    }
    final glow = _ease(phase / 0.46) * (1 - _ease((phase - 0.68) / 0.32));
    _paint.color = color.withValues(alpha: 0.45 + 0.55 * glow);
    canvas.drawPath(_sparkle, _paint);
  }

  void _paintBars(Canvas canvas, double phase) {
    for (var index = 0; index < 3; index++) {
      final wave = _pulse(phase - index * 0.10, peak: 0.32, end: 0.70);
      _paint.color = color.withValues(alpha: 0.48 + 0.52 * wave);
      canvas.drawRRect(
        RRect.fromRectAndRadius(
          Rect.fromCenter(
            center: Offset((index - 1) * 4.0, 0),
            width: 2,
            height: 5.4 + 6.6 * wave,
          ),
          const Radius.circular(1),
        ),
        _paint,
      );
    }
  }

  static double _pulse(
    double phase, {
    required double peak,
    required double end,
  }) {
    final position = phase % 1;
    return position < peak
        ? _ease(position / peak)
        : 1 - _ease((position - peak) / (end - peak));
  }

  static double _ease(double value) {
    final t = value.clamp(0.0, 1.0);
    return t * t * (3 - 2 * t);
  }

  @override
  bool shouldRepaint(covariant _LoadingPainter oldDelegate) =>
      style != oldDelegate.style ||
      color != oldDelegate.color ||
      clock != oldDelegate.clock;
}
