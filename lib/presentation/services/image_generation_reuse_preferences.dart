import '../../core/constants/storage_keys.dart';
import '../../core/storage/local_storage_service.dart';
import '../../core/utils/app_logger.dart';

class ImageGenerationReusePreferences {
  const ImageGenerationReusePreferences(this._storage);

  final LocalStorageService _storage;

  Map<String, bool> read() {
    final stored = _storage.getSetting<Object>(
      StorageKeys.imageGenerationReuseSelections,
    );
    if (stored is! Map) return {};
    return {
      for (final entry in stored.entries)
        if (entry case MapEntry(key: final String key, value: final bool value))
          key: value,
    };
  }

  Future<void> remember(Map<String, bool> availableSelections) async {
    if (availableSelections.isEmpty) return;
    try {
      await _storage.setSetting(StorageKeys.imageGenerationReuseSelections, {
        ...read(),
        ...availableSelections,
      });
    } catch (error) {
      AppLogger.w(
        'Could not save image reuse selections: $error',
        'ImageReuse',
      );
    }
  }
}
