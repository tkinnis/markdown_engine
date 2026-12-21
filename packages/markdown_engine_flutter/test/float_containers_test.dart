// Floats reach the blocks after them: a floated image
// (`img align="left|right"`) under `MarkdownOptions.github()` carries its
// room through every container (lists, quotes, alerts, `details`, definition
// lists, footnote definitions, aligned blocks) and the top-level flow of both
// hosts, compared with Chrome's layout of GitHub's markup in Ahem at 16 px
// (test/fixtures/chrome/float_layout_chrome.json).
//
// Where the engine draws its own chrome (a `details` card, an alert card, a
// quote's padding), a line is compared with the float's margin edge or with
// the same block drawn without the float.
//
// Each test names the mutation that fails it.
import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data' show ByteData, Uint8List;
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart' show LogicalKeyboardKey;
import 'package:flutter_test/flutter_test.dart';
// ignore: implementation_imports
import 'package:markdown_engine/src/float_hosts.dart' show MarkdownFloatSide;
import 'package:markdown_engine_flutter/markdown_engine_flutter.dart';
// ignore: implementation_imports
import 'package:markdown_engine_flutter/src/fast_text.dart'
    show
        MarkdownTextLeaf,
        RenderHorizontalOverflowBox,
        RenderLinelessInlines,
        RenderMarkdownFlowText,
        debugFlowTextInstances,
        debugResetFlowTextInstances;
// ignore: implementation_imports
import 'package:markdown_engine_flutter/src/float_flow.dart'
    show
        FloatExclusion,
        FloatExclusions,
        MarkdownFlowBox,
        RenderMarkdownFlowRoot,
        paintOutsideFloats;
// ignore: implementation_imports
import 'package:markdown_engine_flutter/src/flow_padding.dart'
    show RenderMarkdownFlowPadding;
// ignore: implementation_imports
import 'package:markdown_engine_flutter/src/flow_transparent.dart'
    show isFlowTransparent;
// ignore: implementation_imports
import 'package:markdown_engine_flutter/src/row_repaint.dart'
    show
        RenderFirstChildBaselineColumn,
        RenderMarkdownItemRow,
        RenderMarkdownRowBox;
// ignore: implementation_imports
import 'package:markdown_engine_flutter/src/table_span_layout.dart'
    show MarkdownTable, RenderMarkdownTable;

import 'support/png_data_url.dart';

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

/// The case's Markdown with its image sources as data URLs, each image
/// shaped as its `width` and `height` attributes are ([_pngShaped]).
String _markdownOf(Map<String, Object?> c) => (c['markdown']! as String)
    .replaceAllMapped(RegExp('<img [^>]*>'), (Match m) {
      final String tag = m[0]!;
      int? attribute(String name) =>
          int.tryParse(RegExp('$name="(\\d+)"').firstMatch(tag)?[1] ?? '');
      final int? width = attribute('width');
      final int? height = attribute('height');
      final String source = width != null && height != null
          ? _pngShaped(width, height)
          : _png;
      return tag.replaceFirst(RegExp(r'src="[a-z]\.png"'), 'src="$source"');
    });

/// A PNG data URL of one grey whose shape is [width] by [height] reduced by
/// their greatest common divisor: an image whose own shape is the one its
/// attributes give, so a float's size is the same before and after the
/// image decodes, whichever test decoded it first. The grey is opaque, or
/// with [alpha] `0` fully transparent.
String _pngShaped(int width, int height, {int alpha = 0xff}) {
  final int d = width.gcd(height);
  return pngDataUrl(
    0x80,
    0x80,
    0x80,
    alpha: alpha,
    width: width ~/ d,
    height: height ~/ d,
  );
}

Rect _rect(Object? raw) {
  final List<double> v = <double>[
    for (final Object? n in raw! as List<Object?>) (n! as num).toDouble(),
  ];
  return Rect.fromLTWH(v[0], v[1], v[2], v[3]);
}

Rect _box(Map<String, Object?> c, String name) =>
    _rect((c['boxes']! as Map<String, Object?>)[name]);

Rect _image(Map<String, Object?> c, String name) =>
    _rect((c['images']! as Map<String, Object?>)[name]);

/// The leftmost glyph x of the fixture's line [index] of [name].
double _lineX(Map<String, Object?> c, String name, [int index = 0]) =>
    (((c['lines']! as Map<String, Object?>)[name]! as List<Object?>)[index]!
                as List<Object?>)
            .first!
        as double;

/// The rightmost glyph x of the fixture's line [index] of [name].
double _lineRight(Map<String, Object?> c, String name, [int index = 0]) =>
    (((c['lines']! as Map<String, Object?>)[name]! as List<Object?>)[index]!
                as List<Object?>)
            .last!
        as double;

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

String _img(String align, int width, int height, {int alpha = 0xff}) =>
    '<img align="$align" width="$width" height="$height" alt="" '
    'src="${_pngShaped(width, height, alpha: alpha)}">';

/// The two hosts every case runs in.
enum _Host { scrolling, nonScrolling }

final GlobalKey _viewKey = GlobalKey();

/// Pumps [source] in [host], [width] wide, in [direction].
Future<void> _pump(
  WidgetTester tester,
  String source, {
  required _Host host,
  double width = 600,
  MarkdownThemeData? theme,
  MarkdownOptions options = _github,
  TextDirection direction = TextDirection.ltr,
  MarkdownRenderOptions renderOptions = const MarkdownRenderOptions(),
  MarkdownBlockDecorations? blockDecorations,
  FocusNode? focusNode,
  GlobalKey? boundary,
  MarkdownController? controller,
}) async {
  await tester.binding.setSurfaceSize(const Size(800, 2400));
  addTearDown(() => tester.binding.setSurfaceSize(null));
  final Widget view = MarkdownView(
    source,
    key: _viewKey,
    theme: theme ?? _theme(),
    options: options,
    padding: EdgeInsets.zero,
    scrollable: host == _Host.scrolling,
    renderOptions: renderOptions,
    blockDecorations: blockDecorations,
    focusNode: focusNode,
    controller: controller,
  );
  await tester.pumpWidget(
    MaterialApp(
      home: Scaffold(
        body: Directionality(
          textDirection: direction,
          child: DefaultTextStyle(
            style: const TextStyle(),
            child: Align(
              alignment: Alignment.topLeft,
              child: RepaintBoundary(
                key: boundary,
                child: SizedBox(
                  width: width,
                  height: 2200.0,
                  child: host == _Host.scrolling
                      ? view
                      : SingleChildScrollView(child: view),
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
    tester.getTopLeft(find.byKey(_viewKey));

/// The text leaf whose leaf text holds [text].
MarkdownTextLeaf _leafHolding(WidgetTester tester, String text) =>
    (Set<RenderObject>.identity()..addAll(tester.allRenderObjects))
        .whereType<MarkdownTextLeaf>()
        .where((MarkdownTextLeaf leaf) => leaf.isContentLeaf)
        .singleWhere((MarkdownTextLeaf leaf) => leaf.leafText.contains(text));

/// The rectangle, relative to the view, of the glyphs of [text] in the leaf
/// that holds it.
Rect _glyphs(WidgetTester tester, String text) {
  final MarkdownTextLeaf leaf = _leafHolding(tester, text);
  final int start = leaf.leafText.indexOf(text);
  final RenderBox box = leaf as RenderBox;
  Rect? all;
  for (int i = start; i < start + text.length; i++) {
    if (text[i - start].trim().isEmpty) {
      continue;
    }
    final Rect? r = leaf.textRangeRect(i, i + 1);
    if (r == null) {
      continue;
    }
    all = all == null ? r : all.expandToInclude(r);
  }
  return all!.shift(box.localToGlobal(Offset.zero) - _viewOrigin(tester));
}

/// The glyphs of the first line of the text leaf that holds [text],
/// relative to the view.
Rect _firstLine(WidgetTester tester, String text) {
  final MarkdownTextLeaf leaf = _leafHolding(tester, text);
  final Offset origin =
      (leaf as RenderBox).localToGlobal(Offset.zero) - _viewOrigin(tester);
  Rect? line;
  for (int i = 0; i < leaf.leafText.length; i++) {
    final Rect? r = leaf.textRangeRect(i, i + 1);
    if (r == null || leaf.leafText[i].trim().isEmpty) {
      continue;
    }
    if (line != null && r.top > line.top - origin.dy) {
      break;
    }
    line = line == null
        ? r.shift(origin)
        : line.expandToInclude(r.shift(origin));
  }
  return line!;
}

/// The box of the text leaf that holds [text], relative to the view.
Rect _leafBox(WidgetTester tester, String text) =>
    _rectOf(tester, _leafHolding(tester, text) as RenderBox);

/// The x a line at [top] starts at beside [float], a left float: its margin
/// edge while the line lies beside it, the content edge [x0] below it.
double _besideOrBelow(Rect float, double top, {double x0 = 0}) =>
    top < float.bottom ? float.right + 20 : x0;

/// The floats placed in the view, relative to it, from every flow text.
List<Rect> _floats(WidgetTester tester) => <Rect>[
  for (final RenderMarkdownFlowText box in _flowTexts(tester))
    for (final FloatExclusion float in box.placedFloats.floats)
      float.imageRect.shift(
        box.localToGlobal(Offset.zero) - _viewOrigin(tester),
      ),
];

/// The one float placed in the view.
Rect _float(WidgetTester tester) => _floats(tester).single;

/// The rectangle of [box] relative to the view.
Rect _rectOf(WidgetTester tester, RenderBox box) =>
    (box.localToGlobal(Offset.zero) - _viewOrigin(tester)) & box.size;

/// How far the document extends, from the view's top: the scrolling host's
/// scroll extent, or the non-scrolling host's row column.
double _documentExtent(WidgetTester tester, _Host host) {
  final Set<RenderObject> all = Set<RenderObject>.identity()
    ..addAll(tester.allRenderObjects);
  if (host == _Host.scrolling) {
    return all.whereType<RenderSliverList>().single.geometry!.scrollExtent;
  }
  final RenderFirstChildBaselineColumn rows = all
      .whereType<RenderFirstChildBaselineColumn>()
      .singleWhere(
        (RenderFirstChildBaselineColumn c) => c.floatHostRows.isNotEmpty,
      );
  return _rectOf(tester, rows).bottom;
}

/// Runs [body] in each host.
void _bothHosts(
  String description,
  Future<void> Function(WidgetTester tester, _Host host) body,
) {
  for (final _Host host in _Host.values) {
    testWidgets('$description (${host.name})', (WidgetTester tester) async {
      await body(tester, host);
    });
  }
}

/// Every render box between a flow text built to receive floats and its row,
/// read up from the flow text, that neither carries floats on
/// ([MarkdownFlowBox]) nor is transparent to them ([isFlowTransparent]); a
/// table's subtree, which avoids floats as a whole, is not walked.
List<String> _flowCensus(WidgetTester tester) {
  final List<String> breaks = <String>[];
  for (final RenderMarkdownFlowText leaf in _flowTexts(tester)) {
    if (!leaf.mayReceiveFloats) {
      continue;
    }
    final List<RenderObject> path = <RenderObject>[];
    RenderObject? node = leaf.parent;
    bool inTable = false;
    while (node is RenderBox && node is! RenderMarkdownRowBox) {
      if (node is RenderHorizontalOverflowBox && node.shrinksToFit) {
        inTable = true;
        break;
      }
      path.add(node);
      node = node.parent;
    }
    if (inTable) {
      continue;
    }
    for (final RenderObject box in path) {
      if (box is! MarkdownFlowBox && !isFlowTransparent(box as RenderBox)) {
        breaks.add('${box.runtimeType} above "${leaf.leafText}"');
      }
    }
  }
  return breaks;
}

void main() {
  group('the blocks after a float against the Chrome fixture', () {
    // Mutation: end the float at its host (a row hands no floats on).
    _bothHosts(
      'A: the next paragraph, list item and quote lie beside the float, the '
      'code block below it',
      (WidgetTester tester, _Host host) async {
        final Map<String, Object?> c = _case('a_paragraph_then_blocks');
        await _pump(tester, _markdownOf(c), host: host);
        final Rect float = _float(tester);
        expect(float.left, closeTo(_image(c, 'float').left, 1));
        expect(float.top, closeTo(_image(c, 'float').top, 1));
        expect(_glyphs(tester, 'Second').left, closeTo(_lineX(c, 'second'), 1));
        expect(_glyphs(tester, 'List').left, closeTo(_lineX(c, 'item'), 1));
        // The quote lies below the float in both; its text returns to the
        // quote's padding.
        final Rect quote = _glyphs(tester, 'Quote');
        expect(quote.top, greaterThanOrEqualTo(float.bottom));
        // The code block lies below the float too (Chrome: its box at 184,
        // the float's bottom at 120), its text at the block's own padding.
        expect(
          _box(c, 'code').top,
          greaterThanOrEqualTo(_image(c, 'float').bottom),
        );
        final Rect code = _glyphs(tester, 'code');
        expect(
          _leafBox(tester, 'code').top,
          greaterThanOrEqualTo(float.bottom),
        );
        await _pump(tester, '> Quote text\n', host: host);
        final double quoteX = _glyphs(tester, 'Quote').left;
        expect(quote.left, closeTo(quoteX, 1));
        await _pump(tester, '```\ncode\n```\n', host: host);
        expect(code.left, closeTo(_glyphs(tester, 'code').left, 1));
      },
    );

    // Mutation: end the float at its host (the next paragraph lies beside
    // the float's margin edge or at its old top).
    _bothHosts(
      'C, D and H: the paragraph after a float wider than the column, a '
      'mid-line float and a root float block',
      (WidgetTester tester, _Host host) async {
        // C: the float takes the whole 300 px column; the host's text and
        // the next paragraph lie below it, at the column's start.
        final Map<String, Object?> wide = _case('c_float_wider_than_column');
        await _pump(tester, _markdownOf(wide), host: host, width: 300);
        final Rect wideFloat = _float(tester);
        expect(wideFloat.width, closeTo(_image(wide, 'float').width, 1));
        final Rect next = _glyphs(tester, 'Next');
        expect(next.left, closeTo(_lineX(wide, 'next'), 1));
        expect(
          _leafBox(tester, 'Next').top,
          greaterThanOrEqualTo(wideFloat.bottom),
        );

        // D: a float anchored mid-line starts on the line after its anchor;
        // the paragraph after the host lies beside it while it reaches.
        final Map<String, Object?> mid = _case('d_mid_line_anchor');
        await _pump(
          tester,
          '${_markdownOf(mid)}\nNext ${'z' * 40}.\n',
          host: host,
        );
        final Rect midFloat = _float(tester);
        expect(midFloat.left, closeTo(_image(mid, 'float').left, 1));
        expect(midFloat.top, closeTo(_image(mid, 'float').top, 1));
        expect(_glyphs(tester, 'xxxx').left, closeTo(_lineX(mid, 'host'), 1));
        // The host's last line (Chrome: at 76) lies below the float (64), so
        // the next paragraph starts at the column's start below it.
        expect(
          _leafBox(tester, 'Next').top,
          greaterThanOrEqualTo(midFloat.bottom),
        );
        expect(_glyphs(tester, 'Next').left, 0);

        // H: a block whose only content is a right float, then a paragraph
        // that wraps beside it from the float's top.
        final Map<String, Object?> root = _case('h_root_float_block');
        await _pump(tester, _markdownOf(root), host: host);
        final Rect rootFloat = _float(tester);
        expect(rootFloat.left, closeTo(_image(root, 'float').left, 1));
        expect(rootFloat.top, closeTo(_image(root, 'float').top, 1));
        final Rect text = _leafBox(tester, 'Text beside');
        expect(text.top, closeTo(_box(root, 'text').top, 1));
        final Rect firstLine = _firstLine(tester, 'Text beside');
        expect(firstLine.left, closeTo(_lineX(root, 'text'), 1));
        expect(firstLine.right, closeTo(_lineRight(root, 'text'), 1));
      },
    );

    // Mutations: shrink tables to the band; put `hr` below the float;
    // classify the table's overflow box as shrinking to the band.
    _bothHosts(
      'B: a table sits beside the float when it fits and below it when it '
      'does not, and a thematic break shrinks to the band',
      (WidgetTester tester, _Host host) async {
        final Map<String, Object?> c = _case('b_boxes_after_float');
        await _pump(tester, _markdownOf(c), host: host);
        final RenderHorizontalOverflowBox table =
            (Set<RenderObject>.identity()..addAll(tester.allRenderObjects))
                .whereType<RenderHorizontalOverflowBox>()
                .single;
        final Rect tableRect = _rectOf(tester, table);
        final Rect fxTable = _box(c, 'table');
        expect(tableRect.left, closeTo(fxTable.left, 1));
        // Chrome's table is 314 px wide; the engine's cells are its own, so
        // the width is compared with the same table drawn alone.
        expect(tableRect.width, closeTo(fxTable.width, 2));
        expect(tableRect.width, lessThan(600 - 120));
        expect(_glyphs(tester, 'cell').left, closeTo(_lineX(c, 'cell'), 1));
        expect(
          _glyphs(tester, 'Heading').left,
          closeTo(_lineX(c, 'heading'), 1),
        );
        expect(_glyphs(tester, 'After').left, closeTo(_lineX(c, 'after'), 1));

        // A table wider than the band goes below the float.
        await _pump(
          tester,
          '${_img('left', 100, 120)}Text.\n\n'
          '| H |\n| --- |\n| ${'wide ' * 26}|\n',
          host: host,
        );
        final Rect wide = _rectOf(
          tester,
          (Set<RenderObject>.identity()..addAll(tester.allRenderObjects))
              .whereType<RenderHorizontalOverflowBox>()
              .single,
        );
        expect(wide.top, greaterThanOrEqualTo(_float(tester).bottom - 0.5));
        expect(wide.left, 0);

        // A thematic break beside the float takes the band's width.
        await _pump(
          tester,
          '${_img('left', 100, 120)}Text.\n\n---\n\nAfter.\n',
          host: host,
        );
        final Rect float = _float(tester);
        final RenderBox rule = tester.renderObject<RenderBox>(
          find.byWidgetPredicate(
            (Widget w) =>
                w is ColoredBox &&
                w.child is SizedBox &&
                (w.child! as SizedBox).height ==
                    const MarkdownBlockMetrics().thematicBreakThickness,
          ),
        );
        final Rect ruleRect = _rectOf(tester, rule);
        expect(ruleRect.top, lessThan(float.bottom));
        expect(ruleRect.left, closeTo(float.right + 20, 1));
        expect(ruleRect.right, closeTo(600, 1));
      },
    );

    // Mutation: a list item holds its floats (the item row hands none on).
    _bothHosts(
      'E: a float at a tight list item\'s start reaches the next item and the '
      'paragraph after the list',
      (WidgetTester tester, _Host host) async {
        final Map<String, Object?> c = _case('e_tight_item_start');
        await _pump(tester, _markdownOf(c), host: host);
        final Rect float = _float(tester);
        // Chrome's item content starts 32 px in; the engine's marker gutter
        // is its own, so the float stands at the item's content edge and each
        // line is compared with the float's margin edge.
        final Rect fxFloat = _image(c, 'float');
        expect(float.left, _leafBox(tester, 'Item A').left);
        expect(float.top, closeTo(fxFloat.top, 1));
        expect(
          _glyphs(tester, 'Item A').left - float.right,
          closeTo(_lineX(c, 'itemA') - fxFloat.right, 1),
        );
        expect(
          _glyphs(tester, 'Item B').left - float.right,
          closeTo(_lineX(c, 'itemB') - fxFloat.right, 1),
        );
        expect(
          _glyphs(tester, 'After list').left - float.right,
          closeTo(_lineX(c, 'after') - fxFloat.right, 1),
        );
      },
    );

    // Mutation: stack the floats of one paragraph vertically.
    _bothHosts('G: three floats stack left, left and right', (
      WidgetTester tester,
      _Host host,
    ) async {
      final Map<String, Object?> c = _case('g_three_floats');
      await _pump(tester, '${_markdownOf(c)}\nNext paragraph.\n', host: host);
      final List<Rect> floats = _floats(tester);
      expect(floats, hasLength(3));
      for (final (int i, String name) in <(int, String)>[
        (0, 'first'),
        (1, 'second'),
        (2, 'third'),
      ]) {
        expect(floats[i].left, closeTo(_image(c, name).left, 1));
        expect(floats[i].top, closeTo(_image(c, name).top, 1));
      }
      expect(_glyphs(tester, 'Three').left, closeTo(_lineX(c, 'host'), 1));
      // The next paragraph lies between the first left float's bottom and
      // the right float's margin edge: below the 40 px float, beside the
      // 60 px one.
      final Rect next = _glyphs(tester, 'Next');
      expect(next.left, closeTo(floats[1].right + 20, 1));
      expect(next.right, lessThanOrEqualTo(floats[2].left - 20 + 0.5));
    });
  });

  group('headings and markers beside a float', () {
    // Mutation: build the heading's fast path FastMarkdownText under the
    // flag (the heading avoids the float as a whole).
    _bothHosts('a heading beside a float, on both heading paths', (
      WidgetTester tester,
      _Host host,
    ) async {
      final Map<String, Object?> c = _case('heading_beside_float');
      await _pump(tester, _markdownOf(c), host: host);
      expect(_glyphs(tester, 'Heading').left, closeTo(_lineX(c, 'heading'), 1));
      // The engine's heading is taller than GitHub's (its own top padding and
      // rule), so the paragraph after it may lie below the float.
      final Rect after = _glyphs(tester, 'After');
      expect(
        after.left,
        closeTo(
          _besideOrBelow(_float(tester), _leafBox(tester, 'After').top),
          1,
        ),
      );
      expect(_leafHolding(tester, 'Heading'), isA<RenderMarkdownFlowText>());
      // The rich path: a heading whose inlines are not plain text.
      await _pump(
        tester,
        _markdownOf(c).replaceFirst('## Heading', '## Head*ing*'),
        host: host,
      );
      expect(_glyphs(tester, 'Head').left, closeTo(_lineX(c, 'heading'), 1));
    });

    // Mutation: keep the marker in its column (the marker stays at the
    // item's start edge while its first line moves beside the float).
    _bothHosts('a list marker sits just before its shortened first line', (
      WidgetTester tester,
      _Host host,
    ) async {
      final Map<String, Object?> c = _case('list_beside_float');
      await _pump(tester, _markdownOf(c), host: host);
      expect(_glyphs(tester, 'one').left, closeTo(_lineX(c, 'one'), 1));
      expect(_glyphs(tester, 'two').left, closeTo(_lineX(c, 'two'), 1));
      final List<RenderMarkdownItemRow> rows =
          (Set<RenderObject>.identity()..addAll(tester.allRenderObjects))
              .whereType<RenderMarkdownItemRow>()
              .toList();
      expect(rows, hasLength(2));
      for (final RenderMarkdownItemRow row in rows) {
        final Rect rowRect = _rectOf(tester, row);
        final Rect marker = _rectOf(tester, row.firstChild!);
        final Rect content = _rectOf(tester, row.lastChild!);
        // Without a float the marker starts at the row's start edge and the
        // content one gutter later; beside the float the marker moves with
        // the first line, one gutter before it.
        final double gutter = content.left - rowRect.left;
        expect(gutter, greaterThan(0));
        expect(marker.left, closeTo(_lineX(c, 'one') - gutter, 1));
      }
    });

    // Mutation: place the marker of a right-to-left item by the
    // left-to-right rule.
    _bothHosts(
      'a right-to-left item beside a right float puts its marker just before '
      'the shortened first line, on the right',
      (WidgetTester tester, _Host host) async {
        await _pump(
          tester,
          '${_img('right', 100, 120)}שלום.\n\n- אחד\n- שתיים\n',
          host: host,
          direction: TextDirection.rtl,
        );
        final Rect float = _float(tester);
        expect(float.right, closeTo(600, 1));
        final List<RenderMarkdownItemRow> rows =
            (Set<RenderObject>.identity()..addAll(tester.allRenderObjects))
                .whereType<RenderMarkdownItemRow>()
                .toList();
        expect(rows, hasLength(2));
        for (final RenderMarkdownItemRow row in rows) {
          final Rect rowRect = _rectOf(tester, row);
          final Rect marker = _rectOf(tester, row.firstChild!);
          final Rect content = _rectOf(tester, row.lastChild!);
          // Without a float the marker ends at the row's right edge and the
          // content one gutter before it; beside the right float the first
          // line ends at the float's margin edge and the marker one gutter
          // after it.
          final double gutter = rowRect.right - content.right;
          expect(gutter, greaterThan(0));
          expect(marker.right, closeTo(float.left - 20 + gutter, 1));
        }
      },
    );
  });

  group('containers beside a float', () {
    // Mutation: lay the alert card out as a box that avoids floats (it
    // shrinks to the band).
    _bothHosts(
      'a tall alert beside a short float keeps its card, and its lines below '
      'the float return to its padding',
      (WidgetTester tester, _Host host) async {
        const String alert =
            '> [!NOTE]\n> Alert body text long enough to wrap onto several '
            'lines beside and below the float here and there again, and on '
            'for two more lines below the float to close the body.\n';
        await _pump(tester, alert, host: host);
        final Rect plainAlert = _rectOf(
          tester,
          tester.renderObject<RenderBox>(
            find
                .byWidgetPredicate(
                  (Widget w) =>
                      w is Semantics && w.properties.label == 'Note alert',
                )
                .first,
          ),
        );
        final double bodyX = _glyphs(tester, 'Alert').left;
        await _pump(
          tester,
          '${_img('left', 100, 160)}Before.\n\n$alert',
          host: host,
        );
        final Rect float = _float(tester);
        final RenderBox card = tester.renderObject<RenderBox>(
          find
              .byWidgetPredicate(
                (Widget w) =>
                    w is Semantics && w.properties.label == 'Note alert',
              )
              .first,
        );
        final Rect cardRect = _rectOf(tester, card);
        expect(cardRect.top, lessThan(float.bottom));
        expect(cardRect.left, plainAlert.left);
        expect(cardRect.width, plainAlert.width);
        final RenderMarkdownFlowText body =
            _leafHolding(tester, 'Alert') as RenderMarkdownFlowText;
        final Rect first = _glyphs(tester, 'Alert');
        expect(first.left, closeTo(float.right + 20, 1));
        // The body's last line lies below the float, at the body's own
        // padding.
        final String text = body.leafText;
        final Rect last = body
            .textRangeRect(text.length - 1, text.length)!
            .shift(body.localToGlobal(Offset.zero) - _viewOrigin(tester));
        expect(last.top, greaterThanOrEqualTo(float.bottom));
        // The last line starts at the body's padding.
        double lastLineLeft = last.left;
        for (int i = 0; i < text.length; i++) {
          final Rect? r = body
              .textRangeRect(i, i + 1)
              ?.shift(body.localToGlobal(Offset.zero) - _viewOrigin(tester));
          if (r != null && r.top == last.top && r.left < lastLineLeft) {
            lastLineLeft = r.left;
          }
        }
        expect(lastLineLeft, closeTo(bodyX, 1));

        // Chrome's case: the card starts at the float's bottom, at the
        // column's start and full width, its body lines at its padding.
        final Map<String, Object?> c = _case('tall_alert_beside_short_float');
        await _pump(tester, _markdownOf(c), host: host);
        final Rect fixtureCard = _rectOf(
          tester,
          tester.renderObject<RenderBox>(
            find
                .byWidgetPredicate(
                  (Widget w) =>
                      w is Semantics && w.properties.label == 'Note alert',
                )
                .first,
          ),
        );
        expect(fixtureCard.left, closeTo(_box(c, 'alert').left, 1));
        expect(fixtureCard.top, closeTo(_box(c, 'alert').top, 1));
        expect(fixtureCard.width, closeTo(_box(c, 'alert').width, 1));
        expect(_glyphs(tester, 'Alert').left, closeTo(bodyX, 1));
      },
    );

    // Mutation: make `details` a root of its floats (it hands none on).
    _bothHosts('a float inside an open details reaches the next paragraph', (
      WidgetTester tester,
      _Host host,
    ) async {
      final Map<String, Object?> c = _case('float_in_open_details');
      await _pump(tester, _markdownOf(c), host: host);
      final Rect float = _float(tester);
      expect(_glyphs(tester, 'Inside').left, closeTo(float.right + 20, 1));
      final Rect after = _glyphs(tester, 'After');
      expect(after.top, lessThan(float.bottom));
      // Chrome: the paragraph after the details starts at the float's margin
      // edge (120 for the float at 0).
      expect(after.left - float.right, closeTo(_lineX(c, 'after') - 100, 1));
    });

    // Mutation: keep the quote's fast path FastMarkdownText under the flag.
    _bothHosts(
      'a one-paragraph quote and a two-paragraph quote after a float: lines '
      'beside it start at its edge, lines below return to the quote padding',
      (WidgetTester tester, _Host host) async {
        final Map<String, Object?> one = _case(
          'quote_one_paragraph_after_float',
        );
        await _pump(tester, _markdownOf(one), host: host);
        expect(_leafHolding(tester, 'Quote'), isA<RenderMarkdownFlowText>());
        expect(_glyphs(tester, 'Quote').left, closeTo(_lineX(one, 'text'), 1));
        final Map<String, Object?> two = _case(
          'quote_two_paragraphs_after_float',
        );
        await _pump(tester, _markdownOf(two), host: host);
        expect(_glyphs(tester, 'First').left, closeTo(_lineX(two, 'first'), 1));
        expect(
          _glyphs(tester, 'Second quote').left,
          closeTo(_lineX(two, 'second'), 1),
        );

        // A short float: the quote's later lines lie below it, at the quote's
        // own padding.
        const String quote =
            '> Quote text long enough to wrap beside and then below the '
            'float here, and on for one more line after that one.\n';
        await _pump(tester, quote, host: host);
        final double plainX = _glyphs(tester, 'Quote').left;
        await _pump(
          tester,
          '${_img('left', 100, 80)}Before.\n\n$quote',
          host: host,
        );
        final Rect float = _float(tester);
        final RenderMarkdownFlowText leaf =
            _leafHolding(tester, 'Quote') as RenderMarkdownFlowText;
        expect(_glyphs(tester, 'Quote').left, closeTo(float.right + 20, 1));
        final String text = leaf.leafText;
        final Offset origin =
            leaf.localToGlobal(Offset.zero) - _viewOrigin(tester);
        final int afterStart = text.indexOf('after');
        final Rect below = leaf
            .textRangeRect(afterStart, afterStart + 1)!
            .shift(origin);
        expect(below.top, greaterThanOrEqualTo(float.bottom));
        // The line that holds "after" starts at the quote's padding.
        double lineLeft = below.left;
        for (int i = 0; i < text.length; i++) {
          final Rect? r = leaf.textRangeRect(i, i + 1);
          if (r != null && r.shift(origin).top == below.top) {
            lineLeft = r.shift(origin).left < lineLeft
                ? r.shift(origin).left
                : lineLeft;
          }
        }
        expect(lineLeft, closeTo(plainX, 1));
      },
    );

    // Mutation: build the footnote inline group's leaf without asking
    // inlineLeafFor for a flow text (the group's list runs under the float).
    _bothHosts('a footnote inline group lies beside the float its definition '
        'holds', (WidgetTester tester, _Host host) async {
      await _pump(
        tester,
        'Text[^1]\n\n[^1]: ${_img('left', 72, 80)}\n\n'
        '    - alpha\n      - beta\n',
        host: host,
      );
      final Rect float = _float(tester);
      final Rect alpha = _glyphs(tester, 'alpha');
      expect(alpha.top, lessThan(float.bottom));
      expect(alpha.left, greaterThanOrEqualTo(float.right + 20 - 0.5));
      final Rect beta = _glyphs(tester, 'beta');
      expect(
        beta.left,
        greaterThan(alpha.left),
        reason: 'the nested item lies inside the group, after its marker',
      );
      // The group's leaf is a flow text built to receive floats, holding
      // the list as an inline block.
      RenderObject? group = (_leafHolding(tester, 'alpha') as RenderBox).parent;
      while (group != null &&
          !(group is RenderMarkdownFlowText && group.mayReceiveFloats)) {
        group = group.parent;
      }
      expect(group, isNotNull);
    });

    // Mutation: lay a definition's body out as a box that avoids floats.
    _bothHosts(
      'a definition list, a footnote definition and an aligned block',
      (WidgetTester tester, _Host host) async {
        final Map<String, Object?> dl = _case('definition_list_after_float');
        await _pump(tester, _markdownOf(dl), host: host);
        expect(_glyphs(tester, 'Term').left, closeTo(_lineX(dl, 'term'), 1));
        expect(
          _glyphs(tester, 'Definition').left,
          closeTo(_lineX(dl, 'definition'), 1),
        );

        final Map<String, Object?> aligned = _case('aligned_block_after_float');
        await _pump(tester, _markdownOf(aligned), host: host);
        expect(
          _glyphs(tester, 'Centered').left,
          closeTo(_lineX(aligned, 'text'), 1),
        );

        // The back-links are their own line after the block that holds the
        // float, beside it at its margin edge.
        final Map<String, Object?> note = _case('footnote_definition_float');
        await _pump(tester, _markdownOf(note), host: host);
        final Rect float = _float(tester);
        final Rect fxFloat = _image(note, 'float');
        final Rect arrow = _glyphs(tester, '↩');
        expect(
          arrow.left - float.right,
          closeTo(_box(note, 'backLink').left - fxFloat.right, 1),
        );
      },
    );

    // Mutations: place a box that avoids floats against the band's left
    // edge in a right-to-left flow; lay a top-level row or a column with no
    // direction of its own out left to right.
    for (final (String name, String table) in <(String, String)>[
      ('at the top level', '| H |\n| --- |\n| c |\n'),
      ('in a quote', '> | H |\n> | --- |\n> | c |\n'),
      ('in an alert', '> [!NOTE]\n> x\n>\n> | H |\n> | --- |\n> | c |\n'),
    ]) {
      _bothHosts(
        'a right-to-left table $name after a left float sits against the '
        'band\'s start edge, on the right',
        (WidgetTester tester, _Host host) async {
          Rect tableRect() => _rectOf(
            tester,
            (Set<RenderObject>.identity()..addAll(tester.allRenderObjects))
                .whereType<RenderHorizontalOverflowBox>()
                .single,
          );
          await _pump(
            tester,
            'שלום.\n\n$table',
            host: host,
            direction: TextDirection.rtl,
          );
          final Rect plain = tableRect();
          await _pump(
            tester,
            '$_tallFloatשלום.\n\n$table',
            host: host,
            direction: TextDirection.rtl,
          );
          final Rect float = _float(tester);
          expect(float.left, 0);
          final Rect beside = tableRect();
          expect(beside.top, lessThan(float.bottom));
          expect(beside.right, closeTo(plain.right, 1));
          expect(beside.left, greaterThanOrEqualTo(float.right + 20 - 0.5));
        },
      );
    }

    // Mutation: hard-code a 20 px gap in the containers' float path.
    _bothHosts('floatGap: 0 beside a container puts its lines at the image '
        'edge', (WidgetTester tester, _Host host) async {
      await _pump(
        tester,
        '${_img('left', 100, 120)}Intro.\n\n- one\n\n> quote\n',
        host: host,
        theme: _theme(floatGap: 0),
      );
      final Rect float = _float(tester);
      expect(_glyphs(tester, 'one').left, closeTo(float.right, 1));
      expect(_glyphs(tester, 'quote').left, closeTo(float.right, 1));
    });
  });

  group('a block whose only content is a float', () {
    // Mutations: classify the float as drawing a line; count a float-only
    // block as empty; give it a gap of its own.
    _bothHosts(
      'between two paragraphs: one gap between them, and the second starts '
      'beside the float at its top',
      (WidgetTester tester, _Host host) async {
        await _pump(
          tester,
          'Before.\n\n<p>${_img('right', 100, 40)}</p>\n\nAfter.\n',
          host: host,
        );
        final Rect float = _float(tester);
        final Rect before = _leafBox(tester, 'Before');
        final Rect after = _leafBox(tester, 'After');
        expect(after.top - before.bottom, closeTo(16, 1));
        expect(float.top, closeTo(after.top, 1));
        expect(
          _glyphs(tester, 'After').right,
          lessThanOrEqualTo(float.left - 20 + 0.5),
        );
      },
    );

    // Mutation: give a float-only block a gap of its own inside a container
    // column (the quote's and the loose item's gaps double).
    for (final (String name, String plain, String floated)
        in <(String, String, String)>[
          (
            'a quote',
            '> Before.\n>\n> After.\n',
            '> Before.\n>\n> <p>${_img('right', 100, 40)}</p>\n>\n> After.\n',
          ),
          (
            'a loose list item',
            '- Before.\n\n  After.\n',
            '- Before.\n\n  <p>${_img('right', 100, 40)}</p>\n\n  After.\n',
          ),
        ]) {
      _bothHosts(
        'between two paragraphs of $name: the gap between them is the one '
        'they take without it, and the second starts at the float\'s top',
        (WidgetTester tester, _Host host) async {
          await _pump(tester, plain, host: host);
          final double plainGap =
              _leafBox(tester, 'After').top - _leafBox(tester, 'Before').bottom;
          await _pump(tester, floated, host: host);
          final Rect float = _float(tester);
          final Rect before = _leafBox(tester, 'Before');
          final Rect after = _leafBox(tester, 'After');
          expect(after.top - before.bottom, closeTo(plainGap, 1));
          expect(float.top, closeTo(after.top, 1));
        },
      );
    }

    // Mutations: skip building empty blocks; count a float-only block as
    // empty; let the document end at its last line.
    _bothHosts(
      'as the last block: one gap below the paragraph, and the document ends '
      'at the float\'s bottom',
      (WidgetTester tester, _Host host) async {
        await _pump(
          tester,
          'Before.\n\n<p>${_img('right', 100, 200)}</p>\n',
          host: host,
        );
        final Rect float = _float(tester);
        final Rect before = _leafBox(tester, 'Before');
        expect(float.top, closeTo(before.bottom + 16, 1));
        expect(_documentExtent(tester, host), closeTo(float.bottom, 1));
      },
    );

    // Mutation: count a float-only block as empty (the alert drops the
    // spacing above its body).
    _bothHosts('an alert whose body is only a floated image keeps the body '
        'spacing', (WidgetTester tester, _Host host) async {
      await _pump(tester, '> [!NOTE]\n> x\n', host: host);
      final double textTop =
          _leafBox(tester, 'x').top -
          _rectOf(
            tester,
            tester.renderObject<RenderBox>(
              find
                  .byWidgetPredicate(
                    (Widget w) =>
                        w is Semantics && w.properties.label == 'Note alert',
                  )
                  .first,
            ),
          ).top;
      await _pump(
        tester,
        '> [!NOTE]\n> <img align="left" width="40" height="40" src="$_png">\n',
        host: host,
      );
      final double floatTop =
          _float(tester).top -
          _rectOf(
            tester,
            tester.renderObject<RenderBox>(
              find
                  .byWidgetPredicate(
                    (Widget w) =>
                        w is Semantics && w.properties.label == 'Note alert',
                  )
                  .first,
            ),
          ).top;
      expect(floatTop, closeTo(textTop, 1));
    });

    // Mutation: let the document end at its last row's own extent (the
    // scrolling host hides its zero-extent row, and the float's node with
    // it).
    _bothHosts('a document whose only block is a float in an abbreviation '
        'extends to the float and draws it', (
      WidgetTester tester,
      _Host host,
    ) async {
      final SemanticsHandle semantics = tester.ensureSemantics();
      await _pump(
        tester,
        '<abbr title="T"><img src="$_png" align="left" width="40" '
        'height="40"></abbr>\n',
        host: host,
      );
      final Rect float = _float(tester);
      expect(float.size, const Size(40, 40));
      expect(_documentExtent(tester, host), closeTo(float.bottom, 1));
      expect(
        find.semantics.byPredicate(
          (SemanticsNode node) =>
              node.getSemanticsData().flagsCollection.isImage &&
              node.rect.size == const Size(40, 40),
        ),
        findsOne,
      );
      semantics.dispose();
    });

    // Mutation: contain the floats in the scrolling host only (the
    // non-scrolling notice overlaps the float).
    _bothHosts('the document\'s notice lies below the floats it holds', (
      WidgetTester tester,
      _Host host,
    ) async {
      await _pump(
        tester,
        'Last kept ${_img('right', 100, 200)}paragraph.\n\nCut.\n\nCut.\n',
        host: host,
        options: const MarkdownOptions.github(
          urlPolicy: MarkdownUrlPolicy.strict(allowSafeImageDataUrls: true),
          budgets: MarkdownBudgets(maxBlocks: 1),
        ),
      );
      final Rect float = _float(tester);
      final Rect notice = _rectOf(
        tester,
        tester.renderObject<RenderBox>(
          host == _Host.scrolling
              ? find
                    .descendant(
                      of: find.byType(SliverMarkdownOmissionNotice),
                      matching: find.byType(Padding),
                    )
                    .first
              : find.byType(MarkdownOmissionNotice),
        ),
      );
      expect(notice.top, greaterThanOrEqualTo(float.bottom - 0.5));
    });
  });

  group('every container after a float', () {
    /// A kitchen sink of every block kind, after a floated image tall enough
    /// to reach the first few of them.
    String kitchenSink({required bool float}) =>
        '${float ? _tallFloat : ''}Intro.\n\n'
        '- item one\n- item two\n  - nested item\n\n'
        '<details open>\n<summary>Summary line</summary>\n\nDetails body.\n\n'
        '</details>\n\n'
        '> [!NOTE]\n> Alert body.\n\n'
        '## Fast heading\n\n'
        '## Rich *heading*\n\n'
        '> Fast quote.\n\n'
        '> First of two.\n>\n> Second of two.\n\n'
        '1. ordered one\n2. ordered two\n\n'
        '<dl>\n<dt>Term</dt>\n<dd>Definition text.</dd>\n</dl>\n\n'
        '<div align="center">\n\nCentered text.\n\n</div>\n\n'
        '<figure>\n\nFigure body.\n\n<figcaption>Caption</figcaption>\n'
        '</figure>\n\n'
        '| H |\n| --- |\n| cell |\n\n'
        '```\ncode\n```\n\n'
        '---\n\n'
        'Note[^1].\n\n'
        '[^1]: Footnote text.\n';

    const MarkdownRenderOptions rendered = MarkdownRenderOptions(
      copyTextStyle: MarkdownTextStyle.rendered,
    );
    // Every block is decorated, so every row is a decoration anchor.
    final MarkdownBlockDecorations decorations = MarkdownBlockDecorations(
      blockIds: ValueNotifier<Set<String>>(<String>{
        for (final MarkdownBlockNode block
            in const MarkdownEngine()
                .parse(kitchenSink(float: true), options: _github)
                .blocks)
          block.blockId,
      }),
      painter: (Canvas canvas, MarkdownBlockDecorationDetails details) {},
    );

    // Mutations: replace one RenderFirstChildBaselineColumn by a stock
    // Column; drop a proxy from isFlowTransparent; let RenderMarkdownItemRow
    // use super.performLayout() under floats; treat a bordered foreground
    // RenderDecoratedBox as not transparent (the focused summary).
    _bothHosts(
      'a kitchen sink of every block after a float runs with every debug '
      'assertion on, its lines below the float at their own padding, and the '
      'summary beside the float takes focus and toggles',
      (WidgetTester tester, _Host host) async {
        await _pump(
          tester,
          kitchenSink(float: false),
          host: host,
          renderOptions: rendered,
          blockDecorations: decorations,
        );
        final Map<String, double> plainX = <String, double>{
          for (final String text in _sinkTexts)
            text: _glyphs(tester, text).left,
        };
        final FocusNode focus = FocusNode();
        addTearDown(focus.dispose);
        await _pump(
          tester,
          kitchenSink(float: true),
          host: host,
          renderOptions: rendered,
          blockDecorations: decorations,
          focusNode: focus,
        );
        final Rect float = _float(tester);
        expect(float.size, const Size(100, 300));
        // The list, the details and the alert lie beside the float.
        for (final String text in <String>['item one', 'Summary line']) {
          expect(_leafBox(tester, text).top, lessThan(float.bottom));
        }
        for (final String text in _sinkTexts) {
          final Rect glyphs = _glyphs(tester, text);
          // A line lies beside the float while its line box, from its leaf's
          // top, crosses the float's margin box.
          if (_leafBox(tester, text).top >= float.bottom) {
            expect(glyphs.left, closeTo(plainX[text]!, 1), reason: text);
          } else {
            expect(
              glyphs.left,
              greaterThanOrEqualTo(float.right + 20 - 0.5),
              reason: text,
            );
          }
        }
        expect(_flowCensus(tester), isEmpty);

        // The summary beside the float takes focus and toggles.
        final Rect summary = _glyphs(tester, 'Summary');
        expect(summary.top, lessThan(float.bottom));
        expect(summary.left, greaterThanOrEqualTo(float.right + 20 - 0.5));
        for (int i = 0; i < 40; i++) {
          await tester.sendKeyEvent(LogicalKeyboardKey.tab);
          await tester.pump();
          final RenderDecoratedBox? ring =
              (Set<RenderObject>.identity()..addAll(tester.allRenderObjects))
                  .whereType<RenderDecoratedBox>()
                  .where(
                    (RenderDecoratedBox box) =>
                        box.position == DecorationPosition.foreground &&
                        (box.decoration as BoxDecoration).border != null,
                  )
                  .firstOrNull;
          if (ring != null && _rectOf(tester, ring).overlaps(summary)) {
            break;
          }
        }
        expect(tester.takeException(), isNull);
        expect(_leafHolding(tester, 'Details body'), isNotNull);
        await tester.sendKeyEvent(LogicalKeyboardKey.enter);
        await tester.pump();
        expect(tester.takeException(), isNull);
        expect(
          (Set<RenderObject>.identity()..addAll(tester.allRenderObjects))
              .whereType<MarkdownTextLeaf>()
              .where(
                (MarkdownTextLeaf l) => l.leafText.contains('Details body'),
              )
              .isEmpty,
          isTrue,
        );
        final Rect toggled = _glyphs(tester, 'Summary');
        expect(toggled.left, greaterThanOrEqualTo(float.right + 20 - 0.5));
        expect(_flowCensus(tester), isEmpty);
      },
    );
  });

  group('a container nested deep enough to scroll at its own level', () {
    /// The boxes around nested containers that scroll them at their own
    /// level when the column is narrower than they need.
    List<RenderHorizontalOverflowBox> nestedBoxes(WidgetTester tester) =>
        (Set<RenderObject>.identity()..addAll(tester.allRenderObjects))
            .whereType<RenderHorizontalOverflowBox>()
            .where((RenderHorizontalOverflowBox box) => !box.shrinksToFit)
            .toList();

    /// Pumps [blocks] after a paragraph, with and without a left float
    /// before it, and checks that the first line of [text] starts beside
    /// the float where the float reaches it, as GitHub lays it out.
    Future<void> besideTheFloat(
      WidgetTester tester,
      _Host host,
      String blocks,
      String text,
    ) async {
      await _pump(tester, 'Text.\n\n$blocks', host: host);
      final double plainX = _glyphs(tester, text).left;
      await _pump(
        tester,
        '${_img('left', 100, 200)} Text.\n\n$blocks',
        host: host,
      );
      final Rect float = _float(tester);
      final Rect glyphs = _glyphs(tester, text);
      expect(glyphs.top, lessThan(float.bottom));
      expect(glyphs.left, closeTo(math.max(plainX, float.right + 20), 1));
      expect(_flowCensus(tester), isEmpty);
    }

    // Mutation: lay a nested container's box out under plain constraints
    // (its content, built to receive floats, receives none, and the debug
    // assertion names the box).
    for (int depth = 1; depth <= 8; depth++) {
      _bothHosts(
        'a quote $depth deep after a float lays its line beside the float',
        (WidgetTester tester, _Host host) async {
          await besideTheFloat(tester, host, '${'> ' * depth}deep\n', 'deep');
          expect(nestedBoxes(tester), depth >= 3 ? isNotEmpty : isEmpty);
        },
      );
    }

    // Mutation: as above.
    _bothHosts(
      'a list four deep after a float lays its line beside the float',
      (WidgetTester tester, _Host host) async {
        await besideTheFloat(
          tester,
          host,
          '- a\n  - b\n    - c\n      - deep\n',
          'deep',
        );
        expect(nestedBoxes(tester), isNotEmpty);
      },
    );

    // Mutation: report no placed floats from a nested container's box (the
    // paragraph after the quote starts at the content edge, under the
    // float).
    _bothHosts(
      'a float inside a quote three deep reaches the paragraph after it, and '
      'the box\'s dry layout matches its layout',
      (WidgetTester tester, _Host host) async {
        await _pump(
          tester,
          '> > > ${_img('left', 100, 200)} deep\n\nAfter.\n',
          host: host,
        );
        final Rect float = _float(tester);
        final Rect after = _glyphs(tester, 'After');
        expect(after.top, lessThan(float.bottom));
        expect(after.left, closeTo(float.right + 20, 1));
        expect(
          _documentExtent(tester, host),
          greaterThanOrEqualTo(float.bottom - 0.5),
        );
        expect(_flowCensus(tester), isEmpty);
        final RenderHorizontalOverflowBox box = nestedBoxes(tester).first;
        final MarkdownFlowBox flow = box as MarkdownFlowBox;
        expect(flow.placedFloats.isEmpty, isFalse);
        expect(box.getDryLayout(box.constraints), box.size);
        expect(flow.getDryPlacedFloats(box.constraints), flow.placedFloats);
      },
    );

    // Mutation: hand the floats on through a nested container's box while
    // it scrolls (its first line is laid out beside the float before it,
    // which stays put while the content scrolls).
    _bothHosts(
      'a quote eight deep in a column narrower than it needs scrolls at its '
      'own level below the float before it and contains its own float',
      (WidgetTester tester, _Host host) async {
        await _pump(
          tester,
          '${_img('left', 100, 200)} Text.\n\n'
          '${'> ' * 8}deep ${_img('left', 40, 300)} x\n\nAfter.\n',
          host: host,
          width: 220,
        );
        final List<Rect> floats = _floats(tester)
          ..sort((Rect a, Rect b) => a.top.compareTo(b.top));
        expect(floats, hasLength(2));
        final RenderHorizontalOverflowBox box = nestedBoxes(tester)
            .firstWhere((RenderHorizontalOverflowBox b) => b.isOverflowing);
        final MarkdownFlowBox flow = box as MarkdownFlowBox;
        expect(
          _glyphs(tester, 'deep').top,
          greaterThanOrEqualTo(floats.first.bottom - 0.5),
        );
        final Rect boxRect = _rectOf(tester, box);
        expect(boxRect.bottom, greaterThanOrEqualTo(floats.last.bottom - 0.5));
        expect(flow.placedFloats.isEmpty, isTrue);
        expect(
          _glyphs(tester, 'After').top,
          greaterThanOrEqualTo(boxRect.bottom - 0.5),
        );
        expect(box.getDryLayout(box.constraints), box.size);
        expect(_flowCensus(tester), isEmpty);
      },
    );
  });

  group('a band too narrow for a word', () {
    // Mutation: move a line that does not fit to the next float bottom
    // below the line's own top (a first line whose box starts a fraction
    // above its band, as the half-leading rounds, moves to the float bottom
    // the band already starts at, and the band layout's debug guard stops
    // the band that would repeat).
    testWidgets(
      'moves the text below the floats whose bottom the band starts at, when '
      'the first line\'s box starts above the band',
      (WidgetTester tester) async {
        await _pump(
          tester,
          '${_img('left', 100, 40)}${_img('left', 100, 60)}'
          '${_img('right', 100, 80)}Three floats, two on the left and one on '
          'the right, with the text between them.\n',
          host: _Host.scrolling,
          width: 396,
          theme: const MarkdownThemeData.light(
            fontSize: 15.0,
            blockSpacing: 10.0,
          ),
        );
        final List<Rect> floats = _floats(tester);
        expect(floats, hasLength(3));
        // The band beside all three floats is narrower than "Three", and so
        // is the band beside the second and third below the first float's
        // bottom; the text starts where only the right float is left.
        final Rect first = _firstLine(tester, 'Three');
        expect(first.top, greaterThanOrEqualTo(floats[1].bottom - 1));
        expect(first.left, closeTo(0, 1));
        expect(first.right, lessThanOrEqualTo(floats[2].left - 20 + 1));
      },
    );
  });

  group('painting outside floats', () {
    // Mutation: cut the floats' images out of the canvas's clip without
    // reading the area (a float that ends above the box splits its painter
    // into one call per rectangle around the image).
    test('runs a painter once, unclipped, when no image overlaps the area it '
        'paints, and cuts out an image that overlaps it', () {
      final FloatExclusions floats = FloatExclusions.none.adding(
        FloatExclusion.ofImage(
          side: MarkdownFloatSide.left,
          imageRect: const Rect.fromLTWH(0, 0, 100, 50),
          gap: 20,
        ),
      );
      final ui.PictureRecorder recorder = ui.PictureRecorder();
      final Canvas canvas = Canvas(
        recorder,
        const Rect.fromLTWH(0, 0, 600, 400),
      );
      int calls = 0;
      paintOutsideFloats(
        canvas,
        floats,
        () => calls++,
        area: const Rect.fromLTWH(0, 60, 600, 40),
      );
      expect(calls, 1, reason: 'a float that ends above the area');
      calls = 0;
      paintOutsideFloats(
        canvas,
        floats,
        () => calls++,
        area: const Rect.fromLTWH(0, 20, 600, 40),
      );
      expect(calls, greaterThan(1), reason: 'a float beside the area');
      recorder.endRecording().dispose();
    });
  });

  group('decorations beside a float', () {
    // Mutations: paint a decoration without paintOutsideFloats (the quote,
    // alert, card and divider pixels cover the image); clip it to the
    // float's margin box (the gap shows no decoration).
    _bothHosts(
      '[difference: float-decoration-under-image] a quote, an alert, a '
      'details card and both heading dividers beside a float are painted '
      'outside its image and show in its gap',
      (WidgetTester tester, _Host host) async {
        final GlobalKey key = GlobalKey();
        await _pump(
          tester,
          '${_img('left', 100, 1000)}Before.\n\n'
          '> Fast quote.\n\n'
          '> First of two.\n>\n> Second of two.\n\n'
          '> [!NOTE]\n> Alert body.\n\n'
          '<details open>\n<summary>Summary</summary>\n\nInside.\n\n'
          '</details>\n\n'
          '## Fast heading\n\n'
          '## Rich *heading*\n\n'
          '<h2>Group <table><tr><td>c</td></tr></table></h2>\n\n'
          '>\n\n'
          '##\n\n'
          'After.\n',
          host: host,
          theme: _decorationTheme(),
          boundary: key,
        );
        final Rect float = _float(tester);
        final Uint8List pixels = await _decodedPixels(tester, key);
        Color at(double x, double y) => _pixelAt(tester, pixels, key, x, y);
        final double under = float.left + 50;
        final double gap = float.right + 10;

        final Rect fastQuote = _rectOf(
          tester,
          _leafHolding(tester, 'Fast quote') as RenderBox,
        );
        final Rect paddedQuote = _paddingBoxFilled(tester, _quoteFill);
        final Rect alert = _paddingBoxFilled(tester, _alertFill);
        for (final (String name, Rect box, Color fill, Color bar)
            in <(String, Rect, Color, Color)>[
              ('fast quote', fastQuote, _quoteFill, _quoteBar),
              ('padded quote', paddedQuote, _quoteFill, _quoteBar),
              ('alert', alert, _alertFill, _alertBorder),
            ]) {
          expect(box.bottom, lessThan(float.bottom), reason: name);
          final double y = box.center.dy;
          expect(at(box.left + 1, y), _grey, reason: '$name bar');
          expect(at(under, y), _grey, reason: '$name fill');
          expect(at(gap, y), fill, reason: '$name fill in the gap');
          expect(bar, isNot(fill));
        }

        final Rect card = _detailsCard(tester);
        expect(card.bottom, lessThan(float.bottom));
        expect(at(under, card.top + 0.5), _grey, reason: 'card border');
        expect(at(gap, card.top + 0.5), _rule, reason: 'card border in gap');
        final Rect separator = _rules(
          tester,
        ).singleWhere((Rect r) => r.top > card.top && r.bottom < card.bottom);
        expect(at(under, separator.center.dy), _grey, reason: 'separator');
        expect(at(gap, separator.center.dy), _rule, reason: 'separator gap');

        final Rect fastHeading = _rectOf(
          tester,
          _leafHolding(tester, 'Fast heading') as RenderBox,
        );
        final Rect richHeading = _rectOf(
          tester,
          _leafHolding(tester, 'Rich') as RenderBox,
        );
        final Rect groupRule = _rules(tester)
            .singleWhere((Rect r) => r.top > richHeading.bottom);
        // An empty quote draws its padding box alone; an empty heading
        // draws its divider from a leaf with no line.
        final Rect emptyQuote = _paddingBoxesFilled(tester, _quoteFill).last;
        expect(emptyQuote.top, greaterThan(groupRule.bottom));
        expect(at(under, emptyQuote.center.dy), _grey, reason: 'empty quote');
        expect(at(gap, emptyQuote.center.dy), _quoteFill, reason: 'its gap');
        final Rect emptyHeading = _rectOf(
          tester,
          (Set<RenderObject>.identity()..addAll(tester.allRenderObjects))
              .whereType<RenderLinelessInlines>()
              .single,
        );
        expect(emptyHeading.left, 0, reason: 'the empty heading spans');
        for (final (String name, double y) in <(String, double)>[
          ('fast heading divider', fastHeading.bottom - 0.5),
          ('rich heading divider', richHeading.bottom - 0.5),
          ('heading group divider', groupRule.center.dy),
          ('empty heading divider', emptyHeading.bottom - 0.5),
        ]) {
          expect(y, lessThan(float.bottom), reason: name);
          expect(at(under, y), _grey, reason: name);
          expect(at(gap, y), _rule, reason: '$name in the gap');
        }
      },
    );

    // Mutation: clip a container's decoration only to the floats it
    // receives (the fill shows through the transparent image of a float the
    // quote holds, and the divider covers its own heading's float).
    _bothHosts(
      '[difference: float-decoration-under-image] a quote and a heading clip '
      'their decorations under a float they hold, and a transparent image '
      'shows no decoration through it',
      (WidgetTester tester, _Host host) async {
        final GlobalKey key = GlobalKey();
        await _pump(
          tester,
          '> ${_img('left', 100, 60, alpha: 0)}Own fast quote.\n\n'
          'Between.\n\n'
          'More between.\n\n'
          '> ${_img('left', 100, 60, alpha: 0)}Own first.\n>\n'
          '> Own second.\n\n'
          'Between again.\n\n'
          'More between again.\n\n'
          '## ${_img('right', 100, 80)}Heading text\n\n'
          'After.\n',
          host: host,
          theme: _decorationTheme(),
          boundary: key,
        );
        final List<Rect> floats = _floats(tester);
        expect(floats, hasLength(3));
        final Uint8List pixels = await _decodedPixels(tester, key);
        Color at(double x, double y) => _pixelAt(tester, pixels, key, x, y);
        final Color page = at(590, 2190);
        expect(page, isNot(_quoteFill));

        final Rect fastQuote = _rectOf(
          tester,
          _leafHolding(tester, 'Own fast quote') as RenderBox,
        );
        final Rect paddedQuote = _paddingBoxFilled(tester, _quoteFill);
        for (final (String name, Rect box, Rect float)
            in <(String, Rect, Rect)>[
              ('fast quote', fastQuote, floats[0]),
              ('padded quote', paddedQuote, floats[1]),
            ]) {
          expect(float.top, closeTo(box.top, 12), reason: name);
          final double y = float.top + 4;
          expect(y, lessThan(box.bottom), reason: name);
          // The float lies inside the quote's padding, beside its bar.
          expect(float.left, greaterThan(box.left + 2), reason: name);
          expect(at(box.left + 1, y), _quoteBar, reason: '$name bar');
          expect(at(float.center.dx, y), page, reason: '$name fill');
          expect(at(float.right + 10, y), _quoteFill, reason: '$name gap');
        }

        final Rect heading = _rectOf(
          tester,
          _leafHolding(tester, 'Heading text') as RenderBox,
        );
        final Rect own = floats[2];
        final double rule = heading.bottom - 0.5;
        expect(own.bottom, greaterThan(rule + 2));
        expect(at(own.center.dx, rule), _grey, reason: 'divider under image');
        expect(at(own.left - 10, rule), _rule, reason: 'divider in the gap');
      },
    );

    // Mutation: draw the footnote section's rule as a block that avoids the
    // float (it starts beside the float's gap, so neither the gap nor the
    // column under the image holds it).
    _bothHosts(
      '[difference: float-decoration-under-image] the footnote section\'s rule '
      'beside a float spans the column, painted outside its image and in its '
      'gap',
      (WidgetTester tester, _Host host) async {
        final GlobalKey key = GlobalKey();
        await _pump(
          tester,
          '${_img('left', 100, 1000)}Before.[^1]\n\n[^1]: The note.\n',
          host: host,
          theme: _decorationTheme(),
          boundary: key,
        );
        final Rect float = _float(tester);
        final Uint8List pixels = await _decodedPixels(tester, key);
        Color at(double x, double y) => _pixelAt(tester, pixels, key, x, y);
        final Rect rule = _rules(tester).single;
        expect(rule.bottom, lessThan(float.bottom));
        expect(rule.left, lessThanOrEqualTo(float.left));
        expect(at(float.left + 50, rule.center.dy), _grey, reason: 'image');
        expect(at(float.right + 10, rule.center.dy), _rule, reason: 'gap');
      },
    );

    // Mutation: paint the flow text's chrome background (or its start
    // border) without paintOutsideFloats.
    _bothHosts(
      'the background and start border of a quote drawn as one flow text, and '
      'a padded alert, are painted outside the image beside a float and whole '
      'below it',
      (WidgetTester tester, _Host host) async {
        final GlobalKey key = GlobalKey();
        await _pump(
          tester,
          '${_img('left', 100, 120)}Before.\n\n'
          '> Quote text long enough to wrap beside and then below the float '
          'here, and on for a few more lines to reach well below it.\n\n'
          '${_img('left', 100, 120)}Again.\n\n'
          '> [!NOTE]\n> Alert body text long enough to wrap onto several '
          'lines beside and below the float here and there again, and on '
          'for a few more lines, and more, and more again, and further on '
          'for a good few more lines to reach well below the float.\n',
          host: host,
          theme: _decorationTheme(),
          boundary: key,
        );
        final List<Rect> floats = _floats(tester);
        expect(floats, hasLength(2));
        final Uint8List pixels = await _decodedPixels(tester, key);
        Color at(double x, double y) => _pixelAt(tester, pixels, key, x, y);
        final Rect quote = _rectOf(
          tester,
          _leafHolding(tester, 'Quote text') as RenderBox,
        );
        final Rect alert = _paddingBoxFilled(tester, _alertFill);
        for (final (String name, Rect box, Rect float, Color fill, Color bar)
            in <(String, Rect, Rect, Color, Color)>[
              ('quote', quote, floats[0], _quoteFill, _quoteBar),
              ('alert', alert, floats[1], _alertFill, _alertBorder),
            ]) {
          expect(box.top, lessThan(float.bottom - 8), reason: name);
          expect(box.bottom, greaterThan(float.bottom + 8), reason: name);
          final double beside = (box.top + float.bottom) / 2;
          expect(at(box.left + 1, beside), _grey, reason: '$name bar');
          expect(at(float.center.dx, beside), _grey, reason: '$name fill');
          expect(at(float.right + 10, beside), fill, reason: '$name gap');
          final double below = box.bottom - 3;
          expect(at(box.left + 1, below), bar, reason: '$name bar below');
          expect(at(float.center.dx, below), fill, reason: '$name fill below');
        }
      },
    );
  });

  group('a table cell contains its floats', () {
    final MarkdownTableMetrics metrics = _theme().tableMetrics;
    final double padX = metrics.cellPaddingHorizontal;
    final double padY = metrics.cellPaddingVertical;

    // Mutations: intrinsics from the text alone (the column is as wide as
    // the text); let the cell pass its floats out (the root reports them);
    // a root that does not grow to its floats (the row is the text's height
    // and the float reaches the next row).
    testWidgets('a float in a cell under max-content column sizing widens the '
        'column by its margin box, grows the cell to contain it and reaches no '
        'other row', (WidgetTester tester) async {
      await _pump(
        tester,
        '| a | b |\n'
        '| --- | --- |\n'
        '| ${_img('left', 40, 80)}xx | y |\n'
        '| next | z |\n',
        host: _Host.scrolling,
      );
      final RenderMarkdownTable table = _table(tester);
      // Max-content: the float's margin box (40 + 20) beside the text (two
      // 16 px glyphs), inside the cell's padding.
      expect(table.debugColumnWidths[0], closeTo(2 * padX + 40 + 20 + 32, 1));
      expect(table.debugRowHeights[1], closeTo(2 * padY + 80, 1));

      final Rect tableRect = _rectOf(tester, table);
      final Rect float = _float(tester);
      expect(float.left, closeTo(tableRect.left + padX, 1));
      expect(
        float.top,
        closeTo(tableRect.top + table.debugRowTops[1] + padY, 1),
      );
      expect(float.size, const Size(40, 80));
      expect(
        float.bottom,
        lessThanOrEqualTo(tableRect.top + table.debugRowTops[2] + 0.5),
      );
      // The text beside the float starts at its margin edge; the next row's
      // text starts at its own cell's content edge.
      expect(_firstLine(tester, 'xx').left, closeTo(float.right + 20, 1));
      expect(
        _firstLine(tester, 'next').left,
        closeTo(tableRect.left + padX, 1),
      );

      final RenderMarkdownFlowRoot root = _flowRoots(tester).single;
      expect(root.placedFloats.isEmpty, isTrue);
      expect(root.size.height, closeTo(80, 1));
    });

    // Mutations: ask a float for its dry baseline (the column's intrinsic
    // height runs the flow text's dry layout, which asserts); drop the
    // root's float hit test (the float's lower part, below the paragraphs,
    // misses).
    testWidgets('a float in a cell that holds blocks is placed beside the '
        'cell\'s later blocks, sizes the column and is hit below them', (
      WidgetTester tester,
    ) async {
      await _pump(
        tester,
        '<table><tr><td><p>${_img('left', 40, 80)}first words</p>'
        '<p>ab</p></td><td>other</td></tr></table>\n',
        host: _Host.scrolling,
      );
      final RenderMarkdownTable table = _table(tester);
      // Max-content: the float's margin box (40 + 20) beside "first words"
      // (11 glyphs), wider than "ab".
      expect(table.debugColumnWidths[0], closeTo(2 * padX + 60 + 176, 1));

      final Rect float = _float(tester);
      final Rect tableRect = _rectOf(tester, table);
      expect(float.left, closeTo(tableRect.left + padX, 1));
      final Rect second = _firstLine(tester, 'ab');
      expect(second.top, lessThan(float.bottom));
      expect(second.left, closeTo(float.right + 20, 1));

      final RenderMarkdownFlowRoot root = _flowRoots(tester).single;
      expect(root.size.height, closeTo(80, 1));
      final double contentBottom = _rectOf(tester, root.child!).bottom;
      final double y = float.bottom - 4;
      expect(contentBottom, lessThan(y));
      expect(_hitsImage(tester, Offset(float.center.dx, y)), isTrue);
    });

    // Mutation: the root's dry layout and intrinsic heights are its
    // child's (the float, taller than the text, is left out).
    testWidgets('a cell root\'s dry layout and intrinsic heights hold its '
        'floats', (WidgetTester tester) async {
      for (final String source in <String>[
        '| a | b |\n| --- | --- |\n| ${_img('left', 40, 80)}xx | y |\n',
        '<table><tr><td><p>${_img('left', 40, 80)}first words</p>'
            '<p>ab</p></td><td>other</td></tr></table>\n',
      ]) {
        await _pump(tester, source, host: _Host.scrolling);
        final RenderMarkdownFlowRoot root = _flowRoots(tester).single;
        expect(root.size.height, closeTo(80, 1));
        expect(root.getDryLayout(root.constraints), root.size);
        expect(root.getMinIntrinsicHeight(root.size.width), root.size.height);
        expect(root.getMaxIntrinsicHeight(root.size.width), root.size.height);
        final RenderMarkdownTable table = _table(tester);
        expect(table.getDryLayout(table.constraints), table.size);
        expect(tester.takeException(), isNull);
      }
    });

    // Mutation: keep the inherited `mayReceiveFloats` in cells (the cell's
    // paragraph is built as a flow text).
    testWidgets('a table inside a float\'s reach whose cells hold no float '
        'builds no flow text in its cells', (WidgetTester tester) async {
      await _pump(
        tester,
        '${_img('left', 40, 200)}Lead text.\n\n'
        '<table><tr><td><p>Cell words.</p><p>More words.</p></td>'
        '<td>Other</td></tr></table>\n',
        host: _Host.scrolling,
      );
      // The table is in the float's reach: it sits beside the float.
      final Rect float = _float(tester);
      final Rect tableRect = _rectOf(tester, _table(tester));
      expect(tableRect.left, closeTo(float.right + 20, 1));
      expect(tableRect.top, lessThan(float.bottom));

      expect(
        _flowTexts(tester).map((RenderMarkdownFlowText t) => t.leafText),
        everyElement(isNot(anyOf(contains('words'), contains('Other')))),
      );
      expect(_leafHolding(tester, 'Cell words'), isNotNull);
      expect(_flowRoots(tester), isEmpty);
    });

    // Mutations: wrap every cell in the root (the cells without a float gain
    // a render object); decide the flag and the root per table, not per cell
    // (the rich cells beside the floated one are built as flow texts under a
    // root).
    testWidgets('a cell without a float beside a cell that holds one adds no '
        'render object and builds no flow text', (WidgetTester tester) async {
      String table(String floated) =>
          '<table><tr><td>${floated}xx</td>'
          '<td><p>Block <em>one</em>.</p><p>Block two.</p></td>'
          '<td><em>Inline</em> <a href="https://example.com/">link</a></td>'
          '</tr></table>\n';
      const List<String> others = <String>['Block one', 'Inline'];

      debugResetFlowTextInstances();
      await _pump(tester, table(''), host: _Host.scrolling);
      expect(debugFlowTextInstances, 0);
      expect(_flowRoots(tester), isEmpty);
      final List<List<String>> plain = <List<String>>[
        for (final String text in others) _cellSubtreeTypes(tester, text),
      ];

      debugResetFlowTextInstances();
      await _pump(tester, table(_img('left', 40, 80)), host: _Host.scrolling);
      // The floated cell's run is the one flow text, under the one root.
      expect(debugFlowTextInstances, 1);
      expect(_flowRoots(tester), hasLength(1));
      expect(
        _cellSubtreeTypes(tester, 'xx'),
        contains('RenderMarkdownFlowRoot'),
      );
      for (int i = 0; i < others.length; i++) {
        final List<String> beside = _cellSubtreeTypes(tester, others[i]);
        expect(beside, isNot(contains('RenderMarkdownFlowRoot')));
        expect(beside, isNot(contains('RenderMarkdownFlowText')));
        expect(beside, plain[i], reason: others[i]);
      }
    });

    // Guard: a root that breaks the surface walk (the walk does not reach the
    // table's row fill through the root).
    testWidgets('a find match in the text beside a float in a cell is '
        'coloured over the cell\'s row fill', (WidgetTester tester) async {
      const Color stripe = Color(0xFFE2E8F0);
      final MarkdownThemeData theme = const MarkdownThemeData.dark().copyWith(
        fontFamily: 'Ahem',
        fontSize: 16.0,
        tableStripeBackground: stripe,
      );
      final MarkdownController controller = MarkdownController();
      addTearDown(controller.dispose);
      await _pump(
        tester,
        '| a | b |\n'
        '| --- | --- |\n'
        '| one | two |\n'
        '| ${_img('left', 40, 80)}find match here | z |\n',
        host: _Host.scrolling,
        theme: theme,
        controller: controller,
      );
      final List<MarkdownTextMatch> found = controller.find('match');
      expect(found, hasLength(1));
      controller.setHighlights(found);
      await tester.pump();
      await tester.pump();

      final MarkdownTextLeaf leaf = _leafHolding(tester, 'find match');
      expect(leaf, isA<RenderMarkdownFlowText>());
      final RenderMarkdownFlowRoot root = _flowRoots(tester).single;
      RenderObject? up = (leaf as RenderBox).parent;
      while (up != null && !identical(up, root)) {
        up = up.parent;
      }
      expect(up, same(root), reason: 'the leaf lies inside the cell root');

      final Color page = theme.effectivePageBackground;
      final Color overStripe = markdownTextOnFill(
        fill: theme.findMatchColor,
        surface: Color.alphaBlend(stripe, page),
      );
      expect(
        markdownTextOnFill(fill: theme.findMatchColor, surface: page),
        isNot(overStripe),
        reason: 'the stripe and the page give different text colours',
      );
      final int start = leaf.leafText.indexOf('match');
      for (int o = start; o < start + 'match'.length; o++) {
        expect(leaf.debugFindTextColorAt(o), overStripe, reason: 'text at $o');
      }
    });
  });
}

/// The view's one widget table.
RenderMarkdownTable _table(WidgetTester tester) =>
    tester.renderObject<RenderMarkdownTable>(find.byType(MarkdownTable));

/// Whether a pointer at [position], relative to the view, reaches a float
/// image.
bool _hitsImage(WidgetTester tester, Offset position) {
  final HitTestResult result = tester.hitTestOnBinding(
    position + _viewOrigin(tester),
  );
  final Set<RenderObject> images = <RenderObject>{
    for (final Element e in find.byType(Image).evaluate()) e.renderObject!,
  };
  return result.path.any(
    (HitTestEntry entry) =>
        entry.target is RenderObject &&
        images.any(
          (RenderObject image) =>
              _isAncestorOrSelf(image, entry.target as RenderObject),
        ),
  );
}

/// Whether [ancestor] is [node] or above it.
bool _isAncestorOrSelf(RenderObject ancestor, RenderObject node) {
  for (RenderObject? n = node; n != null; n = n.parent) {
    if (identical(n, ancestor)) {
      return true;
    }
  }
  return false;
}

/// The flow roots in the view.
List<RenderMarkdownFlowRoot> _flowRoots(WidgetTester tester) =>
    (Set<RenderObject>.identity()..addAll(tester.allRenderObjects))
        .whereType<RenderMarkdownFlowRoot>()
        .toList();

/// The runtime types, depth first, of the subtree of the table cell whose
/// content holds the text leaf that holds [text].
List<String> _cellSubtreeTypes(WidgetTester tester, String text) {
  RenderObject cell = _leafHolding(tester, text) as RenderObject;
  while (cell.parent is! RenderMarkdownTable) {
    cell = cell.parent!;
  }
  final List<String> types = <String>[];
  void visit(RenderObject node) {
    types.add(node.runtimeType.toString());
    node.visitChildren(visit);
  }

  visit(cell);
  return types;
}

/// The opaque grey of the test images.
const Color _grey = Color(0xFF808080);

const Color _clear = Color(0x00000000);
const Color _quoteFill = Color(0xFFFFE000);
const Color _quoteBar = Color(0xFFE00000);
const Color _alertFill = Color(0xFF00E0E0);
const Color _alertBorder = Color(0xFF0000E0);
const Color _rule = Color(0xFFE000E0);

/// The fixture's type with every text transparent and every decoration in an
/// opaque colour of its own, so a pixel reads either one decoration, the
/// image, or nothing.
MarkdownThemeData _decorationTheme() => _theme().copyWith(
  foreground: _clear,
  muted: _clear,
  accent: _clear,
  blockquoteForeground: _clear,
  blockquoteBackground: _quoteFill,
  blockquoteBorder: _quoteBar,
  border: _rule,
  alertPalette: const MarkdownAlertPalette.light().copyWith(
    note: const MarkdownAlertColors(
      border: _alertBorder,
      background: _alertFill,
      foreground: _clear,
    ),
  ),
);

/// Decodes the view's images and captures the boundary [key].
Future<Uint8List> _decodedPixels(WidgetTester tester, GlobalKey key) async {
  final List<(ImageProvider, BuildContext)> images =
      <(ImageProvider, BuildContext)>[
        for (final Element element in find.byType(Image).evaluate())
          ((element.widget as Image).image, element),
      ];
  expect(images, isNotEmpty);
  await tester.runAsync(() async {
    for (final (ImageProvider provider, BuildContext context) in images) {
      await precacheImage(provider, context);
    }
  });
  await tester.pump();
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

/// The colour at ([x], [y]), relative to the view, in [pixels], a capture of
/// the boundary [key].
Color _pixelAt(
  WidgetTester tester,
  Uint8List pixels,
  GlobalKey key,
  double x,
  double y,
) {
  final RenderBox box = key.currentContext!.findRenderObject()! as RenderBox;
  final Offset p =
      Offset(x, y) + _viewOrigin(tester) - box.localToGlobal(Offset.zero);
  final int i = (p.dy.floor() * box.size.width.round() + p.dx.floor()) * 4;
  return Color.fromARGB(pixels[i + 3], pixels[i], pixels[i + 1], pixels[i + 2]);
}

/// The container padding boxes filled with [fill], relative to the view, in
/// document order.
List<Rect> _paddingBoxesFilled(WidgetTester tester, Color fill) => <Rect>[
  for (final RenderMarkdownFlowPadding box
      in (Set<RenderObject>.identity()..addAll(tester.allRenderObjects))
          .whereType<RenderMarkdownFlowPadding>())
    if (box.decoration?.color == fill) _rectOf(tester, box),
]..sort((Rect a, Rect b) => a.top.compareTo(b.top));

/// The first container padding box filled with [fill], relative to the view.
Rect _paddingBoxFilled(WidgetTester tester, Color fill) =>
    _paddingBoxesFilled(tester, fill).first;

/// The one `details` card, relative to the view.
Rect _detailsCard(WidgetTester tester) => _rectOf(
  tester,
  (Set<RenderObject>.identity()..addAll(tester.allRenderObjects))
      .whereType<RenderMarkdownFlowPadding>()
      .singleWhere(
        (RenderMarkdownFlowPadding box) =>
            box.decoration?.color == null && box.decoration?.border != null,
      ),
);

/// The rules drawn in [_rule] by a box of their own (a heading's divider on
/// its rich path, the line between a `details` summary and its body),
/// relative to the view, in document order.
List<Rect> _rules(WidgetTester tester) => <Rect>[
  for (final Element element
      in find
          .byWidgetPredicate((Widget w) => w is ColoredBox && w.color == _rule)
          .evaluate())
    _rectOf(tester, element.renderObject! as RenderBox),
]..sort((Rect a, Rect b) => a.top.compareTo(b.top));

/// A left float 100 px wide and 300 px tall whose image has that shape, so
/// its size is the same before and after the image decodes.
const String _tallFloat =
    '<img align="left" width="100" height="300" alt="" '
    'src="data:image/png;base64,iVBORw0KGgoAAAANSUhEUgAAAAEAAAADCAYAAABS3WWC'
    'AAAAD0lEQVR4nGNgYGD4zwAnABH9Av6L3EWHAAAAAElFTkSuQmCC">';

/// The texts of the kitchen sink whose first glyph is compared.
const List<String> _sinkTexts = <String>[
  'Summary line',
  'Details body',
  'Alert body',
  'Fast heading',
  'Rich',
  'Fast quote',
  'First of two',
  'Second of two',
  'item one',
  'nested item',
  'ordered one',
  'Term',
  'Definition text',
  'Centered text',
  'Figure body',
  'Footnote text',
];
