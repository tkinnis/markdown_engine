import 'dart:math';

import 'package:markdown_engine/markdown_engine.dart';
import 'package:markdown_engine/src/block_parser.dart'
    show Phase1Result, parseBlocks;
import 'package:markdown_engine/src/document.dart'
    show createFrozenDocument, documentGithubControlSite;
import 'package:markdown_engine/src/entities.dart'
    show
        beginsGithubControlSite,
        firstGithubControlSite,
        githubControlSiteAfterEdit,
        html5Entities,
        replaceGithubControlCharacters;
import 'package:markdown_engine/src/incremental.dart' show fellBackToFullParse;
import 'package:markdown_engine/src/inline_parser.dart'
    show Phase2Result, parseInlines;
import 'package:test/test.dart';

const List<MarkdownOptions> githubPresets = <MarkdownOptions>[
  MarkdownOptions.github(),
  MarkdownOptions.githubComment(),
];

String presetName(MarkdownOptions o) =>
    o == const MarkdownOptions.github() ? 'github' : 'githubComment';

/// [source] parsed with no control site read, so every final text and the
/// export take the control replacement: the document a parse that finds no
/// site must equal.
MarkdownDocument replacingEverywhere(String source, MarkdownOptions options) {
  final Phase1Result phase1 = parseBlocks(source, options);
  expect(phase1.githubControlSite, 0);
  final Phase2Result phase2 = parseInlines(phase1, options);
  final MarkdownDocument document = createFrozenDocument(
    source: source,
    options: options,
    blocks: phase2.blocks,
    frontmatter: phase1.frontmatter?.frontmatter,
    footnotes: phase2.footnotes,
    undefinedFootnoteReferences: phase2.undefinedFootnoteReferences,
    linkDefinitions: phase1.linkDefinitions,
    abbreviations: phase1.abbreviations,
    normalizedSource: phase1.normalizedSource,
    omittedFrom: phase1.omittedFrom,
  );
  expect(documentGithubControlSite(document), 0);
  return document;
}

/// Expects [document], parsed from [source] under [options], to be the
/// document [replacingEverywhere] gives: the same blocks, HTML and rendered
/// text.
void expectSameAsReplacing(
  MarkdownDocument document,
  String source,
  MarkdownOptions options, {
  required String reason,
}) {
  final MarkdownDocument replacing = replacingEverywhere(source, options);
  expect(document.blocks, equals(replacing.blocks), reason: reason);
  expect(document.toHtml(), replacing.toHtml(), reason: reason);
  expect(
    document.toPlainText(style: MarkdownTextStyle.rendered),
    replacing.toPlainText(style: MarkdownTextStyle.rendered),
    reason: reason,
  );
}

/// One piece of a random document: text, raw HTML blocks and tags with
/// attributes, references and literal controls in each place final text is
/// made.
const List<String> _pieces = <String>[
  'plain words ',
  'more text\n',
  '\n\n',
  '\n\n<div align="center" title="t">\n\nin div\n\n</div>\n\n',
  '\n\n<div>raw text</div>\n\n',
  '\n\n<p title="&#169;">para &amp; &#x2014;</p>\n\n',
  '<a href="https://example.com" title="tip">link</a> ',
  '<kbd>K</kbd> ',
  '`code` ',
  '[ref](https://example.com "title") ',
  '![alt](i.png) ',
  '\n\n```\nfenced\n```\n\n',
  '\n\n<pre>pre text</pre>\n\n',
  '&#9; &#13; &#32; ',
  '&# &#x; &amp;#1; ',
  '\u0001',
  '\u0085',
  '\u007F',
  '&#1;',
  '&#x9F',
  '&#X0b;',
  '&#0000007;',
  '<span title="&#x85;">s</span> ',
  '<img src="i.png" alt="a&#2;b"> ',
  '\n\n<div title="c\u0081d">x</div>\n\n',
  '\t',
  '\u000C',
];

String _randomDocument(Random random, {required bool clean}) {
  final StringBuffer out = StringBuffer();
  final int count = 1 + random.nextInt(12);
  for (int i = 0; i < count; i++) {
    // The first fifteen pieces hold no control site.
    out.write(_pieces[random.nextInt(clean ? 15 : _pieces.length)]);
  }
  return out.toString();
}

/// The final strings of [blocks], through resolved HTML blocks: text, code,
/// heading text and ids, image and picture `alt` and `title`, link `title`,
/// anchor ids and names, a details summary and table cells. Raw HTML nodes,
/// which hold source, are left out; a node of any other type fails the test,
/// so no final string goes unread.
List<String> finalStrings(List<MarkdownBlockNode> blocks) {
  final List<String> out = <String>[];
  void inlines(List<MarkdownInlineNode> nodes) {
    for (final MarkdownInlineNode n in nodes) {
      switch (n) {
        case TextNode(:final String text):
          out.add(text);
        case CodeSpanNode(:final String literal):
          out.add(literal);
        case LinkNode():
          out.add(n.title ?? '');
          inlines(n.children);
        case ImageNode():
          out
            ..add(n.alt)
            ..add(n.title ?? '');
          inlines(n.children);
        case PictureInlineNode():
          out
            ..add(n.alt)
            ..add(n.title ?? '');
        case AnchorInlineNode():
          out
            ..add(n.id)
            ..add(n.name ?? '');
          inlines(n.children);
        case EmphasisNode():
          inlines(n.children);
        case StrongNode():
          inlines(n.children);
        case KbdInlineNode():
          inlines(n.children);
        case RawHtmlInlineNode() || SoftBreakNode() || HardBreakNode():
          break;
        default:
          fail('finalStrings does not read a ${n.runtimeType}');
      }
    }
  }

  void walk(List<MarkdownBlockNode> nodes) {
    for (final MarkdownBlockNode b in nodes) {
      switch (b) {
        case HeadingNode():
          out
            ..add(b.text)
            ..add(b.explicitId ?? '');
          inlines(b.children);
        case ParagraphNode():
          inlines(b.children);
        case CodeBlockNode():
          out.add(b.literal);
        case HtmlBlockNode():
          walk(b.resolvedBlocks);
        case AlignedBlockNode():
          walk(b.children);
        case DetailsBlockNode():
          out.add(b.summary);
          inlines(b.summaryInlines);
          walk(b.children);
        case TableNode():
          for (final TableCellNode cell in <TableCellNode>[
            ...b.headers,
            for (final List<TableCellNode> row in b.rows) ...row,
          ]) {
            inlines(cell.children);
          }
        default:
          fail('finalStrings does not read a ${b.runtimeType}');
      }
    }
  }

  walk(blocks);
  return out;
}

/// U+FFFD, which GitHub writes for a control character.
const String fffd = '\u{FFFD}';

/// A document holding a control, literal or a numeric reference, in one
/// place final text is made, with what its `html` export, its rendered `text`
/// and the AST's final strings (`ast`, [finalStrings]) hold for it, as GitHub
/// writes them. Its `options` adapts a GitHub preset to reach the place.
typedef PlacedControl = ({
  String name,
  String source,
  MarkdownOptions Function(MarkdownOptions)? options,
  List<String> html,
  List<String> text,
  List<String> ast,
});

PlacedControl placed(
  String name,
  String source, {
  MarkdownOptions Function(MarkdownOptions)? options,
  List<String> html = const <String>[],
  List<String> text = const <String>[],
  List<String> ast = const <String>[],
}) => (
  name: name,
  source: source,
  options: options,
  html: html,
  text: text,
  ast: ast,
);

final List<PlacedControl> placedControls = <PlacedControl>[
  placed(
    'the author id of an aligned div',
    '<div id="a\u0001b" align="center">\n\nx\n\n</div>\n',
    // The div is written with its attributes in the order the source
    // writes them, as GitHub's sanitizer keeps them.
    html: <String>['<div id="user-content-a${fffd}b" align="center">'],
  ),
  placed(
    'a reference in the author id of an aligned div',
    '<div align="center" id="a&#1;b">\n\nx\n\n</div>\n',
    html: <String>['<div align="center" id="user-content-a${fffd}b">'],
  ),
  placed(
    'the author id of a center the tag set keeps',
    '<center id="a\u0001b">\n\nx\n\n</center>\n',
    options: (MarkdownOptions o) =>
        o.copyWith(htmlTagSet: MarkdownHtmlTagSet.engine),
    html: <String>['<center id="user-content-a${fffd}b">'],
  ),
  placed(
    'the author id of an aligned p after a div',
    '<div>\n\n<p align="center" id="q\u0005r">p</p>\n\n</div>\n',
    html: <String>['<p align="center" id="user-content-q${fffd}r">'],
  ),
  placed(
    'code in a div',
    '<div><code>a\u0001b</code></div>\n',
    html: <String>['<code>a${fffd}b</code>'],
    text: <String>['a${fffd}b'],
    ast: <String>['a${fffd}b'],
  ),
  placed(
    'a reference in tt in a div',
    '<div><tt>a&#x1;b</tt></div>\n',
    html: <String>['<tt>a${fffd}b</tt>'],
    text: <String>['a${fffd}b'],
    ast: <String>['a${fffd}b'],
  ),
  placed(
    'a reference in pre',
    '<pre>a&#1;b</pre>\n',
    html: <String>['<pre>a${fffd}b</pre>'],
    text: <String>['a${fffd}b'],
    ast: <String>['a${fffd}b'],
  ),
  placed(
    'pre text after a tag',
    '<pre>x<b>y</b>a\u0002b</pre>\n',
    html: <String>['<pre>x<b>y</b>a${fffd}b</pre>'],
    text: <String>['xya${fffd}b'],
    ast: <String>['xya${fffd}b'],
  ),
  placed(
    'pre in a div',
    '<div>\n<pre>a\u0003b</pre>\n</div>\n',
    html: <String>['<pre>a${fffd}b</pre>'],
    text: <String>['a${fffd}b'],
    ast: <String>['a${fffd}b'],
  ),
  placed(
    'a reference in pre in a table cell',
    '<table><tr><td><pre>a&#1;b</pre></td></tr></table>\n',
    html: <String>['<td><pre>a${fffd}b</pre></td>'],
    text: <String>['a${fffd}b'],
    ast: <String>['a${fffd}b'],
  ),
  placed(
    'a picture img alt in a paragraph',
    'x <picture><source srcset="d.png" '
        'media="(prefers-color-scheme: dark)">'
        '<img src="i.png" alt="a\u0001b"></picture> y\n',
    html: <String>['<img src="i.png" alt="a${fffd}b">'],
    text: <String>['x a${fffd}b y'],
    ast: <String>['a${fffd}b'],
  ),
  placed(
    'a picture img alt in a div',
    '<div><picture><img src="i.png" alt="a\u0001b"></picture></div>\n',
    html: <String>['<img src="i.png" alt="a${fffd}b">'],
    text: <String>['a${fffd}b'],
    ast: <String>['a${fffd}b'],
  ),
  placed(
    'div text',
    '<div>a\u0001b</div>\n',
    html: <String>['<div>a${fffd}b</div>'],
    text: <String>['a${fffd}b'],
    ast: <String>['a${fffd}b'],
  ),
  placed(
    'a div title and a reference in an img alt in it',
    '<div title="a\u0001b"><img src="i.png" alt="c&#1;d"></div>\n',
    html: <String>['<div title="a${fffd}b">', 'alt="c${fffd}d"'],
    text: <String>['c${fffd}d'],
    ast: <String>['c${fffd}d'],
  ),
  placed(
    'a heading id in a div',
    '<div><h2 id="a\u0001b">h</h2></div>\n',
    html: <String>['<h2 id="user-content-a${fffd}b">'],
    ast: <String>['a${fffd}b'],
  ),
  placed(
    'a reference in an anchor name in a div',
    '<div><a name="a&#1;b">n</a></div>\n',
    html: <String>['<a name="user-content-a${fffd}b">'],
    ast: <String>['a${fffd}b'],
  ),
  placed(
    'a link title in a div',
    '<div><a href="https://e.com" title="a\u0001b">l</a></div>\n',
    html: <String>['title="a${fffd}b"'],
    ast: <String>['a${fffd}b'],
  ),
  placed(
    'kbd in a div',
    '<div><kbd>a\u0001b</kbd></div>\n',
    html: <String>['<kbd>a${fffd}b</kbd>'],
    text: <String>['a${fffd}b'],
    ast: <String>['a${fffd}b'],
  ),
  placed(
    'a span title in a div',
    '<div><span title="a\u0001b">s</span></div>\n',
    html: <String>['<span title="a${fffd}b">'],
  ),
  placed(
    'a reference in text after an inline comment',
    'x <!-- c -->a&#1;b y\n',
    html: <String>['x a${fffd}b y'],
    text: <String>['x a${fffd}b y'],
    ast: <String>['x a${fffd}b y'],
  ),
  placed(
    'an img alt after an inline comment',
    'x <!-- c --><img src="i.png" alt="a\u0001b"> y\n',
    html: <String>['alt="a${fffd}b"'],
    ast: <String>['a${fffd}b'],
  ),
  placed(
    'an inline img alt and a reference in its title',
    'x <img src="i.png" alt="a\u0001b" title="t&#1;"> y\n',
    html: <String>['alt="a${fffd}b" title="t$fffd"'],
    ast: <String>['a${fffd}b', 't$fffd'],
  ),
  placed(
    'an inline anchor name',
    'x <a name="a\u0001b">n</a> y\n',
    html: <String>['<a name="user-content-a${fffd}b">'],
    ast: <String>['a${fffd}b'],
  ),
  placed(
    'a reference in an inline span title',
    'x <span title="a&#1;b">s</span> y\n',
    html: <String>['<span title="a${fffd}b">'],
  ),
  placed(
    'a reference in an inline link title',
    'x <a href="https://e.com" title="a&#1;b">l</a> y\n',
    html: <String>['title="a${fffd}b"'],
    ast: <String>['a${fffd}b'],
  ),
  placed(
    'a filtered inline script',
    'x <script>a\u0001b</script> y\n',
    html: <String>['&lt;script&gt;a${fffd}b&lt;/script&gt;'],
    text: <String>['<script>a${fffd}b</script>'],
  ),
  placed(
    'inline kbd',
    'x <kbd>a\u0001b</kbd> y\n',
    html: <String>['<kbd>a${fffd}b</kbd>'],
    ast: <String>['a${fffd}b'],
  ),
  placed(
    'a details summary',
    '<details><summary>a\u0001b</summary>\n\nbody\n\n</details>\n',
    html: <String>['<summary>a${fffd}b</summary>'],
    ast: <String>['a${fffd}b'],
  ),
  placed(
    'Markdown text, a code span and an image alt and title',
    'a \u0001 b and `c\u0002d` and ![a\u0003](i.png "t\u0004")\n',
    html: <String>[
      'a $fffd b',
      '<code>c${fffd}d</code>',
      'alt="a$fffd" title="t$fffd"',
    ],
    ast: <String>['c${fffd}d', 't$fffd'],
  ),
  placed(
    'raw p text and a reference in it',
    '<p>t\u0090u &#x0b;</p>\n',
    html: <String>['<p>t${fffd}u $fffd</p>'],
    text: <String>['t${fffd}u $fffd'],
    ast: <String>['t${fffd}u $fffd'],
  ),
  placed(
    'a raw table cell',
    '<table><tr><td>a\u0001b</td></tr></table>\n',
    html: <String>['<td>a${fffd}b</td>'],
    text: <String>['a${fffd}b'],
    ast: <String>['a${fffd}b'],
  ),
  placed(
    'an img alt in an HTML block',
    '<img src="i.png" alt="a\u0001b">\n',
    html: <String>['alt="a${fffd}b"'],
    text: <String>['a${fffd}b'],
    ast: <String>['a${fffd}b'],
  ),
  placed(
    'text after a block comment',
    '<!-- c --> a\u0001b\n',
    html: <String>[' a${fffd}b'],
    text: <String>['a${fffd}b'],
    ast: <String>['a${fffd}b'],
  ),
  placed(
    'a filtered script block',
    '<script>a\u0001b</script>\n',
    html: <String>['&lt;script&gt;a${fffd}b&lt;/script&gt;'],
    ast: <String>['<script>a${fffd}b</script>'],
  ),
  placed(
    'text after an end tag',
    '</div>a\u0001b\n',
    html: <String>['a${fffd}b'],
    ast: <String>['a${fffd}b'],
  ),
  placed(
    'a reference in a fragment past the block depth bound',
    '<div>a&#1;b <b>c</b></div>\n',
    options: (MarkdownOptions o) =>
        o.copyWith(budgets: const MarkdownBudgets(maxHtmlBlockDepth: 1)),
    text: <String>['a${fffd}b c'],
  ),
];

void main() {
  group('A control site', () {
    test('begins at a code unit exactly when the replacement changes it', () {
      // Mutations: drop U+007F, U+0080-U+009F, U+000B or carriage return
      // from the test, or count tab, line feed or form feed.
      for (int cu = 0; cu <= 0xFFFF; cu++) {
        if (cu == 0x26) {
          continue;
        }
        final String text = String.fromCharCode(cu);
        expect(
          beginsGithubControlSite(text, 0, cu),
          replaceGithubControlCharacters(text) != text,
          reason: 'U+${cu.toRadixString(16)}',
        );
      }
    });

    test('begins at the & of a numeric reference exactly when its value is '
        'written as another character, decimal or hex, with or without the '
        ';', () {
      // Mutations: decode the value through HTML5's windows-1252 table
      // before the test, so &#x80; holds none; require the `;`; or stop
      // reading digits at the end of the range.
      final List<int> values = <int>[
        for (int v = 0; v <= 0x200; v++) v,
        0xD800,
        0xFFFF,
        0x10FFFF,
        0x110000,
        0x7FFFFFFF,
      ];
      for (final int v in values) {
        final bool written =
            v <= 0xFFFF &&
            replaceGithubControlCharacters(String.fromCharCode(v)) !=
                String.fromCharCode(v);
        for (final String reference in <String>[
          '&#$v;',
          '&#$v',
          '&#00$v;',
          '&#x${v.toRadixString(16)};',
          '&#X${v.toRadixString(16).toUpperCase()}',
        ]) {
          expect(
            firstGithubControlSite('x$reference y', 0, reference.length + 2),
            written ? 1 : -1,
            reason: reference,
          );
        }
      }
      expect(firstGithubControlSite('&#1;', 0, 1), 0);
      expect(firstGithubControlSite('&#x80;', 0, 6), 0);
      for (final String text in <String>[
        '&',
        '&#',
        '&#;',
        '&#x',
        '&#x;',
        '&#a;',
        '&amp;#1;',
        '&#169;',
      ]) {
        expect(firstGithubControlSite(text, 0, text.length), -1, reason: text);
      }
    });

    test('is none in what any named reference decodes to', () {
      // The premise that a source with no site makes no final text holding
      // a character GitHub writes as U+FFFD: a named reference never decodes
      // to one.
      for (final MapEntry<String, String> entry in html5Entities.entries) {
        expect(
          replaceGithubControlCharacters(entry.value),
          entry.value,
          reason: entry.key,
        );
      }
    });
  });

  for (final MarkdownOptions opts in githubPresets) {
    group('A parse under ${presetName(opts)}', () {
      final MarkdownEngine engine = MarkdownEngine(defaultOptions: opts);

      test('records no site for a document with none, which is the '
          'replacing parse\'s document', () {
        // Mutation: record a site for a reference whose value is kept.
        const String source =
            '# Title &amp; &#169;\n\n'
            '<div align="center" id="top" title="&#x2014;">\n\n'
            '**bold** &#9;tab\tand\u000Cfeed &#10;\n\n'
            '</div>\n\n'
            '<p>raw &lt;text&gt; &#32;</p>\n\n'
            'x <a href="https://example.com" title="t">l</a> `c` '
            '[r](https://example.com "ti")\n';
        final MarkdownDocument document = engine.parse(source);
        expect(documentGithubControlSite(document), -1);
        expectSameAsReplacing(document, source, opts, reason: source);
      });

      test('records the first site of a literal control in text, an '
          'attribute value and raw HTML text, and of a numeric reference in '
          'text and an attribute, decimal and hex', () {
        // Mutations: find no site for a reference (so the parse skips the
        // replacement it needs), for a C1 or delete control, or for a
        // control in raw HTML.
        final List<(String, String)> cases = <(String, String)>[
          ('text literal', 'a \u0001 b\n'),
          ('text C1', 'a \u0085 b\n'),
          ('text delete', 'a \u007F b\n'),
          (
            'attribute literal',
            '<a href="https://e.com" title="x\u0007y">l</a>\n',
          ),
          ('raw HTML text', '<div>\n\nq\n\n</div>\n\n<p>t\u0090u</p>\n'),
          ('raw HTML block text', '<div>a\u0002b</div>\n'),
          ('decimal reference in text', 'x &#1; y\n'),
          ('hex reference in text', 'x &#x9F; y\n'),
          ('hex reference without ;', 'x &#x9f y\n'),
          ('reference to a carriage return', 'x &#13; y\n'),
          ('C1 reference HTML5 maps', 'x &#x80; y\n'),
          (
            'decimal reference in an attribute',
            '<a href="https://e.com" title="p&#7;q">l</a>\n',
          ),
          (
            'hex reference in an attribute',
            '<p><img src="i.png" alt="a&#X1F;b"></p>\n',
          ),
          ('reference in raw HTML text', '<p>t &#x0b; u</p>\n'),
          ('reference in a code span', 'x `a&#1;b` y\n'),
        ];
        for (final (String name, String source) in cases) {
          final MarkdownDocument document = engine.parse(source);
          final int expected = firstGithubControlSite(source, 0, source.length);
          expect(expected, greaterThanOrEqualTo(0), reason: name);
          expect(documentGithubControlSite(document), expected, reason: name);
          expectSameAsReplacing(document, source, opts, reason: name);
        }
        // Each U+FFFD shows in the output.
        for (final String source in <String>[
          'a \u0001 b\n',
          '<p>t\u0090u</p>\n',
          'x &#1; y\n',
          '<a href="https://e.com" title="p&#7;q">l</a>\n',
        ]) {
          expect(engine.parse(source).toHtml(), contains('�'), reason: source);
        }
      });

      test('gives the replacing parse\'s document for random documents', () {
        // Mutations: break any part of the fast path: report no site for a
        // reference, skip the delete or C1 test, or skip the replacement in
        // a place whose site the parse did not find.
        final Random random = Random(opts.hashCode ^ 20261213);
        int clean = 0;
        int withSite = 0;
        for (int doc = 0; doc < 400; doc++) {
          final String source = _randomDocument(random, clean: doc % 3 == 0);
          final MarkdownDocument document = engine.parse(source);
          final int site = firstGithubControlSite(source, 0, source.length);
          expect(documentGithubControlSite(document), site, reason: source);
          expectSameAsReplacing(document, source, opts, reason: source);
          site < 0 ? clean++ : withSite++;
        }
        expect(clean, greaterThan(100));
        expect(withSite, greaterThan(100));
      });

      test('records no site under a source that needs normalizing, and '
          'replaces there as everywhere', () {
        // A source the clean line split cannot take records 0.
        const String source = 'a\r\nb &#1; c\r\n\r\n<p>\u0085</p>\r\n';
        final MarkdownDocument document = engine.parse(source);
        expect(documentGithubControlSite(document), 0);
        expect(
          document.toHtml(),
          engine.parse(source.replaceAll('\r\n', '\n')).toHtml(),
        );
      });

      test('reads a frontmatter for its site', () {
        // Mutation: read only the body after the frontmatter.
        final MarkdownOptions withFrontmatter = opts.copyWith(
          frontmatter: true,
        );
        const String dirty = '---\ntitle: a\u0001b\n---\n# Body\n';
        const String clean = '---\ntitle: ab\n---\n# Body &#1;\n';
        final MarkdownDocument dirtyDocument = engine.parse(
          dirty,
          options: withFrontmatter,
        );
        expect(dirtyDocument.frontmatter, isNotNull);
        expect(
          documentGithubControlSite(dirtyDocument),
          dirty.indexOf('\u0001'),
        );
        expect(
          documentGithubControlSite(
            engine.parse(clean, options: withFrontmatter),
          ),
          clean.indexOf('&#1;'),
        );
      });
    });

    group('Each place final text is made under ${presetName(opts)}', () {
      // The places that skip the control replacement when a document has no
      // control site, each held to what GitHub writes: a control there is
      // U+FFFD in the HTML export, the rendered text and the AST.
      // Mutations: skip the replacement at any one of them whatever the
      // site.
      for (final PlacedControl c in placedControls) {
        test(c.name, () {
          final MarkdownOptions options = c.options == null
              ? opts
              : c.options!(opts);
          final MarkdownDocument document = MarkdownEngine(
            defaultOptions: options,
          ).parse(c.source);
          expect(
            documentGithubControlSite(document),
            firstGithubControlSite(c.source, 0, c.source.length),
          );
          expect(documentGithubControlSite(document), greaterThanOrEqualTo(0));
          final List<String> htmls = <String>[
            document.toHtml(),
            document.toHtml(render: const MarkdownHtmlRenderOptions()),
            HtmlRenderer(options: options).render(document.blocks),
          ];
          final String text = document.toPlainText(
            style: MarkdownTextStyle.rendered,
          );
          final List<String> ast = finalStrings(document.blocks);
          for (final String out in <String>[...htmls, text, ...ast]) {
            expect(replaceGithubControlCharacters(out), out, reason: out);
          }
          for (final String html in htmls) {
            for (final String expected in c.html) {
              expect(html, contains(expected));
            }
          }
          for (final String expected in c.text) {
            expect(text, contains(expected));
          }
          for (final String expected in c.ast) {
            expect(ast.join('\n'), contains(expected));
          }
        });
      }
    });

    group('Incremental edits under ${presetName(opts)}', () {
      final IncrementalMarkdownParser parser = IncrementalMarkdownParser(
        engine: MarkdownEngine(defaultOptions: opts),
      );

      test('an edit that brings in the only control moves the site to it, '
          'and one that takes it out leaves none', () {
        // Mutation: keep the previous document's site across the edit, so a
        // control the edit brings in stays in the output.
        const String base =
            'Intro paragraph with words.\n\n'
            '<div align="center">\n\nCentered &#169; text\n\n</div>\n\n'
            '<p>raw &# x</p>\n\n'
            'Closing paragraph.\n';
        final int rawRef = base.indexOf('&# x') + 2;
        final List<(String, int, int, String)> edits =
            <(String, int, int, String)>[
              ('a literal control in text', 5, 5, '\u0001'),
              ('the control taken out', 5, 6, ''),
              (
                'digits completing a reference in raw HTML',
                rawRef,
                rawRef,
                '1;',
              ),
              ('the digits taken out', rawRef, rawRef + 2, ''),
              (
                'a C1 control in the last paragraph',
                base.length - 3,
                base.length - 3,
                '\u0085',
              ),
              ('a kept reference beside it', 0, 0, '&#169; '),
            ];
        IncrementalParseResult result = parser.parseIncremental(base);
        expect(documentGithubControlSite(result.document), -1);
        String source = base;
        for (final (String name, int start, int oldEnd, String inserted)
            in edits) {
          source = source.replaceRange(start, oldEnd, inserted);
          result = parser.parseIncremental(
            source,
            previousResult: result,
            edit: MarkdownTextEdit(
              startOffset: start,
              oldEndOffset: oldEnd,
              newEndOffset: start + inserted.length,
            ),
          );
          expect(fellBackToFullParse(result), isFalse, reason: name);
          expect(
            documentGithubControlSite(result.document),
            firstGithubControlSite(source, 0, source.length),
            reason: name,
          );
          expect(
            result.document.toHtml(),
            replacingEverywhere(source, opts).toHtml(),
            reason: name,
          );
        }
        expect(documentGithubControlSite(result.document), greaterThan(0));
      });

      test('an edit right after a hex letter of a reference that makes its '
          'value a control moves the site to its &, in text, a raw HTML '
          'block attribute and raw p text', () {
        // Mutation: leave the hex letters out of the code units the read
        // steps back over to a reference's `&`, so the edit is read from its
        // start and the control stays raw in the output.
        const List<(String, String)> references = <(String, String)>[
          ('&#xf1;', '&#xf;'),
          ('&#XB0;', '&#XB;'),
          ('&#x1a0;', '&#x1a;'),
        ];
        const List<(String, String)> places = <(String, String)>[
          ('text', 'Intro paragraph.\n\nx REF y\n\nClosing paragraph.\n'),
          (
            'a raw HTML block attribute',
            'Intro paragraph.\n\n<div title="REF">\n\nz\n\n</div>\n\n'
                'Closing paragraph.\n',
          ),
          (
            'raw p text',
            'Intro paragraph.\n\n<p>raw REF text</p>\n\nClosing paragraph.\n',
          ),
        ];
        for (final (String place, String template) in places) {
          for (final (String before, String after) in references) {
            final String reason = '$before -> $after in $place';
            final String base = template.replaceFirst('REF', before);
            final String edited = template.replaceFirst('REF', after);
            // The edit takes out the digit after the reference's last letter.
            final int start = base.indexOf(before) + after.length - 1;
            expect(
              base.replaceRange(start, start + 1, ''),
              edited,
              reason: reason,
            );
            IncrementalParseResult result = parser.parseIncremental(base);
            expect(documentGithubControlSite(result.document), -1);
            result = parser.parseIncremental(
              edited,
              previousResult: result,
              edit: MarkdownTextEdit(
                startOffset: start,
                oldEndOffset: start + 1,
                newEndOffset: start,
              ),
            );
            expect(fellBackToFullParse(result), isFalse, reason: reason);
            expect(
              documentGithubControlSite(result.document),
              edited.indexOf(after),
              reason: reason,
            );
            final String html = result.document.toHtml();
            expect(html, contains(fffd), reason: reason);
            expect(
              html,
              replacingEverywhere(edited, opts).toHtml(),
              reason: reason,
            );
          }
        }
      });

      test(
        'a full reparse after an edit reads the new source for its site',
        () {
          // Mutation: record no site on the windowed full reparse, or keep the
          // previous one.
          const String base = 'a[^1] b\n\n<p>x</p>\n\n[^1]: note\n';
          IncrementalParseResult result = parser.parseIncremental(base);
          final String dirty = base.replaceFirst('x', 'x\u0001');
          result = parser.parseIncremental(dirty, previousResult: result);
          expect(fellBackToFullParse(result), isTrue);
          expect(
            documentGithubControlSite(result.document),
            dirty.indexOf('\u0001'),
          );
          expect(result.document.toHtml(), contains('�'));
          result = parser.parseIncremental(base, previousResult: result);
          expect(documentGithubControlSite(result.document), -1);
          expect(
            result.document.toHtml(),
            replacingEverywhere(base, opts).toHtml(),
          );
        },
      );
    });
  }

  group('The site after an edit', () {
    test('is the exact site of the new text when the old one is exact, and a '
        'lower bound when the old one is', () {
      // Mutations: read the edit from its start without stepping back to a
      // reference's `&`; move a site after the edit by nothing; or keep an
      // old site the edit took out.
      final Random random = Random(20261213);
      const List<String> pieces = <String>[
        'a',
        ' ',
        '\n',
        '&',
        '#',
        'x',
        '1',
        '9',
        'f',
        'b',
        'A',
        'B',
        'C',
        'D',
        'E',
        'F',
        'X',
        ';',
        '\u0001',
        '\u0085',
        'é',
      ];
      String piece(int n) {
        final StringBuffer out = StringBuffer();
        for (int i = 0; i < n; i++) {
          out.write(pieces[random.nextInt(pieces.length)]);
        }
        return out.toString();
      }

      int moved = 0;
      for (int round = 0; round < 20000; round++) {
        final String oldText = piece(random.nextInt(24));
        final int start = random.nextInt(oldText.length + 1);
        final int oldEnd = start + random.nextInt(oldText.length - start + 1);
        final String inserted = piece(random.nextInt(5));
        final String newText = oldText.replaceRange(start, oldEnd, inserted);
        final int oldSite = firstGithubControlSite(oldText, 0, oldText.length);
        final int newSite = firstGithubControlSite(newText, 0, newText.length);
        final int after = githubControlSiteAfterEdit(
          newText: newText,
          editStart: start,
          oldEnd: oldEnd,
          newEnd: start + inserted.length,
          oldSite: oldSite,
        );
        expect(after, newSite, reason: '$oldText -> $newText');
        if (oldSite != newSite) {
          moved++;
        }
        // From a site that read nothing, the result stays a lower bound.
        final int fromUnknown = githubControlSiteAfterEdit(
          newText: newText,
          editStart: start,
          oldEnd: oldEnd,
          newEnd: start + inserted.length,
          oldSite: 0,
        );
        if (newSite >= 0) {
          expect(fromUnknown, inInclusiveRange(0, newSite));
        } else {
          expect(fromUnknown, anyOf(-1, greaterThanOrEqualTo(0)));
        }
      }
      expect(moved, greaterThan(1000));
    });

    test('steps back over every code unit a reference reads up to the '
        'edit', () {
      // Every edit of each text below, with the code unit [cu] in a
      // reference's body or after its `&`, against the site read from the
      // whole new text. Mutations: leave the `#`, the `x` or `X`, the
      // hexadecimal letters or the decimal digits out of the read back.
      const List<String> inserts = <String>['', '1', '0', ';', 'g'];
      final List<int> codeUnits = <int>[
        for (int cu = 0; cu < 0x180; cu++) cu,
        0x2028,
        0xFF10,
        0xFF41,
      ];
      int checked = 0;
      for (final int cu in codeUnits) {
        final String c = String.fromCharCode(cu);
        for (final String oldText in <String>[
          '&${c}g;',
          '&#${c}g;',
          '&#x${c}g;',
          '&#x1${c}0;',
          '&#X1${c}0;',
          '&#1${c}0;',
        ]) {
          final int oldSite = firstGithubControlSite(
            oldText,
            0,
            oldText.length,
          );
          for (int start = 0; start <= oldText.length; start++) {
            for (int oldEnd = start; oldEnd <= oldText.length; oldEnd++) {
              for (final String inserted in inserts) {
                final String newText = oldText.replaceRange(
                  start,
                  oldEnd,
                  inserted,
                );
                expect(
                  githubControlSiteAfterEdit(
                    newText: newText,
                    editStart: start,
                    oldEnd: oldEnd,
                    newEnd: start + inserted.length,
                    oldSite: oldSite,
                  ),
                  firstGithubControlSite(newText, 0, newText.length),
                  reason: '$oldText -> $newText',
                );
                checked++;
              }
            }
          }
        }
      }
      expect(checked, greaterThan(100000));
    });
  });

  group('A streamed document', () {
    test('never records no site for text that holds one, and replaces as a '
        'whole parse does', () {
      // Mutation: record the site of the text streamed so far as none.
      for (final MarkdownOptions opts in githubPresets) {
        final MarkdownEngine engine = MarkdownEngine(defaultOptions: opts);
        final StreamingMarkdownController stream = StreamingMarkdownController(
          options: opts,
        );
        const List<String> chunks = <String>[
          '# Title\n\nclean text ',
          'and more\n\n<div>\n\n',
          'raw &#',
          '1; split reference\n\n</div>\n\n',
          'tail \u0085 C1\n',
        ];
        for (final String chunk in chunks) {
          stream.append(chunk);
          final String text = stream.buffer;
          final int site = documentGithubControlSite(stream.document);
          final int first = firstGithubControlSite(text, 0, text.length);
          if (first >= 0) {
            expect(site, inInclusiveRange(0, first), reason: text);
          }
          expect(stream.document.toHtml(), engine.parse(text).toHtml());
        }
        final MarkdownDocument finished = stream.finish();
        expect(finished.toHtml(), engine.parse(stream.buffer).toHtml());
        expect(finished.toHtml(), contains('�'));
      }
    });

    test('replaces a control in a one-line paragraph extended in place and in '
        'each table row appended', () {
      // Mutation: let a resolver reset for a paragraph or a table row skip
      // the replacement.
      for (final MarkdownOptions opts in githubPresets) {
        final MarkdownEngine engine = MarkdownEngine(defaultOptions: opts);
        final StreamingMarkdownController stream = StreamingMarkdownController(
          options: opts,
        );
        const List<String> chunks = <String>[
          'one line ',
          'a\u0001b ',
          'c&#2;d',
          '\n\n| h |\n| - |\n',
          '| e\u0003f |\n',
          '| g&#4;h |\n',
        ];
        for (final String chunk in chunks) {
          stream.append(chunk);
          final String html = stream.document.toHtml();
          final String text = stream.buffer;
          expect(html, engine.parse(text).toHtml(), reason: text);
          expect(replaceGithubControlCharacters(html), html, reason: text);
          if (firstGithubControlSite(text, 0, text.length) >= 0) {
            expect(html, contains(fffd), reason: text);
          }
        }
        expect(stream.finish().toHtml(), engine.parse(stream.buffer).toHtml());
      }
    });
  });
}
