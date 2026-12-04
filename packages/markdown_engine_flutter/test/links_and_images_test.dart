import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:markdown_engine_flutter/markdown_engine_flutter.dart';
import 'package:markdown_engine_flutter/src/built_in_math.dart'
    show resolveMathLinkTapCallback;
import 'package:markdown_engine_flutter/src/delegates.dart'
    show bindDocumentImagePolicy, hasConsumerNodeBuilders;
import 'package:markdown_engine_flutter/src/fast_text.dart'
    show FastMarkdownText;
import 'package:markdown_engine_flutter/src/streaming_canvas.dart'
    show canUseStreamingCanvasDelegates;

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
            remoteImagesApproved: delegates.remoteImagesApproved,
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
    if (node.getSemanticsData().flagsCollection.isLink) {
      count++;
    }
    node.visitChildren((SemanticsNode c) {
      visit(c);
      return true;
    });
  }

  visit(
    tester
        .renderObject(find.byType(MaterialApp))
        .owner!
        .semanticsOwner!
        .rootSemanticsNode!,
  );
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
          r'![](<\\\\server\\share\\a.png>)',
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

  group('imageRequestBuilder', () {
    const MarkdownOptions raw = MarkdownOptions(
      sanitizeUrls: false,
      urlPolicy: MarkdownUrlPolicy.strict(allowProtocolRelative: true),
    );
    const String source =
        '![a](https://cdn.org/a.png) ![b](javascript:alert(1)) '
        '![c](//x.org/c.png)';

    Map<String, MarkdownImageRefusal?> collect(
      List<MarkdownImageRequest> requests,
    ) => <String, MarkdownImageRefusal?>{
      for (final MarkdownImageRequest r in requests) r.node.alt: r.refusal,
    };

    // T5. Mutations: (b) always pass refusal null; (c) never call the builder
    // for refused images.
    for (final _View view in _View.values) {
      testWidgets('reports the refusal for each policy in $view', (
        WidgetTester tester,
      ) async {
        for (final (
              MarkdownImagePolicy policy,
              bool approved,
              MarkdownImageRefusal? remote,
            )
            row
            in <(MarkdownImagePolicy, bool, MarkdownImageRefusal?)>[
              (MarkdownImagePolicy.load, false, null),
              (
                MarkdownImagePolicy.block,
                false,
                MarkdownImageRefusal.remoteBlocked,
              ),
              (
                MarkdownImagePolicy.ask,
                false,
                MarkdownImageRefusal.remoteNeedsApproval,
              ),
              (MarkdownImagePolicy.ask, true, null),
            ]) {
          final List<MarkdownImageRequest> requests = <MarkdownImageRequest>[];
          await _pump(
            tester,
            view,
            source,
            options: raw,
            delegates: MarkdownBuilderDelegates(
              imagePolicy: row.$1,
              remoteImagesApproved: row.$2,
              imageRequestBuilder: (BuildContext c, MarkdownImageRequest r) {
                requests.add(r);
                return null;
              },
            ),
          );
          expect(collect(requests), <String, MarkdownImageRefusal?>{
            'a': row.$3,
            'b': MarkdownImageRefusal.disallowedUrl,
            'c': row.$3,
          }, reason: '${row.$1} approved=${row.$2}');
        }
      });
    }

    testWidgets('the destination is the stripped string the policy judged', (
      WidgetTester tester,
    ) async {
      final List<MarkdownImageRequest> requests = <MarkdownImageRequest>[];
      await _pump(
        tester,
        _View.scrollable,
        '![a](https://cdn.org/a.png\u200B)',
        options: raw,
        delegates: MarkdownBuilderDelegates(
          imagePolicy: MarkdownImagePolicy.load,
          imageRequestBuilder: (BuildContext c, MarkdownImageRequest r) {
            requests.add(r);
            return const SizedBox();
          },
        ),
      );
      expect(requests.single.node.destination, contains('\u200B'));
      expect(requests.single.destination, 'https://cdn.org/a.png');
    });

    testWidgets('a sanitized document reaches the builder as disallowed', (
      WidgetTester tester,
    ) async {
      final List<MarkdownImageRequest> requests = <MarkdownImageRequest>[];
      await _pump(
        tester,
        _View.scrollable,
        '![b](javascript:alert(1))',
        delegates: MarkdownBuilderDelegates(
          imageRequestBuilder: (BuildContext c, MarkdownImageRequest r) {
            requests.add(r);
            return null;
          },
        ),
      );
      expect(requests.single.destination, isEmpty);
      expect(requests.single.refusal, MarkdownImageRefusal.disallowedUrl);
      expect(find.text('Disallowed URL scheme'), findsOneWidget);
    });

    testWidgets('a <picture> arrives as the synthetic node with its sizes', (
      WidgetTester tester,
    ) async {
      final List<MarkdownImageRequest> requests = <MarkdownImageRequest>[];
      await _pump(
        tester,
        _View.scrollable,
        _fixture('html-picture-prefers-color-scheme'),
        options: _html,
        delegates: MarkdownBuilderDelegates(
          imagePolicy: MarkdownImagePolicy.load,
          imageRequestBuilder: (BuildContext c, MarkdownImageRequest r) {
            requests.add(r);
            return const SizedBox();
          },
        ),
      );
      expect(requests, hasLength(1));
      expect(requests.single.destination, 'https://example.org/logo-light.png');
      expect(requests.single.node.widthText, '240');
      expect(requests.single.node.align, 'center');
    });

    // Mutations: (a) call imageBuilder first; (d) return the engine
    // placeholder even when the builder returns a widget.
    testWidgets('precedence between the two builders and the engine', (
      WidgetTester tester,
    ) async {
      final List<String> imageBuilt = <String>[];
      Widget? Function(BuildContext, MarkdownImageRequest) requestWith(
        Widget? Function(MarkdownImageRequest) f,
      ) =>
          (BuildContext c, MarkdownImageRequest r) => f(r);
      Widget legacy(BuildContext c, ImageNode n) {
        imageBuilt.add(n.alt);
        return Text('LEGACY:${n.alt}');
      }

      // The request builder wins when it returns a widget.
      await _pump(
        tester,
        _View.scrollable,
        '![a](https://cdn.org/a.png)',
        options: raw,
        delegates: MarkdownBuilderDelegates(
          imagePolicy: MarkdownImagePolicy.load,
          imageBuilder: legacy,
          imageRequestBuilder: requestWith(
            (MarkdownImageRequest r) => const Text('REQUEST'),
          ),
        ),
      );
      expect(find.text('REQUEST'), findsOneWidget);
      expect(imageBuilt, isEmpty);

      // It falls through to imageBuilder for an image the engine draws.
      await _pump(
        tester,
        _View.scrollable,
        '![a](https://cdn.org/a.png)',
        options: raw,
        delegates: MarkdownBuilderDelegates(
          imagePolicy: MarkdownImagePolicy.load,
          imageBuilder: legacy,
          imageRequestBuilder: requestWith((MarkdownImageRequest r) => null),
        ),
      );
      expect(find.text('LEGACY:a'), findsOneWidget);

      // A refused image gets the engine placeholder, and its action works.
      int loads = 0;
      await _pump(
        tester,
        _View.scrollable,
        '![a](https://cdn.org/a.png)',
        options: raw,
        delegates: MarkdownBuilderDelegates(
          imagePolicy: MarkdownImagePolicy.ask,
          onLoadRemoteImages: () => loads++,
          imageBuilder: legacy,
          imageRequestBuilder: requestWith((MarkdownImageRequest r) => null),
        ),
      );
      expect(find.text('LEGACY:a'), findsNothing);
      expect(find.text('Load remote images'), findsOneWidget);
      await tester.tap(find.text('Load remote images'));
      expect(loads, 1);

      // A widget returned for a refused image replaces the placeholder.
      await _pump(
        tester,
        _View.scrollable,
        '![a](https://cdn.org/a.png)',
        options: raw,
        delegates: MarkdownBuilderDelegates(
          imagePolicy: MarkdownImagePolicy.block,
          imageRequestBuilder: requestWith(
            (MarkdownImageRequest r) => const Text('REFUSED-CUSTOM'),
          ),
        ),
      );
      expect(find.text('REFUSED-CUSTOM'), findsOneWidget);
      expect(find.text('a'), findsNothing);
    });
  });

  group('linkDestination', () {
    Widget? probe(
      List<(String, String?)> seen,
      BuildContext c,
      MarkdownImageRequest r,
    ) {
      seen.add((r.node.alt, r.linkDestination));
      return SizedBox(key: ValueKey<String>(r.node.alt), width: 40, height: 20);
    }

    // T6. Mutations: (a) drop the finally restore, so the trailing image gets
    // the link destination; (b) set the field for refused links too.
    for (final _View view in _View.values) {
      testWidgets('an image in a link is one link focus stop in $view', (
        WidgetTester tester,
      ) async {
        final SemanticsHandle handle = tester.ensureSemantics();
        final List<(String, String?)> seen = <(String, String?)>[];
        final List<String> tapped = <String>[];
        await _pump(
          tester,
          view,
          _fixture('linked-image-focus'),
          delegates: MarkdownBuilderDelegates(
            imagePolicy: MarkdownImagePolicy.load,
            imageRequestBuilder: (BuildContext c, MarkdownImageRequest r) =>
                probe(seen, c, r),
            onTapLink: (String d, String? t) => tapped.add(d),
          ),
        );
        expect(seen, <(String, String?)>[
          ('Build badge', 'https://example.org/builds'),
        ]);
        expect(_linkSemantics(tester), 1);
        await tester.tap(find.byKey(const ValueKey<String>('Build badge')));
        expect(tapped, <String>['https://example.org/builds']);
        handle.dispose();
      });

      testWidgets('the destination does not leak to siblings in $view', (
        WidgetTester tester,
      ) async {
        final List<(String, String?)> seen = <(String, String?)>[];
        await _pump(
          tester,
          view,
          '![x](https://cdn.org/y.png) [![a](https://cdn.org/b.png)]'
          '(https://l.org) ![z](https://cdn.org/w.png)',
          delegates: MarkdownBuilderDelegates(
            imagePolicy: MarkdownImagePolicy.load,
            imageRequestBuilder: (BuildContext c, MarkdownImageRequest r) =>
                probe(seen, c, r),
          ),
        );
        expect(seen, <(String, String?)>[
          ('x', null),
          ('a', 'https://l.org'),
          ('z', null),
        ]);
      });

      testWidgets('a refused link gives no destination and no tap in $view', (
        WidgetTester tester,
      ) async {
        final List<(String, String?)> seen = <(String, String?)>[];
        final List<String> tapped = <String>[];
        await _pump(
          tester,
          view,
          '[![a](https://cdn.org/b.png)](https://l.org)',
          delegates: MarkdownBuilderDelegates(
            imagePolicy: MarkdownImagePolicy.load,
            linkFilter: (String d) => !d.contains('l.org'),
            onTapLink: (String d, String? t) => tapped.add(d),
            imageRequestBuilder: (BuildContext c, MarkdownImageRequest r) =>
                probe(seen, c, r),
          ),
        );
        expect(seen, <(String, String?)>[('a', null)]);
        await tester.tap(find.byKey(const ValueKey<String>('a')));
        expect(tapped, isEmpty);
      });
    }

    testWidgets('an HTML link around a picture reports its destination', (
      WidgetTester tester,
    ) async {
      final List<(String, String?)> seen = <(String, String?)>[];
      await _pump(
        tester,
        _View.scrollable,
        '<div><a href="https://l.org/outer"><img alt="in" src="https://cdn.org/1.png"></a> '
        '<img alt="out" src="https://cdn.org/2.png"></div>',
        options: _html,
        delegates: MarkdownBuilderDelegates(
          imagePolicy: MarkdownImagePolicy.load,
          imageRequestBuilder: (BuildContext c, MarkdownImageRequest r) =>
              probe(seen, c, r),
        ),
      );
      expect(seen, <(String, String?)>[
        ('in', 'https://l.org/outer'),
        ('out', null),
      ]);
    });
  });

  group('consumer detection', () {
    // T10. Mutation: compute hasImageBuilder from imageBuilder only.
    test('either builder counts as an image builder', () {
      expect(const MarkdownBuilderDelegates().hasImageBuilder, isFalse);
      expect(
        MarkdownBuilderDelegates(
          imageBuilder: (BuildContext c, ImageNode n) => const SizedBox(),
        ).hasImageBuilder,
        isTrue,
      );
      final MarkdownBuilderDelegates request = MarkdownBuilderDelegates(
        imageRequestBuilder: (BuildContext c, MarkdownImageRequest r) => null,
      );
      expect(request.hasImageBuilder, isTrue);
      expect(
        request.copyWith(onTapLink: (String d, String? t) {}).hasImageBuilder,
        isTrue,
      );
      expect(hasConsumerNodeBuilders(request), isTrue);
      expect(canUseStreamingCanvasDelegates(request), isFalse);
      expect(
        canUseStreamingCanvasDelegates(const MarkdownBuilderDelegates()),
        isTrue,
      );
    });

    String buildSource({String lead = 'Lead paragraph.'}) {
      final StringBuffer buf = StringBuffer('$lead\n\n');
      for (int i = 0; i < 40; i++) {
        buf.write(
          'Paragraph $i.\n\n![Image $i](https://example.org/i$i.png)\n\n',
        );
      }
      return buf.toString();
    }

    for (final bool late in <bool>[true, false]) {
      testWidgets('a top edit with buildersReadPositionsLate: $late', (
        WidgetTester tester,
      ) async {
        const MarkdownEngine engine = MarkdownEngine();
        const IncrementalMarkdownParser inc = IncrementalMarkdownParser();
        final MarkdownDocument doc0 = engine.parse(buildSource());
        int calls = 0;
        final MarkdownBuilderDelegates delegates = MarkdownBuilderDelegates(
          imagePolicy: MarkdownImagePolicy.load,
          buildersReadPositionsLate: late,
          imageRequestBuilder: (BuildContext c, MarkdownImageRequest r) {
            calls++;
            return Text(r.node.alt);
          },
        );
        Widget host(MarkdownDocument doc) => MaterialApp(
          home: Scaffold(
            body: SingleChildScrollView(
              child: SizedBox(
                width: 800,
                child: MarkdownView.document(
                  document: doc,
                  scrollable: false,
                  delegates: delegates,
                ),
              ),
            ),
          ),
        );
        await tester.pumpWidget(host(doc0));
        expect(calls, 40);
        calls = 0;
        final MarkdownDocument doc1 = inc
            .parseIncremental(
              buildSource(lead: 'Lead paragraph, edited.'),
              previousDocument: doc0,
            )
            .document;
        await tester.pumpWidget(host(doc1));
        if (late) {
          expect(calls, 0);
        } else {
          expect(calls, 40);
        }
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
        a.copyWith(
          imageRequestBuilder: (BuildContext c, MarkdownImageRequest r) => null,
        ),
        isNot(a),
      );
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
