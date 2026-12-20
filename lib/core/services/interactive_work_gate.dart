import 'dart:async';

import 'package:flutter/scheduler.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';

enum InteractiveWorkPriority { userVisible, normal, maintenance }

/// Keeps non-essential work out of active interaction and backgrounded windows.
class InteractiveWorkGate {
  InteractiveWorkGate._();

  @visibleForTesting
  InteractiveWorkGate.forTesting();

  static final InteractiveWorkGate instance = InteractiveWorkGate._();

  DateTime _lastInteraction = DateTime.fromMillisecondsSinceEpoch(0);
  final List<_PendingIdleWork> _pending = <_PendingIdleWork>[];
  bool _draining = false;
  bool _windowFocused = true;
  Completer<void>? _stateSignal;

  void markInteraction() {
    // Recording the timestamp is O(1) and avoids waking the idle queue on every
    // 120-240Hz pointer move. Pending timers re-check `_lastInteraction` when
    // they fire and reschedule once for the remaining quiet window.
    _lastInteraction = DateTime.now();
  }

  /// Returns whether at least [quietPeriod] has elapsed since the last recorded
  /// user interaction.
  bool isQuietFor(Duration quietPeriod) =>
      DateTime.now().difference(_lastInteraction) >= quietPeriod;

  void setWindowFocused(bool isFocused) {
    _windowFocused = isFocused;
    if (isFocused) _lastInteraction = DateTime.now();
    _signalStateChanged();
  }

  void _signalStateChanged() {
    final signal = _stateSignal;
    if (signal != null && !signal.isCompleted) {
      signal.complete();
    }
    _stateSignal = null;
  }

  /// Waits until [_signalStateChanged] fires or [timeout] elapses.
  /// Always cancels its [Timer] when woken early so no zombie timers accumulate.
  Future<void> _waitForSignal({Duration? timeout}) async {
    final signal = Completer<void>();
    _stateSignal = signal;
    Timer? timer;
    if (timeout != null) {
      timer = Timer(timeout, () {
        if (!signal.isCompleted) signal.complete();
      });
    }
    try {
      await signal.future;
    } finally {
      timer?.cancel();
      if (identical(_stateSignal, signal)) _stateSignal = null;
    }
  }

  /// Admits one task at a time after its delay and a genuine interaction-free
  /// period. Tasks are ordered by readiness and priority rather than by caller
  /// registration order.
  Future<void> runWhenIdle({
    Duration minimumDelay = Duration.zero,
    Duration quietPeriod = const Duration(seconds: 2),
    Duration pollInterval = const Duration(milliseconds: 200),
    InteractiveWorkPriority priority = InteractiveWorkPriority.normal,
    required Future<void> Function() action,
  }) {
    final work = _PendingIdleWork(
      notBefore: DateTime.now().add(minimumDelay),
      quietPeriod: quietPeriod,
      pollInterval: pollInterval,
      priority: priority,
      action: action,
    );
    _pending.add(work);
    _signalStateChanged();
    unawaited(_drain());
    return work.completer.future;
  }

  Future<void> _drain() async {
    if (_draining) return;
    _draining = true;
    try {
      while (_pending.isNotEmpty) {
        final now = DateTime.now();
        _pending.sort((a, b) => _eligibleAt(a).compareTo(_eligibleAt(b)));
        final remaining = _eligibleAt(_pending.first).difference(now);
        if (remaining > Duration.zero) {
          await _waitForSignal(timeout: remaining);
          continue;
        }

        final pollInterval = _pending
            .map((work) => work.pollInterval)
            .reduce((a, b) => a < b ? a : b);
        await waitForIdle(
          quietPeriod: Duration.zero,
          pollInterval: pollInterval,
        );

        final selectionTime = DateTime.now();
        final ready =
            _pending
                .where((work) => !_eligibleAt(work).isAfter(selectionTime))
                .toList()
              ..sort((a, b) {
                final priorityOrder = a.priority.index.compareTo(
                  b.priority.index,
                );
                if (priorityOrder != 0) return priorityOrder;
                return _eligibleAt(a).compareTo(_eligibleAt(b));
              });
        if (ready.isEmpty) continue;
        final work = ready.first;
        _pending.remove(work);
        try {
          await work.action();
          work.completer.complete();
        } catch (error, stackTrace) {
          work.completer.completeError(error, stackTrace);
        }
      }
    } finally {
      _draining = false;
      if (_pending.isNotEmpty) unawaited(_drain());
    }
  }

  DateTime _eligibleAt(_PendingIdleWork work) {
    final quietAt = _lastInteraction.add(work.quietPeriod);
    return quietAt.isAfter(work.notBefore) ? quietAt : work.notBefore;
  }

  Future<void> waitForIdle({
    Duration quietPeriod = const Duration(seconds: 2),
    Duration pollInterval = const Duration(milliseconds: 200),
  }) async {
    final observer = _GateLifecycleObserver(_signalStateChanged);
    WidgetsBinding.instance.addObserver(observer);
    try {
      while (true) {
        final lifecycle = WidgetsBinding.instance.lifecycleState;
        final isForeground =
            lifecycle == null || lifecycle == AppLifecycleState.resumed;
        final elapsedSinceInteraction = DateTime.now().difference(
          _lastInteraction,
        );
        final hasBeenQuiet = elapsedSinceInteraction >= quietPeriod;
        final schedulerIdle =
            SchedulerBinding.instance.transientCallbackCount == 0;
        if (isForeground && _windowFocused && hasBeenQuiet && schedulerIdle) {
          return;
        }
        // Sleep without any polling timer while backgrounded or unfocused;
        // lifecycle / focus callbacks wake this loop immediately.
        if (!isForeground || !_windowFocused) {
          await _waitForSignal();
          continue;
        }
        if (!hasBeenQuiet) {
          final wait = quietPeriod - elapsedSinceInteraction;
          await _waitForSignal(
            timeout: wait > Duration.zero ? wait : pollInterval,
          );
          continue;
        }
        await _waitForSignal(timeout: pollInterval);
      }
    } finally {
      WidgetsBinding.instance.removeObserver(observer);
    }
  }
}

class _GateLifecycleObserver with WidgetsBindingObserver {
  _GateLifecycleObserver(this._onResume);

  final VoidCallback _onResume;

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) {
      _onResume();
    }
  }
}

class _PendingIdleWork {
  _PendingIdleWork({
    required this.notBefore,
    required this.quietPeriod,
    required this.pollInterval,
    required this.priority,
    required this.action,
  });

  final DateTime notBefore;
  final Duration quietPeriod;
  final Duration pollInterval;
  final InteractiveWorkPriority priority;
  final Future<void> Function() action;
  final Completer<void> completer = Completer<void>();
}

/// Records pointer, scroll, and keyboard activity at the application boundary.
class InteractiveActivityObserver extends StatefulWidget {
  const InteractiveActivityObserver({super.key, required this.child});

  final Widget child;

  @override
  State<InteractiveActivityObserver> createState() =>
      _InteractiveActivityObserverState();
}

class _InteractiveActivityObserverState
    extends State<InteractiveActivityObserver>
    with WidgetsBindingObserver {
  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    HardwareKeyboard.instance.addHandler(_handleKeyEvent);
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) {
      InteractiveWorkGate.instance.markInteraction();
    }
  }

  bool _handleKeyEvent(KeyEvent event) {
    InteractiveWorkGate.instance.markInteraction();
    return false;
  }

  void _markPointerActivity(PointerEvent event) {
    InteractiveWorkGate.instance.markInteraction();
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    HardwareKeyboard.instance.removeHandler(_handleKeyEvent);
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return Listener(
      onPointerDown: _markPointerActivity,
      onPointerMove: _markPointerActivity,
      onPointerSignal: _markPointerActivity,
      child: widget.child,
    );
  }
}
