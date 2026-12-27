import 'dart:math' as math;

import 'package:flutter/foundation.dart' show ValueListenable;
import 'package:flutter/gestures.dart' show PointerDeviceKind;
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart'
    show DebugSemanticsDumpOrder, SemanticsNode;
import 'package:flutter/services.dart'
    show LogicalKeyboardKey, MethodCall, SystemChannels;
import 'package:flutter_test/flutter_test.dart';
import 'package:markdown_engine/markdown_engine.dart'
    show AlignedBlockNode, BlockQuoteNode, ListNode, ParagraphNode, TableNode;
// ignore: implementation_imports
import 'package:markdown_engine/src/ast.dart' show htmlInheritedContextOf;
// ignore: implementation_imports
import 'package:markdown_engine/src/html_block_parser.dart'
    show debugHtmlFragmentParseCount, debugResetHtmlFragmentParseCount;
import 'package:markdown_engine_flutter/markdown_engine_flutter.dart';
import 'package:markdown_engine_flutter/src/block_renderer.dart'
    show MarkdownContainerItemWidget, canBeVisuallyEmptyBlock;
import 'package:markdown_engine_flutter/src/fast_text.dart'
    show
        MarkdownHorizontalOverflowBox,
        MarkdownParagraphLeaf,
        RenderHorizontalOverflowBox,
        RenderMarkdownParagraph;
import 'package:markdown_engine_flutter/src/flow_padding.dart'
    show MarkdownFlowPadding;
import 'package:markdown_engine_flutter/src/row_repaint.dart'
    show MarkdownRowPadding;
import 'package:markdown_engine_flutter/src/streaming_canvas.dart'
    show MarkdownStreamingCanvasLeaf, isCanvasSupportedBlock;
import 'package:markdown_engine_flutter/src/table_span_layout.dart'
    show MarkdownTable;

import 'support/top_level_block.dart';

const MarkdownThemeData _theme = MarkdownThemeData.light();

const String _table =
    '<table>'
    '<tr><td>a</td><td>b</td><td>c</td><td>d</td></tr>'
    '<tr><td>1</td><td>2</td><td>3</td><td>4</td></tr>'
    '<tr><td>5</td><td>6</td><td>7</td><td>8</td></tr>'
    '</table>\n';

const MarkdownOptions _tableOptions = MarkdownOptions.github(
  budgets: MarkdownBudgets(maxHtmlTableRows: 1, maxHtmlTableColumns: 1),
);

const String _rowsNotice = '… 2 more rows omitted';
const String _columnsNotice = '… 3 more columns omitted';

const String _list =
    '<ul><li>1</li><li>2</li><li>3</li><li>4</li><li>5</li></ul>\n';

const String _itemsNotice = '… 2 more items omitted';

const String _restNotice = '… the rest of this HTML block is omitted';

/// A YAML frontmatter of [keys] entries, then [extra], then a body
/// paragraph.
String _yaml(int keys, {String extra = ''}) {
  final StringBuffer out = StringBuffer('---\n');
  for (int i = 0; i < keys; i++) {
    out.write('k$i: v$i\n');
  }
  out.write(extra);
  out.write('---\n\nbody\n');
  return out.toString();
}

String? _copied;

void _mockClipboard() {
  TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
      .setMockMethodCallHandler(SystemChannels.platform, (
        MethodCall call,
      ) async {
        if (call.method == 'Clipboard.setData') {
          final Map<Object?, Object?> args =
              call.arguments as Map<Object?, Object?>;
          _copied = args['text'] as String?;
        }
        return null;
      });
  addTearDown(() {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(SystemChannels.platform, null);
  });
}

Future<String> _copy(WidgetTester tester, FocusNode focus) async {
  _copied = null;
  Actions.invoke(focus.context!, CopySelectionTextIntent.copy);
  await tester.pump();
  return _copied ?? '';
}

Future<String> _selectAllCopy(WidgetTester tester, FocusNode focus) async {
  focus.requestFocus();
  await tester.pump();
  Actions.invoke(
    focus.context!,
    const SelectAllTextIntent(SelectionChangedCause.keyboard),
  );
  await tester.pump();
  return _copy(tester, focus);
}

Future<String> _dragCopy(
  WidgetTester tester,
  FocusNode focus,
  Offset from,
  Offset to,
) async {
  final TestGesture drag = await tester.createGesture(
    kind: PointerDeviceKind.mouse,
  );
  await drag.down(from);
  await tester.pump();
  await drag.moveTo(to);
  await tester.pump();
  await drag.up();
  await tester.pump();
  return _copy(tester, focus);
}

Finder _text(String text) => find.text(text, skipOffstage: false);

RenderMarkdownParagraph _leaf(WidgetTester tester, String text) =>
    tester.renderObject<RenderMarkdownParagraph>(
      find.descendant(
        of: _text(text),
        matching: find.byType(MarkdownParagraphLeaf, skipOffstage: false),
      ),
    );

Rect _leafRect(WidgetTester tester, String text) => tester.getRect(_text(text));

/// Semantics labels in traversal order.
List<String> _semanticsLabels(WidgetTester tester) {
  final SemanticsNode root = tester
      .renderObject(find.byType(MaterialApp))
      .owner!
      .semanticsOwner!
      .rootSemanticsNode!;
  final List<String> labels = <String>[];
  void visit(SemanticsNode node) {
    final String label = node.getSemanticsData().label;
    if (label.isNotEmpty) {
      labels.add(label);
    }
    for (final SemanticsNode child in node.debugListChildrenInOrder(
      DebugSemanticsDumpOrder.traversalOrder,
    )) {
      visit(child);
    }
  }

  visit(root);
  return labels;
}

double _contrast(Color a, Color b) {
  final double la = a.computeLuminance();
  final double lb = b.computeLuminance();
  return (math.max(la, lb) + 0.05) / (math.min(la, lb) + 0.05);
}

/// Mounts [source] in each view that draws block notices and calls [verify]
/// after each: the scrolling and non-scrolling [MarkdownView], a
/// [SliverMarkdownDocument] with a [SliverMarkdownOmissionNotice] after it,
/// and [MarkdownView.streaming] fed in chunks.
Future<void> _pumpAcrossAllViews(
  WidgetTester tester,
  String source, {
  MarkdownOptions options = const MarkdownOptions(),
  MarkdownRenderOptions renderOptions = const MarkdownRenderOptions(),
  MarkdownBuilderDelegates delegates = const MarkdownBuilderDelegates(),
  TextDirection? textDirection,
  required Future<void> Function(String view) verify,
}) async {
  await tester.binding.setSurfaceSize(const Size(800, 1600));
  addTearDown(() => tester.binding.setSurfaceSize(null));

  Future<void> mount(String label, Widget view) async {
    Widget body = MarkdownTheme(data: _theme, child: view);
    if (textDirection != null) {
      body = Directionality(textDirection: textDirection, child: body);
    }
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: KeyedSubtree(key: ValueKey<String>(label), child: body),
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull, reason: label);
    await verify(label);
  }

  await mount(
    'MarkdownView',
    MarkdownView(
      source,
      options: options,
      renderOptions: renderOptions,
      delegates: delegates,
    ),
  );
  await mount(
    'MarkdownView(scrollable: false)',
    SingleChildScrollView(
      child: MarkdownView(
        source,
        options: options,
        renderOptions: renderOptions,
        delegates: delegates,
        scrollable: false,
      ),
    ),
  );
  final MarkdownDocument parsed = const MarkdownEngine().parse(
    source,
    options: options,
  );
  await mount(
    'SliverMarkdownDocument',
    CustomScrollView(
      slivers: <Widget>[
        SliverMarkdownDocument(
          document: parsed,
          renderOptions: renderOptions,
          delegates: delegates,
        ),
        SliverMarkdownOmissionNotice(document: parsed, delegates: delegates),
      ],
    ),
  );

  final StreamingMarkdownController stream = StreamingMarkdownController(
    options: options,
  );
  addTearDown(stream.dispose);
  Widget streamingView() => MarkdownView.streaming(
    controller: stream,
    renderOptions: renderOptions,
    delegates: delegates,
  );
  const String label = 'MarkdownView.streaming';
  Widget wrap(Widget view) {
    Widget body = MarkdownTheme(data: _theme, child: view);
    if (textDirection != null) {
      body = Directionality(textDirection: textDirection, child: body);
    }
    return MaterialApp(
      home: Scaffold(
        body: KeyedSubtree(key: const ValueKey<String>(label), child: body),
      ),
    );
  }

  await tester.pumpWidget(wrap(streamingView()));
  final int chunk = (source.length / 3).ceil();
  for (int start = 0; start < source.length; start += chunk) {
    stream.append(
      source.substring(start, math.min(source.length, start + chunk)),
    );
    await tester.pump();
  }
  stream.finish();
  await tester.pumpAndSettle();
  expect(tester.takeException(), isNull, reason: label);
  await verify(label);
}

const String _documentNotice = '… the rest of the document is omitted';

const EdgeInsets _noticePadding = EdgeInsets.all(24.0);

MarkdownOptions _cutAfter(int maxBlocks) =>
    MarkdownOptions(budgets: MarkdownBudgets(maxBlocks: maxBlocks));

/// The streaming mode of the one mounted streamed view, read from the slivers
/// and leaves it builds.
String _streamMode() {
  bool has(String key) => find
      .byKey(ValueKey<String>(key), skipOffstage: false)
      .evaluate()
      .isNotEmpty;
  if (has('markdown-streaming-tail-canvas-sliver')) {
    return 'hybridCanvasTail';
  }
  if (has('markdown-tail-widget-sliver')) {
    return 'hybridWidgetTail';
  }
  if (find
      .byType(MarkdownStreamingCanvasLeaf, skipOffstage: false)
      .evaluate()
      .isNotEmpty) {
    return 'canvasFull';
  }
  return 'widgetFull';
}

/// The disabled selection container a notice reading [text] draws in, as
/// wide as the content.
Finder _noticeBox(String text) => find.ancestor(
  of: _text(text),
  matching: find.byWidgetPredicate(
    (Widget w) => w is SelectionContainer && w.delegate == null,
  ),
);

/// Mounts [view] at the top of the page, as tall as it lays itself out.
Future<void> _mountNoticeView(WidgetTester tester, Widget view) async {
  await tester.pumpWidget(
    MaterialApp(
      home: Scaffold(
        body: MarkdownTheme(
          data: _theme,
          child: Align(alignment: Alignment.topCenter, child: view),
        ),
      ),
    ),
  );
  await tester.pumpAndSettle();
  expect(tester.takeException(), isNull);
}

/// Mounts [source] with [_noticePadding] in every view shape that draws the
/// document notice, each as tall as its content: [MarkdownView] scrolling
/// and not, a host's [SliverMarkdownDocument] with a
/// [SliverMarkdownOmissionNotice] after it, and [MarkdownView.streaming]
/// scrolling and not, fed one line at a time. A streamed view shows the
/// notice exactly while the published document has its rest omitted, and
/// [verify] runs for every such document and once the stream finishes, with
/// the streaming mode it is drawn in.
Future<void> _pumpDocumentNoticeViews(
  WidgetTester tester,
  String source, {
  required MarkdownOptions options,
  bool showFrontmatter = true,
  MarkdownBuilderDelegates delegates = const MarkdownBuilderDelegates(),
  String noticeText = _documentNotice,
  required Future<void> Function(
    String view,
    MarkdownDocument shown,
    String mode,
  )
  verify,
}) async {
  await tester.binding.setSurfaceSize(const Size(800, 1600));
  addTearDown(() => tester.binding.setSurfaceSize(null));
  final MarkdownDocument parsed = const MarkdownEngine().parse(
    source,
    options: options,
  );
  for (final bool scrollable in <bool>[true, false]) {
    final String label = 'MarkdownView(scrollable: $scrollable)';
    await _mountNoticeView(
      tester,
      MarkdownView(
        source,
        key: ValueKey<String>(label),
        options: options,
        delegates: delegates,
        showFrontmatter: showFrontmatter,
        padding: _noticePadding,
        scrollable: scrollable,
        shrinkWrap: true,
      ),
    );
    await verify(label, parsed, 'widgetFull');
  }
  const String host = 'SliverMarkdownDocument';
  await _mountNoticeView(
    tester,
    CustomScrollView(
      key: const ValueKey<String>(host),
      shrinkWrap: true,
      slivers: <Widget>[
        SliverMarkdownDocument(
          document: parsed,
          delegates: delegates,
          showFrontmatter: showFrontmatter,
          padding: EdgeInsets.fromLTRB(
            _noticePadding.left,
            _noticePadding.top,
            _noticePadding.right,
            0.0,
          ),
        ),
        SliverMarkdownOmissionNotice(
          document: parsed,
          delegates: delegates,
          showFrontmatter: showFrontmatter,
          padding: _noticePadding,
        ),
      ],
    ),
  );
  await verify(host, parsed, 'widgetFull');

  final List<String> lines = <String>[
    for (final Match m in RegExp(r'[^\n]*\n|[^\n]+$').allMatches(source)) m[0]!,
  ];
  for (final bool scrollable in <bool>[true, false]) {
    final String label = 'MarkdownView.streaming(scrollable: $scrollable)';
    final StreamingMarkdownController stream = StreamingMarkdownController(
      options: options,
    );
    addTearDown(stream.dispose);
    await _mountNoticeView(
      tester,
      MarkdownView.streaming(
        key: ValueKey<String>(label),
        controller: stream,
        delegates: delegates,
        showFrontmatter: showFrontmatter,
        padding: _noticePadding,
        scrollable: scrollable,
        shrinkWrap: true,
      ),
    );
    for (final String line in lines) {
      stream.append(line);
      await tester.pump();
      expect(tester.takeException(), isNull, reason: label);
      final MarkdownDocument shown = stream.currentDocument;
      final bool cut = shown.omittedRest != null;
      expect(
        _text(noticeText),
        cut ? findsOneWidget : findsNothing,
        reason: '$label after ${_escaped(line)}',
      );
      if (cut) {
        await verify('$label, streaming', shown, _streamMode());
      }
    }
    stream.finish();
    await tester.pumpAndSettle();
    expect(stream.currentDocument.omittedRest, isNotNull, reason: label);
    await verify('$label, finished', stream.currentDocument, _streamMode());
  }
}

/// [line] with its line feed written as `\\n`.
String _escaped(String line) => line.replaceAll('\n', r'\n');

/// Expects the notice reading [noticeText] inset by [_noticePadding] at the
/// start, the end and the bottom of the one view on the page, and below the
/// last block [shown] draws by the theme's block spacing, or at the top
/// padding when it draws none.
void _expectDocumentNoticePlacement(
  WidgetTester tester,
  String label,
  MarkdownDocument shown, {
  bool showFrontmatter = true,
  String noticeText = _documentNotice,
}) {
  final Finder views = find.byWidgetPredicate(
    (Widget w) => w is MarkdownView || w is CustomScrollView,
  );
  final Rect view = tester.getRect(views.first);
  final Rect notice = tester.getRect(_noticeBox(noticeText));
  expect(notice.left - view.left, _noticePadding.left, reason: label);
  expect(view.right - notice.right, _noticePadding.right, reason: label);
  expect(view.bottom - notice.bottom, _noticePadding.bottom, reason: label);
  final List<MarkdownBlockNode> drawn = SliverMarkdownDocument.visibleBlocksFor(
    shown,
    showFrontmatter: showFrontmatter,
  );
  if (drawn.isEmpty) {
    expect(notice.top - view.top, _noticePadding.top, reason: label);
    return;
  }
  final Finder lastBlock = findTopLevelBlock(drawn.last, skipOffstage: false);
  final double contentBottom = lastBlock.evaluate().isNotEmpty
      ? tester.getRect(lastBlock.first).bottom
      : tester.getRect(find.byType(MarkdownStreamingCanvasLeaf).last).bottom;
  expect(notice.top - contentBottom, _theme.blockSpacing, reason: label);
}

Widget _customCard(BuildContext context, FrontmatterNode node) =>
    const SizedBox(height: 40.0, child: Text('custom card'));

/// [count] `<li>` elements, one per line, reading `item k`.
String _lis(int count) =>
    <String>[for (int k = 0; k < count; k++) '<li>item $k</li>'].join('\n');

/// [count] `<p>` elements reading `para k`, one per line, or with a blank
/// line between each two when [blank] is set.
String _paras(int count, {bool blank = false}) =>
    <String>[for (int k = 0; k < count; k++) '<p>para $k</p>']
        .join(blank ? '\n\n' : '\n');

/// Mounts [doc] in a scrolling [MarkdownView] tall enough to mount every
/// row, a long container drawn one sliver row per child when [virtualize]
/// is on and whole when it is off.
Future<void> _pumpRows(
  WidgetTester tester,
  MarkdownDocument doc, {
  bool virtualize = true,
  MarkdownController? controller,
  FocusNode? focusNode,
  MarkdownRenderOptions renderOptions = const MarkdownRenderOptions(),
  TextDirection textDirection = TextDirection.ltr,
}) async {
  await tester.binding.setSurfaceSize(const Size(800, 4000));
  addTearDown(() => tester.binding.setSurfaceSize(null));
  await tester.pumpWidget(
    MaterialApp(
      home: Scaffold(
        body: Directionality(
          textDirection: textDirection,
          child: MarkdownTheme(
            data: _theme,
            child: MarkdownView.document(
              key: ValueKey<(bool, TextDirection)>((virtualize, textDirection)),
              document: doc,
              controller: controller,
              focusNode: focusNode,
              renderOptions: renderOptions.copyWith(
                virtualizeContainerItems: virtualize,
              ),
            ),
          ),
        ),
      ),
    ),
  );
  await tester.pumpAndSettle();
  expect(tester.takeException(), isNull);
}

/// The sliver row of a split block that builds the block whose id is
/// [rowBlockId].
Finder _row(String rowBlockId) => find.byWidgetPredicate(
  (Widget w) =>
      w.key == ValueKey<String>(rowBlockId) &&
      (w is MarkdownRowPadding || w is MarkdownContainerItemWidget),
  skipOffstage: false,
);

/// Whether the notice [text] is drawn inside the sliver row that builds
/// [rowBlockId].
bool _inRow(String text, String rowBlockId) => find
    .ancestor(of: _text(text), matching: _row(rowBlockId))
    .evaluate()
    .isNotEmpty;

void main() {
  group('table notices', () {
    // Mutations: draw the columns notice before the rows notice (the order
    // checks fail); `findable: true` on the default notice (the cell
    // highlight stops painting, since the leaves do not align with the
    // rendered text); lay the notice text out in the block direction (the
    // ellipsis lands at the right end under right-to-left).
    testWidgets('the rows notice then the columns notice follow the table in '
        'every view', (WidgetTester tester) async {
      final SemanticsHandle semantics = tester.ensureSemantics();
      await _pumpAcrossAllViews(
        tester,
        _table,
        options: _tableOptions,
        verify: (String view) async {
          expect(_text(_rowsNotice), findsOneWidget, reason: view);
          expect(_text(_columnsNotice), findsOneWidget, reason: view);
          final Rect cell = _leafRect(tester, 'a');
          final Rect rows = _leafRect(tester, _rowsNotice);
          final Rect columns = _leafRect(tester, _columnsNotice);
          expect(rows.top, greaterThan(cell.bottom), reason: view);
          expect(columns.top, greaterThanOrEqualTo(rows.bottom), reason: view);
          expect(rows.left, closeTo(columns.left, 0.01), reason: view);

          // Outside the horizontal overflow box.
          for (final String notice in <String>[_rowsNotice, _columnsNotice]) {
            expect(
              find.descendant(
                of: find.byType(
                  MarkdownHorizontalOverflowBox,
                  skipOffstage: false,
                ),
                matching: _text(notice),
              ),
              findsNothing,
              reason: '$view $notice',
            );
          }

          // Announced without the ellipsis, after the cells.
          final List<String> labels = _semanticsLabels(tester);
          final int cellAt = labels.indexOf('a');
          final int rowsAt = labels.indexOf('2 more rows omitted');
          final int columnsAt = labels.indexOf('3 more columns omitted');
          expect(cellAt, isNonNegative, reason: '$view $labels');
          expect(rowsAt, greaterThan(cellAt), reason: '$view $labels');
          expect(columnsAt, greaterThan(rowsAt), reason: '$view $labels');
          expect(
            labels.where((String l) => l.contains('…')),
            isEmpty,
            reason: '$view $labels',
          );

          // Laid out left to right under the page's left-to-right direction.
          final RenderMarkdownParagraph leaf = _leaf(tester, _rowsNotice);
          expect(leaf.isContentLeaf, isFalse, reason: view);
          expect(leaf.textDirection, TextDirection.ltr, reason: view);
        },
      );
      semantics.dispose();
    });

    testWidgets('find skips the notices and still highlights a cell', (
      WidgetTester tester,
    ) async {
      final MarkdownController controller = MarkdownController();
      addTearDown(controller.dispose);
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: MarkdownView(
              _table,
              options: _tableOptions,
              controller: controller,
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(controller.find('omitted'), isEmpty);
      final List<MarkdownTextMatch> matches = controller.find('a');
      expect(matches, hasLength(1));
      controller.setHighlights(matches);
      await tester.pump();
      expect(_leaf(tester, 'a').hasHighlight, isTrue);
    });

    // The default notice registers no selectable of its own; the
    // `SelectionContainer.disabled` around every notice is what keeps a host
    // widget out, and the host-notice copy test is the one that dropping it
    // reddens.
    testWidgets('a drag copies no notice; Select All copies the notices only '
        'in rendered copy', (WidgetTester tester) async {
      _mockClipboard();
      for (final MarkdownTextStyle style in MarkdownTextStyle.values) {
        final FocusNode focus = FocusNode();
        addTearDown(focus.dispose);
        await tester.pumpWidget(
          MaterialApp(
            home: Scaffold(
              body: MarkdownView(
                _table,
                key: ValueKey<MarkdownTextStyle>(style),
                options: _tableOptions,
                focusNode: focus,
                renderOptions: MarkdownRenderOptions(copyTextStyle: style),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();

        final String dragged = await _dragCopy(
          tester,
          focus,
          _leafRect(tester, 'a').topLeft + const Offset(1, 2),
          _leafRect(tester, _columnsNotice).bottomRight - const Offset(1, 2),
        );
        expect(dragged, contains('a'), reason: '$style');
        expect(dragged, isNot(contains('omitted')), reason: '$style');

        final String all = await _selectAllCopy(tester, focus);
        if (style == MarkdownTextStyle.rendered) {
          expect(all, contains(_rowsNotice), reason: '$style');
          expect(all, contains(_columnsNotice), reason: '$style');
          expect(
            all.indexOf(_rowsNotice),
            lessThan(all.indexOf(_columnsNotice)),
          );
        } else {
          expect(all, _table.trimRight(), reason: '$style');
          expect(all, isNot(contains('omitted')), reason: '$style');
        }
      }
    });

    testWidgets('under a right-to-left page the notices sit at the right edge '
        'and read left to right', (WidgetTester tester) async {
      await _pumpAcrossAllViews(
        tester,
        _table,
        options: _tableOptions,
        textDirection: TextDirection.rtl,
        verify: (String view) async {
          for (final String notice in <String>[_rowsNotice, _columnsNotice]) {
            final RenderMarkdownParagraph leaf = _leaf(tester, notice);
            final Rect rect = _leafRect(tester, notice);
            expect(rect.right, closeTo(800.0, 1.0), reason: '$view $notice');
            expect(leaf.textDirection, TextDirection.ltr, reason: view);
            final Rect ellipsis = leaf.textRangeRect(0, 1)!;
            final Rect last = leaf.textRangeRect(
              notice.length - 1,
              notice.length,
            )!;
            expect(ellipsis.left, lessThan(last.left), reason: '$view $notice');
          }
        },
      );
    });

    testWidgets('the notices stay put when the table scrolls sideways', (
      WidgetTester tester,
    ) async {
      final StringBuffer wide = StringBuffer('<table>');
      for (int r = 0; r < 4; r++) {
        wide.write('<tr>');
        for (int c = 0; c < 8; c++) {
          wide.write('<td>LongCellPayload_${r}_$c</td>');
        }
        wide.write('</tr>');
      }
      wide.write('</table>\n');
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: SizedBox(
              width: 420.0,
              height: 600.0,
              child: MarkdownView(
                wide.toString(),
                options: const MarkdownOptions.github(
                  budgets: MarkdownBudgets(
                    maxHtmlTableRows: 2,
                    maxHtmlTableColumns: 6,
                  ),
                ),
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      const String rows = '… 2 more rows omitted';
      const String columns = '… 2 more columns omitted';
      final Finder boxFinder = find.byType(MarkdownHorizontalOverflowBox);
      final RenderHorizontalOverflowBox box = tester
          .renderObject<RenderHorizontalOverflowBox>(boxFinder);
      expect(box.debugMaxScrollOffset, greaterThan(100.0));
      final Offset rowsBefore = tester.getTopLeft(find.text(rows));
      final Offset columnsBefore = tester.getTopLeft(find.text(columns));
      final TestPointer pointer = TestPointer(1, PointerDeviceKind.trackpad);
      final Offset center = tester.getCenter(boxFinder);
      await tester.sendEventToBinding(pointer.panZoomStart(center));
      await tester.sendEventToBinding(
        pointer.panZoomUpdate(center, pan: const Offset(-100.0, 0.0)),
      );
      await tester.pump();
      expect(box.debugScrollOffset, closeTo(100.0, 1.0));
      expect(tester.getTopLeft(find.text(rows)), rowsBefore);
      expect(tester.getTopLeft(find.text(columns)), columnsBefore);
      await tester.sendEventToBinding(pointer.panZoomEnd());
      await tester.pump();
    });

    testWidgets('Tab never stops on a notice', (WidgetTester tester) async {
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: MarkdownView(
              '$_table\n[link](https://example.com)\n',
              options: _tableOptions,
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      final Finder notices = find.ancestor(
        of: find.byType(MarkdownParagraphLeaf),
        matching: find.byWidgetPredicate(
          (Widget w) =>
              w is Semantics &&
              w.properties.label != null &&
              w.properties.label!.endsWith('omitted'),
        ),
      );
      expect(notices, findsNWidgets(2));
      final Set<Element> noticeElements = notices.evaluate().toSet();
      int stops = 0;
      for (int i = 0; i < 8; i++) {
        await tester.sendKeyEvent(LogicalKeyboardKey.tab);
        await tester.pump();
        final BuildContext? focused =
            FocusManager.instance.primaryFocus?.context;
        if (focused == null) {
          continue;
        }
        stops++;
        bool insideNotice = false;
        focused.visitAncestorElements((Element e) {
          if (noticeElements.contains(e)) {
            insideNotice = true;
            return false;
          }
          return true;
        });
        expect(insideNotice, isFalse, reason: 'Tab $i');
      }
      expect(stops, greaterThan(0));
    });
  });

  group('table notices in an aligned container', () {
    // Mutations: lay the table and its notices out in a column aligned to
    // its start (the right-aligned and the centred-beside-a-paragraph cells
    // move to the start edge); place the unit by the alignment under a tight
    // width too (the lone centred table moves away from where it is drawn
    // with no notice).
    for (final (String align, String before) in <(String, String)>[
      ('right', ''),
      ('center', ''),
      ('center', '<p>beside</p>\n'),
    ]) {
      testWidgets('a capped table keeps the place the $align-aligned '
          'container gives it${before.isEmpty ? '' : ' beside a paragraph'} '
          'and its notice sits at the start edge', (WidgetTester tester) async {
        const String table =
            '<table>'
            '<tr><td>a</td><td>b</td></tr>'
            '<tr><td>c</td><td>d</td></tr>'
            '</table>';
        final String source =
            '<p>start</p>\n\n<div align="$align">\n$before$table\n</div>\n';
        final Map<String, double> uncapped = <String, double>{};
        await _pumpAcrossAllViews(
          tester,
          source,
          options: const MarkdownOptions.github(),
          verify: (String view) async {
            uncapped[view] = _leafRect(tester, 'a').left;
            if (align == 'right' || before.isNotEmpty) {
              // The container places the table away from its start edge.
              expect(uncapped[view], greaterThan(100.0), reason: view);
            }
          },
        );
        await _pumpAcrossAllViews(
          tester,
          source,
          options: const MarkdownOptions.github(
            budgets: MarkdownBudgets(maxHtmlTableRows: 1),
          ),
          verify: (String view) async {
            const String notice = '… 1 more row omitted';
            expect(_text(notice), findsOneWidget, reason: view);
            expect(_text('c'), findsNothing, reason: view);
            final Rect cell = _leafRect(tester, 'a');
            expect(cell.left, closeTo(uncapped[view]!, 0.01), reason: view);
            expect(
              _leafRect(tester, notice).left,
              closeTo(_leafRect(tester, 'start').left, 0.01),
              reason: view,
            );
          },
        );
      });
    }
  });

  group('cell-less tables', () {
    const String twoByTwo =
        '<table><tr><td>a</td><td>b</td></tr>'
        '<tr><td>c</td><td>d</td></tr></table>\n';

    Future<double> referenceTop(WidgetTester tester, bool virtualize) async {
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: MarkdownTheme(
              data: _theme,
              child: MarkdownView(
                'x\n',
                renderOptions: MarkdownRenderOptions(
                  virtualizeContainerItems: virtualize,
                ),
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      return tester.getTopLeft(find.text('x')).dy;
    }

    // Mutations: keep the empty-table early return before the notices (no
    // notice is drawn); draw `blockSpacing` above a notice with nothing
    // above it (the notice sits one block spacing lower than the first line
    // of a paragraph).
    for (final bool virtualize in <bool>[false, true]) {
      for (final (MarkdownBudgets budgets, String notice)
          in <(MarkdownBudgets, String)>[
            (
              const MarkdownBudgets(maxHtmlTableColumns: 0),
              '… 2 more columns omitted',
            ),
            (
              const MarkdownBudgets(maxHtmlTableRows: 0),
              '… 2 more rows omitted',
            ),
          ]) {
        testWidgets('$notice is all a cell-less table draws '
            '(virtualizeContainerItems: $virtualize)', (
          WidgetTester tester,
        ) async {
          final double top = await referenceTop(tester, virtualize);
          await tester.pumpWidget(
            MaterialApp(
              home: Scaffold(
                body: MarkdownTheme(
                  data: _theme,
                  child: MarkdownView(
                    twoByTwo,
                    options: MarkdownOptions.github(budgets: budgets),
                    renderOptions: MarkdownRenderOptions(
                      virtualizeContainerItems: virtualize,
                    ),
                  ),
                ),
              ),
            ),
          );
          await tester.pumpAndSettle();
          expect(find.text(notice), findsOneWidget);
          for (final String cell in <String>['a', 'b', 'c', 'd']) {
            expect(find.text(cell), findsNothing);
          }
          expect(find.textContaining('omitted'), findsOneWidget);
          expect(tester.getTopLeft(find.text(notice)).dy, closeTo(top, 0.01));
        });
      }
    }
  });

  group('cell-less tables between blocks', () {
    // Mutations: leave the emptiness check's table arm without the count
    // term (the block column skips the table as empty, so its notice is
    // gone); draw `blockSpacing` above a notice with nothing above it (the
    // gap above the notice grows).
    Future<double> paragraphGap(WidgetTester tester) async {
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: MarkdownTheme(
              data: _theme,
              child: MarkdownView(
                '<p>before</p><p>after</p>\n',
                options: const MarkdownOptions.github(),
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      return tester.getTopLeft(find.text('after')).dy -
          tester.getBottomLeft(find.text('before')).dy;
    }

    for (final (MarkdownBudgets budgets, String notice)
        in <(MarkdownBudgets, String)>[
          (
            const MarkdownBudgets(maxHtmlTableColumns: 0),
            '… 2 more columns omitted',
          ),
          (const MarkdownBudgets(maxHtmlTableRows: 0), '… 2 more rows omitted'),
        ]) {
      testWidgets('$notice takes a block\'s place among its siblings', (
        WidgetTester tester,
      ) async {
        final double gap = await paragraphGap(tester);
        await tester.pumpWidget(
          MaterialApp(
            home: Scaffold(
              body: MarkdownTheme(
                data: _theme,
                child: MarkdownView(
                  '<p>before</p><table><tr><td>a</td><td>b</td></tr>'
                  '<tr><td>c</td><td>d</td></tr></table><p>after</p>\n',
                  options: MarkdownOptions.github(budgets: budgets),
                ),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();
        expect(find.text(notice), findsOneWidget);
        final Rect rect = tester.getRect(find.text(notice));
        expect(
          rect.top - tester.getBottomLeft(find.text('before')).dy,
          closeTo(gap, 0.01),
        );
        expect(
          tester.getTopLeft(find.text('after')).dy - rect.bottom,
          closeTo(gap, 0.01),
        );
      });
    }
  });

  group('list notice', () {
    // Mutations: place the notice at the list's outer edge instead of the
    // content inset (the start edges differ); skip the notice for an empty
    // list (the zero-item list draws nothing); draw `blockSpacing` above
    // the zero-item list's notice (its gap to the block above grows).
    for (final (String name, MarkdownOptions options)
        in <(String, MarkdownOptions)>[
          (
            'github',
            const MarkdownOptions.github(
              budgets: MarkdownBudgets(maxHtmlListItems: 3),
            ),
          ),
          (
            'default',
            const MarkdownOptions(
              budgets: MarkdownBudgets(maxHtmlListItems: 3),
            ),
          ),
        ]) {
      testWidgets('the notice follows the last item at the content start '
          '($name)', (WidgetTester tester) async {
        await _pumpAcrossAllViews(
          tester,
          _list,
          options: options,
          verify: (String view) async {
            expect(_text(_itemsNotice), findsOneWidget, reason: view);
            expect(_text('4'), findsNothing, reason: view);
            final Rect last = _leafRect(tester, '3');
            final Rect notice = _leafRect(tester, _itemsNotice);
            expect(notice.top, greaterThan(last.bottom), reason: view);
            expect(notice.left, closeTo(last.left, 0.01), reason: view);
          },
        );
      });
    }

    // Mutation: inset an ordered list's notice by the bullet column instead
    // of the number column (the notice's start edge leaves the items').
    testWidgets('an ordered list\'s notice follows the last item at the '
        'content start', (WidgetTester tester) async {
      await _pumpAcrossAllViews(
        tester,
        '<ol><li>1</li><li>2</li><li>3</li><li>4</li><li>5</li></ol>\n',
        options: const MarkdownOptions.github(
          budgets: MarkdownBudgets(maxHtmlListItems: 3),
        ),
        verify: (String view) async {
          expect(_text(_itemsNotice), findsOneWidget, reason: view);
          final Rect last = _leafRect(tester, '3');
          final Rect notice = _leafRect(tester, _itemsNotice);
          expect(notice.top, greaterThan(last.bottom), reason: view);
          expect(notice.left, closeTo(last.left, 0.01), reason: view);
        },
      );
    });

    // Mutation: inset an ordered list's notice by the bullet column instead
    // of the number column (the zero-item notice's start edge leaves the
    // content start of a one-item ordered list).
    testWidgets('a list with no items left draws only its notice', (
      WidgetTester tester,
    ) async {
      const String source =
          '<ul><li>1</li><li>2</li><li>3</li><li>4</li><li>5</li></ul>'
          '<a id="x"></a><ol><li>6</li></ol><p>after</p>\n';
      for (final MarkdownOptions options in <MarkdownOptions>[
        const MarkdownOptions.github(
          budgets: MarkdownBudgets(maxHtmlListItems: 3),
        ),
        const MarkdownOptions(budgets: MarkdownBudgets(maxHtmlListItems: 3)),
      ]) {
        // The content start of a one-item ordered list with the same start
        // number.
        final Map<String, double> contentStart = <String, double>{};
        await _pumpAcrossAllViews(
          tester,
          '<ol><li>6</li></ol>\n',
          options: options,
          verify: (String view) async {
            contentStart[view] = _leafRect(tester, '6').left;
          },
        );
        await _pumpAcrossAllViews(
          tester,
          source,
          options: options,
          verify: (String view) async {
            const String one = '… 1 more item omitted';
            expect(_text(one), findsOneWidget, reason: view);
            expect(_text('6'), findsNothing, reason: view);
            expect(_text('after'), findsOneWidget, reason: view);
            final Rect first = _leafRect(tester, _itemsNotice);
            final Rect empty = _leafRect(tester, one);
            final Rect after = _leafRect(tester, 'after');
            // Inset to where an item's content would start.
            expect(
              empty.left,
              closeTo(contentStart[view]!, 0.01),
              reason: view,
            );
            // No space above the notice: the gap above it is the gap
            // between blocks, the same as the gap below it.
            expect(
              empty.top - first.bottom,
              closeTo(after.top - empty.bottom, 0.01),
              reason: view,
            );
          },
        );
      }
    });
  });

  group('frontmatter notice', () {
    const String notice = '… 6 more frontmatter entries omitted';

    // Mutation: draw the notice inside the default card only (the
    // builder case loses it).
    for (final MarkdownBuilderDelegates delegates
        in const <MarkdownBuilderDelegates>[
          MarkdownBuilderDelegates(),
          MarkdownBuilderDelegates(frontmatterBuilder: _customCard),
        ]) {
      testWidgets('the notice follows the card '
          '(${delegates.frontmatterBuilder == null ? 'default' : 'builder'})', (
        WidgetTester tester,
      ) async {
        await _pumpAcrossAllViews(
          tester,
          _yaml(1030),
          options: const MarkdownOptions.github(),
          delegates: delegates,
          verify: (String view) async {
            expect(_text(notice), findsOneWidget, reason: view);
            final Rect rect = _leafRect(tester, notice);
            // The body paragraph lies past a lazy view's built extent below
            // the default card's 1,024 entries.
            if (_text('body').evaluate().isNotEmpty) {
              expect(
                rect.bottom,
                lessThan(_leafRect(tester, 'body').top),
                reason: view,
              );
            }
            if (delegates.frontmatterBuilder == null) {
              final Finder lastEntry = find.textContaining(
                'k1023',
                skipOffstage: false,
              );
              expect(lastEntry, findsOneWidget, reason: view);
              expect(
                rect.top,
                greaterThan(tester.getRect(lastEntry).bottom),
                reason: view,
              );
            } else {
              expect(
                rect.top,
                greaterThan(tester.getRect(_text('custom card')).bottom),
                reason: view,
              );
            }
          },
        );
      });
    }

    testWidgets('a failed parse and hidden frontmatter draw no notice', (
      WidgetTester tester,
    ) async {
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: SingleChildScrollView(
              child: MarkdownView(
                _yaml(1029, extra: 'not a mapping line\n'),
                options: const MarkdownOptions.github(),
                scrollable: false,
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(_text('body'), findsOneWidget);
      expect(find.textContaining('omitted', skipOffstage: false), findsNothing);

      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: SingleChildScrollView(
              child: MarkdownView(
                _yaml(1030),
                options: const MarkdownOptions.github(),
                showFrontmatter: false,
                scrollable: false,
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(_text('body'), findsOneWidget);
      expect(find.textContaining('omitted', skipOffstage: false), findsNothing);
      expect(find.text('k0', skipOffstage: false), findsNothing);
    });
  });

  group('host notices', () {
    // Mutations: draw the default when a builder is set (the `…` text is in
    // the tree); skip `SelectionContainer.disabled` for a host widget (the
    // drag copies `cut …`).
    testWidgets('omissionBuilder receives each omission in drawing order and '
        'replaces the default', (WidgetTester tester) async {
      final List<MarkdownOmission> seen = <MarkdownOmission>[];
      Widget builder(BuildContext context, MarkdownOmission omission) {
        seen.add(omission);
        return Text('cut ${omission.kind.name} ${omission.count}');
      }

      final MarkdownBuilderDelegates delegates = MarkdownBuilderDelegates(
        omissionBuilder: builder,
      );
      const String source = '$_table\n$_list';
      const MarkdownOptions options = MarkdownOptions.github(
        budgets: MarkdownBudgets(
          maxHtmlTableRows: 1,
          maxHtmlTableColumns: 1,
          maxHtmlListItems: 3,
        ),
      );
      await _pumpAcrossAllViews(
        tester,
        source,
        options: options,
        delegates: delegates,
        verify: (String view) async {
          final List<MarkdownOmission> order = <MarkdownOmission>[];
          for (final MarkdownOmission o in seen) {
            if (!order.contains(o)) {
              order.add(o);
            }
          }
          seen.clear();
          // A streaming view also builds the notices of the partial
          // documents it shows on the way, so only the settled views pin the
          // order of the calls.
          if (view != 'MarkdownView.streaming') {
            expect(order, const <MarkdownOmission>[
              MarkdownOmission(
                kind: MarkdownOmissionKind.htmlTableRows,
                count: 2,
              ),
              MarkdownOmission(
                kind: MarkdownOmissionKind.htmlTableColumns,
                count: 3,
              ),
              MarkdownOmission(
                kind: MarkdownOmissionKind.htmlListItems,
                count: 2,
              ),
            ], reason: view);
          }
          expect(_text('cut htmlTableRows 2'), findsOneWidget, reason: view);
          expect(_text('cut htmlTableColumns 3'), findsOneWidget, reason: view);
          expect(_text('cut htmlListItems 2'), findsOneWidget, reason: view);
          expect(
            find.textContaining('…', skipOffstage: false),
            findsNothing,
            reason: view,
          );
        },
      );
    });

    testWidgets('a host notice adds nothing to a copy', (
      WidgetTester tester,
    ) async {
      _mockClipboard();
      Widget builder(BuildContext context, MarkdownOmission omission) =>
          Text('cut ${omission.kind.name} ${omission.count}');
      const String source = '$_table\n$_list';
      const MarkdownOptions options = MarkdownOptions.github(
        budgets: MarkdownBudgets(
          maxHtmlTableRows: 1,
          maxHtmlTableColumns: 1,
          maxHtmlListItems: 3,
        ),
      );
      final Map<String, (String, String)> copies = <String, (String, String)>{};
      for (final (String name, MarkdownBuilderDelegates delegates)
          in <(String, MarkdownBuilderDelegates)>[
            ('default', const MarkdownBuilderDelegates()),
            ('host', MarkdownBuilderDelegates(omissionBuilder: builder)),
          ]) {
        final FocusNode focus = FocusNode();
        addTearDown(focus.dispose);
        await tester.pumpWidget(
          MaterialApp(
            home: Scaffold(
              body: MarkdownView(
                source,
                key: ValueKey<String>(name),
                options: options,
                delegates: delegates,
                focusNode: focus,
                renderOptions: const MarkdownRenderOptions(
                  copyTextStyle: MarkdownTextStyle.rendered,
                ),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();
        final Finder lastNotice = name == 'host'
            ? find.text('cut htmlListItems 2')
            : find.text(_itemsNotice);
        final String dragged = await _dragCopy(
          tester,
          focus,
          tester.getTopLeft(find.text('a')) + const Offset(1, 2),
          tester.getBottomRight(lastNotice) - const Offset(1, 2),
        );
        final String all = await _selectAllCopy(tester, focus);
        copies[name] = (dragged, all);
      }
      expect(copies['host']!.$1, isNot(contains('cut')));
      expect(copies['host'], copies['default']);
    });
  });

  group('the rest of an HTML block', () {
    const List<(String, MarkdownOptions)> readings =
        <(String, MarkdownOptions)>[
          ('resolveHtml off', MarkdownOptions()),
          ('github', MarkdownOptions.github()),
        ];

    MarkdownOptions capped(MarkdownOptions base, MarkdownBudgets budgets) =>
        base.copyWith(budgets: budgets);

    /// The gap between two paragraphs in [MarkdownView] under [options].
    Future<double> paragraphGap(
      WidgetTester tester,
      MarkdownOptions options,
    ) async {
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: MarkdownTheme(
              data: _theme,
              child: MarkdownView('before\n\nafter\n', options: options),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      return tester.getTopLeft(find.text('after')).dy -
          tester.getBottomLeft(find.text('before')).dy;
    }

    // Mutations: draw a fragment's rest whenever a budget stopped its
    // conversion (the github reading draws the notice twice, since the last
    // kept block carries the rest itself); leave a run's rest on a node of
    // any other kind undrawn (the github reading's list, aligned block,
    // paragraph and table cell paragraph lose their notice); draw the rest
    // only for an HTML block, after its fragment (the table cell's
    // paragraph loses its notice).
    for (final (String name, MarkdownOptions base) in readings) {
      for (final (
            String source,
            MarkdownBudgets budgets,
            List<String> kept,
            List<String> dropped,
          )
          in <(String, MarkdownBudgets, List<String>, List<String>)>[
            (
              '<ul><li>1</li><li>2</li><li>3</li></ul><p>after</p>\n',
              const MarkdownBudgets(maxHtmlBlocks: 3),
              <String>['1'],
              <String>['2', '3', 'after'],
            ),
            // The div takes a block of the budget where it is an aligned
            // block, and none where it is transparent.
            (
              '<div><p>1</p><p>2</p><p>3</p><p>4</p><p>5</p></div>\n',
              const MarkdownBudgets(maxHtmlBlocks: 3),
              <String>['1', '2', if (!base.resolveHtml) '3'],
              <String>[if (base.resolveHtml) '3', '4', '5'],
            ),
            (
              '<p>a b</p><p>c</p><hr><pre>code</pre>\n',
              const MarkdownBudgets(maxHtmlInlines: 1),
              <String>['a b'],
              <String>['c', 'code'],
            ),
            (
              '| h |\n| - |\n| <p>a</p><p>b</p> |\n',
              const MarkdownBudgets(maxHtmlBlocks: 1),
              <String>['a'],
              <String>['b'],
            ),
          ]) {
        // With resolveHtml off a table cell's HTML stays inline, so no
        // conversion is cut there.
        if (!base.resolveHtml && source.startsWith('|')) {
          continue;
        }
        testWidgets('the kept blocks, then the notice once ($name): '
            '${source.trim()}', (WidgetTester tester) async {
          await _pumpAcrossAllViews(
            tester,
            source,
            options: capped(base, budgets),
            verify: (String view) async {
              expect(_text(_restNotice), findsOneWidget, reason: view);
              for (final String text in dropped) {
                expect(_text(text), findsNothing, reason: '$view: $text');
              }
              final Rect notice = _leafRect(tester, _restNotice);
              for (final String text in kept) {
                expect(
                  notice.top,
                  greaterThan(_leafRect(tester, text).bottom),
                  reason: '$view: $text',
                );
              }
              if (source.startsWith('|')) {
                // The cell's last kept paragraph carries the rest, so the
                // notice follows it inside the cell.
                expect(
                  find.ancestor(
                    of: _text(_restNotice),
                    matching: find.byType(MarkdownTable, skipOffstage: false),
                  ),
                  findsOneWidget,
                  reason: view,
                );
              }
            },
          );
        });
      }
    }

    // Mutation: draw nothing for a fragment with no kept block (no notice
    // is drawn).
    for (final (String name, MarkdownOptions base) in readings) {
      for (final bool virtualize in <bool>[false, true]) {
        testWidgets('a block cut to nothing draws only its notice ($name, '
            'virtualizeContainerItems: $virtualize)', (
          WidgetTester tester,
        ) async {
          await _pumpAcrossAllViews(
            tester,
            '<div><p>x</p></div>\n',
            options: capped(base, const MarkdownBudgets(maxHtmlBlocks: 0)),
            renderOptions: MarkdownRenderOptions(
              virtualizeContainerItems: virtualize,
            ),
            verify: (String view) async {
              expect(_text(_restNotice), findsOneWidget, reason: view);
              expect(_text('x'), findsNothing, reason: view);
            },
          );
        });
      }
    }

    // Mutations: leave the emptiness check without the rest term (the
    // notice is gone); draw `blockSpacing` above the notice of a block that
    // draws nothing above it (the gap above the notice grows), for the
    // block cut to nothing and for a kept block that draws nothing, whether
    // the HTML block or that kept block carries the rest.
    for (final (String name, MarkdownOptions base) in readings) {
      for (final (String html, MarkdownBudgets budgets)
          in <(String, MarkdownBudgets)>[
            ('<div><p>x</p></div>', const MarkdownBudgets(maxHtmlBlocks: 0)),
            (
              '<p><a id="x"></a></p><p>y</p>',
              const MarkdownBudgets(maxHtmlBlocks: 1),
            ),
          ]) {
        testWidgets('the notice of a block that draws nothing above it '
            'takes the block\'s place ($name): $html', (
          WidgetTester tester,
        ) async {
          final MarkdownOptions options = capped(base, budgets);
          final double gap = await paragraphGap(tester, options);
          await tester.pumpWidget(
            MaterialApp(
              home: Scaffold(
                body: MarkdownTheme(
                  data: _theme,
                  child: MarkdownView(
                    'before\n\n$html\n\nafter\n',
                    options: options,
                  ),
                ),
              ),
            ),
          );
          await tester.pumpAndSettle();
          expect(find.text(_restNotice), findsOneWidget);
          expect(find.text('x'), findsNothing);
          expect(find.text('y'), findsNothing);
          final Rect rect = tester.getRect(find.text(_restNotice));
          expect(
            rect.top - tester.getBottomLeft(find.text('before')).dy,
            closeTo(gap, 0.01),
          );
          expect(
            tester.getTopLeft(find.text('after')).dy - rect.bottom,
            closeTo(gap, 0.01),
          );
        });
      }
    }

    // Mutations: drop the rest term from the paragraph arm of the emptiness
    // check (the lineless paragraph carrying the rest is left out after
    // `z`, so its notice follows `z` with no gap); drop the rest term from
    // the aligned block arm (the same for the aligned block holding only a
    // lineless paragraph).
    for (final (String name, MarkdownOptions base) in readings) {
      for (final (String html, int blocks) in <(String, int)>[
        ('<p>z</p><p><a id="x"></a></p><p>y</p>', 2),
        // The div takes a block of the budget where it is an aligned
        // block, and none where it is transparent.
        (
          '<p>z</p><div><p><a id="x"></a></p><p>y</p></div>',
          base.resolveHtml ? 3 : 2,
        ),
      ]) {
        testWidgets('the notice of a kept block that draws nothing after a '
            'kept sibling sits a paragraph gap below that sibling ($name): '
            '$html', (WidgetTester tester) async {
          final MarkdownOptions options = capped(
            base,
            MarkdownBudgets(maxHtmlBlocks: blocks),
          );
          final double gap = await paragraphGap(tester, options);
          await tester.pumpWidget(
            MaterialApp(
              home: Scaffold(
                body: MarkdownTheme(
                  data: _theme,
                  child: MarkdownView('$html\n', options: options),
                ),
              ),
            ),
          );
          await tester.pumpAndSettle();
          expect(find.text(_restNotice), findsOneWidget);
          expect(find.text('y'), findsNothing);
          expect(
            tester.getTopLeft(find.text(_restNotice)).dy -
                tester.getBottomLeft(find.text('z')).dy,
            closeTo(gap, 0.01),
          );
        });
      }
    }

    // Mutation: draw a run's rest only for a top-level block (neither the
    // quote nor the list item draws the notice).
    for (final String source in <String>[
      '> <div><p>1</p><p>2</p><p>3</p><p>4</p><p>5</p></div>\n',
      '- <div><p>1</p><p>2</p><p>3</p><p>4</p><p>5</p></div>\n',
    ]) {
      testWidgets('the notice sits inside the container that holds the '
          'block: ${source.trim()}', (WidgetTester tester) async {
        await _pumpAcrossAllViews(
          tester,
          source,
          options: const MarkdownOptions.github(
            budgets: MarkdownBudgets(maxHtmlBlocks: 3),
          ),
          verify: (String view) async {
            expect(_text(_restNotice), findsOneWidget, reason: view);
            expect(_text('3'), findsNothing, reason: view);
            final Rect first = _leafRect(tester, '1');
            final Rect notice = _leafRect(tester, _restNotice);
            expect(
              notice.top,
              greaterThan(_leafRect(tester, '2').bottom),
              reason: view,
            );
            // At the container's content inset.
            expect(notice.left, closeTo(first.left, 0.01), reason: view);
            if (source.startsWith('>')) {
              // Inside the quote's padding and bar.
              final Finder quote = find
                  .ancestor(
                    of: _text('1'),
                    matching: find.byType(
                      MarkdownFlowPadding,
                      skipOffstage: false,
                    ),
                  )
                  .last;
              expect(
                find.descendant(of: quote, matching: _text(_restNotice)),
                findsOneWidget,
                reason: view,
              );
              final Rect box = tester.getRect(quote);
              expect(box.left, lessThan(notice.left), reason: view);
              expect(box.bottom, greaterThan(notice.bottom), reason: view);
            }
          },
        );
      });
    }
  });

  group('row notices', () {
    const MarkdownEngine engine = MarkdownEngine();
    const String fiveItems = '… 5 more items omitted';
    const String twentyItems = '… 20 more items omitted';
    const String twoItems = '… 2 more items omitted';
    final String longList = '<ul>\n${_lis(25)}\n</ul>\n';
    const MarkdownOptions listCap = MarkdownOptions.github(
      budgets: MarkdownBudgets(maxHtmlListItems: 20),
    );

    // Mutation: draw the list notice only from the whole list's builder
    // (the split view draws no notice).
    testWidgets('a split list draws its notice once, in its last item row, '
        'at the item content inset', (WidgetTester tester) async {
      final MarkdownDocument doc = engine.parse(longList, options: listCap);
      final ListNode list =
          (doc.blocks.single as HtmlBlockNode).resolvedBlocks.single
              as ListNode;
      expect(list.items, hasLength(20));
      await _pumpRows(tester, doc, virtualize: false);
      expect(_text(fiveItems), findsOneWidget);
      final Rect whole = _leafRect(tester, fiveItems);

      await _pumpRows(tester, doc);
      expect(_row(list.items.first.blockId), findsOneWidget);
      expect(_text(fiveItems), findsOneWidget);
      expect(_inRow(fiveItems, list.items.last.blockId), isTrue);
      final Rect notice = _leafRect(tester, fiveItems);
      expect(notice.left, closeTo(whole.left, 0.01));
      expect(notice.left, closeTo(_leafRect(tester, 'item 19').left, 0.01));
      expect(notice.top, greaterThan(_leafRect(tester, 'item 19').bottom));
    });

    // Mutations: draw the closing notices outermost first (the rest notice
    // rises above the list notice); draw only the innermost container's
    // notices (the rest notice is missing).
    testWidgets('the row that ends a split list and the split run around it '
        'draws the list notice, then the rest notice', (
      WidgetTester tester,
    ) async {
      final MarkdownDocument doc = engine.parse(
        '<div>\n<p>intro</p>\n<ul>\n${_lis(40)}\n</ul>\n</div>\n'
        '<p>after</p><p>more</p><p>x</p>\n',
        options: const MarkdownOptions.github(
          budgets: MarkdownBudgets(maxHtmlListItems: 20, maxHtmlBlocks: 43),
        ),
      );
      final AlignedBlockNode div =
          (doc.blocks.single as HtmlBlockNode).resolvedBlocks.single
              as AlignedBlockNode;
      final ListNode list = div.children.last as ListNode;
      expect(div.omissions.single.kind, MarkdownOmissionKind.htmlBlockRest);
      await _pumpRows(tester, doc);
      expect(_row(list.items.first.blockId), findsOneWidget);
      expect(_text(twentyItems), findsOneWidget);
      expect(_text(_restNotice), findsOneWidget);
      expect(_text('after'), findsNothing);
      final String lastRow = list.items.last.blockId;
      expect(_inRow(twentyItems, lastRow), isTrue);
      expect(_inRow(_restNotice, lastRow), isTrue);
      final Rect items = _leafRect(tester, twentyItems);
      final Rect rest = _leafRect(tester, _restNotice);
      expect(items.top, greaterThan(_leafRect(tester, 'item 19').bottom));
      expect(rest.top, greaterThan(items.bottom));
      // The list notice at the item content inset, the rest at the div's.
      expect(items.left, closeTo(_leafRect(tester, 'item 19').left, 0.01));
      expect(rest.left, closeTo(_leafRect(tester, 'intro').left, 0.01));
    });

    // The list is the conversion's last block, so it carries the rest
    // itself and its own row builder draws both notices. Mutation: drop the
    // rest the list row builder draws (the rest notice is missing).
    testWidgets('the row that ends a split list carrying the rest draws the '
        'list notice, then the rest notice, where the whole list draws '
        'them', (WidgetTester tester) async {
      final MarkdownDocument doc = engine.parse(
        '$longList<p>after</p>\n',
        options: const MarkdownOptions.github(
          budgets: MarkdownBudgets(maxHtmlListItems: 20, maxHtmlBlocks: 41),
        ),
      );
      final ListNode list =
          (doc.blocks.single as HtmlBlockNode).resolvedBlocks.single
              as ListNode;
      expect(
        list.omissions.map((MarkdownOmission o) => o.kind),
        <MarkdownOmissionKind>[
          MarkdownOmissionKind.htmlListItems,
          MarkdownOmissionKind.htmlBlockRest,
        ],
      );
      await _pumpRows(tester, doc, virtualize: false);
      expect(_text(fiveItems), findsOneWidget);
      expect(_text(_restNotice), findsOneWidget);
      final Rect wholeItems = _leafRect(tester, fiveItems);
      final Rect wholeRest = _leafRect(tester, _restNotice);

      await _pumpRows(tester, doc);
      expect(_row(list.items.first.blockId), findsOneWidget);
      expect(_text('after'), findsNothing);
      expect(_text(fiveItems), findsOneWidget);
      expect(_text(_restNotice), findsOneWidget);
      final String lastRow = list.items.last.blockId;
      expect(_inRow(fiveItems, lastRow), isTrue);
      expect(_inRow(_restNotice, lastRow), isTrue);
      final Rect items = _leafRect(tester, fiveItems);
      final Rect rest = _leafRect(tester, _restNotice);
      expect(items.top, greaterThan(_leafRect(tester, 'item 19').bottom));
      expect(rest.top, greaterThan(items.bottom));
      expect(items, rectMoreOrLessEquals(wholeItems, epsilon: 0.01));
      expect(rest, rectMoreOrLessEquals(wholeRest, epsilon: 0.01));
    });

    // A list that ends a heading group draws the group's rule below itself,
    // so its notice sits above the rule. Mutation: draw the list notice
    // outside the list's wrapper on its row (the notice falls below the
    // rule).
    testWidgets('the row that ends a split list closing a heading group '
        'draws the list notice above the group\'s rule', (
      WidgetTester tester,
    ) async {
      final MarkdownDocument doc = engine.parse(
        '<h1>Title ${longList.trim()}</h1>\n',
        options: listCap,
      );
      final ListNode list =
          (doc.blocks.single as HtmlBlockNode).resolvedBlocks.last as ListNode;
      expect(list.items, hasLength(20));
      expect(htmlInheritedContextOf(list)?.endsHeadingLevel, isNotNull);
      await _pumpRows(tester, doc, virtualize: false);
      expect(_text(fiveItems), findsOneWidget);
      final Rect whole = _leafRect(tester, fiveItems);

      await _pumpRows(tester, doc);
      expect(_row(list.items.first.blockId), findsOneWidget);
      expect(_text(fiveItems), findsOneWidget);
      expect(_inRow(fiveItems, list.items.last.blockId), isTrue);
      expect(
        _leafRect(tester, fiveItems),
        rectMoreOrLessEquals(whole, epsilon: 0.01),
      );
    });

    // Mutation: list the row's own block among the notices it closes (the
    // unsplit list's notice is drawn twice).
    testWidgets('an unsplit list on the last row of a split run draws its '
        'notice once', (WidgetTester tester) async {
      final MarkdownDocument doc = engine.parse(
        '<div>\n${_paras(20)}\n<ul>\n${_lis(10)}\n</ul>\n</div>\n',
        options: const MarkdownOptions.github(
          budgets: MarkdownBudgets(maxHtmlListItems: 8),
        ),
      );
      final AlignedBlockNode div =
          (doc.blocks.single as HtmlBlockNode).resolvedBlocks.single
              as AlignedBlockNode;
      final ListNode list = div.children.last as ListNode;
      expect(list.items, hasLength(8));
      await _pumpRows(tester, doc);
      expect(_row(div.children.first.blockId), findsOneWidget);
      expect(_text(twoItems), findsOneWidget);
      expect(_inRow(twoItems, list.blockId), isTrue);
    });

    // Mutation: draw a split block's rest notice on each of its rows (every
    // row draws it).
    testWidgets('a split div across blank lines draws its rest once, on its '
        'last row', (WidgetTester tester) async {
      final MarkdownDocument doc = engine.parse(
        '<div>\n\n${_paras(40, blank: true)}\n\n</div>\n',
        options: const MarkdownOptions.github(
          budgets: MarkdownBudgets(maxHtmlBlocks: 30),
        ),
      );
      final AlignedBlockNode div = doc.blocks.single as AlignedBlockNode;
      expect(div.omissions.single.kind, MarkdownOmissionKind.htmlBlockRest);
      await _pumpRows(tester, doc);
      expect(_row(div.children.first.blockId), findsOneWidget);
      expect(_text(_restNotice), findsOneWidget);
      expect(div.children, hasLength(29));
      expect(_inRow(_restNotice, div.children.last.blockId), isTrue);
      const String last = 'para 28';
      final Rect notice = _leafRect(tester, _restNotice);
      expect(notice.top, greaterThan(_leafRect(tester, last).bottom));
      expect(notice.left, closeTo(_leafRect(tester, last).left, 0.01));
    });

    // Mutation: draw the rest of a split HTML block only when it has no
    // slice (the split view draws no notice).
    testWidgets('a split HTML block whose last block does not carry the '
        'rest draws it once, on its last row', (WidgetTester tester) async {
      final MarkdownDocument doc = engine.parse(
        '${_paras(40)}\n',
        options: const MarkdownOptions(
          budgets: MarkdownBudgets(maxHtmlBlocks: 30),
        ),
      );
      final HtmlBlockNode run = doc.blocks.single as HtmlBlockNode;
      expect(run.resolvedBlocks, hasLength(30));
      expect(run.resolvedBlocks.last.omissions, isEmpty);
      await _pumpRows(tester, doc);
      expect(_row(run.resolvedBlocks.first.blockId), findsOneWidget);
      expect(_text(_restNotice), findsOneWidget);
      expect(_inRow(_restNotice, run.resolvedBlocks.last.blockId), isTrue);
      expect(
        _leafRect(tester, _restNotice).top,
        greaterThan(_leafRect(tester, 'para 29').bottom),
      );
    });

    // The notice of a split block draws where the whole block draws it, at
    // the start edge of the block's direction: the right edge under a
    // right-to-left page, the item content inset from that edge for a list.
    // Mutation: draw a split list's notice on its row without the item
    // content inset (the list notice reaches the right edge).
    testWidgets('a split block\'s notice sits at the start edge of its '
        'direction, reading left to right', (WidgetTester tester) async {
      final MarkdownDocument divDoc = engine.parse(
        '<div dir="rtl">\n\n${_paras(40, blank: true)}\n\n</div>\n',
        options: const MarkdownOptions.github(
          budgets: MarkdownBudgets(maxHtmlBlocks: 30),
        ),
      );
      final AlignedBlockNode div = divDoc.blocks.single as AlignedBlockNode;
      for (final TextDirection page in TextDirection.values) {
        await _pumpRows(tester, divDoc, virtualize: false, textDirection: page);
        expect(_text(_restNotice), findsOneWidget, reason: '$page');
        final Rect whole = _leafRect(tester, _restNotice);

        await _pumpRows(tester, divDoc, textDirection: page);
        expect(_row(div.children.first.blockId), findsOneWidget);
        expect(_text(_restNotice), findsOneWidget, reason: '$page');
        expect(_inRow(_restNotice, div.children.last.blockId), isTrue);
        final Rect notice = _leafRect(tester, _restNotice);
        expect(notice.left, closeTo(whole.left, 0.01), reason: '$page');
        expect(notice.right, closeTo(whole.right, 0.01), reason: '$page');
        if (page == TextDirection.rtl) {
          expect(notice.right, closeTo(800.0, 1.0));
        }
        final RenderMarkdownParagraph leaf = _leaf(tester, _restNotice);
        expect(leaf.textDirection, TextDirection.ltr, reason: '$page');
        expect(
          leaf.textRangeRect(0, 1)!.left,
          lessThan(
            leaf
                .textRangeRect(_restNotice.length - 1, _restNotice.length)!
                .left,
          ),
          reason: '$page',
        );
      }

      final MarkdownDocument listDoc = engine.parse(longList, options: listCap);
      final ListNode list =
          (listDoc.blocks.single as HtmlBlockNode).resolvedBlocks.single
              as ListNode;
      await _pumpRows(
        tester,
        listDoc,
        virtualize: false,
        textDirection: TextDirection.rtl,
      );
      final Rect whole = _leafRect(tester, fiveItems);
      await _pumpRows(tester, listDoc, textDirection: TextDirection.rtl);
      expect(_inRow(fiveItems, list.items.last.blockId), isTrue);
      final Rect notice = _leafRect(tester, fiveItems);
      expect(notice.right, closeTo(whole.right, 0.01));
      expect(notice.right, closeTo(_leafRect(tester, 'item 19').right, 0.01));
      expect(notice.right, lessThan(799.0));
    });

    // A quote never splits into rows, so the run inside it draws its rest
    // through the block path, inside the quote. Mutation: draw a run's rest
    // only for a top-level block (the notice is missing).
    testWidgets('a run inside a quote draws its rest inside the quote with '
        'rows on', (WidgetTester tester) async {
      final MarkdownDocument doc = engine.parse(
        '> <div>\n>\n'
        '${<String>[for (int k = 0; k < 40; k++) '> <p>para $k</p>'].join('\n>\n')}'
        '\n>\n> </div>\n',
        options: const MarkdownOptions.github(
          budgets: MarkdownBudgets(maxHtmlBlocks: 30),
        ),
      );
      final BlockQuoteNode quote = doc.blocks.single as BlockQuoteNode;
      expect(
        quote.children.single.omissions.single.kind,
        MarkdownOmissionKind.htmlBlockRest,
      );
      await _pumpRows(tester, doc);
      expect(_text(_restNotice), findsOneWidget);
      final Rect first = _leafRect(tester, 'para 0');
      final Rect notice = _leafRect(tester, _restNotice);
      expect(notice.top, greaterThan(_leafRect(tester, 'para 28').bottom));
      expect(notice.left, closeTo(first.left, 0.01));
      final Finder box = find
          .ancestor(
            of: _text('para 0'),
            matching: find.byType(MarkdownFlowPadding, skipOffstage: false),
          )
          .last;
      expect(
        find.descendant(of: box, matching: _text(_restNotice)),
        findsOneWidget,
      );
      expect(tester.getRect(box).left, lessThan(notice.left));
      expect(tester.getRect(box).bottom, greaterThan(notice.bottom));
    });

    // The edit rebuilds the list's last row for its new item too, so this
    // case does not guard the reuse facts; the split div's rest edit below
    // does.
    testWidgets('an edit that changes a split list\'s omitted count redraws '
        'its notice', (WidgetTester tester) async {
      const IncrementalMarkdownParser parser = IncrementalMarkdownParser();
      final IncrementalParseResult first = parser.parseIncremental(
        longList,
        options: listCap,
      );
      final ListNode before =
          (first.document.blocks.single as HtmlBlockNode).resolvedBlocks.single
              as ListNode;
      await _pumpRows(tester, first.document);
      expect(_text(fiveItems), findsOneWidget);
      expect(_inRow(fiveItems, before.items.last.blockId), isTrue);
      final int at = longList.indexOf('</ul>');
      const String inserted = '<li>item 25</li>\n';
      final IncrementalParseResult second = parser.parseIncremental(
        longList.substring(0, at) + inserted + longList.substring(at),
        previousResult: first,
        editStartOffset: at,
        editOldEndOffset: at,
        editNewEndOffset: at + inserted.length,
        options: listCap,
      );
      final ListNode after =
          (second.document.blocks.single as HtmlBlockNode).resolvedBlocks.single
              as ListNode;
      expect(after.omittedItemCount, 6);
      await _pumpRows(tester, second.document);
      expect(_text('… 6 more items omitted'), findsOneWidget);
      expect(_text(fiveItems), findsNothing);
      expect(
        _inRow('… 6 more items omitted', after.items.last.blockId),
        isTrue,
      );
    });

    // The edit keeps the last row's paragraph and the rows around it, so
    // only the notices tell the row apart. Mutation: leave the row's
    // notices out of its reuse facts (the last row keeps the notice it was
    // built with).
    testWidgets('an edit that ends or restores a split div\'s rest redraws '
        'its last row', (WidgetTester tester) async {
      const IncrementalMarkdownParser parser = IncrementalMarkdownParser();
      const MarkdownOptions options = MarkdownOptions.github(
        budgets: MarkdownBudgets(maxHtmlBlocks: 30),
      );
      final String cut = '<div>\n\n${_paras(40, blank: true)}\n\n</div>\n';
      final int from = cut.indexOf('<p>para 28</p>') + '<p>para 28</p>'.length;
      final int to = cut.indexOf('\n\n</div>');
      final String whole = cut.substring(0, from) + cut.substring(to);
      final IncrementalParseResult first = parser.parseIncremental(
        cut,
        options: options,
      );
      final IncrementalParseResult ended = parser.parseIncremental(
        whole,
        previousResult: first,
        editStartOffset: from,
        editOldEndOffset: to,
        editNewEndOffset: from,
        options: options,
      );
      final IncrementalParseResult restored = parser.parseIncremental(
        cut,
        previousResult: ended,
        editStartOffset: from,
        editOldEndOffset: from,
        editNewEndOffset: to,
        options: options,
      );
      final List<AlignedBlockNode> divs = <AlignedBlockNode>[
        for (final IncrementalParseResult r in <IncrementalParseResult>[
          first,
          ended,
          restored,
        ])
          r.document.blocks.single as AlignedBlockNode,
      ];
      expect(divs[0].omissions, <MarkdownOmission>[
        MarkdownOmission(kind: MarkdownOmissionKind.htmlBlockRest),
      ]);
      expect(divs[1].omissions, isEmpty);
      expect(divs[2].omissions, <MarkdownOmission>[
        MarkdownOmission(kind: MarkdownOmissionKind.htmlBlockRest),
      ]);
      for (final AlignedBlockNode d in divs) {
        expect(d.children, hasLength(29));
        expect(
          identical(
            d.children.last.contentIdentity,
            divs[0].children.last.contentIdentity,
          ),
          isTrue,
        );
      }
      final String lastRow = divs[0].children.last.blockId;

      await _pumpRows(tester, first.document);
      expect(_inRow(_restNotice, lastRow), isTrue);
      await _pumpRows(tester, ended.document);
      expect(_text('para 28'), findsOneWidget);
      expect(_text(_restNotice), findsNothing);
      await _pumpRows(tester, restored.document);
      expect(_text(_restNotice), findsOneWidget);
      expect(_inRow(_restNotice, lastRow), isTrue);
    });

    // Mutation: register the row notice as a selectable, findable leaf (find
    // matches it and a drag copies it).
    testWidgets('find and a drag over the last rows pass over a row notice', (
      WidgetTester tester,
    ) async {
      _mockClipboard();
      final MarkdownDocument doc = engine.parse(longList, options: listCap);
      final ListNode list =
          (doc.blocks.single as HtmlBlockNode).resolvedBlocks.single
              as ListNode;
      for (final MarkdownTextStyle style in MarkdownTextStyle.values) {
        final MarkdownController controller = MarkdownController();
        addTearDown(controller.dispose);
        final FocusNode focus = FocusNode();
        addTearDown(focus.dispose);
        await _pumpRows(
          tester,
          doc,
          controller: controller,
          focusNode: focus,
          renderOptions: MarkdownRenderOptions(copyTextStyle: style),
        );
        expect(_inRow(fiveItems, list.items.last.blockId), isTrue);
        expect(controller.find('omitted'), isEmpty, reason: '$style');
        expect(controller.find('item 19'), hasLength(1), reason: '$style');
        final String dragged = await _dragCopy(
          tester,
          focus,
          _leafRect(tester, 'item 18').topLeft + const Offset(1, 2),
          _leafRect(tester, fiveItems).bottomRight - const Offset(1, 2),
        );
        expect(dragged, contains('item 18'), reason: '$style');
        expect(dragged, contains('item 19'), reason: '$style');
        expect(dragged, isNot(contains('omitted')), reason: '$style');
      }
    });
  });

  group('streaming canvas', () {
    const MarkdownBuilderDelegates delegates = MarkdownBuilderDelegates();
    const MarkdownEngine engine = MarkdownEngine();

    MarkdownBlockNode resolvedOf(String html, MarkdownBudgets budgets) =>
        (engine
                    .parse(
                      '$html\n',
                      options: MarkdownOptions.github(budgets: budgets),
                    )
                    .blocks
                    .single
                as HtmlBlockNode)
            .resolvedBlocks
            .single;

    // Mutations: drop the table arm's omission test (the capped table is
    // canvas-supported); drop the list arm's omission test (the capped list
    // is canvas-supported); read only the wrappers and heading level of a
    // block's inherited context (the paragraph carrying the rest is
    // canvas-supported).
    test('a block that reports an omission is left to the widget path', () {
      const String table =
          '<table><tr><td>a</td></tr><tr><td>b</td></tr></table>';
      const String list = '<ul><li>1</li><li>2</li></ul>';
      for (final (String html, MarkdownBudgets cut, Matcher kind)
          in <(String, MarkdownBudgets, Matcher)>[
            (
              table,
              const MarkdownBudgets(maxHtmlTableRows: 1),
              isA<TableNode>(),
            ),
            (list, const MarkdownBudgets(maxHtmlListItems: 1), isA<ListNode>()),
            (
              '<p>a</p><p>b</p>',
              const MarkdownBudgets(maxHtmlBlocks: 1),
              isA<ParagraphNode>(),
            ),
          ]) {
        final MarkdownBlockNode capped = resolvedOf(html, cut);
        expect(capped, kind, reason: html);
        expect(capped.omissions, isNotEmpty, reason: html);
        expect(
          isCanvasSupportedBlock(capped, delegates),
          isFalse,
          reason: html,
        );
      }
      // The same shapes with nothing left out stay on the canvas.
      for (final String html in <String>[table, list, '<p>a</p>']) {
        expect(
          isCanvasSupportedBlock(
            resolvedOf(html, const MarkdownBudgets()),
            delegates,
          ),
          isTrue,
          reason: html,
        );
      }
    });

    // Mutations: test the omissions of every block at the top of the
    // canvas check (the HTML block's fragment is parsed); test an HTML
    // block's omissions in the emptiness gate (the fragment is parsed).
    test('the canvas check and the emptiness gate parse no HTML fragment', () {
      final StreamingMarkdownController stream = StreamingMarkdownController(
        options: const MarkdownOptions(
          budgets: MarkdownBudgets(maxHtmlBlocks: 0),
        ),
      );
      addTearDown(stream.dispose);
      stream.append('intro\n\n<div><p>x</p></div>\n\nmore\n');
      final HtmlBlockNode html = stream.document.blocks
          .whereType<HtmlBlockNode>()
          .single;
      debugResetHtmlFragmentParseCount();
      expect(isCanvasSupportedBlock(html, delegates), isFalse);
      expect(canBeVisuallyEmptyBlock(html, false), isTrue);
      expect(debugHtmlFragmentParseCount, 0);
    });

    Widget streamingApp(
      StreamingMarkdownController stream, {
      bool showFrontmatter = true,
    }) => MaterialApp(
      home: Scaffold(
        body: MarkdownTheme(
          data: _theme,
          child: MarkdownView.streaming(
            controller: stream,
            showFrontmatter: showFrontmatter,
          ),
        ),
      ),
    );

    // Mutation: test the omissions of every block at the top of the canvas
    // check (the hidden frontmatter leaves the canvas).
    testWidgets('a hidden frontmatter with omitted entries stays on the '
        'canvas', (WidgetTester tester) async {
      final StreamingMarkdownController stream = StreamingMarkdownController(
        options: const MarkdownOptions.github(),
      );
      addTearDown(stream.dispose);
      await tester.pumpWidget(streamingApp(stream, showFrontmatter: false));
      stream.append('${_yaml(1030)}\nmore\n');
      await tester.pump();
      expect(stream.document.blocks.first.omissions, isNotEmpty);
      // The whole document is on the canvas, with no widget-path prefix.
      expect(find.byType(MarkdownStreamingCanvasLeaf), findsOneWidget);
      expect(
        find.byType(SliverMarkdownDocument, skipOffstage: false),
        findsNothing,
      );
    });

    // An HTML block never reaches the canvas, whatever its counts, so this
    // case pins the notice only; the table arm of the canvas check is
    // pinned by 'a block that reports an omission is left to the widget
    // path'.
    testWidgets('a streamed table draws its notice while it is over its row '
        'cap, and none once it is back under the cap', (
      WidgetTester tester,
    ) async {
      final StreamingMarkdownController stream = StreamingMarkdownController(
        options: const MarkdownOptions.github(
          budgets: MarkdownBudgets(maxHtmlTableRows: 1),
        ),
      );
      addTearDown(stream.dispose);
      await tester.pumpWidget(streamingApp(stream));
      stream.append('intro\n\n| A | B |\n| - | - |\n| 1 | 2 |\n');
      await tester.pump();
      expect(find.byType(MarkdownStreamingCanvasLeaf), findsOneWidget);

      stream.append(
        '\n<table><tr><td>r1</td></tr><tr><td>r2</td></tr></table>\n',
      );
      await tester.pump();
      expect(find.byType(MarkdownStreamingCanvasLeaf), findsNothing);
      expect(find.text('r1'), findsOneWidget);
      expect(find.text('r2'), findsNothing);
      expect(find.text('… 1 more row omitted'), findsOneWidget);

      stream.replaceText(
        'intro\n\n| A | B |\n| - | - |\n| 1 | 2 |\n\n'
        '<table><tr><td>r1</td></tr></table>\n',
      );
      await tester.pump();
      expect(find.text('r1'), findsOneWidget);
      expect(find.textContaining('omitted'), findsNothing);
      stream.finish();
      await tester.pumpAndSettle();
      expect(find.textContaining('omitted'), findsNothing);
    });

    // The second source is a stray `<b>` run, mapped onto paragraphs, whose
    // last kept node is a paragraph carrying the rest.
    for (final String html in <String>[
      '<p>a</p><p>b</p>',
      '<b>a</b><p>b</p><p>c</p>',
    ]) {
      testWidgets('a streamed paragraph carrying the rest draws its notice on '
          'the widget path: $html', (WidgetTester tester) async {
        final StreamingMarkdownController stream = StreamingMarkdownController(
          options: const MarkdownOptions.github(
            budgets: MarkdownBudgets(maxHtmlBlocks: 1),
          ),
        );
        addTearDown(stream.dispose);
        await tester.pumpWidget(streamingApp(stream));
        stream.append('intro\n\nmore\n\n$html\n');
        await tester.pump();
        expect(find.byType(MarkdownStreamingCanvasLeaf), findsNothing);
        expect(find.text('a'), findsOneWidget);
        expect(find.text('b'), findsNothing);
        expect(find.text('c'), findsNothing);
        expect(find.text(_restNotice), findsOneWidget);
        stream.finish();
        await tester.pumpAndSettle();
        expect(find.text(_restNotice), findsOneWidget);
      });
    }
  });

  group('document notice', () {
    // Mutation: drop the space above the document notice always (every case
    // red: the notice sits on the last block).
    for (final (String name, String source, int maxBlocks, Set<String> modes)
        in <(String, String, int, Set<String>)>[
          (
            'after a footnote section',
            'a[^1]\n\n[^1]: n\n\nb\n\nc\n',
            3,
            <String>{'widgetFull', 'hybridWidgetTail'},
          ),
          (
            'after prose on the canvas',
            'a\n\nb\n\nc\n',
            2,
            <String>{'canvasFull'},
          ),
          (
            'after a canvas tail below a settled alert',
            '> [!NOTE]\n> x\n\na\n\nb\n\nc\n',
            3,
            <String>{'hybridCanvasTail'},
          ),
        ]) {
      testWidgets('one notice $name: a block spacing below the last block, '
          'inset by the padding, the bottom padding below it once, in every '
          'view shape and streaming mode', (WidgetTester tester) async {
        final MarkdownOptions options = _cutAfter(maxBlocks);
        final MarkdownDocument parsed = const MarkdownEngine().parse(
          source,
          options: options,
        );
        expect(parsed.omittedRest, isNotNull);
        if (name.contains('footnote')) {
          expect(parsed.blocks.last, isA<FootnoteSectionNode>());
        }
        final Set<String> streamedModes = <String>{};
        await _pumpDocumentNoticeViews(
          tester,
          source,
          options: options,
          verify: (String view, MarkdownDocument shown, String mode) async {
            if (view.contains('streaming(scrollable: true)')) {
              streamedModes.add(mode);
            }
            _expectDocumentNoticePlacement(tester, '$view, $mode', shown);
          },
        );
        expect(streamedModes, containsAll(modes));
      });
    }

    // Mutation: mount the view on visible blocks alone (nothing shows, red).
    for (final (String name, String source, int maxBlocks, bool frontmatter)
        in <(String, String, int, bool)>[
          ('maxBlocks 0', '# H\n\ntext\n', 0, true),
          ('a hidden frontmatter', '---\na: 1\n---\n\ntext\n', 1, false),
        ]) {
      testWidgets('with no block drawn ($name) the notice alone sits at the '
          'top padding, inset by the padding, the bottom padding below it '
          'once, in every view shape and streaming mode', (
        WidgetTester tester,
      ) async {
        final MarkdownOptions options = _cutAfter(maxBlocks);
        final MarkdownDocument parsed = const MarkdownEngine().parse(
          source,
          options: options,
        );
        expect(parsed.omittedRest, isNotNull);
        expect(
          SliverMarkdownDocument.visibleBlocksFor(
            parsed,
            showFrontmatter: frontmatter,
          ),
          isEmpty,
        );
        final Set<String> streamedModes = <String>{};
        await _pumpDocumentNoticeViews(
          tester,
          source,
          options: options,
          showFrontmatter: frontmatter,
          verify: (String view, MarkdownDocument shown, String mode) async {
            if (view.contains('streaming(scrollable: true)')) {
              streamedModes.add(mode);
            }
            _expectDocumentNoticePlacement(
              tester,
              '$view, $mode',
              shown,
              showFrontmatter: frontmatter,
            );
          },
        );
        expect(
          streamedModes,
          contains(frontmatter ? 'widgetFull' : 'canvasFull'),
        );

        for (final bool scrollable in <bool>[true, false]) {
          await _mountNoticeView(
            tester,
            MarkdownView(
              '',
              key: ValueKey<bool>(scrollable),
              options: options,
              padding: _noticePadding,
              scrollable: scrollable,
              shrinkWrap: true,
            ),
          );
          expect(_text(_documentNotice), findsNothing);
          expect(tester.getSize(find.byType(MarkdownView)), Size.zero);
        }
      });
    }

    // Mutation: read the canvas payload's bottom flag only where a laid-out
    // block ends the height (the height holds the bottom padding, red).
    testWidgets('a full canvas with no block drawn adds no bottom padding '
        'beside the notice', (WidgetTester tester) async {
      final StreamingMarkdownController stream = StreamingMarkdownController(
        options: _cutAfter(1),
      );
      addTearDown(stream.dispose);
      await _mountNoticeView(
        tester,
        MarkdownView.streaming(
          controller: stream,
          showFrontmatter: false,
          padding: _noticePadding,
          shrinkWrap: true,
        ),
      );
      stream.append('---\na: 1\n---\n\ntext\n');
      await tester.pump();
      expect(stream.currentDocument.omittedRest, isNotNull);
      expect(_streamMode(), 'canvasFull');
      expect(
        tester.getSize(find.byType(MarkdownStreamingCanvasLeaf)).height,
        0.0,
      );
      final Rect view = tester.getRect(find.byType(MarkdownView));
      final Rect notice = tester.getRect(_noticeBox(_documentNotice));
      expect(notice.top - view.top, _noticePadding.top);
      expect(view.bottom - notice.bottom, _noticePadding.bottom);
    });

    // Mutation: leave the padding out of what redraws the view's notice (the
    // notice keeps no inset, and a non-scrolling view's content keeps no
    // padding, red).
    testWidgets('a padding change on a mounted view moves the notice and the '
        'content, scrolling and not', (WidgetTester tester) async {
      const String source = 'a\n\nb\n\nc\n';
      final MarkdownOptions options = _cutAfter(2);
      final MarkdownDocument parsed = const MarkdownEngine().parse(
        source,
        options: options,
      );
      for (final bool scrollable in <bool>[true, false]) {
        final String label = 'scrollable: $scrollable';
        for (final EdgeInsets padding in <EdgeInsets>[
          EdgeInsets.zero,
          _noticePadding,
        ]) {
          await _mountNoticeView(
            tester,
            MarkdownView(
              source,
              key: ValueKey<bool>(scrollable),
              options: options,
              padding: padding,
              scrollable: scrollable,
              shrinkWrap: true,
            ),
          );
        }
        _expectDocumentNoticePlacement(tester, label, parsed);
        final Rect view = tester.getRect(find.byType(MarkdownView));
        final Rect first = tester.getRect(
          find.byKey(ValueKey<String>(parsed.blocks.first.blockId)),
        );
        expect(first.top - view.top, _noticePadding.top, reason: label);
        expect(first.left - view.left, _noticePadding.left, reason: label);
      }
    });

    // Mutation: leave out of what redraws the view's notice whether the
    // document draws a block while its rest stays omitted (the notice keeps
    // the old space above it, red).
    testWidgets('an edit that starts or ends drawing a block while the rest '
        'stays omitted moves the notice, scrolling and not', (
      WidgetTester tester,
    ) async {
      const String hidden = '---\na: 1\n---\n\ntext\n';
      const String prose = 'x\n\ny\n';
      final MarkdownOptions options = _cutAfter(1);
      for (final bool scrollable in <bool>[true, false]) {
        for (final List<String> sources in <List<String>>[
          <String>[hidden, prose],
          <String>[prose, hidden],
        ]) {
          final MarkdownController controller = MarkdownController();
          addTearDown(controller.dispose);
          for (final String source in sources) {
            final String label =
                'scrollable: $scrollable, ${sources.map(_escaped)} at '
                '${_escaped(source)}';
            await _mountNoticeView(
              tester,
              MarkdownView(
                source,
                key: ValueKey<String>('$scrollable ${sources.first}'),
                controller: controller,
                options: options,
                showFrontmatter: false,
                padding: _noticePadding,
                scrollable: scrollable,
                shrinkWrap: true,
              ),
            );
            final MarkdownDocument shown = controller.document;
            expect(shown.omittedRest, isNotNull, reason: label);
            _expectDocumentNoticePlacement(
              tester,
              label,
              shown,
              showFrontmatter: false,
            );
          }
        }
      }
    });

    // Mutation: leave out of what redraws the view's notice whether the
    // document draws a block while its rest stays omitted (the notice keeps
    // the old space above it when the frontmatter shows or hides, red).
    testWidgets('showing or hiding the only kept block, a frontmatter, moves '
        'the notice, scrolling and not', (WidgetTester tester) async {
      const String source = '---\na: 1\n---\n\ntext\n';
      final MarkdownOptions options = _cutAfter(1);
      final MarkdownDocument parsed = const MarkdownEngine().parse(
        source,
        options: options,
      );
      expect(parsed.omittedRest, isNotNull);
      for (final bool scrollable in <bool>[true, false]) {
        for (final bool showFrontmatter in <bool>[true, false, true]) {
          final String label =
              'scrollable: $scrollable, showFrontmatter: $showFrontmatter';
          await _mountNoticeView(
            tester,
            MarkdownView(
              source,
              key: ValueKey<bool>(scrollable),
              options: options,
              showFrontmatter: showFrontmatter,
              padding: _noticePadding,
              scrollable: scrollable,
              shrinkWrap: true,
            ),
          );
          _expectDocumentNoticePlacement(
            tester,
            label,
            parsed,
            showFrontmatter: showFrontmatter,
          );
        }
      }
    });

    // Mutation: leave the theme out of what redraws the view's notice (the
    // notice keeps the first theme's colour, red).
    testWidgets('a theme change restyles the notice, scrolling and not', (
      WidgetTester tester,
    ) async {
      const String source = 'a\n\nb\n\nc\n';
      const MarkdownThemeData dark = MarkdownThemeData.dark();
      expect(dark.muted, isNot(_theme.muted));
      for (final bool scrollable in <bool>[true, false]) {
        for (final MarkdownThemeData theme in <MarkdownThemeData>[
          _theme,
          dark,
        ]) {
          await _mountNoticeView(
            tester,
            MarkdownView(
              source,
              key: ValueKey<bool>(scrollable),
              options: _cutAfter(2),
              theme: theme,
              padding: _noticePadding,
              scrollable: scrollable,
              shrinkWrap: true,
            ),
          );
          expect(
            tester.widget<Text>(_text(_documentNotice)).style?.color,
            theme.muted,
            reason: 'scrollable: $scrollable, ${theme.muted}',
          );
        }
      }
    });

    // Mutation: stretch the non-scrolling shell's column under any width
    // (the column forces an infinite width on the canvas, red).
    testWidgets('a non-scrolling streamed view on the canvas lays out inside '
        'a parent of unbounded width, its notice below the canvas', (
      WidgetTester tester,
    ) async {
      final StreamingMarkdownController stream = StreamingMarkdownController(
        options: _cutAfter(2),
      );
      addTearDown(stream.dispose);
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: MarkdownTheme(
              data: _theme,
              child: SingleChildScrollView(
                scrollDirection: Axis.horizontal,
                child: MarkdownView.streaming(
                  controller: stream,
                  padding: _noticePadding,
                  scrollable: false,
                ),
              ),
            ),
          ),
        ),
      );
      stream.append('a\n\nb\n\nc\n');
      await tester.pump();
      expect(tester.takeException(), isNull);
      expect(stream.currentDocument.omittedRest, isNotNull);
      expect(_streamMode(), 'canvasFull');
      final Rect view = tester.getRect(find.byType(MarkdownView));
      final Rect canvas = tester.getRect(
        find.byType(MarkdownStreamingCanvasLeaf),
      );
      final Rect notice = tester.getRect(_noticeBox(_documentNotice));
      expect(canvas.width, greaterThan(0.0));
      expect(canvas.left - view.left, _noticePadding.left);
      expect(canvas.top - view.top, _noticePadding.top);
      expect(notice.left - view.left, _noticePadding.left);
      expect(notice.top - canvas.bottom, _theme.blockSpacing);
      expect(view.bottom - notice.bottom, _noticePadding.bottom);
    });

    // Mutation: lay the payload slivers out inside one group sliver while the
    // document's rest is omitted, so the slivers change type when the fact
    // toggles (the disclosure closes and the selection is lost, red).
    testWidgets('a streamed edit that sets or clears the omitted rest keeps an '
        'open disclosure open and the selection', (WidgetTester tester) async {
      _mockClipboard();
      await tester.binding.setSurfaceSize(const Size(800, 1200));
      addTearDown(() => tester.binding.setSurfaceSize(null));
      final FocusNode focus = FocusNode();
      addTearDown(focus.dispose);
      final StreamingMarkdownController stream = StreamingMarkdownController(
        options: _cutAfter(5),
      );
      addTearDown(stream.dispose);
      const String kept =
          '<details>\n<summary>Summary</summary>\n\nInside text\n\n'
          '</details>\n\nFirst paragraph\n';
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: MarkdownTheme(
              data: _theme,
              child: MarkdownView.streaming(
                controller: stream,
                focusNode: focus,
              ),
            ),
          ),
        ),
      );
      stream.append(kept);
      await tester.pumpAndSettle();
      expect(stream.currentDocument.omittedRest, isNull);
      await tester.tap(_text('Summary'));
      await tester.pumpAndSettle();
      expect(_text('Inside text'), findsOneWidget);
      final Rect inside = _leafRect(tester, 'Inside text');
      final String selected = await _dragCopy(
        tester,
        focus,
        inside.centerLeft + const Offset(1, 0),
        inside.centerRight - const Offset(1, 0),
      );
      expect(selected, contains('Inside'));
      const String cut = '$kept\nSecond\n\nThird\n\nFourth\n';
      for (final (String step, void Function() edit, bool omitted)
          in <(String, void Function(), bool)>[
            (
              'append past the limit',
              () => stream.append(cut.substring(kept.length)),
              true,
            ),
            (
              'replace with the kept text',
              () => stream.replaceText(kept),
              false,
            ),
            ('replace with the cut text', () => stream.replaceText(cut), true),
          ]) {
        edit();
        await tester.pumpAndSettle();
        expect(
          stream.currentDocument.omittedRest != null,
          omitted,
          reason: step,
        );
        expect(
          _text(_documentNotice),
          omitted ? findsOneWidget : findsNothing,
          reason: step,
        );
        expect(_text('Inside text'), findsOneWidget, reason: step);
        expect(await _copy(tester, focus), selected, reason: step);
      }
    });

    // Pins the end state: the range and the reading place come from the
    // blocks the view registers, which the notice never joins, so a notice
    // child added to the document sliver after its last block leaves both
    // unchanged.
    testWidgets('the visible range and the reading place at the end name the '
        'last block', (WidgetTester tester) async {
      await tester.binding.setSurfaceSize(const Size(800, 600));
      addTearDown(() => tester.binding.setSurfaceSize(null));
      final MarkdownController controller = MarkdownController();
      addTearDown(controller.dispose);
      final ScrollController scroll = ScrollController();
      addTearDown(scroll.dispose);
      ValueListenable<MarkdownBlockRange>? range;
      final String tall = List<String>.filled(60, 'line').join('  \n');
      final String source =
          '${<String>[for (int k = 0; k < 8; k++) 'para $k'].join('\n\n')}'
          '\n\n$tall\n\nafter\n';
      final MarkdownOptions options = _cutAfter(9);
      final MarkdownDocument parsed = const MarkdownEngine().parse(
        source,
        options: options,
      );
      expect(parsed.omittedRest, isNotNull);
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: MarkdownTheme(
              data: _theme,
              child: MarkdownView(
                source,
                options: options,
                controller: controller,
                scrollController: scroll,
                delegates: MarkdownBuilderDelegates(
                  omissionBuilder:
                      (BuildContext context, MarkdownOmission omission) {
                        range = MarkdownBlockVisibility.maybeOf(context);
                        return Text('cut ${omission.kind.name}');
                      },
                ),
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      scroll.jumpTo(scroll.position.maxScrollExtent);
      await tester.pumpAndSettle();
      expect(_text('cut documentRest'), findsOneWidget);
      final int last = parsed.blocks.length - 1;
      expect(range, isNotNull);
      expect(range!.value.endBlockIndex, last + 1);
      expect(range!.value.startBlockIndex, last);
      expect(controller.readingPlace.blockIndex, last);
      expect(controller.readingPlace.blockId, parsed.blocks[last].blockId);
    });

    // Mutation: draw the notice whatever the document's rest (the uncut
    // document shows it, red).
    testWidgets('the two notice widgets draw the document notice after a '
        'host\'s document and nothing while the rest is kept', (
      WidgetTester tester,
    ) async {
      await tester.binding.setSurfaceSize(const Size(800, 1200));
      addTearDown(() => tester.binding.setSurfaceSize(null));
      for (final (String source, bool omitted) in <(String, bool)>[
        ('a\n\nb\n\nc\n', true),
        ('a\n\nb\n', false),
      ]) {
        final MarkdownDocument doc = const MarkdownEngine().parse(
          source,
          options: _cutAfter(2),
        );
        expect(doc.omittedRest != null, omitted);
        for (final bool sliver in <bool>[true, false]) {
          final String label = '${_escaped(source)}, sliver: $sliver';
          await _mountNoticeView(
            tester,
            CustomScrollView(
              key: ValueKey<String>(label),
              shrinkWrap: true,
              slivers: <Widget>[
                SliverMarkdownDocument(document: doc),
                if (sliver)
                  SliverMarkdownOmissionNotice(document: doc)
                else
                  SliverToBoxAdapter(
                    child: MarkdownOmissionNotice(document: doc),
                  ),
              ],
            ),
          );
          final Rect host = tester.getRect(find.byKey(ValueKey<String>(label)));
          final Rect last = tester.getRect(
            find.byKey(ValueKey<String>(doc.blocks.last.blockId)).first,
          );
          if (!omitted) {
            expect(_text(_documentNotice), findsNothing, reason: label);
            expect(host.bottom, last.bottom, reason: label);
            continue;
          }
          final Rect notice = tester.getRect(_noticeBox(_documentNotice));
          expect(notice.top - last.bottom, _theme.blockSpacing, reason: label);
          expect(notice.left, host.left, reason: label);
          expect(notice.right, host.right, reason: label);
          expect(host.bottom, notice.bottom, reason: label);
        }
      }
    });

    // Mutation: build the document notice's render context without the
    // host's delegates (the default text draws, red).
    testWidgets('omissionBuilder draws the document notice too, inside a '
        'disabled selection container', (WidgetTester tester) async {
      final List<MarkdownOmission> seen = <MarkdownOmission>[];
      final MarkdownBuilderDelegates delegates = MarkdownBuilderDelegates(
        omissionBuilder: (BuildContext context, MarkdownOmission omission) {
          seen.add(omission);
          return Text('cut ${omission.kind.name}');
        },
      );
      await _pumpDocumentNoticeViews(
        tester,
        'a\n\nb\n\nc\n',
        options: _cutAfter(2),
        delegates: delegates,
        noticeText: 'cut documentRest',
        verify: (String view, MarkdownDocument shown, String mode) async {
          expect(
            find.textContaining('…', skipOffstage: false),
            findsNothing,
            reason: view,
          );
          expect(_noticeBox('cut documentRest'), findsOneWidget, reason: view);
          _expectDocumentNoticePlacement(
            tester,
            '$view, $mode',
            shown,
            noticeText: 'cut documentRest',
          );
        },
      );
      expect(seen, isNotEmpty);
      expect(seen.toSet(), <MarkdownOmission>{
        const MarkdownOmission(kind: MarkdownOmissionKind.documentRest),
      });
    });
  });

  test('the default notice colour contrasts with the page in both themes', () {
    for (final MarkdownThemeData theme in const <MarkdownThemeData>[
      MarkdownThemeData.light(),
      MarkdownThemeData.dark(),
    ]) {
      expect(
        _contrast(theme.muted, theme.effectivePageBackground),
        greaterThanOrEqualTo(4.5),
        reason: '${theme.muted}',
      );
    }
  });
}
