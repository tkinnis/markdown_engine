import 'dart:ui' as ui show TextBox;

import 'package:flutter/gestures.dart' show GestureRecognizer;
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:markdown_engine_flutter/markdown_engine_flutter.dart';
import 'package:markdown_engine_flutter/src/block_renderer.dart'
    show MarkdownBlockLinkTarget;
import 'package:markdown_engine_flutter/src/fast_text.dart'
    show MarkdownTextLeaf;
import 'package:markdown_engine_flutter/src/inline_controls.dart'
    show
        InlineControlKind,
        InlineControlScope,
        InlineRunControl,
        debugInlineControlFocusNodeCount,
        debugResetInlineControlFocusNodeCount,
        maxControlsPerParagraph;
import 'package:markdown_engine_flutter/src/inline_renderer.dart'
    show MarkdownInteractiveAction;

/// One `onTapLink` call: the destination and the title.
typedef _Tap = (String destination, String? title);

/// The address of a remote image the views hold back until it is approved.
const String _remote = 'https://x.example/i.png';

/// The debug label of the focus node an `_InlineLink` allocates.
const String _inlineLinkFocus = 'Markdown link';

/// The debug label of the focus node a block link target allocates.
const String _blockLinkFocus = 'Markdown block link';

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

/// The distinct nodes Tab reaches in [presses] presses, in the order it
/// first reaches them, leaving out the route's focus scope, which holds
/// focus when nothing else can.
Future<List<FocusNode>> _tabStops(
  WidgetTester tester, {
  int presses = 6,
}) async {
  final List<FocusNode> stops = <FocusNode>[];
  for (int i = 0; i < presses; i++) {
    await tester.sendKeyEvent(LogicalKeyboardKey.tab);
    await tester.pump();
    final FocusNode? focused = FocusManager.instance.primaryFocus;
    if (focused != null &&
        focused is! FocusScopeNode &&
        !stops.contains(focused)) {
      stops.add(focused);
    }
  }
  return stops;
}

/// The number of distinct nodes Tab reaches in [presses] presses.
Future<int> _tabStopCount(WidgetTester tester, {int presses = 6}) async =>
    (await _tabStops(tester, presses: presses)).length;

/// The number of distinct block link targets Tab reaches in six presses.
Future<int> _blockLinkStopCount(WidgetTester tester) async => <FocusNode>[
  for (final FocusNode node in await _tabStops(tester))
    if (node.debugLabel == _blockLinkFocus) node,
].length;

/// Presses Tab until a block link target holds focus.
Future<void> _focusBlockLink(WidgetTester tester) async {
  for (int i = 0; i < 6 && _focusName() != _blockLinkFocus; i++) {
    await tester.sendKeyEvent(LogicalKeyboardKey.tab);
    await tester.pump();
  }
  expect(_focusName(), _blockLinkFocus);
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

/// Every label in [node]'s subtree, [node]'s own first.
List<String> _subtreeLabels(SemanticsNode node) {
  final List<String> labels = <String>[node.getSemanticsData().label];
  node.visitChildren((SemanticsNode child) {
    labels.addAll(_subtreeLabels(child));
    return true;
  });
  return labels;
}

/// The box drawing the paragraph whose text contains [text], whichever
/// text render object draws it.
RenderBox _textBoxWith(WidgetTester tester, String text) {
  for (final RenderObject object in tester.allRenderObjects) {
    if (object is RenderParagraph &&
        object.text.toPlainText(includeSemanticsLabels: false).contains(text)) {
      return object;
    }
    if (object is MarkdownTextLeaf &&
        (object as MarkdownTextLeaf).leafText.contains(text)) {
      return (object as MarkdownTextLeaf).leafBox;
    }
  }
  throw StateError('no text box holds $text');
}

/// The global rectangle of the paragraph whose text contains [text].
Rect _textRectWith(WidgetTester tester, String text) {
  final RenderBox box = _textBoxWith(tester, text);
  return box.localToGlobal(Offset.zero) & box.size;
}

/// The global top of the paragraph whose text contains [text].
double _topOf(WidgetTester tester, String text) =>
    _textRectWith(tester, text).top;

/// The tops of the paragraphs holding [texts] in [source] under [options],
/// drawn with [delegates].
Future<List<double>> _tops(
  WidgetTester tester,
  String source,
  List<String> texts, {
  required MarkdownOptions options,
  required MarkdownBuilderDelegates delegates,
}) async {
  await tester.pumpWidget(const SizedBox());
  await _pump(tester, source, options: options, delegates: delegates);
  return <double>[for (final String text in texts) _topOf(tester, text)];
}

/// The foreground box a [MarkdownBlockLinkTarget] draws its ring with.
RenderDecoratedBox _targetRingBox(WidgetTester tester) => tester
    .renderObjectList<RenderDecoratedBox>(
      find.descendant(
        of: find.byType(MarkdownBlockLinkTarget),
        matching: find.byType(DecoratedBox),
      ),
    )
    .firstWhere(
      (RenderDecoratedBox box) => box.position == DecorationPosition.foreground,
    );

/// The focus nodes labelled [label] anywhere in the focus tree.
List<FocusNode> _focusNodesLabelled(String label) => <FocusNode>[
  for (final FocusNode node in FocusManager.instance.rootScope.descendants)
    if (node.debugLabel == label) node,
];

/// The first alphabetic baseline [box] reports from its last layout, read
/// outside a layout pass the way the framework's intrinsics check reads it.
double? _baselineOf(RenderBox box) {
  RenderObject.debugCheckingIntrinsics = true;
  try {
    return box.getDistanceToBaseline(TextBaseline.alphabetic, onlyReal: true);
  } finally {
    RenderObject.debugCheckingIntrinsics = false;
  }
}

/// The global rectangle of the view's viewport.
Rect _viewportRect(WidgetTester tester) =>
    tester.getRect(find.byType(MarkdownView));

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

  group('block link target', () {
    const String twoParagraphs = '<a href="u">\n<p>x</p>\n<p>y</p>\n</a>\n';

    // Mutations: no MarkdownLinkFocus at the target (no stop from the
    // target); one target per paragraph (two stops); a link control for the
    // paragraphs' distributed links (three stops).
    for (final (String name, MarkdownOptions options)
        in <(String, MarkdownOptions)>[
          ('the GitHub preset', const MarkdownOptions.github()),
          // Mutation: group only under the GitHub preset, read from its
          // sanitizeHtml (two stops here).
          ('resolveHtml', const MarkdownOptions(resolveHtml: true)),
        ]) {
      testWidgets('an HTML link around two paragraphs under $name is one '
          'stop, one link node holding both, and one ring around both', (
        WidgetTester tester,
      ) async {
        final List<_Tap> taps = <_Tap>[];
        await _pump(
          tester,
          twoParagraphs,
          options: options,
          delegates: _recording(taps),
        );
        expect(find.byType(MarkdownBlockLinkTarget), findsOneWidget);
        expect(_linkControls(tester), isEmpty);
        final List<SemanticsNode> links = _linkNodes(tester);
        expect(links, hasLength(1));
        final String labels = _subtreeLabels(links.single).join('\n');
        expect(labels, contains('x'));
        expect(labels, contains('y'));
        expect(_targetRingBox(tester), isNot(paints..drrect()));

        expect(await _tabStopCount(tester), 1);
        expect(_focusName(), _blockLinkFocus);
        expect(
          _linkNodes(tester).single,
          isSemantics(isLink: true, isFocusable: true, isFocused: true),
        );
        final Rect target = tester.getRect(
          find.byType(MarkdownBlockLinkTarget),
        );
        final RenderDecoratedBox ring = _targetRingBox(tester);
        expect(ring.localToGlobal(Offset.zero) & ring.size, target);
        expect(ring, paints..drrect());
        for (final String text in <String>['x', 'y']) {
          final Rect box = _textRectWith(tester, text);
          expect(target.intersect(box), box, reason: text);
        }

        await tester.sendKeyEvent(LogicalKeyboardKey.enter);
        await tester.pump();
        expect(taps, <_Tap>[('u', null)]);
      });
    }

    // Mutation: drop the gap between the grouped children (y and After.
    // move up).
    testWidgets('grouping keeps every gap: the paragraphs sit where they sit '
        'with no action', (WidgetTester tester) async {
      const String source = '$twoParagraphs\nAfter.\n';
      const List<String> texts = <String>['x', 'y', 'After.'];
      final List<double> plain = await _tops(
        tester,
        source,
        texts,
        options: const MarkdownOptions.github(),
        delegates: const MarkdownBuilderDelegates(),
      );
      expect(find.byType(MarkdownBlockLinkTarget), findsNothing);
      final List<double> linked = await _tops(
        tester,
        source,
        texts,
        options: const MarkdownOptions.github(),
        delegates: _recording(<_Tap>[]),
      );
      expect(find.byType(MarkdownBlockLinkTarget), findsOneWidget);
      expect(plain[1], greaterThan(plain[0]));
      expect(linked, plain);
    });

    // Mutation: no MarkdownLinkFocus at the target (no block link stop).
    // Grouping a run of one into a column does not reach these sources: a
    // one-block column draws its block directly, and in the two-block
    // column the run of one would draw the same one target around the same
    // block, so the one-block shape is pinned by the target count and the
    // stop.
    for (final String source in <String>[
      '<a href="u">\n<pre>x</pre>\n</a>\n',
      '<a href="u">\n<pre>x</pre>\n</a>\n<p>after</p>\n',
    ]) {
      testWidgets('an HTML link around one block keeps its one target and is '
          'one stop: ${source.replaceAll('\n', ' ')}', (
        WidgetTester tester,
      ) async {
        final List<_Tap> taps = <_Tap>[];
        await _pump(
          tester,
          source,
          options: const MarkdownOptions.github(),
          delegates: _recording(taps),
        );
        expect(find.byType(MarkdownBlockLinkTarget), findsOneWidget);
        expect(await _blockLinkStopCount(tester), 1);
        await _focusBlockLink(tester);
        await tester.sendKeyEvent(LogicalKeyboardKey.space);
        await tester.pump();
        expect(taps, <_Tap>[('u', null)]);
      });
    }

    // Mutation: record a link control inside a block link target (two
    // stops).
    testWidgets('a text link inside a block link target takes no stop, and a '
        'tap on its text follows the link', (WidgetTester tester) async {
      final List<_Tap> taps = <_Tap>[];
      await _pump(
        tester,
        '<a href="u">\n<p>x <b>y</b></p>\n</a>\n',
        options: const MarkdownOptions.github(),
        delegates: _recording(taps),
      );
      expect(find.byType(MarkdownBlockLinkTarget), findsOneWidget);
      expect(_linkControls(tester), isEmpty);
      expect(await _tabStopCount(tester), 1);
      expect(_focusName(), _blockLinkFocus);
      final RenderParagraph paragraph = _paragraphWith(tester, 'x y');
      final Rect box = paragraph
          .getBoxesForSelection(
            const TextSelection(baseOffset: 2, extentOffset: 3),
          )
          .first
          .toRect();
      await tester.tapAt(paragraph.localToGlobal(box.center));
      await tester.pump();
      expect(taps, <_Tap>[('u', null)]);
    });

    // Mutation: build the run's members with the column's own render
    // context (the direction wrapper and the paragraph each wrap a target of
    // their own inside the run's: three stops). Comparing each member's own
    // context is the rule the run is found by: the converter gives the
    // direction wrapper and its paragraph the same link entry as the
    // paragraph after them, so the wrapper is a member like any other.
    testWidgets('a paragraph with dir inside the run joins it: one target, '
        'one stop, gaps unchanged', (WidgetTester tester) async {
      const String source =
          '<a href="u">\n<p dir="rtl">x</p>\n<p>y</p>\n</a>\n';
      const List<String> texts = <String>['x', 'y'];
      final List<double> plain = await _tops(
        tester,
        source,
        texts,
        options: const MarkdownOptions.github(),
        delegates: const MarkdownBuilderDelegates(),
      );
      final List<double> linked = await _tops(
        tester,
        source,
        texts,
        options: const MarkdownOptions.github(),
        delegates: _recording(<_Tap>[]),
      );
      expect(find.byType(MarkdownBlockLinkTarget), findsOneWidget);
      expect(await _tabStopCount(tester), 1);
      expect(_focusName(), _blockLinkFocus);
      expect(linked, plain);
    });

    // Mutation: allocate the focus node without a tap action (a stop on the
    // inert target).
    testWidgets('with no action there is no target, no focus node and no '
        'stop', (WidgetTester tester) async {
      debugResetInlineControlFocusNodeCount();
      addTearDown(debugResetInlineControlFocusNodeCount);
      for (final String source in <String>[
        twoParagraphs,
        '<a href="u">\n<pre>x</pre>\n</a>\n',
        '<a href="u">\n<p dir="rtl">x</p>\n<p>y</p>\n</a>\n',
      ]) {
        await tester.pumpWidget(const SizedBox());
        await _pump(tester, source, options: const MarkdownOptions.github());
        expect(find.byType(MarkdownBlockLinkTarget), findsNothing);
        expect(await _blockLinkStopCount(tester), 0, reason: source);
        expect(debugInlineControlFocusNodeCount, 0, reason: source);
      }

      await tester.pumpWidget(
        const MaterialApp(
          home: MarkdownBlockLinkTarget(
            destination: 'u',
            onTap: null,
            theme: MarkdownThemeData.light(),
            child: Text('x'),
          ),
        ),
      );
      expect(_focusNodesLabelled(_blockLinkFocus), isEmpty);
      expect(await _tabStopCount(tester), 0);
    });

    // A link that draws nothing takes no Tab stop, whether it holds text or
    // blocks; a block link that draws anything keeps its one stop.
    //
    // Mutations: (a) wrap a block that draws nothing in its target
    // (`<p></p>` alone is a stop); (b) keep a run's target whatever its
    // members draw (the two empty paragraphs are one stop).
    testWidgets('a link that draws nothing, of text or of blocks, has no '
        'target, no focus node and no stop', (WidgetTester tester) async {
      for (final String source in <String>[
        '[](u)\n',
        '<a href="u">\n<p></p>\n</a>\n',
        '<a href="u">\n<p></p>\n<p></p>\n</a>\n',
        '<a href="u">\n<div></div>\n</a>\n',
      ]) {
        await tester.pumpWidget(const SizedBox());
        await _pump(
          tester,
          source,
          options: const MarkdownOptions.github(),
          delegates: _recording(<_Tap>[]),
        );
        expect(
          find.byType(MarkdownBlockLinkTarget, skipOffstage: false),
          findsNothing,
          reason: source,
        );
        expect(_focusNodesLabelled(_blockLinkFocus), isEmpty, reason: source);
        expect(_linkControls(tester), isEmpty, reason: source);
        expect(await _tabStopCount(tester), 0, reason: source);
      }

      await tester.pumpWidget(const SizedBox());
      await _pump(
        tester,
        '<a href="u">\n<p></p>\n</a>\n\n[next](v)\n',
        options: const MarkdownOptions.github(),
        delegates: _recording(<_Tap>[]),
      );
      final List<FocusNode> stops = await _tabStops(tester);
      expect(stops, hasLength(1));
      expect(_stopKind(stops.single.debugLabel), 'link');

      await tester.pumpWidget(const SizedBox());
      await _pump(
        tester,
        '<a href="u">\n<p></p>\n<p>y</p>\n</a>\n',
        options: const MarkdownOptions.github(),
        delegates: _recording(<_Tap>[]),
      );
      expect(find.byType(MarkdownBlockLinkTarget), findsOneWidget);
      expect(await _blockLinkStopCount(tester), 1);
    });

    // Mutation: build an atom's link inside a block link target merged when
    // the text run does not hold the link (the keycap's own link focus node
    // is a second stop for the one link).
    testWidgets('one keycap inside a block link target takes no stop of its '
        'own', (WidgetTester tester) async {
      final List<_Tap> taps = <_Tap>[];
      await _pump(
        tester,
        '<a href="u">\n<p><kbd>K</kbd></p>\n</a>\n',
        options: const MarkdownOptions.github(),
        delegates: _recording(taps),
      );
      expect(find.byType(MarkdownBlockLinkTarget), findsOneWidget);
      expect(_focusNodesLabelled(_inlineLinkFocus), isEmpty);
      expect(
        (await _tabStops(tester)).map((FocusNode node) => node.debugLabel),
        <String>[_blockLinkFocus],
      );
      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      await tester.pump();
      expect(taps, <_Tap>[('u', null)]);
    });

    // Mutation: draw the held-back card beside its link inside a block link
    // target (the card's link part is a stop of its own between the target
    // and the Load button).
    testWidgets('a held-back image card inside a block link target takes no '
        'link stop of its own, its Load button keeps its stop, and a tap on '
        'the card follows the link', (WidgetTester tester) async {
      final List<_Tap> taps = <_Tap>[];
      await _pump(
        tester,
        '<a href="u">\n<p><img src="$_remote" alt="i"></p>\n</a>\n',
        options: const MarkdownOptions.github(),
        delegates: _recording(taps, imagePolicy: MarkdownImagePolicy.ask),
      );
      expect(find.text('Load remote images'), findsOneWidget);
      expect(find.byType(MarkdownBlockLinkTarget), findsOneWidget);
      expect(_focusNodesLabelled(_inlineLinkFocus), isEmpty);
      final List<FocusNode> stops = await _tabStops(tester);
      expect(stops, hasLength(2));
      expect(stops.first.debugLabel, _blockLinkFocus);
      final Rect button = tester.getRect(
        find.ancestor(
          of: find.text('Load remote images'),
          matching: find.byType(MarkdownInteractiveAction),
        ),
      );
      expect(stops.last.rect, button);

      final Rect card = tester.getRect(find.byType(MarkdownBlockLinkTarget));
      expect(button.left, greaterThan(card.left + 8.0));
      await tester.tapAt(Offset(card.left + 4.0, button.center.dy));
      await tester.pump();
      expect(taps, <_Tap>[('u', null)]);
    });

    // Mutation: drop the target's reveal on focus (the traversal policy's
    // own request shows the bottom of a target taller than the view, and
    // its first line stays above the view).
    testWidgets('focus reveals a target below the view, and the first line '
        'of a target taller than the view', (WidgetTester tester) async {
      final String filler = <String>[for (int i = 0; i < 18; i++) 'Filler $i.']
          .join('\n\n');
      await _pump(
        tester,
        '$filler\n\n<a href="u">\n<p>x</p>\n<p>y</p>\n</a>\n',
        options: const MarkdownOptions.github(),
        delegates: _recording(<_Tap>[]),
      );
      final Rect view = _viewportRect(tester);
      expect(
        tester
            .getRect(find.byType(MarkdownBlockLinkTarget, skipOffstage: false))
            .top,
        greaterThan(view.bottom),
      );
      await _focusBlockLink(tester);
      await tester.pumpAndSettle();
      final Rect shown = tester.getRect(find.byType(MarkdownBlockLinkTarget));
      expect(view.top, lessThanOrEqualTo(shown.top));
      expect(shown.bottom, lessThanOrEqualTo(view.bottom));

      final String tall = <String>[
        'First line.',
        for (int i = 0; i < 40; i++) '<p>Paragraph $i.</p>',
      ].join('\n');
      await tester.pumpWidget(const SizedBox());
      await _pump(
        tester,
        '<a href="u">\n<p>$tall</p>\n</a>\n',
        options: const MarkdownOptions.github(),
        delegates: _recording(<_Tap>[]),
      );
      expect(
        tester.getRect(find.byType(MarkdownBlockLinkTarget)).height,
        greaterThan(view.height),
      );
      await _focusBlockLink(tester);
      await tester.pumpAndSettle();
      // The revealed line box sits inside the paragraph's box by the line's
      // leading, so the line's middle is what lies inside the view.
      final Rect first = _textRectWith(tester, 'First line.');
      expect(view.contains(first.center), isTrue, reason: '$first in $view');
      expect(
        tester.getRect(find.byType(MarkdownBlockLinkTarget)).bottom,
        greaterThan(view.bottom),
      );
    });

    // Mutation: give a run's own column its first child as the first
    // baseline (the lineless lead heading, which draws no line).
    testWidgets('a run whose first block draws no line keeps the first '
        'baseline on the block that draws one', (WidgetTester tester) async {
      await _pump(
        tester,
        '<a href="u">\n<h2>\n<p>x</p>\n</h2>\n</a>\n',
        options: const MarkdownOptions.github(),
        delegates: _recording(<_Tap>[]),
      );
      final RenderBox target = tester.renderObject<RenderBox>(
        find.byType(MarkdownBlockLinkTarget),
      );
      final RenderBox text = _textBoxWith(tester, 'x');
      final double textBaseline =
          target.globalToLocal(text.localToGlobal(Offset.zero)).dy +
          _baselineOf(text)!;
      expect(_baselineOf(target), textBaseline);
    });
  });
}
