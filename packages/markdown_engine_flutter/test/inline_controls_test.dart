import 'dart:math' as math;
import 'dart:ui' as ui show TextBox;

import 'package:flutter/foundation.dart'
    show ValueListenable, debugDefaultTargetPlatformOverride;
import 'package:flutter/gestures.dart' show TapGestureRecognizer;
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:markdown_engine/markdown_engine.dart';
import 'package:markdown_engine_flutter/markdown_engine_flutter.dart';
import 'package:markdown_engine_flutter/src/block_renderer.dart'
    show MarkdownBlockRenderContext;
import 'package:markdown_engine_flutter/src/controller.dart'
    show debugControllerRegisteredAnchorKeys;
import 'package:markdown_engine_flutter/src/fast_text.dart'
    show createMarkdownRichText;
import 'package:markdown_engine_flutter/src/inline_controls.dart'
    show
        InlineControlFocusState,
        InlineControlKind,
        InlineControlScope,
        InlineRunControl,
        InlineRunTables,
        debugForceAssembleInlineSemantics,
        debugInlineControlFocusNodeCount,
        debugResetInlineControlFocusNodeCount,
        maxControlsPerParagraph;
import 'package:markdown_engine_flutter/src/inline_renderer.dart'
    show MarkdownAnchorTarget;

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
}
