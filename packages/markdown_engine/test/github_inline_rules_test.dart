// GitHub inline and block rules selected through `MarkdownOptions`
// (`mathSyntax`, `alertPlacement`, `scriptRule`, `softBreakAsHardBreak`).
//
// Each test names the one-line mutation that fails it.
import 'dart:io';

import 'package:markdown_engine/markdown_engine.dart';
import 'package:markdown_engine/src/inline_parser.dart'
    show countGithubInlineRuleSteps;
import 'package:test/test.dart';

import '../../../tool/src/github_corpus.dart';
import '../../../tool/src/github_html_normalizer.dart';
import 'support/repo_root.dart';

const MarkdownEngine _engine = MarkdownEngine();

const MarkdownOptions _ghMath = MarkdownOptions(
  mathSyntax: MarkdownMathSyntax.github,
);
const MarkdownOptions _ghAlerts = MarkdownOptions(
  alertPlacement: MarkdownAlertPlacement.topLevel,
);
const MarkdownOptions _anyStrike = MarkdownOptions(
  gfmStrikethrough: false,
  scriptRule: MarkdownScriptRule.any,
);
const MarkdownOptions _tight = MarkdownOptions(
  scriptRule: MarkdownScriptRule.tight,
);
const MarkdownOptions _tightNoStrike = MarkdownOptions(
  scriptRule: MarkdownScriptRule.tight,
  gfmStrikethrough: false,
);

String _html(String source, [MarkdownOptions options = _ghMath]) =>
    _engine.parse(source, options: options).toHtml().trim();

String _math(String latex) =>
    '<span class="math math-inline">\$$latex\$</span>';

int _count(String source, MarkdownOptions options) {
  final (MarkdownDocument _, int steps) = countGithubInlineRuleSteps(
    () => _engine.parse(source, options: options),
  );
  return steps;
}

void main() {
  group('corpus fixtures of engine-github-inline-rules', () {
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

    test('the card owns thirteen fixtures plus the comment fixture', () {
      expect(fixtures, hasLength(14));
    });

    for (final GithubCorpusFixture f in fixtures) {
      // Mutation: drop `mathSyntax`, `alertPlacement` or `softBreakAsHardBreak`
      // from `_github` and the fixture of that rule renders differently.
      test(f.id, () {
        final MarkdownOptions options = MarkdownOptions.gfm(
          alerts: true,
          alertPlacement: MarkdownAlertPlacement.topLevel,
          math: true,
          mathSyntax: MarkdownMathSyntax.github,
          detailsBlocks: true,
          kbd: true,
          inlineBreaks: true,
          headingSlugs: f.mode != 'gfm',
          softBreakAsHardBreak: f.id == 'comment-soft-break-br',
        );
        final String source = File('$root/${f.inputPath}').readAsStringSync();
        final String expected = File(
          '$root/${f.expectedPath}',
        ).readAsStringSync();
        expect(
          normalizeGithubHtmlForComparison(
            _engine.renderToHtml(source, options: options),
            mode: f.mode,
          ),
          normalizeGithubHtmlForComparison(expected, mode: f.mode),
        );
      });
    }
  });

  group('defaults keep the engine rules', () {
    // Mutation: change any new option default to its GitHub value, set any
    // preset's `mathSyntax` to `MarkdownMathSyntax.both`, or keep
    // `MarkdownScriptRule.any` in any one constructor.
    test('explicit defaults equal the implicit ones', () {
      const MarkdownOptions explicit = MarkdownOptions(
        mathSyntax: MarkdownMathSyntax.engine,
        alertPlacement: MarkdownAlertPlacement.anyDepth,
        scriptRule: MarkdownScriptRule.tight,
        softBreakAsHardBreak: false,
      );
      expect(const MarkdownOptions(), explicit);
      expect(const MarkdownOptions().hashCode, explicit.hashCode);
      expect(
        const MarkdownOptions.extended(),
        const MarkdownOptions.extended(),
      );
      expect(
        const MarkdownOptions.commonMark().mathSyntax,
        MarkdownMathSyntax.engine,
      );
      expect(const MarkdownOptions.gfm().mathSyntax, MarkdownMathSyntax.engine);
      expect(
        const MarkdownOptions.extended().mathSyntax,
        MarkdownMathSyntax.engine,
      );
      expect(
        const MarkdownOptions.github().mathSyntax,
        MarkdownMathSyntax.github,
      );
      expect(
        const MarkdownOptions.githubComment().mathSyntax,
        MarkdownMathSyntax.github,
      );
      for (final MarkdownOptions o in <MarkdownOptions>[
        const MarkdownOptions(),
        const MarkdownOptions.extended(),
        const MarkdownOptions.gfm(),
        const MarkdownOptions.commonMark(),
        const MarkdownOptions.github(),
        const MarkdownOptions.githubComment(),
      ]) {
        expect(o.scriptRule, MarkdownScriptRule.tight, reason: '$o');
      }
    });

    // Mutation: omit one of the four fields from `==`, `hashCode` or
    // `copyWith`; dropping `mathSyntax` from `==` also lets `plan` reuse the
    // blocks parsed under `github` for `both`.
    test('every new field takes part in equality, hashing and copyWith', () {
      const MarkdownOptions base = MarkdownOptions();
      final List<MarkdownOptions> changed = <MarkdownOptions>[
        base.copyWith(mathSyntax: MarkdownMathSyntax.github),
        base.copyWith(mathSyntax: MarkdownMathSyntax.both),
        base.copyWith(alertPlacement: MarkdownAlertPlacement.topLevel),
        base.copyWith(scriptRule: MarkdownScriptRule.any),
        base.copyWith(softBreakAsHardBreak: true),
      ];
      for (final MarkdownOptions o in changed) {
        expect(o, isNot(base));
        expect(o.hashCode, isNot(base.hashCode));
        expect(o.copyWith(), o);
      }
      const MarkdownOptions github = MarkdownOptions.github();
      final MarkdownOptions both = github.copyWith(
        mathSyntax: MarkdownMathSyntax.both,
      );
      expect(both, isNot(github));
      expect(both.hashCode, isNot(github.hashCode));
      const String source = 'a \\(x\\) b\n\nTail\n';
      expect(
        const IncrementalMarkdownParser().plan(
          _engine.parse(source, options: github),
          source,
          options: both,
        ),
        MarkdownReparsePlan.full,
      );
    });

    // Mutation: apply the GitHub branch of `_handleBackslash`,
    // `_tryOpenMathBlock` or `_buildBlock` when the option is `engine`.
    test('engine math, alert depth, strike and soft breaks are unchanged', () {
      const MarkdownOptions o = MarkdownOptions();
      expect(_html(r'a \(z\) b', o), contains('math-inline'));
      expect(_html('\\[\nw\n\\]', o), contains('math-display'));
      expect(_html('```math\nx\n```', o), contains('<pre><code'));
      expect(_html('- > [!NOTE]\n  > x', o), contains('markdown-alert-note'));
      expect(_html('~~struck~~', _anyStrike), '<p><del>struck</del></p>');
      expect(_html('a\nb', o), '<p>a\nb</p>');
    });
  });

  group('MarkdownMathSyntax.github', () {
    // Mutation: omit the `dCount == 2` branch of `_resolveGithubMathInActiveList`.
    test('inline double dollar', () {
      expect(
        _html(r'Inline display $$x + y = z$$ inside.'),
        '<p>Inline display ${_math('x + y = z')} inside.</p>',
      );
    });

    // Mutation: omit `options.mathSyntax.readsBackslashForms` in
    // `_handleBackslash` or `_bracketDisplayMath` at the display-math starter.
    test('backslash parentheses and brackets stay literal', () {
      expect(
        _html(r'Escaped \(z\) and \[w\] stay.'),
        '<p>Escaped (z) and [w] stay.</p>',
      );
      expect(_html('\\[\nx + 1\n\\]'), '<p>[\nx + 1\n]</p>');
    });

    // Mutation: disallow a trailing space before the closing `$`, stop
    // splitting a `$$` closer, or drop `!_isUnescapedDollarAt(dStart - 1)`
    // from the remainder of a split run.
    test('currency, spacing and digit rules', () {
      expect(
        _html(r'costs $5 and $10, $$y$$ inline'),
        '<p>costs \$5 and ${_math(r'10, ')}\$y\$\$ inline</p>',
      );
      expect(
        _html(
          r'Tight $x+1$, trailing space $a $, leading space $ b$, '
          r'adjacent digit $100$200, currency $5 and $10.',
        ),
        '<p>Tight ${_math('x+1')}, trailing space ${_math('a ')}, '
        'leading space \$ b\$, adjacent digit \$100\$200, '
        'currency \$5 and \$10.</p>',
      );
    });

    // Mutation: omit `_isBacktickMathOpener` from the walk or from the scan
    // break, so `$10` takes the opening `$` of the backtick span.
    test('backtick delimited math', () {
      expect(
        _html(r'math $`a^2`$ and costs $10 and $`a + b`$.'),
        '<p>math ${_math('a^2')} and costs \$10 and ${_math('a + b')}.</p>',
      );
      expect(
        _html(r'with `$` inside `$`x`$`.'),
        '<p>with <code>\$</code> inside <code>\$</code>x<code>\$</code>.</p>',
      );
    });

    // Mutation: omit the fenced `math` branch in `_buildBlock`.
    test('fenced math blocks, any case, not indented', () {
      final MarkdownDocument doc = _engine.parse(
        '```math\nx^2\n```\n\n~~~MATH\ny\n~~~\n\n    z\n',
        options: _ghMath,
      );
      expect(doc.blocks[0], isA<MathBlockNode>());
      expect((doc.blocks[0] as MathBlockNode).latex, 'x^2');
      expect(doc.blocks[1], isA<MathBlockNode>());
      expect(doc.blocks[2], isA<CodeBlockNode>());
    });

    // Mutation: emit a `MathInlineNode` before `_handleCloseBracket`, so the
    // link text loses its literal dollars.
    test('links and images keep dollars literal', () {
      expect(
        _html(r'[$`x + 1`$](https://example.org)'),
        '<p><a href="https://example.org">\$<code>x + 1</code>\$</a></p>',
      );
      expect(
        _html('[Buy *now \$10* or \$20](https://example.org)'),
        '<p><a href="https://example.org">Buy <em>now \$10</em> or \$20</a></p>',
      );
      expect(
        _html(r'[$a \* b &amp; c$](https://example.org)'),
        '<p><a href="https://example.org">\$a * b &amp; c\$</a></p>',
      );
      expect(
        _html('[\$\$z\$\$][ref]\n\n[ref]: https://example.org'),
        '<p><a href="https://example.org">\$\$z\$\$</a></p>',
      );
      final ImageNode image =
          (_engine
                          .parse(
                            '![alt \$x\$](https://example.org/i.png)',
                            options: _ghMath,
                          )
                          .blocks
                          .single
                      as ParagraphNode)
                  .children
                  .single
              as ImageNode;
      expect(image.alt, 'alt \$x\$');
      expect(image.children.whereType<MathInlineNode>(), isEmpty);
    });

    // Mutation: let `$...$` consume a `]` without `_handleCloseBracket`
    // popping the bracket stack.
    test('an unescaped bracket inside math never forms a link', () {
      expect(
        _html('[\$a ] b\$](https://example.org)'),
        '<p>[${_math('a ] b')}](<a href="https://example.org">'
        'https://example.org</a>)</p>',
      );
      expect(
        _html('[\$\$a ] b\$\$](https://example.org)'),
        '<p>[${_math('a ] b')}](<a href="https://example.org">'
        'https://example.org</a>)</p>',
      );
      expect(
        _html('![\$a ] b\$](https://example.org/i.png)'),
        '<p>![${_math('a ] b')}](<a href="https://example.org/i.png">'
        'https://example.org/i.png</a>)</p>',
      );
      expect(
        _html('${'[' * 64}\$a ] b\$[\$x\$](https://example.org)'),
        '<p>${'[' * 64}${_math('a ] b')}'
        '<a href="https://example.org">\$x\$</a></p>',
      );
      expect(
        _html(r'$[A, B] = AB - BA$ and [$x_1 + x_2$]'),
        '<p>${_math('[A, B] = AB - BA')} and [${_math('x_1 + x_2')}]</p>',
      );
      expect(
        _html('\$a [x](https://example.org) b\$'),
        '<p>\$a <a href="https://example.org">x</a> b\$</p>',
      );
      expect(
        _html('[lead \$[a, b]\$](https://example.org)'),
        '<p><a href="https://example.org">lead \$[a, b]\$</a></p>',
      );
    });

    // Mutation: read `input.codeUnitAt(dStart - 1) == 0x24` without
    // `_isUnescapedDollarAt`, keep the interior emphasis delimiters live, or
    // let a soft break stay inside a single `$...$`.
    test('escaped dollars, verbatim LaTeX and line breaks', () {
      expect(_html('*a \$b*c\$ d*'), '<p><em>a ${_math('b*c')} d</em></p>');
      expect(_html(r'\$$x$'), '<p>\$${_math('x')}</p>');
      expect(_html(r'\$$`a + b`$'), '<p>\$${_math('a + b')}</p>');
      expect(
        _html(r'$\{x_1\} + \$5 + 2*a + 3*b$'),
        '<p>${_math(r'\{x_1\} + \$5 + 2*a + 3*b')}</p>',
      );
      expect(_html('a \$\$x +\ny\$\$'), '<p>a ${_math('x +\ny')}</p>');
      expect(
        _html('costs \$50\nand \$ free'),
        '<p>costs \$50\nand \$ free</p>',
      );
    });

    // Mutation: track `<a` and `</a>` on the raw source instead of the
    // resolved items, or drop the `LinkNode`/`AnchorInlineNode` reset.
    test('an open HTML anchor suppresses math, a closed one does not', () {
      for (final String literal in <String>[
        '<a href=https://example.org/>\$x\$</a>',
        '<A HREF="https://example.org">\$x\$</A>',
        '<a/> \$x\$',
        '<a href="https://example.org">![alt </a>](https://example.org/i.png)'
            ' and \$x\$</a>',
      ]) {
        expect(_html(literal), isNot(contains('math-inline')), reason: literal);
      }
      for (final String math in <String>[
        '<a href="https://example.org/outer">see [y](https://example.org/inner)'
            '</a> and \$x\$',
        '<a href="https://example.org/1">one <a href="https://example.org/2">'
            'two</a> \$x\$',
        '![alt <a href="https://example.org">mid](https://example.org/i.png)'
            ' and \$x\$',
        '[text <a href="https://example.org/inner">here](https://example.org/'
            'outer) and \$x\$',
        '<a href="https://example.org">lead <a id="sec"></a> and \$x\$',
        '<a href="https://example.org/outer">see [y](https://example.org/inner)'
            ' and \$x\$',
      ]) {
        expect(_html(math), contains(_math('x')), reason: math);
      }
    });

    // Mutation: omit the `_ghUndefFnLocalStarts` compaction.
    test('an unmatched footnote citation inside math is dropped', () {
      final MarkdownDocument doc = _engine.parse(
        '> Math \$a[^0]\$ and [\$\$[^1]\$\$ and [^2]](https://example.org)',
        options: _ghMath,
      );
      expect(
        doc.undefinedFootnoteReferences.map(
          (MarkdownFootnoteReference r) => r.label,
        ),
        <String>['1', '2'],
      );
      final MarkdownDocument defined = _engine.parse(
        '[\$\$[^def]\$\$](https://example.org)\n\n[^def]: note',
        options: _ghMath,
      );
      final LinkNode link =
          (defined.blocks.first as ParagraphNode).children.single as LinkNode;
      expect(link.children.whereType<FootnoteRefNode>(), hasLength(1));
    });
  });

  group('MarkdownAlertPlacement.topLevel', () {
    String alertOrQuote(String source) {
      final String html = _html(source, _ghAlerts);
      return html.contains('markdown-alert') ? 'alert' : 'quote';
    }

    // Mutation: drop `isTopLevel || !_topLevelAlertsOnly` from `_buildBlock`.
    test('top-level quotes are alerts, nested ones are quotes', () {
      expect(alertOrQuote('> [!note]\n> body'), 'alert');
      expect(alertOrQuote('> [!NOTE] text\n>\n> more'), 'quote');
      expect(alertOrQuote('- > [!NOTE]\n  >\n  > body'), 'quote');
      expect(alertOrQuote('> > [!TIP]\n> >\n> > body'), 'quote');
      expect(
        alertOrQuote('Text[^1]\n\n[^1]: > [!NOTE]\n    > body\n'),
        'quote',
      );
    });

    // Mutation: omit `alerts: options.alerts && !_topLevelAlertsOnly` from
    // `_extractDefinitionLists`.
    test('a quote in a definition body is a quote', () {
      expect(
        alertOrQuote('Term\n: Intro\n\n    > [!NOTE]\n    > body\n'),
        'quote',
      );
    });

    // Mutation: omit `_demoteInnerAlerts` from one of the three container
    // builders.
    test('closed HTML containers demote, an unclosed one does not', () {
      expect(
        alertOrQuote(
          '<details>\n<summary>S</summary>\n\n> [!NOTE]\n> body\n\n</details>',
        ),
        'quote',
      );
      expect(
        alertOrQuote(
          '<figure>\n\n> [!NOTE]\n> body\n\n<figcaption>C</figcaption>\n'
          '</figure>',
        ),
        'quote',
      );
      expect(
        alertOrQuote('<div align="center">\n\n> [!NOTE]\n> body\n\n</div>'),
        'quote',
      );
      expect(alertOrQuote('<details>\n\n> [!NOTE]\n> body'), 'alert');
    });

    // Mutation: pass the marker paragraph through `children` instead of
    // `originalQuoteChildren`.
    test('a demoted alert keeps its marker line in the quote', () {
      expect(
        _html('<div align="center">\n\n> [!NOTE]\n> body\n\n</div>', _ghAlerts),
        contains('<p>[!NOTE]\nbody</p>'),
      );
    });
  });

  group('MarkdownScriptRule.tight', () {
    // Mutation: scan the raw input instead of the decoded items, or alter
    // `_handleDelimiterRun` under `any`.
    test('whitespace in the decoded content makes a span strikethrough', () {
      expect(_html('H~2~O', _tight), '<p>H<sub>2</sub>O</p>');
      expect(_html('~a phrase~', _tight), '<p><del>a phrase</del></p>');
      expect(
        _html('~*em* phrase~', _tight),
        '<p><del><em>em</em> phrase</del></p>',
      );
      for (final String ws in <String>['~a&nbsp;b~', '~a&#32;b~', '~a\nb~']) {
        expect(_html(ws, _tight), contains('<del>'), reason: ws);
      }
      expect(_html('~&nbsp;~', _tight), '<p><del>\u00A0</del></p>');
    });

    // Mutation: count `title`, `destination` or comment text as content.
    test('markup around a tight span is not whitespace', () {
      expect(
        _html('x ~[2](https://example.org "two")~ y', _tight),
        '<p>x <sub><a href="https://example.org" title="two">2</a></sub> y</p>',
      );
      expect(
        _html('x ~2<!-- space -->~ y', _tight),
        '<p>x <sub>2<!-- space --></sub> y</p>',
      );
    });

    // Mutation: omit `_tightSubscriptNoStrike` in `_processEmphasis`.
    test('without GFM strikethrough a loose span stays literal', () {
      expect(_html('~~struck~~', _tightNoStrike), '<p>~~struck~~</p>');
      expect(_html('~~*em*~~', _tightNoStrike), '<p>~~<em>em</em>~~</p>');
      expect(_html('~a phrase~', _tightNoStrike), '<p>~a phrase~</p>');
      expect(
        _html('~*em* phrase~', _tightNoStrike),
        '<p>~<em>em</em> phrase~</p>',
      );
      expect(_html('H~2~O', _tightNoStrike), '<p>H<sub>2</sub>O</p>');
    });

    // Mutation: change the `~~` handling when the rule is `any`.
    test('the any rule keeps every span a subscript or strikethrough', () {
      expect(_html('~~struck~~', _anyStrike), '<p><del>struck</del></p>');
      expect(_html('~a phrase~', _anyStrike), '<p><sub>a phrase</sub></p>');
    });
  });

  group('scripts holding whitespace in every preset', () {
    const String tildeLine =
        'Single-tilde ~a phrase~ and ~**marked**~ alongside double-tilde '
        '~~struck text~~.';
    const String caretLine =
        'Caret x^2^, spaced ^a b^, bracketed x^[1]^, and undefined footnote '
        '[^missing]^2^.';
    final Map<String, MarkdownOptions> presets = <String, MarkdownOptions>{
      'MarkdownOptions()': const MarkdownOptions(),
      'extended()': const MarkdownOptions.extended(),
      'github() with scripts': const MarkdownOptions.github().copyWith(
        subscript: true,
        superscript: true,
      ),
    };

    // Mutation: any one of these constructors keeps `MarkdownScriptRule.any`
    // (its spaced tilde span becomes `<sub>`).
    test('a spaced tilde span is struck through, a tight one a subscript', () {
      for (final MapEntry<String, MarkdownOptions> e in presets.entries) {
        expect(
          _html(tildeLine, e.value),
          '<p>Single-tilde <del>a phrase</del> and '
          '<sub><strong>marked</strong></sub> alongside double-tilde '
          '<del>struck text</del>.</p>',
          reason: e.key,
        );
      }
    });

    // Mutation: drop the caret arm of the opener search in
    // `_processEmphasis` (the spaced caret span becomes `<sup>`).
    test('a spaced caret span stays text, a tight one a superscript', () {
      for (final MapEntry<String, MarkdownOptions> e in presets.entries) {
        expect(
          _html(caretLine, e.value),
          '<p>Caret x<sup>2</sup>, spaced ^a b^, bracketed x^[1]^, and '
          'undefined footnote [^missing]<sup>2</sup>.</p>',
          reason: e.key,
        );
      }
    });

    // Mutation: read the caret rule through `_tightSubscript`, which asks
    // `options.subscript`.
    test('the caret rule does not read the subscript extension', () {
      expect(
        _html('^a b^', const MarkdownOptions(subscript: false)),
        '<p>^a b^</p>',
      );
      expect(
        _html(
          '^a b^',
          const MarkdownOptions.github().copyWith(superscript: true),
        ),
        '<p>^a b^</p>',
      );
    });

    // Mutation: treat `MarkdownScriptRule.any` as `tight` in
    // `_tightScripts`.
    test('the any rule keeps spaced spans scripts when chosen', () {
      final MarkdownOptions any = const MarkdownOptions().copyWith(
        scriptRule: MarkdownScriptRule.any,
      );
      expect(_html('~a phrase~', any), '<p><sub>a phrase</sub></p>');
      expect(_html('^a b^', any), '<p><sup>a b</sup></p>');
      expect(
        _html('~a phrase~', const MarkdownOptions(gfmStrikethrough: false)),
        '<p>~a phrase~</p>',
      );
    });

    // Mutation: unlink the rejected caret closer, so it cannot open the
    // later span.
    test('a rejected caret closer opens a later span', () {
      expect(
        _html('^a b^c^', const MarkdownOptions()),
        '<p>^a b<sup>c</sup></p>',
      );
    });

    // Mutation: test only the top-level `TextNode`s between the carets.
    test('whitespace inside nested markup rejects a caret span', () {
      expect(
        _html('^*a b*^', const MarkdownOptions()),
        '<p>^<em>a b</em>^</p>',
      );
    });

    // Mutation: test the raw input between the carets for an unescaped
    // space, so `\ ` passes as no whitespace.
    test('the rule reads decoded content: the documented divergences', () {
      expect(_html(r'^a\ b^', const MarkdownOptions()), r'<p>^a\ b^</p>');
      expect(
        _html('~**marked**~', const MarkdownOptions()),
        '<p><sub><strong>marked</strong></sub></p>',
      );
    });
  });

  group('softBreakAsHardBreak', () {
    const MarkdownOptions on = MarkdownOptions(softBreakAsHardBreak: true);

    // Mutation: omit the option check in `HtmlRenderer` or
    // `_RenderedTextAstBuilder`.
    test('HTML and rendered text follow the option, the AST does not', () {
      final MarkdownDocument off = _engine.parse('a\nb');
      final MarkdownDocument hard = _engine.parse('a\nb', options: on);
      expect(hard.toHtml().trim(), '<p>a<br />\nb</p>');
      expect(off.toHtml().trim(), '<p>a\nb</p>');
      expect(hard.toPlainText(style: MarkdownTextStyle.rendered), 'a\nb');
      expect(off.toPlainText(style: MarkdownTextStyle.rendered), 'a b');
      expect(hard.renderedTextOf(hard.blocks.single).text, 'a\nb');
      expect(
        (hard.blocks.single as ParagraphNode).children[1],
        isA<SoftBreakNode>(),
      );
    });

    // Mutation: omit the flag from the `_RenderedTextAstBuilder` of a link.
    test('a link with a soft break in its text honours the option', () {
      final MarkdownDocument doc = _engine.parse('[a\nb](u)\n', options: on);
      expect(doc.toPlainText(style: MarkdownTextStyle.rendered), 'a\nb');
    });
  });

  group('parity across entry points', () {
    const String source =
        '> [!NOTE]\n> alert \$a b\$ and H~2~O and ~x y~\n\n'
        '- > [!TIP]\n  > nested \$\$p q\$\$\n\n'
        '```math\nz\n```\n\n'
        '[\$\$m\$\$](https://example.org) \$x + [foo] + y\$\n\n'
        '<details>\n\n> [!NOTE]\n> inner\n\n</details>\n\n'
        'soft\nbreak \$`c d`\$\n';
    const MarkdownOptions all = MarkdownOptions(
      mathSyntax: MarkdownMathSyntax.github,
      alertPlacement: MarkdownAlertPlacement.topLevel,
      scriptRule: MarkdownScriptRule.tight,
      softBreakAsHardBreak: true,
    );

    // Mutation: any entry point builds its own resolver without the options.
    test('streaming at several chunk sizes equals the full parse', () {
      final String expected = _engine.parse(source, options: all).toHtml();
      for (final int size in <int>[1, 3, 17, source.length]) {
        final StreamingMarkdownController c = StreamingMarkdownController(
          options: all,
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
        options: all,
      )..replaceText(source);
      expect(replaced.finish().toHtml(), expected);
    });

    // Mutation: omit the fenced `math` branch from the streamed tail.
    test('an unclosed math fence streams as a math block', () {
      final StreamingMarkdownController c = StreamingMarkdownController(
        options: _ghMath,
      );
      c.append('```math\nx^');
      expect(c.document.blocks.single, isA<MathBlockNode>());
      c.append('2\n```\n\nafter');
      expect(c.finish().blocks.first, isA<MathBlockNode>());
    });

    // Mutation: omit a field from `MarkdownOptions.==`.
    test('incremental edits equal the full parse and options replan', () {
      const IncrementalMarkdownParser parser = IncrementalMarkdownParser();
      final IncrementalParseResult first = parser.parseIncremental(
        source,
        options: all,
      );
      final String edited = source.replaceFirst('z\n', 'zz\n');
      final IncrementalParseResult second = parser.parseIncremental(
        edited,
        previousResult: first,
        edit: const MarkdownTextEdit.lengths(
          startOffset: 0,
          deletedLength: 0,
          insertedLength: 0,
        ),
        options: all,
      );
      expect(
        second.document.toHtml(),
        _engine.parse(edited, options: all).toHtml(),
      );
      for (final MarkdownOptions other in <MarkdownOptions>[
        all.copyWith(mathSyntax: MarkdownMathSyntax.engine),
        all.copyWith(alertPlacement: MarkdownAlertPlacement.anyDepth),
        all.copyWith(scriptRule: MarkdownScriptRule.any),
        all.copyWith(softBreakAsHardBreak: false),
      ]) {
        expect(
          parser.plan(first.document, source, options: other),
          MarkdownReparsePlan.full,
        );
      }
    });

    // Mutation: omit `resolver._leafSawOpenBracket = true` on `[`.
    test('a definition added later changes a block that held a bracket', () {
      const IncrementalMarkdownParser parser = IncrementalMarkdownParser();
      const String base = 'a \$x + [foo] + y\$\n\nTail\n';
      final IncrementalParseResult one = parser.parseIncremental(
        base,
        options: _ghMath,
      );
      final String withDef = '$base\n[foo]: https://example.org\n';
      final IncrementalParseResult two = parser.parseIncremental(
        withDef,
        previousResult: one,
        edit: MarkdownTextEdit.lengths(
          startOffset: base.length,
          insertedLength: withDef.length - base.length,
        ),
        options: _ghMath,
      );
      expect(
        two.document.toHtml(),
        _engine.parse(withDef, options: _ghMath).toHtml(),
      );
      expect(
        two.document.blocks.first.contentIdentity,
        isNot(one.document.blocks.first.contentIdentity),
      );
    });
  });

  group('linear step counts', () {
    // Mutation: omit the `break` after the first `$` item that cannot close
    // (the `!afterOk` exit): every opener rescans to the end.
    test('a single dollar that cannot close ends the scan', () {
      for (final String s in <String>[
        r'$1 ' * 5000 + r'`c` $z$',
        r'$a [' * 5000,
        r'$a [x](u1 ' * 5000,
        r'$a `` ' * 5000,
      ]) {
        expect(_count(s, _ghMath), inInclusiveRange(1, 3 * s.length));
      }
    });

    // Mutation: omit the `break` after an empty `$$` body, so `$$  $$  $$`
    // pairs the first and the third run.
    test('an empty double dollar body ends the scan', () {
      expect(_html(r'$$  $$  $$'), r'<p>$$  $$  $$</p>');
      final String s = r'$$  ' * 5000 + 'x';
      expect(_count(s, _ghMath), inInclusiveRange(1, 3 * s.length));
    });

    // Mutation: omit `!_isUnescapedDollarAt(dStart - 1)` from the check of a
    // run left over from a split.
    test('a split remainder is not an opener', () {
      final String s = r'$a $$$ ' * 3000;
      expect(_count(s, _ghMath), inInclusiveRange(1, 3 * s.length));
    });

    final String open = '(~a' * 60;
    final String close = 'a~)' * 60;

    // Mutation: omit the known whitespace-free range test at the top of
    // `_nodeHasDecodedWhitespace`; sixty levels rescan ten thousand units.
    test('nested whitespace-free spans scan their text once', () {
      final String s = '$open${'x' * 10000}$close';
      for (final MarkdownOptions o in <MarkdownOptions>[
        _tight,
        _tightNoStrike,
      ]) {
        expect(_count(s, o), inInclusiveRange(1, 3 * s.length));
      }
      expect(
        _html('(~ax a~)', _tight),
        '<p>(<del>ax a</del>)</p>',
        reason: 'the span holds whitespace',
      );
    });

    // Mutation: omit the `_lastWsOffset` test in `_activeRangeHasWhitespace`;
    // every enclosing level rescans the text before the whitespace.
    test('nested spans around one space find it once', () {
      final String s = '$open${'x' * 10000} $close';
      expect(_count(s, _tight), inInclusiveRange(1, 3 * s.length));
    });

    // Mutation: set `_needsMathWalk` in the engine branch of
    // `_tryHandleParenInlineMath`, or count its closer scan through
    // `_countInlineRuleSteps`.
    test('the counter reports zero outside the tight and GitHub rules', () {
      const MarkdownOptions any = MarkdownOptions(
        scriptRule: MarkdownScriptRule.any,
      );
      expect(_count('plain *text* and ~~x~~ ~y~ ^z^', any), 0);
      expect(_count('a \\(x\\) b \$y\$', any), 0);
    });
  });

  group('alertPlacement topLevel with resolveHtml', () {
    const MarkdownOptions opts = MarkdownOptions(
      alertPlacement: MarkdownAlertPlacement.topLevel,
      resolveHtml: true,
    );

    bool hasAlert(List<MarkdownBlockNode> blocks) {
      for (final MarkdownBlockNode b in blocks) {
        if (b is AlertNode) {
          return true;
        }
        if (b is DetailsBlockNode && hasAlert(b.children)) {
          return true;
        }
        if (b is AlignedBlockNode && hasAlert(b.children)) {
          return true;
        }
        if (b is FigureBlockNode && hasAlert(b.children)) {
          return true;
        }
        if (b is HtmlBlockNode && hasAlert(b.resolvedBlocks)) {
          return true;
        }
        if (b is BlockQuoteNode && hasAlert(b.children)) {
          return true;
        }
        if (b is ListNode &&
            b.items.any((ListItemNode item) => hasAlert(item.children))) {
          return true;
        }
      }
      return false;
    }

    // Under `resolveHtml` the block parser reads the Markdown alone, so a
    // quote between raw container tags is a top-level block and its alert
    // is extracted; GitHub's file view draws an alert only from a
    // blockquote its HTML leaves at the top level, so the document
    // stream's fold maps one the raw tags take in to a blockquote. A quote
    // inside a Markdown container stays a quote. Mutations: extract alerts
    // at any depth (red: the quote inside the list item is an alert); keep
    // every alert the Markdown layer read (red: the details hold one).
    test('a top-level alert is an alert only where raw HTML leaves it at '
        'the top level', () {
      for (final (String source, MarkdownOptions options, Type container)
          in <(String, MarkdownOptions, Type)>[
            (
              '<details>\n<summary>s</summary>\n\n> [!NOTE]\n> inner\n\n'
                  '</details>\n',
              opts,
              DetailsBlockNode,
            ),
            (
              '<div align="center">\n\n> [!NOTE]\n> inner\n\n</div>\n',
              opts,
              AlignedBlockNode,
            ),
            (
              '<figure>\n\n> [!NOTE]\n> inner\n\n</figure>\n',
              opts.copyWith(htmlTagSet: MarkdownHtmlTagSet.engine),
              FigureBlockNode,
            ),
          ]) {
        final List<MarkdownBlockNode> blocks = _engine
            .parse(source, options: options)
            .blocks;
        expect(blocks.single.runtimeType, container, reason: source);
        expect(hasAlert(blocks), isFalse, reason: source);
      }
      // GitHub's tag set drops `<figure>`, so it holds nothing and the
      // quote between its tags is a top-level alert.
      const String figure = '<figure>\n\n> [!NOTE]\n> inner\n\n</figure>\n';
      expect(hasAlert(_engine.parse(figure, options: opts).blocks), isTrue);
      expect(
        hasAlert(
          _engine.parse('- > [!NOTE]\n  > inner\n', options: opts).blocks,
        ),
        isFalse,
      );
      expect(
        hasAlert(_engine.parse('> [!NOTE]\n> top\n', options: opts).blocks),
        isTrue,
      );
    });
  });
}
