import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter/scheduler.dart';
import 'package:nai_launcher/l10n/app_localizations.dart';

import '../../adaptive/interaction_policy.dart';
import '../../themes/core/layered_surface_style.dart';
import '../../themes/theme_extension.dart';
import 'quiet_scrollbar.dart';

/// 在可滚动视图右下角叠放一枚圆形悬浮回顶按钮。
///
/// 仅在滚动偏移跨过 [showOffset] 阈值时刷新自身显隐，滚动过程中不会触发外层列表重建；
/// 视觉遵循 Quiet Layered Utility 浮层色面与阴影规范，触屏命中区不小于 48×48。
class ScrollToTopOverlay extends StatefulWidget {
  const ScrollToTopOverlay({
    super.key,
    required this.controller,
    required this.child,
    this.showOffset = 320.0,
    this.margin = const EdgeInsets.all(16),
    this.buttonKey,
    this.showScrollbar = true,
  });

  final ScrollController controller;
  final Widget child;
  final double showOffset;
  final EdgeInsets margin;
  final Key? buttonKey;
  final bool showScrollbar;

  @override
  State<ScrollToTopOverlay> createState() => _ScrollToTopOverlayState();
}

class _ScrollToTopOverlayState extends State<ScrollToTopOverlay> {
  bool _visible = false;
  bool _offstage = true;

  @override
  void initState() {
    super.initState();
    widget.controller.addListener(_syncVisibility);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) _syncVisibility();
    });
  }

  @override
  void didUpdateWidget(covariant ScrollToTopOverlay oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!identical(oldWidget.controller, widget.controller)) {
      oldWidget.controller.removeListener(_syncVisibility);
      widget.controller.addListener(_syncVisibility);
      _syncVisibility();
    } else if (oldWidget.showOffset != widget.showOffset) {
      _syncVisibility();
    }
  }

  @override
  void dispose() {
    widget.controller.removeListener(_syncVisibility);
    super.dispose();
  }

  double _currentOffset() {
    final controller = widget.controller;
    if (!controller.hasClients) return 0;
    final position = controller.positions.last;
    return position.hasPixels ? position.pixels : 0;
  }

  void _syncVisibility() {
    final shouldShow = _currentOffset() >= widget.showOffset;
    if (shouldShow == _visible) return;
    if (!mounted) return;
    setState(() {
      _visible = shouldShow;
      if (shouldShow) _offstage = false;
    });
  }

  void _markOffstageAfterFade() {
    if (!mounted || _visible || _offstage) return;
    if (SchedulerBinding.instance.schedulerPhase ==
        SchedulerPhase.persistentCallbacks) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted && !_visible && !_offstage) {
          setState(() => _offstage = true);
        }
      });
      return;
    }
    setState(() => _offstage = true);
  }

  void _scrollToTop() {
    final controller = widget.controller;
    if (!controller.hasClients) return;
    final disableAnimations = MediaQuery.disableAnimationsOf(context);
    if (disableAnimations) {
      controller.jumpTo(0);
      return;
    }
    unawaited(
      controller.animateTo(
        0,
        duration: const Duration(milliseconds: 280),
        curve: Curves.easeOutCubic,
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colorScheme = theme.colorScheme;
    final reduceMotion = MediaQuery.disableAnimationsOf(context);
    final duration = reduceMotion
        ? Duration.zero
        : theme.appTheme.fastDuration;
    final curve = theme.appTheme.standardCurve;
    final diameter = math.max(
      44.0,
      context.interactionPolicy.minimumControlExtent,
    );
    final tooltip = AppLocalizations.of(context)?.common_scrollToTop ??
        'Back to top';
    final isOffstage = !_visible && (_offstage || reduceMotion);

    final content = widget.showScrollbar
        ? QuietScrollbar(
            controller: widget.controller,
            child: widget.child,
          )
        : widget.child;

    return Stack(
      fit: StackFit.passthrough,
      children: [
        content,
        Positioned.directional(
          textDirection: Directionality.of(context),
          end: widget.margin.right,
          bottom: widget.margin.bottom,
          child: SafeArea(
            top: false,
            left: false,
            child: IgnorePointer(
              ignoring: !_visible,
              child: ExcludeSemantics(
                excluding: !_visible,
                child: Offstage(
                  offstage: isOffstage,
                  child: AnimatedOpacity(
                    opacity: _visible ? 1 : 0,
                    duration: duration,
                    curve: curve,
                    onEnd: reduceMotion ? null : _markOffstageAfterFade,
                    child: AnimatedScale(
                      scale: _visible || reduceMotion ? 1 : 0.86,
                      duration: duration,
                      curve: curve,
                      child: Tooltip(
                        message: tooltip,
                        child: Semantics(
                          button: true,
                          label: tooltip,
                          child: Material(
                            key:
                                widget.buttonKey ??
                                const ValueKey('scroll-to-top-button'),
                            color: overlaySurfaceColor(colorScheme),
                            elevation: 6,
                            shadowColor: Colors.black.withValues(alpha: 0.24),
                            shape: CircleBorder(
                              side: BorderSide(
                                color: colorScheme.outlineVariant.withValues(
                                  alpha: 0.45,
                                ),
                              ),
                            ),
                            clipBehavior: Clip.antiAlias,
                            child: InkWell(
                              customBorder: const CircleBorder(),
                              onTap: _scrollToTop,
                              child: SizedBox.square(
                                dimension: diameter,
                                child: Icon(
                                  Icons.arrow_upward_rounded,
                                  size: 22,
                                  color: colorScheme.onSurface,
                                ),
                              ),
                            ),
                          ),
                        ),
                      ),
                    ),
                  ),
                ),
              ),
            ),
          ),
        ),
      ],
    );
  }
}
