import 'dart:typed_data' show Int32List;

import 'package:flutter/foundation.dart' show visibleForTesting;
import 'package:markdown_engine/markdown_engine.dart';
// ignore: implementation_imports
import 'package:markdown_engine/src/ast.dart' show rawListItems;

import 'render_options.dart';

/// Whether [block] is a top-level list that
/// [MarkdownRenderOptions.virtualizeContainerItems] builds item by item.
///
/// Lists below [MarkdownRenderOptions.virtualizedListMinItems] items, and
/// every other block, are one sliver row each.
bool isVirtualizedList(MarkdownBlockNode block) =>
    block is ListNode &&
    rawListItems(block).length >= MarkdownRenderOptions.virtualizedListMinItems;

/// Maps the sliver rows of a document to its top-level blocks and, for a
/// virtualized list, to the items of that list.
///
/// A virtualized list contributes one row per item; every other block
/// contributes one row. Row `r` of a list at block `b` is item
/// `r - firstRowOfBlock(b)`.
final class MarkdownContainerRows {
  MarkdownContainerRows._(this._blocks, this._starts);

  /// The rows of each block list scanned so far, or [_noItemRows] for a list
  /// with no virtualized list; a document's block list is immutable, so
  /// every host that shows it scans it once.
  static final Expando<Object> _rowsByBlocks = Expando<Object>();

  static final Object _noItemRows = Object();

  /// Returns the rows of [blocks], or `null` when no block is a virtualized
  /// list and rows would equal blocks.
  static MarkdownContainerRows? of(List<MarkdownBlockNode> blocks) {
    final Object? known = _rowsByBlocks[blocks];
    if (known != null) {
      return identical(known, _noItemRows)
          ? null
          : known as MarkdownContainerRows;
    }
    final MarkdownContainerRows? rows = _scan(blocks);
    _rowsByBlocks[blocks] = rows ?? _noItemRows;
    return rows;
  }

  /// Scans of a block list so far, counted in debug builds only.
  @visibleForTesting
  static int debugScanCount = 0;

  static MarkdownContainerRows? _scan(List<MarkdownBlockNode> blocks) {
    assert(() {
      debugScanCount++;
      return true;
    }());
    Int32List? starts;
    int rows = 0;
    for (int i = 0; i < blocks.length; i++) {
      final MarkdownBlockNode block = blocks[i];
      if (isVirtualizedList(block)) {
        starts ??= Int32List(blocks.length + 1);
        starts[i] = rows;
        rows += rawListItems(block as ListNode).length;
      } else {
        if (starts != null) {
          starts[i] = rows;
        }
        rows += 1;
      }
    }
    if (starts == null) {
      return null;
    }
    // Blocks before the first virtualized list start at their own index.
    int firstList = 0;
    while (!isVirtualizedList(blocks[firstList])) {
      starts[firstList] = firstList;
      firstList++;
    }
    starts[blocks.length] = rows;
    return MarkdownContainerRows._(blocks, starts);
  }

  final List<MarkdownBlockNode> _blocks;
  final Int32List _starts;
  Map<String, int>? _rowOfId;

  /// Number of sliver rows.
  int get rowCount => _starts[_blocks.length];

  /// Index of the top-level block that owns [row].
  int blockIndexOfRow(int row) {
    int low = 0;
    int high = _blocks.length - 1;
    while (low < high) {
      final int mid = (low + high + 1) >> 1;
      if (_starts[mid] <= row) {
        low = mid;
      } else {
        high = mid - 1;
      }
    }
    return low;
  }

  /// Index of the item [row] builds, or `null` for an ordinary block row.
  int? itemIndexOfRow(int row) {
    final int block = blockIndexOfRow(row);
    return isVirtualizedList(_blocks[block]) ? row - _starts[block] : null;
  }

  /// First row of the block at [blockIndex].
  int firstRowOfBlock(int blockIndex) => _starts[blockIndex];

  /// Row of the block or list item whose [MarkdownBlockNode.blockId] is [id],
  /// or `null`. A virtualized list itself has no row of its own; its first
  /// item's row is the first row of the list.
  int? rowOfId(String id) {
    Map<String, int>? map = _rowOfId;
    if (map == null) {
      map = <String, int>{};
      for (int i = 0; i < _blocks.length; i++) {
        final MarkdownBlockNode block = _blocks[i];
        if (isVirtualizedList(block)) {
          final List<ListItemNode> items = (block as ListNode).items;
          for (int k = 0; k < items.length; k++) {
            map[items[k].blockId] = _starts[i] + k;
          }
        } else {
          map[block.blockId] = _starts[i];
        }
      }
      _rowOfId = map;
    }
    return map[id];
  }
}
