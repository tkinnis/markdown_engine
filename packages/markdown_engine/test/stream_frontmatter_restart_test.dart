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

/// The presets that read frontmatter, each as it is and with `resolveHtml`
/// flipped.
final Map<String, MarkdownEngine> _frontmatterEngines = () {
  final Map<String, MarkdownEngine> engines = <String, MarkdownEngine>{};
  <String, MarkdownOptions>{
    'default': const MarkdownOptions(),
    'extended': const MarkdownOptions.extended(),
    'github': const MarkdownOptions.github(),
  }.forEach((String name, MarkdownOptions o) {
    engines[name] = MarkdownEngine(defaultOptions: o);
    engines['$name, resolveHtml ${!o.resolveHtml}'] = MarkdownEngine(
      defaultOptions: o.copyWith(resolveHtml: !o.resolveHtml),
    );
  });
  return engines;
}();

/// Two long lines that close the opener while only whitespace follows
/// `---`: text ends the first, a line feed the second.
final String _closingLinesText =
    '---\nintro\n\npara\n\n---${' ' * 4000}x\n\n'
    '---${' \t' * 2000}\n\nbody\n';

/// [text] cut into chunks of [size] code units.
List<String> _chunksOf(String text, int size) => <String>[
  for (int i = 0; i < text.length; i += size)
    text.substring(i, i + size < text.length ? i + size : text.length),
];

/// The settled prefix [c] reports is the start of its document: each of
/// the first `settledPrefixBlockCount` blocks is the settled block at its
/// index.
void _expectSettledPrefix(StreamingMarkdownController c, String why) {
  final List<MarkdownBlockNode> blocks = c.document.blocks;
  final List<MarkdownBlockNode> settled = c.settledBlocks;
  final int prefix = c.settledPrefixBlockCount;
  expect(prefix, lessThanOrEqualTo(blocks.length), reason: '$why: prefix');
  expect(c.settledBlockCount, settled.length, reason: '$why: settled count');
  for (int i = 0; i < prefix; i++) {
    expect(identical(blocks[i], settled[i]), isTrue, reason: '$why: block $i');
  }
}

/// Streams [chunks] under [engine] and expects every published snapshot,
/// and the finished document, to equal a fresh parse of the buffer,
/// `omittedRest` included, with the settled prefix the start of each
/// snapshot.
void _expectEverySnapshotFresh(
  MarkdownEngine engine,
  List<String> chunks,
  String why,
) {
  final StreamingMarkdownController c = StreamingMarkdownController(
    engine: engine,
  );
  for (int i = 0; i < chunks.length; i++) {
    c.append(chunks[i]);
    final String at = '$why: after ${escapeForReport(c.buffer)}';
    final MarkdownDocument full = engine.parse(c.buffer);
    _expectEqualsFull(c.document, full, at);
    expect(c.document.omittedRest, full.omittedRest, reason: '$at: rest');
    _expectM1(c, at);
    _expectSettledPrefix(c, at);
  }
  final MarkdownDocument full = engine.parse(c.buffer);
  final MarkdownDocument finished = c.finish();
  _expectEqualsFull(finished, full, '$why: finish');
  expect(finished.omittedRest, full.omittedRest, reason: '$why: finish rest');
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

  // A full parse reads an unterminated last line that closes the opener as
  // the closer, so while the buffer ends on such a line every snapshot
  // holds the frontmatter alone and reports no settled block, and the chunk
  // that makes the line text again takes it back. Whitespace appended to
  // such a line, Unicode whitespace included, keeps it a closer. Each input
  // streams at chunk sizes 1, 3 and 7 under every preset that reads
  // frontmatter, with resolveHtml as the preset has it and flipped.
  // Mutations: check only the terminated lines on append (the snapshot
  // ending on `---` shows a thematic break and a setext heading); take a
  // line shorter than three code units as one that can never close (at
  // chunk size 1 the closer is never seen); keep a closing line a closer
  // whatever is appended to it (`----` shows frontmatter); read any text
  // appended to a closing line as ending it (`--- ` shows a thematic
  // break); report the blocks kept for the line as text as settled while
  // the document holds the frontmatter alone; skip the restart at finish.
  group('a snapshot ending on a line that closes the opener equals a fresh '
      'parse', () {
    const List<String> inputs = <String>[
      '---\ntitle: t\n---',
      '---\ntitle: t\n---\n\n# After\n\nBody.\n',
      '---\ntitle: A Report\nauthor: A Team\ndate: 2026-01-01\ntags:\n'
          '  - one\n  - two\ndraft: false\n---\n\n# Heading\n\nParagraph.\n\n'
          '---\n\nA rule above.\n',
      '---\na: b\n\nintro\n\n...\n\nbody\n',
      '+++\nt = 1\n\nintro\n\nmore\n+++\n\nbody\n',
      '---\ntitle: t\n----\n\nbody\n',
      '---\ntitle: t\n--- x\n\nbody\n',
      '---\ntitle: t\n--- \t\nbody\n',
      '---\nintro\n\n- item one\n- item two\n---\n',
      '﻿---\ntitle: t\n\nintro\n\n---\n\nbody\n',
      '---\r\ntitle: t\r\n\r\nintro\r\n\r\n---\r\n\r\nbody\r\n',
      '---\rtitle: t\r\rintro\r\r---\r\rbody\r',
      '---\nintro\n\npara 1\n\n----\n\npara 2\n\n----\n\nend\n',
      '---\nintro\n\npara\n\n...and more\n\nend\n',
      '---\nintro\n\n| a | b |\n---|---\n| 1 | 2 |\n\nend\n',
      '---\nintro\n\npara\n\n---  \t  ',
      '---\nintro\n\npara\n\n---   x\n\nmore\n',
      '---\nintro\n\npara\n\n--- \u00a0\u3000\n\nbody\n',
      '---\nintro\n\npara\n\n--- \u00a0\u3000x\n\nbody\n',
    ];
    _frontmatterEngines.forEach((String preset, MarkdownEngine engine) {
      for (final String input in inputs) {
        test('$preset: ${escapeForReport(input)}', () {
          for (final int size in <int>[1, 3, 7]) {
            _expectEverySnapshotFresh(
              engine,
              _chunksOf(input, size),
              'size $size',
            );
          }
        });
      }
    });
  });

  // The same after a block-budget stop, where the text after the stop is
  // not parsed: the unterminated last line is read across the chunks that
  // hold it, from the tail or from the text after the stop. At chunk size
  // 9, and in the split cases, the `---` line of the last input starts in
  // the tail and ends in the text after the stop. Under maxBlocks 0 the
  // full parse leaves the frontmatter out and every line omitted.
  // Mutations: check only the terminated lines after a stop; leave out the
  // part of such a line that is in the tail; publish the stopped blocks
  // while the buffer ends on a closing line; take the omitted rest of that
  // document from the stream rather than from the full parse.
  group('after a block-budget stop, a snapshot ending on a line that closes '
      'the opener equals a fresh parse', () {
    const List<String> inputs = <String>[
      '---\na: 1\n\np1\n\np2\n\np3\n---\nafter\n\nmore\n',
      '---\na: 1\n\np1\n\np2\n\np3\n---',
      '---\na: 1\n\np1\n\np2\n\np3\n...\n\nmore\n',
      '+++\nt = 1\n\np1\n\np2\n\np3\n+++\n\nmore\n',
      '---\na: 1\n\np1\n\np2\n\np3\n----\n\nmore\n',
      '---\na: 1\n\np1\n\np2\n\np3\n---  x\n\nmore\n',
      '---\nintro\n\npara\n\n---x\n\nq\n---',
    ];
    for (final int maxBlocks in <int>[0, 1, 2, 3]) {
      final MarkdownEngine engine = MarkdownEngine(
        defaultOptions: MarkdownOptions(
          budgets: MarkdownBudgets(maxBlocks: maxBlocks),
        ),
      );
      for (final String input in inputs) {
        test('maxBlocks $maxBlocks: ${escapeForReport(input)}', () {
          for (final int size in <int>[1, 3, 7, 9]) {
            _expectEverySnapshotFresh(
              engine,
              _chunksOf(input, size),
              'size $size',
            );
          }
        });
      }
      test('maxBlocks $maxBlocks: a closing line split between the tail and '
          'the text after the stop', () {
        for (final List<String> chunks in <List<String>>[
          <String>['---\nintro\n\npara\n\n-', '-', '-'],
          <String>['---\nintro\n\npara\n\n--', '-', ' ', 'x'],
          <String>['---\nintro\n\npara\n\n---x\n\nq\n-', '--'],
          <String>['---\nintro\n\npara\n\n---x\n\nq\n--', '-', '\n'],
        ]) {
          _expectEverySnapshotFresh(engine, chunks, _describe(chunks));
        }
      });
    }
  });

  // A watch armed afresh checks the unterminated last line afresh: a line
  // the stream found never to close, at the offset where new text puts a
  // closer, does not hide that closer, and a line the stream found to close
  // there does not make the new text a closer. Mutations: keep either
  // verdict on that line across a `replaceText` that keeps the settled
  // prefix; keep it across the parse from the document start that arms the
  // watch after `reset`.
  test('a watch armed afresh reads the unterminated last line afresh', () {
    for (final (String opener, String closer) in <(String, String)>[
      ('+++\nt = 1', '+++'),
      ('---\nt: 1', '---'),
    ]) {
      final String head = '$opener\n\nintro\n\n';
      final StreamingMarkdownController c = StreamingMarkdownController();
      c
        ..append(head)
        ..append('${closer}x');
      final String why = 'replaceText after ${escapeForReport(c.buffer)}';
      expect(c.settledBlockCount, greaterThan(0), reason: why);
      c.replaceText('$head$closer');
      final MarkdownDocument full = _default.parse(c.buffer);
      expect(full.frontmatter, isNotNull, reason: why);
      _expectEqualsFull(c.document, full, why);
      _expectEqualsFull(c.finish(), full, '$why: finish');

      final StreamingMarkdownController r = StreamingMarkdownController();
      r
        ..append(head)
        ..append('${closer}x')
        ..reset()
        ..append(head);
      final String resetWhy = 'reset, then ${escapeForReport(head)}';
      expect(r.settledBlockCount, greaterThan(0), reason: resetWhy);
      r.append(closer);
      _expectEqualsFull(r.document, _default.parse(r.buffer), resetWhy);

      // The closing line starts where the watch arms again, and the blank
      // text there reads as a closer only through a kept verdict, which
      // would hide the settled blocks and restart at finish.
      final String settledHead = '${head}more\n\n';
      final StreamingMarkdownController k = StreamingMarkdownController()
        ..append(settledHead)
        ..append(closer);
      expect(k.document.frontmatter, isNotNull);
      debugResetStreamingCounters();
      k.replaceText('$settledHead   ');
      final String closedWhy = 'replaceText after a closing last line';
      expect(k.settledBlockCount, greaterThan(0), reason: closedWhy);
      _expectEqualsFull(k.document, _default.parse(k.buffer), closedWhy);
      _expectEqualsFull(k.finish(), _default.parse(k.buffer), closedWhy);
      expect(debugStreamingRestarts, 0, reason: closedWhy);

      final StreamingMarkdownController q = StreamingMarkdownController()
        ..append(head)
        ..append(closer)
        ..reset()
        ..append(head);
      debugResetStreamingCounters();
      q.append('   ');
      final String resetClosedWhy = 'reset after a closing last line';
      expect(q.settledBlockCount, greaterThan(0), reason: resetClosedWhy);
      _expectEqualsFull(q.document, _default.parse(q.buffer), resetClosedWhy);
      _expectEqualsFull(q.finish(), _default.parse(q.buffer), resetClosedWhy);
      expect(debugStreamingRestarts, 0, reason: resetClosedWhy);
    }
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

    // While the buffer ends on a line that closes the opener, the document
    // holds the frontmatter alone, published with a settled prefix of 0, and
    // the chunk that makes the line text again publishes the blocks kept
    // for it, the same objects, as settled. Mutation: report the kept
    // blocks as settled meanwhile.
    test('a closing last line publishes no settled block, and the kept '
        'blocks settle again when it turns to text', () {
      final StreamingMarkdownController c = StreamingMarkdownController()
        ..append('+++\nt = 1\n\nintro\n\nmore\n\n');
      final List<MarkdownBlockNode> kept = List<MarkdownBlockNode>.of(
        c.settledBlocks,
      );
      expect(kept, isNotEmpty);
      final List<(int, int, MarkdownDocument, int, int)> seen = _listen(c);
      c.append('+++');
      expect(seen, hasLength(1));
      expect(seen.single.$1, 0);
      expect(_kinds(c.document), 'FrontmatterNode');
      expect(c.settledPrefixBlockCount, 0);
      expect(c.settledBlockCount, 0);
      expect(c.settledBlocks, isEmpty);
      expect(
        identical(c.activeBlocks.single, c.document.blocks.single),
        isTrue,
      );
      c.append('x');
      expect(seen, hasLength(2));
      expect(c.settledPrefixBlockCount, greaterThanOrEqualTo(kept.length));
      for (int i = 0; i < kept.length; i++) {
        expect(identical(c.settledBlocks[i], kept[i]), isTrue, reason: '$i');
        expect(identical(c.document.blocks[i], kept[i]), isTrue, reason: '$i');
      }
      _expectEqualsFull(c.finish(), _default.parse(c.buffer), 'finish');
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
        'a restart after a stop with nothing settled, and a restart that '
        'settles nothing again', () {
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

      test('a definition that changes what a settled block read', () {
        expectTwo(
          (StreamingMarkdownController c) => c.append('see [x]\n\nb\n\nc\n'),
          (StreamingMarkdownController c) => c.append('\n[x]: u\n'),
        );
      });

      test('a repeated finish with definitions', () {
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
      debugResetStreamingCounters();
      final (StreamingMarkdownController c, _) = _run(_default, <Object>[
        '+++\nt = 1\n\nintro\n\n',
        const _Replace('+++\nt = 1\n\nintro\n\nmore\n'),
        'x\n+++',
      ]);
      expect(debugStreamingRestarts, 0);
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

    // Once the unterminated last line holds three code units and is no
    // closer, no appended text makes it one, and while it is a closer only
    // the text appended to it decides whether it stays one, so each line is
    // read whole once however many chunks extend it, before a block-budget
    // stop and after one. Mutations: read the whole line on every append;
    // read a closing line whole on every append, or on every append after a
    // stop.
    test('the unterminated last line is read for a closer once per line', () {
      const MarkdownEngine stopping = MarkdownEngine(
        defaultOptions: MarkdownOptions(budgets: MarkdownBudgets(maxBlocks: 1)),
      );
      final String longLines =
          '---\nintro\n\n- ${'item words ' * 2000}\n\n'
          '.. ${'more words ' * 2000}\n---\n\nbody\n';
      for (final (String text, MarkdownEngine engine)
          in <(String, MarkdownEngine)>[
            (longLines, _default),
            (longLines, stopping),
            (_closingLinesText, _default),
            (_closingLinesText, stopping),
          ]) {
        debugResetStreamingCounters();
        final StreamingMarkdownController c = StreamingMarkdownController(
          engine: engine,
        );
        for (final String chunk in _chunksOf(text, 1)) {
          c.append(chunk);
        }
        expect(debugStreamingRestarts, 1);
        expect(debugStreamingCloserLineChecks, greaterThan(0));
        expect(
          debugStreamingCloserLineChecks,
          lessThanOrEqualTo('\n'.allMatches(text).length + 1),
        );
        _expectEqualsFull(c.finish(), engine.parse(text), 'line checks');
      }
    });

    // A line that closes the opener only while it is the buffer's last
    // line, as `---` does on its way to `----`, `...` on its way to
    // `...and more` and `---` on its way to a `---|---` delimiter row, or
    // one that only whitespace follows, publishes the full parse without
    // running it, and the stream goes on parsing the tail as it does with
    // no opener. Mutations: restart at the document start on such a line,
    // which parses the whole buffer for each one and again when it turns
    // to text; run the full parse when publishing.
    test('a line that closes the opener only while it is the last line '
        'costs what the text costs with no opener', () {
      String body(String block) =>
          '---\nintro\n\n${List<String>.generate(400, (int i) => block.replaceAll('#', '$i')).join()}';
      int tailUnits(String text) {
        debugResetStreamingCounters();
        final StreamingMarkdownController c = StreamingMarkdownController();
        for (final String chunk in _chunksOf(text, 1)) {
          c.append(chunk);
        }
        return debugStreamingTailParseUnits;
      }

      for (final (String name, String text) in <(String, String)>[
        ('a `----` rule', body('para #\n\n----\n\n')),
        ('a `...` paragraph', body('para #\n\n...and more\n\n')),
        (
          'a `---|---` delimiter row',
          body('| a | b |\n---|---\n| # | 2 |\n\n'),
        ),
        ('a `---` and spaces', '${body('para #\n\n')}---${' ' * 400}'),
      ]) {
        final int noOpener = tailUnits('***${text.substring(3)}');
        final int units = tailUnits(text);
        expect(debugStreamingRestarts, 0, reason: name);
        expect(debugStreamingDeferredParses, 0, reason: name);
        expect(units, lessThan(noOpener + text.length), reason: name);
        final StreamingMarkdownController c = StreamingMarkdownController()
          ..append(text);
        _expectEqualsFull(c.finish(), _default.parse(text), name);
      }
    });

    // Mutation: run the full parse when publishing.
    test('the document of a buffer ending on a closing line runs the full '
        'parse once, when first read', () {
      final StreamingMarkdownController c = StreamingMarkdownController()
        ..append('---\nintro\n\npara\n\n');
      expect(c.settledBlockCount, greaterThan(0));
      debugResetStreamingCounters();
      for (final String chunk in <String>['-', '-', '-', ' ']) {
        c.append(chunk);
      }
      expect(debugStreamingDeferredParses, 0);
      final MarkdownDocument document = c.document;
      final MarkdownDocument full = _default.parse(c.buffer);
      _expectEqualsFull(document, full, 'first read');
      expect(document.omittedRest, full.omittedRest);
      expect(document.frontmatter?.entries, full.frontmatter?.entries);
      expect(debugStreamingDeferredParses, 1);
      _expectEqualsFull(document, full, 'second read');
      expect(debugStreamingDeferredParses, 1);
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
