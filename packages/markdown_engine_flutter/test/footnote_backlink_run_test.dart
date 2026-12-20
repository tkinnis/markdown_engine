import 'dart:io';
import 'dart:ui' as ui show TextBox;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:markdown_engine_flutter/markdown_engine_flutter.dart';
import 'package:markdown_engine_flutter/src/design_values.dart'
    show kMarkdownSymbolFontFallback, withSymbolFallback;
import 'package:markdown_engine_flutter/src/fast_text.dart'
    show MarkdownTextLeaf, markdownTextLayoutOf;
import 'package:markdown_engine_flutter/src/rendered_alignment.dart'
    show alignLeavesToRenderedText, markdownPlaceholderCharacter;
import 'package:markdown_engine_flutter/src/text_layout.dart'
    show MarkdownTextLayout;

const String _arrow = '↩';

const String _png =
    'data:image/png;base64,iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADU'
    'lEQVR42mNkYPhfDwAChwGA60e6kgAAAABJRU5ErkJggg==';

const MarkdownOptions _dataImages = MarkdownOptions(
  urlPolicy: MarkdownUrlPolicy.strict(allowSafeImageDataUrls: true),
);

const MarkdownOptions _github = MarkdownOptions.github(
  urlPolicy: MarkdownUrlPolicy.strict(allowSafeImageDataUrls: true),
);

const MarkdownEngine _engine = MarkdownEngine();

/// The code fallback list with the symbol faces before its trailing generic.
const List<String> _expectedArrowFallback = <String>[
  'SF Mono',
  'Menlo',
  'Consolas',
  'Roboto Mono',
  'Apple Symbols',
  'Segoe UI Symbol',
  'DejaVu Sans',
  'Noto Sans Symbols 2',
  'monospace',
];

bool _robotoLoaded = false;

/// Loads Roboto from the Flutter SDK's material fonts, a face whose `↩`
/// advance differs from the Ahem em, so the arrow's advance tells which
/// family drew it.
Future<void> _loadRoboto(WidgetTester tester) async {
  if (_robotoLoaded) {
    return;
  }
  File? fontFile;
  final String? root = Platform.environment['FLUTTER_ROOT'];
  final List<Directory> starts = <Directory>[
    if (root != null && root.isNotEmpty) Directory(root),
    File(Platform.resolvedExecutable).parent,
  ];
  for (final Directory start in starts) {
    Directory current = start;
    for (int i = 0; i < 12 && fontFile == null; i++) {
      for (final String sub in <String>[
        'bin/cache/artifacts/material_fonts',
        'cache/artifacts/material_fonts',
      ]) {
        final File candidate = File('${current.path}/$sub/Roboto-Regular.ttf');
        if (candidate.existsSync()) {
          fontFile = candidate;
          break;
        }
      }
      if (current.parent.path == current.path) {
        break;
      }
      current = current.parent;
    }
    if (fontFile != null) {
      break;
    }
  }
  expect(fontFile, isNotNull, reason: 'Roboto-Regular.ttf in the Flutter SDK');
  await tester.runAsync(() async {
    final Uint8List bytes = await fontFile!.readAsBytes();
    final FontLoader loader = FontLoader('Roboto')
      ..addFont(Future<ByteData>.value(ByteData.sublistView(bytes)));
    await loader.load();
  });
  _robotoLoaded = true;
}

MarkdownThemeData _ahemTheme({
  String? fontFamily = 'Ahem',
  String codeFontFamily = 'Ahem',
  double footnoteFontScale = 1.0,
  Color? findMatchColor,
  Color? currentFindMatchColor,
}) => const MarkdownThemeData.light().copyWith(
  fontFamily: fontFamily,
  codeFontFamily: codeFontFamily,
  fontSize: 16.0,
  lineHeight: 1.25,
  findMatchColor: findMatchColor,
  currentFindMatchColor: currentFindMatchColor,
  blockMetrics: MarkdownBlockMetrics(footnoteFontScale: footnoteFontScale),
);

Future<void> _pump(
  WidgetTester tester,
  String source, {
  MarkdownThemeData? theme,
  MarkdownOptions options = const MarkdownOptions(),
  double width = 600.0,
  double height = 400.0,
  TextDirection textDirection = TextDirection.ltr,
  MarkdownController? controller,
  bool selectable = false,
}) async {
  await tester.pumpWidget(
    MaterialApp(
      home: Scaffold(
        body: Directionality(
          textDirection: textDirection,
          child: Align(
            alignment: Alignment.topLeft,
            child: SizedBox(
              width: width,
              height: height,
              child: MarkdownView(
                source,
                key: UniqueKey(),
                options: options,
                theme: theme,
                controller: controller,
                padding: EdgeInsets.zero,
                selectable: selectable,
              ),
            ),
          ),
        ),
      ),
    ),
  );
  await tester.pump();
  expect(tester.takeException(), isNull);
}

/// The paragraph render object whose text holds the back-link arrow.
RenderParagraph _backLinkParagraph(WidgetTester tester) {
  final Set<RenderObject> seen = Set<RenderObject>.identity();
  final List<RenderParagraph> found = <RenderParagraph>[
    for (final RenderObject ro in tester.allRenderObjects)
      if (seen.add(ro) &&
          ro is RenderParagraph &&
          ro.text.toPlainText(includeSemanticsLabels: false).contains(_arrow))
        ro,
  ];
  expect(found, hasLength(1), reason: 'one paragraph holds the back-links');
  return found.single;
}

/// The content leaves whose text holds the back-link arrow.
List<MarkdownTextLeaf> _backLinkLeaves(WidgetTester tester) {
  final Set<RenderObject> seen = Set<RenderObject>.identity();
  return <MarkdownTextLeaf>[
    for (final RenderObject ro in tester.allRenderObjects)
      if (seen.add(ro) &&
          ro is MarkdownTextLeaf &&
          (ro as MarkdownTextLeaf).isContentLeaf &&
          (ro as MarkdownTextLeaf).leafText.contains(_arrow))
        ro as MarkdownTextLeaf,
  ];
}

void _collectTextSpans(InlineSpan span, List<TextSpan> out) {
  if (span is TextSpan) {
    out.add(span);
    final List<InlineSpan>? children = span.children;
    if (children != null) {
      for (final InlineSpan child in children) {
        _collectTextSpans(child, out);
      }
    }
  }
}

/// Each text span in [root] with the style it inherits from its ancestors.
List<(TextSpan, TextStyle)> _resolvedTextSpans(InlineSpan root) {
  final List<(TextSpan, TextStyle)> out = <(TextSpan, TextStyle)>[];
  void visit(InlineSpan span, TextStyle inherited) {
    if (span is! TextSpan) {
      return;
    }
    final TextStyle style = span.style == null
        ? inherited
        : inherited.merge(span.style);
    out.add((span, style));
    final List<InlineSpan>? children = span.children;
    if (children != null) {
      for (final InlineSpan child in children) {
        visit(child, style);
      }
    }
  }

  visit(root, const TextStyle());
  return out;
}

/// The offsets of every arrow in [rp]'s text.
List<int> _arrowOffsets(RenderParagraph rp) {
  final String plain = rp.text.toPlainText(includeSemanticsLabels: false);
  return <int>[
    for (int i = 0; i < plain.length; i++)
      if (plain[i] == _arrow) i,
  ];
}

Rect _boxOf(RenderParagraph rp, int start, int end) {
  final List<ui.TextBox> boxes = rp.getBoxesForSelection(
    TextSelection(baseOffset: start, extentOffset: end),
  );
  expect(boxes, isNotEmpty);
  return boxes.first.toRect();
}

Offset _globalCenterOfArrow(RenderParagraph rp, int nth) {
  final int offset = _arrowOffsets(rp)[nth];
  return rp.localToGlobal(_boxOf(rp, offset, offset + 1).center);
}

FootnoteDefinitionNode _onlyDefinition(MarkdownDocument doc) =>
    doc.blocks.whereType<FootnoteSectionNode>().single.definitions.single;

String _renderedFootnoteText(MarkdownDocument doc) =>
    doc.renderedTextOf(doc.blocks.whereType<FootnoteSectionNode>().single).text;

void main() {
  group('withSymbolFallback', () {
    // Mutations: append the symbol faces after 'monospace'; put them ahead of
    // the code faces; repeat a face the list already holds.
    test('inserts the symbol faces before a trailing monospace, in order', () {
      expect(kMarkdownSymbolFontFallback, <String>[
        'Apple Symbols',
        'Segoe UI Symbol',
        'DejaVu Sans',
        'Noto Sans Symbols 2',
      ]);
      expect(
        withSymbolFallback(MarkdownThemeData.defaultCodeFontFallback),
        _expectedArrowFallback,
      );
      expect(withSymbolFallback(const <String>['Menlo']), <String>[
        'Menlo',
        ...kMarkdownSymbolFontFallback,
      ]);
      expect(
        withSymbolFallback(const <String>['Apple Symbols', 'monospace']),
        <String>[
          'Apple Symbols',
          'Segoe UI Symbol',
          'DejaVu Sans',
          'Noto Sans Symbols 2',
          'monospace',
        ],
      );
    });
  });

  group('footnote back-link run', () {
    // Mutations: append the symbol faces after 'monospace'; put them ahead
    // of the code faces; draw the arrow in the note's body family; draw the
    // occurrence number in the code family; keep the w600 arrow weight.
    testWidgets(
      '[difference: footnote-arrow-font] draws the arrow in the code family with the symbol faces before monospace, and the occurrence number in the body family at the script scale',
      (WidgetTester tester) async {
        await _loadRoboto(tester);
        final MarkdownThemeData theme = _ahemTheme(
          fontFamily: 'Roboto',
          footnoteFontScale: 0.9,
        );
        await _pump(
          tester,
          'Cite[^1] again[^1].\n\n[^1]: See note.\n',
          theme: theme,
        );
        final RenderParagraph rp = _backLinkParagraph(tester);
        final List<(TextSpan, TextStyle)> spans = _resolvedTextSpans(rp.text);
        final List<TextStyle> arrowStyles = <TextStyle>[
          for (final (TextSpan span, TextStyle style) in spans)
            if (span.text == _arrow) style,
        ];
        expect(arrowStyles, hasLength(2));
        final double noteSize = 16.0 * 0.9;
        for (final TextStyle style in arrowStyles) {
          expect(style.fontFamily, 'Ahem');
          expect(style.fontFamilyFallback, _expectedArrowFallback);
          expect(style.fontSize, closeTo(noteSize, 0.001));
          expect(style.fontWeight, isNot(FontWeight.w600));
          expect(style.decoration, TextDecoration.none);
          expect(style.color, theme.effectiveLinkColor);
          expect(style.height, theme.lineHeight);
        }
        final List<TextStyle> numberStyles = <TextStyle>[
          for (final (TextSpan span, TextStyle style) in spans)
            if (span.text == '2') style,
        ];
        expect(numberStyles, hasLength(1));
        expect(numberStyles.single.fontFamily, 'Roboto');
        expect(
          numberStyles.single.fontSize,
          closeTo(noteSize * theme.chromeMetrics.scriptFontScale, 0.001),
        );
        expect(numberStyles.single.color, theme.effectiveLinkColor);

        // The arrow's advance is the code family's: one Ahem em at 16 px,
        // where the body family (Roboto) draws a narrower glyph.
        await _pump(
          tester,
          'Cite[^1].\n\n[^1]: See note.\n',
          theme: _ahemTheme(fontFamily: 'Roboto'),
        );
        final RenderParagraph emRp = _backLinkParagraph(tester);
        final int arrowAt = _arrowOffsets(emRp).single;
        expect(_boxOf(emRp, arrowAt, arrowAt + 1).width, closeTo(16.0, 0.5));
      },
    );

    // Mutation: keep a leading padding or widget gap before each back-link
    // (the wrapped line then starts inset from the paragraph's start edge).
    testWidgets(
      'a back-link that wraps starts its line at the paragraph start edge, in ltr and rtl',
      (WidgetTester tester) async {
        for (final TextDirection direction in TextDirection.values) {
          await _pump(
            tester,
            'a[^1] b[^1] c[^1] d[^1] e[^1] f[^1]\n\n'
            '[^1]: ${direction == TextDirection.ltr ? 'Words that fill line one.' : 'كلمات تملأ السطر الأول هنا.'}\n',
            theme: _ahemTheme(),
            width: 560.0,
            textDirection: direction,
          );
          final RenderParagraph rp = _backLinkParagraph(tester);
          final String plain = rp.text.toPlainText(
            includeSemanticsLabels: false,
          );
          final double top0 = _boxOf(rp, 0, 1).top;
          const double halfLine = 16.0 * 1.25 / 2;
          bool onLine1(int offset) {
            final List<ui.TextBox> boxes = rp.getBoxesForSelection(
              TextSelection(baseOffset: offset, extentOffset: offset + 1),
            );
            return boxes.isNotEmpty && boxes.first.top < top0 + halfLine;
          }

          double line1Left = double.infinity;
          double line1Right = double.negativeInfinity;
          for (int i = 0; i < plain.length; i++) {
            if (plain[i] == ' ' || !onLine1(i)) {
              continue;
            }
            final Rect box = _boxOf(rp, i, i + 1);
            if (box.left < line1Left) {
              line1Left = box.left;
            }
            if (box.right > line1Right) {
              line1Right = box.right;
            }
          }
          final List<int> arrows = _arrowOffsets(rp);
          expect(
            onLine1(arrows.first),
            isTrue,
            reason: '$direction: the first back-link stays on line one',
          );
          final List<int> wrapped = <int>[
            for (final int offset in arrows)
              if (!onLine1(offset)) offset,
          ];
          expect(
            wrapped,
            isNotEmpty,
            reason: '$direction: the back-links wrap onto a second line',
          );
          final Rect first = _boxOf(rp, wrapped.first, wrapped.first + 1);
          if (direction == TextDirection.ltr) {
            expect(first.left, closeTo(line1Left, 0.5));
          } else {
            expect(first.right, closeTo(line1Right, 0.5));
          }
        }
      },
    );

    // Mutations: drop the separating ' '; keep U+FE0E after the arrow; put
    // the label in TextSpan.semanticsLabel (the find highlight then skips the
    // arrow); drop the occurrence number's shifted run.
    testWidgets(
      'the leaf text equals the rendered text, a find for the arrow paints both arrows, and the occurrence number is raised',
      (WidgetTester tester) async {
        const String source = 'Cite[^1] again[^1].\n\n[^1]: See note.\n';
        const Color match = Color(0xFF00CC44);
        const Color current = Color(0xFFCC4400);
        final MarkdownThemeData theme = const MarkdownThemeData.light()
            .copyWith(findMatchColor: match, currentFindMatchColor: current);
        final MarkdownController controller = MarkdownController();
        addTearDown(controller.dispose);
        await _pump(tester, source, theme: theme, controller: controller);

        final MarkdownDocument doc = _engine.parse(source);
        final String rendered = _renderedFootnoteText(doc);
        expect(
          rendered,
          'See note. $_arrow $_arrow'
          '2',
        );

        final List<MarkdownTextLeaf> leaves = _backLinkLeaves(tester);
        expect(leaves, hasLength(1));
        final String leafText = leaves.single.leafText;
        expect(
          leafText,
          'See note. $_arrow $_arrow'
          '2',
        );
        expect(leafText, rendered);
        expect(leafText, isNot(contains('︎')));
        expect(
          alignLeavesToRenderedText(rendered, <String>[leafText]),
          isNotNull,
        );

        final RenderParagraph rp = _backLinkParagraph(tester);
        final int numberAt = rp.text
            .toPlainText(includeSemanticsLabels: false)
            .lastIndexOf('2');
        final MarkdownTextLayout layout = markdownTextLayoutOf(rp)!;
        final ui.TextBox unshifted = layout
            .boxesForRange(numberAt, numberAt + 1)
            .first;
        final ui.TextBox shifted = rp
            .getBoxesForSelection(
              TextSelection(baseOffset: numberAt, extentOffset: numberAt + 1),
            )
            .first;
        final double noteSize =
            theme.fontSize * theme.blockMetrics.footnoteFontScale;
        expect(
          shifted.top - unshifted.top,
          closeTo(
            -theme.chromeMetrics.superscriptOffsetFactor * noteSize,
            0.25,
          ),
        );

        final List<MarkdownTextMatch> matches = controller.find(_arrow);
        expect(matches, hasLength(2));
        controller.setHighlights(matches);
        await tester.pump();
        final List<TextSpan> painted = <TextSpan>[];
        _collectTextSpans(_backLinkParagraph(tester).text, painted);
        final List<Color?> arrowFills = <Color?>[
          for (final TextSpan span in painted)
            if (span.text == _arrow) span.style?.backgroundColor,
        ];
        expect(arrowFills, hasLength(2));
        for (final Color? fill in arrowFills) {
          expect(fill, anyOf(match, current));
        }
      },
    );

    // Mutations: restore the standalone-media exception (the image-only note
    // then puts its back-link on a line of its own); pass leadingSpace: true
    // for the anchor-only note or for afterLastBlock.
    testWidgets(
      'placement and the leading space follow the definition: own line after a block that is not a bullet list or alone, in the run after a bullet list, no space after a lineless paragraph, one space after an image',
      (WidgetTester tester) async {
        final List<({String label, String source})>
        ownLine = <({String label, String source})>[
          (
            label: 'code last',
            source:
                'Ref[^1]\n\n[^1]: Intro.\n\n    ```dart\n    x();\n    ```\n',
          ),
          (
            label: 'ordered list last',
            source: 'Ref[^1]\n\n[^1]: Intro.\n\n    1. a\n    2. b\n',
          ),
          (label: 'empty', source: 'Ref[^1]\n\n[^1]:\n'),
        ];
        for (final ({String label, String source}) c in ownLine) {
          final MarkdownDocument doc = _engine.parse(c.source);
          expect(_onlyDefinition(doc).children.isEmpty, c.label == 'empty');
          await _pump(tester, c.source);
          expect(find.byType(Wrap), findsNothing, reason: c.label);
          final List<MarkdownTextLeaf> leaves = _backLinkLeaves(tester);
          expect(leaves, hasLength(1), reason: c.label);
          expect(leaves.single.leafText, _arrow, reason: c.label);
          expect(
            _renderedFootnoteText(doc).endsWith('\n$_arrow') ||
                _renderedFootnoteText(doc) == _arrow,
            isTrue,
            reason: c.label,
          );
        }

        final List<({String label, String source, MarkdownOptions options})>
        lineless = <({String label, String source, MarkdownOptions options})>[
          (
            label: 'anchor only',
            source: 'Ref[^1]\n\n[^1]: <a id="x"></a>\n',
            options: const MarkdownOptions(),
          ),
          (
            label: 'floated image only',
            source: 'Ref[^1]\n\n[^1]: <img align="left" src="$_png">\n',
            options: _github,
          ),
        ];
        for (final ({String label, String source, MarkdownOptions options}) c
            in lineless) {
          final MarkdownDocument doc = _engine.parse(
            c.source,
            options: c.options,
          );
          final String rendered = _renderedFootnoteText(doc);
          expect(rendered, _arrow, reason: c.label);
          await _pump(tester, c.source, options: c.options);
          final List<MarkdownTextLeaf> leaves = _backLinkLeaves(tester);
          expect(leaves, hasLength(1), reason: c.label);
          final String leafText = leaves.single.leafText;
          expect(
            leafText.replaceAll(markdownPlaceholderCharacter, ''),
            _arrow,
            reason: c.label,
          );
          expect(
            alignLeavesToRenderedText(rendered, <String>[leafText]),
            isNotNull,
            reason: c.label,
          );
        }

        // After a last bullet list, drawn as an inline block, the back-links
        // follow the list in its run, after a space that is not text.
        const String listLast = 'Ref[^1]\n\n[^1]: Intro.\n\n    - a\n    - b\n';
        final String listRendered = _renderedFootnoteText(
          _engine.parse(listLast),
        );
        expect(listRendered.endsWith('\n$_arrow'), isTrue);
        await _pump(tester, listLast);
        expect(find.byType(Wrap), findsNothing);
        final List<MarkdownTextLeaf> listLeaves = _backLinkLeaves(tester);
        expect(listLeaves, hasLength(1));
        expect(
          listLeaves.single.leafText,
          '$markdownPlaceholderCharacter$_arrow',
        );
        expect(
          alignLeavesToRenderedText(listRendered, <String>[
            listLeaves.single.leafText,
          ]),
          isNotNull,
        );

        const String imageOnly = 'Ref[^1]\n\n[^1]: ![]($_png)\n';
        final MarkdownDocument imageDoc = _engine.parse(
          imageOnly,
          options: _dataImages,
        );
        final String imageRendered = _renderedFootnoteText(imageDoc);
        expect(imageRendered, ' $_arrow');
        await _pump(tester, imageOnly, options: _dataImages);
        final List<MarkdownTextLeaf> imageLeaves = _backLinkLeaves(tester);
        expect(imageLeaves, hasLength(1));
        final String imageLeafText = imageLeaves.single.leafText;
        expect(imageLeafText, '$markdownPlaceholderCharacter $_arrow');
        expect(
          imageLeafText.replaceAll(markdownPlaceholderCharacter, ''),
          ' $_arrow',
        );
        expect(
          alignLeavesToRenderedText(imageRendered, <String>[imageLeafText]),
          isNotNull,
        );
        final RenderParagraph imageRp = _backLinkParagraph(tester);
        final int arrowAt = _arrowOffsets(imageRp).single;
        final Rect imageRect = tester.getRect(find.byType(Image));
        final Rect arrowRect = _boxOf(
          imageRp,
          arrowAt,
          arrowAt + 1,
        ).shift(imageRp.localToGlobal(Offset.zero));
        expect(arrowRect.left, greaterThanOrEqualTo(imageRect.right));
        expect(arrowRect.bottom, greaterThan(imageRect.top));
        expect(arrowRect.top, lessThan(imageRect.bottom));
      },
    );

    // Mutations: drop the backLink kind from the focusable controls or from
    // the semantics assembly; reveal the reference anchor without its rect.
    testWidgets(
      'Tab reaches each back-link in order as a focused link, and Enter reveals its reference line inside a 60-line paragraph',
      (WidgetTester tester) async {
        final StringBuffer tall = StringBuffer();
        for (int line = 1; line <= 60; line++) {
          final String body = line == 1 || line == 30
              ? 'Line $line cites[^1]'
              : 'Line $line filler';
          tall.write(line < 60 ? '$body\\\n' : '$body\n\n');
        }
        tall.writeln('[^1]: The note.');
        final MarkdownController controller = MarkdownController();
        final ScrollController scrollController = ScrollController();
        addTearDown(() {
          controller.dispose();
          scrollController.dispose();
        });
        final GlobalKey viewportKey = GlobalKey();
        final SemanticsHandle semantics = tester.ensureSemantics();
        try {
          await tester.pumpWidget(
            MaterialApp(
              home: Scaffold(
                body: Align(
                  alignment: Alignment.topLeft,
                  child: SizedBox(
                    key: viewportKey,
                    width: 400.0,
                    height: 200.0,
                    child: FocusTraversalGroup(
                      policy: ReadingOrderTraversalPolicy(),
                      child: MarkdownView(
                        tall.toString(),
                        controller: controller,
                        scrollController: scrollController,
                        theme: _ahemTheme(),
                        cacheExtent: 4000.0,
                        selectable: false,
                      ),
                    ),
                  ),
                ),
              ),
            ),
          );
          await tester.pumpAndSettle();

          bool focused(String label) {
            final Iterable<SemanticsNode> nodes = find.semantics
                .byLabel(label)
                .evaluate();
            return nodes.length == 1 &&
                isSemantics(isFocused: true)
                    .matches(nodes.single, <Object?, Object?>{});
          }

          int presses = 0;
          while (!focused('Back to footnote reference 1') && presses < 8) {
            await tester.sendKeyEvent(LogicalKeyboardKey.tab);
            await tester.pumpAndSettle();
            presses++;
          }
          expect(
            find.semantics
                .byLabel('Back to footnote reference 1')
                .evaluate()
                .single,
            isSemantics(
              isLink: true,
              isButton: false,
              isFocusable: true,
              isFocused: true,
            ),
          );
          await tester.sendKeyEvent(LogicalKeyboardKey.tab);
          await tester.pumpAndSettle();
          expect(
            find.semantics
                .byLabel('Back to footnote reference 1-2')
                .evaluate()
                .single,
            isSemantics(
              isLink: true,
              isButton: false,
              isFocusable: true,
              isFocused: true,
            ),
          );
          final Rect viewport = tester.getRect(find.byKey(viewportKey));
          Rect referenceRect() {
            final RenderParagraph tallRp = tester.renderObject<RenderParagraph>(
              find
                  .byWidgetPredicate(
                    (Widget w) =>
                        w is RichText &&
                        w.text
                            .toPlainText(includeSemanticsLabels: false)
                            .contains('Line 30 cites[1]'),
                  )
                  .first,
            );
            final String plain = tallRp.text.toPlainText(
              includeSemanticsLabels: false,
            );
            final int refAt = plain.indexOf('[1]', plain.indexOf('Line 30'));
            return _boxOf(
              tallRp,
              refAt,
              refAt + 3,
            ).shift(tallRp.localToGlobal(Offset.zero));
          }

          expect(
            referenceRect().bottom,
            lessThan(viewport.top),
            reason: 'the reference starts above the viewport',
          );

          await tester.sendKeyEvent(LogicalKeyboardKey.enter);
          await tester.pumpAndSettle();
          expect(tester.takeException(), isNull);
          final Rect revealed = referenceRect();
          expect(revealed.top, greaterThanOrEqualTo(viewport.top - 0.5));
          expect(revealed.bottom, lessThanOrEqualTo(viewport.bottom + 0.5));
        } finally {
          semantics.dispose();
        }
      },
    );

    // Mutation: tap the arrow and nothing navigates (no recognizer on the
    // arrow span).
    testWidgets('a tap on an arrow follows its back-link', (
      WidgetTester tester,
    ) async {
      final List<String> tapped = <String>[];
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: MarkdownView(
              'Cite[^1] again[^1].\n\n[^1]: See note.\n',
              delegates: MarkdownBuilderDelegates(
                onTapLink: (String href, String? title) => tapped.add(href),
              ),
              selectable: false,
            ),
          ),
        ),
      );
      await tester.pump();
      final RenderParagraph rp = _backLinkParagraph(tester);
      await tester.tapAt(_globalCenterOfArrow(rp, 1));
      await tester.pump();
      await tester.tapAt(_globalCenterOfArrow(rp, 0));
      await tester.pump();
      expect(tapped, <String>['#fnref-1-2', '#fnref-1']);
    });
  });

  group('export stylesheet', () {
    // Mutations: keep the back-link margin; drop the back-link's code stack
    // or its number's body stack; drop the footnote list rule.
    test('the back-link takes the code stack with the symbol faces, its number the body stack, and footnote bullet lists are inline blocks', () {
      final String css = const MarkdownThemeData.light().toCss();
      String rule(String selector) {
        final int start = css.indexOf('$selector {\n');
        expect(start, greaterThanOrEqualTo(0), reason: selector);
        return css.substring(start, css.indexOf('}', start) + 1);
      }

      String fontLine(String block) => block
          .split('\n')
          .singleWhere((String line) => line.contains('font-family:'))
          .trim();

      final String backref = rule('.footnote-backref');
      expect(backref, isNot(contains('margin')));
      expect(
        fontLine(backref),
        'font-family: "SF Mono", Menlo, Consolas, "Roboto Mono", '
        '"Apple Symbols", "Segoe UI Symbol", "DejaVu Sans", '
        '"Noto Sans Symbols 2", monospace;',
      );
      expect(
        fontLine(rule('.footnote-backref sup')),
        fontLine(rule('body, .markdown-body')),
      );
      expect(rule('.footnotes ol ul'), contains('display: inline-block;'));

      final String withCode = const MarkdownThemeData.light()
          .copyWith(codeFontFamily: 'Code Face')
          .toCss();
      expect(
        withCode,
        contains(
          'font-family: "Code Face", "SF Mono", Menlo, Consolas, '
          '"Roboto Mono", "Apple Symbols", "Segoe UI Symbol", '
          '"DejaVu Sans", "Noto Sans Symbols 2", monospace;',
        ),
      );
    });
  });
}
