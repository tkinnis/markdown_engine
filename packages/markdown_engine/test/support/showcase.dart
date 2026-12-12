// The showcase's data model for tests: the options it is written for, the
// documents that make it up, the budget pages, the combinations it holds and
// the one walk over a parsed document that every showcase check reads.
import 'dart:io';

import 'package:markdown_engine/markdown_engine.dart';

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
const List<ShowcaseCombination> showcaseCombinations = <ShowcaseCombination>[];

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
