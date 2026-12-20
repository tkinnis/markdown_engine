// Under `resolveHtml` a tag can resolve into blocks: a paragraph splits at
// a raw block element, and a list item or table cell holds the blocks its
// HTML opens. The streaming append paths that resolve a line's inline text
// alone cannot build those blocks, so a stream whose open line holds `<`
// takes the tail parse, and every snapshot equals a full parse of the
// buffer.
//
// Each test names the mutation that fails it.
import 'package:markdown_engine/markdown_engine.dart';
import 'package:markdown_engine/src/streaming.dart'
    show
        debugResetStreamingCounters,
        debugStreamingFastInlineAppends,
        debugStreamingTailParses;
import 'package:test/test.dart';

String _kinds(MarkdownDocument d) =>
    d.blocks.map((MarkdownBlockNode b) => b.runtimeType.toString()).join(',');

List<String> _chunks(String source, int size) => <String>[
  for (int i = 0; i < source.length; i += size)
    source.substring(i, i + size < source.length ? i + size : source.length),
];

String _name(String s) => s.replaceAll('\n', r'\n');

/// Streams [chunks] under [engine], expecting every snapshot and the
/// finished document to equal the full parse of the buffer.
void _expectSnapshotsEqualFull(
  MarkdownEngine engine,
  List<String> chunks,
  String why,
) {
  final StreamingMarkdownController c = StreamingMarkdownController(
    engine: engine,
  );
  void check(MarkdownDocument d, String at) {
    final MarkdownDocument full = engine.parse(c.buffer);
    final String reason = '$why at ${_name(c.buffer)} ($at)';
    expect(_kinds(d), _kinds(full), reason: reason);
    expect(d.toHtml(), full.toHtml(), reason: reason);
  }

  for (int i = 0; i < chunks.length; i++) {
    check(c.append(chunks[i]), 'append #$i');
  }
  check(c.finish(), 'finish');
}

void main() {
  final MarkdownEngine github = MarkdownEngine(
    defaultOptions: MarkdownOptions.github(),
  );

  group('inline append paths under resolveHtml', () {
    // A block element completed on the open line splits a paragraph, a
    // block quote's paragraph and a list item's paragraph, and a table
    // cell holds it. Mutation: let the append paths take a line whose
    // earlier text holds `<` (the character and three-character streams
    // redden: the `>` that completes the tag arrives alone).
    const List<String> sources = <String>[
      'p w <div>d</div> w end',
      'Lead\n\np w <div>d</div> w end\n\nq\n',
      '> q w <div>d</div> e',
      '- a\n- l w <div>d</div> e',
      '| a | b |\n| - | - |\n| x <div>d</div> | y |\n| z | w <div>e',
    ];
    for (final String source in sources) {
      for (final int size in <int>[1, 3, 7]) {
        test('${_name(source)} in chunks of $size', () {
          _expectSnapshotsEqualFull(
            github,
            _chunks(source, size),
            'size $size',
          );
        });
      }
    }

    // Each open line takes the append path before the chunk that holds a
    // whole tag arrives. Mutation: let the append paths take a chunk that
    // holds `<` (every case reddens: the chunk's `<div>` stays text).
    for (final String prefix in <String>[
      'p w ',
      '> q w ',
      '- a\n- l w ',
      '| a | b |\n| - | - |\n| x ',
    ]) {
      test('${_name(prefix)} then a whole tag', () {
        final StreamingMarkdownController c = StreamingMarkdownController(
          engine: github,
        );
        for (int i = 0; i < prefix.length; i++) {
          c.append(prefix[i]);
        }
        final MarkdownDocument d = c.append('<div>d</div> e');
        final MarkdownDocument full = github.parse(c.buffer);
        expect(_kinds(d), _kinds(full));
        expect(d.toHtml(), full.toHtml());
      });
    }

    // A line without `<` keeps the append path under resolveHtml, and a
    // line with one keeps it without resolveHtml. Mutation: take the tail
    // parse for every inline append (both counts redden).
    test('the append path keeps lines it can resolve', () {
      for (final (MarkdownEngine engine, String line)
          in <(MarkdownEngine, String)>[
            (github, 'plain words'),
            (MarkdownEngine(), 'a <div>d</div> b'),
          ]) {
        final StreamingMarkdownController c = StreamingMarkdownController(
          engine: engine,
        );
        c.append('p ');
        debugResetStreamingCounters();
        for (int i = 0; i < line.length; i++) {
          c.append(line[i]);
        }
        expect(debugStreamingTailParses, 0, reason: line);
        expect(c.document.toHtml(), engine.parse(c.buffer).toHtml());
      }
    });
  });
  group('the document stream', () {
    final MarkdownEngine githubComment = MarkdownEngine(
      defaultOptions: MarkdownOptions.githubComment(),
    );

    // Mutation: let the fast append path take a chunk with no `<` while
    // the open line holds one (check only the chunk for `<`).
    test('a `<` in the open line keeps every later chunk on the tail '
        'parse', () {
      for (final MarkdownEngine engine in <MarkdownEngine>[
        github,
        githubComment,
      ]) {
        for (final String open in <String>[
          'Para <',
          'Para <b>x',
          '| a<ul><li>x</li>',
        ]) {
          debugResetStreamingCounters();
          _expectSnapshotsEqualFull(engine, <String>[
            open,
            ' more',
            ' text',
          ], 'open line $open');
          expect(debugStreamingFastInlineAppends, 0, reason: open);
        }
      }
    });

    // Mutation: freeze list items that hold raw HTML.
    test('a list whose first item leaves a <b> open, fed item by item, '
        'equals a full parse', () {
      for (final MarkdownEngine engine in <MarkdownEngine>[
        github,
        githubComment,
      ]) {
        _expectSnapshotsEqualFull(engine, <String>[
          '- <b>x\n',
          '- y\n',
          '- z\n',
          '\nAfter list.\n',
        ], 'open b in an item');
      }
    });

    // The first chunk ends in a block that may still become an HTML block
    // joining the first span's text, or a definition between the spans:
    // the snapshot after the settled first block still holds that pending
    // text, so no node settles until the next block decides the join.
    // Mutation: judge closure on the fold of the tail rather than of the
    // settled input (red: the first span's node settles before the join).
    test('blocks that join across a blank line wait until the join is '
        'decided', () {
      for (final MarkdownEngine engine in <MarkdownEngine>[
        github,
        githubComment,
      ]) {
        for (final (String why, List<String> chunks)
            in <(String, List<String>)>[
              (
                'span join',
                <String>['<span>\na</span>\n\n<span', '>\nb</span>\n'],
              ),
              (
                'definition join',
                <String>[
                  '<span>\na</span>\n\n[ref',
                  ']: /x\n\n<span>\nb</span>\n',
                ],
              ),
            ]) {
          final StreamingMarkdownController c = StreamingMarkdownController(
            engine: engine,
          );
          c.append(chunks[0]);
          expect(c.settledPrefixBlockCount, 0, reason: why);
          _expectSnapshotsEqualFull(engine, chunks, why);
        }
        _expectSnapshotsEqualFull(engine, <String>[
          '<div align="center">\n\n',
          'one\n\n',
          'two\n\n',
          '</div>\n\nafter\n',
        ], 'div across blank lines');
      }
    });
  });
}
