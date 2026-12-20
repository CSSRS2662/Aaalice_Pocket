import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:nai_launcher/core/constants/storage_keys.dart';
import 'package:nai_launcher/core/services/display_refresh_rate_service.dart';
import 'package:nai_launcher/core/storage/local_storage_service.dart';
import 'package:nai_launcher/presentation/providers/high_refresh_rate_provider.dart';

class _MemoryLocalStorageService extends LocalStorageService {
  final Map<String, Object?> _values = {};

  @override
  T? getSetting<T>(String key, {T? defaultValue}) {
    final value = _values[key];
    return value is T ? value : defaultValue;
  }

  @override
  Future<void> setSetting<T>(String key, T value) async {
    _values[key] = value;
  }
}

class _RecordingDisplayRefreshRateService extends DisplayRefreshRateService {
  _RecordingDisplayRefreshRateService() : super(supported: true);

  final List<bool> calls = [];

  @override
  Future<void> setHighRefreshRate(bool enabled) async {
    calls.add(enabled);
  }
}

void main() {
  test('默认关闭强制高刷以跟随系统 LTPO，且启动时不覆盖系统刷新率', () async {
    final storage = _MemoryLocalStorageService();
    final refreshRateService = _RecordingDisplayRefreshRateService();
    final container = ProviderContainer(
      overrides: [
        localStorageServiceProvider.overrideWithValue(storage),
        displayRefreshRateServiceProvider.overrideWithValue(refreshRateService),
      ],
    );
    addTearDown(container.dispose);

    expect(container.read(highRefreshRateProvider), isFalse);
    await pumpEventQueue();
    expect(refreshRateService.calls, isEmpty);

    await container.read(highRefreshRateProvider.notifier).set(true);
    expect(container.read(highRefreshRateProvider), isTrue);
    expect(
      storage.getSetting<bool>(StorageKeys.displayHighRefreshRate),
      isTrue,
    );
    expect(refreshRateService.calls, [true]);

    await container.read(highRefreshRateProvider.notifier).set(false);
    expect(container.read(highRefreshRateProvider), isFalse);
    expect(refreshRateService.calls, [true, false]);
  });

  test('用户此前已显式开启高刷时，冷启动恢复并下发高刷请求', () async {
    final storage = _MemoryLocalStorageService();
    await storage.setSetting(StorageKeys.displayHighRefreshRate, true);
    final refreshRateService = _RecordingDisplayRefreshRateService();
    final container = ProviderContainer(
      overrides: [
        localStorageServiceProvider.overrideWithValue(storage),
        displayRefreshRateServiceProvider.overrideWithValue(refreshRateService),
      ],
    );
    addTearDown(container.dispose);

    expect(container.read(highRefreshRateProvider), isTrue);
    await pumpEventQueue();
    expect(refreshRateService.calls, [true]);
  });
}
