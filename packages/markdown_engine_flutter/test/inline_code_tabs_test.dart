import 'dart:io';
import 'dart:typed_data';
import 'dart:ui' as ui show LineMetrics, TextBox;

import 'package:flutter/gestures.dart' show PointerDeviceKind;
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart' show MethodCall, SystemChannels;
import 'package:flutter_test/flutter_test.dart';
import 'package:markdown_engine/markdown_engine.dart';
import 'package:markdown_engine_flutter/markdown_engine_flutter.dart';
// ignore: implementation_imports
import 'package:markdown_engine_flutter/src/code_tab_stops.dart'
    show codeTabMetricsOf, debugCodeTabLayouts, nextCodeTabStop;
// ignore: implementation_imports
import 'package:markdown_engine_flutter/src/fast_text.dart'
    show
        FastMarkdownText,
        MarkdownTextLeaf,
        RenderMarkdownFlowText,
        RenderMarkdownParagraph,
        debugResetRichParagraphsWithCodeTabs,
        debugRichParagraphsWithCodeTabs,
        markdownTextLayoutOf;
// ignore: implementation_imports
import 'package:markdown_engine_flutter/src/inline_controls.dart'
    show InlineRunTables;
// ignore: implementation_imports
import 'package:markdown_engine_flutter/src/inline_renderer.dart'
    show buildFastSimpleInlineSpan;
// ignore: implementation_imports
import 'package:markdown_engine_flutter/src/rendered_alignment.dart'
    show markdownPlaceholderCharacter;
// ignore: implementation_imports
import 'package:markdown_engine_flutter/src/streaming_canvas.dart'
    show MarkdownStreamingCanvasLeaf, RenderMarkdownStreamingCanvas;
// ignore: implementation_imports
import 'package:markdown_engine_flutter/src/text_layout.dart'
    show MarkdownTextLayout;

// The test font draws every glyph one em wide, so a code style of size `s`
// has a unit of `s`; the tests read the unit and half a `0` from the code
// style through codeTabMetricsOf.

const Color _match = Color(0xFF00AA00);
const Color _current = Color(0xFFAA0000);
const Color _chip = Color(0xFF1565C0);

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

Widget _view(
  String data, {
  MarkdownOptions options = const MarkdownOptions(),
  double width = 600,
  double height = 600,
  TextDirection direction = TextDirection.ltr,
  MarkdownBuilderDelegates delegates = const MarkdownBuilderDelegates(),
  MarkdownController? controller,
  FocusNode? focus,
}) => MaterialApp(
  home: Scaffold(
    body: Directionality(
      textDirection: direction,
      child: Align(
        alignment: Alignment.topLeft,
        child: SizedBox(
          width: width,
          height: height,
          child: Builder(
            builder: (BuildContext context) => MarkdownView(
              data,
              options: options,
              delegates: delegates,
              controller: controller,
              focusNode: focus,
              theme: MarkdownThemeData.fromTheme(context).copyWith(
                findMatchColor: _match,
                currentFindMatchColor: _current,
                inlineCodeBackground: _chip,
              ),
            ),
          ),
        ),
      ),
    ),
  ),
);

Future<void> _pump(
  WidgetTester tester,
  String data, {
  MarkdownOptions options = const MarkdownOptions(),
  double width = 600,
  double height = 600,
  TextDirection direction = TextDirection.ltr,
  MarkdownBuilderDelegates delegates = const MarkdownBuilderDelegates(),
  MarkdownController? controller,
  FocusNode? focus,
}) async {
  await tester.pumpWidget(
    _view(
      data,
      options: options,
      width: width,
      height: height,
      direction: direction,
      delegates: delegates,
      controller: controller,
      focus: focus,
    ),
  );
  await tester.pump();
}

Widget _streamingView(StreamingMarkdownController stream) => MaterialApp(
  home: Scaffold(
    body: Directionality(
      textDirection: TextDirection.ltr,
      child: Align(
        alignment: Alignment.topLeft,
        child: SizedBox(
          width: 600,
          height: 600,
          child: Builder(
            builder: (BuildContext context) => MarkdownView.streaming(
              controller: stream,
              theme: MarkdownThemeData.fromTheme(context).copyWith(
                findMatchColor: _match,
                currentFindMatchColor: _current,
                inlineCodeBackground: _chip,
              ),
            ),
          ),
        ),
      ),
    ),
  ),
);

/// Streams [data] in one chunk into a streaming view and returns the canvas
/// that draws it, or `null` when the view draws it with widgets.
Future<RenderMarkdownStreamingCanvas?> _stream(
  WidgetTester tester,
  String data,
) async {
  final StreamingMarkdownController stream = StreamingMarkdownController();
  addTearDown(stream.dispose);
  stream.append(data);
  await tester.pumpWidget(_streamingView(stream));
  await tester.pump();
  final Finder canvas = find.byType(MarkdownStreamingCanvasLeaf);
  if (canvas.evaluate().isEmpty) {
    return null;
  }
  return tester.renderObject<RenderMarkdownStreamingCanvas>(canvas);
}

ui.TextBox _canvasBox(TextPainter tp, int offset) => tp
    .getBoxesForSelection(
      TextSelection(baseOffset: offset, extentOffset: offset + 1),
    )
    .first;

/// How far the left edge of the character at [offset] of a canvas painter
/// is from the start of its line, in a left-to-right paragraph.
double _canvasFromLineStart(TextPainter tp, int offset) {
  final ui.TextBox box = _canvasBox(tp, offset);
  final double middle = (box.top + box.bottom) / 2;
  final List<ui.LineMetrics> lines = tp.computeLineMetrics();
  final ui.LineMetrics line = lines.firstWhere(
    (ui.LineMetrics line) => middle <= line.baseline + line.descent,
    orElse: () => lines.last,
  );
  return box.left - line.left;
}

/// The tab metrics of the code style of the character at [offset] of a
/// canvas painter, which is not a tab.
({double unit, double halfCh, double tabAdvance}) _canvasMetricsAt(
  TextPainter tp,
  int offset,
) {
  final String text = tp.text!.toPlainText(includeSemanticsLabels: false);
  expect(text.codeUnitAt(offset), isNot(0x09));
  return codeTabMetricsOf(_styleAt(tp.text!, offset), tp.textScaler);
}

/// The render object of the text leaf whose text holds [text].
RenderBox _leafHolding(WidgetTester tester, String text) {
  for (final RenderObject ro
      in Set<RenderObject>.identity()..addAll(tester.allRenderObjects)) {
    if (ro is RenderMarkdownParagraph && ro.leafText.contains(text)) {
      return ro;
    }
    if (ro is RenderParagraph &&
        ro.text.toPlainText(includeSemanticsLabels: false).contains(text)) {
      return ro;
    }
  }
  throw StateError('no leaf holds ${text.replaceAll('\t', r'\t')}');
}

/// The text leaf, of any kind, whose leaf text holds [text]; the first in
/// tree order, so an outer run comes before a run inside its inline widgets.
RenderObject _textLeafHolding(WidgetTester tester, String text) {
  for (final RenderObject ro
      in Set<RenderObject>.identity()..addAll(tester.allRenderObjects)) {
    if (ro is MarkdownTextLeaf &&
        (ro as MarkdownTextLeaf).leafText.contains(text)) {
      return ro;
    }
  }
  throw StateError('no leaf holds ${text.replaceAll('\t', r'\t')}');
}

/// The span [leaf] lays out, before any tab is spaced.
InlineSpan _spanOf(RenderObject leaf) => switch (leaf) {
  final RenderMarkdownParagraph p => p.paintedText,
  final RenderMarkdownFlowText f => f.span,
  final RenderParagraph r => r.text,
  _ => throw StateError('not a text leaf: $leaf'),
};

/// The text [leaf] lays out, a placeholder character for each inline
/// widget, so its offsets are layout offsets.
String _layoutText(RenderObject leaf) =>
    _spanOf(leaf).toPlainText(includeSemanticsLabels: false);

/// The unit of the code style of the character at layout [offset] of
/// [leaf], which is not a tab.
double _unitIn(RenderObject leaf, int offset) {
  expect(_layoutText(leaf).codeUnitAt(offset), isNot(0x09));
  return codeTabMetricsOf(
    _styleAt(_spanOf(leaf), offset),
    markdownTextLayoutOf(leaf)!.textScaler,
  ).unit;
}

/// How far the left edge of the character at layout [offset] of [leaf] is
/// from the start of its line, in a left-to-right run.
double _xInLine(RenderObject leaf, int offset) {
  final MarkdownTextLayout layout = markdownTextLayoutOf(leaf)!;
  final ui.TextBox box = layout.boxesForRange(offset, offset + 1).first;
  final double middle = (box.top + box.bottom) / 2;
  final List<ui.LineMetrics> lines = layout.lineMetrics;
  final ui.LineMetrics line = lines.firstWhere(
    (ui.LineMetrics line) => middle <= line.baseline + line.descent,
    orElse: () => lines.last,
  );
  return box.left - line.left;
}

/// The text leaves the top of the guide builds in [_view]: fast leaves,
/// rich paragraphs (with any other [RenderParagraph]) and flow texts.
///
/// The fast and rich counts follow the text of doc/API_MANUAL.md, so an
/// edit to the top of the manual sets them again; the cost guards are the
/// flow count of 0 and the two debug counters, which no edit to the manual
/// moves while it holds no tab in inline code.
const ({int fast, int rich, int flow}) _guideLeaves = (
  fast: 134,
  rich: 56,
  flow: 0,
);

RenderMarkdownParagraph _fastLeaf(WidgetTester tester, String text) {
  final RenderBox leaf = _leafHolding(tester, text);
  expect(leaf, isA<RenderMarkdownParagraph>());
  return leaf as RenderMarkdownParagraph;
}

/// The effective style of the character at [offset] of [root].
TextStyle _styleAt(InlineSpan root, int offset) {
  int at = 0;
  TextStyle? found;
  bool walk(InlineSpan span, TextStyle style) {
    if (span is! TextSpan) {
      at += 1;
      return at <= offset;
    }
    final TextStyle merged = span.style == null
        ? style
        : style.merge(span.style);
    final String? text = span.text;
    if (text != null) {
      if (offset < at + text.length) {
        found = merged;
        return false;
      }
      at += text.length;
    }
    for (final InlineSpan child in span.children ?? const <InlineSpan>[]) {
      if (!walk(child, merged)) {
        return false;
      }
    }
    return true;
  }

  walk(root, const TextStyle());
  return found!;
}

/// The tab metrics of the code style of the character at [offset], which is
/// not a tab, so its style carries no tab's letter spacing.
({double unit, double halfCh, double tabAdvance}) _metricsAt(
  RenderMarkdownParagraph p,
  int offset,
) {
  expect(p.leafText.codeUnitAt(offset), isNot(0x09));
  return codeTabMetricsOf(
    _styleAt(p.paintedText, offset),
    p.textLayout.textScaler,
  );
}

ui.TextBox _box(RenderMarkdownParagraph p, int offset) =>
    p.textLayout.boxesForRange(offset, offset + 1).first;

ui.LineMetrics _lineOf(RenderMarkdownParagraph p, ui.TextBox box) {
  final List<ui.LineMetrics> lines = p.textLayout.lineMetrics;
  final double middle = (box.top + box.bottom) / 2;
  return lines.firstWhere(
    (ui.LineMetrics line) => middle <= line.baseline + line.descent,
    orElse: () => lines.last,
  );
}

/// How far the left edge of the character at [offset] is from the start of
/// its line, in a left-to-right paragraph.
double _fromLineStart(RenderMarkdownParagraph p, int offset) {
  final ui.TextBox box = _box(p, offset);
  return box.left - _lineOf(p, box).left;
}

/// How far the right edge of the character at [offset] is from the right
/// edge of its line, in a right-to-left paragraph.
double _fromRightEdge(RenderMarkdownParagraph p, int offset) {
  final ui.TextBox box = _box(p, offset);
  final ui.LineMetrics line = _lineOf(p, box);
  return line.left + line.width - box.right;
}

/// A copy of [span] that equals it and shares none of its spans.
InlineSpan _copySpan(InlineSpan span) => span is TextSpan
    ? TextSpan(
        text: span.text,
        style: span.style,
        children: span.children?.map(_copySpan).toList(),
      )
    : span;

/// The texts of the painted spans that carry a find fill.
List<String> _painted(RenderMarkdownParagraph p) {
  final List<String> out = <String>[];
  void visit(InlineSpan span) {
    if (span is TextSpan) {
      final Color? fill = span.style?.backgroundColor;
      if ((fill == _match || fill == _current) && span.text != null) {
        out.add(span.text!);
      }
      span.children?.forEach(visit);
    }
  }

  visit(p.paintedText);
  return out;
}

void main() {
  group('inline-code tabs in the fast leaf', () {
    testWidgets('one tab ends at eight units from the line start', (
      WidgetTester tester,
    ) async {
      await _pump(tester, '`a\tb`');
      final RenderMarkdownParagraph p = _fastLeaf(tester, 'a\tb');
      final double unit = _metricsAt(p, 0).unit;
      expect(_fromLineStart(p, 0), moreOrLessEquals(0, epsilon: 0.01));
      expect(_fromLineStart(p, 2), moreOrLessEquals(8 * unit, epsilon: 0.01));

      // A link with no action makes no recognizer, so the run keeps the
      // fast leaf.
      await _pump(tester, '`a\tb` [link](u)');
      final RenderMarkdownParagraph linked = _fastLeaf(tester, 'a\tb');
      expect(
        _fromLineStart(linked, 2),
        moreOrLessEquals(8 * unit, epsilon: 0.01),
      );
      // Mutation that fails this test: no pass in RenderMarkdownParagraph's
      // layout (the tab draws one glyph).
    });

    testWidgets('the stop is measured from the line start, not the code run', (
      WidgetTester tester,
    ) async {
      await _pump(tester, 'xyz `\tq`');
      final RenderMarkdownParagraph p = _fastLeaf(tester, 'xyz \tq');
      final ({double unit, double halfCh, double tabAdvance}) m = _metricsAt(
        p,
        5,
      );
      final double x = _fromLineStart(p, 4);
      expect(x, greaterThan(0));
      final double stop = nextCodeTabStop(x, m.unit, m.halfCh);
      expect(stop - x, greaterThanOrEqualTo(m.halfCh - 0.01));
      expect(stop % (8 * m.unit), moreOrLessEquals(0, epsilon: 0.01));
      expect(_fromLineStart(p, 5), moreOrLessEquals(stop, epsilon: 0.01));
      // Mutation that fails this test: measure x from the code run's start.
    });

    testWidgets('on a wrapped line the stop is measured from that line', (
      WidgetTester tester,
    ) async {
      const String data = 'aaaa bbbb `a\tb`';
      await _pump(tester, data, width: 170);
      final RenderMarkdownParagraph p = _fastLeaf(tester, 'a\tb');
      final int a = 'aaaa bbbb '.length;
      final ui.TextBox codeStart = _box(p, a);
      final List<ui.LineMetrics> lines = p.textLayout.lineMetrics;
      expect(lines, hasLength(2));
      expect(_lineOf(p, codeStart).lineNumber, 1);
      expect(_fromLineStart(p, a), moreOrLessEquals(0, epsilon: 0.01));
      final double unit = _metricsAt(p, a).unit;
      expect(
        _fromLineStart(p, a + 2),
        moreOrLessEquals(8 * unit, epsilon: 0.01),
      );
      // Mutation that fails this test: measure x from the paragraph's start.
    });

    testWidgets('two tabs: the second ends at sixteen units', (
      WidgetTester tester,
    ) async {
      await _pump(tester, '`\t\tz`');
      final RenderMarkdownParagraph p = _fastLeaf(tester, '\t\tz');
      final double unit = _metricsAt(p, 2).unit;
      expect(_box(p, 2).left, moreOrLessEquals(16 * unit, epsilon: 0.01));
      // Mutations that fail this test: ignore earlier tabs' spacing on the
      // line; space a tab that starts its line as stop - x - bare.
    });

    testWidgets('a right-to-left paragraph measures from its right edge', (
      WidgetTester tester,
    ) async {
      await _pump(tester, '`a\tb`', direction: TextDirection.rtl);
      final RenderMarkdownParagraph p = _fastLeaf(tester, 'a\tb');
      expect(p.textDirection, TextDirection.rtl);
      final ({double unit, double halfCh, double tabAdvance}) m = _metricsAt(
        p,
        0,
      );
      // The tab's leading edge is the right edge of its own box, one glyph
      // from the line's right edge.
      final ui.TextBox tab = _box(p, 1);
      expect(tab.direction, TextDirection.rtl);
      expect(_fromRightEdge(p, 2), moreOrLessEquals(8 * m.unit, epsilon: 0.01));

      // Hebrew letters before the code: the tab sits at the paragraph's
      // level, so its leading edge is its right edge, the left edge of `a`,
      // and a caret at the tab can read `a`'s other edge instead. The prefix
      // is chosen so that the two readings take different stops.
      await _pump(tester, 'ש `a\tb`', direction: TextDirection.rtl);
      final RenderMarkdownParagraph probe = _fastLeaf(tester, 'a\tb');
      double width(int offset) =>
          _box(probe, offset).right - _box(probe, offset).left;
      final double letter = width(0);
      final double space = width(1);
      final double a = width(2);
      int? letters;
      for (int n = 1; n <= 40 && letters == null; n++) {
        final double x = n * letter + space + a;
        if ((nextCodeTabStop(x, m.unit, m.halfCh) -
                    nextCodeTabStop(x - a, m.unit, m.halfCh))
                .abs() >
            1) {
          letters = n;
        }
      }
      expect(letters, isNotNull);
      final String prefix = 'ש' * letters!;
      await _pump(tester, '$prefix `a\tb`', direction: TextDirection.rtl);
      final RenderMarkdownParagraph hebrew = _fastLeaf(tester, 'a\tb');
      final int t = '$prefix a'.length;
      final ui.TextBox tabBox = _box(hebrew, t);
      final ui.LineMetrics line = _lineOf(hebrew, tabBox);
      final double x = line.left + line.width - _box(hebrew, t - 1).left;
      expect(x, moreOrLessEquals(letters * letter + space + a, epsilon: 0.01));
      final double stop = nextCodeTabStop(x, m.unit, m.halfCh);
      expect(stop % (8 * m.unit), moreOrLessEquals(0, epsilon: 0.01));
      expect(
        _fromRightEdge(hebrew, t + 1),
        moreOrLessEquals(stop, epsilon: 0.01),
      );
      // Mutations that fail this test: measure from the left edge; read the
      // tab's edge from a caret offset.
    });

    testWidgets('a spacing that moves a tab to the next line converges', (
      WidgetTester tester,
    ) async {
      const String data = '`a\tbbbb\tc`';
      await _pump(tester, data, width: 600);
      final int before = debugCodeTabLayouts;
      await _pump(tester, data, width: 150);
      final RenderMarkdownParagraph p = _fastLeaf(tester, 'a\tbbbb\tc');
      expect(debugCodeTabLayouts - before, 3);
      final double unit = _metricsAt(p, 0).unit;
      final List<ui.LineMetrics> lines = p.textLayout.lineMetrics;
      expect(lines, hasLength(2));
      for (final int tab in <int>[1, 6]) {
        final ui.TextBox box = _box(p, tab);
        final double end = box.right - _lineOf(p, box).left;
        expect(
          end / (8 * unit),
          moreOrLessEquals((end / (8 * unit)).roundToDouble(), epsilon: 1e-3),
          reason: 'tab $tab ends at $end',
        );
      }
      expect(_lineOf(p, _box(p, 6)).lineNumber, 1);
      // Mutation that fails this test: keep step 2's layout without
      // recomputing.
    });

    testWidgets('a line the spacing moves that holds two tabs converges', (
      WidgetTester tester,
    ) async {
      // The spacing of the first layout moves the break so that `r\ts\tt`
      // starts the second line; the second tab on that line is placed from
      // the second layout less the spacing the tab before it had there.
      const String data = '`p\tq r\ts\tt`';
      await _pump(tester, data, width: 600);
      final int before = debugCodeTabLayouts;
      await _pump(tester, data, width: 132);
      final RenderMarkdownParagraph p = _fastLeaf(tester, 'p\tq r\ts\tt');
      expect(debugCodeTabLayouts - before, 3);
      final double unit = _metricsAt(p, 0).unit;
      const List<int> tabs = <int>[1, 5, 7];
      final List<int> lineOfTab = <int>[
        for (final int tab in tabs) _lineOf(p, _box(p, tab)).lineNumber,
      ];
      expect(lineOfTab, <int>[0, 1, 1]);
      for (final int tab in tabs) {
        final ui.TextBox box = _box(p, tab);
        final double end = box.right - _lineOf(p, box).left;
        expect(
          end / (8 * unit),
          moreOrLessEquals((end / (8 * unit)).roundToDouble(), epsilon: 1e-3),
          reason: 'tab $tab ends at $end',
        );
      }
      // Mutation that fails this test: in the solver, leave out the spacing
      // the earlier tabs on the line had in the layout read
      // (`laidOutShift += 0`).
    });

    testWidgets('a selection and a find highlight survive a width change', (
      WidgetTester tester,
    ) async {
      _mockClipboard();
      const String data = 'word word `a\tq`';
      final FocusNode focus = FocusNode();
      addTearDown(focus.dispose);
      final MarkdownController controller = MarkdownController();
      addTearDown(controller.dispose);
      await _pump(
        tester,
        data,
        width: 400,
        focus: focus,
        controller: controller,
      );
      final RenderMarkdownParagraph p = _fastLeaf(tester, 'a\tq');
      final int q = 'word word a\t'.length;
      final double wide = _fromLineStart(p, q);

      expect(await _selectAllCopy(tester, focus), 'word word a\tq');
      await _pump(
        tester,
        data,
        width: 170,
        focus: focus,
        controller: controller,
      );
      expect(identical(_fastLeaf(tester, 'a\tq'), p), isTrue);
      expect(_fromLineStart(p, q), isNot(moreOrLessEquals(wide)));
      expect(await _copy(tester, focus), 'word word a\tq');

      // A drag over the paragraph, then the width changes back.
      final Offset origin = p.localToGlobal(Offset.zero);
      final TestGesture g = await tester.createGesture(
        kind: PointerDeviceKind.mouse,
      );
      await g.down(origin + const Offset(1, 5));
      await tester.pump();
      await g.moveTo(origin + Offset(p.size.width - 1, p.size.height - 2));
      await tester.pump();
      await g.up();
      await tester.pump();
      final String dragged = await _copy(tester, focus);
      expect(dragged, contains('a\tq'));
      await _pump(
        tester,
        data,
        width: 400,
        focus: focus,
        controller: controller,
      );
      expect(_fromLineStart(p, q), moreOrLessEquals(wide, epsilon: 0.01));
      expect(await _copy(tester, focus), dragged);

      final List<MarkdownTextMatch> found = controller.find('q');
      expect(found, hasLength(1));
      controller.setHighlights(found, current: found.first);
      await tester.pump();
      expect(_painted(p), <String>['q']);
      await _pump(
        tester,
        data,
        width: 170,
        focus: focus,
        controller: controller,
      );
      expect(p.hasHighlight, isTrue);
      expect(_painted(p), <String>['q']);
      expect(p.debugFindFillAt(q), _current);
      expect(p.debugFindFillAt(q - 2), isNull);
      // Mutations that fail this test: tell the selectable to start afresh
      // when the tabs are spaced again (the selection is lost); drop the
      // stored highlight request on re-spacing (the highlight disappears).
    });

    testWidgets('rendered text, copy and find keep the tab', (
      WidgetTester tester,
    ) async {
      _mockClipboard();
      final FocusNode focus = FocusNode();
      addTearDown(focus.dispose);
      final MarkdownController controller = MarkdownController();
      addTearDown(controller.dispose);
      const String data = '`a\tb`';
      final MarkdownDocument doc = const MarkdownEngine().parse(data);
      expect(doc.renderedTextOf(doc.blocks.single).text, 'a\tb');
      await _pump(tester, data, focus: focus, controller: controller);
      final RenderMarkdownParagraph p = _fastLeaf(tester, 'a\tb');
      final double unit = _metricsAt(p, 0).unit;
      expect(_fromLineStart(p, 2), moreOrLessEquals(8 * unit, epsilon: 0.01));
      expect(await _selectAllCopy(tester, focus), 'a\tb');
      final List<MarkdownTextMatch> found = controller.find('a\tb');
      expect(found, hasLength(1));
      controller.setHighlights(found, current: found.first);
      await tester.pump();
      expect(p.hasHighlight, isTrue);
      expect(_painted(p).join(), 'a\tb');
      expect(_fromLineStart(p, 2), moreOrLessEquals(8 * unit, epsilon: 0.01));
      // Mutation that fails this test: substitute spaces for the tab in the
      // span.
    });

    for (final ({String label, String data, MarkdownOptions options}) form
        in <({String label, String data, MarkdownOptions options})>[
          (
            label: 'a raw <code> under MarkdownOptions()',
            data: '<code>a\tb</code>',
            options: const MarkdownOptions(),
          ),
          (
            label: 'a raw <tt> under MarkdownOptions.github()',
            data: '<tt>a\tb</tt>',
            options: const MarkdownOptions.github(),
          ),
        ]) {
      testWidgets('${form.label} takes the code span\'s stop', (
        WidgetTester tester,
      ) async {
        final MarkdownDocument doc = const MarkdownEngine().parse(
          form.data,
          options: form.options,
        );
        final ParagraphNode paragraph = doc.blocks.single as ParagraphNode;
        expect(
          paragraph.children.whereType<TextNode>().map((TextNode n) => n.text),
          contains('a\tb'),
        );
        await _pump(tester, form.data, options: form.options);
        final RenderMarkdownParagraph p = _fastLeaf(tester, 'a\tb');
        final double unit = _metricsAt(p, 0).unit;
        expect(p.tables.codeTabOffsets, Int32List.fromList(<int>[1]));
        expect(_fromLineStart(p, 2), moreOrLessEquals(8 * unit, epsilon: 0.01));
        // Mutation that fails this test: no mark on the rich builder's text
        // span that holds a preserved tab.
      });
    }

    testWidgets('a tab in prose draws one space', (WidgetTester tester) async {
      await _pump(tester, 'a\tb');
      final RenderMarkdownParagraph p = _fastLeaf(tester, 'a b');
      expect(p.tables.hasCodeTabs, isFalse);
    });

    testWidgets('the cost: no pass without a tab, one extra layout per width', (
      WidgetTester tester,
    ) async {
      final String manual = File('../../doc/API_MANUAL.md').readAsStringSync();
      int before = debugCodeTabLayouts;
      await _pump(tester, manual);
      expect(find.byType(MarkdownView), findsOneWidget);
      expect(debugCodeTabLayouts - before, 0);

      before = debugCodeTabLayouts;
      await _pump(tester, '`a\tb`');
      expect(debugCodeTabLayouts - before, 2);
      final RenderMarkdownParagraph p = _fastLeaf(tester, 'a\tb');

      before = debugCodeTabLayouts;
      await _pump(tester, '`a\tb`');
      expect(debugCodeTabLayouts - before, 0);
      expect(identical(_fastLeaf(tester, 'a\tb'), p), isTrue);

      before = debugCodeTabLayouts;
      await _pump(tester, '`a\tb`', width: 300);
      expect(debugCodeTabLayouts - before, 2);

      // A find highlight at the same width lays the spaced text out again
      // without spacing it again.
      final MarkdownController controller = MarkdownController();
      addTearDown(controller.dispose);
      await _pump(tester, '`a\tb`', width: 300, controller: controller);
      final RenderMarkdownParagraph highlighted = _fastLeaf(tester, 'a\tb');
      before = debugCodeTabLayouts;
      final List<MarkdownTextMatch> found = controller.find('b');
      controller.setHighlights(found, current: found.first);
      await tester.pump();
      expect(highlighted.hasHighlight, isTrue);
      expect(debugCodeTabLayouts - before, 0);
      controller.clearHighlights();
      await tester.pump();

      // A span equal to the leaf's content span, but not the same one,
      // changes no layout.
      final FastMarkdownText widget = tester.widget<FastMarkdownText>(
        find.byWidgetPredicate(
          (Widget w) => w is FastMarkdownText && w.plainText == 'a\tb',
        ),
      );
      final InlineSpan equal = _copySpan(widget.textSpan!);
      expect(identical(equal, widget.textSpan), isFalse);
      before = debugCodeTabLayouts;
      p.updateContent(
        text: equal,
        plainText: widget.plainText,
        textAlign: widget.resolvedTextAlign,
        textDirection: widget.resolvedTextDirection,
        textScaler: widget.resolvedTextScaler,
        locale: widget.resolvedLocale,
        chrome: widget.chrome,
      );
      expect(p.debugNeedsLayout, isFalse);
      await tester.pump();
      expect(debugCodeTabLayouts - before, 0);
      // Mutations that fail this test: run the pass for every leaf; no
      // per-width check (the pass reruns at the same width); compare the
      // incoming span with the painter's spaced text in updateContent (the
      // second build lays out again).
    });

    testWidgets('the intrinsic sizes and the dry layout keep the spacing', (
      WidgetTester tester,
    ) async {
      await _pump(tester, '`\t\tz`');
      final RenderMarkdownParagraph p = _fastLeaf(tester, '\t\tz');
      final double unit = _metricsAt(p, 2).unit;
      final InlineSpan painted = p.paintedText;
      // The line starts with a tab, which the layout insets, so `z` is
      // measured from the paragraph's left edge.
      expect(_box(p, 2).left, moreOrLessEquals(16 * unit, epsilon: 0.01));
      expect(p.getDryLayout(p.constraints), p.size);
      expect(
        p.getDryBaseline(p.constraints, TextBaseline.alphabetic),
        moreOrLessEquals(p.directAlphabeticBaseline, epsilon: 0.01),
      );
      // Both tabs start the line's one word, so `z` ends at seventeen units
      // at every width.
      expect(
        p.getMaxIntrinsicWidth(double.infinity),
        moreOrLessEquals(17 * unit, epsilon: 0.01),
      );
      expect(
        p.getMinIntrinsicWidth(double.infinity),
        moreOrLessEquals(17 * unit, epsilon: 0.01),
      );
      expect(p.getMinIntrinsicHeight(0), p.size.height);
      expect(identical(p.paintedText, painted), isTrue);
      expect(_box(p, 2).left, moreOrLessEquals(16 * unit, epsilon: 0.01));
      // Mutations that fail this test: measure the intrinsic sizes on the
      // leaf's painter (its spaced text is replaced); read min-content from
      // the layout at no width limit.
    });

    testWidgets('a find highlight in a table cell spaces the tabs no more', (
      WidgetTester tester,
    ) async {
      final MarkdownController controller = MarkdownController();
      addTearDown(controller.dispose);
      const String data = '| `a\tb` | x |\n| --- | --- |\n';
      await _pump(tester, data, controller: controller);
      final RenderMarkdownParagraph p = _fastLeaf(tester, 'a\tb');
      final double unit = _metricsAt(p, 0).unit;
      expect(_fromLineStart(p, 2), moreOrLessEquals(8 * unit, epsilon: 0.01));
      final int before = debugCodeTabLayouts;
      final List<MarkdownTextMatch> found = controller.find('b');
      expect(found, hasLength(1));
      controller.setHighlights(found, current: found.first);
      await tester.pump();
      expect(p.hasHighlight, isTrue);
      expect(p.debugFindFillAt(2), _current);
      controller.clearHighlights();
      await tester.pump();
      expect(p.hasHighlight, isFalse);
      expect(debugCodeTabLayouts - before, 0);
      expect(_fromLineStart(p, 2), moreOrLessEquals(8 * unit, epsilon: 0.01));
      // Mutations that fail this test: clear the intrinsic widths of a run
      // whose code tabs take stops when a highlight is painted or cleared
      // (the table measures them again and the pass reruns); measure them on
      // the leaf's painter.
    });

    testWidgets('the chip fill covers the whole stop', (
      WidgetTester tester,
    ) async {
      await _pump(tester, '`a\tb`');
      final RenderMarkdownParagraph p = _fastLeaf(tester, 'a\tb');
      for (int i = 0; i < 3; i++) {
        expect(_styleAt(p.paintedText, i).backgroundColor, _chip);
      }
      final ui.TextBox a = _box(p, 0);
      final ui.TextBox tab = _box(p, 1);
      final ui.TextBox b = _box(p, 2);
      expect(tab.left, moreOrLessEquals(a.right, epsilon: 0.01));
      expect(tab.right, moreOrLessEquals(b.left, epsilon: 0.01));
      final double unit = _metricsAt(p, 0).unit;
      expect(tab.right - a.left, moreOrLessEquals(8 * unit, epsilon: 0.01));
      // Mutation that fails this test: give the tab leaf the paragraph's
      // style.
    });
  });

  group('inline-code tabs on the streaming canvas', () {
    testWidgets('one tab ends at eight units, as in the fast leaf', (
      WidgetTester tester,
    ) async {
      const String data = 'Lead.\n\n`a\tb`\n';
      final RenderMarkdownStreamingCanvas canvas = (await _stream(
        tester,
        data,
      ))!;
      final TextPainter tp = canvas.debugTextRunPainter('a\tb');
      final double unit = _canvasMetricsAt(tp, 0).unit;
      expect(_canvasFromLineStart(tp, 0), moreOrLessEquals(0, epsilon: 0.01));
      final double canvasStop = _canvasFromLineStart(tp, 2);
      expect(canvasStop, moreOrLessEquals(8 * unit, epsilon: 0.01));

      await _pump(tester, data);
      expect(
        _fromLineStart(_fastLeaf(tester, 'a\tb'), 2),
        moreOrLessEquals(canvasStop, epsilon: 0.01),
      );
      // Mutation that fails this test: lay the canvas paragraph's painter
      // out with layout (the tab draws one glyph).
    });

    testWidgets('a paragraph that grows keeps the stop on its reused painter', (
      WidgetTester tester,
    ) async {
      final StreamingMarkdownController stream = StreamingMarkdownController();
      addTearDown(stream.dispose);
      stream.append('Lead.\n\n`a\tb` x');
      await tester.pumpWidget(_streamingView(stream));
      await tester.pump();
      final RenderMarkdownStreamingCanvas canvas = tester
          .renderObject<RenderMarkdownStreamingCanvas>(
            find.byType(MarkdownStreamingCanvasLeaf),
          );
      final TextPainter first = canvas.debugTextRunPainter('a\tb x');
      final double unit = _canvasMetricsAt(first, 0).unit;
      expect(
        _canvasFromLineStart(first, 2),
        moreOrLessEquals(8 * unit, epsilon: 0.01),
      );

      stream.append(' y');
      await tester.pump();
      final TextPainter grown = canvas.debugTextRunPainter('a\tb x y');
      expect(grown, same(first));
      expect(
        _canvasFromLineStart(grown, 2),
        moreOrLessEquals(8 * unit, epsilon: 0.01),
      );
      // Mutation that fails this test: lay a reused painter out with layout
      // (the grown paragraph draws the tab as one glyph).
    });

    for (final ({String label, String data, String text, int at}) form
        in <({String label, String data, String text, int at})>[
          (
            label: 'a heading',
            data: 'Lead.\n\n# x `\tq`\n',
            text: 'x \tq',
            at: 3,
          ),
          (
            label: 'a quoted paragraph',
            data: 'Lead.\n\n> `a\tb`\n',
            text: 'a\tb',
            at: 2,
          ),
        ]) {
      testWidgets('${form.label} takes the widget path\'s stop', (
        WidgetTester tester,
      ) async {
        final RenderMarkdownStreamingCanvas canvas = (await _stream(
          tester,
          form.data,
        ))!;
        final TextPainter tp = canvas.debugTextRunPainter(form.text);
        final ({double unit, double halfCh, double tabAdvance}) m =
            _canvasMetricsAt(tp, form.at);
        final double x = _canvasFromLineStart(tp, form.at - 1);
        final double stop = nextCodeTabStop(x, m.unit, m.halfCh);
        expect(stop % (8 * m.unit), moreOrLessEquals(0, epsilon: 0.01));
        final double canvasStop = _canvasFromLineStart(tp, form.at);
        expect(canvasStop, moreOrLessEquals(stop, epsilon: 0.01));

        await _pump(tester, form.data);
        expect(
          _fromLineStart(_fastLeaf(tester, form.text), form.at),
          moreOrLessEquals(canvasStop, epsilon: 0.01),
        );
        // Mutation that fails the heading case: run the pass only in the
        // canvas paragraph arm.
      });
    }

    testWidgets('two tabs: the second ends at sixteen units', (
      WidgetTester tester,
    ) async {
      final RenderMarkdownStreamingCanvas canvas = (await _stream(
        tester,
        'Lead.\n\n`\t\tz`\n',
      ))!;
      final TextPainter tp = canvas.debugTextRunPainter('\t\tz');
      final double unit = _canvasMetricsAt(tp, 2).unit;
      expect(
        _canvasBox(tp, 2).left,
        moreOrLessEquals(16 * unit, epsilon: 0.01),
      );
      // Mutation that fails this test: space a tab that starts its line as
      // stop - x - bare (pass lineStartInset: false), which leaves the line
      // start's inset out of the first tab's spacing.
    });

    testWidgets('a table whose cell holds a tab is drawn by the widget path', (
      WidgetTester tester,
    ) async {
      const String withTab = 'Lead.\n\n| `a\tb` | x |\n| --- | --- |\n';
      expect(await _stream(tester, withTab), isNull);
      final RenderMarkdownParagraph p = _fastLeaf(tester, 'a\tb');
      final double unit = _metricsAt(p, 0).unit;
      expect(_fromLineStart(p, 2), moreOrLessEquals(8 * unit, epsilon: 0.01));

      const String withoutTab = 'Lead.\n\n| `a b` | x |\n| --- | --- |\n';
      final RenderMarkdownStreamingCanvas? canvas = await _stream(
        tester,
        withoutTab,
      );
      expect(canvas, isNotNull);
      expect(canvas!.debugTextRuns.map((r) => r.plainText), contains('a b'));
      // Mutation that fails this test: drop the tab check from the table
      // arm of isCanvasSupportedBlock (the canvas draws the tab as one
      // glyph).
    });

    for (final ({String label, String data}) form
        in <({String label, String data})>[
          (
            label: 'a body cell under a header with no tab',
            data: 'Lead.\n\n| k | x |\n| --- | --- |\n| `a\tb` | y |\n',
          ),
          (
            label: 'a cell whose code span sits inside strong emphasis',
            data: 'Lead.\n\n| **`a\tb`** | x |\n| --- | --- |\n',
          ),
          (
            label: 'a cell whose code span sits inside emphasis',
            data: 'Lead.\n\n| k |\n| --- |\n| *`a\tb`* |\n',
          ),
        ]) {
      testWidgets('a table with a tab in ${form.label} leaves the canvas', (
        WidgetTester tester,
      ) async {
        expect(await _stream(tester, form.data), isNull);
        final RenderMarkdownParagraph p = _fastLeaf(tester, 'a\tb');
        final double unit = _metricsAt(p, 0).unit;
        expect(_fromLineStart(p, 2), moreOrLessEquals(8 * unit, epsilon: 0.01));
        // Mutations that fail this test: drop the body-row tab check from
        // the table arm of isCanvasSupportedBlock (the body cell case); drop
        // the emphasis cases from its code-tab walk (the emphasis cases).
      });
    }

    testWidgets('the cost: a stream with no tab runs no pass', (
      WidgetTester tester,
    ) async {
      const List<String> chunks = <String>[
        '# Hybrid Mixed-Content ',
        'Stream\n\n\$\$\n\\int_{0}^{\\infty} e^{-x^2}\\,dx = ',
        '\\frac{\\sqrt{\\pi}}{2}\n\$\$\n\n',
        '```mermaid\nflowchart LR\n  S["Settled Sliver"] --> ',
        'T["Tail Canvas"]\n```\n\n',
        '> [!TIP]\n> Settled math, Mermaid, and alert blocks stay frozen ',
        'while trailing prose streams incrementally.\n\n',
        'Trailing ',
        'prose ',
        '`tokens` ',
        'stream ',
        'into ',
        'the ',
        'dedicated ',
        'tail ',
        'canvas ',
        'without ',
        'rebuilding ',
        'settled ',
        'widgets.\n\n',
        '- Preserves ',
        'frozen **TexMath** ',
        'and **VectorGraphic** ',
        'render objects\n',
        '- Keeps ',
        '`selection` ',
        'continuous ',
        'across ',
        'slivers.\n',
        '\nA closing paragraph.\n',
      ];
      expect(chunks, hasLength(30));
      final StreamingMarkdownController stream = StreamingMarkdownController();
      addTearDown(stream.dispose);
      await tester.pumpWidget(_streamingView(stream));
      final int before = debugCodeTabLayouts;
      int canvasFrames = 0;
      for (final String chunk in chunks) {
        stream.append(chunk);
        await tester.pump();
        if (find.byType(MarkdownStreamingCanvasLeaf).evaluate().isNotEmpty) {
          canvasFrames++;
        }
      }
      expect(canvasFrames, greaterThan(0));
      expect(debugCodeTabLayouts - before, 0);
      stream.finish();
      await tester.pump();
      expect(debugCodeTabLayouts - before, 0);
      // Mutation that fails this test: run the pass on every canvas
      // paragraph.
    });
  });

  group('inline-code tabs in rich runs', () {
    final MarkdownBuilderDelegates links = MarkdownBuilderDelegates(
      onTapLink: (String _, String? _) {},
    );

    testWidgets('a run with a live link is a flow text that takes the stop', (
      WidgetTester tester,
    ) async {
      debugResetRichParagraphsWithCodeTabs();
      await _pump(tester, '`a\tb` [link](u)', delegates: links);
      final RenderObject flow = _textLeafHolding(tester, 'a\tb');
      expect(flow, isA<RenderMarkdownFlowText>());
      final double unit = _unitIn(flow, 0);
      expect(_xInLine(flow, 0), moreOrLessEquals(0, epsilon: 0.01));
      expect(_xInLine(flow, 2), moreOrLessEquals(8 * unit, epsilon: 0.01));

      // A link with no action makes no recognizer, so the run is the fast
      // leaf, which takes the same stop.
      await _pump(tester, '`a\tb` [link](u)');
      final RenderObject fast = _textLeafHolding(tester, 'a\tb');
      expect(fast, isA<RenderMarkdownParagraph>());
      expect(_xInLine(fast, 2), moreOrLessEquals(8 * unit, epsilon: 0.01));
      expect(debugRichParagraphsWithCodeTabs, 0);
      // Mutation that fails this test: no pass in the flow text's single
      // band (the tab draws one glyph).
    });

    for (final ({String label, String withTab, String withoutTab, bool keycap})
        form
        in <({String label, String withTab, String withoutTab, bool keycap})>[
          (
            label: 'a paragraph with a live link',
            withTab: '`a\tb` [link](u)',
            withoutTab: '`a b` [link](u)',
            keycap: false,
          ),
          (
            label: 'a paragraph with a keycap',
            withTab: '<kbd>K</kbd> `a\tb`',
            withoutTab: '<kbd>K</kbd> `a b`',
            keycap: true,
          ),
          (
            label: 'a heading with a live link',
            withTab: '# `a\tb` [l](u)',
            withoutTab: '# `a b` [l](u)',
            keycap: false,
          ),
          (
            label: 'a table cell with a live link',
            withTab: '| `a\tb` [l](u) |\n| --- |\n',
            withoutTab: '| `a b` [l](u) |\n| --- |\n',
            keycap: false,
          ),
        ]) {
      testWidgets('${form.label} draws a tab with the flow text only', (
        WidgetTester tester,
      ) async {
        debugResetRichParagraphsWithCodeTabs();
        await _pump(tester, form.withTab, delegates: links);
        expect(tester.takeException(), isNull);
        final RenderObject flow = _textLeafHolding(tester, 'a\tb');
        expect(flow, isA<RenderMarkdownFlowText>());
        final String text = _layoutText(flow);
        final int tab = text.indexOf('a\tb') + 1;
        final double unit = _unitIn(flow, tab - 1);
        final ({double unit, double halfCh, double tabAdvance}) m =
            codeTabMetricsOf(
              _styleAt(_spanOf(flow), tab - 1),
              markdownTextLayoutOf(flow)!.textScaler,
            );
        final double x = _xInLine(flow, tab);
        final double stop = nextCodeTabStop(x, unit, m.halfCh);
        expect(stop % (8 * unit), moreOrLessEquals(0, epsilon: 0.01));
        expect(_xInLine(flow, tab + 1), moreOrLessEquals(stop, epsilon: 0.01));
        final int keycap = text.indexOf(markdownPlaceholderCharacter);
        expect(keycap >= 0, form.keycap);
        if (form.keycap) {
          // The keycap is laid out before the pass measures: its placeholder
          // is the keycap's width, which puts the tab past it.
          final double width = tester
              .getSize(
                find
                    .ancestor(
                      of: find.text('K', findRichText: true),
                      matching: find.byType(Container),
                    )
                    .first,
              )
              .width;
          expect(width, greaterThan(0));
          final ui.TextBox box = markdownTextLayoutOf(flow)!
              .boxesForRange(keycap, keycap + 1)
              .first;
          expect(box.right - box.left, moreOrLessEquals(width, epsilon: 0.01));
          expect(x, greaterThan(width));
        }

        await _pump(tester, form.withoutTab, delegates: links);
        expect(tester.takeException(), isNull);
        final RenderObject rich = _textLeafHolding(tester, 'a b');
        expect(rich, isA<RenderParagraph>());
        expect(rich, isNot(isA<RenderMarkdownFlowText>()));
        expect(debugRichParagraphsWithCodeTabs, 0);
        // Mutations that fail this test: build the run in the inline text
        // state without inlineRunLeafOf (the rich paragraph's assertion
        // fires); route every rich run to the flow text (the runs without a
        // tab build a flow text); give the heading's run its own leaf choice
        // (the heading case fails).
      });
    }

    // An empty link with an action makes a tap recognizer and no control,
    // so its run has neither an inline widget nor a control: only the
    // recognizer keeps it off the fast leaf, whose render box takes no tap.
    for (final ({String label, String data, MarkdownOptions options}) form
        in <({String label, String data, MarkdownOptions options})>[
          (
            label: 'a paragraph',
            data: '`a{}b` [](u)',
            options: const MarkdownOptions(),
          ),
          (
            label: 'a keycap',
            data: 'xy <kbd>`a{}b` [](u)</kbd>',
            options: const MarkdownOptions.github(),
          ),
          (
            label: 'a custom abbreviation label',
            data: 'xy <abbr title="t">`a{}b` [](u)</abbr>',
            options: const MarkdownOptions(),
          ),
        ]) {
      testWidgets('${form.label} whose run has only a tap recognizer draws a '
          'tab with the flow text only', (WidgetTester tester) async {
        final MarkdownBuilderDelegates delegates = MarkdownBuilderDelegates(
          onTapLink: (String _, String? _) {},
          abbrBuilder: (BuildContext _, AbbrInlineNode _, Widget child) =>
              child,
        );
        debugResetRichParagraphsWithCodeTabs();
        await _pump(
          tester,
          form.data.replaceAll('{}', '\t'),
          options: form.options,
          delegates: delegates,
        );
        expect(tester.takeException(), isNull);
        final RenderObject flow = _textLeafHolding(tester, 'a\tb');
        expect(flow, isA<RenderMarkdownFlowText>());
        final RenderMarkdownFlowText box = flow as RenderMarkdownFlowText;
        expect(box.tables.controls, isEmpty);
        final int tab = _layoutText(box).indexOf('a\tb') + 1;
        final double unit = _unitIn(box, tab - 1);
        expect(_xInLine(box, tab - 1), moreOrLessEquals(0, epsilon: 0.01));
        expect(
          _xInLine(box, tab + 1),
          moreOrLessEquals(8 * unit, epsilon: 0.01),
        );

        await _pump(
          tester,
          form.data.replaceAll('{}', ' '),
          options: form.options,
          delegates: delegates,
        );
        expect(tester.takeException(), isNull);
        final RenderObject rich = _textLeafHolding(tester, 'a b');
        expect(rich, isA<RenderParagraph>());
        expect(rich, isNot(isA<RenderMarkdownFlowText>()));
        expect(debugRichParagraphsWithCodeTabs, 0);
        // Mutations that fail this test: route only runs with an inline
        // widget or a control to the flow text (the paragraph's run mounts a
        // rich paragraph with tab offsets and its assertion fires); count no
        // recognizer for the keycap's run or the label's run (that run is a
        // fast leaf whose render box takes no tap).
      });
    }

    testWidgets('a rich paragraph given tab offsets fails its assertion', (
      WidgetTester tester,
    ) async {
      await _pump(tester, '`a b` [](u)', delegates: links);
      final RenderObject rich = _textLeafHolding(tester, 'a b');
      expect(rich, isA<RenderParagraph>());
      expect(rich, isNot(isA<RenderMarkdownParagraph>()));
      expect(rich, isNot(isA<RenderMarkdownFlowText>()));
      debugResetRichParagraphsWithCodeTabs();
      final InlineRunTables tabs = InlineRunTables(
        codeTabOffsets: Int32List.fromList(<int>[1]),
      );
      // The tables setter of the rich paragraph, which no public type
      // declares.
      expect(() => (rich as dynamic).tables = tabs, throwsAssertionError);
      expect(debugRichParagraphsWithCodeTabs, 1);
      expect(() => (rich as dynamic).tables = tabs, throwsAssertionError);
      expect(debugRichParagraphsWithCodeTabs, 1);
      // Mutations that fail this test: drop the assertion from the tables
      // setter (nothing throws); count a paragraph each time it is given
      // tab offsets (the count is 2).
    });

    testWidgets('a footnote inline group holding a tab is a flow text', (
      WidgetTester tester,
    ) async {
      debugResetRichParagraphsWithCodeTabs();
      await _pump(tester, 'Ref[^1]\n\n[^1]: - `a\tb`\n      - b\n');
      expect(tester.takeException(), isNull);
      final RenderObject flow = _textLeafHolding(tester, 'a\tb');
      expect(flow, isA<RenderMarkdownFlowText>());
      expect(
        (flow as MarkdownTextLeaf).leafText,
        'a\tb$markdownPlaceholderCharacter',
      );
      final double unit = _unitIn(flow, 0);
      expect(_xInLine(flow, 2), moreOrLessEquals(8 * unit, epsilon: 0.01));
      expect(debugRichParagraphsWithCodeTabs, 0);
      // Mutation that fails this test: build the group's leaf outside
      // inlineRunLeafOf (the rich paragraph's assertion fires).
    });

    // Under MarkdownOptions() a keycap keeps its text as written, so
    // `` `a\tb` `` in it is no code span and `<code>` no preserve region:
    // those inputs hold no tab that takes a stop and are not cases here.
    String describe(MarkdownInlineNode n) => switch (n) {
      CodeSpanNode() => 'code ${n.code}',
      TextNode() => 'text ${n.text}',
      RawHtmlInlineNode() => 'raw ${n.html}',
      _ => '${n.runtimeType}',
    };
    for (final ({String data, List<String> keycap}) form
        in <({String data, List<String> keycap})>[
          (data: 'xy <kbd>`a\tb`</kbd>', keycap: <String>['code a\tb']),
          (
            data: 'xy <kbd><code>a\tb</code></kbd>',
            keycap: <String>['raw <code>', 'text a\tb', 'raw </code>'],
          ),
        ]) {
      final String data = form.data;
      testWidgets(
        'a keycap holding ${data.replaceAll('\t', r'\t')} takes the stop '
        'from its own edge',
        (WidgetTester tester) async {
          const MarkdownOptions options = MarkdownOptions.github();
          final ParagraphNode paragraph =
              const MarkdownEngine().parse(data, options: options).blocks.single
                  as ParagraphNode;
          final KbdInlineNode kbd = paragraph.children
              .whereType<KbdInlineNode>()
              .single;
          expect(kbd.children.map(describe), form.keycap);

          debugResetRichParagraphsWithCodeTabs();
          await _pump(tester, data, options: options);
          expect(tester.takeException(), isNull);
          final RenderObject leaf = _textLeafHolding(tester, 'a\tb');
          expect(leaf, isA<RenderMarkdownParagraph>());
          final RenderMarkdownParagraph p = leaf as RenderMarkdownParagraph;
          expect(p.leafText, 'a\tb');
          expect(p.tables.codeTabOffsets, Int32List.fromList(<int>[1]));
          final double unit = _metricsAt(p, 0).unit;
          // The keycap's starting content edge is its leaf's left edge,
          // inside its padding, and it starts past the paragraph's edge by
          // other than a multiple of the stop interval.
          final RenderObject outer = _textLeafHolding(
            tester,
            'xy $markdownPlaceholderCharacter',
          );
          final double edge =
              p.localToGlobal(Offset.zero).dx -
              (outer as RenderBox).localToGlobal(Offset.zero).dx;
          expect(edge, greaterThan(0));
          expect(edge % (8 * unit), isNot(moreOrLessEquals(0, epsilon: 0.5)));
          expect(_fromLineStart(p, 0), moreOrLessEquals(0, epsilon: 0.01));
          expect(
            _fromLineStart(p, 2),
            moreOrLessEquals(8 * unit, epsilon: 0.01),
          );
          // A width change lays the keycap out again where it sits.
          await _pump(tester, data, options: options, width: 500);
          final RenderMarkdownParagraph again =
              _textLeafHolding(tester, 'a\tb') as RenderMarkdownParagraph;
          expect(
            _fromLineStart(again, 2),
            moreOrLessEquals(8 * unit, epsilon: 0.01),
          );
          expect(debugRichParagraphsWithCodeTabs, 0);
          // Mutations that fail this test: build the keycap's leaf with no
          // carrier (the tab draws one glyph); measure the stop from the
          // paragraph's edge (it moves by the keycap's start).
        },
      );
    }

    testWidgets('a custom abbreviation label holding a tab takes the stop', (
      WidgetTester tester,
    ) async {
      debugResetRichParagraphsWithCodeTabs();
      await _pump(
        tester,
        'xy <abbr title="t">`a\tb`</abbr>',
        delegates: MarkdownBuilderDelegates(
          abbrBuilder: (BuildContext _, AbbrInlineNode _, Widget child) =>
              child,
        ),
      );
      expect(tester.takeException(), isNull);
      final RenderObject leaf = _textLeafHolding(tester, 'a\tb');
      expect(leaf, isA<RenderMarkdownParagraph>());
      final RenderMarkdownParagraph p = leaf as RenderMarkdownParagraph;
      final double unit = _metricsAt(p, 0).unit;
      expect(_fromLineStart(p, 2), moreOrLessEquals(8 * unit, epsilon: 0.01));
      expect(debugRichParagraphsWithCodeTabs, 0);
      // Mutation that fails this test: build the label's leaf outside
      // inlineRunLeafOf (the rich paragraph's assertion fires).
    });

    testWidgets(
      'a selection and a find highlight on a flow text survive a width change',
      (WidgetTester tester) async {
        _mockClipboard();
        const String data = 'word word `a\tq` [link](u)';
        final FocusNode focus = FocusNode();
        addTearDown(focus.dispose);
        final MarkdownController controller = MarkdownController();
        addTearDown(controller.dispose);
        Future<void> pumpAt(double width) => _pump(
          tester,
          data,
          width: width,
          focus: focus,
          controller: controller,
          delegates: links,
        );
        await pumpAt(400);
        final RenderObject flow = _textLeafHolding(tester, 'a\tq');
        expect(flow, isA<RenderMarkdownFlowText>());
        final RenderMarkdownFlowText box = flow as RenderMarkdownFlowText;
        final int q = 'word word a\t'.length;
        final double wide = _xInLine(box, q);

        expect(await _selectAllCopy(tester, focus), 'word word a\tq link');
        await pumpAt(170);
        expect(identical(_textLeafHolding(tester, 'a\tq'), box), isTrue);
        expect(_xInLine(box, q), isNot(moreOrLessEquals(wide)));
        expect(await _copy(tester, focus), 'word word a\tq link');

        // A drag over the paragraph, then the width changes back.
        final Offset origin = box.localToGlobal(Offset.zero);
        final TestGesture g = await tester.createGesture(
          kind: PointerDeviceKind.mouse,
        );
        await g.down(origin + const Offset(1, 5));
        await tester.pump();
        await g.moveTo(
          origin + Offset(box.size.width - 1, box.size.height - 2),
        );
        await tester.pump();
        await g.up();
        await tester.pump();
        final String dragged = await _copy(tester, focus);
        expect(dragged, contains('a\tq'));
        await pumpAt(400);
        expect(_xInLine(box, q), moreOrLessEquals(wide, epsilon: 0.01));
        expect(await _copy(tester, focus), dragged);

        final List<MarkdownTextMatch> found = controller.find('q');
        expect(found, hasLength(1));
        controller.setHighlights(found, current: found.first);
        await tester.pump();
        expect(box.hasHighlight, isTrue);
        expect(box.debugFindFillAt(q), _current);
        await pumpAt(170);
        expect(box.hasHighlight, isTrue);
        expect(box.debugFindFillAt(q), _current);
        expect(box.debugFindFillAt(q - 2), isNull);
        // Mutations that fail this test: tell the flow text's fragments to
        // start afresh when its tabs are spaced again (the selection is
        // lost); drop the stored highlight request on re-spacing (the
        // highlight disappears).
      },
    );

    testWidgets('the guide builds no flow text and spaces no tab', (
      WidgetTester tester,
    ) async {
      final String manual = File('../../doc/API_MANUAL.md').readAsStringSync();
      debugResetRichParagraphsWithCodeTabs();
      final int before = debugCodeTabLayouts;
      // Live links make the guide's linked runs rich runs; the tall view
      // builds its first screens.
      tester.view.physicalSize = const Size(800, 4000);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      await _pump(tester, manual, height: 4000, delegates: links);
      expect(debugCodeTabLayouts - before, 0);
      int fast = 0;
      int rich = 0;
      int flow = 0;
      for (final RenderObject ro in tester.allRenderObjects) {
        if (ro is RenderMarkdownParagraph) {
          fast++;
        } else if (ro is RenderMarkdownFlowText) {
          flow++;
        } else if (ro is RenderParagraph) {
          rich++;
        }
      }
      expect((fast: fast, rich: rich, flow: flow), _guideLeaves);
      expect(debugRichParagraphsWithCodeTabs, 0);
      // Mutation that fails this test: route a run with no tab to the flow
      // text.
    });
  });

  group('the carrier and the build gate', () {
    test('codeTabOffsets is a column of the carrier', () {
      final InlineRunTables tabs = InlineRunTables(
        codeTabOffsets: Int32List.fromList(<int>[1]),
      );
      expect(tabs == InlineRunTables.empty, isFalse);
      expect(tabs.hashCode == InlineRunTables.empty.hashCode, isFalse);
      expect(tabs.isEmpty, isTrue);
      expect(tabs.hasCodeTabs, isTrue);
      expect(
        tabs == InlineRunTables(codeTabOffsets: Int32List.fromList(<int>[1])),
        isTrue,
      );
      // Mutation that fails this test: leave codeTabOffsets out of ==.
    });

    testWidgets('the fast builder records each tab of a code span', (
      WidgetTester tester,
    ) async {
      await tester.pumpWidget(
        MaterialApp(home: Builder(builder: (_) => const SizedBox())),
      );
      final MarkdownThemeData theme = MarkdownThemeData.fromTheme(
        tester.element(find.byType(SizedBox)),
      );
      Int32List? offsetsOf(String source) => buildFastSimpleInlineSpan(
        (const MarkdownEngine().parse(source).blocks.single as ParagraphNode)
            .children,
        const TextStyle(fontSize: 16),
        theme,
      ).codeTabOffsets;
      expect(offsetsOf('`a\tb`'), Int32List.fromList(<int>[1]));
      expect(offsetsOf('`ab`'), isNull);
      expect(offsetsOf('x *y* `a\tb\tc`'), Int32List.fromList(<int>[5, 7]));
    });

    testWidgets('the rich builder records layout offsets', (
      WidgetTester tester,
    ) async {
      // The keycap is a placeholder and the Arabic letters before it make the
      // run flank it with two inserted marks, so the tab's layout offset is
      // three past its offset in the content text before them.
      await _pump(tester, 'Hello مرحبا <kbd>x</kbd> שלום `a\tb`');
      final RenderObject leaf = _textLeafHolding(tester, 'a\tb');
      expect(leaf, isA<RenderMarkdownFlowText>());
      final InlineRunTables tables = (leaf as RenderMarkdownFlowText).tables;
      final String layoutText = _layoutText(leaf);
      final String contentText = leaf.leafText;
      expect(tables.insertedOffsets, isNotNull);
      expect(
        tables.codeTabOffsets,
        Int32List.fromList(<int>[layoutText.indexOf('\t')]),
      );
      expect(
        layoutText.indexOf('\t') - contentText.indexOf('\t'),
        tables.insertedOffsets!.length,
      );
      // Mutation that fails this test: record the content offset instead of
      // the layout offset in the rich walk.
    });
  });
}
