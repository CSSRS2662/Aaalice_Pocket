import 'package:flutter/material.dart';

/// Quiet Layered Utility 风格的右侧自适应滚动条。
///
/// 视觉样式由 `ThemeComposer.scrollbarTheme` 统一定义：
/// - 静止时自动隐藏，避免打断图库、历史等图像内容；
/// - 滚动时浮现为细胶囊滑块，支持触屏与鼠标直接拖拽快速定位，拖动时微幅加粗并高亮主题强调色；
/// - 屏蔽子树默认自动滚动条，避免桌面端出现双滚动条叠加。
class QuietScrollbar extends StatelessWidget {
  const QuietScrollbar({
    super.key,
    required this.child,
    this.controller,
    this.scrollbarKey,
    this.interactive = true,
    this.thumbVisibility = false,
    this.notificationPredicate = defaultScrollNotificationPredicate,
  });

  final Widget child;
  final ScrollController? controller;
  final Key? scrollbarKey;
  final bool interactive;
  final bool thumbVisibility;
  final ScrollNotificationPredicate notificationPredicate;

  @override
  Widget build(BuildContext context) {
    final suppressedBehavior = ScrollConfiguration.of(
      context,
    ).copyWith(scrollbars: false);
    return Scrollbar(
      key: scrollbarKey,
      controller: controller,
      interactive: interactive,
      thumbVisibility: thumbVisibility,
      notificationPredicate: notificationPredicate,
      child: ScrollConfiguration(
        behavior: suppressedBehavior,
        child: child,
      ),
    );
  }
}
