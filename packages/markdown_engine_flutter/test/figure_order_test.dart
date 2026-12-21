import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart' show MethodCall, SystemChannels;
import 'package:flutter_test/flutter_test.dart';
import 'package:markdown_engine/markdown_engine.dart' show FigureBlockNode;
import 'package:markdown_engine_flutter/markdown_engine_flutter.dart';
import 'package:markdown_engine_flutter/src/controller.dart'
    show findAnchorBlockPath;
import 'package:markdown_engine_flutter/src/fast_text.dart'
    show FastMarkdownText;
import 'package:markdown_engine_flutter/src/flow_padding.dart';

/// A caption gap distinct from every other spacing in the view, so a
/// measured distance names the gap it comes from.
const double _gap = 21.0;
const double _padding = 12.0;
const double _border = 1.0;

const MarkdownThemeData _theme = MarkdownThemeData.light(
  chromeMetrics: MarkdownChromeMetrics(
    figureCaptionTopSpacing: _gap,
    figurePadding: _padding,
    cardBorderWidth: _border,
  ),
);

const MarkdownRenderOptions _rendered = MarkdownRenderOptions(
  copyTextStyle: MarkdownTextStyle.rendered,
);

/// The two configurations that draw a figure: the engine's `<figure>`
/// container, and under `.gfm()` a tight `<figure>` HTML block whose
/// resolved figure draws as a card.
final List<({String name, MarkdownOptions options, bool html})>
_configurations = <({String name, MarkdownOptions options, bool html})>[
  (name: 'MarkdownOptions()', options: const MarkdownOptions(), html: false),
  (name: '.gfm()', options: const MarkdownOptions.gfm(), html: true),
];

/// The configurations the anchor search reaches a figure's parts under: the
/// engine's `<figure>` container, and a `<figure>` written as HTML whose
/// parts are HTML blocks resolved with `resolveHtml`.
final List<({String name, MarkdownOptions options, bool html})>
_anchorConfigurations = <({String name, MarkdownOptions options, bool html})>[
  (name: 'MarkdownOptions()', options: const MarkdownOptions(), html: false),
  (
    name: '.github() with the engine tag set',
    options: const MarkdownOptions.github().copyWith(
      htmlTagSet: MarkdownHtmlTagSet.engine,
    ),
    html: true,
  ),
];

/// A figure holding [parts] in order, written for the configuration's parser:
/// each `Cap` is the caption, holding [caption]; an HTML comment stays as
/// written; every other part is a paragraph.
String _figure(
  List<String> parts, {
  required bool html,
  String caption = 'Cap',
}) {
  String part(String p) {
    if (p == 'Cap') {
      return '<figcaption>$caption</figcaption>';
    }
    if (p.startsWith('<!--') || !html) {
      return p;
    }
    return '<p>$p</p>';
  }

  if (html) {
    return '<figure>\n${parts.map(part).join('\n')}\n</figure>\n';
  }
  return '<figure>\n\n${parts.map(part).join('\n\n')}\n\n</figure>\n';
}

/// The one leaf drawing exactly [text].
Finder _leaf(String text) => find
    .byWidgetPredicate(
      (Widget w) =>
          (w is FastMarkdownText && w.plainText == text) ||
          (w is RichText && w.text.toPlainText() == text),
    )
    .first;

/// The one leaf whose text contains [text]: a paragraph holding an anchor
/// draws it as a placeholder beside its text.
Finder _leafContaining(String text) => find
    .byWidgetPredicate(
      (Widget w) =>
          (w is FastMarkdownText && w.plainText.contains(text)) ||
          (w is RichText && w.text.toPlainText().contains(text)),
    )
    .first;

/// The figure card: the one box decorated with a border.
Finder _card() => find.byWidgetPredicate(
  (Widget w) => w is MarkdownFlowPadding && w.decoration?.border != null,
);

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

Future<void> _pump(
  WidgetTester tester,
  String source,
  MarkdownOptions options, {
  FocusNode? focus,
}) async {
  await tester.binding.setSurfaceSize(const Size(800, 1200));
  addTearDown(() => tester.binding.setSurfaceSize(null));
  await tester.pumpWidget(
    MaterialApp(
      home: Scaffold(
        body: MarkdownView(
          source,
          options: options,
          theme: _theme,
          renderOptions: _rendered,
          focusNode: focus,
        ),
      ),
    ),
  );
  await tester.pumpAndSettle();
}

Future<String> _selectAllCopy(WidgetTester tester, FocusNode focus) async {
  focus.requestFocus();
  await tester.pump();
  Actions.invoke(
    focus.context!,
    const SelectAllTextIntent(SelectionChangedCause.keyboard),
  );
  await tester.pump();
  _copied = null;
  Actions.invoke(focus.context!, CopySelectionTextIntent.copy);
  await tester.pump();
  return _copied ?? '';
}

void main() {
  for (final c in _configurations) {
    group('under ${c.name}', () {
      // Mutations that must turn this red: `_buildFigureBlock` ignores
      // `captionPosition` (the caption draws below the body); the gap is
      // written before the caption only (a gap above the leading caption and
      // none between it and the body).
      testWidgets('a caption-first figure draws the caption above the body, '
          'with the caption gap between them and none above the caption', (
        WidgetTester tester,
      ) async {
        await _pump(
          tester,
          _figure(<String>['Cap', 'Body'], html: c.html),
          c.options,
        );
        expect(_card(), findsOneWidget, reason: 'the figure is a card');
        final Rect card = tester.getRect(_card());
        final Rect cap = tester.getRect(_leaf('Cap'));
        final Rect body = tester.getRect(_leaf('Body'));
        expect(cap.top - card.top, _padding + _border);
        expect(body.top - cap.bottom, _gap);
        expect(card.bottom - body.bottom, _padding + _border);
      });

      // Mutations that must turn this red: `_buildFigureBlock` ignores
      // `captionPosition`; the gap is written before the caption only (no
      // gap between the caption and the part after it).
      testWidgets('a caption-between figure draws the caption between the '
          'two parts, with the caption gap on both sides', (
        WidgetTester tester,
      ) async {
        await _pump(
          tester,
          _figure(<String>['One', 'Cap', 'Two'], html: c.html),
          c.options,
        );
        final Rect card = tester.getRect(_card());
        final Rect one = tester.getRect(_leaf('One'));
        final Rect cap = tester.getRect(_leaf('Cap'));
        final Rect two = tester.getRect(_leaf('Two'));
        expect(one.top - card.top, _padding + _border);
        expect(cap.top - one.bottom, _gap);
        expect(two.top - cap.bottom, _gap);
        expect(card.bottom - two.bottom, _padding + _border);
      });

      testWidgets('a caption-last figure keeps the caption gap above the '
          'caption and none below it', (WidgetTester tester) async {
        await _pump(
          tester,
          _figure(<String>['Body', 'Cap'], html: c.html),
          c.options,
        );
        final Rect card = tester.getRect(_card());
        final Rect body = tester.getRect(_leaf('Body'));
        final Rect cap = tester.getRect(_leaf('Cap'));
        expect(cap.top - body.bottom, _gap);
        expect(card.bottom - cap.bottom, _padding + _border);
      });

      // Mutation that must turn this red: `_figureRunDraws` holds for any
      // run that has a block (`run.isNotEmpty`), whether or not
      // `isVisuallyEmptyBlock` holds for it, so an HTML comment beside the
      // caption puts the caption gap between the caption and nothing drawn.
      // The engine's container keeps the comment as a child; a `<figure>`
      // HTML block's fragment drops it, so there the figure holds only the
      // parts that draw.
      testWidgets('a part that draws nothing takes no caption gap beside the '
          'caption', (WidgetTester tester) async {
        await _pump(
          tester,
          _figure(<String>['<!-- c -->', 'Cap', 'Body'], html: c.html),
          c.options,
        );
        Rect card = tester.getRect(_card());
        Rect cap = tester.getRect(_leaf('Cap'));
        final Rect body = tester.getRect(_leaf('Body'));
        expect(
          cap.top - card.top,
          _padding + _border,
          reason: 'a comment before the caption draws no gap above it',
        );
        expect(body.top - cap.bottom, _gap);

        await _pump(
          tester,
          _figure(<String>['One', 'Cap', '<!-- c -->'], html: c.html),
          c.options,
        );
        card = tester.getRect(_card());
        cap = tester.getRect(_leaf('Cap'));
        final Rect one = tester.getRect(_leaf('One'));
        expect(cap.top - one.bottom, _gap);
        expect(
          card.bottom - cap.bottom,
          _padding + _border,
          reason: 'a comment after the caption draws no gap below it',
        );
      });

      // Mutation that must turn this red: the rendered-text walk visits the
      // children before the caption.
      testWidgets('Select All copies the parts in source order', (
        WidgetTester tester,
      ) async {
        _mockClipboard();
        final FocusNode focus = FocusNode();
        addTearDown(focus.dispose);
        await _pump(
          tester,
          _figure(<String>['One', 'Cap', 'Two'], html: c.html),
          c.options,
          focus: focus,
        );
        expect(await _selectAllCopy(tester, focus), 'One\nCap\nTwo');
        await _pump(
          tester,
          _figure(<String>['Cap', 'Body'], html: c.html),
          c.options,
          focus: focus,
        );
        expect(await _selectAllCopy(tester, focus), 'Cap\nBody');
      });
    });
  }

  // The anchor search reads an HTML block's fragment only with `resolveHtml`
  // on, so the HTML form runs under the GitHub preset with the engine tag
  // set, where a `<figure>` written as one HTML block resolves to a figure
  // that holds its parts.
  for (final c in _anchorConfigurations) {
    group('anchors in a figure under ${c.name}', () {
      const Size viewport = Size(600.0, 300.0);
      final String spacers = <String>[
        for (int i = 0; i < 30; i++) 'Before $i.\n\n',
      ].join();

      // Mutation that must turn this red: `_anchorPathInBlock` searches the
      // caption before the children (the caption-last figure's anchor resolves
      // to the caption, after the child that defines it first).
      testWidgets('scrollToAnchor goes to the part that defines the anchor '
          'first in source order', (WidgetTester tester) async {
        for (final ({String name, List<String> parts, bool captionFirst}) f
            in <({String name, List<String> parts, bool captionFirst})>[
              (
                name: 'caption last',
                parts: <String>['<a id="x"></a>Body', 'Cap'],
                captionFirst: false,
              ),
              (
                name: 'caption first',
                parts: <String>['Cap', '<a id="x"></a>Body'],
                captionFirst: true,
              ),
            ]) {
          final String figure = _figure(
            f.parts,
            html: c.html,
            caption: '<a id="x"></a>Cap',
          );
          final MarkdownController controller = MarkdownController();
          final ScrollController scroll = ScrollController();
          await tester.pumpWidget(
            MaterialApp(
              home: Scaffold(
                body: Align(
                  alignment: Alignment.topLeft,
                  child: SizedBox(
                    width: viewport.width,
                    height: viewport.height,
                    child: MarkdownView(
                      '$spacers$figure\n${spacers.replaceAll('Before', 'After')}',
                      options: c.options,
                      theme: _theme,
                      controller: controller,
                      scrollController: scroll,
                      selectable: false,
                    ),
                  ),
                ),
              ),
            ),
          );
          await tester.pumpAndSettle();
          final List<MarkdownBlockNode>? path = findAnchorBlockPath(
            controller,
            'x',
          );
          expect(path, isNotNull, reason: f.name);
          // The path from the figure: an HTML block that resolves to it
          // comes first when the figure is written as HTML.
          final List<MarkdownBlockNode> inFigure =
              c.html && path!.first is HtmlBlockNode ? path.sublist(1) : path!;
          expect(inFigure.first, isA<FigureBlockNode>(), reason: f.name);
          expect(
            inFigure.last,
            f.captionFirst
                ? same(inFigure.first)
                : isNot(isA<FigureBlockNode>()),
            reason:
                '${f.name}: the caption is the figure itself, a child is '
                'a later step of the path',
          );

          final Future<bool> jump = controller.scrollToAnchor(
            'x',
            duration: Duration.zero,
          );
          await tester.pumpAndSettle();
          expect(await jump, isTrue, reason: f.name);
          final RenderBox first = tester.renderObject<RenderBox>(
            _leafContaining(f.captionFirst ? 'Cap' : 'Body'),
          );
          final RenderBox second = tester.renderObject<RenderBox>(
            _leafContaining(f.captionFirst ? 'Body' : 'Cap'),
          );
          final double firstTop = RenderAbstractViewport.of(first)
              .getOffsetToReveal(first, 0.0)
              .offset;
          final double secondTop = RenderAbstractViewport.of(second)
              .getOffsetToReveal(second, 0.0)
              .offset;
          expect(
            scroll.offset,
            inInclusiveRange(
              firstTop - _padding - _border - 1.0,
              firstTop + first.size.height,
            ),
            reason:
                '${f.name}: the jump lands on the first part in source order',
          );
          expect(scroll.offset, lessThan(secondTop), reason: f.name);

          await tester.pumpWidget(const SizedBox());
          controller.dispose();
          scroll.dispose();
        }
      });
    });
  }
}
