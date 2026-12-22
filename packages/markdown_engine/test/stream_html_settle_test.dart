import 'package:markdown_engine/markdown_engine.dart';
import 'package:markdown_engine/src/html_fold.dart' show debugEndRunsForSettle;
import 'package:markdown_engine/src/streaming.dart';
import 'package:test/test.dart';

import 'support/streamed_table_oracle.dart';

/// The presets the settle rule is checked under: container post-passes off
/// (gfm), on without `resolveHtml` (default, extended) and on with it
/// (github; with the engine's tag set `<figure>` and `<center>` fold there
/// too).
final List<(String, MarkdownOptions)> _presets = <(String, MarkdownOptions)>[
  ('default', const MarkdownOptions()),
  ('gfm', const MarkdownOptions.gfm()),
  ('extended', const MarkdownOptions.extended()),
  ('github', const MarkdownOptions.github()),
  (
    'extended at a five-block budget',
    const MarkdownOptions.extended(budgets: MarkdownBudgets(maxBlocks: 5)),
  ),
  (
    'github at a five-block budget',
    const MarkdownOptions.github(budgets: MarkdownBudgets(maxBlocks: 5)),
  ),
  (
    'github with the engine tag set',
    const MarkdownOptions.github().copyWith(
      htmlTagSet: MarkdownHtmlTagSet.engine,
    ),
  ),
];

/// HTML blocks of each kind the settle rule decides on, each followed by
/// enough blocks that a settle can happen after it.
const Map<String, String> _documents = <String, String>{
  'stray b': '<b>\n\npara one\n\npara two\n\n# Heading\n\ntail\n',
  'table':
      '<table><tr><td>a</td></tr>\n<tr><td>b</td></tr></table>\n\n'
      'after\n\nmore\n',
  'ol': '<ol start="3"><li>Item</li></ol>\n\nafter\n\nmore\n',
  'pre': '<pre>\ncode\n</pre>\n\nafter\n\nmore\n',
  'comment': '<!-- comment -->\n\nafter\n\n<!--\nlong\n-->\n\nmore\n',
  'details':
      '<details>\n<summary>S</summary>\n\nbody one\n\nbody two\n\n'
      '</details>\n\nafter\n\nmore\n',
  'details one block':
      '<details><summary>x</summary>\nbody\n</details>\n\nafter\n\nmore\n',
  'figure':
      '<figure>\n\n![i](/i.png)\n\n<figcaption>Cap</figcaption>\n'
      '</figure>\n\nafter\n\nmore\n',
  'div align': '<div align="center">\n\ncentred\n\n</div>\n\nafter\n\nmore\n',
  'div': '<div>\n\ninside\n\n</div>\n\nafter\n\nmore\n',
  'center': '<center>\n\nc one\n\nc two\n\n</center>\n\nafter\n\nmore\n',
  'nested':
      '<details>\n\n<div align="center">\n\nq\n\n</div>\n\nr\n\n</details>'
      '\n\nafter\n\nmore\n',
  'stray b then details':
      '<b>\n\nx\n\n<details>\n\ny\n\n</details>\n\n<i>\n\nz\n\nw\n',
  'unclosed details': '<details>\n\nnever closed\n\nmore\n\nand more\n',
  'stray closer': '</details>\n\nafter\n\n</div>\n\nmore\n',
  'unclosed frontmatter then b':
      '---\n<b>\n\none\n\n<details>\n\ntwo\n\n</details>\n\nthree\n',
  'frontmatter then b':
      '---\n<b>\n\none\n---\n\n<details>\n\ntwo\n\n</details>\n\nthree\n',
  'figure text after closer':
      '<figure>\n\nimg\n\n</figure> trailing\n\nafter\n\nmore\n',
};

List<String> _chunks(String s, int size) => <String>[
  for (int i = 0; i < s.length; i += size)
    s.substring(i, i + size > s.length ? s.length : i + size),
];

/// Streams [chunks] under each GitHub preset with [budgets], twice: as a
/// stream runs, and with every open run ended for the settle loop. Expects
/// every append of both to give the same document under the same ids with as
/// many blocks settled, and, where the buffer ends in a line feed, a
/// document whose [finishedDocumentDifference] from a full parse matches
/// [fromParse].
void _expectSameWithRunsEnded(
  MarkdownBudgets budgets,
  List<String> chunks, {
  Matcher fromParse = isEmpty,
}) {
  addTearDown(() => debugEndRunsForSettle = false);
  for (final MarkdownOptions preset in const <MarkdownOptions>[
    MarkdownOptions.github(),
    MarkdownOptions.githubComment(),
  ]) {
    final MarkdownOptions options = preset.copyWith(budgets: budgets);
    final MarkdownEngine engine = MarkdownEngine(defaultOptions: options);
    final StreamingMarkdownController open = StreamingMarkdownController(
      engine: engine,
    );
    final StreamingMarkdownController ended = StreamingMarkdownController(
      engine: engine,
    );
    addTearDown(open.dispose);
    addTearDown(ended.dispose);
    for (final String chunk in chunks) {
      debugEndRunsForSettle = false;
      final MarkdownDocument snapshot = open.append(chunk);
      debugEndRunsForSettle = true;
      final MarkdownDocument other = ended.append(chunk);
      debugEndRunsForSettle = false;
      final String why =
          '${options.githubSurface} inlines ${budgets.maxHtmlInlines} blocks '
          '${budgets.maxHtmlBlocks} $chunks at ${open.buffer.length}';
      expect(open.settledBlockCount, ended.settledBlockCount, reason: why);
      expect(
        <String>[for (final MarkdownBlockNode b in snapshot.blocks) b.blockId],
        <String>[for (final MarkdownBlockNode b in other.blocks) b.blockId],
        reason: why,
      );
      expect(finishedDocumentDifference(snapshot, other), isEmpty, reason: why);
      if (open.buffer.endsWith('\n')) {
        expect(
          finishedDocumentDifference(snapshot, engine.parse(open.buffer)),
          fromParse,
          reason: why,
        );
      }
    }
    expect(
      finishedDocumentDifference(open.finish(), engine.parse(open.buffer)),
      fromParse,
    );
  }
}

/// Streams [text] in chunks of [size] code units and checks every snapshot
/// and the finished document against a fresh parse of the same text.
/// Returns how many HTML blocks were settled while the stream was open.
int _expectStreamMatchesFreshParse(
  MarkdownEngine engine,
  MarkdownOptions options,
  String text,
  int size,
  String why,
) {
  final StreamingMarkdownController c = StreamingMarkdownController(
    engine: engine,
    options: options,
  );
  addTearDown(c.dispose);
  final StringBuffer sent = StringBuffer();
  int settledHtml = 0;
  for (final String chunk in _chunks(text, size)) {
    sent.write(chunk);
    final MarkdownDocument snapshot = c.append(chunk);
    final MarkdownDocument fresh = engine.parse(
      sent.toString(),
      options: options,
    );
    final String at = '$why after ${sent.length} code units';
    expect(
      snapshot.blocks.map((MarkdownBlockNode b) => b.runtimeType).toList(),
      fresh.blocks.map((MarkdownBlockNode b) => b.runtimeType).toList(),
      reason: '$at: block kinds',
    );
    expect(
      finishedDocumentDifference(snapshot, fresh),
      isEmpty,
      reason: '$at: ${finishedDocumentDifference(snapshot, fresh)}',
    );
    final int html = c.settledBlocks.whereType<HtmlBlockNode>().length;
    if (html > settledHtml) {
      settledHtml = html;
    }
  }
  final MarkdownDocument finished = c.finish();
  final MarkdownDocument full = engine.parse(text, options: options);
  expect(
    finishedDocumentDifference(finished, full),
    isEmpty,
    reason: '$why at finish: ${finishedDocumentDifference(finished, full)}',
  );
  return settledHtml;
}

String _definitionFreeBody(int sections) {
  final StringBuffer sb = StringBuffer();
  for (int i = 0; i < sections; i++) {
    sb
      ..write('## Section $i\n\n')
      ..write('Prose paragraph $i with **bold** and `code` and a ')
      ..write('[link](https://example.com/$i).\nA second line.\n\n')
      ..write('- item a $i\n- item b $i\n\n')
      ..write('> quote $i\n\n')
      ..write('```dart\nx = $i;\n```\n\n');
  }
  return sb.toString();
}

/// Parsed code units over a stream of [text] in [chunks] equal chunks.
int _tailParseUnits(MarkdownOptions options, String text, int chunks) {
  final StreamingMarkdownController c = StreamingMarkdownController(
    options: options,
  );
  addTearDown(c.dispose);
  debugResetStreamingCounters();
  for (int i = 0; i < chunks; i++) {
    c.append(
      text.substring(
        (i * text.length) ~/ chunks,
        ((i + 1) * text.length) ~/ chunks,
      ),
    );
  }
  expect(debugStreamingFullParses, 0, reason: 'no full parse before finish');
  final int units = debugStreamingTailParseUnits;
  c.finish();
  return units;
}

void main() {
  group('an HTML block settles unless an HTML container is open after it', () {
    for (final (String presetName, MarkdownOptions options) in _presets) {
      final MarkdownEngine engine = MarkdownEngine(defaultOptions: options);
      for (final MapEntry<String, String> doc in _documents.entries) {
        test('${doc.key} under $presetName: every snapshot equals a fresh '
            'parse at chunk sizes 1, 3 and 7', () {
          for (final int size in <int>[1, 3, 7]) {
            _expectStreamMatchesFreshParse(
              engine,
              options,
              doc.value,
              size,
              '${doc.key} $presetName size $size',
            );
          }
        });
      }
    }

    test('a definition after a container that leaves an inline tag open: '
        'the tag goes on in the block after it', () {
      // Mutation that must fail this test: let the fold go on from the end
      // of a layer whose last block holds a run that ends off base.
      for (final (String presetName, MarkdownOptions options) in _presets) {
        final MarkdownEngine engine = MarkdownEngine(defaultOptions: options);
        for (final String text in <String>[
          '> <b>r\n\n[l]: /u\n\npara\n',
          '> <b>r\n>\n> s\n\n[^n]: note\n\npara[^n]\n',
          '> <b>r</b>\n\n[l]: /u\n\npara\n',
        ]) {
          for (final int size in <int>[1, 3, 7]) {
            _expectStreamMatchesFreshParse(
              engine,
              options,
              text,
              size,
              '$text $presetName size $size',
            );
          }
        }
      }
    });

    test('a container that closes its inline tags settles before a '
        'definition', () {
      // Mutation that must fail this test: hold every block a run ends
      // inside, at base or not.
      final StreamingMarkdownController c = StreamingMarkdownController(
        options: const MarkdownOptions.github(),
      );
      addTearDown(c.dispose);
      c.append('> x\n>\n> <b>r\n>\n> s</b>\n\n[l]: /u\n\n');
      expect(c.settledBlocks, hasLength(1));
    });

    test('a non-container HTML block settles mid-stream under every '
        'preset, and under resolveHtml one whose element stays open does '
        'not', () {
      for (final (String presetName, MarkdownOptions options) in _presets) {
        for (final String key in <String>['stray b', 'table', 'pre']) {
          final StreamingMarkdownController c = StreamingMarkdownController(
            options: options,
          );
          addTearDown(c.dispose);
          final String text = _documents[key]!;
          c.append(text.substring(0, text.lastIndexOf('\n\n') + 2));
          // Under resolveHtml a `<b>` left open takes in every later block,
          // so the stream is off base after it and nothing after it
          // settles.
          final bool staysOpen = options.resolveHtml && key == 'stray b';
          expect(
            c.settledBlocks.whereType<HtmlBlockNode>(),
            staysOpen ? isEmpty : isNotEmpty,
            reason: '$key $presetName',
          );
        }
      }
    });

    test('a container opener and the blocks inside it wait until the '
        'container closes', () {
      // Mutation that must fail this test and the differential: settle a
      // container opener (read the flag as never set).
      int checked = 0;
      for (final (String presetName, MarkdownOptions options) in _presets) {
        if (options.budgets.maxBlocks != const MarkdownBudgets().maxBlocks) {
          // The differential covers the budgeted presets.
          continue;
        }
        final MarkdownEngine engine = MarkdownEngine(defaultOptions: options);
        for (final (String opener, String closer) in <(String, String)>[
          ('<details>\n<summary>S</summary>', '</details>'),
          ('<div align="center">', '</div>'),
          ('<figure>', '</figure>'),
          ('<center>', '</center>'),
        ]) {
          final String open = '$opener\n\nbody one\n\nbody two\n\nbody three\n';
          final List<MarkdownBlockNode> folded = engine
              .parse('$open\n$closer\n')
              .blocks;
          if (folded.length != 1 || folded.single is HtmlBlockNode) {
            // This preset does not fold the container.
            continue;
          }
          checked++;
          final StreamingMarkdownController c = StreamingMarkdownController(
            options: options,
          );
          addTearDown(c.dispose);
          c.append(open);
          expect(
            c.settledBlocks,
            isEmpty,
            reason:
                '$opener $presetName: nothing inside an open container '
                'settles',
          );
          final String closed = '\n$closer\n\nafter\n\nmore\n';
          final MarkdownDocument snapshot = c.append(closed);
          final MarkdownDocument fresh = engine.parse('$open$closed');
          expect(
            finishedDocumentDifference(snapshot, fresh),
            isEmpty,
            reason: '$opener $presetName once closed',
          );
          // The closed container settles: without resolveHtml once its
          // closer settles, and under resolveHtml its fold-layer node once
          // the closer and a block after it settled.
          expect(
            c.settledBlocks,
            isNotEmpty,
            reason: '$opener $presetName once closed: settled blocks',
          );
          expect(
            c.settledBlocks.first,
            same(snapshot.blocks.first),
            reason: '$opener $presetName once closed: the container',
          );
        }
      }
      // details, div align and figure under default and extended; details
      // and div align under github; all four with the engine tag set.
      expect(checked, 12);
    });

    test('an HTML block waits while the close log does not describe the '
        'document', () {
      // Mutation that must fail this test: read the close log after a parse
      // that stopped at the block budget or met an unclosed frontmatter
      // opener.
      const MarkdownOptions budgeted = MarkdownOptions.extended(
        budgets: MarkdownBudgets(maxBlocks: 4),
      );
      const String budgetText = '<b>\n\none\n\ntwo\n\nthree\n\nfour\n\nfive\n';
      final StreamingMarkdownController stopped = StreamingMarkdownController(
        options: budgeted,
      );
      addTearDown(stopped.dispose);
      stopped.append(budgetText);
      expect(
        stopped.settledBlocks.whereType<HtmlBlockNode>(),
        isEmpty,
        reason: 'a parse that stopped at the block budget',
      );
      expect(
        finishedDocumentDifference(
          stopped.finish(),
          const MarkdownEngine().parse(budgetText, options: budgeted),
        ),
        isEmpty,
      );

      const MarkdownOptions withFrontmatter = MarkdownOptions.extended();
      const String fmText = '---\n<b>\n\none\n\ntwo\n\nthree\n';
      final StreamingMarkdownController fm = StreamingMarkdownController(
        options: withFrontmatter,
      );
      addTearDown(fm.dispose);
      fm.append(fmText);
      expect(
        fm.settledBlocks.whereType<HtmlBlockNode>(),
        isEmpty,
        reason: 'a parse under an unclosed frontmatter opener',
      );
      expect(
        finishedDocumentDifference(
          fm.finish(),
          const MarkdownEngine().parse(fmText, options: withFrontmatter),
        ),
        isEmpty,
      );
    });

    // The closing tag inside the `<div>` repairs the tree the open run
    // builds, so the snapshots the walk took do not describe it: the run
    // ends for the settle loop, and the next fold walks it from its start.
    // Mutation: have a fold count every settled block as one the last fold
    // read (red: a snapshot differs from the parse).
    test('a stream whose run needed a replay settles and finishes as a full '
        'parse', () {
      final String before = <String>[
        for (int i = 1; i <= 6; i++) 'Before $i, *x*[^n].\n\n',
      ].join();
      final String after = <String>[
        for (int i = 1; i <= 6; i++) 'After $i.\n\n- one\n- two\n\n',
      ].join();
      for (final String text in <String>[
        '<b>\n\n$before<div>x</b>y</div>\n\n$after',
        '<b>\n\n[^n]: Note.\n\n$before<div>x</b>y</div>\n\n$after',
        '<b>\n\n$before> <div>x</b>y\n\n$after[^n]: Note.\n',
      ]) {
        for (final MarkdownOptions options in const <MarkdownOptions>[
          MarkdownOptions.github(),
          MarkdownOptions.githubComment(),
        ]) {
          _expectStreamMatchesFreshParse(
            MarkdownEngine(defaultOptions: options),
            options,
            text,
            7,
            '${options.githubSurface} ${text.length}',
          );
        }
      }
    });

    // A buffer that ends on an unterminated line that closes the
    // frontmatter publishes a document no fold is made for.
    // Mutation: leave the settle loop's walk open there (red: the next
    // published layer does not start with the blocks walked).
    test('a stream whose run is open where a frontmatter closer ends the '
        'buffer goes on from it', () {
      const String opened = '---\n<b>\n\none\n\ntwo\n\n';
      for (final MarkdownOptions options in const <MarkdownOptions>[
        MarkdownOptions.github(),
        MarkdownOptions.githubComment(),
      ]) {
        final MarkdownEngine engine = MarkdownEngine(defaultOptions: options);
        for (final List<String> chunks in const <List<String>>[
          <String>[opened, '---', 'a\n\n', 'three\n\nfour\n'],
          <String>[opened, 'three\n\nfour\n\n> q\n\n---', 'a\n\nfive\n\nsix\n'],
          <String>[
            opened,
            'three\n\nfour\n\n---',
            '\n\n<i>\n\n',
            'five\n\nsix\n',
          ],
        ]) {
          final StreamingMarkdownController c = StreamingMarkdownController(
            engine: engine,
          );
          addTearDown(c.dispose);
          for (final String chunk in chunks) {
            final MarkdownDocument snapshot = c.append(chunk);
            expect(
              finishedDocumentDifference(snapshot, engine.parse(c.buffer)),
              isEmpty,
              reason: '${options.githubSurface} at ${c.buffer.length}',
            );
          }
          expect(
            finishedDocumentDifference(c.finish(), engine.parse(c.buffer)),
            isEmpty,
          );
        }
      }
    });

    // The published document's footnote section follows the blocks the settle
    // loop walked, the last of which the comment surface feeds without its
    // line feed: the fold feeds it before it goes on to the section.
    // Mutation: go on without it (red: the comment surface's second append).
    test('a first chunk that settles its raw HTML before a footnote section '
        'publishes as a full parse', () {
      const String text =
          '[^n]: Note.\n\n<b>\n\none[^n]\n\ntwo\n\nthree\n\nfour\n';
      for (final MarkdownOptions options in const <MarkdownOptions>[
        MarkdownOptions.github(),
        MarkdownOptions.githubComment(),
      ]) {
        final MarkdownEngine engine = MarkdownEngine(defaultOptions: options);
        final StreamingMarkdownController c = StreamingMarkdownController(
          engine: engine,
        );
        addTearDown(c.dispose);
        for (final String chunk in const <String>[text, '\nfive\n\nsix\n']) {
          expect(
            finishedDocumentDifference(c.append(chunk), engine.parse(c.buffer)),
            isEmpty,
            reason: '${options.githubSurface} at ${c.buffer.length}',
          );
        }
        expect(
          finishedDocumentDifference(c.finish(), engine.parse(c.buffer)),
          isEmpty,
        );
      }
    });

    // The settle loop asks about each boundary inside an open run: those an
    // open table, a list item or fostered content holds back, one inside a
    // run that ended in the same tail, the start of a list whose first items
    // could freeze, and the layer's end, which definitions after it make a
    // boundary of.
    // Mutations: let `HtmlStreamWalk.resumesAt` answer true at the layer's
    // end, or `_foldStopsAt` false (red: the fold does not go on from where
    // the loop cut); let `_foldOpenAt` answer false while a walk is held
    // (red: the published layer does not start with the blocks walked).
    test('the published fold goes on from every boundary the settle loop '
        'let through', () {
      const Map<String, String> held = <String, String>{
        'table':
            '<table>\n\n<tr>\n\n<td>\n\na\n\nb\n\n</td>\n\n<b>\n\nc\n\nd\n\n'
            '</tr>\n\n</table>\n\ne\n\nf\n',
        'list item': '- <b>\n\n  a\n\n  b\n\nc\n\nd\n\ne\n',
        'fostered': '<table>\n\na\n\nb\n\n<tr><td>c\n\nd\n\ne\n\nf\n',
        'definitions':
            '<b>\n\none\n\ntwo\n\nthree\n\n[l]: /u\n\n[m]: /v\n\n'
            '<a href="u">\n\n[l]\n\n[k]: /w\n\nfour\n',
        'definitions in a select':
            '<select><option>\n\none\n\n[l]: /u\n\n<a href="u">\n\ntwo\n',
        'definitions in an svg':
            '<svg><g>\n\none\n\n[l]: /u\n\n<a href="u">\n\ntwo\n',
        'definitions in a paragraph':
            'one <p>two\n\n[l]: /u\n\n<a href="u">\n\nthree\n',
        'ended in the tail':
            '<div>\n\na\n\n<b>\n\nb\n\n</div>\n\nc\n\n</b>\n\nd\n\ne\n',
        'open list':
            '<b>\n\none one one one\n\ntwo two two two\n\nthree\n\n'
            '- a\n- b\n- c\n- d\n- e\n- f\n- g\n- h\n- i\n\nfour\n',
        'repaired in the tail':
            '<b>\n\na\n\n<div>x</b>y</div>\n\n[l]: /u\n\nb\n\nc\n',
      };
      for (final MarkdownOptions options in const <MarkdownOptions>[
        MarkdownOptions.github(),
        MarkdownOptions.githubComment(),
      ]) {
        final MarkdownEngine engine = MarkdownEngine(defaultOptions: options);
        for (final MapEntry<String, String>(
              key: String name,
              value: String text,
            )
            in <String, String>{..._documents, ...held}.entries) {
          for (final int size in <int>[1, 7, 40, text.length]) {
            _expectStreamMatchesFreshParse(
              engine,
              options,
              text,
              size,
              '${options.githubSurface} $name in chunks of $size',
            );
          }
        }
      }
    });

    // A link inside an open `<a>` closes it across the `<b>` between them, so
    // the run is rebuilt where it ends and how it ends is not known before.
    // Mutation: drop `opensOnlyFormatting` from `HtmlStreamWalk.endIsKnown`
    // (red: the run does not end as the walk said).
    test('a stream whose open inline tags a link closes goes on as a full '
        'parse', () {
      const List<String> chunks = <String>[
        '<a>\n<b>\n\nq\n\nr\n\n',
        '[k](u)\n\np\n\n',
        's\n\n',
        't\n',
      ];
      for (final MarkdownOptions options in const <MarkdownOptions>[
        MarkdownOptions.github(),
        MarkdownOptions.githubComment(),
      ]) {
        final MarkdownEngine engine = MarkdownEngine(defaultOptions: options);
        final StreamingMarkdownController c = StreamingMarkdownController(
          engine: engine,
        );
        addTearDown(c.dispose);
        for (final String chunk in chunks) {
          expect(
            finishedDocumentDifference(c.append(chunk), engine.parse(c.buffer)),
            isEmpty,
            reason: '${options.githubSurface} at ${c.buffer.length}',
          );
        }
        expect(
          finishedDocumentDifference(c.finish(), engine.parse(c.buffer)),
          isEmpty,
        );
      }
    });

    // Under an open `<code>` or `<tt>` the line feeds around a container
    // stand in the tree as paragraphs of their own, so an empty item or
    // quote takes blocks and inlines no leaf accounts for.
    // Mutation: drop `keepsWhiteSpace` where a resumed run starts
    // `_addsNoId` (red: the run does not end as the walk said).
    test('a stream of empty containers under an open <code> goes on as a full '
        'parse', () {
      for (final String tag in const <String>['code', 'tt', 'b']) {
        for (final List<String> chunks in <List<String>>[
          <String>['<$tag>\n', '\n', 'e\n', '- -'],
          <String>['x <$tag>y\n\n', 'w\n\n', '- -\n\n', '>\n\n', 'p\n'],
          <String>['x <$tag>y\n\n', '- -\n\n', '- -\n\n', 'p\n'],
          <String>['<$tag>\n', '\n', '---\n', '-'],
          <String>['<$tag>\n\n', 'w\n\n', '>\n\n', '>\n\n', '- -\n\n', 'p\n'],
          <String>['<b>\n<$tag>\n\n', 'w\n\n', '- > -\n\n', '1.\n\n', 'p\n'],
        ]) {
          _expectSameWithRunsEnded(const MarkdownBudgets(), chunks);
        }
      }
    });

    // How far the settle loop goes depends on whether a budget stops the
    // run, so a walk that misses a stop settles other blocks and names them
    // otherwise.
    // Mutation: as above (red: the run does not end as the walk said).
    test('a stream of empty containers settles and names the same blocks at '
        'every HTML budget', () {
      for (final String tag in const <String>['code', 'tt', 'b']) {
        for (final String empty in const <String>[
          '>',
          '-',
          '1.',
          '- -',
          '> -',
        ]) {
          final List<String> chunks = <String>[
            '<$tag>\n\n',
            'w\n\n',
            '$empty\n\n',
            '$empty\n\n',
            'para\n\n',
            '$empty\n\n',
            'last\n',
          ];
          for (int budget = 1; budget <= 24; budget++) {
            _expectSameWithRunsEnded(
              MarkdownBudgets(maxHtmlInlines: budget),
              chunks,
            );
            _expectSameWithRunsEnded(
              MarkdownBudgets(maxHtmlBlocks: budget),
              chunks,
            );
          }
        }
      }
      final StreamingMarkdownController c = StreamingMarkdownController(
        options: const MarkdownOptions.github(
          budgets: MarkdownBudgets(maxHtmlInlines: 7),
        ),
      );
      addTearDown(c.dispose);
      const <String>[
        '<code>\n\n',
        'w\n\n',
        '>\n\n',
        '>\n\n',
        'para\n\n',
      ].forEach(c.append);
      expect(c.settledBlockCount, 0);
      expect(c.document.blocks.last.blockId, 's2-b-2');
    });

    // A definition ends the text after the `<b>`, so the last fold's layer
    // ends where the list starts, with its run open there: the list's items
    // belong to that run, and none of them freezes.
    // Mutation: let `HtmlRunIndex.openAt` answer false at the layer's end
    // (red: the published layer does not start with the blocks walked).
    test('a stream whose list starts after a definition under an open <b> '
        'keeps every item', () {
      for (final List<String> chunks in const <List<String>>[
        <String>['<b>\n\n[', 'n]:.', '\n- a\n-\n', ')', '\n\nq\n'],
        <String>[
          '<b>\n\n[n]: /u\n\n',
          '- a\n- b\n- c\n',
          '- d\n',
          '\nq\n',
          'r\n',
        ],
        <String>[
          '<b>\n\nx\n\n[n]: /u\n\n',
          '1. a\n2. b\n3. c',
          '\n\nq\n\n',
          'r\n',
        ],
        <String>[
          '<div>\n\n[n]: /u\n\n',
          '- a\n- b\n- c\n',
          '\n</div>\n',
          '\nr\n',
        ],
      ]) {
        _expectSameWithRunsEnded(const MarkdownBudgets(), chunks);
      }
    });

    // A raw block tag splits the paragraph it stands in, and the fold feeds
    // the parts as the one block they came from: it takes no state between
    // them, so the settle loop cuts at no boundary there.
    // Mutation: let `HtmlStreamWalk.resumesAt` answer true at every boundary
    // before the layer's end (red: more blocks settle than with the run
    // ended).
    test('a stream settles no part of a paragraph a raw block tag splits '
        'under an open <b>', () {
      for (final String text in const <String>[
        '# <b>\n<e><p>',
        '<b>\n\n<e><p>\n\n\n\n',
        '<b>\n\n<u><div>\n',
        '<b>\n\n<u><div>\n\n\n\npara\n\nq\n',
        '<b>\n\n<e><p>\n\n\n\n\n\n<b>\n\n\n\n',
        '<b>\n\nx\n\na <u>b<div>c\n\npara\n\nq\n',
      ]) {
        _expectSameWithRunsEnded(const MarkdownBudgets(), _chunks(text, 1));
      }
    });

    // Where the sanitizer unwraps an element of a block with raw tags, the
    // run's end builds its tree again and converts every closed element anew,
    // so a node that took an id of its own in an earlier end takes one again.
    // Mutation: drop the `_heldIds` read in `_HtmlFoldWalk._leaf` (red: the
    // run takes more ids than the walk said it would).
    test('a block that makes the run convert again ends a run whose earlier '
        'end made an id', () {
      for (final List<String> chunks in const <List<String>>[
        <String>['<em>\n\n', '>[!TIP]\n\n', 'p', '\n\n', '<u>a</u>'],
        <String>['<em', '>]\n><p>\n', '#\n', '\n', '<u>a</u>'],
      ]) {
        _expectSameWithRunsEnded(const MarkdownBudgets(), chunks);
      }
    });

    // An alert the fold writes as a blockquote starts it with a paragraph for
    // its marker line, which takes an id of its own.
    // Mutation: drop the `_addsNoId = false` for an [AlertNode] in
    // `_HtmlFoldWalk._enter` (red: the run takes more ids than the walk said
    // it would).
    test('an alert under an open <b> takes an id of its own', () {
      for (final String alert in const <String>[
        '>[!TIP]\n>\n>a',
        '>[!TIP]\n>- a\n',
      ]) {
        _expectSameWithRunsEnded(const MarkdownBudgets(), <String>[
          '<b>\n\n',
          'x\n\n',
          alert,
          '\n\nw',
        ]);
      }
    });

    // The line feed after a paragraph that leaves a <code> open opens it
    // again outside the paragraph, where the line feed is text that takes a
    // paragraph with an id of its own.
    // Mutation: drop `!_reconstructsAfterLastMarker()` from what
    // `HtmlTreeBuilder.leafStandsWhole` answers (red: the run takes more ids
    // than the walk said it would).
    test('a paragraph under an open <b> that leaves a <code> open takes one '
        'more id', () {
      for (final String end in const <String>['', '\n']) {
        _expectSameWithRunsEnded(const MarkdownBudgets(), <String>[
          '<b>\n\n',
          'x\n\n',
          'x <code>y$end',
          '\n\nw',
        ]);
      }
    });

    // A heading or another element with an id of its own takes one more id
    // where the run ends, whichever block writes it: an HTML block, or a
    // block whose raw tags split it. The outline of a full parse can leave
    // out a heading written inside a paragraph, so the outlines are compared
    // between the two streams alone.
    // Mutations, both where a leaf is fed: drop `!isHtml` (red: the `<h2>`
    // blocks), or drop `leafStandsWhole` (red: the blocks an `<h2>` splits).
    test('a stream that opens an element with an id under an open <b> goes on '
        'as a full parse', () {
      for (final String block in const <String>[
        '<h2>t</h2>\n\n',
        '> <h2>t</h2>\n\n',
        'a <h2>t</h2> b\n\n',
        '- a <h2>t</h2> b\n\n',
        '> a <h2>t</h2> b\n\n',
        '- a <h2>t\n- b\n\n',
        '| <h2>a | b |\n|-|-|\n| c | d |\n\n',
      ]) {
        _expectSameWithRunsEnded(const MarkdownBudgets(), <String>[
          '<b>\n\n',
          'x\n\n',
          'y\n\n',
          block,
          'c\n\n',
          '# h\n\n',
          'd\n',
        ], fromParse: anyOf(isEmpty, 'outline'));
      }
    });

    test('a definition-free stream led by a stray <b> parses work linear in '
        'its length', () {
      // At 200 equal chunks, a `<b>` that never settles keeps the whole
      // document in the tail, so the stream parses about 100 times its
      // length; settled, each chunk parses about the open tail only. Under
      // resolveHtml the `<b>` takes in every later block, so they stay in
      // the tail with it.
      for (final MarkdownOptions options in <MarkdownOptions>[
        const MarkdownOptions.extended(),
      ]) {
        final String one = '<b>\n\n${_definitionFreeBody(40)}';
        final String ten = '<b>\n\n${_definitionFreeBody(400)}';
        final int oneUnits = _tailParseUnits(options, one, 200);
        final int tenUnits = _tailParseUnits(options, ten, 200);
        expect(
          oneUnits,
          lessThan(4 * one.length),
          reason: 'one-fold: $oneUnits units for ${one.length}',
        );
        expect(
          tenUnits,
          lessThan(4 * ten.length),
          reason: 'ten-fold: $tenUnits units for ${ten.length}',
        );
      }
    });
  });
}
