import 'package:markdown_engine/markdown_engine.dart';
import 'package:markdown_engine/src/ast.dart'
    show createBlockedLinkNode, htmlInheritedContextOf;
import 'package:markdown_engine/src/document.dart'
    show debugDocumentHeadingCount, debugDocumentKnownNoHeadings;
import 'package:markdown_engine/src/html_parse_form.dart'
    show HtmlParseFormEmitter;
import 'package:markdown_engine/src/incremental.dart' show fellBackToFullParse;
import 'package:markdown_engine/src/security.dart'
    show countHtmlTreeSanitizerWalks;
import 'package:test/test.dart';

const MarkdownEngine _engine = MarkdownEngine();
const IncrementalMarkdownParser _incremental = IncrementalMarkdownParser(
  engine: _engine,
);

const List<({String name, MarkdownOptions options})> _presets =
    <({String name, MarkdownOptions options})>[
      (name: 'github', options: MarkdownOptions.github()),
      (name: 'githubComment', options: MarkdownOptions.githubComment()),
    ];

const List<int> _chunkSizes = <int>[1, 3];

/// Parses [source] under [options] and exports HTML with optional [render].
String _html(
  String source,
  MarkdownOptions options, {
  MarkdownHtmlRenderOptions? render,
}) => _engine.parse(source, options: options).toHtml(render: render);

/// Streams [source] in fixed code-unit chunks of [chunkSize] and returns the
/// finished document.
MarkdownDocument _stream(
  String source, {
  required MarkdownOptions options,
  required int chunkSize,
}) {
  final StreamingMarkdownController controller = StreamingMarkdownController(
    engine: _engine,
    options: options,
  );
  for (int i = 0; i < source.length; i += chunkSize) {
    final int end = i + chunkSize < source.length
        ? i + chunkSize
        : source.length;
    controller.append(source.substring(i, end));
  }
  return controller.finish();
}

/// Applies an incremental edit to [before] and verifies the resulting source
/// equals [expectedAfter].
IncrementalParseResult _applyEdit(
  String before, {
  required int start,
  required int oldEnd,
  required String insert,
  required String expectedAfter,
  required MarkdownOptions options,
}) {
  final String after =
      before.substring(0, start) + insert + before.substring(oldEnd);
  expect(after, expectedAfter);
  final MarkdownDocument previous = _engine.parse(before, options: options);
  return _incremental.parseIncremental(
    after,
    previousDocument: previous,
    editStartOffset: start,
    editOldEndOffset: oldEnd,
    editNewEndOffset: start + insert.length,
    options: options,
  );
}

List<MarkdownInlineNode> _inlinesOf(MarkdownInlineNode node) => switch (node) {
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

void _expectSameInlineSpans(
  List<MarkdownInlineNode> actual,
  List<MarkdownInlineNode> expected,
  String path,
) {
  expect(actual.length, expected.length, reason: path);
  for (int i = 0; i < actual.length; i++) {
    final MarkdownInlineNode a = actual[i];
    final MarkdownInlineNode b = expected[i];
    final String at = '$path/$i ${a.runtimeType}';
    expect(a.runtimeType, b.runtimeType, reason: at);
    expect(a.span, b.span, reason: at);
    _expectSameInlineSpans(_inlinesOf(a), _inlinesOf(b), at);
  }
}

void _expectSameCells(
  List<TableCellNode> actual,
  List<TableCellNode> expected,
  String path,
) {
  expect(actual.length, expected.length, reason: path);
  for (int i = 0; i < actual.length; i++) {
    final String at = '$path/cell$i';
    expect(actual[i].span, expected[i].span, reason: at);
    _expectSameInlineSpans(
      actual[i].children,
      expected[i].children,
      '$at/inlines',
    );
    _expectSameBlocks(actual[i].blocks, expected[i].blocks, '$at/blocks');
  }
}

void _expectSameBlocks(
  List<MarkdownBlockNode> actual,
  List<MarkdownBlockNode> expected,
  String path,
) {
  expect(actual.length, expected.length, reason: path);
  for (int i = 0; i < actual.length; i++) {
    final MarkdownBlockNode a = actual[i];
    final MarkdownBlockNode b = expected[i];
    final String at = '$path/$i ${a.runtimeType}';
    expect(a.runtimeType, b.runtimeType, reason: at);
    expect(a.span, b.span, reason: at);
    expect(a.contentHash, b.contentHash, reason: at);
    switch (a) {
      case FrontmatterNode() ||
          CodeBlockNode() ||
          ThematicBreakNode() ||
          MathBlockNode():
        break;
      case ParagraphNode():
        _expectSameInlineSpans(a.children, (b as ParagraphNode).children, at);
      case HeadingNode():
        _expectSameInlineSpans(a.children, (b as HeadingNode).children, at);
      case HtmlBlockNode():
        _expectSameBlocks(
          a.resolvedBlocks,
          (b as HtmlBlockNode).resolvedBlocks,
          '$at/resolved',
        );
      case BlockQuoteNode():
        _expectSameBlocks(a.children, (b as BlockQuoteNode).children, at);
      case AlertNode():
        _expectSameBlocks(a.children, (b as AlertNode).children, at);
      case ListNode():
        _expectSameBlocks(a.items, (b as ListNode).items, at);
      case ListItemNode():
        _expectSameBlocks(a.children, (b as ListItemNode).children, at);
      case DetailsBlockNode():
        b as DetailsBlockNode;
        _expectSameInlineSpans(a.summaryInlines, b.summaryInlines, '$at/sum');
        _expectSameBlocks(a.children, b.children, at);
      case FigureBlockNode():
        b as FigureBlockNode;
        _expectSameInlineSpans(a.captionInlines, b.captionInlines, '$at/cap');
        _expectSameBlocks(a.children, b.children, at);
      case AlignedBlockNode():
        _expectSameBlocks(a.children, (b as AlignedBlockNode).children, at);
      case DefinitionListNode():
        b as DefinitionListNode;
        expect(a.groups.length, b.groups.length, reason: at);
        for (int g = 0; g < a.groups.length; g++) {
          final DefinitionGroup ag = a.groups[g];
          final DefinitionGroup bg = b.groups[g];
          expect(ag.span, bg.span, reason: '$at/g$g');
          _expectSameInlineSpans(ag.term, bg.term, '$at/g$g/term');
          expect(
            ag.definitions.length,
            bg.definitions.length,
            reason: '$at/g$g/defs',
          );
          for (int d = 0; d < ag.definitions.length; d++) {
            _expectSameBlocks(
              ag.definitions[d],
              bg.definitions[d],
              '$at/g$g/def$d',
            );
          }
        }
      case TableNode():
        b as TableNode;
        expect(a.captions.length, b.captions.length, reason: '$at/captions');
        for (int c = 0; c < a.captions.length; c++) {
          _expectSameBlocks(a.captions[c], b.captions[c], '$at/cap$c');
        }
        _expectSameCells(a.headers, b.headers, '$at/head');
        expect(a.rows.length, b.rows.length, reason: '$at/rows');
        for (int r = 0; r < a.rows.length; r++) {
          _expectSameCells(a.rows[r], b.rows[r], '$at/row$r');
        }
      case FootnoteSectionNode():
        _expectSameBlocks(
          a.definitions,
          (b as FootnoteSectionNode).definitions,
          at,
        );
      case FootnoteDefinitionNode():
        _expectSameBlocks(
          a.children,
          (b as FootnoteDefinitionNode).children,
          at,
        );
    }
  }
}

void _expectSameOutline(
  List<MarkdownOutlineItem> actual,
  List<MarkdownOutlineItem> expected,
  String label,
) {
  expect(actual.length, expected.length, reason: label);
  for (int i = 0; i < actual.length; i++) {
    expect(actual[i].slug, expected[i].slug, reason: '$label[$i].slug');
    expect(actual[i].text, expected[i].text, reason: '$label[$i].text');
    expect(actual[i].span, expected[i].span, reason: '$label[$i].span');
  }
}

/// Verifies full parity between [actual] and [expected] across HTML output,
/// block runtime types, spans, and content hashes at every depth, inline
/// spans, and outline items.
void _expectDocumentParity(
  MarkdownDocument actual,
  MarkdownDocument expected,
  String label,
) {
  expect(actual.toHtml(), expected.toHtml(), reason: '$label toHtml');
  _expectSameBlocks(actual.blocks, expected.blocks, '$label blocks');
  _expectSameOutline(actual.outline, expected.outline, '$label outline');
}

/// Verifies streaming [source] by every chunk size in [_chunkSizes] matches
/// a full parse under [options].
void _expectStreamParity(
  String source, {
  required MarkdownOptions options,
  required String presetName,
}) {
  final MarkdownDocument full = _engine.parse(source, options: options);
  for (final int chunkSize in _chunkSizes) {
    final MarkdownDocument streamed = _stream(
      source,
      options: options,
      chunkSize: chunkSize,
    );
    _expectDocumentParity(
      streamed,
      full,
      '$presetName stream($chunkSize) "$source"',
    );
  }
}

List<SourceSpan> _textSpansInBlocks(List<MarkdownBlockNode> blocks) {
  final List<SourceSpan> out = <SourceSpan>[];
  void visitInlines(List<MarkdownInlineNode> inlines) {
    for (final MarkdownInlineNode node in inlines) {
      if (node is TextNode) {
        out.add(node.span);
      } else {
        visitInlines(_inlinesOf(node));
      }
    }
  }

  void visitBlocks(List<MarkdownBlockNode> list) {
    for (final MarkdownBlockNode block in list) {
      switch (block) {
        case ParagraphNode():
          visitInlines(block.children);
        case HeadingNode():
          visitInlines(block.children);
        case HtmlBlockNode():
          visitBlocks(block.resolvedBlocks);
        case BlockQuoteNode():
          visitBlocks(block.children);
        case AlertNode():
          visitBlocks(block.children);
        case ListNode():
          visitBlocks(block.items);
        case ListItemNode():
          visitBlocks(block.children);
        case DetailsBlockNode():
          visitInlines(block.summaryInlines);
          visitBlocks(block.children);
        case FigureBlockNode():
          visitInlines(block.captionInlines);
          visitBlocks(block.children);
        case AlignedBlockNode():
          visitBlocks(block.children);
        case DefinitionListNode():
          for (final DefinitionGroup g in block.groups) {
            visitInlines(g.term);
            for (final List<MarkdownBlockNode> def in g.definitions) {
              visitBlocks(def);
            }
          }
        case TableNode():
          for (final List<MarkdownBlockNode> cap in block.captions) {
            visitBlocks(cap);
          }
          for (final TableCellNode cell in block.headers) {
            visitInlines(cell.children);
            visitBlocks(cell.blocks);
          }
          for (final List<TableCellNode> row in block.rows) {
            for (final TableCellNode cell in row) {
              visitInlines(cell.children);
              visitBlocks(cell.blocks);
            }
          }
        case FootnoteSectionNode():
          visitBlocks(block.definitions);
        case FootnoteDefinitionNode():
          visitBlocks(block.children);
        case FrontmatterNode() ||
            CodeBlockNode() ||
            ThematicBreakNode() ||
            MathBlockNode():
          break;
      }
    }
  }

  visitBlocks(blocks);
  return out;
}

List<LinkNode> _collectLinkNodes(List<MarkdownBlockNode> blocks) {
  final List<LinkNode> out = <LinkNode>[];
  void visitInlines(List<MarkdownInlineNode> inlines) {
    for (final MarkdownInlineNode node in inlines) {
      if (node is LinkNode) {
        out.add(node);
      }
      visitInlines(_inlinesOf(node));
    }
  }

  void visitBlocks(List<MarkdownBlockNode> list) {
    for (final MarkdownBlockNode block in list) {
      switch (block) {
        case ParagraphNode():
          visitInlines(block.children);
        case HeadingNode():
          visitInlines(block.children);
        case HtmlBlockNode():
          visitBlocks(block.resolvedBlocks);
        case BlockQuoteNode():
          visitBlocks(block.children);
        case AlertNode():
          visitBlocks(block.children);
        case ListNode():
          visitBlocks(block.items);
        case ListItemNode():
          visitBlocks(block.children);
        case DetailsBlockNode():
          visitInlines(block.summaryInlines);
          visitBlocks(block.children);
        case FigureBlockNode():
          visitInlines(block.captionInlines);
          visitBlocks(block.children);
        case AlignedBlockNode():
          visitBlocks(block.children);
        case DefinitionListNode():
          for (final DefinitionGroup g in block.groups) {
            visitInlines(g.term);
            for (final List<MarkdownBlockNode> def in g.definitions) {
              visitBlocks(def);
            }
          }
        case TableNode():
          for (final List<MarkdownBlockNode> cap in block.captions) {
            visitBlocks(cap);
          }
          for (final TableCellNode cell in block.headers) {
            visitInlines(cell.children);
            visitBlocks(cell.blocks);
          }
          for (final List<TableCellNode> row in block.rows) {
            for (final TableCellNode cell in row) {
              visitInlines(cell.children);
              visitBlocks(cell.blocks);
            }
          }
        case FootnoteSectionNode():
          visitBlocks(block.definitions);
        case FootnoteDefinitionNode():
          visitBlocks(block.children);
        case FrontmatterNode() ||
            CodeBlockNode() ||
            ThematicBreakNode() ||
            MathBlockNode():
          break;
      }
    }
  }

  visitBlocks(blocks);
  return out;
}

String _ddSlice(String html) {
  final int start = html.indexOf('<dd>');
  final int end = html.indexOf('</dd>', start < 0 ? 0 : start);
  expect(start, greaterThanOrEqualTo(0), reason: html);
  expect(end, greaterThan(start), reason: html);
  return html.substring(start, end + '</dd>'.length);
}

MarkdownDocument _streamOneChar(
  String source, {
  required MarkdownOptions options,
}) {
  final StreamingMarkdownController controller = StreamingMarkdownController(
    options: options,
  );
  for (int i = 0; i < source.length; i++) {
    controller.append(source[i]);
  }
  controller.finish();
  return controller.document;
}

/// A source, its export under the github preset, and its export under the
/// githubComment preset where that differs.
typedef _PartCase = ({String source, String github, String? comment});

/// The tag names of the raw elements [block] inherits, outermost first.
List<String> _contextTags(MarkdownBlockNode block) => <String>[
  for (final wrapper
      in htmlInheritedContextOf(block)?.wrappers ?? const <Never>[])
    wrapper.tagName,
];

/// One line for each of [blocks] with its type, span, lines and block id,
/// and below a definition list one for each group and each of its blocks.
List<String> _outlineOfBlocks(
  List<MarkdownBlockNode> blocks, {
  String indent = '',
}) {
  String at(SourceSpan s) =>
      '${s.startOffset}..${s.endOffset} L${s.startLine}-${s.endLine}';
  return <String>[
    for (final MarkdownBlockNode b in blocks) ...<String>[
      '$indent${b.runtimeType} ${at(b.span)} ${b.blockId}',
      if (b is DefinitionListNode)
        for (final DefinitionGroup g in b.groups) ...<String>[
          '$indent  group ${at(g.span)}',
          for (final List<MarkdownBlockNode> d in g.definitions)
            ..._outlineOfBlocks(d, indent: '$indent    '),
        ],
    ],
  ];
}

/// Parses the first of [sources], then reaches each later one by an edit of
/// the document before it, and verifies every result against a full parse.
void _expectChainParity(
  List<String> sources, {
  required MarkdownOptions options,
}) {
  MarkdownDocument document = _engine.parse(sources.first, options: options);
  for (int i = 1; i < sources.length; i++) {
    final String before = sources[i - 1];
    final String after = sources[i];
    final int shorter = before.length < after.length
        ? before.length
        : after.length;
    int start = 0;
    while (start < shorter &&
        before.codeUnitAt(start) == after.codeUnitAt(start)) {
      start++;
    }
    int tail = 0;
    while (tail < shorter - start &&
        before.codeUnitAt(before.length - 1 - tail) ==
            after.codeUnitAt(after.length - 1 - tail)) {
      tail++;
    }
    document = _incremental
        .parseIncremental(
          after,
          previousDocument: document,
          editStartOffset: start,
          editOldEndOffset: before.length - tail,
          editNewEndOffset: after.length - tail,
          options: options,
        )
        .document;
    _expectDocumentParity(
      document,
      _engine.parse(after, options: options),
      'edit $i to "$after"',
    );
  }
}

/// Verifies edits before, inside and after [source] against a full parse:
/// a paragraph put in front, a letter typed at each line's end and taken
/// out again, and a paragraph put behind.
void _expectEditParity(
  String source, {
  required MarkdownOptions options,
  required String label,
}) {
  final List<String> sources = <String>[
    source,
    'more\n\n$source',
    source,
    for (int i = 0; i < source.length; i++)
      if (source.codeUnitAt(i) == 0x0A) ...<String>[
        '${source.substring(0, i)}q${source.substring(i)}',
        source,
      ],
    '$source\n\nlast',
  ];
  _expectChainParity(sources, options: options);
}

void main() {
  group('bare anchors', () {
    for (final ({String name, MarkdownOptions options}) preset in _presets) {
      final MarkdownOptions options = preset.options;
      final String name = preset.name;

      test('$name: inline and block bare anchors drop the tag', () {
        final (String html, int walks) = countHtmlTreeSanitizerWalks(
          () => _engine.parse('x <a>y</a>', options: options).toHtml(),
        );
        expect(walks, 2);
        expect(html, '<p>x y</p>\n');
        expect(
          _engine.parse('<p><a>y</a></p>', options: options).toHtml(),
          '<p>y</p>\n',
        );

        _expectStreamParity('x <a>y</a>', options: options, presetName: name);
        _expectStreamParity(
          '<p><a>y</a></p>',
          options: options,
          presetName: name,
        );
      });

      test('$name: streamed bare anchor runs match full parse', () {
        for (final String source in const <String>[
          '<a>\n\ne',
          '<p>\n\n<a>',
          '<a>\n<b>\n\nq\n',
        ]) {
          final MarkdownDocument full = _engine.parse(source, options: options);
          expect(full.toHtml(), isNot(contains('<a>')), reason: source);
          expect(full.toHtml(), isNot(contains('</a>')), reason: source);
          _expectStreamParity(source, options: options, presetName: name);
        }
      });

      test('$name: edited bare anchor runs match full parse', () {
        final IncrementalParseResult editDiv = _applyEdit(
          '<div>\n\n<a>\n',
          start: 10,
          oldEnd: 11,
          insert: '',
          expectedAfter: '<div>\n\n<a>',
          options: options,
        );
        final MarkdownDocument fullDiv = _engine.parse(
          '<div>\n\n<a>',
          options: options,
        );
        expect(fullDiv.toHtml(), isNot(contains('<a>')));
        _expectDocumentParity(editDiv.document, fullDiv, '$name edit div a');
        _expectStreamParity('<div>\n\n<a>', options: options, presetName: name);

        final IncrementalParseResult editQuote = _applyEdit(
          '<a>\n\n>\n',
          start: 5,
          oldEnd: 5,
          insert: '\n',
          expectedAfter: '<a>\n\n\n>\n',
          options: options,
        );
        final MarkdownDocument fullQuote = _engine.parse(
          '<a>\n\n\n>\n',
          options: options,
        );
        expect(fullQuote.toHtml(), isNot(contains('<a>')));
        _expectDocumentParity(
          editQuote.document,
          fullQuote,
          '$name edit quote a',
        );
        _expectStreamParity('<a>\n\n\n>\n', options: options, presetName: name);
      });

      test('$name: bare outer anchor drops while Markdown link stays', () {
        const String source = '<a>\n\n[x](https://example.com)';
        final MarkdownDocument full = _engine.parse(source, options: options);
        expect(full.toHtml(), isNot(contains('<a>')));
        expect(full.toHtml(), contains('<a href="https://example.com">x</a>'));
        _expectStreamParity(source, options: options, presetName: name);

        final MarkdownOptions noRelative = options.copyWith(
          urlPolicy: const MarkdownUrlPolicy(allowRelative: false),
        );
        final MarkdownDocument fullStrict = _engine.parse(
          source,
          options: noRelative,
        );
        expect(fullStrict.toHtml(), isNot(contains('<a>')));
        expect(
          fullStrict.toHtml(),
          contains('<a href="https://example.com">x</a>'),
        );
        _expectStreamParity(
          source,
          options: noRelative,
          presetName: '$name noRelative',
        );
      });

      test('$name: anchors with name or href stay without a walk', () {
        for (final (String source, String expectedHtml) in <(String, String)>[
          ('<a name="n">y</a>', '<p><a name="user-content-n">y</a></p>\n'),
          ('<a href="u">y</a>', '<p><a href="u">y</a></p>\n'),
        ]) {
          final (String html, int walks) = countHtmlTreeSanitizerWalks(
            () => _engine.parse(source, options: options).toHtml(),
          );
          expect(walks, 0, reason: source);
          expect(html, expectedHtml, reason: source);
          _expectStreamParity(source, options: options, presetName: name);
        }
      });

      test('$name: Markdown-origin elements avoid sanitizer walks', () {
        // Catches markdownOrigin: false in HtmlInsertionSanitizer.noteElement
        // (FootnoteSectionNode feeds a Markdown-origin <section> with empty
        // attributes inside an open <div>).
        final (String fnHtml, int fnWalks) = countHtmlTreeSanitizerWalks(
          () => _html('<div>\n\na[^1]\n\n[^1]: b\n', options),
        );
        expect(fnWalks, 0);
        expect(fnHtml, contains('<div>'));
        expect(fnHtml, contains('data-footnotes'));

        // Catches markdownOrigin: false in HtmlInsertionSanitizer.finish
        // (LinkNode feeds a Markdown-origin <a href=""> whose dummy href is
        // stripped under allowRelative: false).
        final MarkdownOptions noRelative = options.copyWith(
          urlPolicy: const MarkdownUrlPolicy(allowRelative: false),
        );
        final (String linkHtml, int linkWalks) = countHtmlTreeSanitizerWalks(
          () => _html('<b>[x](https://example.com)</b>', noRelative),
        );
        expect(linkWalks, 0);
        expect(linkHtml, '<p><b><a href="https://example.com">x</a></b></p>\n');
      });
    }
  });

  group('gained text origins on converged edit', () {
    for (final ({String name, MarkdownOptions options}) preset in _presets) {
      final MarkdownOptions options = preset.options;
      final String name = preset.name;

      test('$name: list-form gained origins shift offset and line', () {
        const String before = '<select>a\n\n\nk';
        const String after = '<select>a\n\n5\n\nk';
        final IncrementalParseResult edited = _applyEdit(
          before,
          start: 11,
          oldEnd: 11,
          insert: '5\n',
          expectedAfter: after,
          options: options,
        );
        expect(fellBackToFullParse(edited), isFalse);
        final MarkdownDocument full = _engine.parse(after, options: options);
        _expectDocumentParity(edited.document, full, '$name edit select list');

        final ParagraphNode para =
            edited.document.blocks.single as ParagraphNode;
        final TextNode text = para.children.single as TextNode;
        expect(
          text.span,
          const SourceSpan(
            startOffset: 8,
            endOffset: 15,
            startLine: 1,
            endLine: 5,
          ),
        );
        _expectStreamParity(after, options: options, presetName: name);
      });

      test('$name: single-node gained origin shifts offset and line', () {
        // Catches returning unshifted node (or zeroing offsetDelta/lineDelta)
        // in the single-node branch of _gainedOrigins.
        const String before = '<select>\na\n\n\nk';
        const String after = '<select>\na\n\n5\n\nk';
        final IncrementalParseResult edited = _applyEdit(
          before,
          start: 12,
          oldEnd: 12,
          insert: '5\n',
          expectedAfter: after,
          options: options,
        );
        expect(fellBackToFullParse(edited), isFalse);
        final MarkdownDocument full = _engine.parse(after, options: options);
        _expectDocumentParity(
          edited.document,
          full,
          '$name edit select single',
        );

        final List<SourceSpan> spans = _textSpansInBlocks(
          edited.document.blocks,
        );
        expect(spans, isNotEmpty);
        expect(spans.last.endOffset, 16);
        expect(spans.last.endLine, 6);
        _expectStreamParity(after, options: options, presetName: name);
      });

      test('$name: zero-offset line-only delta shifts gained origins', () {
        // Catches dropping `|| lineDelta != 0` from `shifts` in _gainedOrigins.
        const String before = '<select>a\n\n56\n\nk';
        const String after = '<select>a\n\n5\n\n\nk';
        final IncrementalParseResult edited = _applyEdit(
          before,
          start: 12,
          oldEnd: 13,
          insert: '\n',
          expectedAfter: after,
          options: options,
        );
        expect(fellBackToFullParse(edited), isFalse);
        final MarkdownDocument full = _engine.parse(after, options: options);
        _expectDocumentParity(
          edited.document,
          full,
          '$name edit select line-only',
        );

        final ParagraphNode para =
            edited.document.blocks.single as ParagraphNode;
        final TextNode text = para.children.single as TextNode;
        expect(text.text, 'a5k');
        expect(
          text.span,
          const SourceSpan(
            startOffset: 8,
            endOffset: 16,
            startLine: 1,
            endLine: 6,
          ),
        );
        _expectStreamParity(after, options: options, presetName: name);
      });

      test('$name: multi-origin boundary slices at entry.textOrigins', () {
        // Catches replacing `entry.textOrigins < 0 ? 1 : entry.textOrigins`
        // with `1` in _gainedOrigins when entry.textOrigins == 2.
        const String before = '<select>a\n\nb\n\n\nk';
        const String after = '<select>a\n\nb\n\n5\n\nk';
        final IncrementalParseResult edited = _applyEdit(
          before,
          start: 14,
          oldEnd: 14,
          insert: '5\n',
          expectedAfter: after,
          options: options,
        );
        expect(fellBackToFullParse(edited), isFalse);
        final MarkdownDocument full = _engine.parse(after, options: options);
        _expectDocumentParity(
          edited.document,
          full,
          '$name edit select multi-origin',
        );

        final ParagraphNode para =
            edited.document.blocks.single as ParagraphNode;
        final TextNode text = para.children.single as TextNode;
        expect(text.text, 'ab5k');
        expect(
          text.span,
          const SourceSpan(
            startOffset: 8,
            endOffset: 18,
            startLine: 1,
            endLine: 7,
          ),
        );
        _expectStreamParity(after, options: options, presetName: name);
      });
    }
  });

  group('outline after raw inline and folded HTML headings', () {
    for (final ({String name, MarkdownOptions options}) preset in _presets) {
      final MarkdownOptions options = preset.options;
      final String name = preset.name;
      final bool slugsOn = options.headingSlugs;

      test('$name: inline raw heading parsed, streamed, and edited', () {
        const String source = 'x<h1>y</h1>';
        final MarkdownDocument full = _engine.parse(source, options: options);
        if (slugsOn) {
          expect(full.outline, hasLength(1));
          expect(full.outline.single.slug, 'y');
          expect(full.outline.single.text, 'y');
          expect(
            full.outline.single.span,
            const SourceSpan(
              startOffset: 1,
              endOffset: 11,
              startLine: 1,
              endLine: 1,
            ),
          );
        } else {
          expect(full.outline, isEmpty);
        }
        _expectStreamParity(source, options: options, presetName: name);

        final IncrementalParseResult edited = _applyEdit(
          'x',
          start: 1,
          oldEnd: 1,
          insert: '<h1>y</h1>',
          expectedAfter: source,
          options: options,
        );
        _expectDocumentParity(edited.document, full, '$name edit x->h1');

        const String fallbackBefore = '[^a]\n\n[^a]: note\n\nx';
        const String fallbackAfter = '[^a]\n\n[^a]: note\n\nx<h1>y</h1>';
        final IncrementalParseResult fallbackEdit = _applyEdit(
          fallbackBefore,
          start: fallbackBefore.length,
          oldEnd: fallbackBefore.length,
          insert: '<h1>y</h1>',
          expectedAfter: fallbackAfter,
          options: options,
        );
        expect(fellBackToFullParse(fallbackEdit), isTrue);
        final MarkdownDocument fullFallback = _engine.parse(
          fallbackAfter,
          options: options,
        );
        _expectDocumentParity(
          fallbackEdit.document,
          fullFallback,
          '$name fallback edit x->h1',
        );
      });

      test('$name: raw heading inside GFM pipe table cell', () {
        const String source = '| <h1>y</h1> |\n|---|';
        final MarkdownDocument full = _engine.parse(source, options: options);
        if (slugsOn) {
          expect(full.outline, hasLength(1));
          expect(full.outline.single.slug, 'y');
          expect(full.outline.single.text, 'y');
        } else {
          expect(full.outline, isEmpty);
        }
        _expectStreamParity(source, options: options, presetName: name);
      });

      test('$name: folded div closing pre exposes h2 in outline', () {
        const String before = '<div>\n\n<pre\n\n\n\n\n\n>\n\n</div>\n\n';
        const String source = '<div>\n\n<pre\n\n\n\n\n\n>\n\n</div>\n\n<h2>\n';
        final MarkdownDocument full = _engine.parse(source, options: options);
        expect(debugDocumentKnownNoHeadings(full), isFalse);
        expect(debugDocumentHeadingCount(full), -1);
        if (slugsOn) {
          expect(full.outline, hasLength(1));
          expect(full.outline.single.level, 2);
          expect(full.outline.single.slug, '');
          expect(full.outline.single.text, '');
          expect(full.outline.single.span.startOffset, 28);
          expect(full.outline.single.span.endOffset, 33);
          expect(full.outline.single.span.startLine, 13);
        } else {
          expect(full.outline, isEmpty);
        }
        _expectStreamParity(source, options: options, presetName: name);

        final IncrementalParseResult edited = _applyEdit(
          before,
          start: before.length,
          oldEnd: before.length,
          insert: '<h2>\n',
          expectedAfter: source,
          options: options,
        );
        _expectDocumentParity(edited.document, full, '$name edit fold h2');
      });

      test('$name: paragraph split around h2 appears in outline', () {
        const String source = 'a <h2>t</h2> b';
        final MarkdownDocument full = _engine.parse(source, options: options);
        if (slugsOn) {
          expect(full.outline, hasLength(1));
          expect(full.outline.single.level, 2);
          expect(full.outline.single.slug, 't');
          expect(full.outline.single.text, 't');
          expect(
            full.outline.single.span,
            const SourceSpan(
              startOffset: 2,
              endOffset: 12,
              startLine: 1,
              endLine: 1,
            ),
          );
        } else {
          expect(full.outline, isEmpty);
        }
        _expectStreamParity(source, options: options, presetName: name);
      });

      test('$name: explicit id on raw inline and folded HTML headings', () {
        for (final String source in const <String>[
          'x<h1 id="a">y</h1>',
          'p\n\nx<h1 id="a">y</h1>',
          '<div>\n\n<h1 id="a">y</h1>\n\n</div>',
        ]) {
          final MarkdownDocument full = _engine.parse(source, options: options);
          expect(full.outline, hasLength(1), reason: source);
          expect(full.outline.single.slug, 'a', reason: source);
          expect(full.outline.single.text, 'y', reason: source);
          _expectStreamParity(source, options: options, presetName: name);
        }

        const String dedupSource = 'x<h1 id="a">y</h1>\n\n# y';
        final MarkdownDocument dedupFull = _engine.parse(
          dedupSource,
          options: options,
        );
        if (slugsOn) {
          expect(
            dedupFull.outline.map((MarkdownOutlineItem o) => o.slug).toList(),
            <String>['a', 'y'],
          );
        } else {
          expect(
            dedupFull.outline.map((MarkdownOutlineItem o) => o.slug).toList(),
            <String>['a'],
          );
        }
        _expectStreamParity(dedupSource, options: options, presetName: name);
      });

      test('$name: heading-free documents stay empty and keep fast facts', () {
        for (final String source in const <String>[
          'Plain paragraph.\n\nSecond paragraph.\n',
          '<div>\n\nhello\n\n</div>\n',
        ]) {
          final MarkdownDocument full = _engine.parse(source, options: options);
          expect(debugDocumentKnownNoHeadings(full), isTrue, reason: source);
          expect(debugDocumentHeadingCount(full), 0, reason: source);
          expect(full.outline, isEmpty, reason: source);
          _expectStreamParity(source, options: options, presetName: name);
        }

        const String plainHeadings = '# One\n\n## Two\n';
        final MarkdownDocument headingsDoc = _engine.parse(
          plainHeadings,
          options: options,
        );
        expect(debugDocumentKnownNoHeadings(headingsDoc), isFalse);
        expect(debugDocumentHeadingCount(headingsDoc), 2);
        _expectStreamParity(plainHeadings, options: options, presetName: name);
      });

      test(
        '$name: nested explicit HTML heading id does not collide when streamed',
        () {
          // Catches keeping inHtmlBlock in _walkSettledHeadingTexts.
          const String source = '> x<h1 id="a">y</h1>\n\n# y';
          final List<String> expectedSlugs = slugsOn
              ? <String>['a', 'y']
              : <String>['a'];
          final MarkdownDocument full = _engine.parse(source, options: options);
          expect(
            full.outline.map((MarkdownOutlineItem o) => o.slug).toList(),
            expectedSlugs,
          );
          for (final int chunkSize in _chunkSizes) {
            final MarkdownDocument streamed = _stream(
              source,
              options: options,
              chunkSize: chunkSize,
            );
            expect(
              streamed.outline.map((MarkdownOutlineItem o) => o.slug).toList(),
              expectedSlugs,
              reason: '$name stream($chunkSize)',
            );
            _expectDocumentParity(streamed, full, '$name stream($chunkSize)');
          }
        },
      );

      test(
        '$name: active explicit HTML heading id does not seed footnote slugs',
        () {
          // Catches reverting _activeHeadingTexts to opts.explicitHeadingIds.
          const String source = '[^a]: # y\n\np\n\nx<h1 id="a">y</h1> [^a]';
          final List<String> expectedSlugs = slugsOn
              ? <String>['a', 'y']
              : <String>['a'];
          final MarkdownDocument full = _engine.parse(source, options: options);
          expect(
            full.outline.map((MarkdownOutlineItem o) => o.slug).toList(),
            expectedSlugs,
          );
          for (final int chunkSize in _chunkSizes) {
            final MarkdownDocument streamed = _stream(
              source,
              options: options,
              chunkSize: chunkSize,
            );
            expect(
              streamed.outline.map((MarkdownOutlineItem o) => o.slug).toList(),
              expectedSlugs,
              reason: '$name stream($chunkSize)',
            );
            _expectDocumentParity(streamed, full, '$name stream($chunkSize)');
          }
        },
      );

      test(
        '$name: heading inside removed HTML container marks heading count unknown',
        () {
          // Catches mutating `_resolvedHeadingCount == 0 && !runIndex.convertsHeadings`
          // to `!runIndex.convertsHeadings ? _resolvedHeadingCount : -1`.
          const String source = '<video>\n\n# H\n</video>\n\np';
          final MarkdownDocument full = _engine.parse(source, options: options);
          expect(debugDocumentHeadingCount(full), -1);
          expect(debugDocumentKnownNoHeadings(full), isFalse);
          if (options.githubSurface == MarkdownGithubSurface.fileView) {
            expect(full.outline, isEmpty);
          }
          _expectStreamParity(source, options: options, presetName: name);
        },
      );

      test(
        '$name: heading-free footnote fallback edit keeps known-no-headings fact',
        () {
          // Catches omitting headingCount: phase2.headingCount in
          // IncrementalMarkdownParser._fullReparseWithWindow.
          const String before = '[^a]\n\n[^a]: note\n\nx';
          const String after = '[^a]\n\n[^a]: note\n\nxy';
          final IncrementalParseResult edited = _applyEdit(
            before,
            start: before.length,
            oldEnd: before.length,
            insert: 'y',
            expectedAfter: after,
            options: options,
          );
          expect(fellBackToFullParse(edited), isTrue);
          expect(debugDocumentKnownNoHeadings(edited.document), isTrue);
          expect(debugDocumentHeadingCount(edited.document), 0);
          expect(edited.document.outline, isEmpty);
        },
      );
    }
  });

  group('refused Markdown links', () {
    for (final ({String name, MarkdownOptions options}) preset in _presets) {
      final MarkdownOptions options = preset.options;
      final String name = preset.name;

      test('$name: refused destination unwraps <a> and title', () {
        const String plain = 'x [y](javascript:f(1)) z';
        final MarkdownDocument plainDoc = _engine.parse(
          plain,
          options: options,
        );
        expect(plainDoc.toHtml(), '<p>x y z</p>\n');
        final ParagraphNode plainPara = plainDoc.blocks.single as ParagraphNode;
        expect(plainPara.children[1], isA<LinkNode>());
        _expectStreamParity(plain, options: options, presetName: name);

        const String openBlock = '<b>x [y](javascript:f(1)) z</b>';
        final MarkdownDocument openDoc = _engine.parse(
          openBlock,
          options: options,
        );
        expect(openDoc.toHtml(), '<p><b>x y z</b></p>\n');
        final ParagraphNode openPara = openDoc.blocks.single as ParagraphNode;
        expect(openPara.children.whereType<LinkNode>(), hasLength(1));
        _expectStreamParity(openBlock, options: options, presetName: name);

        expect(
          _html('x [y](javascript:f(1) "tip") z', options),
          '<p>x y z</p>\n',
        );
        expect(
          _html('<b>x [y](javascript:f(1) "tip") z</b>', options),
          '<p><b>x y z</b></p>\n',
        );
      });

      test('$name: linkFilter refusal unwraps <a> and title', () {
        final MarkdownHtmlRenderOptions render = MarkdownHtmlRenderOptions(
          linkFilter: (String u) => !u.contains('blocked.example'),
        );
        expect(
          _html(
            'x [y](https://blocked.example/a "tip") [ok](https://ok.example) z',
            options,
            render: render,
          ),
          '<p>x y <a href="https://ok.example">ok</a> z</p>\n',
        );
        expect(
          _html(
            '<b>x [y](https://blocked.example/a "tip") z</b>',
            options,
            render: render,
          ),
          '<p><b>x y z</b></p>\n',
        );
      });

      test('$name: refused link keeps emphasis and image children', () {
        expect(
          _html('x [*y*](javascript:f(1)) z', options),
          '<p>x <em>y</em> z</p>\n',
        );
        expect(
          _html('<b>x [*y*](javascript:f(1)) z</b>', options),
          '<p><b>x <em>y</em> z</b></p>\n',
        );
        expect(
          _html('[a ![i](https://e.org/i.png)](javascript:x)', options),
          '<p>a <img src="https://e.org/i.png" alt="i" /></p>\n',
        );
        expect(
          _html('<b>[a ![i](https://e.org/i.png)](javascript:x)</b>', options),
          '<p><b>a <img src="https://e.org/i.png" alt="i" /></b></p>\n',
        );
      });

      test('$name: refused link children are not treated as inside <a>', () {
        final ParagraphNode directPara = ParagraphNode(
          blockId: 'p-blocked',
          children: const <MarkdownInlineNode>[
            LinkNode(
              destination: 'javascript:x',
              children: <MarkdownInlineNode>[
                AnchorInlineNode('k'),
                LinkNode(
                  destination: 'https://e.org',
                  children: <MarkdownInlineNode>[TextNode('inner')],
                ),
              ],
            ),
          ],
        );
        final HtmlRenderer renderer = HtmlRenderer(options: options);
        expect(
          renderer.render(<MarkdownBlockNode>[directPara]),
          '<p><a id="user-content-k"></a><a href="https://e.org">inner</a></p>\n',
        );

        final MarkdownOptions engineTagSet = options.copyWith(
          htmlTagSet: MarkdownHtmlTagSet.engine,
        );
        expect(
          _html('<b>[a <u id="k">b</u>](javascript:x)</b>', engineTagSet),
          '<p><b>a <a id="user-content-k"></a><u>b</u></b></p>\n',
        );
      });

      test('$name: refused link with id or name keeps <a>', () {
        expect(
          _html('<a href="javascript:x" id="k">y</a>', options),
          '<p><a id="user-content-k">y</a></p>\n',
        );
        expect(
          _html('<a href="javascript:x" name="n">y</a>', options),
          '<p><a name="user-content-n">y</a></p>\n',
        );
        final HtmlRenderer renderer = HtmlRenderer(options: options);
        expect(
          renderer.render(<MarkdownBlockNode>[
            ParagraphNode(
              blockId: 'p-id',
              children: <MarkdownInlineNode>[
                createBlockedLinkNode(
                  anchorId: 'k',
                  anchorName: null,
                  children: const <MarkdownInlineNode>[TextNode('y')],
                ),
              ],
            ),
          ]),
          '<p><a id="user-content-k">y</a></p>\n',
        );
        expect(
          renderer.render(<MarkdownBlockNode>[
            ParagraphNode(
              blockId: 'p-name',
              children: <MarkdownInlineNode>[
                createBlockedLinkNode(
                  anchorId: null,
                  anchorName: 'n',
                  children: const <MarkdownInlineNode>[TextNode('y')],
                ),
              ],
            ),
          ]),
          '<p><a name="user-content-n">y</a></p>\n',
        );
      });

      test('$name: empty destination keeps <a href="">', () {
        expect(_html('[x]()', options), '<p><a href="">x</a></p>\n');
        expect(
          _html('<b>[x]()</b>', options),
          '<p><b><a href="">x</a></b></p>\n',
        );
      });

      test('$name: definition list agrees inside and outside HTML', () {
        final MarkdownOptions withDl = options.copyWith(definitionLists: true);
        expect(
          _html('t\n: [x](javascript:x)', withDl),
          '<dl>\n<dt>t</dt>\n<dd>x</dd>\n</dl>\n',
        );
        expect(
          _html('<div>\n\nt\n: [x](javascript:x)\n\n</div>', withDl),
          '<div>\n<dl>\n<dt>t</dt>\n<dd>x</dd>\n</dl>\n</div>\n',
        );
      });

      test(
        '$name: definition list wrappers drop refused links under linkFilter and URL policy',
        () {
          final MarkdownOptions withDl = options.copyWith(
            definitionLists: true,
          );
          final MarkdownHtmlRenderOptions render = MarkdownHtmlRenderOptions(
            linkFilter: (String u) => !u.contains('blocked.example'),
          );
          const List<({String open, String close})> wrappers =
              <({String open, String close})>[
                (open: 'em', close: 'em'),
                (open: 'strong', close: 'strong'),
                (open: 'code', close: 'code'),
                (open: 'table', close: 'table'),
                (open: 'a href="https://ok.example/"', close: 'a'),
                (open: 'div', close: 'div'),
                (open: 'b', close: 'b'),
              ];
          for (final ({String open, String close}) w in wrappers) {
            final String filterSource =
                '<${w.open}>\n\nt\n: [x](https://blocked.example/a "tip")\n\n</${w.close}>';
            final String filteredHtml = _html(
              filterSource,
              withDl,
              render: render,
            );
            final String filteredDd = _ddSlice(filteredHtml);
            expect(filteredDd, isNot(contains('<a')), reason: w.open);
            expect(filteredDd, isNot(contains('title')), reason: w.open);
            expect(filteredDd, contains('x'), reason: w.open);

            final String policySource =
                '<${w.open}>\n\nt\n: [x](javascript:f(1) "tip")\n\n</${w.close}>';
            final String policyHtml = _html(policySource, withDl);
            final String policyDd = _ddSlice(policyHtml);
            expect(policyDd, isNot(contains('<a')), reason: w.open);
            expect(policyDd, isNot(contains('title')), reason: w.open);
            expect(policyDd, contains('x'), reason: w.open);

            if (w.open == 'em') {
              const String expectedEm =
                  '<em>\n<dl>\n<dt>t</dt>\n<dd>x</dd>\n</dl>\n</em>\n';
              expect(filteredHtml, expectedEm);
              expect(policyHtml, expectedEm);
            }
          }

          // Disturbed list (raw inline HTML inside <dd>) converts through
          // _appendDefinitionList and still drops refused Markdown links.
          const String disturbedFilter =
              '<em>\n\nt\n: <b>[x](https://blocked.example/a "tip")</b>\n\n</em>';
          final MarkdownDocument disturbedDoc = _engine.parse(
            disturbedFilter,
            options: withDl,
          );
          expect(
            disturbedDoc.toHtml(render: render),
            '<em>\n<dl>\n<dt>t</dt>\n<dd><b>x</b></dd>\n</dl>\n</em>\n',
          );
          expect(disturbedDoc.blocks.single, isA<DefinitionListNode>());
          final List<LinkNode> disturbedLinks = _collectLinkNodes(
            disturbedDoc.blocks,
          );
          expect(disturbedLinks, hasLength(1));
          expect(
            disturbedLinks.single.destination,
            'https://blocked.example/a',
          );
        },
      );

      test(
        '$name: definition list inside em keeps the LinkNode of a destination the policy refuses, as outside it',
        () {
          final MarkdownOptions withDl = options.copyWith(
            definitionLists: true,
          );
          const String source = '<em>\n\nt\n: [x](javascript:f(1))\n\n</em>';
          final MarkdownDocument doc = _engine.parse(source, options: withDl);
          expect(
            doc.toHtml(),
            '<em>\n<dl>\n<dt>t</dt>\n<dd>x</dd>\n</dl>\n</em>\n',
          );
          final List<LinkNode> links = _collectLinkNodes(doc.blocks);
          expect(links, hasLength(1));
          expect(
            links.single.destination,
            _collectLinkNodes(
              _engine
                  .parse('t\n: [x](javascript:f(1))', options: withDl)
                  .blocks,
            ).single.destination,
          );
        },
      );

      test('$name: definition list inside em keeps allowed link', () {
        final MarkdownOptions withDl = options.copyWith(definitionLists: true);
        const String source = '<em>\n\nt\n: [x](https://ok.example/)\n\n</em>';
        expect(
          _html(source, withDl),
          '<em>\n<dl>\n<dt>t</dt>\n<dd><a href="https://ok.example/">x</a></dd>\n</dl>\n</em>\n',
        );
      });

      test(
        '$name: the list, quote and paragraph of a definition body drop refused links',
        () {
          final MarkdownOptions withDl = options.copyWith(
            definitionLists: true,
          );
          final MarkdownHtmlRenderOptions render = MarkdownHtmlRenderOptions(
            linkFilter: (String u) => !u.contains('blocked.example'),
          );
          const String filterSource =
              '<em>\n\nt\n:   - [a](https://blocked.example/1 "t1")\n\n'
              '    > [b](https://blocked.example/2 "t2")\n\n'
              '    t2\n    : [c](https://blocked.example/3 "t3")\n\n</em>';
          const String policySource =
              '<em>\n\nt\n:   - [a](javascript:f(1) "t1")\n\n'
              '    > [b](javascript:f(2) "t2")\n\n'
              '    t2\n    : [c](javascript:f(3) "t3")\n\n</em>';
          final String lineBreak = options.softBreakAsHardBreak
              ? '<br />\n'
              : '\n';
          final String expected =
              '<em>\n<dl>\n<dt>t</dt>\n<dd>\n'
              '<ul>\n<li>a</li>\n</ul>\n'
              '<blockquote>\n<p>b</p>\n</blockquote>\n'
              '<p>t2$lineBreak: c</p>\n'
              '</dd>\n</dl>\n</em>\n';
          final MarkdownDocument filterDoc = _engine.parse(
            filterSource,
            options: withDl,
          );
          final String filterHtml = filterDoc.toHtml(render: render);
          expect(filterHtml, expected);
          expect(filterHtml, isNot(contains('<a')));
          expect(_collectLinkNodes(filterDoc.blocks), hasLength(3));

          final MarkdownDocument policyDoc = _engine.parse(
            policySource,
            options: withDl,
          );
          final String policyHtml = policyDoc.toHtml();
          expect(policyHtml, expected);
          expect(policyHtml, isNot(contains('<a')));
          expect(_collectLinkNodes(policyDoc.blocks), hasLength(3));
        },
      );

      test('$name: definition list term drops refused link inside em', () {
        final MarkdownOptions withDl = options.copyWith(definitionLists: true);
        final MarkdownHtmlRenderOptions render = MarkdownHtmlRenderOptions(
          linkFilter: (String u) => !u.contains('blocked.example'),
        );
        const String filterSource =
            '<em>\n\n[t](https://blocked.example/t "tip")\n: d\n\n</em>';
        const String policySource =
            '<em>\n\n[t](javascript:f(1) "tip")\n: d\n\n</em>';
        const String expected =
            '<em>\n<dl>\n<dt>t</dt>\n<dd>d</dd>\n</dl>\n</em>\n';

        final MarkdownDocument filterDoc = _engine.parse(
          filterSource,
          options: withDl,
        );
        expect(filterDoc.toHtml(render: render), expected);
        expect(_collectLinkNodes(filterDoc.blocks), hasLength(1));

        final MarkdownDocument policyDoc = _engine.parse(
          policySource,
          options: withDl,
        );
        expect(policyDoc.toHtml(), expected);
        expect(_collectLinkNodes(policyDoc.blocks), hasLength(1));
      });

      test(
        '$name: definition list inside em followed by paragraph keeps em and nested span',
        () {
          final MarkdownOptions withDl = options.copyWith(
            definitionLists: true,
          );
          const String source = '<em>\n\nt\n:   p1\n\n    p2\n\nafter\n\n</em>';
          final MarkdownDocument doc = _engine.parse(source, options: withDl);
          expect(
            doc.toHtml(),
            '<em>\n<dl>\n<dt>t</dt>\n<dd>\n<p>p1</p>\n<p>p2</p>\n</dd>\n</dl>\n<p>after</p>\n</em>\n',
          );
          expect(doc.blocks, hasLength(2));
          final DefinitionListNode dl = doc.blocks[0] as DefinitionListNode;
          final ParagraphNode nestedPara =
              dl.groups.single.definitions.single[1] as ParagraphNode;
          expect(
            source.substring(
              nestedPara.span.startOffset,
              nestedPara.span.endOffset,
            ),
            'p2',
          );
          expect(nestedPara.span.startLine, 6);
          expect(nestedPara.span.endLine, 6);
          final ParagraphNode afterPara = doc.blocks[1] as ParagraphNode;
          expect(afterPara.children.single, isA<EmphasisNode>());
          final EmphasisNode em = afterPara.children.single as EmphasisNode;
          expect((em.children.single as TextNode).text, 'after');

          const String disturbed =
              '<em>\n\nt\n:   <b>p1</b>\n\n    <b>p2</b>\n\nafter\n\n</em>';
          final MarkdownDocument disturbedDoc = _engine.parse(
            disturbed,
            options: withDl,
          );
          expect(
            disturbedDoc.toHtml(),
            '<em>\n<dl>\n<dt>t</dt>\n<dd>\n<p><b>p1</b></p>\n<p><b>p2</b></p>\n</dd>\n</dl>\n<p>after</p>\n</em>\n',
          );
          expect(disturbedDoc.blocks, hasLength(2));
          final DefinitionListNode disturbedDl =
              disturbedDoc.blocks[0] as DefinitionListNode;
          final ParagraphNode disturbedNested =
              disturbedDl.groups.single.definitions.single[1] as ParagraphNode;
          expect(
            disturbed.substring(
              disturbedNested.span.startOffset,
              disturbedNested.span.endOffset,
            ),
            '<b>p2</b>',
          );
          expect(disturbedNested.span.startLine, 6);
          expect(disturbedNested.span.endLine, 6);
          final ParagraphNode disturbedAfter =
              disturbedDoc.blocks[1] as ParagraphNode;
          expect(disturbedAfter.children.single, isA<EmphasisNode>());
        },
      );

      test('$name: definition list in HTML preserves exact allowed-link export', () {
        final MarkdownOptions withDl = options.copyWith(definitionLists: true);
        final String lineBreak = options.softBreakAsHardBreak
            ? '<br />\n'
            : '\n';
        final List<(String source, String expected)> cases = <(String, String)>[
          (
            '<em>\n\nt\n: [x](https://ok.example/a "tip")\n\n</em>',
            '<em>\n<dl>\n<dt>t</dt>\n<dd><a href="https://ok.example/a" title="tip">x</a></dd>\n</dl>\n</em>\n',
          ),
          (
            '<strong>\n\nt\n: [x](https://ok.example/a "tip")\n\n</strong>',
            '<strong>\n<dl>\n<dt>t</dt>\n<dd><a href="https://ok.example/a" title="tip">x</a></dd>\n</dl>\n</strong>\n',
          ),
          (
            '<code>\n\nt\n: [x](https://ok.example/a "tip")\n\n</code>',
            '<code>\n<dl>\n<dt>t</dt>\n<dd><a href="https://ok.example/a" title="tip">x</a></dd>\n</dl>\n</code>\n',
          ),
          (
            '<table>\n\nt\n: [x](https://ok.example/a "tip")\n\n</table>',
            '<dl>\n<dt>t</dt>\n<dd><a href="https://ok.example/a" title="tip">x</a></dd>\n</dl><table>\n\n</table>\n',
          ),
          (
            '<a href="https://ok.example/">\n\nt\n: [x](https://ok.example/a "tip")\n\n</a>',
            '<a href="https://ok.example/">\n</a><dl>\n<dt>t</dt>\n<dd><a href="https://ok.example/a" title="tip">x</a></dd>\n</dl>\n',
          ),
          (
            '<div>\n\nt\n: [x](https://ok.example/a "tip")\n\n</div>',
            '<div>\n<dl>\n<dt>t</dt>\n<dd><a href="https://ok.example/a" title="tip">x</a></dd>\n</dl>\n</div>\n',
          ),
          (
            '<b>\n\nt\n: [x](https://ok.example/a "tip")\n\n</b>',
            '<b>\n<dl>\n<dt>t</dt>\n<dd><a href="https://ok.example/a" title="tip">x</a></dd>\n</dl>\n</b>\n',
          ),
          (
            '<em>\n\nt\n: <b>[x](https://ok.example/a "tip")</b>\n\n</em>',
            '<em>\n<dl>\n<dt>t</dt>\n<dd><b><a href="https://ok.example/a" title="tip">x</a></b></dd>\n</dl>\n</em>\n',
          ),
          (
            '<em>\n\nt\n:   - [a](https://ok.example/1 "t1")\n\n'
                '    > [b](https://ok.example/2 "t2")\n\n'
                '    t2\n    : [c](https://ok.example/3 "t3")\n\n</em>',
            '<em>\n<dl>\n<dt>t</dt>\n<dd>\n'
                '<ul>\n<li><a href="https://ok.example/1" title="t1">a</a></li>\n</ul>\n'
                '<blockquote>\n<p><a href="https://ok.example/2" title="t2">b</a></p>\n</blockquote>\n'
                '<p>t2$lineBreak: <a href="https://ok.example/3" title="t3">c</a></p>\n'
                '</dd>\n</dl>\n</em>\n',
          ),
          (
            '<em>\n\n[t](https://ok.example/t "tip")\n: d\n\n</em>',
            '<em>\n<dl>\n<dt><a href="https://ok.example/t" title="tip">t</a></dt>\n<dd>d</dd>\n</dl>\n</em>\n',
          ),
          (
            '<em>\n\nt\n:   p1\n\n    [p2](https://ok.example/p2)\n\nafter\n\n</em>',
            '<em>\n<dl>\n<dt>t</dt>\n<dd>\n<p>p1</p>\n<p><a href="https://ok.example/p2">p2</a></p>\n</dd>\n</dl>\n<p>after</p>\n</em>\n',
          ),
        ];
        for (final (String source, String expected) in cases) {
          expect(_html(source, withDl), expected, reason: source);
        }
      });

      test(
        '$name: definition list in HTML streams identically one character at a time',
        () {
          final MarkdownOptions withDl = options.copyWith(
            definitionLists: true,
          );
          final MarkdownHtmlRenderOptions render = MarkdownHtmlRenderOptions(
            linkFilter: (String u) => !u.contains('blocked.example'),
          );
          const List<String> sources = <String>[
            '<em>\n\nt\n: [x](https://blocked.example/a "tip")\n\n</em>',
            '<strong>\n\nt\n: [x](https://blocked.example/a "tip")\n\n</strong>',
            '<code>\n\nt\n: [x](https://blocked.example/a "tip")\n\n</code>',
            '<table>\n\nt\n: [x](https://blocked.example/a "tip")\n\n</table>',
            '<a href="https://ok.example/">\n\nt\n: [x](https://blocked.example/a "tip")\n\n</a>',
            '<div>\n\nt\n: [x](https://blocked.example/a "tip")\n\n</div>',
            '<b>\n\nt\n: [x](https://blocked.example/a "tip")\n\n</b>',
            '<em>\n\nt\n: [x](javascript:f(1) "tip")\n\n</em>',
            '<strong>\n\nt\n: [x](javascript:f(1) "tip")\n\n</strong>',
            '<code>\n\nt\n: [x](javascript:f(1) "tip")\n\n</code>',
            '<table>\n\nt\n: [x](javascript:f(1) "tip")\n\n</table>',
            '<a href="https://ok.example/">\n\nt\n: [x](javascript:f(1) "tip")\n\n</a>',
            '<div>\n\nt\n: [x](javascript:f(1) "tip")\n\n</div>',
            '<b>\n\nt\n: [x](javascript:f(1) "tip")\n\n</b>',
            '<em>\n\nt\n: [x](javascript:f(1))\n\n</em>',
            '<em>\n\nt\n: [x](https://ok.example/)\n\n</em>',
            '<em>\n\nt\n: <b>[x](https://blocked.example/a "tip")</b>\n\n</em>',
            '<em>\n\nt\n:   - [a](https://blocked.example/1 "t1")\n\n'
                '    > [b](https://blocked.example/2 "t2")\n\n'
                '    t2\n    : [c](https://blocked.example/3 "t3")\n\n</em>',
            '<em>\n\nt\n:   - [a](javascript:f(1) "t1")\n\n'
                '    > [b](javascript:f(2) "t2")\n\n'
                '    t2\n    : [c](javascript:f(3) "t3")\n\n</em>',
            '<em>\n\nt\n:   - [a](https://ok.example/1 "t1")\n\n'
                '    > [b](https://ok.example/2 "t2")\n\n'
                '    t2\n    : [c](https://ok.example/3 "t3")\n\n</em>',
            '<em>\n\n[t](https://blocked.example/t "tip")\n: d\n\n</em>',
            '<em>\n\n[t](javascript:f(1) "tip")\n: d\n\n</em>',
            '<em>\n\n[t](https://ok.example/t "tip")\n: d\n\n</em>',
            '<em>\n\nt\n:   p1\n\n    p2\n\nafter\n\n</em>',
            '<em>\n\nt\n:   <b>p1</b>\n\n    <b>p2</b>\n\nafter\n\n</em>',
          ];
          for (final String source in sources) {
            final MarkdownDocument full = _engine.parse(
              source,
              options: withDl,
            );
            final MarkdownDocument streamed = _streamOneChar(
              source,
              options: withDl,
            );
            expect(streamed.toHtml(), full.toHtml(), reason: source);
            expect(
              streamed.toHtml(render: render),
              full.toHtml(render: render),
              reason: '$source (linkFilter)',
            );
          }
        },
      );
    }

    test('resolveHtml: false keeps <a> on refused links', () {
      final MarkdownHtmlRenderOptions render = MarkdownHtmlRenderOptions(
        linkFilter: (String u) => !u.contains('blocked.example'),
      );
      for (final MarkdownOptions options in const <MarkdownOptions>[
        MarkdownOptions(),
        MarkdownOptions.gfm(),
      ]) {
        expect(
          _html('x [y](javascript:f(1)) z', options),
          '<p>x <a>y</a> z</p>\n',
        );
        expect(
          _html('x [y](javascript:f(1) "tip") z', options),
          '<p>x <a title="tip">y</a> z</p>\n',
        );
        expect(
          _html('x [y](https://blocked.example/a) z', options, render: render),
          '<p>x <a>y</a> z</p>\n',
        );
      }
    });
  });

  group('A block whose parts raw HTML splits or leaves open', () {
    for (final ({String name, MarkdownOptions options}) preset in _presets) {
      final MarkdownOptions options = preset.options.copyWith(
        definitionLists: true,
      );
      final String name = preset.name;

      void expectCases(List<_PartCase> cases, MarkdownOptions options) {
        for (final _PartCase c in cases) {
          expect(
            _html(c.source, options),
            name == 'githubComment' ? c.comment ?? c.github : c.github,
            reason: c.source,
          );
          _expectStreamParity(c.source, options: options, presetName: name);
          _expectEditParity(c.source, options: options, label: name);
        }
      }

      test('$name: an inline element open in a term or a body goes on through '
          'the parts and blocks after it, and a stray end tag closes the part '
          'it is in', () {
        expectCases(const <_PartCase>[
          (
            source: 't\n: d <b>x\n\nw',
            github:
                '<dl>\n<dt>t</dt>\n<dd>d <b>x</b></dd><b>\n</b></dl><b>\n<p>w</p>\n</b>\n',
            comment:
                '<dl>\n<dt>t</dt>\n<dd>d <b>x</b></dd><b>\n</b></dl><b>\n<p>w</p></b>\n',
          ),
          (
            source: 't <b>x\n: d\n\nw',
            github:
                '<dl>\n<dt>t <b>x</b></dt><b>\n<dd>d</dd>\n</b></dl><b>\n<p>w</p>\n</b>\n',
            comment:
                '<dl>\n<dt>t <b>x</b></dt><b>\n<dd>d</dd>\n</b></dl><b>\n<p>w</p></b>\n',
          ),
          (
            source: '<div>\n\nt\n: d <b>x\n\nw\n\n</div>',
            github:
                '<div>\n<dl>\n<dt>t</dt>\n<dd>d <b>x</b></dd><b>\n</b></dl><b>\n<p>w</p>\n</b></div><b>\n</b>\n',
            comment:
                '<div>\n<dl>\n<dt>t</dt>\n<dd>d <b>x</b></dd><b>\n</b></dl><b>\n<p>w</p>\n</b></div>\n',
          ),
          (
            source: '<em>\n\nt\n: d <b>x\n\nw\n\n</em>',
            github:
                '<em>\n<dl>\n<dt>t</dt>\n<dd>d <b>x</b></dd><b>\n</b></dl><b>\n<p>w</p>\n</b></em><b>\n</b>\n',
            comment:
                '<em>\n<dl>\n<dt>t</dt>\n<dd>d <b>x</b></dd><b>\n</b></dl><b>\n<p>w</p>\n</b></em>\n',
          ),
          (
            source: 't <b>a\n: b</b> *e*\n\nw',
            github:
                '<dl>\n<dt>t <b>a</b></dt><b>\n</b><dd><b>b</b> <em>e</em></dd>\n</dl>\n<p>w</p>\n',
            comment: null,
          ),
          (
            source: 't\n: a <b>x\n: d\n: e</b> f\n\nw',
            github:
                '<dl>\n<dt>t</dt>\n<dd>a <b>x</b></dd><b>\n<dd>d</dd>\n</b><dd><b>e</b> f</dd>\n</dl>\n<p>w</p>\n',
            comment: null,
          ),
          (
            source: 't <b>x\n: d\n\nu\n: v\n\nw',
            github:
                '<dl>\n<dt>t <b>x</b></dt><b>\n<dd>d</dd>\n<dt>u</dt>\n<dd>v</dd>\n</b></dl><b>\n<p>w</p>\n</b>\n',
            comment:
                '<dl>\n<dt>t <b>x</b></dt><b>\n<dd>d</dd>\n<dt>u</dt>\n<dd>v</dd>\n</b></dl><b>\n<p>w</p></b>\n',
          ),
          (
            source: 't\n: b </dd>x',
            github: '<dl>\n<dt>t</dt>\n<dd>b </dd>x\n</dl>\n',
            comment: null,
          ),
          (
            source: 't </dt>x\n: b',
            github: '<dl>\n<dt>t </dt>x\n<dd>b</dd>\n</dl>\n',
            comment: null,
          ),
          (
            source: 't\n: b</p>y',
            github: '<dl>\n<dt>t</dt>\n<dd>b<p></p>y</dd>\n</dl>\n',
            comment: null,
          ),
          (
            source: 't\n: p <h3>x</h3> y',
            github:
                '<dl>\n<dt>t</dt>\n<dd>p <h3 id="user-content-x">x</h3> y</dd>\n</dl>\n',
            comment: '<dl>\n<dt>t</dt>\n<dd>p <h3>x</h3> y</dd>\n</dl>\n',
          ),
          (
            source: 't\n: b </dl>x\n\nw',
            github: '<dl>\n<dt>t</dt>\n<dd>b </dd></dl>x\n\n<p>w</p>\n',
            comment: null,
          ),
          (
            source: '<em>\n\nt</em>\n:   > q\n\n    r\n\n</em>',
            github:
                '<em>\n</em><dl><em>\n</em><dt><em>t</em></dt>\n<dd>\n<blockquote>\n<p>q</p>\n</blockquote>\n<p>r</p>\n</dd>\n</dl>\n',
            comment: null,
          ),
          (
            source: '<em>\n\nt\n:   <div>h</div>\n\n    r\n\n</em>',
            github:
                '<em>\n<dl>\n<dt>t</dt>\n<dd>\n<div>h</div>\n<p>r</p>\n</dd>\n</dl>\n</em>\n',
            comment: null,
          ),
          (
            source: '<em>\n\nt\n: p<p>\n\n</em>',
            github: '<em>\n<dl>\n<dt>t</dt>\n<dd>p<p></p></dd>\n</dl>\n</em>\n',
            comment: null,
          ),
          (
            source: '<em>\n\nt</em>\n:   3. item\n',
            github:
                '<em>\n</em><dl><em>\n</em><dt><em>t</em></dt>\n<dd>\n<ol start="3">\n<li>item</li>\n</ol>\n</dd>\n</dl>\n',
            comment: null,
          ),
        ], options);
      });

      test('$name: a list keeps its start number and its task checkboxes when '
          'raw HTML holds it or splits its items', () {
        expectCases(const <_PartCase>[
          (
            source: '- [x] a <b>q\n- [ ] b\n\nw',
            github:
                '<ul>\n<li><input type="checkbox" checked="" disabled="" /> a <b>q</b></li><b>\n<li><input type="checkbox" disabled="" /> b</li>\n</b></ul><b>\n<p>w</p>\n</b>\n',
            comment:
                '<ul>\n<li><input type="checkbox" checked="" disabled="" /> a <b>q</b></li><b>\n<li><input type="checkbox" disabled="" /> b</li>\n</b></ul><b>\n<p>w</p></b>\n',
          ),
          (
            source: '- [x] a <b>q\n\n- [ ] b\n\nw',
            github:
                '<ul>\n<li>\n<p><input type="checkbox" checked="" disabled="" /> a <b>q</b></p><b>\n</b></li><b>\n<li>\n<p><input type="checkbox" disabled="" /> b</p>\n</li>\n</b></ul><b>\n<p>w</p>\n</b>\n',
            comment:
                '<ul>\n<li>\n<p><input type="checkbox" checked="" disabled="" /> a <b>q</b></p><b>\n</b></li><b>\n<li>\n<p><input type="checkbox" disabled="" /> b</p>\n</li>\n</b></ul><b>\n<p>w</p></b>\n',
          ),
          (
            source: '- [x] <h3>x</h3> y\n- [ ] p <h3>z</h3> y',
            github:
                '<ul>\n<li><input type="checkbox" checked="" disabled="" /> <h3 id="user-content-x">x</h3> y</li>\n<li><input type="checkbox" disabled="" /> p <h3 id="user-content-z">z</h3> y</li>\n</ul>\n',
            comment:
                '<ul>\n<li><input type="checkbox" checked="" disabled="" /> <h3>x</h3> y</li>\n<li><input type="checkbox" disabled="" /> p <h3>z</h3> y</li>\n</ul>\n',
          ),
          (
            source: '- [x] a </li>x\n- [ ] b',
            github:
                '<ul>\n<li><input type="checkbox" checked="" disabled="" /> a </li>x\n<li><input type="checkbox" disabled="" /> b</li>\n</ul>\n',
            comment: null,
          ),
          (
            source: '- [x] a </p>x\n\n- [ ] b',
            github:
                '<ul>\n<li>\n<p><input type="checkbox" checked="" disabled="" /> a </p>x<p></p>\n</li>\n<li>\n<p><input type="checkbox" disabled="" /> b</p>\n</li>\n</ul>\n',
            comment: null,
          ),
          (
            source: '- [x] <div>a</div>\n- [ ] <!-- c --> b\n\nw',
            github:
                '<ul>\n<li><input type="checkbox" checked="" disabled="" /> <div>a</div></li>\n<li><input type="checkbox" disabled="" />  b</li>\n</ul>\n<p>w</p>\n',
            comment: null,
          ),
          (
            source: '3. a <b>x\n4. b\n\nw',
            github:
                '<ol start="3">\n<li>a <b>x</b></li><b>\n<li>b</li>\n</b></ol><b>\n<p>w</p>\n</b>\n',
            comment:
                '<ol start="3">\n<li>a <b>x</b></li><b>\n<li>b</li>\n</b></ol><b>\n<p>w</p></b>\n',
          ),
          (
            source: '<div>\n\n- [x] a\n- [ ] b\n\n3. q\n4. r\n\n</div>',
            github:
                '<div>\n<ul>\n<li><input type="checkbox" checked="" disabled="" /> a</li>\n<li><input type="checkbox" disabled="" /> b</li>\n</ul>\n<ol start="3">\n<li>q</li>\n<li>r</li>\n</ol>\n</div>\n',
            comment: null,
          ),
          (
            source: '<em>\n\n- [x] a\n  - [ ] b\n    3. [x] c\n\n</em>',
            github:
                '<em>\n<ul>\n<li><input type="checkbox" checked="" disabled="" /> a\n<ul>\n<li><input type="checkbox" disabled="" /> b\n3. [x] c</li>\n</ul>\n</li>\n</ul>\n</em>\n',
            comment:
                '<em>\n<ul>\n<li><input type="checkbox" checked="" disabled="" /> a\n<ul>\n<li><input type="checkbox" disabled="" /> b<br />\n3. [x] c</li>\n</ul>\n</li>\n</ul>\n</em>\n',
          ),
          (
            source: '- b </li>x\n- c\n\nw',
            github: '<ul>\n<li>b </li>x\n<li>c</li>\n</ul>\n<p>w</p>\n',
            comment: null,
          ),
          (
            source: '- b </li>x\n\n- c',
            github:
                '<ul>\n<li>\n<p>b </p></li>x<p></p>\n\n<li>\n<p>c</p>\n</li>\n</ul>\n',
            comment: null,
          ),
          (
            source: '- b </li>x\n  - n\n- c',
            github:
                '<ul>\n<li>b </li>x\n<ul>\n<li>n</li>\n</ul>\n\n<li>c</li>\n</ul>\n',
            comment: null,
          ),
          (
            source: '- b </li>\n- c',
            github: '<ul>\n<li>b </li>\n<li>c</li>\n</ul>\n',
            comment: null,
          ),
          (
            source: '- b </ul>x\n- c',
            github: '<ul>\n<li>b </li></ul>x\n<li>c</li>\n\n',
            comment: '<ul>\n<li>b </li></ul>x\n<li>c</li>\n',
          ),
          (
            source: '- b </li><b>x</b>\n- c',
            github: '<ul>\n<li>b </li><b>x</b>\n<li>c</li>\n</ul>\n',
            comment: null,
          ),
          (
            source: '- t\n- b </li>x',
            github: '<ul>\n<li>t</li>\n<li>b </li>x\n</ul>\n',
            comment: null,
          ),
          (
            source: '- [x] a\n  </li>\n- b',
            github:
                '<ul>\n<li><input type="checkbox" checked="" disabled="" /> a\n</li>\n\n<li>b</li>\n</ul>\n',
            comment: null,
          ),
          (
            source: '- [x] a\n\n  </li>\n- b',
            github:
                '<ul>\n<li>\n<p><input type="checkbox" checked="" disabled="" /> a</p>\n</li>\n\n<li>\n<p>b</p>\n</li>\n</ul>\n',
            comment: null,
          ),
          (
            source: '- [x] <i><h3>x</h3></i>\n  ***\n  </li>\n- c',
            github:
                '<ul>\n<li><input type="checkbox" checked="" disabled="" /> <i><h3 id="user-content-x">x</h3></i>\n<hr />\n</li>\n\n<li>c</li>\n</ul>\n',
            comment:
                '<ul>\n<li><input type="checkbox" checked="" disabled="" /> <i><h3>x</h3></i>\n<hr />\n</li>\n\n<li>c</li>\n</ul>\n',
          ),
          (
            source: '- [x] <div>q</div> r\n- d',
            github:
                '<ul>\n<li><input type="checkbox" checked="" disabled="" /> <div>q</div> r</li>\n<li>d</li>\n</ul>\n',
            comment: null,
          ),
        ], options);
      });

      test('$name: raw text reads through the parts of a block up to its end '
          'tag', () {
        expectCases(const <_PartCase>[
          (
            source: 't <textarea>a\n: b</textarea> *e*\n\nw',
            github: '<dl>\n<dt>t  <em>e</em>\n</dt></dl>\n<p>w</p>\n',
            comment: null,
          ),
          (
            source: 't\n: d <textarea>a\n: b</textarea> *e*\n\nw',
            github:
                '<dl>\n<dt>t</dt>\n<dd>d  <em>e</em></dd>\n</dl>\n<p>w</p>\n',
            comment: null,
          ),
          (
            source: 't\n:   d <textarea>a\n\n    b</textarea> *e*',
            github:
                '<dl>\n<dt>t</dt>\n<dd>\n<p>d  <em>e</em></p>\n</dd>\n</dl>\n',
            comment: null,
          ),
          (
            source:
                '| h | i |\n|---|---|\n| t <textarea>a | b</textarea> *e* |',
            github:
                '<table>\n<thead>\n<tr>\n<th>h</th>\n<th>i</th>\n</tr>\n</thead>\n<tbody>\n<tr>\n<td>t  <em>e</em></td>\n</tr>\n</tbody>\n</table>\n',
            comment: null,
          ),
          (
            source: '- t <textarea>a\n- b</textarea> *e*\n\nw',
            github: '<ul>\n<li>t  <em>e</em></li>\n</ul>\n<p>w</p>\n',
            comment: null,
          ),
          (
            source: 't <textarea>a\n\nb</textarea> *e*\n\nw',
            github: '<p>t  <em>e</em></p>\n<p>w</p>\n',
            comment: null,
          ),
          (
            source: 'a <textarea>q\n\nt\n: b</textarea> *e* <h3>x</h3>\n\nw',
            github:
                '<p>a  <em>e</em> </p><h3 id="user-content-x">x</h3>\n\n<p>w</p>\n',
            comment: '<p>a  <em>e</em> </p><h3>x</h3>\n\n<p>w</p>\n',
          ),
          (
            source:
                '<em>\n\nt\n: d <xmp> e\n\n&lt;/xmp> *k </xmp> l* m\n: v\n\n</em>',
            github:
                '<em>\n</em><dl><em>\n<dt>t</dt>\n</em><dd><em>d  l</em> m\n</dd><dd>v</dd>\n</dl>\n',
            comment: null,
          ),
          (
            source:
                '<em>\n\np <xmp> q\n\n| a | `</xmp>` b |\n|---|---|\n| c </xmp> x | *d* |\n\nq\n\n</em>',
            github: '<em>\n<p>p </p> x\n<em>d</em>\n\n\n\n<p>q</p>\n</em>\n',
            comment: null,
          ),
        ], options.copyWith(gfmTagFilter: false));
      });

      test('$name: an alert body that starts with text follows its marker line '
          'after one line feed', () {
        expectCases(const <_PartCase>[
          (
            source: '<div>\n\n> [!NOTE]\n> </li>x\n\n</div>',
            github:
                '<div>\n<blockquote>\n<p>[!NOTE]</p>\nx\n</blockquote>\n</div>\n',
            comment: null,
          ),
        ], options);
      });

      test('$name: text after a stray end tag stays in the quote or item that '
          'keeps its earlier blocks', () {
        expectCases(const <_PartCase>[
          (
            source: '> a\n>\n> </td>x</blockquote>w\n\nz',
            github: '<blockquote>\n<p>a</p>\nx</blockquote>w\n\n<p>z</p>\n',
            comment: null,
          ),
          (
            source: '- a\n\n  </td>x</li>w\n- b',
            github:
                '<ul>\n<li>\n<p>a</p>\nx</li>w\n\n<li>\n<p>b</p>\n</li>\n</ul>\n',
            comment: null,
          ),
        ], options);
      });

      test('$name: a table whose cell ends the raw text before it spans the '
          'cells after that end', () {
        final MarkdownDocument document = _engine.parse(
          '<em>\n\np <xmp> q\n\n| a | `</xmp>` b |\n|---|---|\n'
          '| c </xmp> x | *d* |\n\nq\n\n</em>',
          options: options.copyWith(gfmTagFilter: false),
        );
        expect(_outlineOfBlocks(document.blocks), <String>[
          'ParagraphNode 6..8 L3-3 b-2',
          'HtmlBlockNode 48..64 L7-7 h-2',
          'ParagraphNode 68..70 L9-9 b-5',
        ]);
      });

      test('$name: a definition list whose term closes the element around it '
          'keeps its span, its block ids and its place among the blocks', () {
        final MarkdownDocument quote = _engine.parse(
          '<em>\n\nt</em>\n:   > q\n\n    r\n\n</em>',
          options: options,
        );
        expect(_outlineOfBlocks(quote.blocks), <String>[
          'DefinitionListNode 6..27 L3-6 b-5',
          '  group 6..27 L3-6',
          '    BlockQuoteNode 17..21 L4-4 dlsub-1-b-1',
          '    ParagraphNode 26..27 L6-6 dlsub-1-b-3',
          'HtmlBlockNode 29..34 L8-8 b-4',
        ]);
        expect(htmlInheritedContextOf(quote.blocks.first), isNull);

        final MarkdownDocument plain = _engine.parse(
          '<em>\n\nt</em>\n: d\n\n</em>',
          options: options,
        );
        expect(_outlineOfBlocks(plain.blocks), <String>[
          'DefinitionListNode 6..16 L3-4 b-4',
          '  group 6..16 L3-4',
          '    ParagraphNode 15..16 L4-4 h-1-b0',
          'HtmlBlockNode 18..23 L6-6 b-3',
        ]);
      });

      test('$name: a definition list a raw block splits inside an open element '
          'spans its own source and inherits that element', () {
        const List<({String source, List<String> blocks})> cases =
            <({String source, List<String> blocks})>[
              (
                source: '<em>\n\nt\n:   p <h3>x</h3> y\n\n</em>',
                blocks: <String>[
                  'DefinitionListNode 6..26 L3-4 b-4',
                  '  group 6..26 L3-4',
                  '    ParagraphNode 12..14 L4-4 h-1-b0',
                  '    HeadingNode 14..24 L4-4 h-1-b1',
                  '    ParagraphNode 24..26 L4-4 h-1-b2',
                ],
              ),
              (
                source: '<em>\n\nt\n:   <div>h</div>\n\n    r\n\n</em>',
                blocks: <String>[
                  'DefinitionListNode 6..31 L3-6 b-5',
                  '  group 6..31 L3-6',
                  '    AlignedBlockNode 12..24 L4-4 h-1-b1',
                  '    ParagraphNode 30..31 L6-6 dlsub-1-b-2',
                ],
              ),
              (
                source:
                    '<em>\n\nt\n:   u\n    :   <b><p>x</p></b>\n\n'
                    '        y\n\n    r\n\n</em>',
                blocks: <String>[
                  'DefinitionListNode 6..55 L3-9 b-5',
                  '  group 6..55 L3-9',
                  '    ParagraphNode 12..13 L4-4 h-1-b0',
                  '    ParagraphNode 22..25 L5-5 dlsub-2-b-1',
                  '    ParagraphNode 25..33 L5-5 h-1-b1',
                  '    ParagraphNode 38..38 L6-6 h-1-b2',
                  '    CodeBlockNode 43..50 L7-8 dlsub-2-b-2',
                  '    ParagraphNode 54..55 L9-9 dlsub-2-b-3',
                ],
              ),
              (
                source: '<em>\n\nt\n: p<p>\n\n</em>',
                blocks: <String>[
                  'DefinitionListNode 6..14 L3-4 b-4',
                  '  group 6..14 L3-4',
                  '    ParagraphNode 10..11 L4-4 h-1-b0',
                  '    ParagraphNode 11..14 L4-4 h-1-b1',
                ],
              ),
            ];
        for (final ({String source, List<String> blocks}) c in cases) {
          final MarkdownDocument document = _engine.parse(
            c.source,
            options: options,
          );
          expect(_outlineOfBlocks(document.blocks), c.blocks, reason: c.source);
          expect(_contextTags(document.blocks.single), <String>[
            'em',
          ], reason: c.source);
        }
      });

      test(
        '$name: an element a term leaves open is inherited by the bodies and '
        'the terms after it, not by its own group',
        () {
          final MarkdownDocument document = _engine.parse(
            't <b>x\n: d\n\nu\n: v\n\nw',
            options: options,
          );
          expect(document.blocks, hasLength(2));
          final DefinitionListNode list =
              document.blocks.first as DefinitionListNode;
          expect(list.span.startOffset, 0);
          expect(list.span.endOffset, 17);
          expect(_contextTags(list), isEmpty);
          expect(list.groups, hasLength(2));
          expect(list.groups.first.term.last, isA<StrongNode>());
          expect(list.groups.last.term.single, isA<StrongNode>());
          for (final DefinitionGroup group in list.groups) {
            expect(_contextTags(group.definitions.single.single), <String>[
              'b',
            ]);
          }
          expect(_contextTags(document.blocks.last), <String>['b']);
        },
      );

      test(
        '$name: a definition list moved by an edit before it keeps the spans '
        'of its groups',
        () {
          for (final (String body, int listEnd) in const <(String, int)>[
            (': d', 29),
            (':   p <h3>x</h3> y', 44),
          ]) {
            final String before = '<em>\n\nfirst\n\nt</em>\n$body\n\n</em>';
            final IncrementalParseResult result = _applyEdit(
              before,
              start: 6,
              oldEnd: 6,
              insert: 'more\n\n',
              expectedAfter: '<em>\n\nmore\n\nfirst\n\nt</em>\n$body\n\n</em>',
              options: options,
            );
            final DefinitionListNode list = result.document.blocks
                .whereType<DefinitionListNode>()
                .single;
            for (final SourceSpan span in <SourceSpan>[
              list.span,
              list.groups.single.span,
            ]) {
              expect(span.startOffset, 19, reason: body);
              expect(span.endOffset, listEnd, reason: body);
              expect(span.startLine, 7, reason: body);
              expect(span.endLine, 8, reason: body);
            }
          }
        },
      );

      test('$name: a block whose own raw end tags leave it nothing still closes '
          'the elements around it', () {
        expectCases(const <_PartCase>[
          (
            source: '<em>\n\n# </em>\n\nw',
            github: '<em>\n</em><h1><em></em></h1>\n<p>w</p>\n',
            comment: null,
          ),
          (
            source: '<em>\n\n</em></b>\n: d\n\nw',
            github:
                '<em>\n</em><dl><em>\n</em><dt><em></em></dt>\n<dd>d</dd>\n</dl>\n<p>w</p>\n',
            comment: null,
          ),
          (
            source: '<em>\n\nt\n: </em></b>\n\nw',
            github:
                '<em>\n</em><dl><em>\n<dt>t</dt>\n</em><dd><em></em></dd>\n</dl>\n<p>w</p>\n',
            comment: null,
          ),
        ], options);
      });

      test('$name: a raw-text element open across cells, bodies or inline '
          'nodes takes the tags inside it as text', () {
        expectCases(const <_PartCase>[
          (
            source:
                'a <textarea>q\n\n| </textarea> | *e* |\n|---|---|\n| c | d |\n\nw',
            github: '<p>a \n<em>e</em>\n\n\n\n\nc\nd\n\n\n\n</p><p>w</p>\n',
            comment: null,
          ),
          (
            source:
                '<em>\n\na <textarea>q\n\n| h |\n|---|\n| b</textarea> *e* |',
            github: '<em>\n<p>a  <em>e</em>\n\n\n\n</p></em>\n',
            comment: '<em>\n<p>a  <em>e</em>\n\n\n</p></em>\n',
          ),
          (
            source: '<em>\n\nt\n: d <xmp> e *k </xmp> l* m\n: v\n\n</em>',
            github:
                '<em>\n</em><dl><em>\n<dt>t</dt>\n</em><dd><em>d  l</em> m</dd>\n<dd>v</dd>\n</dl>\n',
            comment: null,
          ),
          (
            source: '<em>p <textarea> *k </textarea> l* m',
            github: '<p><em>p  l</em> m</p>\n',
            comment: null,
          ),
          (
            source: '*k <textarea> z* more </textarea> w',
            github: '<p><em>k  w</em></p><em>\n</em>\n',
            comment: '<p><em>k  w</em></p>\n',
          ),
          (
            source: '~~k <textarea> z~~ m\n\nnext </textarea> w',
            github: '<p><del>k  w</del></p>\n',
            comment: null,
          ),
        ], options.copyWith(gfmTagFilter: false));
      });

      test('$name: raw cell tags inside a cell make cells of their own, and '
          'raw blocks inside one stay in it', () {
        const String body =
            '</tr>\n</thead>\n<tbody>\n<tr>\n<td>c</td>\n<td>d</td>\n</tr>\n</tbody>\n</table>\n';
        for (final (String cells, String html, bool carried)
            in const <(String, String, bool)>[
              (
                'a </th><th>z | b',
                '<th>a </th><th>z</th>\n<th>b</th>\n',
                false,
              ),
              (
                '<ul><li>c</li></ul> | <b>d',
                '<th><ul><li>c</li></ul></th>\n<th><b>d</b></th>\n',
                true,
              ),
              (
                '<table><tr><td>c</td></tr></table> | d',
                '<th><table><tbody><tr><td>c</td></tr></tbody></table></th>\n<th>d</th>\n',
                true,
              ),
            ]) {
          final String source = '| $cells |\n|---|---|\n| c | d |\n';
          final String expected = '<table>\n<thead>\n<tr>\n$html$body';
          final MarkdownBlockNode block = _engine
              .parse(source, options: options)
              .blocks
              .single;
          final TableNode table = block as TableNode;
          expect(table.headers, hasLength(carried ? 2 : 3), reason: cells);
          expectCases(<_PartCase>[
            (source: source, github: expected, comment: null),
            (
              source: '<div>\n\n$source\n</div>',
              github: '<div>\n$expected</div>\n',
              comment: null,
            ),
          ], options);
        }
      });

      test('$name: a table whose raw cell tags split it keeps the blocks its '
          'other cells hold', () {
        const String source =
            '| a </th><th> b | d |\n|---|---|\n| <h4>q</h4> | <div>r</div> s <hr> |\n| <ul><li>c</li></ul> | <hr> |\n';
        const String expected =
            '<table>\n<thead>\n<tr>\n<th>a </th><th> b</th>\n<th>d</th>\n</tr>\n</thead>\n<tbody>\n<tr>\n<td><h4 id="user-content-q">q</h4></td>\n<td><div>r</div> s <hr></td>\n</tr>\n<tr>\n<td><ul><li>c</li></ul></td>\n<td><hr></td>\n</tr>\n</tbody>\n</table>\n';
        final String comment = expected.replaceFirst(
          ' id="user-content-q"',
          '',
        );
        expectCases(<_PartCase>[
          (source: source, github: expected, comment: comment),
          for (final String tag in const <String>['div', 'em'])
            (
              source: '<$tag>\n\n$source\n</$tag>',
              github: '<$tag>\n$expected</$tag>\n',
              comment: '<$tag>\n$comment</$tag>\n',
            ),
        ], options);
      });

      test('$name: an end tag in a body leaves the blocks after it in that '
          'body', () {
        const String source =
            '<p><em><h1>\n\n<!-- -->H</h1>\n\nt\n:   x</em></dl>\n\n    <div><h1>H</h1></div>\n';
        final MarkdownDocument document = _engine.parse(
          source,
          options: options,
        );
        expect(document.blocks.last, isA<AlignedBlockNode>());
        expect(<String>[
          for (final MarkdownOutlineItem e in document.outline) e.slug,
        ], name == 'githubComment' ? isEmpty : <String>['h', 'h-1']);
        _expectStreamParity(source, options: options, presetName: name);
        _expectEditParity(source, options: options, label: name);
      });

      test('$name: a tight item that starts with a paragraph its raw tags '
          'split writes no line feed before it, in every context', () {
        for (final (String item, String html) in const <(String, String)>[
          ('- <i><h3>x</h3></i>', '<i><h3>x</h3></i>'),
          ('- <i><h3>x</h3></i> y\n  ***', '<i><h3>x</h3></i> y\n<hr />\n'),
          ('- <span></span><div>x</div>', '<span></span><div>x</div>'),
          (
            '- [x] <i><h3>x</h3></i>\n  ***',
            '<input type="checkbox" checked="" disabled="" /> <i><h3>x</h3></i>\n<hr />\n',
          ),
          (
            '- [x] <i><h3>x</h3></i>\n  ***\n  </li>',
            '<input type="checkbox" checked="" disabled="" /> <i><h3>x</h3></i>\n<hr />\n',
          ),
        ]) {
          // The stray end tag of the last case closes the item before the
          // line feed after it.
          final String gap = item.endsWith('</li>') ? '\n' : '';
          String list(String heading) =>
              '<ul>\n<li>${html.replaceAll('<h3>', heading)}</li>\n$gap<li>c</li>\n</ul>\n';
          final String github = list('<h3 id="user-content-x">');
          final String comment = list('<h3>');
          final String source = '$item\n- c';
          expectCases(<_PartCase>[
            (source: source, github: github, comment: comment),
            for (final String tag in const <String>['div', 'em'])
              (
                source: '<$tag>\n\n$source\n\n</$tag>',
                github: '<$tag>\n$github</$tag>\n',
                comment: '<$tag>\n$comment</$tag>\n',
              ),
          ], options);
        }
      });

      test('$name: a tight item that starts with another block its raw tags '
          'split writes a line feed before it, and after a heading', () {
        String heading(String id) => name == 'github' ? ' id="$id"' : '';
        for (final (String item, String html) in <(String, String)>[
          (
            '- # a <div>b</div> c',
            '\n<h1${heading('user-content-a-b-c')}>a <div>b</div> c</h1>\n',
          ),
          (
            '- t\n  # a <div>b</div> c',
            't\n<h1${heading('user-content-a-b-c')}>a <div>b</div> c</h1>\n',
          ),
          (
            '- # a <div>b</div> c\n  t',
            '\n<h1${heading('user-content-a-b-c')}>a <div>b</div> c</h1>\nt',
          ),
          ('- <div>b</div> c', '\n<div>b</div> c\n'),
          (
            '- [x] <div>b',
            '<input type="checkbox" checked="" disabled="" /> <div>b</div>',
          ),
        ]) {
          expectCases(<_PartCase>[
            (
              source: item,
              github: '<ul>\n<li>$html</li>\n</ul>\n',
              comment: null,
            ),
          ], options);
        }
      });

      test('$name: a definition list around raw elements gains no anchor of '
          'its own', () {
        final MarkdownDocument document = _engine.parse(
          '<dl><a id="k">\n<dt>a</dt><dd>b</dd></a></dl>',
          options: options,
        );
        final HtmlBlockNode block = document.blocks.single as HtmlBlockNode;
        expect(block.resolvedBlocks.single, isA<DefinitionListNode>());
      });
    }

    test('an edit that moves a block keeps the raw tags its inline nodes were '
        'read from', () {
      const MarkdownOptions options = MarkdownOptions.github();
      const HtmlParseFormEmitter emitter = HtmlParseFormEmitter(
        options: options,
      );
      String formOf(MarkdownDocument document) => <String>[
        for (final MarkdownBlockNode b in document.blocks)
          if (b is ParagraphNode)
            emitter.emitInlines(b.children)
          else if (b is TableNode)
            for (final List<TableCellNode> r in <List<TableCellNode>>[
              b.headers,
              ...b.rows,
            ])
              for (final TableCellNode c in r) emitter.emitInlines(c.children),
      ].join('|');
      const String source =
          'p <b>q</b> r </i>\n\n| a </i> | <b>b</b> |\n|---|---|\n| c </u> | </b> |\n';
      final MarkdownDocument full = _engine.parse(
        'xx\n\n$source',
        options: options,
      );
      final MarkdownDocument edited = _applyEdit(
        source,
        start: 0,
        oldEnd: 0,
        insert: 'xx\n\n',
        expectedAfter: 'xx\n\n$source',
        options: options,
      ).document;
      expect(formOf(edited), formOf(full));
      expect(formOf(full), contains('</i>'));
    });

    test('a block whose heading id changes keeps its split parts together '
        'when a later edit puts it in an element', () {
      for (final MarkdownOptions options in const <MarkdownOptions>[
        MarkdownOptions.github(),
        MarkdownOptions.githubComment(),
      ]) {
        const String tail = 'p <div><h1>H</h1></div> y\n';
        _expectChainParity(<String>[
          'a\n\nb\n\n$tail',
          '# H\n\nb\n\n$tail',
          '# H\n\n<em>\n\n$tail',
        ], options: options);
      }
    });

    // Mutations: let `_settleLeaf` carry a paragraph or heading that holds a
    // block (red: the forms after a split item lose their raw tags), or map a
    // tight item's paragraph that holds one as inline content alone (red: the
    // `<em>` form's item is one paragraph).
    test('an item whose raw tags open blocks keeps them in a list that raw '
        'HTML holds or splits', () {
      const List<({String source, String html})>
      cases = <({String source, String html})>[
        (
          source: '- a </li><li> b\n- p *k* <div>x *y*</div> after\n',
          html:
              '<ul>\n<li>a </li><li> b</li>\n'
              '<li>p <em>k</em> <div>x <em>y</em></div> after</li>\n</ul>\n',
        ),
        (
          source: '- a </li><li> b\n- p <ul><li>c</li></ul> after\n',
          html:
              '<ul>\n<li>a </li><li> b</li>\n'
              '<li>p <ul><li>c</li></ul> after</li>\n</ul>\n',
        ),
        (
          source: '- a </li><li> b\n- # H <div>x</div> z\n',
          html:
              '<ul>\n<li>a </li><li> b</li>\n'
              '<li>\n<h1>H <div>x</div> z</h1>\n</li>\n</ul>\n',
        ),
        (
          source: '<em>\n\n- p <div>x</div> after\n- q\n\n</em>\n',
          html:
              '<em>\n<ul>\n<li>p <div>x</div> after</li>\n'
              '<li>q</li>\n</ul>\n</em>\n',
        ),
      ];
      // Heading ids aside: they are the slug tests' subject.
      final RegExp id = RegExp(' id="[^"]*"');
      for (final (:name, :options) in _presets) {
        for (final (:source, :html) in cases) {
          final MarkdownDocument document = _engine.parse(
            source,
            options: options,
          );
          expect(
            document.toHtml().replaceAll(id, ''),
            html,
            reason: '$name: $source',
          );
          final ListNode list = document.blocks.whereType<ListNode>().single;
          final ListItemNode item = source.startsWith('<em>')
              ? list.items.first
              : list.items.last;
          expect(
            item.children.length,
            greaterThan(1),
            reason: '$name: the blocks of $source',
          );
          for (final int chunkSize in _chunkSizes) {
            expect(
              _stream(source, options: options, chunkSize: chunkSize).toHtml(),
              document.toHtml(),
              reason: '$name: $source in chunks of $chunkSize',
            );
          }
        }
      }
    });

    test('a heading an edit renumbers and moves keeps the raw end tag in its '
        'text', () {
      const MarkdownOptions options = MarkdownOptions(
        resolveHtml: true,
        definitionLists: true,
      );
      for (final String tag in const <String>['b', 'em', 'code']) {
        for (final String tail in <String>[
          '# H </$tag>\n',
          '### H <details>x</details> y\n\n# H </$tag>\n',
          't\n:   # H\n\n    a </$tag> b\n\nend\n',
          't </$tag>\n: d\n\n# H\n',
          '| # H </$tag> | b |\n|---|---|\n| c </$tag> | d |\n\n# H\n',
          't\n: d <div>x</div> y </$tag>\n\n# H\n',
        ]) {
          _expectChainParity(<String>[
            'a\n\nb\n\n$tail',
            '# H\n\nb\n\n$tail',
            '# H\n\n<$tag>\n\n$tail',
            '# H\n\n<$tag>\n\nmore\n\n$tail',
          ], options: options);
        }
      }
    });

    test('a block raw HTML splits keeps its source range when an edit gives '
        'its heading another id and a later one puts it in an element', () {
      const MarkdownOptions options = MarkdownOptions.github();
      for (final String tail in const <String>[
        '- [x] <h3>q</h3>\n\n  r\n\nend',
        '> - a <h3>q</h3> b\n>\n> r *s*\n\nend',
      ]) {
        _expectChainParity(<String>[
          '# A\n\n$tail',
          'xx\n\n# A\n\n$tail',
          '# Q\n\nxx\n\n# A\n\n$tail',
          '# Q\n\nxx\n\n# A\n\n<em>\n\n$tail',
          'k\n\n# Q\n\nxx\n\n# A\n\n<em>\n\n$tail',
        ], options: options);
      }
    });

    test('a raw definition list reads its terms and bodies through the inline '
        'elements around them', () {
      for (final MarkdownOptions options in const <MarkdownOptions>[
        MarkdownOptions(),
        MarkdownOptions.gfm(),
        MarkdownOptions.github(),
        MarkdownOptions.githubComment(),
      ]) {
        DefinitionListNode listOf(String source) {
          final HtmlBlockNode block =
              _engine.parse(source, options: options).blocks.single
                  as HtmlBlockNode;
          return block.resolvedBlocks.single as DefinitionListNode;
        }

        final DefinitionListNode around = listOf(
          '<dl>\n<b><dt>t</dt>\n<dd>d</dd>\n<dt>u</dt></b>\n<dd>e</dd>\n</dl>',
        );
        expect(around.groups, hasLength(2));
        for (final (int i, String term, int start, int end)
            in const <(int, String, int, int)>[
              (0, 't', 8, 29),
              (1, 'u', 30, 55),
            ]) {
          final DefinitionGroup group = around.groups[i];
          expect(group.term.single, isA<StrongNode>());
          expect(group.term.single.toPlainText(), term);
          expect(group.span.startOffset, start);
          expect(group.span.endOffset, end);
        }
        ParagraphNode bodyOf(DefinitionGroup group) =>
            group.definitions.single.single as ParagraphNode;
        expect(bodyOf(around.groups[0]).children.single, isA<StrongNode>());
        expect(bodyOf(around.groups[1]).children.single, isA<TextNode>());

        final ParagraphNode anchored = bodyOf(
          listOf(
            '<dl>\n<dt>t</dt>\n<a id="q"><dd>d</dd></a>\n</dl>',
          ).groups.single,
        );
        expect(anchored.children, hasLength(2));
        expect(anchored.children.first, isA<AnchorInlineNode>());
        expect(anchored.children.last.toPlainText(), 'd');
        expect(anchored.span.startOffset, 30);
        expect(anchored.span.endOffset, 31);

        final DefinitionGroup named = listOf(
          '<dl><a id="k"><dt>a</dt><dd>b</dd></a></dl>',
        ).groups.single;
        expect(named.term, hasLength(2));
        final MarkdownInlineNode anchor = named.term.first;
        expect(anchor, isA<AnchorInlineNode>());
        expect((anchor as AnchorInlineNode).id, 'k');
        expect(anchor.span.startOffset, 4);
        expect(anchor.span.endOffset, 38);
        expect(named.term.last.toPlainText(), 'a');
        // The element's first content carries its anchor, and only that.
        expect(bodyOf(named).children.single, isA<TextNode>());
      }
    });
  });
}
