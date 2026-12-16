import 'ast.dart';
import 'html_block_parser.dart';
import 'options.dart';
import 'security.dart';
import 'slugs.dart';

/// Counts the total number of AST block nodes in [blocks] (including nested
/// containers), without shifting spans.
int countTotalBlocks(List<MarkdownBlockNode> blocks) {
  int total = 0;
  void walk(List<MarkdownBlockNode> list) {
    for (int i = 0; i < list.length; i++) {
      total++;
      final MarkdownBlockNode b = list[i];
      if (holdsChildBlockLists(b)) {
        forEachChildBlockList(b, walk);
      }
    }
  }

  walk(blocks);
  return total;
}

/// Returns whether [block] or any of its nested containers holds a [HeadingNode].
bool blockContainsHeading(MarkdownBlockNode block) {
  if (block is HeadingNode) {
    return true;
  }
  if (block is HtmlBlockNode) {
    return rawPreResolvedHtmlFragment(block)?.hasHeadings ?? false;
  }
  if (!holdsChildBlockLists(block)) {
    return false;
  }
  return _HeadingSearch().inBlock(block);
}

/// Returns whether any block in [blocks] or its nested containers is a
/// [HeadingNode].
bool containsHeadingInBlocks(List<MarkdownBlockNode> blocks) {
  for (int i = 0; i < blocks.length; i++) {
    if (blockContainsHeading(blocks[i])) {
      return true;
    }
  }
  return false;
}

/// One search for a heading below a container, with one visitor closure,
/// torn off once, for every container it descends.
final class _HeadingSearch {
  /// Whether a heading was found; once set, every enclosing container
  /// reports it.
  bool _found = false;

  late final void Function(List<MarkdownBlockNode>) _visitChildren = _visit;

  void _visit(List<MarkdownBlockNode> children) {
    if (_found) {
      return;
    }
    for (int i = 0; i < children.length; i++) {
      if (inBlock(children[i])) {
        _found = true;
        return;
      }
    }
  }

  /// Whether [block] or a block nested in it is a heading.
  bool inBlock(MarkdownBlockNode block) {
    if (block is HeadingNode) {
      return true;
    }
    if (block is HtmlBlockNode) {
      return rawPreResolvedHtmlFragment(block)?.hasHeadings ?? false;
    }
    if (!holdsChildBlockLists(block)) {
      return false;
    }
    forEachChildBlockList(block, _visitChildren);
    return _found;
  }
}

/// Returns whether normalized `text[start..end)` contains a `[...]:` token
/// sequence capable of forming a link reference, footnote, or abbreviation
/// definition.
bool mightContainDefinitionInRange(String text, int start, int end) {
  final int limit = end < text.length ? end : text.length;
  bool sawOpen = false;
  for (int i = start < 0 ? 0 : start; i < limit - 1; i++) {
    final int c = text.codeUnitAt(i);
    if (c == 0x5B) {
      sawOpen = true;
    } else if (c == 0x5D && sawOpen && text.codeUnitAt(i + 1) == 0x3A) {
      return true;
    }
  }
  return false;
}

/// A definition scan that has seen no `[`.
const int definitionScanNone = 0;

/// A definition scan that has seen a `[` and no `]:` after it yet.
const int definitionScanSawOpen = 1;

/// A definition scan that has found a `[` followed later by `]:`.
const int definitionScanFound = 2;

/// Scans normalized `text[start..end)` as [mightContainDefinitionInRange]
/// does and returns where the scan stands: [definitionScanFound] exactly when
/// that function returns `true`, otherwise [definitionScanSawOpen] or
/// [definitionScanNone]. Allocates nothing.
int definitionScanState(String text, int start, int end) =>
    _scanDefinitionRange(text, start < 0 ? 0 : start, end, false);

/// Continues a scan of `text[start..firstEnd)` whose result was [state] so
/// that it covers `text[start..end)`, for `firstEnd <= end`, and returns the
/// state one [definitionScanState] of `text[start..end)` would return.
///
/// The first scan never examined `text[firstEnd - 1]`, which needs the
/// character after it, so the scan resumes there, carrying whether it saw a
/// `[`, and never before [start].
int resumeDefinitionScan(
  String text,
  int start,
  int firstEnd,
  int end,
  int state,
) {
  if (state == definitionScanFound) {
    return state;
  }
  final int from = firstEnd - 1 > start ? firstEnd - 1 : start;
  return _scanDefinitionRange(text, from, end, state == definitionScanSawOpen);
}

int _scanDefinitionRange(String text, int from, int end, bool sawOpen) {
  final int limit = end < text.length ? end : text.length;
  for (int i = from; i < limit - 1; i++) {
    final int c = text.codeUnitAt(i);
    if (c == 0x5B) {
      sawOpen = true;
    } else if (c == 0x5D && sawOpen && text.codeUnitAt(i + 1) == 0x3A) {
      return definitionScanFound;
    }
  }
  return sawOpen ? definitionScanSawOpen : definitionScanNone;
}

/// Appends raw heading plain texts from [block] (excluding explicit IDs) in
/// Phase 2 order so settled headings can be seeded lazily into a slug batch.
void collectSettledHeadingTexts(
  MarkdownBlockNode block,
  MarkdownOptions options,
  List<String> out,
) {
  if (!options.headingSlugs || !blockContainsHeading(block)) {
    return;
  }
  _walkSettledHeadingTexts(block, options, out.add);
}

void _walkSettledHeadingTexts(
  MarkdownBlockNode block,
  MarkdownOptions options,
  void Function(String) onHeadingText,
) {
  void walkBlock(MarkdownBlockNode b, {required bool inHtmlBlock}) {
    if (b is HeadingNode) {
      final bool hasExplicit =
          (options.explicitHeadingIds ||
              (inHtmlBlock && options.resolveHtml)) &&
          b.explicitId != null;
      if (!hasExplicit) {
        onHeadingText(htmlHeadingGroupSlugTextOf(b) ?? b.text);
      }
      return;
    }
    if (b is HtmlBlockNode) {
      final ResolvedHtmlFragment? pre = rawPreResolvedHtmlFragment(b);
      if (pre != null && pre.hasHeadings) {
        for (int i = 0; i < pre.blocks.length; i++) {
          walkBlock(pre.blocks[i], inHtmlBlock: true);
        }
      }
      return;
    }
    if (!blockContainsHeading(b)) {
      return;
    }
    forEachChildBlockList(b, (List<MarkdownBlockNode> children) {
      for (int i = 0; i < children.length; i++) {
        walkBlock(children[i], inHtmlBlock: inHtmlBlock);
      }
    });
  }

  walkBlock(block, inHtmlBlock: false);
}

MarkdownOutlineItem _outlineItemForHeading(
  HeadingNode heading, {
  String? slug,
  MarkdownSlugStyle slugStyle = MarkdownSlugStyle.engine,
}) {
  return MarkdownOutlineItem(
    text: heading.text,
    level: heading.level,
    line: heading.span.startLine,
    slug:
        slug ??
        heading.slug ??
        slugifyHeadingText(heading.text, style: slugStyle),
    span: heading.span,
  );
}

/// Collects heading outline entries across [blocks] (including nested
/// containers), respecting `options.headingSlugs` and explicit heading IDs.
List<MarkdownOutlineItem> collectOutlineFromBlocks(
  List<MarkdownBlockNode> blocks, {
  required MarkdownOptions options,
}) {
  final List<MarkdownOutlineItem> out = <MarkdownOutlineItem>[];
  _OutlineCollector(options, out).collect(blocks, 0, 0);
  return freezeFreshList(out);
}

/// Collects the outline from the top-level [blocks] alone, or returns `null`
/// when they hold a different number of headings than the document's
/// [headingCount]: some heading then sits in a container or a footnote body,
/// and [collectOutlineFromBlocks] has to walk them.
List<MarkdownOutlineItem>? collectTopLevelOutline(
  List<MarkdownBlockNode> blocks, {
  required MarkdownOptions options,
  required int headingCount,
}) {
  int found = 0;
  List<MarkdownOutlineItem>? out;
  for (int i = 0; i < blocks.length; i++) {
    final MarkdownBlockNode b = blocks[i];
    if (b is HeadingNode) {
      found++;
      if (options.headingSlugs ||
          (options.explicitHeadingIds && b.explicitId != null)) {
        (out ??= <MarkdownOutlineItem>[]).add(
          _outlineItemForHeading(b, slugStyle: options.headingSlugStyle),
        );
      }
    }
  }
  assert(
    found <= headingCount,
    'top-level headings outnumber the headings Phase 2 resolved',
  );
  if (headingCount == found) {
    return out == null ? const <MarkdownOutlineItem>[] : freezeFreshList(out);
  }
  return null;
}

/// Appends the outline entries of a block list to [out] in document order,
/// shifting each heading's span by the accumulated container child deltas.
///
/// One collector walks a whole tree with one visitor closure, torn off once,
/// so a container's descent allocates neither a closure nor its context.
final class _OutlineCollector {
  _OutlineCollector(this.options, this.out);

  final MarkdownOptions options;
  final List<MarkdownOutlineItem> out;

  /// Whether the list being walked sits inside an HTML block.
  bool _inHtmlBlock = false;

  late final void Function(List<MarkdownBlockNode>, int, int) _visitChildren =
      collect;

  /// Appends the entries of [list], whose blocks are stored with the deltas
  /// [offsetDelta] and [lineDelta].
  void collect(List<MarkdownBlockNode> list, int offsetDelta, int lineDelta) {
    for (int i = 0; i < list.length; i++) {
      final MarkdownBlockNode b = list[i];
      if (b is HeadingNode) {
        _add(b, offsetDelta, lineDelta);
        continue;
      }
      final bool isHtmlBlock = b is HtmlBlockNode;
      if (isHtmlBlock) {
        final ResolvedHtmlFragment? pre = rawPreResolvedHtmlFragment(b);
        if (pre == null || !pre.hasHeadings) {
          continue;
        }
      } else if (!holdsChildBlockLists(b)) {
        continue;
      }
      final bool outer = _inHtmlBlock;
      _inHtmlBlock = outer || isHtmlBlock;
      forEachChildBlockListWithDeltas(
        b,
        offsetDelta,
        lineDelta,
        _visitChildren,
      );
      _inHtmlBlock = outer;
    }
  }

  void _add(HeadingNode b, int offsetDelta, int lineDelta) {
    final bool hasExplicit =
        (options.explicitHeadingIds || (_inHtmlBlock && options.resolveHtml)) &&
        b.explicitId != null;
    if (!options.headingSlugs && !hasExplicit) {
      return;
    }
    final SourceSpan span = (offsetDelta == 0 && lineDelta == 0)
        ? b.span
        : b.span.shift(offsetDelta, lineDelta);
    out.add(
      MarkdownOutlineItem(
        text: b.text,
        level: b.level,
        line: span.startLine,
        slug:
            b.slug ??
            slugifyHeadingText(
              htmlHeadingGroupSlugTextOf(b) ?? b.text,
              style: options.headingSlugStyle,
            ),
        span: span,
      ),
    );
  }
}

TableNode _visitTableNode(
  TableNode table,
  MarkdownBlockNode Function(MarkdownBlockNode) visitChild, {
  required bool raw,
}) {
  if (!blockContainsHeading(table)) {
    return table;
  }
  final List<List<MarkdownBlockNode>> prevCaptions = raw
      ? rawTableCaptions(table)
      : table.captions;
  List<List<MarkdownBlockNode>>? nextCaptions;
  for (int c = 0; c < prevCaptions.length; c++) {
    final List<MarkdownBlockNode> cap = prevCaptions[c];
    final List<MarkdownBlockNode> visited = _visitBlockList(cap, visitChild);
    if (!identical(visited, cap)) {
      nextCaptions ??= List<List<MarkdownBlockNode>>.of(prevCaptions);
      nextCaptions[c] = visited;
    }
  }

  ({List<TableCellNode> cells, bool changed}) visitCellRow(
    List<TableCellNode> prevCells,
  ) {
    List<TableCellNode>? nextCells;
    for (int i = 0; i < prevCells.length; i++) {
      final TableCellNode cell = prevCells[i];
      final List<MarkdownBlockNode> prevBlocks = raw
          ? rawTableCellBlocks(cell)
          : cell.blocks;
      if (prevBlocks.isEmpty) {
        continue;
      }
      final List<MarkdownBlockNode> visitedBlocks = _visitBlockList(
        prevBlocks,
        visitChild,
      );
      if (!identical(visitedBlocks, prevBlocks)) {
        nextCells ??= List<TableCellNode>.of(prevCells);
        nextCells[i] = rebindFrozenTableCell(
          cell,
          children: raw ? rawTableCellInlines(cell) : cell.children,
          blocks: visitedBlocks,
        );
      }
    }
    return (
      cells: nextCells == null ? prevCells : freezeFreshList(nextCells),
      changed: nextCells != null,
    );
  }

  final ({List<TableCellNode> cells, bool changed}) visitedHeaders =
      visitCellRow(raw ? rawTableHeaders(table) : table.headers);
  final List<List<TableCellNode>> prevRows = raw
      ? rawTableRows(table)
      : table.rows;
  List<List<TableCellNode>>? nextRows;
  for (int r = 0; r < prevRows.length; r++) {
    final ({List<TableCellNode> cells, bool changed}) res = visitCellRow(
      prevRows[r],
    );
    if (res.changed) {
      nextRows ??= List<List<TableCellNode>>.of(prevRows);
      nextRows[r] = res.cells;
    }
  }
  if (nextCaptions == null && !visitedHeaders.changed && nextRows == null) {
    return table;
  }
  return carryRunAttachment(
    table,
    rebindFrozenTable(
      table,
      headers: visitedHeaders.cells,
      rows: nextRows == null ? prevRows : freezeFreshList(nextRows),
      captions: nextCaptions == null
          ? prevCaptions
          : freezeFreshList(nextCaptions),
      contentIdentity: null,
    ),
  );
}

/// Recomputes deduplicated heading slugs across resolved HTML [blocks] using
/// [slugGenerator], optionally appending outline entries into [outline]
/// shifted by ([offsetDelta], [lineDelta]), and notifying [onHeadingRebuilt]
/// whenever a [HeadingNode] is replaced.
List<MarkdownBlockNode> recomputeResolvedHtmlBlockSlugs(
  List<MarkdownBlockNode> blocks,
  MarkdownOptions options,
  HeadingSlugGenerator slugGenerator, {
  List<MarkdownOutlineItem>? outline,
  int offsetDelta = 0,
  int lineDelta = 0,
  void Function(HeadingNode oldHeading, HeadingNode newHeading)?
  onHeadingRebuilt,
}) {
  MarkdownBlockNode visitHtmlChild(MarkdownBlockNode child) {
    final MarkdownBlockNode visitedChild = switch (child) {
      HeadingNode() => () {
        final bool hasExplicit =
            (options.resolveHtml || options.explicitHeadingIds) &&
            child.explicitId != null;
        final String slugBase = htmlHeadingGroupSlugTextOf(child) ?? child.text;
        final String? slug = hasExplicit
            ? child.explicitId!
            : (options.headingSlugs ? slugGenerator.generate(slugBase) : null);
        if (outline != null && (options.headingSlugs || hasExplicit)) {
          final SourceSpan span = (offsetDelta == 0 && lineDelta == 0)
              ? child.span
              : child.span.shift(offsetDelta, lineDelta);
          outline.add(
            MarkdownOutlineItem(
              text: child.text,
              level: child.level,
              line: span.startLine,
              slug:
                  slug ??
                  slugifyHeadingText(slugBase, style: options.headingSlugStyle),
              span: span,
            ),
          );
        }
        if (slug == child.slug) {
          return child;
        }
        final HeadingNode rebuiltHeading = createFrozenHeadingNode(
          blockId: child.blockId,
          level: child.level,
          text: child.text,
          slug: slug,
          explicitId: child.explicitId,
          children: rawHeadingInlines(child),
          isSetext: child.isSetext,
          span: child.span,
        );
        carryHtmlHeadingGroupSlugText(child, rebuiltHeading);
        onHeadingRebuilt?.call(child, rebuiltHeading);
        return rebuiltHeading;
      }(),
      FrontmatterNode() ||
      ParagraphNode() ||
      CodeBlockNode() ||
      ThematicBreakNode() ||
      MathBlockNode() => child,
      TableNode() =>
        blockContainsHeading(child)
            ? _visitTableNode(child, visitHtmlChild, raw: true)
            : child,
      HtmlBlockNode() => () {
        final ResolvedHtmlFragment? pre = rawPreResolvedHtmlFragment(child);
        if (pre == null || !pre.hasHeadings) {
          return child;
        }
        final List<MarkdownBlockNode> updatedInner =
            recomputeResolvedHtmlBlockSlugs(
              pre.blocks,
              options,
              slugGenerator,
              outline: outline,
              offsetDelta: offsetDelta + rawHtmlChildOffsetDelta(child),
              lineDelta: lineDelta + rawHtmlChildLineDelta(child),
              onHeadingRebuilt: onHeadingRebuilt,
            );
        if (identical(updatedInner, pre.blocks)) {
          return child;
        }
        return rebindFrozenHtmlBlock(
          child,
          preResolved: withResolvedHtmlFragmentBlocks(pre, updatedInner),
          contentIdentity: null,
        );
      }(),
      BlockQuoteNode() => () {
        if (!blockContainsHeading(child)) {
          return child;
        }
        final List<MarkdownBlockNode> prevC = rawBlockQuoteChildren(child);
        final List<MarkdownBlockNode> nextC = _visitBlockList(
          prevC,
          visitHtmlChild,
        );
        return identical(nextC, prevC)
            ? child
            : createFrozenBlockQuoteNode(
                blockId: child.blockId,
                children: nextC,
                span: child.span,
              );
      }(),
      AlertNode() => () {
        if (!blockContainsHeading(child)) {
          return child;
        }
        final List<MarkdownBlockNode> prevC = rawAlertChildren(child);
        final List<MarkdownBlockNode> nextC = _visitBlockList(
          prevC,
          visitHtmlChild,
        );
        return identical(nextC, prevC)
            ? child
            : createFrozenAlertNode(
                blockId: child.blockId,
                kind: child.kind,
                title: child.title,
                children: nextC,
                span: child.span,
              );
      }(),
      ListNode() => () {
        if (!blockContainsHeading(child)) {
          return child;
        }
        final List<ListItemNode> prevItems = rawListItems(child);
        List<ListItemNode>? nextItems;
        for (int i = 0; i < prevItems.length; i++) {
          final ListItemNode item = prevItems[i];
          final ListItemNode visitedItem = visitHtmlChild(item) as ListItemNode;
          if (!identical(visitedItem, item)) {
            nextItems ??= List<ListItemNode>.of(prevItems);
            nextItems[i] = visitedItem;
          }
        }
        return nextItems == null
            ? child
            : createFrozenListNode(
                blockId: child.blockId,
                ordered: child.ordered,
                start: child.start,
                tight: child.tight,
                delimiter: child.delimiter,
                items: freezeFreshList(nextItems),
                span: child.span,
              );
      }(),
      ListItemNode() => () {
        if (!blockContainsHeading(child)) {
          return child;
        }
        final List<MarkdownBlockNode> prevC = rawListItemChildren(child);
        final List<MarkdownBlockNode> nextC = _visitBlockList(
          prevC,
          visitHtmlChild,
        );
        return identical(nextC, prevC)
            ? child
            : rebindFrozenListItem(child, children: nextC);
      }(),
      DetailsBlockNode() => () {
        if (!blockContainsHeading(child)) {
          return child;
        }
        final List<MarkdownBlockNode> prevC = rawDetailsChildren(child);
        final List<MarkdownBlockNode> nextC = _visitBlockList(
          prevC,
          visitHtmlChild,
        );
        return identical(nextC, prevC)
            ? child
            : rebindFrozenDetailsBlock(
                child,
                children: nextC,
                summaryInlines: rawDetailsSummaryInlines(child),
              );
      }(),
      AlignedBlockNode() => () {
        if (!blockContainsHeading(child)) {
          return child;
        }
        final List<MarkdownBlockNode> prevC = rawAlignedChildren(child);
        final List<MarkdownBlockNode> nextC = _visitBlockList(
          prevC,
          visitHtmlChild,
        );
        return identical(nextC, prevC)
            ? child
            : rebindFrozenAlignedBlock(child, children: nextC);
      }(),
      FigureBlockNode() => () {
        if (!blockContainsHeading(child)) {
          return child;
        }
        final List<MarkdownBlockNode> prevC = rawFigureChildren(child);
        final List<MarkdownBlockNode> nextC = _visitBlockList(
          prevC,
          visitHtmlChild,
        );
        return identical(nextC, prevC)
            ? child
            : rebindFrozenFigure(
                child,
                children: nextC,
                captionInlines: rawFigureCaptionInlines(child),
              );
      }(),
      DefinitionListNode() => () {
        if (!blockContainsHeading(child)) {
          return child;
        }
        final List<DefinitionGroup> prevGroups = rawDefinitionGroups(child);
        List<DefinitionGroup>? nextGroups;
        for (int gi = 0; gi < prevGroups.length; gi++) {
          final DefinitionGroup g = prevGroups[gi];
          final List<List<MarkdownBlockNode>> prevDefs = rawDefinitionBodies(g);
          List<List<MarkdownBlockNode>>? nextDefs;
          for (int di = 0; di < prevDefs.length; di++) {
            final List<MarkdownBlockNode> def = prevDefs[di];
            final List<MarkdownBlockNode> visitedDef = _visitBlockList(
              def,
              visitHtmlChild,
            );
            if (!identical(visitedDef, def)) {
              nextDefs ??= List<List<MarkdownBlockNode>>.of(prevDefs);
              nextDefs[di] = visitedDef;
            }
          }
          if (nextDefs != null) {
            nextGroups ??= List<DefinitionGroup>.of(prevGroups);
            nextGroups[gi] = rebindFrozenDefinitionGroup(
              g,
              term: rawDefinitionTerm(g),
              definitions: freezeFreshList(nextDefs),
            );
          }
        }
        return nextGroups == null
            ? child
            : rebindFrozenDefinitionList(
                child,
                groups: freezeFreshList(nextGroups),
              );
      }(),
      FootnoteDefinitionNode() => () {
        if (!blockContainsHeading(child)) {
          return child;
        }
        final List<MarkdownBlockNode> prevC = rawFootnoteDefChildren(child);
        final List<MarkdownBlockNode> nextC = _visitBlockList(
          prevC,
          visitHtmlChild,
        );
        return identical(nextC, prevC)
            ? child
            : createFrozenFootnoteDefinitionNode(
                blockId: child.blockId,
                label: child.label,
                index: child.index,
                referenceCount: child.referenceCount,
                children: nextC,
                span: child.span,
              );
      }(),
      FootnoteSectionNode() => () {
        if (!blockContainsHeading(child)) {
          return child;
        }
        final List<FootnoteDefinitionNode> prevDefs = rawFootnoteSectionDefs(
          child,
        );
        List<FootnoteDefinitionNode>? nextDefs;
        for (int i = 0; i < prevDefs.length; i++) {
          final FootnoteDefinitionNode d = prevDefs[i];
          final FootnoteDefinitionNode visited =
              visitHtmlChild(d) as FootnoteDefinitionNode;
          if (!identical(visited, d)) {
            nextDefs ??= List<FootnoteDefinitionNode>.of(prevDefs);
            nextDefs[i] = visited;
          }
        }
        return nextDefs == null
            ? child
            : createFrozenFootnoteSectionNode(
                blockId: child.blockId,
                definitions: freezeFreshList(nextDefs),
                span: child.span,
              );
      }(),
    };
    return identical(visitedChild, child)
        ? child
        : carryRunAttachment(child, visitedChild);
  }

  return _visitBlockList(blocks, visitHtmlChild);
}

/// Recomputes deduplicated heading slugs and outline items recursively across
/// all container blocks in [blocks], reusing unchanged containers by reference.
({List<MarkdownBlockNode> blocks, List<MarkdownOutlineItem> outline})
recomputeSlugsAndOutline(
  List<MarkdownBlockNode> blocks,
  MarkdownOptions options, {
  HeadingSlugGenerator? slugGenerator,
}) {
  final HeadingSlugGenerator gen =
      slugGenerator ?? HeadingSlugGenerator(style: options.headingSlugStyle);
  final List<MarkdownOutlineItem> outline = <MarkdownOutlineItem>[];

  MarkdownBlockNode visitBlock(MarkdownBlockNode b) {
    final MarkdownBlockNode rebuilt = switch (b) {
      HeadingNode() => () {
        final bool hasExplicit =
            options.explicitHeadingIds && b.explicitId != null;
        final String slugBase = htmlHeadingGroupSlugTextOf(b) ?? b.text;
        final String? slug = hasExplicit
            ? b.explicitId!
            : (options.headingSlugs ? gen.generate(slugBase) : null);
        if (options.headingSlugs || hasExplicit) {
          outline.add(
            _outlineItemForHeading(
              b,
              slug: slug,
              slugStyle: options.headingSlugStyle,
            ),
          );
        }
        if (slug == b.slug) {
          return b;
        }
        final HeadingNode rebuiltHeading = createFrozenHeadingNode(
          blockId: b.blockId,
          level: b.level,
          text: b.text,
          slug: slug,
          explicitId: b.explicitId,
          children: b.children,
          isSetext: b.isSetext,
          span: b.span,
        );
        carryHtmlHeadingGroupSlugText(b, rebuiltHeading);
        return rebuiltHeading;
      }(),
      FrontmatterNode() ||
      ParagraphNode() ||
      CodeBlockNode() ||
      ThematicBreakNode() ||
      MathBlockNode() => b,
      TableNode() => _visitTableNode(b, visitBlock, raw: false),
      HtmlBlockNode() => () {
        final ResolvedHtmlFragment? pre = rawPreResolvedHtmlFragment(b);
        if (pre == null || !pre.hasHeadings) {
          return b;
        }
        final List<MarkdownBlockNode> updatedInner =
            recomputeResolvedHtmlBlockSlugs(
              pre.blocks,
              options,
              gen,
              outline: outline,
              offsetDelta: rawHtmlChildOffsetDelta(b),
              lineDelta: rawHtmlChildLineDelta(b),
            );
        if (identical(updatedInner, pre.blocks)) {
          return b;
        }
        return rebindFrozenHtmlBlock(
          b,
          preResolved: withResolvedHtmlFragmentBlocks(pre, updatedInner),
          contentIdentity: null,
        );
      }(),
      BlockQuoteNode() => () {
        if (!blockContainsHeading(b)) {
          return b;
        }
        final List<MarkdownBlockNode> prevChildren = b.children;
        final List<MarkdownBlockNode> updated = _visitBlockList(
          prevChildren,
          visitBlock,
        );
        if (identical(updated, prevChildren)) {
          return b;
        }
        return createFrozenBlockQuoteNode(
          blockId: b.blockId,
          children: updated,
          span: b.span,
        );
      }(),
      AlertNode() => () {
        if (!blockContainsHeading(b)) {
          return b;
        }
        final List<MarkdownBlockNode> prevChildren = b.children;
        final List<MarkdownBlockNode> updated = _visitBlockList(
          prevChildren,
          visitBlock,
        );
        if (identical(updated, prevChildren)) {
          return b;
        }
        return createFrozenAlertNode(
          blockId: b.blockId,
          kind: b.kind,
          title: b.title,
          children: updated,
          span: b.span,
        );
      }(),
      ListNode() => () {
        if (!blockContainsHeading(b)) {
          return b;
        }
        final List<ListItemNode> prevItems = b.items;
        List<ListItemNode>? nextItems;
        for (int i = 0; i < prevItems.length; i++) {
          final ListItemNode item = prevItems[i];
          final ListItemNode visitedItem = visitBlock(item) as ListItemNode;
          if (!identical(visitedItem, item)) {
            nextItems ??= List<ListItemNode>.of(prevItems);
            nextItems[i] = visitedItem;
          }
        }
        if (nextItems == null) {
          return b;
        }
        return createFrozenListNode(
          blockId: b.blockId,
          ordered: b.ordered,
          start: b.start,
          tight: b.tight,
          delimiter: b.delimiter,
          items: freezeFreshList(nextItems),
          span: b.span,
        );
      }(),
      ListItemNode() => () {
        if (!blockContainsHeading(b)) {
          return b;
        }
        final List<MarkdownBlockNode> prevChildren = b.children;
        final List<MarkdownBlockNode> updated = _visitBlockList(
          prevChildren,
          visitBlock,
        );
        if (identical(updated, prevChildren)) {
          return b;
        }
        return rebindFrozenListItem(b, children: updated);
      }(),
      DetailsBlockNode() => () {
        if (!blockContainsHeading(b)) {
          return b;
        }
        final List<MarkdownBlockNode> prevChildren = b.children;
        final List<MarkdownBlockNode> updated = _visitBlockList(
          prevChildren,
          visitBlock,
        );
        if (identical(updated, prevChildren)) {
          return b;
        }
        return rebindFrozenDetailsBlock(
          b,
          children: updated,
          summaryInlines: b.summaryInlines,
        );
      }(),
      AlignedBlockNode() => () {
        if (!blockContainsHeading(b)) {
          return b;
        }
        final List<MarkdownBlockNode> prevChildren = b.children;
        final List<MarkdownBlockNode> updated = _visitBlockList(
          prevChildren,
          visitBlock,
        );
        if (identical(updated, prevChildren)) {
          return b;
        }
        return rebindFrozenAlignedBlock(b, children: updated);
      }(),
      FigureBlockNode() => () {
        if (!blockContainsHeading(b)) {
          return b;
        }
        final List<MarkdownBlockNode> prevChildren = b.children;
        final List<MarkdownBlockNode> updated = _visitBlockList(
          prevChildren,
          visitBlock,
        );
        if (identical(updated, prevChildren)) {
          return b;
        }
        return rebindFrozenFigure(
          b,
          children: updated,
          captionInlines: b.captionInlines,
        );
      }(),
      DefinitionListNode() => () {
        if (!blockContainsHeading(b)) {
          return b;
        }
        final List<DefinitionGroup> prevGroups = b.groups;
        List<DefinitionGroup>? nextGroups;
        for (int gi = 0; gi < prevGroups.length; gi++) {
          final DefinitionGroup g = prevGroups[gi];
          final List<List<MarkdownBlockNode>> prevDefs = g.definitions;
          List<List<MarkdownBlockNode>>? nextDefs;
          for (int di = 0; di < prevDefs.length; di++) {
            final List<MarkdownBlockNode> def = prevDefs[di];
            final List<MarkdownBlockNode> visitedDef = _visitBlockList(
              def,
              visitBlock,
            );
            if (!identical(visitedDef, def)) {
              nextDefs ??= List<List<MarkdownBlockNode>>.of(prevDefs);
              nextDefs[di] = visitedDef;
            }
          }
          if (nextDefs != null) {
            nextGroups ??= List<DefinitionGroup>.of(prevGroups);
            nextGroups[gi] = rebindFrozenDefinitionGroup(
              g,
              term: g.term,
              definitions: freezeFreshList(nextDefs),
            );
          }
        }
        if (nextGroups == null) {
          return b;
        }
        return rebindFrozenDefinitionList(
          b,
          groups: freezeFreshList(nextGroups),
        );
      }(),
      FootnoteDefinitionNode() => () {
        if (!blockContainsHeading(b)) {
          return b;
        }
        final List<MarkdownBlockNode> prevChildren = b.children;
        final List<MarkdownBlockNode> updated = _visitBlockList(
          prevChildren,
          visitBlock,
        );
        if (identical(updated, prevChildren)) {
          return b;
        }
        return createFrozenFootnoteDefinitionNode(
          blockId: b.blockId,
          label: b.label,
          index: b.index,
          referenceCount: b.referenceCount,
          children: updated,
          span: b.span,
        );
      }(),
      FootnoteSectionNode() => () {
        if (!blockContainsHeading(b)) {
          return b;
        }
        final List<FootnoteDefinitionNode> prevDefs = b.definitions;
        List<FootnoteDefinitionNode>? nextDefs;
        for (int i = 0; i < prevDefs.length; i++) {
          final FootnoteDefinitionNode d = prevDefs[i];
          final FootnoteDefinitionNode visited =
              visitBlock(d) as FootnoteDefinitionNode;
          if (!identical(visited, d)) {
            nextDefs ??= List<FootnoteDefinitionNode>.of(prevDefs);
            nextDefs[i] = visited;
          }
        }
        if (nextDefs == null) {
          return b;
        }
        return createFrozenFootnoteSectionNode(
          blockId: b.blockId,
          definitions: freezeFreshList(nextDefs),
          span: b.span,
        );
      }(),
    };
    return identical(rebuilt, b) ? b : carryRunAttachment(b, rebuilt);
  }

  final List<MarkdownBlockNode> updated = _visitBlockList(blocks, visitBlock);
  assert(
    debugVerifyAttachmentsCarried(blocks, updated),
    'recomputeSlugsAndOutline must preserve run attachments and inherited contexts',
  );
  return (
    blocks: wrapFixedUnmodifiableList(updated),
    outline: freezeFreshList(outline),
  );
}

List<MarkdownBlockNode> _visitBlockList(
  List<MarkdownBlockNode> list,
  MarkdownBlockNode Function(MarkdownBlockNode) visit,
) {
  List<MarkdownBlockNode>? copy;
  for (int i = 0; i < list.length; i++) {
    final MarkdownBlockNode orig = list[i];
    final MarkdownBlockNode next = visit(orig);
    if (!identical(next, orig)) {
      copy ??= List<MarkdownBlockNode>.of(list);
      copy[i] = next;
    }
  }
  return copy == null ? list : freezeFreshList(copy);
}

/// Collects deduplicated remote/external image addresses across [blocks] using
/// exhaustive AST walks and [isRemoteImageAddress].
List<String> collectRemoteImagesFromBlocks(
  List<MarkdownBlockNode> blocks, {
  MarkdownOptions? options,
}) => collectRemoteImagesFromBlockRange(
  blocks,
  0,
  blocks.length,
  options: options,
);

/// Collects deduplicated remote/external image addresses across
/// `blocks[start .. end)` without allocating a sublist or empty scratch sets.
List<String> collectRemoteImagesFromBlockRange(
  List<MarkdownBlockNode> blocks,
  int start,
  int end, {
  MarkdownOptions? options,
}) {
  if (start >= end) {
    return const <String>[];
  }
  final _LazyRemoteImageCollector collector = _LazyRemoteImageCollector(
    options,
  );
  collector.walkBlockRange(blocks, start, end);
  final List<String>? collected = collector.result;
  return collected == null ? const <String>[] : freezeFreshList(collected);
}

/// Appends deduplicated remote/external image addresses from [blocks] into
/// [result] using [seen] to preserve uniqueness.
void collectRemoteImagesInto(
  List<MarkdownBlockNode> blocks,
  List<String> result,
  Set<String> seen, {
  MarkdownOptions? options,
}) {
  if (blocks.isEmpty) {
    return;
  }
  final _LazyRemoteImageCollector collector = _LazyRemoteImageCollector(
    options,
    result: result,
    seen: seen,
  );
  collector.walkBlockRange(blocks, 0, blocks.length);
}

final class _LazyRemoteImageCollector {
  _LazyRemoteImageCollector(this.options, {this.result, this.seen});

  final MarkdownOptions? options;
  List<String>? result;
  Set<String>? seen;

  void addUrl(String url) {
    if (url.isEmpty) {
      return;
    }
    final String cleaned = stripControlAndWhitespaceForUrl(url);
    if (!isStrippedRemoteImageAddress(cleaned)) {
      return;
    }
    final MarkdownOptions? opts = options;
    if (opts != null &&
        opts.sanitizeUrls &&
        !opts.effectiveImageUrlPolicy.isAllowed(cleaned)) {
      return;
    }
    final Set<String> seenSet = seen ??= <String>{};
    if (seenSet.add(cleaned)) {
      (result ??= <String>[]).add(cleaned);
    }
  }

  void walkInlines(List<MarkdownInlineNode> inlines) {
    final int len = inlines.length;
    for (int i = 0; i < len; i++) {
      final MarkdownInlineNode n = inlines[i];
      switch (n) {
        case ImageNode():
          addUrl(n.destination);
          walkInlines(n.children);
        case PictureInlineNode():
          addUrl(n.lightSource);
          final MarkdownOptions? opts = options;
          if (n.lightSourceSet.isNotEmpty &&
              (opts == null ||
                  !opts.sanitizeUrls ||
                  isAllowedSrcset(
                    n.lightSourceSet,
                    opts.effectiveImageUrlPolicy,
                  ))) {
            final List<SrcsetCandidate> candidates = parseSrcsetCandidates(
              n.lightSourceSet,
            );
            for (int c = 0; c < candidates.length; c++) {
              addUrl(candidates[c].url);
            }
          }
          if (n.darkSource.isNotEmpty &&
              (opts == null ||
                  !opts.sanitizeUrls ||
                  isAllowedSrcset(
                    n.darkSource,
                    opts.effectiveImageUrlPolicy,
                  ))) {
            final List<SrcsetCandidate> candidates = parseSrcsetCandidates(
              n.darkSource,
            );
            for (int c = 0; c < candidates.length; c++) {
              addUrl(candidates[c].url);
            }
          }
        case LinkNode():
          walkInlines(n.children);
        case EmphasisNode():
          walkInlines(n.children);
        case StrongNode():
          walkInlines(n.children);
        case StrikethroughNode():
          walkInlines(n.children);
        case HighlightNode():
          walkInlines(n.children);
        case SubscriptNode():
          walkInlines(n.children);
        case SuperscriptNode():
          walkInlines(n.children);
        case KbdInlineNode():
          walkInlines(n.children);
        case AbbrInlineNode():
          walkInlines(n.children);
        case TextNode():
        case SoftBreakNode():
        case HardBreakNode():
        case CodeSpanNode():
        case MathInlineNode():
        case FootnoteRefNode():
        case InlineBreakNode():
        case RawHtmlInlineNode():
          break;
        case AnchorInlineNode():
          walkInlines(rawAnchorChildren(n));
      }
    }
  }

  void walkBlocks(List<MarkdownBlockNode> list) =>
      walkBlockRange(list, 0, list.length);

  void walkBlockRange(List<MarkdownBlockNode> list, int start, int end) {
    for (int i = start; i < end; i++) {
      walkBlock(list[i]);
    }
  }

  void walkBlock(MarkdownBlockNode b) {
    switch (b) {
      case ParagraphNode():
        walkInlines(rawParagraphInlines(b));
      case HeadingNode():
        walkInlines(rawHeadingInlines(b));
      case BlockQuoteNode():
        walkBlocks(rawBlockQuoteChildren(b));
      case AlertNode():
        walkBlocks(rawAlertChildren(b));
      case ListNode():
        final List<ListItemNode> items = rawListItems(b);
        for (int j = 0; j < items.length; j++) {
          walkBlocks(rawListItemChildren(items[j]));
        }
      case ListItemNode():
        walkBlocks(rawListItemChildren(b));
      case TableNode():
        final List<TableCellNode> headers = rawTableHeaders(b);
        final List<List<TableCellNode>> rows = rawTableRows(b);
        if (!tableHoldsBlocks(b)) {
          for (int j = 0; j < headers.length; j++) {
            walkInlines(rawTableCellInlines(headers[j]));
          }
          for (int r = 0; r < rows.length; r++) {
            final List<TableCellNode> row = rows[r];
            for (int c = 0; c < row.length; c++) {
              walkInlines(rawTableCellInlines(row[c]));
            }
          }
          return;
        }
        final List<List<MarkdownBlockNode>> captions = rawTableCaptions(b);
        for (int c = 0; c < captions.length; c++) {
          walkBlocks(captions[c]);
        }
        for (int j = 0; j < headers.length; j++) {
          final List<MarkdownBlockNode> cellBlocks = rawTableCellBlocks(
            headers[j],
          );
          if (cellBlocks.isNotEmpty) {
            walkBlocks(cellBlocks);
          }
          walkInlines(rawTableCellInlines(headers[j]));
        }
        for (int r = 0; r < rows.length; r++) {
          final List<TableCellNode> row = rows[r];
          for (int c = 0; c < row.length; c++) {
            final List<MarkdownBlockNode> cellBlocks = rawTableCellBlocks(
              row[c],
            );
            if (cellBlocks.isNotEmpty) {
              walkBlocks(cellBlocks);
            }
            walkInlines(rawTableCellInlines(row[c]));
          }
        }
      case DetailsBlockNode():
        walkInlines(rawDetailsSummaryInlines(b));
        walkBlocks(rawDetailsChildren(b));
      case AlignedBlockNode():
        walkBlocks(rawAlignedChildren(b));
      case FigureBlockNode():
        // Source order: the children before
        // [FigureBlockNode.captionPosition], the caption, the rest.
        final List<MarkdownBlockNode> children = rawFigureChildren(b);
        final int split = b.captionPosition;
        for (int j = 0; j < split; j++) {
          walkBlock(children[j]);
        }
        if (b.hasCaption) {
          walkInlines(rawFigureCaptionInlines(b));
        }
        for (int j = split; j < children.length; j++) {
          walkBlock(children[j]);
        }
      case DefinitionListNode():
        final List<DefinitionGroup> groups = rawDefinitionGroups(b);
        for (int j = 0; j < groups.length; j++) {
          final DefinitionGroup g = groups[j];
          walkInlines(rawDefinitionTerm(g));
          final List<List<MarkdownBlockNode>> defs = rawDefinitionBodies(g);
          for (int k = 0; k < defs.length; k++) {
            walkBlocks(defs[k]);
          }
        }
      case FootnoteDefinitionNode():
        walkBlocks(rawFootnoteDefChildren(b));
      case FootnoteSectionNode():
        final List<FootnoteDefinitionNode> defs = rawFootnoteSectionDefs(b);
        for (int j = 0; j < defs.length; j++) {
          walkBlocks(rawFootnoteDefChildren(defs[j]));
        }
      case FrontmatterNode():
      case CodeBlockNode():
      case ThematicBreakNode():
      case MathBlockNode():
        break;
      case HtmlBlockNode():
        if (options?.resolveHtml ?? false) {
          final ResolvedHtmlFragment fragment =
              rawPreResolvedHtmlFragment(b) ?? resolveHtmlBlockFragment(b);
          walkBlocks(fragment.blocks);
        }
    }
  }
}

void _consumeSlug(String? _) {}

/// Visits every [HeadingNode] across [blocks] (including nested containers and
/// cited [FootnoteSectionNode] definitions) and uncited [footnotes]
/// (`fn.index == 0`) in document order until [predicate] returns `false`.
bool everyDocumentHeading(
  List<MarkdownBlockNode> blocks,
  List<FootnoteDefinitionNode> footnotes,
  bool Function(HeadingNode) predicate,
) {
  final _EveryHeadingWalk walk = _EveryHeadingWalk(predicate);
  if (!walk.walkList(blocks)) {
    return false;
  }
  for (int i = 0; i < footnotes.length; i++) {
    final FootnoteDefinitionNode fn = footnotes[i];
    if (fn.index == 0 && !walk.walkList(rawFootnoteDefChildren(fn))) {
      return false;
    }
  }
  return true;
}

/// One [everyDocumentHeading] walk, with one visitor closure, torn off once,
/// for every container it descends.
final class _EveryHeadingWalk {
  _EveryHeadingWalk(this.predicate);

  final bool Function(HeadingNode) predicate;

  /// Cleared once [predicate] returns `false`; the walk then stops.
  bool _ok = true;

  late final void Function(List<MarkdownBlockNode>) _visitChildren = _visit;

  void _visit(List<MarkdownBlockNode> children) {
    if (_ok && !walkList(children)) {
      _ok = false;
    }
  }

  /// Visits the headings of [list] and its nested containers in document
  /// order, returning `false` once [predicate] does.
  bool walkList(List<MarkdownBlockNode> list) {
    for (int i = 0; i < list.length; i++) {
      final MarkdownBlockNode b = list[i];
      if (b is HeadingNode) {
        if (!predicate(b)) {
          return false;
        }
        continue;
      }
      if (!holdsChildBlockLists(b)) {
        continue;
      }
      forEachChildBlockList(b, _visitChildren);
      if (!_ok) {
        return false;
      }
    }
    return true;
  }
}

/// Materializes lazy [HeadingNode.slug] values across [blocks] and uncited
/// [footnotes] without allocating a [MarkdownOutlineItem] list.
void resolveHeadingSlugsInBlocks(
  List<MarkdownBlockNode> blocks,
  List<FootnoteDefinitionNode> footnotes, {
  required MarkdownOptions options,
  int headingCount = -1,
}) {
  if (!options.headingSlugs || (blocks.isEmpty && footnotes.isEmpty)) {
    return;
  }
  if (headingCount >= 0 && footnotes.isEmpty) {
    int topFound = 0;
    for (int i = 0; i < blocks.length; i++) {
      final MarkdownBlockNode b = blocks[i];
      if (b is HeadingNode) {
        _consumeSlug(b.slug);
        topFound++;
      }
    }
    if (topFound == headingCount) {
      return;
    }
  }
  everyDocumentHeading(blocks, footnotes, (HeadingNode h) {
    _consumeSlug(h.slug);
    return true;
  });
}

/// Returns whether every [HeadingNode] in [blocks] and uncited [footnotes] has
/// an eagerly materialized slug without triggering lazy evaluation.
bool allHeadingSlugsResolved(
  List<MarkdownBlockNode> blocks,
  List<FootnoteDefinitionNode> footnotes,
) => everyDocumentHeading(blocks, footnotes, isHeadingSlugResolved);
