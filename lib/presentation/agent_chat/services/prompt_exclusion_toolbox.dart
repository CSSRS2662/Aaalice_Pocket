import 'dart:convert';

import 'package:crypto/crypto.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/agent/agent_types.dart';
import '../../../core/utils/prompt_exclusion.dart';
import '../../providers/prompt_exclusion_provider.dart';
import '../models/agent_approval_change.dart';
import 'defined_agent_tool.dart';
import 'toolbox_json.dart';

class PromptExclusionToolbox {
  PromptExclusionToolbox(this._ref);

  final Ref _ref;

  static final _zonesSchema = {
    'type': 'array',
    'description':
        'Tags in a partition can coexist. Different partitions '
        'are mutually exclusive. Pass the full list when editing.',
    'items': toolboxObject(
      properties: {
        'name': {
          'type': 'string',
          'description':
              'Use an empty name for an unnamed single-tag partition.',
        },
        'tags': {
          'type': 'array',
          'items': {'type': 'string', 'minLength': 1},
        },
      },
      required: ['name', 'tags'],
    ),
  };

  List<AgentTool> tools() => [_list(), _create(), _edit()];

  DefinedAgentTool _list() => DefinedAgentTool(
    name: 'list_prompt_exclusion_groups',
    label: 'List Tag Exclusion Groups',
    description:
        'Read the current tag exclusion groups and their partitions. '
        'Call this before creating or editing a group.',
    parameters: toolboxObject(),
    executeFn: (_, _) async => agentToolJsonResult({
      'groups': [
        for (final (index, group) in _ref.read(promptExclusionProvider).indexed)
          _groupJson(index, group),
      ],
    }),
  );

  DefinedAgentTool _create() => DefinedAgentTool(
    name: 'create_prompt_exclusion_group',
    label: 'Create Tag Exclusion Group',
    description:
        'Create a persistent tag exclusion group with at least two '
        'nonempty partitions. Each tag can belong to only one partition across '
        'all groups. Activated tags in the latest or manually prioritized '
        'partition stay enabled together; the other partitions are blocked.',
    parameters: toolboxObject(
      properties: {
        'name': {'type': 'string', 'minLength': 1},
        'zones': _zonesSchema,
      },
      required: ['name', 'zones'],
    ),
    executeFn: (_, params) async {
      final name = (params['name'] as String).trim();
      final zones = _readZones(params['zones'] as List);
      if (name.isEmpty ||
          zones.where((zone) => zone.tags.isNotEmpty).length < 2) {
        return agentToolError(
          'invalid_group',
          'Provide a name and at least two nonempty partitions.',
        );
      }
      final groups = _ref.read(promptExclusionProvider);
      if (groups.any(
        (group) => group.name.trim().toLowerCase() == name.toLowerCase(),
      )) {
        return agentToolError(
          'existing_group',
          'A group with that name already exists. Read it before editing.',
        );
      }
      return _save(PromptExclusionGroup.fromZones(name, zones));
    },
  );

  DefinedAgentTool _edit() => DefinedAgentTool(
    name: 'edit_prompt_exclusion_group',
    label: 'Edit Tag Exclusion Group',
    description:
        'Edit a group using its index and revision from '
        'list_prompt_exclusion_groups. Include every partition when changing '
        'zones. Unmentioned fields stay as they are. Removing tags from the '
        'group requires allow_tag_removal.',
    parameters: toolboxObject(
      properties: {
        'index': {'type': 'integer', 'minimum': 0},
        'revision': {'type': 'string', 'minLength': 1},
        'name': {'type': 'string', 'minLength': 1},
        'zones': _zonesSchema,
        'allow_tag_removal': {
          'type': 'boolean',
          'description':
              'Set only if the user asked to remove specific '
              'tags from the exclusion group entirely.',
        },
      },
      required: ['index', 'revision'],
    ),
    previewChanges: (params) async {
      final current = _target(params);
      if (current == null) return [];
      final rawZones = params['zones'] as List?;
      return AgentApprovalChange.between({
        'name': (current.name, (params['name'] as String?)?.trim()),
        'exclusion_zones': (
          _zonesText(current.zones),
          rawZones == null ? null : _zonesText(_readZones(rawZones)),
        ),
      });
    },
    executeFn: (_, params) async {
      final current = _target(params);
      if (current == null) return _staleGroup();
      final name = (params['name'] as String?)?.trim() ?? current.name;
      if (name.isEmpty) {
        return agentToolError('invalid_group', 'Provide a group name.');
      }
      final rawZones = params['zones'] as List?;
      final zones = rawZones == null ? current.zones : _readZones(rawZones);
      final next = PromptExclusionGroup.fromZones(name, zones);
      final keys = next.tags.map(exclusionTagKey).toSet();
      final removed = current.tags
          .where((tag) => !keys.contains(exclusionTagKey(tag)))
          .toList();
      if (removed.isNotEmpty && params['allow_tag_removal'] != true) {
        return agentToolError(
          'tag_removal_not_allowed',
          'These tags would leave the group: ${removed.join(', ')}. '
              'Keep them in a partition unless the user asked to remove them.',
        );
      }
      return _save(next, index: params['index'] as int, expected: current);
    },
  );

  PromptExclusionGroup? _target(Map<String, dynamic> params) {
    final groups = _ref.read(promptExclusionProvider);
    final index = params['index'] as int;
    if (index < 0 || index >= groups.length) return null;
    final group = groups[index];
    return _revision(group) == params['revision'] ? group : null;
  }

  Future<AgentToolResult> _save(
    PromptExclusionGroup group, {
    int? index,
    PromptExclusionGroup? expected,
  }) async {
    final result = await _ref
        .read(promptExclusionProvider.notifier)
        .save(index, group, expected: expected);
    return switch (result) {
      PromptExclusionSaveResult.saved => agentToolJsonResult({
        'ok': true,
        'group': _groupJson(
          _ref.read(promptExclusionProvider).indexOf(group),
          group,
        ),
      }),
      PromptExclusionSaveResult.duplicateTag => agentToolError(
        'duplicate_tag',
        'A blank or repeated tag was supplied, or a tag already belongs to '
            'another group. Read the groups and resolve the overlap before retrying.',
      ),
      PromptExclusionSaveResult.stale => _staleGroup(),
    };
  }

  static AgentToolResult _staleGroup() => agentToolError(
    'stale_group',
    'The group changed. Call list_prompt_exclusion_groups and review it again.',
  );

  static List<PromptExclusionZone> _readZones(List<dynamic> zones) => [
    for (final zone in zones.cast<Map>())
      PromptExclusionZone(
        (zone['name'] as String).trim(),
        (zone['tags'] as List).cast<String>().map((tag) => tag.trim()).toList(),
      ),
  ];

  static String _zonesText(List<PromptExclusionZone> zones) => [
    for (final zone in zones)
      '${zone.name.isEmpty ? '' : '${zone.name}: '}${zone.tags.join(', ')}',
  ].join('\n');

  static String _revision(PromptExclusionGroup group) =>
      sha256.convert(utf8.encode(jsonEncode(group.toJson()))).toString();

  static Map<String, Object> _groupJson(
    int index,
    PromptExclusionGroup group,
  ) => {'index': index, 'revision': _revision(group), ...group.toJson()};
}
