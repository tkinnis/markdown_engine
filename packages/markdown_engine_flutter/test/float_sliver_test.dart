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

/// The global origin of the view.
Offset _origin(WidgetTester tester) =>
    tester.getTopLeft(find.byType(MarkdownView));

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
      await _jumpToEnd(tester, scroll);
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
