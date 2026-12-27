import 'dart:async';
import 'dart:isolate' show IsolateSpawnException;
import 'dart:typed_data';
import 'dart:ui' show Tristate;

import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart'
    show RendererBinding, SemanticsData, SemanticsNode;
import 'package:flutter/services.dart' show MethodCall, SystemChannels;
import 'package:flutter_test/flutter_test.dart';
import 'package:markdown_engine_flutter/markdown_engine_flutter.dart';
import 'package:markdown_engine_flutter/src/built_in_mermaid.dart';
import 'package:markdown_engine_flutter/src/built_in_mermaid_worker.dart';
import 'package:markdown_engine_flutter/src/diagram_view.dart'
    show
        MarkdownDiagramViewport,
        RenderMarkdownDiagramViewport,
        controlRowMinHeight;
import 'package:markdown_engine_flutter/src/streaming_canvas.dart'
    show MarkdownStreamingCanvasLeaf, isCanvasSupportedBlock;
import 'package:markdown_engine_flutter/src/table_span_layout.dart'
    show MarkdownTable, RenderMarkdownTable;
import 'package:pele_dart/pele_dart.dart' show PelePalette;
import 'package:tex_math_flutter/tex_math_flutter.dart'
    show
        TexMath,
        TexMathErrorWidget,
        TexMathFontBundle,
        TexMathOverflow,
        TexMathTheme,
        TexMathThemeData;
import 'package:vector_graphics/vector_graphics.dart' show VectorGraphic;

/// The `#rrggbb` form a Mermaid palette writes for [color].
String _hexRgb(Color color) =>
    '#${(color.toARGB32() & 0x00FFFFFF).toRadixString(16).padLeft(6, '0')}';

/// A six-node left-to-right flowchart, about 730 px wide at its natural size
/// under the default theme.
const String _sixNodeFlowchart =
    'flowchart LR\n'
    '  A[Alpha] --> B[Bravo] --> C[Charlie] --> D[Delta] --> E[Echo] --> F[Foxtrot]\n';

/// A twenty-node left-to-right chain: so wide and flat that at 420 px it
/// fits at under a fifth of its size and is only a few pixels tall.
final String _flatChain =
    'flowchart LR\n  ${List<String>.generate(20, (int i) => 'N$i').join(' --> ')}\n';

/// The insets of a diagram card under [theme]: the card padding plus the
/// border width on every side.
EdgeInsets _cardInsets(MarkdownThemeData theme) {
  final MarkdownChromeMetrics chrome = theme.chromeMetrics;
  return EdgeInsets.all(
    chrome.mermaidCardPadding +
        (chrome.cardBorderWidth > 0 ? chrome.cardBorderWidth : 0),
  );
}

/// The fenced code block of a Mermaid diagram with [source].
CodeBlockNode _mermaidNode(String source) =>
    const MarkdownEngine().parse('```mermaid\n$source```\n').blocks.single
        as CodeBlockNode;

/// The compiled natural size of [source] under [theme], before the font
/// scale.
Size _logicalSize(String source, MarkdownThemeData theme) =>
    (BuiltInMermaidCache.instance.renderSync(
      source,
      deriveMermaidTheme(theme),
    ) as BuiltInMermaidSuccess).logicalSize;

/// Pumps one built-in diagram of [source], [width] wide (unbounded when not
/// finite), at the top-left of a bare host.
Future<void> _pumpDiagram(
  WidgetTester tester,
  String source, {
  required double width,
  MarkdownThemeData theme = const MarkdownThemeData.light(),
  MarkdownMermaidTapCallback? onTapMermaid,
  bool diagramViewer = true,
}) async {
  final Widget diagram = BuiltInMermaidDiagram(
    node: _mermaidNode(source),
    theme: theme,
    onTapMermaid: onTapMermaid,
    diagramViewer: diagramViewer,
  );
  await tester.pumpWidget(
    Directionality(
      textDirection: TextDirection.ltr,
      child: Align(
        alignment: Alignment.topLeft,
        child: width.isFinite
            ? SizedBox(width: width, child: diagram)
            : UnconstrainedBox(
                alignment: Alignment.topLeft,
                constrainedAxis: Axis.vertical,
                child: diagram,
              ),
      ),
    ),
  );
}

/// Where a built-in diagram sits on screen: its card, the card's inner area
/// and the diagram as painted.
final class _DiagramPlacement {
  factory _DiagramPlacement.of(
    WidgetTester tester,
    Finder diagram, {
    MarkdownThemeData theme = const MarkdownThemeData.light(),
  }) {
    final Rect card = tester.getRect(
      find.descendant(of: diagram, matching: find.byType(DecoratedBox)).first,
    );
    final Finder graphic = find.descendant(
      of: diagram,
      matching: find.byType(VectorGraphic),
    );
    return _DiagramPlacement._(
      card: card,
      inner: _cardInsets(theme).deflateRect(card),
      natural: tester.getSize(graphic),
      painted: tester.getRect(graphic),
    );
  }

  const _DiagramPlacement._({
    required this.card,
    required this.inner,
    required this.natural,
    required this.painted,
  });

  /// The card, border included.
  final Rect card;

  /// The card less its padding and border.
  final Rect inner;

  /// The size the diagram is laid out at.
  final Size natural;

  /// The diagram as painted, through every paint transform above it.
  final Rect painted;

  /// The painted horizontal scale.
  double get scaleX => painted.width / natural.width;

  /// The painted vertical scale.
  double get scaleY => painted.height / natural.height;
}

void main() {
  setUp(() {
    MarkdownBuiltInRenderers.resetCacheDefaults();
    MarkdownBuiltInRenderers.clearCaches();
    MarkdownBuiltInRenderers.debugForceAsyncMermaidInTests = false;
  });

  tearDownAll(() async {
    await MarkdownBuiltInRenderers.dispose();
  });

  group('Cold Frame-1 Table dry baseline & scrollToAnchor (#307)', () {
    testWidgets(
      'table cells with cold inline math and all inline WidgetSpan variants compute dry baseline without throwing',
      (WidgetTester tester) async {
        // Keep this before warmUp() runs so cachedMathFont starts cold.
        await tester.pumpWidget(
          const MaterialApp(
            home: Scaffold(
              body: SizedBox(
                width: 640.0,
                height: 600.0,
                child: MarkdownView('''
| Feature | Inline Spans | Notes |
| :--- | :--- | :--- |
| ColdMath | Formula \$\\frac{\\Delta y}{\\Delta x} + x_i\$ tail | Text |
| LinkedMath | Link [\$a^2 + b^2 = c^2\$](https://dart.dev) | Link |
| Anchor | Before <a id="cell-anchor"></a> after | [ref](#cell-anchor) |
| Key | Press [<kbd>Cmd</kbd>](https://dart.dev)+<kbd>K</kbd> | Shortcut |
| Abbr | Using AST in prose | Tooltip |
| SubSup | H~2~O and 2^10^ | Script |
| Footnote | Claim[^t1] here | Ref |
| InvalidMath | \$\\unknowncmd{1}\$ text | Error |

*[AST]: Abstract Syntax Tree

[^t1]: Note body.
'''),
              ),
            ),
          ),
        );
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 50));
        await tester.pumpAndSettle();

        expect(tester.takeException(), isNull);
        expect(find.byType(MarkdownTable), findsOneWidget);
        expect(find.byType(TexMath), findsNWidgets(3));
        expect(find.byType(TexMathErrorWidget), findsOneWidget);
      },
    );

    testWidgets(
      'frame-1 scrollToAnchor converges without SelectionContainer hasSize errors across cold math tables and async Mermaid blocks',
      (WidgetTester tester) async {
        MarkdownBuiltInRenderers.debugForceAsyncMermaidInTests = true;
        final MarkdownController controller = MarkdownController();
        addTearDown(controller.dispose);
        final ScrollController scrollController = ScrollController();
        addTearDown(scrollController.dispose);

        final StringBuffer doc = StringBuffer('# Top {#top}\n\n');
        for (int i = 0; i < 6; i++) {
          doc.writeln('Paragraph $i with inline math \$x_$i + y_$i\$.\n');
        }
        doc.writeln(r'''
```mermaid
flowchart LR
  A["Start"] --> B["Middle"]
  B --> C["End"]
```

```mermaid
sequenceDiagram
  Author->>Engine: parse
  Engine-->>View: render
```

| Feature | Inline Math | Status |
| :--- | :---: | ---: |
| OpenType | $\frac{\Delta y}{\Delta x} = \lim_{h \to 0} \frac{f(x+h)-f(x)}{h}$ and $O(\|V\|)$ | Ready |
| Native | [$\sqrt{a^2+b^2}$](https://dart.dev) | Verified |

''');
        for (int i = 6; i < 24; i++) {
          doc.writeln(
            'Section block $i filler prose for virtualized scrolling.\n',
          );
        }
        doc.writeln('''
## Internationalization (CJK & RTL)

- Japanese / Chinese / Korean: 日本語 · 中文 · 한국어
- Arabic / Hebrew: مرحبا بالعالم — שלום עולם

## Trailing Section

End of document.
''');

        bool? scrollSucceeded;
        await tester.runAsync(() async {
          await tester.pumpWidget(
            MaterialApp(
              home: Scaffold(
                body: SizedBox(
                  width: 800.0,
                  height: 600.0,
                  child: _FrameOneAnchorHost(
                    source: doc.toString(),
                    anchor: 'internationalization-cjk--rtl',
                    controller: controller,
                    scrollController: scrollController,
                    onResult: (bool ok) => scrollSucceeded = ok,
                  ),
                ),
              ),
            ),
          );
          for (int i = 0; i < 30; i++) {
            await tester.pump(const Duration(milliseconds: 16));
            await Future<void>.delayed(const Duration(milliseconds: 10));
          }
        });

        expect(tester.takeException(), isNull);
        expect(scrollSucceeded, isTrue);
        expect(scrollController.offset, greaterThan(0.0));
        expect(find.text('Internationalization (CJK & RTL)'), findsOneWidget);
      },
    );
  });

  group('Built-in tex_math_flutter rendering', () {
    testWidgets(
      'renders inline and display math out of the box with default options and zero custom builders',
      (WidgetTester tester) async {
        await tester.runAsync(MarkdownBuiltInRenderers.warmUp);

        await tester.pumpWidget(
          const MaterialApp(
            home: Scaffold(
              body: MarkdownView(
                r'Inline $x^2$ and \(a + b\) formula.'
                '\n\n'
                r'$$\frac{1}{2}$$'
                '\n\n'
                r'\[\sum_{i=1}^n i\]',
              ),
            ),
          ),
        );
        await tester.pump();

        expect(find.byType(TexMath), findsNWidgets(4));
        expect(find.byType(TexMathErrorWidget), findsNothing);

        // Inline spans use alphabetic baseline alignment.
        final Finder richFinder = find.byWidgetPredicate(
          (Widget w) =>
              w is Text &&
              w.textSpan != null &&
              w.textSpan!.toPlainText().contains('Inline'),
        );
        expect(richFinder, findsOneWidget);
        final Text inlineParagraph = tester.widget<Text>(richFinder);
        int baselineMathSpans = 0;
        inlineParagraph.textSpan?.visitChildren((InlineSpan span) {
          if (span is WidgetSpan &&
              span.alignment == PlaceholderAlignment.baseline &&
              span.baseline == TextBaseline.alphabetic) {
            baselineMathSpans++;
          }
          return true;
        });
        expect(baselineMathSpans, 2);

        // Display math configures horizontal scroll overflow.
        final List<TexMath> mathWidgets = tester
            .widgetList<TexMath>(find.byType(TexMath))
            .toList(growable: false);
        expect(
          mathWidgets.where(
            (TexMath w) => w.effectiveOverflow == TexMathOverflow.scroll,
          ),
          hasLength(2),
        );
      },
    );

    testWidgets(
      'renders cold math asynchronously before font warm-up without crashing',
      (WidgetTester tester) async {
        TexMathFontBundle.clearCache();
        expect(TexMathFontBundle.cachedMathFont, isNull);

        await tester.pumpWidget(
          const MaterialApp(
            home: Scaffold(
              body: MarkdownView(
                r'Cold $x^2$'
                '\n\n'
                r'$$y = mx + b$$',
                options: MarkdownOptions(math: true),
              ),
            ),
          ),
        );

        expect(find.byType(TexMath), findsNWidgets(2));
        expect(find.byType(TexMathErrorWidget), findsNothing);

        await tester.runAsync(() async {
          await TexMathFontBundle.loadMathFont();
          await Future<void>.delayed(const Duration(milliseconds: 20));
        });
        await tester.pumpAndSettle();

        expect(find.byType(TexMath), findsNWidgets(2));
      },
    );

    testWidgets(
      'tapping inline TexMath inside a Markdown link invokes onTapLink even with selectable: true',
      (WidgetTester tester) async {
        await tester.runAsync(MarkdownBuiltInRenderers.warmUp);
        final List<String> tapped = <String>[];

        await tester.pumpWidget(
          MaterialApp(
            home: Scaffold(
              body: MarkdownView(
                r'Click [$x^2$](https://example.com/formula) here.',
                options: const MarkdownOptions(math: true),
                selectable: true,
                delegates: MarkdownBuilderDelegates(
                  onTapLink: (String dest, String? _) => tapped.add(dest),
                ),
              ),
            ),
          ),
        );
        await tester.pump();

        expect(find.byType(TexMath), findsOneWidget);
        await tester.tap(find.byType(TexMath));
        await tester.pump();

        expect(tapped, <String>['https://example.com/formula']);
      },
    );

    testWidgets(
      'renders TexMathErrorWidget safely for invalid inline and display LaTeX',
      (WidgetTester tester) async {
        await tester.runAsync(MarkdownBuiltInRenderers.warmUp);

        await tester.pumpWidget(
          const MaterialApp(
            home: Scaffold(
              body: MarkdownView(
                r'Broken $\frac{1}{$'
                '\n\n'
                r'$$\unknowncommandxyz{1}$$',
                options: MarkdownOptions(math: true),
              ),
            ),
          ),
        );
        await tester.pump();

        expect(find.byType(TexMathErrorWidget), findsNWidgets(2));
      },
    );
  });

  group('Built-in pele_dart Mermaid rendering', () {
    testWidgets(
      'renders Mermaid diagram out of the box with VectorGraphic, RepaintBoundary, and Semantics',
      (WidgetTester tester) async {
        final SemanticsHandle semantics = tester.ensureSemantics();
        try {
          await tester.pumpWidget(
            const MaterialApp(
              home: Scaffold(
                body: MarkdownView(
                  '```mermaid\nflowchart LR\n  A[Start] --> B[End]\n```',
                ),
              ),
            ),
          );
          await tester.pumpAndSettle();

          final Finder vgFinder = find.byType(VectorGraphic);
          expect(vgFinder, findsOneWidget);
          expect(
            find.ancestor(of: vgFinder, matching: find.byType(RepaintBoundary)),
            findsWidgets,
          );
          expect(
            find.bySemanticsLabel(RegExp('flowchart', caseSensitive: false)),
            findsOneWidget,
          );
        } finally {
          semantics.dispose();
        }
      },
    );

    testWidgets(
      'fits an ultra-wide Mermaid diagram to a narrow column at one scale, with no horizontal scroll',
      (WidgetTester tester) async {
        await tester.pumpWidget(
          const MaterialApp(
            home: Scaffold(
              body: SizedBox(
                width: 240.0,
                height: 400.0,
                child: MarkdownView('```mermaid\n$_sixNodeFlowchart```'),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();

        expect(find.byType(VectorGraphic), findsOneWidget);
        expect(tester.takeException(), isNull);
        final _DiagramPlacement placed = _DiagramPlacement.of(
          tester,
          find.byType(BuiltInMermaidDiagram),
        );
        // At its natural size the diagram is wider than 0.55 of the inner
        // width, so only a full fit keeps it inside the card.
        expect(placed.natural.width * 0.55, greaterThan(placed.inner.width));

        expect(
          tester.getSize(find.byType(MarkdownDiagramViewport)).width,
          moreOrLessEquals(placed.inner.width),
        );
        expect(
          placed.painted.width,
          lessThanOrEqualTo(placed.inner.width + 0.5),
        );
        expect(
          placed.painted.left,
          greaterThanOrEqualTo(placed.inner.left - 0.5),
        );
        expect(
          placed.painted.height,
          moreOrLessEquals(placed.natural.height * placed.scaleX, epsilon: 0.5),
        );
        expect(
          find.ancestor(
            of: find.byType(VectorGraphic),
            matching: find.byWidgetPredicate(
              (Widget w) =>
                  w is Scrollable &&
                  axisDirectionToAxis(w.axisDirection) == Axis.horizontal,
            ),
          ),
          findsNothing,
        );
        expect(
          find.ancestor(
            of: find.byType(VectorGraphic),
            matching: find.byType(MarkdownHorizontalOverflowBox),
          ),
          findsNothing,
        );
      },
    );

    testWidgets(
      'a wide Mermaid diagram fits the inner width of a list item, a quote, an alert and an open details block',
      (WidgetTester tester) async {
        tester.view.physicalSize = const Size(420, 1400);
        tester.view.devicePixelRatio = 1;
        addTearDown(tester.view.reset);
        String fenced(String prefix) => _sixNodeFlowchart
            .split('\n')
            .where((String line) => line.isNotEmpty)
            .map((String line) => '$prefix$line\n')
            .join();
        final String source =
            '- Item\n\n  ```mermaid\n${fenced('  ')}  ```\n\n'
            '> ```mermaid\n${fenced('> ')}> ```\n\n'
            '> [!NOTE]\n> ```mermaid\n${fenced('> ')}> ```\n\n'
            '<details open>\n<summary>More</summary>\n\n'
            '```mermaid\n${fenced('')}```\n\n</details>\n';
        await tester.pumpWidget(
          MaterialApp(home: Scaffold(body: MarkdownView(source))),
        );
        await tester.pumpAndSettle();

        expect(tester.takeException(), isNull);
        final Finder diagrams = find.byType(BuiltInMermaidDiagram);
        expect(diagrams, findsNWidgets(4));
        for (int i = 0; i < 4; i++) {
          final _DiagramPlacement placed = _DiagramPlacement.of(
            tester,
            diagrams.at(i),
          );
          final String reason = 'diagram $i, card ${placed.card}';
          // Each card sits inside its container, narrower than the view.
          expect(placed.card.left, greaterThan(0), reason: reason);
          expect(placed.card.right, lessThanOrEqualTo(420), reason: reason);
          expect(
            placed.painted.left,
            greaterThanOrEqualTo(placed.inner.left - 0.5),
            reason: reason,
          );
          expect(
            placed.painted.right,
            lessThanOrEqualTo(placed.inner.right + 0.5),
            reason: reason,
          );
          expect(
            placed.painted.width,
            moreOrLessEquals(placed.inner.width, epsilon: 0.5),
            reason: reason,
          );
          expect(
            placed.scaleY,
            moreOrLessEquals(
              placed.scaleX,
              epsilon: 0.5 / placed.natural.height,
            ),
            reason: reason,
          );
        }
      },
    );

    testWidgets(
      'at zoom 1 a diagram narrower than its column paints at its natural size, centred, and a wider one at the fit, centred',
      (WidgetTester tester) async {
        await tester.pumpWidget(
          const MaterialApp(
            home: Scaffold(
              body: SizedBox(
                width: 600.0,
                height: 400.0,
                child: MarkdownView('```mermaid\nflowchart LR\n  A --> B\n```'),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();
        final _DiagramPlacement narrow = _DiagramPlacement.of(
          tester,
          find.byType(BuiltInMermaidDiagram),
        );
        expect(narrow.natural.width, lessThan(narrow.inner.width / 2));
        expect(narrow.painted.width, moreOrLessEquals(narrow.natural.width));
        expect(narrow.painted.height, moreOrLessEquals(narrow.natural.height));
        expect(
          narrow.painted.center.dx,
          moreOrLessEquals(narrow.inner.center.dx, epsilon: 0.5),
        );
        expect(
          narrow.painted.center.dy,
          moreOrLessEquals(narrow.inner.center.dy, epsilon: 0.5),
        );

        await tester.pumpWidget(
          const MaterialApp(
            home: Scaffold(
              body: SizedBox(
                width: 420.0,
                height: 400.0,
                child: MarkdownView('```mermaid\n$_sixNodeFlowchart```'),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();
        final _DiagramPlacement wide = _DiagramPlacement.of(
          tester,
          find.byType(BuiltInMermaidDiagram),
        );
        expect(wide.natural.width, greaterThan(wide.inner.width));
        expect(
          wide.painted.width,
          moreOrLessEquals(wide.inner.width, epsilon: 0.5),
        );
        expect(
          wide.painted.center.dx,
          moreOrLessEquals(wide.inner.center.dx, epsilon: 0.5),
        );
        expect(
          wide.painted.center.dy,
          moreOrLessEquals(wide.inner.center.dy, epsilon: 0.5),
        );
      },
    );

    testWidgets(
      'a diagram card answers its intrinsic sizes and dry layout as replaced content',
      (WidgetTester tester) async {
        final EdgeInsets insets = _cardInsets(const MarkdownThemeData.light());
        for (final double width in <double>[240, 420, double.infinity]) {
          await _pumpDiagram(tester, _sixNodeFlowchart, width: width);
          expect(tester.takeException(), isNull);
          final RenderBox card = tester.renderObject<RenderBox>(
            find.byType(BuiltInMermaidDiagram),
          );
          final Size natural = tester.getSize(find.byType(VectorGraphic));
          final String reason = 'at width $width';
          expect(
            card.size.width,
            width.isFinite ? width : natural.width + insets.horizontal,
            reason: reason,
          );
          expect(
            card.getMinIntrinsicWidth(double.infinity),
            insets.horizontal,
            reason: reason,
          );
          expect(
            card.getMaxIntrinsicWidth(double.infinity),
            moreOrLessEquals(natural.width + insets.horizontal),
            reason: reason,
          );
          expect(
            card.getMinIntrinsicHeight(width),
            moreOrLessEquals(card.size.height),
            reason: reason,
          );
          expect(
            card.getMaxIntrinsicHeight(width),
            moreOrLessEquals(card.size.height),
            reason: reason,
          );
          expect(
            card.getDryLayout(BoxConstraints(maxWidth: width)),
            card.size,
            reason: reason,
          );
          // The dry layout is constrained: a taller minimum raises the card.
          final BoxConstraints taller = BoxConstraints(
            maxWidth: width,
            minHeight: card.size.height + 40,
          );
          expect(
            card.getDryLayout(taller),
            taller.constrain(card.size),
            reason: reason,
          );
          expect(
            card.getDryBaseline(
              BoxConstraints(maxWidth: width),
              TextBaseline.alphabetic,
            ),
            isNull,
            reason: reason,
          );
        }

        final Widget diagram = BuiltInMermaidDiagram(
          node: _mermaidNode(_sixNodeFlowchart),
          theme: const MarkdownThemeData.light(),
        );
        await tester.pumpWidget(
          Directionality(
            textDirection: TextDirection.ltr,
            child: Align(
              alignment: Alignment.topLeft,
              child: IntrinsicWidth(child: diagram),
            ),
          ),
        );
        expect(tester.takeException(), isNull);
        expect(
          tester.getSize(find.byType(BuiltInMermaidDiagram)).width,
          moreOrLessEquals(
            tester.getSize(find.byType(VectorGraphic)).width +
                insets.horizontal,
          ),
        );
      },
    );

    testWidgets(
      'a diagram card a parent forces taller keeps the diagram centred, and one forced shorter clips the diagram to the card',
      (WidgetTester tester) async {
        Future<void> pumpForced(double height) => tester.pumpWidget(
          Directionality(
            textDirection: TextDirection.ltr,
            child: Align(
              alignment: Alignment.topLeft,
              child: SizedBox(
                width: 420,
                height: height,
                child: BuiltInMermaidDiagram(
                  node: _mermaidNode(_sixNodeFlowchart),
                  theme: const MarkdownThemeData.light(),
                ),
              ),
            ),
          ),
        );
        RenderMarkdownDiagramViewport viewport() =>
            tester.renderObject<RenderMarkdownDiagramViewport>(
              find.byType(MarkdownDiagramViewport),
            );

        await _pumpDiagram(tester, _sixNodeFlowchart, width: 420);
        final _DiagramPlacement free = _DiagramPlacement.of(
          tester,
          find.byType(BuiltInMermaidDiagram),
        );
        expect(viewport(), isNot(paints..clipRect()));

        await pumpForced(free.card.height + 120);
        expect(tester.takeException(), isNull);
        final _DiagramPlacement taller = _DiagramPlacement.of(
          tester,
          find.byType(BuiltInMermaidDiagram),
        );
        expect(taller.card.height, moreOrLessEquals(free.card.height + 120));
        expect(
          taller.painted.size.width,
          moreOrLessEquals(free.painted.width, epsilon: 0.5),
        );
        expect(
          taller.painted.size.height,
          moreOrLessEquals(free.painted.height, epsilon: 0.5),
        );
        expect(
          taller.painted.center.dx,
          moreOrLessEquals(taller.inner.center.dx, epsilon: 0.5),
        );
        expect(
          taller.painted.center.dy,
          moreOrLessEquals(taller.inner.center.dy, epsilon: 0.5),
        );
        expect(viewport(), isNot(paints..clipRect()));

        await pumpForced(free.card.height - free.painted.height / 2);
        expect(tester.takeException(), isNull);
        final _DiagramPlacement shorter = _DiagramPlacement.of(
          tester,
          find.byType(BuiltInMermaidDiagram),
        );
        expect(shorter.painted.height, greaterThan(shorter.inner.height + 4));
        expect(
          shorter.painted.center.dy,
          moreOrLessEquals(shorter.inner.center.dy, epsilon: 0.5),
        );
        expect(
          viewport(),
          paints..clipRect(rect: Offset.zero & viewport().size),
        );
      },
    );

    testWidgets(
      'a diagram sizes from its compiled size times the font scale, and fits when that size is wider than its column',
      (WidgetTester tester) async {
        final MarkdownThemeData theme = const MarkdownThemeData.light()
            .copyWith(fontSize: 20);
        final EdgeInsets insets = _cardInsets(theme);

        const String small = 'flowchart LR\n  A --> B\n';
        final Size smallLogical = _logicalSize(small, theme);
        await _pumpDiagram(tester, small, width: 600, theme: theme);
        final _DiagramPlacement smallPlaced = _DiagramPlacement.of(
          tester,
          find.byType(BuiltInMermaidDiagram),
          theme: theme,
        );
        expect(
          smallPlaced.painted.width,
          moreOrLessEquals(smallLogical.width * 1.25, epsilon: 0.5),
        );
        expect(
          smallPlaced.painted.height,
          moreOrLessEquals(smallLogical.height * 1.25, epsilon: 0.5),
        );

        // A column the compiled width fits but the font-scaled width does not.
        const String medium = 'flowchart LR\n  A[Start] --> B[End]\n';
        final Size mediumLogical = _logicalSize(medium, theme);
        final double inner = mediumLogical.width * 1.125;
        await _pumpDiagram(
          tester,
          medium,
          width: inner + insets.horizontal,
          theme: theme,
        );
        final _DiagramPlacement mediumPlaced = _DiagramPlacement.of(
          tester,
          find.byType(BuiltInMermaidDiagram),
          theme: theme,
        );
        expect(
          mediumPlaced.painted.width,
          moreOrLessEquals(inner, epsilon: 0.5),
        );
        expect(
          mediumPlaced.painted.height,
          moreOrLessEquals(
            mediumLogical.height * inner / mediumLogical.width,
            epsilon: 0.5,
          ),
        );
      },
    );

    testWidgets(
      'a diagram card with viewer or onTapMermaid is at least one control row tall, and a static card is not raised',
      (WidgetTester tester) async {
        // Mutation that must redden this test: apply controlRowMinHeight even
        // when diagramViewer is false and onTapMermaid is null, or omit it
        // when controls are offered.
        const MarkdownThemeData theme = MarkdownThemeData.light();
        final double minHeight = controlRowMinHeight(theme.chromeMetrics);

        // Default (diagramViewer: true, onTapMermaid: null) raises the card.
        await _pumpDiagram(tester, _flatChain, width: 420);
        final _DiagramPlacement withViewer = _DiagramPlacement.of(
          tester,
          find.byType(BuiltInMermaidDiagram),
        );
        expect(
          withViewer.painted.height + _cardInsets(theme).vertical,
          lessThan(minHeight - 4),
        );
        expect(withViewer.card.height, moreOrLessEquals(minHeight));
        expect(
          tester.getSize(find.byType(BuiltInMermaidDiagram)).height,
          moreOrLessEquals(minHeight),
        );
        expect(
          withViewer.painted.center.dy,
          moreOrLessEquals(withViewer.inner.center.dy, epsilon: 0.5),
        );

        // diagramViewer: false with onTapMermaid set still raises the card.
        await _pumpDiagram(
          tester,
          _flatChain,
          width: 420,
          diagramViewer: false,
          onTapMermaid: (BuildContext context, MarkdownMermaidDiagram d) {},
        );
        final _DiagramPlacement withCallbackOnly = _DiagramPlacement.of(
          tester,
          find.byType(BuiltInMermaidDiagram),
        );
        expect(withCallbackOnly.card.height, moreOrLessEquals(minHeight));
        expect(
          withCallbackOnly.painted.center.dy,
          moreOrLessEquals(withCallbackOnly.inner.center.dy, epsilon: 0.5),
        );

        // Static card (diagramViewer: false, onTapMermaid: null) is not raised.
        await _pumpDiagram(
          tester,
          _flatChain,
          width: 420,
          diagramViewer: false,
        );
        final _DiagramPlacement staticCard = _DiagramPlacement.of(
          tester,
          find.byType(BuiltInMermaidDiagram),
        );
        expect(
          staticCard.card.height,
          moreOrLessEquals(
            staticCard.painted.height + _cardInsets(theme).vertical,
            epsilon: 0.5,
          ),
        );
        expect(staticCard.card.height, lessThan(minHeight - 4));
      },
    );

    testWidgets(
      'renders background compute isolate Mermaid path cleanly under runAsync and disposes without leaks',
      (WidgetTester tester) async {
        MarkdownBuiltInRenderers.debugForceAsyncMermaidInTests = true;

        await tester.pumpWidget(
          const MaterialApp(
            home: Scaffold(
              body: MarkdownView(
                '```mermaid\nflowchart LR\n  AsyncA --> AsyncB\n```',
              ),
            ),
          ),
        );
        expect(find.text('Mermaid diagram preview'), findsOneWidget);
        expect(find.byType(VectorGraphic), findsNothing);

        await _pumpUntilDiagramSettles(tester);

        expect(find.byType(VectorGraphic), findsOneWidget);
        await MarkdownBuiltInRenderers.dispose();
      },
    );

    testWidgets(
      'renders clean styled fallback card for complete invalid Mermaid without throwing',
      (WidgetTester tester) async {
        await tester.pumpWidget(
          const MaterialApp(
            home: Scaffold(
              body: MarkdownView(
                '```mermaid\nnot_a_valid_diagram_header\n  A --> B\n```',
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();

        expect(find.byType(VectorGraphic), findsNothing);
        expect(find.text('mermaid'), findsOneWidget);
        expect(find.text('Copy'), findsOneWidget);
        expect(tester.takeException(), isNull);
      },
    );

    testWidgets(
      'shows calm neutral preview card while streaming an incomplete Mermaid fence, then upgrades to VectorGraphic when closed',
      (WidgetTester tester) async {
        final StreamingMarkdownController stream = StreamingMarkdownController(
          options: const MarkdownOptions(),
        );
        addTearDown(stream.dispose);

        await tester.pumpWidget(
          MaterialApp(
            home: Scaffold(body: MarkdownView.streaming(controller: stream)),
          ),
        );

        stream.append('Intro paragraph.\n\n```mermaid\nflowchart LR\n  A --> ');
        await tester.pump();

        expect(find.text('Mermaid diagram preview'), findsOneWidget);
        expect(find.byType(VectorGraphic), findsNothing);
        expect(find.textContaining('Parse error'), findsNothing);

        stream.append('B\n```\n');
        await tester.pumpAndSettle();

        expect(find.byType(VectorGraphic), findsOneWidget);
        expect(find.text('Mermaid diagram preview'), findsNothing);

        stream.finish();
        await tester.pumpAndSettle();
        expect(find.byType(VectorGraphic), findsOneWidget);

        // Truncated invalid unclosed fence stays calm while streaming, then
        // falls back cleanly on finish().
        stream.reset();
        await tester.pump();
        stream.append('```mermaid\ninvalid_diagram_type\n  X --> ');
        await tester.pump();
        expect(find.text('Mermaid diagram preview'), findsOneWidget);
        expect(find.text('Copy'), findsNothing);

        stream.finish();
        await tester.pumpAndSettle();
        expect(find.byType(VectorGraphic), findsNothing);
        expect(find.text('mermaid'), findsOneWidget);
        expect(find.text('Copy'), findsOneWidget);
      },
    );

    testWidgets(
      'onTapMermaid fires with populated MarkdownMermaidDiagram across light/dark themes and delegates equality',
      (WidgetTester tester) async {
        final List<MarkdownMermaidDiagram> tapped = <MarkdownMermaidDiagram>[];
        void handleTap(BuildContext context, MarkdownMermaidDiagram diagram) {
          tapped.add(diagram);
        }

        final MarkdownBuilderDelegates baseDelegates =
            const MarkdownBuilderDelegates();
        final MarkdownBuilderDelegates withTap = baseDelegates.copyWith(
          onTapMermaid: handleTap,
        );
        expect(withTap.onTapMermaid, same(handleTap));
        expect(withTap, isNot(equals(baseDelegates)));
        expect(
          withTap,
          equals(MarkdownBuilderDelegates(onTapMermaid: handleTap)),
        );
        expect(
          withTap.hashCode,
          equals(MarkdownBuilderDelegates(onTapMermaid: handleTap).hashCode),
        );

        await tester.pumpWidget(
          MaterialApp(
            home: Scaffold(
              body: MarkdownTheme(
                data: const MarkdownThemeData.light(),
                child: MarkdownView(
                  '```mermaid\nflowchart LR\n  A[Start] --> B[End]\n\n```\n',
                  selectable: true,
                  delegates: withTap,
                ),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();

        expect(find.byType(VectorGraphic), findsOneWidget);
        await tester.tap(find.byType(BuiltInMermaidDiagram));
        await tester.pump();

        expect(tapped, hasLength(1));
        final MarkdownMermaidDiagram lightDiagram = tapped.single;
        expect(lightDiagram.code, 'flowchart LR\n  A[Start] --> B[End]');
        expect(lightDiagram.compiledBytes, isNotEmpty);
        expect(lightDiagram.svg, contains('<svg'));
        expect(lightDiagram.logicalSize.width, greaterThan(0.0));
        expect(lightDiagram.logicalSize.height, greaterThan(0.0));
        expect(lightDiagram.semanticsLabel, isNotEmpty);
        expect(lightDiagram.brightness, Brightness.light);

        final MarkdownMermaidDiagram identicalCopy = MarkdownMermaidDiagram(
          code: lightDiagram.code,
          compiledBytes: Uint8List.fromList(lightDiagram.compiledBytes),
          svg: lightDiagram.svg,
          logicalSize: lightDiagram.logicalSize,
          semanticsLabel: lightDiagram.semanticsLabel,
          brightness: lightDiagram.brightness,
        );
        expect(lightDiagram, equals(identicalCopy));
        expect(lightDiagram.hashCode, equals(identicalCopy.hashCode));

        // Dark theme propagates Brightness.dark cleanly.
        tapped.clear();
        await tester.pumpWidget(
          MaterialApp(
            home: Scaffold(
              body: MarkdownTheme(
                data: const MarkdownThemeData.dark(),
                child: MarkdownView(
                  '```mermaid\nflowchart LR\n  A[Start] --> B[End]\n```',
                  selectable: false,
                  delegates: withTap,
                ),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();

        await tester.tap(find.byType(BuiltInMermaidDiagram));
        await tester.pump();
        expect(tapped, hasLength(1));
        expect(tapped.single.brightness, Brightness.dark);
        expect(tapped.single.svg, contains('<svg'));
      },
    );

    testWidgets(
      'hovering Mermaid diagram reveals Expand diagram and Copy Mermaid source glyph controls without double-firing onTapMermaid',
      (WidgetTester tester) async {
        // Mutations that must redden this test: Expand ignores onTapMermaid;
        // body tap double-fires or fires when onTapMermaid is null; Copy
        // trims source or triggers onTapMermaid; mouse body click sets
        // touch-revealed controls and leaves the global pointer route active.
        final SemanticsHandle semHandle = tester.ensureSemantics();
        try {
          String? copiedClipboardText;
          tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
            SystemChannels.platform,
            (MethodCall call) async {
              if (call.method == 'Clipboard.setData') {
                final Map<Object?, Object?>? args =
                    call.arguments as Map<Object?, Object?>?;
                copiedClipboardText = args?['text'] as String?;
              }
              return null;
            },
          );
          addTearDown(() {
            tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
              SystemChannels.platform,
              null,
            );
          });

          final List<MarkdownMermaidDiagram> tapped =
              <MarkdownMermaidDiagram>[];
          await tester.pumpWidget(
            MaterialApp(
              home: Scaffold(
                body: SizedBox(
                  width: 600.0,
                  height: 400.0,
                  child: MarkdownView(
                    '```mermaid\nflowchart LR\n  HoverA --> HoverB\n```',
                    selectable: true,
                    delegates: MarkdownBuilderDelegates(
                      onTapMermaid: (
                        BuildContext ctx,
                        MarkdownMermaidDiagram d,
                      ) => tapped.add(d),
                    ),
                  ),
                ),
              ),
            ),
          );
          await tester.pumpAndSettle();

          expect(find.bySemanticsLabel('Expand diagram'), findsNothing);
          expect(find.bySemanticsLabel('Copy Mermaid source'), findsNothing);
          expect(find.bySemanticsLabel('Copied'), findsNothing);

          final TestGesture mouse = await tester.createGesture(
            kind: PointerDeviceKind.mouse,
            pointer: 1,
          );
          addTearDown(mouse.removePointer);
          await mouse.addPointer(location: Offset.zero);
          await tester.pump();

          final Offset diagramCenter = tester.getCenter(
            find.byType(BuiltInMermaidDiagram),
          );
          await mouse.moveTo(diagramCenter);
          await tester.pump();

          expect(
            RendererBinding.instance.mouseTracker.debugDeviceActiveCursor(1),
            SystemMouseCursors.zoomIn,
          );
          expect(find.bySemanticsLabel('Expand diagram'), findsOneWidget);
          expect(find.bySemanticsLabel('Copy Mermaid source'), findsOneWidget);

          // Hovering and tapping Copy copies raw Mermaid source, toggles
          // Copied, and MUST NOT invoke onTapMermaid.
          final Offset copyCenter = tester.getCenter(
            find.bySemanticsLabel('Copy Mermaid source'),
          );
          await mouse.moveTo(copyCenter);
          await tester.pump();
          expect(
            RendererBinding.instance.mouseTracker.debugDeviceActiveCursor(1),
            SystemMouseCursors.click,
          );

          await tester.tap(find.bySemanticsLabel('Copy Mermaid source'));
          await tester.pump();
          expect(tapped, isEmpty);
          expect(copiedClipboardText, 'flowchart LR\n  HoverA --> HoverB\n');
          expect(find.bySemanticsLabel('Copied'), findsOneWidget);

          // Hovering and tapping Expand invokes onTapMermaid exactly once
          // without pushing a route.
          final Offset expandCenter = tester.getCenter(
            find.bySemanticsLabel('Expand diagram'),
          );
          await mouse.moveTo(expandCenter);
          await tester.pump();
          expect(
            RendererBinding.instance.mouseTracker.debugDeviceActiveCursor(1),
            SystemMouseCursors.click,
          );

          await tester.tap(find.bySemanticsLabel('Expand diagram'));
          await tester.pump();
          expect(tapped, hasLength(1));
          expect(tapped.single.code, 'flowchart LR\n  HoverA --> HoverB');
          expect(
            Navigator.of(tester.element(find.byType(BuiltInMermaidDiagram)))
                .canPop(),
            isFalse,
          );

          // Tapping the diagram body at fit invokes onTapMermaid once.
          final Rect diagramRect = tester.getRect(
            find.byType(BuiltInMermaidDiagram),
          );
          await tester.tapAt(
            Offset(diagramRect.left + 40.0, diagramRect.center.dy),
          );
          await tester.pump();
          expect(tapped, hasLength(2));

          // Copied label resets back to Copy Mermaid source after 1.5s, and
          // leaving hides overlay.
          await tester.pump(const Duration(milliseconds: 1500));
          expect(find.bySemanticsLabel('Copy Mermaid source'), findsOneWidget);

          await mouse.moveTo(const Offset(599.0, 399.0));
          await tester.pump();
          expect(find.bySemanticsLabel('Expand diagram'), findsNothing);
          expect(find.bySemanticsLabel('Copy Mermaid source'), findsNothing);

          // With onTapMermaid null, a mouse body click does nothing and leaves
          // no global pointer route or sticky controls once the pointer leaves.
          await tester.pumpWidget(
            const MaterialApp(
              home: Scaffold(
                body: SizedBox(
                  width: 600.0,
                  height: 400.0,
                  child: MarkdownView(
                    '```mermaid\nflowchart LR\n  HoverA --> HoverB\n```',
                    selectable: true,
                  ),
                ),
              ),
            ),
          );
          await tester.pumpAndSettle();
          final Offset nullCallbackCenter = tester.getCenter(
            find.byType(BuiltInMermaidDiagram),
          );
          await mouse.down(nullCallbackCenter);
          await mouse.up();
          await tester.pump();
          expect(
            debugDiagramHasGlobalPointerRoute(
              tester.state(find.byType(BuiltInMermaidDiagram)),
            ),
            isFalse,
          );
          expect(find.bySemanticsLabel('Copy Mermaid source'), findsOneWidget);
          expect(
            Navigator.of(tester.element(find.byType(BuiltInMermaidDiagram)))
                .canPop(),
            isFalse,
          );
          await mouse.moveTo(const Offset(599.0, 399.0));
          await tester.pump();
          expect(find.bySemanticsLabel('Copy Mermaid source'), findsNothing);
          expect(tester.takeException(), isNull);
        } finally {
          semHandle.dispose();
        }
      },
    );

    testWidgets(
      'diagramViewer: false with onTapMermaid == null renders static card without hover controls, Focus, or viewer semantics',
      (WidgetTester tester) async {
        // Mutation that must redden this test: ignore diagramViewer: false and
        // mount hover controls, Focus, or zoom semantics.
        final SemanticsHandle semHandle = tester.ensureSemantics();
        try {
          await tester.pumpWidget(
            const MaterialApp(
              home: Scaffold(
                body: SizedBox(
                  width: 600.0,
                  height: 400.0,
                  child: MarkdownView(
                    '```mermaid\nflowchart LR\n  StaticA --> StaticB\n```',
                    renderOptions: MarkdownRenderOptions(diagramViewer: false),
                  ),
                ),
              ),
            ),
          );
          await tester.pumpAndSettle();

          final TestGesture mouse = await tester.createGesture(
            kind: PointerDeviceKind.mouse,
            pointer: 1,
          );
          addTearDown(mouse.removePointer);
          await mouse.addPointer(location: Offset.zero);
          await tester.pump();

          await mouse.moveTo(
            tester.getCenter(find.byType(BuiltInMermaidDiagram)),
          );
          await tester.pump();

          expect(find.bySemanticsLabel('Expand diagram'), findsNothing);
          expect(find.bySemanticsLabel('Copy Mermaid source'), findsNothing);
          expect(
            find.descendant(
              of: find.byType(BuiltInMermaidDiagram),
              matching: find.byType(Focus),
            ),
            findsNothing,
          );
          expect(
            RendererBinding.instance.mouseTracker.debugDeviceActiveCursor(1),
            isNot(SystemMouseCursors.zoomIn),
          );

          final SemanticsNode semNode = tester.getSemantics(
            find.descendant(
              of: find.byType(BuiltInMermaidDiagram),
              matching: find.byType(Semantics),
            ),
          );
          final SemanticsData semData = semNode.getSemanticsData();
          expect(semData.label, isNotEmpty);
          expect(semData.value, isEmpty);
          expect(semData.customSemanticsActionIds ?? const <int>[], isEmpty);
          expect(semData.flagsCollection.isFocused, Tristate.none);

          await tester.tap(find.byType(BuiltInMermaidDiagram));
          await tester.pump();
          expect(tester.takeException(), isNull);
        } finally {
          semHandle.dispose();
        }
      },
    );

    testWidgets(
      'raw HTML <pre><code class="language-mermaid"> renders as code under GitHub presets because class is stripped',
      (WidgetTester tester) async {
        // Mutation that must redden this test: extract language from the
        // stripped class attribute on raw HTML code under GitHub presets,
        // mounting VectorGraphic instead of a code block.
        const String rawHtmlMermaid =
            '<pre><code class="language-mermaid">graph LR; A-->B</code></pre>';
        for (final MarkdownOptions options in <MarkdownOptions>[
          MarkdownOptions.github(),
          MarkdownOptions.githubComment(),
        ]) {
          await tester.pumpWidget(
            MaterialApp(
              home: Scaffold(
                body: SizedBox(
                  width: 600.0,
                  height: 400.0,
                  child: MarkdownView(rawHtmlMermaid, options: options),
                ),
              ),
            ),
          );
          await tester.pumpAndSettle();

          expect(find.byType(VectorGraphic), findsNothing);
          expect(find.byType(BuiltInMermaidDiagram), findsNothing);
          expect(find.text('graph LR; A-->B'), findsOneWidget);
        }
      },
    );
  });

  group('Delegates, overrides, and Light/Dark theme caching', () {
    testWidgets(
      'enableBuiltInMath: false and enableBuiltInMermaid: false restore raw fallbacks',
      (WidgetTester tester) async {
        await tester.runAsync(MarkdownBuiltInRenderers.warmUp);

        await tester.pumpWidget(
          const MaterialApp(
            home: Scaffold(
              body: MarkdownView(
                r'Inline $x^2$'
                '\n\n'
                r'$$y = z$$'
                '\n\n'
                '```mermaid\nflowchart LR\n  A --> B\n```',
                options: MarkdownOptions(math: true),
                delegates: MarkdownBuilderDelegates(
                  enableBuiltInMath: false,
                  enableBuiltInMermaid: false,
                ),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();

        expect(find.byType(TexMath), findsNothing);
        expect(find.byType(VectorGraphic), findsNothing);
        expect(find.text('x^2'), findsOneWidget);
        expect(find.text('y = z'), findsOneWidget);
        expect(find.text('mermaid'), findsOneWidget);
        expect(find.text('Copy'), findsOneWidget);
      },
    );

    testWidgets(
      'custom mathInlineBuilder, mathBlockBuilder, and diagramBuilder override built-in renderers',
      (WidgetTester tester) async {
        await tester.runAsync(MarkdownBuiltInRenderers.warmUp);

        await tester.pumpWidget(
          MaterialApp(
            home: Scaffold(
              body: MarkdownView(
                r'Inline $a$'
                '\n\n'
                r'$$b$$'
                '\n\n'
                '```mermaid\nflowchart LR\n  A --> B\n```',
                options: const MarkdownOptions(math: true),
                delegates: MarkdownBuilderDelegates(
                  mathInlineBuilder: (
                    BuildContext context,
                    MathInlineNode node,
                    TextStyle style,
                    GestureRecognizer? linkRecognizer,
                  ) => TextSpan(text: '[CUSTOM-IN:${node.latex}]'),
                  mathBlockBuilder: (
                    BuildContext context,
                    MathBlockNode node,
                  ) => Text('[CUSTOM-BLK:${node.latex.trim()}]'),
                  diagramBuilder: (BuildContext context, CodeBlockNode node) =>
                      Text('[CUSTOM-DIAG:${node.language}]'),
                ),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();

        expect(find.byType(TexMath), findsNothing);
        expect(find.byType(VectorGraphic), findsNothing);
        expect(find.textContaining('[CUSTOM-IN:a]'), findsOneWidget);
        expect(find.text('[CUSTOM-BLK:b]'), findsOneWidget);
        expect(find.text('[CUSTOM-DIAG:mermaid]'), findsOneWidget);
      },
    );

    testWidgets(
      'Light/Dark theme toggle keeps parseCount == 1 and reuses cached math DisplayLists and Mermaid renders',
      (WidgetTester tester) async {
        await tester.runAsync(MarkdownBuiltInRenderers.warmUp);
        final MarkdownController controller = MarkdownController();
        addTearDown(controller.dispose);

        bool isDark = false;
        late StateSetter rebuildHost;

        await tester.pumpWidget(
          StatefulBuilder(
            builder: (BuildContext context, StateSetter setState) {
              rebuildHost = setState;
              return MaterialApp(
                home: Scaffold(
                  body: MarkdownTheme(
                    data: isDark
                        ? const MarkdownThemeData.dark()
                        : const MarkdownThemeData.light(),
                    child: MarkdownView(
                      r'Inline $x^2 + y^2$'
                      '\n\n'
                      r'$$\int_0^1 x\,dx$$'
                      '\n\n'
                      '```mermaid\nflowchart LR\n  L --> R\n```',
                      options: const MarkdownOptions(math: true),
                      controller: controller,
                    ),
                  ),
                ),
              );
            },
          ),
        );
        await tester.pumpAndSettle();

        expect(controller.parseCount, 1);
        expect(MarkdownBuiltInRenderers.mathLayoutCount, 2);
        expect(MarkdownBuiltInRenderers.mermaidRenderCount, 1);

        final TexMathThemeData lightMathTheme = TexMathTheme.of(
          tester.element(find.byType(TexMath).first),
        );
        expect(
          lightMathTheme.foreground,
          const MarkdownThemeData.light().foreground,
        );

        // Toggle to dark: zero re-parses, zero math relayouts, dark Mermaid rendered once.
        rebuildHost(() => isDark = true);
        await tester.pumpAndSettle();

        expect(controller.parseCount, 1);
        expect(MarkdownBuiltInRenderers.mathLayoutCount, 2);
        expect(MarkdownBuiltInRenderers.mathCacheHitCount, 2);
        expect(MarkdownBuiltInRenderers.mermaidRenderCount, 2);

        final TexMathThemeData darkMathTheme = TexMathTheme.of(
          tester.element(find.byType(TexMath).first),
        );
        expect(
          darkMathTheme.foreground,
          const MarkdownThemeData.dark().foreground,
        );

        // Toggle back to light: zero re-parses, zero math relayouts, AND Mermaid cache hit!
        rebuildHost(() => isDark = false);
        await tester.pumpAndSettle();

        expect(controller.parseCount, 1);
        expect(MarkdownBuiltInRenderers.mathLayoutCount, 2);
        expect(MarkdownBuiltInRenderers.mathCacheHitCount, 4);
        expect(MarkdownBuiltInRenderers.mermaidRenderCount, 2);
        expect(MarkdownBuiltInRenderers.mermaidCacheHitCount, 1);
      },
    );
  });

  group('Mermaid palette over the page colour', () {
    test('the diagram card composites the code background over '
        'pageBackground', () {
      const Color page = Color(0xFF203040);
      const Color translucentCode = Color(0x80C2185B);
      final List<MarkdownThemeData> themes = <MarkdownThemeData>[
        const MarkdownThemeData.light().copyWith(
          codeBackground: translucentCode,
        ),
        const MarkdownThemeData.dark().copyWith(
          codeBackground: translucentCode,
        ),
        MarkdownThemeData.fromColorScheme(
          ColorScheme.fromSeed(seedColor: const Color(0xFF6750A4)),
        ),
      ];
      for (final MarkdownThemeData theme in themes) {
        expect(theme.codeBackground.a, lessThan(1.0));
        final DerivedMermaidTheme derived = deriveMermaidTheme(
          theme.copyWith(pageBackground: page),
        );
        final Color card = Color.alphaBlend(theme.codeBackground, page);
        expect(derived.cardBackground, card);
        expect(derived.palette.bg, _hexRgb(card));
      }

      final ColorScheme scheme = ColorScheme.fromSeed(
        seedColor: const Color(0xFF6750A4),
        brightness: Brightness.dark,
      );
      final MarkdownThemeData fromScheme = MarkdownThemeData.fromColorScheme(
        scheme,
      );
      expect(
        deriveMermaidTheme(fromScheme).cardBackground,
        Color.alphaBlend(fromScheme.codeBackground, scheme.surface),
      );
    });

    test('the built-in light and dark palettes keep their colours', () {
      final Map<String, (MarkdownThemeData, List<String>)> snapshots =
          <String, (MarkdownThemeData, List<String>)>{
            'light()': (
              const MarkdownThemeData.light(),
              <String>[
                '#f1f5f9', // bg
                '#0f172a', // fg
                '#0f172a', // fgOnLight
                '#f8fafc', // fgOnDark
                '#475569', // muted
                '#192235', // line
                '#fbfcfd', // surface
                '#ecf0f6', // surfaceAlt
                '#9ca6b3', // border
                '#0284c7', // accent
                '#e3e8ed', // code
                '#cf222e', // critical
                '#0284c7', '#1a7f37', '#8250df', '#9a6700', // colors
                '#cf222e', '#0969da', '#4c78a8', '#b279a2',
              ],
            ),
            'dark()': (
              const MarkdownThemeData.dark(),
              <String>[
                '#1e293b', // bg
                '#e2e8f0', // fg
                '#0f172a', // fgOnLight
                '#e2e8f0', // fgOnDark
                '#94a3b8', // muted
                '#d4dce6', // line
                '#273447', // surface
                '#303d50', // surfaceAlt
                '#5a687d', // border
                '#38bdf8', // accent
                '#2c3647', // code
                '#ff7b72', // critical
                '#38bdf8', '#56d364', '#d2a8ff', '#e3b341', // colors
                '#ff7b72', '#79c0ff', '#72b7b2', '#f5c2e7',
              ],
            ),
          };
      for (final MapEntry<String, (MarkdownThemeData, List<String>)> entry
          in snapshots.entries) {
        final (MarkdownThemeData theme, List<String> expected) = entry.value;
        final PelePalette palette = deriveMermaidTheme(theme).palette;
        expect(
          <String?>[
            palette.bg,
            palette.fg,
            palette.fgOnLight,
            palette.fgOnDark,
            palette.muted,
            palette.line,
            palette.surface,
            palette.surfaceAlt,
            palette.border,
            palette.accent,
            palette.code,
            palette.critical,
            ...palette.colors,
          ],
          expected,
          reason: entry.key,
        );
      }
    });
  });

  group('Streaming settled-prefix & memoization optimization', () {
    testWidgets(
      'settled prefix blocks do not rebuild across active tail token appends',
      (WidgetTester tester) async {
        final StreamingMarkdownController stream = StreamingMarkdownController(
          options: const MarkdownOptions(),
        );
        final MarkdownController viewController = MarkdownController();
        addTearDown(stream.dispose);
        addTearDown(viewController.dispose);

        int settledCodeBlockBuilds = 0;

        await tester.pumpWidget(
          MaterialApp(
            home: Scaffold(
              body: SizedBox(
                width: 600.0,
                height: 500.0,
                child: MarkdownView.streaming(
                  controller: stream,
                  markdownController: viewController,
                  padding: const EdgeInsets.all(16.0),
                  delegates: MarkdownBuilderDelegates(
                    codeBlockBuilder:
                        (BuildContext context, CodeBlockNode node) {
                          if (node.language == 'dart') {
                            settledCodeBlockBuilds++;
                          }
                          return Text('CODE:${node.literal.trim()}');
                        },
                  ),
                ),
              ),
            ),
          ),
        );

        stream.append(
          '# Settled Heading\n\n'
          'Settled paragraph body.\n\n'
          '```dart\nfinal int v = 1;\n```\n\n'
          'Tail ',
        );
        await tester.pump();

        expect(stream.settledPrefixBlockCount, greaterThanOrEqualTo(3));
        expect(settledCodeBlockBuilds, 1);
        expect(find.text('Settled paragraph body.'), findsOneWidget);
        expect(find.text('Tail'), findsOneWidget);

        // Capture exact widget and render object instances of the settled paragraph.
        final Widget settledParagraphBefore = tester.widget(
          find.byWidgetPredicate(
            (Widget w) =>
                w is Text &&
                w.textSpan?.toPlainText() == 'Settled paragraph body.',
          ),
        );
        final RenderObject settledRenderBefore = tester.renderObject(
          find.text('Settled paragraph body.'),
        );

        // Append multiple token chunks to the active tail paragraph.
        for (final String token in <String>[
          'token1 ',
          'token2 ',
          'token3 ',
          'token4 ',
          'token5.',
        ]) {
          stream.append(token);
          await tester.pump();
        }

        // Settled blocks MUST NOT have rebuilt across any of the 5 tail updates!
        expect(settledCodeBlockBuilds, 1);
        final Widget settledParagraphAfter = tester.widget(
          find.byWidgetPredicate(
            (Widget w) =>
                w is Text &&
                w.textSpan?.toPlainText() == 'Settled paragraph body.',
          ),
        );
        final RenderObject settledRenderAfter = tester.renderObject(
          find.text('Settled paragraph body.'),
        );
        expect(
          identical(settledParagraphBefore, settledParagraphAfter),
          isTrue,
        );
        expect(identical(settledRenderBefore, settledRenderAfter), isTrue);
        expect(
          find.text('Tail token1 token2 token3 token4 token5.'),
          findsOneWidget,
        );

        // Anchor navigation still works across settled and tail slivers.
        expect(
          await viewController.scrollToAnchor(
            'settled-heading',
            duration: Duration.zero,
          ),
          isTrue,
        );

        stream.finish();
        await tester.pumpAndSettle();
        expect(settledCodeBlockBuilds, 1);
      },
    );
  });

  group('Visual parity regressions (#301)', () {
    testWidgets(
      'inline TexMath inside GFM table cells reports true intrinsic width and does not overflow column borders',
      (WidgetTester tester) async {
        await tester.runAsync(MarkdownBuiltInRenderers.warmUp);

        await tester.pumpWidget(
          const MaterialApp(
            home: Scaffold(
              body: SizedBox(
                width: 900.0,
                height: 600.0,
                child: MarkdownView('''
| Col | Formula | Next |
| :--- | :--- | :--- |
| Short | \$\\int_{-\\infty}^{\\infty} e^{-x^2}\\,dx = \\sqrt{\\pi}\$ | Value |
| Wide | \$a_1 + a_2 + a_3 + a_4 + a_5 + a_6 + a_7 + a_8 + a_9 + a_{10} + a_{11} + a_{12} + a_{13} + a_{14} + a_{15} + a_{16} + a_{17} + a_{18}\$ | End |
'''),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();

        final Finder mathFinder = find.byType(TexMath);
        expect(mathFinder, findsNWidgets(2));

        final RenderMarkdownTable tableRender = tester
            .renderObject<RenderMarkdownTable>(find.byType(MarkdownTable));
        final Rect firstMathRect = tester.getRect(mathFinder.at(0));
        final Rect secondMathRect = tester.getRect(mathFinder.at(1));
        final Rect nextHeaderRect = tester.getRect(find.text('Next'));
        final Rect valueCellRect = tester.getRect(find.text('Value'));

        // Intrinsic width ensures the column expands beyond the narrow "Formula"
        // header (~60px) and stays completely left of the "Next" column.
        expect(firstMathRect.width, greaterThan(80.0));
        expect(firstMathRect.right, lessThanOrEqualTo(nextHeaderRect.left));
        expect(firstMathRect.right, lessThanOrEqualTo(valueCellRect.left));

        // Automatic column layout gives the wide formula its full intrinsic
        // width within the 900px view while keeping it inside its column
        // boundary and left of the "Next" column.
        expect(secondMathRect.width, greaterThan(420.0));
        expect(
          secondMathRect.width,
          lessThanOrEqualTo(tableRender.debugColumnWidths[1]),
        );
        expect(secondMathRect.right, lessThanOrEqualTo(nextHeaderRect.left));
        expect(tableRender.size.width, lessThanOrEqualTo(900.0));
        expect(tester.takeException(), isNull);
      },
    );

    testWidgets(
      'HTML block fallback decodes entities and inline <code> tags render with monospace code styling',
      (WidgetTester tester) async {
        await tester.pumpWidget(
          const MaterialApp(
            home: Scaffold(
              body: MarkdownView(
                '<div>Tom &amp; Jerry &lt;tag&gt; &mdash; &#39;ok&#39;</div>\n\n'
                'Inline <code>myWidget()</code> tag.',
                scrollable: false,
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();

        expect(find.text("Tom & Jerry <tag> \u2014 'ok'"), findsOneWidget);

        final Text inlinePara = tester.widget<Text>(
          find.byWidgetPredicate(
            (Widget w) =>
                w is Text &&
                w.textSpan != null &&
                w.textSpan!.toPlainText().contains('myWidget()'),
          ),
        );
        TextStyle? codeStyle;
        inlinePara.textSpan!.visitChildren((InlineSpan span) {
          if (span is TextSpan && span.text == 'myWidget()') {
            codeStyle = span.style;
            return false;
          }
          return true;
        });
        final MarkdownThemeData resolvedTheme = MarkdownTheme.of(
          tester.element(find.bySubtype<Text>().first),
        );
        expect(codeStyle, isNotNull);
        expect(codeStyle!.fontFamily, resolvedTheme.effectiveCodeFontFamily);
        expect(codeStyle!.backgroundColor, resolvedTheme.codeBackground);
      },
    );
  });

  group('Dual entry+byte LRU cache budgets', () {
    test('exposes default capacities, validation, and resetCacheDefaults', () {
      addTearDown(MarkdownBuiltInRenderers.resetCacheDefaults);

      expect(MarkdownBuiltInRenderers.mathMaxEntries, 1024);
      expect(MarkdownBuiltInRenderers.mathMaxBytes, 8 * 1024 * 1024);
      expect(MarkdownBuiltInRenderers.mermaidMaxEntries, 128);
      expect(MarkdownBuiltInRenderers.mermaidMaxBytes, 16 * 1024 * 1024);
      expect(MarkdownBuiltInRenderers.mathCacheBytes, 0);
      expect(MarkdownBuiltInRenderers.mermaidCacheBytes, 0);

      MarkdownBuiltInRenderers.configureCaches(
        mathMaxEntries: 42,
        mathMaxBytes: 16384,
        mermaidMaxEntries: 12,
        mermaidMaxBytes: 65536,
      );
      expect(MarkdownBuiltInRenderers.mathMaxEntries, 42);
      expect(MarkdownBuiltInRenderers.mathMaxBytes, 16384);
      expect(MarkdownBuiltInRenderers.mermaidMaxEntries, 12);
      expect(MarkdownBuiltInRenderers.mermaidMaxBytes, 65536);

      // Zero / negative values throw RangeError without mutating existing bounds.
      expect(
        () => MarkdownBuiltInRenderers.configureCaches(mathMaxEntries: 0),
        throwsRangeError,
      );
      expect(
        () => MarkdownBuiltInRenderers.configureCaches(mathMaxBytes: -1),
        throwsRangeError,
      );
      expect(
        () => MarkdownBuiltInRenderers.configureCaches(mermaidMaxEntries: 0),
        throwsRangeError,
      );
      expect(
        () => MarkdownBuiltInRenderers.configureCaches(mermaidMaxBytes: -128),
        throwsRangeError,
      );
      expect(MarkdownBuiltInRenderers.mathMaxEntries, 42);
      expect(MarkdownBuiltInRenderers.mathMaxBytes, 16384);
      expect(MarkdownBuiltInRenderers.mermaidMaxEntries, 12);
      expect(MarkdownBuiltInRenderers.mermaidMaxBytes, 65536);

      MarkdownBuiltInRenderers.resetCacheDefaults();
      expect(MarkdownBuiltInRenderers.mathMaxEntries, 1024);
      expect(MarkdownBuiltInRenderers.mathMaxBytes, 8 * 1024 * 1024);
      expect(MarkdownBuiltInRenderers.mermaidMaxEntries, 128);
      expect(MarkdownBuiltInRenderers.mermaidMaxBytes, 16 * 1024 * 1024);
    });

    testWidgets(
      'math cache enforces entry cap, LRU hit promotion, byte cap, and clean byte accounting',
      (WidgetTester tester) async {
        addTearDown(MarkdownBuiltInRenderers.resetCacheDefaults);
        await MarkdownBuiltInRenderers.warmUp();

        Future<void> renderMarkdown(String source) async {
          await tester.pumpWidget(
            MaterialApp(
              home: Scaffold(body: MarkdownView(source, scrollable: false)),
            ),
          );
          await tester.pump();
        }

        // Entry-count LRU eviction & hit promotion.
        MarkdownBuiltInRenderers.configureCaches(
          mathMaxEntries: 2,
          mathMaxBytes: 4 * 1024 * 1024,
        );
        await renderMarkdown(r'$a$ and $b$');
        expect(MarkdownBuiltInRenderers.mathCacheLength, 2);
        expect(MarkdownBuiltInRenderers.mathLayoutCount, 2);
        final int twoEntryBytes = MarkdownBuiltInRenderers.mathCacheBytes;
        expect(twoEntryBytes, greaterThan(0));

        // Promote $a$ by accessing it again (hit).
        await renderMarkdown(r'$a$');
        expect(MarkdownBuiltInRenderers.mathCacheHitCount, 1);
        expect(MarkdownBuiltInRenderers.mathCacheBytes, twoEntryBytes);

        // Insert $c$ -> $b$ (oldest unused) must be evicted while $a$ stays hot.
        await renderMarkdown(r'$c$');
        expect(MarkdownBuiltInRenderers.mathCacheLength, 2);
        expect(MarkdownBuiltInRenderers.mathLayoutCount, 3);
        expect(MarkdownBuiltInRenderers.mathCacheBytes, greaterThan(0));
        expect(
          MarkdownBuiltInRenderers.mathCacheBytes,
          lessThanOrEqualTo(MarkdownBuiltInRenderers.mathMaxBytes),
        );

        await renderMarkdown(r'$a$');
        expect(MarkdownBuiltInRenderers.mathCacheHitCount, 2);
        expect(MarkdownBuiltInRenderers.mathLayoutCount, 3);

        // Inserting $b$ again is a miss because it was evicted.
        await renderMarkdown(r'$b$');
        expect(MarkdownBuiltInRenderers.mathLayoutCount, 4);

        // Runtime shrink by entry count evicts LRU entries immediately.
        MarkdownBuiltInRenderers.configureCaches(mathMaxEntries: 1);
        expect(MarkdownBuiltInRenderers.mathCacheLength, 1);
        final int oneEntryBytes = MarkdownBuiltInRenderers.mathCacheBytes;
        expect(oneEntryBytes, greaterThan(0));

        // Byte-budget eviction under generous entry limit (100 entries).
        MarkdownBuiltInRenderers.clearCaches();
        MarkdownBuiltInRenderers.configureCaches(
          mathMaxEntries: 100,
          mathMaxBytes: 4 * 1024 * 1024,
        );
        await renderMarkdown(r'$$\frac{x_1 + x_2}{y_1 + y_2}$$');
        final int bytesExpr1 = MarkdownBuiltInRenderers.mathCacheBytes;
        await renderMarkdown(r'$$\sqrt{a^2 + b^2 + c^2}$$');
        final int bytesBoth = MarkdownBuiltInRenderers.mathCacheBytes;
        final int bytesExpr2 = bytesBoth - bytesExpr1;
        expect(bytesExpr1, greaterThan(0));
        expect(bytesExpr2, greaterThan(0));

        // Re-render expr 1 so expr 1 becomes most recently used and expr 2 oldest.
        await renderMarkdown(r'$$\frac{x_1 + x_2}{y_1 + y_2}$$');
        expect(MarkdownBuiltInRenderers.mathCacheHitCount, 1);

        // Shrink byte budget below two entries -> evicts expr 2, retains expr 1.
        final int tightMathBudget = bytesExpr1 + bytesExpr2 - 1;
        MarkdownBuiltInRenderers.configureCaches(mathMaxBytes: tightMathBudget);
        expect(MarkdownBuiltInRenderers.mathCacheLength, 1);
        expect(MarkdownBuiltInRenderers.mathCacheBytes, bytesExpr1);

        // Error entry byte accounting & eviction on tight byte cap.
        await renderMarkdown(r'$\invalidunknowncommand$');
        expect(
          MarkdownBuiltInRenderers.mathCacheBytes,
          lessThanOrEqualTo(tightMathBudget),
        );

        // Oversized entry exceeding maxBytes must not be inserted or breach budget.
        MarkdownBuiltInRenderers.configureCaches(mathMaxBytes: 1);
        expect(MarkdownBuiltInRenderers.mathCacheLength, 0);
        expect(MarkdownBuiltInRenderers.mathCacheBytes, 0);
        await renderMarkdown(r'$$a + b + c$$');
        expect(MarkdownBuiltInRenderers.mathCacheLength, 0);
        expect(MarkdownBuiltInRenderers.mathCacheBytes, 0);

        MarkdownBuiltInRenderers.clearCaches();
        expect(MarkdownBuiltInRenderers.mathCacheBytes, 0);
        expect(MarkdownBuiltInRenderers.mathCacheLength, 0);
      },
    );

    testWidgets(
      'mermaid cache enforces entry cap, LRU hit promotion, byte cap, and clean byte accounting',
      (WidgetTester tester) async {
        addTearDown(MarkdownBuiltInRenderers.resetCacheDefaults);
        await MarkdownBuiltInRenderers.warmUp();

        Future<void> renderDiagram(String source) async {
          await tester.pumpWidget(
            MaterialApp(
              home: Scaffold(body: MarkdownView(source, scrollable: false)),
            ),
          );
          await tester.pumpAndSettle();
        }

        // Entry-count LRU eviction & hit promotion.
        MarkdownBuiltInRenderers.configureCaches(
          mermaidMaxEntries: 2,
          mermaidMaxBytes: 16 * 1024 * 1024,
        );
        await renderDiagram('```mermaid\nflowchart LR\n  A --> B\n```');
        final int diagram1Bytes = MarkdownBuiltInRenderers.mermaidCacheBytes;
        expect(MarkdownBuiltInRenderers.mermaidCacheLength, 1);
        expect(MarkdownBuiltInRenderers.mermaidRenderCount, 1);
        expect(diagram1Bytes, greaterThan(128));

        await renderDiagram('```mermaid\nflowchart LR\n  C --> D\n```');
        final int twoDiagramBytes = MarkdownBuiltInRenderers.mermaidCacheBytes;
        final int diagram2Bytes = twoDiagramBytes - diagram1Bytes;
        expect(MarkdownBuiltInRenderers.mermaidCacheLength, 2);
        expect(MarkdownBuiltInRenderers.mermaidRenderCount, 2);
        expect(diagram2Bytes, greaterThan(128));

        // Promote diagram 1 via cache hit.
        await renderDiagram('```mermaid\nflowchart LR\n  A --> B\n```');
        expect(MarkdownBuiltInRenderers.mermaidCacheHitCount, greaterThan(0));
        expect(MarkdownBuiltInRenderers.mermaidCacheBytes, twoDiagramBytes);

        // Insert diagram 3 -> evicts diagram 2 (LRU), keeps diagram 1.
        await renderDiagram('```mermaid\nflowchart LR\n  E --> F\n```');
        expect(MarkdownBuiltInRenderers.mermaidCacheLength, 2);
        expect(MarkdownBuiltInRenderers.mermaidRenderCount, 3);
        final int bytesWith1And3 = MarkdownBuiltInRenderers.mermaidCacheBytes;
        final int diagram3Bytes = bytesWith1And3 - diagram1Bytes;
        expect(diagram3Bytes, greaterThan(128));

        final int rendersBeforeHit =
            MarkdownBuiltInRenderers.mermaidRenderCount;
        await renderDiagram('```mermaid\nflowchart LR\n  A --> B\n```');
        expect(MarkdownBuiltInRenderers.mermaidRenderCount, rendersBeforeHit);

        // Shrink byte budget below sum of retained entries -> evicts diagram 3 (LRU).
        MarkdownBuiltInRenderers.configureCaches(
          mermaidMaxEntries: 64,
          mermaidMaxBytes: diagram1Bytes + diagram3Bytes - 1,
        );
        expect(MarkdownBuiltInRenderers.mermaidCacheLength, 1);
        expect(MarkdownBuiltInRenderers.mermaidCacheBytes, diagram1Bytes);

        // Oversized entry exceeding maxBytes must not be inserted or breach budget.
        MarkdownBuiltInRenderers.configureCaches(mermaidMaxBytes: 32);
        expect(MarkdownBuiltInRenderers.mermaidCacheLength, 0);
        expect(MarkdownBuiltInRenderers.mermaidCacheBytes, 0);
        await renderDiagram('```mermaid\nflowchart LR\n  G --> H\n```');
        expect(MarkdownBuiltInRenderers.mermaidCacheLength, 0);
        expect(MarkdownBuiltInRenderers.mermaidCacheBytes, 0);

        // Invalid Mermaid diagram failure entry accounts non-zero bytes and clears cleanly.
        MarkdownBuiltInRenderers.resetCacheDefaults();
        await renderDiagram('```mermaid\ninvalid syntax @@@\n```');
        expect(MarkdownBuiltInRenderers.mermaidCacheLength, 1);
        expect(MarkdownBuiltInRenderers.mermaidCacheBytes, greaterThan(128));

        MarkdownBuiltInRenderers.clearCaches();
        expect(MarkdownBuiltInRenderers.mermaidCacheLength, 0);
        expect(MarkdownBuiltInRenderers.mermaidCacheBytes, 0);
      },
    );

    testWidgets(
      'BuiltInMermaidCache.currentBytes accounts for propagated svg bytes across sync and persistent worker paths',
      (WidgetTester tester) async {
        addTearDown(() async {
          MarkdownBuiltInRenderers.debugForceAsyncMermaidInTests = false;
          MarkdownBuiltInRenderers.resetCacheDefaults();
          MarkdownBuiltInRenderers.clearCaches();
          await MarkdownBuiltInRenderers.dispose();
        });

        const String source = 'flowchart LR\n  SvgByteA --> SvgByteB';
        final DerivedMermaidTheme theme = deriveMermaidTheme(
          const MarkdownThemeData.light(),
        );

        final BuiltInMermaidResult syncResult = BuiltInMermaidCache.instance
            .renderSync(source, theme);
        expect(syncResult, isA<BuiltInMermaidSuccess>());
        final BuiltInMermaidSuccess syncOk =
            syncResult as BuiltInMermaidSuccess;
        expect(syncOk.svg, contains('<svg'));

        final int expectedBytes =
            syncOk.compiledBytes.lengthInBytes +
            syncOk.svg.length * 2 +
            syncOk.semanticsLabel.length * 2 +
            source.trim().length * 2 +
            128;
        expect(BuiltInMermaidCache.instance.currentBytes, expectedBytes);
        expect(
          BuiltInMermaidCache.instance.currentBytes,
          greaterThan(syncOk.compiledBytes.lengthInBytes + syncOk.svg.length),
        );

        // Verify persistent isolate path produces the same SVG & byte accounting.
        MarkdownBuiltInRenderers.clearCaches();
        MarkdownBuiltInRenderers.debugForceAsyncMermaidInTests = true;
        await tester.runAsync(() async {
          final BuiltInMermaidResult asyncResult = await BuiltInMermaidCache
              .instance
              .render(source, theme);
          expect(asyncResult, isA<BuiltInMermaidSuccess>());
          final BuiltInMermaidSuccess asyncOk =
              asyncResult as BuiltInMermaidSuccess;
          expect(asyncOk.svg, equals(syncOk.svg));
          expect(BuiltInMermaidCache.instance.currentBytes, expectedBytes);
        });
      },
    );
  });

  group('Persistent Mermaid worker isolate', () {
    void enableAsyncWorkerWithCleanup() {
      MarkdownBuiltInRenderers.usePersistentMermaidIsolate = true;
      MarkdownBuiltInRenderers.maxMermaidConcurrentWorkers =
          MarkdownBuiltInRenderers.defaultMaxMermaidConcurrentWorkers;
      BuiltInMermaidCache.instance.debugWorker.debugBurstWorkerIdleTimeout =
          const Duration(seconds: 15);
      BuiltInMermaidCache.instance.debugWorker.debugSpawnErrorInjector = null;
      MarkdownBuiltInRenderers.debugForceAsyncMermaidInTests = true;
      addTearDown(() async {
        BuiltInMermaidCache.instance.debugWorker.debugSpawnErrorInjector = null;
        MarkdownBuiltInRenderers.maxMermaidConcurrentWorkers =
            MarkdownBuiltInRenderers.defaultMaxMermaidConcurrentWorkers;
        BuiltInMermaidCache.instance.debugWorker.debugBurstWorkerIdleTimeout =
            const Duration(seconds: 15);
        MarkdownBuiltInRenderers.usePersistentMermaidIsolate = true;
        MarkdownBuiltInRenderers.debugForceAsyncMermaidInTests = false;
        await MarkdownBuiltInRenderers.dispose();
      });
    }

    List<String> buildBurstDiagrams(int count, {String prefix = 'Burst'}) {
      return List<String>.generate(
        count,
        (int i) =>
            'flowchart LR\n  ${prefix}A$i["Step $i"] --> ${prefix}B$i["Out $i"]',
      );
    }

    testWidgets(
      'defaults to persistent worker, reuses single active isolate for concurrent distinct + duplicate-key diagrams, and dispose() shuts down cleanly',
      (WidgetTester tester) async {
        enableAsyncWorkerWithCleanup();

        expect(MarkdownBuiltInRenderers.usePersistentMermaidIsolate, isTrue);
        expect(MarkdownBuiltInRenderers.isMermaidWorkerActive, isFalse);

        final DerivedMermaidTheme lightTheme = deriveMermaidTheme(
          const MarkdownThemeData.light(),
        );
        final DerivedMermaidTheme darkTheme = deriveMermaidTheme(
          const MarkdownThemeData.dark(),
        );

        await tester.runAsync(() async {
          await MarkdownBuiltInRenderers.warmUp();
          expect(MarkdownBuiltInRenderers.isMermaidWorkerActive, isTrue);
          final int? initialIsolateId =
              BuiltInMermaidCache.instance.debugWorker.debugIsolateIdentity;
          expect(initialIsolateId, isNotNull);

          // Repeat warmUp reuses the exact same isolate.
          await MarkdownBuiltInRenderers.warmUp();
          expect(
            BuiltInMermaidCache.instance.debugWorker.debugIsolateIdentity,
            initialIsolateId,
          );

          final Future<BuiltInMermaidResult> f1 = BuiltInMermaidCache.instance
              .render('flowchart LR\n  A1 --> B1', lightTheme);
          final Future<BuiltInMermaidResult> f1Dup = BuiltInMermaidCache
              .instance
              .render('  flowchart LR\n  A1 --> B1  ', lightTheme);
          final Future<BuiltInMermaidResult> f2 = BuiltInMermaidCache.instance
              .render('sequenceDiagram\n  Alice->>Bob: Ping', darkTheme);
          final Future<BuiltInMermaidResult> f3 = BuiltInMermaidCache.instance
              .render('flowchart TD\n  Start --> Finish', lightTheme);
          final Future<BuiltInMermaidResult> fBad = BuiltInMermaidCache.instance
              .render('not_a_diagram_type\n  X --> Y', lightTheme);

          // Identical key must deduplicate in-flight futures.
          expect(identical(f1, f1Dup), isTrue);
          expect(MarkdownBuiltInRenderers.mermaidRenderCount, 4);

          final List<BuiltInMermaidResult> results =
              await Future.wait<BuiltInMermaidResult>(
                <Future<BuiltInMermaidResult>>[f1, f1Dup, f2, f3, fBad],
              );

          expect(results[0], isA<BuiltInMermaidSuccess>());
          expect(results[1], same(results[0]));
          expect(results[2], isA<BuiltInMermaidSuccess>());
          expect(results[3], isA<BuiltInMermaidSuccess>());
          expect(results[4], isA<BuiltInMermaidFailure>());

          final BuiltInMermaidSuccess ok0 = results[0] as BuiltInMermaidSuccess;
          expect(ok0.compiledBytes, isNotEmpty);
          expect(ok0.logicalSize.width, greaterThan(0.0));
          expect(ok0.logicalSize.height, greaterThan(0.0));

          expect(MarkdownBuiltInRenderers.mermaidCacheLength, 4);
          expect(MarkdownBuiltInRenderers.isMermaidWorkerActive, isTrue);
          expect(
            BuiltInMermaidCache.instance.debugWorker.debugIsolateIdentity,
            initialIsolateId,
          );
        });

        // resetCacheDefaults() must not alter usePersistentMermaidIsolate, and
        // dispose() must shut down the worker without mutating the setting.
        MarkdownBuiltInRenderers.resetCacheDefaults();
        expect(MarkdownBuiltInRenderers.usePersistentMermaidIsolate, isTrue);

        await MarkdownBuiltInRenderers.dispose();
        expect(MarkdownBuiltInRenderers.isMermaidWorkerActive, isFalse);
        expect(MarkdownBuiltInRenderers.usePersistentMermaidIsolate, isTrue);
      },
    );

    testWidgets(
      'setting usePersistentMermaidIsolate = false immediately shuts down active worker and uses one-shot compute()',
      (WidgetTester tester) async {
        enableAsyncWorkerWithCleanup();

        await tester.runAsync(() async {
          await MarkdownBuiltInRenderers.warmUp();
          expect(MarkdownBuiltInRenderers.isMermaidWorkerActive, isTrue);

          MarkdownBuiltInRenderers.usePersistentMermaidIsolate = false;
          expect(MarkdownBuiltInRenderers.usePersistentMermaidIsolate, isFalse);
          expect(MarkdownBuiltInRenderers.isMermaidWorkerActive, isFalse);

          // warmUp() and subsequent cold renders stay off persistent worker.
          await MarkdownBuiltInRenderers.warmUp();
          expect(MarkdownBuiltInRenderers.isMermaidWorkerActive, isFalse);

          final DerivedMermaidTheme lightTheme = deriveMermaidTheme(
            const MarkdownThemeData.light(),
          );
          final BuiltInMermaidResult r1 = await BuiltInMermaidCache.instance
              .render('flowchart LR\n  OneShotA --> OneShotB', lightTheme);
          expect(r1, isA<BuiltInMermaidSuccess>());
          expect(MarkdownBuiltInRenderers.isMermaidWorkerActive, isFalse);
        });

        // Widget path also renders via one-shot compute() with worker inactive.
        await tester.pumpWidget(
          const MaterialApp(
            home: Scaffold(
              body: MarkdownView(
                '```mermaid\nflowchart LR\n  WidgetCompute1 --> WidgetCompute2\n```',
              ),
            ),
          ),
        );
        expect(find.text('Mermaid diagram preview'), findsOneWidget);

        await _pumpUntilDiagramSettles(tester);

        expect(find.byType(VectorGraphic), findsOneWidget);
        expect(MarkdownBuiltInRenderers.isMermaidWorkerActive, isFalse);

        // Re-enabling persistent isolate spawns a fresh worker on next render.
        await tester.runAsync(() async {
          MarkdownBuiltInRenderers.usePersistentMermaidIsolate = true;
          final DerivedMermaidTheme lightTheme = deriveMermaidTheme(
            const MarkdownThemeData.light(),
          );
          final BuiltInMermaidResult r2 = await BuiltInMermaidCache.instance
              .render('flowchart LR\n  ReenabledA --> ReenabledB', lightTheme);
          expect(r2, isA<BuiltInMermaidSuccess>());
          expect(MarkdownBuiltInRenderers.isMermaidWorkerActive, isTrue);
        });
      },
    );

    testWidgets(
      'rapid render() -> dispose() -> render() epoch transitions complete without hangs or leaked ports',
      (WidgetTester tester) async {
        enableAsyncWorkerWithCleanup();
        final DerivedMermaidTheme lightTheme = deriveMermaidTheme(
          const MarkdownThemeData.light(),
        );

        await tester.runAsync(() async {
          const String code = 'flowchart LR\n  EpochA --> EpochB';
          final Future<BuiltInMermaidResult> staleFirst = BuiltInMermaidCache
              .instance
              .render(code, lightTheme);
          expect(MarkdownBuiltInRenderers.isMermaidWorkerActive, isTrue);

          await MarkdownBuiltInRenderers.dispose();
          expect(MarkdownBuiltInRenderers.isMermaidWorkerActive, isFalse);

          final Future<BuiltInMermaidResult> freshSecond = BuiltInMermaidCache
              .instance
              .render(code, lightTheme);
          final List<BuiltInMermaidResult> pair =
              await Future.wait<BuiltInMermaidResult>(
                <Future<BuiltInMermaidResult>>[staleFirst, freshSecond],
              );

          expect(pair[0], isA<BuiltInMermaidFailure>());
          expect(pair[1], isA<BuiltInMermaidSuccess>());
          expect(MarkdownBuiltInRenderers.isMermaidWorkerActive, isTrue);

          // Second rapid epoch transition with distinct diagrams.
          final Future<BuiltInMermaidResult> staleThird = BuiltInMermaidCache
              .instance
              .render('flowchart LR\n  EpochC --> EpochD', lightTheme);
          await MarkdownBuiltInRenderers.dispose();
          expect(MarkdownBuiltInRenderers.isMermaidWorkerActive, isFalse);

          final Future<BuiltInMermaidResult> freshFourth = BuiltInMermaidCache
              .instance
              .render('flowchart LR\n  EpochE --> EpochF', lightTheme);
          final List<BuiltInMermaidResult> pair2 =
              await Future.wait<BuiltInMermaidResult>(
                <Future<BuiltInMermaidResult>>[staleThird, freshFourth],
              );
          expect(pair2[0], isA<BuiltInMermaidFailure>());
          expect(pair2[1], isA<BuiltInMermaidSuccess>());
        });

        await MarkdownBuiltInRenderers.dispose();
        expect(MarkdownBuiltInRenderers.isMermaidWorkerActive, isFalse);
      },
    );

    testWidgets(
      'unexpected worker exit (onExit) and uncaught error (onError) complete pending requests cleanly and recover on next render',
      (WidgetTester tester) async {
        enableAsyncWorkerWithCleanup();
        final DerivedMermaidTheme lightTheme = deriveMermaidTheme(
          const MarkdownThemeData.light(),
        );

        await tester.runAsync(() async {
          await MarkdownBuiltInRenderers.warmUp();
          final int? id1 =
              BuiltInMermaidCache.instance.debugWorker.debugIsolateIdentity;
          expect(id1, isNotNull);

          // Kill the isolate directly while a compile is pending to exercise
          // onExit. The worker holds the diagram, so it cannot answer first.
          BuiltInMermaidCache.instance.debugWorker.debugHoldNextJob();
          final Future<BuiltInMermaidResult> killedRender = BuiltInMermaidCache
              .instance
              .render('flowchart LR\n  RecoverA --> RecoverB', lightTheme);
          BuiltInMermaidCache.instance.debugWorker
              .debugKillIsolateWithoutReset();

          final BuiltInMermaidResult killedResult = await killedRender;
          expect(killedResult, isA<BuiltInMermaidFailure>());
          expect(MarkdownBuiltInRenderers.isMermaidWorkerActive, isFalse);

          // Next render (for the exact same diagram!) must not hit a cached
          // failure and must recover on a newly spawned worker isolate.
          final BuiltInMermaidResult recovered = await BuiltInMermaidCache
              .instance
              .render('flowchart LR\n  RecoverA --> RecoverB', lightTheme);
          expect(recovered, isA<BuiltInMermaidSuccess>());
          expect(MarkdownBuiltInRenderers.isMermaidWorkerActive, isTrue);
          final int? id2 =
              BuiltInMermaidCache.instance.debugWorker.debugIsolateIdentity;
          expect(id2, isNotNull);
          expect(id2, isNot(equals(id1)));

          // Inject an uncaught worker error to exercise onError recovery.
          BuiltInMermaidCache.instance.debugWorker.debugTriggerUncaughtError();
          await _waitUntil(
            () => !MarkdownBuiltInRenderers.isMermaidWorkerActive,
          );

          final BuiltInMermaidResult afterError = await BuiltInMermaidCache
              .instance
              .render('flowchart LR\n  RecoverC --> RecoverD', lightTheme);
          expect(afterError, isA<BuiltInMermaidSuccess>());
          expect(MarkdownBuiltInRenderers.isMermaidWorkerActive, isTrue);
          final int? id3 =
              BuiltInMermaidCache.instance.debugWorker.debugIsolateIdentity;
          expect(id3, isNotNull);
          expect(id3, isNot(equals(id2)));
        });
      },
    );

    test('encodePelePalette and decodePelePalette round-trip theme tokens', () {
      for (final MarkdownThemeData theme in <MarkdownThemeData>[
        const MarkdownThemeData.light(),
        const MarkdownThemeData.dark(),
      ]) {
        final PelePalette original = deriveMermaidTheme(theme).palette;
        final PelePalette restored = decodePelePalette(
          encodePelePalette(original),
        );
        expect(restored.bg, original.bg);
        expect(restored.fg, original.fg);
        expect(restored.fgOnLight, original.fgOnLight);
        expect(restored.fgOnDark, original.fgOnDark);
        expect(restored.muted, original.muted);
        expect(restored.line, original.line);
        expect(restored.surface, original.surface);
        expect(restored.surfaceAlt, original.surfaceAlt);
        expect(restored.border, original.border);
        expect(restored.accent, original.accent);
        expect(restored.code, original.code);
        expect(restored.critical, original.critical);
        expect(restored.radius, original.radius);
        expect(restored.strokeWidth, original.strokeWidth);
        expect(restored.thickStrokeWidth, original.thickStrokeWidth);
        expect(restored.hairlineStrokeWidth, original.hairlineStrokeWidth);
        expect(restored.fontFamily, original.fontFamily);
        expect(restored.monoFontFamily, original.monoFontFamily);
        expect(restored.colors, orderedEquals(original.colors));
      }
    });

    test('exposes defaultMaxMermaidConcurrentWorkers bounds and validates maxMermaidConcurrentWorkers', () {
      addTearDown(() {
        MarkdownBuiltInRenderers.maxMermaidConcurrentWorkers =
            MarkdownBuiltInRenderers.defaultMaxMermaidConcurrentWorkers;
      });

      final int defaultCap =
          MarkdownBuiltInRenderers.defaultMaxMermaidConcurrentWorkers;
      expect(defaultCap, inInclusiveRange(1, 4));
      expect(MarkdownBuiltInRenderers.maxMermaidConcurrentWorkers, defaultCap);
      expect(
        BuiltInMermaidCache.defaultMaxMermaidConcurrentWorkers,
        defaultCap,
      );

      expect(
        () => MarkdownBuiltInRenderers.maxMermaidConcurrentWorkers = 0,
        throwsRangeError,
      );
      expect(
        () => MarkdownBuiltInRenderers.maxMermaidConcurrentWorkers = -2,
        throwsRangeError,
      );
      expect(
        () => BuiltInMermaidCache.maxMermaidConcurrentWorkers = 0,
        throwsRangeError,
      );
      expect(MarkdownBuiltInRenderers.maxMermaidConcurrentWorkers, defaultCap);

      MarkdownBuiltInRenderers.maxMermaidConcurrentWorkers = 3;
      expect(MarkdownBuiltInRenderers.maxMermaidConcurrentWorkers, 3);
      expect(BuiltInMermaidCache.maxMermaidConcurrentWorkers, 3);
    });

    testWidgets(
      'sequential renders stay at activeMermaidWorkerCount == 1 and reuse primary isolate',
      (WidgetTester tester) async {
        enableAsyncWorkerWithCleanup();
        MarkdownBuiltInRenderers.maxMermaidConcurrentWorkers = 4;

        final DerivedMermaidTheme lightTheme = deriveMermaidTheme(
          const MarkdownThemeData.light(),
        );

        await tester.runAsync(() async {
          await MarkdownBuiltInRenderers.warmUp();
          expect(MarkdownBuiltInRenderers.activeMermaidWorkerCount, 1);
          final int? primaryId =
              BuiltInMermaidCache.instance.debugWorker.debugIsolateIdentity;
          expect(primaryId, isNotNull);

          for (final String diagram in buildBurstDiagrams(
            6,
            prefix: 'SeqOnly',
          )) {
            final BuiltInMermaidResult result = await BuiltInMermaidCache
                .instance
                .render(diagram, lightTheme);
            expect(result, isA<BuiltInMermaidSuccess>());
            expect(MarkdownBuiltInRenderers.activeMermaidWorkerCount, 1);
            expect(
              BuiltInMermaidCache.instance.debugWorker.debugIsolateIdentity,
              primaryId,
            );
            expect(
              BuiltInMermaidCache
                  .instance
                  .debugWorker
                  .debugWorkerIsolateIdentities,
              <int>[primaryId!],
            );
          }
        });
      },
    );

    testWidgets(
      'concurrent Future.wait burst of 12 diagrams scales <= maxMermaidConcurrentWorkers and returns 12 valid renders',
      (WidgetTester tester) async {
        enableAsyncWorkerWithCleanup();
        MarkdownBuiltInRenderers.maxMermaidConcurrentWorkers = 4;

        final DerivedMermaidTheme lightTheme = deriveMermaidTheme(
          const MarkdownThemeData.light(),
        );
        final List<String> diagrams = buildBurstDiagrams(12, prefix: 'Pool12');

        await tester.runAsync(() async {
          await MarkdownBuiltInRenderers.warmUp();
          expect(MarkdownBuiltInRenderers.activeMermaidWorkerCount, 1);
          final int? primaryId =
              BuiltInMermaidCache.instance.debugWorker.debugIsolateIdentity;
          expect(primaryId, isNotNull);

          final List<Future<BuiltInMermaidResult>> futures = diagrams
              .map(
                (String code) =>
                    BuiltInMermaidCache.instance.render(code, lightTheme),
              )
              .toList(growable: false);

          expect(MarkdownBuiltInRenderers.activeMermaidWorkerCount, 4);

          final List<BuiltInMermaidResult> results =
              await Future.wait<BuiltInMermaidResult>(futures);
          expect(results, hasLength(12));
          for (final BuiltInMermaidResult result in results) {
            expect(result, isA<BuiltInMermaidSuccess>());
            final BuiltInMermaidSuccess ok = result as BuiltInMermaidSuccess;
            expect(ok.compiledBytes, isNotEmpty);
            expect(ok.logicalSize.width, greaterThan(0.0));
            expect(ok.logicalSize.height, greaterThan(0.0));
          }

          expect(
            MarkdownBuiltInRenderers.activeMermaidWorkerCount,
            inInclusiveRange(2, 4),
          );
          expect(
            BuiltInMermaidCache.instance.debugWorker.debugIsolateIdentity,
            primaryId,
          );
          final List<int> identities = BuiltInMermaidCache
              .instance
              .debugWorker
              .debugWorkerIsolateIdentities;
          expect(identities, contains(primaryId));
          expect(identities.toSet().length, identities.length);

          // Cap=1 disables burst workers while keeping primary persistent.
          await MarkdownBuiltInRenderers.dispose();
          MarkdownBuiltInRenderers.clearCaches();
          MarkdownBuiltInRenderers.maxMermaidConcurrentWorkers = 1;
          await MarkdownBuiltInRenderers.warmUp();
          final int? cap1PrimaryId =
              BuiltInMermaidCache.instance.debugWorker.debugIsolateIdentity;
          expect(cap1PrimaryId, isNotNull);

          final List<Future<BuiltInMermaidResult>> cap1Futures = diagrams
              .map(
                (String code) =>
                    BuiltInMermaidCache.instance.render(code, lightTheme),
              )
              .toList(growable: false);
          expect(MarkdownBuiltInRenderers.activeMermaidWorkerCount, 1);

          final List<BuiltInMermaidResult> cap1Results =
              await Future.wait<BuiltInMermaidResult>(cap1Futures);
          for (final BuiltInMermaidResult result in cap1Results) {
            expect(result, isA<BuiltInMermaidSuccess>());
          }
          expect(MarkdownBuiltInRenderers.activeMermaidWorkerCount, 1);
          expect(
            BuiltInMermaidCache.instance.debugWorker.debugIsolateIdentity,
            cap1PrimaryId,
          );
        });
      },
    );

    testWidgets(
      'burst workers tear down automatically after debugBurstWorkerIdleTimeout while primary keeps exact identity',
      (WidgetTester tester) async {
        enableAsyncWorkerWithCleanup();
        MarkdownBuiltInRenderers.maxMermaidConcurrentWorkers = 4;
        BuiltInMermaidCache.instance.debugWorker.debugBurstWorkerIdleTimeout =
            const Duration(milliseconds: 50);

        final DerivedMermaidTheme lightTheme = deriveMermaidTheme(
          const MarkdownThemeData.light(),
        );
        final List<String> diagrams = buildBurstDiagrams(12, prefix: 'Idle');

        await tester.runAsync(() async {
          await MarkdownBuiltInRenderers.warmUp();
          final int? primaryId =
              BuiltInMermaidCache.instance.debugWorker.debugIsolateIdentity;
          expect(primaryId, isNotNull);

          final List<Future<BuiltInMermaidResult>> futures = diagrams
              .map(
                (String code) =>
                    BuiltInMermaidCache.instance.render(code, lightTheme),
              )
              .toList(growable: false);
          expect(MarkdownBuiltInRenderers.activeMermaidWorkerCount, 4);

          final List<BuiltInMermaidResult> results =
              await Future.wait<BuiltInMermaidResult>(futures);
          for (final BuiltInMermaidResult result in results) {
            expect(result, isA<BuiltInMermaidSuccess>());
          }

          await _waitUntil(
            () => MarkdownBuiltInRenderers.activeMermaidWorkerCount <= 1,
          );
          expect(MarkdownBuiltInRenderers.activeMermaidWorkerCount, 1);
          expect(MarkdownBuiltInRenderers.isMermaidWorkerActive, isTrue);
          expect(
            BuiltInMermaidCache.instance.debugWorker.debugIsolateIdentity,
            primaryId,
          );
          expect(
            BuiltInMermaidCache
                .instance
                .debugWorker
                .debugWorkerIsolateIdentities,
            <int>[primaryId!],
          );

          final BuiltInMermaidResult afterIdle = await BuiltInMermaidCache
              .instance
              .render('flowchart LR\n  AfterIdleA --> AfterIdleB', lightTheme);
          expect(afterIdle, isA<BuiltInMermaidSuccess>());
          expect(MarkdownBuiltInRenderers.activeMermaidWorkerCount, 1);
          expect(
            BuiltInMermaidCache.instance.debugWorker.debugIsolateIdentity,
            primaryId,
          );
        });
      },
    );

    testWidgets(
      'dynamically shrinking maxMermaidConcurrentWorkers = 1 mid-flight completes in-flight jobs and tears down excess workers',
      (WidgetTester tester) async {
        enableAsyncWorkerWithCleanup();
        MarkdownBuiltInRenderers.maxMermaidConcurrentWorkers = 4;

        final DerivedMermaidTheme lightTheme = deriveMermaidTheme(
          const MarkdownThemeData.light(),
        );
        final List<String> diagrams = buildBurstDiagrams(12, prefix: 'Shrink');

        await tester.runAsync(() async {
          await MarkdownBuiltInRenderers.warmUp();
          final int? primaryId =
              BuiltInMermaidCache.instance.debugWorker.debugIsolateIdentity;
          expect(primaryId, isNotNull);

          final List<Future<BuiltInMermaidResult>> futures = diagrams
              .map(
                (String code) =>
                    BuiltInMermaidCache.instance.render(code, lightTheme),
              )
              .toList(growable: false);
          expect(MarkdownBuiltInRenderers.activeMermaidWorkerCount, 4);

          // Shrink mid-flight while burst workers are starting/busy.
          MarkdownBuiltInRenderers.maxMermaidConcurrentWorkers = 1;

          final List<BuiltInMermaidResult> results =
              await Future.wait<BuiltInMermaidResult>(futures);
          for (final BuiltInMermaidResult result in results) {
            expect(result, isA<BuiltInMermaidSuccess>());
          }
          // A burst worker that is still starting when the last diagram is
          // done closes once it is ready.
          await _waitUntil(
            () => MarkdownBuiltInRenderers.activeMermaidWorkerCount <= 1,
          );
          expect(MarkdownBuiltInRenderers.activeMermaidWorkerCount, 1);
          expect(MarkdownBuiltInRenderers.isMermaidWorkerActive, isTrue);
          expect(
            BuiltInMermaidCache.instance.debugWorker.debugIsolateIdentity,
            primaryId,
          );

          // Also verify immediate teardown of idle excess burst workers.
          MarkdownBuiltInRenderers.maxMermaidConcurrentWorkers = 4;
          MarkdownBuiltInRenderers.clearCaches();
          final List<BuiltInMermaidResult> warmBurstResults =
              await Future.wait<BuiltInMermaidResult>(
                buildBurstDiagrams(12, prefix: 'IdleShrink').map(
                  (String code) =>
                      BuiltInMermaidCache.instance.render(code, lightTheme),
                ),
              );
          for (final BuiltInMermaidResult result in warmBurstResults) {
            expect(result, isA<BuiltInMermaidSuccess>());
          }
          expect(
            MarkdownBuiltInRenderers.activeMermaidWorkerCount,
            greaterThan(1),
          );

          MarkdownBuiltInRenderers.maxMermaidConcurrentWorkers = 1;
          expect(MarkdownBuiltInRenderers.activeMermaidWorkerCount, 1);
          expect(
            BuiltInMermaidCache.instance.debugWorker.debugIsolateIdentity,
            primaryId,
          );
        });
      },
    );

    testWidgets(
      'usePersistentMermaidIsolate = false and dispose() tear down primary plus all burst workers',
      (WidgetTester tester) async {
        enableAsyncWorkerWithCleanup();
        MarkdownBuiltInRenderers.maxMermaidConcurrentWorkers = 4;

        final DerivedMermaidTheme lightTheme = deriveMermaidTheme(
          const MarkdownThemeData.light(),
        );

        await tester.runAsync(() async {
          await MarkdownBuiltInRenderers.warmUp();
          final List<BuiltInMermaidResult> burst1 =
              await Future.wait<BuiltInMermaidResult>(
                buildBurstDiagrams(12, prefix: 'ShutdownOptOut').map(
                  (String code) =>
                      BuiltInMermaidCache.instance.render(code, lightTheme),
                ),
              );
          for (final BuiltInMermaidResult result in burst1) {
            expect(result, isA<BuiltInMermaidSuccess>());
          }
          expect(
            MarkdownBuiltInRenderers.activeMermaidWorkerCount,
            greaterThan(1),
          );

          MarkdownBuiltInRenderers.usePersistentMermaidIsolate = false;
          expect(MarkdownBuiltInRenderers.activeMermaidWorkerCount, 0);
          expect(MarkdownBuiltInRenderers.isMermaidWorkerActive, isFalse);
          expect(
            BuiltInMermaidCache
                .instance
                .debugWorker
                .debugWorkerIsolateIdentities,
            isEmpty,
          );

          MarkdownBuiltInRenderers.usePersistentMermaidIsolate = true;
          MarkdownBuiltInRenderers.clearCaches();
          await MarkdownBuiltInRenderers.warmUp();
          final List<BuiltInMermaidResult> burst2 =
              await Future.wait<BuiltInMermaidResult>(
                buildBurstDiagrams(12, prefix: 'ShutdownDispose').map(
                  (String code) =>
                      BuiltInMermaidCache.instance.render(code, lightTheme),
                ),
              );
          for (final BuiltInMermaidResult result in burst2) {
            expect(result, isA<BuiltInMermaidSuccess>());
          }
          expect(
            MarkdownBuiltInRenderers.activeMermaidWorkerCount,
            greaterThan(1),
          );

          await MarkdownBuiltInRenderers.dispose();
          expect(MarkdownBuiltInRenderers.activeMermaidWorkerCount, 0);
          expect(MarkdownBuiltInRenderers.isMermaidWorkerActive, isFalse);
          expect(
            BuiltInMermaidCache
                .instance
                .debugWorker
                .debugWorkerIsolateIdentities,
            isEmpty,
          );
        });
      },
    );

    testWidgets(
      'killing or throwing on primary worker during concurrent burst fails only dead worker active job and recovers remaining work',
      (WidgetTester tester) async {
        enableAsyncWorkerWithCleanup();
        MarkdownBuiltInRenderers.maxMermaidConcurrentWorkers = 4;

        final DerivedMermaidTheme lightTheme = deriveMermaidTheme(
          const MarkdownThemeData.light(),
        );
        final List<String> killDiagrams = buildBurstDiagrams(
          12,
          prefix: 'KillBurst',
        );

        await tester.runAsync(() async {
          await MarkdownBuiltInRenderers.warmUp();
          final int? id1 =
              BuiltInMermaidCache.instance.debugWorker.debugIsolateIdentity;
          expect(id1, isNotNull);

          // The primary holds the first diagram, so it is the active job when
          // the kill lands however long the kill takes.
          BuiltInMermaidCache.instance.debugWorker.debugHoldNextJob();
          final List<Future<BuiltInMermaidResult>> futures = killDiagrams
              .map(
                (String code) =>
                    BuiltInMermaidCache.instance.render(code, lightTheme),
              )
              .toList(growable: false);
          BuiltInMermaidCache.instance.debugWorker
              .debugKillIsolateWithoutReset();

          final List<BuiltInMermaidResult> results =
              await Future.wait<BuiltInMermaidResult>(futures);
          expect(results[0], isA<BuiltInMermaidFailure>());
          for (int i = 1; i < results.length; i++) {
            expect(results[i], isA<BuiltInMermaidSuccess>());
          }

          // Dead primary active failure must not be cached; retry succeeds on
          // recovered pool with a new primary isolate identity.
          final BuiltInMermaidResult retried = await BuiltInMermaidCache
              .instance
              .render(killDiagrams[0], lightTheme);
          expect(retried, isA<BuiltInMermaidSuccess>());
          // The burst workers may have done all of it, so the primary is
          // started here at the latest.
          await MarkdownBuiltInRenderers.warmUp();
          final int? id2 =
              BuiltInMermaidCache.instance.debugWorker.debugIsolateIdentity;
          expect(id2, isNotNull);
          expect(id2, isNot(equals(id1)));

          // Uncaught error injected into primary during a concurrent burst,
          // while the primary holds the first diagram.
          MarkdownBuiltInRenderers.clearCaches();
          BuiltInMermaidCache.instance.debugWorker.debugHoldNextJob();
          final List<String> errDiagrams = buildBurstDiagrams(
            10,
            prefix: 'ErrBurst',
          );
          final List<Future<BuiltInMermaidResult>> errFutures = errDiagrams
              .map(
                (String code) =>
                    BuiltInMermaidCache.instance.render(code, lightTheme),
              )
              .toList(growable: false);
          BuiltInMermaidCache.instance.debugWorker.debugTriggerUncaughtError();

          final List<BuiltInMermaidResult> errResults =
              await Future.wait<BuiltInMermaidResult>(errFutures);
          expect(errResults[0], isA<BuiltInMermaidFailure>());
          for (int i = 1; i < errResults.length; i++) {
            expect(errResults[i], isA<BuiltInMermaidSuccess>());
          }
          final BuiltInMermaidResult retryOk = await BuiltInMermaidCache
              .instance
              .render(errDiagrams[0], lightTheme);
          expect(retryOk, isA<BuiltInMermaidSuccess>());

          final BuiltInMermaidResult afterErr = await BuiltInMermaidCache
              .instance
              .render('flowchart LR\n  PostErrA --> PostErrB', lightTheme);
          expect(afterErr, isA<BuiltInMermaidSuccess>());
          await MarkdownBuiltInRenderers.warmUp();
          final int? id3 =
              BuiltInMermaidCache.instance.debugWorker.debugIsolateIdentity;
          expect(id3, isNotNull);
          expect(id3, isNot(equals(id2)));
        });
      },
    );

    testWidgets(
      'auxiliary burst IsolateSpawnException preserves surviving primary worker and drains burst without sync fallback',
      (WidgetTester tester) async {
        enableAsyncWorkerWithCleanup();
        MarkdownBuiltInRenderers.maxMermaidConcurrentWorkers = 4;

        final DerivedMermaidTheme lightTheme = deriveMermaidTheme(
          const MarkdownThemeData.light(),
        );

        await tester.runAsync(() async {
          await MarkdownBuiltInRenderers.warmUp();
          final int? primaryId =
              BuiltInMermaidCache.instance.debugWorker.debugIsolateIdentity;
          expect(primaryId, isNotNull);
          expect(MarkdownBuiltInRenderers.activeMermaidWorkerCount, 1);

          int auxiliaryAttempts = 0;
          BuiltInMermaidCache
              .instance
              .debugWorker
              .debugSpawnErrorInjector = ({required bool isPrimary}) {
            if (!isPrimary) {
              auxiliaryAttempts++;
              return IsolateSpawnException('Simulated auxiliary isolate limit');
            }
            return null;
          };

          final List<BuiltInMermaidResult> warmBurst =
              await Future.wait<BuiltInMermaidResult>(
                buildBurstDiagrams(8, prefix: 'AuxSpawnFail').map(
                  (String code) =>
                      BuiltInMermaidCache.instance.render(code, lightTheme),
                ),
              );
          expect(auxiliaryAttempts, greaterThan(0));
          for (final BuiltInMermaidResult result in warmBurst) {
            expect(result, isA<BuiltInMermaidSuccess>());
            final BuiltInMermaidSuccess ok = result as BuiltInMermaidSuccess;
            expect(ok.compiledBytes, isNotEmpty);
            expect(ok.logicalSize.width, greaterThan(0.0));
            expect(ok.logicalSize.height, greaterThan(0.0));
          }
          expect(MarkdownBuiltInRenderers.isMermaidWorkerActive, isTrue);
          expect(MarkdownBuiltInRenderers.activeMermaidWorkerCount, 1);
          expect(
            BuiltInMermaidCache.instance.debugWorker.debugIsolateIdentity,
            primaryId,
          );
          expect(
            BuiltInMermaidCache
                .instance
                .debugWorker
                .debugWorkerIsolateIdentities,
            <int>[primaryId!],
          );

          // Follow-up warmUp and render continue using the exact same primary
          // isolate (proving _spawnUnsupported was not set).
          await MarkdownBuiltInRenderers.warmUp();
          final BuiltInMermaidResult followUp = await BuiltInMermaidCache
              .instance
              .render(
                'flowchart LR\n  AfterAuxFailA --> AfterAuxFailB',
                lightTheme,
              );
          expect(followUp, isA<BuiltInMermaidSuccess>());
          expect(
            BuiltInMermaidCache.instance.debugWorker.debugIsolateIdentity,
            primaryId,
          );
          expect(MarkdownBuiltInRenderers.activeMermaidWorkerCount, 1);

          // Cold start (no prior warmUp) with auxiliary IsolateSpawnException
          // while primary is still starting also drains cleanly on primary.
          await MarkdownBuiltInRenderers.dispose();
          MarkdownBuiltInRenderers.clearCaches();
          auxiliaryAttempts = 0;
          final List<BuiltInMermaidResult> coldBurst =
              await Future.wait<BuiltInMermaidResult>(
                buildBurstDiagrams(4, prefix: 'ColdAuxFail').map(
                  (String code) =>
                      BuiltInMermaidCache.instance.render(code, lightTheme),
                ),
              );
          expect(auxiliaryAttempts, greaterThan(0));
          for (final BuiltInMermaidResult result in coldBurst) {
            expect(result, isA<BuiltInMermaidSuccess>());
          }
          expect(MarkdownBuiltInRenderers.isMermaidWorkerActive, isTrue);
          expect(MarkdownBuiltInRenderers.activeMermaidWorkerCount, 1);

          // Lifting the fault restores auxiliary burst scaling immediately.
          BuiltInMermaidCache.instance.debugWorker.debugSpawnErrorInjector =
              null;
          MarkdownBuiltInRenderers.clearCaches();
          final List<BuiltInMermaidResult> recoveredBurst =
              await Future.wait<BuiltInMermaidResult>(
                buildBurstDiagrams(8, prefix: 'RecoveredBurst').map(
                  (String code) =>
                      BuiltInMermaidCache.instance.render(code, lightTheme),
                ),
              );
          for (final BuiltInMermaidResult result in recoveredBurst) {
            expect(result, isA<BuiltInMermaidSuccess>());
          }
          expect(
            MarkdownBuiltInRenderers.activeMermaidWorkerCount,
            greaterThan(1),
          );
        });
      },
    );

    testWidgets(
      'auxiliary non-IsolateSpawnException keeps surviving worker while 0-worker IsolateSpawnException falls back to sync',
      (WidgetTester tester) async {
        enableAsyncWorkerWithCleanup();
        MarkdownBuiltInRenderers.maxMermaidConcurrentWorkers = 4;

        final DerivedMermaidTheme lightTheme = deriveMermaidTheme(
          const MarkdownThemeData.light(),
        );

        await tester.runAsync(() async {
          await MarkdownBuiltInRenderers.warmUp();
          final int? primaryId =
              BuiltInMermaidCache.instance.debugWorker.debugIsolateIdentity;
          expect(primaryId, isNotNull);

          int stateErrorAttempts = 0;
          BuiltInMermaidCache.instance.debugWorker.debugSpawnErrorInjector =
              ({required bool isPrimary}) {
                if (!isPrimary) {
                  stateErrorAttempts++;
                  return StateError('Simulated auxiliary spawn failure');
                }
                return null;
              };

          final List<BuiltInMermaidResult> nonSpawnExcBurst =
              await Future.wait<BuiltInMermaidResult>(
                buildBurstDiagrams(6, prefix: 'AuxStateErr').map(
                  (String code) =>
                      BuiltInMermaidCache.instance.render(code, lightTheme),
                ),
              );
          expect(stateErrorAttempts, greaterThan(0));
          for (final BuiltInMermaidResult result in nonSpawnExcBurst) {
            expect(result, isA<BuiltInMermaidSuccess>());
          }
          expect(MarkdownBuiltInRenderers.isMermaidWorkerActive, isTrue);
          expect(MarkdownBuiltInRenderers.activeMermaidWorkerCount, 1);
          expect(
            BuiltInMermaidCache.instance.debugWorker.debugIsolateIdentity,
            primaryId,
          );

          // Primary IsolateSpawnException with 0 active workers falls back to
          // synchronous compilation without leaving orphaned worker slots.
          await MarkdownBuiltInRenderers.dispose();
          MarkdownBuiltInRenderers.clearCaches();
          BuiltInMermaidCache.instance.debugWorker.debugSpawnErrorInjector = ({
            required bool isPrimary,
          }) => IsolateSpawnException('Simulated isolates unsupported');

          await MarkdownBuiltInRenderers.warmUp();
          expect(MarkdownBuiltInRenderers.isMermaidWorkerActive, isFalse);
          expect(MarkdownBuiltInRenderers.activeMermaidWorkerCount, 0);

          final BuiltInMermaidResult syncFallbackResult =
              await BuiltInMermaidCache.instance.render(
                'flowchart LR\n  SyncFallbackA --> SyncFallbackB',
                lightTheme,
              );
          expect(syncFallbackResult, isA<BuiltInMermaidSuccess>());
          expect(MarkdownBuiltInRenderers.isMermaidWorkerActive, isFalse);
          expect(MarkdownBuiltInRenderers.activeMermaidWorkerCount, 0);

          // After dispose() resets _spawnUnsupported and fault clears, the
          // persistent worker spawns cleanly again.
          BuiltInMermaidCache.instance.debugWorker.debugSpawnErrorInjector =
              null;
          await MarkdownBuiltInRenderers.dispose();
          final BuiltInMermaidResult recovered = await BuiltInMermaidCache
              .instance
              .render(
                'flowchart LR\n  RecoverSyncA --> RecoverSyncB',
                lightTheme,
              );
          expect(recovered, isA<BuiltInMermaidSuccess>());
          expect(MarkdownBuiltInRenderers.isMermaidWorkerActive, isTrue);
          expect(MarkdownBuiltInRenderers.activeMermaidWorkerCount, 1);
        });
      },
    );
  });

  group('Per-diagram Mermaid render timeout', () {
    void enableAsyncTimeoutTest() {
      MarkdownBuiltInRenderers.mermaidRenderTimeout = null;
      MarkdownBuiltInRenderers.usePersistentMermaidIsolate = true;
      MarkdownBuiltInRenderers.maxMermaidConcurrentWorkers =
          MarkdownBuiltInRenderers.defaultMaxMermaidConcurrentWorkers;
      BuiltInMermaidCache.instance.debugWorker.debugTimerFactory = null;
      BuiltInMermaidCache.instance.debugWorker.debugBurstWorkerIdleTimeout =
          const Duration(seconds: 15);
      BuiltInMermaidCache.instance.debugWorker.debugSpawnErrorInjector = null;
      MarkdownBuiltInRenderers.debugForceAsyncMermaidInTests = true;
      addTearDown(() async {
        BuiltInMermaidCache.instance.debugWorker.debugTimerFactory = null;
        BuiltInMermaidCache.instance.debugWorker.debugSpawnErrorInjector = null;
        MarkdownBuiltInRenderers.mermaidRenderTimeout = null;
        MarkdownBuiltInRenderers.maxMermaidConcurrentWorkers =
            MarkdownBuiltInRenderers.defaultMaxMermaidConcurrentWorkers;
        BuiltInMermaidCache.instance.debugWorker.debugBurstWorkerIdleTimeout =
            const Duration(seconds: 15);
        MarkdownBuiltInRenderers.usePersistentMermaidIsolate = true;
        MarkdownBuiltInRenderers.debugForceAsyncMermaidInTests = false;
        await MarkdownBuiltInRenderers.dispose();
      });
    }

    // Mutation: accepting <= Duration.zero without RangeError, defaulting to
    // non-null, or resetting mermaidRenderTimeout in resetCacheDefaults/dispose.
    test('mermaidRenderTimeout defaults to null, validates positive durations, and persists across resetCacheDefaults and dispose', () async {
      addTearDown(() {
        MarkdownBuiltInRenderers.mermaidRenderTimeout = null;
      });

      expect(MarkdownBuiltInRenderers.mermaidRenderTimeout, isNull);
      expect(BuiltInMermaidCache.mermaidRenderTimeout, isNull);

      MarkdownBuiltInRenderers.mermaidRenderTimeout = const Duration(
        seconds: 15,
      );
      expect(
        MarkdownBuiltInRenderers.mermaidRenderTimeout,
        const Duration(seconds: 15),
      );

      expect(
        () => MarkdownBuiltInRenderers.mermaidRenderTimeout = Duration.zero,
        throwsRangeError,
      );
      expect(
        () => MarkdownBuiltInRenderers.mermaidRenderTimeout = const Duration(
          milliseconds: -5,
        ),
        throwsRangeError,
      );
      expect(
        () => BuiltInMermaidCache.mermaidRenderTimeout = Duration.zero,
        throwsRangeError,
      );
      expect(
        MarkdownBuiltInRenderers.mermaidRenderTimeout,
        const Duration(seconds: 15),
      );

      MarkdownBuiltInRenderers.resetCacheDefaults();
      expect(
        MarkdownBuiltInRenderers.mermaidRenderTimeout,
        const Duration(seconds: 15),
      );

      await MarkdownBuiltInRenderers.dispose();
      expect(
        MarkdownBuiltInRenderers.mermaidRenderTimeout,
        const Duration(seconds: 15),
      );

      MarkdownBuiltInRenderers.mermaidRenderTimeout = null;
      expect(MarkdownBuiltInRenderers.mermaidRenderTimeout, isNull);
    });

    // Mutation: skipping Isolate.kill on timeout, failing to immediately spawn
    // a replacement primary worker when the queue is empty, or caching timeout
    // failures (cacheable: true).
    testWidgets(
      'per-diagram timeout kills hung primary worker, replaces primary immediately, skips caching, and succeeds on retry',
      (WidgetTester tester) async {
        enableAsyncTimeoutTest();
        final DerivedMermaidTheme lightTheme = deriveMermaidTheme(
          const MarkdownThemeData.light(),
        );
        final List<_ManualTimeoutTimer> timers = <_ManualTimeoutTimer>[];
        BuiltInMermaidCache.instance.debugWorker.debugTimerFactory =
            (Duration duration, void Function() callback) {
              final _ManualTimeoutTimer timer = _ManualTimeoutTimer(
                duration,
                callback,
              );
              timers.add(timer);
              return timer;
            };

        await tester.runAsync(() async {
          await MarkdownBuiltInRenderers.warmUp();
          final int? id1 =
              BuiltInMermaidCache.instance.debugWorker.debugIsolateIdentity;
          expect(id1, isNotNull);

          MarkdownBuiltInRenderers.mermaidRenderTimeout = const Duration(
            seconds: 15,
          );
          const String delayedCode =
              '${debugMermaidDelayPrefix}50\nflowchart LR\n  SlowA --> SlowB';

          final Future<BuiltInMermaidResult> timedOutFuture =
              BuiltInMermaidCache.instance.render(delayedCode, lightTheme);
          expect(timers.length, 1);
          expect(timers.single.duration, const Duration(seconds: 15));
          expect(
            BuiltInMermaidCache.instance.debugWorker.debugHasActiveJobTimer,
            isTrue,
          );

          // Trigger per-diagram timeout deterministically before reply arrives.
          timers.single.fire();

          final BuiltInMermaidResult timeoutResult = await timedOutFuture;
          expect(timeoutResult, isA<BuiltInMermaidFailure>());
          final BuiltInMermaidFailure failure =
              timeoutResult as BuiltInMermaidFailure;
          expect(failure.code, 'timeout');
          expect(failure.message, contains('timed out'));
          expect(MarkdownBuiltInRenderers.mermaidCacheLength, 0);
          expect(MarkdownBuiltInRenderers.isMermaidWorkerActive, isTrue);
          expect(MarkdownBuiltInRenderers.activeMermaidWorkerCount, 1);
          expect(
            BuiltInMermaidCache.instance.debugWorker.debugHasActiveJobTimer,
            isFalse,
          );

          await MarkdownBuiltInRenderers.warmUp();
          final int? id2 =
              BuiltInMermaidCache.instance.debugWorker.debugIsolateIdentity;
          expect(id2, isNotNull);
          expect(id2, isNot(equals(id1)));

          // Retrying the exact same diagram succeeds on the replacement worker.
          BuiltInMermaidCache.instance.debugWorker.debugTimerFactory = null;
          MarkdownBuiltInRenderers.mermaidRenderTimeout = null;
          final BuiltInMermaidResult retried = await BuiltInMermaidCache
              .instance
              .render(delayedCode, lightTheme);
          expect(retried, isA<BuiltInMermaidSuccess>());
          expect(MarkdownBuiltInRenderers.mermaidCacheLength, 1);
        });
      },
    );

    // Mutation: arming timeout timers at enqueue instead of _dispatchToSlot,
    // failing queued sibling diagrams when one slot times out, or counting
    // retiring burst workers against maxMermaidConcurrentWorkers when replacing
    // a timed-out primary worker.
    testWidgets(
      'queue wait does not arm premature timeouts, concurrent bursts isolate hung diagrams, and shrinking workers still replaces timed-out primary',
      (WidgetTester tester) async {
        enableAsyncTimeoutTest();
        final DerivedMermaidTheme lightTheme = deriveMermaidTheme(
          const MarkdownThemeData.light(),
        );
        final List<_ManualTimeoutTimer> timers = <_ManualTimeoutTimer>[];
        BuiltInMermaidCache.instance.debugWorker.debugTimerFactory =
            (Duration duration, void Function() callback) {
              final _ManualTimeoutTimer timer = _ManualTimeoutTimer(
                duration,
                callback,
              );
              timers.add(timer);
              return timer;
            };

        await tester.runAsync(() async {
          // 1. Queue-wait immunity: with 1 worker, submitting 4 diagrams arms
          // exactly 1 timer at _dispatchToSlot and 0 for the 3 queued jobs.
          MarkdownBuiltInRenderers.maxMermaidConcurrentWorkers = 1;
          MarkdownBuiltInRenderers.mermaidRenderTimeout = const Duration(
            seconds: 15,
          );
          await MarkdownBuiltInRenderers.warmUp();

          final List<Future<BuiltInMermaidResult>> queuedFutures =
              List<Future<BuiltInMermaidResult>>.generate(
                4,
                (int i) => BuiltInMermaidCache.instance.render(
                  'flowchart LR\n  Q$i --> R$i',
                  lightTheme,
                ),
              );
          expect(timers.length, 1);

          final List<BuiltInMermaidResult> queuedResults =
              await Future.wait<BuiltInMermaidResult>(queuedFutures);
          for (final BuiltInMermaidResult r in queuedResults) {
            expect(r, isA<BuiltInMermaidSuccess>());
          }
          expect(timers.length, 4);
          expect(timers.every((_ManualTimeoutTimer t) => !t.isActive), isTrue);
          expect(
            BuiltInMermaidCache.instance.debugWorker.debugHasActiveJobTimer,
            isFalse,
          );

          // 2. Burst isolation: 1 hung diagram on primary + 5 valid diagrams on
          // burst worker; all 5 valid diagrams succeed while only index 0 fails.
          timers.clear();
          MarkdownBuiltInRenderers.clearCaches();
          MarkdownBuiltInRenderers.maxMermaidConcurrentWorkers = 2;
          await MarkdownBuiltInRenderers.warmUp();

          final Future<BuiltInMermaidResult> hungFuture = BuiltInMermaidCache
              .instance
              .render(
                '${debugMermaidDelayPrefix}30000\nflowchart LR\n  Hung --> X',
                lightTheme,
              );
          expect(timers.length, 1);
          final _ManualTimeoutTimer hungTimer = timers.first;

          final List<Future<BuiltInMermaidResult>> validFutures =
              List<Future<BuiltInMermaidResult>>.generate(
                5,
                (int i) => BuiltInMermaidCache.instance.render(
                  'flowchart LR\n  BurstOk$i --> Done$i',
                  lightTheme,
                ),
              );
          final List<BuiltInMermaidResult> validResults =
              await Future.wait<BuiltInMermaidResult>(validFutures);
          for (final BuiltInMermaidResult r in validResults) {
            expect(r, isA<BuiltInMermaidSuccess>());
          }

          hungTimer.fire();
          final BuiltInMermaidResult hungResult = await hungFuture;
          expect(hungResult, isA<BuiltInMermaidFailure>());
          expect((hungResult as BuiltInMermaidFailure).code, 'timeout');
          expect(
            BuiltInMermaidCache.instance.debugWorker.debugHasActiveJobTimer,
            isFalse,
          );

          // 3. Shrinking maxMermaidConcurrentWorkers to 1 while busy burst
          // workers are retiring still replaces a timed-out primary worker.
          await MarkdownBuiltInRenderers.dispose();
          timers.clear();
          MarkdownBuiltInRenderers.clearCaches();
          MarkdownBuiltInRenderers.maxMermaidConcurrentWorkers = 4;
          await MarkdownBuiltInRenderers.warmUp();

          final Completer<void> allThreeDispatched = Completer<void>();
          BuiltInMermaidCache.instance.debugWorker.debugTimerFactory =
              (Duration duration, void Function() callback) {
                final _ManualTimeoutTimer timer = _ManualTimeoutTimer(
                  duration,
                  callback,
                );
                timers.add(timer);
                if (timers.length == 3 && !allThreeDispatched.isCompleted) {
                  allThreeDispatched.complete();
                }
                return timer;
              };

          final Future<BuiltInMermaidResult>
          shrinkHung = BuiltInMermaidCache.instance.render(
            '${debugMermaidDelayPrefix}30000\nflowchart LR\n  ShrinkH --> X',
            lightTheme,
          );
          expect(timers.length, 1);
          final _ManualTimeoutTimer shrinkHungTimer = timers.first;

          final Future<BuiltInMermaidResult>
          shrinkOk1 = BuiltInMermaidCache.instance.render(
            '${debugMermaidDelayPrefix}100\nflowchart LR\n  ShrinkA1 --> B1',
            lightTheme,
          );
          final Future<BuiltInMermaidResult>
          shrinkOk2 = BuiltInMermaidCache.instance.render(
            '${debugMermaidDelayPrefix}100\nflowchart LR\n  ShrinkA2 --> B2',
            lightTheme,
          );
          await allThreeDispatched.future;

          MarkdownBuiltInRenderers.maxMermaidConcurrentWorkers = 1;
          shrinkHungTimer.fire();

          final List<BuiltInMermaidResult> shrinkResults =
              await Future.wait<BuiltInMermaidResult>(
                <Future<BuiltInMermaidResult>>[
                  shrinkHung,
                  shrinkOk1,
                  shrinkOk2,
                ],
              );
          expect(shrinkResults[0], isA<BuiltInMermaidFailure>());
          expect((shrinkResults[0] as BuiltInMermaidFailure).code, 'timeout');
          expect(shrinkResults[1], isA<BuiltInMermaidSuccess>());
          expect(shrinkResults[2], isA<BuiltInMermaidSuccess>());
          expect(MarkdownBuiltInRenderers.isMermaidWorkerActive, isTrue);
          expect(MarkdownBuiltInRenderers.activeMermaidWorkerCount, 1);

          await MarkdownBuiltInRenderers.warmUp();
          expect(
            BuiltInMermaidCache.instance.debugWorker.debugIsolateIdentity,
            isNotNull,
          );
        });
      },
    );

    // Mutation: omitting slot.jobTimer?.cancel() on normal reply, omitting
    // timer/handle cleanup on normal one-shot completion, or failing to
    // complete pending one-shot Completers inside dispose().
    testWidgets(
      'normal completion clears active timeout timers immediately and dispose completes in-flight one-shot timeout compiles without hanging',
      (WidgetTester tester) async {
        enableAsyncTimeoutTest();
        final DerivedMermaidTheme lightTheme = deriveMermaidTheme(
          const MarkdownThemeData.light(),
        );

        await tester.runAsync(() async {
          // Persistent worker normal completion under a 30s timeout.
          MarkdownBuiltInRenderers.usePersistentMermaidIsolate = true;
          MarkdownBuiltInRenderers.mermaidRenderTimeout = const Duration(
            seconds: 30,
          );
          final BuiltInMermaidResult persistentOk = await BuiltInMermaidCache
              .instance
              .render('flowchart LR\n  CleanP1 --> CleanP2', lightTheme);
          expect(persistentOk, isA<BuiltInMermaidSuccess>());
          expect(
            BuiltInMermaidCache.instance.debugWorker.debugHasActiveJobTimer,
            isFalse,
          );

          // One-shot IO compile normal completion under a 30s timeout.
          MarkdownBuiltInRenderers.usePersistentMermaidIsolate = false;
          final BuiltInMermaidResult oneShotOk = await BuiltInMermaidCache
              .instance
              .render('flowchart LR\n  CleanO1 --> CleanO2', lightTheme);
          expect(oneShotOk, isA<BuiltInMermaidSuccess>());
          expect(debugActiveOneShotCompileCount, 0);
          expect(MarkdownBuiltInRenderers.isMermaidWorkerActive, isFalse);

          // Calling dispose() mid-flight on a one-shot timeout compile must
          // cancel the isolate and complete its Future cleanly without hanging.
          final Future<BuiltInMermaidResult>
          inFlight = BuiltInMermaidCache.instance.render(
            '${debugMermaidDelayPrefix}30000\nflowchart LR\n  HangOneShot --> End',
            lightTheme,
          );
          expect(debugActiveOneShotCompileCount, 1);

          await MarkdownBuiltInRenderers.dispose();
          expect(debugActiveOneShotCompileCount, 0);

          final BuiltInMermaidResult cancelled = await inFlight;
          expect(cancelled, isA<BuiltInMermaidFailure>());
          expect((cancelled as BuiltInMermaidFailure).code, 'engineFailed');
        });
      },
    );

    // Mutation: using unkillable compute() without timeout handling when
    // usePersistentMermaidIsolate is false, or failing to render the timeout
    // fallback card on worker timeout.
    testWidgets(
      'widget fallback card renders on Mermaid timeout under both persistent and one-shot modes',
      (WidgetTester tester) async {
        enableAsyncTimeoutTest();

        for (final bool usePersistent in <bool>[true, false]) {
          MarkdownBuiltInRenderers.clearCaches();
          await MarkdownBuiltInRenderers.dispose();
          MarkdownBuiltInRenderers.usePersistentMermaidIsolate = usePersistent;
          MarkdownBuiltInRenderers.mermaidRenderTimeout = const Duration(
            milliseconds: 120,
          );

          await tester.pumpWidget(
            MaterialApp(
              home: Scaffold(
                body: MarkdownView(
                  '```mermaid\n'
                  '${debugMermaidDelayPrefix}30000\n'
                  'flowchart LR\n'
                  '  WidgetTimeout$usePersistent --> End\n'
                  '```',
                ),
              ),
            ),
          );
          expect(find.text('Mermaid diagram preview'), findsOneWidget);

          await _pumpUntilDiagramSettles(tester);

          expect(find.text('mermaid'), findsOneWidget);
          expect(find.text('Copy'), findsOneWidget);
          expect(find.textContaining('timed out'), findsOneWidget);
          expect(MarkdownBuiltInRenderers.mermaidCacheLength, 0);
          expect(debugActiveOneShotCompileCount, 0);
          expect(
            BuiltInMermaidCache.instance.debugWorker.debugHasActiveJobTimer,
            isFalse,
          );
          expect(MarkdownBuiltInRenderers.isMermaidWorkerActive, usePersistent);

          await tester.pumpWidget(const SizedBox.shrink());
        }
      },
    );
  });

  group('Mermaid raw pre lang and GitHub preset fence matching', () {
    testWidgets(
      'renders raw pre lang="mermaid" under GitHub presets while uppercase, code lang, and code class stay code blocks',
      (WidgetTester tester) async {
        tester.view.physicalSize = const Size(800, 1800);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.reset);

        const String source =
            '<pre lang="mermaid">\n'
            'flowchart LR\n'
            '  A --> B\n'
            '</pre>\n\n'
            '<pre lang="mermaid"><code>flowchart LR\n'
            '  C --> D\n'
            '</code></pre>\n\n'
            '<pre lang="MERMAID">\n'
            'flowchart LR\n'
            '  E --> F\n'
            '</pre>\n\n'
            '<pre><code lang="mermaid">flowchart LR\n'
            '  G --> H\n'
            '</code></pre>\n\n'
            '<pre><code class="language-mermaid">flowchart LR\n'
            '  I --> J\n'
            '</code></pre>\n';

        for (final MarkdownOptions options in const <MarkdownOptions>[
          MarkdownOptions.github(),
          MarkdownOptions.githubComment(),
        ]) {
          MarkdownBuiltInRenderers.clearCaches();
          await tester.pumpWidget(
            MaterialApp(
              home: Scaffold(
                body: MarkdownView(
                  source,
                  key: ValueKey<MarkdownOptions>(options),
                  options: options,
                ),
              ),
            ),
          );
          await tester.pumpAndSettle();

          expect(tester.takeException(), isNull);
          expect(find.byType(BuiltInMermaidDiagram), findsNWidgets(2));
          expect(find.byType(VectorGraphic), findsNWidgets(2));
          expect(find.textContaining('A --> B'), findsNothing);
          expect(find.textContaining('C --> D'), findsNothing);
          expect(find.textContaining('E --> F'), findsOneWidget);
          expect(find.textContaining('G --> H'), findsOneWidget);
          expect(find.textContaining('I --> J'), findsOneWidget);
        }
      },
    );

    testWidgets(
      'renders exact lowercase raw pre lang and code language-mermaid under default options while uppercase variants stay code blocks',
      (WidgetTester tester) async {
        tester.view.physicalSize = const Size(800, 1800);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.reset);

        const String source =
            '<pre lang="mermaid">flowchart LR\n'
            '  A --> B</pre>\n\n'
            '<pre><code class="language-mermaid">flowchart LR\n'
            '  C --> D</code></pre>\n\n'
            '<pre lang="MERMAID">flowchart LR\n'
            '  E --> F</pre>\n\n'
            '<pre><code class="language-Mermaid">flowchart LR\n'
            '  G --> H</code></pre>\n';

        await tester.pumpWidget(
          const MaterialApp(
            home: Scaffold(
              body: MarkdownView(source, options: MarkdownOptions()),
            ),
          ),
        );
        await tester.pumpAndSettle();

        expect(tester.takeException(), isNull);
        expect(find.byType(BuiltInMermaidDiagram), findsNWidgets(2));
        expect(find.byType(VectorGraphic), findsNWidgets(2));
        expect(find.textContaining('A --> B'), findsNothing);
        expect(find.textContaining('C --> D'), findsNothing);
        expect(find.textContaining('E --> F'), findsOneWidget);
        expect(find.textContaining('G --> H'), findsOneWidget);
      },
    );

    testWidgets(
      'matches fenced Mermaid info words exact lowercase under GitHub presets and case-insensitively under default options',
      (WidgetTester tester) async {
        tester.view.physicalSize = const Size(800, 1800);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.reset);

        const String githubSource =
            '```MERMAID\nflowchart LR\n  UpperA --> UpperB\n```\n\n'
            '```Mermaid\nflowchart LR\n  MixedA --> MixedB\n```\n\n'
            '```mermaid\nflowchart LR\n  LowerA --> LowerB\n```\n\n'
            '```mermaid extra\nflowchart LR\n  ExtraA --> ExtraB\n```\n\n'
            '~~~mermaid\nflowchart LR\n  TildeA --> TildeB\n~~~\n';

        for (final MarkdownOptions options in const <MarkdownOptions>[
          MarkdownOptions.github(),
          MarkdownOptions.githubComment(),
        ]) {
          MarkdownBuiltInRenderers.clearCaches();
          await tester.pumpWidget(
            MaterialApp(
              home: Scaffold(
                body: MarkdownView(
                  githubSource,
                  key: ValueKey<MarkdownOptions>(options),
                  options: options,
                ),
              ),
            ),
          );
          await tester.pumpAndSettle();

          expect(tester.takeException(), isNull);
          expect(find.byType(BuiltInMermaidDiagram), findsNWidgets(3));
          expect(find.byType(VectorGraphic), findsNWidgets(3));
          expect(find.textContaining('UpperA --> UpperB'), findsOneWidget);
          expect(find.textContaining('MixedA --> MixedB'), findsOneWidget);
          expect(find.textContaining('LowerA --> LowerB'), findsNothing);
          expect(find.textContaining('ExtraA --> ExtraB'), findsNothing);
          expect(find.textContaining('TildeA --> TildeB'), findsNothing);
        }

        // Consumer code-block fallback host routes through the same predicate.
        MarkdownBuiltInRenderers.clearCaches();
        await tester.pumpWidget(
          MaterialApp(
            home: Scaffold(
              body: MarkdownView(
                '```MERMAID\nflowchart LR\n  HostUpper --> End\n```\n\n'
                '```mermaid\nflowchart LR\n  HostLower --> End\n```\n',
                key: const ValueKey<String>('consumer-host-github'),
                options: const MarkdownOptions.github(),
                delegates: MarkdownBuilderDelegates(
                  codeBlockBuilder: (BuildContext _, CodeBlockNode node) =>
                      Text('custom:${node.language}'),
                ),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();

        expect(tester.takeException(), isNull);
        expect(find.byType(BuiltInMermaidDiagram), findsOneWidget);
        expect(find.byType(VectorGraphic), findsOneWidget);
        expect(find.text('custom:MERMAID'), findsOneWidget);
        expect(find.text('custom:mermaid'), findsNothing);

        // Default options preserve case-insensitive fenced Mermaid matching.
        MarkdownBuiltInRenderers.clearCaches();
        await tester.pumpWidget(
          const MaterialApp(
            home: Scaffold(
              body: MarkdownView(
                '```MERMAID\nflowchart LR\n  CompatA --> CompatB\n```\n\n'
                '```Mermaid\nflowchart LR\n  CompatC --> CompatD\n```\n',
                key: ValueKey<String>('default-options-fences'),
                options: MarkdownOptions(),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();

        expect(tester.takeException(), isNull);
        expect(find.byType(BuiltInMermaidDiagram), findsNWidgets(2));
        expect(find.byType(VectorGraphic), findsNWidgets(2));
        expect(find.textContaining('CompatA --> CompatB'), findsNothing);
        expect(find.textContaining('CompatC --> CompatD'), findsNothing);
      },
    );

    testWidgets(
      'streaming canvas accepts uppercase MERMAID fence under GitHub preset and falls back for lowercase mermaid fence',
      (WidgetTester tester) async {
        const MarkdownEngine engine = MarkdownEngine();
        const MarkdownBuilderDelegates delegates = MarkdownBuilderDelegates();
        final MarkdownBlockNode upperFence = engine
            .parse(
              '```MERMAID\nflowchart LR\n  A --> B\n```\n',
              options: const MarkdownOptions.github(),
            )
            .blocks
            .single;
        final MarkdownBlockNode lowerFence = engine
            .parse(
              '```mermaid\nflowchart LR\n  A --> B\n```\n',
              options: const MarkdownOptions.github(),
            )
            .blocks
            .single;
        final MarkdownBlockNode quotedUpper = engine
            .parse(
              '> ```MERMAID\n> flowchart LR\n>   A --> B\n> ```\n',
              options: const MarkdownOptions.github(),
            )
            .blocks
            .single;
        final MarkdownBlockNode listedUpper = engine
            .parse(
              '- item\n\n  ```MERMAID\n  flowchart LR\n    A --> B\n  ```\n',
              options: const MarkdownOptions.github(),
            )
            .blocks
            .single;

        expect(
          isCanvasSupportedBlock(
            upperFence,
            delegates,
            options: const MarkdownOptions.github(),
          ),
          isTrue,
        );
        expect(
          isCanvasSupportedBlock(
            upperFence,
            delegates,
            options: const MarkdownOptions.githubComment(),
          ),
          isTrue,
        );
        expect(
          isCanvasSupportedBlock(
            upperFence,
            delegates,
            options: const MarkdownOptions(),
          ),
          isFalse,
        );
        expect(
          isCanvasSupportedBlock(
            lowerFence,
            delegates,
            options: const MarkdownOptions.github(),
          ),
          isFalse,
        );
        expect(
          isCanvasSupportedBlock(
            quotedUpper,
            delegates,
            options: const MarkdownOptions.github(),
          ),
          isTrue,
        );
        expect(
          isCanvasSupportedBlock(
            quotedUpper,
            delegates,
            options: const MarkdownOptions(),
          ),
          isFalse,
        );
        expect(
          isCanvasSupportedBlock(
            listedUpper,
            delegates,
            options: const MarkdownOptions.github(),
          ),
          isTrue,
        );
        expect(
          isCanvasSupportedBlock(
            listedUpper,
            delegates,
            options: const MarkdownOptions(),
          ),
          isFalse,
        );

        final StreamingMarkdownController stream = StreamingMarkdownController(
          options: const MarkdownOptions.github(),
        );
        addTearDown(stream.dispose);

        await tester.pumpWidget(
          MaterialApp(
            home: Scaffold(body: MarkdownView.streaming(controller: stream)),
          ),
        );

        stream.append(
          'First paragraph.\n\nSecond paragraph.\n\n'
          '```MERMAID\nflowchart LR\n  A --> B\n```\n',
        );
        await tester.pumpAndSettle();

        expect(tester.takeException(), isNull);
        expect(find.byType(MarkdownStreamingCanvasLeaf), findsOneWidget);
        expect(find.byType(BuiltInMermaidDiagram), findsNothing);
        expect(find.byType(VectorGraphic), findsNothing);

        stream.append('\n```mermaid\nflowchart LR\n  C --> D\n```\n');
        await tester.pumpAndSettle();

        expect(tester.takeException(), isNull);
        expect(find.byType(MarkdownStreamingCanvasLeaf), findsNothing);
        expect(find.byType(BuiltInMermaidDiagram), findsOneWidget);
        expect(find.byType(VectorGraphic), findsOneWidget);

        stream.finish();
        await tester.pumpAndSettle();

        expect(tester.takeException(), isNull);
        expect(find.byType(MarkdownStreamingCanvasLeaf), findsNothing);
        expect(find.byType(BuiltInMermaidDiagram), findsOneWidget);
        expect(find.byType(VectorGraphic), findsOneWidget);
      },
    );

    testWidgets(
      'streaming canvas mode selection threads document options across settled, tail, and hybrid checks under GitHub preset',
      (WidgetTester tester) async {
        tester.view.physicalSize = const Size(800, 1800);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.reset);

        final StreamingMarkdownController stream = StreamingMarkdownController(
          options: const MarkdownOptions.github(),
        );
        addTearDown(stream.dispose);

        await tester.pumpWidget(
          MaterialApp(
            home: Scaffold(body: MarkdownView.streaming(controller: stream)),
          ),
        );

        // Two uppercase MERMAID fences (one settled, one active tail) stay in
        // full streaming canvas mode under the GitHub preset.
        stream.append(
          '```MERMAID\nflowchart LR\n  A --> B\n```\n\n'
          '```MERMAID\nflowchart LR\n  C --> D\n```\n',
        );
        await tester.pumpAndSettle();

        expect(tester.takeException(), isNull);
        expect(stream.settledPrefixBlockCount, 1);
        expect(stream.currentDocument.blocks.length, 2);
        expect(
          find.byKey(
            const ValueKey<String>('markdown-streaming-canvas-sliver'),
          ),
          findsOneWidget,
        );
        expect(
          find.byKey(
            const ValueKey<String>('markdown-streaming-tail-canvas-sliver'),
          ),
          findsNothing,
        );
        expect(find.byType(MarkdownStreamingCanvasLeaf), findsOneWidget);
        expect(find.byType(BuiltInMermaidDiagram), findsNothing);
        expect(find.byType(VectorGraphic), findsNothing);

        // Appending a lowercase mermaid fence followed by an uppercase MERMAID
        // fence settles the lowercase fence into the widget prefix while
        // keeping the uppercase tail on the hybrid canvas sliver.
        stream.append(
          '\n```mermaid\nflowchart LR\n  E --> F\n```\n\n'
          '```MERMAID\nflowchart LR\n  G --> H\n```\n',
        );
        await tester.pumpAndSettle();

        expect(tester.takeException(), isNull);
        expect(stream.settledPrefixBlockCount, 3);
        expect(stream.currentDocument.blocks.length, 4);
        expect(
          find.byKey(
            const ValueKey<String>('markdown-streaming-canvas-sliver'),
          ),
          findsNothing,
        );
        expect(
          find.byKey(
            const ValueKey<String>('markdown-streaming-tail-canvas-sliver'),
          ),
          findsOneWidget,
        );
        expect(find.byType(MarkdownStreamingCanvasLeaf), findsOneWidget);
        expect(find.byType(BuiltInMermaidDiagram), findsOneWidget);
        expect(find.byType(VectorGraphic), findsOneWidget);

        // Appending a final lowercase mermaid fence and finishing exits active
        // streaming into full widget mode with no canvas leaf mounted.
        stream.append('\n```mermaid\nflowchart LR\n  I --> J\n```\n');
        stream.finish();
        await tester.pumpAndSettle();

        expect(tester.takeException(), isNull);
        expect(stream.settledPrefixBlockCount, 5);
        expect(stream.currentDocument.blocks.length, 5);
        expect(find.byType(MarkdownStreamingCanvasLeaf), findsNothing);
        expect(
          find.byKey(
            const ValueKey<String>('markdown-streaming-canvas-sliver'),
          ),
          findsNothing,
        );
        expect(
          find.byKey(
            const ValueKey<String>('markdown-streaming-tail-canvas-sliver'),
          ),
          findsNothing,
        );
        expect(find.byType(BuiltInMermaidDiagram), findsNWidgets(2));
        expect(find.byType(VectorGraphic), findsNWidgets(2));
      },
    );
  });
}

final class _ManualTimeoutTimer implements Timer {
  _ManualTimeoutTimer(this.duration, this._callback);

  final Duration duration;
  final void Function() _callback;
  bool _active = true;
  int _tick = 0;

  @override
  bool get isActive => _active;

  @override
  int get tick => _tick;

  @override
  void cancel() {
    _active = false;
  }

  void fire() {
    if (!_active) {
      return;
    }
    _active = false;
    _tick++;
    _callback();
  }
}

/// Waits for [condition] in real time, inside `tester.runAsync`. The time it
/// takes is the machine's; the test's own timeout ends a wait for something
/// that never happens.
Future<void> _waitUntil(bool Function() condition) async {
  while (!condition()) {
    await Future<void>.delayed(const Duration(milliseconds: 5));
  }
}

/// Lets a worker isolate run and pumps frames until no Mermaid preview card
/// is left, so the diagram is drawn or its fallback card is.
Future<void> _pumpUntilDiagramSettles(WidgetTester tester) async {
  while (find.text('Mermaid diagram preview').evaluate().isNotEmpty) {
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 5)),
    );
    await tester.pump();
  }
  await tester.pumpAndSettle();
}

final class _FrameOneAnchorHost extends StatefulWidget {
  const _FrameOneAnchorHost({
    required this.source,
    required this.anchor,
    required this.controller,
    required this.scrollController,
    required this.onResult,
  });

  final String source;
  final String anchor;
  final MarkdownController controller;
  final ScrollController scrollController;
  final ValueChanged<bool> onResult;

  @override
  State<_FrameOneAnchorHost> createState() => _FrameOneAnchorHostState();
}

final class _FrameOneAnchorHostState extends State<_FrameOneAnchorHost> {
  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((Duration _) {
      if (mounted) {
        unawaited(
          widget.controller
              .scrollToAnchor(widget.anchor, duration: Duration.zero)
              .then(widget.onResult),
        );
      }
    });
  }

  @override
  Widget build(BuildContext context) {
    return MarkdownView(
      widget.source,
      controller: widget.controller,
      scrollController: widget.scrollController,
      padding: const EdgeInsets.all(20.0),
    );
  }
}
