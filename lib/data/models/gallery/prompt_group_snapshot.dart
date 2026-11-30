import 'character_panel_snapshot.dart';

class PromptGroupSectionSnapshot {
  const PromptGroupSectionSnapshot({
    required this.id,
    required this.text,
    this.enabled = true,
    this.collapsed = false,
    this.fixedTagId,
    this.keepInMain = false,
    this.activation = const {},
  });

  final String id;
  final String text;
  final bool enabled;
  final bool collapsed;

  /// Set when the section shows a fixed tag; [text] is then the tag's
  /// content as last resolved, kept for when the tag is gone.
  final String? fixedTagId;

  /// For a fixed-tag section of a character: the main prompt keeps the tag
  /// too, instead of leaving it to the character.
  final bool keepInMain;
  final Map<String, List<int>> activation;

  Map<String, Object?> toJson() => {
    'id': id,
    'text': text,
    'enabled': enabled,
    'collapsed': collapsed,
    if (fixedTagId != null) 'fixedTagId': fixedTagId,
    if (keepInMain) 'keepInMain': true,
    if (activation.isNotEmpty) 'activation': activation,
  };

  static PromptGroupSectionSnapshot? fromJson(Object? raw) {
    if (raw is! Map) return null;
    final text = raw['text'];
    if (text is! String) return null;
    final rawId = raw['id'];
    final priorities = raw['activation'];
    return PromptGroupSectionSnapshot(
      id: rawId is String && rawId.trim().isNotEmpty ? rawId : '',
      text: text,
      enabled: raw['enabled'] is bool ? raw['enabled'] as bool : true,
      collapsed: raw['collapsed'] is bool ? raw['collapsed'] as bool : false,
      fixedTagId: switch (raw['fixedTagId']) {
        final String id when id.isNotEmpty => id,
        _ => null,
      },
      keepInMain: raw['keepInMain'] == true,
      activation: {
        if (priorities is Map)
          for (final MapEntry(:key, :value) in priorities.entries)
            if (key is String && value is List)
              key: value.whereType<int>().toList(),
      },
    );
  }
}

/// Launcher-only prompt editor state stored alongside NovelAI metadata.
///
/// NovelAI still receives the normal flattened prompt. This snapshot only lets
/// Aaalice Pocket reconstruct the user's untitled prompt partitions later,
/// and with [characters] the whole character panel. A snapshot may carry only
/// the characters; [hasPromptSections] tells.
class PromptGroupSnapshot {
  const PromptGroupSnapshot({
    required this.groupedMode,
    required this.positiveSections,
    required this.negativeSections,
    this.characters,
    this.sentPositivePrompt,
    this.sentNegativePrompt,
  });

  /// [main]'s sections, or none, with [characters] beside them.
  static PromptGroupSnapshot? withCharacters(
    PromptGroupSnapshot? main,
    CharacterPanelSnapshot? characters,
  ) {
    if (characters == null) return main;
    return PromptGroupSnapshot(
      groupedMode: main?.groupedMode ?? false,
      positiveSections: main?.positiveSections ?? const [],
      negativeSections: main?.negativeSections ?? const [],
      characters: characters,
      sentPositivePrompt: main?.sentPositivePrompt,
      sentNegativePrompt: main?.sentNegativePrompt,
    );
  }

  static const metadataKey = 'aaalice_prompt_groups';
  static const version = 1;

  final bool groupedMode;
  final List<PromptGroupSectionSnapshot> positiveSections;
  final List<PromptGroupSectionSnapshot> negativeSections;
  final CharacterPanelSnapshot? characters;
  final String? sentPositivePrompt;
  final String? sentNegativePrompt;

  PromptGroupSnapshot withSentPrompts(String positive, String negative) =>
      PromptGroupSnapshot(
        groupedMode: groupedMode,
        positiveSections: positiveSections,
        negativeSections: negativeSections,
        characters: characters,
        sentPositivePrompt: positive,
        sentNegativePrompt: negative,
      );

  bool get hasPromptSections =>
      positiveSections.isNotEmpty || negativeSections.isNotEmpty;

  String get positivePrompt => _joinEnabled(positiveSections);
  String get negativePrompt => _joinEnabled(negativeSections);

  Map<String, Object?> toJson() => {
    'version': version,
    'mode': groupedMode ? 'grouped' : 'single',
    'positivePrompt': positivePrompt,
    'negativePrompt': negativePrompt,
    'positiveSections': [
      for (final section in positiveSections) section.toJson(),
    ],
    'negativeSections': [
      for (final section in negativeSections) section.toJson(),
    ],
    if (characters case final characters?) 'characters': characters.toJson(),
    if (sentPositivePrompt case final prompt?) 'sentPositivePrompt': prompt,
    if (sentNegativePrompt case final prompt?) 'sentNegativePrompt': prompt,
  };

  static PromptGroupSnapshot? fromJson(Object? raw) {
    if (raw is! Map) return null;
    final positive = _readSections(raw['positiveSections']);
    final negative = _readSections(raw['negativeSections']);
    final characters = CharacterPanelSnapshot.fromJson(raw['characters']);
    if (positive.isEmpty && negative.isEmpty) {
      return characters == null
          ? null
          : PromptGroupSnapshot(
              groupedMode: false,
              positiveSections: const [],
              negativeSections: const [],
              characters: characters,
            );
    }
    return PromptGroupSnapshot(
      groupedMode: raw['mode'] == 'grouped',
      positiveSections: positive.isEmpty
          ? _fallbackSections(raw['positivePrompt'])
          : positive,
      negativeSections: negative.isEmpty
          ? _fallbackSections(raw['negativePrompt'])
          : negative,
      characters: characters,
      sentPositivePrompt: raw['sentPositivePrompt'] is String
          ? raw['sentPositivePrompt'] as String
          : null,
      sentNegativePrompt: raw['sentNegativePrompt'] is String
          ? raw['sentNegativePrompt'] as String
          : null,
    );
  }

  static List<PromptGroupSectionSnapshot> _readSections(Object? raw) {
    if (raw is! List) return const [];
    return raw
        .take(64)
        .map(PromptGroupSectionSnapshot.fromJson)
        .whereType<PromptGroupSectionSnapshot>()
        .toList(growable: false);
  }

  static List<PromptGroupSectionSnapshot> _fallbackSections(Object? prompt) {
    return [
      PromptGroupSectionSnapshot(id: '', text: prompt is String ? prompt : ''),
    ];
  }

  static String _joinEnabled(Iterable<PromptGroupSectionSnapshot> sections) {
    final parts = <String>[];
    for (final section in sections) {
      if (!section.enabled) continue;
      final normalized = section.text
          .trim()
          .replaceFirst(RegExp(r'^[,，\s]+'), '')
          .replaceFirst(RegExp(r'[,，\s]+$'), '');
      if (normalized.isNotEmpty) parts.add(normalized);
    }
    return parts.join(', ');
  }
}
