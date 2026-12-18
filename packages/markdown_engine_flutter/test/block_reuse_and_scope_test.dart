import 'package:flutter/foundation.dart' show ValueListenable;
import 'package:flutter/gestures.dart'
    show GestureRecognizer, PointerDeviceKind;
import 'package:flutter/material.dart';
import 'package:flutter/scheduler.dart' show SchedulerBinding;
import 'package:flutter/services.dart' show MethodCall, SystemChannels;
import 'package:flutter_test/flutter_test.dart';
import 'package:markdown_engine/markdown_engine.dart'
    show
        BlockQuoteNode,
        FootnoteSectionNode,
        HeadingNode,
        HtmlBlockNode,
        ListNode,
        ParagraphNode,
        PictureInlineNode,
        RawHtmlInlineNode,
        TextNode,
        reconcileBlockIds;
import 'package:markdown_engine_flutter/markdown_engine_flutter.dart';
import 'package:markdown_engine_flutter/src/block_renderer.dart'
    show blockUsesConsumerPositionBuilder;
import 'package:markdown_engine_flutter/src/block_scope.dart'
    show RetiredSpanHandleTracker, RootBlockSpanHandle;
import 'package:markdown_engine_flutter/src/built_in_mermaid.dart'
    show BuiltInMermaidDiagram;
import 'package:markdown_engine_flutter/src/fast_text.dart'
    show FastMarkdownText;
import 'package:markdown_engine_flutter/src/inline_renderer.dart'
    show MarkdownInlineText;
import 'package:vector_graphics/vector_graphics.dart' show VectorGraphic;

void main() {
  setUp(() {
    MarkdownBuiltInRenderers.clearCaches();
  });

  group('MarkdownBlockScope & MarkdownBuilderDelegates API', () {
    testWidgets(
      'standalone MarkdownBlockScope provides live span, maybeSpanOf returns null outside scope, and spanOf throws FlutterError',
      (WidgetTester tester) async {
        // Mutation that fails this test: return null from spanOf instead of
        // throwing FlutterError, or fail to resolve explicit span in maybeSpanOf.
        final ValueNotifier<SourceSpan> notifier = ValueNotifier<SourceSpan>(
          const SourceSpan(
            startOffset: 0,
            endOffset: 10,
            startLine: 1,
            endLine: 1,
          ),
        );
        addTearDown(notifier.dispose);

        ValueListenable<SourceSpan>? outsideMaybe;
        Object? outsideError;
        ValueListenable<SourceSpan>? insideSpan;
        int insideBuildCount = 0;

        await tester.pumpWidget(
          Directionality(
            textDirection: TextDirection.ltr,
            child: Column(
              children: <Widget>[
                Builder(
                  builder: (BuildContext ctx) {
                    outsideMaybe = MarkdownBlockScope.maybeSpanOf(ctx);
                    try {
                      MarkdownBlockScope.spanOf(ctx);
                    } catch (e) {
                      outsideError = e;
                    }
                    return const SizedBox.shrink();
                  },
                ),
                MarkdownBlockScope(
                  span: notifier,
                  child: Builder(
                    builder: (BuildContext ctx) {
                      insideBuildCount++;
                      insideSpan = MarkdownBlockScope.spanOf(ctx);
                      return const SizedBox.shrink();
                    },
                  ),
                ),
              ],
            ),
          ),
        );

        expect(outsideMaybe, isNull);
        expect(outsideError, isA<FlutterError>());
        expect(identical(insideSpan, notifier), isTrue);
        expect(insideBuildCount, 1);

        // Updating the ValueNotifier notifies listeners without rebuilding the
        // Builder that read MarkdownBlockScope.spanOf (dependency-free lookup).
        notifier.value = const SourceSpan(
          startOffset: 16,
          endOffset: 26,
          startLine: 4,
          endLine: 4,
        );
        await tester.pump();
        expect(insideSpan!.value.startLine, 4);
        expect(insideBuildCount, 1);
      },
    );

    test('MarkdownBuilderDelegates.buildersReadPositionsLate defaults to false and participates in copyWith, ==, and hashCode', () {
      // Mutation that fails this test: omit buildersReadPositionsLate from
      // copyWith, operator ==, or hashCode, or change its default to true.
      const MarkdownBuilderDelegates defaults = MarkdownBuilderDelegates();
      expect(defaults.buildersReadPositionsLate, isFalse);

      final MarkdownBuilderDelegates lateEnabled = defaults.copyWith(
        buildersReadPositionsLate: true,
      );
      expect(lateEnabled.buildersReadPositionsLate, isTrue);
      expect(lateEnabled, isNot(equals(defaults)));
      expect(lateEnabled.hashCode, isNot(equals(defaults.hashCode)));

      final MarkdownBuilderDelegates restored = lateEnabled.copyWith(
        buildersReadPositionsLate: false,
      );
      expect(restored, equals(defaults));
      expect(restored.hashCode, equals(defaults.hashCode));
    });
  });

  group('Test 1a: 500-block top edit block reuse under buildersReadPositionsLate', () {
    // Corpus fixture: corpus/github/inputs/perf-keystroke-suffix-identity.md.
    String build500BlockSource({
      String leadText = 'Editable lead paragraph above cached blocks.',
      String extraBetweenLeadAndCode = '',
    }) {
      final StringBuffer buf = StringBuffer()
        ..writeln('# Live Editing Document')
        ..writeln()
        ..writeln(leadText)
        ..writeln();
      if (extraBetweenLeadAndCode.isNotEmpty) {
        buf
          ..writeln(extraBetweenLeadAndCode)
          ..writeln();
      }
      buf
        ..writeln('```dart')
        ..writeln('final int cachedFence = 42;')
        ..writeln('```')
        ..writeln()
        ..writeln('![Architecture diagram](https://example.org/diagram.png)')
        ..writeln();
      // 4 initial blocks + 165 * 3 repeated blocks + 1 trailing paragraph = 500 blocks.
      for (int i = 0; i < 165; i++) {
        buf
          ..writeln('Section paragraph $i above cached widgets.')
          ..writeln()
          ..writeln('```dart')
          ..writeln('final int sectionValue$i = $i;')
          ..writeln('```')
          ..writeln()
          ..writeln('![Diagram $i](https://example.org/diagram-$i.png)')
          ..writeln();
      }
      buf.writeln('Final trailing paragraph for block 500.');
      return buf.toString();
    }

    for (final bool scrollable in <bool>[true, false]) {
      testWidgets(
        '500-block top edit runs codeBlockBuilder and imageBuilder 0 times for unchanged blocks (scrollable: $scrollable)',
        (WidgetTester tester) async {
          // Mutation that fails this test: compare cached nodes with
          // identical(entry.node, block) or index-key _cachedBlockNodes[index]
          // instead of keying by blockId and comparing contentIdentity.
          const MarkdownEngine engine = MarkdownEngine();
          const IncrementalMarkdownParser inc = IncrementalMarkdownParser();
          final String source0 = build500BlockSource();
          final MarkdownDocument doc0 = engine.parse(source0);
          expect(doc0.blocks.length, 500);

          int codeCalls = 0;
          int imageCalls = 0;
          final Map<String, State<StatefulWidget>> codeStates =
              <String, State<StatefulWidget>>{};
          final Map<String, State<StatefulWidget>> imageStates =
              <String, State<StatefulWidget>>{};

          final MarkdownBuilderDelegates delegates = MarkdownBuilderDelegates(
            imagePolicy: MarkdownImagePolicy.load,
            buildersReadPositionsLate: true,
            codeBlockBuilder: (BuildContext ctx, CodeBlockNode node) {
              codeCalls++;
              return _StatefulProbe(
                id: 'code-${node.literal.trim()}',
                onInit: (State<StatefulWidget> st) =>
                    codeStates[node.literal.trim()] = st,
                child: Text(node.literal),
              );
            },
            imageBuilder: (BuildContext ctx, ImageNode node) {
              imageCalls++;
              return _StatefulProbe(
                id: 'img-${node.alt}',
                onInit: (State<StatefulWidget> st) =>
                    imageStates[node.alt] = st,
                child: Text(node.alt),
              );
            },
          );

          Widget buildHost(MarkdownDocument doc) {
            final Widget view = MarkdownView.document(
              document: doc,
              scrollable: scrollable,
              cacheExtent: scrollable ? 1000000.0 : null,
              delegates: delegates,
            );
            return MaterialApp(
              home: Scaffold(
                body: SizedBox(
                  width: 800.0,
                  height: 600.0,
                  child: scrollable ? view : SingleChildScrollView(child: view),
                ),
              ),
            );
          }

          await tester.pumpWidget(buildHost(doc0));
          expect(codeCalls, 166);
          expect(imageCalls, 166);

          final State<StatefulWidget> initialCode0 =
              codeStates['final int cachedFence = 42;']!;
          final State<StatefulWidget> initialCode50 =
              codeStates['final int sectionValue50 = 50;']!;
          final State<StatefulWidget> initialImage0 =
              imageStates['Architecture diagram']!;
          final State<StatefulWidget> initialImage50 =
              imageStates['Diagram 50']!;

          // (a) Single-character insertion in block 1 (shifts every suffix offset).
          codeCalls = 0;
          imageCalls = 0;
          final String source1 = build500BlockSource(
            leadText: 'Editable Xlead paragraph above cached blocks.',
          );
          final MarkdownDocument doc1 = inc
              .parseIncremental(source1, previousDocument: doc0)
              .document;
          expect(doc1.blocks.length, 500);

          await tester.pumpWidget(buildHost(doc1));
          expect(codeCalls, 0);
          expect(imageCalls, 0);
          expect(
            identical(codeStates['final int cachedFence = 42;'], initialCode0),
            isTrue,
          );
          expect(
            identical(
              codeStates['final int sectionValue50 = 50;'],
              initialCode50,
            ),
            isTrue,
          );
          expect(
            identical(imageStates['Architecture diagram'], initialImage0),
            isTrue,
          );
          expect(identical(imageStates['Diagram 50'], initialImage50), isTrue);

          // (b) Paragraph-splitting top insertion shifting every suffix index by +1
          // and shifting every suffix SourceSpan.
          final String source2 = build500BlockSource(
            leadText: 'Editable Xlead paragraph above cached blocks.',
            extraBetweenLeadAndCode: 'Inserted paragraph.',
          );
          final MarkdownDocument doc2 = inc
              .parseIncremental(source2, previousDocument: doc1)
              .document;
          expect(doc2.blocks.length, 501);

          await tester.pumpWidget(buildHost(doc2));
          expect(codeCalls, 0);
          expect(imageCalls, 0);
          expect(
            identical(codeStates['final int cachedFence = 42;'], initialCode0),
            isTrue,
          );
          expect(
            identical(
              codeStates['final int sectionValue50 = 50;'],
              initialCode50,
            ),
            isTrue,
          );
          expect(
            identical(imageStates['Architecture diagram'], initialImage0),
            isTrue,
          );
          expect(identical(imageStates['Diagram 50'], initialImage50), isTrue);
        },
      );
    }
  });

  group('Test 1b: Preserved blockId with changed contentIdentity', () {
    for (final bool scrollable in <bool>[true, false]) {
      testWidgets(
        'rebuilds modified ListNode when reconcileBlockIds preserves blockId with fresh contentIdentity (scrollable: $scrollable)',
        (WidgetTester tester) async {
          // Mutation that fails this test: omit identical(entry.node.contentIdentity,
          // block.contentIdentity) and reuse cached blocks on blockId match alone.
          const MarkdownEngine engine = MarkdownEngine();
          const String prevSource =
              '- Item 1\n- Item 2\n\n  ```dart\n  final x = 1;\n  ```\n- Item 3\n';
          const String editedSource =
              '- Item 1\n- Item 2\n\n  ```dart\n  final x = 2;\n  ```\n- Item 3\n';

          final MarkdownDocument prevDoc = engine.parse(prevSource);
          final MarkdownDocument nextDoc = reconcileBlockIds(
            prevDoc,
            engine.parse(editedSource),
          );
          expect(prevDoc.blocks.single, isA<ListNode>());
          expect(nextDoc.blocks.single, isA<ListNode>());
          expect(
            nextDoc.blocks.single.blockId,
            equals(prevDoc.blocks.single.blockId),
          );
          expect(
            identical(
              nextDoc.blocks.single.contentIdentity,
              prevDoc.blocks.single.contentIdentity,
            ),
            isFalse,
          );

          int codeCalls = 0;
          final MarkdownBuilderDelegates delegates = MarkdownBuilderDelegates(
            buildersReadPositionsLate: true,
            codeBlockBuilder: (BuildContext ctx, CodeBlockNode node) {
              codeCalls++;
              return Text(node.literal.trim());
            },
          );

          Widget buildHost(MarkdownDocument doc) {
            return MaterialApp(
              home: Scaffold(
                body: SizedBox(
                  width: 600.0,
                  height: 400.0,
                  child: MarkdownView.document(
                    document: doc,
                    scrollable: scrollable,
                    delegates: delegates,
                  ),
                ),
              ),
            );
          }

          await tester.pumpWidget(buildHost(prevDoc));
          expect(codeCalls, 1);
          expect(find.text('final x = 1;'), findsOneWidget);

          codeCalls = 0;
          await tester.pumpWidget(buildHost(nextDoc));
          expect(codeCalls, 1);
          expect(find.text('final x = 2;'), findsOneWidget);
          expect(find.text('final x = 1;'), findsNothing);
        },
      );
    }

    testWidgets(
      're-registers shifted duplicate-heading slug with MarkdownController when blockId is preserved and contentIdentity changes',
      (WidgetTester tester) async {
        // Mutation that fails this test: omit identical(entry.node.contentIdentity,
        // block.contentIdentity) or omit slug comparison in _headingRegistrationChanged.
        const MarkdownEngine engine = MarkdownEngine();
        const IncrementalMarkdownParser inc = IncrementalMarkdownParser();
        const String prevSource = 'Lead\n\n## Overview\n\nBody\n';
        const String nextSource =
            '## Overview\n\nLead\n\n## Overview\n\nBody\n';

        final MarkdownDocument prevDoc = engine.parse(prevSource);
        final MarkdownDocument nextDoc = inc
            .parseIncremental(nextSource, previousDocument: prevDoc)
            .document;

        final HeadingNode prevHeading = prevDoc.blocks[1] as HeadingNode;
        final HeadingNode shiftedHeading = nextDoc.blocks[2] as HeadingNode;
        expect(shiftedHeading.blockId, equals(prevHeading.blockId));
        expect(prevHeading.slug, equals('overview'));
        expect(shiftedHeading.slug, equals('overview-1'));
        expect(
          identical(
            shiftedHeading.contentIdentity,
            prevHeading.contentIdentity,
          ),
          isFalse,
        );

        final MarkdownController controller = MarkdownController();
        addTearDown(controller.dispose);

        await tester.pumpWidget(
          MaterialApp(
            home: Scaffold(
              body: SizedBox(
                width: 600.0,
                height: 300.0,
                child: MarkdownView.document(
                  document: prevDoc,
                  controller: controller,
                ),
              ),
            ),
          ),
        );
        expect(
          await controller.scrollToAnchor('overview', duration: Duration.zero),
          isTrue,
        );

        await tester.pumpWidget(
          MaterialApp(
            home: Scaffold(
              body: SizedBox(
                width: 600.0,
                height: 300.0,
                child: MarkdownView.document(
                  document: nextDoc,
                  controller: controller,
                ),
              ),
            ),
          ),
        );
        final bool scrolled = await controller.scrollToAnchor(
          'overview-1',
          duration: Duration.zero,
        );
        await tester.pump();
        expect(scrolled, isTrue);
      },
    );
  });

  group('Test 2: Default safety (buildersReadPositionsLate: false)', () {
    testWidgets(
      'Part A1: top shift re-runs all 5 consumer builders and <picture> with non-null MarkdownController while prefix blocks stay cached',
      (WidgetTester tester) async {
        // Mutations that fail this test:
        // 1. Ignore buildersReadPositionsLate and reuse consumer-builder blocks on
        //    contentIdentity match when !identical(entry.node, block).
        // 2. Omit mathBlockBuilder, mathInlineBuilder, or PictureInlineNode from
        //    blockUsesConsumerPositionBuilder.
        // 3. Omit identical(widget.prebuiltInner, _cachedInnerBlock) or
        //    buildersReadPositionsLate gating in _MarkdownTopLevelBlockWidgetState.build.
        const MarkdownEngine engine = MarkdownEngine();
        const IncrementalMarkdownParser inc = IncrementalMarkdownParser();
        const String baseSource =
            '# Live Editing Document\n\n'
            'Editable lead paragraph above cached blocks.\n\n'
            '```dart\n'
            'final int cachedFence = 42;\n'
            '```\n\n'
            '```graphviz\n'
            'digraph G { A -> B; }\n'
            '```\n\n'
            '![Architecture diagram](https://example.org/diagram.png)\n\n'
            '<picture><source media="(prefers-color-scheme: dark)" srcset="d.png"><img src="l.png" alt="pic-alt"></picture>\n\n'
            '\$\$\n'
            'x^2\n'
            '\$\$\n\n'
            'Inline math \$y^2\$ tail.\n';

        final MarkdownDocument doc0 = engine.parse(baseSource);
        final ParagraphNode picBlock = doc0.blocks[5] as ParagraphNode;
        expect(picBlock.children.whereType<PictureInlineNode>(), hasLength(1));

        int codeCalls = 0;
        int diagramCalls = 0;
        int imageCalls = 0;
        int mathBlockCalls = 0;
        int mathInlineCalls = 0;
        final Map<String, SourceSpan> seenSpans = <String, SourceSpan>{};

        final MarkdownBuilderDelegates delegates = MarkdownBuilderDelegates(
          imagePolicy: MarkdownImagePolicy.load,
          codeBlockBuilder: (BuildContext ctx, CodeBlockNode node) {
            codeCalls++;
            seenSpans['code'] = node.span;
            return Text(
              'code:L${node.span.startLine}:${node.span.startOffset}',
            );
          },
          diagramBuilder: (BuildContext ctx, CodeBlockNode node) {
            if (node.language != 'graphviz') {
              return null;
            }
            diagramCalls++;
            seenSpans['diagram'] = node.span;
            return Text(
              'diagram:L${node.span.startLine}:${node.span.startOffset}',
            );
          },
          imageBuilder: (BuildContext ctx, ImageNode node) {
            imageCalls++;
            final String key = node.alt == 'pic-alt' ? 'picture' : 'image';
            seenSpans[key] = node.span;
            return Text(
              '$key:L${node.span.startLine}:${node.span.startOffset}',
            );
          },
          mathBlockBuilder: (BuildContext ctx, MathBlockNode node) {
            mathBlockCalls++;
            seenSpans['mathBlock'] = node.span;
            return Text(
              'mathBlock:L${node.span.startLine}:${node.span.startOffset}',
            );
          },
          mathInlineBuilder:
              (
                BuildContext ctx,
                MathInlineNode node,
                TextStyle style,
                GestureRecognizer? linkRecognizer,
              ) {
                mathInlineCalls++;
                seenSpans['mathInline'] = node.span;
                return TextSpan(
                  text:
                      'mathInline:L${node.span.startLine}:${node.span.startOffset}',
                  style: style,
                );
              },
        );

        final MarkdownController controller = MarkdownController();
        addTearDown(controller.dispose);

        await tester.pumpWidget(
          MaterialApp(
            home: Scaffold(
              body: SizedBox(
                width: 800.0,
                height: 1200.0,
                child: MarkdownView.document(
                  document: doc0,
                  controller: controller,
                  delegates: delegates,
                ),
              ),
            ),
          ),
        );

        expect(codeCalls, 1);
        expect(diagramCalls, 1);
        expect(imageCalls, 2);
        expect(mathBlockCalls, 1);
        expect(mathInlineCalls, 1);

        final Map<String, SourceSpan> initialSpans = Map<String, SourceSpan>.of(
          seenSpans,
        );

        codeCalls = 0;
        diagramCalls = 0;
        imageCalls = 0;
        mathBlockCalls = 0;
        mathInlineCalls = 0;

        const String prepend = 'Extra 1\nExtra 2\n\n';
        expect(prepend.length, 17);
        final MarkdownDocument doc1 = inc
            .parseIncremental('$prepend$baseSource', previousDocument: doc0)
            .document;

        await tester.pumpWidget(
          MaterialApp(
            home: Scaffold(
              body: SizedBox(
                width: 800.0,
                height: 1200.0,
                child: MarkdownView.document(
                  document: doc1,
                  controller: controller,
                  delegates: delegates,
                ),
              ),
            ),
          ),
        );

        expect(codeCalls, 1);
        expect(diagramCalls, 1);
        expect(imageCalls, 2);
        expect(mathBlockCalls, 1);
        expect(mathInlineCalls, 1);

        for (final String key in <String>[
          'code',
          'diagram',
          'image',
          'picture',
          'mathBlock',
          'mathInline',
        ]) {
          expect(
            seenSpans[key]!.startLine,
            equals(initialSpans[key]!.startLine + 3),
            reason: '$key startLine should shift by +3',
          );
          expect(
            seenSpans[key]!.startOffset,
            equals(initialSpans[key]!.startOffset + prepend.length),
            reason: '$key startOffset should shift by +${prepend.length}',
          );
        }

        // Editing only the trailing paragraph must run prefix builders 0 times.
        codeCalls = 0;
        diagramCalls = 0;
        imageCalls = 0;
        mathBlockCalls = 0;
        mathInlineCalls = 0;

        final String editedTail = '$prepend$baseSource'.replaceFirst(
          'Inline math \$y^2\$ tail.',
          'Inline math \$y^2\$ tail updated.',
        );
        final MarkdownDocument doc2 = inc
            .parseIncremental(editedTail, previousDocument: doc1)
            .document;

        await tester.pumpWidget(
          MaterialApp(
            home: Scaffold(
              body: SizedBox(
                width: 800.0,
                height: 1200.0,
                child: MarkdownView.document(
                  document: doc2,
                  controller: controller,
                  delegates: delegates,
                ),
              ),
            ),
          ),
        );

        expect(codeCalls, 0);
        expect(diagramCalls, 0);
        expect(imageCalls, 0);
        expect(mathBlockCalls, 0);
        expect(mathInlineCalls, 1);
      },
    );

    testWidgets(
      'Part A2: inline raw <img> under MarkdownOptions() re-runs imageBuilder on shift, while CommonMark RawHtmlInlineNode reuses cached MarkdownInlineText and keeps linked visual-media underline exclusion',
      (WidgetTester tester) async {
        // Mutations that fail this test:
        // 1. Keep `RawHtmlInlineNode() => delegates.imageBuilder != null && tryParseHtmlImageTag(inline.html) != null`
        //    in `_inlinesUseConsumerBuilder` (CommonMark paragraph misses cache
        //    and rebuilds across the prepend).
        // 2. Delete `RawHtmlInlineNode` from `_nodeContainsVisualMedia` in
        //    `inline_renderer.dart` (outer `LinkNode` `TextSpan.style` gains
        //    `TextDecoration.underline`).
        const MarkdownEngine engine = MarkdownEngine();
        const IncrementalMarkdownParser inc = IncrementalMarkdownParser();
        const String baseSource = 'Lead\n\nText <img src="raw.png" alt="r">\n';
        const String cmBaseSource =
            'Lead\n\nText <img src="raw.png" alt="r"> and [click <img src="a.png">](https://example.com)\n';
        const String prepend = 'Extra 1\nExtra 2\n\n';

        // Default MarkdownOptions() parses inline <img> into ImageNode and
        // invokes imageBuilder with node.span on initial build and shift.
        final MarkdownDocument doc0 = engine.parse(baseSource);
        final ParagraphNode para0 = doc0.blocks[1] as ParagraphNode;
        final ImageNode img0 = para0.children.whereType<ImageNode>().single;

        int imageCalls = 0;
        SourceSpan? capturedSpan;
        final MarkdownBuilderDelegates delegates = MarkdownBuilderDelegates(
          imagePolicy: MarkdownImagePolicy.load,
          imageBuilder: (BuildContext ctx, ImageNode node) {
            imageCalls++;
            capturedSpan = node.span;
            return Text('raw:L${node.span.startLine}:${node.span.startOffset}');
          },
        );
        final MarkdownController controller = MarkdownController();
        addTearDown(controller.dispose);

        await tester.pumpWidget(
          MaterialApp(
            home: Scaffold(
              body: SizedBox(
                width: 600.0,
                height: 400.0,
                child: MarkdownView.document(
                  key: const ValueKey<String>('default-inline-img'),
                  document: doc0,
                  controller: controller,
                  delegates: delegates,
                ),
              ),
            ),
          ),
        );

        expect(imageCalls, 1);
        expect(capturedSpan, equals(img0.span));
        expect(capturedSpan!.startLine, 3);
        final int initialOffset = capturedSpan!.startOffset;

        imageCalls = 0;
        final MarkdownDocument doc1 = inc
            .parseIncremental('$prepend$baseSource', previousDocument: doc0)
            .document;
        expect(doc1.blocks[2].blockId, para0.blockId);
        expect(
          identical(doc1.blocks[2].contentIdentity, para0.contentIdentity),
          isTrue,
        );

        await tester.pumpWidget(
          MaterialApp(
            home: Scaffold(
              body: SizedBox(
                width: 600.0,
                height: 400.0,
                child: MarkdownView.document(
                  key: const ValueKey<String>('default-inline-img'),
                  document: doc1,
                  controller: controller,
                  delegates: delegates,
                ),
              ),
            ),
          ),
        );

        expect(imageCalls, 1);
        expect(capturedSpan!.startLine, 6);
        expect(capturedSpan!.startOffset, initialOffset + prepend.length);

        // Strict CommonMark emits RawHtmlInlineNode for inline <img>. Because
        // `_MarkdownInlineTextState._buildInlines` skips RawHtmlInlineNode
        // without calling `imageBuilder`, the paragraph does not invoke any
        // consumer position builder and reuses its cached MarkdownInlineText
        // across shifts, while `_nodeContainsVisualMedia` still keeps
        // TextDecoration.underline off the outer LinkNode span and on the
        // `'click'` leaf TextSpan.
        const MarkdownOptions commonMark = MarkdownOptions.commonMark();
        final MarkdownDocument cmDoc0 = engine.parse(
          cmBaseSource,
          options: commonMark,
        );
        final ParagraphNode cmPara0 = cmDoc0.blocks[1] as ParagraphNode;
        expect(
          cmPara0.children.whereType<RawHtmlInlineNode>().length,
          greaterThanOrEqualTo(1),
        );
        expect(blockUsesConsumerPositionBuilder(cmPara0, delegates), isFalse);

        imageCalls = 0;
        final MarkdownController cmController = MarkdownController();
        addTearDown(cmController.dispose);

        await tester.pumpWidget(
          MaterialApp(
            home: Scaffold(
              body: SizedBox(
                width: 600.0,
                height: 400.0,
                child: MarkdownView.document(
                  key: const ValueKey<String>('commonmark-raw-html-img'),
                  document: cmDoc0,
                  controller: cmController,
                  delegates: delegates,
                ),
              ),
            ),
          ),
        );

        expect(imageCalls, 0);
        final MarkdownInlineText inlineBefore = tester
            .widget<MarkdownInlineText>(find.byType(MarkdownInlineText));

        final FastMarkdownText fastText = tester.widget<FastMarkdownText>(
          find.descendant(
            of: find.byType(MarkdownInlineText),
            matching: find.byType(FastMarkdownText),
          ),
        );
        final TextSpan rootSpan = fastText.textSpan! as TextSpan;
        TextSpan? outerLinkSpan;
        TextSpan? clickLeafSpan;
        for (final InlineSpan child
            in rootSpan.children ?? const <InlineSpan>[]) {
          if (child is TextSpan && child.children != null) {
            for (final InlineSpan nested in child.children!) {
              if (nested is TextSpan && nested.text == 'click') {
                outerLinkSpan = child;
                clickLeafSpan = nested;
              }
            }
          }
        }
        expect(outerLinkSpan, isNotNull);
        expect(clickLeafSpan, isNotNull);
        expect(
          outerLinkSpan!.style?.decoration,
          isNot(equals(TextDecoration.underline)),
        );
        expect(
          clickLeafSpan!.style?.decoration,
          equals(TextDecoration.underline),
        );

        final MarkdownDocument cmDoc1 = inc
            .parseIncremental(
              '$prepend$cmBaseSource',
              previousDocument: cmDoc0,
              options: commonMark,
            )
            .document;
        expect(cmDoc1.blocks[2].blockId, cmPara0.blockId);
        expect(
          identical(cmDoc1.blocks[2].contentIdentity, cmPara0.contentIdentity),
          isTrue,
        );

        await tester.pumpWidget(
          MaterialApp(
            home: Scaffold(
              body: SizedBox(
                width: 600.0,
                height: 400.0,
                child: MarkdownView.document(
                  key: const ValueKey<String>('commonmark-raw-html-img'),
                  document: cmDoc1,
                  controller: cmController,
                  delegates: delegates,
                ),
              ),
            ),
          ),
        );

        final MarkdownInlineText inlineAfter = tester
            .widget<MarkdownInlineText>(find.byType(MarkdownInlineText));
        expect(identical(inlineAfter, inlineBefore), isTrue);
        expect(imageCalls, 0);
      },
    );

    testWidgets(
      'Part A3: HtmlBlockNode re-runs diagramBuilder, codeBlockBuilder, and imageBuilder on shift while child node.span lies inside the enclosing HtmlBlockNode span that spanOf provides',
      (WidgetTester tester) async {
        // Mutation that fails this test: omit HtmlBlockNode from
        // blockUsesConsumerPositionBuilder, or omit withSuppressNestedBlockScope()
        // in _buildHtmlBlockEntry.
        const MarkdownEngine engine = MarkdownEngine();
        const IncrementalMarkdownParser inc = IncrementalMarkdownParser();
        const String baseSource =
            'Lead\n\n'
            '<div><pre><code class="language-graphviz">digraph G {}</code></pre>'
            '<pre><code>h</code></pre>'
            '<img src="h.png">'
            '<picture><source media="(prefers-color-scheme: dark)" srcset="hd.png"><img src="hl.png"></picture>'
            '</div>\n';
        final MarkdownDocument doc0 = engine.parse(baseSource);
        expect(doc0.blocks[1], isA<HtmlBlockNode>());

        int diagramCalls = 0;
        int codeCalls = 0;
        int imageCalls = 0;

        final MarkdownBuilderDelegates delegates = MarkdownBuilderDelegates(
          imagePolicy: MarkdownImagePolicy.load,
          diagramBuilder: (BuildContext ctx, CodeBlockNode node) {
            if (node.language != 'graphviz') {
              return null;
            }
            final SourceSpan scope = MarkdownBlockScope.spanOf(ctx).value;
            _expectInside(node.span, scope);
            diagramCalls++;
            final int line = scope.startLine;
            return Text('html-diagram-L$line');
          },
          codeBlockBuilder: (BuildContext ctx, CodeBlockNode node) {
            final SourceSpan scope = MarkdownBlockScope.spanOf(ctx).value;
            _expectInside(node.span, scope);
            codeCalls++;
            final int line = scope.startLine;
            return Text('html-code-L$line');
          },
          imageBuilder: (BuildContext ctx, ImageNode node) {
            final SourceSpan scope = MarkdownBlockScope.spanOf(ctx).value;
            _expectInside(node.span, scope);
            imageCalls++;
            final int line = scope.startLine;
            return Text('html-img-${node.destination}-L$line');
          },
        );
        final MarkdownController controller = MarkdownController();
        addTearDown(controller.dispose);

        await tester.pumpWidget(
          MaterialApp(
            home: Scaffold(
              body: SizedBox(
                width: 800.0,
                height: 600.0,
                child: MarkdownView.document(
                  document: doc0,
                  controller: controller,
                  delegates: delegates,
                ),
              ),
            ),
          ),
        );

        expect(diagramCalls, 1);
        expect(codeCalls, 1);
        expect(imageCalls, 2);
        expect(find.text('html-diagram-L3'), findsOneWidget);
        expect(find.text('html-code-L3'), findsOneWidget);
        expect(find.text('html-img-h.png-L3'), findsOneWidget);
        expect(find.text('html-img-hl.png-L3'), findsOneWidget);

        diagramCalls = 0;
        codeCalls = 0;
        imageCalls = 0;

        const String prepend = 'Extra 1\nExtra 2\n\n';
        final MarkdownDocument doc1 = inc
            .parseIncremental('$prepend$baseSource', previousDocument: doc0)
            .document;

        await tester.pumpWidget(
          MaterialApp(
            home: Scaffold(
              body: SizedBox(
                width: 800.0,
                height: 600.0,
                child: MarkdownView.document(
                  document: doc1,
                  controller: controller,
                  delegates: delegates,
                ),
              ),
            ),
          ),
        );

        expect(diagramCalls, 1);
        expect(codeCalls, 1);
        expect(imageCalls, 2);
        expect(find.text('html-diagram-L6'), findsOneWidget);
        expect(find.text('html-code-L6'), findsOneWidget);
        expect(find.text('html-img-h.png-L6'), findsOneWidget);
        expect(find.text('html-img-hl.png-L6'), findsOneWidget);
      },
    );

    testWidgets(
      'Part B: outer-span-preserving internal shift inside BlockQuoteNode re-runs nested builders under buildersReadPositionsLate: false',
      (WidgetTester tester) async {
        // Mutation that fails this test: check entry.node.span == block.span
        // instead of identical(entry.node, block) when buildersReadPositionsLate is false.
        const MarkdownEngine engine = MarkdownEngine();
        const String prevSource =
            '> Para one\n'
            '>\n'
            '>\n'
            '> ```dart\n'
            '> x\n'
            '> ```\n'
            '>\n'
            '> \$\$\n'
            '> m\n'
            '> \$\$\n'
            '>\n'
            '> Para \$k\$ ![alt](a.png) two\n'
            '>\n'
            '> Tail\n';
        const String nextSource =
            '> Para one\n'
            '>\n'
            '> ```dart\n'
            '> x\n'
            '> ```\n'
            '>\n'
            '> \$\$\n'
            '> m\n'
            '> \$\$\n'
            '>\n'
            '> Para \$k\$ ![alt](a.png) two\n'
            '>\n'
            '>\n'
            '> Tail\n';

        final MarkdownDocument prevDoc = engine.parse(prevSource);
        final MarkdownDocument nextDoc = reconcileBlockIds(
          prevDoc,
          engine.parse(nextSource),
        );
        expect(nextDoc.blocks.single.span, equals(prevDoc.blocks.single.span));
        expect(
          identical(
            nextDoc.blocks.single.contentIdentity,
            prevDoc.blocks.single.contentIdentity,
          ),
          isTrue,
        );
        expect(
          identical(nextDoc.blocks.single, prevDoc.blocks.single),
          isFalse,
        );

        int codeCalls = 0;
        int mathBlockCalls = 0;
        int mathInlineCalls = 0;
        int imageCalls = 0;
        final Map<String, int> seenLines = <String, int>{};

        final MarkdownBuilderDelegates delegates = MarkdownBuilderDelegates(
          imagePolicy: MarkdownImagePolicy.load,
          codeBlockBuilder: (BuildContext ctx, CodeBlockNode node) {
            codeCalls++;
            seenLines['code'] = node.span.startLine;
            return Text('code-L${node.span.startLine}');
          },
          mathBlockBuilder: (BuildContext ctx, MathBlockNode node) {
            mathBlockCalls++;
            seenLines['mathBlock'] = node.span.startLine;
            return Text('mathBlock-L${node.span.startLine}');
          },
          mathInlineBuilder:
              (
                BuildContext ctx,
                MathInlineNode node,
                TextStyle style,
                GestureRecognizer? linkRecognizer,
              ) {
                mathInlineCalls++;
                seenLines['mathInline'] = node.span.startLine;
                return TextSpan(
                  text: 'mathInline-L${node.span.startLine}',
                  style: style,
                );
              },
          imageBuilder: (BuildContext ctx, ImageNode node) {
            imageCalls++;
            seenLines['image'] = node.span.startLine;
            return Text('image-L${node.span.startLine}');
          },
        );
        final MarkdownController controller = MarkdownController();
        addTearDown(controller.dispose);

        await tester.pumpWidget(
          MaterialApp(
            home: Scaffold(
              body: SizedBox(
                width: 800.0,
                height: 800.0,
                child: MarkdownView.document(
                  document: prevDoc,
                  controller: controller,
                  delegates: delegates,
                ),
              ),
            ),
          ),
        );

        expect(seenLines['code'], 4);
        expect(seenLines['mathBlock'], 8);
        expect(seenLines['mathInline'], 12);
        expect(seenLines['image'], 12);

        codeCalls = 0;
        mathBlockCalls = 0;
        mathInlineCalls = 0;
        imageCalls = 0;

        await tester.pumpWidget(
          MaterialApp(
            home: Scaffold(
              body: SizedBox(
                width: 800.0,
                height: 800.0,
                child: MarkdownView.document(
                  document: nextDoc,
                  controller: controller,
                  delegates: delegates,
                ),
              ),
            ),
          ),
        );

        expect(codeCalls, 1);
        expect(mathBlockCalls, 1);
        expect(mathInlineCalls, 1);
        expect(imageCalls, 1);
        expect(seenLines['code'], 3);
        expect(seenLines['mathBlock'], 7);
        expect(seenLines['mathInline'], 11);
        expect(seenLines['image'], 11);
      },
    );
  });

  group('Test 3: Late position updates via MarkdownBlockScope.spanOf', () {
    testWidgets(
      'updates all 5 builders via builderContext and State.initState across top shifts, outer-length-preserving edits, HtmlBlockNode scopes, and repeated theme toggles with canonical child handles',
      (WidgetTester tester) async {
        // Mutations that fail this test:
        // 1. Omit Builder in _buildMathBlock or buildMarkdownImageWidget, or omit
        //    _ConsumerCodeBlockHost scoping on diagramBuilder / codeBlockBuilder.
        // 2. Omit renderContext.withSuppressNestedBlockScope() in _buildHtmlBlockEntry.
        // 3. Use a baseRootSpan length heuristic in ChildBlockSpanHandle instead of
        //    resolving nested spans from nextRoot.
        // 4. Dispose RootBlockSpanHandle in _clearPerBlockCache() on theme change.
        // 5. Allocate a fresh ChildBlockSpanHandle per build instead of reusing
        //    canonical handles on RootBlockSpanHandle.childHandleFor.
        const MarkdownEngine engine = MarkdownEngine();
        const IncrementalMarkdownParser inc = IncrementalMarkdownParser();

        const String quoteOriginal =
            '> Para one\n'
            '>\n'
            '>\n'
            '> ```dart\n'
            '> qcode\n'
            '> ```\n'
            '>\n'
            '> ```graphviz\n'
            '> digraph Q {}\n'
            '> ```\n'
            '>\n'
            '> \$\$\n'
            '> qmath\n'
            '> \$\$\n'
            '>\n'
            '> Para two\n';
        const String quoteRebalanced =
            '> Para one\n'
            '>\n'
            '> ```dart\n'
            '> qcode\n'
            '> ```\n'
            '>\n'
            '> ```graphviz\n'
            '> digraph Q {}\n'
            '> ```\n'
            '>\n'
            '> \$\$\n'
            '> qmath\n'
            '> \$\$\n'
            '>\n'
            '>\n'
            '> Para two\n';
        expect(quoteOriginal.length, equals(quoteRebalanced.length));

        const String baseSource =
            'Lead paragraph[^1].\n\n'
            '```dart\n'
            'topCode\n'
            '```\n\n'
            '```graphviz\n'
            'digraph Top {}\n'
            '```\n\n'
            '\$\$\n'
            'topMath\n'
            '\$\$\n\n'
            '![topImg](top.png)\n\n'
            'Inline \$inlineMath\$ and ![inlineImg](in.png) end.\n\n'
            '$quoteOriginal\n'
            '<div><pre><code>htmlTopCode</code></pre><img src="htmlTop.png"></div>\n\n'
            '> <div><img src="htmlNested.png"></div>\n\n'
            '[^1]: Footnote with \$fnMath\$ and ![fnImg](fn.png).\n';

        final MarkdownDocument doc0 = engine.parse(baseSource);
        final HtmlBlockNode topHtml0 = doc0.blocks
            .whereType<HtmlBlockNode>()
            .single;
        final BlockQuoteNode nestedHtmlQuote0 = doc0.blocks
            .whereType<BlockQuoteNode>()
            .last;
        final HtmlBlockNode nestedHtml0 = nestedHtmlQuote0.children
            .whereType<HtmlBlockNode>()
            .single;
        final FootnoteSectionNode fnSection0 = doc0.blocks
            .whereType<FootnoteSectionNode>()
            .single;
        final ParagraphNode fnPara0 =
            fnSection0.definitions.single.children.single as ParagraphNode;

        final Map<String, int> buildCounts = <String, int>{};
        final Map<String, _LateSpanObserverState> observers =
            <String, _LateSpanObserverState>{};

        Widget mountObserver(String id, BuildContext builderContext) {
          buildCounts[id] = (buildCounts[id] ?? 0) + 1;
          final ValueListenable<SourceSpan> callbackSpan =
              MarkdownBlockScope.spanOf(builderContext);
          return _LateSpanObserver(
            key: ValueKey<String>('obs-$id'),
            id: id,
            callbackSpan: callbackSpan,
            onAttach: (_LateSpanObserverState st) => observers[id] = st,
          );
        }

        final MarkdownBuilderDelegates delegates = MarkdownBuilderDelegates(
          imagePolicy: MarkdownImagePolicy.load,
          buildersReadPositionsLate: true,
          codeBlockBuilder: (BuildContext ctx, CodeBlockNode node) {
            final String literal = node.literal.trim();
            if (literal == 'htmlTopCode') {
              _expectInside(node.span, MarkdownBlockScope.spanOf(ctx).value);
            }
            return mountObserver('code:$literal', ctx);
          },
          diagramBuilder: (BuildContext ctx, CodeBlockNode node) {
            if (node.language != 'graphviz') {
              return null;
            }
            return mountObserver('diagram:${node.literal.trim()}', ctx);
          },
          mathBlockBuilder: (BuildContext ctx, MathBlockNode node) {
            return mountObserver('mathBlock:${node.latex.trim()}', ctx);
          },
          imageBuilder: (BuildContext ctx, ImageNode node) {
            if (node.destination == 'htmlTop.png' ||
                node.destination == 'htmlNested.png') {
              _expectInside(node.span, MarkdownBlockScope.spanOf(ctx).value);
            }
            return mountObserver('image:${node.destination}', ctx);
          },
          mathInlineBuilder:
              (
                BuildContext ctx,
                MathInlineNode node,
                TextStyle style,
                GestureRecognizer? linkRecognizer,
              ) {
                return WidgetSpan(
                  alignment: PlaceholderAlignment.baseline,
                  baseline: TextBaseline.alphabetic,
                  child: mountObserver('mathInline:${node.latex.trim()}', ctx),
                );
              },
        );

        Widget buildHost(MarkdownDocument doc, MarkdownThemeData theme) {
          return MaterialApp(
            home: Scaffold(
              body: SizedBox(
                width: 800.0,
                height: 2000.0,
                child: MarkdownView.document(
                  document: doc,
                  theme: theme,
                  cacheExtent: 100000.0,
                  delegates: delegates,
                ),
              ),
            ),
          );
        }

        await tester.pumpWidget(
          buildHost(doc0, const MarkdownThemeData.light()),
        );

        const List<String> allIds = <String>[
          'code:topCode',
          'diagram:digraph Top {}',
          'mathBlock:topMath',
          'image:top.png',
          'mathInline:inlineMath',
          'image:in.png',
          'code:qcode',
          'diagram:digraph Q {}',
          'mathBlock:qmath',
          'code:htmlTopCode',
          'image:htmlTop.png',
          'image:htmlNested.png',
          'mathInline:fnMath',
          'image:fn.png',
        ];
        for (final String id in allIds) {
          expect(observers.containsKey(id), isTrue, reason: 'missing $id');
          expect(buildCounts[id], 1, reason: 'initial build count for $id');
          expect(observers[id]!.didUpdateIdentityMismatch, isFalse);
        }
        expect(
          observers['code:htmlTopCode']!.currentSpan,
          equals(topHtml0.span),
        );
        expect(
          observers['image:htmlTop.png']!.currentSpan,
          equals(topHtml0.span),
        );
        expect(
          observers['image:htmlNested.png']!.currentSpan,
          equals(nestedHtml0.span),
        );
        expect(
          observers['mathInline:fnMath']!.currentSpan,
          equals(fnPara0.span),
        );
        expect(observers['image:fn.png']!.currentSpan, equals(fnPara0.span));

        final Map<String, int> initialStartLines = <String, int>{
          for (final String id in allIds)
            id: observers[id]!.currentSpan.startLine,
        };

        // Step 1: Prepend 3 lines via parseIncremental -> 0 builder rebuilds,
        // all 14 observers update in place by +3 lines.
        buildCounts.clear();
        const String prepend = 'Extra 1\nExtra 2\n\n';
        final String source1 = '$prepend$baseSource';
        final MarkdownDocument doc1 = inc
            .parseIncremental(source1, previousDocument: doc0)
            .document;

        await tester.pumpWidget(
          buildHost(doc1, const MarkdownThemeData.light()),
        );
        expect(buildCounts, isEmpty);
        for (final String id in allIds) {
          expect(
            observers[id]!.currentSpan.startLine,
            equals(initialStartLines[id]! + 3),
            reason: 'Step 1 shifted startLine for $id',
          );
        }

        // Step 2: Rebalance blank line inside BlockQuoteNode preserving outer
        // byte and line length -> 0 builder rebuilds and exact -1 line shifts
        // on nested code, diagram, and math blocks.
        final String source2 = source1.replaceFirst(
          quoteOriginal,
          quoteRebalanced,
        );
        final MarkdownDocument doc2 = reconcileBlockIds(
          doc1,
          engine.parse(source2),
        );
        await tester.pumpWidget(
          buildHost(doc2, const MarkdownThemeData.light()),
        );
        expect(buildCounts, isEmpty);
        expect(
          observers['code:qcode']!.currentSpan.startLine,
          equals(initialStartLines['code:qcode']! + 2),
        );
        expect(
          observers['diagram:digraph Q {}']!.currentSpan.startLine,
          equals(initialStartLines['diagram:digraph Q {}']! + 2),
        );
        expect(
          observers['mathBlock:qmath']!.currentSpan.startLine,
          equals(initialStartLines['mathBlock:qmath']! + 2),
        );

        // Step 3: Toggle theme light <-> dark 3 times (triggering
        // _clearPerBlockCache() on every toggle) and verify canonical
        // ChildBlockSpanHandle reuse (identical(callbackSpan, _span) in
        // didUpdateWidget) plus live notifications on a subsequent prepend.
        for (int toggle = 0; toggle < 3; toggle++) {
          final MarkdownThemeData nextTheme = toggle.isEven
              ? const MarkdownThemeData.dark()
              : const MarkdownThemeData.light();
          await tester.pumpWidget(buildHost(doc2, nextTheme));
          expect(tester.takeException(), isNull);
          for (final String id in allIds) {
            expect(
              observers[id]!.didUpdateIdentityMismatch,
              isFalse,
              reason:
                  'canonical span listenable mismatch on toggle $toggle for $id',
            );
          }
        }

        final String source3 = 'One more line\n\n$source2';
        final MarkdownDocument doc3 = inc
            .parseIncremental(source3, previousDocument: doc2)
            .document;
        await tester.pumpWidget(
          buildHost(doc3, const MarkdownThemeData.dark()),
        );
        expect(tester.takeException(), isNull);
        expect(
          observers['code:topCode']!.currentSpan.startLine,
          equals(initialStartLines['code:topCode']! + 5),
        );
        expect(
          observers['code:qcode']!.currentSpan.startLine,
          equals(initialStartLines['code:qcode']! + 4),
        );
        expect(
          observers['image:htmlNested.png']!.currentSpan.startLine,
          equals(initialStartLines['image:htmlNested.png']! + 5),
        );
      },
    );

    testWidgets(
      'canonical ChildBlockSpanHandle deduplicates across calls and prunes disappeared nested blocks after frame without disposed-notifier errors',
      (WidgetTester tester) async {
        // Mutation that fails this test: allocate a fresh ChildBlockSpanHandle
        // without deduplicating by childBlockId on RootBlockSpanHandle, or fail
        // to prune/post-frame-dispose disappeared child handles in updateNode.
        const MarkdownEngine engine = MarkdownEngine();
        const String prevSource =
            '- Item 1\n\n'
            '  ```dart\n'
            '  keepMe\n'
            '  ```\n\n'
            '- Item 2\n\n'
            '  ```dart\n'
            '  removeMe\n'
            '  ```\n\n'
            '- Item 3\n';
        const String nextSource =
            '- Item 1\n\n'
            '  ```dart\n'
            '  keepMe\n'
            '  ```\n\n'
            '- Replacement item\n\n'
            '- Item 3\n';

        final MarkdownDocument prevDoc = engine.parse(prevSource);
        final MarkdownDocument nextDoc = reconcileBlockIds(
          prevDoc,
          engine.parse(nextSource),
        );
        final ListNode prevList = prevDoc.blocks.single as ListNode;
        final ListNode nextList = nextDoc.blocks.single as ListNode;
        expect(nextList.blockId, equals(prevList.blockId));

        // Direct RootBlockSpanHandle canonicalization and pruning check.
        final RootBlockSpanHandle root = RootBlockSpanHandle(
          prevList,
          blockIndex: 0,
        );
        addTearDown(root.dispose);
        final CodeBlockNode keep0 = prevList.items[0].children
            .whereType<CodeBlockNode>()
            .single;
        final CodeBlockNode remove0 = prevList.items[1].children
            .whereType<CodeBlockNode>()
            .single;

        final handleKeepA = root.childHandleFor(keep0.blockId, keep0.span);
        final handleKeepB = root.childHandleFor(keep0.blockId, keep0.span);
        expect(identical(handleKeepA, handleKeepB), isTrue);
        expect(
          identical(handleKeepA.listenable, handleKeepB.listenable),
          isTrue,
        );
        expect(root.debugChildHandleCount, 1);

        final handleRemove = root.childHandleFor(remove0.blockId, remove0.span);
        expect(root.debugChildHandleCount, 2);
        final ValueListenable<SourceSpan> keepListenable =
            handleKeepA.listenable;
        final ValueListenable<SourceSpan> removeListenable =
            handleRemove.listenable;
        expect(keepListenable.value, equals(keep0.span));
        expect(removeListenable.value, equals(remove0.span));

        root.updateNode(nextList);
        expect(root.debugChildHandleCount, 1);

        // Widget tree check: removing a nested block inside a preserved
        // container disposes its listener cleanly on unmount with 0 errors.
        final Map<String, _LateSpanObserverState> observers =
            <String, _LateSpanObserverState>{};
        final MarkdownBuilderDelegates delegates = MarkdownBuilderDelegates(
          buildersReadPositionsLate: true,
          codeBlockBuilder: (BuildContext ctx, CodeBlockNode node) {
            final String id = node.literal.trim();
            return _LateSpanObserver(
              key: ValueKey<String>('prune-$id'),
              id: id,
              callbackSpan: MarkdownBlockScope.spanOf(ctx),
              onAttach: (_LateSpanObserverState st) => observers[id] = st,
            );
          },
        );

        await tester.pumpWidget(
          MaterialApp(
            home: Scaffold(
              body: MarkdownView.document(
                document: prevDoc,
                delegates: delegates,
              ),
            ),
          ),
        );
        expect(observers.containsKey('keepMe'), isTrue);
        expect(observers.containsKey('removeMe'), isTrue);
        expect(observers['keepMe']!.currentSpan.startLine, 3);

        await tester.pumpWidget(
          MaterialApp(
            home: Scaffold(
              body: MarkdownView.document(
                document: nextDoc,
                delegates: delegates,
              ),
            ),
          ),
        );
        await tester.pump();
        expect(tester.takeException(), isNull);
        expect(find.text('Replacement item'), findsOneWidget);

        // Prepending lines still notifies surviving nested observer cleanly.
        final MarkdownDocument shiftedDoc = reconcileBlockIds(
          nextDoc,
          engine.parse('Lead\n\n$nextSource'),
        );
        await tester.pumpWidget(
          MaterialApp(
            home: Scaffold(
              body: MarkdownView.document(
                document: shiftedDoc,
                delegates: delegates,
              ),
            ),
          ),
        );
        await tester.pump();
        expect(tester.takeException(), isNull);
        expect(observers['keepMe']!.currentSpan.startLine, 5);
      },
    );

    testWidgets(
      'Step 4: default-path lazy maybeSpanOf ignores inner ValueKey<String> in standard views and _StreamingBlockSlot, and scrollable: false streaming preserves cached blocks across stream.finish()',
      (WidgetTester tester) async {
        // Mutations that fail this test:
        // 1. Check _StreamingBlockSlot's own widget.key only when lastBlockKey == null
        //    (inner 'details-...' / 'code-...' keys shadow blockId).
        // 2. Replace _streamActiveNotifier instead of flipping its value on
        //    stream.finish() (invalidates _NonScrollingPayloadHostState cache
        //    or leaves unclosed Mermaid stuck in preview).
        const MarkdownEngine engine = MarkdownEngine();
        const String defaultPathSource =
            'Lead\n\n'
            '```dart\n'
            'final a = 1;\n'
            '```\n\n'
            '<details><summary>Summary title</summary>\n\n'
            'Hidden body\n\n'
            '</details>\n';
        final MarkdownDocument defaultDoc = engine.parse(defaultPathSource);

        await tester.pumpWidget(
          MaterialApp(
            home: Scaffold(
              body: SizedBox(
                width: 600.0,
                height: 600.0,
                child: MarkdownView.document(document: defaultDoc),
              ),
            ),
          ),
        );

        // Zero MarkdownBlockScope InheritedWidgets on the default path.
        expect(find.byType(MarkdownBlockScope), findsNothing);

        final BuildContext codeCopyCtx = tester.element(find.text('Copy'));
        final ValueListenable<SourceSpan>? codeSpan =
            MarkdownBlockScope.maybeSpanOf(codeCopyCtx);
        expect(codeSpan, isNotNull);
        expect(codeSpan!.value, equals(defaultDoc.blocks[1].span));

        final BuildContext detailsSummaryCtx = tester.element(
          find.text('Summary title'),
        );
        final ValueListenable<SourceSpan>? detailsSpan =
            MarkdownBlockScope.maybeSpanOf(detailsSummaryCtx);
        expect(detailsSpan, isNotNull);
        expect(detailsSpan!.value, equals(defaultDoc.blocks[2].span));

        // Verify _StreamingBlockSlot resolves its own ValueKey<String>(blockId)
        // unconditionally even when an inner _MarkdownDetailsBlock carries
        // ValueKey<String>('details-...').
        final StreamingMarkdownController slotStream =
            StreamingMarkdownController();
        addTearDown(slotStream.dispose);
        slotStream.append(
          'Settled\n\n<details><summary>Stream summary</summary>\n\nBody\n\n</details>\n',
        );
        await tester.pumpWidget(
          MaterialApp(
            home: Scaffold(
              body: SizedBox(
                width: 600.0,
                height: 600.0,
                child: MarkdownView.streaming(controller: slotStream),
              ),
            ),
          ),
        );
        expect(find.byType(MarkdownBlockScope), findsNothing);
        final BuildContext streamDetailsCtx = tester.element(
          find.text('Stream summary'),
        );
        final ValueListenable<SourceSpan>? streamDetailsSpan =
            MarkdownBlockScope.maybeSpanOf(streamDetailsCtx);
        expect(streamDetailsSpan, isNotNull);
        expect(
          streamDetailsSpan!.value,
          equals(slotStream.currentDocument.blocks[1].span),
        );

        // Verify scrollable: false MarkdownView.streaming preserves cached
        // codeBlockBuilder subtrees across stream.finish().
        final StreamingMarkdownController nonScrollStream =
            StreamingMarkdownController();
        addTearDown(nonScrollStream.dispose);
        int codeCalls = 0;
        final MarkdownBuilderDelegates lateDelegates = MarkdownBuilderDelegates(
          buildersReadPositionsLate: true,
          codeBlockBuilder: (BuildContext ctx, CodeBlockNode node) {
            codeCalls++;
            return Text('cached:${node.literal.trim()}');
          },
        );
        nonScrollStream.append('Lead\n\n```dart\nx\n```\n\nTail');
        await tester.pumpWidget(
          MaterialApp(
            home: Scaffold(
              body: SingleChildScrollView(
                child: MarkdownView.streaming(
                  controller: nonScrollStream,
                  scrollable: false,
                  delegates: lateDelegates,
                ),
              ),
            ),
          ),
        );
        expect(codeCalls, 1);
        expect(find.text('cached:x'), findsOneWidget);

        codeCalls = 0;
        nonScrollStream.finish();
        await tester.pump();
        expect(codeCalls, 0);
        expect(find.text('cached:x'), findsOneWidget);

        // Verify scrollable: false invalid unclosed Mermaid fence falls back on
        // stream.finish().
        final StreamingMarkdownController mermaidStream =
            StreamingMarkdownController();
        addTearDown(mermaidStream.dispose);
        mermaidStream.append('```mermaid\ninvalid_diagram_type\n  X --> ');
        await tester.pumpWidget(
          MaterialApp(
            home: Scaffold(
              body: SingleChildScrollView(
                child: MarkdownView.streaming(
                  controller: mermaidStream,
                  scrollable: false,
                ),
              ),
            ),
          ),
        );
        expect(find.text('Mermaid diagram preview'), findsOneWidget);
        expect(find.text('Copy'), findsNothing);

        mermaidStream.finish();
        await tester.pumpAndSettle();
        expect(find.text('Mermaid diagram preview'), findsNothing);
        expect(find.text('mermaid'), findsOneWidget);
        expect(find.text('Copy'), findsOneWidget);
      },
    );
  });

  group('Test 4: BuiltInMermaidDiagram parser-owned closure, standalone sliver cache & nested streaming fences', () {
    testWidgets(
      'standalone SliverMarkdownDocument rebuilds Mermaid on fence closure with identical literal (parseIncremental & reconcileBlockIds) and preserves cached blocks when streamingNormalizedSource becomes null',
      (WidgetTester tester) async {
        // Mutations that fail this test:
        // 1. Omit `isFenceClosed` from `CodeBlockNode._computeContentHash` or
        //    `_blockFieldsContentEqual` (identical literal stays cached in
        //    preview instead of compiling to VectorGraphic).
        // 2. Recreate or null out `_widgetStreamActiveNotifier` when
        //    `streamingNormalizedSource` transitions non-null -> null
        //    (`_blockCacheContext != renderContext` clears `_cachedBlockNodes`,
        //    making `codeCalls == 1`).
        // 3. Omit setting `_widgetStreamActiveNotifier!.value = false` when
        //    `streamingNormalizedSource` becomes `null` (same-prevDoc unclosed
        //    Mermaid stays stuck on `'Mermaid diagram preview'`).
        const MarkdownEngine engine = MarkdownEngine();
        const IncrementalMarkdownParser inc = IncrementalMarkdownParser();

        // Part A: identical literal `'flowchart TD\n  A --> B\n'` before and
        // after closing the fence via both parseIncremental and reconcileBlockIds.
        const String prevSource =
            'Lead\n\n```mermaid\nflowchart TD\n  A --> B\n';
        const String closedSameLiteralSource =
            'Lead\n\n```mermaid\nflowchart TD\n  A --> B\n```\n';
        const String closedShiftedSameLiteralSource =
            'Lead\n\n```txt\nhello\n```\n\n```mermaid\nflowchart TD\n  A --> B\n```\n';

        final MarkdownDocument prevDoc = engine.parse(prevSource);
        final CodeBlockNode prevMermaid = prevDoc.blocks[1] as CodeBlockNode;
        expect(prevMermaid.isFenceClosed, isFalse);

        final MarkdownDocument incClosedDoc = inc
            .parseIncremental(
              closedSameLiteralSource,
              previousDocument: prevDoc,
            )
            .document;
        final CodeBlockNode incMermaid =
            incClosedDoc.blocks[1] as CodeBlockNode;
        expect(incMermaid.literal, equals(prevMermaid.literal));
        expect(incMermaid.isFenceClosed, isTrue);
        expect(
          identical(incMermaid.contentIdentity, prevMermaid.contentIdentity),
          isFalse,
        );

        final MarkdownDocument recClosedSamePos = reconcileBlockIds(
          prevDoc,
          engine.parse(closedSameLiteralSource),
        );
        final CodeBlockNode recSamePosMermaid =
            recClosedSamePos.blocks[1] as CodeBlockNode;
        expect(recSamePosMermaid.literal, equals(prevMermaid.literal));
        expect(recSamePosMermaid.isFenceClosed, isTrue);
        expect(
          identical(
            recSamePosMermaid.contentIdentity,
            prevMermaid.contentIdentity,
          ),
          isFalse,
        );

        final MarkdownDocument recShiftedClosed = reconcileBlockIds(
          prevDoc,
          engine.parse(closedShiftedSameLiteralSource),
        );
        final CodeBlockNode recShiftedMermaid =
            recShiftedClosed.blocks[2] as CodeBlockNode;
        expect(recShiftedMermaid.literal, equals(prevMermaid.literal));
        expect(recShiftedMermaid.isFenceClosed, isTrue);
        expect(
          identical(
            recShiftedMermaid.contentIdentity,
            prevMermaid.contentIdentity,
          ),
          isFalse,
        );

        await tester.pumpWidget(
          MaterialApp(
            home: Scaffold(
              body: SizedBox(
                width: 800.0,
                height: 600.0,
                child: CustomScrollView(
                  slivers: <Widget>[
                    SliverMarkdownDocument(
                      document: prevDoc,
                      streamingNormalizedSource: prevSource,
                    ),
                  ],
                ),
              ),
            ),
          ),
        );
        await tester.pump();

        expect(find.byType(MarkdownBlockScope), findsNothing);
        expect(find.text('Mermaid diagram preview'), findsOneWidget);
        expect(find.byType(VectorGraphic), findsNothing);

        await tester.pumpWidget(
          MaterialApp(
            home: Scaffold(
              body: SizedBox(
                width: 800.0,
                height: 600.0,
                child: CustomScrollView(
                  slivers: <Widget>[
                    SliverMarkdownDocument(
                      document: recShiftedClosed,
                      streamingNormalizedSource: closedShiftedSameLiteralSource,
                    ),
                  ],
                ),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();

        expect(find.text('Mermaid diagram preview'), findsNothing);
        expect(find.byType(VectorGraphic), findsOneWidget);

        // Part B: standalone SliverMarkdownDocument preserves cached settled
        // codeBlockBuilder blocks when streamingNormalizedSource goes
        // non-null -> null, while unclosed Mermaid completes.
        tester.view.physicalSize = const Size(800.0, 2400.0);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.reset);

        final StreamingMarkdownController stream =
            StreamingMarkdownController();
        addTearDown(stream.dispose);
        int codeCalls = 0;
        final MarkdownBuilderDelegates lateDelegates = MarkdownBuilderDelegates(
          buildersReadPositionsLate: true,
          codeBlockBuilder: (BuildContext ctx, CodeBlockNode node) {
            codeCalls++;
            return Text('settled-code:${node.literal.trim()}');
          },
        );
        stream.append(
          'Lead\n\n```dart\nx\n```\n\n```mermaid\nflowchart TD\n  A --> B\n',
        );
        await tester.pumpWidget(
          MaterialApp(
            home: Scaffold(
              body: SizedBox(
                width: 800.0,
                height: 600.0,
                child: CustomScrollView(
                  slivers: <Widget>[
                    SliverMarkdownDocument(
                      key: const ValueKey<String>('standalone-sliver-cache'),
                      document: stream.currentDocument,
                      streamingNormalizedSource: stream.currentDocument.source,
                      delegates: lateDelegates,
                    ),
                  ],
                ),
              ),
            ),
          ),
        );
        await tester.pump();
        expect(codeCalls, 1);
        expect(find.text('settled-code:x'), findsOneWidget);
        expect(find.text('Mermaid diagram preview'), findsOneWidget);

        codeCalls = 0;
        stream.finish();
        await tester.pumpWidget(
          MaterialApp(
            home: Scaffold(
              body: SizedBox(
                width: 800.0,
                height: 600.0,
                child: CustomScrollView(
                  slivers: <Widget>[
                    SliverMarkdownDocument(
                      key: const ValueKey<String>('standalone-sliver-cache'),
                      document: stream.currentDocument,
                      streamingNormalizedSource: null,
                      delegates: lateDelegates,
                    ),
                  ],
                ),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();
        expect(codeCalls, 0);
        expect(find.text('Mermaid diagram preview'), findsNothing);
        expect(find.byType(VectorGraphic), findsOneWidget);

        // Part C: pumping the identical unclosed doc with
        // streamingNormalizedSource: null keeps State<BuiltInMermaidDiagram>
        // identical and transitions via _widgetStreamActiveNotifier to Copy.
        const String invalidOpenSrc =
            'Lead\n\n```mermaid\ninvalid_diagram_type\n  X --> ';
        final MarkdownDocument invalidOpenDoc = engine.parse(invalidOpenSrc);
        await tester.pumpWidget(
          MaterialApp(
            home: Scaffold(
              body: SizedBox(
                width: 800.0,
                height: 600.0,
                child: CustomScrollView(
                  slivers: <Widget>[
                    SliverMarkdownDocument(
                      key: const ValueKey<String>(
                        'standalone-sliver-identical',
                      ),
                      document: invalidOpenDoc,
                      streamingNormalizedSource: invalidOpenSrc,
                    ),
                  ],
                ),
              ),
            ),
          ),
        );
        await tester.pump();
        expect(find.text('Mermaid diagram preview'), findsOneWidget);
        expect(find.text('Copy'), findsNothing);
        final State<BuiltInMermaidDiagram> invalidStateBefore = tester.state(
          find.byType(BuiltInMermaidDiagram),
        );

        await tester.pumpWidget(
          MaterialApp(
            home: Scaffold(
              body: SizedBox(
                width: 800.0,
                height: 600.0,
                child: CustomScrollView(
                  slivers: <Widget>[
                    SliverMarkdownDocument(
                      key: const ValueKey<String>(
                        'standalone-sliver-identical',
                      ),
                      document: invalidOpenDoc,
                      streamingNormalizedSource: null,
                    ),
                  ],
                ),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();
        final State<BuiltInMermaidDiagram> invalidStateAfter = tester.state(
          find.byType(BuiltInMermaidDiagram),
        );
        expect(identical(invalidStateAfter, invalidStateBefore), isTrue);
        expect(find.text('Mermaid diagram preview'), findsNothing);
        expect(find.text('Copy'), findsOneWidget);
      },
    );

    testWidgets(
      'non-streaming MarkdownView with built-in Mermaid mounts 0 MarkdownBlockScopes and reuses BuiltInMermaidDiagram across top prepends',
      (WidgetTester tester) async {
        // Mutation that fails this test: pass a non-null streamActiveListenable
        // on non-streaming views or fail to reuse BuiltInMermaidDiagram across
        // top prepends.
        const MarkdownEngine engine = MarkdownEngine();
        const IncrementalMarkdownParser inc = IncrementalMarkdownParser();
        const String source0 =
            '# Doc\n\n```mermaid\nflowchart TD\n  A --> B\n```\n';
        final MarkdownDocument doc0 = engine.parse(source0);

        await tester.pumpWidget(
          MaterialApp(
            home: Scaffold(
              body: SizedBox(
                width: 800.0,
                height: 600.0,
                child: MarkdownView.document(document: doc0),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();

        expect(find.byType(MarkdownBlockScope), findsNothing);
        expect(find.byType(VectorGraphic), findsOneWidget);
        final BuiltInMermaidDiagram diagramBefore = tester.widget(
          find.byType(BuiltInMermaidDiagram),
        );

        final MarkdownDocument doc1 = inc
            .parseIncremental('Lead\n\n$source0', previousDocument: doc0)
            .document;
        await tester.pumpWidget(
          MaterialApp(
            home: Scaffold(
              body: SizedBox(
                width: 800.0,
                height: 600.0,
                child: MarkdownView.document(document: doc1),
              ),
            ),
          ),
        );
        await tester.pump();

        expect(find.byType(MarkdownBlockScope), findsNothing);
        final BuiltInMermaidDiagram diagramAfter = tester.widget(
          find.byType(BuiltInMermaidDiagram),
        );
        expect(identical(diagramAfter, diagramBefore), isTrue);
      },
    );

    for (final bool scrollable in <bool>[true, false]) {
      testWidgets(
        'multi-chunk nested Mermaid into _StreamingBlockSlot stays in preview across 1-byte chunks with 0 MarkdownBlockScopes and resolves on fence close or stream.finish() (scrollable: $scrollable)',
        (WidgetTester tester) async {
          // Mutations that fail this test:
          // 1. Ignore `node.isFenceClosed` or `streamActiveListenable` in
          //    `_buildDefaultCodeBlock` / `_BuiltInMermaidDiagramState`.
          // 2. Flip `isFenceClosed` to true on `' '` / `'>'` intermediate
          //    1-byte chunks before `' ```\n'`.
          final StreamingMarkdownController stream1 =
              StreamingMarkdownController();
          addTearDown(stream1.dispose);

          await tester.pumpWidget(
            MaterialApp(
              home: Scaffold(
                body: SizedBox(
                  width: 800.0,
                  height: 600.0,
                  child: scrollable
                      ? MarkdownView.streaming(controller: stream1)
                      : SingleChildScrollView(
                          child: MarkdownView.streaming(
                            controller: stream1,
                            scrollable: false,
                          ),
                        ),
                ),
              ),
            ),
          );

          // Chunk 1 mounts the BlockQuoteNode slot before any Mermaid fence exists.
          stream1.append('> Lead\n');
          await tester.pump();

          // Chunk 2 appends an unclosed Mermaid fence inside that mounted slot.
          stream1.append('>\n> ```mermaid\n> invalid_diagram_type\n>   X --> ');
          await tester.pump();
          expect(find.byType(MarkdownBlockScope), findsNothing);
          expect(find.text('Mermaid diagram preview'), findsOneWidget);
          expect(find.text('Copy'), findsNothing);

          // 1-byte chunks leading into closing fence must not flash error card.
          for (final String step in <String>['\n', ' ', '>']) {
            stream1.append(step);
            await tester.pump();
            expect(find.text('Mermaid diagram preview'), findsOneWidget);
            expect(find.text('Copy'), findsNothing);
          }

          // Closing fence resolves the invalid Mermaid to its fallback card.
          stream1.append(' ```\n');
          await tester.pumpAndSettle();
          expect(find.text('Mermaid diagram preview'), findsNothing);
          expect(find.text('Copy'), findsOneWidget);

          // Verify stream.finish() resolves an unclosed nested Mermaid block.
          final StreamingMarkdownController stream2 =
              StreamingMarkdownController();
          addTearDown(stream2.dispose);
          stream2.append(
            'Settled\n\n> ```mermaid\n> invalid_diagram_type\n>   X --> ',
          );

          await tester.pumpWidget(
            MaterialApp(
              home: Scaffold(
                body: SizedBox(
                  width: 800.0,
                  height: 600.0,
                  child: scrollable
                      ? MarkdownView.streaming(controller: stream2)
                      : SingleChildScrollView(
                          child: MarkdownView.streaming(
                            controller: stream2,
                            scrollable: false,
                          ),
                        ),
                ),
              ),
            ),
          );
          await tester.pump();
          expect(find.text('Mermaid diagram preview'), findsOneWidget);
          expect(find.text('Copy'), findsNothing);

          stream2.finish();
          await tester.pumpAndSettle();
          expect(find.text('Mermaid diagram preview'), findsNothing);
          expect(find.text('mermaid'), findsOneWidget);
          expect(find.text('Copy'), findsOneWidget);
        },
      );
    }

    testWidgets(
      'nested unclosed Mermaid across list, alert, open/closed details, and footnote finishes on stream.finish() while settled closed Mermaid keeps State',
      (WidgetTester tester) async {
        // Mutations that fail this test:
        // 1. Fail to subscribe `_BuiltInMermaidDiagramState` to
        //    `streamActiveListenable` when `!node.isFenceClosed` (settled
        //    containers stay stuck on preview after `stream.finish()`).
        // 2. Reuse a cached `_StreamingBlockSlot` without checking
        //    `identical(existingSlot.blockListenable, resolvedListenable)` on
        //    an in-place `MarkdownView.streaming` controller swap (`stream` ->
        //    `fnStream`), leaving stale blocks from the disposed stream.
        tester.view.physicalSize = const Size(800.0, 2400.0);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.reset);

        final StreamingMarkdownController stream =
            StreamingMarkdownController();
        addTearDown(stream.dispose);

        await tester.pumpWidget(
          MaterialApp(
            home: Scaffold(
              body: SizedBox(
                width: 800.0,
                height: 2400.0,
                child: MarkdownView.streaming(
                  controller: stream,
                  cacheExtent: 10000.0,
                ),
              ),
            ),
          ),
        );

        // Settled valid closed Mermaid block first (followed by a lead
        // paragraph so block 0 settles before the next chunk arrives).
        stream.append(
          '```mermaid\nflowchart TD\n  S1 --> S2\n```\n\n'
          'Lead paragraph.\n\n',
        );
        await tester.pumpAndSettle();
        expect(stream.settledPrefixBlockCount, 1);
        expect(find.byType(VectorGraphic), findsOneWidget);
        final State<BuiltInMermaidDiagram> settledMermaidState = tester.state(
          find.byType(BuiltInMermaidDiagram),
        );

        // Nested unclosed Mermaid blocks across list, alert, <details open>,
        // and closed <details> (inside > so </details> is not swallowed).
        stream.append(
          '- list item\n\n  ```mermaid\n  invalid_diagram_type\n  L1 --> \n\n'
          'After list.\n\n'
          '> [!NOTE]\n> ```mermaid\n> invalid_diagram_type\n> A1 --> \n\n'
          '<details open>\n<summary>Open details</summary>\n\n'
          '> ```mermaid\n> invalid_diagram_type\n> D1 --> \n\n'
          '</details>\n\n'
          '<details>\n<summary>Closed details</summary>\n\n'
          '> ```mermaid\n> invalid_diagram_type\n> D2 --> \n\n'
          '</details>\n',
        );
        await tester.pump();

        // Visible unclosed blocks (list, alert, open details) show preview.
        expect(find.text('Mermaid diagram preview'), findsNWidgets(3));
        expect(find.text('Copy'), findsNothing);

        stream.finish();
        await tester.pumpAndSettle();

        expect(find.text('Mermaid diagram preview'), findsNothing);
        expect(find.text('Copy'), findsNWidgets(3));
        expect(find.byType(VectorGraphic), findsOneWidget);
        expect(
          identical(
            tester.state<State<BuiltInMermaidDiagram>>(
              find.byType(BuiltInMermaidDiagram).first,
            ),
            settledMermaidState,
          ),
          isTrue,
        );

        // Expand the initially-closed <details> after finish(): its unclosed
        // Mermaid must render its fallback Copy card rather than preview.
        await tester.tap(find.text('Closed details'));
        await tester.pumpAndSettle();
        expect(find.text('Mermaid diagram preview'), findsNothing);
        expect(find.text('Copy'), findsNWidgets(4));

        // Cited footnote definition with nested unclosed Mermaid alongside a
        // closed Mermaid block, settled (a paragraph follows it) although the
        // stream holds a footnote definition.
        final StreamingMarkdownController fnStream =
            StreamingMarkdownController();
        addTearDown(fnStream.dispose);
        fnStream.append(
          'See note[^fn1].\n\n'
          '```mermaid\nflowchart TD\n  P1 --> P2\n```\n\n'
          'After the diagram.\n\n'
          '[^fn1]:\n    ```mermaid\n    invalid_diagram_type\n    F1 --> \n',
        );
        expect(fnStream.settledPrefixBlockCount, 2);
        await tester.pumpWidget(
          MaterialApp(
            home: Scaffold(
              body: SizedBox(
                width: 800.0,
                height: 1200.0,
                child: MarkdownView.streaming(
                  controller: fnStream,
                  cacheExtent: 10000.0,
                ),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();
        expect(find.byType(VectorGraphic), findsOneWidget);
        expect(find.text('Mermaid diagram preview'), findsOneWidget);
        expect(find.text('Copy'), findsNothing);
        final State<BuiltInMermaidDiagram> fnClosedState = tester.state(
          find.byType(BuiltInMermaidDiagram).first,
        );

        fnStream.finish();
        await tester.pumpAndSettle();
        expect(find.text('Mermaid diagram preview'), findsNothing);
        expect(find.byType(VectorGraphic), findsOneWidget);
        expect(find.text('Copy'), findsOneWidget);
        expect(
          identical(
            tester.state<State<BuiltInMermaidDiagram>>(
              find.byType(BuiltInMermaidDiagram).first,
            ),
            fnClosedState,
          ),
          isTrue,
        );
      },
    );

    testWidgets(
      'MarkdownView switching from .streaming with unclosed Mermaid to static MarkdownView disposes cleanly without FlutterError',
      (WidgetTester tester) async {
        // Mutation that fails this test: synchronously dispose or leak
        // `_MarkdownViewState._streamActiveNotifier` in `didUpdateWidget` when
        // `streamingController` becomes `null`.
        tester.view.physicalSize = const Size(800.0, 2400.0);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.reset);

        final StreamingMarkdownController stream =
            StreamingMarkdownController();
        addTearDown(stream.dispose);
        stream.append('```mermaid\ninvalid_diagram_type\n  X --> ');

        await tester.pumpWidget(
          MaterialApp(
            home: Scaffold(
              body: SizedBox(
                width: 600.0,
                height: 400.0,
                child: MarkdownView.streaming(
                  key: const ValueKey<String>('mode-switch-view'),
                  controller: stream,
                ),
              ),
            ),
          ),
        );
        await tester.pump();
        expect(find.text('Mermaid diagram preview'), findsOneWidget);

        await tester.pumpWidget(
          const MaterialApp(
            home: Scaffold(
              body: SizedBox(
                width: 600.0,
                height: 400.0,
                child: MarkdownView(
                  '# Static',
                  key: ValueKey<String>('mode-switch-view'),
                ),
              ),
            ),
          ),
        );
        await tester.pump();
        expect(find.text('Static'), findsOneWidget);
        expect(tester.takeException(), isNull);

        await tester.pumpWidget(const SizedBox.shrink());
        await tester.pump();
        expect(tester.takeException(), isNull);
      },
    );

    testWidgets(
      'same-frame retired ChildBlockSpanHandle revival across synchronous stream updates preserves listenable identity and delivers shifted spans',
      (WidgetTester tester) async {
        // Mutation that fails this test: ignore `_retiredChildrenById` in
        // `RootBlockSpanHandle.updateNode` / `childHandleFor` (transiently
        // removed child handle is disposed post-frame, throwing FlutterError).
        tester.view.physicalSize = const Size(800.0, 2400.0);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.reset);

        final StreamingMarkdownController stream =
            StreamingMarkdownController();
        addTearDown(stream.dispose);

        _LateSpanObserverState? observer;
        final MarkdownBuilderDelegates delegates = MarkdownBuilderDelegates(
          buildersReadPositionsLate: true,
          mathInlineBuilder:
              (
                BuildContext ctx,
                MathInlineNode node,
                TextStyle style,
                GestureRecognizer? linkRecognizer,
              ) {
                final ValueListenable<SourceSpan> span =
                    MarkdownBlockScope.spanOf(ctx);
                return WidgetSpan(
                  alignment: PlaceholderAlignment.baseline,
                  baseline: TextBaseline.alphabetic,
                  child: _LateSpanObserver(
                    key: ValueKey<String>('revived-math-${node.latex}'),
                    id: node.latex,
                    callbackSpan: span,
                    onAttach: (_LateSpanObserverState state) {
                      observer = state;
                    },
                  ),
                );
              },
        );

        await tester.pumpWidget(
          MaterialApp(
            home: Scaffold(
              body: SizedBox(
                width: 600.0,
                height: 400.0,
                child: MarkdownView.streaming(
                  controller: stream,
                  delegates: delegates,
                ),
              ),
            ),
          ),
        );

        // Start with no settled prefix so outer BlockQuoteNode is 'b-1' and
        // nested paragraph containing `$x=1$` is 'b-3'.
        stream.append('> Keep lead\n>\n> [foo]: /url\n> "unclosed \$x=1\$');
        await tester.pump();

        expect(observer, isNotNull);
        final BlockQuoteNode bq0 =
            stream.currentDocument.blocks.single as BlockQuoteNode;
        final ParagraphNode child0 = bq0.children[1] as ParagraphNode;
        expect(bq0.blockId, equals('b-1'));
        expect(child0.blockId, equals('b-3'));
        expect(observer!.currentSpan, equals(child0.span));
        final int initialStartLine = child0.span.startLine;

        // Within one tick before vsync: `append('"')` completes `[foo]: /url`
        // with title, transiently removing 'b-3' synchronously inside
        // `_StreamingBlockSlotState._onBlockChanged` -> `updateNode`; then
        // `append(' trailing\n')` restores 'b-3' before vsync.
        stream.append('"');
        expect(
          (stream.currentDocument.blocks.single as BlockQuoteNode)
              .children
              .length,
          1,
        );
        stream.append(' trailing\n');
        expect(
          (stream.currentDocument.blocks.single as BlockQuoteNode)
              .children
              .length,
          2,
        );
        await tester.pump();
        expect(tester.takeException(), isNull);
        expect(observer!.didUpdateIdentityMismatch, isFalse);

        // Shift 'b-3' down by 1 line while keeping 'b-1' and 'b-3' IDs.
        stream.replaceText(
          '> Keep lead\n> Extra line\n>\n> [foo]: /url\n> "unclosed \$x=1\$" trailing\n',
        );
        await tester.pump();

        final BlockQuoteNode bqShifted =
            stream.currentDocument.blocks.single as BlockQuoteNode;
        final ParagraphNode childShifted =
            bqShifted.children[1] as ParagraphNode;
        expect(bqShifted.blockId, equals('b-1'));
        expect(childShifted.blockId, equals('b-3'));
        expect(childShifted.span.startLine, equals(initialStartLine + 1));
        expect(observer!.currentSpan, equals(childShifted.span));
        expect(observer!.didUpdateIdentityMismatch, isFalse);
        expect(tester.takeException(), isNull);

        await tester.pumpWidget(const SizedBox.shrink());
        await tester.pump();
        expect(tester.takeException(), isNull);
      },
    );

    testWidgets(
      'same-frame retired RootBlockSpanHandle revival across two didUpdateWidget calls within one frame (multi-block and 1-block [b-0] -> [] -> [b-0])',
      (WidgetTester tester) async {
        // Mutations that fail this test:
        // 1. Ignore `_retiredSpanHandles` in `reconcileCachedBlocksAndSpanHandles`
        //    (original handle disposed post-frame while observer is still mounted).
        // 2. Omit `retiredSpanHandles.isNotEmpty` from early-exit guard in
        //    `reconcileCachedBlocksAndSpanHandles` (1-block `[b-0] -> [] -> [b-0]`
        //    fails to revive `'b-0'`).
        const MarkdownEngine engine = MarkdownEngine();

        // Sub-case A: [b-0, b-1] -> [b-0] -> [b-0, b-1] across two buildScope
        // passes in a single frame.
        final MarkdownDocument docFull = engine.parse(
          'Lead\n\n```dart\nkeep\n```\n',
        );
        final MarkdownDocument docTrimmed = reconcileBlockIds(
          docFull,
          engine.parse('Lead\n'),
        );
        final MarkdownDocument docRestored = reconcileBlockIds(
          docFull,
          engine.parse('Lead\n\n```dart\nkeep\n```\n'),
        );
        final MarkdownDocument docShifted = reconcileBlockIds(
          docFull,
          engine.parse('Lead\n\nInserted\n\n```dart\nkeep\n```\n'),
        );
        expect(
          docRestored.blocks[1].blockId,
          equals(docFull.blocks[1].blockId),
        );
        expect(docShifted.blocks[2].blockId, equals(docFull.blocks[1].blockId));

        final GlobalKey<_SliverDocHostState> hostKeyA =
            GlobalKey<_SliverDocHostState>();
        _LateSpanObserverState? observerA;
        ValueListenable<SourceSpan>? lastSpanA;
        final MarkdownBuilderDelegates delegatesA = MarkdownBuilderDelegates(
          buildersReadPositionsLate: true,
          codeBlockBuilder: (BuildContext ctx, CodeBlockNode node) {
            final ValueListenable<SourceSpan> span = MarkdownBlockScope.spanOf(
              ctx,
            );
            lastSpanA = span;
            return _LateSpanObserver(
              key: ValueKey<String>('root-revive-${node.blockId}'),
              id: node.blockId,
              callbackSpan: span,
              onAttach: (_LateSpanObserverState state) {
                observerA = state;
              },
            );
          },
        );

        await tester.pumpWidget(
          MaterialApp(
            home: Scaffold(
              body: SizedBox(
                width: 600.0,
                height: 400.0,
                child: _SliverDocHost(
                  key: hostKeyA,
                  initialDocument: docFull,
                  delegates: delegatesA,
                ),
              ),
            ),
          ),
        );
        expect(observerA, isNotNull);
        expect(observerA!.currentSpan.startLine, 3);
        final ValueListenable<SourceSpan> initialSpanA = lastSpanA!;

        // Two distinct didUpdateWidget calls within one frame before vsync.
        hostKeyA.currentState!.setDocument(docTrimmed);
        tester.binding.buildOwner!.buildScope(tester.binding.rootElement!);
        hostKeyA.currentState!.setDocument(docRestored);
        await tester.pump();
        expect(tester.takeException(), isNull);
        expect(identical(lastSpanA, initialSpanA), isTrue);
        expect(observerA!.didUpdateIdentityMismatch, isFalse);

        // Shift the revived block down and verify live span updates on the
        // identical revived handle.
        hostKeyA.currentState!.setDocument(docShifted);
        await tester.pump();
        expect(identical(lastSpanA, initialSpanA), isTrue);
        expect(observerA!.didUpdateIdentityMismatch, isFalse);
        expect(observerA!.currentSpan.startLine, 5);
        expect(tester.takeException(), isNull);

        await tester.pumpWidget(const SizedBox.shrink());
        await tester.pump();
        expect(tester.takeException(), isNull);

        // Sub-case B: 1-block [b-0] -> [] -> [b-0] across two buildScope
        // passes in a single frame.
        final MarkdownDocument singleDoc = engine.parse('```dart\nonly\n```\n');
        final MarkdownDocument emptyDoc = engine.parse('');
        final MarkdownDocument singleShifted = reconcileBlockIds(
          singleDoc,
          engine.parse('Top\n\n```dart\nonly\n```\n'),
        );
        expect(
          singleShifted.blocks[1].blockId,
          equals(singleDoc.blocks[0].blockId),
        );

        final GlobalKey<_SliverDocHostState> hostKeyB =
            GlobalKey<_SliverDocHostState>();
        _LateSpanObserverState? observerB;
        ValueListenable<SourceSpan>? lastSpanB;
        final MarkdownBuilderDelegates delegatesB = MarkdownBuilderDelegates(
          buildersReadPositionsLate: true,
          codeBlockBuilder: (BuildContext ctx, CodeBlockNode node) {
            final ValueListenable<SourceSpan> span = MarkdownBlockScope.spanOf(
              ctx,
            );
            lastSpanB = span;
            return _LateSpanObserver(
              key: ValueKey<String>('single-revive-${node.blockId}'),
              id: node.blockId,
              callbackSpan: span,
              onAttach: (_LateSpanObserverState state) {
                observerB = state;
              },
            );
          },
        );

        await tester.pumpWidget(
          MaterialApp(
            home: Scaffold(
              body: SizedBox(
                width: 600.0,
                height: 400.0,
                child: _SliverDocHost(
                  key: hostKeyB,
                  initialDocument: singleDoc,
                  delegates: delegatesB,
                ),
              ),
            ),
          ),
        );
        expect(observerB, isNotNull);
        expect(observerB!.currentSpan.startLine, 1);
        final ValueListenable<SourceSpan> initialSpanB = lastSpanB!;

        hostKeyB.currentState!.setDocument(emptyDoc);
        tester.binding.buildOwner!.buildScope(tester.binding.rootElement!);
        hostKeyB.currentState!.setDocument(singleDoc);
        await tester.pump();
        expect(tester.takeException(), isNull);
        expect(identical(lastSpanB, initialSpanB), isTrue);
        expect(observerB!.didUpdateIdentityMismatch, isFalse);

        hostKeyB.currentState!.setDocument(singleShifted);
        await tester.pump();
        expect(identical(lastSpanB, initialSpanB), isTrue);
        expect(observerB!.didUpdateIdentityMismatch, isFalse);
        expect(observerB!.currentSpan.startLine, 3);
        expect(tester.takeException(), isNull);

        await tester.pumpWidget(const SizedBox.shrink());
        await tester.pump();
        expect(tester.takeException(), isNull);
      },
    );

    testWidgets(
      'post-frame callback retiring a second child or root handle does not dispose it during Frame 1 microtask',
      (WidgetTester tester) async {
        // Mutation that fails this test: reset `_retireFlushScheduled` /
        // `_flushScheduled` inside `scheduleMicrotask` instead of snapshotting
        // and resetting inside `addPostFrameCallback` (H2 retired in a later
        // Frame 1 post-frame callback gets disposed prematurely by Frame 1's
        // microtask before Frame 2 unmounts it).
        const SourceSpan span1 = SourceSpan(
          startOffset: 0,
          endOffset: 5,
          startLine: 1,
          endLine: 1,
        );
        const SourceSpan span2 = SourceSpan(
          startOffset: 6,
          endOffset: 11,
          startLine: 2,
          endLine: 2,
        );
        const ParagraphNode c1 = ParagraphNode(
          blockId: 'c-1',
          children: <MarkdownInlineNode>[TextNode('one', span: span1)],
          span: span1,
        );
        const ParagraphNode c2 = ParagraphNode(
          blockId: 'c-2',
          children: <MarkdownInlineNode>[TextNode('two', span: span2)],
          span: span2,
        );
        const BlockQuoteNode both = BlockQuoteNode(
          blockId: 'bq-0',
          children: <MarkdownBlockNode>[c1, c2],
          span: SourceSpan(
            startOffset: 0,
            endOffset: 11,
            startLine: 1,
            endLine: 2,
          ),
        );
        const BlockQuoteNode onlyC2 = BlockQuoteNode(
          blockId: 'bq-0',
          children: <MarkdownBlockNode>[c2],
          span: span2,
        );
        const BlockQuoteNode emptyBq = BlockQuoteNode(
          blockId: 'bq-0',
          children: <MarkdownBlockNode>[],
          span: SourceSpan.zero,
        );

        final RootBlockSpanHandle root = RootBlockSpanHandle(
          both,
          blockIndex: 0,
        );
        addTearDown(root.dispose);
        final ValueListenable<SourceSpan> listenC1 = root
            .childHandleFor('c-1', span1)
            .listenable;
        final ValueListenable<SourceSpan> listenC2 = root
            .childHandleFor('c-2', span2)
            .listenable;
        void noop() {}
        void probeListener() {}
        listenC1.addListener(noop);
        listenC2.addListener(noop);

        // Also test RetiredSpanHandleTracker with two top-level handles.
        final RootBlockSpanHandle top1 = RootBlockSpanHandle(c1, blockIndex: 0);
        final RootBlockSpanHandle top2 = RootBlockSpanHandle(c2, blockIndex: 1);
        final ValueListenable<SourceSpan> topListen1 = top1.listenable;
        final ValueListenable<SourceSpan> topListen2 = top2.listenable;
        topListen1.addListener(noop);
        topListen2.addListener(noop);
        final Map<String, RootBlockSpanHandle> activeTop =
            <String, RootBlockSpanHandle>{'c-1': top1, 'c-2': top2};
        final RetiredSpanHandleTracker tracker = RetiredSpanHandleTracker();
        addTearDown(tracker.dispose);

        await tester.pumpWidget(const SizedBox.shrink());

        // Retire c-1 during Frame 1 (schedules RootBlockSpanHandle and tracker
        // post-frame callbacks).
        root.updateNode(onlyC2);
        activeTop.remove('c-1');
        tracker.retireAll(<MapEntry<String, RootBlockSpanHandle>>[
          MapEntry<String, RootBlockSpanHandle>('c-1', top1),
        ], activeHandles: activeTop);

        // Register a subsequent Frame 1 post-frame callback that retires c-2
        // AFTER RootBlockSpanHandle/tracker's Frame 1 callbacks run and BEFORE
        // Frame 1's microtask executes.
        SchedulerBinding.instance.addPostFrameCallback((Duration _) {
          root.updateNode(emptyBq);
          activeTop.remove('c-2');
          tracker.retireAll(<MapEntry<String, RootBlockSpanHandle>>[
            MapEntry<String, RootBlockSpanHandle>('c-2', top2),
          ], activeHandles: activeTop);
        });

        // Schedule and pump Frame 1: c-1 is disposed in Frame 1's microtask,
        // while c-2 MUST remain alive until Frame 2 so its widget can detach
        // cleanly before disposal.
        SchedulerBinding.instance.scheduleFrame();
        await tester.pump();
        expect(top1.isDisposed, isTrue);
        expect(top2.isDisposed, isFalse);
        expect(() => listenC1.addListener(probeListener), throwsFlutterError);
        expect(() => topListen1.addListener(probeListener), throwsFlutterError);
        expect(() => listenC2.addListener(probeListener), returnsNormally);
        expect(() => topListen2.addListener(probeListener), returnsNormally);
        listenC2.removeListener(probeListener);
        topListen2.removeListener(probeListener);
        listenC2.removeListener(noop);
        topListen2.removeListener(noop);

        // Schedule and pump Frame 2: c-2 is disposed cleanly after Frame 2.
        SchedulerBinding.instance.scheduleFrame();
        await tester.pump();
        expect(top2.isDisposed, isTrue);
        expect(() => listenC2.addListener(probeListener), throwsFlutterError);
        expect(() => topListen2.addListener(probeListener), throwsFlutterError);
      },
    );
  });

  group('Test 5: State-method tear-off delegate stability', () {
    testWidgets(
      'fresh MarkdownBuilderDelegates from State-method tear-offs compare == and keep cached blocks across host setState rebuilds',
      (WidgetTester tester) async {
        // Mutation that fails this test: compare identical(oldDelegates,
        // newDelegates) instead of ==, or omit buildersReadPositionsLate from
        // operator == / hashCode.
        const MarkdownEngine engine = MarkdownEngine();
        const IncrementalMarkdownParser inc = IncrementalMarkdownParser();

        String build50BlockDoc(String lead) {
          final StringBuffer buf = StringBuffer()
            ..writeln(lead)
            ..writeln();
          for (int i = 0; i < 16; i++) {
            buf
              ..writeln('Paragraph $i.')
              ..writeln()
              ..writeln('```dart')
              ..writeln('final int v$i = $i;')
              ..writeln('```')
              ..writeln()
              ..writeln('![Img $i](https://example.org/i$i.png)')
              ..writeln();
          }
          buf.writeln('Tail paragraph.');
          return buf.toString();
        }

        final MarkdownDocument doc0 = engine.parse(build50BlockDoc('Lead 0'));
        expect(doc0.blocks.length, 50);

        final GlobalKey<_TearOffHostState> hostKey =
            GlobalKey<_TearOffHostState>();
        await tester.pumpWidget(
          MaterialApp(
            home: Scaffold(
              body: SizedBox(
                width: 800.0,
                height: 600.0,
                child: _TearOffHost(key: hostKey, initialDocument: doc0),
              ),
            ),
          ),
        );

        final _TearOffHostState state = hostKey.currentState!;
        final MarkdownBuilderDelegates d1 = state.lastDelegates!;
        expect(state.codeCalls, 16);
        expect(state.imageCalls, 16);

        state.resetCounts();
        final MarkdownDocument doc1 = inc
            .parseIncremental(
              build50BlockDoc('Lead 1 edited'),
              previousDocument: doc0,
            )
            .document;
        state.updateDocument(doc1);
        await tester.pump();

        final MarkdownBuilderDelegates d2 = state.lastDelegates!;
        expect(identical(d1, d2), isFalse);
        expect(d1, equals(d2));
        expect(d1.hashCode, equals(d2.hashCode));
        expect(state.codeCalls, 0);
        expect(state.imageCalls, 0);
      },
    );
  });

  group('Test 6: Two SliverMarkdownDocuments in one CustomScrollView under SelectionArea', () {
    testWidgets(
      'keeps isolated block caches, distinct spans, independent anchors, and top-to-bottom drag-copy across two documents with identical blockIds',
      (WidgetTester tester) async {
        // Mutation that fails this test: share _cachedBlockNodes or _spanHandles
        // by blockId across SliverMarkdownDocument instances, or key blocks with
        // GlobalKey on blockId (colliding 'b-0', 'b-1', 'b-2' between docA & docB).
        String? copiedClipboard;
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
            .setMockMethodCallHandler(SystemChannels.platform, (
              MethodCall call,
            ) async {
              if (call.method == 'Clipboard.setData') {
                final Map<Object?, Object?> args =
                    call.arguments as Map<Object?, Object?>;
                copiedClipboard = args['text'] as String?;
              }
              return null;
            });
        addTearDown(() {
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
              .setMockMethodCallHandler(SystemChannels.platform, null);
        });

        const MarkdownEngine engine = MarkdownEngine();
        const IncrementalMarkdownParser inc = IncrementalMarkdownParser();

        const String sourceA0 =
            '# Alpha Heading\n\n'
            'Alpha body paragraph.\n\n'
            '```dart\n'
            'alphaCode()\n'
            '```\n\n'
            '![Alpha Image](alpha.png)\n';
        const String sourceB0 =
            '# Beta Heading\n\n'
            'Beta body paragraph.\n\n'
            '```dart\n'
            'betaCode()\n'
            '```\n\n'
            '![Beta Image](beta.png)\n';

        final MarkdownDocument docA0 = engine.parse(sourceA0);
        final MarkdownDocument docB0 = engine.parse(sourceB0);
        expect(docA0.blocks[0].blockId, equals(docB0.blocks[0].blockId));
        expect(docA0.blocks[1].blockId, equals(docB0.blocks[1].blockId));
        expect(docA0.blocks[2].blockId, equals(docB0.blocks[2].blockId));

        final MarkdownController controllerA = MarkdownController();
        final MarkdownController controllerB = MarkdownController();
        final FocusNode focusNode = FocusNode();
        addTearDown(controllerA.dispose);
        addTearDown(controllerB.dispose);
        addTearDown(focusNode.dispose);

        int codeCalls = 0;
        int imageCalls = 0;
        final Map<String, ValueListenable<SourceSpan>> spansByTag =
            <String, ValueListenable<SourceSpan>>{};

        final MarkdownBuilderDelegates delegates = MarkdownBuilderDelegates(
          imagePolicy: MarkdownImagePolicy.load,
          buildersReadPositionsLate: true,
          codeBlockBuilder: (BuildContext ctx, CodeBlockNode node) {
            codeCalls++;
            final String tag = node.literal.trim();
            final ValueListenable<SourceSpan> span = MarkdownBlockScope.spanOf(
              ctx,
            );
            spansByTag[tag] = span;
            return ValueListenableBuilder<SourceSpan>(
              valueListenable: span,
              builder: (BuildContext _, SourceSpan s, Widget? _) {
                return Text('$tag:L${s.startLine}');
              },
            );
          },
          imageBuilder: (BuildContext ctx, ImageNode node) {
            imageCalls++;
            final ValueListenable<SourceSpan> span = MarkdownBlockScope.spanOf(
              ctx,
            );
            spansByTag[node.alt] = span;
            return ValueListenableBuilder<SourceSpan>(
              valueListenable: span,
              builder: (BuildContext _, SourceSpan s, Widget? _) {
                return Text('${node.alt}:L${s.startLine}');
              },
            );
          },
        );

        Widget buildTwoSlivers(MarkdownDocument docA, MarkdownDocument docB) {
          return MaterialApp(
            home: Scaffold(
              body: SizedBox(
                width: 800.0,
                height: 800.0,
                child: SelectionArea(
                  focusNode: focusNode,
                  child: CustomScrollView(
                    slivers: <Widget>[
                      SliverMarkdownDocument(
                        document: docA,
                        controller: controllerA,
                        delegates: delegates,
                      ),
                      const SliverToBoxAdapter(child: Text('Divider')),
                      SliverMarkdownDocument(
                        document: docB,
                        controller: controllerB,
                        delegates: delegates,
                      ),
                    ],
                  ),
                ),
              ),
            ),
          );
        }

        await tester.pumpWidget(buildTwoSlivers(docA0, docB0));
        await tester.pump();

        expect(codeCalls, 2);
        expect(imageCalls, 2);
        expect(find.text('alphaCode():L5'), findsOneWidget);
        expect(find.text('betaCode():L5'), findsOneWidget);
        expect(find.text('Alpha Image:L9'), findsOneWidget);
        expect(find.text('Beta Image:L9'), findsOneWidget);
        expect(
          identical(spansByTag['alphaCode()'], spansByTag['betaCode()']),
          isFalse,
        );
        expect(
          await controllerA.scrollToAnchor(
            'alpha-heading',
            duration: Duration.zero,
          ),
          isTrue,
        );
        expect(
          await controllerB.scrollToAnchor(
            'beta-heading',
            duration: Duration.zero,
          ),
          isTrue,
        );
        expect(
          await controllerA.scrollToAnchor(
            'beta-heading',
            duration: Duration.zero,
          ),
          isFalse,
        );
        expect(
          await controllerB.scrollToAnchor(
            'alpha-heading',
            duration: Duration.zero,
          ),
          isFalse,
        );

        // Drag-select top-to-bottom from docA across Divider into docB.
        Future<String> dragCopyTopToBottom() async {
          final Rect topRect = tester.getRect(find.text('Alpha Heading'));
          final Rect bottomRect = tester.getRect(
            find.text('Beta body paragraph.'),
          );
          final TestGesture drag = await tester.createGesture(
            kind: PointerDeviceKind.mouse,
          );
          try {
            await drag.down(topRect.centerLeft + const Offset(2.0, 0.0));
            await tester.pump();
            await drag.moveTo(bottomRect.centerRight - const Offset(2.0, 0.0));
            await tester.pump();
            await drag.up();
            await tester.pump();
          } finally {
            await drag.removePointer();
          }
          copiedClipboard = null;
          Actions.invoke(focusNode.context!, CopySelectionTextIntent.copy);
          await tester.pump();
          expect(tester.takeException(), isNull);
          return copiedClipboard ?? '';
        }

        final String copied0 = await dragCopyTopToBottom();
        final int alpha0 = copied0.indexOf('Alpha');
        final int divider0 = copied0.indexOf('Divider', alpha0);
        final int beta0 = copied0.indexOf('Beta', divider0);
        expect(alpha0, greaterThanOrEqualTo(0));
        expect(divider0, greaterThan(alpha0));
        expect(beta0, greaterThan(divider0));

        // Prepend 3 lines to docA -> docA spans shift +3, docB spans stay
        // unchanged, 0 builder rebuilds on unchanged blocks, drag-copy stays ordered.
        codeCalls = 0;
        imageCalls = 0;
        final MarkdownDocument docA1 = inc
            .parseIncremental(
              'Extra A1\nExtra A2\n\n$sourceA0',
              previousDocument: docA0,
            )
            .document;

        await tester.pumpWidget(buildTwoSlivers(docA1, docB0));
        await tester.pump();

        expect(codeCalls, 0);
        expect(imageCalls, 0);
        expect(spansByTag['alphaCode()']!.value.startLine, 8);
        expect(spansByTag['Alpha Image']!.value.startLine, 12);
        expect(spansByTag['betaCode()']!.value.startLine, 5);
        expect(spansByTag['Beta Image']!.value.startLine, 9);
        expect(find.text('alphaCode():L8'), findsOneWidget);
        expect(find.text('betaCode():L5'), findsOneWidget);

        final String copied1 = await dragCopyTopToBottom();
        final int alpha1 = copied1.indexOf('Alpha');
        final int divider1 = copied1.indexOf('Divider', alpha1);
        final int beta1 = copied1.indexOf('Beta', divider1);
        expect(alpha1, greaterThanOrEqualTo(0));
        expect(divider1, greaterThan(alpha1));
        expect(beta1, greaterThan(divider1));
      },
    );
  });
}

final class _StatefulProbe extends StatefulWidget {
  const _StatefulProbe({
    required this.id,
    required this.onInit,
    required this.child,
  });

  final String id;
  final void Function(State<StatefulWidget> state) onInit;
  final Widget child;

  @override
  State<_StatefulProbe> createState() => _StatefulProbeState();
}

final class _StatefulProbeState extends State<_StatefulProbe> {
  @override
  void initState() {
    super.initState();
    widget.onInit(this);
  }

  @override
  Widget build(BuildContext context) => widget.child;
}

final class _LateSpanObserver extends StatefulWidget {
  const _LateSpanObserver({
    super.key,
    required this.id,
    required this.callbackSpan,
    required this.onAttach,
  });

  final String id;
  final ValueListenable<SourceSpan> callbackSpan;
  final void Function(_LateSpanObserverState state) onAttach;

  @override
  State<_LateSpanObserver> createState() => _LateSpanObserverState();
}

final class _LateSpanObserverState extends State<_LateSpanObserver> {
  late final ValueListenable<SourceSpan> _span;
  late SourceSpan currentSpan;
  bool didUpdateIdentityMismatch = false;

  @override
  void initState() {
    super.initState();
    _span = MarkdownBlockScope.spanOf(context);
    if (!identical(widget.callbackSpan, _span)) {
      didUpdateIdentityMismatch = true;
    }
    currentSpan = _span.value;
    _span.addListener(_onSpanChanged);
    widget.onAttach(this);
  }

  @override
  void didUpdateWidget(_LateSpanObserver oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!identical(widget.callbackSpan, _span)) {
      didUpdateIdentityMismatch = true;
    }
    widget.onAttach(this);
  }

  void _onSpanChanged() {
    currentSpan = _span.value;
    if (mounted) {
      setState(() {});
    }
  }

  @override
  void dispose() {
    _span.removeListener(_onSpanChanged);
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return Text('${widget.id}:L${currentSpan.startLine}');
  }
}

final class _TearOffHost extends StatefulWidget {
  const _TearOffHost({super.key, required this.initialDocument});

  final MarkdownDocument initialDocument;

  @override
  State<_TearOffHost> createState() => _TearOffHostState();
}

final class _TearOffHostState extends State<_TearOffHost> {
  late MarkdownDocument _doc;
  MarkdownBuilderDelegates? lastDelegates;
  int codeCalls = 0;
  int imageCalls = 0;

  @override
  void initState() {
    super.initState();
    _doc = widget.initialDocument;
  }

  void resetCounts() {
    codeCalls = 0;
    imageCalls = 0;
  }

  void updateDocument(MarkdownDocument next) {
    setState(() {
      _doc = next;
    });
  }

  Widget _buildCode(BuildContext ctx, CodeBlockNode node) {
    codeCalls++;
    return Text(node.literal);
  }

  Widget _buildImage(BuildContext ctx, ImageNode node) {
    imageCalls++;
    return Text(node.alt);
  }

  void _onTapLink(String destination, String? title) {}

  @override
  Widget build(BuildContext context) {
    final MarkdownBuilderDelegates delegates = MarkdownBuilderDelegates(
      imagePolicy: MarkdownImagePolicy.load,
      buildersReadPositionsLate: true,
      codeBlockBuilder: _buildCode,
      imageBuilder: _buildImage,
      onTapLink: _onTapLink,
    );
    lastDelegates = delegates;
    return MarkdownView.document(
      document: _doc,
      cacheExtent: 100000.0,
      delegates: delegates,
    );
  }
}

final class _SliverDocHost extends StatefulWidget {
  const _SliverDocHost({
    super.key,
    required this.initialDocument,
    required this.delegates,
  });

  final MarkdownDocument initialDocument;
  final MarkdownBuilderDelegates delegates;

  @override
  State<_SliverDocHost> createState() => _SliverDocHostState();
}

final class _SliverDocHostState extends State<_SliverDocHost> {
  late MarkdownDocument _doc;

  @override
  void initState() {
    super.initState();
    _doc = widget.initialDocument;
  }

  void setDocument(MarkdownDocument next) {
    setState(() {
      _doc = next;
    });
  }

  @override
  Widget build(BuildContext context) {
    return CustomScrollView(
      slivers: <Widget>[
        SliverMarkdownDocument(document: _doc, delegates: widget.delegates),
      ],
    );
  }
}

/// Expects [child] to lie inside [enclosing] by offset and by line: a node
/// converted from an HTML block carries its document span, which falls within
/// the span of the block that holds it.
void _expectInside(SourceSpan child, SourceSpan enclosing) {
  expect(child, isNot(equals(SourceSpan.zero)));
  expect(child.startOffset, greaterThanOrEqualTo(enclosing.startOffset));
  expect(child.endOffset, lessThanOrEqualTo(enclosing.endOffset));
  expect(child.startLine, greaterThanOrEqualTo(enclosing.startLine));
  expect(child.endLine, lessThanOrEqualTo(enclosing.endLine));
}
