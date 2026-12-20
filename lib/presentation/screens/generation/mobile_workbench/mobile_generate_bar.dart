import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../../core/utils/localization_extension.dart';
import '../../../agent_chat/widgets/agent_chat_entry_button.dart';
import '../../../providers/generation/image_generation_selectors.dart';
import '../../../providers/image_generation_provider.dart';
import '../../../providers/replication_queue_provider.dart';
import '../../../providers/third_party_wallet_balance_provider.dart';
import '../../../router/shell_panels_overlay.dart';
import '../../../themes/theme_extension.dart';
import '../../../widgets/common/anlas_cost_badge.dart';
import '../../../widgets/common/themed_button.dart';
import '../mobile_generation_view_data.dart';
import '../widgets/generation_controls/generation_active_label.dart';
import '../widgets/generation_controls/random_mode_toggle.dart';

/// 生成页底栏：抽卡开关、加入队列、智能体、队列与生成按钮（V5 体力与 Anlas
/// 余额在顶栏）。
///
/// 各页签共用同一个生成入口；进度直接填充在生成按钮内部。
class MobileGenerateBar extends StatelessWidget {
  const MobileGenerateBar({
    super.key,
    required this.data,
    required this.onGenerate,
    required this.onCancel,
    required this.onSkipCurrent,
    required this.onAddToQueue,
    required this.onOpenAgent,
  });

  final MobileGenerationViewData data;
  final VoidCallback onGenerate;
  final VoidCallback onCancel;
  final VoidCallback onSkipCurrent;
  final VoidCallback onAddToQueue;
  final VoidCallback onOpenAgent;

  static final ButtonStyle _toolStyle = IconButton.styleFrom(
    minimumSize: const Size.square(44),
    padding: EdgeInsets.zero,
    tapTargetSize: MaterialTapTargetSize.shrinkWrap,
    visualDensity: VisualDensity.standard,
  );

  bool get _canSkipCurrentBatch =>
      data.isLauncherGenerating &&
      data.batchStatus.currentImage > 0 &&
      data.batchStatus.totalImages > data.batchStatus.currentImage;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final primary = MobileGenerateActionButton(
      isGenerating: data.isGenerating,
      showCancel: data.isLauncherGenerating,
      isPreparing: data.batchStatus.isPreparing,
      cooldownRemainingSeconds: data.cooldownRemainingSeconds,
      showCost: !data.isUpscaleMode,
      requiresLogin: data.requiresLogin,
      onGenerate: onGenerate,
      onCancel: onCancel,
    );
    final main = LayoutBuilder(
      builder: (context, constraints) {
        final canSkip = _canSkipCurrentBatch;
        final largeText = MediaQuery.textScalerOf(context).scale(1) > 1.3;
        final stacked = canSkip && (largeText || constraints.maxWidth < 300);
        return Flex(
          direction: stacked ? Axis.vertical : Axis.horizontal,
          mainAxisSize: stacked ? MainAxisSize.min : MainAxisSize.max,
          crossAxisAlignment: stacked
              ? CrossAxisAlignment.stretch
              : CrossAxisAlignment.center,
          children: [
            if (canSkip) ...[
              Flexible(
                flex: stacked ? 0 : 1,
                fit: FlexFit.tight,
                child: ThemedButton(
                  key: const ValueKey('generation-mobile-skip-current'),
                  onPressed: onSkipCurrent,
                  icon: const Icon(Icons.skip_next),
                  label: Text(
                    '${context.l10n.generation_skipCurrentBatch} '
                    '${data.batchStatus.currentImage}/${data.batchStatus.totalImages}',
                    textAlign: TextAlign.center,
                  ),
                  style: ThemedButtonStyle.outlined,
                ),
              ),
              const SizedBox.square(dimension: 8),
            ],
            Flexible(
              key: const ValueKey('generation-mobile-primary-slot'),
              flex: stacked ? 0 : 1,
              fit: FlexFit.tight,
              child: primary,
            ),
          ],
        );
      },
    );

    return SafeArea(
      top: false,
      child: ColoredBox(
        key: const ValueKey('generation-mobile-bottom-bar'),
        color: theme.colorScheme.surface,
        child: Padding(
          padding: const EdgeInsets.fromLTRB(12, 8, 12, 10),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Row(
                key: const ValueKey('generation-mobile-action-row'),
                children: [
                  if (data.showRandomTools)
                    SizedBox.square(
                      dimension: 44,
                      child: Center(
                        child: RandomModeToggle(
                          enabled: data.randomModeEnabled,
                          compact: true,
                          tapGeneratesPrompt: true,
                        ),
                      ),
                    ),
                  IconButton(
                    key: const ValueKey('generation-add-current-to-queue'),
                    style: _toolStyle,
                    onPressed: onAddToQueue,
                    icon: const Icon(Icons.playlist_add_rounded),
                    tooltip: context.l10n.queue_addCurrentTask,
                  ),
                  AgentChatEntryButton(onPressed: onOpenAgent),
                  const _QueueButton(),
                  const SizedBox(width: 6),
                  Expanded(child: RepaintBoundary(child: main)),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// 生成主按钮：空闲时为强调色，生成中转为中性底并在内部填充进度。
class MobileGenerateActionButton extends ConsumerWidget {
  const MobileGenerateActionButton({
    super.key,
    required this.isGenerating,
    required this.showCancel,
    required this.isPreparing,
    required this.cooldownRemainingSeconds,
    required this.showCost,
    required this.requiresLogin,
    required this.onGenerate,
    required this.onCancel,
  });

  final bool isGenerating;

  /// 启动器自身的生成可以取消；Krita 占用时只能等待。
  final bool showCancel;

  /// 已提交但尚未开跑，按钮必须立刻给出反馈。
  final bool isPreparing;
  final int cooldownRemainingSeconds;
  final bool showCost;
  final bool requiresLogin;
  final VoidCallback onGenerate;
  final VoidCallback onCancel;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final usesThirdParty = ref.watch(thirdPartyWalletEndpointProvider) != null;
    final appTheme = theme.appTheme;
    final cancelMode = showCancel || isPreparing;
    final waiting = isGenerating && !cancelMode;
    final progressComplete = ref.watch(
      imageGenerationNotifierProvider.select((state) => state.progress >= 1),
    );
    final showProgress = cancelMode && !progressComplete;
    final useNeutralColors = showProgress || waiting;
    final coolingDown = !cancelMode && cooldownRemainingSeconds > 0;
    final enabled =
        cancelMode || requiresLogin || (!isGenerating && !coolingDown);
    final foreground = useNeutralColors ? colors.onSurface : colors.onPrimary;
    final radius = BorderRadius.circular(appTheme.controlRadius + 4);
    final reduceMotion = MediaQuery.disableAnimationsOf(context);
    final duration = reduceMotion ? Duration.zero : appTheme.normalDuration;
    Color backgroundColor(Color color) =>
        enabled ? color : color.withValues(alpha: 0.5);
    final background = TweenAnimationBuilder<double>(
      tween: Tween(end: useNeutralColors ? 1.0 : 0.0),
      duration: reduceMotion ? Duration.zero : appTheme.fastDuration,
      curve: appTheme.standardCurve,
      builder: (context, coverage, _) => Stack(
        fit: StackFit.expand,
        children: [
          FractionallySizedBox(
            alignment: Alignment.centerLeft,
            widthFactor: 1 - coverage,
            child: ColoredBox(color: backgroundColor(colors.primary)),
          ),
          FractionallySizedBox(
            alignment: Alignment.centerRight,
            widthFactor: coverage,
            child: ColoredBox(
              color: backgroundColor(colors.surfaceContainerHighest),
            ),
          ),
        ],
      ),
    );

    final Widget content;
    if (cancelMode) {
      content = IconTheme.merge(
        data: IconThemeData(color: foreground),
        child: const GenerationActiveLabel(showLoadingIndicator: true),
      );
    } else if (waiting) {
      content = IconTheme.merge(
        data: IconThemeData(color: foreground),
        child: const Icon(Icons.hourglass_top_rounded, size: 20),
      );
    } else {
      content = Row(
        mainAxisAlignment: MainAxisAlignment.center,
        children: [
          Icon(
            requiresLogin
                ? Icons.login_rounded
                : coolingDown
                ? Icons.hourglass_bottom_outlined
                : Icons.auto_awesome,
            size: 20,
            color: foreground,
          ),
          const SizedBox(width: 8),
          Flexible(
            child: Text(
              requiresLogin
                  ? context.l10n.auth_login
                  : coolingDown
                  ? context.l10n.generation_cooldownRemaining(
                      cooldownRemainingSeconds,
                    )
                  : context.l10n.generation_generate,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: theme.textTheme.titleMedium?.copyWith(color: foreground),
            ),
          ),
          if (showCost && !requiresLogin && !coolingDown && !usesThirdParty)
            const AnlasCostBadge(isGenerating: false),
        ],
      );
    }

    return Semantics(
      button: true,
      enabled: enabled,
      child: ConstrainedBox(
        key: const ValueKey('generation-mobile-generate'),
        constraints: const BoxConstraints(minHeight: 52),
        child: Stack(
          fit: StackFit.passthrough,
          children: [
            Positioned.fill(
              child: ClipRRect(borderRadius: radius, child: background),
            ),
            Material(
              type: MaterialType.transparency,
              child: InkWell(
                onTap: enabled ? (cancelMode ? onCancel : onGenerate) : null,
                borderRadius: radius,
                child: Stack(
                  alignment: Alignment.center,
                  children: [
                    Positioned.fill(
                      child: AnimatedOpacity(
                        opacity: showProgress ? 1 : 0,
                        duration: duration,
                        curve: appTheme.standardCurve,
                        child: ClipRRect(
                          borderRadius: radius,
                          child: _ProgressFill(color: colors.primary),
                        ),
                      ),
                    ),
                    Padding(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 16,
                        vertical: 10,
                      ),
                      child: AnimatedDefaultTextStyle(
                        duration: duration,
                        curve: appTheme.standardCurve,
                        style: theme.textTheme.titleMedium!.copyWith(
                          color: foreground,
                        ),
                        child: AnimatedSwitcher(
                          duration: duration,
                          reverseDuration: Duration.zero,
                          switchInCurve: appTheme.standardCurve,
                          child: KeyedSubtree(
                            key: ValueKey(
                              cancelMode
                                  ? 'active'
                                  : waiting
                                  ? 'waiting'
                                  : 'idle',
                            ),
                            child: content,
                          ),
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// 进度填充单独订阅进度字段，避免逐帧重建整个底栏。
class _ProgressFill extends ConsumerWidget {
  const _ProgressFill({required this.color});

  final Color color;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final motion = Theme.of(context).appTheme;
    final progress = ref.watch(
      imageGenerationNotifierProvider.select(selectGenerationProgress),
    );
    return Align(
      alignment: AlignmentDirectional.centerStart,
      child: TweenAnimationBuilder<double>(
        tween: Tween(begin: 0, end: progress.clamp(0.0, 1.0)),
        duration: MediaQuery.disableAnimationsOf(context)
            ? Duration.zero
            : motion.fastDuration,
        curve: motion.standardCurve,
        builder: (context, width, child) => FractionallySizedBox(
          key: const ValueKey('generation-mobile-progress-fill'),
          widthFactor: width,
          heightFactor: 1,
          child: child,
        ),
        child: ColoredBox(color: color.withValues(alpha: 0.24)),
      ),
    );
  }
}

/// 打开任务队列面板，角标显示排队数。
class _QueueButton extends ConsumerWidget {
  const _QueueButton();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final count = ref.watch(
      replicationQueueNotifierProvider.select((state) => state.count),
    );
    return IconButton(
      key: const ValueKey('generation-mobile-queue-action'),
      style: MobileGenerateBar._toolStyle,
      tooltip: context.l10n.mobileWorkbench_queue,
      onPressed: () =>
          ref.read(shellPanelProvider.notifier).state = ShellPanel.queue,
      icon: Badge(
        isLabelVisible: count > 0,
        label: Text(count > 99 ? '99+' : '$count'),
        child: const Icon(Icons.format_list_bulleted_rounded),
      ),
    );
  }
}
