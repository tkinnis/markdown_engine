import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:markdown_engine_flutter/markdown_engine_flutter.dart';
import 'package:markdown_engine_flutter/src/fast_text.dart'
    show FastMarkdownText;
import 'package:markdown_engine_flutter/src/streaming_canvas.dart'
    show MarkdownStreamingCanvasLeaf, RenderMarkdownStreamingCanvas;
import 'package:markdown_engine_flutter/src/theme.dart'
    show markdownContainerTheme;

const Color _black = Color(0xFF000000);
const Color _white = Color(0xFFFFFFFF);

/// The WCAG 2 contrast ratio of two opaque colours.
double _contrast(Color a, Color b) {
  final double la = a.computeLuminance();
  final double lb = b.computeLuminance();
  return (math.max(la, lb) + 0.05) / (math.min(la, lb) + 0.05);
}

String _hex(Color c) => c.toARGB32().toRadixString(16).padLeft(8, '0');

/// Checks the rule for [fill] over [surface] and adds a line to [failures]
/// when the result is not opaque black or white, is not the one of the two
/// with the larger ratio against the composite, or contrasts below 4.58.
void _check(Color fill, Color surface, List<String> failures) {
  final Color composite = Color.alphaBlend(fill, surface);
  final Color result = markdownTextOnFill(fill: fill, surface: surface);
  final double onBlack = _contrast(composite, _black);
  final double onWhite = _contrast(composite, _white);
  final Color expected = onBlack >= onWhite ? _black : _white;
  final String where = 'fill ${_hex(fill)} over ${_hex(surface)}';
  if (result != _black && result != _white) {
    failures.add('$where: ${_hex(result)} is not opaque black or white');
    return;
  }
  if (result != expected) {
    failures.add(
      '$where: ${_hex(result)} where ${_hex(expected)} contrasts more '
      '(black ${onBlack.toStringAsFixed(2)}, '
      'white ${onWhite.toStringAsFixed(2)})',
    );
  }
  final double ratio = _contrast(composite, result);
  if (ratio < 4.58) {
    failures.add(
      '$where: ${_hex(result)} contrasts ${ratio.toStringAsFixed(2)}',
    );
  }
}

/// Every 0x10 step of a channel from 0x00 to 0xFF inclusive (17 values).
final List<int> _gridSteps = <int>[
  for (int v = 0x00; v < 0x100; v += 0x10) v,
  0xFF,
];

/// Opaque surfaces spread over the luminance range.
const List<Color> _surfaces = <Color>[
  Color(0xFFFFFFFF),
  Color(0xFF000000),
  Color(0xFF0F172A),
  Color(0xFF141218),
  Color(0xFFFEF7FF),
  Color(0xFF0D1117),
  Color(0xFF161B22),
  Color(0xFF1E293B),
  Color(0xFFE2E8F0),
  Color(0xFFF6F8FA),
  Color(0xFF101010),
  Color(0xFF202020),
  Color(0xFF303030),
  Color(0xFF404040),
  Color(0xFF505050),
  Color(0xFF606060),
  Color(0xFF707070),
  Color(0xFF808080),
  Color(0xFF909090),
  Color(0xFFA0A0A0),
  Color(0xFFB0B0B0),
  Color(0xFFC0C0C0),
  Color(0xFFD0D0D0),
  Color(0xFFE0E0E0),
  Color(0xFFF0F0F0),
  Color(0xFFFF0000),
  Color(0xFF00FF00),
  Color(0xFF0000FF),
  Color(0xFFFFFF00),
  Color(0xFF00FFFF),
  Color(0xFFFF00FF),
  Color(0xFF808000),
];

/// Fill colours laid over every surface at each tested alpha: a 5³ RGB grid
/// and the usual find colours.
final List<int> _fillRgbs = <int>[
  for (final int r in const <int>[0x00, 0x40, 0x80, 0xC0, 0xFF])
    for (final int g in const <int>[0x00, 0x40, 0x80, 0xC0, 0xFF])
      for (final int b in const <int>[0x00, 0x40, 0x80, 0xC0, 0xFF])
        (r << 16) | (g << 8) | b,
  0xEAB308,
  0xFACC15,
  0xF59E0B,
  0xFF9632,
  0x2563EB,
];

/// The text leaves of [span], each with the style it inherits merged in.
List<TextSpan> _leafSpans(InlineSpan? span) {
  final List<TextSpan> leaves = <TextSpan>[];
  void walk(InlineSpan? node, TextStyle? inherited) {
    if (node is! TextSpan) {
      return;
    }
    final TextStyle? merged = inherited == null
        ? node.style
        : (node.style == null ? inherited : inherited.merge(node.style));
    if (node.text != null && node.text!.isNotEmpty) {
      leaves.add(TextSpan(text: node.text, style: merged));
    }
    for (final InlineSpan child in node.children ?? const <InlineSpan>[]) {
      walk(child, merged);
    }
  }

  walk(span, null);
  return leaves;
}

/// What draws a text leaf of a view: a [FastMarkdownText], a [RichText] or
/// the streaming canvas.
enum _TextPath { fast, widget, canvas }

/// Every text leaf of the mounted views whose text is [text], with the path
/// that draws it. Fails when there is none.
List<({TextSpan span, _TextPath path})> _leavesWithText(
  WidgetTester tester,
  String text,
) {
  final List<({TextSpan span, _TextPath path})> found =
      <({TextSpan span, _TextPath path})>[];
  void add(InlineSpan? root, _TextPath path) {
    for (final TextSpan leaf in _leafSpans(root)) {
      if (leaf.text == text) {
        found.add((span: leaf, path: path));
      }
    }
  }

  for (final Widget w in tester.allWidgets) {
    if (w is RichText) {
      add(w.text, _TextPath.widget);
    } else if (w is FastMarkdownText) {
      add(w.textSpan, _TextPath.fast);
    }
  }
  for (final RenderMarkdownStreamingCanvas canvas
      in tester.renderObjectList<RenderMarkdownStreamingCanvas>(
        find.byType(MarkdownStreamingCanvasLeaf),
      )) {
    for (final ({
          String plainText,
          InlineSpan? span,
          Offset offset,
          double width,
          int lineCount,
        })
        run
        in canvas.debugTextRuns) {
      add(run.span, _TextPath.canvas);
    }
  }
  expect(found, isNotEmpty, reason: 'no text leaf "$text" is mounted');
  return found;
}

/// The colour [style] draws its decorations in.
Color? _lineColor(TextStyle? style) => style?.decorationColor ?? style?.color;

/// Pumps a [MarkdownView] of [data]. With [plainAmbient] the view sits under
/// a default text style that sets no decoration colour, so a decoration the
/// view builds without a colour draws in its text colour.
Future<void> _pumpView(
  WidgetTester tester,
  String data, {
  required MarkdownThemeData theme,
  MarkdownOptions? options,
  bool plainAmbient = false,
}) async {
  final Widget view = MarkdownView(
    data,
    theme: theme,
    options: options,
    selectable: false,
    delegates: const MarkdownBuilderDelegates(
      imagePolicy: MarkdownImagePolicy.block,
    ),
  );
  await tester.pumpWidget(
    MaterialApp(
      home: Scaffold(
        body: plainAmbient
            ? DefaultTextStyle(style: const TextStyle(), child: view)
            : view,
      ),
    ),
  );
  await tester.pump();
}

Future<void> _pumpDocument(
  WidgetTester tester,
  MarkdownDocument document, {
  required MarkdownThemeData theme,
}) async {
  await tester.pumpWidget(
    MaterialApp(
      home: Scaffold(
        body: MarkdownView.document(
          document: document,
          theme: theme,
          selectable: false,
        ),
      ),
    ),
  );
  await tester.pump();
}

Future<void> _pumpStreaming(
  WidgetTester tester,
  String data, {
  required MarkdownThemeData theme,
}) async {
  final StreamingMarkdownController stream = StreamingMarkdownController();
  addTearDown(stream.dispose);
  stream.append(data);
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
}

/// Expects every leaf of [text] to be drawn by [path] in [color].
void _expectLeaves(
  WidgetTester tester,
  String text, {
  required _TextPath path,
  required Color color,
}) {
  for (final ({TextSpan span, _TextPath path}) leaf in _leavesWithText(
    tester,
    text,
  )) {
    expect(leaf.path, path, reason: '"$text" is drawn by the expected path');
    expect(leaf.span.style?.color, color, reason: 'colour of "$text"');
  }
}

void main() {
  group('markdownTextOnFill', () {
    test('every opaque fill on the 17-step RGB grid gets the black or white '
        'with the larger contrast ratio, at least 4.58', () {
      // Mutation: choose black when the composite's computeLuminance() is
      // above 0.5 (red at #B56D37, where white gives 4.03).
      final List<String> failures = <String>[];
      for (final int r in _gridSteps) {
        for (final int g in _gridSteps) {
          for (final int b in _gridSteps) {
            final Color fill = Color.fromARGB(0xFF, r, g, b);
            for (final Color surface in const <Color>[
              Color(0xFFFFFFFF),
              Color(0xFF0F172A),
            ]) {
              _check(fill, surface, failures);
            }
          }
        }
      }
      expect(_gridSteps, hasLength(17));
      expect(failures, isEmpty);
    });

    test('the dark current-match composite #B56D37 takes black', () {
      // Mutation: choose black when the composite's computeLuminance() is
      // above 0.5; white gives 4.03 here.
      const Color fill = Color(0xFFB56D37);
      const Color surface = Color(0xFF0F172A);
      expect(markdownTextOnFill(fill: fill, surface: surface), _black);
      expect(
        _contrast(fill, _black),
        greaterThanOrEqualTo(math.sqrt(21.0) - 0.001),
      );
      expect(_contrast(fill, _white), lessThan(4.5));
    });

    test('translucent fills are chosen against their composite over each of '
        '32 opaque surfaces', () {
      // Mutation: compare against the fill without compositing (red at
      // 0x66EAB308 over #0F172A, where black gives 2.89).
      expect(_surfaces, hasLength(32));
      expect(_surfaces.toSet(), hasLength(32));
      final List<double> luminances = <double>[
        for (final Color s in _surfaces) s.computeLuminance(),
      ]..sort();
      expect(luminances.first, 0.0);
      expect(luminances.last, 1.0);
      final List<String> failures = <String>[];
      for (final int alpha in const <int>[0x00, 0x66, 0xB3, 0xFF]) {
        for (final int rgb in _fillRgbs) {
          final Color fill = Color((alpha << 24) | rgb);
          for (final Color surface in _surfaces) {
            _check(fill, surface, failures);
          }
        }
      }
      expect(failures, isEmpty);
    });

    test('a translucent yellow over a dark page takes white', () {
      // Mutation: compare against the fill without compositing; black
      // gives 2.89 against the composite.
      const Color fill = Color(0x66EAB308);
      const Color surface = Color(0xFF0F172A);
      expect(markdownTextOnFill(fill: fill, surface: surface), _white);
      expect(_contrast(Color.alphaBlend(fill, surface), _black), lessThan(3.0));
    });

    test(
      'the default inline code chips are chosen against their composite',
      () {
        final List<String> failures = <String>[];
        _check(const Color(0x1F818B98), const Color(0xFFFFFFFF), failures);
        _check(const Color(0x33656C76), const Color(0xFF0F172A), failures);
        expect(failures, isEmpty);
        expect(
          markdownTextOnFill(
            fill: const Color(0x1F818B98),
            surface: const Color(0xFFFFFFFF),
          ),
          _black,
        );
        expect(
          markdownTextOnFill(
            fill: const Color(0x33656C76),
            surface: const Color(0xFF0F172A),
          ),
          _white,
        );
      },
    );

    test('a translucent surface fails the debug assertion', () {
      expect(
        () => markdownTextOnFill(
          fill: const Color(0x66EAB308),
          surface: const Color(0x80FFFFFF),
        ),
        throwsAssertionError,
      );
    });
  });

  group('mark text colour', () {
    const MarkdownThemeData dark = MarkdownThemeData.dark();
    const Color custom = Color(0xFF7C3AED);
    const Color footnoteGrey = Color(0xFF94A3B8);

    test('dark() quote text on a mark measures 4.09:1 and the default text '
        '8.51:1', () {
      // The composite as the display stores it, 8 bits per channel.
      final Color composite = Color(
        Color.alphaBlend(
          dark.highlightFill,
          dark.effectivePageBackground,
        ).toARGB32(),
      );
      expect(composite, const Color(0xFF4D3D1D));
      expect(
        _contrast(
          dark.effectiveBlockquoteForeground,
          composite,
        ).toStringAsFixed(2),
        '4.09',
      );
      expect(_contrast(dark.foreground, composite).toStringAsFixed(2), '8.51');
    });

    // Mutation for the three cases below: drop the mark colour from
    // resolveHighlightStyle (red on all three: the text keeps the quote's
    // colour). Mutation: pass the inherited style instead of
    // resolveHighlightStyle at one call site (red on that site's case).

    testWidgets('a mark in a dark block quote draws in foreground on the fast '
        'path', (WidgetTester tester) async {
      await _pumpView(tester, '> ==fastmark==', theme: dark);
      _expectLeaves(
        tester,
        'fastmark',
        path: _TextPath.fast,
        color: dark.foreground,
      );
      for (final ({TextSpan span, _TextPath path}) leaf in _leavesWithText(
        tester,
        'fastmark',
      )) {
        expect(leaf.span.style?.backgroundColor, dark.highlightFill);
      }
    });

    testWidgets('a <mark> tag in a dark block quote draws in foreground', (
      WidgetTester tester,
    ) async {
      await _pumpView(
        tester,
        '> <mark>tagmark</mark>',
        theme: dark,
        options: MarkdownOptions.github().copyWith(
          htmlTagSet: MarkdownHtmlTagSet.engine,
        ),
      );
      _expectLeaves(
        tester,
        'tagmark',
        path: _TextPath.fast,
        color: dark.foreground,
      );
      for (final ({TextSpan span, _TextPath path}) leaf in _leavesWithText(
        tester,
        'tagmark',
      )) {
        expect(leaf.span.style?.backgroundColor, dark.highlightFill);
      }
    });

    testWidgets('a mark beside an image in a dark block quote draws in '
        'foreground on the widget path', (WidgetTester tester) async {
      await _pumpView(tester, '> ==widgetmark== ![p](a.png)', theme: dark);
      _expectLeaves(
        tester,
        'widgetmark',
        path: _TextPath.widget,
        color: dark.foreground,
      );
    });

    testWidgets('a mark in a streamed block quote draws in foreground at both '
        'canvas quote sites', (WidgetTester tester) async {
      // The canvas draws a document of more than one block. Mutation: build
      // either canvas quote theme (the shared one, or the one a quote inside
      // a quote builds from its theme override) with copyWith instead of
      // markdownContainerTheme (red on that site's case).
      await _pumpStreaming(tester, 'Lead.\n\n> ==outer==', theme: dark);
      _expectLeaves(
        tester,
        'outer',
        path: _TextPath.canvas,
        color: dark.foreground,
      );

      await _pumpStreaming(tester, 'Lead.\n\n> > ==inner==', theme: dark);
      _expectLeaves(
        tester,
        'inner',
        path: _TextPath.canvas,
        color: dark.foreground,
      );
    });

    testWidgets('a mark in an h6 heading, a footnote and a quote inside a '
        'footnote draws in foreground', (WidgetTester tester) async {
      // Mutation: build the footnote section's or a lone definition's theme
      // with copyWith (red on that site's footnoteForeground case).
      // Mutation: markdownContainerTheme takes the mark colour from the
      // sub-theme's foreground (red on the quote inside the footnote under
      // footnoteForeground).
      const String doc =
          '###### ==headmark==\n\nText[^1] and more[^2].\n\n'
          '[^1]: ==notemark==\n\n[^2]: > ==quotemark==\n';
      for (final MarkdownThemeData theme in <MarkdownThemeData>[
        dark,
        const MarkdownThemeData.dark(footnoteForeground: footnoteGrey),
      ]) {
        await _pumpView(tester, doc, theme: theme);
        for (final String text in <String>[
          'headmark',
          'notemark',
          'quotemark',
        ]) {
          for (final ({TextSpan span, _TextPath path}) leaf in _leavesWithText(
            tester,
            text,
          )) {
            expect(
              leaf.span.style?.color,
              dark.foreground,
              reason:
                  '"$text" with footnoteForeground ${theme.footnoteForeground}',
            );
          }
        }

        final MarkdownDocument parsed = const MarkdownEngine().parse(
          doc,
          options: const MarkdownOptions(),
        );
        final FootnoteSectionNode section = parsed.blocks
            .whereType<FootnoteSectionNode>()
            .single;
        await _pumpDocument(
          tester,
          MarkdownDocument(source: doc, blocks: section.definitions),
          theme: theme,
        );
        expect(find.byType(FastMarkdownText), findsWidgets);
        for (final String text in <String>['notemark', 'quotemark']) {
          for (final ({TextSpan span, _TextPath path}) leaf in _leavesWithText(
            tester,
            text,
          )) {
            expect(
              leaf.span.style?.color,
              dark.foreground,
              reason:
                  'lone definition "$text" with footnoteForeground '
                  '${theme.footnoteForeground}',
            );
          }
        }
      }
    });

    testWidgets('a theme derived with copyWith(foreground:) marks in that '
        'foreground', (WidgetTester tester) async {
      // Mutation: the public copyWith keeps the mark colour when it is given
      // a foreground (red on the theme derived from a container sub-theme,
      // whose marks would keep the root foreground).
      await _pumpView(
        tester,
        '> ==derived==',
        theme: dark.copyWith(foreground: custom),
      );
      _expectLeaves(tester, 'derived', path: _TextPath.fast, color: custom);

      final MarkdownThemeData subTheme = markdownContainerTheme(
        dark,
        foreground: dark.muted,
      );
      expect(
        subTheme.resolveHighlightStyle(subTheme.bodyTextStyle()).color,
        dark.foreground,
      );
      await _pumpView(
        tester,
        '==fromsub==',
        theme: subTheme.copyWith(foreground: custom),
      );
      _expectLeaves(tester, 'fromsub', path: _TextPath.fast, color: custom);
    });

    test('the mark colour is part of theme equality and hashing, and lerp '
        'drops it between the ends', () {
      // Mutation: leave the mark colour out of == (red: the sub-theme equals
      // the same theme built by copyWith). Mutation: leave it out of
      // hashCode (red: the two themes, which differ only in the mark colour,
      // hash equal). Mutation: lerp keeps a's mark colour (red: the lerped
      // theme marks in a's root foreground). Mutation: lerp builds a new
      // theme at t = 0 (red: the end theme is not returned as given).
      final MarkdownThemeData subTheme = markdownContainerTheme(
        dark,
        foreground: dark.muted,
      );
      final MarkdownThemeData plain = dark.copyWith(
        foreground: dark.muted,
        codeForeground: dark.foreground,
      );
      expect(subTheme == plain, isFalse);
      // The mark colour is the only field in which the two themes differ.
      expect(subTheme.hashCode, isNot(plain.hashCode));
      expect(markdownContainerTheme(dark, foreground: dark.muted), subTheme);
      expect(
        subTheme.copyWith(fontSize: 20.0),
        markdownContainerTheme(dark, foreground: dark.muted, fontSize: 20.0),
      );
      expect(
        subTheme.copyWith(fontSize: 20.0).hashCode,
        markdownContainerTheme(
          dark,
          foreground: dark.muted,
          fontSize: 20.0,
        ).hashCode,
      );
      final MarkdownThemeData lerped = MarkdownThemeData.lerp(
        subTheme,
        subTheme.copyWith(fontSize: 20.0),
        0.5,
      );
      expect(
        lerped.resolveHighlightStyle(lerped.bodyTextStyle()).color,
        dark.muted,
      );
      for (final double t in <double>[0.0, 1.0]) {
        final MarkdownThemeData end = MarkdownThemeData.lerp(
          t == 0.0 ? subTheme : plain,
          t == 0.0 ? plain : subTheme,
          t,
        );
        expect(identical(end, subTheme), isTrue, reason: 't = $t');
        expect(
          end.resolveHighlightStyle(end.bodyTextStyle()).color,
          dark.foreground,
          reason: 't = $t',
        );
      }
    });

    testWidgets('a link keeps its colour inside a mark, and a mark inside a '
        'link keeps the link underline colour', (WidgetTester tester) async {
      // Mutation: give the mark's decorations the marked text colour (red:
      // the underline under the marked link text draws in foreground).
      // Mutation: drop the mark colour from resolveHighlightStyle (red: the
      // marked link text keeps the link colour).
      await _pumpView(
        tester,
        '[==inlink==](https://example.com) and '
        '==[linkin](https://example.com)==',
        theme: dark,
      );
      for (final ({TextSpan span, _TextPath path}) leaf in _leavesWithText(
        tester,
        'inlink',
      )) {
        expect(leaf.span.style?.color, dark.foreground);
        expect(
          leaf.span.style?.decoration?.contains(TextDecoration.underline),
          isTrue,
        );
        expect(_lineColor(leaf.span.style), dark.effectiveLinkColor);
      }
      for (final ({TextSpan span, _TextPath path}) leaf in _leavesWithText(
        tester,
        'linkin',
      )) {
        expect(leaf.span.style?.color, dark.effectiveLinkColor);
        expect(leaf.span.style?.backgroundColor, dark.highlightFill);
      }
    });

    testWidgets('a strikethrough around a mark keeps its colour across it, '
        'and one inside a mark draws in foreground', (
      WidgetTester tester,
    ) async {
      // Mutation: drop the ancestor-decoration pin (red: the line through the
      // marked word draws in foreground instead of the quote's muted
      // colour).
      await _pumpView(
        tester,
        '> ~~left ==struck== right~~\n\n> ==~~inside~~==',
        theme: dark,
        plainAmbient: true,
      );
      final Color quoteColour = dark.effectiveBlockquoteForeground;
      for (final String side in <String>['left ', ' right']) {
        for (final ({TextSpan span, _TextPath path}) leaf in _leavesWithText(
          tester,
          side,
        )) {
          expect(leaf.span.style?.color, quoteColour);
          expect(_lineColor(leaf.span.style), quoteColour);
        }
      }
      for (final ({TextSpan span, _TextPath path}) leaf in _leavesWithText(
        tester,
        'struck',
      )) {
        expect(leaf.span.style?.color, dark.foreground);
        expect(
          leaf.span.style?.decoration?.contains(TextDecoration.lineThrough),
          isTrue,
        );
        expect(_lineColor(leaf.span.style), quoteColour);
      }
      for (final ({TextSpan span, _TextPath path}) leaf in _leavesWithText(
        tester,
        'inside',
      )) {
        expect(leaf.span.style?.color, dark.foreground);
        expect(
          leaf.span.style?.decoration?.contains(TextDecoration.lineThrough),
          isTrue,
        );
        expect(_lineColor(leaf.span.style), dark.foreground);
      }
    });

    testWidgets('an underline that encloses a mark keeps its own colour '
        'across it', (WidgetTester tester) async {
      // The abbr underline has a colour of its own (muted) that differs from
      // the text it underlines (foreground). Mutation: pin base.color
      // instead of base.decorationColor ?? base.color in
      // resolveHighlightStyle (red: the underline under the marked word
      // draws in foreground).
      await _pumpView(
        tester,
        'a <abbr title="t">left <mark>abbrmark</mark> right</abbr>',
        theme: dark,
        options: MarkdownOptions.github().copyWith(
          htmlTagSet: MarkdownHtmlTagSet.engine,
        ),
      );
      for (final String side in <String>['left ', ' right']) {
        for (final ({TextSpan span, _TextPath path}) leaf in _leavesWithText(
          tester,
          side,
        )) {
          expect(leaf.span.style?.color, dark.foreground);
          expect(leaf.span.style?.decorationColor, dark.muted);
        }
      }
      for (final ({TextSpan span, _TextPath path}) leaf in _leavesWithText(
        tester,
        'abbrmark',
      )) {
        expect(leaf.span.style?.color, dark.foreground);
        expect(
          leaf.span.style?.decoration?.contains(TextDecoration.underline),
          isTrue,
        );
        expect(leaf.span.style?.decorationColor, dark.muted);
        expect(leaf.span.style?.backgroundColor, dark.highlightFill);
      }
    });

    testWidgets('a highlightStyle colour takes precedence', (
      WidgetTester tester,
    ) async {
      // Mutation: apply foreground after merging highlightStyle (red: the
      // text is foreground).
      await _pumpView(
        tester,
        '> ==styled==',
        theme: const MarkdownThemeData.dark(
          highlightStyle: TextStyle(color: custom),
        ),
      );
      _expectLeaves(tester, 'styled', path: _TextPath.fast, color: custom);
    });
  });
}
