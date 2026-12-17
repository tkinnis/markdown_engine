import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:markdown_engine_flutter/markdown_engine_flutter.dart';
// ignore: implementation_imports
import 'package:markdown_engine_flutter/src/fast_text.dart'
    show
        FastMarkdownText,
        FastTextChrome,
        MarkdownParagraphLeaf,
        RenderMarkdownParagraph,
        headingChromeOf;
// ignore: implementation_imports
import 'package:markdown_engine_flutter/src/flow_padding.dart';
// ignore: implementation_imports
import 'package:markdown_engine_flutter/src/inline_renderer.dart'
    show MarkdownInlineText;
// ignore: implementation_imports
import 'package:markdown_engine_flutter/src/streaming_canvas.dart'
    show MarkdownStreamingCanvasLeaf, RenderMarkdownStreamingCanvas;

/// Heading chrome written out by hand for the metrics in [_headingTheme]:
/// levels 1 and 2 take the major top padding and draw a rule, level 3 takes
/// the minor top padding and draws none.
const Map<int, ({double top, bool rule})> _expectedHeadingChrome =
    <int, ({double top, bool rule})>{
      1: (top: 30.0, rule: true),
      2: (top: 30.0, rule: true),
      3: (top: 11.0, rule: false),
    };
const double _ruleSpacing = 9.0;
const double _ruleThickness = 3.0;

final MarkdownThemeData _headingTheme = MarkdownThemeData.fallback.copyWith(
  blockMetrics: MarkdownThemeData.fallback.blockMetrics.copyWith(
    majorHeadingTopPadding: 30.0,
    minorHeadingTopPadding: 11.0,
    headingDividerSpacing: _ruleSpacing,
    headingDividerThickness: _ruleThickness,
  ),
);

double _expectedHeadingHeight(int level, double textHeight) {
  final ({double top, bool rule}) row = _expectedHeadingChrome[level]!;
  return row.top +
      textHeight +
      (row.rule ? _ruleSpacing + _ruleThickness : 0.0);
}

Widget _host(Widget child) {
  return MaterialApp(
    home: Scaffold(
      body: Align(
        alignment: Alignment.topLeft,
        child: SizedBox(width: 500.0, height: 400.0, child: child),
      ),
    ),
  );
}

double _textHeight(InlineSpan span, double width, TextScaler scaler) {
  final TextPainter painter = TextPainter(
    text: span,
    textDirection: TextDirection.ltr,
    textScaler: scaler,
  )..layout(maxWidth: width);
  final double height = painter.height;
  painter.dispose();
  return height;
}

void main() {
  group('heading chrome', () {
    for (final int level in _expectedHeadingChrome.keys) {
      final String hashes = '#' * level;
      final ({double top, bool rule}) row = _expectedHeadingChrome[level]!;

      test('headingChromeOf matches the written table at level $level', () {
        final FastTextChrome chrome = headingChromeOf(
          level,
          _headingTheme.blockMetrics,
          _headingTheme,
        );
        expect(chrome.topPadding, row.top);
        expect(chrome.dividerColor, row.rule ? _headingTheme.border : isNull);
        expect(chrome.dividerSpacing, row.rule ? _ruleSpacing : 0.0);
        expect(chrome.dividerThickness, _ruleThickness);
      });

      testWidgets('the fast heading path draws level $level chrome', (
        WidgetTester tester,
      ) async {
        await tester.pumpWidget(
          _host(MarkdownView('$hashes Title', theme: _headingTheme)),
        );
        final Finder leaf = find.byType(MarkdownParagraphLeaf);
        expect(leaf, findsOneWidget);
        final RenderMarkdownParagraph box = tester
            .renderObject<RenderMarkdownParagraph>(leaf);
        final FastMarkdownText text = tester.widget<FastMarkdownText>(
          find.byType(FastMarkdownText),
        );
        final double textHeight = _textHeight(
          text.textSpan!,
          box.size.width,
          text.resolvedTextScaler,
        );
        expect(
          box.size.height,
          moreOrLessEquals(_expectedHeadingHeight(level, textHeight)),
        );
      });

      testWidgets('the rich heading path draws level $level chrome', (
        WidgetTester tester,
      ) async {
        await tester.pumpWidget(
          _host(MarkdownView('$hashes Title [l](u)', theme: _headingTheme)),
        );
        // The rich branch wraps a MarkdownInlineText, whose own leaf draws
        // no chrome; the fast branch would hand the heading chrome to it.
        final Finder inline = find.byType(MarkdownInlineText);
        expect(inline, findsOneWidget);
        expect(
          tester
              .widget<MarkdownParagraphLeaf>(
                find.descendant(
                  of: inline,
                  matching: find.byType(MarkdownParagraphLeaf),
                ),
              )
              .chrome,
          FastTextChrome.none,
        );
        final double textHeight = tester.getSize(inline).height;
        final Finder heading = find
            .ancestor(of: inline, matching: find.byType(MarkdownFlowPadding))
            .first;
        expect(
          tester.getSize(heading).height,
          moreOrLessEquals(_expectedHeadingHeight(level, textHeight)),
        );
        expect(
          tester.getTopLeft(inline).dy - tester.getTopLeft(heading).dy,
          moreOrLessEquals(row.top),
        );
      });

      testWidgets('the streaming canvas draws level $level heading chrome', (
        WidgetTester tester,
      ) async {
        // The canvas takes documents of two or more blocks, so the heading
        // is drawn twice: the first copy's text sits at its top padding, and
        // the canvas ends at the second copy's bottom.
        final StreamingMarkdownController controller =
            StreamingMarkdownController();
        addTearDown(controller.dispose);
        controller
          ..append('$hashes Title\n\n$hashes Title')
          ..finish();
        await tester.pumpWidget(
          _host(
            MarkdownView.streaming(
              controller: controller,
              theme: _headingTheme,
            ),
          ),
        );
        await tester.pump();
        final RenderMarkdownStreamingCanvas canvas = tester
            .renderObject<RenderMarkdownStreamingCanvas>(
              find.byType(MarkdownStreamingCanvasLeaf),
            );
        final List<({Offset offset, InlineSpan? span, String plainText})> runs =
            <({Offset offset, InlineSpan? span, String plainText})>[
              for (final run in canvas.debugTextRuns)
                (offset: run.offset, span: run.span, plainText: run.plainText),
            ];
        expect(runs.map((r) => r.plainText), <String>['Title', 'Title']);
        final double textHeight = _textHeight(
          runs.last.span!,
          canvas.size.width,
          TextScaler.noScaling,
        );
        final double top = runs.first.offset.dy;
        final double belowTop = canvas.size.height - runs.last.offset.dy;
        expect(top, moreOrLessEquals(row.top));
        expect(
          top + belowTop,
          moreOrLessEquals(_expectedHeadingHeight(level, textHeight)),
        );
        // The painted rule fills the room the layout reserved for it: it
        // starts one rule spacing below the first copy's text and is one
        // rule thickness tall.
        final double ruleTop = top + textHeight + _ruleSpacing;
        bool isRule(Symbol method, List<dynamic> arguments) {
          if (method != #drawRect) {
            return false;
          }
          final Rect rect = arguments[0] as Rect;
          return (rect.top - ruleTop).abs() < 0.01 &&
              rect.left == 0.0 &&
              rect.width > 0.0;
        }

        if (row.rule) {
          expect(
            canvas,
            paints..something((Symbol method, List<dynamic> arguments) {
              if (!isRule(method, arguments)) {
                return false;
              }
              final Rect rect = arguments[0] as Rect;
              expect(rect.height, moreOrLessEquals(_ruleThickness));
              return true;
            }),
          );
        } else {
          expect(canvas, isNot(paints..something(isRule)));
        }
      });
    }
  });

  group('leaf chrome invalidation', () {
    const TextSpan span = TextSpan(text: 'Chrome');
    const FastTextChrome base = FastTextChrome(
      backgroundColor: Color(0xFFFF0000),
      contentPadding: EdgeInsets.all(4.0),
    );

    Widget leaf(FastTextChrome chrome) {
      return _host(
        Align(
          alignment: Alignment.topLeft,
          child: FastMarkdownText(
            span: span,
            plainText: 'Chrome',
            effectiveStyle: const TextStyle(fontSize: 14.0),
            resolvedTextAlign: TextAlign.start,
            resolvedTextDirection: TextDirection.ltr,
            resolvedTextScaler: TextScaler.noScaling,
            chrome: chrome,
          ),
        ),
      );
    }

    void update(RenderMarkdownParagraph box, FastTextChrome chrome) {
      box.updateContent(
        text: span,
        plainText: 'Chrome',
        textAlign: TextAlign.start,
        textDirection: TextDirection.ltr,
        textScaler: TextScaler.noScaling,
        locale: null,
        chrome: chrome,
      );
    }

    testWidgets('a paint-only chrome change repaints without relayout', (
      WidgetTester tester,
    ) async {
      await tester.pumpWidget(leaf(base));
      final RenderMarkdownParagraph box = tester
          .renderObject<RenderMarkdownParagraph>(
            find.byType(MarkdownParagraphLeaf),
          );
      expect(box.debugNeedsLayout, isFalse);
      expect(box.debugNeedsPaint, isFalse);

      update(
        box,
        const FastTextChrome(
          backgroundColor: Color(0xFF0000FF),
          contentPadding: EdgeInsets.all(4.0),
        ),
      );
      expect(box.debugNeedsLayout, isFalse);
      expect(box.debugNeedsPaint, isTrue);
      await tester.pump();
      expect(box.debugNeedsPaint, isFalse);

      update(
        box,
        const FastTextChrome(
          topPadding: 5.0,
          backgroundColor: Color(0xFF0000FF),
          contentPadding: EdgeInsets.all(4.0),
        ),
      );
      expect(box.debugNeedsLayout, isTrue);
    });

    // A leaf whose chrome sets every field, rule included, so a change to
    // any one field alone can be told apart.
    const FastTextChrome ruled = FastTextChrome(
      topPadding: 2.0,
      dividerSpacing: 3.0,
      dividerThickness: 2.0,
      dividerColor: Color(0xFF00FF00),
      contentPadding: EdgeInsets.all(4.0),
      backgroundColor: Color(0xFFFF0000),
      startBorderColor: Color(0xFF0000FF),
      startBorderWidth: 2.0,
      minWidth: 40.0,
      maxWidth: 400.0,
    );
    // The same chrome without a rule.
    const FastTextChrome unruled = FastTextChrome(
      topPadding: 2.0,
      dividerSpacing: 3.0,
      dividerThickness: 2.0,
      contentPadding: EdgeInsets.all(4.0),
      backgroundColor: Color(0xFFFF0000),
      startBorderColor: Color(0xFF0000FF),
      startBorderWidth: 2.0,
      minWidth: 40.0,
      maxWidth: 400.0,
    );

    /// What a change of one chrome field marks, written out by hand: the
    /// fields that move the text or the box relayout, the fields that only
    /// change colours or the start border repaint, and a rule thickness with
    /// no rule drawn marks nothing.
    final List<
      ({
        String name,
        FastTextChrome from,
        FastTextChrome to,
        bool layout,
        bool paint,
      })
    >
    invalidation =
        <
          ({
            String name,
            FastTextChrome from,
            FastTextChrome to,
            bool layout,
            bool paint,
          })
        >[
          (
            name: 'the top padding',
            from: ruled,
            to: ruled.withField(topPadding: 6.0),
            layout: true,
            paint: false,
          ),
          (
            name: 'the divider spacing',
            from: ruled,
            to: ruled.withField(dividerSpacing: 6.0),
            layout: true,
            paint: false,
          ),
          (
            name: 'the divider thickness while a rule is drawn',
            from: ruled,
            to: ruled.withField(dividerThickness: 5.0),
            layout: true,
            paint: false,
          ),
          (
            name: 'the divider thickness with no rule drawn',
            from: unruled,
            to: unruled.withField(dividerThickness: 5.0),
            layout: false,
            paint: false,
          ),
          (
            name: 'the rule colour from none, so a rule appears',
            from: unruled,
            to: ruled,
            layout: true,
            paint: false,
          ),
          (
            name: 'the rule colour to none, so the rule goes',
            from: ruled,
            to: unruled,
            layout: true,
            paint: false,
          ),
          (
            name: 'the rule colour, keeping the rule',
            from: ruled,
            to: ruled.withField(dividerColor: const Color(0xFF00FFFF)),
            layout: false,
            paint: true,
          ),
          (
            name: 'the content padding',
            from: ruled,
            to: ruled.withField(contentPadding: const EdgeInsets.all(10.0)),
            layout: true,
            paint: false,
          ),
          (
            name: 'the background colour',
            from: ruled,
            to: ruled.withField(backgroundColor: const Color(0xFF0000FF)),
            layout: false,
            paint: true,
          ),
          (
            name: 'the start border colour',
            from: ruled,
            to: ruled.withField(startBorderColor: const Color(0xFFFF00FF)),
            layout: false,
            paint: true,
          ),
          (
            name: 'the start border width',
            from: ruled,
            to: ruled.withField(startBorderWidth: 6.0),
            layout: false,
            paint: true,
          ),
          (
            name: 'expand width',
            from: ruled,
            to: ruled.withField(expandWidth: true),
            layout: true,
            paint: false,
          ),
          (
            name: 'the min width',
            from: ruled,
            to: ruled.withField(minWidth: 60.0),
            layout: true,
            paint: false,
          ),
          (
            name: 'the max width',
            from: ruled,
            to: ruled.withField(maxWidth: 300.0),
            layout: true,
            paint: false,
          ),
        ];
    for (final (
          :String name,
          :FastTextChrome from,
          :FastTextChrome to,
          :bool layout,
          :bool paint,
        )
        in invalidation) {
      testWidgets('changing only $name marks '
          '${layout
              ? 'layout'
              : paint
              ? 'paint only'
              : 'nothing'}', (WidgetTester tester) async {
        await tester.pumpWidget(leaf(from));
        final RenderMarkdownParagraph box = tester
            .renderObject<RenderMarkdownParagraph>(
              find.byType(MarkdownParagraphLeaf),
            );
        expect(box.debugNeedsLayout, isFalse);
        expect(box.debugNeedsPaint, isFalse);
        update(box, to);
        expect(box.debugNeedsLayout, layout);
        if (!layout) {
          expect(box.debugNeedsPaint, paint);
        }
      });
    }

    testWidgets('a content padding change alone grows the leaf by it', (
      WidgetTester tester,
    ) async {
      await tester.pumpWidget(leaf(ruled));
      final RenderMarkdownParagraph box = tester
          .renderObject<RenderMarkdownParagraph>(
            find.byType(MarkdownParagraphLeaf),
          );
      final Size before = box.size;
      update(box, ruled.withField(contentPadding: const EdgeInsets.all(10.0)));
      await tester.pump();
      expect(box.size.height, moreOrLessEquals(before.height + 12.0));
    });

    testWidgets('a widget rebuild with new chrome reaches the render object', (
      WidgetTester tester,
    ) async {
      await tester.pumpWidget(leaf(base));
      final RenderMarkdownParagraph box = tester
          .renderObject<RenderMarkdownParagraph>(
            find.byType(MarkdownParagraphLeaf),
          );
      final double before = box.size.height;
      await tester.pumpWidget(
        leaf(
          const FastTextChrome(
            topPadding: 7.0,
            backgroundColor: Color(0xFFFF0000),
            contentPadding: EdgeInsets.all(4.0),
          ),
        ),
      );
      expect(
        identical(
          tester.renderObject<RenderMarkdownParagraph>(
            find.byType(MarkdownParagraphLeaf),
          ),
          box,
        ),
        isTrue,
      );
      expect(box.size.height, moreOrLessEquals(before + 7.0));
    });
  });

  group('FastTextChrome equality', () {
    const FastTextChrome full = FastTextChrome(
      topPadding: 1.0,
      dividerSpacing: 2.0,
      dividerThickness: 3.0,
      dividerColor: Color(0xFF111111),
      contentPadding: EdgeInsets.all(4.0),
      backgroundColor: Color(0xFF222222),
      startBorderColor: Color(0xFF333333),
      startBorderWidth: 5.0,
      expandWidth: true,
      minWidth: 6.0,
      maxWidth: 7.0,
    );

    test('equal fields give equal values and hash codes', () {
      // A non-const copy, so equality is not identity.
      final FastTextChrome copy = FastTextChrome(
        topPadding: full.topPadding,
        dividerSpacing: full.dividerSpacing,
        dividerThickness: full.dividerThickness,
        dividerColor: full.dividerColor,
        contentPadding: full.contentPadding,
        backgroundColor: full.backgroundColor,
        startBorderColor: full.startBorderColor,
        startBorderWidth: full.startBorderWidth,
        expandWidth: full.expandWidth,
        minWidth: full.minWidth,
        maxWidth: full.maxWidth,
      );
      expect(identical(copy, full), isFalse);
      expect(copy, full);
      expect(copy.hashCode, full.hashCode);
      expect(const FastTextChrome(), FastTextChrome.none);
    });

    final Map<String, FastTextChrome> oneFieldApart = <String, FastTextChrome>{
      'topPadding': full.withField(topPadding: 9.0),
      'dividerSpacing': full.withField(dividerSpacing: 9.0),
      'dividerThickness': full.withField(dividerThickness: 9.0),
      'dividerColor': full.withField(dividerColor: const Color(0xFF999999)),
      'contentPadding': full.withField(contentPadding: const EdgeInsets.all(9)),
      'backgroundColor': full.withField(
        backgroundColor: const Color(0xFF999999),
      ),
      'startBorderColor': full.withField(
        startBorderColor: const Color(0xFF999999),
      ),
      'startBorderWidth': full.withField(startBorderWidth: 9.0),
      'expandWidth': full.withField(expandWidth: false),
      'minWidth': full.withField(minWidth: 9.0),
      'maxWidth': full.withField(maxWidth: 9.0),
    };
    for (final MapEntry<String, FastTextChrome> entry
        in oneFieldApart.entries) {
      test('${entry.key} alone breaks equality', () {
        expect(entry.value == full, isFalse);
        expect(full == entry.value, isFalse);
      });
    }
  });
}

extension on FastTextChrome {
  /// This chrome with the given fields replaced.
  FastTextChrome withField({
    double? topPadding,
    double? dividerSpacing,
    double? dividerThickness,
    Color? dividerColor,
    EdgeInsetsGeometry? contentPadding,
    Color? backgroundColor,
    Color? startBorderColor,
    double? startBorderWidth,
    bool? expandWidth,
    double? minWidth,
    double? maxWidth,
  }) => FastTextChrome(
    topPadding: topPadding ?? this.topPadding,
    dividerSpacing: dividerSpacing ?? this.dividerSpacing,
    dividerThickness: dividerThickness ?? this.dividerThickness,
    dividerColor: dividerColor ?? this.dividerColor,
    contentPadding: contentPadding ?? this.contentPadding,
    backgroundColor: backgroundColor ?? this.backgroundColor,
    startBorderColor: startBorderColor ?? this.startBorderColor,
    startBorderWidth: startBorderWidth ?? this.startBorderWidth,
    expandWidth: expandWidth ?? this.expandWidth,
    minWidth: minWidth ?? this.minWidth,
    maxWidth: maxWidth ?? this.maxWidth,
  );
}
