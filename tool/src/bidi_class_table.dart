import 'dart:convert';
import 'dart:typed_data';

/// A run of code points with one bidi class: it starts at `start` and lasts
/// until the next run's start (the last run lasts to U+10FFFF).
///
/// `bidiClass` is a class index, the class's position in [bidiClassNames].
typedef BidiRun = ({int start, int bidiClass});

/// The seven class names in class-index order, as the canonical text spells
/// them. A name's position is its class index everywhere: in the parsed runs,
/// the packed table and the generated `bidiClass…` constants.
const List<String> bidiClassNames = <String>[
  'other',
  'L',
  'R',
  'AL',
  'AN',
  'EN',
  'NSM',
];

/// The UAX #44 long name of each class the table keeps.
const Map<String, String> _keptClassLongNames = <String, String>{
  'L': 'Left_To_Right',
  'R': 'Right_To_Left',
  'AL': 'Arabic_Letter',
  'AN': 'Arabic_Number',
  'EN': 'European_Number',
  'NSM': 'Nonspacing_Mark',
};

/// Every other Bidi_Class value of UAX #44, by short and long name; each
/// reads as other.
const List<String> _otherClassNames = <String>[
  'ES',
  'European_Separator',
  'ET',
  'European_Terminator',
  'CS',
  'Common_Separator',
  'B',
  'Paragraph_Separator',
  'S',
  'Segment_Separator',
  'WS',
  'White_Space',
  'ON',
  'Other_Neutral',
  'BN',
  'Boundary_Neutral',
  'LRE',
  'Left_To_Right_Embedding',
  'LRO',
  'Left_To_Right_Override',
  'RLE',
  'Right_To_Left_Embedding',
  'RLO',
  'Right_To_Left_Override',
  'PDF',
  'Pop_Directional_Format',
  'LRI',
  'Left_To_Right_Isolate',
  'RLI',
  'Right_To_Left_Isolate',
  'FSI',
  'First_Strong_Isolate',
  'PDI',
  'Pop_Directional_Isolate',
];

/// The dartdoc of each class's generated constant, by class name.
const Map<String, String> _classConstantDocs = <String, String>{
  'other': 'A bidi class outside the six the engine reads.',
  'L': 'Bidi class L, left-to-right.',
  'R': 'Bidi class R, right-to-left.',
  'AL': 'Bidi class AL, Arabic letter.',
  'AN': 'Bidi class AN, Arabic number.',
  'EN': 'Bidi class EN, European number.',
  'NSM': 'Bidi class NSM, nonspacing mark.',
};

/// The last Unicode code point.
const int _maxCodePoint = 0x10FFFF;

/// Every Bidi_Class value of UAX #44, by short and long name, mapped to its
/// class index: a kept class to its position in [bidiClassNames], every
/// other class to other.
final Map<String, int> _classIndexByName = <String, int>{
  for (final String name in _otherClassNames)
    name: bidiClassNames.indexOf('other'),
  for (final MapEntry<String, String> kept in _keptClassLongNames.entries) ...{
    kept.key: bidiClassNames.indexOf(kept.key),
    kept.value: bidiClassNames.indexOf(kept.key),
  },
};

/// The name of the generated constant for [bidiClassNames]`[index]`, such as
/// `bidiClassOther` or `bidiClassAN`.
String bidiClassConstantName(int index) {
  final String name = bidiClassNames[index];
  return 'bidiClass${name[0].toUpperCase()}${name.substring(1)}';
}

final RegExp _missingLine = RegExp(r'^#\s*@missing:\s*(.*)$');

/// Where a generated bidi class table came from.
final class BidiProvenance {
  /// Creates provenance for a generated table.
  const BidiProvenance({
    required this.unicodeVersion,
    required this.sourceUrl,
    required this.sourceSha256,
    required this.licenseUrl,
    required this.licenseSha256,
    required this.licenseText,
    required this.runCount,
    required this.tableByteSize,
    required this.tableSha256,
  });

  /// Unicode version of the source file, such as `16.0.0`.
  final String unicodeVersion;

  /// URL of the source `DerivedBidiClass.txt`.
  final String sourceUrl;

  /// SHA-256 of the source file.
  final String sourceSha256;

  /// URL of the Unicode License v3 text.
  final String licenseUrl;

  /// SHA-256 of the licence text file.
  final String licenseSha256;

  /// Full text of the licence.
  final String licenseText;

  /// Number of runs in the table.
  final int runCount;

  /// Size of the packed run table in bytes (four per run).
  final int tableByteSize;

  /// SHA-256 of [bidiCanonicalText] for the table.
  final String tableSha256;
}

/// One parsed `range ; class` entry.
typedef _Entry = ({int first, int last, int bidiClass});

_Entry _parseEntry(String body, String line) {
  final int semicolon = body.indexOf(';');
  if (semicolon < 0) {
    throw FormatException('expected "range ; class"', line);
  }
  final String range = body.substring(0, semicolon).trim();
  final String name = body.substring(semicolon + 1).trim();
  final int? bidiClass = _classIndexByName[name];
  if (bidiClass == null) {
    throw FormatException('unknown Bidi_Class "$name"', line);
  }
  final int dots = range.indexOf('..');
  final int? first = int.tryParse(
    dots < 0 ? range : range.substring(0, dots),
    radix: 16,
  );
  final int? last = dots < 0
      ? first
      : int.tryParse(range.substring(dots + 2), radix: 16);
  if (first == null ||
      last == null ||
      first < 0 ||
      last < first ||
      last > _maxCodePoint) {
    throw FormatException('invalid code point range "$range"', line);
  }
  return (first: first, last: last, bidiClass: bidiClass);
}

/// Reads a UCD `DerivedBidiClass.txt` into merged runs covering U+0000 to
/// U+10FFFF.
///
/// The `# @missing: XXXX..YYYY; <class>` lines set the defaults, applied in
/// file order so a later range overrides an earlier one; the data lines
/// (`XXXX..YYYY ; <class> # …` or `XXXX ; <class> # …`) then override the
/// defaults wherever they sit in the file. A class is read by its short or
/// long UAX #44 name. L, R, AL, AN, EN and NSM keep their own class index and
/// every other class becomes other; a code point no line covers is other.
/// The runs are sorted by start, the first starts at U+0000, and no two
/// adjacent runs share a class. An unknown class or a malformed range throws
/// a [FormatException].
List<BidiRun> parseDerivedBidiClass(String text) {
  final List<_Entry> defaults = <_Entry>[];
  final List<_Entry> data = <_Entry>[];
  for (final String raw in const LineSplitter().convert(text)) {
    final String line = raw.trim();
    if (line.isEmpty) {
      continue;
    }
    if (line.startsWith('#')) {
      final RegExpMatch? missing = _missingLine.firstMatch(line);
      if (missing != null) {
        defaults.add(_parseEntry(missing.group(1)!, raw));
      }
      continue;
    }
    final int hash = line.indexOf('#');
    data.add(_parseEntry(hash < 0 ? line : line.substring(0, hash), raw));
  }
  final Uint8List classes = Uint8List(_maxCodePoint + 1);
  // Every range start and every code point after a range end is where a
  // class can change, so the classes between two of them are uniform.
  final Set<int> boundaries = <int>{0};
  for (final _Entry entry in <_Entry>[...defaults, ...data]) {
    classes.fillRange(entry.first, entry.last + 1, entry.bidiClass);
    boundaries.add(entry.first);
    if (entry.last < _maxCodePoint) {
      boundaries.add(entry.last + 1);
    }
  }
  final List<int> starts = boundaries.toList()..sort();
  return _mergeRuns(<BidiRun>[
    for (final int start in starts) (start: start, bidiClass: classes[start]),
  ]);
}

/// Joins each run into the one before it when both share a class.
List<BidiRun> _mergeRuns(List<BidiRun> runs) {
  final List<BidiRun> merged = <BidiRun>[];
  for (final BidiRun run in runs) {
    if (merged.isNotEmpty && merged.last.bidiClass == run.bidiClass) {
      continue;
    }
    merged.add(run);
  }
  return merged;
}

/// The class of [codePoint] in [runs]: the class of the last run whose start
/// is at or before it.
int bidiRunClassAt(List<BidiRun> runs, int codePoint) {
  int low = 0;
  int high = runs.length - 1;
  while (low < high) {
    final int mid = (low + high + 1) >> 1;
    if (runs[mid].start <= codePoint) {
      low = mid;
    } else {
      high = mid - 1;
    }
  }
  return runs[low].bidiClass;
}

/// Packs each run as `(start << 3) | class`; U+10FFFF shifted by three still
/// fits in a signed 32-bit int.
List<int> packBidiRuns(List<BidiRun> runs) => <int>[
  for (final BidiRun run in runs) (run.start << 3) | run.bidiClass,
];

/// The runs [packBidiRuns] packed.
List<BidiRun> unpackBidiRuns(List<int> packed) => <BidiRun>[
  for (final int value in packed) (start: value >> 3, bidiClass: value & 7),
];

/// The class of each code point U+0000 to U+00FF in [runs].
List<int> latin1BidiClasses(List<BidiRun> runs) => <int>[
  for (int codePoint = 0; codePoint < 0x100; codePoint++)
    bidiRunClassAt(runs, codePoint),
];

String _hex(int value, int width) =>
    value.toRadixString(16).toUpperCase().padLeft(width, '0');

/// One `XXXX;class` line per run in order, the start in upper-case hex of at
/// least four digits and the class as [bidiClassNames] spells it, each line
/// ending in `\n`. Its SHA-256 is the table hash.
String bidiCanonicalText(List<BidiRun> runs) {
  final StringBuffer out = StringBuffer();
  for (final BidiRun run in runs) {
    out
      ..write(_hex(run.start, 4))
      ..write(';')
      ..write(bidiClassNames[run.bidiClass])
      ..write('\n');
  }
  return out.toString();
}

/// Whether a committed generated file equals the one regenerated from the
/// pinned inputs; `--check` fails when it does not.
bool generatedFileMatches(String committed, String regenerated) =>
    committed == regenerated;

/// The lookup functions of the generated library, after its data.
const String _lookupSource = r'''
/// The bidi class of [codePoint], reduced to the seven classes the engine
/// reads: [bidiClassL], [bidiClassR], [bidiClassAL], [bidiClassAN],
/// [bidiClassEN], [bidiClassNSM], or [bidiClassOther] for every other
/// Bidi_Class and for a value outside U+0000 to U+10FFFF.
int bidiClassOf(int codePoint) {
  if (codePoint < 0x100) {
    return codePoint < 0 ? bidiClassOther : _bidiLatin1Classes[codePoint];
  }
  if (codePoint > 0x10FFFF) {
    return bidiClassOther;
  }
  final Int32List runs = _bidiRuns;
  // The first run starts at U+0000, so the last run whose start is at or
  // before codePoint always exists.
  int low = 0;
  int high = runs.length - 1;
  while (low < high) {
    final int mid = (low + high + 1) >> 1;
    if (runs[mid] >> 3 <= codePoint) {
      low = mid;
    } else {
      high = mid - 1;
    }
  }
  return runs[low] & 7;
}

/// The direction [codePoint] gives text whose first strong code point it
/// is: +1 for L, -1 for R and AL, and 0 for every other class, Arabic
/// numbers included.
int firstStrongDirection(int codePoint) => switch (bidiClassOf(codePoint)) {
  bidiClassL => 1,
  bidiClassR || bidiClassAL => -1,
  _ => 0,
};

/// The value [neutralContextDirection] returns for a European number.
const int neutralContextEuropeanNumber = 2;

/// The direction [codePoint] gives the neutrals beside it under UBA rule
/// N1.
///
/// +1 for L and for U+202A LRE, U+202D LRO and U+2066 LRI; -1 for R, AL and
/// AN and for U+202B RLE, U+202E RLO and U+2067 RLI;
/// [neutralContextEuropeanNumber] for EN; 0 for NSM and every other code
/// point. The caller applies UBA rule W7 to a European number: it takes L
/// when the nearest preceding strong code point, or the paragraph start, is
/// L, and otherwise counts as R. AN gives -1 because rule N1 resolves the
/// neutrals beside an Arabic number as if it were R.
int neutralContextDirection(int codePoint) {
  switch (codePoint) {
    case 0x202A || 0x202D || 0x2066:
      return 1;
    case 0x202B || 0x202E || 0x2067:
      return -1;
  }
  return switch (bidiClassOf(codePoint)) {
    bidiClassL => 1,
    bidiClassR || bidiClassAL || bidiClassAN => -1,
    bidiClassEN => neutralContextEuropeanNumber,
    _ => 0,
  };
}
''';

/// Renders the Dart source of the generated library: the header with its
/// provenance and the licence notice, the class constants, the packed runs,
/// the Latin-1 classes and the lookup functions. The output is
/// deterministic for the same runs and provenance.
String renderBidiDart(List<BidiRun> runs, BidiProvenance p) {
  final StringBuffer out = StringBuffer()
    ..writeln('// GENERATED by tool/generate_bidi_classes.dart; do not edit.')
    ..writeln('//')
    ..writeln('// Source: ${p.sourceUrl}')
    ..writeln('// Unicode version: ${p.unicodeVersion}')
    ..writeln('// Source SHA-256: ${p.sourceSha256}')
    ..writeln('// Licence: ${p.licenseUrl}')
    ..writeln('// Licence SHA-256: ${p.licenseSha256}')
    ..writeln('// Runs: ${p.runCount}')
    ..writeln('// Table bytes: ${p.tableByteSize}')
    ..writeln('// Table SHA-256: ${p.tableSha256}')
    ..writeln('//')
    ..writeln('// Licence of the source data (Unicode License v3):')
    ..writeln('//');
  for (final String line in const LineSplitter().convert(p.licenseText)) {
    out.writeln(line.isEmpty ? '//' : '// $line');
  }
  out
    ..writeln()
    ..writeln("import 'dart:typed_data';")
    ..writeln();
  for (int index = 0; index < bidiClassNames.length; index++) {
    out
      ..writeln('/// ${_classConstantDocs[bidiClassNames[index]]}')
      ..writeln('const int ${bidiClassConstantName(index)} = $index;')
      ..writeln();
  }
  out
    ..writeln(
      '/// The class runs, each `(start << 3) | class`, sorted by start;',
    )
    ..writeln("/// a run lasts until the next run's start.")
    ..writeln('final Int32List _bidiRuns = Int32List.fromList(const <int>[');
  for (final int value in packBidiRuns(runs)) {
    out.writeln('  0x${_hex(value, 1)},');
  }
  out
    ..writeln(']);')
    ..writeln()
    ..writeln('/// The class of each code point U+0000 to U+00FF.')
    ..writeln('const List<int> _bidiLatin1Classes = <int>[');
  for (final int value in latin1BidiClasses(runs)) {
    out.writeln('  $value,');
  }
  out
    ..writeln('];')
    ..writeln()
    ..write(_lookupSource);
  return out.toString();
}
