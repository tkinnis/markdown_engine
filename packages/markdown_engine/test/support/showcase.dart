// The showcase's data model for tests: the options it is written for, the
// documents that make it up, the budget pages, the combinations it holds and
// the one walk over a parsed document that every showcase check reads.
import 'dart:io';

import 'package:markdown_engine/markdown_engine.dart';
import 'package:markdown_engine/src/float_hosts.dart'
    show MarkdownFloatSide, floatSideOf;

import 'repo_root.dart';

/// The options `doc/SHOWCASE.md` is written for: GitHub's preset with the
/// engine's extensions switched on.
///
/// The options snippet in `doc/SHOWCASE.md` states the same values, and the
/// showcase test holds the two equal.
final MarkdownOptions showcaseOptions = const MarkdownOptions.github().copyWith(
  definitionLists: true,
  highlight: true,
  subscript: true,
  superscript: true,
  smartPunctuation: true,
  explicitHeadingIds: true,
  abbreviations: true,
  mathSyntax: MarkdownMathSyntax.both,
  alertPlacement: MarkdownAlertPlacement.anyDepth,
  emojiSet: MarkdownEmojiSet.gemojiPlusCompact,
  htmlTagSet: MarkdownHtmlTagSet.engine,
);

/// The repository-relative path of the showcase's main document.
const String showcaseMainPath = 'doc/SHOWCASE.md';

/// The repository-relative path of the directory that holds the showcase's
/// other documents, its images and its budget pages.
const String showcaseDirectoryPath = 'doc/showcase';

/// The repository-relative path of the directory that holds the budget pages.
const String showcaseBudgetsPath = '$showcaseDirectoryPath/budgets';

/// `doc/SHOWCASE.md` followed by every `*.md` file under `doc/showcase/`
/// outside `budgets/`, in path order, each parsed with [showcaseOptions].
///
/// Each `path` is relative to the repository root and uses `/` as its
/// separator.
List<({String path, MarkdownDocument document})> showcaseDocuments() {
  final List<String> paths = <String>[
    showcaseMainPath,
    ..._markdownFilesUnder(
      showcaseDirectoryPath,
    ).where((String path) => !path.startsWith('$showcaseBudgetsPath/')),
  ];
  const MarkdownEngine engine = MarkdownEngine();
  return <({String path, MarkdownDocument document})>[
    for (final String path in paths)
      (
        path: path,
        document: engine.parse(readRepoFile(path), options: showcaseOptions),
      ),
  ];
}

/// Every `*.md` file under `doc/showcase/budgets/`, in path order, relative
/// to the repository root; empty when the directory does not exist.
List<String> budgetPages() => _markdownFilesUnder(showcaseBudgetsPath);

/// A combination of constructs the showcase holds, such as a table inside a
/// list item.
final class ShowcaseCombination {
  /// Creates a combination named [name] that is present when [holds] is true
  /// for at least one node of the showcase.
  const ShowcaseCombination(this.name, this.holds);

  /// What the combination is, as a failure names it.
  final String name;

  /// Whether `node`, under `ancestors`, is an instance of the combination.
  ///
  /// The arguments are those [visitShowcaseNodes] passes to its visitor.
  final bool Function(List<Object> ancestors, Object node) holds;
}

/// The combinations the showcase holds. Each one is present when its
/// [ShowcaseCombination.holds] is true for at least one visit of
/// [visitShowcaseNodes] over [showcaseDocuments].
final List<ShowcaseCombination> showcaseCombinations = <ShowcaseCombination>[
  // Containers holding heavy blocks.
  ShowcaseCombination(
    'display math inside an alert',
    (List<Object> a, Object n) => n is MathBlockNode && _within<AlertNode>(a),
  ),
  ShowcaseCombination(
    'display math inside a list item',
    (List<Object> a, Object n) =>
        n is MathBlockNode && _within<ListItemNode>(a),
  ),
  ShowcaseCombination(
    'display math inside a footnote',
    (List<Object> a, Object n) =>
        n is MathBlockNode && _within<FootnoteDefinitionNode>(a),
  ),
  ShowcaseCombination(
    'Mermaid inside a list item',
    (List<Object> a, Object n) => _isMermaid(n) && _within<ListItemNode>(a),
  ),
  ShowcaseCombination(
    'Mermaid inside a quote',
    (List<Object> a, Object n) => _isMermaid(n) && _within<BlockQuoteNode>(a),
  ),
  ShowcaseCombination(
    'Mermaid inside an alert',
    (List<Object> a, Object n) => _isMermaid(n) && _within<AlertNode>(a),
  ),
  ShowcaseCombination(
    'Mermaid inside an open <details>',
    (List<Object> a, Object n) => _isMermaid(n) && _withinOpenDetails(a),
  ),
  ShowcaseCombination(
    'a table inside a list item',
    (List<Object> a, Object n) => n is TableNode && _within<ListItemNode>(a),
  ),
  ShowcaseCombination(
    'a table inside <details>',
    (List<Object> a, Object n) =>
        n is TableNode && _within<DetailsBlockNode>(a),
  ),
  ShowcaseCombination(
    'a table inside a footnote',
    (List<Object> a, Object n) =>
        n is TableNode && _within<FootnoteDefinitionNode>(a),
  ),
  ShowcaseCombination(
    'a table inside an alert',
    (List<Object> a, Object n) => n is TableNode && _within<AlertNode>(a),
  ),
  ShowcaseCombination(
    'a fenced code block inside an alert',
    (List<Object> a, Object n) => _isFencedCode(n) && _within<AlertNode>(a),
  ),
  ShowcaseCombination(
    'a fenced code block inside <details>',
    (List<Object> a, Object n) =>
        _isFencedCode(n) && _within<DetailsBlockNode>(a),
  ),
  ShowcaseCombination(
    'a fenced code block inside a definition',
    (List<Object> a, Object n) =>
        _isFencedCode(n) && _within<DefinitionGroup>(a),
  ),
  ShowcaseCombination(
    'a list inside a definition',
    (List<Object> a, Object n) => n is ListNode && _within<DefinitionGroup>(a),
  ),
  ShowcaseCombination(
    'a list inside a footnote',
    (List<Object> a, Object n) =>
        n is ListNode && _within<FootnoteDefinitionNode>(a),
  ),
  // A bullet list inside a footnote draws as an inline block, as GitHub's
  // stylesheet draws it; an ordered one stays a block.
  ShowcaseCombination(
    'the inline-block list in a footnote',
    (List<Object> a, Object n) =>
        n is ListNode && !n.ordered && _within<FootnoteDefinitionNode>(a),
  ),
  // Under the GitHub presets a list inside ten bullet lists draws as items
  // of the tenth.
  ShowcaseCombination(
    'a list item hoisted past ten levels of its kind',
    (List<Object> a, Object n) =>
        n is ListNode &&
        a.whereType<ListNode>().length == 9 &&
        n.items.any(
          (ListItemNode item) =>
              item.children.isNotEmpty &&
              item.children.first.toPlainText() == '11',
        ),
  ),
  // Code. A tab after other text on its line ends at a stop that text
  // decides; a tab that starts a line always ends at the first stop.
  ShowcaseCombination(
    'tab stops in a code block',
    (List<Object> a, Object n) =>
        _isFencedCode(n) &&
        (n as CodeBlockNode).literal.contains(_tabAfterText),
  ),
  // Lists.
  ShowcaseCombination(
    'an ordered task item',
    (List<Object> a, Object n) =>
        n is ListItemNode &&
        n.isTaskItem &&
        a.isNotEmpty &&
        a.last is ListNode &&
        (a.last as ListNode).ordered,
  ),
  // Seven or eight digits: the nine-digit start has its own entry.
  ShowcaseCombination(
    'an ordered start of at least 1,000,000',
    (List<Object> a, Object n) =>
        n is ListNode && n.ordered && n.start >= 1000000 && n.start < 100000000,
  ),
  ShowcaseCombination(
    'a nine-digit start',
    (List<Object> a, Object n) =>
        n is ListNode &&
        n.ordered &&
        n.start >= 100000000 &&
        n.start <= 999999999,
  ),
  ShowcaseCombination(
    'an empty list item',
    (List<Object> a, Object n) => n is ListItemNode && n.children.isEmpty,
  ),
  ShowcaseCombination(
    'a list item whose first block is a heading',
    (List<Object> a, Object n) =>
        n is ListItemNode &&
        n.children.isNotEmpty &&
        n.children.first is HeadingNode,
  ),
  ShowcaseCombination(
    'a list item whose first block is a fence',
    (List<Object> a, Object n) =>
        n is ListItemNode &&
        n.children.isNotEmpty &&
        _isFencedCode(n.children.first),
  ),
  // Headings and breaks.
  ShowcaseCombination(
    'a multi-line setext heading',
    (List<Object> a, Object n) =>
        n is HeadingNode &&
        n.isSetext &&
        n.children.any((MarkdownInlineNode c) => c is SoftBreakNode),
  ),
  ShowcaseCombination(
    'InlineBreakNode in a heading',
    (List<Object> a, Object n) =>
        n is InlineBreakNode && _within<HeadingNode>(a),
  ),
  ShowcaseCombination(
    'KbdInlineNode in a heading',
    (List<Object> a, Object n) => n is KbdInlineNode && _within<HeadingNode>(a),
  ),
  ShowcaseCombination(
    'a hard break inside strong',
    (List<Object> a, Object n) => n is HardBreakNode && _within<StrongNode>(a),
  ),
  ShowcaseCombination(
    'a soft break inside a link',
    (List<Object> a, Object n) => n is SoftBreakNode && _within<LinkNode>(a),
  ),
  ShowcaseCombination(
    'KbdInlineNode in a link',
    (List<Object> a, Object n) => n is KbdInlineNode && _within<LinkNode>(a),
  ),
  // References and images.
  ShowcaseCombination(
    'a footnote reference in a heading',
    (List<Object> a, Object n) =>
        n is FootnoteRefNode && _within<HeadingNode>(a),
  ),
  ShowcaseCombination(
    'a footnote reference in a table cell',
    (List<Object> a, Object n) =>
        n is FootnoteRefNode && _within<TableCellNode>(a),
  ),
  // The "both floats" pair: an image floated left beside its paragraph's
  // text, and one floated right on its own line. One predicate sees one
  // node, so the pair is two combinations, each found on its own.
  ShowcaseCombination(
    'an image floated left',
    (List<Object> a, Object n) =>
        n is ImageNode && floatSideOf(n.align) == MarkdownFloatSide.left,
  ),
  ShowcaseCombination(
    'an image floated right',
    (List<Object> a, Object n) =>
        n is ImageNode && floatSideOf(n.align) == MarkdownFloatSide.right,
  ),
  ShowcaseCombination(
    'an image in a heading',
    (List<Object> a, Object n) => n is ImageNode && _within<HeadingNode>(a),
  ),
  ShowcaseCombination(
    'an image in an alert',
    (List<Object> a, Object n) => n is ImageNode && _within<AlertNode>(a),
  ),
  ShowcaseCombination(
    'an image in a table cell',
    (List<Object> a, Object n) => n is ImageNode && _within<TableCellNode>(a),
  ),
  // The node carries no record of how it was written, so the reference form
  // is recognised by the title only its link reference definition supplies;
  // the showcase test holds that the image's source is the reference form.
  ShowcaseCombination(
    'a reference-style image',
    (List<Object> a, Object n) =>
        n is ImageNode &&
        n.destination == 'showcase/blue.png' &&
        n.title == 'Reference title',
  ),
  // Inline. A code span has no children, so the check is on its text: the
  // emoji code, the smart punctuation and the abbreviation are still there
  // as written.
  ShowcaseCombination(
    'smart punctuation, emoji and abbreviation inside a code span stay '
    'literal',
    (List<Object> a, Object n) =>
        n is CodeSpanNode &&
        n.literal.contains(':tada:') &&
        n.literal.contains(' -- ') &&
        n.literal.contains('"quotes"') &&
        n.literal.contains('...') &&
        n.literal.contains('HTML'),
  ),
  ShowcaseCombination(
    'a superscript holding emphasis',
    (List<Object> a, Object n) =>
        n is EmphasisNode && a.isNotEmpty && a.last is SuperscriptNode,
  ),
  // A spaced single-tilde span is struck through under the tight script
  // rule: the strike's source is its text and one tilde on each side.
  ShowcaseCombination(
    'a spaced single-tilde span struck through',
    (List<Object> a, Object n) =>
        n is StrikethroughNode &&
        n.toPlainText().contains(' ') &&
        n.span.endOffset - n.span.startOffset == n.toPlainText().length + 2,
  ),
  ShowcaseCombination(
    'a highlight holding a link',
    (List<Object> a, Object n) =>
        n is LinkNode && a.isNotEmpty && a.last is HighlightNode,
  ),
  ShowcaseCombination(
    'a strike holding a highlight',
    (List<Object> a, Object n) =>
        n is HighlightNode && a.isNotEmpty && a.last is StrikethroughNode,
  ),
  ShowcaseCombination(
    'a highlight holding a strike',
    (List<Object> a, Object n) =>
        n is StrikethroughNode && a.isNotEmpty && a.last is HighlightNode,
  ),
  // HTML.
  ShowcaseCombination(
    'three-deep <kbd>',
    (List<Object> a, Object n) =>
        n is KbdInlineNode && a.whereType<KbdInlineNode>().length >= 2,
  ),
  ShowcaseCombination(
    'a summary holding <b>',
    // Under resolveHtml a summary's `<b>` element is a strong node among the
    // summary's inlines, whose source is its text between `<b>` and `</b>`.
    (List<Object> a, Object n) =>
        n is StrongNode &&
        a.isNotEmpty &&
        a.last is DetailsBlockNode &&
        n.span.endOffset - n.span.startOffset == n.toPlainText().length + 7,
  ),
  ShowcaseCombination(
    'an <a name> anchor',
    (List<Object> a, Object n) => n is AnchorInlineNode && n.name != null,
  ),
  // Figures, by where the caption sits among the figure's children.
  ShowcaseCombination(
    'a figure with its caption last',
    (List<Object> a, Object n) =>
        n is FigureBlockNode &&
        n.hasCaption &&
        n.children.isNotEmpty &&
        n.captionPosition == n.children.length,
  ),
  ShowcaseCombination(
    'a figure with its caption first',
    (List<Object> a, Object n) =>
        n is FigureBlockNode &&
        n.hasCaption &&
        n.children.isNotEmpty &&
        n.captionPosition == 0,
  ),
  ShowcaseCombination(
    'a figure with its caption between two blocks',
    (List<Object> a, Object n) =>
        n is FigureBlockNode &&
        n.hasCaption &&
        n.captionPosition > 0 &&
        n.captionPosition < n.children.length,
  ),
  ShowcaseCombination(
    'a figure with no caption',
    (List<Object> a, Object n) =>
        n is FigureBlockNode && !n.hasCaption && n.children.isNotEmpty,
  ),
  // A figure's HTML content resolves inside an HtmlBlockNode; Markdown
  // content written between blank lines is a direct child block.
  ShowcaseCombination(
    'a figure holding Markdown content',
    (List<Object> a, Object n) =>
        n is FigureBlockNode &&
        n.hasCaption &&
        n.captionPosition == n.children.length &&
        n.children.any(_isMarkdownImageParagraph),
  ),
  ShowcaseCombination(
    'a footnote reference at the end of a wrapping prose sentence',
    (List<Object> a, Object n) =>
        n is FootnoteRefNode &&
        n.occurrenceIndex >= 3 &&
        _within<ParagraphNode>(a),
  ),
  ShowcaseCombination(
    'an HTML table cell spanning rows and columns',
    (List<Object> a, Object n) => a.any(
      (Object x) => x is TableCellNode && x.rowspan > 1 && x.colspan > 1,
    ),
  ),
  ShowcaseCombination(
    'an HTML list mixing loose and tight items',
    (List<Object> a, Object n) =>
        n is ListNode && n.items.any((ListItemNode item) => item.tight != null),
  ),
  ShowcaseCombination(
    'a tab inside a code span',
    (List<Object> a, Object n) => n is CodeSpanNode && n.literal.contains('\t'),
  ),
];

/// Whether [ancestors] holds a [T].
bool _within<T>(List<Object> ancestors) => ancestors.any((Object a) => a is T);

/// Whether the innermost [DetailsBlockNode] in [ancestors] starts open.
bool _withinOpenDetails(List<Object> ancestors) =>
    ancestors.whereType<DetailsBlockNode>().lastOrNull?.initiallyOpen ?? false;

/// Whether [node] is a fenced code block other than a diagram.
bool _isFencedCode(Object node) =>
    node is CodeBlockNode && node.isFenced && node.language != 'mermaid';

/// A tab that follows other text on its line.
final RegExp _tabAfterText = RegExp('[^\t\n]\t');

/// Whether [node] is a Mermaid diagram's fenced block.
bool _isMermaid(Object node) =>
    node is CodeBlockNode && node.isFenced && node.language == 'mermaid';

/// Whether [node] is a paragraph the Markdown parser built that holds an
/// image, not one an HTML block resolves to.
bool _isMarkdownImageParagraph(MarkdownBlockNode node) =>
    node is ParagraphNode &&
    node.children.any((MarkdownInlineNode c) => c is ImageNode);

/// Calls [visit] once for every block and inline node of [document], at every
/// depth, parents before their children and children in document order.
///
/// `node` is a [MarkdownBlockNode] or a [MarkdownInlineNode]. `ancestors` runs
/// from the document's top-level block to the node's parent and is empty for
/// a top-level block. Besides block and inline nodes it holds the structural
/// parts the walk passes through: the [TableCellNode] around a cell's
/// inlines, and the [DefinitionGroup] around a term and its definitions.
///
/// The walk reaches list items, table header and body cells, definition terms
/// and definitions, footnote sections and definitions, the children of quotes,
/// alerts, details, aligned blocks and figures, a details summary, a figure
/// caption, the blocks an HTML block resolves to, and the children of every
/// inline container (emphasis, strong, strikethrough, highlight, subscript,
/// superscript, link, image alt text, `kbd`, abbreviation and anchor).
void visitShowcaseNodes(
  MarkdownDocument document,
  void Function(List<Object> ancestors, Object node) visit,
) {
  _ShowcaseWalk(visit).blocks(document.blocks);
}

final class _ShowcaseWalk {
  _ShowcaseWalk(this._visit);

  final void Function(List<Object> ancestors, Object node) _visit;
  final List<Object> _ancestors = <Object>[];

  void blocks(List<MarkdownBlockNode> nodes) {
    for (final MarkdownBlockNode node in nodes) {
      _block(node);
    }
  }

  void _block(MarkdownBlockNode node) {
    _visit(List<Object>.unmodifiable(_ancestors), node);
    _ancestors.add(node);
    switch (node) {
      case FrontmatterNode():
      case CodeBlockNode():
      case ThematicBreakNode():
      case MathBlockNode():
        break;
      case HeadingNode():
        _inlines(node.children);
      case ParagraphNode():
        _inlines(node.children);
      case BlockQuoteNode():
        blocks(node.children);
      case AlertNode():
        blocks(node.children);
      case ListNode():
        blocks(node.items);
      case ListItemNode():
        blocks(node.children);
      case TableNode():
        node.headers.forEach(_cell);
        for (final List<TableCellNode> row in node.rows) {
          row.forEach(_cell);
        }
      case HtmlBlockNode():
        blocks(node.resolvedBlocks);
      case DetailsBlockNode():
        _inlines(node.summaryInlines);
        blocks(node.children);
      case AlignedBlockNode():
        blocks(node.children);
      case FigureBlockNode():
        _inlines(node.captionInlines);
        blocks(node.children);
      case DefinitionListNode():
        node.groups.forEach(_definitionGroup);
      case FootnoteDefinitionNode():
        blocks(node.children);
      case FootnoteSectionNode():
        blocks(node.definitions);
    }
    _ancestors.removeLast();
  }

  void _cell(TableCellNode cell) {
    _ancestors.add(cell);
    _inlines(cell.children);
    _ancestors.removeLast();
  }

  void _definitionGroup(DefinitionGroup group) {
    _ancestors.add(group);
    _inlines(group.term);
    for (final List<MarkdownBlockNode> definition in group.definitions) {
      blocks(definition);
    }
    _ancestors.removeLast();
  }

  void _inlines(List<MarkdownInlineNode> nodes) {
    for (final MarkdownInlineNode node in nodes) {
      _inline(node);
    }
  }

  void _inline(MarkdownInlineNode node) {
    _visit(List<Object>.unmodifiable(_ancestors), node);
    _ancestors.add(node);
    switch (node) {
      case TextNode():
      case SoftBreakNode():
      case HardBreakNode():
      case CodeSpanNode():
      case MathInlineNode():
      case FootnoteRefNode():
      case PictureInlineNode():
      case InlineBreakNode():
      case RawHtmlInlineNode():
        break;
      case EmphasisNode():
        _inlines(node.children);
      case StrongNode():
        _inlines(node.children);
      case StrikethroughNode():
        _inlines(node.children);
      case HighlightNode():
        _inlines(node.children);
      case SubscriptNode():
        _inlines(node.children);
      case SuperscriptNode():
        _inlines(node.children);
      case LinkNode():
        _inlines(node.children);
      case ImageNode():
        _inlines(node.children);
      case KbdInlineNode():
        _inlines(node.children);
      case AbbrInlineNode():
        _inlines(node.children);
      case AnchorInlineNode():
        _inlines(node.children);
    }
    _ancestors.removeLast();
  }
}

/// Every `*.md` file under the repository-relative [directory], at any depth,
/// sorted, relative to the repository root with `/` separators; empty when
/// the directory does not exist.
List<String> _markdownFilesUnder(String directory) {
  final Directory root = Directory(repoPath(directory));
  if (!root.existsSync()) {
    return const <String>[];
  }
  return <String>[
    for (final FileSystemEntity entity in root.listSync(recursive: true))
      if (entity is File && entity.path.endsWith('.md'))
        repoRelativePath(entity),
  ]..sort();
}
