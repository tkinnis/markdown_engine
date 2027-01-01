import 'dart:typed_data';

import 'package:meta/meta.dart';

import 'ast.dart';
import 'ast_walkers.dart';
import 'block_direction.dart';
import 'block_parser.dart';
import 'budgets.dart';
import 'debug_counters.dart';
import 'emoji.dart';
import 'entities.dart';
import 'footnote_citation_order.dart';
import 'github_dollar_math.dart';
import 'html_block_parser.dart';
import 'html_fold.dart';
import 'link_definitions.dart';
import 'list_nesting.dart';
import 'options.dart';
import 'raw_inline_directive.dart';
import 'resolution_log.dart';
import 'security.dart';
import 'slugs.dart';
import 'text_source_map.dart';
import 'unicode.dart';
import 'url_utils.dart';

/// Window-aware identifier carry-over state passed into [parseInlines] during
/// an incremental full-reparse fallback so top-level blocks and footnote
/// definitions outside `[normStart, normNewEnd)` take their previous `blockId`
/// (and unchanged `contentIdentity`) directly at node creation time without
/// node copying or `contentHash` evaluation.
final class FallbackIdCarryOver {
  /// Creates a [FallbackIdCarryOver] context for a full-reparse fallback.
  factory FallbackIdCarryOver({
    required List<MarkdownBlockNode> prevBlocks,
    List<MarkdownBlockNode>? prevFoldBlocks,
    HtmlRunIndex prevRunIndex = HtmlRunIndex.empty,
    required Map<String, MarkdownLinkDefinition> prevLinkDefinitions,
    required Map<String, String> prevAbbreviations,
    required List<FootnoteDefinitionNode> prevFootnotes,
    required Map<String, MarkdownLinkDefinition> nextLinkDefinitions,
    required Map<String, String> nextAbbreviations,
    required Map<String, RawFootnoteDef> nextRawFootnotes,
    required int normStart,
    required int normOldEnd,
    required int normNewEnd,
    required bool oldWithinBudgets,
  }) {
    final int nonFnCount = _nonFnCount(prevBlocks);
    final List<MarkdownBlockNode> resolvedPrevFoldBlocks =
        prevFoldBlocks ?? prevBlocks;
    final bool sameFoldView = identical(resolvedPrevFoldBlocks, prevBlocks);
    final int foldNonFnCount = sameFoldView
        ? nonFnCount
        : _nonFnCount(resolvedPrevFoldBlocks);
    return FallbackIdCarryOver._(
      prevBlocks: prevBlocks,
      prevNonFnCount: nonFnCount,
      prevFoldBlocks: resolvedPrevFoldBlocks,
      prevFoldNonFnCount: foldNonFnCount,
      prevFootnoteSection: _trailingFootnoteSection(resolvedPrevFoldBlocks),
      prevFootnotesByLabel: _indexFootnotesByLabel(prevFootnotes),
      normStart: normStart,
      normOldEnd: normOldEnd,
      normNewEnd: normNewEnd,
      offsetDelta: normNewEnd - normOldEnd,
      oldWithinBudgets: oldWithinBudgets,
      linkDefsUnchanged: _linkDefsContentEqual(
        prevLinkDefinitions,
        nextLinkDefinitions,
      ),
      abbrsUnchanged: _stringMapEqual(prevAbbreviations, nextAbbreviations),
      footnoteKeysUnchanged: _footnoteKeysEqual(
        prevFootnotes,
        nextRawFootnotes,
      ),
      usedPrevMask: Uint8List(nonFnCount),
      foldUsedPrevMask: sameFoldView ? null : Uint8List(foldNonFnCount),
      prevRunIndex: prevRunIndex,
    );
  }

  /// A carry-over for resolving the same text again in place: the blocks a
  /// resolution of the source [prevBlocks] spans makes take the ids of the
  /// previous ones they match, as blocks before an edit window do.
  ///
  /// A leaf keeps its content identity only when the facts it read are
  /// unchanged: a leaf that saw a bracket never does, since the link or
  /// footnote it read may have changed; with [abbreviationsUnchanged] false
  /// no leaf does; and with [oldWithinBudgets] false, the previous blocks
  /// having refused an expansion or stopped on the token budget, none does.
  factory FallbackIdCarryOver.inPlace({
    required List<MarkdownBlockNode> prevBlocks,
    required bool abbreviationsUnchanged,
    required bool oldWithinBudgets,
  }) {
    final int count = prevBlocks.length;
    return FallbackIdCarryOver._(
      prevBlocks: prevBlocks,
      prevNonFnCount: count,
      prevFoldBlocks: prevBlocks,
      prevFoldNonFnCount: count,
      prevFootnoteSection: null,
      prevFootnotesByLabel: const <String, FootnoteDefinitionNode>{},
      normStart: _noEditWindow,
      normOldEnd: _noEditWindow,
      normNewEnd: _noEditWindow,
      offsetDelta: 0,
      oldWithinBudgets: oldWithinBudgets,
      linkDefsUnchanged: false,
      abbrsUnchanged: abbreviationsUnchanged,
      footnoteKeysUnchanged: false,
      usedPrevMask: Uint8List(count),
      foldUsedPrevMask: null,
      prevRunIndex: HtmlRunIndex.empty,
    );
  }

  /// The window of [FallbackIdCarryOver.inPlace]: past every source offset,
  /// so every block lies before it.
  static const int _noEditWindow = 0x7FFFFFFF;

  FallbackIdCarryOver._({
    required this.prevBlocks,
    required this.prevNonFnCount,
    required this.prevFoldBlocks,
    required this.prevFoldNonFnCount,
    required this.prevFootnoteSection,
    required this.prevFootnotesByLabel,
    required this.normStart,
    required this.normOldEnd,
    required this.normNewEnd,
    required this.offsetDelta,
    required this.oldWithinBudgets,
    required this.linkDefsUnchanged,
    required this.abbrsUnchanged,
    required this.footnoteKeysUnchanged,
    required this.usedPrevMask,
    required Uint8List? foldUsedPrevMask,
    required this.prevRunIndex,
  }) : _foldUsedPrevMask = foldUsedPrevMask;

  /// The runs of the previous document's fold: [prevFoldBlocks] is folded
  /// from [prevBlocks] through them.
  final HtmlRunIndex prevRunIndex;

  /// Writes the fold-view fields after the resolution folded
  /// [nextMarkdownLayer] through [nextRunIndex]: a fold node outside every
  /// run of both documents takes its Markdown block's carried and used
  /// bits, and a fold node inside a run, or one whose Markdown block held
  /// other ids than its fold node in the previous document
  /// ([writeBackFoldBlocks]), is uncarried, its id coming from the window
  /// reconcile by content hash. With no run in either document every
  /// fold-view field stays the Markdown-view field itself.
  void writeFoldView({
    required List<MarkdownBlockNode> nextMarkdownLayer,
    required HtmlRunIndex nextRunIndex,
  }) {
    if (prevRunIndex.isEmpty && nextRunIndex.isEmpty) {
      _foldUsedPrevMask = null;
      return;
    }
    int nextFoldLength = nextMarkdownLayer.length;
    for (final HtmlFoldRun run in nextRunIndex.runs) {
      if (run.homePath.isEmpty) {
        nextFoldLength +=
            (run.foldEnd - run.foldStart) -
            (run.markdownEnd - run.markdownStart);
      }
    }
    final Int32List nextOrigins = foldTopLevelOrigins(
      nextRunIndex,
      nextFoldLength,
    );
    final Int32List prevOrigins = foldTopLevelOrigins(
      prevRunIndex,
      prevFoldBlocks.length,
    );
    final Int32List prevFoldOf = Int32List(prevBlocks.length)
      ..fillRange(0, prevBlocks.length, -1);
    for (int p = 0; p < prevOrigins.length; p++) {
      final int q = prevOrigins[p];
      if (q >= 0 && q < prevFoldOf.length) {
        prevFoldOf[q] = p;
      }
    }
    final Uint8List used = Uint8List(prevFoldNonFnCount);
    final Uint8List carried = Uint8List(nextFoldLength);
    final Uint8List mdCarried = carriedTopMask;
    _searchCursor = 0;
    for (int k = 0; k < nextFoldLength; k++) {
      final int m = nextOrigins[k];
      if (m < 0 || m >= mdCarried.length || mdCarried[m] == 0) {
        continue;
      }
      final SourceSpan span = nextMarkdownLayer[m].span;
      final int q = findPrevBlockAt(
        span.endOffset <= normStart
            ? span.startOffset
            : span.startOffset - offsetDelta,
        span.length,
      );
      final int p = q < 0 ? -1 : prevFoldOf[q];
      if (p < 0 ||
          p >= used.length ||
          !holdSameBlockIds(prevBlocks[q], prevFoldBlocks[p])) {
        continue;
      }
      carried[k] = 1;
      used[p] = 1;
    }
    final bool nextHasSection =
        nextFoldLength > 0 &&
        nextOrigins[nextFoldLength - 1] >= 0 &&
        nextMarkdownLayer[nextOrigins[nextFoldLength - 1]]
            is FootnoteSectionNode;
    final int nonFn = nextHasSection ? nextFoldLength - 1 : nextFoldLength;
    int uncarried = 0;
    for (int k = 0; k < nonFn; k++) {
      if (carried[k] == 0) {
        uncarried++;
      }
    }
    _foldUsedPrevMask = used;
    _foldCarriedTopMask = carried;
    _foldUncarriedTopCount = uncarried;
  }

  /// Raw top-level blocks of the previous document (Markdown view).
  final List<MarkdownBlockNode> prevBlocks;

  /// Number of leading non-[FootnoteSectionNode] entries in [prevBlocks].
  final int prevNonFnCount;

  /// Top-level blocks of the previous document in the folded view; aliases
  /// [prevBlocks] when no HTML run is present.
  final List<MarkdownBlockNode> prevFoldBlocks;

  /// Number of leading non-[FootnoteSectionNode] entries in [prevFoldBlocks].
  final int prevFoldNonFnCount;

  /// Trailing or run-nested [FootnoteSectionNode] of [prevFoldBlocks], if
  /// present.
  final FootnoteSectionNode? prevFootnoteSection;

  /// Previous footnote definitions indexed by label.
  final Map<String, FootnoteDefinitionNode> prevFootnotesByLabel;

  /// Inclusive UTF-16 start offset of the normalized edit window.
  final int normStart;

  /// Exclusive UTF-16 end offset of the replaced range in old normalized source.
  final int normOldEnd;

  /// Exclusive UTF-16 end offset of the inserted range in new normalized source.
  final int normNewEnd;

  /// UTF-16 offset shift (`normNewEnd - normOldEnd`) for suffix blocks.
  final int offsetDelta;

  /// Whether the previous document stayed within block, token, and expanded-output budgets.
  final bool oldWithinBudgets;

  /// Whether link reference definitions have identical keys, destinations, and titles.
  final bool linkDefsUnchanged;

  /// Whether abbreviation definitions are unchanged.
  final bool abbrsUnchanged;

  /// Whether the set of defined footnote labels is unchanged.
  final bool footnoteKeysUnchanged;

  /// Mask marking which `prevBlocks[0 .. prevNonFnCount)` entries were carried.
  final Uint8List usedPrevMask;

  /// Mask marking which resolved non-footnote `nextBlocks` entries carried IDs.
  Uint8List carriedTopMask = Uint8List(0);

  /// Count of resolved non-footnote `nextBlocks` entries inside the window.
  int uncarriedTopCount = 0;

  Uint8List? _foldUsedPrevMask;
  Uint8List? _foldCarriedTopMask;
  int? _foldUncarriedTopCount;

  /// Whether a run of either document gives the fold a view of its own,
  /// beside the Markdown one ([writeFoldView]).
  bool get hasFoldView => _foldUsedPrevMask != null;

  /// Fold-view counterpart to [usedPrevMask]; aliases [usedPrevMask] when no
  /// HTML run splits the fold view from [prevBlocks].
  Uint8List get foldUsedPrevMask => _foldUsedPrevMask ?? usedPrevMask;
  set foldUsedPrevMask(Uint8List value) => _foldUsedPrevMask = value;

  /// Fold-view counterpart to [carriedTopMask]; aliases [carriedTopMask] when
  /// no HTML run splits the fold view from the Markdown block list.
  Uint8List get foldCarriedTopMask => _foldCarriedTopMask ?? carriedTopMask;
  set foldCarriedTopMask(Uint8List value) => _foldCarriedTopMask = value;

  /// Fold-view counterpart to [uncarriedTopCount]; aliases [uncarriedTopCount]
  /// when no HTML run splits the fold view from the Markdown block list.
  int get foldUncarriedTopCount => _foldUncarriedTopCount ?? uncarriedTopCount;
  set foldUncarriedTopCount(int value) => _foldUncarriedTopCount = value;

  /// Whether a trailing [FootnoteSectionNode] carried [prevFootnoteSection]'s ID.
  bool carriedFootnoteSectionId = false;

  /// Count of resolved [FootnoteDefinitionNode]s that started inside the window.
  int uncarriedFootnoteCount = 0;

  int _searchCursor = 0;
  Map<String, FootnoteDefinitionNode>? _matchedOutsideFootnotes;
  Set<String>? _carriedFootnoteLabels;

  /// The index in [prevBlocks] of the block that starts at
  /// [expectedPrevStart] and is [length] long, or -1. A paragraph an HTML
  /// block left empty starts where the next block does.
  int findPrevBlockAt(int expectedPrevStart, int length) {
    final int found = _findPrevBlockStartingAt(expectedPrevStart);
    if (found < 0 || prevBlocks[found].span.length == length) {
      return found;
    }
    for (final int step in const <int>[-1, 1]) {
      for (int p = found + step; p >= 0 && p < prevNonFnCount; p += step) {
        final SourceSpan span = prevBlocks[p].span;
        if (span.startOffset != expectedPrevStart) {
          break;
        }
        if (span.length == length) {
          return p;
        }
      }
    }
    return -1;
  }

  int _findPrevBlockStartingAt(int expectedPrevStart) {
    final int limit = prevNonFnCount;
    if (limit == 0) {
      return -1;
    }
    final int cursor = _searchCursor;
    if (cursor < limit) {
      final int cursorStart = prevBlocks[cursor].span.startOffset;
      if (cursorStart == expectedPrevStart) {
        return cursor;
      }
      if (cursorStart < expectedPrevStart) {
        int lo = cursor + 1;
        int hi = limit - 1;
        while (lo <= hi) {
          final int mid = (lo + hi) >> 1;
          final int midStart = prevBlocks[mid].span.startOffset;
          if (midStart == expectedPrevStart) {
            return mid;
          }
          if (midStart < expectedPrevStart) {
            lo = mid + 1;
          } else {
            hi = mid - 1;
          }
        }
        return -1;
      }
    }
    int lo = 0;
    int hi = (cursor < limit ? cursor : limit) - 1;
    while (lo <= hi) {
      final int mid = (lo + hi) >> 1;
      final int midStart = prevBlocks[mid].span.startOffset;
      if (midStart == expectedPrevStart) {
        return mid;
      }
      if (midStart < expectedPrevStart) {
        lo = mid + 1;
      } else {
        hi = mid - 1;
      }
    }
    return -1;
  }

  /// The previous definition [rawDef] carries from when both lie outside
  /// the edit and match, or null. A definition GitHub's list nesting
  /// rebuilt ([isListNestingRebuilt]), read only when lists nest as GitHub
  /// draws them ([nestsLists]), resolves fresh.
  FootnoteDefinitionNode? _matchOutside(
    RawFootnoteDef rawDef, {
    required bool nestsLists,
  }) {
    final FootnoteDefinitionNode? prevDef = prevFootnotesByLabel[rawDef.label];
    if (prevDef == null || (nestsLists && isListNestingRebuilt(prevDef))) {
      return null;
    }
    final SourceSpan rawSpan = rawDef.span;
    final SourceSpan prevSpan = prevDef.span;
    final bool outsideMatch;
    if (rawSpan.endOffset <= normStart) {
      outsideMatch =
          prevSpan.startOffset == rawSpan.startOffset &&
          prevSpan.endOffset == rawSpan.endOffset;
    } else if (rawSpan.startOffset >= normNewEnd) {
      final int expectedPrevStart = rawSpan.startOffset - offsetDelta;
      outsideMatch =
          expectedPrevStart >= normOldEnd &&
          prevSpan.startOffset == expectedPrevStart &&
          prevSpan.length == rawSpan.length;
    } else {
      outsideMatch = false;
    }
    if (!outsideMatch) {
      return null;
    }
    final List<MarkdownBlockNode> prevChildren = rawFootnoteDefChildren(
      prevDef,
    );
    if (!_rawListMatchesBlocks(rawDef.children, prevChildren)) {
      return null;
    }
    _matchedOutsideFootnotes ??= <String, FootnoteDefinitionNode>{};
    _matchedOutsideFootnotes![rawDef.label] = prevDef;
    return prevDef;
  }

  FootnoteDefinitionNode? _matchedOutside(String label) =>
      _matchedOutsideFootnotes?[label];

  void _markFootnoteCarried(String label) {
    final Set<String> carried = _carriedFootnoteLabels ??= <String>{};
    carried.add(label);
  }

  /// Returns whether footnote [label] carried its previous `blockId` during Phase 2.
  bool isFootnoteLabelCarried(String label) =>
      _carriedFootnoteLabels?.contains(label) ?? false;

  static int _nonFnCount(List<MarkdownBlockNode> blocks) {
    if (blocks.isNotEmpty && blocks.last is FootnoteSectionNode) {
      return blocks.length - 1;
    }
    return blocks.length;
  }

  static FootnoteSectionNode? _trailingFootnoteSection(
    List<MarkdownBlockNode> blocks,
  ) => footnoteSectionOf(blocks)?.section;

  static Map<String, FootnoteDefinitionNode> _indexFootnotesByLabel(
    List<FootnoteDefinitionNode> footnotes,
  ) {
    if (footnotes.isEmpty) {
      return const <String, FootnoteDefinitionNode>{};
    }
    final Map<String, FootnoteDefinitionNode> out =
        <String, FootnoteDefinitionNode>{};
    for (int i = 0; i < footnotes.length; i++) {
      final FootnoteDefinitionNode d = footnotes[i];
      out[d.label] = d;
    }
    return out;
  }

  static bool _linkDefsContentEqual(
    Map<String, MarkdownLinkDefinition> a,
    Map<String, MarkdownLinkDefinition> b,
  ) {
    if (identical(a, b)) {
      return true;
    }
    if (a.length != b.length) {
      return false;
    }
    for (final MapEntry<String, MarkdownLinkDefinition> entry in a.entries) {
      final MarkdownLinkDefinition? other = b[entry.key];
      if (other == null ||
          entry.value.destination != other.destination ||
          entry.value.title != other.title) {
        return false;
      }
    }
    return true;
  }

  static bool _stringMapEqual(Map<String, String> a, Map<String, String> b) {
    if (identical(a, b)) {
      return true;
    }
    if (a.length != b.length) {
      return false;
    }
    for (final MapEntry<String, String> entry in a.entries) {
      if (b[entry.key] != entry.value) {
        return false;
      }
    }
    return true;
  }

  /// Whether the previous document defined exactly the footnote labels in
  /// [nextRawFootnotes].
  ///
  /// [prevFootnotes] lists every previous definition except one that only an
  /// uncited footnote's body cites, so a citation in an uncited body naming a
  /// label outside the listed ones marks a definition the list leaves out.
  static bool _footnoteKeysEqual(
    List<FootnoteDefinitionNode> prevFootnotes,
    Map<String, RawFootnoteDef> nextRawFootnotes,
  ) {
    if (prevFootnotes.length != nextRawFootnotes.length) {
      return false;
    }
    for (int i = 0; i < prevFootnotes.length; i++) {
      if (!nextRawFootnotes.containsKey(prevFootnotes[i].label)) {
        return false;
      }
    }
    for (int i = 0; i < prevFootnotes.length; i++) {
      final FootnoteDefinitionNode fn = prevFootnotes[i];
      if (fn.index == 0 &&
          _blocksCiteLabelOutside(
            rawFootnoteDefChildren(fn),
            nextRawFootnotes,
          )) {
        return false;
      }
    }
    return true;
  }

  static bool _blocksCiteLabelOutside(
    List<MarkdownBlockNode> blocks,
    Map<String, RawFootnoteDef> labels,
  ) {
    for (int i = 0; i < blocks.length; i++) {
      if (_blockCitesLabelOutside(blocks[i], labels)) {
        return true;
      }
    }
    return false;
  }

  static bool _blockCitesLabelOutside(
    MarkdownBlockNode block,
    Map<String, RawFootnoteDef> labels,
  ) {
    switch (block) {
      case ParagraphNode():
        return _inlinesCiteLabelOutside(block.children, labels);
      case HeadingNode():
        return _inlinesCiteLabelOutside(block.children, labels);
      case TableNode():
        for (final TableCellNode cell in block.headers) {
          if (_inlinesCiteLabelOutside(cell.children, labels)) {
            return true;
          }
        }
        for (final List<TableCellNode> row in block.rows) {
          for (final TableCellNode cell in row) {
            if (_inlinesCiteLabelOutside(cell.children, labels)) {
              return true;
            }
          }
        }
      case DefinitionListNode():
        for (final DefinitionGroup group in block.groups) {
          if (_inlinesCiteLabelOutside(group.term, labels)) {
            return true;
          }
        }
      case DetailsBlockNode():
        if (_inlinesCiteLabelOutside(block.summaryInlines, labels)) {
          return true;
        }
      case FigureBlockNode():
        if (_inlinesCiteLabelOutside(block.captionInlines, labels)) {
          return true;
        }
      case BlockQuoteNode():
      case AlertNode():
      case ListNode():
      case ListItemNode():
      case AlignedBlockNode():
      case FootnoteDefinitionNode():
      case FootnoteSectionNode():
      case HtmlBlockNode():
        break;
      case FrontmatterNode():
      case CodeBlockNode():
      case ThematicBreakNode():
      case MathBlockNode():
        return false;
    }
    if (!holdsChildBlockLists(block)) {
      return false;
    }
    bool found = false;
    forEachChildBlockList(block, (List<MarkdownBlockNode> children) {
      if (!found && _blocksCiteLabelOutside(children, labels)) {
        found = true;
      }
    });
    return found;
  }

  static bool _inlinesCiteLabelOutside(
    List<MarkdownInlineNode> inlines,
    Map<String, RawFootnoteDef> labels,
  ) {
    for (int i = 0; i < inlines.length; i++) {
      final MarkdownInlineNode n = inlines[i];
      final bool cites = switch (n) {
        FootnoteRefNode() => !labels.containsKey(n.label),
        ImageNode() => _inlinesCiteLabelOutside(n.children, labels),
        LinkNode() => _inlinesCiteLabelOutside(n.children, labels),
        EmphasisNode() => _inlinesCiteLabelOutside(n.children, labels),
        StrongNode() => _inlinesCiteLabelOutside(n.children, labels),
        StrikethroughNode() => _inlinesCiteLabelOutside(n.children, labels),
        HighlightNode() => _inlinesCiteLabelOutside(n.children, labels),
        SubscriptNode() => _inlinesCiteLabelOutside(n.children, labels),
        SuperscriptNode() => _inlinesCiteLabelOutside(n.children, labels),
        KbdInlineNode() => _inlinesCiteLabelOutside(n.children, labels),
        AbbrInlineNode() => _inlinesCiteLabelOutside(n.children, labels),
        _ => false,
      };
      if (cites) {
        return true;
      }
    }
    return false;
  }
}

bool _rawListMatchesBlocks(
  List<RawBlock> rawList,
  List<MarkdownBlockNode> prevList,
) {
  if (rawList.length != prevList.length) {
    return false;
  }
  for (int i = 0; i < rawList.length; i++) {
    if (!_rawTreeMatchesBlock(rawList[i], prevList[i])) {
      return false;
    }
  }
  return true;
}

bool _rawItemsMatch(List<RawListItem> rawItems, List<ListItemNode> prevItems) {
  if (rawItems.length != prevItems.length) {
    return false;
  }
  for (int i = 0; i < rawItems.length; i++) {
    final RawListItem r = rawItems[i];
    final ListItemNode p = prevItems[i];
    final bool? rTask = r.taskStateCode < 0 ? null : r.taskStateCode != 0;
    if (rTask != p.taskState ||
        !_rawListMatchesBlocks(r.children, rawListItemChildren(p))) {
      return false;
    }
  }
  return true;
}

bool _rawDefGroupsMatch(
  List<RawDefGroup> rawGroups,
  List<DefinitionGroup> prevGroups,
) {
  if (rawGroups.length != prevGroups.length) {
    return false;
  }
  for (int i = 0; i < rawGroups.length; i++) {
    final List<List<RawBlock>> rDefs = rawGroups[i].definitions;
    final List<List<MarkdownBlockNode>> pDefs = rawDefinitionBodies(
      prevGroups[i],
    );
    if (rDefs.length != pDefs.length) {
      return false;
    }
    for (int j = 0; j < rDefs.length; j++) {
      if (!_rawListMatchesBlocks(rDefs[j], pDefs[j])) {
        return false;
      }
    }
  }
  return true;
}

/// The caption index of the figure [raw] resolves to: each raw child
/// resolves to one block, so the raw count maps through
/// [figureCaptionIndex] unchanged.
int? _rawFigureCaptionIndex(RawFigureBlock raw) {
  final int? index = raw.captionIndex;
  return index == null ? null : figureCaptionIndex(index, raw.children.length);
}

/// The [FigureBlockNode.captionPosition] of the figure [raw] resolves to.
int _rawFigureCaptionPosition(RawFigureBlock raw) {
  final int count = raw.children.length;
  return raw.captionRaw == null ? count : _rawFigureCaptionIndex(raw) ?? count;
}

/// Whether [raw] can resolve to [prev], a block of a resolution before. A
/// paragraph or heading under inherited context is a part its raw block's
/// tags split from it, which no raw block resolves to.
bool _rawTreeMatchesBlock(RawBlock raw, MarkdownBlockNode prev) {
  switch (raw) {
    case RawFrontmatter():
      return prev is FrontmatterNode &&
          raw.node.frontmatter == prev.frontmatter;
    case RawParagraph():
      return prev is ParagraphNode && htmlInheritedContextOf(prev) == null;
    case RawHeading():
      return prev is HeadingNode &&
          htmlInheritedContextOf(prev) == null &&
          raw.level == prev.level &&
          raw.isSetext == prev.isSetext &&
          raw.explicitId == prev.explicitId;
    case RawCodeBlock():
      return prev is CodeBlockNode &&
          raw.isFenced == prev.isFenced &&
          raw.isClosed == prev.isFenceClosed &&
          raw.info == prev.info &&
          raw.language == prev.language;
    case RawThematicBreak():
      return prev is ThematicBreakNode;
    case RawHtmlBlock():
      return prev is HtmlBlockNode && raw.blockType == prev.blockType;
    case RawMathBlock():
      return prev is MathBlockNode &&
          rawMathBlockIsFenced(prev) == raw.isFenced;
    case RawTable():
      return prev is TableNode &&
          raw.alignments.length == prev.alignments.length &&
          raw.rows.length == rawTableRows(prev).length;
    case RawBlockQuote():
      return prev is BlockQuoteNode &&
          _rawListMatchesBlocks(raw.children, rawBlockQuoteChildren(prev));
    case RawAlert():
      return prev is AlertNode &&
          raw.kind == prev.kind &&
          raw.title == prev.title &&
          _rawListMatchesBlocks(raw.children, rawAlertChildren(prev));
    case RawList():
      return prev is ListNode &&
          raw.ordered == prev.ordered &&
          raw.start == prev.start &&
          raw.tight == prev.tight &&
          raw.delimiter == prev.delimiter &&
          _rawItemsMatch(raw.items, rawListItems(prev));
    case RawListItem():
      final bool? rTask = raw.taskStateCode < 0 ? null : raw.taskStateCode != 0;
      return prev is ListItemNode &&
          rTask == prev.taskState &&
          _rawListMatchesBlocks(raw.children, rawListItemChildren(prev));
    case RawDetailsBlock():
      return prev is DetailsBlockNode &&
          raw.initiallyOpen == prev.initiallyOpen &&
          raw.hasSummaryElement == rawDetailsHasSummaryElement(prev) &&
          _rawListMatchesBlocks(raw.children, rawDetailsChildren(prev));
    case RawAlignedBlock():
      return prev is AlignedBlockNode &&
          raw.alignment == prev.alignment &&
          rawAlignedAnchorId(prev) == null &&
          !rawAlignedIsCenterTag(prev) &&
          raw.hasExplicitAlign == rawAlignedHasExplicitAlign(prev) &&
          raw.scope == rawAlignedScope(prev) &&
          raw.direction == rawAlignedDirection(prev) &&
          _rawListMatchesBlocks(raw.children, rawAlignedChildren(prev));
    case RawFigureBlock():
      if (prev is! FigureBlockNode) {
        return false;
      }
      final bool hasRawCap = raw.captionRaw != null;
      final bool hasPrevCap = prev.caption != null;
      return hasRawCap == hasPrevCap &&
          _rawFigureCaptionPosition(raw) == prev.captionPosition &&
          raw.captionDirection == rawFigureCaptionDirection(prev) &&
          _rawListMatchesBlocks(raw.children, rawFigureChildren(prev));
    case RawDefinitionList():
      return prev is DefinitionListNode &&
          _rawDefGroupsMatch(raw.groups, rawDefinitionGroups(prev));
    case RawFootnoteDef():
      return prev is FootnoteDefinitionNode &&
          raw.label == prev.label &&
          _rawListMatchesBlocks(raw.children, rawFootnoteDefChildren(prev));
  }
}

/// Phase 2 resolution output containing finalized immutable AST blocks,
/// ordered footnotes, and document-wide inline budget counters.
final class Phase2Result {
  /// Creates a [Phase2Result].
  const Phase2Result({
    required this.blocks,
    List<MarkdownBlockNode>? markdownLayer,
    this.runIndex = HtmlRunIndex.empty,
    this.holdsRawHtml,
    required this.footnotes,
    this.undefinedFootnoteReferences = const <MarkdownFootnoteReference>[],
    this.totalTokens = 0,
    this.expandedOutputBytes = 0,
    this.budgetTruncated = false,
    this.headingCount = -1,
  }) : _markdownLayer = markdownLayer;

  /// Finalized top-level block AST nodes: under `resolveHtml`, the fold
  /// layer of the document stream.
  final List<MarkdownBlockNode> blocks;

  final List<MarkdownBlockNode>? _markdownLayer;

  /// The Markdown layer [blocks] was folded from: [blocks] itself when no
  /// run was found.
  List<MarkdownBlockNode> get markdownLayer => _markdownLayer ?? blocks;

  /// The runs of the fold, empty when [blocks] is the Markdown layer.
  final HtmlRunIndex runIndex;

  /// Under `resolveHtml`, whether each block of [markdownLayer] holds raw
  /// HTML; `null` otherwise.
  final List<bool>? holdsRawHtml;

  /// Referenced footnotes in first-citation order (followed by any unreferenced
  /// definitions if inspected via `MarkdownDocument.footnotes`).
  final List<FootnoteDefinitionNode> footnotes;

  /// Unmatched `[^label]` footnote references in ascending source order.
  final List<MarkdownFootnoteReference> undefinedFootnoteReferences;

  /// Total inline scanner tokens consumed across resolved blocks and footnotes.
  final int totalTokens;

  /// Total expanded reference-link and abbreviation code units consumed.
  final int expandedOutputBytes;

  /// Whether `maxTokens` or `maxOutputBytes` truncated inline resolution.
  final bool budgetTruncated;

  /// Headings in the finished [blocks] and uncited [footnotes], or `-1` when
  /// an HTML fold run may have changed the count.
  final int headingCount;
}

/// Resolves inline syntax, links, images, emphasis, autolinks, math, footnotes,
/// slugs, and extensions across a Phase 1 block tree.
///
/// [linkDefinitionsOverride], [footnoteDefinitionsOverride] and
/// [abbreviationsOverride] stand for [phase1]'s own definition tables: the
/// blocks resolve against them, and the footnote section holds the bodies
/// of [footnoteDefinitionsOverride]. A body lying outside [phase1]'s source
/// resolves against [footnoteBodySource], the normalized source from the
/// offset [footnoteBodySourceBase] on, which holds every such body.
Phase2Result parseInlines(
  Phase1Result phase1,
  MarkdownOptions options, {
  HeadingSlugGenerator? slugGenerator,
  List<String>? seedHeadingTexts,
  int seedHeadingCount = 0,
  Map<String, MarkdownLinkDefinition>? linkDefinitionsOverride,
  Map<String, RawFootnoteDef>? footnoteDefinitionsOverride,
  Map<String, String>? abbreviationsOverride,
  String? footnoteBodySource,
  int footnoteBodySourceBase = 0,
  FallbackIdCarryOver? idCarryOver,
}) {
  final _InlineResolver resolver = _InlineResolver(
    options: options,
    budgets: options.effectiveBudgets,
    linkDefinitions: linkDefinitionsForLookup(
      linkDefinitionsOverride ?? phase1.linkDefinitions,
    ),
    rawFootnotes: footnoteDefinitionsOverride ?? phase1.footnoteDefinitions,
    abbreviations: abbreviationsOverride ?? phase1.abbreviations,
    idPrefix: phase1.idPrefix,
    normalizedSource: phase1.normalizedSource,
    sourceBaseOffset: phase1.baseOffset,
    seedSlugs: slugGenerator,
    seedHeadingTexts: seedHeadingTexts,
    seedHeadingCount: seedHeadingCount,
    githubControlSite: phase1.githubControlSite,
    mayHoistLists: phase1.mayHoistLists,
  );
  resolver._sc
    ..footnoteBodySource = footnoteBodySource
    ..footnoteBodySourceBase = footnoteBodySourceBase;
  return resolver.resolveDocument(
    phase1.blocks,
    phase1.boundaryRecords,
    phase1.boundaryRecordCount,
    idCarryOver,
  );
}

/// Reusable inline resolver for single-paragraph streaming updates without
/// reallocating resolver/scanner state on every chunk.
final class ReusableParagraphInlineResolver {
  /// Creates a reusable paragraph inline resolver for fixed `options`.
  ReusableParagraphInlineResolver(MarkdownOptions options)
    : _resolver = _InlineResolver(
        options: options,
        budgets: options.effectiveBudgets,
        linkDefinitions: const <String, MarkdownLinkDefinition>{},
        rawFootnotes: const <String, RawFootnoteDef>{},
        abbreviations: const <String, String>{},
        idPrefix: '',
      );

  final _InlineResolver _resolver;

  /// Parses inline children of a single paragraph using cached scratch buffers.
  ///
  /// [sourceMap] maps positions in [input] to normalized-source offsets.
  /// [normalizedSource] is the source from the normalized-source offset
  /// [sourceBaseOffset] on; a [span] of more than one line needs it to hold
  /// all of [span], because an unmatched footnote reference finds its line
  /// by counting the line breaks in that source.
  List<MarkdownInlineNode> parse(
    String input,
    SourceSpan span, {
    required TextSourceMap sourceMap,
    String normalizedSource = '',
    int sourceBaseOffset = 0,
  }) {
    assert(
      span.startLine == span.endLine ||
          (span.startOffset >= sourceBaseOffset &&
              span.endOffset - sourceBaseOffset <= normalizedSource.length),
      'a text of more than one line needs the source that holds it',
    );
    _resolver.resetCounters();
    _resolver._resetUndefinedFootnoteReferences();
    _resolver._sc.normalizedSource = normalizedSource;
    _resolver._sc.sourceBaseOffset = sourceBaseOffset;
    final Int32List? segs = sourceMap.segs;
    return _resolver._parseInlineString(
      input,
      span,
      sourceMap.base,
      segs == null || segs.isEmpty ? null : segs,
    );
  }

  /// Returns the unmatched footnote references of the most recent [parse]
  /// call.
  List<MarkdownFootnoteReference> takeUndefinedFootnoteReferences() =>
      _resolver._finalizeUndefinedFootnoteRefs();
}

/// Integers [ReusableBlockInlineResolver.parseStreaming] records per output
/// block: the inline tokens and expanded bytes used after it, the blocks
/// opened through the raw block it resolved from, the top-level slots it
/// uses, and the index of that raw block.
const int streamBlockRecordStride = 5;

/// Record slot holding the inline tokens used after the block, counted from
/// the document start.
const int streamTokensAfterSlot = 0;

/// Record slot holding the expanded bytes used after the block, counted
/// from the document start.
const int streamBytesAfterSlot = 1;

/// Record slot holding the blocks `MarkdownBudgets.maxBlocks` counts
/// through the raw block the block resolved from, counted from the
/// document start.
const int streamBlocksOpenedSlot = 2;

/// Record slot holding the top-level slots the block uses: the raw block's
/// on the last block it resolved into, and none on the blocks before it.
const int streamTopSlotsSlot = 3;

/// Record slot holding the index of the raw block the block resolved from.
const int streamRawBlockSlot = 4;

/// The definition tables and budget totals a stream's unsettled tail
/// resolves with: the document's link, footnote and abbreviation tables, the
/// citations before the tail, and the inline tokens and expanded bytes used
/// before it.
final class StreamTailDefinitions {
  /// Creates the tables and totals for one resolution of a tail.
  const StreamTailDefinitions({
    required this.links,
    required this.footnotes,
    required this.abbreviations,
    required this.citations,
    required this.tokensBefore,
    required this.bytesBefore,
  });

  /// The link definitions, normalized label to definition.
  final Map<String, MarkdownLinkDefinition> links;

  /// The footnote definitions, key to definition.
  final Map<String, RawFootnoteDef> footnotes;

  /// The abbreviations, key to title.
  final Map<String, String> abbreviations;

  /// The citations of the document before the tail, which the tail's
  /// citations are registered in.
  final FootnoteCitationOrder citations;

  /// The inline tokens used before the tail.
  final int tokensBefore;

  /// The expanded bytes used before the tail.
  final int bytesBefore;
}

/// Reusable document-level inline resolver for streaming active-tail parses,
/// avoiding re-allocating scanner buffers on every non-paragraph chunk.
final class ReusableBlockInlineResolver {
  /// Creates a reusable document-level inline resolver for fixed `options`.
  ReusableBlockInlineResolver(MarkdownOptions options)
    : _resolver = _InlineResolver(
        options: options,
        budgets: options.effectiveBudgets,
        linkDefinitions: const <String, MarkdownLinkDefinition>{},
        rawFootnotes: const <String, RawFootnoteDef>{},
        abbreviations: const <String, String>{},
        idPrefix: '',
      );

  final _InlineResolver _resolver;

  /// Whether [parseStreaming], [parseParagraph] and [resolveTableRow] record
  /// what each unit they resolve read: every link label, footnote candidate
  /// and applied abbreviation, with the value each read returned, into
  /// [lastLogs], and the unit's own use and flags into [lastInlineUse].
  ///
  /// A recording resolution reads every reference label and footnote
  /// candidate whatever the tables hold, so a unit that read a label while
  /// it was undefined names it; the output is the same as without
  /// recording. [parse] does not record.
  bool get recording => _recorder != null;
  set recording(bool on) {
    _recorder = on ? ResolutionRecorder() : null;
    lastLogs = const <List<ResolutionLogEntry>?>[];
    _unitTotalsPending = 0;
    _lastInlineUse = _noInlineUse;
    lastUnitsNoted = false;
  }

  /// The recorder of [recording], or null.
  ResolutionRecorder? _recorder;

  /// Makes [recorder] the scanner's for the call that starts: each entry
  /// point sets the recorder it resolves with, so none has to put one back
  /// when it ends.
  @pragma('vm:prefer-inline')
  void _resolveWith(ResolutionRecorder? recorder) {
    final _InlineScanner? scanner = _resolver._scanner;
    if (scanner != null) {
      scanner._recorder = recorder;
    } else if (recorder != null) {
      _resolver.scanner._recorder = recorder;
    }
  }

  /// Under [recording], the log of each unit the last recording call
  /// resolved, null for a unit that read nothing: one per raw top-level
  /// block of [parseStreaming]'s Phase 1, in order, or the one paragraph or
  /// row of [parseParagraph] or [resolveTableRow]. Empty without
  /// [recording].
  List<List<ResolutionLogEntry>?> lastLogs =
      const <List<ResolutionLogEntry>?>[];

  /// Under [recording], [resolutionUseStride] integers per unit of
  /// [lastLogs]: the inline tokens and expanded bytes the unit used itself,
  /// and its flags ([resolutionDecodedFlag], [resolutionRefusedFlag]).
  /// Empty without [recording].
  Int32List get lastInlineUse {
    final int units = _unitTotalsPending;
    if (units > 0) {
      _unitTotalsPending = 0;
      _takeUnitUse(units);
    }
    return _lastInlineUse;
  }

  Int32List _lastInlineUse = _noInlineUse;

  /// The units of the last [parseStreaming] whose slots in
  /// [_lastInlineUse] still hold the totals after each unit, which the
  /// first read of [lastInlineUse] turns into each unit's own use
  /// ([_takeUnitUse]); `0` once it has.
  int _unitTotalsPending = 0;

  static final Int32List _noInlineUse = Int32List(0);

  /// Under [recording], whether a unit of the last recording call noted a
  /// read or a flag: `false` when every log of [lastLogs] is null and every
  /// unit's flags in [lastInlineUse] are clear.
  bool lastUnitsNoted = false;

  /// Under [recording], [lastLogs] and [lastInlineUse] for the one unit of
  /// a paragraph or row call: its reads since [recorder] began it, and the
  /// use since the totals [tokensStart] and [bytesStart] it started at.
  void _endCallUnit(
    ResolutionRecorder recorder,
    int tokensStart,
    int bytesStart,
  ) {
    lastUnitsNoted = recorder.noted;
    lastLogs = <List<ResolutionLogEntry>?>[recorder.takeEntries()];
    _unitTotalsPending = 0;
    _lastInlineUse = Int32List(resolutionUseStride)
      ..[resolutionTokensSlot] = _resolver._totalTokens - tokensStart
      ..[resolutionBytesSlot] = _resolver._expandedOutputBytes - bytesStart
      ..[resolutionFlagsSlot] = _unitFlags(recorder);
  }

  /// Resolves all inlines across [phase1] reusing internal scratch buffers.
  ///
  /// [linkDefinitionsOverride], [footnoteDefinitionsOverride] and
  /// [abbreviationsOverride] stand for [phase1]'s own definition tables in
  /// this parse, and a body outside [phase1]'s source resolves against
  /// [footnoteBodySource] from [footnoteBodySourceBase] on, as in
  /// [parseInlines]. It records nothing, under [recording] too.
  Phase2Result parse(
    Phase1Result phase1, {
    HeadingSlugGenerator? slugGenerator,
    List<String>? seedHeadingTexts,
    int seedHeadingCount = 0,
    Map<String, MarkdownLinkDefinition>? linkDefinitionsOverride,
    Map<String, RawFootnoteDef>? footnoteDefinitionsOverride,
    Map<String, String>? abbreviationsOverride,
    String? footnoteBodySource,
    int footnoteBodySourceBase = 0,
  }) {
    _resolver.resetForDocument(
      phase1,
      seedSlugs: slugGenerator,
      seedHeadingTexts: seedHeadingTexts,
      seedHeadingCount: seedHeadingCount,
      linkDefinitionsOverride: linkDefinitionsOverride,
      footnoteDefinitionsOverride: footnoteDefinitionsOverride,
      abbreviationsOverride: abbreviationsOverride,
      footnoteBodySource: footnoteBodySource,
      footnoteBodySourceBase: footnoteBodySourceBase,
    );
    _resolveWith(null);
    return _resolver.resolveDocument(
      phase1.blocks,
      phase1.boundaryRecords,
      phase1.boundaryRecordCount,
    );
  }

  /// The inline token count the last [parseStreaming] started at.
  int lastTokensStart = 0;

  /// The expanded-byte count the last [parseStreaming] started at.
  int lastBytesStart = 0;

  /// Scratch buffer backing `TrailingListMeta.itemInlineAfter` views in
  /// [parseStreaming].
  Int32List _itemAfterScratch = Int32List(64);

  /// Streaming: as [parse] for a definition-free recording slice. Fills the
  /// slice's boundary records as a full parse does, writes a record of
  /// [streamBlockRecordStride] integers for each top-level block of the
  /// result into [after] (grown when short and returned), and, when
  /// [trailingListMeta] is provided, attaches per-item token and byte totals
  /// onto that exact trailing [RawList].
  ///
  /// A raw block resolves into one block, or, when a paragraph or heading
  /// splits at a raw block element under `resolveHtml`, into several. Each
  /// record names the raw block its block came from and carries that raw
  /// block's use from [blockUse] (the block parser's two integers per raw
  /// block, `lastBlockUse` of the parse that gave [phase1], which a parse
  /// with `reportBlockUse` fills): the blocks opened through it on every
  /// block it resolved into, and its top-level slots on the last of them
  /// alone, so a prefix of the result that ends at a raw block's last block
  /// sums to what the raw blocks in it used.
  ///
  /// [tokensBefore] and [bytesBefore] are the inline tokens and expanded
  /// bytes the document used before the slice, so `maxTokens` and
  /// `maxOutputBytes` count across the whole document, as in a full parse.
  /// The totals in the result, in [after] and in the boundary records then
  /// count from the document start.
  ///
  /// [linkDefinitionsOverride], [footnoteDefinitionsOverride] and
  /// [abbreviationsOverride] stand for [phase1]'s own definition tables in
  /// this parse, as in [parse]; the result holds no footnote section.
  ///
  /// Under [recording], each raw block is one unit of [lastLogs] and
  /// [lastInlineUse], at its index in [phase1]'s blocks; a trailing list
  /// resolved item by item is one unit. With [unitUse] `false`,
  /// [lastInlineUse] holds each unit's flags alone, its token and byte
  /// slots `0`, and is empty while no unit noted a flag
  /// ([lastUnitsNoted]): for a caller that reads a unit's use from [after]
  /// or not at all.
  ///
  /// With [citations], the citations of the document before the slice, the
  /// slice's footnote citations are numbered among them and registered in
  /// it; the caller takes them out again before it resolves the slice
  /// anew.
  ///
  /// With [idCarryOver] ([FallbackIdCarryOver.inPlace]), each top-level
  /// block that matches a previous block starting and ending where it does
  /// takes that block's id, and the ids of the blocks nested in it that
  /// match, as the blocks before an edit window do in a full parse with a
  /// carry-over.
  (Phase2Result, Int32List) parseStreaming(
    Phase1Result phase1,
    Int32List after, {
    required Int32List blockUse,
    TrailingListMeta? trailingListMeta,
    List<String>? seedHeadingTexts,
    int seedHeadingCount = 0,
    int tokensBefore = 0,
    int bytesBefore = 0,
    Map<String, MarkdownLinkDefinition>? linkDefinitionsOverride,
    Map<String, RawFootnoteDef>? footnoteDefinitionsOverride,
    Map<String, String>? abbreviationsOverride,
    FootnoteCitationOrder? citations,
    FallbackIdCarryOver? idCarryOver,
    bool unitUse = true,
  }) {
    if (trailingListMeta != null) {
      trailingListMeta.itemInlineAfter = null;
    }
    final _InlineResolver r = _resolver;
    r.resetForDocument(
      phase1,
      seedHeadingTexts: seedHeadingTexts,
      seedHeadingCount: seedHeadingCount,
      linkDefinitionsOverride: linkDefinitionsOverride,
      footnoteDefinitionsOverride: footnoteDefinitionsOverride,
      abbreviationsOverride: abbreviationsOverride,
    );
    if (citations != null) {
      r._shareCitationOrder(citations);
    }
    r._totalTokens = tokensBefore;
    r._expandedOutputBytes = bytesBefore;
    lastTokensStart = r._totalTokens;
    lastBytesStart = r._expandedOutputBytes;
    final List<RawBlock> raw = phase1.blocks;
    final int len = raw.length;
    const int stride = streamBlockRecordStride;
    Int32List a = after.length >= len * stride
        ? after
        : Int32List((len + 64) * stride);
    final Int32List? records = phase1.boundaryRecords;
    final int end = phase1.boundaryRecordCount * boundaryRecordStride;
    int slot = 0;
    int nextOffset = records != null && end > 0 ? records[0] : _noRecordOffset;
    final List<MarkdownBlockNode> out = <MarkdownBlockNode>[];
    final ResolutionRecorder? recorder = _recorder;
    _resolveWith(recorder);
    if (recorder != null) {
      _beginRawBlockUnits(recorder, len, unitUse: unitUse);
    }
    final _CarryContext? carry = idCarryOver == null
        ? null
        : r._beginInPlaceCarry(idCarryOver);
    for (int i = 0; i < len; i++) {
      final RawBlock b = raw[i];
      final int from = out.length;
      if (nextOffset < b.span.endOffset) {
        slot = r._fillRecordsBefore(
          records!,
          slot,
          end,
          b.span.endOffset,
          out.length,
        );
        nextOffset = slot < end ? records[slot] : _noRecordOffset;
      }
      if (trailingListMeta != null &&
          i == len - 1 &&
          identical(b, trailingListMeta.list)) {
        final RawList rawList = trailingListMeta.list;
        final List<RawListItem> rawItems = rawList.items;
        final int m = rawItems.length;
        Int32List itemAfter = _itemAfterScratch;
        if (itemAfter.length < 2 * m) {
          itemAfter = _itemAfterScratch = Int32List(2 * m + 64);
        }
        final List<ListItemNode> builtItems = <ListItemNode>[];
        final ListAncestry aroundList = r._sc.activeListAncestry;
        if (r._nestsLists && r.options.resolveHtml) {
          r._sc.activeListAncestry = aroundList.enter(ordered: rawList.ordered);
        }
        for (int j = 0; j < m; j++) {
          final RawListItem ri = rawItems[j];
          builtItems.add(
            createFrozenListItemNode(
              blockId: ri.blockId,
              span: ri.span,
              taskState: ri.taskStateCode < 0 ? null : ri.taskStateCode != 0,
              children: r._resolveBlockListFresh(
                ri.children,
                tightListItems: rawList.tight,
              ),
              direction: HtmlDirection.none,
            ),
          );
          itemAfter[2 * j] = r._totalTokens;
          itemAfter[2 * j + 1] = r._expandedOutputBytes;
        }
        r._sc.activeListAncestry = aroundList;
        trailingListMeta.itemInlineAfter = Int32List.sublistView(
          itemAfter,
          0,
          2 * m,
        );
        out.add(
          createFrozenListNode(
            blockId: rawList.blockId,
            span: rawList.span,
            ordered: rawList.ordered,
            start: rawList.start,
            tight: rawList.tight,
            delimiter: rawList.delimiter,
            items: freezeFreshList(builtItems),
          ),
        );
      } else {
        final MarkdownBlockNode resolved = carry == null
            ? r._resolveBlockFresh(b, topLevel: true)
            : r._resolveInPlace(b, carry);
        final List<MarkdownBlockNode>? split = r._sc.pendingSplitBlocks;
        if (split != null) {
          r._sc.pendingSplitBlocks = null;
          out.addAll(split);
          a = _roomAfterSplit(a, from, out.length, len - i - 1);
        } else {
          out.add(r._finishTopLevel(b, resolved));
        }
      }
      // Until a block splits, the output holds one block for each raw block
      // and [a] has room for all of them; a split grows [a] for the blocks
      // still to come.
      _recordRawBlock(a, from, out.length, i, blockUse);
      if (recorder != null) {
        if (unitUse) {
          // The totals after the unit, which [_takeUnitUse] turns into its
          // own use when [lastInlineUse] is first read.
          final Int32List use = _lastInlineUse;
          final int at = i * resolutionUseStride;
          use[at + resolutionTokensSlot] = r._totalTokens;
          use[at + resolutionBytesSlot] = r._expandedOutputBytes;
        }
        if (recorder.noted) {
          _endNotedUnit(recorder, i, len);
        }
      }
    }
    if (recorder != null && unitUse) {
      _unitTotalsPending = len;
    }
    if (records != null) {
      r._fillRemainingRecords(records, slot, end, out.length);
    }
    final List<MarkdownBlockNode> finalBlocks = len == 0
        ? emptyFrozenBlockList
        : r._applyCustomHeadingSlugs(freezeFreshList(out));
    return (
      Phase2Result(
        blocks: finalBlocks,
        footnotes: const <FootnoteDefinitionNode>[],
        undefinedFootnoteReferences: r._finalizeUndefinedFootnoteRefs(),
        totalTokens: r._totalTokens,
        expandedOutputBytes: r._expandedOutputBytes,
        budgetTruncated: r._budgetTruncated,
        headingCount: r._resolvedHeadingCount,
      ),
      a,
    );
  }

  /// Under [recording], starts the units of [parseStreaming]'s [len] raw
  /// blocks: [lastInlineUse] made for them, or with [unitUse] `false` left
  /// empty until a unit notes a flag ([_endNotedUnit]), [lastLogs] the
  /// shared list of [len] nulls until a unit reads a label, and the first
  /// unit begun.
  ///
  /// A unit that notes no read and no flag, the common case, ends with its
  /// totals written and nothing else, and the recorder holds nothing for the
  /// next unit to forget.
  @pragma('vm:never-inline')
  void _beginRawBlockUnits(
    ResolutionRecorder recorder,
    int len, {
    required bool unitUse,
  }) {
    lastLogs = _nullLogs(len);
    _unitTotalsPending = 0;
    _lastInlineUse = unitUse
        ? Int32List(len * resolutionUseStride)
        : _noInlineUse;
    lastUnitsNoted = false;
    recorder.begin();
  }

  /// An unmodifiable list of [len] nulls, shared by the calls whose units
  /// read nothing.
  static List<List<ResolutionLogEntry>?> _nullLogs(int len) {
    final List<List<List<ResolutionLogEntry>?>> cache = _nullLogsByLength;
    while (cache.length <= len) {
      cache.add(
        List<List<ResolutionLogEntry>?>.unmodifiable(
          List<List<ResolutionLogEntry>?>.filled(cache.length, null),
        ),
      );
    }
    return cache[len];
  }

  static final List<List<List<ResolutionLogEntry>?>> _nullLogsByLength =
      <List<List<ResolutionLogEntry>?>>[];

  /// Ends the unit of raw block [i] of [len], which [recorder] noted a read
  /// or a flag for, and begins the next: takes its log into [lastLogs] and
  /// its flags, as [_unitFlags] gives them, into [lastInlineUse], made for
  /// the [len] units here when the call left it empty.
  @pragma('vm:never-inline')
  void _endNotedUnit(ResolutionRecorder recorder, int i, int len) {
    lastUnitsNoted = true;
    final List<ResolutionLogEntry>? entries = recorder.takeEntries();
    if (entries != null) {
      List<List<ResolutionLogEntry>?> logs = lastLogs;
      if (identical(logs, _nullLogs(logs.length))) {
        logs = lastLogs = List<List<ResolutionLogEntry>?>.filled(
          logs.length,
          null,
        );
      }
      logs[i] = entries;
    }
    if (_lastInlineUse.isEmpty) {
      _lastInlineUse = Int32List(len * resolutionUseStride);
    }
    _lastInlineUse[i * resolutionUseStride + resolutionFlagsSlot] = _unitFlags(
      recorder,
    );
    recorder.begin();
  }

  /// Turns the totals after each of the [len] units [parseStreaming] wrote
  /// into [lastInlineUse] into each unit's own use: the totals after it
  /// less the totals after the unit before it, or the totals the call
  /// started at ([lastTokensStart], [lastBytesStart]) for the first.
  void _takeUnitUse(int len) {
    final Int32List use = _lastInlineUse;
    int tokensBefore = lastTokensStart;
    int bytesBefore = lastBytesStart;
    for (
      int at = 0;
      at < len * resolutionUseStride;
      at += resolutionUseStride
    ) {
      final int tokens = use[at + resolutionTokensSlot];
      final int bytes = use[at + resolutionBytesSlot];
      use[at + resolutionTokensSlot] = tokens - tokensBefore;
      use[at + resolutionBytesSlot] = bytes - bytesBefore;
      tokensBefore = tokens;
      bytesBefore = bytes;
    }
  }

  /// The flags [recorder] noted for the unit it ends, without
  /// [resolutionDecodedFlag] where abbreviations do not apply: the flag
  /// names a unit whose text an abbreviation key that takes effect may
  /// match where its source does not, and without abbreviations no key
  /// takes effect.
  @pragma('vm:prefer-inline')
  int _unitFlags(ResolutionRecorder recorder) => _resolver.options.abbreviations
      ? recorder.flags
      : recorder.flags & ~resolutionDecodedFlag;

  /// Returns [after], or a copy of its first [from] records grown when it
  /// has no room for the [to] blocks of the output after a raw block split
  /// and for the [rawBlocksLeft] raw blocks after it, one block each until
  /// another split.
  @pragma('vm:never-inline')
  static Int32List _roomAfterSplit(
    Int32List after,
    int from,
    int to,
    int rawBlocksLeft,
  ) {
    const int stride = streamBlockRecordStride;
    final int needed = stride * (to + rawBlocksLeft);
    if (after.length >= needed) {
      return after;
    }
    return Int32List(needed + 64 * stride)..setRange(0, stride * from, after);
  }

  /// Writes the records of the blocks `[from, to)` of the output, which raw
  /// block [rawIndex] resolved into, into [after] (see [parseStreaming]).
  @pragma('vm:prefer-inline')
  void _recordRawBlock(
    Int32List after,
    int from,
    int to,
    int rawIndex,
    Int32List blockUse,
  ) {
    const int stride = streamBlockRecordStride;
    final int tokens = _resolver._totalTokens;
    final int bytes = _resolver._expandedOutputBytes;
    final int opened = blockUse[2 * rawIndex];
    final int slots = blockUse[2 * rawIndex + 1];
    for (int k = from; k < to; k++) {
      final int at = stride * k;
      after[at + streamTokensAfterSlot] = tokens;
      after[at + streamBytesAfterSlot] = bytes;
      after[at + streamBlocksOpenedSlot] = opened;
      after[at + streamTopSlotsSlot] = k == to - 1 ? slots : 0;
      after[at + streamRawBlockSlot] = rawIndex;
    }
  }

  /// Whether any unmatched footnote reference was collected since the last
  /// reset.
  bool get hasUndefinedFootnoteReferences =>
      _resolver._sc._undefinedFootnoteRefs?.isNotEmpty ?? false;

  /// Returns any unmatched footnote references collected during the most
  /// recent [parseParagraph] or [resolveTableRow] call(s).
  List<MarkdownFootnoteReference> takeUndefinedFootnoteReferences() =>
      _resolver._finalizeUndefinedFootnoteRefs();

  /// Resolves inline nodes for a single paragraph string reusing internal
  /// scratch buffers.
  ///
  /// [input] is the contiguous source run that starts at the normalized-source
  /// offset [contentStart]: every inline span maps text position `p` to
  /// `contentStart + p`, and an unmatched footnote reference is recorded at
  /// the same offsets. [span] is one line, because streaming extends only a
  /// one-line paragraph in place, so every node and reference is on that
  /// line and no source text is read. Under [recording], the paragraph is
  /// the one unit of [lastLogs] and [lastInlineUse].
  ///
  /// Without [definitions] the paragraph resolves with no definition and
  /// fresh budget totals. With them it resolves as a paragraph that starts
  /// a stream's unsettled tail does: against their tables, its citations
  /// numbered among and registered in their citation order, and its tokens
  /// and expanded bytes counted from their totals.
  ///
  /// With [record] `false` the call records nothing under [recording], for
  /// a caller that keeps no log of it, and leaves [lastLogs] and
  /// [lastInlineUse] empty.
  List<MarkdownInlineNode> parseParagraph(
    String input,
    SourceSpan span, {
    required int contentStart,
    StreamTailDefinitions? definitions,
    bool record = true,
  }) {
    assert(
      span.startLine == span.endLine,
      'a paragraph resolved from its content start is one line',
    );
    assert(contentStart >= 0);
    final _InlineResolver r = _resolver;
    r.resetForParagraph();
    int tokensStart = 0;
    int bytesStart = 0;
    if (definitions != null) {
      r.linkDefinitions = linkDefinitionsForLookup(definitions.links);
      r.rawFootnotes = definitions.footnotes;
      r.abbreviations = definitions.abbreviations;
      r._shareCitationOrder(definitions.citations);
      r._totalTokens = tokensStart = definitions.tokensBefore;
      r._expandedOutputBytes = bytesStart = definitions.bytesBefore;
    }
    final ResolutionRecorder? recorder = record ? _recorder : null;
    _resolveWith(recorder);
    if (recorder != null) {
      return _parseParagraphRecording(
        recorder,
        input,
        span,
        contentStart,
        tokensStart,
        bytesStart,
      );
    }
    if (_recorder != null) {
      _noLastUnits();
    }
    return r._parseInlineString(input, span, contentStart, null);
  }

  /// Leaves [lastLogs] and [lastInlineUse] empty, for a call that records
  /// nothing.
  void _noLastUnits() {
    lastLogs = const <List<ResolutionLogEntry>?>[];
    _unitTotalsPending = 0;
    _lastInlineUse = _noInlineUse;
    lastUnitsNoted = false;
  }

  /// The tokens and expanded bytes the document used once the last
  /// [parseParagraph] or [parseStreaming] resolved.
  int get lastTotalTokens => _resolver._totalTokens;

  /// See [lastTotalTokens].
  int get lastExpandedOutputBytes => _resolver._expandedOutputBytes;

  /// The footnote bodies the last [resolveFootnoteSection] resolved.
  int get lastResolvedBodies => _resolver._footnotes?.resolvedBodies ?? 0;

  /// Resolves the footnote definitions of a stream's whole document after
  /// its main body, as the footnote step of a full parse does: the cited
  /// definitions in [citations]' number order, each body's citations
  /// registered after every main-body citation [citations] holds, then the
  /// definitions no citation reached, in definition order.
  ///
  /// [footnoteDefinitions], [linkDefinitions] and [abbreviations] are the
  /// document's tables, [bodySource] gives the source that holds each body,
  /// [tokensBefore] and [bytesBefore] are the main body's totals, and
  /// [seedHeadingTexts] (the first [seedHeadingCount] of them) are its
  /// heading texts, which the bodies' heading slugs follow. The bodies'
  /// citations are taken out of [citations] again, so it holds the main
  /// body's alone after the call.
  ///
  /// With [bodyCache], each body is resolved with a log of what it read and
  /// kept in the cache, and a body the cache holds is reused instead of
  /// resolved when nothing it shows can have changed
  /// ([FootnoteBodyCache]); the definition nodes and the section are reused
  /// with it when their numbers and reference counts are unchanged.
  FootnoteSectionResult resolveFootnoteSection({
    required Map<String, RawFootnoteDef> footnoteDefinitions,
    required Map<String, MarkdownLinkDefinition> linkDefinitions,
    required Map<String, String> abbreviations,
    required FootnoteCitationOrder citations,
    required FootnoteBodySourceOf bodySource,
    required int tokensBefore,
    required int bytesBefore,
    List<String>? seedHeadingTexts,
    int seedHeadingCount = 0,
    FootnoteBodyCache? bodyCache,
  }) {
    final _InlineResolver r = _resolver;
    _resolveWith(
      bodyCache == null ? null : (_recorder ?? ResolutionRecorder()),
    );
    r._footnoteState.bodyCache = bodyCache;
    try {
      r.resetForParagraph();
      r.linkDefinitions = linkDefinitionsForLookup(linkDefinitions);
      r.rawFootnotes = footnoteDefinitions;
      r.abbreviations = abbreviations;
      r._sc.mayHoistLists = r._nestsLists;
      r._sc.footnoteBodySourceOf = bodySource;
      r._seedHeadingTexts =
          seedHeadingTexts ?? _InlineResolver._emptySeedHeadingTexts;
      r._seedHeadingCount = seedHeadingCount;
      r._resolvedHeadingCount = 0;
      r._sc.detailsCitationFrames.clear();
      r._shareCitationOrder(citations);
      r._totalTokens = tokensBefore;
      r._expandedOutputBytes = bytesBefore;
      final FootnoteStepResult step = r.resolveFootnoteStep(
        emptyFrozenBlockList,
        null,
        null,
      );
      citations.removeFrom(FootnoteCitationOrder.bodyPosition(0));
      final List<MarkdownBlockNode> blocks = r._applyCustomHeadingSlugs(
        step.blocks,
      );
      return (
        section: blocks.isEmpty ? null : blocks.last as FootnoteSectionNode,
        footnotes: identical(blocks, step.blocks)
            ? step.footnotes
            : footnotesOfSectionIn(step.footnotes, blocks),
        undefinedFootnoteReferences: r._finalizeUndefinedFootnoteRefs(),
        totalTokens: r._totalTokens,
        expandedOutputBytes: r._expandedOutputBytes,
        bodyHeadingCount: r._resolvedHeadingCount,
      );
    } finally {
      r._sc.footnoteBodySourceOf = null;
      r._unshareCitationOrder();
      r._footnotes!.bodyCache = null;
    }
  }

  /// [parseParagraph] under [recording], after its reset, from the totals
  /// [tokensStart] and [bytesStart].
  @pragma('vm:never-inline')
  List<MarkdownInlineNode> _parseParagraphRecording(
    ResolutionRecorder recorder,
    String input,
    SourceSpan span,
    int contentStart,
    int tokensStart,
    int bytesStart,
  ) {
    recorder.begin();
    final List<MarkdownInlineNode> nodes = _resolver._parseInlineString(
      input,
      span,
      contentStart,
      null,
    );
    _endCallUnit(recorder, tokensStart, bytesStart);
    return nodes;
  }

  /// Resolves inline nodes for a single table row reusing internal scratch
  /// buffers.
  ///
  /// [line] is the document line the row is on. [cellSources] records the
  /// row alone, as [splitTableRowRecording] records it, in normalized-source
  /// offsets: each cell spans its own source on [line] and maps its text
  /// through where it starts in the source and where each `\|` it unescapes
  /// sits, as the cells of a parsed table do, and an unmatched footnote
  /// reference is recorded at the source its text maps to, on [line].
  /// Under [recording], the row is the one unit of [lastLogs] and
  /// [lastInlineUse], its use counted from the totals the call starts at;
  /// with [record] `false` the call records nothing and leaves them empty.
  List<TableCellNode> resolveTableRow(
    List<String> rawCells,
    List<TableAlignment> alignments, {
    required int line,
    required TableCellSources cellSources,
    bool reset = true,
    bool record = true,
  }) {
    assert(line >= 1, 'a table row is on a document line');
    if (reset) {
      _resolver.resetForParagraph();
    }
    _resolver._tablePipeAt = 0;
    final ResolutionRecorder? recorder = record ? _recorder : null;
    _resolveWith(recorder);
    if (recorder != null) {
      return _resolveTableRowRecording(
        recorder,
        rawCells,
        alignments,
        line,
        cellSources,
      );
    }
    if (_recorder != null) {
      _noLastUnits();
    }
    return _resolver._resolveTableRow(
      rawCells,
      alignments,
      line,
      null,
      cellSources,
      0,
    );
  }

  /// [resolveTableRow] under [recording], after its reset.
  @pragma('vm:never-inline')
  List<TableCellNode> _resolveTableRowRecording(
    ResolutionRecorder recorder,
    List<String> rawCells,
    List<TableAlignment> alignments,
    int line,
    TableCellSources cellSources,
  ) {
    recorder.begin();
    final int tokensStart = _resolver._totalTokens;
    final int bytesStart = _resolver._expandedOutputBytes;
    final List<TableCellNode> cells = _resolver._resolveTableRow(
      rawCells,
      alignments,
      line,
      null,
      cellSources,
      0,
    );
    _endCallUnit(recorder, tokensStart, bytesStart);
    return cells;
  }
}

const int _maxAbbrPatternKeys = 512;

// 128-byte ASCII LUT cached per structural feature-bit combination:
//   0 = plain ASCII byte (never starts an inline construct or post-pass)
//   1 = structural inline delimiter / trigger
//   2 = post-pass candidate (':', '@', '.', '"', '\'', '-')
final List<Uint8List?> _structuralLutCache = List<Uint8List?>.filled(16, null);

Uint8List _getStructuralLut(MarkdownOptions options) {
  final int key =
      ((options.gfmStrikethrough || options.subscript) ? 1 : 0) |
      (options.highlight ? 2 : 0) |
      (options.superscript ? 4 : 0) |
      (options.math ? 8 : 0);
  return _structuralLutCache[key] ??= _buildStructuralLut(options);
}

Uint8List _buildStructuralLut(MarkdownOptions options) {
  final Uint8List lut = Uint8List(128);
  // Post-processing trigger bytes (disjoint from all structural bytes).
  lut[0x3A] = 2; // ':' (emoji or ://)
  lut[0x40] = 2; // '@' (email autolink)
  lut[0x2E] = 2; // '.' (www. or ...)
  lut[0x22] = 2; // '"' (smart quote)
  lut[0x27] = 2; // '\'' (smart quote)
  lut[0x2D] = 2; // '-' (-- / ---)
  // Structural inline bytes.
  lut[0x0A] = 1; // '\n'
  lut[0x5C] = 1; // '\\'
  lut[0x60] = 1; // '`'
  lut[0x26] = 1; // '&'
  lut[0x3C] = 1; // '<'
  lut[0x5B] = 1; // '['
  lut[0x5D] = 1; // ']'
  lut[0x21] = 1; // '!'
  lut[0x2A] = 1; // '*'
  lut[0x5F] = 1; // '_'
  if (options.gfmStrikethrough || options.subscript) {
    lut[0x7E] = 1; // '~'
  }
  if (options.highlight) {
    lut[0x3D] = 1; // '='
  }
  if (options.superscript) {
    lut[0x5E] = 1; // '^'
  }
  if (options.math) {
    lut[0x24] = 1; // '$'
  }
  return lut;
}

final Uint8List _asciiFlankLut = _buildAsciiFlankLut();

Uint8List _buildAsciiFlankLut() {
  final Uint8List lut = Uint8List(128);
  lut[0x20] = 1;
  lut[0x09] = 1;
  lut[0x0A] = 1;
  lut[0x0C] = 1;
  lut[0x0D] = 1;
  for (int cu = 0x21; cu <= 0x2F; cu++) {
    lut[cu] = 2;
  }
  for (int cu = 0x3A; cu <= 0x40; cu++) {
    lut[cu] = 2;
  }
  for (int cu = 0x5B; cu <= 0x60; cu++) {
    lut[cu] = 2;
  }
  for (int cu = 0x7B; cu <= 0x7E; cu++) {
    lut[cu] = 2;
  }
  return lut;
}

bool _isEmojiShortcodeChar(int cu) =>
    (cu >= 0x61 && cu <= 0x7A) ||
    (cu >= 0x30 && cu <= 0x39) ||
    cu == 0x5F ||
    cu == 0x2B ||
    cu == 0x2D;

bool _hasEmojiShortcodeCandidate(String input, int colonPos, int len) {
  if (colonPos + 2 >= len ||
      !_isEmojiShortcodeChar(input.codeUnitAt(colonPos + 1))) {
    return false;
  }
  int j = colonPos + 2;
  while (j < len) {
    final int c = input.codeUnitAt(j);
    if (c == 0x3A) {
      return true;
    }
    if (!_isEmojiShortcodeChar(c)) {
      return false;
    }
    j++;
  }
  return false;
}

/// An offset past every boundary record, marking that none is left to fill.
const int _noRecordOffset = 0x7fffffff;

/// The smart punctuation walk's reading of white space before a quote: the
/// start of a block or a line break.
const int _smartBeforeSpace = -1;

/// The smart punctuation walk's reading of an atom before a quote, an
/// element drawn as one unit, which is not white space.
const int _smartBeforeAtom = -2;

/// What the window-aware fallback knows when it resolves a block outside the
/// edit window against the previous document's matching block.
final class _CarryContext {
  _CarryContext(
    this.over, {
    required this.isPrefixOutside,
    _CarryContext? footnoteBody,
  }) : _footnoteBody = footnoteBody;

  /// The window's carry-over facts.
  final FallbackIdCarryOver over;

  /// Whether the block ends before the edit window, so the footnote numbers
  /// its citations resolve to cannot change.
  final bool isPrefixOutside;

  final _CarryContext? _footnoteBody;

  /// The context for a footnote definition's body. Footnote bodies resolve
  /// after every block, so their citations count as after the window.
  _CarryContext get footnoteBody => _footnoteBody ?? this;
}

/// Source-position context an [_InlineResolver] tracks while resolving a block,
/// read when an unmatched `[^label]` token needs its span or a table cell
/// holding an unescaped pipe its map, and with it [controlFree], read where
/// final text is made, and [mayHoistLists], read where a top-level block is
/// finished.
final class _SpanContext {
  _SpanContext(
    this.normalizedSource,
    this.sourceBaseOffset,
    this.controlFree,
    this.mayHoistLists,
  );

  /// The resolver's `_controlFree`, held here with the document's other
  /// source facts.
  bool controlFree;

  /// The details blocks whose parts are resolving, outermost first, as
  /// triples of source offsets: the block's start, and the start and end of
  /// its summary's source. [_InlineResolver._mainBodyCitationPosition] reads
  /// them.
  final List<int> detailsCitationFrames = <int>[];

  /// Whether lists nest as GitHub draws them and Phase 1 marked a top-level
  /// block or footnote definition of the document [rawBlockMayHoistLists]
  /// ([Phase1Result.mayHoistLists]); while false, no block's mark is read.
  bool mayHoistLists;

  /// List ancestry active while resolving a footnote definition's body
  /// (starts at [ListAncestry.footnote] and advances through nested Markdown
  /// lists), or `null` outside a footnote definition.
  ListAncestry? footnoteListAncestry;

  String normalizedSource;
  int sourceBaseOffset;

  /// The normalized source, from the offset [footnoteBodySourceBase] on,
  /// holding each footnote body the resolver reads that lies outside the
  /// source of the blocks it resolves, or null when every body lies there.
  String? footnoteBodySource;
  int footnoteBodySourceBase = 0;

  /// The source holding a footnote body that lies outside the source of the
  /// blocks, when no single [footnoteBodySource] holds every such body: the
  /// normalized source from the returned `base` offset on, holding the span
  /// it is given.
  FootnoteBodySourceOf? footnoteBodySourceOf;

  List<MarkdownFootnoteReference>? _undefinedFootnoteRefs;

  /// The source the line cursor walks: [_undefCursorOffset], an offset into
  /// [normalizedSource], is on document line [_undefCursorLine] while this
  /// is [normalizedSource] itself. Null until the first lookup that sets the
  /// cursor, which is read only while this is [normalizedSource].
  String? _undefCachedSource;
  int _undefCursorLine = 1;
  int _undefCursorOffset = 0;

  /// The builder [_InlineResolver._resolveTableCell] forms the map of a
  /// table cell holding an unescaped pipe with.
  TextSourceMapBuilder? tableCellMapBuilder;

  /// Whether any resolved HTML block in this parse produced a heading group
  /// whose slug base differs from [HeadingNode.text].
  bool hasCustomHeadingSlugs = false;

  /// Set by [_InlineResolver._resolveHeading] while it resolves the inlines
  /// of a heading GitHub slugs ([MarkdownSlugStyle.github]): the post passes
  /// then keep the inlines they start from in [headingSlugSource].
  bool keepHeadingSlugSource = false;

  /// The heading's inlines as the emoji and smart punctuation passes found
  /// them, before they rewrite text GitHub's slug reads as written (an emoji
  /// shortcode, a `--` or a straight quote); `null` when neither pass ran.
  List<MarkdownInlineNode>? headingSlugSource;

  /// Open-block container HTML tag ID for the inline parse currently in flight
  /// (paragraph by default, or `h1`..`h6` for a heading).
  int openBlockTagId = htmlParagraphTagId;

  /// Whether the inline parse currently in flight should retain its open-block
  /// [HtmlTree] for attachment to the enclosing block node.
  bool captureOpenBlockTree = false;

  /// The open-block [HtmlTree] produced by the most recent inline parse when
  /// [captureOpenBlockTree] was enabled and raw HTML was resolved.
  HtmlTree? lastOpenBlockTree;

  /// Whether direct child paragraphs of the enclosing list item are tight
  /// (parsed under `<li>` rather than `<p>` under `options.resolveHtml`).
  bool inTightListItem = false;

  /// Enclosing list ancestry tracked across nested lists for GitHub list
  /// nesting inside split open blocks and GFM table cells.
  ListAncestry activeListAncestry = ListAncestry.none;

  /// Whether an inline raw tag was paired since the top-level loop last
  /// cleared it: with the block parser's bit, whether the top-level block
  /// being resolved holds raw HTML.
  bool sawRawInlineHtml = false;

  /// Split block sequence produced when an open paragraph or heading splits
  /// into multiple blocks under `options.resolveHtml`; consumed immediately by
  /// the enclosing block-list resolution loop.
  List<MarkdownBlockNode>? pendingSplitBlocks;

  /// Whether a cell of the GFM table being resolved holds blocks.
  bool tableHasBlockCells = false;

  /// Whether a budget stopped the conversion of a cell of the GFM table
  /// being resolved before the cell kept a block, so that the table carries
  /// the rest.
  bool tableRestOmitted = false;

  /// The trees of the cells holding raw HTML in the GFM table being
  /// resolved, created at the first such cell.
  GfmTableCellTrees? tableCellTrees;

  /// Block ID of the GFM table being resolved, the prefix of the block IDs
  /// in its block cells.
  String? activeTableBlockId;

  /// Rows of the GFM table being resolved, the header row included.
  int activeTableRowCount = 0;

  /// Columns of the GFM table being resolved.
  int activeTableColumnCount = 0;

  /// Row of the GFM table cell being resolved, 0 for the header row.
  int activeTableRowIndex = 0;

  /// Column of the GFM table cell being resolved.
  int activeTableColIndex = 0;

  /// Whether the block whose inlines resolve stands at the top level of the
  /// document, where an image a tag leaves beside it has a paragraph of its
  /// own.
  bool openBlockAtTopLevel = false;

  /// Starts capturing the open-block [HtmlTree] of the block whose inlines
  /// resolve next, whose element is [tagId] and which stands at the top
  /// level of the document when [topLevel], and returns [tagId]. Called
  /// under `resolveHtml` alone; [takeOpenBlockCapture] ends the capture.
  @pragma('vm:prefer-inline')
  int beginOpenBlockCapture(int tagId, {bool topLevel = false}) {
    _countHtmlResolutionStateWrite();
    openBlockTagId = tagId;
    openBlockAtTopLevel = topLevel;
    captureOpenBlockTree = true;
    lastOpenBlockTree = null;
    return tagId;
  }

  /// Ends the capture [beginOpenBlockCapture] started: restores the fields
  /// it set to their values between blocks and returns the captured tree.
  @pragma('vm:prefer-inline')
  HtmlTree? takeOpenBlockCapture() {
    final HtmlTree? tree = lastOpenBlockTree;
    lastOpenBlockTree = null;
    openBlockTagId = htmlParagraphTagId;
    openBlockAtTopLevel = false;
    captureOpenBlockTree = false;
    return tree;
  }

  /// Restores [openBlockTagId], [openBlockAtTopLevel],
  /// [captureOpenBlockTree] and [lastOpenBlockTree] to their values between
  /// blocks.
  ///
  /// Only [beginOpenBlockCapture] sets them, under `resolveHtml`, and the
  /// HTML pairing that reads them runs under `resolveHtml` alone, so a
  /// resolver clears them at a reset only under `resolveHtml`.
  @pragma('vm:prefer-inline')
  void clearOpenBlockCapture() {
    _countHtmlResolutionStateWrite();
    openBlockTagId = htmlParagraphTagId;
    openBlockAtTopLevel = false;
    captureOpenBlockTree = false;
    lastOpenBlockTree = null;
  }

  /// Restores every field the HTML resolution of a block reads to its value
  /// outside any block: the open-block capture ([clearOpenBlockCapture]),
  /// the list context, the split blocks and the GFM table context.
  ///
  /// Only the HTML resolution reads these fields, and it runs under
  /// `resolveHtml` alone, so a resolver clears them at a reset only under
  /// `resolveHtml`.
  @pragma('vm:prefer-inline')
  void clearHtmlResolution() {
    clearOpenBlockCapture();
    inTightListItem = false;
    activeListAncestry = ListAncestry.none;
    pendingSplitBlocks = null;
    tableHasBlockCells = false;
    tableRestOmitted = false;
    tableCellTrees = null;
    activeTableBlockId = null;
  }
}

/// Gives the normalized source holding a footnote body's span: the source
/// from the offset `base` on.
typedef FootnoteBodySourceOf =
    ({String source, int base}) Function(SourceSpan bodySpan);

/// What [ReusableBlockInlineResolver.resolveFootnoteSection] gives: the
/// footnote section, or null when no definition is cited; every footnote
/// definition, cited ones first, for `MarkdownDocument.footnotes`; the
/// undefined footnote references the bodies hold, in source order; the
/// inline tokens and expanded bytes the document used once its bodies
/// resolved; and the headings the bodies hold.
typedef FootnoteSectionResult = ({
  FootnoteSectionNode? section,
  List<FootnoteDefinitionNode> footnotes,
  List<MarkdownFootnoteReference> undefinedFootnoteReferences,
  int totalTokens,
  int expandedOutputBytes,
  int bodyHeadingCount,
});

/// What [_InlineResolver.resolveFootnoteStep] gives: the top-level blocks
/// with the footnote section appended when any definition is cited, and
/// every footnote definition for `MarkdownDocument.footnotes`.
typedef FootnoteStepResult = ({
  List<MarkdownBlockNode> blocks,
  List<FootnoteDefinitionNode> footnotes,
});

/// The footnote bodies a stream's footnote step resolved, by label, for
/// the next step ([ReusableBlockInlineResolver.resolveFootnoteSection]).
///
/// A body's output is a function of its text, the options, the totals it
/// starts from, the heading texts before it and the values its reads of the
/// definition tables returned, its citations' numbers and occurrences among
/// them. The next step reuses a body, instead of resolving it, when
///
/// - its definition is the same object, or spans the same source holding
///   the same text;
/// - each read in its log returns the value it returned, no abbreviation
///   key that took effect since appears in its text, and its citations,
///   registered again in this walk, take the numbers and occurrences they
///   took;
/// - it refused no expansion and stopped on no token budget, and the totals
///   it starts from plus its own use stay within both limits, so every
///   budget check it passed passes again; and
/// - it holds no heading, whose slug would follow the headings before it.
///
/// The definition node around a reused body, and the section around reused
/// definitions, are reused too when the number and reference count they
/// show are unchanged. Bodies the step does not reach are dropped.
final class FootnoteBodyCache {
  /// The bodies of the last step, by label.
  Map<String, _CachedFootnoteBody> _bodies = <String, _CachedFootnoteBody>{};

  /// The bodies of the step running, by label.
  Map<String, _CachedFootnoteBody> _next = <String, _CachedFootnoteBody>{};

  /// The section of the last step, or null when it cited no definition.
  FootnoteSectionNode? _section;

  /// The abbreviation map [_gainedKeysOf] last compared with in the step
  /// running, and the keys it lacks.
  Map<String, String>? _gainedFrom;
  List<String> _gainedKeys = const <String>[];

  /// The keys of [abbreviations] that [from] lacks, kept for the next call
  /// with the same [from] in the step running.
  List<String> _gainedKeysOf(
    Map<String, String> from,
    Map<String, String> abbreviations,
  ) {
    if (identical(_gainedFrom, from)) {
      return _gainedKeys;
    }
    final List<String> gained = <String>[
      for (final String key in abbreviations.keys)
        if (!from.containsKey(key)) key,
    ];
    _gainedFrom = from;
    _gainedKeys = gained;
    return gained;
  }

  /// Whether the cache holds no body and no section.
  bool get isEmpty => _bodies.isEmpty && _next.isEmpty && _section == null;

  /// Forgets every body and the section.
  void clear() {
    if (isEmpty) {
      return;
    }
    _bodies = <String, _CachedFootnoteBody>{};
    _next = <String, _CachedFootnoteBody>{};
    _section = null;
  }
}

/// A footnote body the footnote step resolved, with what its reuse is
/// judged by ([FootnoteBodyCache]).
final class _CachedFootnoteBody {
  _CachedFootnoteBody({
    required this.raw,
    required this.text,
    required this.cited,
    required this.children,
    required this.log,
    required this.tokens,
    required this.bytes,
    required this.reusable,
    required this.abbreviations,
    required this.undefinedReferences,
  });

  /// The definition the body was resolved from, and its source text.
  final RawFootnoteDef raw;
  final String text;

  /// Whether the body was resolved as a cited definition's, which the list
  /// ancestry of its blocks follows.
  final bool cited;

  /// The resolved body.
  final List<MarkdownBlockNode> children;

  /// The reads the body made, or null when it read nothing.
  final List<ResolutionLogEntry>? log;

  /// The inline tokens and expanded bytes the body used itself.
  final int tokens;
  final int bytes;

  /// Whether the body refused nothing and holds no heading.
  final bool reusable;

  /// The abbreviations the body was resolved with.
  final Map<String, String> abbreviations;

  /// The undefined footnote references the body holds.
  final List<MarkdownFootnoteReference> undefinedReferences;

  /// The definition node last built around [children].
  FootnoteDefinitionNode? node;
}

/// The footnote state of an [_InlineResolver]: the citation order its
/// citations register in, the walk position of a footnote body's next
/// citation, and the footnote step's body cache and count of resolved
/// bodies. Only a document that cites a footnote or holds a footnote
/// definition reads it, so the resolver holds it on this object, made when
/// first read, and stays within the instance size the VM allocates inline.
final class _FootnoteState {
  /// The citation order citations register in: the resolver's own, made at
  /// the first citation and kept, cleared, for each document after; or, from
  /// [share] until [unshare], a caller's.
  FootnoteCitationOrder? order;

  /// The resolver's own citation order while [order] is a caller's.
  FootnoteCitationOrder? _own;

  /// Whether [order] is a caller's citation order.
  bool _shares = false;

  /// The walk ordinal the next citation inside a footnote body takes
  /// ([FootnoteCitationOrder.bodyPosition]) while
  /// [_InlineResolver.resolveFootnoteStep] resolves the bodies, or `-1`
  /// while the main body resolves, where a citation's position is its source
  /// offset as [_InlineResolver._mainBodyCitationPosition] places it.
  int bodyCitationOrdinal = -1;

  /// The position of the last citation registered in this resolution, which
  /// a debug assertion holds ascending.
  int lastCitationPosition = -1;

  /// The footnote bodies the last [_InlineResolver.resolveFootnoteStep]
  /// resolved.
  int resolvedBodies = 0;

  /// The body cache of the footnote step running, or null
  /// ([ReusableBlockInlineResolver.resolveFootnoteSection]).
  FootnoteBodyCache? bodyCache;

  /// [order], made when it is null.
  FootnoteCitationOrder get registering => order ??= FootnoteCitationOrder();

  /// Registers the citations that follow in [caller], which holds the
  /// citations before them, until [unshare].
  void share(FootnoteCitationOrder caller) {
    if (!_shares) {
      _own = order;
      _shares = true;
    }
    order = caller;
    lastCitationPosition = -1;
  }

  /// Takes back the resolver's own citation order from a caller's.
  @pragma('vm:prefer-inline')
  void unshare() {
    if (_shares) {
      order = _own;
      _own = null;
      _shares = false;
    }
  }

  /// Takes back the resolver's own citation order and clears it, and the
  /// walk positions, for a new document.
  void reset() {
    unshare();
    order?.clear();
    bodyCitationOrdinal = -1;
    lastCitationPosition = -1;
  }
}

final class _InlineResolver {
  _InlineResolver({
    required this.options,
    required this.budgets,
    required this.linkDefinitions,
    required this.rawFootnotes,
    required Map<String, String> abbreviations,
    required this.idPrefix,
    String normalizedSource = '',
    int sourceBaseOffset = 0,
    HeadingSlugGenerator? seedSlugs,
    List<String>? seedHeadingTexts,
    int seedHeadingCount = 0,
    int githubControlSite = 0,
    bool mayHoistLists = false,
  }) : _sc = _SpanContext(
         normalizedSource,
         sourceBaseOffset,
         githubControlSite < 0,
         mayHoistLists && options.listNesting == MarkdownListNesting.github,
       ),
       _abbreviations = abbreviations,
       _seedSlugs = seedSlugs,
       _seedHeadingTexts = seedHeadingTexts ?? _emptySeedHeadingTexts,
       _seedHeadingCount = seedHeadingCount,
       structuralLut = _getStructuralLut(options);

  static final List<String> _emptySeedHeadingTexts = <String>[];

  final MarkdownOptions options;
  final MarkdownBudgets budgets;
  bool get _normalizeFootnoteLabels =>
      options.footnoteLabelMatching == MarkdownFootnoteLabelMatching.normalized;

  /// Whether `$` runs (and, under [MarkdownMathSyntax.both], closable `\(`)
  /// are paired by the walk after the scan.
  bool get _mathWalk => options.math && options.mathSyntax.readsGithubForms;

  /// Whether a single-tilde or caret span holding whitespace is not a script
  /// ([MarkdownScriptRule.tight]); each delimiter reads it only when its own
  /// extension is on.
  bool get _tightScripts => options.scriptRule == MarkdownScriptRule.tight;

  /// Whether single-tilde spans holding whitespace are not subscript.
  bool get _tightSubscript => options.subscript && _tightScripts;

  /// Whether [_tightSubscript] applies with GFM strikethrough off, where a
  /// tilde span that is not subscript stays literal.
  bool get _tightSubscriptNoStrike =>
      _tightSubscript && !options.gfmStrikethrough;
  Map<String, MarkdownLinkDefinition> linkDefinitions;
  Map<String, RawFootnoteDef> rawFootnotes;

  /// The document's abbreviation definitions. Setting them tells the
  /// scanner whether it records decoded runs
  /// ([_InlineScanner._readRunRecording]).
  Map<String, String> get abbreviations => _abbreviations;
  set abbreviations(Map<String, String> value) {
    _abbreviations = value;
    _scanner?._readRunRecording();
  }

  Map<String, String> _abbreviations;
  String idPrefix;
  final Uint8List structuralLut;
  _InlineScanner? _scanner;
  List<int>? _scratchBtSpans;

  /// Source-position context read when an unmatched `[^label]` token needs
  /// its span or a table cell holding an unescaped pipe its map, and the
  /// document's [_controlFree]. One object keeps this resolver within the
  /// instance size the VM allocates inline.
  final _SpanContext _sc;

  HeadingSlugGenerator? _seedSlugs;
  List<String> _seedHeadingTexts;
  int _seedHeadingCount;
  HeadingSlugBatch? _slugBatch;

  /// The footnote state ([_FootnoteState]), made when a document first cites
  /// a footnote, reaches the footnote step or takes a caller's citation
  /// order, and kept, cleared, for each document after.
  _FootnoteState? _footnotes;

  /// [_footnotes], made when it is null.
  _FootnoteState get _footnoteState => _footnotes ??= _FootnoteState();

  /// Registers this resolution's citations in [order], which holds the
  /// citations before them, until the next reset.
  void _shareCitationOrder(FootnoteCitationOrder order) =>
      _footnoteState.share(order);

  /// Takes back this resolver's own citation order from a caller's.
  @pragma('vm:prefer-inline')
  void _unshareCitationOrder() => _footnotes?.unshare();

  int _synthCounter = 0;
  int _totalTokens = 0;
  int _expandedOutputBytes = 0;
  bool _budgetTruncated = false;
  bool _leafSawOpenBracket = false;
  bool _leafResolvedFootnoteRef = false;
  bool _blockCreatedHeading = false;
  bool _headingsStable = true;
  bool _carryKept = true;

  /// Headings resolved for the current document; [_resolveHeading] is the
  /// only place Phase 2 creates one.
  int _resolvedHeadingCount = 0;
  RegExp? _cachedAbbrPattern;

  /// Resets the per-document totals and, under `resolveHtml`, the open-block
  /// capture (see [_SpanContext.clearOpenBlockCapture]). The carry flags are
  /// reset where a carried resolution starts, in [resolveDocument], since
  /// only carried resolution reads them; [_blockCreatedHeading] is cleared by
  /// its one reader just before each block it checks.
  void resetCounters() {
    _resetTotals();
    if (options.resolveHtml) {
      _sc.clearOpenBlockCapture();
    }
  }

  /// Resets the per-document totals alone.
  @pragma('vm:prefer-inline')
  void _resetTotals() {
    _synthCounter = 0;
    _totalTokens = 0;
    _expandedOutputBytes = 0;
    _budgetTruncated = false;
  }

  /// Forgets the references collected so far and the line-lookup cursor.
  ///
  /// The paragraph and table-row entry points set and clear the rest of the
  /// context themselves, so a reset between their calls needs only this.
  void _resetUndefinedFootnoteReferences() {
    _sc._undefinedFootnoteRefs?.clear();
    _sc._undefCachedSource = null;
  }

  void _resetUndefinedFootnoteContext() {
    _sc._undefinedFootnoteRefs?.clear();
    _sc._undefCachedSource = null;
  }

  /// Prepares this resolver for [phase1]'s blocks, resolving them against
  /// the definition tables given as overrides, and [phase1]'s own tables
  /// for the others; a footnote body outside [phase1]'s source resolves
  /// against [footnoteBodySource] from [footnoteBodySourceBase] on.
  void resetForDocument(
    Phase1Result phase1, {
    HeadingSlugGenerator? seedSlugs,
    List<String>? seedHeadingTexts,
    int seedHeadingCount = 0,
    Map<String, MarkdownLinkDefinition>? linkDefinitionsOverride,
    Map<String, RawFootnoteDef>? footnoteDefinitionsOverride,
    Map<String, String>? abbreviationsOverride,
    String? footnoteBodySource,
    int footnoteBodySourceBase = 0,
  }) {
    linkDefinitions = linkDefinitionsForLookup(
      linkDefinitionsOverride ?? phase1.linkDefinitions,
    );
    rawFootnotes = footnoteDefinitionsOverride ?? phase1.footnoteDefinitions;
    abbreviations = abbreviationsOverride ?? phase1.abbreviations;
    idPrefix = phase1.idPrefix;
    _sc.controlFree = phase1.githubControlSite < 0;
    _sc.mayHoistLists =
        phase1.mayHoistLists &&
        options.listNesting == MarkdownListNesting.github;
    _sc.footnoteListAncestry = null;
    _sc.normalizedSource = phase1.normalizedSource;
    _sc.sourceBaseOffset = phase1.baseOffset;
    _sc.footnoteBodySource = footnoteBodySource;
    _sc.footnoteBodySourceBase = footnoteBodySourceBase;
    _sc.footnoteBodySourceOf = null;
    _seedSlugs = seedSlugs;
    _seedHeadingTexts = seedHeadingTexts ?? _emptySeedHeadingTexts;
    _seedHeadingCount = seedHeadingCount;
    _slugBatch = null;
    _footnotes?.reset();
    _sc.detailsCitationFrames.clear();
    _cachedAbbrPattern = null;
    _resolvedHeadingCount = 0;
    _sc.hasCustomHeadingSlugs = false;
    if (options.resolveHtml) {
      _sc.clearHtmlResolution();
    }
    _resetUndefinedFootnoteContext();
    _resetTotals();
  }

  void resetForParagraph() {
    _unshareCitationOrder();
    linkDefinitions = const <String, MarkdownLinkDefinition>{};
    rawFootnotes = const <String, RawFootnoteDef>{};
    abbreviations = const <String, String>{};
    idPrefix = '';
    _sc.controlFree = false;
    _sc.mayHoistLists = false;
    _sc.footnoteListAncestry = null;
    _sc.normalizedSource = '';
    _sc.sourceBaseOffset = 0;
    _sc.footnoteBodySource = null;
    _sc.footnoteBodySourceBase = 0;
    _sc.footnoteBodySourceOf = null;
    _seedSlugs = null;
    _seedHeadingTexts = _emptySeedHeadingTexts;
    _seedHeadingCount = 0;
    _slugBatch = null;
    _cachedAbbrPattern = null;
    _sc.hasCustomHeadingSlugs = false;
    if (options.resolveHtml) {
      _sc.clearHtmlResolution();
    }
    _resetUndefinedFootnoteReferences();
    _resetTotals();
  }

  _InlineScanner get scanner => _scanner ??= _InlineScanner(resolver: this);

  /// [text] as the final text of a leaf: under `resolveHtml`, each control
  /// character as [replaceGithubControlCharacters] writes it, unless
  /// [_controlFree] says the document holds none; otherwise [text] itself.
  @pragma('vm:prefer-inline')
  String _finalText(String text) =>
      options.resolveHtml && !_controlFree ? _replaceControls(text) : text;

  /// [text] with the control replacement. Kept out of line, so each inlined
  /// [_finalText] makes its two tests in place and calls out only for a
  /// document that holds a control site.
  @pragma('vm:never-inline')
  String _replaceControls(String text) {
    final String replaced = replaceGithubControlCharacters(text);
    if (!identical(replaced, text)) {
      _noteFlag(resolutionDecodedFlag);
    }
    return replaced;
  }

  /// Whether the document being resolved has no control site
  /// ([Phase1Result.githubControlSite] is -1), which leaves no final text
  /// anything for the control replacement to change.
  @pragma('vm:prefer-inline')
  bool get _controlFree => _sc.controlFree;

  /// Whether lists nest as GitHub draws them ([MarkdownListNesting.github]),
  /// the only options under which a block can be [isListNestingRebuilt]: a
  /// carried document has the options of the one it carries from.
  bool get _nestsLists => options.listNesting == MarkdownListNesting.github;

  RegExp? get abbrPattern {
    if (_cachedAbbrPattern != null) {
      return _cachedAbbrPattern;
    }
    if (abbreviations.isEmpty) {
      return null;
    }
    final List<String> keys =
        abbreviations.keys.take(_maxAbbrPatternKeys).toList()
          ..sort((String a, String b) => b.length.compareTo(a.length));
    if (keys.isEmpty) {
      return null;
    }
    _cachedAbbrPattern = RegExp(
      '(?<!\\w)(${keys.map(RegExp.escape).join('|')})(?!\\w)',
    );
    return _cachedAbbrPattern;
  }

  /// Notes [flag] on the unit a recording resolution is resolving; nothing
  /// without recording.
  @pragma('vm:prefer-inline')
  void _noteFlag(int flag) {
    final ResolutionRecorder? recorder = _scanner?._recorder;
    if (recorder != null) {
      recorder.flags |= flag;
    }
  }

  bool tryConsumeExpandedBytes(int bytes) {
    if (bytes <= 0) {
      return true;
    }
    if (_expandedOutputBytes + bytes > budgets.maxOutputBytes) {
      _budgetTruncated = true;
      _noteFlag(resolutionRefusedFlag);
      return false;
    }
    _expandedOutputBytes += bytes;
    return true;
  }

  /// Under `resolveHtml`, the "holds raw HTML" bit of each top-level block
  /// of the Markdown layer resolved so far, in order: an HTML block at any
  /// depth, or an inline raw tag paired inside it. `null` otherwise.
  List<bool>? _topRawHtml;

  /// Records the bit of the top-level block [raw] for the blocks of the
  /// Markdown layer it resolved to, up to [length] blocks in all.
  @pragma('vm:prefer-inline')
  void _noteTopRawHtml(RawBlock raw, int length) {
    final List<bool>? bits = _topRawHtml;
    if (bits == null) {
      return;
    }
    final bool holds = _sc.sawRawInlineHtml || rawBlockHoldsHtmlBlock(raw);
    _sc.sawRawInlineHtml = false;
    while (bits.length < length) {
      bits.add(holds);
    }
  }

  /// Resolves [rawBlocks] and the footnotes, filling the token and
  /// expanded-byte slots of the first [recordCount] boundary [records] with
  /// the totals before each record's block. With [idCarryOver], the
  /// top-level blocks and footnote definitions outside its window take their
  /// previous ids as they are made.
  Phase2Result resolveDocument(
    List<RawBlock> rawBlocks,
    Int32List? records,
    int recordCount, [
    FallbackIdCarryOver? idCarryOver,
  ]) {
    final FallbackIdCarryOver? carry = idCarryOver;
    final List<MarkdownBlockNode> resolvedBlocks;
    _CarryContext? suffixCarry;
    if (options.resolveHtml) {
      _topRawHtml = <bool>[];
      _sc.sawRawInlineHtml = false;
    }
    if (carry == null) {
      resolvedBlocks = records == null
          ? _resolveTopLevelBlocksFresh(rawBlocks)
          : _resolveTopLevelBlocks(rawBlocks, records, recordCount);
    } else {
      _leafSawOpenBracket = false;
      _leafResolvedFootnoteRef = false;
      _headingsStable = true;
      _carryKept = true;
      suffixCarry = _CarryContext(carry, isPrefixOutside: false);
      resolvedBlocks = _resolveTopLevelBlocksWithCarry(
        rawBlocks,
        carry,
        suffixCarry,
        records,
        recordCount,
      );
    }
    if (rawFootnotes.isEmpty) {
      return _finishDocument(
        resolvedBlocks,
        const <FootnoteDefinitionNode>[],
        carry,
      );
    }

    final FootnoteStepResult step = resolveFootnoteStep(
      resolvedBlocks,
      carry,
      suffixCarry,
    );
    return _finishDocument(step.blocks, step.footnotes, carry);
  }

  /// The result of a resolution whose Markdown layer, its resolved
  /// top-level blocks with the footnote section last, is [markdownLayer]:
  /// under `resolveHtml` its blocks are the fold layer [_foldDocument]
  /// folds it into; otherwise they are the Markdown layer itself, and no
  /// fold runs.
  Phase2Result _finishDocument(
    List<MarkdownBlockNode> markdownLayer,
    List<FootnoteDefinitionNode> footnotes,
    FallbackIdCarryOver? carry,
  ) {
    final List<bool>? bits = _topRawHtml;
    final ({List<MarkdownBlockNode> blocks, HtmlRunIndex runIndex})? folded =
        bits == null ? null : _foldDocument(markdownLayer, bits, carry);
    final HtmlRunIndex runIndex = folded?.runIndex ?? HtmlRunIndex.empty;
    final int headingCount = runIndex.isEmpty
        ? _resolvedHeadingCount
        : (_resolvedHeadingCount == 0 && !runIndex.convertsHeadings ? 0 : -1);
    final List<MarkdownBlockNode> foldLayer = folded?.blocks ?? markdownLayer;
    final List<MarkdownBlockNode> blocks = _applyCustomHeadingSlugs(foldLayer);
    return Phase2Result(
      blocks: blocks,
      markdownLayer: markdownLayer,
      runIndex: runIndex,
      holdsRawHtml: bits,
      // The document's blocks hold each cited definition as the runs and the
      // slug walk rebuilt it.
      footnotes: identical(blocks, markdownLayer)
          ? footnotes
          : footnotesOfSectionIn(footnotes, blocks),
      undefinedFootnoteReferences: _finalizeUndefinedFootnoteRefs(),
      totalTokens: _totalTokens,
      expandedOutputBytes: _expandedOutputBytes,
      budgetTruncated: _budgetTruncated,
      headingCount: headingCount,
    );
  }

  /// Folds [markdownLayer], the resolved top-level blocks with the footnote
  /// section last, into the fold layer under `resolveHtml`, [bits] the
  /// "holds raw HTML" bit of each block the top-level loops resolved; with
  /// [carry], writes the carry's fold-view fields through both documents'
  /// run indexes. A resolution of a range of a document (a source base past
  /// 0) is not folded: its caller folds the document it splices.
  ({List<MarkdownBlockNode> blocks, HtmlRunIndex runIndex}) _foldDocument(
    List<MarkdownBlockNode> markdownLayer,
    List<bool> bits,
    FallbackIdCarryOver? carry,
  ) {
    _topRawHtml = null;
    while (bits.length < markdownLayer.length) {
      // The footnote section, which no top-level loop resolved.
      bits.add(blockHoldsRawHtml(markdownLayer[bits.length]));
    }
    if (_sc.sourceBaseOffset != 0 || !bits.contains(true)) {
      if (carry != null) {
        carry.writeFoldView(
          nextMarkdownLayer: markdownLayer,
          nextRunIndex: HtmlRunIndex.empty,
        );
      }
      return (blocks: markdownLayer, runIndex: HtmlRunIndex.empty);
    }
    final ({List<MarkdownBlockNode> blocks, HtmlRunIndex runIndex}) folded =
        foldMarkdownLayer(
          markdownLayer,
          options: options,
          source: _sc.normalizedSource,
          holdsRawHtml: (int index) => bits[index],
          nextId: () => nextId('h'),
          controlFree: _controlFree,
        );
    if (carry != null) {
      carry.writeFoldView(
        nextMarkdownLayer: markdownLayer,
        nextRunIndex: folded.runIndex,
      );
    }
    // A heading a run converted from its tree, or moved before a table, takes
    // its slug in the fold layer's order, with every heading around it.
    if (folded.runIndex.convertsHeadings) {
      _sc.hasCustomHeadingSlugs = true;
    }
    return folded;
  }

  /// The footnote step of a resolution whose document defines a footnote,
  /// run after its top-level [resolvedBlocks]: walks the cited definitions in
  /// number order, resolving each body (a body's citations register after
  /// every main-body citation, in walk order, and append to the walk), builds
  /// their [FootnoteDefinitionNode]s with their numbers and reference counts
  /// and the [FootnoteSectionNode] appended to [resolvedBlocks], then
  /// resolves the definitions no citation reached, in definition order, for
  /// `MarkdownDocument.footnotes`. With [carry], each definition outside its
  /// window and the section take their previous ids.
  FootnoteStepResult resolveFootnoteStep(
    List<MarkdownBlockNode> resolvedBlocks,
    FallbackIdCarryOver? carry,
    _CarryContext? suffixCarry,
  ) {
    _headingsStable = false;
    final _FootnoteState state = _footnoteState;
    state.resolvedBodies = 0;
    final FootnoteBodyCache? cache = carry == null ? state.bodyCache : null;
    if (cache != null) {
      cache._next = <String, _CachedFootnoteBody>{};
      cache._gainedFrom = null;
    }
    final String blockSource = _sc.normalizedSource;
    final int blockBase = _sc.sourceBaseOffset;
    final FootnoteCitationOrder footnotes = state.registering;
    // Whether the main body cited a footnote. When it did, a key a body
    // resolved in this step cites counts as cited from then on, and the
    // definitions no citation reached leave it out.
    final bool mainBodyCited = footnotes.citedCount > 0;
    final Map<String, List<MarkdownBlockNode>> resolvedBodies =
        <String, List<MarkdownBlockNode>>{};
    Map<String, bool>? bodyKeptIdentityByLabel;
    state.bodyCitationOrdinal = 0;

    // Resolve cited footnotes iteratively so footnote-in-footnote references
    // are discovered in citation order without risking cycles: a body's
    // citations register after every earlier one, so a key it cites first
    // joins the end of the walk.
    if (mainBodyCited) {
      int queueIdx = 0;
      while (queueIdx < footnotes.citedCount) {
        final String label = footnotes.keyAt(queueIdx);
        queueIdx++;
        final RawFootnoteDef? rawDef = rawFootnotes[label];
        if (rawDef == null) {
          continue;
        }
        _enterBodySource(rawDef.span, blockSource, blockBase);
        final FootnoteDefinitionNode? prevDef = carry?._matchOutside(
          rawDef,
          nestsLists: _nestsLists,
        );
        final ListAncestry? prevFnAncestry = _sc.footnoteListAncestry;
        final ListAncestry prevActiveAncestry = _sc.activeListAncestry;
        if (_nestsLists && options.resolveHtml) {
          _sc.footnoteListAncestry = ListAncestry.footnote;
          _sc.activeListAncestry = ListAncestry.footnote;
        }
        if (prevDef != null) {
          final List<MarkdownBlockNode> body = _resolveBlockList(
            rawDef.children,
            suffixCarry,
            rawFootnoteDefChildren(prevDef),
          );
          resolvedBodies[label] = body;
          bodyKeptIdentityByLabel ??= <String, bool>{};
          bodyKeptIdentityByLabel[label] = _carryKept;
        } else {
          resolvedBodies[label] = _resolveFootnoteBody(
            label,
            rawDef,
            cache,
            cited: true,
          );
        }
        _sc.footnoteListAncestry = prevFnAncestry;
        _sc.activeListAncestry = prevActiveAncestry;
      }
    }

    // Construct cited FootnoteDefinitionNodes once with final referenceCounts.
    final List<FootnoteDefinitionNode> orderedCited =
        <FootnoteDefinitionNode>[];
    if (mainBodyCited) {
      for (int i = 0; i < footnotes.citedCount; i++) {
        final String label = footnotes.keyAt(i);
        final List<MarkdownBlockNode>? body = resolvedBodies[label];
        if (body == null) {
          continue;
        }
        final RawFootnoteDef rawDef = rawFootnotes[label]!;
        final int fnIndex = footnotes.numberOf(label);
        final int fnRefCount = footnotes.referenceCount(label);
        final FootnoteDefinitionNode? prevDef = carry?._matchedOutside(label);
        if (prevDef != null) {
          final bool bodyKept = bodyKeptIdentityByLabel?[label] ?? false;
          final bool keepDefId =
              bodyKept &&
              prevDef.index == fnIndex &&
              prevDef.referenceCount == fnRefCount;
          carry!._markFootnoteCarried(label);
          orderedCited.add(
            _finishFootnoteDefinition(
              rawDef,
              createFrozenFootnoteDefinitionNode(
                blockId: prevDef.blockId,
                span: rawDef.span,
                label: rawDef.label,
                index: fnIndex,
                referenceCount: fnRefCount,
                children: body,
                contentIdentity: keepDefId ? prevDef.contentIdentity : null,
              ),
            ),
          );
        } else {
          if (carry != null) {
            carry.uncarriedFootnoteCount++;
          }
          orderedCited.add(
            _footnoteDefinition(
              cache?._next[label],
              rawDef,
              fnIndex,
              fnRefCount,
              body,
            ),
          );
        }
      }
    }

    final List<MarkdownBlockNode> finalBlocks;
    if (orderedCited.isNotEmpty) {
      int minStartOffset = orderedCited.first.span.startOffset;
      int maxEndOffset = orderedCited.first.span.endOffset;
      int minStartLine = orderedCited.first.span.startLine;
      int maxEndLine = orderedCited.first.span.endLine;
      for (int i = 1; i < orderedCited.length; i++) {
        final SourceSpan s = orderedCited[i].span;
        if (s.startOffset < minStartOffset) {
          minStartOffset = s.startOffset;
        }
        if (s.endOffset > maxEndOffset) {
          maxEndOffset = s.endOffset;
        }
        if (s.startLine < minStartLine) {
          minStartLine = s.startLine;
        }
        if (s.endLine > maxEndLine) {
          maxEndLine = s.endLine;
        }
      }
      final FootnoteSectionNode? prevSec = carry?.prevFootnoteSection;
      final FootnoteSectionNode? lastSec = cache?._section;
      String secId = '${idPrefix}footnote-section';
      Object? secIdentity;
      if (prevSec != null) {
        secId = prevSec.blockId;
        carry!.carriedFootnoteSectionId = true;
        secIdentity = carriedFootnoteSectionIdentity(
          prevSec,
          orderedCited,
          null,
        );
      }
      final FootnoteSectionNode section =
          lastSec != null &&
              lastSec.blockId == secId &&
              _sameDefinitions(rawFootnoteSectionDefs(lastSec), orderedCited)
          ? lastSec
          : createFrozenFootnoteSectionNode(
              blockId: secId,
              definitions: freezeFreshList(orderedCited),
              span: SourceSpan(
                startOffset: minStartOffset,
                endOffset: maxEndOffset,
                startLine: minStartLine,
                endLine: maxEndLine,
              ),
              contentIdentity: secIdentity,
            );
      cache?._section = section;
      finalBlocks = freezeFreshList(<MarkdownBlockNode>[
        ...resolvedBlocks,
        section,
      ]);
    } else {
      cache?._section = null;
      finalBlocks = resolvedBlocks;
    }

    // Also resolve unreferenced footnote definitions for `document.footnotes`.
    final List<FootnoteDefinitionNode> allFootnotes =
        List<FootnoteDefinitionNode>.of(orderedCited);
    for (final MapEntry<String, RawFootnoteDef> entry in rawFootnotes.entries) {
      if (!mainBodyCited || !footnotes.isCited(entry.key)) {
        final RawFootnoteDef rawDef = entry.value;
        _enterBodySource(rawDef.span, blockSource, blockBase);
        final FootnoteDefinitionNode? prevDef = carry?._matchOutside(
          rawDef,
          nestsLists: _nestsLists,
        );
        final ListAncestry? prevFnAncestry = _sc.footnoteListAncestry;
        if (_nestsLists && options.resolveHtml) {
          _sc.footnoteListAncestry = ListAncestry.footnote;
        }
        if (prevDef != null) {
          final List<MarkdownBlockNode> body = _resolveBlockList(
            rawDef.children,
            suffixCarry,
            rawFootnoteDefChildren(prevDef),
          );
          _sc.footnoteListAncestry = prevFnAncestry;
          final bool keepDefId =
              _carryKept && prevDef.index == 0 && prevDef.referenceCount == 0;
          carry!._markFootnoteCarried(rawDef.label);
          allFootnotes.add(
            _finishFootnoteDefinition(
              rawDef,
              createFrozenFootnoteDefinitionNode(
                blockId: prevDef.blockId,
                span: rawDef.span,
                label: rawDef.label,
                index: 0,
                referenceCount: 0,
                children: body,
                contentIdentity: keepDefId ? prevDef.contentIdentity : null,
              ),
            ),
          );
        } else {
          final List<MarkdownBlockNode> body = _resolveFootnoteBody(
            entry.key,
            rawDef,
            cache,
            cited: false,
          );
          _sc.footnoteListAncestry = prevFnAncestry;
          if (carry != null) {
            carry.uncarriedFootnoteCount++;
          }
          allFootnotes.add(
            _footnoteDefinition(cache?._next[entry.key], rawDef, 0, 0, body),
          );
        }
      }
    }

    _sc.normalizedSource = blockSource;
    _sc.sourceBaseOffset = blockBase;
    state.bodyCitationOrdinal = -1;
    if (cache != null) {
      cache._bodies = cache._next;
      cache._gainedFrom = null;
      cache._gainedKeys = const <String>[];
    }
    return (blocks: finalBlocks, footnotes: freezeFreshList(allFootnotes));
  }

  /// Resolves the body of footnote [label], defined by [raw], in the footnote
  /// step, as a cited definition's when [cited]. With [cache], a body it
  /// holds is reused when nothing it shows can have changed
  /// ([FootnoteBodyCache]), its citations registered again, its use added to
  /// the totals and its undefined references to the document's; a body
  /// resolved is logged and kept in [cache].
  List<MarkdownBlockNode> _resolveFootnoteBody(
    String label,
    RawFootnoteDef raw,
    FootnoteBodyCache? cache, {
    required bool cited,
  }) {
    if (cache == null) {
      _footnotes!.resolvedBodies++;
      return _resolveBlockListFresh(raw.children);
    }
    final _CachedFootnoteBody? kept = cache._bodies[label];
    if (kept != null &&
        _mayReuseBody(kept, raw, cited, cache) &&
        _registerBodyCitationsAgain(kept)) {
      _totalTokens += kept.tokens;
      _expandedOutputBytes += kept.bytes;
      if (kept.undefinedReferences.isNotEmpty) {
        (_sc._undefinedFootnoteRefs ??= <MarkdownFootnoteReference>[]).addAll(
          kept.undefinedReferences,
        );
      }
      cache._next[label] = kept;
      return kept.children;
    }
    _footnotes!.resolvedBodies++;
    final ResolutionRecorder recorder = scanner._recorder!..begin();
    final int tokens = _totalTokens;
    final int bytes = _expandedOutputBytes;
    final int headings = _resolvedHeadingCount;
    final int refs = _sc._undefinedFootnoteRefs?.length ?? 0;
    final List<MarkdownBlockNode> body = _resolveBlockListFresh(raw.children);
    final List<MarkdownFootnoteReference>? allRefs = _sc._undefinedFootnoteRefs;
    final int base = _sc.sourceBaseOffset;
    cache._next[label] = _CachedFootnoteBody(
      raw: raw,
      text: _sc.normalizedSource.substring(
        raw.span.startOffset - base,
        raw.span.endOffset - base,
      ),
      cited: cited,
      children: body,
      log: recorder.takeEntries(),
      tokens: _totalTokens - tokens,
      bytes: _expandedOutputBytes - bytes,
      reusable:
          (recorder.flags & resolutionRefusedFlag) == 0 &&
          _resolvedHeadingCount == headings,
      abbreviations: abbreviations,
      undefinedReferences: allRefs == null || allRefs.length == refs
          ? const <MarkdownFootnoteReference>[]
          : List<MarkdownFootnoteReference>.unmodifiable(allRefs.sublist(refs)),
    );
    return body;
  }

  /// Whether the body [kept] may stand for the body of [raw] resolved now,
  /// as a cited definition's when [cited], before its citations are
  /// registered again: the same text, the same values for every read it
  /// made, no abbreviation key new since that its text may hold, and room
  /// in both budgets for its own use with nothing refused.
  bool _mayReuseBody(
    _CachedFootnoteBody kept,
    RawFootnoteDef raw,
    bool cited,
    FootnoteBodyCache cache,
  ) {
    if (!kept.reusable || kept.cited != cited) {
      return false;
    }
    if (!identical(kept.raw, raw)) {
      final SourceSpan span = raw.span;
      if (kept.raw.span != span ||
          span.endOffset - span.startOffset != kept.text.length ||
          !_sc.normalizedSource.startsWith(
            kept.text,
            span.startOffset - _sc.sourceBaseOffset,
          )) {
        return false;
      }
    }
    if (_totalTokens + kept.tokens >= budgets.maxTokens ||
        _expandedOutputBytes + kept.bytes > budgets.maxOutputBytes) {
      return false;
    }
    final List<ResolutionLogEntry>? log = kept.log;
    if (log != null) {
      for (final ResolutionLogEntry read in log) {
        switch (read) {
          case LinkLabelRead():
            final MarkdownLinkDefinition? def = linkDefinitions[read.label];
            if (read.found
                ? def == null ||
                      def.destination != read.destination ||
                      def.title != read.title
                : def != null) {
              return false;
            }
          case FootnoteCitationRead():
            if (rawFootnotes.containsKey(read.key) != read.defined) {
              return false;
            }
          case AbbreviationRead():
            if (abbreviations[read.key] != read.title) {
              return false;
            }
        }
      }
    }
    if (!identical(kept.abbreviations, abbreviations)) {
      for (final String key in cache._gainedKeysOf(
        kept.abbreviations,
        abbreviations,
      )) {
        if (kept.text.contains(key)) {
          return false;
        }
        for (final MarkdownBlockNode block in kept.children) {
          if (block.toPlainText().contains(key)) {
            return false;
          }
        }
      }
    }
    return true;
  }

  /// Registers the citations of the body [kept] again, at the next walk
  /// positions, and returns whether each took the number and occurrence it
  /// took when the body was resolved; when one did not, none stays
  /// registered.
  bool _registerBodyCitationsAgain(_CachedFootnoteBody kept) {
    final List<ResolutionLogEntry>? log = kept.log;
    if (log == null) {
      return true;
    }
    final _FootnoteState state = _footnotes!;
    final FootnoteCitationOrder order = state.order!;
    final int firstOrdinal = state.bodyCitationOrdinal;
    final int lastPosition = state.lastCitationPosition;
    for (int i = 0; i < log.length; i++) {
      final ResolutionLogEntry read = log[i];
      if (read is! FootnoteCitationRead || read.position < 0) {
        continue;
      }
      final int position = FootnoteCitationOrder.bodyPosition(
        state.bodyCitationOrdinal++,
      );
      assert(_recordCitationPosition(position));
      final ({int number, int occurrence}) citation = order.register(
        read.key,
        position,
      );
      if (citation.number != read.number ||
          citation.occurrence != read.occurrence) {
        int ordinal = firstOrdinal;
        for (int j = 0; j <= i; j++) {
          final ResolutionLogEntry done = log[j];
          if (done is FootnoteCitationRead && done.position >= 0) {
            order.remove(
              done.key,
              FootnoteCitationOrder.bodyPosition(ordinal++),
            );
          }
        }
        state.bodyCitationOrdinal = firstOrdinal;
        state.lastCitationPosition = lastPosition;
        return false;
      }
    }
    return true;
  }

  /// The definition node of [raw] numbered [index] and cited [referenceCount]
  /// times around [body]: the node [kept] last built around it when it
  /// shows the same, and otherwise a new one, kept in [kept].
  FootnoteDefinitionNode _footnoteDefinition(
    _CachedFootnoteBody? kept,
    RawFootnoteDef raw,
    int index,
    int referenceCount,
    List<MarkdownBlockNode> body,
  ) {
    final FootnoteDefinitionNode? last = kept?.node;
    if (last != null &&
        identical(kept!.children, body) &&
        last.index == index &&
        last.referenceCount == referenceCount &&
        last.blockId == raw.blockId &&
        last.label == raw.label &&
        last.span == raw.span) {
      return last;
    }
    final FootnoteDefinitionNode node = _finishFootnoteDefinition(
      raw,
      createFrozenFootnoteDefinitionNode(
        blockId: raw.blockId,
        span: raw.span,
        label: raw.label,
        index: index,
        referenceCount: referenceCount,
        children: body,
      ),
    );
    kept?.node = node;
    return node;
  }

  /// Whether [a] and [b] hold the same definition nodes in the same order.
  static bool _sameDefinitions(
    List<FootnoteDefinitionNode> a,
    List<FootnoteDefinitionNode> b,
  ) {
    if (a.length != b.length) {
      return false;
    }
    for (int i = 0; i < a.length; i++) {
      if (!identical(a[i], b[i])) {
        return false;
      }
    }
    return true;
  }

  /// Points the source a body's lines are counted in at the one holding the
  /// body spanning [bodySpan]: [blockSource], the source of the blocks from
  /// the offset [blockBase] on, when it holds the body, and otherwise
  /// [_SpanContext.footnoteBodySource], or the source
  /// [_SpanContext.footnoteBodySourceOf] gives for the body.
  void _enterBodySource(
    SourceSpan bodySpan,
    String blockSource,
    int blockBase,
  ) {
    final String? bodySource = _sc.footnoteBodySource;
    final FootnoteBodySourceOf? bodySourceOf = _sc.footnoteBodySourceOf;
    if (_holdsSpan(blockSource, blockBase, bodySpan) ||
        (bodySource == null && bodySourceOf == null)) {
      _sc.normalizedSource = blockSource;
      _sc.sourceBaseOffset = blockBase;
    } else if (bodySource == null) {
      final ({String source, int base}) holding = bodySourceOf!(bodySpan);
      _sc.normalizedSource = holding.source;
      _sc.sourceBaseOffset = holding.base;
    } else {
      _sc.normalizedSource = bodySource;
      _sc.sourceBaseOffset = _sc.footnoteBodySourceBase;
    }
    assert(
      _holdsSpan(_sc.normalizedSource, _sc.sourceBaseOffset, bodySpan),
      'a footnote body outside the source of the blocks needs the source '
      'that holds it',
    );
  }

  /// Whether [source], the normalized source from the offset [base] on,
  /// holds all of [span].
  static bool _holdsSpan(String source, int base, SourceSpan span) =>
      span.startOffset >= base && span.endOffset - base <= source.length;

  List<MarkdownBlockNode> _applyCustomHeadingSlugs(
    List<MarkdownBlockNode> blocks,
  ) {
    if (!_sc.hasCustomHeadingSlugs || !options.headingSlugs) {
      return blocks;
    }
    final HeadingSlugGenerator gen = _seedSlugs != null
        ? _seedSlugs!.clone()
        : HeadingSlugGenerator(style: options.headingSlugStyle);
    if (_seedSlugs == null && _seedHeadingCount > 0) {
      for (int i = 0; i < _seedHeadingCount; i++) {
        gen.generate(_seedHeadingTexts[i]);
      }
    }
    return recomputeSlugsAndOutline(blocks, options, slugGenerator: gen).blocks;
  }

  /// [resolved], the block the top-level raw block or footnote definition
  /// [raw] resolved to, with GitHub's list nesting applied when the options
  /// select it ([MarkdownListNesting.github]) and [raw] holds a list it may
  /// move ([rawBlockMayHoistLists]); otherwise [resolved] itself. A
  /// document whose Phase 1 marked no block ([_SpanContext.mayHoistLists])
  /// reads no block's mark.
  ///
  /// Every top-level block and footnote definition a parse resolves passes
  /// through here once, fresh or carried.
  @pragma('vm:prefer-inline')
  MarkdownBlockNode _finishTopLevel(RawBlock raw, MarkdownBlockNode resolved) {
    final _SpanContext sc = _sc;
    if (!sc.mayHoistLists || !rawBlockMayHoistLists(raw)) {
      return resolved;
    }
    return applyGitHubListNesting(resolved);
  }

  /// [_finishTopLevel] for the footnote definition [def] that [raw]
  /// resolved to.
  FootnoteDefinitionNode _finishFootnoteDefinition(
    RawFootnoteDef raw,
    FootnoteDefinitionNode def,
  ) => _finishTopLevel(raw, def) as FootnoteDefinitionNode;

  /// Resolves the top-level [rawBlocks] in order with no previous document
  /// to carry from and no boundary records to fill.
  List<MarkdownBlockNode> _resolveTopLevelBlocksFresh(
    List<RawBlock> rawBlocks,
  ) {
    final int len = rawBlocks.length;
    if (len == 0) {
      return emptyFrozenBlockList;
    }
    final List<MarkdownBlockNode> out = <MarkdownBlockNode>[];
    for (int i = 0; i < len; i++) {
      final RawBlock raw = rawBlocks[i];
      final MarkdownBlockNode resolved = _resolveBlockFresh(
        raw,
        topLevel: true,
      );
      final List<MarkdownBlockNode>? split = _sc.pendingSplitBlocks;
      if (split != null) {
        _sc.pendingSplitBlocks = null;
        out.addAll(split);
      } else {
        out.add(_finishTopLevel(raw, resolved));
      }
      _noteTopRawHtml(raw, out.length);
    }
    return freezeFreshList(out);
  }

  /// Resolves the top-level [rawBlocks] in order, writing into each of the
  /// first [recordCount] boundary [records] the tokens and expanded bytes
  /// used before the block it starts at.
  List<MarkdownBlockNode> _resolveTopLevelBlocks(
    List<RawBlock> rawBlocks,
    Int32List records,
    int recordCount,
  ) {
    final int len = rawBlocks.length;
    final int end = recordCount * boundaryRecordStride;
    if (len == 0) {
      _fillRemainingRecords(records, 0, end, 0);
      return emptyFrozenBlockList;
    }
    final List<MarkdownBlockNode> out = <MarkdownBlockNode>[];
    int slot = 0;
    int nextOffset = end > 0 ? records[0] : _noRecordOffset;
    for (int i = 0; i < len; i++) {
      final RawBlock raw = rawBlocks[i];
      if (nextOffset < raw.span.endOffset) {
        slot = _fillRecordsBefore(
          records,
          slot,
          end,
          raw.span.endOffset,
          out.length,
        );
        nextOffset = slot < end ? records[slot] : _noRecordOffset;
      }
      final MarkdownBlockNode resolved = _resolveBlockFresh(
        raw,
        topLevel: true,
      );
      final List<MarkdownBlockNode>? split = _sc.pendingSplitBlocks;
      if (split != null) {
        _sc.pendingSplitBlocks = null;
        out.addAll(split);
      } else {
        out.add(_finishTopLevel(raw, resolved));
      }
      _noteTopRawHtml(raw, out.length);
    }
    _fillRemainingRecords(records, slot, end, out.length);
    return freezeFreshList(out);
  }

  /// Fills the records from [slot] whose offsets lie before [blockEnd]: they
  /// start at top-level block [blockIndex], before the current totals.
  /// Returns the first slot not filled.
  int _fillRecordsBefore(
    Int32List records,
    int slot,
    int end,
    int blockEnd,
    int blockIndex,
  ) {
    int s = slot;
    while (s < end && records[s] < blockEnd) {
      records[s + 2] = blockIndex;
      records[s + boundaryTokensBeforeSlot] = _totalTokens;
      records[s + boundaryBytesBeforeSlot] = _expandedOutputBytes;
      s += boundaryRecordStride;
    }
    return s;
  }

  /// Fills the records from [slot] up to [end], which start after every one
  /// of the [blockCount] resolved blocks.
  void _fillRemainingRecords(
    Int32List records,
    int slot,
    int end,
    int blockCount,
  ) {
    for (int s = slot; s < end; s += boundaryRecordStride) {
      records[s + 2] = blockCount;
      records[s + boundaryTokensBeforeSlot] = _totalTokens;
      records[s + boundaryBytesBeforeSlot] = _expandedOutputBytes;
    }
  }

  /// Starts a resolution in place with [carry] ([FallbackIdCarryOver.inPlace])
  /// and returns its context: every block lies before the window.
  _CarryContext _beginInPlaceCarry(FallbackIdCarryOver carry) {
    _leafSawOpenBracket = false;
    _leafResolvedFootnoteRef = false;
    _headingsStable = true;
    _carryKept = true;
    return _CarryContext(carry, isPrefixOutside: true);
  }

  /// Resolves the top-level [raw] in place: against the previous block of
  /// [carry] that starts and ends where it does and has its shape, keeping
  /// that block's id, or fresh when none does. A heading a fresh block makes
  /// may change the slugs after it, so no later heading keeps its content
  /// identity.
  MarkdownBlockNode _resolveInPlace(RawBlock raw, _CarryContext carry) {
    final FallbackIdCarryOver over = carry.over;
    final int p = over.findPrevBlockAt(raw.span.startOffset, raw.span.length);
    if (p >= 0 && over.usedPrevMask[p] == 0) {
      final MarkdownBlockNode prev = over.prevBlocks[p];
      if (!(_nestsLists && isListNestingRebuilt(prev)) &&
          _rawTreeMatchesBlock(raw, prev)) {
        over.usedPrevMask[p] = 1;
        over._searchCursor = p + 1;
        final MarkdownBlockNode resolved = _resolveBlock(
          raw,
          carry,
          prev,
          topLevel: true,
        );
        if (_sc.pendingSplitBlocks != null) {
          over.usedPrevMask[p] = 0;
        }
        return resolved;
      }
    }
    _blockCreatedHeading = false;
    final MarkdownBlockNode resolved = _resolveBlockFresh(raw, topLevel: true);
    if (_blockCreatedHeading) {
      _headingsStable = false;
    }
    return resolved;
  }

  List<MarkdownBlockNode> _resolveTopLevelBlocksWithCarry(
    List<RawBlock> rawBlocks,
    FallbackIdCarryOver carry,
    _CarryContext suffixCarry,
    Int32List? records,
    int recordCount,
  ) {
    final int len = rawBlocks.length;
    final Uint8List carriedMask = Uint8List(len);
    carry.carriedTopMask = carriedMask;
    final int recordEnd = recordCount * boundaryRecordStride;
    if (len == 0) {
      if (records != null) {
        _fillRemainingRecords(records, 0, recordEnd, 0);
      }
      return emptyFrozenBlockList;
    }
    int slot = 0;
    int nextOffset = records != null && recordEnd > 0
        ? records[0]
        : _noRecordOffset;

    final _CarryContext prefixCarry = _CarryContext(
      carry,
      isPrefixOutside: true,
      footnoteBody: suffixCarry,
    );
    int prevCheckedCursor = 0;

    final List<MarkdownBlockNode> out = <MarkdownBlockNode>[];
    List<int>? foldCarriedList;
    for (int i = 0; i < len; i++) {
      final RawBlock raw = rawBlocks[i];
      if (nextOffset < raw.span.endOffset) {
        slot = _fillRecordsBefore(
          records!,
          slot,
          recordEnd,
          raw.span.endOffset,
          out.length,
        );
        nextOffset = slot < recordEnd ? records[slot] : _noRecordOffset;
      }
      final bool isPrefixOutside = raw.span.endOffset <= carry.normStart;
      final bool isSuffixOutside =
          !isPrefixOutside && raw.span.startOffset >= carry.normNewEnd;

      int matchedPrevIdx = -1;
      if (isPrefixOutside) {
        final int p = carry.findPrevBlockAt(
          raw.span.startOffset,
          raw.span.length,
        );
        if (p >= 0 && carry.usedPrevMask[p] == 0) {
          final MarkdownBlockNode prev = carry.prevBlocks[p];
          if (!(_nestsLists && isListNestingRebuilt(prev)) &&
              _rawTreeMatchesBlock(raw, prev)) {
            matchedPrevIdx = p;
          }
        }
      } else if (isSuffixOutside) {
        final int expectedPrevStart = raw.span.startOffset - carry.offsetDelta;
        if (expectedPrevStart >= carry.normOldEnd) {
          final int p = carry.findPrevBlockAt(
            expectedPrevStart,
            raw.span.length,
          );
          if (p >= 0 && carry.usedPrevMask[p] == 0) {
            final MarkdownBlockNode prev = carry.prevBlocks[p];
            if (!(_nestsLists && isListNestingRebuilt(prev)) &&
                _rawTreeMatchesBlock(raw, prev)) {
              matchedPrevIdx = p;
            }
          }
        }
      }

      if (matchedPrevIdx < 0) {
        _blockCreatedHeading = false;
        final MarkdownBlockNode resolved = _resolveBlockFresh(
          raw,
          topLevel: true,
        );
        final List<MarkdownBlockNode>? split = _sc.pendingSplitBlocks;
        if (split != null) {
          _sc.pendingSplitBlocks = null;
          foldCarriedList ??= List<int>.generate(
            out.length,
            (int k) => carriedMask[k],
            growable: true,
          );
          out.addAll(split);
          for (int s = 0; s < split.length; s++) {
            foldCarriedList.add(0);
          }
          carry.uncarriedTopCount += split.length;
        } else {
          out.add(_finishTopLevel(raw, resolved));
          foldCarriedList?.add(0);
          carry.uncarriedTopCount++;
        }
        if (_blockCreatedHeading) {
          _headingsStable = false;
        }
        _noteTopRawHtml(raw, out.length);
        continue;
      }

      carry.usedPrevMask[matchedPrevIdx] = 1;
      carry._searchCursor = matchedPrevIdx + 1;
      carriedMask[i] = 1;
      if (_headingsStable && prevCheckedCursor < matchedPrevIdx) {
        for (int k = prevCheckedCursor; k < matchedPrevIdx; k++) {
          if (carry.usedPrevMask[k] == 0 &&
              blockContainsHeading(carry.prevBlocks[k])) {
            _headingsStable = false;
            break;
          }
        }
      }
      if (matchedPrevIdx >= prevCheckedCursor) {
        prevCheckedCursor = matchedPrevIdx + 1;
      }
      final MarkdownBlockNode resolved = _resolveBlock(
        raw,
        isPrefixOutside ? prefixCarry : suffixCarry,
        carry.prevBlocks[matchedPrevIdx],
        topLevel: true,
      );
      final List<MarkdownBlockNode>? split = _sc.pendingSplitBlocks;
      if (split != null) {
        _sc.pendingSplitBlocks = null;
        carry.usedPrevMask[matchedPrevIdx] = 0;
        carriedMask[i] = 0;
        foldCarriedList ??= List<int>.generate(
          out.length,
          (int k) => carriedMask[k],
          growable: true,
        );
        out.addAll(split);
        for (int s = 0; s < split.length; s++) {
          foldCarriedList.add(0);
        }
        carry.uncarriedTopCount += split.length;
      } else {
        out.add(_finishTopLevel(raw, resolved));
        foldCarriedList?.add(1);
      }
      _noteTopRawHtml(raw, out.length);
    }
    if (foldCarriedList != null) {
      carry.carriedTopMask = Uint8List.fromList(foldCarriedList);
    }
    if (records != null) {
      _fillRemainingRecords(records, slot, recordEnd, out.length);
    }
    return freezeFreshList(out);
  }

  /// Resolves one inline string, and with a [carry] context also records in
  /// [_carryKept] whether the previous document's content identity still
  /// holds for it.
  @pragma('vm:prefer-inline')
  List<MarkdownInlineNode> _resolveInline(
    String input,
    SourceSpan span,
    _CarryContext? carry,
    int mapBase,
    Int32List? mapSegs,
  ) {
    if (carry == null) {
      return _parseInlineString(input, span, mapBase, mapSegs);
    }
    return _parseInlineStringWithCarry(input, span, carry, mapBase, mapSegs);
  }

  List<MarkdownInlineNode> _parseInlineStringWithCarry(
    String input,
    SourceSpan span,
    _CarryContext carry,
    int mapBase,
    Int32List? mapSegs,
  ) {
    _leafSawOpenBracket = false;
    _leafResolvedFootnoteRef = false;
    final List<MarkdownInlineNode> nodes = _parseInlineString(
      input,
      span,
      mapBase,
      mapSegs,
    );
    final FallbackIdCarryOver over = carry.over;
    final bool fnSafe = carry.isPrefixOutside || !_leafResolvedFootnoteRef;
    final bool defsSafe =
        over.linkDefsUnchanged && over.footnoteKeysUnchanged && fnSafe;
    final bool bracketSafe = !_leafSawOpenBracket || defsSafe;
    _carryKept =
        !_budgetTruncated &&
        over.oldWithinBudgets &&
        over.abbrsUnchanged &&
        bracketSafe;
    return nodes;
  }

  /// Resolves [rawBlocks] in order. With a [carry] context, [prevBlocks] holds
  /// the previous document's matching blocks, each result keeps its match's
  /// block ID, and [_carryKept] records whether every block kept its content
  /// identity.
  @pragma('vm:never-inline')
  List<MarkdownBlockNode> _resolveBlockList(
    List<RawBlock> rawBlocks,
    _CarryContext? carry,
    List<MarkdownBlockNode>? prevBlocks, {
    bool tightListItems = false,
  }) {
    if (carry != null) {
      return _resolveCarriedBlockList(
        rawBlocks,
        carry,
        prevBlocks!,
        tightListItems: tightListItems,
      );
    }
    return _resolveBlockListFresh(rawBlocks, tightListItems: tightListItems);
  }

  /// Resolves [rawBlocks] in order with no previous document to carry from.
  List<MarkdownBlockNode> _resolveBlockListFresh(
    List<RawBlock> rawBlocks, {
    bool tightListItems = false,
  }) {
    final int len = rawBlocks.length;
    if (len == 0) {
      return emptyFrozenBlockList;
    }
    final bool prevTight = _sc.inTightListItem;
    _sc.inTightListItem = tightListItems;
    if (len == 1) {
      final MarkdownBlockNode first = _resolveBlockFresh(rawBlocks[0]);
      _sc.inTightListItem = prevTight;
      final List<MarkdownBlockNode>? split = _sc.pendingSplitBlocks;
      if (split != null) {
        _sc.pendingSplitBlocks = null;
        return freezeFreshList(split);
      }
      return freezeFreshList(<MarkdownBlockNode>[first]);
    }
    final List<MarkdownBlockNode> out = <MarkdownBlockNode>[];
    for (int i = 0; i < len; i++) {
      final MarkdownBlockNode resolved = _resolveBlockFresh(rawBlocks[i]);
      final List<MarkdownBlockNode>? split = _sc.pendingSplitBlocks;
      if (split != null) {
        _sc.pendingSplitBlocks = null;
        out.addAll(split);
      } else {
        out.add(resolved);
      }
    }
    _sc.inTightListItem = prevTight;
    return freezeFreshList(out);
  }

  @pragma('vm:never-inline')
  List<MarkdownBlockNode> _resolveCarriedBlockList(
    List<RawBlock> rawBlocks,
    _CarryContext carry,
    List<MarkdownBlockNode> prevList, {
    bool tightListItems = false,
  }) {
    final int len = rawBlocks.length;
    if (len == 0) {
      _carryKept = true;
      return emptyFrozenBlockList;
    }
    final bool prevTight = _sc.inTightListItem;
    _sc.inTightListItem = tightListItems;
    if (len == 1) {
      final MarkdownBlockNode first = _resolveBlock(
        rawBlocks[0],
        carry,
        prevList[0],
      );
      _sc.inTightListItem = prevTight;
      final List<MarkdownBlockNode>? split = _sc.pendingSplitBlocks;
      if (split != null) {
        _sc.pendingSplitBlocks = null;
        _carryKept = false;
        return freezeFreshList(split);
      }
      return freezeFreshList(<MarkdownBlockNode>[first]);
    }
    bool allKept = true;
    final List<MarkdownBlockNode> out = <MarkdownBlockNode>[];
    for (int i = 0; i < len; i++) {
      final MarkdownBlockNode built = _resolveBlock(
        rawBlocks[i],
        carry,
        prevList[i],
      );
      final List<MarkdownBlockNode>? split = _sc.pendingSplitBlocks;
      if (split != null) {
        _sc.pendingSplitBlocks = null;
        allKept = false;
        out.addAll(split);
      } else {
        if (!_carryKept) {
          allKept = false;
        }
        out.add(built);
      }
    }
    _sc.inTightListItem = prevTight;
    _carryKept = allKept;
    return freezeFreshList(out);
  }

  HeadingSlugBatch _obtainSlugBatch() => _slugBatch ??= HeadingSlugBatch(
    _seedSlugs,
    _seedHeadingTexts,
    _seedHeadingCount,
    options.headingSlugStyle,
  );

  void _onHtmlHeadingCreated() {
    _blockCreatedHeading = true;
    _resolvedHeadingCount++;
  }

  MarkdownBlockNode _resolveHeading(
    RawHeading raw,
    _CarryContext? carry,
    MarkdownBlockNode? prev, {
    required bool topLevel,
  }) {
    _blockCreatedHeading = true;
    _resolvedHeadingCount++;
    final int headingTagId = htmlHeadingTagIdOf(raw.level);
    final bool resolveHtml = options.resolveHtml;
    if (resolveHtml) {
      _sc.beginOpenBlockCapture(headingTagId, topLevel: topLevel);
    }
    final String? explicitId = raw.explicitId;
    final bool hasExplicit = options.explicitHeadingIds && explicitId != null;
    final bool githubSlugs =
        !hasExplicit &&
        options.headingSlugs &&
        options.headingSlugStyle == MarkdownSlugStyle.github;
    final _SpanContext sc = _sc
      ..keepHeadingSlugSource = githubSlugs
      ..headingSlugSource = null;
    final List<MarkdownInlineNode> children = _resolveInline(
      raw.rawText,
      raw.span,
      carry,
      recordedTextMapBase(raw.span, raw.textStartRel, raw.textSegs),
      raw.textSegs,
    );
    sc.keepHeadingSlugSource = false;
    final List<MarkdownInlineNode>? slugSource = sc.headingSlugSource;
    sc.headingSlugSource = null;
    final HtmlTree? openBlockTree = resolveHtml
        ? _sc.takeOpenBlockCapture()
        : null;
    if (openBlockTree != null &&
        openBlockTreeNeedsSplit(openBlockTree, containerTagId: headingTagId)) {
      // The converter counts the heading it builds for this one.
      _resolvedHeadingCount--;
      final String blockId = prev?.blockId ?? raw.blockId;
      final ({
        List<MarkdownBlockNode> blocks,
        bool hasCustomHeadingSlugs,
        bool createdHeadings,
      })
      converted = convertSplitOpenBlockTree(
        openBlockTree,
        containerTagId: headingTagId,
        rawBlockId: blockId,
        blockSpan: raw.span,
        feed: createFrozenHeadingNode(
          blockId: blockId,
          level: raw.level,
          text: '',
          explicitId: raw.explicitId,
          children: children,
          isSetext: raw.isSetext,
          span: raw.span,
        ),
        options: options,
        controlFree: _controlFree,
        inheritedListAncestry: _nestsLists
            ? _sc.activeListAncestry
            : ListAncestry.none,
        obtainSlugBatch: _obtainSlugBatch,
        onHeadingCreated: _onHtmlHeadingCreated,
        isSetext: raw.isSetext,
        explicitId: raw.explicitId,
        lineOf: (int offset) => _sourceLineOf(offset, raw.span),
      );
      if (converted.hasCustomHeadingSlugs) {
        _sc.hasCustomHeadingSlugs = true;
      }
      if (prev != null) {
        _carryKept = false;
        _headingsStable = false;
      }
      if (converted.blocks.length > 1) {
        _sc.pendingSplitBlocks = converted.blocks;
      }
      return converted.blocks[0];
    }
    final String plain = children.length == 1 && children[0] is TextNode
        ? (children[0] as TextNode).text
        : _extractPlainText(children);
    // GitHub slugs the heading's text with no image alt text and with each
    // emoji shortcode and smart punctuation source as written; a heading
    // holding none of them slugs [plain].
    String? slugText;
    if (githubSlugs &&
        (slugSource != null ||
            children.length != 1 ||
            children[0] is! TextNode)) {
      final String github = githubHeadingSlugTextOf(slugSource ?? children);
      if (github != plain) {
        slugText = github;
      }
    }
    String? slug;
    HeadingSlugBatch? slugBatch;
    if (hasExplicit) {
      slug = explicitId;
    } else if (options.headingSlugs) {
      slugBatch = _slugBatch ??= HeadingSlugBatch(
        _seedSlugs,
        _seedHeadingTexts,
        _seedHeadingCount,
        options.headingSlugStyle,
      );
    }
    final HtmlRunAttachment? runAttachment = openBlockTree == null
        ? null
        : HtmlRunAttachment(
            runTree: openBlockTree,
            startNodeIndex: 0,
            endNodeIndex: openBlockTree.root.children.length,
          );
    if (prev == null) {
      return createFrozenHeadingNode(
        blockId: raw.blockId,
        span: raw.span,
        level: raw.level,
        text: plain,
        slugText: slugText,
        slug: slug,
        slugBatch: slugBatch,
        explicitId: explicitId,
        children: children,
        isSetext: raw.isSetext,
        runAttachment: runAttachment,
      );
    } else {
      prev as HeadingNode;
      // A carried heading's source is unchanged, so the text its slug reads
      // ([slugText]) is too whenever its plain text is.
      final bool samePlain = plain == prev.text;
      if (!samePlain && !hasExplicit) {
        _headingsStable = false;
      }
      final bool slugSafe =
          _headingsStable || !options.headingSlugs || hasExplicit;
      final bool keepId = _carryKept && samePlain && slugSafe;
      _carryKept = keepId;
      return createFrozenHeadingNode(
        blockId: prev.blockId,
        span: raw.span,
        level: raw.level,
        text: plain,
        slugText: slugText,
        slug: slug,
        slugBatch: slugBatch,
        explicitId: explicitId,
        children: children,
        isSetext: raw.isSetext,
        contentIdentity: keepId ? prev.contentIdentity : null,
        runAttachment: runAttachment,
      );
    }
  }

  MarkdownBlockNode _finishOpenParagraph(
    RawParagraph raw,
    List<MarkdownInlineNode> ch,
    HtmlTree? openBlockTree,
    int expectedTagId,
    MarkdownBlockNode? prev,
  ) {
    if (openBlockTree != null &&
        openBlockTreeNeedsSplit(openBlockTree, containerTagId: expectedTagId)) {
      final String blockId = prev?.blockId ?? raw.blockId;
      final ({
        List<MarkdownBlockNode> blocks,
        bool hasCustomHeadingSlugs,
        bool createdHeadings,
      })
      converted = convertSplitOpenBlockTree(
        openBlockTree,
        containerTagId: expectedTagId,
        rawBlockId: blockId,
        blockSpan: raw.span,
        feed: createFrozenParagraphNode(
          blockId: blockId,
          span: raw.span,
          children: ch,
        ),
        options: options,
        controlFree: _controlFree,
        inheritedListAncestry: _nestsLists
            ? _sc.activeListAncestry
            : ListAncestry.none,
        obtainSlugBatch: _obtainSlugBatch,
        onHeadingCreated: _onHtmlHeadingCreated,
        lineOf: (int offset) => _sourceLineOf(offset, raw.span),
      );
      if (converted.hasCustomHeadingSlugs) {
        _sc.hasCustomHeadingSlugs = true;
      }
      if (prev != null) {
        _carryKept = false;
        if (converted.createdHeadings) {
          _headingsStable = false;
        }
      }
      if (converted.blocks.length > 1) {
        _sc.pendingSplitBlocks = converted.blocks;
      }
      return converted.blocks[0];
    }
    final HtmlRunAttachment? runAttachment = openBlockTree == null
        ? null
        : HtmlRunAttachment(
            runTree: openBlockTree,
            startNodeIndex: 0,
            endNodeIndex: openBlockTree.root.children.length,
          );
    return prev == null
        ? createFrozenParagraphNode(
            blockId: raw.blockId,
            span: raw.span,
            children: ch,
            runAttachment: runAttachment,
          )
        : createFrozenParagraphNode(
            blockId: prev.blockId,
            span: raw.span,
            children: ch,
            contentIdentity: _carryKept ? prev.contentIdentity : null,
            runAttachment: runAttachment,
          );
  }

  /// Resolves [raw] into its block node.
  ///
  /// With no [prev], [_resolveBlockFresh] resolves it. The window-aware
  /// fallback passes [carry] and [prev] for a block outside the edit window
  /// whose raw tree matches [prev], and [_resolveCarriedBlock] resolves it
  /// keeping [prev]'s block ID. Headings, tables, definition lists, and
  /// details and figure blocks resolve their parts through one shared helper
  /// either way, and both paths resolve a list's items and each item's
  /// children in source order, so each type resolves its parts in one order.
  /// [topLevel] is [_htmlFragmentOf]'s.
  @pragma('vm:never-inline')
  MarkdownBlockNode _resolveBlock(
    RawBlock raw,
    _CarryContext? carry,
    MarkdownBlockNode? prev, {
    bool topLevel = false,
  }) {
    if (prev != null) {
      return _resolveCarriedBlock(raw, carry!, prev, topLevel: topLevel);
    }
    return _resolveBlockFresh(raw, topLevel: topLevel);
  }

  /// The lists around [raw] that its fragment nests under.
  ListAncestry _htmlListAncestryOf(RawHtmlBlock raw) => _nestsLists
      ? (raw.listAncestry ?? _sc.footnoteListAncestry ?? ListAncestry.none)
      : ListAncestry.none;

  /// The fragment of [raw], whose blocks take their ids from
  /// [parentBlockId], or null when the parse attaches none. The fragment of
  /// a [topLevel] block whose literal holds no heading is left to the fold,
  /// which resolves it unless a run takes the block in
  /// ([DeferredHtmlFragment]).
  HtmlFragmentSource? _htmlFragmentOf(
    RawHtmlBlock raw, {
    required String parentBlockId,
    required bool topLevel,
  }) {
    if (!options.resolveHtml) {
      return null;
    }
    if (topLevel && defersHtmlFragment(raw.literal, options)) {
      return DeferredHtmlFragment(
        raw.literal,
        parentBlockId: parentBlockId,
        options: options,
        baseSpan: raw.span,
        literalMap: raw.literalMap,
        controlFree: _controlFree,
      );
    }
    final ResolvedHtmlFragment fragment = parseHtmlBlockFragment(
      raw.literal,
      parentBlockId: parentBlockId,
      options: options,
      baseSpan: raw.span,
      literalMap: raw.literalMap,
      inheritedListAncestry: _htmlListAncestryOf(raw),
      wrapsRootImages: topLevel,
      obtainSlugBatch: _obtainSlugBatch,
      onHeadingCreated: _onHtmlHeadingCreated,
      controlFree: _controlFree,
    );
    if (fragment.hasCustomHeadingSlugs) {
      _sc.hasCustomHeadingSlugs = true;
    }
    return fragment;
  }

  /// Resolves [raw] into its block node with no previous document to carry
  /// from. [topLevel] is [_htmlFragmentOf]'s.
  MarkdownBlockNode _resolveBlockFresh(RawBlock raw, {bool topLevel = false}) {
    switch (raw) {
      case RawFrontmatter():
        return raw.node;
      case RawParagraph():
        final bool resolveHtml = options.resolveHtml;
        final int expectedTagId = resolveHtml
            ? _sc.beginOpenBlockCapture(
                _sc.inTightListItem ? htmlListItemTagId : htmlParagraphTagId,
                topLevel: topLevel,
              )
            : htmlParagraphTagId;
        final List<MarkdownInlineNode> ch = _parseInlineString(
          raw.rawText,
          raw.span,
          recordedTextMapBase(raw.span, raw.textStartRel, raw.textSegs),
          raw.textSegs,
        );
        final HtmlTree? openBlockTree = resolveHtml
            ? _sc.takeOpenBlockCapture()
            : null;
        return _finishOpenParagraph(
          raw,
          ch,
          openBlockTree,
          expectedTagId,
          null,
        );
      case RawHeading():
        return _resolveHeading(raw, null, null, topLevel: topLevel);
      case RawCodeBlock():
        return createFrozenCodeBlockNode(
          blockId: raw.blockId,
          span: raw.span,
          info: raw.info,
          language: raw.language,
          literal: _finalText(raw.literal),
          isFenced: raw.isFenced,
          isFenceClosed: raw.isClosed,
          codeUnitOffset: raw.codeUnitOffset,
        );
      case RawThematicBreak():
        return createFrozenThematicBreakNode(
          blockId: raw.blockId,
          span: raw.span,
        );
      case RawHtmlBlock():
        return createFrozenHtmlBlockNode(
          blockId: raw.blockId,
          span: raw.span,
          literal: raw.literal,
          literalMap: raw.literalMap,
          blockType: raw.blockType,
          options: options,
          preResolved: _htmlFragmentOf(
            raw,
            parentBlockId: raw.blockId,
            topLevel: topLevel,
          ),
        );
      case RawMathBlock():
        return createFrozenMathBlockNode(
          blockId: raw.blockId,
          span: raw.span,
          latex: _finalText(raw.latex),
          fenced: raw.isFenced,
        );
      case RawBlockQuote():
        return createFrozenBlockQuoteNode(
          blockId: raw.blockId,
          span: raw.span,
          children: _resolveBlockListFresh(raw.children),
        );
      case RawAlert():
        return createFrozenAlertNode(
          blockId: raw.blockId,
          span: raw.span,
          kind: raw.kind,
          title: raw.title,
          children: _resolveBlockListFresh(raw.children),
        );
      case RawList():
        final ListAncestry? prevFnAncestry = _sc.footnoteListAncestry;
        final ListAncestry prevActiveAncestry = _sc.activeListAncestry;
        if (prevFnAncestry != null) {
          _sc.footnoteListAncestry = prevFnAncestry.enter(ordered: raw.ordered);
        }
        if (_nestsLists && options.resolveHtml) {
          _sc.activeListAncestry = prevActiveAncestry.enter(
            ordered: raw.ordered,
          );
        }
        final List<ListItemNode> items = freezeFreshList(<ListItemNode>[
          for (int i = 0; i < raw.items.length; i++)
            createFrozenListItemNode(
              blockId: raw.items[i].blockId,
              span: raw.items[i].span,
              taskState: raw.items[i].taskStateCode < 0
                  ? null
                  : raw.items[i].taskStateCode != 0,
              children: _resolveBlockListFresh(
                raw.items[i].children,
                tightListItems: raw.tight,
              ),
              direction: HtmlDirection.none,
            ),
        ]);
        _sc.footnoteListAncestry = prevFnAncestry;
        _sc.activeListAncestry = prevActiveAncestry;
        return createFrozenListNode(
          blockId: raw.blockId,
          span: raw.span,
          ordered: raw.ordered,
          start: raw.start,
          tight: raw.tight,
          delimiter: raw.delimiter,
          items: items,
        );
      case RawListItem():
        return createFrozenListItemNode(
          blockId: raw.blockId,
          span: raw.span,
          taskState: raw.taskStateCode < 0 ? null : raw.taskStateCode != 0,
          children: _resolveBlockListFresh(raw.children),
          direction: HtmlDirection.none,
        );
      case RawTable():
        return _resolveTable(raw, null, null);
      case RawDefinitionList():
        return _resolveDefinitionList(raw, null, null);
      case RawFootnoteDef():
        final ListAncestry? prevFnAncestry = _sc.footnoteListAncestry;
        if (_nestsLists && options.resolveHtml) {
          _sc.footnoteListAncestry = ListAncestry.footnote;
        }
        final List<MarkdownBlockNode> children = _resolveBlockListFresh(
          raw.children,
        );
        _sc.footnoteListAncestry = prevFnAncestry;
        return createFrozenFootnoteDefinitionNode(
          blockId: raw.blockId,
          span: raw.span,
          label: raw.label,
          index: 0,
          referenceCount: 0,
          children: children,
        );
      case RawDetailsBlock():
        return _resolveDetailsBlock(raw, null, null);
      case RawAlignedBlock():
        return createFrozenAlignedBlockNode(
          blockId: raw.blockId,
          span: raw.span,
          alignment: raw.alignment,
          anchorId: null,
          hasExplicitAlign: raw.hasExplicitAlign,
          children: _resolveBlockListFresh(raw.children),
          scope: raw.scope,
          direction: raw.direction,
        );
      case RawFigureBlock():
        return _resolveFigureBlock(raw, null, null);
    }
  }

  /// Resolves [raw] against the previous document's matching block [prev]:
  /// the result keeps [prev]'s block ID, keeps its content identity when
  /// [_carryKept] holds, and sets [_carryKept] for the caller. [topLevel] is
  /// [_htmlFragmentOf]'s.
  @pragma('vm:never-inline')
  MarkdownBlockNode _resolveCarriedBlock(
    RawBlock raw,
    _CarryContext carry,
    MarkdownBlockNode prev, {
    required bool topLevel,
  }) {
    switch (raw) {
      case RawFrontmatter():
        _carryKept = true;
        if (prev.blockId == raw.node.blockId && prev.span == raw.span) {
          return prev;
        }
        return createFrozenFrontmatterNode(
          blockId: prev.blockId,
          frontmatter: raw.node.frontmatter,
          span: raw.span,
          contentIdentity: prev.contentIdentity,
        );
      case RawParagraph():
        final bool resolveHtml = options.resolveHtml;
        final int expectedTagId = resolveHtml
            ? _sc.beginOpenBlockCapture(
                _sc.inTightListItem ? htmlListItemTagId : htmlParagraphTagId,
                topLevel: topLevel,
              )
            : htmlParagraphTagId;
        final List<MarkdownInlineNode> ch = _parseInlineStringWithCarry(
          raw.rawText,
          raw.span,
          carry,
          recordedTextMapBase(raw.span, raw.textStartRel, raw.textSegs),
          raw.textSegs,
        );
        final HtmlTree? openBlockTree = resolveHtml
            ? _sc.takeOpenBlockCapture()
            : null;
        return _finishOpenParagraph(
          raw,
          ch,
          openBlockTree,
          expectedTagId,
          prev,
        );
      case RawHeading():
        return _resolveHeading(raw, carry, prev, topLevel: topLevel);
      case RawCodeBlock():
        prev as CodeBlockNode;
        _carryKept = true;
        if (prev.span == raw.span &&
            prev.codeUnitOffset == raw.codeUnitOffset &&
            prev.isFenceClosed == raw.isClosed) {
          return prev;
        }
        return createFrozenCodeBlockNode(
          blockId: prev.blockId,
          span: raw.span,
          info: raw.info,
          language: raw.language,
          literal: _finalText(raw.literal),
          isFenced: raw.isFenced,
          isFenceClosed: raw.isClosed,
          codeUnitOffset: raw.codeUnitOffset,
          contentIdentity: prev.contentIdentity,
        );
      case RawThematicBreak():
        _carryKept = true;
        if (prev.span == raw.span) {
          return prev;
        }
        return createFrozenThematicBreakNode(
          blockId: prev.blockId,
          span: raw.span,
          contentIdentity: prev.contentIdentity,
        );
      case RawHtmlBlock():
        prev as HtmlBlockNode;
        final bool sameConfig = sameHtmlResolutionOptions(prev, options);
        final HtmlFragmentSource? prevPre = htmlBlockFragmentSource(prev);
        // [prev]'s fragment and spans stand for [raw] only when its literal
        // maps to the source as [raw]'s does; otherwise the block resolves
        // afresh, as under a configuration change.
        final bool sameMap = literalMapsEqual(
          htmlBlockLiteralMapOf(prev),
          raw.literalMap,
        );
        final bool samePlace =
            !options.resolveHtml ||
            (prevPre != null &&
                prevPre.wrapsRootImages == topLevel &&
                (!_nestsLists ||
                    prevPre.inheritedListAncestry == _htmlListAncestryOf(raw)));
        if (!sameConfig ||
            !sameMap ||
            !samePlace ||
            (options.resolveHtml && prevPre == null)) {
          _carryKept = false;
          return createFrozenHtmlBlockNode(
            blockId: prev.blockId,
            span: raw.span,
            literal: raw.literal,
            literalMap: raw.literalMap,
            blockType: raw.blockType,
            contentIdentity: null,
            options: options,
            preResolved: _htmlFragmentOf(
              raw,
              parentBlockId: prev.blockId,
              topLevel: topLevel,
            ),
          );
        }
        final int childOffD =
            rawHtmlChildOffsetDelta(prev) +
            (raw.span.startOffset - prev.span.startOffset);
        final int childLineD =
            rawHtmlChildLineDelta(prev) +
            (raw.span.startLine - prev.span.startLine);
        if (prevPre == null || !prevPre.hasHeadings) {
          _carryKept = true;
          if (prev.span == raw.span) {
            return prev;
          }
          return createShiftedHtmlBlockNode(
            blockId: prev.blockId,
            span: raw.span,
            literal: raw.literal,
            literalMap: raw.literalMap,
            blockType: raw.blockType,
            contentIdentity: prev.contentIdentity,
            options: options,
            preResolved: prevPre,
            childOffsetDelta: childOffD,
            childLineDelta: childLineD,
          );
        }
        final ({ResolvedHtmlFragment fragment, bool allHeadingsSlugSafe}) res =
            rebindCarriedHtmlFragmentHeadings(
              prevPre.fragment,
              options: options,
              headingsStable: _headingsStable,
              obtainSlugBatch: _obtainSlugBatch,
              onHeadingCreated: _onHtmlHeadingCreated,
            );
        if (res.fragment.hasCustomHeadingSlugs) {
          _sc.hasCustomHeadingSlugs = true;
        }
        _carryKept = res.allHeadingsSlugSafe;
        return createShiftedHtmlBlockNode(
          blockId: prev.blockId,
          span: raw.span,
          literal: raw.literal,
          literalMap: raw.literalMap,
          blockType: raw.blockType,
          contentIdentity: _carryKept ? prev.contentIdentity : null,
          options: options,
          preResolved: res.fragment,
          childOffsetDelta: childOffD,
          childLineDelta: childLineD,
        );
      case RawMathBlock():
        _carryKept = true;
        if (prev.span == raw.span) {
          return prev;
        }
        return createFrozenMathBlockNode(
          blockId: prev.blockId,
          span: raw.span,
          latex: _finalText(raw.latex),
          fenced: raw.isFenced,
          contentIdentity: prev.contentIdentity,
        );
      case RawBlockQuote():
        final List<MarkdownBlockNode> ch = _resolveBlockList(
          raw.children,
          carry,
          rawBlockQuoteChildren(prev as BlockQuoteNode),
        );
        return createFrozenBlockQuoteNode(
          blockId: prev.blockId,
          span: raw.span,
          children: ch,
          contentIdentity: _carryKept ? prev.contentIdentity : null,
        );
      case RawAlert():
        final List<MarkdownBlockNode> ch = _resolveBlockList(
          raw.children,
          carry,
          rawAlertChildren(prev as AlertNode),
        );
        return createFrozenAlertNode(
          blockId: prev.blockId,
          span: raw.span,
          kind: raw.kind,
          title: raw.title,
          children: ch,
          contentIdentity: _carryKept ? prev.contentIdentity : null,
        );
      case RawList():
        return _resolveCarriedList(raw, carry, prev as ListNode);
      case RawListItem():
        final List<MarkdownBlockNode> ch = _resolveBlockList(
          raw.children,
          carry,
          rawListItemChildren(prev as ListItemNode),
        );
        return createFrozenListItemNode(
          blockId: prev.blockId,
          span: raw.span,
          taskState: raw.taskStateCode < 0 ? null : raw.taskStateCode != 0,
          children: ch,
          contentIdentity: _carryKept ? prev.contentIdentity : null,
          direction: HtmlDirection.none,
        );
      case RawTable():
        return _resolveTable(raw, carry, prev);
      case RawDefinitionList():
        return _resolveDefinitionList(raw, carry, prev);
      case RawFootnoteDef():
        _headingsStable = false;
        final ListAncestry? prevFnAncestry = _sc.footnoteListAncestry;
        if (_nestsLists && options.resolveHtml) {
          _sc.footnoteListAncestry = ListAncestry.footnote;
        }
        final List<MarkdownBlockNode> ch = _resolveBlockList(
          raw.children,
          carry.footnoteBody,
          rawFootnoteDefChildren(prev as FootnoteDefinitionNode),
        );
        _sc.footnoteListAncestry = prevFnAncestry;
        return createFrozenFootnoteDefinitionNode(
          blockId: prev.blockId,
          span: raw.span,
          label: raw.label,
          index: 0,
          referenceCount: 0,
          children: ch,
          contentIdentity: _carryKept ? prev.contentIdentity : null,
        );
      case RawDetailsBlock():
        return _resolveDetailsBlock(raw, carry, prev);
      case RawAlignedBlock():
        prev as AlignedBlockNode;
        final List<MarkdownBlockNode> ch = _resolveBlockList(
          raw.children,
          carry,
          rawAlignedChildren(prev),
        );
        final bool keepId =
            _carryKept &&
            rawAlignedAnchorId(prev) == null &&
            !rawAlignedIsCenterTag(prev) &&
            raw.hasExplicitAlign == rawAlignedHasExplicitAlign(prev) &&
            raw.scope == rawAlignedScope(prev) &&
            raw.direction == rawAlignedDirection(prev);
        _carryKept = keepId;
        return createFrozenAlignedBlockNode(
          blockId: prev.blockId,
          span: raw.span,
          alignment: raw.alignment,
          anchorId: null,
          hasExplicitAlign: raw.hasExplicitAlign,
          children: ch,
          contentIdentity: keepId ? prev.contentIdentity : null,
          scope: raw.scope,
          direction: raw.direction,
        );
      case RawFigureBlock():
        return _resolveFigureBlock(raw, carry, prev);
    }
  }

  /// Resolves a list carried from the previous document's matching list
  /// [prev]: each item keeps its match's block ID, and [_carryKept] records
  /// whether every item kept its content identity.
  ListNode _resolveCarriedList(
    RawList raw,
    _CarryContext carry,
    ListNode prev,
  ) {
    final List<ListItemNode> prevItems = rawListItems(prev);
    final ListAncestry? prevFnAncestry = _sc.footnoteListAncestry;
    final ListAncestry prevActiveAncestry = _sc.activeListAncestry;
    if (prevFnAncestry != null) {
      _sc.footnoteListAncestry = prevFnAncestry.enter(ordered: raw.ordered);
    }
    if (_nestsLists && options.resolveHtml) {
      _sc.activeListAncestry = prevActiveAncestry.enter(ordered: raw.ordered);
    }
    bool allItemsKept = true;
    final List<ListItemNode> items = <ListItemNode>[];
    for (int i = 0; i < raw.items.length; i++) {
      final RawListItem rItem = raw.items[i];
      final int tc = rItem.taskStateCode;
      final ListItemNode pItem = prevItems[i];
      final List<MarkdownBlockNode> ch = _resolveBlockList(
        rItem.children,
        carry,
        rawListItemChildren(pItem),
        tightListItems: raw.tight,
      );
      final bool kept = _carryKept;
      if (!kept) {
        allItemsKept = false;
      }
      items.add(
        createFrozenListItemNode(
          blockId: pItem.blockId,
          span: rItem.span,
          taskState: tc < 0 ? null : tc != 0,
          children: ch,
          contentIdentity: kept ? pItem.contentIdentity : null,
          direction: HtmlDirection.none,
        ),
      );
    }
    _sc.footnoteListAncestry = prevFnAncestry;
    _sc.activeListAncestry = prevActiveAncestry;
    _carryKept = allItemsKept;
    return createFrozenListNode(
      blockId: prev.blockId,
      span: raw.span,
      ordered: raw.ordered,
      start: raw.start,
      tight: raw.tight,
      delimiter: raw.delimiter,
      items: freezeFreshList(items),
      contentIdentity: allItemsKept ? prev.contentIdentity : null,
    );
  }

  /// Resolves one table row's cells, the row on document line [line]: each
  /// cell spans its own source on that line and maps its text through where
  /// it starts in the source, as [cellSources], the record of the row's
  /// table, holds it, the row's first cell being entry [firstCell] of the
  /// record.
  List<TableCellNode> _resolveTableRow(
    List<String> rawCells,
    List<TableAlignment> alignments,
    int line,
    _CarryContext? carry,
    TableCellSources cellSources,
    int firstCell,
  ) {
    if (carry != null) {
      return _resolveCarriedTableRow(
        rawCells,
        alignments,
        line,
        carry,
        cellSources,
        firstCell,
      );
    }
    final int colCount = alignments.length;
    if (colCount == 0) {
      return emptyFrozenTableCellList;
    }
    if (colCount == 1) {
      _sc.activeTableColIndex = 0;
      return freezeSingleton<TableCellNode>(
        _resolveTableCell(
          rawCells.isNotEmpty ? rawCells[0] : '',
          alignments[0],
          line,
          cellSources,
          firstCell,
          null,
        ),
      );
    }
    final List<TableCellNode> cells = <TableCellNode>[];
    for (int c = 0; c < colCount; c++) {
      _sc.activeTableColIndex = c;
      cells.add(
        _resolveTableCell(
          c < rawCells.length ? rawCells[c] : '',
          alignments[c],
          line,
          cellSources,
          firstCell + c,
          null,
        ),
      );
    }
    return freezeFreshList(cells);
  }

  /// Resolves one table row's cells in order, setting [_carryKept] to
  /// whether every cell keeps the previous document's content identity.
  @pragma('vm:never-inline')
  List<TableCellNode> _resolveCarriedTableRow(
    List<String> rawCells,
    List<TableAlignment> alignments,
    int line,
    _CarryContext carry,
    TableCellSources cellSources,
    int firstCell,
  ) {
    final int colCount = alignments.length;
    if (colCount == 0) {
      _carryKept = true;
      return emptyFrozenTableCellList;
    }
    bool allKept = true;
    final List<TableCellNode> cells = <TableCellNode>[];
    for (int c = 0; c < colCount; c++) {
      _sc.activeTableColIndex = c;
      cells.add(
        _resolveTableCell(
          c < rawCells.length ? rawCells[c] : '',
          alignments[c],
          line,
          cellSources,
          firstCell + c,
          carry,
        ),
      );
      if (!_carryKept) {
        allKept = false;
      }
    }
    _carryKept = allKept;
    return freezeFreshList(cells);
  }

  /// The next unescaped pipe of the table being resolved that
  /// [_resolveTableCell] has not passed: an index into its
  /// [TableCellSources] pipes.
  int _tablePipeAt = 0;

  /// The normalized-source offset where the cell [_resolveTableCell]
  /// resolved last ends.
  int _tableCellEnd = 0;

  /// Resolves [text], the cell at entry [cell] of [cellSources], into a cell
  /// aligned to [alignment] that spans its own source on document line
  /// [line]: the source run from the cell's start, one unit longer than
  /// [text] for each `\|` it unescapes. Its inlines map through the map from
  /// its text to that source, the run itself, or for a cell holding an
  /// unescaped pipe the copy segments around one pipe segment per `\|`, and
  /// take [line]. A cell its row lacks has no source and spans nothing at
  /// the end of the cell before it in its row. With a [carry] context, also
  /// records in [_carryKept] whether the previous document's content
  /// identity holds for it.
  ///
  /// A cell with a start whose table's next unescaped pipe lies in a later
  /// cell, or that has none left, is resolved in place
  /// ([_resolveSourceRunCell]); any other cell out of line.
  @pragma('vm:prefer-inline')
  TableCellNode _resolveTableCell(
    String text,
    TableAlignment alignment,
    int line,
    TableCellSources cellSources,
    int cell,
    _CarryContext? carry,
  ) {
    final int start = cellSources.startOf(cell);
    final int at = _tablePipeAt;
    if (start >= 0 &&
        (at == cellSources.pipeCount || cellSources.pipeCellAt(at) > cell)) {
      return _resolveSourceRunCell(text, alignment, line, start, carry);
    }
    return _resolveRecordedTableCell(
      text,
      alignment,
      line,
      cellSources,
      cell,
      carry,
    );
  }

  /// The cell built from [inlines], the cell's inline content, and
  /// [cellTree], its resolved tree when it holds raw HTML: a block cell when
  /// the tree gives it block content. Records the cell's tree for the table
  /// being resolved, so the export writes the cell from it.
  ///
  /// Under `resolveHtml` every cell's scan captures its tree, and only a
  /// scan that met a raw inline tag pairs one, so a cell with none comes
  /// here with a null [cellTree] and is built as it is without
  /// `resolveHtml`.
  TableCellNode _finishOpenTableCell(
    List<MarkdownInlineNode> inlines,
    HtmlTree? cellTree,
    TableAlignment alignment,
    SourceSpan span,
  ) {
    if (cellTree == null) {
      return createFrozenTableCellNode(
        children: inlines,
        alignment: alignment,
        span: span,
      );
    }
    final int row = _sc.activeTableRowIndex;
    final int column = _sc.activeTableColIndex;
    final ({
      TableCellNode cell,
      GfmTableCellTree? cellTree,
      bool holdsBlocks,
      bool hasCustomHeadingSlugs,
      bool restOmitted,
    })
    resolved = resolveOpenTableCellFromTree(
      cellTree,
      inlines: inlines,
      alignment: alignment,
      cellSpan: span,
      isHeader: row == 0,
      cellIdPrefix: '${_sc.activeTableBlockId}-r$row-c$column',
      options: options,
      controlFree: _controlFree,
      inheritedListAncestry: _nestsLists
          ? _sc.activeListAncestry
          : ListAncestry.none,
      obtainSlugBatch: _obtainSlugBatch,
      onHeadingCreated: _onHtmlHeadingCreated,
    );
    final GfmTableCellTree? resolvedTree = resolved.cellTree;
    if (resolvedTree != null) {
      final GfmTableCellTrees trees = _sc.tableCellTrees ??= GfmTableCellTrees(
        _sc.activeTableRowCount,
        _sc.activeTableColumnCount,
      );
      trees.record(row, column, resolvedTree);
    }
    if (resolved.holdsBlocks) {
      _sc.tableHasBlockCells = true;
    }
    if (resolved.restOmitted) {
      _sc.tableRestOmitted = true;
    }
    if (resolved.hasCustomHeadingSlugs) {
      _sc.hasCustomHeadingSlugs = true;
    }
    return resolved.cell;
  }

  /// The cell of [text], aligned to [alignment], whose text is the source
  /// run from [start] on document line [line], with no unescaped pipe.
  @pragma('vm:prefer-inline')
  TableCellNode _resolveSourceRunCell(
    String text,
    TableAlignment alignment,
    int line,
    int start,
    _CarryContext? carry,
  ) {
    final int end = _tableCellEnd = start + text.length;
    final SourceSpan span = createUncheckedSpan(
      startOffset: start,
      endOffset: end,
      startLine: line,
      endLine: line,
    );
    if (options.resolveHtml) {
      _sc.beginOpenBlockCapture(
        _sc.activeTableRowIndex == 0
            ? htmlTableHeaderTagId
            : htmlTableDataTagId,
      );
      final List<MarkdownInlineNode> inlines = carry == null
          ? _parseMapFreeTableCell(text, span)
          : _parseInlineStringWithCarry(text, span, carry, start, null);
      final HtmlTree? cellTree = _sc.takeOpenBlockCapture();
      return _finishOpenTableCell(inlines, cellTree, alignment, span);
    }
    return createFrozenTableCellNode(
      children: carry == null
          ? _parseMapFreeTableCell(text, span)
          : _parseInlineStringWithCarry(text, span, carry, start, null),
      alignment: alignment,
      span: span,
    );
  }

  /// [_resolveTableCell] of a cell its row lacks or a cell the table's next
  /// unescaped pipe is in or before.
  @pragma('vm:never-inline')
  TableCellNode _resolveRecordedTableCell(
    String text,
    TableAlignment alignment,
    int line,
    TableCellSources cellSources,
    int cell,
    _CarryContext? carry,
  ) {
    _countOutOfLineTableCell();
    final int start = cellSources.startOf(cell);
    if (start < 0) {
      assert(text.isEmpty, 'a cell its row lacks holds no text');
      assert(
        cell % cellSources.columns != 0,
        "a row's first cell is in its source",
      );
      final int at = _tableCellEnd;
      final SourceSpan span = createUncheckedSpan(
        startOffset: at,
        endOffset: at,
        startLine: line,
        endLine: line,
      );
      return createFrozenTableCellNode(
        children: _resolveInline(text, span, carry, at, null),
        alignment: alignment,
        span: span,
      );
    }
    int at = _tablePipeAt;
    final int pipeCount = cellSources.pipeCount;
    while (at < pipeCount && cellSources.pipeCellAt(at) < cell) {
      _countTablePipeCursorStep();
      at++;
    }
    if (at == pipeCount || cellSources.pipeCellAt(at) != cell) {
      _tablePipeAt = at;
      return _resolveSourceRunCell(text, alignment, line, start, carry);
    }
    final TextSourceMapBuilder builder =
        (_sc.tableCellMapBuilder ??= TextSourceMapBuilder())..reset();
    int src = start;
    int mapped = 0;
    while (at < pipeCount && cellSources.pipeCellAt(at) == cell) {
      _countTablePipeCursorStep();
      final int backslash = cellSources.pipeOffsetAt(at++);
      if (backslash > src) {
        builder.copy(src, backslash - src);
        mapped += backslash - src;
      }
      builder.pipe(backslash);
      mapped++;
      src = backslash + 2;
    }
    _tablePipeAt = at;
    if (text.length > mapped) {
      builder.copy(src, text.length - mapped);
    }
    final int end = _tableCellEnd = src + text.length - mapped;
    final SourceSpan span = createUncheckedSpan(
      startOffset: start,
      endOffset: end,
      startLine: line,
      endLine: line,
    );
    final Int32List? segs = builder.buildSegs(relativeTo: start);
    if (options.resolveHtml) {
      _sc.beginOpenBlockCapture(
        _sc.activeTableRowIndex == 0
            ? htmlTableHeaderTagId
            : htmlTableDataTagId,
      );
      final List<MarkdownInlineNode> inlines = _resolveInline(
        text,
        span,
        carry,
        start,
        segs,
      );
      final HtmlTree? cellTree = _sc.takeOpenBlockCapture();
      return _finishOpenTableCell(inlines, cellTree, alignment, span);
    }
    return createFrozenTableCellNode(
      children: _resolveInline(text, span, carry, start, segs),
      alignment: alignment,
      span: span,
    );
  }

  TableNode _resolveTable(
    RawTable raw,
    _CarryContext? carry,
    MarkdownBlockNode? prev,
  ) {
    final int rowCount = raw.rows.length;
    final TableCellSources cellSources = raw.cellSources;
    final int columns = raw.alignments.length;
    _tablePipeAt = 0;
    final int headerLine = cellSources.headerLine;
    assert(
      headerLine >= raw.span.startLine && headerLine < raw.span.endLine,
      "a table's header row is inside its span, above its delimiter row",
    );
    _sc.tableHasBlockCells = false;
    _sc.tableRestOmitted = false;
    _sc.tableCellTrees = null;
    _sc.activeTableBlockId = prev?.blockId ?? raw.blockId;
    _sc.activeTableRowCount = rowCount + 1;
    _sc.activeTableColumnCount = columns;
    _sc.activeTableRowIndex = 0;
    final List<TableCellNode> headers = _resolveTableRow(
      raw.headerCells,
      raw.alignments,
      headerLine,
      carry,
      cellSources,
      0,
    );
    bool allKept = carry == null || _carryKept;
    final List<List<TableCellNode>> rows;
    if (rowCount == 0) {
      rows = emptyFrozenTableRowList;
    } else {
      final List<List<TableCellNode>> builtRows = <List<TableCellNode>>[];
      for (int r = 0; r < rowCount; r++) {
        _sc.activeTableRowIndex = r + 1;
        // Body row r is on the line after the delimiter row and the r rows
        // before it.
        final List<TableCellNode> rowCells = _resolveTableRow(
          raw.rows[r],
          raw.alignments,
          headerLine + 2 + r,
          carry,
          cellSources,
          (r + 1) * columns,
        );
        if (carry != null && !_carryKept) {
          allKept = false;
        }
        builtRows.add(rowCells);
      }
      rows = freezeFreshList(builtRows);
    }
    final bool holdsBlocks = _sc.tableHasBlockCells;
    final bool restOmitted = _sc.tableRestOmitted;
    final GfmTableCellTrees? cellTrees = _sc.tableCellTrees;
    _sc.tableHasBlockCells = false;
    _sc.tableRestOmitted = false;
    _sc.tableCellTrees = null;
    final HtmlRunAttachment? runAttachment = cellTrees == null
        ? null
        : HtmlRunAttachment(runTree: cellTrees);
    final TableNode table;
    bool keptIdentity = false;
    if (prev == null) {
      table = createFrozenTableNode(
        blockId: raw.blockId,
        span: raw.span,
        alignments: raw.alignments,
        headers: headers,
        rows: rows,
        holdsBlocks: holdsBlocks,
        runAttachment: runAttachment,
      );
    } else {
      // A block cell can hold a heading, whose slug follows the headings
      // before it.
      final bool keepId =
          allKept &&
          (!holdsBlocks || _headingsStable || !options.headingSlugs) &&
          tableHoldsBlocks(prev as TableNode) == holdsBlocks &&
          (htmlInheritedContextOf(prev)?.restOmitted ?? false) == restOmitted;
      _carryKept = keptIdentity = keepId;
      table = createFrozenTableNode(
        blockId: prev.blockId,
        span: raw.span,
        alignments: raw.alignments,
        headers: headers,
        rows: rows,
        holdsBlocks: holdsBlocks,
        contentIdentity: keepId ? prev.contentIdentity : null,
        runAttachment: runAttachment,
      );
    }
    // A cell cut to no block leaves the rest of its conversion to the
    // table, the one node that holds it; a kept identity carries it already.
    final TableNode resolved = restOmitted && !keptIdentity
        ? attachHtmlInheritedContext(
            table,
            const HtmlInheritedContext(restOmitted: true),
          )
        : table;
    return holdsBlocks && prev is TableNode && tableHoldsBlocks(prev)
        ? _withCellBlockIdsOf(prev, resolved)
        : resolved;
  }

  /// [table] with the ids the blocks in the cells of [prev], its previous
  /// version, have: an edit that changed the table gave them other ids than
  /// those a table makes from its own. Left as it is where the cells hold
  /// other blocks than they did.
  static TableNode _withCellBlockIdsOf(TableNode prev, TableNode table) {
    final Map<String, String> ids = <String, String>{};
    bool pair(MarkdownBlockNode a, MarkdownBlockNode b) {
      final List<List<MarkdownBlockNode>> before = childBlockListsOf(
        a,
      ).toList();
      final List<List<MarkdownBlockNode>> after = childBlockListsOf(b).toList();
      if (a.runtimeType != b.runtimeType || before.length != after.length) {
        return false;
      }
      if (a.blockId != b.blockId) {
        ids[b.blockId] = a.blockId;
      }
      for (int i = 0; i < after.length; i++) {
        if (before[i].length != after[i].length) {
          return false;
        }
        for (int j = 0; j < after[i].length; j++) {
          if (!pair(before[i][j], after[i][j])) {
            return false;
          }
        }
      }
      return true;
    }

    return pair(prev, table) && ids.isNotEmpty
        ? rebindBlockIdsWithAllocator(table, (String id) => ids[id] ?? id)
              as TableNode
        : table;
  }

  DefinitionListNode _resolveDefinitionList(
    RawDefinitionList raw,
    _CarryContext? carry,
    MarkdownBlockNode? prev,
  ) {
    final List<DefinitionGroup>? prevGroups = prev == null
        ? null
        : rawDefinitionGroups(prev as DefinitionListNode);
    bool allGroupsKept = true;
    final List<DefinitionGroup> groups = <DefinitionGroup>[];
    for (int gi = 0; gi < raw.groups.length; gi++) {
      final RawDefGroup rg = raw.groups[gi];
      final List<MarkdownInlineNode> term = _resolveInline(
        rg.termRaw,
        rg.span,
        carry,
        recordedTextMapBase(rg.span, rg.termStartRel, rg.termSegs),
        rg.termSegs,
      );
      if (carry != null && !_carryKept) {
        allGroupsKept = false;
      }
      final List<List<MarkdownBlockNode>>? prevBodies = prevGroups == null
          ? null
          : rawDefinitionBodies(prevGroups[gi]);
      final List<List<MarkdownBlockNode>> defs = <List<MarkdownBlockNode>>[];
      for (int di = 0; di < rg.definitions.length; di++) {
        if (prevBodies == null) {
          defs.add(_resolveBlockListFresh(rg.definitions[di]));
          continue;
        }
        defs.add(_resolveBlockList(rg.definitions[di], carry, prevBodies[di]));
        if (!_carryKept) {
          allGroupsKept = false;
        }
      }
      groups.add(
        createFrozenDefinitionGroup(
          term: term,
          definitions: freezeFreshList(defs),
          termDirection: HtmlDirection.none,
          definitionDirections: null,
          span: rg.span,
        ),
      );
    }
    if (prev == null) {
      return createFrozenDefinitionListNode(
        blockId: raw.blockId,
        span: raw.span,
        groups: freezeFreshList(groups),
        fromHtml: false,
        divScopes: null,
      );
    }
    _carryKept = allGroupsKept;
    return createFrozenDefinitionListNode(
      blockId: prev.blockId,
      span: raw.span,
      groups: freezeFreshList(groups),
      fromHtml: false,
      divScopes: null,
      contentIdentity: allGroupsKept ? prev.contentIdentity : null,
    );
  }

  DetailsBlockNode _resolveDetailsBlock(
    RawDetailsBlock raw,
    _CarryContext? carry,
    MarkdownBlockNode? prev,
  ) {
    // The summary resolves before the children wherever it stands in the
    // source; the frame places its citations' positions in that order.
    final TagBodySlice summary = raw.summaryBody;
    final String summaryText = raw.summaryRaw;
    final bool framed = summaryText.isNotEmpty;
    if (framed) {
      final TextSourceMap map = TextSourceMap(summary.mapBase, summary.mapSegs);
      _sc.detailsCitationFrames
        ..add(raw.span.startOffset)
        ..add(map.sourceStartOf(0))
        ..add(map.sourceEndOf(summaryText.length));
    }
    final List<MarkdownInlineNode> sumInlines = _resolveInline(
      summaryText,
      raw.span,
      carry,
      summary.mapBase,
      summary.mapSegs,
    );
    if (prev == null) {
      final List<MarkdownBlockNode> children = _resolveBlockListFresh(
        raw.children,
      );
      if (framed) {
        _popDetailsCitationFrame();
      }
      return createFrozenDetailsBlockNode(
        blockId: raw.blockId,
        span: raw.span,
        summary: _extractPlainText(sumInlines),
        summaryInlines: sumInlines,
        initiallyOpen: raw.initiallyOpen,
        children: children,
        hasSummaryElement: raw.hasSummaryElement,
        summaryDirection: HtmlDirection.none,
      );
    }
    prev as DetailsBlockNode;
    final bool sumKept = _carryKept;
    final List<MarkdownBlockNode> ch = _resolveBlockList(
      raw.children,
      carry,
      rawDetailsChildren(prev),
    );
    if (framed) {
      _popDetailsCitationFrame();
    }
    final bool keepId =
        sumKept &&
        _carryKept &&
        raw.hasSummaryElement == rawDetailsHasSummaryElement(prev);
    _carryKept = keepId;
    return createFrozenDetailsBlockNode(
      blockId: prev.blockId,
      span: raw.span,
      summary: _extractPlainText(sumInlines),
      summaryInlines: sumInlines,
      initiallyOpen: raw.initiallyOpen,
      children: ch,
      hasSummaryElement: raw.hasSummaryElement,
      summaryDirection: HtmlDirection.none,
      contentIdentity: keepId ? prev.contentIdentity : null,
    );
  }

  FigureBlockNode _resolveFigureBlock(
    RawFigureBlock raw,
    _CarryContext? carry,
    MarkdownBlockNode? prev,
  ) {
    // The parts resolve in source order (the children before the caption,
    // the caption, the children after it), so footnote numbers, heading
    // slugs and budgeted link expansion follow the source.
    final String? cap = raw.captionRaw;
    final List<RawBlock> rawChildren = raw.children;
    final int count = rawChildren.length;
    final int position = _rawFigureCaptionPosition(raw);
    final List<MarkdownBlockNode>? prevChildren = prev == null
        ? null
        : rawFigureChildren(prev as FigureBlockNode);
    List<MarkdownBlockNode> before = emptyFrozenBlockList;
    bool beforeKept = true;
    if (position > 0) {
      before = _resolveFigureChildren(
        rawChildren,
        0,
        position,
        carry,
        prevChildren,
      );
      beforeKept = _carryKept;
    }
    final TagBodySlice? capBody = raw.captionBody;
    final List<MarkdownInlineNode> capInlines;
    bool capKept = true;
    if (cap == null || capBody == null) {
      capInlines = emptyFrozenInlineList;
    } else {
      capInlines = _resolveInline(
        cap,
        raw.span,
        carry,
        capBody.mapBase,
        capBody.mapSegs,
      );
      capKept = _carryKept;
    }
    List<MarkdownBlockNode> after = emptyFrozenBlockList;
    bool afterKept = true;
    if (position < count) {
      after = _resolveFigureChildren(
        rawChildren,
        position,
        count,
        carry,
        prevChildren,
      );
      afterKept = _carryKept;
    }
    final List<MarkdownBlockNode> children = after.isEmpty
        ? before
        : before.isEmpty
        ? after
        : freezeFreshList(<MarkdownBlockNode>[...before, ...after]);
    final int? rawCaptionIndex = _rawFigureCaptionIndex(raw);
    final int? resolvedCaptionIndex = rawCaptionIndex == null
        ? null
        : before.length;
    if (prev == null) {
      return createFrozenFigureBlockNode(
        blockId: raw.blockId,
        span: raw.span,
        children: children,
        caption: cap == null ? null : _extractPlainText(capInlines),
        captionInlines: capInlines,
        captionIndex: resolvedCaptionIndex,
        captionDirection: raw.captionDirection,
      );
    }
    final bool keepId =
        beforeKept &&
        capKept &&
        afterKept &&
        raw.captionDirection ==
            rawFigureCaptionDirection(prev as FigureBlockNode);
    _carryKept = keepId;
    return createFrozenFigureBlockNode(
      blockId: prev.blockId,
      span: raw.span,
      children: children,
      caption: cap == null ? null : _extractPlainText(capInlines),
      captionInlines: capInlines,
      captionIndex: resolvedCaptionIndex,
      contentIdentity: keepId ? prev.contentIdentity : null,
      captionDirection: raw.captionDirection,
    );
  }

  /// The figure children [rawChildren] from [start] to [end], resolved
  /// fresh when [prevChildren] is null and against the previous figure's
  /// children at the same indices otherwise; the whole list resolves with
  /// no copy.
  List<MarkdownBlockNode> _resolveFigureChildren(
    List<RawBlock> rawChildren,
    int start,
    int end,
    _CarryContext? carry,
    List<MarkdownBlockNode>? prevChildren,
  ) {
    if (start == 0 && end == rawChildren.length) {
      return prevChildren == null
          ? _resolveBlockListFresh(rawChildren)
          : _resolveBlockList(rawChildren, carry, prevChildren);
    }
    final List<RawBlock> slice = rawChildren.sublist(start, end);
    return prevChildren == null
        ? _resolveBlockListFresh(slice)
        : _resolveBlockList(slice, carry, prevChildren.sublist(start, end));
  }

  @pragma('vm:never-inline')
  static String _normalizeCodeSpanSpaces(String raw) {
    if (raw.contains('\n')) {
      raw = raw.replaceAll('\n', ' ');
    }
    if (raw.length >= 2 &&
        raw.codeUnitAt(0) == 0x20 &&
        raw.codeUnitAt(raw.length - 1) == 0x20) {
      for (int k = 0; k < raw.length; k++) {
        if (raw.codeUnitAt(k) != 0x20) {
          return raw.substring(1, raw.length - 1);
        }
      }
    }
    return raw;
  }

  /// Resolves the inline nodes of [input], the text of the block spanning
  /// [blockSpan], through the map [mapBase] and [mapSegs] (see
  /// [_parseInlineText]).
  List<MarkdownInlineNode> _parseInlineString(
    String input,
    SourceSpan blockSpan,
    int mapBase,
    Int32List? mapSegs,
  ) => _parseInlineText(input, blockSpan, mapBase, mapSegs);

  /// Resolves the inline nodes of [input], the text of a table cell that is
  /// its own source run, the run [cellSpan] spans, with no map (see
  /// [_parseInlineText]): position 0 maps to the cell's start and every later
  /// position one to one. Its own copy of [_parseInlineText], compiled with
  /// the map absent, keeps the map's arguments and tests out of each such
  /// cell's resolution.
  List<MarkdownInlineNode> _parseMapFreeTableCell(
    String input,
    SourceSpan cellSpan,
  ) {
    assert(cellSpan.endOffset - cellSpan.startOffset == input.length);
    _countMapFreeTableCell();
    return _parseInlineText(input, cellSpan, noTextSourceMap, null);
  }

  /// Resolves the inline nodes of [input], the text of the block spanning
  /// [blockSpan], for [_parseInlineString] and [_parseMapFreeTableCell], each
  /// of which compiles its own copy.
  ///
  /// [mapBase] and [mapSegs] are the [TextSourceMap.base] and
  /// [TextSourceMap.segs] of the map from positions in [input] to
  /// normalized-source offsets, [mapSegs] null or holding a segment; a
  /// [mapBase] of [noTextSourceMap] gives no map, and position 0 maps to
  /// `blockSpan.startOffset` and every later position one to one. Every
  /// inline span keeps [blockSpan]'s lines. The map is bound on [scanner]
  /// where a path maps through the scanner; the fast paths make the spans of
  /// a text with no segment table from its one source run without it, the
  /// plain path the lone text span of a text with a table from that table's
  /// first segment and the segment holding its last unit. Their post passes
  /// read no map, only the runs recorded for the text nodes the paths make
  /// where those do not copy their source (see
  /// [_InlineScanner._recordTableRuns]): the plain path runs them on the
  /// scanner unbound, and the multi-backtick path on the scanner unbound for
  /// a text with no table and on the scanner bound to the table, which
  /// recorded those runs, for a text with one. A call
  /// without a map gives the lone text node of the plain path and of a
  /// budget cut before the scan [blockSpan] itself. The parameters are
  /// positional, so a call reads no named-argument descriptor.
  @pragma('vm:prefer-inline')
  List<MarkdownInlineNode> _parseInlineText(
    String input,
    SourceSpan blockSpan,
    int mapBase,
    Int32List? mapSegs,
  ) {
    assert(mapBase >= 0 || (mapBase == noTextSourceMap && mapSegs == null));
    assert(mapSegs == null || mapSegs.isNotEmpty);
    if (input.isEmpty) {
      return emptyFrozenInlineList;
    }
    if (_totalTokens >= budgets.maxTokens) {
      _budgetTruncated = true;
      _noteFlag(resolutionRefusedFlag);
      return freezeSingleton<MarkdownInlineNode>(
        TextNode(
          _finalText(input),
          span: mapBase != noTextSourceMap
              ? _boundScanner(
                  blockSpan,
                  mapBase,
                  mapSegs,
                )._span(0, input.length)
              : blockSpan,
        ),
      );
    }

    // Zero-alloc plain-text pre-scan: skip _InlineScanner when no structural
    // delimiter/marker exists and detect exact post-processing triggers in 1
    // pass.
    final int len = input.length;
    final Uint8List lut = structuralLut;
    int firstStructPos = -1;
    int btStart = -1;
    int btEnd = -1;
    List<int>? btSpans;
    bool hasAutolink = false;
    bool hasEmojiColon = false;
    bool hasSmartPunct = false;
    scan:
    for (int i = 0; i < len; i++) {
      int cu = input.codeUnitAt(i);
      // The code units that never form structure or trigger a post pass are
      // skipped by a loop that makes no call, so the values this function
      // keeps for after the scan take no load or store per code unit.
      while (cu >= 128 || lut[cu] == 0) {
        if (++i == len) {
          break scan;
        }
        cu = input.codeUnitAt(i);
      }
      final int cls = lut[cu];
      if (cls == 1) {
        // Single '=' in prose never forms highlight (`==`); skip false hits.
        if (cu == 0x3D && !(i + 1 < len && input.codeUnitAt(i + 1) == 0x3D)) {
          continue;
        }
        // '&' followed by non-entity starter (e.g. '& ') never decodes.
        if (cu == 0x26) {
          if (i + 2 >= len) {
            continue;
          }
          final int next = input.codeUnitAt(i + 1);
          if (next != 0x23 &&
              !((next >= 0x41 && next <= 0x5A) ||
                  (next >= 0x61 && next <= 0x7A))) {
            continue;
          }
        }
        // Track isolated single-backtick spans inline so prose with code
        // spans avoids _InlineScanner + _InlineItem allocations.
        if (cu == 0x60 && i + 1 < len && input.codeUnitAt(i + 1) != 0x60) {
          final int close = input.indexOf('`', i + 1);
          if (close != -1 &&
              (close + 1 >= len || input.codeUnitAt(close + 1) != 0x60)) {
            if (btStart == -1) {
              btStart = i;
              btEnd = close;
            } else {
              btSpans ??= (_scratchBtSpans ??= <int>[])
                ..clear()
                ..add(btStart)
                ..add(btEnd);
              btSpans.add(i);
              btSpans.add(close);
            }
            i = close;
            continue;
          }
        }
        firstStructPos = btStart != -1 ? btStart : i;
        break;
      }
      if (cu == 0x40) {
        hasAutolink = true;
      } else if (cu == 0x3A) {
        if (i + 2 < len &&
            input.codeUnitAt(i + 1) == 0x2F &&
            input.codeUnitAt(i + 2) == 0x2F) {
          hasAutolink = true;
        } else if (!hasEmojiColon &&
            _hasEmojiShortcodeCandidate(input, i, len)) {
          hasEmojiColon = true;
        }
      } else if (cu == 0x2E) {
        if (!hasAutolink && i >= 3 && _matchesWwwPrefixBeforeDot(input, i)) {
          hasAutolink = true;
        }
        if (!hasSmartPunct &&
            i + 2 < len &&
            input.codeUnitAt(i + 1) == 0x2E &&
            input.codeUnitAt(i + 2) == 0x2E) {
          hasSmartPunct = true;
        }
      } else if (cu == 0x22 || cu == 0x27) {
        hasSmartPunct = true;
      } else if (cu == 0x2D) {
        if (!hasSmartPunct && i + 1 < len && input.codeUnitAt(i + 1) == 0x2D) {
          hasSmartPunct = true;
        }
      }
    }

    if (firstStructPos == -1) {
      final bool runAutolinks = options.gfmAutolinks && hasAutolink;
      final bool runEmoji = options.emoji && hasEmojiColon;
      final bool runSmart = options.smartPunctuation && hasSmartPunct;
      final bool runAbbr = options.abbreviations && abbreviations.isNotEmpty;
      final bool noPost = !runAutolinks && !runEmoji && !runSmart && !runAbbr;
      if (btStart == -1) {
        _totalTokens++;
        final SourceSpan span;
        if (mapBase == noTextSourceMap) {
          span = blockSpan;
        } else if (mapSegs == null) {
          span = _InlineScanner._runSpanOrBlockSpanAt(
            blockSpan,
            mapBase,
            0,
            len,
          );
        } else {
          span = _InlineScanner._wholeTextSpanOrBlockSpanIn(
            blockSpan,
            mapBase,
            mapSegs,
            len,
          );
        }
        final TextNode lone = TextNode(_finalText(input), span: span);
        final List<MarkdownInlineNode> singleList =
            freezeSingleton<MarkdownInlineNode>(lone);
        if (noPost) {
          return singleList;
        }
        final _InlineScanner sc = scanner..reset(input);
        if (mapSegs != null) {
          sc._recordTableRuns(lone, mapBase, mapSegs, 0, 0, len);
        }
        return sc._finishPostPasses(
          singleList,
          runHtmlPairing: false,
          runAutolinks: runAutolinks,
          runEmoji: runEmoji,
          runSmart: runSmart,
          runAbbr: runAbbr,
        );
      }
      // The backtick paths make a text's spans from its one source run from
      // runBase. A text with a segment table takes the path for several code
      // spans even with one, and that path makes its spans through the
      // scanner bound to the table.
      final int runBase = _InlineScanner._runBaseOf(blockSpan, mapBase);
      if (mapSegs != null && btSpans == null) {
        btSpans = (_scratchBtSpans ??= <int>[])
          ..clear()
          ..add(btStart)
          ..add(btEnd);
      }
      if (btSpans != null) {
        // A scanner bound to a segment table is reset before the nodes are
        // built, so the runs it records for them stay for the post passes.
        final _InlineScanner? tableScanner = mapSegs == null
            ? null
            : (_boundScanner(blockSpan, mapBase, mapSegs)..reset(input));
        final List<MarkdownInlineNode>? multi = _tryBuildMultiBacktickNodes(
          input,
          blockSpan,
          runBase,
          tableScanner,
          btSpans,
          len,
        );
        if (multi != null) {
          if (noPost) {
            return freezeFreshList(multi);
          }
          return (tableScanner ?? (scanner..reset(input)))._finishPostPasses(
            multi,
            runHtmlPairing: false,
            runAutolinks: runAutolinks,
            runEmoji: runEmoji,
            runSmart: runSmart,
            runAbbr: runAbbr,
          );
        }
        firstStructPos = btStart;
      } else {
        final int neededTokens =
            1 + (btStart > 0 ? 1 : 0) + (btEnd + 1 < len ? 1 : 0);
        if (_totalTokens + neededTokens <= budgets.maxTokens) {
          _totalTokens += neededTokens;
          // Each replacement keeps the length, so offsets into [text] are
          // offsets into [input].
          final String text = _finalText(input);
          String raw = text.substring(btStart + 1, btEnd);
          if (raw.contains('\n') ||
              (raw.length >= 2 &&
                  raw.codeUnitAt(0) == 0x20 &&
                  raw.codeUnitAt(raw.length - 1) == 0x20)) {
            raw = _normalizeCodeSpanSpaces(raw);
          }
          if (btStart == 0 && btEnd + 1 >= len) {
            return freezeSingleton<MarkdownInlineNode>(
              CodeSpanNode(
                raw,
                span: _InlineScanner._runSpanAt(blockSpan, runBase, 0, len),
              ),
            );
          }
          final List<MarkdownInlineNode> nodes = <MarkdownInlineNode>[
            if (btStart > 0)
              TextNode(
                text.substring(0, btStart),
                span: _InlineScanner._runSpanAt(blockSpan, runBase, 0, btStart),
              ),
            CodeSpanNode(
              raw,
              span: _InlineScanner._runSpanAt(
                blockSpan,
                runBase,
                btStart,
                btEnd + 1,
              ),
            ),
            if (btEnd + 1 < len)
              TextNode(
                text.substring(btEnd + 1),
                span: _InlineScanner._runSpanAt(
                  blockSpan,
                  runBase,
                  btEnd + 1,
                  len,
                ),
              ),
          ];
          if (noPost) {
            return freezeFreshList(nodes);
          }
          return (scanner..reset(input))._finishPostPasses(
            nodes,
            runHtmlPairing: false,
            runAutolinks: runAutolinks,
            runEmoji: runEmoji,
            runSmart: runSmart,
            runAbbr: runAbbr,
          );
        }
        firstStructPos = btStart;
      }
    }

    final _InlineScanner sc = _boundScanner(blockSpan, mapBase, mapSegs)
      ..reset(input);
    return sc.parse(
      firstStructPos: firstStructPos,
      sawAutolinkCandidate: hasAutolink,
      sawEmojiColon: hasEmojiColon,
      sawSmartPunct: hasSmartPunct,
    );
  }

  /// Builds the text and code-span nodes of [input], the text of the block
  /// spanning [blockSpan], when its only structural characters are the
  /// single-backtick code spans whose `(open, close)` positions [btSpans]
  /// lists, every span made by [_fastPathSpan] from [tableScanner] and
  /// [runBase]; null when the nodes would exceed the token budget.
  List<MarkdownInlineNode>? _tryBuildMultiBacktickNodes(
    String input,
    SourceSpan blockSpan,
    int runBase,
    _InlineScanner? tableScanner,
    List<int> btSpans,
    int len,
  ) {
    final int pairCount = btSpans.length;
    int neededTokens = pairCount >> 1;
    int cursor = 0;
    for (int k = 0; k < pairCount; k += 2) {
      if (btSpans[k] > cursor) {
        neededTokens++;
      }
      cursor = btSpans[k + 1] + 1;
    }
    if (cursor < len) {
      neededTokens++;
    }
    if (_totalTokens + neededTokens > budgets.maxTokens) {
      return null;
    }
    _totalTokens += neededTokens;
    // Each replacement keeps the length, so offsets into [text] are offsets
    // into [input].
    final String text = _finalText(input);
    final List<MarkdownInlineNode> nodes = <MarkdownInlineNode>[];
    cursor = 0;
    for (int k = 0; k < pairCount; k += 2) {
      final int s = btSpans[k];
      final int e = btSpans[k + 1];
      if (s > cursor) {
        final TextNode piece = TextNode(
          text.substring(cursor, s),
          span: _fastPathSpan(tableScanner, blockSpan, runBase, cursor, s),
        );
        tableScanner?._noteTableRuns(piece, cursor, s);
        nodes.add(piece);
      }
      String raw = text.substring(s + 1, e);
      if (raw.contains('\n') ||
          (raw.length >= 2 &&
              raw.codeUnitAt(0) == 0x20 &&
              raw.codeUnitAt(raw.length - 1) == 0x20)) {
        raw = _normalizeCodeSpanSpaces(raw);
      }
      nodes.add(
        CodeSpanNode(
          raw,
          span: _fastPathSpan(tableScanner, blockSpan, runBase, s, e + 1),
        ),
      );
      cursor = e + 1;
    }
    if (cursor < len) {
      final TextNode piece = TextNode(
        text.substring(cursor),
        span: _fastPathSpan(tableScanner, blockSpan, runBase, cursor, len),
      );
      tableScanner?._noteTableRuns(piece, cursor, len);
      nodes.add(piece);
    }
    return nodes;
  }

  /// [scanner] with [blockSpan] and the map [mapBase] and [mapSegs] bound
  /// (see [_InlineScanner.bindSourceMap]). Never inlined, so the binding
  /// takes no registers or code in [_parseInlineText]'s paths that make no
  /// span through the scanner.
  @pragma('vm:never-inline')
  _InlineScanner _boundScanner(
    SourceSpan blockSpan,
    int mapBase,
    Int32List? mapSegs,
  ) => scanner..bindSourceMap(blockSpan, mapBase, mapSegs);

  /// The span of text positions [start] to [end] (exclusive) of a text
  /// [_tryBuildMultiBacktickNodes] resolves: through [tableScanner] when it
  /// is bound to the text's segment table, otherwise from the text's one
  /// source run, which starts at offset [runBase], on [blockSpan]'s lines.
  @pragma('vm:prefer-inline')
  static SourceSpan _fastPathSpan(
    _InlineScanner? tableScanner,
    SourceSpan blockSpan,
    int runBase,
    int start,
    int end,
  ) => tableScanner == null
      ? _InlineScanner._runSpanAt(blockSpan, runBase, start, end)
      : tableScanner._span(start, end);

  @pragma('vm:prefer-inline')
  String _footnoteKey(String rawLabel) =>
      _normalizeFootnoteLabels ? normalizeLinkLabel(rawLabel) : rawLabel;

  void _popDetailsCitationFrame() {
    final List<int> frames = _sc.detailsCitationFrames;
    frames.length = frames.length - 3;
  }

  /// The position of a main-body citation at source [offset]: the offset,
  /// with the parts of each enclosing details block in the order they
  /// resolve. A details block at `start` whose summary's source runs from
  /// `summaryStart` to `summaryEnd` resolves its summary first, so within
  /// the block the summary's offsets move to begin at `start` and the
  /// children's offsets before the summary move past them, to end at
  /// `summaryEnd`; offsets past the summary keep their place. Each block
  /// maps its own source range onto itself, so positions stay distinct and
  /// the innermost block maps first.
  int _mainBodyCitationPosition(int offset) {
    final List<int> frames = _sc.detailsCitationFrames;
    int position = offset;
    for (int i = frames.length - 3; i >= 0; i -= 3) {
      final int start = frames[i];
      final int summaryStart = frames[i + 1];
      final int summaryEnd = frames[i + 2];
      if (position >= summaryStart && position < summaryEnd) {
        position = start + (position - summaryStart);
      } else if (position >= start && position < summaryStart) {
        position += summaryEnd - summaryStart;
      }
    }
    return position;
  }

  /// Records [position] as the last citation's; called in a debug
  /// assertion, so it runs in debug builds only.
  bool _recordCitationPosition(int position) {
    _footnotes!.lastCitationPosition = position;
    return true;
  }

  /// The citation of the defined footnote [label] at [span], numbered by
  /// the citation order of [_footnotes] at its position:
  /// [_mainBodyCitationPosition] of its source offset in the main body, the
  /// next walk position inside a footnote body
  /// ([_FootnoteState.bodyCitationOrdinal]). A resolution registers its citations in
  /// ascending position, so each registration appends. `null` when [label]
  /// is not defined.
  ///
  /// A recording resolution logs the candidate with the citation's number
  /// and occurrence, or as a miss.
  FootnoteRefNode? _registerFootnoteRef(String label, SourceSpan span) {
    final String key = _footnoteKey(label);
    final ResolutionRecorder? recorder = _scanner?._recorder;
    if (!rawFootnotes.containsKey(key)) {
      recorder?.add(
        FootnoteCitationRead.miss(FootnoteGate.bracket, key, span.startOffset),
      );
      return null;
    }
    _leafResolvedFootnoteRef = true;
    final _FootnoteState state = _footnoteState;
    final int position = state.bodyCitationOrdinal < 0
        ? _mainBodyCitationPosition(span.startOffset)
        : FootnoteCitationOrder.bodyPosition(state.bodyCitationOrdinal++);
    assert(
      position > state.lastCitationPosition,
      'footnote citation of $key at position $position registered after '
      'position ${state.lastCitationPosition}',
    );
    assert(_recordCitationPosition(position));
    final ({int number, int occurrence}) citation = state.registering.register(
      key,
      position,
    );
    recorder?.add(
      FootnoteCitationRead.citation(
        key,
        span.startOffset,
        position: position,
        number: citation.number,
        occurrence: citation.occurrence,
      ),
    );
    return FootnoteRefNode(
      label: key,
      index: citation.number,
      occurrenceIndex: citation.occurrence,
      span: span,
    );
  }

  List<MarkdownFootnoteReference> _finalizeUndefinedFootnoteRefs() {
    final List<MarkdownFootnoteReference>? refs = _sc._undefinedFootnoteRefs;
    if (refs == null || refs.isEmpty) {
      return const <MarkdownFootnoteReference>[];
    }
    if (refs.length == 1) {
      return freezeSingleton<MarkdownFootnoteReference>(refs[0]);
    }
    final List<MarkdownFootnoteReference> copy =
        List<MarkdownFootnoteReference>.of(refs, growable: false);
    bool unsorted = false;
    for (int i = 1; i < copy.length; i++) {
      if (copy[i].span.startOffset < copy[i - 1].span.startOffset) {
        unsorted = true;
        break;
      }
    }
    if (unsorted) {
      copy.sort(
        (MarkdownFootnoteReference a, MarkdownFootnoteReference b) =>
            a.span.startOffset.compareTo(b.span.startOffset),
      );
    }
    return wrapFixedUnmodifiableList(copy);
  }

  /// The document line the normalized-source offset [sourceOffset] is on,
  /// for an offset inside [blockSpan]: [blockSpan]'s start line for a
  /// one-line block, otherwise counted forward from the line cursor when it
  /// is inside [blockSpan] at or before [sourceOffset], or from
  /// [blockSpan]'s own start, leaving the cursor at [sourceOffset]. Offsets
  /// asked in source order within a block cost linear time in total.
  int _sourceLineOf(int sourceOffset, SourceSpan blockSpan) {
    if (blockSpan.startLine == blockSpan.endLine) {
      return blockSpan.startLine;
    }
    final String src = _sc.normalizedSource;
    final int base = _sc.sourceBaseOffset;
    final int target = sourceOffset - base;
    final int blockStart = blockSpan.startOffset - base;
    int line;
    int from;
    final int cursor = _sc._undefCursorOffset;
    if (identical(_sc._undefCachedSource, src) &&
        cursor >= blockStart &&
        cursor <= target) {
      line = _sc._undefCursorLine;
      from = cursor;
    } else {
      line = blockSpan.startLine;
      from = blockStart;
    }
    line += countNewlinesSlice(src, from, target);
    _sc._undefCachedSource = src;
    _sc._undefCursorLine = line;
    _sc._undefCursorOffset = target;
    return line;
  }

  /// Records the unmatched `[^label]` at text positions [fnStart] to [fnEnd]
  /// of the text [sc] scans: the source those positions map to, on the line
  /// its start is on.
  @pragma('vm:never-inline')
  void _recordUndefinedFootnoteRef(_InlineScanner sc, int fnStart, int fnEnd) {
    final String input = sc.input;
    final SourceSpan blockSpan = sc.blockSpan;
    final String rawLabel = input.substring(fnStart + 2, fnEnd - 1);
    final List<MarkdownFootnoteReference> refs = (_sc._undefinedFootnoteRefs ??=
        <MarkdownFootnoteReference>[]);

    sc._mapSourceRange(fnStart, fnEnd);
    final int start = sc._mappedStart;
    final int end = sc._mappedEnd;
    final int line = _sourceLineOf(start, blockSpan);
    refs.add(
      MarkdownFootnoteReference(
        label: rawLabel,
        span: SourceSpan(
          startOffset: start,
          endOffset: end,
          startLine: line,
          endLine: line,
        ),
      ),
    );
  }

  String _sanitizeDestination(String url) {
    if (!options.sanitizeUrls) {
      return url;
    }
    return options.effectiveImageUrlPolicy.sanitize(url);
  }

  String _sanitizeSrcset(String srcset) {
    if (!options.sanitizeUrls) {
      return srcset;
    }
    return sanitizeSrcset(srcset, options.effectiveImageUrlPolicy);
  }

  LinkNode _makeLinkNode({
    required String rawDestination,
    String? title,
    required List<MarkdownInlineNode> children,
    required bool isAutolink,
    String? anchorId,
    String? anchorName,
    required SourceSpan span,
  }) {
    if (title != null) {
      title = _finalText(title);
    }
    if (!options.sanitizeUrls || options.urlPolicy.isAllowed(rawDestination)) {
      return createFrozenLinkNode(
        destination: rawDestination,
        title: title,
        children: children,
        isAutolink: isAutolink,
        anchorId: anchorId,
        anchorName: anchorName,
        span: span,
      );
    }
    if (rawDestination.trim().isNotEmpty) {
      return createBlockedLinkNode(
        title: title,
        children: children,
        isAutolink: isAutolink,
        anchorId: anchorId,
        anchorName: anchorName,
        span: span,
        frozen: true,
      );
    }
    return createFrozenLinkNode(
      destination: '',
      title: title,
      children: children,
      isAutolink: isAutolink,
      anchorId: anchorId,
      anchorName: anchorName,
      span: span,
    );
  }

  ImageNode _makeImageNode({
    required String rawDestination,
    required String alt,
    String? title,
    int? width,
    int? height,
    String? widthText,
    String? heightText,
    String? align,
    required List<MarkdownInlineNode> children,
    required SourceSpan span,
  }) {
    alt = _finalText(alt);
    if (title != null) {
      title = _finalText(title);
    }
    if (!options.sanitizeUrls ||
        options.effectiveImageUrlPolicy.isAllowed(rawDestination)) {
      return createFrozenImageNode(
        destination: rawDestination,
        alt: alt,
        title: title,
        width: width,
        height: height,
        widthText: widthText,
        heightText: heightText,
        align: align,
        children: children,
        span: span,
      );
    }
    if (rawDestination.trim().isNotEmpty) {
      return createBlockedImageNode(
        alt: alt,
        title: title,
        width: width,
        height: height,
        widthText: widthText,
        heightText: heightText,
        align: align,
        children: children,
        span: span,
        frozen: true,
      );
    }
    return createFrozenImageNode(
      destination: '',
      alt: alt,
      title: title,
      width: width,
      height: height,
      widthText: widthText,
      heightText: heightText,
      align: align,
      children: children,
      span: span,
    );
  }

  String nextId(String prefix) {
    _synthCounter++;
    return '$idPrefix$prefix-$_synthCounter';
  }
}

bool _matchesWwwPrefixBeforeDot(String s, int dotIdx) {
  final int c0 = s.codeUnitAt(dotIdx - 3);
  final int c1 = s.codeUnitAt(dotIdx - 2);
  final int c2 = s.codeUnitAt(dotIdx - 1);
  return (c0 == 0x77 || c0 == 0x57) &&
      (c1 == 0x77 || c1 == 0x57) &&
      (c2 == 0x77 || c2 == 0x57);
}

final DebugCounterSlot<DebugStepCount> _inlineRuleSteps =
    DebugCounterSlot<DebugStepCount>();

/// Runs [action] and returns its result paired with the number of steps the
/// GitHub math walk, the `\(` walk of [MarkdownMathSyntax.both] and the tight
/// script whitespace check took inside [action]. Counted in debug builds
/// only.
@visibleForTesting
(T, int) countGithubInlineRuleSteps<T>(T Function() action) {
  final DebugStepCount counter = DebugStepCount();
  final T result = _inlineRuleSteps.run(counter, action);
  return (result, counter.count);
}

@pragma('vm:prefer-inline')
void _countInlineRuleSteps([int delta = 1]) {
  assert(() {
    _inlineRuleSteps.current?.count += delta;
    return true;
  }());
}

/// The smart punctuation work a counted action did: the walks run and the
/// records of escaped and referenced punctuation made.
final class _SmartPunctuationWork {
  int passes = 0;
  int literalTables = 0;
}

final DebugCounterSlot<_SmartPunctuationWork> _smartPunctuationWork =
    DebugCounterSlot<_SmartPunctuationWork>();

/// Runs [action] and returns its result paired with the smart punctuation
/// work done inside [action]: `passes`, the blocks the smart punctuation walk
/// ran over, and `literalTables`, the records of where a block's text holds a
/// quote, apostrophe, hyphen or period written as a backslash escape or a
/// character reference, each made for a block whose walk reads it. Counted in
/// debug builds only.
@visibleForTesting
(T, ({int passes, int literalTables})) countSmartPunctuationWork<T>(
  T Function() action,
) {
  final _SmartPunctuationWork counter = _SmartPunctuationWork();
  final T result = _smartPunctuationWork.run(counter, action);
  return (
    result,
    (passes: counter.passes, literalTables: counter.literalTables),
  );
}

@pragma('vm:prefer-inline')
void _countSmartPunctuationPass() {
  assert(() {
    _smartPunctuationWork.current?.passes++;
    return true;
  }());
}

@pragma('vm:prefer-inline')
void _countSmartLiteralTable() {
  assert(() {
    _smartPunctuationWork.current?.literalTables++;
    return true;
  }());
}

final DebugCounterSlot<DebugStepCount> _keycapTagCursorReads =
    DebugCounterSlot<DebugStepCount>();

final DebugCounterSlot<DebugStepCount> _rawAbbrTagCursorReads =
    DebugCounterSlot<DebugStepCount>();

/// Runs [action] and returns its result paired with the number of raw tags
/// the abbreviation pass read through its tag cursor inside [action] to
/// tell whether they open or close an `abbr`: the tags whose name begins
/// with `ab`. Counted in debug builds only.
@visibleForTesting
(T, int) countRawAbbrTagCursorReads<T>(T Function() action) {
  final DebugStepCount counter = DebugStepCount();
  final T result = _rawAbbrTagCursorReads.run(counter, action);
  return (result, counter.count);
}

@pragma('vm:prefer-inline')
void _countRawAbbrTagCursorRead() {
  assert(() {
    _rawAbbrTagCursorReads.current?.count++;
    return true;
  }());
}

/// Runs [action] and returns its result paired with the number of raw tags
/// the inline scanner read through its tag cursor inside [action] to tell
/// whether they open a keycap, and in which direction: every `kbd` tag but
/// a plain `<kbd>`. Counted in debug builds only.
@visibleForTesting
(T, int) countKeycapTagCursorReads<T>(T Function() action) {
  final DebugStepCount counter = DebugStepCount();
  final T result = _keycapTagCursorReads.run(counter, action);
  return (result, counter.count);
}

@pragma('vm:prefer-inline')
void _countKeycapTagCursorRead() {
  assert(() {
    _keycapTagCursorReads.current?.count++;
    return true;
  }());
}

final DebugCounterSlot<DebugStepCount> _whitespaceFreeScriptSets =
    DebugCounterSlot<DebugStepCount>();

/// Runs [action] and returns its result paired with the number of sets of
/// whitespace-free tight scripts the inline scanner made inside [action]:
/// one per scanner whose blocks form a tight subscript or superscript.
/// Counted in debug builds only.
@visibleForTesting
(T, int) countWhitespaceFreeScriptSets<T>(T Function() action) {
  final DebugStepCount counter = DebugStepCount();
  final T result = _whitespaceFreeScriptSets.run(counter, action);
  return (result, counter.count);
}

@pragma('vm:prefer-inline')
void _countWhitespaceFreeScriptSet() {
  assert(() {
    _whitespaceFreeScriptSets.current?.count++;
    return true;
  }());
}

final DebugCounterSlot<DebugStepCount> _parenMathScanSteps =
    DebugCounterSlot<DebugStepCount>();

/// Runs [action] and returns its result paired with the number of code units
/// the search for the `\)` that closes an inline `\(` read inside [action],
/// in every [MarkdownMathSyntax] that reads `\(...\)`. Counted in debug
/// builds only.
@visibleForTesting
(T, int) countParenMathScanSteps<T>(T Function() action) {
  final DebugStepCount counter = DebugStepCount();
  final T result = _parenMathScanSteps.run(counter, action);
  return (result, counter.count);
}

@pragma('vm:prefer-inline')
void _countParenMathScanSteps(int delta) {
  assert(() {
    _parenMathScanSteps.current?.count += delta;
    return true;
  }());
}

final DebugCounterSlot<DebugStepCount> _inlineHtmlPairingSteps =
    DebugCounterSlot<DebugStepCount>();

/// Runs [action] and returns its result paired with the number of steps the
/// pairing of raw inline HTML tags took inside [action]: each node written
/// into an element, each element opened or closed, and each element a
/// closing tag's search passed. Counted in debug builds only.
@visibleForTesting
(T, int) countInlineHtmlPairingSteps<T>(T Function() action) {
  final DebugStepCount counter = DebugStepCount();
  final T result = _inlineHtmlPairingSteps.run(counter, action);
  return (result, counter.count);
}

@pragma('vm:prefer-inline')
void _countInlineHtmlPairingSteps([int delta = 1]) {
  assert(() {
    _inlineHtmlPairingSteps.current?.count += delta;
    return true;
  }());
}

final DebugCounterSlot<DebugStepCount> _inlineHtmlScanSteps =
    DebugCounterSlot<DebugStepCount>();

/// Runs [action] and returns its result paired with the steps the inline
/// `<picture>` and `<kbd>` openers inside [action] took ahead of
/// themselves: the code units the searches for their closers read when
/// `resolveHtml` is off. Counted in debug builds only.
@visibleForTesting
(T, int) countInlineHtmlScanSteps<T>(T Function() action) {
  final DebugStepCount counter = DebugStepCount();
  final T result = _inlineHtmlScanSteps.run(counter, action);
  return (result, counter.count);
}

@pragma('vm:prefer-inline')
void _countInlineHtmlScanSteps(int delta) {
  assert(() {
    _inlineHtmlScanSteps.current?.count += delta;
    return true;
  }());
}

final DebugCounterSlot<DebugStepCount> _inlineSpanAllocations =
    DebugCounterSlot<DebugStepCount>();

/// Runs [action] and returns its result paired with the number of
/// [SourceSpan] instances the inline scanner allocated inside [action].
/// Counted in debug builds only.
@visibleForTesting
(T, int) countInlineSpanAllocations<T>(T Function() action) {
  final DebugStepCount counter = DebugStepCount();
  final T result = _inlineSpanAllocations.run(counter, action);
  return (result, counter.count);
}

@pragma('vm:prefer-inline')
void _countInlineSpanAllocation() {
  assert(() {
    _inlineSpanAllocations.current?.count++;
    return true;
  }());
}

final DebugCounterSlot<DebugStepCount> _decodedRunScratchAllocations =
    DebugCounterSlot<DebugStepCount>();

/// Runs [action] and returns its result paired with the number of records of
/// decoded runs the inline scanner allocated inside [action]: the map of a
/// scan's text nodes to their runs, made once per scanner, and each list of
/// one text node's runs. Counted in debug builds only.
@visibleForTesting
(T, int) countDecodedRunScratchAllocations<T>(T Function() action) {
  final DebugStepCount counter = DebugStepCount();
  final T result = _decodedRunScratchAllocations.run(counter, action);
  return (result, counter.count);
}

@pragma('vm:prefer-inline')
void _countDecodedRunScratchAllocation() {
  assert(() {
    _decodedRunScratchAllocations.current?.count++;
    return true;
  }());
}

final DebugCounterSlot<DebugStepCount> _tablePipeCursorSteps =
    DebugCounterSlot<DebugStepCount>();

/// Runs [action] and returns its result paired with the number of steps the
/// cursor over each parsed table's unescaped pipes took inside [action]: one
/// for each pipe it passed, on its way to a cell's first pipe or while a
/// cell's map took it. Counted in debug builds only.
@visibleForTesting
(T, int) countTablePipeCursorSteps<T>(T Function() action) {
  final DebugStepCount counter = DebugStepCount();
  final T result = _tablePipeCursorSteps.run(counter, action);
  return (result, counter.count);
}

@pragma('vm:prefer-inline')
void _countTablePipeCursorStep() {
  assert(() {
    _tablePipeCursorSteps.current?.count++;
    return true;
  }());
}

final DebugCounterSlot<DebugStepCount> _mapFreeTableCells =
    DebugCounterSlot<DebugStepCount>();

/// Runs [action] and returns its result paired with the number of table
/// cells resolved inside [action] through the copy of the inline parse that
/// reads no map: each cell whose text is its own source run, resolved with
/// no previous document to carry from. Counted in debug builds only.
@visibleForTesting
(T, int) countMapFreeTableCells<T>(T Function() action) {
  final DebugStepCount counter = DebugStepCount();
  final T result = _mapFreeTableCells.run(counter, action);
  return (result, counter.count);
}

@pragma('vm:prefer-inline')
void _countMapFreeTableCell() {
  assert(() {
    _mapFreeTableCells.current?.count++;
    return true;
  }());
}

final DebugCounterSlot<DebugStepCount> _htmlResolutionStateWrites =
    DebugCounterSlot<DebugStepCount>();

/// Runs [action] and returns its result paired with the number of times an
/// inline resolver inside [action] wrote the state the HTML resolution of a
/// block reads: each capture of a block's open-block tree, and each clear
/// of that state at a reset (see `_SpanContext.beginOpenBlockCapture` and
/// `_SpanContext.clearOpenBlockCapture`). A resolver whose options leave
/// `resolveHtml` off writes none. Counted in debug builds only.
@visibleForTesting
(T, int) countHtmlResolutionStateWrites<T>(T Function() action) {
  final DebugStepCount counter = DebugStepCount();
  final T result = _htmlResolutionStateWrites.run(counter, action);
  return (result, counter.count);
}

@pragma('vm:prefer-inline')
void _countHtmlResolutionStateWrite() {
  assert(() {
    _htmlResolutionStateWrites.current?.count++;
    return true;
  }());
}

final DebugCounterSlot<DebugStepCount> _outOfLineTableCells =
    DebugCounterSlot<DebugStepCount>();

/// Runs [action] and returns its result paired with the number of table
/// cells resolved inside [action] out of line: a cell its row lacks, and a
/// cell the table's next unescaped pipe is in or before. A cell with a
/// start and no unescaped pipe is resolved in place. Counted in debug
/// builds only.
@visibleForTesting
(T, int) countOutOfLineTableCells<T>(T Function() action) {
  final DebugStepCount counter = DebugStepCount();
  final T result = _outOfLineTableCells.run(counter, action);
  return (result, counter.count);
}

@pragma('vm:prefer-inline')
void _countOutOfLineTableCell() {
  assert(() {
    _outOfLineTableCells.current?.count++;
    return true;
  }());
}

final DebugCounterSlot<DebugStepCount> _trackedCollections =
    DebugCounterSlot<DebugStepCount>();

/// Runs [action] and returns its result paired with the number of
/// collections of active inline items inside [action] that kept the runs
/// and escaped smart punctuation of the text they merge: those of a block
/// with recorded runs or an item of escaped smart punctuation. Every other
/// collection reads neither. Counted in debug builds only.
@visibleForTesting
(T, int) countTrackedCollections<T>(T Function() action) {
  final DebugStepCount counter = DebugStepCount();
  final T result = _trackedCollections.run(counter, action);
  return (result, counter.count);
}

@pragma('vm:prefer-inline')
void _countTrackedCollection() {
  assert(() {
    _trackedCollections.current?.count++;
    return true;
  }());
}

final DebugCounterSlot<DebugStepCount> _runRecordingReads =
    DebugCounterSlot<DebugStepCount>();

/// Runs [action] and returns its result paired with the number of times
/// the inline scanners inside [action] read whether they record decoded
/// runs from the options and the abbreviations: once when a scanner is made
/// and once each time its resolver takes a document's abbreviations, never
/// per block. Counted in debug builds only.
@visibleForTesting
(T, int) countRunRecordingReads<T>(T Function() action) {
  final DebugStepCount counter = DebugStepCount();
  final T result = _runRecordingReads.run(counter, action);
  return (result, counter.count);
}

final DebugCounterSlot<DebugStepCount> _mappedSpans =
    DebugCounterSlot<DebugStepCount>();

/// Runs [action] and returns its result paired with the number of spans the
/// inline scanner made through a bound segment table inside [action]. A text
/// bound with no table makes none. Counted in debug builds only.
@visibleForTesting
(T, int) countMappedSpans<T>(T Function() action) {
  final DebugStepCount counter = DebugStepCount();
  final T result = _mappedSpans.run(counter, action);
  return (result, counter.count);
}

@pragma('vm:prefer-inline')
void _countMappedSpan() {
  assert(() {
    _mappedSpans.current?.count++;
    return true;
  }());
}

/// The first case-insensitive occurrence of [needle] at or after a start.
///
/// A search from a start answers every later start up to what it found
/// without reading the text again, so the searches of a left-to-right scan
/// read each code unit at most once.
final class _NextIndexCache {
  _NextIndexCache(this.needle);

  /// The lower-case text searched for.
  final String needle;

  /// Where the cached search started, or -1 when none is cached.
  int _from = -1;

  /// What the cached search found, or -1 for nothing.
  int _at = -1;

  void reset() {
    _from = -1;
  }

  int find(String input, int start) {
    if (_from != -1 && start >= _from && (_at == -1 || start <= _at)) {
      return _at;
    }
    _from = start;
    _at = _indexOfAsciiIgnoreCase(input, needle, start);
    _countInlineHtmlScanSteps((_at == -1 ? input.length : _at) - start + 1);
    return _at;
  }
}

final class _InlineItem {
  _InlineItem.node(
    MarkdownInlineNode node, {
    required this.textStart,
    required this.textEnd,
    this.inlineDepth = 0,
  }) : _node = node,
       isText = node is TextNode;

  _InlineItem.delim({
    required this.delimChar,
    required this.delimCount,
    required this.origCount,
    required this.canOpen,
    required this.canClose,
    required this.textStart,
    required this.textEnd,
  }) : _node = null,
       isText = true;

  MarkdownInlineNode? _node;
  int textStart;
  int textEnd;
  bool isText;
  int delimChar = 0;

  /// The run length of a delimiter or `$` item. For a deferred `\(` item
  /// ([delimChar] `0x28`) it holds the closer offset instead, read only
  /// through [parenCloseOffset].
  int delimCount = 0;
  int origCount = 0;
  bool canOpen = false;
  bool canClose = false;
  bool isDelimiter = false;
  bool isBracket = false;
  bool bracketIsImage = false;
  bool bracketActive = true;
  int delimStackLen = 0;
  int savedDelimTail = -1;
  int inlineDepth = 0;
  int prevActive = -1;
  int nextActive = -1;

  /// For a deferred `\(` item ([delimChar] `0x28`): the scanner-local offset
  /// of the `\)` the engine closer rule found. Stored in [delimCount], which
  /// such an item never uses as a run length.
  int get parenCloseOffset {
    assert(delimChar == 0x28);
    return delimCount;
  }
}

/// The runs and the positions of escaped smart punctuation of the text one
/// collection of [_InlineScanner._collectActiveSliceCoalesced] merges from
/// adjacent text items, for a block that has recorded runs or holds an item
/// of escaped smart punctuation; a block with neither reads none of this.
final class _TextMerge {
  _TextMerge(this._scanner);

  final _InlineScanner _scanner;

  /// The runs of the merged text so far, or null while it has none.
  List<int>? _runs;

  /// The length of the merged text so far.
  int _length = 0;

  /// The positions of escaped smart punctuation in the merged text so far,
  /// or null while it has none.
  List<int>? _literals;

  /// Starts a text with [text], the text of [item]; the node of that text
  /// keeps its own runs unless [open] takes it into a merged text.
  void start(_InlineItem item, String text) {
    _runs = null;
    _length = text.length;
    _literals = _keepsLiteral(item)
        ? <int>[for (int k = 0; k < text.length; k++) k]
        : null;
  }

  /// Takes [first], the node of the text [start] began, into a merged text
  /// as its first part.
  void open(TextNode first) {
    final List<int>? runs = _scanner._recordedRunsOf(first);
    _runs = runs == null
        ? null
        : _InlineScanner._appendRuns(_InlineScanner._newRuns(), first, runs, 0);
  }

  /// Appends [text], the text of [item], to the merged text: [node], when
  /// the item holds a text node, gives the runs of [text].
  void add(_InlineItem item, TextNode? node, String text) {
    final List<int>? runs = node == null
        ? null
        : _scanner._recordedRunsOf(node);
    if (runs != null) {
      _runs = _InlineScanner._appendRuns(
        _runs ?? _InlineScanner._newRuns(),
        node!,
        runs,
        _length,
      );
    }
    if (_keepsLiteral(item)) {
      final List<int> literals = _literals ??= <int>[];
      for (int k = 0; k < text.length; k++) {
        literals.add(_length + k);
      }
    }
    _length += text.length;
  }

  /// [node], the node of the text so far, with the runs of a merged text and
  /// the positions of its escaped smart punctuation recorded; ends the text.
  TextNode keep(TextNode node) {
    final List<int>? runs = _runs;
    if (runs != null) {
      _scanner._recordRuns(node, runs);
      _runs = null;
    }
    final List<int>? literals = _literals;
    if (literals != null) {
      _scanner._recordSmartLiterals(node, Int32List.fromList(literals));
      _literals = null;
    }
    return node;
  }

  /// Whether [item] is escaped smart punctuation the block keeps (see
  /// [_InlineScanner._keepsSmartLiterals]), which no collection changes.
  bool _keepsLiteral(_InlineItem item) {
    final Set<_InlineItem>? items = _scanner._smartLiteralItems;
    return items != null &&
        items.contains(item) &&
        _scanner._keepsSmartLiterals();
  }
}

String _repeatDelimChar(int delimChar, int count) {
  if (count <= 0) {
    return '';
  }
  if (count == 1) {
    return switch (delimChar) {
      0x2A => '*',
      0x5F => '_',
      0x7E => '~',
      0x5E => '^',
      0x3D => '=',
      _ => String.fromCharCode(delimChar),
    };
  }
  if (count == 2) {
    return switch (delimChar) {
      0x2A => '**',
      0x5F => '__',
      0x7E => '~~',
      0x3D => '==',
      _ => String.fromCharCode(delimChar) * 2,
    };
  }
  if (count == 3 && delimChar == 0x2A) {
    return '***';
  }
  if (count == 3 && delimChar == 0x5F) {
    return '___';
  }
  return String.fromCharCode(delimChar) * count;
}

final class _InlineScanner {
  _InlineScanner({required this.resolver}) {
    _readRunRecording();
  }

  final _InlineResolver resolver;

  /// The recorder of a recording resolution
  /// ([ReusableBlockInlineResolver.recording]), or null: each read of a
  /// definition table, and each fact a later change of the tables is judged
  /// against, is noted here when it is set.
  ResolutionRecorder? _recorder;

  late String input;

  /// The span of the block whose text the scanner resolves; every span
  /// [_span] makes carries its lines. It starts as [SourceSpan.zero] rather
  /// than being late, so a read takes no initialization check.
  SourceSpan blockSpan = SourceSpan.zero;

  /// For a text bound with no segment table, the normalized-source offset of
  /// text position 0, every later position mapping one to one from it; -1
  /// for a text bound with a table. [_span] reads this one field to map a
  /// text with no table and to tell the two apart, choosing by its sign.
  int _runBase = 0;

  final List<_InlineItem> _items = <_InlineItem>[];
  final List<int> _delimiterIndices = <int>[];
  final List<int> _prevDelim = <int>[];
  final List<int> _nextDelim = <int>[];
  int _delimHead = -1;
  int _delimTail = -1;
  int _activeHead = -1;
  int _activeTail = -1;

  List<int>? _bracketIndices;
  Set<int>? _unmatchedBacktickLengths;
  Int32List? _openersBottom;
  String _parsedLinkDest = '';
  String _parsedLinkTitle = '';
  bool _hasParsedLinkTitle = false;
  String _parsedBracketLabel = '';

  int? _cachedLastGtPos;
  int _noClosingSingleQuoteFrom = 0;
  int _noClosingDoubleQuoteFrom = 0;
  Set<int>? _failedAttrBoundaries;
  bool _noCommentClose = false;
  bool _noValidClosingDollar = false;
  bool _noClosingParenMath = false;
  bool _hasUnmatchedBackticks = false;
  bool _sawClosingDelim = false;
  bool _sawAutolinkCandidate = false;
  bool _sawEmojiColon = false;
  bool _sawSmartPunct = false;
  bool _sawRawHtmlInline = false;
  int _lastCollectedMaxDepth = 0;
  int _depthCappedFnStart = -1;
  int _depthCappedFnClose = -1;

  /// Whether the scan recorded a `$` run, or under
  /// [MarkdownMathSyntax.both] a deferred `\(`, for
  /// [_resolveGithubMathInActiveList].
  bool _needsMathWalk = false;

  /// Text start of the active item that held the latest whitespace found by
  /// [_activeRangeHasWhitespace], or -1.
  int _lastWsOffset = -1;

  /// The tight subscripts and superscripts of the current block, by
  /// identity, whose decoded content was found to hold no whitespace when
  /// they were formed. Made when the first one forms in the scanner's life
  /// and emptied by [reset]; [_hasWhitespaceFreeScripts] says whether it
  /// holds one.
  Set<MarkdownInlineNode>? _whitespaceFreeScripts;

  /// Whether [_whitespaceFreeScripts] holds a script of the current block.
  bool _hasWhitespaceFreeScripts = false;

  /// The decoded runs of this scan's text nodes, by node identity: for each
  /// text node whose text is not a copy of its span's source, the runs of
  /// its text that differ from their source (see [_DecodedRuns]). A text node
  /// with no entry is a copy of its span's source. Made by the first run
  /// recorded in the scanner's life, and cleared by [reset].
  Map<TextNode, List<int>>? _runsByNode;

  /// Whether [_runsByNode] holds an entry.
  bool _hasRuns = false;

  /// Whether a scan records decoded runs: whether a pass may cut its text
  /// nodes into pieces, the extended autolink pass or the abbreviation pass
  /// with an abbreviation defined. Read from the options and the resolver's
  /// abbreviations when the scanner is made and whenever those change
  /// ([_readRunRecording]), so each record site reads one field and a reset
  /// reads none.
  bool _recordsRuns = false;

  /// Sets [_recordsRuns] from the options and the resolver's abbreviations.
  void _readRunRecording() {
    assert(() {
      _runRecordingReads.current?.count++;
      return true;
    }());
    _recordsRuns =
        options.gfmAutolinks ||
        (options.abbreviations && resolver.abbreviations.isNotEmpty);
  }

  /// Whether a pass that cuts text nodes reads the runs of the nodes the
  /// post pass at hand emits; set by [_finishPostPasses].
  bool _runsReadLater = false;

  /// The character the smart punctuation walk reads before the next text it
  /// meets: a code point, [_smartBeforeSpace] or [_smartBeforeAtom].
  int _smartBefore = _smartBeforeSpace;

  /// Where the text of this block's text nodes holds a `'`, `"`, `-` or `.`
  /// written as a backslash escape or a character reference, by node
  /// identity: the ascending positions of those characters in the node's
  /// text, which smart punctuation keeps as written. Made by the first
  /// collection that takes in such an item ([_smartLiteralItems]) while the
  /// block holds a smart candidate (see [_keepsSmartLiterals]),
  /// carried through every collection, cut and rewrite of a text node before
  /// the smart punctuation walk, and dropped after the walk and by [reset];
  /// null when none is kept.
  Map<TextNode, Int32List>? _smartLiterals;

  /// The text items of this block that are a backslash escape or a
  /// character reference whose text holds a `'`, `"`, `-` or `.`, read
  /// under `smartPunctuation`: smart punctuation keeps their text as
  /// written (see [_smartLiterals]). Made by the first such item and
  /// dropped by [reset]; null when the block holds none, and always with
  /// smart punctuation off, so a collection then reads no item for it.
  Set<_InlineItem>? _smartLiteralItems;

  /// While the scan collects a link's content, the offset after the link,
  /// its destination, title or reference label included, from which
  /// [_keepsSmartLiterals] looks ahead for an unescaped smart candidate; -1
  /// once the scan is done.
  int _unscannedFrom = -1;

  /// The answer of the block's look-ahead for an unescaped smart candidate
  /// (see [_smartCandidateAhead]): 1 when one was found, 0 when none was,
  /// and -1 before the first look-ahead.
  int _smartAhead = -1;

  /// Scanner-local starts of the unmatched `[^label]` references recorded
  /// for the math walk, parallel to the tail of the resolver's
  /// undefined-reference list; null until one is recorded.
  List<int>? _ghUndefFnLocalStarts;

  /// The searches an inline `<picture>` or `<kbd>` opener makes for its
  /// closer, each answered once for every opener before what it found.
  final _NextIndexCache _pictureClose = _NextIndexCache('</picture>');
  final _NextIndexCache _kbdClose = _NextIndexCache('</kbd>');

  /// The `</picture>` whose fragment from an earlier opener the
  /// attribute-pattern reading refused, or -1.
  int _pictureRefusedClose = -1;

  /// How many of the raw elements a text pass leaves alone are open where
  /// the pass stands: `<abbr>` for the abbreviation pass, code for the emoji
  /// pass (see [_mapTextNodes]).
  int _rawSkipDepth = 0;

  MarkdownOptions get options => resolver.options;
  MarkdownBudgets get budgets => resolver.budgets;

  /// Binds [span] as the block span and the map whose [TextSourceMap.base]
  /// is [mapBase] and whose [TextSourceMap.segs] is [mapSegs] (null or
  /// holding a segment) as the map from text positions to normalized-source
  /// offsets that [_span] reads; a [mapBase] of [noTextSourceMap] maps
  /// position 0 to `span.startOffset` and every later position one to one
  /// ([_runBaseOf]). Sets [blockSpan] and, without a table, [_runBase];
  /// with a table, [_runBase] to -1, [_mapBase], [_mapSegs] and
  /// the segment cursor at the table's first segment (see
  /// [_setSegmentCursor]), so the first spans of a text map without a
  /// lookup. Without a table neither the table nor the cursor is read.
  @pragma('vm:prefer-inline')
  void bindSourceMap(SourceSpan span, int mapBase, Int32List? mapSegs) {
    blockSpan = span;
    if (mapSegs == null) {
      _runBase = _runBaseOf(span, mapBase);
      assert(_runBase >= 0);
    } else {
      _runBase = -1;
      _mapBase = mapBase;
      _mapSegs = mapSegs;
      _setSegmentCursor(mapSegs, 0);
    }
  }

  /// Clears the scratch state of the previous scan and sets [input] to
  /// [nextInput]; the map stays the one [bindSourceMap] bound.
  void reset(String nextInput) {
    input = nextInput;
    if (_items.length > 1024) {
      _items.length = 0;
    } else if (_items.isNotEmpty) {
      _items.clear();
    }
    if (_delimiterIndices.isNotEmpty) {
      _delimiterIndices.clear();
      _prevDelim.clear();
      _nextDelim.clear();
    }
    _delimHead = -1;
    _delimTail = -1;
    _activeHead = -1;
    _activeTail = -1;
    _bracketIndices?.clear();
    if (_hasUnmatchedBackticks) {
      _unmatchedBacktickLengths?.clear();
      _hasUnmatchedBackticks = false;
    }
    _cachedLastGtPos = null;
    final int guardPos = nextInput.length + 1;
    _noClosingSingleQuoteFrom = guardPos;
    _noClosingDoubleQuoteFrom = guardPos;
    _failedAttrBoundaries = null;
    _noCommentClose = false;
    _noPiClose = false;
    _noCdataClose = false;
    _noValidClosingDollar = false;
    _noClosingParenMath = false;
    _sawClosingDelim = false;
    _sawAutolinkCandidate = false;
    _sawEmojiColon = false;
    _sawSmartPunct = false;
    _sawRawHtmlInline = false;
    _lastCollectedMaxDepth = 0;
    _depthCappedFnStart = -1;
    _depthCappedFnClose = -1;
    _needsMathWalk = false;
    _lastWsOffset = -1;
    if (_hasWhitespaceFreeScripts) {
      _whitespaceFreeScripts!.clear();
      _hasWhitespaceFreeScripts = false;
    }
    _ghUndefFnLocalStarts = null;
    if (_hasRuns) {
      _runsByNode!.clear();
      _hasRuns = false;
    }
    // Only a block holding escaped smart punctuation makes any of these.
    if (_smartLiteralItems != null) {
      _smartLiteralItems = null;
      _smartLiterals = null;
      _smartAhead = -1;
    }
    _unscannedFrom = -1;
    _pictureClose.reset();
    _kbdClose.reset();
    _pictureRefusedClose = -1;
    _rawSkipDepth = 0;
    _noAbbrTextNodes = null;
    _noEmojiTextNodes = null;
    _trackPostPassReplacements = false;
    _postPassReplacements = null;
  }

  int get _lastGtPos => _cachedLastGtPos ??= input.lastIndexOf('>');

  /// The span of the source the text positions [start] to [end] (exclusive)
  /// were read from, through the bound map, on [blockSpan]'s lines. With a
  /// segment table, a range inside the copy segment the cursor holds maps by
  /// that segment's shift here, and any other range is looked up by
  /// [_mappedSpan]. Which of the two a text takes is chosen at its binding,
  /// as the sign of [_runBase].
  SourceSpan _span(int start, int end) {
    final int runBase = _runBase;
    if (runBase >= 0) {
      return _runSpanAt(blockSpan, runBase, start, end);
    }
    if (_inCursorSegment(start, end)) {
      _countMappedSpan();
      return _runSpanAt(blockSpan, _segShift, start, end);
    }
    return _mappedSpan(start, end, _mapSegs!);
  }

  /// The normalized-source offset of position 0 of a text with no segment
  /// table, bound with [mapBase] to the block spanning [block]: [mapBase], or
  /// `block.startOffset` when [mapBase] is [noTextSourceMap]. With a segment
  /// table, [mapBase] itself is the table's base.
  @pragma('vm:prefer-inline')
  static int _runBaseOf(SourceSpan block, int mapBase) =>
      mapBase != noTextSourceMap ? mapBase : block.startOffset;

  /// The span of text positions [start] to [end] (exclusive) of a text with
  /// no segment table whose position 0 is at source offset [base] (see
  /// [_runBaseOf]), or inside a copy segment whose shift is [base] (see
  /// [_runOffset]), on [block]'s lines.
  @pragma('vm:prefer-inline')
  static SourceSpan _runSpanAt(
    SourceSpan block,
    int base,
    int start,
    int end,
  ) => _runSpan(block, _runOffset(base, start), _runOffset(base, end));

  /// The source offset of text position [p] of a text with no segment table
  /// whose position 0 is at source offset [base]; with [base] a copy
  /// segment's shift ([_segShift]), of a position that segment holds.
  @pragma('vm:prefer-inline')
  static int _runOffset(int base, int p) => base + p;

  /// [_runSpanAt], or [block] itself when it covers the same source.
  @pragma('vm:prefer-inline')
  static SourceSpan _runSpanOrBlockSpanAt(
    SourceSpan block,
    int base,
    int start,
    int end,
  ) => _runSpanOrBlockSpan(
    block,
    _runOffset(base, start),
    _runOffset(base, end),
  );

  /// The span of the source from offset [sourceStart] to [sourceEnd] on
  /// [block]'s lines.
  @pragma('vm:prefer-inline')
  static SourceSpan _runSpan(SourceSpan block, int sourceStart, int sourceEnd) {
    _countInlineSpanAllocation();
    return createUncheckedSpan(
      startOffset: sourceStart,
      endOffset: sourceEnd,
      startLine: block.startLine,
      endLine: block.endLine,
    );
  }

  /// [_runSpan] of [sourceStart] to [sourceEnd], or [block] itself when both
  /// cover the same source, so a lone text node whose source is its whole
  /// block allocates no span.
  @pragma('vm:prefer-inline')
  static SourceSpan _runSpanOrBlockSpan(
    SourceSpan block,
    int sourceStart,
    int sourceEnd,
  ) {
    if (sourceStart == block.startOffset && sourceEnd == block.endOffset) {
      return block;
    }
    return _runSpan(block, sourceStart, sourceEnd);
  }

  /// [_span] through the segment table [segs] of a range outside the copy
  /// segment the cursor holds (see [_mapRangeBySegments], which compiles
  /// into this call).
  @pragma('vm:never-inline')
  SourceSpan _mappedSpan(int start, int end, Int32List segs) {
    _countMappedSpan();
    _mapRangeBySegments(start, end, segs);
    return _runSpan(blockSpan, _mappedStart, _mappedEnd);
  }

  // The fields below are read only by a binding, a mapped span or the rarer
  // HTML constructs. They come after the fields the scan reads per
  // character or item, so those keep the field offsets one load or store
  // reaches. The int fields come first among them: the VM keeps an int
  // field unboxed only within the first 64 words of an instance, and a
  // boxed one makes each mapped span store a tagged value through the write
  // barrier. The references follow them.

  /// The base the codes of [_mapSegs] are relative to (see
  /// [TextSourceMap.base]). Read only while a table is bound.
  int _mapBase = 0;

  /// The segment table (see [TextSourceMap.segs]) of the text bound with
  /// one, while [_runBase] is -1. Read only while a table is bound.
  Int32List? _mapSegs;

  /// The offset in [_mapSegs] of the segment a lookup of a text position
  /// starts from: the first segment from [bindSourceMap] on, then the segment
  /// the latest lookup found, so the spans a scan makes in text order pass
  /// each segment once and a span a few segments away from the one before it
  /// takes a few steps.
  int _segCursor = 0;

  /// The text positions from [_segLo] to [_segHi] (exclusive) of the copy
  /// segment at [_segCursor], whose positions map to the source by adding
  /// [_segShift], so a range inside it maps without a lookup; no position
  /// when [_segHi] is 0, while the cursor's segment is synthesised. Read only
  /// while a table is bound.
  int _segLo = 0;
  int _segHi = 0;
  int _segShift = 0;

  /// The source start offset [_mapRange] computed last.
  int _mappedStart = 0;

  /// The source end offset [_mapRange] computed last.
  int _mappedEnd = 0;

  bool _noPiClose = false;
  bool _noCdataClose = false;

  /// [TextNode]s originally enclosed by a raw `<abbr>` element before
  /// sanitization unwrapped it, skipped by [_applyAbbreviations].
  Set<TextNode>? _noAbbrTextNodes;

  /// [TextNode]s a raw `<pre>` element encloses in the tree of a paired
  /// block, skipped by [_applyEmojiShortcodes]: the pairing maps a `<pre>` to
  /// a code block and keeps no tag of it.
  Set<TextNode>? _noEmojiTextNodes;

  /// Whether post-passes should record [TextNode] replacements into
  /// [_postPassReplacements], which keep an open-block [HtmlTree] and the
  /// inlines the document stream feeds for the block in step with the text.
  bool _trackPostPassReplacements = false;

  /// Whether [_recordPostPassReplacement] records what each replaced text
  /// stood for as typed ([typedInlineTextOf]).
  bool _recordTypedTexts = false;
  Map<TextNode, List<MarkdownInlineNode>>? _postPassReplacements;

  /// Reads raw tags in place under the options' profile, made when the
  /// first raw tag is read.
  late final HtmlTagCursor _tagCursor = HtmlTagCursor(
    htmlTokenProfileOf(options),
  );

  /// Sets [_mappedStart] and [_mappedEnd] to the source of the text range
  /// [start] to [end] (exclusive) through the segment table [segs]: the start
  /// maps by [TextSourceMap.sourceStartOf] and the end by
  /// [TextSourceMap.sourceEndOf], with one segment lookup when one segment
  /// holds the whole range; an empty range maps both ends to the start's
  /// source offset. A range inside the copy segment at [_segCursor] maps by
  /// [_segShift]; each other range looks its segments up from
  /// [_segCursor].
  @pragma('vm:prefer-inline')
  void _mapRange(int start, int end, Int32List segs) {
    _countMappedSpan();
    if (_inCursorSegment(start, end)) {
      _mapByCursorShift(start, end);
      return;
    }
    _mapRangeBySegments(start, end, segs);
  }

  /// [_mapRange] of a range outside the copy segment at [_segCursor]: the
  /// segment holding [start] becomes the cursor's, and a range inside it
  /// when it is a copy segment maps by [_segShift]. Otherwise the end maps
  /// through the segment holding its last unit, which one walk from the
  /// start's segment finds and makes the cursor's.
  @pragma('vm:prefer-inline')
  void _mapRangeBySegments(int start, int end, Int32List segs) {
    final int seg = _segmentAt(start, segs);
    if (_inCursorSegment(start, end)) {
      _mapByCursorShift(start, end);
      return;
    }
    final int base = _mapBase;
    final int sourceStart = TextSourceMap.sourceStartInTable(
      base,
      segs,
      seg,
      start,
    );
    _mappedStart = sourceStart;
    _mappedEnd = end == start
        ? sourceStart
        : TextSourceMap.sourceEndThroughInTable(
            base,
            segs,
            _segmentAt(end - 1, segs),
            end,
          );
  }

  /// The offset in the segment table [segs] of the segment holding text
  /// position [p], looked up from [_segCursor] (see
  /// [TextSourceMap.segmentFrom]); the segment found becomes the cursor's,
  /// with [_segLo], [_segHi] and [_segShift] set for it.
  @pragma('vm:prefer-inline')
  int _segmentAt(int p, Int32List segs) {
    final int seg = TextSourceMap.segmentFrom(segs, _segCursor, p);
    _setSegmentCursor(segs, seg);
    return seg;
  }

  /// Makes the segment at offset [seg] of the segment table [segs] the
  /// cursor's, with [_segLo], [_segHi] and [_segShift] set for it when it is
  /// a copy segment and [_segHi] 0 when it is synthesised.
  @pragma('vm:prefer-inline')
  void _setSegmentCursor(Int32List segs, int seg) {
    _segCursor = seg;
    if (TextSourceMap.isCopyInTable(segs, seg)) {
      _segLo = TextSourceMap.segmentStartInTable(segs, seg);
      _segHi = TextSourceMap.segmentEndInTable(segs, seg);
      _segShift = TextSourceMap.copyShiftInTable(_mapBase, segs, seg);
    } else {
      _segHi = 0;
    }
  }

  /// Whether the text range [start] to [end] (exclusive) lies inside the copy
  /// segment at [_segCursor], so that adding [_segShift] maps both ends.
  @pragma('vm:prefer-inline')
  bool _inCursorSegment(int start, int end) =>
      start >= _segLo && start < _segHi && end <= _segHi;

  /// Sets [_mappedStart] and [_mappedEnd] to the source of the text range
  /// [start] to [end] (exclusive) inside the copy segment at [_segCursor]
  /// (see [_inCursorSegment]): each end plus [_segShift].
  @pragma('vm:prefer-inline')
  void _mapByCursorShift(int start, int end) {
    final int shift = _segShift;
    _mappedStart = _runOffset(shift, start);
    _mappedEnd = _runOffset(shift, end);
  }

  /// Sets [_mappedStart] and [_mappedEnd] to the source of the text range
  /// [start] to [end] (exclusive) through the bound map, the offsets [_span]
  /// gives that range, without making a span.
  void _mapSourceRange(int start, int end) {
    final int runBase = _runBase;
    if (runBase >= 0) {
      _mappedStart = _runOffset(runBase, start);
      _mappedEnd = _runOffset(runBase, end);
      return;
    }
    _mapRange(start, end, _mapSegs!);
  }

  /// The span of the whole of a text of [len] code units (`len > 0`) with
  /// the segment table [segs] and the base [mapBase], on [block]'s lines, or
  /// [block] itself when that span covers the same source; the [_span] of 0
  /// to [len] of the scanner bound to that map, made with no binding and no
  /// cursor. Its start maps through the first segment, which holds position
  /// 0, and its end by [TextSourceMap.sourceEndFromLastInTable].
  @pragma('vm:prefer-inline')
  static SourceSpan _wholeTextSpanOrBlockSpanIn(
    SourceSpan block,
    int mapBase,
    Int32List segs,
    int len,
  ) {
    assert(len > 0);
    assert(TextSourceMap.segmentFrom(segs, 0, 0) == 0);
    _countMappedSpan();
    return _runSpanOrBlockSpan(
      block,
      TextSourceMap.sourceStartInTable(mapBase, segs, 0, 0),
      TextSourceMap.sourceEndFromLastInTable(mapBase, segs, len),
    );
  }

  int _appendActiveItem(_InlineItem item) {
    final int idx = _items.length;
    item.prevActive = _activeTail;
    item.nextActive = -1;
    _items.add(item);
    if (_activeTail != -1) {
      _items[_activeTail].nextActive = idx;
    } else {
      _activeHead = idx;
    }
    _activeTail = idx;
    return idx;
  }

  void _popActiveTail() {
    if (_activeTail == -1) {
      return;
    }
    final int prev = _items[_activeTail].prevActive;
    _items[_activeTail].prevActive = -1;
    _items[_activeTail].nextActive = -1;
    if (prev != -1) {
      _items[prev].nextActive = -1;
      _activeTail = prev;
    } else {
      _activeHead = -1;
      _activeTail = -1;
    }
  }

  void _appendDelimiter(_InlineItem item) {
    final int itemIdx = _appendActiveItem(item);
    final int dPos = _delimiterIndices.length;
    _delimiterIndices.add(itemIdx);
    _prevDelim.add(_delimTail);
    _nextDelim.add(-1);
    if (_delimTail != -1) {
      _nextDelim[_delimTail] = dPos;
    } else {
      _delimHead = dPos;
    }
    _delimTail = dPos;
  }

  void _unlinkDelim(int dPos) {
    final int p = _prevDelim[dPos];
    final int n = _nextDelim[dPos];
    if (p != -1) {
      _nextDelim[p] = n;
    } else {
      _delimHead = n;
    }
    if (n != -1) {
      _prevDelim[n] = p;
    } else {
      _delimTail = p;
    }
    _prevDelim[dPos] = -1;
    _nextDelim[dPos] = -1;
  }

  List<MarkdownInlineNode> parse({
    int firstStructPos = 0,
    bool sawAutolinkCandidate = false,
    bool sawEmojiColon = false,
    bool sawSmartPunct = false,
  }) {
    final int len = input.length;
    final Uint8List lut = resolver.structuralLut;
    int pos = 0;
    if (firstStructPos > 0) {
      // Only the resolver's pre-scan passes a leading plain run, and it
      // returns before the scan when the budget is spent and takes tokens
      // only within it, so this run's token always fits the budget.
      resolver._totalTokens++;
      assert(resolver._totalTokens <= budgets.maxTokens);
      _sawAutolinkCandidate = sawAutolinkCandidate;
      _sawEmojiColon = sawEmojiColon;
      _sawSmartPunct = sawSmartPunct;
      _appendText(
        input.substring(0, firstStructPos),
        _span(0, firstStructPos),
        0,
        firstStructPos,
      );
      pos = firstStructPos;
    }

    while (pos < len) {
      resolver._totalTokens++;
      if (resolver._totalTokens > budgets.maxTokens) {
        resolver._budgetTruncated = true;
        resolver._noteFlag(resolutionRefusedFlag);
        _appendText(input.substring(pos), _span(pos, len), pos, len);
        break;
      }

      final int cu = input.codeUnitAt(pos);
      if (cu >= 128 || lut[cu] != 1) {
        pos = _scanPlainText(pos);
        continue;
      }

      switch (cu) {
        case 0x0A: // '\n'
          pos = _handleNewline(pos);
        case 0x5C: // '\\'
          pos = _handleBackslash(pos);
        case 0x60: // '`'
          pos = _handleBackticks(pos);
        case 0x26: // '&'
          pos = _handleEntity(pos);
        case 0x3C: // '<'
          pos = _handleOpenAngle(pos);
        case 0x5B: // '['
          pos = _handleOpenBracket(pos, isImage: false);
        case 0x21: // '!'
          pos = _tryHandleBang(pos, len);
        case 0x5D: // ']'
          pos = _handleCloseBracket(pos);
        case 0x2A: // '*'
        case 0x5F: // '_'
          pos = _handleDelimiterRun(pos, cu);
        case 0x7E: // '~'
          pos = _handleDelimiterRun(pos, cu);
        case 0x3D: // '='
          if (pos + 1 < len && input.codeUnitAt(pos + 1) == 0x3D) {
            pos = _handleDelimiterRun(pos, cu);
          } else {
            _appendText('=', _span(pos, pos + 1), pos, pos + 1);
            pos++;
          }
        case 0x5E: // '^'
          pos = _handleDelimiterRun(pos, cu);
        case 0x24: // '$'
          pos = _handleInlineMath(pos);
        default:
          pos = _scanPlainText(pos);
      }
    }
    _unscannedFrom = -1;

    if (_needsMathWalk) {
      _resolveGithubMathInActiveList();
    }

    if (_delimHead != -1 && _sawClosingDelim) {
      _processEmphasis(
        bottomDelimPos: -1,
        firstCandidateDelimPos: _delimHead,
        maxAllowedDepth: budgets.maxNestingDepth,
      );
    }

    final bool runHtmlPairing = options.resolveHtml && _sawRawHtmlInline;
    final bool runAutolinks = options.gfmAutolinks && _sawAutolinkCandidate;
    final bool runEmoji = options.emoji && _sawEmojiColon;
    final bool runSmart = options.smartPunctuation && _sawSmartPunct;
    final bool runAbbr =
        options.abbreviations && resolver.abbreviations.isNotEmpty;
    if (!runHtmlPairing &&
        !runAutolinks &&
        !runEmoji &&
        !runSmart &&
        !runAbbr) {
      return _collectActiveSliceCoalesced(_activeHead, -1, freezeResult: true);
    }

    return _finishPostPasses(
      _collectActiveSliceCoalesced(_activeHead, -1, freezeResult: false),
      runHtmlPairing: runHtmlPairing,
      runAutolinks: runAutolinks,
      runEmoji: runEmoji,
      runSmart: runSmart,
      runAbbr: runAbbr,
    );
  }

  @pragma('vm:never-inline')
  int _tryHandleBang(int pos, int len) {
    if (pos + 1 < len && input.codeUnitAt(pos + 1) == 0x5B) {
      resolver._leafSawOpenBracket = true;
      final ResolutionRecorder? recorder = _recorder;
      if (options.footnotes &&
          (resolver.rawFootnotes.isNotEmpty || recorder != null) &&
          pos + 3 < len &&
          input.codeUnitAt(pos + 2) == 0x5E) {
        final int closeFn = _findFootnoteClose(pos + 3);
        if (closeFn != -1) {
          final String key = resolver._footnoteKey(
            input.substring(pos + 3, closeFn),
          );
          final bool defined = resolver.rawFootnotes.containsKey(key);
          if (recorder != null) {
            final int offset = _span(pos + 1, closeFn + 1).startOffset;
            recorder.add(
              defined
                  ? FootnoteCitationRead.bang(key, offset)
                  : FootnoteCitationRead.miss(FootnoteGate.bang, key, offset),
            );
          }
          if (defined) {
            _appendText('!', _span(pos, pos + 1), pos, pos + 1);
            return pos + 1;
          }
        }
      }
      return _handleOpenBracket(pos, isImage: true);
    }
    _appendText('!', _span(pos, pos + 1), pos, pos + 1);
    return pos + 1;
  }

  /// Runs the post passes the flags name over [nodes] and coalesces adjacent
  /// text. A node a pass cuts from a text node spans the source of its
  /// slice, read through the text node's recorded runs (see [_cutText]), and
  /// a text node a pass rewrites keeps the span of the node it came from, so
  /// the passes read no bound map or block span, and a fast path of
  /// [_InlineResolver._parseInlineText] runs them on a scanner it resets
  /// before it records the runs of the nodes it makes.
  @pragma('vm:never-inline')
  List<MarkdownInlineNode> _finishPostPasses(
    List<MarkdownInlineNode> nodes, {
    required bool runHtmlPairing,
    required bool runAutolinks,
    required bool runEmoji,
    required bool runSmart,
    required bool runAbbr,
  }) {
    if (!runSmart) {
      // No walk reads the escaped smart punctuation a look-ahead kept.
      _smartLiterals = null;
    }
    HtmlTree? openBlockTree;
    final List<MarkdownInlineNode> unpaired = nodes;
    if (runHtmlPairing) {
      resolver._sc.sawRawInlineHtml = true;
      final OpenBlockInlineResolution resolved = resolveOpenBlockInlines(
        nodes,
        containerTagId: resolver._sc.openBlockTagId,
        blockSpan: blockSpan,
        options: options,
        controlFree: resolver._controlFree,
        trackAbbrSuppression: runAbbr,
        trackEmojiSuppression: runEmoji,
        inheritedListAncestry: resolver._nestsLists
            ? resolver._sc.activeListAncestry
            : ListAncestry.none,
        wrapsRootImages: resolver._sc.openBlockAtTopLevel,
        onStep: _countInlineHtmlPairingSteps,
      );
      nodes = resolved.inlines;
      openBlockTree = resolved.tree;
      _noAbbrTextNodes = resolved.noAbbrTextNodes;
      _noEmojiTextNodes = resolved.noEmojiTextNodes;
      // The pairing may drop or unwrap raw tags, joining the text around
      // them.
      _recorder?.flags |= resolutionDecodedFlag;
      _trackPostPassReplacements =
          runAutolinks || runEmoji || runSmart || runAbbr;
    }
    // Only the abbreviation pass cuts text after the autolink pass, so the
    // runs of the nodes the passes before it make are kept for it alone.
    _runsReadLater = runAbbr;
    if (runAutolinks) {
      nodes = _applyGfmAutolinks(nodes);
    }
    final _SpanContext sc = resolver._sc;
    // A raw heading's slug reads the text of every block it holds as typed.
    _recordTypedTexts =
        (runEmoji || runSmart) &&
        options.resolveHtml &&
        options.headingSlugs &&
        options.headingSlugStyle == MarkdownSlugStyle.github;
    if (sc.keepHeadingSlugSource && (runEmoji || runSmart)) {
      sc.headingSlugSource = nodes;
    }
    if (runEmoji) {
      nodes = _applyEmojiShortcodes(nodes);
    }
    if (runSmart) {
      nodes = _applySmartPunctuation(nodes);
      _smartLiterals = null;
    }
    if (runAbbr) {
      _runsReadLater = false;
      nodes = _applyAbbreviations(nodes);
    }
    _recordTypedTexts = false;
    final Map<TextNode, List<MarkdownInlineNode>>? replacements =
        _postPassReplacements;
    if (replacements != null &&
        openBlockTree != null &&
        sc.captureOpenBlockTree) {
      syncOpenBlockHtmlTree(openBlockTree, replacements);
    }
    _trackPostPassReplacements = false;
    _postPassReplacements = null;
    _noAbbrTextNodes = null;
    _noEmojiTextNodes = null;
    if (resolver._sc.captureOpenBlockTree) {
      resolver._sc.lastOpenBlockTree = openBlockTree;
    }
    final List<MarkdownInlineNode> out = _coalesceTextNodes(nodes);
    return runHtmlPairing
        ? freezeFedInlines(
            out,
            replacements == null
                ? unpaired
                : _withPostPassReplacements(unpaired, replacements),
          )
        : freezeFreshList(out);
  }

  int _scanPlainText(int start) {
    final int len = input.length;
    final Uint8List lut = resolver.structuralLut;
    int i = start;
    while (i < len) {
      final int cu = input.codeUnitAt(i);
      if (cu < 128) {
        final int cls = lut[cu];
        if (cls == 0) {
          i++;
          continue;
        }
        if (cls == 1) {
          if (cu == 0x3D && !(i + 1 < len && input.codeUnitAt(i + 1) == 0x3D)) {
            i++;
            continue;
          }
          if (cu == 0x26) {
            if (i + 2 >= len) {
              i++;
              continue;
            }
            final int next = input.codeUnitAt(i + 1);
            if (next != 0x23 &&
                !((next >= 0x41 && next <= 0x5A) ||
                    (next >= 0x61 && next <= 0x7A))) {
              i++;
              continue;
            }
          }
          if (i > start) {
            break;
          }
        } else {
          if (cu == 0x40) {
            _sawAutolinkCandidate = true;
          } else if (cu == 0x3A) {
            if (i + 2 < len &&
                input.codeUnitAt(i + 1) == 0x2F &&
                input.codeUnitAt(i + 2) == 0x2F) {
              _sawAutolinkCandidate = true;
            } else if (!_sawEmojiColon &&
                _hasEmojiShortcodeCandidate(input, i, len)) {
              _sawEmojiColon = true;
            }
          } else if (cu == 0x2E) {
            if (!_sawAutolinkCandidate &&
                i >= 3 &&
                _matchesWwwPrefixBeforeDot(input, i)) {
              _sawAutolinkCandidate = true;
            }
            if (!_sawSmartPunct &&
                i + 2 < len &&
                input.codeUnitAt(i + 1) == 0x2E &&
                input.codeUnitAt(i + 2) == 0x2E) {
              _sawSmartPunct = true;
            }
          } else if (cu == 0x22 || cu == 0x27) {
            _sawSmartPunct = true;
          } else if (cu == 0x2D) {
            if (!_sawSmartPunct &&
                i + 1 < len &&
                input.codeUnitAt(i + 1) == 0x2D) {
              _sawSmartPunct = true;
            }
          }
        }
      }
      i++;
    }
    _appendText(input.substring(start, i), _span(start, i), start, i);
    return i;
  }

  /// The inline math leaf for [latex] over [span]; [latex] takes the final
  /// text pass ([_InlineResolver._finalText]) like every other leaf, and
  /// keeps its length, so [span] still covers it.
  MathInlineNode _mathLeaf(String latex, SourceSpan span) =>
      MathInlineNode(resolver._finalText(latex), span: span);

  /// Appends the text node of [text], a copy of the text positions
  /// [textStart] to [textEnd] (exclusive), whose source is [span]. Where
  /// that stretch does not copy its source (an unescaped pipe of a table
  /// cell, or a line end and the prefix after it), records its runs (see
  /// [_noteTableRuns]).
  void _appendText(String text, SourceSpan span, int textStart, int textEnd) {
    if (text.isEmpty) {
      return;
    }
    final TextNode node = TextNode(resolver._finalText(text), span: span);
    _noteTableRuns(node, textStart, textEnd);
    _appendActiveItem(
      _InlineItem.node(node, textStart: textStart, textEnd: textEnd),
    );
  }

  /// Appends the text node of [text], decoded from the text positions
  /// [textStart] to [textEnd] (exclusive), whose source is [span]: an escape
  /// or a character reference, recorded as one run. Under
  /// `smartPunctuation`, an item whose text holds a `'`, `"`, `-` or `.` is
  /// kept as written ([_smartLiteralItems]); its own item holds nothing else
  /// that smart punctuation could rewrite.
  void _appendDecodedText(
    String text,
    SourceSpan span,
    int textStart,
    int textEnd,
  ) {
    final TextNode node = TextNode(resolver._finalText(text), span: span);
    _recordWholeRun(node);
    _recorder?.flags |= resolutionDecodedFlag;
    final _InlineItem item = _InlineItem.node(
      node,
      textStart: textStart,
      textEnd: textEnd,
    );
    if (options.smartPunctuation && _holdsSmartPunctuation(text)) {
      (_smartLiteralItems ??= Set<_InlineItem>.identity()).add(item);
    }
    _appendActiveItem(item);
  }

  /// Whether [text] holds a `'`, `"`, `-` or `.`.
  static bool _holdsSmartPunctuation(String text) {
    for (int i = 0; i < text.length; i++) {
      final int cu = text.codeUnitAt(i);
      if (cu == 0x22 || cu == 0x27 || cu == 0x2D || cu == 0x2E) {
        return true;
      }
    }
    return false;
  }

  int _handleNewline(int pos) {
    int trailingSpaces = 0;
    int cur = _activeTail;
    while (cur != -1) {
      final _InlineItem item = _items[cur];
      if (!item.isText || item.isDelimiter || item.isBracket) {
        break;
      }
      final MarkdownInlineNode? rawNode = item._node;
      if (rawNode is! TextNode) {
        break;
      }
      final String text = rawNode.text;
      int k = text.length - 1;
      while (k >= 0 && text.codeUnitAt(k) == 0x20) {
        trailingSpaces++;
        k--;
      }
      if (k >= 0) {
        if (k + 1 < text.length) {
          item._node = _cutText(rawNode, _runReaderOf(rawNode), 0, k + 1, true);
        }
        break;
      }
      _popActiveTail();
      cur = _activeTail;
    }
    _appendActiveItem(
      _InlineItem.node(
        trailingSpaces >= 2
            ? HardBreakNode(span: _span(pos, pos + 1))
            : SoftBreakNode(span: _span(pos, pos + 1)),
        textStart: pos,
        textEnd: pos + 1,
      ),
    );
    return _skipLeadingSpacesAfterNewline(pos + 1);
  }

  int _skipLeadingSpacesAfterNewline(int pos) {
    int i = pos;
    while (i < input.length) {
      final int cu = input.codeUnitAt(i);
      if (cu == 0x20 || cu == 0x09) {
        i++;
      } else {
        break;
      }
    }
    return i;
  }

  int _handleBackslash(int pos) {
    if (pos + 1 >= input.length) {
      _appendText(r'\', _span(pos, pos + 1), pos, pos + 1);
      return pos + 1;
    }
    final int next = input.codeUnitAt(pos + 1);
    if (next == 0x0A) {
      _appendActiveItem(
        _InlineItem.node(
          HardBreakNode(span: _span(pos, pos + 2)),
          textStart: pos,
          textEnd: pos + 2,
        ),
      );
      return _skipLeadingSpacesAfterNewline(pos + 2);
    }
    if (next == 0x28 &&
        options.math &&
        options.mathSyntax.readsBackslashForms &&
        !_noClosingParenMath) {
      final int? end = _tryHandleParenInlineMath(pos);
      if (end != null) {
        return end;
      }
    }
    if (isAsciiPunctuation(next)) {
      // An escaped `'`, `"`, `-` or `.` is kept as written, so it is no
      // smart candidate.
      if (next == 0x3A) {
        _sawEmojiColon = true;
        _sawAutolinkCandidate = true;
      } else if (next == 0x40 || next == 0x2E) {
        _sawAutolinkCandidate = true;
      }
      _appendDecodedText(
        String.fromCharCode(next),
        _span(pos, pos + 2),
        pos,
        pos + 2,
      );
      return pos + 2;
    }
    _appendText(r'\', _span(pos, pos + 1), pos, pos + 1);
    return pos + 1;
  }

  int _handleBackticks(int pos) {
    int count = 0;
    int i = pos;
    final int len = input.length;
    while (i < len && input.codeUnitAt(i) == 0x60) {
      count++;
      i++;
    }
    if (_hasUnmatchedBackticks && _unmatchedBacktickLengths!.contains(count)) {
      _appendText(input.substring(pos, i), _span(pos, i), pos, i);
      return i;
    }
    if (count == 1) {
      final int closeStart = input.indexOf('`', i);
      if (closeStart == -1) {
        _hasUnmatchedBackticks = true;
        (_unmatchedBacktickLengths ??= <int>{}).add(1);
        _appendText('`', _span(pos, i), pos, i);
        return i;
      }
      if (closeStart + 1 >= len || input.codeUnitAt(closeStart + 1) != 0x60) {
        String raw = input.substring(i, closeStart);
        if (raw.contains('\n') ||
            (raw.length >= 2 &&
                raw.codeUnitAt(0) == 0x20 &&
                raw.codeUnitAt(raw.length - 1) == 0x20)) {
          raw = _InlineResolver._normalizeCodeSpanSpaces(raw);
        }
        _appendActiveItem(
          _InlineItem.node(
            CodeSpanNode(
              resolver._finalText(raw),
              span: _span(pos, closeStart + 1),
            ),
            textStart: pos,
            textEnd: closeStart + 1,
          ),
        );
        return closeStart + 1;
      }
    }
    return _handleMultiBackticks(pos, i, count);
  }

  @pragma('vm:never-inline')
  int _handleMultiBackticks(int pos, int i, int count) {
    final int len = input.length;
    int search = i;
    bool sawNewline = false;
    while (search < len) {
      final int sc = input.codeUnitAt(search);
      if (sc == 0x0A) {
        sawNewline = true;
        search++;
      } else if (sc == 0x60) {
        int closeCount = 0;
        final int closeStart = search;
        while (search < len && input.codeUnitAt(search) == 0x60) {
          closeCount++;
          search++;
        }
        if (closeCount == count) {
          String raw = input.substring(i, closeStart);
          if (sawNewline ||
              (raw.length >= 2 &&
                  raw.codeUnitAt(0) == 0x20 &&
                  raw.codeUnitAt(raw.length - 1) == 0x20)) {
            raw = _InlineResolver._normalizeCodeSpanSpaces(raw);
          }
          _appendActiveItem(
            _InlineItem.node(
              CodeSpanNode(resolver._finalText(raw), span: _span(pos, search)),
              textStart: pos,
              textEnd: search,
            ),
          );
          return search;
        }
      } else {
        search++;
      }
    }
    _hasUnmatchedBackticks = true;
    (_unmatchedBacktickLengths ??= <int>{}).add(count);
    _appendText(input.substring(pos, i), _span(pos, i), pos, i);
    return i;
  }

  int _handleEntity(int pos) {
    final ({String text, int nextIndex})? decoded = decodeCharacterReference(
      input,
      pos,
    );
    if (decoded != null) {
      // A reference is no smart candidate: a `'`, `"`, `-` or `.` it decodes
      // to is kept as written, and no other character is one.
      _sawAutolinkCandidate = true;
      _sawEmojiColon = true;
      _appendDecodedText(
        decoded.text,
        _span(pos, decoded.nextIndex),
        pos,
        decoded.nextIndex,
      );
      return decoded.nextIndex;
    }
    _appendText('&', _span(pos, pos + 1), pos, pos + 1);
    return pos + 1;
  }

  /// Reads the inline `\(` at [pos] under the engine closer rule: the first
  /// `\)` after it closes, a `\x` pair is skipped, and a `\(` met first or
  /// blank LaTeX means no closer, so the caller reads `\(` as an escape.
  ///
  /// Under [MarkdownMathSyntax.engine] a closer makes the math span and the
  /// scan resumes after it. Under [MarkdownMathSyntax.both] it appends a
  /// literal `(` item carrying the closer's offset, sets [_needsMathWalk]
  /// and resumes at the content, so the scan decides what lies inside and
  /// [_resolveParenMathInActiveList] pairs the two after the dollar walk.
  int? _tryHandleParenInlineMath(int pos) {
    int i = pos + 2;
    final int len = input.length;
    while (i < len) {
      final int cu = input.codeUnitAt(i);
      if (cu == 0x5C && i + 1 < len) {
        final int after = input.codeUnitAt(i + 1);
        if (after == 0x29) {
          _countParenMathScanSteps(i + 2 - pos);
          final String latex = input.substring(pos + 2, i).trim();
          if (latex.isEmpty) {
            return null;
          }
          if (options.mathSyntax.readsGithubForms) {
            final TextNode paren = TextNode('(', span: _span(pos, pos + 2));
            _recordWholeRun(paren);
            _recorder?.flags |= resolutionDecodedFlag;
            _appendActiveItem(
              _InlineItem.node(paren, textStart: pos, textEnd: pos + 2)
                ..delimChar = 0x28
                ..delimCount = i,
            );
            _needsMathWalk = true;
            return pos + 2;
          }
          _appendActiveItem(
            _InlineItem.node(
              _mathLeaf(latex, _span(pos, i + 2)),
              textStart: pos,
              textEnd: i + 2,
            ),
          );
          return i + 2;
        }
        if (after == 0x28) {
          _countParenMathScanSteps(i + 2 - pos);
          return null;
        }
        i += 2;
        continue;
      }
      i++;
    }
    _countParenMathScanSteps(len - pos);
    _noClosingParenMath = true;
    return null;
  }

  int _handleInlineMath(int pos) {
    if (resolver._mathWalk) {
      return _recordGithubDollarRun(pos);
    }
    if (_noValidClosingDollar ||
        pos + 1 >= input.length ||
        input.codeUnitAt(pos + 1) == 0x24) {
      _appendText(r'$', _span(pos, pos + 1), pos, pos + 1);
      return pos + 1;
    }
    final int nextCu = input.codeUnitAt(pos + 1);
    if (isAsciiWhitespace(nextCu)) {
      _appendText(r'$', _span(pos, pos + 1), pos, pos + 1);
      return pos + 1;
    }
    // Scan forward for closing `$`.
    int i = pos + 1;
    while (i < input.length) {
      final int cu = input.codeUnitAt(i);
      if (cu == 0x5C && i + 1 < input.length) {
        i += 2;
        continue;
      }
      if (cu == 0x24) {
        final bool precededBySpace = isAsciiWhitespace(input.codeUnitAt(i - 1));
        final bool followedByDigit =
            i + 1 < input.length && isAsciiDigit(input.codeUnitAt(i + 1));
        final bool isDoubleDollar =
            i + 1 < input.length && input.codeUnitAt(i + 1) == 0x24;
        if (!precededBySpace && !followedByDigit && !isDoubleDollar) {
          final String latex = input.substring(pos + 1, i);
          if (latex.isNotEmpty) {
            _appendActiveItem(
              _InlineItem.node(
                _mathLeaf(latex, _span(pos, i + 1)),
                textStart: pos,
                textEnd: i + 1,
              ),
            );
            return i + 1;
          }
        }
      }
      i++;
    }
    _noValidClosingDollar = true;
    _appendText(r'$', _span(pos, pos + 1), pos, pos + 1);
    return pos + 1;
  }

  /// Appends the maximal run of `$` at [pos] as literal text that carries its
  /// run length, for [_resolveGithubMathInActiveList].
  @pragma('vm:never-inline')
  int _recordGithubDollarRun(int pos) {
    final int len = input.length;
    int end = pos + 1;
    while (end < len && input.codeUnitAt(end) == 0x24) {
      end++;
    }
    final int count = end - pos;
    _needsMathWalk = true;
    _appendActiveItem(
      _InlineItem.node(
          TextNode(
            count == 1
                ? r'$'
                : (count == 2 ? r'$$' : input.substring(pos, end)),
            span: _span(pos, end),
          ),
          textStart: pos,
          textEnd: end,
        )
        ..delimChar = 0x24
        ..delimCount = count,
    );
    return end;
  }

  /// Records an unmatched `[^label]` citation and, under
  /// [MarkdownMathSyntax.github] or [MarkdownMathSyntax.both], its
  /// scanner-local start, so a citation that ends up inside a math span can
  /// be dropped again.
  @pragma('vm:never-inline')
  void _recordUndefinedFootnote(int fnStart, int fnEnd) {
    resolver._recordUndefinedFootnoteRef(this, fnStart, fnEnd);
    if (resolver._mathWalk) {
      (_ghUndefFnLocalStarts ??= <int>[]).add(fnStart);
    }
  }

  /// Whether the character at [idx] is a `$` that no backslash escapes.
  bool _isUnescapedDollarAt(int idx) {
    if (idx < 0 || input.codeUnitAt(idx) != 0x24) {
      return false;
    }
    final int backslashes = countPrecedingBackslashes(input, idx);
    _countInlineRuleSteps(backslashes + 1);
    return (backslashes & 1) == 0;
  }

  /// Whether math cannot span [item]: it is a resolved construct that GitHub
  /// renders outside its math pass.
  bool _isGithubMathBarrier(_InlineItem item) {
    final MarkdownInlineNode? node = item._node;
    return node is CodeSpanNode ||
        node is LinkNode ||
        node is ImageNode ||
        node is AnchorInlineNode ||
        node is RawHtmlInlineNode ||
        node is InlineBreakNode ||
        node is PictureInlineNode ||
        node is KbdInlineNode ||
        node is FootnoteRefNode ||
        node is MathInlineNode;
  }

  /// Whether an HTML `<a>` element is open after [node], given whether one
  /// was open before it.
  bool _updateHtmlAnchorState(MarkdownInlineNode? node, bool inHtmlAnchor) {
    if (node is LinkNode || node is AnchorInlineNode) {
      return false;
    }
    if (node is RawHtmlInlineNode) {
      final String html = node.html;
      if (html.length >= 3 &&
          (html.codeUnitAt(1) | 0x20) == 0x61 &&
          (html.codeUnitAt(2) == 0x3E ||
              html.codeUnitAt(2) == 0x2F ||
              isHtmlAsciiWhitespace(html.codeUnitAt(2)))) {
        return true;
      }
      if (html.length >= 4 &&
          html.codeUnitAt(1) == 0x2F &&
          (html.codeUnitAt(2) | 0x20) == 0x61 &&
          (html.codeUnitAt(3) == 0x3E ||
              isHtmlAsciiWhitespace(html.codeUnitAt(3)))) {
        return false;
      }
    }
    return inHtmlAnchor;
  }

  /// Whether the item at [idx] is the `$` of a `` $`...`$ `` span: a lone `$`
  /// directly followed by a single-backtick code span and a lone `$`.
  bool _isBacktickMathOpener(int idx) {
    final _InlineItem d = _items[idx];
    if (d.delimChar != 0x24 || d.delimCount != 1) {
      return false;
    }
    final int cIdx = d.nextActive;
    if (cIdx == -1) {
      return false;
    }
    final _InlineItem c = _items[cIdx];
    final MarkdownInlineNode? code = c._node;
    if (code is! CodeSpanNode ||
        d.textEnd != c.textStart ||
        c.textEnd - c.textStart < 3 ||
        input.codeUnitAt(c.textStart + 1) == 0x60 ||
        code.literal.trim().isEmpty) {
      return false;
    }
    final int eIdx = c.nextActive;
    if (eIdx == -1) {
      return false;
    }
    final _InlineItem e = _items[eIdx];
    return e.delimChar == 0x24 &&
        e.delimCount == 1 &&
        c.textEnd == e.textStart &&
        !_isUnescapedDollarAt(d.textStart - 1);
  }

  /// Replaces the active items `[firstIdx .. lastIdx]` with one item holding
  /// [node], deactivating the emphasis delimiters among them, and returns the
  /// new item's index.
  int _spliceActive(
    int firstIdx,
    int lastIdx,
    MarkdownInlineNode node,
    int textStart,
    int textEnd,
  ) {
    final int prev = _items[firstIdx].prevActive;
    final int next = _items[lastIdx].nextActive;
    int m = firstIdx;
    while (m != next) {
      _countInlineRuleSteps();
      final _InlineItem mid = _items[m];
      if (mid.isDelimiter) {
        mid.isDelimiter = false;
        mid.delimCount = 0;
      }
      m = mid.nextActive;
    }
    final int idx = _items.length;
    _items.add(
      _InlineItem.node(node, textStart: textStart, textEnd: textEnd)
        ..prevActive = prev
        ..nextActive = next,
    );
    if (prev != -1) {
      _items[prev].nextActive = idx;
    } else {
      _activeHead = idx;
    }
    if (next != -1) {
      _items[next].prevActive = idx;
    } else {
      _activeTail = idx;
    }
    return idx;
  }

  /// Resolves GitHub math over the active item list in one forward walk,
  /// after the scan has decided every bracket, link, code span and HTML tag,
  /// then, under [MarkdownMathSyntax.both], pairs the deferred `\(` items
  /// with [_resolveParenMathInActiveList].
  void _resolveGithubMathInActiveList() {
    List<int>? intervals;
    bool inHtmlAnchor = false;
    int cur = _activeHead;
    while (cur != -1) {
      _countInlineRuleSteps();
      final _InlineItem item = _items[cur];
      if (_isGithubMathBarrier(item)) {
        inHtmlAnchor = _updateHtmlAnchorState(item._node, inHtmlAnchor);
        cur = item.nextActive;
        continue;
      }
      if (inHtmlAnchor || item.delimChar != 0x24) {
        cur = item.nextActive;
        continue;
      }
      final int dStart = item.textStart;
      final int dEnd = item.textEnd;
      final int dCount = item.delimCount;

      if (_isBacktickMathOpener(cur)) {
        final int cIdx = item.nextActive;
        final int eIdx = _items[cIdx].nextActive;
        final int eEnd = _items[eIdx].textEnd;
        final CodeSpanNode code = _items[cIdx]._node! as CodeSpanNode;
        final int mathIdx = _spliceActive(
          cur,
          eIdx,
          _mathLeaf(code.literal, _span(dStart, eEnd)),
          dStart,
          eEnd,
        );
        cur = _items[mathIdx].nextActive;
        continue;
      }

      if (dCount >= 3 || _isUnescapedDollarAt(dStart - 1)) {
        cur = item.nextActive;
        continue;
      }

      if (dCount == 2) {
        int scanIdx = item.nextActive;
        int matched = -1;
        while (scanIdx != -1) {
          _countInlineRuleSteps();
          final _InlineItem s = _items[scanIdx];
          if (_isGithubMathBarrier(s) || _isBacktickMathOpener(scanIdx)) {
            break;
          }
          if (s.delimChar == 0x24 && s.delimCount == 2) {
            final int cStart = s.textStart;
            if (input.substring(dEnd, cStart).trim().isNotEmpty) {
              matched = scanIdx;
            }
            break;
          }
          scanIdx = s.nextActive;
        }
        if (matched != -1) {
          final _InlineItem matchedItem = _items[matched];
          final int cStart = matchedItem.textStart;
          final int cEnd = matchedItem.textEnd;
          final int mathIdx = _spliceActive(
            cur,
            matched,
            _mathLeaf(input.substring(dEnd, cStart), _span(dStart, cEnd)),
            dStart,
            cEnd,
          );
          if (_ghUndefFnLocalStarts != null) {
            (intervals ??= <int>[]).addAll(<int>[dStart, cEnd]);
          }
          cur = _items[mathIdx].nextActive;
          continue;
        }
        cur = item.nextActive;
        continue;
      }

      // A single `$`: tight on its opening side, and after a non-word.
      if (isGithubSingleDollarOpenerValid(input, dStart, dEnd)) {
        bool resolved = false;
        int scanIdx = item.nextActive;
        while (scanIdx != -1) {
          _countInlineRuleSteps();
          final _InlineItem s = _items[scanIdx];
          final MarkdownInlineNode? sNode = s._node;
          if (_isGithubMathBarrier(s) ||
              sNode is SoftBreakNode ||
              sNode is HardBreakNode ||
              _isBacktickMathOpener(scanIdx)) {
            break;
          }
          if (s.delimChar == 0x24) {
            final int cStart = s.textStart;
            final int cEnd = s.textEnd;
            if (isGithubSingleDollarCloserAfterValid(input, cStart) &&
                cStart > dEnd) {
              final int cCount = s.delimCount;
              final int closeIdx = scanIdx;
              final int mathIdx = _spliceActive(
                cur,
                closeIdx,
                _mathLeaf(
                  input.substring(dEnd, cStart),
                  _span(dStart, cStart + 1),
                ),
                dStart,
                cStart + 1,
              );
              if (_ghUndefFnLocalStarts != null) {
                (intervals ??= <int>[]).addAll(<int>[dStart, cStart + 1]);
              }
              if (cCount == 1) {
                cur = _items[mathIdx].nextActive;
              } else {
                final int remIdx = _items.length;
                final int next = _items[mathIdx].nextActive;
                _items.add(
                  _InlineItem.node(
                      TextNode(
                        cCount == 2 ? r'$' : input.substring(cStart + 1, cEnd),
                        span: _span(cStart + 1, cEnd),
                      ),
                      textStart: cStart + 1,
                      textEnd: cEnd,
                    )
                    ..delimChar = 0x24
                    ..delimCount = cCount - 1
                    ..prevActive = mathIdx
                    ..nextActive = next,
                );
                _items[mathIdx].nextActive = remIdx;
                if (next != -1) {
                  _items[next].prevActive = remIdx;
                } else {
                  _activeTail = remIdx;
                }
                cur = remIdx;
              }
              resolved = true;
            }
            break;
          }
          scanIdx = s.nextActive;
        }
        if (resolved) {
          continue;
        }
      }
      cur = item.nextActive;
    }

    if (options.mathSyntax.readsBackslashForms) {
      intervals = _resolveParenMathInActiveList(intervals);
    }

    final List<int>? math = intervals;
    final List<int>? starts = _ghUndefFnLocalStarts;
    if (math != null && starts != null) {
      final List<MarkdownFootnoteReference> refs =
          resolver._sc._undefinedFootnoteRefs!;
      final int first = refs.length - starts.length;
      int write = first;
      int iv = 0;
      for (int r = 0; r < starts.length; r++) {
        _countInlineRuleSteps();
        final int at = starts[r];
        while (iv < math.length && math[iv + 1] <= at) {
          iv += 2;
        }
        if (iv >= math.length || math[iv] > at) {
          refs[write++] = refs[first + r];
        }
      }
      refs.length = write;
    }
  }

  /// Pairs each deferred `\(` item with the `\)` its engine closer rule
  /// found, in one forward walk of the active list after the dollar walk.
  ///
  /// A pair forms only when no math barrier ([_isGithubMathBarrier], which
  /// includes the dollar walk's spans) lies between the two, the `\(` is
  /// outside an open HTML `<a>` element, and the active item at the `\)`
  /// covers exactly those two code units: a token-budget tail that starts at
  /// the `\)` and runs past it does not pair. Returns the source ranges of
  /// [dollarIntervals] and of the new spans merged in source order, when
  /// citations are tracked.
  List<int>? _resolveParenMathInActiveList(List<int>? dollarIntervals) {
    List<int>? parens;
    bool inHtmlAnchor = false;
    int cur = _activeHead;
    while (cur != -1) {
      _countInlineRuleSteps();
      final _InlineItem item = _items[cur];
      if (_isGithubMathBarrier(item)) {
        inHtmlAnchor = _updateHtmlAnchorState(item._node, inHtmlAnchor);
        cur = item.nextActive;
        continue;
      }
      if (inHtmlAnchor || item.delimChar != 0x28) {
        cur = item.nextActive;
        continue;
      }
      final int open = item.textStart;
      final int close = item.parenCloseOffset;
      bool blocked = false;
      int scanIdx = item.nextActive;
      while (scanIdx != -1) {
        final _InlineItem s = _items[scanIdx];
        if (s.textStart >= close) {
          break;
        }
        _countInlineRuleSteps();
        if (_isGithubMathBarrier(s)) {
          blocked = true;
          break;
        }
        scanIdx = s.nextActive;
      }
      if (!blocked && scanIdx != -1) {
        final _InlineItem closer = _items[scanIdx];
        if (closer.textStart == close && closer.textEnd == close + 2) {
          final int mathIdx = _spliceActive(
            cur,
            scanIdx,
            _mathLeaf(
              input.substring(open + 2, close).trim(),
              _span(open, closer.textEnd),
            ),
            open,
            closer.textEnd,
          );
          if (_ghUndefFnLocalStarts != null) {
            (parens ??= <int>[]).addAll(<int>[open, closer.textEnd]);
          }
          cur = _items[mathIdx].nextActive;
          continue;
        }
      }
      cur = item.nextActive;
    }
    if (parens == null) {
      return dollarIntervals;
    }
    if (dollarIntervals == null) {
      return parens;
    }
    final List<int> merged = <int>[];
    int d = 0;
    int p = 0;
    while (d < dollarIntervals.length || p < parens.length) {
      _countInlineRuleSteps();
      if (p >= parens.length ||
          (d < dollarIntervals.length && dollarIntervals[d] < parens[p])) {
        merged
          ..add(dollarIntervals[d])
          ..add(dollarIntervals[d + 1]);
        d += 2;
      } else {
        merged
          ..add(parens[p])
          ..add(parens[p + 1]);
        p += 2;
      }
    }
    return merged;
  }

  /// Whether the decoded inline content between [opener] and the closing item
  /// at [closerItemIdx] holds whitespace or a line break.
  bool _activeRangeHasWhitespace(_InlineItem opener, int closerItemIdx) {
    _countInlineRuleSteps();
    final int startOff = opener.textEnd;
    final int endOff = _items[closerItemIdx].textStart;
    if (_lastWsOffset >= startOff && _lastWsOffset < endOff) {
      return true;
    }
    int cur = opener.nextActive;
    while (cur != -1 && cur != closerItemIdx) {
      _countInlineRuleSteps();
      final _InlineItem item = _items[cur];
      final MarkdownInlineNode? node = item._node;
      if (node != null && _nodeHasDecodedWhitespace(node, item.textStart)) {
        return true;
      }
      cur = item.nextActive;
    }
    return false;
  }

  bool _stringHasWhitespace(String s, int itemStart) {
    final int n = s.length;
    for (int k = 0; k < n; k++) {
      final int cu = s.codeUnitAt(k);
      if (cu == 0x20 ||
          (cu >= 0x09 && cu <= 0x0D) ||
          (cu >= 0x80 && isUnicodeWhitespace(codePointAt(s, k)))) {
        _countInlineRuleSteps(k + 1);
        _lastWsOffset = itemStart;
        return true;
      }
    }
    _countInlineRuleSteps(n);
    return false;
  }

  bool _childrenHaveWhitespace(
    List<MarkdownInlineNode> children,
    int itemStart,
  ) {
    for (int i = 0; i < children.length; i++) {
      if (_nodeHasDecodedWhitespace(children[i], itemStart)) {
        return true;
      }
    }
    return false;
  }

  /// Whether [node]'s decoded inline content holds whitespace or a line break,
  /// recording [itemStart], the text start of the active item that holds
  /// [node], in [_lastWsOffset] when it does. A subscript or superscript in
  /// [_whitespaceFreeScripts] answers without reading its children; no other
  /// node is looked up there.
  bool _nodeHasDecodedWhitespace(MarkdownInlineNode node, int itemStart) {
    _countInlineRuleSteps();
    switch (node) {
      case SoftBreakNode() || HardBreakNode() || InlineBreakNode():
        _lastWsOffset = itemStart;
        return true;
      case TextNode(:final String text):
        return _stringHasWhitespace(text, itemStart);
      case CodeSpanNode(:final String literal):
        return _stringHasWhitespace(literal, itemStart);
      case MathInlineNode(:final String latex):
        return _stringHasWhitespace(latex, itemStart);
      case ImageNode(:final String alt):
        return _stringHasWhitespace(alt, itemStart);
      case PictureInlineNode(:final String alt):
        return _stringHasWhitespace(alt, itemStart);
      case RawHtmlInlineNode() || AnchorInlineNode() || FootnoteRefNode():
        return false;
      case EmphasisNode(:final List<MarkdownInlineNode> children):
        return _childrenHaveWhitespace(children, itemStart);
      case StrongNode(:final List<MarkdownInlineNode> children):
        return _childrenHaveWhitespace(children, itemStart);
      case StrikethroughNode(:final List<MarkdownInlineNode> children):
        return _childrenHaveWhitespace(children, itemStart);
      case HighlightNode(:final List<MarkdownInlineNode> children):
        return _childrenHaveWhitespace(children, itemStart);
      case SubscriptNode(:final List<MarkdownInlineNode> children):
        return !_isWhitespaceFreeScript(node) &&
            _childrenHaveWhitespace(children, itemStart);
      case SuperscriptNode(:final List<MarkdownInlineNode> children):
        return !_isWhitespaceFreeScript(node) &&
            _childrenHaveWhitespace(children, itemStart);
      case LinkNode(:final List<MarkdownInlineNode> children):
        return _childrenHaveWhitespace(children, itemStart);
      case KbdInlineNode(:final List<MarkdownInlineNode> children):
        return _childrenHaveWhitespace(children, itemStart);
      case AbbrInlineNode(:final List<MarkdownInlineNode> children):
        return _childrenHaveWhitespace(children, itemStart);
    }
  }

  /// Whether [script], a subscript or superscript, is in
  /// [_whitespaceFreeScripts].
  @pragma('vm:prefer-inline')
  bool _isWhitespaceFreeScript(MarkdownInlineNode script) =>
      _hasWhitespaceFreeScripts && _whitespaceFreeScripts!.contains(script);

  /// Adds [script], a tight subscript or superscript just formed, to
  /// [_whitespaceFreeScripts], making the set when the scanner has none.
  void _noteWhitespaceFreeScript(MarkdownInlineNode script) {
    Set<MarkdownInlineNode>? scripts = _whitespaceFreeScripts;
    if (scripts == null) {
      _countWhitespaceFreeScriptSet();
      scripts = _whitespaceFreeScripts = Set<MarkdownInlineNode>.identity();
    }
    scripts.add(script);
    _hasWhitespaceFreeScripts = true;
  }

  int _handleOpenAngle(int pos) {
    // 1. CommonMark URI autolink or email autolink.
    final ({String href, String label, int nextIndex})? auto =
        _matchAngleAutolink(pos);
    if (auto != null) {
      _appendActiveItem(
        _InlineItem.node(
          resolver._makeLinkNode(
            rawDestination: auto.href,
            isAutolink: true,
            children: freezeSingleton<MarkdownInlineNode>(
              TextNode(
                resolver._finalText(auto.label),
                span: _span(pos + 1, auto.nextIndex - 1),
              ),
            ),
            span: _span(pos, auto.nextIndex),
          ),
          textStart: pos,
          textEnd: auto.nextIndex,
        ),
      );
      return auto.nextIndex;
    }

    // 2. CommonMark raw HTML inline.
    final int? htmlEnd = _matchRawHtmlInline(pos);
    if (htmlEnd != null) {
      if (options.resolveHtml) {
        final int second = input.codeUnitAt(pos + 1);
        if (second == 0x21 || second == 0x3F) {
          return _appendRawMarkupDeclaration(pos, htmlEnd);
        }
      }
      return _appendRawHtml(pos, htmlEnd);
    }

    _appendText('<', _span(pos, pos + 1), pos, pos + 1);
    return pos + 1;
  }

  /// Appends the raw HTML node from [pos] to [htmlEnd], a comment,
  /// declaration, CDATA section or processing instruction the CommonMark
  /// rule matched, under `resolveHtml`. HTML5 ends it at
  /// [htmlMarkupDeclarationEnd], which comes no later than the CommonMark
  /// end; what follows to [htmlEnd] is HTML text, so its tags are read as
  /// [_appendRawHtml] reads a raw tag at their offset and the text between
  /// them is appended decoded. Returns where the scan goes on. Each code unit
  /// to [htmlEnd] is read once.
  int _appendRawMarkupDeclaration(int pos, int htmlEnd) {
    final HtmlTokenProfile profile = htmlTokenProfileOf(options);
    final String raw = input.substring(pos, htmlEnd);
    final int len = raw.length;
    int at = htmlMarkupDeclarationEnd(raw, 0, profile);
    _sawRawHtmlInline = true;
    _appendActiveItem(
      _InlineItem.node(
        RawHtmlInlineNode(raw.substring(0, at), span: _span(pos, pos + at)),
        textStart: pos,
        textEnd: pos + at,
      ),
    );
    int textStart = at;
    void appendText(int end) {
      if (end > textStart) {
        final String source = raw.substring(textStart, end);
        final List<int>? edits = _recordsRuns && source.contains('&')
            ? <int>[]
            : null;
        final TextNode node = TextNode(
          decodeRawHtmlText(
            source,
            profile,
            attribute: false,
            controlFree: resolver._controlFree,
            edits: edits,
          ),
          span: _span(pos + textStart, pos + end),
        );
        if (_recorder != null && node.text != source) {
          _recorder!.flags |= resolutionDecodedFlag;
        }
        if (edits == null || edits.isEmpty) {
          _noteTableRuns(node, pos + textStart, pos + end);
        } else {
          // Each reference is one run; the text between copies its source.
          final int sourceStart = node.span.startOffset;
          _countDecodedRunScratchAllocation();
          _recordRuns(
            node,
            _DecodedRuns.rewrite(
              _boundTableRuns(sourceStart, pos + textStart, pos + end),
              sourceStart,
              edits,
            ),
          );
        }
        _appendActiveItem(
          _InlineItem.node(
            node,
            textStart: pos + textStart,
            textEnd: pos + end,
          ),
        );
      }
    }

    while (at < len) {
      final int lt = raw.indexOf('<', at);
      if (lt == -1 || lt + 1 >= len) {
        break;
      }
      final int second = raw.codeUnitAt(lt + 1);
      if (second == 0x21 || second == 0x3F) {
        final int end = htmlMarkupDeclarationEnd(raw, lt, profile);
        appendText(lt);
        _appendActiveItem(
          _InlineItem.node(
            RawHtmlInlineNode(
              raw.substring(lt, end),
              span: _span(pos + lt, pos + end),
            ),
            textStart: pos + lt,
            textEnd: pos + end,
          ),
        );
        textStart = at = end;
        continue;
      }
      final HtmlTagCursor tag = _tagCursor..controlFree = resolver._controlFree;
      if (!tag.start(raw, lt)) {
        at = lt + 1;
        continue;
      }
      final int tagEnd = tag.skipToEnd();
      if (tagEnd < 0) {
        // A tag with no end leaves the rest of the text as text.
        break;
      }
      appendText(lt);
      final int next = _appendRawHtml(pos + lt, pos + tagEnd);
      if (next > htmlEnd) {
        return next;
      }
      textStart = at = next - pos;
    }
    appendText(len);
    return htmlEnd;
  }

  /// Appends the raw HTML tag from [pos] to [htmlEnd]. Under `resolveHtml`,
  /// every raw HTML tag is kept as a [RawHtmlInlineNode] so the open-block
  /// HTML5 tree builder pairs and resolves it in [_finishPostPasses]. Without
  /// `resolveHtml`, a line break, an anchor, a `<picture>`, an `<img>`, or a
  /// `<kbd>` enabled by options turns into its inline node directly, or else
  /// a raw node. Returns where the scan goes on.
  ///
  /// Inlined into its callers: the call is a measurable share of reading a
  /// raw tag.
  @pragma('vm:prefer-inline')
  int _appendRawHtml(int pos, int htmlEnd) {
    final String rawHtml = input.substring(pos, htmlEnd);
    if (options.resolveHtml) {
      _sawRawHtmlInline = true;
      _appendActiveItem(
        _InlineItem.node(
          RawHtmlInlineNode(rawHtml, span: _span(pos, htmlEnd)),
          textStart: pos,
          textEnd: htmlEnd,
        ),
      );
      return htmlEnd;
    }
    final int tagHint = rawHtml.length > 2 ? (rawHtml.codeUnitAt(1) | 0x20) : 0;
    if (tagHint == 0x62 && options.inlineBreaks && _isBrTag(rawHtml)) {
      _appendActiveItem(
        _InlineItem.node(
          InlineBreakNode(span: _span(pos, htmlEnd)),
          textStart: pos,
          textEnd: htmlEnd,
        ),
      );
      return htmlEnd;
    }
    if (tagHint == 0x61 &&
        (options.explicitHeadingIds || options.headingSlugs) &&
        rawHtml.length >= 4 &&
        rawHtml.codeUnitAt(2) <= 0x20) {
      final RegExpMatch? anchorMatch = _anchorTagPattern.firstMatch(rawHtml);
      if (anchorMatch != null &&
          _matchesCaseInsensitiveAt(input, htmlEnd, '</a>')) {
        final String rawId =
            (anchorMatch.group(1) ?? anchorMatch.group(2)) ?? '';
        final String id = decodeRawHtmlEntities(
          rawId,
          htmlTokenProfileOf(options),
          attribute: true,
        );
        if (id.isNotEmpty) {
          _appendActiveItem(
            _InlineItem.node(
              AnchorInlineNode(id, span: _span(pos, htmlEnd + 4)),
              textStart: pos,
              textEnd: htmlEnd + 4,
            ),
          );
          return htmlEnd + 4;
        }
      }
    }
    if (tagHint == 0x70 &&
        options.figureBlocks &&
        _matchesCaseInsensitiveAt(rawHtml, 0, '<picture')) {
      final int closePic = _pictureClose.find(input, pos);
      if (closePic != -1 && closePic != _pictureRefusedClose) {
        final SourceSpan picSpan = _span(pos, closePic + 10);
        final MarkdownInlineNode? picNode = _tryParsePicture(
          _countedSubstring(pos, closePic + 10),
          picSpan,
        );
        if (picNode != null) {
          _appendActiveItem(
            _InlineItem.node(picNode, textStart: pos, textEnd: closePic + 10),
          );
          return closePic + 10;
        }
        _pictureRefusedClose = closePic;
      }
    }
    if (tagHint == 0x69 &&
        (options.figureBlocks || options.kbd || options.headingSlugs) &&
        rawHtml.length >= 6 &&
        _matchesCaseInsensitiveAt(rawHtml, 0, '<img')) {
      final int afterName = rawHtml.codeUnitAt(4);
      if (afterName == 0x20 ||
          afterName == 0x09 ||
          afterName == 0x0A ||
          afterName == 0x0D ||
          afterName == 0x2F) {
        final ImageNode? imgNode = _tryParseImgTag(
          rawHtml,
          _span(pos, htmlEnd),
        );
        if (imgNode != null) {
          _appendActiveItem(
            _InlineItem.node(imgNode, textStart: pos, textEnd: htmlEnd),
          );
          return htmlEnd;
        }
      }
    }
    if (tagHint == 0x6B && options.kbd) {
      final HtmlDirection? keycap = _keycapOpenerDirection(rawHtml);
      final int closeKbd = keycap == null ? -1 : _kbdClose.find(input, htmlEnd);
      if (closeKbd != -1) {
        final int end = closeKbd + 6;
        final KbdInlineNode node = createFrozenKbdInlineNode(
          children: freezeSingleton<MarkdownInlineNode>(
            TextNode(
              input.substring(htmlEnd, closeKbd),
              span: _span(htmlEnd, closeKbd),
            ),
          ),
          span: _span(pos, end),
        );
        if (keycap == HtmlDirection.none) {
          _appendActiveItem(
            _InlineItem.node(node, textStart: pos, textEnd: end),
          );
          return end;
        }
        // A keycap with a valid `dir` keeps it as an inline direction scope,
        // as a raw pair does: its own start and end tags are the scope
        // tokens around it, each spanning its tag, as the converter's
        // tokens span theirs.
        _appendActiveItem(
          _InlineItem.node(
            RawHtmlInlineNode(rawHtml, span: _span(pos, htmlEnd)),
            textStart: pos,
            textEnd: htmlEnd,
          ),
        );
        _appendActiveItem(
          _InlineItem.node(node, textStart: htmlEnd, textEnd: closeKbd),
        );
        _appendActiveItem(
          _InlineItem.node(
            RawHtmlInlineNode(
              input.substring(closeKbd, end),
              span: _span(closeKbd, end),
            ),
            textStart: closeKbd,
            textEnd: end,
          ),
        );
        return end;
      }
    }
    _appendActiveItem(
      _InlineItem.node(
        RawHtmlInlineNode(rawHtml, span: _span(pos, htmlEnd)),
        textStart: pos,
        textEnd: htmlEnd,
      ),
    );
    return htmlEnd;
  }

  String _countedSubstring(int start, int end) {
    _countInlineHtmlScanSteps(end - start);
    return input.substring(start, end);
  }

  PictureInlineNode? _tryParsePicture(String html, SourceSpan span) {
    final RegExpMatch? darkMatch = _pictureDarkSrcsetPattern.firstMatch(html);
    final RegExpMatch? imgMatch = _pictureImgSrcPattern.firstMatch(html);
    if (darkMatch == null || imgMatch == null) {
      return null;
    }
    final RegExpMatch? altMatch = _pictureAltPattern.firstMatch(
      imgMatch.group(0)!,
    );
    final HtmlTokenProfile profile = htmlTokenProfileOf(options);
    final String rawLight = decodeRawHtmlEntities(
      imgMatch.group(1)!,
      profile,
      attribute: true,
    );
    final String rawDark = decodeRawHtmlEntities(
      darkMatch.group(1)!,
      profile,
      attribute: true,
    );
    final String alt = altMatch == null
        ? ''
        : decodeRawHtmlEntities(altMatch.group(1)!, profile, attribute: true);
    return PictureInlineNode(
      lightSource: resolver._sanitizeDestination(rawLight),
      darkSource: resolver._sanitizeSrcset(rawDark),
      alt: alt,
      span: span,
    );
  }

  /// The direction of the keycap the raw tag [rawHtml] opens, or `null`
  /// when it opens none: a `kbd` start tag with a `>` and no self-closing
  /// slash opens one, whatever its attributes, read in place by the tag
  /// cursor as [readHtmlTag] reads it. The keycap keeps none of the
  /// attributes but its first `dir`, whose value ([parseHtmlDirValue]) is
  /// the direction, none when it has no valid one. The scanner reads
  /// keycaps only under `resolveHtml: false`, so the cursor reads under the
  /// legacy profile. A plain `<kbd>`, in any case, answers from its five
  /// code units before the cursor reads anything.
  @pragma('vm:prefer-inline')
  HtmlDirection? _keycapOpenerDirection(String rawHtml) =>
      _isPlainKbdStartTag(rawHtml)
      ? HtmlDirection.none
      : _keycapOpenerDirectionWithCursor(rawHtml);

  /// Whether [rawHtml] is `<kbd>`, ignoring the case of the name.
  static bool _isPlainKbdStartTag(String rawHtml) =>
      rawHtml.length == 5 &&
      rawHtml.codeUnitAt(4) == 0x3E &&
      (rawHtml.codeUnitAt(1) | 0x20) == 0x6B &&
      (rawHtml.codeUnitAt(2) | 0x20) == 0x62 &&
      (rawHtml.codeUnitAt(3) | 0x20) == 0x64;

  /// [_keycapOpenerDirection] of a tag that is no plain `<kbd>`, read by
  /// the tag cursor in one pass.
  @pragma('vm:never-inline')
  HtmlDirection? _keycapOpenerDirectionWithCursor(String rawHtml) {
    _countKeycapTagCursorRead();
    final HtmlTagCursor tag = _tagCursor..controlFree = resolver._controlFree;
    if (!tag.start(rawHtml, 0) || tag.isEnd || !tag.nameIs('kbd')) {
      return null;
    }
    String? dir;
    while (tag.moveNextAttribute()) {
      if (dir == null && tag.attributeNameIs('dir')) {
        dir = tag.attributeValue;
      }
    }
    if (tag.end < 0 || tag.selfClosingSlash) {
      return null;
    }
    return dir == null ? HtmlDirection.none : parseHtmlDirValue(dir);
  }

  /// The image the `<img>` tag [rawHtml] gives, read in place by the tag
  /// cursor, or null when [rawHtml] is no `<img>` start tag with a `>` and
  /// a `src`. Of a repeated attribute the first is read, and a value is
  /// decoded only for an attribute the image takes.
  ImageNode? _tryParseImgTag(String rawHtml, SourceSpan span) {
    final HtmlTagCursor tag = _tagCursor..controlFree = resolver._controlFree;
    if (!tag.start(rawHtml, 0) || tag.isEnd || !tag.nameIs('img')) {
      return null;
    }
    String? src;
    String alt = '';
    String? title;
    int? width;
    int? height;
    String? widthText;
    String? heightText;
    String? align;
    final bool resolveHtml = options.resolveHtml;
    // One bit for each attribute read: src, alt, title, width, height and
    // align.
    int seen = 0;
    while (tag.moveNextAttribute()) {
      final int bit;
      if (tag.attributeNameIs('src')) {
        bit = 1;
      } else if (tag.attributeNameIs('alt')) {
        bit = 2;
      } else if (tag.attributeNameIs('title')) {
        bit = 4;
      } else if (tag.attributeNameIs('width')) {
        bit = 8;
      } else if (tag.attributeNameIs('height')) {
        bit = 16;
      } else if (tag.attributeNameIs('align')) {
        bit = 32;
      } else {
        continue;
      }
      if (seen & bit != 0) {
        continue;
      }
      seen |= bit;
      switch (bit) {
        case 1:
          src = tag.attributeValue;
        case 2:
          alt = tag.attributeValue;
        case 4:
          title = tag.attributeValue;
        case 8:
          final String value = tag.attributeValue;
          width = _parseHtmlDimension(value);
          if (resolveHtml) {
            final String trimmedW = value.trim();
            if (trimmedW.isNotEmpty) {
              widthText = trimmedW;
            }
          }
        case 16:
          final String value = tag.attributeValue;
          height = _parseHtmlDimension(value);
          if (resolveHtml) {
            final String trimmedH = value.trim();
            if (trimmedH.isNotEmpty) {
              heightText = trimmedH;
            }
          }
        default:
          // Kept as written; htmlImgAlignOf reads it.
          if (resolveHtml) {
            align = tag.attributeValue;
          }
      }
    }
    if (tag.end < 0) {
      return null;
    }

    if (src == null) {
      return null;
    }
    return resolver._makeImageNode(
      // A src holding a tab gives no image address; the image keeps its alt.
      rawDestination: resolveHtml && githubDropsImageSource(src.trim())
          ? ''
          : src,
      alt: alt,
      title: title,
      width: width,
      height: height,
      widthText: widthText,
      heightText: heightText,
      align: align,
      children: alt.isEmpty
          ? emptyFrozenInlineList
          : freezeSingleton<MarkdownInlineNode>(TextNode(alt, span: span)),
      span: span,
    );
  }

  ({String href, String label, int nextIndex})? _matchAngleAutolink(int pos) {
    if (pos >= _lastGtPos) {
      return null;
    }
    final int len = input.length;
    int close = -1;
    // Fast fail without scanning to EOF if newline, '<', or control/space occurs
    // before any closing '>' (neither URI nor email autolinks allow them).
    for (int i = pos + 1; i < len && i <= _lastGtPos; i++) {
      final int cu = input.codeUnitAt(i);
      if (cu == 0x3E) {
        close = i;
        break;
      }
      if (cu <= 0x20 || cu == 0x7F || cu == 0x3C) {
        return null;
      }
    }
    if (close <= pos + 1) {
      return null;
    }
    final String inside = input.substring(pos + 1, close);
    if (_uriAutolinkPattern.hasMatch(inside)) {
      return (href: inside, label: inside, nextIndex: close + 1);
    }
    if (_emailAutolinkPattern.hasMatch(inside)) {
      return (href: 'mailto:$inside', label: inside, nextIndex: close + 1);
    }
    return null;
  }

  int? _matchRawHtmlInline(int pos) {
    if (pos >= _lastGtPos) {
      return null;
    }
    final int len = input.length;
    if (pos + 2 >= len) {
      return null;
    }
    final int second = input.codeUnitAt(pos + 1);
    if (second == 0x21) {
      // '!'
      if (input.startsWith('<!-->', pos)) {
        return pos + 5;
      }
      if (input.startsWith('<!--->', pos)) {
        return pos + 6;
      }
      if (input.startsWith('<!--', pos)) {
        if (_noCommentClose) {
          return null;
        }
        final int end = input.indexOf('-->', pos + 4);
        if (end != -1) {
          return end + 3;
        }
        _noCommentClose = true;
        return null;
      }
      if (input.startsWith('<![CDATA[', pos)) {
        if (_noCdataClose) {
          return null;
        }
        final int end = input.indexOf(']]>', pos + 9);
        if (end != -1) {
          return end + 3;
        }
        _noCdataClose = true;
        return null;
      }
      if (_isHtmlAsciiAlpha(input.codeUnitAt(pos + 2))) {
        int i = pos + 3;
        while (i < len && _isHtmlAsciiAlpha(input.codeUnitAt(i))) {
          i++;
        }
        if (i < len && isHtmlAsciiWhitespace(input.codeUnitAt(i))) {
          final int gt = input.indexOf('>', i + 1);
          if (gt != -1) {
            return gt + 1;
          }
        }
      }
      return null;
    }
    if (second == 0x3F) {
      // '?' Processing instruction `<?...?>`.
      if (_noPiClose) {
        return null;
      }
      final int end = input.indexOf('?>', pos + 2);
      if (end != -1) {
        return end + 2;
      }
      _noPiClose = true;
      return null;
    }
    return _scanInlineHtmlTagEnd(pos);
  }

  int? _scanInlineHtmlTagEnd(int pos) {
    final int len = input.length;
    int i = pos + 1;
    if (i >= len) {
      return null;
    }
    final int first = input.codeUnitAt(i);
    if (first == 0x2F) {
      // Closing tag `</tagname [ws]*>`
      i++;
      if (i >= len || !_isHtmlAsciiAlpha(input.codeUnitAt(i))) {
        return null;
      }
      i++;
      while (i < len && _isHtmlTagNameChar(input.codeUnitAt(i))) {
        i++;
      }
      while (i < len && isHtmlAsciiWhitespace(input.codeUnitAt(i))) {
        i++;
      }
      if (i < len && input.codeUnitAt(i) == 0x3E) {
        return i + 1;
      }
      return null;
    }

    // Opening / self-closing tag `<tagname (attrs)* [ws]* /?>`
    if (!_isHtmlAsciiAlpha(first)) {
      return null;
    }
    i++;
    while (i < len && _isHtmlTagNameChar(input.codeUnitAt(i))) {
      i++;
    }

    int attrCount = 0;
    List<int>? visitedBoundaries;
    int? failFrom;
    while (i < len) {
      final int wsStart = i;
      while (i < len && isHtmlAsciiWhitespace(input.codeUnitAt(i))) {
        i++;
      }
      if (i >= len) {
        failFrom = wsStart;
        break;
      }
      final int cu = input.codeUnitAt(i);
      if (cu == 0x2F) {
        if (i + 1 < len && input.codeUnitAt(i + 1) == 0x3E) {
          return i + 2;
        }
        failFrom = wsStart;
        break;
      }
      if (cu == 0x3E) {
        return i + 1;
      }
      if (i == wsStart || !_isHtmlAttrNameStart(cu)) {
        failFrom = wsStart;
        break;
      }
      if (_failedAttrBoundaries != null && _failedAttrBoundaries!.contains(i)) {
        failFrom = wsStart;
        break;
      }
      attrCount++;
      if (attrCount > 64) {
        visitedBoundaries ??= <int>[];
        visitedBoundaries.add(i);
      }

      i++;
      while (i < len && _isHtmlAttrNameChar(input.codeUnitAt(i))) {
        i++;
      }
      final int afterName = i;
      int wsEq = i;
      while (wsEq < len && isHtmlAsciiWhitespace(input.codeUnitAt(wsEq))) {
        wsEq++;
      }
      if (wsEq < len && input.codeUnitAt(wsEq) == 0x3D) {
        i = wsEq + 1;
        while (i < len && isHtmlAsciiWhitespace(input.codeUnitAt(i))) {
          i++;
        }
        if (i >= len) {
          failFrom = afterName;
          break;
        }
        final int q = input.codeUnitAt(i);
        if (q == 0x27) {
          if (i + 1 >= _noClosingSingleQuoteFrom) {
            failFrom = afterName;
            break;
          }
          final int closeQ = input.indexOf('\'', i + 1);
          if (closeQ == -1) {
            if (i + 1 < _noClosingSingleQuoteFrom) {
              _noClosingSingleQuoteFrom = i + 1;
            }
            failFrom = afterName;
            break;
          }
          i = closeQ + 1;
        } else if (q == 0x22) {
          if (i + 1 >= _noClosingDoubleQuoteFrom) {
            failFrom = afterName;
            break;
          }
          final int closeQ = input.indexOf('"', i + 1);
          if (closeQ == -1) {
            if (i + 1 < _noClosingDoubleQuoteFrom) {
              _noClosingDoubleQuoteFrom = i + 1;
            }
            failFrom = afterName;
            break;
          }
          i = closeQ + 1;
        } else {
          final int valStart = i;
          while (i < len) {
            final int ch = input.codeUnitAt(i);
            if (isHtmlAsciiWhitespace(ch) ||
                ch == 0x22 ||
                ch == 0x27 ||
                ch == 0x3D ||
                ch == 0x3C ||
                ch == 0x3E ||
                ch == 0x60) {
              break;
            }
            i++;
          }
          if (i == valStart) {
            failFrom = afterName;
            break;
          }
        }
      } else {
        i = afterName;
      }
    }

    if (failFrom != null && visitedBoundaries != null) {
      (_failedAttrBoundaries ??= <int>{}).addAll(visitedBoundaries);
    }
    return null;
  }

  int _handleOpenBracket(int pos, {required bool isImage}) {
    resolver._leafSawOpenBracket = true;
    final int markerLen = isImage ? 2 : 1;
    final bool caret =
        pos + markerLen + 1 < input.length &&
        input.codeUnitAt(pos + markerLen) == 0x5E &&
        options.footnotes;
    // Check footnote reference `[^label]` when enabled and not an image;
    // a recording resolution reads the candidate with no footnote defined
    // too, and the registration logs the miss.
    if (caret &&
        !isImage &&
        (resolver.rawFootnotes.isNotEmpty || _recorder != null)) {
      final int close = _findFootnoteClose(pos + 2);
      if (close != -1) {
        final String label = input.substring(pos + 2, close);
        final FootnoteRefNode? fnRef = resolver._registerFootnoteRef(
          label,
          _span(pos, close + 1),
        );
        if (fnRef != null) {
          _appendActiveItem(
            _InlineItem.node(fnRef, textStart: pos, textEnd: close + 1),
          );
          return close + 1;
        }
      }
    }

    // Enforce maxNestingDepth on bracket stack to guard against hostile deep nesting.
    final List<int> brackets = _bracketIndices ??= <int>[];
    if (brackets.length >= budgets.maxNestingDepth) {
      if (caret) {
        _queueUndefinedFootnote(pos, isImage: isImage);
      }
      _appendText(
        isImage ? '![' : '[',
        _span(pos, pos + markerLen),
        pos,
        pos + markerLen,
      );
      return pos + markerLen;
    }

    final _InlineItem item =
        _InlineItem.node(
            TextNode(isImage ? '![' : '[', span: _span(pos, pos + markerLen)),
            textStart: pos,
            textEnd: pos + markerLen,
          )
          ..isBracket = true
          ..bracketIsImage = isImage
          ..delimStackLen = _delimiterIndices.length
          ..savedDelimTail = _delimTail;
    final int idx = _appendActiveItem(item);
    brackets.add(idx);
    if (caret) {
      _queueUndefinedFootnote(pos, isImage: isImage);
    }
    return pos + markerLen;
  }

  /// Notes the `[^label]` citation an opener at [pos] starts, so the
  /// bracket's close records it when it does not resolve.
  @pragma('vm:never-inline')
  void _queueUndefinedFootnote(int pos, {required bool isImage}) {
    final int fnStart = pos + (isImage ? 1 : 0);
    if (fnStart + 2 >= input.length || input.codeUnitAt(fnStart + 1) != 0x5E) {
      return;
    }
    final int close = _findFootnoteClose(fnStart + 2);
    if (close != -1) {
      _depthCappedFnStart = fnStart;
      _depthCappedFnClose = close;
    }
  }

  int _findFootnoteClose(int start) {
    int i = start;
    while (i < input.length) {
      final int cu = input.codeUnitAt(i);
      if (cu == 0x5D) {
        return i > start ? i : -1;
      }
      if (cu == 0x5B || isAsciiWhitespace(cu) || cu == 0x0A) {
        return -1;
      }
      i++;
    }
    return -1;
  }

  int _handleCloseBracket(int pos) {
    final List<int>? brackets = _bracketIndices;
    if (brackets == null || brackets.isEmpty) {
      if (_depthCappedFnClose == pos) {
        final int fnStart = _depthCappedFnStart;
        _depthCappedFnClose = -1;
        _recordUndefinedFootnote(fnStart, pos + 1);
      }
      _appendText(']', _span(pos, pos + 1), pos, pos + 1);
      return pos + 1;
    }

    final int openerItemIdx = brackets.removeLast();
    final _InlineItem opener = _items[openerItemIdx];
    if (!opener.bracketActive) {
      if (_depthCappedFnClose == pos) {
        final int fnStart = _depthCappedFnStart;
        _depthCappedFnClose = -1;
        _recordUndefinedFootnote(fnStart, pos + 1);
      }
      _appendText(']', _span(pos, pos + 1), pos, pos + 1);
      return pos + 1;
    }

    final bool isImage = opener.bracketIsImage;
    int afterBracket = pos + 1;
    String? destination;
    String? title;
    bool matched = false;
    bool resolvedByRefDef = false;

    // Case 1: Inline link/image `(dest "title")`.
    if (afterBracket < input.length && input.codeUnitAt(afterBracket) == 0x28) {
      final int inlineNext = _parseInlineLinkTarget(afterBracket);
      if (inlineNext != -1) {
        destination = _parsedLinkDest;
        title = _hasParsedLinkTitle ? _parsedLinkTitle : null;
        afterBracket = inlineNext;
        matched = true;
      }
    }

    // Case 2: Reference link/image (`[foo][bar]`, `[foo][]`, or `[foo]`). A
    // recording resolution reads the label with no link defined too, and
    // logs what the lookup returned.
    final ResolutionRecorder? recorder = _recorder;
    String? lookedUp;
    if (!matched && (resolver.linkDefinitions.isNotEmpty || recorder != null)) {
      String? refLabel;
      int nextAfterRef = afterBracket;

      if (afterBracket < input.length &&
          input.codeUnitAt(afterBracket) == 0x5B) {
        final int explicitNext = _parseBracketLabel(afterBracket);
        if (explicitNext != -1) {
          final String explicitLabel = _parsedBracketLabel;
          if (explicitLabel.isEmpty) {
            // Collapsed reference `[foo][]`.
            refLabel = input.substring(opener.textEnd, pos);
          } else {
            // Full reference `[foo][bar]`.
            refLabel = explicitLabel;
          }
          nextAfterRef = explicitNext;
        }
      }

      // Shortcut reference `[foo]` (note: if `[foo][]` failed above or no `[` follows).
      if (refLabel == null) {
        refLabel = input.substring(opener.textEnd, pos);
        nextAfterRef = afterBracket;
      }

      final String normalized = normalizeLinkLabel(refLabel);
      if (normalized.isNotEmpty) {
        final MarkdownLinkDefinition? def =
            resolver.linkDefinitions[normalized];
        if (def != null) {
          destination = def.destination;
          title = def.title;
          afterBracket = nextAfterRef;
          matched = true;
          resolvedByRefDef = true;
          lookedUp = normalized;
        } else if (recorder != null) {
          recorder.add(LinkLabelRead.miss(normalized));
        }
      }
    }

    if (matched && resolvedByRefDef) {
      final int expandedBytes =
          (destination?.length ?? 0) + (title?.length ?? 0);
      if (!resolver.tryConsumeExpandedBytes(expandedBytes)) {
        matched = false;
      }
      recorder?.add(
        LinkLabelRead.hit(lookedUp!, destination!, title, refused: !matched),
      );
    }

    if (!matched) {
      if (_depthCappedFnClose == pos) {
        final int fnStart = _depthCappedFnStart;
        _depthCappedFnClose = -1;
        _recordUndefinedFootnote(fnStart, pos + 1);
      }
      _appendText(']', _span(pos, pos + 1), pos, pos + 1);
      return pos + 1;
    }
    if (_depthCappedFnClose == pos) {
      _depthCappedFnClose = -1;
    }

    final int maxAllowedInside = budgets.maxNestingDepth - brackets.length - 1;
    _unscannedFrom = afterBracket;

    // Process emphasis strictly inside `[openerItemIdx + 1 ..]` in O(active).
    final int firstInsideDelim = opener.savedDelimTail == -1
        ? _delimHead
        : _nextDelim[opener.savedDelimTail];
    if (firstInsideDelim != -1 && _sawClosingDelim) {
      _processEmphasis(
        bottomDelimPos: opener.savedDelimTail,
        firstCandidateDelimPos: firstInsideDelim,
        maxAllowedDepth: maxAllowedInside < 0 ? 0 : maxAllowedInside,
      );
    }

    // Collect active nodes strictly after `opener` and measure depth.
    final List<MarkdownInlineNode> children = _collectActiveSliceCoalesced(
      opener.nextActive,
      -1,
      freezeResult: true,
    );
    final int maxChildDepth = _lastCollectedMaxDepth;

    // Truncate delimiter lists in O(1) back to opener.delimStackLen.
    _delimiterIndices.length = opener.delimStackLen;
    _prevDelim.length = opener.delimStackLen;
    _nextDelim.length = opener.delimStackLen;
    _delimTail = opener.savedDelimTail;
    if (_delimTail != -1) {
      _nextDelim[_delimTail] = -1;
    } else {
      _delimHead = -1;
    }

    // Unlink `opener` and everything after it from active items in O(1).
    final int beforeOpener = opener.prevActive;
    if (beforeOpener != -1) {
      _items[beforeOpener].nextActive = -1;
      _activeTail = beforeOpener;
    } else {
      _activeHead = -1;
      _activeTail = -1;
    }

    final int newDepth = 1 + maxChildDepth;
    if (isImage) {
      final String alt = _extractAltText(children);
      _appendActiveItem(
        _InlineItem.node(
          resolver._makeImageNode(
            rawDestination: destination ?? '',
            alt: alt,
            title: title,
            children: children,
            span: _span(opener.textStart, afterBracket),
          ),
          textStart: opener.textStart,
          textEnd: afterBracket,
          inlineDepth: newDepth,
        ),
      );
    } else {
      // Links cannot contain other links: deactivate all ancestor non-image brackets.
      for (int i = 0; i < brackets.length; i++) {
        final int bIdx = brackets[i];
        if (!_items[bIdx].bracketIsImage) {
          _items[bIdx].bracketActive = false;
        }
      }
      _appendActiveItem(
        _InlineItem.node(
          resolver._makeLinkNode(
            rawDestination: destination ?? '',
            title: title,
            children: children,
            isAutolink: false,
            span: _span(opener.textStart, afterBracket),
          ),
          textStart: opener.textStart,
          textEnd: afterBracket,
          inlineDepth: newDepth,
        ),
      );
    }
    return afterBracket;
  }

  int _parseInlineLinkTarget(int openParenPos) {
    final int len = input.length;
    int i = openParenPos + 1;
    while (i < len && isAsciiWhitespace(input.codeUnitAt(i))) {
      i++;
    }
    if (i >= len) {
      return -1;
    }

    String dest;
    final int firstCu = input.codeUnitAt(i);
    if (firstCu == 0x29) {
      _parsedLinkDest = '';
      _parsedLinkTitle = '';
      _hasParsedLinkTitle = false;
      return i + 1;
    }

    if (firstCu == 0x3C) {
      i = _parseAngleBracketDestination(i);
      if (i == -1) {
        return -1;
      }
      dest = _parsedLinkDest;
    } else {
      final int dStart = i;
      int parenDepth = 0;
      bool needsUnescape = false;
      while (i < len) {
        final int cu = input.codeUnitAt(i);
        if (isAsciiControl(cu) || cu == 0x20) {
          break;
        }
        if (cu == 0x5C &&
            i + 1 < len &&
            isAsciiPunctuation(input.codeUnitAt(i + 1))) {
          needsUnescape = true;
          i += 2;
          continue;
        }
        if (cu == 0x26) {
          needsUnescape = true;
        }
        if (cu == 0x28) {
          parenDepth++;
          if (parenDepth > 32) {
            return -1;
          }
        } else if (cu == 0x29) {
          if (parenDepth == 0) {
            break;
          }
          parenDepth--;
        }
        i++;
      }
      if (parenDepth != 0 || i == dStart) {
        return -1;
      }
      final String slice = input.substring(dStart, i);
      dest = needsUnescape ? unescapeMarkdownString(slice) : slice;
    }

    int wsCount = 0;
    while (i < len && isAsciiWhitespace(input.codeUnitAt(i))) {
      wsCount++;
      i++;
    }
    if (i >= len) {
      return -1;
    }
    final int nextCu = input.codeUnitAt(i);
    if (wsCount > 0 && (nextCu == 0x22 || nextCu == 0x27 || nextCu == 0x28)) {
      return _parseLinkTitleAndCloseParen(i, dest);
    }
    if (nextCu != 0x29) {
      return -1;
    }
    _parsedLinkDest = dest;
    _parsedLinkTitle = '';
    _hasParsedLinkTitle = false;
    return i + 1;
  }

  @pragma('vm:never-inline')
  int _parseAngleBracketDestination(int openAnglePos) {
    final int len = input.length;
    int i = openAnglePos + 1;
    final int dStart = i;
    bool needsUnescape = false;
    while (i < len) {
      final int cu = input.codeUnitAt(i);
      if (cu == 0x0A || cu == 0x3C) {
        return -1;
      }
      if (cu == 0x5C &&
          i + 1 < len &&
          isAsciiPunctuation(input.codeUnitAt(i + 1))) {
        needsUnescape = true;
        i += 2;
        continue;
      }
      if (cu == 0x26) {
        needsUnescape = true;
      }
      if (cu == 0x3E) {
        final String slice = input.substring(dStart, i);
        _parsedLinkDest = needsUnescape ? unescapeMarkdownString(slice) : slice;
        return i + 1;
      }
      i++;
    }
    return -1;
  }

  @pragma('vm:never-inline')
  int _parseLinkTitleAndCloseParen(int openQuotePos, String dest) {
    final int len = input.length;
    final int openCu = input.codeUnitAt(openQuotePos);
    final int closeChar = openCu == 0x28 ? 0x29 : openCu;
    int i = openQuotePos + 1;
    final int tStart = i;
    bool closedTitle = false;
    bool needsUnescapeTitle = false;
    String title = '';
    while (i < len) {
      final int cu = input.codeUnitAt(i);
      if (cu == 0x5C &&
          i + 1 < len &&
          isAsciiPunctuation(input.codeUnitAt(i + 1))) {
        needsUnescapeTitle = true;
        i += 2;
        continue;
      }
      if (cu == 0x26) {
        needsUnescapeTitle = true;
      }
      if (cu == closeChar) {
        final String rawTitle = input.substring(tStart, i);
        title = needsUnescapeTitle
            ? unescapeMarkdownString(rawTitle)
            : rawTitle;
        i++;
        closedTitle = true;
        break;
      }
      if (openCu == 0x28 && cu == 0x28) {
        return -1;
      }
      i++;
    }
    if (!closedTitle) {
      return -1;
    }
    while (i < len && isAsciiWhitespace(input.codeUnitAt(i))) {
      i++;
    }
    if (i >= len || input.codeUnitAt(i) != 0x29) {
      return -1;
    }
    _parsedLinkDest = dest;
    _parsedLinkTitle = title;
    _hasParsedLinkTitle = true;
    return i + 1;
  }

  int _parseBracketLabel(int openPos) {
    final int len = input.length;
    int i = openPos + 1;
    int chars = 0;
    while (i < len) {
      final int cu = input.codeUnitAt(i);
      if (cu == 0x5C &&
          i + 1 < len &&
          isAsciiPunctuation(input.codeUnitAt(i + 1))) {
        chars += 2;
        i += 2;
        if (chars > 999) {
          return -1;
        }
        continue;
      }
      if (cu == 0x5B) {
        return -1;
      }
      if (cu == 0x5D) {
        _parsedBracketLabel = input.substring(openPos + 1, i);
        return i + 1;
      }
      chars++;
      if (chars > 999) {
        return -1;
      }
      i++;
    }
    return -1;
  }

  int _handleDelimiterRun(int pos, int delimCu) {
    final int len = input.length;
    int end = pos + 1;
    while (end < len && input.codeUnitAt(end) == delimCu) {
      end++;
    }
    final int count = end - pos;

    if (delimCu == 0x7E && count >= 3) {
      _appendText(input.substring(pos, end), _span(pos, end), pos, end);
      return end;
    }
    if (delimCu == 0x3D && count != 2) {
      _appendText(input.substring(pos, end), _span(pos, end), pos, end);
      return end;
    }
    if (delimCu == 0x5E && count != 1) {
      _appendText(input.substring(pos, end), _span(pos, end), pos, end);
      return end;
    }

    final bool beforeWs;
    final bool beforePunct;
    if (pos == 0) {
      beforeWs = true;
      beforePunct = false;
    } else {
      final int bcu = input.codeUnitAt(pos - 1);
      if (bcu < 128) {
        final int cls = _asciiFlankLut[bcu];
        beforeWs = cls == 1;
        beforePunct = cls == 2;
      } else {
        final int beforeCp = (bcu >= 0xDC00 && bcu <= 0xDFFF)
            ? codePointBefore(input, pos)
            : bcu;
        beforeWs = isUnicodeWhitespace(beforeCp);
        beforePunct = !beforeWs && isUnicodePunctuation(beforeCp);
      }
    }

    final bool afterWs;
    final bool afterPunct;
    if (end >= len) {
      afterWs = true;
      afterPunct = false;
    } else {
      final int acu = input.codeUnitAt(end);
      if (acu < 128) {
        final int cls = _asciiFlankLut[acu];
        afterWs = cls == 1;
        afterPunct = cls == 2;
      } else {
        final int afterCp = (acu >= 0xD800 && acu <= 0xDBFF)
            ? codePointAt(input, end)
            : acu;
        afterWs = isUnicodeWhitespace(afterCp);
        afterPunct = !afterWs && isUnicodePunctuation(afterCp);
      }
    }

    final bool leftFlanking =
        !afterWs && (!afterPunct || beforeWs || beforePunct);
    final bool rightFlanking =
        !beforeWs && (!beforePunct || afterWs || afterPunct);

    final bool canOpen;
    final bool canClose;

    if (delimCu == 0x5F) {
      canOpen = leftFlanking && (!rightFlanking || beforePunct);
      canClose = rightFlanking && (!leftFlanking || afterPunct);
    } else {
      canOpen = leftFlanking;
      canClose = rightFlanking;
    }
    if (canClose) {
      _sawClosingDelim = true;
    }

    final _InlineItem item = _InlineItem.delim(
      delimChar: delimCu,
      delimCount: count,
      origCount: count,
      canOpen: canOpen,
      canClose: canClose,
      textStart: pos,
      textEnd: end,
    )..isDelimiter = true;
    _appendDelimiter(item);
    return end;
  }

  void _processEmphasis({
    required int bottomDelimPos,
    required int firstCandidateDelimPos,
    required int maxAllowedDepth,
  }) {
    final int secondCandidate = _nextDelim[firstCandidateDelimPos];
    if (secondCandidate == -1) {
      return;
    }
    final Int32List openersBottom = _openersBottom ??= Int32List(30);
    bool openersBottomInitialized = false;
    int depthFloorDelimPos = bottomDelimPos;

    int currentPos = secondCandidate;
    while (currentPos != -1) {
      final int closerItemIdx = _delimiterIndices[currentPos];
      final _InlineItem closer = _items[closerItemIdx];
      if (!closer.isDelimiter || !closer.canClose || closer.delimCount == 0) {
        currentPos = _nextDelim[currentPos];
        continue;
      }

      int key = 0;
      int bottomLimit = depthFloorDelimPos;
      if (openersBottomInitialized) {
        final int delimSlot = switch (closer.delimChar) {
          0x2A => 0,
          0x5F => 1,
          0x7E => 2,
          0x3D => 3,
          _ => 4,
        };
        key =
            delimSlot * 6 +
            (closer.origCount % 3) * 2 +
            (closer.canOpen ? 1 : 0);
        final int ob = openersBottom[key];
        if (ob > bottomLimit) {
          bottomLimit = ob;
        }
      } else if (bottomDelimPos > bottomLimit) {
        bottomLimit = bottomDelimPos;
      }

      int openerPos = _prevDelim[currentPos];
      int foundOpenerPos = -1;

      // Whether the span this closer closes must hold no whitespace: a tilde
      // closer under the tight subscript rule with strikethrough off, or a
      // caret closer under the tight rule. Read once per closer, so the
      // opener search for any other closer makes no script test.
      final bool closesTight = closer.delimChar == 0x7E
          ? resolver._tightSubscriptNoStrike
          : closer.delimChar == 0x5E && resolver._tightScripts;

      if (closer.delimChar == 0x7E &&
          closer.origCount != 1 &&
          resolver._tightSubscriptNoStrike) {
        openerPos = bottomLimit;
      }

      while (openerPos > bottomLimit) {
        final int openerItemIdx = _delimiterIndices[openerPos];
        final _InlineItem opener = _items[openerItemIdx];
        if (!opener.isDelimiter ||
            !opener.canOpen ||
            opener.delimCount == 0 ||
            opener.delimChar != closer.delimChar) {
          openerPos = _prevDelim[openerPos];
          continue;
        }

        if (closer.delimChar == 0x7E ||
            closer.delimChar == 0x3D ||
            closer.delimChar == 0x5E) {
          if (opener.origCount != closer.origCount) {
            openerPos = _prevDelim[openerPos];
            continue;
          }
        }

        if ((closer.delimChar == 0x2A || closer.delimChar == 0x5F) &&
            (opener.canClose || closer.canOpen) &&
            ((opener.origCount + closer.origCount) % 3 == 0) &&
            !(opener.origCount % 3 == 0 && closer.origCount % 3 == 0)) {
          openerPos = _prevDelim[openerPos];
          continue;
        }

        // A tight tilde or caret span holding whitespace is not a script:
        // the closer stays literal and may still open a later span.
        if (closesTight && _activeRangeHasWhitespace(opener, closerItemIdx)) {
          break;
        }

        foundOpenerPos = openerPos;
        break;
      }

      if (foundOpenerPos == -1) {
        if (!openersBottomInitialized) {
          openersBottom.fillRange(0, 30, bottomDelimPos);
          openersBottomInitialized = true;
          final int delimSlot = switch (closer.delimChar) {
            0x2A => 0,
            0x5F => 1,
            0x7E => 2,
            0x3D => 3,
            _ => 4,
          };
          key =
              delimSlot * 6 +
              (closer.origCount % 3) * 2 +
              (closer.canOpen ? 1 : 0);
        }
        openersBottom[key] = currentPos - 1;
        final int nextPos = _nextDelim[currentPos];
        if (!closer.canOpen) {
          closer.isDelimiter = false;
          _unlinkDelim(currentPos);
        }
        currentPos = nextPos;
        continue;
      }

      final int openerItemIdx = _delimiterIndices[foundOpenerPos];
      final _InlineItem opener = _items[openerItemIdx];

      // Measure interior nesting depth BEFORE mutating/unlinking so exceeded
      // delimiters remain cleanly untouched as literal text in O(N).
      int maxChildDepth = 0;
      bool exceedsDepth = false;
      int cur = opener.nextActive;
      while (cur != -1 && cur != closerItemIdx) {
        final int d = _items[cur].inlineDepth;
        if (d > maxChildDepth) {
          maxChildDepth = d;
          if (1 + maxChildDepth > maxAllowedDepth) {
            exceedsDepth = true;
            break;
          }
        }
        cur = _items[cur].nextActive;
      }

      if (exceedsDepth || 1 + maxChildDepth > maxAllowedDepth) {
        if (foundOpenerPos > depthFloorDelimPos) {
          depthFloorDelimPos = foundOpenerPos;
        }
        if (!openersBottomInitialized) {
          openersBottom.fillRange(0, 30, bottomDelimPos);
          openersBottomInitialized = true;
          final int delimSlot = switch (closer.delimChar) {
            0x2A => 0,
            0x5F => 1,
            0x7E => 2,
            0x3D => 3,
            _ => 4,
          };
          key =
              delimSlot * 6 +
              (closer.origCount % 3) * 2 +
              (closer.canOpen ? 1 : 0);
        }
        openersBottom[key] = currentPos - 1;
        final int nextPos = _nextDelim[currentPos];
        if (!closer.canOpen) {
          closer.isDelimiter = false;
          _unlinkDelim(currentPos);
        }
        currentPos = nextPos;
        continue;
      }

      final int useCount;
      if (closer.delimChar == 0x7E) {
        useCount = opener.delimCount;
      } else if (closer.delimChar == 0x3D) {
        useCount = 2;
      } else if (closer.delimChar == 0x5E) {
        useCount = 1;
      } else {
        useCount = (opener.delimCount >= 2 && closer.delimCount >= 2) ? 2 : 1;
      }

      opener.delimCount -= useCount;
      closer.delimCount -= useCount;

      // A match uses the delimiters at the inner edge of each run: the end
      // of the opener and the start of the closer.
      final int emStart = opener.textEnd - useCount;
      final int emEnd = closer.textStart + useCount;

      // Drop all interior delimiters strictly between foundOpenerPos and
      // currentPos in O(1) via doubly-linked delimiter chain.
      _nextDelim[foundOpenerPos] = currentPos;
      _prevDelim[currentPos] = foundOpenerPos;

      // Collect interior active nodes between openerItemIdx and closerItemIdx.
      final List<MarkdownInlineNode> children = _collectActiveSliceCoalesced(
        opener.nextActive,
        closerItemIdx,
        freezeResult: true,
      );

      final SourceSpan emSpan = _span(emStart, emEnd);

      final MarkdownInlineNode wrapped;
      if (opener.delimChar == 0x7E) {
        if (options.subscript &&
            useCount == 1 &&
            (!resolver._tightSubscript ||
                resolver._tightSubscriptNoStrike ||
                !_activeRangeHasWhitespace(opener, closerItemIdx))) {
          wrapped = createFrozenSubscriptNode(children: children, span: emSpan);
          if (resolver._tightSubscript) {
            _noteWhitespaceFreeScript(wrapped);
          }
        } else {
          wrapped = createFrozenStrikethroughNode(
            children: children,
            span: emSpan,
          );
        }
      } else if (opener.delimChar == 0x3D) {
        wrapped = createFrozenHighlightNode(children: children, span: emSpan);
      } else if (opener.delimChar == 0x5E) {
        wrapped = createFrozenSuperscriptNode(children: children, span: emSpan);
        if (resolver._tightScripts) {
          _noteWhitespaceFreeScript(wrapped);
        }
      } else if (useCount == 2) {
        wrapped = createFrozenStrongNode(
          children: children,
          delimiter: _repeatDelimChar(opener.delimChar, 2),
          span: emSpan,
        );
      } else {
        wrapped = createFrozenEmphasisNode(
          children: children,
          delimiter: _repeatDelimChar(opener.delimChar, 1),
          span: emSpan,
        );
      }

      // What remains of each run spans only its unused delimiters.
      opener.textEnd = emStart;
      closer.textStart = emEnd;

      // Splice wrapped node into active item list between openerItemIdx and
      // closerItemIdx in O(1), unlinking all interior items without shifting.
      // The item's text positions are its node's text range, the delimiters
      // the match used and what they enclose: the whitespace check of a tight
      // subscript records an item's start in `_lastWsOffset`.
      final int wrappedIdx = _items.length;
      _items.add(
        _InlineItem.node(
            wrapped,
            textStart: emStart,
            textEnd: emEnd,
            inlineDepth: 1 + maxChildDepth,
          )
          ..prevActive = openerItemIdx
          ..nextActive = closerItemIdx,
      );
      opener.nextActive = wrappedIdx;
      closer.prevActive = wrappedIdx;

      if (opener.delimCount == 0) {
        opener.isDelimiter = false;
        opener.isText = false;
        _unlinkDelim(foundOpenerPos);
      }
      if (closer.delimCount == 0) {
        closer.isDelimiter = false;
        closer.isText = false;
        final int nextPos = _nextDelim[currentPos];
        _unlinkDelim(currentPos);
        currentPos = nextPos;
      }
    }
  }

  /// The nodes of the active items from [startIdx] up to [stopIdx], with
  /// each run of adjacent text merged into one text node spanning the union
  /// of their spans, which meet in the source. A merged node's runs are its
  /// parts' runs, moved to their place in its text. When the block keeps
  /// escaped smart punctuation ([_keepsSmartLiterals]), each item in
  /// [_smartLiteralItems] is recorded in [_smartLiterals], at its place in
  /// the merged node or over the whole text of the node it gives alone.
  ///
  /// A block that has recorded runs or holds such an item collects through
  /// [_collectTrackedSlice], which keeps both with a [_TextMerge]; any other
  /// block through [_collectPlainSlice], the same loop compiled with no
  /// merge, which reads neither.
  @pragma('vm:prefer-inline')
  List<MarkdownInlineNode> _collectActiveSliceCoalesced(
    int startIdx,
    int stopIdx, {
    required bool freezeResult,
  }) => _hasRuns || _smartLiteralItems != null
      ? _collectTrackedSlice(startIdx, stopIdx, freezeResult)
      : _collectPlainSlice(startIdx, stopIdx, freezeResult);

  /// [_collectSlice] for a block with no recorded runs and no escaped smart
  /// punctuation.
  @pragma('vm:never-inline')
  List<MarkdownInlineNode> _collectPlainSlice(
    int startIdx,
    int stopIdx,
    bool freezeResult,
  ) => _collectSlice(startIdx, stopIdx, freezeResult, null);

  /// [_collectSlice] through the scanner's [_TextMerge].
  @pragma('vm:never-inline')
  List<MarkdownInlineNode> _collectTrackedSlice(
    int startIdx,
    int stopIdx,
    bool freezeResult,
  ) {
    _countTrackedCollection();
    return _collectSlice(
      startIdx,
      stopIdx,
      freezeResult,
      _merge ??= _TextMerge(this),
    );
  }

  /// The loop of [_collectActiveSliceCoalesced], inlined into each of its
  /// two callers: with [merge], each merged text's runs and escaped smart
  /// punctuation are recorded through it; with none, the loop compiles
  /// without them.
  @pragma('vm:prefer-inline')
  List<MarkdownInlineNode> _collectSlice(
    int startIdx,
    int stopIdx,
    bool freezeResult,
    _TextMerge? merge,
  ) {
    int maxDepth = 0;
    TextNode? pending;
    StringBuffer? buf;
    SourceSpan? pendingSpan;
    List<MarkdownInlineNode>? out;

    int cur = startIdx;
    while (cur != -1 && cur != stopIdx) {
      final _InlineItem item = _items[cur];
      if (item.inlineDepth > maxDepth) {
        maxDepth = item.inlineDepth;
      }
      String? addText;
      SourceSpan? addSpan;
      TextNode? addTextNode;
      MarkdownInlineNode? nonTextNode;
      final MarkdownInlineNode? node = item._node;
      if (node == null) {
        final int dCount = item.delimCount;
        if (dCount > 0) {
          addText = _repeatDelimChar(item.delimChar, dCount);
          addSpan = _span(item.textStart, item.textEnd);
        }
      } else if (node is TextNode) {
        if (node.text.isNotEmpty) {
          addTextNode = node;
          addText = node.text;
          addSpan = node.span;
        }
      } else {
        nonTextNode = node;
      }
      if (addText != null) {
        final SourceSpan span = addSpan!;
        // Each scanned unit belongs to an item and a line end is a break,
        // so adjacent text items are adjacent in the source too.
        assert(
          pendingSpan == null || span.startOffset == pendingSpan.endOffset,
        );
        if (buf != null) {
          merge?.add(item, addTextNode, addText);
          buf.write(addText);
          final SourceSpan prev = pendingSpan!;
          _countInlineSpanAllocation();
          pendingSpan = createUncheckedSpan(
            startOffset: prev.startOffset,
            endOffset: span.endOffset,
            startLine: prev.startLine,
            endLine: span.endLine,
          );
        } else if (pending != null) {
          merge
            ?..open(pending)
            ..add(item, addTextNode, addText);
          buf = StringBuffer(pending.text)..write(addText);
          final SourceSpan prev = pendingSpan!;
          _countInlineSpanAllocation();
          pendingSpan = createUncheckedSpan(
            startOffset: prev.startOffset,
            endOffset: span.endOffset,
            startLine: prev.startLine,
            endLine: span.endLine,
          );
          pending = null;
        } else {
          pending = addTextNode ?? TextNode(addText, span: span);
          pendingSpan = span;
          merge?.start(item, addText);
        }
      } else if (nonTextNode != null) {
        if (buf != null) {
          out ??= <MarkdownInlineNode>[];
          out.add(_mergedText(buf, pendingSpan!, merge));
          buf = null;
          pending = null;
          pendingSpan = null;
        } else if (pending != null) {
          out ??= <MarkdownInlineNode>[];
          out.add(merge == null ? pending : merge.keep(pending));
          pending = null;
          pendingSpan = null;
        }
        out ??= <MarkdownInlineNode>[];
        out.add(nonTextNode);
      }
      cur = item.nextActive;
    }

    _lastCollectedMaxDepth = maxDepth;

    if (out == null) {
      final TextNode? only = buf != null
          ? _mergedText(buf, pendingSpan!, merge)
          : pending == null || merge == null
          ? pending
          : merge.keep(pending);
      if (only == null) {
        return emptyFrozenInlineList;
      }
      return freezeResult
          ? freezeSingleton<MarkdownInlineNode>(only)
          : <MarkdownInlineNode>[only];
    }

    if (buf != null) {
      out.add(_mergedText(buf, pendingSpan!, merge));
    } else if (pending != null) {
      out.add(merge == null ? pending : merge.keep(pending));
    }
    if (!freezeResult) {
      return out;
    }
    if (out.length == 1) {
      return freezeSingleton<MarkdownInlineNode>(out[0]);
    }
    return freezeFreshList<MarkdownInlineNode>(out);
  }

  /// The bookkeeping of the text merge in [_collectActiveSliceCoalesced]
  /// that runs or escaped smart punctuation need; made by the first
  /// collection that needs it and kept for the scanner's life.
  _TextMerge? _merge;

  /// The text node of the merged text [buf] over [span], with the runs and
  /// escaped smart punctuation [merge] gathered for it recorded.
  @pragma('vm:prefer-inline')
  TextNode _mergedText(StringBuffer buf, SourceSpan span, _TextMerge? merge) {
    final TextNode node = TextNode(buf.toString(), span: span);
    return merge == null ? node : merge.keep(node);
  }

  // ===========================================================================
  // Escaped smart punctuation: the characters smart punctuation keeps
  // ===========================================================================

  /// Records [literals] as the positions of escaped smart punctuation in
  /// [node]'s text, making [_smartLiterals] when it is null.
  void _recordSmartLiterals(TextNode node, Int32List literals) {
    Map<TextNode, Int32List>? table = _smartLiterals;
    if (table == null) {
      _countSmartLiteralTable();
      table = _smartLiterals = Map<TextNode, Int32List>.identity();
    }
    table[node] = literals;
  }

  /// The positions of escaped smart punctuation recorded for [node]'s text,
  /// or null when it holds none.
  @pragma('vm:prefer-inline')
  Int32List? _smartLiteralsOf(TextNode node) => _smartLiterals?[node];

  /// Whether the block keeps the positions of the escaped smart punctuation
  /// a collection takes in: when a smart punctuation walk may read them,
  /// because the block holds an unescaped smart candidate. Once the scan is
  /// done that is the scan's own answer; while it collects a link's content,
  /// a candidate after the link also counts, found ahead in the input as
  /// written, so a quote in a later code span or raw HTML counts too and the
  /// positions are then dropped unread (see [_finishPostPasses]).
  bool _keepsSmartLiterals() =>
      _sawSmartPunct || (_unscannedFrom >= 0 && _smartCandidateAhead());

  /// Whether the input from [_unscannedFrom] holds a `'` or `"`, a `--` or a
  /// `...` that no backslash escapes. The first answer is kept for the
  /// block: the first look-ahead finding one makes the record of positions,
  /// so a later answer changes nothing but how many positions are recorded,
  /// and one finding none means none lies after any later link either. A
  /// block reads its input ahead at most once.
  bool _smartCandidateAhead() {
    if (_smartAhead == -1) {
      _smartAhead = _nextSmartCandidate(input, _unscannedFrom) == -1 ? 0 : 1;
    }
    return _smartAhead == 1;
  }

  /// The offset of the first `'` or `"`, `--` or `...` in [s] from [from]
  /// that no backslash escapes, or -1. [from] is where a scan unit starts,
  /// so a backslash read there starts an escape.
  static int _nextSmartCandidate(String s, int from) {
    final int len = s.length;
    int i = from;
    while (i < len) {
      final int cu = s.codeUnitAt(i);
      if (cu == 0x5C) {
        i += i + 1 < len && isAsciiPunctuation(s.codeUnitAt(i + 1)) ? 2 : 1;
        continue;
      }
      if (cu == 0x22 ||
          cu == 0x27 ||
          (cu == 0x2D && i + 1 < len && s.codeUnitAt(i + 1) == 0x2D) ||
          (cu == 0x2E &&
              i + 2 < len &&
              s.codeUnitAt(i + 1) == 0x2E &&
              s.codeUnitAt(i + 2) == 0x2E)) {
        return i;
      }
      i++;
    }
    return -1;
  }

  /// The positions of [literals], those of one text, that lie from [start]
  /// to [end] (exclusive), moved to their place in that slice, or null when
  /// none does.
  static Int32List? _sliceSmartLiterals(
    Int32List literals,
    int start,
    int end,
  ) {
    int lo = 0;
    int hi = literals.length;
    while (lo < hi) {
      final int mid = (lo + hi) >> 1;
      if (literals[mid] < start) {
        lo = mid + 1;
      } else {
        hi = mid;
      }
    }
    int k = lo;
    while (k < literals.length && literals[k] < end) {
      k++;
    }
    if (k == lo) {
      return null;
    }
    final Int32List slice = Int32List(k - lo);
    for (int j = lo; j < k; j++) {
      slice[j - lo] = literals[j] - start;
    }
    return slice;
  }

  /// The positions of [literals] in a text rewritten by [edits] (see
  /// [_DecodedRuns.rewrite]), each moved past the edits before it; a
  /// position inside an edit goes with the text the edit replaces. Null when
  /// none is left.
  static Int32List? _rewrittenSmartLiterals(
    Int32List literals,
    List<int> edits,
  ) {
    final List<int> moved = <int>[];
    int e = 0;
    int shift = 0;
    for (int k = 0; k < literals.length; k++) {
      final int p = literals[k];
      while (e < edits.length && edits[e + 1] <= p) {
        shift += edits[e + 2] - (edits[e + 1] - edits[e]);
        e += 3;
      }
      if (e < edits.length && edits[e] <= p) {
        continue;
      }
      moved.add(p + shift);
    }
    return moved.isEmpty ? null : Int32List.fromList(moved);
  }

  // ===========================================================================
  // Decoded runs: where the text of a text node came from
  // ===========================================================================

  /// What [_recordWholeRun] records for a node whose whole text is one run
  /// read from its whole span, in place of a list of its own: [_runsOf]
  /// writes that run out for a reader, and a collection writes it in place
  /// into the runs of the node it merges. Told apart by identity; no list
  /// of runs holds a negative offset.
  static const List<int> _wholeRun = <int>[-1, -1, -1, -1];

  /// A new, empty list of runs (see [_DecodedRuns]).
  static List<int> _newRuns() {
    _countDecodedRunScratchAllocation();
    return <int>[];
  }

  /// Records [runs] as the decoded runs of [node].
  @pragma('vm:never-inline')
  void _recordRuns(TextNode node, List<int> runs) {
    Map<TextNode, List<int>>? map = _runsByNode;
    if (map == null) {
      _countDecodedRunScratchAllocation();
      map = _runsByNode = Map<TextNode, List<int>>.identity();
    }
    map[node] = runs;
    _hasRuns = true;
  }

  /// The decoded runs recorded for [node] as [_recordRuns] holds them,
  /// [_wholeRun] included, or null when its text is a copy of its span's
  /// source.
  @pragma('vm:prefer-inline')
  List<int>? _recordedRunsOf(TextNode node) =>
      _hasRuns ? _runsByNode![node] : null;

  /// The decoded runs recorded for [node], with a [_wholeRun] written out,
  /// or null when its text is a copy of its span's source.
  List<int>? _runsOf(TextNode node) {
    final List<int>? runs = _recordedRunsOf(node);
    return identical(runs, _wholeRun)
        ? _appendRuns(_newRuns(), node, runs!, 0)
        : runs;
  }

  /// [into] with [runs], the runs recorded for [node], appended as the runs
  /// of a text holding [node]'s text from the position [at]; a [_wholeRun]
  /// is written as the one run of [node]'s whole text and span.
  static List<int> _appendRuns(
    List<int> into,
    TextNode node,
    List<int> runs,
    int at,
  ) {
    if (identical(runs, _wholeRun)) {
      final SourceSpan span = node.span;
      return into
        ..add(at)
        ..add(at + node.text.length)
        ..add(span.startOffset)
        ..add(span.endOffset);
    }
    for (int k = 0; k < runs.length; k += _DecodedRuns.stride) {
      into
        ..add(runs[k] + at)
        ..add(runs[k + 1] + at)
        ..add(runs[k + 2])
        ..add(runs[k + 3]);
    }
    return into;
  }

  /// Records the whole text of [node] as one run read from its whole span:
  /// an escape, a character reference or the `(` of a backslash math
  /// opener, which a cut never splits. It records [_wholeRun], so the
  /// record allocates no list of runs.
  @pragma('vm:prefer-inline')
  void _recordWholeRun(TextNode node) {
    if (_recordsRuns) {
      _recordRuns(node, _wholeRun);
    }
  }

  /// Records the runs of [node], whose text copies the text positions
  /// [start] to [end] (exclusive) of a text with the segment table [segs]
  /// and the base [mapBase], where that stretch does not copy its source:
  /// one run per synthesised segment (an unescaped pipe or a tab's spaces)
  /// and one with no text for the source between two copy segments, such as
  /// a container prefix after a line end. [from] is the offset in [segs] of
  /// a segment to look [start] up from (see [TextSourceMap.segmentFrom]).
  void _recordTableRuns(
    TextNode node,
    int mapBase,
    Int32List segs,
    int from,
    int start,
    int end,
  ) {
    final List<int>? runs = _tableRuns(
      node.span.startOffset,
      mapBase,
      segs,
      from,
      start,
      end,
    );
    if (runs != null) {
      _recordRuns(node, runs);
    }
  }

  /// The runs [_recordTableRuns] records for a text whose span starts at
  /// [sourceStart], or null when it has none or no runs are recorded.
  @pragma('vm:never-inline')
  List<int>? _tableRuns(
    int sourceStart,
    int mapBase,
    Int32List segs,
    int from,
    int start,
    int end,
  ) {
    if (end <= start || !_recordsRuns) {
      return null;
    }
    List<int>? runs;
    int seg = TextSourceMap.segmentFrom(segs, from, start);
    int sourceEnd = sourceStart;
    int p = start;
    while (p < end) {
      final int segEnd = TextSourceMap.segmentEndInTable(segs, seg);
      final int pieceEnd = segEnd < end ? segEnd : end;
      final int source = TextSourceMap.sourceStartInTable(
        mapBase,
        segs,
        seg,
        p,
      );
      if (source != sourceEnd) {
        (runs ??= _newRuns())
          ..add(p - start)
          ..add(p - start)
          ..add(sourceEnd)
          ..add(source);
      }
      if (TextSourceMap.isCopyInTable(segs, seg)) {
        sourceEnd = source + (pieceEnd - p);
      } else {
        sourceEnd = TextSourceMap.sourceEndThroughInTable(
          mapBase,
          segs,
          seg,
          pieceEnd,
        );
        (runs ??= _newRuns())
          ..add(p - start)
          ..add(pieceEnd - start)
          ..add(source)
          ..add(sourceEnd);
      }
      p = pieceEnd;
      seg += 2;
    }
    return runs;
  }

  /// [_recordTableRuns] of [node] through the bound segment table, when the
  /// text positions [start] to [end] (exclusive) it copies do not lie inside
  /// the copy segment at the cursor. Read right after [_span] of the same
  /// range, which leaves the cursor at that segment when one copy segment
  /// holds the range.
  ///
  /// The two field tests are made in place, and the rest out of line, so a
  /// text appended with no segment table bound takes no more than those.
  @pragma('vm:prefer-inline')
  void _noteTableRuns(TextNode node, int start, int end) {
    if (_recordsRuns && _runBase < 0) {
      _noteSegmentTableRuns(node, start, end);
    }
  }

  /// [_noteTableRuns] past its two field tests.
  @pragma('vm:never-inline')
  void _noteSegmentTableRuns(TextNode node, int start, int end) {
    if (!_inCursorSegment(start, end)) {
      _recordTableRuns(node, _mapBase, _mapSegs!, _segCursor, start, end);
    }
  }

  /// The runs [_noteTableRuns] records for the text positions [start] to
  /// [end] (exclusive) whose span starts at [sourceStart], or null when it
  /// records none; read at the same point.
  List<int>? _boundTableRuns(int sourceStart, int start, int end) =>
      _runBase < 0 && !_inCursorSegment(start, end)
      ? _tableRuns(sourceStart, _mapBase, _mapSegs!, _segCursor, start, end)
      : null;

  /// The piece of [node]'s text from [start] to [end] (exclusive) that a
  /// post pass or the trim before a line end cuts from it, spanning the
  /// source of that slice on the node's lines: read through [reader], the
  /// reader of the node's runs, or for a node with none (a copy of its
  /// source) from its span start one to one. When [keepRuns] is true (runs
  /// are read after the cut), the piece keeps the slice of the node's runs.
  /// Pieces of one node are cut in text order.
  ///
  /// Every table kept per text node is cut here, so each cut point is
  /// computed once: the runs, and the positions of escaped smart punctuation
  /// ([_smartLiterals]), which a piece keeps unless [keepLiterals] is false
  /// (an autolink's label, which smart punctuation never rewrites).
  TextNode _cutText(
    TextNode node,
    _DecodedRunReader? reader,
    int start,
    int end,
    bool keepRuns, {
    bool keepLiterals = true,
  }) {
    final SourceSpan span = node.span;
    final int sourceStart;
    final int sourceEnd;
    List<int>? runs;
    if (reader == null) {
      sourceStart = span.startOffset + start;
      sourceEnd = span.startOffset + end;
    } else {
      sourceStart = reader.startOf(start);
      if (keepRuns) {
        runs = reader.runsOf(start, end);
      }
      sourceEnd = reader.endOf(end);
    }
    final TextNode piece = TextNode(
      node.text.substring(start, end),
      span: _runSpan(span, sourceStart, sourceEnd),
    );
    if (runs != null) {
      _recordRuns(piece, runs);
    }
    if (keepLiterals) {
      final Int32List? literals = _smartLiteralsOf(node);
      if (literals != null) {
        final Int32List? slice = _sliceSmartLiterals(literals, start, end);
        if (slice != null) {
          _recordSmartLiterals(piece, slice);
        }
      }
    }
    return piece;
  }

  /// The reader of [node]'s runs, or null when its text copies its source.
  _DecodedRunReader? _runReaderOf(TextNode node) {
    final List<int>? runs = _runsOf(node);
    return runs == null ? null : _DecodedRunReader(runs, node.span.startOffset);
  }

  // ===========================================================================
  // GFM Extended Autolinks Post-Processor (cmark-gfm 0.29.0.gfm.13)
  // ===========================================================================

  List<MarkdownInlineNode> _applyGfmAutolinks(
    List<MarkdownInlineNode> nodes, {
    int rawCodeSkipDepth = 0,
  }) {
    List<MarkdownInlineNode>? out;
    final int len = nodes.length;
    final bool trackRawCode = options.resolveHtml;
    int skipDepth = rawCodeSkipDepth;
    for (int idx = 0; idx < len; idx++) {
      final MarkdownInlineNode node = nodes[idx];
      if (trackRawCode && node is RawHtmlInlineNode) {
        final int delta = _rawCodeSkipTagDelta(node.html);
        if (delta != 0) {
          skipDepth += delta;
          if (skipDepth < 0) {
            skipDepth = 0;
          }
        }
        out?.add(node);
        continue;
      }
      if (skipDepth > 0) {
        out?.add(node);
        continue;
      }
      if (node is TextNode) {
        final List<MarkdownInlineNode>? autolinked = _autolinkTextNodeOrNull(
          node,
        );
        if (autolinked != null) {
          out ??= nodes.sublist(0, idx);
          out.addAll(_recordPostPassReplacement(node, autolinked));
          continue;
        }
      } else if (node is EmphasisNode) {
        final List<MarkdownInlineNode> mapped = _applyGfmAutolinks(
          node.children,
          rawCodeSkipDepth: skipDepth,
        );
        if (!identical(mapped, node.children)) {
          out ??= nodes.sublist(0, idx);
          out.add(
            createFrozenEmphasisNode(
              children: freezeFreshList(mapped),
              delimiter: node.delimiter,
              span: node.span,
            ),
          );
          continue;
        }
      } else if (node is StrongNode) {
        final List<MarkdownInlineNode> mapped = _applyGfmAutolinks(
          node.children,
          rawCodeSkipDepth: skipDepth,
        );
        if (!identical(mapped, node.children)) {
          out ??= nodes.sublist(0, idx);
          out.add(
            createFrozenStrongNode(
              children: freezeFreshList(mapped),
              delimiter: node.delimiter,
              span: node.span,
            ),
          );
          continue;
        }
      } else if (node is StrikethroughNode) {
        final List<MarkdownInlineNode> mapped = _applyGfmAutolinks(
          node.children,
          rawCodeSkipDepth: skipDepth,
        );
        if (!identical(mapped, node.children)) {
          out ??= nodes.sublist(0, idx);
          out.add(
            createFrozenStrikethroughNode(
              children: freezeFreshList(mapped),
              span: node.span,
            ),
          );
          continue;
        }
      } else if (node is HighlightNode) {
        final List<MarkdownInlineNode> mapped = _applyGfmAutolinks(
          node.children,
          rawCodeSkipDepth: skipDepth,
        );
        if (!identical(mapped, node.children)) {
          out ??= nodes.sublist(0, idx);
          out.add(
            createFrozenHighlightNode(
              children: freezeFreshList(mapped),
              span: node.span,
            ),
          );
          continue;
        }
      } else if (node is SubscriptNode) {
        final List<MarkdownInlineNode> mapped = _applyGfmAutolinks(
          node.children,
          rawCodeSkipDepth: skipDepth,
        );
        if (!identical(mapped, node.children)) {
          out ??= nodes.sublist(0, idx);
          out.add(
            createFrozenSubscriptNode(
              children: freezeFreshList(mapped),
              span: node.span,
            ),
          );
          continue;
        }
      } else if (node is SuperscriptNode) {
        final List<MarkdownInlineNode> mapped = _applyGfmAutolinks(
          node.children,
          rawCodeSkipDepth: skipDepth,
        );
        if (!identical(mapped, node.children)) {
          out ??= nodes.sublist(0, idx);
          out.add(
            createFrozenSuperscriptNode(
              children: freezeFreshList(mapped),
              span: node.span,
            ),
          );
          continue;
        }
      } else if (node is AnchorInlineNode) {
        final List<MarkdownInlineNode> ch = rawAnchorChildren(node);
        if (ch.isNotEmpty) {
          final List<MarkdownInlineNode> mapped = _applyGfmAutolinks(
            ch,
            rawCodeSkipDepth: skipDepth,
          );
          if (!identical(mapped, ch)) {
            out ??= nodes.sublist(0, idx);
            out.add(
              createFrozenAnchorInlineNode(
                id: node.id,
                name: node.name,
                children: freezeFreshList(mapped),
                hasExplicitId: rawAnchorHasExplicitId(node),
                span: node.span,
              ),
            );
            continue;
          }
        }
      }
      out?.add(node);
    }
    return out ?? nodes;
  }

  /// `1` for a raw start tag of code, whose text the autolink pass leaves
  /// alone, `-1` for its end tag, and `0` for any other raw HTML.
  static int _rawCodeSkipTagDelta(String html) => switch (_rawTagName(html)) {
    'code' || 'tt' || 'samp' || 'var' => html.codeUnitAt(1) == 0x2F ? -1 : 1,
    _ => 0,
  };

  /// `1` for a raw start tag of code, whose text the emoji pass leaves
  /// alone, `-1` for its end tag, and `0` for any other raw HTML.
  static int _emojiSkipTagDelta(String html) {
    final String? tag = _rawTagName(html);
    if (tag == null || !isEmojiSkipHtmlTag(tag)) {
      return 0;
    }
    return html.codeUnitAt(1) == 0x2F ? -1 : 1;
  }

  /// The name of the raw tag [html] in lower case, or null when it is a
  /// comment or another construct with no tag name.
  static String? _rawTagName(String html) {
    if (html.length < 4 || html.codeUnitAt(0) != 0x3C) {
      return null;
    }
    final bool closing = html.codeUnitAt(1) == 0x2F;
    final int start = closing ? 2 : 1;
    int end = start;
    while (end < html.length && _isHtmlTagNameChar(html.codeUnitAt(end))) {
      end++;
    }
    return end == start ? null : html.substring(start, end).toLowerCase();
  }

  /// The nodes [node] becomes when its text holds extended autolinks: the
  /// links, each with its label, and the text around them, each cut from
  /// [node] by [_cutText] and spanning the source of its slice; the link and
  /// its label span the same slice. Null when it holds none.
  List<MarkdownInlineNode>? _autolinkTextNodeOrNull(TextNode node) {
    final String text = node.text;
    final int len = text.length;
    List<MarkdownInlineNode>? out;
    _DecodedRunReader? reader;
    int lastEmit = 0;
    int i = 0;

    while (i < len) {
      final int cu = text.codeUnitAt(i);
      // 1. Check `www.`
      if ((cu == 0x77 || cu == 0x57) &&
          i + 3 < len &&
          text.codeUnitAt(i + 3) == 0x2E &&
          _matchesCaseInsensitiveAt(text, i, 'www.') &&
          _isValidAutolinkStart(text, i)) {
        final ({String url, String label, int end})? match =
            _scanGfmUrlAutolink(
              text,
              i,
              prefixLen: 0,
              schemePrefix: 'http://',
              allowSingleSegmentDomain: false,
            );
        if (match != null) {
          if (out == null) {
            out = <MarkdownInlineNode>[];
            reader = _runReaderOf(node);
          }
          _emitAutolink(out, node, reader, lastEmit, match.url, i, match.end);
          lastEmit = i = match.end;
          continue;
        }
      }

      // 2. Check `http://`, `https://`, `ftp://`
      if (((cu == 0x68 || cu == 0x48) &&
              i + 6 < len &&
              (text.codeUnitAt(i + 1) | 0x20) == 0x74) ||
          ((cu == 0x66 || cu == 0x46) &&
              i + 5 < len &&
              text.codeUnitAt(i + 3) == 0x3A)) {
        int? schemeLen;
        if (_matchesCaseInsensitiveAt(text, i, 'https://')) {
          schemeLen = 8;
        } else if (_matchesCaseInsensitiveAt(text, i, 'http://')) {
          schemeLen = 7;
        } else if (_matchesCaseInsensitiveAt(text, i, 'ftp://')) {
          schemeLen = 6;
        }
        if (schemeLen != null && _isValidAutolinkStart(text, i)) {
          final ({String url, String label, int end})? match =
              _scanGfmUrlAutolink(
                text,
                i,
                prefixLen: schemeLen,
                schemePrefix: '',
                allowSingleSegmentDomain: true,
              );
          if (match != null) {
            if (out == null) {
              out = <MarkdownInlineNode>[];
              reader = _runReaderOf(node);
            }
            _emitAutolink(out, node, reader, lastEmit, match.url, i, match.end);
            lastEmit = i = match.end;
            continue;
          }
        }
      }

      // 3. Check `mailto:` / `xmpp:` or email `@`
      if (cu == 0x40) {
        final ({String href, String label, int start, int end})? emailMatch =
            _scanGfmEmailAt(text, i, minStart: lastEmit);
        if (emailMatch != null) {
          if (out == null) {
            out = <MarkdownInlineNode>[];
            reader = _runReaderOf(node);
          }
          _emitAutolink(
            out,
            node,
            reader,
            lastEmit,
            emailMatch.href,
            emailMatch.start,
            emailMatch.end,
          );
          lastEmit = i = emailMatch.end;
          continue;
        }
      }

      i++;
    }

    if (out == null) {
      return null;
    }
    if (lastEmit < len) {
      out.add(_cutText(node, reader, lastEmit, len, _runsReadLater));
    }
    return out;
  }

  /// Adds to [out] the extended autolink to [destination] over the slice
  /// [start] to [end] of [node]'s text, after the text from [lastEmit] to
  /// [start], each cut by [_cutText] through [reader]; the link spans its
  /// label's slice.
  void _emitAutolink(
    List<MarkdownInlineNode> out,
    TextNode node,
    _DecodedRunReader? reader,
    int lastEmit,
    String destination,
    int start,
    int end,
  ) {
    if (start > lastEmit) {
      out.add(_cutText(node, reader, lastEmit, start, _runsReadLater));
    }
    final TextNode label = _cutText(
      node,
      reader,
      start,
      end,
      _runsReadLater,
      keepLiterals: false,
    );
    out.add(
      resolver._makeLinkNode(
        rawDestination: destination,
        isAutolink: true,
        children: freezeSingleton<MarkdownInlineNode>(label),
        span: label.span,
      ),
    );
  }

  bool _isValidAutolinkStart(String text, int index) {
    if (index == 0) {
      return true;
    }
    final int prev = codePointBefore(text, index);
    return isUnicodeWhitespace(prev) ||
        prev == 0x2A || // *
        prev == 0x5F || // _
        prev == 0x7E || // ~
        prev == 0x28 || // (
        prev == 0x22 || // "
        prev == 0x27 || // '
        prev == 0x3A || // :
        prev == 0x2F; // /
  }

  ({String url, String label, int end})? _scanGfmUrlAutolink(
    String text,
    int start, {
    required int prefixLen,
    required String schemePrefix,
    required bool allowSingleSegmentDomain,
  }) {
    final int len = text.length;
    final int domainStart = start + prefixLen;
    if (domainStart >= len) {
      return null;
    }
    // Scan domain up to `/`, `?`, `#`, whitespace, `<`, or invalid domain char.
    int i = domainStart;
    final List<String> segments = <String>[];
    final StringBuffer currentSeg = StringBuffer();

    while (i < len) {
      final int cp = codePointAt(text, i);
      final int step = cp > 0xFFFF ? 2 : 1;
      if (cp == 0x2E) {
        // '.'
        if (currentSeg.isEmpty) {
          break;
        }
        segments.add(currentSeg.toString());
        currentSeg.clear();
        i += step;
      } else if ((cp >= 0x80 && !isUnicodeWhitespace(cp)) ||
          isAsciiAlnum(cp) ||
          cp == 0x5F ||
          cp == 0x2D) {
        // alnum, non-ASCII non-whitespace (e.g. IDNs/emoji), '_', '-'
        currentSeg.write(String.fromCharCode(cp));
        i += step;
      } else {
        break;
      }
    }
    if (currentSeg.isNotEmpty) {
      segments.add(currentSeg.toString());
    } else if (i > domainStart && text.codeUnitAt(i - 1) == 0x2E) {
      // Trailing dot right after domain is NOT part of domain.
      i--;
    }

    if (segments.isEmpty) {
      return null;
    }
    if (!allowSingleSegmentDomain && segments.length < 2) {
      return null;
    }
    // No underscores allowed in the last two segments of the domain.
    final int checkFrom = segments.length >= 2 ? segments.length - 2 : 0;
    for (int s = checkFrom; s < segments.length; s++) {
      if (segments[s].contains('_')) {
        return null;
      }
    }

    // Consume path/query/fragment: zero or more non-whitespace non-'<' chars.
    int end = i;
    while (end < len) {
      final int cp = codePointAt(text, end);
      if (isUnicodeWhitespace(cp) || cp == 0x3C) {
        break;
      }
      end += cp > 0xFFFF ? 2 : 1;
    }

    // Extended autolink path validation (trailing punctuation, balanced parens,
    // and trailing entity-like `&word;` exclusion).
    while (end > start + prefixLen) {
      final int lastCu = text.codeUnitAt(end - 1);
      if (lastCu == 0x3F || // ?
          lastCu == 0x21 || // !
          lastCu == 0x2E || // .
          lastCu == 0x2C || // ,
          lastCu == 0x3A || // :
          lastCu == 0x2A || // *
          lastCu == 0x5F || // _
          lastCu == 0x7E || // ~
          lastCu == 0x27 || // '
          lastCu == 0x22) {
        // "
        end--;
        continue;
      }
      if (lastCu == 0x29) {
        int openCount = 0;
        int closeCount = 0;
        for (int k = start; k < end; k++) {
          final int c = text.codeUnitAt(k);
          if (c == 0x28) {
            openCount++;
          } else if (c == 0x29) {
            closeCount++;
          }
        }
        if (closeCount > openCount) {
          end--;
          continue;
        }
      }
      if (lastCu == 0x3B) {
        // Semicolon preceded by `&[A-Za-z0-9]+`.
        int k = end - 2;
        while (k >= start && isAsciiAlnum(text.codeUnitAt(k))) {
          k--;
        }
        if (k >= start && text.codeUnitAt(k) == 0x26 && k < end - 2) {
          end = k;
          continue;
        }
      }
      break;
    }

    if (end <= domainStart) {
      return null;
    }
    final String label = text.substring(start, end);
    return (url: '$schemePrefix$label', label: label, end: end);
  }

  ({String href, String label, int start, int end})? _scanGfmEmailAt(
    String text,
    int atPos, {
    required int minStart,
  }) {
    // Scan local-part backwards: [A-Za-z0-9._+-]+
    int localStart = atPos;
    while (localStart > minStart) {
      final int cu = text.codeUnitAt(localStart - 1);
      if (isAsciiAlnum(cu) ||
          cu == 0x2E ||
          cu == 0x2D ||
          cu == 0x5F ||
          cu == 0x2B) {
        localStart--;
      } else {
        break;
      }
    }
    if (localStart == atPos) {
      return null;
    }

    // Check optional `mailto:` or `xmpp:` prefix right before localStart.
    String scheme = 'mailto:';
    int fullStart = localStart;
    bool isXmpp = false;
    if (localStart >= minStart + 7 &&
        _matchesCaseInsensitiveAt(text, localStart - 7, 'mailto:') &&
        (localStart - 7 == minStart ||
            !isAsciiAlnum(text.codeUnitAt(localStart - 8)))) {
      fullStart = localStart - 7;
    } else if (localStart >= minStart + 5 &&
        _matchesCaseInsensitiveAt(text, localStart - 5, 'xmpp:') &&
        (localStart - 5 == minStart ||
            !isAsciiAlnum(text.codeUnitAt(localStart - 6)))) {
      fullStart = localStart - 5;
      scheme = 'xmpp:';
      isXmpp = true;
    }

    // Scan domain after `@`: [A-Za-z0-9._-]+ with at least one `.`.
    int domainEnd = atPos + 1;
    int dots = 0;
    while (domainEnd < text.length) {
      final int cu = text.codeUnitAt(domainEnd);
      if (isAsciiAlnum(cu) || cu == 0x2D || cu == 0x5F) {
        domainEnd++;
      } else if (cu == 0x2E) {
        // Consecutive dots or dot right after `@` not allowed.
        if (domainEnd == atPos + 1 || text.codeUnitAt(domainEnd - 1) == 0x2E) {
          break;
        }
        dots++;
        domainEnd++;
      } else {
        break;
      }
    }

    // Trailing `.` excluded from email domain.
    if (domainEnd > atPos + 1 && text.codeUnitAt(domainEnd - 1) == 0x2E) {
      domainEnd--;
      dots--;
    }
    if (domainEnd <= atPos + 1 || dots < 1) {
      return null;
    }
    final int lastCu = text.codeUnitAt(domainEnd - 1);
    if (lastCu == 0x2D || lastCu == 0x5F) {
      return null;
    }

    // For `xmpp:`, optional `/resource` follows.
    int end = domainEnd;
    if (isXmpp && end < text.length && text.codeUnitAt(end) == 0x2F) {
      end++;
      while (end < text.length) {
        final int cu = text.codeUnitAt(end);
        if (isAsciiAlnum(cu) || cu == 0x2D || cu == 0x5F || cu == 0x2E) {
          end++;
        } else {
          break;
        }
      }
      if (text.codeUnitAt(end - 1) == 0x2E) {
        end--;
      }
    }

    final String label = text.substring(fullStart, end);
    final String address = text.substring(localStart, end);
    final String href = scheme == 'xmpp:' ? 'xmpp:$address' : 'mailto:$address';
    return (href: href, label: label, start: fullStart, end: end);
  }

  bool _matchesCaseInsensitiveAt(String text, int index, String pattern) {
    if (index + pattern.length > text.length) {
      return false;
    }
    for (int i = 0; i < pattern.length; i++) {
      int a = text.codeUnitAt(index + i);
      int b = pattern.codeUnitAt(i);
      if (a >= 0x41 && a <= 0x5A) {
        a += 0x20;
      }
      if (b >= 0x41 && b <= 0x5A) {
        b += 0x20;
      }
      if (a != b) {
        return false;
      }
    }
    return true;
  }

  // ===========================================================================
  // Extended Inline Post-Processors (Emoji, Smart Punctuation, Abbreviations)
  // ===========================================================================

  /// Replaces each emoji shortcode of the options' set in a text node by its
  /// emoji under `options.emojiRule`. The rewritten node keeps the node's span
  /// and, when the abbreviation pass reads runs after it, records each
  /// replacement as a run, and keeps the node's escaped smart punctuation
  /// outside the shortcodes (see [_rewriteRunsOf]). A shortcode inside a raw
  /// `<code>`, `<tt>` or `<pre>` stays as typed, as one in a code span does.
  List<MarkdownInlineNode> _applyEmojiShortcodes(
    List<MarkdownInlineNode> nodes,
  ) {
    _rawSkipDepth = 0;
    final Set<TextNode>? noEmoji = _noEmojiTextNodes;
    final MarkdownEmojiRule rule = options.emojiRule;
    // GitHub's rule reads a DOM text, which text nodes that touch and the
    // line feeds of soft breaks share: its verdict so far and the code unit
    // before the next node, -1 while the text holds only white space.
    int gate = emojiGateUndecided;
    int previous = -1;
    return _mapTextNodes(
      nodes,
      (TextNode t) {
        if (noEmoji != null && noEmoji.contains(t)) {
          return null;
        }
        if (rule == MarkdownEmojiRule.github) {
          if (gate == emojiGateUndecided) {
            gate = evalEmojiGatePiece(t.text, prevCodeUnit: previous);
          }
          if (gate != emojiGateOpen) {
            previous = nextEmojiGatePrevCodeUnit(t.text, previous);
            return null;
          }
        } else if (!t.text.contains(':')) {
          return null;
        }
        final Int32List? literals = _smartLiteralsOf(t);
        final ({String text, List<int>? edits})? expanded =
            expandEmojiShortcodes(
              t.text,
              options.emojiSet,
              gateAlreadyOpen: true,
              recordEdits: _runsReadLater || literals != null,
            );
        if (expanded == null) {
          return null;
        }
        _recorder?.flags |= resolutionDecodedFlag;
        return freezeSingleton<MarkdownInlineNode>(
          _rewriteRunsOf(
            t,
            TextNode(expanded.text, span: t.span),
            expanded.edits,
            literals: literals,
          ),
        );
      },
      _emojiSkipTagDelta,
      between: rule == MarkdownEmojiRule.any
          ? null
          : (MarkdownInlineNode? node) {
              if (node is SoftBreakNode && !options.softBreakAsHardBreak) {
                if (previous != -1) {
                  previous = 0x0A;
                }
                return;
              }
              gate = emojiGateUndecided;
              previous = -1;
            },
    );
  }

  /// [rewritten], the text node a pass made from [node] by the [edits]
  /// (see [_DecodedRuns.rewrite]; null when it made none that change the
  /// length), with its runs recorded when the abbreviation pass reads runs
  /// after the pass at hand: [node]'s runs moved past the edits, with one
  /// run per edit. [literals], [node]'s escaped smart punctuation when the
  /// smart punctuation walk reads it later, is recorded for [rewritten]
  /// moved past the edits; [edits] is not null when [literals] is given.
  TextNode _rewriteRunsOf(
    TextNode node,
    TextNode rewritten,
    List<int>? edits, {
    Int32List? literals,
  }) {
    if (literals != null) {
      final Int32List? moved = _rewrittenSmartLiterals(literals, edits!);
      if (moved != null) {
        _recordSmartLiterals(rewritten, moved);
      }
    }
    if (!_runsReadLater) {
      return rewritten;
    }
    if (edits == null) {
      // The text keeps its length and span, so the runs recorded for [node]
      // hold for [rewritten] as recorded.
      final List<int>? runs = _recordedRunsOf(node);
      if (runs != null) {
        _recordRuns(rewritten, runs);
      }
      return rewritten;
    }
    _countDecodedRunScratchAllocation();
    _recordRuns(
      rewritten,
      _DecodedRuns.rewrite(_runsOf(node), node.span.startOffset, edits),
    );
    return rewritten;
  }

  /// Replaces dashes, ellipses and straight quotes in the text of [nodes],
  /// the inlines of one block, by their typographic forms, in one walk over
  /// the inline tree.
  ///
  /// The walk carries the character a reader sees before the next text
  /// ([_smartBefore]) across every node of the block, the block's start
  /// counting as white space, so a quote reads what precedes it whichever
  /// inline element that is (see [_smartWalk]). Code is never rewritten: a
  /// code span, and the text of a list while a raw `<code>` (or `<tt>` under
  /// `resolveHtml`) is open in it or around it, read through the list's
  /// [RawTagScope].
  ///
  /// The dashes and dots it replaces are the edits
  /// [_smartDashAndEllipsisEdits] finds in one text node, written by
  /// [_writeSmartDashesAndEllipses], so the text and the runs it records come
  /// from one list. A rewritten node keeps the node's span and, when the
  /// abbreviation pass reads runs after it, records each of those edits as a
  /// run (see [_rewriteRunsOf]); a quote becomes one unit and maps one to
  /// one. Only the nodes whose text changes, and the containers holding
  /// them, are rebuilt.
  List<MarkdownInlineNode> _applySmartPunctuation(
    List<MarkdownInlineNode> nodes,
  ) {
    _countSmartPunctuationPass();
    _smartBefore = _smartBeforeSpace;
    return _smartWalk(nodes, false, 0);
  }

  /// [nodes], one sibling list, with smart punctuation applied, or [nodes]
  /// itself when nothing in it changes; [inCode] says whether the list is
  /// inside code, and [kbdDepth] how many keycaps hold it.
  ///
  /// Each node moves [_smartBefore] as a reader sees it:
  /// - text: its last character;
  /// - a hard, soft or inline break: white space;
  /// - an atom, which draws as one unit: a code span with content, inline
  ///   math, an image, a picture, a footnote reference and a keycap drawn as
  ///   a box (below [maxVisualKbdDepth]): a character that is not white
  ///   space. An empty code span moves nothing;
  /// - a container (emphasis, strong, strikethrough, highlight, a script, a
  ///   link, an autolink, an abbreviation, an anchor with content and a
  ///   keycap at or past [maxVisualKbdDepth]): what its children move it to,
  ///   so an empty one (`[](u)`) moves nothing;
  /// - a raw tag, a comment or an anchor with no content: nothing.
  ///
  /// Raw tags are read under every option set and pushed or popped on the
  /// list's own [RawTagScope], made at the first raw tag. A node is in code
  /// when [inCode] is set or the scope has a raw `<code>` open, and a
  /// container walked then is walked with its children in code, so a raw
  /// `<code>` reaches every element inside it.
  ///
  /// The text of an autolink is its address and is never rewritten; a
  /// keycap's own text is rewritten only under `resolveHtml`, where a
  /// keycap holds parsed inlines (a keycap read without it holds its text
  /// as written), and a keycap drawn as a box reads its own start as white
  /// space.
  List<MarkdownInlineNode> _smartWalk(
    List<MarkdownInlineNode> nodes,
    bool inCode,
    int kbdDepth,
  ) {
    List<MarkdownInlineNode>? out;
    RawTagScope? scope;
    bool code = inCode;
    final int len = nodes.length;
    for (int i = 0; i < len; i++) {
      final MarkdownInlineNode node = nodes[i];
      MarkdownInlineNode? rebuilt;
      switch (node) {
        case TextNode():
          rebuilt = _smartText(node, code);
          if (rebuilt != null) {
            _recorder?.flags |= resolutionDecodedFlag;
            rebuilt = _recordPostPassReplacement(
              node,
              freezeSingleton<MarkdownInlineNode>(rebuilt),
            )[0];
          }
        case SoftBreakNode() || HardBreakNode() || InlineBreakNode():
          _smartBefore = _smartBeforeSpace;
        case CodeSpanNode():
          // A span parsed from Markdown always holds a character; the check
          // keeps an empty one moving nothing, as the rule above states.
          if (node.literal.isNotEmpty) {
            _smartBefore = _smartBeforeAtom;
          }
        case MathInlineNode() ||
            ImageNode() ||
            PictureInlineNode() ||
            FootnoteRefNode():
          _smartBefore = _smartBeforeAtom;
        case RawHtmlInlineNode():
          final RawTagScope tags = scope ??= RawTagScope(
            resolveHtml: options.resolveHtml,
          );
          final RawInlineDirective directive = tags.read(node.html);
          if (tags.push(directive) == null) {
            tags.pop(directive.kind);
          }
          code = tags.inPreserve(inCode);
        case EmphasisNode():
          final List<MarkdownInlineNode> ch = rawEmphasisChildren(node);
          final List<MarkdownInlineNode> mapped = _smartWalk(
            ch,
            code,
            kbdDepth,
          );
          if (!identical(mapped, ch)) {
            rebuilt = createFrozenEmphasisNode(
              children: freezeFreshList(mapped),
              delimiter: node.delimiter,
              span: node.span,
            );
          }
        case StrongNode():
          final List<MarkdownInlineNode> ch = rawStrongChildren(node);
          final List<MarkdownInlineNode> mapped = _smartWalk(
            ch,
            code,
            kbdDepth,
          );
          if (!identical(mapped, ch)) {
            rebuilt = createFrozenStrongNode(
              children: freezeFreshList(mapped),
              delimiter: node.delimiter,
              span: node.span,
            );
          }
        case StrikethroughNode():
          final List<MarkdownInlineNode> ch = rawStrikethroughChildren(node);
          final List<MarkdownInlineNode> mapped = _smartWalk(
            ch,
            code,
            kbdDepth,
          );
          if (!identical(mapped, ch)) {
            rebuilt = createFrozenStrikethroughNode(
              children: freezeFreshList(mapped),
              span: node.span,
            );
          }
        case HighlightNode():
          final List<MarkdownInlineNode> ch = rawHighlightChildren(node);
          final List<MarkdownInlineNode> mapped = _smartWalk(
            ch,
            code,
            kbdDepth,
          );
          if (!identical(mapped, ch)) {
            rebuilt = createFrozenHighlightNode(
              children: freezeFreshList(mapped),
              span: node.span,
            );
          }
        case SubscriptNode():
          final List<MarkdownInlineNode> ch = rawSubscriptChildren(node);
          final List<MarkdownInlineNode> mapped = _smartWalk(
            ch,
            code,
            kbdDepth,
          );
          if (!identical(mapped, ch)) {
            rebuilt = createFrozenSubscriptNode(
              children: freezeFreshList(mapped),
              span: node.span,
            );
          }
        case SuperscriptNode():
          final List<MarkdownInlineNode> ch = rawSuperscriptChildren(node);
          final List<MarkdownInlineNode> mapped = _smartWalk(
            ch,
            code,
            kbdDepth,
          );
          if (!identical(mapped, ch)) {
            rebuilt = createFrozenSuperscriptNode(
              children: freezeFreshList(mapped),
              span: node.span,
            );
          }
        case LinkNode():
          final List<MarkdownInlineNode> ch = rawLinkChildren(node);
          final List<MarkdownInlineNode> mapped = _smartWalk(
            ch,
            code || node.isAutolink,
            kbdDepth,
          );
          if (!identical(mapped, ch)) {
            rebuilt = createBlockedLinkNodeFromExisting(
              node,
              children: freezeFreshList(mapped),
            );
          }
        case AbbrInlineNode():
          // The abbreviation pass runs after this one, so a block parsed
          // from Markdown holds no abbreviation here; the arm keeps one a
          // container, as the rule above states.
          final List<MarkdownInlineNode> ch = rawAbbrChildren(node);
          final List<MarkdownInlineNode> mapped = _smartWalk(
            ch,
            code,
            kbdDepth,
          );
          if (!identical(mapped, ch)) {
            rebuilt = createFrozenAbbrInlineNode(
              title: node.title,
              children: freezeFreshList(mapped),
              span: node.span,
            );
          }
        case AnchorInlineNode():
          final List<MarkdownInlineNode> ch = rawAnchorChildren(node);
          if (ch.isNotEmpty) {
            final List<MarkdownInlineNode> mapped = _smartWalk(
              ch,
              code,
              kbdDepth,
            );
            if (!identical(mapped, ch)) {
              rebuilt = createFrozenAnchorInlineNode(
                id: node.id,
                name: node.name,
                children: freezeFreshList(mapped),
                hasExplicitId: rawAnchorHasExplicitId(node),
                span: node.span,
              );
            }
          }
        case KbdInlineNode():
          final bool box = kbdDepth < maxVisualKbdDepth;
          if (options.resolveHtml) {
            if (box) {
              _smartBefore = _smartBeforeSpace;
            }
            final List<MarkdownInlineNode> ch = rawKbdChildren(node);
            final List<MarkdownInlineNode> mapped = _smartWalk(
              ch,
              code,
              kbdDepth + 1,
            );
            if (!identical(mapped, ch)) {
              rebuilt = createFrozenKbdInlineNode(
                children: freezeFreshList(mapped),
                span: node.span,
              );
            }
          }
          if (box) {
            _smartBefore = _smartBeforeAtom;
          }
      }
      if (rebuilt != null) {
        (out ??= nodes.sublist(0, i)).add(rebuilt);
      } else {
        out?.add(node);
      }
    }
    return out ?? nodes;
  }

  /// [node] with smart punctuation applied, or null when its text does not
  /// change or [inCode] says it is code; moves [_smartBefore] to the last
  /// character of its text. A character recorded in [_smartLiterals] for
  /// [node] is kept as written and is never part of a dash or an ellipsis;
  /// it is read as the character before what follows, as any other is.
  TextNode? _smartText(TextNode node, bool inCode) {
    final String text = node.text;
    final int len = text.length;
    if (len == 0) {
      return null;
    }
    final int before = _smartBefore;
    _smartBefore = codePointBefore(text, len);
    if (inCode) {
      return null;
    }
    final Int32List? literals = _smartLiteralsOf(node);
    // Turning a quote keeps the length, and a quote reads a dash or a dot
    // before it as it reads the dash or ellipsis that replaces it (neither
    // is white space, `(` or `[`), so the quotes are turned in [text] and
    // the dash edits, found in [text], apply to the result at the same
    // positions.
    String s = text;
    if (text.contains('"') || text.contains("'")) {
      s = _smartQuotes(text, before, literals);
    }
    final List<int>? edits = _smartDashAndEllipsisEdits(text, literals);
    if (edits != null) {
      s = _writeSmartDashesAndEllipses(s, edits);
    } else if (identical(s, text)) {
      return null;
    }
    return _rewriteRunsOf(node, TextNode(s, span: node.span), edits);
  }

  /// The edits (see [_DecodedRuns.rewrite]) by which smart punctuation
  /// replaces the dashes and dots of [text], or null when it replaces none:
  /// in each run of `-`, every `---` from its start by an em dash and a `--`
  /// left over by an en dash; in each run of `.`, every `...` from its start
  /// by an ellipsis. Each edit writes one unit. A position in [literals]
  /// (ascending, or null for none) belongs to no run.
  static List<int>? _smartDashAndEllipsisEdits(
    String text,
    Int32List? literals,
  ) {
    List<int>? edits;
    final int len = text.length;
    // The next literal position at or after the one read, or len.
    int literalAt = len;
    int literal = 0;
    if (literals != null && literals.isNotEmpty) {
      literalAt = literals[0];
    }
    int i = 0;
    while (i < len) {
      final int cu = text.codeUnitAt(i);
      if (cu != 0x2D && cu != 0x2E) {
        i++;
        continue;
      }
      while (literalAt < i) {
        literal++;
        literalAt = literal < literals!.length ? literals[literal] : len;
      }
      if (literalAt == i) {
        i++;
        continue;
      }
      // A run ends at the next literal position.
      final int runLimit = literalAt;
      int end = i + 1;
      while (end < runLimit && text.codeUnitAt(end) == cu) {
        end++;
      }
      while (end - i >= 3) {
        (edits ??= <int>[])
          ..add(i)
          ..add(i + 3)
          ..add(1);
        i += 3;
      }
      if (cu == 0x2D && end - i == 2) {
        (edits ??= <int>[])
          ..add(i)
          ..add(i + 2)
          ..add(1);
      }
      i = end;
    }
    return edits;
  }

  /// [text] with each of [edits], the edits [_smartDashAndEllipsisEdits]
  /// found in it, written: three dots as an ellipsis, three dashes as an em
  /// dash and two as an en dash.
  static String _writeSmartDashesAndEllipses(String text, List<int> edits) {
    final StringBuffer out = StringBuffer();
    int last = 0;
    for (int e = 0; e < edits.length; e += 3) {
      final int start = edits[e];
      final int end = edits[e + 1];
      out
        ..write(text.substring(last, start))
        ..write(
          text.codeUnitAt(start) == 0x2E
              ? '\u2026'
              : (end - start == 3 ? '\u2014' : '\u2013'),
        );
      last = end;
    }
    out.write(text.substring(last));
    return out.toString();
  }

  /// [s] with each straight quote turned: one that opens where the
  /// character before it is the start, white space, `(` or `[`, and one that
  /// closes everywhere else, so an apostrophe between two letters closes.
  /// [before] is the character before [s], as [_smartBefore] holds it. A
  /// quote at a position in [literals] (ascending, or null for none) is kept
  /// as written. Returns [s] itself when no quote turns.
  static String _smartQuotes(String s, int before, Int32List? literals) {
    final StringBuffer out = StringBuffer();
    bool turned = false;
    int literal = 0;
    for (int i = 0; i < s.length; i++) {
      final int cu = s.codeUnitAt(i);
      if (cu == 0x22 || cu == 0x27) {
        if (literals != null) {
          while (literal < literals.length && literals[literal] < i) {
            literal++;
          }
          if (literal < literals.length && literals[literal] == i) {
            out.writeCharCode(cu);
            continue;
          }
        }
        turned = true;
        final bool open = _smartQuoteOpensAfter(
          i == 0 ? before : codePointBefore(s, i),
        );
        if (cu == 0x22) {
          out.write(open ? '\u201C' : '\u201D');
        } else {
          out.write(open ? '\u2018' : '\u2019');
        }
      } else {
        out.writeCharCode(cu);
      }
    }
    return turned ? out.toString() : s;
  }

  /// Whether a straight quote after [before], a value of [_smartBefore],
  /// opens.
  static bool _smartQuoteOpensAfter(int before) =>
      before == _smartBeforeSpace ||
      before == 0x28 ||
      before == 0x5B ||
      (before >= 0 && isUnicodeWhitespace(before));

  /// Adds the text nodes of [replacement] to [suppressed], the text nodes a
  /// pass leaves alone, when it holds [oldNode].
  static void _keepSuppressed(
    Set<TextNode>? suppressed,
    TextNode oldNode,
    List<MarkdownInlineNode> replacement,
  ) {
    if (suppressed == null || !suppressed.contains(oldNode)) {
      return;
    }
    for (int i = 0; i < replacement.length; i++) {
      final MarkdownInlineNode piece = replacement[i];
      if (piece is TextNode) {
        suppressed.add(piece);
      }
    }
  }

  /// Records that a text pass put [pieces] in [oldNode]'s place, and answers
  /// the nodes to write there: [pieces], or copies of them that hold what
  /// [oldNode] stood for as typed ([typedInlineTextOf]) when the parse
  /// records it.
  @useResult
  List<MarkdownInlineNode> _recordPostPassReplacement(
    TextNode oldNode,
    List<MarkdownInlineNode> pieces,
  ) {
    final List<MarkdownInlineNode> replacement = _recordTypedTexts
        ? _withTypedText(pieces, typedInlineTextOf(oldNode) ?? oldNode.text)
        : pieces;
    _keepSuppressed(_noAbbrTextNodes, oldNode, replacement);
    _keepSuppressed(_noEmojiTextNodes, oldNode, replacement);
    if (_trackPostPassReplacements) {
      (_postPassReplacements ??=
              Map<TextNode, List<MarkdownInlineNode>>.identity())[oldNode] =
          replacement;
    }
    return replacement;
  }

  /// Copies of [pieces] holding [typed], the text of the one node they
  /// stand for: the first holds it all, the others the empty string. A copy
  /// keeps what the scan records of the piece's text.
  List<MarkdownInlineNode> _withTypedText(
    List<MarkdownInlineNode> pieces,
    String typed,
  ) {
    final List<MarkdownInlineNode> out = <MarkdownInlineNode>[];
    for (int i = 0; i < pieces.length; i++) {
      final MarkdownInlineNode piece = pieces[i];
      final MarkdownInlineNode copy = withTypedInlineText(
        piece,
        i == 0 ? typed : '',
      );
      if (piece is TextNode && copy is TextNode) {
        final Int32List? literals = _smartLiterals?[piece];
        if (literals != null) {
          _smartLiterals![copy] = literals;
        }
        final List<int>? runs = _hasRuns ? _runsByNode![piece] : null;
        if (runs != null) {
          _runsByNode![copy] = runs;
        }
      }
      out.add(copy);
    }
    return out;
  }

  /// [nodes], a block's inlines before its raw tags were paired, with each
  /// text node the text passes rewrote after the pairing as they left it:
  /// [replacements] holds what each pass made of a text node, which a later
  /// pass may have rewritten in turn.
  List<MarkdownInlineNode> _withPostPassReplacements(
    List<MarkdownInlineNode> nodes,
    Map<TextNode, List<MarkdownInlineNode>> replacements,
  ) {
    void addFinal(MarkdownInlineNode node, List<MarkdownInlineNode> out) {
      final List<MarkdownInlineNode>? next = node is TextNode
          ? replacements[node]
          : null;
      if (next == null) {
        out.add(node);
        return;
      }
      for (int i = 0; i < next.length; i++) {
        addFinal(next[i], out);
      }
    }

    return freezeFreshList(
      _mapTextNodes(nodes, (TextNode node) {
        if (!replacements.containsKey(node)) {
          return null;
        }
        final List<MarkdownInlineNode> out = <MarkdownInlineNode>[];
        addFinal(node, out);
        return out;
      }, null),
    );
  }

  /// Returns `+1` for a non-self-closing `<abbr>` start tag, `-1` for a
  /// `</abbr>` end tag, and `0` for any other raw HTML inline node. Only a
  /// tag whose name begins with `ab`, without regard to ASCII case, is read
  /// through the tag cursor.
  int _rawAbbrTagDelta(String rawHtml) {
    final int length = rawHtml.length;
    if (length < 6 || rawHtml.codeUnitAt(0) != 0x3C) {
      return 0;
    }
    final int nameStart = rawHtml.codeUnitAt(1) == 0x2F ? 2 : 1;
    if (length < nameStart + 5 ||
        rawHtml.codeUnitAt(nameStart) | 0x20 != 0x61 ||
        rawHtml.codeUnitAt(nameStart + 1) | 0x20 != 0x62) {
      return 0;
    }
    _countRawAbbrTagCursorRead();
    final HtmlTagCursor tag = _tagCursor..controlFree = resolver._controlFree;
    if (!tag.start(rawHtml, 0) || tag.name != 'abbr') {
      return 0;
    }
    if (tag.skipToEnd() < 0) {
      return 0;
    }
    if (tag.isEnd) {
      return -1;
    }
    if (tag.selfClosingSlash && !options.resolveHtml) {
      return 0;
    }
    return 1;
  }

  List<MarkdownInlineNode> _applyAbbreviations(List<MarkdownInlineNode> nodes) {
    final RegExp? abbrPattern = resolver.abbrPattern;
    if (abbrPattern == null) {
      return nodes;
    }
    _rawSkipDepth = 0;
    final Set<TextNode>? noAbbr = _noAbbrTextNodes;
    return _mapTextNodes(nodes, (TextNode t) {
      if (noAbbr != null && noAbbr.contains(t)) {
        return null;
      }
      List<MarkdownInlineNode>? out;
      _DecodedRunReader? reader;
      int last = 0;
      for (final Match m in abbrPattern.allMatches(t.text)) {
        final String abbr = m.group(1)!;
        final String? title = resolver.abbreviations[abbr];
        if (title == null) {
          break;
        }
        final bool taken = resolver.tryConsumeExpandedBytes(title.length);
        _recorder?.add(AbbreviationRead(abbr, title, refused: !taken));
        if (!taken) {
          break;
        }
        if (out == null) {
          out = <MarkdownInlineNode>[];
          reader = _runReaderOf(t);
        }
        if (m.start > last) {
          out.add(_cutText(t, reader, last, m.start, false));
        }
        final TextNode piece = _cutText(t, reader, m.start, m.end, false);
        out.add(
          createFrozenAbbrInlineNode(
            title: title,
            children: freezeSingleton<MarkdownInlineNode>(piece),
            span: piece.span,
          ),
        );
        last = m.end;
      }
      if (out == null) {
        return null;
      }
      if (last < t.text.length) {
        out.add(_cutText(t, reader, last, t.text.length, false));
      }
      return out;
    }, _rawAbbrTagDelta);
  }

  /// [nodes] with each text node [fn] replaces by its replacement, in every
  /// container a post-pass reads; [nodes] itself when [fn] replaces none.
  ///
  /// [rawSkipDelta] reads a raw tag as `1` when it opens an element whose
  /// text the pass leaves as it is, `-1` when it closes one and `0`
  /// otherwise. An element left open in one list reaches the lists after it.
  ///
  /// [between] takes each node that stands between text nodes, before its
  /// children, and null at the end of a list.
  List<MarkdownInlineNode> _mapTextNodes(
    List<MarkdownInlineNode> nodes,
    List<MarkdownInlineNode>? Function(TextNode) fn,
    int Function(String rawHtml)? rawSkipDelta, {
    void Function(MarkdownInlineNode?)? between,
  }) {
    List<MarkdownInlineNode>? out;
    final int len = nodes.length;
    for (int i = 0; i < len; i++) {
      final MarkdownInlineNode node = nodes[i];
      if (between != null && node is! TextNode) {
        between(node);
      }
      if (rawSkipDelta != null && node is RawHtmlInlineNode) {
        final int delta = rawSkipDelta(node.html);
        if (delta != 0) {
          _rawSkipDepth += delta;
          if (_rawSkipDepth < 0) {
            _rawSkipDepth = 0;
          }
        }
        out?.add(node);
        continue;
      }
      if (node is TextNode) {
        if (rawSkipDelta == null || _rawSkipDepth == 0) {
          final List<MarkdownInlineNode>? replacement = fn(node);
          if (replacement != null) {
            out ??= nodes.sublist(0, i);
            out.addAll(_recordPostPassReplacement(node, replacement));
            continue;
          }
        }
      } else if (node is EmphasisNode) {
        final List<MarkdownInlineNode> ch = node.children;
        final List<MarkdownInlineNode> mapped = _mapTextNodes(
          ch,
          fn,
          rawSkipDelta,
          between: between,
        );
        if (!identical(mapped, ch)) {
          out ??= nodes.sublist(0, i);
          out.add(
            createFrozenEmphasisNode(
              children: freezeFreshList(mapped),
              delimiter: node.delimiter,
              span: node.span,
            ),
          );
          continue;
        }
      } else if (node is StrongNode) {
        final List<MarkdownInlineNode> ch = node.children;
        final List<MarkdownInlineNode> mapped = _mapTextNodes(
          ch,
          fn,
          rawSkipDelta,
          between: between,
        );
        if (!identical(mapped, ch)) {
          out ??= nodes.sublist(0, i);
          out.add(
            createFrozenStrongNode(
              children: freezeFreshList(mapped),
              delimiter: node.delimiter,
              span: node.span,
            ),
          );
          continue;
        }
      } else if (node is StrikethroughNode) {
        final List<MarkdownInlineNode> ch = node.children;
        final List<MarkdownInlineNode> mapped = _mapTextNodes(
          ch,
          fn,
          rawSkipDelta,
          between: between,
        );
        if (!identical(mapped, ch)) {
          out ??= nodes.sublist(0, i);
          out.add(
            createFrozenStrikethroughNode(
              children: freezeFreshList(mapped),
              span: node.span,
            ),
          );
          continue;
        }
      } else if (node is HighlightNode) {
        final List<MarkdownInlineNode> ch = node.children;
        final List<MarkdownInlineNode> mapped = _mapTextNodes(
          ch,
          fn,
          rawSkipDelta,
          between: between,
        );
        if (!identical(mapped, ch)) {
          out ??= nodes.sublist(0, i);
          out.add(
            createFrozenHighlightNode(
              children: freezeFreshList(mapped),
              span: node.span,
            ),
          );
          continue;
        }
      } else if (node is SubscriptNode) {
        final List<MarkdownInlineNode> ch = node.children;
        final List<MarkdownInlineNode> mapped = _mapTextNodes(
          ch,
          fn,
          rawSkipDelta,
          between: between,
        );
        if (!identical(mapped, ch)) {
          out ??= nodes.sublist(0, i);
          out.add(
            createFrozenSubscriptNode(
              children: freezeFreshList(mapped),
              span: node.span,
            ),
          );
          continue;
        }
      } else if (node is SuperscriptNode) {
        final List<MarkdownInlineNode> ch = node.children;
        final List<MarkdownInlineNode> mapped = _mapTextNodes(
          ch,
          fn,
          rawSkipDelta,
          between: between,
        );
        if (!identical(mapped, ch)) {
          out ??= nodes.sublist(0, i);
          out.add(
            createFrozenSuperscriptNode(
              children: freezeFreshList(mapped),
              span: node.span,
            ),
          );
          continue;
        }
      } else if (node is LinkNode && !node.isAutolink) {
        final List<MarkdownInlineNode> ch = node.children;
        final List<MarkdownInlineNode> mapped = _mapTextNodes(
          ch,
          fn,
          rawSkipDelta,
          between: between,
        );
        if (!identical(mapped, ch)) {
          out ??= nodes.sublist(0, i);
          out.add(
            createBlockedLinkNodeFromExisting(
              node,
              children: freezeFreshList(mapped),
            ),
          );
          continue;
        }
      } else if (node is AnchorInlineNode) {
        final List<MarkdownInlineNode> ch = rawAnchorChildren(node);
        if (ch.isNotEmpty) {
          final List<MarkdownInlineNode> mapped = _mapTextNodes(
            ch,
            fn,
            rawSkipDelta,
            between: between,
          );
          if (!identical(mapped, ch)) {
            out ??= nodes.sublist(0, i);
            out.add(
              createFrozenAnchorInlineNode(
                id: node.id,
                name: node.name,
                children: freezeFreshList(mapped),
                hasExplicitId: rawAnchorHasExplicitId(node),
                span: node.span,
              ),
            );
            continue;
          }
        }
      } else if (options.resolveHtml && node is KbdInlineNode) {
        final List<MarkdownInlineNode> ch = node.children;
        if (ch.isNotEmpty) {
          final List<MarkdownInlineNode> mapped = _mapTextNodes(
            ch,
            fn,
            rawSkipDelta,
            between: between,
          );
          if (!identical(mapped, ch)) {
            out ??= nodes.sublist(0, i);
            out.add(
              createFrozenKbdInlineNode(
                children: freezeFreshList(mapped),
                span: node.span,
              ),
            );
            continue;
          }
        }
      }
      out?.add(node);
    }
    between?.call(null);
    return out ?? nodes;
  }
}

/// The layout of a text node's decoded runs, the record the inline scanner
/// keeps for each text node whose text is not a copy of its span's source.
///
/// A list of runs holds four ints per run, in text order:
/// `(textStart, textEnd, sourceStart, sourceEnd)`. The text positions are
/// relative to the node's text, the source offsets absolute. A run is a
/// stretch of the text read from a stretch of source it does not copy: an
/// escape (one unit from two), a character reference, an unescaped pipe of
/// a table cell, the emoji or smart punctuation a pass writes for its source,
/// the spaces a tab stands for, or (with no text, `textStart == textEnd`)
/// source the text skips, such as a container prefix after a line end.
/// The text between runs copies its source one to one, continuing from the
/// node's span start or the source end of the run before it. A run is cut
/// only at its edges: a position inside one starts at its source start and
/// ends at its source end.
abstract final class _DecodedRuns {
  /// The number of ints a run takes.
  static const int stride = 4;

  /// The runs of a text whose old text the [edits] rewrite, given the runs
  /// [old] of the old text (null when it copies its source) and the source
  /// offset [sourceStart] of the old text's start.
  ///
  /// [edits] holds three ints per edit, in text order and not overlapping:
  /// `(start, end, length)`, replacing the old text from `start` to `end`
  /// (exclusive) by `length` units. Each edit becomes one run, widened to
  /// take in whole any old run it cuts into, and every other old run moves
  /// with the text around it. One pass over both lists.
  static List<int> rewrite(List<int>? old, int sourceStart, List<int> edits) {
    final List<int> out = <int>[];
    final int oldLength = old?.length ?? 0;
    int k = 0;
    // The old text position from which the text copies its source again,
    // and that position's source offset.
    int text = 0;
    int source = sourceStart;
    // The new text position minus the old one, after the edits done.
    int shift = 0;
    for (int e = 0; e < edits.length; e += 3) {
      final int start = edits[e];
      final int end = edits[e + 1];
      final int length = edits[e + 2];
      // The old runs wholly before the edit move with the text.
      while (k < oldLength) {
        final int ts = old![k];
        final int te = old[k + 1];
        if (te > ts ? te > start : ts > start) {
          break;
        }
        out
          ..add(ts + shift)
          ..add(te + shift)
          ..add(old[k + 2])
          ..add(old[k + 3]);
        text = te;
        source = old[k + 3];
        k += stride;
      }
      int runStart = start;
      int runSourceStart = source + (start - text);
      if (k < oldLength && old![k] < start && old[k + 1] > old[k]) {
        runStart = old[k];
        runSourceStart = old[k + 2];
      }
      // The old runs the edit cuts into or covers become part of its run.
      int runEnd = end;
      while (k < oldLength) {
        final int ts = old![k];
        final int te = old[k + 1];
        if (ts >= end) {
          break;
        }
        if (te > runEnd) {
          runEnd = te;
        }
        text = te;
        source = old[k + 3];
        k += stride;
      }
      final int runSourceEnd = source + (runEnd - text);
      final int delta = length - (end - start);
      out
        ..add(runStart + shift)
        ..add(runEnd + shift + delta)
        ..add(runSourceStart)
        ..add(runSourceEnd);
      shift += delta;
      text = runEnd;
      source = runSourceEnd;
    }
    while (k < oldLength) {
      out
        ..add(old![k] + shift)
        ..add(old[k + 1] + shift)
        ..add(old[k + 2])
        ..add(old[k + 3]);
      k += stride;
    }
    return out;
  }
}

/// Reads the source of positions in one text node's text through the node's
/// decoded runs (see [_DecodedRuns]), for positions asked in increasing
/// order: each run is passed once, so cutting a node into pieces reads its
/// runs once in all.
final class _DecodedRunReader {
  /// A reader of [runs], the runs of a text whose span starts at
  /// [sourceStart].
  _DecodedRunReader(this.runs, int sourceStart) : _source = sourceStart;

  /// The runs read.
  final List<int> runs;

  /// The offset in [runs] of the first run not yet passed.
  int _k = 0;

  /// The text position from which the text copies its source, after the
  /// runs passed, and that position's source offset.
  int _text = 0;
  int _source;

  /// The source offset where the text unit at [p] starts, or for [p] at the
  /// text's end the source end. Not less than any position asked before.
  int startOf(int p) {
    final List<int> r = runs;
    while (_k < r.length) {
      final int ts = r[_k];
      final int te = r[_k + 1];
      if (p < ts) {
        break;
      }
      if (p < te) {
        return r[_k + 2];
      }
      _text = te;
      _source = r[_k + 3];
      _k += _DecodedRuns.stride;
    }
    return _source + (p - _text);
  }

  /// The source offset where the text unit before [e] (`e > 0`) ends. Not
  /// less than any position asked before.
  int endOf(int e) {
    final List<int> r = runs;
    while (_k < r.length) {
      final int ts = r[_k];
      final int te = r[_k + 1];
      if (e <= ts) {
        break;
      }
      if (e <= te) {
        return r[_k + 3];
      }
      _text = te;
      _source = r[_k + 3];
      _k += _DecodedRuns.stride;
    }
    return _source + (e - _text);
  }

  /// The runs of the text from [start] to [end] (exclusive), relative to
  /// [start], or null when none falls inside; asked after [startOf] of
  /// [start] and before [endOf] of [end]. A run the range cuts keeps its
  /// whole source.
  List<int>? runsOf(int start, int end) {
    final List<int> r = runs;
    List<int>? out;
    for (int k = _k; k < r.length; k += _DecodedRuns.stride) {
      final int ts = r[k];
      if (ts >= end) {
        break;
      }
      final int te = r[k + 1];
      (out ??= _InlineScanner._newRuns())
        ..add((ts > start ? ts : start) - start)
        ..add((te < end ? te : end) - start)
        ..add(r[k + 2])
        ..add(r[k + 3]);
    }
    return out;
  }
}

LinkNode createBlockedLinkNodeFromExisting(
  LinkNode existing, {
  required List<MarkdownInlineNode> children,
}) {
  if (isBlockedLinkNode(existing)) {
    return createBlockedLinkNode(
      title: existing.title,
      children: children,
      isAutolink: existing.isAutolink,
      anchorId: rawLinkAnchorId(existing),
      anchorName: rawLinkAnchorName(existing),
      span: existing.span,
      frozen: true,
    );
  }
  return createFrozenLinkNode(
    destination: existing.destination,
    title: existing.title,
    children: children,
    isAutolink: existing.isAutolink,
    anchorId: rawLinkAnchorId(existing),
    anchorName: rawLinkAnchorName(existing),
    span: existing.span,
  );
}

List<MarkdownInlineNode> _coalesceTextNodes(List<MarkdownInlineNode> nodes) {
  final int len = nodes.length;
  if (len == 0) {
    return nodes;
  }
  if (len == 1) {
    final MarkdownInlineNode only = nodes[0];
    if (only is TextNode && only.text.isEmpty) {
      return emptyFrozenInlineList;
    }
    return nodes;
  }
  bool needsWork = false;
  bool prevWasText = false;
  for (int i = 0; i < len; i++) {
    final MarkdownInlineNode node = nodes[i];
    if (node is TextNode) {
      if (node.text.isEmpty || prevWasText) {
        needsWork = true;
        break;
      }
      prevWasText = true;
    } else {
      prevWasText = false;
    }
  }
  if (!needsWork) {
    return nodes;
  }

  final List<MarkdownInlineNode> out = <MarkdownInlineNode>[];
  TextNode? pending;
  StringBuffer? buf;
  SourceSpan? pendingSpan;
  int first = 0;

  for (int i = 0; i < len; i++) {
    final MarkdownInlineNode node = nodes[i];
    if (node is TextNode) {
      if (node.text.isEmpty) {
        continue;
      }
      if (buf != null) {
        buf.write(node.text);
        final SourceSpan prev = pendingSpan!;
        pendingSpan = createUncheckedSpan(
          startOffset: prev.startOffset,
          endOffset: node.span.endOffset,
          startLine: prev.startLine,
          endLine: node.span.endLine,
        );
      } else if (pending != null) {
        buf = StringBuffer(pending.text)..write(node.text);
        final SourceSpan prev = pendingSpan!;
        pendingSpan = createUncheckedSpan(
          startOffset: prev.startOffset,
          endOffset: node.span.endOffset,
          startLine: prev.startLine,
          endLine: node.span.endLine,
        );
        pending = null;
      } else {
        pending = node;
        first = i;
        pendingSpan = node.span;
      }
    } else {
      if (buf != null) {
        out.add(joinTextNodes(nodes, first, i, buf.toString(), pendingSpan!));
        buf = null;
        pending = null;
        pendingSpan = null;
      } else if (pending != null) {
        out.add(pending);
        pending = null;
        pendingSpan = null;
      }
      out.add(node);
    }
  }
  if (buf != null) {
    out.add(joinTextNodes(nodes, first, len, buf.toString(), pendingSpan!));
  } else if (pending != null) {
    out.add(pending);
  }
  return out;
}

String _extractPlainText(List<MarkdownInlineNode> nodes) {
  final StringBuffer out = StringBuffer();
  for (int i = 0; i < nodes.length; i++) {
    out.write(nodes[i].toPlainText());
  }
  return out.toString();
}

String _extractAltText(List<MarkdownInlineNode> nodes) {
  final StringBuffer out = StringBuffer();
  for (int i = 0; i < nodes.length; i++) {
    final MarkdownInlineNode node = nodes[i];
    if (node is TextNode) {
      out.write(node.text);
    } else if (node is CodeSpanNode) {
      out.write(node.literal);
    } else if (node is SoftBreakNode || node is HardBreakNode) {
      out.write(' ');
    } else if (node is ImageNode) {
      out.write(node.alt);
    } else if (node is LinkNode) {
      out.write(_extractAltText(node.children));
    } else if (node is EmphasisNode) {
      out.write(_extractAltText(node.children));
    } else if (node is StrongNode) {
      out.write(_extractAltText(node.children));
    } else if (node is StrikethroughNode) {
      out.write(_extractAltText(node.children));
    } else if (node is HighlightNode) {
      out.write(_extractAltText(node.children));
    } else if (node is SubscriptNode) {
      out.write(_extractAltText(node.children));
    } else if (node is SuperscriptNode) {
      out.write(_extractAltText(node.children));
    } else {
      out.write(node.toPlainText());
    }
  }
  return out.toString();
}

bool _isHtmlAsciiAlpha(int cu) =>
    (cu >= 0x41 && cu <= 0x5A) || (cu >= 0x61 && cu <= 0x7A);

bool _isHtmlTagNameChar(int cu) =>
    _isHtmlAsciiAlpha(cu) || (cu >= 0x30 && cu <= 0x39) || cu == 0x2D;

bool _isHtmlAttrNameStart(int cu) =>
    _isHtmlAsciiAlpha(cu) || cu == 0x5F || cu == 0x3A;

bool _isHtmlAttrNameChar(int cu) =>
    _isHtmlTagNameChar(cu) || cu == 0x5F || cu == 0x3A || cu == 0x2E;

bool _isBrTag(String rawHtml) {
  final int len = rawHtml.length;
  if (len < 4 || rawHtml.codeUnitAt(len - 1) != 0x3E) {
    return false;
  }
  if (rawHtml.codeUnitAt(0) != 0x3C) {
    return false;
  }
  final int b = rawHtml.codeUnitAt(1);
  final int r = rawHtml.codeUnitAt(2);
  if ((b != 0x62 && b != 0x42) || (r != 0x72 && r != 0x52)) {
    return false;
  }
  int i = 3;
  while (i < len - 1 && isHtmlAsciiWhitespace(rawHtml.codeUnitAt(i))) {
    i++;
  }
  if (i == len - 1) {
    return true;
  }
  return i == len - 2 && rawHtml.codeUnitAt(i) == 0x2F;
}

int _indexOfAsciiIgnoreCase(String haystack, String lowerNeedle, int start) {
  final int nLen = lowerNeedle.length;
  final int limit = haystack.length - nLen;
  for (int i = start; i <= limit; i++) {
    bool match = true;
    for (int j = 0; j < nLen; j++) {
      int ch = haystack.codeUnitAt(i + j);
      if (ch >= 0x41 && ch <= 0x5A) {
        ch += 0x20;
      }
      if (ch != lowerNeedle.codeUnitAt(j)) {
        match = false;
        break;
      }
    }
    if (match) {
      return i;
    }
  }
  return -1;
}

int? _parseHtmlDimension(String raw) {
  String s = raw.trim();
  if (s.isEmpty) {
    return null;
  }
  if (s.length > 2) {
    final int c1 = s.codeUnitAt(s.length - 2);
    final int c2 = s.codeUnitAt(s.length - 1);
    if ((c1 == 0x70 || c1 == 0x50) && (c2 == 0x78 || c2 == 0x58)) {
      s = s.substring(0, s.length - 2).trimRight();
    }
  }
  final int? intVal = int.tryParse(s);
  if (intVal != null) {
    return (intVal > 0 && intVal <= 100000) ? intVal : null;
  }
  final double? val = double.tryParse(s);
  if (val == null || !val.isFinite || val <= 0 || val > 100000) {
    return null;
  }
  final int rounded = val.round();
  return (rounded > 0 && rounded <= 100000) ? rounded : null;
}

final RegExp _uriAutolinkPattern = RegExp(
  r'^[A-Za-z][A-Za-z0-9+.-]{1,31}:[^\x00-\x20\x7F<>]*$',
);

final RegExp _emailAutolinkPattern = RegExp(
  r"^[a-zA-Z0-9.!#$%&'*+/=?^_`{|}~-]+@[a-zA-Z0-9](?:[a-zA-Z0-9-]{0,61}[a-zA-Z0-9])?(?:\.[a-zA-Z0-9](?:[a-zA-Z0-9-]{0,61}[a-zA-Z0-9])?)*$",
);

final RegExp _anchorTagPattern = RegExp(
  r'''^<a\s+(?:id|name)\s*=\s*(?:"([^"]+)"|'([^']+)')\s*>$''',
  caseSensitive: false,
);

final RegExp _pictureDarkSrcsetPattern = RegExp(
  r'''prefers-color-scheme\s*:\s*dark[^>]*srcset\s*=\s*["']([^"']+)["']''',
  caseSensitive: false,
);

final RegExp _pictureImgSrcPattern = RegExp(
  r'''<img\b[^>]*src\s*=\s*["']([^"']+)["'][^>]*>''',
  caseSensitive: false,
);

final RegExp _pictureAltPattern = RegExp(
  r'''alt\s*=\s*["']([^"']*)["']''',
  caseSensitive: false,
);
