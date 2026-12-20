import '../../../providers/generation/image_card_selection_provider.dart';
import '../../../selection/card_selection_scope.dart';
import '../../../widgets/common/image_card_batch_scope.dart';
import '../../../widgets/bulk_action_bar.dart';
import '../services/generated_image_favorite.dart';
import '../services/generated_image_reveal.dart';
import '../services/generation_image_batch_actions.dart';
import '../services/generation_image_deletion.dart';
import 'package:nai_launcher/data/models/image/image_postprocess_phase.dart';
import 'dart:async';
import 'dart:math';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:path/path.dart' as p;

import '../../../../core/enums/precise_ref_type.dart';
import '../../../../core/platform/platform_capabilities.dart';
import '../../../../core/services/character_conversion_service.dart';
import '../../../../core/shortcuts/default_shortcuts.dart';
import '../../../../core/shortcuts/shortcut_config.dart';
import '../../../../core/shortcuts/shortcut_manager.dart';
import '../../../../core/utils/character_prompt_block_parser.dart';
import '../../../../core/utils/image_save_utils.dart';
import '../../../../core/utils/localization_extension.dart';
import '../../../../core/utils/nai_resolution_adapter.dart';
import '../../../../core/utils/prompt_preset_resolution.dart';
import '../../../../core/utils/vibe_file_parser.dart';
import '../../../../data/models/image/image_stream_chunk.dart';
import '../../../providers/alias_resolver_service.dart';
import '../../../adaptive/window_size_class.dart';
import '../../../providers/generation/generation_params_selectors.dart';
import '../../../providers/generation/image_generation_selectors.dart';
import '../../../providers/generation/generation_view_state_provider.dart';
import '../../../providers/generation/preview_selection_provider.dart';
import '../../../providers/history_click_behavior_provider.dart';
import '../../../providers/character_position_canvas_provider.dart';
import '../../../providers/character_prompt_provider.dart';
import '../../../providers/fixed_tags_provider.dart';
import '../../../providers/image_generation_provider.dart';
import '../../../providers/system_album_provider.dart';
import '../../../providers/local_gallery_provider.dart';
import '../../../providers/quality_preset_provider.dart';
import '../../../providers/preview_transparency_provider.dart';
import '../../../providers/reverse_prompt_provider.dart';
import '../../../providers/tag_library_page_provider.dart';
import '../../../providers/shortcuts_provider.dart';
import '../../../providers/uc_preset_provider.dart';
import '../../../services/image_workflow_launcher.dart';
import '../../../services/image_metadata_import_workflow.dart';
import '../../../widgets/app_branch_visibility.dart';
import '../../../widgets/character/character_position_canvas.dart';
import '../../../widgets/common/app_toast.dart';
import '../../../widgets/common/album_save_feedback.dart';
import '../../../widgets/common/duplicate_save_notice.dart';
import '../../../widgets/common/draggable_memory_image.dart';
import '../../../widgets/common/image_detail/file_image_detail_data.dart';
import '../../../widgets/common/image_detail/image_detail_data.dart';
import '../../../widgets/common/image_detail/image_detail_viewer.dart';
import '../../../widgets/common/selectable_image_card.dart';
import '../../../widgets/common/transparency_background.dart';
import '../../../widgets/image_editor/image_editor_screen.dart';
import '../../../utils/generation_error_l10n.dart';
import '../../../utils/image_detail_opener.dart';
import '../../../utils/precise_ref_library_import_helper.dart';
import '../../tag_library_page/widgets/entry_add_dialog.dart';
import '../../../widgets/common/image_comparison_view.dart';
import 'generation_canvas_transition.dart';
import 'preview_info_bar.dart';

class PreviewNavShortcuts extends ConsumerWidget {
  const PreviewNavShortcuts({required this.child, super.key});

  final Widget child;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final focusNode = ref.watch(generationPreviewFocusNodeProvider);
    final behavior = ref.watch(historyClickBehaviorNotifierProvider);
    if (behavior != HistoryClickBehavior.selectPreview) {
      return Focus(focusNode: focusNode, child: child);
    }

    final config = ref
        .watch(shortcutConfigNotifierProvider)
        .when(
          data: (value) => value,
          loading: ShortcutConfig.createDefault,
          error: (_, _) => ShortcutConfig.createDefault(),
        );
    final bindings = <ShortcutActivator, VoidCallback>{};
    if (config.enableShortcuts) {
      void register(String id, VoidCallback callback) {
        final binding = config.bindings[id];
        if (binding == null ||
            !binding.enabled ||
            binding.context != ShortcutContext.generation) {
          return;
        }
        final activator = AppShortcutManager.parseActivator(
          binding.effectiveShortcut,
        );
        if (activator != null) bindings.putIfAbsent(activator, () => callback);
      }

      register(
        ShortcutIds.generationPrevImage,
        ref.read(generationPreviewSelectionProvider.notifier).selectPrevious,
      );
      register(
        ShortcutIds.generationNextImage,
        ref.read(generationPreviewSelectionProvider.notifier).selectNext,
      );
    }

    final focusedChild = Focus(focusNode: focusNode, child: child);
    if (bindings.isEmpty) return focusedChild;
    return CallbackShortcuts(bindings: bindings, child: focusedChild);
  }
}

/// 图像预览组件
class ImagePreviewWidget extends ConsumerStatefulWidget {
  const ImagePreviewWidget({super.key, this.presentationProvider});

  final ProviderListenable<ImageGenerationState>? presentationProvider;

  /// Resolves a grid that never squeezes preview cards below their usable size.
  @visibleForTesting
  static int resolveGridColumnCount(int imageCount, double availableWidth) {
    const minCardWidth = 150.0;
    const spacing = 12.0;
    const horizontalPadding = 16.0;
    final idealColumns = imageCount <= 4
        ? 2
        : imageCount <= 6
        ? 3
        : 4;
    final usableWidth = max(0.0, availableWidth - horizontalPadding);
    final fittingColumns = max(
      1,
      ((usableWidth + spacing) / (minCardWidth + spacing)).floor(),
    );
    return min(idealColumns, fittingColumns);
  }

  @override
  ConsumerState<ImagePreviewWidget> createState() => _ImagePreviewWidgetState();
}

typedef _PreviewContentStructure = ({
  GenerationStatus status,
  bool isGenerating,
  bool preparingCanvas,
  String? errorMessage,
  int totalImages,
  int activeSeed,
  int? batchWidth,
  int? batchHeight,
  GenerationPanelImages panelImages,
  int visibleStreamSlotCount,
});

class _ImagePreviewWidgetState extends ConsumerState<ImagePreviewWidget> {
  ProviderListenable<ImageGenerationState> get _presentationProvider =>
      widget.presentationProvider ?? imageGenerationNotifierProvider;

  bool _preparingCanvas(ImageGenerationState state) =>
      state.isPreparing &&
      (state.status == GenerationStatus.idle ||
          (state.currentImage > 0 && state.totalImages > 0));

  _PreviewContentStructure _selectContentStructure(ImageGenerationState state) {
    final completedCount = state.currentImages.length;
    var visibleSlots = 0;
    for (final slot in state.streamPreviewSlots) {
      if (slot.imageNumber > completedCount) visibleSlots++;
    }
    return (
      status: state.status,
      isGenerating: state.isGenerating,
      preparingCanvas: _preparingCanvas(state),
      errorMessage: state.errorMessage,
      totalImages: state.totalImages,
      activeSeed: state.activeSeed,
      batchWidth: state.batchWidth,
      batchHeight: state.batchHeight,
      panelImages: state.panelImages,
      visibleStreamSlotCount: visibleSlots,
    );
  }

  @override
  Widget build(BuildContext context) {
    // 外壳只随图像集合变化重建；流式预览帧由内层 Consumer 单独承担。
    final panelImages = ref.watch(
      _presentationProvider.select(selectGenerationPanelImages),
    );
    final theme = Theme.of(context);
    final selection = ref.watch(generationImageCardSelectionProvider);
    final selectionNotifier = ref.read(
      generationImageCardSelectionProvider.notifier,
    );
    final presented = panelImages.displayImages
        .where((image) => image.canBulkSelect)
        .map((image) => image.id)
        .toList();
    final selectedImages = panelImages.selectableMergedImages
        .where((image) => selection.isSelected(image.id))
        .toList();

    // 使用 GestureDetector 吸收整个区域的点击事件，避免 Windows 系统提示音
    return ImageCardBatchScope(
      runner: selectionNotifier.actionRunner,
      targetIds: selection.selectedIds,
      actions: GenerationImageBatchActions(
        context: context,
        images: selectedImages,
        album: ref.read(systemAlbumProvider),
        selection: selectionNotifier,
        deletion: GenerationImageDeletion(context: context, ref: ref),
      ).build(),
      child: CardSelectionScope(
        selection: selection,
        commands: selectionNotifier,
        orderedIds: presented,
        child: CardSelectionShortcuts(
          child: Column(
            children: [
              Expanded(
                child: PreviewNavShortcuts(
                  child: GestureDetector(
                    behavior: HitTestBehavior.opaque,
                    onTap: () {
                      if (ref.read(historyClickBehaviorNotifierProvider) ==
                          HistoryClickBehavior.selectPreview) {
                        ref
                            .read(generationPreviewFocusNodeProvider)
                            .requestFocus();
                      }
                    },
                    child: LayoutBuilder(
                      builder: (context, constraints) {
                        final compact = WindowSizeClass.fromWidth(
                          constraints.maxWidth,
                        ).isCompact;
                        return Padding(
                          padding: EdgeInsets.fromLTRB(
                            16,
                            16,
                            16,
                            compact ? 4 : 16,
                          ),
                          child: Consumer(
                            builder: (context, ref, _) => _buildContent(
                              context,
                              ref,
                              ref.watch(
                                _presentationProvider.select(
                                  _selectContentStructure,
                                ),
                              ),
                              theme,
                            ),
                          ),
                        );
                      },
                    ),
                  ),
                ),
              ),
              if (selection.isActive)
                Builder(
                  builder: (context) => BulkActionBar(
                    selectedCount: selection.selectedCount,
                    isAllSelected:
                        presented.isNotEmpty &&
                        presented.every(selection.isSelected),
                    onExit: selectionNotifier.exit,
                    onSelectAll: () => presented.every(selection.isSelected)
                        ? selectionNotifier.deselectAll(presented)
                        : selectionNotifier.selectAll(presented),
                    actions: imageCardBulkItems(context),
                  ),
                ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildContent(
    BuildContext context,
    WidgetRef ref,
    _PreviewContentStructure state,
    ThemeData theme,
  ) {
    final dimensions = ref.watch(
      generationParamsNotifierProvider.select(selectPreviewDimensionsViewData),
    );
    final busy = state.isGenerating || state.preparingCanvas;
    final finishedSingle = state.isGenerating && state.totalImages == 1
        ? state.panelImages.currentImages.singleOrNull
        : null;
    final generating = busy && finishedSingle == null;
    final hasError = !busy && state.status == GenerationStatus.error;
    final showCharacterCanvas =
        !busy &&
        !hasError &&
        ref.watch(characterPositionCanvasProvider) &&
        ref.watch(characterPositionCanvasAvailableProvider);
    final image =
        finishedSingle ??
        (!busy && !hasError && !showCharacterCanvas
            ? _singleDisplayImage(ref, state.panelImages)
            : null);
    final infoImage =
        image ??
        (!generating && !hasError && !showCharacterCanvas
            ? state.panelImages.displayImages.firstOrNull
            : null);
    final width = generating
        ? state.batchWidth ?? dimensions.width
        : infoImage?.width ?? dimensions.width;
    final height = generating
        ? state.batchHeight ?? dimensions.height
        : infoImage?.height ?? dimensions.height;
    final comparisonAvailable = image?.canCompareWithSource ?? false;
    final comparisonEnabled =
        comparisonAvailable && ref.watch(generationComparisonEnabledProvider);
    final Widget canvas;
    final bool grid;

    if (generating) {
      grid =
          state.isGenerating &&
          (state.panelImages.currentImages.isNotEmpty ||
              state.visibleStreamSlotCount > 1);
      canvas = grid
          ? _buildGeneratingWithCompletedImages(
              context,
              ref,
              state,
              theme,
              width,
              height,
            )
          : _buildSingleGeneratingState(
              width,
              height,
              preparing: !state.isGenerating,
            );
    } else {
      grid = image == null && infoImage != null;
      canvas = switch ((hasError, showCharacterCanvas, image)) {
        (true, _, _) => _buildErrorState(theme, state.errorMessage, context),
        (_, true, _) => const CharacterPositionCanvasView(),
        (_, _, final GeneratedImage result) => _buildSingleAspectRatioCard(
          aspectRatio: result.aspectRatio,
          child: _buildGeneratedImageCard(
            context: context,
            ref: ref,
            image: result,
            showIndex: false,
            comparisonEnabled: comparisonEnabled,
          ),
        ),
        _ when grid => _buildMultiImageGrid(
          context,
          ref,
          state.panelImages.displayImages,
          theme,
        ),
        _ => _buildEmptyState(theme, context),
      };
    }

    return _PreviewCanvasLayout(
      aspectRatio: grid ? null : width / height,
      canvas: GenerationCanvasTransition(
        generating: generating,
        hasImage: infoImage != null,
        child: canvas,
      ),
      infoBar: PreviewInfoBar(
        image: infoImage,
        width: width,
        height: height,
        generating: generating,
        activeSeed: generating ? state.activeSeed : -1,
        comparisonEnabled: comparisonEnabled,
        onComparisonChanged: comparisonAvailable
            ? (enabled) =>
                  ref.read(generationComparisonEnabledProvider.notifier).state =
                      enabled
            : null,
      ),
    );
  }

  GeneratedImage? _singleDisplayImage(
    WidgetRef ref,
    GenerationPanelImages panelImages,
  ) {
    final behavior = ref.watch(historyClickBehaviorNotifierProvider);
    if (behavior == HistoryClickBehavior.selectPreview) {
      final selectedId = ref.watch(generationPreviewSelectionProvider);
      final selectedImage = panelImages.findImageById(selectedId);
      if (selectedImage != null) return selectedImage;
    }
    return panelImages.displayImages.length == 1
        ? panelImages.displayImages.single
        : null;
  }

  Widget _buildStreamingGeneratingCard({
    required int slotIndex,
    required int imageWidth,
    required int imageHeight,
    bool preparing = false,
  }) {
    return _PreviewStreamingCard(
      presentationProvider: _presentationProvider,
      slotIndex: slotIndex,
      preparing: preparing,
      imageWidth: imageWidth,
      imageHeight: imageHeight,
    );
  }

  /// 构建多图网格视图
  Widget _buildMultiImageGrid(
    BuildContext context,
    WidgetRef ref,
    List<GeneratedImage> images,
    ThemeData theme,
  ) {
    // 使用第一张图像的宽高比（同一批次图像分辨率相同）
    final aspectRatio = images.isNotEmpty ? images.first.aspectRatio : 1.0;

    return LayoutBuilder(
      builder: (context, constraints) {
        final crossAxisCount = ImagePreviewWidget.resolveGridColumnCount(
          images.length,
          constraints.maxWidth,
        );

        return GridView.builder(
          padding: const EdgeInsets.all(8),
          gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
            crossAxisCount: crossAxisCount,
            crossAxisSpacing: 12,
            mainAxisSpacing: 12,
            childAspectRatio: aspectRatio,
          ),
          itemCount: images.length,
          itemBuilder: (context, index) {
            final image = images[index];
            return _buildGeneratedImageCard(
              context: context,
              ref: ref,
              image: image,
              index: index,
              showIndex: true,
            );
          },
        );
      },
    );
  }

  /// 生成中 + 有已完成图像的混合视图
  Widget _buildGeneratingWithCompletedImages(
    BuildContext context,
    WidgetRef ref,
    _PreviewContentStructure state,
    ThemeData theme,
    int imageWidth,
    int imageHeight,
  ) {
    final completedImages = state.panelImages.currentImages;
    final generatingCount = state.visibleStreamSlotCount > 0
        ? state.visibleStreamSlotCount
        : 1;
    final totalItems = completedImages.length + generatingCount;
    final aspectRatio = imageWidth / imageHeight;

    return LayoutBuilder(
      builder: (context, constraints) {
        final crossAxisCount = ImagePreviewWidget.resolveGridColumnCount(
          totalItems,
          constraints.maxWidth,
        );

        return GridView.builder(
          padding: const EdgeInsets.all(8),
          gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
            crossAxisCount: crossAxisCount,
            crossAxisSpacing: 12,
            mainAxisSpacing: 12,
            childAspectRatio: aspectRatio,
          ),
          itemCount: totalItems,
          itemBuilder: (context, index) {
            // 已完成的图像
            if (index < completedImages.length) {
              final image = completedImages[index];
              return _buildGeneratedImageCard(
                context: context,
                ref: ref,
                image: image,
                index: index,
                showIndex: true,
              );
            }

            final generationIndex = index - completedImages.length;
            return _buildStreamingGeneratingCard(
              slotIndex: generationIndex,
              imageWidth: imageWidth,
              imageHeight: imageHeight,
            );
          },
        );
      },
    );
  }

  /// 生成中的居中显示（无已完成图像时）
  Widget _buildSingleGeneratingState(
    int imageWidth,
    int imageHeight, {
    required bool preparing,
  }) {
    final aspectRatio = imageWidth / imageHeight;
    return _buildSingleAspectRatioCard(
      aspectRatio: aspectRatio,
      child: _buildStreamingGeneratingCard(
        slotIndex: 0,
        imageWidth: imageWidth,
        imageHeight: imageHeight,
        preparing: preparing,
      ),
    );
  }

  Widget _buildEmptyState(ThemeData theme, BuildContext context) {
    return SingleChildScrollView(
      padding: const EdgeInsets.symmetric(vertical: 8),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        mainAxisAlignment: MainAxisAlignment.center,
        children: [
          Icon(
            Icons.image_outlined,
            size: 80,
            color: theme.colorScheme.onSurfaceVariant.withValues(alpha: 0.65),
          ),
          const SizedBox(height: 16),
          Text(
            context.l10n.generation_emptyPromptHint,
            textAlign: TextAlign.center,
            style: theme.textTheme.bodyLarge?.copyWith(
              color: theme.colorScheme.onSurfaceVariant,
            ),
          ),
          const SizedBox(height: 8),
          Text(
            context.l10n.generation_imageWillShowHere,
            textAlign: TextAlign.center,
            style: theme.textTheme.bodySmall?.copyWith(
              color: theme.colorScheme.onSurfaceVariant.withValues(alpha: 0.75),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildErrorState(
    ThemeData theme,
    String? message,
    BuildContext context,
  ) {
    // 解析错误代码和详情
    final (errorTitle, errorHint) = describeGenerationError(context, message);

    return SingleChildScrollView(
      padding: const EdgeInsets.symmetric(vertical: 8),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        mainAxisAlignment: MainAxisAlignment.center,
        children: [
          Icon(Icons.error_outline, size: 64, color: theme.colorScheme.error),
          const SizedBox(height: 16),
          Text(
            errorTitle,
            style: theme.textTheme.titleMedium?.copyWith(
              color: theme.colorScheme.error,
            ),
            textAlign: TextAlign.center,
          ),
          if (errorHint != null) ...[
            const SizedBox(height: 8),
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 32),
              child: Text(
                errorHint,
                style: theme.textTheme.bodySmall?.copyWith(
                  color: theme.colorScheme.onSurface.withValues(alpha: 0.6),
                ),
                textAlign: TextAlign.center,
              ),
            ),
          ],
        ],
      ),
    );
  }

  Widget _buildGeneratedImageCard({
    required BuildContext context,
    required WidgetRef ref,
    required GeneratedImage image,
    required bool showIndex,
    int? index,
    bool comparisonEnabled = false,
  }) {
    final imageBytes = image.bytes;
    final canUseAsInput = image.canUseAsGenerationInput;
    final isFailedSnapshot = image.isFailedStreamSnapshot;
    final isCurrentRound = ref.watch(
      _presentationProvider.select(
        (state) => state.currentImages.any((item) => item.id == image.id),
      ),
    );
    // 新生成的图通常不在图库当前页，收藏状态按文件单独读取。
    final isFavorite = watchImageFavorite(ref, image.filePath);

    final card = SelectableImageCard(
      imageBytes: imageBytes,
      sourceFilePath: image.filePath,
      imageIdentity: image.id,
      index: index,
      showIndex: showIndex,
      // 透明像素透出所选底色（棋盘格/纯色），与官网结果区一致
      underlay: TransparencyBackgroundLayer(
        style: ref.watch(previewTransparencyNotifierProvider),
      ),
      completionPreview: ref.watch(
        _presentationProvider.select(
          (state) => state.completionPreviews[image.id],
        ),
      ),
      imageContent: comparisonEnabled
          ? ImageComparisonView(
              key: ValueKey('generation-image-comparison-${image.id}'),
              sourceImageBytes: image.comparisonSource!.bytes,
              generatedImageBytes: imageBytes,
            )
          : null,
      hoverEffectsEnabled: !comparisonEnabled,
      enableHoverScale: !comparisonEnabled,
      enableSelection: image.canBulkSelect && !comparisonEnabled,
      showSelectionOnHover: false,
      selectionMode: ref.watch(generationImageCardSelectionProvider).isActive,
      isSelected: ref
          .watch(generationImageCardSelectionProvider)
          .isSelected(image.id),
      allowRepeatedModifierTaps: true,
      onSelectionChanged: image.canBulkSelect
          ? (selected) {
              final selection = ref.read(
                generationImageCardSelectionProvider.notifier,
              );
              selected
                  ? selection.enterAndSelect(image.id)
                  : selection.deselect(image.id);
            }
          : null,
      onLongPress: image.canBulkSelect
          ? () => ref
                .read(generationImageCardSelectionProvider.notifier)
                .enterAndSelect(image.id)
          : null,
      enableSaveAction: image.canSave,
      enableCopyAction: image.canSave,
      isFavorite: isFavorite,
      onReuseParameters: !isCurrentRound && canUseAsInput
          ? () => _reuseImageParameters(context, image)
          : null,
      // 本轮图的参数就是当前参数，只提供复用种子；其余两项都提供。
      onReuseSeed: canUseAsInput
          ? () => _reuseGeneratedSeed(context, image)
          : null,
      onFavoriteToggle: image.canFavorite
          ? () => toggleGeneratedImageFavorite(context, ref, image)
          : null,
      statusBadgeLabel: isFailedSnapshot
          ? context.l10n.generation_failedStreamSnapshot
          : image.postprocessError != null
          ? context.l10n.generation_enhancementFailed
          : null,
      statusBadgeTooltip: isFailedSnapshot
          ? context.l10n.generation_failedStreamSnapshotHint
          : image.postprocessError != null
          ? context.l10n.generation_enhancementRetryHint
          : null,
      onTap: () => _showFullscreenImage(image),
      onReversePrompt: canUseAsInput
          ? () => unawaited(_sendPreviewImageToReversePrompt(context, image))
          : null,
      onImageToImage: canUseAsInput
          ? () => _sendPreviewImageToImageToImage(context, image)
          : null,
      onVibeTransfer: canUseAsInput
          ? () => unawaited(_sendPreviewImageToVibeTransfer(context, image))
          : null,
      onPreciseReference: canUseAsInput
          ? () => unawaited(_sendPreviewImageToPreciseReference(context, image))
          : null,
      onSaveToPreciseRefLibrary: canUseAsInput
          ? () => unawaited(
              saveBytesToPreciseRefLibrary(ref, context, image.bytes),
            )
          : null,
      onEditImage: canUseAsInput
          ? () => ImageWorkflowLauncher.openEditor(
              context,
              ref,
              imageBytes,
              mode: ImageEditorMode.edit,
            )
          : null,
      onInpaint: canUseAsInput
          ? () => ImageWorkflowLauncher.openInpaint(context, ref, imageBytes)
          : null,
      onGenerateVariations: canUseAsInput
          ? () => ImageWorkflowLauncher.generateVariations(
              context,
              ref,
              imageBytes,
            )
          : null,
      onDirectorTools: canUseAsInput
          ? () => ImageWorkflowLauncher.openDirectorTools(
              context,
              ref,
              imageBytes,
            )
          : null,
      onEnhance: canUseAsInput
          ? () => ImageWorkflowLauncher.openEnhance(ref, imageBytes)
          : null,
      onUpscale: canUseAsInput
          ? () => ImageWorkflowLauncher.openUpscale(ref, imageBytes)
          : null,
      onOpenInExplorer:
          image.canSave && PlatformCapabilities.current.supportsOpenFolder
          ? () => _openImageInExplorer(context, image)
          : null,
      onSaveToLibrary: canUseAsInput
          ? (bytes, _) => _showSaveToLibraryDialog(context, bytes)
          : null,
    );

    if (!image.canDrag) {
      return card;
    }

    return DraggableMemoryImage(
      imageId: image.id,
      imageBytes: imageBytes,
      feedbackPixelWidth: image.width,
      feedbackPixelHeight: image.height,
      feedbackFormat: 'PNG',
      fileName: _previewImageFileName(image),
      sourceFilePath: image.filePath,
      enabled: !comparisonEnabled,
      child: card,
    );
  }

  String _previewImageFileName(GeneratedImage image) {
    final filePath = image.filePath;
    if (filePath != null && filePath.isNotEmpty) {
      return p.basename(filePath);
    }
    return 'generation_${image.id}.png';
  }

  void _reuseGeneratedSeed(BuildContext context, GeneratedImage image) {
    final seed = image.metadata?.seed;
    if (seed == null) {
      AppToast.warning(context, context.l10n.toast_imageHasNoMetadata);
      return;
    }
    ref.read(generationParamsNotifierProvider.notifier).updateSeed(seed);
  }

  Future<void> _reuseImageParameters(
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

  Future<void> _sendPreviewImageToReversePrompt(
    BuildContext context,
    GeneratedImage image,
  ) async {
    final l10n = context.l10n;

    try {
      await ref
          .read(reversePromptProvider.notifier)
          .addImage(image.bytes, name: _previewImageFileName(image));

      if (!context.mounted) return;
      AppToast.success(context, l10n.drop_addedToReversePrompt);
    } catch (e) {
      if (context.mounted) {
        AppToast.error(context, l10n.gallery_sendFailed(e.toString()));
      }
    }
  }

  void _sendPreviewImageToImageToImage(
    BuildContext context,
    GeneratedImage image,
  ) {
    ImageWorkflowLauncher.openImageToImage(ref, image.bytes);
    AppToast.success(context, context.l10n.drop_addedToImg2Img);
  }

  Future<void> _sendPreviewImageToVibeTransfer(
    BuildContext context,
    GeneratedImage image,
  ) async {
    final l10n = context.l10n;

    try {
      final currentState = ref.read(generationParamsNotifierProvider);
      final currentCount = currentState.vibeReferencesV4.length;
      const maxCount = 16;
      final vibes = await VibeFileParser.parseFile(
        _previewImageFileName(image),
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

  Future<void> _sendPreviewImageToPreciseReference(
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

  Future<void> _openImageInExplorer(
    BuildContext context,
    GeneratedImage image,
  ) => revealGeneratedImage(context, ref, image);

  Widget _buildSingleAspectRatioCard({
    required double aspectRatio,
    required Widget child,
  }) {
    return LayoutBuilder(
      builder: (context, constraints) {
        final cardSize = _fitAspectRatio(
          aspectRatio: aspectRatio,
          maxSize: Size(constraints.maxWidth, constraints.maxHeight),
        );

        return Center(
          child: SizedBox(
            key: const ValueKey('generation-preview-frame'),
            width: cardSize.width,
            height: cardSize.height,
            child: child,
          ),
        );
      },
    );
  }

  /// 显示保存到词库对话框
  Future<void> _showSaveToLibraryDialog(
    BuildContext context,
    Uint8List bytes,
  ) async {
    final params = ref.read(generationParamsNotifierProvider);
    final characterConfig = ref.read(characterPromptNotifierProvider);

    // 使用竖线格式合并正面提示词和角色提示词
    final positivePrompt = params.prompt;
    final enabledCharacters = characterConfig.characters
        .where((c) => c.enabled && c.prompt.isNotEmpty)
        .toList();

    final String combinedPrompt;
    if (enabledCharacters.isEmpty) {
      combinedPrompt = positivePrompt;
    } else {
      // 使用竖线格式：主提示词 | 角色1 | 角色2
      final buffer = StringBuffer(positivePrompt);
      for (final char in enabledCharacters) {
        buffer.write('\n| ${char.prompt}');
      }
      combinedPrompt = buffer.toString();
    }

    // 解析别名引用，保存实际内容到词库
    final aliasResolver = ref.read(aliasResolverServiceProvider.notifier);
    final resolvedPrompt = aliasResolver.resolveAliases(combinedPrompt);

    final tagLibraryState = ref.read(tagLibraryPageNotifierProvider);

    if (!context.mounted) return;

    await EntryAddDialog.show(
      context,
      categories: tagLibraryState.categories,
      initialContent: resolvedPrompt,
      initialImageBytes: bytes,
    );
  }

  Future<void> _showFullscreenImage(GeneratedImage selectedImage) async {
    final state = ref.read(imageGenerationNotifierProvider);
    final linkedSelection =
        ref.read(historyClickBehaviorNotifierProvider) ==
            HistoryClickBehavior.selectPreview &&
        ref.read(generationPreviewSelectionProvider) == selectedImage.id;
    final sequence = _detailSequenceForPreviewTap(
      state,
      selectedImage,
      linkedSelection: linkedSelection,
    );
    if (sequence.isEmpty) return;
    final selectedIndex = sequence.indexWhere(
      (image) => image.id == selectedImage.id,
    );
    final initialIndex = selectedIndex < 0 ? 0 : selectedIndex;

    // 简化逻辑：统一使用 FileImageDetailData 从 PNG 文件解析
    // - 已保存的图像直接使用 filePath
    // - 未保存的图像使用 GeneratedImageDetailData 作为 fallback
    final allImages = sequence.map((img) {
      if (img.filePath != null && img.filePath!.isNotEmpty) {
        return FileImageDetailData(
          filePath: img.filePath!,
          cachedBytes: img.bytes,
          id: img.id,
          initialMetadata: img.metadata,
          showCopyButton: img.canSave,
        );
      }

      // 未保存的图像：使用 GeneratedImageDetailData 作为 fallback
      return GeneratedImageDetailData(
        imageBytes: img.bytes,
        metadata: img.metadata,
        id: img.id,
        showSaveButton: img.canSave,
        showCopyButton: img.canSave,
        preserveOriginalBytesOnSave: img.preserveOriginalBytesOnSave,
        fixedTagUsageSnapshot: img.fixedTagUsageSnapshot,
      );
    }).toList();
    final currentRoundIds = ref
        .read(imageGenerationNotifierProvider)
        .currentImages
        .map((image) => image.id)
        .toSet();
    GeneratedImage? sourceForDetail(ImageDetailData detail) =>
        sequence.cast<GeneratedImage?>().firstWhere(
          (image) => image?.id == detail.identifier,
          orElse: () => null,
        );

    // 使用 ImageDetailOpener 打开详情页
    ImageDetailOpener.showMultipleImmediate(
      context,
      images: allImages,
      initialIndex: initialIndex,
      showMetadataPanel: true,
      showThumbnails: allImages.length > 1,
      callbacks: ImageDetailCallbacks(
        onSave: (image) async {
          await _saveImage(context, image);
        },
        onReuseSeed: (detail) async {
          final image = sourceForDetail(detail);
          if (image != null) _reuseGeneratedSeed(context, image);
        },
        parametersAreCurrent: (detail) =>
            currentRoundIds.contains(detail.identifier),
        onReuseMetadata: (detail) async {
          final image = sourceForDetail(detail);
          if (image != null) await _reuseImageParameters(context, image);
        },
        onFavoriteToggle: (detail) {
          final image = sourceForDetail(detail);
          if (image != null) {
            unawaited(toggleGeneratedImageFavorite(context, ref, image));
          }
        },
      ),
    );
  }

  /// 保存只进系统相册；相册里已有这张图时不保存，底部通知提供“依然保存”。
  Future<void> _saveImage(
    BuildContext context,
    ImageDetailData image, {
    bool allowDuplicate = false,
  }) async {
    final album = ref.read(systemAlbumProvider);
    try {
      final imageBytes = await image.getImageBytes();

      // 统一解析真实 seed：文件名与元数据嵌入共用同一结果
      final resolvedSeed = await ImageSaveUtils.resolveSeed(
        metadata: image.metadata,
        bytes: imageBytes,
      );
      final params = ref.read(generationParamsNotifierProvider);
      // 最终 seed：解析结果优先，回退当前参数，仍未知则随机。
      // 在生成文件名前确定，保证文件名与嵌入元数据完全一致。
      final finalSeed = resolvedSeed ?? params.seed;
      final actualSeed = finalSeed < 0
          ? Random().nextInt(4294967295)
          : finalSeed;
      final capturedFixedTags = image is GeneratedImageDetailData
          ? image.fixedTagUsageSnapshot
          : null;
      final fixedTagsState = ref.read(fixedTagsNotifierProvider);

      // 构建最终字节：外部结果可要求保留原始字节；其他图像缺少 NAI
      // 元数据时仍按当前参数重建。
      Future<Uint8List> rebuildBytes() async {
        final characterConfig = ref.read(characterPromptNotifierProvider);

        // 解析别名
        final aliasResolver = ref.read(aliasResolverServiceProvider.notifier);
        final resolvedPrompt = aliasResolver.resolveAliases(params.prompt);
        final resolvedNegative = aliasResolver.resolveAliases(
          params.negativePrompt,
        );
        final promptWithFixedTags = fixedTagsState.applyToPrompt(
          CharacterPromptBlockParser.parse(resolvedPrompt).positivePrompt,
        );
        final negativePromptWithFixedTags = fixedTagsState
            .applyToNegativePrompt(resolvedNegative);
        final qualityState = ref.read(qualityPresetNotifierProvider);
        final qualityContent = ref
            .read(qualityPresetNotifierProvider.notifier)
            .getEffectiveContent(params.model);
        final ucState = ref.read(ucPresetNotifierProvider);
        final ucPresetContent = ref
            .read(ucPresetNotifierProvider.notifier)
            .getEffectiveContent(params.model);
        final presetResolution = resolvePromptPresetSettings(
          prompt: promptWithFixedTags,
          negativePrompt: negativePromptWithFixedTags,
          qualityMode: qualityState.mode,
          qualityContent: qualityContent,
          ucPresetType: ucState.presetType,
          ucPresetContent: ucPresetContent,
          useCustomUcPreset: ucState.isCustom,
        );

        // 构建 V4 多角色提示词结构（解析别名）
        final charCaptions = <Map<String, dynamic>>[];
        final charNegCaptions = <Map<String, dynamic>>[];

        final convertedCharacters = CharacterConversionService(
          aliasResolver: aliasResolver.resolveAliases,
        ).convert(characterConfig);
        for (final char in convertedCharacters.characters) {
          charCaptions.add({
            'char_caption': char.prompt,
            'centers': [
              {'x': 0.5, 'y': 0.5},
            ],
          });
          charNegCaptions.add({
            'char_caption': char.negativePrompt,
            'centers': [
              {'x': 0.5, 'y': 0.5},
            ],
          });
        }

        final encodedSize = NaiResolutionAdapter.readImageSize(imageBytes);
        final paramsForSave = params.copyWith(
          prompt: presetResolution.prompt,
          negativePrompt: presetResolution.negativePrompt,
          qualityToggle: presetResolution.qualityToggle,
          ucPreset: presetResolution.ucPreset,
          omitQualityTagHint: presetResolution.omitQualityTagHint,
          omitUcPresetTagHint: presetResolution.omitUcPresetTagHint,
          width: encodedSize?.$1 ?? params.width,
          height: encodedSize?.$2 ?? params.height,
        );
        return ImageSaveUtils.rebuildImageBytesWithMetadata(
          imageBytes: imageBytes,
          params: paramsForSave,
          actualSeed: actualSeed,
          charCaptions: charCaptions,
          charNegCaptions: charNegCaptions,
          useCoords: !characterConfig.globalAiChoice,
        );
      }

      final bytes = await ImageSaveUtils.resultBytesForSave(
        imageBytes: imageBytes,
        preserveOriginalBytes: image.preserveOriginalBytesOnSave,
        fixedTagUsageSnapshot: capturedFixedTags,
        rebuiltFixedTagUsageSnapshot:
            capturedFixedTags ?? fixedTagsState.captureUsage(),
        rebuild: rebuildBytes,
      );
      final saved = await album.save(
        bytes: bytes,
        identity: imageBytes,
        fileName: ImageSaveUtils.albumFileName(seed: actualSeed),
        source: 'preview-save',
        allowDuplicate: allowDuplicate,
      );
      if (!context.mounted) return;
      if (saved.duplicate) {
        showDuplicateSaveNotice(
          context,
          onSaveAnyway: () {
            if (mounted) {
              unawaited(_saveImage(context, image, allowDuplicate: true));
            }
          },
        );
        return;
      }
      showAlbumSaved(context, album, saved.location);
    } catch (e) {
      if (context.mounted) {
        AppToast.error(context, context.l10n.image_saveFailed(e.toString()));
      }
    }
  }
}

class _PreviewCanvasLayout extends StatelessWidget {
  const _PreviewCanvasLayout({
    required this.aspectRatio,
    required this.canvas,
    required this.infoBar,
  });

  final double? aspectRatio;
  final Widget canvas;
  final Widget infoBar;

  @override
  Widget build(BuildContext context) => LayoutBuilder(
    builder: (context, constraints) {
      final barHeight = min(
        PreviewInfoBar.heightFor(context),
        constraints.maxHeight,
      );
      final canvasHeight = constraints.maxHeight - barHeight;
      final compact = WindowSizeClass.fromWidth(constraints.maxWidth).isCompact;
      final gap = min(compact ? 4.0 : 8.0, canvasHeight);
      final ratio = aspectRatio;
      final barWidth = ratio == null
          ? constraints.maxWidth
          : max(
              min(240.0, constraints.maxWidth),
              _fitAspectRatio(
                aspectRatio: ratio,
                maxSize: Size(constraints.maxWidth, canvasHeight - gap),
              ).width,
            );
      return Column(
        children: [
          Expanded(child: canvas),
          SizedBox(height: gap),
          SizedBox(
            width: barWidth,
            height: barHeight,
            child: Align(alignment: Alignment.centerLeft, child: infoBar),
          ),
        ],
      );
    },
  );
}

Size _fitAspectRatio({required double aspectRatio, required Size maxSize}) {
  final safeAspectRatio = aspectRatio.isFinite && aspectRatio > 0
      ? aspectRatio
      : 1.0;
  final maxWidth = maxSize.width.isFinite ? max(0.0, maxSize.width) : 500.0;
  final maxHeight = maxSize.height.isFinite ? max(0.0, maxSize.height) : 650.0;

  var width = maxWidth;
  var height = width / safeAspectRatio;
  if (height > maxHeight) {
    height = maxHeight;
    width = height * safeAspectRatio;
  }

  return Size(
    width.clamp(0.0, maxWidth).toDouble(),
    height.clamp(0.0, maxHeight).toDouble(),
  );
}

List<GeneratedImage> _detailSequenceForPreviewTap(
  ImageGenerationState state,
  GeneratedImage selectedImage, {
  required bool linkedSelection,
}) {
  if (linkedSelection) return state.detailSequenceFor(selectedImage);

  if (state.displayImages.any((image) => image.id == selectedImage.id)) {
    return state.displayImages;
  }
  if (state.currentImages.any((image) => image.id == selectedImage.id)) {
    return state.currentImages;
  }
  return state.detailSequenceFor(selectedImage);
}

typedef _StreamingCardFrame = ({
  int currentImage,
  int totalImages,
  double progress,
  int retryAttempt,
  int maxRetries,
  ImagePostprocessPhase? postprocessPhase,
  Uint8List? streamPreview,
  FocusedStreamPreviewPlacement? focusedPreviewPlacement,
});

/// 仅订阅单个生成槽位的流式预览与进度，避免流式帧重建外层画布与信息栏；
/// 当面板处于隐藏分支/隐藏页签时暂停订阅流式帧，切回可见后自动同步最新帧。
class _PreviewStreamingCard extends ConsumerWidget {
  const _PreviewStreamingCard({
    required this.presentationProvider,
    required this.slotIndex,
    required this.preparing,
    required this.imageWidth,
    required this.imageHeight,
  });

  final ProviderListenable<ImageGenerationState> presentationProvider;
  final int slotIndex;
  final bool preparing;
  final int imageWidth;
  final int imageHeight;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final isVisible =
        AppBranchVisibility.of(context) && TickerMode.valuesOf(context).enabled;
    if (!isVisible) {
      return const SizedBox.shrink();
    }

    final frame = ref.watch(
      presentationProvider.select<_StreamingCardFrame>((state) {
        StreamPreviewSlot? slot;
        if (!preparing) {
          final completedCount = state.currentImages.length;
          final visibleSlots = [
            for (final item in state.streamPreviewSlots)
              if (item.imageNumber > completedCount) item,
          ]..sort((a, b) => a.imageNumber.compareTo(b.imageNumber));
          if (slotIndex < visibleSlots.length) {
            slot = visibleSlots[slotIndex];
          }
        }
        return (
          currentImage: slot?.imageNumber ?? state.currentImage,
          totalImages: slot?.totalImages ?? state.totalImages,
          progress: slot?.progress ?? state.progress,
          retryAttempt: slot?.retryAttempt ?? state.retryAttempt,
          maxRetries: slot?.maxRetries ?? state.maxRetries,
          postprocessPhase: slot?.postprocessPhase,
          streamPreview: preparing
              ? null
              : slot?.previewBytes ?? state.streamPreview,
          focusedPreviewPlacement:
              slot?.focusedPreviewPlacement ?? state.focusedPreviewPlacement,
        );
      }),
    );

    return SelectableImageCard(
      isGenerating: true,
      currentImage: frame.currentImage,
      totalImages: frame.totalImages,
      retryAttempt: frame.retryAttempt,
      maxRetries: frame.maxRetries,
      progress: frame.progress,
      postprocessPhase: frame.postprocessPhase,
      streamPreview: frame.streamPreview,
      focusedPreviewPlacement: frame.focusedPreviewPlacement,
      imageWidth: imageWidth,
      imageHeight: imageHeight,
      enableSelection: false,
    );
  }
}
