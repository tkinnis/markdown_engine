// `MarkdownMathSyntax.both`: every `github` form read as `github` reads it,
// plus the `engine` backslash forms `\(...\)` and `\[...\]` on what is left.
//
// Each test names the one-line mutation that fails it.
import 'dart:io';

import 'package:markdown_engine/markdown_engine.dart';
import 'package:markdown_engine/src/inline_parser.dart'
    show
        countGithubInlineRuleSteps,
        countInlineHtmlPairingSteps,
        countParenMathScanSteps;
import 'package:test/test.dart';

import '../../../tool/src/github_corpus.dart';
import '../../../tool/src/github_html_normalizer.dart';
import 'support/repo_root.dart';

const MarkdownEngine _engine = MarkdownEngine();

const MarkdownOptions _both = MarkdownOptions(
  mathSyntax: MarkdownMathSyntax.both,
);
const MarkdownOptions _github = MarkdownOptions(
  mathSyntax: MarkdownMathSyntax.github,
);
const MarkdownOptions _engineMath = MarkdownOptions();

String _html(String source, [MarkdownOptions options = _both]) =>
    _engine.parse(source, options: options).toHtml().trim();

String _math(String latex) =>
    '<span class="math math-inline">\$$latex\$</span>';

/// The inline math nodes of [doc] as `start:end:latex`, in source order.
List<String> _inlineMath(MarkdownDocument doc) {
  final List<String> out = <String>[];
  void walk(List<MarkdownInlineNode> nodes) {
    for (final MarkdownInlineNode n in nodes) {
      if (n is MathInlineNode) {
        out.add('${n.span.startOffset}:${n.span.endOffset}:${n.latex}');
      } else if (n is LinkNode) {
        walk(n.children);
      }
    }
  }

  for (final MarkdownBlockNode b in doc.blocks) {
    if (b is ParagraphNode) {
      walk(b.children);
    }
  }
  return out;
}

void main() {
  group('block forms', () {
    // Mutation: write `readsBackslashForms` as `== MarkdownMathSyntax.engine`
    // or `readsGithubForms` as `== MarkdownMathSyntax.github`.
    test('bracket lines, math fences and dollar lines are display math', () {
      MarkdownBlockNode only(String s) =>
          _engine.parse(s, options: _both).blocks.single;
      expect((only('\\[\nx\n\\]') as MathBlockNode).latex, 'x');
      expect((only('```math\ny\n```') as MathBlockNode).latex, 'y');
      expect((only('~~~MATH\nz\n~~~') as MathBlockNode).latex, 'z');
      expect(only('    ```math\n    x\n    ```'), isA<CodeBlockNode>());
      expect((only('\$\$\nw\n\$\$') as MathBlockNode).latex, 'w');
      final List<MarkdownBlockNode> split = _engine
          .parse('para\n\\[\nx\n\\]', options: _both)
          .blocks;
      expect(split, hasLength(2));
      expect(split[0], isA<ParagraphNode>());
      expect((split[1] as MathBlockNode).latex, 'x');
    });

    // Mutation: build `_bracketDisplayMath` from `readsGithubForms`, so the
    // engine reads `\[` lines literally; the `\[` block keeps the engine's
    // closing-line rule, so only `\]` closes it.
    test('a bracket block opens only before a closing line', () {
      expect(_html('\\[\nx'), '<p>[\nx</p>');
      expect(
        _html('\\[\n\$\$\nx\n\\]'),
        _html('\\[\n\$\$\nx\n\\]', _engineMath),
      );
      expect(
        _html('para \$\$a\n\\[\nx\n\\]\nb\$\$'),
        '<p>para \$\$a</p>\n<div class="math math-display">\$\$\nx\n\$\$</div>'
        '\n<p>b\$\$</p>',
      );
    });
  });

  group('GitHub superset over the recorded corpus', () {
    final String root = repoRoot;
    final GithubCorpusManifest manifest = loadGithubCorpusManifest(
      '$root/corpus/github/manifest.json',
    );
    final List<GithubCorpusFixture> fixtures = manifest.fixtures
        .where(
          (GithubCorpusFixture f) =>
              f.targetCard == 'engine-github-inline-rules' ||
              f.id == 'comment-extensions-alerts-math-details-kbd',
        )
        .toList();

    // Mutation: build `_mathWalk` from `== MarkdownMathSyntax.github`, so
    // `both` reads `$` with the engine's scan.
    for (final GithubCorpusFixture f in fixtures) {
      test(f.id, () {
        final MarkdownOptions options = MarkdownOptions.gfm(
          alerts: true,
          alertPlacement: MarkdownAlertPlacement.topLevel,
          math: true,
          mathSyntax: MarkdownMathSyntax.both,
          detailsBlocks: true,
          kbd: true,
          inlineBreaks: true,
          headingSlugs: f.mode != 'gfm',
          softBreakAsHardBreak: f.id == 'comment-soft-break-br',
        );
        final String source = File('$root/${f.inputPath}').readAsStringSync();
        final String actual = normalizeGithubHtmlForComparison(
          _engine.renderToHtml(source, options: options),
          mode: f.mode,
        );
        if (f.id == 'math-escaped-parens-brackets') {
          expect(
            actual.trim(),
            '<p>Escaped parens ${_math('z')} and escaped brackets [w] '
            'remain prose rather than math.</p>',
          );
          return;
        }
        expect(
          actual,
          normalizeGithubHtmlForComparison(
            File('$root/${f.expectedPath}').readAsStringSync(),
            mode: f.mode,
          ),
        );
      });
    }
  });

  group('precedence', () {
    // Mutation: run `_resolveParenMathInActiveList` before the dollar walk
    // (fails `\(a $b\) c$`), resolve `\(` at scan time under `both` (fails
    // `$\(x\)$` and `$a \(b$ c\)`), or drop the `start < close` bound from
    // the `\(` walk's inner loop (fails `\(x\) and $y$`).
    test('dollar spans are read first and paren pairs fill in around them', () {
      expect(_html(r'$\(x\)$'), '<p>${_math(r'\(x\)')}</p>');
      expect(_html(r'$a \(b\) c$'), '<p>${_math(r'a \(b\) c')}</p>');
      expect(_html(r'$a \(b$ c\)'), '<p>${_math(r'a \(b')} c)</p>');
      expect(_html(r'\(a $b\) c$'), '<p>(a ${_math(r'b\) c')}</p>');
      expect(_html(r'\(x\) and $y$'), '<p>${_math('x')} and ${_math('y')}</p>');
      expect(_html(r'$x\)$ \(y\)'), '<p>${_math(r'x\)')} ${_math('y')}</p>');
    });

    // Mutation: drop the `_isGithubMathBarrier` check from the `\(` walk's
    // inner loop.
    test('a resolved construct between the two keeps them literal', () {
      expect(_html(r'\(a `b` c\)'), '<p>(a <code>b</code> c)</p>');
      expect(_html(r'\(a $`b`$ c\)'), '<p>(a ${_math('b')} c)</p>');
      expect(_html(r'\(a [x](u) b\)'), '<p>(a <a href="u">x</a> b)</p>');
      expect(_html(r'[\(x\)](u)'), '<p><a href="u">(x)</a></p>');
      expect(_html(r'![\(x\)](i.png)'), '<p><img src="i.png" alt="(x)" /></p>');
      expect(_html(r'\(a <b> c\)'), '<p>(a <b> c)</p>');
      expect(
        _html('\\(a [^1]\\)\n\n[^1]: n').split('\n').first,
        '<p>(a <sup class="footnote-ref"><a href="#fn-1" id="fnref-1" '
        'data-footnote-ref>1</a></sup>)</p>',
      );
      expect(_html(r'\(a <kbd>b</kbd> c\)'), '<p>(a <kbd>b</kbd> c)</p>');
      expect(
        _html(r'\(a <picture><img src="x.png"></picture> c\)'),
        '<p>(a <picture><img src="x.png" alt="" /></picture> c)</p>',
      );
    });

    // Mutation: omit `_updateHtmlAnchorState` from the `\(` walk.
    test('an open HTML anchor keeps a pair literal', () {
      expect(_html(r'<a href="u">\(x\)</a>'), '<p><a href="u">(x)</a></p>');
      expect(
        _html(r'<a href="u">x</a> \(y\)'),
        '<p><a href="u">x</a> ${_math('y')}</p>',
      );
    });

    // Mutation: break the `\(` walk's inner loop at a `SoftBreakNode` (fails
    // the first case) or at an item that `isDelimiter` (fails the second).
    test('line breaks and emphasis delimiters are not barriers', () {
      expect(_html('\\(a\nb\\)'), '<p>${_math('a\nb')}</p>');
      expect(_html(r'*a \(b* c\)'), '<p>*a ${_math('b* c')}</p>');
    });

    // Mutation: skip the nested-`\(` abort of `_tryHandleParenInlineMath`
    // for `both` only (`after == 0x28 && !readsGithubForms`).
    test('the closer rule is the engine rule', () {
      for (final String s in <String>[
        r'\(  \)',
        r'\(a \( b\)',
        r'\(a\\) b\)',
        r'\(x',
        r'\(x\)$',
      ]) {
        expect(_html(s), _html(s, _engineMath), reason: s);
      }
      expect(_html(r'\(a \( b\)'), '<p>(a ${_math('b')}</p>');
    });

    // Mutation: build `_mathWalk` from `== MarkdownMathSyntax.github`, so the
    // currency line reads the engine's `$` rule.
    test('escapes, inline brackets and currency read as under github', () {
      expect(_html(r'\$x\$ and \\(y\\)'), r'<p>$x$ and \(y\)</p>');
      expect(_html(r'a \[x\] b'), '<p>a [x] b</p>');
      expect(
        _html(r'costs $5 and $10, $$y$$'),
        '<p>costs \$5 and ${_math('10, ')}\$y\$\$</p>',
      );
    });
  });

  group('token budget', () {
    MarkdownOptions budgeted(MarkdownMathSyntax syntax, int maxTokens) =>
        MarkdownOptions(
          mathSyntax: syntax,
          budgets: MarkdownBudgets(maxTokens: maxTokens),
        );

    // The letters of [html] in order, tags removed.
    String letters(String html) =>
        html.replaceAll(RegExp('<[^>]*>'), '').replaceAll(RegExp('[^a-z]'), '');

    // Mutation: compare only the closer's start offset in
    // `_resolveParenMathInActiveList` (drop `endOffset == close + 2`), so a
    // truncation tail that starts at the `\)` is spliced into the math node.
    test('a truncation tail that starts at the closer does not pair', () {
      expect(
        _html(r'\(ab\)cd', budgeted(MarkdownMathSyntax.both, 2)),
        r'<p>(ab\)cd</p>',
      );
      expect(
        _html(r'\(ab\)cd', budgeted(MarkdownMathSyntax.github, 2)),
        r'<p>(ab\)cd</p>',
      );
    });

    // Mutation: the same as above; the sweep reaches the tail at several
    // budgets and positions, the first and the last pair of a line among
    // them.
    test('no budget loses source text', () {
      final List<String> failures = <String>[];
      for (final String s in <String>[
        r'\(ab\)cd',
        r'x\(ab\)cd',
        r'\(a b\) c \(d\)e',
        r'$p$ \(ab\)cd',
        r'\(ab\)',
      ]) {
        for (int t = 1; t <= 10; t++) {
          final String html = _html(s, budgeted(MarkdownMathSyntax.both, t));
          if (letters(html) != letters(s)) {
            failures.add('$s maxTokens=$t: $html');
          }
        }
      }
      expect(failures, isEmpty);
    });
  });

  // GitHub's file view and comments break these math shapes, which the
  // engine keeps whole under `MarkdownOptions.github()`; each is a row of
  // the manual's differences from GitHub.
  group('math kept whole', () {
    const MarkdownOptions github = MarkdownOptions.github();
    String display(String latex) =>
        '<div class="math math-display">\$\$\n$latex\n\$\$</div>';

    // Mutation: apply backslash escapes to display math source (the `\,`
    // loses its backslash).
    test('[difference: math-display-escapes] Markdown escapes stay in the '
        'formula', () {
      expect(
        _html('\$\$\n\\int e^{-x^2}\\,dx \\\\ y\n\$\$\n', github),
        display('\\int e^{-x^2}\\,dx \\\\ y'),
      );
    });

    // Mutation: let a list marker line close the display math block.
    test('[difference: math-display-list-lines] a line starting with a list '
        'marker stays in the formula', () {
      expect(
        _html(
          '\$\$\n\\begin{multline}\na + b \\\\\n+ e + f \\\\\n- i\n'
          '\\end{multline}\n\$\$\n',
          github,
        ),
        display(
          '\\begin{multline}\na + b \\\\\n+ e + f \\\\\n- i\n\\end{multline}',
        ),
      );
    });

    // Mutation: read indented `$$` lines in a list item as a paragraph.
    test('[difference: math-display-in-list-item] display math in a list '
        'item is typeset', () {
      expect(
        _html('- Item:\n\n  \$\$\n  a^2 + b^2 = c^2\n  \$\$\n', github),
        '<ul>\n<li>\n<p>Item:</p>\n${display('a^2 + b^2 = c^2')}\n</li>\n</ul>',
      );
    });

    // Mutation: read emphasis before the dollars.
    test('[difference: math-inline-markdown] Markdown syntax stays in an '
        'inline formula', () {
      expect(
        _html(r'$a*b$ and $c*d$', github),
        '<p>${_math('a*b')} and ${_math('c*d')}</p>',
      );
    });

    // Mutation: let a blank line close the display math block.
    test('[difference: math-display-blank-line] a blank line stays in the '
        'formula', () {
      expect(
        _html('\$\$\nx\n\ny\n\$\$\n\nafter\n', github),
        '${display('x\n\ny')}\n<p>after</p>',
      );
    });

    // Mutation: read an unclosed `$$` line as a paragraph.
    test('[difference: math-display-unclosed] a formula with no closing line '
        'runs to the end of its container', () {
      expect(
        _html('> \$\$\n> x\n>\n> y\n\nafter\n', github),
        '<blockquote>\n${display('x\n\ny')}\n</blockquote>\n<p>after</p>',
      );
    });
  });

  group('undefined footnotes', () {
    List<String> undefined(String s) => _engine
        .parse(s, options: _both)
        .undefinedFootnoteReferences
        .map((MarkdownFootnoteReference r) => r.label)
        .toList();

    // Mutation: omit the `\(` intervals from the compaction (keeps `8` in
    // both mixed cases), or append them after the dollar intervals instead
    // of merging (keeps `8` when the paren span comes first).
    test('a citation inside a paren span is dropped', () {
      expect(_html(r'\(a [^9]\)'), '<p>${_math('a [^9]')}</p>');
      expect(undefined(r'\(a [^9]\)'), isEmpty);
      expect(undefined(r'\(a\) [^9]'), <String>['9']);
      expect(undefined(r'$b [^7]$ \(c [^8]\) [^6]'), <String>['6']);
      expect(undefined(r'\(c [^8]\) [^5] $b [^7]$ [^6]'), <String>['5', '6']);
    });
  });

  group('entry points', () {
    final String fixture = readCorpusFile('extensions/math_syntaxes.md');
    final String source = '$fixture\n\\(a [^9]\\) and [^8]\n';

    // Mutation: build the controller's `ReusableBlockInlineResolver` from
    // `effectiveOptions.copyWith(mathSyntax: MarkdownMathSyntax.github)`.
    test('streaming at several chunk sizes equals the full parse', () {
      final String expected = _engine.parse(source, options: _both).toHtml();
      for (final int size in <int>[1, 3, 17, source.length]) {
        final StreamingMarkdownController c = StreamingMarkdownController(
          options: _both,
        );
        for (int i = 0; i < source.length; i += size) {
          c.append(
            source.substring(
              i,
              i + size > source.length ? source.length : i + size,
            ),
          );
        }
        expect(c.finish().toHtml(), expected, reason: 'chunk $size');
      }
      final StreamingMarkdownController replaced = StreamingMarkdownController(
        options: _both,
      )..replaceText(source);
      expect(replaced.finish().toHtml(), expected);
    });

    // Mutation: build the controller's `ReusableNormalizedBlockParser` from
    // `effectiveOptions.copyWith(mathSyntax: MarkdownMathSyntax.engine)`.
    test('an open bracket block streams as the full parse reads it', () {
      final StreamingMarkdownController c = StreamingMarkdownController(
        options: _both,
      );
      c.append('\\[\nx\n');
      expect(c.document.blocks.single, isA<ParagraphNode>());
      expect(
        c.document.toHtml(),
        _engine.parse('\\[\nx\n', options: _both).toHtml(),
      );
      c.append('\\]\n');
      final MarkdownDocument done = c.finish();
      expect(done.blocks.single, isA<MathBlockNode>());
      expect(
        done.toHtml(),
        _engine.parse('\\[\nx\n\\]\n', options: _both).toHtml(),
      );
      final StreamingMarkdownController fence = StreamingMarkdownController(
        options: _both,
      )..append('```math\nx^');
      expect(fence.document.blocks.single, isA<MathBlockNode>());
      expect(fence.finish().blocks.single, isA<MathBlockNode>());
    });

    // Mutation: drop `mathSyntax` from `MarkdownOptions.==`, so the switch
    // from `github` reuses the blocks parsed under it.
    test('an incremental edit that closes a pair equals the full parse', () {
      const IncrementalMarkdownParser parser = IncrementalMarkdownParser();
      const String base = 'a \\(x\\) b \\(y\n\nTail\n';
      final IncrementalParseResult github = parser.parseIncremental(
        base,
        options: _github,
      );
      final IncrementalParseResult one = parser.parseIncremental(
        base,
        previousResult: github,
        edit: const MarkdownTextEdit.lengths(
          startOffset: 0,
          deletedLength: 0,
          insertedLength: 0,
        ),
        options: _both,
      );
      expect(
        one.document.toHtml(),
        _engine.parse(base, options: _both).toHtml(),
      );
      expect(one.document.toHtml(), contains(_math('x')));
      const String edited = 'a \\(x\\) b \\(y\\)\n\nTail\n';
      final IncrementalParseResult two = parser.parseIncremental(
        edited,
        previousResult: one,
        edit: const MarkdownTextEdit.lengths(
          startOffset: 13,
          insertedLength: 2,
        ),
        options: _both,
      );
      expect(
        two.document.toHtml(),
        _engine.parse(edited, options: _both).toHtml(),
      );
      expect(two.document.toHtml(), contains(_math('y')));
      expect(
        two.document.blocks.first.contentIdentity,
        isNot(one.document.blocks.first.contentIdentity),
      );
    });
  });

  group('linear step counts', () {
    // Mutation: drop the nested-`\(` abort (`if (after == 0x28) return
    // null;`) from `_tryHandleParenInlineMath`: every opener scans to the
    // final `\)`, succeeds and resumes at its content.
    test('a run of openers reads each code unit a bounded number of times', () {
      final String s = r'\(a ' * 5000 + r'\)';
      final (MarkdownDocument doc, int steps) = countParenMathScanSteps(
        () => _engine.parse(s, options: _both),
      );
      expect(steps, inInclusiveRange(1, 3 * s.length));
      expect(doc.toHtml().trim(), '<p>${'(a ' * 4999}${_math('a')}</p>');
    });

    // Mutation: restart the `\(` walk from `_activeHead` after a splice, so
    // each pair rescans every item before it.
    test('many pairs take one walk', () {
      final String s = r'\(x\) ' * 5000;
      final (MarkdownDocument doc, int steps) = countGithubInlineRuleSteps(
        () => _engine.parse(s, options: _both),
      );
      expect(steps, inInclusiveRange(1, 3 * s.length));
      expect(_inlineMath(doc), hasLength(5000));
    });

    // Mutation: make the inline HTML pairing helper install its counter in
    // the `\(` scan's slot (`_parenMathScanSteps.run` in
    // `countInlineHtmlPairingSteps`), or the reverse; the steps of one then
    // land in the other's count.
    test('the `\\(` scan and inline HTML pairing count apart', () {
      const MarkdownOptions options = MarkdownOptions(
        mathSyntax: MarkdownMathSyntax.both,
        resolveHtml: true,
      );
      final String math = r'\(a ' * 200 + r'\)';
      final String html = 'x ${'<b>' * 200}';
      final String both = '$math\n\n$html';
      int paren(String s) =>
          countParenMathScanSteps(() => _engine.parse(s, options: options)).$2;
      int pairing(String s) => countInlineHtmlPairingSteps(
        () => _engine.parse(s, options: options),
      ).$2;

      expect(paren(math), greaterThan(0));
      expect(pairing(html), greaterThan(0));
      expect(paren(both), paren(math));
      expect(pairing(both), pairing(html));
    });

    // Mutation: make `countParenMathScanSteps` install its counter in the
    // GitHub math walk's slot (`_inlineRuleSteps.run`), or the reverse; the
    // `$` walk's steps then land in the `\(` scan's count.
    test('the `\\(` scan and the GitHub math walk count apart', () {
      const String dollars = r'$x$ and $y$';
      int paren(String s) =>
          countParenMathScanSteps(() => _engine.parse(s, options: _both)).$2;
      int github(String s) =>
          countGithubInlineRuleSteps(() => _engine.parse(s, options: _both)).$2;

      expect(_inlineMath(_engine.parse(dollars, options: _both)), <String>[
        '0:3:x',
        '8:11:y',
      ]);
      expect(github(dollars), greaterThan(0));
      expect(paren(dollars), 0);
      // Each scan reads from its `\(` through the `\)` that closes it.
      expect(paren(r'\(ab\) \(c\)'), r'\(ab\)'.length + r'\(c\)'.length);
    });
  });

  group('exhaustive differential', () {
    const List<String> tokens = <String>[
      r'$',
      r'\(',
      r'\)',
      '`',
      'a',
      ' ',
      '[',
      '](u)',
    ];
    final List<String> inputs = <String>[];
    void build(String prefix, int depth) {
      if (prefix.isNotEmpty) {
        inputs.add(prefix);
      }
      if (depth == 5) {
        return;
      }
      for (final String t in tokens) {
        build('$prefix$t', depth + 1);
      }
    }

    build('', 0);

    // Mutation: run the `\(` walk before the dollar walk, build `_mathWalk`
    // from `== MarkdownMathSyntax.github` (the engine's `$` scan under
    // `both`), or resolve `\(` at scan time under `both`.
    test('both extends github and keeps every reading the parents share', () {
      expect(inputs, hasLength(37448));
      final List<String> failures = <String>[];
      for (final String s in inputs) {
        final MarkdownDocument g = _engine.parse(s, options: _github);
        final MarkdownDocument b = _engine.parse(s, options: _both);
        final String gHtml = g.toHtml();
        final String bHtml = b.toHtml();
        if (!s.contains(r'\(') && gHtml != bHtml) {
          failures.add('(a) $s');
        }
        final Set<String> bMath = _inlineMath(b).toSet();
        for (final String m in _inlineMath(g)) {
          if (!bMath.contains(m)) {
            failures.add('(b) $s: $m');
          }
        }
        if (s.contains(r'\(')) {
          final String eHtml = _engine.parse(s, options: _engineMath).toHtml();
          if (eHtml == gHtml && bHtml != gHtml) {
            failures.add('(c) $s');
          }
        }
      }
      expect(failures.take(20).toList(), isEmpty);
    });
  });
}
