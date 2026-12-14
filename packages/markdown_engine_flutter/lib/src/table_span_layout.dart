import 'package:flutter/rendering.dart';
import 'package:flutter/widgets.dart';

import 'theme.dart' show themeDrawsLine;

/// Placement metadata for a single active cell inside [MarkdownSpanTable].
@immutable
final class MarkdownSpanTableCell {
  /// Creates a [MarkdownSpanTableCell].
  const MarkdownSpanTableCell({
    required this.row,
    required this.column,
    required this.colspan,
    required this.child,
  }) : assert(row >= 0),
       assert(column >= 0),
       assert(colspan >= 1);

  /// Zero-based row index (including the header row when present).
  final int row;

  /// Zero-based starting column index.
  final int column;

  /// Number of columns spanned by this cell.
  final int colspan;

  /// Cell subtree widget.
  final Widget child;
}

final class _SpanTableParentData extends ContainerBoxParentData<RenderBox> {
  int row = 0;
  int column = 0;
  int colspan = 1;
}

final class _SpanTableCellSlot extends ParentDataWidget<_SpanTableParentData> {
  const _SpanTableCellSlot({
    required this.row,
    required this.column,
    required this.colspan,
    required super.child,
  });

  final int row;
  final int column;
  final int colspan;

  @override
  void applyParentData(RenderObject renderObject) {
    final _SpanTableParentData pd =
        renderObject.parentData! as _SpanTableParentData;
    if (pd.row != row || pd.column != column || pd.colspan != colspan) {
      pd.row = row;
      pd.column = column;
      pd.colspan = colspan;
      final RenderObject? parent = renderObject.parent;
      if (parent is RenderObject) {
        parent.markNeedsLayout();
      }
    }
  }

  @override
  Type get debugTypicalAncestorWidgetClass => MarkdownSpanTable;
}

/// Multi-column table layout supporting HTML `colspan` cells with per-row
/// interior vertical border omission and all-spanning-column width
/// distribution.
final class MarkdownSpanTable extends MultiChildRenderObjectWidget {
  /// Creates a [MarkdownSpanTable].
  MarkdownSpanTable({
    super.key,
    required this.columnCount,
    required this.rowCount,
    required this.hasHeaderRow,
    required this.textDirection,
    required this.minColumnWidth,
    required this.maxCellWidth,
    required this.borderColor,
    required this.borderWidth,
    required this.borderRadius,
    required this.headerBackground,
    required this.stripeBackground,
    required List<MarkdownSpanTableCell> cells,
  }) : super(
         children: <Widget>[
           for (final MarkdownSpanTableCell cell in cells)
             _SpanTableCellSlot(
               row: cell.row,
               column: cell.column,
               colspan: cell.colspan,
               child: cell.child,
             ),
         ],
       );

  /// Total number of logical columns in the table grid.
  final int columnCount;

  /// Total number of logical rows (including the header row when present).
  final int rowCount;

  /// Whether row `0` is a promoted header row painted with [headerBackground].
  final bool hasHeaderRow;

  /// Direction determining column visual order (`ltr` left-to-right, `rtl`
  /// right-to-left).
  final TextDirection textDirection;

  /// Minimum width reserved for each column, including unanchored columns.
  final double minColumnWidth;

  /// Maximum natural width contribution per single column before wrapping.
  final double maxCellWidth;

  /// Color of outer and interior grid borders.
  final Color borderColor;

  /// Stroke width of outer and interior grid borders.
  final double borderWidth;

  /// Corner radius of the outer table border and row-background clip.
  final double borderRadius;

  /// Optional background fill painted behind row `0` when [hasHeaderRow] is
  /// `true`.
  final Color? headerBackground;

  /// Optional zebra stripe background fill painted behind odd body rows.
  final Color? stripeBackground;

  @override
  RenderMarkdownSpanTable createRenderObject(BuildContext context) {
    return RenderMarkdownSpanTable(
      columnCount: columnCount,
      rowCount: rowCount,
      hasHeaderRow: hasHeaderRow,
      textDirection: textDirection,
      minColumnWidth: minColumnWidth,
      maxCellWidth: maxCellWidth,
      borderColor: borderColor,
      borderWidth: borderWidth,
      borderRadius: borderRadius,
      headerBackground: headerBackground,
      stripeBackground: stripeBackground,
    );
  }

  @override
  void updateRenderObject(
    BuildContext context,
    RenderMarkdownSpanTable renderObject,
  ) {
    renderObject
      ..columnCount = columnCount
      ..rowCount = rowCount
      ..hasHeaderRow = hasHeaderRow
      ..textDirection = textDirection
      ..minColumnWidth = minColumnWidth
      ..maxCellWidth = maxCellWidth
      ..borderColor = borderColor
      ..borderWidth = borderWidth
      ..borderRadius = borderRadius
      ..headerBackground = headerBackground
      ..stripeBackground = stripeBackground;
  }
}

/// Render object implementing two-pass column-width distribution and per-row
/// border omission for [MarkdownSpanTable].
final class RenderMarkdownSpanTable extends RenderBox
    with
        ContainerRenderObjectMixin<RenderBox, _SpanTableParentData>,
        RenderBoxContainerDefaultsMixin<RenderBox, _SpanTableParentData> {
  /// Creates a [RenderMarkdownSpanTable].
  RenderMarkdownSpanTable({
    required int columnCount,
    required int rowCount,
    required bool hasHeaderRow,
    required TextDirection textDirection,
    required double minColumnWidth,
    required double maxCellWidth,
    required Color borderColor,
    required double borderWidth,
    required double borderRadius,
    required Color? headerBackground,
    required Color? stripeBackground,
    // ignore: prefer_initializing_formals
  }) : _columnCount = columnCount,
       // ignore: prefer_initializing_formals
       _rowCount = rowCount,
       // ignore: prefer_initializing_formals
       _hasHeaderRow = hasHeaderRow,
       // ignore: prefer_initializing_formals
       _textDirection = textDirection,
       // ignore: prefer_initializing_formals
       _minColumnWidth = minColumnWidth,
       // ignore: prefer_initializing_formals
       _maxCellWidth = maxCellWidth,
       // ignore: prefer_initializing_formals
       _borderColor = borderColor,
       // ignore: prefer_initializing_formals
       _borderWidth = borderWidth,
       // ignore: prefer_initializing_formals
       _borderRadius = borderRadius,
       // ignore: prefer_initializing_formals
       _headerBackground = headerBackground,
       // ignore: prefer_initializing_formals
       _stripeBackground = stripeBackground;

  int _columnCount;
  int _rowCount;
  bool _hasHeaderRow;
  TextDirection _textDirection;
  double _minColumnWidth;
  double _maxCellWidth;
  Color _borderColor;
  double _borderWidth;
  double _borderRadius;
  Color? _headerBackground;
  Color? _stripeBackground;

  List<double> _colWidths = const <double>[];
  List<double> _colStarts = const <double>[];
  List<double> _colEnds = const <double>[];
  List<double> _rowHeights = const <double>[];
  List<double> _rowTops = const <double>[];
  List<List<bool>> _skipVerticalBorder = const <List<bool>>[];

  /// Number of columns in the grid.
  int get columnCount => _columnCount;
  set columnCount(int value) {
    if (_columnCount == value) {
      return;
    }
    _columnCount = value;
    markNeedsLayout();
  }

  /// Number of rows in the grid.
  int get rowCount => _rowCount;
  set rowCount(int value) {
    if (_rowCount == value) {
      return;
    }
    _rowCount = value;
    markNeedsLayout();
  }

  /// Whether row `0` is a promoted header row.
  bool get hasHeaderRow => _hasHeaderRow;
  set hasHeaderRow(bool value) {
    if (_hasHeaderRow == value) {
      return;
    }
    _hasHeaderRow = value;
    markNeedsPaint();
  }

  /// Text direction controlling column visual ordering.
  TextDirection get textDirection => _textDirection;
  set textDirection(TextDirection value) {
    if (_textDirection == value) {
      return;
    }
    _textDirection = value;
    markNeedsLayout();
  }

  /// Minimum column width floor.
  double get minColumnWidth => _minColumnWidth;
  set minColumnWidth(double value) {
    if (_minColumnWidth == value) {
      return;
    }
    _minColumnWidth = value;
    markNeedsLayout();
  }

  /// Maximum per-column intrinsic cell width cap.
  double get maxCellWidth => _maxCellWidth;
  set maxCellWidth(double value) {
    if (_maxCellWidth == value) {
      return;
    }
    _maxCellWidth = value;
    markNeedsLayout();
  }

  /// Border stroke color.
  Color get borderColor => _borderColor;
  set borderColor(Color value) {
    if (_borderColor == value) {
      return;
    }
    _borderColor = value;
    markNeedsPaint();
  }

  /// Border stroke width.
  double get borderWidth => _borderWidth;
  set borderWidth(double value) {
    if (_borderWidth == value) {
      return;
    }
    _borderWidth = value;
    markNeedsPaint();
  }

  /// Outer table corner radius.
  double get borderRadius => _borderRadius;
  set borderRadius(double value) {
    if (_borderRadius == value) {
      return;
    }
    _borderRadius = value;
    markNeedsPaint();
  }

  /// Optional header row background fill.
  Color? get headerBackground => _headerBackground;
  set headerBackground(Color? value) {
    if (_headerBackground == value) {
      return;
    }
    _headerBackground = value;
    markNeedsPaint();
  }

  /// Optional odd body row stripe fill.
  Color? get stripeBackground => _stripeBackground;
  set stripeBackground(Color? value) {
    if (_stripeBackground == value) {
      return;
    }
    _stripeBackground = value;
    markNeedsPaint();
  }

  /// Resolved widths of every column from the most recent layout pass.
  @visibleForTesting
  List<double> get debugColumnWidths => List<double>.unmodifiable(_colWidths);

  /// Whether an interior vertical border is painted in [row] between column
  /// [afterColumn] and column `afterColumn + 1`.
  @visibleForTesting
  bool debugHasInteriorVerticalBorder(int row, int afterColumn) {
    if (row < 0 ||
        row >= _skipVerticalBorder.length ||
        afterColumn < 0 ||
        afterColumn >= _skipVerticalBorder[row].length) {
      return false;
    }
    return !_skipVerticalBorder[row][afterColumn];
  }

  @override
  void setupParentData(RenderBox child) {
    if (child.parentData is! _SpanTableParentData) {
      child.parentData = _SpanTableParentData();
    }
  }

  List<double> _computeColumnWidths({double? minTotal, double? maxTotal}) {
    if (_columnCount <= 0) {
      return const <double>[];
    }
    final List<double> colWidths = List<double>.filled(_columnCount, 0.0);
    final List<bool> anchored = List<bool>.filled(_columnCount, false);
    final List<({RenderBox box, int col, int span})> spanning =
        <({RenderBox box, int col, int span})>[];

    // Pass 1: anchor columns from colspan == 1 cells.
    RenderBox? child = firstChild;
    while (child != null) {
      final _SpanTableParentData pd = child.parentData! as _SpanTableParentData;
      final int col = pd.column;
      if (col >= 0 && col < _columnCount && pd.row >= 0 && pd.row < _rowCount) {
        final int span = pd.colspan.clamp(1, _columnCount - col);
        if (span == 1) {
          final double w = child
              .getMaxIntrinsicWidth(double.infinity)
              .clamp(_minColumnWidth, _maxCellWidth)
              .toDouble();
          if (w > colWidths[col]) {
            colWidths[col] = w;
          }
          anchored[col] = true;
        } else {
          spanning.add((box: child, col: col, span: span));
        }
      }
      child = pd.nextSibling;
    }

    // Floor unanchored columns so no all-spanning column collapses to 0.
    for (int c = 0; c < _columnCount; c++) {
      if (!anchored[c]) {
        colWidths[c] = _minColumnWidth;
      }
    }

    // Pass 2: distribute excess width of spanning cells in ascending span order.
    if (spanning.length > 1) {
      spanning.sort(
        (
          ({RenderBox box, int col, int span}) a,
          ({RenderBox box, int col, int span}) b,
        ) => a.span.compareTo(b.span),
      );
    }
    for (int i = 0; i < spanning.length; i++) {
      final ({RenderBox box, int col, int span}) cell = spanning[i];
      final int c = cell.col;
      final int span = cell.span;
      final double spanW = cell.box
          .getMaxIntrinsicWidth(double.infinity)
          .clamp(_minColumnWidth * span, _maxCellWidth * span)
          .toDouble();
      double currentSum = 0.0;
      int unanchoredInSpan = 0;
      for (int k = c; k < c + span; k++) {
        currentSum += colWidths[k];
        if (!anchored[k]) {
          unanchoredInSpan++;
        }
      }
      if (spanW > currentSum) {
        final double excess = spanW - currentSum;
        if (unanchoredInSpan > 0 && unanchoredInSpan < span) {
          final double add = excess / unanchoredInSpan;
          for (int k = c; k < c + span; k++) {
            if (!anchored[k]) {
              colWidths[k] += add;
            }
          }
        } else {
          final double add = excess / span;
          for (int k = c; k < c + span; k++) {
            colWidths[k] += add;
          }
        }
      }
    }

    double total = 0.0;
    for (int c = 0; c < _columnCount; c++) {
      total += colWidths[c];
    }
    if (total > 0.0) {
      if (maxTotal != null && maxTotal.isFinite && total > maxTotal) {
        final double scale = maxTotal / total;
        for (int c = 0; c < _columnCount; c++) {
          colWidths[c] *= scale;
        }
      } else if (minTotal != null && total < minTotal) {
        final double scale = minTotal / total;
        for (int c = 0; c < _columnCount; c++) {
          colWidths[c] *= scale;
        }
      }
    }
    return colWidths;
  }

  double _sumRange(List<double> widths, int start, int span) {
    double sum = 0.0;
    final int end = start + span;
    for (int k = start; k < end; k++) {
      sum += widths[k];
    }
    return sum;
  }

  @override
  double computeMinIntrinsicWidth(double height) {
    final List<double> widths = _computeColumnWidths();
    double sum = 0.0;
    for (int c = 0; c < widths.length; c++) {
      sum += widths[c];
    }
    return sum;
  }

  @override
  double computeMaxIntrinsicWidth(double height) =>
      computeMinIntrinsicWidth(height);

  @override
  double computeMinIntrinsicHeight(double width) {
    if (_columnCount <= 0 || _rowCount <= 0) {
      return 0.0;
    }
    final List<double> widths = _computeColumnWidths(
      maxTotal: width.isFinite ? width : null,
    );
    final List<double> rowHeights = List<double>.filled(_rowCount, 0.0);
    RenderBox? child = firstChild;
    while (child != null) {
      final _SpanTableParentData pd = child.parentData! as _SpanTableParentData;
      if (pd.row >= 0 &&
          pd.row < _rowCount &&
          pd.column >= 0 &&
          pd.column < _columnCount) {
        final int span = pd.colspan.clamp(1, _columnCount - pd.column);
        final double cellW = _sumRange(widths, pd.column, span);
        final double h = child.getMaxIntrinsicHeight(cellW);
        if (h > rowHeights[pd.row]) {
          rowHeights[pd.row] = h;
        }
      }
      child = pd.nextSibling;
    }
    double total = 0.0;
    for (int r = 0; r < rowHeights.length; r++) {
      total += rowHeights[r];
    }
    return total;
  }

  @override
  double computeMaxIntrinsicHeight(double width) =>
      computeMinIntrinsicHeight(width);

  @override
  Size computeDryLayout(BoxConstraints constraints) {
    if (_columnCount <= 0 || _rowCount <= 0) {
      return constraints.constrain(Size.zero);
    }
    final List<double> widths = _computeColumnWidths(
      minTotal: constraints.minWidth,
      maxTotal: constraints.maxWidth,
    );
    double totalWidth = 0.0;
    for (int c = 0; c < widths.length; c++) {
      totalWidth += widths[c];
    }
    final List<double> rowHeights = List<double>.filled(_rowCount, 0.0);
    RenderBox? child = firstChild;
    while (child != null) {
      final _SpanTableParentData pd = child.parentData! as _SpanTableParentData;
      if (pd.row >= 0 &&
          pd.row < _rowCount &&
          pd.column >= 0 &&
          pd.column < _columnCount) {
        final int span = pd.colspan.clamp(1, _columnCount - pd.column);
        final double cellW = _sumRange(widths, pd.column, span);
        final double h = child
            .getDryLayout(BoxConstraints.tightFor(width: cellW))
            .height;
        if (h > rowHeights[pd.row]) {
          rowHeights[pd.row] = h;
        }
      }
      child = pd.nextSibling;
    }
    double totalHeight = 0.0;
    for (int r = 0; r < rowHeights.length; r++) {
      totalHeight += rowHeights[r];
    }
    return constraints.constrain(Size(totalWidth, totalHeight));
  }

  @override
  void performLayout() {
    if (_columnCount <= 0 || _rowCount <= 0) {
      _colWidths = const <double>[];
      _colStarts = const <double>[];
      _colEnds = const <double>[];
      _rowHeights = const <double>[];
      _rowTops = const <double>[];
      _skipVerticalBorder = const <List<bool>>[];
      size = constraints.constrain(Size.zero);
      return;
    }

    final List<double> colWidths = _computeColumnWidths(
      minTotal: constraints.minWidth,
      maxTotal: constraints.maxWidth,
    );
    double totalWidth = 0.0;
    for (int c = 0; c < _columnCount; c++) {
      totalWidth += colWidths[c];
    }

    final List<double> colStarts = List<double>.filled(_columnCount, 0.0);
    final List<double> colEnds = List<double>.filled(_columnCount, 0.0);
    double ltrX = 0.0;
    double rtlX = totalWidth;
    for (int c = 0; c < _columnCount; c++) {
      colStarts[c] = ltrX;
      ltrX += colWidths[c];
      colEnds[c] = rtlX;
      rtlX -= colWidths[c];
    }

    final List<double> rowHeights = List<double>.filled(_rowCount, 0.0);
    final int dividerCols = _columnCount > 1 ? _columnCount - 1 : 0;
    final List<List<bool>> skipVerticalBorder = List<List<bool>>.generate(
      _rowCount,
      (_) => List<bool>.filled(dividerCols, false),
    );

    RenderBox? child = firstChild;
    while (child != null) {
      final _SpanTableParentData pd = child.parentData! as _SpanTableParentData;
      final int row = pd.row;
      final int col = pd.column;
      if (row >= 0 && row < _rowCount && col >= 0 && col < _columnCount) {
        final int span = pd.colspan.clamp(1, _columnCount - col);
        final double cellW = _sumRange(colWidths, col, span);
        child.layout(
          BoxConstraints.tightFor(width: cellW),
          parentUsesSize: true,
        );
        if (child.size.height > rowHeights[row]) {
          rowHeights[row] = child.size.height;
        }
        for (int k = col; k < col + span - 1; k++) {
          skipVerticalBorder[row][k] = true;
        }
      } else {
        child.layout(BoxConstraints.tight(Size.zero), parentUsesSize: true);
      }
      child = pd.nextSibling;
    }

    final List<double> rowTops = List<double>.filled(_rowCount, 0.0);
    double y = 0.0;
    for (int r = 0; r < _rowCount; r++) {
      rowTops[r] = y;
      y += rowHeights[r];
    }
    final double totalHeight = y;

    final bool isRtl = _textDirection == TextDirection.rtl;
    child = firstChild;
    while (child != null) {
      final _SpanTableParentData pd = child.parentData! as _SpanTableParentData;
      final int row = pd.row;
      final int col = pd.column;
      if (row >= 0 && row < _rowCount && col >= 0 && col < _columnCount) {
        final double dx = isRtl
            ? colEnds[col] - child.size.width
            : colStarts[col];
        final double dy =
            rowTops[row] + (rowHeights[row] - child.size.height) * 0.5;
        pd.offset = Offset(dx, dy);
      } else {
        pd.offset = Offset.zero;
      }
      child = pd.nextSibling;
    }

    _colWidths = colWidths;
    _colStarts = colStarts;
    _colEnds = colEnds;
    _rowHeights = rowHeights;
    _rowTops = rowTops;
    _skipVerticalBorder = skipVerticalBorder;
    size = constraints.constrain(Size(totalWidth, totalHeight));
  }

  @override
  double? computeDistanceToActualBaseline(TextBaseline baseline) =>
      defaultComputeDistanceToFirstActualBaseline(baseline);

  @override
  bool hitTestChildren(BoxHitTestResult result, {required Offset position}) =>
      defaultHitTestChildren(result, position: position);

  @override
  void paint(PaintingContext context, Offset offset) {
    if (_columnCount <= 0 || _rowCount <= 0 || size.isEmpty) {
      return;
    }
    final Rect tableRect = offset & size;
    final bool hasRadius = _borderRadius > 0.0;
    final RRect? outerRRect = hasRadius
        ? RRect.fromRectAndRadius(tableRect, Radius.circular(_borderRadius))
        : null;

    // 1. Row backgrounds clipped inside outer corner radius.
    final bool hasHeaderFill = _hasHeaderRow && _headerBackground != null;
    final bool hasStripeFill = _stripeBackground != null;
    if (hasHeaderFill || hasStripeFill) {
      final Canvas bgCanvas = context.canvas;
      if (outerRRect != null) {
        bgCanvas.save();
        bgCanvas.clipRRect(outerRRect);
      }
      if (hasHeaderFill) {
        final Paint headerPaint = Paint()..color = _headerBackground!;
        bgCanvas.drawRect(
          Rect.fromLTWH(
            offset.dx,
            offset.dy + _rowTops[0],
            size.width,
            _rowHeights[0],
          ),
          headerPaint,
        );
      }
      if (hasStripeFill) {
        final Paint stripePaint = Paint()..color = _stripeBackground!;
        final int firstBody = _hasHeaderRow ? 1 : 0;
        for (int r = firstBody; r < _rowCount; r++) {
          final int bodyIndex = r - firstBody;
          if (bodyIndex.isOdd) {
            bgCanvas.drawRect(
              Rect.fromLTWH(
                offset.dx,
                offset.dy + _rowTops[r],
                size.width,
                _rowHeights[r],
              ),
              stripePaint,
            );
          }
        }
      }
      if (outerRRect != null) {
        bgCanvas.restore();
      }
    }

    // 2. Cell subtrees. Painting a composited child (such as a RepaintBoundary
    // or a selected paragraph pushing handle LeaderLayers) stops the current
    // picture recorder and disposes the Canvas obtained above.
    defaultPaint(context, offset);

    // 3. Interior horizontal dividers, per-row vertical dividers, and outer
    // border on a fresh Canvas obtained after child painting.
    if (themeDrawsLine(_borderWidth)) {
      final Canvas borderCanvas = context.canvas;
      final Paint borderPaint = Paint()
        ..color = _borderColor
        ..strokeWidth = _borderWidth
        ..style = PaintingStyle.stroke;

      for (int r = 0; r < _rowCount - 1; r++) {
        final double dividerY = offset.dy + _rowTops[r + 1];
        borderCanvas.drawLine(
          Offset(offset.dx, dividerY),
          Offset(offset.dx + size.width, dividerY),
          borderPaint,
        );
      }

      if (_columnCount > 1) {
        final bool isRtl = _textDirection == TextDirection.rtl;
        for (int r = 0; r < _rowCount; r++) {
          final double rowTop = offset.dy + _rowTops[r];
          final double rowBottom = rowTop + _rowHeights[r];
          final List<bool> skipRow = _skipVerticalBorder[r];
          for (int c = 0; c < _columnCount - 1; c++) {
            if (!skipRow[c]) {
              final double dividerX =
                  offset.dx + (isRtl ? _colEnds[c + 1] : _colStarts[c + 1]);
              borderCanvas.drawLine(
                Offset(dividerX, rowTop),
                Offset(dividerX, rowBottom),
                borderPaint,
              );
            }
          }
        }
      }

      if (outerRRect != null) {
        borderCanvas.drawRRect(outerRRect, borderPaint);
      } else {
        borderCanvas.drawRect(tableRect, borderPaint);
      }
    }
  }
}
