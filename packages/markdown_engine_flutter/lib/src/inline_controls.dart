import 'package:flutter/foundation.dart' show immutable, listEquals;

import 'shifted_runs.dart' show ShiftedRun;

/// Package-internal metadata for an interactive or semantic inline control
/// covering a UTF-16 range `[start, end)` in a paragraph's layout text.
@immutable
final class InlineRunControl {
  /// Creates an [InlineRunControl].
  const InlineRunControl({
    required this.id,
    required this.start,
    required this.end,
  }) : assert(start >= 0),
       assert(end >= start);

  /// Stable identifier for this control within its paragraph.
  final String id;

  /// Inclusive UTF-16 start offset in paragraph layout text.
  final int start;

  /// Exclusive UTF-16 end offset in paragraph layout text.
  final int end;

  @override
  bool operator ==(Object other) {
    if (identical(this, other)) {
      return true;
    }
    return other is InlineRunControl &&
        other.id == id &&
        other.start == start &&
        other.end == end;
  }

  @override
  int get hashCode => Object.hash(id, start, end);

  @override
  String toString() => 'InlineRunControl($id, $start..$end)';
}

/// Per-paragraph metadata carrier holding layout-offset tables for vertically
/// shifted runs and inline controls.
@immutable
final class InlineRunTables {
  /// Creates an [InlineRunTables] carrier.
  const InlineRunTables({
    this.shiftedRuns = const <ShiftedRun>[],
    this.controls = const <InlineRunControl>[],
  });

  const InlineRunTables._(this.shiftedRuns, this.controls);

  /// Shared empty carrier with no shifted runs and no inline controls.
  static const InlineRunTables empty = InlineRunTables._(
    <ShiftedRun>[],
    <InlineRunControl>[],
  );

  /// Disjoint vertically shifted runs sorted by ascending [ShiftedRun.start].
  final List<ShiftedRun> shiftedRuns;

  /// Inline controls recorded in layout order.
  final List<InlineRunControl> controls;

  /// Whether both [shiftedRuns] and [controls] are empty.
  bool get isEmpty => shiftedRuns.isEmpty && controls.isEmpty;

  /// Whether either [shiftedRuns] or [controls] is non-empty.
  bool get isNotEmpty => !isEmpty;

  /// Returns whether [shiftedRuns] matches [other]'s [shiftedRuns]
  /// structurally, allowing shift-only updates to repaint and recompute
  /// shifted geometry without dirtying text layout.
  bool sameShifts(InlineRunTables other) =>
      identical(shiftedRuns, other.shiftedRuns) ||
      listEquals(shiftedRuns, other.shiftedRuns);

  @override
  bool operator ==(Object other) {
    if (identical(this, other)) {
      return true;
    }
    return other is InlineRunTables &&
        sameShifts(other) &&
        (identical(controls, other.controls) ||
            listEquals(controls, other.controls));
  }

  @override
  int get hashCode =>
      Object.hash(Object.hashAll(shiftedRuns), Object.hashAll(controls));
}
