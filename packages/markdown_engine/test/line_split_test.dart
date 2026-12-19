import 'dart:math';

import 'package:markdown_engine/src/block_parser.dart'
    show
        debugSplitLineRanges,
        debugTrySplitCleanFindingControlSite,
        debugTrySplitCleanNormalizedLines;
import 'package:markdown_engine/src/entities.dart' show firstGithubControlSite;
import 'package:markdown_engine/src/frontmatter.dart' show tryParseFrontmatter;
import 'package:test/test.dart';

/// The `(start, end)` pairs of a split, as a flat list.
List<int> _pairs(({List<int> ranges, int lineCount}) split) =>
    split.ranges.sublist(0, split.lineCount * 2);

/// A clean document of [length] code units drawn from line feeds, spaces,
/// Markdown punctuation, a two-byte letter and a surrogate pair, so both
/// one-byte and two-byte strings are split.
String _cleanDocument(Random random, int length, {required bool wide}) {
  const List<String> narrow = <String>[
    'a',
    'b',
    ' ',
    '\n',
    '\n',
    '#',
    '-',
    ':',
  ];
  const List<String> extra = <String>['é', '中', '\u{1F600}'];
  final StringBuffer out = StringBuffer();
  while (out.length < length) {
    if (wide && random.nextInt(8) == 0) {
      out.write(extra[random.nextInt(extra.length)]);
    } else {
      out.write(narrow[random.nextInt(narrow.length)]);
    }
  }
  return out.toString();
}

/// A clean document of [length] code units that also holds, here and there, a
/// control character GitHub writes as U+FFFD, a kept tab or form feed, an
/// `&`, and numeric references with and without a control value.
String _documentWithControls(Random random, int length) {
  const List<String> pieces = <String>[
    'a',
    'b',
    ' ',
    '"',
    '\n',
    '\n',
    '<',
    '&',
    '&amp;',
    '&#169;',
    '&#x2014;',
    '&#1;',
    '&#x9f',
    '&#X0B;',
    '&#',
    '\t',
    '\u000C',
    '\u0001',
    '\u000B',
    '\u000E',
    '\u001F',
    '!',
    '%',
    "'",
    '~',
    '\u007F',
    '\u0080',
    '\u0085',
    '\u009F',
    '\u00A0',
    'é',
    '中',
    '\u{1F600}',
  ];
  final StringBuffer out = StringBuffer();
  while (out.length < length) {
    final int k = random.nextInt(4 * pieces.length);
    // Most pieces are plain, so a document often holds no control site.
    out.write(k < pieces.length ? pieces[k] : pieces[k % 3]);
  }
  return out.toString();
}

void main() {
  group('The clean line split that reads a source for its control site', () {
    test('splits as the plain split and finds the first control site from '
        'every offset of random documents', () {
      // Mutations: drop the delete-or-C1 test above `&`, the C0 test or the
      // reference test at `&`; keep the last site instead of the first; or
      // search from 0 instead of the start offset.
      final Random random = Random(20261213);
      int found = 0;
      int none = 0;
      for (int doc = 0; doc < 800; doc++) {
        final String s = _documentWithControls(
          random,
          random.nextInt(doc.isEven ? 30 : 400),
        );
        for (int k = 0; k < 4; k++) {
          final int? start = k == 0 ? null : random.nextInt(s.length + 1);
          final ({({List<int> ranges, int lineCount}) split, int controlSite})?
          searched = debugTrySplitCleanFindingControlSite(
            s,
            startOffset: start,
          );
          expect(
            _pairs(searched!.split),
            equals(
              _pairs(debugTrySplitCleanNormalizedLines(s, startOffset: start)!),
            ),
            reason: 'doc $doc from $start',
          );
          final int expected = firstGithubControlSite(s, start ?? 0, s.length);
          expect(
            searched.controlSite,
            expected,
            reason: 'doc $doc from $start',
          );
          expected < 0 ? none++ : found++;
        }
      }
      expect(found, greaterThan(500));
      expect(none, greaterThan(500));
    });

    test('finds a site at every code unit exactly where the site rule '
        'begins one, from the start and from an offset', () {
      // Mutations: miss a C1 code unit or U+007F above `&`, take a code unit
      // between the space and `&` for a site, miss a C0 control, or skip the
      // reference test at `&`.
      int found = 0;
      for (int cu = 0; cu <= 0xFFFF; cu++) {
        final String unit = String.fromCharCode(cu);
        for (final String s in <String>[
          'a #\n$unit b',
          'a #\n$unit#1; b',
          'a #\n${unit}x\u0085',
        ]) {
          for (final int? start in <int?>[null, 2]) {
            final ({
              ({List<int> ranges, int lineCount}) split,
              int controlSite,
            })?
            searched = debugTrySplitCleanFindingControlSite(
              s,
              startOffset: start,
            );
            final ({List<int> ranges, int lineCount})? plain =
                debugTrySplitCleanNormalizedLines(s, startOffset: start);
            final String reason = 'U+${cu.toRadixString(16)} in ${s.codeUnits}';
            if (plain == null) {
              expect(searched, isNull, reason: reason);
              continue;
            }
            expect(_pairs(searched!.split), _pairs(plain), reason: reason);
            final int expected = firstGithubControlSite(
              s,
              start ?? 0,
              s.length,
            );
            expect(searched.controlSite, expected, reason: reason);
            if (expected == 4) {
              found++;
            }
          }
        }
      }
      // Each of the 60 controls GitHub writes as U+FFFD begins a site at
      // offset 4 in all three documents from both starts, and `&` does in the
      // second document from both starts.
      expect(found, 60 * 6 + 2);
    });

    test('returns null for a carriage return or NUL, as the plain split', () {
      // Mutation: test the control site before the line ends.
      expect(debugTrySplitCleanFindingControlSite('\u0001\r\n'), isNull);
      expect(debugTrySplitCleanFindingControlSite('&#1;\u0000'), isNull);
      expect(
        debugTrySplitCleanFindingControlSite(
          'a\r\n\u0085',
          startOffset: 3,
        )!.controlSite,
        3,
      );
    });
  });

  group('The clean line split', () {
    const List<String> shapes = <String>[
      '',
      '\n',
      '\n\n',
      'a',
      'a\n',
      'a\nb',
      'a\n\nb\n',
      '\n\na',
      '# T\n\n- x\n',
      '中\n\u{1F600}\n',
    ];

    test('from the start equals the line-feed search on fixed shapes', () {
      // Mutation: start the loop at 1, or drop the last line when the text
      // ends without a line feed.
      for (final String s in shapes) {
        expect(
          _pairs(debugTrySplitCleanNormalizedLines(s)!),
          equals(_pairs(debugSplitLineRanges(s, 0))),
          reason: '${s.codeUnits}',
        );
        expect(
          _pairs(debugTrySplitCleanNormalizedLines(s, startOffset: 0)!),
          equals(_pairs(debugSplitLineRanges(s, 0))),
          reason: '${s.codeUnits}',
        );
      }
    });

    test(
      'from the start and from every offset equals the line-feed search on random documents',
      () {
        // Mutation: begin the first line at 0 instead of the start offset, or
        // size the ranges from the whole length instead of the remainder.
        final Random random = Random(20261130);
        int checked = 0;
        for (int doc = 0; doc < 600; doc++) {
          final String s = _cleanDocument(
            random,
            random.nextInt(doc.isEven ? 40 : 700),
            wide: doc % 3 == 0,
          );
          expect(
            _pairs(debugTrySplitCleanNormalizedLines(s)!),
            equals(_pairs(debugSplitLineRanges(s, 0))),
            reason: 'doc $doc from the start',
          );
          for (int k = 0; k < 6; k++) {
            final int start = k == 0 ? s.length : random.nextInt(s.length + 1);
            expect(
              _pairs(debugTrySplitCleanNormalizedLines(s, startOffset: start)!),
              equals(_pairs(debugSplitLineRanges(s, start))),
              reason: 'doc $doc from $start',
            );
            checked++;
          }
        }
        expect(checked, 3600);
      },
    );

    test('from a frontmatter body equals the line-feed search', () {
      // Mutation: split a frontmatter body from 0, or from the body start
      // minus one.
      const List<String> documents = <String>[
        '---\ntitle: A\n---\n# Body\n\ntext\n',
        '---\ntitle: A\n---\n',
        '---\ntitle: A\n---\nno trailing feed',
        '+++\ntitle = "A"\n+++\n\n- item\n',
        '---\nk: 中\n---\n\u{1F600} body\n\n',
      ];
      for (final String s in documents) {
        final int start = tryParseFrontmatter(s)!.bodyStartOffset;
        expect(start, greaterThan(0), reason: s);
        expect(
          _pairs(debugTrySplitCleanNormalizedLines(s, startOffset: start)!),
          equals(_pairs(debugSplitLineRanges(s, start))),
          reason: s,
        );
      }
    });

    test(
      'returns null for a carriage return or NUL in the split part only',
      () {
        // Mutation: return a split for text holding a carriage return, or scan
        // the part before the start offset.
        expect(debugTrySplitCleanNormalizedLines('a\r\nb'), isNull);
        expect(debugTrySplitCleanNormalizedLines('a\u0000b'), isNull);
        expect(
          _pairs(
            debugTrySplitCleanNormalizedLines('a\r\nb\nc', startOffset: 3)!,
          ),
          equals(<int>[3, 4, 5, 6]),
        );
      },
    );

    test('keeps every code unit below a carriage return but the line feed '
        'and NUL as line content', () {
      // Mutation: return null for every code unit at or below `\r` that is
      // not a line feed.
      const String s = 'a\tb\u000Bc\n\u000C\u0001x\n\t';
      expect(
        _pairs(debugTrySplitCleanNormalizedLines(s)!),
        equals(_pairs(debugSplitLineRanges(s, 0))),
      );
      expect(
        _pairs(debugTrySplitCleanNormalizedLines(s, startOffset: 2)!),
        equals(_pairs(debugSplitLineRanges(s, 2))),
      );
    });

    test('throws a RangeError for a negative start offset', () {
      // Mutation: clamp a negative start offset to 0.
      expect(
        () => debugTrySplitCleanNormalizedLines('a\nb', startOffset: -1),
        throwsRangeError,
      );
      expect(
        () => debugTrySplitCleanNormalizedLines('', startOffset: -3),
        throwsRangeError,
      );
    });
  });
}
