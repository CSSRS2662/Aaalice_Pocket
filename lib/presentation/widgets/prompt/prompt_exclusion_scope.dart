import 'package:flutter/material.dart';

import '../../../core/utils/prompt_exclusion.dart';
import '../../../core/utils/localization_extension.dart';

Color? promptExclusionColor(ColorScheme colors, PromptExclusionRole? role) =>
    switch (role) {
      PromptExclusionRole.winner =>
        colors.brightness == Brightness.dark
            ? const Color(0xFF84D691)
            : const Color(0xFF23743B),
      PromptExclusionRole.blocked => colors.error,
      null => null,
    };

Color? promptExclusionBorder(
  ColorScheme colors,
  Set<PromptExclusionRole> roles,
) => switch (roles.length) {
  0 => null,
  1 => promptExclusionColor(colors, roles.single),
  _ =>
    colors.brightness == Brightness.dark
        ? const Color(0xFFF6C453)
        : const Color(0xFF966A00),
};

class PromptExclusionScope extends InheritedWidget {
  const PromptExclusionScope({
    super.key,
    required this.resolve,
    required this.prioritize,
    required this.highlights,
    required super.child,
  });

  final (PromptExclusionConflict, PromptExclusionRole)? Function(int) resolve;
  final ValueChanged<int> prioritize;
  final List<(TextRange, PromptExclusionRole)> highlights;

  static PromptExclusionScope? of(BuildContext context) =>
      context.dependOnInheritedWidgetOfExactType<PromptExclusionScope>();

  @override
  bool updateShouldNotify(PromptExclusionScope oldWidget) =>
      highlights.isNotEmpty || oldWidget.highlights.isNotEmpty;
}

Future<void> showPromptExclusionConflict(
  BuildContext context,
  PromptExclusionConflict conflict,
  PromptExclusionRole role,
) {
  final l10n = context.l10n;
  final tags = role == PromptExclusionRole.blocked
      ? conflict.winningCopies
      : conflict.blocked;
  return showDialog<void>(
    context: context,
    builder: (context) => AlertDialog(
      scrollable: true,
      title: Text(
        role == PromptExclusionRole.blocked
            ? l10n.promptExclusion_blockedBy
            : l10n.promptExclusion_blocks,
      ),
      content: Text(
        [
          for (final tag in tags)
            '${tag.span.label} · ${l10n.prompt_groupLabel(tag.index)}',
        ].join('\n'),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(context).pop(),
          child: Text(l10n.common_close),
        ),
      ],
    ),
  );
}
