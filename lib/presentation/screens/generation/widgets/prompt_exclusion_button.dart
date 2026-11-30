import 'package:flutter/material.dart';
import 'package:flutter/semantics.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../../core/utils/localization_extension.dart';
import '../../../../core/utils/prompt_exclusion.dart';
import '../../../adaptive/adaptive_presenter.dart';
import '../../../providers/prompt_exclusion_provider.dart';
import '../../../widgets/prompt/prompt_exclusion_scope.dart';
import 'prompt_exclusion_group_form.dart';
import 'prompt_group_controller.dart';

class PromptExclusionButton extends ConsumerWidget {
  const PromptExclusionButton({
    super.key,
    required this.groups,
    required this.style,
    required this.iconSize,
  });

  final PromptGroupCollection groups;
  final ButtonStyle style;
  final double iconSize;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l10n = context.l10n;
    final theme = Theme.of(context);
    Future<void> showConflicts() => AdaptivePresenter.showForm<void>(
      context: context,
      title: l10n.promptExclusion_conflicts,
      builder: (context, scroll) => Consumer(
        builder: (context, ref, _) => ListenableBuilder(
          listenable: groups,
          builder: (context, _) {
            final conflicts = groups
                .exclusionResult(ref.watch(promptExclusionProvider))
                .conflicts;
            return ListView(
              controller: scroll,
              shrinkWrap: true,
              padding: const EdgeInsets.fromLTRB(16, 0, 16, 16),
              children: [
                if (conflicts.isEmpty)
                  ListTile(title: Text(l10n.promptExclusion_noConflicts)),
                for (final conflict in conflicts)
                  ListTile(
                    title: Text(
                      conflict.winningCopies
                          .map((tag) => _tagLabel(context, tag))
                          .join('\n'),
                      style: TextStyle(
                        color: promptExclusionColor(
                          theme.colorScheme,
                          PromptExclusionRole.winner,
                        ),
                      ),
                    ),
                    subtitle: Text(
                      [
                        l10n.promptExclusion_blocked,
                        for (final tag in conflict.blocked)
                          _tagLabel(context, tag),
                      ].join('\n'),
                    ),
                  ),
              ],
            );
          },
        ),
      ),
    );

    return Tooltip(
      message: l10n.promptExclusion_title,
      excludeFromSemantics: true,
      triggerMode: TooltipTriggerMode.manual,
      child: Semantics(
        label: l10n.promptExclusion_title,
        onLongPress: showConflicts,
        customSemanticsActions: {
          CustomSemanticsAction(label: l10n.promptExclusion_showConflicts):
              showConflicts,
        },
        child: IconButton(
          key: const ValueKey('generation_prompt_exclusions'),
          style: style,
          onPressed: () => _showGroups(context),
          onLongPress: showConflicts,
          icon: Icon(Icons.rule_rounded, size: iconSize),
        ),
      ),
    );
  }
}

String _tagLabel(BuildContext context, PromptExclusionTag tag) =>
    '${tag.span.label} · ${context.l10n.prompt_groupLabel(tag.index)}';

Future<void> _showGroups(BuildContext context) =>
    AdaptivePresenter.showForm<void>(
      context: context,
      title: context.l10n.promptExclusion_title,
      builder: (context, scroll) => Consumer(
        builder: (context, ref, _) {
          final groups = ref.watch(promptExclusionProvider);
          final l10n = context.l10n;
          final notifier = ref.read(promptExclusionProvider.notifier);
          return ListView(
            controller: scroll,
            shrinkWrap: true,
            padding: const EdgeInsets.fromLTRB(16, 0, 16, 16),
            children: [
              ListTile(
                leading: const Icon(Icons.add),
                title: Text(l10n.common_add),
                onTap: () => _showGroupEditor(context, notifier),
              ),
              if (groups.isEmpty)
                ListTile(title: Text(l10n.promptExclusion_noGroups)),
              for (final (index, group) in groups.indexed)
                ListTile(
                  title: Text(group.name),
                  subtitle: Text(
                    group.zones
                        .map((zone) => zone.tags.join(' + '))
                        .where((tags) => tags.isNotEmpty)
                        .join(', '),
                    maxLines: 2,
                  ),
                  onTap: () =>
                      _showGroupEditor(context, notifier, index, group),
                  trailing: IconButton(
                    tooltip: l10n.common_delete,
                    onPressed: () => notifier.remove(index, expected: group),
                    icon: const Icon(Icons.delete_outline),
                  ),
                ),
            ],
          );
        },
      ),
    );

Future<void> _showGroupEditor(
  BuildContext context,
  PromptExclusionNotifier notifier, [
  int? index,
  PromptExclusionGroup? group,
]) => AdaptivePresenter.showForm<void>(
  context: context,
  title: index == null ? context.l10n.common_add : context.l10n.common_edit,
  headerScrollsWithContent: true,
  builder: (context, scroll) => PromptExclusionGroupForm(
    scroll: scroll,
    group: group,
    save: (value) => notifier.save(index, value, expected: group),
  ),
);
