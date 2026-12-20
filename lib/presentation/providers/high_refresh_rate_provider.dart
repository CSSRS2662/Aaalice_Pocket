import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/constants/storage_keys.dart';
import '../../core/services/display_refresh_rate_service.dart';
import '../../core/storage/local_storage_service.dart';

/// Whether this device locks to the panel's fastest refresh rate instead of
/// following the system's adaptive (LTPO/VRR) rate. Off by default; a device
/// setting, so it is not cloud-synced.
class HighRefreshRateNotifier extends Notifier<bool> {
  @override
  bool build() {
    final enabled =
        ref
            .read(localStorageServiceProvider)
            .getSetting<bool>(
              StorageKeys.displayHighRefreshRate,
              defaultValue: false,
            ) ??
        false;
    // The activity follows the system rate at launch; request the fastest
    // mode only when the user explicitly turned on High Refresh Rate.
    if (enabled) {
      unawaited(
        ref.read(displayRefreshRateServiceProvider).setHighRefreshRate(true),
      );
    }
    return enabled;
  }

  Future<void> set(bool enabled) async {
    if (enabled == state) return;
    state = enabled;
    await ref
        .read(localStorageServiceProvider)
        .setSetting(StorageKeys.displayHighRefreshRate, enabled);
    await ref
        .read(displayRefreshRateServiceProvider)
        .setHighRefreshRate(enabled);
  }
}

final highRefreshRateProvider = NotifierProvider<HighRefreshRateNotifier, bool>(
  HighRefreshRateNotifier.new,
);
