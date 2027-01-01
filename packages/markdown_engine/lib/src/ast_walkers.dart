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

/// Returns whether [block] or any of its nested containers holds a
/// [HeadingNode], in a child list or in inline content that took it in
/// ([HtmlRunAttachment.absorbedHeadings]).
bool blockContainsHeading(MarkdownBlockNode block) {
  if (block is HeadingNode || absorbedHeadingsOf(block) != null) {
    return true;
  }
  if (block is HtmlBlockNode) {
    return htmlBlockHoldsHeadings(block);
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
    if (block is HeadingNode || absorbedHeadingsOf(block) != null) {
      return true;
    }
    if (block is HtmlBlockNode) {
      return htmlBlockHoldsHeadings(block);
    }
    if (!holdsChildBlockLists(block)) {
      return false;
    }
    forEachChildBlockList(block, _visitChildren);
    return _found;
  }
}

/// The headings inline content took in ([HtmlRunAttachment.absorbedHeadings])
/// of the run nodes a heading walk is inside of, given to the walk where they
/// stand in the source between the headings the child lists hold, so every
/// walk visits a document's headings in one order.
final class _AbsorbedHeadingWalk {
  _AbsorbedHeadingWalk(this._visit);

  /// Visits a heading and answers the one that takes its place.
  final HeadingNode Function(HeadingNode heading) _visit;

  final List<_AbsorbedHeadingRun> _open = <_AbsorbedHeadingRun>[];

  /// Starts on the headings of [attachment], the one of a run node stored at
  /// [offsetDelta] from its place in the source.
  void enter(HtmlRunAttachment attachment, int offsetDelta) => _open.add(
    _AbsorbedHeadingRun(
      attachment.absorbedHeadings!,
      attachment.offsetDelta + offsetDelta,
    ),
  );

  /// Visits the headings not visited yet that start before [offset].
  void visitBefore(int offset) {
    for (int i = 0; i < _open.length; i++) {
      _visitRun(_open[i], offset);
    }
  }

  /// Visits the rest of the headings of the run node entered last, and answers
  /// its headings as the walk left them: the list it holds when none changed.
  List<AbsorbedHeading> leave() {
    final _AbsorbedHeadingRun run = _open.removeLast();
    _visitRun(run, null);
    return run.headings;
  }

  void _visitRun(_AbsorbedHeadingRun run, int? before) {
    while (run.next < run.headings.length) {
      final AbsorbedHeading held = run.headings[run.next];
      if (before != null && held.startOffset + run.offsetDelta >= before) {
        return;
      }
      final HeadingNode visited = _visit(held.heading);
      if (!identical(visited, held.heading)) {
        if (!run.changed) {
          run.headings = List<AbsorbedHeading>.of(run.headings);
          run.changed = true;
        }
        run.headings[run.next] = (
          startOffset: held.startOffset,
          heading: visited,
        );
      }
      run.next++;
    }
  }
}

final class _AbsorbedHeadingRun {
  _AbsorbedHeadingRun(this.headings, this.offsetDelta);

  List<AbsorbedHeading> headings;
  final int offsetDelta;
  int next = 0;
  bool changed = false;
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

/// Whether [heading] carries an author explicit ID active under [options]:
/// either Markdown explicit heading IDs (`{#id}`) are enabled or `resolveHtml`
/// is on (under which HTML `<h1..h6 id="…">` sets [HeadingNode.explicitId]
/// while Markdown `{#id}` is only extracted when
/// [MarkdownOptions.explicitHeadingIds] is true).
@pragma('vm:prefer-inline')
bool headingHasExplicitId(HeadingNode heading, MarkdownOptions options) =>
    (options.explicitHeadingIds || options.resolveHtml) &&
    heading.explicitId != null;

/// Whether a heading under [options], with [hasExplicitId] and [isNested],
/// takes a generated slug from the document's [HeadingSlugGenerator].
@pragma('vm:prefer-inline')
bool headingAllowsGeneratedSlug(
  MarkdownOptions options, {
  required bool hasExplicitId,
  required bool isNested,
}) => options.headingSlugs && !hasExplicitId && !isNested;

/// Whether [heading] takes a generated slug from the document's
/// [HeadingSlugGenerator] under [options].
@pragma('vm:prefer-inline')
bool headingTakesGeneratedSlug(HeadingNode heading, MarkdownOptions options) =>
    headingAllowsGeneratedSlug(
      options,
      hasExplicitId: headingHasExplicitId(heading, options),
      isNested: isNestedHeading(heading),
    );

/// The slug a heading carries without running a [HeadingSlugGenerator]
/// when it takes no generated slug: its active explicit ID, `''` when
/// [MarkdownOptions.headingSlugs] is on, or `null` when heading slugs are off.
@pragma('vm:prefer-inline')
String? fixedHeadingSlug(
  MarkdownOptions options, {
  required String? explicitId,
  required bool hasExplicitId,
}) => hasExplicitId ? explicitId : (options.headingSlugs ? '' : null);

/// Resolves [heading]'s slug under [options], advancing [generator] only
/// when [headingTakesGeneratedSlug] holds.
@pragma('vm:prefer-inline')
String? resolveHeadingSlug(
  HeadingNode heading,
  MarkdownOptions options,
  HeadingSlugGenerator generator,
) => headingTakesGeneratedSlug(heading, options)
    ? generator.generate(headingSlugBaseOf(heading))
    : fixedHeadingSlug(
        options,
        explicitId: heading.explicitId,
        hasExplicitId: headingHasExplicitId(heading, options),
      );

void _walkSettledHeadingTexts(
  MarkdownBlockNode block,
  MarkdownOptions options,
  void Function(String) onHeadingText,
) {
  HeadingNode visit(HeadingNode heading) {
    if (headingTakesGeneratedSlug(heading, options)) {
      onHeadingText(headingSlugBaseOf(heading));
    }
    return heading;
  }

  _AbsorbedHeadingWalk? absorbed;
  void walkBlock(MarkdownBlockNode b, int offsetDelta, int lineDelta) {
    if (b is HeadingNode) {
      absorbed?.visitBefore(b.span.startOffset + offsetDelta);
      visit(b);
      return;
    }
    if (!blockContainsHeading(b)) {
      return;
    }
    final bool absorbs = absorbedHeadingsOf(b) != null;
    if (absorbs) {
      (absorbed ??= _AbsorbedHeadingWalk(
        visit,
      )).enter(htmlRunAttachmentOf(b)!, offsetDelta);
    }
    // An HTML block with no heading is left to its first reader.
    if (b is! HtmlBlockNode || htmlBlockHoldsHeadings(b)) {
      forEachChildBlockListWithDeltas(b, offsetDelta, lineDelta, (
        List<MarkdownBlockNode> children,
        int childOffsetDelta,
        int childLineDelta,
      ) {
        for (int i = 0; i < children.length; i++) {
          walkBlock(children[i], childOffsetDelta, childLineDelta);
        }
      });
    }
    if (absorbs) {
      absorbed!.leave();
    }
  }

  walkBlock(block, 0, 0);
}

/// The text [heading]'s slug is made from: its attached slug base
/// ([headingSlugTextOf]) when it has one, else [HeadingNode.text]. Every slug
/// walk, the stream's heading-text replays included, reads it here.
String headingSlugBaseOf(HeadingNode heading) =>
    headingSlugTextOf(heading) ?? heading.text;

MarkdownOutlineItem _outlineItemForHeading(
  HeadingNode heading, {
  String? slug,
  MarkdownSlugStyle slugStyle = MarkdownSlugStyle.engine,
}) {
  return MarkdownOutlineItem(
    text: headingOutlineTextOf(heading) ?? heading.text,
    level: heading.level,
    line: heading.span.startLine,
    slug:
        slug ??
        heading.slug ??
        slugifyHeadingText(headingSlugBaseOf(heading), style: slugStyle),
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
      if (options.headingSlugs || headingHasExplicitId(b, options)) {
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
      if (b is HtmlBlockNode) {
        if (!htmlBlockHoldsHeadings(b)) {
          continue;
        }
      } else if (!holdsChildBlockLists(b)) {
        continue;
      }
      forEachChildBlockListWithDeltas(
        b,
        offsetDelta,
        lineDelta,
        _visitChildren,
      );
    }
  }

  void _add(HeadingNode b, int offsetDelta, int lineDelta) {
    if (!options.headingSlugs && !headingHasExplicitId(b, options)) {
      return;
    }
    final SourceSpan span = (offsetDelta == 0 && lineDelta == 0)
        ? b.span
        : b.span.shift(offsetDelta, lineDelta);
    out.add(
      MarkdownOutlineItem(
        text: headingOutlineTextOf(b) ?? b.text,
        level: b.level,
        line: span.startLine,
        slug:
            b.slug ??
            slugifyHeadingText(
              headingSlugBaseOf(b),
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
  return rebindFrozenTable(
    table,
    headers: visitedHeaders.cells,
    rows: nextRows == null ? prevRows : freezeFreshList(nextRows),
    captions: nextCaptions == null
        ? prevCaptions
        : freezeFreshList(nextCaptions),
    contentIdentity: null,
  );
}

/// [block] with [visit] applied to each block it holds directly, for a walk
/// that changes headings: a container that holds none, and every block that
/// is not a container, is returned as it is, and so is a container whose
/// blocks [visit] returns unchanged. A rebuilt container keeps its id, its
/// span and the run tree [block] carries.
///
/// The children are read as stored when [raw], which spares a moved
/// container the copies its shifted spans need, and with the spans the
/// document gives them otherwise. An [HtmlBlockNode] holds its blocks in a
/// fragment, whose rebuild the caller owns, so it is returned as it is.
MarkdownBlockNode rebuildContainerBlock(
  MarkdownBlockNode block,
  MarkdownBlockNode Function(MarkdownBlockNode) visit, {
  required bool raw,
}) {
  if (block is HeadingNode ||
      block is HtmlBlockNode ||
      !blockContainsHeading(block)) {
    return block;
  }

  // The rebuilt container, or [block] when no child in [children] changed.
  MarkdownBlockNode rebuiltWith(
    List<MarkdownBlockNode> children,
    MarkdownBlockNode Function(List<MarkdownBlockNode> children) rebuild,
  ) {
    final List<MarkdownBlockNode> next = _visitBlockList(children, visit);
    return identical(next, children) ? block : rebuild(next);
  }

  final MarkdownBlockNode rebuilt = switch (block) {
    HeadingNode() ||
    HtmlBlockNode() ||
    FrontmatterNode() ||
    ParagraphNode() ||
    CodeBlockNode() ||
    ThematicBreakNode() ||
    MathBlockNode() => block,
    TableNode() => _visitTableNode(block, visit, raw: raw),
    BlockQuoteNode() => rebuiltWith(
      raw ? rawBlockQuoteChildren(block) : block.children,
      (List<MarkdownBlockNode> children) => createFrozenBlockQuoteNode(
        blockId: block.blockId,
        children: children,
        span: block.span,
      ),
    ),
    AlertNode() => rebuiltWith(
      raw ? rawAlertChildren(block) : block.children,
      (List<MarkdownBlockNode> children) => createFrozenAlertNode(
        blockId: block.blockId,
        kind: block.kind,
        title: block.title,
        children: children,
        span: block.span,
      ),
    ),
    ListNode() => () {
      final List<ListItemNode> items = raw ? rawListItems(block) : block.items;
      final List<ListItemNode> next = _visitEach(items, visit);
      return identical(next, items)
          ? block
          : rebindFrozenListNode(block, items: next);
    }(),
    ListItemNode() => rebuiltWith(
      raw ? rawListItemChildren(block) : block.children,
      (List<MarkdownBlockNode> children) =>
          rebindFrozenListItem(block, children: children),
    ),
    DetailsBlockNode() => rebuiltWith(
      raw ? rawDetailsChildren(block) : block.children,
      (List<MarkdownBlockNode> children) => rebindFrozenDetailsBlock(
        block,
        children: children,
        summaryInlines: raw
            ? rawDetailsSummaryInlines(block)
            : block.summaryInlines,
      ),
    ),
    AlignedBlockNode() => rebuiltWith(
      raw ? rawAlignedChildren(block) : block.children,
      (List<MarkdownBlockNode> children) =>
          rebindFrozenAlignedBlock(block, children: children),
    ),
    FigureBlockNode() => rebuiltWith(
      raw ? rawFigureChildren(block) : block.children,
      (List<MarkdownBlockNode> children) => rebindFrozenFigure(
        block,
        children: children,
        captionInlines: raw
            ? rawFigureCaptionInlines(block)
            : block.captionInlines,
      ),
    ),
    DefinitionListNode() => _rebuildDefinitionList(block, visit, raw: raw),
    FootnoteDefinitionNode() => rebuiltWith(
      raw ? rawFootnoteDefChildren(block) : block.children,
      (List<MarkdownBlockNode> children) => createFrozenFootnoteDefinitionNode(
        blockId: block.blockId,
        label: block.label,
        index: block.index,
        referenceCount: block.referenceCount,
        children: children,
        span: block.span,
      ),
    ),
    FootnoteSectionNode() => () {
      final List<FootnoteDefinitionNode> definitions = raw
          ? rawFootnoteSectionDefs(block)
          : block.definitions;
      final List<FootnoteDefinitionNode> next = _visitEach(definitions, visit);
      return identical(next, definitions)
          ? block
          : createFrozenFootnoteSectionNode(
              blockId: block.blockId,
              definitions: next,
              span: block.span,
            );
    }(),
  };
  return identical(rebuilt, block) ? block : carryRunAttachment(block, rebuilt);
}

MarkdownBlockNode _rebuildDefinitionList(
  DefinitionListNode list,
  MarkdownBlockNode Function(MarkdownBlockNode) visit, {
  required bool raw,
}) {
  final List<DefinitionGroup> groups = raw
      ? rawDefinitionGroups(list)
      : list.groups;
  List<DefinitionGroup>? nextGroups;
  for (int g = 0; g < groups.length; g++) {
    final DefinitionGroup group = groups[g];
    final List<List<MarkdownBlockNode>> bodies = raw
        ? rawDefinitionBodies(group)
        : group.definitions;
    List<List<MarkdownBlockNode>>? nextBodies;
    for (int b = 0; b < bodies.length; b++) {
      final List<MarkdownBlockNode> next = _visitBlockList(bodies[b], visit);
      if (!identical(next, bodies[b])) {
        nextBodies ??= List<List<MarkdownBlockNode>>.of(bodies);
        nextBodies[b] = next;
      }
    }
    if (nextBodies != null) {
      nextGroups ??= List<DefinitionGroup>.of(groups);
      nextGroups[g] = rebindFrozenDefinitionGroup(
        group,
        term: raw ? rawDefinitionTerm(group) : group.term,
        definitions: freezeFreshList(nextBodies),
      );
    }
  }
  return nextGroups == null
      ? list
      : rebindFrozenDefinitionList(list, groups: freezeFreshList(nextGroups));
}

/// [heading] with [slug] and its other content as it is, a copy when it has
/// another slug. An [HtmlRunAttachment] stays with [heading]: a caller whose
/// block stands for it carries that over ([carryRunAttachment]).
HeadingNode headingWithSlug(HeadingNode heading, String? slug) {
  if (slug == heading.slug) {
    return heading;
  }
  return carryHeadingSlugText(
    heading,
    createFrozenHeadingNode(
      blockId: heading.blockId,
      level: heading.level,
      text: heading.text,
      slug: slug,
      explicitId: heading.explicitId,
      children: heading.children,
      isSetext: heading.isSetext,
      span: heading.span,
    ),
  );
}

/// Recomputes deduplicated heading slugs across resolved HTML [blocks] using
/// [slugGenerator], optionally appending outline entries into [outline]
/// shifted by ([offsetDelta], [lineDelta]), notifying [onHeadingRebuilt]
/// whenever a [HeadingNode] is replaced, and calling [beforeHeading] with the
/// place of each one before its slug is taken.
List<MarkdownBlockNode> recomputeResolvedHtmlBlockSlugs(
  List<MarkdownBlockNode> blocks,
  MarkdownOptions options,
  HeadingSlugGenerator slugGenerator, {
  List<MarkdownOutlineItem>? outline,
  int offsetDelta = 0,
  int lineDelta = 0,
  void Function(HeadingNode oldHeading, HeadingNode newHeading)?
  onHeadingRebuilt,
  void Function(int startOffset)? beforeHeading,
}) {
  MarkdownBlockNode visitHtmlChild(MarkdownBlockNode child) {
    if (child is! HeadingNode && child is! HtmlBlockNode) {
      return rebuildContainerBlock(child, visitHtmlChild, raw: true);
    }
    final MarkdownBlockNode visitedChild = switch (child) {
      HeadingNode() => () {
        beforeHeading?.call(child.span.startOffset + offsetDelta);
        final bool hasExplicit = headingHasExplicitId(child, options);
        final String? slug = resolveHeadingSlug(child, options, slugGenerator);
        if (outline != null && (options.headingSlugs || hasExplicit)) {
          final SourceSpan span = (offsetDelta == 0 && lineDelta == 0)
              ? child.span
              : child.span.shift(offsetDelta, lineDelta);
          outline.add(
            MarkdownOutlineItem(
              text: headingOutlineTextOf(child) ?? child.text,
              level: child.level,
              line: span.startLine,
              slug:
                  slug ??
                  slugifyHeadingText(
                    headingSlugBaseOf(child),
                    style: options.headingSlugStyle,
                  ),
              span: span,
            ),
          );
        }
        return headingWithSlug(child, slug);
      }(),
      HtmlBlockNode() => () {
        if (!htmlBlockHoldsHeadings(child)) {
          return child;
        }
        final ResolvedHtmlFragment pre = rawPreResolvedHtmlFragment(child)!;
        final List<MarkdownBlockNode> updatedInner =
            recomputeResolvedHtmlBlockSlugs(
              pre.blocks,
              options,
              slugGenerator,
              outline: outline,
              offsetDelta: offsetDelta + rawHtmlChildOffsetDelta(child),
              lineDelta: lineDelta + rawHtmlChildLineDelta(child),
              onHeadingRebuilt: onHeadingRebuilt,
              beforeHeading: beforeHeading,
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
      _ => child,
    };
    if (identical(visitedChild, child)) {
      return child;
    }
    final MarkdownBlockNode carried = carryRunAttachment(child, visitedChild);
    if (child is HeadingNode) {
      onHeadingRebuilt?.call(child, carried as HeadingNode);
    }
    return carried;
  }

  return _visitBlockList(blocks, visitHtmlChild);
}

/// Recomputes deduplicated heading slugs and outline items recursively across
/// all container blocks in [blocks], reusing unchanged containers by reference.
/// The rebuilt blocks carry the facts [blocks] hold ([carryRunAttachment]),
/// the split groups the fold feeds as one block among them. A heading inline
/// content took in ([HtmlRunAttachment.absorbedHeadings]) takes its slug among
/// the others, in source order, and has no outline entry.
({List<MarkdownBlockNode> blocks, List<MarkdownOutlineItem> outline})
recomputeSlugsAndOutline(
  List<MarkdownBlockNode> blocks,
  MarkdownOptions options, {
  HeadingSlugGenerator? slugGenerator,
}) {
  final HeadingSlugGenerator gen =
      slugGenerator ?? HeadingSlugGenerator(style: options.headingSlugStyle);
  final List<MarkdownOutlineItem> outline = <MarkdownOutlineItem>[];
  late final _AbsorbedHeadingWalk absorbed = _AbsorbedHeadingWalk(
    (HeadingNode heading) =>
        headingWithSlug(heading, resolveHeadingSlug(heading, options, gen)),
  );
  bool absorbs = false;
  void beforeHeading(int startOffset) {
    if (absorbs) {
      absorbed.visitBefore(startOffset);
    }
  }

  late final MarkdownBlockNode Function(MarkdownBlockNode) visitBlock;

  MarkdownBlockNode visitLists(MarkdownBlockNode b) {
    if (b is! HeadingNode && b is! HtmlBlockNode) {
      return rebuildContainerBlock(b, visitBlock, raw: false);
    }
    final MarkdownBlockNode rebuilt = switch (b) {
      HeadingNode() => () {
        beforeHeading(b.span.startOffset);
        final bool hasExplicit = headingHasExplicitId(b, options);
        final String? slug = resolveHeadingSlug(b, options, gen);
        if (options.headingSlugs || hasExplicit) {
          outline.add(
            _outlineItemForHeading(
              b,
              slug: slug,
              slugStyle: options.headingSlugStyle,
            ),
          );
        }
        return headingWithSlug(b, slug);
      }(),
      HtmlBlockNode() => () {
        if (!htmlBlockHoldsHeadings(b)) {
          return b;
        }
        final ResolvedHtmlFragment pre = rawPreResolvedHtmlFragment(b)!;
        final List<MarkdownBlockNode> updatedInner =
            recomputeResolvedHtmlBlockSlugs(
              pre.blocks,
              options,
              gen,
              outline: outline,
              offsetDelta: rawHtmlChildOffsetDelta(b),
              lineDelta: rawHtmlChildLineDelta(b),
              beforeHeading: beforeHeading,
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
      _ => b,
    };
    return identical(rebuilt, b) ? b : carryRunAttachment(b, rebuilt);
  }

  visitBlock = (MarkdownBlockNode b) {
    final List<AbsorbedHeading>? held = absorbedHeadingsOf(b);
    if (held == null) {
      return visitLists(b);
    }
    absorbs = true;
    final HtmlRunAttachment attachment = htmlRunAttachmentOf(b)!;
    absorbed.enter(attachment, 0);
    final MarkdownBlockNode rebuilt = visitLists(b);
    final List<AbsorbedHeading> numbered = absorbed.leave();
    return identical(numbered, held)
        ? rebuilt
        : attachHtmlRunAttachment(
            rebuilt,
            attachment.withAbsorbedHeadings(numbered),
          );
  };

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
) => _visitEach(list, visit);

/// [list] with [visit] applied to each block, or [list] itself when every
/// block came back as it was. [visit] returns a block of the kind it is
/// given.
List<T> _visitEach<T extends MarkdownBlockNode>(
  List<T> list,
  MarkdownBlockNode Function(MarkdownBlockNode) visit,
) {
  List<T>? copy;
  for (int i = 0; i < list.length; i++) {
    final T orig = list[i];
    final MarkdownBlockNode next = visit(orig);
    if (!identical(next, orig)) {
      copy ??= List<T>.of(list);
      copy[i] = next as T;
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
      for (final AbsorbedHeading held
          in absorbedHeadingsOf(b) ?? const <AbsorbedHeading>[]) {
        if (!predicate(held.heading)) {
          return false;
        }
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
