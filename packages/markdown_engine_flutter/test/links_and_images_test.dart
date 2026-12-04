import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:markdown_engine/markdown_engine.dart';
import 'package:markdown_engine_flutter/markdown_engine_flutter.dart';
import 'package:markdown_engine_flutter/src/fast_text.dart'
    show FastMarkdownText;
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
