import 'dart:io';

import 'package:flutter/gestures.dart' show PointerDeviceKind;
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart' show MethodCall, SystemChannels;
import 'package:flutter_test/flutter_test.dart';
import 'package:markdown_engine/markdown_engine.dart' show MarkdownRenderedText;
import 'package:markdown_engine_flutter/markdown_engine_flutter.dart';
import 'package:markdown_engine_flutter/src/block_selection.dart';
import 'package:markdown_engine_flutter/src/fast_text.dart'
    show MarkdownTextLeaf;
import 'package:markdown_engine_flutter/src/find_highlight.dart'
    show MarkdownFindPaint;
import 'package:markdown_engine_flutter/src/inline_controls.dart'
    show InlineRunTables;

const MarkdownRenderOptions _rendered = MarkdownRenderOptions(
  copyTextStyle: MarkdownTextStyle.rendered,
);

String _corpus(String name) =>
    File('../../corpus/github/inputs/$name.md').readAsStringSync();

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

Future<String> _copy(WidgetTester tester, FocusNode focus) async {
  _copied = null;
  Actions.invoke(focus.context!, CopySelectionTextIntent.copy);
  await tester.pump();
  return _copied ?? '';
}

Future<String> _selectAllCopy(WidgetTester tester, FocusNode focus) async {
  focus.requestFocus();
  await tester.pump();
  Actions.invoke(
    focus.context!,
    const SelectAllTextIntent(SelectionChangedCause.keyboard),
  );
  await tester.pump();
  return _copy(tester, focus);
}

Future<void> _drag(WidgetTester tester, Offset from, Offset to) async {
  final TestGesture g = await tester.createGesture(
    kind: PointerDeviceKind.mouse,
  );
  await g.down(from);
  await tester.pump();
  await g.moveTo(to);
  await tester.pump();
  await g.up();
  await tester.pump();
}

Future<void> _pumpView(
  WidgetTester tester,
  FocusNode focus,
  String source, {
  MarkdownRenderOptions options = _rendered,
  MarkdownOptions? parseOptions,
  bool scrollable = true,
}) async {
  await tester.binding.setSurfaceSize(const Size(800, 2000));
  addTearDown(() => tester.binding.setSurfaceSize(null));
  await tester.pumpWidget(
    MaterialApp(
      home: Scaffold(
        body: MarkdownView(
          source,
          options: parseOptions,
          focusNode: focus,
          renderOptions: options,
          scrollable: scrollable,
        ),
      ),
    ),
  );
  await tester.pump();
}

void main() {
  group('copyTextStyle rendered', () {
    testWidgets('a drag over the whole document equals Select All', (
      WidgetTester tester,
    ) async {
      _mockClipboard();
      final String source = _corpus('copy-keyboard-extend-unbuilt');
      final FocusNode focus = FocusNode();
      addTearDown(focus.dispose);
      await _pumpView(tester, focus, source);
      final MarkdownDocument doc = const MarkdownEngine().parse(source);
      final String expected = doc.toPlainText(
        style: MarkdownTextStyle.rendered,
      );

      await _drag(
        tester,
        tester.getTopLeft(find.textContaining('First Block')) +
            const Offset(1, 5),
        tester.getBottomRight(find.textContaining('Final paragraph')) -
            const Offset(1, 5),
      );
      final String dragged = await _copy(tester, focus);
      expect(dragged, expected);
      expect(await _selectAllCopy(tester, focus), expected);
      // Mutation that fails this test: concatenating the block leaves at the
      // root instead of composing the rendered text.
    });

    testWidgets('alert titles are copied and list markers are not', (
      WidgetTester tester,
    ) async {
      _mockClipboard();
      final String source = _corpus('copy-alert-title-and-list-markers');
      final FocusNode focus = FocusNode();
      addTearDown(focus.dispose);
      await _pumpView(tester, focus, source);
      final String expected = const MarkdownEngine()
          .parse(source)
          .toPlainText(style: MarkdownTextStyle.rendered);
      await _drag(
        tester,
        tester.getTopLeft(find.textContaining('Useful alert')) -
            const Offset(0, 0) +
            const Offset(1, 5),
        tester.getBottomRight(find.textContaining('First numbered')) -
            const Offset(1, 5),
      );
      final String dragged = await _copy(tester, focus);
      expect(dragged, contains('Useful alert advice.'));
      expect(dragged, isNot(contains('•')));
      expect(dragged, isNot(contains('✓')));
      final String all = await _selectAllCopy(tester, focus);
      expect(all, expected);
      expect(all, startsWith('Tip\nUseful alert advice.'));
      expect(all, contains('First bullet item\nChecked task item'));
      // Mutation that fails this test: the style-less Select All text.
    });

    testWidgets('a partial table selection copies cells with tabs and rows '
        'with newlines', (WidgetTester tester) async {
      _mockClipboard();
      const String source =
          '| H1 | H2 |\n|---|---|\n| T1a | T1b |\n| T1c | T1d |\n';
      final FocusNode focus = FocusNode();
      addTearDown(focus.dispose);
      await _pumpView(tester, focus, source);
      await _drag(
        tester,
        tester.getTopLeft(find.textContaining('T1a')) + const Offset(1, 5),
        tester.getBottomRight(find.textContaining('T1d')) - const Offset(1, 5),
      );
      expect(await _copy(tester, focus), 'T1a\tT1b\nT1c\tT1d');
      // Mutation that fails this test: concatenating the cell leaves of the
      // boundary block.
    });

    testWidgets('a partial table selection over a cell that holds an '
        'author-typed object replacement character copies it as text', (
      WidgetTester tester,
    ) async {
      _mockClipboard();
      const String source =
          '| H1 | H2 |\n|---|---|\n| T1a ￼ | T1b |\n| T1c | T1d |\n';
      final FocusNode focus = FocusNode();
      addTearDown(focus.dispose);
      await _pumpView(tester, focus, source);
      await _drag(
        tester,
        tester.getTopLeft(find.textContaining('T1a')) + const Offset(1, 5),
        tester.getBottomRight(find.textContaining('T1d')) - const Offset(1, 5),
      );
      expect(await _copy(tester, focus), 'T1a ￼\tT1b\nT1c\tT1d');
      // Mutation that fails this test: rejecting a leaf whose content text
      // holds an object replacement character instead of one that draws an
      // inline widget (the copy falls back to the cell leaves' own text).
    });

    testWidgets('a partial selection inside a paragraph copies its slice', (
      WidgetTester tester,
    ) async {
      _mockClipboard();
      final FocusNode focus = FocusNode();
      addTearDown(focus.dispose);
      await _pumpView(
        tester,
        focus,
        'first line\nsecond line of the paragraph\n',
      );
      final Rect rect = tester.getRect(find.textContaining('first line'));
      await _drag(
        tester,
        rect.topLeft + const Offset(1, 5),
        rect.bottomRight - const Offset(1, 5),
      );
      expect(await _copy(tester, focus), startsWith('first line second'));
    });

    testWidgets('the default copy style adds no selection container to a '
        'paragraph and rendered adds one', (WidgetTester tester) async {
      final FocusNode focus = FocusNode();
      addTearDown(focus.dispose);
      await _pumpView(
        tester,
        focus,
        'One.\n\nTwo.\n',
        options: const MarkdownRenderOptions(),
      );
      expect(find.byType(MarkdownBlockSelectionHost), findsNothing);
      await _pumpView(tester, focus, 'One.\n\nTwo.\n');
      await tester.pumpWidget(const SizedBox.shrink());
      await _pumpView(tester, focus, 'One.\n\nTwo.\n');
      expect(find.byType(MarkdownBlockSelectionHost), findsNWidgets(2));
      // Mutation that fails this test: forcing containers under the default
      // copy style.
    });

    for (final bool scrollable in <bool>[true, false]) {
      testWidgets('switching back to the default style clears the binding of a '
          'block that still has a container ($scrollable)', (
        WidgetTester tester,
      ) async {
        final FocusNode focus = FocusNode();
        addTearDown(focus.dispose);
        const String source = '- first\n- second\n';
        Iterable<MarkdownBlockSelectionContainerDelegate> delegates() => tester
            .widgetList<MarkdownBlockSelectionHost>(
              find.byType(MarkdownBlockSelectionHost),
            )
            .map((MarkdownBlockSelectionHost h) => h.delegate);

        await _pumpView(tester, focus, source, scrollable: scrollable);
        expect(delegates(), isNotEmpty);
        expect(delegates().every((d) => d.copyBinding != null), isTrue);
        await _pumpView(
          tester,
          focus,
          source,
          options: const MarkdownRenderOptions(),
          scrollable: scrollable,
        );
        expect(delegates(), isNotEmpty);
        expect(delegates().every((d) => d.copyBinding == null), isTrue);
        // Mutation that fails this test: not clearing the rendered-copy bindings
        // when the render context changes.
      });

      for (final (String, String) leafCase in const <(String, String)>[
        ('a plain paragraph', 'alpha needle needle omega\n'),
        (
          'a paragraph with an inline image',
          'alpha needle needle omega ![p](a.png)\n',
        ),
      ]) {
        testWidgets('a selection across a match in ${leafCase.$1} survives '
            'setHighlights, a current-match advance and clearHighlights, and '
            'copies as without find ($scrollable)', (
          WidgetTester tester,
        ) async {
          _mockClipboard();
          final FocusNode focus = FocusNode();
          addTearDown(focus.dispose);
          final MarkdownController controller = MarkdownController();
          addTearDown(controller.dispose);
          await tester.binding.setSurfaceSize(const Size(800, 2000));
          addTearDown(() => tester.binding.setSurfaceSize(null));
          await tester.pumpWidget(
            MaterialApp(
              home: Scaffold(
                body: MarkdownView(
                  leafCase.$2,
                  focusNode: focus,
                  controller: controller,
                  scrollable: scrollable,
                  delegates: const MarkdownBuilderDelegates(
                    imagePolicy: MarkdownImagePolicy.block,
                  ),
                ),
              ),
            ),
          );
          await tester.pump();
          // The tree walk can visit a render object more than once.
          final MarkdownTextLeaf leaf =
              (Set<RenderObject>.identity()..addAll(tester.allRenderObjects))
                  .whereType<MarkdownTextLeaf>()
                  .singleWhere(
                    (MarkdownTextLeaf l) =>
                        l.isContentLeaf && l.leafText.contains('alpha'),
                  );
          expect(
            leaf.leafBox is RenderParagraph,
            leafCase.$2.contains('!['),
            reason: '${leaf.leafBox.runtimeType}',
          );
          final int start = leaf.leafText.indexOf('alpha') + 2;
          final int end = leaf.leafText.indexOf('omega') + 2;
          Offset at(int offset) => leaf.leafBox.localToGlobal(
            leaf.textRangeRect(offset, offset + 1)!.centerLeft +
                const Offset(1, 0),
          );
          await _drag(tester, at(start), at(end));
          final List<(int, int)> selected = leaf.selectedRanges();
          expect(selected, <(int, int)>[(start, end)]);
          final String before = await _copy(tester, focus);
          expect(before, 'pha needle needle om');

          final List<MarkdownTextMatch> found = controller.find('needle');
          expect(found, hasLength(2));
          controller.setHighlights(found, current: found.first);
          await tester.pump();
          await tester.pump();
          expect(leaf.hasHighlight, isTrue);
          expect(leaf.selectedRanges(), selected);
          expect(await _copy(tester, focus), before);
          controller.setHighlights(found, current: found.last);
          await tester.pump();
          await tester.pump();
          expect(leaf.selectedRanges(), selected);
          expect(await _copy(tester, focus), before);
          controller.clearHighlights();
          await tester.pump();
          await tester.pump();
          expect(leaf.selectedRanges(), selected);
          expect(await _copy(tester, focus), before);

          // A highlight given to the leaf itself.
          final int n = leaf.leafText.indexOf('needle');
          leaf.setHighlightRanges(
            <(int, int)>[(n, n + 6)],
            0,
            const MarkdownFindPaint(
              match: Color(0x66EAB308),
              current: Color(0xFFF97316),
              surface: Color(0xFFFFFFFF),
            ),
          );
          await tester.pump();
          await tester.pump();
          expect(leaf.hasHighlight, isTrue);
          expect(leaf.selectedRanges(), selected);
          expect(await _copy(tester, focus), before);
          // Mutation that fails this test: clearing the selection when a
          // leaf's highlight is applied.
        });
      }

      testWidgets('a selection edge that reaches a paragraph with an inline '
          'image while its layout is dirty lands after layout through a '
          'current-match advance, and copies as without find ($scrollable)', (
        WidgetTester tester,
      ) async {
        _mockClipboard();
        final FocusNode focus = FocusNode();
        addTearDown(focus.dispose);
        await tester.binding.setSurfaceSize(const Size(800, 2000));
        addTearDown(() => tester.binding.setSurfaceSize(null));
        await tester.pumpWidget(
          MaterialApp(
            home: Scaffold(
              body: MarkdownView(
                'alpha needle needle omega ![p](a.png)\n',
                focusNode: focus,
                scrollable: scrollable,
                delegates: const MarkdownBuilderDelegates(
                  imagePolicy: MarkdownImagePolicy.block,
                ),
              ),
            ),
          ),
        );
        await tester.pump();
        // The tree walk can visit a render object more than once.
        final MarkdownTextLeaf leaf =
            (Set<RenderObject>.identity()..addAll(tester.allRenderObjects))
                .whereType<MarkdownTextLeaf>()
                .singleWhere(
                  (MarkdownTextLeaf l) =>
                      l.isContentLeaf && l.leafText.contains('alpha'),
                );
        final RenderParagraph paragraph = leaf.leafBox as RenderParagraph;
        final int start = leaf.leafText.indexOf('alpha') + 2;
        final int end = leaf.leafText.indexOf('omega') + 2;
        Offset at(int offset) => leaf.leafBox.localToGlobal(
          leaf.textRangeRect(offset, offset + 1)!.centerLeft +
              const Offset(1, 0),
        );
        await _drag(tester, at(start), at(end));
        expect(leaf.selectedRanges(), <(int, int)>[(start, end)]);

        // Both matches highlighted, the first current. Splitting the
        // paragraph's span gives it new selectables, whose registration
        // replays the selection's edges on its own.
        final int first = leaf.leafText.indexOf('needle');
        final int second = leaf.leafText.lastIndexOf('needle');
        final List<(int, int)> matches = <(int, int)>[
          (first, first + 6),
          (second, second + 6),
        ];
        const MarkdownFindPaint findPaint = MarkdownFindPaint(
          match: Color(0x66EAB308),
          current: Color(0xFFF97316),
          surface: Color(0xFFFFFFFF),
        );
        leaf.setHighlightRanges(matches, 0, findPaint);
        await tester.pump();
        await tester.pump();
        expect(leaf.selectedRanges(), <(int, int)>[(start, end)]);
        final String before = await _copy(tester, focus);
        expect(before, 'pha needle needle om');

        // One frame: a relayout pending (as a width change or an image
        // settling its size leaves it), the current match moving to the
        // second, which changes only colours and so keeps the selectables,
        // and the end edge moving two code units on. The paragraph's own
        // selection delegate holds the edge until after layout.
        final Offset newEnd = at(end + 2);
        paragraph.markNeedsLayout();
        leaf.setHighlightRanges(matches, 1, findPaint);
        expect(paragraph.debugNeedsLayout, isTrue);
        (paragraph.registrar! as SelectionHandler).dispatchSelectionEvent(
          SelectionEdgeUpdateEvent.forEnd(globalPosition: newEnd),
        );
        expect(leaf.selectedRanges(), <(int, int)>[
          (start, end),
        ], reason: 'the edge is held');
        await tester.pump();
        await tester.pump();
        expect(leaf.hasHighlight, isTrue);
        expect(leaf.selectedRanges(), <(int, int)>[(start, end + 2)]);
        final String after = await _copy(tester, focus);
        expect(after, 'pha needle needle omeg');

        // The copy of the same selection without find.
        leaf.clearHighlightRanges();
        await tester.pump();
        await tester.pump();
        expect(leaf.hasHighlight, isFalse);
        expect(leaf.selectedRanges(), <(int, int)>[(start, end + 2)]);
        expect(await _copy(tester, focus), after);
        // Mutation that fails this test: skipping didChangeSelectables() when
        // the paragraph's selection delegate flushes what it held for layout
        // (the held edge never lands and the selection keeps its old end).
      });
    }

    testWidgets('a selectable of another kind falls back to the base copy '
        'without throwing', (WidgetTester tester) async {
      final MarkdownBlockSelectionContainerDelegate delegate =
          MarkdownBlockSelectionContainerDelegate()
            ..copyBinding = (
              blockId: 'b',
              renderedText: () => MarkdownRenderedText(text: 'rendered'),
              atomic: false,
              wholeOnMiss: false,
            );
      addTearDown(delegate.dispose);
      delegate.add(_UnknownSelectable());
      expect(delegate.getSelectedContent(), isNull);
      // Mutation that fails this test: throwing when a selectable maps to no
      // leaf.
    });

    testWidgets('a sliver under a consumer SelectionArea copies a list with '
        'newlines', (WidgetTester tester) async {
      _mockClipboard();
      final FocusNode focus = FocusNode();
      addTearDown(focus.dispose);
      final MarkdownDocument doc = const MarkdownEngine().parse(
        '- alpha\n- beta\n',
      );
      await tester.binding.setSurfaceSize(const Size(800, 600));
      addTearDown(() => tester.binding.setSurfaceSize(null));
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: SelectionArea(
              focusNode: focus,
              child: CustomScrollView(
                slivers: <Widget>[
                  SliverMarkdownDocument(
                    document: doc,
                    renderOptions: _rendered,
                  ),
                ],
              ),
            ),
          ),
        ),
      );
      await tester.pump();
      await _drag(
        tester,
        tester.getTopLeft(find.textContaining('alpha')) + const Offset(1, 5),
        tester.getBottomRight(find.textContaining('beta')) - const Offset(1, 5),
      );
      expect(await _copy(tester, focus), 'alpha\nbeta');
    });

    testWidgets('a virtualised list copies as the unvirtualised one does', (
      WidgetTester tester,
    ) async {
      _mockClipboard();
      final String source =
          'before\n\n${<String>[for (int k = 0; k < 20; k++) '- item $k'].join('\n')}\n\nafter\n';
      final FocusNode plainFocus = FocusNode();
      addTearDown(plainFocus.dispose);
      await _pumpView(tester, plainFocus, source);
      final String plain = await _selectAllCopy(tester, plainFocus);
      final FocusNode virtualFocus = FocusNode();
      addTearDown(virtualFocus.dispose);
      await _pumpView(
        tester,
        virtualFocus,
        source,
        options: const MarkdownRenderOptions(
          copyTextStyle: MarkdownTextStyle.rendered,
          virtualizeContainerItems: true,
        ),
      );
      expect(plain, contains('item 19'));
      expect(await _selectAllCopy(tester, virtualFocus), plain);
    });

    testWidgets('a streaming view with a controller equals Select All on the '
        'settled text', (WidgetTester tester) async {
      _mockClipboard();
      final FocusNode focus = FocusNode();
      addTearDown(focus.dispose);
      final StreamingMarkdownController stream = StreamingMarkdownController()
        ..append('# Title\n\nFirst para\nwraps here.\n\nSecond para.\n\n');
      final MarkdownController controller = MarkdownController();
      addTearDown(controller.dispose);
      await tester.binding.setSurfaceSize(const Size(800, 2000));
      addTearDown(() => tester.binding.setSurfaceSize(null));
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: MarkdownView.streaming(
              controller: stream,
              markdownController: controller,
              focusNode: focus,
              renderOptions: _rendered,
            ),
          ),
        ),
      );
      await tester.pump();
      await tester.pump();
      await _drag(
        tester,
        tester.getTopLeft(find.textContaining('Title')) + const Offset(1, 5),
        tester.getBottomRight(find.textContaining('Second para')) -
            const Offset(1, 5),
      );
      final String dragged = await _copy(tester, focus);
      expect(dragged, startsWith('Title\n\nFirst para wraps here.'));
      expect(await _selectAllCopy(tester, focus), dragged);
    });
  });

  group('frontmatter card copy', () {
    const String fixture = 'copy-frontmatter-and-footnote-backlinks';

    Future<String> dragFromCard(
      WidgetTester tester,
      FocusNode focus,
      String source, {
      MarkdownRenderOptions options = _rendered,
      MarkdownBuilderDelegates delegates = const MarkdownBuilderDelegates(),
      required Finder from,
      required Finder to,
    }) async {
      await tester.binding.setSurfaceSize(const Size(800, 2000));
      addTearDown(() => tester.binding.setSurfaceSize(null));
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: MarkdownView(
              source,
              focusNode: focus,
              renderOptions: options,
              delegates: delegates,
            ),
          ),
        ),
      );
      await tester.pump();
      await _drag(
        tester,
        tester.getTopLeft(from) + const Offset(1, 5),
        tester.getBottomRight(to) - const Offset(1, 5),
      );
      return _copy(tester, focus);
    }

    testWidgets('a drag from the card to the last footnote equals Select All', (
      WidgetTester tester,
    ) async {
      _mockClipboard();
      final String source = _corpus(fixture);
      final FocusNode focus = FocusNode();
      addTearDown(focus.dispose);
      final String expected = const MarkdownEngine()
          .parse(source)
          .toPlainText(style: MarkdownTextStyle.rendered);
      final String dragged = await dragFromCard(
        tester,
        focus,
        source,
        from: find.text('YAML'),
        to: find.textContaining('break inside note'),
      );
      // The drag ends at the end of the note's text run, whose last
      // characters are the back-link, so it copies the back-link as Select
      // All does.
      expect(dragged, expected);
      expect(dragged, endsWith(' \u21A9'));
      expect(await _selectAllCopy(tester, focus), expected);
      // Mutation that fails this test: delete the atomic branch of
      // getSelectedContent, so the copy falls back to the card's leaf text.
    });

    testWidgets('a drag inside the card copies its rendered text', (
      WidgetTester tester,
    ) async {
      _mockClipboard();
      final FocusNode focus = FocusNode();
      addTearDown(focus.dispose);
      final String dragged = await dragFromCard(
        tester,
        focus,
        _corpus(fixture),
        from: find.text('Copy Document'),
        to: find.text('Copy Document'),
      );
      expect(dragged, 'title: Copy Document');
      // Mutation that fails this test: copy the leaf slice of the card.
    });

    testWidgets('a drag over nested YAML copies its whole rendered text', (
      WidgetTester tester,
    ) async {
      _mockClipboard();
      final String source = _corpus('frontmatter-nested-yaml');
      final FocusNode focus = FocusNode();
      addTearDown(focus.dispose);
      final String expected = const MarkdownEngine()
          .parse(source)
          .toPlainText(style: MarkdownTextStyle.rendered);
      final String dragged = await dragFromCard(
        tester,
        focus,
        source,
        from: find.text('YAML'),
        to: find.textContaining('Body After'),
      );
      expect(dragged, expected);
      expect(dragged, startsWith('title: Release Manual'));
      // Mutation that fails this test: align the card's leaves to its
      // rendered text instead of copying the card whole.
    });

    testWidgets('a custom frontmatter builder copies the same text', (
      WidgetTester tester,
    ) async {
      _mockClipboard();
      final String source = _corpus(fixture);
      final FocusNode focus = FocusNode();
      addTearDown(focus.dispose);
      final String expected = const MarkdownEngine()
          .parse(source)
          .toPlainText(style: MarkdownTextStyle.rendered);
      final String dragged = await dragFromCard(
        tester,
        focus,
        source,
        delegates: MarkdownBuilderDelegates(
          frontmatterBuilder: (BuildContext c, FrontmatterNode n) =>
              const Text('Custom card Z'),
        ),
        from: find.text('Custom card Z'),
        to: find.textContaining('break inside note'),
      );
      expect(dragged, expected);
      // Mutation that fails this test: the builder's subtree is aligned to
      // the rendered text, which cannot place it.
    });

    testWidgets('a collapsed selection in the card copies nothing', (
      WidgetTester tester,
    ) async {
      _mockClipboard();
      final FocusNode focus = FocusNode();
      addTearDown(focus.dispose);
      await tester.binding.setSurfaceSize(const Size(800, 2000));
      addTearDown(() => tester.binding.setSurfaceSize(null));
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: MarkdownView(
              _corpus(fixture),
              focusNode: focus,
              renderOptions: _rendered,
            ),
          ),
        ),
      );
      await tester.pump();
      final Offset at = tester.getCenter(find.text('Copy Document'));
      await _drag(tester, at, at);
      expect(await _copy(tester, focus), isEmpty);
      // Mutation that fails this test: return the card's rendered text
      // without requiring a non-empty selection from the container.
    });

    testWidgets('the default copy style leaves the card leaf copy unchanged', (
      WidgetTester tester,
    ) async {
      _mockClipboard();
      final FocusNode focus = FocusNode();
      addTearDown(focus.dispose);
      final String dragged = await dragFromCard(
        tester,
        focus,
        _corpus(fixture),
        options: const MarkdownRenderOptions(),
        from: find.text('YAML'),
        to: find.textContaining('break inside note'),
      );
      expect(dragged, startsWith('YAMLFrontmattertitle: Copy Document'));
      // Mutation that fails this test: apply the whole-card copy when the
      // copy style is source.
    });
  });

  group('block decorator builders under rendered copy', () {
    testWidgets('a drag over alert, definition list and footnote builders '
        'equals Select All', (WidgetTester tester) async {
      _mockClipboard();
      const String source =
          '> [!NOTE]\n> Alert body text.\n\n'
          'Term\n: Definition text.\n\n'
          'Cite[^1]\n\n[^1]: Note text.\n';
      final MarkdownOptions options = MarkdownOptions.extended();
      final FocusNode focus = FocusNode();
      addTearDown(focus.dispose);
      await tester.binding.setSurfaceSize(const Size(800, 2000));
      addTearDown(() => tester.binding.setSurfaceSize(null));
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: MarkdownView(
              source,
              options: options,
              focusNode: focus,
              renderOptions: _rendered,
              delegates: MarkdownBuilderDelegates(
                alertBuilder: (BuildContext c, AlertNode n, Widget body) =>
                    Column(children: <Widget>[Text(n.title), body]),
                definitionListBuilder: (
                  BuildContext c,
                  DefinitionListNode n,
                  List<Widget> i,
                ) => Column(children: i),
                footnoteSectionBuilder: (
                  BuildContext c,
                  FootnoteSectionNode n,
                  List<Widget> w,
                ) => Column(children: <Widget>[const Text('Notes'), ...w]),
              ),
            ),
          ),
        ),
      );
      await tester.pump();
      final String expected = const MarkdownEngine()
          .parse(source, options: options)
          .toPlainText(style: MarkdownTextStyle.rendered);
      await _drag(
        tester,
        tester.getTopLeft(find.text('Note')) + const Offset(1, 5),
        tester.getBottomRight(find.textContaining('Note text')) -
            const Offset(1, 5),
      );
      final String dragged = await _copy(tester, focus);
      expect(await _selectAllCopy(tester, focus), expected);
      expect(dragged, expected);
      expect(dragged, isNot(contains('Notes')));
      // Mutation that fails this test: delete the wholeOnMiss branch, so a
      // builder-drawn decoration's text enters the copy.
    });
  });

  group('rendered copy over inline widgets', () {
    testWidgets('a drag over a footnote whose paragraph holds an image copies '
        'the rendered slice, and Select All the whole document', (
      WidgetTester tester,
    ) async {
      _mockClipboard();
      const String source = 'x[^1]\n\n[^1]: see ![alt](a.png)\n';
      final FocusNode focus = FocusNode();
      addTearDown(focus.dispose);
      await _pumpView(tester, focus, source);
      final MarkdownTextLeaf note = _leafHolding(tester, 'see');
      expect(note.leafPlaceholders, isNotEmpty);
      await _drag(tester, _beforeGlyph(note, 1), _pastEnd(note));
      expect(await _copy(tester, focus), 'ee alt \u21A9');

      await _drag(
        tester,
        _beforeGlyph(_leafHolding(tester, 'x[1]'), 0),
        _pastEnd(note),
      );
      final String whole = await _copy(tester, focus);
      expect(whole, 'x[1]\n\nsee alt \u21A9');
      expect(await _selectAllCopy(tester, focus), whole);
      // Mutation that fails this test: keep the rejection of a selected leaf
      // that holds a placeholder in the composer (the copy falls back to the
      // paragraph's own text, without the image's alt text).
    });

    testWidgets('a drag over a paragraph whose keycap is flanked by inserted '
        'marks copies the rendered slice with no inserted mark', (
      WidgetTester tester,
    ) async {
      _mockClipboard();
      const String source = 'Hello مرحبا <kbd>x</kbd> שלום tail\n';
      final MarkdownOptions options = MarkdownOptions.github();
      final FocusNode focus = FocusNode();
      addTearDown(focus.dispose);
      await _pumpView(tester, focus, source, parseOptions: options);
      final MarkdownTextLeaf leaf = _leafHolding(tester, 'Hello');
      final InlineRunTables tables =
          (leaf as dynamic).tables as InlineRunTables;
      expect(tables.insertedOffsets, isNotNull);
      final MarkdownDocument doc = const MarkdownEngine().parse(
        source,
        options: options,
      );
      final String rendered = doc.renderedTextOf(doc.blocks.single).text;
      await _drag(tester, _beforeGlyph(leaf, 1), _pastEnd(leaf));
      final String copied = await _copy(tester, focus);
      expect(copied, rendered.substring(1));
      expect(copied, isNot(contains('\u200F')));
      // Mutation that fails this test: read the paragraph's selection from
      // its selectables' getSelection() offsets as content offsets in place
      // of selectedBaseRange() (the copy starts one unit late).
    });

    testWidgets('a drag that starts inside a keycap copies from that point', (
      WidgetTester tester,
    ) async {
      _mockClipboard();
      final FocusNode focus = FocusNode();
      addTearDown(focus.dispose);
      await _pumpView(tester, focus, 'a <kbd>Ctrl</kbd> b\n');
      final MarkdownTextLeaf paragraph = _leafHolding(tester, ' b');
      expect(paragraph.leafPlaceholders, hasLength(1));
      final MarkdownTextLeaf keycap = _leafOf(tester, 'Ctrl');
      await _drag(tester, _beforeGlyph(keycap, 1), _pastEnd(paragraph));
      expect(await _copy(tester, focus), 'trl b');
      // Mutation that fails this test: append the keycap's selectable after
      // its paragraph's pieces in place of placing it with
      // placeNestedPieces (the copy starts at the keycap's placeholder and
      // holds `Ctrl b`).
    });

    testWidgets('a drag that ends inside a keycap copies to that point', (
      WidgetTester tester,
    ) async {
      _mockClipboard();
      final FocusNode focus = FocusNode();
      addTearDown(focus.dispose);
      await _pumpView(tester, focus, 'a <kbd>Ctrl</kbd> b\n');
      final MarkdownTextLeaf paragraph = _leafHolding(tester, ' b');
      final MarkdownTextLeaf keycap = _leafOf(tester, 'Ctrl');
      await _drag(tester, _beforeGlyph(paragraph, 0), _beforeGlyph(keycap, 2));
      expect(await _copy(tester, focus), 'a Ct');

      await _drag(tester, _beforeGlyph(keycap, 1), _beforeGlyph(keycap, 3));
      expect(await _copy(tester, focus), 'tr');
      // Mutation that fails this test: take the paragraph's own end at the
      // keycap's placeholder whatever the keycap's selected end (the copy
      // holds the whole keycap, `a Ctrl`).
    });

    testWidgets('a drag from inside one keycap to inside another copies '
        'between those points', (WidgetTester tester) async {
      _mockClipboard();
      final FocusNode focus = FocusNode();
      addTearDown(focus.dispose);
      await _pumpView(tester, focus, 'a <kbd>Ctrl</kbd> b <kbd>Alt</kbd> c\n');
      final MarkdownTextLeaf paragraph = _leafHolding(tester, ' c');
      expect(paragraph.leafPlaceholders, hasLength(2));
      await _drag(
        tester,
        _beforeGlyph(_leafOf(tester, 'Ctrl'), 1),
        _beforeGlyph(_leafOf(tester, 'Alt'), 1),
      );
      expect(await _copy(tester, focus), 'trl b A');
      // Mutation that fails this test: take the paragraph's own end at the
      // second keycap's placeholder whatever that keycap's selected end (the
      // copy holds `trl b Alt`).
    });

    testWidgets('rendered copy leaves out the marks a <q> draws and source '
        'copy keeps them', (WidgetTester tester) async {
      _mockClipboard();
      final FocusNode focus = FocusNode();
      addTearDown(focus.dispose);
      for (final (String source, String expected) in <(String, String)>[
        ('He said <q>hi</q> there\n', 'He said hi there'),
        ('He said <q>hi</q> there <kbd>x</kbd>\n', 'He said hi there x'),
      ]) {
        await _pumpView(tester, focus, source);
        final MarkdownTextLeaf leaf = _leafHolding(tester, 'He said');
        await _drag(tester, _beforeGlyph(leaf, 0), _pastEnd(leaf));
        expect(await _copy(tester, focus), expected, reason: source);
        expect(await _selectAllCopy(tester, focus), expected, reason: source);
      }

      // The source style copies the leaves' own text, the marks included.
      for (final (String source, String expected) in <(String, String)>[
        ('He said <q>hi</q> there\n', 'He said \u201Chi\u201D there'),
        (
          'He said <q>hi</q> there <kbd>x</kbd>\n',
          'He said \u201Chi\u201D there x',
        ),
      ]) {
        await _pumpView(
          tester,
          focus,
          source,
          options: const MarkdownRenderOptions(),
        );
        final MarkdownTextLeaf leaf = _leafHolding(tester, 'He said');
        await _drag(tester, _beforeGlyph(leaf, 0), _pastEnd(leaf));
        expect(await _copy(tester, focus), expected, reason: source);
      }
      // Mutation that fails this test: slice the block's rendered text
      // without leaving out its quotation-mark atoms.
    });
  });
}

/// Every text leaf drawn, each once (the tree walk can visit a render object
/// more than once).
List<MarkdownTextLeaf> _leaves(WidgetTester tester) =>
    (Set<RenderObject>.identity()..addAll(tester.allRenderObjects))
        .whereType<MarkdownTextLeaf>()
        .toList();

/// The one text leaf whose content text is [text].
MarkdownTextLeaf _leafOf(WidgetTester tester, String text) =>
    _leaves(tester).singleWhere((MarkdownTextLeaf l) => l.leafText == text);

/// The one text leaf whose content text holds [text].
MarkdownTextLeaf _leafHolding(WidgetTester tester, String text) =>
    _leaves(tester)
        .singleWhere((MarkdownTextLeaf l) => l.leafText.contains(text));

/// A global point just inside the leading side of the glyph at [offset] of
/// [leaf], where a drag that starts selects from [offset].
Offset _beforeGlyph(MarkdownTextLeaf leaf, int offset) {
  final Rect box = leaf.textRangeRect(offset, offset + 1)!;
  return leaf.leafBox.localToGlobal(box.centerLeft + const Offset(1, 0));
}

/// A global point past the end of [leaf]'s last line, where a drag that ends
/// selects to the end of the leaf.
Offset _pastEnd(MarkdownTextLeaf leaf) {
  final int last = leaf.leafText.length;
  final Rect box = leaf.textRangeRect(last - 1, last)!;
  return leaf.leafBox.localToGlobal(box.centerRight + const Offset(6, 0));
}

final class _UnknownSelectable extends ChangeNotifier with Selectable {
  @override
  SelectionGeometry get value =>
      const SelectionGeometry(status: SelectionStatus.none, hasContent: true);

  @override
  Size get size => Size.zero;

  @override
  List<Rect> get boundingBoxes => const <Rect>[];

  @override
  Matrix4 getTransformTo(RenderObject? ancestor) => Matrix4.identity();

  @override
  SelectedContent? getSelectedContent() =>
      const SelectedContent(plainText: 'x');

  @override
  SelectedContentRange? getSelection() => null;

  @override
  int get contentLength => 1;

  @override
  void pushHandleLayers(LayerLink? startHandle, LayerLink? endHandle) {}

  @override
  SelectionResult dispatchSelectionEvent(SelectionEvent event) =>
      SelectionResult.none;
}
