import 'dart:math';

import 'package:markdown_engine/src/security.dart'
    show
        applyGfmTagFilter,
        applyResolvedGfmTagFilter,
        gfmTagFilterNames,
        isGfmTagFilterBoundaryCodeUnit;
import 'package:test/test.dart';

/// One input with the output of each form: `opening` from
/// `applyGfmTagFilter`, `resolved` from `applyResolvedGfmTagFilter`.
typedef _Case = ({String why, String input, String opening, String resolved});

/// The rule as the GFM `tagfilter` extension states it, written as the
/// case-insensitive lookahead patterns it is usually given in. Kept here as
/// the reference the scan is compared with.
final String _alternation = gfmTagFilterNames.join('|');
final RegExp _openingReference = RegExp(
  '<(?=(?:$_alternation)(?:[\\x00-\\x20/>]|\$))',
  caseSensitive: false,
);
final RegExp _resolvedReference = RegExp(
  '<(?=/??(?:$_alternation)(?:[\\x00-\\x20/>]|\$))',
  caseSensitive: false,
);

String _hex(String s) =>
    s.codeUnits.map((int c) => c.toRadixString(16).padLeft(4, '0')).join(' ');

void main() {
  test('the filtered names are the nine of the GFM tagfilter extension, '
      'made of the ASCII letters a to z', () {
    expect(gfmTagFilterNames, <String>{
      'title',
      'textarea',
      'style',
      'xmp',
      'iframe',
      'noembed',
      'noframes',
      'script',
      'plaintext',
    });
    for (final String name in gfmTagFilterNames) {
      expect(
        name.codeUnits.every((int c) => c >= 0x61 && c <= 0x7A),
        isTrue,
        reason: name,
      );
    }
  });

  test('a name ends at a code unit up to U+0020, at / and at > only', () {
    for (int c = 0; c <= 0xFFFF; c++) {
      expect(
        isGfmTagFilterBoundaryCodeUnit(c),
        c <= 0x20 || c == 0x2F || c == 0x3E,
        reason: c.toRadixString(16),
      );
    }
  });

  final List<_Case> cases = <_Case>[
    (
      why: 'no <',
      input: 'plain text',
      opening: 'plain text',
      resolved: 'plain text',
    ),
    (why: 'empty', input: '', opening: '', resolved: ''),
    (
      why: 'a kept tag',
      input: '<b>x</b>',
      opening: '<b>x</b>',
      resolved: '<b>x</b>',
    ),
    (
      why: 'opening and closing script',
      input: '<script>x</script>',
      opening: '&lt;script>x</script>',
      resolved: '&lt;script>x&lt;/script>',
    ),
    (
      why: 'mixed case',
      input: '<ScRiPt>x</SCRIPT>',
      opening: '&lt;ScRiPt>x</SCRIPT>',
      resolved: '&lt;ScRiPt>x&lt;/SCRIPT>',
    ),
    (
      why: 'name at the end of the input',
      input: 'a <iframe',
      opening: 'a &lt;iframe',
      resolved: 'a &lt;iframe',
    ),
    (
      why: 'closing name at the end of the input',
      input: 'a </iframe',
      opening: 'a </iframe',
      resolved: 'a &lt;/iframe',
    ),
    (why: 'a bare < at the end', input: 'a <', opening: 'a <', resolved: 'a <'),
    (
      why: 'a bare </ at the end',
      input: 'a </',
      opening: 'a </',
      resolved: 'a </',
    ),
    (
      why: 'a self-closing slash is a boundary',
      input: '<style/>',
      opening: '&lt;style/>',
      resolved: '&lt;style/>',
    ),
    (
      why: 'only one slash is skipped',
      input: '<//script>',
      opening: '<//script>',
      resolved: '<//script>',
    ),
    (
      why: 'no space is skipped',
      input: '< script></ script>',
      opening: '< script></ script>',
      resolved: '< script></ script>',
    ),
    (
      why: 'a name that is a prefix of a longer tag',
      input: '<scripts><titles></styles><xmpp><iframes>',
      opening: '<scripts><titles></styles><xmpp><iframes>',
      resolved: '<scripts><titles></styles><xmpp><iframes>',
    ),
    (
      why: 'a name a filtered name begins with is not filtered',
      input: '<scrip><text><no><plain></tit>',
      opening: '<scrip><text><no><plain></tit>',
      resolved: '<scrip><text><no><plain></tit>',
    ),
    (
      why: 'textarea is not read as text plus area',
      input: '<textarea><TEXTAREA\t',
      opening: '&lt;textarea>&lt;TEXTAREA\t',
      resolved: '&lt;textarea>&lt;TEXTAREA\t',
    ),
    (
      why: 'noembed and noframes share a prefix',
      input: '<noembed></NOFRAMES ><noframe>',
      opening: '&lt;noembed></NOFRAMES ><noframe>',
      resolved: '&lt;noembed>&lt;/NOFRAMES ><noframe>',
    ),
    (
      why: 'an escaped < is not read again',
      input: '<<script>',
      opening: '<&lt;script>',
      resolved: '<&lt;script>',
    ),
    (
      why: 'every filtered name in a run',
      input:
          '<title><textarea><style><xmp><iframe><noembed><noframes>'
          '<script><plaintext>',
      opening:
          '&lt;title>&lt;textarea>&lt;style>&lt;xmp>&lt;iframe>'
          '&lt;noembed>&lt;noframes>&lt;script>&lt;plaintext>',
      resolved:
          '&lt;title>&lt;textarea>&lt;style>&lt;xmp>&lt;iframe>'
          '&lt;noembed>&lt;noframes>&lt;script>&lt;plaintext>',
    ),
    (
      why: 'dotless i does not fold to i',
      input: '<scr\u0131pt>',
      opening: '<scr\u0131pt>',
      resolved: '<scr\u0131pt>',
    ),
    (
      why: 'dotted capital I does not fold to i',
      input: '</T\u0130TLE>',
      opening: '</T\u0130TLE>',
      resolved: '</T\u0130TLE>',
    ),
    (
      why: 'long s does not fold to s',
      input: '<\u017Fcript></\u017Ftyle>',
      opening: '<\u017Fcript></\u017Ftyle>',
      resolved: '<\u017Fcript></\u017Ftyle>',
    ),
    (
      why: 'the Kelvin sign is not a letter of any name',
      input: '<\u212Amp><x\u212Ap>',
      opening: '<\u212Amp><x\u212Ap>',
      resolved: '<\u212Amp><x\u212Ap>',
    ),
    (
      why: 'an accented letter does not fold to its base',
      input: '<t\u00EDtle><t\u00E9xtarea>',
      opening: '<t\u00EDtle><t\u00E9xtarea>',
      resolved: '<t\u00EDtle><t\u00E9xtarea>',
    ),
    (
      why: 'a non-ASCII space is not a boundary',
      input: '<style\u00A0><style\u0085><style\u2028><style\u3000>',
      opening: '<style\u00A0><style\u0085><style\u2028><style\u3000>',
      resolved: '<style\u00A0><style\u0085><style\u2028><style\u3000>',
    ),
    (
      why: 'DEL and ! are not boundaries',
      input: '<script\u007F<script!',
      opening: '<script\u007F<script!',
      resolved: '<script\u007F<script!',
    ),
  ];

  for (final _Case c in cases) {
    test('the tag filter: ${c.why}', () {
      expect(applyGfmTagFilter(c.input), c.opening, reason: _hex(c.input));
      expect(
        applyResolvedGfmTagFilter(c.input),
        c.resolved,
        reason: _hex(c.input),
      );
      expect(c.input.replaceAll(_openingReference, '&lt;'), c.opening);
      expect(c.input.replaceAll(_resolvedReference, '&lt;'), c.resolved);
    });
  }

  test('every boundary code unit ends a filtered name, opening and closing, '
      'and no code unit next to them does', () {
    final List<int> boundaries = <int>[
      for (int c = 0; c <= 0x20; c++) c,
      0x2F,
      0x3E,
    ];
    for (final String name in gfmTagFilterNames) {
      for (final int b in boundaries) {
        final String end = String.fromCharCode(b);
        expect(
          applyGfmTagFilter('<$name$end'),
          '&lt;$name$end',
          reason: '$name ${b.toRadixString(16)}',
        );
        expect(
          applyResolvedGfmTagFilter('</${name.toUpperCase()}$end'),
          '&lt;/${name.toUpperCase()}$end',
          reason: '$name ${b.toRadixString(16)}',
        );
      }
      for (final int c in <int>[0x21, 0x2D, 0x30, 0x3D, 0x3F, 0x61, 0x7F]) {
        final String input = '<$name${String.fromCharCode(c)}';
        expect(applyGfmTagFilter(input), input, reason: '$name $c');
        expect(applyResolvedGfmTagFilter(input), input, reason: '$name $c');
      }
    }
  });

  test('text with nothing filtered comes back as the same string', () {
    for (final String input in <String>[
      'no tag',
      '<div><b>x</b></div>',
      '<scripts></titles>',
    ]) {
      expect(identical(applyResolvedGfmTagFilter(input), input), isTrue);
      expect(identical(applyGfmTagFilter(input), input), isTrue);
    }
    const String closing = '</script>';
    expect(identical(applyGfmTagFilter(closing), closing), isTrue);
  });

  test('the scan matches the case-insensitive pattern on seeded random '
      'fragments', () {
    // Pieces that sit next to a name: every filtered name in random case and
    // its prefixes, < and </, boundaries, letters that would extend a name,
    // controls, and the non-ASCII letters a Unicode case fold maps to ASCII.
    final List<String> names = gfmTagFilterNames.toList();
    const List<String> fixed = <String>[
      '<',
      '<',
      '<',
      '</',
      '<//',
      '/',
      '>',
      ' ',
      '\t',
      '\n',
      '\r',
      '\f',
      '\u000B',
      '\u0000',
      '\u001F',
      '\u007F',
      '\u0085',
      '\u00A0',
      '\u2028',
      's',
      'S',
      'x',
      '-',
      '=',
      '"',
      'a',
      '1',
      '!',
      '\u0131',
      '\u0130',
      '\u017F',
      '\u212A',
      '\u00E9',
      '\u00C9',
      '\u{1F600}',
    ];
    final Random rng = Random(0x7A6F11);
    String piece() {
      final int roll = rng.nextInt(10);
      if (roll < 2) {
        return rng.nextInt(3) == 0 ? '</' : '<';
      }
      if (roll < 6) {
        final String name = names[rng.nextInt(names.length)];
        final String cut = rng.nextInt(5) == 0
            ? name.substring(0, 1 + rng.nextInt(name.length))
            : name;
        return String.fromCharCodes(
          cut.codeUnits.map((int c) => rng.nextBool() ? c : c - 0x20),
        );
      }
      return fixed[rng.nextInt(fixed.length)];
    }

    int filtered = 0;
    for (int i = 0; i < 20000; i++) {
      final StringBuffer b = StringBuffer();
      final int pieces = 1 + rng.nextInt(12);
      for (int p = 0; p < pieces; p++) {
        b.write(piece());
      }
      final String input = b.toString();
      final String opening = input.replaceAll(_openingReference, '&lt;');
      final String resolved = input.replaceAll(_resolvedReference, '&lt;');
      if (resolved != input) {
        filtered++;
      }
      expect(applyGfmTagFilter(input), opening, reason: _hex(input));
      expect(applyResolvedGfmTagFilter(input), resolved, reason: _hex(input));
    }
    // The fragments reach the filtered branch often enough to test it.
    expect(filtered, greaterThan(1500));
  });
}
