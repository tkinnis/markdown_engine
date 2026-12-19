import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart' show MethodCall, SystemChannels;
import 'package:flutter_test/flutter_test.dart';
import 'package:markdown_engine_flutter/markdown_engine_flutter.dart';
import 'package:markdown_engine_flutter/src/fast_text.dart'
    show FastMarkdownText, RenderHorizontalOverflowBox;
import 'package:markdown_engine_flutter/src/table_span_layout.dart'
    show MarkdownTable;

String _resolveRepoRoot() {
  if (File('corpus/github/manifest.json').existsSync()) {
    return Directory.current.path;
  }
  final Directory upTwo = Directory.current.parent.parent;
  if (File('${upTwo.path}/corpus/github/manifest.json').existsSync()) {
    return upTwo.path;
  }
  throw StateError(
    'Unable to locate repository root from ${Directory.current.path}.',
  );
}

String _readGithubFixture(String fileName) {
  final String root = _resolveRepoRoot();
  return File('$root/corpus/github/inputs/$fileName').readAsStringSync();
}

/// Measures the global horizontal center of [target] inside the unique
/// `FastMarkdownText` whose plain text contains it.
double _measureGlyphCenterDx(WidgetTester tester, String target) {
  final Finder finder = find.byWidgetPredicate(
    (Widget w) => w is FastMarkdownText && w.plainText.contains(target),
  );
  expect(finder, findsOneWidget);
  final FastMarkdownText text = tester.widget<FastMarkdownText>(finder);
  final RenderBox box = tester.renderObject<RenderBox>(finder);
  final int idx = text.plainText.indexOf(target);
  expect(idx, greaterThanOrEqualTo(0));
  final TextPainter painter = TextPainter(
    text: text.textSpan,
    textDirection: text.resolvedTextDirection,
    textAlign: text.resolvedTextAlign,
    textScaler: text.resolvedTextScaler,
  )..layout(minWidth: box.size.width, maxWidth: box.size.width);
  addTearDown(painter.dispose);
  final List<TextBox> boxes = painter.getBoxesForSelection(
    TextSelection(baseOffset: idx, extentOffset: idx + target.length),
  );
  expect(boxes, isNotEmpty);
  return box.localToGlobal(boxes.first.toRect().center).dx;
}

void main() {
  group('Structured YAML frontmatter rendering', () {
    testWidgets(
      'renders nested YAML map rows indented and displays block scalar content',
      (WidgetTester tester) async {
        // Mutations that must fail this test:
        // (a) Ignore indentation or skip colon-less lines in `_parseYamlEntries`
        //     -> fails `author` map equality, indentation check, and block
        //     scalar text.
        // (b) Omit the `Map<String, Object?>` branch in `_buildFrontmatterRow`
        //     -> fails `author:`, `name: `, and indentation checks.
        final String source = _readGithubFixture('frontmatter-nested-yaml.md');
        final MarkdownDocument doc = const MarkdownEngine().parse(source);
        expect(doc.frontmatter!['author'], <String, Object?>{
          'name': 'Ada Lovelace',
          'role': 'Maintainer',
        });
        expect(
          doc.frontmatter!['summary'],
          'Multi-line scalar\nvalue in YAML.\n',
        );

        await tester.pumpWidget(
          MaterialApp(
            home: Scaffold(
              body: MarkdownView.document(
                document: doc,
                showFrontmatter: true,
                selectable: false,
              ),
            ),
          ),
        );

        expect(find.text('author:'), findsOneWidget);
        expect(find.text('name: '), findsOneWidget);
        expect(find.text('Ada Lovelace'), findsOneWidget);
        expect(find.text('role: '), findsOneWidget);
        expect(find.text('Maintainer'), findsOneWidget);
        expect(find.text('Multi-line scalar\nvalue in YAML.'), findsOneWidget);
        expect(find.text('|'), findsNothing);
        expect(find.textContaining('summary: |'), findsNothing);

        final double authorDx = tester.getTopLeft(find.text('author:')).dx;
        final double nameDx = tester.getTopLeft(find.text('name: ')).dx;
        expect(nameDx, greaterThan(authorDx));

        // Verify RTL directional start indentation mirrors cleanly.
        await tester.pumpWidget(
          MaterialApp(
            home: Directionality(
              textDirection: TextDirection.rtl,
              child: Scaffold(
                body: MarkdownView.document(
                  document: doc,
                  showFrontmatter: true,
                  selectable: false,
                ),
              ),
            ),
          ),
        );

        final double authorRtlRight = tester
            .getTopRight(find.text('author:'))
            .dx;
        final double nameRtlRight = tester.getTopRight(find.text('name: ')).dx;
        expect(nameRtlRight, lessThan(authorRtlRight));
      },
    );

    testWidgets(
      'renders sequence-of-mappings entries as indented structured rows',
      (WidgetTester tester) async {
        // Mutation: render `List<Object?>` items unconditionally as `$item`
        // chips -> paints `{name: Ada, role: Lead}` instead of structured rows.
        const String source = '''
---
authors:
  - name: Ada
    role: Lead
---

Body
''';
        await tester.pumpWidget(
          const MaterialApp(
            home: Scaffold(
              body: MarkdownView(
                source,
                showFrontmatter: true,
                selectable: false,
              ),
            ),
          ),
        );

        expect(find.text('authors:'), findsOneWidget);
        expect(find.text('name: '), findsOneWidget);
        expect(find.text('Ada'), findsOneWidget);
        expect(find.text('role: '), findsOneWidget);
        expect(find.text('Lead'), findsOneWidget);
        expect(find.textContaining('{name:'), findsNothing);
        expect(
          tester.getTopLeft(find.text('name: ')).dx,
          greaterThan(tester.getTopLeft(find.text('authors:')).dx),
        );
      },
    );

    testWidgets(
      'renders nested list items and mixed scalars inside structured frontmatter sequences',
      (WidgetTester tester) async {
        // Mutation: delete the `item is List<Object?>` or scalar fallback
        // branches in `_buildFrontmatterListItem` -> drops nested list
        // indentation or stringifies `[alpha, beta]` instead of structured
        // rows.
        const String source = '''
---
matrix:
  - - alpha
    - beta
  - plain_item
  - name: Ada
---

Body
''';
        await tester.pumpWidget(
          const MaterialApp(
            home: Scaffold(
              body: MarkdownView(
                source,
                showFrontmatter: true,
                selectable: false,
              ),
            ),
          ),
        );

        expect(find.text('matrix:'), findsOneWidget);
        expect(find.text('alpha'), findsOneWidget);
        expect(find.text('beta'), findsOneWidget);
        expect(find.text('plain_item'), findsOneWidget);
        expect(find.text('name: '), findsOneWidget);
        expect(find.text('Ada'), findsOneWidget);
        expect(find.textContaining('[alpha'), findsNothing);

        final double matrixDx = tester.getTopLeft(find.text('matrix:')).dx;
        final double plainDx = tester.getTopLeft(find.text('plain_item')).dx;
        final double alphaDx = tester.getTopLeft(find.text('alpha')).dx;
        expect(plainDx, greaterThan(matrixDx));
        expect(alphaDx, greaterThan(plainDx));
      },
    );

    testWidgets(
      'supports selectable rendered copy and MarkdownView.streaming on structured frontmatter cards',
      (WidgetTester tester) async {
        // Mutations that must fail this test:
        // (a) Regress `blockNeedsOwnSelectionContainer` or atomic frontmatter
        //     copy under `copyTextStyle: MarkdownTextStyle.rendered` -> copied
        //     text differs from `toPlainText(style: rendered)`.
        // (b) Return `true` from `isCanvasSupportedBlock` when
        //     `showFrontmatter` is `true` -> `MarkdownView.streaming` skips
        //     `_buildFrontmatterCard` and hides structured rows.
        String? copied;
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
            .setMockMethodCallHandler(SystemChannels.platform, (
              MethodCall call,
            ) async {
              if (call.method == 'Clipboard.setData') {
                final Map<Object?, Object?> args =
                    call.arguments as Map<Object?, Object?>;
                copied = args['text'] as String?;
              }
              return null;
            });
        addTearDown(() {
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
              .setMockMethodCallHandler(SystemChannels.platform, null);
        });

        final String source = _readGithubFixture('frontmatter-nested-yaml.md');
        final String expectedRendered = const MarkdownEngine()
            .parse(source)
            .toPlainText(style: MarkdownTextStyle.rendered);

        final FocusNode focus = FocusNode();
        addTearDown(focus.dispose);

        await tester.pumpWidget(
          MaterialApp(
            home: Scaffold(
              body: MarkdownView(
                source,
                focusNode: focus,
                showFrontmatter: true,
                selectable: true,
                renderOptions: const MarkdownRenderOptions(
                  copyTextStyle: MarkdownTextStyle.rendered,
                ),
              ),
            ),
          ),
        );
        await tester.pump();

        expect(find.byType(SelectionArea), findsOneWidget);
        expect(find.text('author:'), findsOneWidget);
        expect(find.text('Ada Lovelace'), findsOneWidget);
        expect(find.text('Multi-line scalar\nvalue in YAML.'), findsOneWidget);

        focus.requestFocus();
        await tester.pump();
        Actions.invoke(
          focus.context!,
          const SelectAllTextIntent(SelectionChangedCause.keyboard),
        );
        await tester.pump();
        Actions.invoke(focus.context!, CopySelectionTextIntent.copy);
        await tester.pump();
        expect(copied, expectedRendered);

        // Default selectable source mode renders cleanly with SelectionArea.
        await tester.pumpWidget(
          MaterialApp(
            home: Scaffold(
              body: MarkdownView(
                source,
                showFrontmatter: true,
                selectable: true,
              ),
            ),
          ),
        );
        await tester.pump();
        expect(find.byType(SelectionArea), findsOneWidget);
        expect(find.text('Ada Lovelace'), findsOneWidget);
        expect(tester.takeException(), isNull);

        // Streaming view holds unclosed frontmatter and mounts the structured
        // widget card once closed.
        final StreamingMarkdownController controller =
            StreamingMarkdownController();
        addTearDown(controller.dispose);
        await tester.pumpWidget(
          MaterialApp(
            home: Scaffold(
              body: MarkdownView.streaming(
                controller: controller,
                showFrontmatter: true,
              ),
            ),
          ),
        );
        controller.append('---\ntitle: Release Manual\nauthor:\n');
        await tester.pump();
        expect(find.text('Frontmatter'), findsNothing);

        controller.append(
          '  name: Ada Lovelace\n  role: Maintainer\nsummary: |\n  Multi-line scalar\n  value in YAML.\n---\n\n# Body\n',
        );
        controller.finish();
        await tester.pump();

        expect(find.text('YAML'), findsOneWidget);
        expect(find.text('Frontmatter'), findsOneWidget);
        expect(find.text('author:'), findsOneWidget);
        expect(find.text('name: '), findsOneWidget);
        expect(find.text('Ada Lovelace'), findsOneWidget);
        expect(find.text('Multi-line scalar\nvalue in YAML.'), findsOneWidget);
        expect(
          tester.getTopLeft(find.text('name: ')).dx,
          greaterThan(tester.getTopLeft(find.text('author:')).dx),
        );
      },
    );

    testWidgets(
      'falls back to raw monospace YAML for anchors/aliases and depth past maxStructuredDepth',
      (WidgetTester tester) async {
        // Mutations that must fail this test:
        // (a) Cap depth at 17 instead of `MarkdownFrontmatter.maxStructuredDepth`
        //     (16) -> renders structured rows instead of raw monospace fallback.
        // (b) Return partial entries on anchor/alias YAML -> skips the
        //     `entries.isEmpty` monospace fallback branch.
        final MarkdownThemeData theme = MarkdownThemeData.light();

        const String anchorSource = '''
---
defaults: &def
  role: Maintainer
author:
  <<: *def
  name: Ada
---

Body
''';
        final StringBuffer deepBuf = StringBuffer('---\n');
        for (int level = 1; level < 17; level++) {
          deepBuf
            ..write('  ' * (level - 1))
            ..writeln('k$level:');
        }
        deepBuf
          ..write('  ' * 16)
          ..writeln('k17: too_deep')
          ..writeln('---')
          ..writeln()
          ..writeln('Body');
        final String deepSource = deepBuf.toString();

        for (final ({String label, String source}) fixture
            in <({String label, String source})>[
              (label: 'anchor/alias', source: anchorSource),
              (label: 'depth 17', source: deepSource),
            ]) {
          final MarkdownDocument doc = const MarkdownEngine().parse(
            fixture.source,
          );
          expect(doc.frontmatter, isNotNull, reason: fixture.label);
          expect(doc.frontmatter!.entries, isEmpty, reason: fixture.label);

          await tester.pumpWidget(
            MaterialApp(
              home: Scaffold(
                body: MarkdownTheme(
                  data: theme,
                  child: MarkdownView.document(
                    document: doc,
                    showFrontmatter: true,
                    selectable: false,
                  ),
                ),
              ),
            ),
          );

          final String expectedRaw = doc.frontmatter!.raw.trim();
          final Finder rawFinder = find.text(expectedRaw);
          expect(rawFinder, findsOneWidget, reason: fixture.label);
          final Text rawWidget = tester.widget<Text>(rawFinder);
          expect(
            rawWidget.style?.fontFamily,
            theme.codeTextStyle().fontFamily,
            reason: fixture.label,
          );
        }
      },
    );
  });

  group('Structured TOML frontmatter rendering', () {
    testWidgets(
      'renders TOML tables and arrays of tables as nested frontmatter rows',
      (WidgetTester tester) async {
        // Mutation: flatten TOML tables into dotted top-level keys or skip
        // table header lines -> renders `name: ` at the root column or omits
        // `owner:` and `items:` nested rows.
        const String showcaseToml = '''
+++
title = "TOML frontmatter"
draft = false
tags = ["a", "b"]

[owner]
name = "Test"
+++

# TOML frontmatter

A document whose frontmatter is TOML.
''';
        await tester.pumpWidget(
          const MaterialApp(
            home: Scaffold(
              body: MarkdownView(
                showcaseToml,
                showFrontmatter: true,
                selectable: false,
              ),
            ),
          ),
        );

        expect(find.text('TOML'), findsOneWidget);
        expect(find.text('Frontmatter'), findsOneWidget);
        expect(find.text('title: '), findsOneWidget);
        expect(find.text('draft: '), findsOneWidget);
        expect(find.text('false'), findsOneWidget);
        expect(find.text('tags:'), findsOneWidget);
        expect(find.text('a'), findsOneWidget);
        expect(find.text('b'), findsOneWidget);
        expect(find.text('owner:'), findsOneWidget);
        expect(find.text('name: '), findsOneWidget);
        expect(find.text('Test'), findsOneWidget);
        expect(find.text('owner.name: '), findsNothing);

        final double ownerDx = tester.getTopLeft(find.text('owner:')).dx;
        final double nameDx = tester.getTopLeft(find.text('name: ')).dx;
        expect(nameDx, greaterThan(ownerDx));

        const String arrayOfTablesToml = '''
+++
[[items]]
label = "First"
count = 1

[[items]]
label = "Second"
count = 2
+++

Body
''';
        await tester.pumpWidget(
          const MaterialApp(
            home: Scaffold(
              body: MarkdownView(
                arrayOfTablesToml,
                showFrontmatter: true,
                selectable: false,
              ),
            ),
          ),
        );

        expect(find.text('TOML'), findsOneWidget);
        expect(find.text('items:'), findsOneWidget);
        expect(find.text('label: '), findsNWidgets(2));
        expect(find.text('count: '), findsNWidgets(2));
        expect(find.text('First'), findsOneWidget);
        expect(find.text('1'), findsOneWidget);
        expect(find.text('Second'), findsOneWidget);
        expect(find.text('2'), findsOneWidget);
        expect(find.textContaining('{label:'), findsNothing);

        final double itemsDx = tester.getTopLeft(find.text('items:')).dx;
        expect(
          tester.getTopLeft(find.text('label: ').at(0)).dx,
          greaterThan(itemsDx),
        );
        expect(
          tester.getTopLeft(find.text('label: ').at(1)).dx,
          greaterThan(itemsDx),
        );
        expect(
          tester.getTopLeft(find.text('Second')).dy,
          greaterThan(tester.getTopLeft(find.text('First')).dy),
        );

        final MarkdownThemeData theme = MarkdownThemeData.light();
        await tester.pumpWidget(
          MaterialApp(
            home: Scaffold(
              body: MarkdownTheme(
                data: theme,
                child: const MarkdownView(
                  '+++\na = bareword\n+++\n\nBody\n',
                  showFrontmatter: true,
                  selectable: false,
                ),
              ),
            ),
          ),
        );
        final Finder rawFinder = find.text('a = bareword');
        expect(rawFinder, findsOneWidget);
        expect(
          tester.widget<Text>(rawFinder).style?.fontFamily,
          theme.codeTextStyle().fontFamily,
        );
      },
    );
  });

  group('Split <center> container rendering', () {
    testWidgets(
      'centres split <center> paragraph at 900 px under engine tag set and leaves it start-aligned under github',
      (WidgetTester tester) async {
        // Mutations that must fail this test:
        // (a) Omit split `<center>` folding in `_extractHtmlContainerExtensions`
        //     -> `'between'` remains start-aligned under `engine`.
        // (b) Omit `options.htmlTagSet == MarkdownHtmlTagSet.engine` guard ->
        //     `'between'` centres under `github`.
        tester.view.physicalSize = const Size(900, 600);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(() {
          tester.view.resetPhysicalSize();
          tester.view.resetDevicePixelRatio();
        });

        const String source = '<center id="hero">\n\n*between*\n\n</center>\n';
        const MarkdownOptions engineOptions = MarkdownOptions(
          resolveHtml: true,
          htmlTagSet: MarkdownHtmlTagSet.engine,
        );

        await tester.pumpWidget(
          const MaterialApp(
            home: Scaffold(
              body: MarkdownView(
                source,
                options: engineOptions,
                selectable: false,
              ),
            ),
          ),
        );

        final Finder textFinder = find.byWidgetPredicate(
          (Widget w) => w is FastMarkdownText && w.plainText == 'between',
        );
        expect(textFinder, findsOneWidget);
        expect(
          tester.widget<FastMarkdownText>(textFinder).resolvedTextAlign,
          TextAlign.center,
        );
        final double engineCenterDx = _measureGlyphCenterDx(tester, 'between');
        expect((engineCenterDx - 450.0).abs(), lessThanOrEqualTo(2.0));

        await tester.pumpWidget(
          MaterialApp(
            home: Scaffold(
              body: MarkdownView(
                source,
                options: const MarkdownOptions.github(),
                selectable: false,
              ),
            ),
          ),
        );

        expect(textFinder, findsOneWidget);
        expect(
          tester.widget<FastMarkdownText>(textFinder).resolvedTextAlign,
          TextAlign.start,
        );
        final double githubCenterDx = _measureGlyphCenterDx(tester, 'between');
        expect(githubCenterDx, lessThan(200.0));
      },
    );

    testWidgets(
      'centres inner HTML and keeps trailing HTML start-aligned when </center> shares a multi-line HTML block',
      (WidgetTester tester) async {
        // Mutation: discard non-`</center>` lines when `nestDepth <= 0` in
        // `_extractHtmlContainerExtensions` -> drops `'inside'` or `'after'`.
        tester.view.physicalSize = const Size(900, 600);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(() {
          tester.view.resetPhysicalSize();
          tester.view.resetDevicePixelRatio();
        });

        const String source =
            '<center>\n\n*between*\n\n<p>inside</p>\n</center>\n<p>after</p>\n';
        const MarkdownOptions engineOptions = MarkdownOptions(
          resolveHtml: true,
          htmlTagSet: MarkdownHtmlTagSet.engine,
        );

        await tester.pumpWidget(
          const MaterialApp(
            home: Scaffold(
              body: MarkdownView(
                source,
                options: engineOptions,
                selectable: false,
              ),
            ),
          ),
        );

        expect(
          (_measureGlyphCenterDx(tester, 'between') - 450.0).abs(),
          lessThanOrEqualTo(2.0),
        );
        expect(
          (_measureGlyphCenterDx(tester, 'inside') - 450.0).abs(),
          lessThanOrEqualTo(2.0),
        );
        expect(_measureGlyphCenterDx(tester, 'after'), lessThan(200.0));
      },
    );
  });

  group('A table inside an aligned div', () {
    const String smallTable = '<table><tr><td>cell</td></tr></table>';

    Future<void> pumpGithub(WidgetTester tester, String source) async {
      tester.view.physicalSize = const Size(900, 600);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(() {
        tester.view.resetPhysicalSize();
        tester.view.resetDevicePixelRatio();
      });
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: MarkdownView(
              source,
              options: const MarkdownOptions.github(),
              selectable: false,
            ),
          ),
        ),
      );
    }

    /// The global rectangle of the one table [source] draws.
    Future<Rect> tableRectIn(WidgetTester tester, String source) async {
      await pumpGithub(tester, source);
      final RenderBox box = tester.renderObject<RenderBox>(
        find.byType(MarkdownTable),
      );
      return box.localToGlobal(Offset.zero) & box.size;
    }

    // A browser centres a table inside `<div align="center">` as a box (the
    // HTML rendering rules give a block inside an aligned div auto inline
    // margins), and GitHub's file view keeps that rule; a README that
    // centres a table relies on it.
    //
    // Mutation that must fail this test: build a one-block column as its
    // block alone whatever its cross alignment -> every table sits at the
    // start of the view.
    testWidgets('sits in the middle of a centred div, directly or through a '
        'dir-only wrapper, and at the end of a right-aligned one', (
      WidgetTester tester,
    ) async {
      final Rect bare = await tableRectIn(tester, '$smallTable\n');
      expect(bare.left, 0.0);
      expect(bare.width, lessThan(300.0));
      for (final String source in <String>[
        '<div align="center">$smallTable</div>\n',
        '<div align="center">\n\n| a | b |\n| --- | --- |\n| 1 | 2 |\n\n'
            '</div>\n',
        '<div align="center"><div dir="rtl">$smallTable</div></div>\n',
        '<div align="center">$smallTable<p>after</p></div>\n',
      ]) {
        final Rect table = await tableRectIn(tester, source);
        expect(table.center.dx, closeTo(450.0, 0.5), reason: source);
        expect(table.width, lessThan(300.0), reason: source);
      }
      final Rect right = await tableRectIn(
        tester,
        '<div align="right">$smallTable</div>\n',
      );
      expect(right.right, closeTo(900.0, 0.5));
      expect(right.width, bare.width);
    });

    // Mutation that must fail this test: centre a centred column's one block
    // through an `UnconstrainedBox` -> the wide table is laid out at its full
    // width, centred past both edges, with no scroll box around it.
    testWidgets('wider than the view, it keeps its scroll box at the full '
        'width', (WidgetTester tester) async {
      final String wide =
          '<table><tr>'
          '${List<String>.generate(40, (int i) => '<td>column$i</td>').join()}'
          '</tr></table>';
      Future<(Rect, Rect, double)> measure(String source) async {
        final Rect table = await tableRectIn(tester, source);
        final RenderHorizontalOverflowBox box = tester
            .renderObject<RenderHorizontalOverflowBox>(
              find.byType(MarkdownHorizontalOverflowBox),
            );
        return (
          box.localToGlobal(Offset.zero) & box.size,
          table,
          box.debugMaxScrollOffset,
        );
      }

      final (Rect bareBox, Rect bareTable, double bareScroll) = await measure(
        '$wide\n',
      );
      expect(bareBox.left, 0.0);
      expect(bareBox.width, 900.0);
      expect(bareScroll, greaterThan(0.0));
      final (Rect box, Rect table, double scroll) = await measure(
        '<div align="center">$wide</div>\n',
      );
      expect(box, bareBox);
      expect(table, bareTable);
      expect(scroll, bareScroll);
    });
  });

  group('Alignment none keeps the inherited alignment', () {
    Future<void> pumpGithub(
      WidgetTester tester,
      String source, {
      TextDirection ambient = TextDirection.ltr,
    }) async {
      await tester.pumpWidget(
        MaterialApp(
          home: Directionality(
            textDirection: ambient,
            child: Scaffold(
              body: MarkdownView(
                source,
                options: const MarkdownOptions.github(),
                selectable: false,
              ),
            ),
          ),
        ),
      );
    }

    void useWideView(WidgetTester tester) {
      tester.view.physicalSize = const Size(900, 600);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(() {
        tester.view.resetPhysicalSize();
        tester.view.resetDevicePixelRatio();
      });
    }

    TextAlign textAlignOf(WidgetTester tester, String text) {
      final Finder finder = find.byWidgetPredicate(
        (Widget w) => w is FastMarkdownText && w.plainText == text,
      );
      expect(finder, findsOneWidget);
      return tester.widget<FastMarkdownText>(finder).resolvedTextAlign;
    }

    /// The glyph centre of [target] in [source], in [direct] (the same
    /// content placed straight in the aligned container) and in [bare] (the
    /// content with no container), so a case cannot pass on a container
    /// that draws its content where a bare block would sit.
    Future<(double, double, double)> measureForms(
      WidgetTester tester, {
      required String source,
      required String direct,
      required String bare,
      required String target,
      TextDirection ambient = TextDirection.ltr,
    }) async {
      await pumpGithub(tester, source, ambient: ambient);
      final double sourceDx = _measureGlyphCenterDx(tester, target);
      await pumpGithub(tester, direct, ambient: ambient);
      final double directDx = _measureGlyphCenterDx(tester, target);
      await pumpGithub(tester, bare, ambient: ambient);
      final double bareDx = _measureGlyphCenterDx(tester, target);
      return (sourceDx, directDx, bareDx);
    }

    testWidgets('a div with no align inside a centred div stays centred', (
      WidgetTester tester,
    ) async {
      // Mutations that must fail this test:
      // (a) map alignment none to `TextAlign.start` in `_buildAlignedBlock`
      //     -> `inner` is start-aligned.
      // (b) derive the column's cross alignment from the node's own
      //     alignment alone -> the `dir` div's paragraphs sit at the start.
      useWideView(tester);
      final (
        double sourceDx,
        double directDx,
        double bareDx,
      ) = await measureForms(
        tester,
        source: '<div align="center"><div>inner</div></div>\n',
        direct: '<div align="center">inner</div>\n',
        bare: '<div>inner</div>\n',
        target: 'inner',
      );
      expect((directDx - 450.0).abs(), lessThanOrEqualTo(2.0));
      expect(bareDx, lessThan(200.0));
      await pumpGithub(tester, '<div align="center"><div>inner</div></div>\n');
      expect(textAlignOf(tester, 'inner'), TextAlign.center);
      expect((sourceDx - directDx).abs(), lessThanOrEqualTo(0.5));

      await pumpGithub(
        tester,
        '<div align="center"><div dir="rtl"><p>alpha</p><p>beta</p></div>'
        '</div>\n',
      );
      expect(textAlignOf(tester, 'alpha'), TextAlign.center);
      expect(textAlignOf(tester, 'beta'), TextAlign.center);
      expect(
        (_measureGlyphCenterDx(tester, 'alpha') - 450.0).abs(),
        lessThanOrEqualTo(2.0),
      );
    });

    testWidgets('a paragraph with dir inside a right-aligned div stays right', (
      WidgetTester tester,
    ) async {
      // Mutation that must fail this test: map alignment none to
      // `TextAlign.start` in `_buildAlignedBlock` -> the `dir` paragraph's
      // wrapper draws `right` at the start.
      useWideView(tester);
      final (
        double sourceDx,
        double directDx,
        double bareDx,
      ) = await measureForms(
        tester,
        source: '<div align="right"><p dir="rtl">right</p></div>\n',
        direct: '<div align="right"><p>right</p></div>\n',
        bare: '<p>right</p>\n',
        target: 'right',
      );
      expect(directDx, greaterThan(700.0));
      expect(bareDx, lessThan(200.0));
      await pumpGithub(
        tester,
        '<div align="right"><p dir="rtl">right</p></div>\n',
      );
      expect(textAlignOf(tester, 'right'), TextAlign.right);
      expect((sourceDx - directDx).abs(), lessThanOrEqualTo(0.5));
    });

    testWidgets(
      'a list with dir inside a centred div sits where the list does',
      (WidgetTester tester) async {
        // Mutation that must fail this test: map alignment none to
        // `TextAlign.start` in `_buildAlignedBlock` -> the `dir` list's wrapper
        // draws `item` at the start.
        useWideView(tester);
        final (
          double sourceDx,
          double directDx,
          double bareDx,
        ) = await measureForms(
          tester,
          source:
              '<div align="center"><ul dir="rtl"><li>item</li></ul></div>\n',
          direct: '<div align="center"><ul><li>item</li></ul></div>\n',
          bare: '<ul><li>item</li></ul>\n',
          target: 'item',
        );
        expect((directDx - bareDx).abs(), greaterThan(100.0));
        expect((sourceDx - directDx).abs(), lessThanOrEqualTo(0.5));
      },
    );

    testWidgets(
      'a table with dir inside a centred div sits where the table does',
      (WidgetTester tester) async {
        // Guard: a table draws each cell by its column's alignment and reads
        // no inherited alignment, so the `dir` wrapper must draw `cell`
        // where the container draws it without one.
        useWideView(tester);
        final (double sourceDx, double directDx, double _) = await measureForms(
          tester,
          source:
              '<div align="center"><table dir="rtl"><tr><td>cell</td></tr>'
              '</table></div>\n',
          direct:
              '<div align="center"><table><tr><td>cell</td></tr></table>'
              '</div>\n',
          bare: '<table><tr><td>cell</td></tr></table>\n',
          target: 'cell',
        );
        expect((sourceDx - directDx).abs(), lessThanOrEqualTo(0.5));
      },
    );

    testWidgets('a div with no align at the top level keeps the start', (
      WidgetTester tester,
    ) async {
      // Mutation that must fail this test: centre the column of a wrapper
      // whose alignment is none -> `alpha` moves to the middle of the view.
      useWideView(tester);
      await pumpGithub(tester, '<div><p>alpha</p><p>beta</p></div>\n');
      expect(textAlignOf(tester, 'alpha'), TextAlign.start);
      expect(_measureGlyphCenterDx(tester, 'alpha'), lessThan(200.0));
    });

    testWidgets(
      'a dir div inside a right-aligned div draws its blocks at the right',
      (WidgetTester tester) async {
        // Mutation that must fail this test: centre the column of a wrapper
        // whose alignment is none -> `alpha` moves to the middle of the view.
        useWideView(tester);
        final (
          double sourceDx,
          double directDx,
          double bareDx,
        ) = await measureForms(
          tester,
          source:
              '<div align="right"><div dir="rtl"><p>alpha</p><p>beta</p>'
              '</div></div>\n',
          direct: '<div align="right"><p>alpha</p><p>beta</p></div>\n',
          bare: '<p>alpha</p><p>beta</p>\n',
          target: 'alpha',
        );
        expect(directDx, greaterThan(700.0));
        expect(bareDx, lessThan(200.0));
        expect((sourceDx - directDx).abs(), lessThanOrEqualTo(0.5));
      },
    );

    testWidgets(
      'under a right-to-left view an inherited left or right stays physical',
      (WidgetTester tester) async {
        // Mutation that must fail this test: key the wrapper's column
        // direction on the node's own alignment -> the `none` wrapper's
        // column resolves its end or start against the right-to-left view
        // and draws `alpha` on the wrong side.
        useWideView(tester);
        final (
          double rightDx,
          double rightDirectDx,
          double rightBareDx,
        ) = await measureForms(
          tester,
          source:
              '<div align="right"><div><p>alpha</p><p>beta</p></div></div>\n',
          direct: '<div align="right"><p>alpha</p><p>beta</p></div>\n',
          bare: '<p>alpha</p><p>beta</p>\n',
          target: 'alpha',
          ambient: TextDirection.rtl,
        );
        expect(rightDirectDx, greaterThan(700.0));
        expect(rightBareDx, greaterThan(700.0));
        expect((rightDx - rightDirectDx).abs(), lessThanOrEqualTo(0.5));

        final (
          double leftDx,
          double leftDirectDx,
          double leftBareDx,
        ) = await measureForms(
          tester,
          source:
              '<div align="left"><div><p>alpha</p><p>beta</p></div></div>\n',
          direct: '<div align="left"><p>alpha</p><p>beta</p></div>\n',
          bare: '<p>alpha</p><p>beta</p>\n',
          target: 'alpha',
          ambient: TextDirection.rtl,
        );
        expect(leftDirectDx, lessThan(200.0));
        expect(leftBareDx, greaterThan(700.0));
        expect((leftDx - leftDirectDx).abs(), lessThanOrEqualTo(0.5));
      },
    );

    testWidgets('an explicit inner align overrides the inherited one', (
      WidgetTester tester,
    ) async {
      // Mutation that must fail this test: keep the inherited alignment in
      // `_buildAlignedBlock` whatever the node's own alignment -> `left` and
      // `own` are centred.
      useWideView(tester);
      await pumpGithub(
        tester,
        '<div align="center"><div align="left">left</div></div>\n\n'
        '<div align="center"><p dir="rtl" align="left">own</p></div>\n',
      );
      expect(textAlignOf(tester, 'left'), TextAlign.left);
      expect(_measureGlyphCenterDx(tester, 'left'), lessThan(200.0));
      expect(textAlignOf(tester, 'own'), TextAlign.left);
      expect(_measureGlyphCenterDx(tester, 'own'), lessThan(200.0));
    });
  });
}
