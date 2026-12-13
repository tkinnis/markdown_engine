import 'package:markdown_engine/markdown_engine.dart';
import 'package:markdown_engine/src/html_block_parser.dart'
    show
        HtmlAttribute,
        HtmlTagCursor,
        HtmlTagRead,
        HtmlTokenProfile,
        htmlTokenProfileOf,
        isVoidHtmlElement,
        opensEmptyElement,
        readHtmlTag;
import 'package:test/test.dart';

/// A tag as a case expects it read.
typedef _Tag = ({
  String name,
  bool isEnd,
  List<HtmlAttribute> attributes,
  bool selfClosingSlash,
  int end,
});

/// One reading: the text, the offset of the `<` read, the profile, and the
/// tag read, or null when none is.
typedef _Case = ({
  String why,
  String source,
  int offset,
  HtmlTokenProfile profile,
  _Tag? tag,
});

const HtmlTokenProfile _html5 = HtmlTokenProfile.html5;
const HtmlTokenProfile _legacy = HtmlTokenProfile.legacy;

_Tag _start(
  String name,
  int end, {
  List<HtmlAttribute> attributes = const <HtmlAttribute>[],
  bool slash = false,
}) => (
  name: name,
  isEnd: false,
  attributes: attributes,
  selfClosingSlash: slash,
  end: end,
);

_Tag _endTag(String name, int end) => (
  name: name,
  isEnd: true,
  attributes: const <HtmlAttribute>[],
  selfClosingSlash: false,
  end: end,
);

/// The cases both forms of the tag reader are held to.
final List<_Case> _cases = <_Case>[
  // Mutation: read the slash with `endsWith('/>')` on the whole tag text ->
  // falsely marks `<u title=a/>` as `selfClosingSlash: true` even though `/`
  // is part of the unquoted attribute value `a/`.
  (
    why: 'a slash before > closes the tag as written',
    source: '<u/>',
    offset: 0,
    profile: _html5,
    tag: _start('u', 4, slash: true),
  ),
  (
    why: 'a name is lowercased and a spaced slash still closes',
    source: 'lead <SMall /> tail',
    offset: 5,
    profile: _html5,
    tag: _start('small', 14, slash: true),
  ),
  (
    why: 'a quoted value is decoded',
    source: '<abbr title="&check;">',
    offset: 0,
    profile: _html5,
    tag: _start(
      'abbr',
      22,
      attributes: const <HtmlAttribute>[HtmlAttribute('title', '\u2713')],
    ),
  ),
  (
    why: 'an end tag has a lowercased name and no attributes',
    source: '</B >',
    offset: 0,
    profile: _html5,
    tag: _endTag('b', 5),
  ),
  // An end tag's attributes are read as a start tag's are, so a quoted `>`
  // does not end it under html5; legacy ends it at its first `>`.
  // Mutation: end an end tag at its first `>` under html5 -> `end` is 8.
  (
    why: 'a quoted > does not end an html5 end tag',
    source: '</b x=">">c',
    offset: 0,
    profile: _html5,
    tag: _endTag('b', 10),
  ),
  (
    why: 'a legacy end tag ends at its first >',
    source: '</b x=">">c',
    offset: 0,
    profile: _legacy,
    tag: _endTag('b', 8),
  ),
  (
    why: 'an html5 end tag whose quoted value never closes has no end',
    source: '</b x=">',
    offset: 0,
    profile: _html5,
    tag: null,
  ),
  (
    why: 'quoted and unquoted values, names lowercased',
    source: "<img SRC=a.png Alt='x y'>",
    offset: 0,
    profile: _html5,
    tag: _start(
      'img',
      25,
      attributes: const <HtmlAttribute>[
        HtmlAttribute('src', 'a.png'),
        HtmlAttribute('alt', 'x y'),
      ],
    ),
  ),
  // Unquoted value ending in `/` immediately before `>`: the `/` belongs to
  // the attribute value, not a self-closing tag tail.
  (
    why: 'an unquoted value keeps a / before >',
    source: '<u title=a/>',
    offset: 0,
    profile: _legacy,
    tag: _start(
      'u',
      12,
      attributes: const <HtmlAttribute>[HtmlAttribute('title', 'a/')],
    ),
  ),
  // Repeated attribute keeps the first occurrence in source order; attribute
  // without `=` gets value `''`; stray `/` outside `/>` is skipped.
  (
    why: 'the first of a repeated name, bare names, a stray slash',
    source: '<details OPEN / title="first" TITLE="second" disabled>',
    offset: 0,
    profile: _html5,
    tag: _start(
      'details',
      54,
      attributes: const <HtmlAttribute>[
        HtmlAttribute('open', '', hasValue: false),
        HtmlAttribute('title', 'first'),
        HtmlAttribute('disabled', '', hasValue: false),
      ],
    ),
  ),
  // Mutation: end a quoted value at a `>` inside it -> the tag ends early
  // and the values after it are lost.
  (
    why: 'a > inside a double- or single-quoted value is part of it',
    source: '<img alt="a>b" src=\'c>d\' title=e>',
    offset: 0,
    profile: _html5,
    tag: _start(
      'img',
      33,
      attributes: const <HtmlAttribute>[
        HtmlAttribute('alt', 'a>b'),
        HtmlAttribute('src', 'c>d'),
        HtmlAttribute('title', 'e'),
      ],
    ),
  ),
  (
    why: 'a > inside a quoted value is part of it under legacy too',
    source: '<a title=">" href=x>',
    offset: 0,
    profile: _legacy,
    tag: _start(
      'a',
      20,
      attributes: const <HtmlAttribute>[
        HtmlAttribute('title', '>'),
        HtmlAttribute('href', 'x'),
      ],
    ),
  ),
  (
    why: 'an = followed by > gives an empty value',
    source: '<a b=>',
    offset: 0,
    profile: _html5,
    tag: _start(
      'a',
      6,
      attributes: const <HtmlAttribute>[HtmlAttribute('b', '')],
    ),
  ),
  (
    why: 'a name beyond ASCII is lowercased as a whole',
    source: '<x \u212Aey=1 kEY=2>',
    offset: 0,
    profile: _html5,
    tag: _start(
      'x',
      15,
      attributes: const <HtmlAttribute>[HtmlAttribute('key', '1')],
    ),
  ),
  (
    why: 'a tag read at an offset',
    source: 'x <p class="a b">y',
    offset: 2,
    profile: _html5,
    tag: _start(
      'p',
      17,
      attributes: const <HtmlAttribute>[HtmlAttribute('class', 'a b')],
    ),
  ),
  // Mutation: decode attributes with the legacy rule under html5 -> leaves
  // semicolon-less `&copy!` and C1 numeric `&#x80;` undecoded or unmapped
  // under `HtmlTokenProfile.html5`.
  (
    why: 'html5 decodes as HTML5 reads an attribute',
    source: '<abbr title="&check; &amp=x &copy! &#x80;">',
    offset: 0,
    profile: _html5,
    tag: _start(
      'abbr',
      43,
      attributes: const <HtmlAttribute>[
        HtmlAttribute('title', '\u2713 &amp=x \u00A9! \u20AC'),
      ],
    ),
  ),
  (
    why: 'legacy decodes by the legacy rule',
    source: '<abbr title="&check; &amp=x &copy! &#x80;">',
    offset: 0,
    profile: _legacy,
    tag: _start(
      'abbr',
      43,
      attributes: const <HtmlAttribute>[
        HtmlAttribute('title', '\u2713 &amp=x &copy! \u0080'),
      ],
    ),
  ),
  // Tags without a closing `>` or non-tag `<` positions read no tag.
  (
    why: 'no > after the attributes',
    source: '<div id="x"',
    offset: 0,
    profile: _html5,
    tag: null,
  ),
  (
    why: 'a quoted value that never closes',
    source: '<div id="unclosed>',
    offset: 0,
    profile: _html5,
    tag: null,
  ),
  (
    why: 'an end tag with no >',
    source: '</div',
    offset: 0,
    profile: _html5,
    tag: null,
  ),
  (
    why: 'a digit after <',
    source: '<1>',
    offset: 0,
    profile: _html5,
    tag: null,
  ),
  (
    why: 'a space after <',
    source: '< a>',
    offset: 0,
    profile: _html5,
    tag: null,
  ),
  (
    why: 'no < at the offset',
    source: 'plain',
    offset: 0,
    profile: _html5,
    tag: null,
  ),
];

/// One form of the tag reader: the tag read at an offset of a text, or null.
typedef _Form =
    HtmlTagRead? Function(String source, int offset, HtmlTokenProfile profile);

/// Reads the tag through [HtmlTagCursor] alone, keeping the first of a
/// repeated name as [readHtmlTag] does, and checks the cursor's in-place
/// name comparisons against the names it copies.
HtmlTagRead? _readThroughCursor(
  String source,
  int offset,
  HtmlTokenProfile profile,
) {
  final HtmlTagCursor tag = HtmlTagCursor(profile);
  if (!tag.start(source, offset)) {
    return null;
  }
  final List<HtmlAttribute> attributes = <HtmlAttribute>[];
  final Set<String> names = <String>{};
  while (tag.moveNextAttribute()) {
    final String name = tag.attributeName;
    expect(tag.attributeNameIs(name), isTrue, reason: name);
    expect(tag.attributeNameIs('${name}x'), isFalse, reason: name);
    if (names.add(name)) {
      attributes.add(
        HtmlAttribute(
          name,
          tag.attributeValue,
          hasValue: tag.attributeHasValue,
        ),
      );
    }
  }
  if (tag.end < 0) {
    return null;
  }
  expect(tag.nameIs(tag.name), isTrue);
  return HtmlTagRead(
    name: tag.name,
    isEnd: tag.isEnd,
    attributes: attributes,
    selfClosingSlash: tag.selfClosingSlash,
    end: tag.end,
  );
}

final Map<String, _Form> _forms = <String, _Form>{
  'readHtmlTag': readHtmlTag,
  'HtmlTagCursor': _readThroughCursor,
};

/// [read] as the fields a case compares, the attributes as a list compared
/// element by element.
Map<String, Object>? _asTag(HtmlTagRead? read) => read == null
    ? null
    : _fields((
        name: read.name,
        isEnd: read.isEnd,
        attributes: read.attributes,
        selfClosingSlash: read.selfClosingSlash,
        end: read.end,
      ));

Map<String, Object>? _fields(_Tag? tag) => tag == null
    ? null
    : <String, Object>{
        'name': tag.name,
        'isEnd': tag.isEnd,
        'attributes': List<HtmlAttribute>.of(tag.attributes),
        'selfClosingSlash': tag.selfClosingSlash,
        'end': tag.end,
      };

/// The value [read] gives the attribute [name], or null when it has none.
String? _attribute(HtmlTagRead read, String name) {
  for (final HtmlAttribute attribute in read.attributes) {
    if (attribute.name == name) {
      return attribute.value;
    }
  }
  return null;
}

void main() {
  group('the tag reader, read whole and through the cursor', () {
    for (final MapEntry<String, _Form> form in _forms.entries) {
      test('${form.key} reads every case as the table says', () {
        for (final _Case c in _cases) {
          expect(
            _asTag(form.value(c.source, c.offset, c.profile)),
            _fields(c.tag),
            reason: '${c.why}: ${c.source}',
          );
        }
      });
    }

    test('both forms read the same tag at every < of a mixed text', () {
      const String text =
          '<a x=">">t</A ><b/>< c><img SRC=1 src=2 alt>'
          "<p title='q>r' class=c>x</p y=\">\"><i data-x=\"&amp;\"><d";
      for (final HtmlTokenProfile profile in HtmlTokenProfile.values) {
        for (
          int at = text.indexOf('<');
          at != -1;
          at = text.indexOf('<', at + 1)
        ) {
          expect(
            _asTag(_readThroughCursor(text, at, profile)),
            _asTag(readHtmlTag(text, at, profile)),
            reason: '$profile at $at',
          );
        }
      }
    });

    test('one cursor reads tag after tag, and skipToEnd answers the end', () {
      // Mutation: answer the end in skipToEnd without reading the rest of
      // the tag -> every start tag answers -1.
      const String text = '<a x=">"><b/></c y="1"><d';
      final HtmlTagCursor tag = HtmlTagCursor(HtmlTokenProfile.html5);
      final List<int> ends = <int>[];
      for (
        int at = text.indexOf('<');
        at != -1;
        at = text.indexOf('<', at + 1)
      ) {
        if (tag.start(text, at)) {
          ends.add(tag.skipToEnd());
        }
      }
      expect(ends, <int>[9, 13, 23, -1]);
      expect(tag.moveNextAttribute(), isFalse);
      expect(tag.start('plain', 0), isFalse);
      expect(tag.moveNextAttribute(), isFalse);
    });

    test('attributeNameIs compares as the lowercased name compares', () {
      // Mutation: compare only ASCII without regard to case -> the Kelvin
      // sign, which lowercases to `k`, never matches.
      final HtmlTagCursor tag = HtmlTagCursor(HtmlTokenProfile.html5);
      expect(
        tag.start('<img SRC=1 Src2=2 \u212A=3 \u0130d=4 sr=5>', 0),
        isTrue,
      );
      expect(tag.nameIs('img'), isTrue);
      expect(tag.nameIs('im'), isFalse);
      final List<List<bool>> answers = <List<bool>>[];
      while (tag.moveNextAttribute()) {
        answers.add(<bool>[
          for (final String name in <String>['src', 'src2', 'sr', 'k', 'id'])
            tag.attributeNameIs(name),
        ]);
      }
      expect(answers, <List<bool>>[
        <bool>[true, false, false, false, false],
        <bool>[false, true, false, false, false],
        <bool>[false, false, false, true, false],
        <bool>[false, false, false, false, '\u0130d'.toLowerCase() == 'id'],
        <bool>[false, false, true, false, false],
      ]);
      expect(tag.end, 32);
    });
  });

  group('a paragraph <img> reads its tag as readHtmlTag does', () {
    // Mutation: keep the last of a repeated attribute in _tryParseImgTag ->
    // the image takes `b.png` and `second`.
    const List<String> tags = <String>[
      '<img SRC="a.png" src="b.png" ALT=\'first\' alt="second" TiTlE=t>',
      '<img alt="x>y" src=c.png width="12" height=34 align=left>',
      '<img src=a.png WIDTH=" 7 " Width=9 ALIGN=Middle align=right>',
      '<img src=a.png alt title="&amp; &copy">',
      '<img src="a.png"/>',
    ];
    const MarkdownEngine engine = MarkdownEngine();
    for (final MarkdownOptions options in <MarkdownOptions>[
      const MarkdownOptions(),
      const MarkdownOptions.github(),
    ]) {
      test('resolveHtml: ${options.resolveHtml}', () {
        final HtmlTokenProfile profile = htmlTokenProfileOf(options);
        for (final String tagText in tags) {
          final HtmlTagRead read = readHtmlTag(tagText, 0, profile)!;
          final ImageNode image =
              (engine.parse('Inline $tagText\n', options: options).blocks.single
                      as ParagraphNode)
                  .children
                  .whereType<ImageNode>()
                  .single;
          expect(image.destination, _attribute(read, 'src'), reason: tagText);
          expect(image.alt, _attribute(read, 'alt') ?? '', reason: tagText);
          expect(image.title, _attribute(read, 'title'), reason: tagText);
          final String? width = _attribute(read, 'width')?.trim();
          expect(
            image.widthText,
            options.resolveHtml && width != null && width.isNotEmpty
                ? width
                : null,
            reason: tagText,
          );
          expect(
            image.width,
            width == null ? null : int.tryParse(width),
            reason: tagText,
          );
          expect(
            image.align,
            options.resolveHtml ? _attribute(read, 'align') : null,
            reason: tagText,
          );
        }
      });
    }

    test('an <img> with no src is no image', () {
      for (final MarkdownOptions options in <MarkdownOptions>[
        const MarkdownOptions(),
        const MarkdownOptions.github(),
      ]) {
        final ParagraphNode paragraph =
            engine
                    .parse(
                      'Inline <img alt="a>b" SRCSET=x>\n',
                      options: options,
                    )
                    .blocks
                    .single
                as ParagraphNode;
        expect(paragraph.children.whereType<ImageNode>(), isEmpty);
      }
    });
  });

  group('opensEmptyElement', () {
    test('honours void elements and the profile slash rule', () {
      // Mutation: ignore profile in `opensEmptyElement` and treat `/>` as
      // empty under html5 (or non-empty under legacy).
      final HtmlTagRead uSlash = readHtmlTag(
        '<u/>',
        0,
        HtmlTokenProfile.html5,
      )!;
      expect(opensEmptyElement(uSlash, HtmlTokenProfile.legacy), isTrue);
      expect(opensEmptyElement(uSlash, HtmlTokenProfile.html5), isFalse);

      final HtmlTagRead unquotedTrailingSlash = readHtmlTag(
        '<u title=a/>',
        0,
        HtmlTokenProfile.legacy,
      )!;
      expect(
        opensEmptyElement(unquotedTrailingSlash, HtmlTokenProfile.legacy),
        isFalse,
      );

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
  });
}
