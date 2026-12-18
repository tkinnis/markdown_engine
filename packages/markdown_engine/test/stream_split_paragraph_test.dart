// Under `resolveHtml` a paragraph splits into several blocks at each raw
// block element it holds, so a tail parse's result can hold more blocks
// than the raw blocks it parsed. A streamed document reads each block's
// budget use through the raw block it came from, settles only where a raw
// block ends, and equals a full parse after every append and at finish.
//
// Each test names the mutation that fails it.
import 'package:markdown_engine/markdown_engine.dart';
import 'package:test/test.dart';

String _kinds(MarkdownDocument d) =>
    d.blocks.map((MarkdownBlockNode b) => b.runtimeType.toString()).join(',');

String _spans(MarkdownDocument d) => d.blocks
    .map((MarkdownBlockNode b) => '${b.span.startOffset}-${b.span.endOffset}')
    .join(',');

List<String> _chunks(String source, int size) => <String>[
  for (int i = 0; i < source.length; i += size)
    source.substring(i, i + size < source.length ? i + size : source.length),
];

String _name(String s) => s.replaceAll('\n', r'\n');

MarkdownEngine _github({int maxBlocks = MarkdownBudgets.defaultMaxBlocks}) =>
    MarkdownEngine(
      defaultOptions: MarkdownOptions.github(
        budgets: MarkdownBudgets(maxBlocks: maxBlocks),
      ),
    );

void _expectEqualsFull(MarkdownDocument d, MarkdownDocument full, String why) {
  expect(d.blocks.length, full.blocks.length, reason: '$why: block count');
  expect(d.omittedRest, full.omittedRest, reason: '$why: omitted rest');
  expect(_kinds(d), _kinds(full), reason: why);
  expect(_spans(d), _spans(full), reason: why);
  expect(d.toHtml(), full.toHtml(), reason: why);
}

void main() {
  group('a streamed paragraph that splits at raw block elements', () {
    // The paragraph splits into 81 blocks, more than the block parser's
    // per-raw-block use holds room for. Mutation: read a block's use at its
    // index in the result rather than at its raw block's (finish throws a
    // RangeError).
    test('finish after a paragraph split into many blocks', () {
      final MarkdownEngine engine = _github();
      final String source = 'Lead\n\np ${'w <div>d</div> ' * 40}end\n';
      final StreamingMarkdownController c = StreamingMarkdownController(
        engine: engine,
      );
      c.append(source);
      final MarkdownDocument finished = c.finish();
      final MarkdownDocument full = engine.parse(source);
      expect(full.blocks.length, greaterThan(80));
      _expectEqualsFull(finished, full, 'finish');
    });

    // `<hgroup>` on a paragraph's continuation line does not start an HTML
    // block, so the paragraph's first block ends at a line end inside the
    // raw paragraph: no cut may settle there, and the blocks after the
    // paragraph count the blocks it opened, which a maxBlocks cut reads.
    // Mutations: read a block's use at its index in the result rather than
    // at its raw block's (the omitted rests and block counts after the
    // paragraph redden); settle at a block that does not end its raw block
    // (the snapshots inside the paragraph redden).
    const List<String> sources = <String>[
      'Lead\n\na\n<hgroup>b</hgroup>\nc\n<hgroup>d</hgroup>\ne\n\nq\n\nr\n\ns\n',
      'Lead\n\np w <div>d</div> w <div>e</div> end\n\nq\n\nr\n\ns\n\nt\n',
      '# H <div>x</div> y\n\na\n<hgroup>b</hgroup>\nc\n\nq\n\nr\n',
    ];
    for (final String source in sources) {
      for (final int maxBlocks in <int>[2, 3, 4, 5, 6, 8, 10, 100]) {
        for (final int size in <int>[1, 3, 7]) {
          test('${_name(source)} under maxBlocks $maxBlocks in chunks of '
              '$size', () {
            final MarkdownEngine engine = _github(maxBlocks: maxBlocks);
            final StreamingMarkdownController c = StreamingMarkdownController(
              engine: engine,
            );
            final List<String> chunks = _chunks(source, size);
            for (int i = 0; i < chunks.length; i++) {
              final MarkdownDocument d = c.append(chunks[i]);
              _expectEqualsFull(
                d,
                engine.parse(c.buffer),
                'append #$i at ${_name(c.buffer)}',
              );
            }
            _expectEqualsFull(c.finish(), engine.parse(c.buffer), 'finish');
          });
        }
      }
    }
  });
  group('an open list whose looseness its frozen items set', () {
    // Under `resolveHtml` a loose item's paragraph splits at a block
    // element and a tight item's does not, so an item resolves with the
    // looseness of the whole list. A stream freezes an open list's leading
    // items and parses only the items after them, so either side can make
    // the list loose: a blank line among the frozen items, or one among
    // the later items after an item that holds a tag froze. A block budget
    // that leaves out the item after the blank line makes the list tight
    // again. Mutation: resolve the items after the frozen ones, or keep the
    // frozen ones, with the looseness of their own part of the list.
    const List<(String, int)> sources = <(String, int)>[
      ('- a\n\n- b <div>x</div> c\n', MarkdownBudgets.defaultMaxBlocks),
      ('1. a\n\n2. b <div>x</div> c\n', MarkdownBudgets.defaultMaxBlocks),
      ('- a\n- b\n\n- c <div>x</div> d\n', MarkdownBudgets.defaultMaxBlocks),
      ('- a\n\n  more\n- c <div>x</div> d\n', MarkdownBudgets.defaultMaxBlocks),
      (
        '- a <div>x</div> b\n- c\n- d\n\n- e\n',
        MarkdownBudgets.defaultMaxBlocks,
      ),
      (
        '- a <div>x</div> b\n- c\n\n- d <div>y</div> e\n- f\n',
        MarkdownBudgets.defaultMaxBlocks,
      ),
      (
        '- a\n- b <div>x</div> c\n- d\n- e\n\n- f\n- g\n',
        MarkdownBudgets.defaultMaxBlocks,
      ),
      ('- a\n- b <div>x</div> c\n- d\n\n- e f\n', 8),
    ];
    for (final (String source, int maxBlocks) in sources) {
      for (final int size in <int>[1, 3, 7, 1 << 20]) {
        test('${_name(source)} under maxBlocks $maxBlocks in chunks of '
            '$size', () {
          final MarkdownEngine engine = _github(maxBlocks: maxBlocks);
          final StreamingMarkdownController c = StreamingMarkdownController(
            engine: engine,
          );
          final List<String> chunks = _chunks(source, size);
          for (int i = 0; i < chunks.length; i++) {
            final MarkdownDocument d = c.append(chunks[i]);
            _expectEqualsFull(
              d,
              engine.parse(c.buffer),
              'append #$i at ${_name(c.buffer)}',
            );
          }
          _expectEqualsFull(c.finish(), engine.parse(c.buffer), 'finish');
        });
      }
    }
  });
}
