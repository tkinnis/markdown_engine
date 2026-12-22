import 'package:markdown_engine/markdown_engine.dart';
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
