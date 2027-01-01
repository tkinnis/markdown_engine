// Incremental parsing through the document stream's fold: the fold resumes
// from its snapshot at the boundary before an edit, walks on past the
// Markdown layer's convergence until its state equals the previous fold's,
// and assembles the fold layer from the previous fold's nodes, the
// refolded nodes and the previous fold's nodes after the convergence; the
// conversion reuses each closed subtree it shares with the previous tree
// through the memo keyed on the context it was converted in.
import 'package:markdown_engine/markdown_engine.dart';
import 'package:markdown_engine/src/ast.dart';
import 'package:markdown_engine/src/document.dart';
import 'package:markdown_engine/src/html_block_parser.dart';
import 'package:markdown_engine/src/html_fold.dart';
import 'package:test/test.dart';

const MarkdownEngine _engine = MarkdownEngine();
const IncrementalMarkdownParser _incremental = IncrementalMarkdownParser();

const List<MarkdownOptions> _presets = <MarkdownOptions>[
  MarkdownOptions.github(),
  MarkdownOptions.githubComment(),
];

/// Deterministic Park-Miller (`MINSTD`) generator, so every seed gives the
/// same documents and edits on every runtime.
final class _Rng {
  _Rng(int seed) : _state = (seed & 0x7FFFFFFF) == 0 ? 1 : seed & 0x7FFFFFFF;

  int _state;

  int next(int max) {
    _state = (_state * 48271) % 2147483647;
    return _state % max;
  }

  T pick<T>(List<T> items) => items[next(items.length)];
}

/// The edit that turns [before] into [after]: their common prefix and
/// suffix stay.
MarkdownTextEdit _editOf(String before, String after) {
  int start = 0;
  while (start < before.length &&
      start < after.length &&
      before.codeUnitAt(start) == after.codeUnitAt(start)) {
    start++;
  }
  int tail = 0;
  while (tail < before.length - start &&
      tail < after.length - start &&
      before.codeUnitAt(before.length - 1 - tail) ==
          after.codeUnitAt(after.length - 1 - tail)) {
    tail++;
  }
  return MarkdownTextEdit(
    startOffset: start,
    oldEndOffset: before.length - tail,
    newEndOffset: after.length - tail,
  );
}

/// [before]'s document edited into [after] incrementally.
IncrementalParseResult _edit(
  MarkdownDocument before,
  String after,
  MarkdownOptions options,
) => _incremental.parseIncremental(
  after,
  previousDocument: before,
  options: options,
  edit: _editOf(before.source, after),
);

/// The blocks [block] holds, as the fold layer reaches them: a run node's
/// resolved blocks, a container's children, a table cell's blocks.
List<MarkdownBlockNode> _childrenOf(MarkdownBlockNode block) =>
    <MarkdownBlockNode>[
      if (block is HtmlBlockNode) ...block.resolvedBlocks,
      if (block is AlignedBlockNode) ...block.children,
      if (block is BlockQuoteNode) ...block.children,
      if (block is AlertNode) ...block.children,
      if (block is DetailsBlockNode) ...block.children,
      if (block is FigureBlockNode) ...block.children,
      if (block is ListNode) ...block.items,
      if (block is ListItemNode) ...block.children,
      if (block is TableNode)
        for (final List<TableCellNode> row in block.rows)
          for (final TableCellNode cell in row) ...cell.blocks,
    ];

/// [block] written as its kind, span and content hash (which holds its
/// inherited context), its inline nodes' spans, and what it holds: every
/// fact but its ids, which the reconcile pairs at the top level only.
String _shapeOf(MarkdownBlockNode block) {
  final List<MarkdownInlineNode> inlines = switch (block) {
    ParagraphNode() => block.children,
    HeadingNode() => block.children,
    _ => const <MarkdownInlineNode>[],
  };
  return '${block.runtimeType}${block.span}#${block.contentHash}'
      '${inlines.map((MarkdownInlineNode node) => node.span).toList()}'
      '[${_childrenOf(block).map(_shapeOf).join(', ')}]';
}

/// Expects [result] to equal a full parse of [source]: the same export,
/// the same blocks at every depth (kind, span, content and context), and
/// the same top-level ids once the reconcile pairs the full parse's
/// blocks with the incremental ones.
void _expectFull(
  IncrementalParseResult result,
  String source,
  MarkdownOptions options,
  String why,
) {
  final MarkdownDocument full = _engine.parse(source, options: options);
  final MarkdownDocument doc = result.document;
  expect(doc.toHtml(), full.toHtml(), reason: why);
  final MarkdownDocument paired = reconcileBlockIds(doc, full);
  expect(
    <String>[for (final MarkdownBlockNode block in doc.blocks) block.blockId],
    <String>[
      for (final MarkdownBlockNode block in paired.blocks) block.blockId,
    ],
    reason: why,
  );
  expect(
    doc.blocks.map(_shapeOf).toList(),
    full.blocks.map(_shapeOf).toList(),
    reason: why,
  );
}

/// A paragraph of words with inline content that holds `<` without a tag
/// in it (code spans, inline math, link destinations and titles, full
/// reference labels) and, unless [closedTags], raw tags left open or
/// closing nothing.
String _paragraph(_Rng rng, int n, {required bool closedTags}) {
  final List<String> parts = <String>['Text $n'];
  final int count = 1 + rng.next(3);
  for (int i = 0; i < count; i++) {
    parts.add(
      rng.pick(<String>[
        'word$i',
        '`code <b> $i`',
        r'$a<b$',
        '[link](/d<$i> "title <i>")',
        '[label $i][ref$n]',
        '<b>closed $i</b>',
        '<a href="/a$i">anchor</a>',
        '<i>it</i>',
        if (!closedTags) ...<String>[
          '<b>open',
          '</b>',
          '<a href="/o$i">open link',
          '</a>',
          '</div>',
          '<td>',
          '<div> split',
          '<p>in</p> split',
        ],
      ]),
    );
  }
  return parts.join(' ');
}

/// A document of [size] blocks, with reference definitions for its labels
/// last: paragraphs, headings, lists and quotes in and around HTML
/// containers, and stray tags; when [closedTags] holds, paragraphs whose raw
/// tags all close, in containers that all close in order.
List<String> _document(_Rng rng, int size, {required bool closedTags}) {
  final List<String> blocks = <String>[];
  final List<String> closers = <String>[];
  for (int n = 0; n < size; n++) {
    final int kind = rng.next(10);
    if (kind < 2 && closers.length < 3) {
      final (String open, String close) = rng.pick(<(String, String)>[
        ('<div>', '</div>'),
        ('<div align="center">', '</div>'),
        ('<details>\n<summary>S$n</summary>', '</details>'),
        ('<table><tr><td>', '</td></tr></table>'),
      ]);
      blocks.add(open);
      closers.add(close);
    } else if (kind == 2 && closers.isNotEmpty) {
      blocks.add(closers.removeLast());
    } else if (kind == 3 && !closedTags) {
      blocks.add(rng.pick(<String>['</div>', '</td>', '<b>', '</details>']));
    } else if (kind > 6 || closedTags) {
      blocks.add(_paragraph(rng, n, closedTags: closedTags));
    } else if (kind == 4) {
      blocks.add('# Head $n ${_paragraph(rng, n, closedTags: closedTags)}');
    } else if (kind == 5) {
      blocks.add('- ${_paragraph(rng, n, closedTags: closedTags)}\n- item $n');
    } else if (kind == 6) {
      blocks.add('> ${_paragraph(rng, n, closedTags: closedTags)}');
    } else {
      blocks.add(_paragraph(rng, n, closedTags: closedTags));
    }
  }
  while (closers.isNotEmpty) {
    blocks.add(closers.removeLast());
  }
  return blocks;
}

String _sourceOf(List<String> blocks, int size) => <String>[
  ...blocks,
  for (int n = 0; n < size; n += 3) '[ref$n]: /r$n "t$n"',
].join('\n\n');

/// [blocks] with one random edit applied.
List<String> _edited(
  _Rng rng,
  List<String> blocks, {
  required bool closedTags,
}) {
  final List<String> out = List<String>.of(blocks);
  final int at = rng.next(out.length);
  switch (rng.next(closedTags ? 3 : 6)) {
    case 0:
      out[at] = '${out[at]} more';
    case 1:
      out.insert(at, _paragraph(rng, 90 + at, closedTags: closedTags));
    case 2:
      if (!out[at].startsWith('<') && !out[at].startsWith('</')) {
        out[at] = 'Plain $at.';
      } else {
        out[at] = '${out[at]}\n';
      }
    case 3:
      out.removeAt(at);
    case 4:
      out[at] = '${out[at]} <b>bold';
    default:
      out.insert(at, rng.pick(<String>['</div>', '<div>', '<b>', '</b>']));
  }
  if (out.isEmpty) {
    out.add('Empty.');
  }
  return out;
}

void main() {
  group('resume and convergence', () {
    // Mutations: converge the fold on Markdown state alone (no state
    // comparison at the boundary); resume without restoring the list of
    // active formatting elements; resume without restoring the skipped
    // entries. Each makes some edit differ from its full parse.
    test('every incremental parse of random documents with raw tags equals a '
        'full parse, edit after edit', () {
      for (final MarkdownOptions options in _presets) {
        for (int seed = 1; seed <= 120; seed++) {
          final _Rng rng = _Rng(seed * 7919);
          const int size = 12;
          List<String> blocks = _document(rng, size, closedTags: false);
          MarkdownDocument doc = _engine.parse(
            _sourceOf(blocks, size),
            options: options,
          );
          for (int step = 0; step < 5; step++) {
            blocks = _edited(rng, blocks, closedTags: false);
            final String next = _sourceOf(blocks, size);
            final IncrementalParseResult result = _edit(doc, next, options);
            _expectFull(
              result,
              next,
              options,
              '${options.githubSurface} seed $seed step $step:\n$next',
            );
            doc = result.document;
          }
        }
      }
    });

    // An edit moves what the run holds after its convergence: headings,
    // whose slugs the document numbers, lists nested in lists, and
    // paragraphs, in the run and in the runs and at base after it, each
    // taken from the Markdown layer the parser moved.
    // Mutation: take the block after each moved one from the Markdown layer
    // (red: the blocks after the edit are one off).
    test('an edit before a run\'s convergence moves headings and lists inside '
        'the run', () {
      const String tail =
          '# Head\n\n- one\n  - two\n    - three\n\nBetween *these*.\n\n'
          '## Head\n\n1. first\n\n   - inner **bold**\n\nLast `one`.\n\n'
          '```dart\ncode\n```\n\nEnd.';
      for (final MarkdownOptions options in _presets) {
        for (final (String open, String close) in <(String, String)>[
          ('<div>', '</div>'),
          (
            '<div>\n\n<div align="center">',
            '</div>\n\nIn the outer.\n\n</div>',
          ),
        ]) {
          String sourceOf(String edited) =>
              'Before.\n\n$open\n\nLead.\n\n$edited\n\n$tail\n\n$close\n\n'
              'At base.\n\n# Head\n\n- base\n  - nested\n\n'
              '<div>\n\nAnother run.\n\n# Head\n\n</div>\n\nAfter.\n';
          MarkdownDocument doc = _engine.parse(
            sourceOf('Edited.'),
            options: options,
          );
          for (final String edited in <String>[
            'Edited more.',
            'Edited more.\n\nAnd a block.',
            'Edited.\nOver\nlines.\n\n- and\n  - a list',
            '# Head\n\nEdited.',
            'Short.',
            'Shirt.',
          ]) {
            final String next = sourceOf(edited);
            final (IncrementalParseResult, int) result = countFlowSplices(
              () => _edit(doc, next, options),
            );
            final String why = '${options.githubSurface} $open: $edited';
            expect(result.$2, greaterThan(0), reason: why);
            _expectFull(result.$1, next, options, why);
            expect(
              <String>[
                for (final MarkdownOutlineItem item
                    in result.$1.document.outline)
                  '${item.slug} ${item.span}',
              ],
              <String>[
                for (final MarkdownOutlineItem item
                    in _engine.parse(next, options: options).outline)
                  '${item.slug} ${item.span}',
              ],
              reason: why,
            );
            doc = result.$1.document;
          }
        }
      }
    });

    // A heading the run holds moves with its inline content, and one the
    // document numbers again after an edit is built again for its slug with
    // that content where the edit moved it to: in the element the edit is
    // in, in a list item around it, and beside headings with formatting,
    // code and links of their own, edit after edit.
    // Mutation: build the heading again from its inline nodes as its own
    // list holds them, before the move (red: the text of the heading after
    // the edit keeps the span it had).
    test('a heading numbered again after an edit before it keeps its inline '
        'content where the edit moved it', () {
      List<String> headingsOf(MarkdownDocument doc) {
        final List<String> out = <String>[];
        void visit(MarkdownBlockNode block) {
          if (block is HeadingNode) {
            out.add(
              '${block.slug} ${block.span} '
              '${block.children.map((MarkdownInlineNode n) => n.span)}',
            );
          }
          _childrenOf(block).forEach(visit);
        }

        doc.blocks.forEach(visit);
        return out;
      }

      const String table = '|a|b|\n|-|-|\n|x|y|';
      final List<(String, List<String>)> cases = <(String, List<String>)>[
        (
          '<ul><li>\n\n<div>\n\n@$table\n\n# Head\n',
          <String>['# Head\n\n', '# Head\n\n# Head\n\n', '', 'Text.\n\n'],
        ),
        (
          '<div>\n\nLead.\n\n@Middle.\n\n# Head *em* `code`\n\nText.\n\n'
              '## Head *em* `code`\n\n## [Link](/l) and **bold**\n\n</div>\n',
          <String>[
            '# Head *em* `code`\n\n',
            'Longer text.\n\n# Head *em* `code`\n\n',
            '## [Link](/l) and **bold**\n\n',
            '',
          ],
        ),
      ];
      for (final MarkdownOptions options in _presets) {
        for (final (String template, List<String> edits) in cases) {
          MarkdownDocument doc = _engine.parse(
            template.replaceFirst('@', ''),
            options: options,
          );
          for (final String edit in edits) {
            final String next = template.replaceFirst('@', edit);
            final IncrementalParseResult result = _edit(doc, next, options);
            final String why = '${options.githubSurface}:\n$next';
            expect(
              headingsOf(result.document),
              headingsOf(_engine.parse(next, options: options)),
              reason: why,
            );
            _expectFull(result, next, options, why);
            doc = result.document;
          }
        }
      }
    });

    // A document whose raw tags all close resumes at the boundary before
    // its edit: the fold walks the edited blocks and converges after them,
    // and the converter converts the edited blocks and the open elements
    // around them, every other closed subtree through its memo.
    // Mutation: converge the fold on Markdown state alone is not this
    // case's; resume the fold at its run's start (red: the walk and the
    // conversions cover the run).
    test('a document whose raw tags all close resumes at its edit', () {
      for (final MarkdownOptions options in _presets) {
        int resumedInsideRuns = 0;
        for (int seed = 1; seed <= 120; seed++) {
          final _Rng rng = _Rng(seed * 104729);
          const int size = 16;
          final List<String> blocks = _document(rng, size, closedTags: true);
          final String source = _sourceOf(blocks, size);
          final MarkdownDocument doc = _engine.parse(source, options: options);
          final int at = rng.next(blocks.length);
          if (blocks[at].startsWith('<')) {
            continue;
          }
          final List<String> edited = List<String>.of(blocks)
            ..[at] = blocks[at].replaceFirst('Text', 'Edited');
          final String next = _sourceOf(edited, size);
          final ((IncrementalParseResult, int), int) probed =
              countFoldUnitConversions(
                () => countFoldWalkedBlocks(() => _edit(doc, next, options)),
              );
          final IncrementalParseResult result = probed.$1.$1;
          final int walked = probed.$1.$2;
          final int converted = probed.$2;
          final String why = '${options.githubSurface} seed $seed:\n$next';
          _expectFull(result, next, options, why);
          // The open elements around the edit, and each closed container
          // the run holds, convert again: the Markdown parts in them convert
          // through their memos.
          final int spine = blocks
              .where(
                (String block) =>
                    block.startsWith('<') && !block.startsWith('</'),
              )
              .length;
          if (walked > 0) {
            resumedInsideRuns++;
          }
          // The edit window's own resolution walks its blocks once, and the
          // refold walks them again from the boundary before them, with at
          // most the one block whose state the comparison takes after them.
          expect(
            walked,
            lessThanOrEqualTo(2 * result.reparsedBlockCount + 1),
            reason: 'walked $walked: $why',
          );
          expect(
            converted,
            lessThanOrEqualTo(result.reparsedBlockCount + spine + 1),
            reason: 'converted $converted: $why',
          );
        }
        expect(resumedInsideRuns, greaterThan(5));
      }
    });

    // A `<b>` opened inside a div stays on the list of active formatting
    // elements when the div's end tag closes it, and the text after the
    // div reconstructs it, so the stream is not at base there: a run
    // resumed inside the div keeps the entry. Mutation: resume without
    // restoring the formatting list (red: the run ends at the div's end,
    // and the paragraph after it is not bold).
    test('a resumed run keeps the formatting a stray tag left active', () {
      for (final MarkdownOptions options in _presets) {
        const String source =
            '<div>\n<b>\n\nPara A.\n\nPara B.\n\nPara C.\n\n</div>\n\n'
            'After.\n';
        final MarkdownDocument doc = _engine.parse(source, options: options);
        expect(documentRunIndex(doc).snapshots.length, greaterThan(0));
        final String next = source.replaceFirst('Para C.', 'Para *Cee*.');
        final (IncrementalParseResult, int) walked = countFoldWalkedBlocks(
          () => _edit(doc, next, options),
        );
        _expectFull(walked.$1, next, options, '${options.githubSurface}');
        expect(walked.$2, lessThanOrEqualTo(3));
      }
    });

    // An element past the inline depth bound that the file view removes
    // with its content is a skipped entry on the stack: what the blocks
    // inside it hold is discarded, a resumed run's edited block among
    // them. Mutation: resume without restoring the skipped entries (red:
    // the edited paragraph is kept).
    test('a resumed run keeps the skipped entries open at its boundary', () {
      const MarkdownOptions options = MarkdownOptions.github(
        budgets: MarkdownBudgets(maxHtmlInlineDepth: 1),
      );
      const String source =
          '<div>\n<span><video>\n\nPara A.\n\nPara B.\n\nPara C.\n\n'
          '</video></span>\n</div>\n\nAfter.\n';
      final MarkdownDocument doc = _engine.parse(source, options: options);
      expect(doc.toHtml(), isNot(contains('Para')));
      final String next = source.replaceFirst('Para B.', 'Para Bee.');
      final (IncrementalParseResult, int) walked = countFoldWalkedBlocks(
        () => _edit(doc, next, options),
      );
      _expectFull(walked.$1, next, options, 'skipped entries');
      expect(walked.$1.document.toHtml(), isNot(contains('Bee')));
      expect(walked.$2, 1);
    });

    // A run resumed at an edit shares its closed nodes with the document the
    // edit started from. Mutations: append fostered text to the shared text
    // before the table (red: the table edits); bind a resumed run's
    // attachment to a node that holds one (red: the others).
    test('an edit leaves the document it started from as it was', () {
      for (final MarkdownOptions options in <MarkdownOptions>[
        ..._presets,
        const MarkdownOptions(resolveHtml: true),
      ]) {
        for (final (String before, int at, String inserted)
            in <(String, int, String)>[
              (
                '<div>\n\n<table><tr><td>\n\nx\n\n</td></tr></table>\n',
                32,
                '<',
              ),
              ('<option>\n\nx</b>\n\n', 17, '</i>\n\n'),
              ('<ul>\n\n<</a>\n\n', 13, 'y\n\n'),
              ('<center>\n\n</code></b>\n\n', 23, '<b>\n\n'),
            ]) {
          final MarkdownDocument held = _engine.parse(before, options: options);
          final String html = held.toHtml();
          final List<String> shapes = held.blocks.map(_shapeOf).toList();
          final String after = before.replaceRange(at, at, inserted);
          final IncrementalParseResult result = _edit(held, after, options);
          _expectFull(result, after, options, after);
          expect(held.toHtml(), html, reason: after);
          expect(held.blocks.map(_shapeOf).toList(), shapes, reason: after);
        }
      }
    });

    // Mutations: as above, each red here too.
    test('a stream leaves every document it published as it was', () {
      for (final MarkdownOptions options in <MarkdownOptions>[
        ..._presets,
        const MarkdownOptions(resolveHtml: true),
      ]) {
        for (final String source in <String>[
          '<div>\n\n<table><tr><td>\n\nx\n\n</td></tr></table>\n',
          '<ul>\n\n<</a>\n\n</code>\n\ny\n\n',
          '<option>\n\nx</b>\n\n</i>\n\ny\n\n',
          '<ul>\n\n<select><tr>\n\n<span>\n\n</b>\n\n',
        ]) {
          final StreamingMarkdownController controller =
              StreamingMarkdownController(
                engine: MarkdownEngine(defaultOptions: options),
              );
          final List<(MarkdownDocument, String)> published =
              <(MarkdownDocument, String)>[];
          for (int i = 0; i < source.length; i++) {
            final MarkdownDocument document = controller.append(source[i]);
            published.add((document, document.toHtml()));
          }
          for (final (MarkdownDocument document, String html) in published) {
            expect(document.toHtml(), html, reason: document.source);
          }
          expect(
            published.last.$1.toHtml(),
            _engine.parse(source, options: options).toHtml(),
          );
          controller.dispose();
        }
      }
    });

    // A run is one fragment for the HTML budgets, and its tree converts
    // again whole, so a closed subtree it shares with a previous tree
    // admits what its memo recorded only while the budgets have room: the
    // same tree converted under a smaller budget stops where a fresh
    // conversion does, and an edit that adds HTML blocks above shared ones
    // moves the stop. Mutation: admit a memo without the budgets' room
    // (red: the tree converted again keeps every block).
    test('a shared subtree past a moved budget stop is left out', () {
      const MarkdownOptions options = MarkdownOptions.github(
        budgets: MarkdownBudgets(maxHtmlBlocks: 4),
      );
      // The texts of the div's blocks, a block an HTML block maps to by its
      // own resolved blocks.
      List<String> textsIn(MarkdownDocument doc) => <String>[
        for (final MarkdownBlockNode block
            in (doc.blocks.single as AlignedBlockNode).children)
          if (block is HtmlBlockNode)
            for (final MarkdownBlockNode inner in block.resolvedBlocks)
              inner.toPlainText()
          else
            block.toPlainText(),
      ];
      // The first HTML block takes the div's slot, so the later ones
      // record what they admit.
      const String source =
          '<div>\n\n<p>z</p>\n\nLead.\n\nMid.\n\n<p>a</p>\n\n<p>b</p>\n\n'
          '</div>\n';
      final MarkdownDocument doc = _engine.parse(source, options: options);
      expect(textsIn(doc), <String>['z', 'Lead.', 'Mid.', 'a', 'b']);
      final String next = source.replaceFirst('Mid.', '<p>L</p>');
      final IncrementalParseResult result = _edit(doc, next, options);
      _expectFull(result, next, options, 'moved stop');
      expect(textsIn(result.document), <String>['z', 'Lead.', 'L', 'a']);

      // The blocks at a run's root record their memos as the parse
      // converts them; the tree converted again under two blocks stops
      // after the second, with the rest.
      const String spans = '<span>\nx</span>\n\n<p>a</p><p>b</p><p>c</p>\n';
      final MarkdownDocument wide = _engine.parse(
        spans,
        options: const MarkdownOptions.github(),
      );
      final HtmlFoldRun run = documentRunIndex(wide).runs.single;
      const MarkdownOptions narrow = MarkdownOptions.github(
        budgets: MarkdownBudgets(maxHtmlBlocks: 2),
      );
      int nextId = 0;
      final ({
        List<MarkdownBlockNode> blocks,
        bool restOmitted,
        List<({HtmlElement element, List<int> path})> headingBindings,
        List<AbsorbedHeading> absorbedHeadings,
        bool absorbsHeadings,
        Map<List<MarkdownBlockNode>, KnownChildEnds>? childEnds,
        int inlines,
        bool holdsIds,
        int? sectionFoldStart,
      })
      again = convertFoldRunTree(
        run.tree,
        options: narrow,
        source: FoldSource(spans),
        runSpan: wide.blocks.single.span,
        lineOf: (int offset) => 1,
        nextId: () => 'again-${nextId++}',
        htmlBlocks: const <HtmlBlockNode>[],
      );
      final HtmlBlockNode fresh =
          _engine.parse(spans, options: narrow).blocks.single as HtmlBlockNode;
      expect(again.restOmitted, isTrue);
      expect(
        (again.blocks.single as HtmlBlockNode).resolvedBlocks.length,
        fresh.resolvedBlocks.length,
      );
    });

    // A conversion that reads a closed element through its memo makes none
    // of the ids the element's nodes hold, and still tells of them.
    // Mutation: drop the read of `_FoldUnitMemo.holdsIds` in
    // `_foldUnitFromMemo` (red: the conversion tells of no such id).
    test(
      'a tree converted again tells of an id an earlier conversion made',
      () {
        const MarkdownOptions options = MarkdownOptions.github();
        for (final (String source, bool holds) in const <(String, bool)>[
          ('<code>\n\n> [!TIP]\n>\n> a\n\nx\n', true),
          ('<code>\n\n> a\n\nx\n', false),
        ]) {
          final MarkdownDocument doc = _engine.parse(source, options: options);
          final HtmlFoldRun run = documentRunIndex(doc).runs.single;
          expect(run.holdsIds, holds, reason: source);
          int ids = 0;
          final bool again = convertFoldRunTree(
            run.tree,
            options: options,
            source: FoldSource(source),
            runSpan: SourceSpan(
              startOffset: 0,
              endOffset: source.length,
              startLine: 1,
              endLine: '\n'.allMatches(source).length,
            ),
            lineOf: (int offset) => 1,
            nextId: () => 'again-${ids++}',
            htmlBlocks: const <HtmlBlockNode>[],
          ).holdsIds;
          expect(ids, 1, reason: source);
          expect(again, holds, reason: source);
        }
      },
    );
  });

  group('cache context', () {
    // An HTML block's identity holds the context it was resolved in, so
    // the reconcile never pairs a resolution made in another context.
    // Mutation: key the cache on the literal alone (red: the two blocks
    // hash alike).
    test(
      'the same literal at the top level and inside an item resolves '
      'differently, and an edit that moves it reuses no stale resolution',
      () {
        for (final MarkdownOptions options in _presets) {
          const String top = '</li>x\n\nAfter.\n';
          const String item = '- </li>x\n\nAfter.\n';
          final MarkdownDocument topDoc = _engine.parse(top, options: options);
          final MarkdownDocument itemDoc = _engine.parse(
            item,
            options: options,
          );
          expect(topDoc.toHtml(), isNot(itemDoc.toHtml()));
          final HtmlBlockNode topBlock =
              documentMarkdownLayer(topDoc).first as HtmlBlockNode;
          final HtmlBlockNode itemBlock =
              (((documentMarkdownLayer(itemDoc).first as ListNode).items.single)
                      .children
                      .single
                  as HtmlBlockNode);
          expect(topBlock.literal, itemBlock.literal);
          expect(topBlock.contentHash, isNot(itemBlock.contentHash));
          _expectFull(_edit(topDoc, item, options), item, options, 'in');
          _expectFull(_edit(itemDoc, top, options), top, options, 'out');
        }
      },
    );

    // A closed subtree's memo is keyed on the inline wrappers active
    // around it: the same element under another wrapper converts again.
    // Mutation: key the subtree cache without its wrapper chain (red: the
    // paragraph keeps the bold of the tree it was first converted in).
    test('a closed subtree under another wrapper converts again', () {
      const MarkdownOptions options = MarkdownOptions.github();
      const String source = '<div>\n\nPara.\n\n</div>\n';
      final MarkdownDocument doc = _engine.parse(source, options: options);
      final HtmlFoldRun run = documentRunIndex(doc).runs.single;
      final HtmlElement div =
          run.tree.root.children.firstWhere(
                (HtmlNode node) => node is HtmlElement,
              )
              as HtmlElement;
      final HtmlElement part =
          div.children.firstWhere(
                (HtmlNode node) =>
                    node is HtmlElement &&
                    markdownBlockOfHtmlElement(node) != null,
              )
              as HtmlElement;
      final MarkdownBlockNode paragraph = markdownBlockOfHtmlElement(
        part,
      )!.block;
      // The same closed element, under a `<b>` the tree holds around
      // it.
      final int bold = htmlModelTagIdOf('b');
      final HtmlElement wrapper = HtmlElement(bold, const <HtmlAttribute>[]);
      wrapper.children.add(part);
      final HtmlElement root = HtmlElement(
        run.tree.root.tagId,
        const <HtmlAttribute>[],
      );
      root.children.add(wrapper);
      final HtmlTree moved = HtmlTree.derived(
        root,
        run.tree.names,
        repairs: 0,
        elementKinds: 0,
        filteredElements: false,
        replayCanChange: false,
      );
      int next = 0;
      final List<MarkdownBlockNode> blocks = convertFoldRunTree(
        moved,
        options: options,
        source: FoldSource(source),
        runSpan: paragraph.span,
        lineOf: (int offset) => 1,
        nextId: () => 'x-${next++}',
        htmlBlocks: const <HtmlBlockNode>[],
      ).blocks;
      final ParagraphNode converted = blocks.single as ParagraphNode;
      expect(converted.children.single, isA<StrongNode>());
    });

    // The memo of a block's resolution is keyed on its literal map: the
    // same literal inside a quote, whose `>` markers its map skips, resolves
    // with its own spans. Mutation: leave the literal map out of the key
    // (red: the quote's block reads the top-level spans).
    test(
      'the same literal inside a quote with a different literal map resolves '
      'with its own spans',
      () {
        const MarkdownOptions options = MarkdownOptions();
        // The second line's marker loses its space: the literal stays, and
        // its map moves the line one column left.
        const String spaced = 'Lead.\n\n> <div>\n> <b>x</b>\n> </div>\n';
        const String quoted = 'Lead.\n\n> <div>\n><b>x</b>\n> </div>\n';
        final MarkdownDocument spacedDoc = _engine.parse(
          spaced,
          options: options,
        );
        final HtmlBlockNode spacedBlock =
            (spacedDoc.blocks.last as BlockQuoteNode).children.single
                as HtmlBlockNode;
        expect(spacedBlock.resolvedBlocks, isNotEmpty);
        final IncrementalParseResult result = _edit(spacedDoc, quoted, options);
        _expectFull(result, quoted, options, 'quoted');
        final HtmlBlockNode quotedBlock =
            (result.document.blocks.last as BlockQuoteNode).children.single
                as HtmlBlockNode;
        final HtmlBlockNode fullBlock =
            (_engine.parse(quoted, options: options).blocks.last
                        as BlockQuoteNode)
                    .children
                    .single
                as HtmlBlockNode;
        expect(quotedBlock.literal, spacedBlock.literal);
        expect(
          htmlBlockLiteralMapOf(quotedBlock),
          isNot(htmlBlockLiteralMapOf(spacedBlock)),
        );
        expect(quotedBlock.resolvedBlocks, fullBlock.resolvedBlocks);
      },
    );
  });

  group('snapshot cost', () {
    // At base the stream's state is one shared fact: a well-formed
    // document stores a snapshot only at the boundaries inside its open
    // element. Mutation: take a snapshot at every boundary (red: the plain
    // document counts its boundaries).
    test('a snapshot is taken only at the boundaries inside a run', () {
      final StringBuffer inside = StringBuffer('<div>\n\n');
      final StringBuffer plain = StringBuffer();
      for (int i = 0; i < 1000; i++) {
        inside.write('Paragraph $i.\n\n');
        plain.write('Paragraph $i.\n\n');
      }
      inside.write('</div>\n');
      for (final MarkdownOptions options in _presets) {
        final (MarkdownDocument, int) wrapped = countFoldSnapshots(
          () => _engine.parse(inside.toString(), options: options),
        );
        // The boundaries before each paragraph and before `</div>`.
        expect(wrapped.$2, 1001);
        expect(documentRunIndex(wrapped.$1).snapshots.length, 1001);
        final (MarkdownDocument, int) bare = countFoldSnapshots(
          () => _engine.parse('<b>x</b>\n\n$plain', options: options),
        );
        expect(bare.$2, 0);
      }
    });
  });
}
