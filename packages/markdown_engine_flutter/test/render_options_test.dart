import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:markdown_engine_flutter/markdown_engine_flutter.dart';
import 'package:markdown_engine_flutter/src/streaming_canvas.dart'
    show MarkdownStreamingCanvasLeaf;

String _readGithubFixture(String fileName) {
  return File('../../corpus/github/inputs/$fileName').readAsStringSync();
}

List<({String label, int headingLevel})> _collectHeaderSemantics(
  WidgetTester tester,
) {
  final SemanticsNode? root = tester
      .renderObject(find.byType(MaterialApp))
      .owner
      ?.semanticsOwner
      ?.rootSemanticsNode;
  final List<({String label, int headingLevel})> headers =
      <({String label, int headingLevel})>[];
  if (root == null) {
    return headers;
  }

  void walk(SemanticsNode node) {
    final SemanticsData data = node.getSemanticsData();
    if (data.flagsCollection.isHeader) {
      headers.add((label: data.label, headingLevel: data.headingLevel));
    }
    node.visitChildren((SemanticsNode child) {
      walk(child);
      return true;
    });
  }

  walk(root);
  return headers;
}

void main() {
  group('MarkdownRenderOptions & MarkdownHeadingSemantics', () {
    test('value semantics, defaults, copyWith, equality, and re-exports', () {
      // Mutation that must fail this test: omitting any field from
      // MarkdownRenderOptions.copyWith / == / hashCode or omitting the
      // MarkdownTextStyle / MarkdownHeadingSemantics re-exports.
      const MarkdownRenderOptions defaults = MarkdownRenderOptions();
      expect(defaults.headingSemantics, MarkdownHeadingSemantics.all);
      expect(defaults.copyTextStyle, MarkdownTextStyle.source);
      expect(defaults.virtualizeContainerItems, isTrue);
      expect(defaults.followStreamEnd, isFalse);
      expect(defaults.diagramViewer, isTrue);
      expect(defaults, equals(const MarkdownRenderOptions()));
      expect(defaults.hashCode, const MarkdownRenderOptions().hashCode);
      expect(defaults.toString(), isNot(contains('diagramViewer: false')));

      final MarkdownRenderOptions topLevel = defaults.copyWith(
        headingSemantics: MarkdownHeadingSemantics.topLevel,
      );
      expect(topLevel.headingSemantics, MarkdownHeadingSemantics.topLevel);
      expect(topLevel, isNot(defaults));
      expect(topLevel.hashCode, isNot(defaults.hashCode));

      final MarkdownRenderOptions renderedCopy = defaults.copyWith(
        copyTextStyle: MarkdownTextStyle.rendered,
      );
      expect(renderedCopy.copyTextStyle, MarkdownTextStyle.rendered);
      expect(renderedCopy, isNot(defaults));
      expect(renderedCopy.hashCode, isNot(defaults.hashCode));

      final MarkdownRenderOptions whole = defaults.copyWith(
        virtualizeContainerItems: false,
      );
      expect(whole.virtualizeContainerItems, isFalse);
      expect(whole, isNot(defaults));
      expect(whole.hashCode, isNot(defaults.hashCode));

      final MarkdownRenderOptions following = defaults.copyWith(
        followStreamEnd: true,
      );
      expect(following.followStreamEnd, isTrue);
      expect(following, isNot(defaults));
      expect(following.hashCode, isNot(defaults.hashCode));

      final MarkdownRenderOptions staticDiagrams = defaults.copyWith(
        diagramViewer: false,
      );
      expect(staticDiagrams.diagramViewer, isFalse);
      expect(staticDiagrams, isNot(defaults));
      expect(staticDiagrams.hashCode, isNot(defaults.hashCode));
      expect(staticDiagrams.toString(), contains('diagramViewer: false'));

      final MarkdownRenderOptions allChanged = defaults.copyWith(
        headingSemantics: MarkdownHeadingSemantics.none,
        copyTextStyle: MarkdownTextStyle.rendered,
        virtualizeContainerItems: false,
        followStreamEnd: true,
        diagramViewer: false,
      );
      expect(
        allChanged,
        equals(
          const MarkdownRenderOptions(
            headingSemantics: MarkdownHeadingSemantics.none,
            copyTextStyle: MarkdownTextStyle.rendered,
            virtualizeContainerItems: false,
            followStreamEnd: true,
            diagramViewer: false,
          ),
        ),
      );
      expect(allChanged.toString(), contains('headingSemantics'));
      expect(allChanged.toString(), contains('copyTextStyle'));
      expect(allChanged.toString(), contains('virtualizeContainerItems'));
      expect(allChanged.toString(), contains('followStreamEnd'));
      expect(allChanged.toString(), contains('diagramViewer: false'));
    });

    testWidgets(
      'perf-heading-semantics-platform across scrollable, non-scrolling, sliver, and streaming canvas views',
      (WidgetTester tester) async {
        // Mutation that must fail this test: hardcoding header: true in
        // _buildHeading, emitting explicit child SemanticsNodes or duplicating
        // text labels on RenderMarkdownStreamingCanvas, or calling
        // markNeedsSemanticsUpdate inside _ensureLayoutSynced during
        // computeMinIntrinsicHeight.
        final String fixture = _readGithubFixture(
          'perf-heading-semantics-platform.md',
        );
        final String streamingFixture = '$fixture\n\nBody paragraph.\n';
        final SemanticsHandle semanticsHandle = tester.ensureSemantics();
        try {
          int countOccurrences(List<String> labels, String needle) {
            int total = 0;
            for (final String label in labels) {
              int start = 0;
              while (true) {
                final int idx = label.indexOf(needle, start);
                if (idx < 0) {
                  break;
                }
                total++;
                start = idx + needle.length;
              }
            }
            return total;
          }

          Future<void> verifySingleLabelCanvas(
            Widget Function(MarkdownRenderOptions opts) buildView,
          ) async {
            for (final MarkdownHeadingSemantics mode
                in const <MarkdownHeadingSemantics>[
                  MarkdownHeadingSemantics.all,
                  MarkdownHeadingSemantics.topLevel,
                  MarkdownHeadingSemantics.none,
                  MarkdownHeadingSemantics.all,
                ]) {
              await tester.pumpWidget(
                MaterialApp(
                  home: Scaffold(
                    body: buildView(
                      MarkdownRenderOptions(headingSemantics: mode),
                    ),
                  ),
                ),
              );
              await tester.pump();
              expect(tester.takeException(), isNull);
              expect(find.byType(MarkdownStreamingCanvasLeaf), findsOneWidget);
              expect(find.byType(SliverMarkdownDocument), findsNothing);
              expect(
                find.bySemanticsLabel(RegExp('Heading Inside List Item')),
                findsOneWidget,
              );

              final SemanticsNode canvasNode = tester.getSemantics(
                find.byType(MarkdownStreamingCanvasLeaf),
              );
              int childNodeCount = 0;
              final List<String> labels = <String>[];
              void walkCanvas(SemanticsNode node, {required bool isRoot}) {
                if (!isRoot) {
                  childNodeCount++;
                }
                final String label = node.getSemanticsData().label;
                if (label.isNotEmpty) {
                  labels.add(label);
                }
                node.visitChildren((SemanticsNode child) {
                  walkCanvas(child, isRoot: false);
                  return true;
                });
              }

              walkCanvas(canvasNode, isRoot: true);
              expect(childNodeCount, 0);
              expect(
                canvasNode.getSemanticsData().flagsCollection.isHeader,
                isFalse,
              );
              expect(_collectHeaderSemantics(tester), isEmpty);
              expect(countOccurrences(labels, 'Top-Level Heading'), 1);
              expect(countOccurrences(labels, 'Heading Inside List Item'), 1);
              expect(countOccurrences(labels, 'Body paragraph.'), 1);
            }
          }

          Future<void> verifyHeadersForModes(
            Widget Function(MarkdownRenderOptions opts) buildView,
          ) async {
            for (final MarkdownHeadingSemantics mode
                in const <MarkdownHeadingSemantics>[
                  MarkdownHeadingSemantics.all,
                  MarkdownHeadingSemantics.topLevel,
                  MarkdownHeadingSemantics.none,
                  MarkdownHeadingSemantics.all,
                ]) {
              await tester.pumpWidget(
                MaterialApp(
                  home: Scaffold(
                    body: buildView(
                      MarkdownRenderOptions(headingSemantics: mode),
                    ),
                  ),
                ),
              );
              await tester.pump();
              expect(tester.takeException(), isNull);
              final List<({String label, int headingLevel})> headers =
                  _collectHeaderSemantics(tester);
              switch (mode) {
                case MarkdownHeadingSemantics.all:
                  expect(headers, hasLength(2));
                  expect(headers[0].label, contains('Top-Level Heading'));
                  expect(headers[0].headingLevel, 1);
                  expect(
                    headers[1].label,
                    contains('Heading Inside List Item'),
                  );
                  expect(headers[1].headingLevel, 2);
                case MarkdownHeadingSemantics.topLevel:
                  expect(headers, hasLength(1));
                  expect(headers.single.label, contains('Top-Level Heading'));
                  expect(headers.single.headingLevel, 1);
                case MarkdownHeadingSemantics.none:
                  expect(headers, isEmpty);
              }
            }
          }

          // 1. MarkdownView (scrollable: true)
          await verifyHeadersForModes(
            (MarkdownRenderOptions opts) =>
                MarkdownView(fixture, selectable: false, renderOptions: opts),
          );

          // 2. MarkdownView (scrollable: false)
          await verifyHeadersForModes(
            (MarkdownRenderOptions opts) => SingleChildScrollView(
              child: MarkdownView(
                fixture,
                scrollable: false,
                selectable: false,
                renderOptions: opts,
              ),
            ),
          );

          // 3. Standalone SliverMarkdownDocument
          final MarkdownDocument doc = const MarkdownEngine().parse(fixture);
          await verifyHeadersForModes(
            (MarkdownRenderOptions opts) => CustomScrollView(
              slivers: <Widget>[
                SliverMarkdownDocument(document: doc, renderOptions: opts),
              ],
            ),
          );

          // 4. Pure-canvas MarkdownView.streaming (canvasFull exposes one
          // semantics label with zero child SemanticsNodes both while
          // streaming and after finish()).
          final StreamingMarkdownController stream =
              StreamingMarkdownController();
          addTearDown(stream.dispose);
          stream.append(streamingFixture);
          await verifySingleLabelCanvas(
            (MarkdownRenderOptions opts) => MarkdownView.streaming(
              controller: stream,
              selectable: false,
              renderOptions: opts,
            ),
          );

          stream.finish();
          await tester.pump();
          await verifySingleLabelCanvas(
            (MarkdownRenderOptions opts) => MarkdownView.streaming(
              controller: stream,
              selectable: false,
              renderOptions: opts,
            ),
          );

          // 5. Hybrid MarkdownView.streaming (settled prefix renders as
          // SliverMarkdownDocument widgets honoring headingSemantics while the
          // unsettled tail stays on MarkdownStreamingCanvasLeaf with one label
          // and zero child SemanticsNodes; finish() transitions the whole
          // document to widget headers).
          final StreamingMarkdownController hybridStream =
              StreamingMarkdownController();
          addTearDown(hybridStream.dispose);
          hybridStream.append('> [!NOTE]\n> Alert\n\n$fixture');
          for (final MarkdownHeadingSemantics mode
              in const <MarkdownHeadingSemantics>[
                MarkdownHeadingSemantics.all,
                MarkdownHeadingSemantics.topLevel,
                MarkdownHeadingSemantics.none,
                MarkdownHeadingSemantics.all,
              ]) {
            await tester.pumpWidget(
              MaterialApp(
                home: Scaffold(
                  body: MarkdownView.streaming(
                    controller: hybridStream,
                    selectable: false,
                    renderOptions: MarkdownRenderOptions(
                      headingSemantics: mode,
                    ),
                  ),
                ),
              ),
            );
            await tester.pump();
            expect(tester.takeException(), isNull);
            expect(find.byType(SliverMarkdownDocument), findsOneWidget);
            expect(find.byType(MarkdownStreamingCanvasLeaf), findsOneWidget);

            final List<({String label, int headingLevel})> headers =
                _collectHeaderSemantics(tester);
            switch (mode) {
              case MarkdownHeadingSemantics.all:
              case MarkdownHeadingSemantics.topLevel:
                expect(headers, hasLength(1));
                expect(headers.single.label, contains('Top-Level Heading'));
                expect(headers.single.headingLevel, 1);
              case MarkdownHeadingSemantics.none:
                expect(headers, isEmpty);
            }

            final SemanticsNode tailCanvasNode = tester.getSemantics(
              find.byType(MarkdownStreamingCanvasLeaf),
            );
            int tailChildCount = 0;
            final List<String> tailLabels = <String>[];
            void walkTail(SemanticsNode node, {required bool isRoot}) {
              if (!isRoot) {
                tailChildCount++;
              }
              final String label = node.getSemanticsData().label;
              if (label.isNotEmpty) {
                tailLabels.add(label);
              }
              node.visitChildren((SemanticsNode child) {
                walkTail(child, isRoot: false);
                return true;
              });
            }

            walkTail(tailCanvasNode, isRoot: true);
            expect(tailChildCount, 0);
            expect(
              tailCanvasNode.getSemanticsData().flagsCollection.isHeader,
              isFalse,
            );
            expect(countOccurrences(tailLabels, 'Heading Inside List Item'), 1);
          }

          hybridStream.finish();
          await tester.pump();
          await verifyHeadersForModes(
            (MarkdownRenderOptions opts) => MarkdownView.streaming(
              controller: hybridStream,
              selectable: false,
              renderOptions: opts,
            ),
          );
          expect(find.byType(MarkdownStreamingCanvasLeaf), findsNothing);
          expect(find.byType(SliverMarkdownDocument), findsOneWidget);

          // 6. IntrinsicHeight over non-scrolling MarkdownView.streaming across
          // headingSemantics toggles (exercises computeMinIntrinsicHeight ->
          // _ensureLayoutSynced without triggering semantics-parent assertions).
          final StreamingMarkdownController intrinsicStream =
              StreamingMarkdownController();
          addTearDown(intrinsicStream.dispose);
          intrinsicStream.append(streamingFixture);
          await verifySingleLabelCanvas(
            (MarkdownRenderOptions opts) => SizedBox(
              width: 600.0,
              child: IntrinsicHeight(
                child: MarkdownView.streaming(
                  controller: intrinsicStream,
                  scrollable: false,
                  selectable: false,
                  renderOptions: opts,
                ),
              ),
            ),
          );
        } finally {
          semanticsHandle.dispose();
        }
      },
    );

    testWidgets(
      'HTML block top-level and nested headings honor headingSemantics while keeping anchor registration',
      (WidgetTester tester) async {
        // Mutation that must fail this test: omitting emitTopLevelSemantics or
        // passing isTopLevel: true to _buildHeading in _buildHtmlBlockEntry
        // (which skips MarkdownAnchorTarget registration).
        const String htmlHeadings =
            '<h2>HTML Top</h2>\n\n- <h3>HTML Nested</h3>\n';
        final MarkdownController controller = MarkdownController();
        addTearDown(controller.dispose);
        final SemanticsHandle semanticsHandle = tester.ensureSemantics();
        try {
          for (final MarkdownHeadingSemantics mode
              in const <MarkdownHeadingSemantics>[
                MarkdownHeadingSemantics.all,
                MarkdownHeadingSemantics.topLevel,
                MarkdownHeadingSemantics.none,
              ]) {
            await tester.pumpWidget(
              MaterialApp(
                home: Scaffold(
                  body: MarkdownView(
                    htmlHeadings,
                    controller: controller,
                    selectable: false,
                    renderOptions: MarkdownRenderOptions(
                      headingSemantics: mode,
                    ),
                  ),
                ),
              ),
            );
            await tester.pump();
            expect(tester.takeException(), isNull);

            final List<({String label, int headingLevel})> headers =
                _collectHeaderSemantics(tester);
            switch (mode) {
              case MarkdownHeadingSemantics.all:
                expect(headers, hasLength(2));
                expect(headers[0].label, contains('HTML Top'));
                expect(headers[0].headingLevel, 2);
                expect(headers[1].label, contains('HTML Nested'));
                expect(headers[1].headingLevel, 3);
              case MarkdownHeadingSemantics.topLevel:
                expect(headers, hasLength(1));
                expect(headers.single.label, contains('HTML Top'));
                expect(headers.single.headingLevel, 2);
              case MarkdownHeadingSemantics.none:
                expect(headers, isEmpty);
            }

            final bool jumped = await controller.scrollToAnchor(
              'html-top',
              duration: Duration.zero,
            );
            expect(jumped, isTrue);
          }
        } finally {
          semanticsHandle.dispose();
        }
      },
    );

    testWidgets(
      'hybrid streaming updates settled prefix headingSemantics when renderOptions toggles',
      (WidgetTester tester) async {
        // Mutation that must fail this test: omitting
        // _lastPayloadRenderOptions != widget.renderOptions from configChanged
        // in _pushPayload (leaving settled prefix SliverMarkdownDocument stale).
        final SemanticsHandle semanticsHandle = tester.ensureSemantics();
        try {
          final StreamingMarkdownController stream =
              StreamingMarkdownController();
          addTearDown(stream.dispose);
          stream.append(
            '> [!NOTE]\n> Alert\n\n# Settled Heading\n\n- ## Nested\n\nTail',
          );

          Future<void> pumpMode(MarkdownHeadingSemantics mode) async {
            await tester.pumpWidget(
              MaterialApp(
                home: Scaffold(
                  body: MarkdownView.streaming(
                    controller: stream,
                    selectable: false,
                    renderOptions: MarkdownRenderOptions(
                      headingSemantics: mode,
                    ),
                  ),
                ),
              ),
            );
            await tester.pump();
            expect(tester.takeException(), isNull);
          }

          await pumpMode(MarkdownHeadingSemantics.all);
          expect(find.byType(SliverMarkdownDocument), findsOneWidget);
          expect(find.byType(MarkdownStreamingCanvasLeaf), findsOneWidget);
          expect(_collectHeaderSemantics(tester), hasLength(2));

          await pumpMode(MarkdownHeadingSemantics.none);
          expect(_collectHeaderSemantics(tester), isEmpty);

          await pumpMode(MarkdownHeadingSemantics.topLevel);
          final List<({String label, int headingLevel})> topOnly =
              _collectHeaderSemantics(tester);
          expect(topOnly, hasLength(1));
          expect(topOnly.single.label, contains('Settled Heading'));
          expect(topOnly.single.headingLevel, 1);

          await pumpMode(MarkdownHeadingSemantics.all);
          expect(_collectHeaderSemantics(tester), hasLength(2));
        } finally {
          semanticsHandle.dispose();
        }
      },
    );

    testWidgets(
      'toggling any MarkdownRenderOptions field performs zero document reparses',
      (WidgetTester tester) async {
        // Mutation that must fail this test: including
        // oldWidget.renderOptions != widget.renderOptions in didUpdateWidget's
        // parse condition.
        final MarkdownController controller = MarkdownController();
        addTearDown(controller.dispose);
        const String source = '# Heading\n\n- ## Nested\n\nParagraph text.\n';

        Future<void> pumpOptions(MarkdownRenderOptions options) async {
          await tester.pumpWidget(
            MaterialApp(
              home: Scaffold(
                body: MarkdownView(
                  source,
                  controller: controller,
                  renderOptions: options,
                ),
              ),
            ),
          );
          await tester.pump();
          expect(tester.takeException(), isNull);
        }

        await pumpOptions(const MarkdownRenderOptions());
        expect(controller.parseCount, 1);

        await pumpOptions(
          const MarkdownRenderOptions(
            headingSemantics: MarkdownHeadingSemantics.topLevel,
          ),
        );
        expect(controller.parseCount, 1);

        await pumpOptions(
          const MarkdownRenderOptions(
            headingSemantics: MarkdownHeadingSemantics.none,
            copyTextStyle: MarkdownTextStyle.rendered,
          ),
        );
        expect(controller.parseCount, 1);

        await pumpOptions(
          const MarkdownRenderOptions(
            headingSemantics: MarkdownHeadingSemantics.all,
            copyTextStyle: MarkdownTextStyle.rendered,
            virtualizeContainerItems: true,
            followStreamEnd: true,
          ),
        );
        expect(controller.parseCount, 1);
      },
    );

    test('virtualizedListMinItems and the item fields of a reading place', () {
      // Mutation that fails this test: omit itemIndex from
      // MarkdownReadingPlace.==, or print item fields for a default place.
      expect(MarkdownRenderOptions.virtualizedListMinItems, 16);

      const MarkdownReadingPlace plain = MarkdownReadingPlace(
        blockIndex: 2,
        blockId: 'b',
        offsetFraction: 0.5,
      );
      expect(plain.itemId, isNull);
      expect(plain.itemIndex, isNull);
      expect(
        plain.toString(),
        'MarkdownReadingPlace(blockIndex: 2, blockId: b, offsetFraction: 0.50)',
      );

      const MarkdownReadingPlace item = MarkdownReadingPlace(
        blockIndex: 2,
        blockId: 'b',
        offsetFraction: 0.5,
        itemId: 'i',
        itemIndex: 7,
      );
      expect(item, isNot(plain));
      expect(item.hashCode, isNot(plain.hashCode));
      expect(
        item,
        const MarkdownReadingPlace(
          blockIndex: 2,
          blockId: 'b',
          offsetFraction: 0.5,
          itemId: 'i',
          itemIndex: 7,
        ),
      );
      expect(item, isNot(item.copyWith(itemIndex: 8)));
      expect(item, isNot(item.copyWith(itemId: 'j')));
      expect(item.toString(), endsWith(', itemId: i, itemIndex: 7)'));
      expect(item.copyWith(offsetFraction: 0.25).itemIndex, 7);
    });

    test('copyWith to another block drops the item fields', () {
      // Mutation that fails this test: copy itemId and itemIndex through a
      // blockIndex change.
      const MarkdownReadingPlace item = MarkdownReadingPlace(
        blockIndex: 2,
        blockId: 'b',
        itemId: 'i',
        itemIndex: 7,
      );
      final MarkdownReadingPlace moved = item.copyWith(blockIndex: 3);
      expect(moved.itemId, isNull);
      expect(moved.itemIndex, isNull);
      expect(item.copyWith(blockIndex: 2).itemIndex, 7);
      expect(item.copyWith(blockIndex: 3, itemIndex: 1).itemIndex, 1);
    });
  });
}
