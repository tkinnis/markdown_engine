import 'dart:collection' show ListBase;
import 'dart:math' as math;
import 'dart:typed_data' show Int32List, Uint8List;

import 'package:flutter/foundation.dart' show immutable, visibleForTesting;
import 'package:markdown_engine/markdown_engine.dart';
// ignore: implementation_imports
import 'package:markdown_engine/src/ast.dart'
    show
        rawHtmlBlockOptions,
        rawListItems,
        rawPreResolvedHtmlFragment,
        resolveHtmlBlockFragment;
// ignore: implementation_imports
import 'package:markdown_engine/src/float_hosts.dart' show floatCountOf;
// ignore: implementation_imports
import 'package:markdown_engine/src/html_block_parser.dart'
    show htmlRestFollowsFragment;

import 'block_renderer.dart'
    show
        MarkdownContainerRowPlan,
        MarkdownListRowPlan,
        MarkdownRowPlanLink,
        blockMayOpenBlockLink,
        blocksMayShareBlockLink;
import 'render_options.dart';

/// The blocks [block] may split into, one sliver row each, or `null` for a
/// block that is always one row.
///
/// A list may split into its items, an aligned container ([AlignedBlockNode])
/// into its children, and an HTML block resolved when its document was
/// parsed into its resolved blocks. An HTML block built by hand resolves
/// under the view's options and is one row, as is a run that resolved to no
/// block. A block that may open a link of its own is one row, so the blocks
/// of one `<a>` stay one link. Whether [block] does split is
/// [MarkdownRowTable]'s: when the rows its children give reach
/// [MarkdownRenderOptions.virtualizedListMinItems].
List<MarkdownBlockNode>? rowChildrenOf(
  MarkdownBlockNode block, {
  required MarkdownOptions fallbackOptions,
}) {
  final List<MarkdownBlockNode>? children = switch (block) {
    ListNode() => rawListItems(block),
    AlignedBlockNode() => block.children,
    HtmlBlockNode()
        when rawPreResolvedHtmlFragment(block) != null ||
            rawHtmlBlockOptions(block) != null =>
      resolveHtmlBlockFragment(block).blocks,
    _ => null,
  };
  if (children == null || children.isEmpty || blockMayOpenBlockLink(block)) {
    return null;
  }
  return children;
}

/// How a block that splits into rows lays its rows over its children.
///
/// The children fall into units: a child alone, or a run of consecutive
/// children that may share one link, which is one row so the link stays one
/// target. A unit of one child that splits holds that child's own table.
final class _SplitBlock {
  _SplitBlock(this.children, this._unitStart, this._rowStart, this._nested);

  /// The block's [rowChildrenOf].
  final List<MarkdownBlockNode> children;

  /// First child of each unit, then the child count; `null` when every unit
  /// is one child.
  final Int32List? _unitStart;

  /// First row of each unit among the block's rows, then the row count.
  final Int32List _rowStart;

  /// The table of each unit's child when that child splits; `null` when no
  /// child does.
  final List<_SplitBlock?>? _nested;

  int get rowCount => _rowStart[_rowStart.length - 1];

  int get unitCount => _rowStart.length - 1;

  int firstChildOf(int unit) => _unitStart?[unit] ?? unit;

  int endChildOf(int unit) => _unitStart?[unit + 1] ?? unit + 1;

  int firstRowOf(int unit) => _rowStart[unit];

  _SplitBlock? nestedOf(int unit) => _nested?[unit];

  /// The unit that holds the block's row [row].
  int unitOfRow(int row) {
    if (_nested == null) {
      return row;
    }
    final Int32List starts = _rowStart;
    int low = 0;
    int high = starts.length - 2;
    while (low < high) {
      final int mid = (low + high + 1) >> 1;
      if (starts[mid] <= row) {
        low = mid;
      } else {
        high = mid - 1;
      }
    }
    return low;
  }
}

/// The split of each child list seen, or [_oneRow] for a child list whose
/// block is one row; keyed on the child list, which a block keeps while its
/// children are the same.
final Expando<Object> _splitsByChildren = Expando<Object>('rowSplits');

final Object _oneRow = Object();

/// How [block] splits into rows, or `null` when it is one row.
_SplitBlock? _splitOf(MarkdownBlockNode block, MarkdownOptions options) {
  final List<MarkdownBlockNode>? children = rowChildrenOf(
    block,
    fallbackOptions: options,
  );
  if (children == null) {
    return null;
  }
  final Object? known = _splitsByChildren[children];
  if (known != null) {
    return known is _SplitBlock ? known : null;
  }
  final _SplitBlock? split = block is ListNode
      ? _splitList(children)
      : _splitContainer(children, options);
  _splitsByChildren[children] = split ?? _oneRow;
  return split;
}

_SplitBlock? _splitList(List<MarkdownBlockNode> items) {
  final int count = items.length;
  if (count < MarkdownRenderOptions.virtualizedListMinItems) {
    return null;
  }
  final Int32List rows = Int32List(count + 1);
  for (int i = 0; i <= count; i++) {
    rows[i] = i;
  }
  return _SplitBlock(items, null, rows, null);
}

_SplitBlock? _splitContainer(
  List<MarkdownBlockNode> children,
  MarkdownOptions options,
) {
  final List<int> unitStart = <int>[];
  final List<int> rowStart = <int>[];
  List<_SplitBlock?>? nested;
  bool runs = false;
  int rows = 0;
  int i = 0;
  while (i < children.length) {
    int end = i + 1;
    while (end < children.length &&
        blocksMayShareBlockLink(children[end - 1], children[end])) {
      end++;
    }
    final _SplitBlock? inner = end == i + 1
        ? _splitOf(children[i], options)
        : null;
    if (end > i + 1) {
      runs = true;
    }
    if (inner != null) {
      (nested ??= List<_SplitBlock?>.filled(
        children.length,
        null,
      ))[unitStart.length] = inner;
    }
    unitStart.add(i);
    rowStart.add(rows);
    rows += inner?.rowCount ?? 1;
    i = end;
  }
  if (rows < MarkdownRenderOptions.virtualizedListMinItems) {
    return null;
  }
  final int units = unitStart.length;
  unitStart.add(children.length);
  rowStart.add(rows);
  return _SplitBlock(
    children,
    runs ? Int32List.fromList(unitStart) : null,
    Int32List.fromList(rowStart),
    nested?.sublist(0, units),
  );
}

/// What a split ancestor reports on the row that closes it: its omissions,
/// leaving out an HTML block's rest when its last resolved block carries
/// that rest, so the rest is listed once.
List<MarkdownOmission> _closingNoticesOf(MarkdownBlockNode ancestor) {
  final List<MarkdownOmission> omissions = ancestor.omissions;
  if (ancestor is! HtmlBlockNode ||
      omissions.isEmpty ||
      htmlRestFollowsFragment(resolveHtmlBlockFragment(ancestor))) {
    return omissions;
  }
  return <MarkdownOmission>[
    for (final MarkdownOmission o in omissions)
      if (o.kind != MarkdownOmissionKind.htmlBlockRest) o,
  ];
}

/// One sliver row of a view: a whole top-level block, or one row of a top
/// block that splits into rows.
@immutable
final class MarkdownRowDescriptor {
  const MarkdownRowDescriptor._(
    this._table,
    this._row, {
    required this.visibleIndex,
    required this.path,
    required this.blocks,
    required this.childIndices,
    required this.rowInBlock,
    required this.listItemIndex,
    required this.closingNotices,
    required this.trailingNotices,
    required this.openedAncestors,
    required this.closedAncestors,
  });

  final MarkdownRowTable _table;
  final int _row;

  /// Index of the row's top-level block in the view's visible blocks.
  final int visibleIndex;

  /// The blocks from the top-level block down to the block this row builds:
  /// `[top]` when the top block is one row; otherwise every split ancestor,
  /// then the row's block (the first of [blocks]).
  final List<MarkdownBlockNode> path;

  /// The blocks this row builds, in order: `path.last` alone, or the run of
  /// consecutive blocks from `path.last` that may share one link and so stay
  /// one row: children of `path[path.length - 2]`, or, when [path] holds
  /// one block, top-level blocks from [visibleIndex] on.
  final List<MarkdownBlockNode> blocks;

  /// For each ancestor `path[j]`, the index of `path[j + 1]` among its
  /// [rowChildrenOf]; empty when the top block is one row.
  final List<int> childIndices;

  /// Position of this row among the rows of its top block, or `null` when
  /// the top block is one row.
  ///
  /// A reading place's item index, a mounted row's registration with the
  /// controller and a row decoration's item index read this.
  final int? rowInBlock;

  /// Index of `path.last` in the items of the list that holds it, or `null`
  /// when `path.last` is not a [ListItemNode].
  ///
  /// The item builder and the ordered-list reuse check read this.
  final int? listItemIndex;

  /// For each split block this row is the last row of, innermost first
  /// (`path[path.length - 2]` outward, one list per closed ancestor), the
  /// omissions that block draws below its children on this row; never those
  /// of `path.last`, which its own block builder draws.
  ///
  /// Each split block's builder reads its own list
  /// ([closingNoticesAt]) and draws it inside its own wrappers, so the
  /// innermost block's notices come first.
  final List<List<MarkdownOmission>> closingNotices;

  /// The omissions of the split blocks this row is the last row of,
  /// innermost first: [closingNotices] flattened.
  final List<MarkdownOmission> trailingNotices;

  /// Number of the innermost ancestors (`path[path.length - 2]` outward)
  /// whose first row this is.
  final int openedAncestors;

  /// Number of the innermost ancestors (`path[path.length - 2]` outward)
  /// whose last row this is.
  final int closedAncestors;

  /// Whether this row is the first row of its ancestor `path[level]`.
  bool opens(int level) => level >= path.length - 1 - openedAncestors;

  /// Whether this row is the last row of its ancestor `path[level]`.
  bool closes(int level) => level >= path.length - 1 - closedAncestors;

  /// The notices the ancestor `path[level]` draws on this row: its list in
  /// [closingNotices] when this row closes it, otherwise none.
  List<MarkdownOmission> closingNoticesAt(int level) {
    final int inner = path.length - 2 - level;
    return inner < closingNotices.length
        ? closingNotices[inner]
        : const <MarkdownOmission>[];
  }

  /// Index among the [rowChildrenOf] of `path[path.length - 2]` of the last
  /// block this row builds; read only on a row of a split block.
  int get lastChildIndex => childIndices.last + blocks.length - 1;

  /// Whether this row builds the block whose id is [blockId].
  bool builds(String blockId) {
    for (final MarkdownBlockNode b in blocks) {
      if (b.blockId == blockId) {
        return true;
      }
    }
    return false;
  }

  /// Whether one of [blocks] hosts a floated image.
  bool get hostsFloats => _table._hostsFloats(_row);
}

/// The sliver rows of a view's visible top-level blocks: one row per block,
/// one row per run of consecutive blocks that may share one link, and, for
/// each block that splits into rows, one row per row unit of its children
/// at every depth.
///
/// Built by [rowTableOf]; the sliver and the controller attached to it read
/// the same table.
final class MarkdownRowTable {
  MarkdownRowTable._(
    this._blocks,
    this._starts,
    this._splits,
    this._options,
    this._virtualize,
    this.rowCount,
  );

  final List<MarkdownBlockNode> _blocks;

  /// First row of each block, with the row count at the end, or `null` when
  /// rows equal blocks. The blocks of one link run share their run's row.
  final Int32List? _starts;

  /// How each block splits, `null` for a block that is one row; `null` when
  /// no block splits.
  final List<_SplitBlock?>? _splits;

  final MarkdownOptions _options;
  final bool _virtualize;

  /// Tables built by a scan of their whole block list so far, counted in
  /// debug builds only; a table read from the table of the block list an
  /// edit replaced is not counted.
  @visibleForTesting
  static int debugScanCount = 0;

  static MarkdownRowTable _build(
    List<MarkdownBlockNode> blocks,
    MarkdownOptions fallbackOptions,
    bool virtualize,
  ) {
    assert(() {
      debugScanCount++;
      return true;
    }());
    Int32List? starts;
    List<_SplitBlock?>? splits;
    int rows = 0;
    int i = 0;
    while (i < blocks.length) {
      // A run of consecutive blocks that may share one link is one row, so
      // the link stays one target, as inside a container.
      int end = i + 1;
      while (end < blocks.length &&
          blocksMayShareBlockLink(blocks[end - 1], blocks[end])) {
        end++;
      }
      final _SplitBlock? split = virtualize && end == i + 1
          ? _splitOf(blocks[i], fallbackOptions)
          : null;
      if (starts == null && (split != null || end > i + 1)) {
        starts = Int32List(blocks.length + 1);
        for (int j = 0; j < i; j++) {
          starts[j] = j;
        }
      }
      if (split != null) {
        (splits ??= List<_SplitBlock?>.filled(blocks.length, null))[i] = split;
      }
      if (starts != null) {
        for (int j = i; j < end; j++) {
          starts[j] = rows;
        }
      }
      rows += split?.rowCount ?? 1;
      i = end;
    }
    starts?[blocks.length] = rows;
    return MarkdownRowTable._(
      blocks,
      starts,
      splits,
      fallbackOptions,
      virtualize,
      rows,
    );
  }

  /// The table of [blocks], the block list that replaces [previous]'s, read
  /// from [previous] without a scan when its rows are whole blocks and the
  /// edit keeps them whole, or `null` when the edit may not.
  ///
  /// The blocks the two lists start with and end with as the same block
  /// instances keep their rows; they are matched by identity alone. The
  /// edit keeps every row whole when no block between them splits and no
  /// pair of neighbours that holds one of those blocks, or that the edit
  /// brought together, may share a link; only those blocks are read for a
  /// split and only those pairs for a link.
  static MarkdownRowTable? _wholeRowsAfterEdit(
    MarkdownRowTable previous,
    List<MarkdownBlockNode> blocks,
  ) {
    if (!previous.rowsAreBlocks) {
      return null;
    }
    final List<MarkdownBlockNode> before = previous._blocks;
    final int count = blocks.length;
    final int shorter = math.min(count, before.length);
    int start = 0;
    while (start < shorter && identical(before[start], blocks[start])) {
      start++;
    }
    int end = count;
    int beforeEnd = before.length;
    while (end > start &&
        beforeEnd > start &&
        identical(before[beforeEnd - 1], blocks[end - 1])) {
      end--;
      beforeEnd--;
    }
    if (previous._virtualize) {
      for (int i = start; i < end; i++) {
        if (_splitOf(blocks[i], previous._options) != null) {
          return null;
        }
      }
    }
    final int lastPair = math.min(count - 1, end);
    for (int i = math.max(1, start); i <= lastPair; i++) {
      if (blocksMayShareBlockLink(blocks[i - 1], blocks[i])) {
        return null;
      }
    }
    return MarkdownRowTable._(
      blocks,
      null,
      null,
      previous._options,
      previous._virtualize,
      count,
    );
  }

  /// Number of rows.
  final int rowCount;

  /// Whether some block splits into rows.
  bool get hasSplitBlocks => _splits != null;

  /// Whether every row builds exactly one whole block: no block splits and
  /// no run of blocks shares a row.
  bool get rowsAreBlocks => _starts == null;

  /// Whether the table was built with
  /// [MarkdownRenderOptions.virtualizeContainerItems] on, so blocks may
  /// split.
  bool get virtualizesContainerItems => _virtualize;

  /// Every row, in order. A row's descriptor is made when it is first read.
  late final List<MarkdownRowDescriptor> rows = _RowList(this);

  List<MarkdownRowDescriptor?>? _descriptors;

  MarkdownRowDescriptor _descriptorAt(int row) {
    final List<MarkdownRowDescriptor?> made = _descriptors ??=
        List<MarkdownRowDescriptor?>.filled(rowCount, null);
    return made[row] ??= _describe(row);
  }

  MarkdownRowDescriptor _describe(int row) {
    final Int32List? starts = _starts;
    int block = starts == null ? row : _blockOfRow(starts, row);
    _SplitBlock? split = _splits?[block];
    if (split == null) {
      // [_blockOfRow] gives the last block of a link run's row.
      final int last = block;
      while (starts != null && block > 0 && starts[block - 1] == row) {
        block--;
      }
      final List<MarkdownBlockNode> whole =
          List<MarkdownBlockNode>.unmodifiable(<MarkdownBlockNode>[
            _blocks[block],
          ]);
      return MarkdownRowDescriptor._(
        this,
        row,
        visibleIndex: block,
        path: whole,
        blocks: last == block
            ? whole
            : List<MarkdownBlockNode>.unmodifiable(
                _blocks.sublist(block, last + 1),
              ),
        childIndices: const <int>[],
        rowInBlock: null,
        listItemIndex: null,
        closingNotices: const <List<MarkdownOmission>>[],
        trailingNotices: const <MarkdownOmission>[],
        openedAncestors: 0,
        closedAncestors: 0,
      );
    }
    final MarkdownBlockNode top = _blocks[block];
    final int rowInBlock = row - starts![block];
    final List<MarkdownBlockNode> path = <MarkdownBlockNode>[top];
    final List<int> childIndices = <int>[];
    final List<bool> firsts = <bool>[];
    final List<bool> lasts = <bool>[];
    int rel = rowInBlock;
    List<MarkdownBlockNode> built = const <MarkdownBlockNode>[];
    while (true) {
      final _SplitBlock current = split!;
      firsts.add(rel == 0);
      lasts.add(rel == current.rowCount - 1);
      final int unit = current.unitOfRow(rel);
      final int first = current.firstChildOf(unit);
      path.add(current.children[first]);
      childIndices.add(first);
      final _SplitBlock? inner = current.nestedOf(unit);
      if (inner == null) {
        built = current.children.sublist(first, current.endChildOf(unit));
        break;
      }
      rel -= current.firstRowOf(unit);
      split = inner;
    }
    int opened = 0;
    while (opened < firsts.length && firsts[firsts.length - 1 - opened]) {
      opened++;
    }
    int closed = 0;
    final List<List<MarkdownOmission>> levels = <List<MarkdownOmission>>[];
    final List<MarkdownOmission> notices = <MarkdownOmission>[];
    while (closed < lasts.length && lasts[lasts.length - 1 - closed]) {
      final List<MarkdownOmission> level = _closingNoticesOf(
        path[path.length - 2 - closed],
      );
      levels.add(level);
      notices.addAll(level);
      closed++;
    }
    return MarkdownRowDescriptor._(
      this,
      row,
      visibleIndex: block,
      path: List<MarkdownBlockNode>.unmodifiable(path),
      blocks: List<MarkdownBlockNode>.unmodifiable(built),
      childIndices: List<int>.unmodifiable(childIndices),
      rowInBlock: rowInBlock,
      listItemIndex: path.last is ListItemNode ? childIndices.last : null,
      closingNotices: levels.isEmpty
          ? const <List<MarkdownOmission>>[]
          : List<List<MarkdownOmission>>.unmodifiable(levels),
      trailingNotices: notices.isEmpty
          ? const <MarkdownOmission>[]
          : List<MarkdownOmission>.unmodifiable(notices),
      openedAncestors: opened,
      closedAncestors: closed,
    );
  }

  static int _blockOfRow(Int32List starts, int row) {
    int low = 0;
    int high = starts.length - 2;
    while (low < high) {
      final int mid = (low + high + 1) >> 1;
      if (starts[mid] <= row) {
        low = mid;
      } else {
        high = mid - 1;
      }
    }
    return low;
  }

  /// First row of the visible block at [visibleIndex].
  int rowOfVisibleIndex(int visibleIndex) {
    final Int32List? starts = _starts;
    return starts == null ? visibleIndex : starts[visibleIndex];
  }

  /// Number of rows of the visible block at [visibleIndex]: more than one
  /// exactly when the block splits; one for a block of a link run, which
  /// shares its row with the run.
  int rowCountOfBlock(int visibleIndex) {
    final Int32List? starts = _starts;
    return starts == null
        ? 1
        : math.max(1, starts[visibleIndex + 1] - starts[visibleIndex]);
  }

  Map<String, int>? _rowOfId;

  /// Row of the block whose [MarkdownBlockNode.blockId] is [id], or `null`:
  /// the row of an unsplit top block, the row of a link run for each of its
  /// blocks, the first row of a split block at any depth, and the row of
  /// every block a row builds.
  int? rowOfId(String id) {
    Map<String, int>? map = _rowOfId;
    if (map == null) {
      map = <String, int>{};
      for (int i = 0; i < _blocks.length; i++) {
        final int first = rowOfVisibleIndex(i);
        map[_blocks[i].blockId] = first;
        final _SplitBlock? split = _splits?[i];
        if (split != null) {
          _mapRows(split, first, map);
        }
      }
      _rowOfId = map;
    }
    return map[id];
  }

  static void _mapRows(_SplitBlock split, int first, Map<String, int> map) {
    for (int u = 0; u < split.unitCount; u++) {
      final int row = first + split.firstRowOf(u);
      for (int c = split.firstChildOf(u); c < split.endChildOf(u); c++) {
        map[split.children[c].blockId] = row;
      }
      final _SplitBlock? inner = split.nestedOf(u);
      if (inner != null) {
        _mapRows(inner, row, map);
      }
    }
  }

  /// One byte per row, `1` where a block the row builds hosts a float;
  /// empty when no visible top block hosts a float, so only then is a row
  /// read.
  late final Uint8List _floatFlags = _readFloatFlags();

  Uint8List _readFloatFlags() {
    bool any = false;
    for (int i = 0; i < _blocks.length && !any; i++) {
      any = floatCountOf(_blocks[i], fallbackOptions: _options) > 0;
    }
    if (!any) {
      return Uint8List(0);
    }
    final Uint8List flags = Uint8List(rowCount);
    for (int r = 0; r < rowCount; r++) {
      for (final MarkdownBlockNode b in _descriptorAt(r).blocks) {
        if (floatCountOf(b, fallbackOptions: _options) > 0) {
          flags[r] = 1;
          break;
        }
      }
    }
    return flags;
  }

  bool _hostsFloats(int row) {
    final Uint8List flags = _floatFlags;
    return flags.isNotEmpty && flags[row] == 1;
  }

  /// The rows that build a block hosting a float, ascending; empty when no
  /// visible top block hosts a float.
  late final Int32List floatHostRows = _readFloatHostRows();

  Int32List _readFloatHostRows() {
    final Uint8List flags = _floatFlags;
    int count = 0;
    for (int r = 0; r < flags.length; r++) {
      count += flags[r];
    }
    final Int32List out = Int32List(count);
    int at = 0;
    for (int r = 0; r < flags.length; r++) {
      if (flags[r] == 1) {
        out[at++] = r;
      }
    }
    return out;
  }
}

/// The rows of a [MarkdownRowTable], read-only and described on first read.
final class _RowList extends ListBase<MarkdownRowDescriptor> {
  _RowList(this._table);

  final MarkdownRowTable _table;

  @override
  int get length => _table.rowCount;

  @override
  set length(int newLength) =>
      throw UnsupportedError('The rows of a table cannot change.');

  @override
  MarkdownRowDescriptor operator [](int index) {
    RangeError.checkValidIndex(index, this, 'index', _table.rowCount);
    return _table._descriptorAt(index);
  }

  @override
  void operator []=(int index, MarkdownRowDescriptor value) =>
      throw UnsupportedError('The rows of a table cannot change.');
}

final Expando<MarkdownRowTable> _tablesByBlocks = Expando<MarkdownRowTable>(
  'rowTableOf',
);

/// The rows of [visibleBlocks], a view's visible top-level blocks.
///
/// A maximal run of consecutive blocks that may share one link
/// ([blocksMayShareBlockLink]) is one row under either flag, so the link is
/// one target. With [virtualizeContainerItems] on, a block whose rows reach
/// [MarkdownRenderOptions.virtualizedListMinItems] gives one row per row
/// unit of its [rowChildrenOf], each child splitting again by the same rule;
/// every other block, and every block with the flag off, gives one row. The
/// table is kept on the [visibleBlocks] list and built again only for
/// another [fallbackOptions] instance or flag, so every host that shows one
/// block list scans it once.
///
/// A host that shows an edited document passes the table of the block list
/// the edit replaced as [previous]: when that table's rows are whole blocks
/// under the same options instance and flag, and the edit keeps them whole,
/// the table is read from it. The blocks the edit kept are matched to the
/// previous list by identity alone; only the blocks it changed are read for
/// splits, and only the neighbour pairs at the edit's ends for a shared
/// link, so an edit to a long document reads no kept block's content.
MarkdownRowTable rowTableOf(
  List<MarkdownBlockNode> visibleBlocks, {
  required MarkdownOptions fallbackOptions,
  required bool virtualizeContainerItems,
  MarkdownRowTable? previous,
}) {
  final MarkdownRowTable? known = _tablesByBlocks[visibleBlocks];
  if (known != null &&
      identical(known._options, fallbackOptions) &&
      known._virtualize == virtualizeContainerItems) {
    return known;
  }
  final MarkdownRowTable table =
      (previous != null &&
              identical(previous._options, fallbackOptions) &&
              previous._virtualize == virtualizeContainerItems
          ? MarkdownRowTable._wholeRowsAfterEdit(previous, visibleBlocks)
          : null) ??
      MarkdownRowTable._build(
        visibleBlocks,
        fallbackOptions,
        virtualizeContainerItems,
      );
  _tablesByBlocks[visibleBlocks] = table;
  return table;
}

final Expando<MarkdownRowTable> _tablesByBlock = Expando<MarkdownRowTable>(
  'splitRowsOf',
);

/// The rows the top-level [block] splits into under
/// [MarkdownRenderOptions.virtualizeContainerItems], as a table of [block]
/// alone, or `null` when it is one row.
///
/// Read where no host table is at hand, to map a place onto the rows a
/// virtualizing view would build.
MarkdownRowTable? splitRowsOf(
  MarkdownBlockNode block, {
  required MarkdownOptions fallbackOptions,
}) {
  if (rowChildrenOf(block, fallbackOptions: fallbackOptions) == null) {
    return null;
  }
  MarkdownRowTable? table = _tablesByBlock[block];
  if (table == null || !identical(table._options, fallbackOptions)) {
    table = MarkdownRowTable._build(
      List<MarkdownBlockNode>.unmodifiable(<MarkdownBlockNode>[block]),
      fallbackOptions,
      true,
    );
    _tablesByBlock[block] = table;
  }
  return table.hasSplitBlocks ? table : null;
}

/// Layout facts a row of a split block takes from the blocks above it.
///
/// Holds one link per ancestor of the row (its descriptor's path without
/// the last block), outermost first: a list's [MarkdownListRowPlan], or a
/// container's [MarkdownContainerRowPlan].
final class MarkdownRowPlan {
  /// Creates the plan of a row whose ancestors give [links].
  MarkdownRowPlan(List<MarkdownRowPlanLink> links)
    : links = List<MarkdownRowPlanLink>.unmodifiable(links);

  /// One link per ancestor, outermost first.
  final List<MarkdownRowPlanLink> links;

  /// The plan of the list that holds the row's block, or `null` when its
  /// parent is not a list.
  MarkdownListRowPlan? get listPlan => switch (links.lastOrNull) {
    final MarkdownListRowPlan plan => plan,
    _ => null,
  };

  /// Whether [other] lays the row out exactly as this plan does, link by
  /// link.
  bool sameLayout(MarkdownRowPlan other) {
    if (links.length != other.links.length) {
      return false;
    }
    for (int i = 0; i < links.length; i++) {
      final MarkdownRowPlanLink a = links[i];
      final MarkdownRowPlanLink b = other.links[i];
      if (!identical(a, b) && !a.sameLayoutAs(b)) {
        return false;
      }
    }
    return true;
  }
}
