import 'dart:math';

import 'package:markdown_engine/markdown_engine.dart';
import 'package:markdown_engine/src/ast.dart' show rawDetailsChildren;
import 'package:markdown_engine/src/block_parser.dart'
    show ReusableNormalizedBlockParser, normalizeMarkdownSource;
import 'package:markdown_engine/src/document.dart';
import 'package:markdown_engine/src/frontmatter.dart'
    show hasFrontmatterOpenerLine;
import 'package:markdown_engine/src/streaming.dart';
import 'package:test/test.dart';

import 'support/streamed_table_oracle.dart';

/// Budgets count across the whole document in a stream, as in a full
/// parse: each tail parse starts its block, top-level slot, token and
/// expanded-byte counters at what the settled prefix used. A tail parse
/// that stops opening blocks at a terminated line records the stop, and
/// later appends parse nothing until a frontmatter closer, `replaceText`,
/// `reset` or `finish` ends it.

/// A `replaceText` step of a stream.
final class _Replace {
  const _Replace(this.text);
  final String text;
}

/// A `finish` step of a stream.
const Object _finish = #finish;

MarkdownEngine _budget({
  int maxBlocks = MarkdownBudgets.defaultMaxBlocks,
  int maxTokens = MarkdownBudgets.defaultMaxTokens,
  int maxHtmlBlocks = MarkdownBudgets.defaultMaxHtmlBlocks,
  int maxHtmlInlines = MarkdownBudgets.defaultMaxHtmlInlines,
  bool resolveHtml = false,
}) => MarkdownEngine(
  defaultOptions: MarkdownOptions(
    resolveHtml: resolveHtml,
    budgets: MarkdownBudgets(
      maxBlocks: maxBlocks,
      maxTokens: maxTokens,
      maxHtmlBlocks: maxHtmlBlocks,
      maxHtmlInlines: maxHtmlInlines,
    ),
  ),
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
  expect(s.frontmatter?.raw, full.frontmatter?.raw, reason: why);
  expect(s.source, full.source, reason: why);
}

/// A snapshot's blocks equal a full parse's: kinds, HTML and spans.
void _expectSnapshotEqualsFull(
  MarkdownDocument s,
  MarkdownDocument full,
  String why,
) {
  expect(_kinds(s), _kinds(full), reason: why);
  expect(s.toHtml(), full.toHtml(), reason: why);
  expect(blockSpans(s), blockSpans(full), reason: why);
  expect(s.frontmatter?.raw, full.frontmatter?.raw, reason: why);
}

/// M1 after every call: the published source is the buffer, and the
/// normalized text the controller holds is the buffer's.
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

/// M3 after every call: the document's budget use stays within its
/// budgets, or within what a full parse of a buffer the stream held uses
/// where that parse itself goes past one (the inline scanner counts the
/// token that crosses `maxTokens`, and a definition list's indented
/// continuation is parsed with room for at least one block).
final class _BudgetWatch {
  int _fullBlocks = 0;
  int _fullTokens = 0;

  void check(StreamingMarkdownController c, String why) {
    final MarkdownBudgets b = c.effectiveOptions.effectiveBudgets;
    final MarkdownDocument full = MarkdownEngine(
      defaultOptions: c.effectiveOptions,
    ).parse(c.buffer);
    _fullBlocks = max(_fullBlocks, documentTotalBlockCount(full));
    _fullTokens = max(_fullTokens, documentInlineTokenCount(full));
    final ({int blocksOpened, int topSlots, int tokens, int bytes}) use =
        debugStreamingBudgetUse(c);
    expect(
      use.blocksOpened,
      lessThanOrEqualTo(max(b.maxBlocks, _fullBlocks)),
      reason: '$why: blocks opened',
    );
    expect(
      use.topSlots,
      lessThanOrEqualTo(b.maxBlocks),
      reason: '$why: top-level slots',
    );
    expect(
      use.tokens,
      lessThanOrEqualTo(max(b.maxTokens, _fullTokens)),
      reason: '$why: tokens',
    );
    expect(
      use.bytes,
      lessThanOrEqualTo(b.maxOutputBytes),
      reason: '$why: bytes',
    );
  }
}

String _step(Object s) => s is String
    ? escapeForReport(s)
    : s is _Replace
    ? 'replaceText(${escapeForReport(s.text)})'
    : 'finish()';

String _describe(List<Object> steps) => steps.map(_step).join(' | ');

/// Runs [steps] on a new controller, checking M1 and M3 after each, and
/// returns the controller with the document after every step.
(StreamingMarkdownController, List<MarkdownDocument>) _run(
  MarkdownEngine e,
  List<Object> steps,
) {
  final StreamingMarkdownController c = StreamingMarkdownController(engine: e);
  final List<MarkdownDocument> docs = <MarkdownDocument>[];
  final _BudgetWatch watch = _BudgetWatch();
  for (final Object step in steps) {
    if (step is String) {
      c.append(step);
    } else if (step is _Replace) {
      c.replaceText(step.text);
    } else {
      c.finish();
    }
    _expectM1(c, _step(step));
    watch.check(c, _step(step));
    docs.add(c.document);
  }
  return (c, docs);
}

/// Streams [steps], expects every snapshot whose buffer ends in a line
/// feed to equal a full parse, and the finished document to equal one.
void _expectExactStream(MarkdownEngine e, List<Object> steps) {
  final String why = _describe(steps);
  final (StreamingMarkdownController c, List<MarkdownDocument> docs) = _run(
    e,
    steps,
  );
  final StreamingMarkdownController replay = StreamingMarkdownController(
    engine: e,
  );
  for (int i = 0; i < steps.length; i++) {
    final Object step = steps[i];
    if (step is String) {
      replay.append(step);
    } else if (step is _Replace) {
      replay.replaceText(step.text);
    } else {
      replay.finish();
    }
    if (replay.buffer.endsWith('\n')) {
      _expectSnapshotEqualsFull(
        docs[i],
        e.parse(replay.buffer),
        '$why: after ${_step(step)}',
      );
    }
  }
  _expectEqualsFull(c.finish(), e.parse(c.buffer), '$why: finished');
}

/// The marker the HTML export ends with when the document leaves its rest
/// out.
const String _restMarker =
    '<p class="markdown-omitted">… the rest of the document is omitted</p>\n';

/// Whether a full parse of [buffer] stops opening blocks at a terminated
/// top-level line under [options]' block budget.
bool _fullParseStopsAtTerminatedLine(String buffer, MarkdownOptions options) {
  final ReusableNormalizedBlockParser bp = ReusableNormalizedBlockParser(
    options,
  );
  bp.parse(normalizeMarkdownSource(buffer));
  return bp.lastTerminatedStopOffset >= 0;
}

/// [chunks] with every LF written as [ending].
List<String> _withEnding(List<String> chunks, String ending) => <String>[
  for (final String c in chunks) c.replaceAll('\n', ending),
];

void main() {
  test('asserts are on, so the debug counters count', () {
    bool on = false;
    assert(on = true);
    expect(on, isTrue);
  });

  group('budgets count across the settled prefix', () {
    test('maxBlocks, in one chunk and per block', () {
      final MarkdownEngine e = _budget(maxBlocks: 2);
      for (final List<Object> steps in <List<Object>>[
        <Object>['a\n\nb\n\nc\n'],
        <Object>['a\n\n', 'b\n\n', 'c\n'],
      ]) {
        _expectExactStream(e, steps);
        final (StreamingMarkdownController c, _) = _run(e, steps);
        expect(c.finish().toHtml(), '<p>a</p>\n<p>b</p>\n$_restMarker');
      }
    });

    test('maxTokens split across a settle', () {
      final MarkdownEngine e = _budget(maxTokens: 6);
      for (final List<Object> steps in <List<Object>>[
        <Object>['*a* *b*\n\n*c* *d*\n'],
        <Object>['*a* *b*\n\n', '*c* *d*\n'],
      ]) {
        _expectExactStream(e, steps);
        final (StreamingMarkdownController c, _) = _run(e, steps);
        expect(c.finish().toHtml(), contains('<p>*c* *d*</p>'));
      }
    });

    test('frontmatter at exactly maxBlocks takes a top-level slot', () {
      final MarkdownEngine e = _budget(maxBlocks: 2);
      for (final List<Object> steps in <List<Object>>[
        <Object>['---\na: 1\n---\n\np1\n\np2\n'],
        <Object>['---\na: 1\n---\n\n', 'p1\n\n', 'p2\n'],
      ]) {
        _expectExactStream(e, steps);
        final (StreamingMarkdownController c, _) = _run(e, steps);
        expect(_kinds(c.finish()), 'FrontmatterNode,ParagraphNode');
      }
    });

    test('a definition list after a settled block stops where a full parse '
        'stops', () {
      final MarkdownEngine e = _budget(maxBlocks: 2);
      for (final List<Object> steps in <List<Object>>[
        <Object>['p\n\nTerm\n: a\n\n: b\n'],
        <Object>['p\n\n', 'Term\n: a\n\n: b\n'],
        <Object>['p\n\n', 'Term\n: a\n\n', ': b\n'],
      ]) {
        _expectExactStream(e, steps);
      }
    });

    // The definition-list post-pass charges a definition's blocks to the
    // block budget after every line, so in a full parse later blocks use
    // the budget first. An HTML container that holds a definition list
    // stays in the tail, like a definition list, so the stream charges
    // them in the same order.
    test('an HTML container holding a definition list keeps the definitions '
        'a full parse keeps', () {
      final MarkdownEngine five = _budget(maxBlocks: 5);
      final MarkdownEngine seven = _budget(maxBlocks: 7);
      for (final (MarkdownEngine e, String container)
          in <(MarkdownEngine, String)>[
            (five, '<details>\n\nTerm\n: d1\n: d2\n: d3\n</details>'),
            (five, '<figure>\n\nTerm\n: d1\n: d2\n: d3\n</figure>'),
            (five, '<div align="center">\n\nTerm\n: d1\n: d2\n: d3\n</div>'),
            (
              seven,
              '<details>\n\n<figure>\n\nTerm\n: d1\n: d2\n: d3\n</figure>\n\n'
                  '</details>',
            ),
          ]) {
        for (final List<Object> steps in <List<Object>>[
          <Object>['$container\n\np\n', 'x\n\nx\n\n'],
          <Object>['$container\n\n', 'p\n', 'x\n\nx\n\n'],
          <Object>['$container\n\np\n', _finish, 'x\n\nx\n\n'],
        ]) {
          _expectExactStream(e, steps);
        }
        final (StreamingMarkdownController c, _) = _run(e, <Object>[
          '$container\n\np\n',
          'x\n\nx\n\n',
        ]);
        expect(
          c.finish().toHtml(),
          allOf(contains('<dd>d1</dd>'), isNot(contains('<dd>d2</dd>'))),
          reason: escapeForReport(container),
        );
      }
      // The controller looks for a definition list among a container's
      // direct children only: container tags inside a container stay HTML
      // blocks, so the list is one level down.
      final MarkdownBlockNode outer = _budget(maxBlocks: 7)
          .parse(
            '<details>\n\n<figure>\n\nTerm\n: d1\n: d2\n: d3\n</figure>\n\n'
            '</details>\n',
          )
          .blocks
          .single;
      expect(
        rawDetailsChildren(
          outer as DetailsBlockNode,
        ).map((MarkdownBlockNode b) => b.runtimeType.toString()).join(','),
        'HtmlBlockNode,DefinitionListNode,HtmlBlockNode',
      );
    });

    // Under resolveHtml, container tags nest, so a definition list can sit
    // several containers down. A block quote or list never holds one: the
    // definition-list pass runs on the top level only.
    test('under resolveHtml a nested container holding a definition list keeps '
        'the definitions a full parse keeps, and a quote or list holding a '
        'container streams like a full parse', () {
      for (final int blocks in <int>[4, 5, 6, 7, 8, 9]) {
        final MarkdownEngine e = _budget(maxBlocks: blocks, resolveHtml: true);
        for (final String container in <String>[
          '<details>\n\nTerm\n: d1\n: d2\n: d3\n\n</details>',
          '<details>\n\n<details>\n\nTerm\n: d1\n: d2\n: d3\n\n</details>'
              '\n\n</details>',
          '<div align="center">\n\n<details>\n\nTerm\n: d1\n: d2\n: d3\n\n'
              '</details>\n\n</div>',
          '> <details>\n>\n> Term\n> : d1\n>\n> </details>',
          '- <details>\n\n  Term\n  : d1\n\n  </details>',
        ]) {
          for (final List<Object> steps in <List<Object>>[
            <Object>['$container\n\np\n', 'x\n\nx\n\n'],
            <Object>['$container\n\n', 'p\n', 'x\n\nx\n\n'],
            <Object>['$container\n\np\n', _finish, 'x\n\nx\n\n'],
          ]) {
            _expectExactStream(e, steps);
          }
        }
      }
    });

    test('a details block holding a definition list keeps the definitions a '
        'full parse keeps under the default budgets', () {
      const MarkdownEngine e = MarkdownEngine();
      const String head =
          '<details>\n \n: d1\n: d2\n: d3\n</details>\n\n+ plus list\n';
      for (final int n in <int>[49990, 50000]) {
        final String rest = '</details>\n  \n${'x\n\n' * n}';
        final StreamingMarkdownController c = StreamingMarkdownController(
          engine: e,
        )..append(head);
        for (int i = 0; i < rest.length; i += 4096) {
          c.append(rest.substring(i, min(i + 4096, rest.length)));
        }
        _expectEqualsFull(c.finish(), e.parse(head + rest), 'n=$n');
      }
    });

    test('replaceText and an append after finish under a tiny budget', () {
      final MarkdownEngine e = _budget(maxBlocks: 2);
      for (final List<Object> steps in <List<Object>>[
        <Object>['a\n\nb\n\n', const _Replace('a\n\nb\n\nc\n\nd\n')],
        <Object>['a\n\n', const _Replace('a\n\nx\n\ny\n'), 'z\n'],
        <Object>['a\n\n', _finish, 'b\n\nc\n'],
        <Object>['a\n\nb\n\n', _finish, 'c\n\nd\n'],
      ]) {
        _expectExactStream(e, steps);
      }
      final MarkdownEngine t = _budget(maxTokens: 6);
      _expectExactStream(t, <Object>['*a* *b*\n\n', _finish, '*c* *d*\n']);
      _expectExactStream(t, <Object>[
        '*a* *b*\n\n',
        const _Replace('*a* *b*\n\n*c* *d*\n'),
      ]);
    });

    test('merged blocks take every top-level slot they merged (P1, cap)', () {
      _expectExactStream(_budget(maxBlocks: 6), <Object>[
        '---\na: 1\n---\n\n<details>\n<summary>S</summary>\n\nin\n\n'
            '</details>\n\np1\n\n',
        'p2\n\np3\n',
      ]);
      _expectExactStream(_budget(maxBlocks: 5), <Object>[
        '---\na: 1\n---\n\n<details>\n\np\n\n</details>\n\n',
        'next\n\n',
        'last\n',
      ]);
      final (
        StreamingMarkdownController c,
        _,
      ) = _run(_budget(maxBlocks: 6), <Object>[
        '---\na: 1\n---\n\n<details>\n<summary>S</summary>\n\nin\n\n'
            '</details>\n\np1\n\n',
        'p2\n\np3\n',
      ]);
      expect(
        _kinds(c.finish()),
        'FrontmatterNode,DetailsBlockNode,ParagraphNode,ParagraphNode',
      );
    });

    test('a fast-path append counts the tokens the settled prefix used', () {
      final MarkdownEngine e = _budget(maxTokens: 4096);
      // A settled paragraph whose emphasis uses nearly every token.
      final StringBuffer p = StringBuffer();
      while (documentInlineTokenCount(e.parse(p.toString())) < 4088) {
        p.write('*a* ');
      }
      final String prefix = '${p.toString().trimRight()}\n\n';
      final List<Object> steps = <Object>[
        prefix,
        'x',
        ' *b* *c*\n',
        'y',
        ' *d* *e*\n',
      ];
      final StreamingMarkdownController c = StreamingMarkdownController(
        engine: e,
      );
      for (final Object step in steps) {
        c.append(step as String);
        if (c.buffer.endsWith('\n')) {
          _expectSnapshotEqualsFull(
            c.document,
            e.parse(c.buffer),
            'after ${_step(step)}',
          );
        }
      }
      expect(c.document.toHtml(), contains('*c*'));
    });

    test('a finished stream that settled blocks carries the full parse\'s '
        'table, records and totals', () {
      const MarkdownEngine e = MarkdownEngine();
      const String text =
          '# Title\n\nSome *em* text\n\n- a\n- b\n\nmore **x**\n\nend\n';
      final StreamingMarkdownController c = StreamingMarkdownController(
        engine: e,
      );
      for (final String line in text.split(RegExp('(?<=\n)'))) {
        c.append(line);
      }
      final MarkdownDocument s = c.finish();
      final MarkdownDocument full = e.parse(text);
      expect(c.settledBlockCount, greaterThan(1));
      expect(cachedResumableBoundaries(s), isNotNull);
      expect(
        recordDiff(
          boundaryRecords(cachedResumableBoundaries(s)),
          boundaryRecords(cachedResumableBoundaries(full)),
        ),
        isEmpty,
      );
      expect(documentTotalBlockCount(s), documentTotalBlockCount(full));
      expect(documentInlineTokenCount(s), documentInlineTokenCount(full));
    });
  });

  group('a stop at a terminated line', () {
    test('after a stop, each append publishes the buffer as source and '
        'notifies, with the stopped blocks unchanged', () {
      final StreamingMarkdownController c = StreamingMarkdownController(
        engine: _budget(maxBlocks: 2),
      );
      int notified = 0;
      c
        ..addListener(() => notified++)
        ..append('a\n\nb\n\nc\n');
      final List<MarkdownBlockNode> stopped = c.document.blocks;
      debugResetStreamingCounters();
      for (final String chunk in <String>['d', 'e\n', '\r\nf', '\n\n# g\n']) {
        final int before = notified;
        c.append(chunk);
        expect(notified, before + 1, reason: escapeForReport(chunk));
        expect(c.document.source, c.buffer);
        _expectM1(c, escapeForReport(chunk));
        expect(c.document.blocks.length, stopped.length);
        for (int i = 0; i < stopped.length; i++) {
          expect(identical(c.document.blocks[i], stopped[i]), isTrue);
        }
      }
      expect(debugStreamingTailParses, 0);
    });

    test('the dense default-budget stream stops at maxBlocks and parses '
        'nothing after the stop, at 180k and 480k characters, with and '
        'without a TOML opener', () {
      const MarkdownEngine e = MarkdownEngine();
      for (final (String opener, String dense) in <(String, String)>[
        for (final int n in <int>[60000, 160000])
          for (final String opener in <String>['', '+++\n\n'])
            (opener, 'x\n\n' * n),
      ]) {
        final String text = '$opener$dense';
        // The stop line, the first line past maxBlocks, ends here.
        final int stopLineEnd =
            opener.length + 3 * MarkdownBudgets.defaultMaxBlocks + 1;
        final StreamingMarkdownController c = StreamingMarkdownController(
          engine: e,
        );
        debugResetStreamingCounters();
        int parsesAtStop = -1;
        for (int i = 0; i < text.length; i += 64) {
          c.append(text.substring(i, min(i + 64, text.length)));
          if (parsesAtStop < 0 && c.buffer.length > stopLineEnd) {
            parsesAtStop = debugStreamingTailParses;
          }
        }
        expect(parsesAtStop, greaterThan(0));
        expect(
          debugStreamingTailParses,
          parsesAtStop,
          reason:
              'opener "${escapeForReport(opener)}", ${text.length} '
              'characters: no tail parse after the stop',
        );
        expect(
          debugStreamingCloserScanUnits,
          lessThanOrEqualTo(normalizeMarkdownSource(text).length),
        );
        _expectM1(c, 'dense');
        final MarkdownDocument s = c.finish();
        final MarkdownDocument full = e.parse(text);
        expect(s.blocks.length, full.blocks.length);
        expect(s.blocks.length, MarkdownBudgets.defaultMaxBlocks);
        expect(blockSpans(s), blockSpans(full));
        expect(s.toHtml(), full.toHtml());
      }
    });

    test('a stop on the opener\'s second line waits for its line ending '
        '(maxBlocks: 1)', () {
      final MarkdownEngine e = _budget(maxBlocks: 1);
      debugResetStreamingCounters();
      final List<String> blank = <String>['---\n', '  ', '\n', '---\n', 'x\n'];
      final (StreamingMarkdownController c, List<MarkdownDocument> docs) = _run(
        e,
        blank,
      );
      for (int i = 0; i < blank.length; i++) {
        final String buffer = blank.sublist(0, i + 1).join();
        if (buffer.endsWith('\n')) {
          _expectSnapshotEqualsFull(docs[i], e.parse(buffer), buffer);
          expect(_kinds(docs[i]), 'ThematicBreakNode');
        }
      }
      _expectEqualsFull(c.finish(), e.parse(c.buffer), 'blank line 2');
      expect(debugStreamingRestarts, 0);

      debugResetStreamingCounters();
      final List<String> key = <String>['---\n', '  ', 'x\n', '---\n', 'y\n'];
      final (StreamingMarkdownController k, List<MarkdownDocument> kDocs) =
          _run(e, key);
      expect(debugStreamingRestarts, 1);
      expect(_kinds(kDocs[3]), 'FrontmatterNode');
      expect(_kinds(kDocs[4]), 'FrontmatterNode');
      _expectEqualsFull(k.finish(), e.parse(k.buffer), 'key line 2');
    });

    test('a closer that arrives after a stop with settled blocks restarts', () {
      final MarkdownEngine e = _budget(maxBlocks: 3);
      for (final String ending in <String>['\n', '\r\n', '\r']) {
        final List<String> chunks = _withEnding(<String>[
          '+++\n\n',
          'a\n\n',
          'b\n\n',
          'c\n\n',
          'd\n',
          '+++\n',
          '\nbody\n',
        ], ending);
        debugResetStreamingCounters();
        final (StreamingMarkdownController c, List<MarkdownDocument> docs) =
            _run(e, chunks);
        final String why = _describe(chunks);
        _expectSnapshotEqualsFull(
          docs[5],
          e.parse(chunks.sublist(0, 6).join()),
          '$why: after the closer',
        );
        expect(_kinds(docs[5]), 'FrontmatterNode', reason: why);
        _expectEqualsFull(c.finish(), e.parse(c.buffer), why);
        expect(debugStreamingRestarts, 1, reason: why);
      }
    });

    test(
      'the stop across finish: the seeded route and the full-parse route',
      () {
        final MarkdownEngine e = _budget(maxBlocks: 2);
        for (final (List<String> before, String after, String kinds)
            in <(List<String>, String, String)>[
              (<String>['a\n\nb\n\nc\n'], 'd\n', 'ParagraphNode,ParagraphNode'),
              (<String>['# h\nx\n\ny\n'], 'z\n', 'HeadingNode,ParagraphNode'),
              (
                <String>['<details>\n\nx\n\ny\n'],
                'z\n',
                'HtmlBlockNode,ParagraphNode',
              ),
            ]) {
          final List<Object> steps = <Object>[...before, _finish, after];
          final String why = _describe(steps);
          final (StreamingMarkdownController c, List<MarkdownDocument> docs) =
              _run(e, steps);
          _expectSnapshotEqualsFull(docs.last, e.parse(c.buffer), why);
          expect(_kinds(docs.last), kinds, reason: why);
          debugResetStreamingCounters();
          c.append('more\n');
          _expectM1(c, '$why | more');
          expect(
            debugStreamingTailParses,
            0,
            reason: '$why: after the reparse',
          );
          _expectEqualsFull(c.finish(), e.parse(c.buffer), why);
        }
      },
    );

    // Mutations: clear the omitted rest when a later chunk parses the tail
    // again, or when a chunk arrives after the stop (red: a later snapshot,
    // or the finished document, has no omitted rest and no marker).
    test(
      'once a snapshot leaves the rest out, every later snapshot and the '
      'finished document leave it out from the same place, with the marker',
      () {
        const List<String> texts = <String>[
          'a\n\nb\n\nc d e\nf\n\n- x\n- y\n\n# h\n\ntail text\n',
          'a\n\nb\n\n   \n\t\n  c\n\nd\n',
          '> q\n> r\n\n- a\n- b\n\n```\ncode\n```\nafter\n',
          '| a |\n|---|\n| 1 |\n\npara\n\nmore *x*\n',
          'a\r\n\r\nb\r\n\r\nc\r\nd\r\n',
        ];
        int beforeStop = 0;
        int afterStop = 0;
        for (final int maxBlocks in <int>[1, 2, 3]) {
          final MarkdownEngine e = _budget(maxBlocks: maxBlocks);
          for (final String text in texts) {
            for (final int size in <int>[1, 2, 3, 5, 7]) {
              final String why =
                  'maxBlocks $maxBlocks, chunks of $size, '
                  '"${escapeForReport(text)}"';
              final StreamingMarkdownController c = StreamingMarkdownController(
                engine: e,
              );
              SourceSpan? first;
              for (int i = 0; i < text.length; i += size) {
                c.append(text.substring(i, min(i + size, text.length)));
                final String at = '$why at "${escapeForReport(c.buffer)}"';
                final SourceSpan? rest = c.document.omittedRest;
                if (first != null) {
                  expect(rest, isNotNull, reason: at);
                  expect(rest!.startOffset, first.startOffset, reason: at);
                  expect(rest.startLine, first.startLine, reason: at);
                  expect(
                    c.document.toHtml(),
                    endsWith(_restMarker),
                    reason: at,
                  );
                  if (debugHasStopRest(c)) {
                    afterStop++;
                  } else {
                    beforeStop++;
                  }
                }
                first ??= rest;
                expect(
                  rest?.startOffset,
                  e.parse(c.buffer).omittedRest?.startOffset,
                  reason: at,
                );
              }
              final MarkdownDocument finished = c.finish();
              expect(
                finished.omittedRest?.startOffset,
                first?.startOffset,
                reason: '$why: finished',
              );
              if (first != null) {
                expect(
                  finished.toHtml(),
                  endsWith(_restMarker),
                  reason: '$why: finished',
                );
              }
            }
          }
        }
        // Both routes publish a set rest after it was first set: a tail parse
        // that refuses an unterminated line, and an append after the stop.
        expect(beforeStop, greaterThan(0));
        expect(afterStop, greaterThan(0));
      },
    );
  });

  // The budget runs out while a run is open: the published fold, which the
  // settle loop's walk goes on to, leaves out what the stop leaves out, and
  // the next chunk goes on from the settled blocks alone.
  // Mutation: count every block of the published layer as one the cursor
  // stands after (red: a snapshot differs from the parse).
  test('a budget stop inside an open run', () {
    final String body = <String>[
      for (int i = 1; i <= 12; i++) 'Paragraph $i.\n\n- item $i\n\n',
    ].join();
    for (final int maxBlocks in const <int>[4, 9, 16]) {
      for (final String source in <String>[
        '<b>\n\n$body',
        '<b>\n\none\n\n<div>x</b>y</div>\n\n$body',
        '<div>\n\n<b>\n\n$body</div>\n\n$body',
      ]) {
        final MarkdownEngine e = _budget(
          maxBlocks: maxBlocks,
          resolveHtml: true,
        );
        for (final int size in const <int>[5, 7, 24]) {
          _expectExactStream(e, <String>[
            for (int i = 0; i < source.length; i += size)
              source.substring(i, min(i + size, source.length)),
          ]);
        }
      }
    }
  });

  // The wrappers an open inline tag puts around the inline content of each
  // block take inlines of the HTML budget, so the budget runs out in a chunk
  // that writes no tag, and what the run's end leaves out decides where the
  // stream can settle.
  // Mutation: drop the `maxHtmlInlines` test from `HtmlStreamWalk.endIsKnown`
  // (red: the run does not end as the walk said).
  test('an HTML budget that runs out under an open inline tag', () {
    final String body = <String>[
      for (int i = 1; i <= 8; i++) 'Paragraph $i, *em*.\n\n- item $i\n\n',
    ].join();
    for (final int budget in const <int>[2, 5, 12, 20]) {
      for (final MarkdownEngine e in <MarkdownEngine>[
        _budget(maxHtmlInlines: budget, resolveHtml: true),
        _budget(maxHtmlBlocks: budget, resolveHtml: true),
      ]) {
        for (final String source in <String>[
          '<b>\n\n$body',
          '<code>\n\n<i>\n\n$body',
          '<b>\n\none\n\n<div>x</div>\n\n$body',
        ]) {
          for (final int size in const <int>[5, 24, 60]) {
            _expectExactStream(e, <String>[
              for (int i = 0; i < source.length; i += size)
                source.substring(i, min(i + size, source.length)),
            ]);
          }
        }
      }
    }
  });

  group('a closer after a budget stop restarts at the document start', () {
    // P2: an opener with nothing settled and a stop under `maxBlocks: 3`.
    final Map<String, List<String>> cases = <String, List<String>>{
      'P2': <String>['---\n# h\n\np\n\nq\n', 'r\n', '---\n', '\nbody\n'],
      'P2 dots': <String>['---\n# h\n\np\n\nq\n', 'r\n', '...\n', '\nbody\n'],
      'P2b': <String>['+++\n# h\n\np\n\nq\n', 'r\n', '+++\n', '\nbody\n'],
      'P2 crlf split': <String>[
        '---\r\n# h\r\n\r\np\r\n\r\nq\r\n',
        'r\r\n',
        '---\r',
        '\n\r\nbody\r\n',
      ],
      'P2 last line': <String>['---\n# h\n\np\n\nq\n', 'r\n', '---'],
    };
    final MarkdownEngine e = _budget(maxBlocks: 3);
    cases.forEach((String name, List<String> chunks) {
      test(name, () {
        final String why = '$name: ${_describe(chunks)}';
        debugResetStreamingCounters();
        final (StreamingMarkdownController c, List<MarkdownDocument> docs) =
            _run(e, chunks);
        if (chunks.length > 3) {
          final MarkdownDocument full = e.parse(chunks.sublist(0, 3).join());
          final MarkdownDocument snap = docs[2];
          expect(snap.frontmatter?.raw, full.frontmatter?.raw, reason: why);
          expect(_kinds(snap), 'FrontmatterNode', reason: why);
          _expectSnapshotEqualsFull(docs[3], e.parse(c.buffer), why);
        }
        final MarkdownDocument finished = c.finish();
        _expectEqualsFull(finished, e.parse(c.buffer), why);
        expect(finished.frontmatter, isNotNull, reason: why);
        expect(debugStreamingRestarts, 1, reason: why);
      });
    });
  });

  test('M3 across the tiny-budget generator: budget use stays within the '
      'budgets, and once a full parse stops at a terminated line the '
      'snapshot\'s blocks stop changing', () {
    // The tiny-budget preset, and the same with a token budget the
    // generator's documents reach, since theirs stay under 60 tokens.
    final List<MarkdownOptions> presets = <MarkdownOptions>[
      streamOraclePresets['tinybudget']!,
      const MarkdownOptions(
        budgets: MarkdownBudgets(maxBlocks: 12, maxTokens: 10),
      ),
    ];
    const List<String> openers = <String>[
      '',
      '',
      '+++\n\n',
      '+++\na = 1\n\n',
      '---\nk: v\n',
      '---\u00A0\nk: v\n\n',
      '---\n\n',
    ];
    const List<String> closers = <String>['', '+++\n', '---\n', '...\n'];
    final Random rng = Random(7);
    int stoppedStreams = 0;
    int tokenBudgetStreams = 0;
    for (int i = 0; i < 400; i++) {
      final MarkdownOptions options = presets[i % presets.length];
      final MarkdownEngine e = MarkdownEngine(defaultOptions: options);
      final String opener = openers[rng.nextInt(openers.length)];
      String src =
          '$opener${randomOracleDocument(rng)}\n'
          '${closers[rng.nextInt(closers.length)]}'
          '${randomOracleDocument(rng)}';
      if (rng.nextInt(5) == 0) {
        src = src.replaceAll('\n', '\r\n');
      }
      final List<String> chunks = chunkAt(src, randomOracleCuts(src, rng));
      final String why = 'i=$i src="${escapeForReport(src)}"';
      final StreamingMarkdownController c = StreamingMarkdownController(
        engine: e,
      );
      String? frozen;
      final _BudgetWatch watch = _BudgetWatch();
      for (final String chunk in chunks) {
        c.append(chunk);
        watch.check(c, '$why after "${escapeForReport(c.buffer)}"');
        // The blocks stop changing; the document-rest marker the export ends
        // with comes once a line past the stop holds content.
        final String html = c.document.toHtml();
        expect(
          html.endsWith(_restMarker),
          c.document.omittedRest != null,
          reason: '$why at "${escapeForReport(c.buffer)}"',
        );
        final String blocksHtml = html.endsWith(_restMarker)
            ? html.substring(0, html.length - _restMarker.length)
            : html;
        final String now = '${blockSpans(c.document)}|$blocksHtml';
        if (frozen != null) {
          expect(now, frozen, reason: '$why at "${escapeForReport(c.buffer)}"');
        }
        if (frozen == null &&
            _fullParseStopsAtTerminatedLine(c.buffer, options)) {
          final String norm = normalizeMarkdownSource(c.buffer);
          final bool unclosedOpener =
              hasFrontmatterOpenerLine(norm) &&
              e.parse(c.buffer).frontmatter == null;
          if (!unclosedOpener) {
            frozen = now;
            stoppedStreams++;
          }
        }
      }
      if (watch._fullTokens >= options.effectiveBudgets.maxTokens) {
        tokenBudgetStreams++;
      }
    }
    // Coverage floors: 208 streams stop and 97 reach the token budget with
    // seed 7.
    expect(stoppedStreams, greaterThan(150));
    expect(tokenBudgetStreams, greaterThan(60));
  });
}
