import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'src/sha256.dart';

const String _defaultOutputPath =
    'packages/markdown_engine_flutter/test/fixtures/chrome/'
    'inline_image_valign_chrome.json';

const String _footnoteOutputPath =
    'packages/markdown_engine_flutter/test/fixtures/chrome/'
    'footnote_inline_block_chrome.json';

const String _floatOutputPath =
    'packages/markdown_engine_flutter/test/fixtures/chrome/'
    'float_layout_chrome.json';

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

/// The case set the tool measures when `--set` names none: inline image
/// vertical alignment.
const String _valignSetName = 'inline-image-valign';

/// The case set of bullet lists inside footnotes, which GitHub's stylesheet
/// draws as inline blocks.
const String _footnoteSetName = 'footnote-inline-block';

/// The case set of floated images (`img align="left|right"`) and the boxes
/// beside and after them.
const String _floatSetName = 'float-layout';

const List<String> _setNames = <String>[
  _valignSetName,
  _footnoteSetName,
  _floatSetName,
];

Future<void> main(List<String> args) async {
  String setName = _valignSetName;
  String? outputPath;
  bool checkOnly = false;

  for (final String arg in args) {
    if (arg == '--check') {
      checkOnly = true;
    } else if (arg.startsWith('--output=')) {
      outputPath = arg.substring('--output='.length);
    } else if (arg.startsWith('--set=')) {
      setName = arg.substring('--set='.length);
    } else if (arg == '--help' || arg == '-h') {
      stdout.writeln(
        'Usage: dart run tool/capture_chrome_layout.dart '
        '[--set=<${_setNames.join('|')}>] [--output=<path>] [--check]\n'
        'Without --set the $_valignSetName cases are measured.',
      );
      return;
    } else {
      stderr.writeln('Unknown argument: $arg');
      exitCode = 2;
      return;
    }
  }
  if (!_setNames.contains(setName)) {
    stderr.writeln(
      'Unknown case set: $setName (expected one of ${_setNames.join(', ')}).',
    );
    exitCode = 2;
    return;
  }
  final bool footnoteSet = setName == _footnoteSetName;
  final bool floatSet = setName == _floatSetName;
  final String effectiveOutputPath =
      outputPath ??
      (footnoteSet
          ? _footnoteOutputPath
          : floatSet
          ? _floatOutputPath
          : _defaultOutputPath);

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
  final String ahemBase64 = base64Encode(ahemBytes);
  final String html = footnoteSet
      ? _buildFootnoteProbeHtml(ahemBase64)
      : floatSet
      ? _buildFloatProbeHtml(ahemBase64)
      : _buildProbeHtml(ahemBase64);

  final Directory tempDir = Directory.systemTemp.createTempSync(
    'markdown_engine_chrome_',
  );
  try {
    final File htmlFile = File(
      '${tempDir.path}/${setName.replaceAll('-', '_')}.html',
    );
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

    final Map<String, Object?> document = footnoteSet
        ? _footnoteDocument(raw, chromeVersion)
        : floatSet
        ? _floatDocument(raw, chromeVersion)
        : _valignDocument(raw, chromeVersion);
    final int caseCount = (document['cases']! as List<Object?>).length;

    const JsonEncoder encoder = JsonEncoder.withIndent('  ');
    final String formatted = '${encoder.convert(document)}\n';
    final File outFile = File(effectiveOutputPath);

    if (checkOnly) {
      if (!outFile.existsSync()) {
        stderr.writeln('Fixture file not found: $effectiveOutputPath');
        exitCode = 1;
        return;
      }
      final String existing = outFile.readAsStringSync();
      final Map<String, Object?> existingDoc =
          jsonDecode(existing) as Map<String, Object?>;
      if (!_sameMeasurements(existingDoc, document)) {
        stderr.writeln(
          'Chrome layout measurements differ from $effectiveOutputPath. '
          'Run `dart run tool/capture_chrome_layout.dart'
          '${setName == _valignSetName ? '' : ' --set=$setName'}` to update.',
        );
        exitCode = 1;
        return;
      }
      final Object? existingVersion = existingDoc['chromeVersion'];
      if (existingVersion != chromeVersion) {
        stdout.writeln(
          'Verified $effectiveOutputPath ($caseCount cases) '
          '(chrome version differs: $existingVersion vs $chromeVersion).',
        );
        return;
      }
      stdout.writeln(
        'Verified $effectiveOutputPath against $chromeVersion '
        '($caseCount cases).',
      );
      return;
    }

    outFile.parent.createSync(recursive: true);
    outFile.writeAsStringSync(formatted);
    stdout.writeln(
      'Wrote $effectiveOutputPath from $chromeVersion ($caseCount cases).',
    );
  } finally {
    tempDir.deleteSync(recursive: true);
  }
}

/// Whether [existing] and [measured] hold the same measurements: every
/// entry but the Chrome version that recorded them.
bool _sameMeasurements(
  Map<String, Object?> existing,
  Map<String, Object?> measured,
) {
  final Set<String> keys = <String>{...existing.keys, ...measured.keys}
    ..remove('chromeVersion');
  for (final String key in keys) {
    if (jsonEncode(existing[key]) != jsonEncode(measured[key])) {
      return false;
    }
  }
  return true;
}

Map<String, Object?> _valignDocument(
  Map<String, Object?> raw,
  String chromeVersion,
) {
  final List<Object?> rawCases = raw['cases']! as List<Object?>;
  final List<Map<String, Object?>> normalizedCases = <Map<String, Object?>>[];
  for (int i = 0; i < _cases.length; i++) {
    final _LayoutCaseSpec spec = _cases[i];
    final Map<String, Object?> measured = rawCases[i]! as Map<String, Object?>;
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
      'alignedImgTop': _round2((measured['alignedImgTop']! as num).toDouble()),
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
  return <String, Object?>{
    'fontFamily': 'Ahem',
    'fontSizePx': 20.0,
    'lineHeight': 1.0,
    'chromeVersion': chromeVersion,
    'cases': normalizedCases,
  };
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

/// One footnote of the [_footnoteSetName] set: the Markdown a test renders,
/// GitHub's markup for its definition, and the elements measured in it.
final class _FootnoteCaseSpec {
  const _FootnoteCaseSpec({
    required this.name,
    required this.markdown,
    required this.definitionHtml,
    required this.boxes,
    required this.texts,
  });

  final String name;

  /// The document a test renders: a paragraph citing the note, then the
  /// note's definition.
  final String markdown;

  /// GitHub's markup for the definition: the `li` of the footnote section's
  /// ordered list, as cmark-gfm writes it. `{id:<name>}` stands for the
  /// `id` attribute that names a measured element.
  final String definitionHtml;

  /// The elements whose border boxes are measured, by name.
  final List<String> boxes;

  /// The elements whose first text node's glyphs are measured, by name.
  final List<String> texts;
}

const List<_FootnoteCaseSpec> _footnoteCases = <_FootnoteCaseSpec>[
  _FootnoteCaseSpec(
    name: 'nested_and_adjacent',
    markdown: 'Ref[^1]\n\n[^1]: - a\n      - b\n\n    * c\n',
    definitionHtml:
        '<li {id:definition}>\n'
        '<ul {id:outerList}>\n'
        '<li {id:itemA}>a\n'
        '<ul {id:nestedList}>\n'
        '<li {id:itemB}>b</li>\n'
        '</ul>\n'
        '</li>\n'
        '</ul>\n'
        '<ul {id:adjacentList}>\n'
        '<li {id:itemC}>c</li>\n'
        '</ul>\n'
        '<a href="#fnref-1" data-footnote-backref="" '
        'class="data-footnote-backref" {id:backLink}>↩</a>\n'
        '</li>',
    boxes: <String>[
      'definition',
      'outerList',
      'itemA',
      'nestedList',
      'itemB',
      'adjacentList',
      'itemC',
      'backLink',
    ],
    texts: <String>['itemA', 'itemB', 'itemC'],
  ),
  _FootnoteCaseSpec(
    name: 'two_items',
    markdown: 'Ref[^1]\n\n[^1]: - a\n    - b\n',
    definitionHtml:
        '<li {id:definition}>\n'
        '<ul {id:list}>\n'
        '<li {id:itemA}>a</li>\n'
        '<li {id:itemB}>b</li>\n'
        '</ul>\n'
        '<a href="#fnref-1" data-footnote-backref="" '
        'class="data-footnote-backref" {id:backLink}>\u21A9</a>\n'
        '</li>',
    boxes: <String>['definition', 'list', 'itemA', 'itemB', 'backLink'],
    texts: <String>['itemA', 'itemB'],
  ),
  _FootnoteCaseSpec(
    name: 'quote_holding_list',
    markdown: 'Ref[^1]\n\n[^1]: > - q\n',
    definitionHtml:
        '<li {id:definition}>\n'
        '<blockquote {id:quote}>\n'
        '<ul {id:list}>\n'
        '<li {id:item}>q</li>\n'
        '</ul>\n'
        '</blockquote>\n'
        '<a href="#fnref-1" data-footnote-backref="" '
        'class="data-footnote-backref" {id:backLink}>↩</a>\n'
        '</li>',
    boxes: <String>['definition', 'quote', 'list', 'item', 'backLink'],
    texts: <String>['item'],
  ),
  _FootnoteCaseSpec(
    name: 'wrapping_item',
    markdown:
        'Ref[^1]\n\n[^1]: - a long item text that is wide enough to need '
        'most of the column width here ok more words to wrap wrap wrap\n',
    definitionHtml:
        '<li {id:definition}>\n'
        '<ul {id:list}>\n'
        '<li {id:item}>a long item text that is wide enough to need most of '
        'the column width here ok more words to wrap wrap wrap</li>\n'
        '</ul>\n'
        '<a href="#fnref-1" data-footnote-backref="" '
        'class="data-footnote-backref" {id:backLink}>↩</a>\n'
        '</li>',
    boxes: <String>['definition', 'list', 'item', 'backLink'],
    texts: <String>['item'],
  ),
];

/// The github-markdown-css 5.8.1 rules the footnote cases read, verbatim:
/// the size variable they use, list and quote spacing, and the footnote
/// rules that make a bullet list in a footnote an inline block. The fixture
/// records the SHA-256 of this text, so a change to it shows in the fixture.
const String _footnoteStylesheetRules = '''
.markdown-body {
  --base-size-16: 1rem;
}

.markdown-body blockquote {
  margin: 0;
  padding: 0 1em;
  color: var(--fgColor-muted);
  border-left: .25em solid var(--borderColor-default);
}

.markdown-body ul,
.markdown-body ol {
  margin-top: 0;
  margin-bottom: 0;
  padding-left: 2em;
}

.markdown-body p,
.markdown-body blockquote,
.markdown-body ul,
.markdown-body ol,
.markdown-body dl,
.markdown-body table,
.markdown-body pre,
.markdown-body details {
  margin-top: 0;
  margin-bottom: var(--base-size-16);
}

.markdown-body blockquote>:first-child {
  margin-top: 0;
}

.markdown-body blockquote>:last-child {
  margin-bottom: 0;
}

.markdown-body ul ul,
.markdown-body ul ol,
.markdown-body ol ol,
.markdown-body ol ul {
  margin-top: 0;
  margin-bottom: 0;
}

.markdown-body li>p {
  margin-top: var(--base-size-16);
}

.markdown-body li+li {
  margin-top: .25em;
}

.markdown-body .footnotes {
  font-size: 12px;
  color: var(--fgColor-muted);
  border-top: 1px solid var(--borderColor-default);
}

.markdown-body .footnotes ol {
  padding-left: var(--base-size-16);
}

.markdown-body .footnotes ol ul {
  display: inline-block;
  padding-left: var(--base-size-16);
  margin-top: var(--base-size-16);
}

.markdown-body .footnotes li {
  position: relative;
}

.markdown-body .footnotes .data-footnote-backref g-emoji {
  font-family: monospace;
}
''';

/// The body text size, footnote text size, line height and column width of
/// the footnote cases; a test renders the same Markdown with these values.
const double _footnoteBodyFontSize = 16.0;
const double _footnoteFontSize = 12.0;
const double _footnoteLineHeight = 1.55;
const double _footnoteColumnWidth = 600.0;

String _footnoteDefinitionHtml(int caseIndex, _FootnoteCaseSpec spec) =>
    spec.definitionHtml.replaceAllMapped(
      RegExp(r'\{id:(\w+)\}'),
      (Match m) => 'id="c$caseIndex-${m[1]}"',
    );

String _buildFootnoteProbeHtml(String ahemBase64) {
  final StringBuffer body = StringBuffer();
  body.writeln('<p id="ahem-check"><span id="ahem-span">xxxxx</span></p>');
  for (int i = 0; i < _footnoteCases.length; i++) {
    // GitHub's section also holds a visually hidden heading, positioned out
    // of flow, which is left out.
    body
      ..writeln('<article class="markdown-body">')
      ..writeln(
        '<section data-footnotes="" class="footnotes" id="sec-$i">'
        '<ol dir="auto">',
      )
      ..writeln(_footnoteDefinitionHtml(i, _footnoteCases[i]))
      ..writeln('</ol>')
      ..writeln('</section>')
      ..writeln('</article>');
  }
  final String casesJson = jsonEncode(<Object?>[
    for (final _FootnoteCaseSpec spec in _footnoteCases)
      <String, Object?>{'boxes': spec.boxes, 'texts': spec.texts},
  ]);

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
html {
  font-size: ${_footnoteBodyFontSize}px;
}
html, body {
  margin: 0;
  padding: 0;
}
#ahem-check {
  margin: 0;
  font-family: 'Ahem';
  font-size: 20px;
  line-height: 1;
  white-space: nowrap;
}
.markdown-body {
  font-family: 'Ahem';
  font-size: ${_footnoteBodyFontSize}px;
  line-height: $_footnoteLineHeight;
  width: ${_footnoteColumnWidth}px;
  margin: 0 0 40px;
  padding: 0;
}
$_footnoteStylesheetRules</style>
</head>
<body>
$body
<script id="out" type="application/json"></script>
<script>
window.addEventListener('load', function () {
  var specs = $casesJson;
  var ahemWidth = document.getElementById('ahem-span').getBoundingClientRect().width;
  var cases = [];
  for (var i = 0; i < specs.length; i++) {
    var sec = document.getElementById('sec-' + i).getBoundingClientRect();
    var rel = function (r) {
      return [r.left - sec.left, r.top - sec.top, r.width, r.height];
    };
    var boxes = {};
    for (var b = 0; b < specs[i].boxes.length; b++) {
      var name = specs[i].boxes[b];
      boxes[name] = rel(
        document.getElementById('c' + i + '-' + name).getBoundingClientRect()
      );
    }
    var texts = {};
    for (var t = 0; t < specs[i].texts.length; t++) {
      var textName = specs[i].texts[t];
      var node = document.getElementById('c' + i + '-' + textName).firstChild;
      var range = document.createRange();
      range.setStart(node, 0);
      range.setEnd(node, node.data.replace(/\\s+\$/, '').length);
      texts[textName] = rel(range.getBoundingClientRect());
    }
    cases.push({boxes: boxes, texts: texts});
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

List<double> _roundedRect(Object? raw) => <double>[
  for (final Object? v in raw! as List<Object?>)
    _round2((v! as num).toDouble()),
];

Map<String, Object?> _footnoteDocument(
  Map<String, Object?> raw,
  String chromeVersion,
) {
  final List<Object?> rawCases = raw['cases']! as List<Object?>;
  return <String, Object?>{
    'fontFamily': 'Ahem',
    'bodyFontSizePx': _footnoteBodyFontSize,
    'footnoteFontSizePx': _footnoteFontSize,
    'lineHeight': _footnoteLineHeight,
    'columnWidthPx': _footnoteColumnWidth,
    'stylesheet': 'github-markdown-css 5.8.1',
    'stylesheetRulesSha256': sha256Utf8(_footnoteStylesheetRules),
    'chromeVersion': chromeVersion,
    'cases': <Map<String, Object?>>[
      for (int i = 0; i < _footnoteCases.length; i++)
        <String, Object?>{
          'name': _footnoteCases[i].name,
          'markdown': _footnoteCases[i].markdown,
          'boxes': <String, Object?>{
            for (final MapEntry<String, Object?> e
                in ((rawCases[i]! as Map<String, Object?>)['boxes']!
                        as Map<String, Object?>)
                    .entries)
              e.key: _roundedRect(e.value),
          },
          'texts': <String, Object?>{
            for (final MapEntry<String, Object?> e
                in ((rawCases[i]! as Map<String, Object?>)['texts']!
                        as Map<String, Object?>)
                    .entries)
              e.key: _roundedRect(e.value),
          },
        },
    ],
  };
}

/// One document of the [_floatSetName] set: the Markdown a test renders,
/// GitHub's markup for it, and what is measured in it.
final class _FloatCaseSpec {
  const _FloatCaseSpec({
    required this.name,
    required this.markdown,
    required this.html,
    this.columnWidth = _floatColumnWidth,
    this.images = const <String>[],
    this.boxes = const <String>[],
    this.lines = const <String>[],
    this.glyphs = const <String, (String, int)>{},
  });

  final String name;

  /// The document a test renders.
  final String markdown;

  /// GitHub's markup for [markdown]. `{id:<name>}` stands for the `id`
  /// attribute that names a measured element, and
  /// `{img:<name>,<align>,<width>,<height>}` for an image as GitHub writes
  /// it, with that `id`.
  final String html;

  /// The width of the document's content box.
  final double columnWidth;

  /// The floated images whose content boxes (the image without its
  /// padding) are measured, by name.
  final List<String> images;

  /// The elements whose border boxes are measured, by name.
  final List<String> boxes;

  /// The elements whose line boxes are measured, by name: for each line,
  /// the left edge of its leftmost glyph, the top of its glyphs and the
  /// right edge of its rightmost glyph.
  final List<String> lines;

  /// Single glyphs measured, by name: the element and the index of the
  /// glyph in its text content.
  final Map<String, (String, int)> glyphs;
}

const List<_FloatCaseSpec> _floatCases = <_FloatCaseSpec>[
  _FloatCaseSpec(
    name: 'a_paragraph_then_blocks',
    markdown:
        '<img align="left" width="100" height="120" src="a.png">First '
        'paragraph text that is short.\n\nSecond paragraph.\n\n'
        '- List item one\n\n> Quote text\n\n```\ncode\n```\n\nAfter.\n',
    html:
        '<p dir="auto" {id:host}>{img:float,left,100,120}First paragraph '
        'text that is short.</p>\n'
        '<p dir="auto" {id:second}>Second paragraph.</p>\n'
        '<ul dir="auto" {id:list}>\n<li {id:item}>List item one</li>\n</ul>\n'
        '<blockquote {id:quote}>\n<p dir="auto" {id:quoteText}>Quote text</p>\n'
        '</blockquote>\n'
        '<div class="snippet-clipboard-content notranslate position-relative '
        'overflow-auto"><pre class="notranslate" {id:code}><code {id:codeText}>'
        'code\n</code></pre></div>\n'
        '<p dir="auto" {id:after}>After.</p>',
    images: <String>['float'],
    boxes: <String>['host', 'list', 'quote', 'code'],
    lines: <String>['host', 'second', 'item', 'quoteText', 'codeText', 'after'],
  ),
  _FloatCaseSpec(
    name: 'b_boxes_after_float',
    markdown:
        '<img align="left" width="100" height="120" src="a.png">Text.\n\n'
        '| H |\n| --- |\n| cell one two three |\n\n---\n\n## Heading\n\n'
        'After heading.\n',
    html:
        '<p dir="auto" {id:host}>{img:float,left,100,120}Text.</p>\n'
        '<markdown-accessiblity-table><table {id:table}>\n<thead>\n<tr>\n'
        '<th>H</th>\n</tr>\n</thead>\n<tbody>\n<tr>\n'
        '<td {id:cell}>cell one two three</td>\n</tr>\n</tbody>\n</table>'
        '</markdown-accessiblity-table>\n'
        '<hr {id:rule}>\n'
        '<div class="markdown-heading" dir="auto"><h2 class="heading-element" '
        '{id:heading}>Heading</h2></div>\n'
        '<p dir="auto" {id:after}>After heading.</p>',
    images: <String>['float'],
    boxes: <String>['table', 'rule', 'heading'],
    lines: <String>['host', 'cell', 'heading', 'after'],
  ),
  _FloatCaseSpec(
    name: 'c_float_wider_than_column',
    markdown:
        '<img align="right" width="400" height="60" src="a.png">Narrow text '
        'here.\n\nNext.\n',
    html:
        '<p dir="auto" {id:host}>{img:float,right,400,60}Narrow text here.'
        '</p>\n<p dir="auto" {id:next}>Next.</p>',
    columnWidth: 300,
    images: <String>['float'],
    lines: <String>['host', 'next'],
  ),
  _FloatCaseSpec(
    name: 'd_rtl_paragraph_left_float',
    markdown:
        '<img align="left" width="100" height="40" src="a.png">של'
        'ום עולם\n',
    html:
        '<p dir="auto" {id:host}>{img:float,left,100,40}שלו'
        'ם עולם</p>',
    images: <String>['float'],
    boxes: <String>['host'],
    lines: <String>['host'],
  ),
  _FloatCaseSpec(
    name: 'd_mid_line_anchor',
    markdown:
        'xxxx xxxx xxxx xxxx xxxx xxxx xxx <img align="right" width="100" '
        'height="40" src="a.png"> yyy yyy yyy yyy yyy yyy yyy yyy yyy yyy '
        'yyy yyy yyy yyy yyy yyy\n',
    html:
        '<p dir="auto" {id:host}>xxxx xxxx xxxx xxxx xxxx xxxx xxx '
        '{img:float,right,100,40} yyy yyy yyy yyy yyy yyy yyy yyy yyy yyy '
        'yyy yyy yyy yyy yyy yyy</p>',
    images: <String>['float'],
    lines: <String>['host'],
  ),
  _FloatCaseSpec(
    name: 'e_tight_item_start',
    markdown:
        '- <img align="left" width="100" height="120" src="a.png">Item A\n'
        '- Item B\n\nAfter list.\n',
    html:
        '<ul dir="auto">\n<li {id:itemA}>{img:float,left,100,120}Item A</li>\n'
        '<li {id:itemB}>Item B</li>\n</ul>\n'
        '<p dir="auto" {id:after}>After list.</p>',
    images: <String>['float'],
    boxes: <String>['itemA', 'itemB'],
    lines: <String>['itemA', 'itemB', 'after'],
  ),
  _FloatCaseSpec(
    name: 'g_three_floats',
    markdown:
        '<img align="left" width="100" height="40" src="a.png">'
        '<img align="left" width="100" height="60" src="b.png">'
        '<img align="right" width="100" height="80" src="c.png">Three '
        'floats.\n',
    html:
        '<p dir="auto" {id:host}>{img:first,left,100,40}'
        '{img:second,left,100,60}{img:third,right,100,80}Three floats.</p>',
    images: <String>['first', 'second', 'third'],
    lines: <String>['host'],
  ),
  _FloatCaseSpec(
    name: 'h_root_float_block',
    markdown:
        '<img align="right" width="100" height="120" src="a.png">\n\n'
        'Text beside the root float that is long enough to wrap onto more '
        'than one line here.\n',
    html:
        '<p dir="auto" {id:root}><a target="_blank" rel="noopener noreferrer" '
        'href="a.png">{img:float,right,100,120}</a></p>\n'
        '<p dir="auto" {id:text}>Text beside the root float that is long '
        'enough to wrap onto more than one line here.</p>',
    images: <String>['float'],
    boxes: <String>['root', 'text'],
    lines: <String>['text'],
  ),
  _FloatCaseSpec(
    name: 'heading_beside_float',
    markdown:
        '<img align="left" width="100" height="120" src="a.png">Intro.\n\n'
        '## Heading\n\nAfter.\n',
    html:
        '<p dir="auto" {id:host}>{img:float,left,100,120}Intro.</p>\n'
        '<div class="markdown-heading" dir="auto"><h2 class="heading-element" '
        '{id:heading}>Heading</h2></div>\n'
        '<p dir="auto" {id:after}>After.</p>',
    images: <String>['float'],
    boxes: <String>['heading'],
    lines: <String>['host', 'heading', 'after'],
  ),
  _FloatCaseSpec(
    name: 'heading_holds_float',
    markdown:
        '## <img align="right" width="100" height="40" src="a.png">Heading '
        'text\n\nAfter.\n',
    html:
        '<div class="markdown-heading" dir="auto"><h2 class="heading-element" '
        '{id:heading}>{img:float,right,100,40}Heading text</h2></div>\n'
        '<p dir="auto" {id:after}>After.</p>',
    images: <String>['float'],
    boxes: <String>['heading'],
    lines: <String>['heading', 'after'],
  ),
  _FloatCaseSpec(
    name: 'list_beside_float',
    markdown:
        '<img align="left" width="100" height="120" src="a.png">Intro.\n\n'
        '- one\n- two\n',
    html:
        '<p dir="auto" {id:host}>{img:float,left,100,120}Intro.</p>\n'
        '<ul dir="auto">\n<li {id:one}>one</li>\n<li {id:two}>two</li>\n</ul>',
    images: <String>['float'],
    boxes: <String>['one', 'two'],
    lines: <String>['host', 'one', 'two'],
  ),
  _FloatCaseSpec(
    name: 'tall_alert_beside_short_float',
    markdown:
        '<img align="left" width="100" height="40" src="a.png">Before.\n\n'
        '> [!NOTE]\n> Alert body text long enough to wrap onto several lines '
        'beside and below the float here.\n',
    html:
        '<p dir="auto" {id:host}>{img:float,left,100,40}Before.</p>\n'
        '<div class="markdown-alert markdown-alert-note" dir="auto" '
        '{id:alert}><p class="markdown-alert-title" dir="auto" {id:title}>'
        '<svg class="octicon octicon-info mr-2" viewBox="0 0 16 16" '
        'version="1.1" width="16" height="16" aria-hidden="true"></svg>Note'
        '</p><p dir="auto" {id:body}>Alert body text long enough to wrap onto '
        'several lines beside and below the float here.</p>\n</div>',
    images: <String>['float'],
    boxes: <String>['alert'],
    lines: <String>['host', 'title', 'body'],
  ),
  _FloatCaseSpec(
    name: 'float_in_open_details',
    markdown:
        '<details open>\n<summary>Summary</summary>\n\n'
        '<img align="left" width="100" height="120" src="a.png">Inside.\n\n'
        '</details>\n\nAfter details text that wraps beside the float.\n',
    html:
        '<details open="" {id:details}>\n<summary {id:summary}>Summary'
        '</summary>\n<p dir="auto" {id:inside}>{img:float,left,100,120}'
        'Inside.</p>\n</details>\n'
        '<p dir="auto" {id:after}>After details text that wraps beside the '
        'float.</p>',
    images: <String>['float'],
    boxes: <String>['details'],
    lines: <String>['inside', 'after'],
  ),
  _FloatCaseSpec(
    name: 'quote_one_paragraph_after_float',
    markdown:
        '<img align="left" width="100" height="120" src="a.png">Before.\n\n'
        '> Quote text long enough to wrap beside and then below the float '
        'here ok.\n',
    html:
        '<p dir="auto" {id:host}>{img:float,left,100,120}Before.</p>\n'
        '<blockquote {id:quote}>\n<p dir="auto" {id:text}>Quote text long '
        'enough to wrap beside and then below the float here ok.</p>\n'
        '</blockquote>',
    images: <String>['float'],
    boxes: <String>['quote'],
    lines: <String>['host', 'text'],
  ),
  _FloatCaseSpec(
    name: 'quote_two_paragraphs_after_float',
    markdown:
        '<img align="left" width="100" height="120" src="a.png">Before.\n\n'
        '> First quote paragraph.\n>\n> Second quote paragraph that wraps '
        'below the float.\n',
    html:
        '<p dir="auto" {id:host}>{img:float,left,100,120}Before.</p>\n'
        '<blockquote {id:quote}>\n<p dir="auto" {id:first}>First quote '
        'paragraph.</p>\n<p dir="auto" {id:second}>Second quote paragraph '
        'that wraps below the float.</p>\n</blockquote>',
    images: <String>['float'],
    boxes: <String>['quote'],
    lines: <String>['host', 'first', 'second'],
  ),
  _FloatCaseSpec(
    name: 'definition_list_after_float',
    markdown:
        '<img align="left" width="100" height="120" src="a.png">Before.\n\n'
        '<dl>\n<dt>Term</dt>\n<dd>Definition text.</dd>\n</dl>\n',
    html:
        '<p dir="auto" {id:host}>{img:float,left,100,120}Before.</p>\n'
        '<dl>\n<dt {id:term}>Term</dt>\n<dd {id:definition}>Definition text.'
        '</dd>\n</dl>',
    images: <String>['float'],
    boxes: <String>['term', 'definition'],
    lines: <String>['host', 'term', 'definition'],
  ),
  _FloatCaseSpec(
    name: 'footnote_definition_float',
    markdown:
        'Ref[^1]\n\n[^1]: <img align="left" width="40" height="40" '
        'src="a.png">\n',
    html:
        '<p dir="auto">Ref<sup><a href="#user-content-fn-1" '
        'id="user-content-fnref-1" data-footnote-ref="">1</a></sup></p>\n'
        '<section data-footnotes="" class="footnotes" {id:section}>'
        '<ol dir="auto">\n<li id="user-content-fn-1">\n'
        '<p dir="auto" {id:note}>{img:float,left,40,40} <a '
        'href="#user-content-fnref-1" data-footnote-backref="" '
        'class="data-footnote-backref" {id:backLink}>↩</a></p>\n</li>\n'
        '</ol>\n</section>',
    images: <String>['float'],
    boxes: <String>['section', 'note', 'backLink'],
  ),
  _FloatCaseSpec(
    name: 'aligned_block_after_float',
    markdown:
        '<img align="left" width="100" height="120" src="a.png">Before.\n\n'
        '<div align="center">\n\nCentered text.\n\n</div>\n',
    html:
        '<p dir="auto" {id:host}>{img:float,left,100,120}Before.</p>\n'
        '<div align="center" dir="auto" {id:block}>\n<p dir="auto" '
        '{id:text}>Centered text.</p>\n</div>',
    images: <String>['float'],
    boxes: <String>['block'],
    lines: <String>['host', 'text'],
  ),
  _FloatCaseSpec(
    name: 'code_tabs_beside_float',
    markdown:
        '<img align="left" width="100" height="40" src="a.png">`a\tb` and '
        '`abcdefghi\tz`\n',
    html:
        '<p dir="auto" {id:host}>{img:float,left,100,40}<code {id:short}>a\tb'
        '</code> and <code {id:long}>abcdefghi\tz</code></p>',
    images: <String>['float'],
    boxes: <String>['short', 'long'],
    lines: <String>['host'],
    glyphs: <String, (String, int)>{
      'shortA': ('short', 0),
      'shortB': ('short', 2),
      'longA': ('long', 0),
      'longZ': ('long', 10),
    },
  ),
];

/// The github-markdown-css 5.8.1 rules the float cases read, verbatim: the
/// size variables they use, the floated image's padding, and the margins and
/// paddings of the blocks beside and after a float. The fixture records the
/// SHA-256 of this text, so a change to it shows in the fixture.
const String _floatStylesheetRules = '''
.markdown-body {
  --base-size-16: 1rem;
  --base-size-24: 1.5rem;
  --base-size-4: 0.25rem;
  --base-size-40: 2.5rem;
  --base-size-8: 0.5rem;
}

.markdown-body {
  margin: 0;
  font-size: 16px;
  line-height: 1.5;
  word-wrap: break-word;
}

.markdown-body details,
.markdown-body figcaption,
.markdown-body figure {
  display: block;
}

.markdown-body summary {
  display: list-item;
}

.markdown-body img {
  border-style: none;
  max-width: 100%;
  box-sizing: content-box;
}

.markdown-body hr {
  box-sizing: content-box;
  overflow: hidden;
  background: rgba(0,0,0,0);
  border-bottom: 1px solid var(--borderColor-muted);
  height: .25em;
  padding: 0;
  margin: var(--base-size-24) 0;
  background-color: var(--borderColor-default);
  border: 0;
}

.markdown-body hr::before {
  display: table;
  content: "";
}

.markdown-body hr::after {
  display: table;
  clear: both;
  content: "";
}

.markdown-body table {
  border-spacing: 0;
  border-collapse: collapse;
  display: block;
  width: max-content;
  max-width: 100%;
  overflow: auto;
  font-variant: tabular-nums;
}

.markdown-body td,
.markdown-body th {
  padding: 0;
}

.markdown-body h1,
.markdown-body h2,
.markdown-body h3,
.markdown-body h4,
.markdown-body h5,
.markdown-body h6 {
  margin-top: var(--base-size-24);
  margin-bottom: var(--base-size-16);
  font-weight: var(--base-text-weight-semibold, 600);
  line-height: 1.25;
}

.markdown-body h2 {
  font-weight: var(--base-text-weight-semibold, 600);
  padding-bottom: .3em;
  font-size: 1.5em;
  border-bottom: 1px solid var(--borderColor-muted);
}

.markdown-body p {
  margin-top: 0;
  margin-bottom: 10px;
}

.markdown-body blockquote {
  margin: 0;
  padding: 0 1em;
  color: var(--fgColor-muted);
  border-left: .25em solid var(--borderColor-default);
}

.markdown-body ul,
.markdown-body ol {
  margin-top: 0;
  margin-bottom: 0;
  padding-left: 2em;
}

.markdown-body .octicon {
  display: inline-block;
  overflow: visible !important;
  vertical-align: text-bottom;
  fill: currentColor;
}

.markdown-body .mr-2 {
  margin-right: var(--base-size-8, 8px) !important;
}

.markdown-body::before {
  display: table;
  content: "";
}

.markdown-body::after {
  display: table;
  clear: both;
  content: "";
}

.markdown-body>*:first-child {
  margin-top: 0 !important;
}

.markdown-body>*:last-child {
  margin-bottom: 0 !important;
}

.markdown-body p,
.markdown-body blockquote,
.markdown-body ul,
.markdown-body ol,
.markdown-body dl,
.markdown-body table,
.markdown-body pre,
.markdown-body details {
  margin-top: 0;
  margin-bottom: var(--base-size-16);
}

.markdown-body blockquote>:first-child {
  margin-top: 0;
}

.markdown-body blockquote>:last-child {
  margin-bottom: 0;
}

.markdown-body ul ul,
.markdown-body ul ol,
.markdown-body ol ol,
.markdown-body ol ul {
  margin-top: 0;
  margin-bottom: 0;
}

.markdown-body li>p {
  margin-top: var(--base-size-16);
}

.markdown-body li+li {
  margin-top: .25em;
}

.markdown-body dl {
  padding: 0;
}

.markdown-body dl dt {
  padding: 0;
  margin-top: var(--base-size-16);
  font-size: 1em;
  font-style: italic;
  font-weight: var(--base-text-weight-semibold, 600);
}

.markdown-body dl dd {
  padding: 0 var(--base-size-16);
  margin-bottom: var(--base-size-16);
}

.markdown-body table th {
  font-weight: var(--base-text-weight-semibold, 600);
}

.markdown-body table th,
.markdown-body table td {
  padding: 6px 13px;
  border: 1px solid var(--borderColor-default);
}

.markdown-body table td>:last-child {
  margin-bottom: 0;
}

.markdown-body img[align=right] {
  padding-left: 20px;
}

.markdown-body img[align=left] {
  padding-right: 20px;
}

.markdown-body code,
.markdown-body tt {
  padding: .2em .4em;
  margin: 0;
  font-size: 85%;
  white-space: break-spaces;
  background-color: var(--bgColor-neutral-muted);
  border-radius: 6px;
}

.markdown-body pre code {
  font-size: 100%;
}

.markdown-body pre>code {
  padding: 0;
  margin: 0;
  word-break: normal;
  white-space: pre;
  background: rgba(0,0,0,0);
  border: 0;
}

.markdown-body .highlight pre,
.markdown-body pre {
  padding: var(--base-size-16);
  overflow: auto;
  font-size: 85%;
  line-height: 1.45;
  color: var(--fgColor-default);
  background-color: var(--bgColor-muted);
  border-radius: 6px;
}

.markdown-body pre code,
.markdown-body pre tt {
  display: inline;
  padding: 0;
  margin: 0;
  overflow: visible;
  line-height: inherit;
  word-wrap: normal;
  background-color: rgba(0,0,0,0);
  border: 0;
}

.markdown-body .footnotes {
  font-size: 12px;
  color: var(--fgColor-muted);
  border-top: 1px solid var(--borderColor-default);
}

.markdown-body .footnotes ol {
  padding-left: var(--base-size-16);
}

.markdown-body .footnotes li {
  position: relative;
}

.markdown-body .markdown-alert {
  padding: var(--base-size-8) var(--base-size-16);
  margin-bottom: var(--base-size-16);
  color: inherit;
  border-left: .25em solid var(--borderColor-default);
}

.markdown-body .markdown-alert>:first-child {
  margin-top: 0;
}

.markdown-body .markdown-alert>:last-child {
  margin-bottom: 0;
}

.markdown-body .markdown-alert .markdown-alert-title {
  display: flex;
  font-weight: var(--base-text-weight-medium, 500);
  align-items: center;
  line-height: 1;
}
''';

/// The body text size and column width of the float cases; a test renders
/// the same Markdown with these values and the stylesheet's line height.
const double _floatBodyFontSize = 16.0;
const double _floatLineHeight = 1.5;
const double _floatColumnWidth = 600.0;

String _floatCaseHtml(int caseIndex, _FloatCaseSpec spec) => spec.html
    .replaceAllMapped(
      RegExp(r'\{img:(\w+),(\w+),(\d+),(\d+)\}'),
      (Match m) =>
          '<img id="c$caseIndex-${m[1]}" src="$_oneByOnePngDataUri" '
          'align="${m[2]}" width="${m[3]}" height="${m[4]}" '
          'style="max-width: 100%;">',
    )
    .replaceAllMapped(
      RegExp(r'\{id:(\w+)\}'),
      (Match m) => 'id="c$caseIndex-${m[1]}"',
    );

String _buildFloatProbeHtml(String ahemBase64) {
  final StringBuffer body = StringBuffer();
  body.writeln('<p id="ahem-check"><span id="ahem-span">xxxxx</span></p>');
  for (int i = 0; i < _floatCases.length; i++) {
    final _FloatCaseSpec spec = _floatCases[i];
    body
      ..writeln(
        '<article class="markdown-body" id="doc-$i" '
        'style="width: ${spec.columnWidth}px">',
      )
      ..writeln(_floatCaseHtml(i, spec))
      ..writeln('</article>');
  }
  final String casesJson = jsonEncode(<Object?>[
    for (final _FloatCaseSpec spec in _floatCases)
      <String, Object?>{
        'images': spec.images,
        'boxes': spec.boxes,
        'lines': spec.lines,
        'glyphs': <String, Object?>{
          for (final MapEntry<String, (String, int)> e in spec.glyphs.entries)
            e.key: <Object?>[e.value.$1, e.value.$2],
        },
      },
  ]);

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
html {
  font-size: ${_floatBodyFontSize}px;
}
html, body {
  margin: 0;
  padding: 0;
}
#ahem-check {
  margin: 0;
  font-family: 'Ahem';
  font-size: 20px;
  line-height: 1;
  white-space: nowrap;
}
.markdown-body, .markdown-body code, .markdown-body pre {
  font-family: 'Ahem';
}
.markdown-body {
  padding: 0;
  margin: 0 0 40px !important;
}
$_floatStylesheetRules</style>
</head>
<body>
$body
<script id="out" type="application/json"></script>
<script>
window.addEventListener('load', function () {
  var specs = $casesJson;
  var ahemWidth = document.getElementById('ahem-span').getBoundingClientRect().width;
  var cases = [];
  for (var i = 0; i < specs.length; i++) {
    var doc = document.getElementById('doc-' + i).getBoundingClientRect();
    var rel = function (r) {
      return [r.left - doc.left, r.top - doc.top, r.width, r.height];
    };
    var el = function (name) {
      return document.getElementById('c' + i + '-' + name);
    };
    var images = {};
    specs[i].images.forEach(function (name) {
      var img = el(name);
      var r = img.getBoundingClientRect();
      var s = getComputedStyle(img);
      var pl = parseFloat(s.paddingLeft), pr = parseFloat(s.paddingRight);
      images[name] = [r.left + pl - doc.left, r.top - doc.top,
        r.width - pl - pr, r.height];
    });
    var boxes = {};
    specs[i].boxes.forEach(function (name) {
      boxes[name] = rel(el(name).getBoundingClientRect());
    });
    var lines = {};
    specs[i].lines.forEach(function (name) {
      var walker = document.createTreeWalker(el(name), NodeFilter.SHOW_TEXT);
      var byTop = {};
      var tops = [];
      var node;
      while ((node = walker.nextNode())) {
        for (var k = 0; k < node.data.length; k++) {
          if (/\\s/.test(node.data[k])) continue;
          var range = document.createRange();
          range.setStart(node, k);
          range.setEnd(node, k + 1);
          var g = range.getBoundingClientRect();
          if (g.width === 0) continue;
          var top = Math.round((g.top - doc.top) * 100) / 100;
          var line = byTop[top];
          if (!line) {
            line = byTop[top] = [g.left - doc.left, top, g.right - doc.left];
            tops.push(top);
          } else {
            line[0] = Math.min(line[0], g.left - doc.left);
            line[2] = Math.max(line[2], g.right - doc.left);
          }
        }
      }
      tops.sort(function (a, b) { return a - b; });
      lines[name] = tops.map(function (t) { return byTop[t]; });
    });
    var glyphs = {};
    Object.keys(specs[i].glyphs).forEach(function (name) {
      var target = specs[i].glyphs[name];
      var walker = document.createTreeWalker(el(target[0]), NodeFilter.SHOW_TEXT);
      var index = target[1];
      var node;
      while ((node = walker.nextNode())) {
        if (index < node.data.length) {
          var range = document.createRange();
          range.setStart(node, index);
          range.setEnd(node, index + 1);
          glyphs[name] = rel(range.getBoundingClientRect());
          break;
        }
        index -= node.data.length;
      }
    });
    cases.push({images: images, boxes: boxes, lines: lines, glyphs: glyphs});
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

Map<String, Object?> _floatDocument(
  Map<String, Object?> raw,
  String chromeVersion,
) {
  final List<Object?> rawCases = raw['cases']! as List<Object?>;
  Map<String, Object?> rects(Object? measured) => <String, Object?>{
    for (final MapEntry<String, Object?> e
        in (measured! as Map<String, Object?>).entries)
      e.key: _roundedRect(e.value),
  };
  return <String, Object?>{
    'fontFamily': 'Ahem',
    'bodyFontSizePx': _floatBodyFontSize,
    'lineHeight': _floatLineHeight,
    'stylesheet': 'github-markdown-css 5.8.1',
    'stylesheetRulesSha256': sha256Utf8(_floatStylesheetRules),
    'chromeVersion': chromeVersion,
    'cases': <Map<String, Object?>>[
      for (int i = 0; i < _floatCases.length; i++)
        () {
          final Map<String, Object?> measured =
              rawCases[i]! as Map<String, Object?>;
          return <String, Object?>{
            'name': _floatCases[i].name,
            'markdown': _floatCases[i].markdown,
            'columnWidthPx': _floatCases[i].columnWidth,
            'images': rects(measured['images']),
            'boxes': rects(measured['boxes']),
            'lines': <String, Object?>{
              for (final MapEntry<String, Object?> e
                  in (measured['lines']! as Map<String, Object?>).entries)
                e.key: <Object?>[
                  for (final Object? line in e.value! as List<Object?>)
                    _roundedRect(line),
                ],
            },
            'glyphs': rects(measured['glyphs']),
          };
        }(),
    ],
  };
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
