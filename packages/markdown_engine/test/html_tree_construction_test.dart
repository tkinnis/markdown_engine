// The per-block HTML view reads HTML5 tree construction: what an HTML block
// resolves to under the GitHub presets for misnested, misplaced and
// raw-text markup, each equal to GitHub's rendering of the same block.
//
// Every input is one HTML block. Each test names the mutation that fails
// it.
import 'package:markdown_engine/markdown_engine.dart';
import 'package:markdown_engine/src/html_block_parser.dart'
    show
        HtmlBuilderFacts,
        HtmlElement,
        HtmlText,
        HtmlTokenProfile,
        HtmlTree,
        buildHtmlTree;
import 'package:test/test.dart';

import 'support/html_block_shape.dart';

const MarkdownEngine _engine = MarkdownEngine();

const Map<String, MarkdownOptions> _presets = <String, MarkdownOptions>{
  'github': MarkdownOptions.github(),
  'githubComment': MarkdownOptions.githubComment(),
};

/// The words of [source]'s drawn text under [options], in order.
List<String> _drawnWords(String source, MarkdownOptions options) => _engine
    .parse(source, options: options)
    .toPlainText(style: MarkdownTextStyle.rendered)
    .split(RegExp(r'\s+'))
    .where((String w) => w.isNotEmpty)
    .toList();

void main() {
  _presets.forEach((String preset, MarkdownOptions options) {
    group(preset, () {
      group('misnested formatting', () {
        // A `div` inside a `b` stays inside it; every word keeps its place
        // and its weight.
        test('a div inside a b inside a div', () {
          const String source =
              '<div>Para <b>x <div>y</div> z</b> end.</div>\n';
          expect(resolvedShapeOf(source, options), <String>[
            'Div[P(Para <b>x</b>), Div[P(<b>y</b>)], P(<b>z</b> end.)]',
          ]);
          expect(_drawnWords(source, options), <String>[
            'Para',
            'x',
            'y',
            'z',
            'end.',
          ]);
        });

        // The paragraph a `div` closes leaves its `b` on the list of active
        // formatting elements, so the `div`'s text and the text after it
        // are bold again, as GitHub renders the paragraph form of this
        // input. Mutation: drop reconstruction (`y` and `z` not bold).
        test('a div closing a paragraph inside a b', () {
          const String source =
              '<div><p>Para <b>x <div>y</div> z</b> end.</p></div>\n';
          expect(resolvedShapeOf(source, options), <String>[
            'Div[P(Para <b>x</b>), Div[P(<b>y</b>)], P(<b>z</b> end.), P()]',
          ]);
          expect(_drawnWords(source, options), <String>[
            'Para',
            'x',
            'y',
            'z',
            'end.',
          ]);
        });

        // Mutation: ignore `</br>` (the two words join one text).
        test('</br> is a line break', () {
          final List<MarkdownBlockNode> blocks = resolvedBlocksOf(
            '<div>a </br> b</div>\n',
            options,
          );
          expect(blocks.map(blockShape), <String>['Div[P(a<br>b)]']);
          final AlignedBlockNode div = blocks.single as AlignedBlockNode;
          final List<MarkdownInlineNode> inlines =
              (div.children.single as ParagraphNode).children;
          expect(inlines.whereType<InlineBreakNode>(), hasLength(1));
        });
      });

      group('tables', () {
        // Mutation: merge post-cell text onto the preceding cell (the
        // first cell reads `astray text`).
        test('text after a cell is fostered before the table', () {
          expect(
            resolvedShapeOf(
              '<table><tr><td>a</td>stray text<td>b</td></tr></table>\n',
              options,
            ),
            <String>['P(stray text)', 'Table[a|b]'],
          );
        });

        // The GitHub tag set unwraps `caption`, and the second pass fosters
        // the text left in the table. Mutation: skip pass 2 (the captions'
        // texts stay in the table, which draws no text of its own).
        test('two captions are fostered before the table', () {
          expect(
            resolvedShapeOf(
              '<table><caption>First</caption><caption>Second</caption>'
              '<tr><td>x</td></tr></table>\n',
              options,
            ),
            <String>['P(FirstSecond)', 'Table[x]'],
          );
        });

        // A caption in a cell closes the cell; `y` after it is fostered in
        // the first pass, the captions' texts in the second.
        // Mutation: skip pass 2.
        test('a caption in a cell', () {
          final List<String> shape = resolvedShapeOf(
            '<table><caption>Cap<tr><td>x<caption>C2</caption>y</td></tr>'
            '</table>\n',
            options,
          );
          expect(shape.last, 'Table[x]');
          expect(
            shape.take(shape.length - 1).join(),
            allOf(matches(RegExp(r'^P\(y.*CapC2\)$')), isNot(contains('x'))),
          );
        });

        test('a table in a cell holds its cell text in order', () {
          final List<String> shape = resolvedShapeOf(
            '<table><tr><td>a<table><tr><td>inner</td></tr></table>b</td>'
            '</tr></table>\n',
            options,
          );
          expect(shape, hasLength(1));
          expect(shape.single, matches(RegExp(r'^Table\[a.*inner.*b\]$')));
        });

        // Mutation: drop "a table start tag in a table closes the table"
        // (the second table nests in the first, which draws no nested
        // table as a block).
        test('a <table> after </tr> gives two tables', () {
          expect(
            resolvedShapeOf(
              '<table><tr><td>x</td></tr><table><tr><td>y</td></tr>'
              '</table>\n',
              options,
            ),
            <String>['Table[x]', 'Table[y]'],
          );
        });

        test('a b around a cell is fostered empty', () {
          expect(
            resolvedShapeOf(
              '<table><tr><b><td>cell</td></b></tr></table>\n',
              options,
            ),
            <String>['Table[cell]'],
          );
        });

        // Mutation: keep `b` open across the cell boundary (`y` bold).
        test('a b in a cell ends at the cell boundary', () {
          expect(
            resolvedShapeOf(
              '<table><tr><td><b>x<td>y</b></td></tr></table>\n',
              options,
            ),
            <String>['Table[<b>x</b>|y]'],
          );
        });
      });

      // Mutation: stop `</li>`, implied by the next `<li>`, at an open
      // `div` (the second item nests inside the first).
      test('the next <li> closes an open div', () {
        expect(
          resolvedShapeOf('<ul>\n<li><div>one\n<li>two\n</ul>\n', options),
          <String>['List[Div[P(one)]; P(two)]'],
        );
      });

      group('the adoption agency and reconstruction', () {
        // Each row is a GitHub capture of one HTML block, written as the
        // text and formatting GitHub draws: which element holds which text,
        // the blocks joined. GitHub's parser never copies an `a`, by the
        // adoption agency or by reconstruction, and copies a `b` where
        // HTML5 does. Mutations: the GitHub builder row with
        // `copiesAnchors: true` (red on the `a` rows: text GitHub leaves
        // outside the link is linked); no copy of `b` either (red on the
        // `b` rows: text GitHub draws bold is not).
        const String u1 = 'https://example.com/u1';
        const String u2 = 'https://example.com/u2';
        const Map<String, ({String source, String drawn})> rows =
            <String, ({String source, String drawn})>{
              'adoption-a-div': (
                source: '<div><a href="$u1">x<div>y</a>z</div></div>\n',
                drawn: '<a href="$u1">x</a>yz',
              ),
              'adoption-a-in-a-div': (
                source:
                    '<a href="$u1">\n'
                    '<div>x <a href="$u2">y</a> z</div>\n',
                drawn: 'x <a href="$u2">y</a> z',
              ),
              'adoption-a-in-a-div-wrapped': (
                source:
                    '<div><a href="$u1"><div>x <a href="$u2">y</a> z</div>'
                    '</div>\n',
                drawn: 'x <a href="$u2">y</a> z',
              ),
              'adoption-b-div': (
                source: '<div><b>x<div>y</b>z</div></div>\n',
                drawn: '<b>x</b><b>y</b>z',
              ),
              'adoption-b-over-a-div': (
                source: '<div><b><a href="$u1">x<div>y</b>z</div></div>\n',
                drawn: '<b><a href="$u1">x</a></b><b>y</b>z',
              ),
              'adoption-a-over-b-div': (
                source: '<div><a href="$u1"><b>x<div>y</a>z</div></div>\n',
                drawn: '<a href="$u1"><b>x</b></a><b>yz</b>',
              ),
              'reconstruct-a-div': (
                source: '<div><a href="$u1">x</div><div>y</div>\n',
                drawn: '<a href="$u1">x</a>y',
              ),
              'reconstruct-b-div': (
                source: '<div><b>x</div><div>y</div>\n',
                drawn: '<b>x</b><b>y</b>',
              ),
            };
        String collectMarkup(List<MarkdownBlockNode> blocks) {
          final StringBuffer sb = StringBuffer();
          void walk(List<MarkdownBlockNode> list) {
            for (final MarkdownBlockNode block in list) {
              if (block is ParagraphNode) {
                sb.write(inlineMarkup(block.children));
              } else if (block is AlignedBlockNode) {
                walk(block.children);
              } else {
                fail('Unexpected block in adoption row: ${block.runtimeType}');
              }
            }
          }

          walk(blocks);
          return sb.toString();
        }

        rows.forEach((String name, ({String source, String drawn}) row) {
          test(name, () {
            expect(
              collectMarkup(resolvedBlocksOf(row.source, options)),
              row.drawn,
            );
          });
        });
      });
    });
  });

  group('raw text with the tag filter off', () {
    // With the GFM tag filter off, `<xmp>` puts the tokenizer in the
    // RAWTEXT state: the next line is its text, markup and references as
    // written. The element is one the filter names, which the resolved
    // pipeline removes with its content, so the view draws none of it.
    // Mutation: RCDATA for `xmp` (the tree's text reads `&`).
    const String source = '<xmp>\n<b>x</b> &amp;\n';
    for (final MapEntry<String, MarkdownOptions> preset in _presets.entries) {
      test('${preset.key}: <xmp> holds the next line as written', () {
        final MarkdownOptions options = preset.value.copyWith(
          gfmTagFilter: false,
        );
        final HtmlTree tree = buildHtmlTree(
          source.trim(),
          profile: HtmlTokenProfile.html5,
          gfmTagFilter: false,
          facts: HtmlBuilderFacts.github,
          budgets: options.budgets,
          surface: options.githubSurface,
        );
        final HtmlElement xmp = tree.root.children.single as HtmlElement;
        expect((xmp.children.single as HtmlText).text, '\n<b>x</b> &amp;');
        expect(resolvedShapeOf(source, options), isEmpty);
        expect(_drawnWords(source, options), isEmpty);
      });
    }
  });
}
