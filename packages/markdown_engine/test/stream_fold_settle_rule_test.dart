import 'package:markdown_engine/markdown_engine.dart';
import 'package:markdown_engine/src/ast.dart' show countChildBlockListVisits;
import 'package:markdown_engine/src/document.dart' show documentMarkdownLayer;
import 'package:markdown_engine/src/html_fold.dart' show countFoldWalkedBlocks;
import 'package:test/test.dart';

const MarkdownEngine _engine = MarkdownEngine();

void _expectBlocksMatch(
  List<MarkdownBlockNode> actual,
  List<MarkdownBlockNode> expected,
  String context,
) {
  expect(actual.length, expected.length, reason: '$context block count');
  for (int i = 0; i < expected.length; i++) {
    final MarkdownBlockNode got = actual[i];
    final MarkdownBlockNode want = expected[i];
    final String at = '$context[$i]';
    expect(got.runtimeType, want.runtimeType, reason: '$at type');
    expect(got.span, want.span, reason: '$at span');
    expect(got.contentHash, want.contentHash, reason: '$at contentHash');
    switch ((got, want)) {
      case (final ParagraphNode g, final ParagraphNode w):
        expect(g.children, w.children, reason: '$at inlines');
      case (final HeadingNode g, final HeadingNode w):
        expect(g.level, w.level, reason: '$at heading level');
        expect(g.text, w.text, reason: '$at heading text');
        expect(g.slug, w.slug, reason: '$at heading slug');
        expect(g.children, w.children, reason: '$at heading inlines');
      case (final HtmlBlockNode g, final HtmlBlockNode w):
        _expectBlocksMatch(
          g.resolvedBlocks,
          w.resolvedBlocks,
          '$at.resolvedBlocks',
        );
      case (final AlignedBlockNode g, final AlignedBlockNode w):
        _expectBlocksMatch(g.children, w.children, '$at.children');
      case (final BlockQuoteNode g, final BlockQuoteNode w):
        _expectBlocksMatch(g.children, w.children, '$at.children');
      case (final AlertNode g, final AlertNode w):
        _expectBlocksMatch(g.children, w.children, '$at.children');
      case (final DetailsBlockNode g, final DetailsBlockNode w):
        expect(g.summaryInlines, w.summaryInlines, reason: '$at summary');
        _expectBlocksMatch(g.children, w.children, '$at.children');
      case (final FigureBlockNode g, final FigureBlockNode w):
        expect(g.captionInlines, w.captionInlines, reason: '$at caption');
        _expectBlocksMatch(g.children, w.children, '$at.children');
      case (final ListNode g, final ListNode w):
        expect(g.items.length, w.items.length, reason: '$at items count');
        for (int j = 0; j < w.items.length; j++) {
          expect(
            g.items[j].span,
            w.items[j].span,
            reason: '$at.items[$j] span',
          );
          expect(
            g.items[j].contentHash,
            w.items[j].contentHash,
            reason: '$at.items[$j] contentHash',
          );
          _expectBlocksMatch(
            g.items[j].children,
            w.items[j].children,
            '$at.items[$j].children',
          );
        }
      case (final FootnoteSectionNode g, final FootnoteSectionNode w):
        _expectFootnoteDefinitionsMatch(
          g.definitions,
          w.definitions,
          '$at.definitions',
        );
      default:
        break;
    }
  }
}

void _expectFootnoteDefinitionsMatch(
  List<FootnoteDefinitionNode> actual,
  List<FootnoteDefinitionNode> expected,
  String context,
) {
  expect(actual.length, expected.length, reason: '$context count');
  for (int i = 0; i < expected.length; i++) {
    final FootnoteDefinitionNode got = actual[i];
    final FootnoteDefinitionNode want = expected[i];
    final String at = '$context[$i]';
    expect(got.label, want.label, reason: '$at label');
    expect(got.index, want.index, reason: '$at index');
    expect(
      got.referenceCount,
      want.referenceCount,
      reason: '$at referenceCount',
    );
    expect(got.span, want.span, reason: '$at span');
    expect(got.contentHash, want.contentHash, reason: '$at contentHash');
    _expectBlocksMatch(got.children, want.children, '$at.children');
  }
}

void _expectMatchesFreshParse(
  MarkdownDocument actual,
  String source,
  MarkdownOptions options,
) {
  final MarkdownDocument expected = _engine.parse(source, options: options);
  _expectBlocksMatch(actual.blocks, expected.blocks, 'blocks');
  expect(
    actual.outline.length,
    expected.outline.length,
    reason: 'outline length',
  );
  for (int i = 0; i < expected.outline.length; i++) {
    final MarkdownOutlineItem got = actual.outline[i];
    final MarkdownOutlineItem want = expected.outline[i];
    expect(got.level, want.level, reason: 'outline[$i] level');
    expect(got.text, want.text, reason: 'outline[$i] text');
    expect(got.slug, want.slug, reason: 'outline[$i] slug');
    expect(got.line, want.line, reason: 'outline[$i] line');
    expect(got.span, want.span, reason: 'outline[$i] span');
  }
  _expectFootnoteDefinitionsMatch(
    actual.footnotes,
    expected.footnotes,
    'footnotes',
  );
  expect(actual.toHtml(), expected.toHtml(), reason: 'toHtml()');
}

({MarkdownDocument finished, List<int> prefixCounts}) _streamSingleChars(
  String source,
  MarkdownOptions options,
) {
  final StreamingMarkdownController controller = StreamingMarkdownController(
    options: options,
  );
  addTearDown(controller.dispose);
  final List<int> prefixCounts = <int>[];
  List<MarkdownBlockNode> settled = const <MarkdownBlockNode>[];
  int previousCount = 0;

  for (int i = 0; i < source.length; i++) {
    controller.append(source[i]);
    final MarkdownDocument current = controller.document;
    final int count = controller.settledPrefixBlockCount;
    expect(
      count,
      greaterThanOrEqualTo(previousCount),
      reason: 'settledPrefixBlockCount fell at offset $i',
    );
    expect(
      count,
      lessThanOrEqualTo(current.blocks.length),
      reason: 'settledPrefixBlockCount exceeded blocks.length at offset $i',
    );
    for (int k = 0; k < settled.length; k++) {
      expect(
        identical(current.blocks[k], settled[k]),
        isTrue,
        reason: 'settled document block $k changed identity at offset $i',
      );
      expect(
        identical(controller.settledBlocks[k], settled[k]),
        isTrue,
        reason: 'settledBlocks[$k] changed identity at offset $i',
      );
    }
    if (count > settled.length) {
      settled = current.blocks.sublist(0, count);
    }
    previousCount = count;
    prefixCounts.add(count);
  }

  final MarkdownDocument finished = controller.finish();
  expect(identical(controller.document, finished), isTrue);
  expect(controller.settledPrefixBlockCount, finished.blocks.length);
  expect(
    controller.settledPrefixBlockCount,
    greaterThanOrEqualTo(previousCount),
  );
  for (int k = 0; k < settled.length; k++) {
    expect(
      identical(finished.blocks[k], settled[k]),
      isTrue,
      reason: 'settled block $k changed identity at finish()',
    );
  }

  _expectMatchesFreshParse(finished, source, options);
  return (finished: finished, prefixCounts: prefixCounts);
}

void main() {
  group('streamed fold-layer block settle rule', () {
    test(
      'an open HTML heading waits to settle until its whole-element slug and '
      'id binding are final',
      () {
        const MarkdownOptions github = MarkdownOptions.github();
        final ({MarkdownDocument finished, List<int> prefixCounts}) emptyLead =
            _streamSingleChars('<h1>\n\n>\n\n<p>x\n\n', github);
        expect(emptyLead.prefixCounts, everyElement(0));
        expect(emptyLead.finished.outline.single.slug, 'x');
        expect(
          emptyLead.finished.toHtml(),
          startsWith('<h1 id="user-content-x">'),
        );

        final ({MarkdownDocument finished, List<int> prefixCounts})
        leadingDigit = _streamSingleChars('<h1>5\n\ne\n\n1', github);
        expect(leadingDigit.prefixCounts, everyElement(0));
        expect(leadingDigit.finished.outline.single.slug, '5e1');
        expect(
          leadingDigit.finished.toHtml(),
          startsWith('<h1 id="user-content-5e1">5'),
        );

        final ({MarkdownDocument finished, List<int> prefixCounts})
        driftingSlug = _streamSingleChars(
          '<h1>0 \n\n>\n\n\n\n>\n\n<p>w\n',
          github,
        );
        expect(driftingSlug.prefixCounts, everyElement(0));
        expect(driftingSlug.finished.outline.single.slug, '0-w');
        expect(
          driftingSlug.finished.toHtml(),
          startsWith('<h1 id="user-content-0-w">0'),
        );

        final ({MarkdownDocument finished, List<int> prefixCounts}) engineSlug =
            _streamSingleChars(
              '<h1>\n\nc\n\n<p\n',
              const MarkdownOptions(resolveHtml: true),
            );
        expect(engineSlug.prefixCounts, everyElement(0));
        expect(engineSlug.finished.outline.single.slug, 'c');
        expect(
          engineSlug.finished.toHtml(),
          startsWith('<h1 id="user-content-c">'),
        );
      },
    );

    test(
      'an open HTML heading with no leading text waits while trailing blocks '
      'extend its span',
      () {
        final ({MarkdownDocument finished, List<int> prefixCounts}) github =
            _streamSingleChars(
              '<h3>\n\n>\n\n\n<hr>\n\n',
              const MarkdownOptions.github(),
            );
        expect(github.prefixCounts, everyElement(0));
        expect(
          github.finished.blocks.first.span,
          const SourceSpan(
            startOffset: 0,
            endOffset: 15,
            startLine: 1,
            endLine: 6,
          ),
        );

        final ({MarkdownDocument finished, List<int> prefixCounts}) comment =
            _streamSingleChars(
              '<h3 id=q>\n\n>\n\n\n</r>\n\n>\n',
              const MarkdownOptions.githubComment(),
            );
        expect(comment.prefixCounts, everyElement(0));
        expect(
          comment.finished.blocks.first.span,
          const SourceSpan(
            startOffset: 0,
            endOffset: 21,
            startLine: 1,
            endLine: 7,
          ),
        );
      },
    );

    test('a closed HTML heading settled before a later tree replay keeps its '
        'exported heading id', () {
      const MarkdownOptions github = MarkdownOptions.github();
      final ({MarkdownDocument finished, List<int> prefixCounts}) beforeDiv =
          _streamSingleChars('<h2>t</h2>\n<div>\n\n<option>\n\n\n', github);
      expect(beforeDiv.prefixCounts, everyElement(0));
      expect(
        beforeDiv.finished.toHtml(),
        startsWith('<h2 id="user-content-t">t</h2>'),
      );

      final ({MarkdownDocument finished, List<int> prefixCounts})
      emptyBeforeDiv = _streamSingleChars(
        '<h2></h2>\n<div>\n\n<option>\n\n\n',
        const MarkdownOptions(resolveHtml: true),
      );
      expect(
        emptyBeforeDiv.finished.toHtml(),
        startsWith('<h2 id="user-content-section"></h2>'),
      );

      const String settledUnderBold =
          '<b>\n\n<h2>t</h2>\n\na\n\nb\n\n<option>\n';
      final int optionStart = settledUnderBold.indexOf('<option>');
      final ({MarkdownDocument finished, List<int> prefixCounts}) underBold =
          _streamSingleChars(settledUnderBold, github);
      expect(underBold.prefixCounts[optionStart], greaterThanOrEqualTo(1));
      expect(
        underBold.finished.toHtml(),
        contains('<h2 id="user-content-t">t</h2>'),
      );
    });

    test('an open inline element carrying an author anchor holds blocks back '
        'until its anchor span ends', () {
      const MarkdownOptions github = MarkdownOptions.github();
      for (final String source in const <String>[
        '<span id="k">\n\na\n\nb\n\nc\n',
        '<a name="k">\n\na\n\nb\n\nc\n',
      ]) {
        final ({MarkdownDocument finished, List<int> prefixCounts}) streamed =
            _streamSingleChars(source, github);
        expect(streamed.prefixCounts, everyElement(0), reason: source);
        final ParagraphNode first = switch (streamed.finished.blocks.first) {
          final HtmlBlockNode html =>
            html.resolvedBlocks.first as ParagraphNode,
          final ParagraphNode para => para,
          final MarkdownBlockNode other => throw StateError(
            'unexpected first block: $other',
          ),
        };
        final AnchorInlineNode anchor =
            first.children.first as AnchorInlineNode;
        expect(anchor.id, 'k', reason: source);
        expect(
          anchor.span.endOffset,
          streamed.finished.blocks.last.span.endOffset,
          reason: source,
        );
      }
    });

    test('an open removed-with-content video element holds back the preceding '
        'non-unit block so post-video HTML merges with it', () {
      const String source =
          '<b>\n\n<p>a</p>\n\n<video>\n\n<p>b</p>\n\n</video>\n\n<p>c</p>\n';
      final int closeTagStart = source.indexOf('</video>');
      final ({MarkdownDocument finished, List<int> prefixCounts}) streamed =
          _streamSingleChars(source, const MarkdownOptions.github());
      expect(streamed.prefixCounts.sublist(0, closeTagStart), everyElement(0));
      expect(streamed.finished.blocks, hasLength(1));
      final HtmlBlockNode merged =
          streamed.finished.blocks.single as HtmlBlockNode;
      expect(merged.resolvedBlocks, hasLength(2));

      _streamSingleChars(
        '<p>a</p>\n\n<video>\n\n<p>b</p>\n\n</video>\n\n<p>c</p>\n',
        const MarkdownOptions.github(),
      );
    });

    test('an unfinished raw tag completed by the unsettled footnote section '
        'never settles blocks ahead of the real tag completion', () {
      final ({MarkdownDocument finished, List<int> prefixCounts}) splitParas =
          _streamSingleChars(
            '[^a]:\n[^a]\n<p>\n\n<p>\n\n\n\n\n',
            const MarkdownOptions.github(),
          );
      expect(splitParas.prefixCounts, everyElement(lessThanOrEqualTo(1)));
      final HtmlBlockNode merged =
          splitParas.finished.blocks[1] as HtmlBlockNode;
      expect(merged.resolvedBlocks, hasLength(2));

      final ({MarkdownDocument finished, List<int> prefixCounts})
      trailingHeading = _streamSingleChars(
        '[^b]\n[^b]:\n</div>5\n\n<h2></h2>\n',
        const MarkdownOptions.githubComment(),
      );
      expect(trailingHeading.prefixCounts, everyElement(lessThanOrEqualTo(1)));
      expect(trailingHeading.finished.toHtml(), contains('<h2></h2>'));

      final ({MarkdownDocument finished, List<int> prefixCounts}) rawTextTitle =
          _streamSingleChars(
            '[^a]:\n[^a]\n<title\n\n<td>\n\n\n\n',
            const MarkdownOptions.github(),
          );
      expect(rawTextTitle.prefixCounts, everyElement(lessThanOrEqualTo(1)));
      expect(
        rawTextTitle.finished.blocks[1].span,
        const SourceSpan(
          startOffset: 11,
          endOffset: 24,
          startLine: 3,
          endLine: 5,
        ),
      );
    });

    test(
      'foreign-content breakouts and container closes driven by the unsettled '
      'footnote section hold touched blocks back until finish',
      () {
        const MarkdownOptions github = MarkdownOptions.github();
        final ({MarkdownDocument finished, List<int> prefixCounts})
        svgBreakout = _streamSingleChars(
          '<i>\n\n[^b]:<li>\n\n\n[^b]\n\n\n<svg>>\n\n',
          github,
        );
        expect(svgBreakout.finished.blocks[1], isA<ParagraphNode>());

        final ({MarkdownDocument finished, List<int> prefixCounts})
        closedOuterDiv = _streamSingleChars(
          '[^b]:e</div>\n<div>\n\n[^b]\n\n\n\n<div\n>\n</div>\n',
          github,
        );
        expect(closedOuterDiv.prefixCounts, everyElement(0));
        expect(closedOuterDiv.finished.blocks.first, isA<AlignedBlockNode>());
      },
    );

    test('anchor-free phrasing wrappers and closed containers settle completed '
        'blocks mid-stream even when footnotes are cited', () {
      for (final MarkdownOptions options in const <MarkdownOptions>[
        MarkdownOptions.github(),
        MarkdownOptions.githubComment(),
      ]) {
        for (final String opener in const <String>[
          '<b>',
          '<u>',
          '<font color="red">',
          '<span>',
          '<a href="https://example.com">',
        ]) {
          final String source = '$opener\n\np1\n\np2\n\np3\n\np4\n\np5\n';
          final ({MarkdownDocument finished, List<int> prefixCounts}) streamed =
              _streamSingleChars(source, options);
          expect(
            streamed.prefixCounts.last,
            greaterThanOrEqualTo(3),
            reason: '$opener under ${options.githubSurface}',
          );
        }

        final ({MarkdownDocument finished, List<int> prefixCounts})
        withFootnote = _streamSingleChars(
          '[^n]: Note.\n\n<b>\n\none[^n]\n\ntwo\n\nthree\n\nfour\n\nfive\n',
          options,
        );
        expect(
          withFootnote.prefixCounts.last,
          greaterThanOrEqualTo(3),
          reason: 'footnote stream under ${options.githubSurface}',
        );

        // The end tag in the note splits the `<b>` around the section, a
        // repair, and a repaired run keeps no snapshot to settle from.
        final ({MarkdownDocument finished, List<int> prefixCounts})
        repairedByFootnote = _streamSingleChars(
          '[^n]: Note.</b>\n\n<b>\n\none[^n]\n\ntwo\n\nthree\n\nfour\n\nfive\n',
          options,
        );
        expect(repairedByFootnote.prefixCounts, everyElement(0));

        final ({MarkdownDocument finished, List<int> prefixCounts}) closedDiv =
            _streamSingleChars('<div>\n\na\n\n</div>\n\nb\n\nc\n', options);
        expect(
          closedDiv.prefixCounts.last,
          greaterThanOrEqualTo(1),
          reason: 'closed div under ${options.githubSurface}',
        );
      }
    });

    test('per-chunk settle and slug work inside an unclosed HTML heading is '
        'independent of the settled prefix length before the heading', () {
      const MarkdownOptions github = MarkdownOptions.github();
      _streamSingleChars('> # H0\n\n> p0\n\n<h1>open\n\nq0\n\nq1\n', github);

      int measureTrailingHeadingVisits(int settledBlockCount) {
        final StringBuffer prefixBuffer = StringBuffer();
        for (int i = 0; i < settledBlockCount; i++) {
          if (i.isEven) {
            prefixBuffer.write('> # H${i ~/ 2}\n\n');
          } else {
            prefixBuffer.write('> p${i ~/ 2}\n\n');
          }
        }
        final String prefix = prefixBuffer.toString();
        final StringBuffer full = StringBuffer(prefix)
          ..write('<h1>open\n\nq0\n\nq1\n\n');
        final StreamingMarkdownController controller =
            StreamingMarkdownController(options: github);
        addTearDown(controller.dispose);
        controller.append('$prefix<h1>open\n\nq0\n\n');
        expect(controller.settledPrefixBlockCount, settledBlockCount);
        final List<MarkdownBlockNode> frozenPrefix = controller.document.blocks
            .sublist(0, settledBlockCount);
        controller.append('q1\n\n');
        expect(controller.settledPrefixBlockCount, settledBlockCount);

        final (_, int visits) = countChildBlockListVisits(() {
          for (int k = 2; k <= 10; k++) {
            final String chunk = 'q$k\n\n';
            full.write(chunk);
            controller.append(chunk);
            final MarkdownDocument current = controller.document;
            expect(controller.settledPrefixBlockCount, settledBlockCount);
            for (int j = 0; j < settledBlockCount; j++) {
              expect(identical(current.blocks[j], frozenPrefix[j]), isTrue);
            }
          }
        });

        final MarkdownDocument finished = controller.finish();
        for (int j = 0; j < settledBlockCount; j++) {
          expect(identical(finished.blocks[j], frozenPrefix[j]), isTrue);
        }
        _expectMatchesFreshParse(finished, full.toString(), github);
        return visits;
      }

      final int visitsSmall = measureTrailingHeadingVisits(20);
      final int visitsLarge = measureTrailingHeadingVisits(400);
      expect(visitsLarge, visitsSmall);
    });

    test('a late definition for a block before a raw element whose blocks '
        'partly settled leaves that element one element', () {
      const Map<String, List<String>> streams = <String, List<String>>{
        'a link reference before <b>': <String>[
          '[f][b]\n\n',
          '<b>\n\n',
          'q\n\n',
          'r\n\n',
          's\n\n',
          '[b]: /u\n\n',
          'v\n\n',
        ],
        'a heading reference before <b> with headings': <String>[
          'x\n\n',
          '# [foo][bar]\n\n',
          'p\n\n',
          '<b>\n\n',
          '<h1>y</h1>\n\n',
          'q\n\n',
          'r\n\n',
          's\n\n',
          '[bar]: /u\n\n',
          '<h1>foo</h1>\n\n',
          's\n\n',
          't\n\n',
        ],
        'two references before <b>': <String>[
          '[f][b]\n\n',
          '[g][b]\n\n',
          '<b>\n\n',
          'q\n\n',
          'r\n\n',
          's\n\n',
          '[b]: /u\n\n',
          'v\n\n',
        ],
        'a definition whose destination grows': <String>[
          '[f][b]\n\n<b>\n\nq\n\nr\n\ns\n\n',
          '[b]:',
          ' /',
          'u',
          '\n\nv\n\n',
        ],
        'a footnote reference before a misnested <nobr>': <String>[
          'see [^a] now\n\n<nobr>\n\n# H one\n\n<nobr>\n\n</object></li>\n\n'
              '<b id="k"></label>\n\n',
          '[^a]: note</div>\n\n\n\n',
        ],
        'a reference settled while the text ends on a closer of a +++ opener':
            <String>[
              '+++\n\n[f][b]\n\na\n',
              '\n<div>\n\n+++',
              'x\n\n[b]: /u\n',
              '\ny\n\n',
            ],
        'a reference settled while the text ends on a closer of a --- opener':
            <String>[
              '---\nk: v\n\n[f][b]\n\na\n',
              '\n<div>\n\n---',
              'x\n\n[b]: /u\n',
              '\ny\n\n',
            ],
      };
      const Map<String, MarkdownOptions> presets = <String, MarkdownOptions>{
        'github': MarkdownOptions.github(),
        'githubComment': MarkdownOptions.githubComment(),
        'resolveHtml': MarkdownOptions(resolveHtml: true),
      };
      for (final MapEntry<String, MarkdownOptions> preset in presets.entries) {
        for (final MapEntry<String, List<String>> stream in streams.entries) {
          final StreamingMarkdownController controller =
              StreamingMarkdownController(options: preset.value);
          addTearDown(controller.dispose);
          final StringBuffer source = StringBuffer();
          for (final String chunk in stream.value) {
            controller.append(chunk);
            source.write(chunk);
            final MarkdownDocument full = _engine.parse(
              '$source',
              options: preset.value,
            );
            final String reason =
                '${preset.key}, ${stream.key}, after "$chunk"';
            expect(controller.document.toHtml(), full.toHtml(), reason: reason);
            expect(
              documentMarkdownLayer(
                controller.document,
              ).map((MarkdownBlockNode block) => block.contentHash),
              documentMarkdownLayer(
                full,
              ).map((MarkdownBlockNode block) => block.contentHash),
              reason: reason,
            );
          }
          _expectMatchesFreshParse(
            controller.finish(),
            '$source',
            preset.value,
          );
        }
      }
    });

    test('a late definition for a block before an open raw element walks no '
        'settled block of the element again', () {
      int walked(int count) {
        const MarkdownOptions github = MarkdownOptions.github();
        final StreamingMarkdownController controller =
            StreamingMarkdownController(options: github);
        addTearDown(controller.dispose);
        final StringBuffer source = StringBuffer('[f][b]\n\n<b>\n\n');
        controller.append('$source');
        for (int i = 0; i < count; i++) {
          controller.append('q$i\n\n');
          source.write('q$i\n\n');
        }
        final int settled = controller.settledPrefixBlockCount;
        expect(settled, greaterThan(count ~/ 2));
        final List<MarkdownBlockNode> before = controller.document.blocks
            .sublist(1, settled);
        final (_, int blocks) = countFoldWalkedBlocks(() {
          controller.append('[b]: /u\n\n');
        });
        source.write('[b]: /u\n\n');
        for (int i = 0; i < before.length; i++) {
          expect(controller.document.blocks[i + 1], same(before[i]));
        }
        _expectMatchesFreshParse(controller.finish(), '$source', github);
        return blocks;
      }

      expect(walked(200), walked(20));
    });

    test('each part of the settle rule holds back exactly the blocks it '
        'names', () {
      const MarkdownOptions github = MarkdownOptions.github();
      const MarkdownOptions comment = MarkdownOptions.githubComment();
      const MarkdownOptions engine = MarkdownOptions(resolveHtml: true);
      final MarkdownOptions unfiltered = github.copyWith(gfmTagFilter: false);
      const List<String> four = <String>['a', 'b', 'c', 'd'];
      const List<int> none = <int>[0, 0, 0, 0, 0];
      const List<int> allButTwo = <int>[0, 0, 0, 1, 2];
      final List<(String, MarkdownOptions, List<String>, List<int>)> rows =
          <(String, MarkdownOptions, List<String>, List<int>)>[
            ('a phrasing wrapper', github, <String>['<b>', ...four], allButTwo),
            ('a special element', github, <String>['<object>', ...four], none),
            ('an unwrap that moves', github, <String>['<ruby>', ...four], none),
            ('a picture', github, <String>['<picture>', ...four], none),
            ('an author id', github, <String>['<b id="k">', ...four], none),
            ('an anchor name', github, <String>['<a name="k">', ...four], none),
            (
              'a name on another element',
              github,
              <String>['<b name="k">', ...four],
              allButTwo,
            ),
            ('an empty id', github, <String>['<b id="">', ...four], allButTwo),
            (
              'an empty anchor name',
              github,
              <String>['<a name="">', ...four],
              allButTwo,
            ),
            (
              'the deepest inline element kept',
              github,
              <String>['</div>${'<b>' * 64}', ...four],
              allButTwo,
            ),
            (
              'an element past the inline depth',
              github,
              <String>['</div>${'<b>' * 65}', ...four],
              none,
            ),
            (
              'an open table cell',
              engine,
              <String>['<b>\n\na\n\nb\n\nc\n\n<table><tr><td>\n\nd'],
              <int>[0],
            ),
            (
              'an open template',
              github,
              <String>['<b>\n\na\n\nb\n\n<template>\n\nc\n\nd'],
              <int>[0],
            ),
            (
              'a block that ends after the barrier',
              comment,
              <String>['<em>x\n\n<a name="n">\n\n<body>'],
              <int>[0],
            ),
            (
              'a block that starts at the barrier',
              comment,
              <String>['b *c* d<b id="k">\n\n</ol>'],
              <int>[0],
            ),
            (
              'a run inside a list item',
              unfiltered,
              <String>['- l1\n- l2<a href="/u" name="">\n\n[^a]: note'],
              <int>[1],
            ),
            (
              'a footnote section the run holds',
              github,
              <String>[
                '[^b]: x <b>y<details>\n\n[^b]\n\n<em>x\n\n<a href="/u">',
              ],
              <int>[1],
            ),
            (
              'a raw element that closed',
              unfiltered,
              <String>['<pre>', '</pre>', 'a'],
              <int>[0, 0, 1],
            ),
          ];
      for (final (
            String name,
            MarkdownOptions options,
            List<String> chunks,
            List<int> counts,
          )
          in rows) {
        final StreamingMarkdownController controller =
            StreamingMarkdownController(options: options);
        addTearDown(controller.dispose);
        final StringBuffer source = StringBuffer();
        final List<int> settled = <int>[];
        for (final String chunk in chunks) {
          controller.append('$chunk\n\n');
          source.write('$chunk\n\n');
          settled.add(controller.settledPrefixBlockCount);
        }
        expect(settled, counts, reason: name);
        _expectMatchesFreshParse(controller.finish(), '$source', options);
      }
    });

    test('a run that reaches the end of the text holds its blocks back after '
        'a cut', () {
      const MarkdownOptions github = MarkdownOptions.github();
      final StreamingMarkdownController controller =
          StreamingMarkdownController(options: github);
      addTearDown(controller.dispose);
      controller.append('<div>b *c* d\n\na\n\n');
      expect(controller.settledPrefixBlockCount, 0);
      controller.replaceText('<div>b *c* d\n\n');
      expect(controller.settledPrefixBlockCount, 0);
      controller.append('</div>\n\n');
      _expectMatchesFreshParse(
        controller.finish(),
        '<div>b *c* d\n\n</div>\n\n',
        github,
      );
    });

    test('a heading after settled HTML headings takes the slug a fresh parse '
        'gives it, after more text, a cut and an in-place change', () {
      final Map<String, (MarkdownOptions, List<String>)> streams =
          <String, (MarkdownOptions, List<String>)>{
            'more text': (
              const MarkdownOptions(resolveHtml: true),
              <String>[
                '## H one\n\n<h2>[^a]: note</div>\n\n</a>\n<h3>t</h3>\n\n',
                '## H one\n\n<h2>[^a]: note</div>\n\n</a>\n<h3>t</h3>\n\n'
                    '## H one\n\n',
              ],
            ),
            'a cut': (
              const MarkdownOptions.github().copyWith(gfmTagFilter: false),
              <String>[
                'new\n\nnew\n\n# H one\n<q>\n\n<h3>t</h3>\n\nnew\n\n'
                    '- l1\n- l2\n\n<b id="k">\n\n',
                'new\n\nnew\n\n# H one\n<q>\n\n<h3>t</h3>\n\nnew\n\n'
                    '- l1\n- l2\n\n<b id="k">\n\n\n\n',
                'new\n\nnew\n\n# H one\n<q>\n\n<h3>t</h3>\n\nnew\n\n'
                    '- l1\n- l2\n\nnew\n\n<b id="k">\n\n\n\n',
              ],
            ),
            'a late footnote that reopens a settled heading': (
              const MarkdownOptions.github().copyWith(gfmTagFilter: false),
              <String>[
                '<h2>\n\n[^a]\n\n<h2>\n\na\n\n',
                '<h2>\n\n[^a]\n\n<h2>\n\na\n\nb\n\n',
                '<h2>\n\n[^a]\n\n<h2>\n\na\n\nb\n\n[^a]: note\n\n',
              ],
            ),
            'an in-place change': (
              const MarkdownOptions.github(),
              <String>[
                for (final int count in <int>[8, 9, 10, 11, 12])
                  <String>[
                    'x',
                    '# [foo][bar]',
                    'p',
                    '<b>',
                    '<h1>y</h1>',
                    'q',
                    'r',
                    's',
                    '[bar]: /u',
                    '<h1>foo</h1>',
                    's',
                    't',
                  ].take(count).map((String block) => '$block\n\n').join(),
              ],
            ),
          };
      for (final MapEntry<String, (MarkdownOptions, List<String>)> stream
          in streams.entries) {
        final (MarkdownOptions options, List<String> sources) = stream.value;
        final StreamingMarkdownController controller =
            StreamingMarkdownController(options: options);
        addTearDown(controller.dispose);
        String shown = '';
        for (final String source in sources) {
          if (source.startsWith(shown)) {
            controller.append(source.substring(shown.length));
          } else {
            controller.replaceText(source);
          }
          shown = source;
          expect(
            controller.document.toHtml(),
            _engine.parse(source, options: options).toHtml(),
            reason: '${stream.key}: $source',
          );
        }
        _expectMatchesFreshParse(controller.finish(), sources.last, options);
      }
    });
  });
}
