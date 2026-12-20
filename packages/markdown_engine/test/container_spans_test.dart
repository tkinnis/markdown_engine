import 'dart:math';
import 'dart:typed_data';

import 'package:markdown_engine/markdown_engine.dart';
import 'package:markdown_engine/src/ast.dart'
    show
        createFrozenHtmlBlockNode,
        htmlBlockLiteralMapOf,
        rawPreResolvedHtmlFragment,
        rebindFrozenHtmlBlock,
        resolveHtmlBlockFragmentTransient;
import 'package:markdown_engine/src/block_parser.dart'
    show
        RawBlock,
        RawBlockQuote,
        RawCodeBlock,
        RawDefinitionList,
        RawHtmlBlock,
        RawList,
        countHtmlLiteralMapBuilds,
        countTableCellStartArrays,
        parseBlocks,
        recordedTextSourceMap;
import 'package:markdown_engine/src/document.dart'
    show documentInlineTokenCount, hasDocumentHitBudget;
import 'package:markdown_engine/src/inline_parser.dart'
    show
        ReusableBlockInlineResolver,
        ReusableParagraphInlineResolver,
        countDecodedRunScratchAllocations,
        countGithubInlineRuleSteps,
        countInlineSpanAllocations,
        countMapFreeTableCells,
        countMappedSpans,
        countTablePipeCursorSteps;
import 'package:markdown_engine/src/rendered_text.dart'
    show buildRenderedText, renderedTextRulesOf;
import 'package:markdown_engine/src/streaming.dart'
    show debugResetStreamingCounters, debugStreamingFastTableAppends;
import 'package:markdown_engine/src/text_source_map.dart'
    show TextSourceMap, TextSourceMapBuilder, countMappedSpanSteps;
import 'package:test/test.dart';

/// The children of [node], or an empty list for a leaf.
List<MarkdownInlineNode> _inlineChildren(MarkdownInlineNode node) =>
    switch (node) {
      StrongNode(:final List<MarkdownInlineNode> children) ||
      EmphasisNode(:final List<MarkdownInlineNode> children) ||
      StrikethroughNode(:final List<MarkdownInlineNode> children) ||
      HighlightNode(:final List<MarkdownInlineNode> children) ||
      SubscriptNode(:final List<MarkdownInlineNode> children) ||
      SuperscriptNode(:final List<MarkdownInlineNode> children) ||
      LinkNode(:final List<MarkdownInlineNode> children) ||
      ImageNode(:final List<MarkdownInlineNode> children) ||
      KbdInlineNode(:final List<MarkdownInlineNode> children) ||
      AbbrInlineNode(:final List<MarkdownInlineNode> children) ||
      AnchorInlineNode(:final List<MarkdownInlineNode> children) => children,
      _ => const <MarkdownInlineNode>[],
    };

/// Describes [nodes] in pre-order, one entry per node: a `.` per nesting
/// level, the node's type, a colon and the slice of [source] its span covers.
List<String> _sourceSlices(List<MarkdownInlineNode> nodes, String source) {
  final List<String> out = <String>[];
  void walk(List<MarkdownInlineNode> level, int depth) {
    for (final MarkdownInlineNode node in level) {
      final SourceSpan span = node.span;
      out.add(
        '${'.' * depth}${node.runtimeType}:'
        '${source.substring(span.startOffset, span.endOffset)}',
      );
      walk(_inlineChildren(node), depth + 1);
    }
  }

  walk(nodes, 0);
  return out;
}

/// Every block of every definition of [doc], in pre-order and preceded by
/// `dd` per definition: a `.` per nesting level, the block's type, the slice
/// of [source] its span covers and its lines, then for a paragraph the
/// [_sourceSlices] of its inlines when [inlines] is true.
List<String> _definitionBlocks(
  MarkdownDocument doc,
  String source, {
  bool inlines = true,
}) {
  final List<String> out = <String>[];
  void walk(List<MarkdownBlockNode> blocks, int depth) {
    for (final MarkdownBlockNode block in blocks) {
      final SourceSpan s = block.span;
      final String slices = inlines && block is ParagraphNode
          ? ' ${_sourceSlices(block.children, source)}'
          : '';
      out.add(
        '${'.' * depth}${block.runtimeType}:'
        '${source.substring(s.startOffset, s.endOffset)} '
        'L${s.startLine}-${s.endLine}$slices',
      );
      switch (block) {
        case BlockQuoteNode(:final List<MarkdownBlockNode> children):
        case AlertNode(:final List<MarkdownBlockNode> children):
        case ListItemNode(:final List<MarkdownBlockNode> children):
          walk(children, depth + 1);
        case ListNode(:final List<ListItemNode> items):
          walk(items, depth + 1);
        default:
          break;
      }
    }
  }

  for (final MarkdownBlockNode block in doc.blocks) {
    if (block is DefinitionListNode) {
      for (final DefinitionGroup group in block.groups) {
        for (final List<MarkdownBlockNode> def in group.definitions) {
          out.add('dd');
          walk(def, 0);
        }
      }
    }
  }
  return out;
}

/// Every span in [nodes] and their descendants carries [startLine] and
/// [endLine].
void _expectLines(List<MarkdownInlineNode> nodes, int startLine, int endLine) {
  for (final MarkdownInlineNode node in nodes) {
    expect(node.span.startLine, startLine, reason: '$node');
    expect(node.span.endLine, endLine, reason: '$node');
    _expectLines(_inlineChildren(node), startLine, endLine);
  }
}

Set<SourceSpan> _collectDistinctInlineSpans(MarkdownDocument doc) {
  final Set<SourceSpan> spans = Set<SourceSpan>.identity();

  void walkInlines(List<MarkdownInlineNode> nodes) {
    for (final MarkdownInlineNode node in nodes) {
      spans.add(node.span);
      switch (node) {
        case StrongNode(:final List<MarkdownInlineNode> children):
        case EmphasisNode(:final List<MarkdownInlineNode> children):
        case StrikethroughNode(:final List<MarkdownInlineNode> children):
        case HighlightNode(:final List<MarkdownInlineNode> children):
        case SubscriptNode(:final List<MarkdownInlineNode> children):
        case SuperscriptNode(:final List<MarkdownInlineNode> children):
        case LinkNode(:final List<MarkdownInlineNode> children):
        case ImageNode(:final List<MarkdownInlineNode> children):
        case KbdInlineNode(:final List<MarkdownInlineNode> children):
        case AbbrInlineNode(:final List<MarkdownInlineNode> children):
        case AnchorInlineNode(:final List<MarkdownInlineNode> children):
          walkInlines(children);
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
      }
    }
  }

  void walkBlocks(List<MarkdownBlockNode> blocks) {
    for (final MarkdownBlockNode block in blocks) {
      switch (block) {
        case ParagraphNode(:final List<MarkdownInlineNode> children):
        case HeadingNode(:final List<MarkdownInlineNode> children):
          walkInlines(children);
        case BlockQuoteNode(:final List<MarkdownBlockNode> children):
        case AlertNode(:final List<MarkdownBlockNode> children):
        case ListItemNode(:final List<MarkdownBlockNode> children):
        case FootnoteDefinitionNode(:final List<MarkdownBlockNode> children):
        case AlignedBlockNode(:final List<MarkdownBlockNode> children):
          walkBlocks(children);
        case ListNode(:final List<ListItemNode> items):
          walkBlocks(items);
        case TableNode(
          :final List<TableCellNode> headers,
          :final List<List<TableCellNode>> rows,
        ):
          for (final TableCellNode cell in headers) {
            walkInlines(cell.children);
          }
          for (final List<TableCellNode> row in rows) {
            for (final TableCellNode cell in row) {
              walkInlines(cell.children);
            }
          }
        case DefinitionListNode(:final List<DefinitionGroup> groups):
          for (final DefinitionGroup group in groups) {
            walkInlines(group.term);
            for (final List<MarkdownBlockNode> def in group.definitions) {
              walkBlocks(def);
            }
          }
        case FootnoteSectionNode(
          :final List<FootnoteDefinitionNode> definitions,
        ):
          walkBlocks(definitions);
        case DetailsBlockNode(
          :final List<MarkdownInlineNode> summaryInlines,
          :final List<MarkdownBlockNode> children,
        ):
          walkInlines(summaryInlines);
          walkBlocks(children);
        case FigureBlockNode(
          :final List<MarkdownInlineNode> captionInlines,
          :final List<MarkdownBlockNode> children,
        ):
          walkInlines(captionInlines);
          walkBlocks(children);
        case HtmlBlockNode():
          if (doc.options.resolveHtml) {
            walkBlocks(block.resolvedBlocks);
          }
        case FrontmatterNode():
        case CodeBlockNode():
        case ThematicBreakNode():
        case MathBlockNode():
          break;
      }
    }
  }

  walkBlocks(doc.blocks);
  walkBlocks(doc.footnotes);
  return spans;
}

/// The inline lists of every block of [doc] that holds inlines, in document
/// order and at any depth: paragraphs, headings, table cells, definition
/// terms, details summaries and figure captions, inside quotes, alerts,
/// lists, footnote definitions, definition bodies, aligned, details and
/// figure blocks and resolved HTML blocks, then the definitions of
/// [MarkdownDocument.footnotes] that no footnote section of the blocks
/// holds.
List<List<MarkdownInlineNode>> _blockInlines(MarkdownDocument doc) {
  final List<List<MarkdownInlineNode>> out = <List<MarkdownInlineNode>>[];
  final Set<FootnoteDefinitionNode> seen =
      Set<FootnoteDefinitionNode>.identity();
  void walk(List<MarkdownBlockNode> level) {
    for (final MarkdownBlockNode block in level) {
      switch (block) {
        case ParagraphNode(:final List<MarkdownInlineNode> children):
        case HeadingNode(:final List<MarkdownInlineNode> children):
          out.add(children);
        case FootnoteDefinitionNode(:final List<MarkdownBlockNode> children):
          seen.add(block);
          walk(children);
        case BlockQuoteNode(:final List<MarkdownBlockNode> children):
        case AlertNode(:final List<MarkdownBlockNode> children):
        case ListItemNode(:final List<MarkdownBlockNode> children):
        case AlignedBlockNode(:final List<MarkdownBlockNode> children):
          walk(children);
        case ListNode(:final List<ListItemNode> items):
          walk(items);
        case FootnoteSectionNode(
          :final List<FootnoteDefinitionNode> definitions,
        ):
          walk(definitions);
        case TableNode(
          :final List<TableCellNode> headers,
          :final List<List<TableCellNode>> rows,
        ):
          for (final TableCellNode cell in headers) {
            out.add(cell.children);
          }
          for (final List<TableCellNode> row in rows) {
            for (final TableCellNode cell in row) {
              out.add(cell.children);
            }
          }
        case DefinitionListNode(:final List<DefinitionGroup> groups):
          for (final DefinitionGroup group in groups) {
            out.add(group.term);
            for (final List<MarkdownBlockNode> def in group.definitions) {
              walk(def);
            }
          }
        case DetailsBlockNode(
          :final List<MarkdownInlineNode> summaryInlines,
          :final List<MarkdownBlockNode> children,
        ):
          out.add(summaryInlines);
          walk(children);
        case FigureBlockNode(
          :final List<MarkdownInlineNode> captionInlines,
          :final List<MarkdownBlockNode> children,
        ):
          out.add(captionInlines);
          walk(children);
        case HtmlBlockNode():
          if (doc.options.resolveHtml) {
            walk(block.resolvedBlocks);
          }
        case FrontmatterNode():
        case CodeBlockNode():
        case ThematicBreakNode():
        case MathBlockNode():
          break;
      }
    }
  }

  walk(doc.blocks);
  walk(<MarkdownBlockNode>[
    for (final FootnoteDefinitionNode def in doc.footnotes)
      if (!seen.contains(def)) def,
  ]);
  return out;
}

/// [_sourceSlices] over every block of [doc] that holds inlines, in
/// document order.
List<String> _documentSlices(MarkdownDocument doc, String source) => <String>[
  for (final List<MarkdownInlineNode> nodes in _blockInlines(doc))
    ..._sourceSlices(nodes, source),
];

/// Every inline node of every block of [doc] that holds inlines, in
/// pre-order, described by its type and its span's offsets and lines.
List<String> _documentSpans(MarkdownDocument doc) {
  final List<String> out = <String>[];
  void walk(List<MarkdownInlineNode> nodes, int depth) {
    for (final MarkdownInlineNode node in nodes) {
      final SourceSpan s = node.span;
      out.add(
        '${'.' * depth}${node.runtimeType} ${s.startOffset}..${s.endOffset} '
        'L${s.startLine}-${s.endLine}',
      );
      walk(_inlineChildren(node), depth + 1);
    }
  }

  for (final List<MarkdownInlineNode> nodes in _blockInlines(doc)) {
    walk(nodes, 0);
  }
  return out;
}

/// The length of the delimiter run a delimited node's [slice] opens and
/// closes with, or null for a node this check does not treat as delimited.
int? _delimiterLength(MarkdownInlineNode node, String slice) => switch (node) {
  EmphasisNode() || SubscriptNode() || SuperscriptNode() => 1,
  StrongNode() || HighlightNode() => 2,
  StrikethroughNode() => slice.startsWith('~~') ? 2 : 1,
  _ => null,
};

/// Every node of [nodes] covers exactly its own construct in [source]: a
/// text node its text, where a table cell's escaped pipe spans its backslash
/// and pipe, a soft break `\n`, a hard break `\n` or a backslash
/// and `\n`, a code span its backticks around its code, a footnote reference
/// its brackets and label, and a delimited node the same delimiter run at
/// both ends with its children inside them; siblings do not overlap.
void _expectExactLeaves(
  List<MarkdownInlineNode> nodes,
  String source,
  String why,
) {
  int previousEnd = -1;
  for (final MarkdownInlineNode node in nodes) {
    final SourceSpan span = node.span;
    final String slice = source.substring(span.startOffset, span.endOffset);
    final String what = '$why: ${node.runtimeType} "$slice"';
    expect(span.startOffset, greaterThanOrEqualTo(previousEnd), reason: what);
    previousEnd = span.endOffset;
    switch (node) {
      case TextNode(:final String text):
        expect(slice.replaceAll(r'\|', '|'), text, reason: what);
      case SoftBreakNode():
        expect(slice, '\n', reason: what);
      case HardBreakNode():
        expect(slice, anyOf('\n', '\\\n'), reason: what);
      case CodeSpanNode(:final String code):
        expect(slice, startsWith('`'), reason: what);
        expect(slice, endsWith('`'), reason: what);
        expect(slice, contains(code), reason: what);
      case FootnoteRefNode():
        expect(slice, matches(RegExp(r'^\[\^[^\]]+\]$')), reason: what);
      default:
        final int delim = _delimiterLength(node, slice) ?? 0;
        if (delim > 0) {
          expect(slice.length, greaterThanOrEqualTo(2 * delim), reason: what);
          expect(
            slice.substring(slice.length - delim),
            slice.substring(0, delim),
            reason: what,
          );
        }
        final List<MarkdownInlineNode> children = _inlineChildren(node);
        for (final MarkdownInlineNode child in children) {
          expect(
            child.span.startOffset,
            greaterThanOrEqualTo(span.startOffset + delim),
            reason: what,
          );
          expect(
            child.span.endOffset,
            lessThanOrEqualTo(span.endOffset - delim),
            reason: what,
          );
        }
        _expectExactLeaves(children, source, why);
    }
  }
}

/// [cell] described as the slice of [source] its span covers and its
/// lines, then the lines of each of its inlines at any depth that are not
/// that one line.
String _cellAndInlineLines(TableCellNode cell, String source) {
  final SourceSpan span = cell.span;
  final StringBuffer out = StringBuffer(
    '${_sliceOf(source, span)} L${span.startLine}-${span.endLine}',
  );
  void walk(List<MarkdownInlineNode> nodes) {
    for (final MarkdownInlineNode node in nodes) {
      final SourceSpan s = node.span;
      if (s.startLine != span.startLine || s.endLine != span.startLine) {
        out.write(' ${node.runtimeType} L${s.startLine}-${s.endLine}');
      }
      walk(_inlineChildren(node));
    }
  }

  walk(cell.children);
  return out.toString();
}

/// What [_cellAndInlineLines] gives a cell spanning [slice] on [line] whose
/// inlines are all on that line.
String _cellLines(String slice, int line) => '$slice L$line-$line';

/// [_expectExactLeaves] over every block of [doc] that holds inlines.
void _expectDocumentExact(MarkdownDocument doc, String source, String why) {
  final List<List<MarkdownInlineNode>> lists = _blockInlines(doc);
  expect(lists, isNotEmpty, reason: why);
  for (final List<MarkdownInlineNode> nodes in lists) {
    _expectExactLeaves(nodes, source, why);
  }
}

/// The presets every container row is checked under.
const List<(String, MarkdownOptions)> _containerPresets =
    <(String, MarkdownOptions)>[
      ('default', MarkdownOptions()),
      ('gfm', MarkdownOptions.gfm()),
      ('github', MarkdownOptions.github()),
      ('githubComment', MarkdownOptions.githubComment()),
    ];

/// [source] cut into chunks of one to four code units, the lengths drawn
/// from [rng].
List<String> _randomChunks(String source, Random rng) {
  final List<String> chunks = <String>[];
  int pos = 0;
  while (pos < source.length) {
    final int end = min(source.length, pos + 1 + rng.nextInt(4));
    chunks.add(source.substring(pos, end));
    pos = end;
  }
  return chunks;
}

/// [source] cut into chunks of one code unit each.
List<String> _characterChunks(String source) => <String>[
  for (int i = 0; i < source.length; i++) source[i],
];

/// The source [span] covers in [source].
String _sliceOf(String source, SourceSpan span) =>
    source.substring(span.startOffset, span.endOffset);

/// Describes [blocks] in pre-order, one entry per block: a `.` per nesting
/// level, the block's type, a colon and the slice of [source] its span covers,
/// then for a paragraph the [_sourceSlices] of its inlines.
List<String> _resolvedSlices(List<MarkdownBlockNode> blocks, String source) {
  final List<String> out = <String>[];
  void walk(List<MarkdownBlockNode> level, int depth) {
    for (final MarkdownBlockNode block in level) {
      final String inlines = block is ParagraphNode
          ? ' ${_sourceSlices(block.children, source)}'
          : '';
      out.add(
        '${'.' * depth}${block.runtimeType}:'
        '${_sliceOf(source, block.span)}$inlines',
      );
      if (block is AlignedBlockNode) {
        walk(block.children, depth + 1);
      }
    }
  }

  walk(blocks, 0);
  return out;
}

/// The first [HtmlBlockNode] in [blocks], searching quotes and list items in
/// document order.
HtmlBlockNode? _firstHtmlBlock(List<MarkdownBlockNode> blocks) {
  for (final MarkdownBlockNode block in blocks) {
    final HtmlBlockNode? found = switch (block) {
      HtmlBlockNode() => block,
      BlockQuoteNode(:final List<MarkdownBlockNode> children) =>
        _firstHtmlBlock(children),
      ListNode(:final List<ListItemNode> items) => _firstHtmlBlock(
        <MarkdownBlockNode>[
          for (final ListItemNode item in items) ...item.children,
        ],
      ),
      _ => null,
    };
    if (found != null) {
      return found;
    }
  }
  return null;
}

/// The first [ParagraphNode] among [blocks], searching aligned blocks.
ParagraphNode? _firstParagraph(List<MarkdownBlockNode> blocks) {
  for (final MarkdownBlockNode block in blocks) {
    final ParagraphNode? found = switch (block) {
      ParagraphNode() => block,
      AlignedBlockNode(:final List<MarkdownBlockNode> children) =>
        _firstParagraph(children),
      _ => null,
    };
    if (found != null) {
      return found;
    }
  }
  return null;
}

/// The first [ImageNode] among the inlines of [blocks], converted from an
/// HTML block, paired with the block whose inlines hold it.
(ImageNode, MarkdownBlockNode)? _imageAndHolder(
  List<MarkdownBlockNode> blocks,
) {
  for (final MarkdownBlockNode block in blocks) {
    switch (block) {
      case ParagraphNode(:final List<MarkdownInlineNode> children):
        for (final MarkdownInlineNode node in children) {
          if (node is ImageNode) {
            return (node, block);
          }
        }
      case AlignedBlockNode(:final List<MarkdownBlockNode> children):
        final (ImageNode, MarkdownBlockNode)? found = _imageAndHolder(children);
        if (found != null) {
          return found;
        }
      default:
        break;
    }
  }
  return null;
}

/// Every block of [blocks] and of the blocks they hold, in document order:
/// the children of quotes, alerts, list items, details, figures, aligned
/// blocks and definitions.
List<MarkdownBlockNode> _allBlocks(List<MarkdownBlockNode> blocks) {
  final List<MarkdownBlockNode> out = <MarkdownBlockNode>[];
  void walk(List<MarkdownBlockNode> level) {
    for (final MarkdownBlockNode block in level) {
      out.add(block);
      switch (block) {
        case BlockQuoteNode(:final List<MarkdownBlockNode> children):
        case AlertNode(:final List<MarkdownBlockNode> children):
        case ListItemNode(:final List<MarkdownBlockNode> children):
        case DetailsBlockNode(:final List<MarkdownBlockNode> children):
        case FigureBlockNode(:final List<MarkdownBlockNode> children):
        case AlignedBlockNode(:final List<MarkdownBlockNode> children):
          walk(children);
        case ListNode(:final List<ListItemNode> items):
          walk(items);
        case DefinitionListNode(:final List<DefinitionGroup> groups):
          for (final DefinitionGroup group in groups) {
            for (final List<MarkdownBlockNode> definition
                in group.definitions) {
              walk(definition);
            }
          }
        default:
          break;
      }
    }
  }

  walk(blocks);
  return out;
}

/// The literal map of [block] reproduces its literal: for each literal
/// position, the source unit its start maps to is that literal unit, a
/// space left of a partly consumed tab maps to that tab, and a line end the
/// literal adds after its last unit maps to the end of [block]'s source.
void _expectLiteralMapReproduces(
  HtmlBlockNode block,
  String source,
  String why,
) {
  final String literal = block.literal;
  final TextSourceMap map = TextSourceMap(
    block.span.startOffset,
    htmlBlockLiteralMapOf(block),
  );
  for (int p = 0; p < literal.length; p++) {
    final int start = map.sourceStartOf(p);
    final String at =
        '$why: literal "${literal.replaceAll('\n', r'\n')}" at $p';
    if (start < source.length && source[start] == literal[p]) {
      continue;
    }
    if (literal[p] == ' ' && start < source.length && source[start] == '\t') {
      continue;
    }
    // A line end the literal adds where its source has none.
    expect(p, literal.length - 1, reason: at);
    expect(literal[p], '\n', reason: at);
    expect(start, block.span.endOffset, reason: at);
  }
}

void main() {
  group('scanner on text positions', () {
    test('delimiter items allocate no span and scanner allocations stay within '
        'published inline spans', () {
      const MarkdownEngine engine = MarkdownEngine();
      final (MarkdownDocument doc, int allocated) = countInlineSpanAllocations(
        () => engine.parse(
          '**a** _b_ ~~c~~',
          options: const MarkdownOptions.gfm(),
        ),
      );
      final int publishedDistinct = _collectDistinctInlineSpans(doc).length;
      // Traced count for '**a** _b_ ~~c~~' under MarkdownOptions.gfm():
      // 5 plain-text scans ('a', ' ', 'b', ' ', 'c') + 3 emphasis/strike
      // wraps ('**a**', '_b_', '~~c~~') = 8 scanner allocations, matching
      // the 8 distinct published inline SourceSpan instances. The 6
      // delimiter items allocate 0 spans (with delimiter-item span
      // allocation kept, allocated rises by 6 to 14).
      expect(publishedDistinct, 8);
      expect(allocated, lessThanOrEqualTo(publishedDistinct));
      expect(allocated, 8);
    });

    test('coalesced text and leftover delimiters count union spans', () {
      const MarkdownEngine engine = MarkdownEngine();
      final (MarkdownDocument doc, int allocated) = countInlineSpanAllocations(
        () => engine.parse('a * b * c'),
      );
      // Traced count for 'a * b * c' under const MarkdownOptions():
      // - 3 plain-text scans: 'a ' (0..2), ' b ' (3..6), ' c' (7..9) -> 3
      // - 2 delimiter scans: '*' (2..3) and '*' (6..7) -> 0
      // - _collectActiveSliceCoalesced over the 5 active items:
      //   1. 'a ' seeds pending (0..2) -> 0
      //   2. first leftover '*' allocates _span(2, 3) (+1) and merges via
      //      the `pending != null` union branch into 0..3 (+1) -> 2
      //   3. ' b ' merges via the `buf != null` union branch into 0..6 -> 1
      //   4. second leftover '*' allocates _span(6, 7) (+1) and merges via
      //      the `buf != null` union branch into 0..7 (+1) -> 2
      //   5. ' c' merges via the `buf != null` union branch into 0..9 -> 1
      // Total = 3 + 2 + 1 + 2 + 1 = 9 scanner allocations.
      // Mutation: deleting _countInlineSpanAllocation() in `pending != null`
      // drops allocated to 8; deleting it in `buf != null` drops it to 6.
      expect(allocated, 9);
      expect(_collectDistinctInlineSpans(doc), hasLength(1));
      final ParagraphNode para = doc.blocks.single as ParagraphNode;
      final TextNode only = para.children.single as TextNode;
      expect(only.text, 'a * b * c');
      expect(only.span.startOffset, 0);
      expect(only.span.endOffset, 9);
    });
  });

  group('whitespace cache', () {
    const MarkdownEngine engine = MarkdownEngine();
    const MarkdownOptions tight = MarkdownOptions(
      scriptRule: MarkdownScriptRule.tight,
    );
    const MarkdownOptions tightNoStrike = MarkdownOptions(
      scriptRule: MarkdownScriptRule.tight,
      gfmStrikethrough: false,
    );

    int countSteps(String source, MarkdownOptions options) {
      final (MarkdownDocument _, int steps) = countGithubInlineRuleSteps(
        () => engine.parse(source, options: options),
      );
      return steps;
    }

    String renderHtml(String source, MarkdownOptions options) =>
        engine.parse(source, options: options).toHtml().trim();

    // Mutation: skip the whitespace-free subscript lookup at the top of
    // `_nodeHasDecodedWhitespace`; every enclosing level rescans the text
    // inside the nested emphasis.
    test('nested emphasis and nested links stay linear', () {
      final String nestedEm = '(~a(*a' * 60 + 'x' * 10000 + 'a*)a~)' * 60;
      expect(
        countSteps(nestedEm, tight),
        inInclusiveRange(1, 3 * nestedEm.length),
      );
      expect(
        renderHtml('(~a(*a(~a(*axa*)a~)a*)a~)', tight),
        '<p>(<sub>a(<em>a(<sub>a(<em>axa</em>)a</sub>)a</em>)a</sub>)</p>',
      );

      final String nestedLink = '~[~' + 'x' * 10000 + '~](u)~';
      expect(
        countSteps(nestedLink, tight),
        inInclusiveRange(1, 3 * nestedLink.length),
      );
      expect(
        renderHtml('~[~x~](u)~', tight),
        '<p><sub><a href="u"><sub>x</sub></a></sub></p>',
      );

      final String linkLevels =
          '[~a' * 60 + '*a' * 64 + 'x' * 10000 + 'a*' * 64 + 'a~](u)' * 60;
      expect(
        countSteps(linkLevels, tightNoStrike),
        inInclusiveRange(1, 3 * linkLevels.length),
      );
      expect(
        renderHtml('[~a[~a*a*axa*a*a~](u)a~](u)', tightNoStrike),
        '<p>[<sub>a<a href="u"><sub>a<em>a</em>axa<em>a</em>a</sub></a>'
        'a</sub>](u)</p>',
      );
    });

    // Mutation: omit adding a tight subscript to the whitespace-free set
    // when it forms; the outer check rescans the coalesced text inside it.
    test('coalesced text inside a nested tight subscript scans once', () {
      final String coalesced = r'~[~\*' + 'x' * 10000 + '~](u)~';
      expect(
        countSteps(coalesced, tight),
        inInclusiveRange(1, coalesced.length + 50),
      );
      expect(
        renderHtml(r'~[~\*x~](u)~', tight),
        '<p><sub><a href="u"><sub>*x</sub></a></sub></p>',
      );
    });
  });

  group('span guard', () {
    const MarkdownEngine engine = MarkdownEngine();

    void expectSpan(
      MarkdownInlineNode node,
      Type type,
      int startOffset,
      int endOffset,
      int startLine,
      int endLine,
    ) {
      expect(node.runtimeType, type);
      expect(node.span.startOffset, startOffset);
      expect(node.span.endOffset, endOffset);
      expect(node.span.startLine, startLine);
      expect(node.span.endLine, endLine);
    }

    List<MarkdownInlineNode> paragraphInlines(
      String source, {
      MarkdownOptions? options,
      int blockIndex = 0,
    }) {
      final MarkdownDocument doc = engine.parse(source, options: options);
      final ParagraphNode para = doc.blocks[blockIndex] as ParagraphNode;
      return para.children;
    }

    test('partly used and nested delimiter runs span their used and '
        'unused delimiters apart', () {
      final List<MarkdownInlineNode> leftExtra = paragraphInlines('foo **a*');
      expect(leftExtra, hasLength(2));
      expectSpan(leftExtra[0], TextNode, 0, 5, 1, 1);
      expectSpan(leftExtra[1], EmphasisNode, 5, 8, 1, 1);
      final List<MarkdownInlineNode> leftKids =
          (leftExtra[1] as EmphasisNode).children;
      expect(leftKids, hasLength(1));
      expectSpan(leftKids[0], TextNode, 6, 7, 1, 1);

      final List<MarkdownInlineNode> rightExtra = paragraphInlines('*a** bar');
      expect(rightExtra, hasLength(2));
      expectSpan(rightExtra[0], EmphasisNode, 0, 3, 1, 1);
      final List<MarkdownInlineNode> rightKids =
          (rightExtra[0] as EmphasisNode).children;
      expect(rightKids, hasLength(1));
      expectSpan(rightKids[0], TextNode, 1, 2, 1, 1);
      expectSpan(rightExtra[1], TextNode, 3, 8, 1, 1);

      final List<MarkdownInlineNode> triple = paragraphInlines('***a* b**');
      expect(triple, hasLength(1));
      expectSpan(triple[0], StrongNode, 0, 9, 1, 1);
      final List<MarkdownInlineNode> strongKids =
          (triple[0] as StrongNode).children;
      expect(strongKids, hasLength(2));
      expectSpan(strongKids[0], EmphasisNode, 2, 5, 1, 1);
      final List<MarkdownInlineNode> innerKids =
          (strongKids[0] as EmphasisNode).children;
      expect(innerKids, hasLength(1));
      expectSpan(innerKids[0], TextNode, 3, 4, 1, 1);
      expectSpan(strongKids[1], TextNode, 5, 7, 1, 1);
    });

    test('trimmed text before a hard break ends at its last kept unit', () {
      final List<MarkdownInlineNode> nodes = paragraphInlines('a  \nb');
      expect(nodes, hasLength(3));
      expectSpan(nodes[0], TextNode, 0, 1, 1, 2);
      expectSpan(nodes[1], HardBreakNode, 3, 4, 1, 2);
      expectSpan(nodes[2], TextNode, 4, 5, 1, 2);
    });

    test('x^2^ y and H~2~O under GitHub presets and tight subscript', () {
      for (final MarkdownOptions preset in <MarkdownOptions>[
        const MarkdownOptions.github(),
        const MarkdownOptions.githubComment(),
      ]) {
        final List<MarkdownInlineNode> caret = paragraphInlines(
          'x^2^ y',
          options: preset,
        );
        expect(caret, hasLength(1));
        expectSpan(caret[0], TextNode, 0, 6, 1, 1);

        final List<MarkdownInlineNode> tilde = paragraphInlines(
          'H~2~O',
          options: preset,
        );
        expect(tilde, hasLength(3));
        expectSpan(tilde[0], TextNode, 0, 1, 1, 1);
        expectSpan(tilde[1], StrikethroughNode, 1, 4, 1, 1);
        final List<MarkdownInlineNode> strikeKids =
            (tilde[1] as StrikethroughNode).children;
        expect(strikeKids, hasLength(1));
        expectSpan(strikeKids[0], TextNode, 2, 3, 1, 1);
        expectSpan(tilde[2], TextNode, 4, 5, 1, 1);
      }

      final List<MarkdownInlineNode> sup = paragraphInlines('x^2^ y');
      expect(sup, hasLength(3));
      expectSpan(sup[0], TextNode, 0, 1, 1, 1);
      expectSpan(sup[1], SuperscriptNode, 1, 4, 1, 1);
      expectSpan(
        (sup[1] as SuperscriptNode).children.single,
        TextNode,
        2,
        3,
        1,
        1,
      );
      expectSpan(sup[2], TextNode, 4, 6, 1, 1);

      const MarkdownOptions tightOpts = MarkdownOptions(
        scriptRule: MarkdownScriptRule.tight,
      );
      final List<MarkdownInlineNode> tight = paragraphInlines(
        'p\n\nH~2~O ~a b~ ~*c*~',
        options: tightOpts,
        blockIndex: 1,
      );
      expect(tight, hasLength(6));
      expectSpan(tight[0], TextNode, 3, 4, 3, 3);
      expectSpan(tight[1], SubscriptNode, 4, 7, 3, 3);
      expectSpan(
        (tight[1] as SubscriptNode).children.single,
        TextNode,
        5,
        6,
        3,
        3,
      );
      expectSpan(tight[2], TextNode, 7, 9, 3, 3);
      expectSpan(tight[3], StrikethroughNode, 9, 14, 3, 3);
      expectSpan(
        (tight[3] as StrikethroughNode).children.single,
        TextNode,
        10,
        13,
        3,
        3,
      );
      expectSpan(tight[4], TextNode, 14, 15, 3, 3);
      expectSpan(tight[5], SubscriptNode, 15, 20, 3, 3);
      final EmphasisNode nestedEm =
          (tight[5] as SubscriptNode).children.single as EmphasisNode;
      expectSpan(nestedEm, EmphasisNode, 16, 19, 3, 3);
      expectSpan(nestedEm.children.single, TextNode, 17, 18, 3, 3);
    });

    test('GitHub dollar, backtick and paren math passes', () {
      final List<MarkdownInlineNode> ghMath = paragraphInlines(
        r'$a$ b $$c$$',
        options: const MarkdownOptions.github(),
      );
      expect(ghMath, hasLength(3));
      expectSpan(ghMath[0], MathInlineNode, 0, 3, 1, 1);
      expectSpan(ghMath[1], TextNode, 3, 6, 1, 1);
      expectSpan(ghMath[2], MathInlineNode, 6, 11, 1, 1);

      final List<MarkdownInlineNode> ghOffset = paragraphInlines(
        'p\n\nx \$`k`\$ \$m\$\$',
        options: const MarkdownOptions.github(),
        blockIndex: 1,
      );
      expect(ghOffset, hasLength(5));
      expectSpan(ghOffset[0], TextNode, 3, 5, 3, 3);
      expectSpan(ghOffset[1], MathInlineNode, 5, 10, 3, 3);
      expectSpan(ghOffset[2], TextNode, 10, 11, 3, 3);
      expectSpan(ghOffset[3], MathInlineNode, 11, 14, 3, 3);
      expectSpan(ghOffset[4], TextNode, 14, 15, 3, 3);

      final List<MarkdownInlineNode> parenEngine = paragraphInlines(r'\(x\)');
      expect(parenEngine, hasLength(1));
      expectSpan(parenEngine[0], MathInlineNode, 0, 5, 1, 1);

      final List<MarkdownInlineNode> parenBoth = paragraphInlines(
        'p\n\n\\(x\\)',
        options: const MarkdownOptions(mathSyntax: MarkdownMathSyntax.both),
        blockIndex: 1,
      );
      expect(parenBoth, hasLength(1));
      expectSpan(parenBoth[0], MathInlineNode, 3, 8, 3, 3);
    });

    test('links and raw inline HTML with emphasis', () {
      final List<MarkdownInlineNode> link = paragraphInlines('[t](u) *e*');
      expect(link, hasLength(3));
      expectSpan(link[0], LinkNode, 0, 6, 1, 1);
      expectSpan((link[0] as LinkNode).children.single, TextNode, 1, 2, 1, 1);
      expectSpan(link[1], TextNode, 6, 7, 1, 1);
      expectSpan(link[2], EmphasisNode, 7, 10, 1, 1);
      expectSpan(
        (link[2] as EmphasisNode).children.single,
        TextNode,
        8,
        9,
        1,
        1,
      );

      final List<MarkdownInlineNode> html = paragraphInlines('<b>x</b> *y*');
      expect(html, hasLength(5));
      expectSpan(html[0], RawHtmlInlineNode, 0, 3, 1, 1);
      expectSpan(html[1], TextNode, 3, 4, 1, 1);
      expectSpan(html[2], RawHtmlInlineNode, 4, 8, 1, 1);
      expectSpan(html[3], TextNode, 8, 9, 1, 1);
      expectSpan(html[4], EmphasisNode, 9, 12, 1, 1);
      expectSpan(
        (html[4] as EmphasisNode).children.single,
        TextNode,
        10,
        11,
        1,
        1,
      );
    });

    // Mutation: the bracket item's text start read as 0.
    test('images with emphasis and non-zero bracket offsets', () {
      final List<MarkdownInlineNode> img = paragraphInlines('![a](u) *e*');
      expect(img, hasLength(3));
      expectSpan(img[0], ImageNode, 0, 7, 1, 1);
      expectSpan((img[0] as ImageNode).children.single, TextNode, 2, 3, 1, 1);
      expectSpan(img[1], TextNode, 7, 8, 1, 1);
      expectSpan(img[2], EmphasisNode, 8, 11, 1, 1);
      expectSpan(
        (img[2] as EmphasisNode).children.single,
        TextNode,
        9,
        10,
        1,
        1,
      );

      final List<MarkdownInlineNode> shifted = paragraphInlines(
        'p\n\nx ![a](u) ![r] *e*\n\n[r]: u',
        blockIndex: 1,
      );
      expect(shifted, hasLength(6));
      expectSpan(shifted[0], TextNode, 3, 5, 3, 3);
      expectSpan(shifted[1], ImageNode, 5, 12, 3, 3);
      expectSpan(
        (shifted[1] as ImageNode).children.single,
        TextNode,
        7,
        8,
        3,
        3,
      );
      expectSpan(shifted[2], TextNode, 12, 13, 3, 3);
      expectSpan(shifted[3], ImageNode, 13, 17, 3, 3);
      expectSpan(
        (shifted[3] as ImageNode).children.single,
        TextNode,
        15,
        16,
        3,
        3,
      );
      expectSpan(shifted[4], TextNode, 17, 18, 3, 3);
      expectSpan(shifted[5], EmphasisNode, 18, 21, 3, 3);
      expectSpan(
        (shifted[5] as EmphasisNode).children.single,
        TextNode,
        19,
        20,
        3,
        3,
      );
    });
  });

  group('emphasis edges', () {
    const MarkdownEngine engine = MarkdownEngine();
    const List<(String, MarkdownOptions)> presets = <(String, MarkdownOptions)>[
      ('gfm', MarkdownOptions.gfm()),
      ('default', MarkdownOptions()),
    ];

    List<MarkdownInlineNode> inlinesOf(
      String source,
      MarkdownOptions options,
    ) => (engine.parse(source, options: options).blocks.single as ParagraphNode)
        .children;

    for (final (String name, MarkdownOptions options) in presets) {
      test('$name: a match uses delimiters from the inner edge of each run '
          '(mutation: the emphasis spans its runs\' outer edges, so the '
          'leftover and the emphasis overlap)', () {
        const String leftExtra = 'foo **a*';
        final List<MarkdownInlineNode> left = inlinesOf(leftExtra, options);
        expect(_sourceSlices(left, leftExtra), <String>[
          'TextNode:foo *',
          'EmphasisNode:*a*',
          '.TextNode:a',
        ]);
        // The leftover `*` is the run's first byte [4, 5), coalesced with
        // the text before it; the emphasis is the last three bytes.
        expect(left[0].span.endOffset, 5);
        expect(left[1].span.startOffset, 5);
        expect(left[1].span.endOffset, 8);

        const String rightExtra = '*a** bar';
        final List<MarkdownInlineNode> right = inlinesOf(rightExtra, options);
        expect(_sourceSlices(right, rightExtra), <String>[
          'EmphasisNode:*a*',
          '.TextNode:a',
          'TextNode:* bar',
        ]);
        expect(right[0].span.endOffset, right[1].span.startOffset);

        const String triple = '***a* b**';
        final List<MarkdownInlineNode> nested = inlinesOf(triple, options);
        expect(_sourceSlices(nested, triple), <String>[
          'StrongNode:***a* b**',
          '.EmphasisNode:*a*',
          '..TextNode:a',
          '.TextNode: b',
        ]);
        _expectLines(left + right + nested, 1, 1);
      });
    }
  });

  group('trimmed text', () {
    const MarkdownEngine engine = MarkdownEngine();

    // Mutation: the trimmed text node keeps the untrimmed item's span.
    test('text before a line end ends at its last kept unit (mutation: the '
        'trimmed node keeps the untrimmed span)', () {
      const String soft = 'a \nb';
      final List<MarkdownInlineNode> softNodes =
          (engine.parse(soft).blocks.single as ParagraphNode).children;
      expect(_sourceSlices(softNodes, soft), <String>[
        'TextNode:a',
        'SoftBreakNode:\n',
        'TextNode:b',
      ]);

      const String hard = 'a  \nb';
      final List<MarkdownInlineNode> hardNodes =
          (engine.parse(hard).blocks.single as ParagraphNode).children;
      expect(_sourceSlices(hardNodes, hard), <String>[
        'TextNode:a',
        'HardBreakNode:\n',
        'TextNode:b',
      ]);
      _expectLines(softNodes + hardNodes, 1, 2);
    });
  });

  group('mapped span lookups', () {
    final ReusableParagraphInlineResolver resolver =
        ReusableParagraphInlineResolver(const MarkdownOptions.gfm());

    test('every leaf of a scanned text slices its own construct through the '
        'map (mutation: _span adds positions to the block start)', () {
      const String source = '> a *b*\n> c `d`';
      const String text = 'a *b*\nc `d`';
      final TextSourceMap map =
          (TextSourceMapBuilder()
                ..copy(2, 6)
                ..copy(10, 5))
              .build(relativeTo: 0);
      expect(map.segs, isNotNull);
      final List<MarkdownInlineNode> nodes = resolver.parse(
        text,
        const SourceSpan(
          startOffset: 0,
          endOffset: 15,
          startLine: 1,
          endLine: 2,
        ),
        sourceMap: map,
        normalizedSource: source,
      );
      expect(_sourceSlices(nodes, source), <String>[
        'TextNode:a ',
        'EmphasisNode:*b*',
        '.TextNode:b',
        'SoftBreakNode:\n',
        'TextNode:c ',
        'CodeSpanNode:`d`',
      ]);
      _expectLines(nodes, 1, 2);
    });

    test('the backtick fast paths map every node (mutation: the backtick '
        'fast path keeps blockSpan.startOffset + position)', () {
      const SourceSpan blockSpan = SourceSpan(
        startOffset: 0,
        endOffset: 9,
        startLine: 1,
        endLine: 1,
      );
      TextSourceMap quoted(int length) =>
          (TextSourceMapBuilder()..copy(2, length)).build(
            relativeTo: 0,
            identityBase: 0,
          );

      const String single = '> c `d` e';
      final TextSourceMap singleMap = quoted(7);
      expect(singleMap.segs, isNotNull);
      final List<MarkdownInlineNode> singleNodes = resolver.parse(
        single.substring(2),
        blockSpan,
        sourceMap: singleMap,
      );
      expect(_sourceSlices(singleNodes, single), <String>[
        'TextNode:c ',
        'CodeSpanNode:`d`',
        'TextNode: e',
      ]);

      const String multi = '> c `d` `f` g';
      final List<MarkdownInlineNode> multiNodes = resolver.parse(
        multi.substring(2),
        const SourceSpan(
          startOffset: 0,
          endOffset: 13,
          startLine: 1,
          endLine: 1,
        ),
        sourceMap: quoted(11),
      );
      expect(_sourceSlices(multiNodes, multi), <String>[
        'TextNode:c ',
        'CodeSpanNode:`d`',
        'TextNode: ',
        'CodeSpanNode:`f`',
        'TextNode: g',
      ]);
      _expectLines(singleNodes + multiNodes, 1, 1);
    });

    test('a lone text with a segment table spans from its first segment to '
        'the segment holding its last unit, also when the table runs past '
        'it (mutations: the start maps from the block start; the end maps '
        'through the last segment with no lookup)', () {
      const SourceSpan blockSpan = SourceSpan(
        startOffset: 0,
        endOffset: 14,
        startLine: 1,
        endLine: 1,
      );
      final TextSourceMap twoRuns =
          (TextSourceMapBuilder()
                ..copy(2, 2)
                ..copy(10, 2))
              .build(relativeTo: 0);
      expect(twoRuns.segs, isNotNull);
      final List<MarkdownInlineNode> whole = resolver.parse(
        'abcd',
        blockSpan,
        sourceMap: twoRuns,
      );
      expect(whole.single, isA<TextNode>());
      expect(whole.single.span.startOffset, 2);
      expect(whole.single.span.endOffset, 12);
      final List<MarkdownInlineNode> prefix = resolver.parse(
        'ab',
        blockSpan,
        sourceMap: twoRuns,
      );
      expect(prefix.single, isA<TextNode>());
      expect(prefix.single.span.startOffset, 2);
      expect(prefix.single.span.endOffset, 4);
      _expectLines(whole + prefix, 1, 1);
    });

    test('a whole-input code span maps through the map (mutation: the '
        'whole-input code span keeps blockSpan)', () {
      // The second paragraph of a quote: `> `x`` on its third line.
      const String source = '> a\n>\n> `x`';
      const SourceSpan blockSpan = SourceSpan(
        startOffset: 6,
        endOffset: 11,
        startLine: 3,
        endLine: 3,
      );
      final TextSourceMap map = (TextSourceMapBuilder()..copy(8, 3)).build(
        relativeTo: 6,
        identityBase: 6,
      );
      expect(map.segs, isNotNull);
      final List<MarkdownInlineNode> nodes = resolver.parse(
        '`x`',
        blockSpan,
        sourceMap: map,
      );
      expect(_sourceSlices(nodes, source), <String>['CodeSpanNode:`x`']);
      expect(nodes.single.span.startOffset, 8);
      expect(nodes.single.span.endOffset, 11);
      _expectLines(nodes, 3, 3);
    });

    test('an empty range at a segment boundary maps both ends to the start '
        'of the later segment (mutation: the empty range maps its end by '
        'sourceEndOf)', () {
      // The text `<kbd></kbd>` read from `<kbd>XY</kbd>` in two copy
      // pieces that meet between the tags.
      const String source = '<kbd>XY</kbd>';
      final TextSourceMap map =
          (TextSourceMapBuilder()
                ..copy(0, 5)
                ..copy(7, 6))
              .build(relativeTo: 0);
      expect(map.segs, isNotNull);
      final List<MarkdownInlineNode> nodes =
          ReusableParagraphInlineResolver(const MarkdownOptions()).parse(
            '<kbd></kbd>',
            const SourceSpan(
              startOffset: 0,
              endOffset: 13,
              startLine: 1,
              endLine: 1,
            ),
            sourceMap: map,
          );
      final KbdInlineNode kbd = nodes.single as KbdInlineNode;
      final SourceSpan inner = kbd.children.single.span;
      expect(inner.startOffset, 7);
      expect(inner.endOffset, 7);
      expect(_sourceSlices(nodes, source), <String>[
        'KbdInlineNode:<kbd>XY</kbd>',
        '.TextNode:',
      ]);
    });

    test('an empty range at the end of the segment the span before it maps '
        'in maps to the start of the later segment (mutation: a range that '
        "starts at the end of the cursor's segment maps by its shift)", () {
      // The text `a <kbd></kbd>` read from `a <kbd>XY</kbd>` in two copy
      // pieces that meet between the tags: the text before the tag maps
      // in the first piece, and the empty range between the tags follows.
      const String source = 'a <kbd>XY</kbd>';
      final TextSourceMap map =
          (TextSourceMapBuilder()
                ..copy(0, 7)
                ..copy(9, 6))
              .build(relativeTo: 0);
      expect(map.segs, isNotNull);
      final List<MarkdownInlineNode> nodes =
          ReusableParagraphInlineResolver(const MarkdownOptions()).parse(
            'a <kbd></kbd>',
            const SourceSpan(
              startOffset: 0,
              endOffset: 15,
              startLine: 1,
              endLine: 1,
            ),
            sourceMap: map,
          );
      expect(_sourceSlices(nodes, source), <String>[
        'TextNode:a ',
        'KbdInlineNode:<kbd>XY</kbd>',
        '.TextNode:',
      ]);
      final SourceSpan inner =
          (nodes.last as KbdInlineNode).children.single.span;
      expect(inner.startOffset, 9);
      expect(inner.endOffset, 9);
    });

    test('a top-level document takes no mapped lookup (mutation: the '
        'identity case binds a table and takes the mapped path)', () {
      const MarkdownEngine engine = MarkdownEngine();
      final String source = List<String>.generate(
        200,
        (int i) => 'para $i *e* `c` [l](u)\nline **two** www.x.com',
      ).join('\n\n');
      final (
        (MarkdownDocument doc, int mapped),
        int steps,
      ) = countMappedSpanSteps(
        () => countMappedSpans(
          () => engine.parse(source, options: const MarkdownOptions.gfm()),
        ),
      );
      expect(doc.blocks, hasLength(200));
      expect(mapped, 0);
      expect(steps, 0);
    });
  });

  group('paragraphs and headings in containers', () {
    const MarkdownEngine engine = MarkdownEngine();
    const List<String> emB = <String>['EmphasisNode:*b*', '.TextNode:b'];
    final Map<String, List<String>> rows = <String, List<String>>{
      '> a *b*': <String>['TextNode:a ', ...emB],
      '- a *b*\n  c *d*': <String>[
        'TextNode:a ',
        ...emB,
        'SoftBreakNode:\n',
        'TextNode:c ',
        'EmphasisNode:*d*',
        '.TextNode:d',
      ],
      '> a\n*b* lazy': <String>[
        'TextNode:a',
        'SoftBreakNode:\n',
        ...emB,
        'TextNode: lazy',
      ],
      '>\tx *y*': <String>['TextNode:x ', 'EmphasisNode:*y*', '.TextNode:y'],
      '- > # h *i*': <String>['TextNode:h ', 'EmphasisNode:*i*', '.TextNode:i'],
      'x[^1]\n\n[^1]: a *b*\n    c *d*': <String>[
        'TextNode:x',
        'FootnoteRefNode:[^1]',
        'TextNode:a ',
        ...emB,
        'SoftBreakNode:\n',
        'TextNode:c ',
        'EmphasisNode:*d*',
        '.TextNode:d',
      ],
      '> foo **a*': <String>[
        'TextNode:foo *',
        'EmphasisNode:*a*',
        '.TextNode:a',
      ],
      '> *a** bar': <String>[
        'EmphasisNode:*a*',
        '.TextNode:a',
        'TextNode:* bar',
      ],
      '> ***a* b**': <String>[
        'StrongNode:***a* b**',
        '.EmphasisNode:*a*',
        '..TextNode:a',
        '.TextNode: b',
      ],
      // The blank line ends the HTML block, so the quote is a block of its
      // own beside the two HTML blocks, under every preset.
      '<div>\n\n> a *b*\n\n</div>': <String>['TextNode:a ', ...emB],
    };

    for (final (String name, MarkdownOptions options) in _containerPresets) {
      test('$name: every leaf slices its own construct, prefixes, lazy '
          'lines, tabs and footnote markers excluded (mutation: _span adds '
          'the position to blockSpan.startOffset)', () {
        rows.forEach((String source, List<String> expected) {
          final MarkdownDocument doc = engine.parse(source, options: options);
          final String why = '$name ${source.replaceAll('\n', r'\n')}';
          expect(_documentSlices(doc, source), expected, reason: why);
          _expectDocumentExact(doc, source, why);
        });
      });
    }
  });

  group('headings', () {
    const MarkdownEngine engine = MarkdownEngine();
    const MarkdownOptions ids = MarkdownOptions(explicitHeadingIds: true);
    const List<String> emI = <String>['EmphasisNode:*i*', '.TextNode:i'];

    test('ATX and setext content spans its own source at any depth '
        '(mutation: the heading keeps the block start as base)', () {
      final List<(String, MarkdownOptions, List<String>)> rows =
          <(String, MarkdownOptions, List<String>)>[
            (
              '# a *b*',
              const MarkdownOptions(),
              <String>['TextNode:a ', 'EmphasisNode:*b*', '.TextNode:b'],
            ),
            (
              '# T *e* {#id}',
              ids,
              <String>['TextNode:T ', 'EmphasisNode:*e*', '.TextNode:e'],
            ),
            (
              '  ## T *e* ##',
              const MarkdownOptions(),
              <String>['TextNode:T ', 'EmphasisNode:*e*', '.TextNode:e'],
            ),
            (
              '> h *i*\n> ---',
              const MarkdownOptions(),
              <String>['TextNode:h ', ...emI],
            ),
            (
              '> h *i*\n> j\n> ===',
              const MarkdownOptions(),
              <String>['TextNode:h ', ...emI, 'SoftBreakNode:\n', 'TextNode:j'],
            ),
            (
              '- h *i*\n  j {#id}\n  ---',
              ids,
              <String>['TextNode:h ', ...emI, 'SoftBreakNode:\n', 'TextNode:j'],
            ),
          ];
      for (final (String source, MarkdownOptions options, List<String> want)
          in rows) {
        final MarkdownDocument doc = engine.parse(source, options: options);
        final String why = source.replaceAll('\n', r'\n');
        expect(_documentSlices(doc, source), want, reason: why);
        _expectDocumentExact(doc, source, why);
      }
    });
  });

  group('lone text', () {
    const MarkdownEngine engine = MarkdownEngine();

    test('the lone text node excludes prefixes and the trailing newline '
        '(mutation: the plain path keeps blockSpan)', () {
      final Map<String, List<String>> rows = <String, List<String>>{
        '# Title\n': <String>['TextNode:Title'],
        '- item\n': <String>['TextNode:item'],
        '> quote\n': <String>['TextNode:quote'],
        'para\n\nnext': <String>['TextNode:para', 'TextNode:next'],
        '  indented\n': <String>['TextNode:indented'],
      };
      rows.forEach((String source, List<String> expected) {
        final MarkdownDocument doc = engine.parse(source);
        expect(
          _documentSlices(doc, source),
          expected,
          reason: source.replaceAll('\n', r'\n'),
        );
      });
    });

    test('a lone text equal to its block span reuses the block span object '
        '(mutation: the reuse check dropped)', () {
      for (final String source in <String>['x', 'para\n\nnext', '> a\n\nb']) {
        final MarkdownDocument doc = engine.parse(source);
        final ParagraphNode last = doc.blocks.last as ParagraphNode;
        expect(
          identical(last.children.single.span, last.span),
          isTrue,
          reason: source.replaceAll('\n', r'\n'),
        );
      }
    });
  });

  group('budget cuts', () {
    const MarkdownEngine engine = MarkdownEngine();

    MarkdownOptions withMaxTokens(int maxTokens) =>
        MarkdownOptions(budgets: MarkdownBudgets(maxTokens: maxTokens));

    test('a quoted paragraph that meets a spent budget before its scan spans '
        'its own content (mutation: the pre-scan cut keeps blockSpan)', () {
      final int firstTokens = documentInlineTokenCount(engine.parse('a *b* c'));
      const String source = 'a *b* c\n\n> x *y*\n> z';
      final MarkdownDocument doc = engine.parse(
        source,
        options: withMaxTokens(firstTokens),
      );
      final ParagraphNode first = doc.blocks.first as ParagraphNode;
      expect(_sourceSlices(first.children, source), <String>[
        'TextNode:a ',
        'EmphasisNode:*b*',
        '.TextNode:b',
        'TextNode: c',
      ]);
      final ParagraphNode quoted =
          (doc.blocks.last as BlockQuoteNode).children.single as ParagraphNode;
      final TextNode cut = quoted.children.single as TextNode;
      expect(cut.text, 'x *y*\nz');
      expect(
        source.substring(cut.span.startOffset, cut.span.endOffset),
        'x *y*\n> z',
      );
      expect(cut.span.startLine, 3);
      expect(cut.span.endLine, 4);
    });

    test('a quoted paragraph cut inside its scan spans its own source '
        '(mutation: the in-scan cut adds positions to the block start)', () {
      const String source = '> a *b* c\n> d *e*';
      final MarkdownDocument doc = engine.parse(
        source,
        options: withMaxTokens(3),
      );
      final ParagraphNode quoted =
          (doc.blocks.single as BlockQuoteNode).children.single
              as ParagraphNode;
      final TextNode cut = quoted.children.last as TextNode;
      expect(cut.text, endsWith('d *e*'));
      expect(
        source.substring(cut.span.startOffset, cut.span.endOffset),
        cut.text.replaceAll('\n', '\n> '),
      );
      expect(cut.span.endOffset, source.length);
    });
  });

  group('table cells', () {
    // A table cell spans its own source on its row's line, and its inlines
    // span their own source on that line through every container prefix,
    // without the cell's pipes or padding; an unescaped pipe spans its
    // backslash and pipe.
    const MarkdownEngine engine = MarkdownEngine();
    const MarkdownOptions gfm = MarkdownOptions.gfm();

    /// Every table in [blocks], searching quotes and list items.
    List<TableNode> tablesIn(List<MarkdownBlockNode> blocks) => <TableNode>[
      for (final MarkdownBlockNode block in blocks)
        ...switch (block) {
          TableNode() => <TableNode>[block],
          BlockQuoteNode(:final List<MarkdownBlockNode> children) ||
          ListItemNode(
            :final List<MarkdownBlockNode> children,
          ) => tablesIn(children),
          ListNode(:final List<ListItemNode> items) => tablesIn(items),
          _ => const <TableNode>[],
        },
    ];

    /// Every cell of [table], the header row first.
    List<TableCellNode> cellsOf(TableNode table) => <TableCellNode>[
      ...table.headers,
      for (final List<TableCellNode> row in table.rows) ...row,
    ];

    /// [source] at the top level, in a block quote and in a list item.
    Map<String, String> placements(String source) {
      final List<String> lines = source.split('\n');
      return <String, String>{
        'top': source,
        'quote': lines.map((String l) => '> $l').join('\n'),
        'item': <String>[
          '- ${lines.first}',
          for (final String l in lines.skip(1)) '  $l',
        ].join('\n'),
      };
    }

    test('header and body cells are exact at the top level, in a quote and '
        "in a list item, and each cell spans its own source on its row's "
        'line, a cell its row lacks being empty at the end of the cell before '
        'it, with every inline on that line (mutations: cells parse against '
        'the table span with no map; the header row read without the link '
        "definitions before it; a cell keeps the table's span; a cell's "
        "inlines keep the table's lines; the header row's line taken from the "
        "table's first line; a body row's line counted from the delimiter "
        "row's; a lacking cell placed at the start of the cell before it; a "
        'lacking cell after a cell holding an escaped pipe placed by the '
        'length of its unescaped text)', () {
      // Each base, with the slice of the source each cell spans, the header
      // row first.
      final Map<String, List<List<String>>> bases =
          <String, List<List<String>>>{
            '| h *e* | `c` | [l](/u) |\n|---|:-:|---|\n| x *z* | a | b |\n'
                '| short |': <List<String>>[
              <String>['h *e*', '`c`', '[l](/u)'],
              <String>['x *z*', 'a', 'b'],
              <String>['short', '', ''],
            ],
            '[r]: /u\n| a | b |\n|---|---|\n| c | d |': <List<String>>[
              <String>['a', 'b'],
              <String>['c', 'd'],
            ],
            'p *q*\n| a *b* | c |\n|---|---|\n| d | e |': <List<String>>[
              <String>['a *b*', 'c'],
              <String>['d', 'e'],
            ],
            '[r]: /u\np\n| [a][r] | **b** |\n|---|---|\n| c | ~~d~~ |':
                <List<String>>[
                  <String>['[a][r]', '**b**'],
                  <String>['c', '~~d~~'],
                ],
            '| `x` | y |\n|---|---|\n|`z`| w |': <List<String>>[
              <String>['`x`', 'y'],
              <String>['`z`', 'w'],
            ],
            '| a | b |\n|---|---|\n| x\\|y |': <List<String>>[
              <String>['a', 'b'],
              <String>[r'x\|y', ''],
            ],
          };
      bases.forEach((String base, List<List<String>> slices) {
        placements(base).forEach((String where, String source) {
          for (final (String preset, MarkdownOptions options)
              in _containerPresets) {
            final String why =
                '$where $preset ${source.replaceAll('\n', r'\n')}';
            final MarkdownDocument doc = engine.parse(source, options: options);
            final List<TableNode> tables = tablesIn(doc.blocks);
            expect(tables, hasLength(1), reason: why);
            final TableNode table = tables.single;
            final List<List<TableCellNode>> rows = <List<TableCellNode>>[
              table.headers,
              ...table.rows,
            ];
            // The header row is on the line before the delimiter row, which
            // is not the table's first line after link definitions.
            final int headerLine = source
                .split('\n')
                .indexWhere((String line) => line.contains('|---'));
            expect(
              <List<String>>[
                for (int r = 0; r < rows.length; r++)
                  <String>[
                    for (final TableCellNode cell in rows[r])
                      _cellAndInlineLines(cell, source),
                  ],
              ],
              <List<String>>[
                for (int r = 0; r < slices.length; r++)
                  <String>[
                    for (final String slice in slices[r])
                      _cellLines(
                        slice,
                        r == 0 ? headerLine : headerLine + r + 1,
                      ),
                  ],
              ],
              reason: why,
            );
            for (final List<TableCellNode> row in rows) {
              for (int c = 1; c < row.length; c++) {
                if (row[c].span.length == 0 && row[c].children.isEmpty) {
                  expect(
                    row[c].span.startOffset,
                    row[c - 1].span.endOffset,
                    reason: '$why: an empty cell at the end of the one before',
                  );
                }
              }
            }
            _expectDocumentExact(doc, source, why);
          }
        });
      });
    });

    test('a text holding an unescaped pipe spans the backslash and the pipe '
        '(mutations: the pipe recorded as a copy segment; the plain path '
        'takes the run from the cell start when the cell has a table)', () {
      final Map<String, List<String>> rows = <String, List<String>>{
        '| x\\|y *z* |\n|---|': <String>[
          'TextNode:x\\|y ',
          'EmphasisNode:*z*',
          '.TextNode:z',
        ],
        '| a \\| b |\n|---|': <String>['TextNode:a \\| b'],
        '| *a*\\| |\n|---|': <String>[
          'EmphasisNode:*a*',
          '.TextNode:a',
          'TextNode:\\|',
        ],
        '| a | p\\|q\\|r |\n|---|---|': <String>[
          'TextNode:a',
          'TextNode:p\\|q\\|r',
        ],
      };
      rows.forEach((String base, List<String> expected) {
        placements(base).forEach((String where, String source) {
          final String why = '$where ${source.replaceAll('\n', r'\n')}';
          final MarkdownDocument doc = engine.parse(source, options: gfm);
          expect(_documentSlices(doc, source), expected, reason: why);
        });
      });
      final TextNode text =
          tablesIn(
                engine.parse('| a \\| b |\n|---|', options: gfm).blocks,
              ).single.headers.single.children.single
              as TextNode;
      expect(text.text, 'a | b');
    });

    test('a cell lone text spans its text, without the pipes, the padding or '
        'the line end (mutation: the cell start recorded before its '
        'padding)', () {
      placements('| a |\n|---|\n|  b  |\n').forEach((
        String where,
        String source,
      ) {
        expect(
          _documentSlices(engine.parse(source, options: gfm), source),
          <String>['TextNode:a', 'TextNode:b'],
          reason: where,
        );
      });
    });

    test('a cell holding only a code span gives the code span its own source '
        '(mutation: the cell start recorded before its padding)', () {
      for (final String source in <String>[
        '| `code` |\n|---|\n| `x` |',
        '> | Column | `b` |\n> |---|---|\n> |`c`| d |',
      ]) {
        final List<String> codes = <String>[
          for (final String slice in _documentSlices(
            engine.parse(source, options: gfm),
            source,
          ))
            if (slice.startsWith('CodeSpanNode:')) slice,
        ];
        expect(
          codes,
          source.startsWith('>')
              ? <String>['CodeSpanNode:`b`', 'CodeSpanNode:`c`']
              : <String>['CodeSpanNode:`code`', 'CodeSpanNode:`x`'],
          reason: source.replaceAll('\n', r'\n'),
        );
      }
    });

    test('a cell that meets a spent budget before its scan spans its own '
        'text, an unescaped pipe its backslash and pipe (mutation: the '
        'pre-scan cut spans its text length from the cell start)', () {
      final int firstTokens = documentInlineTokenCount(engine.parse('a *b* c'));
      const String source = 'a *b* c\n\n> | a\\|*b* |\n> |-|';
      final MarkdownDocument doc = engine.parse(
        source,
        options: MarkdownOptions.gfm(
          budgets: MarkdownBudgets(maxTokens: firstTokens),
        ),
      );
      final TableNode table = tablesIn(doc.blocks).single;
      final TextNode cut = table.headers.single.children.single as TextNode;
      expect(cut.text, 'a|*b*');
      expect(_sliceOf(source, cut.span), r'a\|*b*');
    });

    test('an undefined reference in a cell spans its source on its own line '
        '(mutation: the reference line taken from the table start line)', () {
      for (final String source in <String>[
        '> | [^u] |\n> |---|\n> | x [^v] |',
        '| [^u] |\n|---|\n| x [^v] |',
        '- | a | [^u] |\n  |---|---|\n  | x [^v] | y |',
      ]) {
        final MarkdownDocument doc = engine.parse(source, options: gfm);
        expect(
          <String>[
            for (final MarkdownFootnoteReference r
                in doc.undefinedFootnoteReferences)
              '${r.label} ${_sliceOf(source, r.span)} '
                  'L${r.span.startLine}-${r.span.endLine}',
          ],
          <String>['u [^u] L1-1', 'v [^v] L3-3'],
          reason: source.replaceAll('\n', r'\n'),
        );
      }
    });

    test('a 2,000-row table in a quote holds one cell-start array, grown by '
        'doubling, and its cells pass each unescaped pipe once (mutations: '
        'one array per row; the pipe cursor restarts at each cell)', () {
      String quotedTable(int rows) => <String>[
        '> | a | b *c* |',
        '> |---|---|',
        for (int i = 0; i < rows; i++) '> | r$i | x\\|y *z$i* |',
      ].join('\n');

      // The cell-start arrays and inline spans the parse allocates, and the
      // steps of the cursor over the table's unescaped pipes.
      (int, int, int) work(int rows) {
        final String source = quotedTable(rows);
        final (
          ((MarkdownDocument doc, int arrays), int spans),
          int pipeSteps,
        ) = countTablePipeCursorSteps(
          () => countInlineSpanAllocations(
            () => countTableCellStartArrays(
              () => engine.parse(source, options: gfm),
            ),
          ),
        );
        final TableNode table = tablesIn(doc.blocks).single;
        expect(table.rows, hasLength(rows));
        expect(
          <String>[
            for (final TableCellNode cell in table.rows.last)
              ..._sourceSlices(cell.children, source),
          ],
          <String>[
            'TextNode:r${rows - 1}',
            'TextNode:x\\|y ',
            'EmphasisNode:*z${rows - 1}*',
            '.TextNode:z${rows - 1}',
          ],
        );
        return (arrays, spans, pipeSteps);
      }

      final (int arraysHalf, int spansHalf, int stepsHalf) = work(2000);
      final (int arraysFull, int spansFull, int stepsFull) = work(4000);
      final String why =
          '2,000 rows: $arraysHalf arrays, $spansHalf spans, $stepsHalf '
          'pipe steps; 4,000 rows: $arraysFull arrays, $spansFull spans, '
          '$stepsFull pipe steps';
      // Each body row holds one unescaped pipe, which the cursor passes
      // once; a cursor that restarts at each cell passes every earlier pipe
      // again, millions of steps.
      expect(stepsHalf, 2000, reason: why);
      expect(stepsFull, 4000, reason: why);
      // 4,002 entries in an array that starts at 8 and doubles take 10
      // arrays; the double takes one more. An array per row takes thousands.
      expect(arraysHalf, lessThanOrEqualTo(11), reason: why);
      expect(arraysFull, lessThanOrEqualTo(arraysHalf + 1), reason: why);
      expect(spansFull, lessThanOrEqualTo(2 * spansHalf), reason: why);
    });

    test('a cell whose text is its own source run resolves through the '
        'map-free copy, a cell holding an unescaped pipe through its map, '
        'at the top level, in a quote and in a list item (mutation: every '
        'cell resolves through the mapped copy)', () {
      const String base =
          '| a | `b` | c \\| d |\n|---|---|---|\n| *e* | | f \\| g |\n| h |';
      placements(base).forEach((String where, String source) {
        final (MarkdownDocument doc, int mapFree) = countMapFreeTableCells(
          () => engine.parse(source, options: gfm),
        );
        final TableNode table = tablesIn(doc.blocks).single;
        expect(
          <String>[
            for (final TableCellNode cell in cellsOf(table))
              _sliceOf(source, cell.span),
          ],
          <String>['a', '`b`', r'c \| d', '*e*', '', r'f \| g', 'h', '', ''],
          reason: where,
        );
        // The cells a, `b`, *e*, the empty one and h are their own source
        // runs; the two holding `\|` map around it, and the two the last
        // row lacks hold no source.
        expect(mapFree, 5, reason: where);
        _expectDocumentExact(doc, source, where);
      });
    });

    test('a header row after a lazy line, or itself a lazy line, is exact '
        '(mutation: the header taken from the first line of its run)', () {
      for (final String source in <String>[
        '> p\nlazy *q*\n> | a *b* | `c` |\n> |---|---|\n> | d | e |',
        '> p\n| a *b* | `c` |\n> |---|---|\n> | d | e |',
        '- p\nlazy\n  | a *b* | `c` |\n  |---|---|\n  | e | f |',
      ]) {
        final String why = source.replaceAll('\n', r'\n');
        final MarkdownDocument doc = engine.parse(source, options: gfm);
        expect(tablesIn(doc.blocks), hasLength(1), reason: why);
        _expectDocumentExact(doc, source, why);
      }
    });

    test('a quoted table re-resolved through the previous document after its '
        'link definition changes keeps every cell exact and equal to a fresh '
        'parse (mutation: the carried row parses its cells with no map)', () {
      const IncrementalMarkdownParser incremental = IncrementalMarkdownParser(
        engine: engine,
      );
      const String table =
          '> | a \\| b | [c][r] |\n> |---|---|\n> | [c][r] | x \\| *y* |\n'
          '> | z |\n';
      const String before = 'Lead *a*\n\n$table\n[r]: /u\n';
      const String after = 'Lead *a*\n\n$table\n[r]: /v\n';
      final MarkdownDocument previous = engine.parse(before, options: gfm);
      final MarkdownDocument reparsed = incremental
          .parseIncremental(after, previousDocument: previous)
          .document;
      final MarkdownDocument fresh = engine.parse(after, options: gfm);
      final TableNode carried = tablesIn(reparsed.blocks).single;
      final TableNode freshTable = tablesIn(fresh.blocks).single;
      final List<TableCellNode> carriedCells = cellsOf(carried);
      final List<TableCellNode> freshCells = cellsOf(freshTable);
      expect(carriedCells, hasLength(freshCells.length));
      for (int c = 0; c < freshCells.length; c++) {
        expect(
          _sourceSlices(carriedCells[c].children, after),
          _sourceSlices(freshCells[c].children, after),
          reason: 'cell $c',
        );
        expect(carriedCells[c], freshCells[c], reason: 'cell $c');
      }
      expect(
        <String>[
          for (final TableCellNode cell in carriedCells)
            ..._sourceSlices(cell.children, after),
        ],
        <String>[
          'TextNode:a \\| b',
          'LinkNode:[c][r]',
          '.TextNode:c',
          'LinkNode:[c][r]',
          '.TextNode:c',
          'TextNode:x \\| ',
          'EmphasisNode:*y*',
          '.TextNode:y',
          'TextNode:z',
        ],
      );
      expect(
        <String>[
          for (final TableCellNode cell in carriedCells)
            for (final MarkdownInlineNode node in cell.children)
              if (node is LinkNode) node.destination,
        ],
        <String>['/v', '/v'],
      );
    });
  });

  group('alert body', () {
    const MarkdownEngine engine = MarkdownEngine();
    final Map<String, (List<String>, List<String>)> rows =
        <String, (List<String>, List<String>)>{
          '> [!NOTE]\n> a *b*': (
            <String>[
              'TextNode:[!NOTE]',
              'SoftBreakNode:\n',
              'TextNode:a ',
              'EmphasisNode:*b*',
              '.TextNode:b',
            ],
            <String>['TextNode:a ', 'EmphasisNode:*b*', '.TextNode:b'],
          ),
          '> [!NOTE]\n> a *b*\n> c *d*': (
            <String>[
              'TextNode:[!NOTE]',
              'SoftBreakNode:\n',
              'TextNode:a ',
              'EmphasisNode:*b*',
              '.TextNode:b',
              'SoftBreakNode:\n',
              'TextNode:c ',
              'EmphasisNode:*d*',
              '.TextNode:d',
            ],
            <String>[
              'TextNode:a ',
              'EmphasisNode:*b*',
              '.TextNode:b',
              'SoftBreakNode:\n',
              'TextNode:c ',
              'EmphasisNode:*d*',
              '.TextNode:d',
            ],
          ),
          '> [!WARNING]\n> a\n*b* c': (
            <String>[
              'TextNode:[!WARNING]',
              'SoftBreakNode:\n',
              'TextNode:a',
              'SoftBreakNode:\n',
              'EmphasisNode:*b*',
              '.TextNode:b',
              'TextNode: c',
            ],
            <String>[
              'TextNode:a',
              'SoftBreakNode:\n',
              'EmphasisNode:*b*',
              '.TextNode:b',
              'TextNode: c',
            ],
          ),
        };

    test('every leaf of the body slices its own source under gfm and github '
        '(mutation: the alert body keeps the first paragraph\'s unsliced '
        'map)', () {
      rows.forEach((String source, (List<String>, List<String>) want) {
        final String why = source.replaceAll('\n', r'\n');
        final MarkdownDocument gfm = engine.parse(
          source,
          options: const MarkdownOptions.gfm(),
        );
        expect(_documentSlices(gfm, source), want.$1, reason: 'gfm $why');
        _expectDocumentExact(gfm, source, 'gfm $why');
        final MarkdownDocument github = engine.parse(
          source,
          options: const MarkdownOptions.github(),
        );
        expect(
          _blockInlines(github).length,
          1,
          reason: 'github $why: the title takes no inlines',
        );
        expect(_documentSlices(github, source), want.$2, reason: 'github $why');
        _expectDocumentExact(github, source, 'github $why');
      });
    });
  });

  group('setext heading after link definitions', () {
    const MarkdownEngine engine = MarkdownEngine();
    const List<String> hI = <String>[
      'TextNode:h ',
      'EmphasisNode:*i*',
      '.TextNode:i',
    ];

    test('the heading text maps past the consumed definitions (mutation: '
        'setext ignores the link-definition dropPrefix)', () {
      final List<(String, MarkdownOptions)> rows = <(String, MarkdownOptions)>[
        ('> [x]: /u\n> h *i*\n> ===', const MarkdownOptions()),
        ('[x]: /u\nh *i*\n---', const MarkdownOptions()),
        ('- [x]: /u\n  [y]: /v\n  h *i*\n  ---', const MarkdownOptions()),
        (
          '> [x]: /u\n> h *i* {#id}\n> ===',
          const MarkdownOptions(explicitHeadingIds: true),
        ),
      ];
      for (final (String source, MarkdownOptions options) in rows) {
        final MarkdownDocument doc = engine.parse(source, options: options);
        final String why = source.replaceAll('\n', r'\n');
        expect(_documentSlices(doc, source), hI, reason: why);
        _expectDocumentExact(doc, source, why);
        expect(doc.linkDefinitions['x'], isNotNull, reason: why);
      }
    });
  });

  group('link definition spans', () {
    const MarkdownEngine engine = MarkdownEngine();

    /// Each definition of a parse of [source] as `label:slice Lstart-end`.
    List<String> definitionSlices(String source) => <String>[
      for (final MapEntry<String, MarkdownLinkDefinition> e
          in engine.parse(source).linkDefinitions.entries)
        '${e.key}:'
            '${source.substring(e.value.span.startOffset, e.value.span.endOffset)} '
            'L${e.value.span.startLine}-${e.value.span.endLine}',
    ];

    test('each definition spans its own source from its [ to its last '
        'destination or title unit, on its own lines (mutation: spans start '
        'at the paragraph start)', () {
      final Map<String, List<String>> rows = <String, List<String>>{
        '[a]: /a\n[b]: /b\n\nx': <String>['a:[a]: /a L1-1', 'b:[b]: /b L2-2'],
        '> [a]: /a\n> [b]:\n> /b': <String>[
          'a:[a]: /a L1-1',
          'b:[b]:\n> /b L2-3',
        ],
        '[a]: /a\n  "t"\n[b]: /b  \n\nx': <String>[
          'a:[a]: /a\n  "t" L1-2',
          'b:[b]: /b L3-3',
        ],
        '> [a]: /a\n> \'t\'\n> [b]: </b> (u)': <String>[
          "a:[a]: /a\n> 't' L1-2",
          'b:[b]: </b> (u) L3-3',
        ],
        '- x\n\n  [a]: /a\n   [b]: /b': <String>[
          'a:[a]: /a L3-3',
          'b:[b]: /b L4-4',
        ],
        '> [a]:\n/a\n> [b]: /b': <String>['a:[a]:\n/a L1-2', 'b:[b]: /b L3-3'],
      };
      rows.forEach((String source, List<String> want) {
        expect(
          definitionSlices(source),
          want,
          reason: source.replaceAll('\n', r'\n'),
        );
      });
    });

    test('a paragraph after definitions maps past them', () {
      final Map<String, List<String>> rows = <String, List<String>>{
        '> [a]: /a\n> [b]: /b\n> p *q*': <String>[
          'TextNode:p ',
          'EmphasisNode:*q*',
          '.TextNode:q',
        ],
        '- [a]: /a\n  "t"\n  p\n  *q*': <String>[
          'TextNode:p',
          'SoftBreakNode:\n',
          'EmphasisNode:*q*',
          '.TextNode:q',
        ],
        '> [a]: /a\n> plain': <String>['TextNode:plain'],
      };
      rows.forEach((String source, List<String> want) {
        final MarkdownDocument doc = engine.parse(source);
        final String why = source.replaceAll('\n', r'\n');
        expect(_documentSlices(doc, source), want, reason: why);
        _expectDocumentExact(doc, source, why);
      });
    });
  });

  group('task and alert prefixes', () {
    const MarkdownEngine engine = MarkdownEngine();
    const List<String> aB = <String>[
      'TextNode:a ',
      'EmphasisNode:*b*',
      '.TextNode:b',
    ];

    test('the text after a task marker or an alert marker line slices its '
        'own source (mutation: the task rest keeps the item paragraph\'s '
        'original map)', () {
      final List<(String, MarkdownOptions, List<String>)> rows =
          <(String, MarkdownOptions, List<String>)>[
            ('- [x] a *b*', const MarkdownOptions.gfm(), aB),
            ('- [ ] a *b*', const MarkdownOptions.github(), aB),
            ('> - [X] a *b*', const MarkdownOptions.gfm(), aB),
            (
              '1. [x] a\n   *b*',
              const MarkdownOptions.gfm(),
              <String>[
                'TextNode:a',
                'SoftBreakNode:\n',
                'EmphasisNode:*b*',
                '.TextNode:b',
              ],
            ),
            ('- [x]: /u\n  [x] a *b*', const MarkdownOptions.gfm(), aB),
            ('> [!TIP]\n> a *b*', const MarkdownOptions.github(), aB),
          ];
      for (final (String source, MarkdownOptions options, List<String> want)
          in rows) {
        final MarkdownDocument doc = engine.parse(source, options: options);
        final String why = source.replaceAll('\n', r'\n');
        expect(_documentSlices(doc, source), want, reason: why);
        _expectDocumentExact(doc, source, why);
      }
    });
  });

  group('abbreviation definitions and definition lists', () {
    const MarkdownEngine engine = MarkdownEngine();
    const MarkdownOptions extended = MarkdownOptions.extended();

    test('the text left after abbreviation definitions maps around the '
        'removed lines (mutations: the sliced map ignores removed lines; a '
        'joining line end maps to the line end before the next kept line)', () {
      final Map<String, List<String>> rows = <String, List<String>>{
        '*[HTML]: Hyper\nan HTML *x*': <String>['EmphasisNode:*x*'],
        'a *a*\n*[HTML]: Hyper\nan HTML *x*': <String>[
          'EmphasisNode:*a*',
          'SoftBreakNode:\n',
          'EmphasisNode:*x*',
        ],
        'a *a*\n *[HTML]: Hyper\n  an HTML *x*\n*[CSS]: Style': <String>[
          'EmphasisNode:*a*',
          'SoftBreakNode:\n',
          'EmphasisNode:*x*',
        ],
        'a *a*\nb *b*\n*[HTML]: Hyper\nan HTML *x*': <String>[
          'EmphasisNode:*a*',
          'SoftBreakNode:\n',
          'EmphasisNode:*b*',
          'SoftBreakNode:\n',
          'EmphasisNode:*x*',
        ],
        // Abbreviation definitions take effect at the top level only, so in
        // a quote the definition line stays text.
        '> *[HTML]: Hyper\n> an HTML *x*': <String>[
          'SoftBreakNode:\n',
          'EmphasisNode:*x*',
        ],
      };
      rows.forEach((String source, List<String> want) {
        final MarkdownDocument doc = engine.parse(source, options: extended);
        final String why = source.replaceAll('\n', r'\n');
        final List<MarkdownInlineNode> inlines = _blockInlines(doc).single;
        expect(
          <String>[
            for (final String s in _sourceSlices(inlines, source))
              if (!s.startsWith('TextNode') &&
                  !s.startsWith('.') &&
                  !s.startsWith('AbbrInlineNode'))
                s,
          ],
          want,
          reason: why,
        );
        _expectExactLeaves(inlines, source, why);
        // A break after a kept line is that line's own line end, whatever
        // lines were removed after it.
        for (int k = 1; k < inlines.length; k++) {
          if (inlines[k] is SoftBreakNode) {
            expect(
              inlines[k].span.startOffset,
              inlines[k - 1].span.endOffset,
              reason: why,
            );
          }
        }
        expect(
          source.substring(inlines.last.span.endOffset),
          anyOf('', startsWith('\n')),
          reason: why,
        );
      });
    });

    test('definition-list terms and definitions slice their own source '
        '(mutations: the sliced map ignores removed lines; a term or '
        'definition starts at its untrimmed text)', () {
      const List<String> termDef = <String>[
        'TextNode:Term ',
        'EmphasisNode:*t*',
        '.TextNode:t',
        'TextNode:def ',
        'EmphasisNode:*d*',
        '.TextNode:d',
      ];
      final Map<String, List<String>> rows = <String, List<String>>{
        // The marker takes up to three spaces; the fourth is trimmed from the
        // definition text.
        'Term *t*\n:    def *d*': termDef,
        // A no-break space leads the term and is trimmed from its text.
        '\u00a0Term *t*\n: def *d*': termDef,
        'Term *t*\n: one *d*\n:    two *e*': <String>[
          'TextNode:Term ',
          'EmphasisNode:*t*',
          '.TextNode:t',
          'TextNode:one ',
          'EmphasisNode:*d*',
          '.TextNode:d',
          'TextNode:two ',
          'EmphasisNode:*e*',
          '.TextNode:e',
        ],
        'Term *t*\n: def *d*': termDef,
        'Term *t*\n  more\n:   def *d*\n    and *e*': <String>[
          'TextNode:Term ',
          'EmphasisNode:*t*',
          '.TextNode:t',
          'SoftBreakNode:\n',
          'TextNode:more',
          'TextNode:def ',
          'EmphasisNode:*d*',
          '.TextNode:d',
          'SoftBreakNode:\n',
          'TextNode:and ',
          'EmphasisNode:*e*',
          '.TextNode:e',
        ],
        'Term *t*\n: one *d*\n: two *e*\n\n: three *f*\n  x': <String>[
          'TextNode:Term ',
          'EmphasisNode:*t*',
          '.TextNode:t',
          'TextNode:one ',
          'EmphasisNode:*d*',
          '.TextNode:d',
          'TextNode:two ',
          'EmphasisNode:*e*',
          '.TextNode:e',
          'TextNode:three ',
          'EmphasisNode:*f*',
          '.TextNode:f',
          'SoftBreakNode:\n',
          'TextNode:x',
        ],
        '[r]: /u\nTerm *t*\n: def *d*': <String>[
          'TextNode:Term ',
          'EmphasisNode:*t*',
          '.TextNode:t',
          'TextNode:def ',
          'EmphasisNode:*d*',
          '.TextNode:d',
        ],
        // Definition lists take effect at the top level only, so in a quote
        // the lines stay one paragraph.
        '> Term *t*\n> : def *d*': <String>[
          'TextNode:Term ',
          'EmphasisNode:*t*',
          '.TextNode:t',
          'SoftBreakNode:\n',
          'TextNode:: def ',
          'EmphasisNode:*d*',
          '.TextNode:d',
        ],
      };
      rows.forEach((String source, List<String> want) {
        final MarkdownDocument doc = engine.parse(source, options: extended);
        final String why = source.replaceAll('\n', r'\n');
        expect(_documentSlices(doc, source), want, reason: why);
        _expectDocumentExact(doc, source, why);
      });
    });
  });

  group('trimmed text and breaks in a quote', () {
    const MarkdownEngine engine = MarkdownEngine();

    test('text before a line end ends at its last kept unit and each break '
        'spans its line end (mutation: the trimmed node keeps its untrimmed '
        'span)', () {
      final Map<String, List<String>> rows = <String, List<String>>{
        '> a \nb': <String>['TextNode:a', 'SoftBreakNode:\n', 'TextNode:b'],
        '> a  \n> b': <String>['TextNode:a', 'HardBreakNode:\n', 'TextNode:b'],
        '> a\\\n> b': <String>[
          'TextNode:a',
          'HardBreakNode:\\\n',
          'TextNode:b',
        ],
      };
      rows.forEach((String source, List<String> expected) {
        final MarkdownDocument doc = engine.parse(source);
        expect(
          _documentSlices(doc, source),
          expected,
          reason: source.replaceAll('\n', r'\n'),
        );
      });
    });
  });

  group('streamed container paragraphs', () {
    const List<String> sources = <String>['> a *b* c', '- item *x*'];

    void expectStreamMatchesFreshParse(
      String source,
      List<String> chunks,
      MarkdownOptions options,
      String why,
    ) {
      final MarkdownEngine engine = MarkdownEngine(defaultOptions: options);
      final StreamingMarkdownController controller =
          StreamingMarkdownController(options: options);
      for (final String chunk in chunks) {
        controller.append(chunk);
        final MarkdownDocument streamed = controller.currentDocument;
        final MarkdownDocument fresh = engine.parse(controller.buffer);
        final String at = '$why at ${controller.buffer.length}';
        expect(_documentSpans(streamed), _documentSpans(fresh), reason: at);
        expect(streamed == fresh, isTrue, reason: at);
      }
      expect(controller.buffer, source, reason: why);
    }

    for (final (String name, MarkdownOptions options) in _containerPresets) {
      test('$name: every published document equals a fresh parse, inline '
          'spans included (mutation: parseParagraph ignores contentStart for '
          'non-footnote spans)', () {
        for (final String source in sources) {
          expectStreamMatchesFreshParse(
            source,
            _characterChunks(source),
            options,
            '$name ${source.replaceAll('\n', r'\n')} by character',
          );
          for (int seed = 1; seed <= 20; seed++) {
            expectStreamMatchesFreshParse(
              source,
              _randomChunks(source, Random(seed)),
              options,
              '$name ${source.replaceAll('\n', r'\n')} seed $seed',
            );
          }
        }
      });
    }
  });

  group('streamed table rows', () {
    const MarkdownOptions gfm = MarkdownOptions.gfm();
    const String table =
        '| a | *b* |\n|---|---|\n| c [^u] | d\\|e |\n| `f` | g |\n| h |\n';
    // The table alone; after a paragraph the stream settles first, so the
    // table and the unsettled tail start past the start of the stream; and
    // after blank lines that open the stream, which the tail keeps, so the
    // table starts past the tail's start.
    const List<String> sources = <String>[
      table,
      'p *q*\n\n$table',
      '\n\n$table',
    ];

    /// The undefined references of [doc], each as its label, the slice of
    /// [source] it spans and its lines.
    List<String> references(MarkdownDocument doc, String source) => <String>[
      for (final MarkdownFootnoteReference r in doc.undefinedFootnoteReferences)
        '${r.label} ${_sliceOf(source, r.span)} '
            'L${r.span.startLine}-${r.span.endLine}',
    ];

    /// Every inline node of every block of [doc] that holds inlines, in
    /// pre-order, described by its type, its span's offsets and its lines.
    List<String> inlineOffsets(MarkdownDocument doc) {
      final List<String> out = <String>[];
      void walk(List<MarkdownInlineNode> nodes, int depth) {
        for (final MarkdownInlineNode node in nodes) {
          final SourceSpan s = node.span;
          out.add(
            '${'.' * depth}${node.runtimeType} '
            '${s.startOffset}..${s.endOffset} L${s.startLine}-${s.endLine}',
          );
          walk(_inlineChildren(node), depth + 1);
        }
      }

      for (final List<MarkdownInlineNode> nodes in _blockInlines(doc)) {
        walk(nodes, 0);
      }
      return out;
    }

    /// Feeds [chunks] to a controller under [options], checks after every
    /// append that [check] holds for its document and that an append the
    /// open-table fast path published keeps the header cells and every row
    /// before the last of the table it extends, then checks that the
    /// finished document equals a fresh parse of the buffer under
    /// [options], block ids reconciled, and returns the appends the fast
    /// path published.
    int stream(
      List<String> chunks,
      MarkdownOptions options,
      void Function(MarkdownDocument streamed, String buffer) check,
    ) {
      final StreamingMarkdownController controller =
          StreamingMarkdownController(options: options);
      debugResetStreamingCounters();
      TableNode? previous;
      for (final String chunk in chunks) {
        final int fastBefore = debugStreamingFastTableAppends;
        controller.append(chunk);
        final MarkdownDocument streamed = controller.currentDocument;
        check(streamed, controller.buffer);
        final MarkdownBlockNode? last = streamed.blocks.lastOrNull;
        final TableNode? table = last is TableNode ? last : null;
        if (previous != null &&
            table != null &&
            debugStreamingFastTableAppends > fastBefore) {
          final String at = 'kept at ${controller.buffer.length}';
          for (int c = 0; c < previous.headers.length; c++) {
            expect(
              identical(table.headers[c], previous.headers[c]),
              isTrue,
              reason: '$at header $c',
            );
          }
          for (int r = 0; r < previous.rows.length - 1; r++) {
            for (int c = 0; c < previous.rows[r].length; c++) {
              expect(
                identical(table.rows[r][c], previous.rows[r][c]),
                isTrue,
                reason: '$at row $r cell $c',
              );
            }
          }
        }
        previous = table;
      }
      final int fastAppends = debugStreamingFastTableAppends;
      final MarkdownDocument finished = controller.finish();
      final MarkdownDocument fresh = MarkdownEngine(
        defaultOptions: options,
      ).parse(controller.buffer);
      expect(
        finished == reconcileBlockIds(finished, fresh),
        isTrue,
        reason: 'finished ${controller.buffer.replaceAll('\n', r'\n')}',
      );
      return fastAppends;
    }

    for (final (String name, MarkdownOptions options) in _containerPresets) {
      test('$name: every published document equals a fresh parse, block ids '
          'reconciled, every inline spanning the source and lines a fresh '
          'parse gives it and every undefined reference matching, while the '
          'open-table fast path appends the rows and keeps the earlier ones '
          '(mutations: the fast row passes no cell maps; the fast row maps '
          "its cells from the table start; a fast row's cells keep the "
          "table's span; a fast row's line taken from the table's end line "
          'before the append)', () {
        final MarkdownEngine engine = MarkdownEngine(defaultOptions: options);
        for (final String source in sources) {
          final String what = '$name ${source.replaceAll('\n', r'\n')}';
          void matchesFreshParse(MarkdownDocument streamed, String buffer) {
            final MarkdownDocument fresh = engine.parse(buffer);
            final String at = '$what at ${buffer.length}';
            expect(inlineOffsets(streamed), inlineOffsets(fresh), reason: at);
            expect(
              references(streamed, buffer),
              references(fresh, buffer),
              reason: at,
            );
            expect(
              <SourceSpan>[
                for (final MarkdownBlockNode b in streamed.blocks) b.span,
              ],
              <SourceSpan>[
                for (final MarkdownBlockNode b in fresh.blocks) b.span,
              ],
              reason: at,
            );
            expect(
              streamed == reconcileBlockIds(streamed, fresh),
              isTrue,
              reason: at,
            );
          }

          expect(
            stream(_characterChunks(source), options, matchesFreshParse),
            greaterThan(0),
            reason: '$what by character: the fast path appends rows',
          );
          for (int seed = 1; seed <= 20; seed++) {
            expect(
              stream(
                _randomChunks(source, Random(seed)),
                options,
                matchesFreshParse,
              ),
              greaterThan(0),
              reason: '$what seed $seed: the fast path appends rows',
            );
          }
        }
      });
    }

    test('an undefined reference in a streamed row spans its source on its '
        "row's line (mutation: the reference line taken from the table start "
        'line)', () {
      for (final String source in sources) {
        // The reference is on the table's third line.
        final String before = source.substring(0, source.length - table.length);
        final int line = 3 + '\n'.allMatches(before).length;
        final String what = source.replaceAll('\n', r'\n');
        void spansItsRow(MarkdownDocument streamed, String buffer) {
          expect(
            references(streamed, buffer),
            buffer.contains('[^u]') ? <String>['u [^u] L$line-$line'] : isEmpty,
            reason: '$what at ${buffer.length}',
          );
        }

        expect(
          stream(_characterChunks(source), gfm, spansItsRow),
          greaterThan(0),
          reason: what,
        );
        for (int seed = 1; seed <= 20; seed++) {
          stream(_randomChunks(source, Random(seed)), gfm, spansItsRow);
        }
      }
    });

    test('a streamed row whose cell holds only a code span gives the code '
        'span its own source (mutations: the fast row passes no cell maps; '
        'the whole-text code span counts from the table start)', () {
      for (final (String name, MarkdownOptions options) in _containerPresets) {
        for (final String source in sources) {
          final String what = '$name ${source.replaceAll('\n', r'\n')}';
          final List<String> last = <String>[];
          void codeSpansItsSource(MarkdownDocument streamed, String buffer) {
            final List<String> codes = <String>[
              for (final String slice in _documentSlices(streamed, buffer))
                if (slice.startsWith('CodeSpanNode:')) slice,
            ];
            for (final String code in codes) {
              expect(
                code,
                'CodeSpanNode:`f`',
                reason: '$what at ${buffer.length}',
              );
            }
            last
              ..clear()
              ..addAll(codes);
          }

          expect(
            stream(_characterChunks(source), options, codeSpansItsSource),
            greaterThan(0),
            reason: what,
          );
          expect(last, <String>['CodeSpanNode:`f`'], reason: what);
        }
      }
    });
  });

  group('undefined footnote references in mapped texts', () {
    const MarkdownEngine engine = MarkdownEngine();
    const MarkdownOptions explicitIds = MarkdownOptions(
      explicitHeadingIds: true,
      footnotes: true,
    );

    /// A description of [doc]'s undefined references: each one's label, the
    /// slice of [source] its span covers, its start offset and its lines.
    List<String> refs(MarkdownDocument doc, String source) => <String>[
      for (final MarkdownFootnoteReference r in doc.undefinedFootnoteReferences)
        '${r.label} '
            '${source.substring(r.span.startOffset, r.span.endOffset)} '
            '@${r.span.startOffset} '
            'L${r.span.startLine}-${r.span.endLine}',
    ];

    test('a reference in a mapped paragraph, heading or term spans its own '
        'source on its own line (mutation: the reference line is the block '
        'start line for multi-line blocks)', () {
      // Each row: the source, its options, the occurrence of `[^u]` the
      // reference covers (0 for the first) and the line it is on.
      final List<(String, MarkdownOptions, int, int)> rows =
          <(String, MarkdownOptions, int, int)>[
            ('> x\n> y[^u]', const MarkdownOptions(), 0, 2),
            ('> h [^u] {#id}\n> ---', explicitIds, 0, 1),
            ('> a\n> h [^u] {#id}\n> ---', explicitIds, 0, 2),
            ('> a\nb [^u]', const MarkdownOptions(), 0, 2),
            ('- a\n  b [^u]', const MarkdownOptions(), 0, 2),
            ('- a\nb [^u]', const MarkdownOptions(), 0, 2),
            ('> - a\n>   b\n>   c [^u]', const MarkdownOptions(), 0, 3),
            ('> [x]: /u\n> y [^u]', const MarkdownOptions(), 0, 2),
            ('- [ ] a\n  b [^u]', const MarkdownOptions.gfm(), 0, 2),
            ('> [!NOTE]\n> a\n> b [^u]', const MarkdownOptions.gfm(), 0, 3),
            (
              '> a\n> *[A]: x\n> b [^u]',
              const MarkdownOptions.extended(),
              0,
              3,
            ),
            ('> # h [^u] #', const MarkdownOptions(), 0, 1),
            ('a [^u]\nb [^u]\nc [^u]', const MarkdownOptions(), 2, 3),
            ('Term [^u]\n: Def', const MarkdownOptions.extended(), 0, 1),
          ];
      for (final (
            String source,
            MarkdownOptions options,
            int occurrence,
            int line,
          )
          in rows) {
        final String why = source.replaceAll('\n', r'\n');
        int at = -1;
        for (int i = 0; i <= occurrence; i++) {
          at = source.indexOf('[^u]', at + 1);
        }
        final MarkdownDocument doc = engine.parse(source, options: options);
        expect(
          refs(doc, source),
          contains('u [^u] @$at L$line-$line'),
          reason: why,
        );
        for (final MarkdownFootnoteReference r
            in doc.undefinedFootnoteReferences) {
          expect(
            source.substring(r.span.startOffset, r.span.endOffset),
            '[^u]',
            reason: why,
          );
        }
      }
    });

    test('every reference of a multi-line quoted paragraph is on its own '
        'line, in source order (mutation: the reference line is the block '
        'start line for multi-line blocks)', () {
      final String source = List<String>.generate(
        50,
        (int i) => '> w$i [^a$i] x [^b$i]',
      ).join('\n');
      final MarkdownDocument doc = engine.parse(source);
      final List<MarkdownFootnoteReference> found =
          doc.undefinedFootnoteReferences;
      expect(found.length, 100);
      for (int i = 0; i < 50; i++) {
        for (final (int k, String label) in <(int, String)>[
          (2 * i, 'a$i'),
          (2 * i + 1, 'b$i'),
        ]) {
          final MarkdownFootnoteReference r = found[k];
          expect(r.label, label);
          expect(
            source.substring(r.span.startOffset, r.span.endOffset),
            '[^$label]',
          );
          expect(r.span.startLine, i + 1, reason: label);
          expect(r.span.endLine, i + 1, reason: label);
        }
      }
    });

    test('a streamed paragraph records each reference as a fresh parse does '
        '(mutations: a paragraph resolved from its content start binds no '
        'map; its map starts at the block start rather than the content '
        'start)', () {
      const List<String> sources = <String>[
        'a b [^u] c [^v] d e',
        '> a b [^u] c [^v] d e',
        '- a b [^u] c [^v] d e',
        'x\n\n> a b [^u] c [^v] d e',
        '> a\nb [^u] c d e',
        '- a\nb [^u] c d e',
        '> x [^v]\n> y [^u] c d e',
      ];
      for (final (String name, MarkdownOptions options) in _containerPresets) {
        final MarkdownEngine fresh = MarkdownEngine(defaultOptions: options);
        for (final String source in sources) {
          final StreamingMarkdownController controller =
              StreamingMarkdownController(options: options);
          // A short first chunk, then two units at a time, so later chunks
          // append to an open paragraph.
          for (int i = 0; i < source.length; i = i == 0 ? 3 : i + 2) {
            controller.append(
              source.substring(i, min(source.length, i == 0 ? 3 : i + 2)),
            );
            final String buffer = controller.buffer;
            expect(
              refs(controller.currentDocument, buffer),
              refs(fresh.parse(buffer), buffer),
              reason: '$name ${buffer.replaceAll('\n', r'\n')}',
            );
          }
          expect(controller.buffer, source);
        }
      }
    });

    test('a paragraph resolved from its content start records a reference at '
        'the source its text maps to, on its one line (mutation: the map '
        'starts at the block start rather than the content start)', () {
      // A settled prefix ends at offset 100; the quoted paragraph `> b [^u]
      // c` starts there, on line 5, and its text starts at offset 102.
      final ReusableBlockInlineResolver resolver = ReusableBlockInlineResolver(
        const MarkdownOptions(),
      );
      resolver.parseParagraph(
        'b [^u] c',
        const SourceSpan(
          startOffset: 100,
          endOffset: 110,
          startLine: 5,
          endLine: 5,
        ),
        contentStart: 102,
      );
      final List<MarkdownFootnoteReference> found = resolver
          .takeUndefinedFootnoteReferences();
      expect(found.single.label, 'u');
      expect(
        found.single.span,
        const SourceSpan(
          startOffset: 104,
          endOffset: 108,
          startLine: 5,
          endLine: 5,
        ),
      );
    });

    test('a paragraph resolved from its content start is one line (mutation: '
        'the one-line assertion goes)', () {
      final ReusableBlockInlineResolver resolver = ReusableBlockInlineResolver(
        const MarkdownOptions(),
      );
      expect(
        () => resolver.parseParagraph(
          'a\nb [^u] c',
          const SourceSpan(
            startOffset: 100,
            endOffset: 112,
            startLine: 5,
            endLine: 6,
          ),
          contentStart: 102,
        ),
        throwsA(isA<AssertionError>()),
      );
    });

    test('a mapped text of two lines records a reference on its second line '
        'from the source it is given (mutations: the source is not bound; '
        'the reference line is the block start line for multi-line '
        'blocks)', () {
      // The source from offset 100 on holds the quote `> a\nb [^u] c`, on
      // lines 5 and 6, whose text `a\nb [^u] c` starts at offset 102.
      const String source = '> a\nb [^u] c';
      const SourceSpan span = SourceSpan(
        startOffset: 100,
        endOffset: 112,
        startLine: 5,
        endLine: 6,
      );
      final ReusableParagraphInlineResolver resolver =
          ReusableParagraphInlineResolver(const MarkdownOptions());
      resolver.parse(
        'a\nb [^u] c',
        span,
        sourceMap: TextSourceMap(102, null),
        normalizedSource: source,
        sourceBaseOffset: 100,
      );
      final List<MarkdownFootnoteReference> found = resolver
          .takeUndefinedFootnoteReferences();
      expect(found.single.label, 'u');
      expect(
        found.single.span,
        const SourceSpan(
          startOffset: 106,
          endOffset: 110,
          startLine: 6,
          endLine: 6,
        ),
      );
      // Without the source that holds it, such a text is refused.
      expect(
        () => resolver.parse(
          'a\nb [^u] c',
          span,
          sourceMap: TextSourceMap(102, null),
        ),
        throwsA(isA<AssertionError>()),
      );
    });
  });

  group('definition bodies', () {
    const MarkdownEngine engine = MarkdownEngine();

    /// The container presets with definition lists and footnotes on.
    final List<(String, MarkdownOptions)> presets = <(String, MarkdownOptions)>[
      ('extended', const MarkdownOptions.extended()),
      for (final (String name, MarkdownOptions options) in _containerPresets)
        (name, options.copyWith(definitionLists: true, footnotes: true)),
    ];

    test('blocks parsed from a definition body span their own source from '
        'their first unit to their last, and every inline in them is exact '
        '(mutations: the body parse forms offsets as the code block start plus '
        'a body position; a recorder in the body parse copies from the code '
        'block start plus a body position)', () {
      final Map<String, List<String>> rows = <String, List<String>>{
        'Term\n: def\n\n    more *x*\n    line *y*': <String>[
          'dd',
          'ParagraphNode:def\n L2-2',
          'ParagraphNode:more *x*\n    line *y* L4-5',
        ],
        // Every body line holds a quote marker.
        'Term\n: def\n\n    > more *x*\n    > line *y*': <String>[
          'dd',
          'ParagraphNode:def\n L2-2',
          'BlockQuoteNode:> more *x*\n    > line *y* L4-5',
          '.ParagraphNode:> more *x*\n    > line *y* L4-5',
        ],
        'Term\n: def\n\n    > q *z*': <String>[
          'dd',
          'ParagraphNode:def\n L2-2',
          'BlockQuoteNode:> q *z* L4-4',
          '.ParagraphNode:> q *z* L4-4',
        ],
        // A tab ends each line's indentation; the second line keeps one.
        'Term\n: def\n\n\tmore *x*\n\t\tline *y*': <String>[
          'dd',
          'ParagraphNode:def\n L2-2',
          'ParagraphNode:more *x*\n\t\tline *y* L4-5',
        ],
        'Term\n: def\n\n    a *x*\n\n    b *y*\n    - c *z*': <String>[
          'dd',
          'ParagraphNode:def\n L2-2',
          'ParagraphNode:a *x*\n L4-4',
          'ParagraphNode:b *y*\n L6-6',
          'ListNode:- c *z* L7-7',
          '.ListItemNode:- c *z* L7-7',
          '..ParagraphNode:- c *z* L7-7',
        ],
        'Term\n: def\n\n    # h *i*\n    > a\n    b *j*': <String>[
          'dd',
          'ParagraphNode:def\n L2-2',
          'HeadingNode:# h *i*\n L4-4',
          'BlockQuoteNode:> a\n    b *j* L5-6',
          '.ParagraphNode:> a\n    b *j* L5-6',
        ],
      };
      for (final (String name, MarkdownOptions options) in presets) {
        rows.forEach((String source, List<String> want) {
          final MarkdownDocument doc = engine.parse(source, options: options);
          final String why = '$name ${source.replaceAll('\n', r'\n')}';
          expect(
            _definitionBlocks(doc, source, inlines: false),
            want,
            reason: why,
          );
          _expectDocumentExact(doc, source, why);
        });
      }
    });

    test('a table header row in a definition body splits the paragraph above '
        'it at its own source: the paragraph ends after its line and the '
        'table starts at the header row (mutations: the split paragraph ends '
        'at the code block start plus a body position; the table starts at '
        'the code block start plus a body position; a cell start taken as '
        'the body start plus a body position)', () {
      const String source =
          'Term\n: def\n\n    para *p*\n    | a | b |\n    |---|---|\n'
          '    | *c* | d |';
      for (final (String name, MarkdownOptions options) in presets) {
        final MarkdownDocument doc = engine.parse(source, options: options);
        final String why = '$name ${source.replaceAll('\n', r'\n')}';
        expect(_definitionBlocks(doc, source, inlines: false), <String>[
          'dd',
          'ParagraphNode:def\n L2-2',
          'ParagraphNode:para *p*\n L4-4',
          'TableNode:| a | b |\n    |---|---|\n    | *c* | d | L5-7',
        ], reason: why);
        // The term, the paragraphs and the table cells are all exact; the
        // cells map through where they start in the body's source.
        _expectDocumentExact(doc, source, why);
        final TableNode table = doc.blocks
            .whereType<DefinitionListNode>()
            .single
            .groups
            .single
            .definitions
            .single
            .whereType<TableNode>()
            .single;
        expect(
          _sourceSlices(table.rows.single.first.children, source),
          <String>['EmphasisNode:*c*', '.TextNode:c'],
          reason: why,
        );
      }
    });

    test('a code literal, indented or fenced, maps each unit to its source '
        'and the spaces left of a partly consumed tab to that tab, in a quote, '
        'a list item and a definition body (mutations: the spaces recorded as '
        'a copy of the source from the tab; a fenced literal records no '
        'map)', () {
      // Each row: the source, the path of child indexes from the first
      // top-level block to the code block, its literal and how many of its
      // units are spaces left of a tab.
      final List<(String, List<int>, String, int)> rows =
          <(String, List<int>, String, int)>[
            ('>\t\tmore *x*', <int>[0], '  more *x*\n', 2),
            ('>\t\ta\n>\t\tb', <int>[0], '  a\n  b\n', 4),
            ('>\t\ta\n>\n>\t\tb\n', <int>[0], '  a\n\n  b\n', 4),
            ('    a\n\tb\n\n    c', <int>[], 'a\nb\n\nc\n', 0),
            ('- a\n\n\t\t  b\n\t\t  c', <int>[1], '    b\n    c\n', 4),
            // Fenced literals: a quote's tab kept whole, a list item that
            // consumes part of a tab, and a fence indent that ends partway
            // through a tab.
            ('>\t```\n>\t\tb\n>\t```', <int>[0], '\tb\n', 0),
            ('- a\n\n  ```\n\t  b\n  ```', <int>[1], '    b\n', 2),
            ('  ```\n\tb\n  ```', <int>[], '  b\n', 2),
            // A definition body holding a quote: the body parse records the
            // tab through the body's map.
            ('Term\n: def\n\n    >\t\tcode', <int>[1, 0], '  code\n', 2),
          ];
      for (final (String source, List<int> path, String literal, int pads)
          in rows) {
        final String why = source.replaceAll('\n', r'\n');
        RawBlock block = parseBlocks(
          source,
          const MarkdownOptions.extended(),
        ).blocks.first;
        for (final int index in path) {
          block = switch (block) {
            RawBlockQuote(:final List<RawBlock> children) => children[index],
            RawList(:final items) => items.single.children[index],
            RawDefinitionList(:final groups) =>
              groups.single.definitions.single[index],
            _ => throw StateError('$why: no child $index in $block'),
          };
        }
        final RawCodeBlock code = block as RawCodeBlock;
        expect(code.literal, literal, reason: why);
        final TextSourceMap map = recordedTextSourceMap(
          code.span,
          code.textStartRel,
          code.textSegs,
        )!;
        int padded = 0;
        for (int p = 0; p < literal.length; p++) {
          final int start = map.sourceStartOf(p);
          final String at = '$why at $p';
          if (start == source.length) {
            // The line end after the last line, past the end of the source.
            expect(p, literal.length - 1, reason: at);
            continue;
          }
          if (literal[p] == ' ' && source[start] == '\t') {
            padded++;
          } else {
            expect(source[start], literal[p], reason: at);
          }
          expect(map.sourceEndOf(p + 1), start + 1, reason: at);
        }
        expect(padded, pads, reason: why);
      }
    });

    test('a reference in a definition body spans its own source on its own '
        'line (mutation: the reference takes the code block start plus its '
        'body position)', () {
      // Each row: the source and the line its one reference is on.
      final List<(String, int)> rows = <(String, int)>[
        ('Term\n: d\n\n    body [^u]', 4),
        ('Term\n: d\n\n    a\n    body [^u]', 5),
        ('Term\n: d\n\n    > a\n    > body [^u]', 5),
        ('Term\n: d\n\n    > a\n    body [^u]', 5),
        ('Term\n: d\n\n    # h [^u]', 4),
        ('Term\n: d\n\n\ta\n\t\tbody [^u]', 5),
      ];
      for (final (String name, MarkdownOptions options) in presets) {
        for (final (String source, int line) in rows) {
          final MarkdownDocument doc = engine.parse(source, options: options);
          final String why = '$name ${source.replaceAll('\n', r'\n')}';
          final SourceSpan span = doc.undefinedFootnoteReferences.single.span;
          expect(span.startOffset, source.indexOf('[^u]'), reason: why);
          expect(span.endOffset, source.indexOf('[^u]') + 4, reason: why);
          expect(span.startLine, line, reason: why);
          expect(span.endLine, line, reason: why);
        }
      }
    });
  });

  group('definition bodies as blocks', () {
    const MarkdownEngine engine = MarkdownEngine();

    void expectRows(
      Map<String, List<String>> rows, {
      MarkdownOptions options = const MarkdownOptions(),
      bool exact = true,
    }) {
      rows.forEach((String source, List<String> want) {
        final MarkdownDocument doc = engine.parse(source, options: options);
        final String why = source.replaceAll('\n', r'\n');
        expect(
          _definitionBlocks(doc, source, inlines: exact),
          want,
          reason: why,
        );
        if (exact) {
          _expectDocumentExact(doc, source, why);
        }
      });
    }

    test('a list after a definition marker is a list of sibling items, its '
        'four-column continuation lines included (mutations: the body is '
        'inline text; continuation lines keep their indentation, so the '
        'second item nests)', () {
      expectRows(<String, List<String>>{
        'Term\n:   - a list\n    - item': <String>[
          'dd',
          'ListNode:- a list\n    - item L2-3',
          '.ListItemNode:- a list\n L2-2',
          '..ParagraphNode:- a list\n L2-2 [TextNode:a list]',
          '.ListItemNode:- item L3-3',
          '..ParagraphNode:- item L3-3 [TextNode:item]',
        ],
        // Eight columns nest the second item under the first.
        'Term\n:   - a\n        - b': <String>[
          'dd',
          'ListNode:- a\n        - b L2-3',
          '.ListItemNode:- a\n        - b L2-3',
          '..ParagraphNode:- a\n L2-2 [TextNode:a]',
          // A nested block starts at the start of its line in the body.
          '..ListNode:    - b L3-3',
          '...ListItemNode:    - b L3-3',
          '....ParagraphNode:    - b L3-3 [TextNode:b]',
        ],
      });
    });

    test('a body split by a blank line before its indented continuation is '
        'one run of blocks (mutation: the indented continuation parses '
        'apart from the lines on the marker paragraph)', () {
      expectRows(<String, List<String>>{
        'Term\n:   - a\n\n    - b': <String>[
          'dd',
          'ListNode:- a\n\n    - b L2-4',
          '.ListItemNode:- a\n L2-2',
          '..ParagraphNode:- a\n L2-2 [TextNode:a]',
          '.ListItemNode:- b L4-4',
          '..ParagraphNode:- b L4-4 [TextNode:b]',
        ],
      });
      final DefinitionListNode list =
          engine.parse('Term\n:   - a\n\n    - b').blocks.single
              as DefinitionListNode;
      final ListNode items =
          list.groups.single.definitions.single.single as ListNode;
      expect(items.tight, isFalse);
    });

    test('every block of a definition spans its own source and lines, from '
        'its first unit after the marker (mutations: the first line is '
        'trimmed, so seven spaces after the marker give a paragraph; the '
        'body starts on the paragraph first line)', () {
      expectRows(<String, List<String>>{
        'Term\n: a\n: b': <String>[
          'dd',
          'ParagraphNode:a L2-2 [TextNode:a]',
          'dd',
          'ParagraphNode:b L3-3 [TextNode:b]',
        ],
        'Term\n: a *x*\n  more\n: b': <String>[
          'dd',
          'ParagraphNode:a *x*\n  more L2-3 [TextNode:a , EmphasisNode:*x*, '
              '.TextNode:x, SoftBreakNode:\n, TextNode:more]',
          'dd',
          'ParagraphNode:b L4-4 [TextNode:b]',
        ],
        'Term\n: a\n\n: b\n  c': <String>[
          'dd',
          'ParagraphNode:a L2-2 [TextNode:a]',
          'dd',
          'ParagraphNode:b\n  c L4-5 [TextNode:b, SoftBreakNode:\n, '
              'TextNode:c]',
        ],
        'Term\n:   > q\n    > r': <String>[
          'dd',
          'BlockQuoteNode:> q\n    > r L2-3',
          '.ParagraphNode:> q\n    > r L2-3 [TextNode:q, SoftBreakNode:\n, '
              'TextNode:r]',
        ],
        'Term\n:   1. one\n    2. two': <String>[
          'dd',
          'ListNode:1. one\n    2. two L2-3',
          '.ListItemNode:1. one\n L2-2',
          '..ParagraphNode:1. one\n L2-2 [TextNode:one]',
          '.ListItemNode:2. two L3-3',
          '..ParagraphNode:2. two L3-3 [TextNode:two]',
        ],
        'Term\n:   # h *i*\n    para': <String>[
          'dd',
          'HeadingNode:# h *i*\n L2-2',
          'ParagraphNode:para L3-3 [TextNode:para]',
        ],
      });
      // Seven spaces after the marker leave four: an indented code block.
      final MarkdownBlockNode body =
          (engine.parse('Term\n:       x').blocks.single as DefinitionListNode)
              .groups
              .single
              .definitions
              .single
              .single;
      expect(body, isA<CodeBlockNode>());
      expect((body as CodeBlockNode).literal, 'x\n');
      expect(body.span.startLine, 2);
      // An abbreviation definition line the top-level paragraph removed is
      // a source line of the body, which removes it again; the blocks after
      // it keep their own lines.
      expectRows(
        <String, List<String>>{
          'Term\n: a\n*[HTML]: Hyper\n  more HTML\n\n    - x': <String>[
            'dd',
            'ParagraphNode:a\n*[HTML]: Hyper\n  more HTML\n L2-4',
            'ListNode:- x L6-6',
            '.ListItemNode:- x L6-6',
            '..ParagraphNode:- x L6-6',
          ],
        },
        options: const MarkdownOptions.extended(),
        exact: false,
      );
      final MarkdownDocument abbreviated = engine.parse(
        'Term\n: a\n*[HTML]: Hyper\n  more HTML',
        options: const MarkdownOptions.extended(),
      );
      expect(abbreviated.abbreviations, <String, String>{'HTML': 'Hyper'});
      expect(
        (abbreviated.blocks.single as DefinitionListNode)
            .groups
            .single
            .definitions
            .single
            .single
            .toPlainText(),
        'a\nmore HTML',
      );
    });

    test('an empty body holds one empty paragraph at the end of its marker, '
        'and draws an empty dd (mutation: the definition holds no block)', () {
      expectRows(<String, List<String>>{
        'Term\n:': <String>['dd', 'ParagraphNode: L2-2'],
        'Term\n:\n: b': <String>[
          'dd',
          'ParagraphNode: L2-2',
          'dd',
          'ParagraphNode:b L3-3',
        ],
      }, exact: false);
      final MarkdownDocument doc = engine.parse('Term\n:\n: b');
      final ParagraphNode empty =
          (doc.blocks.single as DefinitionListNode)
                  .groups
                  .single
                  .definitions
                  .first
                  .single
              as ParagraphNode;
      expect(empty.span.startOffset, 'Term\n:'.length);
      expect(empty.span.endOffset, 'Term\n:'.length);
      expect(
        doc.toHtml(),
        '<dl>\n<dt>Term</dt>\n<dd></dd>\n<dd>b</dd>\n</dl>\n',
      );
    });

    test('a definition the block budget refuses is dropped with its line and '
        'the indented code after it, and the definition before it keeps only '
        'its own line (mutation: an indented block after a refused definition '
        'extends the definition before it)', () {
      const String source = 'Term\n: a\n: b\n\n    code';
      const MarkdownOptions options = MarkdownOptions(
        budgets: MarkdownBudgets(maxBlocks: 2),
      );
      final MarkdownDocument doc = engine.parse(source, options: options);
      expect(hasDocumentHitBudget(doc), isTrue);
      expect(_definitionBlocks(doc, source), <String>[
        'dd',
        'ParagraphNode:a L2-2 [TextNode:a]',
      ]);
      expect(
        doc.toHtml(),
        '<dl>\n<dt>Term</dt>\n<dd>a</dd>\n</dl>\n'
        '<p class="markdown-omitted">… the rest of the document is omitted</p>\n',
      );
    });
  });

  group('fast paths in mapped texts', () {
    const MarkdownEngine engine = MarkdownEngine();

    // Each row: a heading, a task item or a quoted paragraph whose text
    // starts after its block's start, resolved by the plain path or a
    // backtick path: a one-run text maps from its own start, a text of more
    // than one run through its segment table.
    final Map<String, List<String>> rows = <String, List<String>>{
      '# a `c` b': <String>['TextNode:a ', 'CodeSpanNode:`c`', 'TextNode: b'],
      '# `c`': <String>['CodeSpanNode:`c`'],
      '# a `c` b `d` e': <String>[
        'TextNode:a ',
        'CodeSpanNode:`c`',
        'TextNode: b ',
        'CodeSpanNode:`d`',
        'TextNode: e',
      ],
      '- [ ] a `c` b': <String>[
        'TextNode:a ',
        'CodeSpanNode:`c`',
        'TextNode: b',
      ],
      '- [ ] `c` and `d`': <String>[
        'CodeSpanNode:`c`',
        'TextNode: and ',
        'CodeSpanNode:`d`',
      ],
      '> a `c`\n> b `d` e': <String>[
        'TextNode:a ',
        'CodeSpanNode:`c`',
        'SoftBreakNode:\n',
        'TextNode:b ',
        'CodeSpanNode:`d`',
        'TextNode: e',
      ],
      '> plain\n> text': <String>[
        'TextNode:plain',
        'SoftBreakNode:\n',
        'TextNode:text',
      ],
    };

    for (final (String name, MarkdownOptions options) in _containerPresets) {
      test('$name: every span of a text the plain or a backtick path '
          'resolves slices its own source (mutations: the backtick paths map '
          'a one-run text from the block start; the plain path keeps the '
          'block span)', () {
        rows.forEach((String source, List<String> expected) {
          final MarkdownDocument doc = engine.parse(source, options: options);
          final String why = '$name ${source.replaceAll('\n', r'\n')}';
          expect(_documentSlices(doc, source), expected, reason: why);
        });
      });
    }
  });

  group('mapped spans out of text order', () {
    const MarkdownEngine engine = MarkdownEngine();

    /// Each undefined reference of [doc]: its label, the slice of [source]
    /// its span covers, its start offset and its lines.
    List<String> refs(MarkdownDocument doc, String source) => <String>[
      for (final MarkdownFootnoteReference r in doc.undefinedFootnoteReferences)
        '${r.label} '
            '${source.substring(r.span.startOffset, r.span.endOffset)} '
            '@${r.span.startOffset} '
            'L${r.span.startLine}-${r.span.endLine}',
    ];

    // Each row: a paragraph of more than one source run in a quote or a list
    // item, whose emphasis, strong, link or code span closes on a later line
    // than it opens, so its span starts in a segment before the segment of
    // the span made just before it; then the text after it, and the
    // references in it, map from their own segments again.
    final Map<String, (List<String>, List<String>)> rows =
        <String, (List<String>, List<String>)>{
          '> a *b\n> c* d': (
            <String>[
              'TextNode:a ',
              'EmphasisNode:*b\n> c*',
              '.TextNode:b',
              '.SoftBreakNode:\n',
              '.TextNode:c',
              'TextNode: d',
            ],
            <String>[],
          ),
          '> a **b\n> c\n> d** e *f*': (
            <String>[
              'TextNode:a ',
              'StrongNode:**b\n> c\n> d**',
              '.TextNode:b',
              '.SoftBreakNode:\n',
              '.TextNode:c',
              '.SoftBreakNode:\n',
              '.TextNode:d',
              'TextNode: e ',
              'EmphasisNode:*f*',
              '.TextNode:f',
            ],
            <String>[],
          ),
          '- [a\n  b](u) c *d*': (
            <String>[
              'LinkNode:[a\n  b](u)',
              '.TextNode:a',
              '.SoftBreakNode:\n',
              '.TextNode:b',
              'TextNode: c ',
              'EmphasisNode:*d*',
              '.TextNode:d',
            ],
            <String>[],
          ),
          '- x `a\n  b` y': (
            <String>['TextNode:x ', 'CodeSpanNode:`a\n  b`', 'TextNode: y'],
            <String>[],
          ),
          '> *a\n> b* [^1] *c\n> d* [^u] e\n\n[^1]: n': (
            <String>[
              'EmphasisNode:*a\n> b*',
              '.TextNode:a',
              '.SoftBreakNode:\n',
              '.TextNode:b',
              'TextNode: ',
              'FootnoteRefNode:[^1]',
              'TextNode: ',
              'EmphasisNode:*c\n> d*',
              '.TextNode:c',
              '.SoftBreakNode:\n',
              '.TextNode:d',
              'TextNode: [^u] e',
              'TextNode:n',
            ],
            <String>['u [^u] @23 L3-3'],
          ),
          '> [a\n> *b*\n> c](u) [^v] d': (
            <String>[
              'LinkNode:[a\n> *b*\n> c](u)',
              '.TextNode:a',
              '.SoftBreakNode:\n',
              '.EmphasisNode:*b*',
              '..TextNode:b',
              '.SoftBreakNode:\n',
              '.TextNode:c',
              'TextNode: [^v] d',
            ],
            <String>['v [^v] @19 L3-3'],
          ),
          '- a *b [c\n  d](u)\n  e* f [^w]': (
            <String>[
              'TextNode:a ',
              'EmphasisNode:*b [c\n  d](u)\n  e*',
              '.TextNode:b ',
              '.LinkNode:[c\n  d](u)',
              '..TextNode:c',
              '..SoftBreakNode:\n',
              '..TextNode:d',
              '.SoftBreakNode:\n',
              '.TextNode:e',
              'TextNode: f [^w]',
            ],
            <String>['w [^w] @25 L3-3'],
          ),
          '> a\nb *c\nd* e [^u]': (
            <String>[
              'TextNode:a',
              'SoftBreakNode:\n',
              'TextNode:b ',
              'EmphasisNode:*c\nd*',
              '.TextNode:c',
              '.SoftBreakNode:\n',
              '.TextNode:d',
              'TextNode: e [^u]',
            ],
            <String>['u [^u] @14 L3-3'],
          ),
        };

    for (final (String name, MarkdownOptions options) in _containerPresets) {
      test('$name: a span that starts in a segment before the one the span '
          'made before it maps from its own segment, and the spans and '
          'references after it from theirs (mutation: a lookup before the '
          "cursor's segment walks forward from the cursor)", () {
        rows.forEach((String source, (List<String>, List<String>) expected) {
          final MarkdownDocument doc = engine.parse(source, options: options);
          final String why = '$name ${source.replaceAll('\n', r'\n')}';
          expect(_documentSlices(doc, source), expected.$1, reason: why);
          expect(refs(doc, source), expected.$2, reason: why);
        });
      });
    }
  });

  group('mapped spans across copy segments', () {
    const MarkdownEngine engine = MarkdownEngine();

    // Each row: a paragraph in a quote or a list item, read with the token
    // budget given, whose first span starts in its first copy segment and
    // ends one unit into the next segment, which starts at a source offset
    // that does not follow the first segment's end: tab pads and container
    // prefixes lie between them. The span's end maps from that next segment.
    final Map<String, (int?, List<String>)> rows =
        <String, (int?, List<String>)>{
          '>\ta\tb `c`\n>\t\td': (0, <String>['TextNode:a\tb `c`\n>\t\td']),
          '- \ta `b`\n\t c': (0, <String>['TextNode:a `b`\n\t c']),
          '> ab\n> c': (0, <String>['TextNode:ab\n> c']),
          '> `a\n> `': (null, <String>['CodeSpanNode:`a\n> `']),
          '- `a\n  `': (null, <String>['CodeSpanNode:`a\n  `']),
        };

    for (final (String name, MarkdownOptions options) in _containerPresets) {
      test('$name: a span from one copy segment to the first unit of the '
          'next ends where that unit does in the source (mutation: a range '
          "ending one unit past the cursor's copy segment maps by that "
          "segment's shift)", () {
        rows.forEach((String source, (int?, List<String>) row) {
          final int? maxTokens = row.$1;
          final MarkdownOptions effective = maxTokens == null
              ? options
              : options.copyWith(
                  budgets: options.budgets.copyWith(maxTokens: maxTokens),
                );
          final MarkdownDocument doc = engine.parse(source, options: effective);
          final String why =
              '$name ${source.replaceAll('\n', r'\n').replaceAll('\t', r'\t')}';
          expect(_documentSlices(doc, source), row.$2, reason: why);
        });
      });
    }
  });

  group('bounds of mapped spans', () {
    const MarkdownEngine engine = MarkdownEngine();

    String quoted(int lines) =>
        List<String>.generate(lines, (int i) => '> w$i *e* x').join('\n');

    // Each lazy line continues the quoted line before it, so the paragraph
    // holds one source run per quoted line and binds a segment table.
    String lazy(int lines) => List<String>.generate(
      lines,
      (int i) => i.isEven ? '> w$i *e* x' : 'w$i *e* x',
    ).join('\n');

    final Map<String, String Function(int)> fixtures =
        <String, String Function(int)>{'quoted': quoted, 'lazy': lazy};

    test(
      '20,000-line quoted and lazy paragraphs take fewer segment lookup '
      'steps than mapped spans (mutation: segment lookup by linear scan)',
      () {
        const int lines = 20000;
        fixtures.forEach((String name, String Function(int) build) {
          final String source = build(lines);
          final (
            (MarkdownDocument doc, int mapped),
            int steps,
          ) = countMappedSpanSteps(
            () => countMappedSpans(() => engine.parse(source)),
          );
          final ParagraphNode para =
              (doc.blocks.single as BlockQuoteNode).children.single
                  as ParagraphNode;
          expect(
            para.children.length,
            greaterThan(4 * lines - 2),
            reason: name,
          );
          expect(
            mapped,
            greaterThanOrEqualTo(para.children.length),
            reason: name,
          );
          // A paragraph with one source run maps without a lookup step; the
          // spans a scan makes near the one before them take a step or none.
          expect(steps, greaterThan(0), reason: name);
          expect(steps, lessThan(mapped), reason: name);
          final List<MarkdownInlineNode> tail = para.children.sublist(
            para.children.length - 3,
          );
          expect(_sourceSlices(tail, source), <String>[
            'TextNode:w19999 ',
            'EmphasisNode:*e*',
            '.TextNode:e',
            'TextNode: x',
          ], reason: name);
        });
      },
    );

    test('quoted and lazy paragraphs of 20,000 lines map at most 2.5 times '
        'the spans and search steps of their 10,000-line halves (mutation: '
        'segment lookup by linear scan)', () {
      fixtures.forEach((String name, String Function(int) build) {
        // The mapped spans and the search steps over the parse, at a size
        // and at its double, compared as work counts rather than wall-clock
        // times.
        (int, int) work(int lines) {
          final String source = build(lines);
          final (
            (MarkdownDocument _, int mapped),
            int steps,
          ) = countMappedSpanSteps(
            () => countMappedSpans(() => engine.parse(source)),
          );
          return (mapped, steps);
        }

        final (int mappedHalf, int stepsHalf) = work(10000);
        final (int mappedFull, int stepsFull) = work(20000);
        final String why =
            '$name: 10,000 lines $mappedHalf spans $stepsHalf steps, '
            '20,000 lines $mappedFull spans $stepsFull steps';
        expect(stepsHalf, greaterThan(0), reason: why);
        // Linear work doubles the spans, and a binary search adds one step
        // per span for the double: about 2.1 times the steps. A lookup that
        // scans the segments takes four times the steps for the double.
        expect(mappedFull, lessThanOrEqualTo(2 * mappedHalf + 2), reason: why);
        expect(stepsFull, lessThanOrEqualTo(2.5 * stepsHalf), reason: why);
      });
    });
  });

  group('HTML blocks in containers', () {
    test('an image in an HTML block in a quote or list item spans its own '
        'start tag, and the converted block holding it maps through the '
        'literal (mutations: the converter adds a literal offset to the block '
        'start; a tab pad recorded as a copy)', () {
      // Each row: the source, the image's source and the source of the
      // converted block that holds it. The adding mutation reddens the rows
      // whose prefixes differ in length from what the literal keeps of them
      // (the first, second and fourth); the copy mutation reddens the last,
      // whose holder ends on the spaces left of the second line's tab.
      final List<(String, String, String)> rows = <(String, String, String)>[
        (
          '> <div>\n> a <img src="i.png" alt="P">\n> </div>',
          '<img src="i.png" alt="P">',
          '\n> a <img src="i.png" alt="P">',
        ),
        (
          '- <div>\n  <img src="i.png">\n  </div>',
          '<img src="i.png">',
          '<img src="i.png">',
        ),
        (
          '>\t<div><img src="i.png"></div>',
          '<img src="i.png">',
          '<img src="i.png">',
        ),
        // At the end of input with no final line end.
        (
          '> <div><img src="i.png"></div>',
          '<img src="i.png">',
          '<img src="i.png">',
        ),
        (
          '>\t<div><img src="i.png"> b\n>\t</div>',
          '<img src="i.png">',
          '<img src="i.png"> b\n>\t',
        ),
      ];
      for (final (String source, String image, String holder) in rows) {
        final String why = source
            .replaceAll('\n', r'\n')
            .replaceAll('\t', r'\t');
        final MarkdownDocument doc = const MarkdownEngine().parse(
          source,
          options: const MarkdownOptions.github(),
        );
        final HtmlBlockNode block = _firstHtmlBlock(doc.blocks)!;
        final (ImageNode, MarkdownBlockNode)? found = _imageAndHolder(
          block.resolvedBlocks,
        );
        expect(found, isNotNull, reason: why);
        final (ImageNode img, MarkdownBlockNode held) = found!;
        expect(_sliceOf(source, img.span), image, reason: '$why: image');
        expect(_sliceOf(source, held.span), holder, reason: '$why: holder');
        expect(img.span.endOffset, lessThanOrEqualTo(block.span.endOffset));
      }
    });

    test(
      'a converted block that ends at a line end in a quote or list item '
      'ends right after that line end, not after the next line\'s prefix '
      '(mutation: the converter maps a range\'s end with the start rule)',
      () {
        // Each row: the source and the source of the first converted
        // paragraph. Each paragraph's last unit is a literal line end, whose
        // end the end rule puts after its own source line end and the start
        // rule after the prefix of the line that follows.
        final List<(String, String)> rows = <(String, String)>[
          (
            '> <div>\n> a\n> <img src="i.png">\n> b\n> </div>',
            '\n> a\n> <img src="i.png">\n> b\n',
          ),
          ('> <div align="center">\n> x\n> </div>', '\n> x\n'),
          ('- <div>\n  x\n  </div>\n', '\n  x\n'),
        ];
        for (final (String source, String paragraph) in rows) {
          final String why = source.replaceAll('\n', r'\n');
          final MarkdownDocument doc = const MarkdownEngine().parse(
            source,
            options: const MarkdownOptions.github(),
          );
          final ParagraphNode? held = _firstParagraph(
            _firstHtmlBlock(doc.blocks)!.resolvedBlocks,
          );
          expect(held, isNotNull, reason: why);
          expect(_sliceOf(source, held!.span), paragraph, reason: why);
        }
      },
    );

    test('an HTML literal maps each unit to its source and the spaces left of '
        'a partly consumed tab to that tab, in a quote, a list item and a '
        'definition body, and its added final line end to the source end '
        '(mutations: the spaces recorded as a copy of the source from the '
        'tab; the map built with no identity start; the added line end left '
        'unmapped, so it extends the last line\'s map)', () {
      // Each row: the source, the path of child indexes from the first
      // top-level block to the HTML block, its literal and how many of its
      // units are spaces left of a tab.
      final List<(String, List<int>, String, int)>
      rows = <(String, List<int>, String, int)>[
        (
          '> <div>\n> a <img src="i.png" alt="P">\n> </div>',
          <int>[0],
          '<div>\na <img src="i.png" alt="P">\n</div>\n',
          0,
        ),
        (
          '- <div>\n  <img src="i.png">\n  </div>',
          <int>[0],
          '<div>\n<img src="i.png">\n</div>\n',
          0,
        ),
        (
          '>\t<div><img src="i.png"></div>',
          <int>[0],
          '  <div><img src="i.png"></div>\n',
          2,
        ),
        (
          '>\t<div>\n>\t\t<img src="i.png">\n>\t</div>\n',
          <int>[0],
          '  <div>\n  \t<img src="i.png">\n  </div>\n',
          6,
        ),
        // One source run that starts after the block's span start.
        (
          '> <div><img src="i.png"></div>',
          <int>[0],
          '<div><img src="i.png"></div>\n',
          0,
        ),
        ('> <div>\n> x\n', <int>[0], '<div>\nx\n', 0),
        // A last line that is empty or only a tab's spaces, at the end of
        // input: the added line end maps to the source end, not into the
        // line's tab.
        ('- <pre>\n\t', <int>[0], '<pre>\n\n', 0),
        ('> <pre>\n>\t', <int>[0], '<pre>\n  \n', 2),
        ('> <!--\n> x\n>\t', <int>[0], '<!--\nx\n  \n', 2),
        // A definition body: the body parse records the block through
        // the body's map.
        ('Term\n: def\n\n    > <div>\n    > x', <int>[1, 0], '<div>\nx\n', 0),
      ];
      for (final (String source, List<int> path, String literal, int pads)
          in rows) {
        final String why = source
            .replaceAll('\n', r'\n')
            .replaceAll('\t', r'\t');
        RawBlock block = parseBlocks(
          source,
          const MarkdownOptions.extended(),
        ).blocks.first;
        for (final int index in path) {
          block = switch (block) {
            RawBlockQuote(:final List<RawBlock> children) => children[index],
            RawList(:final items) => items.single.children[index],
            RawDefinitionList(:final groups) =>
              groups.single.definitions.single[index],
            _ => throw StateError('$why: no child $index in $block'),
          };
        }
        final RawHtmlBlock html = block as RawHtmlBlock;
        expect(html.literal, literal, reason: why);
        expect(html.literalMap, isNotNull, reason: why);
        final TextSourceMap map = TextSourceMap(
          html.span.startOffset,
          html.literalMap,
        );
        int padded = 0;
        for (int p = 0; p < literal.length; p++) {
          final int start = map.sourceStartOf(p);
          final String at = '$why at $p';
          if (start == source.length) {
            // The line end the literal adds after a last line that has none.
            expect(p, literal.length - 1, reason: at);
            continue;
          }
          if (literal[p] == ' ' && source[start] == '\t') {
            padded++;
          } else {
            expect(source[start], literal[p], reason: at);
          }
          expect(map.sourceEndOf(p + 1), start + 1, reason: at);
        }
        expect(padded, pads, reason: why);
        if (!source.endsWith('\n')) {
          expect(
            map.sourceStartOf(literal.length - 1),
            source.length,
            reason: '$why: the added line end',
          );
        }
      }
    });

    test('a transient resolution maps the converted block holding an image '
        "through the block's literal map (mutation: the conversion drops the "
        'map)', () {
      // Each row: the source and the source of the converted block holding
      // the image. Under these options the converter gives the image no
      // span of its own.
      final List<(String, String)> rows = <(String, String)>[
        (
          '> <div>\n> a <img src="i.png" alt="P">\n> </div>',
          '\n> a <img src="i.png" alt="P">',
        ),
        ('- <div>\n  <img src="i.png">\n  </div>', '<img src="i.png">'),
        ('> <div><img src="i.png"></div>', '<img src="i.png">'),
        ('>\t<div><img src="i.png"> b\n>\t</div>', '<img src="i.png"> b\n>\t'),
      ];
      for (final (String source, String holder) in rows) {
        final String why = source
            .replaceAll('\n', r'\n')
            .replaceAll('\t', r'\t');
        const MarkdownOptions options = MarkdownOptions();
        final MarkdownDocument doc = const MarkdownEngine().parse(
          source,
          options: options,
        );
        final HtmlBlockNode block = _firstHtmlBlock(doc.blocks)!;
        final List<MarkdownBlockNode> converted =
            resolveHtmlBlockFragmentTransient(
              block,
              options: options,
              trackSpans: true,
            ).blocks;
        final (ImageNode, MarkdownBlockNode)? found = _imageAndHolder(
          converted,
        );
        expect(found, isNotNull, reason: why);
        expect(_sliceOf(source, found!.$2.span), holder, reason: why);
      }
    });

    test('resolvedBlocks gives every node built from an HTML block the '
        'source of its element or text under either resolveHtml value, in a '
        'container and after an incremental shift (mutations: the lazy '
        'resolution converts at SourceSpan.zero; a shifted copy reads the '
        'memo unshifted)', () {
      // Each row: the source, then its `<div>` and the paragraph inside it.
      final List<(String, String, String)> rows = <(String, String, String)>[
        (
          '<div>a <b>y</b>\n<img src="i.png" alt="P"></div>\n',
          '<div>a <b>y</b>\n<img src="i.png" alt="P"></div>',
          'a <b>y</b>\n<img src="i.png" alt="P">',
        ),
        (
          '> <div>a <b>y</b>\n> <img src="i.png" alt="P"></div>\n',
          '<div>a <b>y</b>\n> <img src="i.png" alt="P"></div>',
          'a <b>y</b>\n> <img src="i.png" alt="P">',
        ),
      ];
      const MarkdownEngine engine = MarkdownEngine();
      const IncrementalMarkdownParser incremental = IncrementalMarkdownParser();
      for (final bool resolveHtml in <bool>[false, true]) {
        final MarkdownOptions options = MarkdownOptions(
          resolveHtml: resolveHtml,
        );
        for (final (String source, String div, String paragraph) in rows) {
          final String why =
              '${source.replaceAll('\n', r'\n')}, resolveHtml: $resolveHtml';
          final String paragraphSlices =
              '[TextNode:a , StrongNode:<b>y</b>, .TextNode:y, TextNode:\n, '
              'ImageNode:<img src="i.png" alt="P">]';
          // Under `resolveHtml` the `<div>` is an aligned block holding the
          // paragraph; without it the paragraph stands alone.
          final List<String> expected = resolveHtml
              ? <String>[
                  'AlignedBlockNode:$div',
                  '.ParagraphNode:$paragraph $paragraphSlices',
                ]
              : <String>['ParagraphNode:$paragraph $paragraphSlices'];
          final MarkdownDocument doc = engine.parse(source, options: options);
          final HtmlBlockNode html = _firstHtmlBlock(doc.blocks)!;
          expect(
            _resolvedSlices(html.resolvedBlocks, source),
            expected,
            reason: why,
          );
          // An edit before the block shifts it after its children were read;
          // the shifted copy's children span what a fresh parse's do and
          // equal those rendered text converts the shifted copy into.
          final String edited = 'Lead text\n\n$source';
          final HtmlBlockNode shifted = _firstHtmlBlock(
            incremental
                .parseIncremental(edited, previousDocument: doc)
                .document
                .blocks,
          )!;
          final HtmlBlockNode fresh = _firstHtmlBlock(
            engine.parse(edited, options: options).blocks,
          )!;
          expect(shifted.span, isNot(html.span), reason: why);
          expect(
            _resolvedSlices(shifted.resolvedBlocks, edited),
            expected,
            reason: '$why: shifted',
          );
          expect(
            _resolvedSlices(fresh.resolvedBlocks, edited),
            expected,
            reason: '$why: fresh',
          );
          expect(
            shifted.resolvedBlocks,
            resolveHtmlBlockFragmentTransient(
              shifted,
              options: options,
              trackSpans: true,
            ).blocks,
            reason: '$why: shifted',
          );
        }
      }
    });

    test('rendered text of an HTML block with no attached fragment maps the '
        'image it resolves through the block\'s literal map (mutation: the '
        'rendered-text resolution passes no map)', () {
      const MarkdownOptions options = MarkdownOptions.github();
      final List<String> rows = <String>[
        '> <div>\n> a <img src="i.png" alt="P">\n> </div>',
        '- <div>\n  <img src="i.png" alt="P">\n  </div>',
        '>\t<div><img src="i.png" alt="P"></div>',
        '> <div><img src="i.png" alt="P"></div>',
      ];
      for (final String source in rows) {
        final String why = source
            .replaceAll('\n', r'\n')
            .replaceAll('\t', r'\t');
        final HtmlBlockNode parsed = _firstHtmlBlock(
          const MarkdownEngine().parse(source, options: options).blocks,
        )!;
        // The parsed block with its fragment left off, so rendered text
        // resolves the literal itself, with spans.
        final HtmlBlockNode bare = createFrozenHtmlBlockNode(
          blockId: parsed.blockId,
          literal: parsed.literal,
          span: parsed.span,
          literalMap: htmlBlockLiteralMapOf(parsed),
          options: options,
        );
        expect(rawPreResolvedHtmlFragment(bare), isNull, reason: why);
        final MarkdownRenderedText text = buildRenderedText(
          bare,
          rules: renderedTextRulesOf(options),
        );
        final MarkdownRenderedSpan slice = text.spans.firstWhere(
          (MarkdownRenderedSpan s) => s.inline is ImageNode,
        );
        expect(
          _sliceOf(source, slice.inline!.span),
          '<img src="i.png" alt="P">',
          reason: why,
        );
      }
    });

    test('a top-level HTML block keeps its spans and records no map, its '
        'literal being the source run from its span start (mutation: the map '
        'builder\'s identity start ignored, so a run from the span start '
        'records a one-segment table)', () {
      // Each row: the source and the image's offsets.
      final List<(String, int, int)> rows = <(String, int, int)>[
        ('<div>\n<img src="i.png">\n</div>', 6, 23),
        // The literal keeps the indentation, so it starts at the span start.
        ('  <div><img src="i.png"></div>', 7, 24),
      ];
      for (final (String source, int start, int end) in rows) {
        final MarkdownDocument doc = const MarkdownEngine().parse(
          source,
          options: const MarkdownOptions.github(),
        );
        final HtmlBlockNode block = doc.blocks.single as HtmlBlockNode;
        expect(htmlBlockLiteralMapOf(block), isNull, reason: source);
        final (ImageNode img, MarkdownBlockNode _) = _imageAndHolder(
          block.resolvedBlocks,
        )!;
        expect(img.span.startOffset, start, reason: source);
        expect(img.span.endOffset, end, reason: source);
      }
    });

    test('HTML blocks that differ only in their literal maps are unequal and '
        'hash alike (mutation: the map left out of ==)', () {
      const SourceSpan span = SourceSpan(
        startOffset: 0,
        endOffset: 30,
        startLine: 1,
        endLine: 1,
      );
      HtmlBlockNode node(Int32List? map) => createFrozenHtmlBlockNode(
        blockId: 'b0',
        literal: '<div><img src="i.png"></div>\n',
        span: span,
        literalMap: map,
      );
      final HtmlBlockNode identity = node(null);
      final HtmlBlockNode quoted = node(Int32List.fromList(<int>[0, 2]));
      final HtmlBlockNode padded = node(Int32List.fromList(<int>[0, 1]));
      expect(quoted == identity, isFalse);
      expect(identity == quoted, isFalse);
      expect(quoted == padded, isFalse);
      expect(quoted == node(Int32List.fromList(<int>[0, 2])), isTrue);
      expect(quoted.hashCode, identity.hashCode);
      expect(quoted.contentHash, identity.contentHash);
      expect(quoted.hashCode, padded.hashCode);
      expect(quoted.contentHash, padded.contentHash);
    });

    test('a parsed HTML block copied to a new block id or shifted keeps its '
        'literal, literal map and fragment (mutation: the copy drops the '
        'map)', () {
      const String source = '> <div><img src="i.png"></div>';
      final MarkdownDocument doc = const MarkdownEngine().parse(
        source,
        options: const MarkdownOptions.github(),
      );
      final HtmlBlockNode node = _firstHtmlBlock(doc.blocks)!;
      final Int32List? map = htmlBlockLiteralMapOf(node);
      expect(map, isNotNull);
      final HtmlBlockNode rebound = rebindFrozenHtmlBlock(
        node,
        blockId: 'b9',
        contentIdentity: node.contentIdentity,
      );
      expect(rebound.blockId, 'b9');
      expect(rebound.literal, node.literal);
      expect(rebound.span, node.span);
      expect(htmlBlockLiteralMapOf(rebound), same(map));
      expect(
        rawPreResolvedHtmlFragment(rebound),
        same(rawPreResolvedHtmlFragment(node)),
      );
      final HtmlBlockNode shifted = node.shiftSpan(5, 1);
      expect(htmlBlockLiteralMapOf(shifted), same(map));
      final (ImageNode img, MarkdownBlockNode _) = _imageAndHolder(
        shifted.resolvedBlocks,
      )!;
      expect(img.span.startOffset, 7 + 5);
    });
  });

  group('HTML sub-blocks and tag bodies', () {
    // With `resolveHtml` off the block parser folds HTML containers at the
    // top level and in a definition body, whose literals have the body's
    // indentation removed, and reads a summary or a caption as Markdown.
    // With it on the document stream's fold reads them as HTML5 does, and a
    // summary or a caption is the HTML text GitHub draws.
    final MarkdownOptions engineTags = const MarkdownOptions.github().copyWith(
      htmlTagSet: MarkdownHtmlTagSet.engine,
    );

    test('an HTML block split around a figure tag gives each piece the span '
        'of its own source and a literal map that reproduces its literal '
        '(mutation: a split forms a piece\'s span as the parent\'s start plus '
        'a literal offset)', () {
      // The block parser splits an HTML block around a figure with
      // `resolveHtml` off, at the top level and in a definition body, whose
      // literals have the body's indentation removed; with it on, the
      // document stream's fold reads the figure. Each row: the source, the
      // options, the type of the container the split builds and its
      // source, and the source of every HTML block in document order. The
      // adding mutation reddens, at the line-range split, the
      // caption-first, trailing-block and caption-line rows and the row
      // whose later `<figcaption>` shares the caption's line (the piece
      // from that caption's start); at the figure opener, the
      // opener-content row; at the content before an inline figure close,
      // the close-on-content rows. The close-on-content rows whose close
      // line is indented (by spaces, by a tab, and at the top level, where
      // the piece records a map) drop that indentation from the piece's
      // literal; mapping the piece's literal straight through the dropped
      // indentation reddens them.
      const MarkdownOptions extended = MarkdownOptions.extended();
      final List<(String, MarkdownOptions, Type, String, List<String>)> rows =
          <(String, MarkdownOptions, Type, String, List<String>)>[
            (
              'Term\n: def\n\n    <figure><img src="i.png">\n\n    </figure>',
              extended,
              FigureBlockNode,
              '<figure><img src="i.png">\n\n    </figure>',
              <String>['<img src="i.png">\n'],
            ),
            (
              'Term\n: def\n\n    <figure>\n    <p>a</p>\n'
                  '       <img src="i.png"></figure>',
              extended,
              FigureBlockNode,
              '<figure>\n    <p>a</p>\n       <img src="i.png"></figure>',
              <String>['<p>a</p>\n       <img src="i.png">'],
            ),
            (
              'Term\n: def\n\n    <figure>\n    <p>a</p>\n'
                  '    \t<img src="i.png"></figure>',
              extended,
              FigureBlockNode,
              '<figure>\n    <p>a</p>\n    \t<img src="i.png"></figure>',
              <String>['<p>a</p>\n    \t<img src="i.png">'],
            ),
            (
              '<figure>\n<p>a</p>\n   <img src="i.png"></figure>',
              extended,
              FigureBlockNode,
              '<figure>\n<p>a</p>\n   <img src="i.png"></figure>',
              <String>['<p>a</p>\n   <img src="i.png">'],
            ),
            (
              'Term\n: def\n\n    <figure>\n    <img src="i.png">\n'
                  '    </figure>\n    <p>t</p>',
              extended,
              FigureBlockNode,
              '<figure>\n    <img src="i.png">\n    </figure>\n',
              <String>['<img src="i.png">\n', '<p>t</p>'],
            ),
            (
              'Term\n: def\n\n    <figure>\n    <figcaption>c</figcaption> '
                  '<figcaption>d</figcaption>\n    <img src="i.png">\n'
                  '    </figure>',
              extended,
              FigureBlockNode,
              '<figure>\n    <figcaption>c</figcaption> '
                  '<figcaption>d</figcaption>\n    <img src="i.png">\n'
                  '    </figure>',
              <String>['<figcaption>d</figcaption>\n', '<img src="i.png">\n'],
            ),
            (
              'Term\n: def\n\n    <figure>\n    <img src="i.png">\n'
                  '    <figcaption>c</figcaption><figcaption>d</figcaption>\n'
                  '    </figure>',
              extended,
              FigureBlockNode,
              '<figure>\n    <img src="i.png">\n'
                  '    <figcaption>c</figcaption><figcaption>d</figcaption>\n'
                  '    </figure>',
              <String>['<img src="i.png">\n', '<figcaption>d</figcaption>\n'],
            ),
            (
              'Term\n: def\n\n    <figure>\n    <figcaption>c</figcaption>\n'
                  '    <img src="i.png">\n    </figure>',
              extended,
              FigureBlockNode,
              '<figure>\n    <figcaption>c</figcaption>\n'
                  '    <img src="i.png">\n    </figure>',
              <String>['<img src="i.png">\n'],
            ),
            (
              'Term\n: def\n\n    <figure>\n    <p>a</p>\n'
                  '    <img src="i.png"></figure>',
              extended,
              FigureBlockNode,
              '<figure>\n    <p>a</p>\n    <img src="i.png"></figure>',
              <String>['<p>a</p>\n    <img src="i.png">'],
            ),
          ];
      for (final (
            String source,
            MarkdownOptions options,
            Type container,
            String containerSource,
            List<String> pieces,
          )
          in rows) {
        final String why = source.replaceAll('\n', r'\n');
        final List<MarkdownBlockNode> blocks = _allBlocks(
          const MarkdownEngine().parse(source, options: options).blocks,
        );
        // The split happened: the container it builds exists.
        final List<MarkdownBlockNode> containers = <MarkdownBlockNode>[
          for (final MarkdownBlockNode b in blocks)
            if (b.runtimeType == container) b,
        ];
        expect(containers, hasLength(1), reason: why);
        expect(
          _sliceOf(source, containers.single.span),
          containerSource,
          reason: '$why: container',
        );
        final List<HtmlBlockNode> html = <HtmlBlockNode>[
          for (final MarkdownBlockNode b in blocks)
            if (b is HtmlBlockNode) b,
        ];
        expect(
          <String>[
            for (final HtmlBlockNode b in html) _sliceOf(source, b.span),
          ],
          pieces,
          reason: why,
        );
        for (final HtmlBlockNode b in html) {
          _expectLiteralMapReproduces(b, source, why);
        }
      }
    });

    test('an HTML block split at the top level records no literal map for '
        'its pieces, a line end a piece adds mapping to the end of its '
        'source (mutation: the added line end mapped to the source of the '
        'piece\'s last unit, which records a table)', () {
      // The third row's piece, the content before an inline figure close,
      // adds a line end.
      final List<String> rows = <String>[
        '<figure>\n<figcaption>c</figcaption>\n<img src="i.png">\n</figure>',
        '<figure><img src="i.png">\n\n</figure>',
        '<figure>\n<p>a</p>\n<img src="i.png"></figure>',
        '<figure>\n<img src="i.png">\n</figure>\n<p>t</p>',
        '<figure>\n<figcaption>c</figcaption> <figcaption>d</figcaption>\n'
            '<img src="i.png">\n</figure>',
      ];
      for (final String source in rows) {
        final String why = source.replaceAll('\n', r'\n');
        final List<HtmlBlockNode> html = <HtmlBlockNode>[
          for (final MarkdownBlockNode b in _allBlocks(
            const MarkdownEngine()
                .parse(source, options: const MarkdownOptions.extended())
                .blocks,
          ))
            if (b is HtmlBlockNode) b,
        ];
        expect(html, isNotEmpty, reason: why);
        for (final HtmlBlockNode b in html) {
          expect(htmlBlockLiteralMapOf(b), isNull, reason: why);
          _expectLiteralMapReproduces(b, source, why);
        }
      }
    });

    test('a top-level HTML block whose literal is its source run takes its '
        'null map with no map builder, and one in a list item builds its map '
        '(mutation: build every map, red on the first count; take the null '
        'map in a list item, red on the second)', () {
      const String topLevel =
          '<div>\n<p>a</p>\n</div>\n\npara\n\n<table>\n<tr><td>x</td></tr>'
          '\n</table>';
      final (MarkdownDocument top, int topBuilds) = countHtmlLiteralMapBuilds(
        () => const MarkdownEngine().parse(topLevel),
      );
      expect(topBuilds, 0);
      for (final MarkdownBlockNode b in top.blocks) {
        if (b is HtmlBlockNode) {
          expect(htmlBlockLiteralMapOf(b), isNull);
          _expectLiteralMapReproduces(b, topLevel, 'top level');
        }
      }
      const String inItem = '- <div>\n  <p>a</p>\n  </div>\n';
      final (MarkdownDocument item, int itemBuilds) = countHtmlLiteralMapBuilds(
        () => const MarkdownEngine().parse(inItem),
      );
      expect(itemBuilds, greaterThan(0));
      for (final MarkdownBlockNode b in _allBlocks(item.blocks)) {
        if (b is HtmlBlockNode) {
          expect(htmlBlockLiteralMapOf(b), isNotNull);
          _expectLiteralMapReproduces(b, inItem, 'list item');
        }
      }
    });

    test('every inline of a summary or a figure caption spans its own source, '
        'at the top level and in a definition body, and under resolveHtml a '
        'summary or a caption is its HTML text (mutation: the body resolved '
        'with no map)', () {
      // Each row: the source and the options. The summary rows cover a
      // summary in the details opener and in a block of its own.
      final List<(String, MarkdownOptions)> rows = <(String, MarkdownOptions)>[
        (
          '<details>\n<summary>a *b*</summary>\n\nx\n\n</details>',
          const MarkdownOptions.extended(),
        ),
        (
          '<details>\n\n<summary>a *b*</summary>\n\nx\n\n</details>',
          const MarkdownOptions.extended(),
        ),
        (
          'Term\n: def\n\n    <details>\n    <summary>a *b*</summary>\n\n'
              '    x\n\n    </details>',
          const MarkdownOptions.extended(),
        ),
        (
          'Term\n: def\n\n    <details>\n\n    <summary>a *b*</summary>\n\n'
              '    x\n\n    </details>',
          const MarkdownOptions.extended(),
        ),
        (
          '<figure>\n<img src="i.png">\n<figcaption>c *d*</figcaption>\n'
              '</figure>',
          const MarkdownOptions.extended(),
        ),
        (
          'Term\n: def\n\n    <figure>\n    <img src="i.png">\n'
              '    <figcaption>c *d*</figcaption>\n    </figure>',
          const MarkdownOptions.extended(),
        ),
      ];
      for (final (String source, MarkdownOptions options) in rows) {
        final String why = source.replaceAll('\n', r'\n');
        final MarkdownDocument doc = const MarkdownEngine().parse(
          source,
          options: options,
        );
        // The body was extracted: one summary or caption holds inlines.
        final List<List<MarkdownInlineNode>> bodies =
            <List<MarkdownInlineNode>>[
              for (final MarkdownBlockNode b in _allBlocks(doc.blocks))
                if (b is DetailsBlockNode)
                  b.summaryInlines
                else if (b is FigureBlockNode)
                  b.captionInlines,
            ];
        expect(bodies, hasLength(1), reason: why);
        expect(bodies.single, isNotEmpty, reason: why);
        _expectDocumentExact(doc, source, why);
      }
      // Under `resolveHtml` the summary or caption, at the top level, in a
      // quote and in a list item, is the text of the HTML GitHub draws: its
      // `*` stays text, and its lines join as HTML5 white space does.
      final List<(String, MarkdownOptions)>
      htmlRows = <(String, MarkdownOptions)>[
        (
          '<details>\n<summary>a *b*</summary>\n\nx\n\n</details>',
          const MarkdownOptions.github(),
        ),
        (
          '> <details>\n> <summary>a *b*</summary>\n>\n> x\n>\n> </details>',
          const MarkdownOptions.github(),
        ),
        (
          '> <details>\n> <summary>a *b*\n> c</summary>\n>\n> x\n>\n'
              '> </details>',
          const MarkdownOptions.github(),
        ),
        (
          '> <details>\n>\n> <summary>a *b*</summary>\n>\n> x\n>\n'
              '> </details>',
          const MarkdownOptions.github(),
        ),
        (
          '- <details>\n  <summary>a *b*</summary>\n\n  x\n\n  </details>',
          const MarkdownOptions.github(),
        ),
        (
          '<figure>\n<img src="i.png">\n<figcaption>c *d*</figcaption>\n'
              '</figure>',
          engineTags,
        ),
        (
          '> <figure>\n> <img src="i.png">\n> <figcaption>c *d*</figcaption>\n'
              '> </figure>',
          engineTags,
        ),
        (
          '- <figure>\n  <img src="i.png">\n  <figcaption>c *d*</figcaption>\n'
              '  </figure>',
          engineTags,
        ),
        (
          '> <figure>\n> <img src="i.png">\n> <figcaption>c *d*\n'
              '> e</figcaption></figure>',
          engineTags,
        ),
      ];
      for (final (String source, MarkdownOptions options) in htmlRows) {
        final String why = source.replaceAll('\n', r'\n');
        final MarkdownDocument doc = const MarkdownEngine().parse(
          source,
          options: options,
        );
        // An HTML block the fold keeps whole draws the blocks it resolves to.
        final List<MarkdownBlockNode> drawn = <MarkdownBlockNode>[
          for (final MarkdownBlockNode b in _allBlocks(doc.blocks))
            if (b is HtmlBlockNode) ..._allBlocks(b.resolvedBlocks) else b,
        ];
        final List<List<MarkdownInlineNode>> bodies =
            <List<MarkdownInlineNode>>[
              for (final MarkdownBlockNode b in drawn)
                if (b is DetailsBlockNode)
                  b.summaryInlines
                else if (b is FigureBlockNode)
                  b.captionInlines,
            ];
        expect(bodies, hasLength(1), reason: why);
        expect(bodies.single, everyElement(isA<TextNode>()), reason: why);
        expect(
          bodies.single.map((MarkdownInlineNode n) => n.toPlainText()).join(),
          anyOf(startsWith('a *b*'), startsWith('c *d*')),
          reason: why,
        );
      }
    });

    test('an undefined footnote reference in a summary or a figure caption '
        'spans its brackets and label on its own line in a definition body, '
        'and under resolveHtml is the text GitHub draws (mutation: the '
        'reference\'s line taken from its block\'s start line)', () {
      // Each row: the source, the options and the reference's line.
      final List<(String, MarkdownOptions, int)> rows =
          <(String, MarkdownOptions, int)>[
            (
              'Term\n: def\n\n    <details>\n    <summary>s [^u]</summary>\n\n'
                  '    x\n\n    </details>',
              const MarkdownOptions.extended(),
              5,
            ),
            (
              'Term\n: def\n\n    <details>\n    <summary>a\n    b [^u]'
                  '</summary>\n\n    x\n\n    </details>',
              const MarkdownOptions.extended(),
              6,
            ),
          ];
      for (final (String source, MarkdownOptions options, int line) in rows) {
        final String why = source.replaceAll('\n', r'\n');
        final MarkdownDocument doc = const MarkdownEngine().parse(
          source,
          options: options,
        );
        expect(doc.undefinedFootnoteReferences, hasLength(1), reason: why);
        final SourceSpan span = doc.undefinedFootnoteReferences.single.span;
        expect(_sliceOf(source, span), '[^u]', reason: why);
        expect(span.startLine, line, reason: why);
        expect(span.endLine, line, reason: why);
      }
      // Under `resolveHtml` a summary or a caption is HTML text, in which
      // `[^u]` is no footnote reference.
      for (final (String source, MarkdownOptions options)
          in <(String, MarkdownOptions)>[
            (
              '- <details>\n  <summary>s [^u]</summary>\n\n  x\n\n'
                  '  </details>',
              const MarkdownOptions.github(),
            ),
            (
              '> <details>\n> <summary>a\n> b [^u]</summary>\n>\n> x\n>\n'
                  '> </details>',
              const MarkdownOptions.github(),
            ),
            (
              '> <figure>\n> <img src="i.png">\n'
                  '> <figcaption>c [^u]</figcaption>\n> </figure>',
              engineTags,
            ),
          ]) {
        final MarkdownDocument doc = const MarkdownEngine().parse(
          source,
          options: options,
        );
        expect(
          doc.undefinedFootnoteReferences,
          isEmpty,
          reason: source.replaceAll('\n', r'\n'),
        );
        expect(doc.toHtml(), contains('[^u]'));
      }
    });
  });

  group('pieces the post passes cut from text', () {
    // A node a post pass cuts from a text node (an extended autolink, its
    // label, an abbreviation and the text around them) spans the source of
    // the slice it was cut from, through the escapes, character references,
    // unescaped pipes, emoji and smart punctuation the text node holds.
    const MarkdownEngine engine = MarkdownEngine();
    const MarkdownOptions github = MarkdownOptions.github();
    // Every extension on, with gemoji shortcodes.
    const MarkdownOptions everything = MarkdownOptions(
      emojiSet: MarkdownEmojiSet.gemoji,
    );

    void expectSlices(Map<String, List<String>> rows, MarkdownOptions options) {
      rows.forEach((String source, List<String> expected) {
        expect(
          _documentSlices(engine.parse(source, options: options), source),
          expected,
          reason: source.replaceAll('\n', r'\n'),
        );
      });
    }

    test('an extended autolink, its label and the text around it each span '
        'their own source (mutations: the pieces keep the text node span; '
        'the label keeps SourceSpan.zero)', () {
      for (final (String name, MarkdownOptions options) in _containerPresets) {
        for (final String source in <String>[
          '> foo www.example.com bar',
          'foo www.example.com bar',
          '- foo https://example.com/x bar',
          '> foo a@b.example bar',
        ]) {
          final MarkdownDocument doc = engine.parse(source, options: options);
          _expectDocumentExact(doc, source, '$name: $source');
        }
      }
      expectSlices(<String, List<String>>{
        '> foo www.example.com bar': <String>[
          'TextNode:foo ',
          'LinkNode:www.example.com',
          '.TextNode:www.example.com',
          'TextNode: bar',
        ],
      }, github);
    });

    test('a link after a decoded run spans its own source (mutation: the '
        "text node's runs are ignored)", () {
      expectSlices(<String, List<String>>{
        '> a &amp; www.x.com': <String>[
          'TextNode:a &amp; ',
          'LinkNode:www.x.com',
          '.TextNode:www.x.com',
        ],
        r'> a \* www.x.com': <String>[
          r'TextNode:a \* ',
          'LinkNode:www.x.com',
          '.TextNode:www.x.com',
        ],
        '> a www.x.com/&amp;b c': <String>[
          'TextNode:a ',
          'LinkNode:www.x.com/&amp;b',
          '.TextNode:www.x.com/&amp;b',
          'TextNode: c',
        ],
        '> *a &amp; www.x.com*': <String>[
          'EmphasisNode:*a &amp; www.x.com*',
          '.TextNode:a &amp; ',
          '.LinkNode:www.x.com',
          '..TextNode:www.x.com',
        ],
      }, github);
    });

    test('a text whose length equals its source length still maps through '
        'its runs (mutation: a node is taken as a copy of its source when '
        'the lengths are equal)', () {
      // Each decode changes the length; together they cancel: the escape
      // and the reference are shorter than their source, the gemoji flag
      // longer than its shortcode.
      const String body = r'\*&amp; HTML :england:';
      final TextNode lone =
          (engine.parse(body, options: everything).blocks.single
                      as ParagraphNode)
                  .children
                  .single
              as TextNode;
      expect(lone.text, isNot(body));
      expect(lone.text.length, lone.span.endOffset - lone.span.startOffset);
      expectSlices(<String, List<String>>{
        '*[HTML]: Hyper\n\n$body': <String>[
          r'TextNode:\*&amp; ',
          'AbbrInlineNode:HTML',
          '.TextNode:HTML',
          'TextNode: :england:',
        ],
        '*[HTML]: Hyper\n\n> $body': <String>[
          r'TextNode:\*&amp; ',
          'AbbrInlineNode:HTML',
          '.TextNode:HTML',
          'TextNode: :england:',
        ],
      }, everything);
      expectSlices(<String, List<String>>{
        r'\*&amp;:england: www.x.com': <String>[
          r'TextNode:\*&amp;:england: ',
          'LinkNode:www.x.com',
          '.TextNode:www.x.com',
        ],
      }, github);
    });

    test('a link after an unescaped pipe in a cell spans its own source '
        '(mutation: no run recorded for a pipe segment)', () {
      for (final MarkdownOptions options in <MarkdownOptions>[
        const MarkdownOptions.gfm(),
        github,
      ]) {
        expectSlices(<String, List<String>>{
          '| x\\|y www.a.com |\n| --- |': <String>[
            r'TextNode:x\|y ',
            'LinkNode:www.a.com',
            '.TextNode:www.a.com',
          ],
          '> | x\\|y www.a.com |\n> | --- |': <String>[
            r'TextNode:x\|y ',
            'LinkNode:www.a.com',
            '.TextNode:www.a.com',
          ],
          '| *z* x\\|y www.a.com |\n| --- |': <String>[
            'EmphasisNode:*z*',
            '.TextNode:z',
            r'TextNode: x\|y ',
            'LinkNode:www.a.com',
            '.TextNode:www.a.com',
          ],
          '| `c` x\\|y www.a.com |\n| --- |': <String>[
            'CodeSpanNode:`c`',
            r'TextNode: x\|y ',
            'LinkNode:www.a.com',
            '.TextNode:www.a.com',
          ],
        }, options);
      }
    });

    test('the text after a link is cut again by the emoji and abbreviation '
        'passes, each piece exact (mutation: a piece the autolink pass emits '
        "carries no slice of its parent's runs)", () {
      expectSlices(<String, List<String>>{
        '*[HTML]: Hyper\n\n> a www.x.com b :smile: HTML': <String>[
          'TextNode:a ',
          'LinkNode:www.x.com',
          '.TextNode:www.x.com',
          'TextNode: b :smile: ',
          'AbbrInlineNode:HTML',
          '.TextNode:HTML',
        ],
        '*[HTML]: Hyper\n\n> a www.x.com \\* b :smile: HTML': <String>[
          'TextNode:a ',
          'LinkNode:www.x.com',
          '.TextNode:www.x.com',
          r'TextNode: \* b :smile: ',
          'AbbrInlineNode:HTML',
          '.TextNode:HTML',
        ],
        '*[HTML]: Hyper\n\n> a &amp; www.x.com &lt; HTML &gt; d': <String>[
          'TextNode:a &amp; ',
          'LinkNode:www.x.com',
          '.TextNode:www.x.com',
          'TextNode: &lt; ',
          'AbbrInlineNode:HTML',
          '.TextNode:HTML',
          'TextNode: &gt; d',
        ],
      }, everything);
    });

    test(
      'smart punctuation and an emoji before an abbreviation leave every '
      'piece exact (mutation: the smart punctuation pass records no run)',
      () {
        expectSlices(<String, List<String>>{
          '*[HTML]: Hyper\n\n> a -- b :smile: HTML': <String>[
            'TextNode:a -- b :smile: ',
            'AbbrInlineNode:HTML',
            '.TextNode:HTML',
          ],
          '*[HTML]: Hyper\n\n> a --- b ... c HTML d -- e': <String>[
            'TextNode:a --- b ... c ',
            'AbbrInlineNode:HTML',
            '.TextNode:HTML',
            'TextNode: d -- e',
          ],
          '*[HTML]: Hyper\n\n> a \\--- b "q" HTML': <String>[
            r'TextNode:a \--- b "q" ',
            'AbbrInlineNode:HTML',
            '.TextNode:HTML',
          ],
          '*[HTML]: Hyper\n\n> \\*a\\* HTML and HTML': <String>[
            r'TextNode:\*a\* ',
            'AbbrInlineNode:HTML',
            '.TextNode:HTML',
            'TextNode: and ',
            'AbbrInlineNode:HTML',
            '.TextNode:HTML',
          ],
        }, everything);
      },
    );

    test('a run of four dashes, a lone dash and five dots before an '
        'abbreviation get the replacements and leave every piece exact '
        '(mutation: a lone dash is taken as an en dash)', () {
      // The text the replacements give, which the runs follow.
      for (final (String body, String text) in <(String, String)>[
        ('a ---- b - c HTML', 'a \u2014- b - c HTML'),
        ('a -- b - c HTML', 'a \u2013 b - c HTML'),
        ('a ----- b ..... c HTML', 'a \u2014\u2013 b \u2026.. c HTML'),
      ]) {
        final BlockQuoteNode quote =
            engine
                    .parse('*[HTML]: Hyper\n\n> $body', options: everything)
                    .blocks
                    .last
                as BlockQuoteNode;
        expect(
          (quote.children.single as ParagraphNode).toPlainText(),
          text,
          reason: body,
        );
      }
      expectSlices(<String, List<String>>{
        '*[HTML]: Hyper\n\n> a ---- b - c HTML': <String>[
          'TextNode:a ---- b - c ',
          'AbbrInlineNode:HTML',
          '.TextNode:HTML',
        ],
        '*[HTML]: Hyper\n\n> a -- b - c HTML': <String>[
          'TextNode:a -- b - c ',
          'AbbrInlineNode:HTML',
          '.TextNode:HTML',
        ],
        '*[HTML]: Hyper\n\n> a ----- b ..... c HTML': <String>[
          'TextNode:a ----- b ..... c ',
          'AbbrInlineNode:HTML',
          '.TextNode:HTML',
        ],
      }, everything);
    });

    test('a decoded run after an emoji or a dash, and one in a text whose '
        'only rewrite is its quotes, keeps its place before an abbreviation '
        '(mutations: the runs after the last edit are not moved; a rewrite '
        'with no edit drops the runs)', () {
      expectSlices(<String, List<String>>{
        '*[HTML]: Hyper\n\n> a :smile: &amp; HTML': <String>[
          'TextNode:a :smile: &amp; ',
          'AbbrInlineNode:HTML',
          '.TextNode:HTML',
        ],
        '*[HTML]: Hyper\n\n> a -- &amp; HTML': <String>[
          'TextNode:a -- &amp; ',
          'AbbrInlineNode:HTML',
          '.TextNode:HTML',
        ],
        '*[HTML]: Hyper\n\n> a &amp; "q" HTML': <String>[
          'TextNode:a &amp; "q" ',
          'AbbrInlineNode:HTML',
          '.TextNode:HTML',
        ],
      }, everything);
    });

    test('a text that starts with an escape or a reference merges with the '
        'text after it and keeps its runs (mutation: the first part of a '
        'merge drops its runs)', () {
      expectSlices(<String, List<String>>{
        r'> \*a www.x.com': <String>[
          r'TextNode:\*a ',
          'LinkNode:www.x.com',
          '.TextNode:www.x.com',
        ],
        '> &amp;a www.x.com': <String>[
          'TextNode:&amp;a ',
          'LinkNode:www.x.com',
          '.TextNode:www.x.com',
        ],
      }, github);
    });

    test('a link after an unescaped pipe and before a code span in a cell '
        'spans its own source (mutation: the text before a code span records '
        'no runs)', () {
      expectSlices(<String, List<String>>{
        '| x\\|y www.a.com `c` |\n| --- |': <String>[
          r'TextNode:x\|y ',
          'LinkNode:www.a.com',
          '.TextNode:www.a.com',
          'TextNode: ',
          'CodeSpanNode:`c`',
        ],
      }, github);
    });

    test('the HTML text after a markup declaration HTML5 ends early maps each '
        'character reference on its own (mutations: the decoded text is one '
        'run; it is a copy of its source)', () {
      expectSlices(<String, List<String>>{
        '> www.y.com z <?x> a &amp; www.x.com c ?>': <String>[
          'LinkNode:www.y.com',
          '.TextNode:www.y.com',
          'TextNode: z <?x> a &amp; ',
          'LinkNode:www.x.com',
          '.TextNode:www.x.com',
          'TextNode: c ?>',
        ],
      }, github);
      expectSlices(
        <String, List<String>>{
          '*[HTML]: Hyper\n\n> z <?x> a &amp; HTML c ?>': <String>[
            'TextNode:z <?x> a &amp; ',
            'AbbrInlineNode:HTML',
            '.TextNode:HTML',
            'TextNode: c ?>',
          ],
          '*[HTML]: Hyper\n\n> z <?x> &#x1F600;&lt; HTML &gt; HTML c ?>':
              <String>[
                'TextNode:z <?x> &#x1F600;&lt; ',
                'AbbrInlineNode:HTML',
                '.TextNode:HTML',
                'TextNode: &gt; ',
                'AbbrInlineNode:HTML',
                '.TextNode:HTML',
                'TextNode: c ?>',
              ],
        },
        const MarkdownOptions(
          emojiSet: MarkdownEmojiSet.gemoji,
          resolveHtml: true,
        ),
      );
    });

    test('a backslash math opener left as a literal parenthesis maps as its '
        'two source units (mutation: the parenthesis records no run)', () {
      expectSlices(<String, List<String>>{
        r'> \(a www.x.com `c` b\)': <String>[
          r'TextNode:\(a ',
          'LinkNode:www.x.com',
          '.TextNode:www.x.com',
          'TextNode: ',
          'CodeSpanNode:`c`',
          r'TextNode: b\)',
        ],
      }, const MarkdownOptions(mathSyntax: MarkdownMathSyntax.both));
    });

    test('a text cut by the token budget across a quote line maps its pieces '
        'past the prefix (mutation: no run for the source between two '
        'lines)', () {
      // The autolink before the cut has the post passes run; the text cut
      // by the budget holds the line end and the next line's prefix.
      const String source = '> www.a.com *b* c\n> d www.x.com e';
      final MarkdownDocument doc = engine.parse(
        source,
        options: const MarkdownOptions.github(
          budgets: MarkdownBudgets(maxTokens: 3),
        ),
      );
      expect(hasDocumentHitBudget(doc), isTrue);
      expect(_documentSlices(doc, source), <String>[
        'LinkNode:www.a.com',
        '.TextNode:www.a.com',
        'TextNode: *b* c\n> d ',
        'LinkNode:www.x.com',
        '.TextNode:www.x.com',
        'TextNode: e',
      ]);
    });

    test('a block with no decoded text allocates no record of decoded runs '
        '(mutation: the record is allocated for every block)', () {
      final (_, int plain) = countDecodedRunScratchAllocations(
        () => engine.parse(
          '> foo www.example.com bar\n\nx www.y.com *z*\n\n| a www.b.com |\n'
          '| --- |',
          options: github,
        ),
      );
      expect(plain, 0);
      final (_, int decoded) = countDecodedRunScratchAllocations(
        () => engine.parse('> a &amp; www.x.com', options: github),
      );
      expect(decoded, greaterThan(0));
    });

    // An escape or a character reference is recorded as one run over its
    // whole span with no list of its own; the collection writes that run
    // into the merged text's runs. Mutation: record a list of runs per
    // escape or reference (red: the count grows with them).
    test('an escape or a character reference allocates no record of its '
        'own', () {
      int records(int n) => countDecodedRunScratchAllocations(
        () => engine.parse(
          '> a ${r'\* &amp; ' * n}www.x.com\n> ${r'b \. ' * n}c',
          options: github,
        ),
      ).$2;
      expect(records(40), records(1));
      final MarkdownDocument doc = engine.parse(
        '> a ${r'\* &amp; ' * 3}www.x.com',
        options: github,
      );
      expect(_documentSlices(doc, '> a ${r'\* &amp; ' * 3}www.x.com'), <String>[
        'TextNode:a \\* &amp; \\* &amp; \\* &amp; ',
        'LinkNode:www.x.com',
        '.TextNode:www.x.com',
      ]);
    });
  });

  group('inline HTML pairs', () {
    // Under `resolveHtml` the paragraph pass pairs raw inline tags into
    // elements. A close tag the source writes spans itself; an element node
    // (`<kbd>`, and the link, anchor or blocked link of an `<a>`) spans from
    // its start tag to its end tag; an element the block end or an outer
    // close ends spans from its start tag through its last child, and the
    // end tag written for it carries that span. With `resolveHtml` off the
    // tags stay as written, each spanning itself.
    const MarkdownEngine engine = MarkdownEngine();
    const List<(String, MarkdownOptions)> resolving =
        <(String, MarkdownOptions)>[
          ('resolveHtml', MarkdownOptions(resolveHtml: true)),
          ('github', MarkdownOptions.github()),
        ];
    const List<(String, MarkdownOptions)> literal = <(String, MarkdownOptions)>[
      ('default', MarkdownOptions()),
      ('gfm', MarkdownOptions.gfm()),
    ];

    void expectSlices(Map<String, List<String>> rows) {
      rows.forEach((String source, List<String> expected) {
        for (final (String name, MarkdownOptions options) in resolving) {
          expect(
            _documentSlices(engine.parse(source, options: options), source),
            expected,
            reason: '$name: ${source.replaceAll('\n', r'\n')}',
          );
        }
      });
    }

    /// Every node of each of [sources] covers exactly its own source under
    /// each of [presets], both readings unless named: no node overlaps a
    /// sibling.
    void expectExact(
      List<String> sources, [
      List<(String, MarkdownOptions)> presets =
          const <(String, MarkdownOptions)>[...resolving, ...literal],
    ]) {
      for (final String source in sources) {
        for (final (String name, MarkdownOptions options) in presets) {
          _expectDocumentExact(
            engine.parse(source, options: options),
            source,
            '$name: $source',
          );
        }
      }
    }

    /// The top-level nodes of [source]'s one block start in source order
    /// under each resolving preset, none starting before the one before it
    /// ends.
    void expectTopLevelInOrder(String source) {
      for (final (String name, MarkdownOptions options) in resolving) {
        final List<MarkdownInlineNode> top = _blockInlines(
          engine.parse(source, options: options),
        ).single;
        int previousEnd = -1;
        for (final MarkdownInlineNode node in top) {
          expect(
            node.span.startOffset,
            greaterThanOrEqualTo(previousEnd),
            reason: '$name: ${node.runtimeType} overlaps the node before it',
          );
          previousEnd = node.span.endOffset;
        }
      }
    }

    test('a close tag spans its own source (mutation: the close takes the '
        "start tag's span)", () {
      expectExact(<String>['> x <span>s</span>', 'x <span>s</span> y']);
      expectSlices(<String, List<String>>{
        '> x <span>s</span>': <String>[
          'TextNode:x ',
          'RawHtmlInlineNode:<span>',
          'TextNode:s',
          'RawHtmlInlineNode:</span>',
        ],
        '> a <b>x\n> y</b> z': <String>[
          'TextNode:a ',
          'RawHtmlInlineNode:<b>',
          'TextNode:x',
          'SoftBreakNode:\n',
          'TextNode:y',
          'RawHtmlInlineNode:</b>',
          'TextNode: z',
        ],
      });
    });

    test('a <kbd> element spans its start tag through its end tag (mutation: '
        'the node spans its start tag)', () {
      expectExact(<String>[
        '> <kbd>K</kbd>',
        '> a <kbd>Ctrl</kbd>+<kbd>C</kbd>',
      ]);
      expectSlices(<String, List<String>>{
        '> <kbd>K</kbd>': <String>['KbdInlineNode:<kbd>K</kbd>', '.TextNode:K'],
        '> a <kbd>Ctrl</kbd>+<kbd>C</kbd>': <String>[
          'TextNode:a ',
          'KbdInlineNode:<kbd>Ctrl</kbd>',
          '.TextNode:Ctrl',
          'TextNode:+',
          'KbdInlineNode:<kbd>C</kbd>',
          '.TextNode:C',
        ],
      });
    });

    test('the link, anchor, and blocked Markdown link each span their own '
        'source while a blocked raw <a> unwraps (mutation: an <a> node spans '
        'only its start tag)', () {
      expectExact(<String>[
        '> <a href="/u">t</a>',
        '> <a id="k">t</a>',
        '> <a href="javascript:x">t</a>',
        '> <b>[t](javascript:x)</b>',
      ]);
      expectSlices(<String, List<String>>{
        '> <a href="/u">t</a>': <String>[
          'LinkNode:<a href="/u">t</a>',
          '.TextNode:t',
        ],
        '> <a id="k">t</a>': <String>[
          'AnchorInlineNode:<a id="k">t</a>',
          '.TextNode:t',
        ],
        '> <a href="javascript:x">t</a>': <String>['TextNode:t'],
        '> <b>[t](javascript:x)</b>': <String>[
          'RawHtmlInlineNode:<b>',
          'LinkNode:[t](javascript:x)',
          '.TextNode:t',
          'RawHtmlInlineNode:</b>',
        ],
      });
    });

    test('an element the block end closes spans its start tag through its last '
        'child, and the end tag written for it carries that span (mutation: '
        'the written end tag gets an empty span)', () {
      // The end tag written for an unclosed phrasing element overlaps its
      // content, so only the literal reading is checked for overlaps there.
      expectExact(<String>['> a <b>x y'], literal);
      expectExact(<String>['> <kbd>K', '> <a href="/u">t']);
      expectSlices(<String, List<String>>{
        '> a <b>x y': <String>[
          'TextNode:a ',
          'RawHtmlInlineNode:<b>',
          'TextNode:x y',
          'RawHtmlInlineNode:<b>x y',
        ],
        '> a <b>x\n> y': <String>[
          'TextNode:a ',
          'RawHtmlInlineNode:<b>',
          'TextNode:x',
          'SoftBreakNode:\n',
          'TextNode:y',
          'RawHtmlInlineNode:<b>x\n> y',
        ],
        '> a <b>': <String>[
          'TextNode:a ',
          'RawHtmlInlineNode:<b>',
          'RawHtmlInlineNode:<b>',
        ],
        '> <kbd>K': <String>['KbdInlineNode:<kbd>K', '.TextNode:K'],
        '> <a href="/u">t': <String>['LinkNode:<a href="/u">t', '.TextNode:t'],
      });
    });

    test('an element an outer close ends spans through its last child, and '
        'only the element the end tag names takes the end tag\'s span '
        '(mutation: every element the end tag closes takes its span)', () {
      expectSlices(<String, List<String>>{
        '> <b><i>x</b> y': <String>[
          'RawHtmlInlineNode:<b>',
          'RawHtmlInlineNode:<i>',
          'TextNode:x',
          'RawHtmlInlineNode:<i>x',
          'RawHtmlInlineNode:</b>',
          'RawHtmlInlineNode:',
          'TextNode: y',
          'RawHtmlInlineNode: y',
        ],
        '> <b><kbd>K</b> y': <String>[
          'RawHtmlInlineNode:<b>',
          'KbdInlineNode:<kbd>K',
          '.TextNode:K',
          'RawHtmlInlineNode:</b>',
          'TextNode: y',
        ],
      });
    });

    test('an element a nested <a> closes and reopens starts again where the '
        'nested link starts, and the start tag written for it is the empty '
        'span there (mutation: the reopened element keeps its first start '
        "tag's span)", () {
      // A nested `<a>` closes the open link and the elements inside it, then
      // HTML5 active-formatting reconstruction reopens formatting elements
      // (`<b>`) around the new link while non-formatting elements (`<kbd>`)
      // stay closed. The source writes no start tag for a reopened element, so
      // it starts where the new link starts, after the closed link ends.
      expectExact(<String>['> <a href="/u">x<kbd>K<a href="/v">y</kbd></a> z']);
      // The end tag written for the `<b>` the nested link closes overlaps
      // its content, so only the literal reading is checked for overlaps.
      expectExact(<String>[
        '> <a href="/u">x<b>K<a href="/v">y</b></a> z',
        '> <a href="/u">x<b>K<a href="/v">y</a> w',
      ], literal);
      expectSlices(<String, List<String>>{
        '> <a href="/u">x<kbd>K<a href="/v">y</kbd></a> z': <String>[
          'LinkNode:<a href="/u">x<kbd>K',
          '.TextNode:x',
          '.KbdInlineNode:<kbd>K',
          '..TextNode:K',
          'LinkNode:<a href="/v">y</kbd></a>',
          '.TextNode:y',
          'TextNode: z',
        ],
        '> <a href="/u">x<b>K<a href="/v">y</b></a> z': <String>[
          'LinkNode:<a href="/u">x<b>K',
          '.TextNode:x',
          '.RawHtmlInlineNode:<b>',
          '.TextNode:K',
          '.RawHtmlInlineNode:<b>K',
          'RawHtmlInlineNode:',
          'LinkNode:<a href="/v">y',
          '.TextNode:y',
          'RawHtmlInlineNode:</b>',
          'TextNode: z',
        ],
        '> <a href="/u">x<b>K<a href="/v">y</a> w': <String>[
          'LinkNode:<a href="/u">x<b>K',
          '.TextNode:x',
          '.RawHtmlInlineNode:<b>',
          '.TextNode:K',
          '.RawHtmlInlineNode:<b>K',
          'RawHtmlInlineNode:',
          'LinkNode:<a href="/v">y</a>',
          '.TextNode:y',
          'TextNode: w',
          'RawHtmlInlineNode:<a href="/v">y</a> w',
        ],
      });
      expectTopLevelInOrder('> <a href="/u">x<b>K<a href="/v">y</b></a> z');
    });

    test('an element a Markdown link inside an open <a> closes and reopens '
        'starts again where the Markdown link starts (mutation: the reopened '
        'element starts anywhere else)', () {
      // A Markdown link inside an open `<a>` closes that link and the
      // elements inside it, then HTML5 active-formatting reconstruction
      // reopens formatting elements (`<b>`) around itself while `<kbd>` stays
      // closed, as a nested `<a>` does.
      expectExact(<String>['> <a href="/u">x<kbd>K[y](/v)</kbd></a> z']);
      // The end tag written for the `<b>` the Markdown link closes overlaps
      // its content, so only the literal reading is checked for overlaps.
      expectExact(<String>['> <a href="/u">x<b>K[y](/v)</b></a> z'], literal);
      expectSlices(<String, List<String>>{
        '> <a href="/u">x<kbd>K[y](/v)</kbd></a> z': <String>[
          'LinkNode:<a href="/u">x<kbd>K',
          '.TextNode:x',
          '.KbdInlineNode:<kbd>K',
          '..TextNode:K',
          'LinkNode:[y](/v)',
          '.TextNode:y',
          'TextNode: z',
        ],
        '> <a href="/u">x<b>K[y](/v)</b></a> z': <String>[
          'LinkNode:<a href="/u">x<b>K',
          '.TextNode:x',
          '.RawHtmlInlineNode:<b>',
          '.TextNode:K',
          '.RawHtmlInlineNode:<b>K',
          'RawHtmlInlineNode:',
          'LinkNode:[y](/v)',
          '.TextNode:y',
          'RawHtmlInlineNode:</b>',
          'TextNode: z',
        ],
      });
      // The in-order check pins the empty start tag written for the
      // reopened `<b>` to the Markdown link's start, which its empty slice
      // alone cannot show.
      expectTopLevelInOrder('> <a href="/u">x<b>K[y](/v)</b></a> z');
    });

    test('a self-closing <span/> opens a span the block end closes (mutation: '
        'the written end tag gets an empty span)', () {
      // This states how the paragraph pass pairs a self-closing tag under
      // `resolveHtml`: a non-void `<span/>` reads as an open `<span>`, as
      // HTML5 reads it, and the block end closes it, so the end tag written
      // for it spans the start tag through the last child. An HTML5 tree
      // builder that pairs these tags reads it the same way and keeps the
      // span rule.
      expectSlices(<String, List<String>>{
        '> <span/>x y': <String>[
          'RawHtmlInlineNode:<span/>',
          'TextNode:x y',
          'RawHtmlInlineNode:<span/>x y',
        ],
      });
      for (final (String name, MarkdownOptions options) in literal) {
        const String source = '> <span/>x y';
        expect(
          _documentSlices(engine.parse(source, options: options), source),
          <String>['RawHtmlInlineNode:<span/>', 'TextNode:x y'],
          reason: name,
        );
      }
    });

    test('open-block paragraphs preserve inline whitespace in AST TextNodes '
        'while renderedTextOf collapses it (mutation: normalize whitespace '
        'during open-block map-back)', () {
      const String source = 'a  <b>x</b>  b\n';
      for (final (String name, MarkdownOptions options)
          in <(String, MarkdownOptions)>[
            ('github', MarkdownOptions.github()),
            ('githubComment', MarkdownOptions.githubComment()),
          ]) {
        final MarkdownDocument doc = engine.parse(source, options: options);
        final ParagraphNode para = doc.blocks.single as ParagraphNode;
        final List<String> texts = <String>[
          for (final TextNode t in para.children.whereType<TextNode>()) t.text,
        ];
        expect(texts, <String>['a  ', 'x', '  b'], reason: name);
        expect(doc.renderedTextOf(para).text, 'a x b', reason: name);
      }
    });
  });
}
