import 'dart:typed_data';

import 'package:flutter/material.dart';

import '../core/editor_state.dart';
import 'focused_overlay_painter.dart';

/// 把文档坐标中的聚焦区与上下文裁切区按视图变换投到屏幕上绘制
class FocusedContextOverlayPainter extends CustomPainter {
  FocusedContextOverlayPainter({
    required this.state,
    required this.focusAreaRect,
    required this.contextCrop,
    super.repaint,
  });

  final EditorState state;
  final Rect focusAreaRect;
  final Rect contextCrop;

  Float64List? _cachedMatrix;
  Rect? _cachedFrame;
  Path? _cachedContextPath;
  Path? _cachedFocusPath;

  bool _sameMatrix(Float64List? a, Float64List b) {
    if (a == null || a.length != b.length) return false;
    for (var i = 0; i < b.length; i++) {
      if (a[i] != b[i]) return false;
    }
    return true;
  }

  @override
  void paint(Canvas canvas, Size size) {
    final frame = state.frame;
    final matrix = state.canvasController.getTransformMatrix(frame).storage;
    if (_cachedContextPath == null ||
        _cachedFocusPath == null ||
        _cachedFrame != frame ||
        !_sameMatrix(_cachedMatrix, matrix)) {
      _cachedFrame = frame;
      _cachedMatrix = Float64List.fromList(matrix);
      _cachedFocusPath = (Path()..addRect(focusAreaRect)).transform(matrix);
      _cachedContextPath = (Path()..addRect(contextCrop)).transform(matrix);
    }

    FocusedOverlayPainter(
      contextPath: _cachedContextPath!,
      focusPath: _cachedFocusPath,
    ).paint(canvas, size);
  }

  @override
  bool shouldRepaint(covariant FocusedContextOverlayPainter oldDelegate) {
    return contextCrop != oldDelegate.contextCrop ||
        focusAreaRect != oldDelegate.focusAreaRect ||
        state != oldDelegate.state;
  }
}
