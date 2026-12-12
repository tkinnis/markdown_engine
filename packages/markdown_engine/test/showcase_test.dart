import 'package:markdown_engine/markdown_engine.dart';
import 'package:test/test.dart';

import 'support/repo_root.dart';

final MarkdownOptions _showcaseOptions = const MarkdownOptions.github()
    .copyWith(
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

const Set<String> _expectedBlockTypes = <String>{
  'FrontmatterNode',
  'HeadingNode',
  'ParagraphNode',
  'CodeBlockNode',
  'BlockQuoteNode',
  'AlertNode',
  'ListNode',
  'ListItemNode',
  'TableNode',
  'ThematicBreakNode',
  'HtmlBlockNode',
  'DetailsBlockNode',
  'AlignedBlockNode',
  'FigureBlockNode',
  'MathBlockNode',
  'DefinitionListNode',
  'FootnoteDefinitionNode',
  'FootnoteSectionNode',
};

const Set<String> _expectedInlineTypes = <String>{
  'TextNode',
  'SoftBreakNode',
  'HardBreakNode',
  'CodeSpanNode',
  'EmphasisNode',
  'StrongNode',
  'StrikethroughNode',
  'HighlightNode',
  'SubscriptNode',
  'SuperscriptNode',
  'LinkNode',
  'ImageNode',
  'MathInlineNode',
  'FootnoteRefNode',
  'KbdInlineNode',
  'AbbrInlineNode',
  'AnchorInlineNode',
  'PictureInlineNode',
  'InlineBreakNode',
  'RawHtmlInlineNode',
};

String _blockTypeName(MarkdownBlockNode node) => switch (node) {
  FrontmatterNode() => 'FrontmatterNode',
  HeadingNode() => 'HeadingNode',
  ParagraphNode() => 'ParagraphNode',
  CodeBlockNode() => 'CodeBlockNode',
  BlockQuoteNode() => 'BlockQuoteNode',
  AlertNode() => 'AlertNode',
  ListNode() => 'ListNode',
  ListItemNode() => 'ListItemNode',
  TableNode() => 'TableNode',
  ThematicBreakNode() => 'ThematicBreakNode',
  HtmlBlockNode() => 'HtmlBlockNode',
  DetailsBlockNode() => 'DetailsBlockNode',
  AlignedBlockNode() => 'AlignedBlockNode',
  FigureBlockNode() => 'FigureBlockNode',
  MathBlockNode() => 'MathBlockNode',
  DefinitionListNode() => 'DefinitionListNode',
  FootnoteDefinitionNode() => 'FootnoteDefinitionNode',
  FootnoteSectionNode() => 'FootnoteSectionNode',
};

String _inlineTypeName(MarkdownInlineNode node) => switch (node) {
  TextNode() => 'TextNode',
  SoftBreakNode() => 'SoftBreakNode',
  HardBreakNode() => 'HardBreakNode',
  CodeSpanNode() => 'CodeSpanNode',
  EmphasisNode() => 'EmphasisNode',
  StrongNode() => 'StrongNode',
  StrikethroughNode() => 'StrikethroughNode',
  HighlightNode() => 'HighlightNode',
  SubscriptNode() => 'SubscriptNode',
  SuperscriptNode() => 'SuperscriptNode',
  LinkNode() => 'LinkNode',
  ImageNode() => 'ImageNode',
  MathInlineNode() => 'MathInlineNode',
  FootnoteRefNode() => 'FootnoteRefNode',
  KbdInlineNode() => 'KbdInlineNode',
  AbbrInlineNode() => 'AbbrInlineNode',
  AnchorInlineNode() => 'AnchorInlineNode',
  PictureInlineNode() => 'PictureInlineNode',
  InlineBreakNode() => 'InlineBreakNode',
  RawHtmlInlineNode() => 'RawHtmlInlineNode',
};

final class _ShowcaseCollector {
  final Set<String> blockTypes = <String>{};
  final Set<String> inlineTypes = <String>{};
  final Set<String> frontmatterFormats = <String>{};
  final Set<AlertKind> alertKinds = <AlertKind>{};
  final Set<bool> taskStates = <bool>{};

  void walkDocument(MarkdownDocument document) {
    _walkBlocks(document.blocks);
  }

  void _walkBlocks(List<MarkdownBlockNode> blocks) {
    for (final MarkdownBlockNode block in blocks) {
      _walkBlock(block);
    }
  }

  void _walkBlock(MarkdownBlockNode node) {
    blockTypes.add(_blockTypeName(node));
    switch (node) {
      case FrontmatterNode():
        frontmatterFormats.add(node.format);
      case HeadingNode():
        _walkInlines(node.children);
      case ParagraphNode():
        _walkInlines(node.children);
      case CodeBlockNode():
        break;
      case BlockQuoteNode():
        _walkBlocks(node.children);
      case AlertNode():
        alertKinds.add(node.kind);
        _walkBlocks(node.children);
      case ListNode():
        for (final ListItemNode item in node.items) {
          _walkBlock(item);
        }
      case ListItemNode():
        final bool? taskState = node.taskState;
        if (taskState != null) {
          taskStates.add(taskState);
        }
        _walkBlocks(node.children);
      case TableNode():
        for (final TableCellNode cell in node.headers) {
          _walkInlines(cell.children);
        }
        for (final List<TableCellNode> row in node.rows) {
          for (final TableCellNode cell in row) {
            _walkInlines(cell.children);
          }
        }
      case ThematicBreakNode():
        break;
      case HtmlBlockNode():
        _walkBlocks(node.resolvedBlocks);
      case DetailsBlockNode():
        _walkInlines(node.summaryInlines);
        _walkBlocks(node.children);
      case AlignedBlockNode():
        _walkBlocks(node.children);
      case FigureBlockNode():
        _walkInlines(node.captionInlines);
        _walkBlocks(node.children);
      case MathBlockNode():
        break;
      case DefinitionListNode():
        for (final DefinitionGroup group in node.groups) {
          _walkInlines(group.term);
          for (final List<MarkdownBlockNode> definition in group.definitions) {
            _walkBlocks(definition);
          }
        }
      case FootnoteDefinitionNode():
        _walkBlocks(node.children);
      case FootnoteSectionNode():
        for (final FootnoteDefinitionNode definition in node.definitions) {
          _walkBlock(definition);
        }
    }
  }

  void _walkInlines(List<MarkdownInlineNode> inlines) {
    for (final MarkdownInlineNode inline in inlines) {
      _walkInline(inline);
    }
  }

  void _walkInline(MarkdownInlineNode node) {
    inlineTypes.add(_inlineTypeName(node));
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
        _walkInlines(node.children);
      case StrongNode():
        _walkInlines(node.children);
      case StrikethroughNode():
        _walkInlines(node.children);
      case HighlightNode():
        _walkInlines(node.children);
      case SubscriptNode():
        _walkInlines(node.children);
      case SuperscriptNode():
        _walkInlines(node.children);
      case LinkNode():
        _walkInlines(node.children);
      case ImageNode():
        _walkInlines(node.children);
      case KbdInlineNode():
        _walkInlines(node.children);
      case AbbrInlineNode():
        _walkInlines(node.children);
      case AnchorInlineNode():
        _walkInlines(node.children);
    }
  }
}

void main() {
  const MarkdownEngine engine = MarkdownEngine();

  test(
    'showcase documents cover every block and inline AST subtype, alert kind, '
    'task state, and frontmatter variant',
    () {
      final String showcaseSource = readRepoFile('doc/SHOWCASE.md');
      final String tomlSource = readRepoFile(
        'doc/showcase/frontmatter-toml.md',
      );
      final String invalidSource = readRepoFile(
        'doc/showcase/frontmatter-invalid.md',
      );

      final MarkdownDocument showcaseDoc = engine.parse(
        showcaseSource,
        options: _showcaseOptions,
      );
      final MarkdownDocument tomlDoc = engine.parse(
        tomlSource,
        options: _showcaseOptions,
      );
      final MarkdownDocument invalidDoc = engine.parse(
        invalidSource,
        options: _showcaseOptions,
      );

      expect(showcaseDoc.toHtml(), isNotEmpty);
      expect(tomlDoc.toHtml(), isNotEmpty);
      expect(invalidDoc.toHtml(), isNotEmpty);

      final _ShowcaseCollector collector = _ShowcaseCollector()
        ..walkDocument(showcaseDoc)
        ..walkDocument(tomlDoc)
        ..walkDocument(invalidDoc);

      final List<String> missingBlocks =
          _expectedBlockTypes.difference(collector.blockTypes).toList()..sort();
      expect(
        missingBlocks,
        isEmpty,
        reason:
            'Missing MarkdownBlockNode subtypes: ${missingBlocks.join(', ')}',
      );
      final List<String> unexpectedBlocks =
          collector.blockTypes.difference(_expectedBlockTypes).toList()..sort();
      expect(
        unexpectedBlocks,
        isEmpty,
        reason:
            'Unexpected MarkdownBlockNode subtypes: '
            '${unexpectedBlocks.join(', ')}',
      );

      final List<String> missingInlines =
          _expectedInlineTypes.difference(collector.inlineTypes).toList()
            ..sort();
      expect(
        missingInlines,
        isEmpty,
        reason:
            'Missing MarkdownInlineNode subtypes: ${missingInlines.join(', ')}',
      );
      final List<String> unexpectedInlines =
          collector.inlineTypes.difference(_expectedInlineTypes).toList()
            ..sort();
      expect(
        unexpectedInlines,
        isEmpty,
        reason:
            'Unexpected MarkdownInlineNode subtypes: '
            '${unexpectedInlines.join(', ')}',
      );

      expect(
        collector.frontmatterFormats,
        containsAll(<String>['yaml', 'toml']),
        reason: 'Showcase must include both YAML and TOML frontmatter.',
      );
      expect(showcaseDoc.frontmatter?.format, 'yaml');
      expect(showcaseDoc.frontmatter?.entries, isNotEmpty);
      expect(tomlDoc.frontmatter?.format, 'toml');
      expect(tomlDoc.frontmatter?.entries, isNotEmpty);

      expect(invalidDoc.frontmatter?.format, 'yaml');
      expect(invalidDoc.frontmatter?.entries, isEmpty);
      final List<HeadingNode> invalidHeadings = invalidDoc.blocks
          .whereType<HeadingNode>()
          .toList();
      expect(
        invalidHeadings,
        isNotEmpty,
        reason:
            'Invalid YAML frontmatter document must still yield its heading.',
      );
      expect(invalidHeadings.first.text, 'Invalid YAML frontmatter');

      final List<AlertKind> missingAlerts =
          AlertKind.values.toSet().difference(collector.alertKinds).toList()
            ..sort((AlertKind a, AlertKind b) => a.index.compareTo(b.index));
      expect(
        missingAlerts,
        isEmpty,
        reason:
            'Missing AlertKind values: '
            '${missingAlerts.map((AlertKind k) => k.name).join(', ')}',
      );

      expect(
        collector.taskStates,
        equals(<bool>{false, true}),
        reason: 'Showcase must include both unchecked and checked task items.',
      );
    },
  );
}
