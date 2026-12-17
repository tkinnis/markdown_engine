import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:markdown_engine/markdown_engine.dart' show FigureBlockNode;
import 'package:markdown_engine_flutter/markdown_engine_flutter.dart';
import 'package:markdown_engine_flutter/src/design_values.dart';
import 'package:markdown_engine_flutter/src/fast_text.dart'
    show FastMarkdownText, RenderHorizontalOverflowBox;
import 'package:markdown_engine_flutter/src/flow_padding.dart';
import 'package:markdown_engine_flutter/src/inline_renderer.dart'
    show MarkdownInteractiveAction;
import 'package:markdown_engine_flutter/src/streaming_canvas.dart'
    show MarkdownStreamingCanvasLeaf, RenderMarkdownStreamingCanvas;
import 'package:markdown_engine_flutter/src/table_span_layout.dart'
    show MarkdownTable, RenderMarkdownTable;
import 'package:markdown_engine_flutter/src/theme.dart'
    show themeBorderAll, themeBorderSide, themeDrawsLine, themeTableBorder;
import 'package:tex_math_flutter/tex_math_flutter.dart'
    show TexMath, TexMathErrorWidget;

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
  for (final RichText w in tester.widgetList<RichText>(
    find.byWidgetPredicate((Widget w) => w is RichText),
  ))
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

/// Every side of a [BoxDecoration]'s [Border] or [BorderDirectional] in the
/// tree, on a [DecoratedBox] or a [MarkdownFlowPadding], whose width is 0 and
/// that is not [BorderSide.none], the side the width helpers give a width of
/// 0: Flutter paints a solid side of width 0 as a hairline.
List<String> _zeroSidesNotNone(WidgetTester tester) {
  final List<String> found = <String>[];
  void check(String where, Map<String, BorderSide> sides) {
    for (final MapEntry<String, BorderSide> e in sides.entries) {
      if (e.value.width == 0.0 && e.value != BorderSide.none) {
        found.add('$where.${e.key}');
      }
    }
  }

  final List<Decoration> decorations = <Decoration>[
    for (final DecoratedBox box in tester.widgetList<DecoratedBox>(
      find.byType(DecoratedBox),
    ))
      box.decoration,
    for (final MarkdownFlowPadding box
        in tester.widgetList<MarkdownFlowPadding>(
          find.byType(MarkdownFlowPadding),
        ))
      ?box.decoration,
  ];
  for (final Decoration d in decorations) {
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

/// A theme token quoted in a Look row of `doc/API_MANUAL.md`.
///
/// Metric, scale, and weight tokens (`colourToken: false`) must agree across
/// all five public [MarkdownThemeData] constructors and the `const` metrics
/// classes. Colour tokens (`colourToken: true`) differ between light and dark
/// constructors by design and name the constructor whose value is quoted.
final class _QuotedToken {
  const _QuotedToken(
    this.tokenName,
    this.read, {
    this.colourToken = false,
    this.colourSource,
    this.colourConstructorName,
    this.darkColourSource,
  }) : assert(
         colourToken
             ? colourSource != null && colourConstructorName != null
             : colourSource == null &&
                   colourConstructorName == null &&
                   darkColourSource == null,
       );

  final String tokenName;
  final Object? Function(MarkdownThemeData) read;
  final bool colourToken;
  final MarkdownThemeData? colourSource;
  final String? colourConstructorName;
  final MarkdownThemeData? darkColourSource;
}

/// How closely a Look row's documented recipe matches GitHub's stylesheet.
enum _RecipeKind { full, partial, builder, notAdjustable }

/// Derives the [_RecipeKind] from a manual Look row's recipe cell text.
_RecipeKind _recipeKindOfCell(String cell) {
  final String trimmed = cell.trim();
  if (trimmed == 'Not adjustable') {
    return _RecipeKind.notAdjustable;
  }
  if (trimmed.startsWith('Partial:')) {
    return _RecipeKind.partial;
  }
  if (trimmed.startsWith('Builder:')) {
    return _RecipeKind.builder;
  }
  return _RecipeKind.full;
}

final RegExp _whitespaceRuns = RegExp(r'\s+');

String _collapseWhitespace(String text) =>
    text.trim().replaceAll(_whitespaceRuns, ' ');

/// One documented row in the `##### Look` table of `doc/API_MANUAL.md`, paired
/// with its quoted tokens, recipe snippets, default-theme measurement, recipe
/// measurement, and `toCss()` probe.
final class _LookRow {
  _LookRow({
    required this.id,
    required this.tokens,
    required this.recipeKind,
    required this.recipeQuotes,
    required this.measureDefault,
    this.measureRecipe,
    required this.cssProbe,
  }) : assert(
         recipeKind == _RecipeKind.notAdjustable
             ? measureRecipe == null && recipeQuotes.isEmpty
             : measureRecipe != null && recipeQuotes.isNotEmpty,
       );

  final String id;
  final List<_QuotedToken> tokens;
  final _RecipeKind recipeKind;
  final List<String> recipeQuotes;
  final Future<void> Function(WidgetTester tester) measureDefault;
  final Future<void> Function(WidgetTester tester)? measureRecipe;
  final void Function(String css) cssProbe;
}

/// One row parsed from the `##### Look` table in `doc/API_MANUAL.md`.
final class _ManualLookRow {
  const _ManualLookRow({
    required this.id,
    required this.construct,
    required this.githubStylesheet,
    required this.defaultTheme,
    required this.recipe,
  });

  final String id;
  final String construct;
  final String githubStylesheet;
  final String defaultTheme;
  final String recipe;
}

File _apiManualFile() => File('../../doc/API_MANUAL.md');

/// Splits a trimmed Markdown table row into trimmed cell strings, keeping pipes
/// inside backtick code spans intact.
List<String> _splitMarkdownTableRow(String line) {
  final List<String> cells = <String>[];
  final StringBuffer current = StringBuffer();
  bool inCode = false;
  for (int i = 1; i < line.length; i++) {
    final String ch = line[i];
    if (ch == '`') {
      inCode = !inCode;
      current.write(ch);
    } else if (ch == '|' && !inCode) {
      cells.add(current.toString().trim());
      current.clear();
    } else {
      current.write(ch);
    }
  }
  return cells;
}

/// Parses every data row of the `##### Look` table under
/// `#### Differences From GitHub` in [manualMarkdown].
List<_ManualLookRow> _parseManualLookTable(String manualMarkdown) {
  final List<String> lines = manualMarkdown.split('\n');
  bool inDifferences = false;
  bool inLook = false;
  final List<_ManualLookRow> rows = <_ManualLookRow>[];

  for (final String rawLine in lines) {
    final String line = rawLine.trim();
    if (!inDifferences) {
      if (line == '#### Differences From GitHub') {
        inDifferences = true;
      }
      continue;
    }
    if (!inLook) {
      if (line == '##### Look') {
        inLook = true;
      }
      continue;
    }
    if (line.startsWith('#')) {
      break;
    }
    if (!line.startsWith('|')) {
      continue;
    }
    final List<String> cells = _splitMarkdownTableRow(line);
    if (cells[0] == 'Id' || cells[0].startsWith(':---')) {
      continue;
    }
    final String rawId = cells[0];
    assert(rawId.startsWith('`') && rawId.endsWith('`') && rawId.length >= 2);
    final String id = rawId.substring(1, rawId.length - 1);
    rows.add(
      _ManualLookRow(
        id: id,
        construct: cells[1],
        githubStylesheet: cells[2],
        defaultTheme: cells[3],
        recipe: cells[4],
      ),
    );
  }
  return rows;
}

/// Compares parsed manual Look rows against the test model rows and returns a
/// list of mismatch descriptions (empty when both match in membership,
/// uniqueness, and order).
List<String> _findLookTableMismatches(
  List<_ManualLookRow> manualRows,
  List<_LookRow> modelRows,
) {
  final List<String> errors = <String>[];
  final List<String> manualIds = <String>[
    for (final _ManualLookRow r in manualRows) r.id,
  ];
  final List<String> modelIds = <String>[
    for (final _LookRow r in modelRows) r.id,
  ];
  final Set<String> manualSet = <String>{};
  final Set<String> manualDuplicates = <String>{};
  for (final String id in manualIds) {
    if (!manualSet.add(id) && manualDuplicates.add(id)) {
      errors.add('manual Look row "$id" is listed more than once');
    }
  }
  final Set<String> modelSet = <String>{};
  final Set<String> modelDuplicates = <String>{};
  for (final String id in modelIds) {
    if (!modelSet.add(id) && modelDuplicates.add(id)) {
      errors.add('model Look row "$id" is listed more than once');
    }
  }

  for (final String id in manualSet) {
    if (!modelSet.contains(id)) {
      errors.add('manual Look row "$id" has no model entry');
    }
  }
  for (final String id in modelSet) {
    if (!manualSet.contains(id)) {
      errors.add('model Look row "$id" is missing from doc/API_MANUAL.md');
    }
  }
  if (manualIds.length == modelIds.length) {
    for (int i = 0; i < manualIds.length; i++) {
      if (manualIds[i] != modelIds[i]) {
        errors.add(
          'Look row order differs at index $i: manual has "${manualIds[i]}", '
          'model has "${modelIds[i]}"',
        );
        break;
      }
    }
  }
  return errors;
}

final RegExp _quotedTokenPairPattern = RegExp(r'`([^`]+)`\s*\(`([^`]+)`\)');
final RegExp _darkQuotedColorPattern = RegExp(
  r'\(`(Color\(0x[0-9A-Fa-f]{8}\))`\s+in\s+`MarkdownThemeData\.dark\(\)`\)',
);

List<({String token, String value})> _parseQuotedTokenPairs(String cell) =>
    <({String token, String value})>[
      for (final RegExpMatch m in _quotedTokenPairPattern.allMatches(cell))
        (token: m.group(1)!, value: m.group(2)!),
    ];

String _formatQuotedValue(Object? value) {
  if (value == null) {
    return 'null';
  }
  if (value is Color) {
    final String hex = value
        .toARGB32()
        .toRadixString(16)
        .toUpperCase()
        .padLeft(8, '0');
    return 'Color(0x$hex)';
  }
  if (value is FontWeight) {
    return 'FontWeight.w${value.value}';
  }
  return value.toString();
}

/// Extracts the declaration block for [selector] from a `toCss()` stylesheet.
String _cssRuleBlock(String css, String selector) {
  final List<String> lines = css.split('\n');
  final String prefix = '$selector {';
  for (int i = 0; i < lines.length; i++) {
    final String line = lines[i];
    if (line.startsWith(prefix)) {
      if (line.trimRight().endsWith('}')) {
        return line;
      }
      final StringBuffer buf = StringBuffer()..writeln(line);
      for (int j = i + 1; j < lines.length; j++) {
        buf.writeln(lines[j]);
        if (lines[j].trim() == '}') {
          return buf.toString();
        }
      }
    }
  }
  fail('CSS selector "$selector" not found in toCss() output');
}

/// Pumps [markdown] inside a top-left-aligned fixed-size [MarkdownView] so
/// layout coordinates and text styles can be measured deterministically.
Future<void> _pumpLookView(
  WidgetTester tester,
  String markdown, {
  MarkdownThemeData theme = const MarkdownThemeData.light(),
  MarkdownOptions? options,
  MarkdownBuilderDelegates delegates = const MarkdownBuilderDelegates(),
  bool selectable = true,
  double width = 600.0,
  double height = 800.0,
}) async {
  await tester.pumpWidget(
    MaterialApp(
      home: Scaffold(
        body: Align(
          alignment: Alignment.topLeft,
          child: SizedBox(
            width: width,
            height: height,
            child: MarkdownView(
              markdown,
              theme: theme,
              options: options,
              delegates: delegates,
              selectable: selectable,
            ),
          ),
        ),
      ),
    ),
  );
  await tester.pump();
}

bool _containsFigureBlock(List<MarkdownBlockNode> blocks) {
  for (final MarkdownBlockNode block in blocks) {
    if (block is FigureBlockNode) {
      return true;
    }
    if (block is HtmlBlockNode && _containsFigureBlock(block.resolvedBlocks)) {
      return true;
    }
  }
  return false;
}

const MarkdownThemeData _lightTheme = MarkdownThemeData.light();
const MarkdownThemeData _darkTheme = MarkdownThemeData.dark();

final MarkdownBuilderDelegates _figureImageDelegates = MarkdownBuilderDelegates(
  imageBuilder: (BuildContext _, ImageNode node) => SizedBox(
    key: ValueKey<String>('figure-img-${node.alt}'),
    width: 20.0,
    height: 10.0,
  ),
);

final List<_LookRow> _lookRows = <_LookRow>[
  _LookRow(
    id: 'footnote-section',
    tokens: <_QuotedToken>[
      _QuotedToken(
        'blockMetrics.footnoteFontScale',
        (MarkdownThemeData t) => t.blockMetrics.footnoteFontScale,
      ),
      _QuotedToken(
        'footnoteForeground',
        (MarkdownThemeData t) => t.footnoteForeground,
      ),
      _QuotedToken(
        'blockMetrics.footnoteRuleThickness',
        (MarkdownThemeData t) => t.blockMetrics.footnoteRuleThickness,
      ),
      _QuotedToken(
        'blockMetrics.footnoteRuleTopPadding',
        (MarkdownThemeData t) => t.blockMetrics.footnoteRuleTopPadding,
      ),
      _QuotedToken(
        'blockMetrics.footnoteRuleBottomPadding',
        (MarkdownThemeData t) => t.blockMetrics.footnoteRuleBottomPadding,
      ),
    ],
    recipeKind: _RecipeKind.full,
    recipeQuotes: const <String>[
      'blockMetrics: MarkdownBlockMetrics(footnoteFontScale: 0.75)',
      'footnoteForeground: theme.muted',
    ],
    measureDefault: (WidgetTester tester) async {
      await _pumpLookView(tester, 'Body[^1]\n\n[^1]: Note text.');
      final _Leaf note = _leafWithText(_widgetLeaves(tester), 'Note text.');
      expect(note.style.fontSize, closeTo(14.4, 1e-6));
      expect(note.style.color, _lightTheme.foreground);
      expect(_lightTheme.effectiveFootnoteForeground, const Color(0xFF0F172A));

      final Finder ruleFinder = find.byWidgetPredicate(
        (Widget w) =>
            w is Container &&
            w.color == _lightTheme.border &&
            w.constraints?.minHeight == 1.0 &&
            w.constraints?.maxHeight == 1.0,
      );
      expect(ruleFinder, findsOneWidget);
      expect(tester.getSize(ruleFinder).height, 1.0);
      final Padding rulePadding = tester.widget<Padding>(
        find.ancestor(of: ruleFinder, matching: find.byType(Padding)).first,
      );
      expect(
        rulePadding.padding,
        const EdgeInsets.only(top: 8.0, bottom: 10.0),
      );
    },
    measureRecipe: (WidgetTester tester) async {
      final MarkdownThemeData recipeTheme = _lightTheme.copyWith(
        blockMetrics: const MarkdownBlockMetrics(footnoteFontScale: 0.75),
        footnoteForeground: _lightTheme.muted,
      );
      await _pumpLookView(
        tester,
        'Body[^1]\n\n[^1]: Note text.',
        theme: recipeTheme,
      );
      final _Leaf note = _leafWithText(_widgetLeaves(tester), 'Note text.');
      expect(note.style.fontSize, closeTo(12.0, 1e-6));
      expect(note.style.color, _lightTheme.muted);
    },
    cssProbe: (String css) {
      final String block = _cssRuleBlock(css, 'section.footnotes');
      expect(block, contains('margin-top: 8px;'));
      expect(block, contains('padding-top: 10px;'));
      expect(block, contains('border-top: 1px solid var(--md-border);'));
      expect(block, contains('color: var(--md-footnote-fg);'));
      expect(block, contains('font-size: 14.4px;'));
      expect(
        _cssRuleBlock(css, ':root'),
        contains('--md-footnote-fg: #0f172a;'),
      );
    },
  ),
  _LookRow(
    id: 'details',
    tokens: <_QuotedToken>[
      _QuotedToken(
        'chromeMetrics.cardBorderWidth',
        (MarkdownThemeData t) => t.chromeMetrics.cardBorderWidth,
      ),
      _QuotedToken(
        'chromeMetrics.cardBorderRadius',
        (MarkdownThemeData t) => t.chromeMetrics.cardBorderRadius,
      ),
      _QuotedToken(
        'chromeMetrics.detailsSummaryPaddingHorizontal',
        (MarkdownThemeData t) =>
            t.chromeMetrics.detailsSummaryPaddingHorizontal,
      ),
      _QuotedToken(
        'chromeMetrics.detailsSummaryPaddingVertical',
        (MarkdownThemeData t) => t.chromeMetrics.detailsSummaryPaddingVertical,
      ),
      _QuotedToken(
        'chromeMetrics.detailsChevronWidth',
        (MarkdownThemeData t) => t.chromeMetrics.detailsChevronWidth,
      ),
      _QuotedToken(
        'chromeMetrics.detailsChevronGap',
        (MarkdownThemeData t) => t.chromeMetrics.detailsChevronGap,
      ),
      _QuotedToken(
        'chromeMetrics.detailsBodyPadding',
        (MarkdownThemeData t) => t.chromeMetrics.detailsBodyPadding,
      ),
    ],
    recipeKind: _RecipeKind.partial,
    recipeQuotes: const <String>[
      'chromeMetrics: MarkdownChromeMetrics('
          'cardBorderWidth: 0, cardBorderRadius: 0, '
          'detailsSummaryPaddingHorizontal: 0, '
          'detailsSummaryPaddingVertical: 0, detailsBodyPadding: 0)',
    ],
    measureDefault: (WidgetTester tester) async {
      await _pumpLookView(
        tester,
        '<details><summary>More info</summary>\n\nHidden body\n\n</details>',
      );
      expect(find.text('▸'), findsOneWidget);
      await tester.tap(find.byType(MarkdownInteractiveAction));
      await tester.pump();
      expect(find.text('▾'), findsOneWidget);
      expect(find.text('Hidden body'), findsOneWidget);

      final MarkdownFlowPadding card = tester.widget<MarkdownFlowPadding>(
        find
            .ancestor(
              of: find.byType(MarkdownInteractiveAction),
              matching: find.byWidgetPredicate(
                (Widget w) => w is MarkdownFlowPadding && w.decoration != null,
              ),
            )
            .first,
      );
      final BoxDecoration deco = card.decoration!;
      expect(deco.borderRadius, BorderRadius.circular(8.0));
      expect(deco.border, Border.all(color: _lightTheme.border, width: 1.0));
      expect(card.padding, const EdgeInsets.all(1.0));

      final Finder dividerFinder = find.descendant(
        of: find.byType(MarkdownView),
        matching: find.byWidgetPredicate(
          (Widget w) =>
              w is Container &&
              w.color == _lightTheme.border &&
              w.constraints?.maxHeight == 1.0,
        ),
      );
      expect(dividerFinder, findsOneWidget);
      expect(tester.getSize(dividerFinder).height, 1.0);

      final MarkdownInteractiveAction summaryAction = tester
          .widget<MarkdownInteractiveAction>(
            find.byType(MarkdownInteractiveAction),
          );
      final MarkdownFlowPadding summaryPad =
          summaryAction.child as MarkdownFlowPadding;
      expect(
        summaryPad.padding,
        const EdgeInsets.symmetric(horizontal: 12.0, vertical: 10.0),
      );

      final _Leaf summary = _leafWithText(_widgetLeaves(tester), 'More info');
      expect(summary.style.fontWeight, FontWeight.w400);

      final Finder chevronBox = find
          .ancestor(of: find.text('▾'), matching: find.byType(SizedBox))
          .first;
      expect(tester.getSize(chevronBox).width, 18.0);
      expect(
        tester.getTopLeft(find.text('More info')).dx -
            tester.getTopRight(chevronBox).dx,
        closeTo(4.0, 1e-6),
      );

      final MarkdownFlowPadding bodyPad = tester.widget<MarkdownFlowPadding>(
        find
            .ancestor(
              of: find.text('Hidden body'),
              matching: find.byType(MarkdownFlowPadding),
            )
            .first,
      );
      expect(bodyPad.padding, const EdgeInsets.all(12.0));
    },
    measureRecipe: (WidgetTester tester) async {
      final MarkdownThemeData recipeTheme = _lightTheme.copyWith(
        chromeMetrics: const MarkdownChromeMetrics(
          cardBorderWidth: 0.0,
          cardBorderRadius: 0.0,
          detailsSummaryPaddingHorizontal: 0.0,
          detailsSummaryPaddingVertical: 0.0,
          detailsBodyPadding: 0.0,
        ),
      );
      await _pumpLookView(
        tester,
        '<details><summary>More info</summary>\n\nHidden body\n\n</details>',
        theme: recipeTheme,
      );
      await tester.tap(find.byType(MarkdownInteractiveAction));
      await tester.pump();

      final MarkdownFlowPadding card = tester.widget<MarkdownFlowPadding>(
        find
            .ancestor(
              of: find.byType(MarkdownInteractiveAction),
              matching: find.byWidgetPredicate(
                (Widget w) => w is MarkdownFlowPadding && w.decoration != null,
              ),
            )
            .first,
      );
      final BoxDecoration deco = card.decoration!;
      expect(deco.borderRadius, BorderRadius.zero);
      final Border border = deco.border! as Border;
      expect(border.top, BorderSide.none);
      expect(card.padding, EdgeInsets.zero);
      expect(border.isUniform, isTrue);
      expect(_zeroSidesNotNone(tester), isEmpty);
      expect(
        tester.renderObject(find.byType(MarkdownView)),
        _noStrokeIn(<Color>[_lightTheme.border]),
      );

      // Mutation: in block_renderer.dart change
      // `Container(height: chrome.cardBorderWidth, color: theme.border)` to
      // `Container(height: 1.0, color: theme.border)`.
      final Finder dividerContainers = find.descendant(
        of: find.byType(MarkdownView),
        matching: find.byWidgetPredicate(
          (Widget w) => w is Container && w.color == _lightTheme.border,
        ),
      );
      for (final Container container in tester.widgetList<Container>(
        dividerContainers,
      )) {
        expect(tester.getSize(find.byWidget(container)).height, 0.0);
      }

      final MarkdownInteractiveAction summaryAction = tester
          .widget<MarkdownInteractiveAction>(
            find.byType(MarkdownInteractiveAction),
          );
      final MarkdownFlowPadding summaryPad =
          summaryAction.child as MarkdownFlowPadding;
      expect(summaryPad.padding, EdgeInsets.zero);

      final MarkdownFlowPadding bodyPad = tester.widget<MarkdownFlowPadding>(
        find
            .ancestor(
              of: find.text('Hidden body'),
              matching: find.byType(MarkdownFlowPadding),
            )
            .first,
      );
      expect(bodyPad.padding, EdgeInsets.zero);

      // Fixed part of the partial recipe: the chevron box stays 18 px + 4 px gap.
      final Finder chevronBox = find
          .ancestor(of: find.text('▾'), matching: find.byType(SizedBox))
          .first;
      expect(tester.getSize(chevronBox).width, 18.0);
      expect(
        tester.getTopLeft(find.text('More info')).dx -
            tester.getTopRight(chevronBox).dx,
        closeTo(4.0, 1e-6),
      );
    },
    cssProbe: (String css) {
      final String details = _cssRuleBlock(css, 'details');
      expect(details, contains('border: 1px solid var(--md-border);'));
      expect(details, contains('border-radius: 8px;'));
      expect(details, contains('padding: 12px;'));
      final String summary = _cssRuleBlock(css, 'summary');
      expect(summary, contains('font-weight: 400;'));
      expect(summary, contains('padding: 10px 12px;'));
    },
  ),
  _LookRow(
    id: 'ordered-markers',
    tokens: <_QuotedToken>[
      _QuotedToken(
        'listMetrics.orderedMarkerMinWidth',
        (MarkdownThemeData t) => t.listMetrics.orderedMarkerMinWidth,
      ),
      _QuotedToken(
        'listMetrics.orderedMarkerCharWidthFactor',
        (MarkdownThemeData t) => t.listMetrics.orderedMarkerCharWidthFactor,
      ),
    ],
    recipeKind: _RecipeKind.notAdjustable,
    recipeQuotes: const <String>[],
    measureDefault: (WidgetTester tester) async {
      await _pumpLookView(
        tester,
        '1. Outer\n   1. Middle\n      1. Inner\n\n1) Paren',
      );
      final Finder dotMarkers = find.text('1.');
      final Finder parenMarker = find.text('1)');
      expect(dotMarkers, findsNWidgets(3));
      expect(parenMarker, findsOneWidget);

      for (int i = 0; i < 3; i++) {
        final Finder box = find
            .ancestor(of: dotMarkers.at(i), matching: find.byType(SizedBox))
            .first;
        expect(tester.getSize(box).width, 26.0);
      }
      final Finder parenBox = find
          .ancestor(of: parenMarker, matching: find.byType(SizedBox))
          .first;
      expect(tester.getSize(parenBox).width, 26.0);
    },
    cssProbe: (String css) {
      expect(_cssRuleBlock(css, 'ol'), contains('padding-inline-start: 34px;'));
    },
  ),
  _LookRow(
    id: 'display-math',
    tokens: <_QuotedToken>[
      _QuotedToken(
        'chromeMetrics.mathBlockBackgroundAlpha',
        (MarkdownThemeData t) => t.chromeMetrics.mathBlockBackgroundAlpha,
      ),
      _QuotedToken(
        'chromeMetrics.mathBlockPaddingHorizontal',
        (MarkdownThemeData t) => t.chromeMetrics.mathBlockPaddingHorizontal,
      ),
      _QuotedToken(
        'chromeMetrics.mathBlockPaddingVertical',
        (MarkdownThemeData t) => t.chromeMetrics.mathBlockPaddingVertical,
      ),
      _QuotedToken(
        'chromeMetrics.cardBorderWidth',
        (MarkdownThemeData t) => t.chromeMetrics.cardBorderWidth,
      ),
      _QuotedToken(
        'chromeMetrics.cardBorderRadius',
        (MarkdownThemeData t) => t.chromeMetrics.cardBorderRadius,
      ),
    ],
    recipeKind: _RecipeKind.full,
    recipeQuotes: const <String>[
      'chromeMetrics: MarkdownChromeMetrics('
          'mathBlockBackgroundAlpha: 0, mathBlockPaddingHorizontal: 0, '
          'mathBlockPaddingVertical: 0, cardBorderWidth: 0)',
      'mathBlockBuilder',
    ],
    measureDefault: (WidgetTester tester) async {
      await _pumpLookView(tester, '\$\$\nx^2 + 1\n\$\$');
      await tester.pumpAndSettle();
      expect(find.byType(TexMath), findsOneWidget);

      final Container card = tester.widget<Container>(
        find
            .ancestor(
              of: find.byType(TexMath),
              matching: find.byType(Container),
            )
            .first,
      );
      expect(
        card.padding,
        const EdgeInsets.symmetric(horizontal: 14.0, vertical: 12.0),
      );
      final BoxDecoration deco = card.decoration! as BoxDecoration;
      expect(deco.borderRadius, BorderRadius.circular(8.0));
      expect(deco.border, Border.all(color: _lightTheme.border, width: 1.0));
      expect(deco.color, _lightTheme.codeBackground.withValues(alpha: 0.7));
      expect(deco.color!.a, closeTo(0.7, 1e-2));
    },
    measureRecipe: (WidgetTester tester) async {
      final MarkdownThemeData recipeTheme = _lightTheme.copyWith(
        chromeMetrics: const MarkdownChromeMetrics(
          mathBlockBackgroundAlpha: 0.0,
          mathBlockPaddingHorizontal: 0.0,
          mathBlockPaddingVertical: 0.0,
          cardBorderWidth: 0.0,
        ),
      );
      await _pumpLookView(tester, '\$\$\nx^2 + 1\n\$\$', theme: recipeTheme);
      await tester.pumpAndSettle();

      final Container card = tester.widget<Container>(
        find
            .ancestor(
              of: find.byType(TexMath),
              matching: find.byType(Container),
            )
            .first,
      );
      expect(card.padding, EdgeInsets.zero);
      final BoxDecoration deco = card.decoration! as BoxDecoration;
      expect(deco.color!.a, 0.0);
      final Border border = deco.border! as Border;
      expect(border.top, BorderSide.none);
      expect(border.isUniform, isTrue);
      expect(_zeroSidesNotNone(tester), isEmpty);
      expect(
        tester.renderObject(find.byType(MarkdownView)),
        _noStrokeIn(<Color>[_lightTheme.border]),
      );

      // Builder alternative replaces the card completely.
      await _pumpLookView(
        tester,
        '\$\$\nx^2 + 1\n\$\$',
        delegates: MarkdownBuilderDelegates(
          mathBlockBuilder: (BuildContext _, MathBlockNode node) =>
              Text('custom-math:${node.latex.trim()}'),
        ),
      );
      expect(find.text('custom-math:x^2 + 1'), findsOneWidget);
      expect(find.byType(TexMath), findsNothing);
      expect(
        find.descendant(
          of: find.byType(MarkdownView),
          matching: find.byType(Container),
        ),
        findsNothing,
      );
    },
    cssProbe: (String css) {
      final String block = _cssRuleBlock(css, '.math-display');
      expect(block, contains('padding: 12px 14px;'));
      expect(block, contains('border-radius: 8px;'));
      expect(block, contains('border: 1px solid var(--md-border);'));
    },
  ),
  _LookRow(
    id: 'alerts',
    tokens: <_QuotedToken>[
      _QuotedToken(
        'blockMetrics.alertBorderWidth',
        (MarkdownThemeData t) => t.blockMetrics.alertBorderWidth,
      ),
      _QuotedToken(
        'blockMetrics.alertBorderRadius',
        (MarkdownThemeData t) => t.blockMetrics.alertBorderRadius,
      ),
      _QuotedToken(
        'blockMetrics.alertPaddingStart',
        (MarkdownThemeData t) => t.blockMetrics.alertPaddingStart,
      ),
      _QuotedToken(
        'blockMetrics.alertPaddingEnd',
        (MarkdownThemeData t) => t.blockMetrics.alertPaddingEnd,
      ),
      _QuotedToken(
        'blockMetrics.alertPaddingTop',
        (MarkdownThemeData t) => t.blockMetrics.alertPaddingTop,
      ),
      _QuotedToken(
        'blockMetrics.alertPaddingBottom',
        (MarkdownThemeData t) => t.blockMetrics.alertPaddingBottom,
      ),
      _QuotedToken(
        'blockMetrics.alertIconBadgeSize',
        (MarkdownThemeData t) => t.blockMetrics.alertIconBadgeSize,
      ),
      _QuotedToken(
        'blockMetrics.alertIconBadgeFillAlpha',
        (MarkdownThemeData t) => t.blockMetrics.alertIconBadgeFillAlpha,
      ),
      _QuotedToken(
        'blockMetrics.alertHeaderGap',
        (MarkdownThemeData t) => t.blockMetrics.alertHeaderGap,
      ),
      _QuotedToken(
        'blockMetrics.alertTitleFontScale',
        (MarkdownThemeData t) => t.blockMetrics.alertTitleFontScale,
      ),
      _QuotedToken(
        'blockMetrics.alertBodySpacing',
        (MarkdownThemeData t) => t.blockMetrics.alertBodySpacing,
      ),
    ],
    recipeKind: _RecipeKind.partial,
    recipeQuotes: const <String>[
      'transparent',
      'MarkdownAlertColors.background',
      'blockMetrics: MarkdownBlockMetrics('
          'alertBorderRadius: 0, alertPaddingTop: 8, alertPaddingBottom: 8, '
          'alertPaddingStart: 16, alertPaddingEnd: 16, '
          'alertIconBadgeFillAlpha: 0)',
      '700',
      'alertBuilder',
    ],
    measureDefault: (WidgetTester tester) async {
      await _pumpLookView(tester, '> [!NOTE]\n> Alert body');
      final MarkdownAlertColors noteColors = _lightTheme.alertPalette.note;

      final MarkdownFlowPadding card = tester.widget<MarkdownFlowPadding>(
        find
            .ancestor(
              of: find.text('Note'),
              matching: find.byType(MarkdownFlowPadding),
            )
            .first,
      );
      // The 4 px start border and the 14 px start padding, the border
      // counted once.
      expect(
        card.padding,
        const EdgeInsetsDirectional.fromSTEB(18.0, 10.0, 14.0, 12.0),
      );
      final BoxDecoration deco = card.decoration!;
      expect(deco.color, noteColors.background);
      expect(
        deco.borderRadius,
        const BorderRadiusDirectional.only(
          topEnd: Radius.circular(8.0),
          bottomEnd: Radius.circular(8.0),
        ),
      );
      expect(
        deco.border,
        BorderDirectional(
          start: BorderSide(color: noteColors.border, width: 4.0),
        ),
      );

      final Finder badgeFinder = find
          .ancestor(of: find.text('i'), matching: find.byType(Container))
          .first;
      expect(tester.getSize(badgeFinder), const Size(20.0, 20.0));
      final BoxDecoration badgeDeco =
          tester.widget<Container>(badgeFinder).decoration! as BoxDecoration;
      expect(badgeDeco.shape, BoxShape.circle);
      expect(badgeDeco.color, noteColors.border.withValues(alpha: 0.18));

      final Text title = tester.widget<Text>(find.text('Note'));
      expect(title.style!.fontSize, closeTo(15.04, 1e-6));
      expect(title.style!.fontWeight, FontWeight.w700);
    },
    measureRecipe: (WidgetTester tester) async {
      final MarkdownAlertPalette transparentAlerts = MarkdownAlertPalette(
        note: _lightTheme.alertPalette.note.copyWith(
          background: const Color(0x00000000),
        ),
        tip: _lightTheme.alertPalette.tip.copyWith(
          background: const Color(0x00000000),
        ),
        important: _lightTheme.alertPalette.important.copyWith(
          background: const Color(0x00000000),
        ),
        warning: _lightTheme.alertPalette.warning.copyWith(
          background: const Color(0x00000000),
        ),
        caution: _lightTheme.alertPalette.caution.copyWith(
          background: const Color(0x00000000),
        ),
      );
      final MarkdownThemeData recipeTheme = _lightTheme.copyWith(
        alertPalette: transparentAlerts,
        blockMetrics: const MarkdownBlockMetrics(
          alertBorderRadius: 0.0,
          alertPaddingTop: 8.0,
          alertPaddingBottom: 8.0,
          alertPaddingStart: 16.0,
          alertPaddingEnd: 16.0,
          alertIconBadgeFillAlpha: 0.0,
        ),
      );
      await _pumpLookView(
        tester,
        '> [!NOTE]\n> Alert body',
        theme: recipeTheme,
      );

      final MarkdownFlowPadding card = tester.widget<MarkdownFlowPadding>(
        find
            .ancestor(
              of: find.text('Note'),
              matching: find.byType(MarkdownFlowPadding),
            )
            .first,
      );
      // The 4 px start border and the 16 px start padding.
      expect(
        card.padding,
        const EdgeInsetsDirectional.fromSTEB(20.0, 8.0, 16.0, 8.0),
      );
      final BoxDecoration deco = card.decoration!;
      expect(deco.color!.a, 0.0);
      // Mutation: pass BorderRadiusDirectional.only(topEnd: Radius.zero, ...)
      // instead of null when alertBorderRadius <= 0.0 in _buildAlert (triggers
      // BorderDirectional.paint's borderRadius == null assertion and fails
      // this check).
      expect(deco.borderRadius, isNull);
      expect(
        deco.border,
        BorderDirectional(
          start: BorderSide(
            color: _lightTheme.alertPalette.note.border,
            width: 4.0,
          ),
        ),
      );

      final Container badgeBox = tester.widget<Container>(
        find
            .ancestor(of: find.text('i'), matching: find.byType(Container))
            .first,
      );
      final BoxDecoration badgeDeco = badgeBox.decoration! as BoxDecoration;
      expect(badgeDeco.color!.a, 0.0);

      // Fixed parts of the partial recipe: title weight w700 and badge glyph.
      final Text title = tester.widget<Text>(find.text('Note'));
      expect(title.style!.fontWeight, FontWeight.w700);
      expect(find.text('i'), findsOneWidget);

      // Non-default alertBorderRadius branch.
      // Mutation: use Radius.circular(8.0) for the non-default branch in
      // _buildAlert.
      await _pumpLookView(
        tester,
        '> [!NOTE]\n> Alert body',
        theme: _lightTheme.copyWith(
          blockMetrics: const MarkdownBlockMetrics(alertBorderRadius: 12.0),
        ),
      );
      final MarkdownFlowPadding customRadiusCard = tester
          .widget<MarkdownFlowPadding>(
            find
                .ancestor(
                  of: find.text('Note'),
                  matching: find.byType(MarkdownFlowPadding),
                )
                .first,
          );
      final BoxDecoration customRadiusDeco = customRadiusCard.decoration!;
      expect(
        customRadiusDeco.borderRadius,
        const BorderRadiusDirectional.only(
          topEnd: Radius.circular(12.0),
          bottomEnd: Radius.circular(12.0),
        ),
      );

      // Builder alternative replaces the alert chrome completely.
      await _pumpLookView(
        tester,
        '> [!NOTE]\n> Alert body',
        delegates: MarkdownBuilderDelegates(
          alertBuilder: (BuildContext _, AlertNode node, Widget body) => Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            mainAxisSize: MainAxisSize.min,
            children: <Widget>[Text('custom-alert:${node.title}'), body],
          ),
        ),
      );
      expect(find.text('custom-alert:Note'), findsOneWidget);
      expect(find.text('Alert body'), findsOneWidget);
      expect(find.text('i'), findsNothing);
    },
    cssProbe: (String css) {
      final String alert = _cssRuleBlock(css, '.markdown-alert');
      expect(alert, contains('padding-top: 10px;'));
      expect(alert, contains('padding-bottom: 12px;'));
      expect(alert, contains('padding-inline-start: 14px;'));
      expect(alert, contains('padding-inline-end: 14px;'));
      expect(alert, contains('border-start-end-radius: 8px;'));
      expect(alert, contains('border-end-end-radius: 8px;'));
      expect(
        alert,
        contains('border-inline-start: 4px solid var(--md-border);'),
      );
      final String title = _cssRuleBlock(css, '.markdown-alert-title');
      expect(title, contains('font-size: 15.04px;'));
      expect(title, contains('font-weight: 700;'));
      expect(title, contains('margin: 0 0 8px;'));
    },
  ),
  _LookRow(
    id: 'html-dl',
    tokens: <_QuotedToken>[
      _QuotedToken(
        'blockMetrics.definitionIndent',
        (MarkdownThemeData t) => t.blockMetrics.definitionIndent,
      ),
      _QuotedToken(
        'blockMetrics.definitionTopSpacing',
        (MarkdownThemeData t) => t.blockMetrics.definitionTopSpacing,
      ),
      _QuotedToken(
        'blockMetrics.definitionBarWidth',
        (MarkdownThemeData t) => t.blockMetrics.definitionBarWidth,
      ),
      _QuotedToken(
        'blockMetrics.definitionContentPaddingStart',
        (MarkdownThemeData t) => t.blockMetrics.definitionContentPaddingStart,
      ),
      _QuotedToken(
        'blockMetrics.definitionGroupSpacing',
        (MarkdownThemeData t) => t.blockMetrics.definitionGroupSpacing,
      ),
    ],
    recipeKind: _RecipeKind.partial,
    recipeQuotes: const <String>[
      'blockMetrics: MarkdownBlockMetrics('
          'definitionBarWidth: 0, definitionContentPaddingStart: 0, '
          'definitionIndent: 16, definitionGroupSpacing: 16)',
      'definitionListBuilder',
    ],
    measureDefault: (WidgetTester tester) async {
      await _pumpLookView(
        tester,
        '<dl><dt>Term</dt><dd>Desc</dd><dt>Second</dt><dd>More</dd></dl>',
        options: const MarkdownOptions.github(),
      );
      final _Leaf term = _leafWithText(_widgetLeaves(tester), 'Term');
      expect(term.style.fontWeight, FontWeight.w700);
      expect(term.style.fontStyle, isNot(FontStyle.italic));

      final Finder ddFinder = find
          .ancestor(
            of: find.text('Desc'),
            matching: find.byWidgetPredicate(
              (Widget w) => w is MarkdownFlowPadding && w.decoration != null,
            ),
          )
          .first;
      final MarkdownFlowPadding ddBox = tester.widget<MarkdownFlowPadding>(
        ddFinder,
      );
      // The 2 px bar and the 10 px content padding, the bar counted once.
      expect(ddBox.padding, const EdgeInsetsDirectional.only(start: 12.0));
      final BoxDecoration ddDeco = ddBox.decoration!;
      expect(
        ddDeco.border,
        BorderDirectional(
          start: BorderSide(color: _lightTheme.border, width: 2.0),
        ),
      );

      final MarkdownFlowPadding indentPad = tester.widget<MarkdownFlowPadding>(
        find
            .ancestor(of: ddFinder, matching: find.byType(MarkdownFlowPadding))
            .first,
      );
      expect(
        indentPad.padding,
        const EdgeInsetsDirectional.only(start: 16.0, top: 4.0),
      );
      expect(
        tester.getTopLeft(find.text('Desc')).dx -
            tester.getTopLeft(find.text('Term')).dx,
        closeTo(28.0, 1e-6),
      );

      final MarkdownFlowPadding groupPad = tester.widget<MarkdownFlowPadding>(
        find
            .ancestor(
              of: find.text('Term'),
              matching: find.byType(MarkdownFlowPadding),
            )
            .first,
      );
      expect(groupPad.padding, const EdgeInsets.only(bottom: 10.0));
    },
    measureRecipe: (WidgetTester tester) async {
      final MarkdownThemeData recipeTheme = _lightTheme.copyWith(
        blockMetrics: const MarkdownBlockMetrics(
          definitionBarWidth: 0.0,
          definitionContentPaddingStart: 0.0,
          definitionIndent: 16.0,
          definitionGroupSpacing: 16.0,
        ),
      );
      await _pumpLookView(
        tester,
        '<dl><dt>Term</dt><dd>Desc</dd><dt>Second</dt><dd>More</dd></dl>',
        theme: recipeTheme,
        options: const MarkdownOptions.github(),
      );

      final Finder ddFinder = find
          .ancestor(
            of: find.text('Desc'),
            matching: find.byWidgetPredicate(
              (Widget w) => w is MarkdownFlowPadding && w.decoration != null,
            ),
          )
          .first;
      final MarkdownFlowPadding ddBox = tester.widget<MarkdownFlowPadding>(
        ddFinder,
      );
      expect(ddBox.padding, const EdgeInsetsDirectional.only(start: 0.0));
      final BorderDirectional border =
          ddBox.decoration!.border! as BorderDirectional;
      expect(border.start, BorderSide.none);
      expect(_zeroSidesNotNone(tester), isEmpty);
      expect(
        tester.renderObject(find.byType(MarkdownView)),
        _noStrokeIn(<Color>[_lightTheme.border]),
      );
      expect(
        tester.getTopLeft(find.text('Desc')).dx -
            tester.getTopLeft(find.text('Term')).dx,
        closeTo(16.0, 1e-6),
      );

      final MarkdownFlowPadding groupPad = tester.widget<MarkdownFlowPadding>(
        find
            .ancestor(
              of: find.text('Term'),
              matching: find.byType(MarkdownFlowPadding),
            )
            .first,
      );
      expect(groupPad.padding, const EdgeInsets.only(bottom: 16.0));

      // Fixed part of the partial recipe: term stays upright w700 without builder.
      final _Leaf term = _leafWithText(_widgetLeaves(tester), 'Term');
      expect(term.style.fontWeight, FontWeight.w700);
      expect(term.style.fontStyle, isNot(FontStyle.italic));

      // Builder alternative replaces the definition list container.
      await _pumpLookView(
        tester,
        '<dl><dt>Term</dt><dd>Desc</dd><dt>Second</dt><dd>More</dd></dl>',
        options: const MarkdownOptions.github(),
        delegates: MarkdownBuilderDelegates(
          definitionListBuilder: (
            BuildContext _,
            DefinitionListNode node,
            List<Widget> items,
          ) => Text('custom-dl:${node.groups.length}'),
        ),
      );
      expect(find.text('custom-dl:2'), findsOneWidget);
    },
    cssProbe: (String css) {
      expect(_cssRuleBlock(css, 'dt'), contains('font-weight: 700;'));
      final String dd = _cssRuleBlock(css, 'dd');
      expect(dd, contains('margin-top: 4px;'));
      expect(dd, contains('margin-bottom: 10px;'));
      expect(dd, contains('margin-inline-start: 16px;'));
      expect(dd, contains('padding-inline-start: 10px;'));
      expect(dd, contains('border-inline-start: 2px solid var(--md-border);'));
    },
  ),
  _LookRow(
    id: 'image-fallback',
    tokens: <_QuotedToken>[
      _QuotedToken(
        'chromeMetrics.imagePlaceholderPaddingHorizontal',
        (MarkdownThemeData t) =>
            t.chromeMetrics.imagePlaceholderPaddingHorizontal,
      ),
      _QuotedToken(
        'chromeMetrics.imagePlaceholderPaddingVertical',
        (MarkdownThemeData t) =>
            t.chromeMetrics.imagePlaceholderPaddingVertical,
      ),
      _QuotedToken(
        'chromeMetrics.imagePlaceholderTitleFontScale',
        (MarkdownThemeData t) => t.chromeMetrics.imagePlaceholderTitleFontScale,
      ),
      _QuotedToken(
        'chromeMetrics.imagePlaceholderSubtitleFontScale',
        (MarkdownThemeData t) =>
            t.chromeMetrics.imagePlaceholderSubtitleFontScale,
      ),
      _QuotedToken(
        'chromeMetrics.cardBorderRadius',
        (MarkdownThemeData t) => t.chromeMetrics.cardBorderRadius,
      ),
      _QuotedToken(
        'chromeMetrics.cardBorderWidth',
        (MarkdownThemeData t) => t.chromeMetrics.cardBorderWidth,
      ),
    ],
    recipeKind: _RecipeKind.builder,
    recipeQuotes: const <String>[
      'imageRequestBuilder',
      'request.refusal',
      'request.textStyle',
    ],
    measureDefault: (WidgetTester tester) async {
      await _pumpLookView(tester, '![Alt label](https://example.com/pic.png)');
      final Container card = tester.widget<Container>(
        find
            .ancestor(
              of: find.text('Alt label'),
              matching: find.byType(Container),
            )
            .first,
      );
      expect(
        card.padding,
        const EdgeInsets.symmetric(horizontal: 12.0, vertical: 10.0),
      );
      final BoxDecoration deco = card.decoration! as BoxDecoration;
      expect(deco.borderRadius, BorderRadius.circular(8.0));
      expect(deco.border, Border.all(color: _lightTheme.border, width: 1.0));

      final Text title = tester.widget<Text>(find.text('Alt label'));
      expect(title.style!.fontSize, closeTo(14.08, 1e-6));
      final Text subtitle = tester.widget<Text>(find.text('example.com'));
      expect(subtitle.style!.fontSize, closeTo(12.48, 1e-6));
    },
    measureRecipe: (WidgetTester tester) async {
      await _pumpLookView(
        tester,
        '![Alt label](https://example.com/pic.png)',
        delegates: MarkdownBuilderDelegates(
          imageRequestBuilder: (BuildContext _, MarkdownImageRequest req) {
            expect(req.refusal, isNotNull);
            return Text(req.node.alt, style: req.textStyle);
          },
        ),
      );
      final Text alt = tester.widget<Text>(find.text('Alt label'));
      expect(alt.style!.fontSize, 16.0);
      expect(alt.style!.color, _lightTheme.foreground);
      expect(find.text('example.com'), findsNothing);
      expect(
        find.descendant(
          of: find.byType(MarkdownView),
          matching: find.byType(Container),
        ),
        findsNothing,
      );
    },
    cssProbe: (String css) {
      expect(
        _cssRuleBlock(css, 'img'),
        contains('max-width: 100%; height: auto; box-sizing: content-box;'),
      );
      expect(_cssRuleBlock(css, ':root'), contains('--md-border: #e2e8f0;'));
    },
  ),
  _LookRow(
    id: 'multline',
    tokens: <_QuotedToken>[
      _QuotedToken(
        'chromeMetrics.mathBlockPaddingHorizontal',
        (MarkdownThemeData t) => t.chromeMetrics.mathBlockPaddingHorizontal,
      ),
    ],
    recipeKind: _RecipeKind.notAdjustable,
    recipeQuotes: const <String>[],
    measureDefault: (WidgetTester tester) async {
      await _pumpLookView(
        tester,
        '\$\$\n'
        r'\begin{multline}a + b \\ c + d\end{multline}'
        '\n\$\$',
      );
      await tester.pumpAndSettle();
      expect(find.byType(TexMath), findsOneWidget);
      expect(find.byType(TexMathErrorWidget), findsNothing);

      final Finder cardFinder = find
          .ancestor(of: find.byType(TexMath), matching: find.byType(Container))
          .first;
      final Container card = tester.widget<Container>(cardFinder);
      expect(
        card.padding,
        const EdgeInsets.symmetric(horizontal: 14.0, vertical: 12.0),
      );
      final double cardInnerWidth = tester.getSize(cardFinder).width - 30.0;
      final double formulaWidth = tester.getSize(find.byType(TexMath)).width;
      expect(formulaWidth, greaterThan(0.0));
      expect(formulaWidth, lessThan(cardInnerWidth));
    },
    cssProbe: (String css) {
      final String block = _cssRuleBlock(css, '.math-display');
      expect(block, contains('padding: 12px 14px;'));
      expect(block, contains('text-align: center;'));
    },
  ),
  _LookRow(
    id: 'list-indent',
    tokens: <_QuotedToken>[
      _QuotedToken(
        'listMetrics.unorderedMarkerWidth',
        (MarkdownThemeData t) => t.listMetrics.unorderedMarkerWidth,
      ),
      _QuotedToken(
        'listMetrics.orderedMarkerMinWidth',
        (MarkdownThemeData t) => t.listMetrics.orderedMarkerMinWidth,
      ),
      _QuotedToken(
        'listMetrics.markerGap',
        (MarkdownThemeData t) => t.listMetrics.markerGap,
      ),
      _QuotedToken(
        'listMetrics.checkboxSize',
        (MarkdownThemeData t) => t.listMetrics.checkboxSize,
      ),
    ],
    recipeKind: _RecipeKind.partial,
    recipeQuotes: const <String>[
      'listMetrics: MarkdownListMetrics('
          'unorderedMarkerWidth: 24, orderedMarkerMinWidth: 24, '
          'markerGap: 8, checkboxSize: 13)',
      'gives 32 px',
      'checkboxSize + markerGap',
      '(21 px)',
    ],
    measureDefault: (WidgetTester tester) async {
      await _pumpLookView(
        tester,
        '- Bullet item\n\n1. Ordered item\n\n- [x] Task item',
      );
      final double viewLeft = tester.getTopLeft(find.byType(MarkdownView)).dx;
      expect(
        tester.getTopLeft(find.text('Bullet item')).dx - viewLeft,
        closeTo(26.0, 1e-6),
      );
      expect(
        tester.getTopLeft(find.text('Ordered item')).dx - viewLeft,
        closeTo(34.0, 1e-6),
      );
      final Finder checkbox = find
          .ancestor(of: find.text('✓'), matching: find.byType(Container))
          .first;
      expect(tester.getSize(checkbox), const Size(16.0, 16.0));
      expect(
        tester.getTopLeft(find.text('Task item')).dx - viewLeft,
        closeTo(24.0, 1e-6),
      );
    },
    measureRecipe: (WidgetTester tester) async {
      final MarkdownThemeData recipeTheme = _lightTheme.copyWith(
        listMetrics: const MarkdownListMetrics(
          unorderedMarkerWidth: 24.0,
          orderedMarkerMinWidth: 24.0,
          markerGap: 8.0,
          checkboxSize: 13.0,
        ),
      );
      // Separate the single-digit and two-digit ordered lists with a paragraph
      // so CommonMark does not merge them into one loose list.
      await _pumpLookView(
        tester,
        '- Bullet item\n\n9. Nine item\n\nSeparator\n\n'
        '10. Ten item\n\n- [x] Task item',
        theme: recipeTheme,
      );
      final double viewLeft = tester.getTopLeft(find.byType(MarkdownView)).dx;
      expect(
        tester.getTopLeft(find.text('Bullet item')).dx - viewLeft,
        closeTo(32.0, 1e-6),
      );
      expect(
        tester.getTopLeft(find.text('Nine item')).dx - viewLeft,
        closeTo(32.0, 1e-6),
      );
      expect(
        tester.getTopLeft(find.text('Ten item')).dx - viewLeft,
        closeTo(39.2, 1e-6),
      );
      final Finder checkbox = find
          .ancestor(of: find.text('✓'), matching: find.byType(Container))
          .first;
      expect(tester.getSize(checkbox), const Size(13.0, 13.0));
      // Fixed part of the partial recipe: task text sits at checkboxSize + markerGap.
      expect(
        tester.getTopLeft(find.text('Task item')).dx - viewLeft,
        closeTo(21.0, 1e-6),
      );
    },
    cssProbe: (String css) {
      expect(_cssRuleBlock(css, 'ul'), contains('padding-inline-start: 26px;'));
      expect(_cssRuleBlock(css, 'ol'), contains('padding-inline-start: 34px;'));
      final String checkbox = _cssRuleBlock(css, 'input[type="checkbox"]');
      expect(checkbox, contains('width: 16px;'));
      expect(checkbox, contains('height: 16px;'));
    },
  ),
  _LookRow(
    id: 'inline-code',
    tokens: <_QuotedToken>[
      _QuotedToken(
        'chromeMetrics.inlineCodeFontScale',
        (MarkdownThemeData t) => t.chromeMetrics.inlineCodeFontScale,
      ),
      _QuotedToken(
        'inlineCodeBackground',
        (MarkdownThemeData t) => t.inlineCodeBackground,
        colourToken: true,
        colourSource: _lightTheme,
        colourConstructorName: 'MarkdownThemeData.light()',
        darkColourSource: _darkTheme,
      ),
      _QuotedToken(
        'chromeMetrics.codeBadgeBorderRadius',
        (MarkdownThemeData t) => t.chromeMetrics.codeBadgeBorderRadius,
      ),
    ],
    recipeKind: _RecipeKind.partial,
    recipeQuotes: const <String>[
      'chromeMetrics: MarkdownChromeMetrics(inlineCodeFontScale: 0.85)',
    ],
    measureDefault: (WidgetTester tester) async {
      await _pumpLookView(tester, 'Use `code` here');
      final _Leaf lightCode = _leafWithText(_widgetLeaves(tester), 'code');
      expect(lightCode.style.fontSize, closeTo(14.4, 1e-6));
      expect(lightCode.style.backgroundColor, const Color(0x1F818B98));

      await _pumpLookView(tester, 'Use `code` here', theme: _darkTheme);
      final _Leaf darkCode = _leafWithText(_widgetLeaves(tester), 'code');
      expect(darkCode.style.fontSize, closeTo(14.4, 1e-6));
      expect(darkCode.style.backgroundColor, const Color(0x33656C76));
    },
    measureRecipe: (WidgetTester tester) async {
      final MarkdownThemeData recipeTheme = _lightTheme.copyWith(
        chromeMetrics: const MarkdownChromeMetrics(inlineCodeFontScale: 0.85),
      );
      await _pumpLookView(tester, 'Use `code` here', theme: recipeTheme);
      final _Leaf code = _leafWithText(_widgetLeaves(tester), 'code');
      expect(code.style.fontSize, closeTo(13.6, 1e-6));
      expect(code.style.backgroundColor, const Color(0x1F818B98));
    },
    cssProbe: (String css) {
      final String block = _cssRuleBlock(css, 'code, tt, samp');
      expect(block, contains('font-size: 0.9em;'));
      expect(block, contains('background-color: var(--md-inline-code-bg);'));
      expect(block, contains('border-radius: 4px;'));
      expect(
        _cssRuleBlock(css, ':root'),
        contains('--md-inline-code-bg: rgba(129, 139, 152, 0.122);'),
      );
      expect(
        _cssRuleBlock(css, '  :root'),
        contains('--md-inline-code-bg: rgba(101, 108, 118, 0.2);'),
      );
    },
  ),
  _LookRow(
    id: 'samp',
    tokens: <_QuotedToken>[
      _QuotedToken(
        'chromeMetrics.inlineCodeFontScale',
        (MarkdownThemeData t) => t.chromeMetrics.inlineCodeFontScale,
      ),
      _QuotedToken(
        'inlineCodeBackground',
        (MarkdownThemeData t) => t.inlineCodeBackground,
        colourToken: true,
        colourSource: _lightTheme,
        colourConstructorName: 'MarkdownThemeData.light()',
      ),
    ],
    recipeKind: _RecipeKind.partial,
    recipeQuotes: const <String>[
      'chromeMetrics: MarkdownChromeMetrics(inlineCodeFontScale: 0.85)',
    ],
    measureDefault: (WidgetTester tester) async {
      await _pumpLookView(
        tester,
        'Output <samp>out</samp> end',
        options: const MarkdownOptions.github(),
      );
      final _Leaf samp = _leafWithText(_widgetLeaves(tester), 'out');
      expect(samp.style.fontSize, closeTo(14.4, 1e-6));
      expect(samp.style.backgroundColor, const Color(0x1F818B98));
    },
    measureRecipe: (WidgetTester tester) async {
      final MarkdownThemeData recipeTheme = _lightTheme.copyWith(
        chromeMetrics: const MarkdownChromeMetrics(inlineCodeFontScale: 0.85),
      );
      await _pumpLookView(
        tester,
        'Output <samp>out</samp> end',
        theme: recipeTheme,
        options: const MarkdownOptions.github(),
      );
      final _Leaf samp = _leafWithText(_widgetLeaves(tester), 'out');
      expect(samp.style.fontSize, closeTo(13.6, 1e-6));
      // Fixed part of the partial recipe: background stays shared with inline code.
      expect(samp.style.backgroundColor, const Color(0x1F818B98));
    },
    cssProbe: (String css) {
      // Mutation: changing `code, tt, samp` back to `code` fails this lookup.
      final String block = _cssRuleBlock(css, 'code, tt, samp');
      expect(block, contains('font-size: 0.9em;'));
      expect(block, contains('background-color: var(--md-inline-code-bg);'));
    },
  ),
  _LookRow(
    id: 'thematic-break',
    tokens: <_QuotedToken>[
      _QuotedToken(
        'blockMetrics.thematicBreakThickness',
        (MarkdownThemeData t) => t.blockMetrics.thematicBreakThickness,
      ),
      _QuotedToken(
        'blockMetrics.thematicBreakVerticalPadding',
        (MarkdownThemeData t) => t.blockMetrics.thematicBreakVerticalPadding,
      ),
    ],
    recipeKind: _RecipeKind.full,
    recipeQuotes: const <String>[
      'blockMetrics: MarkdownBlockMetrics('
          'thematicBreakThickness: 4, thematicBreakVerticalPadding: 24)',
    ],
    measureDefault: (WidgetTester tester) async {
      await _pumpLookView(tester, '---');
      final Finder ruleFinder = find.descendant(
        of: find.byType(MarkdownView),
        matching: find.byWidgetPredicate(
          (Widget w) => w is ColoredBox && w.color == _lightTheme.border,
        ),
      );
      expect(ruleFinder, findsOneWidget);
      expect(tester.getSize(ruleFinder).height, 1.0);
      final Finder padFinder = find
          .ancestor(of: ruleFinder, matching: find.byType(Padding))
          .first;
      expect(
        tester.widget<Padding>(padFinder).padding,
        const EdgeInsets.symmetric(vertical: 8.0),
      );
      expect(tester.getSize(padFinder).height, 17.0);
    },
    measureRecipe: (WidgetTester tester) async {
      final MarkdownThemeData recipeTheme = _lightTheme.copyWith(
        blockMetrics: const MarkdownBlockMetrics(
          thematicBreakThickness: 4.0,
          thematicBreakVerticalPadding: 24.0,
        ),
      );
      await _pumpLookView(tester, '---', theme: recipeTheme);
      final Finder ruleFinder = find.descendant(
        of: find.byType(MarkdownView),
        matching: find.byWidgetPredicate(
          (Widget w) => w is ColoredBox && w.color == _lightTheme.border,
        ),
      );
      expect(ruleFinder, findsOneWidget);
      expect(tester.getSize(ruleFinder).height, 4.0);
      final Finder padFinder = find
          .ancestor(of: ruleFinder, matching: find.byType(Padding))
          .first;
      expect(
        tester.widget<Padding>(padFinder).padding,
        const EdgeInsets.symmetric(vertical: 24.0),
      );
      expect(tester.getSize(padFinder).height, 52.0);
    },
    cssProbe: (String css) {
      final String hr = _cssRuleBlock(css, 'hr');
      expect(hr, contains('border: 0;'));
      expect(hr, contains('border-top: 1px solid var(--md-border);'));
      expect(hr, contains('margin: 8px 0;'));
    },
  ),
  _LookRow(
    id: 'figure-card',
    tokens: <_QuotedToken>[
      _QuotedToken(
        'chromeMetrics.figurePadding',
        (MarkdownThemeData t) => t.chromeMetrics.figurePadding,
      ),
      _QuotedToken(
        'chromeMetrics.figureCaptionTopSpacing',
        (MarkdownThemeData t) => t.chromeMetrics.figureCaptionTopSpacing,
      ),
      _QuotedToken(
        'chromeMetrics.figureCaptionFontScale',
        (MarkdownThemeData t) => t.chromeMetrics.figureCaptionFontScale,
      ),
      _QuotedToken(
        'chromeMetrics.cardBorderWidth',
        (MarkdownThemeData t) => t.chromeMetrics.cardBorderWidth,
      ),
      _QuotedToken(
        'chromeMetrics.cardBorderRadius',
        (MarkdownThemeData t) => t.chromeMetrics.cardBorderRadius,
      ),
    ],
    recipeKind: _RecipeKind.full,
    recipeQuotes: const <String>['MarkdownOptions.github()'],
    measureDefault: (WidgetTester tester) async {
      const String sample =
          '<figure>\n'
          '<img src="a.png" alt="x">\n'
          '<figcaption>cap</figcaption>\n'
          '</figure>';
      final MarkdownDocument engineDoc = const MarkdownEngine().parse(
        sample,
        options: const MarkdownOptions(
          resolveHtml: true,
          htmlTagSet: MarkdownHtmlTagSet.engine,
        ),
      );
      expect(_containsFigureBlock(engineDoc.blocks), isTrue);
      final MarkdownDocument defaultDoc = const MarkdownEngine().parse(
        sample,
        options: const MarkdownOptions(),
      );
      expect(_containsFigureBlock(defaultDoc.blocks), isTrue);

      await _pumpLookView(
        tester,
        sample,
        options: const MarkdownOptions(),
        delegates: _figureImageDelegates,
      );
      expect(
        find.descendant(
          of: find.byType(MarkdownView),
          matching: find.byType(Container),
        ),
        findsNothing,
      );
      final Finder cardFinder = find.descendant(
        of: find.byType(MarkdownView),
        matching: find.byWidgetPredicate(
          (Widget w) => w is MarkdownFlowPadding && w.decoration != null,
        ),
      );
      expect(cardFinder, findsOneWidget);
      final MarkdownFlowPadding card = tester.widget<MarkdownFlowPadding>(
        cardFinder,
      );
      // The 1 px border and the 12 px padding, the border counted once.
      expect(card.padding, const EdgeInsets.all(13.0));
      final BoxDecoration deco = card.decoration!;
      expect(deco.borderRadius, BorderRadius.circular(8.0));
      expect(deco.border, Border.all(color: _lightTheme.border, width: 1.0));

      final Finder imageFinder = find.byKey(
        const ValueKey<String>('figure-img-x'),
      );
      expect(imageFinder, findsOneWidget);
      expect(find.text('cap'), findsOneWidget);
      expect(
        tester.getTopLeft(find.text('cap')).dy -
            tester.getBottomLeft(imageFinder).dy,
        closeTo(8.0, 1e-6),
      );
      final _Leaf caption = _leafWithText(_widgetLeaves(tester), 'cap');
      expect(caption.style.fontSize, closeTo(14.08, 1e-6));
      expect(caption.style.fontStyle, FontStyle.italic);
      expect(caption.style.color, _lightTheme.muted);
    },
    measureRecipe: (WidgetTester tester) async {
      const String sample =
          '<figure>\n'
          '<img src="a.png" alt="x">\n'
          '<figcaption>cap</figcaption>\n'
          '</figure>';
      final MarkdownDocument githubDoc = const MarkdownEngine().parse(
        sample,
        options: const MarkdownOptions.github(),
      );
      expect(_containsFigureBlock(githubDoc.blocks), isFalse);

      // Provide imageBuilder so the local relative `a.png` renders an image
      // widget rather than the engine's bordered local-image placeholder card.
      await _pumpLookView(
        tester,
        sample,
        options: const MarkdownOptions.github(),
        delegates: _figureImageDelegates,
      );
      expect(
        find.descendant(
          of: find.byType(MarkdownView),
          matching: find.byType(Container),
        ),
        findsNothing,
      );
      expect(
        find.descendant(
          of: find.byType(MarkdownView),
          matching: find.byWidgetPredicate(
            (Widget w) => w is MarkdownFlowPadding && w.decoration != null,
          ),
        ),
        findsNothing,
      );
      final Finder imageFinder = find.byKey(
        const ValueKey<String>('figure-img-x'),
      );
      expect(imageFinder, findsOneWidget);
      expect(find.text('cap'), findsOneWidget);
      expect(
        tester.getTopLeft(imageFinder).dy,
        lessThan(tester.getTopLeft(find.text('cap')).dy),
      );
      final _Leaf caption = _leafWithText(_widgetLeaves(tester), 'cap');
      expect(caption.style.fontSize, 16.0);
      expect(caption.style.fontStyle, isNot(FontStyle.italic));
      expect(caption.style.color, _lightTheme.foreground);
    },
    cssProbe: (String css) {
      final String figure = _cssRuleBlock(css, 'figure');
      expect(figure, contains('padding: 12px;'));
      expect(figure, contains('border: 1px solid var(--md-border);'));
      expect(figure, contains('border-radius: 8px;'));
      final String caption = _cssRuleBlock(css, 'figcaption');
      expect(caption, contains('font-size: 14.08px;'));
      expect(caption, contains('font-style: italic;'));
      expect(
        _cssRuleBlock(css, 'figcaption:not(:first-child)'),
        contains('margin-top: 8px;'),
      );
    },
  ),
  _LookRow(
    id: 'headings',
    tokens: <_QuotedToken>[
      _QuotedToken('h1Scale', (MarkdownThemeData t) => t.h1Scale),
      _QuotedToken('h2Scale', (MarkdownThemeData t) => t.h2Scale),
      _QuotedToken('h3Scale', (MarkdownThemeData t) => t.h3Scale),
      _QuotedToken('h4Scale', (MarkdownThemeData t) => t.h4Scale),
      _QuotedToken('h5Scale', (MarkdownThemeData t) => t.h5Scale),
      _QuotedToken('h6Scale', (MarkdownThemeData t) => t.h6Scale),
      _QuotedToken(
        'headingFontWeight',
        (MarkdownThemeData t) => t.headingFontWeight,
      ),
      _QuotedToken(
        'headingLineHeight',
        (MarkdownThemeData t) => t.headingLineHeight,
      ),
      _QuotedToken(
        'blockMetrics.headingDividerSpacing',
        (MarkdownThemeData t) => t.blockMetrics.headingDividerSpacing,
      ),
      _QuotedToken(
        'blockMetrics.headingDividerThickness',
        (MarkdownThemeData t) => t.blockMetrics.headingDividerThickness,
      ),
    ],
    recipeKind: _RecipeKind.full,
    recipeQuotes: const <String>[
      'h1Scale: 2.0, h2Scale: 1.5, h3Scale: 1.25, h4Scale: 1.0, '
          'h5Scale: 0.875, h6Scale: 0.85, headingFontWeight: FontWeight.w600',
    ],
    measureDefault: (WidgetTester tester) async {
      await _pumpLookView(
        tester,
        '# H1\n\n## H2\n\n### H3\n\n#### H4\n\n##### H5\n\n###### H6',
      );
      final List<_Leaf> leaves = _widgetLeaves(tester);
      const List<(String, double)> expected = <(String, double)>[
        ('H1', 32.0),
        ('H2', 25.6),
        ('H3', 21.6),
        ('H4', 18.4),
        ('H5', 16.0),
        ('H6', 14.4),
      ];
      for (final (String label, double size) in expected) {
        final _Leaf leaf = _leafWithText(leaves, label);
        expect(leaf.style.fontSize, closeTo(size, 1e-6), reason: label);
        expect(leaf.style.fontWeight, FontWeight.w700, reason: label);
        expect(leaf.style.height, closeTo(1.25, 1e-6), reason: label);
        expect(
          leaf.style.color,
          label == 'H6' ? _lightTheme.muted : _lightTheme.foreground,
          reason: label,
        );
      }
      for (final String major in const <String>['H1', 'H2']) {
        final FastMarkdownText heading = tester.widget<FastMarkdownText>(
          find.text(major),
        );
        expect(heading.chrome.dividerSpacing, 6.0, reason: major);
        expect(heading.chrome.dividerThickness, 1.0, reason: major);
        expect(heading.chrome.dividerColor, _lightTheme.border, reason: major);
      }
      expect(
        tester.widget<FastMarkdownText>(find.text('H3')).chrome.dividerColor,
        isNull,
      );
    },
    measureRecipe: (WidgetTester tester) async {
      final MarkdownThemeData recipeTheme = _lightTheme.copyWith(
        h1Scale: 2.0,
        h2Scale: 1.5,
        h3Scale: 1.25,
        h4Scale: 1.0,
        h5Scale: 0.875,
        h6Scale: 0.85,
        headingFontWeight: FontWeight.w600,
      );
      await _pumpLookView(
        tester,
        '# H1\n\n## H2\n\n### H3\n\n#### H4\n\n##### H5\n\n###### H6',
        theme: recipeTheme,
      );
      final List<_Leaf> leaves = _widgetLeaves(tester);
      const List<(String, double)> expected = <(String, double)>[
        ('H1', 32.0),
        ('H2', 24.0),
        ('H3', 20.0),
        ('H4', 16.0),
        ('H5', 14.0),
        ('H6', 13.6),
      ];
      for (final (String label, double size) in expected) {
        final _Leaf leaf = _leafWithText(leaves, label);
        expect(leaf.style.fontSize, closeTo(size, 1e-6), reason: label);
        expect(leaf.style.fontWeight, FontWeight.w600, reason: label);
        expect(
          leaf.style.color,
          label == 'H6' ? _lightTheme.muted : _lightTheme.foreground,
          reason: label,
        );
      }
    },
    cssProbe: (String css) {
      final String all = _cssRuleBlock(css, 'h1, h2, h3, h4, h5, h6');
      expect(all, contains('font-weight: 700;'));
      expect(all, contains('line-height: 1.25;'));
      final String major = _cssRuleBlock(css, 'h1, h2');
      expect(major, contains('padding-bottom: 6px;'));
      expect(major, contains('border-bottom: 1px solid var(--md-border);'));
      expect(_cssRuleBlock(css, 'h1'), contains('font-size: 32px;'));
      expect(_cssRuleBlock(css, 'h2'), contains('font-size: 25.6px;'));
      expect(_cssRuleBlock(css, 'h3'), contains('font-size: 21.6px;'));
      expect(_cssRuleBlock(css, 'h4'), contains('font-size: 18.4px;'));
      expect(_cssRuleBlock(css, 'h5'), contains('font-size: 16px;'));
      expect(
        _cssRuleBlock(css, 'h6'),
        contains('font-size: 14.4px; color: var(--md-muted);'),
      );
    },
  ),
  _LookRow(
    id: 'code-blocks',
    tokens: <_QuotedToken>[
      _QuotedToken('codeFontSize', (MarkdownThemeData t) => t.codeFontSize),
      _QuotedToken('codeLineHeight', (MarkdownThemeData t) => t.codeLineHeight),
      _QuotedToken(
        'chromeMetrics.codeBodyPadding',
        (MarkdownThemeData t) => t.chromeMetrics.codeBodyPadding,
      ),
      _QuotedToken(
        'chromeMetrics.codeHeaderPaddingHorizontal',
        (MarkdownThemeData t) => t.chromeMetrics.codeHeaderPaddingHorizontal,
      ),
      _QuotedToken(
        'chromeMetrics.codeHeaderPaddingVertical',
        (MarkdownThemeData t) => t.chromeMetrics.codeHeaderPaddingVertical,
      ),
      _QuotedToken(
        'chromeMetrics.cardBorderRadius',
        (MarkdownThemeData t) => t.chromeMetrics.cardBorderRadius,
      ),
      _QuotedToken(
        'chromeMetrics.cardBorderWidth',
        (MarkdownThemeData t) => t.chromeMetrics.cardBorderWidth,
      ),
    ],
    recipeKind: _RecipeKind.partial,
    recipeQuotes: const <String>[
      'codeFontSize: 13.6',
      'chromeMetrics: MarkdownChromeMetrics('
          'codeBodyPadding: 16, cardBorderRadius: 6, cardBorderWidth: 0)',
      'codeBlockBuilder',
    ],
    measureDefault: (WidgetTester tester) async {
      await _pumpLookView(tester, '```dart\nfinal x = 1;\n```');
      final Container outer = tester.widget<Container>(
        find
            .ancestor(
              of: find.byType(MarkdownHorizontalOverflowBox),
              matching: find.byType(Container),
            )
            .first,
      );
      final BoxDecoration outerDeco = outer.decoration! as BoxDecoration;
      expect(outerDeco.borderRadius, BorderRadius.circular(8.0));
      expect(
        outerDeco.border,
        Border.all(color: _lightTheme.border, width: 1.0),
      );

      final Container header = tester.widget<Container>(
        find
            .ancestor(of: find.text('Copy'), matching: find.byType(Container))
            .first,
      );
      expect(
        header.padding,
        const EdgeInsets.symmetric(horizontal: 12.0, vertical: 6.0),
      );

      final MarkdownHorizontalOverflowBox bodyBox = tester
          .widget<MarkdownHorizontalOverflowBox>(
            find.byType(MarkdownHorizontalOverflowBox),
          );
      expect(bodyBox.padding, const EdgeInsets.all(12.0));

      final _Leaf code = _leafWithText(_widgetLeaves(tester), 'final x = 1;');
      expect(code.style.fontSize, 14.0);
      expect(code.style.height, closeTo(1.45, 1e-6));
    },
    measureRecipe: (WidgetTester tester) async {
      final MarkdownThemeData recipeTheme = _lightTheme.copyWith(
        codeFontSize: 13.6,
        chromeMetrics: const MarkdownChromeMetrics(
          codeBodyPadding: 16.0,
          cardBorderRadius: 6.0,
          cardBorderWidth: 0.0,
        ),
      );
      await _pumpLookView(
        tester,
        '```dart\nfinal x = 1;\n```',
        theme: recipeTheme,
      );

      final Container outer = tester.widget<Container>(
        find
            .ancestor(
              of: find.byType(MarkdownHorizontalOverflowBox),
              matching: find.byType(Container),
            )
            .first,
      );
      final BoxDecoration outerDeco = outer.decoration! as BoxDecoration;
      expect(outerDeco.borderRadius, BorderRadius.circular(6.0));
      final Border outerBorder = outerDeco.border! as Border;
      expect(outerBorder.top, BorderSide.none);
      expect(outerBorder.isUniform, isTrue);

      final Container header = tester.widget<Container>(
        find
            .ancestor(of: find.text('Copy'), matching: find.byType(Container))
            .first,
      );
      final Border headerBorder =
          (header.decoration! as BoxDecoration).border! as Border;
      expect(headerBorder.bottom, BorderSide.none);
      expect(_zeroSidesNotNone(tester), isEmpty);
      expect(
        tester.renderObject(find.byType(MarkdownView)),
        _noStrokeIn(<Color>[_lightTheme.border]),
      );

      final MarkdownHorizontalOverflowBox bodyBox = tester
          .widget<MarkdownHorizontalOverflowBox>(
            find.byType(MarkdownHorizontalOverflowBox),
          );
      expect(bodyBox.padding, const EdgeInsets.all(16.0));

      final _Leaf code = _leafWithText(_widgetLeaves(tester), 'final x = 1;');
      expect(code.style.fontSize, closeTo(13.6, 1e-6));

      // Builder alternative removes the header bar completely.
      await _pumpLookView(
        tester,
        '```dart\nfinal x = 1;\n```',
        delegates: MarkdownBuilderDelegates(
          codeBlockBuilder: (BuildContext _, CodeBlockNode node) =>
              Text('custom-code:${node.literal.trim()}'),
        ),
      );
      expect(find.text('custom-code:final x = 1;'), findsOneWidget);
      expect(find.text('Copy'), findsNothing);
      expect(find.text('dart'), findsNothing);
    },
    cssProbe: (String css) {
      final String pre = _cssRuleBlock(css, 'pre');
      expect(pre, contains('padding: 12px;'));
      expect(pre, contains('border: 1px solid var(--md-border);'));
      expect(pre, contains('border-radius: 8px;'));
      final String preCode = _cssRuleBlock(css, 'pre code');
      expect(preCode, contains('font-size: 14px;'));
      expect(preCode, contains('line-height: 1.45;'));
    },
  ),
  _LookRow(
    id: 'tables',
    tokens: <_QuotedToken>[
      _QuotedToken(
        'tableMetrics.borderRadius',
        (MarkdownThemeData t) => t.tableMetrics.borderRadius,
      ),
      _QuotedToken(
        'tableMetrics.cellPaddingVertical',
        (MarkdownThemeData t) => t.tableMetrics.cellPaddingVertical,
      ),
      _QuotedToken(
        'tableMetrics.cellPaddingHorizontal',
        (MarkdownThemeData t) => t.tableMetrics.cellPaddingHorizontal,
      ),
      _QuotedToken(
        'tableMetrics.borderWidth',
        (MarkdownThemeData t) => t.tableMetrics.borderWidth,
      ),
    ],
    recipeKind: _RecipeKind.full,
    recipeQuotes: const <String>[
      'tableMetrics: MarkdownTableMetrics('
          'borderRadius: 0, cellPaddingVertical: 6, cellPaddingHorizontal: 13)',
    ],
    measureDefault: (WidgetTester tester) async {
      await _pumpLookView(tester, '| A | B |\n| --- | --- |\n| 1 | 2 |');
      final MarkdownTable table = tester.widget<MarkdownTable>(
        find.byType(MarkdownTable),
      );
      expect(table.borderRadius, 6.0);
      expect(table.borderWidth, 1.0);
      final FastMarkdownText headerCell = tester.widget<FastMarkdownText>(
        find.text('A'),
      );
      expect(
        headerCell.chrome.contentPadding,
        const EdgeInsets.symmetric(horizontal: 12.0, vertical: 8.0),
      );
    },
    measureRecipe: (WidgetTester tester) async {
      final MarkdownThemeData recipeTheme = _lightTheme.copyWith(
        tableMetrics: const MarkdownTableMetrics(
          borderRadius: 0.0,
          cellPaddingVertical: 6.0,
          cellPaddingHorizontal: 13.0,
        ),
      );
      await _pumpLookView(
        tester,
        '| A | B |\n| --- | --- |\n| 1 | 2 |',
        theme: recipeTheme,
      );
      final MarkdownTable table = tester.widget<MarkdownTable>(
        find.byType(MarkdownTable),
      );
      expect(table.borderRadius, 0.0);
      expect(table.borderWidth, 1.0);
      for (final String cellLabel in const <String>['A', '1']) {
        final FastMarkdownText cell = tester.widget<FastMarkdownText>(
          find.text(cellLabel),
        );
        expect(
          cell.chrome.contentPadding,
          const EdgeInsets.symmetric(horizontal: 13.0, vertical: 6.0),
          reason: cellLabel,
        );
      }

      // Zero border width on RenderMarkdownTable paints no border strokes.
      await _pumpLookView(
        tester,
        '| A | B |\n| --- | --- |\n| 1 | 2 |',
        theme: _lightTheme.copyWith(
          tableMetrics: const MarkdownTableMetrics(borderWidth: 0.0),
        ),
      );
      final RenderMarkdownTable renderTable = tester
          .renderObject<RenderMarkdownTable>(find.byType(MarkdownTable));
      expect(renderTable.borderWidth, 0.0);
      expect(_zeroSidesNotNone(tester), isEmpty);
      expect(
        renderTable,
        _noStrokeIn(<Color>[_lightTheme.effectiveTableBorder]),
      );
    },
    cssProbe: (String css) {
      expect(
        _cssRuleBlock(css, 'table'),
        contains('border: 1px solid var(--md-table-border);'),
      );
      expect(_cssRuleBlock(css, 'thead th'), contains('padding: 8px 12px;'));
      expect(_cssRuleBlock(css, 'tbody td'), contains('padding: 8px 12px;'));
    },
  ),
  _LookRow(
    id: 'frontmatter-card',
    tokens: <_QuotedToken>[
      _QuotedToken(
        'chromeMetrics.frontmatterPadding',
        (MarkdownThemeData t) => t.chromeMetrics.frontmatterPadding,
      ),
      _QuotedToken(
        'chromeMetrics.frontmatterBackgroundAlpha',
        (MarkdownThemeData t) => t.chromeMetrics.frontmatterBackgroundAlpha,
      ),
      _QuotedToken(
        'chromeMetrics.frontmatterValueFontScale',
        (MarkdownThemeData t) => t.chromeMetrics.frontmatterValueFontScale,
      ),
      _QuotedToken(
        'chromeMetrics.cardBorderRadius',
        (MarkdownThemeData t) => t.chromeMetrics.cardBorderRadius,
      ),
      _QuotedToken(
        'chromeMetrics.cardBorderWidth',
        (MarkdownThemeData t) => t.chromeMetrics.cardBorderWidth,
      ),
    ],
    recipeKind: _RecipeKind.builder,
    recipeQuotes: const <String>['frontmatterBuilder'],
    measureDefault: (WidgetTester tester) async {
      await _pumpLookView(tester, '---\ntitle: Demo\n---\n\nBody');
      final Container card = tester.widget<Container>(
        find
            .ancestor(
              of: find.text('Frontmatter'),
              matching: find.byType(Container),
            )
            .first,
      );
      expect(card.padding, const EdgeInsets.all(12.0));
      final BoxDecoration deco = card.decoration! as BoxDecoration;
      expect(deco.color, _lightTheme.codeBackground.withValues(alpha: 0.65));
      expect(deco.color!.a, closeTo(0.65, 1e-2));
      expect(deco.borderRadius, BorderRadius.circular(8.0));
      expect(deco.border, Border.all(color: _lightTheme.border, width: 1.0));

      final _Leaf val = _leafWithText(_widgetLeaves(tester), 'Demo');
      expect(val.style.fontSize, closeTo(13.6, 1e-6));
    },
    measureRecipe: (WidgetTester tester) async {
      await _pumpLookView(
        tester,
        '---\ntitle: Demo\n---\n\nBody',
        delegates: MarkdownBuilderDelegates(
          frontmatterBuilder: (BuildContext _, FrontmatterNode node) =>
              Text('fm-table:${node.entries['title']}'),
        ),
      );
      expect(find.text('fm-table:Demo'), findsOneWidget);
      expect(find.text('Frontmatter'), findsNothing);
      expect(
        find.descendant(
          of: find.byType(MarkdownView),
          matching: find.byType(Container),
        ),
        findsNothing,
      );
    },
    cssProbe: (String css) {
      final String root = _cssRuleBlock(css, ':root');
      expect(root, contains('--md-code-bg: #f1f5f9;'));
      expect(root, contains('--md-border: #e2e8f0;'));
    },
  ),
  _LookRow(
    id: 'block-spacing',
    tokens: <_QuotedToken>[
      _QuotedToken('blockSpacing', (MarkdownThemeData t) => t.blockSpacing),
      _QuotedToken(
        'blockMetrics.majorHeadingTopPadding',
        (MarkdownThemeData t) => t.blockMetrics.majorHeadingTopPadding,
      ),
      _QuotedToken(
        'blockMetrics.minorHeadingTopPadding',
        (MarkdownThemeData t) => t.blockMetrics.minorHeadingTopPadding,
      ),
    ],
    recipeKind: _RecipeKind.partial,
    recipeQuotes: const <String>['blockSpacing: 16'],
    measureDefault: (WidgetTester tester) async {
      await _pumpLookView(
        tester,
        'First paragraph.\n\nSecond paragraph.\n\n'
        '# Major heading\n\n### Minor heading',
      );
      expect(
        tester.getTopLeft(find.text('Second paragraph.')).dy -
            tester.getBottomLeft(find.text('First paragraph.')).dy,
        closeTo(12.0, 1e-6),
      );
      expect(
        tester
            .widget<FastMarkdownText>(find.text('Major heading'))
            .chrome
            .topPadding,
        8.0,
      );
      expect(
        tester
            .widget<FastMarkdownText>(find.text('Minor heading'))
            .chrome
            .topPadding,
        4.0,
      );
    },
    measureRecipe: (WidgetTester tester) async {
      final MarkdownThemeData recipeTheme = _lightTheme.copyWith(
        blockSpacing: 16.0,
      );
      await _pumpLookView(
        tester,
        'First paragraph.\n\nSecond paragraph.\n\n'
        '# Major heading\n\n### Minor heading',
        theme: recipeTheme,
      );
      expect(
        tester.getTopLeft(find.text('Second paragraph.')).dy -
            tester.getBottomLeft(find.text('First paragraph.')).dy,
        closeTo(16.0, 1e-6),
      );
      // Fixed part of the partial recipe: headings keep blockSpacing plus
      // majorHeadingTopPadding / minorHeadingTopPadding rather than a
      // standalone 24 px top margin.
      expect(
        tester.getTopLeft(find.text('Major heading')).dy -
            tester.getBottomLeft(find.text('Second paragraph.')).dy,
        closeTo(16.0, 1e-6),
      );
      expect(
        tester
            .widget<FastMarkdownText>(find.text('Major heading'))
            .chrome
            .topPadding,
        8.0,
      );
      expect(
        tester
            .widget<FastMarkdownText>(find.text('Minor heading'))
            .chrome
            .topPadding,
        4.0,
      );
    },
    cssProbe: (String css) {
      expect(_cssRuleBlock(css, 'p'), contains('margin: 0 0 12px;'));
      expect(
        _cssRuleBlock(css, 'h1, h2, h3, h4, h5, h6'),
        contains('margin: 4px 0 12px;'),
      );
      expect(_cssRuleBlock(css, 'h1, h2'), contains('margin-top: 8px;'));
    },
  ),
  _LookRow(
    id: 'mark',
    tokens: <_QuotedToken>[
      _QuotedToken(
        'highlightFill',
        (MarkdownThemeData t) => t.highlightFill,
        colourToken: true,
        colourSource: _lightTheme,
        colourConstructorName: 'MarkdownThemeData.light()',
        darkColourSource: _darkTheme,
      ),
    ],
    recipeKind: _RecipeKind.full,
    recipeQuotes: const <String>[
      'highlightFill: Color(0xFFFFF8C5)',
      'MarkdownThemeData.light()',
      'Color(0x26BB8009)',
      'MarkdownThemeData.dark()',
    ],
    measureDefault: (WidgetTester tester) async {
      await _pumpLookView(
        tester,
        'Plain ==marked== text\n\n> ==quoted mark==',
        options: const MarkdownOptions(),
      );
      final List<_Leaf> lightLeaves = _widgetLeaves(tester);
      final _Leaf marked = _leafWithText(lightLeaves, 'marked');
      expect(marked.style.backgroundColor, const Color(0x66FDE047));
      expect(marked.style.color, const Color(0xFF0F172A));
      final _Leaf quoted = _leafWithText(lightLeaves, 'quoted mark');
      expect(quoted.style.backgroundColor, const Color(0x66FDE047));
      expect(quoted.style.color, const Color(0xFF0F172A));

      await _pumpLookView(
        tester,
        'Plain <mark>htmlmark</mark> text',
        options: const MarkdownOptions(
          resolveHtml: true,
          htmlTagSet: MarkdownHtmlTagSet.engine,
        ),
      );
      final _Leaf htmlMark = _leafWithText(_widgetLeaves(tester), 'htmlmark');
      expect(htmlMark.style.backgroundColor, const Color(0x66FDE047));
      expect(htmlMark.style.color, const Color(0xFF0F172A));

      await _pumpLookView(
        tester,
        'Plain ==marked== text',
        theme: _darkTheme,
        options: const MarkdownOptions(),
      );
      final _Leaf darkMark = _leafWithText(_widgetLeaves(tester), 'marked');
      expect(darkMark.style.backgroundColor, const Color(0x55CA8A04));
      expect(darkMark.style.color, _darkTheme.foreground);
    },
    measureRecipe: (WidgetTester tester) async {
      await _pumpLookView(
        tester,
        'Plain ==marked== text\n\n> ==quoted mark==',
        theme: _lightTheme.copyWith(highlightFill: const Color(0xFFFFF8C5)),
        options: const MarkdownOptions(),
      );
      final List<_Leaf> lightLeaves = _widgetLeaves(tester);
      for (final String text in const <String>['marked', 'quoted mark']) {
        final _Leaf leaf = _leafWithText(lightLeaves, text);
        expect(
          leaf.style.backgroundColor,
          const Color(0xFFFFF8C5),
          reason: text,
        );
        expect(leaf.style.color, _lightTheme.foreground, reason: text);
      }

      await _pumpLookView(
        tester,
        'Plain ==marked== text\n\n> ==quoted mark==',
        theme: _darkTheme.copyWith(highlightFill: const Color(0x26BB8009)),
        options: const MarkdownOptions(),
      );
      final List<_Leaf> darkLeaves = _widgetLeaves(tester);
      for (final String text in const <String>['marked', 'quoted mark']) {
        final _Leaf leaf = _leafWithText(darkLeaves, text);
        expect(
          leaf.style.backgroundColor,
          const Color(0x26BB8009),
          reason: text,
        );
        expect(leaf.style.color, _darkTheme.foreground, reason: text);
      }
    },
    cssProbe: (String css) {
      final String mark = _cssRuleBlock(css, 'mark');
      expect(mark, contains('background-color: var(--md-highlight-bg);'));
      expect(mark, contains('color: var(--md-highlight-fg);'));
      final String lightRoot = _cssRuleBlock(css, ':root');
      expect(
        lightRoot,
        contains('--md-highlight-bg: rgba(253, 224, 71, 0.4);'),
      );
      expect(lightRoot, contains('--md-highlight-fg: var(--md-fg);'));
      final String darkRoot = _cssRuleBlock(css, '  :root');
      expect(
        darkRoot,
        contains('--md-highlight-bg: rgba(202, 138, 4, 0.333);'),
      );
    },
  ),
];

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

  group('API manual Look differences model', () {
    late String manualSource;
    late List<_ManualLookRow> manualRows;
    late Map<String, _ManualLookRow> manualById;

    setUpAll(() {
      final File manual = _apiManualFile();
      expect(
        manual.existsSync(),
        isTrue,
        reason: 'doc/API_MANUAL.md must exist relative to the package root',
      );
      manualSource = manual.readAsStringSync();
      manualRows = _parseManualLookTable(manualSource);
      manualById = <String, _ManualLookRow>{
        for (final _ManualLookRow row in manualRows) row.id: row,
      };
    });

    // Mutation: delete the `details` row from doc/API_MANUAL.md or add an
    // untested Look row without a corresponding _LookRow entry.
    test('manual Look table matches _lookRows bidirectionally', () {
      expect(manualRows, hasLength(19));
      expect(
        _findLookTableMismatches(manualRows, _lookRows),
        isEmpty,
        reason:
            'every manual Look row needs a _LookRow entry and every _LookRow '
            'must match a row in doc/API_MANUAL.md',
      );
    });

    // Mutations: remove the duplicate check in _findLookTableMismatches; make
    // the order check skip when errors exist; delete the `details` row or
    // append an extra Look row to the manual table.
    test('manual table parser helper flags deleted or untested Look rows', () {
      final List<String> withoutDetailsLines = <String>[
        for (final String line in manualSource.split('\n'))
          if (!line.trimLeft().startsWith('| `details` |')) line,
      ];
      final List<_ManualLookRow> withoutDetails = _parseManualLookTable(
        withoutDetailsLines.join('\n'),
      );
      expect(
        _findLookTableMismatches(withoutDetails, _lookRows),
        contains(contains('"details"')),
      );

      final String withExtra = manualSource.replaceFirst(
        '| `mark` |',
        '| `untested-row` | Extra | `x {}` | `blockSpacing` (`12.0`) | '
            'Not adjustable |\n'
            '| `mark` |',
      );
      final List<_ManualLookRow> parsedWithExtra = _parseManualLookTable(
        withExtra,
      );
      expect(
        _findLookTableMismatches(parsedWithExtra, _lookRows),
        contains(contains('"untested-row"')),
      );

      final String markLine = manualSource
          .split('\n')
          .firstWhere(
            (String line) => line.trimLeft().startsWith('| `mark` |'),
          );
      final List<_ManualLookRow> withDuplicateMark = _parseManualLookTable(
        manualSource.replaceFirst(markLine, '$markLine\n$markLine'),
      );
      expect(
        _findLookTableMismatches(withDuplicateMark, _lookRows),
        contains('manual Look row "mark" is listed more than once'),
      );

      expect(
        _findLookTableMismatches(manualRows, <_LookRow>[
          ..._lookRows,
          _lookRows.first,
        ]),
        contains(
          'model Look row "${_lookRows.first.id}" is listed more than once',
        ),
      );

      final List<_ManualLookRow> swapped = <_ManualLookRow>[
        manualRows[1],
        manualRows[0],
        ...manualRows.sublist(2),
      ];
      expect(
        _findLookTableMismatches(swapped, _lookRows),
        contains(startsWith('Look row order differs at index 0')),
      );

      final List<_ManualLookRow> swappedWithDuplicate = <_ManualLookRow>[
        manualRows[1],
        manualRows[0],
        ...manualRows.sublist(2, manualRows.length - 1),
        manualRows[0],
      ];
      final List<String> swappedWithDuplicateErrors = _findLookTableMismatches(
        swappedWithDuplicate,
        _lookRows,
      );
      expect(
        swappedWithDuplicateErrors,
        contains(
          'manual Look row "${manualRows[0].id}" is listed more than once',
        ),
      );
      expect(
        swappedWithDuplicateErrors,
        contains(startsWith('Look row order differs at index 0')),
      );
    });

    // Mutation: map `Partial:` to _RecipeKind.full or `Builder:` to
    // _RecipeKind.partial in _recipeKindOfCell.
    test('recipe kind helper classifies all four manual cell forms', () {
      expect(_recipeKindOfCell('Partial: x'), _RecipeKind.partial);
      expect(_recipeKindOfCell('Builder: x'), _RecipeKind.builder);
      expect(_recipeKindOfCell('`x`'), _RecipeKind.full);
      expect(_recipeKindOfCell('Not adjustable'), _RecipeKind.notAdjustable);
    });

    // Mutations: change thematicBreakThickness default from 1.0 to 2.0 without
    // updating doc/API_MANUAL.md; change highlightFill on .light() without
    // updating the mark row; diverge any non-colour token across the five
    // public MarkdownThemeData constructors; change `footnoteFontScale: 0.75`
    // to `0.8` in the manual cell; change `Partial:` to `Builder:` at the start
    // of the `details` cell; change `imageRequestBuilder` to `imageBuilder` in
    // the `image-fallback` cell.
    testWidgets(
      'quoted Look token defaults match all five constructors and metrics',
      (WidgetTester tester) async {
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

        final Map<String, MarkdownThemeData> allConstructors =
            <String, MarkdownThemeData>{
              'MarkdownThemeData()': const MarkdownThemeData(
                foreground: Color(0xFF000000),
                muted: Color(0xFF000000),
                accent: Color(0xFF000000),
                codeBackground: Color(0xFF000000),
                border: Color(0xFF000000),
              ),
              'MarkdownThemeData.light()': _lightTheme,
              'MarkdownThemeData.dark()': _darkTheme,
              'MarkdownThemeData.fromColorScheme(seed)':
                  MarkdownThemeData.fromColorScheme(
                    ColorScheme.fromSeed(seedColor: Colors.blue),
                  ),
              'MarkdownThemeData.fromTheme(context)': fromTheme,
            };

        expect(_lightTheme.blockMetrics, const MarkdownBlockMetrics());
        expect(_lightTheme.listMetrics, const MarkdownListMetrics());
        expect(_lightTheme.tableMetrics, const MarkdownTableMetrics());
        expect(_lightTheme.chromeMetrics, const MarkdownChromeMetrics());

        for (final _LookRow row in _lookRows) {
          final _ManualLookRow manual = manualById[row.id]!;
          final String cell = manual.defaultTheme;

          // Every backticked `token` (`value`) pair written in the manual cell
          // must match row.tokens in cell order, including each quoted value.
          final List<({String token, String value})> parsedPairs =
              _parseQuotedTokenPairs(cell);
          final List<({String token, String value})> expectedPairs =
              <({String token, String value})>[
                for (final _QuotedToken token in row.tokens)
                  (
                    token: token.tokenName,
                    value: _formatQuotedValue(
                      token.read(
                        token.colourToken ? token.colourSource! : _lightTheme,
                      ),
                    ),
                  ),
              ];
          expect(
            parsedPairs,
            expectedPairs,
            reason:
                '${row.id}: manual Default theme cell quoted (token, value) '
                'pairs must match row.tokens in order',
          );

          final Set<String> darkQuotedColors = <String>{
            for (final RegExpMatch m in _darkQuotedColorPattern.allMatches(
              cell,
            ))
              m.group(1)!,
          };
          final Set<String> verifiedDarkColors = <String>{};

          for (final _QuotedToken token in row.tokens) {
            if (token.colourToken) {
              final MarkdownThemeData source = token.colourSource!;
              final String ctorName = token.colourConstructorName!;
              final String formatted = _formatQuotedValue(token.read(source));
              expect(
                cell,
                contains('`${token.tokenName}` (`$formatted`) in `$ctorName`'),
                reason:
                    '${row.id}: colour token ${token.tokenName} must quote '
                    '$ctorName value $formatted',
              );
              if (token.darkColourSource != null) {
                final String darkFormatted = _formatQuotedValue(
                  token.read(token.darkColourSource!),
                );
                expect(
                  cell,
                  contains('(`$darkFormatted` in `MarkdownThemeData.dark()`)'),
                  reason:
                      '${row.id}: dark colour token ${token.tokenName} must '
                      'quote MarkdownThemeData.dark() value $darkFormatted',
                );
                verifiedDarkColors.add(darkFormatted);
              }
            } else {
              final Object? expected = token.read(_lightTheme);
              for (final MapEntry<String, MarkdownThemeData> entry
                  in allConstructors.entries) {
                expect(
                  token.read(entry.value),
                  expected,
                  reason:
                      '${row.id}: ${entry.key} disagrees with .light() on '
                      '${token.tokenName}',
                );
              }
              final String formatted = _formatQuotedValue(expected);
              expect(
                cell,
                contains('`${token.tokenName}` (`$formatted`)'),
                reason:
                    '${row.id}: manual cell must quote '
                    '`${token.tokenName}` (`$formatted`)',
              );
            }
          }

          expect(
            darkQuotedColors,
            verifiedDarkColors,
            reason:
                '${row.id}: every dark Color(...) quote in the manual cell '
                'must be backed by a darkColourSource token',
          );

          expect(
            _recipeKindOfCell(manual.recipe),
            row.recipeKind,
            reason:
                '${row.id}: manual recipe cell kind must match row.recipeKind',
          );
          if (row.recipeKind == _RecipeKind.notAdjustable) {
            expect(
              manual.recipe,
              'Not adjustable',
              reason: '${row.id}: non-adjustable row must say Not adjustable',
            );
          } else {
            final String normalizedRecipe = _collapseWhitespace(manual.recipe);
            for (final String quote in row.recipeQuotes) {
              expect(
                quote,
                isNot(contains('`')),
                reason: '${row.id}: recipeQuotes entry must be backtick-free',
              );
              expect(
                normalizedRecipe,
                contains(_collapseWhitespace(quote)),
                reason:
                    '${row.id}: manual recipe cell must contain quoted recipe '
                    'snippet "$quote"',
              );
            }
          }
        }
      },
    );

    // Mutations: change a default metric (for example thematicBreakThickness),
    // change .light()'s highlightFill, or break a widget layout/style default.
    for (final _LookRow row in _lookRows) {
      testWidgets('${row.id}: default theme measurement', (
        WidgetTester tester,
      ) async {
        await row.measureDefault(tester);
      });
    }

    // Mutations: break a documented recipe or paint a hairline stroke at
    // width 0 (using raw BorderSide(width: 0) instead of themeBorderSide).
    for (final _LookRow row in _lookRows) {
      if (row.recipeKind == _RecipeKind.notAdjustable) {
        test('${row.id}: marked Not adjustable in manual', () {
          expect(manualById[row.id]!.recipe, 'Not adjustable');
        });
      } else {
        testWidgets('${row.id}: GitHub recipe measurement at 16 px', (
          WidgetTester tester,
        ) async {
          await row.measureRecipe!(tester);
        });
      }
    }

    // Mutation: change toCss()'s `code, tt, samp` selector back to `code` or
    // hardcode a drifting px literal in toCss().
    test('toCss() emits every Look row default', () {
      final String css = _lightTheme.toCss(dark: _darkTheme);
      for (final _LookRow row in _lookRows) {
        row.cssProbe(css);
      }
    });
  });
}
