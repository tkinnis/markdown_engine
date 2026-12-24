// The flow text: a paragraph or heading that holds a floated image
// (`img align="left|right"`) under `MarkdownOptions.github()` lays its lines
// out in bands beside the float, compared with Chrome's layout of GitHub's
// markup in Ahem at 16 px (test/fixtures/chrome/float_layout_chrome.json).
//
// Each test names the mutation that fails it.
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';
import 'dart:ui' as ui show Image, LineMetrics;

import 'package:flutter/gestures.dart' show PointerDeviceKind;
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart'
    show LogicalKeyboardKey, MethodCall, SystemChannels;
import 'package:flutter_test/flutter_test.dart';
// ignore: implementation_imports
import 'package:markdown_engine/src/drawn_inline.dart' show AtomKind;
import 'package:markdown_engine_flutter/markdown_engine_flutter.dart';
// ignore: implementation_imports
import 'package:markdown_engine_flutter/src/fast_text.dart'
    show
        MarkdownFlowText,
        MarkdownTextLeaf,
        RenderMarkdownFlowText,
        debugFlowTextInstances,
        RenderHorizontalOverflowBox,
        debugResetFlowTextInstances,
        markdownTextLeafOf;
// ignore: implementation_imports
import 'package:markdown_engine_flutter/src/find_highlight.dart'
    show MarkdownFindPaint, MarkdownFindPass, resolveMarkdownSurface;
// ignore: implementation_imports
import 'package:markdown_engine_flutter/src/float_flow.dart'
    show debugFlowConstraintsCreated, debugResetFlowConstraintsCreated;
// ignore: implementation_imports
import 'package:markdown_engine_flutter/src/rendered_alignment.dart'
    show
        alignLeavesToRenderedText,
        atomKindOfPlaceholder,
        markdownPlaceholderCharacter;

import '../../../tool/src/benchmark_workloads.dart'
    show buildK56DocumentFixture;

const String _png =
    'data:image/png;base64,iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADU'
    'lEQVR42mNkYPhfDwAChwGA60e6kgAAAABJRU5ErkJggg==';

const MarkdownOptions _github = MarkdownOptions.github(
  urlPolicy: MarkdownUrlPolicy.strict(allowSafeImageDataUrls: true),
);

/// The Chrome measurements of GitHub's markup for the float cases.
final Map<String, Object?> _fixture = () {
  const String fromPackage = 'test/fixtures/chrome/float_layout_chrome.json';
  File file = File(fromPackage);
  if (!file.existsSync()) {
    file = File('packages/markdown_engine_flutter/$fromPackage');
  }
  return jsonDecode(file.readAsStringSync()) as Map<String, Object?>;
}();

Map<String, Object?> _case(String name) => (_fixture['cases']! as List<Object?>)
    .cast<Map<String, Object?>>()
    .singleWhere((Map<String, Object?> c) => c['name'] == name);

/// The case's Markdown with its image sources as data URLs.
String _markdownOf(Map<String, Object?> c) => (c['markdown']! as String)
    .replaceAll(RegExp(r'src="[a-z]\.png"'), 'src="$_png"');

Rect _rect(Object? raw) {
  final List<double> v = <double>[
    for (final Object? n in raw! as List<Object?>) (n! as num).toDouble(),
  ];
  return Rect.fromLTWH(v[0], v[1], v[2], v[3]);
}

Rect _image(Map<String, Object?> c, String name) =>
    _rect((c['images']! as Map<String, Object?>)[name]);

/// The fixture's lines of [name]: each line's leftmost glyph x, glyph top
/// and rightmost glyph right.
List<List<double>> _lines(
  Map<String, Object?> c,
  String name,
) => <List<double>>[
  for (final Object? line
      in (c['lines']! as Map<String, Object?>)[name]! as List<Object?>)
    <double>[
      for (final Object? n in line! as List<Object?>) (n! as num).toDouble(),
    ],
];

/// The fixture's type: Ahem at 16 px and the stylesheet's line height.
MarkdownThemeData _theme({double? floatGap}) =>
    const MarkdownThemeData.light().copyWith(
      fontFamily: 'Ahem',
      codeFontFamily: 'Ahem',
      fontSize: 16.0,
      lineHeight: 1.5,
      blockSpacing: 16.0,
      blockMetrics: floatGap == null
          ? null
          : const MarkdownBlockMetrics().copyWith(floatGap: floatGap),
    );

/// Pumps [source] in a view [width] wide, with no ambient letter spacing,
/// in [direction].
Future<void> _pump(
  WidgetTester tester,
  String source, {
  double width = 600,
  MarkdownThemeData? theme,
  MarkdownOptions options = _github,
  TextDirection direction = TextDirection.ltr,
  MarkdownController? controller,
  GlobalKey? boundary,
  MarkdownBuilderDelegates delegates = const MarkdownBuilderDelegates(),
  bool selectable = true,
}) async {
  await tester.binding.setSurfaceSize(const Size(800, 1200));
  addTearDown(() => tester.binding.setSurfaceSize(null));
  await tester.pumpWidget(
    MaterialApp(
      home: Scaffold(
        body: Directionality(
          textDirection: direction,
          child: DefaultTextStyle(
            style: const TextStyle(),
            child: Align(
              alignment: Alignment.topLeft,
              child: SizedBox(
                width: width,
                height: 1000.0,
                child: RepaintBoundary(
                  key: boundary,
                  child: MarkdownView(
                    source,
                    key: UniqueKey(),
                    theme: theme ?? _theme(),
                    options: options,
                    controller: controller,
                    delegates: delegates,
                    selectable: selectable,
                    padding: EdgeInsets.zero,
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
  expect(tester.takeException(), isNull);
}

List<RenderMarkdownFlowText> _flowTexts(WidgetTester tester) =>
    (Set<RenderObject>.identity()..addAll(tester.allRenderObjects))
        .whereType<RenderMarkdownFlowText>()
        .toList();

/// The global origin of the view's content.
Offset _viewOrigin(WidgetTester tester) =>
    tester.getTopLeft(find.byType(MarkdownView));

/// The rectangle of [box]'s float [index], relative to the view.
Rect _floatRect(WidgetTester tester, RenderMarkdownFlowText box, int index) {
  final Rect local = box.placedFloats.floats[index].imageRect;
  return local.shift(box.localToGlobal(Offset.zero) - _viewOrigin(tester));
}

/// [box]'s lines relative to the view, as the fixture measures them: each
/// line's leftmost glyph x, its glyphs' top and its rightmost glyph right,
/// from the boxes of the glyphs that are not white space.
List<List<double>> _flowLines(WidgetTester tester, RenderMarkdownFlowText box) {
  final Offset origin = box.localToGlobal(Offset.zero) - _viewOrigin(tester);
  final String text = box.leafText;
  final Map<double, List<double>> byTop = <double, List<double>>{};
  for (int i = 0; i < text.length; i++) {
    if (text[i].trim().isEmpty || text[i] == '\uFFFC') {
      continue;
    }
    final Rect? glyph = box.textRangeRect(i, i + 1);
    if (glyph == null || glyph.width == 0) {
      continue;
    }
    final Rect r = glyph.shift(origin);
    final double top = (r.top * 100).round() / 100;
    final List<double>? line = byTop[top];
    if (line == null) {
      byTop[top] = <double>[r.left, top, r.right];
    } else {
      line[0] = line[0] < r.left ? line[0] : r.left;
      line[2] = line[2] > r.right ? line[2] : r.right;
    }
  }
  final List<double> tops = byTop.keys.toList()..sort();
  return <List<double>>[for (final double top in tops) byTop[top]!];
}

/// The tops of [box]'s lines relative to the view.
List<double> _lineTops(WidgetTester tester, RenderMarkdownFlowText box) {
  final double dy = box.localToGlobal(Offset.zero).dy - _viewOrigin(tester).dy;
  return <double>[
    for (final ui.LineMetrics line in box.textLayout.lineMetrics)
      dy + line.baseline - line.ascent,
  ];
}

/// The half-leading above an Ahem glyph in a fixture line: the glyph top
/// less this is the line's top.
const double _fixtureHalfLeading = (16.0 * 1.5 - 16.0) / 2;

/// The flow text whose leaf text holds [text].
RenderMarkdownFlowText _flowHolding(WidgetTester tester, String text) =>
    _flowTexts(
      tester,
    ).singleWhere((RenderMarkdownFlowText box) => box.leafText.contains(text));

/// The rectangle, relative to the view, of the glyph at content [offset].
Rect _glyph(WidgetTester tester, RenderMarkdownFlowText box, int offset) => box
    .textRangeRect(offset, offset + 1)!
    .shift(box.localToGlobal(Offset.zero) - _viewOrigin(tester));

Future<Uint8List> _pixels(WidgetTester tester, GlobalKey key) async {
  final RenderRepaintBoundary boundary =
      key.currentContext!.findRenderObject()! as RenderRepaintBoundary;
  final ByteData bytes = (await tester.runAsync<ByteData?>(() async {
    final ui.Image image = await boundary.toImage();
    final ByteData? data = await image.toByteData();
    image.dispose();
    return data;
  }))!;
  return bytes.buffer.asUint8List();
}

/// The colour of the pixel at [at] in [pixels], a capture of the view.
Color _pixel(WidgetTester tester, Uint8List pixels, GlobalKey key, Offset at) {
  final RenderBox box = key.currentContext!.findRenderObject()! as RenderBox;
  final int width = box.size.width.round();
  final int i = (at.dy.floor() * width + at.dx.floor()) * 4;
  return Color.fromARGB(pixels[i + 3], pixels[i], pixels[i + 1], pixels[i + 2]);
}

/// The view's text colour, which Ahem glyphs fill their em box with.
final Color _ink = _theme().foreground;

/// The stop interval of a tab in inline code in a paragraph with no float:
/// how far the first stop of `` `a\tb` `` is from the paragraph's start
/// content edge.
Future<double> _codeTabInterval(WidgetTester tester) async {
  await _pump(tester, '`a\tb`\n');
  final MarkdownTextLeaf leaf =
      (Set<RenderObject>.identity()..addAll(tester.allRenderObjects))
          .whereType<MarkdownTextLeaf>()
          .singleWhere((MarkdownTextLeaf leaf) => leaf.leafText == 'a\tb');
  final Rect a = leaf.textRangeRect(0, 1)!;
  final Rect b = leaf.textRangeRect(2, 3)!;
  expect(a.left, 0);
  return b.left - a.left;
}

String _img(String align, int width, int height, {String alt = ''}) =>
    '<img align="$align" width="$width" height="$height" alt="$alt" '
    'src="$_png">';

String? _copied;

/// Records what a copy writes to the clipboard in [_copied].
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

/// Pumps [source] [width] wide in a [SelectionArea] focused through [focus]
/// around a view that is not selectable itself, or, with [renderOptions],
/// in the view's own selection, under a [RepaintBoundary] keyed [boundary]
/// and, with [selectionColor], a [DefaultSelectionStyle] of that colour.
Future<void> _pumpSelection(
  WidgetTester tester,
  FocusNode focus,
  String source, {
  double width = 300,
  MarkdownRenderOptions? renderOptions,
  GlobalKey? boundary,
  Color? selectionColor,
}) async {
  await tester.binding.setSurfaceSize(const Size(800, 1200));
  addTearDown(() => tester.binding.setSurfaceSize(null));
  final Widget view = MarkdownView(
    source,
    key: UniqueKey(),
    theme: _theme(),
    options: _github,
    padding: EdgeInsets.zero,
    selectable: renderOptions != null,
    focusNode: renderOptions == null ? null : focus,
    renderOptions: renderOptions ?? const MarkdownRenderOptions(),
  );
  await tester.pumpWidget(
    MaterialApp(
      home: Scaffold(
        body: DefaultTextStyle(
          style: const TextStyle(),
          child: Align(
            alignment: Alignment.topLeft,
            child: SizedBox(
              width: width,
              height: 1000.0,
              child: RepaintBoundary(
                key: boundary,
                child: DefaultSelectionStyle.merge(
                  selectionColor: selectionColor,
                  child: renderOptions == null
                      ? SelectionArea(focusNode: focus, child: view)
                      : view,
                ),
              ),
            ),
          ),
        ),
      ),
    ),
  );
  await tester.pump();
  focus.requestFocus();
  await tester.pump();
  expect(tester.takeException(), isNull);
}

/// What a copy of the current selection writes to the clipboard.
Future<String> _copy(WidgetTester tester, FocusNode focus) async {
  _copied = null;
  Actions.invoke(focus.context!, CopySelectionTextIntent.copy);
  await tester.pump();
  return _copied ?? '';
}

/// What Select All followed by a copy writes to the clipboard.
Future<String> _selectAllCopy(WidgetTester tester, FocusNode focus) async {
  Actions.invoke(
    focus.context!,
    const SelectAllTextIntent(SelectionChangedCause.keyboard),
  );
  await tester.pump();
  return _copy(tester, focus);
}

/// A mouse drag from [from] to [to], in global coordinates.
Future<void> _drag(WidgetTester tester, Offset from, Offset to) async {
  final TestGesture gesture = await tester.createGesture(
    kind: PointerDeviceKind.mouse,
  );
  await gesture.down(from);
  await tester.pump();
  await gesture.moveTo(to);
  await tester.pump();
  await gesture.up();
  await tester.pump();
}

/// The global rectangle of the glyph at content [offset] of [box].
Rect _globalGlyph(RenderMarkdownFlowText box, int offset) => box
    .textRangeRect(offset, offset + 1)!
    .shift(box.localToGlobal(Offset.zero));

/// A drag from the start of the glyph at content [from] to the end of the
/// glyph at content [to], which selects `[from, to + 1)`.
Future<void> _dragGlyphs(
  WidgetTester tester,
  RenderMarkdownFlowText box,
  int from,
  int to,
) => _drag(
  tester,
  _globalGlyph(box, from).centerLeft + const Offset(1, 0),
  _globalGlyph(box, to).centerRight - const Offset(1, 0),
);

/// [count] mouse clicks at [at], in global coordinates, close enough in
/// time to make a double or triple click.
Future<void> _clicks(WidgetTester tester, Offset at, int count) async {
  final TestGesture gesture = await tester.createGesture(
    kind: PointerDeviceKind.mouse,
  );
  for (int i = 0; i < count; i++) {
    await gesture.down(at);
    await tester.pump();
    await gesture.up();
    await tester.pump(const Duration(milliseconds: 50));
  }
  await gesture.removePointer();
  await tester.pump(const Duration(milliseconds: 500));
}

/// Shift held over a press of [key].
Future<void> _shift(WidgetTester tester, LogicalKeyboardKey key) async {
  await tester.sendKeyDownEvent(LogicalKeyboardKey.shiftLeft);
  await tester.sendKeyEvent(key);
  await tester.sendKeyUpEvent(LogicalKeyboardKey.shiftLeft);
  await tester.pump();
}

/// The selectable that registers [box]'s selection: the state of the
/// nearest [SelectionContainer] above it.
Selectable _registeredFor(WidgetTester tester, RenderMarkdownFlowText box) {
  final Element element = tester.allElements.singleWhere(
    (Element e) => e is RenderObjectElement && identical(e.renderObject, box),
  );
  Selectable? found;
  element.visitAncestorElements((Element ancestor) {
    if (ancestor is StatefulElement && ancestor.widget is SelectionContainer) {
      found = ancestor.state as Selectable;
      return false;
    }
    return true;
  });
  return found!;
}

/// The selectables [box]'s selection container holds: the flow text's own
/// fragments and the selectables its inline widgets draw.
List<Selectable> _selectablesOf(
  WidgetTester tester,
  RenderMarkdownFlowText box,
) {
  final State state = _registeredFor(tester, box) as State;
  final SelectionContainerDelegate delegate =
      (state.widget as SelectionContainer).delegate!;
  return (delegate as MultiSelectableSelectionContainerDelegate).selectables;
}

/// [text] with the next of [atoms] in place of each U+FFFC, in order.
String _withAtoms(String text, List<String> atoms) {
  int next = 0;
  return text.replaceAllMapped('￼', (Match _) => atoms[next++]);
}

void main() {
  group('host paragraphs against the Chrome fixture', () {
    // Mutation: search the bands with no float in them (the lines run under
    // the float).
    testWidgets('A: the lines beside a left float start at its margin edge', (
      WidgetTester tester,
    ) async {
      final Map<String, Object?> c = _case('a_paragraph_then_blocks');
      await _pump(tester, _markdownOf(c));
      final RenderMarkdownFlowText host = _flowHolding(tester, 'First');
      final Rect float = _floatRect(tester, host, 0);
      final Rect fxFloat = _image(c, 'float');
      expect(float.left, closeTo(fxFloat.left, 1));
      expect(float.top, closeTo(fxFloat.top, 1));
      expect(float.size.width, closeTo(fxFloat.width, 1));
      expect(float.size.height, closeTo(fxFloat.height, 1));
      final List<List<double>> lines = _flowLines(tester, host);
      final List<List<double>> fxLines = _lines(c, 'host');
      final List<double> tops = _lineTops(tester, host);
      expect(lines, hasLength(fxLines.length));
      for (int i = 0; i < lines.length; i++) {
        expect(lines[i][0], closeTo(fxLines[i][0], 1), reason: 'line $i x');
        expect(
          tops[i],
          closeTo(fxLines[i][1] - _fixtureHalfLeading, 1),
          reason: 'line $i top',
        );
      }
    });

    // Mutation: find no float bottom to move down to, so the line is broken
    // in the zero-width band beside a float wider than the column.
    testWidgets('C: a float wider than the column puts the text below it', (
      WidgetTester tester,
    ) async {
      final Map<String, Object?> c = _case('c_float_wider_than_column');
      await _pump(
        tester,
        _markdownOf(c),
        width: (c['columnWidthPx']! as num).toDouble(),
      );
      final RenderMarkdownFlowText host = _flowHolding(tester, 'Narrow');
      final Rect float = _floatRect(tester, host, 0);
      final Rect fxFloat = _image(c, 'float');
      // The image is clamped to the column; its height follows the engine's
      // image sizing, which keeps the aspect ratio.
      expect(float.left, closeTo(fxFloat.left, 1));
      expect(float.top, closeTo(fxFloat.top, 1));
      expect(float.width, closeTo(fxFloat.width, 1));
      final List<List<double>> fxLines = _lines(c, 'host');
      final List<List<double>> lines = _flowLines(tester, host);
      expect(lines, hasLength(fxLines.length));
      expect(lines.single[0], closeTo(fxLines.single[0], 1));
      // In both, the line starts at the float's bottom.
      expect(
        fxLines.single[1] - _fixtureHalfLeading,
        closeTo(fxFloat.bottom, 1),
      );
      expect(_lineTops(tester, host).single, closeTo(float.bottom, 1));
    });

    // Mutations: place a float that does not fit beside its line at the
    // paragraph's top instead of the line's bottom; place floats by the
    // paragraph's direction instead of their physical side.
    testWidgets(
      'D: an RTL paragraph beside a left float, and a mid-line anchor that '
      'does not fit goes below its line',
      (WidgetTester tester) async {
        final Map<String, Object?> rtl = _case('d_rtl_paragraph_left_float');
        await _pump(tester, _markdownOf(rtl), direction: TextDirection.rtl);
        final RenderMarkdownFlowText rtlHost = _flowTexts(tester).single;
        final Rect rtlFloat = _floatRect(tester, rtlHost, 0);
        expect(rtlFloat.left, closeTo(_image(rtl, 'float').left, 1));
        expect(rtlFloat.top, closeTo(_image(rtl, 'float').top, 1));
        final List<List<double>> rtlLines = _flowLines(tester, rtlHost);
        // The line's start edge is the right content edge; its glyphs are
        // fallback glyphs in both, so only that edge is compared.
        expect(rtlLines.single[2], closeTo(_lines(rtl, 'host').single[2], 1));
        expect(
          rtlLines.single[0],
          greaterThanOrEqualTo(rtlFloat.right + 20 - 0.5),
        );

        final Map<String, Object?> mid = _case('d_mid_line_anchor');
        await _pump(tester, _markdownOf(mid));
        final RenderMarkdownFlowText host = _flowTexts(tester).single;
        final Rect float = _floatRect(tester, host, 0);
        final Rect fxFloat = _image(mid, 'float');
        expect(float.left, closeTo(fxFloat.left, 1));
        expect(float.top, closeTo(fxFloat.top, 1));
        final List<List<double>> lines = _flowLines(tester, host);
        final List<List<double>> fxLines = _lines(mid, 'host');
        final List<double> tops = _lineTops(tester, host);
        expect(lines, hasLength(fxLines.length));
        for (int i = 0; i < lines.length; i++) {
          expect(lines[i][0], closeTo(fxLines[i][0], 1), reason: 'line $i');
          expect(lines[i][2], closeTo(fxLines[i][2], 1), reason: 'line $i');
          expect(
            tops[i],
            closeTo(fxLines[i][1] - _fixtureHalfLeading, 1),
            reason: 'line $i',
          );
        }
      },
    );

    // Mutation: keep the single-image Align branch of `_buildParagraph` for
    // a floated image.
    testWidgets('H: the root float block is the first block, at y = 0', (
      WidgetTester tester,
    ) async {
      final Map<String, Object?> c = _case('h_root_float_block');
      await _pump(tester, _markdownOf(c));
      final RenderMarkdownFlowText root = _flowTexts(tester).singleWhere(
        (RenderMarkdownFlowText box) => !box.leafText.contains('Text'),
      );
      final Rect float = _floatRect(tester, root, 0);
      final Rect fxFloat = _image(c, 'float');
      expect(float.left, closeTo(fxFloat.left, 1));
      expect(float.top, closeTo(fxFloat.top, 1));
      expect(float.top, 0);
      // The width; the height follows the engine's sizing of an HTML
      // block's image.
      expect(float.width, closeTo(fxFloat.width, 1));
      // The paragraph that holds only the float draws no line.
      expect(root.size.height, 0);
      expect(_rect((c['boxes']! as Map<String, Object?>)['root']).height, 0);
    });

    // Mutation: leave the heading's run out of the flow-text choice, so the
    // heading draws the float inline on its baseline.
    testWidgets('a heading that holds a right float starts its line at the '
        'content edge, the float at the line top', (WidgetTester tester) async {
      final Map<String, Object?> c = _case('heading_holds_float');
      await _pump(tester, _markdownOf(c));
      final RenderMarkdownFlowText heading = _flowHolding(tester, 'Heading');
      final Rect float = _floatRect(tester, heading, 0);
      final Rect fxFloat = _image(c, 'float');
      final Rect fxHeading = _rect(
        (c['boxes']! as Map<String, Object?>)['heading'],
      );
      expect(float.left, closeTo(fxFloat.left, 1));
      expect(float.size.width, closeTo(fxFloat.width, 1));
      expect(float.size.height, closeTo(fxFloat.height, 1));
      // Chrome places the float at the top of the heading's content box,
      // the top of its line. The engine's heading draws its own top padding
      // above that box and its own type scale, so the float is compared
      // with the content top and the line by its first glyph's x.
      expect(fxFloat.top, closeTo(fxHeading.top, 1));
      final double headingTop =
          heading.localToGlobal(Offset.zero).dy - _viewOrigin(tester).dy;
      expect(
        float.top - headingTop,
        const MarkdownBlockMetrics().majorHeadingTopPadding,
      );
      final List<List<double>> lines = _flowLines(tester, heading);
      final List<List<double>> fxLines = _lines(c, 'heading');
      expect(lines, hasLength(fxLines.length));
      expect(lines.single[0], closeTo(fxLines.single[0], 1));
      expect(lines.single[2], lessThanOrEqualTo(float.left - 20));
    });
  });

  group('the text beside a float', () {
    // Mutation: keep the float anchors in the band painters' text.
    testWidgets('a float adds no space and no break opportunity', (
      WidgetTester tester,
    ) async {
      await _pump(tester, 'a ${_img('left', 100, 40)} b\n');
      final RenderMarkdownFlowText spaced = _flowTexts(tester).single;
      expect(spaced.leafText, 'a ￼b');
      expect(
        _glyph(tester, spaced, 3).left - _glyph(tester, spaced, 0).left,
        moreOrLessEquals(32, epsilon: 0.01),
      );

      // Beside the float a band holds 15 glyphs; the 20 of `a…a<img>b…b`
      // are one word, which goes below the float whole.
      const String word = 'aaaaaaaaaa';
      await _pump(
        tester,
        '$word${_img('left', 100, 40)}${word.replaceAll('a', 'b')}\n',
        width: 360,
      );
      final RenderMarkdownFlowText joined = _flowTexts(tester).single;
      final Rect first = _glyph(tester, joined, 0);
      final Rect last = _glyph(tester, joined, 20);
      expect(last.top, first.top);
      expect(last.left - first.left, moreOrLessEquals(19 * 16, epsilon: 0.01));
    });

    // Mutation: hard-code the float gap to 20 in the flow text.
    testWidgets('floatGap: 0 puts the text at the image edge', (
      WidgetTester tester,
    ) async {
      await _pump(
        tester,
        '${_img('left', 100, 40)}Beside.\n',
        theme: _theme(floatGap: 0),
      );
      final RenderMarkdownFlowText box = _flowTexts(tester).single;
      expect(_glyph(tester, box, 1).left, 100);
      expect(box.placedFloats.floats.single.marginRect.right, 100);
    });

    // Mutation: keep `_floatAlignment` and the single-image Align branch.
    testWidgets('a float-only paragraph builds the image and no text height', (
      WidgetTester tester,
    ) async {
      await _pump(
        tester,
        'Before.\n\n<p>${_img('right', 100, 40)}</p>\n\nAfter.\n',
      );
      expect(find.byType(Image), findsOneWidget);
      // The paragraph after the float lies beside it, as a flow text too.
      final RenderMarkdownFlowText box = _flowTexts(tester)
          .singleWhere((RenderMarkdownFlowText box) => box.leafText == '￼');
      expect(box.size.height, 0);
      expect(box.textLayout.lineMetrics, isEmpty);
      expect(
        box.placedFloats.floats.single.imageRect.size,
        const Size(100, 40),
      );
    });

    // Mutation: start the back-links' own line, after the block that holds
    // the float, with a space.
    testWidgets(
      'a footnote whose body is a float draws the back-link with no space, '
      'and its leaves align with its rendered text',
      (WidgetTester tester) async {
        final Map<String, Object?> c = _case('footnote_definition_float');
        final String source = _markdownOf(c);
        final MarkdownDocument doc = const MarkdownEngine().parse(
          source,
          options: _github,
        );
        final String rendered = doc
            .renderedTextOf(doc.blocks.whereType<FootnoteSectionNode>().single)
            .text;
        expect(rendered, '↩');
        await _pump(tester, source);
        final RenderMarkdownFlowText note = _flowTexts(tester).singleWhere(
          (RenderMarkdownFlowText box) => box.leafText.startsWith('￼'),
        );
        expect(note.placedFloats.length, 1);
        expect(note.size.height, 0);
        final List<MarkdownTextLeaf> leaves = <MarkdownTextLeaf>[
          for (final RenderObject ro
              in Set<RenderObject>.identity()..addAll(tester.allRenderObjects))
            if (ro is MarkdownTextLeaf &&
                (ro as MarkdownTextLeaf).isContentLeaf &&
                (identical(ro, note) ||
                    (ro as MarkdownTextLeaf).leafText.contains('↩')))
              ro as MarkdownTextLeaf,
        ];
        expect(leaves, hasLength(2));
        final List<String> texts = <String>[
          note.leafText,
          for (final MarkdownTextLeaf leaf in leaves)
            if (!identical(leaf, note)) leaf.leafText,
        ];
        // The back-links are their own line after the block that holds the
        // float, with no space before the arrow.
        expect(texts.join().replaceAll(markdownPlaceholderCharacter, ''), '↩');
        expect(alignLeavesToRenderedText(rendered, texts), isNotNull);
        // Chrome draws the arrow beside the float, at its margin edge. The
        // arrow's line is a block after the one that holds the float, and
        // these tests cover the float's own paragraph, so its x is not
        // compared here.
      },
    );

    // Mutation: give the float's placeholder the zero-size box of its
    // anchor in the line.
    testWidgets('the float node sits at its anchor with the image rectangle', (
      WidgetTester tester,
    ) async {
      final SemanticsHandle handle = tester.ensureSemantics();
      await _pump(
        tester,
        'Before ${_img('left', 100, 40, alt: 'Pic')} after\n',
      );
      final RenderMarkdownFlowText box = _flowTexts(tester).single;
      final List<SemanticsNode> nodes = <SemanticsNode>[];
      box.debugSemantics!.visitChildren((SemanticsNode node) {
        nodes.add(node);
        return true;
      });
      final List<String> labels = <String>[
        for (final SemanticsNode node in nodes) node.label,
      ];
      final int pic = labels.indexWhere((String l) => l.contains('Pic'));
      expect(pic, greaterThan(0), reason: '$labels');
      expect(labels.sublist(0, pic).join(), contains('Before'));
      expect(labels.sublist(pic + 1).join(), contains('after'));
      SemanticsNode image = nodes[pic];
      Rect rect = image.rect;
      final Matrix4? transform = image.transform;
      if (transform != null) {
        rect = MatrixUtils.transformRect(transform, rect);
      }
      while (rect.isEmpty && image.childrenCount == 1) {
        image.visitChildren((SemanticsNode child) {
          image = child;
          return false;
        });
        rect = image.rect;
      }
      expect(rect.size, const Size(100, 40));
      expect(rect.topLeft, Offset.zero);
      handle.dispose();
    });

    // Mutations: leave a float's image out of the boxes of the range that
    // holds its anchor; bound the nodes by the box's size rather than by
    // what it paints.
    testWidgets('a link of text and a float has a node that covers the float, '
        'which reaches below the line', (WidgetTester tester) async {
      final SemanticsHandle handle = tester.ensureSemantics();
      await _pump(
        tester,
        'Go [to ${_img('left', 100, 60)} there](https://example.com) now.\n',
        delegates: MarkdownBuilderDelegates(
          onTapLink: (String href, String? title) {},
        ),
      );
      final RenderMarkdownFlowText box = _flowTexts(tester).single;
      expect(box.tables.controls, hasLength(1));
      final Rect image = box.placedFloats.floats.single.imageRect;
      expect(image.bottom, greaterThan(box.size.height));
      final List<SemanticsNode> links = <SemanticsNode>[];
      bool visit(SemanticsNode node) {
        if (node.getSemanticsData().flagsCollection.isLink) {
          links.add(node);
        }
        node.visitChildren(visit);
        return true;
      }

      box.debugSemantics!.visitChildren(visit);
      expect(links, hasLength(1));
      final Rect link = links.single.rect;
      expect(links.single.transform, isNull);
      expect(link.left, lessThanOrEqualTo(image.left));
      expect(link.top, lessThanOrEqualTo(image.top));
      expect(link.right, greaterThanOrEqualTo(image.right));
      expect(link.bottom, greaterThanOrEqualTo(image.bottom));
      handle.dispose();
    });

    // Mutation: clip the shifted-run pass of each band to the band.
    testWidgets(
      'a lowered glyph on a band\'s last line and a raised one on the next '
      'band\'s first line are painted whole',
      (WidgetTester tester) async {
        final GlobalKey key = GlobalKey();
        await _pump(
          tester,
          '${_img('left', 100, 24)}First<br>Second<sub>q</sub><br>'
          '<sup>x</sup>Third\n',
          boundary: key,
          // No leading: the raised and lowered glyphs reach past their lines.
          theme: const MarkdownThemeData.light().copyWith(
            fontFamily: 'Ahem',
            fontSize: 16.0,
            lineHeight: 1.0,
          ),
        );
        final RenderMarkdownFlowText box = _flowTexts(tester).single;
        expect(box.textLayout.bands, hasLength(2));
        final double cut =
            box.textLayout.bands.first.keptRect.bottom +
            box.localToGlobal(Offset.zero).dy -
            _viewOrigin(tester).dy;
        final String text = box.leafText;
        final Rect sub = _glyph(tester, box, text.indexOf('q'));
        final Rect sup = _glyph(tester, box, text.indexOf('x'));
        expect(sub.bottom, greaterThan(cut + 0.5));
        expect(sup.top, lessThan(cut - 0.5));
        final Uint8List pixels = await _pixels(tester, key);
        expect(
          _pixel(tester, pixels, key, Offset(sub.center.dx, cut + 0.25)),
          _ink,
        );
        expect(
          _pixel(tester, pixels, key, Offset(sup.center.dx, cut - 0.75)),
          _ink,
        );
      },
    );
  });

  group('the text leaf', () {
    // Mutation: hand the leaf's ranges to the layout as given, without the
    // content-to-layout conversion.
    testWidgets(
      'content offsets round-trip across a band cut and the anchor, and a '
      'match across the cut paints on both lines',
      (WidgetTester tester) async {
        final GlobalKey key = GlobalKey();
        await _pump(
          tester,
          '${_img('left', 100, 40)}Hello مرحبا '
          '<kbd>x</kbd> שלום tail words go on and on '
          'past the float bottom here\n',
          boundary: key,
        );
        final RenderMarkdownFlowText box = _flowTexts(tester).single;
        expect(box.tables.hasInsertedUnits, isTrue);
        final String text = box.leafText;
        expect(text.startsWith('￼'), isTrue);
        final int start = text.indexOf('tail');
        final int end = text.length;
        const MarkdownFindPaint paint = MarkdownFindPaint(
          match: Color(0xFF2E7D32),
          current: Color(0xFF2E7D32),
          surface: Color(0xFFFFFFFF),
        );
        box.setHighlightRanges(<(int, int)>[(start, end)], 1, paint);
        await tester.pump();
        expect(box.textLayout.bands, hasLength(greaterThan(1)));
        final int cut = box.textLayout.bands[1].start;
        expect(box.leafText, text);
        expect(box.debugFindFillAt(start), paint.match);
        expect(box.debugFindFillAt(start - 1), isNull);
        expect(box.debugFindFillAt(end - 1), paint.match);
        final Color? matchInk = box.debugFindTextColorAt(start);
        expect(matchInk, isNot(_ink));
        // The glyphs of the match on both sides of the band cut are drawn in
        // the match's text colour.
        final Uint8List pixels = await _pixels(tester, key);
        for (final int at in <int>[start, end - 1]) {
          final Rect glyph = _glyph(tester, box, at);
          expect(_pixel(tester, pixels, key, glyph.center), matchInk);
        }
        expect(
          _glyph(tester, box, start).top,
          isNot(_glyph(tester, box, end - 1).top),
        );
        expect(cut, inExclusiveRange(start, end + 4));
      },
    );

    // Mutation: draw every band's selected find variant from one copy (the
    // first band's).
    testWidgets('the selected find variant is drawn from each band\'s copy', (
      WidgetTester tester,
    ) async {
      final GlobalKey key = GlobalKey();
      await _pump(
        tester,
        '${_img('left', 100, 40)}aaaa bbbb cccc dddd eeee ffff gggg hhhh '
        'iiii jjjj kkkk llll mmmm\n',
        boundary: key,
      );
      final RenderMarkdownFlowText box = _flowTexts(tester).single;
      expect(box.textLayout.bands, hasLength(greaterThan(1)));
      final String text = box.leafText;
      const MarkdownFindPaint paint = MarkdownFindPaint(
        match: Color(0x33FFEB3B),
        current: Color(0x33FFEB3B),
        surface: Color(0xFFFFFFFF),
      );
      box
        ..selectionColor = const Color(0xFF101020)
        ..setHighlightRanges(<(int, int)>[(1, text.length)], 1, paint);
      _registeredFor(
        tester,
        box,
      ).dispatchSelectionEvent(const SelectAllSelectionEvent());
      await tester.pump();
      expect(box.selectedRanges(), <(int, int)>[(1, text.length)]);
      expect(box.debugHasFindVariant, isTrue);
      final Uint8List pixels = await _pixels(tester, key);
      final int beside = 1;
      final int below = text.length - 1;
      for (final int at in <int>[beside, below]) {
        final Color? expected = box.debugFindTextColorAt(at);
        final Rect glyph = _glyph(tester, box, at);
        expect(_pixel(tester, pixels, key, glyph.center), expected);
      }
    });

    // Mutation: return null from the flow text's `fillBehind`.
    testWidgets('a quote holding a float composites its chrome background', (
      WidgetTester tester,
    ) async {
      await _pump(tester, '> ${_img('left', 100, 40)}Quote text\n');
      final RenderMarkdownFlowText box = _flowTexts(tester).single;
      final Color? background = box.chrome.backgroundColor;
      expect(background, isNotNull);
      final Color surface = resolveMarkdownSurface(
        box,
        stopAt: box,
        page: const Color(0xFFFFFFFF),
        pass: MarkdownFindPass(),
      );
      expect(surface, Color.alphaBlend(background!, const Color(0xFFFFFFFF)));
    });

    // Mutation: measure tab stops from the band's start edge.
    testWidgets(
      'inline-code tabs beside a float end at stops measured from the '
      'paragraph\'s start content edge, as Chrome measures them',
      (WidgetTester tester) async {
        final Map<String, Object?> c = _case('code_tabs_beside_float');
        final Map<String, Object?> glyphs =
            c['glyphs']! as Map<String, Object?>;
        // Chrome: the stops are multiples of the stop interval from the
        // paragraph's start content edge (x = 0), not from the band's edge
        // beside the float (x = 120). Chrome's interval is eight spaces of
        // the paragraph's font (128 px); the engine's is eight spaces of the
        // code font, which this test does not compare, so the stops are
        // checked against the grid the same code gets with no float.
        const double chromeInterval = 8 * 16.0;
        for (final String name in <String>['shortB', 'longZ']) {
          final double x = _rect(glyphs[name]).left;
          expect(x % chromeInterval, closeTo(0, 1), reason: name);
          expect((x - 120) % chromeInterval, isNot(closeTo(0, 1)));
        }
        final double interval = await _codeTabInterval(tester);
        await _pump(tester, _markdownOf(c));
        final RenderMarkdownFlowText box = _flowTexts(tester).single;
        final String text = box.leafText;
        final Rect a = _glyph(tester, box, text.indexOf('a'));
        expect(a.left, 120);
        for (final String glyph in <String>['b', 'z']) {
          final double x = _glyph(tester, box, text.indexOf(glyph)).left;
          expect(x, greaterThan(120));
          expect(x / interval, closeTo((x / interval).roundToDouble(), 0.005));
          final double fromBand = (x - 120) / interval;
          expect(
            fromBand,
            isNot(closeTo(fromBand.roundToDouble(), 0.005)),
            reason: glyph,
          );
        }
        // The tab leaf keeps the chip fill across the stop: the chip runs
        // unbroken from `a` to `b`.
        final List<Rect> chip = <Rect>[
          for (int i = text.indexOf('a'); i <= text.indexOf('b'); i++)
            _glyph(tester, box, i),
        ];
        for (int i = 1; i < chip.length; i++) {
          expect(chip[i].left, closeTo(chip[i - 1].right, 0.01));
        }
      },
    );

    // Mutation: lay a band out once at the style's line height, never again
    // for a taller first line.
    testWidgets(
      'a first line taller than the band is laid out beside every float it '
      'crosses',
      (WidgetTester tester) async {
        final double interval = await _codeTabInterval(tester);
        await _pump(
          tester,
          '${_img('left', 300, 30)}${_img('left', 400, 40)}'
          '<img width="60" height="60" src="$_png"> `a\tb`\n',
        );
        final RenderMarkdownFlowText box = _flowTexts(tester).single;
        final List<Rect> floats = <Rect>[
          for (int i = 0; i < 2; i++) _floatRect(tester, box, i),
        ];
        expect(floats[1].top, 30);
        final String text = box.leafText;
        final Rect a = _glyph(tester, box, text.indexOf('a'));
        expect(a.left, greaterThanOrEqualTo(floats[1].right + 20));
        // The tab ends at a stop of the grid the same code gets with no
        // float, measured from the paragraph's start edge.
        final Rect b = _glyph(tester, box, text.indexOf('b'));
        expect(
          b.left / interval,
          closeTo((b.left / interval).roundToDouble(), 0.005),
        );
      },
    );
  });

  group('a link holding only a float', () {
    // Mutation: draw no ring around a focused link whose content is one
    // floated image, or ring the image without the float gap.
    testWidgets('rings the float\'s margin box when it holds focus, as Chrome '
        'rings a focused link around a floated image\'s padding box', (
      WidgetTester tester,
    ) async {
      final GlobalKey key = GlobalKey();
      await _pump(
        tester,
        'Before.\n\n[${_img('left', 100, 60)}](https://example.com) Text '
        'beside.\n',
        boundary: key,
        selectable: false,
        delegates: MarkdownBuilderDelegates(
          onTapLink: (String href, String? title) {},
        ),
      );
      final RenderMarkdownFlowText box = _flowTexts(tester).single;
      final Rect margin = box.placedFloats.floats.single.marginRect.shift(
        box.localToGlobal(Offset.zero) - _viewOrigin(tester),
      );
      expect(margin.width, 120);
      Color at(Uint8List pixels, Offset offset) =>
          _pixel(tester, pixels, key, offset);
      final Uint8List before = await _pixels(tester, key);
      final List<Offset> ring = <Offset>[
        Offset(margin.right + 1, margin.center.dy),
        Offset(margin.left + 50, margin.bottom + 1),
        Offset(margin.left + 50, margin.top - 1),
      ];
      for (final Offset point in ring) {
        expect(at(before, point).a, 0, reason: '$point before focus');
      }
      await tester.sendKeyEvent(LogicalKeyboardKey.tab);
      await tester.pump();
      expect(FocusManager.instance.primaryFocus?.debugLabel, 'Markdown link');
      final Uint8List focused = await _pixels(tester, key);
      for (final Offset point in ring) {
        final Color edge = at(focused, point);
        expect(edge.a, greaterThan(0.5), reason: '$point');
        expect(edge.b, greaterThan(edge.r), reason: '$point');
      }
      // Nothing is drawn inside the gap.
      expect(at(focused, Offset(margin.right - 10, margin.center.dy)).a, 0);
    });

    // Mutation: draw a control's focus ring around the float's image instead
    // of its margin box (Chrome draws a focused link's ring around the
    // image's padding box, which the float gap is).
    testWidgets(
      'keeps one Tab stop, and a run link rings the float\'s margin box',
      (WidgetTester tester) async {
        final GlobalKey key = GlobalKey();
        await _pump(
          tester,
          '[${_img('left', 100, 60)}](https://example.com) Text beside.\n',
          boundary: key,
          selectable: false,
          delegates: MarkdownBuilderDelegates(
            onTapLink: (String href, String? title) {},
          ),
        );
        expect(find.byType(MarkdownFlowText), findsOneWidget);
        // Tab cycles through the document's stops; the link is its only one.
        final Set<FocusNode> stops = <FocusNode>{};
        for (int i = 0; i < 4; i++) {
          await tester.sendKeyEvent(LogicalKeyboardKey.tab);
          await tester.pump();
          final FocusNode? focused = FocusManager.instance.primaryFocus;
          if (focused?.context != null &&
              find
                  .descendant(
                    of: find.byType(MarkdownView),
                    matching: find.byWidget(focused!.context!.widget),
                  )
                  .evaluate()
                  .isNotEmpty) {
            stops.add(focused);
          }
        }
        expect(stops, hasLength(1));

        // A link of text and a float is one text-run control: its ring goes
        // around its text and the float's margin box.
        await _pump(
          tester,
          'Go [to ${_img('left', 100, 60)} there](https://example.com) now.\n',
          boundary: key,
          selectable: false,
          delegates: MarkdownBuilderDelegates(
            onTapLink: (String href, String? title) {},
          ),
        );
        final RenderMarkdownFlowText box = _flowTexts(tester).single;
        expect(box.tables.controls, hasLength(1));
        await tester.sendKeyEvent(LogicalKeyboardKey.tab);
        await tester.pump();
        expect(box.focusedControlId?.value, isNotNull);
        final Rect margin = box.placedFloats.floats.single.marginRect.shift(
          box.localToGlobal(Offset.zero) - _viewOrigin(tester),
        );
        final Uint8List pixels = await _pixels(tester, key);
        // The ring's stroke, antialiased, past the gap beside the text.
        final Color edge = _pixel(
          tester,
          pixels,
          key,
          Offset(margin.right + 1, margin.center.dy),
        );
        expect(edge.a, greaterThan(0.5));
        expect(edge.b, greaterThan(edge.r));
        expect(
          _pixel(
            tester,
            pixels,
            key,
            Offset(margin.right - 10, margin.center.dy),
          ).a,
          0,
        );
      },
    );
  });

  group('cost', () {
    // Mutation: build the flow text for every run inlineLeafFor sees.
    testWidgets(
      'the 5,000-line workload, built row by row to its end, builds no flow '
      'text under default options or under GitHub options',
      (WidgetTester tester) async {
        final String source = buildK56DocumentFixture().baseSource;
        expect('\n'.allMatches(source).length, greaterThan(4500));
        expect(source.toLowerCase(), isNot(contains('align=')));
        for (final MarkdownOptions options in <MarkdownOptions>[
          const MarkdownOptions(),
          _github,
        ]) {
          debugResetFlowTextInstances();
          debugResetFlowConstraintsCreated();
          await _pump(tester, source, options: options);
          final ScrollPosition position = tester
              .state<ScrollableState>(
                find
                    .descendant(
                      of: find.byType(MarkdownView),
                      matching: find.byType(Scrollable),
                    )
                    .first,
              )
              .position;
          int steps = 0;
          while (position.pixels < position.maxScrollExtent) {
            position.jumpTo(
              (position.pixels + 900).clamp(0.0, position.maxScrollExtent),
            );
            await tester.pump();
            steps++;
          }
          expect(steps, greaterThan(50), reason: '$options');
          expect(debugFlowTextInstances, 0);
          expect(debugFlowConstraintsCreated, 0);
        }
      },
    );

    // Mutation: place every floated image of a flow as a float (no cap).
    testWidgets('a paragraph of 1,000 floats places 256 of them', (
      WidgetTester tester,
    ) async {
      final String floats = List<String>.filled(
        1000,
        _img('left', 2, 2),
      ).join();
      await _pump(tester, '${floats}Text.\n');
      final RenderMarkdownFlowText box = _flowTexts(tester).single;
      expect(box.childCount, 1000);
      expect(box.placedFloats.length, 256);
      expect(box.textLayout.debugFloatPlacements, 256);
      expect(box.textLayout.bands.length, lessThanOrEqualTo(2 * 256 + 1));
    });
  });

  group('find', () {
    // Mutation: build the floated image without its MarkdownAtomKey.
    testWidgets('a word after a float is found and the float slot is a float', (
      WidgetTester tester,
    ) async {
      final MarkdownController controller = MarkdownController();
      addTearDown(controller.dispose);
      await _pump(
        tester,
        'Before ${_img('left', 100, 40)} needle after\n',
        controller: controller,
      );
      final List<MarkdownTextMatch> found = controller.find('needle');
      expect(found, hasLength(1));
      controller.setHighlights(found);
      await tester.pump();
      final RenderMarkdownFlowText box = _flowTexts(tester).single;
      final int at = box.leafText.indexOf('needle');
      expect(box.debugFindFillAt(at), isNotNull);
      final Element flow = tester.allElements.singleWhere(
        (Element e) =>
            e is RenderObjectElement && identical(e.renderObject, box),
      );
      final List<Element> slots = <Element>[];
      flow.visitChildren(slots.add);
      expect(atomKindOfPlaceholder(slots.single), AtomKind.floatedImage);
    });
  });

  group('selection', () {
    // Two lines beside a 40 px float, the rest below it at the full width.
    final String cutParagraph =
        '${_img('left', 100, 40)}aaaa bbbb cccc dddd eeee ffff gggg hhhh '
        'iiii jjjj kkkk llll mmmm nnnn oooo pppp\n';

    /// The content offset of the last glyph of the first word of [box]'s
    /// second band.
    int endOfFirstWordBelowCut(RenderMarkdownFlowText box) {
      expect(box.textLayout.bands, hasLength(greaterThan(1)));
      expect(box.tables.hasInsertedUnits, isFalse);
      final int cut = box.textLayout.bands[1].start;
      return box.leafText.indexOf(' ', cut) - 1;
    }

    // Mutation: one selectable over the whole logical text.
    testWidgets(
      'Select All over a paragraph a float cuts into two bands copies its '
      'text once, from one fragment per run between placeholders',
      (WidgetTester tester) async {
        _mockClipboard();
        final FocusNode focus = FocusNode();
        addTearDown(focus.dispose);
        await _pumpSelection(
          tester,
          focus,
          'aaaa ${_img('left', 100, 40)}bbbb cccc dddd eeee ffff gggg hhhh '
          'iiii jjjj kkkk llll mmmm nnnn oooo pppp\n',
        );
        final RenderMarkdownFlowText box = _flowTexts(tester).single;
        expect(box.textLayout.bands, hasLength(greaterThan(1)));
        final String expected = _withAtoms(box.leafText, <String>['']);
        expect(expected, startsWith('aaaa bbbb'));
        expect(await _selectAllCopy(tester, focus), expected);
        final List<Selectable> fragments = _selectablesOf(tester, box);
        expect(fragments, hasLength(2));
        expect(
          <String>[
            for (final Selectable s in fragments)
              s.getSelectedContent()!.plainText,
          ].join(),
          expected,
        );
      },
    );

    // Mutation: build the fragments over the first band's text only.
    testWidgets('a drag across the band cut copies the slice in order', (
      WidgetTester tester,
    ) async {
      _mockClipboard();
      final FocusNode focus = FocusNode();
      addTearDown(focus.dispose);
      await _pumpSelection(tester, focus, cutParagraph);
      final RenderMarkdownFlowText box = _flowTexts(tester).single;
      final String text = box.leafText;
      final int from = text.indexOf('bbbb') + 1;
      final int to = endOfFirstWordBelowCut(box);
      expect(
        _globalGlyph(box, to).top,
        greaterThan(_globalGlyph(box, from).bottom),
      );
      await _dragGlyphs(tester, box, from, to);
      expect(await _copy(tester, focus), text.substring(from, to + 1));
    });

    // Mutation: register the keycap's selectable with the block's selection
    // instead of the flow text's.
    testWidgets(
      'a drag across the band cut over a keycap copies the keycap\'s text '
      'once, in order',
      (WidgetTester tester) async {
        _mockClipboard();
        final FocusNode focus = FocusNode();
        addTearDown(focus.dispose);
        await _pumpSelection(
          tester,
          focus,
          '${_img('left', 100, 40)}aaaa bbbb cccc <kbd>K</kbd> dddd eeee '
          'ffff gggg hhhh iiii jjjj kkkk llll mmmm\n',
        );
        final RenderMarkdownFlowText box = _flowTexts(tester).single;
        final String text = box.leafText;
        final int keycap = text.indexOf('￼', 1);
        final int from = text.indexOf('bbbb') + 1;
        final int to = endOfFirstWordBelowCut(box);
        expect(keycap, inExclusiveRange(from, to));
        await _dragGlyphs(tester, box, from, to);
        final String copied = await _copy(tester, focus);
        expect(copied, _withAtoms(text.substring(from, to + 1), <String>['K']));
        expect('K'.allMatches(copied), hasLength(1));
      },
    );

    // Mutations: build the flow text without its selection container;
    // `markdownTextLeafOf` without the paragraph-host interface.
    testWidgets(
      'the flow text registers through its own selection container, which '
      'markdownTextLeafOf maps to it, and Select All copies its text once',
      (WidgetTester tester) async {
        _mockClipboard();
        final FocusNode focus = FocusNode();
        addTearDown(focus.dispose);
        await _pumpSelection(
          tester,
          focus,
          '${_img('left', 100, 40)}Some <kbd>K</kbd> words beside the float '
          'and more words below it\n',
        );
        final RenderMarkdownFlowText box = _flowTexts(tester).single;
        expect(markdownTextLeafOf(_registeredFor(tester, box)), same(box));
        expect(
          await _selectAllCopy(tester, focus),
          _withAtoms(box.leafText, <String>['', 'K']),
        );
      },
    );

    // Mutation: bind the selection delegate to its paragraph through a
    // GlobalKey.
    testWidgets(
      'a page of 50 paragraphs holding a float and 50 beside them, each a '
      'flow text, mounts no GlobalKey for their selection',
      (WidgetTester tester) async {
        Future<int> globalKeysFor(int count) async {
          final String source = <String>[
            for (int i = 0; i < count; i++) ...<String>[
              '${_img('left', 20, 20)}Flow $i beside a float.',
              'Rich $i with a <kbd>k</kbd> key.',
            ],
          ].join('\n\n');
          await tester.pumpWidget(
            MaterialApp(
              home: Scaffold(
                body: SelectionArea(
                  child: SingleChildScrollView(
                    child: MarkdownView(
                      source,
                      key: UniqueKey(),
                      theme: _theme(),
                      options: _github,
                      selectable: false,
                      scrollable: false,
                    ),
                  ),
                ),
              ),
            ),
          );
          await tester.pump();
          // Each paragraph after a float lies within its reach, so it is a
          // flow text too; each keycap's label is a rich paragraph.
          expect(_flowTexts(tester), hasLength(2 * count));
          expect(find.byType(MarkdownRichText), findsAtLeastNWidgets(count));
          return WidgetsBinding.instance.buildOwner!.globalKeyCount;
        }

        final int one = await globalKeysFor(1);
        expect(await globalKeysFor(50), one);
      },
    );

    // Mutation: a fragment copies its layout range's text.
    testWidgets(
      'source copy of a flow text whose run holds a flank mark holds no bidi '
      'control',
      (WidgetTester tester) async {
        _mockClipboard();
        final FocusNode focus = FocusNode();
        addTearDown(focus.dispose);
        await _pumpSelection(
          tester,
          focus,
          '${_img('left', 100, 40)}Hello مرحبا <kbd>x</kbd> שלום tail '
          'words go on past the float\n',
        );
        final RenderMarkdownFlowText box = _flowTexts(tester).single;
        expect(box.tables.hasInsertedUnits, isTrue);
        final String copied = await _selectAllCopy(tester, focus);
        expect(copied, _withAtoms(box.leafText, <String>['', 'x']));
        final String pieces = <String>[
          for (final Selectable s in _selectablesOf(tester, box))
            s.getSelectedContent()?.plainText ?? '',
        ].join();
        expect(pieces, contains('Hello'));
        for (final String text in <String>[copied, pieces]) {
          expect(text, isNot(contains('‏')));
          expect(text, isNot(contains('‎')));
        }
      },
    );

    // Mutation: the block delegate's rendered copy skips flow-text leaves.
    testWidgets(
      'rendered copy over a flow text with a float and a keycap copies the '
      'rendered slice',
      (WidgetTester tester) async {
        _mockClipboard();
        final FocusNode focus = FocusNode();
        addTearDown(focus.dispose);
        final String source =
            '${_img('left', 100, 40)}aaaa <q>bbbb</q> <kbd>K</kbd> cccc '
            'dddd eeee ffff gggg hhhh iiii\n';
        await _pumpSelection(
          tester,
          focus,
          source,
          renderOptions: const MarkdownRenderOptions(
            copyTextStyle: MarkdownTextStyle.rendered,
          ),
        );
        final RenderMarkdownFlowText box = _flowTexts(tester).single;
        final String text = box.leafText;
        await _dragGlyphs(
          tester,
          box,
          text.indexOf('aaaa') + 2,
          text.indexOf('hhhh') + 3,
        );
        final String rendered = const MarkdownEngine()
            .parse(source, options: _github)
            .toPlainText(style: MarkdownTextStyle.rendered);
        final String expected = rendered.substring(
          rendered.indexOf('aaaa') + 2,
          rendered.indexOf('hhhh') + 4,
        );
        expect(expected, contains('K'));
        expect(await _copy(tester, focus), expected);
      },
    );

    // Mutation: the flow text's selection reveals no edge.
    testWidgets(
      'a drag past the right edge of a flow text in a table cell\'s overflow '
      'box scrolls the box',
      (WidgetTester tester) async {
        final FocusNode focus = FocusNode();
        addTearDown(focus.dispose);
        await _pumpSelection(
          tester,
          focus,
          '| a |\n|---|\n| ${_img('left', 20, 20)}${'w' * 40} |\n',
        );
        final RenderMarkdownFlowText box = _flowTexts(tester).single;
        final RenderHorizontalOverflowBox overflow = tester
            .renderObject<RenderHorizontalOverflowBox>(
              find.byType(MarkdownHorizontalOverflowBox).first,
            );
        expect(overflow.isOverflowing, isTrue);
        expect(overflow.debugScrollOffset, 0);
        final int from = box.leafText.indexOf('w');
        final Rect start = _globalGlyph(box, from);
        await _drag(
          tester,
          start.centerLeft + const Offset(1, 0),
          Offset(500, start.center.dy),
        );
        expect(overflow.debugScrollOffset, greaterThan(0));
      },
    );

    // Mutations: drop the flow text's selection paint; paint the selection
    // rectangles of the first band only.
    testWidgets(
      'a drag across the band cut paints the selection colour under the '
      'selected text in each band and none under the rest',
      (WidgetTester tester) async {
        const Color selection = Color(0xFF00C000);
        final GlobalKey key = GlobalKey();
        final FocusNode focus = FocusNode();
        addTearDown(focus.dispose);
        await _pumpSelection(
          tester,
          focus,
          cutParagraph,
          boundary: key,
          selectionColor: selection,
        );
        final RenderMarkdownFlowText box = _flowTexts(tester).single;
        expect(box.selectionColor, selection);
        final String text = box.leafText;
        final int cut = box.textLayout.bands[1].start;
        final int from = text.indexOf('bbbb') + 1;
        // A space in each band inside the selection, and the space after it.
        final int besideSpace = text.indexOf(' ', from);
        final int belowSpace = text.indexOf(' ', cut);
        final int to = text.indexOf(' ', belowSpace + 1) - 1;
        final int after = to + 1;
        expect(text[after], ' ');
        expect(besideSpace, lessThan(cut));
        expect(
          _globalGlyph(box, belowSpace).top,
          greaterThan(_globalGlyph(box, besideSpace).bottom),
        );
        await _dragGlyphs(tester, box, from, to);
        final Offset origin = tester.getTopLeft(find.byKey(key));
        final Uint8List pixels = await _pixels(tester, key);
        Color at(int offset) {
          final Rect glyph = _globalGlyph(box, offset).shift(-origin);
          expect(glyph.width, moreOrLessEquals(16, epsilon: 0.01));
          return _pixel(tester, pixels, key, glyph.center);
        }

        expect(at(besideSpace), selection);
        expect(at(belowSpace), selection);
        final Color page = _pixel(tester, pixels, key, const Offset(4, 990));
        expect(page, isNot(selection));
        expect(at(after), page);
      },
    );

    // Mutation: a double click selects the collapsed position under the
    // pointer in place of its word.
    testWidgets('a double click on a word below the band cut selects it', (
      WidgetTester tester,
    ) async {
      _mockClipboard();
      final FocusNode focus = FocusNode();
      addTearDown(focus.dispose);
      await _pumpSelection(tester, focus, cutParagraph);
      final RenderMarkdownFlowText box = _flowTexts(tester).single;
      final String text = box.leafText;
      final int cut = box.textLayout.bands[1].start;
      final int word = text.indexOf(' ', cut) + 1;
      final String expected = text.substring(word, text.indexOf(' ', word));
      expect(expected, hasLength(4));
      await _clicks(tester, _globalGlyph(box, word + 1).center, 2);
      expect(await _copy(tester, focus), expected);
    });

    // Mutation: a triple click selects the collapsed position under the
    // pointer in place of its paragraph.
    testWidgets(
      'a triple click below the band cut selects the whole paragraph, across '
      'the run before the float',
      (WidgetTester tester) async {
        _mockClipboard();
        final FocusNode focus = FocusNode();
        addTearDown(focus.dispose);
        await _pumpSelection(
          tester,
          focus,
          'aaaa ${_img('left', 100, 40)}bbbb cccc dddd eeee ffff gggg hhhh '
          'iiii jjjj kkkk llll mmmm nnnn oooo pppp\n',
        );
        final RenderMarkdownFlowText box = _flowTexts(tester).single;
        expect(_selectablesOf(tester, box), hasLength(2));
        final String text = box.leafText;
        final int below = text.indexOf('nnnn');
        expect(below, greaterThan(box.textLayout.bands[1].start));
        await _clicks(tester, _globalGlyph(box, below + 1).center, 3);
        expect(await _copy(tester, focus), _withAtoms(text, <String>['']));
      },
    );

    // Mutation: Shift+Right leaves the selection's end where it is.
    testWidgets('Shift+Right after a drag across the cut adds one character', (
      WidgetTester tester,
    ) async {
      _mockClipboard();
      final FocusNode focus = FocusNode();
      addTearDown(focus.dispose);
      await _pumpSelection(tester, focus, cutParagraph);
      final RenderMarkdownFlowText box = _flowTexts(tester).single;
      final String text = box.leafText;
      final int from = text.indexOf('bbbb') + 1;
      final int to = endOfFirstWordBelowCut(box);
      await _dragGlyphs(tester, box, from, to);
      expect(await _copy(tester, focus), text.substring(from, to + 1));
      await _shift(tester, LogicalKeyboardKey.arrowRight);
      expect(await _copy(tester, focus), text.substring(from, to + 2));
    });

    // Mutation: Shift+Down places the end at the next line's start in place
    // of the selection end's x.
    testWidgets(
      'Shift+Down from the last line beside the float moves the end to the '
      'first line below it at the same x',
      (WidgetTester tester) async {
        _mockClipboard();
        final FocusNode focus = FocusNode();
        addTearDown(focus.dispose);
        // A 92 px float and its 20 px gap put the lines beside it on the
        // same 16 px glyph grid as the lines below it.
        await _pumpSelection(
          tester,
          focus,
          cutParagraph.replaceFirst('width="100"', 'width="92"'),
        );
        final RenderMarkdownFlowText box = _flowTexts(tester).single;
        final String text = box.leafText;
        final int cut = box.textLayout.bands[1].start;
        final int from = text.indexOf('bbbb') + 1;
        final int to = text.lastIndexOf(' ', cut - 2) - 2;
        final Rect end = _globalGlyph(box, to);
        expect(end.top, greaterThan(_globalGlyph(box, from).bottom));
        expect(_globalGlyph(box, cut).top, greaterThan(end.bottom));
        await _dragGlyphs(tester, box, from, to);
        expect(await _copy(tester, focus), text.substring(from, to + 1));
        // The glyph below the cut whose left edge is the selection end's x.
        final double lineTop = _globalGlyph(box, cut).top;
        int below = cut;
        while (_globalGlyph(box, below).left < end.right - 0.01) {
          below++;
        }
        expect(
          _globalGlyph(box, below).left,
          moreOrLessEquals(end.right, epsilon: 0.01),
        );
        expect(_globalGlyph(box, below).top, lineTop);
        expect(below, greaterThan(cut));
        await _shift(tester, LogicalKeyboardKey.arrowDown);
        expect(await _copy(tester, focus), text.substring(from, below));
      },
    );

    // Mutation: show the text cursor only where no selection registrar is.
    testWidgets(
      'the pointer over the flow text shows the text cursor in a selection '
      'and the default cursor without one',
      (WidgetTester tester) async {
        // A mouse pointer reports device 1.
        final TestGesture mouse = await tester.createGesture(
          kind: PointerDeviceKind.mouse,
        );
        await mouse.addPointer(location: Offset.zero);
        addTearDown(mouse.removePointer);
        Future<MouseCursor> cursorOverText() async {
          final RenderMarkdownFlowText box = _flowTexts(tester).single;
          await mouse.moveTo(Offset.zero);
          await tester.pump();
          await mouse.moveTo(
            _globalGlyph(box, box.leafText.indexOf('b')).center,
          );
          await tester.pump();
          return RendererBinding.instance.mouseTracker.debugDeviceActiveCursor(
            1,
          )!;
        }

        final FocusNode focus = FocusNode();
        addTearDown(focus.dispose);
        await _pumpSelection(tester, focus, cutParagraph);
        expect(await cursorOverText(), SystemMouseCursors.text);
        await _pump(tester, cutParagraph, selectable: false);
        expect(await cursorOverText(), SystemMouseCursors.basic);
      },
    );
  });
}
