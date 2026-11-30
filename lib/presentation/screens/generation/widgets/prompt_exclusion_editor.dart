import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../../core/utils/prompt_exclusion.dart';
import '../../../../data/services/prompt_group/character_section_store.dart';
import '../../../providers/prompt_exclusion_provider.dart';
import '../../../widgets/prompt/prompt_exclusion_scope.dart';
import 'prompt_group_controller.dart';

class PromptExclusionEditor extends ConsumerWidget {
  const PromptExclusionEditor({
    super.key,
    required this.groups,
    this.sectionId,
    this.wholePrompt,
    this.onPrioritized,
    required this.child,
  });

  final PromptGroupCollection groups;
  final String? sectionId;
  final TextEditingController? wholePrompt;
  final VoidCallback? onPrioritized;
  final Widget child;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final rules = ref.watch(promptExclusionProvider);
    return ListenableBuilder(
      listenable: groups,
      child: child,
      builder: (context, child) {
        final result = groups.exclusionResult(rules);
        final offsets = <String, int>{};
        if (sectionId case final id?) {
          offsets[id] = 0;
        } else if (wholePrompt case final controller?) {
          final sections = groups.sections;
          if (sections.length == 1 &&
              sections.single.controller.text == controller.text) {
            offsets[sections.single.id] = 0;
          } else {
            var start = controller.text.indexOf(groups.effectiveText);
            if (start >= 0) {
              for (final section in sections.where(
                (section) => section.enabled,
              )) {
                final raw = section.controller.text;
                final text = CharacterSectionStore.join([raw]);
                if (text.isEmpty) continue;
                offsets[section.id] = start - raw.indexOf(text);
                start += text.length + 2;
              }
            }
          }
        }
        final byOffset =
            <
              int,
              (PromptExclusionTag, PromptExclusionConflict, PromptExclusionRole)
            >{};
        for (final conflict in result.conflicts) {
          for (final tag in [...conflict.winningCopies, ...conflict.blocked]) {
            final offset = offsets[tag.section];
            if (offset == null) continue;
            byOffset[tag.span.start + offset] = (
              tag,
              conflict,
              result.roleAt(tag.section, tag.span.start)!,
            );
          }
        }
        return PromptExclusionScope(
          resolve: (offset) {
            final match = byOffset[offset];
            return match == null ? null : (match.$2, match.$3);
          },
          prioritize: (offset) {
            final tag = byOffset[offset]?.$1;
            if (tag != null) {
              groups.prioritizeTag(tag.section, tag.span.start);
              onPrioritized?.call();
            }
          },
          highlights: [
            for (final MapEntry(:key, :value) in byOffset.entries)
              (
                TextRange(
                  start: key + value.$1.span.editStart - value.$1.span.start,
                  end: key + value.$1.span.editEnd - value.$1.span.start,
                ),
                value.$3,
              ),
          ],
          child: child!,
        );
      },
    );
  }
}
