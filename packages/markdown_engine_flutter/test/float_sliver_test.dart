// Floats in the document sliver: a row laid out as a leading child inside
// the reach of a floated image (`img align="left|right"`) under
// `MarkdownOptions.github()` receives that float through its chain, the rows
// from the host that started it laid out forward; a host above the viewport
// whose float reaches into it stays mounted, painted and in the semantics
// tree; and a pointer on a float that reaches below its own row hits the
// image in both hosts. Ahem at 16 px.
//
// Each test names the mutation that fails it.
import 'dart:math' as math;
import 'dart:typed_data' show ByteData, Uint8List;
import 'dart:ui' as ui;

import 'package:flutter/gestures.dart' show PointerDeviceKind;
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:markdown_engine/markdown_engine.dart'
    show ParagraphNode, TextNode;
// ignore: implementation_imports
import 'package:markdown_engine/src/document.dart' show replaceDocumentBlocks;
// ignore: implementation_imports
import 'package:markdown_engine/src/float_hosts.dart' show floatHostIndicesOf;
import 'package:markdown_engine_flutter/markdown_engine_flutter.dart';
// ignore: implementation_imports
import 'package:markdown_engine_flutter/src/fast_text.dart'
    show MarkdownTextLeaf, RenderMarkdownFlowText;
// ignore: implementation_imports
import 'package:markdown_engine_flutter/src/float_flow.dart'
    show FloatExclusion, MarkdownFlowConstraints;
// ignore: implementation_imports
import 'package:markdown_engine_flutter/src/sliver_markdown_document.dart'
    show
        debugFloatChainLongestMaterialization,
        debugFloatChainRowsMaterialized,
        debugFloatChainSearches,
        debugResetFloatChainCounters;

import 'support/png_data_url.dart';

const MarkdownOptions _github = MarkdownOptions.github(
  urlPolicy: MarkdownUrlPolicy.strict(allowSafeImageDataUrls: true),
);

const Color _grey = Color(0xFF808080);
const Color _clear = Color(0x00000000);
const Color _mark = Color(0xFFE00000);

/// Ahem at 16 px with 24 px lines and 16 px between blocks.
MarkdownThemeData _theme() => const MarkdownThemeData.light().copyWith(
  fontFamily: 'Ahem',
  codeFontFamily: 'Ahem',
  fontSize: 16.0,
  lineHeight: 1.5,
  blockSpacing: 16.0,
);

/// A floated image [width] by [height] of one opaque grey whose own shape is
/// the one its attributes give.
String _img(String align, int width, int height, {String alt = ''}) {
  final int d = width.gcd(height);
  final String source = pngDataUrl(
    0x80,
    0x80,
    0x80,
    width: width ~/ d,
    height: height ~/ d,
  );
  return '<img align="$align" width="$width" height="$height" alt="$alt" '
      'src="$source">';
}

String _number(int k) => k.toString().padLeft(4, '0');

/// One grey pixel, `pngDataUrl(0x80, 0x80, 0x80)`, for a document built by
/// hand.
const String _constImage =
    'data:image/png;base64,iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUl'
    'EQVR4nGNoaGj4DwAFhAKAjM1mJgAAAABJRU5ErkJggg==';

final GlobalKey _boundary = GlobalKey();

/// Pumps [document] in a 600 px wide view [height] tall, scrolling or not,
/// with a fresh state for each [key].
Future<void> _pump(
  WidgetTester tester,
  MarkdownDocument document, {
  required Key key,
  ScrollController? scroll,
  MarkdownController? controller,
  bool scrollable = true,
  double height = 300.0,
  MarkdownThemeData? theme,
  MarkdownBlockDecorations? blockDecorations,
}) async {
  final Widget view = MarkdownView.document(
    key: key,
    document: document,
    theme: theme ?? _theme(),
    padding: EdgeInsets.zero,
    scrollable: scrollable,
    scrollController: scroll,
    controller: controller,
    blockDecorations: blockDecorations,
    selectable: false,
  );
  await tester.pumpWidget(
    MaterialApp(
      home: Scaffold(
        body: Align(
          alignment: Alignment.topLeft,
          child: RepaintBoundary(
            key: _boundary,
            child: SizedBox(
              width: 600.0,
              height: height,
              child: scrollable ? view : SingleChildScrollView(child: view),
            ),
          ),
        ),
      ),
    ),
  );
  await tester.pump();
  expect(tester.takeException(), isNull);
}

MarkdownDocument _parse(String source) =>
    const MarkdownEngine().parse(source, options: _github);

Future<void> _jumpTo(
  WidgetTester tester,
  ScrollController scroll,
  double offset,
) async {
  scroll.jumpTo(offset);
  await tester.pump();
  expect(tester.takeException(), isNull);
}

/// Jumps to the end, again while the estimated extent moves.
Future<void> _jumpToEnd(WidgetTester tester, ScrollController scroll) async {
  for (int i = 0; i < 8; i++) {
    final double end = scroll.position.maxScrollExtent;
    await _jumpTo(tester, scroll, end);
    if (scroll.position.maxScrollExtent == end) {
      return;
    }
  }
}

Set<RenderObject> _renderObjects(WidgetTester tester) =>
    Set<RenderObject>.identity()..addAll(tester.allRenderObjects);

/// The global origin of the view, or of the scroll view that holds the
/// slices when no view is pumped.
Offset _origin(WidgetTester tester) {
  final Finder view = find.byType(MarkdownView);
  return tester.getTopLeft(
    view.evaluate().isEmpty ? find.byType(CustomScrollView) : view,
  );
}

/// The content text leaf whose text holds [text], or `null` when no
/// mounted row builds it.
MarkdownTextLeaf? _leafHolding(WidgetTester tester, String text) {
  final List<MarkdownTextLeaf> leaves = _renderObjects(tester)
      .whereType<MarkdownTextLeaf>()
      .where(
        (MarkdownTextLeaf leaf) =>
            leaf.isContentLeaf && leaf.leafText.contains(text),
      )
      .toList();
  expect(leaves.length, lessThanOrEqualTo(1), reason: text);
  return leaves.isEmpty ? null : leaves.single;
}

/// The box of [leaf] relative to the view.
Rect _boxOf(WidgetTester tester, MarkdownTextLeaf leaf) {
  final RenderBox box = leaf as RenderBox;
  return (box.localToGlobal(Offset.zero) - _origin(tester)) & box.size;
}

/// The x of the first glyph of each line of [leaf], relative to the view.
List<double> _lineStarts(WidgetTester tester, MarkdownTextLeaf leaf) {
  final double left =
      (leaf as RenderBox).localToGlobal(Offset.zero).dx - _origin(tester).dx;
  final List<double> starts = <double>[];
  double? lineTop;
  for (int i = 0; i < leaf.leafText.length; i++) {
    if (leaf.leafText[i].trim().isEmpty) {
      continue;
    }
    final Rect? r = leaf.textRangeRect(i, i + 1);
    if (r == null) {
      continue;
    }
    if (lineTop == null || r.top > lineTop + 1) {
      lineTop = r.top;
      starts.add(left + r.left);
    }
  }
  return starts;
}

/// The floats placed in the view, relative to it.
List<Rect> _floats(WidgetTester tester) => <Rect>[
  for (final RenderMarkdownFlowText box in _renderObjects(
    tester,
  ).whereType<RenderMarkdownFlowText>())
    for (final FloatExclusion float in box.placedFloats.floats)
      float.imageRect.shift(box.localToGlobal(Offset.zero) - _origin(tester)),
];

/// What a forward layout gives each paragraph of [texts] that the view shows
/// between 0 and [height]: its height and the x of each line's first glyph.
Map<String, (double, List<double>)> _visibleRows(
  WidgetTester tester,
  Iterable<String> texts, {
  double height = 300.0,
}) => <String, (double, List<double>)>{
  for (final String text in texts)
    if (_leafHolding(tester, text) case final MarkdownTextLeaf leaf
        when _boxOf(tester, leaf).bottom > 0 &&
            _boxOf(tester, leaf).top < height)
      text: (_boxOf(tester, leaf).height, _lineStarts(tester, leaf)),
};

void _expectSameRows(
  Map<String, (double, List<double>)> actual,
  Map<String, (double, List<double>)> expected,
  String how,
) {
  expect(actual.keys, unorderedEquals(expected.keys), reason: how);
  for (final MapEntry<String, (double, List<double>)> e in expected.entries) {
    final (double height, List<double> starts) = actual[e.key]!;
    expect(height, closeTo(e.value.$1, 0.01), reason: '$how: ${e.key}');
    expect(starts, hasLength(e.value.$2.length), reason: '$how: ${e.key}');
    for (int i = 0; i < starts.length; i++) {
      expect(
        starts[i],
        closeTo(e.value.$2[i], 0.01),
        reason: '$how: ${e.key} line $i',
      );
    }
  }
}

/// Whether a hit test at [position], relative to the view, reaches the
/// floated image's render box.
bool _hitsImage(WidgetTester tester, Offset position) {
  final HitTestResult result = tester.hitTestOnBinding(
    position + _origin(tester),
  );
  final Set<RenderObject> images = <RenderObject>{
    for (final Element e in find.byType(Image, skipOffstage: false).evaluate())
      e.renderObject!,
  };
  return result.path.any(
    (HitTestEntry entry) => images.any(
      (RenderObject image) =>
          identical(entry.target, image) ||
          (entry.target is RenderObject &&
              _isAncestor(image, entry.target as RenderObject)),
    ),
  );
}

/// Whether [ancestor] is [node] or above it.
bool _isAncestor(RenderObject ancestor, RenderObject node) {
  for (RenderObject? n = node; n != null; n = n.parent) {
    if (identical(n, ancestor)) {
      return true;
    }
  }
  return false;
}

/// Decodes the view's images and captures the boundary.
Future<Uint8List> _pixels(WidgetTester tester) async {
  await tester.runAsync(() async {
    for (final Element e
        in find.byType(Image, skipOffstage: false).evaluate()) {
      await precacheImage((e.widget as Image).image, e);
    }
  });
  await tester.pump();
  final RenderRepaintBoundary boundary =
      _boundary.currentContext!.findRenderObject()! as RenderRepaintBoundary;
  final ByteData bytes = (await tester.runAsync<ByteData?>(() async {
    final ui.Image image = await boundary.toImage();
    final ByteData? data = await image.toByteData();
    image.dispose();
    return data;
  }))!;
  return bytes.buffer.asUint8List();
}

/// The colour at ([x], [y]), relative to the view, in [pixels].
Color _pixelAt(WidgetTester tester, Uint8List pixels, double x, double y) {
  final RenderBox box =
      _boundary.currentContext!.findRenderObject()! as RenderBox;
  final Offset p =
      Offset(x, y) + _origin(tester) - box.localToGlobal(Offset.zero);
  final int i = (p.dy.floor() * box.size.width.round() + p.dx.floor()) * 4;
  return Color.fromARGB(pixels[i + 3], pixels[i], pixels[i + 1], pixels[i + 2]);
}

void main() {
  setUp(debugResetFloatChainCounters);

  group('a row inserted above the viewport inside a float reach', () {
    // Mutation: insert a leading row alone (no chain materialization): the
    // rows inside the reach are laid out without the float.
    testWidgets(
      'scrolling up and jumping back into the middle of a reach whose host '
      'was unmounted lay its rows out as a forward layout does',
      (WidgetTester tester) async {
        // One line of 34 Ahem glyphs: one line across the view, two beside
        // the float.
        final List<String> texts = <String>[
          for (int k = 1; k <= 300; k++)
            'Para ${_number(k)} aaa bbbb cccc ddd.',
        ];
        final MarkdownDocument document = _parse(
          '${_img('left', 200, 1200)}Host.\n\n${texts.join('\n\n')}\n',
        );
        const double target = 700.0;

        final ScrollController forward = ScrollController();
        addTearDown(forward.dispose);
        await _pump(
          tester,
          document,
          key: const ValueKey<String>('forward'),
          scroll: forward,
        );
        await _jumpTo(tester, forward, target);
        final Map<String, (double, List<double>)> expected = _visibleRows(
          tester,
          texts,
        );
        expect(expected, isNotEmpty);
        expect(
          expected.values.any(
            ((double, List<double>) row) => row.$2.first > 219.5,
          ),
          isTrue,
          reason: 'some rows in view lie beside the float',
        );

        for (final bool stepped in <bool>[true, false]) {
          final String how = stepped ? 'scrolled up' : 'jumped back';
          final ScrollController scroll = ScrollController();
          addTearDown(scroll.dispose);
          await _pump(
            tester,
            document,
            key: ValueKey<String>(how),
            scroll: scroll,
          );
          await _jumpToEnd(tester, scroll);
          expect(
            _leafHolding(tester, 'Host.'),
            isNull,
            reason: 'the host is unmounted at the end',
          );
          if (stepped) {
            for (
              double offset = scroll.offset - 120.0;
              offset > target;
              offset -= 120.0
            ) {
              await _jumpTo(tester, scroll, offset);
            }
          }
          await _jumpTo(tester, scroll, target);
          _expectSameRows(_visibleRows(tester, texts), expected, how);
        }
      },
    );
  });

  group('the cost of float chains', () {
    // 2,500 one-line blocks (5,000 source lines), every tenth hosting a
    // float, left and right in turn, so floats on one side never meet.
    String workload({required int floatHeight}) => <String>[
      for (int k = 0; k < 2500; k++)
        k % 10 == 0
            ? '${_img(k % 20 == 0 ? 'left' : 'right', 100, floatHeight)}'
                  'Host ${_number(k)}.'
            : 'Line ${_number(k)}.',
    ].join('\n\n');

    // Mutation: lay a top-level row out with no reach cap (a chain of floats
    // that each reach the next host runs to the end of the document).
    testWidgets('a backward jump into a reach materializes at most '
        '128 rows above the inserted row', (WidgetTester tester) async {
      final ScrollController scroll = ScrollController();
      addTearDown(scroll.dispose);
      // Each 600 px float reaches the host ten blocks (400 px) after it, so
      // without the cap one chain runs to the end of the document.
      await _pump(
        tester,
        _parse(workload(floatHeight: 600)),
        key: const ValueKey<String>('chained'),
        scroll: scroll,
      );
      await _jumpToEnd(tester, scroll);
      debugResetFloatChainCounters();
      await _jumpTo(tester, scroll, scroll.offset / 2);
      expect(debugFloatChainRowsMaterialized, greaterThan(0));
      expect(debugFloatChainLongestMaterialization, inInclusiveRange(1, 128));
    });

    // Mutation: clear the chain records whenever the rows change.
    testWidgets('after a keystroke above the viewport, a backward scroll '
        'reuses the records of unchanged chains', (WidgetTester tester) async {
      const IncrementalMarkdownParser parser = IncrementalMarkdownParser();
      // Each 20 px float lies within its host's first line.
      final String source = workload(floatHeight: 20);
      final IncrementalParseResult first = parser.parseIncremental(
        source,
        options: _github,
      );
      final ScrollController scroll = ScrollController();
      addTearDown(scroll.dispose);
      const Key key = ValueKey<String>('edited');
      await _pump(tester, first.document, key: key, scroll: scroll);
      // A viewport at a time: a chain is recorded as it is laid out.
      while (scroll.offset < scroll.position.maxScrollExtent) {
        await _jumpTo(
          tester,
          scroll,
          math.min(scroll.offset + 300, scroll.position.maxScrollExtent),
        );
      }
      final int at = source.indexOf('Line 0001.') + 'Line 0001'.length;
      final IncrementalParseResult edited = parser.parseIncremental(
        '${source.substring(0, at)}x${source.substring(at)}',
        previousResult: first,
        editStartOffset: at,
        editOldEndOffset: at,
        editNewEndOffset: at + 1,
        options: _github,
      );
      await _pump(tester, edited.document, key: key, scroll: scroll);
      debugResetFloatChainCounters();
      for (int i = 0; i < 4; i++) {
        await _jumpTo(tester, scroll, scroll.offset - 200.0);
      }
      expect(debugFloatChainSearches, greaterThan(0));
      expect(debugFloatChainRowsMaterialized, 0);
    });

    // Mutations: start a jump at the row itself, whatever chain reaches it;
    // put it where the heights above its chain's start would end.
    testWidgets('a jump into a reach lays the rows in view out as a forward '
        'scroll does', (WidgetTester tester) async {
      // Each float reaches about nine rows down.
      final MarkdownDocument document = _parse(workload(floatHeight: 380));
      final List<String> texts = <String>[
        for (int k = 1200; k < 1300; k++)
          '${k % 10 == 0 ? 'Host' : 'Line'} ${_number(k)}.',
      ];
      // The offset a block starts at, every row 40 px apart.
      const double offset = 40.0 * 1237;
      final ScrollController forward = ScrollController();
      addTearDown(forward.dispose);
      await _pump(
        tester,
        document,
        key: const ValueKey<String>('forward'),
        scroll: forward,
      );
      for (double at = 300; at < offset; at += 300) {
        await _jumpTo(tester, forward, at);
      }
      await _jumpTo(tester, forward, offset);
      final Map<String, (double, List<double>)> expected = _visibleRows(
        tester,
        texts,
      );
      expect(expected, isNotEmpty);

      final ScrollController scroll = ScrollController();
      addTearDown(scroll.dispose);
      await _pump(
        tester,
        document,
        key: const ValueKey<String>('jumped'),
        scroll: scroll,
      );
      debugResetFloatChainCounters();
      await _jumpTo(tester, scroll, offset);
      expect(debugFloatChainLongestMaterialization, inInclusiveRange(1, 128));
      expect(scroll.offset, offset);
      _expectSameRows(_visibleRows(tester, texts), expected, 'jumped');
    });

    // Mutations: collect the rows laid out to learn a chain as soon as the
    // region holds none of them; never release them.
    testWidgets('a scroll up after a jump keeps the rows it learned chains '
        'from, within 128 rows of the region', (WidgetTester tester) async {
      final ScrollController scroll = ScrollController();
      addTearDown(scroll.dispose);
      await _pump(
        tester,
        _parse(workload(floatHeight: 20)),
        key: const ValueKey<String>('learned'),
        scroll: scroll,
      );
      await _jumpToEnd(tester, scroll);
      int mounted() => tester.allRenderObjects
          .whereType<RenderSliverMultiBoxAdaptor>()
          .first
          .childCount;
      // The view and its cache extent hold 800 px.
      const int region = 800 ~/ 40 + 2;
      debugResetFloatChainCounters();
      const int steps = 60;
      for (int i = 0; i < steps; i++) {
        await _jumpTo(tester, scroll, scroll.offset - 200);
        expect(mounted(), lessThanOrEqualTo(region + 2 * 128));
      }
      expect(
        debugFloatChainRowsMaterialized,
        lessThanOrEqualTo(2 * steps * 200 ~/ 40),
      );
      await _jumpTo(tester, scroll, scroll.offset + 200);
      expect(mounted(), lessThanOrEqualTo(region));
    });

    // Mutation: search for a chain without the empty check on the float
    // host rows.
    testWidgets('the workload under default options does no chain work', (
      WidgetTester tester,
    ) async {
      final ScrollController scroll = ScrollController();
      addTearDown(scroll.dispose);
      await _pump(
        tester,
        const MarkdownEngine().parse(workload(floatHeight: 600)),
        key: const ValueKey<String>('default options'),
        scroll: scroll,
      );
      await _jumpToEnd(tester, scroll);
      await _jumpTo(tester, scroll, scroll.offset / 2);
      for (int i = 0; i < 4; i++) {
        await _jumpTo(tester, scroll, scroll.offset - 200.0);
      }
      expect(debugFloatChainSearches, 0);
      expect(debugFloatChainRowsMaterialized, 0);
    });
  });

  group('the reach cap', () {
    // 300 one-line blocks 40 px apart, each hosting a 60 px float, left and
    // right in turn: each float reaches 20 px into the block after it, so
    // one chain of floats starts at the first block and the cap ends it at
    // the 128th, block 127.
    final String source = <String>[
      for (int k = 0; k < 300; k++)
        '${_img(k.isEven ? 'left' : 'right', 100, 60)}Row ${_number(k)} x.',
    ].join('\n\n');

    MarkdownTextLeaf leafOf(WidgetTester tester, int k) =>
        _leafHolding(tester, 'Row ${_number(k)} x.')!;

    /// The bottom of the lowest float row [k] placed, relative to the view.
    double floatBottomOf(WidgetTester tester, int k) {
      final RenderMarkdownFlowText box =
          leafOf(tester, k) as RenderMarkdownFlowText;
      final double top = box.localToGlobal(Offset.zero).dy - _origin(tester).dy;
      return <double>[
        for (final FloatExclusion float in box.placedFloats.floats)
          top + float.imageRect.bottom,
      ].reduce(math.max);
    }

    /// Whether the text of row [k] was laid out beside floats it received.
    bool receives(WidgetTester tester, int k) {
      final Constraints c = (leafOf(tester, k) as RenderBox).constraints;
      return c is MarkdownFlowConstraints && !c.exclusions.isEmpty;
    }

    /// Rows 122 to 131: every pitch is the plain one but the one from row
    /// 127, the chain's 128th row, to row 128, which starts at the bottom of
    /// the lowest float of the rows before it and receives none of them.
    void expectCapAt127(WidgetTester tester, String how) {
      final List<double> tops = <double>[
        for (int k = 122; k <= 131; k++) _boxOf(tester, leafOf(tester, k)).top,
      ];
      for (int i = 1; i < tops.length; i++) {
        final int from = 121 + i;
        expect(
          tops[i] - tops[i - 1],
          closeTo(from == 127 ? 60.0 : 40.0, 0.01),
          reason: '$how: the pitch from row $from',
        );
      }
      final double lowest = <double>[
        for (int k = 122; k <= 127; k++) floatBottomOf(tester, k),
      ].reduce(math.max);
      expect(tops[6], closeTo(lowest, 0.01), reason: '$how: row 128');
      for (int k = 122; k <= 131; k++) {
        expect(receives(tester, k), k != 128, reason: '$how: row $k');
      }
    }

    // Mutations: lay the non-scrolling host's rows out without the cap;
    // apply the cap one row late (the 129th row of a chain contains its
    // floats).
    testWidgets('the 128th row of a chain contains every float it carries '
        'in the non-scrolling host', (WidgetTester tester) async {
      await _pump(
        tester,
        _parse(source),
        key: const ValueKey<String>('column'),
        scrollable: false,
        height: 400.0,
      );
      expectCapAt127(tester, 'non-scrolling');
    });

    // Mutations: lay the sliver's rows out without the cap; apply the cap
    // one row late.
    testWidgets('the 128th row of a chain contains every float it carries '
        'in the document sliver, laid out forward and after a backward '
        'jump', (WidgetTester tester) async {
      final ScrollController scroll = ScrollController();
      addTearDown(scroll.dispose);
      await _pump(
        tester,
        _parse(source),
        key: const ValueKey<String>('sliver'),
        scroll: scroll,
        height: 400.0,
      );
      // Forward jumps lay out every row on their way; they end with row 122
      // at the top of the view.
      for (int i = 0; ; i++) {
        expect(i, lessThan(16), reason: 'row 122 reaches the top');
        final MarkdownTextLeaf? leaf = _leafHolding(tester, 'Row 0122 x.');
        if (leaf == null) {
          await _jumpTo(tester, scroll, scroll.offset + 1000.0);
          continue;
        }
        final double top = _boxOf(tester, leaf).top;
        if (top >= 0.0 && top < 40.0) {
          break;
        }
        await _jumpTo(tester, scroll, scroll.offset + top - 8.0);
      }
      expectCapAt127(tester, 'forward');
      final double at = scroll.offset;
      await _jumpToEnd(tester, scroll);
      expect(_leafHolding(tester, 'Row 0127 x.'), isNull);
      debugResetFloatChainCounters();
      await _jumpTo(tester, scroll, at);
      expect(debugFloatChainRowsMaterialized, greaterThan(0));
      expectCapAt127(tester, 'backward jump');
    });
  });

  group('a host above the viewport', () {
    // Mutations: cull a row whose box lies above the paint region (the
    // float's lower half is not painted); hit test the rows without the
    // floats first (the tap lands on the next row's text); paint the next
    // row's consumer decoration without paintOutsideFloats (it covers the
    // image); clip it to the float's margin box (the gap shows none).
    testWidgets('paints its float, a tap on the float inside the next row '
        'hits the image, and the next row\'s decoration shows only in the '
        'gap beside it', (WidgetTester tester) async {
      final String next = 'Next ${'word ' * 60}end.';
      final MarkdownDocument document = _parse(
        '${_img('left', 200, 600)}Host.\n\n$next\n\n'
        '${<String>[for (int k = 0; k < 40; k++) 'Tail ${_number(k)}.'].join('\n\n')}\n',
      );
      final String nextId = document.blocks[1].blockId;
      final MarkdownBlockDecorations decorations = MarkdownBlockDecorations(
        blockIds: ValueNotifier<Set<String>>(<String>{nextId}),
        paintAboveContent: true,
        painter: (Canvas canvas, MarkdownBlockDecorationDetails details) {
          canvas.drawRect(details.rect, Paint()..color = _mark);
        },
      );
      final ScrollController scroll = ScrollController();
      addTearDown(scroll.dispose);
      await _pump(
        tester,
        document,
        key: const ValueKey<String>('paint'),
        scroll: scroll,
        theme: _theme().copyWith(foreground: _clear, muted: _clear),
        blockDecorations: decorations,
      );
      await _jumpTo(tester, scroll, 100.0);
      final Rect host = _boxOf(tester, _leafHolding(tester, 'Host.')!);
      expect(host.bottom, lessThanOrEqualTo(0.0));
      final Rect float = _floats(tester).single;
      final Rect nextRow = _boxOf(tester, _leafHolding(tester, 'Next word')!);
      const double y = 50.0;
      expect(float.top, lessThan(0.0));
      expect(float.bottom, greaterThan(y));
      expect(nextRow.top, lessThan(y));
      expect(nextRow.bottom, greaterThan(y));

      final Uint8List pixels = await _pixels(tester);
      expect(_pixelAt(tester, pixels, float.center.dx, y), _grey);
      expect(_pixelAt(tester, pixels, float.right + 10.0, y), _mark);
      expect(_hitsImage(tester, Offset(float.center.dx, y)), isTrue);
    });

    // Mutation: report a row kept above the viewport for its chain as not
    // painted (paintsChild false), so the semantics visit skips it.
    testWidgets('keeps its float image in the semantics tree, and the reading '
        'place is the one of the document without the float', (
      WidgetTester tester,
    ) async {
      final SemanticsHandle semantics = tester.ensureSemantics();
      final String tail = <String>[
        for (int k = 0; k < 100; k++) 'Para ${_number(k)}.',
      ].join('\n\n');
      final List<MarkdownReadingPlace> places = <MarkdownReadingPlace>[];
      for (final bool floated in <bool>[true, false]) {
        final ScrollController scroll = ScrollController();
        addTearDown(scroll.dispose);
        final MarkdownController controller = MarkdownController();
        addTearDown(controller.dispose);
        await _pump(
          tester,
          _parse(
            '${floated ? _img('left', 200, 1500, alt: 'Floated picture') : ''}'
            'Host.\n\n$tail\n',
          ),
          key: ValueKey<bool>(floated),
          scroll: scroll,
          controller: controller,
        );
        await _jumpTo(tester, scroll, 800.0);
        await tester.pump();
        places.add(controller.readingPlace);
        if (floated) {
          expect(
            _leafHolding(tester, 'Host.'),
            isNotNull,
            reason: 'the host is kept for its chain',
          );
          expect(
            _boxOf(tester, _leafHolding(tester, 'Host.')!).bottom,
            lessThan(-250.0),
            reason: 'the host lies above the cache region',
          );
          expect(find.semantics.byLabel('Floated picture'), findsOne);
        }
      }
      expect(places.first.blockIndex, greaterThan(0));
      expect(places.first, places.last);
      semantics.dispose();
    });
  });

  group('rows of split containers', () {
    String list(int count, String Function(int k) item) =>
        <String>[for (int k = 0; k < count; k++) '- ${item(k)}'].join('\n');
    String div(int count, String Function(int k) child) =>
        '<div>\n\n${<String>[for (int k = 0; k < count; k++) child(k)].join('\n\n')}\n\n</div>\n';
    // A host at 190 whose float reaches only the next row, and one at 195
    // whose float reaches a few rows; one line across, two beside a float.
    String body(int k) => switch (k) {
      190 => '${_img('left', 100, 30)}Row ${_number(k)} aaa bbbb cccc ddd.',
      195 => '${_img('left', 100, 150)}Row ${_number(k)} aaa bbbb cccc ddd.',
      _ => 'Row ${_number(k)} aaa bbbb cccc ddd.',
    };

    for (final (String name, String source) in <(String, String)>[
      ('a virtualized list', '${list(300, body)}\n'),
      ('a split div', div(300, body)),
    ]) {
      // Mutations: build the float host rows from document indices (the
      // item rows host none); key the chain records by the top block (the
      // two hosts of one container share one record, so each insert
      // materializes from the earlier host).
      testWidgets('$name: scrolling up from row 260 into row 197 lays it out '
          'beside the float of row 195, its chain materialized once', (
        WidgetTester tester,
      ) async {
        final ScrollController scroll = ScrollController();
        addTearDown(scroll.dispose);
        await _pump(
          tester,
          _parse(source),
          key: ValueKey<String>(name),
          scroll: scroll,
        );
        final double pitch =
            _boxOf(tester, _leafHolding(tester, 'Row 0001')!).top -
            _boxOf(tester, _leafHolding(tester, 'Row 0000')!).top;
        expect(pitch, greaterThan(0.0));
        await _jumpTo(tester, scroll, 260 * pitch);
        expect(_leafHolding(tester, 'Row 0195'), isNull);
        debugResetFloatChainCounters();
        for (double offset = 260 * pitch; offset > 197 * pitch; offset -= 90) {
          await _jumpTo(tester, scroll, offset);
        }
        await _jumpTo(tester, scroll, 197 * pitch);
        final MarkdownTextLeaf row197 = _leafHolding(tester, 'Row 0197')!;
        final MarkdownTextLeaf row195 = _leafHolding(tester, 'Row 0195')!;
        final Rect float = _floats(tester)
            .singleWhere((Rect r) => r.height == 150.0);
        expect(_boxOf(tester, row195).top, closeTo(float.top, 1.0));
        expect(_boxOf(tester, row197).top, lessThan(float.bottom));
        expect(
          _lineStarts(tester, row197).first,
          closeTo(float.right + 20.0, 0.5),
        );
        // Each chain is materialized once, from its host to the row before
        // the last row its float reaches.
        int reachOf(int host, Rect hostFloat) {
          int last = host;
          for (int k = host + 1; k < host + 10; k++) {
            final MarkdownTextLeaf? leaf = _leafHolding(
              tester,
              'Row ${_number(k)}',
            );
            if (leaf == null || _boxOf(tester, leaf).top >= hostFloat.bottom) {
              break;
            }
            last = k;
          }
          return last;
        }

        final Rect small = _floats(tester)
            .singleWhere((Rect r) => r.height == 30.0);
        final int expected =
            (reachOf(195, float) - 195) + (reachOf(190, small) - 190);
        expect(expected, greaterThan(2));
        expect(debugFloatChainRowsMaterialized, expected);
      });
    }
  });

  group('the non-scrolling host', () {
    // Mutation: hit test the rows of the non-scrolling host without the
    // floats first.
    testWidgets('a tap on a float that reaches into the next block hits '
        'the image', (WidgetTester tester) async {
      await _pump(
        tester,
        _parse(
          '${_img('left', 200, 300)}Host.\n\n'
          'Next ${'word ' * 60}end.\n\nAfter.\n',
        ),
        key: const ValueKey<String>('column'),
        scrollable: false,
        height: 600.0,
      );
      final Rect float = _floats(tester).single;
      final Rect next = _boxOf(tester, _leafHolding(tester, 'Next word')!);
      final double y = float.top + 200.0;
      expect(next.top, lessThan(y));
      expect(next.bottom, greaterThan(y));
      expect(_hitsImage(tester, Offset(float.center.dx, y)), isTrue);
    });
  });

  group('a slice of the document', () {
    // A 400 px float in block 0 reaches through blocks 1 to 3 of the whole
    // document; one line across, two beside the float.
    final String source = <String>[
      '${_img('left', 200, 400)}Host.',
      for (int k = 1; k <= 8; k++) 'Para ${_number(k)} aaa bbbb cccc ddd.',
    ].join('\n\n');

    /// Pumps the slices [ranges] of [document], each its own sliver, one
    /// after another in one scroll view 600 px wide and 800 px tall.
    Future<void> pumpSlices(
      WidgetTester tester,
      MarkdownDocument document,
      List<(int, int?)> ranges,
    ) async {
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: Align(
              alignment: Alignment.topLeft,
              child: SizedBox(
                width: 600.0,
                height: 800.0,
                child: CustomScrollView(
                  slivers: <Widget>[
                    for (final (int start, int? end) in ranges)
                      SliverMarkdownDocument(
                        document: document,
                        theme: _theme(),
                        startBlockIndex: start,
                        endBlockIndex: end,
                      ),
                  ],
                ),
              ),
            ),
          ),
        ),
      );
      await tester.pump();
      expect(tester.takeException(), isNull);
    }

    Rect boxIn(WidgetTester tester, String text) =>
        _boxOf(tester, _leafHolding(tester, text)!);

    /// Whether the text of [text] was laid out beside floats it received.
    bool receives(WidgetTester tester, String text) {
      final Constraints c =
          (_leafHolding(tester, text)! as RenderBox).constraints;
      return c is MarkdownFlowConstraints && !c.exclusions.isEmpty;
    }

    // Mutation: carry the floats of the rows before a slice into its first
    // row (the slice's rows laid out after the document's rows before it).
    testWidgets('a slice that starts inside a reach starts with no '
        'exclusions, and the slice before it contains its floats', (
      WidgetTester tester,
    ) async {
      final MarkdownDocument document = _parse(source);
      await pumpSlices(tester, document, <(int, int?)>[(0, 2), (2, null)]);
      final Rect float = _floats(tester).single;
      expect(float, const Rect.fromLTWH(0.0, 0.0, 200.0, 400.0));
      // The first slice's first row receives its own float.
      expect(receives(tester, 'Para 0001'), isTrue);
      final Rect second = boxIn(tester, 'Para 0002');
      // The second slice's first row starts below the float the first
      // slice's last row contains, and receives no float.
      expect(second.top, greaterThanOrEqualTo(float.bottom - 0.01));
      expect(receives(tester, 'Para 0002'), isFalse);
      final List<double> starts = _lineStarts(
        tester,
        _leafHolding(tester, 'Para 0002')!,
      );
      expect(starts, hasLength(1));
      expect(starts.single, closeTo(0.0, 0.5));
      expect(second.height, closeTo(24.0, 0.01));
    });

    // Mutation: lay a slice's last row out without containing its floats
    // (only the document's last row contains them).
    testWidgets('a slice that ends inside a reach contains its floats '
        'in its last row', (WidgetTester tester) async {
      final MarkdownDocument document = _parse(source);
      await pumpSlices(tester, document, <(int, int?)>[(0, 1), (1, null)]);
      final Rect float = _floats(tester).single;
      expect(boxIn(tester, 'Host.').height, lessThan(float.bottom));
      final Rect next = boxIn(tester, 'Para 0001');
      expect(next.top, greaterThanOrEqualTo(float.bottom - 0.01));
      expect(receives(tester, 'Para 0001'), isFalse);
    });

    // Mutation: build a slice's float hosts over the whole document.
    testWidgets('a float from a block before a slice is not in the slice', (
      WidgetTester tester,
    ) async {
      final MarkdownDocument document = _parse(source);
      await pumpSlices(tester, document, <(int, int?)>[(1, null)]);
      expect(_floats(tester), isEmpty);
      for (int k = 1; k <= 8; k++) {
        expect(receives(tester, 'Para ${_number(k)}'), isFalse);
        final List<double> starts = _lineStarts(
          tester,
          _leafHolding(tester, 'Para ${_number(k)}')!,
        );
        expect(starts, hasLength(1));
        expect(starts.single, closeTo(0.0, 0.5));
      }
    });
  });

  group('float hosts across document versions', () {
    const IncrementalMarkdownParser parser = IncrementalMarkdownParser();
    const String next = 'Next aaa bbbb cccc ddd eee ffff gggg hhh.';
    // Each case: a source, the text to replace in it and its replacement,
    // and the text of the paragraph laid out beside the float.
    final List<(String, String, String, String, String)> cases =
        <(String, String, String, String, String)>[
          (
            'an edit before the host',
            'First paragraph.\n\n${_img('left', 200, 200)}Host.\n\n$next\n',
            'First',
            'Edited first',
            next,
          ),
          (
            'an HTML block whose heading slug is rebuilt',
            'Intro.\n\n${_img('right', 200, 200)}\n<h1>Heading</h1>\n\n'
                '$next\n',
            'Intro.',
            '# Heading',
            next,
          ),
          (
            'a float in a list item when the list is rebuilt',
            '- First item ${_img('left', 200, 200)}\n- Second item\n\n'
                '$next\n',
            '- Second item\n',
            '- Second item edited\n- Third item\n',
            next,
          ),
          (
            'a float in a footnote definition',
            'Body text[^1].\n\n$next\n\n'
                '[^1]: ${_img('left', 200, 200)} footnote aaa bbbb.\n',
            'Body text',
            'Edited body text',
            'footnote aaa',
          ),
          (
            'a float in a block the run fold rebuilds',
            '<b>\n\n${_img('left', 200, 200)}Host aaa.\n\n$next\n\n'
                'After.\n',
            'After.',
            'After edit.',
            next,
          ),
        ];

    for (final (String name, String source, String from, String to, String text)
        in cases) {
      // Mutation: skip the footnote section in the walk for float hosts
      // (the footnote's float is inline). Chain records checked by node
      // identity across versions fail the keystroke case of the chain cost
      // group above.
      testWidgets('$name: after an incremental parse the float still floats '
          'as in a parse of the new source', (WidgetTester tester) async {
        final IncrementalParseResult first = parser.parseIncremental(
          source,
          options: _github,
        );
        final int at = source.indexOf(from);
        expect(at, greaterThanOrEqualTo(0));
        final String updated = source.replaceRange(at, at + from.length, to);
        final IncrementalParseResult edited = parser.parseIncremental(
          updated,
          previousResult: first,
          editStartOffset: at,
          editOldEndOffset: at + from.length,
          editNewEndOffset: at + to.length,
          options: _github,
        );
        final MarkdownDocument parsed = _parse(updated);
        expect(floatHostIndicesOf(edited.document), isNotEmpty);
        expect(floatHostIndicesOf(edited.document), floatHostIndicesOf(parsed));

        const Key key = ValueKey<String>('versions');
        await _pump(tester, first.document, key: key, height: 600.0);
        await _pump(tester, edited.document, key: key, height: 600.0);
        final List<Rect> floats = _floats(tester);
        final Map<String, (double, List<double>)> rows = _visibleRows(
          tester,
          <String>[text],
          height: 600.0,
        );

        await _pump(
          tester,
          parsed,
          key: const ValueKey<String>('parsed'),
          height: 600.0,
        );
        expect(floats, hasLength(1));
        expect(floats, _floats(tester));
        expect(rows, hasLength(1));
        _expectSameRows(
          rows,
          _visibleRows(tester, <String>[text], height: 600.0),
          name,
        );
        // The paragraph's first line is beside the float: after a left
        // float's gap, or at the start before a right one.
        final Rect float = floats.single;
        expect(
          rows[text]!.$2.first,
          float.right < 300.0
              ? closeTo(float.right + 20.0, 0.5)
              : closeTo(0.0, 0.5),
        );
      });
    }
  });

  group('documents built outside the parser', () {
    // Mutation: take the float hosts of a document only from the parse
    // (a document the parser did not build hosts none).
    for (final String name in <String>[
      'a const document',
      'a document from replaceDocumentBlocks',
      'a streaming finish() without footnote definitions',
    ]) {
      testWidgets('$name floats its image', (WidgetTester tester) async {
        final MarkdownDocument document = switch (name) {
          'a const document' => const MarkdownDocument(
            source: '',
            options: _github,
            blocks: <MarkdownBlockNode>[
              ParagraphNode(
                blockId: 'p0',
                children: <MarkdownInlineNode>[
                  ImageNode(
                    destination: _constImage,
                    alt: '',
                    align: 'left',
                    width: 200,
                    height: 200,
                  ),
                  TextNode('Host.'),
                ],
              ),
              ParagraphNode(
                blockId: 'p1',
                children: <MarkdownInlineNode>[
                  TextNode('Next aaa bbbb cccc ddd eee ffff gggg hhh.'),
                ],
              ),
            ],
          ),
          'a document from replaceDocumentBlocks' => replaceDocumentBlocks(
            _parse('Lead.\n'),
            blocks: <MarkdownBlockNode>[
              ..._parse(
                '${_img('left', 200, 200)}Host.\n\n'
                'Next aaa bbbb cccc ddd eee ffff gggg hhh.\n',
              ).blocks,
            ],
          ),
          _ =>
            (StreamingMarkdownController(options: _github)
                  ..append('${_img('left', 200, 200)}Host.\n\n')
                  ..append('Next aaa bbbb cccc ddd eee ffff gggg hhh.'))
                .finish(),
        };
        expect(floatHostIndicesOf(document), <int>[0]);
        await _pump(
          tester,
          document,
          key: ValueKey<String>(name),
          height: 600.0,
        );
        final Rect float = _floats(tester).single;
        expect(float, const Rect.fromLTWH(0.0, 0.0, 200.0, 200.0));
        final List<double> starts = _lineStarts(
          tester,
          _leafHolding(tester, 'Next aaa')!,
        );
        expect(starts.first, closeTo(220.0, 0.5));
      });
    }
  });

  group('hover over a float', () {
    // Mutation: hit test the float's image box alone, without the boxes
    // between it and its row (the abbreviation's hover region misses).
    for (final bool scrollable in <bool>[true, false]) {
      testWidgets('an abbreviation around a float taller than its one-line '
          'paragraph shows its title over the float below that line '
          '(${scrollable ? 'scrolling' : 'non-scrolling'})', (
        WidgetTester tester,
      ) async {
        await _pump(
          tester,
          const MarkdownEngine().parse(
            '<abbr title="Tall float">${_img('left', 40, 120)}</abbr> '
            'one line\n\nNext paragraph.\n',
            options: const MarkdownOptions(
              resolveHtml: true,
              htmlTagSet: MarkdownHtmlTagSet.engine,
              urlPolicy: MarkdownUrlPolicy.strict(allowSafeImageDataUrls: true),
            ),
          ),
          key: ValueKey<bool>(scrollable),
          scrollable: scrollable,
          height: 400.0,
        );
        final Rect float = _floats(tester).single;
        final Rect line = _boxOf(tester, _leafHolding(tester, 'one line')!);
        final Offset below = Offset(float.center.dx, float.top + 100.0);
        expect(below.dy, greaterThan(line.bottom));
        final TestGesture mouse = await tester.createGesture(
          kind: PointerDeviceKind.mouse,
        );
        await mouse.addPointer(location: below + _origin(tester));
        await tester.pump();
        expect(find.text('Tall float'), findsOneWidget);
        await mouse.removePointer();
        await tester.pump();
      });
    }
  });
}
