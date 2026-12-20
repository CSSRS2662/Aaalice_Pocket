import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import '../../../../themes/theme_extension.dart';
import 'generation_active_label.dart';

import 'package:nai_launcher/core/utils/localization_extension.dart';
import 'package:nai_launcher/presentation/providers/generation/image_generation_selectors.dart';
import 'package:nai_launcher/presentation/providers/third_party_wallet_balance_provider.dart';
import 'package:nai_launcher/presentation/widgets/common/themed_button.dart';
import 'package:nai_launcher/presentation/widgets/common/anlas_cost_badge.dart';

/// 集成价格徽章的生成按钮
class GenerateButtonWithCost extends ConsumerWidget {
  final bool isGenerating;
  final bool showCancel;
  final GenerationButtonViewData batchStatus;
  final int cooldownRemainingSeconds;
  final VoidCallback onGenerate;
  final VoidCallback onCancel;
  final VoidCallback onSkipCurrent;
  final bool showCost;
  final bool requiresLogin;
  final bool compact;

  /// 按钮高度（紧凑布局可压低）
  final double height;

  const GenerateButtonWithCost({
    super.key,
    required this.isGenerating,
    required this.showCancel,
    required this.batchStatus,
    this.cooldownRemainingSeconds = 0,
    required this.onGenerate,
    required this.onCancel,
    required this.onSkipCurrent,
    this.showCost = true,
    this.requiresLogin = false,
    this.compact = false,
    this.height = 48,
  });

  bool get _canSkipCurrentBatch =>
      showCancel &&
      batchStatus.currentImage > 0 &&
      batchStatus.totalImages > batchStatus.currentImage;

  /// 已提交但还没开跑，此时按钮必须立刻反馈，否则点击会被静默吞掉。
  bool get _isPreparing => batchStatus.isPreparing;

  bool get _showCancelAction => showCancel || _isPreparing;

  String _progressText() =>
      '${batchStatus.currentImage}/${batchStatus.totalImages}';

  String _generateLabelText(BuildContext context) {
    if (requiresLogin && !isGenerating) {
      return context.l10n.auth_login;
    }
    if (isGenerating) {
      return batchStatus.totalImages > 1
          ? _progressText()
          : context.l10n.generation_generating;
    }
    if (cooldownRemainingSeconds > 0) {
      return context.l10n.generation_cooldownRemaining(
        cooldownRemainingSeconds,
      );
    }
    return context.l10n.generation_generate;
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final usesThirdParty = ref.watch(thirdPartyWalletEndpointProvider) != null;
    final primaryButton = _buildPrimaryButton(
      context,
      showCost: showCost && !usesThirdParty,
    );

    final skipButton = ThemedButton(
      onPressed: onSkipCurrent,
      icon: const Icon(Icons.skip_next),
      label: Text(
        '${context.l10n.generation_skipCurrentBatch} ${_progressText()}',
        textAlign: TextAlign.center,
      ),
      style: ThemedButtonStyle.outlined,
    );
    final largeText = MediaQuery.textScalerOf(context).scale(14) > 18.2;

    return ConstrainedBox(
      constraints: BoxConstraints(minHeight: height),
      child: !_canSkipCurrentBatch
          ? primaryButton
          : largeText
          ? LayoutBuilder(
              builder: (context, constraints) => Column(
                mainAxisSize: MainAxisSize.min,
                // 控制栏先测量自然宽度，再分配最终宽度；测量时不能横向拉伸。
                crossAxisAlignment: constraints.hasBoundedWidth
                    ? CrossAxisAlignment.stretch
                    : CrossAxisAlignment.center,
                children: [
                  skipButton,
                  const SizedBox(height: 8),
                  primaryButton,
                ],
              ),
            )
          : Row(
              mainAxisSize: MainAxisSize.min,
              children: [skipButton, const SizedBox(width: 8), primaryButton],
            ),
    );
  }

  Widget _buildPrimaryButton(BuildContext context, {required bool showCost}) {
    final theme = Theme.of(context);
    final cancelTheme = theme.copyWith(
      colorScheme: theme.colorScheme.copyWith(
        primary: theme.colorScheme.errorContainer,
        onPrimary: theme.colorScheme.onErrorContainer,
        primaryContainer: theme.colorScheme.error,
        onPrimaryContainer: theme.colorScheme.onError,
      ),
    );
    // Krita 占用时启动器自身没有可取消的任务，保持禁用等待。
    final isLoading = isGenerating && !_showCancelAction;

    final buttonTheme = _showCancelAction ? cancelTheme : theme;
    final effectiveTheme = compact
        ? buttonTheme.copyWith(
            filledButtonTheme: FilledButtonThemeData(
              style:
                  buttonTheme.filledButtonTheme.style?.copyWith(
                    padding: const WidgetStatePropertyAll(
                      EdgeInsets.symmetric(horizontal: 8),
                    ),
                  ) ??
                  const ButtonStyle(
                    padding: WidgetStatePropertyAll(
                      EdgeInsets.symmetric(horizontal: 8),
                    ),
                  ),
            ),
          )
        : buttonTheme;

    return AnimatedTheme(
      data: effectiveTheme,
      duration: MediaQuery.disableAnimationsOf(context)
          ? Duration.zero
          : theme.appTheme.normalDuration,
      curve: Curves.easeOut,
      child: ThemedButton(
        onPressed: _showCancelAction
            ? onCancel
            : requiresLogin
            ? onGenerate
            : isGenerating || cooldownRemainingSeconds > 0
            ? null
            : onGenerate,
        isLoading: false,
        label: _GenerationButtonLabels(
          active: _showCancelAction,
          alignment: Alignment.center,
          children: [
            Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Icon(
                  isLoading
                      ? Icons.hourglass_top_rounded
                      : requiresLogin
                      ? Icons.login_rounded
                      : cooldownRemainingSeconds > 0
                      ? Icons.hourglass_bottom_outlined
                      : Icons.auto_awesome,
                ),
                const SizedBox(width: 8),
                Text(
                  showCancel
                      ? context.l10n.generation_generate
                      : _generateLabelText(context),
                ),
                if (showCost && !requiresLogin)
                  AnlasCostBadge(isGenerating: isLoading),
              ],
            ),
            const GenerationActiveLabel(),
          ],
        ),
        style: ThemedButtonStyle.filled,
      ),
    );
  }
}

class _GenerationButtonLabels extends StatelessWidget {
  const _GenerationButtonLabels({
    required this.active,
    required this.children,
    this.alignment = Alignment.center,
  });

  final bool active;
  final List<Widget> children;
  final AlignmentGeometry alignment;

  @override
  Widget build(BuildContext context) {
    final motion = Theme.of(context).appTheme;
    return Stack(
      alignment: alignment,
      children: [
        // 用生成标签保留按钮尺寸，进度变化不挤动两侧控件。
        IndexedStack(
          index: 1,
          children: [children[0], const SizedBox.shrink()],
        ),
        Positioned.fill(
          child: AnimatedSwitcher(
            duration: MediaQuery.disableAnimationsOf(context)
                ? Duration.zero
                : motion.normalDuration,
            switchInCurve: motion.standardCurve,
            switchOutCurve: motion.standardCurve,
            child: KeyedSubtree(
              key: ValueKey(active),
              child: children[active ? 1 : 0],
            ),
          ),
        ),
      ],
    );
  }
}
