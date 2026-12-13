// An image alone in its block floats to the side its `align` names, read
// through the one float-side reader in any ASCII case.
//
// Each test names the mutation that fails it.
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:markdown_engine_flutter/markdown_engine_flutter.dart';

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

/// The alignments of the [Align] widgets above the image.
List<AlignmentGeometry> _alignsAboveImage(WidgetTester tester) =>
    <AlignmentGeometry>[
      for (final Align align in tester.widgetList<Align>(
        find.ancestor(of: _image, matching: find.byType(Align)),
      ))
        align.alignment,
    ];

void main() {
  // Mutation: switch on the exact string `'left'` in the view's float
  // placement, so `LEFT` places the image as no value does.
  testWidgets('align="LEFT" alone in an HTML block floats the image left', (
    WidgetTester tester,
  ) async {
    await _pump(tester, 'LEFT');
    expect(_image, findsOneWidget);
    expect(_alignsAboveImage(tester), contains(Alignment.centerLeft));

    await _pump(tester, 'LEFT', direction: TextDirection.rtl);
    expect(_alignsAboveImage(tester), contains(Alignment.centerLeft));
    expect(tester.getTopLeft(_image).dx, 0);

    await _pump(tester, 'Right', direction: TextDirection.ltr);
    expect(_alignsAboveImage(tester), contains(Alignment.centerRight));
    expect(tester.getTopRight(_image).dx, 400);
  });

  // Mutation: place every value the reader does not name as a float side.
  testWidgets('align="foo" builds no float placement', (
    WidgetTester tester,
  ) async {
    await _pump(tester, 'foo');
    expect(_image, findsOneWidget);
    final List<AlignmentGeometry> aligns = _alignsAboveImage(tester);
    expect(aligns, isNot(contains(Alignment.centerLeft)));
    expect(aligns, isNot(contains(Alignment.centerRight)));

    await _pump(tester, 'foo', direction: TextDirection.rtl);
    expect(tester.getTopRight(_image).dx, 400);
  });
}
