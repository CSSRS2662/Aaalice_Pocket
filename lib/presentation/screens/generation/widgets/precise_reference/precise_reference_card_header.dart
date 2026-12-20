import 'dart:math' as math;

import 'package:flutter/material.dart';

import '../../../../../core/utils/localization_extension.dart';
import '../../../../widgets/common/image_card_action.dart';
import '../../../../widgets/common/image_card_inline_actions.dart';
import '../../../../widgets/common/one_line_field_width.dart';

class PreciseReferenceCardHeader extends StatelessWidget {
  const PreciseReferenceCardHeader({
    super.key,
    required this.index,
    required this.enabled,
    required this.grouped,
    required this.onEnabledChanged,
    required this.thumbnail,
    required this.actions,
  });

  final int index;
  final bool enabled;
  final bool grouped;
  final ValueChanged<bool> onEnabledChanged;
  final Widget thumbnail;
  final List<ImageCardAction> actions;

  @override
  Widget build(BuildContext context) => LayoutBuilder(
    builder: (context, constraints) {
      final width = constraints.maxWidth;
      final buttonWidth = width < 145 ? 32.0 : 36.0;
      final buttonHeight = grouped ? 26.0 : 28.0;
      const gap = 6.0;
      final height = buttonHeight * 2 + (grouped ? 0 : 8);
      final theme = Theme.of(context);
      final label = context.l10n.reference_enabled;
      final labelStyle = theme.textTheme.bodySmall?.copyWith(
        color: theme.colorScheme.onSurfaceVariant,
      );
      const switchWidth = 41.0;
      final labeledSwitchWidth =
          switchWidth +
          oneLineFieldWidth(
            context,
            samples: [label],
            style: labelStyle,
            horizontalPadding: 0,
          );
      final showLabel = width >= 44 + gap + labeledSwitchWidth;
      final controlsWidth = math.max(
        buttonWidth * 2 + 1,
        showLabel ? labeledSwitchWidth : switchWidth,
      );
      final thumbnailWidth = math
          .min(width * 0.43, width - gap - controlsWidth)
          .clamp(0.0, height * 1.12);
      final toggle = Tooltip(
        message: enabled
            ? context.l10n.reference_disable
            : context.l10n.reference_enable,
        child: SizedBox(
          width: switchWidth,
          height: buttonHeight,
          child: OverflowBox(
            minWidth: 60,
            maxWidth: 60,
            minHeight: 48,
            maxHeight: 48,
            child: Transform.scale(
              scale: 0.64,
              child: Switch(
                key: ValueKey('precise-reference-enabled-switch-$index'),
                value: enabled,
                onChanged: onEnabledChanged,
              ),
            ),
          ),
        ),
      );
      return Row(
        children: [
          SizedBox(width: thumbnailWidth, height: height, child: thumbnail),
          const SizedBox(width: gap),
          Expanded(
            child: Column(
              children: [
                Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    if (showLabel)
                      Flexible(
                        child: Text(
                          context.l10n.reference_enabled,
                          maxLines: 1,
                          style: labelStyle,
                        ),
                      ),
                    toggle,
                  ],
                ),
                ImageCardInlineActions(
                  actions: actions,
                  buttonSize: Size(buttonWidth, buttonHeight),
                  showDividers: true,
                ),
              ],
            ),
          ),
        ],
      );
    },
  );
}
