// The debug-build work counters: every counting helper installs its counter
// for the synchronous extent of its action, every counted site reports into
// it, and nesting, throwing and asynchronous actions behave as stated on
// `DebugCounterSlot`.
//
// Each test names the mutation that fails it.
import 'package:markdown_engine/markdown_engine.dart';
import 'package:markdown_engine/src/ast.dart'
    show
        LineQueryWork,
        countBlockContentHashCacheTouches,
        countBlockContentHashComputations,
        countLineQueryWork;
import 'package:markdown_engine/src/block_parser.dart'
    show countFigcaptionStartTagReads;
import 'package:markdown_engine/src/debug_counters.dart';
import 'package:markdown_engine/src/document.dart'
    show countCrOffsetIndexBuilds;
import 'package:markdown_engine/src/float_hosts.dart'
    show countFloatHostBlockWalks, floatHostIndicesOf;
import 'package:markdown_engine/src/inline_parser.dart'
    show
        ReusableParagraphInlineResolver,
        countGithubInlineRuleSteps,
        countInlineHtmlPairingSteps,
        countInlineHtmlScanSteps,
        countDecodedRunScratchAllocations,
        countMappedSpans,
        countOutOfLineTableCells,
        countParenMathScanSteps,
        countRunRecordingReads,
        countTrackedCollections,
        countWhitespaceFreeScriptSets;
import 'package:markdown_engine/src/rendered_text.dart'
    show countRenderedTextNodeVisits;
import 'package:markdown_engine/src/text_source_map.dart'
    show TextSourceMap, TextSourceMapBuilder, countMappedSpanSteps;
import 'package:test/test.dart';

const MarkdownEngine _engine = MarkdownEngine();

void main() {
  // Mutations, each red on the helper named: remove the count at one site
  // (for example the body of `_countInlineHtmlScanSteps`), or make a helper
  // run its action in a microtask (`scheduleMicrotask` inside `run`), which
  // leaves every count at 0.
  group('every counting helper sees the work its action reaches', () {
    test('GitHub inline rule steps', () {
      final (_, int steps) = countGithubInlineRuleSteps(
        () => _engine.parse(
          r'a $x$ b H~2 O~',
          options: const MarkdownOptions(
            mathSyntax: MarkdownMathSyntax.github,
            scriptRule: MarkdownScriptRule.tight,
          ),
        ),
      );
      expect(steps, greaterThan(0));
    });

    test(r'the \( scan', () {
      final (_, int steps) = countParenMathScanSteps(
        () => _engine.parse(
          r'a \(x\) b',
          options: const MarkdownOptions(mathSyntax: MarkdownMathSyntax.both),
        ),
      );
      expect(steps, greaterThan(0));
    });

    test('inline HTML pairing', () {
      final (_, int steps) = countInlineHtmlPairingSteps(
        () => _engine.parse(
          'x <mark>y</mark> z',
          options: const MarkdownOptions.github().copyWith(
            htmlTagSet: MarkdownHtmlTagSet.engine,
          ),
        ),
      );
      expect(steps, greaterThan(0));
    });

    test('inline HTML closer scans', () {
      final (_, int steps) = countInlineHtmlScanSteps(
        () => _engine.parse('press <kbd>Ctrl</kbd> now'),
      );
      expect(steps, greaterThan(0));
    });

    test('CR offset index builds', () {
      final MarkdownDocument doc = _engine.parse('# A\r\n\r\nb\r\nc\r\n');
      final (_, int builds) = countCrOffsetIndexBuilds(
        () => doc.sourceOffsetOf(6),
      );
      expect(builds, 1);
    });

    test('content hash computations and cache touches', () {
      final MarkdownBlockNode block = _engine.parse('one\n').blocks.single;
      final (_, int touches) = countBlockContentHashCacheTouches(
        () => countBlockContentHashComputations(() => block.contentHash),
      );
      final (_, int computed) = countBlockContentHashComputations(
        () => _engine.parse('two\n').blocks.single.contentHash,
      );
      expect(touches, greaterThan(0));
      expect(computed, 1);
    });

    test('line query span reads', () {
      final MarkdownDocument doc = _engine.parse('- a\n- b\n\n> c\n');
      final (_, LineQueryWork work) = countLineQueryWork(
        () => doc.blockPathAtLine(4),
      );
      expect(work.childSpanReads, greaterThan(0));
    });

    test('mapped span lookups', () {
      // The text `a *b*\nc *d*\ne` of the quote `> a *b*\n> c *d*\n> e`:
      // one copy piece per line, so a lookup searches a three-pair table.
      final TextSourceMap map =
          (TextSourceMapBuilder()
                ..copy(2, 6)
                ..copy(10, 6)
                ..copy(18, 1))
              .build(relativeTo: 0);
      final (_, int steps) = countMappedSpanSteps(
        () => ReusableParagraphInlineResolver(const MarkdownOptions()).parse(
          'a *b*\nc *d*\ne',
          const SourceSpan(
            startOffset: 0,
            endOffset: 19,
            startLine: 1,
            endLine: 3,
          ),
          sourceMap: map,
          normalizedSource: '> a *b*\n> c *d*\n> e',
        ),
      );
      expect(steps, greaterThan(0));
    });

    test('mapped spans', () {
      // The text `a *b*` of the quote `> a *b*`, bound through a one-pair
      // table, whose lookups take no search step.
      final TextSourceMap map = (TextSourceMapBuilder()..copy(2, 5)).build(
        relativeTo: 0,
        identityBase: 0,
      );
      expect(map.segs, hasLength(2));
      final (_, int mapped) = countMappedSpans(
        () => ReusableParagraphInlineResolver(const MarkdownOptions()).parse(
          'a *b*',
          const SourceSpan(
            startOffset: 0,
            endOffset: 7,
            startLine: 1,
            endLine: 1,
          ),
          sourceMap: map,
        ),
      );
      expect(mapped, greaterThan(0));
    });

    test('sets of whitespace-free scripts', () {
      final (_, int sets) = countWhitespaceFreeScriptSets(
        () => _engine.parse('2^10^'),
      );
      expect(sets, greaterThan(0));
    });

    test('figcaption start tags read', () {
      final (_, int reads) = countFigcaptionStartTagReads(
        () => _engine.parse(
          '<figure>\n<figcaption>Cap</figcaption>\n</figure>\n',
        ),
      );
      expect(reads, greaterThan(0));
    });

    test('records of decoded runs', () {
      final (_, int records) = countDecodedRunScratchAllocations(
        () => _engine.parse('a &amp; www.x.com'),
      );
      expect(records, greaterThan(0));
    });

    test('rendered text node visits', () {
      final MarkdownDocument doc = _engine.parse('a *b* `c`\n');
      final (_, int visits) = countRenderedTextNodeVisits(
        () => doc.renderedTextOf(doc.blocks.single),
      );
      expect(visits, greaterThan(0));
    });

    // Mutation: remove `_floatHostBlockWalks.current?.count++` in
    // `float_hosts.dart` (red: both outer and inner walk counts stay 0).
    test('float host block walks', () {
      const MarkdownOptions options = MarkdownOptions.github();
      final MarkdownDocument doc1 = _engine.parse(
        'a <img align="left" src="a.png">\n',
        options: options,
      );
      final MarkdownDocument doc2 = _engine.parse(
        'b <img align="right" src="b.png">\n',
        options: options,
      );
      final MarkdownDocument doc3 = _engine.parse('c\n', options: options);

      int innerWalks = -1;
      final (_, int outerWalks) = countFloatHostBlockWalks(() {
        expect(floatHostIndicesOf(doc1), <int>[0]);
        final (List<int> nestedHosts, int nested) = countFloatHostBlockWalks(
          () => floatHostIndicesOf(doc2),
        );
        expect(nestedHosts, <int>[0]);
        innerWalks = nested;
        expect(
          () => countFloatHostBlockWalks<void>(() => throw StateError('boom')),
          throwsStateError,
        );
        expect(floatHostIndicesOf(doc3), isEmpty);
      });
      expect(innerWalks, 1);
      expect(outerWalks, 2);
    });
  });

  // A block with no recorded runs and no escaped smart punctuation merges
  // its text with no bookkeeping, whether the scanner records runs is read
  // when the options or abbreviations change rather than at each block, and
  // a table cell that is its own source run with no unescaped pipe is
  // resolved in place.
  group('inline collection, run recording and table cells', () {
    // Mutation: collect every block through the tracked loop (red: the
    // plain inputs count collections).
    test('only a block with runs or escaped smart punctuation tracks its '
        'merges', () {
      const MarkdownOptions commonMark = MarkdownOptions.commonMark();
      int tracked(String source, [MarkdownOptions? options]) =>
          countTrackedCollections(
            () => _engine.parse(source, options: options),
          ).$2;
      expect(tracked('*a* b **c** [d](e) `f` _g_ ~~h~~'), 0);
      expect(tracked(r'\*x\* *b* c', commonMark), 0);
      expect(tracked(r'\"a\" *b*', commonMark), 0);
      // An escape records a run under the default options, which cut text
      // in the extended autolink pass, and an escaped quote is kept as
      // written under smart punctuation.
      final (MarkdownDocument escaped, int escapedTracked) =
          countTrackedCollections(() => _engine.parse(r'\*x\* *b* c'));
      expect(escapedTracked, greaterThan(0));
      expect(escaped.toHtml(), '<p>*x* <em>b</em> c</p>\n');
      final (MarkdownDocument quoted, int quotedTracked) =
          countTrackedCollections(() => _engine.parse(r'\"a\" *b* "c"'));
      expect(quotedTracked, greaterThan(0));
      expect(
        quoted.toHtml(),
        '<p>&quot;a&quot; <em>b</em> \u201cc\u201d</p>\n',
      );
    });

    // Mutation: read the options and abbreviations at each scanner reset
    // (red: one read per block).
    test('whether a scanner records runs is read per document', () {
      int reads(int blocks, MarkdownOptions options) => countRunRecordingReads(
        () => _engine.parse(
          List<String>.filled(blocks, 'a *b* c').join('\n\n'),
          options: options,
        ),
      ).$2;
      for (final MarkdownOptions options in <MarkdownOptions>[
        const MarkdownOptions(),
        const MarkdownOptions.commonMark(),
      ]) {
        final int few = reads(10, options);
        expect(few, inInclusiveRange(1, 3));
        expect(reads(400, options), few);
      }
      // A document's abbreviations still turn recording on for its blocks.
      final MarkdownDocument doc = _engine.parse(
        '*[HTML]: Hyper Text\n\nHTML \\*x\\* www.a.com',
        options: const MarkdownOptions.extended(),
      );
      expect(doc.toHtml(), contains('<abbr title="Hyper Text">HTML</abbr>'));
    });

    // Mutation: resolve every cell out of line (red: the plain table counts
    // its six cells).
    test('a table cell with no unescaped pipe resolves in place', () {
      int outOfLine(String source) => countOutOfLineTableCells(
        () => _engine.parse(source, options: const MarkdownOptions.gfm()),
      ).$2;
      expect(outOfLine('| a | `b` |\n|---|---|\n| *c* | d |\n| e | f |'), 0);
      // The cell holding `\|` and the cell the last row lacks.
      expect(outOfLine('| a | b \\| c |\n|---|---|\n| d | e |\n| f |'), 2);
    });
  });

  group('the tight script check takes linear steps', () {
    int steps(String source) =>
        countGithubInlineRuleSteps(() => _engine.parse(source)).$2;

    // The check runs under the default options for both script kinds; each
    // input is measured at a size and at its double, so a quadratic check
    // shows as a fourfold count.
    void expectLinear(String Function(int n) build) {
      final String small = build(2000);
      final String large = build(4000);
      final int a = steps(small);
      final int b = steps(large);
      expect(a, inInclusiveRange(1, 3 * small.length), reason: 'size 2000');
      expect(b, inInclusiveRange(1, 3 * large.length), reason: 'size 4000');
      expect(b, lessThanOrEqualTo(2 * a + 64), reason: '$a then $b');
    }

    // Mutation: skip adding a superscript to `_whitespaceFreeScripts`, so
    // every enclosing level of the nested runs rereads the text inside it.
    test('spaced, tight and nested caret runs', () {
      // Every caret of `x^a ` opens and closes, and each span it would close
      // holds a space; `^a` pairs as tight superscripts.
      expectLinear((int n) => 'x^a ' * n);
      expectLinear((int n) => '^a' * n + '^');
      for (final (String open, String close) in <(String, String)>[
        ('(^a', 'a^)'),
        ('(~a(^a', 'a^)a~)'),
      ]) {
        expectLinear((int n) => '${open * 30}${'x' * n}${close * 30}');
      }
      expect(
        _engine.parse('(^a(^axa^)a^)').toHtml().trim(),
        '<p>(<sup>a(<sup>axa</sup>)a</sup>)</p>',
      );
      expect(
        _engine.parse('x^a x^a x^a ').toHtml().trim(),
        '<p>x^a x^a x^a</p>',
      );
    });

    // The set of whitespace-free scripts is made once in the scanner's
    // life and emptied for each block; a block forming no script reads
    // nothing of it. Mutation: drop the set at each block (red: one set
    // per block with a script).
    test('one set of whitespace-free scripts serves every block', () {
      final (MarkdownDocument doc, int sets) = countWhitespaceFreeScriptSets(
        () => _engine.parse('2^10^\n\nH~2~O\n\nplain\n\nx^a^ y^b^\n'),
      );
      expect(sets, 1);
      expect(
        doc.toHtml(),
        '<p>2<sup>10</sup></p>\n<p>H<sub>2</sub>O</p>\n<p>plain</p>\n'
        '<p>x<sup>a</sup> y<sup>b</sup></p>\n',
      );
      expect(
        countWhitespaceFreeScriptSets(() => _engine.parse('plain *a*')).$2,
        0,
      );
    });
  });

  // A figure reads the start tag of the caption it takes once, with the
  // caption's body and its close tag in the same pass, on the path where
  // the caption shares a chunk with other lines and on the path where it is
  // a chunk of its own. Mutation: read the start tag again to find the body
  // after finding the element's end (red: two reads per caption).
  group('a figure reads its caption once', () {
    test('a caption between an image line and the close tag', () {
      const String source =
          '<figure>\n'
          '  <img src="a.png" alt="A">\n'
          '  <figcaption>Figure 1: <em>one</em> pass.</figcaption>\n'
          '</figure>\n';
      final (MarkdownDocument doc, int reads) = countFigcaptionStartTagReads(
        () => _engine.parse(source),
      );
      expect(reads, 1);
      expect(
        doc.toHtml(),
        '<figure>\n  <img src="a.png" alt="A">\n'
        '<figcaption>Figure 1: <em>one</em> pass.</figcaption>\n'
        '</figure>\n',
      );
    });

    test('a caption in a chunk of its own', () {
      const String source =
          '<figure>\n\n![a](a.png)\n\n'
          '<figcaption title="x">Cap</figcaption>\n\n</figure>\n';
      final (MarkdownDocument doc, int reads) = countFigcaptionStartTagReads(
        () => _engine.parse(source),
      );
      expect(reads, 1);
      expect(
        doc.toHtml(),
        '<figure>\n<p><img src="a.png" alt="a" /></p>\n'
        '<figcaption>Cap</figcaption>\n</figure>\n',
      );
    });
  });

  group('DebugCounterSlot', () {
    // Mutation: restore the outer counter before the inner action ends (set
    // `current = outer` ahead of `action()`), so the inner steps reach the
    // outer counter.
    test('an inner counter of the same kind hides the outer one, which '
        'resumes afterwards', () {
      final DebugCounterSlot<DebugStepCount> slot =
          DebugCounterSlot<DebugStepCount>();
      void step() => slot.current?.count++;
      final DebugStepCount outer = DebugStepCount();
      final DebugStepCount inner = DebugStepCount();
      slot.run(outer, () {
        step();
        slot.run(inner, () {
          step();
          step();
          step();
        });
        step();
      });
      step();
      expect(outer.count, 2);
      expect(inner.count, 3);
      expect(slot.current, isNull);
    });

    // Mutation: drop the `finally` (restore only after a normal return).
    test('an action that throws restores the counter it found', () {
      final DebugCounterSlot<DebugStepCount> slot =
          DebugCounterSlot<DebugStepCount>();
      final DebugStepCount outer = DebugStepCount();
      slot.run(outer, () {
        expect(
          () => slot.run(DebugStepCount(), () => throw StateError('x')),
          throwsStateError,
        );
        expect(slot.current, same(outer));
      });
      expect(slot.current, isNull);
    });

    // Mutation: drop the assertion on the action's result.
    test('an action that returns a Future fails the assertion', () {
      final DebugCounterSlot<DebugStepCount> slot =
          DebugCounterSlot<DebugStepCount>();
      expect(
        () => slot.run(DebugStepCount(), () async => 1),
        throwsA(isA<AssertionError>()),
      );
      expect(slot.current, isNull);
    });
  });
}
