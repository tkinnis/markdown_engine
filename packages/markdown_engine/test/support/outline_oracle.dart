import 'package:markdown_engine/markdown_engine.dart';

/// The outline walk through the public getters, which hand back every child
/// already shifted, so it reads no child delta. Tests compare the engine's
/// outline against it.
List<MarkdownOutlineItem> referenceOutline(
  List<MarkdownBlockNode> blocks, {
  required MarkdownOptions options,
}) {
  final List<MarkdownOutlineItem> out = <MarkdownOutlineItem>[];

  void walk(List<MarkdownBlockNode> list) {
    for (final MarkdownBlockNode b in list) {
      switch (b) {
        case HeadingNode():
          if (options.headingSlugs || b.explicitId != null) {
            out.add(
              MarkdownOutlineItem(
                text: b.text,
                level: b.level,
                line: b.span.startLine,
                slug:
                    b.slug ??
                    slugifyHeadingText(b.text, style: options.headingSlugStyle),
                span: b.span,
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
          walk(b.children);
        case AlertNode():
          walk(b.children);
        case ListNode():
          for (final ListItemNode item in b.items) {
            walk(item.children);
          }
        case ListItemNode():
          walk(b.children);
        case DetailsBlockNode():
          walk(b.children);
        case AlignedBlockNode():
          walk(b.children);
        case FigureBlockNode():
          walk(b.children);
        case DefinitionListNode():
          for (final DefinitionGroup g in b.groups) {
            for (final List<MarkdownBlockNode> body in g.definitions) {
              walk(body);
            }
          }
        case FootnoteDefinitionNode():
          walk(b.children);
        case FootnoteSectionNode():
          for (final FootnoteDefinitionNode d in b.definitions) {
            walk(d.children);
          }
      }
    }
  }

  walk(blocks);
  return out;
}
