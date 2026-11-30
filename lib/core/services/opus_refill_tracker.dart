import '../../data/models/user/user_subscription.dart';
import 'opus_usage_estimator.dart';

class OpusRefillTracker {
  static const _window = Duration(minutes: 5);
  static const _maxGap = Duration(minutes: 2);
  static const _rateLifetime = Duration(hours: 24);
  // Official Opus rates are around 11–14 points per day. Leave room for
  // account variation and rounded readings while rejecting credits and jumps.
  static const _minRatePerDay = 5.0;
  static const _maxRatePerDay = 30.0;
  static const _readingTolerance = 0.01;

  ({OpusUsageInfo usage, Duration at})? _previous;
  ({double percent, Duration at})? _windowStart;
  ({double perDay, Duration at})? _observedRate;

  double? secondsPerPercent(Duration at) {
    final rate = _observedRate;
    if (rate == null || at - rate.at > _rateLifetime) return null;
    return Duration.secondsPerDay / rate.perDay;
  }

  void breakWindow() {
    _previous = null;
    _windowStart = null;
  }

  void observe(OpusUsageInfo usage, Duration at) {
    final percent = usage.regularPercent;
    if (!percent.isFinite) {
      breakWindow();
      return;
    }

    final previous = _previous;
    _previous = (usage: usage, at: at);
    if (previous == null) {
      _windowStart = (percent: percent, at: at);
      return;
    }

    final gap = at - previous.at;
    final previousPercent = previous.usage.regularPercent;
    final gain = percent - previousPercent;
    final allowedGain = _maxRatePerDay * _days(gap) + _readingTolerance;
    if (gap <= Duration.zero ||
        gap > _maxGap ||
        percent >= 100 ||
        previousPercent >= 100 ||
        usage.extraPercent != previous.usage.extraPercent ||
        gain < 0 ||
        gain > allowedGain) {
      _windowStart = (percent: percent, at: at);
      return;
    }

    final start = _windowStart!;
    if (at - start.at < _window) return;
    final observedPerDay = (percent - start.percent) / _days(at - start.at);
    _windowStart = (percent: percent, at: at);
    if (observedPerDay < _minRatePerDay || observedPerDay > _maxRatePerDay) {
      return;
    }

    final prior = secondsPerPercent(at);
    final perDay = prior == null
        ? observedPerDay
        : (OpusUsageEstimator.refillPercentPerDay(prior) + observedPerDay) / 2;
    _observedRate = (perDay: perDay, at: at);
  }

  static double _days(Duration elapsed) =>
      elapsed.inMicroseconds /
      (Duration.secondsPerDay * Duration.microsecondsPerSecond);
}
