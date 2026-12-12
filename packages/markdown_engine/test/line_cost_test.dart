// Counted cost of the line queries and the rendered-text builder (span
// reads and node visits, not time), and static checks that no query path
// can parse or keep state.
import 'dart:io';
import 'dart:math';

import 'package:markdown_engine/markdown_engine.dart';
import 'package:markdown_engine/src/ast.dart'
    show
        LineQueryWork,
        countLineQueryWork,
        htmlBlockResolutionOptions,
        rawPreResolvedHtmlFragment,
        resolveHtmlBlockFragmentTransient;
import 'package:markdown_engine/src/html_block_parser.dart'
    show HtmlBlockEntry, ResolvedHtmlFragment;
import 'package:markdown_engine/src/rendered_text.dart'
    show countRenderedTextNodeVisits;
import 'package:test/test.dart';

import 'support/fuzz_r8.dart' as r8;
import 'support/line_cost.dart';
import 'support/line_generator.dart';
import 'support/line_invariants.dart' show allPaths, blockInlines;
import 'support/line_oracle.dart' show blockChildren;
import 'support/repo_root.dart';

const MarkdownEngine _engine = MarkdownEngine();

/// The shapes whose line queries must stay logarithmic in their size.
final Map<String, String Function(int)>
_shapes = <String, String Function(int)>{
  'deep3': (int n) =>
      '- a\n  - b\n${List<String>.generate(n, (int i) => '    - leaf *$i* t\n').join()}',
  'ordered10': (int n) =>
      '10. intro\n\n${List<String>.generate(n, (int i) => '    para *$i* t\n\n').join()}',
  'list-in-quote': (int n) =>
      List<String>.generate(n, (int i) => '> - item $i\n').join(),
  'list-in-item': (int n) =>
      '- top\n${List<String>.generate(n, (int i) => '  - item $i\n').join()}',
  'term-definitions': (int n) =>
      'Term\n${List<String>.generate(n, (int i) => ': def $i\n').join()}',
  'alert-list': (int n) =>
      '> [!NOTE]\n${List<String>.generate(n, (int i) => '> - item $i\n').join()}',
};

/// The most child-span reads any line's blockPathAtLine, and any lineOf on
/// its answer (less the run scan, counted apart), make on [doc].
(int, int) _maxReads(MarkdownDocument doc, int lines) {
  int path = 0;
  int line = 0;
  for (int l = 1; l <= lines; l++) {
    final (List<MarkdownBlockNode> p, LineQueryWork w) = countLineQueryWork(
      () => doc.blockPathAtLine(l),
    );
    path = max(path, w.childSpanReads);
    final (_, LineQueryWork lw) = countLineQueryWork(() => doc.lineOf(p, 1));
    expect(lw.runScanSteps, lessThanOrEqualTo(runBound(p)));
    line = max(line, lw.childSpanReads);
    expect(w.childSpanReads, lessThanOrEqualTo(childReadBound(doc, p)));
    expect(lw.childSpanReads, lessThanOrEqualTo(childReadBound(doc, p)));
  }
  return (path, line);
}

bool _isLeafInline(MarkdownInlineNode n) =>
    n is ImageNode || n is PictureInlineNode;

List<MarkdownInlineNode> _inlineKids(MarkdownInlineNode n) => switch (n) {
  EmphasisNode() => n.children,
  StrongNode() => n.children,
  StrikethroughNode() => n.children,
  HighlightNode() => n.children,
  SubscriptNode() => n.children,
  SuperscriptNode() => n.children,
  LinkNode() => n.children,
  KbdInlineNode() => n.children,
  AbbrInlineNode() => n.children,
  _ => const <MarkdownInlineNode>[],
};

/// The blocks and inline nodes of [b]'s subtree, an image or picture
/// counting as one node (its rendered text is its `alt`), with the blocks and
/// table captions of each HTML block's fragment resolved under [options].
int subtreeNodeCount(
  MarkdownBlockNode b,
  List<List<MarkdownBlockNode>> paths,
  MarkdownOptions options,
) {
  int count = 0;
  void inline(MarkdownInlineNode n) {
    count++;
    if (!_isLeafInline(n)) {
      _inlineKids(n).forEach(inline);
    }
  }

  late final void Function(MarkdownBlockNode) fragmentBlock;
  void block(MarkdownBlockNode node) {
    count++;
    for (final List<MarkdownInlineNode> list in blockInlines(node)) {
      list.forEach(inline);
    }
    if (node is! HtmlBlockNode) {
      return;
    }
    final ResolvedHtmlFragment fragment =
        rawPreResolvedHtmlFragment(node) ??
        resolveHtmlBlockFragmentTransient(
          node,
          options: htmlBlockResolutionOptions(node, options),
          baseSpan: SourceSpan.zero,
        );
    final List<HtmlBlockEntry>? entries = fragment.entries;
    if (entries == null) {
      fragment.blocks.forEach(fragmentBlock);
      return;
    }
    for (final HtmlBlockEntry entry in entries) {
      final List<MarkdownInlineNode>? caption = entry.tableCaption;
      if (entry.block is TableNode && caption != null) {
        caption.forEach(inline);
      }
      fragmentBlock(entry.block);
    }
  }

  fragmentBlock = (MarkdownBlockNode node) {
    block(node);
    blockChildren(node).forEach(fragmentBlock);
  };

  for (final List<MarkdownBlockNode> path in paths) {
    if (!path.any((MarkdownBlockNode x) => x.blockId == b.blockId)) {
      continue;
    }
    block(path.last);
  }
  return count;
}

String _libSource(String name) =>
    File(packagePath('lib/src/$name')).readAsStringSync();

/// Top-level declarations of [source] whose type is an Expando, Map, List
/// or Set.
List<String> _topLevelCollections(String source) => <String>[
  for (final RegExpMatch m in RegExp(
    r'^(?:(?:final|var|late|const) )?(?:Expando|Map|List|Set|HashMap|LinkedHashMap)\s*<[^\n]*?\b(_?[A-Za-z]\w*)\s*=',
    multiLine: true,
  ).allMatches(source))
    m.group(1)!,
];

void main() {
  group('line query span reads', () {
    for (final MapEntry<String, String Function(int)> shape
        in _shapes.entries) {
      test('${shape.key}: reads grow at most 1.2x from N=1,000 to N=2,000', () {
        final List<(int, int)> reads = <(int, int)>[];
        for (final int n in <int>[1000, 2000]) {
          final String src = shape.value(n);
          final MarkdownDocument doc = _engine.parse(src);
          expect(footnoteCount(doc), 0);
          reads.add(_maxReads(doc, '\n'.allMatches(src).length));
        }
        expect(
          reads[1].$1 / reads[0].$1,
          lessThanOrEqualTo(1.2),
          reason: 'blockPathAtLine $reads',
        );
        expect(
          reads[1].$2 / reads[0].$2,
          lessThanOrEqualTo(1.2),
          reason: 'lineOf $reads',
        );
      });
    }

    test(
      'footnote passes over every line of four reference documents stay at their counts',
      () {
        int scans(String src) {
          final MarkdownDocument doc = _engine.parse(src);
          int total = 0;
          for (int l = 1; l <= src.split('\n').length; l++) {
            total += countLineQueryWork(
              () => doc.blockPathAtLine(l),
            ).$2.footnoteScans;
          }
          return total;
        }

        final StringBuffer interleaved = StringBuffer();
        for (int i = 0; i < 400; i++) {
          interleaved.write('para $i[^n$i]\n\n[^n$i]: note $i\n\n');
        }
        expect(scans(interleaved.toString()), 1999);
        // The gap line before each top-level definition list makes one pass
        // that cannot match: the list holds blocks, but its first line is a
        // term line.
        final StringBuffer definitions = StringBuffer();
        for (int i = 0; i < 200; i++) {
          definitions.write(
            'para $i[^n$i]\n\n[^n$i]: note $i\n\nTerm $i\n: a\n\nTerm2 $i\n: b\n\n: c\n\n',
          );
        }
        expect(scans(definitions.toString()), 2790);
        final StringBuffer nested = StringBuffer();
        for (int i = 0; i < 200; i++) {
          nested.write(
            'p $i[^o$i] q[^i$i]\n\n[^o$i]: outer $i\n\n    > [^i$i]: inner $i\n\n',
          );
        }
        expect(scans(nested.toString()), 1599);
        // Nested definitions sharing all their lines are decided inside the
        // same pass.
        final StringBuffer ties = StringBuffer();
        for (int i = 0; i < 200; i++) {
          ties.write('x[^a$i] y[^b$i]\n\n[^a$i]: > [^b$i]: inner $i\n\n');
        }
        expect(scans(ties.toString()), 999);
      },
    );

    test(
      'footnote reads stay within (1 + gap levels) passes of F definitions',
      () {
        for (final int f in <int>[500, 2000]) {
          final List<int> perm = List<int>.generate(f, (int i) => i)
            ..shuffle(Random(7));
          final StringBuffer b = StringBuffer();
          for (int i = 0; i < f; i++) {
            b.write('Paragraph $i cites a note[^a${perm[i]}] with words.\n\n');
            b.write('[^a$i]: Note $i body text.\n\n');
          }
          final MarkdownDocument doc = _engine.parse(b.toString());
          expect(footnoteCount(doc), f);
          for (int l = 1; l <= 4 * f; l += 7) {
            final (List<MarkdownBlockNode> p, LineQueryWork w) =
                countLineQueryWork(() => doc.blockPathAtLine(l));
            final int g = w.footnoteGapChecks;
            expect(
              w.footnoteSpanReads,
              lessThanOrEqualTo((1 + g) * f),
              reason: 'F=$f L$l',
            );
            expect(w.footnoteScans, lessThanOrEqualTo(1 + g));
            expect(g, lessThanOrEqualTo(p.length + 1));
            expect(w.childSpanReads, lessThanOrEqualTo(childReadBound(doc, p)));
            final (_, LineQueryWork lw) = countLineQueryWork(
              () => doc.lineOf(p),
            );
            expect(lw.footnoteSpanReads, 0);
          }
        }
      },
    );
  });

  group('renderedTextOf node visits', () {
    test('visits exactly the nodes of the block subtree', () {
      final List<String> sources = <String>[
        for (int seed = 0; seed < 300; seed++) r8.doc(Random(seed)),
        for (int seed = 0; seed < 100; seed++)
          LineGenerator(seed, maxDepth: 3).document().source(),
      ];
      for (final String src in sources) {
        final MarkdownDocument doc = _engine.parse(src);
        final List<List<MarkdownBlockNode>> paths = allPaths(doc);
        for (final List<MarkdownBlockNode> path in paths) {
          final MarkdownBlockNode b = path.last;
          final (_, int visits) = countRenderedTextNodeVisits(
            () => doc.renderedTextOf(b),
          );
          expect(
            visits,
            subtreeNodeCount(b, paths, doc.options),
            reason: '${b.runtimeType} in $src',
          );
        }
      }
    });
  });

  group('toPlainText', () {
    test('the source style never enters the rendered-text builder', () {
      for (int seed = 0; seed < 200; seed++) {
        final String src = r8.doc(Random(seed));
        final MarkdownDocument doc = _engine.parse(src);
        final (_, int docVisits) = countRenderedTextNodeVisits(doc.toPlainText);
        expect(docVisits, 0);
        final (_, int engineVisits) = countRenderedTextNodeVisits(
          () => _engine.toPlainText(src),
        );
        expect(engineVisits, 0);
      }
    });

    test(
      'the rendered style is one builder walk over each top-level block',
      () {
        for (int seed = 0; seed < 200; seed++) {
          final MarkdownDocument doc = _engine.parse(r8.doc(Random(seed)));
          final List<List<MarkdownBlockNode>> paths = allPaths(doc);
          int expected = 0;
          for (final MarkdownBlockNode b in doc.blocks) {
            expected += subtreeNodeCount(b, paths, doc.options);
          }
          final (String text, int visits) = countRenderedTextNodeVisits(
            () => doc.toPlainText(style: MarkdownTextStyle.rendered),
          );
          expect(visits, expected);
          expect(
            text,
            <String>[
              for (final MarkdownBlockNode b in doc.blocks)
                if (doc.renderedTextOf(b).text.isNotEmpty)
                  doc.renderedTextOf(b).text,
            ].join('\n\n'),
          );
        }
      },
    );
  });

  group('static checks', () {
    test(
      'rendered_text.dart, ast.dart and resumable_boundaries.dart import neither parser, and document.dart imports no block parser, so no query path parses',
      () {
        for (final String name in <String>[
          'rendered_text.dart',
          'ast.dart',
          'resumable_boundaries.dart',
        ]) {
          final String src = _libSource(name);
          expect(
            src,
            isNot(contains("import 'block_parser.dart'")),
            reason: name,
          );
          expect(
            src,
            isNot(contains("import 'inline_parser.dart'")),
            reason: name,
          );
        }
        expect(
          _libSource('document.dart'),
          isNot(contains("import 'block_parser.dart'")),
        );
      },
    );

    test(
      'the rendered-text builder and the line resolver keep no top-level collection',
      () {
        expect(_topLevelCollections(_libSource('rendered_text.dart')), isEmpty);
        final String ast = _libSource('ast.dart');
        final int from = ast.indexOf(
          'final DebugCounterSlot<LineQueryWork> _lineQueryWork',
        );
        final int to = ast.indexOf('SourceSpan createUncheckedSpan(');
        expect(from, greaterThan(0));
        expect(to, greaterThan(from));
        expect(_topLevelCollections(ast.substring(from, to)), isEmpty);
        // The document's only one is the CR offset index.
        expect(_topLevelCollections(_libSource('document.dart')), <String>[
          '_crIndexExpando',
        ]);
      },
    );
  });
}
