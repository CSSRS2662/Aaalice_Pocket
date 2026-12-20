import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';

import '../../../l10n/app_localizations.dart';

class GenerationDotField extends StatefulWidget {
  const GenerationDotField({super.key});

  static const double spacing = 16;
  static const double maxDotRadius = 3;
  static const double edgeInset = 12;

  @override
  State<GenerationDotField> createState() => _GenerationDotFieldState();
}

class _GenerationDotFieldState extends State<GenerationDotField>
    with SingleTickerProviderStateMixin {
  /// Cap repaint cadence to ~30 fps: the 8s/10s focus paths drift slowly, so
  /// 30 fps looks identical while cutting 120 Hz frame work by 75%.
  static const int _minRepaintIntervalUs = 33333;

  late final _motion = DotFieldMotion(math.Random());
  late final _clock = AnimationController(
    vsync: this,
    duration: const Duration(seconds: 60),
  );
  late final _repaintNotifier = _ThrottledRepaintNotifier(
    source: _clock,
    minIntervalUs: _minRepaintIntervalUs,
  );
  late final _buffers = _DotFieldAtlasBuffers();
  late final ui.Image _dotSprite = _bakeDotSprite();
  bool _reducedMotion = true;
  double _elapsed = 0;

  double get _seconds =>
      _elapsed +
      (_clock.isAnimating
          ? (_clock.lastElapsedDuration?.inMicroseconds ?? 0) / 1000000
          : 0);

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final reduced = MediaQuery.disableAnimationsOf(context);
    if (reduced == _reducedMotion) return;
    _reducedMotion = reduced;
    if (reduced) {
      _elapsed = _seconds;
      _clock.stop();
      _repaintNotifier.reset();
    } else {
      _repaintNotifier.reset();
      _clock.repeat();
    }
  }

  @override
  void dispose() {
    _repaintNotifier.dispose();
    _clock.dispose();
    _dotSprite.dispose();
    super.dispose();
  }

  static ui.Image _bakeDotSprite() {
    final recorder = ui.PictureRecorder();
    final canvas = Canvas(recorder);
    final paint = Paint()
      ..color = const Color(0xFFFFFFFF)
      ..isAntiAlias = true;
    canvas.drawCircle(
      const Offset(_DotFieldPainter._spriteHalf, _DotFieldPainter._spriteHalf),
      _DotFieldPainter._spriteRadius,
      paint,
    );
    final picture = recorder.endRecording();
    try {
      return picture.toImageSync(
        _DotFieldPainter._spriteSize,
        _DotFieldPainter._spriteSize,
      );
    } finally {
      picture.dispose();
    }
  }

  @override
  Widget build(BuildContext context) => Semantics(
    label: AppLocalizations.of(context)?.generation_generating,
    child: RepaintBoundary(
      key: const ValueKey('generation-dot-field'),
      child: CustomPaint(
        painter: _DotFieldPainter(
          repaint: _repaintNotifier,
          seconds: () => _seconds,
          motion: _motion,
          color: Theme.of(context).colorScheme.primary,
          reducedMotion: _reducedMotion,
          sprite: _dotSprite,
          buffers: _buffers,
        ),
        child: const SizedBox.expand(),
      ),
    ),
  );
}

class _ThrottledRepaintNotifier extends ChangeNotifier {
  _ThrottledRepaintNotifier({
    required this.source,
    required this.minIntervalUs,
  }) {
    source.addListener(_onTick);
  }

  final AnimationController source;
  final int minIntervalUs;
  int _lastNotifiedUs = -1;

  void reset() {
    _lastNotifiedUs = -1;
  }

  void _onTick() {
    final elapsedUs = source.lastElapsedDuration?.inMicroseconds ?? 0;
    if (_lastNotifiedUs < 0 ||
        elapsedUs < _lastNotifiedUs ||
        elapsedUs - _lastNotifiedUs >= minIntervalUs) {
      _lastNotifiedUs = elapsedUs;
      notifyListeners();
    }
  }

  @override
  void dispose() {
    source.removeListener(_onTick);
    super.dispose();
  }
}

/// Reusable typed-data scratch buffers so painting allocates zero memory.
class _DotFieldAtlasBuffers {
  int _capacity = 0;
  Float32List transforms = Float32List(0);
  Float32List rects = Float32List(0);
  Int32List colors = Int32List(0);
  final Paint atlasPaint = Paint()..filterQuality = FilterQuality.medium;

  void ensureCapacity(int count) {
    if (count <= _capacity) return;
    _capacity = count;
    transforms = Float32List(count * 4);
    rects = Float32List(count * 4);
    colors = Int32List(count);
    final spriteExtent = _DotFieldPainter._spriteSize.toDouble();
    for (var i = 0; i < count; i++) {
      final base = i * 4;
      rects[base] = 0;
      rects[base + 1] = 0;
      rects[base + 2] = spriteExtent;
      rects[base + 3] = spriteExtent;
    }
  }
}

/// Closed cubic paths keep both moving foci inside the normalized canvas.
class DotFieldMotion {
  DotFieldMotion(math.Random random)
    : _paths = List.generate(2, (_) => _FocusPath(random));

  final List<_FocusPath> _paths;

  Offset focusAt(int index, double seconds) =>
      _paths[index].at(seconds / (index == 0 ? 8 : 10));
}

class _FocusPath {
  _FocusPath(math.Random random) {
    for (var i = 0; i < 6; i++) {
      final point = Offset(random.nextDouble(), random.nextDouble());
      final reach =
          [point.dx, 1 - point.dx, point.dy, 1 - point.dy].reduce(math.min) *
          0.8;
      final angle = random.nextDouble() * math.pi * 2;
      _points.add(point);
      _tangents.add(Offset(math.cos(angle), math.sin(angle)) * reach);
    }
  }

  final List<Offset> _points = [];
  final List<Offset> _tangents = [];

  Offset at(double phase) {
    final position = (phase % 1) * _points.length;
    final index = position.floor();
    final next = (index + 1) % _points.length;
    final t = position - index;
    final u = 1 - t;
    return _points[index] * (u * u * u) +
        (_points[index] + _tangents[index]) * (3 * u * u * t) +
        (_points[next] - _tangents[next]) * (3 * u * t * t) +
        _points[next] * (t * t * t);
  }
}

class _DotFieldPainter extends CustomPainter {
  _DotFieldPainter({
    required Listenable repaint,
    required this.seconds,
    required this.motion,
    required this.color,
    required this.reducedMotion,
    required this.sprite,
    required this.buffers,
  }) : super(repaint: repaint);

  static const int _spriteSize = 24;
  static const double _spriteHalf = 12.0;
  static const double _spriteRadius = 10.0;
  static const double _minRadius = 1.05;
  static const double _radiusRange =
      GenerationDotField.maxDotRadius - _minRadius;

  static const int _lutSize = 256;
  static const double _lutMaxInput = 6.0;
  static const double _lutScale = (_lutSize - 1) / _lutMaxInput;
  static final Float32List _expLut = _buildExpLut();

  static Float32List _buildExpLut() {
    final lut = Float32List(_lutSize);
    for (var i = 0; i < _lutSize; i++) {
      final u = i / _lutScale;
      lut[i] = math.exp(-u);
    }
    return lut;
  }

  final double Function() seconds;
  final DotFieldMotion motion;
  final Color color;
  final bool reducedMotion;
  final ui.Image sprite;
  final _DotFieldAtlasBuffers buffers;

  @override
  void paint(Canvas canvas, Size size) {
    const spacing = GenerationDotField.spacing;
    const inset = GenerationDotField.edgeInset;
    if (size.shortestSide < inset * 2) return;

    final time = seconds();
    final f0 = motion.focusAt(0, time);
    final f1 = motion.focusAt(1, time);
    final f0x = f0.dx * size.width;
    final f0y = f0.dy * size.height;
    final f1x = f1.dx * size.width;
    final f1y = f1.dy * size.height;
    final strength = reducedMotion
        ? 1.0
        : Curves.easeOut.transform((time / 0.25).clamp(0.0, 1.0));
    final spread = math.max(1.0, size.shortestSide * 0.25);
    final invTwoSpreadSq = 1.0 / (2.0 * spread * spread);
    final columns = ((size.width - inset * 2) / spacing).floor() + 1;
    final rows = ((size.height - inset * 2) / spacing).floor() + 1;
    final count = columns * rows;
    if (count <= 0) return;

    buffers.ensureCapacity(count);
    final transforms = buffers.transforms;
    final colors = buffers.colors;
    final startX = (size.width - (columns - 1) * spacing) / 2;
    final startY = (size.height - (rows - 1) * spacing) / 2;
    final rgb24 = color.toARGB32() & 0x00FFFFFF;
    final lut = _expLut;

    var i = 0;
    var tIndex = 0;
    for (var y = 0; y < rows; y++) {
      final py = startY + y * spacing;
      final dy0 = py - f0y;
      final dy1 = py - f1y;
      final dy0Sq = dy0 * dy0;
      final dy1Sq = dy1 * dy1;
      for (var x = 0; x < columns; x++) {
        final px = startX + x * spacing;
        final dx0 = px - f0x;
        final dx1 = px - f1x;
        final d0 = dx0 * dx0 + dy0Sq;
        final d1 = dx1 * dx1 + dy1Sq;
        final distance = d0 < d1 ? d0 : d1;
        final u = distance * invTwoSpreadSq;
        final influence = u >= _lutMaxInput
            ? 0.0
            : lut[(u * _lutScale).toInt()] * strength;
        final alphaByte = ((0.16 + influence * 0.44) * 255.0 + 0.5).toInt();
        final radius = _minRadius + influence * _radiusRange;
        final scale = radius / _spriteRadius;

        transforms[tIndex] = scale;
        transforms[tIndex + 1] = 0.0;
        transforms[tIndex + 2] = px - scale * _spriteHalf;
        transforms[tIndex + 3] = py - scale * _spriteHalf;
        colors[i] = (alphaByte << 24) | rgb24;
        i++;
        tIndex += 4;
      }
    }

    final batchLen = count * 4;
    canvas.drawRawAtlas(
      sprite,
      transforms.length == batchLen
          ? transforms
          : Float32List.sublistView(transforms, 0, batchLen),
      buffers.rects.length == batchLen
          ? buffers.rects
          : Float32List.sublistView(buffers.rects, 0, batchLen),
      colors.length == count ? colors : Int32List.sublistView(colors, 0, count),
      BlendMode.modulate,
      Offset.zero & size,
      buffers.atlasPaint,
    );
  }

  @override
  bool shouldRepaint(_DotFieldPainter oldDelegate) =>
      color != oldDelegate.color ||
      reducedMotion != oldDelegate.reducedMotion ||
      motion != oldDelegate.motion ||
      sprite != oldDelegate.sprite;
}
