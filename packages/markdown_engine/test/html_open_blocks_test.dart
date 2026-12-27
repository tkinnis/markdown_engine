// Open Markdown blocks (paragraphs, list-item paragraphs, headings and GFM
// pipe-table cells) whose raw HTML holds block elements under `resolveHtml`:
// the HTML5 tree splits a paragraph around the block, groups a heading with
// the blocks inside its element, and gives a table cell block content, and
// the export writes the same tree.
import 'package:markdown_engine/markdown_engine.dart';
import 'package:markdown_engine/src/ast.dart'
    show
        AlignedBlockScope,
        HtmlInheritedContext,
        childBlockListsOf,
        htmlInheritedContextOf,
        isAnonymousParagraph,
        isEmptyParagraphNode,
        leadsHeadingGroup,
        rawAlignedScope,
        rawParagraphInlines,
        rawTableCellBlocks,
        tableHoldsBlocks;
import 'package:test/test.dart';

import '../../../tool/src/github_html_normalizer.dart';
import 'support/repo_root.dart';

const MarkdownEngine _engine = MarkdownEngine();

/// The public node class of [block], every table read as a [TableNode].
String _kindOf(MarkdownBlockNode block) =>
    block is TableNode ? 'TableNode' : block.runtimeType.toString();

const List<({String name, MarkdownOptions options, String mode, String suffix})>
_presets =
    <({String name, MarkdownOptions options, String mode, String suffix})>[
      (
        name: '.github()',
        options: MarkdownOptions.github(),
        mode: 'file',
        suffix: '',
      ),
      (
        name: '.githubComment()',
        options: MarkdownOptions.githubComment(),
        mode: 'gfm',
        suffix: '-comment',
      ),
    ];

String _input(String id) => readRepoFile('corpus/github/inputs/$id.md');

String _expected(String id) => readRepoFile('corpus/github/expected/$id.html');

void _expectCapture(
  String id,
  MarkdownOptions options,
  String mode,
  String suffix,
) {
  final String html = _engine.parse(_input(id), options: options).toHtml();
  expect(
    normalizeGithubHtmlForComparison(html, mode: mode),
    normalizeGithubHtmlForComparison(_expected('$id$suffix'), mode: mode),
  );
}

String _plain(MarkdownBlockNode block) => block.toPlainText();

void main() {
  group('a paragraph split by a raw block element', () {
    for (final ({
          String name,
          MarkdownOptions options,
          String mode,
          String suffix,
        })
        preset
        in _presets) {
      test(
        '<b>x <div>y</div> z</b> splits around the div under ${preset.name}',
        () {
          final List<MarkdownBlockNode> blocks = _engine
              .parse('<b>x <div>y</div> z</b>\n', options: preset.options)
              .blocks;
          expect(blocks.map(_kindOf), <String>[
            'ParagraphNode',
            'AlignedBlockNode',
            'ParagraphNode',
            'ParagraphNode',
          ]);
          final ParagraphNode first = blocks[0] as ParagraphNode;
          expect(isAnonymousParagraph(first), isFalse);
          expect(_plain(first), 'x ');
          final AlignedBlockNode div = blocks[1] as AlignedBlockNode;
          expect(rawAlignedScope(div), AlignedBlockScope.div);
          expect(div.children.map(_plain).join(), 'y');
          final ParagraphNode tail = blocks[2] as ParagraphNode;
          expect(isAnonymousParagraph(tail), isTrue);
          expect(_plain(tail), 'z');
          final ParagraphNode empty = blocks[3] as ParagraphNode;
          expect(isEmptyParagraphNode(empty), isTrue);
          expect(rawParagraphInlines(empty), isEmpty);
          expect(blocks.first.blockId, isNot(blocks[1].blockId));
          expect(
            blocks.map((MarkdownBlockNode b) => b.blockId).toSet(),
            hasLength(4),
          );
        },
      );

      test('the html5-br-p capture matches under ${preset.name}', () {
        _expectCapture(
          'html5-br-p',
          preset.options,
          preset.mode,
          preset.suffix,
        );
      });
    }

    test('a paragraph with no raw block element stays one paragraph', () {
      final List<MarkdownBlockNode> blocks = _engine
          .parse('a <b>x</b> y\n', options: const MarkdownOptions.github())
          .blocks;
      expect(blocks, hasLength(1));
      expect(blocks.single, isA<ParagraphNode>());
    });

    test('a split paragraph keeps its Markdown inline nodes', () {
      final List<MarkdownBlockNode> blocks = _engine
          .parse(
            '**a** <div>b</div> *c*\n',
            options: const MarkdownOptions.github(),
          )
          .blocks;
      expect(blocks.first, isA<ParagraphNode>());
      expect(
        rawParagraphInlines(blocks.first as ParagraphNode).first,
        isA<StrongNode>(),
      );
      final ParagraphNode tail = blocks[2] as ParagraphNode;
      expect(isAnonymousParagraph(tail), isTrue);
      expect(rawParagraphInlines(tail).whereType<EmphasisNode>(), hasLength(1));
    });

    test('a loose task item writes its split paragraph as one run', () {
      expect(
        _engine
            .parse(
              '- [ ] a <div>b</div> c\n\n- [x] d\n',
              options: const MarkdownOptions.github(),
            )
            .toHtml(),
        contains(
          '<li>\n<p><input type="checkbox" disabled="" /> a </p>'
          '<div>b</div> c<p></p>\n</li>',
        ),
      );
    });

    test('without resolveHtml the paragraph stays one paragraph', () {
      final List<MarkdownBlockNode> blocks = _engine
          .parse('Para <b>x <div>y</div> z</b> end.\n')
          .blocks;
      expect(blocks, hasLength(1));
      expect(blocks.single, isA<ParagraphNode>());
    });
  });

  group('captions: a table in a paragraph, a tight item and a heading', () {
    for (final ({
          String name,
          MarkdownOptions options,
          String mode,
          String suffix,
        })
        preset
        in _presets) {
      test('a paragraph splits around the table under ${preset.name}', () {
        final List<MarkdownBlockNode> blocks = _engine
            .parse(
              'Para <table><tr><td>in para</td></tr></table> after.\n',
              options: preset.options,
            )
            .blocks;
        expect(blocks.map(_kindOf), <String>[
          'ParagraphNode',
          'TableNode',
          'ParagraphNode',
          'ParagraphNode',
        ]);
        expect(_plain(blocks[0]), 'Para ');
        expect(isAnonymousParagraph(blocks[2] as ParagraphNode), isTrue);
        expect(_plain(blocks[2]), 'after.');
        expect(isEmptyParagraphNode(blocks[3] as ParagraphNode), isTrue);
      });

      test(
        'a tight item holds its text and the table with no paragraph under ${preset.name}',
        () {
          final ListNode list =
              _engine
                      .parse(
                        '- tight <table><tr><td>in item</td></tr></table>\n- two\n',
                        options: preset.options,
                      )
                      .blocks
                      .single
                  as ListNode;
          final List<MarkdownBlockNode> item = list.items.first.children;
          expect(item.map(_kindOf), <String>['ParagraphNode', 'TableNode']);
          expect(isAnonymousParagraph(item.first as ParagraphNode), isTrue);
          expect(_plain(item.first), 'tight');
          expect(
            _engine
                .parse(
                  '- tight <table><tr><td>in item</td></tr></table>\n- two\n',
                  options: preset.options,
                )
                .toHtml(),
            contains('<li>tight <table>'),
          );
        },
      );

      test(
        'a heading groups the table in its element under ${preset.name}',
        () {
          final List<MarkdownBlockNode> blocks = _engine
              .parse(
                '# Head <table><tr><td>in heading</td></tr></table>\n',
                options: preset.options,
              )
              .blocks;
          expect(blocks, hasLength(2));
          final HeadingNode heading = blocks[0] as HeadingNode;
          expect(heading.level, 1);
          expect(heading.text.trim(), 'Head');
          expect(
            heading.slug,
            preset.options.headingSlugs ? 'head-in-heading' : isNull,
          );
          final TableNode table = blocks[1] as TableNode;
          final HtmlInheritedContext? context = htmlInheritedContextOf(table);
          expect(context?.headingLevel, 1);
          expect(context?.endsHeadingLevel, isNotNull);
        },
      );

      test('the html5-captions capture matches under ${preset.name}', () {
        _expectCapture(
          'html5-captions',
          preset.options,
          preset.mode,
          preset.suffix,
        );
      });
    }

    test('a heading group exports one heading element with the group slug', () {
      final String html = _engine
          .parse(
            '# Head <table><tr><td>in heading</td></tr></table>\n',
            options: const MarkdownOptions.github(),
          )
          .toHtml();
      expect(
        html,
        startsWith(
          '<h1 id="user-content-head-in-heading">Head <table><tbody><tr><td>in heading</td></tr></tbody></table></h1>',
        ),
      );
    });

    test('a caption in a paragraph is written before its table', () {
      final List<MarkdownBlockNode> blocks = _engine
          .parse(
            'Para <table><caption>In para</caption><tr><td>p</td></tr></table> after.\n',
            options: const MarkdownOptions.github(),
          )
          .blocks;
      expect(blocks.map(_kindOf), <String>[
        'ParagraphNode',
        'ParagraphNode',
        'TableNode',
        'ParagraphNode',
        'ParagraphNode',
      ]);
      expect(_plain(blocks[1]), 'In para');
      expect(isAnonymousParagraph(blocks[1] as ParagraphNode), isTrue);
      expect(_plain(blocks[2]), 'p');
    });

    test('a caption in a tight item is written before its table', () {
      final ListNode list =
          _engine
                  .parse(
                    '- item <table><caption>In item</caption><tr><td>i</td></tr></table>\n',
                    options: const MarkdownOptions.github(),
                  )
                  .blocks
                  .single
              as ListNode;
      final List<MarkdownBlockNode> item = list.items.single.children;
      expect(item.map(_kindOf), <String>['ParagraphNode', 'TableNode']);
      expect(_plain(item.first), 'item In item');
      expect(_plain(item.last), 'i');
    });

    // Mutations: leave the lead unmarked in `_foldHeading` (red: the heading
    // written with a pound sign inside a `<div>`), or in the heading branch of `_appendBlockElement` (red:
    // the others). Mark a heading no block follows (red: the empty ones).
    test('a heading that later blocks of its element follow records that it '
        'leads their group', () {
      final Map<String, bool> cases = <String, bool>{
        '# Head <table><tr><td>x</td></tr></table>\n': true,
        '<div>\n\n# Head <div>x</div>\n\n</div>\n': true,
        '<h2>\n\nFirst\n\nSecond\n\n</h2>\n': true,
        '<h2>\n\nFirst': true,
        '<h2>Lead\n\nSecond\n\n</h2>\n': true,
        '<h2><p>First</p></h2>\n': true,
        '<h2></h2>\n': false,
        '<h2>\n\n</h2>\n\nAfter\n': false,
        '<h2>\n\n# Inner\n\nAfter\n': false,
        '# Plain\n\nAfter\n': false,
      };
      cases.forEach((String source, bool leads) {
        MarkdownBlockNode first = _engine
            .parse(source, options: const MarkdownOptions.github())
            .blocks
            .first;
        while (first is! HeadingNode) {
          first = childBlockListsOf(first).first.first;
        }
        expect(leadsHeadingGroup(first), leads, reason: source);
      });
    });

    // Mutation: leave the mark out of `HtmlInheritedContext`'s equality.
    test('a heading that leads a group differs from one that does not', () {
      expect(
        const HtmlInheritedContext(leadsHeadingGroup: true),
        isNot(const HtmlInheritedContext()),
      );
      expect(
        const HtmlInheritedContext(leadsHeadingGroup: true).isEmpty,
        isFalse,
      );
    });

    test('a caption in a heading counts toward the group slug', () {
      final List<MarkdownBlockNode> blocks = _engine
          .parse(
            '# Head <table><caption>In head</caption><tr><td>in heading</td></tr></table>\n',
            options: const MarkdownOptions.github(),
          )
          .blocks;
      expect(blocks.map(_kindOf), <String>['HeadingNode', 'TableNode']);
      final HeadingNode heading = blocks[0] as HeadingNode;
      expect(heading.text, 'Head In head');
      expect(heading.slug, 'head-in-headin-heading');
      expect(htmlInheritedContextOf(blocks[1])?.endsHeadingLevel, isNotNull);
    });
  });

  group('GFM pipe-table cells holding raw block elements', () {
    const String table =
        '| h |\n| --- |\n| a<ul><li>x</li></ul> |\n| b<div>d</div>c |\n';

    for (final ({
          String name,
          MarkdownOptions options,
          String mode,
          String suffix,
        })
        preset
        in _presets) {
      test(
        'cells hold an anonymous paragraph and the block under ${preset.name}',
        () {
          final TableNode node =
              _engine.parse(table, options: preset.options).blocks.single
                  as TableNode;
          expect(tableHoldsBlocks(node), isTrue);
          final List<MarkdownBlockNode> first = rawTableCellBlocks(
            node.rows[0][0],
          );
          expect(first.map(_kindOf), <String>['ParagraphNode', 'ListNode']);
          expect(isAnonymousParagraph(first[0] as ParagraphNode), isTrue);
          expect(_plain(first[0]), 'a');
          final ListNode list = first[1] as ListNode;
          expect(list.items.single.children.map(_plain).join(), 'x');
          expect(node.rows[0][0].blocks, same(first));

          final List<MarkdownBlockNode> second = rawTableCellBlocks(
            node.rows[1][0],
          );
          expect(second.map(_kindOf), <String>[
            'ParagraphNode',
            'AlignedBlockNode',
            'ParagraphNode',
          ]);
          expect(isAnonymousParagraph(second[0] as ParagraphNode), isTrue);
          expect(_plain(second[0]), 'b');
          final AlignedBlockNode div = second[1] as AlignedBlockNode;
          expect(rawAlignedScope(div), AlignedBlockScope.div);
          expect(div.children.map(_plain).join(), 'd');
          expect(isAnonymousParagraph(second[2] as ParagraphNode), isTrue);
          expect(_plain(second[2]), 'c');
          expect(node.headers.single.blocks, isEmpty);
        },
      );

      test('the html5-gfm-cell-block capture matches under ${preset.name}', () {
        _expectCapture(
          'html5-gfm-cell-block',
          preset.options,
          preset.mode,
          preset.suffix,
        );
      });
    }

    test('a cell with no raw HTML keeps the inline path', () {
      final TableNode node =
          _engine
                  .parse(
                    '| h |\n| --- |\n| *a* |\n',
                    options: const MarkdownOptions.github(),
                  )
                  .blocks
                  .single
              as TableNode;
      expect(tableHoldsBlocks(node), isFalse);
      expect(node.rows[0][0].blocks, isEmpty);
    });

    test('without resolveHtml a cell with raw HTML stays inline', () {
      final TableNode node =
          _engine
                  .parse(table, options: const MarkdownOptions.gfm())
                  .blocks
                  .single
              as TableNode;
      expect(tableHoldsBlocks(node), isFalse);
      expect(node.rows[0][0].blocks, isEmpty);
    });
  });

  group('incremental parsing and streaming agree with a fresh parse', () {
    const IncrementalMarkdownParser incremental = IncrementalMarkdownParser(
      engine: _engine,
    );
    const String doc =
        'Lead\n\nPara <b>x <div>y</div> z</b> end.\n\n'
        '- tight <table><tr><td>t</td></tr></table>\n- two\n\n'
        '# Head <table><tr><td>in heading</td></tr></table>\n\n'
        '| h |\n| --- |\n| a<ul><li>x</li></ul> |\n\nTail\n';

    for (final ({
          String name,
          MarkdownOptions options,
          String mode,
          String suffix,
        })
        preset
        in _presets) {
      void expectSame(MarkdownDocument actual, String source) {
        final MarkdownDocument fresh = _engine.parse(
          source,
          options: preset.options,
        );
        expect(actual.toHtml(), fresh.toHtml());
        expect(
          actual.blocks
              .map((MarkdownBlockNode b) => (b.runtimeType, b.span))
              .toList(),
          fresh.blocks
              .map((MarkdownBlockNode b) => (b.runtimeType, b.span))
              .toList(),
        );
        expect(
          actual.blocks.map((MarkdownBlockNode b) => b.blockId).toSet(),
          hasLength(actual.blocks.length),
        );
      }

      test(
        'an edit before, inside and after the split blocks under ${preset.name}',
        () {
          final MarkdownDocument before = _engine.parse(
            doc,
            options: preset.options,
          );
          for (final String next in <String>[
            doc.replaceFirst('Lead', 'Lead more'),
            doc.replaceFirst('Lead\n\n', ''),
            doc.replaceFirst('z</b>', 'zz</b>'),
            doc.replaceFirst('in heading', 'in the heading'),
            doc.replaceFirst('Tail', 'Tail end'),
            doc.replaceFirst('<li>x</li>', '<li>xy</li>'),
          ]) {
            final MarkdownDocument after = incremental
                .parseIncremental(next, previousDocument: before)
                .document;
            expectSame(after, next);
            final MarkdownDocument back = incremental
                .parseIncremental(doc, previousDocument: after)
                .document;
            expectSame(back, doc);
          }
        },
      );

      test(
        'removing and adding the block element in each open block under ${preset.name}',
        () {
          const List<(String, String)> pairs = <(String, String)>[
            ('# Head <div>x</div>\n', '# Head\n'),
            (
              'intro\n\n# Head <div>x</div>\n\nend\n',
              'intro\n\n# Head\n\nend\n',
            ),
            (
              '# H <div>x</div>\n\n# H x\n\np <div>y</div> q\n',
              '# H\n\n# H <div>x</div>\n\np <div>y</div> q\n',
            ),
            ('p <div>x</div> q\n\nend\n', 'p q\n\nend\n'),
            ('p <div>x</div>\n\nend\n', 'p\n\nend\n'),
            ('- a <div>x</div>\n- b\n', '- a\n- b\n'),
            (
              '| h |\n| --- |\n| a<div>x</div> |\n\nend\n',
              '| h |\n| --- |\n| a |\n\nend\n',
            ),
          ];
          for (final (String withElement, String without) in pairs) {
            for (final (String from, String to) in <(String, String)>[
              (withElement, without),
              (without, withElement),
            ]) {
              final MarkdownDocument previous = _engine.parse(
                from,
                options: preset.options,
              );
              expectSame(
                incremental
                    .parseIncremental(to, previousDocument: previous)
                    .document,
                to,
              );
            }
          }
        },
      );

      test(
        'a definition edit re-resolves split blocks outside the window under ${preset.name}',
        () {
          const String base =
              'p1 <div>x</div> a [r]\n\np2 <div>y</div> b\n\n'
              '# H <div>z</div>\n\np3\n';
          for (final String next in <String>[
            '$base\n[r]: /u\n',
            '$base\n*[p3]: Third\n',
          ]) {
            final MarkdownDocument previous = _engine.parse(
              base,
              options: preset.options,
            );
            expectSame(
              incremental
                  .parseIncremental(next, previousDocument: previous)
                  .document,
              next,
            );
            expectSame(
              incremental
                  .parseIncremental(
                    base,
                    previousDocument: _engine.parse(
                      next,
                      options: preset.options,
                    ),
                  )
                  .document,
              base,
            );
          }
        },
      );

      test('a document streamed in chunks under ${preset.name}', () {
        final StreamingMarkdownController controller =
            StreamingMarkdownController(options: preset.options);
        for (int i = 0; i < doc.length; i += 7) {
          controller.append(
            doc.substring(i, i + 7 > doc.length ? doc.length : i + 7),
          );
        }
        expectSame(controller.finish(), doc);
      });
    }
  });
}
