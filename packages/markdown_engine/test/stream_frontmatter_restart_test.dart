import 'package:markdown_engine/markdown_engine.dart';
import 'package:markdown_engine/src/block_parser.dart'
    show normalizeMarkdownSource;
import 'package:markdown_engine/src/document.dart';
import 'package:markdown_engine/src/resumable_boundaries.dart'
    show ResumableBoundaryTable;
import 'package:markdown_engine/src/streaming.dart';
import 'package:test/test.dart';

import 'support/streamed_table_oracle.dart';

/// A frontmatter decision covers the whole document and stays open while
/// the opener is unclosed. A stream that kept blocks a parse from the
/// document start settled on such an opener watches every newly terminated
/// line for a closer, and on one parses again from the document start, so
/// the finished document equals a full parse. Every discard of published
/// settled blocks is published first with a settled prefix of 0.

/// A `replaceText` step of a stream.
final class _Replace {
  const _Replace(this.text);
  final String text;
}

/// A `finish` step of a stream.
const Object _finish = #finish;

const MarkdownEngine _default = MarkdownEngine();
const MarkdownEngine _extended = MarkdownEngine(
  defaultOptions: MarkdownOptions.extended(sanitizeHtml: true),
);
const MarkdownEngine _gfm = MarkdownEngine(
  defaultOptions: MarkdownOptions.gfm(),
);

String _kinds(MarkdownDocument d) =>
    d.blocks.map((MarkdownBlockNode b) => b.runtimeType.toString()).join(',');

String _outlineKey(MarkdownDocument d) => d.outline
    .map(
      (MarkdownOutlineItem o) =>
          '${o.level}:${o.text}#${o.slug}@${o.line}:${o.span.startOffset}',
    )
    .join('|');

/// The finished-stream rule: [s] equals the full parse [full].
void _expectEqualsFull(MarkdownDocument s, MarkdownDocument full, String why) {
  expect(_kinds(s), _kinds(full), reason: why);
  expect(s.toHtml(), full.toHtml(), reason: why);
  expect(s.toPlainText(), full.toPlainText(), reason: why);
  expect(_outlineKey(s), _outlineKey(full), reason: why);
  expect(blockSpans(s), blockSpans(full), reason: why);
  expect(s.frontmatter == null, full.frontmatter == null, reason: why);
  expect(s.frontmatter?.raw, full.frontmatter?.raw, reason: why);
  expect(s.source, full.source, reason: why);
}

/// M2: a snapshot's frontmatter and first block match a full parse.
void _expectFrontmatterSettled(
  MarkdownDocument s,
  MarkdownDocument full,
  String why,
) {
  expect(s.frontmatter?.raw, full.frontmatter?.raw, reason: why);
  expect(s.blocks.first.runtimeType, full.blocks.first.runtimeType);
  expect(
    blockSpans(s).split(',').first,
    blockSpans(full).split(',').first,
    reason: why,
  );
}

/// M1 after every call.
void _expectM1(StreamingMarkdownController c, String why) {
  expect(c.document.source, c.buffer, reason: '$why: source');
  final String? norm = debugStreamingNormalizedText(c);
  if (norm != null) {
    expect(
      escapeForReport(norm),
      escapeForReport(normalizeMarkdownSource(c.buffer)),
      reason: '$why: normalized text',
    );
  }
}

/// Runs [steps] on a new controller, checking M1 after each, and returns
/// the controller with the document after every step.
(StreamingMarkdownController, List<MarkdownDocument>) _run(
  MarkdownEngine e,
  List<Object> steps,
) {
  final StreamingMarkdownController c = StreamingMarkdownController(engine: e);
  final List<MarkdownDocument> docs = <MarkdownDocument>[];
  for (final Object step in steps) {
    if (step is String) {
      c.append(step);
    } else if (step is _Replace) {
      c.replaceText(step.text);
    } else {
      c.finish();
    }
    _expectM1(c, '$step');
    docs.add(c.document);
  }
  return (c, docs);
}

String _describe(List<Object> steps) => steps
    .map(
      (Object s) => s is String
          ? escapeForReport(s)
          : s is _Replace
          ? 'replaceText(${escapeForReport(s.text)})'
          : 'finish()',
    )
    .join(' | ');

/// [chunks] with every LF written as [ending].
List<String> _withEnding(List<String> chunks, String ending) => <String>[
  for (final String c in chunks) c.replaceAll('\n', ending),
];

/// The CRLF form of [chunks] with the line ending after the first line
/// equal to [closer] (past the first line) split between its CR and LF.
List<String> _crlfSplitAfter(List<String> chunks, String closer) {
  final List<String> crlf = _withEnding(chunks, '\r\n');
  final String text = crlf.join();
  final int lineStart = text.indexOf('\r\n$closer\r\n') + 2;
  if (lineStart < 2) {
    return crlf;
  }
  final int cut = lineStart + closer.length + 1;
  final List<int> cuts = <int>[];
  int pos = 0;
  for (final String c in crlf) {
    pos += c.length;
    cuts.add(pos);
  }
  cuts
    ..add(cut)
    ..sort();
  final List<String> out = <String>[];
  int from = 0;
  for (final int to in cuts.toSet()) {
    if (to > from) {
      out.add(text.substring(from, to));
      from = to;
    }
  }
  return out;
}

/// The index of the first chunk after which the line holding [closer]
/// (past the first line) has its line ending, or -1 when it never does.
int _closerChunk(List<String> chunks, String closer) {
  final String text = chunks.join();
  final String norm = normalizeMarkdownSource(text);
  final int at = norm.indexOf('\n$closer\n');
  if (at < 0) {
    return -1;
  }
  // The raw offset of the line ending: count raw code units up to the
  // normalized position, CR LF pairs counting as one.
  final int target = at + 1 + closer.length;
  int raw = 0;
  int n = 0;
  while (n < target) {
    if (text.codeUnitAt(raw) == 0x0D &&
        raw + 1 < text.length &&
        text.codeUnitAt(raw + 1) == 0x0A) {
      raw += 2;
    } else {
      raw++;
    }
    n++;
  }
  int end = 0;
  for (int i = 0; i < chunks.length; i++) {
    end += chunks[i].length;
    if (end > raw) {
      return i;
    }
  }
  return -1;
}

/// The line-ending forms a restart case runs in: LF, CRLF, bare CR, and
/// CRLF with the closer line's CR and LF in different chunks.
Map<String, List<String>> _forms(List<String> chunks, String closer) =>
    <String, List<String>>{
      'lf': chunks,
      'crlf': _withEnding(chunks, '\r\n'),
      'cr': _withEnding(chunks, '\r'),
      'crlf-split': _crlfSplitAfter(chunks, closer),
    };

/// Streams each line-ending form of [chunks], checks the snapshot after
/// the chunk that terminates the closer line (M2) and the finished
/// document (the finished-stream rule), and expects exactly one restart.
void _expectRestartCase(
  String name,
  List<String> chunks, {
  String closer = '+++',
  MarkdownEngine engine = _default,
  bool checkNormalizedCache = false,
}) {
  _forms(chunks, closer).forEach((String form, List<String> formChunks) {
    final String why = '$name/$form: ${_describe(formChunks)}';
    debugResetStreamingCounters();
    final (StreamingMarkdownController c, List<MarkdownDocument> docs) = _run(
      engine,
      formChunks,
    );
    final int closerAt = _closerChunk(formChunks, closer);
    if (closerAt >= 0) {
      final String prefix = formChunks.sublist(0, closerAt + 1).join();
      _expectFrontmatterSettled(docs[closerAt], engine.parse(prefix), why);
    }
    final MarkdownDocument finished = c.finish();
    final MarkdownDocument full = engine.parse(c.buffer);
    _expectEqualsFull(finished, full, why);
    expect(finished.frontmatter, isNotNull, reason: why);
    expect(debugStreamingRestarts, 1, reason: '$why: restarts');
    if (checkNormalizedCache) {
      final String? cache = cachedNormalizedSource(finished);
      if (cache != null) {
        expect(
          escapeForReport(cache),
          escapeForReport(cachedNormalizedSource(full) ?? ''),
          reason: '$why: cached normalized source',
        );
      }
    }
  });
}

/// Records, at every notification of [c], the settled prefix, the block
/// count, the document, and the settled and active block counts.
List<(int, int, MarkdownDocument, int, int)> _listen(
  StreamingMarkdownController c,
) {
  final List<(int, int, MarkdownDocument, int, int)> seen =
      <(int, int, MarkdownDocument, int, int)>[];
  c.addListener(() {
    seen.add((
      c.settledPrefixBlockCount,
      c.document.blocks.length,
      c.document,
      c.settledBlocks.length,
      c.activeBlocks.length,
    ));
  });
  return seen;
}

void main() {
  test('asserts are on, so the debug counters count', () {
    bool on = false;
    assert(on = true);
    expect(on, isTrue);
  });

  group(
    'a `---` followed by a blank line opens no frontmatter in a stream',
    () {
      final Map<String, (MarkdownEngine, List<Object>)> cases =
          <String, (MarkdownEngine, List<Object>)>{
            'yaml-blank-after-opener': (
              _default,
              <Object>['---\n\ntitle: x\n', '---\n\nbody\n'],
            ),
            'yaml-one-chunk': (
              _default,
              <Object>['---\n\ntitle: x\n---\n\nbody\n'],
            ),
            'llm-rule-separators': (
              _default,
              <Object>[
                '---\n\n',
                '## Summary\n\n',
                'Some text.\n\n',
                '---\n\n',
                '## Details\n\nMore.\n',
              ],
            ),
            'yaml-dots-closer': (
              _default,
              <Object>['---\n\nintro\n\n', 'more\n...\n\nbody\n'],
            ),
            'extended': (
              _extended,
              <Object>['---\n\ntitle: x\n', '---\n\nbody\n'],
            ),
            'closer-inside-fence-fast-code': (
              _default,
              <Object>[
                '---\n\nintro\n\n',
                '```yaml\n',
                'a: 1\n',
                '---\n',
                'b: 2\n',
                '```\n\nafter\n',
              ],
            ),
            'dots-closer-fast-para': (
              _default,
              <Object>['---\n\nintro\n\n..', '.', '\n\nbody\n'],
            ),
            'closer-last-line-unterminated': (
              _default,
              <Object>['---\n\nintro\n\n', 'more\n---'],
            ),
            'replaceText-retained-prefix': (
              _default,
              <Object>[
                '---\n\nintro\n\nmore\n',
                const _Replace('---\n\nintro\n\nmore\n---\n\nbody\n'),
              ],
            ),
            'reopened-by-extension': (
              _default,
              <Object>['---\n\n...', 'and then\n\nbody\n'],
            ),
            'gfm': (_gfm, <Object>['---\n\ntitle: x\n', '---\n\nbody\n']),
          };
      cases.forEach((String name, (MarkdownEngine, List<Object>) c) {
        test(name, () {
          final (MarkdownEngine e, List<Object> steps) = c;
          debugResetStreamingCounters();
          final (StreamingMarkdownController ctrl, _) = _run(e, steps);
          final MarkdownDocument finished = ctrl.finish();
          final MarkdownDocument full = e.parse(ctrl.buffer);
          final String why = '$name: ${_describe(steps)}';
          _expectEqualsFull(finished, full, why);
          expect(finished.frontmatter, isNull, reason: why);
          expect(debugStreamingRestarts, 0, reason: why);
          final bool replaced = steps.any((Object s) => s is _Replace);
          final ResumableBoundaryTable? table = cachedResumableBoundaries(
            finished,
          );
          if (replaced) {
            expect(table, isNull, reason: why);
          } else {
            expect(table, isNotNull, reason: why);
            expect(
              recordDiff(
                boundaryRecords(table),
                boundaryRecords(cachedResumableBoundaries(full)),
              ),
              isEmpty,
              reason: why,
            );
          }
        });
      });
    },
  );

  group('openers that settle nothing before their closer', () {
    for (final List<String> chunks in <List<String>>[
      <String>['---\na: 1\n---', 'x\n'],
      <String>['---\ntitle: x', '\n---\n\nbody\n'],
    ]) {
      test(_describe(chunks), () {
        debugResetStreamingCounters();
        final StreamingMarkdownController c = StreamingMarkdownController();
        for (final String chunk in chunks) {
          // Nothing settles before the chunk that holds the closer.
          expect(c.settledBlockCount, 0, reason: escapeForReport(chunk));
          c.append(chunk);
          _expectM1(c, chunk);
        }
        _expectEqualsFull(
          c.finish(),
          _default.parse(c.buffer),
          _describe(chunks),
        );
        expect(debugStreamingRestarts, 0);
      });
    }
  });

  group('a closer after settled blocks restarts at the document start', () {
    test('yaml-multi-block-openers-settle-and-restart-on-closer', () {
      for (final (String name, List<String> chunks, String closer)
          in <(String, List<String>, String)>[
            (
              'yaml-no-blank',
              <String>['---\ntitle: x\n\ntags: y\n', '---\n\nbody\n'],
              '---',
            ),
            (
              'yaml-twin-title',
              <String>['---\ntitle: x\n\nmore\n\n', '---\n\nbody\n'],
              '---',
            ),
            (
              'yaml-twin-dots',
              <String>['---\na\n\nintro\n\n', 'more\n...\n\nbody\n'],
              '...',
            ),
          ]) {
        _expectRestartCase(name, chunks, closer: closer);
        final StreamingMarkdownController c = StreamingMarkdownController();
        c.append(chunks.first);
        expect(c.settledBlockCount, greaterThanOrEqualTo(2), reason: name);
        final List<(int, int, MarkdownDocument, int, int)> seen = _listen(c);
        c.append(chunks.last);
        expect(seen.first.$1, 0, reason: name);
        expect(seen.last.$1, greaterThan(0), reason: name);
      }
    });
    test('toml-blank-inside', () {
      _expectRestartCase('toml-blank-inside', <String>[
        '+++\ntitle = "x"\n\n[extra]\nk = 1\n',
        '+++\n\nbody\n',
      ]);
    });

    test('toml-showcase-frontmatter', () {
      const List<String> chunks = <String>[
        '+++\ntitle = "TOML frontmatter"\ndraft = false\n',
        'tags = ["a", "b"]\n\n[owner]\nname = "Test"\n',
        '+++\n\n# TOML frontmatter\n\nA document whose frontmatter is TOML.\n',
      ];
      _expectRestartCase('toml-showcase-frontmatter', chunks);
      final StreamingMarkdownController c = StreamingMarkdownController();
      chunks.forEach(c.append);
      final MarkdownDocument finished = c.finish();
      final MarkdownDocument full = _default.parse(c.buffer);
      expect(finished.frontmatter, full.frontmatter);
      expect(finished.frontmatter!.entries, <String, Object?>{
        'title': 'TOML frontmatter',
        'draft': false,
        'tags': <Object?>['a', 'b'],
        'owner': <String, Object?>{'name': 'Test'},
      });
    });

    test('toml-twin-blank2', () {
      _expectRestartCase('toml-twin-blank2', <String>[
        '+++\n\ntitle = "x"\n',
        '+++\n\nbody\n',
      ], checkNormalizedCache: true);
      final StreamingMarkdownController c = StreamingMarkdownController();
      c
        ..append('+++\n\ntitle = "x"\n')
        ..append('+++\n\nbody\n');
      expect(_kinds(c.finish()), 'FrontmatterNode,ParagraphNode');
      expect(c.document.toHtml(), '<p>body</p>\n');
    });

    test('toml-twin-extended', () {
      _expectRestartCase('toml-twin-extended', <String>[
        '+++\n\ntitle = "x"\n',
        '+++\n\nbody\n',
      ], engine: _extended);
    });

    test('toml-twin-llm', () {
      _expectRestartCase('toml-twin-llm', <String>[
        '+++\n\n',
        '## Summary\n\n',
        'Some text.\n\n',
        '+++\n\n',
        '## Details\n\nMore.\n',
      ]);
    });

    test('toml-twin-closer-unterminated', () {
      _expectRestartCase('toml-twin-closer-unterminated', <String>[
        '+++\nt = 1\n\nintro\n\n',
        'more\n+++',
      ]);
    });

    test('toml-twin-fence-fast-code', () {
      const List<String> chunks = <String>[
        '+++\nt = 1\n\nintro\n\n',
        '```toml\n',
        'a = 1\n',
        '+++\n',
        'b = 2\n',
        '```\n\nafter\n',
      ];
      _expectRestartCase('toml-twin-fence-fast-code', chunks);
      // Without a closer, the chunk at the closer's place is a fast-code
      // append: no tail parse.
      final StreamingMarkdownController c = StreamingMarkdownController();
      for (int i = 0; i < 3; i++) {
        c.append(chunks[i]);
      }
      debugResetStreamingCounters();
      c.append('x\n');
      expect(debugStreamingTailParses, 0);
    });

    test('toml-twin-fast-para', () {
      _expectRestartCase('toml-twin-fast-para', <String>[
        '+++\nt = 1\n\nintro\n\n++',
        '+',
        '\n\nbody\n',
      ], checkNormalizedCache: true);
    });

    test('toml-twin-retained', () {
      for (final String ending in <String>['\n', '\r\n', '\r']) {
        final List<Object> steps = <Object>[
          '+++\nt = 1\n\nintro\n\nmore\n'.replaceAll('\n', ending),
          _Replace(
            '+++\nt = 1\n\nintro\n\nmore\n+++\n\nbody\n'.replaceAll(
              '\n',
              ending,
            ),
          ),
        ];
        debugResetStreamingCounters();
        final (StreamingMarkdownController c, List<MarkdownDocument> docs) =
            _run(_default, steps);
        final String why = _describe(steps);
        expect(c.settledBlockCount, greaterThan(0));
        _expectFrontmatterSettled(docs.last, _default.parse(c.buffer), why);
        _expectEqualsFull(c.finish(), _default.parse(c.buffer), why);
        expect(debugStreamingRestarts, 1, reason: why);
      }
    });

    test('toml-twin-stale: a closer the next chunk un-closes leaves no '
        'frontmatter', () {
      for (final String ending in <String>['\n', '\r\n', '\r']) {
        final List<Object> steps = <Object>[
          '+++\nt = 1\n\nx\n\n+++'.replaceAll('\n', ending),
          'and then\n\nbody\n'.replaceAll('\n', ending),
        ];
        final (StreamingMarkdownController c, List<MarkdownDocument> docs) =
            _run(_default, steps);
        final String why = _describe(steps);
        expect(docs.last.frontmatter, isNull, reason: why);
        final MarkdownDocument finished = c.finish();
        expect(finished.frontmatter, isNull, reason: why);
        _expectEqualsFull(finished, _default.parse(c.buffer), why);
      }
    });

    test('yaml-nbsp-settle: a first line ending in whitespace the block '
        'parser keeps settles a paragraph before the closer', () {
      for (final List<String> chunks in <List<String>>[
        <String>['--- \nk: v\n\nmore\n\n', '---\n\nbody\n'],
        <String>['--- \r\nk: v\r\n\r\nmore\r\n\r\n', '---\r\n\r\nbody\r\n'],
        <String>['--- \nk: v\n\nmore\n\n', '...\n\nbody\n'],
      ]) {
        final String why = _describe(chunks);
        debugResetStreamingCounters();
        final (StreamingMarkdownController c, List<MarkdownDocument> docs) =
            _run(_default, chunks);
        expect(c.settledBlockCount, greaterThan(0), reason: why);
        final MarkdownDocument full = _default.parse(c.buffer);
        expect(_kinds(docs.last), 'FrontmatterNode,ParagraphNode');
        expect(docs.last.frontmatter?.raw, 'k: v\n\nmore\n', reason: why);
        _expectEqualsFull(docs.last, full, why);
        _expectEqualsFull(c.finish(), full, why);
        expect(debugStreamingRestarts, 1, reason: why);
      }
    });

    test('a yaml stale closer: the snapshot after the un-closing chunk has no '
        'frontmatter', () {
      final (StreamingMarkdownController c, List<MarkdownDocument> docs) = _run(
        _default,
        <Object>['---\na\n\n...', 'and then\n\nbody\n'],
      );
      expect(docs.first.frontmatter?.raw, 'a\n');
      expect(docs.last.frontmatter, isNull);
      _expectEqualsFull(c.finish(), _default.parse(c.buffer), 'yaml stale');
    });
  });

  group('replaceText with a retained prefix checks all of its new text', () {
    for (final (String before, String after) in <(String, String)>[
      (
        '+++\n\nintro\n\nmore\nlines\n',
        '+++\n\nintro\n\n+++\n\nbody text here\n',
      ),
      (
        '+++\n\nintro\n\nmore\nlines\nhere\n',
        '+++\n\nintro\n\nmore\n+++\n\nbody text here and more\n',
      ),
    ]) {
      for (final String ending in <String>['\n', '\r\n']) {
        final List<Object> steps = <Object>[
          before.replaceAll('\n', ending),
          _Replace(after.replaceAll('\n', ending)),
        ];
        test(_describe(steps), () {
          final (StreamingMarkdownController c, _) = _run(_default, steps);
          final MarkdownDocument finished = c.finish();
          _expectEqualsFull(finished, _default.parse(c.buffer), '');
          expect(_kinds(finished), 'FrontmatterNode,ParagraphNode');
        });
      }
    }
  });

  group('a discard of published settled blocks is published with a settled '
      'prefix of 0 first', () {
    /// Runs [steps] with a listener and checks that a notification with a
    /// settled prefix of 0 falls between the last one that shows the old
    /// settled blocks and the first one with the frontmatter settled.
    void expectSignal(List<Object> steps) {
      final StreamingMarkdownController c = StreamingMarkdownController();
      final List<(int, int, MarkdownDocument, int, int)> seen = _listen(c);
      for (final Object step in steps) {
        if (step is String) {
          c.append(step);
        } else if (step is _Replace) {
          c.replaceText(step.text);
        } else {
          c.finish();
        }
      }
      final String why = _describe(steps);
      final int settledFm = seen.indexWhere(
        ((int, int, MarkdownDocument, int, int) n) =>
            n.$1 > 0 && n.$3.blocks.first is FrontmatterNode,
      );
      expect(settledFm, greaterThan(0), reason: why);
      final int old = seen.lastIndexWhere(
        ((int, int, MarkdownDocument, int, int) n) => n.$1 > 0,
        settledFm - 1,
      );
      expect(old, greaterThanOrEqualTo(0), reason: '$why: old blocks');
      expect(
        seen
            .sublist(old + 1, settledFm)
            .any(((int, int, MarkdownDocument, int, int) n) => n.$1 == 0),
        isTrue,
        reason: '$why: a prefix of 0 between ${seen.map((n) => n.$1)}',
      );
    }

    test('a restart on append, growing the settled prefix', () {
      expectSignal(<Object>[
        '+++\ntitle = "x"\n\nmore\n\n',
        '+++\n\nbody\n\nnext\n\nlast\n',
      ]);
    });

    test('a restart at finish with settled blocks', () {
      expectSignal(<Object>['+++\nt = 1\n\nintro\n\n', 'more\n+++', _finish]);
    });

    test('the retained replaceText closer', () {
      expectSignal(<Object>[
        '+++\nt = 1\n\nintro\n\nmore\n',
        const _Replace('+++\nt = 1\n\nintro\n\nmore\n+++\n\nbody\n'),
      ]);
    });

    test('a non-retained replaceText', () {
      final StreamingMarkdownController c = StreamingMarkdownController();
      final List<(int, int, MarkdownDocument, int, int)> seen = _listen(c);
      c.append('# h\n\npara\n\nmore\n');
      expect(seen.last.$1, greaterThan(0));
      final int mark = seen.length;
      c.replaceText('other\n\ntext\n');
      final List<(int, int, MarkdownDocument, int, int)> call = seen.sublist(
        mark,
      );
      expect(call.length, 2);
      expect(call.first.$1, 0);
      expect(call.last.$1, greaterThan(0));
      expect(identical(call.first.$3, call.last.$3), isTrue);
    });

    test('a call whose one notification carries a prefix of 0 notifies once: '
        'a restart after a stop with nothing settled, a restart that settles '
        'nothing again, and an append that enters the definitions route', () {
      final MarkdownEngine one = MarkdownEngine(
        defaultOptions: const MarkdownOptions(
          budgets: MarkdownBudgets(maxBlocks: 1),
        ),
      );
      final MarkdownEngine three = MarkdownEngine(
        defaultOptions: const MarkdownOptions(
          budgets: MarkdownBudgets(maxBlocks: 3),
        ),
      );
      for (final (MarkdownEngine e, List<String> before, String call, int had)
          in <(MarkdownEngine, List<String>, String, int)>[
            (one, <String>['---\np\n', 'r\n'], '---\n', 0),
            (one, <String>['+++\n\np\n', 'r\n'], '+++\n', 0),
            (three, <String>['---\n# h\n\np\n\nq\n', 'r\n'], '---\n', 2),
            (three, <String>['+++\n# h\n\np\n\nq\n', 'r\n'], '+++\n', 2),
            (_default, <String>['+++\nt = 1\n\nintro\n\n'], '+++\n', 1),
            (_default, <String>['a\n\nb\n\nc\n'], '\n[x]: u\n', 2),
          ]) {
        final String why = '${_describe(before)} | ${escapeForReport(call)}';
        final StreamingMarkdownController c = StreamingMarkdownController(
          engine: e,
        );
        before.forEach(c.append);
        expect(c.settledPrefixBlockCount, had, reason: '$why: before');
        final List<(int, int, MarkdownDocument, int, int)> seen = _listen(c);
        c.append(call);
        expect(seen.length, 1, reason: why);
        expect(seen.single.$1, 0, reason: why);
        expect(seen.single.$4, 0, reason: why);
      }
    });
  });

  group(
    'a truncation at the end that the same call regrows notifies twice',
    () {
      /// Runs [setup], then [call] with a listener; expects exactly two
      /// notifications, the first with a prefix of 0, no settled blocks and
      /// every block active, the second with the call's prefix, and the same
      /// document in both.
      void expectTwo(
        void Function(StreamingMarkdownController) setup,
        void Function(StreamingMarkdownController) call, {
        MarkdownEngine engine = _default,
      }) {
        final StreamingMarkdownController c = StreamingMarkdownController(
          engine: engine,
        );
        setup(c);
        final List<(int, int, MarkdownDocument, int, int)> seen = _listen(c);
        call(c);
        expect(seen.length, 2);
        final (int p0, int n0, MarkdownDocument d0, int s0, int a0) = seen[0];
        final (int p1, int n1, MarkdownDocument d1, int s1, int a1) = seen[1];
        expect(p0, 0);
        expect(s0, 0);
        expect(a0, n0);
        expect(identical(d0, d1), isTrue);
        expect(n1, n0);
        expect(p1, greaterThan(0));
        expect(p1, c.settledPrefixBlockCount);
        expect(s1, c.settledBlockCount);
        expect(a1 + p1, n1);
      }

      test('an append after finish', () {
        expectTwo(
          (StreamingMarkdownController c) => c
            ..append('p\n\nx')
            ..finish(),
          (StreamingMarkdownController c) => c.append(' [l](u)\n\nz\n\nw\n'),
        );
      });

      test('a retained replaceText after finish', () {
        expectTwo(
          (StreamingMarkdownController c) => c
            ..append('p\n\nx')
            ..finish(),
          (StreamingMarkdownController c) =>
              c.replaceText('p\n\nx [l](u)\n\nz\n\nw\n'),
        );
      });

      test('a retained replaceText that unsettles a trailing list', () {
        expectTwo(
          (StreamingMarkdownController c) => c.append('- a\n\nx\n'),
          (StreamingMarkdownController c) =>
              c.replaceText('- a\n\n  [l](u)\n\nz\n\nw\n'),
        );
      });

      test('a repeated finish', () {
        expectTwo(
          (StreamingMarkdownController c) => c
            ..append('p\n\nx\n\ny')
            ..finish(),
          (StreamingMarkdownController c) => c.finish(),
        );
      });

      test('a repeated finish on the definitions route', () {
        expectTwo(
          (StreamingMarkdownController c) => c
            ..append('p\n\nx [a]\n\n[a]: /u\n\ny')
            ..finish(),
          (StreamingMarkdownController c) => c.finish(),
        );
      });

      test('a call that drops nothing published notifies once', () {
        for (final List<String> text in <List<String>>[
          <String>['p\n\nx'],
          <String>['p\n\nx\n\ny'],
          <String>['- a\n\nx\n'],
          <String>['p\n\nx [a]\n\n[a]: /u\n\ny'],
        ]) {
          final StreamingMarkdownController c = StreamingMarkdownController();
          final List<(int, int, MarkdownDocument, int, int)> seen = _listen(c);
          text.forEach(c.append);
          final int mark = seen.length;
          c.finish();
          expect(seen.length - mark, 1, reason: 'first finish of $text');
        }
        final StreamingMarkdownController c = StreamingMarkdownController();
        final List<(int, int, MarkdownDocument, int, int)> seen = _listen(c);
        c
          ..append('p\n\nx')
          ..finish();
        final int mark = seen.length;
        c.reset();
        expect(seen.length - mark, 1, reason: 'reset');
        expect(seen.last.$1, 0);
      });
    },
  );

  group('the replaceText latch', () {
    test('a stream that called replaceText and restarts on append carries no '
        'table', () {
      final (StreamingMarkdownController c, _) = _run(_default, <Object>[
        '+++\nt = 1\n\nintro\n\n',
        const _Replace('+++\nt = 1\n\nintro\n\nmore\n'),
        '+++\n\nbody\n\nnext\n\nlast\n',
      ]);
      final MarkdownDocument finished = c.finish();
      expect(debugStreamingNormalizedText(c), isNotNull);
      expect(isStreamAssembled(finished), isTrue);
      _expectEqualsFull(finished, _default.parse(c.buffer), 'latch append');
      expect(cachedResumableBoundaries(finished), isNull);
    });

    test('a stream that called replaceText and restarts at finish carries '
        "the full parse's table", () {
      final (StreamingMarkdownController c, _) = _run(_default, <Object>[
        '+++\nt = 1\n\nintro\n\n',
        const _Replace('+++\nt = 1\n\nintro\n\nmore\n'),
        'x\n+++',
      ]);
      debugResetStreamingCounters();
      final MarkdownDocument finished = c.finish();
      expect(debugStreamingRestarts, 1);
      final MarkdownDocument full = _default.parse(c.buffer);
      _expectEqualsFull(finished, full, 'latch finish');
      final ResumableBoundaryTable? table = cachedResumableBoundaries(finished);
      expect(table, isNotNull);
      expect(
        recordDiff(
          boundaryRecords(table),
          boundaryRecords(cachedResumableBoundaries(full)),
        ),
        isEmpty,
      );
    });
  });

  group('cost bounds', () {
    test('one restart per closed opener, however many closer-looking lines '
        'follow', () {
      const String text =
          '+++\nt = 1\n\nintro\n\n+++\n\nbody\n\n+++\n\nmore\n+++\n\nend\n';
      debugResetStreamingCounters();
      final (StreamingMarkdownController c, _) = _run(
        _default,
        text.split(RegExp(r'(?<=\n)')),
      );
      _expectEqualsFull(c.finish(), _default.parse(text), 'one restart');
      expect(debugStreamingRestarts, 1);
    });

    test('a TOML opener closed at the end of about 100 KB restarts once, '
        'with one tail parse of the whole buffer on the closer chunk', () {
      final StringBuffer sb = StringBuffer('+++\n\n');
      for (int i = 0; sb.length < 100000; i++) {
        sb.write('Line $i of the body with some words in it.\n');
        if (i % 5 == 4) {
          sb.write('\n');
        }
      }
      final String body = sb.toString();
      // The control's last line is no closer: its chunk parses the tail
      // once, as the closer's chunk does.
      for (final (String last, bool closes) in <(String, bool)>[
        ('x\n', false),
        ('+++\n', true),
      ]) {
        final String text = '$body$last';
        final List<String> lines = text.split(RegExp(r'(?<=\n)'));
        final StreamingMarkdownController c = StreamingMarkdownController();
        debugResetStreamingCounters();
        for (int k = 0; k < lines.length - 1; k++) {
          c.append(lines[k]);
        }
        final String why = 'last line "${escapeForReport(last)}"';
        expect(debugStreamingRestarts, 0, reason: why);
        expect(c.settledPrefixBlockCount, greaterThan(100), reason: why);
        debugResetStreamingCounters();
        c.append(lines.last);
        expect(debugStreamingRestarts, closes ? 1 : 0, reason: why);
        expect(debugStreamingTailParses, 1, reason: why);
        expect(debugStreamingFullParses, 0, reason: why);
        if (closes) {
          // The one tail parse ran from the document start over the whole
          // buffer: the frontmatter spans all of it.
          expect(_kinds(c.document), 'FrontmatterNode', reason: why);
          expect(c.document.blocks.single.span.startOffset, 0, reason: why);
          expect(
            c.document.blocks.single.span.endOffset,
            text.length,
            reason: why,
          );
        }
        debugResetStreamingCounters();
        final MarkdownDocument finished = c.finish();
        expect(
          debugStreamingTailParses + debugStreamingFullParses,
          1,
          reason: '$why: finish',
        );
        expect(debugStreamingRestarts, 0, reason: '$why: finish');
        _expectEqualsFull(finished, _default.parse(text), why);
      }
    });

    test('no restart for an answer with `---` separators', () {
      const String text =
          '---\n\n## Summary\n\nSome text.\n\n---\n\n## Details\n\nMore.\n\n'
          '---\n\nEnd.\n';
      debugResetStreamingCounters();
      final (StreamingMarkdownController c, _) = _run(_default, <Object>[
        for (int i = 0; i < text.length; i += 3)
          text.substring(i, i + 3 < text.length ? i + 3 : text.length),
      ]);
      _expectEqualsFull(c.finish(), _default.parse(text), 'separators');
      expect(debugStreamingRestarts, 0);
    });

    test('the closer scan searches each normalized code unit at most once', () {
      final StringBuffer sb = StringBuffer('+++\n\n');
      for (int i = 0; i < 400; i++) {
        sb.write('Line $i of the *body*, with `code` and more words.\n');
        if (i % 7 == 6) {
          sb.write('\n');
        }
      }
      final String neverClosed = sb.toString();
      final String longLine = '+++\n\nintro\n\n${'w' * 20000}';
      for (final (String text, int step) in <(String, int)>[
        (neverClosed, 5),
        (neverClosed.replaceAll('\n', '\r\n'), 5),
        (longLine, 1),
      ]) {
        debugResetStreamingCounters();
        final StreamingMarkdownController c = StreamingMarkdownController();
        for (int i = 0; i < text.length; i += step) {
          c.append(
            text.substring(i, i + step < text.length ? i + step : text.length),
          );
        }
        expect(debugStreamingCloserScanUnits, greaterThan(0));
        expect(
          debugStreamingCloserScanUnits,
          lessThanOrEqualTo(normalizeMarkdownSource(text).length),
        );
        _expectEqualsFull(c.finish(), _default.parse(text), 'scan');
      }
    });
  });
}
