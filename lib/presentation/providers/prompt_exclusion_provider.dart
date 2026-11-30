import 'dart:convert';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:synchronized/synchronized.dart';

import '../../core/constants/storage_keys.dart';
import '../../core/storage/local_storage_service.dart';
import '../../core/utils/prompt_exclusion.dart';

final promptExclusionProvider =
    NotifierProvider<PromptExclusionNotifier, List<PromptExclusionGroup>>(
      PromptExclusionNotifier.new,
    );

enum PromptExclusionSaveResult { saved, duplicateTag, stale }

class PromptExclusionNotifier extends Notifier<List<PromptExclusionGroup>> {
  final _writes = Lock();

  @override
  List<PromptExclusionGroup> build() {
    final raw = ref
        .watch(localStorageServiceProvider)
        .getSetting<String>(StorageKeys.promptExclusionGroups);
    if (raw == null) return const [];
    try {
      return PromptExclusionGroup.read(jsonDecode(raw));
    } on FormatException {
      return const [];
    }
  }

  Future<PromptExclusionSaveResult> save(
    int? index,
    PromptExclusionGroup group, {
    PromptExclusionGroup? expected,
  }) => _writes.synchronized(() async {
    if (index != null &&
        (index < 0 ||
            index >= state.length ||
            (expected != null && !identical(state[index], expected)))) {
      return PromptExclusionSaveResult.stale;
    }
    final keys = group.tags.map(exclusionTagKey).toList();
    final claimed = {
      for (final (i, other) in state.indexed)
        if (i != index) ...other.tags.map(exclusionTagKey),
    };
    if (keys.any((key) => key.isEmpty || claimed.contains(key)) ||
        keys.toSet().length != keys.length) {
      return PromptExclusionSaveResult.duplicateTag;
    }
    final next = [...state];
    if (index == null) {
      next.add(group);
    } else {
      next[index] = group;
    }
    await _store(next);
    return PromptExclusionSaveResult.saved;
  });

  Future<void> remove(int index, {PromptExclusionGroup? expected}) =>
      _writes.synchronized(() async {
        if (index < 0 ||
            index >= state.length ||
            (expected != null && !identical(state[index], expected))) {
          return;
        }
        await _store([...state]..removeAt(index));
      });

  Future<void> _store(List<PromptExclusionGroup> next) async {
    final storage = ref.read(localStorageServiceProvider);
    await storage.setSetting(
      StorageKeys.promptExclusionGroups,
      jsonEncode(next.map((group) => group.toJson()).toList()),
    );
    state = List.unmodifiable(next);
  }
}
