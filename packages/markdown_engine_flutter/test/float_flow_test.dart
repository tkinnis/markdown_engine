import 'package:flutter/rendering.dart';
import 'package:flutter/widgets.dart' show SizedBox, WidgetSpan;
import 'package:flutter_test/flutter_test.dart';
// ignore: implementation_imports
import 'package:markdown_engine/src/float_hosts.dart' show MarkdownFloatSide;
// ignore: implementation_imports
import 'package:markdown_engine_flutter/src/float_flow.dart';
// ignore: implementation_imports
import 'package:markdown_engine_flutter/src/text_layout.dart'
    show BandedTextInput, BandedTextLayout, FlowFloat, ParagraphLayoutInputs;

// Placement, exclusions and flow constraints as units, with no widget: the
// rules of CSS 2.1 §9.5 that GitHub's file view draws floated images by.

const double _width = 400;
const double _gap = 20;
const TextStyle _style = TextStyle(fontFamily: 'Ahem', fontSize: 16);

FloatExclusion _place(
  FloatExclusions placed,
  MarkdownFloatSide side,
  Size image, {
  double top = 0,
  double width = _width,
}) => placeFloat(
  placed: placed,
  side: side,
  imageSize: image,
  gap: _gap,
  top: top,
  width: width,
);

FloatExclusion _left(Rect image) => FloatExclusion.ofImage(
  side: MarkdownFloatSide.left,
  imageRect: image,
  gap: _gap,
);

FloatExclusion _right(Rect image) => FloatExclusion.ofImage(
  side: MarkdownFloatSide.right,
  imageRect: image,
  gap: _gap,
);

void main() {
  group('placement', () {
    test('left floats stack rightward and right floats leftward', () {
      final FloatExclusion a = _place(
        FloatExclusions.none,
        MarkdownFloatSide.left,
        const Size(80, 50),
      );
      expect(a.imageRect, const Rect.fromLTWH(0, 0, 80, 50));
      expect(a.marginRect, const Rect.fromLTWH(0, 0, 100, 50));
      FloatExclusions placed = FloatExclusions.none.adding(a);
      final FloatExclusion b = _place(
        placed,
        MarkdownFloatSide.left,
        const Size(60, 40),
      );
      expect(b.marginRect, const Rect.fromLTWH(100, 0, 80, 40));
      placed = placed.adding(b);
      final FloatExclusion r1 = _place(
        placed,
        MarkdownFloatSide.right,
        const Size(80, 50),
      );
      expect(r1.imageRect, const Rect.fromLTWH(320, 0, 80, 50));
      expect(r1.marginRect, const Rect.fromLTWH(300, 0, 100, 50));
      placed = placed.adding(r1);
      final FloatExclusion r2 = _place(
        placed,
        MarkdownFloatSide.right,
        const Size(80, 30),
      );
      expect(r2.marginRect, const Rect.fromLTWH(200, 0, 100, 30));
      expect(r2.imageRect, const Rect.fromLTWH(220, 0, 80, 30));
      // Mutation that fails this test: stack floats vertically (each float
      // starts at the bottom of the floats on its side).
    });

    test('a float never sits above a float placed before it', () {
      final FloatExclusion a = _place(
        FloatExclusions.none,
        MarkdownFloatSide.left,
        const Size(80, 50),
        top: 100,
      );
      final FloatExclusion b = _place(
        FloatExclusions.none.adding(a),
        MarkdownFloatSide.right,
        const Size(40, 20),
      );
      // Placed with its line at the top, it starts at the earlier float's
      // top, beside it.
      expect(b.marginRect.top, 100);
      expect(b.marginRect.right, _width);
      final FloatExclusion c = _place(
        FloatExclusions.none.adding(a),
        MarkdownFloatSide.left,
        const Size(40, 20),
      );
      expect(c.marginRect, const Rect.fromLTWH(100, 100, 60, 20));
      // Mutation that fails this test: start a float below the bottom of the
      // float placed before it, not at its top.
    });

    test('a float wider than the room beside the floats moves down to the '
        'next float bottom', () {
      final FloatExclusion a = _place(
        FloatExclusions.none,
        MarkdownFloatSide.left,
        const Size(300, 60),
      );
      final FloatExclusion b = _place(
        FloatExclusions.none.adding(a),
        MarkdownFloatSide.left,
        const Size(150, 40),
      );
      expect(b.marginRect, const Rect.fromLTWH(0, 60, 170, 40));
      final FloatExclusion c = _place(
        FloatExclusions.none.adding(a),
        MarkdownFloatSide.right,
        const Size(150, 40),
      );
      expect(c.marginRect, const Rect.fromLTWH(230, 60, 170, 40));
      // Mutation that fails this test: place the float at its top whatever
      // the room.
    });

    test('an image is clamped to the containing width', () {
      final FloatExclusion a = _place(
        FloatExclusions.none,
        MarkdownFloatSide.left,
        const Size(600, 300),
      );
      expect(a.imageRect, const Rect.fromLTWH(0, 0, _width, 300));
      expect(a.marginRect, const Rect.fromLTWH(0, 0, _width + _gap, 300));
      final FloatExclusion b = _place(
        FloatExclusions.none,
        MarkdownFloatSide.right,
        const Size(600, 300),
      );
      expect(b.imageRect, const Rect.fromLTWH(0, 0, _width, 300));
      // Mutation that fails this test: lay the image out at its own width.
    });

    test('a float fits at its line top beside the content before its anchor '
        'only when the room holds both', () {
      final FloatExclusions placed = FloatExclusions.none.adding(
        _left(const Rect.fromLTWH(0, 0, 80, 50)),
      );
      // 300 wide beside the left float: a 100-wide margin box and 200 of
      // content fit, 201 do not.
      expect(
        floatFitsAt(
          placed,
          imageSize: const Size(80, 20),
          gap: _gap,
          top: 0,
          width: _width,
          reserve: 200,
        ),
        isTrue,
      );
      expect(
        floatFitsAt(
          placed,
          imageSize: const Size(80, 20),
          gap: _gap,
          top: 0,
          width: _width,
          reserve: 201,
        ),
        isFalse,
      );
      // Above a float placed before it, it never fits.
      expect(
        floatFitsAt(
          FloatExclusions.none.adding(_left(const Rect.fromLTWH(0, 30, 8, 8))),
          imageSize: const Size(8, 8),
          gap: _gap,
          top: 0,
          width: _width,
        ),
        isFalse,
      );
      // Alone, with nothing before its anchor, a float wider than the
      // containing block fits at the top.
      expect(
        floatFitsAt(
          FloatExclusions.none,
          imageSize: const Size(600, 20),
          gap: _gap,
          top: 0,
          width: _width,
        ),
        isTrue,
      );
    });

    test('sides are physical in a right-to-left paragraph', () {
      final BandedTextLayout layout = BandedTextLayout();
      addTearDown(layout.dispose);
      layout.layout(
        BandedTextInput(
          text: const TextSpan(
            style: _style,
            children: <InlineSpan>[
              WidgetSpan(child: SizedBox()),
              TextSpan(text: 'abc def'),
            ],
          ),
          paragraph: const ParagraphLayoutInputs(
            textDirection: TextDirection.rtl,
          ),
          contentWidth: _width,
          floats: const <FlowFloat>[
            FlowFloat(
              anchor: 0,
              side: MarkdownFloatSide.left,
              imageSize: Size(100, 40),
            ),
          ],
          floatGap: _gap,
        ),
      );
      expect(
        layout.floats.single.imageRect,
        const Rect.fromLTWH(0, 0, 100, 40),
      );
      // The text's line runs from the margin box's right edge to the right
      // edge of the content box, and starts at that right edge.
      expect(layout.bands.first.keptRect.left, 120);
      expect(layout.bands.first.keptRect.right, _width);
      expect(layout.firstLineStartInset, 0);
      // Mutation that fails this test: mirror the sides in a right-to-left
      // paragraph.
    });
  });

  group('MarkdownFlowConstraints', () {
    final FloatExclusions exclusions = FloatExclusions.none.adding(
      _left(const Rect.fromLTWH(0, 0, 50, 50)),
    );
    final MarkdownFlowConstraints constraints = MarkdownFlowConstraints(
      minWidth: 10,
      maxWidth: 300,
      maxHeight: 400,
      exclusions: exclusions,
    );

    test('deflate, loosen and tighten hand no floats on', () {
      final BoxConstraints deflated = constraints.deflate(
        const EdgeInsets.all(10),
      );
      expect(deflated.runtimeType, BoxConstraints);
      expect(deflated, const BoxConstraints(maxWidth: 280, maxHeight: 380));
      final BoxConstraints loose = constraints.loosen();
      expect(loose.runtimeType, BoxConstraints);
      expect(loose, const BoxConstraints(maxWidth: 300, maxHeight: 400));
      final BoxConstraints tight = constraints.tighten(width: 100);
      expect(tight.runtimeType, BoxConstraints);
      expect(tight.minWidth, 100);
      expect(tight.maxWidth, 100);
      // Mutation that fails this test: return MarkdownFlowConstraints from
      // deflate, loosen or tighten.
    });

    test('equality counts the floats', () {
      expect(
        constraints,
        MarkdownFlowConstraints.from(
          const BoxConstraints(minWidth: 10, maxWidth: 300, maxHeight: 400),
          exclusions: FloatExclusions.none.adding(
            _left(const Rect.fromLTWH(0, 0, 50, 50)),
          ),
        ),
      );
      expect(
        constraints,
        isNot(
          MarkdownFlowConstraints(
            minWidth: 10,
            maxWidth: 300,
            maxHeight: 400,
            exclusions: FloatExclusions.none,
          ),
        ),
      );
      expect(
        constraints,
        isNot(
          const BoxConstraints(minWidth: 10, maxWidth: 300, maxHeight: 400),
        ),
      );
    });
  });

  group('FloatExclusions', () {
    FloatExclusions build() => FloatExclusions(<FloatExclusion>[
      _left(const Rect.fromLTWH(0, 0, 80, 50)),
      _right(const Rect.fromLTWH(300, 20, 100, 60)),
      _left(const Rect.fromLTWH(100, 10, 30, 100)),
    ]);

    test('two sets of the same floats are one value', () {
      final FloatExclusions a = build();
      final FloatExclusions b = build();
      expect(identical(a, b), isFalse);
      expect(a, b);
      expect(a.hashCode, b.hashCode);
      expect((1, a), (1, b));
      expect(<FloatExclusions>{a, b}, hasLength(1));
      expect(a, isNot(FloatExclusions.none));
      // Mutation that fails this test: identity equality.
    });

    test('band, nextEdgeBelow, bottom, imageRects and translate', () {
      final FloatExclusions all = build();
      expect(all.band(0, 5), (left: 100.0, right: double.infinity));
      expect(all.band(15, 25), (left: 150.0, right: 280.0));
      expect(all.band(60, 70), (left: 150.0, right: 280.0));
      expect(all.band(110, 120), (
        left: double.negativeInfinity,
        right: double.infinity,
      ));
      expect(all.crossing(0, 5), <int>[0]);
      expect(all.crossing(15, 25), <int>[0, 1, 2]);
      expect(all.nextEdgeBelow(0), 50);
      expect(all.nextEdgeBelow(50), 80);
      expect(all.nextEdgeBelow(80), 110);
      expect(all.nextEdgeBelow(110), double.infinity);
      // An edge a rounding error past the band's is the band's edge.
      expect(all.crossing(49.999999, 55), <int>[1, 2]);
      expect(all.crossing(0, 10.000001), <int>[0]);
      expect(all.nextEdgeBelow(49.999999), 80);
      expect(all.bottom, 110);
      expect(FloatExclusions.none.bottom, double.negativeInfinity);
      expect(all.imageRects, <Rect>[
        const Rect.fromLTWH(0, 0, 80, 50),
        const Rect.fromLTWH(300, 20, 100, 60),
        const Rect.fromLTWH(100, 10, 30, 100),
      ]);
      final FloatExclusions moved = all.translate(const Offset(-10, -20));
      expect(moved.band(0, 5), (left: 140.0, right: 270.0));
      expect(moved.nextEdgeBelow(0), 30);
      expect(moved.translate(const Offset(10, 20)), all);
    });

    test('nextBandFor moves a line down to the next float bottom', () {
      final FloatExclusions all = build();
      expect(nextBandFor(all, top: 0, height: 8, width: _width), (
        top: 0.0,
        left: 100.0,
        right: _width,
      ));
      expect(nextBandFor(all, top: 0, height: 16, width: _width), (
        top: 0.0,
        left: 150.0,
        right: _width,
      ));
      expect(
        nextBandFor(all, top: 15, height: 16, width: _width, minWidth: 200),
        (top: 80.0, left: 150.0, right: _width),
      );
      expect(
        nextBandFor(all, top: 15, height: 16, width: _width, minWidth: 300),
        (top: 110.0, left: 0.0, right: _width),
      );
      expect(
        nextBandFor(all, top: 15, height: 16, width: _width, minWidth: 100),
        (top: 15.0, left: 150.0, right: 280.0),
      );
    });
  });

  test('1,000 floats in one flow place 256, and draw the rest inline', () {
    const int count = 1000;
    final List<InlineSpan> images = <InlineSpan>[
      for (int i = 0; i < count; i++) const WidgetSpan(child: SizedBox()),
    ];
    final BandedTextLayout layout = BandedTextLayout();
    addTearDown(layout.dispose);
    layout.layout(
      BandedTextInput(
        text: TextSpan(style: _style, children: images),
        paragraph: const ParagraphLayoutInputs(
          textDirection: TextDirection.ltr,
        ),
        contentWidth: _width,
        floats: <FlowFloat>[
          for (int i = 0; i < count; i++)
            FlowFloat(
              anchor: i,
              side: i.isEven ? MarkdownFloatSide.left : MarkdownFloatSide.right,
              imageSize: const Size(10, 10),
            ),
        ],
        floatGap: _gap,
      ),
    );
    expect(maxFloatsPerFlow, 256);
    expect(layout.floats, hasLength(maxFloatsPerFlow));
    // The rest are drawn in the text, on the baseline: the first band's
    // painter holds them all, and nothing else.
    expect(layout.bands.first.start, 0);
    expect(
      layout.bands.first.painterText,
      String.fromCharCode(0xFFFC) * (count - maxFloatsPerFlow),
    );
    expect(layout.placeholderBoxes, hasLength(count));
    // Bound by counts, not time: each float is placed by one placeFloat call,
    // and the bands are at most two per float and one more.
    expect(layout.debugFloatPlacements, lessThanOrEqualTo(maxFloatsPerFlow));
    expect(
      layout.debugBandLayouts,
      lessThanOrEqualTo(2 * maxFloatsPerFlow + 1),
    );
    // Mutation that fails this test: no cap (every float placed as a float).
  });
}
