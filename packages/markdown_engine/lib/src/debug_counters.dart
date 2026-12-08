/// The one mechanism behind the core's debug-build work counters.
///
/// A counted site adds to the counter of its kind inside an `assert`, so
/// release, profile and AOT builds never reach it. In a debug build the site
/// reads one field and checks it for null when no counter is installed.
library;

import 'dart:async' show Future;

/// A count of work steps that a [DebugCounterSlot] holds while it counts.
final class DebugStepCount {
  /// The steps counted so far.
  int count = 0;
}

/// The counter of one kind that is installed while a counting helper runs
/// its action, or null when none is.
///
/// [run] installs a counter for the synchronous extent of an action and
/// restores the counter it found afterwards, also when the action throws.
/// An inner [run] of the same slot therefore hides the outer counter while
/// it runs, and the outer counter resumes once it returns. Only work done
/// synchronously inside the action is counted: an action that returns a
/// [Future] fails an assertion, because work it defers to a microtask or a
/// timer would run after the counter is removed.
final class DebugCounterSlot<C extends Object> {
  /// The installed counter, or null when nothing is counted.
  C? current;

  /// Installs [counter], runs [action], restores the previous counter and
  /// returns the action's result.
  T run<T>(C counter, T Function() action) {
    final C? outer = current;
    current = counter;
    try {
      final T result = action();
      assert(
        result is! Future<Object?>,
        'A counted action must do its work synchronously.',
      );
      return result;
    } finally {
      current = outer;
    }
  }
}
