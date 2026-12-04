import 'dart:io';
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart' show FontLoader;
import 'package:flutter_test/flutter_test.dart';
import 'package:markdown_engine_flutter/markdown_engine_flutter.dart';
import 'package:markdown_engine_flutter/src/fast_text.dart'
    show FastMarkdownText;
import 'package:markdown_engine_flutter/src/streaming_canvas.dart'
    show MarkdownStreamingCanvasLeaf, RenderMarkdownStreamingCanvas;

String _readGithubFixture(String fileName) {
  return File('../../corpus/github/inputs/$fileName').readAsStringSync();
}

final class _RecordedDrawRRect {
  const _RecordedDrawRRect({
    required this.rrect,
    required this.color,
    required this.style,
    required this.strokeWidth,
  });

  final RRect rrect;
  final Color color;
  final PaintingStyle style;
  final double strokeWidth;
}

final class _RecordedDrawPath {
  const _RecordedDrawPath({
    required this.bounds,
    required this.color,
    required this.strokeWidth,
  });

  final Rect bounds;
  final Color color;
  final double strokeWidth;
}

final class _RecordedDrawRect {
  const _RecordedDrawRect({
    required this.rect,
    required this.color,
    required this.style,
    required this.strokeWidth,
  });

  final Rect rect;
  final Color color;
  final PaintingStyle style;
  final double strokeWidth;
}

final class _RecordingCanvas implements Canvas {
  final List<_RecordedDrawRRect> rrects = <_RecordedDrawRRect>[];
  final List<_RecordedDrawPath> paths = <_RecordedDrawPath>[];
  final List<_RecordedDrawRect> rects = <_RecordedDrawRect>[];

  @override
  void drawRRect(RRect rrect, Paint paint) {
    rrects.add(
      _RecordedDrawRRect(
        rrect: rrect,
        color: paint.color,
        style: paint.style,
        strokeWidth: paint.strokeWidth,
      ),
    );
  }

  @override
  void drawPath(Path path, Paint paint) {
    paths.add(
      _RecordedDrawPath(
        bounds: path.getBounds(),
        color: paint.color,
        strokeWidth: paint.strokeWidth,
      ),
    );
  }

  @override
  void drawRect(Rect rect, Paint paint) {
    rects.add(
      _RecordedDrawRect(
        rect: rect,
        color: paint.color,
        style: paint.style,
        strokeWidth: paint.strokeWidth,
      ),
    );
  }

  @override
  Rect getLocalClipBounds() => const Rect.fromLTWH(0.0, 0.0, 10000.0, 10000.0);

  @override
  void save() {}

  @override
  void restore() {}

  @override
  void translate(double dx, double dy) {}

  @override
  void clipRect(
    Rect rect, {
    ui.ClipOp clipOp = ui.ClipOp.intersect,
    bool doAntiAlias = true,
  }) {}

  @override
  void drawLine(Offset p1, Offset p2, Paint paint) {}

  @override
  void drawCircle(Offset c, double radius, Paint paint) {}

  @override
  void drawParagraph(ui.Paragraph paragraph, Offset offset) {}

  @override
  dynamic noSuchMethod(Invocation invocation) => null;
}

final class _RecordingPaintingContext extends PaintingContext {
  _RecordingPaintingContext(this._canvas, Rect bounds)
    : super(ContainerLayer(), bounds);

  final Canvas _canvas;

  @override
  Canvas get canvas => _canvas;
}

_RecordingCanvas _recordRenderBoxPaint(RenderBox box) {
  final _RecordingCanvas canvas = _RecordingCanvas();
  final _RecordingPaintingContext ctx = _RecordingPaintingContext(
    canvas,
    Offset.zero & box.size,
  );
  box.paint(ctx, Offset.zero);
  return canvas;
}

List<TextSpan> _collectLeafTextSpans(InlineSpan? span) {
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
    final List<InlineSpan>? children = node.children;
    if (children != null) {
      for (final InlineSpan child in children) {
        walk(child, merged);
      }
    }
  }

  walk(span, null);
  return leaves;
}

bool _robotoFontLoaded = false;

Directory? _locateFlutterMaterialFontsDir() {
  final String? envRoot = Platform.environment['FLUTTER_ROOT'];
  if (envRoot != null && envRoot.isNotEmpty) {
    final Directory candidate = Directory(
      '$envRoot/bin/cache/artifacts/material_fonts',
    );
    if (candidate.existsSync()) {
      return candidate;
    }
  }

  Directory current = File(Platform.resolvedExecutable).parent;
  for (int i = 0; i < 10; i++) {
    final Directory candidate = Directory(
      '${current.path}/bin/cache/artifacts/material_fonts',
    );
    if (candidate.existsSync()) {
      return candidate;
    }
    final Directory directCandidate = Directory(
      '${current.path}/cache/artifacts/material_fonts',
    );
    if (directCandidate.existsSync()) {
      return directCandidate;
    }
    final Directory parent = current.parent;
    if (parent.path == current.path) {
      break;
    }
    current = parent;
  }
  return null;
}

Future<void> _ensureRobotoFontLoaded(WidgetTester tester) async {
  if (_robotoFontLoaded) {
    return;
  }
  await tester.runAsync(() async {
    final Directory? materialFontsDir = _locateFlutterMaterialFontsDir();
    if (materialFontsDir == null) {
      return;
    }
    final File regularFile = File(
      '${materialFontsDir.path}/Roboto-Regular.ttf',
    );
    if (!regularFile.existsSync()) {
      return;
    }
    final Uint8List bytes = await regularFile.readAsBytes();
    final FontLoader loader = FontLoader('Roboto')
      ..addFont(Future<ByteData>.value(ByteData.sublistView(bytes)));
    await loader.load();
  });
  _robotoFontLoaded = true;
}

Finder _findRichTexts() => find.byWidgetPredicate((Widget w) => w is RichText);

TextSpan _findSpanContaining(WidgetTester tester, String needle) {
  for (final FastMarkdownText w in tester.widgetList<FastMarkdownText>(
    find.byType(FastMarkdownText),
  )) {
    for (final TextSpan leaf in _collectLeafTextSpans(w.textSpan)) {
      if ((leaf.text ?? '').contains(needle)) {
        return leaf;
      }
    }
  }
  for (final RichText w in tester.widgetList<RichText>(_findRichTexts())) {
    for (final TextSpan leaf in _collectLeafTextSpans(w.text)) {
      if ((leaf.text ?? '').contains(needle)) {
        return leaf;
      }
    }
  }
  fail('No TextSpan containing "$needle" found.');
}

void main() {
  group('Theme metrics, typography, color tokens, and CSS export', () {
    test('metrics classes and MarkdownThemeData copyWith, lerp, equality, and hashCode', () {
      // Mutation that must fail this test: omitting any field from copyWith,
      // lerp, ==, or hashCode, or dropping identical / t==0 / t==1 guards in
      // lerp.
      const MarkdownBlockMetrics bmA = MarkdownBlockMetrics();
      final MarkdownBlockMetrics bmB = bmA.copyWith(
        nestedBlockSpacingFactor: 1.25,
        majorHeadingTopPadding: 16.0,
        minorHeadingTopPadding: 8.0,
        headingDividerSpacing: 10.0,
        headingDividerThickness: 2.0,
        thematicBreakVerticalPadding: 12.0,
        thematicBreakThickness: 3.0,
        blockquoteBorderWidth: 6.0,
        blockquotePaddingStart: 20.0,
        blockquotePaddingEnd: 16.0,
        blockquotePaddingVertical: 14.0,
        blockquoteFallbackAlpha: 0.65,
        alertBorderWidth: 6.0,
        alertBorderRadius: 12.0,
        alertPaddingStart: 18.0,
        alertPaddingEnd: 18.0,
        alertPaddingTop: 14.0,
        alertPaddingBottom: 16.0,
        alertIconBadgeSize: 24.0,
        alertIconBadgeFillAlpha: 0.28,
        alertIconFontSize: 14.0,
        alertHeaderGap: 12.0,
        alertTitleFontScale: 1.0,
        alertBodySpacing: 12.0,
        definitionGroupSpacing: 14.0,
        definitionIndent: 24.0,
        definitionTopSpacing: 8.0,
        definitionBarWidth: 4.0,
        definitionContentPaddingStart: 14.0,
        footnoteRuleTopPadding: 12.0,
        footnoteRuleBottomPadding: 14.0,
        footnoteRuleThickness: 2.0,
        footnoteItemSpacing: 12.0,
        footnoteFontScale: 0.8,
        footnoteGutterWidth: 32.0,
        footnoteGutterGap: 12.0,
        footnoteFirstBacklinkGap: 8.0,
        footnoteRepeatBacklinkGap: 10.0,
        footnoteTrailingWrapTopGap: 6.0,
      );
      expect(bmA, isNot(bmB));
      expect(bmA.hashCode, isNot(bmB.hashCode));
      expect(identical(MarkdownBlockMetrics.lerp(bmA, bmA, 0.5), bmA), isTrue);
      expect(MarkdownBlockMetrics.lerp(bmA, bmB, 0.0), equals(bmA));
      expect(MarkdownBlockMetrics.lerp(bmA, bmB, 1.0), equals(bmB));
      final MarkdownBlockMetrics bmMid = MarkdownBlockMetrics.lerp(
        bmA,
        bmB,
        0.5,
      );
      expect(bmMid.nestedBlockSpacingFactor, closeTo(1.0, 1e-6));
      expect(bmMid.blockquoteBorderWidth, closeTo(5.0, 1e-6));
      expect(bmMid.footnoteGutterWidth, closeTo(28.0, 1e-6));

      const MarkdownListMetrics lmA = MarkdownListMetrics();
      final MarkdownListMetrics lmB = lmA.copyWith(
        tightItemSpacing: 8.0,
        looseItemSpacing: 12.0,
        tightChildSpacing: 8.0,
        looseChildSpacingFactor: 0.85,
        markerGap: 12.0,
        unorderedMarkerWidth: 22.0,
        orderedMarkerMinWidth: 34.0,
        orderedMarkerCharWidthFactor: 0.75,
        checkboxSize: 20.0,
        checkboxBorderRadius: 5.5,
        checkboxBorderWidth: 2.5,
        checkboxGlyphFontSize: 15.0,
        checkboxStrokeWidth: 2.2,
        bulletRadius: 3.5,
        bulletStrokeWidth: 1.75,
        squareBulletSize: 6.5,
        scaleWithFontSize: true,
      );
      expect(lmA, isNot(lmB));
      expect(lmA.hashCode, isNot(lmB.hashCode));
      expect(identical(MarkdownListMetrics.lerp(lmA, lmA, 0.5), lmA), isTrue);
      expect(MarkdownListMetrics.lerp(lmA, lmB, 0.0), equals(lmA));
      expect(MarkdownListMetrics.lerp(lmA, lmB, 1.0), equals(lmB));
      final MarkdownListMetrics lmMid = MarkdownListMetrics.lerp(lmA, lmB, 0.5);
      expect(lmMid.checkboxSize, closeTo(18.0, 1e-6));
      expect(lmMid.scaleWithFontSize, isTrue);
      expect(lmA.scaleFactorFor(24.0), 1.0);
      expect(lmB.scaleFactorFor(24.0), 1.5);
      expect(lmB.effectiveCheckboxSize(24.0), 30.0);

      const MarkdownTableMetrics tmA = MarkdownTableMetrics();
      final MarkdownTableMetrics tmB = tmA.copyWith(
        cellPaddingHorizontal: 16.0,
        cellPaddingVertical: 12.0,
        maxCellWidth: 500.0,
        minColumnWidth: 64.0,
        borderWidth: 2.0,
        borderRadius: 10.0,
        stripeFallbackAlpha: 0.55,
        captionBottomSpacing: 10.0,
        captionFontScale: 1.0,
      );
      expect(tmA, isNot(tmB));
      expect(tmA.hashCode, isNot(tmB.hashCode));
      expect(identical(MarkdownTableMetrics.lerp(tmA, tmA, 0.5), tmA), isTrue);
      expect(MarkdownTableMetrics.lerp(tmA, tmB, 0.0), equals(tmA));
      expect(MarkdownTableMetrics.lerp(tmA, tmB, 1.0), equals(tmB));
      final MarkdownTableMetrics tmMid = MarkdownTableMetrics.lerp(
        tmA,
        tmB,
        0.5,
      );
      expect(tmMid.cellPaddingHorizontal, closeTo(14.0, 1e-6));
      expect(tmMid.minColumnWidth, closeTo(44.0, 1e-6));

      const MarkdownChromeMetrics cmA = MarkdownChromeMetrics();
      // Verify exact frontmatter defaults preserve 0.2.1 goldens.
      expect(cmA.frontmatterBackgroundAlpha, 0.65);
      expect(cmA.frontmatterBadgeFillAlpha, 0.14);
      expect(cmA.frontmatterBadgeFontScale, 0.72);
      expect(cmA.frontmatterBadgeLetterSpacing, 0.5);
      expect(cmA.frontmatterHeaderGap, 8.0);
      expect(cmA.frontmatterTitleFontScale, 0.8);
      expect(cmA.frontmatterBodyTopSpacing, 8.0);
      expect(cmA.frontmatterEntryVerticalPadding, 2.5);
      expect(cmA.frontmatterRawFontScale, 0.82);
      expect(cmA.frontmatterChipPaddingHorizontal, 7.0);
      expect(cmA.frontmatterChipFillAlpha, 0.45);
      expect(cmA.frontmatterChipBorderRadius, 999.0);

      final MarkdownChromeMetrics cmB = cmA.copyWith(
        cardBorderRadius: 12.0,
        cardBorderWidth: 2.0,
        focusBorderWidth: 2.5,
        focusBorderRadius: 8.0,
        codeBodyPadding: 20.0,
        codeCopyFeedbackDuration: const Duration(milliseconds: 2500),
        frontmatterPadding: 18.0,
        detailsChevronWidth: 24.0,
        kbdBorderRadius: 8.0,
        mermaidCardPadding: 22.0,
      );
      expect(cmA, isNot(cmB));
      expect(cmA.hashCode, isNot(cmB.hashCode));
      expect(identical(MarkdownChromeMetrics.lerp(cmA, cmA, 0.5), cmA), isTrue);
      expect(MarkdownChromeMetrics.lerp(cmA, cmB, 0.0), equals(cmA));
      expect(MarkdownChromeMetrics.lerp(cmA, cmB, 1.0), equals(cmB));
      final MarkdownChromeMetrics cmMid = MarkdownChromeMetrics.lerp(
        cmA,
        cmB,
        0.5,
      );
      expect(cmMid.cardBorderRadius, closeTo(10.0, 1e-6));
      expect(
        cmMid.codeCopyFeedbackDuration,
        const Duration(milliseconds: 2000),
      );

      // Alert palette and colors identical guards.
      const MarkdownAlertPalette pal = MarkdownAlertPalette.light();
      expect(identical(MarkdownAlertPalette.lerp(pal, pal, 0.5), pal), isTrue);
      expect(
        identical(MarkdownAlertColors.lerp(pal.note, pal.note, 0.5), pal.note),
        isTrue,
      );

      // MarkdownThemeData lerp guards with nullable tokens & inherit flag.
      const MarkdownThemeData themeA = MarkdownThemeData.light(
        inheritInlineCodeForeground: true,
      );
      final MarkdownThemeData themeB = themeA.copyWith(
        headingFontWeight: FontWeight.w500,
        highlightStyle: const TextStyle(color: Color(0xFF112233)),
        findMatchColor: const Color(0x6600FF00),
        currentFindMatchColor: const Color(0xB30000FF),
        taskCheckColor: const Color(0xFF123456),
        inlineCodeForeground: const Color(0xFF112233),
        inlineCodeBackground: const Color(0xFFEEEEEE),
        inheritInlineCodeForeground: false,
        blockquoteForeground: const Color(0xFF445566),
        footnoteForeground: const Color(0xFF778899),
        blockMetrics: bmB,
        listMetrics: lmB,
        tableMetrics: tmB,
        chromeMetrics: cmB,
      );
      expect(themeA, isNot(themeB));
      expect(themeA.hashCode, isNot(themeB.hashCode));
      expect(
        identical(MarkdownThemeData.lerp(themeA, themeA, 0.5), themeA),
        isTrue,
      );
      final MarkdownThemeData atZero = MarkdownThemeData.lerp(
        themeA,
        themeB,
        0.0,
      );
      expect(atZero, equals(themeA));
      expect(atZero.inlineCodeForeground, isNull);
      expect(atZero.blockquoteForeground, isNull);
      expect(atZero.inheritInlineCodeForeground, isTrue);
      expect(MarkdownThemeData.lerp(themeA, themeB, 1.0), equals(themeB));

      final MarkdownThemeData atHalf = MarkdownThemeData.lerp(
        themeA,
        themeB,
        0.5,
      );
      expect(atHalf.headingFontWeight, FontWeight.w600);
      expect(atHalf.blockMetrics, equals(bmMid));
      expect(atHalf.listMetrics, equals(lmMid));
      expect(atHalf.tableMetrics, equals(tmMid));
      expect(atHalf.chromeMetrics, equals(cmMid));
      expect(atHalf.inlineCodeForeground, isNotNull);
      expect(atHalf.blockquoteForeground, isNotNull);
    });

    testWidgets(
      'fromColorScheme keeps 0.2.1 default task checkmark color on dark M3 themes',
      (WidgetTester tester) async {
        // Mutation that must fail this test: setting taskCheckColor:
        // scheme.onPrimary in MarkdownThemeData.fromColorScheme.
        await tester.pumpWidget(
          MaterialApp(
            theme: ThemeData.dark(useMaterial3: true),
            home: const Scaffold(
              body: MarkdownView('- [x] Done', selectable: false),
            ),
          ),
        );
        await tester.pump();
        final Text checkGlyph = tester.widget<Text>(find.text('✓'));
        expect(checkGlyph.style?.color, const Color(0xFF0F172A));
      },
    );

    testWidgets(
      'heading-weight applies headingFontWeight across MarkdownView and MarkdownView.streaming',
      (WidgetTester tester) async {
        // Mutation that must fail this test: hardcoding FontWeight.w700 in
        // MarkdownThemeData.headingTextStyle.
        final String fixture = _readGithubFixture('heading-weight.md');

        // Default light theme: H1-H6 use w700, H6 uses muted.
        const MarkdownThemeData defaultTheme = MarkdownThemeData.light();
        await tester.pumpWidget(
          MaterialApp(
            home: Scaffold(
              body: MarkdownView(
                fixture,
                theme: defaultTheme,
                selectable: false,
              ),
            ),
          ),
        );
        await tester.pump();
        for (int level = 1; level <= 6; level++) {
          final TextSpan span = _findSpanContaining(
            tester,
            'Heading Level $level',
          );
          expect(span.style?.fontWeight, FontWeight.w700);
          if (level == 6) {
            expect(span.style?.color, defaultTheme.muted);
          }
        }

        // Custom w600 in MarkdownView.
        const MarkdownThemeData semiboldTheme = MarkdownThemeData.light(
          headingFontWeight: FontWeight.w600,
        );
        await tester.pumpWidget(
          MaterialApp(
            home: Scaffold(
              body: MarkdownView(
                fixture,
                theme: semiboldTheme,
                selectable: false,
              ),
            ),
          ),
        );
        await tester.pump();
        for (int level = 1; level <= 6; level++) {
          final TextSpan span = _findSpanContaining(
            tester,
            'Heading Level $level',
          );
          expect(span.style?.fontWeight, FontWeight.w600);
        }

        // Custom w600 in MarkdownView.streaming (RenderMarkdownStreamingCanvas).
        final StreamingMarkdownController stream =
            StreamingMarkdownController();
        stream.append('$fixture\n');
        await tester.pumpWidget(
          MaterialApp(
            home: Scaffold(
              body: MarkdownView.streaming(
                controller: stream,
                theme: semiboldTheme,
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
        expect(canvas.debugTextRuns, hasLength(6));
        for (int level = 1; level <= 6; level++) {
          final List<TextSpan> leaves = _collectLeafTextSpans(
            canvas.debugTextRuns[level - 1].span,
          );
          expect(leaves.single.style?.fontWeight, FontWeight.w600);
        }
      },
    );

    testWidgets(
      'look-task-checkbox-sizing scales widget and streaming-canvas checkboxes and applies taskCheckColor',
      (WidgetTester tester) async {
        // Mutation that must fail this test: hardcoding 16.0, 1.5, or
        // 0xFFFFFFFF/0xFF0F172A in _buildListItem or _ResolvedCanvasStyles.
        final String fixture = _readGithubFixture(
          'look-task-checkbox-sizing.md',
        );
        const MarkdownThemeData scaledTheme = MarkdownThemeData.light(
          fontSize: 24.0,
          taskCheckColor: Color(0xFF123456),
          listMetrics: MarkdownListMetrics(
            checkboxSize: 20.0,
            checkboxBorderRadius: 5.0,
            checkboxBorderWidth: 2.0,
            scaleWithFontSize: true,
          ),
        );

        await tester.pumpWidget(
          MaterialApp(
            home: Scaffold(
              body: MarkdownView(
                fixture,
                theme: scaledTheme,
                selectable: false,
              ),
            ),
          ),
        );
        await tester.pump();

        final Finder checkedBoxFinder = find.ancestor(
          of: find.text('✓'),
          matching: find.byType(Container),
        );
        final Size checkedSize = tester.getSize(checkedBoxFinder.first);
        expect(checkedSize, const Size(30.0, 30.0));
        final Container checkedContainer = tester.widget<Container>(
          checkedBoxFinder.first,
        );
        final BoxDecoration decoration =
            checkedContainer.decoration! as BoxDecoration;
        expect(decoration.borderRadius, BorderRadius.circular(7.5));
        expect((decoration.border! as Border).top.width, 3.0);
        final Text checkGlyph = tester.widget<Text>(find.text('✓'));
        expect(checkGlyph.style?.color, const Color(0xFF123456));
        expect(checkGlyph.style?.fontSize, closeTo(16.5, 1e-6));

        // Default scaleWithFontSize: false keeps 16x16 at fontSize 15.
        await tester.pumpWidget(
          MaterialApp(
            home: Scaffold(
              body: MarkdownView(
                fixture,
                theme: const MarkdownThemeData.light(fontSize: 15.0),
                selectable: false,
              ),
            ),
          ),
        );
        await tester.pump();
        final Size defaultSize = tester.getSize(
          find
              .ancestor(of: find.text('✓'), matching: find.byType(Container))
              .first,
        );
        expect(defaultSize, const Size(16.0, 16.0));

        // Streaming canvas checkbox geometry & stroke color.
        final StreamingMarkdownController stream =
            StreamingMarkdownController();
        stream.append('# Tasks\n\n$fixture\n');
        await tester.pumpWidget(
          MaterialApp(
            home: Scaffold(
              body: MarkdownView.streaming(
                controller: stream,
                theme: scaledTheme,
                selectable: false,
              ),
            ),
          ),
        );
        await tester.pump();
        expect(find.byType(MarkdownStreamingCanvasLeaf), findsOneWidget);
        expect(find.byType(SliverMarkdownDocument), findsNothing);
        final RenderMarkdownStreamingCanvas canvasBox = tester
            .renderObject<RenderMarkdownStreamingCanvas>(
              find.byType(MarkdownStreamingCanvasLeaf),
            );
        final _RecordingCanvas rec = _recordRenderBoxPaint(canvasBox);
        final Iterable<_RecordedDrawRRect> strokeBoxes = rec.rrects.where(
          (_RecordedDrawRRect r) => r.style == PaintingStyle.stroke,
        );
        expect(strokeBoxes, hasLength(2));
        for (final _RecordedDrawRRect box in strokeBoxes) {
          expect(box.rrect.width, closeTo(30.0, 1e-6));
          expect(box.rrect.height, closeTo(30.0, 1e-6));
          expect(box.rrect.tlRadiusX, closeTo(7.5, 1e-6));
          expect(box.strokeWidth, closeTo(3.0, 1e-6));
        }
        expect(rec.paths, hasLength(1));
        expect(
          rec.paths.single.color.toARGB32(),
          const Color(0xFF123456).toARGB32(),
        );
      },
    );

    testWidgets(
      'look-list-marker-alignment widens ordered markers and re-aligns streaming transitions',
      (WidgetTester tester) async {
        // Mutation that must fail this test: keeping fixed width: 26.0,
        // keying _orderedMarkerPainters only by String label, or skipping
        // prefix invalidation when orderedMarkerWidth grows in _layoutList.
        final String fixture = _readGithubFixture(
          'look-list-marker-alignment.md',
        );
        await _ensureRobotoFontLoaded(tester);

        for (final double fontSize in const <double>[16.0, 28.0]) {
          await tester.pumpWidget(
            MaterialApp(
              home: Scaffold(
                body: MarkdownView(
                  fixture,
                  theme: MarkdownThemeData.light(
                    fontSize: fontSize,
                    fontFamily: 'Roboto',
                  ),
                  selectable: false,
                ),
              ),
            ),
          );
          await tester.pump();

          final Finder m99 = find.byWidgetPredicate(
            (Widget w) => w is FastMarkdownText && w.plainText == '99.',
          );
          final Finder m100 = find.byWidgetPredicate(
            (Widget w) => w is FastMarkdownText && w.plainText == '100.',
          );
          expect(m99, findsOneWidget);
          expect(m100, findsOneWidget);
          expect(
            tester.widget<FastMarkdownText>(m99).resolvedTextAlign,
            TextAlign.end,
          );
          expect(
            tester.widget<FastMarkdownText>(m100).resolvedTextAlign,
            TextAlign.end,
          );

          final double expectedWidth = 4 * fontSize * 0.65;
          final double w99 = tester.getSize(m99).width;
          final double w100 = tester.getSize(m100).width;
          expect(w99, equals(w100));
          expect(w99, closeTo(expectedWidth, 1e-6));
          // Single-line height should be strictly less than 2 lines.
          expect(tester.getSize(m100).height, lessThan(fontSize * 1.55 * 1.8));

          final double body99Dx = tester
              .getTopLeft(find.text('Ninety-nine'))
              .dx;
          final double body100Dx = tester
              .getTopLeft(find.text('One hundred'))
              .dx;
          expect(body99Dx, closeTo(body100Dx, 1e-6));
        }

        // Streaming 1..9 -> 10 widens prefix items cleanly.
        final StreamingMarkdownController stream =
            StreamingMarkdownController();
        addTearDown(stream.dispose);
        stream.append('1. alpha\n2. beta\n');
        await tester.pumpWidget(
          MaterialApp(
            home: Scaffold(
              body: MarkdownView.streaming(
                controller: stream,
                theme: const MarkdownThemeData.light(fontSize: 16.0),
                selectable: false,
              ),
            ),
          ),
        );
        await tester.pump();
        final RenderMarkdownStreamingCanvas canvasBox = tester
            .renderObject<RenderMarkdownStreamingCanvas>(
              find.byType(MarkdownStreamingCanvasLeaf),
            );
        final double dxBefore10 = canvasBox.debugTextRuns.first.offset.dx;
        expect(dxBefore10, closeTo(26.0 + 8.0, 1e-6));

        for (int n = 3; n <= 10; n++) {
          stream.append('$n. item$n\n');
        }
        await tester.pump();
        final double dxAfter10 = canvasBox.debugTextRuns.first.offset.dx;
        final double dxItem10 = canvasBox.debugTextRuns.last.offset.dx;
        expect(dxAfter10, closeTo(dxItem10, 1e-6));
        expect(dxAfter10, greaterThan(dxBefore10));

        // Two ordered lists with different digit counts in the same canvas do
        // not collide in _orderedMarkerPainters.
        final StreamingMarkdownController twoLists =
            StreamingMarkdownController();
        addTearDown(twoLists.dispose);
        twoLists.append(
          '1. One\n2. Two\n\nBetween\n\n99. Ninety-nine\n100. One hundred\n',
        );
        await tester.pumpWidget(
          MaterialApp(
            home: Scaffold(
              body: MarkdownView.streaming(
                controller: twoLists,
                theme: const MarkdownThemeData.light(fontSize: 16.0),
                selectable: false,
              ),
            ),
          ),
        );
        await tester.pump();
        final RenderMarkdownStreamingCanvas twoCanvas = tester
            .renderObject<RenderMarkdownStreamingCanvas>(
              find.byType(MarkdownStreamingCanvasLeaf),
            );
        final double firstListDx = twoCanvas.debugTextRuns[0].offset.dx;
        final double secondListDx = twoCanvas.debugTextRuns[3].offset.dx;
        expect(firstListDx, closeTo(26.0 + 8.0, 1e-6));
        expect(secondListDx, closeTo(41.6 + 8.0, 1e-6));
        expect(secondListDx, greaterThan(firstListDx + 10.0));
      },
    );

    testWidgets(
      'look-inline-code-run-colour handles explicit tokens and enclosing run inheritance across widgets and streaming canvas',
      (WidgetTester tester) async {
        // Mutation that must fail this test: reading effectiveCodeForeground
        // directly on CodeSpanNode, clobbering codeForeground in
        // _buildBlockQuote or _buildFootnoteDefinition, or hardcoding
        // paragraphStyleOverride: bodyStyle in _layoutList.
        final String fixture = _readGithubFixture(
          'look-inline-code-run-colour.md',
        );
        const String canvasDoc =
            '# H\n\n> Fast quote `fast_code`\n\n> - Quoted `list_code`\n> - Item 2\n\n```dart\nfenced()\n```\n';

        // Mode (a): explicit inlineCodeForeground & inlineCodeBackground.
        final MarkdownThemeData explicitTheme = const MarkdownThemeData.light()
            .copyWith(
              codeForeground: const Color(0xFF000000),
              inlineCodeForeground: const Color(0xFFAA1122),
              inlineCodeBackground: const Color(0xFFEEEEEE),
            );

        await tester.pumpWidget(
          MaterialApp(
            home: Scaffold(
              body: MarkdownView(
                '$fixture\n\n> Fast quote `fast_code`\n\n```dart\nfenced()\n```\n',
                theme: explicitTheme,
                selectable: false,
              ),
            ),
          ),
        );
        await tester.pump();

        int explicitInlineCount = 0;
        for (final FastMarkdownText w in tester.widgetList<FastMarkdownText>(
          find.byType(FastMarkdownText),
        )) {
          for (final TextSpan leaf in _collectLeafTextSpans(w.textSpan)) {
            if (leaf.text == 'inline_code' || leaf.text == 'fast_code') {
              explicitInlineCount++;
              expect(leaf.style?.color, const Color(0xFFAA1122));
              expect(leaf.style?.backgroundColor, const Color(0xFFEEEEEE));
            } else if ((leaf.text ?? '').contains('fenced()')) {
              expect(leaf.style?.color, const Color(0xFF000000));
            }
          }
        }
        for (final RichText w in tester.widgetList<RichText>(
          _findRichTexts(),
        )) {
          for (final TextSpan leaf in _collectLeafTextSpans(w.text)) {
            if (leaf.text == 'inline_code' || leaf.text == 'fast_code') {
              explicitInlineCount++;
              expect(leaf.style?.color, const Color(0xFFAA1122));
              expect(leaf.style?.backgroundColor, const Color(0xFFEEEEEE));
            }
          }
        }
        expect(explicitInlineCount, 4);

        // Mode (b): inheritInlineCodeForeground: true.
        final MarkdownThemeData inheritTheme = const MarkdownThemeData.light()
            .copyWith(
              codeForeground: const Color(0xFF000000),
              blockquoteForeground: const Color(0xFF123456),
              footnoteForeground: const Color(0xFF654321),
              inheritInlineCodeForeground: true,
            );
        await tester.pumpWidget(
          MaterialApp(
            home: Scaffold(
              body: MarkdownView(
                '$fixture\n\n> Fast quote `fast_code`\n\n```dart\nfenced()\n```\n',
                theme: inheritTheme,
                selectable: false,
              ),
            ),
          ),
        );
        await tester.pump();

        final TextSpan fastQuoteCode = _findSpanContaining(tester, 'fast_code');
        expect(fastQuoteCode.style?.color, const Color(0xFF123456));
        final TextSpan fencedCode = _findSpanContaining(tester, 'fenced()');
        expect(fencedCode.style?.color, const Color(0xFF000000));

        // Check H6 muted inline code, container quote inline code, and footnote
        // inline code via their distinct ancestor/run context.
        final List<Color?> inlineCodeColors = <Color?>[];
        for (final FastMarkdownText w in tester.widgetList<FastMarkdownText>(
          find.byType(FastMarkdownText),
        )) {
          for (final TextSpan leaf in _collectLeafTextSpans(w.textSpan)) {
            if (leaf.text == 'inline_code') {
              inlineCodeColors.add(leaf.style?.color);
            }
          }
        }
        for (final RichText w in tester.widgetList<RichText>(
          _findRichTexts(),
        )) {
          for (final TextSpan leaf in _collectLeafTextSpans(w.text)) {
            if (leaf.text == 'inline_code') {
              inlineCodeColors.add(leaf.style?.color);
            }
          }
        }
        expect(inlineCodeColors, contains(inheritTheme.muted));
        expect(inlineCodeColors, contains(const Color(0xFF123456)));
        expect(inlineCodeColors, contains(const Color(0xFF654321)));

        // Streaming canvas parity: fast quote, quoted list, and fenced code.
        final StreamingMarkdownController stream =
            StreamingMarkdownController();
        stream.append(canvasDoc);
        await tester.pumpWidget(
          MaterialApp(
            home: Scaffold(
              body: MarkdownView.streaming(
                controller: stream,
                theme: inheritTheme,
                selectable: false,
              ),
            ),
          ),
        );
        await tester.pump();
        expect(find.byType(MarkdownStreamingCanvasLeaf), findsOneWidget);
        expect(find.byType(SliverMarkdownDocument), findsNothing);
        final RenderMarkdownStreamingCanvas canvasBox = tester
            .renderObject<RenderMarkdownStreamingCanvas>(
              find.byType(MarkdownStreamingCanvasLeaf),
            );

        Color? canvasFastCodeColor;
        Color? canvasQuotedListCodeColor;
        Color? canvasFencedColor;
        for (final ({
              String plainText,
              InlineSpan? span,
              Offset offset,
              double width,
              int lineCount,
            })
            run
            in canvasBox.debugTextRuns) {
          for (final TextSpan leaf in _collectLeafTextSpans(run.span)) {
            if (leaf.text == 'fast_code') {
              canvasFastCodeColor = leaf.style?.color;
            } else if (leaf.text == 'list_code') {
              canvasQuotedListCodeColor = leaf.style?.color;
            } else if ((leaf.text ?? '').contains('fenced()')) {
              canvasFencedColor = leaf.style?.color;
            }
          }
        }
        expect(canvasFastCodeColor, const Color(0xFF123456));
        expect(canvasQuotedListCodeColor, const Color(0xFF123456));
        expect(canvasFencedColor, const Color(0xFF000000));
      },
    );

    testWidgets(
      'look-footnote-section-muted-gutter applies footnoteForeground, gutter width, TextAlign.end, and nested spacing',
      (WidgetTester tester) async {
        // Mutation that must fail this test: keeping width: 24.0, ignoring
        // footnoteForeground, or hardcoding 0.75 in _buildFootnoteDefinition.
        final String fixture = _readGithubFixture(
          'look-footnote-section-muted-gutter.md',
        );
        const MarkdownThemeData base = MarkdownThemeData.light();
        final MarkdownThemeData theme = base.copyWith(
          footnoteForeground: base.muted,
          blockMetrics: const MarkdownBlockMetrics(
            footnoteGutterWidth: 36.0,
            nestedBlockSpacingFactor: 1.5,
          ),
        );

        await tester.pumpWidget(
          MaterialApp(
            home: Scaffold(
              body: MarkdownView(
                '$fixture\n\n    Second paragraph in note 2.\n',
                theme: theme,
                selectable: false,
              ),
            ),
          ),
        );
        await tester.pump();

        final Finder ordinalFinder = find.text('1.');
        final MarkdownRichText ordinal = tester.widget<MarkdownRichText>(
          ordinalFinder,
        );
        expect(ordinal.textAlign, TextAlign.end);
        final SizedBox gutterBox = tester.widget<SizedBox>(
          find
              .ancestor(of: ordinalFinder, matching: find.byType(SizedBox))
              .first,
        );
        expect(gutterBox.width, 36.0);

        final TextSpan noteSpan = _findSpanContaining(
          tester,
          'First footnote note text.',
        );
        expect(noteSpan.style?.color, base.muted);

        // Multi-block footnote uses nestedBlockSpacingFactor (12.0 * 1.5 = 18.0).
        final Finder firstParaInNote2 = find.byWidgetPredicate(
          (Widget w) =>
              w is FastMarkdownText &&
              w.plainText.contains('Second footnote note text.'),
        );
        final Padding leadingPad = tester.widget<Padding>(
          find
              .ancestor(of: firstParaInNote2, matching: find.byType(Padding))
              .first,
        );
        expect(
          leadingPad.padding,
          EdgeInsets.only(bottom: theme.blockSpacing * 1.5),
        );
      },
    );

    testWidgets(
      'highlightStyle, minColumnWidth, streaming thematic break, and chrome metrics overrides apply',
      (WidgetTester tester) async {
        // Mutation that must fail this test: dropping highlightFill when
        // highlightStyle.inherit == false, ignoring minColumnWidth in
        // _buildTable, hardcoding height: 17.0 in _CanvasThematicBreakLayout,
        // or leaving audited chrome literals hardcoded.
        const MarkdownThemeData base = MarkdownThemeData.light();
        final TextStyle nonInheritingHighlight = base.resolveHighlightStyle(
          base.bodyTextStyle(),
        );
        expect(nonInheritingHighlight.backgroundColor, base.highlightFill);
        final MarkdownThemeData inheritFalseTheme = base.copyWith(
          highlightStyle: const TextStyle(
            inherit: false,
            fontSize: 14.0,
            color: Color(0xFF000000),
          ),
        );
        final TextStyle resolvedInheritFalse = inheritFalseTheme
            .resolveHighlightStyle(inheritFalseTheme.bodyTextStyle());
        expect(resolvedInheritFalse.backgroundColor, base.highlightFill);
        expect(resolvedInheritFalse.color, const Color(0xFF000000));

        final MarkdownThemeData customTheme = base.copyWith(
          tableBorder: const Color(0xFF770099),
          highlightStyle: const TextStyle(
            color: Color(0xFF112233),
            fontWeight: FontWeight.w600,
          ),
          blockMetrics: const MarkdownBlockMetrics(
            thematicBreakVerticalPadding: 20.0,
            thematicBreakThickness: 4.0,
          ),
          tableMetrics: const MarkdownTableMetrics(
            minColumnWidth: 120.0,
            borderWidth: 3.0,
          ),
          chromeMetrics: const MarkdownChromeMetrics(
            cardBorderRadius: 14.0,
            kbdBorderRadius: 9.0,
            detailsChevronWidth: 28.0,
            imagePlaceholderPaddingHorizontal: 22.0,
          ),
        );

        const String doc = '''
==fast mark==

<mark>html mark</mark>

| a | b |
| - | - |
| 1 | 2 |

<kbd>Cmd</kbd>

<details><summary>More</summary>

Body

</details>

![Blocked](https://example.com/blocked.png)
''';

        await tester.pumpWidget(
          MaterialApp(
            home: Scaffold(
              body: MarkdownView(
                doc,
                theme: customTheme,
                selectable: false,
                delegates: const MarkdownBuilderDelegates(
                  imagePolicy: MarkdownImagePolicy.block,
                ),
              ),
            ),
          ),
        );
        await tester.pump();

        final TextSpan fastMark = _findSpanContaining(tester, 'fast mark');
        expect(fastMark.style?.color, const Color(0xFF112233));
        expect(fastMark.style?.fontWeight, FontWeight.w600);
        expect(fastMark.style?.backgroundColor, base.highlightFill);

        final TextSpan htmlMark = _findSpanContaining(tester, 'html mark');
        expect(htmlMark.style?.color, const Color(0xFF112233));
        expect(htmlMark.style?.fontWeight, FontWeight.w600);

        // Table minColumnWidth: 120.0 applies to 2-column widget table (>= 240).
        final Size widgetTableSize = tester.getSize(find.byType(Table));
        expect(widgetTableSize.width, greaterThanOrEqualTo(240.0));

        // Chrome overrides: details chevron width = 28.0.
        final SizedBox chevronBox = tester.widget<SizedBox>(
          find
              .ancestor(of: find.text('▸'), matching: find.byType(SizedBox))
              .first,
        );
        expect(chevronBox.width, 28.0);

        // Chrome overrides: kbd border radius = 9.0.
        final Container kbdContainer = tester.widget<Container>(
          find
              .ancestor(of: find.text('Cmd'), matching: find.byType(Container))
              .first,
        );
        expect(
          (kbdContainer.decoration! as BoxDecoration).borderRadius,
          BorderRadius.circular(9.0),
        );

        // Chrome overrides: image placeholder horizontal padding = 22.0.
        final Container placeholderContainer = tester.widget<Container>(
          find
              .ancestor(
                of: find.text('Blocked'),
                matching: find.byType(Container),
              )
              .first,
        );
        expect(
          placeholderContainer.padding,
          const EdgeInsets.symmetric(horizontal: 22.0, vertical: 10.0),
        );

        // Streaming canvas: custom thematic break height (20*2 + 4 = 44),
        // custom table minColumnWidth (120 * 2 = 240), and tableBorderStrokePaint.
        final StreamingMarkdownController stream =
            StreamingMarkdownController();
        stream.append(
          '==stream mark==\n\n---\n\n| a | b |\n| - | - |\n| 1 | 2 |\n',
        );
        await tester.pumpWidget(
          MaterialApp(
            home: Scaffold(
              body: MarkdownView.streaming(
                controller: stream,
                theme: customTheme,
                selectable: false,
              ),
            ),
          ),
        );
        await tester.pump();
        expect(find.byType(MarkdownStreamingCanvasLeaf), findsOneWidget);
        final RenderMarkdownStreamingCanvas canvasBox = tester
            .renderObject<RenderMarkdownStreamingCanvas>(
              find.byType(MarkdownStreamingCanvasLeaf),
            );
        final _RecordingCanvas rec = _recordRenderBoxPaint(canvasBox);

        // Streaming canvas highlightStyle check.
        final List<TextSpan> streamMarkSpans = _collectLeafTextSpans(
          canvasBox.debugTextRuns.first.span,
        );
        expect(streamMarkSpans.single.style?.color, const Color(0xFF112233));
        expect(streamMarkSpans.single.style?.fontWeight, FontWeight.w600);
        expect(
          streamMarkSpans.single.style?.backgroundColor,
          base.highlightFill,
        );

        // Custom thematic break rect has height == 4.0.
        final Iterable<_RecordedDrawRect> ruleRects = rec.rects.where(
          (_RecordedDrawRect r) =>
              r.style == PaintingStyle.fill &&
              (r.rect.height - 4.0).abs() < 1e-6,
        );
        expect(ruleRects, isNotEmpty);

        // Custom table border stroke uses tableBorder (0xFF770099) at 3.0px
        // and outer width >= 240.0 (2 * 120.0 - 3.0 = 237.0 stroke box).
        final Iterable<_RecordedDrawRect> tableBorderRects = rec.rects.where(
          (_RecordedDrawRect r) =>
              r.style == PaintingStyle.stroke &&
              r.color.toARGB32() == const Color(0xFF770099).toARGB32(),
        );
        expect(tableBorderRects, hasLength(1));
        expect(tableBorderRects.single.strokeWidth, 3.0);
        expect(tableBorderRects.single.rect.width, greaterThanOrEqualTo(237.0));
      },
    );

    test('toCss emits tokens, prefers-color-scheme dark block, logical properties, inheritance, and escapes XSS', () {
      // Mutation that must fail this test: omitting
      // @media (prefers-color-scheme: dark), hardcoding font-weight: 700,
      // failing to escape </style><script> in fontFamily, omitting color on
      // code, or emitting foreground instead of inherit for highlight/code.
      const MarkdownThemeData light = MarkdownThemeData.light(
        headingFontWeight: FontWeight.w600,
        inheritInlineCodeForeground: true,
      );
      final MarkdownThemeData dark = const MarkdownThemeData.dark(
        inlineCodeForeground: Color(0xFFFF0000),
      );

      final String singleCss = light.toCss();
      expect(singleCss, contains('color-scheme: light;'));
      expect(singleCss, isNot(contains('@media (prefers-color-scheme: dark)')));
      expect(singleCss, contains('font-weight: 600;'));
      expect(singleCss, contains('--md-inline-code-fg: inherit;'));
      expect(singleCss, contains('--md-highlight-fg: inherit;'));
      expect(singleCss, contains('color: var(--md-inline-code-fg);'));
      expect(singleCss, contains('color: var(--md-code-fg);'));
      expect(singleCss, contains('border-inline-start:'));
      expect(singleCss, contains('padding-inline-start:'));
      expect(singleCss, contains('margin-inline-start:'));
      expect(singleCss, contains('border-start-end-radius:'));
      for (final String kind in const <String>[
        'note',
        'tip',
        'important',
        'warning',
        'caution',
      ]) {
        expect(singleCss, contains('.markdown-alert-$kind'));
        expect(singleCss, contains('--md-alert-$kind-border:'));
      }

      final String dualCss = light.toCss(dark: dark);
      expect(dualCss, contains('color-scheme: light dark;'));
      expect(dualCss, contains('@media (prefers-color-scheme: dark)'));
      expect(dualCss, contains('--md-inline-code-fg: inherit;'));
      expect(dualCss, contains('--md-inline-code-fg: #ff0000;'));

      // XSS & CSS-injection escaping in fontFamily and codeFontFamily.
      const MarkdownThemeData hostile = MarkdownThemeData.light(
        fontFamily: '</style><script>alert(1)</script>"; } body { background: url(javascript:1)',
        codeFontFamily: 'Mono</style>\\"\n\rFont',
      );
      final String safeCss = hostile.toCss();
      expect(safeCss, isNot(contains('</style>')));
      expect(safeCss, isNot(contains('<script>')));
      expect(safeCss, contains(r'\3c /style\3e \3c script\3e '));
      expect(safeCss, contains(r'\"'));
    });
  });
}
