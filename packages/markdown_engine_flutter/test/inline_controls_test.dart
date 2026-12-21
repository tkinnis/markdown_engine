import 'dart:math' as math;
import 'dart:ui' as ui show Image, TextBox;

import 'package:flutter/foundation.dart'
    show ValueListenable, debugDefaultTargetPlatformOverride;
import 'package:flutter/gestures.dart'
    show GestureRecognizer, PointerDeviceKind, TapGestureRecognizer;
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:markdown_engine/markdown_engine.dart';
// ignore: implementation_imports
import 'package:markdown_engine/src/drawn_inline.dart'
    show InlineLineBreaking, classify, lineBreakingOf;
import 'package:markdown_engine_flutter/markdown_engine_flutter.dart';
import 'package:markdown_engine_flutter/src/block_renderer.dart'
    show MarkdownBlockRenderContext;
import 'package:markdown_engine_flutter/src/controller.dart'
    show debugControllerRegisteredAnchorKeys;
import 'package:markdown_engine_flutter/src/fast_text.dart'
    show
        MarkdownParagraphLeaf,
        MarkdownRichText,
        MarkdownTextLeaf,
        createMarkdownRichText,
        markdownTextLayoutOf;
import 'package:markdown_engine_flutter/src/inline_controls.dart'
    show
        InlineControlFocusState,
        InlineControlKind,
        InlineControlScope,
        InlineRunControl,
        InlineRunTables,
        debugForceAssembleInlineSemantics,
        debugInlineControlFocusNodeCount,
        debugInlineSemanticsAttributeCopyCount,
        debugInlineTooltipLongPressCount,
        debugInlineTooltipRegionCount,
        debugResetInlineControlFocusNodeCount,
        debugResetInlineSemanticsAttributeCopyCount,
        debugResetInlineTooltipCounts,
        maxControlsPerParagraph;
import 'package:markdown_engine_flutter/src/inline_renderer.dart'
    show MarkdownAnchorTarget;
import 'package:markdown_engine_flutter/src/row_repaint.dart'
    show RenderMarkdownRowBox;
import 'package:markdown_engine_flutter/src/text_layout.dart'
    show MarkdownTextLayout;

typedef _SpikeCase = ({
  String name,
  bool baselineAssembles,
  Widget Function(Key key) buildWidget,
});

typedef _TwoMarkerCase = ({
  String label,
  MarkdownOptions options,
  String topSlug,
  String bottomSlug,
  String line1Marker,
  String line40Marker,
});

typedef _SpokenSnapshot = ({
  String label,
  bool isLink,
  bool hasTap,
  TextDirection? textDirection,
  Rect rect,
});

SemanticsOwner _semanticsOwner(WidgetTester tester) =>
    tester.renderObject(find.byType(MaterialApp)).owner!.semanticsOwner!;

List<SemanticsNode> _spokenNodes(WidgetTester tester) => <SemanticsNode>[
  for (final SemanticsNode node
      in tester.semantics.simulatedAccessibilityTraversal())
    if (node.getSemanticsData().label.isNotEmpty) node,
];

Rect _globalSemanticsRect(SemanticsNode node) {
  Rect rect = node.rect;
  SemanticsNode? current = node;
  while (current != null) {
    final Matrix4? transform = current.transform;
    if (transform != null) {
      rect = MatrixUtils.transformRect(transform, rect);
    }
    current = current.parent;
  }
  return rect;
}

List<_SpokenSnapshot> _spokenSnapshots(WidgetTester tester) {
  return <_SpokenSnapshot>[
    for (final SemanticsNode node in _spokenNodes(tester))
      (
        label: node.getSemanticsData().label,
        isLink: node.getSemanticsData().flagsCollection.isLink,
        hasTap: node.getSemanticsData().hasAction(SemanticsAction.tap),
        textDirection: node.getSemanticsData().textDirection,
        rect: _globalSemanticsRect(node),
      ),
  ];
}

void _expectRectCloseTo(
  Rect actual,
  Rect expected, {
  double tolerance = 0.01,
  String? reason,
}) {
  expect(actual.left, closeTo(expected.left, tolerance), reason: reason);
  expect(actual.top, closeTo(expected.top, tolerance), reason: reason);
  expect(actual.right, closeTo(expected.right, tolerance), reason: reason);
  expect(actual.bottom, closeTo(expected.bottom, tolerance), reason: reason);
}

Rect _expectedPaddedSemanticsRect(
  RenderParagraph paragraph,
  int start,
  int end,
) {
  final List<ui.TextBox> boxes = paragraph.getBoxesForSelection(
    TextSelection(baseOffset: start, extentOffset: end),
  );
  Rect union = boxes.first.toRect();
  for (int i = 1; i < boxes.length; i++) {
    union = union.expandToInclude(boxes[i].toRect());
  }
  final Rect clamped = Rect.fromLTWH(
    math.max(0.0, union.left),
    math.max(0.0, union.top),
    math.min(math.max(0.0, union.width), paragraph.constraints.maxWidth),
    math.min(math.max(0.0, union.height), paragraph.constraints.maxHeight),
  );
  return Rect.fromLTRB(
    clamped.left.floorToDouble() - 4.0,
    clamped.top.floorToDouble() - 4.0,
    clamped.right.ceilToDouble() + 4.0,
    clamped.bottom.ceilToDouble() + 4.0,
  );
}

Future<bool> _scrollToAnchorSettled(
  WidgetTester tester,
  MarkdownController controller,
  String slug,
) async {
  final Future<bool> result = controller.scrollToAnchor(
    slug,
    duration: Duration.zero,
  );
  await tester.pumpAndSettle();
  return result;
}

/// Tooltip fill and text style for scopes these tests build by hand.
const Color _tooltipFill = Color(0xE6000000);
const TextStyle _tooltipText = TextStyle(
  color: Color(0xFFFFFFFF),
  fontSize: 12.0,
);

void main() {
  group('assembleInlineSemantics parity spike', () {
    testWidgets(
      'matches default RenderParagraph semantics for prose, links, kbd placeholders, shifted runs, and mixed runs',
      (WidgetTester tester) async {
        addTearDown(() {
          debugForceAssembleInlineSemantics = false;
        });

        final List<String> tappedDestinations = <String>[];
        final MarkdownBuilderDelegates delegates = MarkdownBuilderDelegates(
          onTapLink: (String destination, String? _) {
            tappedDestinations.add(destination);
          },
        );

        final List<_SpikeCase> cases = <_SpikeCase>[
          (
            name: 'plain prose',
            baselineAssembles: false,
            buildWidget: (Key key) => MarkdownRichText(
              'Plain prose paragraph',
              key: key,
              style: const TextStyle(fontSize: 16.0),
            ),
          ),
          (
            name: 'single link',
            baselineAssembles: true,
            buildWidget: (Key key) => MarkdownView(
              '[link](https://example.com)',
              key: key,
              delegates: delegates,
              scrollable: false,
              selectable: false,
            ),
          ),
          (
            name: 'single kbd placeholder',
            baselineAssembles: false,
            buildWidget: (Key key) => MarkdownView(
              '<kbd>Cmd</kbd>',
              key: key,
              delegates: delegates,
              scrollable: false,
              selectable: false,
            ),
          ),
          (
            name: 'linked kbd placeholder',
            baselineAssembles: true,
            buildWidget: (Key key) => MarkdownView(
              '[<kbd>Cmd</kbd>](https://example.com)',
              key: key,
              delegates: delegates,
              scrollable: false,
              selectable: false,
            ),
          ),
          (
            name: 'mixed links and kbd placeholder',
            baselineAssembles: true,
            buildWidget: (Key key) => MarkdownView(
              'Before [first](https://a.example) <kbd>K</kbd> '
              '[second](https://b.example) after',
              key: key,
              delegates: delegates,
              scrollable: false,
              selectable: false,
            ),
          ),
          (
            name: 'shifted link',
            baselineAssembles: true,
            buildWidget: (Key key) => MarkdownView(
              'Before [x^2^](https://a.example) after',
              key: key,
              delegates: delegates,
              scrollable: false,
              selectable: false,
            ),
          ),
          (
            name: 'superscript-only shifted link',
            baselineAssembles: true,
            buildWidget: (Key key) => MarkdownView(
              'Before [^2^](https://a.example) after',
              key: key,
              delegates: delegates,
              scrollable: false,
              selectable: false,
            ),
          ),
        ];

        final SemanticsHandle semanticsHandle = tester.ensureSemantics();
        try {
          for (final _SpikeCase spikeCase in cases) {
            final String caseName = spikeCase.name;
            final bool baselineAssembles = spikeCase.baselineAssembles;
            final Widget Function(Key key) buildWidget = spikeCase.buildWidget;
            debugForceAssembleInlineSemantics = false;
            await tester.pumpWidget(
              MaterialApp(home: Scaffold(body: buildWidget(UniqueKey()))),
            );
            await tester.pump();
            final List<_SpokenSnapshot> baseline = _spokenSnapshots(tester);
            List<String>? mixedBaselineDirectLabels;
            if (caseName == 'mixed links and kbd placeholder') {
              final RenderParagraph baselineParagraph = tester
                  .renderObjectList<RenderParagraph>(
                    find.byWidgetPredicate((Widget w) => w is RichText),
                  )
                  .singleWhere(
                    (RenderParagraph p) => p.text
                        .toPlainText(includeSemanticsLabels: false)
                        .contains('Before'),
                  );
              mixedBaselineDirectLabels = <String>[
                for (final SemanticsNode child
                    in baselineParagraph.debugSemantics!
                        .debugListChildrenInOrder(
                          DebugSemanticsDumpOrder.inverseHitTest,
                        ))
                  child.getSemanticsData().label,
              ];
            }

            debugForceAssembleInlineSemantics = true;
            await tester.pumpWidget(
              MaterialApp(home: Scaffold(body: buildWidget(UniqueKey()))),
            );
            await tester.pump();
            final List<SemanticsNode> assembledNodes = _spokenNodes(tester);
            final List<_SpokenSnapshot> assembled = _spokenSnapshots(tester);

            expect(
              assembled.length,
              baseline.length,
              reason: 'Spoken node count mismatch for case "$caseName"',
            );
            expect(
              assembledNodes,
              isNotEmpty,
              reason: 'Expected spoken nodes for case "$caseName"',
            );
            for (int i = 0; i < assembled.length; i++) {
              final _SpokenSnapshot actual = assembled[i];
              final _SpokenSnapshot expected = baseline[i];
              expect(
                actual.label,
                expected.label,
                reason: 'Label mismatch at index $i for "$caseName"',
              );
              expect(
                actual.isLink,
                expected.isLink,
                reason: 'isLink mismatch at index $i for "$caseName"',
              );
              expect(
                actual.hasTap,
                expected.hasTap,
                reason: 'hasTap mismatch at index $i for "$caseName"',
              );
              expect(
                actual.textDirection,
                expected.textDirection,
                reason: 'textDirection mismatch at index $i for "$caseName"',
              );
              expect(
                actual.rect.isFinite && !actual.rect.isEmpty,
                isTrue,
                reason:
                    'Expected non-empty finite rect for "${actual.label}" in "$caseName"',
              );
              if (baselineAssembles) {
                _expectRectCloseTo(
                  actual.rect,
                  expected.rect,
                  reason:
                      'Rect mismatch for "${actual.label}" (index $i) in "$caseName"',
                );
              }
            }

            if (caseName == 'plain prose') {
              final RenderParagraph plainParagraph = tester
                  .renderObjectList<RenderParagraph>(
                    find.byWidgetPredicate((Widget w) => w is RichText),
                  )
                  .singleWhere(
                    (RenderParagraph p) => p.text
                        .toPlainText(includeSemanticsLabels: false)
                        .contains('Plain prose paragraph'),
                  );
              final Rect expectedRect = _expectedPaddedSemanticsRect(
                plainParagraph,
                0,
                'Plain prose paragraph'.length,
              );
              _expectRectCloseTo(
                assembledNodes.single.rect,
                expectedRect,
                reason: 'Expected padded text rect for "$caseName"',
              );
            } else if (caseName == 'mixed links and kbd placeholder') {
              final RenderParagraph mixedParagraph = tester
                  .renderObjectList<RenderParagraph>(
                    find.byWidgetPredicate((Widget w) => w is RichText),
                  )
                  .singleWhere(
                    (RenderParagraph p) => p.text
                        .toPlainText(includeSemanticsLabels: false)
                        .contains('Before'),
                  );
              final List<SemanticsNode> mixedDirectChildren = mixedParagraph
                  .debugSemantics!
                  .debugListChildrenInOrder(
                    DebugSemanticsDumpOrder.inverseHitTest,
                  );
              final List<String> mixedDirectLabels = <String>[
                for (final SemanticsNode child in mixedDirectChildren)
                  child.getSemanticsData().label,
              ];
              expect(mixedDirectLabels, const <String>[
                'Before ',
                'first',
                ' ',
                'Key K',
                ' ',
                'second',
                ' after',
              ]);
              expect(mixedDirectLabels, mixedBaselineDirectLabels);
              final SemanticsNode firstLink = mixedDirectChildren[1];
              final SemanticsNode secondLink = mixedDirectChildren[5];
              tappedDestinations.clear();
              final SemanticsOwner owner = _semanticsOwner(tester);
              owner.performAction(firstLink.id, SemanticsAction.tap);
              owner.performAction(secondLink.id, SemanticsAction.tap);
              expect(tappedDestinations, const <String>[
                'https://a.example',
                'https://b.example',
              ]);
            }
          }
        } finally {
          semanticsHandle.dispose();
        }
      },
    );

    testWidgets(
      'advances layout cursor by info.text.length rather than semanticsLabel.length',
      (WidgetTester tester) async {
        const TextSpan span = TextSpan(
          style: TextStyle(fontSize: 16.0, color: Color(0xFF000000)),
          children: <InlineSpan>[
            TextSpan(text: 'x', semanticsLabel: 'expanded label'),
            TextSpan(text: ' middle '),
            TextSpan(text: '[1]'),
            TextSpan(text: ' end'),
          ],
        );
        // UTF-16 layout text is 'x middle [1] end' (length 16); '[1]' is 9..12.
        final InlineRunTables tables = InlineRunTables(
          controls: <InlineRunControl>[
            InlineRunControl(
              id: 'footnoteRef:1:0',
              start: 9,
              end: 12,
              kind: InlineControlKind.footnoteRef,
              semanticsLabel: 'Footnote 1',
              onActivate: () {},
            ),
          ],
        );

        final SemanticsHandle semanticsHandle = tester.ensureSemantics();
        try {
          await tester.pumpWidget(
            MaterialApp(
              home: Scaffold(
                body: InlineControlScope(
                  tables: tables,
                  tooltipBackgroundColor: _tooltipFill,
                  tooltipTextStyle: _tooltipText,
                  builder:
                      (
                        BuildContext context,
                        ValueListenable<String?> focusedControlId,
                        InlineControlFocusState focusState,
                      ) => createMarkdownRichText(
                        span,
                        tables: tables,
                        focusedControlId: focusedControlId,
                        focusState: focusState,
                      ),
                ),
              ),
            ),
          );
          await tester.pump();
          expect(tester.takeException(), isNull);

          final List<SemanticsNode> spoken = _spokenNodes(tester);
          final List<String> spokenLabels = <String>[
            for (final SemanticsNode n in spoken) n.getSemanticsData().label,
          ];
          expect(spokenLabels, const <String>[
            'expanded label middle ',
            'Footnote 1',
            ' end',
          ]);

          final RenderParagraph paragraph = tester
              .renderObject<RenderParagraph>(
                find.byWidgetPredicate((Widget w) => w is RichText),
              );
          final SemanticsNode refNode = spoken[1];
          expect(
            refNode,
            isSemantics(isLink: true, isFocusable: true, hasTapAction: true),
          );
          _expectRectCloseTo(
            refNode.rect,
            _expectedPaddedSemanticsRect(paragraph, 9, 12),
          );
        } finally {
          semanticsHandle.dispose();
        }
      },
    );

    testWidgets(
      'keeps anchor-only headings merged with header semantics and anchor-only paragraphs unsplit',
      (WidgetTester tester) async {
        final MarkdownController controller = MarkdownController();
        addTearDown(controller.dispose);

        final SemanticsHandle semanticsHandle = tester.ensureSemantics();
        try {
          await tester.pumpWidget(
            MaterialApp(
              home: Scaffold(
                body: MarkdownView(
                  '# <a id="hero"></a>Hero Title',
                  options: const MarkdownOptions.github(),
                  controller: controller,
                  scrollable: false,
                  selectable: false,
                ),
              ),
            ),
          );
          await tester.pump();

          expect(find.byType(InlineControlScope), findsOneWidget);
          expect(
            debugControllerRegisteredAnchorKeys(controller),
            contains('hero'),
          );

          final SemanticsNode heroNode = _spokenNodes(tester).singleWhere(
            (SemanticsNode n) =>
                n.getSemanticsData().label.contains('Hero Title'),
          );
          final SemanticsData heroData = heroNode.getSemanticsData();
          expect(heroData.label, 'Hero Title');
          expect(heroData.flagsCollection.isHeader, isTrue);
          expect(heroData.headingLevel, 1);
          expect(heroNode.childrenCount, 0);

          final GlobalKey noControllerKey = GlobalKey();
          await tester.pumpWidget(
            MaterialApp(
              home: Scaffold(
                body: Semantics(
                  key: noControllerKey,
                  container: true,
                  child: const MarkdownView(
                    'Intro <a id="p"></a>text',
                    options: MarkdownOptions.github(),
                    scrollable: false,
                    selectable: false,
                  ),
                ),
              ),
            ),
          );
          await tester.pump();

          final SemanticsNode baselineContainer = tester
              .renderObject(find.byKey(noControllerKey))
              .debugSemantics!;
          expect(baselineContainer.getSemanticsData().label, 'Intro text');
          expect(baselineContainer.childrenCount, 0);

          final GlobalKey withControllerKey = GlobalKey();
          await tester.pumpWidget(
            MaterialApp(
              home: Scaffold(
                body: Semantics(
                  key: withControllerKey,
                  container: true,
                  child: MarkdownView(
                    'Intro <a id="p"></a>text',
                    options: const MarkdownOptions.github(),
                    controller: controller,
                    scrollable: false,
                    selectable: false,
                  ),
                ),
              ),
            ),
          );
          await tester.pump();

          expect(find.byType(InlineControlScope), findsOneWidget);
          expect(
            debugControllerRegisteredAnchorKeys(controller),
            contains('p'),
          );

          final RenderParagraph anchoredParagraph = tester
              .renderObjectList<RenderParagraph>(
                find.byWidgetPredicate((Widget w) => w is RichText),
              )
              .singleWhere(
                (RenderParagraph p) => p.text
                    .toPlainText(includeSemanticsLabels: false)
                    .contains('Intro text'),
              );
          expect(anchoredParagraph.debugSemantics, isNull);

          final SemanticsNode anchoredContainer = tester
              .renderObject(find.byKey(withControllerKey))
              .debugSemantics!;
          expect(
            anchoredContainer.getSemanticsData().label,
            baselineContainer.getSemanticsData().label,
          );
          expect(
            anchoredContainer.childrenCount,
            baselineContainer.childrenCount,
          );
        } finally {
          semanticsHandle.dispose();
        }
      },
    );
  });

  group('Inline anchor line reveal and author IDs', () {
    testWidgets(
      'scrollToAnchor reveals a mid-paragraph anchor line in a tall wrapped paragraph',
      (WidgetTester tester) async {
        final MarkdownThemeData theme = MarkdownThemeData.light().copyWith(
          fontSize: 16.0,
          lineHeight: 1.5,
        );

        String buildTallParagraph(String line40Token) {
          final List<String> words = <String>[
            for (int i = 0; i < 39; i++)
              'line${i.toString().padLeft(2, '0')}word00',
            line40Token,
            for (int i = 40; i < 60; i++)
              'line${i.toString().padLeft(2, '0')}word00',
          ];
          return words.join(' ');
        }

        for (final (String slug, String token) in const <(String, String)>[
          ('mid', '<a name="mid"></a>target word'),
          ('span-mid', '<a id="span-mid">target word</a>'),
        ]) {
          final MarkdownController controller = MarkdownController();
          final ScrollController scrollController = ScrollController();
          addTearDown(controller.dispose);
          addTearDown(scrollController.dispose);

          final Key viewportKey = UniqueKey();
          await tester.pumpWidget(
            MaterialApp(
              home: Scaffold(
                body: SizedBox(
                  key: viewportKey,
                  width: 240.0,
                  height: 200.0,
                  child: MarkdownView(
                    buildTallParagraph(token),
                    key: UniqueKey(),
                    options: const MarkdownOptions.github(),
                    theme: theme,
                    controller: controller,
                    scrollController: scrollController,
                    padding: EdgeInsets.zero,
                    selectable: false,
                  ),
                ),
              ),
            ),
          );
          await tester.pumpAndSettle();

          expect(scrollController.offset, 0.0, reason: slug);
          final bool scrolled = await controller.scrollToAnchor(
            slug,
            duration: Duration.zero,
          );
          await tester.pump();

          expect(scrolled, isTrue, reason: slug);
          expect(scrollController.offset, greaterThan(300.0), reason: slug);

          final RenderBox viewportBox = tester.renderObject<RenderBox>(
            find.byKey(viewportKey),
          );
          final RenderParagraph paragraph = tester
              .renderObjectList<RenderParagraph>(
                find.byWidgetPredicate((Widget w) => w is RichText),
              )
              .singleWhere(
                (RenderParagraph p) => p.text
                    .toPlainText(includeSemanticsLabels: false)
                    .contains('target word'),
              );
          final String plainText = paragraph.text.toPlainText(
            includeSemanticsLabels: false,
          );
          final int targetIndex = plainText.indexOf('target word');
          expect(targetIndex, greaterThan(0), reason: slug);

          final List<ui.TextBox> targetBoxes = paragraph.getBoxesForSelection(
            TextSelection(
              baseOffset: targetIndex,
              extentOffset: targetIndex + 'target word'.length,
            ),
          );
          expect(targetBoxes, isNotEmpty, reason: slug);
          final double targetTopInViewport = paragraph
              .localToGlobal(
                targetBoxes.first.toRect().topLeft,
                ancestor: viewportBox,
              )
              .dy;
          final double lineOneTopInViewport = paragraph
              .localToGlobal(Offset.zero, ancestor: viewportBox)
              .dy;

          expect(
            targetTopInViewport.abs(),
            lessThanOrEqualTo(24.0),
            reason: slug,
          );
          expect(lineOneTopInViewport, lessThan(-300.0), reason: slug);
        }
      },
    );

    testWidgets(
      'distinguishes two empty anchor markers on different wrapped lines of one paragraph',
      (WidgetTester tester) async {
        final MarkdownThemeData theme = MarkdownThemeData.light().copyWith(
          fontSize: 16.0,
          lineHeight: 1.5,
        );

        String buildTwoMarkerParagraph(
          String line1Marker,
          String line40Marker,
        ) {
          final List<String> words = <String>[
            '${line1Marker}line00word00',
            for (int i = 1; i < 39; i++)
              'line${i.toString().padLeft(2, '0')}word00',
            '${line40Marker}target word',
            for (int i = 40; i < 60; i++)
              'line${i.toString().padLeft(2, '0')}word00',
          ];
          return words.join(' ');
        }

        const List<_TwoMarkerCase> markerCases = <_TwoMarkerCase>[
          (
            label: 'parsed empty anchors',
            options: MarkdownOptions.github(),
            topSlug: 'top-mark',
            bottomSlug: 'bot-mark',
            line1Marker: '<a id="top-mark"></a>',
            line40Marker: '<a id="bot-mark"></a>',
          ),
          (
            label: 'raw empty directive anchors',
            options: MarkdownOptions(),
            topSlug: 'rtop',
            bottomSlug: 'rbot',
            line1Marker: '<a name="rtop">',
            line40Marker: '<a name="rbot">',
          ),
        ];
        for (final _TwoMarkerCase markerCase in markerCases) {
          final String label = markerCase.label;
          final MarkdownOptions options = markerCase.options;
          final String topSlug = markerCase.topSlug;
          final String bottomSlug = markerCase.bottomSlug;
          final String line1Marker = markerCase.line1Marker;
          final String line40Marker = markerCase.line40Marker;
          final MarkdownController controller = MarkdownController();
          final ScrollController scrollController = ScrollController();
          addTearDown(controller.dispose);
          addTearDown(scrollController.dispose);

          await tester.pumpWidget(
            MaterialApp(
              home: Scaffold(
                body: SizedBox(
                  width: 240.0,
                  height: 200.0,
                  child: MarkdownView(
                    buildTwoMarkerParagraph(line1Marker, line40Marker),
                    key: UniqueKey(),
                    options: options,
                    theme: theme,
                    controller: controller,
                    scrollController: scrollController,
                    padding: EdgeInsets.zero,
                    selectable: false,
                  ),
                ),
              ),
            ),
          );
          await tester.pumpAndSettle();

          expect(
            await controller.scrollToAnchor(
              bottomSlug,
              duration: Duration.zero,
            ),
            isTrue,
            reason: '$label bottom',
          );
          await tester.pump();
          final double bottomOffset = scrollController.offset;
          expect(bottomOffset, greaterThan(300.0), reason: '$label bottom');

          expect(
            await controller.scrollToAnchor(topSlug, duration: Duration.zero),
            isTrue,
            reason: '$label top',
          );
          await tester.pump();
          final double topOffset = scrollController.offset;
          expect(topOffset, lessThan(24.0), reason: '$label top');
          expect(bottomOffset - topOffset, greaterThan(300.0), reason: label);
        }
      },
    );

    testWidgets(
      'registers converted author IDs under GitHub options and preserves case under resolveHtml alone',
      (WidgetTester tester) async {
        final String filler = List<String>.generate(
          40,
          (int i) => 'Filler paragraph number $i.',
        ).join('\n\n');

        // 1. GitHub preset with parsed <a name="Setup"></a> and user-content-.
        final MarkdownController ghController = MarkdownController();
        final ScrollController ghScroll = ScrollController();
        addTearDown(ghController.dispose);
        addTearDown(ghScroll.dispose);

        await tester.pumpWidget(
          MaterialApp(
            home: Scaffold(
              body: SizedBox(
                width: 400.0,
                height: 200.0,
                child: SingleChildScrollView(
                  controller: ghScroll,
                  child: MarkdownView(
                    '$filler\n\nLead text <a name="Setup"></a>tail',
                    options: const MarkdownOptions.github(),
                    controller: ghController,
                    scrollable: false,
                    selectable: false,
                  ),
                ),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();

        final Set<String> ghRegistered = debugControllerRegisteredAnchorKeys(
          ghController,
        );
        expect(ghRegistered, contains('setup'));
        expect(ghRegistered, isNot(contains('Setup')));

        ghScroll.jumpTo(0.0);
        await tester.pump();
        expect(
          await ghController.scrollToAnchor('Setup', duration: Duration.zero),
          isTrue,
        );
        await tester.pump();
        expect(ghScroll.offset, greaterThan(200.0));

        ghScroll.jumpTo(0.0);
        await tester.pump();
        expect(
          await ghController.scrollToAnchor('setup', duration: Duration.zero),
          isTrue,
        );
        await tester.pump();
        expect(ghScroll.offset, greaterThan(200.0));

        ghScroll.jumpTo(0.0);
        await tester.pump();
        expect(
          await ghController.scrollToAnchor(
            'user-content-setup',
            duration: Duration.zero,
          ),
          isTrue,
        );
        await tester.pump();
        expect(ghScroll.offset, greaterThan(200.0));

        // 2. GitHub preset with virtualized off-screen RawHtmlInlineNode('<a name="RawSetup">').
        final MarkdownController rawController = MarkdownController();
        final ScrollController rawScroll = ScrollController();
        addTearDown(rawController.dispose);
        addTearDown(rawScroll.dispose);

        final MarkdownDocument rawDoc = MarkdownDocument(
          source: '',
          options: const MarkdownOptions.github(),
          blocks: <MarkdownBlockNode>[
            for (int i = 0; i < 40; i++)
              ParagraphNode(
                blockId: 'p-$i',
                children: <MarkdownInlineNode>[
                  TextNode('Filler paragraph number $i.'),
                ],
              ),
            const ParagraphNode(
              blockId: 'p-raw-anchor',
              children: <MarkdownInlineNode>[
                TextNode('Lead text '),
                RawHtmlInlineNode('<a name="RawSetup">'),
                TextNode('tail'),
              ],
            ),
          ],
        );

        await tester.pumpWidget(
          MaterialApp(
            home: Scaffold(
              body: SizedBox(
                width: 400.0,
                height: 200.0,
                child: MarkdownView.document(
                  document: rawDoc,
                  controller: rawController,
                  scrollController: rawScroll,
                  scrollable: true,
                  selectable: false,
                ),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();

        // Target block starts unmounted off-screen so resolution must walk AST
        // RawHtmlInlineNode entries before jumping to mount the block.
        expect(debugControllerRegisteredAnchorKeys(rawController), isEmpty);

        expect(
          await _scrollToAnchorSettled(tester, rawController, 'RawSetup'),
          isTrue,
        );
        expect(rawScroll.offset, greaterThan(200.0));

        final Set<String> rawRegistered = debugControllerRegisteredAnchorKeys(
          rawController,
        );
        expect(rawRegistered, contains('rawsetup'));
        expect(rawRegistered, isNot(contains('RawSetup')));
        expect(find.byType(MarkdownAnchorTarget), findsNothing);
        final RenderParagraph rawParagraph = tester
            .renderObjectList<RenderParagraph>(
              find.byWidgetPredicate((Widget w) => w is RichText),
            )
            .singleWhere(
              (RenderParagraph p) => p.text
                  .toPlainText(includeSemanticsLabels: false)
                  .contains('Lead text '),
            );
        expect(
          rawParagraph.text.toPlainText(includeSemanticsLabels: false),
          isNot(contains('\uFFFC')),
        );

        rawScroll.jumpTo(0.0);
        await tester.pumpAndSettle();
        expect(debugControllerRegisteredAnchorKeys(rawController), isEmpty);
        expect(
          await _scrollToAnchorSettled(tester, rawController, 'rawsetup'),
          isTrue,
        );
        expect(rawScroll.offset, greaterThan(200.0));

        // 3. resolveHtml without GitHub slug style preserves case.
        final MarkdownController caseController = MarkdownController();
        final ScrollController caseScroll = ScrollController();
        addTearDown(caseController.dispose);
        addTearDown(caseScroll.dispose);

        await tester.pumpWidget(
          MaterialApp(
            home: Scaffold(
              body: SizedBox(
                width: 400.0,
                height: 200.0,
                child: SingleChildScrollView(
                  controller: caseScroll,
                  child: MarkdownView(
                    '$filler\n\nLead text <a name="Setup"></a>tail',
                    options: const MarkdownOptions(resolveHtml: true),
                    controller: caseController,
                    scrollable: false,
                    selectable: false,
                  ),
                ),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();

        final Set<String> caseRegistered = debugControllerRegisteredAnchorKeys(
          caseController,
        );
        expect(caseRegistered, contains('Setup'));
        expect(caseRegistered, isNot(contains('setup')));
        expect(
          await caseController.scrollToAnchor('Setup', duration: Duration.zero),
          isTrue,
        );
        expect(
          await caseController.scrollToAnchor('setup', duration: Duration.zero),
          isFalse,
        );

        // 4. Block render context author-ID lowercasing agrees with options
        // whether documentOptions is supplied or derived from fields.
        final MarkdownThemeData theme = MarkdownThemeData.light();
        const MarkdownBuilderDelegates delegates = MarkdownBuilderDelegates();
        final MarkdownUrlPolicy urlPolicy = MarkdownUrlPolicy.strict();
        const List<(MarkdownOptions, bool)> optionCases =
            <(MarkdownOptions, bool)>[
              (MarkdownOptions.github(), true),
              (MarkdownOptions(resolveHtml: true), false),
              (MarkdownOptions(), false),
            ];
        for (final (MarkdownOptions options, bool expected) in optionCases) {
          final MarkdownBlockRenderContext withOptions =
              MarkdownBlockRenderContext(
                theme: theme,
                delegates: delegates,
                urlPolicy: urlPolicy,
                headingSlugStyle: options.headingSlugStyle,
                resolveHtml: options.resolveHtml,
                documentOptions: options,
              );
          final MarkdownBlockRenderContext fromFields =
              MarkdownBlockRenderContext(
                theme: theme,
                delegates: delegates,
                urlPolicy: urlPolicy,
                headingSlugStyle: options.headingSlugStyle,
                resolveHtml: options.resolveHtml,
              );
          expect(withOptions.lowercaseAuthorIds, expected);
          expect(fromFields.lowercaseAuthorIds, withOptions.lowercaseAuthorIds);
        }

        // 5. Lineless raw <a name="RawSetup"> alone in a paragraph lowercases
        // under GitHub options and scrolls for both 'rawsetup' and 'RawSetup'.
        final MarkdownController linelessController = MarkdownController();
        final ScrollController linelessScroll = ScrollController();
        addTearDown(linelessController.dispose);
        addTearDown(linelessScroll.dispose);

        final MarkdownDocument linelessDoc = MarkdownDocument(
          source: '',
          options: const MarkdownOptions.github(),
          blocks: <MarkdownBlockNode>[
            for (int i = 0; i < 40; i++)
              ParagraphNode(
                blockId: 'lp-$i',
                children: <MarkdownInlineNode>[
                  TextNode('Filler paragraph number $i.'),
                ],
              ),
            const ParagraphNode(
              blockId: 'lp-lineless-raw',
              children: <MarkdownInlineNode>[
                RawHtmlInlineNode('<a name="RawSetup">'),
              ],
            ),
            const ParagraphNode(
              blockId: 'lp-tail',
              children: <MarkdownInlineNode>[TextNode('Trailing paragraph.')],
            ),
          ],
        );

        await tester.pumpWidget(
          MaterialApp(
            home: Scaffold(
              body: SizedBox(
                width: 400.0,
                height: 200.0,
                child: SingleChildScrollView(
                  controller: linelessScroll,
                  child: MarkdownView.document(
                    document: linelessDoc,
                    controller: linelessController,
                    scrollable: false,
                    selectable: false,
                  ),
                ),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();

        expect(
          find.byWidgetPredicate(
            (Widget w) =>
                w is MarkdownAnchorTarget && w.slugs.contains('rawsetup'),
          ),
          findsOneWidget,
        );
        final Set<String> linelessRegistered =
            debugControllerRegisteredAnchorKeys(linelessController);
        expect(linelessRegistered, contains('rawsetup'));
        expect(linelessRegistered, isNot(contains('RawSetup')));

        linelessScroll.jumpTo(0.0);
        await tester.pump();
        expect(
          await linelessController.scrollToAnchor(
            'rawsetup',
            duration: Duration.zero,
          ),
          isTrue,
        );
        await tester.pump();
        expect(linelessScroll.offset, greaterThan(200.0));

        linelessScroll.jumpTo(0.0);
        await tester.pump();
        expect(
          await linelessController.scrollToAnchor(
            'RawSetup',
            duration: Duration.zero,
          ),
          isTrue,
        );
        await tester.pump();
        expect(linelessScroll.offset, greaterThan(200.0));
      },
    );
  });

  group('Zero WidgetSpans for inline anchors', () {
    testWidgets(
      'renders empty, wrapping, and linked inline anchors with zero WidgetSpans and zero focus nodes',
      (WidgetTester tester) async {
        debugResetInlineControlFocusNodeCount();
        addTearDown(debugResetInlineControlFocusNodeCount);

        final MarkdownController controller = MarkdownController();
        addTearDown(controller.dispose);

        await tester.pumpWidget(
          MaterialApp(
            home: Scaffold(
              body: SingleChildScrollView(
                child: MarkdownView(
                  'Start <a id="a"></a> middle '
                  '<a name="b">wrapped</a> '
                  '<a id="c" href="https://example.com">link</a> end',
                  options: const MarkdownOptions.github(),
                  controller: controller,
                  scrollable: false,
                  selectable: false,
                ),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();

        final RenderParagraph paragraph = tester
            .renderObjectList<RenderParagraph>(
              find.byWidgetPredicate((Widget w) => w is RichText),
            )
            .singleWhere(
              (RenderParagraph p) => p.text
                  .toPlainText(includeSemanticsLabels: false)
                  .contains('Start'),
            );
        final String leafText = paragraph.text.toPlainText(
          includeSemanticsLabels: false,
        );
        expect(leafText, isNot(contains('\uFFFC')));
        expect(find.byType(MarkdownAnchorTarget), findsNothing);
        expect(debugInlineControlFocusNodeCount, 0);

        expect(
          await controller.scrollToAnchor('a', duration: Duration.zero),
          isTrue,
        );
        expect(
          await controller.scrollToAnchor('b', duration: Duration.zero),
          isTrue,
        );
        expect(
          await controller.scrollToAnchor('c', duration: Duration.zero),
          isTrue,
        );
      },
    );

    testWidgets(
      'renders raw unclosed <a name> directive with zero WidgetSpans and zero MarkdownAnchorTarget widgets',
      (WidgetTester tester) async {
        debugResetInlineControlFocusNodeCount();
        addTearDown(debugResetInlineControlFocusNodeCount);

        const String source = 'Start <a name="d"> end';
        final MarkdownDocument parsed = MarkdownEngine().parse(source);
        expect(
          (parsed.blocks.single as ParagraphNode).children,
          contains(
            isA<RawHtmlInlineNode>().having(
              (RawHtmlInlineNode n) => n.html,
              'html',
              '<a name="d">',
            ),
          ),
        );

        final MarkdownController controller = MarkdownController();
        addTearDown(controller.dispose);

        await tester.pumpWidget(
          MaterialApp(
            home: Scaffold(
              body: SingleChildScrollView(
                child: MarkdownView(
                  source,
                  options: const MarkdownOptions(),
                  controller: controller,
                  scrollable: false,
                  selectable: false,
                ),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();

        final RenderParagraph paragraph = tester
            .renderObjectList<RenderParagraph>(
              find.byWidgetPredicate((Widget w) => w is RichText),
            )
            .singleWhere(
              (RenderParagraph p) => p.text
                  .toPlainText(includeSemanticsLabels: false)
                  .contains('Start'),
            );
        expect(
          paragraph.text.toPlainText(includeSemanticsLabels: false),
          isNot(contains('\uFFFC')),
        );
        expect(find.byType(MarkdownAnchorTarget), findsNothing);
        expect(debugInlineControlFocusNodeCount, 0);
        expect(
          await controller.scrollToAnchor('d', duration: Duration.zero),
          isTrue,
        );
      },
    );
  });

  group('InlineControlScope focus, semantics, and cap', () {
    testWidgets(
      'assembles footnoteRef, backLink, and abbr semantics with stable node IDs and keyboard activation',
      (WidgetTester tester) async {
        debugResetInlineControlFocusNodeCount();
        addTearDown(debugResetInlineControlFocusNodeCount);

        final List<String> activations = <String>[];
        const String fullText = 'See [1] HTML back';
        final InlineRunTables tables = InlineRunTables(
          controls: <InlineRunControl>[
            InlineRunControl(
              id: 'footnoteRef:1:0',
              start: 4,
              end: 7,
              kind: InlineControlKind.footnoteRef,
              semanticsLabel: 'Footnote 1',
              onActivate: () => activations.add('ref1'),
            ),
            const InlineRunControl(
              id: 'abbr:HTML:1',
              start: 8,
              end: 12,
              kind: InlineControlKind.abbr,
              tooltip: 'HyperText Markup Language',
            ),
            InlineRunControl(
              id: 'backLink:1:2',
              start: 13,
              end: 17,
              kind: InlineControlKind.backLink,
              semanticsLabel: 'Back to footnote reference 1',
              onActivate: () => activations.add('back1'),
            ),
          ],
        );

        final SemanticsHandle semanticsHandle = tester.ensureSemantics();
        try {
          await tester.pumpWidget(
            MaterialApp(
              home: Scaffold(
                body: FocusTraversalGroup(
                  policy: ReadingOrderTraversalPolicy(),
                  child: InlineControlScope(
                    tables: tables,
                    tooltipBackgroundColor: _tooltipFill,
                    tooltipTextStyle: _tooltipText,
                    builder:
                        (
                          BuildContext context,
                          ValueListenable<String?> focusedControlId,
                          InlineControlFocusState focusState,
                        ) => createMarkdownRichText(
                          const TextSpan(
                            text: fullText,
                            style: TextStyle(
                              fontSize: 16.0,
                              color: Color(0xFF000000),
                            ),
                          ),
                          tables: tables,
                          focusedControlId: focusedControlId,
                          focusState: focusState,
                          focusBorderColor: const Color(0xFF0969DA),
                          focusBorderWidth: 1.5,
                          focusBorderRadius: 4.0,
                        ),
                  ),
                ),
              ),
            ),
          );
          await tester.pump();

          // Exactly two focusable controls allocated (abbr is not focusable).
          expect(debugInlineControlFocusNodeCount, 2);

          SemanticsNode findByLabel(String label) {
            return _spokenNodes(tester).singleWhere(
              (SemanticsNode n) => n.getSemanticsData().label == label,
            );
          }

          final SemanticsNode refBefore = findByLabel('Footnote 1');
          final int refNodeId = refBefore.id;
          expect(
            refBefore,
            isSemantics(
              isLink: true,
              isButton: false,
              isFocusable: true,
              isFocused: false,
              hasTapAction: true,
            ),
          );

          final SemanticsNode abbrNode = findByLabel('HTML');
          expect(
            abbrNode.getSemanticsData().tooltip,
            'HyperText Markup Language',
          );

          final SemanticsNode backBefore = findByLabel(
            'Back to footnote reference 1',
          );
          expect(
            backBefore,
            isSemantics(
              isLink: true,
              isButton: false,
              isFocusable: true,
              isFocused: false,
              hasTapAction: true,
            ),
          );

          // Tab focuses footnoteRef first, keeps SemanticsNode.id stable, and
          // Enter activates it.
          await tester.sendKeyEvent(LogicalKeyboardKey.tab);
          await tester.pump();
          final SemanticsNode refFocused = findByLabel('Footnote 1');
          expect(refFocused.id, refNodeId);
          expect(
            refFocused,
            isSemantics(isLink: true, isFocusable: true, isFocused: true),
          );

          await tester.sendKeyEvent(LogicalKeyboardKey.enter);
          await tester.pump();
          expect(activations, const <String>['ref1']);

          // Tab advances to backLink and Space activates it.
          await tester.sendKeyEvent(LogicalKeyboardKey.tab);
          await tester.pump();
          final SemanticsNode backFocused = findByLabel(
            'Back to footnote reference 1',
          );
          expect(
            backFocused,
            isSemantics(isLink: true, isFocusable: true, isFocused: true),
          );

          await tester.sendKeyEvent(LogicalKeyboardKey.space);
          await tester.pump();
          expect(activations, const <String>['ref1', 'back1']);
        } finally {
          semanticsHandle.dispose();
        }
      },
    );

    testWidgets(
      'preserves a zero-length semanticsLabel slice immediately before a control',
      (WidgetTester tester) async {
        const TextSpan span = TextSpan(
          style: TextStyle(fontSize: 16.0, color: Color(0xFF000000)),
          children: <InlineSpan>[
            TextSpan(text: 'See '),
            TextSpan(text: '', semanticsLabel: 'Note '),
            TextSpan(text: '[1]'),
          ],
        );
        final InlineRunTables tables = InlineRunTables(
          controls: <InlineRunControl>[
            InlineRunControl(
              id: 'footnoteRef:1:0',
              start: 4,
              end: 7,
              kind: InlineControlKind.footnoteRef,
              semanticsLabel: 'Footnote 1',
              onActivate: () {},
            ),
          ],
        );

        final SemanticsHandle semanticsHandle = tester.ensureSemantics();
        try {
          await tester.pumpWidget(
            MaterialApp(
              home: Scaffold(
                body: InlineControlScope(
                  tables: tables,
                  tooltipBackgroundColor: _tooltipFill,
                  tooltipTextStyle: _tooltipText,
                  builder:
                      (
                        BuildContext context,
                        ValueListenable<String?> focusedControlId,
                        InlineControlFocusState focusState,
                      ) => createMarkdownRichText(
                        span,
                        tables: tables,
                        focusedControlId: focusedControlId,
                        focusState: focusState,
                      ),
                ),
              ),
            ),
          );
          await tester.pump();

          final List<String> labels = <String>[
            for (final SemanticsNode node in _spokenNodes(tester))
              node.getSemanticsData().label,
          ];
          expect(labels, const <String>['See Note ', 'Footnote 1']);
        } finally {
          semanticsHandle.dispose();
        }
      },
    );

    testWidgets(
      'emits a single spoken node for a plain-text InlineControlKind.link control',
      (WidgetTester tester) async {
        bool activated = false;
        final InlineRunTables tables = InlineRunTables(
          controls: <InlineRunControl>[
            InlineRunControl(
              id: 'link:docs:0',
              start: 5,
              end: 9,
              kind: InlineControlKind.link,
              onActivate: () => activated = true,
            ),
          ],
        );

        final SemanticsHandle semanticsHandle = tester.ensureSemantics();
        try {
          await tester.pumpWidget(
            MaterialApp(
              home: Scaffold(
                body: InlineControlScope(
                  tables: tables,
                  tooltipBackgroundColor: _tooltipFill,
                  tooltipTextStyle: _tooltipText,
                  builder:
                      (
                        BuildContext context,
                        ValueListenable<String?> focusedControlId,
                        InlineControlFocusState focusState,
                      ) => createMarkdownRichText(
                        const TextSpan(
                          text: 'Read docs now',
                          style: TextStyle(
                            fontSize: 16.0,
                            color: Color(0xFF000000),
                          ),
                        ),
                        tables: tables,
                        focusedControlId: focusedControlId,
                        focusState: focusState,
                      ),
                ),
              ),
            ),
          );
          await tester.pump();

          final List<SemanticsNode> spoken = _spokenNodes(tester);
          final List<String> labels = <String>[
            for (final SemanticsNode node in spoken)
              node.getSemanticsData().label,
          ];
          expect(labels, const <String>['Read ', 'docs', ' now']);

          final SemanticsNode linkNode = spoken[1];
          expect(linkNode.childrenCount, 0);
          expect(
            linkNode,
            isSemantics(
              label: 'docs',
              isLink: true,
              isFocusable: true,
              hasTapAction: true,
            ),
          );

          final SemanticsOwner owner = _semanticsOwner(tester);
          owner.performAction(linkNode.id, SemanticsAction.tap);
          expect(activated, isTrue);
        } finally {
          semanticsHandle.dispose();
        }
      },
    );

    testWidgets(
      'caps allocated focus and semantics nodes at maxControlsPerParagraph while registering anchors past the cap',
      (WidgetTester tester) async {
        debugResetInlineControlFocusNodeCount();
        addTearDown(debugResetInlineControlFocusNodeCount);

        final MarkdownController controller = MarkdownController();
        final ScrollController scrollController = ScrollController();
        final TapGestureRecognizer overCapTap = TapGestureRecognizer()
          ..onTap = () {};
        addTearDown(controller.dispose);
        addTearDown(scrollController.dispose);
        addTearDown(overCapTap.dispose);

        const int overCapCount = 20;
        const int total = maxControlsPerParagraph + overCapCount;
        final TextSpan span = TextSpan(
          style: const TextStyle(
            fontSize: 16.0,
            height: 1.5,
            color: Color(0xFF000000),
          ),
          children: <InlineSpan>[
            TextSpan(text: 'a' * maxControlsPerParagraph),
            for (int i = 0; i < overCapCount; i++)
              TextSpan(text: 'b', recognizer: overCapTap),
          ],
        );
        final InlineRunTables tables = InlineRunTables(
          controls: <InlineRunControl>[
            for (int i = 0; i < total; i++)
              InlineRunControl(
                id: 'footnoteRef:$i:$i',
                start: i,
                end: i + 1,
                kind: InlineControlKind.footnoteRef,
                semanticsLabel: 'Footnote $i',
                onActivate: () {},
              ),
            const InlineRunControl(
              id: 'anchor:over-cap:$total',
              start: total,
              end: total,
              kind: InlineControlKind.anchor,
              anchorSlugs: <String>['over-cap-anchor'],
            ),
          ],
        );

        final SemanticsHandle semanticsHandle = tester.ensureSemantics();
        try {
          await tester.pumpWidget(
            MaterialApp(
              home: Scaffold(
                body: SizedBox(
                  width: 240.0,
                  height: 200.0,
                  child: SingleChildScrollView(
                    controller: scrollController,
                    child: InlineControlScope(
                      tables: tables,
                      tooltipBackgroundColor: _tooltipFill,
                      tooltipTextStyle: _tooltipText,
                      controller: controller,
                      builder:
                          (
                            BuildContext context,
                            ValueListenable<String?> focusedControlId,
                            InlineControlFocusState focusState,
                          ) => createMarkdownRichText(
                            span,
                            tables: tables,
                            focusedControlId: focusedControlId,
                            focusState: focusState,
                          ),
                    ),
                  ),
                ),
              ),
            ),
          );
          await tester.pump();

          expect(debugInlineControlFocusNodeCount, maxControlsPerParagraph);

          final RenderParagraph paragraph = tester
              .renderObject<RenderParagraph>(
                find.byWidgetPredicate((Widget w) => w is RichText),
              );
          final List<SemanticsNode> directChildren = paragraph.debugSemantics!
              .debugListChildrenInOrder(DebugSemanticsDumpOrder.inverseHitTest);
          expect(directChildren, hasLength(maxControlsPerParagraph + 1));
          expect(directChildren.first.getSemanticsData().label, 'Footnote 0');
          final SemanticsNode lastActive =
              directChildren[maxControlsPerParagraph - 1];
          expect(
            lastActive.getSemanticsData().label,
            'Footnote ${maxControlsPerParagraph - 1}',
          );
          final SemanticsData tailData = directChildren.last.getSemanticsData();
          expect(tailData.label, 'b' * overCapCount);
          expect(tailData.flagsCollection.isLink, isFalse);

          expect(
            debugControllerRegisteredAnchorKeys(controller),
            contains('over-cap-anchor'),
          );
          expect(
            await controller.scrollToAnchor(
              'over-cap-anchor',
              duration: Duration.zero,
            ),
            isTrue,
          );
          await tester.pump();
          expect(scrollController.offset, greaterThan(200.0));
        } finally {
          semanticsHandle.dispose();
        }
      },
    );

    testWidgets(
      'paints focus ring, exposes reading-order focus rect, and reveals focused line-40 control',
      (WidgetTester tester) async {
        const Color focusColor = Color(0xFF0969DA);
        final ScrollController scrollController = ScrollController();
        addTearDown(scrollController.dispose);

        final List<String> words = <String>[
          for (int i = 0; i < 39; i++)
            'line${i.toString().padLeft(2, '0')}word00',
          '[1]',
          for (int i = 40; i < 60; i++)
            'line${i.toString().padLeft(2, '0')}word00',
        ];
        final String fullText = words.join(' ');
        final int refStart = fullText.indexOf('[1]');
        final int refEnd = refStart + 3;

        final InlineRunTables tables = InlineRunTables(
          controls: <InlineRunControl>[
            InlineRunControl(
              id: 'footnoteRef:1:0',
              start: refStart,
              end: refEnd,
              kind: InlineControlKind.footnoteRef,
              semanticsLabel: 'Footnote 1',
              onActivate: () {},
            ),
          ],
        );

        InlineControlFocusState? capturedFocusState;
        await tester.pumpWidget(
          MaterialApp(
            home: Scaffold(
              body: SizedBox(
                width: 240.0,
                height: 200.0,
                child: SingleChildScrollView(
                  controller: scrollController,
                  child: InlineControlScope(
                    tables: tables,
                    tooltipBackgroundColor: _tooltipFill,
                    tooltipTextStyle: _tooltipText,
                    builder:
                        (
                          BuildContext context,
                          ValueListenable<String?> focusedControlId,
                          InlineControlFocusState focusState,
                        ) {
                          capturedFocusState = focusState;
                          return createMarkdownRichText(
                            TextSpan(
                              text: fullText,
                              style: const TextStyle(
                                fontSize: 16.0,
                                height: 1.5,
                                color: Color(0xFF000000),
                              ),
                            ),
                            tables: tables,
                            focusedControlId: focusedControlId,
                            focusState: focusState,
                            focusBorderColor: focusColor,
                            focusBorderWidth: 1.5,
                            focusBorderRadius: 4.0,
                          );
                        },
                  ),
                ),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();

        final RenderParagraph paragraph = tester.renderObject<RenderParagraph>(
          find.byWidgetPredicate((Widget w) => w is RichText),
        );
        expect(scrollController.offset, 0.0);
        expect(
          paragraph,
          isNot(
            paints..rrect(
              color: focusColor,
              style: PaintingStyle.stroke,
              strokeWidth: 1.5,
            ),
          ),
        );

        capturedFocusState!.requestFocus('footnoteRef:1:0');
        await tester.pumpAndSettle();

        expect(
          paragraph,
          paints..rrect(
            color: focusColor,
            style: PaintingStyle.stroke,
            strokeWidth: 1.5,
          ),
        );
        expect(scrollController.offset, greaterThan(300.0));

        final FocusNode? primaryFocus = FocusManager.instance.primaryFocus;
        expect(primaryFocus, isNotNull);
        expect(primaryFocus!.rect.isEmpty, isFalse);

        final List<ui.TextBox> refBoxes = paragraph.getBoxesForSelection(
          TextSelection(baseOffset: refStart, extentOffset: refEnd),
        );
        expect(refBoxes, isNotEmpty);
        final Rect localFirst = refBoxes.first.toRect();
        final Rect expectedGlobal = Rect.fromPoints(
          paragraph.localToGlobal(localFirst.topLeft),
          paragraph.localToGlobal(localFirst.bottomRight),
        );
        _expectRectCloseTo(primaryFocus.rect, expectedGlobal);
      },
    );

    testWidgets(
      'skips truncated WidgetSpan placeholder semantics children under maxLines',
      (WidgetTester tester) async {
        final TextSpan span = TextSpan(
          style: const TextStyle(fontSize: 16.0, color: Color(0xFF000000)),
          children: <InlineSpan>[
            const TextSpan(text: '[1] '),
            WidgetSpan(
              child: Semantics(
                container: true,
                label: 'Visible chip',
                excludeSemantics: true,
                child: const SizedBox(width: 24.0, height: 16.0),
              ),
            ),
            const TextSpan(
              text: ' overflowing words that wrap past the first line ',
            ),
            WidgetSpan(
              child: Semantics(
                container: true,
                label: 'Truncated chip',
                excludeSemantics: true,
                child: const SizedBox(width: 24.0, height: 16.0),
              ),
            ),
          ],
        );
        final InlineRunTables tables = InlineRunTables(
          controls: <InlineRunControl>[
            InlineRunControl(
              id: 'footnoteRef:1:0',
              start: 0,
              end: 3,
              kind: InlineControlKind.footnoteRef,
              semanticsLabel: 'Footnote 1',
              onActivate: () {},
            ),
          ],
        );

        final SemanticsHandle semanticsHandle = tester.ensureSemantics();
        try {
          await tester.pumpWidget(
            MaterialApp(
              home: Scaffold(
                body: SizedBox(
                  width: 140.0,
                  child: InlineControlScope(
                    tables: tables,
                    tooltipBackgroundColor: _tooltipFill,
                    tooltipTextStyle: _tooltipText,
                    builder:
                        (
                          BuildContext context,
                          ValueListenable<String?> focusedControlId,
                          InlineControlFocusState focusState,
                        ) => createMarkdownRichText(
                          span,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          tables: tables,
                          focusedControlId: focusedControlId,
                          focusState: focusState,
                        ),
                  ),
                ),
              ),
            ),
          );
          await tester.pump();
          expect(tester.takeException(), isNull);

          final RenderParagraph paragraph = tester
              .renderObject<RenderParagraph>(
                find.byWidgetPredicate((Widget w) => w is RichText),
              );
          final RenderBox firstPlaceholder = paragraph.firstChild!;
          final RenderBox secondPlaceholder = paragraph.childAfter(
            firstPlaceholder,
          )!;
          final TextParentData firstData =
              firstPlaceholder.parentData! as TextParentData;
          final TextParentData secondData =
              secondPlaceholder.parentData! as TextParentData;
          expect(firstData.offset, isNotNull);
          expect(secondData.offset, isNull);

          final List<String> labels = <String>[
            for (final SemanticsNode node in _spokenNodes(tester))
              node.getSemanticsData().label,
          ];
          expect(labels, contains('Footnote 1'));
          expect(labels.where((String l) => l == 'Visible chip'), hasLength(1));
          expect(labels, isNot(contains('Truncated chip')));
        } finally {
          semanticsHandle.dispose();
        }
      },
    );

    testWidgets(
      'omits SemanticsAction.focus on iOS and exposes it on Android',
      (WidgetTester tester) async {
        addTearDown(() {
          debugDefaultTargetPlatformOverride = null;
        });

        final InlineRunTables tables = InlineRunTables(
          controls: <InlineRunControl>[
            InlineRunControl(
              id: 'footnoteRef:1:0',
              start: 0,
              end: 3,
              kind: InlineControlKind.footnoteRef,
              semanticsLabel: 'Footnote 1',
              onActivate: () {},
            ),
          ],
        );

        Widget buildHarness() => MaterialApp(
          key: UniqueKey(),
          home: Scaffold(
            body: InlineControlScope(
              tables: tables,
              tooltipBackgroundColor: _tooltipFill,
              tooltipTextStyle: _tooltipText,
              builder:
                  (
                    BuildContext context,
                    ValueListenable<String?> focusedControlId,
                    InlineControlFocusState focusState,
                  ) => createMarkdownRichText(
                    const TextSpan(
                      text: '[1]',
                      style: TextStyle(
                        fontSize: 16.0,
                        color: Color(0xFF000000),
                      ),
                    ),
                    tables: tables,
                    focusedControlId: focusedControlId,
                    focusState: focusState,
                  ),
            ),
          ),
        );

        final SemanticsHandle semanticsHandle = tester.ensureSemantics();
        try {
          debugDefaultTargetPlatformOverride = TargetPlatform.iOS;
          await tester.pumpWidget(buildHarness());
          await tester.pump();

          final SemanticsNode iosNode = _spokenNodes(tester).singleWhere(
            (SemanticsNode n) => n.getSemanticsData().label == 'Footnote 1',
          );
          expect(
            iosNode.getSemanticsData().hasAction(SemanticsAction.focus),
            isFalse,
          );
          expect(
            iosNode.getSemanticsData().hasAction(
              SemanticsAction.didGainAccessibilityFocus,
            ),
            isTrue,
          );

          debugDefaultTargetPlatformOverride = TargetPlatform.android;
          await tester.pumpWidget(buildHarness());
          await tester.pump();

          final SemanticsNode androidNode = _spokenNodes(tester).singleWhere(
            (SemanticsNode n) => n.getSemanticsData().label == 'Footnote 1',
          );
          expect(
            androidNode.getSemanticsData().hasAction(SemanticsAction.focus),
            isTrue,
          );
          expect(
            androidNode.getSemanticsData().hasAction(
              SemanticsAction.didGainAccessibilityFocus,
            ),
            isTrue,
          );
        } finally {
          debugDefaultTargetPlatformOverride = null;
          semanticsHandle.dispose();
        }
      },
    );

    testWidgets(
      'manages anchor registration and focus-node retirement across controller swap, rebuild, and unmount',
      (WidgetTester tester) async {
        debugResetInlineControlFocusNodeCount();
        addTearDown(debugResetInlineControlFocusNodeCount);

        final MarkdownController controllerA = MarkdownController();
        final MarkdownController controllerB = MarkdownController();
        addTearDown(controllerA.dispose);
        addTearDown(controllerB.dispose);

        const InlineRunTables alphaTables = InlineRunTables(
          controls: <InlineRunControl>[
            InlineRunControl(
              id: 'anchor:alpha:0',
              start: 0,
              end: 0,
              kind: InlineControlKind.anchor,
              anchorSlugs: <String>['alpha'],
            ),
          ],
        );
        const InlineRunTables betaTables = InlineRunTables(
          controls: <InlineRunControl>[
            InlineRunControl(
              id: 'anchor:beta:0',
              start: 0,
              end: 0,
              kind: InlineControlKind.anchor,
              anchorSlugs: <String>['beta'],
            ),
          ],
        );

        final Key anchorScopeKey = UniqueKey();
        Widget buildAnchorScope(
          InlineRunTables tables,
          MarkdownController controller,
        ) {
          return MaterialApp(
            home: Scaffold(
              body: InlineControlScope(
                key: anchorScopeKey,
                tables: tables,
                tooltipBackgroundColor: _tooltipFill,
                tooltipTextStyle: _tooltipText,
                controller: controller,
                builder:
                    (
                      BuildContext context,
                      ValueListenable<String?> focusedControlId,
                      InlineControlFocusState focusState,
                    ) => createMarkdownRichText(
                      const TextSpan(text: 'Anchored paragraph'),
                      tables: tables,
                      focusedControlId: focusedControlId,
                      focusState: focusState,
                    ),
              ),
            ),
          );
        }

        await tester.pumpWidget(buildAnchorScope(alphaTables, controllerA));
        await tester.pump();
        expect(debugControllerRegisteredAnchorKeys(controllerA), const <String>{
          'alpha',
        });
        expect(debugControllerRegisteredAnchorKeys(controllerB), isEmpty);

        // Swapping controller in didUpdateWidget unregisters old and registers new.
        await tester.pumpWidget(buildAnchorScope(alphaTables, controllerB));
        await tester.pump();
        expect(debugControllerRegisteredAnchorKeys(controllerA), isEmpty);
        expect(debugControllerRegisteredAnchorKeys(controllerB), const <String>{
          'alpha',
        });

        // Updating anchor slugs on the same controller removes old and adds new.
        await tester.pumpWidget(buildAnchorScope(betaTables, controllerB));
        await tester.pump();
        expect(debugControllerRegisteredAnchorKeys(controllerB), const <String>{
          'beta',
        });

        // Unmounting InlineControlScope unregisters slugs while controller lives.
        await tester.pumpWidget(
          const MaterialApp(home: Scaffold(body: SizedBox.shrink())),
        );
        await tester.pump();
        expect(debugControllerRegisteredAnchorKeys(controllerB), isEmpty);

        // Focus node retirement: removing a focused control disposes its node
        // and clears focus while reusing surviving focus nodes.
        final InlineRunTables twoFocusTables = InlineRunTables(
          controls: <InlineRunControl>[
            InlineRunControl(
              id: 'footnoteRef:a:0',
              start: 0,
              end: 1,
              kind: InlineControlKind.footnoteRef,
              semanticsLabel: 'Footnote A',
              onActivate: () {},
            ),
            InlineRunControl(
              id: 'footnoteRef:b:1',
              start: 2,
              end: 3,
              kind: InlineControlKind.footnoteRef,
              semanticsLabel: 'Footnote B',
              onActivate: () {},
            ),
          ],
        );
        final InlineRunTables onlyBTables = InlineRunTables(
          controls: <InlineRunControl>[twoFocusTables.controls[1]],
        );
        final InlineRunTables bAndCTables = InlineRunTables(
          controls: <InlineRunControl>[
            twoFocusTables.controls[1],
            InlineRunControl(
              id: 'footnoteRef:c:2',
              start: 4,
              end: 5,
              kind: InlineControlKind.footnoteRef,
              semanticsLabel: 'Footnote C',
              onActivate: () {},
            ),
          ],
        );

        final Key focusScopeKey = UniqueKey();
        ValueListenable<String?>? capturedFocusedId;
        InlineControlFocusState? capturedFocusState;
        Widget buildFocusScope(InlineRunTables tables) {
          return MaterialApp(
            home: Scaffold(
              body: InlineControlScope(
                key: focusScopeKey,
                tables: tables,
                tooltipBackgroundColor: _tooltipFill,
                tooltipTextStyle: _tooltipText,
                builder:
                    (
                      BuildContext context,
                      ValueListenable<String?> focusedControlId,
                      InlineControlFocusState focusState,
                    ) {
                      capturedFocusedId = focusedControlId;
                      capturedFocusState = focusState;
                      return createMarkdownRichText(
                        const TextSpan(text: 'A B C'),
                        tables: tables,
                        focusedControlId: focusedControlId,
                        focusState: focusState,
                      );
                    },
              ),
            ),
          );
        }

        await tester.pumpWidget(buildFocusScope(twoFocusTables));
        await tester.pump();
        expect(debugInlineControlFocusNodeCount, 2);

        capturedFocusState!.requestFocus('footnoteRef:a:0');
        await tester.pump();
        expect(capturedFocusedId!.value, 'footnoteRef:a:0');
        expect(capturedFocusState!.isFocused('footnoteRef:a:0'), isTrue);
        final FocusNode retiredNode = FocusManager.instance.primaryFocus!;

        await tester.pumpWidget(buildFocusScope(onlyBTables));
        await tester.pump();
        expect(debugInlineControlFocusNodeCount, 2);
        expect(capturedFocusedId!.value, isNull);
        expect(capturedFocusState!.isFocused('footnoteRef:a:0'), isFalse);
        expect(retiredNode.hasPrimaryFocus, isFalse);
        expect(() => retiredNode.addListener(() {}), throwsFlutterError);

        await tester.pumpWidget(buildFocusScope(bAndCTables));
        await tester.pump();
        expect(debugInlineControlFocusNodeCount, 3);
      },
    );
  });

  group('in-run FootnoteRefNode controls and layout', () {
    MarkdownThemeData ahemTheme({
      double fontSize = 16.0,
      double lineHeight = 1.0,
      Color foreground = const Color(0xFF000000),
      Color? findMatchColor,
      Color? currentFindMatchColor,
      Color? accent,
      MarkdownChromeMetrics? chromeMetrics,
    }) {
      return const MarkdownThemeData.light().copyWith(
        fontFamily: 'Ahem',
        fontSize: fontSize,
        lineHeight: lineHeight,
        foreground: foreground,
        pageBackground: const Color(0xFFFFFFFF),
        findMatchColor: findMatchColor,
        currentFindMatchColor: currentFindMatchColor,
        accent: accent,
        chromeMetrics: chromeMetrics,
      );
    }

    int countWidgetSpans(InlineSpan span) {
      if (span is WidgetSpan) {
        return 1;
      }
      if (span is TextSpan) {
        int count = 0;
        final List<InlineSpan>? children = span.children;
        if (children != null) {
          for (final InlineSpan child in children) {
            count += countWidgetSpans(child);
          }
        }
        return count;
      }
      return 0;
    }

    RenderParagraph findParagraphContaining(WidgetTester tester, String text) {
      final Finder finder = find.byWidgetPredicate(
        (Widget w) =>
            w is RichText &&
            w.text.toPlainText(includeSemanticsLabels: false).contains(text),
      );
      expect(finder, findsWidgets, reason: 'Paragraph holding "$text"');
      return tester.renderObject<RenderParagraph>(finder.first);
    }

    Future<Uint8List> captureBoundaryPixels(
      WidgetTester tester,
      GlobalKey boundaryKey,
    ) async {
      final RenderRepaintBoundary boundary =
          boundaryKey.currentContext!.findRenderObject()!
              as RenderRepaintBoundary;
      final ByteData? bytes = await tester.runAsync<ByteData?>(() async {
        final ui.Image image = await boundary.toImage();
        try {
          return await image.toByteData();
        } finally {
          image.dispose();
        }
      });
      return bytes!.buffer.asUint8List();
    }

    Color pixelInBoundary(
      Uint8List rgba,
      GlobalKey boundaryKey,
      RenderBox box,
      Offset local,
    ) {
      final RenderBox boundaryBox =
          boundaryKey.currentContext!.findRenderObject()! as RenderBox;
      final Offset inBoundary =
          box.localToGlobal(local) - boundaryBox.localToGlobal(Offset.zero);
      final int width = boundaryBox.size.width.round();
      final int x = inBoundary.dx.floor();
      final int y = inBoundary.dy.floor();
      final int i = (y * width + x) * 4;
      return Color.fromARGB(rgba[i + 3], rgba[i], rgba[i + 1], rgba[i + 2]);
    }

    // Mutation: build FootnoteRefNode as a WidgetSpan -> 'bbbbbbbbbb' stays
    // on line 1 while '[1]' breaks alone onto line 2, and countWidgetSpans > 0.
    testWidgets(
      'keeps footnote references attached to their preceding word on wrap with zero WidgetSpans',
      (WidgetTester tester) async {
        final MarkdownThemeData theme = ahemTheme(
          fontSize: 16.0,
          lineHeight: 1.0,
        );
        const String source = 'aaaa bbbbbbbbbb[^1] cc\n\n[^1]: note\n';

        for (final MarkdownOptions options in const <MarkdownOptions>[
          MarkdownOptions(),
          MarkdownOptions.github(),
        ]) {
          await tester.pumpWidget(
            MaterialApp(
              home: Scaffold(
                body: Align(
                  alignment: Alignment.topLeft,
                  child: SizedBox(
                    width: 255.0,
                    child: MarkdownView(
                      source,
                      key: UniqueKey(),
                      options: options,
                      theme: theme,
                      scrollable: false,
                      selectable: false,
                    ),
                  ),
                ),
              ),
            ),
          );
          await tester.pump();

          final Finder richFinder = find.byWidgetPredicate(
            (Widget w) =>
                w is RichText &&
                w.text
                    .toPlainText(includeSemanticsLabels: false)
                    .contains('bbbbbbbbbb[1]'),
          );
          expect(richFinder, findsOneWidget);
          expect(
            find.ancestor(
              of: richFinder,
              matching: find.byType(MarkdownRichText),
            ),
            findsOneWidget,
          );
          expect(
            find.ancestor(
              of: richFinder,
              matching: find.byType(MarkdownParagraphLeaf),
            ),
            findsNothing,
          );

          final RenderParagraph rp = tester.renderObject<RenderParagraph>(
            richFinder,
          );
          final String plain = rp.text.toPlainText(
            includeSemanticsLabels: false,
          );
          expect(countWidgetSpans(rp.text), 0);
          expect(plain, isNot(contains('\uFFFC')));

          final int refStart = plain.indexOf('[1]');
          expect(refStart, greaterThan(0));
          final ui.TextBox firstA = rp
              .getBoxesForSelection(
                const TextSelection(baseOffset: 0, extentOffset: 1),
              )
              .first;
          final ui.TextBox lastB = rp
              .getBoxesForSelection(
                TextSelection(baseOffset: refStart - 1, extentOffset: refStart),
              )
              .first;
          final ui.TextBox firstBracket = rp
              .getBoxesForSelection(
                TextSelection(baseOffset: refStart, extentOffset: refStart + 1),
              )
              .first;
          final double expectedDy =
              -theme.chromeMetrics.footnoteRefOffsetFactor * 16.0;

          expect(lastB.top, greaterThanOrEqualTo(firstA.bottom - 0.5));
          expect(
            firstBracket.top - expectedDy,
            greaterThanOrEqualTo(lastB.top - 0.5),
          );
          expect(
            firstBracket.top - expectedDy,
            lessThanOrEqualTo(lastB.bottom),
          );
          expect(firstBracket.left, greaterThanOrEqualTo(lastB.right - 0.5));
        }
      },
    );

    // Mutations:
    // (a) drop shift in getBoxesForSelection / getOffsetForCaret -> shifted
    //     box delta or end handle dy fails;
    // (b) keep isButton: true -> semantics link/button check fails;
    // (c) put 'Footnote 1' on TextSpan.semanticsLabel -> highlightInlineSpan
    //     skips '[1]' and find highlight green pixel disappears;
    // (d) paint focus ring around unshifted boxes -> raised top ring pixel has
    //     no blue and vacated baseline slot picks up blue.
    testWidgets(
      'shifts selection boxes, end handle, find highlight, and keyboard focus ring onto the raised footnote reference',
      (WidgetTester tester) async {
        const String source = 'See[^1]\n\n[^1]: note\n';
        final MarkdownThemeData selTheme = ahemTheme(
          fontSize: 16.0,
          lineHeight: 1.0,
        );
        String? selected;

        await tester.pumpWidget(
          MaterialApp(
            home: Scaffold(
              body: Align(
                alignment: Alignment.topLeft,
                child: SizedBox(
                  width: 240.0,
                  height: 160.0,
                  child: SelectionArea(
                    onSelectionChanged: (SelectedContent? content) {
                      selected = content?.plainText;
                    },
                    child: Padding(
                      padding: const EdgeInsets.all(24.0),
                      child: MarkdownView(
                        source,
                        theme: selTheme,
                        scrollable: false,
                        selectable: true,
                      ),
                    ),
                  ),
                ),
              ),
            ),
          ),
        );
        await tester.pump();

        final Finder richFinder = find.byWidgetPredicate(
          (Widget w) =>
              w is RichText &&
              w.text.toPlainText(includeSemanticsLabels: false) == 'See[1]',
        );
        expect(richFinder, findsOneWidget);
        final RenderParagraph rp = tester.renderObject<RenderParagraph>(
          richFinder,
        );
        final MarkdownTextLayout layout = markdownTextLayoutOf(rp)!;
        final double expectedDy =
            -selTheme.chromeMetrics.footnoteRefOffsetFactor * 16.0;
        final ui.TextBox unshiftedBox = layout.boxesForRange(3, 6).first;
        final ui.TextBox shiftedBox = rp
            .getBoxesForSelection(
              const TextSelection(baseOffset: 3, extentOffset: 6),
            )
            .first;
        expect(shiftedBox.top - unshiftedBox.top, closeTo(expectedDy, 0.25));
        expect(
          shiftedBox.bottom - unshiftedBox.bottom,
          closeTo(expectedDy, 0.25),
        );

        final SelectionContainer container = tester.widget<SelectionContainer>(
          find
              .ancestor(
                of: richFinder,
                matching: find.byType(SelectionContainer),
              )
              .first,
        );
        final StaticSelectionContainerDelegate delegate =
            container.delegate! as StaticSelectionContainerDelegate;
        delegate.dispatchSelectionEvent(const SelectAllSelectionEvent());
        await tester.pump();
        expect(delegate.getSelectedContent()?.plainText, 'See[1]');

        // Drag-select ending on the raised '[1]' glyph.
        selected = null;
        final Rect shiftedRect = shiftedBox.toRect();
        final TestGesture drag = await tester.startGesture(
          rp.localToGlobal(const Offset(4.0, 8.0)),
          kind: PointerDeviceKind.mouse,
        );
        await tester.pump();
        await drag.moveTo(
          rp.localToGlobal(
            Offset(shiftedRect.right - 1.0, shiftedRect.center.dy),
          ),
        );
        await tester.pump();
        await drag.up();
        await tester.pump();
        expect(selected, 'See[1]');

        const TextPosition endPos = TextPosition(
          offset: 6,
          affinity: TextAffinity.upstream,
        );
        final double expectedEndHandleDy =
            layout.caretOffset(endPos).dy +
            layout.caretHeight(endPos) +
            expectedDy;
        final double actualEndHandleDy = delegate
            .selectables
            .first
            .value
            .endSelectionPoint!
            .localPosition
            .dy;
        expect(actualEndHandleDy, closeTo(expectedEndHandleDy, 0.5));

        // Find highlight + Tab focus ring pixels and link semantics.
        const Color matchGreen = Color(0xFF00CC44);
        const Color focusBlue = Color(0xFF0044FF);
        final MarkdownThemeData findTheme = ahemTheme(
          fontSize: 20.0,
          lineHeight: 1.0,
          foreground: const Color(0x40000000),
          findMatchColor: matchGreen,
          currentFindMatchColor: matchGreen,
          accent: focusBlue,
          chromeMetrics: const MarkdownChromeMetrics(
            focusBorderWidth: 2.0,
            focusBorderRadius: 0.0,
          ),
        );
        final MarkdownController controller = MarkdownController();
        addTearDown(controller.dispose);
        final GlobalKey boundaryKey = GlobalKey();
        final SemanticsHandle semantics = tester.ensureSemantics();
        try {
          await tester.pumpWidget(
            MaterialApp(
              home: Scaffold(
                body: Align(
                  alignment: Alignment.topLeft,
                  child: RepaintBoundary(
                    key: boundaryKey,
                    child: ColoredBox(
                      color: const Color(0xFFFFFFFF),
                      child: SizedBox(
                        width: 240.0,
                        height: 160.0,
                        child: Padding(
                          padding: const EdgeInsets.all(24.0),
                          child: FocusTraversalGroup(
                            policy: ReadingOrderTraversalPolicy(),
                            child: MarkdownView(
                              source,
                              key: UniqueKey(),
                              controller: controller,
                              theme: findTheme,
                              scrollable: false,
                              selectable: false,
                            ),
                          ),
                        ),
                      ),
                    ),
                  ),
                ),
              ),
            ),
          );
          await tester.pump();

          final List<MarkdownTextMatch> matches = controller.find('[1]');
          expect(matches, hasLength(1));
          controller.setHighlights(matches);
          await tester.pump();

          await tester.sendKeyEvent(LogicalKeyboardKey.tab);
          await tester.pump();

          expect(find.semantics.byLabel('Footnote 1'), findsOne);
          final SemanticsNode refNode = find.semantics
              .byLabel('Footnote 1')
              .evaluate()
              .single;
          expect(
            refNode,
            isSemantics(
              isLink: true,
              isButton: false,
              isFocusable: true,
              isFocused: true,
              hasTapAction: true,
            ),
          );

          final RenderParagraph findRp = findParagraphContaining(
            tester,
            'See[1]',
          );
          final Rect findRect = findRp
              .getBoxesForSelection(
                const TextSelection(baseOffset: 3, extentOffset: 6),
              )
              .first
              .toRect();
          final Uint8List rgba = await captureBoundaryPixels(
            tester,
            boundaryKey,
          );

          final Color interior = pixelInBoundary(
            rgba,
            boundaryKey,
            findRp,
            Offset(findRect.center.dx, findRect.center.dy),
          );
          // A matched glyph draws in markdownTextOnFill's colour for its fill,
          // black on this green, and an Ahem glyph covers its whole box, while
          // the unmatched text draws in translucent grey.
          expect(
            (interior.r * 255).round() < 16 &&
                (interior.g * 255).round() < 16 &&
                (interior.b * 255).round() < 16,
            isTrue,
            reason:
                'Expected the black matched glyph inside shifted [1], got '
                '$interior',
          );

          final Color topRing = pixelInBoundary(
            rgba,
            boundaryKey,
            findRp,
            Offset(findRect.center.dx, findRect.top - 1.0),
          );
          expect(
            (topRing.b * 255).round() - (topRing.r * 255).round(),
            greaterThan(120),
            reason: 'Expected blue focus ring at shifted [1] top, got $topRing',
          );

          final Color baseline = pixelInBoundary(
            rgba,
            boundaryKey,
            findRp,
            Offset(findRect.center.dx, 18.0),
          );
          expect(
            (baseline.r * 255).round() > 240 &&
                (baseline.g * 255).round() > 240 &&
                (baseline.b * 255).round() > 240,
            isTrue,
            reason: 'Expected clear baseline slot, got $baseline',
          );
        } finally {
          semantics.dispose();
        }
      },
    );

    // Mutations:
    // (a) omit shifted regions in _SafeRenderParagraph.hitTest -> tapping
    //     above the paragraph's top inside the blockquote top padding band
    //     misses '[1]';
    // (b) omit unshift in _SafeRenderParagraph.hitTestChildren -> tapping
    //     above line 2's top inside raised '[1]' hits line 1 and misses '[1]'.
    testWidgets(
      '[difference: superscript-hit-row] hit-tests shifted footnote references above line 2 and inside a row top padding band but never above the block row',
      (WidgetTester tester) async {
        final MarkdownThemeData theme = ahemTheme(
          fontSize: 24.0,
          lineHeight: 1.0,
        );
        final String spacer = List<String>.generate(
          16,
          (int i) => 'Spacer paragraph $i.',
        ).join('\n\n');

        // Case (a): line 2 starts with 'word[^1]'; tapping above line 2's top
        // inside the raised pixels of '[1]' scrolls to 'fn-1'.
        final MarkdownController ctrlA = MarkdownController();
        final ScrollController scrollA = ScrollController();
        addTearDown(() {
          ctrlA.dispose();
          scrollA.dispose();
        });
        await tester.pumpWidget(
          MaterialApp(
            home: Scaffold(
              body: Align(
                alignment: Alignment.topLeft,
                child: SizedBox(
                  width: 400.0,
                  height: 160.0,
                  child: MarkdownView(
                    'First line\\\nword[^1]\n\n$spacer\n\n[^1]: Target note.\n',
                    key: UniqueKey(),
                    controller: ctrlA,
                    scrollController: scrollA,
                    theme: theme,
                    selectable: false,
                  ),
                ),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();

        final RenderParagraph rpA = findParagraphContaining(tester, 'word[1]');
        final String plainA = rpA.text.toPlainText(
          includeSemanticsLabels: false,
        );
        final int wordStartA = plainA.indexOf('word');
        final int refStartA = plainA.indexOf('[1]');
        final double line2Top = rpA
            .getBoxesForSelection(
              TextSelection(
                baseOffset: wordStartA,
                extentOffset: wordStartA + 4,
              ),
            )
            .first
            .top;
        final Rect refRectA = rpA
            .getBoxesForSelection(
              TextSelection(baseOffset: refStartA, extentOffset: refStartA + 3),
            )
            .first
            .toRect();
        expect(refRectA.top, lessThan(line2Top - 0.5));
        expect(scrollA.offset, 0.0);

        await tester.tapAt(
          rpA.localToGlobal(
            Offset(refRectA.center.dx, (refRectA.top + line2Top) / 2.0),
          ),
        );
        await tester.pumpAndSettle();
        expect(scrollA.offset, greaterThan(0.0));

        // Case (b1): top-level paragraph below a preceding paragraph. Inspect
        // the render tree between the block row and the paragraph: the row top
        // is flush with the paragraph top, and tapping 1 px above the block
        // row top hits nothing.
        final MarkdownController ctrlB1 = MarkdownController();
        final ScrollController scrollB1 = ScrollController();
        addTearDown(() {
          ctrlB1.dispose();
          scrollB1.dispose();
        });
        await tester.pumpWidget(
          MaterialApp(
            home: Scaffold(
              body: Align(
                alignment: Alignment.topLeft,
                child: SizedBox(
                  width: 400.0,
                  height: 160.0,
                  child: MarkdownView(
                    'Preceding paragraph.\n\nword[^1]\n\n$spacer\n\n[^1]: Target note.\n',
                    key: UniqueKey(),
                    controller: ctrlB1,
                    scrollController: scrollB1,
                    theme: theme,
                    selectable: false,
                  ),
                ),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();

        final RenderParagraph rpB1 = findParagraphContaining(tester, 'word[1]');
        final String plainB1 = rpB1.text.toPlainText(
          includeSemanticsLabels: false,
        );
        final int refStartB1 = plainB1.indexOf('[1]');
        final Rect refRectB1 = rpB1
            .getBoxesForSelection(
              TextSelection(
                baseOffset: refStartB1,
                extentOffset: refStartB1 + 3,
              ),
            )
            .first
            .toRect();
        RenderMarkdownRowBox? rowB1;
        for (RenderObject? p = rpB1.parent; p != null; p = p.parent) {
          if (p is RenderMarkdownRowBox) {
            rowB1 = p;
            break;
          }
        }
        expect(rowB1, isNotNull);
        final double paraTopB1 = rpB1.localToGlobal(Offset.zero).dy;
        final double rowTopB1 = rowB1!.localToGlobal(Offset.zero).dy;
        expect(paraTopB1, closeTo(rowTopB1, 0.01));
        expect(refRectB1.top, lessThan(-0.5));

        await tester.tapAt(
          Offset(
            rpB1.localToGlobal(Offset(refRectB1.center.dx, 0.0)).dx,
            rowTopB1 - 1.0,
          ),
        );
        await tester.pumpAndSettle();
        expect(scrollB1.offset, 0.0);

        // Case (b2): blockquote row whose top RenderPadding reaches the
        // paragraph directly with no intermediate zero-top box between.
        final MarkdownController ctrlB2 = MarkdownController();
        final ScrollController scrollB2 = ScrollController();
        addTearDown(() {
          ctrlB2.dispose();
          scrollB2.dispose();
        });
        await tester.pumpWidget(
          MaterialApp(
            home: Scaffold(
              body: Align(
                alignment: Alignment.topLeft,
                child: SizedBox(
                  width: 400.0,
                  height: 160.0,
                  child: MarkdownView(
                    'Preceding paragraph.\n\n> word[^1]\n\n$spacer\n\n[^1]: Target note.\n',
                    key: UniqueKey(),
                    controller: ctrlB2,
                    scrollController: scrollB2,
                    theme: theme,
                    selectable: false,
                  ),
                ),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();

        final RenderParagraph rpB2 = findParagraphContaining(tester, 'word[1]');
        final String plainB2 = rpB2.text.toPlainText(
          includeSemanticsLabels: false,
        );
        final int refStartB2 = plainB2.indexOf('[1]');
        final Rect refRectB2 = rpB2
            .getBoxesForSelection(
              TextSelection(
                baseOffset: refStartB2,
                extentOffset: refStartB2 + 3,
              ),
            )
            .first
            .toRect();
        // Precondition: the direct parent is a RenderPadding whose top sits
        // well above the paragraph's top with no zero-top box in between.
        expect(rpB2.parent, isA<RenderPadding>());
        final RenderPadding paddingB2 = rpB2.parent! as RenderPadding;
        final double paraTopB2 = rpB2.localToGlobal(Offset.zero).dy;
        final double padTopB2 = paddingB2.localToGlobal(Offset.zero).dy;
        expect(paraTopB2 - padTopB2, greaterThanOrEqualTo(8.0));

        RenderMarkdownRowBox? rowB2;
        for (RenderObject? p = paddingB2.parent; p != null; p = p.parent) {
          if (p is RenderMarkdownRowBox) {
            rowB2 = p;
            break;
          }
        }
        expect(rowB2, isNotNull);
        final double rowTopB2 = rowB2!.localToGlobal(Offset.zero).dy;
        expect(refRectB2.top, lessThan(-0.5));

        // Tapping 1 px above the outer block row top hits nothing.
        await tester.tapAt(
          Offset(
            rpB2.localToGlobal(Offset(refRectB2.center.dx, 0.0)).dx,
            rowTopB2 - 1.0,
          ),
        );
        await tester.pumpAndSettle();
        expect(scrollB2.offset, 0.0);

        // Tapping inside the top padding band above the paragraph's top on
        // '[1]'s raised pixels activates '[1]' and scrolls to 'fn-1'.
        final Offset raisedBandGlobal = rpB2.localToGlobal(
          Offset(refRectB2.center.dx, refRectB2.top / 2.0),
        );
        expect(raisedBandGlobal.dy, lessThan(paraTopB2));
        expect(raisedBandGlobal.dy, greaterThan(padTopB2));
        await tester.tapAt(raisedBandGlobal);
        await tester.pumpAndSettle();
        expect(scrollB2.offset, greaterThan(0.0));
      },
    );

    // Mutations:
    // (a) omit focus attachment or keyboard Enter/Space handler -> Tab does
    //     not focus Footnote 1/2 or Enter/Space fails to scroll;
    // (b) omit paragraph.showOnScreen(rect:) on focus gain -> Tab 7 times in
    //     a 60-line paragraph leaves [^7] off-screen below the 200 px viewport.
    testWidgets(
      'traverses footnote references with Tab, activates with Enter and Space, and reveals deep off-screen references in a 60-line paragraph',
      (WidgetTester tester) async {
        final String spacer = List<String>.generate(
          20,
          (int i) => 'Spacer paragraph $i.',
        ).join('\n\n');
        final String twoRefSource =
            'First[^1] and second[^2].\n\n$spacer\n\n[^1]: One.\n[^2]: Two.\n';

        Future<void> verifyTabAndKey(LogicalKeyboardKey activationKey) async {
          final MarkdownController controller = MarkdownController();
          final ScrollController scrollController = ScrollController();
          addTearDown(() {
            controller.dispose();
            scrollController.dispose();
          });
          final SemanticsHandle semantics = tester.ensureSemantics();
          try {
            await tester.pumpWidget(
              MaterialApp(
                home: Scaffold(
                  body: Align(
                    alignment: Alignment.topLeft,
                    child: SizedBox(
                      width: 400.0,
                      height: 180.0,
                      child: FocusTraversalGroup(
                        policy: ReadingOrderTraversalPolicy(),
                        child: MarkdownView(
                          twoRefSource,
                          key: UniqueKey(),
                          controller: controller,
                          scrollController: scrollController,
                          selectable: false,
                        ),
                      ),
                    ),
                  ),
                ),
              ),
            );
            await tester.pumpAndSettle();
            expect(scrollController.offset, 0.0);

            await tester.sendKeyEvent(LogicalKeyboardKey.tab);
            await tester.pump();
            expect(
              find.semantics.byLabel('Footnote 1').evaluate().single,
              isSemantics(
                isLink: true,
                isButton: false,
                isFocusable: true,
                isFocused: true,
              ),
            );
            expect(
              find.semantics.byLabel('Footnote 2').evaluate().single,
              isSemantics(
                isLink: true,
                isButton: false,
                isFocusable: true,
                isFocused: false,
              ),
            );

            await tester.sendKeyEvent(LogicalKeyboardKey.tab);
            await tester.pump();
            expect(
              find.semantics.byLabel('Footnote 2').evaluate().single,
              isSemantics(
                isLink: true,
                isButton: false,
                isFocusable: true,
                isFocused: true,
              ),
            );

            await tester.sendKeyEvent(activationKey);
            await tester.pumpAndSettle();
            expect(scrollController.offset, greaterThan(0.0));
            expect(find.textContaining('Two.'), findsOneWidget);
          } finally {
            semantics.dispose();
          }
        }

        await verifyTabAndKey(LogicalKeyboardKey.enter);
        await verifyTabAndKey(LogicalKeyboardKey.space);

        // 60-line paragraph in a 200 px tall viewport with 7 references.
        final Map<int, int> refLines = <int, int>{
          1: 1,
          10: 2,
          19: 3,
          28: 4,
          37: 5,
          46: 6,
          55: 7,
        };
        final StringBuffer tallBuf = StringBuffer();
        for (int line = 1; line <= 60; line++) {
          final int? refNum = refLines[line];
          final String body = refNum != null
              ? 'Line $line citation[^$refNum]'
              : 'Line $line filler text';
          tallBuf.write(line < 60 ? '$body\\\n' : '$body\n\n');
        }
        for (int r = 1; r <= 7; r++) {
          tallBuf.writeln('[^$r]: Note $r.');
        }

        final ScrollController tallScroll = ScrollController();
        addTearDown(tallScroll.dispose);
        final GlobalKey viewportKey = GlobalKey();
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
                      tallBuf.toString(),
                      key: UniqueKey(),
                      scrollController: tallScroll,
                      theme: ahemTheme(fontSize: 16.0, lineHeight: 1.25),
                      selectable: false,
                    ),
                  ),
                ),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();

        final Rect viewportRect = tester.getRect(find.byKey(viewportKey));
        final RenderParagraph tallRp = findParagraphContaining(
          tester,
          'Line 55 citation[7]',
        );
        final String tallPlain = tallRp.text.toPlainText(
          includeSemanticsLabels: false,
        );
        final int ref7Start = tallPlain.indexOf('[7]');
        expect(ref7Start, greaterThan(0));
        final Rect initialRef7 = tallRp
            .getBoxesForSelection(
              TextSelection(baseOffset: ref7Start, extentOffset: ref7Start + 3),
            )
            .first
            .toRect()
            .shift(tallRp.localToGlobal(Offset.zero));
        expect(tallScroll.offset, 0.0);
        expect(initialRef7.bottom, greaterThan(viewportRect.bottom));

        for (int step = 0; step < 7; step++) {
          await tester.sendKeyEvent(LogicalKeyboardKey.tab);
          await tester.pumpAndSettle();
        }

        final Rect revealedRef7 = tallRp
            .getBoxesForSelection(
              TextSelection(baseOffset: ref7Start, extentOffset: ref7Start + 3),
            )
            .first
            .toRect()
            .shift(tallRp.localToGlobal(Offset.zero));
        expect(tallScroll.offset, greaterThan(0.0));
        expect(revealedRef7.top, greaterThanOrEqualTo(viewportRect.top - 1.0));
        expect(
          revealedRef7.bottom,
          lessThanOrEqualTo(viewportRect.bottom + 1.0),
        );
      },
    );

    // Mutation: advance assembleInlineSemantics cursor by semanticsLabel.length
    // instead of info.text.length -> missing or misaligned 'Footnote 1' / 'x'
    // nodes or RangeError.
    testWidgets(
      'keeps footnote reference and link semantics aligned after bdi and dir-rtl spans in RTL paragraphs',
      (WidgetTester tester) async {
        final MarkdownThemeData rtlTheme = ahemTheme(
          fontSize: 16.0,
          lineHeight: 1.2,
        );
        final List<({String source, MarkdownOptions options})> cases =
            <({String source, MarkdownOptions options})>[
              (
                source: '<bdi>User إيان</bdi> \$x\$ [^1] [x](https://example.com)\n\n[^1]: note\n',
                options: const MarkdownOptions.github().copyWith(
                  htmlTagSet: MarkdownHtmlTagSet.engine,
                ),
              ),
              (
                source: '<span dir="rtl">User إيان</span> \$x\$ [^1] [x](https://example.com)\n\n[^1]: note\n',
                options: const MarkdownOptions.github(),
              ),
            ];

        final SemanticsHandle semantics = tester.ensureSemantics();
        try {
          for (final ({String source, MarkdownOptions options}) entry
              in cases) {
            await tester.pumpWidget(
              MaterialApp(
                home: Directionality(
                  textDirection: TextDirection.rtl,
                  child: Scaffold(
                    body: SizedBox(
                      width: 600.0,
                      child: MarkdownView(
                        entry.source,
                        key: UniqueKey(),
                        options: entry.options,
                        theme: rtlTheme,
                        scrollable: false,
                        selectable: false,
                        delegates: MarkdownBuilderDelegates(
                          onTapLink: (String _, String? _) {},
                          mathInlineBuilder:
                              (
                                BuildContext _,
                                MathInlineNode node,
                                TextStyle style,
                                GestureRecognizer? _,
                              ) => TextSpan(
                                text: node.latex,
                                style: style,
                                semanticsLabel: 'expanded formula',
                                semanticsIdentifier: 'formula-x',
                              ),
                        ),
                      ),
                    ),
                  ),
                ),
              ),
            );
            await tester.pump();
            expect(tester.takeException(), isNull, reason: entry.source);

            expect(
              find.semantics.byLabel('expanded formula'),
              findsOne,
              reason: entry.source,
            );
            expect(
              find.semantics.byLabel('Footnote 1'),
              findsOne,
              reason: entry.source,
            );
            expect(find.semantics.byLabel('x'), findsOne, reason: entry.source);
            final SemanticsNode refNode = find.semantics
                .byLabel('Footnote 1')
                .evaluate()
                .single;
            final SemanticsNode linkNode = find.semantics
                .byLabel('x')
                .evaluate()
                .single;
            expect(refNode.id, isNot(linkNode.id), reason: entry.source);
            expect(
              refNode,
              isSemantics(
                isLink: true,
                isButton: false,
                isFocusable: true,
                hasTapAction: true,
              ),
              reason: entry.source,
            );
            expect(
              linkNode,
              isSemantics(isLink: true, hasTapAction: true),
              reason: entry.source,
            );

            final RenderParagraph rp = findParagraphContaining(tester, '[1]');
            final String plain = rp.text.toPlainText(
              includeSemanticsLabels: false,
            );
            final int refStart = plain.indexOf('[1]');
            final int linkStart = plain.indexOf('x', refStart + 3);
            expect(refStart, greaterThan(0), reason: entry.source);
            expect(linkStart, greaterThan(refStart), reason: entry.source);
            expect(
              refNode.rect.overlaps(linkNode.rect),
              isFalse,
              reason: entry.source,
            );
            _expectRectCloseTo(
              refNode.rect,
              _expectedPaddedSemanticsRect(rp, refStart, refStart + 3),
              tolerance: 0.5,
              reason: entry.source,
            );
            _expectRectCloseTo(
              linkNode.rect,
              _expectedPaddedSemanticsRect(rp, linkStart, linkStart + 1),
              tolerance: 0.5,
              reason: entry.source,
            );
          }
        } finally {
          semantics.dispose();
        }
      },
    );

    // Mutations:
    // (a) omit maxControlsPerParagraph -> debugInlineControlFocusNodeCount
    //     reaches 2000 instead of 1024;
    // (b) drop TapGestureRecognizer past maxControlsPerParagraph -> tapping
    //     the 1,500th reference fails to call onTapLink('#fn-f1500');
    // (c) drop over-cap semantics suppression -> a standalone '[1500]' link
    //     semantics node appears.
    testWidgets(
      'caps footnote reference focus nodes at maxControlsPerParagraph while preserving tap activation past the cap',
      (WidgetTester tester) async {
        debugResetInlineControlFocusNodeCount();
        addTearDown(debugResetInlineControlFocusNodeCount);

        const int totalRefs = 2000;
        final List<MarkdownInlineNode> inlines = <MarkdownInlineNode>[];
        for (int i = 1; i <= totalRefs; i++) {
          if (i > 1) {
            inlines.add(const TextNode(' '));
          }
          inlines.add(FootnoteRefNode(label: 'f$i', index: i));
        }
        final MarkdownDocument doc = MarkdownDocument(
          source: '',
          blocks: <MarkdownBlockNode>[
            ParagraphNode(blockId: 'p0', children: inlines),
          ],
        );
        final List<String> tapped = <String>[];
        final ScrollController scrollController = ScrollController();
        addTearDown(scrollController.dispose);

        final SemanticsHandle semantics = tester.ensureSemantics();
        try {
          await tester.pumpWidget(
            MaterialApp(
              home: Scaffold(
                body: SingleChildScrollView(
                  controller: scrollController,
                  child: SizedBox(
                    width: 760.0,
                    child: MarkdownView.document(
                      document: doc,
                      scrollable: false,
                      selectable: false,
                      delegates: MarkdownBuilderDelegates(
                        onTapLink: (String dest, String? _) => tapped.add(dest),
                      ),
                    ),
                  ),
                ),
              ),
            ),
          );
          await tester.pump();
          expect(tester.takeException(), isNull);
          expect(debugInlineControlFocusNodeCount, maxControlsPerParagraph);

          expect(find.semantics.byLabel('Footnote 1'), findsOne);
          expect(find.semantics.byLabel('Footnote 1500'), findsNothing);
          expect(find.semantics.byLabel('[1500]'), findsNothing);

          final RenderParagraph rp = findParagraphContaining(tester, '[1500]');
          final String plain = rp.text.toPlainText(
            includeSemanticsLabels: false,
          );
          final int ref1500Start = plain.indexOf('[1500]');
          expect(ref1500Start, greaterThan(0));
          final ui.TextBox ref1500Box = rp
              .getBoxesForSelection(
                TextSelection(
                  baseOffset: ref1500Start,
                  extentOffset: ref1500Start + '[1500]'.length,
                ),
              )
              .first;
          scrollController.jumpTo(math.max(0.0, ref1500Box.top - 100.0));
          await tester.pump();

          await tester.tapAt(rp.localToGlobal(ref1500Box.toRect().center));
          await tester.pump();
          expect(tapped, const <String>['#fn-f1500']);
        } finally {
          semantics.dispose();
        }
      },
    );

    // Mutation: set suffix to '' in _buildFootnoteRefSpan -> 'fnref-1-2' is
    // unregistered and scrollToAnchor('fnref-1-2') returns false.
    testWidgets(
      'registers distinct fnref-1 and fnref-1-2 anchors for repeated footnote citations and scrolls to each',
      (WidgetTester tester) async {
        final StringBuffer sourceBuf = StringBuffer();
        for (int line = 1; line <= 55; line++) {
          final String body = switch (line) {
            1 => 'Line 1 first[^1]',
            45 => 'Line 45 second[^1]',
            _ => 'Line $line filler text',
          };
          sourceBuf.write(line < 55 ? '$body\\\n' : '$body\n\n[^1]: note\n');
        }

        final MarkdownController controller = MarkdownController();
        final ScrollController scrollController = ScrollController();
        addTearDown(() {
          controller.dispose();
          scrollController.dispose();
        });
        final GlobalKey viewportKey = GlobalKey();

        await tester.pumpWidget(
          MaterialApp(
            home: Scaffold(
              body: Align(
                alignment: Alignment.topLeft,
                child: SizedBox(
                  key: viewportKey,
                  width: 400.0,
                  height: 200.0,
                  child: MarkdownView(
                    sourceBuf.toString(),
                    key: UniqueKey(),
                    controller: controller,
                    scrollController: scrollController,
                    theme: ahemTheme(fontSize: 16.0, lineHeight: 1.25),
                    padding: const EdgeInsets.all(16.0),
                    selectable: false,
                  ),
                ),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();

        expect(
          debugControllerRegisteredAnchorKeys(controller),
          containsAll(const <String>['fnref-1', 'fnref-1-2']),
        );

        final Rect viewportRect = tester.getRect(find.byKey(viewportKey));
        final RenderParagraph rp = findParagraphContaining(
          tester,
          'Line 45 second[1]',
        );
        final String plain = rp.text.toPlainText(includeSemanticsLabels: false);
        final int firstRefStart = plain.indexOf('[1]');
        final int secondRefStart = plain.indexOf('[1]', firstRefStart + 3);
        expect(firstRefStart, greaterThan(0));
        expect(secondRefStart, greaterThan(firstRefStart));

        Rect refGlobalRect(int start) => rp
            .getBoxesForSelection(
              TextSelection(baseOffset: start, extentOffset: start + 3),
            )
            .first
            .toRect()
            .shift(rp.localToGlobal(Offset.zero));

        expect(scrollController.offset, 0.0);
        expect(
          refGlobalRect(secondRefStart).bottom,
          greaterThan(viewportRect.bottom),
        );

        final bool scrolledSecond = await _scrollToAnchorSettled(
          tester,
          controller,
          'fnref-1-2',
        );
        expect(scrolledSecond, isTrue);
        expect(scrollController.offset, greaterThan(300.0));
        final Rect secondAfter = refGlobalRect(secondRefStart);
        expect(secondAfter.top, greaterThanOrEqualTo(viewportRect.top - 1.0));
        expect(
          secondAfter.bottom,
          lessThanOrEqualTo(viewportRect.bottom + 1.0),
        );

        final bool scrolledFirst = await _scrollToAnchorSettled(
          tester,
          controller,
          'fnref-1',
        );
        expect(scrolledFirst, isTrue);
        expect(scrollController.offset, lessThan(20.0));
        final Rect firstAfter = refGlobalRect(firstRefStart);
        expect(firstAfter.top, greaterThanOrEqualTo(viewportRect.top - 1.0));
        expect(firstAfter.bottom, lessThanOrEqualTo(viewportRect.bottom + 1.0));
        expect(
          refGlobalRect(secondRefStart).top,
          greaterThan(viewportRect.bottom),
        );
      },
    );

    // Mutations:
    // (a) delete decoration: TextDecoration.none in _buildFootnoteRefSpan ->
    //     '[1]' inherits TextDecoration.underline from the enclosing link;
    // (b) delete recognizer: on the '[1]' TextSpan in _buildFootnoteRefSpan ->
    //     tapping '[1]' does not emit '#fn-1'.
    testWidgets(
      'keeps footnote reference non-underlined inside a link with three distinct link semantics nodes and independent taps',
      (WidgetTester tester) async {
        final List<String> tapped = <String>[];
        final SemanticsHandle semantics = tester.ensureSemantics();
        try {
          await tester.pumpWidget(
            MaterialApp(
              home: Scaffold(
                body: Align(
                  alignment: Alignment.topLeft,
                  child: Padding(
                    padding: const EdgeInsets.all(24.0),
                    child: SizedBox(
                      width: 480.0,
                      child: MarkdownView(
                        '[before [^1] after](https://example.org)\n\n[^1]: note\n',
                        key: UniqueKey(),
                        theme: ahemTheme(fontSize: 16.0, lineHeight: 1.25),
                        scrollable: false,
                        selectable: false,
                        delegates: MarkdownBuilderDelegates(
                          onTapLink: (String destination, String? _) {
                            tapped.add(destination);
                          },
                        ),
                      ),
                    ),
                  ),
                ),
              ),
            ),
          );
          await tester.pump();

          final RenderParagraph rp = findParagraphContaining(
            tester,
            'before [1] after',
          );
          TextSpan? beforeSpan;
          TextSpan? refSpan;
          TextSpan? afterSpan;
          TextStyle? beforeEffective;
          TextStyle? refEffective;
          TextStyle? afterEffective;
          void visitSpans(InlineSpan span, TextStyle inherited) {
            if (span is! TextSpan) {
              return;
            }
            final TextStyle effective = span.style == null
                ? inherited
                : inherited.merge(span.style);
            final String? text = span.text;
            if (text != null) {
              if (text.contains('before')) {
                beforeSpan = span;
                beforeEffective = effective;
              } else if (text == '[1]') {
                refSpan = span;
                refEffective = effective;
              } else if (text.contains('after')) {
                afterSpan = span;
                afterEffective = effective;
              }
            }
            final List<InlineSpan>? children = span.children;
            if (children != null) {
              for (final InlineSpan child in children) {
                visitSpans(child, effective);
              }
            }
          }

          visitSpans(rp.text, const TextStyle());
          expect(beforeSpan, isNotNull);
          expect(refSpan, isNotNull);
          expect(afterSpan, isNotNull);
          expect(beforeEffective?.decoration, TextDecoration.underline);
          expect(afterEffective?.decoration, TextDecoration.underline);
          expect(refSpan!.style?.decoration, TextDecoration.none);
          expect(refEffective?.decoration, TextDecoration.none);

          final SemanticsFinder beforeFinder = find.semantics.byLabel(
            RegExp('before'),
          );
          final SemanticsFinder refFinder = find.semantics.byLabel(
            'Footnote 1',
          );
          final SemanticsFinder afterFinder = find.semantics.byLabel(
            RegExp('after'),
          );
          expect(beforeFinder, findsOne);
          expect(refFinder, findsOne);
          expect(afterFinder, findsOne);

          final SemanticsNode beforeNode = beforeFinder.evaluate().single;
          final SemanticsNode refNode = refFinder.evaluate().single;
          final SemanticsNode afterNode = afterFinder.evaluate().single;
          expect(beforeNode, isSemantics(isLink: true, hasTapAction: true));
          expect(
            refNode,
            isSemantics(
              isLink: true,
              isButton: false,
              isFocusable: true,
              hasTapAction: true,
            ),
          );
          expect(afterNode, isSemantics(isLink: true, hasTapAction: true));
          expect(beforeNode.parent, same(refNode.parent));
          expect(afterNode.parent, same(refNode.parent));
          expect(<int>{beforeNode.id, refNode.id, afterNode.id}, hasLength(3));
          expect(beforeNode.rect.center.dx, lessThan(refNode.rect.center.dx));
          expect(refNode.rect.center.dx, lessThan(afterNode.rect.center.dx));

          final String plain = rp.text.toPlainText(
            includeSemanticsLabels: false,
          );
          final int beforeStart = plain.indexOf('before');
          final int refStart = plain.indexOf('[1]');
          final int afterStart = plain.indexOf('after');
          expect(beforeStart, greaterThanOrEqualTo(0));
          expect(refStart, greaterThan(beforeStart));
          expect(afterStart, greaterThan(refStart));

          Rect rangeGlobalRect(int start, int end) => rp
              .getBoxesForSelection(
                TextSelection(baseOffset: start, extentOffset: end),
              )
              .first
              .toRect()
              .shift(rp.localToGlobal(Offset.zero));

          await tester.tapAt(
            rangeGlobalRect(beforeStart, beforeStart + 'before'.length).center,
          );
          await tester.pump();
          await tester.tapAt(rangeGlobalRect(refStart, refStart + 3).center);
          await tester.pump();
          await tester.tapAt(
            rangeGlobalRect(afterStart, afterStart + 'after'.length).center,
          );
          await tester.pump();

          expect(tapped, const <String>[
            'https://example.org',
            '#fn-1',
            'https://example.org',
          ]);
        } finally {
          semantics.dispose();
        }
      },
    );
  });

  group('abbreviations in the paragraph text run', () {
    MarkdownThemeData ahemTheme() => const MarkdownThemeData.light().copyWith(
      fontFamily: 'Ahem',
      fontSize: 16.0,
      lineHeight: 1.25,
      foreground: const Color(0xFF000000),
      pageBackground: const Color(0xFFFFFFFF),
    );

    int countWidgetSpans(InlineSpan span) {
      if (span is WidgetSpan) {
        return 1;
      }
      int count = 0;
      if (span is TextSpan) {
        for (final InlineSpan child in span.children ?? const <InlineSpan>[]) {
          count += countWidgetSpans(child);
        }
      }
      return count;
    }

    Finder richTextHolding(String text) => find.byWidgetPredicate(
      (Widget w) =>
          w is RichText &&
          w.text.toPlainText(includeSemanticsLabels: false).contains(text),
    );

    RenderParagraph paragraphHolding(WidgetTester tester, String text) {
      final Finder finder = richTextHolding(text);
      expect(finder, findsWidgets, reason: 'Paragraph holding "$text"');
      return tester.renderObject<RenderParagraph>(finder.first);
    }

    String leafOf(RenderParagraph paragraph) =>
        paragraph.text.toPlainText(includeSemanticsLabels: false);

    // The union of the drawn (shifted) boxes of [needle]'s first occurrence,
    // in global coordinates.
    Rect globalRangeRect(RenderParagraph paragraph, String needle) {
      final int start = leafOf(paragraph).indexOf(needle);
      expect(start, greaterThanOrEqualTo(0), reason: needle);
      final List<ui.TextBox> boxes = paragraph.getBoxesForSelection(
        TextSelection(baseOffset: start, extentOffset: start + needle.length),
      );
      Rect union = boxes.first.toRect();
      for (final ui.TextBox box in boxes.skip(1)) {
        union = union.expandToInclude(box.toRect());
      }
      return union.shift(paragraph.localToGlobal(Offset.zero));
    }

    Future<void> pumpView(
      WidgetTester tester,
      String source, {
      MarkdownController? controller,
      MarkdownBuilderDelegates delegates = const MarkdownBuilderDelegates(),
      MarkdownOptions options = const MarkdownOptions(),
    }) async {
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: Align(
              alignment: Alignment.topLeft,
              child: Padding(
                padding: const EdgeInsets.all(24.0),
                child: SizedBox(
                  width: 480.0,
                  child: MarkdownView(
                    source,
                    key: UniqueKey(),
                    options: options,
                    theme: ahemTheme(),
                    controller: controller,
                    delegates: delegates,
                    scrollable: false,
                  ),
                ),
              ),
            ),
          ),
        ),
      );
      await tester.pump();
    }

    MouseCursor activeMouseCursor() =>
        RendererBinding.instance.mouseTracker.debugDeviceActiveCursor(1)!;

    // Mutation that fails this test: build the default abbreviation as a
    // WidgetSpan, or keep a child accumulator for its children.
    testWidgets(
      'draws a titled abbreviation as dotted-underlined text in the paragraph run with no placeholder and no Tooltip',
      (WidgetTester tester) async {
        const String source =
            'Use <abbr title="HyperText"> A </abbr> and AST.\n\n'
            '*[AST]: Abstract Syntax Tree\n';
        await pumpView(tester, source);

        final MarkdownDocument doc = const MarkdownEngine().parse(source);
        final String rendered = doc.renderedTextOf(doc.blocks.first).text;
        expect(rendered, 'Use A and AST.');

        final RenderParagraph paragraph = paragraphHolding(tester, 'Use');
        final String leaf = leafOf(paragraph);
        expect(countWidgetSpans(paragraph.text), 0);
        expect(leaf, isNot(contains('\uFFFC')));
        expect(leaf, rendered);
        expect(find.byType(Tooltip), findsNothing);

        // Abbreviations route the paragraph to the rich path, as controls
        // need span hit testing.
        expect(
          find.ancestor(
            of: richTextHolding('Use'),
            matching: find.byType(MarkdownRichText),
          ),
          findsOneWidget,
        );
        expect(markdownTextLayoutOf(paragraph), isNotNull);

        final InlineControlScope scope = tester.widget<InlineControlScope>(
          find.ancestor(
            of: richTextHolding('Use'),
            matching: find.byType(InlineControlScope),
          ),
        );
        final List<(String?, String)> abbreviations = <(String?, String)>[
          for (final InlineRunControl control in scope.tables.controls)
            if (control.kind == InlineControlKind.abbr)
              (control.tooltip, leaf.substring(control.start, control.end)),
        ];
        expect(abbreviations, <(String?, String)>[
          ('HyperText', 'A '),
          ('Abstract Syntax Tree', 'AST'),
        ]);

        TextStyle? styleOf(String text) {
          TextStyle? found;
          void visit(InlineSpan span, TextStyle inherited) {
            if (span is! TextSpan || found != null) {
              return;
            }
            final TextStyle effective = inherited.merge(span.style);
            if (span.text == text) {
              found = effective;
              return;
            }
            for (final InlineSpan child
                in span.children ?? const <InlineSpan>[]) {
              visit(child, effective);
            }
          }

          visit(paragraph.text, const TextStyle());
          return found;
        }

        for (final String text in <String>['A ', 'AST']) {
          final TextStyle? style = styleOf(text);
          expect(style, isNotNull, reason: text);
          expect(style!.decoration, TextDecoration.underline, reason: text);
          expect(style.decorationStyle, TextDecorationStyle.dotted);
          expect(style.decorationColor, ahemTheme().muted);
        }
        expect(styleOf('Use ')?.decoration, isNot(TextDecoration.underline));
      },
    );

    // Mutations that fail this test: show the tooltip from the span's
    // onEnter (the nested and find cases miss it); map the hover without
    // unshifting the raised run (the superscript case misses it); drop the
    // tooltip from the semantics assembly; give the abbreviation a click
    // cursor; class the abbreviation atomic in core when a builder is set.
    testWidgets(
      'shows the title under the hovered or long-pressed range, including nested, find-split and raised text, and keeps abbrBuilder an atomic placeholder',
      (WidgetTester tester) async {
        final SemanticsHandle semantics = tester.ensureSemantics();
        final TestGesture mouse = await tester.createGesture(
          kind: PointerDeviceKind.mouse,
        );
        await mouse.addPointer(location: Offset.zero);
        addTearDown(mouse.removePointer);

        Future<void> expectHoverTooltip({
          required String source,
          required String needle,
          required String title,
          MarkdownController? controller,
          Offset Function(RenderParagraph paragraph, Rect range)? hoverPoint,
        }) async {
          await pumpView(tester, source, controller: controller);
          if (controller != null) {
            final List<MarkdownTextMatch> matches = controller.find(needle);
            expect(matches, hasLength(1), reason: source);
            controller.setHighlights(matches);
            await tester.pump();
            final RenderParagraph highlighted = paragraphHolding(
              tester,
              needle,
            );
            expect(
              (highlighted as MarkdownTextLeaf).hasHighlight,
              isTrue,
              reason: 'highlight installed',
            );
          }
          final RenderParagraph paragraph = paragraphHolding(tester, needle);
          final Rect range = globalRangeRect(paragraph, needle);
          final Offset point = hoverPoint == null
              ? range.center
              : hoverPoint(paragraph, range);

          await mouse.moveTo(point);
          await tester.pump();
          final Finder tip = find.text(title);
          expect(tip, findsOneWidget, reason: source);
          final Rect tipRect = tester.getRect(tip);
          expect(
            tipRect.top,
            greaterThanOrEqualTo(range.bottom),
            reason: source,
          );
          expect(tipRect.left, lessThan(range.right + 1.0), reason: source);
          expect(tipRect.right, greaterThan(range.left - 1.0), reason: source);
          expect(activeMouseCursor(), SystemMouseCursors.text, reason: source);

          final SemanticsNode node = find.semantics
              .byLabel(needle)
              .evaluate()
              .single;
          expect(node.getSemanticsData().tooltip, title, reason: source);

          // Blank space to the right of the line, inside the paragraph box.
          final Rect paragraphRect =
              paragraph.localToGlobal(Offset.zero) & paragraph.size;
          await mouse.moveTo(
            Offset(paragraphRect.right - 2.0, range.center.dy),
          );
          await tester.pump();
          expect(find.text(title), findsNothing, reason: source);

          await mouse.moveTo(point);
          await tester.pump();
          expect(find.text(title), findsOneWidget, reason: source);

          // Leaving the paragraph hides the tooltip.
          await mouse.moveTo(const Offset(2.0, 590.0));
          await tester.pump();
          expect(find.text(title), findsNothing, reason: source);

          // A long press shows it on touch, and the next pointer down
          // dismisses it.
          await tester.longPressAt(point);
          await tester.pump();
          expect(find.text(title), findsOneWidget, reason: source);
          await tester.tapAt(const Offset(2.0, 590.0));
          await tester.pump();
          expect(find.text(title), findsNothing, reason: source);
        }

        await expectHoverTooltip(
          source: 'Plain <abbr title="Plain title">HTML</abbr> end',
          needle: 'HTML',
          title: 'Plain title',
        );
        await expectHoverTooltip(
          source: 'Nested <abbr title="Nested title"><em>HTML</em></abbr> end',
          needle: 'HTML',
          title: 'Nested title',
        );
        final MarkdownController controller = MarkdownController();
        addTearDown(controller.dispose);
        await expectHoverTooltip(
          source: 'Found <abbr title="Found title">HTML</abbr> end',
          needle: 'HTML',
          title: 'Found title',
          controller: controller,
        );
        await expectHoverTooltip(
          source: 'H<sup><abbr title="Raised title">x</abbr></sup> end',
          needle: 'x',
          title: 'Raised title',
          hoverPoint: (RenderParagraph paragraph, Rect range) {
            // A point on the raised glyph that the unshifted glyph does not
            // cover, so only a hover mapped through the shift reaches it.
            final int start = leafOf(paragraph).indexOf('x');
            final Rect unshifted = markdownTextLayoutOf(paragraph)!
                .boxesForRange(start, start + 1)
                .single
                .toRect()
                .shift(paragraph.localToGlobal(Offset.zero));
            expect(range.top, lessThan(unshifted.top - 2.0));
            final Offset point = Offset(range.center.dx, range.top + 1.0);
            expect(unshifted.contains(point), isFalse);
            expect(
              (paragraph.localToGlobal(Offset.zero) & paragraph.size).contains(
                point,
              ),
              isTrue,
            );
            return point;
          },
        );

        // With abbrBuilder the consumer's widget is one atomic placeholder;
        // core still classes the abbreviation in the run.
        const AbbrInlineNode coreAbbr = AbbrInlineNode(
          title: 't',
          children: <MarkdownInlineNode>[TextNode('HTML')],
        );
        expect(
          lineBreakingOf(classify(coreAbbr), coreAbbr),
          InlineLineBreaking.inRun,
        );
        const String builderSource = 'a <abbr title="t"> H </abbr> b';
        await pumpView(
          tester,
          builderSource,
          delegates: MarkdownBuilderDelegates(
            abbrBuilder:
                (BuildContext context, AbbrInlineNode node, Widget child) =>
                    DecoratedBox(
                      key: const ValueKey<String>('abbr-builder'),
                      decoration: BoxDecoration(
                        border: Border.all(color: const Color(0xFF000000)),
                      ),
                      child: child,
                    ),
          ),
        );
        final MarkdownDocument builderDoc = const MarkdownEngine().parse(
          builderSource,
        );
        final String builderRendered = builderDoc
            .renderedTextOf(builderDoc.blocks.single)
            .text;
        expect(builderRendered, 'a H b');
        final RenderParagraph outer = paragraphHolding(tester, 'a ');
        expect(countWidgetSpans(outer.text), 1);
        final String outerLeaf = leafOf(outer);
        expect('\uFFFC'.allMatches(outerLeaf), hasLength(1));
        expect(
          find.byKey(const ValueKey<String>('abbr-builder')),
          findsOneWidget,
        );
        final String inner = leafOf(
          tester.renderObject<RenderParagraph>(
            find
                .descendant(
                  of: find.byKey(const ValueKey<String>('abbr-builder')),
                  matching: find.byWidgetPredicate((Widget w) => w is RichText),
                )
                .first,
          ),
        );
        expect(outerLeaf.replaceFirst('\uFFFC', inner), builderRendered);
        final SemanticsNode builderNode = find.semantics
            .byLabel(RegExp(r'^\s*H\s*$'))
            .evaluate()
            .single;
        expect(builderNode.getSemanticsData().tooltip, 't');
        semantics.dispose();
      },
    );

    // Mutation that fails this test: drop the scroll listener the tooltip
    // adds while it shows.
    List<SemanticsNode> pieceNodesOf(RenderParagraph paragraph) {
      final List<SemanticsNode> pieces = <SemanticsNode>[];
      paragraph.debugSemantics!.visitChildren((SemanticsNode node) {
        pieces.add(node);
        return true;
      });
      return pieces;
    }

    // Mutations that fail this test: copy every string attribute onto the
    // label it joins (the copy counts rise); make every node anew on each
    // assembly (the ids change).
    testWidgets(
      'reuses each string attribute whose range its label keeps, and each node when the paragraph reassembles',
      (WidgetTester tester) async {
        debugResetInlineSemanticsAttributeCopyCount();
        await pumpView(
          tester,
          'Use <abbr title="HyperText">AST</abbr> and more.',
        );
        final RenderParagraph single = paragraphHolding(tester, 'Use');
        final List<SemanticsNode> singlePieces = pieceNodesOf(single);
        expect(
          <String>[
            for (final SemanticsNode node in singlePieces)
              node.getSemanticsData().label,
          ],
          <String>['Use ', 'AST', ' and more.'],
        );
        for (final SemanticsNode node in singlePieces) {
          expect(
            node.getSemanticsData().attributedLabel.attributes,
            isNotEmpty,
            reason: node.getSemanticsData().label,
          );
        }
        expect(debugInlineSemanticsAttributeCopyCount, 0);

        final List<int> ids = <int>[
          for (final SemanticsNode node in singlePieces) node.id,
        ];
        single.markNeedsSemanticsUpdate();
        await tester.pump();
        expect(<int>[
          for (final SemanticsNode node in pieceNodesOf(single)) node.id,
        ], ids);
        expect(debugInlineSemanticsAttributeCopyCount, 0);

        // A label joining three spans moves the second and third span's
        // attribute along it.
        debugResetInlineSemanticsAttributeCopyCount();
        await pumpView(
          tester,
          'Use **bold** text <abbr title="HyperText">AST</abbr>.',
        );
        final SemanticsData joined = pieceNodesOf(
          paragraphHolding(tester, 'Use'),
        ).first.getSemanticsData();
        expect(joined.label, 'Use bold text ');
        expect(
          <TextRange>[
            for (final StringAttribute attribute
                in joined.attributedLabel.attributes)
              attribute.range,
          ],
          const <TextRange>[
            TextRange(start: 0, end: 4),
            TextRange(start: 4, end: 8),
            TextRange(start: 8, end: 14),
          ],
        );
        expect(debugInlineSemanticsAttributeCopyCount, 2);
      },
    );

    // Mutation that fails this test: leave the hidden flag of a node the
    // clip hides unset.
    testWidgets(
      'hides the node of a piece its scroll view clips and keeps a piece in view shown',
      (WidgetTester tester) async {
        await tester.pumpWidget(
          MaterialApp(
            home: Scaffold(
              body: Align(
                alignment: Alignment.topLeft,
                child: SizedBox(
                  width: 480.0,
                  height: 30.0,
                  child: SingleChildScrollView(
                    child: MarkdownView(
                      '${'word ' * 30}<abbr title="HyperText">AST</abbr>',
                      theme: ahemTheme(),
                      scrollable: false,
                    ),
                  ),
                ),
              ),
            ),
          ),
        );
        await tester.pump();

        final List<SemanticsNode> pieces = pieceNodesOf(
          paragraphHolding(tester, 'word'),
        );
        expect(pieces, hasLength(2));
        expect(pieces.first.getSemanticsData().label, startsWith('word '));
        expect(
          pieces.first.getSemanticsData().flagsCollection.isHidden,
          isFalse,
        );
        expect(pieces.last.getSemanticsData().label, 'AST');
        expect(pieces.last.getSemanticsData().flagsCollection.isHidden, isTrue);
      },
    );

    testWidgets('hides an abbreviation title when its paragraph scrolls', (
      WidgetTester tester,
    ) async {
      final ScrollController scroll = ScrollController();
      addTearDown(scroll.dispose);
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: SingleChildScrollView(
              controller: scroll,
              child: Column(
                children: <Widget>[
                  MarkdownView(
                    'Plain <abbr title="Scrolled title">HTML</abbr> end',
                    theme: ahemTheme(),
                    scrollable: false,
                  ),
                  const SizedBox(height: 2000.0),
                ],
              ),
            ),
          ),
        ),
      );
      await tester.pump();

      final Rect range = globalRangeRect(
        paragraphHolding(tester, 'HTML'),
        'HTML',
      );
      await tester.longPressAt(range.center);
      await tester.pump();
      expect(find.text('Scrolled title'), findsOneWidget);

      scroll.jumpTo(40.0);
      await tester.pump();
      expect(find.text('Scrolled title'), findsNothing);
    });

    // Mutation that fails this test: keep the first of two abbreviations
    // over the same range (pick the innermost by a strict size comparison).
    testWidgets(
      'shows the innermost title when two abbreviations cover the same range',
      (WidgetTester tester) async {
        final TestGesture mouse = await tester.createGesture(
          kind: PointerDeviceKind.mouse,
        );
        await mouse.addPointer(location: Offset.zero);
        addTearDown(mouse.removePointer);
        await pumpView(
          tester,
          'a <abbr title="Outer"><abbr title="Inner">HTML</abbr></abbr> b',
        );
        final Rect range = globalRangeRect(
          paragraphHolding(tester, 'HTML'),
          'HTML',
        );

        await mouse.moveTo(range.center);
        await tester.pump();
        expect(find.text('Inner'), findsOneWidget);
        expect(find.text('Outer'), findsNothing);

        await mouse.moveTo(const Offset(2.0, 590.0));
        await tester.pump();
        await tester.longPressAt(range.center);
        await tester.pump();
        expect(find.text('Inner'), findsOneWidget);
        expect(find.text('Outer'), findsNothing);
      },
    );

    // Mutations that fail this test: keep the shown control when the
    // paragraph's tables change (the moved range keeps its old place, and an
    // edited title or a removed abbreviation stays on screen); place the
    // tooltip from the paragraph's geometry while it builds rather than
    // after it lays out.
    testWidgets(
      'an edit to the document while a title shows moves, hides or keeps the title with its abbreviation',
      (WidgetTester tester) async {
        final GlobalKey viewKey = GlobalKey();
        Future<void> pumpSource(String source) async {
          await tester.pumpWidget(
            MaterialApp(
              home: Scaffold(
                body: Align(
                  alignment: Alignment.topLeft,
                  child: SizedBox(
                    width: 480.0,
                    child: MarkdownView(
                      source,
                      key: viewKey,
                      theme: ahemTheme(),
                      scrollable: false,
                    ),
                  ),
                ),
              ),
            ),
          );
          await tester.pump();
        }

        Future<void> longPressText(String needle) async {
          final Rect range = globalRangeRect(
            paragraphHolding(tester, needle),
            needle,
          );
          await tester.longPressAt(range.center);
          await tester.pump();
        }

        final Finder layer = find.byWidgetPredicate(
          (Widget w) => w.runtimeType.toString() == '_TitleTooltipLayer',
        );

        // The abbreviation keeps its title and moves along the line: the
        // title stays and follows the range.
        await pumpSource('Plain <abbr title="Moved title">HTML</abbr> end');
        await longPressText('HTML');
        expect(find.text('Moved title'), findsOneWidget);
        final Element movedLayer = tester.element(layer);
        await pumpSource(
          'A much longer prefix <abbr title="Moved title">HTML</abbr> end',
        );
        expect(tester.element(layer), same(movedLayer));
        final Rect moved = globalRangeRect(
          paragraphHolding(tester, 'HTML'),
          'HTML',
        );
        final Rect movedTip = tester.getRect(find.text('Moved title'));
        expect(
          movedTip.center.dx,
          moreOrLessEquals(moved.center.dx, epsilon: 1.0),
        );
        expect(movedTip.top, greaterThanOrEqualTo(moved.bottom));
        await tester.tapAt(const Offset(2.0, 590.0));
        await tester.pump();
        expect(find.text('Moved title'), findsNothing);

        // The abbreviation takes a new title: the old one hides and the new
        // one shows on the next long press.
        await pumpSource('Plain <abbr title="Old title">HTML</abbr> end');
        await longPressText('HTML');
        expect(find.text('Old title'), findsOneWidget);
        await pumpSource('Plain <abbr title="New title">HTML</abbr> end');
        expect(find.text('Old title'), findsNothing);
        expect(find.text('New title'), findsNothing);
        await longPressText('HTML');
        expect(find.text('New title'), findsOneWidget);
        await tester.tapAt(const Offset(2.0, 590.0));
        await tester.pump();
        expect(find.text('New title'), findsNothing);

        // The shown abbreviation leaves the paragraph while another stays,
        // so the tooltip layer stays mounted with new tables.
        await pumpSource(
          'A <abbr title="First title">X</abbr> and '
          '<abbr title="Second title">YY</abbr> end',
        );
        await longPressText('YY');
        expect(find.text('Second title'), findsOneWidget);
        final Element layerBefore = tester.element(layer);
        await pumpSource('A <abbr title="First title">X</abbr> and YY end');
        expect(tester.element(layer), same(layerBefore));
        expect(find.text('Second title'), findsNothing);
        expect(find.text('First title'), findsNothing);
      },
    );

    // Mutations that fail this test: give the abbreviation's span a tap
    // recognizer of its own (the link tap is swallowed); offer the long
    // press to mouse pointers (a slow click loses the link tap).
    testWidgets(
      'an abbreviation inside a live link follows the link on a tap or a slow mouse click and shows its title on a touch long press',
      (WidgetTester tester) async {
        final SemanticsHandle semantics = tester.ensureSemantics();
        final List<(String, String?)> taps = <(String, String?)>[];
        await pumpView(
          tester,
          '[See <abbr title="HyperText">HTML</abbr>](https://example.com)',
          delegates: MarkdownBuilderDelegates(
            onTapLink: (String destination, String? title) {
              taps.add((destination, title));
            },
          ),
        );
        final RenderParagraph paragraph = paragraphHolding(tester, 'See');
        expect(countWidgetSpans(paragraph.text), 0);
        final Rect range = globalRangeRect(paragraph, 'HTML');

        await tester.tapAt(range.center);
        await tester.pump(const Duration(milliseconds: 500));
        expect(taps, <(String, String?)>[('https://example.com', null)]);

        final TestGesture mouse = await tester.createGesture(
          kind: PointerDeviceKind.mouse,
        );
        await mouse.addPointer(location: range.center);
        addTearDown(mouse.removePointer);
        await tester.pump();
        expect(activeMouseCursor(), SystemMouseCursors.click);
        expect(find.text('HyperText'), findsOneWidget);
        await mouse.moveTo(const Offset(2.0, 590.0));
        await tester.pump();
        expect(find.text('HyperText'), findsNothing);

        await tester.longPressAt(range.center);
        await tester.pump();
        expect(find.text('HyperText'), findsOneWidget);
        expect(taps, hasLength(1));
        await tester.tapAt(const Offset(2.0, 590.0));
        await tester.pump();
        expect(find.text('HyperText'), findsNothing);

        // A mouse press held past the long-press delay is still a click on
        // the link: the long press is offered only to pointers that cannot
        // hover.
        final TestGesture slowClick = await tester.startGesture(
          range.center,
          kind: PointerDeviceKind.mouse,
        );
        await tester.pump(const Duration(milliseconds: 700));
        await slowClick.up();
        await tester.pump(const Duration(milliseconds: 500));
        expect(taps, <(String, String?)>[
          ('https://example.com', null),
          ('https://example.com', null),
        ]);
        await slowClick.removePointer();
        await tester.pump();

        // The link is one node holding its words; the abbreviation is a node
        // inside it carrying the title, and the link's node alone carries
        // the tap.
        final SemanticsNode link = find.semantics
            .byLabel('See HTML')
            .evaluate()
            .single;
        final SemanticsNode html = find.semantics
            .byLabel('HTML')
            .evaluate()
            .single;
        expect(
          link,
          isSemantics(isLink: true, hasTapAction: true, isFocusable: true),
        );
        expect(html, isSemantics(isLink: false, hasTapAction: false));
        expect(html.getSemanticsData().tooltip, 'HyperText');
        expect(html.parent, same(link));
        semantics.dispose();
      },
    );

    // Mutation that fails this test: mount the tooltip MouseRegion and long
    // press recognizer for every paragraph with controls.
    testWidgets(
      'mounts tooltip gestures only on paragraphs with an abbreviation',
      (WidgetTester tester) async {
        debugResetInlineTooltipCounts();
        addTearDown(debugResetInlineTooltipCounts);
        final MarkdownBuilderDelegates delegates = MarkdownBuilderDelegates(
          onTapLink: (String destination, String? title) {},
        );

        await pumpView(
          tester,
          'Click [here](https://example.com) and note[^1].\n\n[^1]: Back.\n',
          delegates: delegates,
        );
        expect(find.byType(InlineControlScope), findsNWidgets(2));
        expect(debugInlineTooltipRegionCount, 0);
        expect(debugInlineTooltipLongPressCount, 0);

        await pumpView(
          tester,
          'Click [here](https://example.com), note[^1], and '
          '<abbr title="t">HTML</abbr>.\n\n[^1]: Back.\n',
          delegates: delegates,
        );
        expect(find.byType(InlineControlScope), findsNWidgets(2));
        expect(debugInlineTooltipRegionCount, 1);
        expect(debugInlineTooltipLongPressCount, 1);
      },
    );
  });
}
