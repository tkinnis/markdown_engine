import 'package:flutter/material.dart';
import 'package:flutter/semantics.dart'
    show SemanticsAction, SemanticsData, SemanticsNode;
import 'package:flutter_test/flutter_test.dart';
import 'package:markdown_engine/markdown_engine.dart';
// ignore: implementation_imports
import 'package:markdown_engine/src/ast.dart'
    show
        AlignedBlockScope,
        HtmlInheritedContext,
        HtmlWrapperEntry,
        HtmlWrapperKind,
        attachHtmlInheritedContext,
        createFrozenAlignedBlockNode,
        createFrozenBlockQuoteNode,
        createFrozenCodeBlockNode,
        createFrozenLinkNode,
        createFrozenMathBlockNode,
        createFrozenParagraphNode,
        freezeFreshList;
// ignore: implementation_imports
import 'package:markdown_engine/src/block_direction.dart' show HtmlDirection;
// ignore: implementation_imports
import 'package:markdown_engine/src/document.dart' show createFrozenDocument;
import 'package:markdown_engine_flutter/markdown_engine_flutter.dart';
// ignore: implementation_imports
import 'package:markdown_engine_flutter/src/block_renderer.dart'
    show MarkdownBlockLinkTarget;
// ignore: implementation_imports
import 'package:markdown_engine_flutter/src/built_in_math.dart'
    show resolveMathLinkTapCallback;
// ignore: implementation_imports
import 'package:markdown_engine_flutter/src/built_in_mermaid.dart'
    show BuiltInMermaidDiagram;
// ignore: implementation_imports
import 'package:markdown_engine_flutter/src/design_values.dart'
    show codeBadgeFontWeight, codeCopyFontWeight;
// ignore: implementation_imports
import 'package:markdown_engine_flutter/src/fast_text.dart'
    show FastMarkdownText, FastTextChrome, LinelessMarkdownInlines;
// ignore: implementation_imports
import 'package:markdown_engine_flutter/src/flow_padding.dart'
    show MarkdownFlowPadding;
// ignore: implementation_imports
import 'package:markdown_engine_flutter/src/inline_renderer.dart'
    show MarkdownAnchorTarget, MarkdownInlineText;
// ignore: implementation_imports
import 'package:markdown_engine_flutter/src/row_repaint.dart'
    show FirstChildBaselineColumn;
// ignore: implementation_imports
import 'package:markdown_engine_flutter/src/table_span_layout.dart'
    show MarkdownTable;
import 'package:tex_math_flutter/tex_math_flutter.dart'
    show TexMath, TexMathTheme;

const Color _ambientColor = Color(0xFF112233);
const MarkdownThemeData _lightTheme = MarkdownThemeData.light();
const MarkdownOptions _githubOptions = MarkdownOptions.github();
final MarkdownOptions _engineOptions = _githubOptions.copyWith(
  htmlTagSet: MarkdownHtmlTagSet.engine,
);

Widget _wrapViewport({
  required Widget child,
  Size size = const Size(800.0, 900.0),
}) {
  return MaterialApp(
    debugShowCheckedModeBanner: false,
    home: Scaffold(
      body: Align(
        alignment: Alignment.topLeft,
        child: SizedBox(
          width: size.width,
          height: size.height,
          child: DefaultTextStyle(
            style: const TextStyle(fontSize: 16.0, color: _ambientColor),
            child: child,
          ),
        ),
      ),
    ),
  );
}

TextStyle _renderedTextStyle(WidgetTester tester, String text) {
  final Finder finder = find.text(text);
  expect(finder, findsOneWidget, reason: 'Expected single text "$text"');
  final Widget widget = tester.widget<Widget>(finder);
  if (widget is FastMarkdownText) {
    return widget.effectiveStyle;
  }
  if (widget is RichText) {
    return widget.text.style!;
  }
  final RichText rich = tester.widget<RichText>(
    find
        .descendant(
          of: finder,
          matching: find.byWidgetPredicate((Widget w) => w is RichText),
        )
        .first,
  );
  return rich.text.style!;
}

Finder _headingDividerBoxes(MarkdownThemeData theme) {
  final double thickness = theme.blockMetrics.headingDividerThickness;
  return find.byWidgetPredicate((Widget w) {
    if (w is! ColoredBox || w.color != theme.border) {
      return false;
    }
    final Widget? child = w.child;
    return child is SizedBox &&
        child.width == double.infinity &&
        child.height == thickness;
  });
}

MarkdownDocument _linkedNestedMathDocument({
  required String href,
  required String latex,
  bool isBlocked = false,
}) {
  final HtmlInheritedContext linkCtx = HtmlInheritedContext(
    wrappers: <HtmlWrapperEntry>[
      HtmlWrapperEntry(
        kind: HtmlWrapperKind.link,
        tagName: 'a',
        destination: href,
        isBlocked: isBlocked,
      ),
    ],
  );
  ParagraphNode para = createFrozenParagraphNode(
    blockId: 'p-1',
    children: freezeFreshList<MarkdownInlineNode>(<MarkdownInlineNode>[
      createFrozenLinkNode(
        destination: href,
        title: null,
        children: freezeFreshList<MarkdownInlineNode>(
          const <MarkdownInlineNode>[TextNode('t')],
        ),
        isAutolink: false,
        anchorId: null,
        anchorName: null,
        span: SourceSpan.zero,
      ),
    ]),
    span: SourceSpan.zero,
  );
  para = attachHtmlInheritedContext(para, linkCtx);

  MathBlockNode mathBlock = createFrozenMathBlockNode(
    blockId: 'm-1',
    latex: latex,
    span: SourceSpan.zero,
  );
  mathBlock = attachHtmlInheritedContext(mathBlock, linkCtx);

  AlignedBlockNode innerDiv = createFrozenAlignedBlockNode(
    blockId: 'd-2',
    alignment: TableAlignment.none,
    children: freezeFreshList<MarkdownBlockNode>(<MarkdownBlockNode>[
      mathBlock,
    ]),
    anchorId: null,
    scope: AlignedBlockScope.div,
    direction: HtmlDirection.none,
    span: SourceSpan.zero,
  );
  innerDiv = attachHtmlInheritedContext(innerDiv, linkCtx);

  AlignedBlockNode outerDiv = createFrozenAlignedBlockNode(
    blockId: 'd-1',
    alignment: TableAlignment.none,
    children: freezeFreshList<MarkdownBlockNode>(<MarkdownBlockNode>[
      para,
      innerDiv,
    ]),
    anchorId: null,
    scope: AlignedBlockScope.div,
    direction: HtmlDirection.none,
    span: SourceSpan.zero,
  );
  outerDiv = attachHtmlInheritedContext(outerDiv, linkCtx);

  return createFrozenDocument(
    source: '',
    blocks: freezeFreshList<MarkdownBlockNode>(<MarkdownBlockNode>[outerDiv]),
    omittedFrom: null,
    options: _githubOptions,
  );
}

void main() {
  group('host builders under inherited HTML inline wrappers', () {
    // Mutation: install DefaultTextStyle.merge only on engine-drawn code blocks
    // (fails bold/italic/underline/strikethrough host Text); leak link colour
    // into DefaultTextStyle.merge (fails ambient colour on <a><pre>); omit
    // MarkdownBlockLinkTarget around host-builder output (tap never invokes
    // onTapLink).
    testWidgets(
      'codeBlockBuilder receives weight, slant, decoration without colour and a single link target',
      (WidgetTester tester) async {
        final List<({String md, String label, void Function(TextStyle) check})>
        styledCases =
            <({String md, String label, void Function(TextStyle) check})>[
              (
                md: '<b>\n<pre>x</pre>\n</b>\n',
                label: 'bold',
                check: (TextStyle s) {
                  expect(s.fontWeight, FontWeight.w700);
                  expect(s.color, _ambientColor);
                },
              ),
              (
                md: '<i>\n<pre>x</pre>\n</i>\n',
                label: 'italic',
                check: (TextStyle s) {
                  expect(s.fontStyle, FontStyle.italic);
                  expect(s.color, _ambientColor);
                },
              ),
              (
                md: '<u>\n<pre>x</pre>\n</u>\n',
                label: 'underline',
                check: (TextStyle s) {
                  expect(
                    s.decoration?.contains(TextDecoration.underline),
                    isTrue,
                  );
                  expect(s.color, _ambientColor);
                },
              ),
              (
                md: '<s>\n<pre>x</pre>\n</s>\n',
                label: 'strikethrough',
                check: (TextStyle s) {
                  expect(
                    s.decoration?.contains(TextDecoration.lineThrough),
                    isTrue,
                  );
                  expect(s.color, _ambientColor);
                },
              ),
              (
                md: '<u>\n<s><pre>x</pre></s>\n</u>\n',
                label: 'combined underline and strikethrough',
                check: (TextStyle s) {
                  expect(
                    s.decoration?.contains(TextDecoration.underline),
                    isTrue,
                  );
                  expect(
                    s.decoration?.contains(TextDecoration.lineThrough),
                    isTrue,
                  );
                  expect(s.color, _ambientColor);
                },
              ),
            ];

        for (final ({String md, String label, void Function(TextStyle) check})
            row
            in styledCases) {
          DefaultTextStyle? capturedDefault;
          await tester.pumpWidget(
            _wrapViewport(
              child: MarkdownView(
                row.md,
                key: ValueKey<String>(row.label),
                options: _engineOptions,
                theme: _lightTheme,
                selectable: false,
                delegates: MarkdownBuilderDelegates(
                  codeBlockBuilder: (BuildContext ctx, CodeBlockNode node) {
                    capturedDefault = DefaultTextStyle.of(ctx);
                    return Text(node.literal.trim());
                  },
                ),
              ),
            ),
          );
          await tester.pump();

          expect(capturedDefault, isNotNull, reason: row.label);
          row.check(capturedDefault!.style);
          row.check(_renderedTextStyle(tester, 'x'));
        }

        // Link wrapper keeps ambient non-link colour and wraps in one link
        // target that dispatches onTapLink.
        final List<(String, String?)> tapped = <(String, String?)>[];
        DefaultTextStyle? linkDefault;
        await tester.pumpWidget(
          _wrapViewport(
            child: MarkdownView(
              '<a href="https://example.com/code">\n<pre>x</pre>\n</a>\n',
              key: const ValueKey<String>('linked-code'),
              options: _engineOptions,
              theme: _lightTheme,
              selectable: false,
              delegates: MarkdownBuilderDelegates(
                onTapLink: (String dest, String? title) =>
                    tapped.add((dest, title)),
                codeBlockBuilder: (BuildContext ctx, CodeBlockNode node) {
                  linkDefault = DefaultTextStyle.of(ctx);
                  return Text(node.literal.trim());
                },
              ),
            ),
          ),
        );
        await tester.pump();

        expect(linkDefault, isNotNull);
        expect(linkDefault!.style.color, _ambientColor);
        expect(linkDefault!.style.color, isNot(_lightTheme.effectiveLinkColor));
        expect(find.byType(MarkdownBlockLinkTarget), findsOneWidget);

        await tester.tap(find.text('x'));
        await tester.pump();
        expect(tapped, <(String, String?)>[('https://example.com/code', null)]);

        // Unwrapped code block installs no DefaultTextStyle.merge so the
        // builder receives the exact ambient DefaultTextStyle.
        DefaultTextStyle? ambientOutside;
        DefaultTextStyle? plainBuilderDefault;
        await tester.pumpWidget(
          _wrapViewport(
            child: Builder(
              builder: (BuildContext outerCtx) {
                ambientOutside = DefaultTextStyle.of(outerCtx);
                return MarkdownView(
                  '<pre>plain</pre>\n',
                  key: const ValueKey<String>('plain-code'),
                  options: _engineOptions,
                  theme: _lightTheme,
                  selectable: false,
                  delegates: MarkdownBuilderDelegates(
                    codeBlockBuilder: (BuildContext ctx, CodeBlockNode node) {
                      plainBuilderDefault = DefaultTextStyle.of(ctx);
                      return Text(node.literal.trim());
                    },
                  ),
                );
              },
            ),
          ),
        );
        await tester.pump();

        expect(ambientOutside, isNotNull);
        expect(identical(plainBuilderDefault, ambientOutside), isTrue);
        expect(find.byType(MarkdownBlockLinkTarget), findsNothing);
      },
    );

    testWidgets(
      'mathBlockBuilder receives inherited DefaultTextStyle merge and link target',
      (WidgetTester tester) async {
        DefaultTextStyle? boldDefault;
        await tester.pumpWidget(
          _wrapViewport(
            child: MarkdownView(
              '<b>\n<div>\$\$x\$\$</div>\n</b>\n',
              key: const ValueKey<String>('bold-math-builder'),
              options: _engineOptions,
              theme: _lightTheme,
              selectable: false,
              delegates: MarkdownBuilderDelegates(
                mathBlockBuilder: (BuildContext ctx, MathBlockNode node) {
                  boldDefault = DefaultTextStyle.of(ctx);
                  return Text(node.latex.trim());
                },
              ),
            ),
          ),
        );
        await tester.pump();

        expect(boldDefault, isNotNull);
        expect(boldDefault!.style.fontWeight, FontWeight.w700);
        expect(boldDefault!.style.color, _ambientColor);

        final List<(String, String?)> tapped = <(String, String?)>[];
        DefaultTextStyle? linkDefault;
        MathBlockNode linkedMath = createFrozenMathBlockNode(
          blockId: 'm-link',
          latex: 'x + 1',
          span: SourceSpan.zero,
        );
        linkedMath = attachHtmlInheritedContext(
          linkedMath,
          const HtmlInheritedContext(
            wrappers: <HtmlWrapperEntry>[
              HtmlWrapperEntry(
                kind: HtmlWrapperKind.link,
                tagName: 'a',
                destination: 'https://example.com/math',
              ),
            ],
          ),
        );
        final MarkdownDocument linkedDoc = createFrozenDocument(
          source: '',
          blocks: freezeFreshList<MarkdownBlockNode>(<MarkdownBlockNode>[
            linkedMath,
          ]),
          omittedFrom: null,
          options: _engineOptions,
        );

        await tester.pumpWidget(
          _wrapViewport(
            child: MarkdownView.document(
              key: const ValueKey<String>('linked-math-builder'),
              document: linkedDoc,
              theme: _lightTheme,
              selectable: false,
              delegates: MarkdownBuilderDelegates(
                onTapLink: (String dest, String? title) =>
                    tapped.add((dest, title)),
                mathBlockBuilder: (BuildContext ctx, MathBlockNode node) {
                  linkDefault = DefaultTextStyle.of(ctx);
                  return Text(node.latex.trim());
                },
              ),
            ),
          ),
        );
        await tester.pump();

        expect(linkDefault, isNotNull);
        expect(linkDefault!.style.color, _ambientColor);
        expect(find.byType(MarkdownBlockLinkTarget), findsOneWidget);

        await tester.tap(find.text('x + 1'));
        await tester.pump();
        expect(tapped, <(String, String?)>[('https://example.com/math', null)]);
      },
    );

    // Mutation: remove `|| delegates.diagramBuilder != null` in
    // _wrapHtmlInheritedBlock (diagramBuilder loses bold merge); drop the
    // built-in Mermaid exemption or _wrapDefaultFallback (BuiltInMermaidDiagram
    // inherits bold under codeBlockBuilder or null-returning diagramBuilder).
    testWidgets(
      'diagramBuilder receives inherited style merge and link target while built-in Mermaid diagrams remain exempt',
      (WidgetTester tester) async {
        const HtmlInheritedContext boldCtx = HtmlInheritedContext(
          wrappers: <HtmlWrapperEntry>[
            HtmlWrapperEntry(kind: HtmlWrapperKind.bold, tagName: 'b'),
          ],
        );
        const HtmlInheritedContext linkCtx = HtmlInheritedContext(
          wrappers: <HtmlWrapperEntry>[
            HtmlWrapperEntry(
              kind: HtmlWrapperKind.link,
              tagName: 'a',
              destination: 'https://example.com/diagram',
            ),
          ],
        );

        MarkdownDocument mermaidDoc(String id, HtmlInheritedContext ctx) {
          CodeBlockNode fence = createFrozenCodeBlockNode(
            blockId: id,
            literal: 'flowchart TD\n  A --> B\n',
            info: 'mermaid',
            language: 'mermaid',
            isFenced: true,
            span: SourceSpan.zero,
          );
          fence = attachHtmlInheritedContext(fence, ctx);
          return createFrozenDocument(
            source: '',
            blocks: freezeFreshList<MarkdownBlockNode>(<MarkdownBlockNode>[
              fence,
            ]),
            omittedFrom: null,
            options: _githubOptions,
          );
        }

        // Custom diagramBuilder under <b> receives merged bold without colour.
        DefaultTextStyle? diagramBoldDefault;
        await tester.pumpWidget(
          _wrapViewport(
            child: MarkdownView.document(
              key: const ValueKey<String>('bold-diagram-builder'),
              document: mermaidDoc('m-bold-custom', boldCtx),
              theme: _lightTheme,
              selectable: false,
              delegates: MarkdownBuilderDelegates(
                diagramBuilder: (BuildContext ctx, CodeBlockNode node) {
                  diagramBoldDefault = DefaultTextStyle.of(ctx);
                  return Text(node.literal.trim());
                },
              ),
            ),
          ),
        );
        await tester.pump();

        expect(diagramBoldDefault, isNotNull);
        expect(diagramBoldDefault!.style.fontWeight, FontWeight.w700);
        expect(diagramBoldDefault!.style.color, _ambientColor);
        expect(
          _renderedTextStyle(tester, 'flowchart TD\n  A --> B').fontWeight,
          FontWeight.w700,
        );

        // Custom diagramBuilder under <a> keeps ambient colour and wraps once
        // in MarkdownBlockLinkTarget.
        final List<(String, String?)> tapped = <(String, String?)>[];
        DefaultTextStyle? diagramLinkDefault;
        await tester.pumpWidget(
          _wrapViewport(
            child: MarkdownView.document(
              key: const ValueKey<String>('link-diagram-builder'),
              document: mermaidDoc('m-link-custom', linkCtx),
              theme: _lightTheme,
              selectable: false,
              delegates: MarkdownBuilderDelegates(
                onTapLink: (String dest, String? title) =>
                    tapped.add((dest, title)),
                diagramBuilder: (BuildContext ctx, CodeBlockNode node) {
                  diagramLinkDefault = DefaultTextStyle.of(ctx);
                  return Text(node.literal.trim());
                },
              ),
            ),
          ),
        );
        await tester.pump();

        expect(diagramLinkDefault, isNotNull);
        expect(diagramLinkDefault!.style.color, _ambientColor);
        expect(find.byType(MarkdownBlockLinkTarget), findsOneWidget);
        await tester.tap(find.text('flowchart TD\n  A --> B'));
        await tester.pump();
        expect(tapped, <(String, String?)>[
          ('https://example.com/diagram', null),
        ]);

        // Built-in Mermaid under <b> without custom builders stays unbolded.
        await tester.pumpWidget(
          _wrapViewport(
            child: MarkdownView.document(
              key: const ValueKey<String>('bold-builtin-mermaid-plain'),
              document: mermaidDoc('m-builtin-plain', boldCtx),
              theme: _lightTheme,
              selectable: false,
            ),
          ),
        );
        await tester.pump();

        expect(find.byType(BuiltInMermaidDiagram), findsOneWidget);
        expect(
          DefaultTextStyle.of(
            tester.element(find.byType(BuiltInMermaidDiagram)),
          ).style.fontWeight,
          isNot(FontWeight.w700),
        );

        // Built-in Mermaid under <b> with codeBlockBuilder set stays exempt.
        await tester.pumpWidget(
          _wrapViewport(
            child: MarkdownView.document(
              key: const ValueKey<String>('bold-builtin-mermaid-code-builder'),
              document: mermaidDoc('m-builtin-code', boldCtx),
              theme: _lightTheme,
              selectable: false,
              delegates: MarkdownBuilderDelegates(
                codeBlockBuilder: (BuildContext ctx, CodeBlockNode node) =>
                    Text(node.literal.trim()),
              ),
            ),
          ),
        );
        await tester.pump();

        expect(find.byType(BuiltInMermaidDiagram), findsOneWidget);
        expect(
          DefaultTextStyle.of(
            tester.element(find.byType(BuiltInMermaidDiagram)),
          ).style.fontWeight,
          isNot(FontWeight.w700),
        );

        // Built-in Mermaid under <b> when diagramBuilder returns null restores
        // ambient DefaultTextStyle and stays exempt.
        await tester.pumpWidget(
          _wrapViewport(
            child: MarkdownView.document(
              key: const ValueKey<String>('bold-builtin-mermaid-null-diagram'),
              document: mermaidDoc('m-builtin-null', boldCtx),
              theme: _lightTheme,
              selectable: false,
              delegates: MarkdownBuilderDelegates(
                diagramBuilder: (BuildContext ctx, CodeBlockNode node) => null,
              ),
            ),
          ),
        );
        await tester.pump();

        expect(find.byType(BuiltInMermaidDiagram), findsOneWidget);
        expect(
          DefaultTextStyle.of(
            tester.element(find.byType(BuiltInMermaidDiagram)),
          ).style.fontWeight,
          isNot(FontWeight.w700),
        );
      },
    );
  });

  group('nested enclosing link deduplication and display math interaction', () {
    // Mutation: wrap every descendant block whose HtmlInheritedContext lists an
    // <a> without checking enclosingBlockLink (mounts multiple nested
    // MarkdownBlockLinkTarget widgets instead of one); leave TexMath onLinkTap
    // active inside a link target (activates inner \href instead of outer <a>).
    testWidgets(
      'mounts exactly one MarkdownBlockLinkTarget around nested div with paragraph and display math',
      (WidgetTester tester) async {
        await tester.runAsync(MarkdownBuiltInRenderers.warmUp);

        final List<(String, String?)> tapped = <(String, String?)>[];
        final MarkdownDocument doc = _linkedNestedMathDocument(
          href: 'https://example.com/u',
          latex: 'x',
        );

        await tester.pumpWidget(
          _wrapViewport(
            child: MarkdownView.document(
              document: doc,
              theme: _lightTheme,
              selectable: false,
              delegates: MarkdownBuilderDelegates(
                onTapLink: (String dest, String? title) =>
                    tapped.add((dest, title)),
              ),
            ),
          ),
        );
        await tester.pump();

        expect(find.byType(MarkdownBlockLinkTarget), findsOneWidget);
        expect(
          find.byWidgetPredicate(
            (Widget w) => w is Semantics && w.properties.link == true,
          ),
          findsOneWidget,
        );
        expect(find.byType(TexMath), findsOneWidget);

        final Element mathElement = tester.element(find.byType(TexMath));
        expect(
          TexMathTheme.of(mathElement).foreground,
          _lightTheme.effectiveLinkColor,
        );
        final TexMath mathWidget = tester.widget<TexMath>(find.byType(TexMath));
        expect(mathWidget.textStyle?.color, _lightTheme.effectiveLinkColor);
        expect(mathWidget.onLinkTap, isNull);

        final Finder tFinder = find.text('t', findRichText: true);
        expect(tFinder, findsOneWidget);
        await tester.tapAt(tester.getTopLeft(tFinder) + const Offset(4.0, 8.0));
        await tester.pump();
        expect(tapped, <(String, String?)>[('https://example.com/u', null)]);

        await tester.tap(find.byType(TexMath));
        await tester.pump();
        expect(tapped, <(String, String?)>[
          ('https://example.com/u', null),
          ('https://example.com/u', null),
        ]);
      },
    );

    testWidgets(
      'suppresses inner math \\href inside an enclosing link target and activates outer destination alone',
      (WidgetTester tester) async {
        await tester.runAsync(MarkdownBuiltInRenderers.warmUp);

        final List<(String, String?)> tapped = <(String, String?)>[];
        final MarkdownDocument doc = _linkedNestedMathDocument(
          href: 'https://example.com/u',
          latex: r'\href{https://other.example}{y}',
        );

        await tester.pumpWidget(
          _wrapViewport(
            child: MarkdownView.document(
              document: doc,
              theme: _lightTheme,
              selectable: false,
              delegates: MarkdownBuilderDelegates(
                onTapLink: (String dest, String? title) =>
                    tapped.add((dest, title)),
              ),
            ),
          ),
        );
        await tester.pump();

        expect(find.byType(MarkdownBlockLinkTarget), findsOneWidget);
        expect(find.byType(TexMath), findsOneWidget);
        expect(tester.widget<TexMath>(find.byType(TexMath)).onLinkTap, isNull);

        await tester.tap(find.byType(TexMath));
        await tester.pump();
        expect(tapped, <(String, String?)>[('https://example.com/u', null)]);
      },
    );

    testWidgets(
      'parsed nested HTML div inside <a> wraps once around the outer block',
      (WidgetTester tester) async {
        final List<(String, String?)> tapped = <(String, String?)>[];
        await tester.pumpWidget(
          _wrapViewport(
            child: MarkdownView(
              '<a href="https://example.com/u">\n'
              '<div><p>t</p><div><pre>snippet</pre></div></div>\n'
              '</a>\n',
              options: _githubOptions,
              theme: _lightTheme,
              selectable: false,
              delegates: MarkdownBuilderDelegates(
                onTapLink: (String dest, String? title) =>
                    tapped.add((dest, title)),
              ),
            ),
          ),
        );
        await tester.pump();

        final Finder tFinder = find.text('t', findRichText: true);
        expect(find.byType(MarkdownBlockLinkTarget), findsOneWidget);
        expect(
          find.ancestor(
            of: tFinder,
            matching: find.byType(MarkdownBlockLinkTarget),
          ),
          findsOneWidget,
        );
        expect(
          find.ancestor(
            of: find.text('snippet'),
            matching: find.byType(MarkdownBlockLinkTarget),
          ),
          findsOneWidget,
        );

        await tester.tapAt(tester.getTopLeft(tFinder) + const Offset(4.0, 8.0));
        await tester.pump();
        await tester.tap(find.text('snippet'));
        await tester.pump();
        expect(tapped, <(String, String?)>[
          ('https://example.com/u', null),
          ('https://example.com/u', null),
        ]);
      },
    );

    testWidgets(
      'blocked link destination mounts no target and leaves display math foreground unchanged',
      (WidgetTester tester) async {
        await tester.runAsync(MarkdownBuiltInRenderers.warmUp);

        final MarkdownDocument doc = _linkedNestedMathDocument(
          href: 'javascript:alert(1)',
          latex: 'x',
        );

        await tester.pumpWidget(
          _wrapViewport(
            child: MarkdownView.document(
              document: doc,
              theme: _lightTheme,
              selectable: false,
              delegates: MarkdownBuilderDelegates(
                onTapLink: (String _, String? _) {},
              ),
            ),
          ),
        );
        await tester.pump();

        expect(find.byType(MarkdownBlockLinkTarget), findsNothing);
        expect(find.byType(TexMath), findsOneWidget);
        expect(
          TexMathTheme.of(tester.element(find.byType(TexMath))).foreground,
          _lightTheme.foreground,
        );
      },
    );

    // Mutation: remove excludeFromSemantics: true on GestureDetector inside
    // MarkdownBlockLinkTarget.build (splits into an unlabelled outer link node
    // and a second nested tap-action node).
    testWidgets(
      'MarkdownBlockLinkTarget compiles to one labelled link semantics node with tap action and no nested tap node',
      (WidgetTester tester) async {
        final SemanticsHandle handle = tester.ensureSemantics();
        try {
          final List<(String, String?)> tapped = <(String, String?)>[];
          await tester.pumpWidget(
            _wrapViewport(
              child: MarkdownView(
                '<a href="https://example.com/sem">\n<pre>target text</pre>\n</a>\n',
                key: const ValueKey<String>('sem-link-target'),
                options: _engineOptions,
                theme: _lightTheme,
                selectable: false,
                delegates: MarkdownBuilderDelegates(
                  onTapLink: (String dest, String? title) =>
                      tapped.add((dest, title)),
                  codeBlockBuilder: (BuildContext ctx, CodeBlockNode node) =>
                      Text(node.literal.trim()),
                ),
              ),
            ),
          );
          await tester.pump();

          final SemanticsNode linkNode = tester.getSemantics(
            find.byType(MarkdownBlockLinkTarget),
          );
          final List<SemanticsNode> tapNodes = <SemanticsNode>[];
          void collectTapNodes(SemanticsNode node) {
            if (node.getSemanticsData().hasAction(SemanticsAction.tap)) {
              tapNodes.add(node);
            }
            node.visitChildren((SemanticsNode child) {
              collectTapNodes(child);
              return true;
            });
          }

          collectTapNodes(linkNode);
          final SemanticsData data = linkNode.getSemanticsData();
          expect(tapNodes, hasLength(1));
          expect(identical(tapNodes.single, linkNode), isTrue);
          expect(data.flagsCollection.isLink, isTrue);
          expect(data.label, contains('target text'));

          linkNode.owner!.performAction(linkNode.id, SemanticsAction.tap);
          await tester.pump();
          expect(tapped, <(String, String?)>[
            ('https://example.com/sem', null),
          ]);
        } finally {
          handle.dispose();
        }
      },
    );

    // Mutation: restore MarkdownBuilderDelegates.normalizeUrlDestination in
    // link_resolver.dart (strips internal spaces in '#a b' and
    // 'https://example.com/a b', and unwraps '<https://cdn.example.com>').
    testWidgets(
      'block links trim destinations without stripping internal spaces or unwrapping angle brackets',
      (WidgetTester tester) async {
        final List<(String, String?)> tapped = <(String, String?)>[];

        await tester.pumpWidget(
          _wrapViewport(
            child: MarkdownView(
              '<a href="#a b">\n<pre>frag</pre>\n</a>\n\n'
              '<a href="https://example.com/a b">\n<pre>spaced</pre>\n</a>\n',
              key: const ValueKey<String>('spaced-block-links'),
              options: _engineOptions,
              theme: _lightTheme,
              selectable: false,
              delegates: MarkdownBuilderDelegates(
                onTapLink: (String dest, String? title) =>
                    tapped.add((dest, title)),
              ),
            ),
          ),
        );
        await tester.pump();

        await tester.tap(find.text('frag'));
        await tester.pump();
        await tester.tap(find.text('spaced'));
        await tester.pump();
        expect(tapped, <(String, String?)>[
          ('#a b', null),
          ('https://example.com/a b', null),
        ]);

        // Angle-bracketed href is treated identically to inline links (blocked
        // when allowRelative is false).
        tapped.clear();
        await tester.pumpWidget(
          _wrapViewport(
            child: MarkdownView(
              '<a href="&lt;https://cdn.example.com&gt;">\n<pre>angled</pre>\n</a>\n',
              key: const ValueKey<String>('angled-block-link'),
              options: _githubOptions.copyWith(sanitizeUrls: false),
              theme: _lightTheme,
              selectable: false,
              delegates: MarkdownBuilderDelegates(
                urlPolicy: const MarkdownUrlPolicy.strict(allowRelative: false),
                onTapLink: (String dest, String? title) =>
                    tapped.add((dest, title)),
              ),
            ),
          ),
        );
        await tester.pump();

        expect(find.byType(MarkdownBlockLinkTarget), findsNothing);
        await tester.tap(find.text('angled'));
        await tester.pump();
        expect(tapped, isEmpty);
      },
    );

    // Mutation: delete fragment auto-scroll, onOpenWebLink, title forwarding,
    // or linkFilter checks in link_resolver.dart (each sub-assertion turns red).
    testWidgets(
      'block links support fragment auto-scroll, onOpenWebLink without onTapLink, title forwarding, and linkFilter rejection',
      (WidgetTester tester) async {
        // Fragment auto-scroll without onTapLink.
        final MarkdownController controller = MarkdownController();
        final ScrollController scrollController = ScrollController();
        addTearDown(controller.dispose);
        addTearDown(scrollController.dispose);

        final String filler = List<String>.generate(
          30,
          (int i) => 'Filler paragraph $i',
        ).join('\n\n');
        await tester.pumpWidget(
          _wrapViewport(
            size: const Size(800.0, 300.0),
            child: MarkdownView(
              '<a href="#bottom-target">\n<pre>jump</pre>\n</a>\n\n'
              '$filler\n\n'
              '## Bottom Target\n',
              key: const ValueKey<String>('fragment-scroll-block-link'),
              controller: controller,
              scrollController: scrollController,
              options: _githubOptions,
              theme: _lightTheme,
              selectable: false,
            ),
          ),
        );
        await tester.pump();

        expect(scrollController.offset, 0.0);
        expect(find.byType(MarkdownBlockLinkTarget), findsOneWidget);
        await tester.tap(find.text('jump'));
        await tester.pumpAndSettle();
        expect(scrollController.offset, greaterThan(0.0));

        // onOpenWebLink with no onTapLink.
        final List<Uri> opened = <Uri>[];
        await tester.pumpWidget(
          _wrapViewport(
            child: MarkdownView(
              '<a href="https://example.com/web">\n<pre>open</pre>\n</a>\n',
              key: const ValueKey<String>('web-only-block-link'),
              options: _engineOptions,
              theme: _lightTheme,
              selectable: false,
              delegates: MarkdownBuilderDelegates(onOpenWebLink: opened.add),
            ),
          ),
        );
        await tester.pump();

        expect(find.byType(MarkdownBlockLinkTarget), findsOneWidget);
        await tester.tap(find.text('open'));
        await tester.pump();
        expect(opened, <Uri>[Uri.parse('https://example.com/web')]);

        // Title forwarding on block link.
        final List<(String, String?)> tapped = <(String, String?)>[];
        await tester.pumpWidget(
          _wrapViewport(
            child: MarkdownView(
              '<a href="https://example.com/titled" title="Helpful Tip">\n'
              '<pre>titled</pre>\n</a>\n',
              key: const ValueKey<String>('titled-block-link'),
              options: _engineOptions,
              theme: _lightTheme,
              selectable: false,
              delegates: MarkdownBuilderDelegates(
                onTapLink: (String dest, String? title) =>
                    tapped.add((dest, title)),
              ),
            ),
          ),
        );
        await tester.pump();

        await tester.tap(find.text('titled'));
        await tester.pump();
        expect(tapped, <(String, String?)>[
          ('https://example.com/titled', 'Helpful Tip'),
        ]);

        // linkFilter rejection on block link.
        tapped.clear();
        await tester.pumpWidget(
          _wrapViewport(
            child: MarkdownView(
              '<a href="https://blocked.example/secret">\n<pre>filtered</pre>\n</a>\n',
              key: const ValueKey<String>('filtered-block-link'),
              options: _engineOptions,
              theme: _lightTheme,
              selectable: false,
              delegates: MarkdownBuilderDelegates(
                linkFilter: (String d) => !d.contains('blocked.example'),
                onTapLink: (String dest, String? title) =>
                    tapped.add((dest, title)),
              ),
            ),
          ),
        );
        await tester.pump();

        expect(find.byType(MarkdownBlockLinkTarget), findsNothing);
        await tester.tap(find.text('filtered'));
        await tester.pump();
        expect(tapped, isEmpty);
      },
    );

    // Mutation: remove MarkdownAnchorTarget wrapping or mountedWrapperAnchors
    // deduplication in block_renderer.dart (zero targets or two targets mount).
    testWidgets(
      'wrapper anchorId and anchorName mount MarkdownAnchorTarget once and deduplicate across nested blocks',
      (WidgetTester tester) async {
        final MarkdownController controller = MarkdownController();
        addTearDown(controller.dispose);

        const HtmlInheritedContext anchoredCtx = HtmlInheritedContext(
          wrappers: <HtmlWrapperEntry>[
            HtmlWrapperEntry(
              kind: HtmlWrapperKind.link,
              tagName: 'a',
              destination: 'https://example.com/a',
              anchorId: 'wrap-id',
              anchorName: 'wrap-name',
            ),
          ],
        );
        CodeBlockNode innerCode = createFrozenCodeBlockNode(
          blockId: 'anc-code',
          literal: 'anchored\n',
          info: '',
          language: null,
          isFenced: true,
          span: SourceSpan.zero,
        );
        innerCode = attachHtmlInheritedContext(innerCode, anchoredCtx);
        AlignedBlockNode outerDiv = createFrozenAlignedBlockNode(
          blockId: 'anc-div',
          alignment: TableAlignment.none,
          children: freezeFreshList<MarkdownBlockNode>(<MarkdownBlockNode>[
            innerCode,
          ]),
          anchorId: null,
          scope: AlignedBlockScope.div,
          direction: HtmlDirection.none,
          span: SourceSpan.zero,
        );
        outerDiv = attachHtmlInheritedContext(outerDiv, anchoredCtx);
        final MarkdownDocument doc = createFrozenDocument(
          source: '',
          blocks: freezeFreshList<MarkdownBlockNode>(<MarkdownBlockNode>[
            outerDiv,
          ]),
          omittedFrom: null,
          options: _githubOptions,
        );

        await tester.pumpWidget(
          _wrapViewport(
            child: MarkdownView.document(
              document: doc,
              controller: controller,
              theme: _lightTheme,
              selectable: false,
            ),
          ),
        );
        await tester.pump();

        expect(find.byType(MarkdownAnchorTarget), findsOneWidget);
        final MarkdownAnchorTarget target = tester.widget<MarkdownAnchorTarget>(
          find.byType(MarkdownAnchorTarget),
        );
        expect(target.slugs, <String>['wrap-id', 'wrap-name']);
      },
    );

    // Mutation: restore unconditional break after the inner HtmlWrapperKind.link
    // in _resolveHtmlInherited (inner anchor without a usable destination stops
    // scanning so outer link target never mounts).
    testWidgets(
      'an inner anchor wrapper without a usable destination does not stop scanning outer link wrappers',
      (WidgetTester tester) async {
        final List<(String, String?)> tapped = <(String, String?)>[];

        CodeBlockNode nullDestInner = createFrozenCodeBlockNode(
          blockId: 'inner-null-dest',
          literal: 'outer-from-null\n',
          info: '',
          language: null,
          isFenced: true,
          span: SourceSpan.zero,
        );
        nullDestInner = attachHtmlInheritedContext(
          nullDestInner,
          const HtmlInheritedContext(
            wrappers: <HtmlWrapperEntry>[
              HtmlWrapperEntry(
                kind: HtmlWrapperKind.link,
                tagName: 'a',
                destination: 'https://example.com/outer-1',
              ),
              HtmlWrapperEntry(
                kind: HtmlWrapperKind.link,
                tagName: 'a',
                destination: null,
                anchorName: 'named-only',
              ),
            ],
          ),
        );

        CodeBlockNode blockedInner = createFrozenCodeBlockNode(
          blockId: 'inner-blocked-dest',
          literal: 'outer-from-blocked\n',
          info: '',
          language: null,
          isFenced: true,
          span: SourceSpan.zero,
        );
        blockedInner = attachHtmlInheritedContext(
          blockedInner,
          const HtmlInheritedContext(
            wrappers: <HtmlWrapperEntry>[
              HtmlWrapperEntry(
                kind: HtmlWrapperKind.link,
                tagName: 'a',
                destination: 'https://example.com/outer-2',
              ),
              HtmlWrapperEntry(
                kind: HtmlWrapperKind.link,
                tagName: 'a',
                destination: 'javascript:alert(1)',
                isBlocked: true,
              ),
            ],
          ),
        );

        final MarkdownDocument doc = createFrozenDocument(
          source: '',
          blocks: freezeFreshList<MarkdownBlockNode>(<MarkdownBlockNode>[
            nullDestInner,
            blockedInner,
          ]),
          omittedFrom: null,
          options: _githubOptions,
        );

        await tester.pumpWidget(
          _wrapViewport(
            child: MarkdownView.document(
              document: doc,
              theme: _lightTheme,
              selectable: false,
              delegates: MarkdownBuilderDelegates(
                onTapLink: (String dest, String? title) =>
                    tapped.add((dest, title)),
              ),
            ),
          ),
        );
        await tester.pump();

        expect(find.byType(MarkdownBlockLinkTarget), findsNWidgets(2));
        await tester.tap(find.text('outer-from-null'));
        await tester.pump();
        await tester.tap(find.text('outer-from-blocked'));
        await tester.pump();
        expect(tapped, <(String, String?)>[
          ('https://example.com/outer-1', null),
          ('https://example.com/outer-2', null),
        ]);
      },
    );

    // Mutation: restore separate normalizeUrlDestination closure in
    // resolveMathLinkTapCallback (strips internal spaces or unwraps '<...>').
    test('resolveMathLinkTapCallback dispatches through activateMarkdownLink with trimming and policy checks', () {
      final List<(String, String?)> tapped = <(String, String?)>[];
      final List<Uri> opened = <Uri>[];
      final ValueChanged<String>? callback = resolveMathLinkTapCallback(
        isInsideMarkdownLink: false,
        delegates: MarkdownBuilderDelegates(
          onTapLink: (String dest, String? title) => tapped.add((dest, title)),
          onOpenWebLink: opened.add,
          linkFilter: (String d) => !d.contains('denied.example'),
        ),
        urlPolicy: const MarkdownUrlPolicy.strict(allowRelative: false),
      );
      expect(callback, isNotNull);

      callback!(' https://example.com/a b ');
      callback('<https://cdn.example.com>');
      callback('https://denied.example/x');

      expect(tapped, <(String, String?)>[('https://example.com/a b', null)]);
      expect(opened, <Uri>[Uri.parse('https://example.com/a b')]);
    });
  });

  group('engine-drawn inherited HTML context and split heading groups', () {
    // Mutation: omit inheritedTextStyle merge on _MarkdownCodeBlock (code leaf
    // stays regular weight) or apply it to _buildHeader (header badge/Copy
    // button become italic/underlined).
    testWidgets(
      'engine code block inherits weight, slant, and decoration on body only while keeping code colour and header styles',
      (WidgetTester tester) async {
        await tester.pumpWidget(
          _wrapViewport(
            child: MarkdownView(
              '<b>\n<pre>bold code</pre>\n</b>\n',
              key: const ValueKey<String>('engine-bold-code'),
              options: _githubOptions,
              theme: _lightTheme,
              selectable: false,
            ),
          ),
        );
        await tester.pump();

        final TextStyle codeStyle = _renderedTextStyle(tester, 'bold code');
        expect(codeStyle.fontWeight, FontWeight.w700);
        expect(codeStyle.color, _lightTheme.codeTextStyle().color);

        final TextStyle badgeStyle = _renderedTextStyle(tester, 'code');
        expect(badgeStyle.fontWeight, codeBadgeFontWeight);

        final TextStyle copyStyle = _renderedTextStyle(tester, 'Copy');
        expect(copyStyle.fontWeight, codeCopyFontWeight);

        await tester.pumpWidget(
          _wrapViewport(
            child: MarkdownView(
              '<i>\n<u><pre>styled code</pre></u>\n</i>\n',
              key: const ValueKey<String>('engine-italic-underline-code'),
              options: _engineOptions,
              theme: _lightTheme,
              selectable: false,
            ),
          ),
        );
        await tester.pump();

        final TextStyle styledCode = _renderedTextStyle(tester, 'styled code');
        expect(styledCode.fontStyle, FontStyle.italic);
        expect(
          styledCode.decoration?.contains(TextDecoration.underline),
          isTrue,
        );
        expect(styledCode.color, _lightTheme.codeTextStyle().color);

        final TextStyle styledBadge = _renderedTextStyle(tester, 'code');
        expect(styledBadge.fontStyle, FontStyle.normal);
        expect(styledBadge.decoration, TextDecoration.none);

        final TextStyle styledCopy = _renderedTextStyle(tester, 'Copy');
        expect(styledCopy.fontStyle, FontStyle.normal);
        expect(styledCopy.decoration, TextDecoration.none);
      },
    );

    testWidgets(
      'display math inside an allowed link wrapper takes link foreground colour with or without built-in math',
      (WidgetTester tester) async {
        await tester.runAsync(MarkdownBuiltInRenderers.warmUp);

        final MarkdownDocument doc = _linkedNestedMathDocument(
          href: 'https://example.com/m',
          latex: 'x + 1',
        );

        await tester.pumpWidget(
          _wrapViewport(
            child: MarkdownView.document(
              key: const ValueKey<String>('built-in-math-link-colour'),
              document: doc,
              theme: _lightTheme,
              selectable: false,
            ),
          ),
        );
        await tester.pump();

        expect(find.byType(MarkdownBlockLinkTarget), findsNothing);
        expect(find.byType(TexMath), findsOneWidget);
        expect(
          TexMathTheme.of(tester.element(find.byType(TexMath))).foreground,
          _lightTheme.effectiveLinkColor,
        );
        expect(
          tester.widget<TexMath>(find.byType(TexMath)).textStyle?.color,
          _lightTheme.effectiveLinkColor,
        );

        await tester.pumpWidget(
          _wrapViewport(
            child: MarkdownView.document(
              key: const ValueKey<String>('raw-math-link-colour'),
              document: doc,
              theme: _lightTheme,
              selectable: false,
              delegates: const MarkdownBuilderDelegates(
                enableBuiltInMath: false,
              ),
            ),
          ),
        );
        await tester.pump();

        expect(
          _renderedTextStyle(tester, 'x + 1').color,
          _lightTheme.effectiveLinkColor,
        );
      },
    );

    // Mutation: fail to suppress HeadingNode's own rule when split (two rules);
    // reset table bodyStyle to bodyRunFontWeight inside a heading group (Cell
    // loses headingFontWeight); omit the endsHeadingLevel rule (zero rules).
    testWidgets(
      'split heading groups style member tables and paragraphs in heading typography and draw one closing rule for h1/h2 only',
      (WidgetTester tester) async {
        // h1 with table: no rule on Title, Cell in h1 style, one rule below
        // the table.
        await tester.pumpWidget(
          _wrapViewport(
            child: MarkdownView(
              '<h1>Title <table><tr><td>Cell</td></tr></table></h1>\n',
              key: const ValueKey<String>('h1-split'),
              options: _githubOptions,
              theme: _lightTheme,
              selectable: false,
            ),
          ),
        );
        await tester.pump();

        final FastMarkdownText h1Lead = tester.widget<FastMarkdownText>(
          find.text('Title'),
        );
        expect(h1Lead.chrome.dividerColor, isNull);
        expect(
          h1Lead.effectiveStyle.fontSize,
          _lightTheme.fontSize * _lightTheme.h1Scale,
        );
        expect(h1Lead.effectiveStyle.fontWeight, _lightTheme.headingFontWeight);

        final TextStyle h1CellStyle = _renderedTextStyle(tester, 'Cell');
        expect(
          h1CellStyle.fontSize,
          _lightTheme.fontSize * _lightTheme.h1Scale,
        );
        expect(h1CellStyle.fontWeight, _lightTheme.headingFontWeight);

        final Finder h1Rules = _headingDividerBoxes(_lightTheme);
        expect(h1Rules, findsOneWidget);
        final Rect tableRect = tester.getRect(find.byType(MarkdownTable));
        final Rect h1RuleRect = tester.getRect(h1Rules);
        expect(h1RuleRect.top, greaterThanOrEqualTo(tableRect.bottom));

        // h2 with table and trailing paragraph: rule sits below tail only.
        await tester.pumpWidget(
          _wrapViewport(
            child: MarkdownView(
              '<h2>Title <table><tr><td>Cell</td></tr></table> tail</h2>\n',
              key: const ValueKey<String>('h2-split-tail'),
              options: _githubOptions,
              theme: _lightTheme,
              selectable: false,
            ),
          ),
        );
        await tester.pump();

        final FastMarkdownText h2Lead = tester.widget<FastMarkdownText>(
          find.text('Title'),
        );
        expect(h2Lead.chrome.dividerColor, isNull);

        final TextStyle h2CellStyle = _renderedTextStyle(tester, 'Cell');
        expect(
          h2CellStyle.fontSize,
          _lightTheme.fontSize * _lightTheme.h2Scale,
        );
        expect(h2CellStyle.fontWeight, _lightTheme.headingFontWeight);

        final TextStyle h2TailStyle = _renderedTextStyle(tester, 'tail');
        expect(
          h2TailStyle.fontSize,
          _lightTheme.fontSize * _lightTheme.h2Scale,
        );
        expect(h2TailStyle.fontWeight, _lightTheme.headingFontWeight);

        final Finder h2Rules = _headingDividerBoxes(_lightTheme);
        expect(h2Rules, findsOneWidget);
        final Rect tailRect = tester.getRect(find.text('tail'));
        final Rect h2RuleRect = tester.getRect(h2Rules);
        expect(h2RuleRect.top, greaterThanOrEqualTo(tailRect.bottom));

        // h3 with table: heading typography, no h1/h2 rule anywhere.
        await tester.pumpWidget(
          _wrapViewport(
            child: MarkdownView(
              '<h3>Title <table><tr><td>Cell</td></tr></table></h3>\n',
              key: const ValueKey<String>('h3-split'),
              options: _githubOptions,
              theme: _lightTheme,
              selectable: false,
            ),
          ),
        );
        await tester.pump();

        final FastMarkdownText h3Lead = tester.widget<FastMarkdownText>(
          find.text('Title'),
        );
        expect(h3Lead.chrome.dividerColor, isNull);
        final TextStyle h3CellStyle = _renderedTextStyle(tester, 'Cell');
        expect(
          h3CellStyle.fontSize,
          _lightTheme.fontSize * _lightTheme.h3Scale,
        );
        expect(h3CellStyle.fontWeight, _lightTheme.headingFontWeight);
        expect(_headingDividerBoxes(_lightTheme), findsNothing);

        // Lineless split lead heading transfers top padding to the table with
        // zero extra gap and mounts the lead heading at zero height.
        await tester.pumpWidget(
          _wrapViewport(
            child: MarkdownView(
              '<h1><table><tr><td>Cell</td></tr></table></h1>\n',
              key: const ValueKey<String>('h1-lineless-split'),
              options: _githubOptions,
              theme: _lightTheme,
              padding: EdgeInsets.zero,
              selectable: false,
            ),
          ),
        );
        await tester.pump();

        final LinelessMarkdownInlines linelessLead = tester
            .widget<LinelessMarkdownInlines>(
              find.byType(LinelessMarkdownInlines),
            );
        expect(linelessLead.chrome, FastTextChrome.none);
        expect(
          tester.getSize(find.byType(LinelessMarkdownInlines)).height,
          0.0,
        );
        expect(
          tester.getRect(find.byType(MarkdownTable)).top,
          closeTo(_lightTheme.blockMetrics.majorHeadingTopPadding, 0.5),
        );
        expect(
          tester
              .widget<FirstChildBaselineColumn>(
                find.byType(FirstChildBaselineColumn).first,
              )
              .firstBaselineChildIndex,
          1,
        );
        expect(_headingDividerBoxes(_lightTheme), findsOneWidget);
      },
    );

    // Mutation: revert extraTopPadding transfer to the next visible block
    // (padding lands on empty block instead of MarkdownTable); revert pairGap
    // suppression after a lineless split lead (extra gap shifts table down and
    // adds a second SizedBox); revert firstBaselineChildIndex advancement
    // (stays 0 on the zero-height lead).
    testWidgets(
      'lineless split lead heading before an empty block pads the next visible block, suppresses the extra gap, and advances firstBaselineChildIndex',
      (WidgetTester tester) async {
        await tester.pumpWidget(
          _wrapViewport(
            child: MarkdownView(
              '<h1><div></div><table><tr><td>Cell</td></tr></table><p>Tail</p></h1>\n',
              key: const ValueKey<String>('h1-lineless-empty-visible'),
              options: _githubOptions,
              theme: _lightTheme,
              padding: EdgeInsets.zero,
              selectable: false,
            ),
          ),
        );
        await tester.pump();

        final double majorTop = _lightTheme.blockMetrics.majorHeadingTopPadding;
        expect(
          tester.getRect(find.byType(MarkdownTable)).top,
          closeTo(majorTop, 0.5),
        );
        expect(
          find.ancestor(
            of: find.byType(MarkdownTable),
            matching: find.byWidgetPredicate(
              (Widget w) =>
                  w is MarkdownFlowPadding &&
                  w.padding == EdgeInsets.only(top: majorTop),
            ),
          ),
          findsOneWidget,
        );

        final FirstChildBaselineColumn column = tester
            .widget<FirstChildBaselineColumn>(
              find.byType(FirstChildBaselineColumn).first,
            );
        expect(column.firstBaselineChildIndex, 2);
        expect(column.children.whereType<SizedBox>().length, 1);
        expect(_headingDividerBoxes(_lightTheme), findsOneWidget);
      },
    );

    // Mutation: ignore suppressDivider on the rich-inline _buildHeading branch
    // (mounts two h1 divider boxes instead of one).
    testWidgets(
      'rich-inline split lead heading omits its own divider and closes once below the table',
      (WidgetTester tester) async {
        await tester.pumpWidget(
          _wrapViewport(
            child: MarkdownView(
              '<h1>Title <kbd>k</kbd> <table><tr><td>Cell</td></tr></table></h1>\n',
              key: const ValueKey<String>('h1-rich-split'),
              options: _githubOptions,
              theme: _lightTheme,
              selectable: false,
            ),
          ),
        );
        await tester.pump();

        expect(find.byType(MarkdownInlineText), findsWidgets);
        final TextStyle cellStyle = _renderedTextStyle(tester, 'Cell');
        expect(cellStyle.fontSize, _lightTheme.fontSize * _lightTheme.h1Scale);
        expect(cellStyle.fontWeight, _lightTheme.headingFontWeight);

        final Finder rules = _headingDividerBoxes(_lightTheme);
        expect(rules, findsOneWidget);
        expect(
          tester.getRect(rules).top,
          greaterThanOrEqualTo(
            tester.getRect(find.byType(MarkdownTable)).bottom,
          ),
        );
      },
    );

    // Mutation: delete `effectiveContext.inheritedHeadingLevel == null &&` in
    // _buildBlockQuote (single-paragraph fast path draws 'quoted' at body size
    // instead of h1 heading typography).
    testWidgets(
      'blockquote inside a split heading group skips the single-paragraph body fast path and draws in heading typography',
      (WidgetTester tester) async {
        await tester.pumpWidget(
          _wrapViewport(
            child: MarkdownView(
              '<h1><blockquote><p>quoted</p></blockquote></h1>\n',
              key: const ValueKey<String>('h1-blockquote-split'),
              options: _githubOptions,
              theme: _lightTheme,
              selectable: false,
            ),
          ),
        );
        await tester.pump();

        final TextStyle quoteStyle = _renderedTextStyle(tester, 'quoted');
        expect(quoteStyle.fontSize, _lightTheme.fontSize * _lightTheme.h1Scale);
        expect(quoteStyle.fontWeight, _lightTheme.headingFontWeight);

        // Direct BlockQuoteNode carrying inherited headingLevel with an
        // unattached single ParagraphNode child isolates the
        // inheritedHeadingLevel == null guard in _buildBlockQuote.
        final ParagraphNode plainChild = createFrozenParagraphNode(
          blockId: 'bq-child-p',
          children: freezeFreshList<MarkdownInlineNode>(
            const <MarkdownInlineNode>[TextNode('direct quote')],
          ),
          span: SourceSpan.zero,
        );
        BlockQuoteNode headingQuote = createFrozenBlockQuoteNode(
          blockId: 'bq-h1',
          children: freezeFreshList<MarkdownBlockNode>(<MarkdownBlockNode>[
            plainChild,
          ]),
          span: SourceSpan.zero,
        );
        headingQuote = attachHtmlInheritedContext(
          headingQuote,
          const HtmlInheritedContext(headingLevel: 1, endsHeadingLevel: 1),
        );
        final MarkdownDocument directDoc = createFrozenDocument(
          source: '',
          blocks: freezeFreshList<MarkdownBlockNode>(<MarkdownBlockNode>[
            headingQuote,
          ]),
          omittedFrom: null,
          options: _githubOptions,
        );

        await tester.pumpWidget(
          _wrapViewport(
            child: MarkdownView.document(
              key: const ValueKey<String>('h1-blockquote-direct'),
              document: directDoc,
              theme: _lightTheme,
              selectable: false,
            ),
          ),
        );
        await tester.pump();

        final TextStyle directStyle = _renderedTextStyle(
          tester,
          'direct quote',
        );
        expect(
          directStyle.fontSize,
          _lightTheme.fontSize * _lightTheme.h1Scale,
        );
        expect(directStyle.fontWeight, _lightTheme.headingFontWeight);
      },
    );
  });
}
