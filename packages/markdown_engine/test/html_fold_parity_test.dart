import 'package:markdown_engine/markdown_engine.dart';
import 'package:markdown_engine/src/document.dart'
    show debugDocumentHeadingCount, debugDocumentKnownNoHeadings;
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
        const String before = '<select>\n\n\nk';
        const String after = '<select>\n\n5\n\nk';
        final IncrementalParseResult edited = _applyEdit(
          before,
          start: 10,
          oldEnd: 10,
          insert: '5\n',
          expectedAfter: after,
          options: options,
        );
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
        expect(spans.last.endOffset, 14);
        expect(spans.last.endLine, 5);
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
    }
  });
}
