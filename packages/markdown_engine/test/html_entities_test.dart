import 'package:markdown_engine/markdown_engine.dart';
import 'package:markdown_engine/src/entities.dart'
    show decodeRawHtmlEntities, html5Entities, html5LegacyEntityNames;
import 'package:markdown_engine/src/html_block_parser.dart'
    show HtmlTokenProfile, htmlTokenProfileOf;
import 'package:test/test.dart';

void main() {
  const MarkdownEngine engine = MarkdownEngine();

  group('HTML token profile and raw-HTML character references', () {
    test('htmlTokenProfileOf depends on resolveHtml alone', () {
      // Mutation: derive the profile from htmlTagSet or githubSurface, or use
      // html5 when resolveHtml is false.
      expect(
        htmlTokenProfileOf(const MarkdownOptions()),
        HtmlTokenProfile.legacy,
      );
      expect(
        htmlTokenProfileOf(const MarkdownOptions.commonMark()),
        HtmlTokenProfile.legacy,
      );
      expect(
        htmlTokenProfileOf(const MarkdownOptions.gfm()),
        HtmlTokenProfile.legacy,
      );
      expect(
        htmlTokenProfileOf(
          const MarkdownOptions(
            resolveHtml: false,
            htmlTagSet: MarkdownHtmlTagSet.engine,
          ),
        ),
        HtmlTokenProfile.legacy,
      );
      expect(
        htmlTokenProfileOf(const MarkdownOptions.github()),
        HtmlTokenProfile.html5,
      );
      expect(
        htmlTokenProfileOf(const MarkdownOptions.githubComment()),
        HtmlTokenProfile.html5,
      );
      expect(
        htmlTokenProfileOf(
          const MarkdownOptions.github().copyWith(
            htmlTagSet: MarkdownHtmlTagSet.engine,
          ),
        ),
        HtmlTokenProfile.html5,
      );
    });

    test('html5LegacyEntityNames equals the exact 106 WHATWG legacy names', () {
      // Mutation: add or omit any name in html5LegacyEntityNames.
      const Set<String> expectedWhatwgLegacyNames = <String>{
        'AElig',
        'AMP',
        'Aacute',
        'Acirc',
        'Agrave',
        'Aring',
        'Atilde',
        'Auml',
        'COPY',
        'Ccedil',
        'ETH',
        'Eacute',
        'Ecirc',
        'Egrave',
        'Euml',
        'GT',
        'Iacute',
        'Icirc',
        'Igrave',
        'Iuml',
        'LT',
        'Ntilde',
        'Oacute',
        'Ocirc',
        'Ograve',
        'Oslash',
        'Otilde',
        'Ouml',
        'QUOT',
        'REG',
        'THORN',
        'Uacute',
        'Ucirc',
        'Ugrave',
        'Uuml',
        'Yacute',
        'aacute',
        'acirc',
        'acute',
        'aelig',
        'agrave',
        'amp',
        'aring',
        'atilde',
        'auml',
        'brvbar',
        'ccedil',
        'cedil',
        'cent',
        'copy',
        'curren',
        'deg',
        'divide',
        'eacute',
        'ecirc',
        'egrave',
        'eth',
        'euml',
        'frac12',
        'frac14',
        'frac34',
        'gt',
        'iacute',
        'icirc',
        'iexcl',
        'igrave',
        'iquest',
        'iuml',
        'laquo',
        'lt',
        'macr',
        'micro',
        'middot',
        'nbsp',
        'not',
        'ntilde',
        'oacute',
        'ocirc',
        'ograve',
        'ordf',
        'ordm',
        'oslash',
        'otilde',
        'ouml',
        'para',
        'plusmn',
        'pound',
        'quot',
        'raquo',
        'reg',
        'sect',
        'shy',
        'sup1',
        'sup2',
        'sup3',
        'szlig',
        'thorn',
        'times',
        'uacute',
        'ucirc',
        'ugrave',
        'uml',
        'uuml',
        'yacute',
        'yen',
        'yuml',
      };
      expect(expectedWhatwgLegacyNames, hasLength(106));
      expect(html5LegacyEntityNames, equals(expectedWhatwgLegacyNames));
      for (final String name in html5LegacyEntityNames) {
        expect(
          html5Entities.containsKey(name),
          isTrue,
          reason: '$name must exist in html5Entities',
        );
      }
      expect(html5LegacyEntityNames, isNot(contains('apos')));
      expect(html5LegacyEntityNames, isNot(contains('notin')));
      expect(html5LegacyEntityNames, isNot(contains('check')));
    });

    test(
      'decodes HTML5 legacy character references in raw HTML text and '
      'attributes while preserving CommonMark entity decoding in Markdown text',
      () {
        // Mutations:
        // (a) Require a semicolon under html5.
        // (b) Decode a legacy name before `=` or an ASCII alphanumeric in an
        //     attribute.
        // (c) Use the html5 profile under resolveHtml: false.
        const String source =
            '<div>a &apos; b &amp c &copy d &notin; e &lt f &nbsp g</div>\n'
            '\n'
            'Inline <span>&apos; &amp x &copy y</span> end.\n';
        const String expectedDivText =
            "a ' b & c \u00A9 d \u2209 e < f \u00A0 g";
        const String expectedInlineText = "Inline ' &amp x &copy y end.";

        final List<MarkdownOptions> html5Presets = <MarkdownOptions>[
          const MarkdownOptions.github(),
          const MarkdownOptions.githubComment(),
          const MarkdownOptions.github().copyWith(
            htmlTagSet: MarkdownHtmlTagSet.engine,
          ),
        ];

        for (final MarkdownOptions opts in html5Presets) {
          final MarkdownDocument doc = engine.parse(source, options: opts);
          expect(doc.blocks, hasLength(2));
          final HtmlBlockNode divBlock = doc.blocks[0] as HtmlBlockNode;
          expect(divBlock.resolvedBlocks, hasLength(1));
          expect(divBlock.resolvedBlocks.single.toPlainText(), expectedDivText);
          expect(doc.renderedTextOf(divBlock).text, expectedDivText);

          final ParagraphNode inlinePara = doc.blocks[1] as ParagraphNode;
          expect(inlinePara.toPlainText(), expectedInlineText);
          expect(doc.renderedTextOf(inlinePara).text, expectedInlineText);
          expect(
            doc.toHtml(),
            contains("<span>' &amp;amp x &amp;copy y</span>"),
          );

          final MarkdownDocument divAttrDoc = engine.parse(
            '<div title="&amp=x &ampy &amp;">body</div>\n',
            options: opts,
          );
          expect(
            divAttrDoc.toHtml(),
            '<div title="&amp;amp=x &amp;ampy &amp;">body</div>\n',
          );

          final MarkdownDocument linkAttrDoc = engine.parse(
            '<div><a href="https://example.org" '
            'title="&amp=x &ampy &amp;">body</a></div>\n',
            options: opts,
          );
          final AlignedBlockNode linkDiv =
              (linkAttrDoc.blocks.single as HtmlBlockNode).resolvedBlocks.single
                  as AlignedBlockNode;
          final ParagraphNode linkPara =
              linkDiv.children.single as ParagraphNode;
          final LinkNode link = linkPara.children.single as LinkNode;
          expect(link.title, '&amp=x &ampy &');
        }

        final MarkdownDocument legacyDoc = engine.parse(source);
        final HtmlBlockNode legacyDiv = legacyDoc.blocks[0] as HtmlBlockNode;
        expect(
          legacyDiv.resolvedBlocks.single.toPlainText(),
          "a ' b &amp c &copy d \u2209 e &lt f &nbsp g",
        );
        final ParagraphNode legacyInline = legacyDoc.blocks[1] as ParagraphNode;
        // A referenced apostrophe stays as written under smart punctuation.
        expect(legacyInline.toPlainText(), expectedInlineText);

        final MarkdownDocument gfmDoc = engine.parse(
          source,
          options: const MarkdownOptions.gfm(),
        );
        final HtmlBlockNode gfmDiv = gfmDoc.blocks[0] as HtmlBlockNode;
        expect(
          gfmDiv.resolvedBlocks.single.toPlainText(),
          "a ' b &amp c &copy d \u2209 e &lt f &nbsp g",
        );
        final ParagraphNode gfmInline = gfmDoc.blocks[1] as ParagraphNode;
        expect(gfmInline.toPlainText(), expectedInlineText);
      },
    );

    test('decodeRawHtmlEntities reports each reference it decodes as its '
        'start, end and decoded length, and copies the text between them '
        '(mutations: a reference reports no edit; an astral numeric '
        'reference reports one unit)', () {
      const String text = 'a &amp; b &#x1F600; c &notit; d &amp e &#; f';
      final List<int> html5 = <int>[];
      final String html5Text = decodeRawHtmlEntities(
        text,
        HtmlTokenProfile.html5,
        attribute: false,
        edits: html5,
      );
      expect(html5Text, 'a & b \u{1F600} c \u00ACit; d & e &#; f');
      expect(html5, <int>[2, 7, 1, 10, 19, 2, 22, 26, 1, 32, 36, 1]);
      final List<int> legacy = <int>[];
      final String legacyText = decodeRawHtmlEntities(
        text,
        HtmlTokenProfile.legacy,
        attribute: false,
        edits: legacy,
      );
      expect(legacyText, 'a & b \u{1F600} c &notit; d &amp e &#; f');
      expect(legacy, <int>[2, 7, 1, 10, 19, 2]);
      // Adjacent references are two edits.
      final List<int> adjacent = <int>[];
      expect(
        decodeRawHtmlEntities(
          'x &lt;&#65; y',
          HtmlTokenProfile.html5,
          attribute: false,
          edits: adjacent,
        ),
        'x <A y',
      );
      expect(adjacent, <int>[2, 6, 1, 6, 11, 1]);
      // The edits rebuild the decoded text from the source.
      for (final (List<int> edits, String decoded) in <(List<int>, String)>[
        (html5, html5Text),
        (legacy, legacyText),
      ]) {
        final StringBuffer rebuilt = StringBuffer();
        int last = 0;
        int at = 0;
        for (int e = 0; e < edits.length; e += 3) {
          rebuilt.write(text.substring(last, edits[e]));
          at += edits[e] - last;
          rebuilt.write(decoded.substring(at, at + edits[e + 2]));
          at += edits[e + 2];
          last = edits[e + 1];
        }
        rebuilt.write(text.substring(last));
        expect(rebuilt.toString(), decoded);
      }
    });

    test('decodeRawHtmlEntities handles html5 and legacy profiles across text '
        'and attribute modes', () {
      // Fast returns when no character reference matches.
      const String noAmp = 'plain text without references';
      expect(
        identical(
          decodeRawHtmlEntities(
            noAmp,
            HtmlTokenProfile.html5,
            attribute: false,
          ),
          noAmp,
        ),
        isTrue,
      );
      const String unmatchedAmp = 'a & b &; &#; &#x;';
      expect(
        identical(
          decodeRawHtmlEntities(
            unmatchedAmp,
            HtmlTokenProfile.html5,
            attribute: false,
          ),
          unmatchedAmp,
        ),
        isTrue,
      );

      // html5 text mode (attribute: false).
      expect(
        decodeRawHtmlEntities(
          '&amp c &copy d &nbsp g &lt f &QUOT',
          HtmlTokenProfile.html5,
          attribute: false,
        ),
        '& c \u00A9 d \u00A0 g < f "',
      );
      expect(
        decodeRawHtmlEntities(
          '&ampy &amp=x &amp9 &amp;',
          HtmlTokenProfile.html5,
          attribute: false,
        ),
        '&y &=x &9 &',
      );
      expect(
        decodeRawHtmlEntities(
          '&notin; &notin &notit;',
          HtmlTokenProfile.html5,
          attribute: false,
        ),
        '\u2209 \u00ACin \u00ACit;',
      );
      expect(
        decodeRawHtmlEntities(
          '&apos; &apos',
          HtmlTokenProfile.html5,
          attribute: false,
        ),
        "' &apos",
      );
      expect(
        decodeRawHtmlEntities(
          '&#65 &#65; &#0; &#x110000; &#xD800; &#x80; &#x80 &#x9F; '
          '&#x81; &#x8D; &#x8F; &#x90; &#x9D;',
          HtmlTokenProfile.html5,
          attribute: false,
        ),
        'A A \uFFFD \uFFFD \uFFFD \u20AC \u20AC \u0178 '
        '\u0081 \u008D \u008F \u0090 \u009D',
      );

      // html5 attribute mode (attribute: true).
      expect(
        decodeRawHtmlEntities(
          '&amp=x &ampy &amp9 &amp; &amp !',
          HtmlTokenProfile.html5,
          attribute: true,
        ),
        '&amp=x &ampy &amp9 & & !',
      );
      expect(
        decodeRawHtmlEntities('&amp', HtmlTokenProfile.html5, attribute: true),
        '&',
      );
      expect(
        decodeRawHtmlEntities(
          '&notin; &notin &notit; &not!',
          HtmlTokenProfile.html5,
          attribute: true,
        ),
        '\u2209 &notin &notit; \u00AC!',
      );
      expect(
        decodeRawHtmlEntities(
          '&apos; &apos &#x80; &#x9F;',
          HtmlTokenProfile.html5,
          attribute: true,
        ),
        "' &apos \u20AC \u0178",
      );

      // legacy profile (both attribute: false and attribute: true).
      for (final bool attr in <bool>[false, true]) {
        expect(
          decodeRawHtmlEntities(
            '&amp c &copy d &nbsp g &amp; &apos; &check;',
            HtmlTokenProfile.legacy,
            attribute: attr,
          ),
          "&amp c &copy d &nbsp g & ' \u2713",
        );
        expect(
          decodeRawHtmlEntities(
            '&#65 &#x80; &#x9F; &#0; &#xD800; &#x110000;',
            HtmlTokenProfile.legacy,
            attribute: attr,
          ),
          'A \u0080 \u009F \uFFFD \uFFFD \uFFFD',
        );
      }
    });

    test(
      'decodeRawHtmlEntities decodes 5- and 6-character legacy names without '
      'a semicolon in text and before a space in attributes',
      () {
        // Mutation: change i + 7 to i + 5 in the legacy lookup bound.
        expect(
          decodeRawHtmlEntities(
            '&laquo x &frac12 x &AElig x &middot x',
            HtmlTokenProfile.html5,
            attribute: false,
          ),
          '\u00AB x \u00BD x \u00C6 x \u00B7 x',
        );
        expect(
          decodeRawHtmlEntities(
            '&laquo x &frac12 x &AElig x &middot x',
            HtmlTokenProfile.html5,
            attribute: true,
          ),
          '\u00AB x \u00BD x \u00C6 x \u00B7 x',
        );
      },
    );

    test(
      'decodeRawHtmlEntities maps all 32 C1 numeric references in decimal and '
      'lowercase/uppercase hex against the HTML5 table',
      () {
        // Mutations: call _sanitizeDecodedCodePoint in place of the C1 mapping
        // in the decimal branch; drop 0x58 (X) from the hex marker.
        const Map<int, int> c1ExpectedTable = <int, int>{
          0x80: 0x20AC,
          0x81: 0x0081,
          0x82: 0x201A,
          0x83: 0x0192,
          0x84: 0x201E,
          0x85: 0x2026,
          0x86: 0x2020,
          0x87: 0x2021,
          0x88: 0x02C6,
          0x89: 0x2030,
          0x8A: 0x0160,
          0x8B: 0x2039,
          0x8C: 0x0152,
          0x8D: 0x008D,
          0x8E: 0x017D,
          0x8F: 0x008F,
          0x90: 0x0090,
          0x91: 0x2018,
          0x92: 0x2019,
          0x93: 0x201C,
          0x94: 0x201D,
          0x95: 0x2022,
          0x96: 0x2013,
          0x97: 0x2014,
          0x98: 0x02DC,
          0x99: 0x2122,
          0x9A: 0x0161,
          0x9B: 0x203A,
          0x9C: 0x0153,
          0x9D: 0x009D,
          0x9E: 0x017E,
          0x9F: 0x0178,
        };
        expect(c1ExpectedTable, hasLength(32));

        final List<String> expectedChars = <String>[
          for (int cp = 0x80; cp <= 0x9F; cp++)
            String.fromCharCode(c1ExpectedTable[cp]!),
        ];
        final String decimalInput = <String>[
          for (int cp = 0x80; cp <= 0x9F; cp++) '&#$cp;',
        ].join(' ');
        final String lowerHexInput = <String>[
          for (int cp = 0x80; cp <= 0x9F; cp++)
            '&#x${cp.toRadixString(16).toLowerCase()};',
        ].join(' ');
        final String upperHexInput = <String>[
          for (int cp = 0x80; cp <= 0x9F; cp++)
            '&#X${cp.toRadixString(16).toUpperCase()};',
        ].join(' ');
        final String expectedJoined = expectedChars.join(' ');

        for (final bool attr in <bool>[false, true]) {
          expect(
            decodeRawHtmlEntities(
              decimalInput,
              HtmlTokenProfile.html5,
              attribute: attr,
            ),
            expectedJoined,
          );
          expect(
            decodeRawHtmlEntities(
              lowerHexInput,
              HtmlTokenProfile.html5,
              attribute: attr,
            ),
            expectedJoined,
          );
          expect(
            decodeRawHtmlEntities(
              upperHexInput,
              HtmlTokenProfile.html5,
              attribute: attr,
            ),
            expectedJoined,
          );
        }
      },
    );

    test('decodeRawHtmlEntities handles supplementary code points, surrogate '
        'endpoints, and past-U+10FFFF bounds', () {
      // Mutations: change 0x10FFFF to 0xFFFF in the numeric bound; change
      // the surrogate test to value == 0xD800.
      for (final bool attr in <bool>[false, true]) {
        final String grinning = decodeRawHtmlEntities(
          '&#x1F600;',
          HtmlTokenProfile.html5,
          attribute: attr,
        );
        expect(grinning, '\u{1F600}');
        expect(grinning.codeUnits, <int>[0xD83D, 0xDE00]);

        final String maxScalar = decodeRawHtmlEntities(
          '&#x10FFFF;',
          HtmlTokenProfile.html5,
          attribute: attr,
        );
        expect(maxScalar, '\u{10FFFF}');
        expect(maxScalar.codeUnits, <int>[0xDBFF, 0xDFFF]);

        expect(
          decodeRawHtmlEntities(
            '&#x110000;',
            HtmlTokenProfile.html5,
            attribute: attr,
          ),
          '\uFFFD',
        );
        expect(
          decodeRawHtmlEntities(
            '&#xDFFF;',
            HtmlTokenProfile.html5,
            attribute: attr,
          ),
          '\uFFFD',
        );
        expect(
          decodeRawHtmlEntities(
            '&#xD800;',
            HtmlTokenProfile.html5,
            attribute: attr,
          ),
          '\uFFFD',
        );
        expect(
          decodeRawHtmlEntities(
            '&#1114112;',
            HtmlTokenProfile.html5,
            attribute: attr,
          ),
          '\uFFFD',
        );
      }
    });

    test('decodeRawHtmlEntities preserves incomplete numeric prefixes, '
        'end-of-input ampersand sequences, and >32-letter runs literally', () {
      // Mutations: omit end-of-input bounds checks on &, &#, &#x, &#X; accept
      // empty digit runs; or scan unbounded named letter runs past 32 letters.
      const List<String> literalInputs = <String>[
        '&',
        'tail&',
        '&#',
        'tail&#',
        '&#x',
        'tail&#x',
        '&#X',
        'tail&#X',
        '&#;',
        '&#x;',
        '&#X;',
        '&#xG;',
        '&#XG;',
      ];
      final List<String> overlongLetterInputs = <String>[
        '&${'z' * 33}',
        '&${'z' * 33};',
        '&${'A' * 40};',
        '&CounterClockwiseContourIntegralExtra;',
      ];
      for (final bool attr in <bool>[false, true]) {
        for (final String s in literalInputs) {
          expect(
            decodeRawHtmlEntities(s, HtmlTokenProfile.html5, attribute: attr),
            s,
            reason: 'input "$s" with attribute=$attr',
          );
        }
        for (final String s in overlongLetterInputs) {
          expect(
            decodeRawHtmlEntities(s, HtmlTokenProfile.html5, attribute: attr),
            s,
            reason: 'input "$s" with attribute=$attr',
          );
        }
      }
    });
  });
}
