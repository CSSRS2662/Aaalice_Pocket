import 'package:flutter/material.dart';

import '../../../../core/autocomplete/prompt_token_parser.dart';
import '../../../../core/utils/localization_extension.dart';
import '../../../adaptive/adaptive_presenter.dart';
import '../../../widgets/prompt/tag_editor_session.dart';
import 'prompt_group_controller.dart';

String? takePromptGroupTag(PromptGroupSection section, String tag) {
  final session = TagEditorSession(section.controller);
  try {
    if (!session.structureComplete) return null;
    for (final leaf in session.leaves) {
      final span = leaf.span;
      if (span.disabled ||
          PromptTokenParser.contextTags(
                text: span.label,
                cursorPosition: span.label.length,
                max: 2,
              ).singleOrNull !=
              tag) {
        continue;
      }
      session.setSelection([leaf.id]);
      final fragment = session.copySelection();
      if (session.leaves.length == 1) {
        section.controller.clear();
      } else {
        session.deleteSelected();
      }
      return fragment;
    }
    return null;
  } finally {
    session.dispose();
  }
}

Future<void> movePromptGroupTags(
  BuildContext context, {
  required PromptGroupCollection groups,
  required String sourceId,
  required TagEditorSession session,
  required VoidCallback onChanged,
}) async {
  final destinationId = await AdaptivePresenter.showForm<String>(
    context: context,
    title: context.l10n.prompt_moveTagsToSection,
    builder: (context, scrollController) => ListView(
      controller: scrollController,
      shrinkWrap: true,
      children: [
        for (final (index, section) in groups.sections.indexed)
          if (section.id != sourceId && !section.isFixedTag)
            ListTile(
              key: ValueKey('prompt_tag_move_${section.id}'),
              leading: Icon(
                section.enabled
                    ? Icons.view_module_outlined
                    : Icons.pause_circle_outline,
              ),
              title: Text(context.l10n.prompt_groupLabel(index + 1)),
              subtitle: Text(
                section.controller.text.trim().isEmpty
                    ? context.l10n.prompt_groupEmptyHint
                    : section.controller.text,
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
              ),
              onTap: () => Navigator.of(context).pop(section.id),
            ),
      ],
    ),
  );
  if (!context.mounted || destinationId == null) return;
  final destination = groups.sectionById(destinationId);
  if (destination != null && session.moveSelectedTo(destination.controller)) {
    onChanged();
  }
}
