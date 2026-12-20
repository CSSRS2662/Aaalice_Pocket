import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../core/utils/keyboard_modifier_utils.dart';
import '../widgets/common/image_hover_preview_controller.dart';
import 'card_selection.dart';

enum CardSelectionAspect { isActive }

/// Each page supplies its own state owner and currently presented ordering.
class CardSelectionScope extends InheritedModel<CardSelectionAspect> {
  const CardSelectionScope({
    super.key,
    required this.selection,
    required this.commands,
    required this.orderedIds,
    required super.child,
  });

  final SelectionModeState selection;
  final CardSelectionCommands commands;
  final List<String> orderedIds;

  /// 订阅完整多选作用域变化（仅在需要响应 `selectedIds` / `orderedIds` 变化时使用）。
  static CardSelectionScope? maybeOf(BuildContext context) =>
      InheritedModel.inheritFrom<CardSelectionScope>(context);

  /// 仅订阅多选模式是否激活，避免每次勾选单个卡片触发所有未变更卡片重建。
  static bool isActiveOf(BuildContext context) =>
      InheritedModel.inheritFrom<CardSelectionScope>(
        context,
        aspect: CardSelectionAspect.isActive,
      )?.selection.isActive ??
      false;

  /// 非订阅读取，供点击、快捷键与拖拽快照等事件回调按需读取。
  static CardSelectionScope? readOf(BuildContext context) =>
      context.getInheritedWidgetOfExactType<CardSelectionScope>();

  static bool handleTap(BuildContext context, String id) {
    final scope = readOf(context);
    if (scope == null || !scope.orderedIds.contains(id)) return false;
    final keyboard = HardwareKeyboard.instance;
    if (keyboard.isShiftPressed) {
      scope.commands.enter();
      scope.commands.selectRange(id, scope.orderedIds);
    } else if (isPrimarySelectionModifierPressed(keyboard: keyboard) ||
        scope.selection.isActive) {
      scope.commands.enter();
      scope.commands.toggle(id);
    } else {
      return false;
    }
    ImageHoverPreviewController.dismissAll();
    return true;
  }

  @override
  bool updateShouldNotify(CardSelectionScope oldWidget) =>
      selection != oldWidget.selection ||
      !listEquals(orderedIds, oldWidget.orderedIds);

  @override
  bool updateShouldNotifyDependent(
    CardSelectionScope oldWidget,
    Set<CardSelectionAspect> dependencies,
  ) {
    if (dependencies.contains(CardSelectionAspect.isActive) &&
        selection.isActive != oldWidget.selection.isActive) {
      return true;
    }
    return false;
  }
}

class CardSelectionShortcuts extends StatelessWidget {
  const CardSelectionShortcuts({super.key, required this.child});
  final Widget child;

  @override
  Widget build(BuildContext context) => Focus(
    autofocus: true,
    skipTraversal: true,
    onKeyEvent: (_, event) {
      if (event is! KeyDownEvent) return KeyEventResult.ignored;
      final focusedContext = FocusManager.instance.primaryFocus?.context;
      if (focusedContext?.widget is EditableText ||
          focusedContext?.findAncestorWidgetOfExactType<EditableText>() !=
              null) {
        return KeyEventResult.ignored;
      }
      final scope = CardSelectionScope.readOf(context);
      if (scope == null) return KeyEventResult.ignored;
      final keyboard = HardwareKeyboard.instance;
      if (event.logicalKey == LogicalKeyboardKey.keyA &&
          isPrimarySelectionModifierPressed(keyboard: keyboard)) {
        scope.commands.enter();
        scope.commands.selectAll(scope.orderedIds);
      } else if (event.logicalKey == LogicalKeyboardKey.escape &&
          scope.selection.isActive) {
        scope.commands.exit();
      } else {
        return KeyEventResult.ignored;
      }
      ImageHoverPreviewController.dismissAll();
      return KeyEventResult.handled;
    },
    child: child,
  );
}
