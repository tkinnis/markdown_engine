import 'dart:math';

import 'package:markdown_engine/markdown_engine.dart';
import 'package:markdown_engine/src/html_block_parser.dart'
    show countFoldSourceUnits;
import 'package:markdown_engine/src/text_source_map.dart'
    show countMappedSpanSteps;
import 'package:test/test.dart';

/// Every preset, those with `resolveHtml` also with the blocks they leave
/// off.
final Map<String, MarkdownOptions> _presets = <String, MarkdownOptions>{
  'default': const MarkdownOptions(),
  'commonMark': const MarkdownOptions.commonMark(),
  'gfm': const MarkdownOptions.gfm(),
  'extended': const MarkdownOptions.extended(),
  'github': const MarkdownOptions.github(),
  'githubComment': const MarkdownOptions.githubComment(),
  'default, resolveHtml': const MarkdownOptions(resolveHtml: true),
  'github, definitionLists': const MarkdownOptions.github().copyWith(
    definitionLists: true,
  ),
};

/// A node of a document: how deep it is, its kind, with an HTML block's
/// literal, and its span.
typedef _Placed = ({int depth, String kind, SourceSpan span});

/// Every node of [document] in document order: its blocks, the blocks its
/// HTML blocks resolve to, its table cells and definition groups, and the
/// inline nodes in each.
List<_Placed> _placedNodes(MarkdownDocument document) {
  final List<_Placed> out = <_Placed>[];
  void inlines(List<MarkdownInlineNode> nodes, int depth) {
    for (final MarkdownInlineNode node in nodes) {
      out.add((depth: depth, kind: '${node.runtimeType}', span: node.span));
      inlines(switch (node) {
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
      }, depth + 1);
    }
  }

  void blocks(List<MarkdownBlockNode> nodes, int depth) {
    for (final MarkdownBlockNode node in nodes) {
      out.add((
        depth: depth,
        kind: node is HtmlBlockNode
            ? '${node.runtimeType} ${_shown(node.literal)}'
            : '${node.runtimeType}',
        span: node.span,
      ));
      final int inside = depth + 1;
      switch (node) {
        case ParagraphNode(:final List<MarkdownInlineNode> children) ||
            HeadingNode(:final List<MarkdownInlineNode> children):
          inlines(children, inside);
        case BlockQuoteNode(:final List<MarkdownBlockNode> children) ||
            AlertNode(:final List<MarkdownBlockNode> children) ||
            ListItemNode(:final List<MarkdownBlockNode> children) ||
            AlignedBlockNode(:final List<MarkdownBlockNode> children) ||
            FootnoteDefinitionNode(:final List<MarkdownBlockNode> children):
          blocks(children, inside);
        case ListNode(:final List<ListItemNode> items):
          blocks(items, inside);
        case FootnoteSectionNode(
          :final List<FootnoteDefinitionNode> definitions,
        ):
          blocks(definitions, inside);
        case DetailsBlockNode(:final List<MarkdownBlockNode> children):
          inlines(node.summaryInlines, inside);
          blocks(children, inside);
        case FigureBlockNode(:final List<MarkdownBlockNode> children):
          inlines(node.captionInlines, inside);
          blocks(children, inside);
        case HtmlBlockNode(:final List<MarkdownBlockNode> resolvedBlocks):
          blocks(resolvedBlocks, inside);
        case TableNode():
          for (final List<TableCellNode> row in <List<TableCellNode>>[
            node.headers,
            ...node.rows,
          ]) {
            for (final TableCellNode cell in row) {
              out.add((depth: inside, kind: 'cell', span: cell.span));
              inlines(cell.children, inside + 1);
              blocks(cell.blocks, inside + 1);
            }
          }
        case DefinitionListNode(:final List<DefinitionGroup> groups):
          for (final DefinitionGroup group in groups) {
            out.add((depth: inside, kind: 'group', span: group.span));
            inlines(group.term, inside + 1);
            for (final List<MarkdownBlockNode> body in group.definitions) {
              blocks(body, inside + 1);
            }
          }
        case CodeBlockNode() ||
            MathBlockNode() ||
            ThematicBreakNode() ||
            FrontmatterNode():
          break;
      }
    }
  }

  blocks(document.blocks, 0);
  return out;
}

String _normalized(String source) =>
    source.replaceAll('\r\n', '\n').replaceAll('\r', '\n');

String _shown(String source) => source
    .replaceAll('\r', r'\r')
    .replaceAll('\n', r'\n')
    .replaceAll('\uFEFF', r'\uFEFF');

/// What is wrong with the spans of [nodes], the nodes of a document of
/// [length] normalized code units: a span outside the text or, with
/// [nested], outside the span of the node it is in; null when nothing is.
String? _misplaced(List<_Placed> nodes, int length, {bool nested = true}) {
  final List<_Placed> open = <_Placed>[];
  for (final _Placed node in nodes) {
    final SourceSpan span = node.span;
    open.length = node.depth;
    if (span.startOffset < 0 ||
        span.endOffset < span.startOffset ||
        span.endOffset > length) {
      return '${node.kind} $span of $length';
    }
    if (nested && open.isNotEmpty) {
      final SourceSpan parent = open.last.span;
      if (span.startOffset < parent.startOffset ||
          span.endOffset > parent.endOffset) {
        return '${node.kind} $span in ${open.last.kind} $parent';
      }
    }
    open.add(node);
  }
  return null;
}

/// The starts of the containers a document nests its last block in.
const List<String> _containers = <String>[
  '',
  '- ',
  '1. ',
  '> ',
  '> [!NOTE]\n> ',
  'r[^1]\n\n[^1]: ',
  'term\n: ',
  '<details>\n\n',
  '<details>\n<summary>s</summary>\n\n',
  '<div align="center">\n\n',
  '<blockquote>\n\n',
];

/// Starts of a last block that leave an HTML element open, or none.
const List<String> _openers = <String>[
  '',
  '<p>',
  '<div>',
  '<div align="center">',
  '<b>',
  'x <b>',
  '# <b>',
  '<pre>',
  '<pre><code>',
  '<h1>',
  '<details>',
  '<details><summary>',
  '<figure>',
  '<figure><figcaption>',
  '<ul><li>',
  '<dl><dt>',
  '<table><tr><td>',
  '|h|\n|-|\n|<b>',
  '<a href="u">',
  '<script>',
  '<!--',
  '```\n',
];

const List<String> _texts = <String>['', 'a', '`c`', 'a\nb'];

const List<String> _ends = <String>['', '\n', '\r\n', '\n\n', '  ', '\n  '];

/// Pieces of a small random document. None is a `<table>`, a `<td>` or a lone
/// `</b>`, for which the HTML parser moves content out of the source order,
/// and none a lone `*`, which can open an emphasis that an HTML block then
/// splits: there a node's source is not inside its parent's.
const List<String> _pieces = <String>[
  '<b>',
  '<b>b</b>',
  '<pre>',
  '</pre>',
  '<div>',
  '</div>',
  '<p>',
  '</p>',
  '<h2>',
  '<li>',
  '<details>',
  '<summary>',
  '</summary>',
  '<br>',
  '<!--',
  '-->',
  '\n',
  '\n',
  '\n\n',
  '\r\n',
  ': a',
  '- a',
  '1. a',
  '> a',
  '# a',
  'a',
  ' ',
  '  ',
  '\t',
  '`c`',
  '```',
  '&amp;',
  '\uFEFF',
];

String _randomDocument(Random random) => <String>[
  for (int i = 1 + random.nextInt(8); i > 0; i--)
    _pieces[random.nextInt(_pieces.length)],
].join();

void main() {
  test('the block that holds an element left open at the end of the text ends '
      'there, with a line end after it or none (mutations: in `_inSource`, '
      'give every offset back; leave it out of `_foldSpanTo`)', () {
    final MarkdownOptions github = _presets['github']!;
    final MarkdownOptions comment = _presets['githubComment']!;
    final MarkdownOptions definitions = _presets['github, definitionLists']!;
    for (final (String source, MarkdownOptions options, int start, int end)
        in <(String, MarkdownOptions, int, int)>[
          ('<p>a', github, 0, 4),
          ('<p>', github, 0, 3),
          ('<div>a', github, 0, 6),
          ('- <b>', github, 0, 5),
          ('- <b>', comment, 0, 5),
          ('<p>a\n', github, 0, 5),
          ('<p>a</p>', github, 0, 8),
          ('a <b>\n: <pre>a', definitions, 0, 14),
        ]) {
      final MarkdownBlockNode block = const MarkdownEngine()
          .parse(source, options: options)
          .blocks
          .first;
      expect(
        (block.span.startOffset, block.span.endOffset),
        (start, end),
        reason: _shown(source),
      );
    }
    final DefinitionListNode list =
        const MarkdownEngine()
                .parse('a <b>\n: <pre>a', options: definitions)
                .blocks
                .single
            as DefinitionListNode;
    final MarkdownBlockNode code = list.groups.single.definitions.single.single;
    expect(code, isA<CodeBlockNode>());
    expect((code.span.startOffset, code.span.endOffset), (8, 14));
  });

  for (final MapEntry<String, MarkdownOptions>(
        key: String name,
        value: MarkdownOptions options,
      )
      in _presets.entries) {
    final MarkdownEngine engine = MarkdownEngine(defaultOptions: options);
    // GitHub reads a comment without its final line end, so an element left
    // open round a last heading or quote ends with the content of that block,
    // before the block's own end: its spans are held to the text alone.
    final bool nested = options.githubSurface != MarkdownGithubSurface.comment;

    test('$name: every span of a last block in every container lies in the '
        'text and in the span of the node it is in', () {
      for (final String outer in _containers) {
        for (final String inner in _containers) {
          // A container of more than one line stands only at the top level.
          if (outer.isNotEmpty && inner.contains('\n')) {
            continue;
          }
          for (final String opener in _openers) {
            for (final String text in _texts) {
              for (final String end in _ends) {
                for (final String mark in <String>[
                  '',
                  if (inner.isEmpty) '\uFEFF',
                ]) {
                  final String source = '$mark$outer$inner$opener$text$end';
                  final String? wrong = _misplaced(
                    _placedNodes(engine.parse(source)),
                    _normalized(source).length,
                    nested: nested,
                  );
                  if (wrong != null) {
                    fail('${_shown(source)}: $wrong');
                  }
                }
              }
            }
          }
        }
      }
    });

    test('$name: every span of a small random document lies in the text and '
        'in the span of the node it is in', () {
      final Random random = Random(17);
      for (int i = 0; i < 6000; i++) {
        final String source = _randomDocument(random);
        final String? wrong = _misplaced(
          _placedNodes(engine.parse(source)),
          _normalized(source).length,
          nested: nested,
        );
        if (wrong != null) {
          fail('${_shown(source)}: $wrong');
        }
      }
    });

    test('$name: a stream has the spans of a full parse after each chunk, '
        'all inside the text so far, and an edit those of one after it', () {
      final IncrementalMarkdownParser incremental = IncrementalMarkdownParser(
        engine: engine,
      );
      final Random random = Random(29);
      final List<String> sources = <String>[
        for (final String outer in _containers)
          for (final String opener in _openers)
            for (final String end in <String>['', '\n']) '$outer${opener}a$end',
        for (int i = 0; i < 400; i++) _normalized(_randomDocument(random)),
      ];
      for (final String source in sources) {
        final StreamingMarkdownController stream = StreamingMarkdownController(
          engine: engine,
        );
        // A stream folds an open definition list that holds HTML into other
        // blocks than a full parse does, so there its spans are held to the
        // text alone.
        final bool likeFullParse =
            !(options.resolveHtml &&
                options.definitionLists &&
                source.contains(': ') &&
                source.contains('<'));
        final int size = 1 + random.nextInt(3);
        for (int at = 0; at < source.length; at += size) {
          final int end = min(at + size, source.length);
          stream.append(source.substring(at, end));
          final String soFar = source.substring(0, end);
          final List<_Placed> streamed = _placedNodes(stream.currentDocument);
          expect(
            _misplaced(streamed, soFar.length, nested: false),
            isNull,
            reason: 'streamed ${_shown(soFar)}',
          );
          if (likeFullParse) {
            expect(
              streamed,
              _placedNodes(engine.parse(soFar)),
              reason: 'streamed ${_shown(soFar)}',
            );
          }
        }
        final List<_Placed> finished = _placedNodes(stream.finish());
        expect(
          _misplaced(finished, source.length, nested: false),
          isNull,
          reason: 'finished ${_shown(source)}',
        );
        if (likeFullParse) {
          expect(
            finished,
            _placedNodes(engine.parse(source)),
            reason: 'finished ${_shown(source)}',
          );
        }

        // The text's end gains and loses a line end, and a random place a
        // piece.
        final int at = random.nextInt(source.length + 1);
        for (final (int offset, String piece) in <(int, String)>[
          (source.length, '\n'),
          (source.length, 'b'),
          (source.length, 'b\n'),
          (at, _normalized(_pieces[random.nextInt(_pieces.length)])),
        ]) {
          final String longer = source.replaceRange(offset, offset, piece);
          final int past = offset + piece.length;
          for (final (String before, String after, int oldEnd, int newEnd)
              in <(String, String, int, int)>[
                (source, longer, offset, past),
                (longer, source, past, offset),
              ]) {
            expect(
              _placedNodes(
                incremental
                    .parseIncremental(
                      after,
                      previousDocument: engine.parse(before),
                      editStartOffset: offset,
                      editOldEndOffset: oldEnd,
                      editNewEndOffset: newEnd,
                    )
                    .document,
              ),
              _placedNodes(engine.parse(after)),
              reason: '${_shown(before)} edited to ${_shown(after)}',
            );
          }
        }
      }
    });
  }

  test('content at the end of the text that the HTML parser moves into a '
      'heading before it lies in the text (mutation: in `_mapOpenBlockNodes`, '
      'take the offsets as they are)', () {
    for (final String source in <String>[
      '# <table><b>x\n<summary>b',
      '# <table><b>x\n<summary>`b`',
    ]) {
      final List<_Placed> nodes = _placedNodes(
        const MarkdownEngine().parse(
          source,
          options: const MarkdownOptions.github(),
        ),
      );
      expect(nodes.first.kind, 'HeadingNode');
      expect(_misplaced(nodes, source.length, nested: false), isNull);
    }
  });

  test('a text that ends the document in an element left open keeps the span '
      'of what it draws, without the spaces after it, with a line end after it '
      'or none (mutations: in `_trimmedTextSpan`, compare the span with the '
      'text alone; take every text with a line end at the end of the source '
      'for one over an added line end)', () {
    final MarkdownOptions github = _presets['github']!;
    final MarkdownOptions definitions = _presets['github, definitionLists']!;
    for (final (
          String source,
          MarkdownOptions options,
          String kind,
          int start,
          int end,
        )
        in <(String, MarkdownOptions, String, int, int)>[
          ('<p>a  ', github, 'TextNode', 3, 4),
          ('<div>  a b  ', github, 'TextNode', 7, 10),
          ('- x <b>a  ', github, 'TextNode', 7, 8),
          // The body of a definition loses its last space, so the line end
          // the text ends with stands for that space.
          ('</div>\n\nterm\n: <p>b ', definitions, 'TextNode', 18, 19),
          ('</div>\n\nmore\n\nterm\n: <h2>b ', definitions, 'TextNode', 25, 26),
          ('<b>term\n: <p>- ', definitions, 'StrongNode', 13, 14),
          ('<b>term\n: <p>  > ', definitions, 'StrongNode', 15, 16),
        ]) {
      for (final String after in <String>['', '\n']) {
        final SourceSpan span = _placedNodes(
          const MarkdownEngine().parse('$source$after', options: options),
        ).lastWhere((_Placed node) => node.kind == kind).span;
        expect(
          (span.startOffset, span.endOffset),
          (start, end),
          reason: _shown('$source$after'),
        );
      }
    }
  });

  test('a text that ends the document one unit shorter than its source, as a '
      'line of it starts with one its block leaves out, keeps its last letter '
      '(mutation: in `_trimmedTextSpan`, trim also a text over an added line '
      'end that is as long as its span)', () {
    for (final (String source, int start) in <(String, int)>[
      ('</div>\n\n> <p>a\n>b', 13),
      ('</div>\n\n> <h2>a\n>b', 14),
      ('<b>term\n: <p>a\n b', 13),
      ('<b>term\n: <p>a \n b', 13),
    ]) {
      final SourceSpan span = _placedNodes(
        const MarkdownEngine().parse(
          source,
          options: _presets['github, definitionLists'],
        ),
      ).lastWhere((_Placed node) => node.kind == 'TextNode').span;
      expect(
        (span.startOffset, span.endOffset),
        (start, source.length),
        reason: _shown(source),
      );
    }
  });

  test('the HTML block that gathers content left open keeps its literal and '
      'its id when the last line gets its line end (mutation: in '
      '`_foldGroup`, end the literal with the span)', () {
    final MarkdownEngine engine = const MarkdownEngine(
      defaultOptions: MarkdownOptions.github(),
    );
    const String source = '</ul>\na';
    final MarkdownDocument before = engine.parse(source);
    final MarkdownDocument after = IncrementalMarkdownParser(engine: engine)
        .parseIncremental(
          '$source\n',
          previousDocument: before,
          editStartOffset: source.length,
          editOldEndOffset: source.length,
          editNewEndOffset: source.length + 1,
        )
        .document;
    final HtmlBlockNode first = before.blocks.single as HtmlBlockNode;
    final HtmlBlockNode second = after.blocks.single as HtmlBlockNode;
    expect(first.literal, '\na\n');
    expect(second.literal, '\na\n');
    expect(second.blockId, first.blockId);
    expect(second.contentIdentity, same(first.contentIdentity));
    expect(first.span.endOffset, source.length);
    expect(second.span.endOffset, source.length + 1);
  });

  test('a last HTML block with no line end after it takes no map step and '
      'reads no more source lines than one with a line end (mutation: a '
      'segment table for the added line end)', () {
    final String source =
        '<div>${List<String>.generate(200, (int i) => '<b>w$i</b> t').join('\n')}';
    (int, int) workOf(String text) {
      final ((_, int steps), int units) = countFoldSourceUnits(
        () => countMappedSpanSteps(
          () => _placedNodes(
            const MarkdownEngine().parse(
              text,
              options: const MarkdownOptions.github(),
            ),
          ),
        ),
      );
      return (steps, units);
    }

    final (int steps, int units) = workOf('$source\n');
    expect(workOf(source), (steps, units));
    expect(steps, 0);
  });
}
