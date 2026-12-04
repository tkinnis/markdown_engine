import 'package:markdown_engine/markdown_engine.dart';
import 'package:markdown_engine/src/document.dart';
import 'package:markdown_engine/src/incremental.dart' show fellBackToFullParse;
import 'package:markdown_engine/src/streaming.dart'
    show debugDisableStreamSettleDeferral;
import 'package:test/test.dart';

import 'support/streamed_table_oracle.dart';

/// The boundary table a finished stream carries must equal a full parse's
/// record for record, or be absent; and every first edit must give the
/// document `MarkdownEngine.parse` gives.
///
/// Returns whether a table is attached.
bool _expectExact(
  MarkdownEngine engine,
  MarkdownDocument streamed,
  String text, {
  bool skipWhenStreamDiverges = false,
  List<String> inserts = const <String>[
    'x',
    '\n',
    '\n\n',
    '- ',
    ': ',
    '    ',
    '  ',
    '</details>\n',
  ],
}) {
  final MarkdownDocument full = engine.parse(text);
  if (skipWhenStreamDiverges && streamed.toHtml() != full.toHtml()) {
    return false;
  }
  expect(streamed.toHtml(), full.toHtml(), reason: 'streamed HTML');
  final bool attached = cachedResumableBoundaries(streamed) != null;
  if (attached) {
    expect(
      recordDiff(
        boundaryRecords(cachedResumableBoundaries(streamed)),
        boundaryRecords(cachedResumableBoundaries(full)),
      ),
      isEmpty,
      reason: 'boundary table',
    );
    expect(documentTotalBlockCount(streamed), documentTotalBlockCount(full));
    expect(documentInlineTokenCount(streamed), documentInlineTokenCount(full));
  }
  final IncrementalMarkdownParser inc = IncrementalMarkdownParser(
    engine: engine,
  );
  final List<String> failures = <String>[];
  void edit(int off, int oldEnd, String ins) {
    final String edited = text.substring(0, off) + ins + text.substring(oldEnd);
    final IncrementalParseResult r = inc.parseIncremental(
      edited,
      previousDocument: streamed,
      editStartOffset: off,
      editOldEndOffset: oldEnd,
      editNewEndOffset: off + ins.length,
    );
    if (!sameDocument(r.document, engine.parse(edited))) {
      failures.add('$off..$oldEnd "${escapeForReport(ins)}"');
    }
  }

  for (int off = 0; off <= text.length; off++) {
    for (final String ins in inserts) {
      edit(off, off, ins);
    }
    if (off < text.length) {
      edit(off, off + 1, '');
    }
  }
  expect(
    failures,
    isEmpty,
    reason: 'first edits of "${escapeForReport(text)}"',
  );
  return attached;
}

MarkdownDocument _stream(
  MarkdownEngine e,
  List<String> chunks, {
  String? replacement,
}) {
  final StreamingMarkdownController c = StreamingMarkdownController(engine: e);
  for (final String x in chunks) {
    c.append(x);
  }
  if (replacement != null) {
    c.replaceText(replacement);
  }
  return c.finish();
}

List<String> _perChar(String s) => <String>[
  for (int i = 0; i < s.length; i++) s[i],
];

List<String> _perLine(String s) => s.split(RegExp(r'(?<=\n)'));

const MarkdownEngine _default = MarkdownEngine();
const MarkdownEngine _extended = MarkdownEngine(
  defaultOptions: MarkdownOptions.extended(),
);
const MarkdownEngine _gfm = MarkdownEngine(
  defaultOptions: MarkdownOptions.gfm(),
);

/// The two documents below with [fence] as their first line.
List<(MarkdownEngine, String, List<int>)> _openerCases(String fence) =>
    <(MarkdownEngine, String, List<int>)>[
      (_default, '$fence\n\npara\n\nmore\n\n# h\n\nend\n', <int>[6, 12]),
      (
        _extended,
        '$fence\n\n\n\na  \nhard break\n\n    indented code\n    more\n'
            '\t\n\nline one\nline two lazy\n\n\t\n```dart\ncode\n```\n\n'
            '1) one\n2) two\n\n\n| x |\n|---|\n| y |\nafter table text'
            '\n\n\n\n1) one\n2) two\n\n# Title\n\n\n- a\n\n- b\n  ',
        <int>[55, 82],
      ),
    ];

/// `replaceText` cases on CR and CRLF text: each streams `src` cut at
/// `cuts`, optionally calls `finish()`, replaces the text with
/// `replacement`, and finishes; its first edits must equal a full parse,
/// and the finished document carries no table when blocks settle, or the
/// full parse's table when nothing settles (`carriesTable: true`).
typedef _ReplaceTextCase = ({
  String preset,
  bool finishFirst,
  bool carriesTable,
  String src,
  List<int> cuts,
  String replacement,
});

const List<_ReplaceTextCase> _replaceTextCases = <_ReplaceTextCase>[
  (
    preset: 'commonmark',
    finishFirst: false,
    carriesTable: false,
    src:
        '```dart\r\ncode\r\n```\r\n\r\nline one\r\nline two lazy\r\n\r\n  \r\n\r\n    indented code\r\n    more\r\n\r\n   - three-space list\r\n\r\n<p align="center">\r\n\r\naligned\r\n\r\n</p>\r\n \t\r\n***\r\n#\r\n\r\nPara after\r\n    indented lazy\r\n\t\r\n\r\n```\r\nunclosed fence\r\n\r\n    \r\n- [ ] task\r\n- [x] done\r\n',
    cuts: <int>[
      7,
      8,
      13,
      14,
      18,
      19,
      20,
      21,
      22,
      30,
      31,
      45,
      46,
      47,
      48,
      49,
      51,
      52,
      53,
      54,
      55,
      72,
      73,
      74,
      82,
      83,
      84,
      85,
      86,
      107,
      108,
      109,
      110,
      129,
      130,
      131,
      132,
      140,
      141,
      142,
      143,
      144,
      148,
      149,
      150,
      152,
      153,
      154,
      157,
      158,
      160,
      161,
      162,
      163,
      164,
      174,
      175,
      176,
      193,
      194,
      195,
      196,
      197,
      198,
      199,
      203,
      204,
      219,
      220,
      221,
      222,
      227,
      228,
      239,
      240,
      241,
      251,
      252,
    ],
    replacement:
        '```dart\r\ncode\r\n```\r\n\r\n#\u{feff}___  \n\n___\n> # quoted heading  \n\nline one\nline two lazy\n- item one\n- item two\n\n\n* a\n\n* b\n',
  ),
  (
    preset: 'commonmark',
    finishFirst: false,
    carriesTable: false,
    src:
        '# a-1\r\n\r\nText with \$m\$ ==hi== ~sub~ ^sup^ :smile: <kbd>K</kbd>\r\n\r\n  \r\n\r\n###### deep\r\n\r\n# Title\r\n\r\n- # heading in list  \r\n\r\n  two-space para\r\n\r\n    \r\nText with \$m\$ ==hi== ~sub~ ^sup^ :smile: <kbd>K</kbd>\r\n\r\n___\r\n\r\n</div>\r\n<pre>\r\n\r\nraw\r\n</pre>\r\n\tTab code\r\n \t\r\n# a\r\n\r\npara with [link](http://example.com) and <http://auto.link>',
    cuts: <int>[
      1,
      2,
      3,
      4,
      5,
      6,
      7,
      8,
      9,
      10,
      11,
      12,
      13,
      14,
      15,
      16,
      17,
      18,
      19,
      20,
      21,
      22,
      23,
      24,
      25,
      26,
      27,
      28,
      29,
      30,
      31,
      32,
      33,
      34,
      35,
      36,
      37,
      38,
      39,
      40,
      41,
      42,
      43,
      44,
      45,
      46,
      47,
      48,
      49,
      50,
      51,
      52,
      53,
      54,
      55,
      56,
      57,
      58,
      59,
      60,
      61,
      62,
      63,
      64,
      65,
      66,
      67,
      68,
      69,
      70,
      71,
      72,
      73,
      74,
      75,
      76,
      77,
      78,
      79,
      80,
      81,
      82,
      83,
      84,
      85,
      86,
      87,
      88,
      89,
      90,
      91,
      92,
      93,
      94,
      95,
      96,
      97,
      98,
      99,
      100,
      101,
      102,
      103,
      104,
      105,
      106,
      107,
      108,
      109,
      110,
      111,
      112,
      113,
      114,
      115,
      116,
      117,
      118,
      119,
      120,
      121,
      122,
      123,
      124,
      125,
      126,
      127,
      128,
      129,
      130,
      131,
      132,
      133,
      134,
      135,
      136,
      137,
      138,
      139,
      140,
      141,
      142,
      143,
      144,
      145,
      146,
      147,
      148,
      149,
      150,
      151,
      152,
      153,
      154,
      155,
      156,
      157,
      158,
      159,
      160,
      161,
      162,
      163,
      164,
      165,
      166,
      167,
      168,
      169,
      170,
      171,
      172,
      173,
      174,
      175,
      176,
      177,
      178,
      179,
      180,
      181,
      182,
      183,
      184,
      185,
      186,
      187,
      188,
      189,
      190,
      191,
      192,
      193,
      194,
      195,
      196,
      197,
      198,
      199,
      200,
      201,
      202,
      203,
      204,
      205,
      206,
      207,
      208,
      209,
      210,
      211,
      212,
      213,
      214,
      215,
      216,
      217,
      218,
      219,
      220,
      221,
      222,
      223,
      224,
      225,
      226,
      227,
      228,
      229,
      230,
      231,
      232,
      233,
      234,
      235,
      236,
      237,
      238,
      239,
      240,
      241,
      242,
      243,
      244,
      245,
      246,
      247,
      248,
      249,
      250,
      251,
      252,
      253,
      254,
      255,
      256,
      257,
      258,
      259,
      260,
      261,
      262,
      263,
      264,
      265,
      266,
      267,
      268,
      269,
      270,
      271,
      272,
      273,
      274,
      275,
      276,
      277,
      278,
      279,
      280,
      281,
      282,
      283,
      284,
      285,
      286,
      287,
      288,
      289,
      290,
      291,
      292,
      293,
      294,
      295,
      296,
      297,
      298,
      299,
      300,
      301,
      302,
      303,
      304,
      305,
      306,
      307,
      308,
      309,
      310,
      311,
      312,
      313,
      314,
      315,
      316,
      317,
      318,
      319,
      320,
      321,
      322,
      323,
    ],
    replacement:
        '# a-1\r\n\r\nText with \$m\$ ==hi== ~sub~ ^sup^ :smile: <kbd>K</kbd>\r\n\r\n  \r\n\r\n###### deep\r\n\r\n# Title\r\n\r\n- # heading in list  \r\n\r\n  two-space para\r\n\r\n    \r\nText with \$m\$ ==hi== ~sub~ ^sup^ :smile: <kbd>K</kbd>\r\n\r\n- \$\$\nx^2\n\$\$\n\n<!-- comment\n\nstill comment -->\n\n<script>alert(1)</script>  \n\n> quote line\n> second\n\n\n\n## \u{dc}n\u{ef}c\u{f8}d\u{e9} \u{65e5}\u{672c}\u{8a9e} \u{1f680}\n',
  ),
  (
    preset: 'default',
    finishFirst: false,
    carriesTable: false,
    src:
        '---\rtitle: x\r  two-space para\r  \rTerm\r: definition\r \t\r<div>\r\r- item\r\r  continued para  ',
    cuts: <int>[11, 23, 29, 35, 37, 60, 61],
    replacement:
        '---\rtitle: x\r  two-space para\r  \rTerm\r: definition\r \t\r<div>\n---\ntitle: x\n> quote line\n> second\n\n\n\nTerm\n: definition  \n\n- [ ] task\n- [x] done\n\n   - three-space list\n',
  ),
  (
    preset: 'default',
    finishFirst: true,
    // Skipping the leading U+FEFF makes `<pre>` a single unclosed HTML block
    // across `replacement`, so nothing settles and `finish()` runs a full parse
    // carrying the exact boundary table.
    carriesTable: true,
    src:
        '\u{feff}<pre>\r\n\r\nraw\r\n</pre>\r\n\r\n\r\n\r\n## Title\r\n\r\n- # heading in list\r\n<div>',
    cuts: <int>[1, 44],
    replacement:
        '\u{feff}<pre>\r\n\r\n  \n   \n\$\$\nx^2\n\$\$\n\n  \n\npara with [link](http://example.com) and <http://auto.link>\n\n## \u{dc}n\u{ef}c\u{f8}d\u{e9} \u{65e5}\u{672c}\u{8a9e} \u{1f680}\n\n  \n\n***\n</div>\n  \n> quote line\n> second',
  ),
  (
    preset: 'default',
    finishFirst: true,
    // The same texts with `x` in place of the leading mark: line 1 is a
    // paragraph, blocks settle, and the finished document carries no table.
    carriesTable: false,
    src:
        'x<pre>\r\n\r\nraw\r\n</pre>\r\n\r\n\r\n\r\n## Title\r\n\r\n- # heading in list\r\n<div>',
    cuts: <int>[1, 44],
    replacement:
        'x<pre>\r\n\r\n  \n   \n\$\$\nx^2\n\$\$\n\n  \n\npara with [link](http://example.com) and <http://auto.link>\n\n## \u{dc}n\u{ef}c\u{f8}d\u{e9} \u{65e5}\u{672c}\u{8a9e} \u{1f680}\n\n  \n\n***\n</div>\n  \n> quote line\n> second',
  ),
  (
    preset: 'extended',
    finishFirst: false,
    carriesTable: false,
    src:
        '\n\n> [!NOTE]\n> alert body\n\n- item one\n- item two\n\n<figure>\n\nfig\n\n</figure>\n\n   - three-space list\n\n\n\n</div>\n\n\n',
    cuts: <int>[22, 31, 35, 71, 79, 84, 108],
    replacement:
        '\n\n> [!NOTE]\n> alert body\n\n- item one\n- item two\n\n\nfoo###### deep\r\n \t\r\nText with \$m\$ ==hi== ~sub~ ^sup^ :smile: <kbd>K</kbd>\r\n\r\n## \u{dc}n\u{ef}c\u{f8}d\u{e9} \u{65e5}\u{672c}\u{8a9e} \u{1f680}\r\n\r\n\r\n- item one\r\n- item two\r\n\r\n\tTab code\r\n \t\r\n- item one\r\n- item two\r\n\r\n  \r\n\r\nTerm\r\n: definition\r\n  \r\n---\r\n\r\n  two-space para\r\n~~~\r\ntilde\r\n~~~\r\n  \n\n<!-- comment\n\nstill comment -->\n',
  ),
  (
    preset: 'gfm',
    finishFirst: true,
    carriesTable: false,
    src:
        '<figure>\n\nfig\n\n</figure>\n\n***\n\n<pre>\n\nraw\n</pre>\n\n    \n###### deep\n\n# Title {#custom-id}\n  \n#\n\t\n\n- [ ] task\n- [x] done\n---  \n\n#     \n\n## Title\n\n\n',
    cuts: <int>[
      3,
      4,
      12,
      16,
      39,
      43,
      49,
      60,
      73,
      88,
      93,
      94,
      128,
      133,
      135,
      138,
      141,
      143,
    ],
    replacement:
        '<figure>\nx<p align="center">\r\n\r\naligned\r\n\r\n</p>\r\n\r\n    \r\n\tTab code\r\n\r\n\r\n## Title\r\n\r\n  \r\n\r\n<div>\r\nhtml block\r\n</div>  \r\n\r\nline one\r\nline two lazy\r\n\r\n    \r\nTerm\r\n: definition\r\n\r\n\r\n   - three-space list\r\n\r\n\r\n\r\n# a\r\n\r\n    \r\n# a-1\r\n\$\$\r\nx^2\r\n\$\$\r\n\r\n    \r\n- item\r\n\r\n  continued para\r\n \t\r\n# a-1\r\n\r\n\r\n',
  ),
  (
    preset: 'tinybudget',
    finishFirst: false,
    carriesTable: false,
    src:
        'Term\r\n: definition\r\n\r\n  \r\n\r\n<!-- comment\r\n\r\nstill comment -->\r\n<figure>\r\n\r\nfig\r\n\r\n</figure>\r\n\t\r\n\r\n<figure>\r\n\r\nfig\r\n\r\n</figure>\r\nPara after\r\n    indented lazy\r\n',
    cuts: <int>[3, 5, 24, 88, 96, 104, 114],
    replacement:
        'Term\r\n: definition\r\n    ---\ntitle: x\n---\n\n\tTab code\n  \n<!-- comment\n\nstill comment -->\n\t\n\n    indented code\n    more\n\t\n\nline one\nline two lazy\n\n\n',
  ),
  (
    preset: 'tinybudget',
    finishFirst: true,
    carriesTable: false,
    src:
        '# a\n\n    \n# a\n  \n# a-1\n\nTerm\n: definition\n\n# a-1\n \t\n## Heading {#custom-id}\n\n\n# Title\n \t\n<figure>\n\nfig\n\n</figure>\n',
    cuts: <int>[
      2,
      5,
      6,
      17,
      24,
      26,
      29,
      41,
      42,
      60,
      65,
      68,
      77,
      79,
      89,
      90,
      95,
      101,
      108,
    ],
    replacement:
        '# a\n\n\n\u{feff}###### deep\r\n\r\n# Title\r\n\r\n___  \r\n\r\n\$\$\r\nx^2\r\n\$\$\r\n\r\n    \r\n  two-space para\r\n\r\nline one\r\nline two lazy\r\n###### deep\r\n\r\n\r\n\r\n## \u{dc}n\u{ef}c\u{f8}d\u{e9} \u{65e5}\u{672c}\u{8a9e} \u{1f680}\r\n  ',
  ),
  (
    preset: 'tinybudget',
    finishFirst: false,
    carriesTable: false,
    src:
        '+++\na = 1\n+++\n# a\n  \n~~~\ntilde\n~~~\n\n# a\n~~~\ntilde\n~~~\n\n\n1. one\n2. two\n\n***\n  \nline one\nline two lazy\n  ',
    cuts: <int>[1, 4, 16, 20, 30, 33, 35, 47, 52, 54, 83, 86, 93, 94, 97, 101],
    replacement:
        '+++\n\n\nfoo   \r\n#\r\n\r\n\tTab code\r\n  \r\n```dart\r\ncode\r\n```\r\n```\r\nunclosed fence\r\n\r\n<script>alert(1)</script>\r\n\r\n  \r\n\r\n</div>\r\n\r\nplain paragraph with *em* and **strong** and `code`\r\n\n\n#\n',
  ),
];

void main() {
  group(
    'tables match a full parse where a settled block leaves state open',
    () {
      test('a definition list the main loop closes, cut after each block', () {
        const String t = '# h\n\npara\n\nTerm\n: def\n\nafter\n\nmore\n';
        for (final MarkdownEngine e in <MarkdownEngine>[_default, _extended]) {
          expect(
            _expectExact(
              e,
              _stream(e, <String>[
                '# h\n\n',
                'para\n\n',
                'Term\n: def\n\n',
                'after\n\n',
                'more\n',
              ]),
              t,
            ),
            isTrue,
          );
        }
      });

      test('a definition list followed by a run of blank lines', () {
        const String t = 'a\n\nb\n\nTerm\n: def\n\n\n\nafter\n\n\nmore\n';
        expect(
          _expectExact(
            _default,
            _stream(_default, <String>[
              'a\n\nb\n\n',
              'Term\n: def\n\n\n\nafter\n\n\nmore\n',
            ]),
            t,
          ),
          isTrue,
        );
      });

      test('blocks open at the end of input: fence, <pre>, math, details', () {
        for (final (MarkdownEngine e, String rest)
            in <(MarkdownEngine, String)>[
              (_gfm, '```\ncode\n\nmore\n\n'),
              (_gfm, '<pre>\ncode\n\nmore\n\n'),
              (_default, '\$\$\nx\n\ny\n\n'),
              (_default, '<details>\n\nbody one\n\nbody two\n\n'),
            ]) {
          final String t = 'a\n\nb\n\n$rest';
          expect(
            _expectExact(e, _stream(e, <String>['a\n\nb\n\n', rest]), t),
            isTrue,
            reason: escapeForReport(t),
          );
        }
      });

      test('a whitespace-only line in the gap a settle stops at', () {
        const String t = 'para\n\n  \nnext\n\nmore\n';
        expect(
          _expectExact(
            _gfm,
            _stream(_gfm, <String>['para\n\n  \nnext\n\n', 'more\n']),
            t,
          ),
          isTrue,
        );
      });

      test('CRLF split between CR and LF, and a leading BOM', () {
        const String crlf =
            '# A\r\n\r\npara\r\n\r\nnext\r\n\r\n# A\r\n\r\nz\r\n';
        final List<String> cut = <String>[];
        int p = 0;
        for (int i = 0; i < crlf.length; i++) {
          if (crlf.codeUnitAt(i) == 0x0D) {
            cut.add(crlf.substring(p, i + 1));
            p = i + 1;
          }
        }
        cut.add(crlf.substring(p));
        expect(_expectExact(_gfm, _stream(_gfm, cut), crlf), isTrue);
        const String bom = '﻿# A\n\npara\n\nnext\n\n# A\n';
        expect(_expectExact(_gfm, _stream(_gfm, _perLine(bom)), bom), isTrue);
      });
    },
  );

  group('documents that settle carry no table where it cannot be exact', () {
    test('a closed details container merges top-level blocks', () {
      const String t =
          'a\n\nb\n\n<details>\n<summary>s</summary>\n\nbody one\n\n'
          'body two\n\n</details>\n\nafter\n\nz\n';
      expect(
        _expectExact(
          _default,
          _stream(_default, <String>['a\n\nb\n\n', t.substring(6)]),
          t,
        ),
        isFalse,
      );
    });

    test('a definition-list post-pass opens blocks after the last close', () {
      const String t = 'a\n\nb\n\nT\n: d1\n: d2\n\nafter\n\nmore\n\nend\n';
      for (final List<String> chunks in <List<String>>[
        <String>['a\n\nb\n\n', t.substring(6)],
        _perLine(t),
        _perChar(t),
      ]) {
        _expectExact(_default, _stream(_default, chunks), t);
      }
    });

    test('the document starts with a frontmatter opener that never closes', () {
      for (final (MarkdownEngine e, String t, List<int> cuts) in _openerCases(
        '+++',
      )) {
        for (final List<String> chunks in <List<String>>[
          chunkAt(t, cuts),
          _perLine(t),
        ]) {
          final MarkdownDocument streamed = _stream(e, chunks);
          expect(
            isStreamAssembled(streamed),
            isTrue,
            reason: escapeForReport(t),
          );
          expect(
            _expectExact(e, streamed, t),
            isFalse,
            reason: escapeForReport(t),
          );
        }
      }
    });

    test('the totals reach a budget limit though no tail parse did', () {
      final MarkdownEngine e = MarkdownEngine(
        defaultOptions: streamOraclePresets['tinybudget']!,
      );
      const String t =
          '# h #\n\n  \n\n# Title  \n\n> quote\nlazy continuation\n\n\n\n'
          '<!-- comment\n\nstill comment -->\n\n\t\n## Ünïcødé 日本語 🚀\n\t\n\n'
          '- [ ] task\n- [x] done  \n\n<pre>\n\nraw\n</pre>\n\n';
      expect(
        _expectExact(e, _stream(e, chunkAt(t, <int>[9, 135])), t),
        isFalse,
      );
    });

    test('replaceText drops the table until the parsing state is cleared', () {
      for (final String rest in <String>[
        '\nfoo\n\nbar\n',
        '  \nfoo\n\nbar\n',
        '\n\n\nfoo\n\nbar\n',
      ]) {
        final String t = 'para\n\n$rest';
        expect(
          _expectExact(
            _gfm,
            _stream(_gfm, <String>['para\n\nnext'], replacement: t),
            t,
          ),
          isFalse,
        );
      }
      const String ws = 'para\n\n  \n\n\nfoo\n\nbar\n';
      expect(
        _expectExact(
          _gfm,
          _stream(_gfm, <String>['para\n\n  \nnext'], replacement: ws),
          ws,
        ),
        isFalse,
      );
      final StreamingMarkdownController c = StreamingMarkdownController(
        engine: _gfm,
      );
      c.append('para\n\nnext');
      c.replaceText('a\n\nb\n\nc\n');
      c.reset();
      for (final String x in <String>['a\n\n', 'b\n\n', 'c\n\n', 'd\n']) {
        c.append(x);
      }
      expect(_expectExact(_gfm, c.finish(), 'a\n\nb\n\nc\n\nd\n'), isTrue);
    });

    test('replaced CRLF texts edit as a full parse does', () {
      for (final c in _replaceTextCases) {
        final MarkdownEngine e = MarkdownEngine(
          defaultOptions: streamOraclePresets[c.preset]!,
        );
        final StreamingMarkdownController ctl = StreamingMarkdownController(
          engine: e,
        );
        for (final String ch in chunkAt(c.src, c.cuts)) {
          ctl.append(ch);
        }
        if (c.finishFirst) {
          ctl.finish();
        }
        ctl.replaceText(c.replacement);
        final MarkdownDocument s = ctl.finish();
        expect(
          _expectExact(
            e,
            s,
            c.replacement,
            inserts: const <String>['x', '\n', '\r\n'],
          ),
          c.carriesTable,
        );
        if (c.carriesTable) {
          expect(isStreamAssembled(s), isFalse);
          expect(s.blocks.single, isA<HtmlBlockNode>());
        }
      }
    });

    test('a replaced CRLF text caches no raw source as normalized', () {
      const String t = '# A\r\n\r\npara\r\n\r\nnext\r\n\r\n# B\r\n\r\nz\r\n';
      final StreamingMarkdownController c = StreamingMarkdownController(
        engine: _gfm,
      );
      c.replaceText(t);
      final MarkdownDocument s = c.finish();
      final String? cached = cachedNormalizedSource(s);
      expect(cached == null || !cached.contains('\r'), isTrue);
      _expectExact(_gfm, s, t);
    });
  });

  group('the open-state fallback backs up the settle deferral', () {
    tearDown(() => debugDisableStreamSettleDeferral = false);

    test('with the deferral off, open definition lists and containers at a '
        'settle drop the table instead of attaching a wrong one', () {
      debugDisableStreamSettleDeferral = true;
      for (final (MarkdownEngine e, String t) in <(MarkdownEngine, String)>[
        (_default, '# h\n\npara\n\nTerm\n: def\n\nafter\n\nmore\n'),
        (_extended, 'a\n\nTerm\n: def\n\n: def two\n\nafter\n\nmore\n\nend\n'),
        (
          _default,
          'a\n\n<details>\n\nbody one\n\nbody two\n\n</details>\n\nz\n',
        ),
        (_default, 'a\n\n<div align="center">\n\nx\n\n</div>\n\nafter\n\nz\n'),
      ]) {
        for (final List<String> chunks in <List<String>>[
          _perLine(t),
          _perChar(t),
        ]) {
          _expectExact(e, _stream(e, chunks), t, skipWhenStreamDiverges: true);
        }
      }
    });
  });

  group('a list stays in the tail while the next line can still join it', () {
    // Each text has a list, a blank line, then a line that reads as a
    // paragraph or a thematic break until more of it arrives, and then
    // becomes an item of that list. Every split into two chunks, and
    // per-character streaming, must give `MarkdownEngine.parse`'s document
    // after every append and at `finish()`, and first edits on the finished
    // stream must give a full parse's document.
    const List<String> texts = <String>[
      '1. one\n\n2. two\n\npara\n\nend\n',
      '1) one\n\n2) two\n\npara\n',
      '1. one\n\n123456789. nine\n\npara\n',
      '1. a\n\n  2. b\n\n   3. c\n',
      '1. a\n\n  2. b\n\n    3. c\n',
      '- a\n\n- - - x\n\npara\n',
      '* a\n\n*\t* * y\n\npara\n',
      ' - a\n\n   - - - z\n\npara\n',
    ];
    for (final String t in texts) {
      test(escapeForReport(t), () {
        for (final MarkdownEngine e in <MarkdownEngine>[_default, _gfm]) {
          final List<List<String>> chunkings = <List<String>>[
            for (int cut = 1; cut < t.length; cut++)
              <String>[t.substring(0, cut), t.substring(cut)],
            _perChar(t),
          ];
          for (final List<String> chunks in chunkings) {
            final StreamingMarkdownController c = StreamingMarkdownController(
              engine: e,
            );
            final StringBuffer sent = StringBuffer();
            for (final String x in chunks) {
              sent.write(x);
              expect(
                c.append(x).toHtml(),
                e.parse(sent.toString()).toHtml(),
                reason: 'after appending "${escapeForReport('$sent')}"',
              );
            }
            _expectExact(
              e,
              c.finish(),
              t,
              inserts: const <String>['x', '\n', '- ', '1. '],
            );
          }
        }
      });
    }
  });

  group('replaceText re-checks a retained list', () {
    // The first chunk settles a list because the block after it could not
    // extend it; the replacement keeps that settled text and replaces the
    // block after it with one that does. The re-parsed list and every block
    // after it must keep a full parse's offsets and lines.
    for (final (String streamed, String replacement) in <(String, String)>[
      ('- a\n\n<!-- c -->\n\nz\n', '- a\n\n- b\n'),
      ('1. a\n\n<!-- c -->\n\nz\n', '1. a\n\n2. b\n'),
      ('- a\n\n<!-- c -->\n\nz\n', '- a\n\n  continued\n'),
      ('# h\n\n- # h\n\n<!-- c -->\n\nz\n', '# h\n\n- # h\n\n- # h\n'),
    ]) {
      test('${escapeForReport(streamed)} replaced by '
          '${escapeForReport(replacement)}', () {
        for (final MarkdownEngine e in <MarkdownEngine>[_default, _gfm]) {
          final StreamingMarkdownController c = StreamingMarkdownController(
            engine: e,
          );
          c.append(streamed);
          expect(c.settledBlockCount, greaterThan(0));
          final MarkdownDocument replaced = c.replaceText(replacement);
          expect(sameContent(replaced, e.parse(replacement)), isTrue);
          expect(
            blockSpans(replaced),
            blockSpans(e.parse(replacement)),
            reason: 'top-level offsets and lines after replaceText',
          );
          c.append('\nafter\n');
          final String t = '$replacement\nafter\n';
          final MarkdownDocument s = c.finish();
          expect(s.toHtml(), e.parse(t).toHtml());
          expect(
            blockSpans(s),
            blockSpans(e.parse(t)),
            reason: 'top-level offsets and lines at finish()',
          );
          expect(
            s.outline.map((MarkdownOutlineItem o) => o.slug).toList(),
            e.parse(t).outline.map((MarkdownOutlineItem o) => o.slug).toList(),
          );
          expect(_expectExact(e, s, t), isFalse);
        }
      });
    }
  });

  group('documents that stream cleanly carry the table', () {
    test('a document that starts with a rule and a blank line has no '
        "frontmatter and carries the full parse's table", () {
      for (final (MarkdownEngine e, String t, List<int> cuts) in _openerCases(
        '---',
      )) {
        for (final List<String> chunks in <List<String>>[
          chunkAt(t, cuts),
          _perLine(t),
        ]) {
          final MarkdownDocument streamed = _stream(e, chunks);
          expect(streamed.frontmatter, isNull, reason: escapeForReport(t));
          expect(
            _expectExact(e, streamed, t),
            isTrue,
            reason: escapeForReport(t),
          );
        }
      }
    });

    test('a long document streamed in 50 chunks resumes its first edit', () {
      final StringBuffer sb = StringBuffer();
      for (int i = 1; i <= 40; i++) {
        sb
          ..write('## $i. Section $i\n\n')
          ..write('Paragraph $i with *emphasis* and `code`.\n\n')
          ..write('> [!NOTE]\n> Note $i.\n\n')
          ..write('| a | b |\n| :--- | ---: |\n| $i | ${i * 2} |\n\n')
          ..write('- [x] one $i\n- [ ] two $i\n\n')
          ..write('```dart\nint f$i() => $i;\n```\n\n');
      }
      final String t = sb.toString();
      final List<String> chunks = <String>[
        for (int i = 0; i < 50; i++)
          t.substring(t.length * i ~/ 50, t.length * (i + 1) ~/ 50),
      ];
      final MarkdownDocument s = _stream(_default, chunks);
      expect(isStreamAssembled(s), isTrue);
      expect(cachedResumableBoundaries(s), isNotNull);
      expect(cachedIdGeneration(s), 0);
      final int at = t.indexOf('Paragraph 2 ') + 'Paragraph 2'.length;
      final String edited = '${t.substring(0, at)}x${t.substring(at)}';
      final IncrementalParseResult r =
          IncrementalMarkdownParser(engine: _default).parseIncremental(
            edited,
            previousDocument: s,
            editStartOffset: at,
            editOldEndOffset: at,
            editNewEndOffset: at + 1,
          );
      expect(fellBackToFullParse(r), isFalse);
      expect(sameDocument(r.document, _default.parse(edited)), isTrue);
    });

    test('outlines read during a stream keep their slugs across reset() and '
        'replaceText()', () {
      void streamAndRead(StreamingMarkdownController c, String t) {
        final StringBuffer sent = StringBuffer(c.buffer);
        for (final String line in _perLine(t)) {
          sent.write(line);
          final MarkdownDocument d = c.append(line);
          expect(
            d.outline.map((MarkdownOutlineItem o) => o.slug).toList(),
            _default
                .parse(sent.toString())
                .outline
                .map((MarkdownOutlineItem o) => o.slug)
                .toList(),
            reason: 'after "${escapeForReport('$sent')}"',
          );
        }
      }

      const String first = '# Alpha\n\n# Beta\n\n# Gamma\n\n';
      const String second = '# Zeta\n\n# Zeta\n\n# Eta\n';
      final StreamingMarkdownController c = StreamingMarkdownController(
        engine: _default,
      );
      streamAndRead(c, first);
      c.reset();
      streamAndRead(c, second);
      expect(
        c.finish().outline.map((MarkdownOutlineItem o) => o.slug),
        <String>['zeta', 'zeta-1', 'eta'],
      );

      final StreamingMarkdownController r = StreamingMarkdownController(
        engine: _default,
      );
      streamAndRead(r, first);
      r.replaceText('# Zeta\n\n');
      streamAndRead(r, '# Zeta\n\n# Eta\n');
      expect(
        r.finish().outline.map((MarkdownOutlineItem o) => o.slug),
        <String>['zeta', 'zeta-1', 'eta'],
      );
    });

    test('streamed headings keep the slugs a full parse gives them', () {
      const String t =
          '# a\n\n# a\n\n# a-1\n\n# a\n\n## \n\n# 日本\n\n# 日本\n\n'
          '- # in list\n\n> # in quote\n\n# Title {#custom-id}\n\n# a\n';
      for (final List<String> chunks in <List<String>>[
        _perLine(t),
        _perChar(t),
      ]) {
        final MarkdownDocument s = _stream(_default, chunks);
        final MarkdownDocument full = _default.parse(t);
        expect(
          s.outline.map((MarkdownOutlineItem o) => o.slug).toList(),
          full.outline.map((MarkdownOutlineItem o) => o.slug).toList(),
        );
        expect(s.toHtml(), full.toHtml());
      }
    });
  });
}
