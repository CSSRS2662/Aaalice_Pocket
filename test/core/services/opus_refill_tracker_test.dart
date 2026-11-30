import 'package:flutter_test/flutter_test.dart';
import 'package:nai_launcher/core/services/opus_refill_tracker.dart';
import 'package:nai_launcher/core/services/opus_usage_estimator.dart';
import 'package:nai_launcher/data/models/user/user_subscription.dart';

void main() {
  void sample(
    OpusRefillTracker tracker,
    int seconds,
    double percent, {
    double extra = 0,
  }) {
    tracker.observe(
      OpusUsageInfo(
        percent: percent,
        isNegative: percent < 0,
        timeUntilNextPercent: 8000,
        purchasedPercent: extra,
      ),
      Duration(seconds: seconds),
    );
  }

  test('calibrates a slower reported rate from recent idle samples', () {
    final tracker = OpusRefillTracker();
    for (var seconds = 0; seconds <= 300; seconds += 30) {
      sample(tracker, seconds, 75 + seconds / 6048);
    }
    const at = Duration(minutes: 5);
    final measured = tracker.secondsPerPercent(at);
    expect(measured, closeTo(6048, 0.001));
    expect(
      OpusUsageEstimator.timeToFull(
        percent: 75,
        secondsPerPercent: measured!,
      )?.inSeconds,
      closeTo(const Duration(hours: 42).inSeconds, 1),
    );
    expect(tracker.secondsPerPercent(const Duration(hours: 25)), isNull);
  });

  test(
    'a debit, boost or billing event breaks an incomplete sample window',
    () {
      final tracker = OpusRefillTracker();
      for (var seconds = 0; seconds <= 600; seconds += 30) {
        if (seconds == 540) tracker.breakWindow();
        final debit = seconds < 180 ? 0 : 3;
        final extra = seconds < 360 ? 0.0 : 100.0;
        sample(tracker, seconds, 50 - debit + seconds / 6048, extra: extra);
      }
      expect(tracker.secondsPerPercent(const Duration(minutes: 10)), isNull);
    },
  );

  test('cap, sudden credits and long gaps are excluded', () {
    final tracker = OpusRefillTracker();
    for (var seconds = 0; seconds <= 600; seconds += 30) {
      sample(tracker, seconds, 100);
    }
    for (var seconds = 900; seconds <= 1170; seconds += 30) {
      sample(tracker, seconds, 61 + seconds / 6048);
    }
    sample(tracker, 1200, 66);
    expect(tracker.secondsPerPercent(const Duration(minutes: 20)), isNull);
  });

  test(
    'signed regular quota can recharge even with purchased quota present',
    () {
      final tracker = OpusRefillTracker();
      for (var seconds = 0; seconds <= 300; seconds += 30) {
        sample(tracker, seconds, -0.03 + seconds / 6048, extra: 20);
      }
      expect(
        tracker.secondsPerPercent(const Duration(minutes: 5)),
        closeTo(6048, 0.001),
      );
      const usage = OpusUsageInfo(
        percent: -2,
        isNegative: true,
        purchasedPercent: 20,
      );
      expect(usage.regularPercent, -2);
      expect(usage.availablePercent, 20);
      expect(usage.isExhausted, isFalse);
    },
  );
}
