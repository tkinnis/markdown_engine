import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

const String _defaultOutputPath =
    'packages/markdown_engine_flutter/test/fixtures/chrome/'
    'inline_image_valign_chrome.json';

const String _oneByOnePngDataUri =
    'data:image/png;base64,iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADU'
    'lEQVR42mNkYPhfDwAChwGA60e6kgAAAABJRU5ErkJggg==';

final class _LayoutCaseSpec {
  const _LayoutCaseSpec({
    required this.name,
    required this.align,
    required this.alignedWidth,
    required this.alignedHeight,
    this.referenceAlign,
    this.referenceWidth,
    this.referenceHeight,
  });

  final String name;
  final String? align;
  final int alignedWidth;
  final int alignedHeight;
  final String? referenceAlign;
  final int? referenceWidth;
  final int? referenceHeight;
}

const List<_LayoutCaseSpec> _cases = <_LayoutCaseSpec>[
  _LayoutCaseSpec(
    name: 'none',
    align: null,
    alignedWidth: 20,
    alignedHeight: 20,
    referenceWidth: 80,
    referenceHeight: 80,
  ),
  _LayoutCaseSpec(
    name: 'baseline',
    align: 'baseline',
    alignedWidth: 20,
    alignedHeight: 20,
    referenceWidth: 80,
    referenceHeight: 80,
  ),
  _LayoutCaseSpec(
    name: 'bottom',
    align: 'bottom',
    alignedWidth: 20,
    alignedHeight: 20,
    referenceWidth: 80,
    referenceHeight: 80,
  ),
  _LayoutCaseSpec(
    name: 'top',
    align: 'top',
    alignedWidth: 20,
    alignedHeight: 20,
    referenceWidth: 80,
    referenceHeight: 80,
  ),
  _LayoutCaseSpec(
    name: 'texttop',
    align: 'texttop',
    alignedWidth: 20,
    alignedHeight: 20,
    referenceWidth: 80,
    referenceHeight: 80,
  ),
  _LayoutCaseSpec(
    name: 'absbottom',
    align: 'absbottom',
    alignedWidth: 20,
    alignedHeight: 20,
    referenceWidth: 80,
    referenceHeight: 80,
  ),
  _LayoutCaseSpec(
    name: 'middle',
    align: 'middle',
    alignedWidth: 20,
    alignedHeight: 20,
    referenceWidth: 80,
    referenceHeight: 80,
  ),
  _LayoutCaseSpec(
    name: 'center',
    align: 'center',
    alignedWidth: 20,
    alignedHeight: 20,
    referenceWidth: 80,
    referenceHeight: 80,
  ),
  _LayoutCaseSpec(
    name: 'absmiddle',
    align: 'absmiddle',
    alignedWidth: 20,
    alignedHeight: 20,
    referenceWidth: 80,
    referenceHeight: 80,
  ),
  _LayoutCaseSpec(
    name: 'abscenter',
    align: 'abscenter',
    alignedWidth: 20,
    alignedHeight: 20,
    referenceWidth: 80,
    referenceHeight: 80,
  ),
  _LayoutCaseSpec(
    name: 'upper_top',
    align: 'TOP',
    alignedWidth: 20,
    alignedHeight: 20,
    referenceWidth: 80,
    referenceHeight: 80,
  ),
  _LayoutCaseSpec(
    name: 'unknown_foo',
    align: 'foo',
    alignedWidth: 20,
    alignedHeight: 20,
    referenceWidth: 80,
    referenceHeight: 80,
  ),
  _LayoutCaseSpec(
    name: 'padded_middle',
    align: ' middle ',
    alignedWidth: 20,
    alignedHeight: 20,
    referenceWidth: 80,
    referenceHeight: 80,
  ),
  _LayoutCaseSpec(
    name: 'empty',
    align: '',
    alignedWidth: 20,
    alignedHeight: 20,
    referenceWidth: 80,
    referenceHeight: 80,
  ),
  _LayoutCaseSpec(
    name: 'texttop_small',
    align: 'texttop',
    alignedWidth: 10,
    alignedHeight: 10,
    referenceWidth: 80,
    referenceHeight: 80,
  ),
  _LayoutCaseSpec(
    name: 'absbottom_small',
    align: 'absbottom',
    alignedWidth: 10,
    alignedHeight: 10,
    referenceWidth: 80,
    referenceHeight: 80,
  ),
  _LayoutCaseSpec(
    name: 'tallest_top',
    align: 'top',
    alignedWidth: 120,
    alignedHeight: 120,
  ),
  _LayoutCaseSpec(
    name: 'tallest_absbottom',
    align: 'absbottom',
    alignedWidth: 120,
    alignedHeight: 120,
  ),
  _LayoutCaseSpec(
    name: 'top_then_absbottom',
    align: 'top',
    alignedWidth: 80,
    alignedHeight: 80,
    referenceAlign: 'absbottom',
    referenceWidth: 120,
    referenceHeight: 120,
  ),
  _LayoutCaseSpec(
    name: 'tall_top_then_absbottom',
    align: 'top',
    alignedWidth: 120,
    alignedHeight: 120,
    referenceAlign: 'absbottom',
    referenceWidth: 80,
    referenceHeight: 80,
  ),
  _LayoutCaseSpec(
    name: 'absbottom_then_tall_top',
    align: 'absbottom',
    alignedWidth: 80,
    alignedHeight: 80,
    referenceAlign: 'top',
    referenceWidth: 120,
    referenceHeight: 120,
  ),
  _LayoutCaseSpec(
    name: 'absbottom_then_top',
    align: 'absbottom',
    alignedWidth: 120,
    alignedHeight: 120,
    referenceAlign: 'top',
    referenceWidth: 80,
    referenceHeight: 80,
  ),
  _LayoutCaseSpec(
    name: 'equal_top_then_absbottom',
    align: 'top',
    alignedWidth: 80,
    alignedHeight: 80,
    referenceAlign: 'absbottom',
    referenceWidth: 80,
    referenceHeight: 80,
  ),
  _LayoutCaseSpec(
    name: 'equal_absbottom_then_top',
    align: 'absbottom',
    alignedWidth: 80,
    alignedHeight: 80,
    referenceAlign: 'top',
    referenceWidth: 80,
    referenceHeight: 80,
  ),
];

Future<void> main(List<String> args) async {
  String outputPath = _defaultOutputPath;
  bool checkOnly = false;

  for (final String arg in args) {
    if (arg == '--check') {
      checkOnly = true;
    } else if (arg.startsWith('--output=')) {
      outputPath = arg.substring('--output='.length);
    } else if (arg == '--help' || arg == '-h') {
      stdout.writeln(
        'Usage: dart run tool/capture_chrome_layout.dart '
        '[--output=<path>] [--check]',
      );
      return;
    } else {
      stderr.writeln('Unknown argument: $arg');
      exitCode = 2;
      return;
    }
  }

  final String? chromePath = _locateChromeExecutable();
  if (chromePath == null) {
    stderr.writeln(
      'Unable to locate Chrome executable. Set CHROME_EXECUTABLE to a '
      'local Chrome or Chromium binary.',
    );
    exitCode = 1;
    return;
  }

  final String chromeVersion = await _readChromeVersion(chromePath);
  final Uint8List ahemBytes = _loadOrSynthesizeAhemFont();
  final String html = _buildProbeHtml(base64Encode(ahemBytes));

  final Directory tempDir = Directory.systemTemp.createTempSync(
    'markdown_engine_chrome_',
  );
  try {
    final File htmlFile = File('${tempDir.path}/inline_image_valign.html');
    htmlFile.writeAsStringSync(html);

    final ProcessResult result = await Process.run(chromePath, <String>[
      '--headless=new',
      '--disable-gpu',
      '--allow-file-access-from-files',
      '--dump-dom',
      Uri.file(htmlFile.path).toString(),
    ]);
    if (result.exitCode != 0) {
      stderr.writeln(
        'Chrome exited with code ${result.exitCode}: ${result.stderr}',
      );
      exitCode = 1;
      return;
    }

    final String dom = result.stdout as String;
    final String? payload = _extractOutJson(dom);
    if (payload == null) {
      stderr.writeln('Failed to extract JSON payload from Chrome DOM output.');
      exitCode = 1;
      return;
    }

    final Map<String, Object?> raw =
        jsonDecode(payload) as Map<String, Object?>;
    final double ahemWidth = (raw['ahemCheckWidth']! as num).toDouble();
    if ((ahemWidth - 100.0).abs() > 0.5) {
      stderr.writeln(
        'Expected 5 Ahem glyphs at 20px to measure 100px wide, '
        'got $ahemWidth px.',
      );
      exitCode = 1;
      return;
    }

    final List<Object?> rawCases = raw['cases']! as List<Object?>;
    final List<Map<String, Object?>> normalizedCases = <Map<String, Object?>>[];
    for (int i = 0; i < _cases.length; i++) {
      final _LayoutCaseSpec spec = _cases[i];
      final Map<String, Object?> measured =
          rawCases[i]! as Map<String, Object?>;
      normalizedCases.add(<String, Object?>{
        'name': spec.name,
        'align': spec.align,
        'alignedWidth': spec.alignedWidth,
        'alignedHeight': spec.alignedHeight,
        'referenceAlign': spec.referenceAlign,
        'referenceWidth': spec.referenceWidth,
        'referenceHeight': spec.referenceHeight,
        'lineTop': _round2((measured['lineTop']! as num).toDouble()),
        'lineBottom': _round2((measured['lineBottom']! as num).toDouble()),
        'baselineY': _round2((measured['baselineY']! as num).toDouble()),
        'alignedImgTop': _round2(
          (measured['alignedImgTop']! as num).toDouble(),
        ),
        'alignedImgBottom': _round2(
          (measured['alignedImgBottom']! as num).toDouble(),
        ),
        'referenceImgTop': measured['referenceImgTop'] == null
            ? null
            : _round2((measured['referenceImgTop']! as num).toDouble()),
        'referenceImgBottom': measured['referenceImgBottom'] == null
            ? null
            : _round2((measured['referenceImgBottom']! as num).toDouble()),
      });
    }

    final Map<String, Object?> document = <String, Object?>{
      'fontFamily': 'Ahem',
      'fontSizePx': 20.0,
      'lineHeight': 1.0,
      'chromeVersion': chromeVersion,
      'cases': normalizedCases,
    };

    const JsonEncoder encoder = JsonEncoder.withIndent('  ');
    final String formatted = '${encoder.convert(document)}\n';
    final File outFile = File(outputPath);

    if (checkOnly) {
      if (!outFile.existsSync()) {
        stderr.writeln('Fixture file not found: $outputPath');
        exitCode = 1;
        return;
      }
      final String existing = outFile.readAsStringSync();
      final Map<String, Object?> existingDoc =
          jsonDecode(existing) as Map<String, Object?>;
      final Object? existingCases = existingDoc['cases'];
      final bool geometryMatches =
          existingDoc['fontFamily'] == 'Ahem' &&
          (existingDoc['fontSizePx'] as num?)?.toDouble() == 20.0 &&
          (existingDoc['lineHeight'] as num?)?.toDouble() == 1.0 &&
          jsonEncode(existingCases) == jsonEncode(normalizedCases);
      if (!geometryMatches) {
        stderr.writeln(
          'Chrome layout measurements differ from $outputPath. '
          'Run `dart run tool/capture_chrome_layout.dart` to update.',
        );
        exitCode = 1;
        return;
      }
      final Object? existingVersion = existingDoc['chromeVersion'];
      if (existingVersion != chromeVersion) {
        stdout.writeln(
          'Verified $outputPath (${normalizedCases.length} cases) '
          '(chrome version differs: $existingVersion vs $chromeVersion).',
        );
        return;
      }
      stdout.writeln(
        'Verified $outputPath against $chromeVersion '
        '(${normalizedCases.length} cases).',
      );
      return;
    }

    outFile.parent.createSync(recursive: true);
    outFile.writeAsStringSync(formatted);
    stdout.writeln(
      'Wrote $outputPath from $chromeVersion (${normalizedCases.length} cases).',
    );
  } finally {
    tempDir.deleteSync(recursive: true);
  }
}

double _round2(double value) => (value * 100.0).round() / 100.0;

String? _locateChromeExecutable() {
  final String? envChrome = Platform.environment['CHROME_EXECUTABLE'];
  if (envChrome != null &&
      envChrome.isNotEmpty &&
      File(envChrome).existsSync()) {
    return envChrome;
  }
  const List<String> candidates = <String>[
    '/Applications/Google Chrome.app/Contents/MacOS/Google Chrome',
    '/Applications/Chromium.app/Contents/MacOS/Chromium',
    '/usr/bin/google-chrome',
    '/usr/bin/google-chrome-stable',
    '/usr/bin/chromium',
    '/usr/bin/chromium-browser',
  ];
  for (final String candidate in candidates) {
    if (File(candidate).existsSync()) {
      return candidate;
    }
  }
  return null;
}

Future<String> _readChromeVersion(String chromePath) async {
  final ProcessResult result = await Process.run(chromePath, <String>[
    '--version',
  ]);
  if (result.exitCode != 0) {
    return 'unknown';
  }
  return (result.stdout as String).trim();
}

String? _extractOutJson(String dom) {
  const String openTag = '<script id="out" type="application/json">';
  const String closeTag = '</script>';
  final int start = dom.indexOf(openTag);
  if (start < 0) {
    return null;
  }
  final int contentStart = start + openTag.length;
  final int end = dom.indexOf(closeTag, contentStart);
  if (end < 0) {
    return null;
  }
  return dom.substring(contentStart, end).trim();
}

String _escapeHtmlAttr(String value) => value
    .replaceAll('&', '&amp;')
    .replaceAll('"', '&quot;')
    .replaceAll('<', '&lt;')
    .replaceAll('>', '&gt;');

String _buildImgTag({
  required String id,
  required String? align,
  required int width,
  required int height,
}) {
  final String alignAttr = align == null
      ? ''
      : ' align="${_escapeHtmlAttr(align)}"';
  return '<img id="$id" src="$_oneByOnePngDataUri" '
      'width="$width" height="$height"$alignAttr>';
}

String _buildProbeHtml(String ahemBase64) {
  final StringBuffer body = StringBuffer();
  body.writeln('<p id="ahem-check"><span id="ahem-span">xxxxx</span></p>');
  for (int i = 0; i < _cases.length; i++) {
    final _LayoutCaseSpec spec = _cases[i];
    final String alignedImg = _buildImgTag(
      id: 'aligned-$i',
      align: spec.align,
      width: spec.alignedWidth,
      height: spec.alignedHeight,
    );
    final String refPart =
        spec.referenceWidth != null && spec.referenceHeight != null
        ? ' ${_buildImgTag(id: 'ref-$i', align: spec.referenceAlign, width: spec.referenceWidth!, height: spec.referenceHeight!)}'
        : '';
    body.writeln(
      '<p id="case-$i" class="probe-line">x $alignedImg$refPart y'
      '<span id="bp-$i" class="baseline-probe"></span></p>',
    );
  }

  return '''<!doctype html>
<html>
<head>
<meta charset="utf-8">
<style>
@font-face {
  font-family: 'Ahem';
  src: url('data:font/ttf;base64,$ahemBase64') format('truetype');
  font-weight: 400;
  font-style: normal;
}
html, body {
  margin: 0;
  padding: 0;
}
p {
  margin: 0;
  padding: 0;
  border: 0;
  font-family: 'Ahem';
  font-size: 20px;
  line-height: 1;
  white-space: nowrap;
}
img {
  border: 0;
  margin: 0;
  padding: 0;
}
.baseline-probe {
  display: inline-block;
  width: 0;
  height: 0;
  vertical-align: baseline;
  overflow: hidden;
}
</style>
</head>
<body>
$body
<script id="out" type="application/json"></script>
<script>
window.addEventListener('load', function () {
  var count = ${_cases.length};
  var ahemWidth = document.getElementById('ahem-span').getBoundingClientRect().width;
  var cases = [];
  for (var i = 0; i < count; i++) {
    var p = document.getElementById('case-' + i);
    var bp = document.getElementById('bp-' + i);
    var aligned = document.getElementById('aligned-' + i);
    var ref = document.getElementById('ref-' + i);
    var pr = p.getBoundingClientRect();
    var br = bp.getBoundingClientRect();
    var ar = aligned.getBoundingClientRect();
    var rr = ref ? ref.getBoundingClientRect() : null;
    cases.push({
      lineTop: 0,
      lineBottom: pr.bottom - pr.top,
      baselineY: br.bottom - pr.top,
      alignedImgTop: ar.top - pr.top,
      alignedImgBottom: ar.bottom - pr.top,
      referenceImgTop: rr ? rr.top - pr.top : null,
      referenceImgBottom: rr ? rr.bottom - pr.top : null
    });
  }
  document.getElementById('out').textContent = JSON.stringify({
    ahemCheckWidth: ahemWidth,
    cases: cases
  });
});
</script>
</body>
</html>
''';
}

Uint8List _loadOrSynthesizeAhemFont() {
  final File? diskFont = _locateAhemFontFile();
  if (diskFont != null) {
    return diskFont.readAsBytesSync();
  }
  return _buildAhemMetricsTtf();
}

File? _locateAhemFontFile() {
  final String? envFont = Platform.environment['AHEM_FONT_PATH'];
  if (envFont != null && envFont.isNotEmpty) {
    final File file = File(envFont);
    if (file.existsSync()) {
      return file;
    }
  }

  File? checkFontsDir(Directory dir) {
    if (!dir.existsSync()) {
      return null;
    }
    for (final String name in const <String>['ahem.ttf', 'Ahem.ttf']) {
      final File candidate = File('${dir.path}/$name');
      if (candidate.existsSync()) {
        return candidate;
      }
    }
    return null;
  }

  final String? flutterRoot = Platform.environment['FLUTTER_ROOT'];
  if (flutterRoot != null && flutterRoot.isNotEmpty) {
    final File? found = checkFontsDir(
      Directory('$flutterRoot/bin/cache/artifacts/material_fonts'),
    );
    if (found != null) {
      return found;
    }
  }

  Directory current = File(Platform.resolvedExecutable).parent;
  for (int i = 0; i < 10; i++) {
    for (final String sub in const <String>[
      'bin/cache/artifacts/material_fonts',
      'cache/artifacts/material_fonts',
      'artifacts/material_fonts',
    ]) {
      final File? found = checkFontsDir(Directory('${current.path}/$sub'));
      if (found != null) {
        return found;
      }
    }
    final Directory parent = current.parent;
    if (parent.path == current.path) {
      break;
    }
    current = parent;
  }

  final String? pathEnv = Platform.environment['PATH'];
  if (pathEnv != null && pathEnv.isNotEmpty) {
    final String sep = Platform.isWindows ? ';' : ':';
    for (final String entry in pathEnv.split(sep)) {
      if (entry.isEmpty) {
        continue;
      }
      final File flutterBin = File(
        '$entry/${Platform.isWindows ? 'flutter.bat' : 'flutter'}',
      );
      if (!flutterBin.existsSync()) {
        continue;
      }
      try {
        final String resolved = flutterBin.resolveSymbolicLinksSync();
        final Directory binDir = File(resolved).parent;
        final File? found = checkFontsDir(
          Directory('${binDir.path}/cache/artifacts/material_fonts'),
        );
        if (found != null) {
          return found;
        }
      } on FileSystemException {
        continue;
      }
    }
  }
  return null;
}

/// Builds a minimal OpenType/TrueType font with Ahem's exact metrics
/// (`unitsPerEm = 1000`, `ascent = 800`, `descent = -200`, `lineGap = 0`,
/// `sxHeight = 800`, `advanceWidth = 1000`) when no `ahem.ttf` file is present
/// on disk.
Uint8List _buildAhemMetricsTtf() {
  final Uint8List os2 = _buildOs2Table();
  final Uint8List cmap = _buildCmapTable();
  final Uint8List glyf = _buildGlyfTable();
  final Uint8List head = _buildHeadTable();
  final Uint8List hhea = _buildHheaTable();
  final Uint8List hmtx = _buildHmtxTable();
  final Uint8List loca = _buildLocaTable(glyf.length);
  final Uint8List maxp = _buildMaxpTable();
  final Uint8List name = _buildNameTable();
  final Uint8List post = _buildPostTable();

  final List<(String, Uint8List)> tables = <(String, Uint8List)>[
    ('OS/2', os2),
    ('cmap', cmap),
    ('glyf', glyf),
    ('head', head),
    ('hhea', hhea),
    ('hmtx', hmtx),
    ('loca', loca),
    ('maxp', maxp),
    ('name', name),
    ('post', post),
  ];

  final int numTables = tables.length;
  final int headerSize = 12 + numTables * 16;
  int totalSize = headerSize;
  final List<int> offsets = <int>[];
  int headOffset = 0;

  for (final (String tag, Uint8List data) in tables) {
    offsets.add(totalSize);
    if (tag == 'head') {
      headOffset = totalSize;
    }
    totalSize += (data.length + 3) & ~3;
  }

  final Uint8List out = Uint8List(totalSize);
  final ByteData view = ByteData.sublistView(out);

  // SFNT offset table (10 tables -> largest pow2 <= 10 is 8, entrySelector 3).
  view
    ..setUint32(0, 0x00010000)
    ..setUint16(4, numTables)
    ..setUint16(6, 128)
    ..setUint16(8, 3)
    ..setUint16(10, numTables * 16 - 128);

  for (int i = 0; i < numTables; i++) {
    final (String tag, Uint8List data) = tables[i];
    final int offset = offsets[i];
    out.setRange(offset, offset + data.length, data);
    final int recordOffset = 12 + i * 16;
    for (int c = 0; c < 4; c++) {
      out[recordOffset + c] = tag.codeUnitAt(c);
    }
    final int paddedLen = (data.length + 3) & ~3;
    view
      ..setUint32(recordOffset + 4, _tableChecksum(out, offset, paddedLen))
      ..setUint32(recordOffset + 8, offset)
      ..setUint32(recordOffset + 12, data.length);
  }

  final int wholeChecksum = _tableChecksum(out, 0, totalSize);
  view.setUint32(headOffset + 8, (0xB1B0AFBA - wholeChecksum) & 0xFFFFFFFF);
  return out;
}

int _tableChecksum(Uint8List bytes, int offset, int paddedLength) {
  final ByteData view = ByteData.sublistView(bytes);
  int sum = 0;
  for (int pos = offset; pos < offset + paddedLength; pos += 4) {
    sum = (sum + view.getUint32(pos)) & 0xFFFFFFFF;
  }
  return sum;
}

Uint8List _buildHeadTable() {
  final Uint8List bytes = Uint8List(54);
  ByteData.sublistView(bytes)
    ..setUint32(0, 0x00010000) // version
    ..setUint32(4, 0x00010000) // fontRevision
    ..setUint32(8, 0) // checkSumAdjustment (filled after assembly)
    ..setUint32(12, 0x5F0F3CF5) // magicNumber
    ..setUint16(16, 0x000B) // flags
    ..setUint16(18, 1000) // unitsPerEm
    ..setInt16(36, 0) // xMin
    ..setInt16(38, -200) // yMin
    ..setInt16(40, 1000) // xMax
    ..setInt16(42, 800) // yMax
    ..setUint16(44, 0) // macStyle
    ..setUint16(46, 8) // lowestRecPPEM
    ..setInt16(48, 2) // fontDirectionHint
    ..setInt16(50, 0) // indexToLocFormat (short)
    ..setInt16(52, 0); // glyphDataFormat
  return bytes;
}

Uint8List _buildHheaTable() {
  final Uint8List bytes = Uint8List(36);
  ByteData.sublistView(bytes)
    ..setUint32(0, 0x00010000) // version
    ..setInt16(4, 800) // ascender
    ..setInt16(6, -200) // descender
    ..setInt16(8, 0) // lineGap
    ..setUint16(10, 1000) // advanceWidthMax
    ..setInt16(12, 0) // minLeftSideBearing
    ..setInt16(14, 0) // minRightSideBearing
    ..setInt16(16, 1000) // xMaxExtent
    ..setInt16(18, 1) // caretSlopeRise
    ..setInt16(20, 0) // caretSlopeRun
    ..setInt16(22, 0) // caretOffset
    ..setInt16(32, 0) // metricDataFormat
    ..setUint16(34, 3); // numberOfHMetrics
  return bytes;
}

Uint8List _buildMaxpTable() {
  final Uint8List bytes = Uint8List(32);
  ByteData.sublistView(bytes)
    ..setUint32(0, 0x00010000) // version 1.0
    ..setUint16(4, 3) // numGlyphs
    ..setUint16(6, 4) // maxPoints
    ..setUint16(8, 1) // maxContours
    ..setUint16(14, 2); // maxZones
  return bytes;
}

Uint8List _buildOs2Table() {
  final Uint8List bytes = Uint8List(96);
  final ByteData view = ByteData.sublistView(bytes)
    ..setUint16(0, 4) // version
    ..setInt16(2, 1000) // xAvgCharWidth
    ..setUint16(4, 400) // usWeightClass
    ..setUint16(6, 5) // usWidthClass
    ..setUint16(8, 0) // fsType
    ..setInt16(10, 650) // ySubscriptXSize
    ..setInt16(12, 600) // ySubscriptYSize
    ..setInt16(14, 0) // ySubscriptXOffset
    ..setInt16(16, 75) // ySubscriptYOffset
    ..setInt16(18, 650) // ySuperscriptXSize
    ..setInt16(20, 600) // ySuperscriptYSize
    ..setInt16(22, 0) // ySuperscriptXOffset
    ..setInt16(24, 350) // ySuperscriptYOffset
    ..setInt16(26, 50) // yStrikeoutSize
    ..setInt16(28, 300) // yStrikeoutPosition
    ..setInt16(30, 0) // sFamilyClass
    ..setUint32(42, 1) // ulUnicodeRange1 (Basic Latin)
    ..setUint16(62, 0x00C0) // fsSelection (REGULAR | USE_TYPO_METRICS)
    ..setUint16(64, 0x0020) // usFirstCharIndex
    ..setUint16(66, 0x007E) // usLastCharIndex
    ..setInt16(68, 800) // sTypoAscender
    ..setInt16(70, -200) // sTypoDescender
    ..setInt16(72, 0) // sTypoLineGap
    ..setUint16(74, 800) // usWinAscent
    ..setUint16(76, 200) // usWinDescent
    ..setUint32(78, 1) // ulCodePageRange1 (Latin 1)
    ..setInt16(86, 800) // sxHeight
    ..setInt16(88, 800) // sCapHeight
    ..setUint16(90, 0) // usDefaultChar
    ..setUint16(92, 0x0020) // usBreakChar
    ..setUint16(94, 0); // usMaxContext
  // achVendID: 'AHEM'
  bytes.setRange(58, 62, 'AHEM'.codeUnits);
  // Keep unused reference silenced while writing sequentially.
  view.getUint16(0);
  return bytes;
}

Uint8List _buildHmtxTable() {
  final Uint8List bytes = Uint8List(12);
  final ByteData view = ByteData.sublistView(bytes);
  for (int i = 0; i < 3; i++) {
    view
      ..setUint16(i * 4, 1000)
      ..setInt16(i * 4 + 2, 0);
  }
  return bytes;
}

Uint8List _buildGlyfTable() {
  // Glyphs 0 (.notdef) and 1 (space) are empty; glyph 2 is a 1000x1000 box
  // spanning x: [0, 1000], y: [-200, 800].
  final Uint8List bytes = Uint8List(34);
  ByteData.sublistView(bytes)
    ..setInt16(0, 1) // numberOfContours
    ..setInt16(2, 0) // xMin
    ..setInt16(4, -200) // yMin
    ..setInt16(6, 1000) // xMax
    ..setInt16(8, 800) // yMax
    ..setUint16(10, 3) // endPtsOfContours[0]
    ..setUint16(12, 0) // instructionLength
    // flags: 4 on-curve points with 16-bit deltas.
    ..setUint8(14, 0x01)
    ..setUint8(15, 0x01)
    ..setUint8(16, 0x01)
    ..setUint8(17, 0x01)
    // x deltas: 0, 0, 1000, 0 -> x = 0, 0, 1000, 1000.
    ..setInt16(18, 0)
    ..setInt16(20, 0)
    ..setInt16(22, 1000)
    ..setInt16(24, 0)
    // y deltas: -200, 1000, 0, -1000 -> y = -200, 800, 800, -200.
    ..setInt16(26, -200)
    ..setInt16(28, 1000)
    ..setInt16(30, 0)
    ..setInt16(32, -1000);
  return bytes;
}

Uint8List _buildLocaTable(int glyfLength) {
  final Uint8List bytes = Uint8List(8);
  ByteData.sublistView(bytes)
    ..setUint16(0, 0)
    ..setUint16(2, 0)
    ..setUint16(4, 0)
    ..setUint16(6, glyfLength ~/ 2);
  return bytes;
}

Uint8List _buildCmapTable() {
  const int printableCount = 0x7E - 0x21 + 1;
  const int subtableLength = 14 + 6 + 2 + 6 + 6 + 6 + printableCount * 2;
  final Uint8List bytes = Uint8List(12 + subtableLength);
  final ByteData view = ByteData.sublistView(bytes)
    // Header: 1 Windows Unicode BMP subtable at offset 12.
    ..setUint16(0, 0)
    ..setUint16(2, 1)
    ..setUint16(4, 3)
    ..setUint16(6, 1)
    ..setUint32(8, 12)
    // Format 4 subtable (3 segments: 0x20, 0x21..0x7E, 0xFFFF).
    ..setUint16(12, 4) // format
    ..setUint16(14, subtableLength)
    ..setUint16(16, 0) // language
    ..setUint16(18, 6) // segCountX2
    ..setUint16(20, 4) // searchRange
    ..setUint16(22, 1) // entrySelector
    ..setUint16(24, 2) // rangeShift
    // endCode
    ..setUint16(26, 0x0020)
    ..setUint16(28, 0x007E)
    ..setUint16(30, 0xFFFF)
    // reservedPad
    ..setUint16(32, 0)
    // startCode
    ..setUint16(34, 0x0020)
    ..setUint16(36, 0x0021)
    ..setUint16(38, 0xFFFF)
    // idDelta
    ..setUint16(40, (1 - 0x0020) & 0xFFFF)
    ..setUint16(42, 0)
    ..setUint16(44, 1)
    // idRangeOffset (segment 1 points 4 bytes ahead to glyphIdArray[0])
    ..setUint16(46, 0)
    ..setUint16(48, 4)
    ..setUint16(50, 0);
  for (int i = 0; i < printableCount; i++) {
    view.setUint16(52 + i * 2, 2);
  }
  return bytes;
}

Uint8List _buildNameTable() {
  const List<(int, String)> records = <(int, String)>[
    (1, 'Ahem'),
    (2, 'Regular'),
    (4, 'Ahem'),
    (6, 'Ahem'),
  ];
  final BytesBuilder strings = BytesBuilder(copy: false);
  final List<(int, int, int)> layout = <(int, int, int)>[];
  for (final (int nameId, String text) in records) {
    final int offset = strings.length;
    for (final int cu in text.codeUnits) {
      strings.add(<int>[(cu >> 8) & 0xFF, cu & 0xFF]);
    }
    layout.add((nameId, strings.length - offset, offset));
  }
  final Uint8List stringBytes = strings.toBytes();
  final int stringOffset = 6 + records.length * 12;
  final Uint8List bytes = Uint8List(stringOffset + stringBytes.length);
  final ByteData view = ByteData.sublistView(bytes)
    ..setUint16(0, 0)
    ..setUint16(2, records.length)
    ..setUint16(4, stringOffset);
  for (int i = 0; i < layout.length; i++) {
    final (int nameId, int len, int offset) = layout[i];
    final int rec = 6 + i * 12;
    view
      ..setUint16(rec, 3) // Windows
      ..setUint16(rec + 2, 1) // Unicode BMP
      ..setUint16(rec + 4, 0x0409) // en-US
      ..setUint16(rec + 6, nameId)
      ..setUint16(rec + 8, len)
      ..setUint16(rec + 10, offset);
  }
  bytes.setRange(stringOffset, bytes.length, stringBytes);
  return bytes;
}

Uint8List _buildPostTable() {
  final Uint8List bytes = Uint8List(32);
  ByteData.sublistView(bytes)
    ..setUint32(0, 0x00030000) // version 3.0
    ..setInt16(8, -100) // underlinePosition
    ..setInt16(10, 50) // underlineThickness
    ..setUint32(12, 1); // isFixedPitch
  return bytes;
}
