// The bidi class table generator: reading DerivedBidiClass.txt, merging and
// packing runs, rendering the generated library, the `--check` comparison
// and the pins REFERENCE.md records.
//
// Each test names the mutation that fails it.

import 'dart:io';

import 'package:markdown_engine/src/unicode_bidi.dart' as committed;
import 'package:test/test.dart';

import '../../../tool/generate_bidi_classes.dart'
    show
        bidiLicenseSha256,
        bidiLicenseUrl,
        bidiUcdSha256,
        bidiUcdUrl,
        bidiUnicodeVersion;
import '../../../tool/src/bidi_class_table.dart';
import '../../../tool/src/sha256.dart';
import 'support/repo_root.dart';

final int _other = bidiClassNames.indexOf('other');
final int _l = bidiClassNames.indexOf('L');
final int _r = bidiClassNames.indexOf('R');
final int _al = bidiClassNames.indexOf('AL');
final int _an = bidiClassNames.indexOf('AN');
final int _en = bidiClassNames.indexOf('EN');
final int _nsm = bidiClassNames.indexOf('NSM');

/// The integer literals in [source] between [open] and the next [close], in
/// order, read with [radix].
List<int> _literalsBetween(
  String source,
  String open,
  String close,
  RegExp literal, {
  int radix = 10,
}) {
  final int start = source.indexOf(open);
  expect(start, isNonNegative, reason: open);
  final int end = source.indexOf(close, start + open.length);
  expect(end, isNonNegative, reason: close);
  return <int>[
    for (final RegExpMatch m in literal.allMatches(
      source.substring(start + open.length, end),
    ))
      int.parse(m.group(1)!, radix: radix),
  ];
}

BidiProvenance _provenance(List<BidiRun> runs) => BidiProvenance(
  unicodeVersion: bidiUnicodeVersion,
  sourceUrl: bidiUcdUrl,
  sourceSha256: bidiUcdSha256,
  licenseUrl: bidiLicenseUrl,
  licenseSha256: bidiLicenseSha256,
  licenseText: 'UNICODE LICENSE V3\n\nCOPYRIGHT AND PERMISSION NOTICE',
  runCount: runs.length,
  tableByteSize: runs.length * 4,
  tableSha256: sha256Utf8(bidiCanonicalText(runs)),
);

void main() {
  group('class indices', () {
    // Mutation: swap AN and EN in bidiClassNames (the generated table and
    // the committed constants would read the two classes backwards).
    test('follow the one order other, L, R, AL, AN, EN, NSM', () {
      expect(bidiClassNames, <String>[
        'other',
        'L',
        'R',
        'AL',
        'AN',
        'EN',
        'NSM',
      ]);
    });

    // Mutation: render a constant with a value other than its class's
    // position in bidiClassNames (`bidiClassAN = 5`, `bidiClassEN = 4`).
    test('the rendered constants are the positions in bidiClassNames', () {
      final List<BidiRun> runs = parseDerivedBidiClass(
        '# @missing: 0000..10FFFF; L\n',
      );
      final String rendered = renderBidiDart(runs, _provenance(runs));
      final List<String> identifiers = <String>[
        'bidiClassOther',
        'bidiClassL',
        'bidiClassR',
        'bidiClassAL',
        'bidiClassAN',
        'bidiClassEN',
        'bidiClassNSM',
      ];
      for (int i = 0; i < bidiClassNames.length; i++) {
        expect(bidiClassConstantName(i), identifiers[i]);
        expect(
          RegExp(
            'const int ${identifiers[i]} = (\\d+);',
          ).allMatches(rendered).map((RegExpMatch m) => m.group(1)).toList(),
          <String>['$i'],
          reason: identifiers[i],
        );
      }
    });

    // Mutation: edit a constant in the committed library by hand.
    test('the committed library constants are the positions in '
        'bidiClassNames', () {
      expect(
        <int>[
          committed.bidiClassOther,
          committed.bidiClassL,
          committed.bidiClassR,
          committed.bidiClassAL,
          committed.bidiClassAN,
          committed.bidiClassEN,
          committed.bidiClassNSM,
        ],
        <int>[for (int i = 0; i < bidiClassNames.length; i++) i],
      );
    });
  });

  group('parseDerivedBidiClass', () {
    // Mutation: ignore `@missing` lines (the unlisted U+05C0 reads other,
    // not R).
    test('applies @missing defaults and lets data lines override them', () {
      final List<BidiRun> runs = parseDerivedBidiClass(
        '# DerivedBidiClass-0.0.0.txt\n'
        '# @missing: 0000..10FFFF; L\n'
        '# @missing: 0590..05FF; R\n'
        '\n'
        '0041..005A    ; L # L&  [26] LATIN CAPITAL LETTER A..Z\n'
        '0660..0669    ; AN # Nd  [10] ARABIC-INDIC DIGIT ZERO..NINE\n'
        '05D0..05EA    ; R # Lo  [27] HEBREW LETTER ALEF..TAV\n'
        '0030..0039    ; EN # Nd  [10] DIGIT ZERO..DIGIT NINE\n'
        '064B          ; NSM # Mn       ARABIC FATHATAN\n'
        '0020          ; WS # Zs       SPACE\n'
        '202A          ; LRE # Cf       LEFT-TO-RIGHT EMBEDDING\n',
      );
      final Map<int, int> expected = <int, int>{
        0x41: _l,
        0x5A: _l,
        0x660: _an,
        0x669: _an,
        0x5D0: _r,
        0x5EA: _r,
        0x30: _en,
        0x39: _en,
        0x64B: _nsm,
        0x20: _other,
        0x202A: _other,
        0x5C0: _r,
        0x5FF: _r,
        0x58F: _l,
        0x600: _l,
        0x10FFFF: _l,
      };
      for (final MapEntry<int, int> e in expected.entries) {
        expect(
          bidiRunClassAt(runs, e.key),
          e.value,
          reason: 'U+${e.key.toRadixString(16).toUpperCase()}',
        );
      }
    });

    // Mutation: apply the `@missing` lines after the data lines (the later
    // default overwrites U+05BF).
    test('a data line wins over a default that follows it in the file', () {
      final List<BidiRun> runs = parseDerivedBidiClass(
        '# @missing: 0000..10FFFF; L\n'
        '05BF ; NSM # Mn HEBREW POINT RAFE\n'
        '# @missing: 0590..05FF; R\n',
      );
      expect(bidiRunClassAt(runs, 0x5BF), _nsm);
      expect(bidiRunClassAt(runs, 0x5BE), _r);
      expect(bidiRunClassAt(runs, 0x5C0), _r);
    });

    // Mutation: drop the long value names from the class map (the file's
    // own `@missing` lines spell them out).
    test('reads the long value names the file uses on @missing lines', () {
      final List<BidiRun> runs = parseDerivedBidiClass(
        '# @missing: 0000..10FFFF; Left_To_Right\n'
        '# @missing: 0590..05FF; Right_To_Left\n'
        '# @missing: 0600..07BF; Arabic_Letter\n'
        '# @missing: 20A0..20CF; European_Terminator\n',
      );
      expect(bidiRunClassAt(runs, 0x5A0), _r);
      expect(bidiRunClassAt(runs, 0x700), _al);
      expect(bidiRunClassAt(runs, 0x20C1), _other);
      expect(bidiRunClassAt(runs, 0x7C0), _l);
    });

    // Mutation: map an unknown class name to other instead of throwing.
    test('rejects an unknown class and a range outside the code space', () {
      for (final String bad in <String>[
        '0041 ; XX # unknown\n',
        '0041..0040 ; L\n',
        '0041..110000 ; L\n',
        '0041\n',
        '# @missing: 0000..10FFFF; Nope\n',
      ]) {
        expect(
          () => parseDerivedBidiClass(bad),
          throwsFormatException,
          reason: bad,
        );
      }
    });
  });

  group('runs', () {
    final List<BidiRun> runs = parseDerivedBidiClass(
      '# @missing: 0000..10FFFF; L\n'
      '0041..005A ; L\n'
      '0061..007A ; L\n'
      '0030..0039 ; EN\n'
      '00B2..00B3 ; EN\n'
      '0660..0669 ; AN\n'
      '10FFFF ; R\n',
    );

    // Mutation: emit one run per data line without merging (the run count
    // differs).
    test('merge adjacent runs of one class', () {
      expect(runs, <BidiRun>[
        (start: 0x0, bidiClass: _l),
        (start: 0x30, bidiClass: _en),
        (start: 0x3A, bidiClass: _l),
        (start: 0xB2, bidiClass: _en),
        (start: 0xB4, bidiClass: _l),
        (start: 0x660, bidiClass: _an),
        (start: 0x66A, bidiClass: _l),
        (start: 0x10FFFF, bidiClass: _r),
      ]);
      for (int i = 1; i < runs.length; i++) {
        expect(runs[i].bidiClass, isNot(runs[i - 1].bidiClass));
        expect(runs[i].start, greaterThan(runs[i - 1].start));
      }
    });

    // Mutation: pack the class above the start (`classIndex << 21 | start`),
    // or shift the start by 2.
    test('pack as (start << 3) | class into 32 bits and unpack back', () {
      final List<int> packed = packBidiRuns(runs);
      expect(packed, hasLength(runs.length));
      for (int i = 0; i < runs.length; i++) {
        expect(packed[i], (runs[i].start << 3) | runs[i].bidiClass);
        expect(packed[i], lessThan(1 << 31));
      }
      expect(packed.last, (0x10FFFF << 3) | _r);
      expect(unpackBidiRuns(packed), runs);
    });

    // Mutation: build the Latin-1 list from the first 256 runs instead of
    // the first 256 code points.
    test('the Latin-1 list agrees with the runs', () {
      final List<int> latin1 = latin1BidiClasses(runs);
      expect(latin1, hasLength(256));
      for (int cp = 0; cp < 256; cp++) {
        expect(latin1[cp], bidiRunClassAt(runs, cp), reason: '$cp');
      }
      expect(latin1[0x35], _en);
      expect(latin1[0xB3], _en);
      expect(latin1[0xFF], _l);
    });

    // Mutation: write the start in decimal (the canonical text changes).
    test('the canonical text is one XXXX;class line per run', () {
      expect(
        bidiCanonicalText(runs),
        '0000;L\n0030;EN\n003A;L\n00B2;EN\n00B4;L\n0660;AN\n066A;L\n'
        '10FFFF;R\n',
      );
    });
  });

  group('renderBidiDart', () {
    final List<BidiRun> runs = parseDerivedBidiClass(
      '# @missing: 0000..10FFFF; L\n'
      '# @missing: 0590..05FF; R\n'
      '0030..0039 ; EN\n'
      '0660..0669 ; AN\n'
      '064B ; NSM\n'
      '0627 ; AL\n'
      '0020 ; WS\n',
    );

    // Mutation: leave the table hash out of the header.
    test('is deterministic and its header holds the pins', () {
      final String a = renderBidiDart(runs, _provenance(runs));
      final String b = renderBidiDart(
        List<BidiRun>.of(runs),
        _provenance(runs),
      );
      expect(a, b);
      final String header = a.substring(0, a.indexOf('import '));
      expect(
        header,
        startsWith(
          '// GENERATED by tool/generate_bidi_classes.dart; do not edit.\n',
        ),
      );
      expect(header, contains('Unicode version: $bidiUnicodeVersion'));
      expect(header, contains(bidiUcdUrl));
      expect(header, contains(bidiUcdSha256));
      expect(header, contains(bidiLicenseSha256));
      expect(header, contains('Runs: ${runs.length}\n'));
      expect(header, contains('Table bytes: ${runs.length * 4}\n'));
      expect(
        header,
        contains('Table SHA-256: ${sha256Utf8(bidiCanonicalText(runs))}'),
      );
      expect(header, contains('// UNICODE LICENSE V3\n'));
      expect(a, contains("import 'dart:typed_data';"));
      for (final int value in packBidiRuns(runs)) {
        expect(a, contains('0x${value.toRadixString(16).toUpperCase()},'));
      }
      for (final String symbol in <String>[
        'const int bidiClassOther = 0;',
        'const int bidiClassNSM = 6;',
        'const int neutralContextEuropeanNumber = 2;',
        'int bidiClassOf(int codePoint)',
        'int firstStrongDirection(int codePoint)',
        'int neutralContextDirection(int codePoint)',
      ]) {
        expect(a, contains(symbol));
      }
    });

    // Mutation: render from a fixed table instead of the runs passed in.
    test('a changed class changes the rendered file', () {
      final List<BidiRun> changed = List<BidiRun>.of(runs);
      final int i = changed.indexWhere((BidiRun r) => r.bidiClass == _an);
      changed[i] = (start: changed[i].start, bidiClass: _r);
      expect(
        renderBidiDart(changed, _provenance(runs)),
        isNot(renderBidiDart(runs, _provenance(runs))),
      );
    });

    // Mutations: emit the packed runs in reverse order (the binary search in
    // bidiClassOf breaks at and above U+0100); emit 1 for every Latin-1
    // entry instead of its class (digits and spaces read as L).
    test('emits the packed runs and the Latin-1 classes in order', () {
      final String rendered = renderBidiDart(runs, _provenance(runs));
      final List<int> latin1 = latin1BidiClasses(runs);
      // The fixture's Latin-1 range holds L, EN and other.
      expect(latin1.toSet(), <int>{_l, _en, _other});
      expect(
        _literalsBetween(
          rendered,
          'final Int32List _bidiRuns = Int32List.fromList(const <int>[',
          ']);',
          RegExp(r'0x([0-9A-F]+),'),
          radix: 16,
        ),
        packBidiRuns(runs),
      );
      expect(
        _literalsBetween(
          rendered,
          'const List<int> _bidiLatin1Classes = <int>[',
          '];',
          RegExp(r'^  (\d+),$', multiLine: true),
        ),
        latin1,
      );
    });
  });

  group('generatedFileMatches', () {
    final List<BidiRun> runs = parseDerivedBidiClass(
      '# @missing: 0000..10FFFF; L\n'
      '0660..0669 ; AN\n'
      '06F0..06F9 ; EN\n',
    );

    // Mutation: skip the comparison (`--check` always passes).
    test('is false when one run class differs and true for equal text', () {
      final String committed = renderBidiDart(runs, _provenance(runs));
      final List<BidiRun> edited = List<BidiRun>.of(runs);
      final int i = edited.indexWhere((BidiRun r) => r.bidiClass == _en);
      edited[i] = (start: edited[i].start, bidiClass: _an);
      // The provenance is the committed one, so only the table differs.
      final String regenerated = renderBidiDart(edited, _provenance(runs));
      expect(generatedFileMatches(committed, regenerated), isFalse);
      expect(
        generatedFileMatches(
          committed,
          renderBidiDart(List<BidiRun>.of(runs), _provenance(runs)),
        ),
        isTrue,
      );
    });
  });

  group('pins', () {
    // Mutation: drop the licence digest from REFERENCE.md.
    test('REFERENCE.md records the Unicode bidi pins', () {
      final String reference = File(
        repoPath('REFERENCE.md'),
      ).readAsStringSync();
      final int start = reference.indexOf('## Unicode Bidi Class Table');
      expect(start, isNonNegative);
      final int next = reference.indexOf('\n## ', start + 1);
      final String section = reference.substring(
        start,
        next < 0 ? reference.length : next,
      );
      for (final String pin in <String>[
        bidiUnicodeVersion,
        bidiUcdUrl,
        bidiUcdSha256,
        bidiLicenseUrl,
        bidiLicenseSha256,
        'dart run tool/generate_bidi_classes.dart --check',
      ]) {
        expect(section, contains(pin), reason: pin);
      }
    });

    // Mutation: edit the run count or the table digest in REFERENCE.md, or
    // regenerate the table from other inputs.
    test('the committed table names the pinned inputs and REFERENCE.md '
        'records its size and digest', () {
      final String generated = File(
        packagePath('lib/src/unicode_bidi.dart'),
      ).readAsStringSync();
      expect(generated, contains('Unicode version: $bidiUnicodeVersion\n'));
      expect(generated, contains('Source SHA-256: $bidiUcdSha256\n'));
      expect(generated, contains('Licence SHA-256: $bidiLicenseSha256\n'));
      final String reference = File(
        repoPath('REFERENCE.md'),
      ).readAsStringSync();
      for (final String field in <String>[
        'Runs',
        'Table bytes',
        'Table SHA-256',
      ]) {
        final RegExpMatch? match = RegExp(
          '^// $field: (\\S+)\$',
          multiLine: true,
        ).firstMatch(generated);
        expect(match, isNotNull, reason: field);
        expect(reference, contains('`${match!.group(1)}`'), reason: field);
      }
    });

    // Mutation: delete either digest check in the generator's main.
    test('the generator refuses inputs whose digests differ from the pins '
        'and writes nothing', () {
      final Directory temp = Directory.systemTemp.createTempSync(
        'bidi_generator_pins_',
      );
      addTearDown(() => temp.deleteSync(recursive: true));
      final File ucd = File('${temp.path}/DerivedBidiClass.txt')
        ..writeAsStringSync('# @missing: 0000..10FFFF; L\n');
      final File license = File('${temp.path}/LICENSE')
        ..writeAsStringSync('UNICODE LICENSE V3\n');
      final File out = File('${temp.path}/unicode_bidi.dart');
      final ProcessResult result =
          Process.runSync(Platform.resolvedExecutable, <String>[
            'run',
            'tool/generate_bidi_classes.dart',
            '--ucd=${ucd.path}',
            '--license=${license.path}',
            '--out=${out.path}',
          ], workingDirectory: repoRoot);
      expect(result.exitCode, 1, reason: '${result.stderr}');
      final String stderrText = '${result.stderr}';
      expect(
        stderrText,
        contains(
          'DerivedBidiClass.txt SHA-256 ${sha256Utf8(ucd.readAsStringSync())} != pinned $bidiUcdSha256',
        ),
      );
      expect(
        stderrText,
        contains(
          'Unicode License v3 text SHA-256 ${sha256Utf8(license.readAsStringSync())} != pinned $bidiLicenseSha256',
        ),
      );
      expect(out.existsSync(), isFalse);
    });
  });
}
