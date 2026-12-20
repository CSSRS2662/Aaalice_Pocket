import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';

import '../../zoomable_image_viewport.dart';
import '../../../../../core/utils/localization_extension.dart';
import '../image_detail_data.dart';

/// 单张图像页面组件
///
/// 支持缩放、平移和双击缩放功能
/// 包含加载状态指示器和渐进式加载优化
class DetailImagePage extends StatefulWidget {
  final ImageDetailData data;
  final String? heroTag;

  final ImageZoomController transformationController;

  /// 手指单击（鼠标点击不触发），用于切换控制栏。
  final VoidCallback? onTouchTap;

  /// 未放大时单指竖向拖动的位移增量与松手速度，用于下滑关闭。
  final ValueChanged<double>? onDismissDragUpdate;
  final ValueChanged<double>? onDismissDragEnd;

  const DetailImagePage({
    super.key,
    required this.data,
    this.heroTag,
    required this.transformationController,
    this.onTouchTap,
    this.onDismissDragUpdate,
    this.onDismissDragEnd,
  });

  @override
  State<DetailImagePage> createState() => _DetailImagePageState();
}

class _DetailImagePageState extends State<DetailImagePage>
    with SingleTickerProviderStateMixin {
  // 单指、触屏、未放大时开始的拖动才可能是下滑关闭；竖向为主才真正接管。
  bool _dismissCandidate = false;
  bool _dismissing = false;

  late ImageProvider<Object> _imageProvider;
  late final AnimationController _fadeController;
  late final Animation<double> _fadeAnimation;
  bool _revealed = false;

  @override
  void initState() {
    super.initState();
    _imageProvider = widget.data.getImageProvider();
    _fadeController = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 300),
    );
    _fadeAnimation = CurvedAnimation(
      parent: _fadeController,
      curve: Curves.easeOut,
    );
  }

  @override
  void didUpdateWidget(covariant DetailImagePage oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.data.identifier != widget.data.identifier ||
        oldWidget.data != widget.data) {
      _imageProvider = widget.data.getImageProvider();
      _revealed = false;
      _fadeController.value = 0;
    }
  }

  @override
  void dispose() {
    _fadeController.dispose();
    super.dispose();
  }

  void _handleInteractionStart(ScaleStartDetails details) {
    _dismissing = false;
    _dismissCandidate =
        widget.onDismissDragUpdate != null &&
        details.pointerCount == 1 &&
        (details.kind == PointerDeviceKind.touch ||
            details.kind == PointerDeviceKind.stylus) &&
        !widget.transformationController.zoomed.value;
  }

  void _handleInteractionUpdate(ScaleUpdateDetails details) {
    if (!_dismissCandidate) return;
    if (details.pointerCount != 1) {
      // 第二根手指落下即转为缩放，已拖出的位移回弹。
      _finishDismissDrag(0);
      _dismissCandidate = false;
      return;
    }
    final delta = details.focalPointDelta;
    if (!_dismissing) {
      if (delta.dy.abs() <= delta.dx.abs()) return;
      _dismissing = true;
    }
    widget.onDismissDragUpdate!(delta.dy);
  }

  void _handleInteractionEnd(ScaleEndDetails details) {
    _finishDismissDrag(details.velocity.pixelsPerSecond.dy);
    _dismissCandidate = false;
  }

  void _finishDismissDrag(double velocityY) {
    if (!_dismissing) return;
    _dismissing = false;
    widget.onDismissDragEnd?.call(velocityY);
  }

  void _handleTapUp(TapUpDetails details) {
    if (details.kind == PointerDeviceKind.touch ||
        details.kind == PointerDeviceKind.stylus) {
      widget.onTouchTap?.call();
    }
  }

  /// 构建加载指示器
  Widget _buildLoadingIndicator(BuildContext context) {
    return Center(
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          SizedBox(
            width: 32,
            height: 32,
            child: CircularProgressIndicator(
              strokeWidth: 2,
              value: MediaQuery.disableAnimationsOf(context) ? 0.72 : null,
              valueColor: AlwaysStoppedAnimation<Color>(
                Colors.white.withValues(alpha: 0.6),
              ),
            ),
          ),
          const SizedBox(height: 16),
          Text(
            context.l10n.detail_loadingImage,
            style: TextStyle(
              color: Colors.white.withValues(alpha: 0.6),
              fontSize: 14,
            ),
          ),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    Widget imageWidget = Image(
      image: _imageProvider,
      opacity: _fadeAnimation,
      fit: BoxFit.contain,
      frameBuilder: (context, child, frame, wasSynchronouslyLoaded) {
        if (wasSynchronouslyLoaded) {
          _revealed = true;
          _fadeController.value = 1.0;
          return child;
        }
        if (frame == null) {
          return _buildLoadingIndicator(context);
        }
        if (!_revealed) {
          _revealed = true;
          if (MediaQuery.disableAnimationsOf(context)) {
            _fadeController.value = 1.0;
          } else {
            _fadeController.forward(from: 0.0);
          }
        }
        return child;
      },
      errorBuilder: (context, error, stackTrace) {
        return Center(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              const Icon(Icons.broken_image, size: 64, color: Colors.grey),
              const SizedBox(height: 16),
              Text(
                context.l10n.detail_imageLoadFailed,
                style: const TextStyle(color: Colors.grey),
              ),
            ],
          ),
        );
      },
    );

    if (widget.heroTag != null) {
      imageWidget = Hero(tag: widget.heroTag!, child: imageWidget);
    }

    return ZoomableImageViewport(
      controller: widget.transformationController,
      minScale: 0.5,
      maxScale: 4,
      onTapUp: widget.onTouchTap == null ? null : _handleTapUp,
      onInteractionStart: _handleInteractionStart,
      onInteractionUpdate: _handleInteractionUpdate,
      onInteractionEnd: _handleInteractionEnd,
      child: Center(child: imageWidget),
    );
  }
}
