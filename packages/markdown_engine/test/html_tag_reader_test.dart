import 'package:markdown_engine/src/html_block_parser.dart'
    show
        HtmlAttribute,
        HtmlTagRead,
        HtmlTokenProfile,
        isVoidHtmlElement,
        opensEmptyElement,
        readHtmlTag;
import 'package:test/test.dart';

void main() {
  group('readHtmlTag and opensEmptyElement', () {
    test('reads tag names, attributes, slash flag, end flag, and end offset', () {
      // Mutation: read the slash with `endsWith('/>')` on the whole tag text ->
      // falsely marks `<u title=a/>` as `selfClosingSlash: true` even though
      // `/` is part of the unquoted attribute value `a/`.
      final HtmlTagRead uSlash = readHtmlTag(
        '<u/>',
        0,
        HtmlTokenProfile.html5,
      )!;
      expect(uSlash.name, 'u');
      expect(uSlash.isEnd, isFalse);
      expect(uSlash.attributes, isEmpty);
      expect(uSlash.selfClosingSlash, isTrue);
      expect(uSlash.end, 4);

      final HtmlTagRead smallSpacedSlash = readHtmlTag(
        'lead <SMall /> tail',
        5,
        HtmlTokenProfile.html5,
      )!;
      expect(smallSpacedSlash.name, 'small');
      expect(smallSpacedSlash.isEnd, isFalse);
      expect(smallSpacedSlash.attributes, isEmpty);
      expect(smallSpacedSlash.selfClosingSlash, isTrue);
      expect(smallSpacedSlash.end, 14);

      final HtmlTagRead abbrCheck = readHtmlTag(
        '<abbr title="&check;">',
        0,
        HtmlTokenProfile.html5,
      )!;
      expect(abbrCheck.name, 'abbr');
      expect(abbrCheck.isEnd, isFalse);
      expect(abbrCheck.attributes, const <HtmlAttribute>[
        HtmlAttribute('title', '\u2713'),
      ]);
      expect(abbrCheck.selfClosingSlash, isFalse);
      expect(abbrCheck.end, 22);

      final HtmlTagRead closeBold = readHtmlTag(
        '</B >',
        0,
        HtmlTokenProfile.html5,
      )!;
      expect(closeBold.name, 'b');
      expect(closeBold.isEnd, isTrue);
      expect(closeBold.attributes, isEmpty);
      expect(closeBold.selfClosingSlash, isFalse);
      expect(closeBold.end, 5);

      // An end tag's attributes are read as a start tag's are, so a quoted
      // `>` does not end it under html5; legacy ends it at its first `>`.
      // Mutation: end an end tag at its first `>` under html5 -> `end` is 8.
      final HtmlTagRead quotedEnd = readHtmlTag(
        '</b x=">">c',
        0,
        HtmlTokenProfile.html5,
      )!;
      expect(quotedEnd.name, 'b');
      expect(quotedEnd.isEnd, isTrue);
      expect(quotedEnd.attributes, isEmpty);
      expect(quotedEnd.end, 10);
      expect(readHtmlTag('</b x=">">c', 0, HtmlTokenProfile.legacy)!.end, 8);
      expect(readHtmlTag('</b x=">', 0, HtmlTokenProfile.html5), isNull);

      final HtmlTagRead imgQuotedAndUnquoted = readHtmlTag(
        "<img SRC=a.png Alt='x y'>",
        0,
        HtmlTokenProfile.html5,
      )!;
      expect(imgQuotedAndUnquoted.name, 'img');
      expect(imgQuotedAndUnquoted.isEnd, isFalse);
      expect(imgQuotedAndUnquoted.attributes, const <HtmlAttribute>[
        HtmlAttribute('src', 'a.png'),
        HtmlAttribute('alt', 'x y'),
      ]);
      expect(imgQuotedAndUnquoted.selfClosingSlash, isFalse);
      expect(imgQuotedAndUnquoted.end, 25);

      // Unquoted value ending in `/` immediately before `>`: the `/` belongs
      // to the attribute value, not a self-closing tag tail.
      final HtmlTagRead unquotedTrailingSlash = readHtmlTag(
        '<u title=a/>',
        0,
        HtmlTokenProfile.legacy,
      )!;
      expect(unquotedTrailingSlash.name, 'u');
      expect(unquotedTrailingSlash.attributes, const <HtmlAttribute>[
        HtmlAttribute('title', 'a/'),
      ]);
      expect(unquotedTrailingSlash.selfClosingSlash, isFalse);
      expect(
        opensEmptyElement(unquotedTrailingSlash, HtmlTokenProfile.legacy),
        isFalse,
      );

      // Repeated attribute keeps the first occurrence in source order;
      // attribute without `=` gets value `''`; stray `/` outside `/>` is
      // skipped.
      final HtmlTagRead repeatedAndValueless = readHtmlTag(
        '<details OPEN / title="first" TITLE="second" disabled>',
        0,
        HtmlTokenProfile.html5,
      )!;
      expect(repeatedAndValueless.name, 'details');
      expect(repeatedAndValueless.selfClosingSlash, isFalse);
      expect(repeatedAndValueless.attributes, const <HtmlAttribute>[
        HtmlAttribute('open', '', hasValue: false),
        HtmlAttribute('title', 'first'),
        HtmlAttribute('disabled', '', hasValue: false),
      ]);

      // Tags without a closing `>` or non-tag `<` positions return null.
      expect(readHtmlTag('<div id="x"', 0, HtmlTokenProfile.html5), isNull);
      expect(
        readHtmlTag('<div id="unclosed>', 0, HtmlTokenProfile.html5),
        isNull,
      );
      expect(readHtmlTag('</div', 0, HtmlTokenProfile.html5), isNull);
      expect(readHtmlTag('<1>', 0, HtmlTokenProfile.html5), isNull);
      expect(readHtmlTag('< a>', 0, HtmlTokenProfile.html5), isNull);
      expect(readHtmlTag('plain', 0, HtmlTokenProfile.html5), isNull);
    });

    test('opensEmptyElement honours void elements and profile slash rule', () {
      // Mutation: ignore profile in `opensEmptyElement` and treat `/>` as
      // empty under html5 (or non-empty under legacy).
      final HtmlTagRead uSlash = readHtmlTag(
        '<u/>',
        0,
        HtmlTokenProfile.html5,
      )!;
      expect(opensEmptyElement(uSlash, HtmlTokenProfile.legacy), isTrue);
      expect(opensEmptyElement(uSlash, HtmlTokenProfile.html5), isFalse);

      final HtmlTagRead brPlain = readHtmlTag(
        '<br>',
        0,
        HtmlTokenProfile.html5,
      )!;
      final HtmlTagRead brSlash = readHtmlTag(
        '<br/>',
        0,
        HtmlTokenProfile.html5,
      )!;
      expect(isVoidHtmlElement('br'), isTrue);
      expect(isVoidHtmlElement('u'), isFalse);
      expect(opensEmptyElement(brPlain, HtmlTokenProfile.legacy), isTrue);
      expect(opensEmptyElement(brPlain, HtmlTokenProfile.html5), isTrue);
      expect(opensEmptyElement(brSlash, HtmlTokenProfile.legacy), isTrue);
      expect(opensEmptyElement(brSlash, HtmlTokenProfile.html5), isTrue);
    });

    test('decodes attribute character references according to profile', () {
      // Mutation: decode attributes with the legacy rule under html5 ->
      // leaves semicolon-less `&copy!` and C1 numeric `&#x80;` undecoded or
      // unmapped under `HtmlTokenProfile.html5`.
      const String tagText = '<abbr title="&check; &amp=x &copy! &#x80;">';

      final HtmlTagRead html5Read = readHtmlTag(
        tagText,
        0,
        HtmlTokenProfile.html5,
      )!;
      expect(html5Read.attributes.single.value, '\u2713 &amp=x \u00A9! \u20AC');

      final HtmlTagRead legacyRead = readHtmlTag(
        tagText,
        0,
        HtmlTokenProfile.legacy,
      )!;
      expect(legacyRead.attributes.single.value, '\u2713 &amp=x &copy! \u0080');
    });
  });
}
