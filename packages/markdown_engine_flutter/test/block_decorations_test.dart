// MarkdownBlockDecorations: host-painted marks on top-level and nested
// blocks, repainted by id without a rebuild or a layout, absent from the
// tree when unset, sharing one anchor registry per host with nested jump
// alignment.
import 'dart:io';
import 'dart:typed_data' show ByteData;
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart' show MethodCall, SystemChannels;
import 'package:flutter_test/flutter_test.dart';
import 'package:markdown_engine/markdown_engine.dart';
import 'package:markdown_engine_flutter/markdown_engine_flutter.dart';
import 'package:markdown_engine_flutter/src/block_anchor_registry.dart';
import 'package:markdown_engine_flutter/src/controller.dart'
    show debugControllerAnchorRegistryCount;
import 'package:markdown_engine_flutter/src/fast_text.dart'
    show MarkdownTextLeaf, RenderMarkdownFlowText;
import 'package:markdown_engine_flutter/src/float_flow.dart'
    show FloatExclusion;
import 'package:markdown_engine_flutter/src/row_repaint.dart'
    show RenderMarkdownRowBox;
import 'package:markdown_engine_flutter/src/sliver_markdown_document.dart'
    show MarkdownStreamingHostScope;
import 'package:markdown_engine_flutter/src/streaming_canvas.dart'
    show MarkdownStreamingCanvasLeaf;

import 'support/png_data_url.dart';

const Size _viewport = Size(600.0, 300.0);
const MarkdownEngine _engine = MarkdownEngine();
const MarkdownRenderOptions _whole = MarkdownRenderOptions(
  virtualizeContainerItems: false,
);
const MarkdownThemeData _theme = MarkdownThemeData.light(blockSpacing: 16.0);

/// Every `corpus/github` input, the extension fixtures and the deep nesting
/// fixture, named rather than globbed so a fixture added elsewhere does not
/// join these tests.
const List<String> _githubFixtures = <String>[
  'abbreviations-literal',
  'alert-lowercase-marker',
  'alert-nested-in-blockquote',
  'alert-nested-in-list',
  'alert-text-on-marker-line',
  'comment-extensions-alerts-math-details-kbd',
  'comment-frontmatter-not-stripped',
  'comment-headings-no-anchors',
  'comment-inline-html-a-href',
  'comment-soft-break-br',
  'container-nesting-cap',
  'copy-alert-title-and-list-markers',
  'copy-frontmatter-and-footnote-backlinks',
  'copy-keyboard-extend-unbuilt',
  'copy-soft-break-as-space',
  'emoji-gemoji-sparkles',
  'emoji-image-only-octocat',
  'footnote-case-insensitive-label',
  'footnote-undefined-reference',
  'frontmatter-nested-yaml',
  'heading-explicit-id-atx',
  'heading-explicit-id-setext-nested-charset',
  'heading-slug-duplicate-dedup',
  'heading-slug-emoji',
  'heading-slug-empty',
  'heading-slug-strasse',
  'heading-slug-tab',
  'heading-slug-underscore-and-spaces',
  'heading-weight',
  'highlight-and-deflist-literal',
  'html-block-anchor-id',
  'html-containers-in-list-and-quote',
  'html-deep-fragment-cap',
  'html-details-no-summary',
  'html-details-open-attribute',
  'html-div-align-blank-lines',
  'html-fieldset-and-label',
  'html-headings-anchors-and-dedup',
  'html-img-align-attribute',
  'html-img-control-and-bidi-attrs',
  'html-img-percent-width',
  'html-inline-anchor-name',
  'html-inline-script-and-style',
  'html-multi-attr-align-blank-lines',
  'html-named-entities-full',
  'html-ol-start-leading-digits',
  'html-picture-prefers-color-scheme',
  'html-pre-leading-newline',
  'html-svg-stripped',
  'html-table-structure-and-rows',
  'html-td-and-li-no-markdown',
  'html-type6-no-markdown',
  'html-unknown-block-elements',
  'inline-abbr-tooltip',
  'inline-cite-dfn-tt',
  'inline-crossed-formatting-tags',
  'inline-html-a-href-containers',
  'inline-html-a-href-paragraph',
  'inline-kbd-bare-vs-attributed',
  'inline-pi-decl-cdata',
  'inline-unclosed-formatting-tag',
  'inline-unknown-tags-dropped',
  'inline-widget-span-runs',
  'linked-image-focus',
  'look-footnote-section-muted-gutter',
  'look-inline-code-run-colour',
  'look-list-marker-alignment',
  'look-task-checkbox-sizing',
  'mailto-links-live',
  'math-backtick-inline',
  'math-dollar-currency-probe',
  'math-dollar-spacing-rules',
  'math-escaped-parens-brackets',
  'math-fenced-code-block',
  'math-inline-double-dollar',
  'nav-anchor-case-sensitivity',
  'nav-details-closed-anchor-reveal',
  'nav-footnote-anchor-namespace',
  'nav-jump-to-place-fraction',
  'nested-links-html-block',
  'nested-links-inline-and-markdown',
  'outline-cr-normalisation-lines',
  'outline-nested-headings-quotes-lists',
  'perf-heading-semantics-platform',
  'perf-keystroke-suffix-identity',
  'perf-virtualization-and-selection-containers',
  'rtl-alert-bar-and-corners',
  'rtl-blockquote-bar',
  'rtl-definition-list-indent',
  'rtl-footnote-backlink-gap',
  'rtl-unaligned-table-cells',
  'smart-punctuation-literal',
  'superscript-spaces-and-brackets',
  'tilde-spaced-strikethrough',
  'tilde-tight-subscript-vs-strike',
];

const List<String> _extensionFixtures = <String>[
  'alerts',
  'definition_lists',
  'footnotes',
  'formatting',
  'frontmatter',
  'heading_slugs',
  'html_blocks',
  'math',
];

/// The named fixtures as `(label, source)` pairs.
List<(String, String)> _fixtures() => <(String, String)>[
  for (final String name in _githubFixtures)
    (name, File('../../corpus/github/inputs/$name.md').readAsStringSync()),
  for (final String name in _extensionFixtures)
    (
      'extensions/$name',
      File('../../corpus/extensions/$name.md').readAsStringSync(),
    ),
  (
    'security/deep_nesting',
    File('../../corpus/security/deep_nesting.md').readAsStringSync(),
  ),
];

final List<MarkdownBlockDecorationDetails> _painted =
    <MarkdownBlockDecorationDetails>[];
final List<MarkdownBlockDecorationDetails> _paintedOther =
    <MarkdownBlockDecorationDetails>[];

void _record(Canvas canvas, MarkdownBlockDecorationDetails details) =>
    _painted.add(details);

void _recordOther(Canvas canvas, MarkdownBlockDecorationDetails details) =>
    _paintedOther.add(details);

const Color _barColor = Color(0xFF3B82F6);

/// A bar three pixels wide in the start padding, beside the block.
void _gutterBar(Canvas canvas, MarkdownBlockDecorationDetails d) {
  final double x = d.textDirection == TextDirection.ltr
      ? d.rowStart - 8.0
      : d.rowStart + 5.0;
  canvas.drawRect(
    Rect.fromLTRB(x, d.rect.top, x + 3.0, d.rect.bottom),
    Paint()..color = _barColor,
  );
}

List<String> _paintedIds() => <String>[
  for (final MarkdownBlockDecorationDetails d in _painted) d.blockId,
];

/// A listenable of id sets that counts its listeners.
final class _CountingIds extends ValueNotifier<Set<String>> {
  _CountingIds(super.value);

  int listeners = 0;

  @override
  void addListener(VoidCallback listener) {
    listeners++;
    super.addListener(listener);
  }

  @override
  void removeListener(VoidCallback listener) {
    listeners--;
    super.removeListener(listener);
  }
}

/// A painter that draws nothing and reports each paint.
final class _CountingPainter extends CustomPainter {
  _CountingPainter(this.onPaint);

  final VoidCallback onPaint;

  @override
  void paint(Canvas canvas, Size size) => onPaint();

  @override
  bool shouldRepaint(_CountingPainter oldDelegate) => false;
}

Widget _app(
  Widget child, {
  TextDirection? textDirection,
  Size viewport = _viewport,
}) {
  Widget body = Align(
    alignment: Alignment.topLeft,
    child: SizedBox(
      width: viewport.width,
      height: viewport.height,
      child: child,
    ),
  );
  if (textDirection != null) {
    body = Directionality(textDirection: textDirection, child: body);
  }
  return MaterialApp(
    home: Scaffold(
      body: MarkdownTheme(data: _theme, child: body),
    ),
  );
}

Finder get _nestedAnchors =>
    find.byType(MarkdownBlockAnchor, skipOffstage: false);

Finder get _rowAnchors =>
    find.byType(MarkdownRowDecorationAnchor, skipOffstage: false);

int _count(Finder finder) => finder.evaluate().length;

/// The anchor registry of the only block host on screen.
MarkdownBlockAnchorRegistry _registry(WidgetTester tester) => tester.allStates
    .whereType<BlockAnchorHostDebug>()
    .single
    .debugAnchorRegistry!;

/// The global decoration rectangle of the first anchor of [id].
Rect _rectOf(WidgetTester tester, String id) =>
    _registry(tester).debugDecorationDetailsOf(id).first.rect;

/// Every render object below the app, in tree order.
List<RenderObject> _renderObjects(WidgetTester tester) {
  final List<RenderObject> out = <RenderObject>[];
  void visit(RenderObject node) {
    out.add(node);
    node.visitChildren(visit);
  }

  visit(tester.renderObject(find.byType(MaterialApp)));
  return out;
}

List<Type> _renderTypes(WidgetTester tester) => <Type>[
  for (final RenderObject node in _renderObjects(tester)) node.runtimeType,
];

/// The render boxes of every anchor, nested and row.
Set<RenderObject> _anchorBoxes(WidgetTester tester) => <RenderObject>{
  ...tester.renderObjectList(_nestedAnchors),
  ...tester.renderObjectList(_rowAnchors),
};

/// The ids of every block built below the top level of [doc]: children of
/// containers, items, footnote definitions, definitions and open details,
/// and HTML fragment children under [resolveHtml].
List<String> _builtNestedIds(
  MarkdownDocument doc,
  MarkdownController controller, {
  required bool resolveHtml,
}) {
  final List<String> ids = <String>[];
  void visit(MarkdownBlockNode node, {required bool top}) {
    if (!top) {
      ids.add(node.blockId);
    }
    final List<MarkdownBlockNode> children = switch (node) {
      BlockQuoteNode() => node.children,
      AlertNode() => node.children,
      ListNode() => node.items,
      ListItemNode() => node.children,
      DetailsBlockNode() =>
        controller.isDetailsOpen(node.blockId)
            ? node.children
            : const <MarkdownBlockNode>[],
      AlignedBlockNode() => node.children,
      FigureBlockNode() => node.children,
      FootnoteDefinitionNode() => node.children,
      FootnoteSectionNode() => node.definitions,
      DefinitionListNode() => <MarkdownBlockNode>[
        for (final DefinitionGroup g in node.groups)
          for (final List<MarkdownBlockNode> d in g.definitions) ...d,
      ],
      HtmlBlockNode() =>
        resolveHtml ? node.resolvedBlocks : const <MarkdownBlockNode>[],
      _ => const <MarkdownBlockNode>[],
    };
    for (final MarkdownBlockNode child in children) {
      visit(child, top: false);
    }
  }

  for (final MarkdownBlockNode block in doc.blocks) {
    visit(block, top: true);
  }
  return ids;
}

/// Global rectangles of every text leaf's first and last glyph, of every
/// paragraph render box, and of every top-level block of [doc], in tree
/// order.
List<Rect> _leafRects(WidgetTester tester, MarkdownDocument doc) {
  final List<Rect> out = <Rect>[];
  for (final MarkdownBlockNode block in doc.blocks) {
    final Finder row = find.byWidgetPredicate(
      (Widget w) =>
          w.key == ValueKey<String>(block.blockId) &&
          w is! MarkdownRowDecorationAnchor,
      skipOffstage: false,
    );
    for (final RenderBox box in tester.renderObjectList<RenderBox>(row)) {
      out.add(_globalBox(box));
    }
  }
  for (final RenderObject node in _renderObjects(tester)) {
    if (node is MarkdownTextLeaf && node.attached) {
      final MarkdownTextLeaf leaf = node as MarkdownTextLeaf;
      final int length = leaf.leafText.length;
      final Offset origin = leaf.leafBox.localToGlobal(Offset.zero);
      if (length > 0) {
        final Rect? first = leaf.textRangeRect(0, 1);
        final Rect? last = leaf.textRangeRect(length - 1, length);
        if (first != null) {
          out.add(first.shift(origin));
        }
        if (last != null) {
          out.add(last.shift(origin));
        }
      }
    } else if (node is RenderParagraph && node.attached && node.hasSize) {
      out.add(node.localToGlobal(Offset.zero) & node.size);
    }
  }
  return out;
}

/// The leaf showing exactly [text].
MarkdownTextLeaf _leaf(WidgetTester tester, String text) =>
    _renderObjects(tester)
        .whereType<MarkdownTextLeaf>()
        .firstWhere((MarkdownTextLeaf l) => l.leafText == text);

Rect _globalBox(RenderBox box) => box.localToGlobal(Offset.zero) & box.size;

/// Every element below the app that is marked to rebuild.
List<Element> _dirtyElements(WidgetTester tester) => <Element>[
  for (final Element e
      in find
          .byWidgetPredicate((Widget w) => true, skipOffstage: false)
          .evaluate())
    if (e.dirty) e,
];

String _long(String word) => List<String>.filled(120, word).join(' ');

/// Headings nested in a quote, a list item, an alert, an open `<details>`
/// body and a footnote, each after content tall in pixels and short in
/// lines.
String _nestedDocument() {
  final StringBuffer b = StringBuffer()
    ..writeln('# Nested headings')
    ..writeln()
    ..writeln('Intro.')
    ..writeln()
    ..writeln('> Quote lead ${_long('quote')}')
    ..writeln('>')
    ..writeln('> ## Quote heading')
    ..writeln()
    ..writeln('- Item lead ${_long('item')}')
    ..writeln()
    ..writeln('  ### Item heading')
    ..writeln()
    ..writeln('> [!NOTE]')
    ..writeln('> Alert lead ${_long('alert')}')
    ..writeln('>')
    ..writeln('> ### Alert heading')
    ..writeln()
    ..writeln('<details open>')
    ..writeln('<summary>Open summary</summary>')
    ..writeln()
    ..writeln('Details lead ${_long('details')}')
    ..writeln()
    ..writeln('### Details heading')
    ..writeln()
    ..writeln('</details>')
    ..writeln()
    ..writeln('Text with a note[^n].')
    ..writeln();
  for (int i = 0; i < 60; i++) {
    b
      ..writeln('Filler paragraph $i.')
      ..writeln();
  }
  b
    ..writeln('[^n]: Note lead ${_long('note')}')
    ..writeln()
    ..writeln('    #### Note heading');
  return b.toString();
}

/// Every nested heading of [doc] with the line it starts on.
List<({String id, int line})> _nestedHeadings(MarkdownDocument doc) {
  final List<({String id, int line})> out = <({String id, int line})>[];
  final Set<String> seen = <String>{};
  final int lines = doc.source.split('\n').length;
  for (int line = 1; line <= lines; line++) {
    final List<MarkdownBlockNode> path = doc.blockPathAtLine(line);
    if (path.length > 1 &&
        path.last is HeadingNode &&
        seen.add(path.last.blockId)) {
      out.add((id: path.last.blockId, line: path.last.span.startLine));
    }
  }
  return out;
}

Future<void> _jumpTo(WidgetTester tester, Future<bool> jump) async {
  await tester.pumpAndSettle();
  expect(await jump, isTrue);
  await tester.pumpAndSettle();
}

void main() {
  setUp(() {
    _painted.clear();
    _paintedOther.clear();
  });

  group('the default path', () {
    for (final bool scrollable in <bool>[true, false]) {
      testWidgets('builds no anchor, scope or registry, scrollable '
          '$scrollable', (WidgetTester tester) async {
        final StringBuffer src = StringBuffer();
        for (int i = 0; i < 200; i++) {
          src.writeln('Paragraph $i with a note[^n$i].\n');
          if (i % 50 == 0) {
            src.writeln('- item $i\n- other $i\n\n> quote $i\n');
          }
        }
        for (int i = 0; i < 200; i++) {
          src.writeln('[^n$i]: Note $i.\n');
        }
        final ScrollController scroll = ScrollController();
        addTearDown(scroll.dispose);
        await tester.pumpWidget(
          _app(
            scrollable
                ? MarkdownView(src.toString(), scrollController: scroll)
                : SingleChildScrollView(
                    controller: scroll,
                    child: MarkdownView(src.toString(), scrollable: false),
                  ),
          ),
        );
        await tester.pumpAndSettle();
        void expectNothing() {
          expect(_count(_nestedAnchors), 0);
          expect(_count(_rowAnchors), 0);
          expect(
            _count(find.byType(MarkdownBlockScope, skipOffstage: false)),
            0,
          );
          final Iterable<BlockAnchorHostDebug> hosts = tester.allStates
              .whereType<BlockAnchorHostDebug>();
          expect(hosts, isNotEmpty);
          for (final BlockAnchorHostDebug host in hosts) {
            expect(host.debugAnchorRegistryCount, 0);
            expect(host.debugSpanHandleCount, 0);
          }
        }

        expectNothing();
        scroll.jumpTo(scroll.position.maxScrollExtent);
        await tester.pumpAndSettle();
        expectNothing();
        scroll.jumpTo(0.0);
        await tester.pumpAndSettle();
        expectNothing();
        // Mutation that fails this test: the existence branch of
        // `_syncAnchorRegistry` never taken together with
        // `_mayHoldAnchorRegistry` always `true` (a registry with no reason
        // for one).
      });
    }
  });

  group('every built block has exactly one anchor and nothing moves', () {
    for (final (String label, String source) in _fixtures()) {
      for (final bool resolveHtml in <bool>[false, true]) {
        testWidgets('$label, resolveHtml $resolveHtml', (
          WidgetTester tester,
        ) async {
          final MarkdownDocument doc = _engine.parse(
            source,
            options: MarkdownOptions(resolveHtml: resolveHtml),
          );
          final MarkdownController controller = MarkdownController();
          addTearDown(controller.dispose);
          final _CountingIds ids = _CountingIds(const <String>{});
          addTearDown(ids.dispose);
          // Wide enough that the deepest fixture lays out without overflow.
          const Size wide = Size(4000.0, 3000.0);
          tester.view
            ..physicalSize = wide
            ..devicePixelRatio = 1.0;
          addTearDown(tester.view.reset);
          Future<void> show(MarkdownBlockDecorations? hook) async {
            await tester.pumpWidget(
              _app(
                SingleChildScrollView(
                  child: MarkdownView.document(
                    document: doc,
                    controller: controller,
                    scrollable: false,
                    blockDecorations: hook,
                  ),
                ),
                viewport: wide,
              ),
            );
            await tester.pumpAndSettle();
          }

          void openAll(List<MarkdownBlockNode> blocks) {
            for (final MarkdownBlockNode b in blocks) {
              if (b is DetailsBlockNode) {
                controller.setDetailsOpen(b.blockId, true);
                openAll(b.children);
              } else if (b is HtmlBlockNode && resolveHtml) {
                openAll(b.resolvedBlocks);
              } else if (b is BlockQuoteNode) {
                openAll(b.children);
              } else if (b is ListNode) {
                for (final ListItemNode item in b.items) {
                  openAll(item.children);
                }
              }
            }
          }

          await show(null);
          openAll(doc.blocks);
          await tester.pumpAndSettle();
          final List<Rect> off = _leafRects(tester, doc);

          await show(MarkdownBlockDecorations(blockIds: ids, painter: _record));
          final MarkdownBlockAnchorRegistry registry = _registry(tester);
          final List<String> nested = <String>[
            for (final MarkdownBlockAnchor a in tester.widgetList(
              _nestedAnchors,
            ))
              a.blockId,
          ]..sort();
          final List<String> expected = _builtNestedIds(
            doc,
            controller,
            resolveHtml: resolveHtml,
          )..sort();
          expect(nested, expected);
          final List<String> rows = <String>[
            for (final MarkdownRowDecorationAnchor a in tester.widgetList(
              _rowAnchors,
            ))
              a.blockId,
          ];
          expect(rows, <String>[
            for (final MarkdownBlockNode b in doc.blocks) b.blockId,
          ]);
          final List<String> registered = registry.debugRegisteredIds..sort();
          expect(registered, (<String>[...expected, ...rows])..sort());
          expect(_leafRects(tester, doc), off);
          expect(_painted, isEmpty);
          // Mutations that fail this test: no anchor at the footnote-note
          // wrap site; `_buildHtmlChildBlock` suppressing only under span
          // roots (fragment children anchored under `resolveHtml: false`);
          // a row anchor that adds padding of its own.
        });
      }
    }
  });

  testWidgets('semantics, selection, copy and taps are untouched', (
    WidgetTester tester,
  ) async {
    final SemanticsHandle semantics = tester.ensureSemantics();
    String? copied;
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
      SystemChannels.platform,
      (MethodCall call) async {
        if (call.method == 'Clipboard.setData') {
          copied = (call.arguments as Map<Object?, Object?>)['text'] as String?;
        }
        return null;
      },
    );
    addTearDown(
      () => tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
        SystemChannels.platform,
        null,
      ),
    );
    const String source =
        '# Title\n\nA [link](https://example.com) in text.\n\n'
        '> Quote with **bold**.\n>\n> Second.\n\n- one\n- two\n';
    final MarkdownDocument doc = _engine.parse(source);
    final String linkParagraph = doc.blocks[1].blockId;
    final _CountingIds ids = _CountingIds(<String>{
      linkParagraph,
      (doc.blocks[2] as BlockQuoteNode).children.first.blockId,
    });
    addTearDown(ids.dispose);
    final FocusNode focus = FocusNode();
    addTearDown(focus.dispose);
    final List<String> taps = <String>[];

    Future<(String, String)> run(MarkdownBlockDecorations? hook) async {
      await tester.pumpWidget(
        _app(
          MarkdownView.document(
            document: doc,
            focusNode: focus,
            blockDecorations: hook,
            delegates: MarkdownBuilderDelegates(
              onTapLink: (String href, String? title) => taps.add(href),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      final String tree = tester
          .binding
          .renderViews
          .first
          .owner!
          .semanticsOwner!
          .rootSemanticsNode!
          .toStringDeep(childOrder: DebugSemanticsDumpOrder.traversalOrder)
          .replaceAll(RegExp(r'#[0-9a-f]{5}\b'), '')
          .replaceAll(RegExp(r'SemanticsNode#\d+'), 'SemanticsNode')
          .replaceAll(RegExp(r'id: \d+'), 'id');
      focus.requestFocus();
      await tester.pump();
      Actions.invoke(
        focus.context!,
        const SelectAllTextIntent(SelectionChangedCause.keyboard),
      );
      await tester.pump();
      copied = null;
      Actions.invoke(focus.context!, CopySelectionTextIntent.copy);
      await tester.pump();
      final String copy = copied ?? '';
      Actions.invoke(
        focus.context!,
        const SelectAllTextIntent(SelectionChangedCause.keyboard),
      );
      await tester.pump();
      return (tree, copy);
    }

    final (String treeOff, String copyOff) = await run(null);
    await tester.pumpWidget(const SizedBox());
    final (String treeOn, String copyOn) = await run(
      MarkdownBlockDecorations(blockIds: ids, painter: _record),
    );
    expect(_paintedIds(), contains(linkParagraph));
    // The spacing below a decorated row is inside its anchor and hits
    // nothing there.
    final Rect rowRect = _rectOf(tester, linkParagraph);
    final HitTestResult hit = tester.hitTestOnBinding(
      Offset(rowRect.left + 4.0, rowRect.bottom + _theme.blockSpacing / 2.0),
    );
    final Set<RenderObject> anchors = _anchorBoxes(tester);
    expect(
      hit.path.where((HitTestEntry e) => anchors.contains(e.target)),
      isEmpty,
    );
    expect(treeOn, treeOff);
    expect(copyOn, copyOff);
    expect(copyOn, contains('A link in text.'));
    focus.unfocus();
    await tester.pump();
    await tester.tapOnText(find.textRange.ofSubstring('link'));
    await tester.pumpAndSettle();
    expect(taps, <String>['https://example.com']);
    semantics.dispose();
    // Mutations that fail this test: the anchor marking itself a semantics
    // boundary; `hitTestSelf` returning `true` (the anchor takes hits where
    // its block has nothing).
  });

  testWidgets('a set change repaints the two blocks and nothing else', (
    WidgetTester tester,
  ) async {
    final MarkdownDocument doc = _engine.parse(
      'First paragraph.\n\nSecond paragraph.\n\n> Quoted.\n>\n> Quoted two.\n\n'
      '- item one\n- item two\n\nLast paragraph.\n',
    );
    final String a = doc.blocks[0].blockId;
    final String b = doc.blocks[1].blockId;
    final _CountingIds ids = _CountingIds(<String>{a});
    addTearDown(ids.dispose);
    await tester.pumpWidget(
      _app(
        MarkdownView.document(
          document: doc,
          blockDecorations: MarkdownBlockDecorations(
            blockIds: ids,
            painter: _record,
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(_paintedIds(), <String>[a]);
    final MarkdownBlockAnchorRegistry registry = _registry(tester);
    final RenderObject anchorA = registry.debugAnchorsFor(a).single;
    final RenderObject anchorB = registry.debugAnchorsFor(b).single;
    _painted.clear();

    ids.value = <String>{b};
    for (final RenderObject anchor in _anchorBoxes(tester)) {
      expect(
        anchor.debugNeedsPaint,
        identical(anchor, anchorA) || identical(anchor, anchorB),
        reason: '$anchor',
      );
    }
    for (final RenderObject node in _renderObjects(tester)) {
      expect(node.debugNeedsLayout, isFalse, reason: '$node');
    }
    expect(_dirtyElements(tester), isEmpty);
    await tester.pump();
    expect(_paintedIds(), <String>[b]);
    // Mutations that fail this test: the host calling `setState` when the
    // set changes; repainting every anchor; `markNeedsLayout` instead of
    // `markNeedsPaint`.
  });

  testWidgets('top-level and nested geometry', (WidgetTester tester) async {
    final MarkdownDocument doc = _engine.parse(
      'Top paragraph.\n\n> - Deep paragraph\n\nAfter.\n',
    );
    final String top = doc.blocks[0].blockId;
    final BlockQuoteNode quote = doc.blocks[1] as BlockQuoteNode;
    final ListNode list = quote.children.single as ListNode;
    final String deep = list.items.single.children.single.blockId;
    final _CountingIds ids = _CountingIds(<String>{top, deep});
    addTearDown(ids.dispose);
    await tester.pumpWidget(
      _app(
        MarkdownView.document(
          document: doc,
          blockDecorations: MarkdownBlockDecorations(
            blockIds: ids,
            painter: _record,
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    final MarkdownBlockAnchorRegistry registry = _registry(tester);

    final MarkdownBlockDecorationDetails topPaint = _painted.singleWhere(
      (MarkdownBlockDecorationDetails d) => d.blockId == top,
    );
    final Rect topBox = _globalBox(registry.debugAnchorsFor(top).single);
    final Rect topRect = _rectOf(tester, top);
    expect(
      topRect,
      Rect.fromLTWH(
        topBox.left,
        topBox.top,
        topBox.width,
        topBox.height - _theme.blockSpacing,
      ),
    );
    expect(topPaint.rect.size, topRect.size);
    expect(topPaint.rowRect, topPaint.rect);
    expect(topPaint.depth, 0);

    final MarkdownBlockDecorationDetails deepPaint = _painted.singleWhere(
      (MarkdownBlockDecorationDetails d) => d.blockId == deep,
    );
    final MarkdownTextLeaf leaf = _leaf(tester, 'Deep paragraph');
    final Rect leafBox = _globalBox(leaf.leafBox);
    final Rect quoteRect = _rectOf(tester, quote.blockId);
    expect(_rectOf(tester, deep), leafBox);
    expect(deepPaint.rect.size, leafBox.size);
    expect(deepPaint.rowRect.size, quoteRect.size);
    expect(
      deepPaint.rect.topLeft - deepPaint.rowRect.topLeft,
      leafBox.topLeft - quoteRect.topLeft,
    );
    expect(deepPaint.depth, 3);
    // Mutation that fails this test: a nested anchor handing the painter
    // its row's box as its own.
  });

  group('a row leaves out exactly the spacing its row widget draws', () {
    final String source = <String>[
      'One.\n\n> Two.\n',
      for (int i = 0; i < MarkdownRenderOptions.virtualizedListMinItems; i++)
        '- item $i',
      '\nEnd.\n',
    ].join('\n');
    const Size tall = Size(600.0, 1600.0);

    /// A test view tall enough to lay out every row.
    void useTallView(WidgetTester tester) {
      tester.view
        ..physicalSize = tall
        ..devicePixelRatio = 1.0;
      addTearDown(tester.view.reset);
    }

    /// Checks every row anchor on screen against the bottom padding of the
    /// row widget it wraps, and returns how many rows there are and how
    /// many of them draw a spacing.
    ({int rows, int padded}) expectRows(WidgetTester tester) {
      int padded = 0;
      int rows = 0;
      for (final MarkdownRowDecorationAnchor w in tester.widgetList(
        _rowAnchors,
      )) {
        final RenderBox anchor = tester.renderObject(
          find.byWidget(w, skipOffstage: false),
        );
        final List<RenderBox> anchors = w.registry.debugAnchorsFor(w.blockId);
        final List<MarkdownBlockDecorationDetails> details = w.registry
            .debugDecorationDetailsOf(w.blockId);
        expect(details, hasLength(anchors.length));
        final MarkdownBlockDecorationDetails d =
            details[anchors.indexOf(anchor)];
        // The row widget's own padding, or none when it adds no spacing.
        RenderObject? node = (anchor as RenderProxyBox).child;
        while (node is! RenderPadding &&
            node is RenderObjectWithChildMixin<RenderBox>) {
          node = node.child;
        }
        final double drawn = node is RenderPadding
            ? node.padding.resolve(TextDirection.ltr).bottom
            : 0.0;
        if (drawn > 0.0) {
          padded++;
        }
        rows++;
        final Rect box = _globalBox(anchor);
        expect(
          d.rect,
          Rect.fromLTWH(
            box.left,
            box.top,
            box.width,
            d.continuesAfter ? box.height : box.height - drawn,
          ),
          reason: '${w.blockId} item ${w.itemIndex}',
        );
      }
      return (rows: rows, padded: padded);
    }

    for (final (String label, bool scrollable, bool items)
        in <(String, bool, bool)>[
          ('scrolling', true, false),
          ('scrolling, items virtualized', true, true),
          ('non-scrolling', false, false),
        ]) {
      for (final bool withController in <bool>[false, true]) {
        testWidgets('$label, controller $withController', (
          WidgetTester tester,
        ) async {
          useTallView(tester);
          final MarkdownDocument doc = _engine.parse(source);
          final _CountingIds ids = _CountingIds(<String>{
            for (final MarkdownBlockNode b in doc.blocks) b.blockId,
          });
          addTearDown(ids.dispose);
          final MarkdownController controller = MarkdownController();
          addTearDown(controller.dispose);
          await tester.pumpWidget(
            _app(
              MarkdownView.document(
                document: doc,
                controller: withController ? controller : null,
                scrollable: scrollable,
                renderOptions: MarkdownRenderOptions(
                  virtualizeContainerItems: items,
                ),
                blockDecorations: MarkdownBlockDecorations(
                  blockIds: ids,
                  painter: _record,
                ),
              ),
              viewport: tall,
            ),
          );
          await tester.pumpAndSettle();
          final int rows = items
              ? doc.blocks.length -
                    1 +
                    MarkdownRenderOptions.virtualizedListMinItems
              : doc.blocks.length;
          expect(expectRows(tester), (rows: rows, padded: rows - 1));
        });
      }
    }

    testWidgets('slivers with and without trailing spacing', (
      WidgetTester tester,
    ) async {
      useTallView(tester);
      final MarkdownDocument doc = _engine.parse(source);
      final _CountingIds ids = _CountingIds(<String>{
        for (final MarkdownBlockNode b in doc.blocks) b.blockId,
      });
      addTearDown(ids.dispose);
      final MarkdownBlockDecorations hook = MarkdownBlockDecorations(
        blockIds: ids,
        painter: _record,
      );
      await tester.pumpWidget(
        _app(
          CustomScrollView(
            slivers: <Widget>[
              SliverMarkdownDocument(
                document: doc,
                trailingBlockSpacing: true,
                blockDecorations: hook,
                renderOptions: _whole,
              ),
              SliverMarkdownDocument(
                document: doc,
                blockDecorations: hook,
                renderOptions: _whole,
              ),
            ],
          ),
          viewport: tall,
        ),
      );
      await tester.pumpAndSettle();
      final int rows = 2 * doc.blocks.length;
      expect(expectRows(tester), (rows: rows, padded: rows - 1));
    });

    testWidgets('a stream', (WidgetTester tester) async {
      useTallView(tester);
      final StreamingMarkdownController stream = StreamingMarkdownController();
      final _CountingIds ids = _CountingIds(const <String>{});
      addTearDown(ids.dispose);
      await tester.pumpWidget(
        _app(
          MarkdownView.streaming(
            controller: stream,
            blockDecorations: MarkdownBlockDecorations(
              blockIds: ids,
              painter: _record,
            ),
          ),
          viewport: tall,
        ),
      );
      stream.append('One.\n\n> Two.\n\n- a\n- b\n\nOpen tail ');
      await tester.pump();
      ids.value = <String>{
        for (final MarkdownBlockNode b in stream.document.blocks) b.blockId,
      };
      await tester.pump();
      final int rows = stream.document.blocks.length;
      expect(expectRows(tester), (rows: rows, padded: rows - 1));
      stream.finish();
      await tester.pumpAndSettle();
    });
    // Mutation that fails these tests: a host building a row widget with a
    // spacing other than the one its row anchor takes (`+ 1.0` on the
    // `blockBottomSpacing` of the freshly built row in either host's
    // `buildBlock`, or of a streamed row's slot).
  });

  testWidgets('right to left', (WidgetTester tester) async {
    final MarkdownDocument doc = _engine.parse('First.\n\n> Nested.\n');
    final String nested =
        (doc.blocks[1] as BlockQuoteNode).children.single.blockId;
    final _CountingIds ids = _CountingIds(<String>{
      nested,
      doc.blocks[0].blockId,
    });
    addTearDown(ids.dispose);
    await tester.pumpWidget(
      _app(
        MarkdownView.document(
          document: doc,
          padding: const EdgeInsetsDirectional.only(start: 12.0),
          blockDecorations: MarkdownBlockDecorations(
            blockIds: ids,
            painter: _record,
          ),
        ),
        textDirection: TextDirection.rtl,
      ),
    );
    await tester.pumpAndSettle();
    expect(_painted, hasLength(2));
    for (final MarkdownBlockDecorationDetails d in _painted) {
      expect(d.textDirection, TextDirection.rtl);
      expect(d.rowStart, d.rowRect.right);
    }
    final MarkdownBlockDecorationDetails global = _registry(tester)
        .debugDecorationDetailsOf(nested)
        .single;
    expect(global.rowStart, _viewport.width - 12.0);
    // Mutation that fails this test: the anchor taking `TextDirection.ltr`
    // instead of the ambient direction.
  });

  group('a mark outside its row', () {
    for (final TextDirection direction in TextDirection.values) {
      testWidgets('is painted in the start padding, ${direction.name}', (
        WidgetTester tester,
      ) async {
        final MarkdownDocument doc = _engine.parse(
          'Top paragraph.\n\n> Quoted paragraph.\n\nLast.\n',
        );
        final String top = doc.blocks[0].blockId;
        final String quoted =
            (doc.blocks[1] as BlockQuoteNode).children.single.blockId;
        final _CountingIds ids = _CountingIds(<String>{top, quoted});
        addTearDown(ids.dispose);
        const Key probe = ValueKey<String>('probe');
        await tester.pumpWidget(
          _app(
            RepaintBoundary(
              key: probe,
              child: MarkdownView.document(
                document: doc,
                padding: const EdgeInsetsDirectional.only(start: 12.0),
                blockDecorations: MarkdownBlockDecorations(
                  blockIds: ids,
                  painter: _gutterBar,
                ),
              ),
            ),
            textDirection: direction,
          ),
        );
        await tester.pumpAndSettle();
        final RenderRepaintBoundary boundary = tester.renderObject(
          find.byKey(probe),
        );
        final Offset origin = boundary.localToGlobal(Offset.zero);
        final ByteData bytes = (await tester.runAsync<ByteData?>(() async {
          final ui.Image image = await boundary.toImage();
          final ByteData? data = await image.toByteData();
          image.dispose();
          return data;
        }))!;
        Color at(Offset global) {
          final Offset p = global - origin;
          final int i =
              (p.dy.floor() * boundary.size.width.toInt() + p.dx.floor()) * 4;
          return Color.fromARGB(
            bytes.getUint8(i + 3),
            bytes.getUint8(i),
            bytes.getUint8(i + 1),
            bytes.getUint8(i + 2),
          );
        }

        final bool ltr = direction == TextDirection.ltr;
        for (final String id in <String>[top, quoted]) {
          final MarkdownBlockDecorationDetails d = _registry(tester)
              .debugDecorationDetailsOf(id)
              .single;
          expect(d.textDirection, direction);
          final double y = d.rect.center.dy;
          final double start = ltr ? d.rowStart - 6.5 : d.rowStart + 6.5;
          expect(at(Offset(start, y)), _barColor, reason: id);
          expect(at(Offset(start, d.rect.bottom + 2.0)), isNot(_barColor));
        }
        // Mutations that fail this test: the anchor taking
        // `TextDirection.ltr` instead of the ambient direction (the right to
        // left bar lands on the left); a clip at the row anchor (the bar
        // outside the row is cut away).
      });
    }
  });

  testWidgets('a block outside the built range is neither built nor painted', (
    WidgetTester tester,
  ) async {
    final StringBuffer src = StringBuffer();
    for (int i = 0; i < 2000; i++) {
      src.writeln('Paragraph $i.\n');
    }
    final MarkdownDocument doc = _engine.parse(src.toString());
    final MarkdownBlockNode last = doc.blocks.last;
    final MarkdownController controller = MarkdownController();
    addTearDown(controller.dispose);
    final ScrollController scroll = ScrollController();
    addTearDown(scroll.dispose);
    final _CountingIds ids = _CountingIds(<String>{last.blockId});
    addTearDown(ids.dispose);
    await tester.pumpWidget(
      _app(
        MarkdownView.document(
          document: doc,
          controller: controller,
          scrollController: scroll,
          blockDecorations: MarkdownBlockDecorations(
            blockIds: ids,
            painter: _record,
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    final MarkdownBlockAnchorRegistry registry = _registry(tester);
    expect(registry.debugAnchorsFor(last.blockId), isEmpty);
    expect(_painted, isEmpty);
    expect(scroll.offset, 0.0);

    await _jumpTo(tester, controller.scrollToLine(last.span.startLine));
    expect(_paintedIds(), contains(last.blockId));
    expect(registry.debugAnchorsFor(last.blockId), hasLength(1));

    scroll.jumpTo(0.0);
    await tester.pumpAndSettle();
    expect(registry.debugAnchorsFor(last.blockId), isEmpty);
    // Mutation that fails this test: an anchor that does not unregister in
    // `detach` (its registration outlives the row).
  });

  group('a list built item by item, decorated as a whole', () {
    String listSource(int items, {String lead = 'Lead.\n\n'}) {
      final StringBuffer b = StringBuffer(lead);
      for (int i = 0; i < items; i++) {
        b.writeln('- Item $i');
      }
      b.writeln('\nAfter the list.');
      return b.toString();
    }

    /// Each mounted row's details by item index, read while scrolling the
    /// whole view, with rectangles in scroll coordinates.
    Future<Map<int, MarkdownBlockDecorationDetails>> segments(
      WidgetTester tester,
      ScrollController scroll,
      String listId,
    ) async {
      final Map<int, MarkdownBlockDecorationDetails> out =
          <int, MarkdownBlockDecorationDetails>{};
      Future<void> read() async {
        final MarkdownBlockAnchorRegistry registry = _registry(tester);
        final List<RenderBox> anchors = registry.debugAnchorsFor(listId);
        final List<MarkdownBlockDecorationDetails> details = registry
            .debugDecorationDetailsOf(listId);
        expect(details, hasLength(anchors.length));
        for (final MarkdownRowDecorationAnchor w in tester.widgetList(
          _rowAnchors,
        )) {
          if (w.blockId != listId) {
            continue;
          }
          final RenderObject box = tester.renderObject(
            find.byWidget(w, skipOffstage: false),
          );
          final MarkdownBlockDecorationDetails d =
              details[anchors.indexOf(box as RenderBox)];
          out[w.itemIndex!] = MarkdownBlockDecorationDetails(
            blockId: d.blockId,
            rect: d.rect.shift(Offset(0.0, scroll.offset)),
            rowRect: d.rowRect.shift(Offset(0.0, scroll.offset)),
            depth: d.depth,
            textDirection: d.textDirection,
            continuesBefore: d.continuesBefore,
            continuesAfter: d.continuesAfter,
          );
        }
      }

      scroll.jumpTo(0.0);
      await tester.pumpAndSettle();
      for (double y = 0.0; ; y += 100.0) {
        scroll.jumpTo(y.clamp(0.0, scroll.position.maxScrollExtent));
        await tester.pumpAndSettle();
        await read();
        if (y >= scroll.position.maxScrollExtent) {
          break;
        }
      }
      return out;
    }

    /// The list's box, without its spacing, as the view draws it when it
    /// builds the list whole, in scroll coordinates.
    Future<Rect> wholeListBox(
      WidgetTester tester,
      MarkdownDocument doc,
      MarkdownThemeData theme,
    ) async {
      final ScrollController scroll = ScrollController();
      addTearDown(scroll.dispose);
      final String listId = doc.blocks.whereType<ListNode>().single.blockId;
      await tester.pumpWidget(
        _app(
          MarkdownView.document(
            key: const ValueKey<String>('whole list'),
            document: doc,
            theme: theme,
            scrollController: scroll,
            renderOptions: _whole,
          ),
        ),
      );
      await tester.pumpAndSettle();
      final RenderBox box = tester.renderObject(
        find.byKey(ValueKey<String>(listId), skipOffstage: false),
      );
      final Rect global = _globalBox(box);
      return Rect.fromLTWH(
        global.left,
        global.top + scroll.offset,
        global.width,
        global.height - theme.blockSpacing,
      );
    }

    void expectTiles(Map<int, MarkdownBlockDecorationDetails> rows, Rect list) {
      final List<int> order = rows.keys.toList()..sort();
      expect(order, List<int>.generate(order.length, (int i) => i));
      for (int i = 0; i < order.length; i++) {
        final MarkdownBlockDecorationDetails d = rows[i]!;
        expect(d.continuesBefore, i > 0, reason: 'row $i');
        expect(d.continuesAfter, i < order.length - 1, reason: 'row $i');
        expect(d.rowRect, d.rect);
        expect(d.depth, 0);
        expect(d.rect.left, list.left);
        expect(d.rect.width, list.width);
        if (i > 0) {
          expect(
            d.rect.top,
            moreOrLessEquals(rows[i - 1]!.rect.bottom),
            reason: 'row $i',
          );
        }
      }
      expect(rows[0]!.rect.top, moreOrLessEquals(list.top));
      expect(rows[order.last]!.rect.bottom, moreOrLessEquals(list.bottom));
    }

    for (final bool sameGap in <bool>[false, true]) {
      testWidgets('segments tile the list through an insert and an append, '
          'item gap equal to block spacing $sameGap', (
        WidgetTester tester,
      ) async {
        final MarkdownThemeData theme = sameGap
            ? const MarkdownThemeData.light(
                blockSpacing: 4.0,
                listMetrics: MarkdownListMetrics(tightItemSpacing: 4.0),
              )
            : _theme;
        final MarkdownController controller = MarkdownController();
        addTearDown(controller.dispose);
        final ScrollController scroll = ScrollController();
        addTearDown(scroll.dispose);
        final _CountingIds ids = _CountingIds(const <String>{});
        addTearDown(ids.dispose);
        final MarkdownBlockDecorations hook = MarkdownBlockDecorations(
          blockIds: ids,
          painter: _record,
        );
        Future<void> show(String source) async {
          await tester.pumpWidget(
            _app(
              MarkdownView(
                source,
                theme: theme,
                controller: controller,
                scrollController: scroll,
                renderOptions: const MarkdownRenderOptions(
                  virtualizeContainerItems: true,
                ),
                blockDecorations: hook,
              ),
            ),
          );
          await tester.pumpAndSettle();
        }

        String source = listSource(20);
        await show(source);
        final String listId = controller.document.blocks
            .whereType<ListNode>()
            .single
            .blockId;
        ids.value = <String>{listId};
        await tester.pumpAndSettle();
        Map<int, MarkdownBlockDecorationDetails> rows = await segments(
          tester,
          scroll,
          listId,
        );
        expect(rows, hasLength(20));
        expectTiles(
          rows,
          await wholeListBox(tester, _engine.parse(source), theme),
        );

        // Insert an item at index 0.
        await show(source);
        scroll.jumpTo(0.0);
        await tester.pumpAndSettle();
        _painted.clear();
        source = source.replaceFirst('- Item 0', '- Item new\n- Item 0');
        await show(source);
        expect(
          controller.document.blocks.whereType<ListNode>().single.blockId,
          listId,
        );
        expect(
          _painted.where(
            (MarkdownBlockDecorationDetails d) =>
                d.continuesBefore && d.continuesAfter,
          ),
          isNotEmpty,
          reason: 'the row that held item 0 repaints as row 1',
        );
        rows = await segments(tester, scroll, listId);
        expect(rows, hasLength(21));
        expectTiles(
          rows,
          await wholeListBox(tester, _engine.parse(source), theme),
        );

        // Append an item.
        await show(source);
        scroll.jumpTo(scroll.position.maxScrollExtent);
        await tester.pumpAndSettle();
        _painted.clear();
        source = source.replaceFirst('- Item 19', '- Item 19\n- Item 20');
        await show(source);
        expect(
          _painted.where(
            (MarkdownBlockDecorationDetails d) =>
                d.continuesBefore && d.continuesAfter,
          ),
          isNotEmpty,
          reason: 'the former last row repaints with rows after it',
        );
        rows = await segments(tester, scroll, listId);
        expect(rows, hasLength(22));
        expectTiles(
          rows,
          await wholeListBox(tester, _engine.parse(source), theme),
        );
        // Mutations that fail this test: a segment rect not extended over
        // the row gap; the row anchor built inside the cached row widget
        // (its item index and count come from the cache); `setRow` not
        // repainting when `continuesBefore` or `continuesAfter` changes.
      });
    }

    testWidgets('an append repaints the blocks decorated inside the former '
        'last row with its new rowRect', (WidgetTester tester) async {
      const MarkdownThemeData theme = MarkdownThemeData.light(
        blockSpacing: 4.0,
        listMetrics: MarkdownListMetrics(tightItemSpacing: 4.0),
      );
      final MarkdownController controller = MarkdownController();
      addTearDown(controller.dispose);
      final ScrollController scroll = ScrollController();
      addTearDown(scroll.dispose);
      final _CountingIds ids = _CountingIds(const <String>{});
      addTearDown(ids.dispose);
      final MarkdownBlockDecorations hook = MarkdownBlockDecorations(
        blockIds: ids,
        painter: _record,
      );
      Future<void> show(String source) async {
        await tester.pumpWidget(
          _app(
            MarkdownView(
              source,
              theme: theme,
              controller: controller,
              scrollController: scroll,
              renderOptions: const MarkdownRenderOptions(
                virtualizeContainerItems: true,
              ),
              // The alert's body sits below a repaint boundary of its own,
              // so only a repaint aimed at its anchor redraws its mark.
              delegates: MarkdownBuilderDelegates(
                alertBuilder: (BuildContext c, AlertNode n, Widget body) =>
                    RepaintBoundary(child: body),
              ),
              blockDecorations: hook,
            ),
          ),
        );
        await tester.pumpAndSettle();
      }

      final String lead = listSource(19).replaceFirst(
        '\nAfter the list.',
        '- > [!NOTE]\n  > Inner note.\n\nAfter the list.',
      );
      await show(lead);
      final ListNode list = controller.document.blocks
          .whereType<ListNode>()
          .single;
      expect(list.items, hasLength(20));
      final ListItemNode last = list.items.last;
      final String item = last.blockId;
      final String inner =
          (last.children.single as AlertNode).children.single.blockId;
      scroll.jumpTo(scroll.position.maxScrollExtent);
      await tester.pumpAndSettle();
      ids.value = <String>{item, inner};
      await tester.pumpAndSettle();
      final MarkdownBlockAnchorRegistry registry = _registry(tester);
      final Map<String, Size> before = <String, Size>{
        for (final String id in <String>[item, inner])
          id: registry.debugDecorationDetailsOf(id).single.rowRect.size,
      };

      _painted.clear();
      await show(
        lead.replaceFirst('\nAfter the list.', '- Item 20\n\nAfter the list.'),
      );
      final ListNode grown = controller.document.blocks
          .whereType<ListNode>()
          .single;
      expect(grown.items, hasLength(21));
      expect(grown.items[19].blockId, item);
      expect(_paintedIds(), containsAll(<String>[item, inner]));
      for (final String id in <String>[item, inner]) {
        final Size now = registry
            .debugDecorationDetailsOf(id)
            .single
            .rowRect
            .size;
        expect(
          now,
          Size(before[id]!.width, before[id]!.height + theme.blockSpacing),
          reason: id,
        );
        expect(
          _painted
              .lastWhere((MarkdownBlockDecorationDetails d) => d.blockId == id)
              .rowRect
              .size,
          now,
          reason: id,
        );
      }
      // Mutations that fail this test: `setRow` repainting only when the
      // row's own id is decorated (neither block repaints); `setRow`
      // repainting the row's own layer instead of each decorated anchor in
      // it (the block below the alert's repaint boundary keeps its mark).
    });
  });

  testWidgets('a block in a closed disclosure paints once it opens', (
    WidgetTester tester,
  ) async {
    final MarkdownDocument doc = _engine.parse(
      '<details>\n<summary>Summary</summary>\n\nHidden body.\n\n</details>\n',
    );
    final DetailsBlockNode details = doc.blocks.single as DetailsBlockNode;
    final String body = details.children.single.blockId;
    final MarkdownController controller = MarkdownController();
    addTearDown(controller.dispose);
    final _CountingIds ids = _CountingIds(<String>{body});
    addTearDown(ids.dispose);
    await tester.pumpWidget(
      _app(
        MarkdownView.document(
          document: doc,
          controller: controller,
          blockDecorations: MarkdownBlockDecorations(
            blockIds: ids,
            painter: _record,
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(_painted, isEmpty);
    expect(_registry(tester).debugAnchorsFor(body), isEmpty);
    controller.setDetailsOpen(details.blockId, true);
    await tester.pumpAndSettle();
    expect(_paintedIds(), <String>[body]);
    // Mutation that fails this test: a closed disclosure building its body
    // (the body's blocks register and paint while closed).
  });

  testWidgets('edits keep the mark on its block', (WidgetTester tester) async {
    final _CountingIds ids = _CountingIds(const <String>{});
    addTearDown(ids.dispose);
    final MarkdownController controller = MarkdownController();
    addTearDown(controller.dispose);
    final MarkdownBlockDecorations hook = MarkdownBlockDecorations(
      blockIds: ids,
      painter: _record,
    );
    Future<void> show(String source) async {
      await tester.pumpWidget(
        _app(
          MarkdownView(source, controller: controller, blockDecorations: hook),
        ),
      );
      await tester.pumpAndSettle();
    }

    String source = 'Lead.\n\n> Alpha para.\n>\n> Beta para.\n';
    await show(source);
    final BlockQuoteNode quote =
        controller.document.blocks[1] as BlockQuoteNode;
    final String alpha = quote.children.first.blockId;
    ids.value = <String>{alpha};
    await tester.pumpAndSettle();
    expect(
      _rectOf(tester, alpha),
      _globalBox(_leaf(tester, 'Alpha para.').leafBox),
    );

    // Two lines above shift the block; the set is not republished. The
    // decorated row moves with its layer, mark included.
    source = 'Added.\n\n$source';
    await show(source);
    expect(_registry(tester).isDecorated(alpha), isTrue);
    expect(
      _rectOf(tester, alpha),
      _globalBox(_leaf(tester, 'Alpha para.').leafBox),
    );

    // A paragraph inserted before it inside the quote: the quote's first
    // anchor now shows the new paragraph, and the host decorates the id the
    // edited document gives the line.
    source = source.replaceFirst(
      '> Alpha para.',
      '> New para.\n>\n> Alpha para.',
    );
    await show(source);
    final MarkdownDocument edited = controller.document;
    final String alphaNow = edited
        .blockPathAtLine(edited.source.split('\n').indexOf('> Alpha para.') + 1)
        .last
        .blockId;
    ids.value = <String>{alphaNow};
    await tester.pumpAndSettle();
    expect(_registry(tester).debugAnchorsFor(alphaNow), hasLength(1));
    expect(
      _rectOf(tester, alphaNow),
      _globalBox(_leaf(tester, 'Alpha para.').leafBox),
    );

    // A block quote's only child that becomes a heading takes a fresh id
    // while the quote keeps its own. The quote builds its child in the same
    // unkeyed slot, so the anchor that marked the paragraph is updated in
    // place with the heading's id.
    const String v1Source = 'Intro.\n\n> Quoted text.\n\nOutro.\n';
    final MarkdownDocument v1 = _engine.parse(v1Source);
    final MarkdownDocument v2 = reconcileBlockIds(
      v1,
      _engine.parse('Intro.\n\n> # Quoted text\n\nOutro.\n'),
    );
    final String paragraph =
        (v1.blocks[1] as BlockQuoteNode).children.single.blockId;
    final String heading =
        (v2.blocks[1] as BlockQuoteNode).children.single.blockId;
    expect(v2.blocks[1].blockId, v1.blocks[1].blockId);
    expect(heading, isNot(paragraph));
    ids.value = <String>{paragraph, heading};
    Future<void> showDocument(MarkdownDocument doc) async {
      await tester.pumpWidget(
        _app(MarkdownView.document(document: doc, blockDecorations: hook)),
      );
      await tester.pumpAndSettle();
    }

    await showDocument(v1);
    final RenderBox paragraphBox = _registry(tester)
        .debugAnchorsFor(paragraph)
        .single;
    _painted.clear();
    await showDocument(v2);
    expect(
      _registry(tester).debugAnchorsFor(heading).single,
      same(paragraphBox),
    );
    expect(_registry(tester).debugAnchorsFor(paragraph), isEmpty);
    expect(_paintedIds(), <String>[heading]);
    expect(
      _rectOf(tester, heading),
      _globalBox(_leaf(tester, 'Quoted text').leafBox),
    );
    // Mutation that fails this test: the anchor taking its id in
    // `createRenderObject` only (a reused anchor keeps the id it was built
    // with, so the mark stays on the paragraph that took its place).
  });

  group('streaming', () {
    /// A viewport tall enough to show every streamed block.
    Size tall(WidgetTester tester) {
      const Size size = Size(600.0, 4000.0);
      tester.view
        ..physicalSize = size
        ..devicePixelRatio = 1.0;
      addTearDown(tester.view.reset);
      return size;
    }

    List<String> chunks() => <String>[
      for (int i = 0; i < 12; i++)
        'Chunk $i paragraph.\n\n> Quote $i first.\n>\n> Quote $i second.\n\n',
    ];

    testWidgets('a decorated stream stays on its widget paths', (
      WidgetTester tester,
    ) async {
      final StreamingMarkdownController stream = StreamingMarkdownController();
      final _CountingIds ids = _CountingIds(const <String>{});
      addTearDown(ids.dispose);
      final Size size = tall(tester);
      await tester.pumpWidget(
        _app(
          MarkdownView.streaming(
            controller: stream,
            blockDecorations: MarkdownBlockDecorations(
              blockIds: ids,
              painter: _record,
            ),
          ),
          viewport: size,
        ),
      );
      for (final String chunk in chunks()) {
        stream.append(chunk);
        await tester.pump();
        expect(_count(find.byType(MarkdownStreamingCanvasLeaf)), 0);
      }
      stream.append('Open tail ');
      await tester.pump();
      final MarkdownDocument doc = stream.document;
      final String settled = doc.blocks.first.blockId;
      final String tail = doc.blocks.last.blockId;
      ids.value = <String>{settled, tail};
      await tester.pump();
      expect(_paintedIds(), containsAll(<String>[settled, tail]));
      expect(_count(find.byType(MarkdownStreamingCanvasLeaf)), 0);
      stream.finish();
      await tester.pumpAndSettle();
      expect(_count(find.byType(MarkdownStreamingCanvasLeaf)), 0);
      // Mutations that fail this test: the hook left out of the full-canvas
      // choice or of the canvas-tail choice.
    });

    for (final bool consumerBuilder in <bool>[false, true]) {
      testWidgets('switching the hook between chunks, consumer builder '
          '$consumerBuilder', (WidgetTester tester) async {
        final MarkdownBuilderDelegates delegates = consumerBuilder
            ? MarkdownBuilderDelegates(
                codeBlockBuilder: (BuildContext c, CodeBlockNode n) =>
                    const SizedBox(height: 10.0),
              )
            : const MarkdownBuilderDelegates();
        final _CountingIds ids = _CountingIds(const <String>{});
        addTearDown(ids.dispose);
        final MarkdownBlockDecorations first = MarkdownBlockDecorations(
          blockIds: ids,
          painter: _record,
        );
        final MarkdownBlockDecorations second = MarkdownBlockDecorations(
          blockIds: ids,
          painter: _recordOther,
        );

        final Size size = tall(tester);

        Future<int> run(Map<int, MarkdownBlockDecorations?> switches) async {
          final StreamingMarkdownController stream =
              StreamingMarkdownController();
          MarkdownBlockDecorations? hook;
          Future<void> show() async {
            await tester.pumpWidget(
              _app(
                MarkdownView.streaming(
                  controller: stream,
                  delegates: delegates,
                  blockDecorations: hook,
                ),
                viewport: size,
              ),
            );
          }

          List<String> quoted() => <String>[
            for (final MarkdownBlockNode b in stream.document.blocks)
              if (b is BlockQuoteNode) b.children.first.blockId,
          ];

          /// Checks the view after a switch to [hook] and again after the
          /// next chunk.
          void expectHook() {
            final List<String> decorated = quoted();
            if (hook == null) {
              expect(_count(_nestedAnchors), 0);
              expect(_count(_rowAnchors), 0);
              return;
            }
            // A settled prefix and a widget-built tail.
            expect(_count(find.byType(SliverMarkdownDocument)), 2);
            expect(_count(find.byType(MarkdownStreamingCanvasLeaf)), 0);
            expect(_count(_nestedAnchors), greaterThan(0));
            final List<MarkdownBlockDecorationDetails> painted =
                identical(hook, first) ? _painted : _paintedOther;
            expect(<String>[
              for (final MarkdownBlockDecorationDetails d in painted) d.blockId,
            ], containsAll(decorated));
          }

          await show();
          final List<String> all = chunks();
          for (int i = 0; i < all.length; i++) {
            if (switches.containsKey(i)) {
              ids.value = quoted().toSet();
              await tester.pump();
              _painted.clear();
              _paintedOther.clear();
              hook = switches[i];
              await show();
              await tester.pump();
              expectHook();
            }
            stream.append(all[i]);
            await tester.pump();
            if (switches.containsKey(i)) {
              ids.value = quoted().toSet();
              await tester.pump();
              expectHook();
            }
          }
          stream.append('Open tail ');
          await tester.pump();
          int handles = 0;
          for (final BlockAnchorHostDebug host
              in tester.allStates.whereType<BlockAnchorHostDebug>()) {
            handles += host.debugSpanHandleCount;
          }
          await tester.pumpWidget(const SizedBox());
          return handles;
        }

        final int never = await run(const <int, MarkdownBlockDecorations?>{});
        final int switched = await run(<int, MarkdownBlockDecorations?>{
          3: first,
          6: second,
          9: null,
        });
        expect(switched, never);
        expect(ids.listeners, 0);
        // Mutations that fail this test: the hook left out of the stream's
        // `nonCanvasConfigChanged`; the hook not recorded in
        // `_recordStreamPayloadMeta`; `blockAnchors` left out of
        // `MarkdownBlockRenderContext.==` (a slot reuses its inner built
        // without anchors).
      });
    }
  });

  testWidgets('a non-scrolling view and two slivers sharing one set', (
    WidgetTester tester,
  ) async {
    final MarkdownDocument first = _engine.parse('One.\n\n> Two.\n');
    // Ids are per document: [four] exists only in the second one.
    final MarkdownDocument second = _engine.parse(
      'Three.\n\nMore.\n\n> Four.\n',
    );
    final String two =
        (first.blocks[1] as BlockQuoteNode).children.single.blockId;
    final String four =
        (second.blocks[2] as BlockQuoteNode).children.single.blockId;
    expect(four, isNot(two));
    final _CountingIds ids = _CountingIds(<String>{two, four});
    addTearDown(ids.dispose);
    final MarkdownBlockDecorations hook = MarkdownBlockDecorations(
      blockIds: ids,
      painter: _record,
    );
    await tester.pumpWidget(
      _app(
        MarkdownView.document(
          document: first,
          scrollable: false,
          blockDecorations: hook,
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(_paintedIds(), <String>[two]);

    _painted.clear();
    await tester.pumpWidget(
      _app(
        CustomScrollView(
          slivers: <Widget>[
            SliverMarkdownDocument(document: first, blockDecorations: hook),
            SliverMarkdownDocument(document: second, blockDecorations: hook),
          ],
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(ids.listeners, 2);
    expect(_paintedIds(), containsAll(<String>[two, four]));
    ids.value = const <String>{};
    await tester.pump();
    _painted.clear();
    ids.value = <String>{four};
    await tester.pump();
    expect(_paintedIds(), <String>[four]);
    // Mutation that fails this test: only the sliver host wrapping its rows
    // (the non-scrolling view paints nothing).
  });

  group('switching the hook on and off', () {
    for (final bool virtualize in <bool>[false, true]) {
      for (final bool consumerBuilder in <bool>[false, true]) {
        testWidgets('virtualize $virtualize, consumer builder '
            '$consumerBuilder', (WidgetTester tester) async {
          final StringBuffer src = StringBuffer(_nestedDocument());
          src.writeln('```\ncode\n```\n');
          for (int i = 0; i < 20; i++) {
            src.writeln('- Item $i\n\n  > quoted $i\n');
          }
          final MarkdownDocument doc = _engine.parse(src.toString());
          final MarkdownBuilderDelegates delegates = consumerBuilder
              ? MarkdownBuilderDelegates(
                  codeBlockBuilder: (BuildContext c, CodeBlockNode n) =>
                      const SizedBox(height: 10.0),
                )
              : const MarkdownBuilderDelegates();
          final ScrollController scroll = ScrollController();
          addTearDown(scroll.dispose);
          final _CountingIds ids = _CountingIds(<String>{
            doc.blocks[1].blockId,
          });
          addTearDown(ids.dispose);
          Future<void> show(bool on) async {
            await tester.pumpWidget(
              _app(
                MarkdownView.document(
                  document: doc,
                  scrollController: scroll,
                  delegates: delegates,
                  renderOptions: MarkdownRenderOptions(
                    virtualizeContainerItems: virtualize,
                  ),
                  blockDecorations: on
                      ? MarkdownBlockDecorations(
                          blockIds: ids,
                          painter: _record,
                        )
                      : null,
                ),
              ),
            );
            await tester.pumpAndSettle();
          }

          Future<void> scrollThrough() async {
            scroll.jumpTo(scroll.position.maxScrollExtent);
            await tester.pumpAndSettle();
            scroll.jumpTo(0.0);
            await tester.pumpAndSettle();
          }

          int spanHandles() => tester.allStates
              .whereType<BlockAnchorHostDebug>()
              .single
              .debugSpanHandleCount;

          await show(false);
          await scrollThrough();
          final List<Type> never = _renderTypes(tester);
          final int neverHandles = spanHandles();
          final int neverScopes = _count(
            find.byType(MarkdownBlockScope, skipOffstage: false),
          );

          await show(true);
          expect(_count(_nestedAnchors), greaterThan(0));
          expect(_count(_rowAnchors), greaterThan(0));
          expect(_paintedIds(), contains(doc.blocks[1].blockId));
          await scrollThrough();

          await show(false);
          expect(_count(_nestedAnchors), 0);
          expect(_count(_rowAnchors), 0);
          expect(
            tester.allStates
                .whereType<BlockAnchorHostDebug>()
                .single
                .debugAnchorRegistryCount,
            0,
          );
          expect(ids.listeners, 0);
          expect(spanHandles(), neverHandles);
          expect(
            _count(find.byType(MarkdownBlockScope, skipOffstage: false)),
            neverScopes,
          );
          if (!consumerBuilder) {
            expect(neverHandles, 0);
            expect(neverScopes, 0);
          }
          expect(_renderTypes(tester), never);

          await show(true);
          expect(ids.listeners, 1);
          await tester.pumpWidget(const SizedBox());
          expect(ids.listeners, 0);
          // Mutations that fail this test: the hook creating span handles
          // (the registry added to `baseNeedsScope`); the listener kept when
          // the hook goes; the registry outliving the hook with no jump
          // controller.
        });
      }
    }
  });

  group('replacing the hook', () {
    testWidgets('an unequal painter repaints the decorated blocks only', (
      WidgetTester tester,
    ) async {
      final MarkdownDocument doc = _engine.parse('One.\n\nTwo.\n\nThree.\n');
      final _CountingIds ids = _CountingIds(<String>{doc.blocks[1].blockId});
      addTearDown(ids.dispose);
      Future<void> show(
        MarkdownBlockDecorations hook, {
        EnginePhase phase = EnginePhase.sendSemanticsUpdate,
      }) async {
        await tester.pumpWidget(
          _app(MarkdownView.document(document: doc, blockDecorations: hook)),
          phase: phase,
        );
      }

      await show(MarkdownBlockDecorations(blockIds: ids, painter: _record));
      await tester.pumpAndSettle();
      final MarkdownBlockAnchorRegistry registry = _registry(tester);
      _painted.clear();

      // An equal instance changes nothing.
      await show(
        MarkdownBlockDecorations(blockIds: ids, painter: _record),
        phase: EnginePhase.layout,
      );
      for (final RenderObject anchor in _anchorBoxes(tester)) {
        expect(anchor.debugNeedsPaint, isFalse);
      }
      tester.binding.scheduleFrame();
      await tester.pump();
      expect(_painted, isEmpty);

      await show(
        MarkdownBlockDecorations(blockIds: ids, painter: _recordOther),
        phase: EnginePhase.layout,
      );
      final RenderObject decorated = registry
          .debugAnchorsFor(doc.blocks[1].blockId)
          .single;
      for (final RenderObject anchor in _anchorBoxes(tester)) {
        expect(anchor.debugNeedsPaint, identical(anchor, decorated));
      }
      // The frame stopped after layout; finish it with a paint.
      tester.binding.scheduleFrame();
      await tester.pump();
      expect(_painted, isEmpty);
      expect(_paintedOther, hasLength(1));
      // Mutation that fails this test: comparing hooks by `blockIds` only
      // (the painter change is missed).
    });

    testWidgets('an equal instance pushes no stream payload', (
      WidgetTester tester,
    ) async {
      final StreamingMarkdownController stream = StreamingMarkdownController();
      final _CountingIds ids = _CountingIds(const <String>{});
      addTearDown(ids.dispose);
      Future<void> show() async {
        await tester.pumpWidget(
          _app(
            MarkdownView.streaming(
              controller: stream,
              blockDecorations: MarkdownBlockDecorations(
                blockIds: ids,
                painter: _record,
              ),
            ),
          ),
        );
        await tester.pump();
      }

      await show();
      stream.append('One.\n\nTwo.\n\nThree.\n\nOpen ');
      await tester.pump();
      final List<SliverMarkdownDocument> before = tester
          .widgetList<SliverMarkdownDocument>(
            find.byType(SliverMarkdownDocument),
          )
          .toList();
      expect(before, isNotEmpty);
      await show();
      final List<SliverMarkdownDocument> after = tester
          .widgetList<SliverMarkdownDocument>(
            find.byType(SliverMarkdownDocument),
          )
          .toList();
      expect(after, hasLength(before.length));
      for (int i = 0; i < before.length; i++) {
        expect(after[i], same(before[i]));
      }
      // Mutation that fails this test: comparing hooks by identity in the
      // stream's `nonCanvasConfigChanged` (every rebuild pushes payloads).
    });
  });

  group('one anchor per id', () {
    test('unregistering one anchor leaves the other decorated', () {
      final MarkdownBlockAnchorRegistry registry =
          MarkdownBlockAnchorRegistry();
      final _CountingIds ids = _CountingIds(const <String>{});
      addTearDown(ids.dispose);
      final RenderBox a = RenderConstrainedBox(
        additionalConstraints: const BoxConstraints(),
      );
      final RenderBox b = RenderConstrainedBox(
        additionalConstraints: const BoxConstraints(),
      );
      registry
        ..register('x', a)
        ..register('x', b);
      expect(
        registry.update(
          MarkdownBlockDecorations(blockIds: ids, painter: _record),
        ),
        isTrue,
      );
      ids.value = <String>{'x'};
      expect(registry.isDecorated('x'), isTrue);
      registry.unregister('x', a);
      expect(registry.debugAnchorsFor('x'), <RenderBox>[b]);
      registry.unregister('x', b);
      expect(registry.debugAnchorsFor('x'), isEmpty);
      expect(registry.update(null), isTrue);
      expect(ids.listeners, 0);
      // Mutation that fails this test: `unregister` removing the id's whole
      // entry instead of the one anchor.
    });

    testWidgets('a row whose widget type changes under one id', (
      WidgetTester tester,
    ) async {
      final MarkdownDocument doc = _engine.parse(
        'Lead.\n\n> Nested para.\n\nAfter.\n',
      );
      final String nested =
          (doc.blocks[1] as BlockQuoteNode).children.single.blockId;
      final _CountingIds ids = _CountingIds(<String>{
        nested,
        doc.blocks[0].blockId,
      });
      addTearDown(ids.dispose);
      final MarkdownController controller = MarkdownController();
      addTearDown(controller.dispose);
      final MarkdownBlockDecorations hook = MarkdownBlockDecorations(
        blockIds: ids,
        painter: _record,
      );
      for (final bool scrollable in <bool>[true, false]) {
        Future<void> show(MarkdownController? c) async {
          await tester.pumpWidget(
            _app(
              MarkdownView.document(
                document: doc,
                controller: c,
                scrollable: scrollable,
                blockDecorations: hook,
              ),
            ),
          );
          await tester.pumpAndSettle();
        }

        await show(null);
        _painted.clear();
        await show(controller);
        final MarkdownBlockAnchorRegistry registry = _registry(tester);
        expect(registry.debugAnchorsFor(nested), hasLength(1));
        expect(registry.debugAnchorsFor(doc.blocks[0].blockId), hasLength(1));
        expect(_paintedIds().where((String id) => id == nested), hasLength(1));
        await tester.pumpWidget(const SizedBox());
      }
      // Mutation that fails this test: an anchor that does not unregister in
      // `detach` (the replaced row leaves a second registration).
    });

    testWidgets('an anchor rebound to another id or registry repaints', (
      WidgetTester tester,
    ) async {
      final _CountingIds ids = _CountingIds(<String>{'b'});
      addTearDown(ids.dispose);
      final _CountingIds otherIds = _CountingIds(<String>{'b'});
      addTearDown(otherIds.dispose);
      final MarkdownBlockAnchorRegistry registry = MarkdownBlockAnchorRegistry()
        ..update(MarkdownBlockDecorations(blockIds: ids, painter: _record));
      final MarkdownBlockAnchorRegistry other = MarkdownBlockAnchorRegistry()
        ..update(
          MarkdownBlockDecorations(blockIds: otherIds, painter: _recordOther),
        );
      int contentPaints = 0;
      // The row and its content stay the same widgets throughout, so only
      // the nested anchor's own rebinding can repaint it.
      final Widget content = CustomPaint(
        size: const Size(100.0, 20.0),
        painter: _CountingPainter(() => contentPaints++),
      );
      Widget tree(MarkdownBlockAnchorRegistry nested, String id) =>
          Directionality(
            textDirection: TextDirection.ltr,
            child: Align(
              alignment: Alignment.topLeft,
              child: MarkdownRowDecorationAnchor(
                registry: nested,
                blockId: 'row',
                bottomSpacing: 0.0,
                isRepaintBoundary: true,
                child: MarkdownBlockAnchor(
                  registry: nested,
                  blockId: id,
                  child: content,
                ),
              ),
            ),
          );

      await tester.pumpWidget(tree(registry, 'a'));
      expect(_painted, isEmpty);
      final int first = contentPaints;

      await tester.pumpWidget(tree(registry, 'b'));
      expect(_paintedIds(), <String>['b']);
      expect(contentPaints, first + 1);

      _painted.clear();
      await tester.pumpWidget(tree(registry, 'a'));
      expect(_painted, isEmpty);
      expect(contentPaints, first + 2, reason: 'the mark on b is cleared');

      await tester.pumpWidget(tree(registry, 'b'));
      expect(contentPaints, first + 3);
      _painted.clear();
      await tester.pumpWidget(tree(other, 'b'));
      expect(_painted, isEmpty);
      expect(
        _paintedOther.map((MarkdownBlockDecorationDetails d) => d.blockId),
        <String>['b'],
        reason: 'the other registry paints its own mark on b',
      );

      await tester.pumpWidget(tree(other, 'a'));
      await tester.pumpWidget(tree(registry, 'a'));
      final int settled = contentPaints;
      await tester.pumpWidget(tree(other, 'a'));
      expect(contentPaints, settled, reason: 'a is decorated by neither');
      // Mutations that fail this test: `bind` moving the registration
      // without repainting (the mark neither appears on b nor leaves it);
      // `bind` repainting only on a change of decorated state within one
      // registry (the other registry's mark on b is never painted).
    });
  });

  group('repaint boundaries', () {
    testWidgets('a streamed row anchor sits inside the host boundary', (
      WidgetTester tester,
    ) async {
      final StreamingMarkdownController stream = StreamingMarkdownController();
      final _CountingIds ids = _CountingIds(const <String>{});
      addTearDown(ids.dispose);
      await tester.pumpWidget(
        _app(
          MarkdownView.streaming(
            controller: stream,
            blockDecorations: MarkdownBlockDecorations(
              blockIds: ids,
              painter: _record,
            ),
          ),
        ),
      );
      stream.append('One.\n\n> Two.\n\nThree.\n\nOpen ');
      await tester.pump();
      final List<RenderObject> rows = tester
          .renderObjectList(_rowAnchors)
          .toList();
      expect(rows, isNotEmpty);
      for (final RenderObject row in rows) {
        expect(row.isRepaintBoundary, isFalse);
        expect(row.parent, isA<RenderRepaintBoundary>());
      }
      // Mutation that fails this test: a row anchor that is always a
      // repaint boundary.
    });

    // A reading view's rows are each their own boundary only once their
    // parent has repainted them twice, so with a decoration hook the anchor
    // is the row's boundary from the start, in a scrolling view as in the
    // non-scrolling column host, and the row's padding box never is.
    for (final bool scrollable in <bool>[true, false]) {
      testWidgets('a row anchor is the boundary where the host adds none, '
          'scrollable $scrollable', (WidgetTester tester) async {
        final MarkdownDocument doc = _engine.parse('One.\n\nTwo.\n\nThree.\n');
        final _CountingIds ids = _CountingIds(<String>{doc.blocks[0].blockId});
        addTearDown(ids.dispose);
        await tester.pumpWidget(
          _app(
            MarkdownView.document(
              document: doc,
              scrollable: scrollable,
              blockDecorations: MarkdownBlockDecorations(
                blockIds: ids,
                painter: _record,
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();
        final List<RenderObject> rows = tester
            .renderObjectList(_rowAnchors)
            .toList();
        expect(rows, hasLength(3));
        for (final RenderObject row in rows) {
          expect(row.isRepaintBoundary, isTrue);
          if (scrollable) {
            RenderMarkdownRowBox? box;
            row.visitChildren((RenderObject child) {
              box = child as RenderMarkdownRowBox;
            });
            expect(box!.adaptive, isFalse);
          }
        }
        List<RenderObject> needingPaint() => <RenderObject>[
          for (final RenderObject node in _renderObjects(tester))
            if (node.debugNeedsPaint) node,
        ];
        final List<RenderObject> before = needingPaint();
        ids.value = <String>{doc.blocks[1].blockId};
        expect(
          needingPaint().where((RenderObject n) => !before.contains(n)),
          <RenderObject>[rows[0], rows[1]],
        );
        // Mutations that fail this test: a row anchor that is never a
        // repaint boundary (the change repaints the whole view's layer); a
        // decorated row whose padding box stays adaptive under its anchor
        // (`adaptiveRowBoundaries: hostAdaptiveRows` in the sliver).
      });
    }
  });

  testWidgets('a footnote definition is marked in the footnote section', (
    WidgetTester tester,
  ) async {
    final MarkdownDocument doc = _engine.parse(
      'Body with a note[^a].\n\nMore body.\n\n[^a]: The note text.\n',
    );
    final int line = doc.source.split('\n').indexOf('[^a]: The note text.') + 1;
    final List<MarkdownBlockNode> path = doc.blockPathAtLine(line);
    final String id = path.last.blockId;
    final String definition = path
        .whereType<FootnoteDefinitionNode>()
        .single
        .blockId;
    final _CountingIds ids = _CountingIds(<String>{id, definition});
    addTearDown(ids.dispose);
    await tester.pumpWidget(
      _app(
        MarkdownView.document(
          document: doc,
          blockDecorations: MarkdownBlockDecorations(
            blockIds: ids,
            painter: _record,
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(_paintedIds()..sort(), (<String>[id, definition]..sort()));
    final FootnoteSectionNode section = doc.blocks
        .whereType<FootnoteSectionNode>()
        .single;
    final Rect sectionRect = _rectOf(tester, section.blockId);
    final Rect lastBody = _rectOf(tester, doc.blocks[1].blockId);
    for (final String decorated in <String>{id, definition}) {
      final MarkdownBlockDecorationDetails d = _registry(tester)
          .debugDecorationDetailsOf(decorated)
          .single;
      expect(d.rect.top, greaterThan(lastBody.bottom));
      expect(d.rowRect, sectionRect);
    }
    for (final MarkdownBlockDecorationDetails d in _painted) {
      expect(d.rowRect.size, sectionRect.size);
    }
    // Mutations that fail this test: no anchor at the footnote-note wrap
    // site (the definition paints nothing); the row lookup stopping at the
    // nearest anchor of any kind (`rowRect` is then the definition's own
    // box).
  });

  group('beside a float', () {
    const MarkdownOptions github = MarkdownOptions.github(
      urlPolicy: MarkdownUrlPolicy.strict(allowSafeImageDataUrls: true),
    );
    const Color grey = Color(0xFF808080);
    const Color fill = Color(0xFF00C853);
    void fillBlock(Canvas canvas, MarkdownBlockDecorationDetails d) =>
        canvas.drawRect(d.rect, Paint()..color = fill);

    for (final bool above in <bool>[false, true]) {
      // Mutations: paint a decoration without paintOutsideFloats (the
      // paragraph after the float, and above its content the float's own
      // paragraph, cover the image); clip it to the float's margin box (the
      // gap shows no decoration).
      testWidgets(
        'a decorated row beside a float, and the row that holds it, are '
        'painted outside its image and show in its gap, '
        '${above ? 'above' : 'under'} the content',
        (WidgetTester tester) async {
          final MarkdownDocument doc = _engine.parse(
            '<img align="left" width="100" height="100" alt="" '
            'src="${pngDataUrl(0x80, 0x80, 0x80)}">Host.\n\n'
            'Beside.\n\n'
            'Third.\n',
            options: github,
          );
          final String host = doc.blocks[0].blockId;
          final String beside = doc.blocks[1].blockId;
          final ValueNotifier<Set<String>> ids = ValueNotifier<Set<String>>(
            <String>{host, beside},
          );
          addTearDown(ids.dispose);
          const Key probe = ValueKey<String>('probe');
          await tester.pumpWidget(
            _app(
              RepaintBoundary(
                key: probe,
                child: MarkdownView.document(
                  document: doc,
                  padding: EdgeInsets.zero,
                  blockDecorations: MarkdownBlockDecorations(
                    blockIds: ids,
                    painter: fillBlock,
                    paintAboveContent: above,
                  ),
                ),
              ),
            ),
          );
          await tester.pump();
          final List<(ImageProvider, BuildContext)> images =
              <(ImageProvider, BuildContext)>[
                for (final Element element in find.byType(Image).evaluate())
                  ((element.widget as Image).image, element),
              ];
          expect(images, hasLength(1));
          await tester.runAsync(() async {
            for (final (ImageProvider provider, BuildContext context)
                in images) {
              await precacheImage(provider, context);
            }
          });
          await tester.pump();
          final RenderMarkdownFlowText flow =
              (Set<RenderObject>.identity()..addAll(tester.allRenderObjects))
                  .whereType<RenderMarkdownFlowText>()
                  .singleWhere(
                    (RenderMarkdownFlowText box) => !box.placedFloats.isEmpty,
                  );
          final FloatExclusion float = flow.placedFloats.floats.single;
          final Rect image = float.imageRect.shift(
            flow.localToGlobal(Offset.zero),
          );
          final RenderRepaintBoundary boundary = tester.renderObject(
            find.byKey(probe),
          );
          final Offset origin = boundary.localToGlobal(Offset.zero);
          final ByteData bytes = (await tester.runAsync<ByteData?>(() async {
            final ui.Image captured = await boundary.toImage();
            final ByteData? data = await captured.toByteData();
            captured.dispose();
            return data;
          }))!;
          Color at(double x, double y) {
            final Offset p = Offset(x, y) - origin;
            final int i =
                (p.dy.floor() * boundary.size.width.toInt() + p.dx.floor()) * 4;
            return Color.fromARGB(
              bytes.getUint8(i + 3),
              bytes.getUint8(i),
              bytes.getUint8(i + 1),
              bytes.getUint8(i + 2),
            );
          }

          final Rect besideRect = _registry(tester)
              .debugDecorationDetailsOf(beside)
              .single
              .rect;
          final Rect hostRect = _registry(tester)
              .debugDecorationDetailsOf(host)
              .single
              .rect;
          expect(besideRect.top, greaterThan(image.top));
          expect(besideRect.bottom, lessThan(image.bottom));
          final double y = besideRect.center.dy;
          expect(at(image.center.dx, y), grey, reason: 'beside, under image');
          expect(at(image.right + 10, y), fill, reason: 'beside, in the gap');
          final double hostY = hostRect.top + 2;
          expect(at(image.center.dx, hostY), grey, reason: 'host, under image');
          expect(at(image.right + 10, hostY), fill, reason: 'host, in the gap');
        },
      );
    }
  });

  group('with nested jump alignment', () {
    const MarkdownRenderOptions aligned = MarkdownRenderOptions(
      alignNestedBlocks: true,
    );

    testWidgets('the jump and the painter read one box per nested block', (
      WidgetTester tester,
    ) async {
      final MarkdownDocument doc = _engine.parse(_nestedDocument());
      final List<({String id, int line})> headings = _nestedHeadings(doc);
      expect(headings, hasLength(5));
      final MarkdownController controller = MarkdownController();
      addTearDown(controller.dispose);
      final ScrollController scroll = ScrollController();
      addTearDown(scroll.dispose);
      final _CountingIds ids = _CountingIds(<String>{
        for (final ({String id, int line}) h in headings) h.id,
      });
      addTearDown(ids.dispose);
      await tester.pumpWidget(
        _app(
          MarkdownView.document(
            document: doc,
            controller: controller,
            scrollController: scroll,
            renderOptions: aligned,
            blockDecorations: MarkdownBlockDecorations(
              blockIds: ids,
              painter: _record,
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      final MarkdownBlockAnchorRegistry registry = _registry(tester);
      for (final ({String id, int line}) h in headings) {
        scroll.jumpTo(0.0);
        await tester.pumpAndSettle();
        await _jumpTo(tester, controller.scrollToLine(h.line));
        expect(registry.debugAnchorsFor(h.id), hasLength(1), reason: h.id);
        final double top = registry
            .debugDecorationDetailsOf(h.id)
            .single
            .rect
            .top;
        // A heading too near the end to reach the top stops at the end.
        if (scroll.offset < scroll.position.maxScrollExtent - 0.5) {
          expect(top, closeTo(0.0, 0.5), reason: h.id);
        } else {
          expect(top, greaterThan(0.0), reason: h.id);
        }
      }
      expect(debugControllerAnchorRegistryCount(controller), 1);
      // Mutation that fails this test: a second anchor per nested block
      // when both are on.
    });

    for (final bool scrollable in <bool>[true, false]) {
      testWidgets('switching the hook keeps the registry, scrollable '
          '$scrollable', (WidgetTester tester) async {
        final MarkdownDocument doc = _engine.parse(_nestedDocument());
        final ({String id, int line}) heading = _nestedHeadings(doc).first;
        final String topParagraph = doc.blocks[1].blockId;
        final MarkdownBlockNode headingTop = doc
            .blockPathAtLine(heading.line)
            .first;
        final MarkdownController controller = MarkdownController();
        addTearDown(controller.dispose);
        final ScrollController scroll = ScrollController();
        addTearDown(scroll.dispose);
        final _CountingIds ids = _CountingIds(<String>{
          topParagraph,
          heading.id,
        });
        addTearDown(ids.dispose);
        Future<void> show(bool on) async {
          final Widget view = MarkdownView.document(
            document: doc,
            controller: controller,
            scrollController: scrollable ? scroll : null,
            scrollable: scrollable,
            renderOptions: aligned,
            blockDecorations: on
                ? MarkdownBlockDecorations(blockIds: ids, painter: _record)
                : null,
          );
          await tester.pumpWidget(
            _app(
              scrollable
                  ? view
                  : SingleChildScrollView(controller: scroll, child: view),
            ),
          );
          await tester.pumpAndSettle();
        }

        Future<void> expectJumpAligns() async {
          scroll.jumpTo(0.0);
          await tester.pumpAndSettle();
          await _jumpTo(tester, controller.scrollToLine(heading.line));
          final RenderBox anchor = _registry(tester)
              .debugAnchorsFor(heading.id)
              .single;
          expect(anchor.localToGlobal(Offset.zero).dy, closeTo(0.0, 0.5));
        }

        await show(false);
        final MarkdownBlockAnchorRegistry registry = _registry(tester);
        final List<Type> alignedOnly = _renderTypes(tester);
        final int nestedCount = _count(_nestedAnchors);

        await show(true);
        expect(_registry(tester), same(registry));
        expect(ids.listeners, 1);
        final int mountedRows = scrollable
            ? tester
                  .widgetList(
                    find.byWidgetPredicate(
                      (Widget w) =>
                          w.key is ValueKey<String> &&
                          w is! MarkdownRowDecorationAnchor &&
                          doc.blocks.any(
                            (MarkdownBlockNode b) =>
                                (w.key! as ValueKey<String>).value == b.blockId,
                          ),
                      skipOffstage: false,
                    ),
                  )
                  .length
            : doc.blocks.length;
        expect(_count(_rowAnchors), mountedRows);
        final MarkdownBlockDecorationDetails topPaint = _painted.lastWhere(
          (MarkdownBlockDecorationDetails d) => d.blockId == topParagraph,
        );
        expect(topPaint.rowRect, topPaint.rect);
        expect(topPaint.depth, 0);
        final MarkdownBlockDecorationDetails nestedPaint = _painted.lastWhere(
          (MarkdownBlockDecorationDetails d) => d.blockId == heading.id,
        );
        expect(
          nestedPaint.rowRect.size,
          _rectOf(tester, headingTop.blockId).size,
        );
        expect(nestedPaint.depth, 1);
        await expectJumpAligns();

        await show(false);
        expect(_registry(tester), same(registry));
        expect(_count(_rowAnchors), 0);
        expect(ids.listeners, 0);
        scroll.jumpTo(0.0);
        await tester.pumpAndSettle();
        expect(_count(_nestedAnchors), nestedCount);
        expect(_renderTypes(tester), alignedOnly);
        await expectJumpAligns();
        // Mutations that fail this test: no `_cachedSliver` drop on a
        // switch the registry reports (no row anchors on, stale row anchors
        // off); the early return on an unchanged jump controller kept ahead
        // of the decoration slot (the hook is never set).
      });
    }

    for (final bool visibilityReader in <bool>[false, true]) {
      testWidgets('the hook outlives the jump to an initialPlace, '
          'visibility reader $visibilityReader', (WidgetTester tester) async {
        final MarkdownDocument doc = _engine.parse(
          '```\ncode\n```\n\n${_nestedDocument()}',
        );
        final ({String id, int line}) heading = _nestedHeadings(doc).first;
        final MarkdownBlockNode top = doc.blockPathAtLine(heading.line).first;
        final _CountingIds ids = _CountingIds(<String>{heading.id});
        addTearDown(ids.dispose);
        final List<Object> reads = <Object>[];
        final ScrollController scroll = ScrollController();
        addTearDown(scroll.dispose);
        await tester.pumpWidget(
          _app(
            MarkdownView.document(
              document: doc,
              scrollController: scroll,
              initialPlace: MarkdownReadingPlace(
                blockIndex: doc.blocks.indexOf(top),
                blockId: top.blockId,
                nestedBlockId: heading.id,
              ),
              renderOptions: aligned,
              delegates: visibilityReader
                  ? MarkdownBuilderDelegates(
                      codeBlockBuilder: (BuildContext c, CodeBlockNode n) {
                        reads.add(MarkdownBlockVisibility.of(c));
                        return const SizedBox(height: 40.0);
                      },
                    )
                  : const MarkdownBuilderDelegates(),
              blockDecorations: MarkdownBlockDecorations(
                blockIds: ids,
                painter: _record,
              ),
            ),
          ),
        );
        final BlockAnchorHostDebug host = tester.allStates
            .whereType<BlockAnchorHostDebug>()
            .single;
        final MarkdownBlockAnchorRegistry registry = host.debugAnchorRegistry!;
        final MarkdownController? blockRegistry =
            MarkdownStreamingHostScope.readOnly(
              tester.element(find.byType(SliverMarkdownDocument)),
            )?.blockRegistry;
        expect(blockRegistry, isNotNull);
        await tester.pumpAndSettle();
        expect(scroll.offset, greaterThan(0.0));
        expect(
          registry.debugDecorationDetailsOf(heading.id).single.rect.top,
          closeTo(0.0, 0.5),
        );
        expect(host.debugAnchorRegistryCount, 1);
        expect(host.debugAnchorRegistry, same(registry));
        expect(reads.isNotEmpty, visibilityReader);
        // The view keeps its controller for the visibility reader, which no
        // longer jumps; without a reader it disposes it.
        expect(debugControllerAnchorRegistryCount(blockRegistry!), 0);
        expect(ids.listeners, 1);

        _painted.clear();
        final String next = top.blockId;
        final RenderObject before = registry.debugAnchorsFor(heading.id).single;
        ids.value = <String>{next};
        expect(before.debugNeedsPaint, isTrue);
        for (final RenderObject node in _renderObjects(tester)) {
          expect(node.debugNeedsLayout, isFalse);
        }
        expect(_dirtyElements(tester), isEmpty);
        await tester.pump();
        expect(_paintedIds(), <String>[next]);
        // Mutation that fails this test: the registry dropped when the jump
        // controller goes (the hook is lost once the place lands).
      });
    }

    testWidgets('a controller swap moves only the registration', (
      WidgetTester tester,
    ) async {
      final MarkdownDocument doc = _engine.parse(_nestedDocument());
      final MarkdownController a = MarkdownController();
      addTearDown(a.dispose);
      final MarkdownController b = MarkdownController();
      addTearDown(b.dispose);
      final _CountingIds ids = _CountingIds(const <String>{});
      addTearDown(ids.dispose);
      final MarkdownBlockDecorations hook = MarkdownBlockDecorations(
        blockIds: ids,
        painter: _record,
      );
      Future<void> show(MarkdownController controller) async {
        await tester.pumpWidget(
          _app(
            MarkdownView.document(
              document: doc,
              controller: controller,
              renderOptions: aligned,
              blockDecorations: hook,
            ),
          ),
        );
        await tester.pumpAndSettle();
      }

      await show(a);
      final MarkdownBlockAnchorRegistry registry = _registry(tester);
      expect(ids.listeners, 1);
      expect(debugControllerAnchorRegistryCount(a), 1);
      await show(b);
      expect(_registry(tester), same(registry));
      expect(ids.listeners, 1);
      expect(debugControllerAnchorRegistryCount(a), 0);
      expect(debugControllerAnchorRegistryCount(b), 1);
      // Mutation that fails this test: a fresh registry for each jump
      // controller (the registry is replaced and the set is read again).
    });

    testWidgets('a controller that does not align gets no registration', (
      WidgetTester tester,
    ) async {
      final MarkdownDocument doc = _engine.parse(_nestedDocument());
      final ({String id, int line}) heading = _nestedHeadings(doc).first;
      final _CountingIds ids = _CountingIds(<String>{heading.id});
      addTearDown(ids.dispose);
      Future<double> landed(MarkdownBlockDecorations? hook) async {
        final MarkdownController controller = MarkdownController();
        addTearDown(controller.dispose);
        final ScrollController scroll = ScrollController();
        addTearDown(scroll.dispose);
        await tester.pumpWidget(
          _app(
            MarkdownView.document(
              document: doc,
              controller: controller,
              scrollController: scroll,
              blockDecorations: hook,
            ),
          ),
        );
        await tester.pumpAndSettle();
        expect(debugControllerAnchorRegistryCount(controller), 0);
        await _jumpTo(tester, controller.scrollToLine(heading.line));
        expect(controller.readingPlace.nestedBlockId, isNull);
        final double offset = scroll.offset;
        await tester.pumpWidget(const SizedBox());
        return offset;
      }

      final double without = await landed(null);
      final double withHook = await landed(
        MarkdownBlockDecorations(blockIds: ids, painter: _record),
      );
      expect(withHook, without);
      // Mutation that fails this test: a registry kept for decorations
      // alone registered with the view's controller (its jumps align the
      // nested heading).
    });
  });
}
