import 'package:flutter/gestures.dart' show PointerDeviceKind;
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:markdown_engine/markdown_engine.dart';
import 'package:markdown_engine_flutter/markdown_engine_flutter.dart';
import 'package:markdown_engine_flutter/src/controller.dart'
    show debugMarkdownSurfaceResolutions;
import 'package:markdown_engine_flutter/src/fast_text.dart';
import 'package:markdown_engine_flutter/src/table_span_layout.dart'
    show MarkdownTable, RenderMarkdownTable;

const Color _match = Color(0xFF00AA00);
const Color _current = Color(0xFFAA0000);

MarkdownThemeData _theme(BuildContext context) =>
    MarkdownThemeData.fromTheme(context)
        .copyWith(findMatchColor: _match, currentFindMatchColor: _current);

Widget _app(Widget child, {double height = 400}) => MaterialApp(
  home: Scaffold(
    body: SizedBox(height: height, child: child),
  ),
);

Future<void> _settle(WidgetTester tester) async {
  for (int i = 0; i < 4; i++) {
    await tester.pump(const Duration(milliseconds: 50));
  }
}

/// The highlighted text runs painted by every leaf, by colour.
Map<Color, List<String>> _painted(WidgetTester tester) {
  final Map<Color, List<String>> out = <Color, List<String>>{};
  void visit(InlineSpan span) {
    if (span is TextSpan) {
      final Color? c = span.style?.backgroundColor;
      if ((c == _match || c == _current) && span.text != null) {
        out.putIfAbsent(c!, () => <String>[]).add(span.text!);
      }
      span.children?.forEach(visit);
    }
  }

  for (final RenderObject ro
      in Set<RenderObject>.identity()..addAll(tester.allRenderObjects)) {
    if (ro is RenderMarkdownParagraph) {
      visit(ro.paintedText);
    } else if (ro is RenderParagraph) {
      visit(ro.text);
    }
  }
  return out;
}

Iterable<MarkdownTextLeaf> _leaves(WidgetTester tester) =>
    (Set<RenderObject>.identity()..addAll(tester.allRenderObjects))
        .whereType<MarkdownTextLeaf>()
        .where((MarkdownTextLeaf l) => l.isContentLeaf);

Widget _view(
  String data,
  MarkdownController controller, {
  MarkdownOptions options = const MarkdownOptions(),
  Key? key,
  double? fontSize,
  MarkdownBuilderDelegates delegates = const MarkdownBuilderDelegates(),
}) => _app(
  Builder(
    builder: (BuildContext context) => MarkdownView(
      data,
      key: key,
      options: options,
      controller: controller,
      delegates: delegates,
      theme: fontSize == null
          ? _theme(context)
          : _theme(context).copyWith(fontSize: fontSize),
    ),
  ),
);

void main() {
  group('painted highlights', () {
    testWidgets('paint the matched ranges and the current one apart', (
      WidgetTester tester,
    ) async {
      final MarkdownController controller = MarkdownController();
      addTearDown(controller.dispose);
      await tester.pumpWidget(
        _view('alpha beta alpha\n\nother alpha\n', controller),
      );
      await _settle(tester);
      final List<MarkdownTextMatch> found = controller.find('alpha');
      expect(found, hasLength(3));
      controller.setHighlights(found, current: found[1]);
      await _settle(tester);
      Map<Color, List<String>> painted = _painted(tester);
      expect(painted[_match], <String>['alpha', 'alpha']);
      expect(painted[_current], <String>['alpha']);
      expect(controller.highlights.value.current, found[1]);

      final Iterable<RenderMarkdownParagraph> before = tester.allRenderObjects
          .whereType<RenderMarkdownParagraph>()
          .where((RenderMarkdownParagraph p) => p.hasHighlight);
      expect(before, isNotEmpty);
      controller.clearHighlights();
      await _settle(tester);
      painted = _painted(tester);
      expect(painted, isEmpty);
      expect(
        _leaves(tester).any((MarkdownTextLeaf l) => l.hasHighlight),
        false,
      );
      expect(controller.highlights.value, MarkdownHighlights.none);
      // Mutation that fails this test: leaving the highlighted span installed
      // in clearHighlightRanges.
    });

    testWidgets('a block that mounts later is painted when it mounts', (
      WidgetTester tester,
    ) async {
      final String data = <String>[
        for (int i = 0; i < 200; i++) i == 150 ? 'needle here\n' : 'Para $i\n',
      ].join('\n');
      final MarkdownController controller = MarkdownController();
      addTearDown(controller.dispose);
      await tester.pumpWidget(_view(data, controller));
      await _settle(tester);
      final List<MarkdownTextMatch> found = controller.find('needle');
      expect(found, hasLength(1));
      controller.setHighlights(found);
      await _settle(tester);
      expect(_painted(tester), isEmpty);
      final Future<bool> jump = controller.jumpToPlace(
        MarkdownReadingPlace(blockIndex: 150, blockId: found.single.blockId),
      );
      await _settle(tester);
      await jump;
      await _settle(tester);
      expect(_painted(tester)[_match], <String>['needle']);
      // Mutation that fails this test: dropping the registerBlock hook.
    });

    testWidgets('opening a closed details paints the leaves it mounts', (
      WidgetTester tester,
    ) async {
      const String data =
          '<details>\n<summary>Sum</summary>\n\nHidden needle\n\n</details>\n';
      final MarkdownController controller = MarkdownController();
      addTearDown(controller.dispose);
      await tester.pumpWidget(
        _view(
          data,
          controller,
          options: const MarkdownOptions(resolveHtml: true),
        ),
      );
      await _settle(tester);
      final List<MarkdownTextMatch> found = controller.find('needle');
      expect(found, hasLength(1));
      controller.setHighlights(found);
      await _settle(tester);
      expect(_painted(tester), isEmpty);
      final MarkdownBlockNode details = controller.document.blocks.firstWhere(
        (MarkdownBlockNode b) => b is DetailsBlockNode,
      );
      controller.setDetailsOpen(details.blockId, true);
      await _settle(tester);
      expect(_painted(tester)[_match], <String>['needle']);
      // Mutation that fails this test: skipping the re-apply in
      // setDetailsOpen.
    });

    testWidgets('an equal rebuild keeps the highlight, a changed theme '
        're-applies it', (WidgetTester tester) async {
      final MarkdownController controller = MarkdownController();
      addTearDown(controller.dispose);
      await tester.pumpWidget(_view('one needle two\n', controller));
      await _settle(tester);
      controller.setHighlights(controller.find('needle'));
      await _settle(tester);
      final int applied = controller.debugHighlightApplications;
      expect(_painted(tester)[_match], <String>['needle']);

      await tester.pumpWidget(_view('one needle two\n', controller));
      await _settle(tester);
      expect(_painted(tester)[_match], <String>['needle']);
      expect(controller.debugHighlightApplications, applied);

      await tester.pumpWidget(
        _view('one needle two\n', controller, fontSize: 31),
      );
      await _settle(tester);
      expect(_painted(tester)[_match], <String>['needle']);
      expect(controller.debugHighlightApplications, greaterThan(applied));
      // Mutations that fail this test: assigning the span unconditionally in
      // updateContent, and removing the onHighlightDropped callback.
    });

    testWidgets('a block that gains matches beside a highlighted block is '
        'applied alone', (WidgetTester tester) async {
      final MarkdownController controller = MarkdownController();
      addTearDown(controller.dispose);
      await tester.pumpWidget(_view('a needle\n\nb needle\n', controller));
      await _settle(tester);
      final List<MarkdownTextMatch> found = controller.find('needle');
      expect(found, hasLength(2));
      expect(found.first.blockId, isNot(found.last.blockId));
      controller.setHighlights(<MarkdownTextMatch>[found.first]);
      await _settle(tester);
      expect(_painted(tester)[_match], <String>['needle']);

      final int applied = controller.debugHighlightApplications;
      controller.setHighlights(found);
      await _settle(tester);
      expect(_painted(tester)[_match], <String>['needle', 'needle']);
      expect(controller.debugHighlightApplications - applied, 1);
      // Mutation that fails this test: removing the check in
      // _installHighlights that queues a block absent from the stored
      // matches (`!stored.containsKey(id)`).
    });

    testWidgets('a block whose match list narrows or widens is applied alone', (
      WidgetTester tester,
    ) async {
      final MarkdownController controller = MarkdownController();
      addTearDown(controller.dispose);
      await tester.pumpWidget(
        _view('needle x needle\n\nother needle\n', controller),
      );
      await _settle(tester);
      final List<MarkdownTextMatch> found = controller.find('needle');
      expect(found, hasLength(3));
      expect(found[0].blockId, found[1].blockId);
      expect(found[2].blockId, isNot(found[0].blockId));
      controller.setHighlights(found);
      await _settle(tester);
      expect(_painted(tester)[_match], <String>['needle', 'needle', 'needle']);

      int applied = controller.debugHighlightApplications;
      controller.setHighlights(<MarkdownTextMatch>[found[0], found[2]]);
      await _settle(tester);
      expect(_painted(tester)[_match], <String>['needle', 'needle']);
      expect(controller.debugHighlightApplications - applied, 1);

      applied = controller.debugHighlightApplications;
      controller.setHighlights(found);
      await _settle(tester);
      expect(_painted(tester)[_match], <String>['needle', 'needle', 'needle']);
      expect(controller.debugHighlightApplications - applied, 1);
      // Mutation that fails this test: replacing the match-list comparison
      // in _installHighlights (`listEquals`) with a check that queues a
      // stored block only when it loses all its matches.
    });

    testWidgets(
      'a document edit keeps unchanged blocks and drops edited ones',
      (WidgetTester tester) async {
        final MarkdownController controller = MarkdownController();
        addTearDown(controller.dispose);
        await tester.pumpWidget(
          _view('first needle\n\nsecond needle\n', controller),
        );
        await _settle(tester);
        final List<MarkdownTextMatch> found = controller.find('needle');
        controller.setHighlights(found, current: found.last);
        await _settle(tester);
        expect(_painted(tester)[_match], <String>['needle']);
        expect(_painted(tester)[_current], <String>['needle']);

        await tester.pumpWidget(
          _view('first needle\n\nsecond needle!\n', controller),
        );
        await _settle(tester);
        final MarkdownHighlights now = controller.highlights.value;
        expect(now.matches, <MarkdownTextMatch>[found.first]);
        expect(now.current, isNull);
        expect(_painted(tester)[_match], <String>['needle']);
        expect(_painted(tester)[_current], isNull);
        // Mutations that fail this test: clearing all highlights on a document
        // change (the first block's assertion), and keeping all (the edited
        // block's assertion).
      },
    );

    testWidgets(
      'an unchanged document keeps the highlights, other text drops them',
      (WidgetTester tester) async {
        final MarkdownController controller = MarkdownController();
        addTearDown(controller.dispose);
        await tester.pumpWidget(_view('Intro.\n\nNeedle text.\n', controller));
        await _settle(tester);
        controller.setHighlights(controller.find('Needle'));
        await _settle(tester);
        controller.updateDocument(controller.document);
        await _settle(tester);
        expect(controller.highlights.value.matches, hasLength(1));
        controller.updateDocument(
          const MarkdownEngine().parse('Intro.\n\nOther text.\n'),
        );
        await _settle(tester);
        expect(controller.highlights.value, MarkdownHighlights.none);
      },
    );

    testWidgets('an option that changes the rendered text drops the matches', (
      WidgetTester tester,
    ) async {
      final MarkdownController controller = MarkdownController();
      addTearDown(controller.dispose);
      const String data = 'one\nneedle two\n';
      await tester.pumpWidget(_view(data, controller));
      await _settle(tester);
      controller.setHighlights(controller.find('needle'));
      expect(controller.highlights.value.matches, hasLength(1));

      await tester.pumpWidget(
        _view(
          data,
          controller,
          options: const MarkdownOptions(softBreakAsHardBreak: true),
        ),
      );
      await _settle(tester);
      expect(controller.highlights.value, MarkdownHighlights.none);
      // Mutation that fails this test: removing the content-identity clause
      // of the prune rule.
    });

    test('setHighlights drops matches outside their block text', () {
      final MarkdownController controller = MarkdownController(
        initialDocument: const MarkdownEngine().parse('one needle\n'),
      );
      addTearDown(controller.dispose);
      final MarkdownTextMatch m = controller.find('needle').single;
      controller.setHighlights(<MarkdownTextMatch>[
        MarkdownTextMatch(blockId: m.blockId, start: 4, end: 99),
        MarkdownTextMatch(blockId: m.blockId, start: -1, end: 3),
        MarkdownTextMatch(blockId: m.blockId, start: 5, end: 5),
        MarkdownTextMatch(blockId: 'absent', start: 0, end: 1),
      ]);
      expect(controller.highlights.value, MarkdownHighlights.none);
      // Mutation that fails this test: dropping the range check in
      // setHighlights.
    });

    testWidgets('a leaf whose text occurs twice in its block paints nothing', (
      WidgetTester tester,
    ) async {
      final MarkdownController controller = MarkdownController();
      addTearDown(controller.dispose);
      await tester.pumpWidget(
        _view(
          '> ```\n> Note\n> ```\n>\n> Note\n',
          controller,
          options: const MarkdownOptions(),
          delegates: MarkdownBuilderDelegates(
            codeBlockBuilder: (BuildContext context, CodeBlockNode node) =>
                Text(node.literal),
          ),
        ),
      );
      await _settle(tester);
      final List<MarkdownTextMatch> found = controller.find('Note');
      expect(found, hasLength(2));
      controller.setHighlights(found);
      await _settle(tester);
      expect(_painted(tester), isEmpty);
      expect(controller.highlights.value.matches, hasLength(2));
      // Mutation that fails this test: leftmost-only alignment.
    });

    testWidgets('text around an inline widget is painted', (
      WidgetTester tester,
    ) async {
      final MarkdownController controller = MarkdownController();
      addTearDown(controller.dispose);
      await tester.pumpWidget(
        _view('before ![pic](asset.png) needle after\n', controller),
      );
      await _settle(tester);
      final List<MarkdownTextMatch> found = controller.find('needle');
      expect(found, hasLength(1));
      controller.setHighlights(found);
      await _settle(tester);
      expect(_painted(tester)[_match], <String>['needle']);
    });

    testWidgets('the default path allocates and applies nothing', (
      WidgetTester tester,
    ) async {
      final String data = <String>[
        for (int i = 0; i < 100; i++) 'Paragraph $i\n',
      ].join('\n');
      final MarkdownController controller = MarkdownController();
      addTearDown(controller.dispose);
      await tester.pumpWidget(_view(data, controller));
      await _settle(tester);
      await tester.drag(find.byType(Scrollable).first, const Offset(0, -900));
      await _settle(tester);
      // A selection drag across the mounted paragraphs.
      final List<RenderMarkdownParagraph> mounted =
          (Set<RenderObject>.identity()..addAll(tester.allRenderObjects))
              .whereType<RenderMarkdownParagraph>()
              .where((RenderMarkdownParagraph p) {
                final double top = p.localToGlobal(Offset.zero).dy;
                return p.isContentLeaf && top > 0 && top < 300;
              })
              .toList()
            ..sort(
              (RenderMarkdownParagraph a, RenderMarkdownParagraph b) => a
                  .localToGlobal(Offset.zero)
                  .dy
                  .compareTo(b.localToGlobal(Offset.zero).dy),
            );
      expect(mounted.length, greaterThan(3));
      final TestGesture selecting = await tester.createGesture(
        kind: PointerDeviceKind.mouse,
      );
      await selecting.down(mounted.first.localToGlobal(const Offset(2, 4)));
      await tester.pump();
      await selecting.moveTo(mounted[3].localToGlobal(const Offset(40, 4)));
      await tester.pump();
      await selecting.up();
      await tester.pump();
      expect(mounted.first.selectedRanges(), isNotEmpty);
      for (final RenderMarkdownParagraph p in mounted) {
        expect(p.debugFindVariantLayouts, 0);
        expect(p.debugHasFindVariant, isFalse);
      }
      expect(controller.debugHighlightApplications, 0);
      expect(debugMarkdownSurfaceResolutions(controller), 0);
      expect(controller.debugHighlightStateAllocated, isFalse);
      expect(
        _leaves(tester).any((MarkdownTextLeaf l) => l.hasHighlight),
        false,
      );

      controller.setHighlights(controller.find('Paragraph 9'));
      expect(controller.debugHighlightStateAllocated, isTrue);
      controller.clearHighlights();
      await _settle(tester);
      expect(controller.debugHighlightStateAllocated, isFalse);
      expect(
        _leaves(tester).any((MarkdownTextLeaf l) => l.hasHighlight),
        false,
      );
      expect(debugMarkdownSurfaceResolutions(controller), 0);
      // Mutations that fail this test: allocating the highlights notifier in
      // the controller constructor, queueing a highlight application for
      // every registered block, resolving a surface when a block attaches,
      // and building the selected find variant when a leaf attaches.
    });

    testWidgets('a long table reads one cell fill per highlighted leaf', (
      WidgetTester tester,
    ) async {
      final String data = <String>[
        '| head |',
        '| --- |',
        for (int i = 0; i < 1000; i++) '| row $i needle |',
      ].join('\n');
      final MarkdownController controller = MarkdownController();
      addTearDown(controller.dispose);
      await tester.pumpWidget(_view(data, controller));
      await _settle(tester);
      final RenderMarkdownTable table = tester.renderObject(
        find.byType(MarkdownTable),
      );
      expect(table.debugTableFillReads, 0);
      expect(debugMarkdownSurfaceResolutions(controller), 0);
      final List<MarkdownTextMatch> found = controller.find('needle');
      expect(found, hasLength(1000));
      controller.setHighlights(found);
      await _settle(tester);
      final int highlighted = _leaves(tester)
          .where((MarkdownTextLeaf l) => l.hasHighlight)
          .length;
      expect(highlighted, greaterThan(0));
      expect(table.debugTableFillReads, highlighted);
      expect(debugMarkdownSurfaceResolutions(controller), highlighted);
      // Mutation that fails this test: finding the cell's row in
      // RenderMarkdownTable.fillBehind by walking the table's children
      // (each child's placement read counts, so the reads exceed one per
      // leaf).
    });

    testWidgets('a sliver document paints like a view', (
      WidgetTester tester,
    ) async {
      final MarkdownDocument doc = const MarkdownEngine().parse(
        'one needle two\n\nthree\n',
      );
      final MarkdownController controller = MarkdownController(
        initialDocument: doc,
      );
      addTearDown(controller.dispose);
      await tester.pumpWidget(
        _app(
          Builder(
            builder: (BuildContext context) => CustomScrollView(
              slivers: <Widget>[
                SliverMarkdownDocument(
                  document: doc,
                  controller: controller,
                  theme: _theme(context),
                ),
              ],
            ),
          ),
        ),
      );
      await _settle(tester);
      controller.setHighlights(controller.find('needle'));
      await _settle(tester);
      expect(_painted(tester)[_match], <String>['needle']);
    });

    testWidgets('a streaming view with a controller paints the settled text', (
      WidgetTester tester,
    ) async {
      final StreamingMarkdownController stream = StreamingMarkdownController()
        ..append('one needle two\n\nthree\n\n');
      final MarkdownController controller = MarkdownController();
      addTearDown(controller.dispose);
      await tester.pumpWidget(
        _app(
          Builder(
            builder: (BuildContext context) => MarkdownView.streaming(
              controller: stream,
              markdownController: controller,
              theme: _theme(context),
            ),
          ),
        ),
      );
      await _settle(tester);
      controller.setHighlights(controller.find('needle'));
      await _settle(tester);
      expect(_painted(tester)[_match], <String>['needle']);
    });

    testWidgets('a virtualised list paints the match inside its item row', (
      WidgetTester tester,
    ) async {
      final MarkdownController controller = MarkdownController();
      addTearDown(controller.dispose);
      final String source = <String>[
        for (int k = 0; k < 20; k++)
          '- ${k == 2 ? 'a needle here' : 'row $k end'}',
      ].join('\n');
      await tester.pumpWidget(
        _app(
          Builder(
            builder: (BuildContext context) => MarkdownView(
              source,
              controller: controller,
              renderOptions: const MarkdownRenderOptions(
                virtualizeContainerItems: true,
              ),
              theme: _theme(context),
            ),
          ),
        ),
      );
      await _settle(tester);
      final List<MarkdownTextMatch> found = controller.find('needle');
      expect(found, hasLength(1));
      controller.setHighlights(found, current: found.single);
      await _settle(tester);
      expect(_painted(tester)[_current], <String>['needle']);
    });

    testWidgets('revealMatch reaches an unmounted item of a virtualised list', (
      WidgetTester tester,
    ) async {
      final MarkdownController controller = MarkdownController();
      addTearDown(controller.dispose);
      final String source = <String>[
        for (int k = 0; k < 200; k++)
          '- ${k == 150 ? 'a needle here' : 'row $k end'}',
      ].join('\n');
      await tester.pumpWidget(
        _app(
          Builder(
            builder: (BuildContext context) => MarkdownView(
              source,
              controller: controller,
              renderOptions: const MarkdownRenderOptions(
                virtualizeContainerItems: true,
              ),
              theme: _theme(context),
            ),
          ),
        ),
      );
      await _settle(tester);
      final List<MarkdownTextMatch> found = controller.find('needle');
      expect(found, hasLength(1));
      controller.setHighlights(found, current: found.single);
      final Future<MarkdownRevealResult> reveal = controller.revealMatch(
        found.single,
        duration: Duration.zero,
      );
      for (int i = 0; i < 30; i++) {
        await tester.pump(const Duration(milliseconds: 50));
      }
      expect(await reveal, MarkdownRevealResult.matchShown);
      expect(_painted(tester)[_current], <String>['needle']);
    });

    testWidgets('a current advance applies the old and the new current block '
        'only, and a scroll resolves only the leaves it mounts', (
      WidgetTester tester,
    ) async {
      tester.view.physicalSize = const Size(800, 2400);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.reset);
      final String data = <String>[
        for (int i = 0; i < 5000; i++) 'line $i needle',
      ].join('\n\n');
      final MarkdownController controller = MarkdownController();
      addTearDown(controller.dispose);
      await tester.pumpWidget(
        _app(
          Builder(
            builder: (BuildContext context) => MarkdownView(
              data,
              controller: controller,
              theme: _theme(context),
            ),
          ),
          height: 2400,
        ),
      );
      await _settle(tester);
      final List<MarkdownTextLeaf> mounted = _leaves(tester).toList();
      expect(mounted.length, greaterThanOrEqualTo(21));
      expect(
        mounted.any((MarkdownTextLeaf l) => l.leafText == 'line 20 needle'),
        isTrue,
        reason: 'the first 21 blocks are mounted',
      );
      final List<MarkdownTextMatch> found = controller.find('needle');
      expect(found, hasLength(5000));

      int resolved = debugMarkdownSurfaceResolutions(controller);
      controller.setHighlights(found, current: found.first);
      await _settle(tester);
      final int highlighted = _leaves(tester)
          .where((MarkdownTextLeaf l) => l.hasHighlight)
          .length;
      expect(highlighted, mounted.length);
      expect(
        debugMarkdownSurfaceResolutions(controller) - resolved,
        highlighted,
      );

      for (int k = 1; k <= 20; k++) {
        final int applied = controller.debugHighlightApplications;
        controller.setHighlights(found, current: found[k]);
        await tester.pump();
        expect(
          controller.debugHighlightApplications - applied,
          2,
          reason: 'advance to match $k',
        );
      }
      expect(_painted(tester)[_current], <String>['needle']);

      final ScrollPosition position = tester
          .state<ScrollableState>(find.byType(Scrollable).first)
          .position;
      for (int step = 0; step < 20; step++) {
        final Set<MarkdownTextLeaf> before = Set<MarkdownTextLeaf>.identity()
          ..addAll(_leaves(tester));
        resolved = debugMarkdownSurfaceResolutions(controller);
        position.jumpTo(position.pixels + 300);
        await _settle(tester);
        final int fresh = _leaves(tester)
            .where((MarkdownTextLeaf l) => !before.contains(l))
            .length;
        expect(fresh, greaterThan(0), reason: 'scroll step $step mounts');
        expect(
          debugMarkdownSurfaceResolutions(controller) - resolved,
          fresh,
          reason: 'scroll step $step',
        );
      }
      // Mutation that fails this test: queueing every highlighted block in
      // _installHighlights (each advance applies every mounted highlighted
      // block).
    });

    testWidgets('a streamed chunk that changes only the last block applies '
        'at most that block', (WidgetTester tester) async {
      tester.view.physicalSize = const Size(800, 2400);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.reset);
      final StreamingMarkdownController stream = StreamingMarkdownController()
        ..append(
          <String>[for (int i = 0; i < 50; i++) 'block $i needle'].join('\n\n'),
        );
      final MarkdownController controller = MarkdownController();
      addTearDown(controller.dispose);
      await tester.pumpWidget(
        _app(
          Builder(
            builder: (BuildContext context) => MarkdownView.streaming(
              controller: stream,
              markdownController: controller,
              theme: _theme(context),
            ),
          ),
          height: 2400,
        ),
      );
      await _settle(tester);
      final List<MarkdownTextMatch> found = controller.find('needle');
      expect(found, hasLength(50));
      controller.setHighlights(found);
      await _settle(tester);
      expect(
        _leaves(tester).where((MarkdownTextLeaf l) => l.hasHighlight).length,
        50,
        reason: 'every highlighted block is mounted',
      );

      for (int chunk = 0; chunk < 30; chunk++) {
        final int applied = controller.debugHighlightApplications;
        stream.append(' more');
        await _settle(tester);
        expect(
          controller.debugHighlightApplications - applied,
          lessThanOrEqualTo(1),
          reason: 'chunk $chunk',
        );
      }
      expect(controller.highlights.value.matches, hasLength(49));
      expect(_painted(tester)[_match], hasLength(49));
      // Mutation that fails this test: queueing every highlighted block in
      // _pruneHighlights (each chunk applies every mounted highlighted
      // block).
    });
  });

  group('a selection over highlights', () {
    final ColorScheme m3Dark = ColorScheme.fromSeed(
      seedColor: const Color(0xFF6750A4),
      brightness: Brightness.dark,
    );
    final Color m3Selection = m3Dark.primary.withValues(alpha: 0.4);

    /// Pumps a selectable view of [data] under [theme] and a selection
    /// colour of [selection], highlights every `needle` with no current
    /// match, and returns the fenced code block's leaf.
    Future<RenderMarkdownParagraph> pumpCode(
      WidgetTester tester,
      String data,
      MarkdownController controller, {
      required MarkdownThemeData theme,
      required Color selection,
      FocusNode? focusNode,
    }) async {
      await tester.pumpWidget(
        _app(
          DefaultSelectionStyle(
            selectionColor: selection,
            child: MarkdownView(
              data,
              key: ValueKey<MarkdownController>(controller),
              controller: controller,
              theme: theme,
              focusNode: focusNode,
            ),
          ),
          height: 2400,
        ),
      );
      await _settle(tester);
      controller.setHighlights(controller.find('needle'));
      await _settle(tester);
      final List<RenderMarkdownParagraph> leaves =
          (Set<RenderObject>.identity()..addAll(tester.allRenderObjects))
              .whereType<RenderMarkdownParagraph>()
              .where(
                (RenderMarkdownParagraph p) =>
                    p.isContentLeaf && p.leafText.contains('needle'),
              )
              .toList();
      expect(leaves, hasLength(1), reason: 'one leaf holds the code');
      expect(leaves.single.hasHighlight, isTrue);
      return leaves.single;
    }

    /// Drags a mouse down the first [lines] lines of [leaf], one frame per
    /// line.
    Future<void> dragLines(
      WidgetTester tester,
      RenderMarkdownParagraph leaf,
      int lines,
    ) async {
      final String text = leaf.leafText;
      int lineStart(int line) {
        int at = 0;
        for (int i = 0; i < line; i++) {
          at = text.indexOf('\n', at) + 1;
        }
        return at;
      }

      Offset pointAt(int line) => leaf.localToGlobal(
        leaf.textRangeRect(lineStart(line) + 2, lineStart(line) + 3)!.center,
      );
      final TestGesture gesture = await tester.createGesture(
        kind: PointerDeviceKind.mouse,
      );
      await gesture.down(pointAt(0));
      await tester.pump();
      for (int line = 1; line < lines; line++) {
        await gesture.moveTo(pointAt(line));
        await tester.pump();
      }
      await gesture.up();
      await tester.pump();
    }

    String code(int lines) =>
        '```\n${<String>[for (int i = 0; i < lines; i++) 'x needle $i'].join('\n')}\n```\n';

    testWidgets('a drag across 30 matched lines of a code block lays the '
        'leaf out no time and the variant once, and in light() no variant', (
      WidgetTester tester,
    ) async {
      final MarkdownThemeData dark = MarkdownThemeData.fromColorScheme(m3Dark);
      final Color surface = Color.alphaBlend(
        dark.codeBackground,
        dark.effectivePageBackground,
      );
      expect(
        markdownTextOnFill(fill: dark.findMatchColor, surface: surface),
        isNot(
          markdownTextOnFill(
            fill: dark.findMatchColor,
            surface: Color.alphaBlend(m3Selection, surface),
          ),
        ),
        reason: 'the match flips under the selection',
      );
      final MarkdownController controller = MarkdownController();
      addTearDown(controller.dispose);
      final RenderMarkdownParagraph leaf = await pumpCode(
        tester,
        code(40),
        controller,
        theme: dark,
        selection: m3Selection,
      );
      final int layouts = leaf.debugTextLayoutCount;
      await dragLines(tester, leaf, 30);
      expect(leaf.selectedRanges(), isNotEmpty);
      expect(leaf.debugTextLayoutCount - layouts, 0);
      expect(leaf.debugFindVariantLayouts, 1);

      final MarkdownController lightController = MarkdownController();
      addTearDown(lightController.dispose);
      final RenderMarkdownParagraph light = await pumpCode(
        tester,
        code(41),
        lightController,
        theme: const MarkdownThemeData.light(),
        selection: DefaultSelectionStyle.defaultColor,
      );
      await dragLines(tester, light, 30);
      expect(light.selectedRanges(), isNotEmpty);
      expect(light.debugFindVariantLayouts, 0);
      expect(light.debugHasFindVariant, isFalse);
      // Mutation that fails this test: painting the selected colours by
      // splitting the spans at the selection's ends (the leaf is laid out at
      // every frame of the drag).
    });

    testWidgets('a drag and Select All over a 5,000-line code block lay the '
        'variant out at most once', (WidgetTester tester) async {
      final MarkdownController controller = MarkdownController();
      addTearDown(controller.dispose);
      final FocusNode focus = FocusNode();
      addTearDown(focus.dispose);
      final RenderMarkdownParagraph leaf = await pumpCode(
        tester,
        code(5000),
        controller,
        theme: MarkdownThemeData.fromColorScheme(m3Dark),
        selection: m3Selection,
        focusNode: focus,
      );
      expect(controller.highlights.value.matches, hasLength(5000));
      final int layouts = leaf.debugTextLayoutCount;
      await dragLines(tester, leaf, 30);
      expect(leaf.debugFindVariantLayouts, 1);
      focus.requestFocus();
      await tester.pump();
      Actions.invoke(
        focus.context!,
        const SelectAllTextIntent(SelectionChangedCause.keyboard),
      );
      await tester.pump();
      await tester.pump();
      expect(leaf.selectedRanges(), <(int, int)>[(0, leaf.leafText.length)]);
      expect(leaf.debugFindVariantLayouts, lessThanOrEqualTo(1));
      expect(leaf.debugTextLayoutCount - layouts, 0);
      // Mutation that fails this test: releasing the variant at every
      // selection change instead of keeping it while the highlight, the
      // selection colour and the layout stay the same.
    });
  });
}
