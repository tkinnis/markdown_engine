// The blocks an HTML heading element that holds blocks becomes: the heading
// that leads the group, marked so that it draws no rule, and the block that
// ends the group, which draws the rule. A lead without an end would draw a
// heading with no rule.
import 'dart:math' as math;

import 'package:markdown_engine/markdown_engine.dart';
import 'package:markdown_engine/src/ast.dart'
    show
        HtmlInheritedContext,
        childBlockListsOf,
        htmlInheritedContextOf,
        resolveHtmlBlockFragment;
import 'package:markdown_engine/src/drawn_block.dart' show blockDrawsNothing;
import 'package:test/test.dart';

MarkdownDocument _parse(
  String source, {
  int maxHtmlBlocks = MarkdownBudgets.defaultMaxHtmlBlocks,
  int maxHtmlInlines = MarkdownBudgets.defaultMaxHtmlInlines,
}) => const MarkdownEngine().parse(
  source,
  options: MarkdownOptions.github(
    budgets: MarkdownBudgets(
      maxHtmlBlocks: maxHtmlBlocks,
      maxHtmlInlines: maxHtmlInlines,
    ),
  ),
);

/// The blocks of [document] in document order, each before the blocks in it.
List<MarkdownBlockNode> _blocksOf(MarkdownDocument document) {
  final List<MarkdownBlockNode> out = <MarkdownBlockNode>[];
  void all(List<MarkdownBlockNode> blocks) {
    for (final MarkdownBlockNode block in blocks) {
      out.add(block);
      childBlockListsOf(block).forEach(all);
    }
  }

  all(document.blocks);
  return out;
}

/// The levels of the headings of [document] that lead a group no later block
/// ends with a rule of that level, or of a level above it.
List<int> _unended(MarkdownDocument document) {
  final List<int> open = <int>[];
  for (final MarkdownBlockNode block in _blocksOf(document)) {
    final HtmlInheritedContext? context = htmlInheritedContextOf(block);
    final int? ended = context?.endsHeadingLevel;
    if (ended != null) {
      while (open.isNotEmpty && open.last >= ended) {
        open.removeLast();
      }
    }
    if (block is HeadingNode && (context?.leadsHeadingGroup ?? false)) {
      open.add(block.level);
    }
  }
  return open;
}

bool _drawsNothing(MarkdownBlockNode block) => blockDrawsNothing(
  block,
  options: const MarkdownOptions.github(),
  anyDraws: (List<MarkdownBlockNode> blocks, _) => !blocks.every(_drawsNothing),
  fragmentOf: resolveHtmlBlockFragment,
);

/// Whether a block of [document] that draws nothing ends a heading's group.
bool _endsOnNothing(MarkdownDocument document) => _blocksOf(document).any(
  (MarkdownBlockNode block) =>
      htmlInheritedContextOf(block)?.endsHeadingLevel != null &&
      _drawsNothing(block),
);

int _leads(MarkdownDocument document) => _blocksOf(document)
    .where(
      (MarkdownBlockNode block) =>
          htmlInheritedContextOf(block)?.leadsHeadingGroup ?? false,
    )
    .length;

/// A document of raw HTML and Markdown in which headings open, close, nest
/// and stay open in any order.
String _randomDocument(math.Random random) {
  const List<String> pieces = <String>[
    '<h1>', '<h2>', '<h2>', '<h2>Lead', '<h3>', '<h2 align="left">', //
    '</h1>', '</h2>', '</h2>', '</h2>', '</h3>', '<b>', '</b>', '<a href="x">',
    '</a>', '<div>', '</div>', '<p>x</p>', '<p>y', '<p></p>', '<a id="i"></a>',
    'text', '\n\n', '\n\n', '\n\n', '\n\n> ', '\n\n- ', '\n\n# ', '\n\n---\n\n',
    '\n\n| a | b |\n|---|---|\n| c <p>d</p><p>e</p> | f |\n\n',
    '<ul><li>i</li></ul>', '<table><tr><td>c</td></tr></table>',
    '<br>', '<img src="a.png" align="left">', '<details>', '</details>',
    '\n\n```\ncode\n```\n\n', '<blockquote>', '</blockquote>', '\n',
  ];
  return <String>[
    for (int n = 3 + random.nextInt(10); n > 0; n--)
      pieces[random.nextInt(pieces.length)],
  ].join();
}

void main() {
  // Mutation: leave the inherited context out of `_freshFoldCopy` (red).
  group('a group a budget cuts keeps its end', () {
    for (final (String source, List<int> budgets) in <(String, List<int>)>[
      ('<h2>\n\nFirst\n\n> <p>a</p><p>b</p><p>c</p>\n\n</h2>', <int>[2, 3]),
      ('<h2>\n\nFirst\n\n- <p>a</p><p>b</p><p>c</p>\n\n</h2>', <int>[2, 3]),
      (
        '<h2>Title\n\n| a | b |\n|---|---|\n| c <p>d</p><p>e</p> | f |\n\n</h2>',
        <int>[2, 3, 4],
      ),
      (
        'Before\n\n<h2>Title\n\n> ${'<p>x</p>' * 1001}\n\n</h2>\n\nAfter\n',
        <int>[MarkdownBudgets.defaultMaxHtmlBlocks],
      ),
    ]) {
      for (final int budget in budgets) {
        final String shown = source.length > 60
            ? '${source.substring(0, 60)}...'
            : source;
        test('${shown.replaceAll('\n', r'\n')} at $budget blocks', () {
          final MarkdownDocument document = _parse(
            source,
            maxHtmlBlocks: budget,
          );
          expect(_leads(document), 1);
          expect(_unended(document), isEmpty);
        });
      }
    }
  });

  // Mutations: in `_endingHeadingGroup`, let the outer heading's level replace
  // the one the block's text has, or the one it ends (red: the two whose
  // outer heading is an `<h3>`), or keep the inner one it ends (red: the
  // others).
  group('a block that ends two groups', () {
    for (final (String source, int text, int ended) in <(String, int, int)>[
      ('<h3><b><h2>\n\nFirst\n\nSecond\n\n</h2></b></h3>', 2, 2),
      ('<h3><b><h2>T<p>First</p></h2></b></h3>', 2, 2),
      ('<h2>x<b><h3><p>First</p></h3></b></h2>', 3, 2),
      ('<h1>x<b><h2><p>First</p></h2></b></h1>', 2, 1),
    ]) {
      test(source.replaceAll('\n', r'\n'), () {
        final MarkdownDocument document = _parse(source);
        expect(_leads(document), 2);
        expect(_unended(document), isEmpty);
        final HtmlInheritedContext last = htmlInheritedContextOf(
          _blocksOf(document).last,
        )!;
        expect(last.headingLevel, text, reason: 'the level of its text');
        expect(last.endsHeadingLevel, ended, reason: 'the level of its rule');
      });
    }
  });

  // Mutations: leave the enclosing level out of `_leadingHeadingGroup` (red:
  // the first), or the mark out of the copy `_markNestedHeadings` makes of a
  // heading (red: the second).
  for (final (String source, List<(int, int?)> leads)
      in <(String, List<(int, int?)>)>[
        (
          '<h1>x<b><h2>y<p>z</p></h2></b></h1>',
          <(int, int?)>[(1, null), (2, 1)],
        ),
        (
          '<h1>x<b><h2>y<div><h3>c<p>d</p></h3></div></h2></b></h1>',
          <(int, int?)>[(1, null), (2, 1), (3, 1)],
        ),
      ]) {
    test('each heading of $source leads its group and has the level round '
        'it', () {
      expect(<(int, int?)>[
        for (final MarkdownBlockNode block in _blocksOf(_parse(source)))
          if (htmlInheritedContextOf(block) case final HtmlInheritedContext c
              when c.leadsHeadingGroup)
            ((block as HeadingNode).level, c.headingLevel),
      ], leads);
    });
  }

  // Mutations: in `_appendHeadingGroup`, end the group on its last block
  // whatever it draws (red: all), or let the heading lead a group in which no
  // later block draws (red: the last three).
  group('a group ends on its last block that draws', () {
    for (final (String source, String? last) in <(String, String?)>[
      ('<h2>\n\nFirst\n\n<p></p>\n\n</h2>', 'First'),
      ('<h2>Title<p>First</p><div><p></p></div></h2>', 'First'),
      ('<h2>Title\n\n<a id="x"></a>\n\n</h2>', null),
      ('<h2>\n\n<p></p>\n\n</h2>', null),
      ('# Title <div></div>', null),
    ]) {
      test(source.replaceAll('\n', r'\n'), () {
        final MarkdownDocument document = _parse(source);
        expect(_leads(document), last == null ? 0 : 1);
        expect(
          _blocksOf(document)
              .where(
                (MarkdownBlockNode block) =>
                    htmlInheritedContextOf(block)?.endsHeadingLevel != null,
              )
              .map((MarkdownBlockNode block) => block.toPlainText()),
          <String>[?last],
        );
      });
    }
  });

  // Mutation: leave the inherited context out of `_freshFoldCopy`, end a group
  // on its last block whatever that draws, or let the
  // level of an outer heading replace the one a block ends (red).
  test('every heading that leads a group has a later block that draws and ends '
      'it', () {
    final math.Random random = math.Random(7);
    int leads = 0;
    final List<String> failures = <String>[];
    for (int i = 0; i < 20000; i++) {
      final String source = _randomDocument(random);
      final int blocks = random.nextBool() ? 1 + random.nextInt(8) : 1000;
      final int inlines = random.nextBool() ? 1 + random.nextInt(12) : 1000;
      final MarkdownDocument document = _parse(
        source,
        maxHtmlBlocks: blocks,
        maxHtmlInlines: inlines,
      );
      leads += _leads(document);
      if (_unended(document).isNotEmpty || _endsOnNothing(document)) {
        failures.add('${source.replaceAll('\n', r'\n')} ($blocks, $inlines)');
      }
    }
    expect(leads, greaterThan(3000));
    failures.sort((String a, String b) => a.length - b.length);
    expect(
      failures,
      isEmpty,
      reason: '${failures.length} documents\n${failures.take(12).join('\n')}',
    );
  }, timeout: const Timeout(Duration(minutes: 2)));
}
