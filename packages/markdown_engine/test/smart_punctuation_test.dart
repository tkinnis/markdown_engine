// Smart quotes read the character the reader sees before them, across the
// inline elements of a block, and leave code alone: a code span, the text
// inside a raw `<code>` (or `<tt>` under `resolveHtml`), and every element
// that raw code contains.
import 'package:markdown_engine/markdown_engine.dart';
import 'package:test/test.dart';

String _html(String source, MarkdownOptions options) =>
    const MarkdownEngine().parse(source, options: options).toHtml();

void main() {
  const MarkdownOptions defaults = MarkdownOptions();
  const MarkdownOptions extended = MarkdownOptions.extended();
  final MarkdownOptions githubSmart = const MarkdownOptions.github().copyWith(
    smartPunctuation: true,
  );

  // Mutation: reset the character before a quote at the start of every text
  // node, so the quote after `</strong>` opens.
  test('a quote after closing strong emphasis reads its last letter', () {
    expect(_html("**Ada**'s", defaults), '<p><strong>Ada</strong>’s</p>\n');
  });

  // Mutation: atoms leave the character before a quote unchanged, so each
  // quote below reads the start of the block and opens. A code span parsed
  // from Markdown always holds at least one character (a span strips its
  // padding spaces only around other text), so no input here reaches the
  // walk's empty-code-span case.
  group('a quote after an inline element closes', () {
    final List<(String, MarkdownOptions, String)> cases =
        <(String, MarkdownOptions, String)>[
          ("`x`'s", defaults, '<p><code>x</code>’s</p>\n'),
          ("[l](u)'s", defaults, '<p><a href="u">l</a>’s</p>\n'),
          (
            "<https://a.b>'s",
            defaults,
            '<p><a href="https://a.b">https://a.b</a>’s</p>\n',
          ),
          (
            r"$x$'s",
            defaults,
            '<p><span class="math math-inline">\$x\$</span>’s</p>\n',
          ),
          ("![a](i.png)'s", defaults, '<p><img src="i.png" alt="a" />’s</p>\n'),
          ("<kbd>K</kbd>'s", defaults, '<p><kbd>K</kbd>’s</p>\n'),
          ("<kbd>K</kbd>'s", githubSmart, '<p><kbd>K</kbd>’s</p>\n'),
          (
            '<picture><source media="(prefers-color-scheme: dark)" '
                'srcset="d.png"><img src="a.png"></picture>\'s',
            githubSmart,
            '<p><picture><source media="(prefers-color-scheme: dark)" '
                'srcset="d.png"><img src="a.png" alt=""></picture>’s</p>\n',
          ),
        ];
    for (final (String source, MarkdownOptions options, String html) in cases) {
      test(
        '$source under ${options.resolveHtml ? _githubName : 'MarkdownOptions()'}',
        () {
          expect(_html(source, options), html);
        },
      );
    }

    // `x[^1]'s` closes whether or not the reference moves the character
    // before the quote, since `x` is a letter; `[^1]'s` at the start of the
    // block closes only because the reference does.
    for (final String text in <String>["x[^1]'s", "[^1]'s"]) {
      test('$text with the footnote defined', () {
        final String before = text.startsWith('x') ? 'x' : '';
        expect(
          _html('$text\n\n[^1]: n', defaults),
          startsWith(
            '<p>$before<sup class="footnote-ref"><a href="#fn-1" '
            'id="fnref-1" data-footnote-ref>1</a></sup>’s</p>\n',
          ),
        );
      });
    }
  });

  // Mutation: treat a break as a non-space, so the quote after the hard
  // break closes.
  group('a quote at the start, after white space or a break opens', () {
    final List<(String, String)> cases = <(String, String)>[
      ("*'quoted'*", '<p><em>‘quoted’</em></p>\n'),
      ("foo *'bar'*", '<p>foo <em>‘bar’</em></p>\n'),
      ('("x")', '<p>(“x”)</p>\n'),
      ("a\\\n'b'", '<p>a<br />\n‘b’</p>\n'),
    ];
    for (final (String source, String html) in cases) {
      test(source.replaceAll('\n', r'\n'), () {
        expect(_html(source, defaults), html);
      });
    }
  });

  // Mutation: start the character before a quote as a letter, so the first
  // quote of a heading or a table cell closes.
  group('the start of a block counts as white space', () {
    test("# 'Q'", () {
      expect(_html("# 'Q'", defaults), '<h1>‘Q’</h1>\n');
    });
    test("| 'a' |", () {
      expect(
        _html("| 'a' |\n|---|", defaults),
        '<table>\n<thead>\n<tr>\n<th>‘a’</th>\n</tr>\n</thead>\n'
        '</table>\n',
      );
    });
  });

  // Mutation A: ignore the preserve state of the list's raw tag scope (the
  // text inside every raw <code> is smartened).
  // Mutation B: classify raw tags only when the scanner saw raw HTML under
  // `resolveHtml` (under MarkdownOptions() and .extended() the text inside
  // raw <code> is smartened).
  // Mutation C: read the code context from the current list's scope alone,
  // either by starting each list outside code (the emphasis inside raw
  // <code> is smartened) or by setting it from the list's own scope at each
  // raw tag (`code = tags.opensPreserve`, so the raw <b> inside the emphasis
  // inside raw <code> drops the code context and its quotes are smartened).
  group('code stays literal', () {
    test('a code span', () {
      expect(_html("`'a'`", defaults), "<p><code>'a'</code></p>\n");
    });
    for (final (String name, MarkdownOptions options)
        in <(String, MarkdownOptions)>[
          ('MarkdownOptions()', defaults),
          ('extended()', extended),
          (_githubName, githubSmart),
        ]) {
      test('raw <code> under $name', () {
        expect(
          _html("<code>'a' -- b...</code>", options),
          "<p><code>'a' -- b...</code></p>\n",
        );
      });
    }
    test('raw <tt> under $_githubName', () {
      expect(_html("<tt>'a'</tt>", githubSmart), "<p><tt>'a'</tt></p>\n");
    });
    for (final (String name, MarkdownOptions options)
        in <(String, MarkdownOptions)>[
          ('MarkdownOptions()', defaults),
          ('extended()', extended),
        ]) {
      test('the emphasis inside raw <code> under $name', () {
        expect(
          _html("<code>*'a -- b'*</code>", options),
          "<p><code><em>'a -- b'</em></code></p>\n",
        );
      });
    }
    for (final (String name, MarkdownOptions options)
        in <(String, MarkdownOptions)>[
          ('MarkdownOptions()', defaults),
          (_githubName, githubSmart),
        ]) {
      test('a raw tag inside the emphasis inside raw <code> under $name', () {
        expect(
          _html("<code>*x <b>'a'</b>*</code>", options),
          "<p><code><em>x <b>'a'</b></em></code></p>\n",
        );
      });
    }
  });

  // Mutation: walk an autolink's text as text outside code, so the
  // apostrophe of its address turns while its href keeps the straight one.
  test('the text of an extended autolink is never rewritten', () {
    expect(
      _html("www.example.com/it's 'x'", defaults),
      '<p><a href="http://www.example.com/it&#x27;s">www.example.com/it\'s</a>'
      ' ‘x’</p>\n',
    );
  });

  // Each element below is preceded by `.`, so a quote at its start closes
  // only when the walk reads the character before the element.
  // Mutation: skip the rebuild of one element kind, a link among them (its
  // quotes stay straight), or start each element's children from white
  // space (its first quote opens). An abbreviation is not listed: the
  // abbreviation pass runs after this one, so no abbreviation is in a block
  // while its quotes are read.
  group('a quote inside an element reads the character before it', () {
    final List<(String, MarkdownOptions, String)> cases =
        <(String, MarkdownOptions, String)>[
          ("a.*'b'*", defaults, '<p>a.<em>’b’</em></p>\n'),
          ("a.**'b'**", defaults, '<p>a.<strong>’b’</strong></p>\n'),
          ("a.['b'](u)", defaults, '<p>a.<a href="u">’b’</a></p>\n'),
          ("a.~~'b'~~", defaults, '<p>a.<del>’b’</del></p>\n'),
          ("a.~'b'~", defaults, '<p>a.<sub>’b’</sub></p>\n'),
          ("a.^'b'^", extended, '<p>a.<sup>’b’</sup></p>\n'),
          ("a.=='b'==", extended, '<p>a.<mark>’b’</mark></p>\n'),
          (
            'a.<a id="y">\'b\'</a>',
            githubSmart,
            '<p>a.<a id="user-content-y">’b’</a></p>\n',
          ),
        ];
    for (final (String source, MarkdownOptions options, String html) in cases) {
      test(source, () {
        expect(_html(source, options), html);
      });
    }
  });

  // Mutation (box start): a keycap drawn as a box starts its children from
  // the character before it, so the quote inside `x<kbd>` closes.
  // Mutation (depth bound): draw every keycap as a box, so the keycap past
  // the depth bound starts from white space and its quote opens.
  group('a keycap under resolveHtml', () {
    test('drawn as a box, starts its text from white space', () {
      expect(_html("x<kbd>'a'</kbd>", githubSmart), '<p>x<kbd>‘a’</kbd></p>\n');
    });
    test('past the depth bound, reads the character before it', () {
      expect(
        _html("<kbd><kbd>b<kbd>'c'</kbd></kbd></kbd>", githubSmart),
        '<p><kbd><kbd>b<kbd>’c’</kbd></kbd></kbd></p>\n',
      );
    });
  });

  // Mutation: treat an empty link, or an empty anchor, as an atom, so the
  // quote after it closes.
  test('an empty link leaves the character before a quote unchanged', () {
    expect(_html("[](u)'s", defaults), '<p><a href="u"></a>‘s</p>\n');
  });
  test('an empty anchor leaves the character before a quote unchanged', () {
    expect(
      _html('<a id="x"></a>\'s', githubSmart),
      '<p><a id="user-content-x"></a>‘s</p>\n',
    );
  });
}

const String _githubName = 'github().copyWith(smartPunctuation: true)';
