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
    for (final MarkdownBlockNode b in list) {
      total++;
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
          walk(rawBlockQuoteChildren(b));
        case AlertNode():
          walk(rawAlertChildren(b));
        case ListNode():
          final List<ListItemNode> items = rawListItems(b);
          for (int i = 0; i < items.length; i++) {
            total++;
            walk(rawListItemChildren(items[i]));
          }
        case ListItemNode():
          walk(rawListItemChildren(b));
        case DetailsBlockNode():
          walk(rawDetailsChildren(b));
        case AlignedBlockNode():
          walk(rawAlignedChildren(b));
        case FigureBlockNode():
          walk(rawFigureChildren(b));
        case DefinitionListNode():
          for (final DefinitionGroup g in rawDefinitionGroups(b)) {
            for (final List<MarkdownBlockNode> def in rawDefinitionBodies(g)) {
              walk(def);
            }
          }
        case FootnoteDefinitionNode():
          walk(rawFootnoteDefChildren(b));
        case FootnoteSectionNode():
          for (final FootnoteDefinitionNode d in rawFootnoteSectionDefs(b)) {
            total++;
            walk(rawFootnoteDefChildren(d));
          }
      }
    }
  }

  walk(blocks);
  return total;
}

/// Returns whether [block] or any of its nested containers holds a [HeadingNode].
bool blockContainsHeading(MarkdownBlockNode block) {
  switch (block) {
    case HeadingNode():
      return true;
    case FrontmatterNode():
    case ParagraphNode():
    case CodeBlockNode():
    case TableNode():
    case ThematicBreakNode():
    case MathBlockNode():
      return false;
    case HtmlBlockNode():
      return rawPreResolvedHtmlFragment(block)?.hasHeadings ?? false;
    case BlockQuoteNode():
      return containsHeadingInBlocks(rawBlockQuoteChildren(block));
    case AlertNode():
      return containsHeadingInBlocks(rawAlertChildren(block));
    case ListNode():
      final List<ListItemNode> items = rawListItems(block);
      for (int i = 0; i < items.length; i++) {
        if (containsHeadingInBlocks(rawListItemChildren(items[i]))) {
          return true;
        }
      }
      return false;
    case ListItemNode():
      return containsHeadingInBlocks(rawListItemChildren(block));
    case DetailsBlockNode():
      return containsHeadingInBlocks(rawDetailsChildren(block));
    case AlignedBlockNode():
      return containsHeadingInBlocks(rawAlignedChildren(block));
    case FigureBlockNode():
      return containsHeadingInBlocks(rawFigureChildren(block));
    case DefinitionListNode():
      final List<DefinitionGroup> groups = rawDefinitionGroups(block);
      for (int i = 0; i < groups.length; i++) {
        final List<List<MarkdownBlockNode>> defs = rawDefinitionBodies(
          groups[i],
        );
        for (int j = 0; j < defs.length; j++) {
          if (containsHeadingInBlocks(defs[j])) {
            return true;
          }
        }
      }
      return false;
    case FootnoteDefinitionNode():
      return containsHeadingInBlocks(rawFootnoteDefChildren(block));
    case FootnoteSectionNode():
      final List<FootnoteDefinitionNode> defs = rawFootnoteSectionDefs(block);
      for (int i = 0; i < defs.length; i++) {
        if (containsHeadingInBlocks(rawFootnoteDefChildren(defs[i]))) {
          return true;
        }
      }
      return false;
  }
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
  void walkBlock(MarkdownBlockNode b) {
    switch (b) {
      case HeadingNode():
        final bool hasExplicit =
            options.explicitHeadingIds && b.explicitId != null;
        if (!hasExplicit) {
          onHeadingText(b.text);
        }
      case FrontmatterNode():
      case ParagraphNode():
      case CodeBlockNode():
      case TableNode():
      case ThematicBreakNode():
      case MathBlockNode():
        break;
      case HtmlBlockNode():
        final ResolvedHtmlFragment? pre = rawPreResolvedHtmlFragment(b);
        if (pre != null && pre.hasHeadings) {
          for (final MarkdownBlockNode child in pre.blocks) {
            walkBlock(child);
          }
        }
      case BlockQuoteNode():
        if (blockContainsHeading(b)) {
          for (final MarkdownBlockNode child in rawBlockQuoteChildren(b)) {
            walkBlock(child);
          }
        }
      case AlertNode():
        if (blockContainsHeading(b)) {
          for (final MarkdownBlockNode child in rawAlertChildren(b)) {
            walkBlock(child);
          }
        }
      case ListNode():
        if (blockContainsHeading(b)) {
          for (final ListItemNode item in rawListItems(b)) {
            for (final MarkdownBlockNode child in rawListItemChildren(item)) {
              walkBlock(child);
            }
          }
        }
      case ListItemNode():
        if (blockContainsHeading(b)) {
          for (final MarkdownBlockNode child in rawListItemChildren(b)) {
            walkBlock(child);
          }
        }
      case DetailsBlockNode():
        if (blockContainsHeading(b)) {
          for (final MarkdownBlockNode child in rawDetailsChildren(b)) {
            walkBlock(child);
          }
        }
      case AlignedBlockNode():
        if (blockContainsHeading(b)) {
          for (final MarkdownBlockNode child in rawAlignedChildren(b)) {
            walkBlock(child);
          }
        }
      case FigureBlockNode():
        if (blockContainsHeading(b)) {
          for (final MarkdownBlockNode child in rawFigureChildren(b)) {
            walkBlock(child);
          }
        }
      case DefinitionListNode():
        if (blockContainsHeading(b)) {
          for (final DefinitionGroup g in rawDefinitionGroups(b)) {
            for (final List<MarkdownBlockNode> def in rawDefinitionBodies(g)) {
              for (final MarkdownBlockNode child in def) {
                walkBlock(child);
              }
            }
          }
        }
      case FootnoteDefinitionNode():
        if (blockContainsHeading(b)) {
          for (final MarkdownBlockNode child in rawFootnoteDefChildren(b)) {
            walkBlock(child);
          }
        }
      case FootnoteSectionNode():
        if (blockContainsHeading(b)) {
          for (final FootnoteDefinitionNode d in rawFootnoteSectionDefs(b)) {
            for (final MarkdownBlockNode child in rawFootnoteDefChildren(d)) {
              walkBlock(child);
            }
          }
        }
    }
  }

  walkBlock(block);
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
  _collectOutlineInto(blocks, 0, 0, options, out);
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

/// Appends the outline entries of [list] to [out] in document order, shifting
/// each heading's span by the accumulated container child deltas
/// [offsetDelta] and [lineDelta].
void _collectOutlineInto(
  List<MarkdownBlockNode> list,
  int offsetDelta,
  int lineDelta,
  MarkdownOptions options,
  List<MarkdownOutlineItem> out,
) {
  for (int i = 0; i < list.length; i++) {
    final MarkdownBlockNode b = list[i];
    switch (b) {
      case HeadingNode():
        if (options.headingSlugs ||
            (options.explicitHeadingIds && b.explicitId != null)) {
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
                  slugifyHeadingText(b.text, style: options.headingSlugStyle),
              span: span,
            ),
          );
        }
      case FrontmatterNode():
      case ParagraphNode():
      case CodeBlockNode():
      case TableNode():
      case ThematicBreakNode():
      case MathBlockNode():
        break;
      case HtmlBlockNode():
        final ResolvedHtmlFragment? pre = rawPreResolvedHtmlFragment(b);
        if (pre != null && pre.hasHeadings) {
          _collectOutlineInto(
            pre.blocks,
            offsetDelta + rawHtmlChildOffsetDelta(b),
            lineDelta + rawHtmlChildLineDelta(b),
            options,
            out,
          );
        }
      case BlockQuoteNode():
        _collectOutlineInto(
          rawBlockQuoteChildren(b),
          offsetDelta + rawBlockQuoteChildOffsetDelta(b),
          lineDelta + rawBlockQuoteChildLineDelta(b),
          options,
          out,
        );
      case AlertNode():
        _collectOutlineInto(
          rawAlertChildren(b),
          offsetDelta + rawAlertChildOffsetDelta(b),
          lineDelta + rawAlertChildLineDelta(b),
          options,
          out,
        );
      case ListNode():
        final int listOff = offsetDelta + rawListChildOffsetDelta(b);
        final int listLine = lineDelta + rawListChildLineDelta(b);
        final List<ListItemNode> items = rawListItems(b);
        for (int j = 0; j < items.length; j++) {
          final ListItemNode item = items[j];
          _collectOutlineInto(
            rawListItemChildren(item),
            listOff + rawListItemChildOffsetDelta(item),
            listLine + rawListItemChildLineDelta(item),
            options,
            out,
          );
        }
      case ListItemNode():
        _collectOutlineInto(
          rawListItemChildren(b),
          offsetDelta + rawListItemChildOffsetDelta(b),
          lineDelta + rawListItemChildLineDelta(b),
          options,
          out,
        );
      case DetailsBlockNode():
        _collectOutlineInto(
          rawDetailsChildren(b),
          offsetDelta + rawDetailsChildOffsetDelta(b),
          lineDelta + rawDetailsChildLineDelta(b),
          options,
          out,
        );
      case AlignedBlockNode():
        _collectOutlineInto(
          rawAlignedChildren(b),
          offsetDelta + rawAlignedChildOffsetDelta(b),
          lineDelta + rawAlignedChildLineDelta(b),
          options,
          out,
        );
      case FigureBlockNode():
        _collectOutlineInto(
          rawFigureChildren(b),
          offsetDelta + rawFigureChildOffsetDelta(b),
          lineDelta + rawFigureChildLineDelta(b),
          options,
          out,
        );
      case DefinitionListNode():
        final int dlOff = offsetDelta + rawDefinitionListChildOffsetDelta(b);
        final int dlLine = lineDelta + rawDefinitionListChildLineDelta(b);
        final List<DefinitionGroup> groups = rawDefinitionGroups(b);
        for (int j = 0; j < groups.length; j++) {
          final DefinitionGroup g = groups[j];
          final int gOff = dlOff + rawDefinitionGroupOffsetDelta(g);
          final int gLine = dlLine + rawDefinitionGroupLineDelta(g);
          final List<List<MarkdownBlockNode>> defs = rawDefinitionBodies(g);
          for (int k = 0; k < defs.length; k++) {
            _collectOutlineInto(defs[k], gOff, gLine, options, out);
          }
        }
      case FootnoteDefinitionNode():
        _collectOutlineInto(
          rawFootnoteDefChildren(b),
          offsetDelta + rawFootnoteDefChildOffsetDelta(b),
          lineDelta + rawFootnoteDefChildLineDelta(b),
          options,
          out,
        );
      case FootnoteSectionNode():
        final int secOff = offsetDelta + rawFootnoteSectionChildOffsetDelta(b);
        final int secLine = lineDelta + rawFootnoteSectionChildLineDelta(b);
        final List<FootnoteDefinitionNode> defs = rawFootnoteSectionDefs(b);
        for (int j = 0; j < defs.length; j++) {
          final FootnoteDefinitionNode d = defs[j];
          _collectOutlineInto(
            rawFootnoteDefChildren(d),
            secOff + rawFootnoteDefChildOffsetDelta(d),
            secLine + rawFootnoteDefChildLineDelta(d),
            options,
            out,
          );
        }
    }
  }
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
    switch (b) {
      case HeadingNode():
        final bool hasExplicit =
            options.explicitHeadingIds && b.explicitId != null;
        final String? slug = hasExplicit
            ? b.explicitId!
            : (options.headingSlugs ? gen.generate(b.text) : null);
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
        return createFrozenHeadingNode(
          blockId: b.blockId,
          level: b.level,
          text: b.text,
          slug: slug,
          explicitId: b.explicitId,
          children: b.children,
          isSetext: b.isSetext,
          span: b.span,
        );
      case FrontmatterNode():
      case ParagraphNode():
      case CodeBlockNode():
      case TableNode():
      case ThematicBreakNode():
      case MathBlockNode():
        return b;
      case HtmlBlockNode():
        final ResolvedHtmlFragment? pre = rawPreResolvedHtmlFragment(b);
        if (pre == null || !pre.hasHeadings) {
          return b;
        }
        final int childOffD = rawHtmlChildOffsetDelta(b);
        final int childLineD = rawHtmlChildLineDelta(b);
        MarkdownBlockNode visitHtmlChild(MarkdownBlockNode child) {
          if (child is HeadingNode) {
            final bool hasExplicit =
                options.explicitHeadingIds && child.explicitId != null;
            final String? slug = hasExplicit
                ? child.explicitId!
                : (options.headingSlugs ? gen.generate(child.text) : null);
            if (options.headingSlugs || hasExplicit) {
              final SourceSpan span = (childOffD == 0 && childLineD == 0)
                  ? child.span
                  : child.span.shift(childOffD, childLineD);
              outline.add(
                MarkdownOutlineItem(
                  text: child.text,
                  level: child.level,
                  line: span.startLine,
                  slug:
                      slug ??
                      slugifyHeadingText(
                        child.text,
                        style: options.headingSlugStyle,
                      ),
                  span: span,
                ),
              );
            }
            if (slug == child.slug) {
              return child;
            }
            return createFrozenHeadingNode(
              blockId: child.blockId,
              level: child.level,
              text: child.text,
              slug: slug,
              explicitId: child.explicitId,
              children: rawHeadingInlines(child),
              isSetext: child.isSetext,
              span: child.span,
            );
          }
          if (child is BlockQuoteNode && blockContainsHeading(child)) {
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
          }
          if (child is AlertNode && blockContainsHeading(child)) {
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
          }
          if (child is ListNode && blockContainsHeading(child)) {
            final List<ListItemNode> prevItems = rawListItems(child);
            List<ListItemNode>? nextItems;
            for (int i = 0; i < prevItems.length; i++) {
              final ListItemNode item = prevItems[i];
              final ListItemNode visitedItem =
                  visitHtmlChild(item) as ListItemNode;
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
          }
          if (child is ListItemNode && blockContainsHeading(child)) {
            final List<MarkdownBlockNode> prevC = rawListItemChildren(child);
            final List<MarkdownBlockNode> nextC = _visitBlockList(
              prevC,
              visitHtmlChild,
            );
            return identical(nextC, prevC)
                ? child
                : createFrozenListItemNode(
                    blockId: child.blockId,
                    taskState: child.taskState,
                    children: nextC,
                    span: child.span,
                  );
          }
          if (child is DetailsBlockNode && blockContainsHeading(child)) {
            final List<MarkdownBlockNode> prevC = rawDetailsChildren(child);
            final List<MarkdownBlockNode> nextC = _visitBlockList(
              prevC,
              visitHtmlChild,
            );
            return identical(nextC, prevC)
                ? child
                : createFrozenDetailsBlockNode(
                    blockId: child.blockId,
                    summary: child.summary,
                    summaryInlines: rawDetailsSummaryInlines(child),
                    initiallyOpen: child.initiallyOpen,
                    hasSummaryElement: rawDetailsHasSummaryElement(child),
                    children: nextC,
                    span: child.span,
                  );
          }
          if (child is AlignedBlockNode && blockContainsHeading(child)) {
            final List<MarkdownBlockNode> prevC = rawAlignedChildren(child);
            final List<MarkdownBlockNode> nextC = _visitBlockList(
              prevC,
              visitHtmlChild,
            );
            return identical(nextC, prevC)
                ? child
                : createFrozenAlignedBlockNode(
                    blockId: child.blockId,
                    alignment: child.alignment,
                    anchorId: rawAlignedAnchorId(child),
                    isCenterTag: rawAlignedIsCenterTag(child),
                    hasExplicitAlign: rawAlignedHasExplicitAlign(child),
                    children: nextC,
                    span: child.span,
                  );
          }
          if (child is FigureBlockNode && blockContainsHeading(child)) {
            final List<MarkdownBlockNode> prevC = rawFigureChildren(child);
            final List<MarkdownBlockNode> nextC = _visitBlockList(
              prevC,
              visitHtmlChild,
            );
            return identical(nextC, prevC)
                ? child
                : createFrozenFigureBlockNode(
                    blockId: child.blockId,
                    children: nextC,
                    caption: child.caption,
                    captionInlines: rawFigureCaptionInlines(child),
                    span: child.span,
                  );
          }
          if (child is DefinitionListNode && blockContainsHeading(child)) {
            final List<DefinitionGroup> prevGroups = rawDefinitionGroups(child);
            List<DefinitionGroup>? nextGroups;
            for (int gi = 0; gi < prevGroups.length; gi++) {
              final DefinitionGroup g = prevGroups[gi];
              final List<List<MarkdownBlockNode>> prevDefs =
                  rawDefinitionBodies(g);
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
                nextGroups[gi] = createFrozenDefinitionGroup(
                  term: rawDefinitionTerm(g),
                  definitions: freezeFreshList(nextDefs),
                  span: g.span,
                );
              }
            }
            return nextGroups == null
                ? child
                : createFrozenDefinitionListNode(
                    blockId: child.blockId,
                    groups: freezeFreshList(nextGroups),
                    span: child.span,
                  );
          }
          return child;
        }

        final List<MarkdownBlockNode> updatedInner = _visitBlockList(
          pre.blocks,
          visitHtmlChild,
        );
        if (identical(updatedInner, pre.blocks)) {
          return b;
        }
        final List<HtmlBlockEntry>? rawEntries = pre.entries;
        final List<HtmlBlockEntry>? updatedEntries = rawEntries == null
            ? null
            : freezeFreshList<HtmlBlockEntry>(<HtmlBlockEntry>[
                for (int i = 0; i < rawEntries.length; i++)
                  HtmlBlockEntry(
                    updatedInner[i],
                    tableCaption: rawEntries[i].tableCaption,
                  ),
              ]);
        final ResolvedHtmlFragment updatedPre = ResolvedHtmlFragment(
          blocks: updatedInner,
          entries: updatedEntries,
          fallbackPlainText: pre.fallbackPlainText,
          hasHeadings: pre.hasHeadings,
        );
        return createShiftedHtmlBlockNode(
          blockId: b.blockId,
          literal: b.literal,
          blockType: b.blockType,
          span: b.span,
          contentIdentity: null,
          options: rawHtmlBlockOptions(b),
          preResolved: updatedPre,
          childOffsetDelta: childOffD,
          childLineDelta: childLineD,
        );
      case BlockQuoteNode():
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
      case AlertNode():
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
      case ListNode():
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
      case ListItemNode():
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
        return createFrozenListItemNode(
          blockId: b.blockId,
          taskState: b.taskState,
          children: updated,
          span: b.span,
        );
      case DetailsBlockNode():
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
        return createFrozenDetailsBlockNode(
          blockId: b.blockId,
          summary: b.summary,
          summaryInlines: b.summaryInlines,
          initiallyOpen: b.initiallyOpen,
          hasSummaryElement: rawDetailsHasSummaryElement(b),
          children: updated,
          span: b.span,
        );
      case AlignedBlockNode():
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
        return createFrozenAlignedBlockNode(
          blockId: b.blockId,
          alignment: b.alignment,
          anchorId: rawAlignedAnchorId(b),
          isCenterTag: rawAlignedIsCenterTag(b),
          hasExplicitAlign: rawAlignedHasExplicitAlign(b),
          children: updated,
          span: b.span,
        );
      case FigureBlockNode():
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
        return createFrozenFigureBlockNode(
          blockId: b.blockId,
          children: updated,
          caption: b.caption,
          captionInlines: b.captionInlines,
          span: b.span,
        );
      case DefinitionListNode():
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
            nextGroups[gi] = createFrozenDefinitionGroup(
              term: g.term,
              definitions: freezeFreshList(nextDefs),
              span: g.span,
            );
          }
        }
        if (nextGroups == null) {
          return b;
        }
        return createFrozenDefinitionListNode(
          blockId: b.blockId,
          groups: freezeFreshList(nextGroups),
          span: b.span,
        );
      case FootnoteDefinitionNode():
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
      case FootnoteSectionNode():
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
    }
  }

  final List<MarkdownBlockNode> updated = _visitBlockList(blocks, visitBlock);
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
      final MarkdownBlockNode b = list[i];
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
          for (int j = 0; j < headers.length; j++) {
            walkInlines(rawTableCellInlines(headers[j]));
          }
          final List<List<TableCellNode>> rows = rawTableRows(b);
          for (int r = 0; r < rows.length; r++) {
            final List<TableCellNode> row = rows[r];
            for (int c = 0; c < row.length; c++) {
              walkInlines(rawTableCellInlines(row[c]));
            }
          }
        case DetailsBlockNode():
          walkInlines(rawDetailsSummaryInlines(b));
          walkBlocks(rawDetailsChildren(b));
        case AlignedBlockNode():
          walkBlocks(rawAlignedChildren(b));
        case FigureBlockNode():
          walkBlocks(rawFigureChildren(b));
          walkInlines(rawFigureCaptionInlines(b));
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
  bool walkList(List<MarkdownBlockNode> list) {
    for (int i = 0; i < list.length; i++) {
      final MarkdownBlockNode b = list[i];
      switch (b) {
        case HeadingNode():
          if (!predicate(b)) {
            return false;
          }
        case FrontmatterNode():
        case ParagraphNode():
        case CodeBlockNode():
        case TableNode():
        case ThematicBreakNode():
        case HtmlBlockNode():
        case MathBlockNode():
          break;
        case BlockQuoteNode():
          if (!walkList(rawBlockQuoteChildren(b))) {
            return false;
          }
        case AlertNode():
          if (!walkList(rawAlertChildren(b))) {
            return false;
          }
        case ListNode():
          final List<ListItemNode> items = rawListItems(b);
          for (int j = 0; j < items.length; j++) {
            if (!walkList(rawListItemChildren(items[j]))) {
              return false;
            }
          }
        case ListItemNode():
          if (!walkList(rawListItemChildren(b))) {
            return false;
          }
        case DetailsBlockNode():
          if (!walkList(rawDetailsChildren(b))) {
            return false;
          }
        case AlignedBlockNode():
          if (!walkList(rawAlignedChildren(b))) {
            return false;
          }
        case FigureBlockNode():
          if (!walkList(rawFigureChildren(b))) {
            return false;
          }
        case DefinitionListNode():
          final List<DefinitionGroup> groups = rawDefinitionGroups(b);
          for (int j = 0; j < groups.length; j++) {
            final List<List<MarkdownBlockNode>> defs = rawDefinitionBodies(
              groups[j],
            );
            for (int k = 0; k < defs.length; k++) {
              if (!walkList(defs[k])) {
                return false;
              }
            }
          }
        case FootnoteDefinitionNode():
          if (!walkList(rawFootnoteDefChildren(b))) {
            return false;
          }
        case FootnoteSectionNode():
          final List<FootnoteDefinitionNode> defs = rawFootnoteSectionDefs(b);
          for (int j = 0; j < defs.length; j++) {
            if (!walkList(rawFootnoteDefChildren(defs[j]))) {
              return false;
            }
          }
      }
    }
    return true;
  }

  if (!walkList(blocks)) {
    return false;
  }
  for (int i = 0; i < footnotes.length; i++) {
    final FootnoteDefinitionNode fn = footnotes[i];
    if (fn.index == 0 && !walkList(rawFootnoteDefChildren(fn))) {
      return false;
    }
  }
  return true;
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
