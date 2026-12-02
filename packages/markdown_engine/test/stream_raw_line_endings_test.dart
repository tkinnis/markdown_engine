import 'package:markdown_engine/markdown_engine.dart';
import 'package:markdown_engine/src/block_parser.dart'
    show normalizeMarkdownSource;
import 'package:markdown_engine/src/streaming.dart'
    show debugStreamingNormalizedText;
import 'package:test/test.dart';

/// Whether the raw text ends in a carriage return is a fact about the raw
/// buffer. A line feed that starts the next append completes that CR LF
/// pair whichever call wrote the carriage return: `append`, or
/// `replaceText` with or without a retained settled prefix.

String _esc(String s) => s.replaceAll('\r', r'\r').replaceAll('\n', r'\n');

String _spans(MarkdownDocument d) => <String>[
  for (final MarkdownBlockNode b in d.blocks)
    '${b.span.startOffset}-${b.span.endOffset}:'
        '${b.span.startLine}-${b.span.endLine}',
].join(',');

String _outline(MarkdownDocument d) => <String>[
  for (final MarkdownOutlineItem o in d.outline)
    '${o.level}:${o.text}#${o.slug}@${o.line}:${o.span.startOffset}',
].join(',');

void _expectSame(MarkdownDocument s, MarkdownDocument full, String why) {
  expect(s.toHtml(), full.toHtml(), reason: why);
  expect(s.toPlainText(), full.toPlainText(), reason: why);
  expect(_outline(s), _outline(full), reason: why);
  expect(_spans(s), _spans(full), reason: why);
}

/// M1: the published source is the raw buffer, and the controller's
/// normalized text (settled prefix plus tail) is the buffer's normalized
/// text on every route that keeps one.
void expectStreamM1(StreamingMarkdownController c, String why) {
  expect(c.document.source, c.buffer, reason: '$why: source');
  final String? norm = debugStreamingNormalizedText(c);
  if (norm != null) {
    expect(
      _esc(norm),
      _esc(normalizeMarkdownSource(c.buffer)),
      reason: '$why: normalized text',
    );
  }
}

const List<String> _texts = <String>[
  'a\r\nb',
  '# T\r\n\r\np1\r\n\r\np2\r\nmore\r\n\r\n## U\r\n',
  '```\r\nx\r\ny\r\nz\r\n```\r\n\r\nend',
  '| a | b |\r\n|---|---|\r\n| 1 | 2 |\r\n| 3 | 4 |\r\n\r\npara',
  '- one\r\n- two\r\n\r\n> quote\r\nlazy\r\n',
  'mixed\rbare\r\ncrlf\nlf\r\n\r\n# H\r',
];

void main() {
  const MarkdownEngine engine = MarkdownEngine(
    defaultOptions: MarkdownOptions.gfm(),
  );

  test('a replaced text that ends in a carriage return pairs it with a line '
      'feed that starts the next append', () {
    for (final String text in _texts) {
      final MarkdownDocument full = engine.parse(text);
      for (int cut = 1; cut < text.length; cut++) {
        if (text.codeUnitAt(cut - 1) != 0x0D || text.codeUnitAt(cut) != 0x0A) {
          continue;
        }
        for (final int split in <int>[0, 1, 2]) {
          for (final bool finishFirst in <bool>[false, true]) {
            for (final int streamedTo in <int>[cut, cut - 1, 0]) {
              final String why =
                  'text=${_esc(text)} cut=$cut split=$split '
                  'finishFirst=$finishFirst streamedTo=$streamedTo';
              final StreamingMarkdownController c = StreamingMarkdownController(
                engine: engine,
              );
              // Stream some of the replaced text first, so a settled prefix
              // is kept, ending in the same carriage return or before it.
              for (int i = 0; i < streamedTo; i += 3) {
                c.append(
                  text.substring(i, i + 3 < streamedTo ? i + 3 : streamedTo),
                );
                expectStreamM1(c, '$why append');
              }
              c.replaceText(text.substring(0, cut));
              expectStreamM1(c, '$why replaceText');
              if (finishFirst) {
                c.finish();
                expectStreamM1(c, '$why finish');
              }
              final String rest = text.substring(cut);
              final List<String> chunks = switch (split) {
                0 => <String>[rest],
                1 => <String>[for (int i = 0; i < rest.length; i++) rest[i]],
                _ => <String>['\n', if (rest.length > 1) rest.substring(1)],
              };
              for (final String chunk in chunks) {
                c.append(chunk);
                expectStreamM1(c, '$why append rest');
                _expectSame(c.currentDocument, engine.parse(c.buffer), why);
              }
              _expectSame(c.finish(), full, why);
              expectStreamM1(c, '$why final finish');
            }
          }
        }
      }
    }
  });

  test('a carriage return that ended the text before reset or replaceText '
      'does not pair with a line feed after it', () {
    for (final String next in <String>[
      '\nb',
      '\n',
      '\n# H\n',
      '\n# H\n\npara\n\nmore',
    ]) {
      final StreamingMarkdownController c = StreamingMarkdownController(
        engine: engine,
      );
      c.append('a\r');
      c.reset();
      c.append(next);
      expectStreamM1(c, 'reset then ${_esc(next)}');
      _expectSame(c.currentDocument, engine.parse(next), 'reset then $next');
      _expectSame(c.finish(), engine.parse(next), 'reset then $next');
      c.reset();
      c.append('x\n\ny\r');
      c.replaceText('x\n\ny');
      c.append(next);
      expectStreamM1(c, 'replace then ${_esc(next)}');
      _expectSame(c.finish(), engine.parse('x\n\ny$next'), 'replace $next');
    }
  });

  group(
    'a replaced text ending in CR followed by a chunk starting with LF',
    () {
      const MarkdownEngine defaults = MarkdownEngine();

      MarkdownDocument run(List<Object> calls) {
        final StreamingMarkdownController c = StreamingMarkdownController(
          engine: defaults,
        );
        for (final Object call in calls) {
          if (call is String) {
            c.append(call);
          } else {
            c.replaceText((call as List<String>).single);
          }
          expectStreamM1(c, calls.toString());
        }
        final MarkdownDocument done = c.finish();
        expectStreamM1(c, '$calls finish');
        return done;
      }

      test('keeps the block spans of a full parse after a blank-line join', () {
        final MarkdownDocument s = run(<Object>[
          <String>['a\r'],
          '\n\nb\n',
        ]);
        final MarkdownDocument full = defaults.parse('a\r\n\nb\n');
        expect(_spans(s), '0-2:1-1,3-5:3-3');
        _expectSame(s, full, 'a\\r then \\n\\nb');
      });

      test('joins a paragraph line after a kept settled prefix', () {
        final MarkdownDocument s = run(<Object>[
          '# h\n\npara\n\n',
          <String>['# h\n\nnew\r'],
          '\nmore\n',
        ]);
        expect(s.toHtml(), contains('<p>new\nmore</p>'));
        _expectSame(s, defaults.parse('# h\n\nnew\r\nmore\n'), 'paragraph');
      });

      test('adds no blank line to an open fence', () {
        final MarkdownDocument s = run(<Object>[
          '# h\n\n',
          <String>['# h\n\n```\r'],
          '\nx\n```\n',
        ]);
        _expectSame(s, defaults.parse('# h\n\n```\r\nx\n```\n'), 'fence');
      });

      test('keeps a list tight', () {
        final MarkdownDocument s = run(<Object>[
          '# h\n\n- a\n',
          <String>['# h\n\n- a\r'],
          '\n- b\n',
        ]);
        expect(s.toHtml(), contains('<li>a</li>'));
        _expectSame(s, defaults.parse('# h\n\n- a\r\n- b\n'), 'list');
      });
    },
  );
}
