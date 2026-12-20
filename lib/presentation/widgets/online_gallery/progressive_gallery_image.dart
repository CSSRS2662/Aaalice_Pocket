import 'package:flutter/material.dart';

import '../common/image_viewport_surface.dart';
import '../../../core/cache/gallery_image_request.dart';
import '../../../core/cache/online_gallery_prefetch_coordinator.dart';
import '../../themes/theme_extension.dart';
import 'coordinated_gallery_image.dart';

class ProgressiveGalleryImage extends StatefulWidget {
  const ProgressiveGalleryImage({
    super.key,
    required this.thumbnail,
    required this.sample,
    required this.coordinator,
    this.fit = BoxFit.cover,
    this.alignment = Alignment.center,
  });

  final GalleryImageRequest thumbnail;
  final GalleryImageRequest sample;
  final OnlineGalleryPrefetchCoordinator coordinator;
  final BoxFit fit;
  final AlignmentGeometry alignment;

  @override
  State<ProgressiveGalleryImage> createState() =>
      _ProgressiveGalleryImageState();
}

class _ProgressiveGalleryImageState extends State<ProgressiveGalleryImage>
    with SingleTickerProviderStateMixin {
  bool _sampleReady = false;
  bool _sampleRequesting = false;
  bool _showSampleImmediately = false;
  bool _sampleFadeCompleted = false;
  int _revision = 0;

  late final AnimationController _sampleFadeController;
  late final Animation<double> _sampleFadeAnimation;

  @override
  void initState() {
    super.initState();
    _sampleFadeController = AnimationController(
      vsync: this,
      value: 1.0,
      duration: const Duration(milliseconds: 120),
    )..addStatusListener(_handleSampleFadeStatusChanged);
    _sampleFadeAnimation = CurvedAnimation(
      parent: _sampleFadeController,
      curve: Curves.easeOutCubic,
    );
    widget.coordinator.addListener(_handleCoordinatorChanged);
    _sampleReady = widget.coordinator.isSampleReady(widget.sample);
    _showSampleImmediately = _sampleReady;
    _sampleFadeCompleted = _sampleReady;
  }

  @override
  void dispose() {
    _sampleFadeController.removeStatusListener(_handleSampleFadeStatusChanged);
    _sampleFadeController.dispose();
    widget.coordinator.removeListener(_handleCoordinatorChanged);
    super.dispose();
  }

  void _handleSampleFadeStatusChanged(AnimationStatus status) {
    if (status == AnimationStatus.completed &&
        !_sampleFadeCompleted &&
        mounted) {
      setState(() => _sampleFadeCompleted = true);
    }
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _requestSample();
  }

  @override
  void didUpdateWidget(ProgressiveGalleryImage oldWidget) {
    super.didUpdateWidget(oldWidget);
    final coordinatorChanged = !identical(
      oldWidget.coordinator,
      widget.coordinator,
    );
    final sampleChanged =
        oldWidget.sample.stableRequestKey != widget.sample.stableRequestKey;
    if (coordinatorChanged) {
      oldWidget.coordinator.removeListener(_handleCoordinatorChanged);
      widget.coordinator.addListener(_handleCoordinatorChanged);
    }
    if (coordinatorChanged || sampleChanged) {
      _revision++;
      _sampleRequesting = false;
      _sampleReady = widget.coordinator.isSampleReady(widget.sample);
      _showSampleImmediately = _sampleReady;
      _sampleFadeCompleted = _sampleReady;
      _sampleFadeController.value = 1.0;
      _requestSample();
    }
  }

  void _handleCoordinatorChanged() {
    if (!_sampleReady && !widget.coordinator.isPaused) _requestSample();
  }

  void _requestSample() {
    if (_sampleReady || _sampleRequesting || widget.sample.url.isEmpty) return;
    _sampleRequesting = true;
    final revision = ++_revision;
    widget.coordinator
        .submit(widget.sample, priority: GalleryImagePriority.hover)
        .then((loaded) {
          if (!mounted || revision != _revision) return;
          _sampleRequesting = false;
          if (!loaded) return;
          final disableAnimations = MediaQuery.disableAnimationsOf(context);
          final motion = Theme.of(context).appTheme;
          final fadeDuration = Duration(
            milliseconds: motion.fastDuration.inMilliseconds.clamp(120, 160),
          );
          setState(() {
            _sampleReady = true;
            _showSampleImmediately = disableAnimations;
            _sampleFadeCompleted = disableAnimations;
          });
          if (disableAnimations) {
            _sampleFadeController.value = 1.0;
          } else {
            _sampleFadeController.duration = fadeDuration;
            _sampleFadeController.forward(from: 0.0);
          }
        });
  }

  @override
  Widget build(BuildContext context) {
    final thumbnail = CoordinatedGalleryImage(
      request: widget.thumbnail,
      coordinator: widget.coordinator,
      priority: GalleryImagePriority.visible,
      fit: widget.fit,
      alignment: widget.alignment,
      errorBuilder: (_, retry) => ColoredBox(
        color: ImageViewportSurface.background,
        child: Center(
          child: IconButton(
            onPressed: retry,
            icon: const Icon(
              Icons.refresh_rounded,
              color: ImageViewportSurface.mutedForeground,
            ),
          ),
        ),
      ),
    );
    if (!_sampleReady ||
        widget.sample.url.isEmpty ||
        widget.sample.url == widget.thumbnail.url) {
      return thumbnail;
    }

    final disableAnimations = MediaQuery.disableAnimationsOf(context);
    final showSampleOnly =
        disableAnimations || _showSampleImmediately || _sampleFadeCompleted;
    final sample = CoordinatedGalleryImage(
      request: widget.sample,
      coordinator: widget.coordinator,
      priority: GalleryImagePriority.hover,
      fit: widget.fit,
      alignment: widget.alignment,
      fadeIn: false,
      opacity: showSampleOnly ? null : _sampleFadeAnimation,
    );
    if (showSampleOnly) {
      return sample;
    }
    return Stack(fit: StackFit.expand, children: [thumbnail, sample]);
  }
}
