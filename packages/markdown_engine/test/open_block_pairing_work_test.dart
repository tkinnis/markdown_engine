// The work of pairing an open Markdown block's inline raw HTML through the
// HTML tree builder: each raw tag the inline scanner matched is read once,
// into the tag it starts, with no tokenizer step; the sanitizer's rules meet
// each element as the builder creates it, so a tree whose elements all stay
// is filtered with no walk; and the abbreviation pass reads through its tag
// cursor only a tag whose name can be `abbr`.
//
// Each test names the mutation that fails it.
import 'package:markdown_engine/markdown_engine.dart';
import 'package:markdown_engine/src/html_block_parser.dart'
    show countOpenBlockRawHtmlTokenizings;
import 'package:markdown_engine/src/inline_parser.dart'
    show countRawAbbrTagCursorReads;
import 'package:markdown_engine/src/security.dart'
    show countHtmlTreeSanitizerWalks;
import 'package:test/test.dart';

const MarkdownEngine _engine = MarkdownEngine();

const List<MarkdownOptions> _presets = <MarkdownOptions>[
  MarkdownOptions.github(),
  MarkdownOptions.githubComment(),
];

String _html(String source, MarkdownOptions options) =>
    _engine.parse(source, options: options).toHtml();

void main() {
  group('a raw tag the scanner matched is read once', () {
    // Mutation: send every raw inline node through the tokenizer (red: one
    // tokenizing for each of the eight tags).
    test('start and end tags reach the builder with no tokenizing', () {
      for (final MarkdownOptions options in _presets) {
        final (String html, int tokenizings) = countOpenBlockRawHtmlTokenizings(
          () => _html(
            'Press <kbd>Cmd</kbd> or <a href="https://example.com/x" '
            "title='t'>see <B>this</B></a> and <span\ndir=rtl>y</span>.",
            options,
          ),
        );
        expect(tokenizings, 0);
        expect(
          html,
          '<p>Press <kbd>Cmd</kbd> or <a href="https://example.com/x" '
          'title="t">see <b>this</b></a> and <span dir="rtl">y</span>.</p>\n',
        );
      }
    });

    // The three are read where the resolver pairs the paragraph's tags and
    // again where the document stream's fold feeds the paragraph, which
    // holds raw HTML. Mutation: take a comment, or a tag the GFM tag filter
    // escapes, as a tag (red: no tokenizing, and the filtered tag reaches
    // the tree).
    test('a comment and a filtered tag take the tokenizer', () {
      for (final MarkdownOptions options in _presets) {
        final (String html, int tokenizings) = countOpenBlockRawHtmlTokenizings(
          () => _html('a <!-- c --> b <xmp>x</xmp> <b>c</b>', options),
        );
        expect(tokenizings, 2 * 3);
        expect(html, '<p>a  b &lt;xmp&gt;x&lt;/xmp&gt; <b>c</b></p>\n');
      }
    });
  });

  group("the sanitizer's rules meet each element as it is created", () {
    // Mutation: walk every open block's tree (red: one walk), or leave the
    // attributes as written (red: the class, the handler and the script
    // URL stay).
    test('a tree whose elements all stay is filtered with no walk', () {
      for (final MarkdownOptions options in _presets) {
        final (String html, int walks) = countHtmlTreeSanitizerWalks(
          () => _html(
            'a <b class="c">x</b> <a href="javascript:alert(1)" id="i" '
            'onclick="f()">y</a> <img src="i.png" style="s" alt="A">',
            options,
          ),
        );
        expect(walks, 0);
        expect(
          html,
          '<p>a <b>x</b> <a id="user-content-i">y</a> '
          '<img src="i.png" alt="A"></p>\n',
        );
      }
    });

    // An unwrapped `a` or `font` is a formatting element, so the tree takes
    // the second pass, whose filter walks it again.
    // Mutation: keep an element the tag set unwraps, or an `a` left with
    // no anchor attribute (red: no walk, and the element's tag stays).
    test('an element the filter unwraps leaves the tree to the walk', () {
      for (final MarkdownOptions options in _presets) {
        for (final (String source, int expectedWalks) in <(String, int)>[
          ('a <x-y>x</x-y> b', 1),
          ('a <font color="red">x</font> b', 2),
          ('a <a title="t">x</a> b', 2),
        ]) {
          final (String html, int walks) = countHtmlTreeSanitizerWalks(
            () => _html(source, options),
          );
          expect(walks, expectedWalks, reason: source);
          expect(html, '<p>a x b</p>\n', reason: source);
        }
      }
    });

    // The list of active formatting elements compares the attributes as
    // written: four `b` elements whose classes differ are four entries,
    // and each is reconstructed after the paragraph a raw `<p>` closes, and
    // again for the line feed the file view writes after the paragraph.
    // Mutation: filter each element's attributes as it is created (red:
    // the four entries are alike once their classes go, and the oldest
    // leaves the list, so three are reconstructed).
    test('reconstruction reads the attributes as written', () {
      for (final MarkdownOptions options in _presets) {
        final String html = _html(
          'a <b class="1"><b class="2"><b class="3"><b class="4">x<p>y',
          options,
        );
        expect(
          html,
          '<p>a <b><b><b><b>x</b></b></b></b></p>'
          '<p><b><b><b><b>y</b></b></b></b></p>'
          '${options.githubSurface == MarkdownGithubSurface.comment ? '' : '<b><b><b><b>\n</b></b></b></b>'}'
          '\n',
          reason: '$options',
        );
      }
    });
  });

  group('the abbreviation pass reads only a tag that can be abbr', () {
    // Mutation: read every raw tag through the tag cursor (red: the `b`,
    // `kbd` and `span` tags count too).
    test('a tag whose name does not begin with ab is not read', () {
      final (String html, int reads) = countRawAbbrTagCursorReads(
        () => _html(
          '*[HTML]: Hyper Text\n\n'
          'HTML <b>x</b> <kbd>k</kbd> <span>s</span> '
          '<abbr title="t">HTML</abbr> <ABBR>HTML</ABBR> <abbrev>HTML</abbrev>',
          const MarkdownOptions.extended(),
        ),
      );
      expect(reads, 6);
      expect(html, contains('<abbr title="Hyper Text">HTML</abbr> <b>x</b>'));
      expect(html, contains('<abbr title="t">HTML</abbr>'));
      expect(
        RegExp('<abbr title="Hyper Text">').allMatches(html).length,
        2,
        reason: 'the first HTML and the one inside <abbrev>',
      );
    });
  });
}
