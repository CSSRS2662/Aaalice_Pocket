import 'package:flutter/material.dart';

import '../../../core/utils/localization_extension.dart';
import '../../../core/utils/prompt_exclusion.dart';
import 'prompt_exclusion_scope.dart';
import 'tag_editor_scope.dart';

ContextMenuButtonItem? promptTextSelectionEnabledAction(
  BuildContext context,
  EditableTextState editable,
) {
  if (editable.widget.readOnly) return null;
  final session = TagEditorScope.maybeOf(editable.context);
  final tags = session?.textSelectionTags;
  if (session == null || tags == null || tags.isEmpty) return null;
  final enable = tags.every((tag) => tag.span.disabled);
  return ContextMenuButtonItem(
    label: enable ? context.l10n.tagMode_enable : context.l10n.tagMode_disable,
    onPressed: () {
      editable.hideToolbar();
      session.setTextSelectionEnabled(enable);
    },
  );
}

List<ContextMenuButtonItem> promptTextExclusionActions(
  BuildContext context,
  EditableTextState editable,
) {
  if (editable.widget.readOnly) return const [];
  final span = TagEditorScope.maybeOf(
    editable.context,
  )?.textSelectionTags.singleOrNull?.span;
  final scope = PromptExclusionScope.of(editable.context);
  if (span == null || scope == null) return const [];
  final current = scope.resolve(span.start);
  if (current == null) return const [];
  final (conflict, role) = current;
  final l10n = context.l10n;
  return [
    ContextMenuButtonItem(
      label: l10n.promptExclusion_showConflicts,
      onPressed: () {
        editable.hideToolbar();
        showPromptExclusionConflict(editable.context, conflict, role);
      },
    ),
    if (role == PromptExclusionRole.blocked)
      ContextMenuButtonItem(
        label: l10n.promptExclusion_prioritize,
        onPressed: () {
          editable.hideToolbar();
          scope.prioritize(span.start);
        },
      ),
  ];
}
