import 'nai_prompt_parser.dart';
import 'prompt_edit_document.dart';

final _tagSpacing = RegExp(r'[_\s]+');
final _sdWeight = RegExp(r'^\((.+):\s*-?\d+(?:\.\d+)?\)$');

String exclusionTagKey(String text) {
  var label = text.trim();
  while (true) {
    final inner =
        _sdWeight.firstMatch(label)?.group(1)?.trim() ??
        NaiPromptParser.stripWeightSyntax(label);
    if (inner == label) break;
    label = inner;
  }
  return label.toLowerCase().replaceAll(_tagSpacing, ' ').trim();
}

class PromptExclusionZone {
  const PromptExclusionZone(this.name, this.tags);

  final String name;
  final List<String> tags;

  Map<String, Object> toJson() => {'name': name, 'tags': tags};
}

class PromptExclusionGroup {
  const PromptExclusionGroup(this.name, List<String> tags)
    : _legacyTags = tags,
      _zones = null;

  PromptExclusionGroup.fromZones(this.name, Iterable<PromptExclusionZone> zones)
    : _legacyTags = const [],
      _zones = List.unmodifiable([
        for (final zone in zones)
          PromptExclusionZone(zone.name, List.unmodifiable(zone.tags)),
      ]);

  final String name;
  final List<String> _legacyTags;
  final List<PromptExclusionZone>? _zones;

  List<PromptExclusionZone> get zones =>
      _zones ??
      [
        for (final tag in _legacyTags) PromptExclusionZone('', [tag]),
      ];

  List<String> get tags =>
      _zones == null ? _legacyTags : [for (final zone in _zones) ...zone.tags];

  Map<String, Object> toJson() => {
    'name': name,
    'zones': zones.map((zone) => zone.toJson()).toList(),
  };

  static List<PromptExclusionGroup> read(Object? json) {
    if (json is! List) return const [];
    final claimed = <String>{};
    List<String> readTags(Object? value) => [
      if (value is List)
        for (final tag in value.whereType<String>())
          if (exclusionTagKey(tag) case final key
              when key.isNotEmpty && claimed.add(key))
            tag,
    ];

    return [
      for (final item in json)
        if (item is Map && item['name'] is String)
          if (item['zones'] case final List rawZones)
            PromptExclusionGroup.fromZones(item['name'] as String, [
              for (final raw in rawZones)
                if (raw is Map && raw['tags'] is List)
                  PromptExclusionZone(
                    raw['name'] is String ? raw['name'] as String : '',
                    readTags(raw['tags']),
                  ),
            ])
          else if (item['tags'] is List)
            PromptExclusionGroup(
              item['name'] as String,
              readTags(item['tags']),
            ),
    ];
  }
}

typedef PromptExclusionSection = ({
  String id,
  String text,
  bool enabled,
  Map<String, List<int>> activation,
});

typedef _TagId = ({String section, String key, int ordinal});

class PromptExclusionTag {
  const PromptExclusionTag(this.section, this.index, this.span, this.key);

  final String section;
  final int index;
  final PromptEditSpan span;
  final String key;
}

typedef PromptExclusionConflict = ({
  PromptExclusionTag winner,
  List<PromptExclusionTag> winningCopies,
  List<PromptExclusionTag> blocked,
});

enum PromptExclusionRole { winner, blocked }

class PromptExclusionResult {
  PromptExclusionResult._(this.conflicts) {
    for (final conflict in conflicts) {
      for (final tag in conflict.winningCopies) {
        _register(tag, conflict, PromptExclusionRole.winner);
      }
      for (final tag in conflict.blocked) {
        _register(tag, conflict, PromptExclusionRole.blocked);
      }
    }
  }

  final List<PromptExclusionConflict> conflicts;
  final _bySection =
      <String, Map<int, (PromptExclusionConflict, PromptExclusionRole)>>{};

  void _register(
    PromptExclusionTag tag,
    PromptExclusionConflict conflict,
    PromptExclusionRole role,
  ) {
    (_bySection[tag.section] ??= {})[tag.span.start] = (conflict, role);
  }

  PromptExclusionRole? roleAt(String section, int offset) =>
      _bySection[section]?[offset]?.$2;

  PromptExclusionConflict? conflictAt(String section, int offset) =>
      _bySection[section]?[offset]?.$1;

  Set<PromptExclusionRole> rolesIn(String section) => {
    if (_bySection[section] case final entries?)
      for (final (_, role) in entries.values) role,
  };

  String filter(String section, String text) {
    if (!rolesIn(section).contains(PromptExclusionRole.blocked)) return text;
    String? keep(PromptEditSpan span) {
      if (roleAt(section, span.start) == PromptExclusionRole.blocked) {
        return null;
      }
      if (span.children.isEmpty) return span.raw;
      final children = span.children.map(keep).toList();
      if (children.indexed.every(
        (entry) => entry.$2 == span.children[entry.$1].raw,
      )) {
        return span.raw;
      }
      final text = children.whereType<String>().join(', ');
      return text.isEmpty ? null : '${span.prefix}$text${span.suffix}';
    }

    return PromptEditDocument.parse(
      text,
    ).map(keep).whereType<String>().join(', ');
  }
}

/// Tracks effective activations for one prompt side, including moves between
/// enabled sections. Rules only affect resolution.
class PromptExclusionTracker {
  final _priorities = <_TagId, int>{};
  Set<String> _enabled = {};
  int _clock = 0;

  void restore(Iterable<PromptExclusionSection> sections) {
    _priorities.clear();
    _enabled = {
      for (final section in sections)
        if (section.enabled) section.id,
    };
    _clock = 0;
    for (final section in sections.where((section) => section.enabled)) {
      for (final MapEntry(:key, :value) in section.activation.entries) {
        for (final (ordinal, priority) in value.indexed) {
          _priorities[(section: section.id, key: key, ordinal: ordinal)] =
              priority;
          if (priority > _clock) _clock = priority;
        }
      }
    }
    sync(sections);
  }

  void sync(Iterable<PromptExclusionSection> sections) {
    final nextEnabled = {
      for (final section in sections)
        if (section.enabled) section.id,
    };
    final tags = _locations(sections);
    final displaced = <String, List<int>>{};
    for (final MapEntry(:key, :value) in _priorities.entries) {
      if (nextEnabled.contains(key.section) && !tags.containsKey(key)) {
        (displaced[key.key] ??= []).add(value);
      }
    }
    final next = <_TagId, int>{};
    for (final tag in tags.keys) {
      final moved = displaced[tag.key];
      next[tag] =
          _priorities[tag] ??
          (_enabled.contains(tag.section) && moved != null && moved.isNotEmpty
              ? moved.removeAt(0)
              : ++_clock);
    }
    _priorities
      ..clear()
      ..addAll(next);
    _enabled = nextEnabled;
  }

  Map<String, List<int>> activationFor(String section) {
    final values = <String, List<int>>{};
    for (final MapEntry(:key, :value) in _priorities.entries) {
      if (key.section == section) (values[key.key] ??= []).add(value);
    }
    return values;
  }

  void prioritize(
    Iterable<PromptExclusionSection> sections,
    String section,
    int offset,
  ) {
    for (final MapEntry(:key, :value) in _locations(sections).entries) {
      if (key.section == section && value.span.start == offset) {
        _priorities[key] = ++_clock;
        return;
      }
    }
  }

  PromptExclusionResult resolve(
    Iterable<PromptExclusionSection> sections,
    List<PromptExclusionGroup> rules,
  ) {
    if (rules.isEmpty) return PromptExclusionResult._(const []);
    final locations = _locations(sections);
    final zoneByTag = {
      for (final (index, rule) in rules.indexed)
        for (final (zone, partition) in rule.zones.indexed)
          for (final tag in partition.tags)
            exclusionTagKey(tag): (group: index, zone: zone),
    };
    final members = <(int, bool), List<_TagId>>{};
    for (final id in locations.keys) {
      final inlineNegative = id.key.startsWith('\u0000');
      final zone = zoneByTag[locations[id]!.key];
      if (zone != null) (members[(zone.group, inlineNegative)] ??= []).add(id);
    }
    final conflicts = <PromptExclusionConflict>[];
    for (final ids in members.values) {
      final winner = ids.reduce(
        (a, b) => (_priorities[a] ?? 0) > (_priorities[b] ?? 0) ? a : b,
      );
      final winningZone = zoneByTag[locations[winner]!.key];
      bool inWinningZone(_TagId id) =>
          zoneByTag[locations[id]!.key] == winningZone;
      final blocked = [
        for (final id in ids)
          if (!inWinningZone(id)) locations[id]!,
      ];
      if (blocked.isEmpty) continue;
      conflicts.add((
        winner: locations[winner]!,
        winningCopies: [
          for (final id in ids)
            if (inWinningZone(id)) locations[id]!,
        ],
        blocked: blocked,
      ));
    }
    return PromptExclusionResult._(conflicts);
  }

  static Map<_TagId, PromptExclusionTag> _locations(
    Iterable<PromptExclusionSection> sections,
  ) {
    final result = <_TagId, PromptExclusionTag>{};
    for (final (index, section) in sections.indexed) {
      if (!section.enabled) continue;
      final counts = <String, int>{};
      void visit(PromptEditSpan span, bool negative) {
        if (span.disabled || !span.complete) return;
        if (span.children.isNotEmpty) {
          final innerNegative = negative || span.prefix == 'negative(';
          for (final child in span.children) {
            visit(child, innerNegative);
          }
          return;
        }
        final normalized = exclusionTagKey(span.label);
        if (normalized.isEmpty) return;
        final key = negative ? '\u0000$normalized' : normalized;
        final ordinal = counts.update(
          key,
          (value) => value + 1,
          ifAbsent: () => 0,
        );
        result[(section: section.id, key: key, ordinal: ordinal)] =
            PromptExclusionTag(section.id, index + 1, span, normalized);
      }

      for (final span in PromptEditDocument.parse(section.text)) {
        visit(span, false);
      }
    }
    return result;
  }
}
