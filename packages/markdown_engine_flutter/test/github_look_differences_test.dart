import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:markdown_engine_flutter/markdown_engine_flutter.dart';
import 'package:markdown_engine_flutter/src/design_values.dart';
import 'package:markdown_engine_flutter/src/fast_text.dart'
    show FastMarkdownText, RenderHorizontalOverflowBox;
import 'package:markdown_engine_flutter/src/inline_renderer.dart'
    show MarkdownInteractiveAction;
import 'package:markdown_engine_flutter/src/streaming_canvas.dart'
    show MarkdownStreamingCanvasLeaf, RenderMarkdownStreamingCanvas;
import 'package:markdown_engine_flutter/src/theme.dart'
    show themeBorderAll, themeBorderSide, themeDrawsLine, themeTableBorder;

/// A `FontWeight` literal that a renderer source file is allowed to write,
/// because the value is used at that one site only.
///
/// [anchor] is text on the literal's line or on one of the
/// [_anchorWindow] lines above it; the nearest line holding an anchor of the
/// file decides which site a literal belongs to, so the guard follows the
/// code and not its line numbers. [count] is the number of literals that
/// share the anchor.
final class _WeightSite {
  const _WeightSite(this.weight, this.anchor, this.reason, {this.count = 1});

  final String weight;
  final String anchor;
  final String reason;
  final int count;
}

const int _anchorWindow = 12;

/// Every `FontWeight.w100`…`w900` literal in the renderer sources. A weight
/// written at more than one site, or shared by the view, the streaming canvas
/// and the stylesheet export, is read from `design_values.dart` instead.
const Map<String, List<_WeightSite>> _expectedWeightLiterals =
    <String, List<_WeightSite>>{
      'lib/src/block_renderer.dart': <_WeightSite>[
        _WeightSite(
          'w700',
          'chrome.frontmatterBadgeFontScale',
          'frontmatter format badge, drawn only in the frontmatter header',
        ),
        _WeightSite(
          'w600',
          'chrome.frontmatterTitleFontScale',
          'frontmatter header title, drawn only in the frontmatter header',
        ),
        _WeightSite(
          'w600',
          'final TextStyle keyStyle',
          'frontmatter key column, drawn only in the frontmatter table',
        ),
        _WeightSite(
          'w800',
          'bm.alertIconFontSize',
          'alert icon glyph, drawn only in the alert badge',
        ),
        _WeightSite(
          'w800',
          "'✓'",
          'task check glyph, drawn only in the task box',
        ),
        _WeightSite(
          'w700',
          "? '▾'",
          'disclosure chevron, drawn only beside a summary',
        ),
        _WeightSite(
          'w600',
          'final TextStyle arrowStyle',
          'footnote back-link arrow, drawn only in a footnote definition',
        ),
      ],
      'lib/src/inline_renderer.dart': <_WeightSite>[
        _WeightSite(
          'w700',
          'case StrongNode():',
          'strong emphasis, a semantic mapping and not a design value',
          count: 3,
        ),
        _WeightSite(
          'w700',
          'case _InlineHtmlStyleTag.strong:',
          'HTML strong emphasis, a semantic mapping and not a design value',
        ),
        _WeightSite(
          'w600',
          'chrome.imagePlaceholderTitleFontScale',
          'image placeholder title, drawn only in the placeholder card',
        ),
        _WeightSite(
          'w600',
          'chrome.imagePlaceholderActionFontScale',
          'image placeholder action, drawn only in the placeholder card',
        ),
      ],
      'lib/src/streaming_canvas.dart': <_WeightSite>[],
      'lib/src/built_in_mermaid.dart': <_WeightSite>[],
    };

final RegExp _weightLiteral = RegExp(r'FontWeight\.(w[1-9]00)\b');

/// A `font-weight` declaration in the stylesheet export, with its value.
final RegExp _cssWeightDeclaration = RegExp(r'font-weight:\s*([^;]*);');

/// The token values every public [MarkdownThemeData] constructor defaults:
/// sizes, line heights, spacing, heading scales and weight, the metrics
/// objects and the inline-code inheritance switch.
Map<String, Object?> _nonColourDefaults(MarkdownThemeData t) =>
    <String, Object?>{
      'fontSize': t.fontSize,
      'lineHeight': t.lineHeight,
      'codeFontSize': t.codeFontSize,
      'codeLineHeight': t.codeLineHeight,
      'blockSpacing': t.blockSpacing,
      'h1Scale': t.h1Scale,
      'h2Scale': t.h2Scale,
      'h3Scale': t.h3Scale,
      'h4Scale': t.h4Scale,
      'h5Scale': t.h5Scale,
      'h6Scale': t.h6Scale,
      'headingLineHeight': t.headingLineHeight,
      'headingFontWeight': t.headingFontWeight,
      'inheritInlineCodeForeground': t.inheritInlineCodeForeground,
      'blockMetrics': t.blockMetrics,
      'listMetrics': t.listMetrics,
      'tableMetrics': t.tableMetrics,
      'chromeMetrics': t.chromeMetrics,
    };

/// A text leaf of a pumped span tree: the span itself and the style it
/// inherits from its ancestors merged with its own.
typedef _Leaf = ({TextSpan span, TextStyle style});

List<_Leaf> _leaves(InlineSpan? root) {
  final List<_Leaf> out = <_Leaf>[];
  void walk(InlineSpan? node, TextStyle inherited) {
    if (node is! TextSpan) {
      return;
    }
    final TextStyle merged = inherited.merge(node.style);
    if (node.text != null && node.text!.isNotEmpty) {
      out.add((span: node, style: merged));
    }
    for (final InlineSpan child in node.children ?? const <InlineSpan>[]) {
      walk(child, merged);
    }
  }

  walk(root, const TextStyle());
  return out;
}

List<_Leaf> _widgetLeaves(WidgetTester tester) => <_Leaf>[
  for (final FastMarkdownText w in tester.widgetList<FastMarkdownText>(
    find.byType(FastMarkdownText),
  ))
    ..._leaves(w.textSpan),
  for (final RichText w in tester.widgetList<RichText>(find.byType(RichText)))
    ..._leaves(w.text),
];

_Leaf _leafWithText(List<_Leaf> leaves, String text) {
  final Iterable<_Leaf> hits = leaves.where((_Leaf l) => l.span.text == text);
  expect(hits, isNotEmpty, reason: 'no text leaf "$text"');
  return hits.first;
}

void _expectRunStyle(TextStyle actual, TextStyle expected, String path) {
  expect(actual.fontFamily, expected.fontFamily, reason: '$path: family');
  expect(
    actual.fontFamilyFallback,
    expected.fontFamilyFallback,
    reason: '$path: fallback',
  );
  expect(actual.fontSize, expected.fontSize, reason: '$path: size');
  expect(actual.color, expected.color, reason: '$path: colour');
  expect(
    actual.backgroundColor,
    expected.backgroundColor,
    reason: '$path: background',
  );
}

/// A `strokeWidth =` statement in the renderer sources that strokes outside a
/// `themeDrawsLine` branch, matched by its file and the text of its line.
final class _StrokeSite {
  const _StrokeSite(this.file, this.text, this.reason);

  final String file;
  final String text;
  final String reason;
}

/// Every `strokeWidth =` in `lib/src` that sits outside a `themeDrawsLine`
/// branch. Each one strokes a width that is not a theme metric.
const List<_StrokeSite> _strokesOutsideDrawsLine = <_StrokeSite>[
  _StrokeSite(
    'lib/src/list_bullet.dart',
    '..strokeWidth = geometry.stroke;',
    'the circle bullet strokes a sixteenth of the font size, not a theme '
        'width',
  ),
];

/// [source] with every comment and string literal blanked to spaces, so a
/// scan of it sees code only. Offsets and line breaks are kept.
String _codeOnly(String source) {
  final List<int> out = List<int>.of(source.codeUnits);
  final int n = source.length;

  void blank(int from, int to) {
    for (int k = from; k < to && k < n; k++) {
      if (out[k] != 0x0A) {
        out[k] = 0x20;
      }
    }
  }

  bool isIdentifierUnit(int unit) =>
      (unit >= 0x30 && unit <= 0x39) ||
      (unit >= 0x41 && unit <= 0x5A) ||
      (unit >= 0x61 && unit <= 0x7A) ||
      unit == 0x5F ||
      unit == 0x24;

  late int Function(int, {required bool untilBrace}) code;

  // Returns the offset just past the string literal whose quote is at [at].
  int string(int at) {
    final bool raw =
        at > 0 &&
        source[at - 1] == 'r' &&
        (at < 2 || !isIdentifierUnit(source.codeUnitAt(at - 2)));
    final String quote = source[at];
    final bool triple = source.startsWith(quote * 3, at);
    final String close = triple ? quote * 3 : quote;
    int j = at + close.length;
    while (j < n) {
      if (!raw && source[j] == r'\') {
        j += 2;
        continue;
      }
      if (source.startsWith(close, j)) {
        return j + close.length;
      }
      if (!triple && source[j] == '\n') {
        return j;
      }
      if (!raw && source.startsWith(r'${', j)) {
        j = code(j + 2, untilBrace: true);
        continue;
      }
      j++;
    }
    return n;
  }

  code = (int from, {required bool untilBrace}) {
    int depth = 0;
    int j = from;
    while (j < n) {
      if (source.startsWith('//', j)) {
        final int end = source.indexOf('\n', j);
        final int stop = end < 0 ? n : end;
        blank(j, stop);
        j = stop;
        continue;
      }
      if (source.startsWith('/*', j)) {
        int nesting = 0;
        int k = j;
        while (k < n) {
          if (source.startsWith('/*', k)) {
            nesting++;
            k += 2;
          } else if (source.startsWith('*/', k)) {
            nesting--;
            k += 2;
            if (nesting == 0) {
              break;
            }
          } else {
            k++;
          }
        }
        blank(j, k);
        j = k;
        continue;
      }
      final String c = source[j];
      if (c == "'" || c == '"') {
        final int end = string(j);
        blank(j, end);
        j = end;
        continue;
      }
      if (untilBrace) {
        if (c == '{') {
          depth++;
        } else if (c == '}') {
          if (depth == 0) {
            return j + 1;
          }
          depth--;
        }
      }
      j++;
    }
    return n;
  };

  code(0, untilBrace: false);
  return String.fromCharCodes(out);
}

int _lineOf(String text, int offset) =>
    '\n'.allMatches(text.substring(0, offset)).length;

/// The offset of the parenthesis that closes the one at [open] in [code].
int _closingParen(String code, int open) {
  int depth = 0;
  for (int j = open; j < code.length; j++) {
    if (code[j] == '(' || code[j] == '[' || code[j] == '{') {
      depth++;
    } else if (code[j] == ')' || code[j] == ']' || code[j] == '}') {
      depth--;
      if (depth == 0) {
        return j;
      }
    }
  }
  return code.length;
}

/// The expression of the `width:` argument in [arguments], the text between
/// a call's parentheses, or null when the call names no width.
String? _widthArgument(String arguments) {
  final List<String> parts = <String>[];
  int depth = 0;
  int start = 0;
  for (int j = 0; j < arguments.length; j++) {
    final String c = arguments[j];
    if (c == '(' || c == '[' || c == '{') {
      depth++;
    } else if (c == ')' || c == ']' || c == '}') {
      depth--;
    } else if (c == ',' && depth == 0) {
      parts.add(arguments.substring(start, j));
      start = j + 1;
    }
  }
  parts.add(arguments.substring(start));
  for (final String part in parts) {
    final RegExpMatch? m = RegExp(r'^\s*width\s*:([\s\S]*)$').firstMatch(part);
    if (m != null) {
      return m.group(1)!.trim();
    }
  }
  return null;
}

final RegExp _rawBorderCall = RegExp(
  r'\b(?:BorderSide|Border\.all|TableBorder\.all)\(',
);
final RegExp _strokeWidthWrite = RegExp(r'\bstrokeWidth\s*=(?!=)');
final RegExp _numberLiteral = RegExp(r'^\d+(?:\.\d+)?$');
final RegExp _drawsLineCondition = RegExp(
  r'^(?:else\s+)?if\s*\(\s*themeDrawsLine\(',
);

/// Whether the statement at [at] in [code] sits inside a block opened by
/// `if (themeDrawsLine(…))`.
bool _insideDrawsLineBranch(String code, int at) {
  int depth = 0;
  for (int j = at - 1; j >= 0; j--) {
    final String c = code[j];
    if (c == '}') {
      depth++;
    } else if (c == '{') {
      if (depth > 0) {
        depth--;
        continue;
      }
      int k = j - 1;
      while (k >= 0 && !';{}'.contains(code[k])) {
        k--;
      }
      if (_drawsLineCondition.hasMatch(code.substring(k + 1, j).trim())) {
        return true;
      }
    }
  }
  return false;
}

/// The renderer sources, each path relative to the package root.
List<String> _rendererSources() => <String>[
  for (final FileSystemEntity e in Directory(
    'lib/src',
  ).listSync(recursive: true))
    if (e is File && e.path.endsWith('.dart')) e.path.replaceAll(r'\', '/'),
]..sort();

const Color _cardColour = Color(0xFF13579B);
const Color _quoteColour = Color(0xFF2468AC);
const Color _tableColour = Color(0xFF369BDE);
const Color _accentColour = Color(0xFF4A7C1E);
const Color _mutedColour = Color(0xFF5B7D9F);
const Color _checkColour = Color(0xFF6C8E0A);

/// The light theme with a colour of its own for each line the width cases
/// look for, so a paint in that colour is that line.
final MarkdownThemeData _lineTheme = const MarkdownThemeData.light().copyWith(
  border: _cardColour,
  blockquoteBorder: _quoteColour,
  tableBorder: _tableColour,
  accent: _accentColour,
  muted: _mutedColour,
  taskCheckColor: _checkColour,
);

final Color _alertColour = _lineTheme.alertPalette.note.border;

bool _sameColour(Color a, Color b) => a.toARGB32() == b.toARGB32();

/// A paint pattern that fails on any stroke in one of [colours], naming the
/// canvas call that drew it: Flutter draws a border side or a `Paint` of
/// width 0 as a stroke one physical pixel wide.
PaintPattern _noStrokeIn(List<Color> colours) => paints
  ..everything(
    (Symbol method, List<dynamic> arguments) => !arguments.any(
      (Object? a) =>
          a is Paint &&
          a.style == PaintingStyle.stroke &&
          colours.any((Color c) => _sameColour(a.color, c)),
    ),
  );

/// A paint pattern that holds a paint in every one of [colours], of any
/// style, so a case's line is drawn at the theme's default width.
PaintPattern _paintIn(List<Color> colours) {
  PaintPattern pattern = paints;
  for (final Color colour in colours) {
    pattern = pattern
      ..something((Symbol method, List<dynamic> arguments) {
        return arguments.any(
          (Object? a) => a is Paint && _sameColour(a.color, colour),
        );
      });
  }
  return pattern;
}

/// Every border side of a decoration or a table border in the tree whose
/// width is 0 and that is not [BorderSide.none], the side the width helpers
/// give a width of 0: Flutter paints a solid side of width 0 as a hairline.
List<String> _zeroSidesNotNone(WidgetTester tester) {
  final List<String> found = <String>[];
  void check(String where, Map<String, BorderSide> sides) {
    for (final MapEntry<String, BorderSide> e in sides.entries) {
      if (e.value.width == 0.0 && e.value != BorderSide.none) {
        found.add('$where.${e.key}');
      }
    }
  }

  for (final DecoratedBox box in tester.widgetList<DecoratedBox>(
    find.byType(DecoratedBox),
  )) {
    final Decoration d = box.decoration;
    if (d is! BoxDecoration) {
      continue;
    }
    final BoxBorder? border = d.border;
    if (border is Border) {
      check('Border', <String, BorderSide>{
        'top': border.top,
        'right': border.right,
        'bottom': border.bottom,
        'left': border.left,
      });
    } else if (border is BorderDirectional) {
      check('BorderDirectional', <String, BorderSide>{
        'top': border.top,
        'start': border.start,
        'end': border.end,
        'bottom': border.bottom,
      });
    }
  }
  for (final Table table in tester.widgetList<Table>(find.byType(Table))) {
    final TableBorder? b = table.border;
    if (b != null) {
      check('TableBorder', <String, BorderSide>{
        'top': b.top,
        'right': b.right,
        'bottom': b.bottom,
        'left': b.left,
        'horizontalInside': b.horizontalInside,
        'verticalInside': b.verticalInside,
      });
    }
  }
  return found;
}

/// A construct whose line reads one theme width, with the colour the line
/// is drawn in and the theme that sets that width to 0.
typedef _WidthCase = ({
  String name,
  String markdown,
  List<Color> colours,
  MarkdownThemeData Function(MarkdownThemeData) zero,
});

final List<_WidthCase> _viewWidthCases = <_WidthCase>[
  (
    name: 'the code block card (cardBorderWidth)',
    markdown: '```dart\nx\n```',
    colours: const <Color>[_cardColour],
    zero: (MarkdownThemeData t) => t.copyWith(
      chromeMetrics: t.chromeMetrics.copyWith(cardBorderWidth: 0.0),
    ),
  ),
  (
    name: 'the alert bar (alertBorderWidth)',
    markdown: '> [!NOTE]\n> a',
    colours: <Color>[_alertColour],
    zero: (MarkdownThemeData t) => t.copyWith(
      blockMetrics: t.blockMetrics.copyWith(alertBorderWidth: 0.0),
    ),
  ),
  (
    name: 'the definition bar (definitionBarWidth)',
    markdown: 'Term\n: Definition',
    colours: const <Color>[_cardColour],
    zero: (MarkdownThemeData t) => t.copyWith(
      blockMetrics: t.blockMetrics.copyWith(definitionBarWidth: 0.0),
    ),
  ),
  (
    name: 'the bar of a one-paragraph quote (blockquoteBorderWidth)',
    markdown: '> a',
    colours: const <Color>[_quoteColour],
    zero: (MarkdownThemeData t) => t.copyWith(
      blockMetrics: t.blockMetrics.copyWith(blockquoteBorderWidth: 0.0),
    ),
  ),
  (
    name: 'the bar of a two-paragraph quote (blockquoteBorderWidth)',
    markdown: '> a\n>\n> b',
    colours: const <Color>[_quoteColour],
    zero: (MarkdownThemeData t) => t.copyWith(
      blockMetrics: t.blockMetrics.copyWith(blockquoteBorderWidth: 0.0),
    ),
  ),
  (
    name: 'the keycap (kbdBorderWidth and kbdBottomBorderWidth)',
    markdown: 'a <kbd>K</kbd> b',
    colours: const <Color>[_cardColour],
    zero: (MarkdownThemeData t) => t.copyWith(
      chromeMetrics: t.chromeMetrics.copyWith(
        kbdBorderWidth: 0.0,
        kbdBottomBorderWidth: 0.0,
      ),
    ),
  ),
  (
    name: 'the keycap sides alone (kbdBorderWidth)',
    markdown: 'a <kbd>K</kbd> b',
    colours: const <Color>[_cardColour],
    zero: (MarkdownThemeData t) => t.copyWith(
      chromeMetrics: t.chromeMetrics.copyWith(kbdBorderWidth: 0.0),
    ),
  ),
  (
    name: 'the table grid (borderWidth)',
    markdown: '| a | b |\n|---|---|\n| 1 | 2 |',
    colours: const <Color>[_tableColour],
    zero: (MarkdownThemeData t) =>
        t.copyWith(tableMetrics: t.tableMetrics.copyWith(borderWidth: 0.0)),
  ),
  (
    name: 'the grid of a table with a spanning cell (borderWidth)',
    markdown:
        '<table><tr><th colspan="2">a</th></tr>'
        '<tr><td>1</td><td>2</td></tr></table>',
    colours: const <Color>[_tableColour],
    zero: (MarkdownThemeData t) =>
        t.copyWith(tableMetrics: t.tableMetrics.copyWith(borderWidth: 0.0)),
  ),
  (
    name: 'the details card (cardBorderWidth)',
    markdown: '<details><summary>s</summary>\n\nb\n\n</details>',
    colours: const <Color>[_cardColour],
    zero: (MarkdownThemeData t) => t.copyWith(
      chromeMetrics: t.chromeMetrics.copyWith(cardBorderWidth: 0.0),
    ),
  ),
  (
    name: 'the front matter card (cardBorderWidth)',
    markdown: '---\ntitle: a\n---\n\nb',
    colours: const <Color>[_cardColour],
    zero: (MarkdownThemeData t) => t.copyWith(
      chromeMetrics: t.chromeMetrics.copyWith(cardBorderWidth: 0.0),
    ),
  ),
  (
    name: 'the display math card (cardBorderWidth)',
    markdown: '\$\$\nx^2\n\$\$',
    colours: const <Color>[_cardColour],
    zero: (MarkdownThemeData t) => t.copyWith(
      chromeMetrics: t.chromeMetrics.copyWith(cardBorderWidth: 0.0),
    ),
  ),
  (
    name: 'the task boxes (checkboxBorderWidth)',
    markdown: '- [x] a\n- [ ] b',
    colours: const <Color>[_accentColour, _mutedColour],
    zero: (MarkdownThemeData t) => t.copyWith(
      listMetrics: t.listMetrics.copyWith(checkboxBorderWidth: 0.0),
    ),
  ),
];

final List<_WidthCase> _canvasWidthCases = <_WidthCase>[
  (
    name: 'the code block card (cardBorderWidth)',
    markdown: '```dart\nx\n```\n\nz\n',
    colours: const <Color>[_cardColour],
    zero: (MarkdownThemeData t) => t.copyWith(
      chromeMetrics: t.chromeMetrics.copyWith(cardBorderWidth: 0.0),
    ),
  ),
  (
    name: 'the table grid (borderWidth)',
    markdown: '| a | b |\n|---|---|\n| 1 | 2 |\n\nz\n',
    colours: const <Color>[_tableColour],
    zero: (MarkdownThemeData t) =>
        t.copyWith(tableMetrics: t.tableMetrics.copyWith(borderWidth: 0.0)),
  ),
  (
    name: 'the task boxes (checkboxBorderWidth)',
    markdown: '- [x] a\n- [ ] b\n\nz\n',
    colours: const <Color>[_accentColour, _mutedColour],
    zero: (MarkdownThemeData t) => t.copyWith(
      listMetrics: t.listMetrics.copyWith(checkboxBorderWidth: 0.0),
    ),
  ),
  (
    name: 'the task check mark (checkboxStrokeWidth)',
    markdown: '- [x] a\n\nz\n',
    colours: const <Color>[_checkColour],
    zero: (MarkdownThemeData t) => t.copyWith(
      listMetrics: t.listMetrics.copyWith(checkboxStrokeWidth: 0.0),
    ),
  ),
];

Future<void> _pumpView(
  WidgetTester tester,
  String markdown,
  MarkdownThemeData theme,
) async {
  await tester.pumpWidget(
    MaterialApp(
      home: Scaffold(body: MarkdownView(markdown, theme: theme)),
    ),
  );
  await tester.pump();
}

Future<RenderMarkdownStreamingCanvas> _pumpCanvas(
  WidgetTester tester,
  String markdown,
  MarkdownThemeData theme,
) async {
  final StreamingMarkdownController stream = StreamingMarkdownController();
  addTearDown(stream.dispose);
  stream.append(markdown);
  await tester.pumpWidget(
    MaterialApp(
      home: Scaffold(
        body: MarkdownView.streaming(
          controller: stream,
          theme: theme,
          selectable: false,
        ),
      ),
    ),
  );
  await tester.pump();
  expect(find.byType(MarkdownStreamingCanvasLeaf), findsOneWidget);
  return tester.renderObject<RenderMarkdownStreamingCanvas>(
    find.byType(MarkdownStreamingCanvasLeaf),
  );
}

/// Pumps a code block wider than its column, in keyboard highlight mode.
Future<void> _pumpOverflowingCode(
  WidgetTester tester,
  MarkdownThemeData theme,
) async {
  FocusManager.instance.highlightStrategy =
      FocusHighlightStrategy.alwaysTraditional;
  addTearDown(
    () => FocusManager.instance.highlightStrategy =
        FocusHighlightStrategy.automatic,
  );
  await tester.pumpWidget(
    MaterialApp(
      home: Scaffold(
        body: Align(
          alignment: Alignment.topLeft,
          child: SizedBox(
            width: 300.0,
            height: 400.0,
            child: MarkdownView(
              '```text\n${'wide ' * 60}\n```',
              theme: theme,
              selectable: false,
            ),
          ),
        ),
      ),
    ),
  );
  await tester.pump();
}

/// Presses Tab until [focused] holds, at most six times.
Future<void> _tabUntil(WidgetTester tester, bool Function() focused) async {
  for (int i = 0; i < 6 && !focused(); i++) {
    await tester.sendKeyEvent(LogicalKeyboardKey.tab);
    await tester.pump();
  }
  expect(focused(), isTrue, reason: 'Tab never reached the focus target');
}

/// The foreground decoration of the first focus-highlighted interactive
/// action, or null when no action shows its focus border.
BoxDecoration? _focusedActionDecoration(WidgetTester tester) {
  for (final DecoratedBox box in tester.widgetList<DecoratedBox>(
    find.descendant(
      of: find.byType(MarkdownInteractiveAction),
      matching: find.byType(DecoratedBox),
    ),
  )) {
    final Decoration d = box.decoration;
    if (box.position == DecorationPosition.foreground &&
        d is BoxDecoration &&
        d.border != null) {
      return d;
    }
  }
  return null;
}

void main() {
  group('fixed design values', () {
    for (final MapEntry<String, List<_WeightSite>> file
        in _expectedWeightLiterals.entries) {
      test('${file.key} writes only its single-use weight literals', () {
        final List<String> lines = File(file.key).readAsLinesSync();
        final List<_WeightSite> sites = file.value;
        final Map<_WeightSite, int> tally = <_WeightSite, int>{
          for (final _WeightSite s in sites) s: 0,
        };
        final List<String> unexpected = <String>[];
        int literals = 0;
        for (int i = 0; i < lines.length; i++) {
          for (final RegExpMatch m in _weightLiteral.allMatches(lines[i])) {
            literals++;
            _WeightSite? owner;
            for (int j = i; j >= 0 && j >= i - _anchorWindow; j--) {
              for (final _WeightSite s in sites) {
                if (lines[j].contains(s.anchor)) {
                  owner = s;
                  break;
                }
              }
              if (owner != null) {
                break;
              }
            }
            if (owner == null || owner.weight != m.group(1)) {
              unexpected.add('${m.group(0)}: ${lines[i].trim()}');
            } else {
              tally[owner] = tally[owner]! + 1;
            }
          }
        }
        expect(
          unexpected,
          isEmpty,
          reason:
              'a weight shared with another site or surface reads its '
              'constant from design_values.dart',
        );
        for (final _WeightSite s in sites) {
          expect(tally[s], s.count, reason: '${s.anchor} (${s.reason})');
        }
        expect(
          literals,
          sites.fold<int>(0, (int sum, _WeightSite s) => sum + s.count),
        );
      });
    }

    test('the stylesheet export reads every weight from a value', () {
      final List<String> literal = <String>[];
      int declarations = 0;
      for (final String line in File('lib/src/theme.dart').readAsLinesSync()) {
        for (final RegExpMatch m in _cssWeightDeclaration.allMatches(line)) {
          declarations++;
          if (!m.group(1)!.startsWith(r'${')) {
            literal.add(line.trim());
          }
        }
      }
      expect(declarations, greaterThan(0), reason: 'toCss writes weights');
      expect(
        literal,
        isEmpty,
        reason:
            'a weight the view also draws is written from its constant, so '
            'the stylesheet and the view have one owner',
      );
    });

    test('the shared weights hold GitHub\'s values', () {
      expect(definitionTermFontWeight, FontWeight.w700);
      expect(alertTitleFontWeight, FontWeight.w700);
      expect(tableHeaderFontWeight, FontWeight.w700);
      expect(bodyRunFontWeight, FontWeight.w400);
      expect(footnoteRefFontWeight, FontWeight.w600);
      expect(codeBadgeFontWeight, FontWeight.w600);
      expect(codeCopyFontWeight, FontWeight.w600);
    });
  });

  group('theme constructors agree on every non-colour default', () {
    testWidgets('each public constructor and the metrics classes', (
      WidgetTester tester,
    ) async {
      late MarkdownThemeData fromTheme;
      await tester.pumpWidget(
        MaterialApp(
          home: Builder(
            builder: (BuildContext context) {
              fromTheme = MarkdownThemeData.fromTheme(context);
              return const SizedBox.shrink();
            },
          ),
        ),
      );

      const MarkdownThemeData light = MarkdownThemeData.light();
      final Map<String, Object?> reference = _nonColourDefaults(light);
      final Map<String, MarkdownThemeData> constructors =
          <String, MarkdownThemeData>{
            'MarkdownThemeData()': const MarkdownThemeData(
              foreground: Color(0xFF000000),
              muted: Color(0xFF000000),
              accent: Color(0xFF000000),
              codeBackground: Color(0xFF000000),
              border: Color(0xFF000000),
            ),
            '.dark()': const MarkdownThemeData.dark(),
            '.fromColorScheme(light)': MarkdownThemeData.fromColorScheme(
              const ColorScheme.light(),
            ),
            '.fromColorScheme(dark)': MarkdownThemeData.fromColorScheme(
              const ColorScheme.dark(),
            ),
            '.fromTheme(context)': fromTheme,
          };
      for (final MapEntry<String, MarkdownThemeData> c
          in constructors.entries) {
        final Map<String, Object?> values = _nonColourDefaults(c.value);
        for (final String token in reference.keys) {
          expect(
            values[token],
            reference[token],
            reason: '${c.key} defaults $token differently from .light()',
          );
        }
      }
      expect(light.blockMetrics, const MarkdownBlockMetrics());
      expect(light.listMetrics, const MarkdownListMetrics());
      expect(light.tableMetrics, const MarkdownTableMetrics());
      expect(light.chromeMetrics, const MarkdownChromeMetrics());
    });
  });

  group('one inline-code style', () {
    const Color codeFg = Color(0xFF123456);
    const Color codeBg = Color(0xFFABCDEF);
    const MarkdownThemeData theme = MarkdownThemeData.light(
      codeFontFamily: 'X',
      inlineCodeForeground: codeFg,
      inlineCodeBackground: codeBg,
      chromeMetrics: MarkdownChromeMetrics(inlineCodeFontScale: 0.5),
    );

    void expectCodeRun(
      _Leaf code,
      TextStyle base,
      String path, {
      required bool keepForeground,
    }) {
      final TextStyle expected = inlineCodeRunStyle(
        base,
        theme,
        keepForeground: keepForeground,
      );
      expect(expected.fontFamily, 'X');
      expect(expected.fontSize, base.fontSize! * 0.5);
      _expectRunStyle(code.style, expected, path);
    }

    testWidgets('the fast path', (WidgetTester tester) async {
      await tester.pumpWidget(
        const MaterialApp(
          home: Scaffold(body: MarkdownView('a `c`', theme: theme)),
        ),
      );
      final List<_Leaf> leaves = _widgetLeaves(tester);
      final _Leaf code = _leafWithText(leaves, 'c');
      expectCodeRun(
        code,
        _leafWithText(leaves, 'a ').style,
        'fast',
        keepForeground: false,
      );
      expect(code.style.color, codeFg);
    });

    testWidgets('the fast path, a lone code span', (WidgetTester tester) async {
      await tester.pumpWidget(
        const MaterialApp(
          home: Scaffold(body: MarkdownView('`c`', theme: theme)),
        ),
      );
      // No plain-text leaf sits beside the run, so the base is the
      // paragraph's body style as the view resolved it.
      final FastMarkdownText paragraph = tester.widget<FastMarkdownText>(
        find.byType(FastMarkdownText),
      );
      final _Leaf code = _leafWithText(_widgetLeaves(tester), 'c');
      expectCodeRun(
        code,
        paragraph.effectiveStyle,
        'fast, lone',
        keepForeground: false,
      );
      expect(code.style.color, codeFg);
    });

    testWidgets('the HTML code path', (WidgetTester tester) async {
      await tester.pumpWidget(
        const MaterialApp(
          home: Scaffold(
            body: MarkdownView(
              'a <code>c</code>',
              theme: theme,
              options: MarkdownOptions(resolveHtml: true),
            ),
          ),
        ),
      );
      final List<_Leaf> leaves = _widgetLeaves(tester);
      final _Leaf code = _leafWithText(leaves, 'c');
      expectCodeRun(
        code,
        _leafWithText(leaves, 'a ').style,
        'HTML <code>',
        keepForeground: false,
      );
      expect(code.style.color, codeFg);
    });

    testWidgets('the HTML code path, inside a link', (
      WidgetTester tester,
    ) async {
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: MarkdownView(
              '[<code>c</code>](u) b',
              theme: theme,
              options: const MarkdownOptions(resolveHtml: true),
              delegates: MarkdownBuilderDelegates(
                onTapLink: (String href, String? title) {},
              ),
            ),
          ),
        ),
      );
      final List<_Leaf> leaves = _widgetLeaves(tester);
      final _Leaf code = _leafWithText(leaves, 'c');
      expect(code.span.recognizer, isNotNull, reason: 'a linked <code>');
      final TextStyle linkBase = _leafWithText(
        leaves,
        ' b',
      ).style.copyWith(color: theme.effectiveLinkColor);
      expectCodeRun(code, linkBase, 'HTML <code> link', keepForeground: true);
      expect(code.style.color, theme.effectiveLinkColor);
    });

    testWidgets('the rich path, inside a link', (WidgetTester tester) async {
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: MarkdownView(
              '[`c`](u) b',
              theme: theme,
              delegates: MarkdownBuilderDelegates(
                onTapLink: (String href, String? title) {},
              ),
            ),
          ),
        ),
      );
      final List<_Leaf> leaves = _widgetLeaves(tester);
      final _Leaf code = _leafWithText(leaves, 'c');
      expect(code.span.recognizer, isNotNull, reason: 'a linked code span');
      final TextStyle linkBase = _leafWithText(
        leaves,
        ' b',
      ).style.copyWith(color: theme.effectiveLinkColor);
      expectCodeRun(code, linkBase, 'rich link', keepForeground: true);
      expect(code.style.color, theme.effectiveLinkColor);
    });

    testWidgets('the streaming canvas', (WidgetTester tester) async {
      final StreamingMarkdownController stream = StreamingMarkdownController();
      addTearDown(stream.dispose);
      // A single block draws as widgets; a second block brings the canvas.
      stream.append('a `c`\n\nz\n');
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: MarkdownView.streaming(
              controller: stream,
              theme: theme,
              selectable: false,
            ),
          ),
        ),
      );
      await tester.pump();
      expect(find.byType(MarkdownStreamingCanvasLeaf), findsOneWidget);
      final RenderMarkdownStreamingCanvas canvas = tester
          .renderObject<RenderMarkdownStreamingCanvas>(
            find.byType(MarkdownStreamingCanvasLeaf),
          );
      final List<_Leaf> leaves = <_Leaf>[
        for (final run in canvas.debugTextRuns) ..._leaves(run.span),
      ];
      final _Leaf code = _leafWithText(leaves, 'c');
      expectCodeRun(
        code,
        _leafWithText(leaves, 'a ').style,
        'canvas',
        keepForeground: false,
      );
      expect(code.style.color, codeFg);
    });
  });

  group('a width of 0 draws no line', () {
    test('every theme-width border goes through the width helpers', () {
      final List<String> raw = <String>[];
      for (final String path in _rendererSources()) {
        final String source = File(path).readAsStringSync();
        final String code = _codeOnly(source);
        final List<String> lines = source.split('\n');
        int helperStart = -1;
        int helperEnd = -1;
        if (path == 'lib/src/theme.dart') {
          helperStart = code.indexOf('BorderSide themeBorderSide(');
          expect(helperStart, isNot(-1), reason: 'themeBorderSide is missing');
          helperEnd = code.indexOf(';', helperStart);
        }
        for (final RegExpMatch m in _rawBorderCall.allMatches(code)) {
          if (m.start >= helperStart && m.start < helperEnd) {
            continue;
          }
          final int open = m.end - 1;
          final String arguments = code.substring(
            open + 1,
            _closingParen(code, open),
          );
          final String? width = _widthArgument(arguments);
          if (width != null && !_numberLiteral.hasMatch(width)) {
            raw.add(
              '$path: ${lines[_lineOf(code, m.start)].trim()} '
              '(width: $width)',
            );
          }
        }
      }
      expect(
        raw,
        isEmpty,
        reason:
            'a border width that is not a literal goes through '
            'themeBorderSide, themeBorderAll or themeTableBorder',
      );
    });

    test('every stroke of a theme width sits in a themeDrawsLine branch', () {
      final Map<_StrokeSite, int> tally = <_StrokeSite, int>{
        for (final _StrokeSite s in _strokesOutsideDrawsLine) s: 0,
      };
      final List<String> unguarded = <String>[];
      for (final String path in _rendererSources()) {
        final String source = File(path).readAsStringSync();
        final String code = _codeOnly(source);
        final List<String> lines = source.split('\n');
        for (final RegExpMatch m in _strokeWidthWrite.allMatches(code)) {
          final String text = lines[_lineOf(code, m.start)].trim();
          final Iterable<_StrokeSite> listed = _strokesOutsideDrawsLine.where(
            (_StrokeSite s) => s.file == path && s.text == text,
          );
          if (listed.isNotEmpty) {
            tally[listed.first] = tally[listed.first]! + 1;
          } else if (!_insideDrawsLineBranch(code, m.start)) {
            unguarded.add('$path: $text');
          }
        }
      }
      expect(
        unguarded,
        isEmpty,
        reason:
            'a stroke of a theme width is skipped when themeDrawsLine is '
            'false',
      );
      for (final _StrokeSite s in _strokesOutsideDrawsLine) {
        expect(tally[s], 1, reason: '${s.file}: ${s.text} (${s.reason})');
      }
    });

    test('the helpers draw no line at a width of 0', () {
      const Color c = Color(0xFF102030);
      const BorderRadius r = BorderRadius.all(Radius.circular(6.0));
      expect(themeBorderSide(c, 0.0), BorderSide.none);
      expect(themeBorderSide(c, -1.0), BorderSide.none);
      expect(themeBorderSide(c, 2.0), const BorderSide(color: c, width: 2.0));
      expect(themeBorderAll(c, 0.0), const Border());
      expect(themeBorderAll(c, 1.0), Border.all(color: c));
      expect(themeTableBorder(c, 0.0, r), const TableBorder(borderRadius: r));
      expect(
        themeTableBorder(c, 1.0, r),
        TableBorder.all(color: c, borderRadius: r),
      );
      expect(themeDrawsLine(0.0), isFalse);
      expect(themeDrawsLine(0.5), isTrue);
    });

    for (final _WidthCase c in _viewWidthCases) {
      testWidgets('the view draws ${c.name} at its default width', (
        WidgetTester tester,
      ) async {
        await _pumpView(tester, c.markdown, _lineTheme);
        expect(
          tester.renderObject(find.byType(MarkdownView)),
          _paintIn(c.colours),
        );
      });

      testWidgets('the view draws no line for ${c.name} at 0', (
        WidgetTester tester,
      ) async {
        await _pumpView(tester, c.markdown, c.zero(_lineTheme));
        expect(tester.takeException(), isNull);
        expect(_zeroSidesNotNone(tester), isEmpty);
        expect(
          tester.renderObject(find.byType(MarkdownView)),
          _noStrokeIn(c.colours),
        );
      });
    }

    for (final _WidthCase c in _canvasWidthCases) {
      testWidgets('the streaming canvas draws ${c.name} at its default width', (
        WidgetTester tester,
      ) async {
        final RenderMarkdownStreamingCanvas canvas = await _pumpCanvas(
          tester,
          c.markdown,
          _lineTheme,
        );
        expect(canvas, _paintIn(c.colours));
      });

      testWidgets('the streaming canvas draws no line for ${c.name} at 0', (
        WidgetTester tester,
      ) async {
        final RenderMarkdownStreamingCanvas canvas = await _pumpCanvas(
          tester,
          c.markdown,
          c.zero(_lineTheme),
        );
        expect(tester.takeException(), isNull);
        expect(canvas, _noStrokeIn(c.colours));
      });
    }

    MarkdownThemeData zeroFocus(MarkdownThemeData t) => t.copyWith(
      chromeMetrics: t.chromeMetrics.copyWith(focusBorderWidth: 0.0),
    );

    for (final bool zero in <bool>[false, true]) {
      final String at = zero ? 'at 0' : 'at its default width';
      testWidgets('a focused overflowing code block\'s ring, $at', (
        WidgetTester tester,
      ) async {
        await _pumpOverflowingCode(
          tester,
          zero ? zeroFocus(_lineTheme) : _lineTheme,
        );
        final RenderHorizontalOverflowBox box = tester
            .renderObject<RenderHorizontalOverflowBox>(
              find.byType(MarkdownHorizontalOverflowBox),
            );
        await _tabUntil(tester, () => box.debugHasKeyboardFocus);
        expect(
          box,
          zero
              ? _noStrokeIn(const <Color>[_accentColour])
              : _paintIn(const <Color>[_accentColour]),
        );
      });

      testWidgets('a focused action\'s border, $at', (
        WidgetTester tester,
      ) async {
        await _pumpOverflowingCode(
          tester,
          zero ? zeroFocus(_lineTheme) : _lineTheme,
        );
        await _tabUntil(tester, () => _focusedActionDecoration(tester) != null);
        final Border border =
            _focusedActionDecoration(tester)!.border! as Border;
        final RenderObject view = tester.renderObject(
          find.byType(MarkdownView),
        );
        if (zero) {
          expect(border.top, BorderSide.none);
          expect(border.isUniform, isTrue);
          expect(_zeroSidesNotNone(tester), isEmpty);
          expect(view, _noStrokeIn(const <Color>[_accentColour]));
        } else {
          expect(border.top.color, _accentColour);
          expect(view, _paintIn(const <Color>[_accentColour]));
        }
      });
    }
  });
}
