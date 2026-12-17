import 'package:markdown_engine/markdown_engine.dart';
import 'package:markdown_engine/src/entities.dart'
    show
        decodeRawHtmlEntities,
        replaceGithubControlCharacters,
        replaceGithubControlCharactersInRawHtml;
import 'package:markdown_engine/src/html_block_parser.dart'
    show HtmlTokenProfile;
import 'package:markdown_engine/src/security.dart' show githubDropsImageSource;
import 'package:test/test.dart';

/// The replacement character GitHub writes for a control character.
const String r = '�';

const MarkdownEngine engine = MarkdownEngine();

const List<MarkdownOptions> githubPresets = <MarkdownOptions>[
  MarkdownOptions.github(),
  MarkdownOptions.githubComment(),
];

String presetName(MarkdownOptions o) =>
    o == const MarkdownOptions.github() ? 'github' : 'githubComment';

/// The attributes of the first `<tag ...>` element in [html], unescaped.
Map<String, String> attributesOf(String html, String tag) {
  final RegExpMatch? element = RegExp('<$tag\\b([^>]*)>').firstMatch(html);
  expect(element, isNotNull, reason: 'no <$tag> in $html');
  final Map<String, String> out = <String, String>{};
  for (final RegExpMatch m in RegExp(
    r'([a-zA-Z-]+)="([^"]*)"',
  ).allMatches(element!.group(1)!)) {
    out[m.group(1)!] = m
        .group(2)!
        .replaceAll('&quot;', '"')
        .replaceAll('&#x27;', "'")
        .replaceAll('&lt;', '<')
        .replaceAll('&gt;', '>')
        .replaceAll('&amp;', '&');
  }
  return out;
}

/// The one inline node of type [T] in [nodes], searched depth first.
T inlineOf<T extends MarkdownInlineNode>(List<MarkdownInlineNode> nodes) {
  final List<T> found = <T>[];
  void walk(List<MarkdownInlineNode> list) {
    for (final MarkdownInlineNode n in list) {
      if (n is T) {
        found.add(n);
      }
      walk(switch (n) {
        LinkNode(:final List<MarkdownInlineNode> children) => children,
        ImageNode(:final List<MarkdownInlineNode> children) => children,
        EmphasisNode(:final List<MarkdownInlineNode> children) => children,
        StrongNode(:final List<MarkdownInlineNode> children) => children,
        _ => const <MarkdownInlineNode>[],
      });
    }
  }

  walk(nodes);
  expect(found, hasLength(1), reason: 'expected one $T');
  return found.single;
}

/// The inline children of the single paragraph [block] or of the single
/// paragraph an HTML block resolves to (unwrapping `<div>` [AlignedBlockNode]s).
List<MarkdownInlineNode> paragraphInlines(MarkdownBlockNode block) {
  MarkdownBlockNode cur = block;
  if (cur is HtmlBlockNode) {
    cur = cur.resolvedBlocks.single;
  }
  while (cur is AlignedBlockNode) {
    cur = cur.children.single;
  }
  return (cur as ParagraphNode).children;
}

void main() {
  group('replaceGithubControlCharacters', () {
    test('replaces exactly U+0001-U+0008, U+000B, U+000E-U+001F, U+007F and '
        'U+0080-U+009F with U+FFFD, and U+000D with U+000A', () {
      // Mutation: drop any range from the set, add tab, line feed or form
      // feed to it, or keep the carriage return.
      final Set<int> replaced = <int>{
        for (int cu = 0x01; cu <= 0x08; cu++) cu,
        0x0B,
        for (int cu = 0x0E; cu <= 0x1F; cu++) cu,
        0x7F,
        for (int cu = 0x80; cu <= 0x9F; cu++) cu,
      };
      for (int cu = 0x00; cu <= 0x2FF; cu++) {
        final String input = 'a${String.fromCharCode(cu)}b';
        expect(
          replaceGithubControlCharacters(input),
          cu == 0x0D
              ? 'a\nb'
              : replaced.contains(cu)
              ? 'a${r}b'
              : input,
          reason: 'U+${cu.toRadixString(16)}',
        );
      }
      expect(
        replaceGithubControlCharacters('\u0001\u0085x\u0007\u009F'),
        '$r${r}x$r$r',
      );
    });

    test('returns its argument when nothing is replaced', () {
      // Mutation: always build a new string.
      final String plain = String.fromCharCodes(<int>[
        0x61, 0x09, 0x0A, 0x0C, 0x20, 0x7E, 0xA0, 0x20AC, 0xFFFD, //
      ]);
      expect(identical(replaceGithubControlCharacters(plain), plain), isTrue);
      const String empty = '';
      expect(identical(replaceGithubControlCharacters(empty), empty), isTrue);
    });

    test('writes a carriage return as a line feed, the last code unit '
        'included', () {
      // Mutation: leave U+000D out of the code units the scan tests, so a
      // string whose only change is a carriage return comes back unchanged.
      expect(replaceGithubControlCharacters('a\rb'), 'a\nb');
      expect(replaceGithubControlCharacters('a\r'), 'a\n');
      expect(replaceGithubControlCharacters('\r\u0001\r'), '\n$r\n');
    });

    test('the export\'s raw text writes a reference to a carriage return as a '
        'line feed and keeps every other kept reference as written', () {
      // Mutation: keep a reference to U+000D as written.
      expect(
        replaceGithubControlCharactersInRawHtml('a&#13;b&#x0D;c&#xd;d&#13e'),
        'a\nb\nc\nd\ne',
      );
      expect(
        replaceGithubControlCharactersInRawHtml('&#10; &#x80; &amp; &#x01;'),
        '&#10; &#x80; &amp; $r',
      );
    });
  });

  for (final MarkdownOptions opts in githubPresets) {
    group('control characters under ${presetName(opts)}', () {
      test('C0 and DEL, literal or referenced, in Markdown text and a raw '
          'div', () {
        // Mutation: run the pass under resolveHtml: false only; leave
        // character references in the export's raw text as written.
        const String source =
            'Markdown text: A\u0001B A\u0007B A\u007FB ref &#x01; &#x07; '
            '&#x7F;\n'
            '\n'
            '<div>A\u0001B A\u0007B A\u007FB ref &#x01; &#x07; &#x7F;</div>\n';
        final MarkdownDocument doc = engine.parse(source, options: opts);
        expect(
          doc.blocks[0].toPlainText(),
          'Markdown text: A${r}B A${r}B A${r}B ref $r $r $r',
        );
        final HtmlBlockNode div = doc.blocks[1] as HtmlBlockNode;
        expect(
          div.resolvedBlocks.single.toPlainText(),
          'A${r}B A${r}B A${r}B ref $r $r $r',
        );
        expect(
          doc.toHtml(),
          '<p>Markdown text: A${r}B A${r}B A${r}B ref $r $r $r</p>\n'
          '<div>A${r}B A${r}B A${r}B ref $r $r $r</div>\n',
        );
      });

      test('C1, literal or referenced, in Markdown text, an inline span, a '
          'raw div, a code span and an alt', () {
        // Mutations: skip code spans; replace before the C1 table (the raw
        // div's &#x80; gives U+FFFD, not €); skip attribute values.
        const String source =
            'Markdown text: A\u0080B N\u0085N F\u009FF ref &#x80; &#x85; '
            '&#x9F;\n'
            '\n'
            'Inline <span>A\u0080B N\u0085N F\u009FF ref &#x80; &#x85; '
            '&#x9F;</span> end.\n'
            '\n'
            '<div>A\u0080B N\u0085N F\u009FF ref &#x80; &#x85; &#x9F;</div>\n'
            '\n'
            '`code A\u0080B`\n'
            '\n'
            '<img alt="A\u0080B" src="a.png">\n';
        final MarkdownDocument doc = engine.parse(source, options: opts);
        expect(
          doc.blocks[0].toPlainText(),
          'Markdown text: A${r}B N${r}N F${r}F ref $r $r $r',
        );
        expect(
          doc.blocks[1].toPlainText(),
          'Inline A${r}B N${r}N F${r}F ref $r $r $r end.',
        );
        final HtmlBlockNode div = doc.blocks[2] as HtmlBlockNode;
        expect(
          div.resolvedBlocks.single.toPlainText(),
          'A${r}B N${r}N F${r}F ref € … Ÿ',
        );
        expect(
          inlineOf<CodeSpanNode>(paragraphInlines(doc.blocks[3])).literal,
          'code A${r}B',
        );
        expect(
          inlineOf<ImageNode>(paragraphInlines(doc.blocks[4])).alt,
          'A${r}B',
        );

        final String html = doc.toHtml();
        expect(
          html,
          '<p>Markdown text: A${r}B N${r}N F${r}F ref $r $r $r</p>\n'
          '<p>Inline <span>A${r}B N${r}N F${r}F ref $r $r $r</span> end.</p>\n'
          '<div>A${r}B N${r}N F${r}F ref € … Ÿ</div>\n'
          '<p><code>code A${r}B</code></p>\n'
          '<p><img alt="A${r}B" src="a.png"></p>\n',
        );
        // The div's text as an HTML5 reader reads the export equals the
        // text GitHub writes.
        final String divText = RegExp(
          '<div>([^<]*)</div>',
        ).firstMatch(html)!.group(1)!;
        expect(
          decodeRawHtmlEntities(
            divText,
            HtmlTokenProfile.html5,
            attribute: false,
          ),
          'A${r}B N${r}N F${r}F ref € … Ÿ',
        );
      });

      test('code spans on every inline path, a fence, a math block, link '
          'and image titles and an image alt', () {
        // Mutations: skip code spans (each of the scanner, the single-span
        // and the several-span paths); skip block literals; skip titles;
        // skip the plain-text path.
        final MarkdownDocument doc = engine.parse(
          'Plain A\u0007B text\n'
          '\n'
          '`a\u0007` x `b\u0085`\n'
          '\n'
          'p `c\u0001` q\n'
          '\n'
          '*e* ``d\u007F`` `f\u0007`\n'
          '\n'
          '```\n'
          'A\u0085B \u0001 &#x80;\n'
          '```\n'
          '\n'
          '\$\$\n'
          'A\u0007B\n'
          '\$\$\n'
          '\n'
          '[x](u "t\u0007i") ![a\u0001&#x9F;](v "t&#x85;") A&#65 &#x80;\n',
          options: opts,
        );
        expect(doc.blocks[0].toPlainText(), 'Plain A${r}B text');
        final List<MarkdownInlineNode> twoSpans =
            (doc.blocks[1] as ParagraphNode).children;
        expect(
          twoSpans.whereType<CodeSpanNode>().map((CodeSpanNode c) => c.literal),
          <String>['a$r', 'b$r'],
        );
        expect(
          inlineOf<CodeSpanNode>(paragraphInlines(doc.blocks[2])).literal,
          'c$r',
        );
        expect(
          paragraphInlines(
            doc.blocks[3],
          ).whereType<CodeSpanNode>().map((CodeSpanNode c) => c.literal),
          <String>['d$r', 'f$r'],
        );
        expect((doc.blocks[4] as CodeBlockNode).literal, 'A${r}B $r &#x80;\n');
        expect((doc.blocks[5] as MathBlockNode).latex, 'A${r}B');
        final List<MarkdownInlineNode> last = paragraphInlines(doc.blocks[6]);
        final LinkNode link = last.whereType<LinkNode>().single;
        expect(link.title, 't${r}i');
        final ImageNode image = last.whereType<ImageNode>().single;
        expect(image.alt, 'a$r$r');
        expect(image.title, 't$r');
        expect(last.last, isA<TextNode>());
        expect((last.last as TextNode).text, ' A&#65 $r');
      });

      test('the corpus image title reads ctrl\u{FFFD}title', () {
        // Mutation: truncate the title at its first C0 control.
        const String source =
            '<p><img src="https://example.org/icon.png" '
            'alt="bidi&#x202E;label" title="ctrl&#x0007;title"></p>\n'
            '\n'
            '<p><a href="&#106;avascript:alert(1)" id="safe-id_1">blocked '
            'href</a></p>\n';
        final MarkdownDocument doc = engine.parse(source, options: opts);
        final ImageNode image = inlineOf<ImageNode>(
          paragraphInlines(doc.blocks[0]),
        );
        expect(image.title, 'ctrl${r}title');
        expect(image.alt, 'bidi\u202Elabel');
        final Map<String, String> attrs = attributesOf(doc.toHtml(), 'img');
        expect(attrs['title'], 'ctrl${r}title');
        expect(attrs['alt'], 'bidi\u202Elabel');
        expect(attrs['src'], 'https://example.org/icon.png');
      });

      test('tab and form feed are kept in text and attributes', () {
        // Mutation: add tab or form feed to the replaced set; truncate an
        // attribute at a C0 control.
        final MarkdownDocument tabs = engine.parse(
          'Markdown\ttab\ttext.\n'
          '\n'
          '<div>raw\ttab\ttext</div>\n'
          '\n'
          '<p>para\ttab</p>\n'
          '\n'
          '<span title="a\tb">s</span>\n',
          options: opts,
        );
        expect(tabs.blocks[0].toPlainText(), 'Markdown\ttab\ttext.');
        expect(
          tabs.toHtml(),
          '<p>Markdown\ttab\ttext.</p>\n'
          '<div>raw\ttab\ttext</div>\n'
          '<p>para\ttab</p>\n'
          '<p><span title="a\tb">s</span></p>\n',
        );
        final MarkdownDocument formFeeds = engine.parse(
          'Markdown\u000Cformfeed text.\n'
          '\n'
          '<div>raw\u000Cformfeed text</div>\n'
          '\n'
          '<p>para\u000Cff</p>\n'
          '\n'
          '<span title="a\u000Cb">s</span>\n',
          options: opts,
        );
        expect(
          formFeeds.blocks[0].toPlainText(),
          'Markdown\u000Cformfeed text.',
        );
        expect(
          formFeeds.toHtml(),
          '<p>Markdown\u000Cformfeed text.</p>\n'
          '<div>raw\u000Cformfeed text</div>\n'
          '<p>para\u000Cff</p>\n'
          '<p><span title="a\u000Cb">s</span></p>\n',
        );
      });

      test('a bare CR and a CRLF are a line feed in text and attributes', () {
        // Mutation: keep the carriage return. The comment surface writes a
        // soft break as a line break, as GitHub's comment view does.
        final String softBreak = opts == const MarkdownOptions.github()
            ? '\n'
            : '<br />\n';
        expect(
          engine
              .parse(
                'Markdown text\rafter cr.\n'
                '\n'
                '<div>raw\rcr text</div>\n'
                '\n'
                '<span title="a\rb">s</span>\n',
                options: opts,
              )
              .toHtml(),
          '<p>Markdown text${softBreak}after cr.</p>\n'
          '<div>raw\ncr text</div>\n'
          '<p><span title="a\nb">s</span></p>\n',
        );
        expect(
          engine
              .parse(
                '<div title="a\r\nb">x</div>\r\n\r\n<div>y\r\nz</div>\r\n',
                options: opts,
              )
              .toHtml(),
          '<div title="a\nb">x</div>\n<div>y\nz</div>\n',
        );
      });

      test('U+0001, U+0007, U+007F and U+0085 in href, src, id and name '
          'give U+FFFD', () {
        // Mutation: truncate any attribute at a C0 control under
        // resolveHtml. Ids keep their case here; every capture value is
        // already lowercase.
        final MarkdownDocument doc = engine.parse(
          '<a href="https://example.com/\u0007x" name="n\u0007m" '
          'id="i\u0007d">link</a>\n'
          '\n'
          '<img src="https://example.com/\u0007i.png" alt="a">\n'
          '\n'
          '<div id="d\u0001e" name="x\u0001y">t</div>\n',
          options: opts,
        );
        final LinkNode link = inlineOf<LinkNode>(
          paragraphInlines(doc.blocks[0]),
        );
        expect(link.destination, 'https://example.com/${r}x');
        final ImageNode image = inlineOf<ImageNode>(
          paragraphInlines(doc.blocks[1]),
        );
        expect(image.destination, 'https://example.com/${r}i.png');
        final String html = doc.toHtml();
        final Map<String, String> a = attributesOf(html, 'a');
        // The href is written as GitHub writes it, U+FFFD unescaped.
        expect(a['href'], 'https://example.com/${r}x');
        expect(a['id'], 'user-content-i${r}d');
        expect(a['name'], 'user-content-n${r}m');
        expect(
          attributesOf(html, 'img')['src'],
          'https://example.com/${r}i.png',
        );
        expect(attributesOf(html, 'div')['id'], 'user-content-d${r}e');

        // The same attributes in a raw block, through the export scanner.
        final String blockHtml = engine
            .parse(
              '<div><a href="https://example.com/\u0007x" name="n\u0007m" '
              'id="i\u0007d">link</a></div>\n',
              options: opts,
            )
            .toHtml();
        expect(attributesOf(blockHtml, 'a'), <String, String>{
          'href': 'https://example.com/${r}x',
          'id': 'user-content-i${r}d',
          'name': 'user-content-n${r}m',
        });

        for (final String control in <String>['\u007F', '\u0085']) {
          final MarkdownDocument del = engine.parse(
            '<a href="https://example.com/${control}x" id="a${control}b" '
            'name="a${control}c">del</a>\n'
            '\n'
            '<div><a href="https://example.com/${control}x" '
            'id="a${control}b" name="a${control}c">del</a></div>\n',
            options: opts,
          );
          expect(
            inlineOf<LinkNode>(paragraphInlines(del.blocks[0])).destination,
            'https://example.com/${r}x',
          );
          final String delHtml = del.toHtml();
          final Map<String, String> inlineA = attributesOf(delHtml, 'a');
          expect(inlineA['href'], 'https://example.com/${r}x');
          expect(inlineA['id'], 'user-content-a${r}b');
          expect(inlineA['name'], 'user-content-a${r}c');
          expect(
            attributesOf(delHtml.substring(delHtml.indexOf('<div>')), 'a'),
            <String, String>{
              'href': 'https://example.com/${r}x',
              'id': 'user-content-a${r}b',
              'name': 'user-content-a${r}c',
            },
          );
        }

        // An aligned block's id.
        expect(
          attributesOf(
            engine
                .parse(
                  '<div align="center" id="a\u0007b">\n\nx\n\n</div>\n',
                  options: opts,
                )
                .toHtml(),
            'div',
          )['id'],
          'user-content-a${r}b',
        );
      });

      test('a tab survives in href, id and name, and an img src holding a '
          'tab is empty', () {
        // Mutations: keep a tab-holding img src; drop the src attribute;
        // truncate any attribute at a C0 control.
        final MarkdownDocument doc = engine.parse(
          '<a href="https://exa\tmple.com/p\tq" id="t\tab" '
          'name="t\tab2">link</a>\n'
          '\n'
          '<img src="https://example.com/a\tb.png" alt="t">\n',
          options: opts,
        );
        final LinkNode link = inlineOf<LinkNode>(
          paragraphInlines(doc.blocks[0]),
        );
        expect(link.destination, 'https://exa\tmple.com/p\tq');
        final String html = doc.toHtml();
        final Map<String, String> a = attributesOf(html, 'a');
        expect(Uri.decodeFull(a['href']!), 'https://exa\tmple.com/p\tq');
        expect(a['id'], 'user-content-t\tab');
        expect(a['name'], 'user-content-t\tab2');
        expect(html, contains('<img src="" alt="t">'));
        expect(
          inlineOf<ImageNode>(paragraphInlines(doc.blocks[1])).destination,
          '',
        );

        // In a paragraph.
        final MarkdownDocument inline = engine.parse(
          'x <img src="https://example.com/a\tb.png" alt="t"> y\n',
          options: opts,
        );
        final ImageNode inlineImage = inlineOf<ImageNode>(
          paragraphInlines(inline.blocks.single),
        );
        expect(inlineImage.destination, '');
        expect(inlineImage.alt, 't');
        expect(attributesOf(inline.toHtml(), 'img'), <String, String>{
          'src': '',
          'alt': 't',
        });

        // Inside a raw block element.
        final MarkdownDocument nested = engine.parse(
          '<div><img src="https://example.com/a\tb.png" alt="t"></div>\n',
          options: opts,
        );
        expect(nested.toHtml(), contains('<img src="" alt="t">'));
      });

      test('form feed in href, id and name is kept and a CR there is a line '
          'feed', () {
        // Mutation: truncate any attribute at a C0 control.
        final MarkdownDocument doc = engine.parse(
          '<a href="https://example.com/a\u000Cb" id="f\u000Cid" '
          'name="f\u000Cn">ff</a>\n'
          '\n'
          '<div><a href="https://example.com/c\rd" id="c\rid" '
          'name="c\rn">cr</a></div>\n',
          options: opts,
        );
        expect(
          inlineOf<LinkNode>(paragraphInlines(doc.blocks[0])).destination,
          'https://example.com/a\u000Cb',
        );
        final String html = doc.toHtml();
        final Map<String, String> ff = attributesOf(html, 'a');
        expect(Uri.decodeFull(ff['href']!), 'https://example.com/a\u000Cb');
        expect(ff['id'], 'user-content-f\u000Cid');
        expect(ff['name'], 'user-content-f\u000Cn');
        expect(
          attributesOf(html.substring(html.indexOf('<div>')), 'a'),
          <String, String>{
            'href': 'https://example.com/c\nd',
            'id': 'user-content-c\nid',
            'name': 'user-content-c\nn',
          },
        );
      });

      test('a streamed open fence replaces a control in each append', () {
        // Mutation: build the streamed fence's literal from the raw tail.
        final StreamingMarkdownController stream = StreamingMarkdownController(
          options: opts,
        );
        stream.append('```\n');
        stream.append('A\u0085');
        stream.append('B\n');
        expect(
          (stream.document.blocks.single as CodeBlockNode).literal,
          'A${r}B\n',
        );
        stream.append('C\u0001D\n');
        expect(
          (stream.document.blocks.single as CodeBlockNode).literal,
          'A${r}B\nC${r}D\n',
        );
        stream.append('```\n');
        expect(
          (stream.finish().blocks.single as CodeBlockNode).literal,
          'A${r}B\nC${r}D\n',
        );
      });

      test('an angle autolink label and every inline math form', () {
        // Mutations: build the autolink label from the raw source; build
        // any MathInlineNode's latex from the raw source.
        final MarkdownDocument auto = engine.parse(
          'x <http://a\u0085b.com> y\n',
          options: opts,
        );
        final LinkNode link = inlineOf<LinkNode>(
          paragraphInlines(auto.blocks.single),
        );
        expect((link.children.single as TextNode).text, 'http://a${r}b.com');
        expect(auto.toHtml(), contains('>http://a${r}b.com</a>'));

        String latexOf(String source, MarkdownOptions options) =>
            inlineOf<MathInlineNode>(
              paragraphInlines(
                engine.parse(source, options: options).blocks.single,
              ),
            ).latex;
        expect(latexOf('x \$a\u0001b\$ y\n', opts), 'a${r}b');
        expect(latexOf('x \$\$c\u0007d\$\$ y\n', opts), 'c${r}d');
        expect(latexOf('x \$`e\u0085`\$ y\n', opts), 'e$r');
        expect(
          engine.parse('x \$a\u0001b\$ y\n', options: opts).toHtml(),
          contains('\$a${r}b\$'),
        );
        final MarkdownOptions both = opts.copyWith(
          mathSyntax: MarkdownMathSyntax.both,
        );
        expect(latexOf('x \\(f\u0001g\\) y\n', both), 'f${r}g');
        final MarkdownOptions engineMath = opts.copyWith(
          mathSyntax: MarkdownMathSyntax.engine,
        );
        expect(latexOf('x \$h\u0001i\$ y\n', engineMath), 'h${r}i');
        expect(latexOf('x \\(j\u0007k\\) y\n', engineMath), 'j${r}k');
      });

      test('raw pre and code literals, a paragraph img src and an unquoted '
          'attribute value', () {
        // Mutations: decode a raw pre's or code's text without the pass;
        // decode a paragraph img's attributes without the pass; decode an
        // unquoted attribute value without the pass.
        CodeBlockNode codeOf(String source) {
          final MarkdownDocument doc = engine.parse(source, options: opts);
          final HtmlBlockNode html = doc.blocks.single as HtmlBlockNode;
          MarkdownBlockNode cur = html.resolvedBlocks.single;
          while (cur is AlignedBlockNode) {
            cur = cur.children.single;
          }
          return cur as CodeBlockNode;
        }

        expect(codeOf('<pre>p\u0001p</pre>\n').literal, 'p${r}p');
        expect(codeOf('<pre><b>b\u0001</b>x</pre>\n').literal, 'b${r}x');
        expect(
          codeOf('<div><pre><code>c\u0001</code></pre></div>\n').literal,
          'c$r',
        );
        expect(
          inlineOf<CodeSpanNode>(
            paragraphInlines(
              engine
                  .parse('<div><code>c\u0001</code></div>\n', options: opts)
                  .blocks
                  .single,
            ),
          ).literal,
          'c$r',
        );

        final MarkdownDocument img = engine.parse(
          'x <img src="https://example.com/\u0007i.png" alt="a\u0001" '
          'title="t\u0085"> y\n',
          options: opts,
        );
        final ImageNode image = inlineOf<ImageNode>(
          paragraphInlines(img.blocks.single),
        );
        expect(image.destination, 'https://example.com/${r}i.png');
        expect(image.alt, 'a$r');
        expect(image.title, 't$r');

        final MarkdownDocument unquoted = engine.parse(
          'x <a href=https://e.com/\u0007x>l</a> y\n'
          '\n'
          '<div><a href=https://e.com/\u0001y>m</a></div>\n',
          options: opts,
        );
        expect(
          inlineOf<LinkNode>(paragraphInlines(unquoted.blocks[0])).destination,
          'https://e.com/${r}x',
        );
        final String html = unquoted.toHtml();
        expect(
          attributesOf(html.substring(html.indexOf('<div>')), 'a')['href'],
          'https://e.com/${r}y',
        );
      });

      test('a fence and a math block parseIncremental rebuilds', () {
        // Mutation: rebuild a shifted code or math block, keeping its id,
        // from its raw literal. The footnote makes each edit a full reparse
        // that carries the blocks outside the edit from the previous
        // document.
        final IncrementalMarkdownParser parser = IncrementalMarkdownParser(
          engine: MarkdownEngine(defaultOptions: opts),
        );
        String source(String lead, String code, String math) =>
            '$lead[^1]\n\n```\n$code\n```\n\n\$\$\n$math\n\$\$\n\n'
            '[^1]: n\n';
        IncrementalParseResult result = parser.parseIncremental(
          source('a', 'x\u0085y', 'm\u0085n'),
        );
        final List<String> ids = <String>[
          result.document.blocks[1].blockId,
          result.document.blocks[2].blockId,
        ];
        for (final (String lead, String code, String math) edit
            in <(String, String, String)>[
              ('ab', 'x\u0085y', 'm\u0085n'),
              ('ab', 'x\u0085yz\u0001', 'm\u0085n'),
              ('ab', 'x\u0085yz\u0001', 'm\u0085no\u0007'),
            ]) {
          result = parser.parseIncremental(
            source(edit.$1, edit.$2, edit.$3),
            previousResult: result,
          );
          final List<MarkdownBlockNode> blocks = result.document.blocks;
          expect(<String>[blocks[1].blockId, blocks[2].blockId], ids);
          expect(
            (blocks[1] as CodeBlockNode).literal,
            '${replaceGithubControlCharacters(edit.$2)}\n',
          );
          expect(
            (blocks[2] as MathBlockNode).latex,
            replaceGithubControlCharacters(edit.$3),
          );
          expect(
            result.document.toHtml(),
            engine
                .parse(source(edit.$1, edit.$2, edit.$3), options: opts)
                .toHtml(),
          );
        }
      });

      test('text after an inline bogus comment, a budget cut, a filtered '
          'tag, text past the depth bounds and a center anchor id', () {
        // Mutations: drop the pass from the text after an inline bogus
        // comment, the budget-cut leaf, a filtered tag, the text or an
        // attribute of a tag past the inline depth bound, the text of a
        // fragment past the block depth bound or the center anchor id.
        expect(
          engine.parse('x <!-->\u0001 y\n', options: opts).toHtml(),
          '<p>x $r y</p>\n',
        );
        expect(
          paragraphInlines(
            engine
                .parse('x <![CDATA[ c > d\u0001 ]]> y\n', options: opts)
                .blocks
                .single,
          ).whereType<TextNode>().map((TextNode t) => t.text).join(),
          'x  d$r ]]> y',
        );
        final MarkdownDocument cut = engine.parse(
          'p q\n\na\u0001 *b*\n',
          options: opts.copyWith(budgets: const MarkdownBudgets(maxTokens: 1)),
        );
        expect(
          (paragraphInlines(cut.blocks[1]).single as TextNode).text,
          'a$r *b*',
        );
        expect(
          paragraphInlines(
            engine
                .parse('x <title a="\u0001"> y\n', options: opts)
                .blocks
                .single,
          ).whereType<TextNode>().map((TextNode t) => t.text).join(),
          'x <title a="$r"> y',
        );
        final MarkdownDocument pastInline = engine.parse(
          'x <span><b title="\u0001">y\u0001</b></span> z\n',
          options: opts.copyWith(
            budgets: const MarkdownBudgets(maxHtmlInlineDepth: 1),
          ),
        );
        expect(
          pastInline.toPlainText(style: MarkdownTextStyle.rendered),
          'x y$r z',
        );
        expect(
          pastInline.toHtml(),
          '<p>x <span><b title="$r">y$r</b></span> z</p>\n',
        );
        // A block bound of 0 skips the `div`, and its text is a paragraph.
        expect(
          engine
              .parse(
                '<div>a\u0001b</div>\n',
                options: opts.copyWith(
                  budgets: const MarkdownBudgets(maxHtmlBlockDepth: 0),
                ),
              )
              .toPlainText(style: MarkdownTextStyle.rendered),
          'a${r}b',
        );
        final MarkdownDocument center = engine.parse(
          '<center id="a\u0007b">\n\nx\n\n</center>\n',
          options: opts.copyWith(
            htmlTagSet: MarkdownHtmlTagSet.engine,
            alignedBlocks: true,
          ),
        );
        expect(center.blocks.single, isA<AlignedBlockNode>());
        expect(
          attributesOf(center.toHtml(), 'center')['id'],
          'user-content-a${r}b',
        );
      });
    });
  }

  for (final MarkdownOptions opts in githubPresets) {
    group('a carriage return from a character reference under '
        '${presetName(opts)}', () {
      test('in Markdown text is one line feed in one text leaf, the spaces '
          'around it kept', () {
        // Mutations: keep U+000D; turn the reference into a soft break (the
        // node kinds, and `<br />` under githubComment, which writes a soft
        // break as a line break); drop the spaces around it.
        final MarkdownDocument doc = engine.parse('x &#13; y\n', options: opts);
        final List<MarkdownInlineNode> inlines =
            (doc.blocks.single as ParagraphNode).children;
        expect(inlines, hasLength(1));
        expect(inlines.single, isA<TextNode>());
        expect((inlines.single as TextNode).text, 'x \n y');
        expect(doc.toHtml(), '<p>x \n y</p>\n');
      });

      test('between two inline tags and in the text after them', () {
        // Mutation: keep U+000D.
        final MarkdownDocument doc = engine.parse(
          'x <span>&#x0D;</span> y\n',
          options: opts,
        );
        final List<MarkdownInlineNode> inlines =
            (doc.blocks.single as ParagraphNode).children;
        expect(inlines, hasLength(5));
        expect(inlines[1], isA<RawHtmlInlineNode>());
        expect((inlines[2] as TextNode).text, '\n');
        expect(inlines[3], isA<RawHtmlInlineNode>());
        expect(doc.toHtml(), '<p>x <span>\n</span> y</p>\n');
        expect(
          engine
              .parse('x <span>&#x0D;</span> y &#13; z\n', options: opts)
              .toHtml(),
          '<p>x <span>\n</span> y \n z</p>\n',
        );
      });

      test('in an HTML block\'s text and its attribute value, and in a link '
          'title', () {
        // Mutations: leave decodeRawHtmlText's output unmapped (the block
        // text and the title); keep the export's reference to U+000D as
        // written (the block export); leave an export attribute site that
        // bypasses the owner unrouted (the title export).
        final MarkdownDocument block = engine.parse(
          '<div title="a&#13;b">t &#x0D;u</div>\n',
          options: opts,
        );
        expect(
          (block.blocks.single as HtmlBlockNode).resolvedBlocks.single
              .toPlainText(),
          't \nu',
        );
        expect(block.toHtml(), '<div title="a\nb">t \nu</div>\n');
        final MarkdownDocument link = engine.parse(
          '[l](/u "a&#13;b")\n',
          options: opts,
        );
        expect(
          inlineOf<LinkNode>(
            (link.blocks.single as ParagraphNode).children,
          ).title,
          'a\nb',
        );
        expect(attributesOf(link.toHtml(), 'a')['title'], 'a\nb');
      });
    });
  }

  test('githubDropsImageSource holds for a src with a tab only', () {
    // Mutation: test for any white space.
    expect(githubDropsImageSource('https://example.com/a\tb.png'), isTrue);
    expect(githubDropsImageSource('https://example.com/a b.png'), isFalse);
    expect(githubDropsImageSource('https://example.com/a\nb.png'), isFalse);
    expect(githubDropsImageSource('https://example.com/ab.png'), isFalse);
  });

  group('MarkdownOptions() keeps control characters', () {
    test('U+0080 in Markdown text and a raw div', () {
      // Mutation: run the pass under resolveHtml: false.
      final MarkdownDocument doc = engine.parse(
        'A\u0080B &#x80; `c\u0007`\n'
        '\n'
        '<div>A\u0080B</div>\n'
        '\n'
        '```\n'
        'x\u0085\n'
        '```\n',
      );
      final List<MarkdownInlineNode> inlines =
          (doc.blocks[0] as ParagraphNode).children;
      expect((inlines.first as TextNode).text, 'A\u0080B \u0080 ');
      expect(inlineOf<CodeSpanNode>(inlines).literal, 'c\u0007');
      expect(
        (doc.blocks[1] as HtmlBlockNode).resolvedBlocks.single.toPlainText(),
        'A\u0080B',
      );
      expect((doc.blocks[2] as CodeBlockNode).literal, 'x\u0085\n');
      expect(
        doc.toHtml(),
        '<p>A\u0080B \u0080 <code>c\u0007</code></p>\n'
        '<div>A\u0080B</div>\n'
        '<pre><code>x\u0085\n</code></pre>\n',
      );
    });

    test('a carriage return from a character reference stays U+000D', () {
      // Mutation: apply the line-feed mapping under resolveHtml: false.
      final MarkdownDocument text = engine.parse('x &#13; y\n');
      expect(
        ((text.blocks.single as ParagraphNode).children.single as TextNode)
            .text,
        'x \r y',
      );
      expect(text.toHtml(), '<p>x \r y</p>\n');
      final MarkdownDocument span = engine.parse('x <span>&#x0D;</span> y\n');
      expect(
        ((span.blocks.single as ParagraphNode).children[2] as TextNode).text,
        '\r',
      );
      expect(span.toHtml(), '<p>x <span>\r</span> y</p>\n');
      expect(
        engine.parse('x <span>&#x0D;</span> y &#13; z\n').toHtml(),
        '<p>x <span>\r</span> y \r z</p>\n',
      );
      final MarkdownDocument div = engine.parse('<div>a &#13; b</div>\n');
      expect(
        (div.blocks.single as HtmlBlockNode).resolvedBlocks.single
            .toPlainText(),
        'a \r b',
      );
      expect(div.toHtml(), '<div>a &#13; b</div>\n');
      final MarkdownDocument link = engine.parse('[l](/u "a&#13;b")\n');
      expect(
        inlineOf<LinkNode>(
          (link.blocks.single as ParagraphNode).children,
        ).title,
        'a\rb',
      );
    });

    test('an attribute keeps its control and its tab-holding src', () {
      // Mutation: run the pass or the empty-src rule under resolveHtml:
      // false.
      final MarkdownDocument doc = engine.parse(
        '<p><img src="https://example.org/icon.png" alt="x" '
        'title="ctrl&#x0007;title"></p>\n'
        '\n'
        'x <img src="https://example.com/a\tb.png" alt="t"> y\n',
      );
      expect(
        inlineOf<ImageNode>(paragraphInlines(doc.blocks[0])).title,
        'ctrl\u0007title',
      );
      expect(
        inlineOf<ImageNode>(paragraphInlines(doc.blocks[1])).destination,
        'https://example.com/a\tb.png',
      );
      final String html = doc.toHtml();
      expect(html, contains('title="ctrl&#x0007;title"'));
      expect(html, contains('src="https://example.com/a%09b.png"'));
    });
  });
}
