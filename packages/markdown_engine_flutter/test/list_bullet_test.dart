// Unordered list markers paint one painter per marker key, owned by the
// host, on the same pixels and with the same layout as a marker built as a
// text leaf of its own.
//
// Each test names the mutation that fails it.
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/gestures.dart' show HitTestEntry, HitTestResult;
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart' show RenderRepaintBoundary;
import 'package:flutter_test/flutter_test.dart';
import 'package:markdown_engine_flutter/markdown_engine_flutter.dart';
import 'package:markdown_engine_flutter/src/fast_text.dart'
    show FastMarkdownText, MarkdownParagraphLeaf;
import 'package:markdown_engine_flutter/src/list_bullet.dart';

const IncrementalMarkdownParser _parser = IncrementalMarkdownParser();

String _list(int n) =>
    <String>[for (int i = 0; i < n; i++) '- Item $i text'].join('\n');

/// The marker as a text leaf of its own, as a host without a painter cache
/// builds it.
Widget _textMarker(ListMarkerKey k) => SelectionContainer.disabled(
  child: ExcludeSemantics(
    child: SizedBox(
      width: k.width,
      child: FastMarkdownText(
        span: TextSpan(text: k.glyph, style: k.style),
        plainText: k.glyph,
        effectiveStyle: k.style,
        resolvedTextAlign: TextAlign.center,
        resolvedTextDirection: k.textDirection,
        resolvedTextScaler: k.textScaler,
        resolvedLocale: k.locale,
        selectionRegistrar: null,
        findable: false,
      ),
    ),
  ),
);

Future<Uint8List> _pixels(WidgetTester tester, GlobalKey key) async {
  final RenderRepaintBoundary boundary =
      key.currentContext!.findRenderObject()! as RenderRepaintBoundary;
  final ByteData? bytes = await tester.runAsync<ByteData?>(() async {
    final ui.Image image = await boundary.toImage(pixelRatio: 2);
    final ByteData? data = await image.toByteData();
    image.dispose();
    return data;
  });
  return bytes!.buffer.asUint8List();
}

Widget _host(MarkdownDocument doc, {MarkdownThemeData? theme}) => MaterialApp(
  home: Scaffold(
    body: SizedBox(
      width: 800,
      height: 600,
      child: MarkdownView.document(
        document: doc,
        theme: theme,
        cacheExtent: 100000,
        renderOptions: const MarkdownRenderOptions(
          virtualizeContainerItems: false,
        ),
      ),
    ),
  ),
);

ListMarkerPainters _painters(WidgetTester tester) => tester
    .widgetList<MarkdownListBullet>(find.byType(MarkdownListBullet))
    .first
    .painters;

void main() {
  // Mutation: centre the glyph by its own width (lay the painter out
  // unconstrained and paint it at half the spare width) instead of laying it
  // out in the marker column as the text leaf does.
  testWidgets('a bullet paints the pixels, size and baseline of the text '
      'leaf for the marker, at every depth, in RTL and at a 2.0 text scale', (
    WidgetTester tester,
  ) async {
    final ListMarkerPainters painters = ListMarkerPainters();
    addTearDown(painters.clear);
    for (final String glyph in <String>['•', '◦', '▪']) {
      for (final TextDirection dir in TextDirection.values) {
        for (final double scale in <double>[1, 2]) {
          final ListMarkerKey k = ListMarkerKey(
            glyph: glyph,
            style: const TextStyle(
              fontSize: 16,
              height: 1.6,
              color: Color(0xFF57606A),
            ),
            width: 20,
            textDirection: dir,
            textScaler: TextScaler.linear(scale),
            locale: null,
          );
          final List<Uint8List> images = <Uint8List>[];
          final List<Size> sizes = <Size>[];
          final List<double?> baselines = <double?>[];
          final List<Size> intrinsic = <Size>[];
          for (final bool leaf in <bool>[false, true]) {
            final GlobalKey boundary = GlobalKey();
            final GlobalKey marker = GlobalKey();
            await tester.pumpWidget(
              Directionality(
                textDirection: dir,
                child: Align(
                  alignment: Alignment.topLeft,
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    children: <Widget>[
                      RepaintBoundary(
                        key: boundary,
                        child: ColoredBox(
                          color: const Color(0xFFFFFFFF),
                          child: Row(
                            mainAxisSize: MainAxisSize.min,
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: <Widget>[
                              KeyedSubtree(
                                key: marker,
                                child: leaf
                                    ? MarkdownListBullet(
                                        markerKey: k,
                                        painters: painters,
                                      )
                                    : _textMarker(k),
                              ),
                            ],
                          ),
                        ),
                      ),
                      IntrinsicHeight(
                        child: Row(
                          crossAxisAlignment: CrossAxisAlignment.baseline,
                          textBaseline: TextBaseline.alphabetic,
                          children: <Widget>[
                            leaf
                                ? MarkdownListBullet(
                                    markerKey: k,
                                    painters: painters,
                                  )
                                : _textMarker(k),
                            const Text('x'),
                          ],
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            );
            final RenderBox box =
                marker.currentContext!.findRenderObject()! as RenderBox;
            sizes.add(box.size);
            baselines.add(tester.getTopLeft(find.text('x')).dy);
            intrinsic.add(tester.getSize(find.byType(IntrinsicHeight)));
            images.add(await _pixels(tester, boundary));
          }
          final String why = '$glyph $dir x$scale';
          expect(sizes[1], sizes[0], reason: why);
          expect(baselines[1], baselines[0], reason: why);
          expect(intrinsic[1], intrinsic[0], reason: why);
          expect(images[1], images[0], reason: why);
        }
      }
    }
  });

  // Mutation: create a painter on every request (no cache), so each bullet
  // lays out its own.
  testWidgets('a 71-item list lays out 71 text leaves and one marker '
      'painter', (WidgetTester tester) async {
    await tester.pumpWidget(_host(const MarkdownEngine().parse(_list(71))));
    expect(find.byType(MarkdownParagraphLeaf), findsNWidgets(71));
    expect(find.byType(MarkdownListBullet), findsNWidgets(71));
    expect(_painters(tester).debugPainterCount, 1);
  });

  // Mutation: compare the marker key by identity in the render object's
  // setter, so every rebuilt bullet lays out again.
  testWidgets('a key in a list item lays out no bullet, and 30 keys keep one '
      'painter', (WidgetTester tester) async {
    final String src = _list(20);
    IncrementalParseResult r = _parser.parseIncremental(src);
    await tester.pumpWidget(_host(r.document));
    final List<RenderObject> before = tester
        .renderObjectList(find.byType(MarkdownListBullet))
        .toList();
    for (int k = 0; k < 30; k++) {
      final int at = r.document.source.indexOf('Item 7') + 'Item 7'.length;
      final int layouts = RenderMarkdownListBullet.debugLayoutCount;
      r = _parser.parseIncremental(
        '${r.document.source.substring(0, at)}x'
        '${r.document.source.substring(at)}',
        previousResult: r,
        editStartOffset: at,
        editOldEndOffset: at,
        editNewEndOffset: at + 1,
      );
      await tester.pumpWidget(_host(r.document));
      expect(RenderMarkdownListBullet.debugLayoutCount, layouts);
    }
    expect(
      tester.renderObjectList(find.byType(MarkdownListBullet)).toList(),
      before,
    );
    expect(_painters(tester).debugPainterCount, 1);
  });

  // Mutation: leave the painters alone in the host's `_clearPerBlockCache`.
  testWidgets('a theme toggle replaces the painters once, and disposing the '
      'view disposes them', (WidgetTester tester) async {
    final MarkdownDocument doc = const MarkdownEngine().parse(_list(10));
    await tester.pumpWidget(_host(doc, theme: MarkdownThemeData.light()));
    final ListMarkerPainters painters = _painters(tester);
    expect(painters.debugPainterCount, 1);
    await tester.pumpWidget(_host(doc, theme: MarkdownThemeData.dark()));
    expect(identical(_painters(tester), painters), isTrue);
    expect(painters.debugPainterCount, 1);
    await tester.pumpWidget(const SizedBox.shrink());
    expect(painters.debugPainterCount, 0);
  });

  // Mutation: give the bullet a semantics label (add a
  // `describeSemanticsConfiguration` naming the glyph).
  testWidgets('a bullet adds no semantics node and no selectable text', (
    WidgetTester tester,
  ) async {
    final SemanticsHandle semantics = tester.ensureSemantics();
    await tester.pumpWidget(
      _host(const MarkdownEngine().parse('- one\n- two\n- three\n')),
    );
    expect(find.bySemanticsLabel(RegExp('[•◦▪]')), findsNothing);
    expect(find.bySemanticsLabel(RegExp('one')), findsWidgets);
    final Offset centre = tester.getCenter(
      find.byType(MarkdownListBullet).first,
    );
    final HitTestResult hit = tester.hitTestOnBinding(centre);
    expect(
      hit.path.any((HitTestEntry e) => e.target is RenderMarkdownListBullet),
      isTrue,
    );
    semantics.dispose();
  });
}
