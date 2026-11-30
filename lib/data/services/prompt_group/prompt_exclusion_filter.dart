import '../../../core/utils/prompt_exclusion.dart';
import '../../models/gallery/prompt_group_snapshot.dart';
import 'character_section_store.dart';

String filterPromptExclusions(
  String prompt,
  List<PromptExclusionGroup> rules, {
  Iterable<PromptGroupSectionSnapshot> sections = const [],
}) {
  if (rules.isEmpty || prompt.isEmpty) return prompt;
  final matches =
      sections.isNotEmpty &&
      CharacterSectionStore.join([
            for (final section in sections)
              if (section.enabled) section.text,
          ]) ==
          CharacterSectionStore.join([prompt]);
  final inputs = [
    if (matches)
      for (final section in sections)
        (
          id: section.id,
          text: section.text,
          enabled: section.enabled,
          activation: section.activation,
        )
    else
      (
        id: '',
        text: prompt,
        enabled: true,
        activation: const <String, List<int>>{},
      ),
  ];
  final tracker = PromptExclusionTracker()..restore(inputs);
  final result = tracker.resolve(inputs, rules);
  if (result.conflicts.isEmpty) return prompt;
  return CharacterSectionStore.join([
    for (final input in inputs)
      if (input.enabled) result.filter(input.id, input.text),
  ]);
}

List<PromptGroupSectionSnapshot> exclusionSectionsFromJson(Object? value) => [
  if (value is List)
    for (final item in value) ?PromptGroupSectionSnapshot.fromJson(item),
];
