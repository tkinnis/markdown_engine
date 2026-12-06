import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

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
import 'package:markdown_engine_flutter/src/image_sizing.dart'
    show MarkdownPercentSizedImage;
import 'package:markdown_engine_flutter/src/inline_renderer.dart'
    show buildMarkdownImageWidget;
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

  group('percent width and align', () {
    const String png =
        'data:image/png;base64,iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADU'
        'lEQVR42mNkYPhfDwAChwGA60e6kgAAAABJRU5ErkJggg==';
    const MarkdownOptions htmlData = MarkdownOptions(
      resolveHtml: true,
      urlPolicy: MarkdownUrlPolicy.strict(allowSafeImageDataUrls: true),
    );
    String expected(String name) =>
        File('${_resolveRepoRoot()}/corpus/github/expected/$name.html')
            .readAsStringSync();

    Finder percentWrappers() =>
        find.byType(MarkdownPercentSizedImage, skipOffstage: false);

    Future<Size> imageSize(WidgetTester tester) async =>
        tester.getSize(find.byType(Image, skipOffstage: false));

    // T7. Mutations: (a) ignore widthText; (b) treat '50%' as 50 px; (c)
    // fraction without the clamp; (d) wrap every image in the percent widget;
    // (e) swap the render box for a LayoutBuilder.
    test('the recorded GitHub output keeps the percentage and max-width', () {
      final String html = expected('html-img-percent-width');
      expect(html, contains('width="50%"'));
      expect(html, contains('max-width: 100%'));
    });

    for (final _View view in _View.values) {
      testWidgets('50% is half the container width in $view', (
        WidgetTester tester,
      ) async {
        await _pump(
          tester,
          view,
          _fixture('html-img-percent-width')
              .replaceAll('https://example.org/banner.png', png),
          options: htmlData,
        );
        expect((await imageSize(tester)).width, 200);
        expect(percentWrappers(), findsOneWidget);
      });

      testWidgets(
        'percent is of the container in a list and a quote in $view',
        (WidgetTester tester) async {
          await _pump(
            tester,
            view,
            '- <img src="$png" width="50%" alt="l">\n\n'
            '> <img src="$png" width="50%" alt="q">\n',
            options: htmlData,
          );
          final List<Element> images = find
              .byType(Image, skipOffstage: false)
              .evaluate()
              .toList();
          expect(images, hasLength(2));
          for (final Element e in images) {
            final double width = (e.renderObject! as RenderBox).size.width;
            final RenderBox container =
                (find
                        .ancestor(
                          of: find.byWidget(e.widget),
                          matching: find.byType(
                            MarkdownPercentSizedImage,
                            skipOffstage: false,
                          ),
                        )
                        .evaluate()
                        .single
                        .renderObject!
                    as RenderBox);
            expect(width, container.size.width);
            expect(width, lessThan(200));
            expect(width, greaterThan(100));
          }
        },
      );
    }

    for (final (String text, double? width) in <(String, double?)>[
      ('150%', 400),
      ('12.5%', 50),
      ('0%', null),
      ('abc%', null),
      ('50', null),
    ]) {
      testWidgets('width="$text" draws ${width ?? 'no percent wrapper'}', (
        WidgetTester tester,
      ) async {
        await _pump(
          tester,
          _View.scrollable,
          '<img src="$png" width="$text" alt="x">',
          options: htmlData,
        );
        if (width == null) {
          expect(percentWrappers(), findsNothing);
        } else {
          expect((await imageSize(tester)).width, width);
        }
      });
    }

    testWidgets('a numeric width keeps the plain Image', (
      WidgetTester tester,
    ) async {
      await _pump(
        tester,
        _View.scrollable,
        '<img src="$png" width="240" alt="x">',
        options: htmlData,
      );
      expect(percentWrappers(), findsNothing);
      expect(
        tester.widget<Image>(find.byType(Image, skipOffstage: false)).width,
        240,
      );
    });

    const List<(String?, double?)> grammar = <(String?, double?)>[
      ('50%', 0.5),
      (' 50 %', 0.5),
      ('12.5%', 0.125),
      ('150%', 1.0),
      ('100%', 1.0),
      ('0%', null),
      ('0.0%', null),
      ('+50%', null),
      ('-5%', null),
      ('50.5', null),
      ('50', null),
      ('%', null),
      (null, null),
    ];

    test('the request getter and the drawing path share one grammar', () {
      for (final (String? text, double? fraction) in grammar) {
        final MarkdownImageRequest request = MarkdownImageRequest(
          node: ImageNode(destination: 'x', alt: '', widthText: text),
          destination: 'x',
        );
        expect(request.widthFraction, fraction, reason: '$text');
      }
    });

    for (final (String? text, double? fraction) in <(String?, double?)>[
      ('50%', 0.5),
      (' 50 %', 0.5),
      ('150%', 1.0),
      ('+50%', null),
      ('50', null),
    ]) {
      testWidgets('the drawn width agrees with the getter for "$text"', (
        WidgetTester tester,
      ) async {
        late Widget drawn;
        await tester.pumpWidget(
          MaterialApp(
            home: Builder(
              builder: (BuildContext context) {
                drawn = buildMarkdownImageWidget(
                  context: context,
                  node: ImageNode(destination: png, alt: '', widthText: text),
                  theme: MarkdownTheme.of(context),
                  delegates: const MarkdownBuilderDelegates(),
                  urlPolicy: const MarkdownUrlPolicy.strict(
                    allowSafeImageDataUrls: true,
                  ),
                  remoteImagesApproved: false,
                );
                return Align(
                  alignment: Alignment.topLeft,
                  child: ConstrainedBox(
                    constraints: BoxConstraints.loose(const Size(300, 600)),
                    child: drawn,
                  ),
                );
              },
            ),
          ),
        );
        if (fraction == null) {
          expect(drawn, isNot(isA<MarkdownPercentSizedImage>()));
        } else {
          expect((drawn as MarkdownPercentSizedImage).fraction, fraction);
          expect(
            (await imageSize(tester)).width,
            closeTo(300 * fraction, 0.001),
          );
        }
      });
    }

    testWidgets('percent width caps the height at the height attribute', (
      WidgetTester tester,
    ) async {
      // Mutation: drop the height cap from the render box.
      await tester.pumpWidget(
        _host(
          Align(
            alignment: Alignment.topLeft,
            child: const MarkdownPercentSizedImage(
              fraction: 0.5,
              maxHeight: 60,
              child: SizedBox(width: 500, height: 300),
            ),
          ),
          400,
          TextDirection.ltr,
        ),
      );
      expect(
        tester.getSize(
          find.byType(MarkdownPercentSizedImage, skipOffstage: false),
        ),
        const Size(200, 60),
      );
      await _pump(
        tester,
        _View.scrollable,
        '<img src="$png" width="50%" height="60" alt="x">',
        options: htmlData,
      );
      expect(
        tester.widget<MarkdownPercentSizedImage>(percentWrappers()).maxHeight,
        60,
      );
    });

    testWidgets(
      'an unbounded parent keeps the natural size and does not throw',
      (WidgetTester tester) async {
        // Mutation: always build width * fraction, which is infinite here.
        await tester.pumpWidget(
          const Directionality(
            textDirection: TextDirection.ltr,
            child: UnconstrainedBox(
              child: MarkdownPercentSizedImage(
                fraction: 0.5,
                child: SizedBox(width: 80, height: 20),
              ),
            ),
          ),
        );
        expect(tester.takeException(), isNull);
        expect(
          tester.getSize(
            find.byType(MarkdownPercentSizedImage, skipOffstage: false),
          ),
          const Size(80, 20),
        );
      },
    );

    testWidgets('intrinsic and dry-layout parents do not throw', (
      WidgetTester tester,
    ) async {
      // Mutation: swap the render box for a LayoutBuilder.
      await tester.pumpWidget(
        const Directionality(
          textDirection: TextDirection.ltr,
          child: Center(
            child: IntrinsicHeight(
              child: IntrinsicWidth(
                child: MarkdownPercentSizedImage(
                  fraction: 0.5,
                  child: SizedBox(width: 80, height: 20),
                ),
              ),
            ),
          ),
        ),
      );
      expect(tester.takeException(), isNull);
      expect(
        tester.getSize(
          find.byType(MarkdownPercentSizedImage, skipOffstage: false),
        ),
        const Size(80, 20),
      );
    });

    for (final _View view in _View.values) {
      testWidgets('a percent image in a table cell does not throw in $view', (
        WidgetTester tester,
      ) async {
        await _pump(
          tester,
          view,
          '| a | b |\n| - | - |\n| <img src="$png" width="50%" alt="x"> | text |\n',
          options: htmlData,
        );
        expect(tester.takeException(), isNull);
        expect(find.byType(Image, skipOffstage: false), findsOneWidget);
      });
    }

    // T8. Mutations: (a) read align for ImageNode only, not the picture
    // branch; (b) use AlignmentDirectional; (c) treat 'center' as centring;
    // (d) read align without a null check (the resolveHtml: false row).
    Future<double> left(WidgetTester tester) async =>
        tester.getTopLeft(find.byType(Image, skipOffstage: false)).dx;

    for (final _View view in _View.values) {
      testWidgets('align places a standalone image physically in $view', (
        WidgetTester tester,
      ) async {
        String doc(String? align) =>
            '<p><img src="$png" width="100" height="10" '
            '${align == null ? '' : 'align="$align"'} alt="x"></p>';
        await _pump(tester, view, doc('right'), options: htmlData);
        expect(await left(tester), 300);
        await _pump(tester, view, doc('left'), options: htmlData);
        expect(await left(tester), 0);
        await _pump(tester, view, doc('center'), options: htmlData);
        expect(await left(tester), 0);
        await _pump(tester, view, doc(null), options: htmlData);
        expect(await left(tester), 0);
        await _pump(
          tester,
          view,
          doc('left'),
          options: htmlData,
          direction: TextDirection.rtl,
        );
        expect(await left(tester), 0);
        await _pump(
          tester,
          view,
          doc(null),
          options: htmlData,
          direction: TextDirection.rtl,
        );
        expect(await left(tester), 300);
      });
    }

    testWidgets('the corpus right-aligned avatar sits on the right edge', (
      WidgetTester tester,
    ) async {
      expect(expected('html-img-align-attribute'), contains('align="right"'));
      await _pump(
        tester,
        _View.scrollable,
        _fixture('html-img-align-attribute')
            .replaceAll('https://example.org/avatar.png', png),
        options: htmlData,
      );
      expect(
        tester.getTopRight(find.byType(Image, skipOffstage: false)).dx,
        400,
      );
    });

    testWidgets('a picture honours align through the same placement', (
      WidgetTester tester,
    ) async {
      expect(
        expected('html-picture-prefers-color-scheme'),
        contains('align="center"'),
      );
      await _pump(
        tester,
        _View.scrollable,
        '<picture>\n'
        '  <source media="(prefers-color-scheme: dark)" srcset="$png">\n'
        '  <img src="$png" width="100" height="10" align="right" alt="x">\n'
        '</picture>',
        options: htmlData,
      );
      expect(
        tester.getTopRight(find.byType(Image, skipOffstage: false)).dx,
        400,
      );
    });

    testWidgets('the img attribute wins over an enclosing p align=center', (
      WidgetTester tester,
    ) async {
      await _pump(
        tester,
        _View.scrollable,
        '<p align="center"><img src="$png" width="100" height="10" align="right" alt="x"></p>',
        options: htmlData,
      );
      expect(
        tester.getTopRight(find.byType(Image, skipOffstage: false)).dx,
        400,
      );
      await _pump(
        tester,
        _View.scrollable,
        '<p align="center"><img src="$png" width="100" height="10" alt="x"></p>',
        options: htmlData,
      );
      expect(await left(tester), 150);
    });

    testWidgets('a request builder output is placed by align too', (
      WidgetTester tester,
    ) async {
      await _pump(
        tester,
        _View.scrollable,
        '<p><img src="$png" align="right" alt="x"></p>',
        options: htmlData,
        delegates: MarkdownBuilderDelegates(
          imageRequestBuilder: (BuildContext c, MarkdownImageRequest r) =>
              const SizedBox(key: ValueKey<String>('b'), width: 50, height: 10),
        ),
      );
      expect(
        tester.getTopRight(find.byKey(const ValueKey<String>('b'))).dx,
        400,
      );
    });

    testWidgets('an unaligned builder output keeps the text alignment', (
      WidgetTester tester,
    ) async {
      await _pump(
        tester,
        _View.scrollable,
        '![x](https://cdn.org/a.png)',
        delegates: MarkdownBuilderDelegates(
          imagePolicy: MarkdownImagePolicy.load,
          imageBuilder: (BuildContext c, ImageNode n) =>
              const SizedBox(key: ValueKey<String>('b'), width: 50, height: 10),
        ),
      );
      expect(tester.getTopLeft(find.byKey(const ValueKey<String>('b'))).dx, 0);
    });

    testWidgets('without resolveHtml nothing is aligned or sized by percent', (
      WidgetTester tester,
    ) async {
      await _pump(
        tester,
        _View.scrollable,
        '<p><img src="$png" width="50%" align="right" alt="x"></p>',
        options: const MarkdownOptions(
          urlPolicy: MarkdownUrlPolicy.strict(allowSafeImageDataUrls: true),
        ),
      );
      expect(percentWrappers(), findsNothing);
    });

    // T9. Mutation: apply the percent branch only in the sliver root.
    testWidgets(
      'every input path and every view draw the same width and place',
      (WidgetTester tester) async {
        final String source =
            '<p><img src="$png" width="50%" align="right" alt="x"></p>\n';
        const MarkdownEngine engine = MarkdownEngine();
        final MarkdownDocument parsed = engine.parse(source, options: htmlData);
        final MarkdownDocument incremental = const IncrementalMarkdownParser()
            .parseIncremental('$source\ntrailing', previousDocument: parsed)
            .document;
        final MarkdownDocument edited = const IncrementalMarkdownParser()
            .parseIncremental(source, previousDocument: incremental)
            .document;
        final List<(double, double)> seen = <(double, double)>[];
        for (final MarkdownDocument doc in <MarkdownDocument>[parsed, edited]) {
          await tester.pumpWidget(
            _host(
              MarkdownView.document(document: doc, scrollable: false),
              400,
              TextDirection.ltr,
            ),
          );
          await tester.pumpAndSettle();
          seen.add((
            (await imageSize(tester)).width,
            tester.getTopRight(find.byType(Image, skipOffstage: false)).dx,
          ));
          await tester.pumpWidget(
            _host(
              CustomScrollView(
                slivers: <Widget>[SliverMarkdownDocument(document: doc)],
              ),
              400,
              TextDirection.ltr,
            ),
          );
          await tester.pumpAndSettle();
          seen.add((
            (await imageSize(tester)).width,
            tester.getTopRight(find.byType(Image, skipOffstage: false)).dx,
          ));
        }
        await _pump(tester, _View.streaming, source, options: htmlData);
        seen.add((
          (await imageSize(tester)).width,
          tester.getTopRight(find.byType(Image, skipOffstage: false)).dx,
        ));
        expect(seen, everyElement(const (200.0, 400.0)));
      },
    );

    group('builder image sizing', () {
      // A 4 by 1 png: a fixed height and a capped height give different sizes
      // for it, where they agree for the square png.
      const String wide =
          'data:image/png;base64,iVBORw0KGgoAAAANSUhEUgAAAAQAAAABCAYAAAD5PA/'
          'NAAAAD0lEQVR4nGP4z8DwHxkDAEPNB/lfEPxcAAAAAElFTkSuQmCC';
      final Uint8List pngBytes = base64Decode(png.split(',').last);
      final Uint8List wideBytes = base64Decode(wide.split(',').last);

      // The builder the sizeMarkdownImage dartdoc shows.
      MarkdownBuilderDelegates sized(Uint8List bytes) =>
          MarkdownBuilderDelegates(
            imageRequestBuilder: (BuildContext c, MarkdownImageRequest r) =>
                r.refusal != null
                ? null
                : sizeMarkdownImage(
                    r.node,
                    Image.memory(bytes, fit: BoxFit.contain),
                  ),
          );

      List<Element> images() =>
          find.byType(Image, skipOffstage: false).evaluate().toList();

      // The left edge and width of each drawn image. Its height depends on
      // whether the image cache holds the decoded png, so it is left out.
      List<(double, double)> imageColumns(
        WidgetTester tester,
      ) => <(double, double)>[
        for (final Element e in images())
          (
            tester.getTopLeft(find.byWidget(e.widget, skipOffstage: false)).dx,
            tester.getSize(find.byWidget(e.widget, skipOffstage: false)).width,
          ),
      ];

      ImageNode node({String? widthText, int? height, String? heightText}) =>
          ImageNode(
            destination: 'a.png',
            alt: '',
            widthText: widthText,
            height: height,
            heightText: heightText,
          );

      test('a node without a percentage width returns the child itself', () {
        // Mutation: always wrap, for example with a default fraction of 1.0.
        const SizedBox child = SizedBox();
        for (final String? text in <String?>[
          null,
          '240',
          '240px',
          '0%',
          '+50%',
          '50',
          'abc%',
        ]) {
          expect(
            sizeMarkdownImage(node(widthText: text), child),
            same(child),
            reason: '$text',
          );
        }
      });

      test('the helper reads the request getter grammar', () {
        // Mutation: give the helper its own parse,
        // double.tryParse(text.replaceAll('%', '')), which reads '+50%',
        // '-5%' and '50' as percentages.
        const SizedBox child = SizedBox();
        for (final (String? text, double? fraction) in grammar) {
          final ImageNode n = node(widthText: text);
          final MarkdownImageRequest request = MarkdownImageRequest(
            node: n,
            destination: 'a.png',
          );
          expect(request.widthFraction, fraction, reason: '$text');
          final Widget sizedChild = sizeMarkdownImage(n, child);
          if (fraction == null) {
            expect(sizedChild, same(child), reason: '$text');
          } else {
            expect(
              (sizedChild as MarkdownPercentSizedImage).fraction,
              fraction,
              reason: '$text',
            );
          }
        }
      });

      testWidgets('the helper builds the box the drawing path builds', (
        WidgetTester tester,
      ) async {
        // Mutations: the helper builds its own box without the cap; the
        // drawing path takes its cap from anything but node.height.
        final List<ImageNode> nodes = <ImageNode>[
          ImageNode(destination: png, alt: '', widthText: '50%', height: 60),
          ImageNode(destination: png, alt: '', widthText: '50%'),
          ImageNode(destination: png, alt: '', widthText: '150%', height: 60),
          ImageNode(
            destination: png,
            alt: '',
            widthText: '50%',
            heightText: '50%',
          ),
        ];
        final List<Widget> drawn = <Widget>[];
        await tester.pumpWidget(
          MaterialApp(
            home: Builder(
              builder: (BuildContext context) {
                for (final ImageNode n in nodes) {
                  drawn.add(
                    buildMarkdownImageWidget(
                      context: context,
                      node: n,
                      theme: MarkdownTheme.of(context),
                      delegates: const MarkdownBuilderDelegates(),
                      urlPolicy: const MarkdownUrlPolicy.strict(
                        allowSafeImageDataUrls: true,
                      ),
                      remoteImagesApproved: false,
                    ),
                  );
                }
                return const SizedBox();
              },
            ),
          ),
        );
        expect(drawn, hasLength(nodes.length));
        for (int i = 0; i < nodes.length; i++) {
          final MarkdownPercentSizedImage engine =
              drawn[i] as MarkdownPercentSizedImage;
          final MarkdownPercentSizedImage helper = sizeMarkdownImage(
            nodes[i],
            const SizedBox(),
          ) as MarkdownPercentSizedImage;
          expect(helper.fraction, engine.fraction, reason: '$i');
          expect(helper.maxHeight, engine.maxHeight, reason: '$i');
        }
        expect(
          <double?>[
            for (final Widget w in drawn)
              (w as MarkdownPercentSizedImage).maxHeight,
          ],
          <double?>[60, null, 60, null],
        );
      });

      test('the helper sizes and does not place', () {
        // Mutation: wrap the box in an Align, as the paragraph does.
        const SizedBox child = SizedBox();
        final Widget sizedChild = sizeMarkdownImage(
          node(widthText: '50%'),
          child,
        );
        expect(sizedChild, isA<MarkdownPercentSizedImage>());
        expect((sizedChild as MarkdownPercentSizedImage).child, same(child));
      });

      for (final _View view in _View.values) {
        testWidgets('a sized builder image matches the drawn one in $view', (
          WidgetTester tester,
        ) async {
          // Mutation: the helper returns the child unsized.
          final String source = _fixture('html-img-percent-width')
              .replaceAll('https://example.org/banner.png', png);
          await _pump(tester, view, source, options: htmlData);
          final List<(double, double)> engine = imageColumns(tester);
          await _pump(
            tester,
            view,
            source,
            options: htmlData,
            delegates: sized(pngBytes),
          );
          expect(imageColumns(tester), engine);
          expect(engine, <(double, double)>[(0, 200)]);
          expect(percentWrappers(), findsOneWidget);
        });

        testWidgets('a sized builder image is placed as the drawn one in '
            '$view', (WidgetTester tester) async {
          // Mutation: the helper wraps the box in an Align or an
          // AlignmentDirectional Align, so the paragraph's placement moves.
          for (final (
                String source,
                TextDirection direction,
                (double, double) column,
              )
              in <(String, TextDirection, (double, double))>[
                (
                  '<p><img src="$png" width="50%" align="right" alt="x"></p>',
                  TextDirection.ltr,
                  (200, 200),
                ),
                (
                  '<p><img src="$png" width="50%" align="right" alt="x"></p>',
                  TextDirection.rtl,
                  (200, 200),
                ),
                (
                  '<p align="center"><img src="$png" width="50%" alt="x"></p>',
                  TextDirection.ltr,
                  (100, 200),
                ),
              ]) {
            await _pump(
              tester,
              view,
              source,
              options: htmlData,
              direction: direction,
            );
            final (double, double) engine = imageColumns(tester).single;
            await _pump(
              tester,
              view,
              source,
              options: htmlData,
              direction: direction,
              delegates: sized(pngBytes),
            );
            final (double, double) builder = imageColumns(tester).single;
            expect(builder, engine, reason: '$source $direction');
            expect(builder, column, reason: '$source $direction');
          }
        });

        testWidgets('a sized builder image takes its share of a list, a quote '
            'and a line of text in $view', (WidgetTester tester) async {
          // Mutation: the helper sizes from MediaQuery.sizeOf (the window)
          // instead of the width its parent offers.
          for (final String source in <String>[
            '- <img src="$png" width="50%" alt="l">\n\n'
                '> <img src="$png" width="50%" alt="q">\n',
            'text <img src="$png" width="50%" alt="t"> text\n',
          ]) {
            await _pump(tester, view, source, options: htmlData);
            final List<double> engine = <double>[
              for (final (double, double) c in imageColumns(tester)) c.$2,
            ];
            await _pump(
              tester,
              view,
              source,
              options: htmlData,
              delegates: sized(pngBytes),
            );
            expect(engine, isNotEmpty, reason: source);
            expect(
              <double>[
                for (final (double, double) c in imageColumns(tester)) c.$2,
              ],
              engine,
              reason: source,
            );
          }
          expect(imageColumns(tester).single.$2, 200);
        });

        testWidgets('a sized builder image in a table cell does not throw in '
            '$view', (WidgetTester tester) async {
          // Mutations: the helper wraps the box in LayoutBuilder(builder:
          // (context, constraints) => percentSizedImage(fraction, node,
          // child)), which throws under the cell's intrinsic layout and fails
          // the exception check; the helper returns FractionallySizedBox(
          // widthFactor: fraction, child: child), which lays out in a cell
          // without throwing and fails the wrapper check.
          await _pump(
            tester,
            view,
            '| a | b |\n| - | - |\n'
            '| <img src="$png" width="50%" alt="x"> | text |\n',
            options: htmlData,
            delegates: sized(pngBytes),
          );
          expect(tester.takeException(), isNull);
          expect(percentWrappers(), findsOneWidget);
        });

        testWidgets('a sized builder picture matches the drawn one in $view', (
          WidgetTester tester,
        ) async {
          // Mutation: drop widthText from the synthetic picture ImageNode in
          // either renderer, which leaves both paths unsized.
          for (final String source in <String>[
            '<picture>\n'
                '  <source media="(prefers-color-scheme: dark)" '
                'srcset="$png">\n'
                '  <img src="$png" width="50%" alt="x">\n'
                '</picture>\n',
            'Logo: <picture><source media="(prefers-color-scheme: dark)" '
                'srcset="$png"><img src="$png" width="50%" alt="x"></picture> '
                'end\n',
          ]) {
            await _pump(tester, view, source, options: htmlData);
            final List<(double, double)> engine = imageColumns(tester);
            await _pump(
              tester,
              view,
              source,
              options: htmlData,
              delegates: sized(pngBytes),
            );
            expect(imageColumns(tester), engine, reason: source);
            expect(engine.single.$2, 200, reason: source);
          }
        });

        testWidgets('a percent width owns both pixel dimensions in $view', (
          WidgetTester tester,
        ) async {
          // Mutations: imagePixelHeight ignores the fraction, so the drawn
          // Image takes height 60; the builder's child takes
          // height: node.height.
          for (final String source in <String>[
            '<img src="$wide" width="50%" height="60" alt="w">\n',
            'text <img src="$wide" width="50%" height="60" alt="w"> text\n',
          ]) {
            await _pump(tester, view, source, options: htmlData);
            final Image drawn = tester.widget<Image>(
              find.byType(Image, skipOffstage: false),
            );
            expect(drawn.width, isNull, reason: source);
            expect(drawn.height, isNull, reason: source);
            expect(
              tester.widget<MarkdownPercentSizedImage>(percentWrappers()),
              isA<MarkdownPercentSizedImage>().having(
                (MarkdownPercentSizedImage w) => w.maxHeight,
                'maxHeight',
                60,
              ),
              reason: source,
            );
            for (final MarkdownBuilderDelegates delegates
                in <MarkdownBuilderDelegates>[
                  const MarkdownBuilderDelegates(),
                  sized(wideBytes),
                ]) {
              await _pump(
                tester,
                view,
                source,
                options: htmlData,
                delegates: delegates,
              );
              // Decode each drawn image through its own provider, which is
              // the image-cache entry the widget listens to.
              for (final Element e in images()) {
                await tester.runAsync(
                  () => precacheImage((e.widget as Image).image, e),
                );
              }
              await tester.pump();
              expect(
                tester.getSize(find.byType(Image, skipOffstage: false)),
                const Size(200, 50),
                reason: '$source $delegates',
              );
            }
          }
        });
      }

      testWidgets('a hand-built node with a percent and a pixel width draws '
          'the Image without either pixel size', (WidgetTester tester) async {
        // Mutations: imagePixelWidth or imagePixelHeight ignores the
        // fraction.
        late Widget drawn;
        await tester.pumpWidget(
          MaterialApp(
            home: Builder(
              builder: (BuildContext context) {
                drawn = buildMarkdownImageWidget(
                  context: context,
                  node: const ImageNode(
                    destination: wide,
                    alt: 'w',
                    width: 240,
                    height: 60,
                    widthText: '50%',
                  ),
                  theme: MarkdownTheme.of(context),
                  delegates: const MarkdownBuilderDelegates(),
                  urlPolicy: const MarkdownUrlPolicy.strict(
                    allowSafeImageDataUrls: true,
                  ),
                  remoteImagesApproved: false,
                );
                return drawn;
              },
            ),
          ),
        );
        final Image image =
            (drawn as MarkdownPercentSizedImage).child! as Image;
        expect(image.width, isNull);
        expect(image.height, isNull);
      });

      testWidgets('the helper caps the height and does not fix it', (
        WidgetTester tester,
      ) async {
        // Mutation: the helper gives the child a fixed height inside the box
        // (SizedBox(height: node.height)), which measures 200x60.
        await tester.pumpWidget(
          _host(
            Align(
              alignment: Alignment.topLeft,
              child: sizeMarkdownImage(
                node(widthText: '50%', height: 60),
                const AspectRatio(
                  key: ValueKey<String>('child'),
                  aspectRatio: 4,
                  child: SizedBox.expand(),
                ),
              ),
            ),
            400,
            TextDirection.ltr,
          ),
        );
        expect(
          tester.getSize(find.byKey(const ValueKey<String>('child'))),
          const Size(200, 50),
        );
      });

      testWidgets('the helper keeps the natural size under an unbounded or '
          'intrinsic parent', (WidgetTester tester) async {
        // Mutation: the helper returns FractionallySizedBox(widthFactor:
        // fraction, child: child), which throws under the unbounded width.
        await tester.pumpWidget(
          Directionality(
            textDirection: TextDirection.ltr,
            child: UnconstrainedBox(
              child: sizeMarkdownImage(
                node(widthText: '50%'),
                const SizedBox(
                  key: ValueKey<String>('child'),
                  width: 80,
                  height: 20,
                ),
              ),
            ),
          ),
        );
        expect(tester.takeException(), isNull);
        expect(
          tester.getSize(find.byKey(const ValueKey<String>('child'))),
          const Size(80, 20),
        );
        await tester.pumpWidget(
          Directionality(
            textDirection: TextDirection.ltr,
            child: Center(
              child: IntrinsicHeight(
                child: IntrinsicWidth(
                  child: sizeMarkdownImage(
                    node(widthText: '50%'),
                    const SizedBox(
                      key: ValueKey<String>('child'),
                      width: 80,
                      height: 20,
                    ),
                  ),
                ),
              ),
            ),
          ),
        );
        expect(tester.takeException(), isNull);
        expect(
          tester.getSize(find.byKey(const ValueKey<String>('child'))),
          const Size(80, 20),
        );
      });

      for (final MarkdownImagePolicy policy in <MarkdownImagePolicy>[
        MarkdownImagePolicy.block,
        MarkdownImagePolicy.ask,
      ]) {
        testWidgets('a refused percent image draws an unsized placeholder '
            'under $policy', (WidgetTester tester) async {
          // Mutation: the drawing path sizes its refusal placeholders.
          await _pump(
            tester,
            _View.scrollable,
            '<p><img src="https://example.org/a.png" width="50%" '
            'alt="refused"></p>',
            options: htmlData,
            delegates: MarkdownBuilderDelegates(imagePolicy: policy),
          );
          expect(find.text('refused', skipOffstage: false), findsOneWidget);
          expect(percentWrappers(), findsNothing);
        });
      }

      testWidgets('without resolveHtml a sized builder image is not sized', (
        WidgetTester tester,
      ) async {
        // Mutation: the helper reads node.width as a percentage when
        // widthText is null.
        int calls = 0;
        await _pump(
          tester,
          _View.scrollable,
          '<p><img src="$png" width="50%" alt="x"></p>\n\n'
          '<p><img src="$png" width="40" alt="y"></p>\n',
          options: const MarkdownOptions(
            urlPolicy: MarkdownUrlPolicy.strict(allowSafeImageDataUrls: true),
          ),
          delegates: MarkdownBuilderDelegates(
            imageRequestBuilder: (BuildContext c, MarkdownImageRequest r) {
              calls++;
              expect(r.node.widthText, isNull);
              return sizeMarkdownImage(
                r.node,
                Image.memory(pngBytes, fit: BoxFit.contain),
              );
            },
          ),
        );
        expect(calls, 2);
        expect(percentWrappers(), findsNothing);
      });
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
