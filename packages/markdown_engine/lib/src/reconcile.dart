import 'dart:typed_data';

import 'ast.dart';
import 'document.dart';

/// Reconciles block and list-item identifiers from [previous] onto [next]
/// across a full reparse.
///
/// Matches top-level [MarkdownBlockNode]s and [ListItemNode]s by common prefix,
/// common suffix, and then structural [MarkdownBlockNode.contentHash]. Each
/// matched node preserves [previous]'s [MarkdownBlockNode.blockId] and
/// [MarkdownBlockNode.contentIdentity] while taking [next]'s [SourceSpan]s.
MarkdownDocument reconcileBlockIds(
  MarkdownDocument previous,
  MarkdownDocument next,
) {
  if (identical(previous, next)) {
    return next;
  }
  final List<MarkdownBlockNode> prevBlocks = rawDocumentBlocks(previous);
  final List<MarkdownBlockNode> nextBlocks = rawDocumentBlocks(next);
  if (prevBlocks.isEmpty || nextBlocks.isEmpty) {
    return next;
  }

  final int prevLen = prevBlocks.length;
  final int nextLen = nextBlocks.length;
  final Int32List matchPrevForNext = Int32List(nextLen)
    ..fillRange(0, nextLen, -1);
  final Uint8List prevUsed = Uint8List(prevLen);

  // 1. Prefix match.
  int prefixLen = 0;
  final int minLen = prevLen < nextLen ? prevLen : nextLen;
  while (prefixLen < minLen &&
      blockContentEquals(prevBlocks[prefixLen], nextBlocks[prefixLen])) {
    matchPrevForNext[prefixLen] = prefixLen;
    prevUsed[prefixLen] = 1;
    prefixLen++;
  }

  // 2. Suffix match.
  int prevEnd = prevLen - 1;
  int nextEnd = nextLen - 1;
  while (prevEnd >= prefixLen &&
      nextEnd >= prefixLen &&
      blockContentEquals(prevBlocks[prevEnd], nextBlocks[nextEnd])) {
    matchPrevForNext[nextEnd] = prevEnd;
    prevUsed[prevEnd] = 1;
    prevEnd--;
    nextEnd--;
  }

  // 3. Middle structural hash match.
  if (prefixLen <= prevEnd && prefixLen <= nextEnd) {
    final Map<int, List<int>> buckets = <int, List<int>>{};
    for (int p = prefixLen; p <= prevEnd; p++) {
      final int h = prevBlocks[p].contentHash;
      (buckets[h] ??= <int>[]).add(p);
    }
    for (int n = prefixLen; n <= nextEnd; n++) {
      final MarkdownBlockNode candidate = nextBlocks[n];
      final List<int>? bucket = buckets[candidate.contentHash];
      if (bucket == null) {
        continue;
      }
      for (int k = 0; k < bucket.length; k++) {
        final int p = bucket[k];
        if (prevUsed[p] == 0 && blockContentEquals(prevBlocks[p], candidate)) {
          matchPrevForNext[n] = p;
          prevUsed[p] = 1;
          break;
        }
      }
    }
  }

  // 4. Reconcile ListItemNodes across unmatched ListNodes in the middle window
  //    (and FootnoteDefinitionNodes if an unmatched FootnoteSectionNode remains).
  final Map<int, _PendingListReconcile> listPlans =
      <int, _PendingListReconcile>{};
  _PendingFootnoteSectionReconcile? footnoteSectionPlan;

  if (prefixLen <= prevEnd && prefixLen <= nextEnd) {
    final List<int> prevListIndices = <int>[];
    final List<int> nextListIndices = <int>[];
    int prevFnSecIdx = -1;
    int nextFnSecIdx = -1;

    for (int p = prefixLen; p <= prevEnd; p++) {
      if (prevUsed[p] == 0) {
        final MarkdownBlockNode b = prevBlocks[p];
        if (b is ListNode) {
          prevListIndices.add(p);
        } else if (b is FootnoteSectionNode && prevFnSecIdx < 0) {
          prevFnSecIdx = p;
        }
      }
    }
    for (int n = prefixLen; n <= nextEnd; n++) {
      if (matchPrevForNext[n] < 0) {
        final MarkdownBlockNode b = nextBlocks[n];
        if (b is ListNode) {
          nextListIndices.add(n);
        } else if (b is FootnoteSectionNode && nextFnSecIdx < 0) {
          nextFnSecIdx = n;
        }
      }
    }

    if (prevListIndices.isNotEmpty && nextListIndices.isNotEmpty) {
      _planUnmatchedListReconciliation(
        prevBlocks: prevBlocks,
        nextBlocks: nextBlocks,
        prevListIndices: prevListIndices,
        nextListIndices: nextListIndices,
        plansOut: listPlans,
      );
    }

    if (prevFnSecIdx >= 0 && nextFnSecIdx >= 0) {
      footnoteSectionPlan = _planFootnoteSectionReconcile(
        prevBlocks[prevFnSecIdx] as FootnoteSectionNode,
        nextBlocks[nextFnSecIdx] as FootnoteSectionNode,
        nextFnSecIdx,
      );
    }
  }

  // 5. Reserve all preserved blockIds from previous before assigning unmatched IDs.
  final Set<String> reservedIds = <String>{};
  int maxGen = _maxGeneration(previous, next);

  void collectPreservedIds(MarkdownBlockNode b) {
    reservedIds.add(b.blockId);
    final int gen = _parseIncGeneration(b.blockId);
    if (gen > maxGen) {
      maxGen = gen;
    }
    switch (b) {
      case FrontmatterNode():
      case HeadingNode():
      case ParagraphNode():
      case CodeBlockNode():
      case TableNode():
      case ThematicBreakNode():
      case HtmlBlockNode():
      case MathBlockNode():
        break;
      case BlockQuoteNode():
        for (final MarkdownBlockNode c in rawBlockQuoteChildren(b)) {
          collectPreservedIds(c);
        }
      case AlertNode():
        for (final MarkdownBlockNode c in rawAlertChildren(b)) {
          collectPreservedIds(c);
        }
      case ListNode():
        for (final ListItemNode item in rawListItems(b)) {
          collectPreservedIds(item);
        }
      case ListItemNode():
        for (final MarkdownBlockNode c in rawListItemChildren(b)) {
          collectPreservedIds(c);
        }
      case DetailsBlockNode():
        for (final MarkdownBlockNode c in rawDetailsChildren(b)) {
          collectPreservedIds(c);
        }
      case AlignedBlockNode():
        for (final MarkdownBlockNode c in rawAlignedChildren(b)) {
          collectPreservedIds(c);
        }
      case FigureBlockNode():
        for (final MarkdownBlockNode c in rawFigureChildren(b)) {
          collectPreservedIds(c);
        }
      case DefinitionListNode():
        for (final DefinitionGroup g in rawDefinitionGroups(b)) {
          for (final List<MarkdownBlockNode> def in rawDefinitionBodies(g)) {
            for (final MarkdownBlockNode c in def) {
              collectPreservedIds(c);
            }
          }
        }
      case FootnoteDefinitionNode():
        for (final MarkdownBlockNode c in rawFootnoteDefChildren(b)) {
          collectPreservedIds(c);
        }
      case FootnoteSectionNode():
        for (final FootnoteDefinitionNode d in rawFootnoteSectionDefs(b)) {
          collectPreservedIds(d);
        }
    }
  }

  for (int n = 0; n < nextLen; n++) {
    final int p = matchPrevForNext[n];
    if (p >= 0) {
      collectPreservedIds(prevBlocks[p]);
    }
  }
  for (final _PendingListReconcile plan in listPlans.values) {
    plan.reservePreservedIds(collectPreservedIds, reservedIds);
  }
  if (footnoteSectionPlan != null) {
    reservedIds.add(footnoteSectionPlan.prevSection.blockId);
    for (final FootnoteDefinitionNode? matchedDef
        in footnoteSectionPlan.matchedPrevDefs) {
      if (matchedDef != null) {
        collectPreservedIds(matchedDef);
      }
    }
  }

  final int nextIdGen = maxGen + 1;
  int freshCounter = 0;
  bool allocatedFreshId = false;

  String allocateUnmatchedId(String candidate) {
    if (reservedIds.add(candidate)) {
      return candidate;
    }
    allocatedFreshId = true;
    while (true) {
      final String fresh = 'inc$nextIdGen-${freshCounter++}';
      if (reservedIds.add(fresh)) {
        return fresh;
      }
    }
  }

  // 6. Materialize reconciled top-level blocks.
  List<MarkdownBlockNode>? outBlocks;
  for (int n = 0; n < nextLen; n++) {
    final MarkdownBlockNode nextBlock = nextBlocks[n];
    final int p = matchPrevForNext[n];
    final MarkdownBlockNode resolved;
    if (p >= 0) {
      resolved = rebindMatchedBlock(prevBlocks[p], nextBlock);
    } else if (listPlans.containsKey(n)) {
      resolved = listPlans[n]!.materialize(allocateUnmatchedId);
    } else if (footnoteSectionPlan != null &&
        footnoteSectionPlan.nextIndex == n) {
      resolved = footnoteSectionPlan.materialize(allocateUnmatchedId);
    } else {
      resolved = rebindBlockIdsWithAllocator(nextBlock, allocateUnmatchedId);
    }
    if (!identical(resolved, nextBlock)) {
      outBlocks ??= List<MarkdownBlockNode>.of(nextBlocks);
      outBlocks[n] = resolved;
    }
  }

  final List<MarkdownBlockNode> finalBlocks = outBlocks == null
      ? nextBlocks
      : freezeFreshList(outBlocks);

  // 7. Reconcile document.footnotes if present so cited FootnoteDefinitionNodes
  //    stay aligned with FootnoteSectionNode.definitions.
  List<FootnoteDefinitionNode>? finalFootnotes;
  if (next.footnotes.isNotEmpty && previous.footnotes.isNotEmpty) {
    finalFootnotes = _reconcileDocumentFootnotes(
      previous.footnotes,
      next.footnotes,
      finalBlocks,
      allocateUnmatchedId,
    );
  }

  final int? prevGen = cachedIdGeneration(previous);
  final int? nextDocGen = cachedIdGeneration(next);
  final int? effectiveGen = allocatedFreshId
      ? nextIdGen
      : (prevGen != null || nextDocGen != null ? maxGen : null);

  return replaceDocumentBlocks(
    next,
    blocks: finalBlocks,
    footnotes: finalFootnotes,
    idGeneration: effectiveGen,
  );
}

void _planUnmatchedListReconciliation({
  required List<MarkdownBlockNode> prevBlocks,
  required List<MarkdownBlockNode> nextBlocks,
  required List<int> prevListIndices,
  required List<int> nextListIndices,
  required Map<int, _PendingListReconcile> plansOut,
}) {
  final Uint8List prevListPaired = Uint8List(prevListIndices.length);
  final Int32List pairedPrevSlotForNextSlot = Int32List(nextListIndices.length)
    ..fillRange(0, nextListIndices.length, -1);

  // Pass A: pair lists sharing at least one ListItemNode by content.
  for (int ni = 0; ni < nextListIndices.length; ni++) {
    final ListNode nextList = nextBlocks[nextListIndices[ni]] as ListNode;
    final List<ListItemNode> nextItems = rawListItems(nextList);
    if (nextItems.isEmpty) {
      continue;
    }
    for (int pi = 0; pi < prevListIndices.length; pi++) {
      if (prevListPaired[pi] != 0) {
        continue;
      }
      final ListNode prevList = prevBlocks[prevListIndices[pi]] as ListNode;
      if (_listsShareAnyItem(rawListItems(prevList), nextItems)) {
        pairedPrevSlotForNextSlot[ni] = pi;
        prevListPaired[pi] = 1;
        break;
      }
    }
  }

  // Pass B: pair remaining lists of the same ordered/bullet kind in order.
  for (int ni = 0; ni < nextListIndices.length; ni++) {
    if (pairedPrevSlotForNextSlot[ni] >= 0) {
      continue;
    }
    final ListNode nextList = nextBlocks[nextListIndices[ni]] as ListNode;
    for (int pi = 0; pi < prevListIndices.length; pi++) {
      if (prevListPaired[pi] != 0) {
        continue;
      }
      final ListNode prevList = prevBlocks[prevListIndices[pi]] as ListNode;
      if (prevList.ordered == nextList.ordered) {
        pairedPrevSlotForNextSlot[ni] = pi;
        prevListPaired[pi] = 1;
        break;
      }
    }
  }

  final List<Uint8List> prevItemUsedByListSlot = <Uint8List>[
    for (int pi = 0; pi < prevListIndices.length; pi++)
      Uint8List(
        rawListItems(prevBlocks[prevListIndices[pi]] as ListNode).length,
      ),
  ];

  // Primary prefix/suffix/hash item match within each paired list.
  final List<_PendingListReconcile> createdPlans = <_PendingListReconcile>[];
  for (int ni = 0; ni < nextListIndices.length; ni++) {
    final int nBlockIdx = nextListIndices[ni];
    final ListNode nextList = nextBlocks[nBlockIdx] as ListNode;
    final int pi = pairedPrevSlotForNextSlot[ni];
    final ListNode? pairedPrev = pi >= 0
        ? prevBlocks[prevListIndices[pi]] as ListNode
        : null;
    final _PendingListReconcile plan = _buildListReconcilePlan(
      pairedPrev: pairedPrev,
      prevItemUsed: pi >= 0 ? prevItemUsedByListSlot[pi] : null,
      nextList: nextList,
    );
    plansOut[nBlockIdx] = plan;
    createdPlans.add(plan);
  }

  // Leftover pool across split/merged lists in the middle window.
  Map<int, List<ListItemNode>>? leftoverItemBuckets;
  for (int pi = 0; pi < prevListIndices.length; pi++) {
    final List<ListItemNode> pItems = rawListItems(
      prevBlocks[prevListIndices[pi]] as ListNode,
    );
    final Uint8List used = prevItemUsedByListSlot[pi];
    for (int k = 0; k < pItems.length; k++) {
      if (used[k] == 0) {
        leftoverItemBuckets ??= <int, List<ListItemNode>>{};
        (leftoverItemBuckets[pItems[k].contentHash] ??= <ListItemNode>[]).add(
          pItems[k],
        );
      }
    }
  }

  if (leftoverItemBuckets != null) {
    for (final _PendingListReconcile plan in createdPlans) {
      plan.matchRemainingFromPool(leftoverItemBuckets);
    }
  }
}

bool _listsShareAnyItem(
  List<ListItemNode> prevItems,
  List<ListItemNode> nextItems,
) {
  if (prevItems.isEmpty || nextItems.isEmpty) {
    return false;
  }
  final Map<int, List<ListItemNode>> byHash = <int, List<ListItemNode>>{};
  for (int i = 0; i < prevItems.length; i++) {
    final ListItemNode p = prevItems[i];
    (byHash[p.contentHash] ??= <ListItemNode>[]).add(p);
  }
  for (int j = 0; j < nextItems.length; j++) {
    final ListItemNode n = nextItems[j];
    final List<ListItemNode>? bucket = byHash[n.contentHash];
    if (bucket != null) {
      for (int k = 0; k < bucket.length; k++) {
        if (blockContentEquals(bucket[k], n)) {
          return true;
        }
      }
    }
  }
  return false;
}

_PendingListReconcile _buildListReconcilePlan({
  required ListNode? pairedPrev,
  required Uint8List? prevItemUsed,
  required ListNode nextList,
}) {
  final List<ListItemNode> nextItems = nextList.items;
  final List<ListItemNode?> matchedPrevItems = List<ListItemNode?>.filled(
    nextItems.length,
    null,
    growable: false,
  );
  final Map<int, _PendingItemNestedReconcile> nestedPlans =
      <int, _PendingItemNestedReconcile>{};

  if (pairedPrev != null && prevItemUsed != null) {
    final List<ListItemNode> prevItems = pairedPrev.items;
    final int pLen = prevItems.length;
    final int nLen = nextItems.length;

    int prefix = 0;
    final int minLen = pLen < nLen ? pLen : nLen;
    while (prefix < minLen &&
        blockContentEquals(prevItems[prefix], nextItems[prefix])) {
      matchedPrevItems[prefix] = prevItems[prefix];
      prevItemUsed[prefix] = 1;
      prefix++;
    }

    int pEnd = pLen - 1;
    int nEnd = nLen - 1;
    while (pEnd >= prefix &&
        nEnd >= prefix &&
        blockContentEquals(prevItems[pEnd], nextItems[nEnd])) {
      matchedPrevItems[nEnd] = prevItems[pEnd];
      prevItemUsed[pEnd] = 1;
      pEnd--;
      nEnd--;
    }

    if (prefix <= pEnd && prefix <= nEnd) {
      final Map<int, List<int>> buckets = <int, List<int>>{};
      for (int p = prefix; p <= pEnd; p++) {
        (buckets[prevItems[p].contentHash] ??= <int>[]).add(p);
      }
      for (int n = prefix; n <= nEnd; n++) {
        final ListItemNode candidate = nextItems[n];
        final List<int>? bucket = buckets[candidate.contentHash];
        if (bucket == null) {
          continue;
        }
        for (int k = 0; k < bucket.length; k++) {
          final int p = bucket[k];
          if (prevItemUsed[p] == 0 &&
              blockContentEquals(prevItems[p], candidate)) {
            matchedPrevItems[n] = prevItems[p];
            prevItemUsed[p] = 1;
            break;
          }
        }
      }

      // Pair remaining unmatched items that both contain nested ListNodes.
      final List<int> unmatchedPrevItems = <int>[
        for (int p = prefix; p <= pEnd; p++)
          if (prevItemUsed[p] == 0 && _itemHasNestedList(prevItems[p])) p,
      ];
      int upCursor = 0;
      for (
        int n = prefix;
        n <= nEnd && upCursor < unmatchedPrevItems.length;
        n++
      ) {
        if (matchedPrevItems[n] == null && _itemHasNestedList(nextItems[n])) {
          final int p = unmatchedPrevItems[upCursor++];
          prevItemUsed[p] = 1;
          nestedPlans[n] = _buildNestedItemPlan(prevItems[p], nextItems[n]);
        }
      }
    }
  }

  return _PendingListReconcile(
    pairedPrevList: pairedPrev,
    nextList: nextList,
    matchedPrevItems: matchedPrevItems,
    nestedItemPlans: nestedPlans,
  );
}

bool _itemHasNestedList(ListItemNode item) {
  final List<MarkdownBlockNode> children = rawListItemChildren(item);
  for (int i = 0; i < children.length; i++) {
    if (children[i] is ListNode) {
      return true;
    }
  }
  return false;
}

_PendingItemNestedReconcile _buildNestedItemPlan(
  ListItemNode prevItem,
  ListItemNode nextItem,
) {
  final List<MarkdownBlockNode> prevChildren = prevItem.children;
  final List<MarkdownBlockNode> nextChildren = nextItem.children;
  final Int32List matchPrevForNext = Int32List(nextChildren.length)
    ..fillRange(0, nextChildren.length, -1);
  final Uint8List prevUsed = Uint8List(prevChildren.length);

  int prefix = 0;
  final int minLen = prevChildren.length < nextChildren.length
      ? prevChildren.length
      : nextChildren.length;
  while (prefix < minLen &&
      blockContentEquals(prevChildren[prefix], nextChildren[prefix])) {
    matchPrevForNext[prefix] = prefix;
    prevUsed[prefix] = 1;
    prefix++;
  }

  int pEnd = prevChildren.length - 1;
  int nEnd = nextChildren.length - 1;
  while (pEnd >= prefix &&
      nEnd >= prefix &&
      blockContentEquals(prevChildren[pEnd], nextChildren[nEnd])) {
    matchPrevForNext[nEnd] = pEnd;
    prevUsed[pEnd] = 1;
    pEnd--;
    nEnd--;
  }

  final Map<int, _PendingListReconcile> childListPlans =
      <int, _PendingListReconcile>{};
  if (prefix <= pEnd && prefix <= nEnd) {
    final List<int> pLists = <int>[
      for (int p = prefix; p <= pEnd; p++)
        if (prevUsed[p] == 0 && prevChildren[p] is ListNode) p,
    ];
    final List<int> nLists = <int>[
      for (int n = prefix; n <= nEnd; n++)
        if (matchPrevForNext[n] < 0 && nextChildren[n] is ListNode) n,
    ];
    if (pLists.isNotEmpty && nLists.isNotEmpty) {
      _planUnmatchedListReconciliation(
        prevBlocks: prevChildren,
        nextBlocks: nextChildren,
        prevListIndices: pLists,
        nextListIndices: nLists,
        plansOut: childListPlans,
      );
    }
  }

  return _PendingItemNestedReconcile(
    prevItem: prevItem,
    nextItem: nextItem,
    prevChildren: prevChildren,
    nextChildren: nextChildren,
    matchPrevForNext: matchPrevForNext,
    childListPlans: childListPlans,
  );
}

final class _PendingItemNestedReconcile {
  _PendingItemNestedReconcile({
    required this.prevItem,
    required this.nextItem,
    required this.prevChildren,
    required this.nextChildren,
    required this.matchPrevForNext,
    required this.childListPlans,
  });

  final ListItemNode prevItem;
  final ListItemNode nextItem;
  final List<MarkdownBlockNode> prevChildren;
  final List<MarkdownBlockNode> nextChildren;
  final Int32List matchPrevForNext;
  final Map<int, _PendingListReconcile> childListPlans;

  void reservePreservedIds(
    void Function(MarkdownBlockNode) collectPreservedIds,
    Set<String> reservedIds,
  ) {
    reservedIds.add(prevItem.blockId);
    for (int n = 0; n < nextChildren.length; n++) {
      final int p = matchPrevForNext[n];
      if (p >= 0) {
        collectPreservedIds(prevChildren[p]);
      }
    }
    for (final _PendingListReconcile plan in childListPlans.values) {
      plan.reservePreservedIds(collectPreservedIds, reservedIds);
    }
  }

  ListItemNode materialize(String Function(String) allocateUnmatchedId) {
    final List<MarkdownBlockNode> built = List<MarkdownBlockNode>.generate(
      nextChildren.length,
      (int n) {
        final int p = matchPrevForNext[n];
        if (p >= 0) {
          return rebindMatchedBlock(prevChildren[p], nextChildren[n]);
        }
        final _PendingListReconcile? childPlan = childListPlans[n];
        if (childPlan != null) {
          return childPlan.materialize(allocateUnmatchedId);
        }
        return rebindBlockIdsWithAllocator(
          nextChildren[n],
          allocateUnmatchedId,
        );
      },
      growable: false,
    );
    return createFrozenListItemNode(
      blockId: prevItem.blockId,
      taskState: nextItem.taskState,
      children: freezeFreshList(built),
      span: nextItem.span,
      contentIdentity: nextItem.contentIdentity,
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

  void matchRemainingFromPool(Map<int, List<ListItemNode>> pool) {
    final List<ListItemNode> nextItems = nextList.items;
    for (int n = 0; n < nextItems.length; n++) {
      if (matchedPrevItems[n] != null || nestedItemPlans.containsKey(n)) {
        continue;
      }
      final ListItemNode candidate = nextItems[n];
      final List<ListItemNode>? bucket = pool[candidate.contentHash];
      if (bucket == null || bucket.isEmpty) {
        continue;
      }
      for (int k = 0; k < bucket.length; k++) {
        if (blockContentEquals(bucket[k], candidate)) {
          matchedPrevItems[n] = bucket.removeAt(k);
          break;
        }
      }
    }
  }

  void reservePreservedIds(
    void Function(MarkdownBlockNode) collectPreservedIds,
    Set<String> reservedIds,
  ) {
    if (pairedPrevList != null) {
      reservedIds.add(pairedPrevList!.blockId);
    }
    for (int i = 0; i < matchedPrevItems.length; i++) {
      final ListItemNode? prevItem = matchedPrevItems[i];
      if (prevItem != null) {
        collectPreservedIds(prevItem);
      }
    }
    for (final _PendingItemNestedReconcile nested in nestedItemPlans.values) {
      nested.reservePreservedIds(collectPreservedIds, reservedIds);
    }
  }

  ListNode materialize(String Function(String) allocateUnmatchedId) {
    final String listId = pairedPrevList != null
        ? pairedPrevList!.blockId
        : allocateUnmatchedId(nextList.blockId);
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
          return nested.materialize(allocateUnmatchedId);
        }
        final MarkdownBlockNode rebound = rebindBlockIdsWithAllocator(
          nextItems[i],
          allocateUnmatchedId,
        );
        return rebound as ListItemNode;
      },
      growable: false,
    );
    return createFrozenListNode(
      blockId: listId,
      ordered: nextList.ordered,
      start: nextList.start,
      tight: nextList.tight,
      delimiter: nextList.delimiter,
      items: freezeFreshList(builtItems),
      span: nextList.span,
      contentIdentity: nextList.contentIdentity,
    );
  }
}

final class _PendingFootnoteSectionReconcile {
  _PendingFootnoteSectionReconcile({
    required this.prevSection,
    required this.nextSection,
    required this.nextIndex,
    required this.matchedPrevDefs,
  });

  final FootnoteSectionNode prevSection;
  final FootnoteSectionNode nextSection;
  final int nextIndex;
  final List<FootnoteDefinitionNode?> matchedPrevDefs;

  FootnoteSectionNode materialize(String Function(String) allocateUnmatchedId) {
    final List<FootnoteDefinitionNode> nextDefs = nextSection.definitions;
    final List<FootnoteDefinitionNode> builtDefs = <FootnoteDefinitionNode>[];
    for (int i = 0; i < nextDefs.length; i++) {
      final FootnoteDefinitionNode? pd = matchedPrevDefs[i];
      if (pd != null) {
        final MarkdownBlockNode r = rebindMatchedBlock(pd, nextDefs[i]);
        builtDefs.add(r as FootnoteDefinitionNode);
      } else {
        final MarkdownBlockNode r = rebindBlockIdsWithAllocator(
          nextDefs[i],
          allocateUnmatchedId,
        );
        builtDefs.add(r as FootnoteDefinitionNode);
      }
    }
    return createFrozenFootnoteSectionNode(
      blockId: prevSection.blockId,
      definitions: freezeFreshList(builtDefs),
      span: nextSection.span,
      contentIdentity: nextSection.contentIdentity,
    );
  }
}

_PendingFootnoteSectionReconcile _planFootnoteSectionReconcile(
  FootnoteSectionNode prevSection,
  FootnoteSectionNode nextSection,
  int nextIndex,
) {
  final List<FootnoteDefinitionNode> pDefs = prevSection.definitions;
  final List<FootnoteDefinitionNode> nDefs = nextSection.definitions;
  final List<FootnoteDefinitionNode?> matched =
      List<FootnoteDefinitionNode?>.filled(nDefs.length, null, growable: false);
  final Uint8List used = Uint8List(pDefs.length);

  int prefix = 0;
  final int minLen = pDefs.length < nDefs.length ? pDefs.length : nDefs.length;
  while (prefix < minLen && blockContentEquals(pDefs[prefix], nDefs[prefix])) {
    matched[prefix] = pDefs[prefix];
    used[prefix] = 1;
    prefix++;
  }
  int pEnd = pDefs.length - 1;
  int nEnd = nDefs.length - 1;
  while (pEnd >= prefix &&
      nEnd >= prefix &&
      blockContentEquals(pDefs[pEnd], nDefs[nEnd])) {
    matched[nEnd] = pDefs[pEnd];
    used[pEnd] = 1;
    pEnd--;
    nEnd--;
  }
  if (prefix <= pEnd && prefix <= nEnd) {
    final Map<int, List<int>> buckets = <int, List<int>>{};
    for (int p = prefix; p <= pEnd; p++) {
      (buckets[pDefs[p].contentHash] ??= <int>[]).add(p);
    }
    for (int n = prefix; n <= nEnd; n++) {
      final List<int>? bucket = buckets[nDefs[n].contentHash];
      if (bucket == null) {
        continue;
      }
      for (int k = 0; k < bucket.length; k++) {
        final int p = bucket[k];
        if (used[p] == 0 && blockContentEquals(pDefs[p], nDefs[n])) {
          matched[n] = pDefs[p];
          used[p] = 1;
          break;
        }
      }
    }
  }
  return _PendingFootnoteSectionReconcile(
    prevSection: prevSection,
    nextSection: nextSection,
    nextIndex: nextIndex,
    matchedPrevDefs: matched,
  );
}

List<FootnoteDefinitionNode> _reconcileDocumentFootnotes(
  List<FootnoteDefinitionNode> prevFootnotes,
  List<FootnoteDefinitionNode> nextFootnotes,
  List<MarkdownBlockNode> reconciledBlocks,
  String Function(String) allocateUnmatchedId,
) {
  final Map<String, FootnoteDefinitionNode> citedByLabel =
      <String, FootnoteDefinitionNode>{};
  if (reconciledBlocks.isNotEmpty &&
      reconciledBlocks.last is FootnoteSectionNode) {
    final FootnoteSectionNode sec =
        reconciledBlocks.last as FootnoteSectionNode;
    for (final FootnoteDefinitionNode d in sec.definitions) {
      citedByLabel[d.label] = d;
    }
  }

  final Map<String, FootnoteDefinitionNode> prevUncitedByLabel =
      <String, FootnoteDefinitionNode>{};
  for (final FootnoteDefinitionNode d in prevFootnotes) {
    if (!citedByLabel.containsKey(d.label)) {
      prevUncitedByLabel[d.label] = d;
    }
  }

  List<FootnoteDefinitionNode>? out;
  for (int i = 0; i < nextFootnotes.length; i++) {
    final FootnoteDefinitionNode nextDef = nextFootnotes[i];
    FootnoteDefinitionNode? resolved = citedByLabel[nextDef.label];
    if (resolved == null) {
      final FootnoteDefinitionNode? prevDef = prevUncitedByLabel[nextDef.label];
      if (prevDef != null && blockContentEquals(prevDef, nextDef)) {
        final String assigned = allocateUnmatchedId(prevDef.blockId);
        final MarkdownBlockNode rebound = assigned == prevDef.blockId
            ? rebindMatchedBlock(prevDef, nextDef)
            : rebindBlockIdsWithAllocator(nextDef, (_) => assigned);
        resolved = rebound as FootnoteDefinitionNode;
      } else {
        final MarkdownBlockNode rebound = rebindBlockIdsWithAllocator(
          nextDef,
          allocateUnmatchedId,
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

int _maxGeneration(MarkdownDocument a, MarkdownDocument b) {
  int maxGen = 0;
  final int? ga = cachedIdGeneration(a);
  if (ga != null && ga > maxGen) {
    maxGen = ga;
  }
  final int? gb = cachedIdGeneration(b);
  if (gb != null && gb > maxGen) {
    maxGen = gb;
  }
  for (final MarkdownBlockNode block in rawDocumentBlocks(a)) {
    final int g = _parseIncGeneration(block.blockId);
    if (g > maxGen) {
      maxGen = g;
    }
  }
  for (final MarkdownBlockNode block in rawDocumentBlocks(b)) {
    final int g = _parseIncGeneration(block.blockId);
    if (g > maxGen) {
      maxGen = g;
    }
  }
  return maxGen;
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
