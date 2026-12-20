import 'dart:async';

import 'package:flutter/scheduler.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../image_generation_provider.dart';

final mobileGenerationPresentationProvider = NotifierProvider.autoDispose
    .family<
      MobileGenerationPresentationNotifier,
      ImageGenerationState,
      Duration
    >(MobileGenerationPresentationNotifier.new);

class MobileGenerationPresentationNotifier
    extends AutoDisposeFamilyNotifier<ImageGenerationState, Duration> {
  Object? _hold;
  Timer? _timer;

  @override
  ImageGenerationState build(Duration animationDuration) {
    ref.onDispose(_cancelHold);
    ref.listen(imageGenerationNotifierProvider, (previous, next) {
      if (next.progress < 1 ||
          next.status == GenerationStatus.error ||
          next.status == GenerationStatus.cancelled) {
        if (_hold != null) _cancelHold();
      } else {
        if (_hold != null) return;
        if (previous != null &&
            previous.isBusy &&
            previous.progress < 1 &&
            animationDuration > Duration.zero) {
          _holdUntilProgressPainted(animationDuration);
          return;
        }
      }
      state = next;
    });
    return ref.read(imageGenerationNotifierProvider);
  }

  void _holdUntilProgressPainted(Duration duration) {
    final token = _hold = Object();
    final scheduler = SchedulerBinding.instance;
    // Measure from the first frame of the button transition. Publish the
    // result after a painted frame so a stalled frame cannot merge the work.
    scheduler.addPostFrameCallback((_) {
      if (_hold != token) return;
      _timer = Timer(duration, () {
        scheduler.addPostFrameCallback((_) {
          if (_hold != token) return;
          _cancelHold();
          state = ref.read(imageGenerationNotifierProvider);
        });
        scheduler.ensureVisualUpdate();
      });
    });
    scheduler.ensureVisualUpdate();
  }

  void _cancelHold() {
    _hold = null;
    _timer?.cancel();
    _timer = null;
  }
}
