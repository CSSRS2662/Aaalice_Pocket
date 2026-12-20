import 'package:flutter/material.dart';

import '../../../../../core/utils/localization_extension.dart';
import '../../../../themes/core/layered_surface_style.dart';

class PreciseReferenceGrid extends StatelessWidget {
  const PreciseReferenceGrid({super.key, required this.cards});

  final List<Widget> cards;

  @override
  Widget build(BuildContext context) {
    const gap = 7.0;
    return LayoutBuilder(
      builder: (context, constraints) {
        final width = constraints.maxWidth;
        final minCardWidth = MediaQuery.textScalerOf(context).scale(120);
        final cardWidth = width >= 2 * minCardWidth + gap
            ? (width - gap) / 2
            : width;
        return Wrap(
          spacing: gap,
          runSpacing: gap,
          children: [
            for (final card in cards) SizedBox(width: cardWidth, child: card),
          ],
        );
      },
    );
  }
}

class PreciseReferenceGroupSection extends StatelessWidget {
  const PreciseReferenceGroupSection({
    super.key,
    required this.name,
    required this.enabledCount,
    required this.cards,
    required this.isExpanded,
    required this.onExpansionChanged,
    required this.onToggle,
    required this.onEdit,
  });

  final String name;
  final int enabledCount;
  final List<Widget> cards;
  final bool isExpanded;
  final ValueChanged<bool> onExpansionChanged;
  final ValueChanged<bool> onToggle;
  final VoidCallback onEdit;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final l10n = context.l10n;
    final hasCards = cards.isNotEmpty;
    final allEnabled = hasCards && enabledCount == cards.length;
    final partiallyEnabled = enabledCount > 0 && !allEnabled;
    final surface = sectionSurfaceColor(colors);
    final headerButtonStyle = IconButton.styleFrom(
      fixedSize: const Size(40, 36),
      minimumSize: const Size(40, 36),
      padding: EdgeInsets.zero,
      tapTargetSize: MaterialTapTargetSize.shrinkWrap,
    );

    return DecoratedBox(
      decoration: BoxDecoration(
        color: allEnabled
            ? Color.alphaBlend(colors.primary.withValues(alpha: 0.11), surface)
            : surface,
        borderRadius: BorderRadius.circular(16),
        border: Border.all(
          color: allEnabled
              ? colors.primary.withValues(alpha: 0.72)
              : colors.outlineVariant,
          width: 1,
        ),
      ),
      child: Padding(
        padding: isExpanded
            ? const EdgeInsets.fromLTRB(7, 0, 7, 7)
            : const EdgeInsets.symmetric(horizontal: 7, vertical: 4),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Row(
              children: [
                Expanded(
                  child: Row(
                    children: [
                      const SizedBox(width: 4),
                      Icon(
                        Icons.folder_outlined,
                        size: 18,
                        color: allEnabled
                            ? colors.primary
                            : colors.onSurfaceVariant,
                      ),
                      const SizedBox(width: 7),
                      Flexible(
                        child: Tooltip(
                          message: name,
                          child: Text(
                            name,
                            maxLines: 2,
                            overflow: TextOverflow.ellipsis,
                            style: theme.textTheme.titleSmall?.copyWith(
                              fontWeight: FontWeight.w600,
                            ),
                          ),
                        ),
                      ),
                      IconButton(
                        style: headerButtonStyle,
                        tooltip: l10n.preciseRef_editGroup,
                        onPressed: onEdit,
                        icon: const Icon(Icons.edit_outlined, size: 16),
                      ),
                    ],
                  ),
                ),
                Tooltip(
                  message: partiallyEnabled
                      ? l10n.preciseRef_groupPartiallyEnabled
                      : allEnabled
                      ? l10n.reference_disable
                      : l10n.reference_enable,
                  child: SizedBox(
                    width: 47,
                    height: 36,
                    child: OverflowBox(
                      minWidth: 60,
                      maxWidth: 60,
                      minHeight: 48,
                      maxHeight: 48,
                      child: Transform.scale(
                        scale: 0.76,
                        child: Switch(
                          key: const ValueKey('precise-reference-group-switch'),
                          value: allEnabled,
                          thumbIcon: partiallyEnabled
                              ? const WidgetStatePropertyAll(Icon(Icons.remove))
                              : null,
                          onChanged: hasCards ? onToggle : null,
                        ),
                      ),
                    ),
                  ),
                ),
                IconButton(
                  style: headerButtonStyle,
                  tooltip: isExpanded
                      ? l10n.common_collapse
                      : l10n.common_expand,
                  onPressed: () => onExpansionChanged(!isExpanded),
                  icon: Icon(
                    isExpanded ? Icons.expand_less : Icons.expand_more,
                    size: 20,
                  ),
                ),
              ],
            ),
            if (isExpanded)
              if (hasCards)
                PreciseReferenceGrid(cards: cards)
              else
                Padding(
                  padding: const EdgeInsets.fromLTRB(8, 4, 8, 8),
                  child: Text(
                    l10n.preciseRef_groupEmpty,
                    style: theme.textTheme.bodySmall,
                  ),
                ),
          ],
        ),
      ),
    );
  }
}
