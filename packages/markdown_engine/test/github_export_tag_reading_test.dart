import 'package:markdown_engine/markdown_engine.dart';
import 'package:markdown_engine/src/html_block_parser.dart'
    show
        HtmlAttribute,
        HtmlTagRead,
        HtmlTokenProfile,
        readHtmlTag,
        resolveHtmlTree,
        serializeResolvedHtml;
import 'package:markdown_engine/src/security.dart' show isGithubAllowedHtmlAttr;
import 'package:markdown_engine/src/url_utils.dart' show writeEscapedHtml;
import 'package:test/test.dart';

/// The start tag the export writes for [tagText], an allowed tag whose kept
/// attributes the export writes as they are, from [readHtmlTag]'s reading:
/// each attribute it lists that GitHub's attribute allowlist keeps, with its
/// decoded value escaped, or as a bare name when it is written with no value
/// and is not a boolean attribute.
String _openTagAsRead(String tagText) {
  final HtmlTagRead read = readHtmlTag(tagText, 0, HtmlTokenProfile.html5)!;
  final StringBuffer out = StringBuffer('<${read.name}');
  for (final HtmlAttribute attribute in read.attributes) {
    if (!isGithubAllowedHtmlAttr(read.name, attribute.name)) {
      continue;
    }
    if (!attribute.hasValue) {
      out.write(' ${attribute.name}');
      continue;
    }
    out.write(' ${attribute.name}="');
    writeEscapedHtml(out, attribute.value);
    out.write('"');
  }
  out.write('>');
  return out.toString();
}

/// One fragment the export writes: the fragment, what it writes, and the
/// start tag, when one leads it, whose kept attributes are held against
/// [readHtmlTag]'s reading.
typedef _Case = ({String why, String html, String out, String? leadingTag});

const List<_Case> _cases = <_Case>[
  // Mutation: keep the last of a repeated attribute in the export ->
  // `align="right" title="b"`.
  (
    why: 'the first of a repeated attribute is kept, in any case',
    html: '<div align="left" ALIGN="right" title="a" Title="b">x</div>',
    out: '<div align="left" title="a">x</div>',
    leadingTag: '<div align="left" ALIGN="right" title="a" Title="b">',
  ),
  // Mutation: keep every attribute of an allowed tag, discarded ones with
  // their decoded values -> `class="a&amp;b&gt;c"` and `style="x&gt;y"` are
  // written.
  (
    why: 'a discarded attribute holding an entity or a quoted > is dropped',
    html:
        '<div class="a&amp;b>c" align=center style=\'x>y\' '
        'title="&lt;t&gt; &amp; &copy;">x</div>',
    out: '<div align="center" title="&lt;t&gt; &amp; ©">x</div>',
    leadingTag:
        '<div class="a&amp;b>c" align=center style=\'x>y\' '
        'title="&lt;t&gt; &amp; &copy;">',
  ),
  (
    why: 'a dropped tag is read past its quoted > and keeps its content',
    html: '<p><font color="red" face="a>b">t</font></p>',
    out: '<p>t</p>',
    leadingTag: null,
  ),
  (
    why: 'an end tag is read past its attributes and a quoted > in them',
    html: '<p><b>x</b foo="a>b" bar>y</p>',
    out: '<p><b>x</b>y</p>',
    leadingTag: null,
  ),
  (
    why: 'an end tag of a block is read past a single-quoted >',
    html: "<div>x</div class='>'>",
    out: '<div>x</div>',
    leadingTag: null,
  ),
  (
    why: 'a void tag is written once with or without its slash',
    html: '<p>a<br>b<br/>c<br />d</p>',
    out: '<p>a<br>b<br>c<br>d</p>',
    leadingTag: null,
  ),
  (
    why: 'a void tag with a slash keeps its attributes',
    html: '<img src="https://example.com/a.png" alt="a"/>',
    out: '<p><img src="https://example.com/a.png" alt="a"></p>',
    leadingTag: null,
  ),
  (
    why: 'an unquoted value keeps a / before >',
    html: '<hr title=t/>',
    out: '<hr title="t/">',
    leadingTag: '<hr title=t/>',
  ),
  (
    why: 'the slash of an element that is not void is ignored',
    html: '<p><b/>x</p>',
    out: '<p><b>x</b></p>',
    leadingTag: null,
  ),
  (
    why: 'a tag with no > ends the fragment',
    html: '<p>a<div title="x',
    out: '<p>a</p>',
    leadingTag: null,
  ),
  // Mutation: answer every kept attribute as written with a value ->
  // `title=""`, `href=""` and `name=""`.
  (
    why: 'a bare attribute that is not boolean is written as a bare name',
    html: '<div title>x</div>',
    out: '<div title>x</div>',
    leadingTag: '<div title>',
  ),
  (
    why: 'a bare href is written as a bare name',
    html: '<a href>x</a>',
    out: '<a href>x</a>',
    leadingTag: '<a href>',
  ),
  (
    why: 'a bare name attribute is written as a bare name',
    html: '<a name>x</a>',
    out: '<a name>x</a>',
    leadingTag: '<a name>',
  ),
  // Mutation: keep the last of a repeated attribute -> the second `cite`,
  // `id` and `href` are written.
  (
    why: 'a repeated attribute whose first value is rejected is dropped',
    html: '<del cite="javascript:x" cite="https://example.com/ok">d</del>',
    out: '<del>d</del>',
    leadingTag: null,
  ),
  (
    why: 'a repeated id whose first value is empty is dropped',
    html: '<p><sub id="" id="b">s</sub></p>',
    out: '<p><sub>s</sub></p>',
    leadingTag: null,
  ),
  (
    why: 'a repeated href whose first value is empty keeps the empty one',
    html: '<a href="" href="https://example.com/x">l</a>',
    out: '<a href="">l</a>',
    leadingTag: null,
  ),
  // Mutation: pack the shared-name key six bits a code unit with `<<` and
  // `|` -> where bitwise operators work on 32 bits, as on the Chrome run,
  // the key table's assertion fails, and without it `ccript` reads as
  // `script`, which the tag filter escapes.
  (
    why: 'a name that ends as an element name does is read as itself',
    html: 'x <ccript>alert(1)</ccript> y',
    out: 'x alert(1) y',
    leadingTag: null,
  ),
  (
    why: 'a bare boolean attribute is kept once, written with an empty value',
    html: '<details OPEN open title="a">s</details>',
    out: '<details open="" title="a"><summary>Details</summary>s</details>',
    leadingTag: null,
  ),
];

/// One paragraph the inline raw-tag builder writes, and the raw HTML nodes
/// it holds, in document order, when the case names them.
typedef _InlineCase = ({
  String why,
  String markdown,
  String html,
  List<String>? raw,
});

const List<_InlineCase> _inlineCases = <_InlineCase>[
  // Mutation: keep the last of a repeated attribute in the raw-tag builder
  // -> `title="b"`.
  (
    why: 'a kept phrasing tag keeps the first of a repeated attribute',
    markdown: 'Text <span title="a" TITLE="b" class="c&amp;d>e">x</span> end\n',
    html: '<p>Text <span title="a">x</span> end</p>\n',
    raw: <String>['<span title="a">', '</span>'],
  ),
  // Mutation: keep the last of a repeated attribute in the raw-tag builder
  // -> the link goes to `https://example.com/2` with the title `u`.
  (
    why: 'an <a> takes the first href and title',
    markdown:
        'See <a href="https://example.com/1" HREF="https://example.com/2" '
        'title="t" Title="u" class=\'x>y\'>l</a>.\n',
    html: '<p>See <a href="https://example.com/1" title="t">l</a>.</p>\n',
    raw: null,
  ),
  (
    why: 'a <kbd>, an end tag, a void tag and a decoded first value',
    markdown:
        'Key <kbd class="x" title="y">K</kbd> and <b>x</b > y <br/> z '
        '<sub title="&amp;" title="2">s</sub>\n',
    html:
        '<p>Key <kbd title="y">K</kbd> and <b>x</b> y <br> z '
        '<sub title="&amp;">s</sub></p>\n',
    raw: null,
  ),
  // Mutation: keep the last of a repeated attribute in the raw-tag builder
  // -> `cite="https://example.com/ok"`, `id="user-content-b"` and a link to
  // `https://example.com/x`.
  (
    why: 'a repeated cite whose first value is rejected is dropped',
    markdown:
        'a <del cite="javascript:x" cite="https://example.com/ok">d</del> z\n',
    html: '<p>a <del>d</del> z</p>\n',
    raw: <String>['<del>', '</del>'],
  ),
  (
    why: 'a repeated id whose first value is empty is dropped',
    markdown: 'a <sub id="" id="b">s</sub> z\n',
    html: '<p>a <sub>s</sub> z</p>\n',
    raw: <String>['<sub>', '</sub>'],
  ),
  (
    why: 'a repeated href whose first value is empty keeps the empty one',
    markdown: 'a <a href="" href="https://example.com/x">l</a> z\n',
    html: '<p>a <a href="">l</a> z</p>\n',
    raw: <String>[],
  ),
  // Mutation: answer every kept attribute as written with a value ->
  // `title=""`.
  (
    why: 'a bare attribute that is not boolean is written as a bare name',
    markdown: 'a <sub title>x</sub> z\n',
    html: '<p>a <sub title>x</sub> z</p>\n',
    raw: <String>['<sub title>', '</sub>'],
  ),
  // Mutation: answer every kept attribute as written with a value ->
  // `href=""`.
  (
    why: 'a bare href is written as a bare name',
    markdown: 'a <a href>x</a> z\n',
    html: '<p>a <a href>x</a> z</p>\n',
    raw: <String>[],
  ),
  // Mutation: close formatting elements without HTML5 active-formatting
  // reconstruction -> `<i>` is not reopened around ` italic`.
  (
    why: 'crossed inline formatting tags reconstruct active formatting',
    markdown: '<b>bold <i>both</b> italic</i>\n',
    html: '<p><b>bold <i>both</i></b><i> italic</i></p>\n',
    raw: <String>['<b>', '<i>', '</i>', '</b>', '<i>', '</i>'],
  ),
  // Mutation: percent-encode raw HTML href/src values in open-block export ->
  // `/a%20b/caf%C3%A9`.
  (
    why:
        'inline raw HTML href and src values are written without '
        'percent-encoding',
    markdown:
        'See <a href="/a b/café">link</a> and <img src="/a b/café.png">\n',
    html:
        '<p>See <a href="/a b/café">link</a> and '
        '<img src="/a b/café.png"></p>\n',
    raw: null,
  ),
];

void main() {
  for (final MarkdownOptions options in <MarkdownOptions>[
    const MarkdownOptions.github(),
    const MarkdownOptions.githubComment(),
  ]) {
    final String surface = options.githubSurface.name;

    group('the GitHub export ($surface) reads each tag once', () {
      for (final _Case c in _cases) {
        test(c.why, () {
          final String out = serializeResolvedHtml(
            resolveHtmlTree(c.html, options),
            options: options,
          );
          expect(out, c.out, reason: c.html);
          final String? leadingTag = c.leadingTag;
          if (leadingTag != null) {
            expect(out, startsWith(_openTagAsRead(leadingTag)));
          }
        });
      }
    });

    group('the inline raw-tag builder ($surface)', () {
      const MarkdownEngine engine = MarkdownEngine();
      for (final _InlineCase c in _inlineCases) {
        test(c.why, () {
          final MarkdownDocument document = engine.parse(
            c.markdown,
            options: options,
          );
          expect(document.toHtml(), c.html, reason: c.markdown);
          final List<String>? raw = c.raw;
          if (raw != null) {
            final ParagraphNode paragraph =
                document.blocks.single as ParagraphNode;
            expect(
              paragraph.children.whereType<RawHtmlInlineNode>().map(
                (RawHtmlInlineNode node) => node.html,
              ),
              raw,
              reason: c.markdown,
            );
          }
        });
      }
    });
  }
}
