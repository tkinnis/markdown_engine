// An image alone in its block floats to the side its `align` names, read
// through the one float-side reader in any ASCII case.
//
// Each test names the mutation that fails it.
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
// ignore: implementation_imports
import 'package:markdown_engine/src/float_hosts.dart' show MarkdownFloatSide;
import 'package:markdown_engine_flutter/markdown_engine_flutter.dart';
// ignore: implementation_imports
import 'package:markdown_engine_flutter/src/fast_text.dart'
    show RenderMarkdownFlowText;
// ignore: implementation_imports
import 'package:markdown_engine_flutter/src/float_flow.dart'
    show FloatExclusion;

const String _png =
    'data:image/png;base64,iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADU'
    'lEQVR42mNkYPhfDwAChwGA60e6kgAAAABJRU5ErkJggg==';

const MarkdownOptions _github = MarkdownOptions.github(
  urlPolicy: MarkdownUrlPolicy.strict(allowSafeImageDataUrls: true),
);

Future<void> _pump(
  WidgetTester tester,
  String align, {
  TextDirection direction = TextDirection.ltr,
}) => tester.pumpWidget(
  MaterialApp(
    home: Directionality(
      textDirection: direction,
      child: Scaffold(
        body: Align(
          alignment: Alignment.topLeft,
          child: SizedBox(
            width: 400,
            height: 600,
            child: MarkdownView(
              '<img align="$align" src="$_png" width="100" height="10" '
              'alt="x">\n',
              options: _github,
            ),
          ),
        ),
      ),
    ),
  ),
);

final Finder _image = find.byType(Image, skipOffstage: false);

/// The sides of the floats the view's flow text placed.
List<MarkdownFloatSide> _floatSides(WidgetTester tester) => <MarkdownFloatSide>[
  for (final RenderObject ro
      in Set<RenderObject>.identity()..addAll(tester.allRenderObjects))
    if (ro is RenderMarkdownFlowText)
      for (final FloatExclusion float in ro.placedFloats.floats) float.side,
];

void main() {
  // Mutation: switch on the exact string `'left'` in the float-side reader,
  // so `LEFT` places the image as no value does.
  testWidgets('align="LEFT" alone in an HTML block floats the image left', (
    WidgetTester tester,
  ) async {
    await _pump(tester, 'LEFT');
    expect(_image, findsOneWidget);
    expect(_floatSides(tester), <MarkdownFloatSide>[MarkdownFloatSide.left]);
    expect(tester.getTopLeft(_image).dx, 0);

    await _pump(tester, 'LEFT', direction: TextDirection.rtl);
    expect(_floatSides(tester), <MarkdownFloatSide>[MarkdownFloatSide.left]);
    expect(tester.getTopLeft(_image).dx, 0);

    await _pump(tester, 'Right', direction: TextDirection.ltr);
    expect(_floatSides(tester), <MarkdownFloatSide>[MarkdownFloatSide.right]);
    expect(tester.getTopRight(_image).dx, 400);
  });

  // Mutation: place every value the reader does not name as a float side.
  testWidgets('align="foo" builds no float placement', (
    WidgetTester tester,
  ) async {
    await _pump(tester, 'foo');
    expect(_image, findsOneWidget);
    expect(_floatSides(tester), isEmpty);

    await _pump(tester, 'foo', direction: TextDirection.rtl);
    expect(tester.getTopRight(_image).dx, 400);
  });
}
