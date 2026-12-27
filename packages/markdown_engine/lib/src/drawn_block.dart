// Which blocks draw nothing.
import 'ast.dart';
import 'drawn_inline.dart' show inlinesDrawLine;
import 'float_hosts.dart' show floatCountOf;
import 'html_block_parser.dart' show ResolvedHtmlFragment, omissionsOfFragment;
import 'options.dart' show MarkdownOptions;

/// Package-internal: whether [block] draws nothing in a view that shows no
/// frontmatter: a paragraph whose inlines draw no line and host no float, an
/// aligned block or a table with nothing but such blocks, or an HTML block
/// whose resolved fragment holds nothing but such blocks.
///
/// This is the one answer to whether a block draws. The converter asks it to
/// end a heading's group on a block that draws, and the view to space blocks.
///
/// A block that reports an omission draws, since its notice takes room. With
/// [restDraws] off, the rest of an HTML conversion that [block] carries counts
/// as no content.
///
/// [options] are the options [block] is drawn under. [anyDraws] answers for the
/// blocks inside [block], under the options they are drawn under, and
/// [fragmentOf] resolves an HTML block, so a caller that keeps either answer
/// is not made to work it out again.
bool blockDrawsNothing(
  MarkdownBlockNode block, {
  required MarkdownOptions? options,
  required bool Function(
    List<MarkdownBlockNode> blocks,
    MarkdownOptions? options,
  )
  anyDraws,
  required ResolvedHtmlFragment Function(HtmlBlockNode block) fragmentOf,
  bool restDraws = true,
}) {
  switch (block) {
    case FrontmatterNode():
      return true;
    case ParagraphNode():
      if (restDraws && block.omissions.isNotEmpty) {
        return false;
      }
      if (options != null &&
          options.resolveHtml &&
          floatCountOf(block, fallbackOptions: options) > 0) {
        return false;
      }
      return !inlinesDrawLine(
        block.children,
        resolveHtml: options?.resolveHtml ?? false,
        softBreakAsHardBreak: options?.softBreakAsHardBreak ?? false,
      );
    case AlignedBlockNode():
      return !(restDraws && block.omissions.isNotEmpty) &&
          !anyDraws(block.children, options);
    case HtmlBlockNode():
      final ResolvedHtmlFragment fragment = fragmentOf(block);
      return omissionsOfFragment(fragment).isEmpty &&
          !anyDraws(
            fragment.blocks,
            htmlBlockResolutionOptions(
              block,
              options ?? const MarkdownOptions(),
            ),
          );
    case TableNode():
      if (tableColumnCount(block) > 0 ||
          (restDraws
              ? block.omissions.isNotEmpty
              : block.omittedRowCount > 0 || block.omittedColumnCount > 0)) {
        return false;
      }
      return !block.captions.any(
        (List<MarkdownBlockNode> caption) => anyDraws(caption, options),
      );
    case HeadingNode():
    case BlockQuoteNode():
    case AlertNode():
    case ListNode():
    case ListItemNode():
    case DetailsBlockNode():
    case FigureBlockNode():
    case CodeBlockNode():
    case ThematicBreakNode():
    case MathBlockNode():
    case DefinitionListNode():
    case FootnoteDefinitionNode():
    case FootnoteSectionNode():
      return false;
  }
}
