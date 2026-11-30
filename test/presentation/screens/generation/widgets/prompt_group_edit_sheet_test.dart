import 'package:flutter/material.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:nai_launcher/core/constants/storage_keys.dart';
import 'package:nai_launcher/core/storage/local_storage_service.dart';
import 'package:nai_launcher/core/utils/prompt_exclusion.dart';
import 'package:nai_launcher/l10n/app_localizations.dart';
import 'package:nai_launcher/presentation/screens/generation/widgets/prompt_group_controller.dart';
import 'package:nai_launcher/presentation/screens/generation/widgets/prompt_group_edit_sheet.dart';
import 'package:nai_launcher/presentation/widgets/prompt/tag_editor_view.dart';
import 'package:nai_launcher/presentation/widgets/prompt/prompt_exclusion_scope.dart';

import '../../../../helpers/memory_local_storage.dart';

class _Calls {
  final toggled = <String>[];
  final deleted = <String>[];
}

Future<(PromptGroupCollection, _Calls)> _openSheet(
  WidgetTester tester, {
  Size size = const Size(360, 800),
  double textScale = 1,
  String sectionId = 's1',
  bool autocomplete = true,
  bool canAdd = true,
  String? exclusionConfig,
}) async {
  tester.view.devicePixelRatio = 1;
  tester.view.physicalSize = size;
  addTearDown(tester.view.resetDevicePixelRatio);
  addTearDown(tester.view.resetPhysicalSize);
  final groups = PromptGroupCollection.fromJson([
    {'id': 's0', 'text': 'snow, winter'},
    {'id': 's1', 'text': 'uniform, checkered_skirt, white_coat, open_coat'},
    {'id': 's2', 'text': 'smile', 'enabled': false},
  ], fallbackText: '');
  addTearDown(groups.dispose);
  final calls = _Calls();
  await tester.pumpWidget(
    ProviderScope(
      overrides: [
        localStorageServiceProvider.overrideWith(
          (ref) => MemoryLocalStorage()
            ..values[StorageKeys.enableAutocomplete] = autocomplete
            ..values[StorageKeys.promptExclusionGroups] = exclusionConfig,
        ),
      ],
      child: MaterialApp(
        locale: const Locale('zh'),
        supportedLocales: AppLocalizations.supportedLocales,
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        builder: (context, child) => MediaQuery(
          data: MediaQuery.of(
            context,
          ).copyWith(textScaler: TextScaler.linear(textScale)),
          child: child!,
        ),
        home: Scaffold(
          body: Builder(
            builder: (context) => Center(
              child: TextButton(
                onPressed: () => showPromptGroupEditSheet(
                  context,
                  groups: groups,
                  sectionId: sectionId,
                  negative: false,
                  numericEmphasisEnabled: true,
                  callbacks: PromptGroupEditCallbacks(
                    onChanged: () {},
                    onToggleEnabled: (id) {
                      calls.toggled.add(id);
                      final section = groups.sectionById(id)!;
                      groups.setEnabled(id, !section.enabled);
                    },
                    onDuplicate: (_) {},
                    onMoveToFront: (_) {},
                    onDelete: calls.deleted.add,
                    onOpenAssistantSettings: () {},
                    onAdd: canAdd
                        ? () => groups.add(requestEdit: false).id
                        : null,
                  ),
                ),
                child: const Text('open'),
              ),
            ),
          ),
        ),
      ),
    ),
  );
  await tester.tap(find.text('open'));
  await tester.pumpAndSettle();
  return (groups, calls);
}

bool _clipped(WidgetTester tester, Finder text) =>
    tester.renderObject<RenderParagraph>(text).didExceedMaxLines;

void main() {
  testWidgets('tag menu lets the blocked tag take priority', (tester) async {
    final (groups, _) = await _openSheet(
      tester,
      sectionId: 's0',
      autocomplete: false,
      exclusionConfig: '[{"name":"test","tags":["snow","uniform"]}]',
    );
    await tester.tap(find.byKey(const ValueKey('tag-mode-button')));
    await tester.pumpAndSettle();
    final tag = find.text('snow');
    final scheme = Theme.of(tester.element(tag)).colorScheme;
    expect(
      tester.widget<Text>(tag).style?.color,
      promptExclusionColor(scheme, PromptExclusionRole.blocked),
    );

    await tester.tap(
      tag,
      buttons: kSecondaryMouseButton,
      kind: PointerDeviceKind.mouse,
    );
    await tester.pumpAndSettle();
    expect(find.text('查看互斥冲突'), findsOneWidget);
    await tester.tap(find.text('优先生效'));
    await tester.pumpAndSettle();
    expect(
      tester.widget<Text>(tag).style?.color,
      promptExclusionColor(scheme, PromptExclusionRole.winner),
    );
    expect(groups.sectionById('s0')!.controller.text, 'snow, winter');
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets(
    'multi-selected tags move to a disabled section after cancellation',
    (tester) async {
      final (groups, _) = await _openSheet(tester, autocomplete: false);
      await tester.tap(find.byKey(const ValueKey('tag-mode-button')));
      await tester.pumpAndSettle();
      await tester.longPress(find.text('uniform'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('white_coat'));
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('tag-action-toolbar')), findsNothing);
      final move = find.byKey(const ValueKey('tag-selection-move'));
      await tester.tap(move);
      await tester.pumpAndSettle();
      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();
      expect(
        groups.sectionById('s1')!.controller.text,
        'uniform, checkered_skirt, white_coat, open_coat',
      );
      expect(
        tester
            .widget<TagEditorView>(find.byType(TagEditorView))
            .session
            .selected,
        hasLength(2),
      );
      expect(find.byKey(const ValueKey('tag-action-toolbar')), findsNothing);
      await tester.tap(move);
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('prompt_tag_move_s2')));
      await tester.pumpAndSettle();
      expect(
        groups.sectionById('s1')!.controller.text,
        'checkered_skirt, open_coat',
      );
      expect(
        groups.sectionById('s2')!.controller.text,
        'smile, uniform, white_coat',
      );
      expect(groups.sectionById('s2')!.enabled, isFalse);
      expect(find.byKey(const ValueKey('tag-selection-bar')), findsNothing);
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox.shrink());
    },
  );

  testWidgets('title and include label show in full on a phone', (
    tester,
  ) async {
    await _openSheet(tester);
    final title = find.byKey(const ValueKey('prompt_group_edit_title'));
    expect(_clipped(tester, title), isFalse);
    expect(_clipped(tester, find.text('参与生成')), isFalse);
    expect(tester.takeException(), isNull);
  });

  testWidgets('the prompt field fills the space above the toolbar', (
    tester,
  ) async {
    await _openSheet(tester);
    final field = tester.getRect(find.byType(TextField));
    final toolbar = tester.getRect(
      find.byKey(const ValueKey('prompt_group_edit_enabled')),
    );
    expect(field.height, greaterThan(450));
    expect(toolbar.top - field.bottom, lessThan(40));
    expect(toolbar.bottom, greaterThan(740));
  });

  testWidgets('opening a section puts the caret at the end, ready to type', (
    tester,
  ) async {
    final (groups, _) = await _openSheet(tester);
    final section = groups.sectionById('s1')!;
    expect(section.focusNode.hasFocus, isTrue);
    expect(
      section.controller.selection,
      TextSelection.collapsed(offset: section.controller.text.length),
    );

    // Moving on while typing keeps the keyboard on the next section.
    await tester.tap(find.byKey(const ValueKey('prompt_group_edit_next')));
    await tester.pumpAndSettle();
    final next = groups.sectionById('s2')!;
    expect(next.focusNode.hasFocus, isTrue);
    expect(next.controller.selection.baseOffset, next.controller.text.length);
  });

  testWidgets('narrow screens with large text still fit without overflow', (
    tester,
  ) async {
    await _openSheet(tester, size: const Size(320, 640), textScale: 2);
    expect(
      find.byKey(const ValueKey('prompt_group_edit_done')),
      findsOneWidget,
    );
    expect(tester.takeException(), isNull);
  });

  testWidgets('arrows and swipes move between sections; toggle and done', (
    tester,
  ) async {
    final (_, calls) = await _openSheet(tester);
    final title = find.byKey(const ValueKey('prompt_group_edit_title'));
    String titleText() => tester.widget<Text>(title).textSpan!.toPlainText();
    expect(titleText(), '分区 2 / 3');

    await tester.tap(find.byKey(const ValueKey('prompt_group_edit_next')));
    await tester.pumpAndSettle();
    expect(titleText(), '分区 3 / 3');
    expect(find.text('已停用'), findsOneWidget);

    await tester.fling(title, const Offset(200, 0), 1000);
    await tester.pumpAndSettle();
    expect(titleText(), '分区 2 / 3');

    // The wide test font fills the bottom row, which then scrolls.
    final include = find.byKey(const ValueKey('prompt_group_edit_enabled'));
    await tester.ensureVisible(include);
    await tester.pumpAndSettle();
    await tester.tap(include);
    await tester.pump();
    expect(calls.toggled, ['s1']);

    await tester.tap(find.byKey(const ValueKey('prompt_group_edit_done')));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('prompt_group_edit_title')), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('the + key adds a section at the end and moves to it', (
    tester,
  ) async {
    final (groups, _) = await _openSheet(tester, size: const Size(412, 800));
    final title = find.byKey(const ValueKey('prompt_group_edit_title'));
    final add = find.byKey(const ValueKey('prompt_group_edit_add'));
    String titleText() => tester.widget<Text>(title).textSpan!.toPlainText();

    // Right after the next arrow, as a full-size touch target.
    final next = tester.getRect(
      find.byKey(const ValueKey('prompt_group_edit_next')),
    );
    expect(tester.getRect(add).left, closeTo(next.right, 0.5));
    expect(tester.getSize(add).height, greaterThanOrEqualTo(44));
    expect(_clipped(tester, title), isFalse);

    await tester.tap(add);
    await tester.pumpAndSettle();
    expect(titleText(), '分区 4 / 4');
    expect(groups.sections.length, 4);
    final added = groups.sections.last;
    expect(added.controller.text, isEmpty);
    expect(added.focusNode.hasFocus, isTrue, reason: '新分区直接进入输入');
    // The open editor moved to it; nothing asks the grid to open another.
    expect(groups.takeEditRequest(), isNull);
    expect(tester.takeException(), isNull);
  });

  testWidgets('a header too tight for the title moves the + key below', (
    tester,
  ) async {
    // The square test font makes the title as wide as large text would.
    final (groups, _) = await _openSheet(tester);
    final title = find.byKey(const ValueKey('prompt_group_edit_title'));
    final add = find.byKey(const ValueKey('prompt_group_edit_add'));
    expect(_clipped(tester, title), isFalse);
    expect(
      find.descendant(
        of: find.byKey(const ValueKey('prompt_group_edit_toolbar')),
        matching: add,
      ),
      findsOne,
    );

    await tester.ensureVisible(add);
    await tester.tap(add);
    await tester.pumpAndSettle();
    expect(groups.sections.length, 4);
    expect(groups.sections.last.focusNode.hasFocus, isTrue);
    expect(tester.takeException(), isNull);
  });

  testWidgets('a prompt edited as one section has no + key', (tester) async {
    await _openSheet(tester, canAdd: false);
    expect(find.byKey(const ValueKey('prompt_group_edit_add')), findsNothing);
  });

  testWidgets('deleting from the menu closes first, then deletes', (
    tester,
  ) async {
    final (_, calls) = await _openSheet(tester);
    await tester.tap(find.byKey(const ValueKey('prompt_group_edit_menu')));
    await tester.pumpAndSettle();
    await tester.tap(find.text('删除分区'));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('prompt_group_edit_title')), findsNothing);
    expect(calls.deleted, ['s1']);
  });

  testWidgets('the comma key separates tags without doubling commas', (
    tester,
  ) async {
    final (groups, _) = await _openSheet(tester, autocomplete: false);
    final controller = groups.sectionById('s1')!.controller;
    final comma = find.byKey(const ValueKey('prompt_group_edit_comma'));
    final original = controller.text;

    await tester.tap(comma);
    await tester.pump();
    expect(controller.text, '$original, ');
    expect(controller.selection.baseOffset, controller.text.length);

    // Right after a comma it only settles the caret.
    await tester.tap(comma);
    await tester.pump();
    expect(controller.text, '$original, ');

    // Just before a comma it steps over it.
    controller.selection = const TextSelection.collapsed(offset: 7);
    await tester.tap(comma);
    await tester.pump();
    expect(controller.text, '$original, ');
    expect(controller.selection.baseOffset, 'uniform, '.length);
    expect(groups.sectionById('s1')!.focusNode.hasFocus, isTrue);
  });

  testWidgets('header tools go to the bottom row as the header gets tight', (
    tester,
  ) async {
    Finder inHeader(Finder finder) => find.descendant(
      of: find.byKey(const ValueKey('prompt_group_edit_header_tools')),
      matching: finder,
    );
    final toggle = find.byKey(const ValueKey('tag-mode-button'));
    final menu = find.byKey(const ValueKey('prompt_group_edit_menu'));

    await _openSheet(tester, size: const Size(600, 800), autocomplete: false);
    expect(inHeader(toggle), findsOneWidget);
    expect(inHeader(menu), findsOneWidget);
    final comma = tester.getRect(
      find.byKey(const ValueKey('prompt_group_edit_comma')),
    );
    // The comma key ends the bottom row, right above the keyboard.
    expect(comma.right, closeTo(600 - 12, 1));

    await tester.pumpWidget(const SizedBox());
    await _openSheet(
      tester,
      size: const Size(320, 640),
      textScale: 2,
      autocomplete: false,
    );
    expect(
      find.byKey(const ValueKey('prompt_group_edit_header_tools')),
      findsNothing,
    );
    expect(toggle, findsOneWidget);
    expect(menu, findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('the suggest key sits left of the split key, both as icons', (
    tester,
  ) async {
    await _openSheet(tester);
    final suggest = find.byKey(const ValueKey('prompt_group_edit_suggest'));
    final split = find.byKey(const ValueKey('prompt_group_edit_comma'));
    expect(suggest, findsOneWidget);
    expect(
      tester.getRect(suggest).right,
      lessThanOrEqualTo(tester.getRect(split).left),
    );
    expect(
      find.descendant(of: suggest, matching: find.byIcon(Icons.hub_outlined)),
      findsOneWidget,
    );
    expect(
      find.descendant(
        of: split,
        matching: find.byIcon(Icons.content_cut_rounded),
      ),
      findsOneWidget,
    );

    await tester.pumpWidget(const SizedBox());
    // Without related suggestions there is nothing to ask for.
    await _openSheet(tester, autocomplete: false);
    expect(
      find.byKey(const ValueKey('prompt_group_edit_suggest')),
      findsNothing,
    );
  });
}
