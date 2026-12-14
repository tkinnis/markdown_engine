import 'dart:math' as math;

import 'package:flutter/foundation.dart' show immutable;

/// A table cell that spans two or more columns, as the automatic column
/// layout reads it.
///
/// [anchoredColumns] holds one flag for each column the cell covers, in
/// order from [firstColumn]: a column is anchored when at least one
/// single-column cell sits in it. Every spanning cell over a column must
/// carry the same flag for it, which [resolveAutoTableColumnWidths] asserts.
@immutable
final class SpanningCell {
  /// Creates a [SpanningCell] covering [columnCount] columns from
  /// [firstColumn].
  const SpanningCell({
    required this.firstColumn,
    required this.columnCount,
    required this.minContentWidth,
    required this.maxContentWidth,
    required this.anchoredColumns,
  }) : assert(firstColumn >= 0),
       assert(columnCount >= 2),
       assert(minContentWidth >= 0),
       assert(maxContentWidth >= 0);

  /// The first column the cell covers, in logical order.
  final int firstColumn;

  /// How many columns the cell covers, at least 2.
  final int columnCount;

  /// The cell's min-content width: its widest unbreakable run.
  final double minContentWidth;

  /// The cell's max-content width: its width with no line broken.
  final double maxContentWidth;

  /// Whether each covered column is anchored by a single-column cell, one
  /// flag per column from [firstColumn].
  final List<bool> anchoredColumns;
}

/// The column widths of a table under automatic table layout, the one
/// column rule for every table path.
///
/// [columnMin] and [columnMax] hold each column's min-content and
/// max-content widths from its single-column cells, with the table's
/// minimum column width already folded in: a column's min is the larger of
/// that floor and its widest cell's min-content width, and a column with no
/// single-column cell has the floor as both its min and its max. A column's
/// max below its min is raised to the min.
///
/// Each cell in [spanning] then widens the columns it covers, in ascending
/// span order (cells of equal span in the order given): first its
/// min-content width against the columns' mins, then, in a second pass, its
/// max-content width against their maxes. Where the cell is wider than the
/// columns it covers, the excess goes in equal shares to the unanchored
/// columns among them when some but not all are unanchored, and to every
/// covered column otherwise. After both passes each column's max is raised
/// to its min.
///
/// The widths then follow the automatic table layout of CSS:
///
/// * when the maxes fit in [available] (an infinite [available] always
///   fits), each column takes its max-content width;
/// * when the mins reach [available], each column takes its min-content
///   width, and the table is wider than [available] and scrolls;
/// * between the two, one shared `t = (available − Σmin) / (Σmax − Σmin)`
///   gives every column but the last `min + t · (max − min)`, and the last
///   column, in logical order, takes what remains of [available]; any
///   rounding step by which the widths summed in order pass [available] is
///   then taken off the columns from the last backward, so that sum never
///   passes [available] in floating point.
///
/// When [minTotal] is more than the widths' sum (a parent forcing a width),
/// the excess goes to the columns in proportion to their maxes, or equally
/// when every max is 0.
///
/// An [available] of 0 reads the resolved mins (the table's min-content
/// width is their sum), and an infinite [available] reads the resolved maxes
/// (its max-content width). The returned list is new; the arguments are not
/// changed.
List<double> resolveAutoTableColumnWidths({
  required List<double> columnMin,
  required List<double> columnMax,
  required List<SpanningCell> spanning,
  required double available,
  double minTotal = 0,
}) {
  assert(columnMin.length == columnMax.length);
  final int count = columnMin.length;
  if (count == 0) {
    return <double>[];
  }
  assert(_anchoredFlagsAgree(spanning, count));
  final List<double> mins = List<double>.of(columnMin);
  final List<double> maxes = List<double>.of(columnMax);
  _raiseMaxesToMins(mins, maxes);

  if (spanning.isNotEmpty) {
    final List<int> order = List<int>.generate(spanning.length, (int i) => i);
    order.sort((int a, int b) {
      final int bySpan = spanning[a].columnCount.compareTo(
        spanning[b].columnCount,
      );
      return bySpan != 0 ? bySpan : a.compareTo(b);
    });
    for (final int i in order) {
      _distributeSpanExcess(mins, spanning[i], spanning[i].minContentWidth);
    }
    for (final int i in order) {
      _distributeSpanExcess(maxes, spanning[i], spanning[i].maxContentWidth);
    }
    _raiseMaxesToMins(mins, maxes);
  }

  double minSum = 0.0;
  double maxSum = 0.0;
  for (int c = 0; c < count; c++) {
    minSum += mins[c];
    maxSum += maxes[c];
  }

  final List<double> widths;
  if (maxSum <= available) {
    widths = maxes;
  } else if (minSum >= available) {
    widths = mins;
  } else {
    final double t = (available - minSum) / (maxSum - minSum);
    widths = List<double>.filled(count, 0.0);
    double others = 0.0;
    for (int c = 0; c < count - 1; c++) {
      final double w = mins[c] + t * (maxes[c] - mins[c]);
      widths[c] = w;
      others += w;
    }
    widths[count - 1] = math.max(0.0, available - others);
    _trimRoundingOvershoot(widths, available);
  }

  final double total = _inOrderSum(widths);
  if (minTotal > total) {
    final double excess = minTotal - total;
    for (int c = 0; c < count; c++) {
      widths[c] += maxSum > 0.0 ? excess * maxes[c] / maxSum : excess / count;
    }
  }
  return widths;
}

/// Takes the rounding overshoot of the in-order sum of [widths] off the
/// columns with width, from the last backward, until the sum is at most
/// [available].
///
/// `available − Σothers` for the last column does not hold the sum to
/// [available] alone: adding it back to the others rounds, and when the
/// last column is 0 the others by themselves can round past [available].
/// Each overshoot is a rounding step; a column the step does not move (half
/// a unit in its last place rounds back) takes twice the step, so every
/// pass lowers a width or moves to the column before it.
void _trimRoundingOvershoot(List<double> widths, double available) {
  double total = _inOrderSum(widths);
  int c = widths.length - 1;
  while (total > available && c >= 0) {
    final double w = widths[c];
    if (w <= 0.0) {
      c--;
      continue;
    }
    double step = total - available;
    double trimmed = math.max(0.0, w - step);
    while (trimmed == w) {
      step *= 2;
      trimmed = math.max(0.0, w - step);
    }
    widths[c] = trimmed;
    total = _inOrderSum(widths);
  }
}

double _inOrderSum(List<double> widths) {
  double total = 0.0;
  for (final double w in widths) {
    total += w;
  }
  return total;
}

/// Whether every spanning cell over a column carries the same anchored flag
/// for it.
bool _anchoredFlagsAgree(List<SpanningCell> spanning, int count) {
  final List<bool?> anchored = List<bool?>.filled(count, null);
  for (final SpanningCell cell in spanning) {
    for (int k = 0; k < cell.anchoredColumns.length; k++) {
      final int c = cell.firstColumn + k;
      if (c >= count) {
        return false;
      }
      final bool? seen = anchored[c];
      if (seen != null && seen != cell.anchoredColumns[k]) {
        return false;
      }
      anchored[c] = cell.anchoredColumns[k];
    }
  }
  return true;
}

void _raiseMaxesToMins(List<double> mins, List<double> maxes) {
  for (int c = 0; c < mins.length; c++) {
    if (maxes[c] < mins[c]) {
      maxes[c] = mins[c];
    }
  }
}

/// Widens the columns [cell] covers in [widths] until they sum to at least
/// [cellWidth]: the excess in equal shares to the unanchored covered columns
/// when some but not all are unanchored, and to every covered column
/// otherwise.
void _distributeSpanExcess(
  List<double> widths,
  SpanningCell cell,
  double cellWidth,
) {
  final int first = cell.firstColumn;
  final int span = cell.columnCount;
  assert(cell.anchoredColumns.length == span);
  assert(first + span <= widths.length);
  double current = 0.0;
  int unanchored = 0;
  for (int k = 0; k < span; k++) {
    current += widths[first + k];
    if (!cell.anchoredColumns[k]) {
      unanchored++;
    }
  }
  if (cellWidth <= current) {
    return;
  }
  final double excess = cellWidth - current;
  if (unanchored > 0 && unanchored < span) {
    final double add = excess / unanchored;
    for (int k = 0; k < span; k++) {
      if (!cell.anchoredColumns[k]) {
        widths[first + k] += add;
      }
    }
  } else {
    final double add = excess / span;
    for (int k = 0; k < span; k++) {
      widths[first + k] += add;
    }
  }
}
