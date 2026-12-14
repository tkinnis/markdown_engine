import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:markdown_engine_flutter/markdown_engine_flutter.dart';
// ignore: implementation_imports
import 'package:markdown_engine_flutter/src/built_in_mermaid.dart'
    show DerivedMermaidTheme, deriveMermaidTheme;
// ignore: implementation_imports
import 'package:markdown_engine_flutter/src/fast_text.dart'
    show RenderMarkdownParagraph;

/// The least contrast the default inline-code chip keeps against each surface
/// it sits on, so a code span stays visible as a pill.
const double chipMinContrast = 1.10;

/// The page each default theme is drawn on.
const Color _lightPage = Color(0xFFFFFFFF);
const Color _darkPage = Color(0xFF0F172A);

const Color _inlineFill = Color(0x80C2185B);
const Color _headerFill = Color(0xFF2E7D32);
const Color _codeFill = Color(0xFF1565C0);

/// A theme whose three fills are distinct, so each pill names the token it
/// reads.
const MarkdownThemeData _distinctFills = MarkdownThemeData(
  foreground: Color(0xFF111111),
  muted: Color(0xFF555555),
  accent: Color(0xFF0066CC),
  codeBackground: _codeFill,
  tableHeaderBackground: _headerFill,
  inlineCodeBackground: _inlineFill,
  border: Color(0xFFCCCCCC),
);

/// The WCAG 2 contrast ratio of two opaque colours.
double _contrast(Color a, Color b) {
  final double la = a.computeLuminance();
  final double lb = b.computeLuminance();
  return (math.max(la, lb) + 0.05) / (math.min(la, lb) + 0.05);
}

String _hexRgb(Color color) =>
    '#${(color.toARGB32() & 0x00FFFFFF).toRadixString(16).padLeft(6, '0')}';

/// The background colour of the first painted text span reading [target].
Color? _spanFill(WidgetTester tester, String target) {
  Color? found;
  bool visit(InlineSpan span) {
    if (span is TextSpan && span.text == target) {
      found = span.style?.backgroundColor;
      return false;
    }
    return true;
  }

  for (final RenderObject ro
      in Set<RenderObject>.identity()..addAll(tester.allRenderObjects)) {
    final InlineSpan? root = switch (ro) {
      RenderMarkdownParagraph() => ro.paintedText,
      RenderParagraph() => ro.text,
      _ => null,
    };
    if (root == null) {
      continue;
    }
    root.visitChildren(visit);
    if (found != null) {
      return found;
    }
  }
  return null;
}

/// The fill of the card drawn under the semantics label [label].
Color? _cardFill(WidgetTester tester, String label) {
  final Finder card = find.descendant(
    of: find.byWidgetPredicate(
      (Widget w) => w is Semantics && w.properties.label == label,
    ),
    matching: find.byType(DecoratedBox),
  );
  final Decoration decoration = tester
      .widget<DecoratedBox>(card.first)
      .decoration;
  return (decoration as BoxDecoration).color;
}

List<String> _cssRuleBody(String css, String selector) {
  final int open = css.indexOf('$selector {');
  expect(open, isNonNegative, reason: 'toCss writes a "$selector" rule');
  final int start = css.indexOf('{', open) + 1;
  final int end = css.indexOf('}', start);
  return css
      .substring(start, end)
      .split('\n')
      .map((String line) => line.trim())
      .where((String line) => line.isNotEmpty)
      .toList();
}

void main() {
  group('every inline pill reads the inline-code fill', () {
    testWidgets('code span and math source pill draw the inline-code fill; '
        'the kbd card keeps the code background', (WidgetTester tester) async {
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: MarkdownView(
              r'Alpha `code` and $x$ with <kbd>K</kbd> omega.',
              theme: _distinctFills,
              scrollable: false,
              options: const MarkdownOptions(math: true),
              delegates: const MarkdownBuilderDelegates(
                enableBuiltInMath: false,
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);

      expect(_spanFill(tester, 'code'), _inlineFill);
      expect(_cardFill(tester, 'Math: x'), _inlineFill);
      expect(_cardFill(tester, 'Key K'), _codeFill);
    });

    test(
      'code in a diagram label draws the inline-code fill over the card',
      () {
        final DerivedMermaidTheme derived = deriveMermaidTheme(_distinctFills);
        expect(
          derived.palette.code,
          _hexRgb(Color.alphaBlend(_inlineFill, derived.cardBackground)),
        );
        expect(
          derived.palette.code,
          isNot(_hexRgb(Color.alphaBlend(_headerFill, derived.cardBackground))),
        );
      },
    );

    test('toCss gives the inline math source pill the inline-code fill', () {
      final List<String> mathInline = _cssRuleBody(
        _distinctFills.toCss(),
        '.math-inline',
      );
      expect(
        mathInline,
        contains('background-color: var(--md-inline-code-bg);'),
      );
    });
  });

  group('the default themes draw a translucent chip', () {
    final Map<String, (MarkdownThemeData, Color, Color)> themes =
        <String, (MarkdownThemeData, Color, Color)>{
          'light()': (
            const MarkdownThemeData.light(),
            const Color(0x1F818B98),
            _lightPage,
          ),
          'dark()': (
            const MarkdownThemeData.dark(),
            const Color(0x33656C76),
            _darkPage,
          ),
        };

    for (final MapEntry<String, (MarkdownThemeData, Color, Color)> entry
        in themes.entries) {
      final (MarkdownThemeData theme, Color chip, Color page) = entry.value;
      test('${entry.key} sets its inlineCodeBackground chip, visible on the '
          'page, the table header fill and the diagram card', () {
        expect(theme.inlineCodeBackground, chip);
        final Map<String, Color> surfaces = <String, Color>{
          'page': page,
          'table header fill': theme.effectiveTableHeaderBackground,
          'diagram card': deriveMermaidTheme(theme).cardBackground,
        };
        for (final MapEntry<String, Color> surface in surfaces.entries) {
          final Color composite = Color.alphaBlend(
            theme.effectiveInlineCodeBackground,
            surface.value,
          );
          expect(
            _contrast(composite, surface.value),
            greaterThanOrEqualTo(chipMinContrast),
            reason: 'chip over the ${surface.key}',
          );
        }
      });
    }

    test('the fallback theme carries the light chip', () {
      expect(
        MarkdownThemeData.fallback.inlineCodeBackground,
        const Color(0x1F818B98),
      );
    });
  });
}
