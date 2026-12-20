import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/constants/storage_keys.dart';
import '../../../core/storage/local_storage_service.dart';
import '../../../core/utils/app_logger.dart';

/// 生图工作台顶层二级菜单。
///
/// 每个菜单使用独立存储键，新增菜单或旧配置损坏时不会影响其他菜单。
enum GenerationWorkbenchPanel {
  generationParameters,
  characters,
  reversePrompt,
  img2img,
  vibeTransfer,
  preciseReference,
}

extension GenerationWorkbenchPanelStorage on GenerationWorkbenchPanel {
  String get storageKey => switch (this) {
    GenerationWorkbenchPanel.generationParameters =>
      StorageKeys.generationParamsMenuExpanded,
    GenerationWorkbenchPanel.characters => StorageKeys.characterPanelExpanded,
    GenerationWorkbenchPanel.reversePrompt => StorageKeys.reversePromptExpanded,
    GenerationWorkbenchPanel.img2img => StorageKeys.img2imgExpanded,
    GenerationWorkbenchPanel.vibeTransfer => StorageKeys.vibeTransferExpanded,
    GenerationWorkbenchPanel.preciseReference => StorageKeys.preciseRefExpanded,
  };

  /// 旧版本没有可靠的顶层面板持久状态，统一从紧凑的收起状态开始。
  bool get defaultExpanded => false;
}

class GenerationPanelExpansionState {
  const GenerationPanelExpansionState(
    this._values, {
    this.collapsedPreciseReferenceGroupIds = const {},
  });

  final Map<GenerationWorkbenchPanel, bool> _values;
  final Set<String> collapsedPreciseReferenceGroupIds;

  bool isExpanded(GenerationWorkbenchPanel panel) =>
      _values[panel] ?? panel.defaultExpanded;

  GenerationPanelExpansionState copyWith(
    GenerationWorkbenchPanel panel,
    bool expanded,
  ) {
    return GenerationPanelExpansionState(
      Map.unmodifiable({..._values, panel: expanded}),
      collapsedPreciseReferenceGroupIds: collapsedPreciseReferenceGroupIds,
    );
  }
}

final generationPanelExpansionProvider =
    NotifierProvider<
      GenerationPanelExpansionNotifier,
      GenerationPanelExpansionState
    >(GenerationPanelExpansionNotifier.new);

class GenerationPanelExpansionNotifier
    extends Notifier<GenerationPanelExpansionState> {
  LocalStorageService get _storage => ref.read(localStorageServiceProvider);

  @override
  GenerationPanelExpansionState build() {
    final collapsed = _storage.getSetting<dynamic>(
      StorageKeys.preciseRefCollapsedGroupIds,
    );
    return GenerationPanelExpansionState(
      Map.unmodifiable({
        for (final panel in GenerationWorkbenchPanel.values)
          panel: _readExpanded(panel),
      }),
      collapsedPreciseReferenceGroupIds: collapsed is List
          ? Set.unmodifiable(collapsed.whereType<String>())
          : const {},
    );
  }

  bool _readExpanded(GenerationWorkbenchPanel panel) {
    final value = _storage.getSetting<dynamic>(panel.storageKey);
    return value is bool ? value : panel.defaultExpanded;
  }

  Future<void> setExpanded(
    GenerationWorkbenchPanel panel,
    bool expanded,
  ) async {
    if (state.isExpanded(panel) == expanded) return;
    state = state.copyWith(panel, expanded);
    await _save(panel.storageKey, expanded);
  }

  Future<void> setPreciseReferenceGroupExpanded(
    String groupId,
    bool expanded,
  ) async {
    final collapsed = {...state.collapsedPreciseReferenceGroupIds};
    final changed = expanded
        ? collapsed.remove(groupId)
        : collapsed.add(groupId);
    if (!changed) return;
    state = GenerationPanelExpansionState(
      state._values,
      collapsedPreciseReferenceGroupIds: Set.unmodifiable(collapsed),
    );
    await _save(StorageKeys.preciseRefCollapsedGroupIds, collapsed.toList());
  }

  Future<void> _save(String key, Object value) async {
    try {
      await _storage.setSetting(key, value);
    } catch (error, stackTrace) {
      AppLogger.e(
        'Failed to persist expansion state for $key',
        error,
        stackTrace,
        'GenerationPanelExpansion',
      );
    }
  }

  Future<void> toggle(GenerationWorkbenchPanel panel) {
    return setExpanded(panel, !state.isExpanded(panel));
  }
}
