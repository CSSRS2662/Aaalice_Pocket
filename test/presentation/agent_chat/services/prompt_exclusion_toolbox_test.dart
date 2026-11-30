import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:nai_launcher/core/agent/agent_types.dart';
import 'package:nai_launcher/core/agent/permissions/permissions.dart';
import 'package:nai_launcher/core/storage/local_storage_service.dart';
import 'package:nai_launcher/core/utils/prompt_exclusion.dart';
import 'package:nai_launcher/data/services/prompt_group/prompt_exclusion_filter.dart';
import 'package:nai_launcher/presentation/agent_chat/services/prompt_exclusion_toolbox.dart';
import 'package:nai_launcher/presentation/providers/prompt_exclusion_provider.dart';

import '../../../helpers/memory_local_storage.dart';

const _open = {
  'name': 'Open',
  'tags': ['open eyes', 'half-closed eyes', 'wide eyes'],
};
const _closed = {
  'name': 'Closed',
  'tags': ['closed eyes'],
};

void main() {
  late ProviderContainer container;
  late Map<String, AgentTool> tools;

  setUp(() {
    container = ProviderContainer(
      overrides: [
        localStorageServiceProvider.overrideWithValue(MemoryLocalStorage()),
      ],
    );
    addTearDown(container.dispose);
    final toolbox = Provider((ref) => PromptExclusionToolbox(ref).tools());
    tools = {for (final tool in container.read(toolbox)) tool.name: tool};
  });

  Future<AgentToolResult> create() =>
      tools['create_prompt_exclusion_group']!.execute('create', {
        'name': 'Eyes',
        'zones': [_open, _closed],
      });

  Future<Map<String, dynamic>> readGroup() async {
    final result = await tools['list_prompt_exclusion_groups']!.execute(
      'list',
      {},
    );
    return (result.details as Map)['groups'].single as Map<String, dynamic>;
  }

  Future<AgentToolResult> edit(
    Map<String, dynamic> current,
    Map<String, dynamic> changes,
  ) => tools['edit_prompt_exclusion_group']!.execute('edit', {
    'index': current['index'],
    'revision': current['revision'],
    ...changes,
  });

  test('Agent-created partitions use the same rules as generation', () async {
    expect((await create()).isError, isFalse);
    final current = await readGroup();
    expect(current['zones'], [_open, _closed]);
    final rules = container.read(promptExclusionProvider);
    expect(
      filterPromptExclusions('closed eyes, open eyes, wide eyes', rules),
      'open eyes, wide eyes',
    );
    expect(
      filterPromptExclusions('open eyes, half-closed eyes, closed eyes', rules),
      'closed eyes',
    );
    expect((await create()).isError, isTrue);
    final overlap = await tools['create_prompt_exclusion_group']!.execute(
      'overlap',
      {
        'name': 'Other',
        'zones': [
          {
            'name': '',
            'tags': ['CLOSED_EYES'],
          },
          {
            'name': '',
            'tags': ['smile'],
          },
        ],
      },
    );
    expect((overlap.details as Map)['code'], 'duplicate_tag');
    expect(container.read(promptExclusionProvider), hasLength(1));
  });

  test(
    'edits preserve omitted fields and reject stale or dropping edits',
    () async {
      await create();
      final original = await readGroup();
      final rename = await edit(original, {'name': 'Eye position'});
      expect(rename.isError, isFalse);
      final renamed = await readGroup();
      expect(renamed['zones'], [_open, _closed]);
      expect(renamed['revision'], isNot(original['revision']));

      final stale = await edit(original, {'name': 'A stale write'});
      expect((stale.details as Map)['code'], 'stale_group');
      final missing = await edit(renamed, {
        'zones': [_closed],
      });
      expect((missing.details as Map)['code'], 'tag_removal_not_allowed');
      expect(await readGroup(), renamed);

      const moved = [
        _closed,
        {
          'name': 'Compatible',
          'tags': ['open eyes', 'half-closed eyes'],
        },
        {
          'name': '',
          'tags': ['wide eyes'],
        },
      ];
      expect((await edit(renamed, {'zones': moved})).isError, isFalse);
      expect((await readGroup())['zones'], moved);
    },
  );

  test('a UI edit cannot overwrite another write to the same group', () async {
    await create();
    final notifier = container.read(promptExclusionProvider.notifier);
    final original = container.read(promptExclusionProvider).single;
    final results = await Future.wait([
      notifier.save(
        0,
        PromptExclusionGroup.fromZones('First', original.zones),
        expected: original,
      ),
      notifier.save(
        0,
        PromptExclusionGroup.fromZones('Second', original.zones),
        expected: original,
      ),
    ]);
    expect(results, [
      PromptExclusionSaveResult.saved,
      PromptExclusionSaveResult.stale,
    ]);
    expect(container.read(promptExclusionProvider).single.name, 'First');
  });

  test(
    'the registry gives exclusion writes the existing prompt permissions',
    () {
      final list = describeAgentToolPermission('list_prompt_exclusion_groups');
      final create = describeAgentToolPermission(
        'create_prompt_exclusion_group',
      );
      final edit = describeAgentToolPermission('edit_prompt_exclusion_group');
      expect(
        [list.domain, create.domain, edit.domain],
        [
          AgentPermissionDomain.prompt,
          AgentPermissionDomain.prompt,
          AgentPermissionDomain.prompt,
        ],
      );
      expect(list.operation, AgentPermissionOperation.read);
      expect(create.operation, AgentPermissionOperation.create);
      expect(edit.operation, AgentPermissionOperation.update);
      expect(edit.confirmsInFullAccess(const {}), isTrue);
    },
  );
}
