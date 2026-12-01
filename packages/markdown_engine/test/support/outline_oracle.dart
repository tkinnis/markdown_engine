import 'package:markdown_engine/markdown_engine.dart';
import 'package:markdown_engine/src/ast.dart';

/// The outline walk as it stood before the single-pass walker: it descends
/// into every container and reads child deltas through the generic
/// accessors. Tests compare the engine's outline against it.
List<MarkdownOutlineItem> referenceOutline(
  List<MarkdownBlockNode> blocks, {
  required MarkdownOptions options,
}) {
  final List<MarkdownOutlineItem> out = <MarkdownOutlineItem>[];

  void walk(List<MarkdownBlockNode> list, int offsetDelta, int lineDelta) {
    for (int i = 0; i < list.length; i++) {
      final MarkdownBlockNode b = list[i];
      switch (b) {
        case HeadingNode():
          if (options.headingSlugs || b.explicitId != null) {
            final SourceSpan span = (offsetDelta == 0 && lineDelta == 0)
                ? b.span
                : b.span.shift(offsetDelta, lineDelta);
            out.add(
              MarkdownOutlineItem(
                text: b.text,
                level: b.level,
                line: span.startLine,
                slug: b.slug ?? slugifyHeadingText(b.text),
                span: span,
              ),
            );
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
          walk(
            rawBlockQuoteChildren(b),
            offsetDelta + rawContainerChildOffsetDelta(b),
            lineDelta + rawContainerChildLineDelta(b),
          );
        case AlertNode():
          walk(
            rawAlertChildren(b),
            offsetDelta + rawContainerChildOffsetDelta(b),
            lineDelta + rawContainerChildLineDelta(b),
          );
        case ListNode():
          final int listOff = offsetDelta + rawContainerChildOffsetDelta(b);
          final int listLine = lineDelta + rawContainerChildLineDelta(b);
          final List<ListItemNode> items = rawListItems(b);
          for (int j = 0; j < items.length; j++) {
            final ListItemNode item = items[j];
            walk(
              rawListItemChildren(item),
              listOff + rawContainerChildOffsetDelta(item),
              listLine + rawContainerChildLineDelta(item),
            );
          }
        case ListItemNode():
          walk(
            rawListItemChildren(b),
            offsetDelta + rawContainerChildOffsetDelta(b),
            lineDelta + rawContainerChildLineDelta(b),
          );
        case DetailsBlockNode():
          walk(
            rawDetailsChildren(b),
            offsetDelta + rawContainerChildOffsetDelta(b),
            lineDelta + rawContainerChildLineDelta(b),
          );
        case AlignedBlockNode():
          walk(
            rawAlignedChildren(b),
            offsetDelta + rawContainerChildOffsetDelta(b),
            lineDelta + rawContainerChildLineDelta(b),
          );
        case FigureBlockNode():
          walk(
            rawFigureChildren(b),
            offsetDelta + rawContainerChildOffsetDelta(b),
            lineDelta + rawContainerChildLineDelta(b),
          );
        case DefinitionListNode():
          final int dlOff = offsetDelta + rawContainerChildOffsetDelta(b);
          final int dlLine = lineDelta + rawContainerChildLineDelta(b);
          final List<DefinitionGroup> groups = rawDefinitionGroups(b);
          for (int j = 0; j < groups.length; j++) {
            final DefinitionGroup g = groups[j];
            final int gOff = dlOff + rawDefinitionGroupOffsetDelta(g);
            final int gLine = dlLine + rawDefinitionGroupLineDelta(g);
            final List<List<MarkdownBlockNode>> defs = rawDefinitionBodies(g);
            for (int k = 0; k < defs.length; k++) {
              walk(defs[k], gOff, gLine);
            }
          }
        case FootnoteDefinitionNode():
          walk(
            rawFootnoteDefChildren(b),
            offsetDelta + rawContainerChildOffsetDelta(b),
            lineDelta + rawContainerChildLineDelta(b),
          );
        case FootnoteSectionNode():
          final int secOff = offsetDelta + rawContainerChildOffsetDelta(b);
          final int secLine = lineDelta + rawContainerChildLineDelta(b);
          final List<FootnoteDefinitionNode> defs = rawFootnoteSectionDefs(b);
          for (int j = 0; j < defs.length; j++) {
            final FootnoteDefinitionNode d = defs[j];
            walk(
              rawFootnoteDefChildren(d),
              secOff + rawContainerChildOffsetDelta(d),
              secLine + rawContainerChildLineDelta(d),
            );
          }
      }
    }
  }

  walk(blocks, 0, 0);
  return out;
}
