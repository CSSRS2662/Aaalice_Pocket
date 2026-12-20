import '../../../providers/generation/image_card_selection_provider.dart';
import '../../../selection/card_selection_scope.dart';
import '../../../widgets/common/image_card_action.dart';
import '../../../widgets/common/image_card_action_dispatch.dart';
import '../../../widgets/common/image_card_batch_scope.dart';
import '../../../widgets/common/scroll_to_top_button.dart';
import '../services/generated_image_favorite.dart';
import '../services/generated_image_reveal.dart';
import '../services/generation_image_batch_actions.dart';
import '../services/generation_image_deletion.dart';
import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:path/path.dart' as p;

import '../../../../core/enums/precise_ref_type.dart';
import '../../../../core/platform/platform_capabilities.dart';
import '../../../../core/utils/localization_extension.dart';
import '../../../../core/utils/image_share_sanitizer.dart';
import '../../../../core/utils/vibe_file_parser.dart';
import '../../../providers/alias_resolver_service.dart';
import '../../../adaptive/interaction_policy.dart';
import '../../../providers/layout_state_provider.dart';
import '../../../providers/tag_library_page_provider.dart';

import '../../../../data/models/image/image_stream_chunk.dart';
import '../../../../data/services/image_metadata_service.dart';
import '../../../providers/generation/generation_params_selectors.dart';
import '../../../providers/generation/preview_selection_provider.dart';
import '../../../providers/grid_columns_provider.dart';
import '../../../providers/history_click_behavior_provider.dart';
import '../../../providers/image_favorite_status_provider.dart';
import '../../../selection/card_drag_select.dart';
import '../../../providers/generation/generated_image_file_cache.dart';
import 'history_image_bytes.dart';
import '../../../providers/image_generation_provider.dart';
import '../../../providers/system_album_provider.dart';
import '../../../providers/local_gallery_provider.dart';
import '../../../providers/reverse_prompt_provider.dart';
import '../../../providers/share_image_settings_provider.dart';
import '../../../providers/copy_drag_watermark_provider.dart';
import '../../../services/image_workflow_launcher.dart';
import '../../../services/image_metadata_import_workflow.dart';
import '../../../widgets/app_branch_visibility.dart';
import '../../../widgets/common/app_toast.dart';
import '../../../widgets/common/image_detail/file_image_detail_data.dart';
import '../../../widgets/common/image_detail/image_detail_data.dart';
import '../../../widgets/common/image_detail/image_detail_viewer.dart';
import '../../../widgets/common/draggable_memory_image.dart';
import '../../../widgets/common/grid_column_count.dart';
import '../../../widgets/gallery/masonry_columns_action.dart';
import '../../../widgets/common/owned_scroll_controller.dart';
import '../../../widgets/common/selectable_image_card.dart';
import '../../../widgets/image_editor/image_editor_screen.dart';
import '../../../utils/image_detail_opener.dart';
import '../../../utils/precise_ref_library_import_helper.dart';
import '../../../widgets/common/themed_confirm_dialog.dart';
import '../../../widgets/common/workspace_panel_header.dart';
import '../services/generation_save_service.dart';
import '../../../widgets/common/themed_divider.dart';
import '../../tag_library_page/widgets/entry_add_dialog.dart';
import '../../online_gallery/online_gallery_masonry_layout.dart';

double resolveHistoryPreviewAspectRatio(
  double aspectRatio, {
  double fallback = 1.0,
}) {
  if (!aspectRatio.isFinite || aspectRatio <= 0) {
    return fallback;
  }
  return aspectRatio;
}

double resolveCurrentHistoryPreviewAspectRatio(
  double batchAspectRatio, {
  double? completedImageAspectRatio,
}) {
  return resolveHistoryPreviewAspectRatio(
    completedImageAspectRatio ?? batchAspectRatio,
    fallback: resolveHistoryPreviewAspectRatio(batchAspectRatio),
  );
}

const double _historySpacing = 8;

/// 历史面板组件
class HistoryPanel extends ConsumerStatefulWidget {
  const HistoryPanel({
    super.key,
    this.onClose,
    this.onCollapse,
    this.embedded = false,
    this.presentationProvider,
    this.viewportOffset,
    this.sharePreparationService,
  });

  final ShareImagePreparationService? sharePreparationService;
  final VoidCallback? onClose;

  /// 替换默认的“收起右栏”行为，按钮仍表达收起而非关闭。
  final VoidCallback? onCollapse;

  /// 嵌入模式：隐藏自带标题行，由外层 Tab 栏承担标题职责。
  final bool embedded;
  final ProviderListenable<ImageGenerationState>? presentationProvider;
  final OwnedViewportOffset? viewportOffset;

  @override
  ConsumerState<HistoryPanel> createState() => _HistoryPanelState();
}

typedef _HistoryPanelStructure = ({
  GenerationPanelImages panelImages,
  bool isGenerating,
  int? batchWidth,
  int? batchHeight,
  int visibleStreamSlotCount,
  Map<String, StreamPreviewFrame> completionPreviews,
});

extension _HistoryPanelStructureAccess on _HistoryPanelStructure {
  List<GeneratedImage> get history => panelImages.history;
  List<GeneratedImage> get currentImages => panelImages.currentImages;
  List<GeneratedImage> get selectableMergedImages =>
      panelImages.selectableMergedImages;
}

class _HistoryPanelState extends ConsumerState<HistoryPanel> {
  static const _pinnedHoverActions = [
    ImageCardActionId.copy,
    ImageCardActionId.delete,
  ];

  Set<String> get _selectedIds =>
      ref.read(generationImageCardSelectionProvider).selectedIds;
  GenerationImageCardSelection get _selection =>
      ref.read(generationImageCardSelectionProvider.notifier);
  late final ShareImagePreparationService _sharePreparationService;
  Timer? _historyScrollIdleTimer;
  Timer? _historyPreheatTimer;
  Timer? _hoverPreheatTimer;
  bool _isHistoryScrolling = false;
  String? _lastSharePreparationMaintenanceKey;
  // 条目懒构建，收藏表在 build 中统一订阅，条目里只查表。
  Map<String, bool> _favoriteStatus = const {};
  late final OwnedScrollController _scrollController;
  late final GenerationImageDeletion _deletion;
  final Map<String, GlobalKey> _imageKeys = {};

  /// 最近一次排版的格子与对应图片，供“滚动到选中图片”定位。
  List<String?> _slotImageIds = const [];
  OnlineGalleryMasonryLayoutSnapshot? _masonry;
  ProviderSubscription<String?>? _selectionSubscription;
  int _scrollRequestEpoch = 0;

  @override
  void initState() {
    super.initState();
    _sharePreparationService =
        widget.sharePreparationService ?? ShareImagePreparationService.instance;
    _scrollController = OwnedScrollController(viewport: widget.viewportOffset);
    _deletion = GenerationImageDeletion(context: context, ref: ref);
    _sharePreparationService.addListener(_handleSharePreparationChanged);
    _selectionSubscription = ref.listenManual(
      generationPreviewSelectionProvider,
      (_, selectedId) => _scheduleScrollToSelection(selectedId),
      fireImmediately: true,
    );
  }

  @override
  void dispose() {
    _historyScrollIdleTimer?.cancel();
    _historyPreheatTimer?.cancel();
    _hoverPreheatTimer?.cancel();
    _selectionSubscription?.close();
    _scrollController.dispose();
    _sharePreparationService.removeListener(_handleSharePreparationChanged);
    super.dispose();
  }

  void _handleSharePreparationChanged() {
    if (!mounted) return;
    setState(() {});
  }

  ProviderListenable<ImageGenerationState> get _presentationProvider =>
      widget.presentationProvider ?? imageGenerationNotifierProvider;

  _HistoryPanelStructure _selectHistoryStructure(ImageGenerationState state) {
    final completedCount = state.currentImages.length;
    var visibleSlots = 0;
    for (final slot in state.streamPreviewSlots) {
      if (slot.imageNumber > completedCount) visibleSlots++;
    }
    return (
      panelImages: state.panelImages,
      isGenerating: state.isGenerating,
      batchWidth: state.batchWidth,
      batchHeight: state.batchHeight,
      visibleStreamSlotCount: visibleSlots,
      completionPreviews: state.completionPreviews,
    );
  }

  @override
  Widget build(BuildContext context) {
    // 面板主体只订阅结构性字段；流式预览帧下沉到单个槽位叶子组件，并在隐藏时暂停订阅。
    final state = ref.watch(
      _presentationProvider.select(_selectHistoryStructure),
    );
    final selection = ref.watch(generationImageCardSelectionProvider);
    _favoriteStatus = ref.watch(imageFavoriteStatusProvider);
    ref.watch(copyDragWatermarkProvider);
    final stripMetadata = ref.watch(
      shareImageSettingsProvider.select(
        (settings) => settings.effectiveStripMetadataForCopyAndDrag,
      ),
    );
    final theme = Theme.of(context);
    final clickBehavior = ref.watch(historyClickBehaviorNotifierProvider);
    final selectedPreviewId =
        clickBehavior == HistoryClickBehavior.selectPreview
        ? ref.watch(generationPreviewSelectionProvider)
        : null;
    _scheduleSharePreparationMaintenance(state, stripMetadata);

    final selectedImages = state.selectableMergedImages
        .where((image) => selection.isSelected(image.id))
        .toList();
    return ImageCardBatchScope(
      runner: _selection.actionRunner,
      targetIds: selection.selectedIds,
      actions: GenerationImageBatchActions(
        context: context,
        images: selectedImages,
        album: ref.read(systemAlbumProvider),
        selection: _selection,
        deletion: _deletion,
      ).build(),
      child: CardSelectionScope(
        selection: selection,
        commands: _selection,
        orderedIds: state.selectableMergedImages
            .map((image) => image.id)
            .toList(),
        child: CardSelectionShortcuts(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              // 标题栏（嵌入模式下由外层 Tab 栏承担，仅保留操作按钮）
              if (widget.embedded)
                Padding(
                  padding: const EdgeInsets.only(left: 4, right: 4, top: 4),
                  child: Row(
                    children: [
                      const Spacer(),
                      if (state.history.isNotEmpty ||
                          state.currentImages.isNotEmpty) ...[
                        Container(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 5,
                            vertical: 2,
                          ),
                          decoration: BoxDecoration(
                            color: theme.colorScheme.primaryContainer,
                            borderRadius: BorderRadius.circular(10),
                          ),
                          child: Text(
                            '${_getAllSelectableImages(state).length}',
                            style: theme.textTheme.labelSmall?.copyWith(
                              color: theme.colorScheme.onPrimaryContainer,
                            ),
                          ),
                        ),
                        const SizedBox(width: 4),
                      ],
                      if (state.history.isNotEmpty ||
                          state.currentImages.isNotEmpty)
                        const MasonryColumnsAction(
                          surface: GridColumnsSurface.generationHistory,
                          iconOnly: true,
                        ),
                      if (state.history.isNotEmpty ||
                          state.currentImages.isNotEmpty)
                        IconButton(
                          onPressed: () {
                            setState(() {
                              final allImages = _getAllSelectableImages(state);
                              if (_selectedIds.length == allImages.length) {
                                _selection.clearSelection();
                              } else {
                                _selection.clearSelection();
                                _selection.enter();
                                _selection.selectAll(
                                  allImages.map((img) => img.id),
                                );
                              }
                            });
                          },
                          icon: Icon(
                            _selectedIds.length ==
                                    _getAllSelectableImages(state).length
                                ? Icons.deselect
                                : Icons.select_all,
                            size: 18,
                          ),
                          tooltip:
                              _selectedIds.length ==
                                  _getAllSelectableImages(state).length
                              ? context.l10n.common_deselectAll
                              : context.l10n.common_selectAll,
                          style: IconButton.styleFrom(
                            foregroundColor: theme.colorScheme.primary,
                          ),
                          visualDensity:
                              context.interactionPolicy.touchAvailable
                              ? VisualDensity.standard
                              : VisualDensity.compact,
                          constraints: BoxConstraints.tightFor(
                            width:
                                context.interactionPolicy.minimumControlExtent,
                            height:
                                context.interactionPolicy.minimumControlExtent,
                          ),
                          padding: const EdgeInsets.all(8),
                        ),
                      if (state.history.isNotEmpty ||
                          state.currentImages.isNotEmpty)
                        IconButton(
                          onPressed: () {
                            _showClearDialog(context, ref);
                          },
                          icon: const Icon(Icons.delete_outline, size: 18),
                          tooltip: context.l10n.common_clear,
                          style: IconButton.styleFrom(
                            foregroundColor: theme.colorScheme.error,
                          ),
                          visualDensity:
                              context.interactionPolicy.touchAvailable
                              ? VisualDensity.standard
                              : VisualDensity.compact,
                          constraints: BoxConstraints.tightFor(
                            width:
                                context.interactionPolicy.minimumControlExtent,
                            height:
                                context.interactionPolicy.minimumControlExtent,
                          ),
                          padding: const EdgeInsets.all(8),
                        ),
                    ],
                  ),
                )
              else
                WorkspacePanelHeader(
                  leading: _buildCollapseButton(),
                  icon: Icons.history_rounded,
                  title: Row(
                    children: [
                      Flexible(
                        child: Text(
                          context.l10n.generation_historyRecord,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: theme.textTheme.titleMedium?.copyWith(
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                      ),
                      if (state.history.isNotEmpty ||
                          state.currentImages.isNotEmpty) ...[
                        const SizedBox(width: 4),
                        Container(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 5,
                            vertical: 2,
                          ),
                          decoration: BoxDecoration(
                            color: theme.colorScheme.primaryContainer,
                            borderRadius: BorderRadius.circular(10),
                          ),
                          child: Text(
                            '${_getAllSelectableImages(state).length}',
                            style: theme.textTheme.labelSmall?.copyWith(
                              color: theme.colorScheme.onPrimaryContainer,
                            ),
                          ),
                        ),
                      ],
                    ],
                  ),
                  actions: [
                    if (state.history.isNotEmpty ||
                        state.currentImages.isNotEmpty)
                      const MasonryColumnsAction(
                        surface: GridColumnsSurface.generationHistory,
                        iconOnly: true,
                      ),
                    if (state.history.isNotEmpty ||
                        state.currentImages.isNotEmpty)
                      IconButton(
                        onPressed: () {
                          setState(() {
                            final allImages = _getAllSelectableImages(state);
                            if (_selectedIds.length == allImages.length) {
                              _selection.clearSelection();
                            } else {
                              _selection.clearSelection();
                              _selection.enter();
                              _selection.selectAll(
                                allImages.map((img) => img.id),
                              );
                            }
                          });
                        },
                        icon: Icon(
                          _selectedIds.length ==
                                  _getAllSelectableImages(state).length
                              ? Icons.deselect
                              : Icons.select_all,
                          size: 20,
                        ),
                        tooltip:
                            _selectedIds.length ==
                                _getAllSelectableImages(state).length
                            ? context.l10n.common_deselectAll
                            : context.l10n.common_selectAll,
                        style: IconButton.styleFrom(
                          foregroundColor: theme.colorScheme.primary,
                        ),
                        constraints: BoxConstraints.tightFor(
                          width: context.interactionPolicy.minimumControlExtent,
                          height:
                              context.interactionPolicy.minimumControlExtent,
                        ),
                      ),
                    if (state.history.isNotEmpty ||
                        state.currentImages.isNotEmpty)
                      IconButton(
                        onPressed: () => _showClearDialog(context, ref),
                        icon: const Icon(Icons.delete_outline, size: 20),
                        tooltip: context.l10n.common_clear,
                        style: IconButton.styleFrom(
                          foregroundColor: theme.colorScheme.error,
                        ),
                        constraints: BoxConstraints.tightFor(
                          width: context.interactionPolicy.minimumControlExtent,
                          height:
                              context.interactionPolicy.minimumControlExtent,
                        ),
                      ),
                  ],
                ),
              if (widget.embedded) const ThemedDivider(height: 1),

              // 历史列表
              Expanded(
                child: state.history.isEmpty && !_hasCurrentGeneration(state)
                    ? _buildEmptyState(theme, context)
                    : _buildHistoryGrid(
                        state,
                        theme,
                        ref,
                        stripMetadata: stripMetadata,
                        clickBehavior: clickBehavior,
                        selectedPreviewId: selectedPreviewId,
                      ),
              ),

              // 底部操作栏（有选中时显示）
              if (_selectedIds.isNotEmpty)
                _buildBottomActions(context, state, theme),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildCollapseButton() {
    final onClose = widget.onClose;
    return IconButton(
      key: const ValueKey('generation-history-collapse'),
      onPressed:
          onClose ??
          widget.onCollapse ??
          () => ref
              .read(layoutStateNotifierProvider.notifier)
              .setRightPanelExpanded(false),
      icon: const Icon(Icons.chevron_right),
      tooltip: onClose != null
          ? MaterialLocalizations.of(context).closeButtonTooltip
          : context.l10n.common_collapse,
      constraints: BoxConstraints.tightFor(
        width: context.interactionPolicy.minimumControlExtent,
        height: context.interactionPolicy.minimumControlExtent,
      ),
    );
  }

  Widget _buildEmptyState(ThemeData theme, BuildContext context) {
    return Center(
      child: Column(
        mainAxisAlignment: MainAxisAlignment.center,
        children: [
          Icon(
            Icons.history,
            size: 48,
            color: theme.colorScheme.onSurface.withValues(alpha: 0.2),
          ),
          const SizedBox(height: 12),
          Text(
            context.l10n.generation_noHistory,
            style: theme.textTheme.bodyMedium?.copyWith(
              color: theme.colorScheme.onSurface.withValues(alpha: 0.4),
            ),
          ),
        ],
      ),
    );
  }

  /// 获取所有可选择的图像（当前批次已完成 + 去重后的历史）
  List<GeneratedImage> _getAllSelectableImages(_HistoryPanelStructure state) {
    return state.selectableMergedImages;
  }

  /// 判断是否有当前正在生成的图像
  bool _hasCurrentGeneration(_HistoryPanelStructure state) {
    return state.isGenerating || state.currentImages.isNotEmpty;
  }

  bool get _supportsDragOutPreparation =>
      PlatformCapabilities.current.supportsExternalFileDrop ||
      widget.sharePreparationService != null;

  void _scheduleSharePreparationMaintenance(
    _HistoryPanelStructure state,
    bool stripMetadata,
  ) {
    if (!_supportsDragOutPreparation) return;
    final images = _getAllSelectableImages(state);
    final imageIds = images.map((image) => image.id).toSet();
    final maintenanceKey =
        '${stripMetadata ? 'strip' : 'raw'}:'
        '${ref.read(copyDragWatermarkProvider)?.cacheKey ?? 'original'}:'
        '${imageIds.join('|')}';

    if (_lastSharePreparationMaintenanceKey == maintenanceKey) {
      return;
    }
    _lastSharePreparationMaintenanceKey = maintenanceKey;

    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      unawaited(_sharePreparationService.retainHistoryImageIds(imageIds));
      if (!_isHistoryScrolling) {
        _scheduleHistoryPreheat(images, stripMetadata);
      }
    });
  }

  void _setHistoryScrolling(bool value) {
    if (_isHistoryScrolling == value) {
      return;
    }
    // Only hover feedback reads this; without a precise pointer there is
    // none, so the grid does not rebuild at every start and end of a scroll.
    if (!context.interactionPolicy.precisePointerAvailable) {
      _isHistoryScrolling = value;
      return;
    }

    setState(() {
      _isHistoryScrolling = value;
    });
  }

  bool _handleHistoryScrollNotification(
    ScrollNotification notification,
    bool stripMetadata,
  ) {
    if (notification is ScrollStartNotification ||
        notification is ScrollUpdateNotification ||
        notification is OverscrollNotification) {
      _historyScrollIdleTimer?.cancel();
      _historyPreheatTimer?.cancel();
      _hoverPreheatTimer?.cancel();
      _setHistoryScrolling(true);
      return false;
    }

    if (notification is ScrollEndNotification ||
        (notification is UserScrollNotification &&
            notification.direction == ScrollDirection.idle)) {
      _historyScrollIdleTimer?.cancel();
      _historyScrollIdleTimer = Timer(const Duration(milliseconds: 250), () {
        if (!mounted) return;
        _setHistoryScrolling(false);
        if (context.interactionPolicy.precisePointerAvailable) {
          WidgetsBinding.instance.addPostFrameCallback((_) {
            if (!mounted || _isHistoryScrolling) return;
            RendererBinding.instance.mouseTracker.updateAllDevices();
          });
        }
        if (!_supportsDragOutPreparation) return;
        final currentState = ref.read(imageGenerationNotifierProvider);
        final currentStripMetadata = ref
            .read(shareImageSettingsProvider)
            .effectiveStripMetadataForCopyAndDrag;
        _scheduleHistoryPreheat(
          currentState.selectableMergedImages,
          currentStripMetadata,
          delay: const Duration(milliseconds: 150),
        );
      });
    }

    return false;
  }

  void _scheduleHistoryPreheat(
    List<GeneratedImage> images,
    bool stripMetadata, {
    Duration delay = const Duration(milliseconds: 600),
  }) {
    _historyPreheatTimer?.cancel();
    if (!_supportsDragOutPreparation) {
      return;
    }
    final draggableImages = images.where((image) => image.canDrag).toList();
    if (draggableImages.isEmpty) {
      return;
    }

    _historyPreheatTimer = Timer(delay, () {
      if (!mounted || _isHistoryScrolling) {
        return;
      }

      final transform = ref.read(copyDragWatermarkProvider);
      for (final image in draggableImages) {
        // Only cards on screen: preparing every image read every file on the
        // UI thread and pushed the visible ones out of the cache.
        if (!_isHistoryImageVisible(image.id)) continue;
        _sharePreparationService.enqueue(
          imageId: image.id,
          imageBytes: image.bytes,
          fileName: 'history_${image.id}.png',
          sourceFilePath: image.filePath,
          stripMetadata: stripMetadata,
          transform: transform,
        );
      }
    });
  }

  bool _isHistoryImageVisible(String imageId) {
    final item = _imageKeys[imageId]?.currentContext?.findRenderObject();
    final panel = context.findRenderObject();
    if (item is! RenderBox ||
        !item.attached ||
        !item.hasSize ||
        panel is! RenderBox ||
        !panel.attached ||
        !panel.hasSize) {
      return false;
    }
    return (item.localToGlobal(Offset.zero) & item.size).overlaps(
      panel.localToGlobal(Offset.zero) & panel.size,
    );
  }

  void _scheduleHoverPreheat(GeneratedImage image, bool stripMetadata) {
    if (!_supportsDragOutPreparation || !image.canDrag) {
      return;
    }

    if (_isHistoryScrolling) {
      return;
    }

    _hoverPreheatTimer?.cancel();
    _hoverPreheatTimer = Timer(const Duration(milliseconds: 350), () {
      if (!mounted || _isHistoryScrolling) {
        return;
      }
      _sharePreparationService.enqueue(
        imageId: image.id,
        imageBytes: image.bytes,
        fileName: 'history_${image.id}.png',
        sourceFilePath: image.filePath,
        stripMetadata: stripMetadata,
        transform: ref.read(copyDragWatermarkProvider),
      );
    });
  }

  String _dragDisabledReason(ShareImagePreparationSnapshot snapshot) {
    return switch (snapshot.status) {
      ShareImagePreparationStatus.failed =>
        context.l10n.history_dragFilePreparationFailed,
      ShareImagePreparationStatus.preparing =>
        context.l10n.history_dragFilePreparing,
      ShareImagePreparationStatus.notQueued =>
        context.l10n.history_dragFileNotReady,
      ShareImagePreparationStatus.ready => '',
    };
  }

  /// 计算当前生成区块的项目数
  int _getCurrentGenerationCount(_HistoryPanelStructure state) {
    if (!_hasCurrentGeneration(state)) return 0;
    int count = state.currentImages.length;
    if (state.isGenerating) {
      count += state.visibleStreamSlotCount > 0
          ? state.visibleStreamSlotCount
          : 1;
    }
    return count;
  }

  Widget _buildHistoryGrid(
    _HistoryPanelStructure state,
    ThemeData theme,
    WidgetRef ref, {
    required bool stripMetadata,
    required HistoryClickBehavior clickBehavior,
    required String? selectedPreviewId,
  }) {
    final previewDimensions = ref.watch(
      generationParamsNotifierProvider.select(selectPreviewDimensionsViewData),
    );
    final preferredColumns = ref.watch(
      gridColumnsProvider(GridColumnsSurface.generationHistory),
    );
    final history = state.history;
    // 使用批次分辨率（点击生成时捕获），fallback 到全局参数
    final batchAspectRatio =
        (state.batchWidth != null && state.batchHeight != null)
        ? state.batchWidth! / state.batchHeight!
        : previewDimensions.width / previewDimensions.height;

    // 计算当前生成区块的项目数
    final currentGenerationCount = _getCurrentGenerationCount(state);

    // 使用唯一 ID 去重：收集 currentImages 的 ID
    final currentImageIds = <String>{};
    for (final img in state.currentImages) {
      currentImageIds.add(img.id);
    }

    // 从历史中过滤掉已在 currentImages 中显示的图像
    final deduplicatedHistory = history
        .where((img) => !currentImageIds.contains(img.id))
        .toList();

    final totalCount = currentGenerationCount + deduplicatedHistory.length;
    final historyIndexById = {
      for (var index = 0; index < history.length; index++)
        history[index].id: index,
    };

    return LayoutBuilder(
      builder: (context, constraints) {
        final rowWidth = (constraints.maxWidth - 16).clamp(
          1.0,
          double.infinity,
        );
        // 瀑布流：已完成图片使用自身比例，流式占位使用本批次分辨率。
        final columns = MasonryColumnCount.resolve(
          width: rowWidth,
          preferred: preferredColumns,
          spacing: _historySpacing,
        );
        final itemWidth =
            (rowWidth - _historySpacing * (columns - 1)) / columns;
        final slotImageIds = <String?>[
          for (var index = 0; index < currentGenerationCount; index++)
            index < state.currentImages.length
                ? state.currentImages[index].id
                : null,
          for (final image in deduplicatedHistory) image.id,
        ];
        final masonry = OnlineGalleryMasonryLayoutSnapshot(
          aspectRatios: [
            for (var index = 0; index < currentGenerationCount; index++)
              resolveCurrentHistoryPreviewAspectRatio(
                batchAspectRatio,
                completedImageAspectRatio: index < state.currentImages.length
                    ? state.currentImages[index].aspectRatio
                    : null,
              ),
            for (final image in deduplicatedHistory)
              resolveHistoryPreviewAspectRatio(
                image.aspectRatio,
                fallback: batchAspectRatio,
              ),
          ],
          placeholderCount: 0,
          columnCount: columns,
          itemWidth: itemWidth,
          mainAxisSpacing: _historySpacing,
          crossAxisSpacing: _historySpacing,
        );
        _slotImageIds = slotImageIds;
        _masonry = masonry;
        final retainedIds = slotImageIds.whereType<String>().toSet();
        _imageKeys.removeWhere((id, _) => !retainedIds.contains(id));

        return ScrollToTopOverlay(
          controller: _scrollController,
          buttonKey: const ValueKey('history-scroll-to-top'),
          child: NotificationListener<ScrollNotification>(
            onNotification: (notification) =>
                _handleHistoryScrollNotification(notification, stripMetadata),
            child: CardDragSelect(
              child: GridView.builder(
              key: const ValueKey('generation-history-masonry'),
              controller: _scrollController,
              padding: const EdgeInsets.all(_historySpacing),
              gridDelegate: OnlineGalleryMasonryGridDelegate(snapshot: masonry),
              itemCount: totalCount,
              itemBuilder: (context, index) {
                // 格子尺寸已由瀑布流按比例给定，这里只负责内容。
                if (index < currentGenerationCount) {
                  final currentImage = index < state.currentImages.length
                      ? state.currentImages[index]
                      : null;
                  final item = _buildCurrentGenerationItem(
                    context,
                    index,
                    state,
                    state.batchWidth ?? previewDimensions.width,
                    state.batchHeight ?? previewDimensions.height,
                    stripMetadata: stripMetadata,
                    clickBehavior: clickBehavior,
                    selectedPreviewId: selectedPreviewId,
                  );
                  return currentImage == null
                      ? item
                      : KeyedSubtree(
                          key: _imageKeyFor(currentImage.id),
                          child: CardDragSelectTarget(
                            id: currentImage.id,
                            child: item,
                          ),
                        );
                }

                // 历史图像（已去重）- 使用图像自己的宽高比
                final historyIndex = index - currentGenerationCount;
                final historyImage = deduplicatedHistory[historyIndex];
                // 前后若干行先在后台读文件：列数越多，一次滑过的卡片越多。
                unawaited(
                  GeneratedImageFileCache.prefetch([
                    for (final near in [
                      ...deduplicatedHistory
                          .skip(historyIndex + 1)
                          .take(columns * 5),
                      ...deduplicatedHistory
                          .take(historyIndex)
                          .skip(math.max(0, historyIndex - columns * 2)),
                    ])
                      if (near.storedPath case final path?) path,
                  ]),
                );
                final isFavorite = _favoriteStateFor(historyImage);
                final isFailedSnapshot = historyImage.isFailedStreamSnapshot;
                // 计算在原始 history 中的真实索引（用于选择操作）
                final actualHistoryIndex =
                    historyIndexById[historyImage.id] ?? -1;
                return KeyedSubtree(
                  key: _imageKeyFor(historyImage.id),
                  child: CardDragSelectTarget(
                    id: historyImage.id,
                    // 文件里的图在后台读完再建卡片，滑动时不在界面线程上读文件。
                    child: HistoryImageBytes(
                      image: historyImage,
                      builder: (bytes) => _buildPreparedHistoryItem(
                        context: context,
                        image: historyImage,
                        bytes: bytes,
                        stripMetadata: stripMetadata,
                        childBuilder: (dragPreparationReady) =>
                            SelectableImageCard(
                              key: ValueKey(historyImage.id),
                              imageBytes: bytes,
                              sourceFilePath: historyImage.filePath,
                              index: actualHistoryIndex,
                              showIndex: false,
                              isSelected: _selectedIds.contains(
                                historyImage.id,
                              ),
                              isPreviewActive:
                                  selectedPreviewId == historyImage.id,
                              imageIdentity: historyImage.id,
                              allowRepeatedModifierTaps: true,
                              isFavorite: isFavorite,
                              dragPreparationReady: dragPreparationReady,
                              enableSelection: historyImage.canBulkSelect,
                              selectionMode: ref
                                  .read(generationImageCardSelectionProvider)
                                  .isActive,
                              enableSaveAction: historyImage.canSave,
                              enableCopyAction: historyImage.canSave,
                              statusBadgeLabel: isFailedSnapshot
                                  ? context.l10n.generation_failedStreamSnapshot
                                  : null,
                              statusBadgeTooltip: isFailedSnapshot
                                  ? context
                                        .l10n
                                        .generation_failedStreamSnapshotHint
                                  : null,
                              onFavoriteToggle: historyImage.canFavorite
                                  ? () => toggleGeneratedImageFavorite(
                                      context,
                                      ref,
                                      historyImage,
                                    )
                                  : null,
                              onReuseParameters:
                                  historyImage.canUseAsGenerationInput
                                  ? () => _reuseHistoryParameters(
                                      context,
                                      historyImage,
                                    )
                                  : null,
                              onReuseSeed: historyImage.canUseAsGenerationInput
                                  ? () => _reuseGeneratedSeed(
                                      context,
                                      historyImage,
                                    )
                                  : null,
                              showHoverActionBar: false,
                              pinnedHoverActions: _pinnedHoverActions,
                              onDelete: () =>
                                  _deletion.confirmAndDelete([historyImage]),
                              onSelectionChanged: (selected) {
                                if (!historyImage.canBulkSelect) {
                                  return;
                                }
                                setState(() {
                                  if (selected) {
                                    _selection.enterAndSelect(historyImage.id);
                                  } else {
                                    _selection.deselect(historyImage.id);
                                  }
                                });
                              },
                              onTap: () => _handleImageTap(
                                context,
                                historyImage,
                                clickBehavior,
                              ),
                              onDoubleTap:
                                  clickBehavior ==
                                      HistoryClickBehavior.selectPreview
                                  ? () =>
                                        _showLinkedDetail(context, historyImage)
                                  : null,
                              onLongPress: historyImage.canBulkSelect
                                  ? () => _selection.enterAndSelect(
                                      historyImage.id,
                                    )
                                  : () => _showLinkedDetail(
                                      context,
                                      historyImage,
                                    ),
                              onFullscreen: () =>
                                  _showLinkedDetail(context, historyImage),
                              enableContextMenu: true,
                              hoverEffectsEnabled: !_isHistoryScrolling,
                              shareWarmupEnabled: false,
                              onReversePrompt:
                                  historyImage.canUseAsGenerationInput
                                  ? () => unawaited(
                                      _sendHistoryImageToReversePrompt(
                                        context,
                                        historyImage,
                                      ),
                                    )
                                  : null,
                              onImageToImage:
                                  historyImage.canUseAsGenerationInput
                                  ? () => _sendHistoryImageToImageToImage(
                                      context,
                                      historyImage,
                                    )
                                  : null,
                              onVibeTransfer:
                                  historyImage.canUseAsGenerationInput
                                  ? () => unawaited(
                                      _sendHistoryImageToVibeTransfer(
                                        context,
                                        historyImage,
                                      ),
                                    )
                                  : null,
                              onPreciseReference:
                                  historyImage.canUseAsGenerationInput
                                  ? () => unawaited(
                                      _sendHistoryImageToPreciseReference(
                                        context,
                                        historyImage,
                                      ),
                                    )
                                  : null,
                              onSaveToPreciseRefLibrary:
                                  historyImage.canUseAsGenerationInput
                                  ? () => unawaited(
                                      saveBytesToPreciseRefLibrary(
                                        ref,
                                        context,
                                        historyImage.bytes,
                                      ),
                                    )
                                  : null,
                              onEditImage: historyImage.canUseAsGenerationInput
                                  ? () => ImageWorkflowLauncher.openEditor(
                                      context,
                                      ref,
                                      historyImage.bytes,
                                      mode: ImageEditorMode.edit,
                                    )
                                  : null,
                              onInpaint: historyImage.canUseAsGenerationInput
                                  ? () => ImageWorkflowLauncher.openInpaint(
                                      context,
                                      ref,
                                      historyImage.bytes,
                                    )
                                  : null,
                              onGenerateVariations:
                                  historyImage.canUseAsGenerationInput
                                  ? () =>
                                        ImageWorkflowLauncher.generateVariations(
                                          context,
                                          ref,
                                          historyImage.bytes,
                                        )
                                  : null,
                              onDirectorTools:
                                  historyImage.canUseAsGenerationInput
                                  ? () =>
                                        ImageWorkflowLauncher.openDirectorTools(
                                          context,
                                          ref,
                                          historyImage.bytes,
                                        )
                                  : null,
                              onEnhance: historyImage.canUseAsGenerationInput
                                  ? () => ImageWorkflowLauncher.openEnhance(
                                      ref,
                                      historyImage.bytes,
                                    )
                                  : null,
                              onUpscale: historyImage.canUseAsGenerationInput
                                  ? () => ImageWorkflowLauncher.openUpscale(
                                      ref,
                                      historyImage.bytes,
                                    )
                                  : null,
                              onOpenInExplorer:
                                  historyImage.canSave &&
                                      PlatformCapabilities
                                          .current
                                          .supportsOpenFolder
                                  ? () => _openImageInExplorer(
                                      context,
                                      historyImage,
                                    )
                                  : null,
                              onSaveToLibrary:
                                  historyImage.canUseAsGenerationInput
                                  ? (bytes, _) =>
                                        _showSaveToLibraryDialog(context, bytes)
                                  : null,
                            ),
                      ),
                    ),
                  ),
                );
              },
            ),
          ),
        ),
        );
      },
    );
  }

  Widget _buildPreparedHistoryItem({
    required BuildContext context,
    required GeneratedImage image,
    Uint8List? bytes,
    required bool stripMetadata,
    required Widget Function(bool dragPreparationReady) childBuilder,
  }) {
    if (!image.canDrag || !_supportsDragOutPreparation) {
      return childBuilder(true);
    }

    final transform = ref.read(copyDragWatermarkProvider);
    final snapshot = _sharePreparationService.snapshotFor(
      image.id,
      stripMetadata: stripMetadata,
      transform: transform,
    );
    final preparedFile = snapshot.isReady ? snapshot.file : null;
    final dragPreparationReady = preparedFile != null;

    return MouseRegion(
      onEnter: (_) => _scheduleHoverPreheat(image, stripMetadata),
      onExit: (_) => _hoverPreheatTimer?.cancel(),
      child: DraggableMemoryImage(
        imageId: image.id,
        imageBytes: bytes ?? image.bytes,
        feedbackPixelWidth: image.width,
        feedbackPixelHeight: image.height,
        feedbackFormat: 'PNG',
        fileName: 'history_${image.id}.png',
        sourceFilePath: image.filePath,
        requirePreparedDragFile: true,
        preparedDragFile: preparedFile,
        preparedDragStripMetadata: preparedFile == null ? null : stripMetadata,
        preparedDragTransformKey: transform?.cacheKey,
        disabledReason: preparedFile == null
            ? _dragDisabledReason(snapshot)
            : null,
        child: childBuilder(dragPreparationReady),
      ),
    );
  }

  /// 构建当前生成区块的单个项目
  Widget _buildCurrentGenerationItem(
    BuildContext context,
    int index,
    _HistoryPanelStructure state,
    int imageWidth,
    int imageHeight, {
    required bool stripMetadata,
    required HistoryClickBehavior clickBehavior,
    required String? selectedPreviewId,
  }) {
    final completedImages = state.currentImages;

    // 已完成的当前图像（支持选择）
    if (index < completedImages.length) {
      final image = completedImages[index];
      final imageBytes = image.bytes;
      final isFavorite = _favoriteStateFor(image);
      final isFailedSnapshot = image.isFailedStreamSnapshot;
      return _buildPreparedHistoryItem(
        context: context,
        image: image,
        stripMetadata: stripMetadata,
        childBuilder: (dragPreparationReady) => SelectableImageCard(
          key: ValueKey(image.id),
          imageBytes: imageBytes,
          sourceFilePath: image.filePath,
          index: index,
          showIndex: true,
          isSelected: _selectedIds.contains(image.id),
          isPreviewActive: selectedPreviewId == image.id,
          imageIdentity: image.id,
          allowRepeatedModifierTaps: true,
          isFavorite: isFavorite,
          dragPreparationReady: dragPreparationReady,
          completionPreview: state.completionPreviews[image.id],
          enableSelection: image.canBulkSelect,
          selectionMode: ref
              .read(generationImageCardSelectionProvider)
              .isActive,
          enableSaveAction: image.canSave,
          enableCopyAction: image.canSave,
          statusBadgeLabel: isFailedSnapshot
              ? context.l10n.generation_failedStreamSnapshot
              : null,
          statusBadgeTooltip: isFailedSnapshot
              ? context.l10n.generation_failedStreamSnapshotHint
              : null,
          onFavoriteToggle: image.canFavorite
              ? () => toggleGeneratedImageFavorite(context, ref, image)
              : null,
          onReuseSeed: image.canUseAsGenerationInput
              ? () => _reuseGeneratedSeed(context, image)
              : null,
          showHoverActionBar: false,
          pinnedHoverActions: _pinnedHoverActions,
          onDelete: () => _deletion.confirmAndDelete([image]),
          onSelectionChanged: (selected) {
            if (!image.canBulkSelect) {
              return;
            }
            setState(() {
              if (selected) {
                _selection.enterAndSelect(image.id);
              } else {
                _selection.deselect(image.id);
              }
            });
          },
          onTap: () => _handleImageTap(context, image, clickBehavior),
          onDoubleTap: clickBehavior == HistoryClickBehavior.selectPreview
              ? () => _showLinkedDetail(context, image)
              : null,
          onLongPress: image.canBulkSelect
              ? () => _selection.enterAndSelect(image.id)
              : () => _showLinkedDetail(context, image),
          onFullscreen: () => _showLinkedDetail(context, image),
          enableContextMenu: true,
          hoverEffectsEnabled: !_isHistoryScrolling,
          shareWarmupEnabled: false,
          onReversePrompt: image.canUseAsGenerationInput
              ? () =>
                    unawaited(_sendHistoryImageToReversePrompt(context, image))
              : null,
          onImageToImage: image.canUseAsGenerationInput
              ? () => _sendHistoryImageToImageToImage(context, image)
              : null,
          onVibeTransfer: image.canUseAsGenerationInput
              ? () => unawaited(_sendHistoryImageToVibeTransfer(context, image))
              : null,
          onSaveToPreciseRefLibrary: image.canUseAsGenerationInput
              ? () => unawaited(
                  saveBytesToPreciseRefLibrary(ref, context, image.bytes),
                )
              : null,
          onPreciseReference: image.canUseAsGenerationInput
              ? () => unawaited(
                  _sendHistoryImageToPreciseReference(context, image),
                )
              : null,
          onEditImage: image.canUseAsGenerationInput
              ? () => ImageWorkflowLauncher.openEditor(
                  context,
                  ref,
                  imageBytes,
                  mode: ImageEditorMode.edit,
                )
              : null,
          onInpaint: image.canUseAsGenerationInput
              ? () =>
                    ImageWorkflowLauncher.openInpaint(context, ref, imageBytes)
              : null,
          onGenerateVariations: image.canUseAsGenerationInput
              ? () => ImageWorkflowLauncher.generateVariations(
                  context,
                  ref,
                  imageBytes,
                )
              : null,
          onDirectorTools: image.canUseAsGenerationInput
              ? () => ImageWorkflowLauncher.openDirectorTools(
                  context,
                  ref,
                  imageBytes,
                )
              : null,
          onEnhance: image.canUseAsGenerationInput
              ? () => ImageWorkflowLauncher.openEnhance(ref, imageBytes)
              : null,
          onUpscale: image.canUseAsGenerationInput
              ? () => ImageWorkflowLauncher.openUpscale(ref, imageBytes)
              : null,
          onOpenInExplorer:
              image.canSave && PlatformCapabilities.current.supportsOpenFolder
              ? () => _openImageInExplorer(context, image)
              : null,
          onSaveToLibrary: image.canUseAsGenerationInput
              ? (bytes, _) => _showSaveToLibraryDialog(context, bytes)
              : null,
        ),
      );
    }

    if (state.isGenerating) {
      final generationIndex = index - completedImages.length;
      if (state.visibleStreamSlotCount == 0 && generationIndex > 0) {
        return const SizedBox.shrink();
      }
      if (state.visibleStreamSlotCount > 0 &&
          generationIndex >= state.visibleStreamSlotCount) {
        return const SizedBox.shrink();
      }
      return _HistoryStreamingSlotCard(
        presentationProvider: _presentationProvider,
        generationIndex: generationIndex,
        imageWidth: imageWidth,
        imageHeight: imageHeight,
      );
    }

    return const SizedBox.shrink();
  }

  GlobalKey _imageKeyFor(String imageId) =>
      _imageKeys.putIfAbsent(imageId, GlobalKey.new);

  void _scheduleScrollToSelection(String? imageId) {
    final epoch = ++_scrollRequestEpoch;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || imageId == null) return;
      unawaited(_scrollToSelection(imageId, epoch));
    });
  }

  Future<void> _scrollToSelection(String imageId, int epoch) async {
    if (!_scrollController.hasClients) return;
    final index = _slotImageIds.indexOf(imageId);
    final masonry = _masonry;
    if (index < 0 || masonry == null || index >= masonry.childCount) return;

    final placement = masonry.placementFor(index);
    final viewport = _scrollController.position.viewportDimension;
    final center =
        _historySpacing + placement.scrollOffset + placement.mainAxisExtent / 2;
    final target = (center - viewport / 2).clamp(
      _scrollController.position.minScrollExtent,
      _scrollController.position.maxScrollExtent,
    );

    try {
      await _scrollController.animateTo(
        target,
        duration: const Duration(milliseconds: 180),
        curve: Curves.easeOutCubic,
      );
    } catch (_) {
      return;
    }
    if (!mounted ||
        epoch != _scrollRequestEpoch ||
        ref.read(generationPreviewSelectionProvider) != imageId) {
      return;
    }
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted ||
          epoch != _scrollRequestEpoch ||
          ref.read(generationPreviewSelectionProvider) != imageId) {
        return;
      }
      final itemContext = _imageKeys[imageId]?.currentContext;
      if (itemContext != null) {
        unawaited(
          Scrollable.ensureVisible(
            itemContext,
            alignment: 0.5,
            duration: const Duration(milliseconds: 80),
          ),
        );
      }
    });
  }

  void _handleImageTap(
    BuildContext context,
    GeneratedImage image,
    HistoryClickBehavior behavior,
  ) {
    if (behavior == HistoryClickBehavior.selectPreview) {
      ref.read(generationPreviewSelectionProvider.notifier).select(image.id);
      ref.read(generationPreviewFocusNodeProvider).requestFocus();
      return;
    }
    _showLinkedDetail(context, image);
  }

  bool _favoriteStateFor(GeneratedImage image) =>
      readImageFavorite(ref, _favoriteStatus, image.filePath);

  Future<void> _reuseHistoryParameters(
    BuildContext context,
    GeneratedImage image,
  ) async {
    await ImageMetadataImportWorkflow.shared.run(
      context: context,
      read: ref.read,
      metadata: image.metadata,
      bytes: image.metadata == null ? image.bytes : null,
    );
  }

  void _reuseGeneratedSeed(BuildContext context, GeneratedImage image) {
    final seed = image.metadata?.seed;
    if (seed == null) {
      AppToast.warning(context, context.l10n.toast_imageHasNoMetadata);
      return;
    }
    ref.read(generationParamsNotifierProvider.notifier).updateSeed(seed);
  }

  String _historyImageFileName(GeneratedImage image) {
    final filePath = image.filePath;
    if (filePath != null && filePath.isNotEmpty) {
      return p.basename(filePath);
    }
    return 'history_${image.id}.png';
  }

  Future<void> _sendHistoryImageToReversePrompt(
    BuildContext context,
    GeneratedImage image,
  ) async {
    final l10n = context.l10n;

    try {
      await ref
          .read(reversePromptProvider.notifier)
          .addImage(image.bytes, name: _historyImageFileName(image));

      if (!context.mounted) return;
      AppToast.success(context, l10n.drop_addedToReversePrompt);
    } catch (e) {
      if (context.mounted) {
        AppToast.error(context, l10n.gallery_sendFailed(e.toString()));
      }
    }
  }

  void _sendHistoryImageToImageToImage(
    BuildContext context,
    GeneratedImage image,
  ) {
    ImageWorkflowLauncher.openImageToImage(ref, image.bytes);
    AppToast.success(context, context.l10n.drop_addedToImg2Img);
  }

  Future<void> _sendHistoryImageToVibeTransfer(
    BuildContext context,
    GeneratedImage image,
  ) async {
    final l10n = context.l10n;

    try {
      final currentState = ref.read(generationParamsNotifierProvider);
      final currentCount = currentState.vibeReferencesV4.length;
      const maxCount = 16;
      final vibes = await VibeFileParser.parseFile(
        _historyImageFileName(image),
        image.bytes,
      );

      if (!context.mounted) return;
      if (currentCount + vibes.length > maxCount) {
        AppToast.warning(context, l10n.toast_styleReferenceLimit(maxCount));
        return;
      }

      ref
          .read(generationParamsNotifierProvider.notifier)
          .addVibeReferences(vibes);

      final message = currentCount > 0
          ? l10n.toast_appendedStyleReferences(vibes.length)
          : vibes.length == 1
          ? l10n.drop_addedToVibe
          : l10n.drop_addedMultipleToVibe(vibes.length);
      AppToast.success(context, message);
    } catch (e) {
      if (context.mounted) {
        AppToast.error(context, '${l10n.vibeParseFailed}: $e');
      }
    }
  }

  Future<void> _sendHistoryImageToPreciseReference(
    BuildContext context,
    GeneratedImage image,
  ) async {
    final l10n = context.l10n;

    try {
      await ref
          .read(generationParamsNotifierProvider.notifier)
          .addPreciseReferenceFromImage(
            image.bytes,
            type: PreciseRefType.character,
            strength: 1.0,
            fidelity: 1.0,
          );

      if (!context.mounted) return;
      AppToast.success(context, l10n.drop_addedToCharacterRef);
    } catch (e) {
      if (context.mounted) {
        AppToast.error(context, l10n.gallery_sendFailed(e.toString()));
      }
    }
  }

  Widget _buildBottomActions(
    BuildContext context,
    _HistoryPanelStructure state,
    ThemeData theme,
  ) => Builder(
    builder: (context) {
      final batch = ImageCardBatchScope.maybeOf(context)!;
      final extent = context.interactionPolicy.minimumControlExtent;
      final height = extent < 44 ? 44.0 : extent;
      final count = batch.targetIds.length;
      final rows = [
        batch.actions.where((action) => !action.isDanger).toList(),
        batch.actions.where((action) => action.isDanger).toList(),
      ].where((row) => row.isNotEmpty);
      return Container(
        padding: const EdgeInsets.all(12),
        decoration: BoxDecoration(
          color: theme.colorScheme.surface,
          border: Border(
            top: BorderSide(color: theme.dividerColor.withValues(alpha: 0.3)),
          ),
        ),
        // 危险动作单独占一行：与主要动作隔开，窄面板里也不挤压文字按钮。
        child: Column(
          mainAxisSize: MainAxisSize.min,
          spacing: 8,
          children: [
            for (final row in rows)
              Row(
                spacing: 8,
                children: [
                  for (final action in row)
                    Expanded(
                      child: _buildBatchButton(context, action, count, height),
                    ),
                ],
              ),
          ],
        ),
      );
    },
  );

  Widget _buildBatchButton(
    BuildContext context,
    ImageCardAction action,
    int count,
    double height,
  ) {
    final onPressed = action.canInvoke
        ? () => unawaited(dispatchImageCardAction(context, action))
        : null;
    final key = ValueKey('history-batch-action-${action.id.name}');
    final label = Text('${action.label} ($count)');
    final icon = Icon(action.icon, size: 20);
    return action.isPrimary
        ? FilledButton.icon(
            key: key,
            onPressed: onPressed,
            icon: icon,
            label: label,
            style: FilledButton.styleFrom(minimumSize: Size(0, height)),
          )
        : OutlinedButton.icon(
            key: key,
            onPressed: onPressed,
            icon: icon,
            label: label,
            style: OutlinedButton.styleFrom(
              minimumSize: Size(0, height),
              foregroundColor: action.isDanger
                  ? Theme.of(context).colorScheme.error
                  : null,
            ),
          );
  }

  Future<void> _openImageInExplorer(
    BuildContext context,
    GeneratedImage image,
  ) => revealGeneratedImage(context, ref, image);

  void _showLinkedDetail(BuildContext context, GeneratedImage image) {
    final state = ref.read(imageGenerationNotifierProvider);
    final sequence = state.detailSequenceFor(image);
    final initialIndex = sequence.indexWhere((item) => item.id == image.id);
    final detailImages = sequence.map(_createDetailData).toList();
    final currentRoundIds = state.currentImages.map((item) => item.id).toSet();
    GeneratedImage? sourceForDetail(ImageDetailData detail) =>
        sequence.cast<GeneratedImage?>().firstWhere(
          (item) => item?.id == detail.identifier,
          orElse: () => null,
        );
    if (!context.mounted || detailImages.isEmpty) return;

    ImageDetailOpener.showMultipleImmediate(
      context,
      images: detailImages,
      initialIndex: initialIndex < 0 ? 0 : initialIndex,
      showMetadataPanel: true,
      showThumbnails: detailImages.length > 1,
      callbacks: ImageDetailCallbacks(
        onSave: (detail) async {
          await GenerationSaveService.saveImageFromDetail(context, ref, detail);
        },
        parametersAreCurrent: (detail) =>
            currentRoundIds.contains(detail.identifier),
        onReuseMetadata: (detail) async {
          final source = sourceForDetail(detail);
          if (source != null) {
            await _reuseHistoryParameters(context, source);
          }
        },
        onReuseSeed: (detail) async {
          final source = sourceForDetail(detail);
          if (source != null) _reuseGeneratedSeed(context, source);
        },
        onFavoriteToggle: (detail) {
          final source = sourceForDetail(detail);
          if (source != null) {
            unawaited(toggleGeneratedImageFavorite(context, ref, source));
          }
        },
      ),
    );
  }

  ImageDetailData _createDetailData(GeneratedImage image) {
    final filePath = image.filePath;
    if (filePath != null && filePath.isNotEmpty) {
      return FileImageDetailData(
        filePath: filePath,
        cachedBytes: image.bytes,
        id: image.id,
        initialMetadata: image.metadata,
        showCopyButton: image.canSave,
      );
    }
    return GeneratedImageDetailData(
      imageBytes: image.bytes,
      metadata: image.metadata,
      id: image.id,
      showSaveButton: image.canSave,
      showCopyButton: image.canSave,
      preserveOriginalBytesOnSave: image.preserveOriginalBytesOnSave,
      fixedTagUsageSnapshot: image.fixedTagUsageSnapshot,
    );
  }

  /// 显示保存到词库对话框
  Future<void> _showSaveToLibraryDialog(
    BuildContext context,
    Uint8List bytes,
  ) async {
    // 历史记录中的图像需要尝试从元数据解析提示词
    String prompt = '';

    try {
      final extractedMeta = await ImageMetadataService().getMetadataFromBytes(
        bytes,
      );
      if (extractedMeta != null && extractedMeta.prompt.isNotEmpty) {
        prompt = extractedMeta.prompt;
      }
    } catch (e) {
      debugPrint('解析图像元数据失败: $e');
    }

    // 解析别名引用，保存实际内容到词库
    final aliasResolver = ref.read(aliasResolverServiceProvider.notifier);
    final resolvedPrompt = aliasResolver.resolveAliases(prompt);

    final tagLibraryState = ref.read(tagLibraryPageNotifierProvider);

    if (!context.mounted) return;

    await EntryAddDialog.show(
      context,
      categories: tagLibraryState.categories,
      initialContent: resolvedPrompt,
      initialImageBytes: bytes,
    );
  }

  void _showClearDialog(BuildContext context, WidgetRef ref) async {
    final confirmed = await ThemedConfirmDialog.show(
      context: context,
      title: context.l10n.generation_clearHistory,
      content: context.l10n.generation_clearHistoryConfirm,
      confirmText: context.l10n.common_clear,
      cancelText: context.l10n.common_cancel,
      type: ThemedConfirmDialogType.danger,
      icon: Icons.delete_sweep_outlined,
    );

    if (confirmed) {
      ref.read(imageGenerationNotifierProvider.notifier).clearHistory();
      setState(() {
        _selection.clearSelection();
      });
    }
  }
}

/// 历史面板中单个生成中槽位的叶子订阅：处于隐藏页签/分支时暂停订阅流式帧，
/// 避免离屏解码与整表瀑布流重算，切回历史页签时立即恢复最新帧。
class _HistoryStreamingSlotCard extends ConsumerWidget {
  const _HistoryStreamingSlotCard({
    required this.presentationProvider,
    required this.generationIndex,
    required this.imageWidth,
    required this.imageHeight,
  });

  final ProviderListenable<ImageGenerationState> presentationProvider;
  final int generationIndex;
  final int imageWidth;
  final int imageHeight;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final isVisible =
        AppBranchVisibility.of(context) && TickerMode.valuesOf(context).enabled;
    if (!isVisible) {
      return const SizedBox.shrink();
    }

    final slotData = ref.watch(
      presentationProvider.select((state) {
        final completedCount = state.currentImages.length;
        final previewSlots = [
          for (final slot in state.streamPreviewSlots)
            if (slot.imageNumber > completedCount) slot,
        ]..sort((a, b) => a.imageNumber.compareTo(b.imageNumber));
        if (previewSlots.isNotEmpty && generationIndex < previewSlots.length) {
          final slot = previewSlots[generationIndex];
          return (
            valid: true,
            currentImage: slot.imageNumber,
            totalImages: slot.totalImages,
            retryAttempt: slot.retryAttempt,
            maxRetries: slot.maxRetries,
            progress: slot.progress,
            streamPreview: slot.previewBytes,
            focusedPreviewPlacement: slot.focusedPreviewPlacement,
          );
        }
        if (previewSlots.isEmpty && generationIndex == 0) {
          return (
            valid: true,
            currentImage: state.currentImage,
            totalImages: state.totalImages,
            retryAttempt: state.retryAttempt,
            maxRetries: state.maxRetries,
            progress: state.progress,
            streamPreview: state.streamPreview,
            focusedPreviewPlacement: state.focusedPreviewPlacement,
          );
        }
        return (
          valid: false,
          currentImage: 0,
          totalImages: 0,
          retryAttempt: 0,
          maxRetries: 0,
          progress: 0.0,
          streamPreview: null,
          focusedPreviewPlacement: null,
        );
      }),
    );

    if (!slotData.valid) {
      return const SizedBox.shrink();
    }

    return SelectableImageCard(
      isGenerating: true,
      currentImage: slotData.currentImage,
      totalImages: slotData.totalImages,
      retryAttempt: slotData.retryAttempt,
      maxRetries: slotData.maxRetries,
      progress: slotData.progress,
      streamPreview: slotData.streamPreview,
      focusedPreviewPlacement: slotData.focusedPreviewPlacement,
      imageWidth: imageWidth,
      imageHeight: imageHeight,
      enableSelection: false,
      enableContextMenu: false,
    );
  }
}
