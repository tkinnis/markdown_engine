import 'package:markdown_engine/markdown_engine.dart';

const MarkdownEngine _engine = MarkdownEngine();

/// The blocks the view resolves for [source], which parses to one HTML
/// block under [options]: its [HtmlBlockNode.resolvedBlocks].
List<MarkdownBlockNode> resolvedBlocksOf(
  String source,
  MarkdownOptions options,
) {
  final List<MarkdownBlockNode> blocks = _engine
      .parse(source, options: options)
      .blocks;
  if (blocks.length != 1 || blocks.single is! HtmlBlockNode) {
    throw StateError('not one HTML block: $blocks');
  }
  return (blocks.single as HtmlBlockNode).resolvedBlocks;
}

/// The blocks the view draws for [source] under [options]: its blocks,
/// each HTML block replaced by the blocks it resolves to. A raw element left
/// open reads the blocks after it into it, so such a source draws the
/// blocks the document stream folds it to rather than one HTML block.
List<MarkdownBlockNode> drawnBlocksOf(String source, MarkdownOptions options) =>
    <MarkdownBlockNode>[
      for (final MarkdownBlockNode block
          in _engine.parse(source, options: options).blocks)
        if (block is HtmlBlockNode) ...block.resolvedBlocks else block,
    ];

/// The shapes of the blocks [source]'s one HTML block resolves to under
/// [options] ([blockShape]).
List<String> resolvedShapeOf(String source, MarkdownOptions options) =>
    <String>[
      for (final MarkdownBlockNode block in resolvedBlocksOf(source, options))
        blockShape(block),
    ];

/// The shapes of [source]'s blocks under [options] ([blockShape]), each
/// HTML block replaced by the blocks it resolves to.
List<String> documentShapeOf(String source, MarkdownOptions options) =>
    drawnBlocksOf(source, options).map(blockShape).toList();

/// [block] written as its kind and content, ids and spans left out:
/// `P(...)` for a paragraph, `H<n>(...)` for a heading,
/// `Code(literal|language)`, `Table[row; row]` with each row's cells joined
/// by `|`, `Quote[...]`, `Div[...]` for an aligned block and
/// `List[item; item]`, children joined by `, `; any other kind is its type
/// name. Inline content is written as [inlineMarkup] writes it.
String blockShape(MarkdownBlockNode block) => switch (block) {
  ParagraphNode(:final List<MarkdownInlineNode> children) =>
    'P(${inlineMarkup(children)})',
  HeadingNode(:final int level, :final List<MarkdownInlineNode> children) =>
    'H$level(${inlineMarkup(children)})',
  CodeBlockNode(:final String literal, :final String? language) =>
    'Code(${_escape(literal)}|${language ?? ''})',
  TableNode() =>
    'Table[${<String>[
      for (final List<TableCellNode> row in <List<TableCellNode>>[if (block.headers.isNotEmpty) block.headers, ...block.rows]) row.map((TableCellNode c) => inlineMarkup(c.children)).join('|'),
    ].join('; ')}]',
  BlockQuoteNode(:final List<MarkdownBlockNode> children) =>
    'Quote[${children.map(blockShape).join(', ')}]',
  AlignedBlockNode(:final List<MarkdownBlockNode> children) =>
    'Div[${children.map(blockShape).join(', ')}]',
  ListNode(:final List<ListItemNode> items) =>
    'List[${<String>[for (final ListItemNode item in items) item.children.map(blockShape).join(', ')].join('; ')}]',
  _ => block.runtimeType.toString(),
};

/// [nodes] written as markup that shows which element holds which text:
/// text as it is (a line feed as `\n`), `<b>` for strong, `<i>` for
/// emphasis, `<a href="…">` for a link, `<img src="…">` for an image,
/// `<br>` for a line break, `<a id="…">` for an anchor and `<code>` for a
/// code span; any other node is its type name in brackets.
String inlineMarkup(List<MarkdownInlineNode> nodes) {
  final StringBuffer out = StringBuffer();
  void write(MarkdownInlineNode node) {
    switch (node) {
      case TextNode(:final String text):
        out.write(_escape(text));
      case StrongNode(:final List<MarkdownInlineNode> children):
        out.write('<b>');
        children.forEach(write);
        out.write('</b>');
      case EmphasisNode(:final List<MarkdownInlineNode> children):
        out.write('<i>');
        children.forEach(write);
        out.write('</i>');
      case LinkNode(:final List<MarkdownInlineNode> children):
        out.write('<a href="${node.destination}">');
        children.forEach(write);
        out.write('</a>');
      case ImageNode(:final String destination):
        out.write('<img src="$destination">');
      case InlineBreakNode():
        out.write('<br>');
      case AnchorInlineNode(
        :final String id,
        :final List<MarkdownInlineNode> children,
      ):
        out.write('<a id="$id">');
        children.forEach(write);
        out.write('</a>');
      case CodeSpanNode(:final String code):
        out.write('<code>${_escape(code)}</code>');
      default:
        out.write('[${node.runtimeType}]');
    }
  }

  nodes.forEach(write);
  return out.toString();
}

String _escape(String text) => text.replaceAll('\n', r'\n');
