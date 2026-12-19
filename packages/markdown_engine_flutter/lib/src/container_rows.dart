import 'dart:collection' show ListBase;
import 'dart:typed_data' show Int32List, Uint8List;

import 'package:flutter/foundation.dart' show immutable, visibleForTesting;
import 'package:markdown_engine/markdown_engine.dart';
// ignore: implementation_imports
import 'package:markdown_engine/src/ast.dart' show rawListItems;
// ignore: implementation_imports
import 'package:markdown_engine/src/float_hosts.dart' show floatCountOf;

import 'block_renderer.dart' show MarkdownListRowPlan;
import 'render_options.dart';

/// The blocks [block] may split into, one sliver row each, or `null` for a
/// block that is always one row.
///
/// A top-level [ListNode] may split into its items; [splitRowCountOf] says
/// whether it does.
List<MarkdownBlockNode>? rowChildrenOf(
  MarkdownBlockNode block, {
  required MarkdownOptions fallbackOptions,
}) => block is ListNode ? rawListItems(block) : null;

/// Number of rows the top-level [block] splits into when
/// [MarkdownRenderOptions.virtualizeContainerItems] is on, or `null` when it
/// is one row: its [rowChildrenOf], when they reach
/// [MarkdownRenderOptions.virtualizedListMinItems].
int? splitRowCountOf(
  MarkdownBlockNode block, {
  required MarkdownOptions fallbackOptions,
}) {
  final List<MarkdownBlockNode>? children = rowChildrenOf(
    block,
    fallbackOptions: fallbackOptions,
  );
  return children != null &&
          children.length >= MarkdownRenderOptions.virtualizedListMinItems
      ? children.length
      : null;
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
    required this.rowInBlock,
    required this.listItemIndex,
    required this.trailingNotices,
  });

  final MarkdownRowTable _table;
  final int _row;

  /// Index of the row's top-level block in the view's visible blocks.
  final int visibleIndex;

  /// The blocks from the top-level block down to the block this row builds:
  /// `[top]` when the top block is one row, `[list, item]` for an item row
  /// of a split list.
  final List<MarkdownBlockNode> path;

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

  /// The omissions of the split blocks this row is the last row of,
  /// innermost first; never those of `path.last`, which its own block
  /// builder draws.
  final List<MarkdownOmission> trailingNotices;

  /// Whether `path.last` hosts a floated image.
  bool get hostsFloats => _table._hostsFloats(_row);
}

/// The sliver rows of a view's visible top-level blocks: one row per block,
/// and one row per child of each block that splits into rows.
///
/// Built by [rowTableOf]; the sliver and the controller attached to it read
/// the same table.
final class MarkdownRowTable {
  MarkdownRowTable._(
    this._blocks,
    this._starts,
    this._options,
    this._virtualize,
    this.rowCount,
  );

  final List<MarkdownBlockNode> _blocks;

  /// First row of each block, with the row count at the end, or `null` when
  /// no block splits and rows equal blocks.
  final Int32List? _starts;

  final MarkdownOptions _options;
  final bool _virtualize;

  /// Tables built so far, counted in debug builds only.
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
    if (!virtualize) {
      return MarkdownRowTable._(
        blocks,
        null,
        fallbackOptions,
        virtualize,
        blocks.length,
      );
    }
    Int32List? starts;
    int rows = 0;
    for (int i = 0; i < blocks.length; i++) {
      final int? split = splitRowCountOf(
        blocks[i],
        fallbackOptions: fallbackOptions,
      );
      if (split != null && starts == null) {
        starts = Int32List(blocks.length + 1);
        for (int j = 0; j < i; j++) {
          starts[j] = j;
        }
      }
      starts?[i] = rows;
      rows += split ?? 1;
    }
    starts?[blocks.length] = rows;
    return MarkdownRowTable._(
      blocks,
      starts,
      fallbackOptions,
      virtualize,
      rows,
    );
  }

  /// Number of rows.
  final int rowCount;

  /// Whether some block splits into rows.
  bool get hasSplitBlocks => _starts != null;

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
    final int block = starts == null ? row : _blockOfRow(starts, row);
    final MarkdownBlockNode top = _blocks[block];
    final List<MarkdownBlockNode>? children = _childrenOfSplit(block);
    if (children == null) {
      return MarkdownRowDescriptor._(
        this,
        row,
        visibleIndex: block,
        path: List<MarkdownBlockNode>.unmodifiable(<MarkdownBlockNode>[top]),
        rowInBlock: null,
        listItemIndex: null,
        trailingNotices: const <MarkdownOmission>[],
      );
    }
    final int k = row - starts![block];
    final MarkdownBlockNode child = children[k];
    return MarkdownRowDescriptor._(
      this,
      row,
      visibleIndex: block,
      path: List<MarkdownBlockNode>.unmodifiable(<MarkdownBlockNode>[
        top,
        child,
      ]),
      rowInBlock: k,
      listItemIndex: child is ListItemNode ? k : null,
      trailingNotices: k == children.length - 1
          ? top.omissions
          : const <MarkdownOmission>[],
    );
  }

  /// The children of the visible block at [visibleIndex] when it splits into
  /// rows, or `null` when it is one row.
  List<MarkdownBlockNode>? _childrenOfSplit(int visibleIndex) =>
      rowCountOfBlock(visibleIndex) > 1
      ? rowChildrenOf(_blocks[visibleIndex], fallbackOptions: _options)
      : null;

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
  /// exactly when the block splits.
  int rowCountOfBlock(int visibleIndex) {
    final Int32List? starts = _starts;
    return starts == null ? 1 : starts[visibleIndex + 1] - starts[visibleIndex];
  }

  Map<String, int>? _rowOfId;

  /// Row of the block whose [MarkdownBlockNode.blockId] is [id], or `null`:
  /// the row of an unsplit top block or of a child of a split block, and the
  /// first row of a split top block.
  int? rowOfId(String id) {
    Map<String, int>? map = _rowOfId;
    if (map == null) {
      map = <String, int>{};
      for (int i = 0; i < _blocks.length; i++) {
        final int first = rowOfVisibleIndex(i);
        map[_blocks[i].blockId] = first;
        final List<MarkdownBlockNode>? children = _childrenOfSplit(i);
        if (children != null) {
          for (int k = 0; k < children.length; k++) {
            map[children[k].blockId] = first + k;
          }
        }
      }
      _rowOfId = map;
    }
    return map[id];
  }

  /// The block row [row] builds: its top block, or a child of a split one.
  MarkdownBlockNode _nodeOfRow(int row) {
    final Int32List? starts = _starts;
    if (starts == null) {
      return _blocks[row];
    }
    final int block = _blockOfRow(starts, row);
    final List<MarkdownBlockNode>? children = _childrenOfSplit(block);
    return children == null ? _blocks[block] : children[row - starts[block]];
  }

  /// One byte per row, `1` where the row's block hosts a float; empty when
  /// no visible top block hosts a float, so only then is a row read.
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
      if (floatCountOf(_nodeOfRow(r), fallbackOptions: _options) > 0) {
        flags[r] = 1;
      }
    }
    return flags;
  }

  bool _hostsFloats(int row) {
    final Uint8List flags = _floatFlags;
    return flags.isNotEmpty && flags[row] == 1;
  }

  /// The rows whose block hosts a float, ascending; empty when no visible
  /// top block hosts a float.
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
/// With [virtualizeContainerItems] on, a block [splitRowCountOf] splits
/// gives one row per child; every other block, and every block with the flag
/// off, gives one row. The table is kept on the [visibleBlocks] list and
/// built again only for another [fallbackOptions] instance or flag, so every
/// host that shows one block list scans it once.
MarkdownRowTable rowTableOf(
  List<MarkdownBlockNode> visibleBlocks, {
  required MarkdownOptions fallbackOptions,
  required bool virtualizeContainerItems,
}) {
  final MarkdownRowTable? known = _tablesByBlocks[visibleBlocks];
  if (known != null &&
      identical(known._options, fallbackOptions) &&
      known._virtualize == virtualizeContainerItems) {
    return known;
  }
  final MarkdownRowTable table = MarkdownRowTable._build(
    visibleBlocks,
    fallbackOptions,
    virtualizeContainerItems,
  );
  _tablesByBlocks[visibleBlocks] = table;
  return table;
}

/// Layout facts a row of a split block takes from the blocks above it.
///
/// Holds one link per ancestor of the row (its descriptor's path without
/// the last block), outermost first: a list's [MarkdownListRowPlan], or
/// `null` for an ancestor that is not a list.
final class MarkdownRowPlan {
  /// Creates the plan of a row whose ancestors give [links].
  MarkdownRowPlan(List<MarkdownListRowPlan?> links)
    : links = List<MarkdownListRowPlan?>.unmodifiable(links);

  /// One link per ancestor, outermost first.
  final List<MarkdownListRowPlan?> links;

  /// The plan of the list that holds the row's block, or `null` when its
  /// parent is not a list.
  MarkdownListRowPlan? get listPlan => links.isEmpty ? null : links.last;

  /// Whether [other] lays the row out exactly as this plan does, link by
  /// link.
  bool sameLayout(MarkdownRowPlan other) {
    if (links.length != other.links.length) {
      return false;
    }
    for (int i = 0; i < links.length; i++) {
      final MarkdownListRowPlan? a = links[i];
      final MarkdownListRowPlan? b = other.links[i];
      if (a == null || b == null) {
        if (a != b) {
          return false;
        }
      } else if (!identical(a, b) && !a.sameLayout(b)) {
        return false;
      }
    }
    return true;
  }
}
