import 'dart:ui' as ui show TextBox;

import 'package:flutter/gestures.dart' show GestureRecognizer;
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:markdown_engine_flutter/markdown_engine_flutter.dart';
import 'package:markdown_engine_flutter/src/inline_controls.dart'
    show
        InlineControlKind,
        InlineControlScope,
        InlineRunControl,
        debugInlineControlFocusNodeCount,
        debugResetInlineControlFocusNodeCount,
        maxControlsPerParagraph;

/// One `onTapLink` call: the destination and the title.
typedef _Tap = (String destination, String? title);

/// The address of a remote image the views hold back until it is approved.
const String _remote = 'https://x.example/i.png';

/// The debug label of the focus node an `_InlineLink` allocates.
const String _inlineLinkFocus = 'Markdown link';

/// Delegates recording every `onTapLink` call in [taps].
MarkdownBuilderDelegates _recording(
  List<_Tap> taps, {
  MarkdownImagePolicy imagePolicy = MarkdownImagePolicy.block,
  MarkdownImageRequestBuilder? imageRequestBuilder,
  MarkdownMathInlineBuilder? mathInlineBuilder,
}) => MarkdownBuilderDelegates(
  onTapLink: (String destination, String? title) =>
      taps.add((destination, title)),
  imagePolicy: imagePolicy,
  imageRequestBuilder: imageRequestBuilder,
  mathInlineBuilder: mathInlineBuilder,
);

/// Pumps [source] in a [MarkdownView] [width] wide at the top left.
Future<void> _pump(
  WidgetTester tester,
  String source, {
  MarkdownOptions options = const MarkdownOptions(),
  MarkdownBuilderDelegates delegates = const MarkdownBuilderDelegates(),
  double width = 400,
}) async {
  await tester.pumpWidget(
    MaterialApp(
      home: Scaffold(
        body: Align(
          alignment: Alignment.topLeft,
          child: SizedBox(
            width: width,
            height: 600,
            child: MarkdownView(
              source,
              options: options,
              delegates: delegates,
              selectable: false,
            ),
          ),
        ),
      ),
    ),
  );
  await tester.pumpAndSettle();
}

/// Every control of every paragraph on screen, in tree order.
List<InlineRunControl> _controls(WidgetTester tester) => <InlineRunControl>[
  for (final InlineControlScope scope in tester.widgetList<InlineControlScope>(
    find.byType(InlineControlScope),
  ))
    ...scope.tables.controls,
];

/// The [InlineControlKind.link] controls of [_controls].
List<InlineRunControl> _linkControls(WidgetTester tester) => <InlineRunControl>[
  for (final InlineRunControl control in _controls(tester))
    if (control.kind == InlineControlKind.link) control,
];

/// The name of the node holding primary focus: a text-run control's id, or
/// [_inlineLinkFocus] for a widget link's own node.
String? _focusName() => FocusManager.instance.primaryFocus?.debugLabel;

/// Presses Tab [count] times and names the node focused after each press.
Future<List<String?>> _tabs(WidgetTester tester, int count) async {
  final List<String?> names = <String?>[];
  for (int i = 0; i < count; i++) {
    await tester.sendKeyEvent(LogicalKeyboardKey.tab);
    await tester.pump();
    names.add(_focusName());
  }
  return names;
}

/// The kind a focus name stands for: `link`, `footnoteRef` or `widget`.
String? _stopKind(String? name) => name == null
    ? null
    : name == _inlineLinkFocus
    ? 'widget'
    : name.substring(0, name.indexOf(':'));

/// The number of distinct nodes Tab reaches in [presses] presses.
Future<int> _tabStopCount(WidgetTester tester, {int presses = 6}) async {
  final Set<FocusNode> stops = <FocusNode>{};
  for (int i = 0; i < presses; i++) {
    await tester.sendKeyEvent(LogicalKeyboardKey.tab);
    await tester.pump();
    final FocusNode? focused = FocusManager.instance.primaryFocus;
    if (focused != null) {
      stops.add(focused);
    }
  }
  return stops.length;
}

/// The outermost paragraph whose text contains [text].
RenderParagraph _paragraphWith(WidgetTester tester, String text) =>
    tester.allRenderObjects.whereType<RenderParagraph>().firstWhere(
      (RenderParagraph p) =>
          p.text.toPlainText(includeSemanticsLabels: false).contains(text),
    );

SemanticsNode _semanticsRoot(WidgetTester tester) => tester
    .renderObject(find.byType(MaterialApp))
    .owner!
    .semanticsOwner!
    .rootSemanticsNode!;

/// Every semantics node below the root, depth first.
List<SemanticsNode> _allNodes(WidgetTester tester) {
  final List<SemanticsNode> out = <SemanticsNode>[];
  bool visit(SemanticsNode node) {
    out.add(node);
    node.visitChildren(visit);
    return true;
  }

  _semanticsRoot(tester).visitChildren(visit);
  return out;
}

List<SemanticsNode> _linkNodes(WidgetTester tester) => <SemanticsNode>[
  for (final SemanticsNode node in _allNodes(tester))
    if (node.getSemanticsData().flagsCollection.isLink) node,
];

SemanticsNode _nodeLabelled(WidgetTester tester, String label) => _allNodes(
  tester,
).singleWhere((SemanticsNode node) => node.getSemanticsData().label == label);

/// The labels of [node]'s direct children, in order.
List<String> _childLabels(SemanticsNode node) {
  final List<String> labels = <String>[];
  node.visitChildren((SemanticsNode child) {
    labels.add(child.getSemanticsData().label);
    return true;
  });
  return labels;
}

bool _isInside(SemanticsNode node, SemanticsNode ancestor) {
  for (SemanticsNode? p = node.parent; p != null; p = p.parent) {
    if (identical(p, ancestor)) {
      return true;
    }
  }
  return false;
}

/// The outer rectangles of the stroked rounded rectangles [paragraph]
/// paints, in paint order.
List<Rect> _ringRects(RenderParagraph paragraph) {
  final List<Rect> rings = <Rect>[];
  expect(
    paragraph,
    paints..everything((Symbol method, List<dynamic> arguments) {
      if (method == #drawRRect &&
          (arguments[1] as Paint).style == PaintingStyle.stroke) {
        rings.add((arguments[0] as RRect).outerRect);
      }
      return true;
    }),
  );
  return rings;
}

void main() {
  group('link focus', () {
    // Mutation: record no link control (Tab reaches no link and Enter calls
    // nothing).
    testWidgets('Tab moves through the links in order, Enter and Space '
        'follow the focused one, and its node is a focused link', (
      WidgetTester tester,
    ) async {
      final List<_Tap> taps = <_Tap>[];
      await _pump(tester, '[a](u) text [b](v)', delegates: _recording(taps));

      expect(
        _linkControls(tester).map((InlineRunControl c) => (c.start, c.end)),
        <(int, int)>[(0, 1), (7, 8)],
      );
      expect(
        _nodeLabelled(tester, 'a'),
        isSemantics(isLink: true, isFocusable: true, isFocused: false),
      );

      await _tabs(tester, 1);
      expect(_focusName(), startsWith('link:u'));
      expect(
        _nodeLabelled(tester, 'a'),
        isSemantics(isLink: true, isFocusable: true, isFocused: true),
      );
      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      await tester.pump();
      expect(taps, <_Tap>[('u', null)]);

      await _tabs(tester, 1);
      expect(_focusName(), startsWith('link:v'));
      expect(
        _nodeLabelled(tester, 'b'),
        isSemantics(isLink: true, isFocusable: true, isFocused: true),
      );
      await tester.sendKeyEvent(LogicalKeyboardKey.space);
      await tester.pump();
      expect(taps, <_Tap>[('u', null), ('v', null)]);
    });

    // Mutations: paint the ring around the range's bounds (one rectangle over
    // the text between the lines); take the traversal rectangle from the
    // range's bounds (the wrapped link, whose bounds start at the left edge,
    // comes before the link earlier on its first line).
    testWidgets('a wrapped link is ringed per line box and is reached after '
        'the link before it on its first line', (WidgetTester tester) async {
      final List<_Tap> taps = <_Tap>[];
      await _pump(
        tester,
        'Go [a](u) to [alpha beta gamma](v) end',
        delegates: _recording(taps),
        width: 300,
      );
      final RenderParagraph paragraph = _paragraphWith(tester, 'alpha');
      final InlineRunControl wrapped = _linkControls(tester)
          .singleWhere((InlineRunControl c) => c.id.startsWith('link:v'));
      final List<ui.TextBox> boxes = paragraph.getBoxesForSelection(
        TextSelection(baseOffset: wrapped.start, extentOffset: wrapped.end),
      );
      expect(boxes, hasLength(2), reason: 'the link wraps onto a second line');
      expect(_ringRects(paragraph), isEmpty);

      expect(await _tabs(tester, 2), <Matcher>[
        startsWith('link:u'),
        startsWith('link:v'),
      ]);
      await tester.pump();
      expect(_ringRects(paragraph), <Rect>[
        for (final ui.TextBox box in boxes) box.toRect().inflate(1.0),
      ]);
    });
  });

  group('actionless links', () {
    // Mutation: record a link control without an action (a scope mounts).
    testWidgets('a link without an action has no focus node and no control '
        'scope; with onTapLink it has one focus node', (
      WidgetTester tester,
    ) async {
      debugResetInlineControlFocusNodeCount();
      addTearDown(debugResetInlineControlFocusNodeCount);
      await _pump(tester, '[a](https://x.example)');
      expect(debugInlineControlFocusNodeCount, 0);
      expect(find.byType(InlineControlScope), findsNothing);

      await tester.pumpWidget(const SizedBox());
      debugResetInlineControlFocusNodeCount();
      await _pump(
        tester,
        '[a](https://x.example)',
        delegates: _recording(<_Tap>[]),
      );
      expect(debugInlineControlFocusNodeCount, 1);
      expect(find.byType(InlineControlScope), findsOneWidget);
    });
  });

  group('one Tab stop per link', () {
    // Mutation: keep the inline widget link's own focus node inside a link
    // the text run controls (a second stop on the keycap).
    testWidgets('a link holding text and a keycap is one stop and one link '
        'node holding the keycap, and a tap on the keycap follows it', (
      WidgetTester tester,
    ) async {
      final List<_Tap> taps = <_Tap>[];
      await _pump(
        tester,
        '[Click <kbd>K</kbd>](u)',
        delegates: _recording(taps),
      );
      expect(_linkControls(tester), hasLength(1));
      final List<SemanticsNode> links = _linkNodes(tester);
      expect(links, hasLength(1));
      expect(_isInside(_nodeLabelled(tester, 'Key K'), links.single), isTrue);
      // Mutation: drop the placeholders from the link label (the link is
      // named `Click ` without its keycap).
      expect(links.single.getSemanticsData().label, 'Click Key K');
      expect(await _tabStopCount(tester), 1);
      expect(_stopKind(_focusName()), 'link');

      await tester.tap(
        find.byWidgetPredicate(
          (Widget w) => w is Semantics && w.properties.label == 'Key K',
        ),
      );
      await tester.pump();
      expect(taps, <_Tap>[('u', null)]);
    });

    // Mutation: record a link control for a link whose content is one inline
    // widget (the stop is a text-run control, not the widget link's node).
    testWidgets('a link around one image keeps the widget link and its focus '
        'node', (WidgetTester tester) async {
      await _pump(tester, '[![i](a.png)](u)', delegates: _recording(<_Tap>[]));
      expect(_linkControls(tester), isEmpty);
      expect(_linkNodes(tester), hasLength(1));
      expect(await _tabStopCount(tester), 1);
      expect(_focusName(), _inlineLinkFocus);
    });

    // Mutation: record no control for a link whose content is two inline
    // widgets (each keycap's widget link is a stop of its own).
    testWidgets('a link around two keycaps is one stop and one link node', (
      WidgetTester tester,
    ) async {
      await _pump(
        tester,
        '[<kbd>A</kbd><kbd>B</kbd>](u)',
        delegates: _recording(<_Tap>[]),
      );
      expect(_linkControls(tester), hasLength(1));
      final List<SemanticsNode> links = _linkNodes(tester);
      expect(links, hasLength(1));
      expect(_isInside(_nodeLabelled(tester, 'Key A'), links.single), isTrue);
      expect(_isInside(_nodeLabelled(tester, 'Key B'), links.single), isTrue);
      // Mutation: drop the placeholders from the link label (a focusable
      // link with an empty name).
      expect(links.single.getSemanticsData().label, 'Key A Key B');
      expect(await _tabStopCount(tester), 1);
      expect(_stopKind(_focusName()), 'link');
    });

    // Mutation: keep the inline widget link's own focus node inside a link
    // the text run controls (the image is a second stop, outside the link's
    // node).
    testWidgets('a link holding text and an inline image is one stop', (
      WidgetTester tester,
    ) async {
      await _pump(
        tester,
        '[text <img align=left src=a.png>](u)',
        options: const MarkdownOptions.github(),
        delegates: _recording(<_Tap>[]),
      );
      expect(_linkControls(tester), hasLength(1));
      final List<SemanticsNode> links = _linkNodes(tester);
      expect(links, hasLength(1));
      expect(
        _isInside(_nodeLabelled(tester, 'Local image'), links.single),
        isTrue,
      );
      expect(await _tabStopCount(tester), 1);
      expect(_stopKind(_focusName()), 'link');
    });

    // Mutation: own a node for every slice with a recognizer inside a link
    // (the bold letter and the rest of the word are two pieces).
    testWidgets('a link of styled text and a keycap holds its text as one '
        'plain piece beside the keycap', (WidgetTester tester) async {
      await _pump(
        tester,
        '[**S**ee <kbd>K</kbd>](u)',
        delegates: _recording(<_Tap>[]),
      );
      final List<SemanticsNode> links = _linkNodes(tester);
      expect(links, hasLength(1));
      expect(_childLabels(links.single), <String>['See ', 'Key K']);
    });

    // Mutation: apply a formula span's recognizer to its node inside a link
    // (the formula's node is a second link with the link's tap).
    testWidgets('a formula span with an identifier inside a link holding a '
        'keycap is a node inside the link node with no tap of its own', (
      WidgetTester tester,
    ) async {
      await _pump(
        tester,
        r'[see $x$ <kbd>K</kbd>](u)',
        options: const MarkdownOptions(math: true),
        delegates: _recording(
          <_Tap>[],
          mathInlineBuilder:
              (
                BuildContext context,
                MathInlineNode node,
                TextStyle style,
                GestureRecognizer? linkRecognizer,
              ) => TextSpan(
                text: node.latex,
                semanticsIdentifier: 'formula',
                recognizer: linkRecognizer,
              ),
        ),
      );
      final List<SemanticsNode> links = _linkNodes(tester);
      expect(links, hasLength(1));
      final SemanticsNode formula = _allNodes(tester).singleWhere(
        (SemanticsNode node) => node.getSemanticsData().identifier == 'formula',
      );
      expect(_isInside(formula, links.single), isTrue);
      expect(formula, isSemantics(label: 'x', hasTapAction: false));
    });

    // Mutation: do not split the link at the footnote reference (two stops,
    // the reference inside the link's range).
    testWidgets('a footnote reference splits its link: link piece, '
        'reference, link piece', (WidgetTester tester) async {
      await _pump(
        tester,
        '[a [^1] b](u)\n\n[^1]: Note.\n',
        delegates: _recording(<_Tap>[]),
      );
      expect((await _tabs(tester, 3)).map(_stopKind), <String>[
        'link',
        'footnoteRef',
        'link',
      ]);
      final List<InlineRunControl> pieces = _linkControls(tester);
      expect(pieces, hasLength(2));
      expect(pieces.first.id, isNot(pieces.last.id));
    });

    // Mutation: do not split the link at the held-back card (one link stop,
    // then the card).
    testWidgets('a held-back image card is its own stop between the link '
        'pieces', (WidgetTester tester) async {
      await _pump(
        tester,
        '[a ![i]($_remote) b](u)',
        delegates: _recording(<_Tap>[], imagePolicy: MarkdownImagePolicy.ask),
      );
      expect(find.text('Load remote images'), findsOneWidget);
      expect((await _tabs(tester, 3)).map(_stopKind), <String>[
        'link',
        'widget',
        'link',
      ]);
    });
  });

  group('control cap', () {
    // Mutations: no cap (every link allocates a focus node); drop the
    // recognizer past the cap (the tap calls nothing).
    testWidgets('10,000 links allocate 1,024 focus nodes and the 5,000th '
        'still follows a tap', (WidgetTester tester) async {
      debugResetInlineControlFocusNodeCount();
      addTearDown(debugResetInlineControlFocusNodeCount);
      final List<_Tap> taps = <_Tap>[];
      await _pump(
        tester,
        <String>[for (int i = 0; i < 10000; i++) '[a](u$i)'].join(' '),
        delegates: _recording(taps),
      );
      expect(debugInlineControlFocusNodeCount, maxControlsPerParagraph);
      final List<InlineRunControl> links = _linkControls(tester);
      expect(links, hasLength(10000));
      final InlineRunControl target = links[4999];
      final RenderParagraph paragraph = _paragraphWith(tester, 'a a a');
      Rect firstBox() => paragraph
          .getBoxesForSelection(
            TextSelection(baseOffset: target.start, extentOffset: target.end),
          )
          .first
          .toRect();
      paragraph.showOnScreen(rect: firstBox());
      await tester.pumpAndSettle();
      await tester.tapAt(paragraph.localToGlobal(firstBox().center));
      await tester.pump();
      expect(taps, <_Tap>[('u4999', null)]);
    });
  });

  group('abbreviation inside a link', () {
    // Mutations: a long-press recognizer on the abbreviation's span (the tap
    // on the abbreviation calls nothing); split the link into sibling nodes
    // at the abbreviation (the abbreviation's node is not inside the link's
    // node).
    testWidgets('a tap on the abbreviation follows the link, and the link '
        'node holds the abbreviation node', (WidgetTester tester) async {
      final List<_Tap> taps = <_Tap>[];
      await _pump(
        tester,
        '[See <abbr title="HyperText">HTML</abbr>](u)',
        // GitHub's tag allowlist drops `<abbr>`; the engine's keeps it.
        options: const MarkdownOptions.github().copyWith(
          htmlTagSet: MarkdownHtmlTagSet.engine,
        ),
        delegates: _recording(taps),
      );
      final List<SemanticsNode> links = _linkNodes(tester);
      expect(links, hasLength(1));
      expect(links.single.getSemanticsData().label, 'See HTML');
      expect(
        links.single,
        isSemantics(isLink: true, isFocusable: true, isFocused: false),
      );
      final SemanticsNode abbr = _nodeLabelled(tester, 'HTML');
      expect(abbr.getSemanticsData().tooltip, 'HyperText');
      expect(_isInside(abbr, links.single), isTrue);

      final RenderParagraph paragraph = _paragraphWith(tester, 'See HTML');
      final Rect box = paragraph
          .getBoxesForSelection(
            const TextSelection(baseOffset: 4, extentOffset: 8),
          )
          .first
          .toRect();
      await tester.tapAt(paragraph.localToGlobal(box.center));
      await tester.pump();
      expect(taps, <_Tap>[('u', null)]);
    });
  });

  group('held-back reading agrees', () {
    // Mutation: decide "held back" at span build from the image's address
    // alone (the request builder's widget replaces the card, yet the link
    // splits).
    testWidgets('the span build splits the link exactly when the widget '
        'build draws the held-back card', (WidgetTester tester) async {
      for (final MarkdownImageRequestBuilder? builder
          in <MarkdownImageRequestBuilder?>[
            null,
            (BuildContext context, MarkdownImageRequest request) =>
                const SizedBox(width: 12, height: 12),
          ]) {
        await tester.pumpWidget(const SizedBox());
        await _pump(
          tester,
          '[a ![i]($_remote) b](u)',
          delegates: _recording(
            <_Tap>[],
            imagePolicy: MarkdownImagePolicy.ask,
            imageRequestBuilder: builder,
          ),
        );
        final bool widgetHeldBack = find
            .text('Load remote images')
            .evaluate()
            .isNotEmpty;
        final bool spanHeldBack = _linkControls(tester).length == 2;
        expect(widgetHeldBack, builder == null);
        expect(spanHeldBack, widgetHeldBack);
      }
    });
  });
}
