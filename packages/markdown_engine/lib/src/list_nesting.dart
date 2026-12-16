/// GitHub's list nesting rule: a list inside ten lists of its own kind does
/// not nest any deeper.
///
/// The one owner of the rule's facts ([ListAncestry], [placementOf]) and of
/// its application to a resolved top-level block
/// ([applyGitHubListNesting]). Package-internal.
library;

import 'package:meta/meta.dart';

import 'ast.dart';
import 'debug_counters.dart';

/// How many lists of one kind a list may sit inside before it is over-deep.
const int _limit = 10;

/// The lists around a block, counted by kind: [ul] bullet lists and [ol]
/// ordered lists.
@immutable
final class ListAncestry {
  /// An ancestry of [ul] bullet lists and [ol] ordered lists.
  const ListAncestry(this.ul, this.ol);

  /// No list around the block.
  static const ListAncestry none = ListAncestry(0, 0);

  /// The ancestry inside a footnote definition, which counts as one ordered
  /// list (GitHub draws the footnotes as an `ol`).
  static const ListAncestry footnote = ListAncestry(0, 1);

  /// The bullet lists around the block.
  final int ul;

  /// The ordered lists around the block.
  final int ol;

  /// The ancestry inside a list of the kind [ordered] names.
  ListAncestry enter({required bool ordered}) =>
      ordered ? ListAncestry(ul, ol + 1) : ListAncestry(ul + 1, ol);

  /// Whether a list of the kind [ordered] names, with this ancestry around
  /// it, is over-deep: it sits inside at least ten lists of its own kind.
  bool overDeep({required bool ordered}) => (ordered ? ol : ul) >= _limit;

  /// Whether a block with this ancestry around it can hold an over-deep
  /// list when its deepest bullet list sits [ulDepth] lists deep in it and
  /// its deepest ordered list [olDepth] lists deep: the deepest list of a
  /// kind has this ancestry's lists of that kind plus the ones above it in
  /// the block around it.
  bool reachesLimit({required int ulDepth, required int olDepth}) =>
      (ulDepth > 0 && ul + ulDepth - 1 >= _limit) ||
      (olDepth > 0 && ol + olDepth - 1 >= _limit);

  @override
  bool operator ==(Object other) =>
      other is ListAncestry && other.ul == ul && other.ol == ol;

  @override
  int get hashCode => Object.hash(ul, ol);

  @override
  String toString() => 'ListAncestry($ul, $ol)';
}

/// Where an over-deep list goes.
enum ListPlacement {
  /// Its items join the list that holds its parent item, right after that
  /// item; the item's later blocks join the last of them.
  spliceIntoParentList,

  /// It stays where it is and holds its own items and those hoisted from
  /// the lists below it.
  keepAsHost,
}

/// Where an over-deep list whose parent is a list item ([parentIsItem]) or
/// any other block goes.
ListPlacement placementOf({required bool parentIsItem}) => parentIsItem
    ? ListPlacement.spliceIntoParentList
    : ListPlacement.keepAsHost;

final DebugCounterSlot<DebugStepCount> _walkedTopLevelBlocks =
    DebugCounterSlot<DebugStepCount>();

/// Runs [action] and returns its result paired with the number of top-level
/// blocks [applyGitHubListNesting] walked inside it. Counted in debug builds
/// only.
@visibleForTesting
(T, int) countListNestingWalks<T>(T Function() action) {
  final DebugStepCount counter = DebugStepCount();
  final T result = _walkedTopLevelBlocks.run(counter, action);
  return (result, counter.count);
}

final DebugCounterSlot<DebugStepCount> _markReads =
    DebugCounterSlot<DebugStepCount>();

/// Counts one read of a mark the rule keeps off the blocks themselves:
/// [isListNestingRebuilt], or the block parser's mark of a raw block whose
/// lists the rule may move. Counted in debug builds only.
@pragma('vm:prefer-inline')
void debugCountListNestingMarkRead() {
  assert(() {
    _markReads.current?.count++;
    return true;
  }());
}

/// Runs [action] and returns its result paired with the number of marks
/// ([debugCountListNestingMarkRead]) read inside it. Counted in debug builds
/// only.
@visibleForTesting
(T, int) countListNestingMarkReads<T>(T Function() action) {
  final DebugStepCount counter = DebugStepCount();
  final T result = _markReads.run(counter, action);
  return (result, counter.count);
}

/// The content identities of the top-level blocks [applyGitHubListNesting]
/// rebuilt. A shifted or rebound copy carries its source's identity, so it
/// is found here too.
final Expando<bool> _rebuiltTopLevelBlocks = Expando<bool>();

/// Whether [block] is a top-level block [applyGitHubListNesting] rebuilt,
/// or a copy of one. Incremental carry resolves such a block fresh: its
/// lists differ from the lists the parser read.
bool isListNestingRebuilt(MarkdownBlockNode block) {
  debugCountListNestingMarkRead();
  return _rebuiltTopLevelBlocks[block.contentIdentity] ?? false;
}

/// [topLevel] with every over-deep list placed as GitHub draws it, or
/// [topLevel] itself when no list in it is over-deep.
///
/// A footnote definition starts at [ListAncestry.footnote], every other
/// block at [ListAncestry.none]. Every list adds to the count; block quotes,
/// alerts, disclosures, figures and aligned blocks pass it on. Inner lists
/// are placed first, so a list hoisted from deep inside moves up one list at
/// a time. A node the pass leaves unchanged is returned as the same
/// instance; a node whose items or children change is rebuilt with its block
/// id and every other field kept and its own content identity.
MarkdownBlockNode applyGitHubListNesting(MarkdownBlockNode topLevel) {
  assert(() {
    _walkedTopLevelBlocks.current?.count++;
    return true;
  }());
  final MarkdownBlockNode result = _nestBlock(
    topLevel,
    topLevel is FootnoteDefinitionNode
        ? ListAncestry.footnote
        : ListAncestry.none,
  );
  if (!identical(result, topLevel)) {
    _rebuiltTopLevelBlocks[result.contentIdentity] = true;
  }
  return result;
}

/// [node] with the over-deep lists inside it placed, given the lists
/// [around] it. [node] is never a list item: items are placed by the list
/// that holds them.
MarkdownBlockNode _nestBlock(MarkdownBlockNode node, ListAncestry around) {
  switch (node) {
    case ListNode():
      return _nestList(node, around);
    case BlockQuoteNode():
      final List<MarkdownBlockNode>? children = _nestChildren(
        node.children,
        around,
      );
      return children == null
          ? node
          : createFrozenBlockQuoteNode(
              blockId: node.blockId,
              children: children,
              span: node.span,
            );
    case AlertNode():
      final List<MarkdownBlockNode>? children = _nestChildren(
        node.children,
        around,
      );
      return children == null
          ? node
          : createFrozenAlertNode(
              blockId: node.blockId,
              kind: node.kind,
              title: node.title,
              children: children,
              span: node.span,
            );
    case DetailsBlockNode():
      final List<MarkdownBlockNode>? children = _nestChildren(
        node.children,
        around,
      );
      return children == null
          ? node
          : rebindFrozenDetailsBlock(node, children: children);
    case AlignedBlockNode():
      final List<MarkdownBlockNode>? children = _nestChildren(
        node.children,
        around,
      );
      return children == null
          ? node
          : rebindFrozenAlignedBlock(node, children: children);
    case FigureBlockNode():
      final List<MarkdownBlockNode>? children = _nestChildren(
        node.children,
        around,
      );
      return children == null
          ? node
          : rebindFrozenFigure(node, children: children);
    case FootnoteDefinitionNode():
      final List<MarkdownBlockNode>? children = _nestChildren(
        node.children,
        around,
      );
      return children == null
          ? node
          : createFrozenFootnoteDefinitionNode(
              blockId: node.blockId,
              label: node.label,
              index: node.index,
              referenceCount: node.referenceCount,
              children: children,
              span: node.span,
            );
    default:
      return node;
  }
}

/// [children] of a block that is not a list item, with the over-deep lists
/// inside them placed, or null when none changed. An over-deep list here
/// stays in place ([ListPlacement.keepAsHost]).
List<MarkdownBlockNode>? _nestChildren(
  List<MarkdownBlockNode> children,
  ListAncestry around,
) {
  List<MarkdownBlockNode>? out;
  for (int i = 0; i < children.length; i++) {
    final MarkdownBlockNode child = children[i];
    final MarkdownBlockNode placed = _nestBlock(child, around);
    if (out == null && !identical(placed, child)) {
      out = List<MarkdownBlockNode>.of(children.sublist(0, i));
    }
    out?.add(placed);
  }
  return out == null ? null : freezeFreshList(out);
}

/// [list] with the over-deep lists inside its items placed, given the lists
/// [around] it. Its own kind, numbering and tightness are kept; each item
/// hoisted into it keeps its own effective tightness via [ListItemNode.tight]
/// when that differs from [list]'s tightness.
ListNode _nestList(ListNode list, ListAncestry around) {
  final ListAncestry inside = around.enter(ordered: list.ordered);
  final List<ListItemNode> items = list.items;
  List<ListItemNode>? out;
  for (int i = 0; i < items.length; i++) {
    final ListItemNode item = items[i];
    final List<ListItemNode>? placed = _nestItem(
      item,
      inside,
      hostTight: list.tight,
    );
    if (placed == null) {
      out?.add(item);
      continue;
    }
    out ??= List<ListItemNode>.of(items.sublist(0, i));
    out.addAll(placed);
  }
  if (out == null) {
    return list;
  }
  return createFrozenListNode(
    blockId: list.blockId,
    ordered: list.ordered,
    start: list.start,
    tight: list.tight,
    delimiter: list.delimiter,
    items: freezeFreshList(out),
    span: list.span,
  );
}

/// Returns [item] with its [ListItemNode.tight] override set to [itemTight]
/// when [itemTight] differs from [hostTight], or cleared to `null` when it
/// matches [hostTight].
ListItemNode _hoistItemTightness(
  ListItemNode item,
  bool itemTight,
  bool hostTight,
) {
  final bool? desired = itemTight == hostTight ? null : itemTight;
  if (item.tight == desired) {
    return item;
  }
  return rebindFrozenListItem(item, tight: desired);
}

/// The items [item] becomes in the list that holds it, whose ancestry
/// (that list included) is [inside] and whose tightness is [hostTight], or
/// null when it stays as it is.
///
/// Each over-deep list among [item]'s children is spliced out
/// ([ListPlacement.spliceIntoParentList]): its items follow the item that
/// held it. That item keeps the blocks before the list and ends where the
/// list starts; the blocks after it join the last spliced item, which then
/// ends where [item] ended.
List<ListItemNode>? _nestItem(
  ListItemNode item,
  ListAncestry inside, {
  required bool hostTight,
}) {
  final List<MarkdownBlockNode> children = item.children;
  final bool itemTight = item.tight ?? hostTight;
  List<ListItemNode>? out;
  // The item the next block joins, the blocks it holds so far when they
  // differ from its own, and whether a later block joined it.
  ListItemNode current = item;
  List<MarkdownBlockNode>? currentChildren;
  bool currentGrew = false;
  for (int i = 0; i < children.length; i++) {
    final MarkdownBlockNode child = children[i];
    if (child is ListNode &&
        inside.overDeep(ordered: child.ordered) &&
        placementOf(parentIsItem: true) == ListPlacement.spliceIntoParentList) {
      final ListNode placed = _nestList(child, inside);
      out ??= <ListItemNode>[];
      if (identical(current, item)) {
        out.add(
          _close(
            item,
            currentChildren ?? children.sublist(0, i),
            child.span,
            tight: item.tight,
          ),
        );
      } else if (currentGrew) {
        out.add(
          _close(
            current,
            currentChildren!,
            child.span,
            tight: !itemTight ? (hostTight ? false : null) : current.tight,
          ),
        );
      } else {
        out.add(current);
      }
      final List<ListItemNode> hoisted = placed.items;
      for (int k = 0; k < hoisted.length - 1; k++) {
        out.add(
          _hoistItemTightness(hoisted[k], placed.isItemTight(k), hostTight),
        );
      }
      final int lastIndex = hoisted.length - 1;
      current = _hoistItemTightness(
        hoisted[lastIndex],
        placed.isItemTight(lastIndex),
        hostTight,
      );
      currentChildren = null;
      currentGrew = false;
      continue;
    }
    final MarkdownBlockNode placed = _nestBlock(child, inside);
    if (identical(current, item)) {
      if (currentChildren == null && !identical(placed, child)) {
        currentChildren = children.sublist(0, i);
      }
      currentChildren?.add(placed);
    } else {
      (currentChildren ??= <MarkdownBlockNode>[
        ...current.children,
      ]).add(placed);
      currentGrew = true;
    }
  }
  if (out == null) {
    if (currentChildren == null) {
      return null;
    }
    return <ListItemNode>[
      rebindFrozenListItem(item, children: freezeFreshList(currentChildren)),
    ];
  }
  if (currentGrew) {
    final SourceSpan s = current.span;
    out.add(
      rebindFrozenListItem(
        current,
        children: freezeFreshList(currentChildren!),
        span: SourceSpan(
          startOffset: s.startOffset,
          endOffset: item.span.endOffset,
          startLine: s.startLine,
          endLine: item.span.endLine,
        ),
        tight: !itemTight ? (hostTight ? false : null) : current.tight,
      ),
    );
  } else {
    out.add(current);
  }
  return out;
}

/// Splices any over-deep direct-child [ListNode]s out of [item] when its
/// nested lists have already been placed bottom-up (during HTML conversion),
/// returning the resulting sibling items in the enclosing list whose ancestry
/// is [inside] and tightness is [hostTight], or `null` when no child list
/// splices.
List<ListItemNode>? spliceDirectOverDeepLists(
  ListItemNode item,
  ListAncestry inside, {
  required bool hostTight,
}) {
  final List<MarkdownBlockNode> children = item.children;
  final bool itemTight = item.tight ?? hostTight;
  List<ListItemNode>? out;
  ListItemNode current = item;
  List<MarkdownBlockNode>? currentChildren;
  bool currentGrew = false;
  for (int i = 0; i < children.length; i++) {
    final MarkdownBlockNode child = children[i];
    if (child is ListNode &&
        inside.overDeep(ordered: child.ordered) &&
        placementOf(parentIsItem: true) == ListPlacement.spliceIntoParentList) {
      out ??= <ListItemNode>[];
      if (identical(current, item)) {
        out.add(
          _close(
            item,
            currentChildren ?? children.sublist(0, i),
            child.span,
            tight: item.tight,
          ),
        );
      } else if (currentGrew) {
        out.add(
          _close(
            current,
            currentChildren!,
            child.span,
            tight: !itemTight ? (hostTight ? false : null) : current.tight,
          ),
        );
      } else {
        out.add(current);
      }
      final List<ListItemNode> hoisted = child.items;
      for (int k = 0; k < hoisted.length - 1; k++) {
        out.add(
          _hoistItemTightness(hoisted[k], child.isItemTight(k), hostTight),
        );
      }
      final int lastIndex = hoisted.length - 1;
      current = _hoistItemTightness(
        hoisted[lastIndex],
        child.isItemTight(lastIndex),
        hostTight,
      );
      currentChildren = null;
      currentGrew = false;
      continue;
    }
    if (!identical(current, item)) {
      (currentChildren ??= <MarkdownBlockNode>[...current.children]).add(child);
      currentGrew = true;
    }
  }
  if (out == null) {
    return null;
  }
  if (currentGrew) {
    final SourceSpan s = current.span;
    out.add(
      rebindFrozenListItem(
        current,
        children: freezeFreshList(currentChildren!),
        span: SourceSpan(
          startOffset: s.startOffset,
          endOffset: item.span.endOffset,
          startLine: s.startLine,
          endLine: item.span.endLine,
        ),
        tight: !itemTight ? (hostTight ? false : null) : current.tight,
      ),
    );
  } else {
    out.add(current);
  }
  return out;
}

/// [item] holding [children] and ending where the spliced list spanning
/// [list] starts: on the line before it, or on [item]'s first line when the
/// list starts there.
ListItemNode _close(
  ListItemNode item,
  List<MarkdownBlockNode> children,
  SourceSpan list, {
  required bool? tight,
}) {
  final SourceSpan s = item.span;
  return rebindFrozenListItem(
    item,
    children: freezeFreshList(children),
    span: SourceSpan(
      startOffset: s.startOffset,
      endOffset: list.startOffset,
      startLine: s.startLine,
      endLine: list.startLine > s.startLine ? list.startLine - 1 : s.startLine,
    ),
    tight: tight,
  );
}
