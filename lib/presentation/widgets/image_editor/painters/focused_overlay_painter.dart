import 'package:flutter/material.dart';

/// Focused Inpaint 双框覆盖层绘制器。
///
/// 仅对 context band 与外部区域做遮罩，保持内框本身透明，
/// 避免覆盖真实蒙版笔迹。使用 evenOdd 奇偶填充 + 裁剪替代
/// 每帧昂贵的 Path.combine CSG 布尔运算。
class FocusedOverlayPainter extends CustomPainter {
  FocusedOverlayPainter({
    required this.contextPath,
    this.focusPath,
    super.repaint,
  });

  final Path contextPath;
  final Path? focusPath;

  static final Paint _outsideFillPaint = Paint()
    ..color = Colors.black.withValues(alpha: 0.18);
  static final Paint _contextBandFillPaint = Paint()
    ..color = Colors.black.withValues(alpha: 0.24);
  static final Paint _contextStrokePaint = Paint()
    ..style = PaintingStyle.stroke
    ..strokeWidth = 2
    ..color = const Color(0xFF3F332F).withValues(alpha: 0.9);
  static final Paint _focusStrokePaint = Paint()
    ..style = PaintingStyle.stroke
    ..strokeWidth = 2
    ..color = const Color(0xFF67D4FF).withValues(alpha: 0.95);

  @override
  void paint(Canvas canvas, Size size) {
    final viewport = Offset.zero & size;
    final outerBounds = viewport
        .expandToInclude(contextPath.getBounds())
        .inflate(2.0);
    final outsideContextPath = Path()
      ..fillType = PathFillType.evenOdd
      ..addRect(outerBounds)
      ..addPath(contextPath, Offset.zero);

    canvas.save();
    canvas.clipRect(viewport);
    canvas.drawPath(outsideContextPath, _outsideFillPaint);
    canvas.restore();

    if (focusPath != null) {
      final contextBandPath = Path()
        ..fillType = PathFillType.evenOdd
        ..addPath(contextPath, Offset.zero)
        ..addPath(focusPath!, Offset.zero);
      canvas.save();
      canvas.clipPath(contextPath);
      canvas.drawPath(contextBandPath, _contextBandFillPaint);
      canvas.restore();
    }

    canvas.drawPath(contextPath, _contextStrokePaint);

    if (focusPath != null) {
      canvas.drawPath(focusPath!, _focusStrokePaint);
    }
  }

  @override
  bool shouldRepaint(covariant FocusedOverlayPainter oldDelegate) =>
      contextPath != oldDelegate.contextPath ||
      focusPath != oldDelegate.focusPath;
}
