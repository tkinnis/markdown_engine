import 'dart:math' as math;

import 'package:flutter/rendering.dart';
import 'package:flutter/widgets.dart';

import 'find_highlight.dart' show MarkdownFillSource, markdownTableRowFill;
import 'table_auto_layout.dart' show SpanningCell, resolveAutoTableColumnWidths;
import 'theme.dart' show themeDrawsLine;

/// Placement metadata for a single active cell inside [MarkdownTable].
@immutable
final class MarkdownTableCell {
  /// Creates a [MarkdownTableCell].
  const MarkdownTableCell({
    required this.row,
    required this.column,
    required this.colspan,
    this.rowspan = 1,
    this.isHeader = false,
    required this.child,
  }) : assert(row >= 0),
       assert(column >= 0),
       assert(colspan >= 1),
       assert(rowspan >= 1);

  /// Zero-based starting row index (including the header row when present).
  final int row;

  /// Zero-based starting column index.
  final int column;

  /// Number of columns spanned by this cell.
  final int colspan;

  /// Number of rows spanned by this cell.
  final int rowspan;

  /// Whether this cell is a column header (`<th>` or promoted header row).
  final bool isHeader;

  /// Cell subtree widget.
  final Widget child;
}

final class _TableParentData extends ContainerBoxParentData<RenderBox> {
  int row = 0;
  int column = 0;
  int colspan = 1;
  int rowspan = 1;
}

final class _TableCellSlot extends ParentDataWidget<_TableParentData> {
  const _TableCellSlot({
    required this.row,
    required this.column,
    required this.colspan,
    required this.rowspan,
    required super.child,
  });

  final int row;
  final int column;
  final int colspan;
  final int rowspan;

  @override
  void applyParentData(RenderObject renderObject) {
    final _TableParentData pd = renderObject.parentData! as _TableParentData;
    if (pd.row != row ||
        pd.column != column ||
        pd.colspan != colspan ||
        pd.rowspan != rowspan) {
      pd.row = row;
      pd.column = column;
      pd.colspan = colspan;
      pd.rowspan = rowspan;
      final RenderObject? parent = renderObject.parent;
      if (parent is RenderObject) {
        parent.markNeedsLayout();
        parent.markNeedsSemanticsUpdate();
      }
    }
  }

  @override
  Type get debugTypicalAncestorWidgetClass => MarkdownTable;
}

final class _TableCellSemantics extends SingleChildRenderObjectWidget {
  const _TableCellSemantics({required this.isHeader, required super.child});

  final bool isHeader;

  @override
  _RenderTableCellSemantics createRenderObject(BuildContext context) =>
      _RenderTableCellSemantics(isHeader);

  @override
  void updateRenderObject(
    BuildContext context,
    _RenderTableCellSemantics renderObject,
  ) {
    renderObject.isHeader = isHeader;
  }
}

final class _RenderTableCellSemantics extends RenderProxyBox {
  _RenderTableCellSemantics(this._isHeader);

  bool _isHeader;
  SemanticsNode? _semanticsNode;

  bool get isHeader => _isHeader;
  set isHeader(bool value) {
    if (_isHeader == value) {
      return;
    }
    _isHeader = value;
    markNeedsSemanticsUpdate();
  }

  @override
  void describeSemanticsConfiguration(SemanticsConfiguration config) {
    super.describeSemanticsConfiguration(config);
    config
      ..isSemanticBoundary = true
      ..role = _isHeader ? SemanticsRole.columnHeader : SemanticsRole.cell;
  }

  @override
  void assembleSemanticsNode(
    SemanticsNode node,
    SemanticsConfiguration config,
    Iterable<SemanticsNode> children,
  ) {
    _semanticsNode = node;
    super.assembleSemanticsNode(node, config, children);
  }

  @override
  void clearSemantics() {
    _semanticsNode = null;
    super.clearSemantics();
  }
}

/// Multi-column table layout implementing automatic column widths, HTML
/// `colspan` and `rowspan` cells with two-pass height distribution, interior
/// vertical and horizontal border omission across spanned slots, per-cell
/// starting-row background fills, and table semantics roles (`table`, `row`,
/// `cell`, and `columnHeader`).
final class MarkdownTable extends MultiChildRenderObjectWidget {
  /// Creates a [MarkdownTable].
  MarkdownTable({
    super.key,
    required this.columnCount,
    required this.rowCount,
    required this.hasHeaderRow,
    required this.textDirection,
    required this.minColumnWidth,
    required this.borderColor,
    required this.borderWidth,
    required this.borderRadius,
    required this.headerBackground,
    required this.stripeBackground,
    required List<MarkdownTableCell> cells,
  }) : super(
         children: <Widget>[
           for (final MarkdownTableCell cell in cells)
             _TableCellSlot(
               row: cell.row,
               column: cell.column,
               colspan: cell.colspan,
               rowspan: cell.rowspan,
               child: _TableCellSemantics(
                 isHeader: cell.isHeader,
                 child: cell.child,
               ),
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
  RenderMarkdownTable createRenderObject(BuildContext context) {
    return RenderMarkdownTable(
      columnCount: columnCount,
      rowCount: rowCount,
      hasHeaderRow: hasHeaderRow,
      textDirection: textDirection,
      minColumnWidth: minColumnWidth,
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
    RenderMarkdownTable renderObject,
  ) {
    renderObject
      ..columnCount = columnCount
      ..rowCount = rowCount
      ..hasHeaderRow = hasHeaderRow
      ..textDirection = textDirection
      ..minColumnWidth = minColumnWidth
      ..borderColor = borderColor
      ..borderWidth = borderWidth
      ..borderRadius = borderRadius
      ..headerBackground = headerBackground
      ..stripeBackground = stripeBackground;
  }
}

/// Render object implementing automatic column layout, two-pass `rowspan`
/// height distribution, interior vertical and horizontal border omission,
/// starting-row slot background fills, and table semantics assembly for
/// [MarkdownTable].
final class RenderMarkdownTable extends RenderBox
    with
        ContainerRenderObjectMixin<RenderBox, _TableParentData>,
        RenderBoxContainerDefaultsMixin<RenderBox, _TableParentData>
    implements MarkdownFillSource {
  /// Creates a [RenderMarkdownTable].
  RenderMarkdownTable({
    required int columnCount,
    required int rowCount,
    required bool hasHeaderRow,
    required TextDirection textDirection,
    required double minColumnWidth,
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
  List<List<bool>> _skipHorizontalBorder = const <List<bool>>[];
  final List<SemanticsNode> _rowSemanticsNodes = <SemanticsNode>[];

  /// Number of columns in the grid.
  int get columnCount => _columnCount;
  set columnCount(int value) {
    if (_columnCount == value) {
      return;
    }
    _columnCount = value;
    markNeedsLayout();
    markNeedsSemanticsUpdate();
  }

  /// Number of rows in the grid.
  int get rowCount => _rowCount;
  set rowCount(int value) {
    if (_rowCount == value) {
      return;
    }
    _rowCount = value;
    markNeedsLayout();
    markNeedsSemanticsUpdate();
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
    markNeedsSemanticsUpdate();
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

  /// Resolved top y-coordinates of every row from the most recent layout pass.
  @visibleForTesting
  List<double> get debugRowTops => List<double>.unmodifiable(_rowTops);

  /// Resolved heights of every row from the most recent layout pass.
  @visibleForTesting
  List<double> get debugRowHeights => List<double>.unmodifiable(_rowHeights);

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

  /// Whether an interior horizontal border is painted between row [afterRow]
  /// and row `afterRow + 1` across [column].
  @visibleForTesting
  bool debugHasInteriorHorizontalBorder(int afterRow, int column) {
    if (afterRow < 0 ||
        afterRow >= _skipHorizontalBorder.length ||
        column < 0 ||
        column >= _skipHorizontalBorder[afterRow].length) {
      return false;
    }
    return !_skipHorizontalBorder[afterRow][column];
  }

  @override
  void setupParentData(RenderBox child) {
    if (child.parentData is! _TableParentData) {
      child.parentData = _TableParentData();
    }
  }

  List<double> _computeColumnWidths({
    required double available,
    double minTotal = 0.0,
  }) {
    if (_columnCount <= 0) {
      return const <double>[];
    }
    final double floor = math.max(0.0, _minColumnWidth);
    final List<bool> anchored = List<bool>.filled(_columnCount, false);

    // Min-intrinsic query (available == 0, minTotal <= 0): resolve minimums
    // directly without querying max intrinsics.
    if (available <= 0.0 && minTotal <= 0.0) {
      final List<double> columnMin = List<double>.filled(_columnCount, floor);
      final List<({RenderBox box, int col, int span})> spanning =
          <({RenderBox box, int col, int span})>[];
      RenderBox? child = firstChild;
      while (child != null) {
        final _TableParentData pd = child.parentData! as _TableParentData;
        final int col = pd.column;
        if (col >= 0 &&
            col < _columnCount &&
            pd.row >= 0 &&
            pd.row < _rowCount) {
          final int span = pd.colspan.clamp(1, _columnCount - col);
          if (span == 1) {
            final double w = child.getMinIntrinsicWidth(double.infinity);
            if (w > columnMin[col]) {
              columnMin[col] = w;
            }
            anchored[col] = true;
          } else {
            spanning.add((box: child, col: col, span: span));
          }
        }
        child = pd.nextSibling;
      }
      if (spanning.isEmpty) {
        return columnMin;
      }
      final List<SpanningCell> spanningCells = <SpanningCell>[
        for (final ({RenderBox box, int col, int span}) cell in spanning)
          () {
            final double minW = math.max(
              0.0,
              cell.box.getMinIntrinsicWidth(double.infinity),
            );
            return SpanningCell(
              firstColumn: cell.col,
              columnCount: cell.span,
              minContentWidth: minW,
              maxContentWidth: minW,
              anchoredColumns: <bool>[
                for (int k = cell.col; k < cell.col + cell.span; k++)
                  anchored[k],
              ],
            );
          }(),
      ];
      return resolveAutoTableColumnWidths(
        columnMin: columnMin,
        columnMax: columnMin,
        spanning: spanningCells,
        available: 0.0,
        minTotal: 0.0,
      );
    }

    // Pass 1: collect single-column max-content widths and spanning cells.
    final List<double> columnMax = List<double>.filled(_columnCount, floor);
    final List<({RenderBox box, int col, int span, double maxW})> spanning =
        <({RenderBox box, int col, int span, double maxW})>[];
    RenderBox? child = firstChild;
    while (child != null) {
      final _TableParentData pd = child.parentData! as _TableParentData;
      final int col = pd.column;
      if (col >= 0 && col < _columnCount && pd.row >= 0 && pd.row < _rowCount) {
        final int span = pd.colspan.clamp(1, _columnCount - col);
        final double maxW = math.max(
          0.0,
          child.getMaxIntrinsicWidth(double.infinity),
        );
        if (span == 1) {
          if (maxW > columnMax[col]) {
            columnMax[col] = maxW;
          }
          anchored[col] = true;
        } else {
          spanning.add((box: child, col: col, span: span, maxW: maxW));
        }
      }
      child = pd.nextSibling;
    }

    // Unbounded max-content query without spanning cells: skip child min
    // intrinsics. Tables with spanning cells fall through to pass 2 so
    // spanning-min distribution can raise column maximums when needed.
    if (!available.isFinite && spanning.isEmpty) {
      double maxSum = 0.0;
      for (int c = 0; c < _columnCount; c++) {
        maxSum += columnMax[c];
      }
      if (minTotal <= maxSum) {
        return columnMax;
      }
      return resolveAutoTableColumnWidths(
        columnMin: columnMax,
        columnMax: columnMax,
        spanning: const <SpanningCell>[],
        available: double.infinity,
        minTotal: minTotal,
      );
    }

    // Common fitting non-spanning table: skip every getMinIntrinsicWidth call.
    if (spanning.isEmpty) {
      double maxSum = 0.0;
      for (int c = 0; c < _columnCount; c++) {
        maxSum += columnMax[c];
      }
      if (maxSum <= available) {
        if (minTotal <= maxSum) {
          return columnMax;
        }
        return resolveAutoTableColumnWidths(
          columnMin: columnMax,
          columnMax: columnMax,
          spanning: const <SpanningCell>[],
          available: available,
          minTotal: minTotal,
        );
      }
    }

    // Pass 2: collect min-content widths only when Σmax exceeds available or
    // spanning cells require min-width resolution.
    final List<double> columnMin = List<double>.filled(_columnCount, floor);
    child = firstChild;
    while (child != null) {
      final _TableParentData pd = child.parentData! as _TableParentData;
      final int col = pd.column;
      if (col >= 0 && col < _columnCount && pd.row >= 0 && pd.row < _rowCount) {
        final int span = pd.colspan.clamp(1, _columnCount - col);
        if (span == 1) {
          final double minW = child.getMinIntrinsicWidth(double.infinity);
          if (minW > columnMin[col]) {
            columnMin[col] = minW;
          }
        }
      }
      child = pd.nextSibling;
    }

    final List<SpanningCell> spanningCells = spanning.isEmpty
        ? const <SpanningCell>[]
        : <SpanningCell>[
            for (final ({RenderBox box, int col, int span, double maxW}) cell
                in spanning)
              SpanningCell(
                firstColumn: cell.col,
                columnCount: cell.span,
                minContentWidth: math.max(
                  0.0,
                  cell.box.getMinIntrinsicWidth(double.infinity),
                ),
                maxContentWidth: cell.maxW,
                anchoredColumns: <bool>[
                  for (int k = cell.col; k < cell.col + cell.span; k++)
                    anchored[k],
                ],
              ),
          ];

    return resolveAutoTableColumnWidths(
      columnMin: columnMin,
      columnMax: columnMax,
      spanning: spanningCells,
      available: available,
      minTotal: minTotal,
    );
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
    final List<double> widths = _computeColumnWidths(available: 0.0);
    double sum = 0.0;
    for (int c = 0; c < widths.length; c++) {
      sum += widths[c];
    }
    return sum;
  }

  @override
  double computeMaxIntrinsicWidth(double height) {
    final List<double> widths = _computeColumnWidths(
      available: double.infinity,
    );
    double sum = 0.0;
    for (int c = 0; c < widths.length; c++) {
      sum += widths[c];
    }
    return sum;
  }

  List<double> _distributeRowHeights(
    List<({int row, int rowspan, double height})> measured,
  ) {
    final List<double> rowHeights = List<double>.filled(_rowCount, 0.0);
    List<({int row, int span, double height, int order})>? spanning;
    for (int i = 0; i < measured.length; i++) {
      final ({int row, int rowspan, double height}) entry = measured[i];
      final int row = entry.row;
      final int effRowspan = entry.rowspan.clamp(1, _rowCount - row);
      if (effRowspan == 1) {
        if (entry.height > rowHeights[row]) {
          rowHeights[row] = entry.height;
        }
      } else {
        (spanning ??= <({int row, int span, double height, int order})>[]).add((
          row: row,
          span: effRowspan,
          height: entry.height,
          order: i,
        ));
      }
    }
    if (spanning != null) {
      spanning.sort((
        ({int row, int span, double height, int order}) a,
        ({int row, int span, double height, int order}) b,
      ) {
        final int bySpan = a.span.compareTo(b.span);
        return bySpan != 0 ? bySpan : a.order.compareTo(b.order);
      });
      for (int i = 0; i < spanning.length; i++) {
        final ({int row, int span, double height, int order}) entry =
            spanning[i];
        final double current = _sumRange(rowHeights, entry.row, entry.span);
        if (entry.height > current) {
          final double extra = (entry.height - current) / entry.span;
          final int end = entry.row + entry.span;
          for (int r = entry.row; r < end; r++) {
            rowHeights[r] += extra;
          }
        }
      }
    }
    return rowHeights;
  }

  double _computeIntrinsicHeight(double width, {required bool max}) {
    if (_columnCount <= 0 || _rowCount <= 0) {
      return 0.0;
    }
    final List<double> widths = _computeColumnWidths(available: width);
    final List<({int row, int rowspan, double height})> measured =
        <({int row, int rowspan, double height})>[];
    RenderBox? child = firstChild;
    while (child != null) {
      final _TableParentData pd = child.parentData! as _TableParentData;
      if (pd.row >= 0 &&
          pd.row < _rowCount &&
          pd.column >= 0 &&
          pd.column < _columnCount) {
        final int span = pd.colspan.clamp(1, _columnCount - pd.column);
        final double cellW = _sumRange(widths, pd.column, span);
        final double h = max
            ? child.getMaxIntrinsicHeight(cellW)
            : child.getMinIntrinsicHeight(cellW);
        measured.add((row: pd.row, rowspan: pd.rowspan, height: h));
      }
      child = pd.nextSibling;
    }
    final List<double> rowHeights = _distributeRowHeights(measured);
    double total = 0.0;
    for (int r = 0; r < rowHeights.length; r++) {
      total += rowHeights[r];
    }
    return total;
  }

  @override
  double computeMinIntrinsicHeight(double width) =>
      _computeIntrinsicHeight(width, max: false);

  @override
  double computeMaxIntrinsicHeight(double width) =>
      _computeIntrinsicHeight(width, max: true);

  /// The column widths and row heights [performLayout] gives the table under
  /// [constraints], measured with dry layouts alone.
  ({List<double> widths, List<double> rowHeights}) _dryTracks(
    BoxConstraints constraints,
  ) {
    final List<double> widths = _computeColumnWidths(
      available: constraints.maxWidth,
      minTotal: constraints.minWidth,
    );
    final List<({int row, int rowspan, double height})> measured =
        <({int row, int rowspan, double height})>[];
    RenderBox? child = firstChild;
    while (child != null) {
      final _TableParentData pd = child.parentData! as _TableParentData;
      if (_inTable(pd)) {
        measured.add((
          row: pd.row,
          rowspan: pd.rowspan,
          height: child.getDryLayout(_cellConstraints(pd, widths)).height,
        ));
      }
      child = pd.nextSibling;
    }
    return (widths: widths, rowHeights: _distributeRowHeights(measured));
  }

  /// Whether the cell of [pd] starts on a row and a column the table has.
  bool _inTable(_TableParentData pd) =>
      pd.row >= 0 &&
      pd.row < _rowCount &&
      pd.column >= 0 &&
      pd.column < _columnCount;

  /// The constraints of the cell of [pd] in columns of [widths].
  BoxConstraints _cellConstraints(_TableParentData pd, List<double> widths) =>
      BoxConstraints.tightFor(
        width: _sumRange(
          widths,
          pd.column,
          pd.colspan.clamp(1, _columnCount - pd.column),
        ),
      );

  @override
  Size computeDryLayout(BoxConstraints constraints) {
    if (_columnCount <= 0 || _rowCount <= 0) {
      return constraints.constrain(Size.zero);
    }
    final ({List<double> widths, List<double> rowHeights}) tracks = _dryTracks(
      constraints,
    );
    return constraints.constrain(
      Size(
        _sumRange(tracks.widths, 0, tracks.widths.length),
        _sumRange(tracks.rowHeights, 0, tracks.rowHeights.length),
      ),
    );
  }

  /// The dry baseline of the first cell that has one, centred in its rows as
  /// [performLayout] places it.
  @override
  double? computeDryBaseline(
    BoxConstraints constraints,
    TextBaseline baseline,
  ) {
    if (_columnCount <= 0 || _rowCount <= 0) {
      return null;
    }
    final ({List<double> widths, List<double> rowHeights}) tracks = _dryTracks(
      constraints,
    );
    RenderBox? child = firstChild;
    while (child != null) {
      final _TableParentData pd = child.parentData! as _TableParentData;
      if (_inTable(pd)) {
        final BoxConstraints cell = _cellConstraints(pd, tracks.widths);
        final double? own = child.getDryBaseline(cell, baseline);
        if (own != null) {
          final double top = _sumRange(tracks.rowHeights, 0, pd.row);
          final double slot = _sumRange(
            tracks.rowHeights,
            pd.row,
            pd.rowspan.clamp(1, _rowCount - pd.row),
          );
          final double height = child.getDryLayout(cell).height;
          return top + math.max(0.0, (slot - height) * 0.5) + own;
        }
      }
      child = pd.nextSibling;
    }
    return null;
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
      _skipHorizontalBorder = const <List<bool>>[];
      size = constraints.constrain(Size.zero);
      return;
    }

    final List<double> colWidths = _computeColumnWidths(
      available: constraints.maxWidth,
      minTotal: constraints.minWidth,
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

    final int dividerCols = _columnCount > 1 ? _columnCount - 1 : 0;
    final List<List<bool>> skipVerticalBorder = List<List<bool>>.generate(
      _rowCount,
      (_) => List<bool>.filled(dividerCols, false),
    );
    final int dividerRows = _rowCount > 1 ? _rowCount - 1 : 0;
    final List<List<bool>> skipHorizontalBorder = List<List<bool>>.generate(
      dividerRows,
      (_) => List<bool>.filled(_columnCount, false),
    );
    final List<({int row, int rowspan, double height})> measured =
        <({int row, int rowspan, double height})>[];

    RenderBox? child = firstChild;
    while (child != null) {
      final _TableParentData pd = child.parentData! as _TableParentData;
      final int row = pd.row;
      final int col = pd.column;
      if (row >= 0 && row < _rowCount && col >= 0 && col < _columnCount) {
        final int colSpan = pd.colspan.clamp(1, _columnCount - col);
        final int rowSpan = pd.rowspan.clamp(1, _rowCount - row);
        final double cellW = _sumRange(colWidths, col, colSpan);
        child.layout(
          BoxConstraints.tightFor(width: cellW),
          parentUsesSize: true,
        );
        measured.add((row: row, rowspan: rowSpan, height: child.size.height));
        if (colSpan > 1) {
          for (int r = row; r < row + rowSpan; r++) {
            for (int k = col; k < col + colSpan - 1; k++) {
              skipVerticalBorder[r][k] = true;
            }
          }
        }
        if (rowSpan > 1) {
          for (int r = row; r < row + rowSpan - 1; r++) {
            for (int c = col; c < col + colSpan; c++) {
              skipHorizontalBorder[r][c] = true;
            }
          }
        }
      } else {
        child.layout(BoxConstraints.tight(Size.zero), parentUsesSize: true);
      }
      child = pd.nextSibling;
    }

    final List<double> rowHeights = _distributeRowHeights(measured);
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
      final _TableParentData pd = child.parentData! as _TableParentData;
      final int row = pd.row;
      final int col = pd.column;
      if (row >= 0 && row < _rowCount && col >= 0 && col < _columnCount) {
        final int effRowspan = pd.rowspan.clamp(1, _rowCount - row);
        final double slotH = _sumRange(rowHeights, row, effRowspan);
        final double dx = isRtl
            ? colEnds[col] - child.size.width
            : colStarts[col];
        final double dy =
            rowTops[row] + math.max(0.0, (slotH - child.size.height) * 0.5);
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
    _skipHorizontalBorder = skipHorizontalBorder;
    size = constraints.constrain(Size(totalWidth, totalHeight));
  }

  @override
  double? computeDistanceToActualBaseline(TextBaseline baseline) =>
      defaultComputeDistanceToFirstActualBaseline(baseline);

  @override
  bool hitTestChildren(BoxHitTestResult result, {required Offset position}) =>
      defaultHitTestChildren(result, position: position);

  @override
  void describeSemanticsConfiguration(SemanticsConfiguration config) {
    super.describeSemanticsConfiguration(config);
    if (_columnCount > 0 && _rowCount > 0) {
      config
        ..isSemanticBoundary = true
        ..role = SemanticsRole.table;
    }
  }

  @override
  void visitChildrenForSemantics(RenderObjectVisitor visitor) {
    RenderBox? child = firstChild;
    while (child != null) {
      final _TableParentData pd = child.parentData! as _TableParentData;
      if (pd.row >= 0 &&
          pd.row < _rowCount &&
          pd.column >= 0 &&
          pd.column < _columnCount) {
        visitor(child);
      }
      child = pd.nextSibling;
    }
  }

  void _clearRowSemanticsChildren() {
    for (final SemanticsNode rowNode in _rowSemanticsNodes) {
      if (rowNode.hasChildren) {
        rowNode.updateWith(
          config: null,
          childrenInInversePaintOrder: const <SemanticsNode>[],
        );
      }
    }
  }

  @override
  void assembleSemanticsNode(
    SemanticsNode node,
    SemanticsConfiguration config,
    Iterable<SemanticsNode> children,
  ) {
    if (_columnCount <= 0 ||
        _rowCount <= 0 ||
        _rowTops.length < _rowCount ||
        _rowHeights.length < _rowCount) {
      _clearRowSemanticsChildren();
      _rowSemanticsNodes.clear();
      super.assembleSemanticsNode(node, config, children);
      return;
    }

    final Map<SemanticsNode, int> nodeToRow =
        Map<SemanticsNode, int>.identity();
    RenderBox? child = firstChild;
    while (child != null) {
      final _TableParentData pd = child.parentData! as _TableParentData;
      if (child is _RenderTableCellSemantics) {
        final SemanticsNode? cellNode = child._semanticsNode;
        if (cellNode != null &&
            pd.row >= 0 &&
            pd.row < _rowCount &&
            pd.column >= 0 &&
            pd.column < _columnCount) {
          nodeToRow[cellNode] = pd.row;
        }
      }
      child = pd.nextSibling;
    }

    final List<List<SemanticsNode>> rowBuckets =
        List<List<SemanticsNode>>.generate(_rowCount, (_) => <SemanticsNode>[]);
    final List<SemanticsNode> unmapped = <SemanticsNode>[];
    for (final SemanticsNode childNode in children) {
      final int? row = nodeToRow[childNode];
      if (row != null) {
        rowBuckets[row].add(childNode);
      } else {
        unmapped.add(childNode);
      }
    }

    for (int r = _rowCount; r < _rowSemanticsNodes.length; r++) {
      final SemanticsNode stale = _rowSemanticsNodes[r];
      if (stale.hasChildren) {
        stale.updateWith(
          config: null,
          childrenInInversePaintOrder: const <SemanticsNode>[],
        );
      }
    }
    if (_rowSemanticsNodes.length > _rowCount) {
      _rowSemanticsNodes.length = _rowCount;
    }
    while (_rowSemanticsNodes.length < _rowCount) {
      _rowSemanticsNodes.add(SemanticsNode());
    }

    bool anyMoved = false;
    bool anyAttachedToTable = false;
    for (int r = 0; r < _rowCount; r++) {
      final SemanticsNode rowNode = _rowSemanticsNodes[r];
      final List<SemanticsNode> bucket = rowBuckets[r];
      if (bucket.isEmpty) {
        if (rowNode.hasChildren) {
          rowNode.updateWith(
            config: null,
            childrenInInversePaintOrder: const <SemanticsNode>[],
          );
        }
        continue;
      }
      for (final SemanticsNode cellNode in bucket) {
        final SemanticsNode? currentParent = cellNode.parent;
        if (currentParent != null && !identical(currentParent, rowNode)) {
          if (identical(currentParent, node)) {
            anyAttachedToTable = true;
          } else {
            anyMoved = true;
          }
        }
      }
    }
    for (final SemanticsNode extraNode in unmapped) {
      final SemanticsNode? currentParent = extraNode.parent;
      if (currentParent != null && !identical(currentParent, node)) {
        anyMoved = true;
        break;
      }
    }
    if (anyMoved) {
      _clearRowSemanticsChildren();
    }
    if (anyAttachedToTable && node.hasChildren) {
      node.updateWith(
        config: config,
        childrenInInversePaintOrder: const <SemanticsNode>[],
      );
    }

    final List<SemanticsNode> activeChildren = <SemanticsNode>[];
    for (int r = 0; r < _rowCount; r++) {
      final List<SemanticsNode> bucket = rowBuckets[r];
      if (bucket.isEmpty) {
        continue;
      }
      final SemanticsNode rowNode = _rowSemanticsNodes[r];
      rowNode.rect = Rect.fromLTWH(
        0.0,
        _rowTops[r],
        size.width,
        _rowHeights[r],
      );
      final SemanticsConfiguration rowConfig = SemanticsConfiguration()
        ..isSemanticBoundary = true
        ..role = SemanticsRole.row;
      rowNode.updateWith(
        config: rowConfig,
        childrenInInversePaintOrder: bucket,
      );
      activeChildren.add(rowNode);
    }
    if (unmapped.isNotEmpty) {
      activeChildren.addAll(unmapped);
    }
    node.updateWith(
      config: config,
      childrenInInversePaintOrder: activeChildren,
    );
  }

  @override
  void clearSemantics() {
    _rowSemanticsNodes.clear();
    super.clearSemantics();
  }

  /// The number of cell placements [fillBehind] has read from its
  /// children's parent data.
  @visibleForTesting
  int debugTableFillReads = 0;

  /// The fill this table paints behind the cell [child], one of its
  /// children: the fill of the row the cell starts in, read from the cell's
  /// parent data, which is what [paint] draws across the cell's grid slots.
  @override
  Color? fillBehind(RenderObject child) {
    final ParentData? data = child.parentData;
    if (data is! _TableParentData) {
      return null;
    }
    debugTableFillReads++;
    final int row = data.row;
    final int col = data.column;
    if (row < 0 || row >= _rowCount || col < 0 || col >= _columnCount) {
      return null;
    }
    return _cellFill(row: row);
  }

  Color? _cellFill({required int row}) => markdownTableRowFill(
    header: _headerBackground,
    stripe: _stripeBackground,
    isHeader: _hasHeaderRow && row == 0,
    bodyRow: row - (_hasHeaderRow ? 1 : 0),
  );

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

    // 1. Per-cell grid-slot backgrounds clipped inside outer corner radius.
    final bool hasHeaderFill = _hasHeaderRow && _headerBackground != null;
    final bool hasStripeFill = _stripeBackground != null;
    if (hasHeaderFill || hasStripeFill) {
      final Canvas bgCanvas = context.canvas;
      if (outerRRect != null) {
        bgCanvas.save();
        bgCanvas.clipRRect(outerRRect);
      }
      final bool isRtl = _textDirection == TextDirection.rtl;
      final Paint rowPaint = Paint();
      RenderBox? child = firstChild;
      while (child != null) {
        final _TableParentData pd = child.parentData! as _TableParentData;
        final int row = pd.row;
        final int col = pd.column;
        if (row >= 0 && row < _rowCount && col >= 0 && col < _columnCount) {
          final Color? fill = _cellFill(row: row);
          if (fill != null) {
            final int span = pd.colspan.clamp(1, _columnCount - col);
            final int effRowspan = pd.rowspan.clamp(1, _rowCount - row);
            final double w = _sumRange(_colWidths, col, span);
            final double x =
                offset.dx + (isRtl ? _colEnds[col] - w : _colStarts[col]);
            final double y = offset.dy + _rowTops[row];
            final double h = _sumRange(_rowHeights, row, effRowspan);
            rowPaint.color = fill;
            bgCanvas.drawRect(Rect.fromLTWH(x, y, w, h), rowPaint);
          }
        }
        child = pd.nextSibling;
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

      final bool isRtl = _textDirection == TextDirection.rtl;
      for (int r = 0; r < _rowCount - 1; r++) {
        final double dividerY = offset.dy + _rowTops[r + 1];
        final List<bool> skipRow = _skipHorizontalBorder[r];
        bool anySkip = false;
        for (int c = 0; c < _columnCount; c++) {
          if (skipRow[c]) {
            anySkip = true;
            break;
          }
        }
        if (!anySkip) {
          borderCanvas.drawLine(
            Offset(offset.dx, dividerY),
            Offset(offset.dx + size.width, dividerY),
            borderPaint,
          );
          continue;
        }
        int c = 0;
        while (c < _columnCount) {
          if (skipRow[c]) {
            c++;
            continue;
          }
          final int runStart = c;
          while (c < _columnCount && !skipRow[c]) {
            c++;
          }
          final double runW = _sumRange(_colWidths, runStart, c - runStart);
          final double startX =
              offset.dx +
              (isRtl ? _colEnds[runStart] - runW : _colStarts[runStart]);
          borderCanvas.drawLine(
            Offset(startX, dividerY),
            Offset(startX + runW, dividerY),
            borderPaint,
          );
        }
      }

      if (_columnCount > 1) {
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

/// Placement metadata for a single caption child inside [MarkdownTableUnit].
@immutable
final class MarkdownTableCaption {
  /// Creates a [MarkdownTableCaption].
  const MarkdownTableCaption({
    required this.drawsLine,
    required this.bottomSpacing,
    required this.child,
  }) : assert(bottomSpacing >= 0.0);

  /// Whether this caption draws visible content.
  final bool drawsLine;

  /// Vertical gap inserted below this caption when [drawsLine] is `true` and
  /// another drawing caption or the table grid follows.
  final double bottomSpacing;

  /// Caption subtree widget.
  final Widget child;
}

final class _TableUnitParentData extends ContainerBoxParentData<RenderBox> {
  bool isGrid = false;
  bool drawsLine = false;
  double bottomSpacing = 0.0;
}

final class _TableUnitSlot extends ParentDataWidget<_TableUnitParentData> {
  const _TableUnitSlot({
    required this.isGrid,
    required this.drawsLine,
    required this.bottomSpacing,
    required super.child,
  });

  final bool isGrid;
  final bool drawsLine;
  final double bottomSpacing;

  @override
  void applyParentData(RenderObject renderObject) {
    final _TableUnitParentData pd =
        renderObject.parentData! as _TableUnitParentData;
    if (pd.isGrid != isGrid ||
        pd.drawsLine != drawsLine ||
        pd.bottomSpacing != bottomSpacing) {
      pd.isGrid = isGrid;
      pd.drawsLine = drawsLine;
      pd.bottomSpacing = bottomSpacing;
      final RenderObject? parent = renderObject.parent;
      if (parent is RenderObject) {
        parent.markNeedsLayout();
      }
    }
  }

  @override
  Type get debugTypicalAncestorWidgetClass => MarkdownTableUnit;
}

/// Table unit pairing zero or more centred `<caption>` children above an
/// optional [MarkdownTable] grid inside a `shrinkToFit` horizontal overflow
/// container.
final class MarkdownTableUnit extends MultiChildRenderObjectWidget {
  /// Creates a [MarkdownTableUnit].
  MarkdownTableUnit({
    super.key,
    required List<MarkdownTableCaption> captions,
    Widget? table,
  }) : super(
         children: <Widget>[
           for (final MarkdownTableCaption caption in captions)
             _TableUnitSlot(
               isGrid: false,
               drawsLine: caption.drawsLine,
               bottomSpacing: caption.drawsLine ? caption.bottomSpacing : 0.0,
               child: caption.child,
             ),
           if (table != null)
             _TableUnitSlot(
               isGrid: true,
               drawsLine: true,
               bottomSpacing: 0.0,
               child: table,
             ),
         ],
       );

  @override
  RenderMarkdownTableUnit createRenderObject(BuildContext context) =>
      RenderMarkdownTableUnit();
}

/// Render object implementing CSS 2.1 §17.4 caption-and-grid sizing for
/// [MarkdownTableUnit].
///
/// The unit width is `max(gridWidth, min(captionMinContentWidth, available))`
/// when constrained by a finite `maxWidth`, and `max(gridWidth, captionMin)`
/// when unbounded. Its intrinsic widths follow CSS 2.1 §17.4:
/// `min = max(gridMin, captionMin)` and `max = max(gridMax, captionMin)` so a
/// multi-word caption never stretches a narrow table past the caption's own
/// min-content width.
final class RenderMarkdownTableUnit extends RenderBox
    with
        ContainerRenderObjectMixin<RenderBox, _TableUnitParentData>,
        RenderBoxContainerDefaultsMixin<RenderBox, _TableUnitParentData> {
  /// Creates a [RenderMarkdownTableUnit].
  RenderMarkdownTableUnit();

  @override
  void setupParentData(RenderBox child) {
    if (child.parentData is! _TableUnitParentData) {
      child.parentData = _TableUnitParentData();
    }
  }

  RenderBox? get _gridChild {
    final RenderBox? last = lastChild;
    if (last != null && (last.parentData! as _TableUnitParentData).isGrid) {
      return last;
    }
    RenderBox? child = firstChild;
    while (child != null) {
      final _TableUnitParentData pd = child.parentData! as _TableUnitParentData;
      if (pd.isGrid) {
        return child;
      }
      child = pd.nextSibling;
    }
    return null;
  }

  double _maxCaptionMinIntrinsicWidth(double height) {
    double maxW = 0.0;
    RenderBox? child = firstChild;
    while (child != null) {
      final _TableUnitParentData pd = child.parentData! as _TableUnitParentData;
      if (!pd.isGrid && pd.drawsLine) {
        final double w = child.getMinIntrinsicWidth(height);
        if (w > maxW) {
          maxW = w;
        }
      }
      child = pd.nextSibling;
    }
    return maxW;
  }

  /// Returns the minimum intrinsic width of the table grid child alone, or
  /// `0.0` when this unit has no grid child.
  ///
  /// Used by the `shrinkToFit` overflow policy so only a grid whose min-content
  /// width exceeds the viewport scrolls horizontally, while a long unbroken
  /// caption over a narrow grid wraps at the available width.
  double gridMinIntrinsicWidth(double height) =>
      _gridChild?.getMinIntrinsicWidth(height) ?? 0.0;

  @override
  double computeMinIntrinsicWidth(double height) {
    final double gridMin = gridMinIntrinsicWidth(height);
    final double captionMin = _maxCaptionMinIntrinsicWidth(height);
    return math.max(gridMin, captionMin);
  }

  @override
  double computeMaxIntrinsicWidth(double height) {
    final double gridMax = _gridChild?.getMaxIntrinsicWidth(height) ?? 0.0;
    final double captionMin = _maxCaptionMinIntrinsicWidth(height);
    return math.max(gridMax, captionMin);
  }

  double _resolveUnitWidthForWidth(double width) {
    final RenderBox? grid = _gridChild;
    double gridW = 0.0;
    if (grid != null) {
      final double gridMax = grid.getMaxIntrinsicWidth(double.infinity);
      if (!width.isFinite || gridMax <= width) {
        gridW = gridMax;
      } else {
        final double gridMin = grid.getMinIntrinsicWidth(double.infinity);
        gridW = math.max(gridMin, width);
      }
    }
    if (!width.isFinite) {
      return math.max(gridW, _maxCaptionMinIntrinsicWidth(double.infinity));
    }
    if (gridW >= width) {
      return gridW;
    }
    return math.max(
      gridW,
      math.min(_maxCaptionMinIntrinsicWidth(double.infinity), width),
    );
  }

  double _computeIntrinsicHeight(double width, {required bool max}) {
    final double unitWidth = _resolveUnitWidthForWidth(width);
    double totalHeight = 0.0;
    RenderBox? child = firstChild;
    while (child != null) {
      final _TableUnitParentData pd = child.parentData! as _TableUnitParentData;
      totalHeight += max
          ? child.getMaxIntrinsicHeight(unitWidth)
          : child.getMinIntrinsicHeight(unitWidth);
      if (!pd.isGrid && pd.drawsLine) {
        totalHeight += pd.bottomSpacing;
      }
      child = pd.nextSibling;
    }
    return totalHeight;
  }

  @override
  double computeMinIntrinsicHeight(double width) =>
      _computeIntrinsicHeight(width, max: false);

  @override
  double computeMaxIntrinsicHeight(double width) =>
      _computeIntrinsicHeight(width, max: true);

  double _resolveUnitWidthForConstraints(
    BoxConstraints constraints,
    double gridWidth,
  ) {
    final double rawUnitWidth;
    if (!constraints.maxWidth.isFinite) {
      rawUnitWidth = math.max(
        gridWidth,
        _maxCaptionMinIntrinsicWidth(double.infinity),
      );
    } else if (gridWidth >= constraints.maxWidth) {
      rawUnitWidth = gridWidth;
    } else {
      rawUnitWidth = math.max(
        gridWidth,
        math.min(
          _maxCaptionMinIntrinsicWidth(double.infinity),
          constraints.maxWidth,
        ),
      );
    }
    return constraints.constrainWidth(rawUnitWidth);
  }

  @override
  Size computeDryLayout(BoxConstraints constraints) {
    final RenderBox? grid = _gridChild;
    Size gridSize = Size.zero;
    if (grid != null) {
      gridSize = grid.getDryLayout(
        BoxConstraints(minWidth: 0.0, maxWidth: constraints.maxWidth),
      );
    }
    final double unitWidth = _resolveUnitWidthForConstraints(
      constraints,
      gridSize.width,
    );
    if (grid != null && unitWidth > gridSize.width) {
      gridSize = grid.getDryLayout(BoxConstraints.tightFor(width: unitWidth));
    }
    double totalHeight = 0.0;
    RenderBox? child = firstChild;
    while (child != null) {
      final _TableUnitParentData pd = child.parentData! as _TableUnitParentData;
      if (pd.isGrid) {
        totalHeight += gridSize.height;
      } else {
        totalHeight += child
            .getDryLayout(BoxConstraints.tightFor(width: unitWidth))
            .height;
        if (pd.drawsLine) {
          totalHeight += pd.bottomSpacing;
        }
      }
      child = pd.nextSibling;
    }
    return constraints.constrain(Size(unitWidth, totalHeight));
  }

  @override
  double? computeDryBaseline(
    BoxConstraints constraints,
    TextBaseline baseline,
  ) {
    final RenderBox? grid = _gridChild;
    Size gridSize = Size.zero;
    if (grid != null) {
      gridSize = grid.getDryLayout(
        BoxConstraints(minWidth: 0.0, maxWidth: constraints.maxWidth),
      );
    }
    final double unitWidth = _resolveUnitWidthForConstraints(
      constraints,
      gridSize.width,
    );
    double y = 0.0;
    RenderBox? child = firstChild;
    while (child != null) {
      final _TableUnitParentData pd = child.parentData! as _TableUnitParentData;
      final BoxConstraints childConstraints = pd.isGrid
          ? (unitWidth > gridSize.width
                ? BoxConstraints.tightFor(width: unitWidth)
                : BoxConstraints(minWidth: 0.0, maxWidth: constraints.maxWidth))
          : BoxConstraints.tightFor(width: unitWidth);
      final double? childBaseline = child.getDryBaseline(
        childConstraints,
        baseline,
      );
      if (childBaseline != null) {
        return y + childBaseline;
      }
      if (pd.isGrid) {
        y += unitWidth > gridSize.width
            ? child.getDryLayout(childConstraints).height
            : gridSize.height;
      } else {
        y += child.getDryLayout(childConstraints).height;
        if (pd.drawsLine) {
          y += pd.bottomSpacing;
        }
      }
      child = pd.nextSibling;
    }
    return null;
  }

  @override
  void performLayout() {
    final RenderBox? grid = _gridChild;
    double gridW = 0.0;
    if (grid != null) {
      grid.layout(
        BoxConstraints(minWidth: 0.0, maxWidth: constraints.maxWidth),
        parentUsesSize: true,
      );
      gridW = grid.size.width;
    }

    final double unitWidth = _resolveUnitWidthForConstraints(
      constraints,
      gridW,
    );
    if (grid != null && unitWidth > gridW) {
      grid.layout(
        BoxConstraints.tightFor(width: unitWidth),
        parentUsesSize: true,
      );
    }

    double y = 0.0;
    RenderBox? child = firstChild;
    while (child != null) {
      final _TableUnitParentData pd = child.parentData! as _TableUnitParentData;
      if (pd.isGrid) {
        final double dx = math.max(0.0, (unitWidth - child.size.width) * 0.5);
        pd.offset = Offset(dx, y);
        y += child.size.height;
      } else {
        child.layout(
          BoxConstraints.tightFor(width: unitWidth),
          parentUsesSize: true,
        );
        pd.offset = Offset(0.0, y);
        y += child.size.height;
        if (pd.drawsLine) {
          y += pd.bottomSpacing;
        }
      }
      child = pd.nextSibling;
    }

    size = constraints.constrain(Size(unitWidth, y));
  }

  @override
  double? computeDistanceToActualBaseline(TextBaseline baseline) =>
      defaultComputeDistanceToFirstActualBaseline(baseline);

  @override
  bool hitTestChildren(BoxHitTestResult result, {required Offset position}) =>
      defaultHitTestChildren(result, position: position);

  @override
  void paint(PaintingContext context, Offset offset) {
    defaultPaint(context, offset);
  }
}
