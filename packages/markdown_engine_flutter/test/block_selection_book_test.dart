// Block selection bookkeeping: delegate revival, the container predicate for
// builder-backed blocks, leaf keep-alive across reparenting, and the soft-break
// option reaching table cells and captions.
//
// Each test names the one-line mutation that fails it.
import 'package:flutter/material.dart';
import 'package:flutter/services.dart' show SystemChannels;
import 'package:flutter_test/flutter_test.dart';
import 'package:markdown_engine/markdown_engine.dart';
import 'package:markdown_engine_flutter/markdown_engine_flutter.dart';
import 'package:markdown_engine_flutter/src/block_selection.dart';
import 'package:markdown_engine_flutter/src/fast_text.dart'
    show FastMarkdownText, MarkdownRenderEnvironment;
import 'package:markdown_engine_flutter/src/streaming_canvas.dart'
    show
        MarkdownStreamingCanvasLeaf,
        MarkdownStreamingCanvasPayload,
        RenderMarkdownStreamingCanvas;

const MarkdownEngine _engine = MarkdownEngine();

Widget _app(Widget child) => MaterialApp(home: Scaffold(body: child));

MarkdownBlockNode _first(String source, {MarkdownOptions? options}) => _engine
    .parse(source, options: options ?? const MarkdownOptions())
    .blocks
    .last;

Widget _stub(BuildContext context, Object node) => const SizedBox();

/// The text of every fast leaf and rich inline run under the tree.
List<String> _texts(WidgetTester tester) => <String>[
  for (final FastMarkdownText t in tester.widgetList<FastMarkdownText>(
    find.byType(FastMarkdownText),
  ))
    t.plainText,
  for (final RichText t in tester.widgetList<RichText>(find.byType(RichText)))
    t.text.toPlainText(),
  for (final MarkdownRichText t in tester.widgetList<MarkdownRichText>(
    find.byType(MarkdownRichText),
  ))
    t.textSpan?.toPlainText() ?? t.data ?? '',
];

void main() {
  group('MarkdownBlockSelectionBook', () {
    // Mutation: remove `_retired?.take(blockId) ??` from `delegateFor`.
    testWidgets('a block that returns before the flush keeps its delegate', (
      WidgetTester tester,
    ) async {
      final MarkdownBlockSelectionBook book = MarkdownBlockSelectionBook();
      addTearDown(book.dispose);
      await tester.pumpWidget(const SizedBox());
      final MarkdownBlockSelectionContainerDelegate original = book.delegateFor(
        'b',
        needsContainer: true,
      )!;
      expect(book.delegateFor('b', needsContainer: false), isNull);
      final MarkdownBlockSelectionContainerDelegate revived = book.delegateFor(
        'b',
        needsContainer: true,
      )!;
      expect(revived, same(original));
      tester.binding.scheduleFrame();
      await tester.pump();
      await tester.idle();
      expect(original.isDisposed, isFalse);
    });

    // Mutation: make `RetiredSelectionDelegateTracker._scheduleFlush` skip
    // `delegate.dispose()`.
    testWidgets('a retired delegate is disposed after the frame', (
      WidgetTester tester,
    ) async {
      final MarkdownBlockSelectionBook book = MarkdownBlockSelectionBook();
      addTearDown(book.dispose);
      await tester.pumpWidget(const SizedBox());
      final MarkdownBlockSelectionContainerDelegate original = book.delegateFor(
        'b',
        needsContainer: true,
      )!;
      book.delegateFor('b', needsContainer: false);
      expect(original.isDisposed, isFalse);
      tester.binding.scheduleFrame();
      await tester.pump();
      await tester.idle();
      expect(original.isDisposed, isTrue);
    });
  });

  group('blockNeedsOwnSelectionContainer', () {
    final MarkdownBuilderDelegates plain = const MarkdownBuilderDelegates();
    final MarkdownBuilderDelegates withBuilders = MarkdownBuilderDelegates(
      imageBuilder: (BuildContext c, ImageNode n) => _stub(c, n),
      codeBlockBuilder: (BuildContext c, CodeBlockNode n) => _stub(c, n),
      mathBlockBuilder: (BuildContext c, MathBlockNode n) => _stub(c, n),
    );
    final MarkdownBuilderDelegates withDiagram = MarkdownBuilderDelegates(
      diagramBuilder: (BuildContext c, CodeBlockNode n) => _stub(c, n),
    );

    // Mutation: change the answer of any row of the table, for example make
    // the `CodeBlockNode` arm ignore `delegates.codeBlockBuilder`.
    test('answers per block kind and builder delegate', () {
      final List<(String, MarkdownBuilderDelegates, bool)> rows =
          <(String, MarkdownBuilderDelegates, bool)>[
            ('text', plain, false),
            ('# head', plain, false),
            ('---', plain, false),
            ('```dart\nx\n```', plain, false),
            ('```dart\nx\n```', withBuilders, true),
            ('```mermaid\nx\n```', plain, false),
            ('```mermaid\nx\n```', withDiagram, true),
            ('\$\$\nx\n\$\$', plain, false),
            ('\$\$\nx\n\$\$', withBuilders, true),
            ('![i](a.png)', plain, false),
            ('![i](a.png)', withBuilders, true),
            ('![i](a.png) and text', withBuilders, false),
            ('> one', plain, false),
            ('> one\n>\n> two', plain, true),
            ('> ```dart\n> x\n> ```', plain, false),
            ('> ```dart\n> x\n> ```', withBuilders, true),
            ('- a', plain, false),
            ('- a\n- b', plain, true),
            ('| a | b |\n|---|---|\n| c | d |', plain, true),
            (
              '<details><summary>s</summary>\n\nbody\n\n</details>',
              plain,
              true,
            ),
            ('term\n: def', plain, true),
            ('x[^1]\n\n[^1]: note', plain, true),
          ];
      for (final (String source, MarkdownBuilderDelegates d, bool want)
          in rows) {
        expect(
          blockNeedsOwnSelectionContainer(
            _first(source, options: const MarkdownOptions()),
            d,
            showFrontmatter: false,
          ),
          want,
          reason: '${identical(d, plain) ? 'plain' : 'builders'}: $source',
        );
      }
    });
  });

  group('selection keep-alive', () {
    // Mutation: remove the `activate` override of
    // `_MarkdownParagraphLeafElement`.
    testWidgets('a selected leaf re-acquires its handle after a reparent', (
      WidgetTester tester,
    ) async {
      final FocusNode focus = FocusNode();
      addTearDown(focus.dispose);
      tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
        SystemChannels.platform,
        (_) async => null,
      );
      addTearDown(
        () => tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
          SystemChannels.platform,
          null,
        ),
      );
      final GlobalKey key = GlobalKey();
      int notifications = 0;
      Widget tree({required bool wrapped}) {
        final Widget leaf = KeyedSubtree(
          key: key,
          child: const MarkdownView('Alpha beta', scrollable: false),
        );
        return _app(
          NotificationListener<KeepAliveNotification>(
            onNotification: (KeepAliveNotification n) {
              notifications++;
              return true;
            },
            child: SelectionArea(
              focusNode: focus,
              child: wrapped
                  ? Padding(padding: EdgeInsets.zero, child: leaf)
                  : leaf,
            ),
          ),
        );
      }

      await tester.pumpWidget(tree(wrapped: false));
      await tester.pump();
      Actions.invoke(
        focus.context!,
        const SelectAllTextIntent(SelectionChangedCause.keyboard),
      );
      await tester.pump();
      expect(notifications, 1);
      await tester.pumpWidget(tree(wrapped: true));
      await tester.pump();
      expect(notifications, 2);
    });
  });

  group('softBreakAsHardBreak in tables', () {
    const MarkdownOptions hard = MarkdownOptions(softBreakAsHardBreak: true);

    MarkdownDocument tableDocument() {
      TableCellNode cell(String a, String b) => TableCellNode(
        children: <MarkdownInlineNode>[
          TextNode(a),
          const SoftBreakNode(),
          TextNode(b),
        ],
      );
      return MarkdownDocument(
        source: '',
        options: hard,
        blocks: <MarkdownBlockNode>[
          TableNode(
            blockId: 't',
            alignments: const <TableAlignment>[TableAlignment.none],
            headers: <TableCellNode>[cell('h1', 'h2')],
            rows: <List<TableCellNode>>[
              <TableCellNode>[cell('c1', 'c2')],
              <TableCellNode>[
                TableCellNode(
                  children: <MarkdownInlineNode>[
                    const KbdInlineNode(
                      children: <MarkdownInlineNode>[TextNode('k')],
                    ),
                    TextNode('r1'),
                    const SoftBreakNode(),
                    TextNode('r2'),
                  ],
                ),
              ],
            ],
          ),
        ],
      );
    }

    // Mutation: omit `softBreakAsHardBreak` from the fast or the rich cell
    // `buildFastOrRichInlineText` call of `_buildTable`.
    testWidgets('widget table cells break at the soft line', (
      WidgetTester tester,
    ) async {
      await tester.pumpWidget(
        _app(
          MarkdownView.document(document: tableDocument(), selectable: false),
        ),
      );
      await tester.pump();
      final String all = _texts(tester).join('|');
      expect(all, contains('h1\nh2'));
      expect(all, contains('c1\nc2'));
      expect(all, contains('r1\nr2'));
    });

    // Mutation: omit `softBreakAsHardBreak` from the table cell
    // `buildFastSimpleInlineSpan` call of the streaming canvas.
    testWidgets('canvas table cells break at the soft line', (
      WidgetTester tester,
    ) async {
      final ValueNotifier<MarkdownStreamingCanvasPayload> notifier =
          ValueNotifier<MarkdownStreamingCanvasPayload>(
            MarkdownStreamingCanvasPayload(
              document: tableDocument(),
              themeOverride: null,
              padding: EdgeInsets.zero,
              showFrontmatter: false,
              revision: 1,
            ),
          );
      addTearDown(notifier.dispose);
      await tester.pumpWidget(
        _app(
          Builder(
            builder: (BuildContext context) => MarkdownStreamingCanvasLeaf(
              listenable: notifier,
              ambientTheme: const MarkdownThemeData.light(),
              environment: MarkdownRenderEnvironment.resolve(context),
            ),
          ),
        ),
      );
      await tester.pump();
      final List<String> runs = <String>[
        for (final run
            in tester
                .renderObject<RenderMarkdownStreamingCanvas>(
                  find.byType(MarkdownStreamingCanvasLeaf),
                )
                .debugTextRuns)
          run.plainText,
      ];
      expect(runs, contains('h1\nh2'));
      expect(runs, contains('c1\nc2'));
    });
  });

  group('theme changes under a selection area', () {
    // Mutation: in `MarkdownBlockSelectionBook.delegateFor`, drop the
    // `existing` early return so every build creates a fresh delegate.
    testWidgets('a theme toggle keeps each container block\'s delegate', (
      WidgetTester tester,
    ) async {
      const String source =
          'Plain paragraph.\n\n- one\n- two\n\n| a | b |\n|---|---|\n| c | d |';
      final MarkdownDocument document = _engine.parse(source);
      Widget tree(MarkdownThemeData theme) => _app(
        SelectionArea(
          child: MarkdownView.document(
            document: document,
            theme: theme,
            scrollable: false,
          ),
        ),
      );
      List<MarkdownBlockSelectionContainerDelegate> delegates() =>
          <MarkdownBlockSelectionContainerDelegate>[
            for (final MarkdownBlockSelectionHost h
                in tester.widgetList<MarkdownBlockSelectionHost>(
                  find.byType(MarkdownBlockSelectionHost),
                ))
              h.delegate,
          ];

      await tester.pumpWidget(tree(const MarkdownThemeData.light()));
      await tester.pump();
      final List<MarkdownBlockSelectionContainerDelegate> before = delegates();
      expect(before, hasLength(2));
      await tester.pumpWidget(tree(const MarkdownThemeData.dark()));
      await tester.pump();
      final List<MarkdownBlockSelectionContainerDelegate> after = delegates();
      expect(after, hasLength(2));
      for (int i = 0; i < before.length; i++) {
        expect(identical(before[i], after[i]), isTrue, reason: 'block $i');
      }
    });
  });
}
