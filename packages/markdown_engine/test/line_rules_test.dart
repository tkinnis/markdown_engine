// The two line corrections (alert bodies, details and figure tag lines),
// definition lines, the footnote lookups, the documented carve-outs, and
// the rendered text's one truth with copy text, each on the input that
// tells it apart.
import 'package:markdown_engine/markdown_engine.dart';
import 'package:markdown_engine/src/ast.dart'
    show LineQueryWork, countLineQueryWork;
import 'package:test/test.dart';

import 'support/line_invariants.dart';

const MarkdownEngine _engine = MarkdownEngine();

List<Type> _types(List<MarkdownBlockNode> p) => <Type>[
  for (final MarkdownBlockNode b in p) b.runtimeType,
];

String _text(List<MarkdownBlockNode> p) => p.last.toPlainText();

void _noInvariantFailures(MarkdownDocument doc) {
  bool failing(String f) => !f.startsWith('~');
  expect(lineInvariantFailures(doc, 'fixture').where(failing), isEmpty);
  expect(renderedTextFailures(doc, 'fixture').where(failing), isEmpty);
}

void main() {
  group('alert bodies', () {
    test(
      'a body carried on in the marker paragraph starts on the next line',
      () {
        final MarkdownDocument doc = _engine.parse('> [!NOTE]\n> body\n');
        expect(_types(doc.blockPathAtLine(1)), <Type>[AlertNode]);
        final List<MarkdownBlockNode> body = doc.blockPathAtLine(2);
        expect(_types(body), <Type>[AlertNode, ParagraphNode]);
        expect(doc.lineOf(body, 0), 2);
        expect(doc.lineOf(body, 1), 2);
        expect(doc.lineOf(doc.blockPathAtLine(1)), 1);
        _noInvariantFailures(doc);
      },
    );

    test('a body after a blank quote line keeps its own lines', () {
      final MarkdownDocument doc = _engine.parse('> [!NOTE]\n>\n> body\n');
      expect(_types(doc.blockPathAtLine(1)), <Type>[AlertNode]);
      expect(_types(doc.blockPathAtLine(2)), <Type>[AlertNode]);
      final List<MarkdownBlockNode> body = doc.blockPathAtLine(3);
      expect(_types(body), <Type>[AlertNode, ParagraphNode]);
      expect(doc.lineOf(body), 3);
      _noInvariantFailures(doc);
    });

    test('a list as the first child keeps its own lines', () {
      final MarkdownDocument doc = _engine.parse('> [!NOTE]\n> - a\n> - b\n');
      expect(_types(doc.blockPathAtLine(1)), <Type>[AlertNode]);
      expect(_types(doc.blockPathAtLine(3)), <Type>[
        AlertNode,
        ListNode,
        ListItemNode,
        ParagraphNode,
      ]);
      _noInvariantFailures(doc);
    });

    test(
      'carve-out: a quote opening with blank lines keeps parse-time lines, so the marker line maps to the body',
      () {
        final MarkdownDocument doc = _engine.parse(
          '>\n> [!NOTE]\n> body *x*\n',
        );
        final List<MarkdownBlockNode> marker = doc.blockPathAtLine(2);
        expect(_types(marker), <Type>[AlertNode, ParagraphNode]);
        expect(doc.lineOf(marker, 0), 2);
        expect(doc.lineOf(marker, 1), 3);
        _noInvariantFailures(doc);
      },
    );
  });

  group('definition lines', () {
    test(
      'each definition spans its own lines, and a term line resolves to the first',
      () {
        final MarkdownDocument doc = _engine.parse('Term\n: a\n: b\n');
        expect(_text(doc.blockPathAtLine(1)), 'a');
        expect(_text(doc.blockPathAtLine(2)), 'a');
        final List<MarkdownBlockNode> b = doc.blockPathAtLine(3);
        expect(_text(b), 'b');
        expect(doc.lineOf(b, 0), 3);
        expect(doc.lineOf(b, 1), 3);
        final List<MarkdownBlockNode> a = doc.blockPathAtLine(2);
        expect(doc.lineOf(a, 0), 2);
        expect(doc.lineOf(a, 1), 2);
        _noInvariantFailures(doc);
      },
    );

    test('definitions in a following paragraph keep their own lines', () {
      final MarkdownDocument doc = _engine.parse('Term\n: a\n: b\n\n: c\n');
      expect(_text(doc.blockPathAtLine(2)), 'a');
      expect(_text(doc.blockPathAtLine(3)), 'b');
      expect(_text(doc.blockPathAtLine(5)), 'c');
      expect(doc.lineOf(doc.blockPathAtLine(5)), 5);
      _noInvariantFailures(doc);
    });

    test('lineOf finds each definition of a long list on its own line', () {
      final StringBuffer src = StringBuffer('Term\n');
      for (int i = 0; i < 50; i++) {
        src.write(': d$i\n');
      }
      final MarkdownDocument doc = _engine.parse(src.toString());
      for (int i = 1; i < 50; i++) {
        final List<MarkdownBlockNode> p = doc.blockPathAtLine(i + 2);
        expect(_text(p), 'd$i');
        expect(doc.lineOf(p), i + 2);
      }
      _noInvariantFailures(doc);
    });

    test('a continuation line on a later definition stays with it', () {
      final MarkdownDocument doc = _engine.parse('Term\n: a\n: b\n  more\n');
      expect(_text(doc.blockPathAtLine(2)), 'a');
      expect(_text(doc.blockPathAtLine(3)), startsWith('b'));
      final List<MarkdownBlockNode> b = doc.blockPathAtLine(4);
      expect(_text(b), startsWith('b'));
      expect(doc.lineOf(b, 0), 3);
      expect(doc.lineOf(b, 1), 4);
      _noInvariantFailures(doc);
    });

    test('a continuation line on an earlier definition stays exact', () {
      final MarkdownDocument doc = _engine.parse('Term\n: a\n  more\n: b\n');
      expect(_text(doc.blockPathAtLine(3)), startsWith('a'));
      expect(_text(doc.blockPathAtLine(4)), 'b');
      _noInvariantFailures(doc);
    });

    test(
      'a definition list past the block budget keeps the definitions it made, each on its own line',
      () {
        final MarkdownDocument doc = _engine.parse(
          'Term\n: a\n: b\n: c\n: d\n',
          options: const MarkdownOptions(
            budgets: MarkdownBudgets(maxBlocks: 3),
          ),
        );
        final DefinitionListNode list = doc.blocks.single as DefinitionListNode;
        final List<List<MarkdownBlockNode>> made =
            list.groups.single.definitions;
        expect(made.length, lessThan(4));
        for (int i = 0; i < made.length; i++) {
          expect(made[i].single.span.startLine, i + 2);
          expect(doc.lineOf(<MarkdownBlockNode>[list, made[i].single]), i + 2);
        }
        expect(_text(doc.blockPathAtLine(1)), 'a');
        _noInvariantFailures(doc);
      },
    );

    test(
      'a group whose last definition ends in indented code keeps the blank line after it',
      () {
        final MarkdownDocument doc = _engine.parse(
          'Term\n:   a\n\n        code\n\nOther\n:   b\n',
        );
        expect(_types(doc.blockPathAtLine(5)), <Type>[
          DefinitionListNode,
          CodeBlockNode,
        ]);
        expect(_text(doc.blockPathAtLine(6)), 'b');
        _noInvariantFailures(doc);
      },
    );
  });

  group('details and figure tag lines', () {
    test('open, summary and close lines resolve to the details block', () {
      final MarkdownDocument doc = _engine.parse(
        '<details>\n<summary>\nmulti\nline\n</summary>\n\nbody\n\n</details>\n',
      );
      for (final int line in <int>[1, 2, 3, 4, 5, 6, 8, 9]) {
        expect(_types(doc.blockPathAtLine(line)), <Type>[
          DetailsBlockNode,
        ], reason: 'line $line');
      }
      expect(_types(doc.blockPathAtLine(7)), <Type>[
        DetailsBlockNode,
        ParagraphNode,
      ]);
      _noInvariantFailures(doc);
    });

    test('a summary on the open line resolves to the details block', () {
      final MarkdownDocument doc = _engine.parse(
        '<details><summary>S</summary>\n\nbody\n</details>\n',
      );
      expect(_types(doc.blockPathAtLine(1)), <Type>[DetailsBlockNode]);
      expect(_types(doc.blockPathAtLine(3)), <Type>[
        DetailsBlockNode,
        ParagraphNode,
      ]);
      expect(_types(doc.blockPathAtLine(4)), <Type>[DetailsBlockNode]);
      _noInvariantFailures(doc);
    });

    test('a caption before or after the body resolves to the figure', () {
      final MarkdownDocument before = _engine.parse(
        '<figure>\n<figcaption>Cap</figcaption>\n\n![a](b)\n\n</figure>\n',
      );
      expect(_types(before.blockPathAtLine(2)), <Type>[FigureBlockNode]);
      expect(_types(before.blockPathAtLine(4)), <Type>[
        FigureBlockNode,
        ParagraphNode,
      ]);
      final MarkdownDocument after = _engine.parse(
        '<figure>\n\n![a](b)\n\n<figcaption>Cap</figcaption>\n</figure>\n',
      );
      expect(_types(after.blockPathAtLine(5)), <Type>[FigureBlockNode]);
      expect(_types(after.blockPathAtLine(6)), <Type>[FigureBlockNode]);
      _noInvariantFailures(before);
      _noInvariantFailures(after);
    });
  });

  group('footnote definitions', () {
    test(
      'a line in a definition nested in another resolves to the inner one',
      () {
        // Stored order is outer then inner, so the first containing
        // definition in stored order is the outer one.
        final MarkdownDocument doc = _engine.parse(
          'a[^a] b[^b]\n\n[^a]: outer\n\n    [^b]: inner\n\n    tail\n',
        );
        final FootnoteSectionNode section =
            doc.blocks.last as FootnoteSectionNode;
        expect(
          section.definitions.map((FootnoteDefinitionNode d) => d.label),
          <String>['a', 'b'],
        );
        final List<MarkdownBlockNode> inner = doc.blockPathAtLine(5);
        expect((inner[1] as FootnoteDefinitionNode).label, 'b');
        expect(_text(inner), 'inner');
        final List<MarkdownBlockNode> tail = doc.blockPathAtLine(7);
        expect((tail[1] as FootnoteDefinitionNode).label, 'a');
        expect(_text(tail), 'tail');
        _noInvariantFailures(doc);
      },
    );

    test(
      'footnote lookups are linear passes, so the first call costs the same as any',
      () {
        final StringBuffer src = StringBuffer();
        for (int i = 0; i < 200; i++) {
          src.write(
            'Para $i cites[^n${(i * 37) % 200}].\n\n[^n$i]: Note $i.\n\n',
          );
        }
        final MarkdownDocument doc = _engine.parse(src.toString());
        final List<MarkdownBlockNode> first = doc.blockPathAtLine(399);
        final List<MarkdownBlockNode> again = doc.blockPathAtLine(399);
        expect(
          first.map((MarkdownBlockNode b) => b.blockId),
          again.map((MarkdownBlockNode b) => b.blockId),
        );
        expect((first[1] as FootnoteDefinitionNode).label, 'n99');
        _noInvariantFailures(doc);
      },
    );
  });

  group('footnote definitions on one line', () {
    test('the innermost of two definitions starting on one line holds it', () {
      // Both span lines 3 and 4; the inner one starts later on the line.
      final MarkdownDocument doc = _engine.parse(
        'x[^a] y[^b]\n\n[^a]: [^b]: inner\n    more\n',
      );
      final FootnoteSectionNode section =
          doc.blocks.last as FootnoteSectionNode;
      expect(
        section.definitions.map((FootnoteDefinitionNode d) => d.span.startLine),
        <int>[3, 3],
      );
      expect((doc.blockPathAtLine(3)[1] as FootnoteDefinitionNode).label, 'b');
      expect((doc.blockPathAtLine(4)[1] as FootnoteDefinitionNode).label, 'b');
      _noInvariantFailures(doc);
    });

    test(
      'of two definitions starting on one line, the one ending first is innermost',
      () {
        final MarkdownDocument doc = _engine.parse(
          'x[^a] y[^b]\n\n[^a]: > [^b]: inner\n\n    tail\n',
        );
        final FootnoteSectionNode section =
            doc.blocks.last as FootnoteSectionNode;
        final Map<String, (int, int)> lines = <String, (int, int)>{
          for (final FootnoteDefinitionNode d in section.definitions)
            d.label: (d.span.startLine, d.span.endLine),
        };
        expect(lines['a']!.$1, lines['b']!.$1);
        expect(lines['b']!.$2, lessThan(lines['a']!.$2));
        expect(
          (doc.blockPathAtLine(3)[1] as FootnoteDefinitionNode).label,
          'b',
        );
        expect(
          (doc.blockPathAtLine(5)[1] as FootnoteDefinitionNode).label,
          'a',
        );
        _noInvariantFailures(doc);
      },
    );

    test(
      'a gap before two definitions starting on one line resolves to the inner one, as that line does',
      () {
        final MarkdownDocument doc = _engine.parse(
          'x[^a] y[^b]\n\n- p\n\n  [^a]: > [^b]: inner\n\n      tail\n',
        );
        final List<MarkdownBlockNode> gap = doc.blockPathAtLine(4);
        expect(gap.first, isA<FootnoteSectionNode>());
        expect((gap[1] as FootnoteDefinitionNode).label, 'b');
        expect(
          (doc.blockPathAtLine(5)[1] as FootnoteDefinitionNode).label,
          'b',
        );
        _noInvariantFailures(doc);
      },
    );

    test(
      'a gap line before a container whose first line holds a footnote definition resolves to that definition',
      () {
        final MarkdownDocument doc = _engine.parse(
          '[^c]: zero\n\n- [^a]: note\n\n  [^b]: two\n\nx[^a] y[^b] z[^c]\n',
        );
        expect(
          (doc.blockPathAtLine(2)[1] as FootnoteDefinitionNode).label,
          'a',
        );
        _noInvariantFailures(doc);
      },
    );

    test(
      'a gap in a container that holds only a footnote definition resolves to it',
      () {
        final MarkdownDocument doc = _engine.parse(
          'x[^a]\n\n>\n> [^a]: note\n',
        );
        final List<MarkdownBlockNode> gap = doc.blockPathAtLine(3);
        expect(_types(gap), <Type>[
          FootnoteSectionNode,
          FootnoteDefinitionNode,
          ParagraphNode,
        ]);
        _noInvariantFailures(doc);
      },
    );
  });

  group('gaps before a block whose first line holds a footnote definition', () {
    String label(MarkdownDocument d, int line) {
      final List<MarkdownBlockNode> p = d.blockPathAtLine(line);
      return p.length > 1 && p[1] is FootnoteDefinitionNode
          ? (p[1] as FootnoteDefinitionNode).label
          : p.map((MarkdownBlockNode b) => b.runtimeType).join('>');
    }

    test('a leading gap in a container', () {
      final MarkdownDocument doc = _engine.parse('x[^x]\n\n>\n> - [^x]: n\n');
      expect(label(doc, 3), 'x');
      _noInvariantFailures(doc);
    });

    test('a gap between a container\'s children', () {
      final MarkdownDocument doc = _engine.parse('x[^x]\n\n- a\n\n- [^x]: n\n');
      expect(label(doc, 4), 'x');
      _noInvariantFailures(doc);
    });

    test(
      'nested definitions on one line with unequal ends: the gap answers the inner one',
      () {
        for (final String src in <String>[
          'x[^a] y[^b] z[^c]\n\n- p\n\n  [^a]: > [^b]: inner\n      >\n      > [^c]: c\n\n- q\n',
          'x[^a] y[^b] z[^c]\n\n[^a]: > [^b]: inner\n    >\n    > [^c]: c\n\nend\n',
          'x[^a] y[^b] z[^c]\n\n> [^a]: > [^b]: inner\n>     >\n>     > [^c]: c\n\nend\n',
          'x[^a] y[^b] z[^c]\n\n[^a]: > [^b]: inner\n    >\n    > [^c]: c\n',
        ]) {
          _noInvariantFailures(_engine.parse(src));
        }
      },
    );

    test(
      'nested definitions on one line with equal ends: the gap answers the inner one',
      () {
        final MarkdownDocument doc = _engine.parse(
          'x[^a] y[^b]\n\n- p\n\n  [^a]: > [^b]: inner\n\nend\n',
        );
        expect(label(doc, 4), 'b');
        expect(label(doc, 5), 'b');
      },
    );

    test(
      'a definition moved out before an alert is detected: the alert holds blocks',
      () {
        final MarkdownDocument doc = _engine.parse(
          'x[^a]\n\n> [^a]: x\n>\n> [!NOTE]\n> body\n',
        );
        expect(doc.blocks.first.runtimeType, ParagraphNode);
        expect(label(doc, 2), 'a');
        expect(label(doc, 3), 'a');
        _noInvariantFailures(doc);
      },
    );

    test('a one-line gap before a leaf block scans the footnotes once', () {
      final StringBuffer b = StringBuffer();
      for (int i = 0; i < 50; i++) {
        b.write('para $i[^n$i]\n\n[^n$i]: note $i\n\n');
      }
      final MarkdownDocument doc = _engine.parse(b.toString());
      final (_, LineQueryWork w) = countLineQueryWork(
        () => doc.blockPathAtLine(4),
      );
      expect(w.footnoteScans, 1);
    });

    test('the line between two definition groups scans the footnotes once', () {
      final StringBuffer b = StringBuffer();
      for (int i = 0; i < 20; i++) {
        b.write(
          'para $i[^n$i]\n\n[^n$i]: note $i\n\nTerm $i\n: a\n\nTerm2 $i\n: b\n\n: c\n\n',
        );
      }
      final MarkdownDocument doc = _engine.parse(b.toString());
      // Line 7 is the blank line between the first list's two groups.
      expect(doc.blockPathAtLine(7).first, isA<DefinitionListNode>());
      expect(doc.blockPathAtLine(7).last.toPlainText(), 'b');
      final (_, LineQueryWork w) = countLineQueryWork(
        () => doc.blockPathAtLine(7),
      );
      expect(w.footnoteScans, 1);
    });

    test(
      'a gap before a definition\'s later block that holds a footnote definition on its first line',
      () {
        SourceSpan lines(int start, int end) => SourceSpan(
          startOffset: start * 10,
          endOffset: end * 10 + 9,
          startLine: start,
          endLine: end,
        );
        final DefinitionListNode list = DefinitionListNode(
          blockId: 'dl',
          span: lines(1, 5),
          groups: <DefinitionGroup>[
            DefinitionGroup(
              span: lines(1, 5),
              term: const <MarkdownInlineNode>[TextNode('t')],
              definitions: <List<MarkdownBlockNode>>[
                <MarkdownBlockNode>[
                  ParagraphNode(
                    blockId: 'a',
                    span: lines(1, 2),
                    children: const <MarkdownInlineNode>[TextNode('a')],
                  ),
                  BlockQuoteNode(
                    blockId: 'q',
                    span: lines(4, 5),
                    children: <MarkdownBlockNode>[
                      ParagraphNode(
                        blockId: 'qp',
                        span: lines(5, 5),
                        children: const <MarkdownInlineNode>[TextNode('q')],
                      ),
                    ],
                  ),
                ],
              ],
            ),
          ],
        );
        final FootnoteSectionNode section = FootnoteSectionNode(
          blockId: 'fs',
          span: lines(4, 4),
          definitions: <FootnoteDefinitionNode>[
            FootnoteDefinitionNode(
              blockId: 'fx',
              label: 'x',
              span: lines(4, 4),
              children: <MarkdownBlockNode>[
                ParagraphNode(
                  blockId: 'px',
                  span: lines(4, 4),
                  children: const <MarkdownInlineNode>[TextNode('x')],
                ),
              ],
            ),
          ],
        );
        final MarkdownDocument doc = MarkdownDocument(
          source: 't\n: a\n\n    > [^x]: x\n    > q\n',
          blocks: <MarkdownBlockNode>[list, section],
        );
        expect(
          doc.blockPathAtLine(3).map((MarkdownBlockNode b) => b.blockId),
          <String>['fs', 'fx', 'px'],
        );
        expect(doc.blockPathAtLine(5).last.blockId, 'qp');
      },
    );
  });

  group('hand-built documents', () {
    SourceSpan lines(int start, int end) => SourceSpan(
      startOffset: start * 10,
      endOffset: end * 10 + 9,
      startLine: start,
      endLine: end,
    );

    test('a definition with no blocks is skipped by the line queries', () {
      final DefinitionListNode list = DefinitionListNode(
        blockId: 'dl',
        span: lines(1, 3),
        groups: <DefinitionGroup>[
          DefinitionGroup(
            span: lines(1, 3),
            term: const <MarkdownInlineNode>[TextNode('t')],
            definitions: <List<MarkdownBlockNode>>[
              <MarkdownBlockNode>[
                ParagraphNode(
                  blockId: 'a',
                  span: lines(1, 2),
                  children: const <MarkdownInlineNode>[TextNode('a')],
                ),
              ],
              const <MarkdownBlockNode>[],
              <MarkdownBlockNode>[
                ParagraphNode(
                  blockId: 'b',
                  span: lines(3, 3),
                  children: const <MarkdownInlineNode>[TextNode('b')],
                ),
              ],
              const <MarkdownBlockNode>[],
            ],
          ),
        ],
      );
      final MarkdownDocument doc = MarkdownDocument(
        source: 't\n: a\n: b\n',
        blocks: <MarkdownBlockNode>[list],
      );
      expect(doc.blockPathAtLine(2).last.blockId, 'a');
      expect(doc.blockPathAtLine(3).last.blockId, 'b');
      expect(doc.lineOf(doc.blockPathAtLine(3)), 3);
      expect(doc.renderedTextOf(list).text, 't\na\nb');
    });

    test(
      'trailing definitions with no blocks fall back to the last one with blocks',
      () {
        final DefinitionListNode list = DefinitionListNode(
          blockId: 'dl',
          span: lines(1, 3),
          groups: <DefinitionGroup>[
            DefinitionGroup(
              span: lines(1, 3),
              term: const <MarkdownInlineNode>[TextNode('t')],
              definitions: <List<MarkdownBlockNode>>[
                <MarkdownBlockNode>[
                  ParagraphNode(
                    blockId: 'a',
                    span: lines(1, 2),
                    children: const <MarkdownInlineNode>[TextNode('a')],
                  ),
                ],
                const <MarkdownBlockNode>[],
                const <MarkdownBlockNode>[],
              ],
            ),
          ],
        );
        final MarkdownDocument doc = MarkdownDocument(
          source: 't\n: a\n\n',
          blocks: <MarkdownBlockNode>[list],
        );
        expect(doc.blockPathAtLine(3).last.blockId, 'a');
      },
    );

    test(
      'a footnote definition in the gap between a definition\'s blocks takes the gap',
      () {
        final DefinitionListNode list = DefinitionListNode(
          blockId: 'dl',
          span: lines(1, 6),
          groups: <DefinitionGroup>[
            DefinitionGroup(
              span: lines(1, 6),
              term: const <MarkdownInlineNode>[TextNode('t')],
              definitions: <List<MarkdownBlockNode>>[
                <MarkdownBlockNode>[
                  ParagraphNode(
                    blockId: 'a',
                    span: lines(1, 2),
                    children: const <MarkdownInlineNode>[TextNode('a')],
                  ),
                  ParagraphNode(
                    blockId: 'c',
                    span: lines(6, 6),
                    children: const <MarkdownInlineNode>[TextNode('c')],
                  ),
                ],
              ],
            ),
          ],
        );
        final FootnoteSectionNode section = FootnoteSectionNode(
          blockId: 'fs',
          span: lines(4, 4),
          definitions: <FootnoteDefinitionNode>[
            FootnoteDefinitionNode(
              blockId: 'fx',
              label: 'x',
              span: lines(4, 4),
              children: <MarkdownBlockNode>[
                ParagraphNode(
                  blockId: 'px',
                  span: lines(4, 4),
                  children: const <MarkdownInlineNode>[TextNode('x')],
                ),
              ],
            ),
          ],
        );
        final MarkdownDocument doc = MarkdownDocument(
          source: 't\n: a\n\n[^x]: x\n\n    c\n',
          blocks: <MarkdownBlockNode>[list, section],
        );
        expect(
          doc.blockPathAtLine(3).map((MarkdownBlockNode b) => b.blockId),
          <String>['fs', 'fx', 'px'],
        );
        expect(doc.blockPathAtLine(5).last.blockId, 'c');
      },
    );

    test('an empty footnote section alone is the whole answer', () {
      const MarkdownDocument doc = MarkdownDocument(
        source: '\n',
        blocks: <MarkdownBlockNode>[FootnoteSectionNode(blockId: 'fs')],
      );
      expect(doc.blockPathAtLine(1).single.blockId, 'fs');
    });

    test(
      'a document holding only a footnote section resolves into its latest definition',
      () {
        final FootnoteSectionNode section = FootnoteSectionNode(
          blockId: 'fs',
          span: lines(1, 2),
          definitions: <FootnoteDefinitionNode>[
            FootnoteDefinitionNode(
              blockId: 'fa',
              label: 'a',
              span: lines(1, 1),
              children: <MarkdownBlockNode>[
                ParagraphNode(
                  blockId: 'pa',
                  span: lines(1, 1),
                  children: const <MarkdownInlineNode>[TextNode('a')],
                ),
              ],
            ),
          ],
        );
        final MarkdownDocument doc = MarkdownDocument(
          source: '[^a]: a\n\n\n',
          blocks: <MarkdownBlockNode>[section],
        );
        expect(
          doc.blockPathAtLine(1).map((MarkdownBlockNode b) => b.blockId),
          <String>['fs', 'fa', 'pa'],
        );
        expect(
          doc.blockPathAtLine(3).map((MarkdownBlockNode b) => b.blockId),
          <String>['fs', 'fa', 'pa'],
        );
      },
    );

    test('a footnote section without lines still scans its definitions', () {
      final FootnoteSectionNode section = FootnoteSectionNode(
        blockId: 'fs',
        definitions: <FootnoteDefinitionNode>[
          FootnoteDefinitionNode(
            blockId: 'fa',
            label: 'a',
            span: lines(3, 3),
            children: <MarkdownBlockNode>[
              ParagraphNode(
                blockId: 'pa',
                span: lines(3, 3),
                children: const <MarkdownInlineNode>[TextNode('a')],
              ),
            ],
          ),
        ],
      );
      final MarkdownDocument doc = MarkdownDocument(
        source: 'p\n\n[^a]: a\n',
        blocks: <MarkdownBlockNode>[
          ParagraphNode(
            blockId: 'p',
            span: lines(1, 1),
            children: const <MarkdownInlineNode>[TextNode('p')],
          ),
          section,
        ],
      );
      expect(
        doc.blockPathAtLine(3).map((MarkdownBlockNode b) => b.blockId),
        <String>['fs', 'fa', 'pa'],
      );
    });

    test('blocks without lines resolve to the first block', () {
      final MarkdownDocument doc = MarkdownDocument(
        source: 'a\nb\n',
        blocks: const <MarkdownBlockNode>[
          ParagraphNode(
            blockId: 'a',
            children: <MarkdownInlineNode>[TextNode('a')],
          ),
          ParagraphNode(
            blockId: 'b',
            children: <MarkdownInlineNode>[TextNode('b')],
          ),
        ],
      );
      expect(doc.blockPathAtLine(2).single.blockId, 'a');
      expect(doc.lineOf(doc.blockPathAtLine(2)), 1);
    });

    test(
      'an untitled alert and summary or caption text without inline nodes render as copy text does',
      () {
        final AlertNode alert = AlertNode(
          blockId: 'al',
          kind: AlertKind.note,
          title: '',
          span: lines(1, 2),
          children: <MarkdownBlockNode>[
            ParagraphNode(
              blockId: 'ap',
              span: lines(2, 2),
              children: const <MarkdownInlineNode>[TextNode('body')],
            ),
          ],
        );
        final DetailsBlockNode details = DetailsBlockNode(
          blockId: 'de',
          summary: 'Sum',
          span: lines(4, 6),
          children: <MarkdownBlockNode>[
            ParagraphNode(
              blockId: 'dp',
              span: lines(5, 5),
              children: const <MarkdownInlineNode>[TextNode('d')],
            ),
          ],
        );
        final FigureBlockNode figure = FigureBlockNode(
          blockId: 'fi',
          caption: 'Cap',
          span: lines(8, 10),
          children: <MarkdownBlockNode>[
            ParagraphNode(
              blockId: 'fp',
              span: lines(9, 9),
              children: const <MarkdownInlineNode>[TextNode('f')],
            ),
          ],
        );
        final MarkdownDocument doc = MarkdownDocument(
          source: List<String>.filled(11, 'x').join('\n'),
          blocks: <MarkdownBlockNode>[alert, details, figure],
        );
        expect(doc.renderedTextOf(alert).text, 'body');
        expect(doc.renderedTextOf(details).text, 'Sum\nd');
        expect(doc.renderedTextOf(figure).text, 'f\nCap');
        expect(renderedTextFailures(doc, 'hand-built'), isEmpty);
      },
    );
  });

  group('rendered text', () {
    test('renderedTextOf text is copy text for every block', () {
      final MarkdownDocument doc = _engine.parse(
        '- a\n- b\n\n  > [!TIP]\n  > tip *x*\n\nTerm\n: d1\n: d2\n\n| h | i |\n|---|---|\n| c | d |\n',
      );
      _noInvariantFailures(doc);
      final MarkdownRenderedText list = doc.renderedTextOf(doc.blocks.first);
      expect(list.text, 'a\nb\n\nTip\ntip x');
    });

    test(
      'the public constructors compare by value and answer outside their spans',
      () {
        const MarkdownRenderedSpan a = MarkdownRenderedSpan(
          renderedStart: 0,
          renderedEnd: 2,
        );
        const MarkdownRenderedSpan b = MarkdownRenderedSpan(
          renderedStart: 4,
          renderedEnd: 5,
        );
        final MarkdownRenderedText t = MarkdownRenderedText(
          text: 'ab cd',
          spans: const <MarkdownRenderedSpan>[a, b],
        );
        expect(
          t,
          equals(
            MarkdownRenderedText(
              text: 'ab cd',
              spans: const <MarkdownRenderedSpan>[a, b],
            ),
          ),
        );
        expect(
          t.hashCode,
          MarkdownRenderedText(
            text: 'ab cd',
            spans: const <MarkdownRenderedSpan>[a, b],
          ).hashCode,
        );
        expect(
          a.hashCode,
          const MarkdownRenderedSpan(renderedStart: 0, renderedEnd: 2).hashCode,
        );
        expect(a.renderedLength, 2);
        expect(a.toString(), contains('0..2'));
        expect(t.toString(), contains('spans: 2'));
        expect(t.spanAt(2), isNull);
        expect(t.spanAt(-1), isNull);
        expect(t.inlineAt(5), isNull);
        expect(t.spanAt(4), same(b));
        expect(t.inlinesInRange(5, 9), isEmpty);
        expect(MarkdownRenderedText(text: 'xy').inlinesInRange(0, 2), isEmpty);
      },
    );

    test('each call returns a new object and keeps nothing', () {
      final MarkdownDocument doc = _engine.parse('para *x*\n');
      final MarkdownRenderedText a = doc.renderedTextOf(doc.blocks.single);
      final MarkdownRenderedText b = doc.renderedTextOf(doc.blocks.single);
      expect(identical(a, b), isFalse);
      expect(a, equals(b));
    });

    test('a const document answers line and text queries', () {
      const MarkdownDocument doc = MarkdownDocument(
        source: 'p\r\n',
        options: MarkdownOptions(),
        blocks: <MarkdownBlockNode>[
          ParagraphNode(
            blockId: 'p',
            span: SourceSpan(
              startOffset: 0,
              endOffset: 2,
              startLine: 1,
              endLine: 1,
            ),
            children: <MarkdownInlineNode>[TextNode('p')],
          ),
        ],
      );
      expect(doc.blockPathAtLine(1).single.blockId, 'p');
      expect(doc.lineOf(doc.blockPathAtLine(1)), 1);
      expect(doc.renderedTextOf(doc.blocks.single).text, 'p');
      expect(doc.sourceOffsetOf(1), 1);
      expect(doc.sourceOffsetOf(2), 3);
    });
  });
}
