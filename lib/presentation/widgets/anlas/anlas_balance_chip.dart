import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:intl/intl.dart';

import '../../../core/utils/localization_extension.dart';
import '../../providers/cost_estimate_provider.dart';
import '../../providers/subscription_provider.dart';
import '../../providers/third_party_wallet_balance_provider.dart';
import 'anlas_icon.dart';

/// Anlas 余额显示芯片
///
/// 显示当前账户的 Anlas 余额，支持点击刷新
class AnlasBalanceChip extends ConsumerWidget {
  /// 紧凑模式（移动端使用）
  final bool compact;

  /// Sits on a surface that already has a background: only warning states
  /// keep their own tint.
  final bool embedded;

  /// Overrides the number's size and family (color and weight stay).
  final TextStyle? textStyle;

  const AnlasBalanceChip({
    super.key,
    this.compact = false,
    this.embedded = false,
    this.textStyle,
  });

  TextStyle _numberStyle(Color color) =>
      (textStyle ?? TextStyle(fontSize: compact ? 12 : 14)).copyWith(
        color: color,
        fontWeight: FontWeight.w600,
        fontFeatures: const [FontFeature.tabularFigures()],
      );

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final theme = Theme.of(context);
    if (ref.watch(thirdPartyWalletEndpointProvider) != null) {
      final balance = ref.watch(thirdPartyWalletBalanceProvider).asData?.value;
      return InkWell(
        onTap: () => ref.invalidate(thirdPartyWalletBalanceProvider),
        borderRadius: BorderRadius.circular(8),
        child: _ChipContainer(
          compact: compact,
          embedded: embedded,
          child: Text(
            balance ?? '-',
            style: _numberStyle(theme.colorScheme.onSurface),
          ),
        ),
      );
    }
    final subscriptionState = ref.watch(subscriptionNotifierProvider);
    final estimatedCost = ref.watch(estimatedCostProvider);

    return subscriptionState.map(
      initial: (_) => _buildPlaceholder(theme, compact),
      loading: (_) => _buildLoading(context, theme, compact),
      loaded: (state) => _buildLoaded(
        context,
        ref,
        theme,
        state.subscription.anlasBalance,
        estimatedCost,
        compact,
      ),
      error: (state) => _buildError(context, ref, theme, compact),
      unsupported: (_) => Tooltip(
        message: context.l10n.anlas_thirdPartyUnavailable,
        child: _buildPlaceholder(theme, compact),
      ),
    );
  }

  Widget _buildPlaceholder(ThemeData theme, bool compact) {
    return _ChipContainer(
      compact: compact,
      embedded: embedded,
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          _buildIcon(theme, null),
          const SizedBox(width: 4),
          Text('--', style: _numberStyle(theme.colorScheme.onSurfaceVariant)),
        ],
      ),
    );
  }

  Widget _buildLoading(BuildContext context, ThemeData theme, bool compact) {
    return _ChipContainer(
      compact: compact,
      embedded: embedded,
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          SizedBox(
            width: compact ? 12 : 16,
            height: compact ? 12 : 16,
            child: CircularProgressIndicator(
              value: MediaQuery.disableAnimationsOf(context) ? 0.75 : null,
              strokeWidth: 2,
              color: theme.colorScheme.primary,
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildLoaded(
    BuildContext context,
    WidgetRef ref,
    ThemeData theme,
    int balance,
    int estimatedCost,
    bool compact,
  ) {
    final isInsufficient = balance < estimatedCost;
    final formatter = NumberFormat('#,###');

    Color textColor;
    Color? backgroundColor;

    if (isInsufficient) {
      textColor = theme.colorScheme.error;
      backgroundColor = theme.colorScheme.errorContainer.withValues(alpha: 0.3);
    } else {
      textColor = theme.colorScheme.onSurfaceVariant;
      backgroundColor = null;
    }

    return InkWell(
      onTap: () {
        HapticFeedback.lightImpact();
        ref
            .read(subscriptionNotifierProvider.notifier)
            .refreshBalance(
              priority: SubscriptionRefreshPriority.userInitiated,
            );
      },
      borderRadius: BorderRadius.circular(8),
      child: _ChipContainer(
        compact: compact,
        embedded: embedded,
        backgroundColor: backgroundColor,
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            _buildIcon(theme, isInsufficient),
            const SizedBox(width: 4),
            Text(formatter.format(balance), style: _numberStyle(textColor)),
          ],
        ),
      ),
    );
  }

  Widget _buildError(
    BuildContext context,
    WidgetRef ref,
    ThemeData theme,
    bool compact,
  ) {
    return InkWell(
      onTap: () {
        HapticFeedback.lightImpact();
        ref.read(subscriptionNotifierProvider.notifier).fetchSubscription();
      },
      borderRadius: BorderRadius.circular(8),
      child: Tooltip(
        message: context.l10n.common_clickToRetry,
        child: _ChipContainer(
          compact: compact,
          backgroundColor: theme.colorScheme.errorContainer.withValues(
            alpha: 0.3,
          ),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(
                Icons.error_outline,
                size: compact ? 14 : 16,
                color: theme.colorScheme.error,
              ),
              const SizedBox(width: 4),
              Text('--', style: _numberStyle(theme.colorScheme.error)),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildIcon(ThemeData theme, bool? isWarning) {
    return AnlasIcon(
      size: compact ? 14 : 16,
      color: isWarning == true
          ? theme.colorScheme.error
          : theme.colorScheme.primary,
    );
  }
}

class _ChipContainer extends StatelessWidget {
  final Widget child;
  final bool compact;
  final bool embedded;
  final Color? backgroundColor;

  const _ChipContainer({
    required this.child,
    required this.compact,
    this.embedded = false,
    this.backgroundColor,
  });

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final vertical = compact ? 4.0 : 6.0;

    return Container(
      padding: EdgeInsets.symmetric(
        horizontal: compact ? 8 : 12,
        vertical: vertical,
      ),
      decoration: BoxDecoration(
        color:
            backgroundColor ??
            (embedded ? null : theme.colorScheme.surfaceContainerHigh),
        borderRadius: BorderRadius.circular(8),
      ),
      // Inside another surface the whole row height is the touch target.
      child: embedded
          ? ConstrainedBox(
              constraints: BoxConstraints(minHeight: 44 - vertical * 2),
              child: child,
            )
          : child,
    );
  }
}
