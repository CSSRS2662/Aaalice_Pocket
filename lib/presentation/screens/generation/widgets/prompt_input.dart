import '../mobile_workbench/character_panel/character_workspace.dart';
import '../../../providers/character_workspace_provider.dart';
import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../../core/constants/api_constants.dart';
import '../../../../core/storage/local_storage_service.dart';
import '../../../../core/utils/localization_extension.dart';
import '../../../providers/image_generation_provider.dart';
import '../../../providers/pending_prompt_provider.dart';
import '../../../providers/prompt_group_state_provider.dart';
import '../../../providers/prompt_maximize_provider.dart';
import '../../../providers/prompt_token_counter_provider.dart';
import '../../../providers/queue_execution_provider.dart';
import '../../../widgets/prompt/prompt_footer_style.dart';
import 'prompt_input_controller.dart';
import 'prompt_input_coordinator.dart';
import 'prompt_input_editor.dart';
import 'prompt_editor_mode_switch.dart';
import 'prompt_input_footer.dart';
import 'prompt_input_models.dart';
import 'prompt_input_toolbar.dart';
import 'prompt_type_switch.dart';

class PromptInputWidget extends ConsumerStatefulWidget {
  const PromptInputWidget({
    super.key,
    this.compact = false,
    this.onToggleMaximize,
    this.isMaximized = false,
    this.showMaximizeButton = true,
    this.autofocus = false,
    this.negativeModeNotifier,
    this.controller,
    this.autoGrow = false,
    this.active = true,
  });

  final bool compact;
  final VoidCallback? onToggleMaximize;
  final bool isMaximized;
  final bool showMaximizeButton;
  final bool autofocus;
  final ValueNotifier<bool>? negativeModeNotifier;
  final PromptInputController? controller;
  final bool autoGrow;
  final bool active;

  @override
  ConsumerState<PromptInputWidget> createState() => _PromptInputWidgetState();
}

class _PromptInputWidgetState extends ConsumerState<PromptInputWidget> {
  late final PromptInputController _controller;
  late final bool _ownsController;
  late final PromptInputCoordinator _coordinator;
  final _editorKey = GlobalKey(debugLabel: 'generation-prompt-editor');

  @override
  void initState() {
    super.initState();
    final params = ref.read(generationParamsNotifierProvider);
    _ownsController = widget.controller == null;
    _controller =
        widget.controller ??
        PromptInputController(
          prompt: params.prompt,
          negativePrompt: params.negativePrompt,
          negativeModeNotifier: widget.negativeModeNotifier,
          storage: ref.read(localStorageServiceProvider),
        );
    _controller.addListener(_onControllerChanged);
    _coordinator = PromptInputCoordinator(
      ref: ref,
      controller: _controller,
      context: () => context,
      mounted: () => mounted,
    );
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      // 构建期间不能修改 provider；首帧后再发布分区快照，生成只会在此之后触发。
      ref.read(currentPromptGroupSnapshotProvider.notifier).state =
          _controller.groupSnapshot;
      _restoreImportedGroups(ref.read(promptGroupRestoreRequestProvider));
      _coordinator.consumePendingPrompt();
      if (widget.autofocus) _controller.promptFocusNode.requestFocus();
      setState(() {});
    });
  }

  @override
  void didUpdateWidget(covariant PromptInputWidget oldWidget) {
    super.didUpdateWidget(oldWidget);
    assert(
      identical(oldWidget.controller, widget.controller),
      'PromptInputWidget.controller cannot change during the widget lifetime.',
    );
    if (_ownsController &&
        !identical(
          oldWidget.negativeModeNotifier,
          widget.negativeModeNotifier,
        )) {
      _controller.bindNegativeModeNotifier(widget.negativeModeNotifier);
    }
    if (oldWidget.active && !widget.active) {
      _controller.promptFocusNode.unfocus();
      _controller.negativeFocusNode.unfocus();
    }
    if (widget.active &&
        widget.autofocus &&
        (!oldWidget.active || !oldWidget.autofocus)) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted || !widget.active) return;
        final focusNode = _controller.isNegativeMode
            ? _controller.negativeFocusNode
            : _controller.promptFocusNode;
        focusNode.requestFocus();
      });
    }
  }

  @override
  void dispose() {
    _controller.removeListener(_onControllerChanged);
    if (_ownsController) _controller.dispose();
    super.dispose();
  }

  void _onControllerChanged() {
    ref.read(currentPromptGroupSnapshotProvider.notifier).state =
        _controller.groupSnapshot;
    if (mounted) setState(() {});
  }

  /// Applies [request] to the sides whose generation prompt it still matches
  /// and reports which sides it restored.
  ({bool positive, bool negative}) _restoreImportedGroups(
    PromptGroupRestoreRequest? request,
  ) {
    const none = (positive: false, negative: false);
    if (request == null) return none;
    final params = ref.read(generationParamsNotifierProvider);
    final restorePositive =
        request.restorePositive &&
        PromptGroupRestoreRequest.samePromptTags(
          params.prompt,
          request.expectedPositive ?? request.snapshot.positivePrompt,
        );
    final restoreNegative =
        request.restoreNegative &&
        PromptGroupRestoreRequest.samePromptTags(
          params.negativePrompt,
          request.expectedNegative ?? request.snapshot.negativePrompt,
        );
    if (!restorePositive && !restoreNegative) return none;
    _controller.restoreGroupSnapshot(
      request.snapshot,
      restorePositive: restorePositive,
      restoreNegative: restoreNegative,
    );
    // The imported text was rebuilt; keep the generation prompt identical to
    // the restored partitions so the next result records them again.
    final notifier = ref.read(generationParamsNotifierProvider.notifier);
    final positive = _controller.promptController.text;
    final negative = _controller.negativeController.text;
    if (restorePositive && params.prompt != positive) {
      notifier.updatePrompt(positive);
    }
    if (restoreNegative && params.negativePrompt != negative) {
      notifier.updateNegativePrompt(negative);
    }
    // Consumed: a later mount must not undo edits that keep the same tags.
    scheduleMicrotask(() {
      if (!mounted) return;
      final pending = ref.read(promptGroupRestoreRequestProvider.notifier);
      if (identical(pending.state, request)) pending.state = null;
    });
    return (positive: restorePositive, negative: restoreNegative);
  }

  @override
  Widget build(BuildContext context) {
    ref.listen(promptGroupRestoreRequestProvider, (previous, next) {
      _restoreImportedGroups(next);
    });
    ref.listen(
      generationParamsNotifierProvider.select(
        (params) =>
            (prompt: params.prompt, negativePrompt: params.negativePrompt),
      ),
      (previous, next) {
        var queueActive = false;
        try {
          final queue = ref.read(queueExecutionNotifierProvider);
          queueActive = queue.isRunning || queue.isReady;
        } catch (_) {
          // Some focused widget tests intentionally omit queue dependencies.
        }
        if (queueActive) return;
        // A writer that edits partitions (the agent) posts them before the
        // prompt; syncing first would merge every partition into one.
        final restored = _restoreImportedGroups(
          ref.read(promptGroupRestoreRequestProvider),
        );
        if (previous?.prompt != next.prompt && !restored.positive) {
          _controller.syncPrompt(next.prompt);
        }
        if (previous?.negativePrompt != next.negativePrompt &&
            !restored.negative) {
          _controller.syncNegativePrompt(next.negativePrompt);
        }
      },
    );
    ref.listen(hasPendingPromptProvider, (previous, next) {
      if (!next) return;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted) return;
        _coordinator.consumePendingPrompt();
        setState(() {});
      });
    });

    final highlight = ref.watch(highlightEmphasisSettingsProvider);
    final numericEmphasis = ImageModels.isV4Model(
      ref.watch(
        generationParamsNotifierProvider.select((params) => params.model),
      ),
    );
    _controller.configureHighlighting(
      enabled: highlight,
      numericEmphasisEnabled: numericEmphasis,
    );
    final viewData = PromptInputViewData(
      autoGrow: widget.autoGrow,
      isMaximized: widget.isMaximized,
      showMaximizeButton: widget.showMaximizeButton,
      numericEmphasisEnabled: numericEmphasis,
    );
    final commands = PromptInputCommands(
      setNegativeMode: _controller.setNegativeMode,
      setEditorMode: _controller.setEditorMode,
      updatePrompt: _coordinator.updatePrompt,
      updateNegativePrompt: _coordinator.updateNegativePrompt,
      importComfyuiPrompt: _coordinator.importComfyuiPrompt,
      clearPrompt: _coordinator.clearPrompt,
      clearNegativePrompt: _coordinator.clearNegativePrompt,
      generateRandomPrompt: _coordinator.generateRandomPrompt,
      openAssistantSettings: _coordinator.openAssistantSettings,
      toggleCharacterWorkspace: _coordinator.toggleCharacterWorkspace,
      toggleMaximize:
          widget.onToggleMaximize ??
          () => ref.read(promptMaximizeNotifierProvider.notifier).toggle(),
    );

    if (widget.compact) {
      return _CompactPromptInput(
        editorKey: _editorKey,
        controller: _controller,
        commands: commands,
        viewData: viewData,
      );
    }
    return _FullPromptInput(
      editorKey: _editorKey,
      controller: _controller,
      commands: commands,
      viewData: viewData,
    );
  }
}

class _FullPromptInput extends ConsumerWidget {
  const _FullPromptInput({
    required this.editorKey,
    required this.controller,
    required this.commands,
    required this.viewData,
  });

  final GlobalKey editorKey;
  final PromptInputController controller;
  final PromptInputCommands commands;
  final PromptInputViewData viewData;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final negative = controller.isNegativeMode;
    final editor = PromptInputEditor(
      key: editorKey,
      controller: controller,
      commands: commands,
      viewData: viewData,
    );
    PromptInputFooter buildFooter({
      bool includeBottomActions = false,
      bool showTransparentBackground = true,
      bool showEditorModeButton = true,
      bool showClearButton = true,
      bool clearAllInsteadOfRandom = false,
    }) => PromptInputFooter(
      target: negative
          ? PromptTokenCountTarget.negative
          : PromptTokenCountTarget.positive,
      topPadding: 6,
      showTransparentBackground: showTransparentBackground,
      leading: includeBottomActions
          ? PromptInputBottomActions(
              controller: controller,
              commands: commands,
              showEditorModeButton: showEditorModeButton,
              showClearButton: showClearButton,
              clearAllInsteadOfRandom: clearAllInsteadOfRandom,
            )
          : null,
    );
    return LayoutBuilder(
      builder: (context, constraints) {
        if (viewData.isMaximized && constraints.maxWidth < 600) {
          // The character button swaps the main prompt for the characters
          // until it is tapped again; their footer tools do not apply.
          final characterMode = ref.watch(characterWorkspaceActiveProvider);
          return PromptInputToolbar(
            controller: controller,
            commands: commands,
            viewData: viewData,
            mobileFullscreen: true,
            mobileEditor: characterMode
                ? ListenableBuilder(
                    listenable: controller,
                    builder: (context, _) =>
                        CharacterWorkspace(negative: controller.isNegativeMode),
                  )
                : editor,
            mobileFooter: characterMode
                ? const SizedBox.shrink()
                : buildFooter(
                    includeBottomActions: true,
                    showTransparentBackground: false,
                    showEditorModeButton: false,
                    showClearButton: false,
                    clearAllInsteadOfRandom: true,
                  ),
          );
        }
        return Column(
          mainAxisSize: viewData.autoGrow ? MainAxisSize.min : MainAxisSize.max,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            SizedBox(
              width: constraints.maxWidth,
              child: PromptInputToolbar(
                controller: controller,
                commands: commands,
                viewData: viewData,
              ),
            ),
            const SizedBox(height: 8),
            Flexible(
              fit: viewData.autoGrow ? FlexFit.loose : FlexFit.tight,
              child: editor,
            ),
            buildFooter(includeBottomActions: true),
          ],
        );
      },
    );
  }
}

class _CompactPromptModeSwitch extends StatelessWidget {
  const _CompactPromptModeSwitch({
    required this.negative,
    required this.positiveCount,
    required this.negativeCount,
    required this.onChanged,
  });

  final bool negative;
  final int positiveCount;
  final int negativeCount;
  final ValueChanged<bool> onChanged;

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    Widget button({
      required Key key,
      required String label,
      required int count,
      required bool value,
      required Color selectedColor,
    }) {
      final selected = negative == value;
      return Expanded(
        child: TextButton(
          key: key,
          onPressed: () => onChanged(value),
          style: TextButton.styleFrom(
            minimumSize: const Size(48, 48),
            foregroundColor: selected ? selectedColor : colors.onSurfaceVariant,
            backgroundColor: selected
                ? selectedColor.withValues(alpha: 0.14)
                : Colors.transparent,
            shape: RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(10),
            ),
          ),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              Flexible(
                child: Text(
                  label,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                ),
              ),
              const SizedBox(width: 5),
              PromptTagCountBadge(
                count: count,
                selected: selected,
                color: selectedColor,
                compact: true,
              ),
            ],
          ),
        ),
      );
    }

    return ColoredBox(
      color: colors.surfaceContainerHigh.withValues(alpha: 0.7),
      child: Row(
        children: [
          button(
            key: const ValueKey('generation_prompt_compact_positive_mode'),
            label: context.l10n.prompt_positive,
            count: positiveCount,
            value: false,
            selectedColor: colors.primary,
          ),
          const SizedBox(width: 6),
          button(
            key: const ValueKey('generation_prompt_compact_negative_mode'),
            label: context.l10n.prompt_negative,
            count: negativeCount,
            value: true,
            selectedColor: colors.error,
          ),
        ],
      ),
    );
  }
}

class _CompactPromptInput extends ConsumerWidget {
  const _CompactPromptInput({
    required this.editorKey,
    required this.controller,
    required this.commands,
    required this.viewData,
  });

  final GlobalKey editorKey;
  final PromptInputController controller;
  final PromptInputCommands commands;
  final PromptInputViewData viewData;

  @override
  Widget build(BuildContext context, WidgetRef ref) => LayoutBuilder(
    builder: (context, constraints) {
      final negative = controller.isNegativeMode;

      final showModeSwitch = constraints.maxHeight >= 180;
      final minimumEditorHeight =
          MediaQuery.textScalerOf(context).scale(16) * 1.5 + 24;
      final footerHeight = PromptFooterStyle.height(
        context,
      ).clamp(kMinInteractiveDimension, double.infinity);
      final minimumHeight = minimumEditorHeight + footerHeight + 4;
      return SingleChildScrollView(
        key: const ValueKey('generation_prompt_compact_scroll'),
        primary: false,
        child: SizedBox(
          height: constraints.maxHeight.clamp(minimumHeight, double.infinity),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              if (showModeSwitch) ...[
                Row(
                  children: [
                    Expanded(
                      child: PromptEditorModeControls(
                        controller: controller,
                        commands: commands,
                      ),
                    ),
                    const SizedBox(width: 6),
                    Expanded(
                      child: ListenableBuilder(
                        listenable: Listenable.merge([
                          controller.promptController,
                          controller.negativeController,
                        ]),
                        builder: (context, _) => _CompactPromptModeSwitch(
                          negative: negative,
                          positiveCount: controller.promptCount,
                          negativeCount: controller.negativePromptCount,
                          onChanged: commands.setNegativeMode,
                        ),
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 6),
              ],
              Expanded(
                child: PromptInputEditor(
                  key: editorKey,
                  controller: controller,
                  commands: commands,
                  viewData: viewData,
                  compact: true,
                ),
              ),

              PromptInputFooter(
                target: negative
                    ? PromptTokenCountTarget.negative
                    : PromptTokenCountTarget.positive,
                topPadding: 4,
                leading: Row(
                  key: const ValueKey('generation_prompt_compact_actions'),
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    if (viewData.showMaximizeButton)
                      IconButton(
                        icon: const Icon(Icons.fullscreen),
                        tooltip: context.l10n.tooltip_fullscreenEdit,
                        onPressed: commands.toggleMaximize,
                      ),
                    if ((negative
                            ? controller.negativeController
                            : controller.promptController)
                        .text
                        .isNotEmpty)
                      IconButton(
                        icon: const Icon(Icons.clear, size: 20),
                        tooltip: context.l10n.common_clear,
                        onPressed: negative
                            ? commands.clearNegativePrompt
                            : commands.clearPrompt,
                      ),
                  ],
                ),
              ),
            ],
          ),
        ),
      );
    },
  );
}
