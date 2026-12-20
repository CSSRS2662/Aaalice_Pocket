import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';

class ImageZoomController extends TransformationController {
  ImageZoomController() {
    addListener(_updateZoomed);
  }

  final _zoomed = ValueNotifier(false);

  ValueListenable<bool> get zoomed => _zoomed;

  void _updateZoomed() {
    _zoomed.value = value.getMaxScaleOnAxis() > 1.01;
  }

  @override
  void dispose() {
    _zoomed.dispose();
    super.dispose();
  }
}

/// Disable the pager's drag recognizer while the current image can be panned.
class ZoomAwareImagePageView extends StatelessWidget {
  const ZoomAwareImagePageView({
    super.key,
    required this.controller,
    required this.zoomController,
    required this.itemCount,
    required this.onPageChanged,
    required this.itemBuilder,
  });

  final PageController controller;
  final ImageZoomController zoomController;
  final int itemCount;
  final ValueChanged<int> onPageChanged;
  final IndexedWidgetBuilder itemBuilder;

  @override
  Widget build(BuildContext context) {
    return ValueListenableBuilder<bool>(
      valueListenable: zoomController.zoomed,
      builder: (context, zoomed, _) => PageView.builder(
        controller: controller,
        physics: zoomed ? const NeverScrollableScrollPhysics() : null,
        itemCount: itemCount,
        onPageChanged: onPageChanged,
        itemBuilder: itemBuilder,
      ),
    );
  }
}

class ZoomableImageViewport extends StatefulWidget {
  const ZoomableImageViewport({
    super.key,
    required this.controller,
    required this.minScale,
    required this.maxScale,
    this.boundaryMargin = EdgeInsets.zero,
    this.onTapUp,
    this.onInteractionStart,
    this.onInteractionUpdate,
    this.onInteractionEnd,
    required this.child,
  });

  final ImageZoomController controller;
  final double minScale;
  final double maxScale;
  final EdgeInsets boundaryMargin;
  final GestureTapUpCallback? onTapUp;
  final GestureScaleStartCallback? onInteractionStart;
  final GestureScaleUpdateCallback? onInteractionUpdate;
  final GestureScaleEndCallback? onInteractionEnd;
  final Widget child;

  @override
  State<ZoomableImageViewport> createState() => _ZoomableImageViewportState();
}

class _ZoomableImageViewportState extends State<ZoomableImageViewport>
    with SingleTickerProviderStateMixin {
  late final AnimationController _zoomAnimation;
  late Matrix4Tween _zoomTween;
  late Offset _doubleTapPosition;

  @override
  void initState() {
    super.initState();
    _zoomAnimation =
        AnimationController(
          vsync: this,
          duration: const Duration(milliseconds: 200),
        )..addListener(() {
          widget.controller.value = _zoomTween.transform(
            Curves.easeOut.transform(_zoomAnimation.value),
          );
        });
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (MediaQuery.disableAnimationsOf(context) && _zoomAnimation.isAnimating) {
      // The transform can invalidate the enclosing pager's drag physics.
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) _finishZoom();
      });
    }
  }

  void _handleDoubleTap() {
    final controller = widget.controller;
    final zoomIn = !controller.zoomed.value;
    final end = Matrix4.identity();
    if (zoomIn) {
      const scale = 2.5;
      end
        ..translateByDouble(
          -_doubleTapPosition.dx * (scale - 1),
          -_doubleTapPosition.dy * (scale - 1),
          0,
          1,
        )
        ..scaleByDouble(scale, scale, scale, 1);
    }

    if (MediaQuery.disableAnimationsOf(context)) {
      _zoomAnimation.stop();
      controller.value = end;
    } else {
      _zoomTween = Matrix4Tween(begin: controller.value, end: end);
      _zoomAnimation.forward(from: 0);
    }
  }

  void _finishZoom() {
    if (!_zoomAnimation.isAnimating) return;
    _zoomAnimation.stop();
    widget.controller.value = _zoomTween.end!;
  }

  @override
  void dispose() {
    _zoomAnimation.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return GestureDetector(
      onTapUp: widget.onTapUp,
      onDoubleTapDown: (details) => _doubleTapPosition = details.localPosition,
      onDoubleTap: _handleDoubleTap,
      child: InteractiveViewer(
        transformationController: widget.controller,
        minScale: widget.minScale,
        maxScale: widget.maxScale,
        boundaryMargin: widget.boundaryMargin,
        onInteractionStart: (details) {
          _finishZoom();
          widget.onInteractionStart?.call(details);
        },
        onInteractionUpdate: widget.onInteractionUpdate,
        onInteractionEnd: widget.onInteractionEnd,
        child: widget.child,
      ),
    );
  }
}
