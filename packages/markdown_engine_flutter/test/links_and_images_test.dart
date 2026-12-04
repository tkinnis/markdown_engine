import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:markdown_engine/markdown_engine.dart';
import 'package:markdown_engine_flutter/markdown_engine_flutter.dart';
import 'package:markdown_engine_flutter/src/fast_text.dart'
    show FastMarkdownText;
import 'package:markdown_engine_flutter/src/delegates.dart'
    show bindDocumentImagePolicy;
import 'package:markdown_engine_flutter/src/built_in_math.dart'
    show resolveMathLinkTapCallback;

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

String _fixture(String name) =>
    File('${_resolveRepoRoot()}/corpus/github/inputs/$name.md')
        .readAsStringSync();

enum _View { scrollable, sliver, streaming }

const MarkdownOptions _html = MarkdownOptions(resolveHtml: true);

/// Pumps [source] through one of the three render roots.
Future<void> _pump(
  WidgetTester tester,
  _View view,
  String source, {
  MarkdownOptions options = const MarkdownOptions(),
  MarkdownBuilderDelegates delegates = const MarkdownBuilderDelegates(),
  double width = 400,
  TextDirection direction = TextDirection.ltr,
}) async {
  final Widget body;
  switch (view) {
    case _View.scrollable:
      body = MarkdownView(
        source,
        options: options,
        delegates: delegates,
        selectable: false,
      );
    case _View.sliver:
      body = CustomScrollView(
        slivers: <Widget>[
          SliverMarkdownDocument(
            document: const MarkdownEngine().parse(source, options: options),
            delegates: delegates,
          ),
        ],
      );
    case _View.streaming:
      final StreamingMarkdownController stream = StreamingMarkdownController(
        options: options,
      );
      addTearDown(stream.dispose);
      body = MarkdownView.streaming(
        controller: stream,
        delegates: delegates,
        selectable: false,
      );
      await tester.pumpWidget(_host(body, width, direction));
      stream.append(source);
      stream.finish();
      await tester.pumpAndSettle();
      return;
  }
  await tester.pumpWidget(_host(body, width, direction));
  await tester.pumpAndSettle();
}

Widget _host(Widget body, double width, TextDirection direction) => MaterialApp(
  home: Directionality(
    textDirection: direction,
    child: Scaffold(
      body: Align(
        alignment: Alignment.topLeft,
        child: SizedBox(width: width, height: 600, child: body),
      ),
    ),
  ),
);

Future<void> _tapText(WidgetTester tester, String target) async {
  final Finder textFinder = find.byWidgetPredicate(
    (Widget w) => w is FastMarkdownText && w.plainText.contains(target),
  );
  expect(textFinder, findsOneWidget);
  final FastMarkdownText text = tester.widget<FastMarkdownText>(textFinder);
  final RenderBox box = tester.renderObject<RenderBox>(textFinder);
  final int idx = text.plainText.indexOf(target);
  final TextPainter painter = TextPainter(
    text: text.textSpan,
    textDirection: text.resolvedTextDirection,
    textAlign: text.resolvedTextAlign,
    textScaler: text.resolvedTextScaler,
  )..layout(maxWidth: box.size.width);
  addTearDown(painter.dispose);
  final List<TextBox> boxes = painter.getBoxesForSelection(
    TextSelection(baseOffset: idx, extentOffset: idx + target.length),
  );
  expect(boxes, isNotEmpty);
  await tester.tapAt(box.localToGlobal(boxes.first.toRect().center));
  await tester.pumpAndSettle();
}

int _linkSemantics(WidgetTester tester) {
  int count = 0;
  void visit(SemanticsNode node) {
    if (node.getSemanticsData().hasFlag(SemanticsFlag.isLink)) {
      count++;
    }
    node.visitChildren((SemanticsNode c) {
      visit(c);
      return true;
    });
  }

  visit(tester.binding.pipelineOwner.semanticsOwner!.rootSemanticsNode!);
  return count;
}

void main() {
  group('linkFilter', () {
    // T1. Mutations: (a) `policy.isAllowed(d) || filter(d)` makes the
    // javascript link live; (b) dropping the filter conjunct makes the
    // refused https link live.
    for (final _View view in _View.values) {
      testWidgets('narrows and never widens the policy in $view', (
        WidgetTester tester,
      ) async {
        final SemanticsHandle handle = tester.ensureSemantics();
        final List<String> tapped = <String>[];
        final List<Uri> opened = <Uri>[];
        await _pump(
          tester,
          view,
          '[ok](https://ok.org/a) [no](https://no.org/b) '
          '[js](javascript:alert(1))',
          delegates: MarkdownBuilderDelegates(
            linkFilter: (String d) =>
                !d.contains('no.org') || d.startsWith('javascript'),
            onTapLink: (String d, String? t) => tapped.add(d),
            onOpenWebLink: opened.add,
          ),
        );
        await _tapText(tester, 'ok');
        await _tapText(tester, 'no');
        await _tapText(tester, 'js');
        expect(tapped, <String>['https://ok.org/a']);
        expect(opened, <Uri>[Uri.parse('https://ok.org/a')]);
        expect(_linkSemantics(tester), 1);
        handle.dispose();
      });
    }

    // T2. Mutations: (a) the math site skips the filter; (b) the tap-time
    // re-check skips the filter; (c) only Markdown links are filtered, not
    // HTML <a>.
    for (final _View view in _View.values) {
      testWidgets('one resolver covers every link kind in $view', (
        WidgetTester tester,
      ) async {
        final List<String> tapped = <String>[];
        bool refuse(String d) => !d.contains('blocked.org');
        final MarkdownBuilderDelegates delegates = MarkdownBuilderDelegates(
          linkFilter: refuse,
          onTapLink: (String d, String? t) => tapped.add(d),
        );
        await _pump(
          tester,
          view,
          '[md](https://blocked.org/md) <https://blocked.org/auto> '
          '[fine](https://fine.org/x)',
          options: _html,
          delegates: delegates,
        );
        await _tapText(tester, 'md');
        await _tapText(tester, 'https://blocked.org/auto');
        await _tapText(tester, 'fine');
        expect(tapped, <String>['https://fine.org/x']);

        tapped.clear();
        await _pump(
          tester,
          view,
          _fixture('nested-links-html-block').replaceAll(
            'https://example.org/inner',
            'https://blocked.org/inner',
          ),
          options: _html,
          delegates: delegates,
        );
        await _tapText(tester, 'inner');
        expect(tapped, isEmpty);
        await _tapText(tester, 'before');
        expect(tapped, <String>['https://example.org/outer']);

        tapped.clear();
        await _pump(
          tester,
          view,
          _fixture('comment-inline-html-a-href')
              .replaceAll('https://example.org/pr', 'https://blocked.org/pr'),
          options: _html,
          delegates: delegates,
        );
        await _tapText(tester, 'inline link');
        expect(tapped, isEmpty);

        await _pump(
          tester,
          view,
          _fixture('mailto-links-live'),
          options: _html,
          delegates: MarkdownBuilderDelegates(
            linkFilter: (String d) => !d.startsWith('mailto:support'),
            onTapLink: (String d, String? t) => tapped.add(d),
          ),
        );
        await _tapText(tester, 'user@example.com');
        await _tapText(tester, 'email support');
        expect(tapped, <String>['mailto:user@example.com']);
      });
    }

    test('math href is filtered by the same resolver', () {
      final List<String> tapped = <String>[];
      final ValueChanged<String>? cb = resolveMathLinkTapCallback(
        isInsideMarkdownLink: false,
        delegates: MarkdownBuilderDelegates(
          linkFilter: (String d) => !d.contains('blocked.org'),
          onTapLink: (String d, String? t) => tapped.add(d),
        ),
        urlPolicy: const MarkdownUrlPolicy.strict(),
      );
      cb!('https://blocked.org');
      cb('https://fine.org');
      expect(tapped, <String>['https://fine.org']);
    });

    testWidgets('the tap-time check consults the filter again', (
      WidgetTester tester,
    ) async {
      final List<String> tapped = <String>[];
      bool open = true;
      await _pump(
        tester,
        _View.scrollable,
        '[ok](https://ok.org/a)',
        delegates: MarkdownBuilderDelegates(
          linkFilter: (String d) => open,
          onTapLink: (String d, String? t) => tapped.add(d),
        ),
      );
      open = false;
      await _tapText(tester, 'ok');
      expect(tapped, isEmpty);
    });

    // Mutation: dropping linkFilter from == keeps the cached spans live.
    for (final _View view in _View.values) {
      testWidgets('a new filter instance re-resolves cached links in $view', (
        WidgetTester tester,
      ) async {
        final List<String> tapped = <String>[];
        void onTap(String d, String? t) => tapped.add(d);
        const String source = '[ok](https://ok.org/a)';
        await _pump(
          tester,
          view,
          source,
          delegates: MarkdownBuilderDelegates(
            linkFilter: (String d) => true,
            onTapLink: onTap,
          ),
        );
        await _tapText(tester, 'ok');
        expect(tapped, hasLength(1));
        await _pump(
          tester,
          view,
          source,
          delegates: MarkdownBuilderDelegates(
            linkFilter: (String d) => !d.contains('ok.org'),
            onTapLink: onTap,
          ),
        );
        await _tapText(tester, 'ok');
        expect(tapped, hasLength(1));
      });
    }
  });

  group('image policy', () {
    const MarkdownUrlPolicy drive = MarkdownUrlPolicy.strict(
      allowDriveLetterPaths: true,
    );
    const MarkdownUrlPolicy strict = MarkdownUrlPolicy.strict();

    // T4. Mutations: (a) gate with the link policy only, ignoring the bound
    // image policy; (b) swap delegates.urlPolicy and options.imageUrlPolicy in
    // the layering; (c) bindDocumentImagePolicy always copies.
    for (final _View view in _View.values) {
      for (final String path in <String>['C:/pics/a.png', r'<C:\pics\a.png>']) {
        testWidgets('document imageUrlPolicy admits $path in $view', (
          WidgetTester tester,
        ) async {
          await _pump(
            tester,
            view,
            '![]($path)',
            options: const MarkdownOptions(imageUrlPolicy: drive),
          );
          expect(find.text('Local image'), findsOneWidget);
          expect(find.text('Disallowed URL scheme'), findsNothing);

          await _pump(tester, view, '![]($path)');
          expect(find.text('Local image'), findsNothing);
          expect(find.text('Disallowed URL scheme'), findsOneWidget);
        });
      }

      testWidgets('a UNC path stays refused in $view', (
        WidgetTester tester,
      ) async {
        await _pump(
          tester,
          view,
          r"![](<\\\\server\\share\\a.png>)",
          options: const MarkdownOptions(imageUrlPolicy: drive),
        );
        expect(find.text('Disallowed URL scheme'), findsOneWidget);
      });
    }

    // (policy sources: opts.image, opts.url, delegates.image, delegates.url,
    // expected drawn text)
    final List<
      (
        String,
        MarkdownUrlPolicy?,
        MarkdownUrlPolicy?,
        MarkdownUrlPolicy?,
        MarkdownUrlPolicy?,
        String,
      )
    >
    rows =
        <
          (
            String,
            MarkdownUrlPolicy?,
            MarkdownUrlPolicy?,
            MarkdownUrlPolicy?,
            MarkdownUrlPolicy?,
            String,
          )
        >[
          (
            'options.imageUrlPolicy alone',
            drive,
            null,
            null,
            null,
            'Local image',
          ),
          ('options.urlPolicy alone', null, drive, null, null, 'Local image'),
          (
            'options.imageUrlPolicy beats options.urlPolicy',
            strict,
            drive,
            null,
            null,
            'Disallowed URL scheme',
          ),
          (
            'delegates.urlPolicy beats options.imageUrlPolicy',
            strict,
            null,
            null,
            drive,
            'Local image',
          ),
          (
            'delegates.urlPolicy narrows options.imageUrlPolicy',
            drive,
            null,
            null,
            strict,
            'Disallowed URL scheme',
          ),
          (
            'delegates.imageUrlPolicy beats delegates.urlPolicy',
            null,
            null,
            drive,
            strict,
            'Local image',
          ),
          (
            'delegates.imageUrlPolicy narrows everything',
            drive,
            drive,
            strict,
            drive,
            'Disallowed URL scheme',
          ),
        ];
    for (final _View view in _View.values) {
      for (final row in rows) {
        testWidgets('layering: ${row.$1} in $view', (
          WidgetTester tester,
        ) async {
          final MarkdownOptions options = MarkdownOptions(
            sanitizeUrls: false,
            imageUrlPolicy: row.$2,
            urlPolicy: row.$3 ?? const MarkdownUrlPolicy.strict(),
          );
          final MarkdownBuilderDelegates delegates = MarkdownBuilderDelegates(
            imageUrlPolicy: row.$4,
            urlPolicy: row.$5,
          );
          expect(
            delegates.resolveImageUrlPolicy(options).isAllowed('C:/a.png'),
            row.$6 == 'Local image',
          );
          await _pump(
            tester,
            view,
            '![](C:/a.png)',
            options: options,
            delegates: delegates,
          );
          expect(find.text(row.$6), findsOneWidget);
        });
      }
    }

    test('bindDocumentImagePolicy returns the same delegates when unset', () {
      const MarkdownBuilderDelegates d = MarkdownBuilderDelegates();
      expect(
        identical(bindDocumentImagePolicy(d, const MarkdownOptions()), d),
        isTrue,
      );
      final MarkdownBuilderDelegates own = d.copyWith(imageUrlPolicy: strict);
      expect(
        identical(
          bindDocumentImagePolicy(own, MarkdownOptions(imageUrlPolicy: drive)),
          own,
        ),
        isTrue,
      );
      expect(
        bindDocumentImagePolicy(
          d,
          MarkdownOptions(imageUrlPolicy: drive),
        ).imageUrlPolicy,
        drive,
      );
    });

    test('remote classification is untouched by the bound policy', () {
      // Mutation: the bound image policy changes how remote addresses classify.
      const MarkdownOptions opts = MarkdownOptions(
        imageUrlPolicy: MarkdownUrlPolicy.strict(
          allowDriveLetterPaths: true,
          allowProtocolRelative: true,
        ),
      );
      for (final String d in <String>[
        '//cdn.org/a.png',
        'https://cdn.org/a.png',
        'x://host/a.png',
        'file:///C:/a.png',
        'C:/a.png',
        '#frag',
      ]) {
        expect(
          MarkdownBuilderDelegates.isRemoteImageUrl(d),
          isRemoteImageAddress(d),
          reason: d,
        );
      }
      final MarkdownDocument doc = const MarkdownEngine().parse(
        '![](//cdn.org/a.png) ![](C:/a.png) ![](https://cdn.org/b.png)',
        options: opts,
      );
      expect(doc.remoteImageAddresses, <String>[
        '//cdn.org/a.png',
        'https://cdn.org/b.png',
      ]);
    });
  });

  group('delegates value semantics', () {
    // T3. Mutation: omit linkFilter from == / hashCode / copyWith.
    test('linkFilter takes part in ==, hashCode and copyWith', () {
      bool filter(String d) => true;
      final MarkdownBuilderDelegates a = MarkdownBuilderDelegates(
        linkFilter: filter,
      );
      final MarkdownBuilderDelegates b = MarkdownBuilderDelegates(
        linkFilter: filter,
      );
      expect(a, b);
      expect(a.hashCode, b.hashCode);
      expect(a.copyWith(imageUrlPolicy: const MarkdownUrlPolicy()), isNot(a));
      expect(
        a,
        isNot(MarkdownBuilderDelegates(linkFilter: (String d) => true)),
      );
      expect(
        a.copyWith(onTapLink: (String d, String? t) {}).linkFilter,
        same(filter),
      );
    });
  });
}
