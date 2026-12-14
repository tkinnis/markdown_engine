import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:markdown_engine_flutter/markdown_engine_flutter.dart';
import 'package:markdown_engine_flutter/src/design_values.dart';
import 'package:markdown_engine_flutter/src/fast_text.dart'
    show FastMarkdownText;
import 'package:markdown_engine_flutter/src/streaming_canvas.dart'
    show MarkdownStreamingCanvasLeaf, RenderMarkdownStreamingCanvas;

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
          'nodes: summaryNodes',
          'disclosure summary text, drawn only in a summary row',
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
}
