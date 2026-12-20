import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/utils/localization_extension.dart';
import '../../../data/models/fixed_tag/fixed_tag_entry.dart';
import '../../../data/models/fixed_tag/fixed_tag_prompt_type.dart';
import '../../providers/fixed_tags_provider.dart';
import 'fixed_tag_chip.dart';

class FixedTagRecentSliver extends ConsumerWidget {
  const FixedTagRecentSliver({
    super.key,
    this.promptType,
    required this.onShowDetails,
  });

  final FixedTagPromptType? promptType;
  final ValueChanged<FixedTagEntry> onShowDetails;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final state = ref.watch(fixedTagsNotifierProvider);
    final entries = state.recentlyEnabledEntries(promptType).toList();
    if (entries.isEmpty) return const SliverToBoxAdapter();
    final styleRanks = state.styleRanks;

    final counts = <String, int>{};
    for (final link in state.links) {
      counts.update(
        link.positiveEntryId,
        (count) => count + 1,
        ifAbsent: () => 1,
      );
      counts.update(
        link.negativeEntryId,
        (count) => count + 1,
        ifAbsent: () => 1,
      );
    }
    return SliverPadding(
      padding: const EdgeInsets.fromLTRB(
        FixedTagChip.gridPadding,
        6,
        FixedTagChip.gridPadding,
        12,
      ),
      sliver: SliverMainAxisGroup(
        slivers: [
          SliverToBoxAdapter(
            child: Padding(
              padding: const EdgeInsets.only(bottom: 6),
              child: Text(
                context.l10n.fixedTags_recentlyEnabled,
                style: Theme.of(context).textTheme.titleSmall,
              ),
            ),
          ),
          SliverLayoutBuilder(
            builder: (context, constraints) => SliverGrid.builder(
              gridDelegate: FixedTagChip.gridDelegateFor(
                context,
                constraints.crossAxisExtent,
              ),
              itemCount: entries.length,
              itemBuilder: (context, index) {
                final entry = entries[index];
                return FixedTagChip(
                  key: ValueKey(entry.id),
                  entry: entry,
                  recent: true,
                  styleRank: styleRanks[entry.id],
                  linkCount: counts[entry.id] ?? 0,
                  onToggle: () => ref
                      .read(fixedTagsNotifierProvider.notifier)
                      .toggleEnabled(entry.id),
                  onShowDetails: () => onShowDetails(entry),
                );
              },
            ),
          ),
        ],
      ),
    );
  }
}
