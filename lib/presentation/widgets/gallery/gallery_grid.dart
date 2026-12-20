import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';

import '../../../core/cache/local_image_aspect_ratio_cache.dart';
import '../../../core/platform/platform_capabilities.dart';
import '../../../core/utils/localization_extension.dart';
import '../../../data/models/gallery/local_image_record.dart';
import '../../screens/online_gallery/online_gallery_masonry_layout.dart';
import '../common/grid_column_count.dart';
import '../common/scroll_to_top_button.dart';
import '../../selection/card_drag_select.dart';
import 'draggable_image_card.dart';
import 'local_image_card_3d.dart';
import 'local_image_context_menu.dart';

class ResponsiveLayout {
  ResponsiveLayout._();

  static const double fixedCardWidth = 180;
  static const double fixedCardHeight = 220;

  static int calculateColumns(
    double screenWidth, {
    double spacing = 12,
    double padding = 16,
  }) {
    final availableWidth = screenWidth - padding * 2;
    final columns = ((availableWidth + spacing) / (fixedCardWidth + spacing))
        .floor();
    return columns.clamp(1, 8);
  }

  static double calculateGridWidth(int columns, {double spacing = 12}) {
    return columns * fixedCardWidth + (columns - 1) * spacing;
  }
}

class GalleryGrid extends StatefulWidget {
  final List<LocalImageRecord> images;
  final int columns;
  final double spacing;
  final EdgeInsets padding;
  final void Function(LocalImageRecord record, int index)? onTap;
  final void Function(LocalImageRecord record, int index)? onDoubleTap;
  final void Function(LocalImageRecord record, int index)? onLongPress;
  final void Function(LocalImageRecord record, int index, TapUpDetails details)?
  onSecondaryTapUp;
  final void Function(LocalImageRecord record, int index)? onFavoriteToggle;
  final Future<void> Function(
    LocalImageRecord record,
    int index,
    LocalImageContextAction action,
  )?
  onSendAction;
  final bool isKritaConnected;
  final Set<int>? selectedIndices;
  final double preloadScreens;
  final bool enableDrag;

  const GalleryGrid({
    super.key,
    required this.images,
    this.columns = 4,
    this.spacing = 12,
    this.padding = const EdgeInsets.all(16),
    this.onTap,
    this.onDoubleTap,
    this.onLongPress,
    this.onSecondaryTapUp,
    this.onFavoriteToggle,
    this.onSendAction,
    this.isKritaConnected = false,
    this.selectedIndices,
    this.preloadScreens = 2.0,
    this.enableDrag = true,
  });

  @override
  State<GalleryGrid> createState() => _GalleryGridState();
}

class _GalleryGridState extends State<GalleryGrid> {
  static const double _mobileMaxPreloadScreens = 0.75;

  late final ScrollController _scrollController;

  /// 瀑布流几何只在图片、列数或宽度变化时重算，避免滚动期间反复触发重排。
  OnlineGalleryMasonryLayoutSnapshot? _layout;
  Object? _layoutKey;
  int _ratioGeneration = 0;

  @override
  void initState() {
    super.initState();
    _scrollController = ScrollController();
    _resolveAspectRatios();
  }

  @override
  void didUpdateWidget(GalleryGrid oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!identical(oldWidget.images, widget.images)) _resolveAspectRatios();
  }

  /// 没有元数据尺寸的图片先按方形排版，读到文件头尺寸后统一重排一次。
  void _resolveAspectRatios() {
    final cache = LocalImageAspectRatioCache.instance;
    final images = widget.images;
    if (images.every((record) => cache.ratioOf(record) != null)) return;
    cache.resolve(images).then((_) {
      if (!mounted || !identical(widget.images, images)) return;
      setState(() => _ratioGeneration++);
    });
  }

  OnlineGalleryMasonryLayoutSnapshot _layoutFor({
    required int columns,
    required double itemWidth,
  }) {
    final key = (
      identityHashCode(widget.images),
      widget.images.length,
      columns,
      itemWidth,
      widget.spacing,
      _ratioGeneration,
    );
    final cached = _layout;
    if (cached != null && _layoutKey == key) return cached;
    final cache = LocalImageAspectRatioCache.instance;
    _layoutKey = key;
    return _layout = OnlineGalleryMasonryLayoutSnapshot(
      aspectRatios: [
        for (final record in widget.images) cache.ratioOf(record) ?? 1.0,
      ],
      placeholderCount: 0,
      columnCount: columns,
      itemWidth: itemWidth,
      mainAxisSpacing: widget.spacing,
      crossAxisSpacing: widget.spacing,
    );
  }

  @override
  void dispose() {
    _scrollController.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    if (widget.images.isEmpty) {
      return Center(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            const Icon(Icons.image_not_supported, size: 64, color: Colors.grey),
            const SizedBox(height: 16),
            Text(
              context.l10n.localGallery_noImagesFound,
              style: const TextStyle(color: Colors.grey, fontSize: 16),
            ),
          ],
        ),
      );
    }

    return LayoutBuilder(
      builder: (context, constraints) {
        final viewportHeight = constraints.maxHeight;
        final effectivePreloadScreens = PlatformCapabilities.current.isMobile
            ? widget.preloadScreens.clamp(0.0, _mobileMaxPreloadScreens)
            : widget.preloadScreens;
        final minimumHorizontalPadding = widget.padding.left;
        final availableWidth =
            (constraints.maxWidth -
                    minimumHorizontalPadding -
                    widget.padding.right)
                .clamp(0.0, double.infinity);
        // The chosen count is already fitted to the width; this only keeps
        // cards from getting narrower than the masonry minimum.
        final maximumColumns =
            ((availableWidth + widget.spacing) /
                    (MasonryColumnCount.minCellWidth + widget.spacing))
                .floor()
                .clamp(1, 8);
        final columns = widget.columns.clamp(1, maximumColumns);
        final actualItemWidth =
            (availableWidth - widget.spacing * (columns - 1)) / columns;
        // 瀑布流：每张图按自身宽高比完整显示，放进当前最短的一列。
        final layout = _layoutFor(columns: columns, itemWidth: actualItemWidth);

        return ScrollToTopOverlay(
          controller: _scrollController,
          buttonKey: const ValueKey('local-gallery-scroll-to-top'),
          child: GridView.builder(
            key: const PageStorageKey<String>('gallery-grid-scroll-view'),
            controller: _scrollController,
          primary: false,
          padding: widget.padding,
          gridDelegate: OnlineGalleryMasonryGridDelegate(snapshot: layout),
          itemCount: widget.images.length,
          // 限制缓存范围，减少移动端屏外解码竞争与内存占用
          scrollCacheExtent: ScrollCacheExtent.pixels(
            viewportHeight * effectivePreloadScreens,
          ),
          itemBuilder: (context, index) {
            final record = widget.images[index];
            final isSelected = widget.selectedIndices?.contains(index) ?? false;

            return CardDragSelectTarget(
              id: record.path,
              child: RepaintBoundary(
                child: _GalleryImageCard(
                  key: ValueKey(record.path),
                  record: record,
                  width: actualItemWidth,
                  height: layout.placementFor(index).mainAxisExtent,
                  isSelected: isSelected,
                  enableDrag: widget.enableDrag,
                  onTap: () => widget.onTap?.call(record, index),
                  onDoubleTap: widget.onDoubleTap == null
                      ? null
                      : () => widget.onDoubleTap!(record, index),
                  onLongPress: () => widget.onLongPress?.call(record, index),
                  onSecondaryTapUp: (details) =>
                      widget.onSecondaryTapUp?.call(record, index, details),
                  onFavoriteToggle: widget.onFavoriteToggle != null
                      ? () => widget.onFavoriteToggle!(record, index)
                      : null,
                  onSendAction: widget.onSendAction != null
                      ? (action) => widget.onSendAction!(record, index, action)
                      : null,
                  enableAddToAgent: widget.enableDrag,
                  isKritaConnected: widget.isKritaConnected,
                ),
              ),
            );
          },
        ),
        );
      },
    );
  }
}

class _GalleryImageCard extends StatefulWidget {
  final LocalImageRecord record;
  final double width;
  final double height;
  final bool isSelected;
  final bool enableDrag;
  final VoidCallback? onTap;
  final VoidCallback? onDoubleTap;
  final VoidCallback? onLongPress;
  final void Function(TapUpDetails)? onSecondaryTapUp;
  final VoidCallback? onFavoriteToggle;
  final Future<void> Function(LocalImageContextAction action)? onSendAction;
  final bool enableAddToAgent;
  final bool isKritaConnected;

  const _GalleryImageCard({
    super.key,
    required this.record,
    required this.width,
    required this.height,
    this.isSelected = false,
    this.enableDrag = true,
    this.onTap,
    this.onDoubleTap,
    this.onLongPress,
    this.onSecondaryTapUp,
    this.onFavoriteToggle,
    this.onSendAction,
    this.enableAddToAgent = true,
    this.isKritaConnected = false,
  });

  @override
  State<_GalleryImageCard> createState() => _GalleryImageCardState();
}

class _GalleryImageCardState extends State<_GalleryImageCard> {
  @override
  Widget build(BuildContext context) {
    return LocalImageCard3D(
      record: widget.record,
      width: widget.width,
      height: widget.height,
      isSelected: widget.isSelected,
      onTap: widget.onTap,
      onDoubleTap: widget.onDoubleTap,
      onLongPress: widget.onLongPress,
      onSecondaryTapUp: widget.onSecondaryTapUp,
      onFavoriteToggle: widget.onFavoriteToggle,
      onSendAction: widget.onSendAction,
      enableAddToAgent: widget.enableAddToAgent,
      isKritaConnected: widget.isKritaConnected,
      // 使用 dragWrapper 将拖拽功能注入到卡片内部
      // 解决 GestureDetector 与拖拽手势的冲突问题
      dragWrapper: widget.enableDrag
          ? DraggableImageCard.createDragWrapper(record: widget.record)
          : null,
    );
  }
}
