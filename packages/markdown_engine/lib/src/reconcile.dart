import 'dart:typed_data';

import 'package:meta/meta.dart';

import 'ast.dart';
import 'ast_walkers.dart' show blockContainsHeading;
import 'debug_counters.dart';
import 'document.dart';
import 'html_block_parser.dart'
    show ResolvedHtmlFragment, withResolvedHtmlFragmentBlocks;
import 'html_fold.dart' show addBlockIds, holdSameBlockIds;
import 'inline_parser.dart' show FallbackIdCarryOver;
import 'options.dart';

const int _maxCollisionProbes = 8;
const int _maxCandidateFanout = 16;

/// Work counters recorded during [reconcileBlockIdsForTesting].
@visibleForTesting
final class ReconcileTelemetry {
  /// Number of `blockContentEquals` structural comparisons executed.
  int contentComparisons = 0;

  /// Number of candidate probes across hash buckets, list indices, and pools.
  int bucketProbes = 0;

  /// Combined comparison and candidate-probe count.
  int get totalWork => contentComparisons + bucketProbes;
}

/// Runs [reconcileBlockIds] while recording deterministic work counts in
/// [ReconcileTelemetry].
@visibleForTesting
(MarkdownDocument, ReconcileTelemetry) reconcileBlockIdsForTesting(
  MarkdownDocument previous,
  MarkdownDocument next,
) {
  final ReconcileTelemetry telemetry = ReconcileTelemetry();
  final MarkdownDocument doc = _reconcileBlockIdsImpl(
    previous,
    next,
    telemetry,
  );
  return (doc, telemetry);
}

/// Reconciles block, list-item, and footnote identifiers from [previous] onto
/// [next] across a full reparse.
///
/// Matches top-level [MarkdownBlockNode]s, [ListItemNode]s, item children, and
/// [FootnoteDefinitionNode]s in linear time by common prefix, common suffix,
/// and cursor-indexed [MarkdownBlockNode.contentHash] buckets. Exact-matched
/// nodes preserve both [MarkdownBlockNode.blockId] and
/// [MarkdownBlockNode.contentIdentity]. A changed block of the same type that
/// fills a one-to-one gap between matched neighbours (or the edge of the
/// matched window) keeps the [MarkdownBlockNode.blockId] of its counterpart
/// and takes its new content's [MarkdownBlockNode.contentIdentity] across
/// top-level blocks, the children of [BlockQuoteNode], [AlertNode],
/// [DetailsBlockNode], [AlignedBlockNode], [FigureBlockNode], [ListItemNode],
/// and [FootnoteDefinitionNode], the blocks of all the definitions of a
/// [DefinitionListNode] and of all the cells and captions of a [TableNode],
/// the items of a [ListNode], and footnote definitions in
/// [FootnoteSectionNode] (a paired [HtmlBlockNode] rewrites its pre-resolved
/// child IDs by index, but for Markdown blocks it holds, which pair as a
/// container's children). Lists pair on the items they
/// share before any list or item pairs by position, so an unchanged item that
/// moves to another list keeps its ids, and a list that shares no item with an
/// unpaired list keeps the id of its positional counterpart. A footnote
/// definition pairs with the previous one of its label, and a block that
/// differs in the slugs of its headings alone with the block it is otherwise.
/// Other unmatched containers and items pair only on content evidence (shared
/// items or at least half of child blocks matching by
/// [MarkdownBlockNode.contentHash]), keeping the previous logical
/// [MarkdownBlockNode.blockId] while taking a fresh
/// [MarkdownBlockNode.contentIdentity] (the materialized node itself); all
/// other unmatched nodes receive fresh collision-free identifiers after every
/// preserved identifier (including uncited footnotes) is reserved.
MarkdownDocument reconcileBlockIds(
  MarkdownDocument previous,
  MarkdownDocument next,
) => _reconcileBlockIdsImpl(previous, next, null);

bool _compareBlocks(
  MarkdownBlockNode a,
  MarkdownBlockNode b,
  ReconcileTelemetry? telemetry,
) {
  if (telemetry != null) {
    telemetry.contentComparisons++;
  }
  return blockContentEquals(a, b);
}

bool _compareBlocksNoHash(
  MarkdownBlockNode a,
  MarkdownBlockNode b,
  ReconcileTelemetry? telemetry, {
  bool compareHeadingSlugs = true,
}) {
  if (telemetry != null) {
    telemetry.contentComparisons++;
  }
  return blockContentEqualsNoHash(
    a,
    b,
    compareHeadingSlugs: compareHeadingSlugs,
  );
}

/// Whether [next], which differs from [prev], holds a heading and differs from
/// it in the slugs of its headings alone.
bool _differsInSlugsAlone(
  MarkdownBlockNode prev,
  MarkdownBlockNode next,
  ReconcileTelemetry? telemetry,
) =>
    prev.runtimeType == next.runtimeType &&
    blockContainsHeading(next) &&
    _compareBlocksNoHash(prev, next, telemetry, compareHeadingSlugs: false);

bool _rangeContainsHeading(List<MarkdownBlockNode> list, int start, int end) {
  for (int i = start; i < end; i++) {
    if (blockContainsHeading(list[i])) {
      return true;
    }
  }
  return false;
}

final class _IndexBucket {
  final List<int> indices = <int>[];
  int cursor = 0;
}

final class _PoolItemRef {
  const _PoolItemRef(this.listSlot, this.itemIndex);

  final int listSlot;
  final int itemIndex;
}

final class _PoolBucket {
  final List<_PoolItemRef> entries = <_PoolItemRef>[];
  int cursor = 0;
}

Map<int, _IndexBucket> _buildIndexBuckets<T extends MarkdownBlockNode>(
  List<T> nodes,
  int start,
  int endInclusive,
) {
  final Map<int, _IndexBucket> buckets = <int, _IndexBucket>{};
  for (int i = start; i <= endInclusive; i++) {
    final int h = nodes[i].contentHash;
    (buckets[h] ??= _IndexBucket()).indices.add(i);
  }
  return buckets;
}

int _takeFromIndexBucket<T extends MarkdownBlockNode>(
  _IndexBucket bucket,
  List<T> prevNodes,
  Uint8List prevUsed,
  int prevUsedBase,
  T candidate,
  ReconcileTelemetry? telemetry,
) {
  final List<int> indices = bucket.indices;
  final int len = indices.length;
  while (bucket.cursor < len &&
      prevUsed[indices[bucket.cursor] - prevUsedBase] != 0) {
    bucket.cursor++;
  }
  if (bucket.cursor >= len) {
    return -1;
  }
  final int firstIdx = indices[bucket.cursor];
  if (telemetry != null) {
    telemetry.bucketProbes++;
  }
  if (_compareBlocks(prevNodes[firstIdx], candidate, telemetry)) {
    prevUsed[firstIdx - prevUsedBase] = 1;
    bucket.cursor++;
    return firstIdx;
  }
  int probes = 0;
  for (
    int k = bucket.cursor + 1;
    k < len && probes < _maxCollisionProbes;
    k++
  ) {
    final int idx = indices[k];
    if (prevUsed[idx - prevUsedBase] != 0) {
      continue;
    }
    probes++;
    if (telemetry != null) {
      telemetry.bucketProbes++;
    }
    if (_compareBlocks(prevNodes[idx], candidate, telemetry)) {
      prevUsed[idx - prevUsedBase] = 1;
      return idx;
    }
  }
  return -1;
}

bool _bucketContainsEqualItem(
  _IndexBucket bucket,
  List<ListItemNode> prevItems,
  ListItemNode candidate,
  ReconcileTelemetry? telemetry,
) {
  final List<int> indices = bucket.indices;
  final int limit = indices.length < _maxCollisionProbes
      ? indices.length
      : _maxCollisionProbes;
  for (int k = 0; k < limit; k++) {
    if (telemetry != null) {
      telemetry.bucketProbes++;
    }
    if (_compareBlocks(prevItems[indices[k]], candidate, telemetry)) {
      return true;
    }
  }
  return false;
}

/// The edit a window of blocks was parsed for: where it ended in the previous
/// source, and how far it moved what follows.
typedef WindowEdit = ({int oldEnd, int offsetDelta});

/// Pairs the nodes of two windows that are equal: those at the start of both,
/// those at their end, then the rest by content hash.
///
/// With [edit], the one the next source was made by, the nodes after
/// it pair first, each with the one that starts where it was moved to, then
/// those at the start that did not move: a node keeps its partner whatever
/// equal one the edit put before it or took away.
({int prefixLen, int prevEnd, int nextEnd})
_matchPrefixSuffixHash<T extends MarkdownBlockNode>({
  required List<T> prevNodes,
  required List<T> nextNodes,
  required Int32List matchPrevForNext,
  required Uint8List prevUsed,
  int prevStart = 0,
  int? prevLimit,
  Map<int, _IndexBucket>? prebuiltPrevBuckets,
  bool deferHeadingSlugCompare = false,
  WindowEdit? edit,
  required ReconcileTelemetry? telemetry,
}) {
  final int resolvedPrevLimit = prevLimit ?? prevNodes.length;
  final int prevLen = resolvedPrevLimit - prevStart;
  final int nextLen = nextNodes.length;
  final bool compareSlugs = !deferHeadingSlugCompare;

  // The entry of a pair at the ends of both windows, or [_unmatched]: a pair
  // equal but for the slugs of its headings, which a heading elsewhere
  // numbers, is one block that changed.
  int entryOf(int p, int n) {
    final T prev = prevNodes[prevStart + p];
    final T next = nextNodes[n];
    if (_compareBlocksNoHash(
      prev,
      next,
      telemetry,
      compareHeadingSlugs: compareSlugs,
    )) {
      return prevStart + p;
    }
    return compareSlugs && _differsInSlugsAlone(prev, next, telemetry)
        ? _pairedEntry(prevStart + p)
        : _unmatched;
  }

  int prevEnd = prevLen - 1;
  int nextEnd = nextLen - 1;
  bool pairEnds() {
    final int entry = entryOf(prevEnd, nextEnd);
    if (entry == _unmatched) {
      return false;
    }
    matchPrevForNext[nextEnd] = entry;
    prevUsed[prevEnd] = 1;
    prevEnd--;
    nextEnd--;
    return true;
  }

  if (edit != null) {
    while (prevEnd >= 0 &&
        nextEnd >= 0 &&
        prevNodes[prevStart + prevEnd].span.startOffset >= edit.oldEnd &&
        prevNodes[prevStart + prevEnd].span.startOffset + edit.offsetDelta ==
            nextNodes[nextEnd].span.startOffset &&
        pairEnds()) {}
  }

  int prefixLen = 0;
  // Whether the pair after the prefix was compared, and is not equal.
  bool stoppedAtPair = false;
  while (prefixLen <= prevEnd &&
      prefixLen <= nextEnd &&
      (edit == null ||
          prevNodes[prevStart + prefixLen].span.startOffset ==
              nextNodes[prefixLen].span.startOffset)) {
    final int entry = entryOf(prefixLen, prefixLen);
    if (entry == _unmatched) {
      stoppedAtPair = true;
      break;
    }
    matchPrevForNext[prefixLen] = entry;
    prevUsed[prefixLen] = 1;
    prefixLen++;
  }

  // The pair the prefix stopped at is not compared again: when it is the
  // last of both windows the suffix stops at it too.
  while (prevEnd >= prefixLen &&
      nextEnd >= prefixLen &&
      !(stoppedAtPair && prevEnd == prefixLen && nextEnd == prefixLen) &&
      pairEnds()) {}

  // Only a heading between the two ends can have given the headings after it
  // other slugs.
  if (deferHeadingSlugCompare &&
      nextEnd < nextLen - 1 &&
      _rangeContainsHeading(nextNodes, nextEnd + 1, nextLen) &&
      (_rangeContainsHeading(
            prevNodes,
            prevStart + prefixLen,
            prevStart + prevEnd + 1,
          ) ||
          _rangeContainsHeading(nextNodes, prefixLen, nextEnd + 1))) {
    for (int n = nextEnd + 1; n < nextLen; n++) {
      final int p = matchPrevForNext[n];
      if (blockContainsHeading(nextNodes[n]) &&
          !_compareBlocksNoHash(prevNodes[p], nextNodes[n], telemetry)) {
        matchPrevForNext[n] = _pairedEntry(p);
      }
    }
  }

  // One block left on each side is a pair compared already, which is not
  // equal.
  if (prefixLen <= prevEnd &&
      prefixLen <= nextEnd &&
      !(prevEnd == prefixLen &&
          nextEnd == prefixLen &&
          prebuiltPrevBuckets == null)) {
    final Map<int, _IndexBucket> buckets =
        prebuiltPrevBuckets ??
        _buildIndexBuckets(
          prevNodes,
          prevStart + prefixLen,
          prevStart + prevEnd,
        );
    for (int n = prefixLen; n <= nextEnd; n++) {
      final T candidate = nextNodes[n];
      final _IndexBucket? bucket = buckets[candidate.contentHash];
      if (bucket == null) {
        continue;
      }
      final int p = _takeFromIndexBucket(
        bucket,
        prevNodes,
        prevUsed,
        prevStart,
        candidate,
        telemetry,
      );
      if (p >= 0) {
        matchPrevForNext[n] = p;
      }
    }
  }

  return (prefixLen: prefixLen, prevEnd: prevEnd, nextEnd: nextEnd);
}

/// The entry of an unmatched next block in a match table produced by
/// [_matchPrefixSuffixHash].
const int _unmatched = -1;

/// The entry of a next block paired with the previous block at absolute index
/// [prev], which it is the changed version of: one that differs in the slugs
/// of its headings alone, or one [_pairPositionalGaps] paired.
@pragma('vm:prefer-inline')
int _pairedEntry(int prev) => -2 - prev;

/// The index [_pairedEntry] holds.
@pragma('vm:prefer-inline')
int _pairedPrev(int entry) => -2 - entry;

/// Marks in a list's item match table an item that the leftover pool matched
/// to an item of another previous list: it is neither unmatched nor a
/// neighbour that a positional pair can lean on.
const int _matchedInAnotherList = -0x7fffffff;

/// The absolute index of the previous block the matcher gave [entry], equal
/// or paired, or `-1` when it gave none of the same list.
@pragma('vm:prefer-inline')
int _partnerOf(int entry) => entry >= 0
    ? entry
    : (entry == _unmatched || entry == _matchedInAnotherList
          ? -1
          : _pairedPrev(entry));

/// Pairs by position the blocks that [_matchPrefixSuffixHash] left unmatched
/// in one-to-one gaps.
///
/// An unmatched previous block at window index `p` and an unmatched next
/// block at index `n` are paired when both have the same `runtimeType` and
/// the blocks around them agree: `(p - 1, n - 1)` are matched to each other
/// or both lie before the window, and `(p + 1, n + 1)` are matched to each
/// other or both lie past it. Only the matcher's own matches serve as
/// neighbours, so a gap of any other shape stays unmatched. A paired next
/// entry becomes [_pairedEntry] of it and the previous block is marked
/// used. Footnote sections keep their own reconciliation and never pair here.
///
/// Lists never pair here: an item can move between lists, so every unmatched
/// list goes to [_planUnmatchedListReconciliation], which pairs lists on
/// shared items first. A list gap is recorded in [listPartnersOut] (next
/// index to absolute previous index) instead, as the position that planner
/// falls back to for a list no shared item paired.
void _pairPositionalGaps<T extends MarkdownBlockNode>({
  required List<T> prevNodes,
  required List<T> nextNodes,
  required Int32List matchPrevForNext,
  required Uint8List prevUsed,
  int prevStart = 0,
  int? prevLimit,
  Map<int, int>? listPartnersOut,
}) {
  final int prevLen = (prevLimit ?? prevNodes.length) - prevStart;
  final int nextLen = nextNodes.length;
  if (prevLen <= 0 || nextLen == 0) {
    return;
  }
  List<int>? pairs;
  for (int n = 0; n < nextLen; n++) {
    if (matchPrevForNext[n] != _unmatched) {
      continue;
    }
    final int p;
    if (n == 0) {
      p = 0;
    } else {
      final int before = _partnerOf(matchPrevForNext[n - 1]);
      if (before < 0) {
        continue;
      }
      p = before - prevStart + 1;
    }
    if (p >= prevLen || prevUsed[p] != 0) {
      continue;
    }
    final bool nextAtEnd = n + 1 == nextLen;
    if (nextAtEnd != (p + 1 == prevLen)) {
      continue;
    }
    if (!nextAtEnd &&
        _partnerOf(matchPrevForNext[n + 1]) != prevStart + p + 1) {
      continue;
    }
    final T prev = prevNodes[prevStart + p];
    if (prev.runtimeType != nextNodes[n].runtimeType ||
        prev is FootnoteSectionNode) {
      continue;
    }
    if (prev is ListNode) {
      listPartnersOut?[n] = prevStart + p;
      continue;
    }
    (pairs ??= <int>[])
      ..add(n)
      ..add(p);
  }
  if (pairs == null) {
    return;
  }
  for (int i = 0; i < pairs.length; i += 2) {
    final int p = pairs[i + 1];
    matchPrevForNext[pairs[i]] = _pairedEntry(prevStart + p);
    prevUsed[p] = 1;
  }
}

/// Gives a changed [next] block the `blockId` of the [prev] block it was
/// paired with by position, with [next]'s content and `contentIdentity`.
///
/// A list is paired with [prev] by the list plan, which reconciles its
/// items, and a footnote section by its plan, which pairs its definitions by
/// label; a container reconciles its children, those of all its cells or
/// definitions as one list, through [_planChildBlocks]; every nested block
/// left unmatched takes an id from [allocateId]. An HTML block that gathers no
/// block of a run, as [prev] did, takes an id of its own.
MarkdownBlockNode _pairChangedBlock(
  MarkdownBlockNode prev,
  MarkdownBlockNode next,
  String Function(String) allocateId,
  ReconcileTelemetry? telemetry, {
  required WindowEdit? edit,
  Map<List<MarkdownBlockNode>, SharedChildEnds>? sharedEnds,
}) {
  final List<MarkdownBlockNode>? gathered = gatheredRunBlocksOf(next);
  if (gathered != null) {
    return carryRunAttachment(
      next,
      rebindGatheredRunBlocks(
        next as HtmlBlockNode,
        blockId: prev.blockId,
        blocks: _reconcileChildBlocks(
          gatheredRunBlocksOf(prev) ?? const <MarkdownBlockNode>[],
          gathered,
          allocateId,
          telemetry,
          edit: edit,
          sharedEnds: sharedEnds,
        ),
        contentIdentity: next.contentIdentity,
      ),
    );
  }
  if (next is HtmlBlockNode && gatheredRunBlocksOf(prev) != null) {
    // The blocks [next] holds take ids made from its own, which those [prev]
    // gathered can have and keep elsewhere in the document.
    return rebindBlockIdsWithAllocator(next, allocateId);
  }
  final MarkdownBlockNode? leaf = rebindLeafBlockId(next, prev.blockId);
  if (leaf != null) {
    return leaf;
  }
  if (prev is ListNode && next is ListNode) {
    final Map<int, _PendingListReconcile> plans =
        <int, _PendingListReconcile>{};
    _planUnmatchedListReconciliation(
      prevBlocks: <MarkdownBlockNode>[prev],
      nextBlocks: <MarkdownBlockNode>[next],
      prevListIndices: const <int>[0],
      nextListIndices: const <int>[0],
      positionalListPartners: const <int, int>{0: 0},
      plansOut: plans,
      edit: edit,
      telemetry: telemetry,
    );
    return plans[0]!.materialize(allocateId);
  }
  if (prev is FootnoteSectionNode && next is FootnoteSectionNode) {
    return _planFootnoteSectionReconcile(
      prev,
      next,
      0,
      telemetry,
      edit: edit,
    ).materialize(allocateId);
  }
  return rebindChangedBlock(
    prev,
    next,
    allocateId: allocateId,
    children: (List<MarkdownBlockNode> p, List<MarkdownBlockNode> n) =>
        _reconcileChildBlocks(
          p,
          n,
          allocateId,
          telemetry,
          edit: edit,
          sharedEnds: sharedEnds,
        ),
  );
}

/// The children two child lists of a changed container share, as
/// [reconcileBlockSlice] found them for the list it gave the container:
/// the previous list, and how many children the lists share at their start
/// (the same node) and at their end (a node that holds its pair's id and
/// content identity).
typedef SharedChildEnds = ({List<MarkdownBlockNode> prev, int head, int tail});

/// The child blocks [nextChildren] of a changed container reconciled with
/// its previous ones, [prevChildren].
///
/// The children the two lists share at their start (the same node) and at
/// their end (a node [rebindMatchedBlock] keeps, as for a copy a move made)
/// are the pairs [_planChildBlocks] matches first and rebinds to the next
/// node: they are taken as they are, and the children between them are
/// planned alone.
List<MarkdownBlockNode> _reconcileChildBlocks(
  List<MarkdownBlockNode> prevChildren,
  List<MarkdownBlockNode> nextChildren,
  String Function(String) allocateId,
  ReconcileTelemetry? telemetry, {
  required WindowEdit? edit,
  required Map<List<MarkdownBlockNode>, SharedChildEnds>? sharedEnds,
}) {
  final int prevLen = prevChildren.length;
  final int nextLen = nextChildren.length;
  final int most = prevLen < nextLen ? prevLen : nextLen;
  // The ends a fold that converted the next list knows it shares with the
  // previous one are taken as they are; the scans go on past them.
  final ({int head, int tail})? known = sharedChildEndsOf(
    prevChildren,
    nextChildren,
  );
  final int knownHead = known?.head ?? 0;
  int head = knownHead;
  while (head < most && identical(prevChildren[head], nextChildren[head])) {
    head++;
  }
  final int knownTail = known == null
      ? 0
      : (known.tail < most - head ? known.tail : most - head);
  int tail = knownTail;
  while (tail < most - head &&
      rebindMatchedBlockKeepsNext(
        prevChildren[prevLen - 1 - tail],
        nextChildren[nextLen - 1 - tail],
      )) {
    tail++;
  }
  noteChildPairsCompared(head - knownHead + tail - knownTail + 2);
  if (head == 0 && tail == 0) {
    return _planChildBlocks(
      prevChildren,
      nextChildren,
      telemetry,
      edit: edit,
    ).materialize(allocateId, telemetry);
  }
  assert(() {
    _sharedChildPairs.current?.count += head + tail;
    return true;
  }());
  final List<MarkdownBlockNode> middle = head + tail == nextLen
      ? const <MarkdownBlockNode>[]
      : _planChildBlocks(
          copyListRange(prevChildren, head, prevLen - tail),
          copyListRange(nextChildren, head, nextLen - tail),
          telemetry,
          edit: edit,
        ).materialize(allocateId, telemetry);
  int changed = 0;
  while (changed < middle.length &&
      identical(middle[changed], nextChildren[head + changed])) {
    changed++;
  }
  final List<MarkdownBlockNode> children;
  if (changed == middle.length) {
    // Every child is the next list's own: the list stands as it is.
    children = nextChildren;
  } else {
    final List<MarkdownBlockNode> out = copyListRange(nextChildren, 0);
    for (int i = changed; i < middle.length; i++) {
      out[head + i] = middle[i];
    }
    children = freezeFreshList(out);
    noteReplacedChildRange(
      children,
      nextChildren,
      head + changed,
      head + middle.length,
    );
  }
  sharedEnds?[children] = (prev: prevChildren, head: head, tail: tail);
  return children;
}

final DebugCounterSlot<DebugStepCount> _sharedChildPairs =
    DebugCounterSlot<DebugStepCount>();

/// Runs [action] and returns its result paired with the number of child
/// pairs the reconcile of a changed container took as they are inside
/// [action]: the children its two lists share at their ends. Counted in
/// debug builds only.
@visibleForTesting
(T, int) countSharedChildPairs<T>(T Function() action) {
  final DebugStepCount counter = DebugStepCount();
  final T result = _sharedChildPairs.run(counter, action);
  return (result, counter.count);
}

/// The reconciliation of one container's child blocks: exact matches,
/// positional pairs, unmatched list plans, and any unmatched nested footnote
/// section plan.
final class _ChildBlocksPlan {
  _ChildBlocksPlan({
    required this.prevChildren,
    required this.nextChildren,
    required this.matchPrevForNext,
    required this.childListPlans,
    required this.edit,
    this.childFootnoteSectionPlan,
  });

  final List<MarkdownBlockNode> prevChildren;
  final List<MarkdownBlockNode> nextChildren;
  final Int32List matchPrevForNext;
  final Map<int, _PendingListReconcile> childListPlans;
  final WindowEdit? edit;
  final _PendingFootnoteSectionReconcile? childFootnoteSectionPlan;

  void reservePreservedIds(_IdReservationState state) {
    for (int n = 0; n < nextChildren.length; n++) {
      final int p = matchPrevForNext[n];
      if (p >= 0) {
        state.collect(prevChildren[p]);
      } else if (p != _unmatched) {
        state.collect(prevChildren[_pairedPrev(p)]);
      }
    }
    for (final _PendingListReconcile plan in childListPlans.values) {
      plan.reservePreservedIds(state);
    }
    childFootnoteSectionPlan?.reservePreservedIds(state);
  }

  List<MarkdownBlockNode> materialize(
    String Function(String) allocateFreshId,
    ReconcileTelemetry? telemetry,
  ) {
    final List<MarkdownBlockNode> built = List<MarkdownBlockNode>.generate(
      nextChildren.length,
      (int n) {
        final int p = matchPrevForNext[n];
        if (p >= 0) {
          return rebindMatchedBlock(prevChildren[p], nextChildren[n]);
        }
        if (p != _unmatched) {
          return _pairChangedBlock(
            prevChildren[_pairedPrev(p)],
            nextChildren[n],
            allocateFreshId,
            telemetry,
            edit: edit,
          );
        }
        final _PendingListReconcile? childPlan = childListPlans[n];
        if (childPlan != null) {
          return childPlan.materialize(allocateFreshId);
        }
        if (childFootnoteSectionPlan != null &&
            childFootnoteSectionPlan!.nextIndex == n) {
          return childFootnoteSectionPlan!.materialize(allocateFreshId);
        }
        return rebindBlockIdsWithAllocator(nextChildren[n], allocateFreshId);
      },
      growable: false,
    );
    return freezeFreshList(built);
  }
}

_ChildBlocksPlan _planChildBlocks(
  List<MarkdownBlockNode> prevChildren,
  List<MarkdownBlockNode> nextChildren,
  ReconcileTelemetry? telemetry, {
  required WindowEdit? edit,
}) {
  final Int32List matchPrevForNext = Int32List(nextChildren.length)
    ..fillRange(0, nextChildren.length, _unmatched);
  final Uint8List prevUsed = Uint8List(prevChildren.length);

  final ({int prefixLen, int prevEnd, int nextEnd}) window =
      _matchPrefixSuffixHash<MarkdownBlockNode>(
        prevNodes: prevChildren,
        nextNodes: nextChildren,
        matchPrevForNext: matchPrevForNext,
        prevUsed: prevUsed,
        edit: edit,
        telemetry: telemetry,
      );
  final Map<int, int> listPartners = <int, int>{};
  _pairPositionalGaps<MarkdownBlockNode>(
    prevNodes: prevChildren,
    nextNodes: nextChildren,
    matchPrevForNext: matchPrevForNext,
    prevUsed: prevUsed,
    listPartnersOut: listPartners,
  );

  final Map<int, _PendingListReconcile> childListPlans =
      <int, _PendingListReconcile>{};
  _PendingFootnoteSectionReconcile? childFootnoteSectionPlan;
  if (window.prefixLen <= window.prevEnd &&
      window.prefixLen <= window.nextEnd) {
    final List<int> pLists = <int>[];
    int prevFnSecIdx = -1;
    for (int p = window.prefixLen; p <= window.prevEnd; p++) {
      if (prevUsed[p] == 0) {
        final MarkdownBlockNode b = prevChildren[p];
        if (b is ListNode) {
          pLists.add(p);
        } else if (b is FootnoteSectionNode && prevFnSecIdx < 0) {
          prevFnSecIdx = p;
        }
      }
    }
    final List<int> nLists = <int>[];
    int nextFnSecIdx = -1;
    for (int n = window.prefixLen; n <= window.nextEnd; n++) {
      if (matchPrevForNext[n] == _unmatched) {
        final MarkdownBlockNode b = nextChildren[n];
        if (b is ListNode) {
          nLists.add(n);
        } else if (b is FootnoteSectionNode && nextFnSecIdx < 0) {
          nextFnSecIdx = n;
        }
      }
    }
    if (pLists.isNotEmpty && nLists.isNotEmpty) {
      _planUnmatchedListReconciliation(
        prevBlocks: prevChildren,
        nextBlocks: nextChildren,
        prevListIndices: pLists,
        nextListIndices: nLists,
        positionalListPartners: listPartners,
        plansOut: childListPlans,
        edit: edit,
        telemetry: telemetry,
      );
    }
    if (prevFnSecIdx >= 0 && nextFnSecIdx >= 0) {
      childFootnoteSectionPlan = _planFootnoteSectionReconcile(
        prevChildren[prevFnSecIdx] as FootnoteSectionNode,
        nextChildren[nextFnSecIdx] as FootnoteSectionNode,
        nextFnSecIdx,
        telemetry,
        edit: edit,
      );
    }
  }

  return _ChildBlocksPlan(
    prevChildren: prevChildren,
    nextChildren: nextChildren,
    matchPrevForNext: matchPrevForNext,
    childListPlans: childListPlans,
    edit: edit,
    childFootnoteSectionPlan: childFootnoteSectionPlan,
  );
}

final class _IdReservationState {
  _IdReservationState(this.maxGen);

  final Set<String> reservedIds = <String>{};
  int maxGen;
  int nextIdGen = 0;
  int freshCounter = 0;
  bool allocatedFreshId = false;
  String Function(String)? _allocator;

  String Function(String) get allocator => _allocator ??= _allocate;

  /// Reserves the id of [b] and of every block nested in it.
  @pragma('vm:prefer-inline')
  void collect(MarkdownBlockNode b) {
    _reserve(b.blockId);
    if (holdsChildBlockLists(b)) {
      forEachChildBlockList(b, _collectChildren);
    }
  }

  void _reserve(String id) {
    reservedIds.add(id);
    final int gen = _parseIncGeneration(id);
    if (gen > maxGen) {
      maxGen = gen;
    }
  }

  /// [_collectList] torn off once, so a container's visit allocates no
  /// closure.
  late final void Function(List<MarkdownBlockNode>) _collectChildren =
      _collectList;

  void _collectList(List<MarkdownBlockNode> list) {
    for (int i = 0; i < list.length; i++) {
      collect(list[i]);
    }
  }

  String _allocate(String _) {
    allocatedFreshId = true;
    while (true) {
      final String fresh = 'inc$nextIdGen-${freshCounter++}';
      if (reservedIds.add(fresh)) {
        return fresh;
      }
    }
  }
}

/// Package-internal slice reconciler matching `prevBlocks[prevStart .. prevEnd)`
/// against [nextBlocks] without allocating temporary [MarkdownDocument] wrappers
/// or `sublist` copies.
///
/// With [edit], the one the slice was parsed for, a block it did not reach
/// pairs with the one at its place ([_matchPrefixSuffixHash]).
///
/// With [generationsBelow], every id [prevBlocks] holds has a generation
/// below [initialMaxGen] and every id [nextBlocks] holds one at or below
/// it, so a fresh id, of the generation after [initialMaxGen], meets none
/// of them: no id is reserved, and the generation stays [initialMaxGen]
/// unless a fresh id is made.
({List<MarkdownBlockNode> blocks, int nextIdGen}) reconcileBlockSlice({
  required List<MarkdownBlockNode> prevBlocks,
  required int prevStart,
  required int prevEnd,
  required List<MarkdownBlockNode> nextBlocks,
  required int initialMaxGen,
  WindowEdit? edit,
  bool generationsBelow = false,
  Map<List<MarkdownBlockNode>, SharedChildEnds>? sharedEnds,
  Map<List<MarkdownBlockNode>, KnownChildEnds>? knownEnds,
}) {
  if (knownEnds != null) {
    return withKnownChildEnds(
      knownEnds,
      () => reconcileBlockSlice(
        prevBlocks: prevBlocks,
        prevStart: prevStart,
        prevEnd: prevEnd,
        nextBlocks: nextBlocks,
        initialMaxGen: initialMaxGen,
        edit: edit,
        generationsBelow: generationsBelow,
        sharedEnds: sharedEnds,
      ),
    );
  }
  final int prevLen = prevEnd - prevStart;
  final int nextLen = nextBlocks.length;
  if (prevLen <= 0 || nextLen == 0) {
    return (blocks: nextBlocks, nextIdGen: initialMaxGen);
  }

  final Int32List matchPrevForNext = Int32List(nextLen)
    ..fillRange(0, nextLen, -1);
  final Uint8List prevUsed = Uint8List(prevLen);

  final ({int prefixLen, int prevEnd, int nextEnd}) window =
      _matchPrefixSuffixHash<MarkdownBlockNode>(
        prevNodes: prevBlocks,
        nextNodes: nextBlocks,
        matchPrevForNext: matchPrevForNext,
        prevUsed: prevUsed,
        prevStart: prevStart,
        prevLimit: prevEnd,
        edit: edit,
        telemetry: null,
      );
  final Map<int, int> listPartners = <int, int>{};
  _pairPositionalGaps<MarkdownBlockNode>(
    prevNodes: prevBlocks,
    nextNodes: nextBlocks,
    matchPrevForNext: matchPrevForNext,
    prevUsed: prevUsed,
    prevStart: prevStart,
    prevLimit: prevEnd,
    listPartnersOut: listPartners,
  );
  final int prefixLen = window.prefixLen;
  final int localPrevEnd = window.prevEnd;
  final int nextWindowEnd = window.nextEnd;

  Map<int, _PendingListReconcile>? listPlans;
  if (prefixLen <= localPrevEnd && prefixLen <= nextWindowEnd) {
    List<int>? prevListIndices;
    for (int p = prefixLen; p <= localPrevEnd; p++) {
      if (prevUsed[p] == 0) {
        final int absIdx = prevStart + p;
        if (prevBlocks[absIdx] is ListNode) {
          (prevListIndices ??= <int>[]).add(absIdx);
        }
      }
    }
    if (prevListIndices != null) {
      List<int>? nextListIndices;
      for (int n = prefixLen; n <= nextWindowEnd; n++) {
        if (matchPrevForNext[n] == _unmatched && nextBlocks[n] is ListNode) {
          (nextListIndices ??= <int>[]).add(n);
        }
      }
      if (nextListIndices != null) {
        listPlans = <int, _PendingListReconcile>{};
        _planUnmatchedListReconciliation(
          prevBlocks: prevBlocks,
          nextBlocks: nextBlocks,
          prevListIndices: prevListIndices,
          nextListIndices: nextListIndices,
          positionalListPartners: listPartners,
          plansOut: listPlans,
          edit: edit,
          telemetry: null,
        );
      }
    }
  }

  final _IdReservationState state = _IdReservationState(initialMaxGen);
  assert(
    !generationsBelow ||
        _generationsBelow(prevBlocks, prevStart, prevEnd, initialMaxGen),
    'the previous blocks hold ids of earlier generations alone',
  );
  if (!generationsBelow) {
    for (int n = 0; n < nextLen; n++) {
      final int p = matchPrevForNext[n];
      if (p >= 0) {
        state.collect(prevBlocks[p]);
      } else if (p != _unmatched) {
        state.collect(prevBlocks[_pairedPrev(p)]);
      }
    }
    if (listPlans != null) {
      for (final _PendingListReconcile plan in listPlans.values) {
        plan.reservePreservedIds(state);
      }
    }
  }
  state.nextIdGen = state.maxGen + 1;

  List<MarkdownBlockNode>? outBlocks;
  for (int n = 0; n < nextLen; n++) {
    final MarkdownBlockNode nextBlock = nextBlocks[n];
    final int p = matchPrevForNext[n];
    final MarkdownBlockNode resolved;
    if (p >= 0) {
      resolved = rebindMatchedBlock(prevBlocks[p], nextBlock);
    } else if (p != _unmatched) {
      resolved = _pairChangedBlock(
        prevBlocks[_pairedPrev(p)],
        nextBlock,
        state.allocator,
        null,
        edit: edit,
        sharedEnds: sharedEnds,
      );
    } else if (listPlans != null && listPlans.containsKey(n)) {
      resolved = listPlans[n]!.materialize(state.allocator);
    } else {
      resolved = rebindBlockIdsWithAllocator(nextBlock, state.allocator);
    }
    if (!identical(resolved, nextBlock)) {
      outBlocks ??= List<MarkdownBlockNode>.of(nextBlocks);
      outBlocks[n] = resolved;
    }
  }

  final List<MarkdownBlockNode> finalBlocks = outBlocks == null
      ? nextBlocks
      : freezeFreshList(outBlocks);
  assert(
    debugVerifyAttachmentsCarried(nextBlocks, finalBlocks),
    'reconcileBlockSlice must preserve run attachments and inherited contexts',
  );
  final int effectiveGen = state.allocatedFreshId
      ? state.nextIdGen
      : state.maxGen;
  return (blocks: finalBlocks, nextIdGen: effectiveGen);
}

bool _generationsBelow(
  List<MarkdownBlockNode> blocks,
  int start,
  int end,
  int generation,
) {
  for (int i = start; i < end; i++) {
    if (maxIdGenerationInBlock(blocks[i]) >= generation) {
      return false;
    }
  }
  return true;
}

MarkdownBlockNode _replaceBlockAtIndexPath(
  MarkdownBlockNode container,
  List<int> path,
  int depth,
  MarkdownBlockNode replacement, {
  required bool keepIdentity,
}) {
  final int targetIndex = path[depth];
  final bool atLeaf = depth == path.length - 1;
  final Object? nextIdentity = keepIdentity ? container.contentIdentity : null;

  List<MarkdownBlockNode> replaceInList(List<MarkdownBlockNode> children) {
    final List<MarkdownBlockNode> copy = List<MarkdownBlockNode>.of(children);
    copy[targetIndex] = atLeaf
        ? replacement
        : _replaceBlockAtIndexPath(
            children[targetIndex],
            path,
            depth + 1,
            replacement,
            keepIdentity: keepIdentity,
          );
    return freezeFreshList(copy);
  }

  final MarkdownBlockNode rebuilt;
  switch (container) {
    case BlockQuoteNode():
      rebuilt = createFrozenBlockQuoteNode(
        blockId: container.blockId,
        children: replaceInList(container.children),
        span: container.span,
        contentIdentity: nextIdentity,
      );
    case AlertNode():
      rebuilt = createFrozenAlertNode(
        blockId: container.blockId,
        kind: container.kind,
        title: container.title,
        children: replaceInList(container.children),
        span: container.span,
        contentIdentity: nextIdentity,
      );
    case ListNode():
      final List<ListItemNode> items = container.items;
      final List<ListItemNode> copy = List<ListItemNode>.of(items);
      copy[targetIndex] =
          (atLeaf
                  ? replacement
                  : _replaceBlockAtIndexPath(
                      items[targetIndex],
                      path,
                      depth + 1,
                      replacement,
                      keepIdentity: keepIdentity,
                    ))
              as ListItemNode;
      rebuilt = rebindFrozenListNode(
        container,
        items: freezeFreshList(copy),
        contentIdentity: nextIdentity,
      );
    case ListItemNode():
      rebuilt = rebindFrozenListItem(
        container,
        children: replaceInList(container.children),
        contentIdentity: nextIdentity,
      );
    case DetailsBlockNode():
      rebuilt = rebindFrozenDetailsBlock(
        container,
        children: replaceInList(container.children),
        summaryInlines: container.summaryInlines,
        contentIdentity: nextIdentity,
      );
    case AlignedBlockNode():
      rebuilt = rebindFrozenAlignedBlock(
        container,
        children: replaceInList(container.children),
        contentIdentity: nextIdentity,
      );
    case FigureBlockNode():
      rebuilt = rebindFrozenFigure(
        container,
        children: replaceInList(container.children),
        captionInlines: container.captionInlines,
        contentIdentity: nextIdentity,
      );
    case FootnoteDefinitionNode():
      rebuilt = createFrozenFootnoteDefinitionNode(
        blockId: container.blockId,
        label: container.label,
        index: container.index,
        referenceCount: container.referenceCount,
        children: replaceInList(container.children),
        span: container.span,
        contentIdentity: nextIdentity,
      );
    case HtmlBlockNode():
      final ResolvedHtmlFragment pre = rawPreResolvedHtmlFragment(container)!;
      final List<MarkdownBlockNode> blocks = container.resolvedBlocks;
      final List<MarkdownBlockNode> copy = List<MarkdownBlockNode>.of(blocks);
      copy[targetIndex] = atLeaf
          ? replacement
          : _replaceBlockAtIndexPath(
              blocks[targetIndex],
              path,
              depth + 1,
              replacement,
              keepIdentity: keepIdentity,
            );
      rebuilt = rebindFrozenHtmlBlock(
        container,
        preResolved: withResolvedHtmlFragmentBlocks(pre, freezeFreshList(copy)),
        childOffsetDelta: 0,
        childLineDelta: 0,
        contentIdentity: nextIdentity,
      );
    case DefinitionListNode():
      int remaining = targetIndex;
      final List<DefinitionGroup> groups = container.groups;
      final List<DefinitionGroup> nextGroups = List<DefinitionGroup>.of(groups);
      for (int gi = 0; gi < groups.length; gi++) {
        final DefinitionGroup g = groups[gi];
        final List<List<MarkdownBlockNode>> defs = g.definitions;
        bool replaced = false;
        for (int di = 0; di < defs.length; di++) {
          final List<MarkdownBlockNode> def = defs[di];
          if (remaining < def.length) {
            final List<MarkdownBlockNode> defCopy = List<MarkdownBlockNode>.of(
              def,
            );
            defCopy[remaining] = atLeaf
                ? replacement
                : _replaceBlockAtIndexPath(
                    def[remaining],
                    path,
                    depth + 1,
                    replacement,
                    keepIdentity: keepIdentity,
                  );
            final List<List<MarkdownBlockNode>> nextDefs =
                List<List<MarkdownBlockNode>>.of(defs);
            nextDefs[di] = freezeFreshList(defCopy);
            nextGroups[gi] = rebindFrozenDefinitionGroup(
              g,
              term: g.term,
              definitions: freezeFreshList(nextDefs),
            );
            replaced = true;
            break;
          }
          remaining -= def.length;
        }
        if (replaced) {
          break;
        }
      }
      rebuilt = rebindFrozenDefinitionList(
        container,
        groups: freezeFreshList(nextGroups),
        contentIdentity: nextIdentity,
      );
    case TableNode():
      int remaining = targetIndex;
      final List<List<MarkdownBlockNode>> captions = container.captions;
      List<List<MarkdownBlockNode>>? nextCaptions;
      List<TableCellNode>? nextHeaders;
      List<List<TableCellNode>>? nextRows;
      bool replaced = false;
      for (int c = 0; c < captions.length; c++) {
        final List<MarkdownBlockNode> cap = captions[c];
        if (remaining < cap.length) {
          final List<MarkdownBlockNode> capCopy = List<MarkdownBlockNode>.of(
            cap,
          );
          capCopy[remaining] = atLeaf
              ? replacement
              : _replaceBlockAtIndexPath(
                  cap[remaining],
                  path,
                  depth + 1,
                  replacement,
                  keepIdentity: keepIdentity,
                );
          nextCaptions = List<List<MarkdownBlockNode>>.of(captions);
          nextCaptions[c] = freezeFreshList(capCopy);
          replaced = true;
          break;
        }
        remaining -= cap.length;
      }
      if (!replaced) {
        final List<TableCellNode> headers = container.headers;
        for (int i = 0; i < headers.length; i++) {
          final List<MarkdownBlockNode> blocks = headers[i].blocks;
          if (blocks.isEmpty) {
            continue;
          }
          if (remaining < blocks.length) {
            final List<MarkdownBlockNode> bCopy = List<MarkdownBlockNode>.of(
              blocks,
            );
            bCopy[remaining] = atLeaf
                ? replacement
                : _replaceBlockAtIndexPath(
                    blocks[remaining],
                    path,
                    depth + 1,
                    replacement,
                    keepIdentity: keepIdentity,
                  );
            nextHeaders = List<TableCellNode>.of(headers);
            nextHeaders[i] = rebindFrozenTableCell(
              headers[i],
              blocks: freezeFreshList(bCopy),
            );
            replaced = true;
            break;
          }
          remaining -= blocks.length;
        }
      }
      if (!replaced) {
        final List<List<TableCellNode>> rows = container.rows;
        for (int r = 0; r < rows.length; r++) {
          final List<TableCellNode> row = rows[r];
          for (int c = 0; c < row.length; c++) {
            final List<MarkdownBlockNode> blocks = row[c].blocks;
            if (blocks.isEmpty) {
              continue;
            }
            if (remaining < blocks.length) {
              final List<MarkdownBlockNode> bCopy = List<MarkdownBlockNode>.of(
                blocks,
              );
              bCopy[remaining] = atLeaf
                  ? replacement
                  : _replaceBlockAtIndexPath(
                      blocks[remaining],
                      path,
                      depth + 1,
                      replacement,
                      keepIdentity: keepIdentity,
                    );
              final List<TableCellNode> rowCopy = List<TableCellNode>.of(row);
              rowCopy[c] = rebindFrozenTableCell(
                row[c],
                blocks: freezeFreshList(bCopy),
              );
              nextRows = List<List<TableCellNode>>.of(rows);
              nextRows[r] = freezeFreshList(rowCopy);
              replaced = true;
              break;
            }
            remaining -= blocks.length;
          }
          if (replaced) {
            break;
          }
        }
      }
      rebuilt = rebindFrozenTable(
        container,
        headers: nextHeaders == null ? null : freezeFreshList(nextHeaders),
        rows: nextRows == null ? null : freezeFreshList(nextRows),
        captions: nextCaptions == null ? null : freezeFreshList(nextCaptions),
        contentIdentity: nextIdentity,
      );
    case FrontmatterNode():
    case HeadingNode():
    case ParagraphNode():
    case CodeBlockNode():
    case ThematicBreakNode():
    case MathBlockNode():
    case FootnoteSectionNode():
      rebuilt = container;
  }
  return carryRunAttachment(container, rebuilt);
}

/// Reconciles only the blocks and footnotes that started inside the edit window
/// during a full-reparse fallback after [FallbackIdCarryOver] transferred
/// outside-window identifiers at node creation time.
({
  List<MarkdownBlockNode> blocks,
  List<FootnoteDefinitionNode> footnotes,
  int nextIdGen,
})
reconcileFallbackWindow({
  required MarkdownDocument previous,
  required List<MarkdownBlockNode> nextBlocks,
  required List<FootnoteDefinitionNode> nextFootnotes,
  required FallbackIdCarryOver carry,
}) {
  final int baseGen = maxIdGenerationInDoc(previous);
  final bool hasTopLevelFnSec =
      nextBlocks.isNotEmpty && nextBlocks.last is FootnoteSectionNode;
  final ({FootnoteSectionNode section, List<MarkdownBlockNode> containers})?
  nextFn = footnoteSectionOf(nextBlocks);
  // The top-level block that is or holds the section: the last one, but
  // for the text a raw `</section>` moves after it.
  final int sectionHolder = footnoteSectionHolderIndexOf(nextBlocks);
  // A section below the top level, or one with blocks after it, is a
  // regular block of the top-level window.
  final bool sectionInWindow =
      nextFn != null &&
      (nextFn.containers.isNotEmpty || sectionHolder != nextBlocks.length - 1);
  // The previous definition of each label. A run gives the definitions it
  // rebuilds nodes of its own, named by the parse that folded them, so one
  // the Markdown layer carried still pairs where its fold names it otherwise.
  final Map<String, FootnoteDefinitionNode> prevDefs =
      carry.uncarriedFootnoteCount > 0 || carry.hasFoldView
      ? <String, FootnoteDefinitionNode>{
          for (final FootnoteDefinitionNode d in previous.footnotes) d.label: d,
        }
      : const <String, FootnoteDefinitionNode>{};
  bool keepsItsIds(FootnoteDefinitionNode def) {
    if (!carry.isFootnoteLabelCarried(def.label)) {
      return false;
    }
    final FootnoteDefinitionNode? prev = prevDefs[def.label];
    return !carry.hasFoldView || prev == null || holdSameBlockIds(prev, def);
  }

  final bool definitionsKeepIds =
      carry.uncarriedFootnoteCount == 0 &&
      (!carry.hasFoldView || nextFootnotes.every(keepsItsIds));
  if (carry.foldUncarriedTopCount == 0 &&
      definitionsKeepIds &&
      (nextFn == null || carry.carriedFootnoteSectionId)) {
    assert(
      debugVerifyAttachmentsCarried(nextBlocks, nextBlocks),
      'reconcileFallbackWindow must preserve run attachments and inherited contexts',
    );
    return (blocks: nextBlocks, footnotes: nextFootnotes, nextIdGen: baseGen);
  }

  final int candidateGen = baseGen + 1;
  int freshCounter = 0;
  bool allocatedFreshId = false;
  String allocateFreshId(String _) {
    allocatedFreshId = true;
    return 'inc$candidateGen-${freshCounter++}';
  }

  final WindowEdit edit = (
    oldEnd: carry.normOldEnd,
    offsetDelta: carry.offsetDelta,
  );
  final int nonFnNextLen = hasTopLevelFnSec
      ? nextBlocks.length - 1
      : nextBlocks.length;
  final bool nestedFnReconciledInFoldPass =
      sectionInWindow &&
      carry.foldUncarriedTopCount > 0 &&
      carry.foldCarriedTopMask[sectionHolder] == 0;
  List<MarkdownBlockNode>? outBlocks;

  if (carry.foldUncarriedTopCount > 0 && nonFnNextLen > 0) {
    final List<int> winNextIndices = <int>[];
    final Uint8List carriedMask = carry.foldCarriedTopMask;
    final FootnoteSectionNode? prevSection = carry.prevFootnoteSection;
    bool pairedSection = false;
    for (int n = 0; n < nonFnNextLen; n++) {
      if (carriedMask[n] != 0) {
        continue;
      }
      final MarkdownBlockNode nextB = nextBlocks[n];
      if (nextB is! FootnoteSectionNode || prevSection == null) {
        winNextIndices.add(n);
        continue;
      }
      // Content a raw end tag moved after the section: the previous one,
      // which ends its document, is outside the window.
      pairedSection = true;
      outBlocks ??= List<MarkdownBlockNode>.of(nextBlocks);
      outBlocks[n] = blockContentEqualsNoHash(prevSection, nextB)
          ? rebindMatchedBlock(prevSection, nextB)
          : _pairChangedBlock(
              prevSection,
              nextB,
              allocateFreshId,
              null,
              edit: edit,
            );
    }

    final List<int> winPrevIndices = <int>[];
    final Uint8List usedPrevMask = carry.foldUsedPrevMask;
    final int prevLimit = carry.prevFoldNonFnCount;
    for (int p = 0; p < prevLimit; p++) {
      // A section paired above stands in neither window, so the blocks on
      // both sides of it stand at the same distance from the ends.
      if (usedPrevMask[p] == 0 &&
          !(pairedSection && identical(carry.prevFoldBlocks[p], prevSection))) {
        winPrevIndices.add(p);
      }
    }

    if (winPrevIndices.isEmpty) {
      for (int k = 0; k < winNextIndices.length; k++) {
        final int n = winNextIndices[k];
        final MarkdownBlockNode nextB = nextBlocks[n];
        final MarkdownBlockNode resolved = rebindBlockIdsWithAllocator(
          nextB,
          allocateFreshId,
        );
        if (!identical(resolved, nextB)) {
          outBlocks ??= List<MarkdownBlockNode>.of(nextBlocks);
          outBlocks[n] = resolved;
        }
      }
    } else if (winNextIndices.length == 1 && winPrevIndices.length == 1) {
      final int n = winNextIndices[0];
      final MarkdownBlockNode prevB = carry.prevFoldBlocks[winPrevIndices[0]];
      final MarkdownBlockNode nextB = nextBlocks[n];
      if (prevB is! ListNode && nextB is! ListNode) {
        final MarkdownBlockNode resolved = pairSingleWindowBlock(
          prevB,
          nextB,
          allocateFreshId,
          edit: edit,
        );
        if (!identical(resolved, nextB)) {
          outBlocks ??= List<MarkdownBlockNode>.of(nextBlocks);
          outBlocks[n] = resolved;
        }
      } else {
        final List<MarkdownBlockNode> winPrev = <MarkdownBlockNode>[prevB];
        final List<MarkdownBlockNode> winNext = <MarkdownBlockNode>[nextB];
        final MarkdownBlockNode resolved = _reconcileSingleWindowBlock(
          winPrev: winPrev,
          winNext: winNext,
          allocateFreshId: allocateFreshId,
          edit: edit,
        );
        if (!identical(resolved, nextB)) {
          outBlocks ??= List<MarkdownBlockNode>.of(nextBlocks);
          outBlocks[n] = resolved;
        }
      }
    } else {
      final List<MarkdownBlockNode> winPrev = List<MarkdownBlockNode>.generate(
        winPrevIndices.length,
        (int i) => carry.prevFoldBlocks[winPrevIndices[i]],
        growable: false,
      );
      final List<MarkdownBlockNode> winNext = List<MarkdownBlockNode>.generate(
        winNextIndices.length,
        (int i) => nextBlocks[winNextIndices[i]],
        growable: false,
      );
      final Int32List matchPrevForNext = Int32List(winNext.length)
        ..fillRange(0, winNext.length, -1);
      final Uint8List prevUsed = Uint8List(winPrev.length);

      final ({int prefixLen, int prevEnd, int nextEnd}) window =
          _matchPrefixSuffixHash<MarkdownBlockNode>(
            prevNodes: winPrev,
            nextNodes: winNext,
            matchPrevForNext: matchPrevForNext,
            prevUsed: prevUsed,
            edit: edit,
            telemetry: null,
          );
      final Map<int, int> listPartners = <int, int>{};
      _pairPositionalGaps<MarkdownBlockNode>(
        prevNodes: winPrev,
        nextNodes: winNext,
        matchPrevForNext: matchPrevForNext,
        prevUsed: prevUsed,
        listPartnersOut: listPartners,
      );
      final int prefixLen = window.prefixLen;
      final int localPrevEnd = window.prevEnd;
      final int localNextEnd = window.nextEnd;

      Map<int, _PendingListReconcile>? listPlans;
      if (prefixLen <= localPrevEnd && prefixLen <= localNextEnd) {
        List<int>? prevListIndices;
        for (int p = prefixLen; p <= localPrevEnd; p++) {
          if (prevUsed[p] == 0 && winPrev[p] is ListNode) {
            (prevListIndices ??= <int>[]).add(p);
          }
        }
        if (prevListIndices != null) {
          List<int>? nextListIndices;
          for (int n = prefixLen; n <= localNextEnd; n++) {
            if (matchPrevForNext[n] == _unmatched && winNext[n] is ListNode) {
              (nextListIndices ??= <int>[]).add(n);
            }
          }
          if (nextListIndices != null) {
            listPlans = <int, _PendingListReconcile>{};
            _planUnmatchedListReconciliation(
              prevBlocks: winPrev,
              nextBlocks: winNext,
              prevListIndices: prevListIndices,
              nextListIndices: nextListIndices,
              positionalListPartners: listPartners,
              plansOut: listPlans,
              edit: edit,
              telemetry: null,
            );
          }
        }
      }

      for (int k = 0; k < winNext.length; k++) {
        final int n = winNextIndices[k];
        final MarkdownBlockNode nextB = winNext[k];
        final int pLocal = matchPrevForNext[k];
        final MarkdownBlockNode resolved;
        if (pLocal >= 0) {
          resolved = rebindMatchedBlock(winPrev[pLocal], nextB);
        } else if (pLocal != _unmatched) {
          resolved = _pairChangedBlock(
            winPrev[_pairedPrev(pLocal)],
            nextB,
            allocateFreshId,
            null,
            edit: edit,
          );
        } else if (listPlans != null && listPlans.containsKey(k)) {
          resolved = listPlans[k]!.materialize(allocateFreshId);
        } else {
          resolved = rebindBlockIdsWithAllocator(nextB, allocateFreshId);
        }
        if (!identical(resolved, nextB)) {
          outBlocks ??= List<MarkdownBlockNode>.of(nextBlocks);
          outBlocks[n] = resolved;
        }
      }
    }
  }

  List<FootnoteDefinitionNode>? outFootnotes;
  bool anyCitedFootnoteChanged = false;
  final int citedCount = nextFn != null
      ? rawFootnoteSectionDefs(nextFn.section).length
      : 0;
  int footnoteStart = 0;

  if (nestedFnReconciledInFoldPass) {
    final List<FootnoteDefinitionNode> reconciledDefs = rawFootnoteSectionDefs(
      footnoteSectionOf(outBlocks ?? nextBlocks)!.section,
    );
    final int copyCount = reconciledDefs.length < nextFootnotes.length
        ? reconciledDefs.length
        : nextFootnotes.length;
    for (int i = 0; i < copyCount; i++) {
      final FootnoteDefinitionNode def = reconciledDefs[i];
      if (!identical(def, nextFootnotes[i])) {
        outFootnotes ??= List<FootnoteDefinitionNode>.of(nextFootnotes);
        outFootnotes[i] = def;
      }
    }
    footnoteStart = citedCount;
  }

  if (!definitionsKeepIds) {
    for (int i = footnoteStart; i < nextFootnotes.length; i++) {
      final FootnoteDefinitionNode nextDef = nextFootnotes[i];
      if (keepsItsIds(nextDef)) {
        continue;
      }
      final FootnoteDefinitionNode? prevDef = prevDefs.remove(nextDef.label);
      final FootnoteDefinitionNode resolved;
      if (prevDef != null) {
        if (blockContentEqualsNoHash(prevDef, nextDef)) {
          final MarkdownBlockNode rebound = rebindMatchedBlock(
            prevDef,
            nextDef,
          );
          resolved = rebound as FootnoteDefinitionNode;
        } else {
          resolved =
              _pairChangedBlock(
                    prevDef,
                    nextDef,
                    allocateFreshId,
                    null,
                    edit: edit,
                  )
                  as FootnoteDefinitionNode;
        }
      } else {
        final MarkdownBlockNode rebound = rebindBlockIdsWithAllocator(
          nextDef,
          allocateFreshId,
        );
        resolved = rebound as FootnoteDefinitionNode;
      }
      if (!identical(resolved, nextDef)) {
        outFootnotes ??= List<FootnoteDefinitionNode>.of(nextFootnotes);
        outFootnotes[i] = resolved;
        if (i < citedCount) {
          anyCitedFootnoteChanged = true;
        }
      }
    }
  }

  // A run can take the blocks of the previous document's definitions into the
  // window, which pairs them by content, while a definition takes its ids by
  // its label. The window's blocks were given theirs first, so a definition
  // that holds one of those takes another.
  if (carry.hasFoldView && carry.foldUncarriedTopCount > 0) {
    final Set<String> given = <String>{};
    for (int n = 0; n < nonFnNextLen; n++) {
      if (carry.foldCarriedTopMask[n] == 0) {
        addBlockIds((outBlocks ?? nextBlocks)[n], given);
      }
    }
    for (int i = footnoteStart; i < nextFootnotes.length; i++) {
      final FootnoteDefinitionNode def = (outFootnotes ?? nextFootnotes)[i];
      final MarkdownBlockNode resolved = rebindBlockIdsWithAllocator(
        def,
        (String id) => given.contains(id) ? allocateFreshId(id) : id,
      );
      if (!identical(resolved, def)) {
        outFootnotes ??= List<FootnoteDefinitionNode>.of(nextFootnotes);
        outFootnotes[i] = resolved as FootnoteDefinitionNode;
        if (i < citedCount) {
          anyCitedFootnoteChanged = true;
        }
      }
    }
  }

  final List<FootnoteDefinitionNode> finalFootnotes = outFootnotes == null
      ? nextFootnotes
      : freezeFreshList(outFootnotes);

  final bool nestedContainerRebuilt =
      sectionInWindow &&
      outBlocks != null &&
      !identical(outBlocks[sectionHolder], nextBlocks[sectionHolder]);

  if (!nestedFnReconciledInFoldPass &&
      nextFn != null &&
      (!carry.carriedFootnoteSectionId ||
          anyCitedFootnoteChanged ||
          nestedContainerRebuilt)) {
    final FootnoteSectionNode sec = nextFn.section;
    final String secId = carry.carriedFootnoteSectionId
        ? sec.blockId
        : allocateFreshId(sec.blockId);
    final List<FootnoteDefinitionNode> citedDefs =
        (anyCitedFootnoteChanged || nestedContainerRebuilt)
        ? (citedCount == finalFootnotes.length
              ? finalFootnotes
              : freezeFreshList(finalFootnotes.sublist(0, citedCount)))
        : rawFootnoteSectionDefs(sec);
    final FootnoteSectionNode? prevSec = carry.prevFootnoteSection;
    final Object? secIdentity = prevSec == null
        ? null
        : carriedFootnoteSectionIdentity(
            prevSec,
            citedDefs,
            htmlInheritedContextOf(sec),
          );
    final FootnoteSectionNode rebuiltSection = carryRunAttachment(
      sec,
      createFrozenFootnoteSectionNode(
        blockId: secId,
        definitions: citedDefs,
        span: sec.span,
        contentIdentity: secIdentity,
      ),
    );
    outBlocks ??= List<MarkdownBlockNode>.of(nextBlocks);
    if (nextFn.containers.isEmpty) {
      outBlocks[sectionHolder] = rebuiltSection;
    } else {
      final List<int> sectionPath = htmlRunAttachmentOf(
        outBlocks[nextBlocks.length - 1],
      )!.footnoteSectionPath!;
      outBlocks[sectionHolder] = _replaceBlockAtIndexPath(
        outBlocks[sectionHolder],
        sectionPath,
        0,
        rebuiltSection,
        keepIdentity: identical(
          rebuiltSection.contentIdentity,
          sec.contentIdentity,
        ),
      );
    }
  }

  final List<MarkdownBlockNode> finalBlocks = outBlocks == null
      ? nextBlocks
      : freezeFreshList(outBlocks);
  assert(
    debugVerifyAttachmentsCarried(nextBlocks, finalBlocks),
    'reconcileFallbackWindow must preserve run attachments and inherited contexts',
  );
  return (
    blocks: finalBlocks,
    footnotes: finalFootnotes,
    nextIdGen: allocatedFreshId ? candidateGen : baseGen,
  );
}

MarkdownBlockNode _reconcileSingleWindowBlock({
  required List<MarkdownBlockNode> winPrev,
  required List<MarkdownBlockNode> winNext,
  required String Function(String) allocateFreshId,
  required WindowEdit edit,
}) {
  final MarkdownBlockNode prevB = winPrev[0];
  final MarkdownBlockNode nextB = winNext[0];
  return pairSingleWindowBlock(prevB, nextB, allocateFreshId, edit: edit);
}

/// Package-internal reconciliation of a window holding one previous and one
/// next block between unchanged neighbours: equal content keeps the
/// previous ids and identity, a changed block of the same kind keeps the
/// previous `blockId` with its own content and identity (see
/// [_pairChangedBlock]), and a block of another kind takes ids from
/// [allocateId].
MarkdownBlockNode pairSingleWindowBlock(
  MarkdownBlockNode prev,
  MarkdownBlockNode next,
  String Function(String) allocateId, {
  WindowEdit? edit,
}) {
  if (blockContentEqualsNoHash(prev, next)) {
    return rebindMatchedBlock(prev, next);
  }
  if (prev.runtimeType != next.runtimeType || prev is FootnoteSectionNode) {
    return rebindBlockIdsWithAllocator(next, allocateId);
  }
  return _pairChangedBlock(prev, next, allocateId, null, edit: edit);
}

/// Package-internal reconciliation of a one-block window whose next block
/// was parsed under [prev]'s `blockId`, as the incremental parser's dirty
/// parse gives it: equal content keeps the previous ids and identity, and a
/// changed block of the same kind keeps its own content and identity, a leaf
/// as [next] itself, which already holds [prev]'s id, and a container with
/// its nested blocks paired as [pairSingleWindowBlock] pairs them. Returns
/// null for a block of another kind, which must not keep [prev]'s id.
MarkdownBlockNode? pairWindowBlockParsedUnderItsId(
  MarkdownBlockNode prev,
  MarkdownBlockNode next,
  String Function(String) allocateId, {
  required WindowEdit? edit,
}) {
  assert(next.blockId == prev.blockId);
  if (blockContentEqualsNoHash(prev, next)) {
    return rebindMatchedBlock(prev, next);
  }
  if (prev.runtimeType != next.runtimeType || prev is FootnoteSectionNode) {
    return null;
  }
  if (isLeafBlock(next)) {
    return next;
  }
  return _pairChangedBlock(prev, next, allocateId, null, edit: edit);
}

MarkdownDocument _reconcileBlockIdsImpl(
  MarkdownDocument previous,
  MarkdownDocument next,
  ReconcileTelemetry? telemetry,
) {
  if (identical(previous, next)) {
    return next;
  }
  final List<MarkdownBlockNode> prevBlocks = rawDocumentBlocks(previous);
  final List<MarkdownBlockNode> nextBlocks = rawDocumentBlocks(next);
  final List<FootnoteDefinitionNode> prevFootnotes = previous.footnotes;
  final List<FootnoteDefinitionNode> nextFootnotes = next.footnotes;
  if (nextBlocks.isEmpty && nextFootnotes.isEmpty) {
    final int? prevGen = cachedIdGeneration(previous);
    final int maxGen = _maxGeneration(previous, next);
    if (prevGen != null || maxGen > 0) {
      return replaceDocumentBlocks(
        next,
        blocks: nextBlocks,
        idGeneration: maxGen,
        preserveHeadingCounts: true,
      );
    }
    return next;
  }
  if (prevBlocks.isEmpty &&
      prevFootnotes.isEmpty &&
      cachedIdGeneration(previous) == null) {
    return next;
  }

  final MarkdownOptions prevOpts = previous.options;
  final MarkdownOptions nextOpts = next.options;
  final bool canDeferHeadingSlugs =
      cachedResumableBoundaries(previous) != null &&
      cachedResumableBoundaries(next) != null &&
      prevOpts.headingSlugs == nextOpts.headingSlugs &&
      prevOpts.headingSlugStyle == nextOpts.headingSlugStyle &&
      prevOpts.explicitHeadingIds == nextOpts.explicitHeadingIds;

  final int prevLen = prevBlocks.length;
  final int nextLen = nextBlocks.length;
  final Int32List matchPrevForNext = Int32List(nextLen)
    ..fillRange(0, nextLen, -1);
  final Uint8List prevUsed = Uint8List(prevLen);

  // 1-3. Prefix, suffix, and cursor-bucket middle structural hash match.
  final ({int prefixLen, int prevEnd, int nextEnd}) window =
      _matchPrefixSuffixHash<MarkdownBlockNode>(
        prevNodes: prevBlocks,
        nextNodes: nextBlocks,
        matchPrevForNext: matchPrevForNext,
        prevUsed: prevUsed,
        deferHeadingSlugCompare: canDeferHeadingSlugs,
        telemetry: telemetry,
      );
  final Map<int, int> listPartners = <int, int>{};
  _pairPositionalGaps<MarkdownBlockNode>(
    prevNodes: prevBlocks,
    nextNodes: nextBlocks,
    matchPrevForNext: matchPrevForNext,
    prevUsed: prevUsed,
    listPartnersOut: listPartners,
  );
  final int prefixLen = window.prefixLen;
  final int prevEnd = window.prevEnd;
  final int nextEnd = window.nextEnd;

  // 4a. Plan ListItemNode and FootnoteSectionNode reconciliation in the middle window.
  Map<int, _PendingListReconcile>? listPlans;
  _PendingFootnoteSectionReconcile? footnoteSectionPlan;

  if (prefixLen <= prevEnd && prefixLen <= nextEnd) {
    List<int>? prevListIndices;
    List<int>? nextListIndices;
    int prevFnSecIdx = -1;
    int nextFnSecIdx = -1;

    for (int p = prefixLen; p <= prevEnd; p++) {
      if (prevUsed[p] == 0) {
        final MarkdownBlockNode b = prevBlocks[p];
        if (b is ListNode) {
          (prevListIndices ??= <int>[]).add(p);
        } else if (b is FootnoteSectionNode && prevFnSecIdx < 0) {
          prevFnSecIdx = p;
        }
      }
    }
    for (int n = prefixLen; n <= nextEnd; n++) {
      if (matchPrevForNext[n] == _unmatched) {
        final MarkdownBlockNode b = nextBlocks[n];
        if (b is ListNode) {
          (nextListIndices ??= <int>[]).add(n);
        } else if (b is FootnoteSectionNode && nextFnSecIdx < 0) {
          nextFnSecIdx = n;
        }
      }
    }

    if (prevListIndices != null && nextListIndices != null) {
      listPlans = <int, _PendingListReconcile>{};
      _planUnmatchedListReconciliation(
        prevBlocks: prevBlocks,
        nextBlocks: nextBlocks,
        prevListIndices: prevListIndices,
        nextListIndices: nextListIndices,
        positionalListPartners: listPartners,
        plansOut: listPlans,
        edit: null,
        telemetry: telemetry,
      );
    }

    if (prevFnSecIdx >= 0 && nextFnSecIdx >= 0) {
      footnoteSectionPlan = _planFootnoteSectionReconcile(
        prevBlocks[prevFnSecIdx] as FootnoteSectionNode,
        nextBlocks[nextFnSecIdx] as FootnoteSectionNode,
        nextFnSecIdx,
        telemetry,
        edit: null,
      );
    }
  }

  // 4b. Plan uncited document.footnotes reconciliation BEFORE reserving IDs.
  final _PendingDocumentFootnotesPlan? docFootnotesPlan =
      nextFootnotes.isNotEmpty
      ? _planDocumentFootnotes(
          prevFootnotes,
          nextFootnotes,
          nextBlocks,
          telemetry,
        )
      : null;

  // 5. Reserve every preserved blockId (including uncited footnotes) before allocating.
  final _IdReservationState state = _IdReservationState(
    _maxGeneration(previous, next),
  );

  for (int n = 0; n < nextLen; n++) {
    final int p = matchPrevForNext[n];
    if (p >= 0) {
      state.collect(prevBlocks[p]);
    } else if (p != _unmatched) {
      state.collect(prevBlocks[_pairedPrev(p)]);
    }
  }
  if (listPlans != null) {
    for (final _PendingListReconcile plan in listPlans.values) {
      plan.reservePreservedIds(state);
    }
  }
  if (footnoteSectionPlan != null) {
    footnoteSectionPlan.reservePreservedIds(state);
  }
  if (docFootnotesPlan != null) {
    docFootnotesPlan.reservePreservedIds(state);
  }

  state.nextIdGen = state.maxGen + 1;

  // 6. Materialize reconciled top-level blocks.
  List<MarkdownBlockNode>? outBlocks;
  for (int n = 0; n < nextLen; n++) {
    final MarkdownBlockNode nextBlock = nextBlocks[n];
    final int p = matchPrevForNext[n];
    final MarkdownBlockNode resolved;
    if (p >= 0) {
      resolved = rebindMatchedBlock(prevBlocks[p], nextBlock);
    } else if (p != _unmatched) {
      resolved = _pairChangedBlock(
        prevBlocks[_pairedPrev(p)],
        nextBlock,
        state.allocator,
        telemetry,
        edit: null,
      );
    } else if (listPlans != null && listPlans.containsKey(n)) {
      resolved = listPlans[n]!.materialize(state.allocator);
    } else if (footnoteSectionPlan != null &&
        footnoteSectionPlan.nextIndex == n) {
      resolved = footnoteSectionPlan.materialize(state.allocator);
    } else {
      resolved = rebindBlockIdsWithAllocator(nextBlock, state.allocator);
    }
    if (!identical(resolved, nextBlock)) {
      outBlocks ??= List<MarkdownBlockNode>.of(nextBlocks);
      outBlocks[n] = resolved;
    }
  }

  final List<MarkdownBlockNode> finalBlocks = outBlocks == null
      ? nextBlocks
      : freezeFreshList(outBlocks);
  assert(
    debugVerifyAttachmentsCarried(nextBlocks, finalBlocks),
    'reconcileBlockIds must preserve run attachments and inherited contexts',
  );

  // 7. Materialize document.footnotes aligned with FootnoteSectionNode and reserved uncited IDs.
  final List<FootnoteDefinitionNode>? finalFootnotes = docFootnotesPlan
      ?.materialize(finalBlocks, state.allocator);

  final int? prevGen = cachedIdGeneration(previous);
  final int? nextDocGen = cachedIdGeneration(next);
  final int? effectiveGen = state.allocatedFreshId
      ? state.nextIdGen
      : (prevGen != null || nextDocGen != null ? state.maxGen : null);

  return replaceDocumentBlocks(
    next,
    blocks: finalBlocks,
    footnotes: finalFootnotes,
    idGeneration: effectiveGen,
    preserveHeadingCounts: true,
  );
}

void _planUnmatchedListReconciliation({
  required List<MarkdownBlockNode> prevBlocks,
  required List<MarkdownBlockNode> nextBlocks,
  required List<int> prevListIndices,
  required List<int> nextListIndices,
  required Map<int, int> positionalListPartners,
  required Map<int, _PendingListReconcile> plansOut,
  required WindowEdit? edit,
  required ReconcileTelemetry? telemetry,
}) {
  final int prevCount = prevListIndices.length;
  final int nextCount = nextListIndices.length;

  final List<ListNode> prevLists = List<ListNode>.generate(
    prevCount,
    (int pi) => prevBlocks[prevListIndices[pi]] as ListNode,
    growable: false,
  );
  final List<ListNode> nextLists = List<ListNode>.generate(
    nextCount,
    (int ni) => nextBlocks[nextListIndices[ni]] as ListNode,
    growable: false,
  );

  final List<List<ListItemNode>> prevItemsBySlot =
      List<List<ListItemNode>>.generate(
        prevCount,
        (int pi) => prevLists[pi].items,
        growable: false,
      );
  final List<List<ListItemNode>> nextItemsBySlot =
      List<List<ListItemNode>>.generate(
        nextCount,
        (int ni) => nextLists[ni].items,
        growable: false,
      );

  final List<Uint8List> prevItemUsedBySlot = List<Uint8List>.generate(
    prevCount,
    (int pi) => Uint8List(prevItemsBySlot[pi].length),
    growable: false,
  );

  // Build one item-hash bucket map per previous list, plus a single inverted
  // hash -> prevListSlot index across all previous lists.
  final List<Map<int, _IndexBucket>> prevItemBucketsBySlot =
      List<Map<int, _IndexBucket>>.generate(prevCount, (int pi) {
        final List<ListItemNode> items = prevItemsBySlot[pi];
        return items.isEmpty
            ? const <int, _IndexBucket>{}
            : _buildIndexBuckets(items, 0, items.length - 1);
      }, growable: false);

  final Map<int, _IndexBucket> itemHashToListSlots = <int, _IndexBucket>{};
  for (int pi = 0; pi < prevCount; pi++) {
    for (final int h in prevItemBucketsBySlot[pi].keys) {
      (itemHashToListSlots[h] ??= _IndexBucket()).indices.add(pi);
    }
  }

  final Uint8List prevListPaired = Uint8List(prevCount);
  final Int32List pairedPrevForNext = Int32List(nextCount)
    ..fillRange(0, nextCount, -1);

  // Pass 1: Pair ListNodes that share at least one exact ListItemNode (same ordered kind).
  final Int32List sharedCounts = Int32List(prevCount);
  final List<int> touchedSlots = <int>[];
  for (int ni = 0; ni < nextCount; ni++) {
    final ListNode nextList = nextLists[ni];
    final List<ListItemNode> nextItems = nextItemsBySlot[ni];
    if (nextItems.isEmpty) {
      continue;
    }
    int overflowSlot = -1;
    for (int j = 0; j < nextItems.length; j++) {
      final ListItemNode item = nextItems[j];
      final int h = item.contentHash;
      final _IndexBucket? slotBucket = itemHashToListSlots[h];
      if (slotBucket == null) {
        continue;
      }
      final List<int> slots = slotBucket.indices;
      if (slots.length <= _maxCandidateFanout) {
        for (int k = 0; k < slots.length; k++) {
          final int pi = slots[k];
          if (prevListPaired[pi] != 0 ||
              prevLists[pi].ordered != nextList.ordered) {
            continue;
          }
          final _IndexBucket itemBucket = prevItemBucketsBySlot[pi][h]!;
          if (_bucketContainsEqualItem(
            itemBucket,
            prevItemsBySlot[pi],
            item,
            telemetry,
          )) {
            if (sharedCounts[pi] == 0) {
              touchedSlots.add(pi);
            }
            sharedCounts[pi]++;
          }
        }
      } else if (overflowSlot < 0) {
        while (slotBucket.cursor < slots.length &&
            prevListPaired[slots[slotBucket.cursor]] != 0) {
          slotBucket.cursor++;
        }
        int probes = 0;
        for (
          int k = slotBucket.cursor;
          k < slots.length && probes < _maxCollisionProbes;
          k++
        ) {
          final int pi = slots[k];
          if (prevListPaired[pi] != 0 ||
              prevLists[pi].ordered != nextList.ordered) {
            continue;
          }
          probes++;
          final _IndexBucket itemBucket = prevItemBucketsBySlot[pi][h]!;
          if (_bucketContainsEqualItem(
            itemBucket,
            prevItemsBySlot[pi],
            item,
            telemetry,
          )) {
            overflowSlot = pi;
            break;
          }
        }
      }
    }

    int bestPi = -1;
    int bestCount = 0;
    for (int t = 0; t < touchedSlots.length; t++) {
      final int pi = touchedSlots[t];
      final int count = sharedCounts[pi];
      if (count > bestCount || (count == bestCount && pi < bestPi)) {
        bestCount = count;
        bestPi = pi;
      }
      sharedCounts[pi] = 0;
    }
    touchedSlots.clear();
    if (bestPi < 0) {
      bestPi = overflowSlot;
    }
    if (bestPi >= 0) {
      pairedPrevForNext[ni] = bestPi;
      prevListPaired[bestPi] = 1;
    }
  }

  // Pass 1b: A next list that no shared item paired takes the previous list
  // it replaces by position (a one-to-one gap between matched neighbours),
  // when that list is unpaired too.
  if (positionalListPartners.isNotEmpty) {
    for (int ni = 0; ni < nextCount; ni++) {
      if (pairedPrevForNext[ni] >= 0) {
        continue;
      }
      final int? prevIndex = positionalListPartners[nextListIndices[ni]];
      if (prevIndex == null) {
        continue;
      }
      final int pi = prevListIndices.indexOf(prevIndex);
      if (pi >= 0 && prevListPaired[pi] == 0) {
        pairedPrevForNext[ni] = pi;
        prevListPaired[pi] = 1;
      }
    }
  }

  final List<List<ListItemNode?>> matchedPrevItemsBySlot =
      List<List<ListItemNode?>>.generate(
        nextCount,
        (int ni) => List<ListItemNode?>.filled(
          nextItemsBySlot[ni].length,
          null,
          growable: false,
        ),
        growable: false,
      );
  final List<Map<int, _PendingItemNestedReconcile>> nestedPlansBySlot =
      List<Map<int, _PendingItemNestedReconcile>>.generate(
        nextCount,
        (_) => <int, _PendingItemNestedReconcile>{},
        growable: false,
      );
  final List<Int32List?> itemMatchesBySlot = List<Int32List?>.filled(
    nextCount,
    null,
  );

  // Pass 2a: Exact prefix, suffix, and cursor-bucket item match within paired lists.
  for (int ni = 0; ni < nextCount; ni++) {
    final int pi = pairedPrevForNext[ni];
    if (pi < 0) {
      continue;
    }
    final List<ListItemNode> prevItems = prevItemsBySlot[pi];
    final List<ListItemNode> nextItems = nextItemsBySlot[ni];
    final Int32List itemMatches = Int32List(nextItems.length)
      ..fillRange(0, nextItems.length, _unmatched);
    itemMatchesBySlot[ni] = itemMatches;
    _matchPrefixSuffixHash<ListItemNode>(
      prevNodes: prevItems,
      nextNodes: nextItems,
      matchPrevForNext: itemMatches,
      prevUsed: prevItemUsedBySlot[pi],
      prebuiltPrevBuckets: prevItemBucketsBySlot[pi],
      edit: edit,
      telemetry: telemetry,
    );
    final List<ListItemNode?> matchedOut = matchedPrevItemsBySlot[ni];
    for (int n = 0; n < nextItems.length; n++) {
      final int p = itemMatches[n];
      if (p >= 0) {
        matchedOut[n] = prevItems[p];
      }
    }
  }

  // Pass 2b: Exact leftover item pool across split or merged lists, before
  // any item is paired by position or by partial evidence, so an unchanged
  // item that moved to another list keeps its ids.
  Map<int, _PoolBucket>? leftoverPool;
  for (int pi = 0; pi < prevCount; pi++) {
    final List<ListItemNode> pItems = prevItemsBySlot[pi];
    final Uint8List used = prevItemUsedBySlot[pi];
    for (int p = 0; p < pItems.length; p++) {
      if (used[p] == 0) {
        leftoverPool ??= <int, _PoolBucket>{};
        (leftoverPool[pItems[p].contentHash] ??= _PoolBucket()).entries.add(
          _PoolItemRef(pi, p),
        );
      }
    }
  }

  if (leftoverPool != null) {
    for (int ni = 0; ni < nextCount; ni++) {
      final List<ListItemNode> nextItems = nextItemsBySlot[ni];
      final List<ListItemNode?> matchedOut = matchedPrevItemsBySlot[ni];
      final Int32List? itemMatches = itemMatchesBySlot[ni];
      assert(nestedPlansBySlot[ni].isEmpty);
      for (int n = 0; n < nextItems.length; n++) {
        if (matchedOut[n] != null ||
            (itemMatches != null && itemMatches[n] != _unmatched)) {
          continue;
        }
        final ListItemNode candidate = nextItems[n];
        final _PoolBucket? bucket = leftoverPool[candidate.contentHash];
        if (bucket == null) {
          continue;
        }
        final _PoolItemRef? hit = _takeFromPoolBucket(
          bucket,
          prevItemsBySlot,
          prevItemUsedBySlot,
          candidate,
          telemetry,
        );
        if (hit != null) {
          matchedOut[n] = prevItemsBySlot[hit.listSlot][hit.itemIndex];
          if (itemMatches != null) {
            itemMatches[n] = hit.listSlot == pairedPrevForNext[ni]
                ? hit.itemIndex
                : _matchedInAnotherList;
          }
        }
      }
    }
  }

  // Pass 2c: Pair by position the items still unmatched in one-to-one gaps
  // of a paired list.
  for (int ni = 0; ni < nextCount; ni++) {
    final Int32List? itemMatches = itemMatchesBySlot[ni];
    if (itemMatches == null) {
      continue;
    }
    final int pi = pairedPrevForNext[ni];
    final List<ListItemNode> prevItems = prevItemsBySlot[pi];
    final List<ListItemNode> nextItems = nextItemsBySlot[ni];
    _pairPositionalGaps<ListItemNode>(
      prevNodes: prevItems,
      nextNodes: nextItems,
      matchPrevForNext: itemMatches,
      prevUsed: prevItemUsedBySlot[pi],
    );
    final List<ListItemNode?> matchedOut = matchedPrevItemsBySlot[ni];
    for (int n = 0; n < nextItems.length; n++) {
      final int p = itemMatches[n];
      if (matchedOut[n] == null &&
          p != _unmatched &&
          p != _matchedInAnotherList) {
        nestedPlansBySlot[ni][n] = _buildNestedItemPlan(
          prevItems[_pairedPrev(p)],
          nextItems[n],
          telemetry,
          edit: edit,
        );
      }
    }
  }

  // Pass 3: Pair remaining unmatched ListItemNodes only when at least half of
  // their child blocks match by contentHash (>= 50% content evidence).
  // 3a: Within already-paired lists first.
  for (int ni = 0; ni < nextCount; ni++) {
    final int pi = pairedPrevForNext[ni];
    if (pi < 0) {
      continue;
    }
    _pairPartialItemsInPairedList(
      prevItems: prevItemsBySlot[pi],
      prevUsed: prevItemUsedBySlot[pi],
      nextItems: nextItemsBySlot[ni],
      matchedPrevItems: matchedPrevItemsBySlot[ni],
      nestedPlansOut: nestedPlansBySlot[ni],
      edit: edit,
      telemetry: telemetry,
    );
  }

  // 3b: Across remaining unused items in all lists (handles inserted lists
  // beside partially-edited lists and split lists with edited items).
  _pairPartialItemsAcrossLists(
    prevLists: prevLists,
    nextLists: nextLists,
    prevItemsBySlot: prevItemsBySlot,
    prevItemUsedBySlot: prevItemUsedBySlot,
    nextItemsBySlot: nextItemsBySlot,
    matchedPrevItemsBySlot: matchedPrevItemsBySlot,
    nestedPlansBySlot: nestedPlansBySlot,
    pairedPrevForNext: pairedPrevForNext,
    prevListPaired: prevListPaired,
    edit: edit,
    telemetry: telemetry,
  );

  for (int ni = 0; ni < nextCount; ni++) {
    final int pi = pairedPrevForNext[ni];
    plansOut[nextListIndices[ni]] = _PendingListReconcile(
      pairedPrevList: pi >= 0 ? prevLists[pi] : null,
      nextList: nextLists[ni],
      matchedPrevItems: matchedPrevItemsBySlot[ni],
      nestedItemPlans: nestedPlansBySlot[ni],
    );
  }
}

_PoolItemRef? _takeFromPoolBucket(
  _PoolBucket bucket,
  List<List<ListItemNode>> prevItemsBySlot,
  List<Uint8List> prevItemUsedBySlot,
  ListItemNode candidate,
  ReconcileTelemetry? telemetry,
) {
  final List<_PoolItemRef> entries = bucket.entries;
  final int len = entries.length;
  while (bucket.cursor < len) {
    final _PoolItemRef ref = entries[bucket.cursor];
    if (prevItemUsedBySlot[ref.listSlot][ref.itemIndex] == 0) {
      break;
    }
    bucket.cursor++;
  }
  if (bucket.cursor >= len) {
    return null;
  }
  final _PoolItemRef first = entries[bucket.cursor];
  if (telemetry != null) {
    telemetry.bucketProbes++;
  }
  if (_compareBlocks(
    prevItemsBySlot[first.listSlot][first.itemIndex],
    candidate,
    telemetry,
  )) {
    prevItemUsedBySlot[first.listSlot][first.itemIndex] = 1;
    bucket.cursor++;
    return first;
  }
  int probes = 0;
  for (
    int k = bucket.cursor + 1;
    k < len && probes < _maxCollisionProbes;
    k++
  ) {
    final _PoolItemRef ref = entries[k];
    if (prevItemUsedBySlot[ref.listSlot][ref.itemIndex] != 0) {
      continue;
    }
    probes++;
    if (telemetry != null) {
      telemetry.bucketProbes++;
    }
    if (_compareBlocks(
      prevItemsBySlot[ref.listSlot][ref.itemIndex],
      candidate,
      telemetry,
    )) {
      prevItemUsedBySlot[ref.listSlot][ref.itemIndex] = 1;
      return ref;
    }
  }
  return null;
}

void _collectItemEvidenceHashes(ListItemNode item, List<int> hashesOut) {
  final List<MarkdownBlockNode> children = rawListItemChildren(item);
  for (int i = 0; i < children.length; i++) {
    final MarkdownBlockNode child = children[i];
    hashesOut.add(child.contentHash);
    if (child is ListNode) {
      final List<ListItemNode> subItems = rawListItems(child);
      for (int j = 0; j < subItems.length; j++) {
        hashesOut.add(subItems[j].contentHash);
      }
    }
  }
}

void _indexItemEvidence(
  ListItemNode item,
  int refIndex,
  Map<int, _IndexBucket> indexOut,
  List<int> scratchHashes,
) {
  scratchHashes.clear();
  _collectItemEvidenceHashes(item, scratchHashes);
  for (int i = 0; i < scratchHashes.length; i++) {
    final int h = scratchHashes[i];
    final _IndexBucket bucket = indexOut[h] ??= _IndexBucket();
    if (bucket.indices.isEmpty || bucket.indices.last != refIndex) {
      bucket.indices.add(refIndex);
    }
  }
}

int _countSharedExactBlocks<T extends MarkdownBlockNode>(
  List<T> a,
  List<T> b,
  Uint8List? aUsedOut,
  Uint8List? bUsedOut,
  ReconcileTelemetry? telemetry,
) {
  if (a.isEmpty || b.isEmpty) {
    return 0;
  }
  final Uint8List aUsed = aUsedOut ?? Uint8List(a.length);
  int shared = 0;
  if (a.length <= 4 && b.length <= 4) {
    for (int j = 0; j < b.length; j++) {
      final T nb = b[j];
      final int nh = nb.contentHash;
      for (int i = 0; i < a.length; i++) {
        if (aUsed[i] == 0 && a[i].contentHash == nh) {
          if (telemetry != null) {
            telemetry.bucketProbes++;
          }
          if (_compareBlocks(a[i], nb, telemetry)) {
            aUsed[i] = 1;
            if (bUsedOut != null) {
              bUsedOut[j] = 1;
            }
            shared++;
            break;
          }
        }
      }
    }
    return shared;
  }

  final Map<int, _IndexBucket> buckets = _buildIndexBuckets(a, 0, a.length - 1);
  for (int j = 0; j < b.length; j++) {
    final _IndexBucket? bucket = buckets[b[j].contentHash];
    if (bucket == null) {
      continue;
    }
    final int p = _takeFromIndexBucket(bucket, a, aUsed, 0, b[j], telemetry);
    if (p >= 0) {
      if (bUsedOut != null) {
        bUsedOut[j] = 1;
      }
      shared++;
    }
  }
  return shared;
}

/// Counts shared child blocks between [prevItem] and [nextItem]. A nested
/// [ListNode] child counts as shared when it has the same `ordered` kind and
/// shares at least half of its own items.
int _sharedItemChildCount(
  ListItemNode prevItem,
  ListItemNode nextItem,
  ReconcileTelemetry? telemetry,
) {
  final List<MarkdownBlockNode> prevChildren = rawListItemChildren(prevItem);
  final List<MarkdownBlockNode> nextChildren = rawListItemChildren(nextItem);
  if (prevChildren.isEmpty || nextChildren.isEmpty) {
    return 0;
  }
  final Uint8List prevUsed = Uint8List(prevChildren.length);
  final Uint8List nextUsed = Uint8List(nextChildren.length);
  int shared = _countSharedExactBlocks<MarkdownBlockNode>(
    prevChildren,
    nextChildren,
    prevUsed,
    nextUsed,
    telemetry,
  );

  for (int n = 0; n < nextChildren.length; n++) {
    if (nextUsed[n] != 0) {
      continue;
    }
    final MarkdownBlockNode nc = nextChildren[n];
    if (nc is! ListNode) {
      continue;
    }
    final List<ListItemNode> nSub = rawListItems(nc);
    if (nSub.isEmpty) {
      continue;
    }
    for (int p = 0; p < prevChildren.length; p++) {
      if (prevUsed[p] != 0) {
        continue;
      }
      final MarkdownBlockNode pc = prevChildren[p];
      if (pc is! ListNode || pc.ordered != nc.ordered) {
        continue;
      }
      final List<ListItemNode> pSub = rawListItems(pc);
      final int maxSub = pSub.length > nSub.length ? pSub.length : nSub.length;
      if (maxSub == 0) {
        continue;
      }
      final int sharedSub = _countSharedExactBlocks<ListItemNode>(
        pSub,
        nSub,
        null,
        null,
        telemetry,
      );
      if (sharedSub > 0 && sharedSub * 2 >= maxSub) {
        prevUsed[p] = 1;
        nextUsed[n] = 1;
        shared++;
        break;
      }
    }
  }
  return shared;
}

bool _meetsChildShareThreshold(
  ListItemNode prevItem,
  ListItemNode nextItem,
  int sharedChildren,
) {
  if (sharedChildren <= 0) {
    return false;
  }
  final int pLen = rawListItemChildren(prevItem).length;
  final int nLen = rawListItemChildren(nextItem).length;
  final int maxLen = pLen > nLen ? pLen : nLen;
  return sharedChildren * 2 >= maxLen;
}

void _pairPartialItemsInPairedList({
  required List<ListItemNode> prevItems,
  required Uint8List prevUsed,
  required List<ListItemNode> nextItems,
  required List<ListItemNode?> matchedPrevItems,
  required Map<int, _PendingItemNestedReconcile> nestedPlansOut,
  required WindowEdit? edit,
  required ReconcileTelemetry? telemetry,
}) {
  final List<int> unusedPrev = <int>[
    for (int p = 0; p < prevItems.length; p++)
      if (prevUsed[p] == 0) p,
  ];
  if (unusedPrev.isEmpty) {
    return;
  }
  bool hasUnmatchedNext = false;
  for (int n = 0; n < nextItems.length; n++) {
    if (matchedPrevItems[n] == null && !nestedPlansOut.containsKey(n)) {
      hasUnmatchedNext = true;
      break;
    }
  }
  if (!hasUnmatchedNext) {
    return;
  }

  final Map<int, _IndexBucket> evidenceIndex = <int, _IndexBucket>{};
  final List<int> scratchHashes = <int>[];
  for (int r = 0; r < unusedPrev.length; r++) {
    _indexItemEvidence(
      prevItems[unusedPrev[r]],
      r,
      evidenceIndex,
      scratchHashes,
    );
  }

  final Uint8List refUsed = Uint8List(unusedPrev.length);
  final Uint8List candidateSeen = Uint8List(unusedPrev.length);
  final List<int> candidates = <int>[];

  for (int n = 0; n < nextItems.length; n++) {
    if (matchedPrevItems[n] != null || nestedPlansOut.containsKey(n)) {
      continue;
    }
    final ListItemNode nextItem = nextItems[n];
    scratchHashes.clear();
    _collectItemEvidenceHashes(nextItem, scratchHashes);
    for (int i = 0; i < scratchHashes.length; i++) {
      final _IndexBucket? bucket = evidenceIndex[scratchHashes[i]];
      if (bucket == null) {
        continue;
      }
      final List<int> refs = bucket.indices;
      if (refs.length <= _maxCollisionProbes) {
        for (int k = 0; k < refs.length; k++) {
          final int r = refs[k];
          if (refUsed[r] == 0 && candidateSeen[r] == 0) {
            candidateSeen[r] = 1;
            candidates.add(r);
          }
        }
      } else {
        while (bucket.cursor < refs.length &&
            refUsed[refs[bucket.cursor]] != 0) {
          bucket.cursor++;
        }
        if (bucket.cursor < refs.length) {
          final int r = refs[bucket.cursor++];
          if (candidateSeen[r] == 0) {
            candidateSeen[r] = 1;
            candidates.add(r);
          }
        }
      }
    }

    int bestRef = -1;
    int bestShared = 0;
    for (int c = 0; c < candidates.length; c++) {
      final int r = candidates[c];
      candidateSeen[r] = 0;
      if (telemetry != null) {
        telemetry.bucketProbes++;
      }
      final ListItemNode prevItem = prevItems[unusedPrev[r]];
      final int shared = _sharedItemChildCount(prevItem, nextItem, telemetry);
      if (_meetsChildShareThreshold(prevItem, nextItem, shared) &&
          (shared > bestShared || (shared == bestShared && r < bestRef))) {
        bestShared = shared;
        bestRef = r;
      }
    }
    candidates.clear();

    if (bestRef >= 0) {
      final int p = unusedPrev[bestRef];
      refUsed[bestRef] = 1;
      prevUsed[p] = 1;
      nestedPlansOut[n] = _buildNestedItemPlan(
        prevItems[p],
        nextItem,
        telemetry,
        edit: edit,
      );
    }
  }
}

void _pairPartialItemsAcrossLists({
  required List<ListNode> prevLists,
  required List<ListNode> nextLists,
  required List<List<ListItemNode>> prevItemsBySlot,
  required List<Uint8List> prevItemUsedBySlot,
  required List<List<ListItemNode>> nextItemsBySlot,
  required List<List<ListItemNode?>> matchedPrevItemsBySlot,
  required List<Map<int, _PendingItemNestedReconcile>> nestedPlansBySlot,
  required Int32List pairedPrevForNext,
  required Uint8List prevListPaired,
  required WindowEdit? edit,
  required ReconcileTelemetry? telemetry,
}) {
  final List<_PoolItemRef> remainingRefs = <_PoolItemRef>[];
  for (int pi = 0; pi < prevLists.length; pi++) {
    final List<ListItemNode> items = prevItemsBySlot[pi];
    final Uint8List used = prevItemUsedBySlot[pi];
    for (int p = 0; p < items.length; p++) {
      if (used[p] == 0) {
        remainingRefs.add(_PoolItemRef(pi, p));
      }
    }
  }
  if (remainingRefs.isEmpty) {
    return;
  }

  bool anyUnmatchedNext = false;
  for (int ni = 0; ni < nextLists.length && !anyUnmatchedNext; ni++) {
    final List<ListItemNode?> matched = matchedPrevItemsBySlot[ni];
    final Map<int, _PendingItemNestedReconcile> nested = nestedPlansBySlot[ni];
    for (int n = 0; n < matched.length; n++) {
      if (matched[n] == null && !nested.containsKey(n)) {
        anyUnmatchedNext = true;
        break;
      }
    }
  }
  if (!anyUnmatchedNext) {
    return;
  }

  final Map<int, _IndexBucket> evidenceIndex = <int, _IndexBucket>{};
  final List<int> scratchHashes = <int>[];
  for (int r = 0; r < remainingRefs.length; r++) {
    final _PoolItemRef ref = remainingRefs[r];
    _indexItemEvidence(
      prevItemsBySlot[ref.listSlot][ref.itemIndex],
      r,
      evidenceIndex,
      scratchHashes,
    );
  }

  final Uint8List refUsed = Uint8List(remainingRefs.length);
  final Uint8List candidateSeen = Uint8List(remainingRefs.length);
  final List<int> candidates = <int>[];

  for (int ni = 0; ni < nextLists.length; ni++) {
    final List<ListItemNode> nextItems = nextItemsBySlot[ni];
    final List<ListItemNode?> matched = matchedPrevItemsBySlot[ni];
    final Map<int, _PendingItemNestedReconcile> nested = nestedPlansBySlot[ni];
    for (int n = 0; n < nextItems.length; n++) {
      if (matched[n] != null || nested.containsKey(n)) {
        continue;
      }
      final ListItemNode nextItem = nextItems[n];
      scratchHashes.clear();
      _collectItemEvidenceHashes(nextItem, scratchHashes);
      for (int i = 0; i < scratchHashes.length; i++) {
        final _IndexBucket? bucket = evidenceIndex[scratchHashes[i]];
        if (bucket == null) {
          continue;
        }
        final List<int> refs = bucket.indices;
        if (refs.length <= _maxCollisionProbes) {
          for (int k = 0; k < refs.length; k++) {
            final int r = refs[k];
            if (refUsed[r] == 0 && candidateSeen[r] == 0) {
              candidateSeen[r] = 1;
              candidates.add(r);
            }
          }
        } else {
          while (bucket.cursor < refs.length &&
              refUsed[refs[bucket.cursor]] != 0) {
            bucket.cursor++;
          }
          if (bucket.cursor < refs.length) {
            final int r = refs[bucket.cursor++];
            if (candidateSeen[r] == 0) {
              candidateSeen[r] = 1;
              candidates.add(r);
            }
          }
        }
      }

      int bestRef = -1;
      int bestShared = 0;
      for (int c = 0; c < candidates.length; c++) {
        final int r = candidates[c];
        candidateSeen[r] = 0;
        if (telemetry != null) {
          telemetry.bucketProbes++;
        }
        final _PoolItemRef ref = remainingRefs[r];
        final ListItemNode prevItem =
            prevItemsBySlot[ref.listSlot][ref.itemIndex];
        final int shared = _sharedItemChildCount(prevItem, nextItem, telemetry);
        if (_meetsChildShareThreshold(prevItem, nextItem, shared) &&
            (shared > bestShared || (shared == bestShared && r < bestRef))) {
          bestShared = shared;
          bestRef = r;
        }
      }
      candidates.clear();

      if (bestRef >= 0) {
        final _PoolItemRef ref = remainingRefs[bestRef];
        refUsed[bestRef] = 1;
        prevItemUsedBySlot[ref.listSlot][ref.itemIndex] = 1;
        nested[n] = _buildNestedItemPlan(
          prevItemsBySlot[ref.listSlot][ref.itemIndex],
          nextItem,
          telemetry,
          edit: edit,
        );
        if (pairedPrevForNext[ni] < 0 &&
            prevListPaired[ref.listSlot] == 0 &&
            prevLists[ref.listSlot].ordered == nextLists[ni].ordered) {
          pairedPrevForNext[ni] = ref.listSlot;
          prevListPaired[ref.listSlot] = 1;
        }
      }
    }
  }
}

_PendingItemNestedReconcile _buildNestedItemPlan(
  ListItemNode prevItem,
  ListItemNode nextItem,
  ReconcileTelemetry? telemetry, {
  required WindowEdit? edit,
}) => _PendingItemNestedReconcile(
  prevItem: prevItem,
  nextItem: nextItem,
  children: _planChildBlocks(
    prevItem.children,
    nextItem.children,
    telemetry,
    edit: edit,
  ),
  telemetry: telemetry,
);

final class _PendingItemNestedReconcile {
  _PendingItemNestedReconcile({
    required this.prevItem,
    required this.nextItem,
    required this.children,
    required this.telemetry,
  });

  final ListItemNode prevItem;
  final ListItemNode nextItem;
  final _ChildBlocksPlan children;
  final ReconcileTelemetry? telemetry;

  void reservePreservedIds(_IdReservationState state) {
    state.reservedIds.add(prevItem.blockId);
    children.reservePreservedIds(state);
  }

  ListItemNode materialize(String Function(String) allocateFreshId) {
    return carryRunAttachment(
      nextItem,
      rebindFrozenListItem(
        nextItem,
        blockId: prevItem.blockId,
        children: children.materialize(allocateFreshId, telemetry),
      ),
    );
  }
}

final class _PendingListReconcile {
  _PendingListReconcile({
    required this.pairedPrevList,
    required this.nextList,
    required this.matchedPrevItems,
    required this.nestedItemPlans,
  });

  final ListNode? pairedPrevList;
  final ListNode nextList;
  final List<ListItemNode?> matchedPrevItems;
  final Map<int, _PendingItemNestedReconcile> nestedItemPlans;

  void reservePreservedIds(_IdReservationState state) {
    if (pairedPrevList != null) {
      state.reservedIds.add(pairedPrevList!.blockId);
    }
    for (int i = 0; i < matchedPrevItems.length; i++) {
      final ListItemNode? prevItem = matchedPrevItems[i];
      if (prevItem != null) {
        state.collect(prevItem);
      }
    }
    for (final _PendingItemNestedReconcile nested in nestedItemPlans.values) {
      nested.reservePreservedIds(state);
    }
  }

  ListNode materialize(String Function(String) allocateFreshId) {
    final String listId = pairedPrevList != null
        ? pairedPrevList!.blockId
        : allocateFreshId(nextList.blockId);
    final List<ListItemNode> nextItems = nextList.items;
    final List<ListItemNode> builtItems = List<ListItemNode>.generate(
      nextItems.length,
      (int i) {
        final ListItemNode? prevItem = matchedPrevItems[i];
        if (prevItem != null) {
          return rebindMatchedBlock(prevItem, nextItems[i]) as ListItemNode;
        }
        final _PendingItemNestedReconcile? nested = nestedItemPlans[i];
        if (nested != null) {
          return nested.materialize(allocateFreshId);
        }
        final MarkdownBlockNode rebound = rebindBlockIdsWithAllocator(
          nextItems[i],
          allocateFreshId,
        );
        return rebound as ListItemNode;
      },
      growable: false,
    );
    return carryRunAttachment(
      nextList,
      rebindFrozenListNode(
        nextList,
        blockId: listId,
        items: freezeFreshList(builtItems),
      ),
    );
  }
}

final class _PendingFootnoteDefReconcile {
  _PendingFootnoteDefReconcile({
    required this.prevDef,
    required this.nextDef,
    required this.children,
    required this.telemetry,
  });

  final FootnoteDefinitionNode prevDef;
  final FootnoteDefinitionNode nextDef;
  final _ChildBlocksPlan children;
  final ReconcileTelemetry? telemetry;

  void reservePreservedIds(_IdReservationState state) {
    state.reservedIds.add(prevDef.blockId);
    children.reservePreservedIds(state);
  }

  FootnoteDefinitionNode materialize(String Function(String) allocateFreshId) {
    return carryRunAttachment(
      nextDef,
      createFrozenFootnoteDefinitionNode(
        blockId: prevDef.blockId,
        label: nextDef.label,
        index: nextDef.index,
        referenceCount: nextDef.referenceCount,
        children: children.materialize(allocateFreshId, telemetry),
        span: nextDef.span,
      ),
    );
  }
}

/// The plan that pairs [nextDef] with [prevDef], the previous definition of
/// its label. The label names the definition, so [nextDef] keeps its id
/// however much of its content changed.
_PendingFootnoteDefReconcile _planFootnoteDef(
  FootnoteDefinitionNode prevDef,
  FootnoteDefinitionNode nextDef,
  ReconcileTelemetry? telemetry, {
  required WindowEdit? edit,
}) => _PendingFootnoteDefReconcile(
  prevDef: prevDef,
  nextDef: nextDef,
  children: _planChildBlocks(
    prevDef.children,
    nextDef.children,
    telemetry,
    edit: edit,
  ),
  telemetry: telemetry,
);

final class _PendingFootnoteSectionReconcile {
  _PendingFootnoteSectionReconcile({
    required this.prevSection,
    required this.nextSection,
    required this.nextIndex,
    required this.matchedPrevDefs,
    required this.pairedPrevDefs,
    required this.partialDefPlans,
    required this.edit,
    required this.telemetry,
  });

  final FootnoteSectionNode prevSection;
  final FootnoteSectionNode nextSection;
  final int nextIndex;
  final List<FootnoteDefinitionNode?> matchedPrevDefs;
  final Map<int, FootnoteDefinitionNode> pairedPrevDefs;
  final Map<int, _PendingFootnoteDefReconcile> partialDefPlans;
  final WindowEdit? edit;
  final ReconcileTelemetry? telemetry;

  void reservePreservedIds(_IdReservationState state) {
    state.reservedIds.add(prevSection.blockId);
    for (int i = 0; i < matchedPrevDefs.length; i++) {
      final FootnoteDefinitionNode? pd = matchedPrevDefs[i];
      if (pd != null) {
        state.collect(pd);
      }
    }
    for (final FootnoteDefinitionNode pd in pairedPrevDefs.values) {
      state.collect(pd);
    }
    for (final _PendingFootnoteDefReconcile partial in partialDefPlans.values) {
      partial.reservePreservedIds(state);
    }
  }

  FootnoteSectionNode materialize(String Function(String) allocateFreshId) {
    final List<FootnoteDefinitionNode> nextDefs = nextSection.definitions;
    final List<FootnoteDefinitionNode> builtDefs =
        List<FootnoteDefinitionNode>.generate(nextDefs.length, (int i) {
          final FootnoteDefinitionNode? pd = matchedPrevDefs[i];
          if (pd != null) {
            return rebindMatchedBlock(pd, nextDefs[i])
                as FootnoteDefinitionNode;
          }
          final FootnoteDefinitionNode? paired = pairedPrevDefs[i];
          if (paired != null) {
            return _pairChangedBlock(
                  paired,
                  nextDefs[i],
                  allocateFreshId,
                  telemetry,
                  edit: edit,
                )
                as FootnoteDefinitionNode;
          }
          final _PendingFootnoteDefReconcile? partial = partialDefPlans[i];
          if (partial != null) {
            return partial.materialize(allocateFreshId);
          }
          return rebindBlockIdsWithAllocator(nextDefs[i], allocateFreshId)
              as FootnoteDefinitionNode;
        }, growable: false);
    return carryRunAttachment(
      nextSection,
      createFrozenFootnoteSectionNode(
        blockId: prevSection.blockId,
        definitions: freezeFreshList(builtDefs),
        span: nextSection.span,
      ),
    );
  }
}

_PendingFootnoteSectionReconcile _planFootnoteSectionReconcile(
  FootnoteSectionNode prevSection,
  FootnoteSectionNode nextSection,
  int nextIndex,
  ReconcileTelemetry? telemetry, {
  required WindowEdit? edit,
}) {
  final List<FootnoteDefinitionNode> pDefs = prevSection.definitions;
  final List<FootnoteDefinitionNode> nDefs = nextSection.definitions;
  final Int32List matchIdx = Int32List(nDefs.length)
    ..fillRange(0, nDefs.length, -1);
  final Uint8List used = Uint8List(pDefs.length);

  _matchPrefixSuffixHash<FootnoteDefinitionNode>(
    prevNodes: pDefs,
    nextNodes: nDefs,
    matchPrevForNext: matchIdx,
    prevUsed: used,
    edit: edit,
    telemetry: telemetry,
  );
  _pairPositionalGaps<FootnoteDefinitionNode>(
    prevNodes: pDefs,
    nextNodes: nDefs,
    matchPrevForNext: matchIdx,
    prevUsed: used,
  );

  final List<FootnoteDefinitionNode?> matched =
      List<FootnoteDefinitionNode?>.filled(nDefs.length, null, growable: false);
  final Map<int, FootnoteDefinitionNode> pairedDefs =
      <int, FootnoteDefinitionNode>{};
  for (int i = 0; i < nDefs.length; i++) {
    final int p = matchIdx[i];
    if (p >= 0) {
      matched[i] = pDefs[p];
    } else if (p != _unmatched) {
      pairedDefs[i] = pDefs[_pairedPrev(p)];
    }
  }

  // Pair the remaining cited footnotes of the same label.
  final Map<String, int> unusedPrevByLabel = <String, int>{};
  for (int p = 0; p < pDefs.length; p++) {
    if (used[p] == 0) {
      unusedPrevByLabel[pDefs[p].label] = p;
    }
  }
  final Map<int, _PendingFootnoteDefReconcile> partialPlans =
      <int, _PendingFootnoteDefReconcile>{};
  if (unusedPrevByLabel.isNotEmpty) {
    for (int n = 0; n < nDefs.length; n++) {
      if (matched[n] != null || pairedDefs.containsKey(n)) {
        continue;
      }
      final int? p = unusedPrevByLabel[nDefs[n].label];
      if (p != null && used[p] == 0) {
        used[p] = 1;
        partialPlans[n] = _planFootnoteDef(
          pDefs[p],
          nDefs[n],
          telemetry,
          edit: edit,
        );
      }
    }
  }

  return _PendingFootnoteSectionReconcile(
    prevSection: prevSection,
    nextSection: nextSection,
    nextIndex: nextIndex,
    matchedPrevDefs: matched,
    pairedPrevDefs: pairedDefs,
    partialDefPlans: partialPlans,
    edit: edit,
    telemetry: telemetry,
  );
}

final class _PendingDocumentFootnotesPlan {
  _PendingDocumentFootnotesPlan({
    required this.nextFootnotes,
    required this.matchedUncitedPrevDefs,
    required this.partialUncitedPlans,
  });

  final List<FootnoteDefinitionNode> nextFootnotes;
  final List<FootnoteDefinitionNode?> matchedUncitedPrevDefs;
  final Map<int, _PendingFootnoteDefReconcile> partialUncitedPlans;

  void reservePreservedIds(_IdReservationState state) {
    for (int i = 0; i < matchedUncitedPrevDefs.length; i++) {
      final FootnoteDefinitionNode? pd = matchedUncitedPrevDefs[i];
      if (pd != null) {
        state.collect(pd);
      }
    }
    for (final _PendingFootnoteDefReconcile partial
        in partialUncitedPlans.values) {
      partial.reservePreservedIds(state);
    }
  }

  List<FootnoteDefinitionNode> materialize(
    List<MarkdownBlockNode> reconciledBlocks,
    String Function(String) allocateFreshId,
  ) {
    final Map<String, FootnoteDefinitionNode> citedByLabel =
        <String, FootnoteDefinitionNode>{};
    final FootnoteSectionNode? sec = footnoteSectionOf(
      reconciledBlocks,
    )?.section;
    if (sec != null) {
      for (final FootnoteDefinitionNode d in sec.definitions) {
        citedByLabel[d.label] = d;
      }
    }

    List<FootnoteDefinitionNode>? out;
    for (int i = 0; i < nextFootnotes.length; i++) {
      final FootnoteDefinitionNode nextDef = nextFootnotes[i];
      FootnoteDefinitionNode? resolved = citedByLabel[nextDef.label];
      if (resolved == null) {
        final FootnoteDefinitionNode? prevDef = matchedUncitedPrevDefs[i];
        if (prevDef != null) {
          final MarkdownBlockNode rebound = rebindMatchedBlock(
            prevDef,
            nextDef,
          );
          resolved = rebound as FootnoteDefinitionNode;
        } else if (partialUncitedPlans.containsKey(i)) {
          resolved = partialUncitedPlans[i]!.materialize(allocateFreshId);
        } else {
          final MarkdownBlockNode rebound = rebindBlockIdsWithAllocator(
            nextDef,
            allocateFreshId,
          );
          resolved = rebound as FootnoteDefinitionNode;
        }
      }
      if (!identical(resolved, nextDef)) {
        out ??= List<FootnoteDefinitionNode>.of(nextFootnotes);
        out[i] = resolved;
      }
    }
    return out == null ? nextFootnotes : freezeFreshList(out);
  }
}

_PendingDocumentFootnotesPlan _planDocumentFootnotes(
  List<FootnoteDefinitionNode> prevFootnotes,
  List<FootnoteDefinitionNode> nextFootnotes,
  List<MarkdownBlockNode> nextBlocks,
  ReconcileTelemetry? telemetry,
) {
  final List<FootnoteDefinitionNode?> matchedUncited =
      List<FootnoteDefinitionNode?>.filled(
        nextFootnotes.length,
        null,
        growable: false,
      );
  final Map<int, _PendingFootnoteDefReconcile> partialUncited =
      <int, _PendingFootnoteDefReconcile>{};

  if (prevFootnotes.isNotEmpty) {
    final Set<String> citedInNext = <String>{};
    final FootnoteSectionNode? sec = footnoteSectionOf(nextBlocks)?.section;
    if (sec != null) {
      for (final FootnoteDefinitionNode d in rawFootnoteSectionDefs(sec)) {
        citedInNext.add(d.label);
      }
    }
    final Map<String, FootnoteDefinitionNode> prevByLabel =
        <String, FootnoteDefinitionNode>{
          for (final FootnoteDefinitionNode d in prevFootnotes) d.label: d,
        };
    for (int i = 0; i < nextFootnotes.length; i++) {
      final FootnoteDefinitionNode nextDef = nextFootnotes[i];
      if (citedInNext.contains(nextDef.label)) {
        // Cited definitions are reconciled via FootnoteSectionNode.
        continue;
      }
      final FootnoteDefinitionNode? prevDef = prevByLabel[nextDef.label];
      if (prevDef == null) {
        continue;
      }
      if (_compareBlocksNoHash(prevDef, nextDef, telemetry)) {
        matchedUncited[i] = prevDef;
      } else {
        partialUncited[i] = _planFootnoteDef(
          prevDef,
          nextDef,
          telemetry,
          edit: null,
        );
      }
    }
  }

  return _PendingDocumentFootnotesPlan(
    nextFootnotes: nextFootnotes,
    matchedUncitedPrevDefs: matchedUncited,
    partialUncitedPlans: partialUncited,
  );
}

/// Scans [doc] recursively (including nested container items and footnotes) to
/// find the highest `inc<gen>-` block ID generation present when
/// [cachedIdGeneration] is absent.
int maxIdGenerationInDoc(MarkdownDocument doc) {
  final int? cached = cachedIdGeneration(doc);
  if (cached != null) {
    return cached;
  }
  int maxGen = 0;
  for (final MarkdownBlockNode block in rawDocumentBlocks(doc)) {
    maxGen = _scanMaxIdGenInBlock(block, maxGen);
  }
  for (final FootnoteDefinitionNode fn in doc.footnotes) {
    maxGen = _scanMaxIdGenInBlock(fn, maxGen);
  }
  return maxGen;
}

/// Package-internal helper returning the highest id generation [block] and
/// its nested blocks hold.
int maxIdGenerationInBlock(MarkdownBlockNode block) =>
    _scanMaxIdGenInBlock(block, 0);

int _scanMaxIdGenInBlock(MarkdownBlockNode block, int currentMax) {
  final int g = _parseIncGeneration(block.blockId);
  final int maxGen = g > currentMax ? g : currentMax;
  if (!holdsChildBlockLists(block)) {
    return maxGen;
  }
  return (_IdGenerationScan(maxGen)..block(block)).maxGen;
}

/// One scan for the highest id generation below a container, with one
/// visitor closure, torn off once, for every container it descends.
final class _IdGenerationScan {
  _IdGenerationScan(this.maxGen);

  int maxGen;

  late final void Function(List<MarkdownBlockNode>) _visitChildren = _list;

  /// Scans the blocks nested in [b], whose own id is already counted.
  void block(MarkdownBlockNode b) {
    forEachChildBlockList(b, _visitChildren);
  }

  void _list(List<MarkdownBlockNode> children) {
    for (int i = 0; i < children.length; i++) {
      final MarkdownBlockNode child = children[i];
      final int g = _parseIncGeneration(child.blockId);
      if (g > maxGen) {
        maxGen = g;
      }
      if (holdsChildBlockLists(child)) {
        forEachChildBlockList(child, _visitChildren);
      }
    }
  }
}

int _maxGeneration(MarkdownDocument a, MarkdownDocument b) {
  final int genA = maxIdGenerationInDoc(a);
  final int genB = maxIdGenerationInDoc(b);
  return genA >= genB ? genA : genB;
}

int _parseIncGeneration(String id) {
  if (id.length > 4 &&
      id.codeUnitAt(0) == 0x69 &&
      id.codeUnitAt(1) == 0x6E &&
      id.codeUnitAt(2) == 0x63) {
    final int dash = id.indexOf('-', 3);
    if (dash > 3) {
      return int.tryParse(id.substring(3, dash)) ?? 0;
    }
  }
  return 0;
}
