import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:nai_launcher/core/constants/storage_keys.dart';
import 'package:nai_launcher/core/storage/local_storage_service.dart';
import 'package:nai_launcher/core/utils/prompt_exclusion.dart';
import 'package:nai_launcher/data/models/gallery/prompt_group_snapshot.dart';
import 'package:nai_launcher/data/services/prompt_group/prompt_exclusion_filter.dart';
import 'package:nai_launcher/l10n/app_localizations.dart';
import 'package:nai_launcher/presentation/providers/prompt_exclusion_provider.dart';
import 'package:nai_launcher/presentation/screens/generation/widgets/prompt_exclusion_button.dart';
import 'package:nai_launcher/presentation/screens/generation/widgets/prompt_exclusion_group_form.dart';
import 'package:nai_launcher/presentation/screens/generation/widgets/prompt_group_controller.dart';
import 'package:nai_launcher/presentation/screens/generation/widgets/prompt_group_grid.dart';
import 'package:nai_launcher/presentation/widgets/prompt/prompt_exclusion_scope.dart';

import '../../../../helpers/memory_local_storage.dart';

const _pose = PromptExclusionGroup('Pose', ['sitting', 'standing']);
const _mouth = PromptExclusionGroup('Mouth', ['open mouth', 'closed mouth']);
const _rules = [_pose, _mouth];
final _eyes = PromptExclusionGroup.fromZones('Eyes', const [
  PromptExclusionZone('Open', ['open eyes', 'half-closed eyes', 'wide eyes']),
  PromptExclusionZone('Closed', ['closed eyes']),
]);

PromptGroupCollection _groups({bool secondEnabled = false}) =>
    PromptGroupCollection.fromJson([
      {'id': 'a', 'text': 'sitting, {OPEN_mouth}'},
      {
        'id': 'b',
        'text': '1.3::standing::, closed mouth',
        'enabled': secondEnabled,
      },
    ], fallbackText: '');

const _exclusionButton = ValueKey('generation_prompt_exclusions');

Widget _exclusionApp(
  ProviderContainer container,
  PromptGroupCollection groups, {
  double textScale = 1,
}) => UncontrolledProviderScope(
  container: container,
  child: MaterialApp(
    localizationsDelegates: AppLocalizations.localizationsDelegates,
    supportedLocales: AppLocalizations.supportedLocales,
    builder: (context, child) => MediaQuery(
      data: MediaQuery.of(
        context,
      ).copyWith(textScaler: TextScaler.linear(textScale)),
      child: child!,
    ),
    home: Scaffold(
      body: PromptExclusionButton(
        groups: groups,
        style: const ButtonStyle(),
        iconSize: 18,
      ),
    ),
  ),
);

Future<void> _tapText(WidgetTester tester, String label) async {
  final target = find.text(label).last;
  await tester.ensureVisible(target);
  await tester.pumpAndSettle();
  await tester.tap(target);
  await tester.pumpAndSettle();
}

Finder get _destinationField =>
    find.byWidgetPredicate((widget) => widget is DropdownButtonFormField);

void main() {
  test(
    'later activation wins and closing the winner restores earlier tags',
    () {
      final groups = _groups();
      addTearDown(groups.dispose);
      PromptExclusionResult result() => groups.exclusionResult(_rules);
      expect(result().conflicts, isEmpty);

      groups.setEnabled('b', true);
      expect(result().conflicts.first.winner.key, 'standing');
      expect(result().rolesIn('a'), {PromptExclusionRole.blocked});
      groups.setEnabled('a', false);
      expect(result().conflicts, isEmpty);
      groups.setEnabled('a', true);
      expect(result().conflicts.first.winner.key, 'sitting');

      groups.prioritizeTag('b', 0);
      expect(result().rolesIn('a'), {
        PromptExclusionRole.winner,
        PromptExclusionRole.blocked,
      });
      expect(result().rolesIn('b'), {
        PromptExclusionRole.winner,
        PromptExclusionRole.blocked,
      });
      expect(groups.sectionById('a')!.controller.text, 'sitting, {OPEN_mouth}');
      expect(
        filterPromptExclusions(
          groups.effectiveText,
          _rules,
          sections: groups.toSnapshot(),
        ),
        '{OPEN_mouth}, 1.3::standing::',
      );

      groups.setEnabled('b', false);
      expect(result().conflicts, isEmpty);
      expect(groups.effectiveText, 'sitting, {OPEN_mouth}');
      expect(groups.exclusionResult([]).conflicts, isEmpty);
    },
  );

  test('weight changes, moves, saved state and requests retain priority', () {
    final groups = _groups(secondEnabled: true);
    addTearDown(groups.dispose);
    groups.prioritizeTag('a', 0);
    groups.sectionById('a')!.controller.text = '{sitting}, OPEN_mouth';
    groups.commitTextEdits();
    groups.move('a', 1);
    expect(groups.exclusionResult(_rules).conflicts[0].winner.key, 'sitting');

    groups.sectionById('a')!.controller.text = 'OPEN_mouth';
    groups.sectionById('b')!.controller.text =
        '1.3::standing::, {sitting}, closed mouth';
    groups.commitTextEdits();
    expect(groups.exclusionResult(_rules).conflicts[0].winner.key, 'sitting');

    final restored = PromptGroupCollection.fromJson(
      jsonDecode(jsonEncode(groups.toJson())),
      fallbackText: '',
    );
    addTearDown(restored.dispose);
    expect(restored.exclusionResult(_rules).conflicts[0].winner.key, 'sitting');
    expect(
      filterPromptExclusions(
        restored.effectiveText,
        _rules,
        sections: restored.toSnapshot(),
      ),
      '{sitting}, closed mouth',
    );
    restored.sectionById('b')!.controller.text =
        '1.3::standing::, /*disabled:{sitting}*/, closed mouth';
    restored.commitTextEdits();
    expect(
      restored.exclusionResult(_rules).conflicts.single.winner.key,
      'closed mouth',
    );

    final snapshot = PromptGroupSnapshot(
      groupedMode: true,
      positiveSections: groups.toSnapshot(),
      negativeSections: const [],
    ).withSentPrompts('{sitting}, closed mouth', '');
    final roundTrip = PromptGroupSnapshot.fromJson(
      jsonDecode(jsonEncode(snapshot.toJson())),
    )!;
    expect(roundTrip.positivePrompt, contains('standing'));
    expect(roundTrip.sentPositivePrompt, '{sitting}, closed mouth');
  });

  test('nested weights, disabled terms and prompt sides stay isolated', () {
    expect(
      filterPromptExclusions(
        '1.4::standing, smile, sitting::, /*disabled:standing*/',
        [_pose],
      ),
      '1.4::smile, sitting::, /*disabled:standing*/',
    );
    expect(
      filterPromptExclusions('sitting, negative(standing)', [_pose]),
      'sitting, negative(standing)',
    );
    expect(
      filterPromptExclusions('open mouth, mouth', [_mouth]),
      'open mouth, mouth',
    );
    expect(
      filterPromptExclusions('sitting, sitting', [_pose]),
      'sitting, sitting',
    );
  });

  test('the latest activation and manual priority switch the entire zone', () {
    final groups = PromptGroupCollection.fromJson([
      {'id': 'a', 'text': '{open_eyes}, half-closed eyes'},
      {'id': 'b', 'text': 'closed eyes', 'enabled': false},
      {'id': 'c', 'text': 'wide eyes', 'enabled': false},
    ], fallbackText: '');
    addTearDown(groups.dispose);
    String sent() => filterPromptExclusions(groups.effectiveText, [
      _eyes,
    ], sections: groups.toSnapshot());
    PromptExclusionConflict result() =>
        groups.exclusionResult([_eyes]).conflicts.single;

    expect(sent(), '{open_eyes}, half-closed eyes');
    groups.setEnabled('b', true);
    expect(sent(), 'closed eyes');
    expect(result().blocked.map((tag) => tag.key), [
      'open eyes',
      'half-closed eyes',
    ]);
    groups.setEnabled('c', true);
    expect(sent(), '{open_eyes}, half-closed eyes, wide eyes');
    expect(result().winningCopies.map((tag) => tag.key), [
      'open eyes',
      'half-closed eyes',
      'wide eyes',
    ]);
    expect(result().winner.key, 'wide eyes');

    groups.prioritizeTag('b', 0);
    expect(sent(), 'closed eyes');
    groups.prioritizeTag('a', 0);
    expect(sent(), '{open_eyes}, half-closed eyes, wide eyes');
    expect(result().winner.key, 'open eyes');
    groups.setEnabled('c', false);
    expect(sent(), '{open_eyes}, half-closed eyes');
  });

  test(
    'legacy flat settings load as singleton zones and save in the same setting',
    () async {
      final storage = MemoryLocalStorage();
      await storage.setSetting(
        StorageKeys.promptExclusionGroups,
        '[{"name":"Pose","tags":["sitting","standing"]}]',
      );
      final container = ProviderContainer(
        overrides: [localStorageServiceProvider.overrideWithValue(storage)],
      );
      addTearDown(container.dispose);
      final pose = container.read(promptExclusionProvider).single;
      expect(pose.zones.map((zone) => zone.tags), [
        ['sitting'],
        ['standing'],
      ]);
      expect(filterPromptExclusions('sitting, standing', [pose]), 'standing');
      expect(
        await container
            .read(promptExclusionProvider.notifier)
            .save(null, _eyes),
        PromptExclusionSaveResult.saved,
      );
      final persisted = PromptExclusionGroup.read(
        jsonDecode(
          storage.getSetting<String>(StorageKeys.promptExclusionGroups)!,
        ),
      );
      expect(persisted.map((group) => group.toJson()), [
        pose.toJson(),
        _eyes.toJson(),
      ]);
    },
  );

  test(
    'rules survive provider recreation and prevent duplicate membership',
    () async {
      final storage = MemoryLocalStorage();
      ProviderContainer container() => ProviderContainer(
        overrides: [localStorageServiceProvider.overrideWithValue(storage)],
      );
      final initial = container();
      addTearDown(initial.dispose);
      final notifier = initial.read(promptExclusionProvider.notifier);
      expect(
        await notifier.save(null, _mouth),
        PromptExclusionSaveResult.saved,
      );
      expect(
        await notifier.save(
          null,
          const PromptExclusionGroup('Other', ['OPEN_MOUTH']),
        ),
        PromptExclusionSaveResult.duplicateTag,
      );
      final restarted = container();
      addTearDown(restarted.dispose);
      expect(restarted.read(promptExclusionProvider).single.tags, _mouth.tags);
      await restarted.read(promptExclusionProvider.notifier).remove(0);
      expect(restarted.read(promptExclusionProvider), isEmpty);
    },
  );

  testWidgets('the card preview and border reflect the whole section', (
    tester,
  ) async {
    final groups = _groups(secondEnabled: true);
    addTearDown(groups.dispose);
    groups.prioritizeTag('a', 0);
    await tester.pumpWidget(
      MaterialApp(
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        home: Scaffold(
          body: SingleChildScrollView(
            child: PromptGroupGrid(
              groups: groups,
              exclusionRules: _rules,
              onOpen: (_) {},
              onShowActions: (_) {},
              onToggleEnabled: (_) {},
              onDelete: (_) {},
              onReordered: () {},
            ),
          ),
        ),
      ),
    );
    final tile = find.byKey(const ValueKey('prompt_group_tile_a'));
    final context = tester.element(tile);
    final colors = Theme.of(context).colorScheme;
    RoundedRectangleBorder shape() =>
        tester
                .widget<Material>(
                  find
                      .ancestor(of: tile, matching: find.byType(Material))
                      .first,
                )
                .shape!
            as RoundedRectangleBorder;
    expect(
      shape().side.color,
      promptExclusionBorder(colors, {
        PromptExclusionRole.winner,
        PromptExclusionRole.blocked,
      }),
    );
    final richText = tester.widgetList<RichText>(
      find.descendant(of: tile, matching: find.byType(RichText)),
    );
    final preview = richText.firstWhere(
      (value) => value.text.toPlainText().contains('sitting'),
    );
    Color? sittingColor;
    preview.text.visitChildren((span) {
      if (span is TextSpan && span.text == 'sitting') {
        sittingColor = span.style?.color;
      }
      return true;
    });
    expect(
      sittingColor,
      promptExclusionColor(colors, PromptExclusionRole.winner),
    );
    groups.setEnabled('b', false);
    await tester.pump();
    expect(shape().side, BorderSide.none);
  });

  testWidgets('tap manages groups and hold shows conflicts', (tester) async {
    final groups = _groups(secondEnabled: true);
    addTearDown(groups.dispose);
    final storage = MemoryLocalStorage();
    await tester.pumpWidget(
      ProviderScope(
        overrides: [localStorageServiceProvider.overrideWithValue(storage)],
        child: MaterialApp(
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          home: Scaffold(
            body: PromptExclusionButton(
              groups: groups,
              style: const ButtonStyle(),
              iconSize: 18,
            ),
          ),
        ),
      ),
    );
    final button = find.byKey(const ValueKey('generation_prompt_exclusions'));
    await tester.tap(button);
    await tester.pumpAndSettle();
    await tester.tap(find.text('Add'));
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextField).at(0), 'Pose');
    await tester.enterText(find.byType(TextField).at(1), 'sitting, standing');
    await tester.tap(find.text('Save'));
    await tester.pumpAndSettle();
    expect(find.text('Pose'), findsOneWidget);
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    await tester.longPress(button);
    await tester.pumpAndSettle();
    expect(find.text('Current conflicts'), findsOneWidget);
    expect(find.textContaining('standing · Section 2'), findsOneWidget);
    expect(find.textContaining('sitting · Section 1'), findsOneWidget);
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('manage partitions and move multiple tags from the flat editor', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(900, 950);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final groups = _groups();
    addTearDown(groups.dispose);
    final container = ProviderContainer(
      overrides: [
        localStorageServiceProvider.overrideWithValue(MemoryLocalStorage()),
      ],
    );
    addTearDown(container.dispose);
    await container
        .read(promptExclusionProvider.notifier)
        .save(null, PromptExclusionGroup('Eyes', _eyes.tags));

    await tester.pumpWidget(_exclusionApp(container, groups));
    await tester.tap(find.byKey(_exclusionButton));
    await tester.pumpAndSettle();
    await _tapText(tester, 'Eyes');
    expect(
      find.text('open eyes, half-closed eyes, wide eyes, closed eyes'),
      findsWidgets,
    );
    await _tapText(tester, 'Add partition');
    final partitionName = find.widgetWithText(TextField, 'Partition name');
    await tester.enterText(partitionName, 'Open');
    await _tapText(tester, 'Save');

    await _tapText(tester, 'Move tags');
    await tester.tap(_destinationField);
    await tester.pumpAndSettle();
    await _tapText(tester, 'Open');
    for (final tag in _eyes.zones.first.tags) {
      final checkbox = find.widgetWithText(CheckboxListTile, tag);
      await tester.ensureVisible(checkbox);
      await tester.tap(checkbox);
      await tester.pumpAndSettle();
    }
    await _tapText(tester, 'Move');
    await _tapText(tester, 'Open');
    await tester.enterText(partitionName, 'Eyes open');
    await _tapText(tester, 'Save');
    await _tapText(tester, 'Save');

    List<PromptExclusionZone> savedZones() =>
        container.read(promptExclusionProvider).single.zones;
    expect(
      savedZones().where((zone) => zone.name == 'Eyes open').single.tags,
      _eyes.zones.first.tags,
    );
    expect(savedZones().where((zone) => zone.name.isEmpty).single.tags, [
      'closed eyes',
    ]);

    await _tapText(tester, 'Eyes');
    await tester.tap(find.byTooltip('Remove partition and keep tags separate'));
    await tester.pumpAndSettle();
    await _tapText(tester, 'Save');
    expect(savedZones().map((zone) => zone.tags), [
      ['closed eyes'],
      ['open eyes'],
      ['half-closed eyes'],
      ['wide eyes'],
    ]);

    await _tapText(tester, 'Eyes');
    await _tapText(tester, 'Move tags');
    await tester.tap(_destinationField);
    await tester.pumpAndSettle();
    await _tapText(tester, 'open eyes');
    await tester.tap(find.widgetWithText(CheckboxListTile, 'wide eyes'));
    await tester.pumpAndSettle();
    await _tapText(tester, 'Move');
    await _tapText(tester, 'Save');
    expect(savedZones().where((zone) => zone.tags.length == 2).single.tags, [
      'open eyes',
      'wide eyes',
    ]);
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  for (final width in [320.0, 600.0, 840.0, 1180.0, 1600.0]) {
    testWidgets(
      'partition editor scrolls and fits at ${width.toInt()}px and 3x',
      (tester) async {
        tester.view.physicalSize = Size(width, width == 320 ? 440 : 680);
        tester.view.devicePixelRatio = 1;
        tester.view.padding = const FakeViewPadding(top: 18, bottom: 16);
        addTearDown(tester.view.reset);
        final groups = _groups();
        addTearDown(groups.dispose);
        final container = ProviderContainer(
          overrides: [
            localStorageServiceProvider.overrideWithValue(MemoryLocalStorage()),
          ],
        );
        addTearDown(container.dispose);
        await container
            .read(promptExclusionProvider.notifier)
            .save(null, _eyes);
        await tester.pumpWidget(_exclusionApp(container, groups, textScale: 3));
        await tester.tap(find.byKey(_exclusionButton));
        await tester.pumpAndSettle();
        await _tapText(tester, 'Eyes');

        final scrollable = find
            .descendant(
              of: find.byType(PromptExclusionGroupForm),
              matching: find.byType(Scrollable),
            )
            .first;
        if (width == 320) {
          final name = find.widgetWithText(TextField, 'Group name');
          await tester.enterText(name, 'Eye actions');
          tester.view.viewInsets = const FakeViewPadding(bottom: 165);
          await tester.pumpAndSettle();
          expect(tester.takeException(), isNull);
          tester.view.resetViewInsets();
          FocusManager.instance.primaryFocus?.unfocus();
          await tester.pumpAndSettle();
        }

        final add = find.text('Add partition');
        await tester.scrollUntilVisible(add, 110, scrollable: scrollable);
        await tester.pumpAndSettle();
        expect(add.hitTestable(), findsOneWidget);
        expect(find.text('Move tags'), findsOneWidget);
        expect(find.text('Save'), findsOneWidget);
        if (width == 320) {
          await _tapText(tester, 'Move tags');
          await tester.tap(_destinationField);
          await tester.pumpAndSettle();
          await _tapText(tester, 'Closed');
          final source = find.widgetWithText(CheckboxListTile, 'open eyes');
          await tester.ensureVisible(source);
          await tester.pumpAndSettle();
          expect(source.hitTestable(), findsOneWidget);
          expect(tester.takeException(), isNull);
          await tester.binding.handlePopRoute();
          await tester.pumpAndSettle();
          await tester.scrollUntilVisible(
            find.text('Save'),
            110,
            scrollable: scrollable,
          );
        }
        await _tapText(tester, 'Save');
        expect(
          container.read(promptExclusionProvider).single.name,
          width == 320 ? 'Eye actions' : 'Eyes',
        );
        expect(tester.takeException(), isNull);
        await tester.pumpWidget(const SizedBox.shrink());
      },
    );
  }
}
