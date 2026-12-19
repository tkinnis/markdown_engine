import 'dart:convert';
import 'dart:io';
import 'dart:ui' show Tristate;

import 'package:flutter/foundation.dart' show defaultTargetPlatform;
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:markdown_engine_flutter/markdown_engine_flutter.dart';
import 'package:markdown_engine_flutter/src/built_in_math.dart'
    show resolveMathLinkTapCallback;
import 'package:markdown_engine_flutter/src/delegates.dart'
    show bindDocumentImagePolicy, hasConsumerNodeBuilders;
import 'package:markdown_engine_flutter/src/fast_text.dart'
    show FastMarkdownText, RenderHorizontalOverflowBox;
import 'package:markdown_engine_flutter/src/image_sizing.dart'
    show MarkdownPercentSizedImage, RenderPercentSizedImage;
import 'package:markdown_engine_flutter/src/inline_renderer.dart'
    show
        buildMarkdownImageWidget,
        debugLinkTextBuilds,
        debugResetLinkTextBuilds;
import 'package:markdown_engine_flutter/src/streaming_canvas.dart'
    show canUseStreamingCanvasDelegates;
import 'package:markdown_engine_flutter/src/table_span_layout.dart'
    show MarkdownTable, RenderMarkdownTable;
import 'package:tex_math_flutter/tex_math_flutter.dart' show TexMath;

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

/// A 1 by 1 PNG as a data URL, drawn under [_dataImages].
const String _png =
    'data:image/png;base64,iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADU'
    'lEQVR42mNkYPhfDwAChwGA60e6kgAAAABJRU5ErkJggg==';

/// The options under which [_png] is drawn.
const MarkdownOptions _dataImages = MarkdownOptions(
  urlPolicy: MarkdownUrlPolicy.strict(allowSafeImageDataUrls: true),
);

/// Pumps [source] through one of the three render roots.
Future<void> _pump(
  WidgetTester tester,
  _View view,
  String source, {
  MarkdownOptions options = const MarkdownOptions(),
  MarkdownBuilderDelegates delegates = const MarkdownBuilderDelegates(),
  double width = 400,
  TextDirection direction = TextDirection.ltr,
  bool selectable = false,
  Widget Function(Widget view)? wrap,
}) async {
  Widget body;
  switch (view) {
    case _View.scrollable:
      body = MarkdownView(
        source,
        options: options,
        delegates: delegates,
        selectable: selectable,
      );
    case _View.sliver:
      final Widget scroll = CustomScrollView(
        slivers: <Widget>[
          SliverMarkdownDocument(
            document: const MarkdownEngine().parse(source, options: options),
            delegates: delegates,
            remoteImagesApproved: delegates.remoteImagesApproved,
          ),
        ],
      );
      body = selectable ? SelectionArea(child: scroll) : scroll;
    case _View.streaming:
      final StreamingMarkdownController stream = StreamingMarkdownController(
        options: options,
      );
      addTearDown(stream.dispose);
      body = MarkdownView.streaming(
        controller: stream,
        delegates: delegates,
        selectable: selectable,
      );
      await tester.pumpWidget(
        _host(wrap?.call(body) ?? body, width, direction),
      );
      stream.append(source);
      stream.finish();
      await tester.pumpAndSettle();
      return;
  }
  await tester.pumpWidget(_host(wrap?.call(body) ?? body, width, direction));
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
  if (textFinder.evaluate().isEmpty) {
    // A paragraph holding a live text link is drawn with its text-run
    // controls, as a rich paragraph.
    final RenderParagraph paragraph = tester.allRenderObjects
        .whereType<RenderParagraph>()
        .firstWhere(
          (RenderParagraph p) => p.text
              .toPlainText(includeSemanticsLabels: false)
              .contains(target),
        );
    final int idx = paragraph.text
        .toPlainText(includeSemanticsLabels: false)
        .indexOf(target);
    final List<TextBox> boxes = paragraph.getBoxesForSelection(
      TextSelection(baseOffset: idx, extentOffset: idx + target.length),
    );
    expect(boxes, isNotEmpty);
    await tester.tapAt(paragraph.localToGlobal(boxes.first.toRect().center));
    await tester.pumpAndSettle();
    return;
  }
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

/// The nodes a screen reader meets, in its order. A merged descendant (a
/// consumer `Image(semanticLabel:)` inside a link, say) still exists in the
/// tree but is part of the node it merges into, so it is not met on its own.
List<SemanticsNode> _spokenNodes(WidgetTester tester) =>
    tester.semantics.simulatedAccessibilityTraversal().toList();

/// The one spoken node whose label contains [text].
SemanticsNode _spokenWith(WidgetTester tester, String text) {
  final List<SemanticsNode> matches = <SemanticsNode>[
    for (final SemanticsNode node in _spokenNodes(tester))
      if (node.getSemanticsData().label.contains(text)) node,
  ];
  expect(matches, hasLength(1), reason: 'spoken nodes holding "$text"');
  return matches.single;
}

/// The one spoken node whose label is [text].
SemanticsNode _spokenLabelled(WidgetTester tester, String text) => _spokenNodes(
  tester,
).singleWhere((SemanticsNode node) => node.getSemanticsData().label == text);

/// The spoken nodes carrying the link flag.
List<SemanticsNode> _spokenLinks(WidgetTester tester) => <SemanticsNode>[
  for (final SemanticsNode node in _spokenNodes(tester))
    if (node.getSemanticsData().flagsCollection.isLink) node,
];

Iterable<SemanticsNode> _ancestorsOf(SemanticsNode node) sync* {
  for (SemanticsNode? p = node.parent; p != null; p = p.parent) {
    yield p;
  }
}

/// The spoken nodes of inline widgets inside a link node: the nodes of a
/// paragraph's placeholders with a link node above them.
List<SemanticsNode> _widgetsInLinks(WidgetTester tester) => <SemanticsNode>[
  for (final SemanticsNode node in _spokenNodes(tester))
    if ((node.tags ?? const <SemanticsTag>{}).any(
          (SemanticsTag t) => t is PlaceholderSpanIndexSemanticsTag,
        ) &&
        _ancestorsOf(
          node,
        ).any((SemanticsNode a) => a.getSemanticsData().flagsCollection.isLink))
      node,
];

/// Performs [action] on [node] as a screen reader does.
void _activate(
  SemanticsNode node, [
  SemanticsAction action = SemanticsAction.tap,
]) => node.owner!.performAction(node.id, action);

bool _focusedFlag(SemanticsNode node) =>
    node.getSemanticsData().flagsCollection.isFocused == Tristate.isTrue;

/// What a node offers keyboard focus: focusable, focused, the focus action.
(bool, bool, bool) _focusOffer(SemanticsNode node) {
  final SemanticsData data = node.getSemanticsData();
  return (
    data.flagsCollection.isFocused != Tristate.none,
    data.flagsCollection.isFocused == Tristate.isTrue,
    data.hasAction(SemanticsAction.focus),
  );
}

RawImage _rawImage(WidgetTester tester) =>
    tester.widget<RawImage>(find.byType(RawImage, skipOffstage: false));

/// Decodes every image on screen through its own provider, then pumps.
Future<void> _decodeImages(WidgetTester tester) async {
  final Finder images = find.byType(Image, skipOffstage: false);
  final List<(ImageProvider, BuildContext)> pending =
      <(ImageProvider, BuildContext)>[
        for (final Element e in images.evaluate())
          ((e.widget as Image).image, e),
      ];
  await tester.runAsync(() async {
    for (final (ImageProvider provider, BuildContext context) in pending) {
      await precacheImage(
        provider,
        context,
        onError: (Object _, StackTrace? _) {},
      );
    }
  });
  await tester.pumpAndSettle();
}

/// Starts a test with no decoded image cached, so the first frame of a data
/// image is still loading.
void _clearImageCache() {
  imageCache
    ..clear()
    ..clearLiveImages();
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

    // T6. Mutations: (a) drop the finally restore of _enclosingLink, so the
    // trailing image gets the link destination; (b) set _enclosingLink for
    // refused links too.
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
    const MarkdownOptions htmlData = MarkdownOptions(
      resolveHtml: true,
      urlPolicy: MarkdownUrlPolicy.strict(allowSafeImageDataUrls: true),
    );
    String expected(String name) =>
        File('${_resolveRepoRoot()}/corpus/github/expected/$name.html')
            .readAsStringSync();

    // The image boxes that size by a percentage. Every engine image and
    // placeholder sits in an image box; one with no fraction lays its child
    // out as it is.
    Finder percentWrappers() => find.byWidgetPredicate(
      (Widget w) => w is MarkdownPercentSizedImage && w.fraction != null,
      skipOffstage: false,
    );

    Future<Size> imageSize(WidgetTester tester) async =>
        tester.getSize(find.byType(Image, skipOffstage: false));

    // T7. Mutations: (a) ignore widthText; (b) treat '50%' as 50 px; (c)
    // fraction without the clamp; (d) give every image box a fraction;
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
              .replaceAll('https://example.org/banner.png', _png),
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
            '- <img src="$_png" width="50%" alt="l">\n\n'
            '> <img src="$_png" width="50%" alt="q">\n',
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
          '<img src="$_png" width="$text" alt="x">',
          options: htmlData,
        );
        if (width == null) {
          expect(percentWrappers(), findsNothing);
        } else {
          expect((await imageSize(tester)).width, width);
        }
      });
    }

    testWidgets(
      'a numeric width sizes through the image box without Image.width',
      (WidgetTester tester) async {
        await _pump(
          tester,
          _View.scrollable,
          '<img src="$_png" width="240" alt="x">',
          options: htmlData,
        );
        expect(percentWrappers(), findsNothing);
        final Image img = tester.widget<Image>(
          find.byType(Image, skipOffstage: false),
        );
        expect(img.width, isNull);
        expect(img.height, isNull);
        expect(img.fit, BoxFit.contain);
        final MarkdownPercentSizedImage box = tester
            .widget<MarkdownPercentSizedImage>(
              find.byType(MarkdownPercentSizedImage, skipOffstage: false),
            );
        expect(box.fraction, isNull);
        expect(box.pixelWidth, 240.0);
        expect((await imageSize(tester)).width, 240.0);
      },
    );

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
                  node: ImageNode(destination: _png, alt: '', widthText: text),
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
          final MarkdownPercentSizedImage box =
              drawn as MarkdownPercentSizedImage;
          expect(box.fraction, isNull);
          expect(box.maxHeight, isNull);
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
        '<img src="$_png" width="50%" height="60" alt="x">',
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
      // Under Center (800 px wide), IntrinsicHeight queries
      // getMaxIntrinsicHeight(800) = 800 * 0.5 * (20 / 80) = 100 while
      // IntrinsicWidth queries getMaxIntrinsicWidth(100) = 80.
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
        const Size(80, 100),
      );
      // Under an unbounded IntrinsicHeight alone, getMaxIntrinsicHeight(inf)
      // has no bounded container width and keeps the natural 80 x 20 size.
      await tester.pumpWidget(
        const Directionality(
          textDirection: TextDirection.ltr,
          child: UnconstrainedBox(
            child: IntrinsicHeight(
              child: MarkdownPercentSizedImage(
                fraction: 0.5,
                child: SizedBox(width: 80, height: 20),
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
      // Under an unbounded IntrinsicWidth alone, getMaxIntrinsicWidth(inf) is
      // 80 and tightening width to 80 keeps the natural 80 x 20 size.
      await tester.pumpWidget(
        const Directionality(
          textDirection: TextDirection.ltr,
          child: UnconstrainedBox(
            child: IntrinsicWidth(
              child: MarkdownPercentSizedImage(
                fraction: 0.5,
                child: SizedBox(width: 80, height: 20),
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
      // Under UnconstrainedBox -> IntrinsicHeight -> IntrinsicWidth,
      // IntrinsicWidth resolves !width.isFinite via getMaxIntrinsicWidth(inf)
      // = 80 before querying getMaxIntrinsicHeight(80) = 80 * 0.5 * (20 / 80)
      // = 10.
      await tester.pumpWidget(
        const Directionality(
          textDirection: TextDirection.ltr,
          child: UnconstrainedBox(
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
        const Size(80, 10),
      );
    });

    for (final _View view in _View.values) {
      testWidgets('a percent image in a table cell does not throw in $view', (
        WidgetTester tester,
      ) async {
        await _pump(
          tester,
          view,
          '| a | b |\n| - | - |\n| <img src="$_png" width="50%" alt="x"> | text |\n',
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
            '<p><img src="$_png" width="100" height="10" '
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
            .replaceAll('https://example.org/avatar.png', _png),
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
        '  <source media="(prefers-color-scheme: dark)" srcset="$_png">\n'
        '  <img src="$_png" width="100" height="10" align="right" alt="x">\n'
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
        '<p align="center"><img src="$_png" width="100" height="10" align="right" alt="x"></p>',
        options: htmlData,
      );
      expect(
        tester.getTopRight(find.byType(Image, skipOffstage: false)).dx,
        400,
      );
      await _pump(
        tester,
        _View.scrollable,
        '<p align="center"><img src="$_png" width="100" height="10" alt="x"></p>',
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
        '<p><img src="$_png" align="right" alt="x"></p>',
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
        '<p><img src="$_png" width="50%" align="right" alt="x"></p>',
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
            '<p><img src="$_png" width="50%" align="right" alt="x"></p>\n';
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
      final Uint8List pngBytes = base64Decode(_png.split(',').last);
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

      test('a node without a percentage width returns the box with no '
          'fraction and keeps pixel sizing around the child', () {
        // Mutations: a default fraction of 1.0; dropping maxHeight or
        // pixelWidth on non-percentage nodes; returning the child itself.
        const SizedBox child = SizedBox();
        const List<(String?, double?)> cases = <(String?, double?)>[
          (null, null),
          ('240', 240.0),
          ('240px', 240.0),
          ('0%', null),
          ('+50%', null),
          ('50', 50.0),
          ('abc%', null),
        ];
        for (final (String? text, double? expectedWidth) in cases) {
          final Widget sized = sizeMarkdownImage(
            node(widthText: text, height: 60),
            child,
          );
          expect(sized, isA<MarkdownPercentSizedImage>(), reason: '$text');
          final MarkdownPercentSizedImage box =
              sized as MarkdownPercentSizedImage;
          expect(box.fraction, isNull, reason: '$text');
          expect(box.pixelWidth, expectedWidth, reason: '$text');
          expect(box.maxHeight, 60.0, reason: '$text');
          expect(box.child, same(child), reason: '$text');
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
          expect(
            (sizedChild as MarkdownPercentSizedImage).fraction,
            fraction,
            reason: '$text',
          );
        }
      });

      testWidgets('the helper builds the box the drawing path builds', (
        WidgetTester tester,
      ) async {
        // Mutations: the helper builds its own box without the cap; the
        // drawing path takes its cap from anything but node.height.
        final List<ImageNode> nodes = <ImageNode>[
          ImageNode(destination: _png, alt: '', widthText: '50%', height: 60),
          ImageNode(destination: _png, alt: '', widthText: '50%'),
          ImageNode(destination: _png, alt: '', widthText: '150%', height: 60),
          ImageNode(
            destination: _png,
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
          expect(helper.pixelWidth, engine.pixelWidth, reason: '$i');
          expect(helper.maxHeight, engine.maxHeight, reason: '$i');
          expect(helper.usesFillForm, engine.usesFillForm, reason: '$i');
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
              .replaceAll('https://example.org/banner.png', _png);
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
                  '<p><img src="$_png" width="50%" align="right" alt="x"></p>',
                  TextDirection.ltr,
                  (200, 200),
                ),
                (
                  '<p><img src="$_png" width="50%" align="right" alt="x"></p>',
                  TextDirection.rtl,
                  (200, 200),
                ),
                (
                  '<p align="center"><img src="$_png" width="50%" alt="x"></p>',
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
            '- <img src="$_png" width="50%" alt="l">\n\n'
                '> <img src="$_png" width="50%" alt="q">\n',
            'text <img src="$_png" width="50%" alt="t"> text\n',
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
            '| <img src="$_png" width="50%" alt="x"> | text |\n',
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
                'srcset="$_png">\n'
                '  <img src="$_png" width="50%" alt="x">\n'
                '</picture>\n',
            'Logo: <picture><source media="(prefers-color-scheme: dark)" '
                'srcset="$_png"><img src="$_png" width="50%" alt="x"></picture> '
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
          // Mutations: passing node.width or node.height directly to the drawn
          // Image; ignoring maxHeight on the image box.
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
        // Mutation: passing node.width or node.height directly to Image.memory.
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
        // Under an unbounded IntrinsicHeight or IntrinsicWidth parent, the
        // percentage share has no bounded container width and keeps the
        // natural 80 x 20 size.
        await tester.pumpWidget(
          Directionality(
            textDirection: TextDirection.ltr,
            child: UnconstrainedBox(
              child: IntrinsicHeight(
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
        );
        expect(tester.takeException(), isNull);
        expect(
          tester.getSize(find.byKey(const ValueKey<String>('child'))),
          const Size(80, 20),
        );
        await tester.pumpWidget(
          Directionality(
            textDirection: TextDirection.ltr,
            child: UnconstrainedBox(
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
        );
        expect(tester.takeException(), isNull);
        expect(
          tester.getSize(find.byKey(const ValueKey<String>('child'))),
          const Size(80, 20),
        );
        // Under UnconstrainedBox -> IntrinsicHeight -> IntrinsicWidth,
        // IntrinsicWidth resolves !width.isFinite via getMaxIntrinsicWidth(inf)
        // = 80 before querying getMaxIntrinsicHeight(80) = 80 * 0.5 * (20 / 80)
        // = 10.
        await tester.pumpWidget(
          Directionality(
            textDirection: TextDirection.ltr,
            child: UnconstrainedBox(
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
          const Size(80, 10),
        );
        // Under Center (800 px wide), IntrinsicHeight queries
        // getMaxIntrinsicHeight(800) = 800 * 0.5 * (20 / 80) = 100 while
        // IntrinsicWidth queries getMaxIntrinsicWidth(100) = 80.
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
          const Size(80, 100),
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
          '<p><img src="$_png" width="50%" alt="x"></p>\n\n'
          '<p><img src="$_png" width="40" alt="y"></p>\n',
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

  group('images in a narrow column', () {
    // Raw imageBuilder output keeps its own min-content width: the engine
    // places it by the paragraph and does not size it. Mutation: wrap the
    // builder's output in percentSizedImage(null, node, output) -> a
    // RenderPercentSizedImage sits above the builder's box and the
    // paragraph's min intrinsic width is 0.
    testWidgets('raw builder output keeps its min-content width', (
      WidgetTester tester,
    ) async {
      const ValueKey<String> key = ValueKey<String>('builder');
      await _pump(
        tester,
        _View.scrollable,
        '![x](a.png)\n',
        delegates: MarkdownBuilderDelegates(
          imageBuilder: (BuildContext c, ImageNode n) =>
              const SizedBox(key: key, width: 300, height: 20),
        ),
      );
      final RenderBox builderBox = tester.renderObject<RenderBox>(
        find.byKey(key, skipOffstage: false),
      );
      RenderObject? above = builderBox.parent;
      while (above != null && above is! RenderPositionedBox) {
        expect(above, isNot(isA<RenderPercentSizedImage>()));
        above = above.parent;
      }
      expect(above, isA<RenderPositionedBox>());
      expect((above! as RenderBox).getMinIntrinsicWidth(double.infinity), 300);
    });

    // A builder child sized through sizeMarkdownImage reports no min-content
    // width and clamps pixel widths to 2000, so a table column shrinks it.
    // Mutation: sizeMarkdownImage returns its child unchanged when there is no
    // fraction, or skips the 2000 clamp -> max intrinsic width diverges or the
    // box reports a non-zero min intrinsic width.
    testWidgets('a sized builder image reports no min-content width', (
      WidgetTester tester,
    ) async {
      final Uint8List bytes = base64Decode(_png.split(',').last);
      Widget? returned;
      await _pump(
        tester,
        _View.scrollable,
        '<img src="a.png" width="2400" height="1600" alt="x">\n',
        options: _html,
        width: 900,
        delegates: MarkdownBuilderDelegates(
          imageRequestBuilder: (BuildContext c, MarkdownImageRequest r) =>
              returned = sizeMarkdownImage(
                r.node,
                Image.memory(bytes, fit: markdownImageFit(r.node)),
              ),
        ),
      );
      expect(tester.takeException(), isNull);
      final RenderBox box = tester.renderObject<RenderBox>(
        find.byWidget(returned!, skipOffstage: false),
      );
      expect(box.getMinIntrinsicWidth(double.infinity), 0);
      expect(box.getMaxIntrinsicWidth(double.infinity), 2000);
      expect(box.size.width, lessThanOrEqualTo(900));
    });

    // Every card the engine draws in place of an image goes through the
    // image box: it reports no min-content width and lays out at a narrow
    // column's width without overflowing. Mutations: return any of the
    // refusal cards or the local-image card outside percentSizedImage ->
    // that card's box reports its longest word as its min intrinsic width;
    // return the remote image outside it -> the failed image's card does.
    testWidgets('image placeholder cards report no min-content width', (
      WidgetTester tester,
    ) async {
      for (final (String destination, MarkdownImagePolicy policy, String title)
          in <(String, MarkdownImagePolicy, String)>[
            (
              'https://x.test/a-long-remote-image-name.png',
              MarkdownImagePolicy.load,
              'Image unavailable',
            ),
            ('javascript:alert(1)', MarkdownImagePolicy.load, 'Image blocked'),
            (
              'https://x.test/a-long-remote-image-name.png',
              MarkdownImagePolicy.block,
              'Remote image blocked',
            ),
            (
              'https://x.test/a-long-remote-image-name.png',
              MarkdownImagePolicy.ask,
              'Remote image',
            ),
            (
              'images/a-long-local-image-name.png',
              MarkdownImagePolicy.load,
              'Local image',
            ),
          ]) {
        late Widget drawn;
        await tester.pumpWidget(
          MaterialApp(
            home: Builder(
              builder: (BuildContext context) {
                drawn = buildMarkdownImageWidget(
                  context: context,
                  node: ImageNode(destination: destination, alt: ''),
                  theme: MarkdownTheme.of(context),
                  delegates: MarkdownBuilderDelegates(imagePolicy: policy),
                  urlPolicy: const MarkdownUrlPolicy(),
                  remoteImagesApproved: false,
                );
                return Align(
                  alignment: Alignment.topLeft,
                  child: SizedBox(width: 120, child: drawn),
                );
              },
            ),
          ),
        );
        await _decodeImages(tester);
        expect(find.text(title), findsOneWidget, reason: destination);
        expect(tester.takeException(), isNull, reason: title);
        final RenderBox box = tester.renderObject<RenderBox>(
          find.byWidget(drawn),
        );
        expect(box.size.width, 120, reason: title);
        expect(box.getMinIntrinsicWidth(double.infinity), 0, reason: title);
      }
    });

    // Mutation: wrap raw imageBuilder output in percentSizedImage -> the
    // builder's SizedBox(width: 300) shrinks below 300 px and the table stops
    // overflowing at 240 px.
    testWidgets(
      'raw imageBuilder output keeps its 300 px width inside a squeezed table and overflows',
      (WidgetTester tester) async {
        const ValueKey<String> key = ValueKey<String>('table-builder-img');
        await _pump(
          tester,
          _View.scrollable,
          '| A | B |\n| - | - |\n| ![x](a.png) | text |\n',
          width: 240,
          delegates: MarkdownBuilderDelegates(
            imageBuilder: (BuildContext c, ImageNode n) =>
                const SizedBox(key: key, width: 300, height: 20),
          ),
        );
        expect(tester.takeException(), isNull);
        final RenderHorizontalOverflowBox tableBox = tester
            .renderObject<RenderHorizontalOverflowBox>(
              find.byType(MarkdownHorizontalOverflowBox),
            );
        expect(tableBox.debugIsOverflowing, isTrue);
        expect(tableBox.debugMaxScrollOffset, greaterThan(0.0));
        expect(
          tester.getSize(find.byKey(key, skipOffstage: false)).width,
          closeTo(300.0, 1e-6),
        );
      },
    );

    // Mutation: sizeMarkdownImage returns its child unchanged when there is no
    // percentage, or reports non-zero min intrinsic width -> the 2400x1600
    // image does not shrink to the 900 px single-column table.
    testWidgets(
      'sizeMarkdownImage inside imageRequestBuilder shrinks a wide image to a 900 px single-column table',
      (WidgetTester tester) async {
        tester.view.devicePixelRatio = 1.0;
        tester.view.physicalSize = const Size(1000.0, 800.0);
        addTearDown(tester.view.reset);

        final Uint8List bytes = base64Decode(_png.split(',').last);
        Widget? returned;
        await _pump(
          tester,
          _View.scrollable,
          '| H |\n| - |\n| <img src="a.png" width="2400" height="1600" alt="x"> |\n',
          options: _html,
          width: 900,
          delegates: MarkdownBuilderDelegates(
            imageRequestBuilder: (BuildContext c, MarkdownImageRequest r) =>
                returned = sizeMarkdownImage(
                  r.node,
                  Image.memory(bytes, fit: markdownImageFit(r.node)),
                ),
          ),
        );
        await _decodeImages(tester);
        expect(tester.takeException(), isNull);

        final RenderHorizontalOverflowBox tableBox = tester
            .renderObject<RenderHorizontalOverflowBox>(
              find.byType(MarkdownHorizontalOverflowBox),
            );
        final RenderMarkdownTable table = tester
            .renderObject<RenderMarkdownTable>(find.byType(MarkdownTable));
        final RenderBox imageBox = tester.renderObject<RenderBox>(
          find.byWidget(returned!, skipOffstage: false),
        );

        expect(tableBox.debugIsOverflowing, isFalse);
        expect(tableBox.debugMaxScrollOffset, 0.0);
        expect(table.size.width, closeTo(900.0, 1e-6));
        expect(imageBox.getMinIntrinsicWidth(double.infinity), 0.0);
        expect(imageBox.getMaxIntrinsicWidth(double.infinity), 2000.0);
        expect(imageBox.size.width, lessThanOrEqualTo(900.0));
      },
    );

    // Mutation: return placeholder cards outside percentSizedImage -> card
    // reports its longest word as min intrinsic width and overflows the 120 px
    // table.
    testWidgets(
      'failed remote and refused local images without pixel width lay out in a 120 px single-column table without overflowing',
      (WidgetTester tester) async {
        for (final (String destination, String title)
            in const <(String, String)>[
              (
                'https://x.test/a-long-remote-image-name.png',
                'Image unavailable',
              ),
              ('images/a-long-local-image-name.png', 'Local image'),
            ]) {
          await _pump(
            tester,
            _View.scrollable,
            '| H |\n| - |\n| ![]($destination) |\n',
            width: 120,
            delegates: const MarkdownBuilderDelegates(
              imagePolicy: MarkdownImagePolicy.load,
            ),
          );
          await _decodeImages(tester);
          expect(tester.takeException(), isNull, reason: title);
          expect(find.text(title), findsOneWidget, reason: title);

          final RenderHorizontalOverflowBox tableBox = tester
              .renderObject<RenderHorizontalOverflowBox>(
                find.byType(MarkdownHorizontalOverflowBox),
              );
          final RenderMarkdownTable table = tester
              .renderObject<RenderMarkdownTable>(find.byType(MarkdownTable));

          expect(tableBox.debugIsOverflowing, isFalse, reason: title);
          expect(tableBox.debugMaxScrollOffset, 0.0, reason: title);
          expect(table.size.width, closeTo(120.0, 1e-6), reason: title);
        }
      },
    );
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

  group('a link around an inline widget', () {
    const String u = 'https://example.com/x';
    const String remote = 'https://x.test/a.png';
    const String corrupt = 'data:image/png;base64,AAAAAAAAAAAA';
    const MarkdownOptions htmlData = MarkdownOptions(
      resolveHtml: true,
      urlPolicy: MarkdownUrlPolicy.strict(allowSafeImageDataUrls: true),
    );

    /// Pumps [source] and decodes its data images, so a test reads the
    /// image drawn whatever an earlier test left in the image cache.
    Future<void> pump(
      WidgetTester tester,
      _View view,
      String source, {
      MarkdownOptions options = const MarkdownOptions(),
      MarkdownBuilderDelegates delegates = const MarkdownBuilderDelegates(),
      bool selectable = false,
      Widget Function(Widget view)? wrap,
    }) async {
      await _pump(
        tester,
        view,
        source,
        options: options,
        delegates: delegates,
        selectable: selectable,
        wrap: wrap,
      );
      if (source.contains('data:image')) {
        await _decodeImages(tester);
      }
    }

    MarkdownBuilderDelegates recording(
      List<(String, String?)> taps, {
      MarkdownImagePolicy imagePolicy = MarkdownImagePolicy.load,
      VoidCallback? onLoadRemoteImages,
      MarkdownImageRequestBuilder? imageRequestBuilder,
      MarkdownImageBuilder? imageBuilder,
      MarkdownLinkFilter? linkFilter,
      bool enableBuiltInMath = true,
    }) => MarkdownBuilderDelegates(
      onTapLink: (String d, String? t) => taps.add((d, t)),
      imagePolicy: imagePolicy,
      onLoadRemoteImages: onLoadRemoteImages,
      imageRequestBuilder: imageRequestBuilder,
      imageBuilder: imageBuilder,
      linkFilter: linkFilter,
      enableBuiltInMath: enableBuiltInMath,
    );

    // T1. Mutations: (b) the linked engine Image keeps
    // semanticLabel: alt and its own semantics (isImage joins the node);
    // (c) the frame builder returns the bare child while the frame is null
    // (the loading assertion loses its name). The loading assertion reads an
    // image with a declared size: an image with none is laid out empty until
    // it decodes, and an empty node is no node a screen reader meets.
    for (final _View view in _View.values) {
      for (final bool selectable in <bool>[false, true]) {
        testWidgets('an engine image is one link node named by its alt in '
            '$view, selectable: $selectable', (WidgetTester tester) async {
          final List<(String, String?)> taps = <(String, String?)>[];
          void expectOneLinkNode(String phase) {
            final SemanticsNode node = _spokenWith(tester, 'logo');
            final SemanticsData data = node.getSemanticsData();
            expect(data.label, 'logo', reason: phase);
            expect(
              node,
              isSemantics(
                isLink: true,
                isImage: false,
                hasTapAction: true,
                isFocusable: true,
              ),
              reason: phase,
            );
            expect(data.linkUrl, Uri.parse(u), reason: phase);
            expect(
              <SemanticsNode>[
                for (final SemanticsNode s in _spokenNodes(tester))
                  if (_ancestorsOf(s).contains(node)) s,
              ],
              isEmpty,
              reason: phase,
            );
          }

          _clearImageCache();
          await _pump(
            tester,
            view,
            '<a href="$u" title="Docs"><img src="$_png" alt="logo" '
            'width="20" height="20"></a>',
            options: htmlData,
            delegates: recording(taps),
            selectable: selectable,
          );
          expect(_rawImage(tester).image, isNull);
          expectOneLinkNode('loading');
          await _decodeImages(tester);
          expect(_rawImage(tester).image, isNotNull);
          expectOneLinkNode('decoded');

          await pump(
            tester,
            view,
            '[![logo]($_png)]($u "Docs")',
            options: _dataImages,
            delegates: recording(taps),
            selectable: selectable,
          );
          expect(_rawImage(tester).image, isNotNull);
          expectOneLinkNode('decoded Markdown');
          expect(taps, isEmpty);
        });
      }

      // T2. Mutation: _RenderLinkSemantics drops onTap.
      testWidgets('activating the link node follows the link in $view', (
        WidgetTester tester,
      ) async {
        final List<(String, String?)> taps = <(String, String?)>[];
        await pump(
          tester,
          view,
          '[![logo]($_png)]($u "Docs")',
          options: _dataImages,
          delegates: recording(taps),
        );
        _activate(_spokenWith(tester, 'logo'));
        await tester.pump();
        expect(taps, <(String, String?)>[(u, 'Docs')]);
      });

      // T3. Mutations: includeFocusSemantics: false in merged mode (the node
      // is not focused); drop the Space shortcut (Space reaches the host's
      // own binding); drop the ActivateIntent action. The host binds Space
      // to nothing, so the app's default Space binding cannot stand in for
      // the link's own.
      testWidgets('Tab focuses the link node, and Enter and Space follow it '
          'in $view', (WidgetTester tester) async {
        final List<(String, String?)> taps = <(String, String?)>[];
        await pump(
          tester,
          view,
          '[![logo]($_png)]($u "Docs")',
          options: _dataImages,
          delegates: recording(taps),
          wrap: (Widget view) => Shortcuts(
            shortcuts: const <ShortcutActivator, Intent>{
              SingleActivator(LogicalKeyboardKey.space):
                  DoNothingAndStopPropagationIntent(),
            },
            child: view,
          ),
        );
        expect(_focusedFlag(_spokenWith(tester, 'logo')), isFalse);
        await tester.sendKeyEvent(LogicalKeyboardKey.tab);
        await tester.pump();
        expect(_focusedFlag(_spokenWith(tester, 'logo')), isTrue);
        await tester.sendKeyEvent(LogicalKeyboardKey.enter);
        await tester.pump();
        expect(taps, <(String, String?)>[(u, 'Docs')]);
        await tester.sendKeyEvent(LogicalKeyboardKey.space);
        await tester.pump();
        expect(taps, <(String, String?)>[(u, 'Docs'), (u, 'Docs')]);
      });

      // T4. Mutations: remove the GestureDetector; FocusableActionDetector
      // mouseCursor: MouseCursor.defer.
      testWidgets('a pointer tap follows the link and hovering shows the '
          'click cursor in $view', (WidgetTester tester) async {
        final List<(String, String?)> taps = <(String, String?)>[];
        await pump(
          tester,
          view,
          '[![logo]($_png)]($u "Docs")',
          options: _dataImages,
          delegates: recording(taps),
        );
        await tester.tapAt(tester.getCenter(find.byType(Image)));
        await tester.pump();
        expect(taps, <(String, String?)>[(u, 'Docs')]);
        final TestGesture mouse = await tester.createGesture(
          kind: PointerDeviceKind.mouse,
          pointer: 1,
        );
        await mouse.addPointer(location: tester.getCenter(find.byType(Image)));
        addTearDown(mouse.removePointer);
        await tester.pump();
        expect(
          RendererBinding.instance.mouseTracker.debugDeviceActiveCursor(1),
          SystemMouseCursors.click,
        );
      });

      // T5. Mutations: drop each step of _linkedImageName (its fixture
      // fails); swap the two title steps (the first fixture fails); label
      // the whole Image instead of its frame (the decode error's name gains
      // the fallback); apply the fallback to builder output (the 'custom'
      // fixture fails); drop the FootnoteRefNode case of _writeLinkText (the
      // footnote's number joins the name).
      testWidgets('an empty alt names the link by the link text, the image '
          'title, the link title, then the destination in $view', (
        WidgetTester tester,
      ) async {
        final List<(String, String?)> taps = <(String, String?)>[];
        for (final (String source, String name) row in <(String, String)>[
          ('[![]($_png "Image title")]($u "Link title")', 'Image title'),
          ('[![]($_png)]($u "Link title")', 'Link title'),
          ('[![]($_png)](docs/start.md)', 'docs/start.md'),
        ]) {
          await pump(
            tester,
            view,
            row.$1,
            options: _dataImages,
            delegates: recording(taps),
          );
          final SemanticsNode node = _spokenLinks(tester).single;
          expect(node.getSemanticsData().label, row.$2, reason: row.$1);
          expect(node, isSemantics(isImage: false), reason: row.$1);
        }

        await pump(
          tester,
          view,
          '[![]($corrupt)](docs/start.md)',
          options: _dataImages,
          delegates: recording(taps),
        );
        await _decodeImages(tester);
        expect(find.text('Invalid image data'), findsOneWidget);
        expect(
          _spokenLinks(tester).single.getSemanticsData().label,
          'Invalid image data',
        );

        // An empty-alt image in a link that has words is decorative: it
        // adds no node of its own, so the link is read once, by its words,
        // and a footnote reference in the link is a node of its own that
        // names nothing. An image with an alt keeps its own node, named by
        // its alt.
        //
        // Mutations that must fail this block: label the frame of every
        // linked image (the empty-alt image is a node named 'Docs'); give a
        // link node children for any placeholder in it, node or none (its
        // words are a second node named 'Docs').
        for (final String source in <String>[
          '[Docs ![]($_png "Image title")]($u "Link title")',
          '[Docs[^1] ![]($_png)]($u)\n\n[^1]: note\n',
          '<a href="$u">Docs <img src="$_png" alt=""></a>',
        ]) {
          await pump(
            tester,
            view,
            source,
            options: htmlData,
            delegates: recording(taps),
          );
          expect(_rawImage(tester), isNotNull, reason: source);
          expect(_widgetsInLinks(tester), isEmpty, reason: source);
          final List<SemanticsNode> named = <SemanticsNode>[
            for (final SemanticsNode node in _spokenNodes(tester))
              if (node.getSemanticsData().label.contains('Docs')) node,
          ];
          expect(named, hasLength(1), reason: source);
          expect(
            named.single.getSemanticsData().label.trim(),
            'Docs',
            reason: source,
          );
          expect(named.single, isSemantics(isLink: true), reason: source);
        }
        await pump(
          tester,
          view,
          '[Docs ![logo]($_png)]($u)',
          options: htmlData,
          delegates: recording(taps),
        );
        expect(_widgetsInLinks(tester).single.getSemanticsData().label, 'logo');

        await pump(
          tester,
          view,
          '[![]($_png)]($u "Link title")',
          options: _dataImages,
          delegates: recording(
            taps,
            imageRequestBuilder: (BuildContext c, MarkdownImageRequest r) =>
                Semantics(
                  label: 'custom',
                  child: SizedBox(width: 20, height: 20),
                ),
          ),
        );
        expect(_spokenLinks(tester).single.getSemanticsData().label, 'custom');
      });

      // T5a. Mutation: build the link's text on each read of
      // `_EnclosingLink.text` (a getter in place of the late field); each
      // image then walks the link again, and the count is the image count.
      testWidgets('the empty-alt images of one link read its text once and '
          'add no node in $view', (WidgetTester tester) async {
        const int images = 8;
        final String source =
            '[Docs ${List<String>.filled(images, '![]($_png)').join(' ')}]'
            '($u)';
        debugResetLinkTextBuilds();
        await pump(
          tester,
          view,
          source,
          options: _dataImages,
          delegates: recording(<(String, String?)>[]),
        );
        expect(_widgetsInLinks(tester), isEmpty);
        expect(debugLinkTextBuilds, 1);
      });

      // T6. Mutations: (a) merged mode for the held-back card (the button
      // node is gone); (b) the card wraps its whole body, button included,
      // in the link node (the button has a link ancestor); (c) the
      // GestureDetector with excludeFromSemantics: false (a third node with
      // a tap); (d) the title node without focused (the Tab assertion
      // fails); (e) the card's outer Semantics stays a container labelled by
      // the title (a second node named 'logo').
      testWidgets('a held-back image is a link named by its card, with the '
          'Load button beside it in $view', (WidgetTester tester) async {
        final List<(String, String?)> taps = <(String, String?)>[];
        int loads = 0;
        await pump(
          tester,
          view,
          '[![logo]($remote)]($u)',
          delegates: recording(
            taps,
            imagePolicy: MarkdownImagePolicy.ask,
            onLoadRemoteImages: () => loads++,
          ),
        );
        SemanticsNode link() => _spokenWith(tester, 'logo');
        SemanticsNode button() => _spokenWith(tester, 'Load remote images');
        expect(link().getSemanticsData().label, 'logo');
        expect(
          link(),
          isSemantics(
            isLink: true,
            isButton: false,
            hasTapAction: true,
            isFocusable: true,
          ),
        );
        expect(link().getSemanticsData().linkUrl, Uri.parse(u));
        expect(
          button(),
          isSemantics(isButton: true, isLink: false, hasTapAction: true),
        );
        expect(
          _ancestorsOf(button()).where(
            (SemanticsNode a) => a.getSemanticsData().flagsCollection.isLink,
          ),
          isEmpty,
        );
        expect(
          <SemanticsNode>[
            for (final SemanticsNode s in _spokenNodes(tester))
              if (s.getSemanticsData().hasAction(SemanticsAction.tap)) s,
          ],
          <SemanticsNode>[link(), button()],
        );

        _activate(link());
        await tester.pump();
        expect(taps, <(String, String?)>[(u, null)]);
        expect(loads, 0);
        _activate(button());
        await tester.pump();
        expect(loads, 1);
        expect(taps, hasLength(1));

        await tester.sendKeyEvent(LogicalKeyboardKey.tab);
        await tester.pump();
        expect(_focusedFlag(link()), isTrue);
        expect(_focusedFlag(button()), isFalse);
        await tester.sendKeyEvent(LogicalKeyboardKey.tab);
        await tester.pump();
        expect(_focusedFlag(link()), isFalse);
        expect(_focusedFlag(button()), isTrue);

        await pump(
          tester,
          view,
          '[![]($remote)]($u)',
          delegates: recording(taps, imagePolicy: MarkdownImagePolicy.ask),
        );
        expect(
          _spokenLinks(tester).single.getSemanticsData().label,
          'Remote image',
        );
      });

      // T7. Mutation: drop the iOS rule from the card's focus mirror (iOS
      // fails: the card's link node offers the focus action).
      testWidgets(
        'the held-back link offers focus as a merged link does in '
        '$view',
        (WidgetTester tester) async {
          final List<(String, String?)> taps = <(String, String?)>[];
          await pump(
            tester,
            view,
            '[![logo]($remote)]($u)',
            delegates: recording(taps, imagePolicy: MarkdownImagePolicy.ask),
          );
          final (bool, bool, bool) siblingsBefore = _focusOffer(
            _spokenWith(tester, 'logo'),
          );
          await tester.sendKeyEvent(LogicalKeyboardKey.tab);
          await tester.pump();
          final (bool, bool, bool) siblings = _focusOffer(
            _spokenWith(tester, 'logo'),
          );
          await tester.pumpWidget(const SizedBox());

          await pump(
            tester,
            view,
            '[![logo]($_png)]($u)',
            options: _dataImages,
            delegates: recording(taps),
          );
          final (bool, bool, bool) mergedBefore = _focusOffer(
            _spokenWith(tester, 'logo'),
          );
          await tester.sendKeyEvent(LogicalKeyboardKey.tab);
          await tester.pump();
          final (bool, bool, bool) merged = _focusOffer(
            _spokenWith(tester, 'logo'),
          );
          expect(siblingsBefore, mergedBefore);
          expect(siblings, merged);
          expect(merged, (
            true,
            true,
            defaultTargetPlatform != TargetPlatform.iOS,
          ));
        },
        variant: TargetPlatformVariant(<TargetPlatform>{
          TargetPlatform.macOS,
          TargetPlatform.iOS,
          TargetPlatform.android,
        }),
      );

      // T8. Mutations: key: ValueKey(mode) on the FocusableActionDetector (a
      // new detector state); a new focus node when the mode changes, as two
      // widget types for the two modes would make (focus moves off the node).
      testWidgets('focus on the link survives approving its image in $view', (
        WidgetTester tester,
      ) async {
        const String source = '[![logo]($remote)]($u)';
        final MarkdownBuilderDelegates delegates = MarkdownBuilderDelegates(
          imagePolicy: MarkdownImagePolicy.ask,
          onTapLink: (String d, String? t) {},
        );
        final MarkdownDocument document = const MarkdownEngine().parse(source);
        final StreamingMarkdownController stream =
            StreamingMarkdownController();
        addTearDown(stream.dispose);
        Widget build(bool approved) => _host(
          switch (view) {
            _View.scrollable => MarkdownView(
              source,
              delegates: delegates,
              remoteImagesApproved: approved,
              selectable: false,
            ),
            _View.sliver => CustomScrollView(
              slivers: <Widget>[
                SliverMarkdownDocument(
                  document: document,
                  delegates: delegates,
                  remoteImagesApproved: approved,
                ),
              ],
            ),
            _View.streaming => MarkdownView.streaming(
              controller: stream,
              delegates: delegates,
              remoteImagesApproved: approved,
              selectable: false,
            ),
          },
          400,
          TextDirection.ltr,
        );
        await tester.pumpWidget(build(false));
        if (view == _View.streaming) {
          stream
            ..append(source)
            ..finish();
        }
        await tester.pumpAndSettle();
        expect(find.text('Load remote images'), findsOneWidget);
        await tester.sendKeyEvent(LogicalKeyboardKey.tab);
        await tester.pump();
        final FocusNode? focused = FocusManager.instance.primaryFocus;
        // The link's detector comes first in the tree, before the button's.
        final State detector = tester.state(
          find.byType(FocusableActionDetector).first,
        );
        expect(_focusedFlag(_spokenWith(tester, 'logo')), isTrue);

        await tester.pumpWidget(build(true));
        await tester.pump();
        expect(find.text('Load remote images'), findsNothing);
        expect(FocusManager.instance.primaryFocus, same(focused));
        expect(
          tester.state(find.byType(FocusableActionDetector)),
          same(detector),
        );
        final SemanticsNode link = _spokenWith(tester, 'logo');
        expect(link, isSemantics(isLink: true, isImage: false));
        expect(_focusedFlag(link), isTrue);
      });

      // T9. Mutations: decide the siblings mode from the refusal alone (the
      // first case loses its link node); the merged node without
      // isMergingSemanticsOfDescendants (the builder's container stays a node
      // of its own below the link). The engine image's plain label joins the
      // link's node without merging, so T1 does not see that one.
      testWidgets('a request builder under ask inside a link in $view', (
        WidgetTester tester,
      ) async {
        final List<(String, String?)> taps = <(String, String?)>[];
        await pump(
          tester,
          view,
          '[![logo]($remote)]($u)',
          delegates: recording(
            taps,
            imagePolicy: MarkdownImagePolicy.ask,
            imageRequestBuilder: (BuildContext c, MarkdownImageRequest r) =>
                Semantics(
                  container: true,
                  label: 'custom',
                  child: SizedBox(width: 20, height: 20),
                ),
          ),
        );
        final SemanticsNode node = _spokenWith(tester, 'custom');
        expect(node.getSemanticsData().label, 'custom');
        expect(node, isSemantics(isLink: true, hasTapAction: true));
        expect(
          _spokenNodes(tester).where(
            (SemanticsNode s) =>
                s.getSemanticsData().label.contains('Load remote images'),
          ),
          isEmpty,
        );

        await pump(
          tester,
          view,
          '[![logo]($remote)]($u)',
          delegates: recording(
            taps,
            imagePolicy: MarkdownImagePolicy.ask,
            imageRequestBuilder: (BuildContext c, MarkdownImageRequest r) =>
                null,
          ),
        );
        expect(_spokenWith(tester, 'logo'), isSemantics(isLink: true));
        expect(
          _spokenWith(tester, 'Load remote images'),
          isSemantics(isButton: true, isLink: false),
        );
      });

      // T10. Mutations: wrap only engine-drawn content in _InlineLink (a
      // builder's widget stands outside the link); the merged node without
      // isMergingSemanticsOfDescendants (the Image's own node stays apart).
      testWidgets('a consumer builder joins the link node in $view', (
        WidgetTester tester,
      ) async {
        final Uint8List bytes = base64Decode(_png.split(',').last);
        final List<(String, String?)> taps = <(String, String?)>[];
        await pump(
          tester,
          view,
          '[![logo]($remote)]($u)',
          delegates: recording(
            taps,
            imageBuilder: (BuildContext c, ImageNode n) =>
                Image.memory(bytes, semanticLabel: 'b'),
          ),
        );
        await _decodeImages(tester);
        final SemanticsNode b = _spokenWith(tester, 'b');
        expect(b.getSemanticsData().label, 'b');
        // The documented consumer case: an Image with a semanticLabel brings
        // the image flag into the link's node.
        expect(b, isSemantics(isLink: true, isImage: true, hasTapAction: true));
        expect(_spokenNodes(tester), <SemanticsNode>[b]);

        await pump(
          tester,
          view,
          '[![logo]($remote)]($u)',
          delegates: recording(
            taps,
            imageRequestBuilder: (BuildContext c, MarkdownImageRequest r) =>
                sizeMarkdownImage(
                  r.node,
                  Semantics(label: 'c', child: SizedBox(width: 20, height: 20)),
                ),
          ),
        );
        final SemanticsNode c = _spokenWith(tester, 'c');
        expect(c.getSemanticsData().label, 'c');
        expect(c, isSemantics(isLink: true, hasTapAction: true));
      });

      // T11. Mutation: siblings mode for every refused card (no link node).
      testWidgets('other cards inside a link are one link node named by the '
          'card in $view', (WidgetTester tester) async {
        final List<(String, String?)> taps = <(String, String?)>[];
        for (final (
              String source,
              MarkdownImagePolicy policy,
              String title,
              bool decode,
            )
            row
            in <(String, MarkdownImagePolicy, String, bool)>[
              (
                '[![]($remote)]($u)',
                MarkdownImagePolicy.block,
                'Remote image blocked',
                false,
              ),
              (
                '[![](javascript:alert(1))]($u)',
                MarkdownImagePolicy.load,
                'Image blocked',
                false,
              ),
              (
                '[![](docs/a.png)]($u)',
                MarkdownImagePolicy.load,
                'Local image',
                false,
              ),
              (
                '[![]($corrupt)]($u)',
                MarkdownImagePolicy.load,
                'Invalid image data',
                true,
              ),
            ]) {
          await pump(
            tester,
            view,
            row.$1,
            options: _dataImages,
            delegates: recording(taps, imagePolicy: row.$2),
          );
          if (row.$4) {
            await _decodeImages(tester);
          }
          expect(find.text(row.$3), findsOneWidget, reason: row.$1);
          final List<SemanticsNode> spoken = _spokenNodes(tester);
          expect(spoken, hasLength(1), reason: row.$1);
          expect(spoken.single.getSemanticsData().label, row.$3);
          expect(
            spoken.single,
            isSemantics(isLink: true, hasTapAction: true),
            reason: row.$1,
          );
        }
      });

      // T12. Mutation: the merged node neither a boundary nor merging (the
      // link's flags merge up into the paragraph, the heading and the cell),
      // shown failing once per fixture.
      testWidgets('the link node leaves the paragraph around it alone in '
          '$view', (WidgetTester tester) async {
        final List<(String, String?)> taps = <(String, String?)>[];
        await pump(
          tester,
          view,
          'see [![logo]($_png)]($u) here',
          options: _dataImages,
          delegates: recording(taps),
        );
        expect(
          _spokenWith(tester, 'see'),
          isSemantics(isLink: false, hasTapAction: false, isFocusable: false),
        );
        expect(_spokenWith(tester, 'logo'), isSemantics(isLink: true));
      });

      for (final (
            String name,
            String source,
            bool isHeading,
            SemanticsRole? cellRole,
          )
          in <(String, String, bool, SemanticsRole?)>[
            ('a heading', '# [![logo]($_png)]($u)', true, null),
            (
              'a header cell',
              '| [![logo]($_png)]($u) |\n| --- |\n| body |',
              false,
              SemanticsRole.columnHeader,
            ),
            (
              'a body cell',
              '| head |\n| --- |\n| [![logo]($_png)]($u) |',
              false,
              SemanticsRole.cell,
            ),
          ]) {
        testWidgets('the link node leaves $name around it alone in $view', (
          WidgetTester tester,
        ) async {
          final List<(String, String?)> taps = <(String, String?)>[];
          await pump(
            tester,
            view,
            source,
            options: _dataImages,
            delegates: recording(taps),
          );
          final SemanticsNode link = _spokenWith(tester, 'logo');
          expect(link, isSemantics(isLink: true));
          // The link's node is the image's, not the cell's or the heading's.
          expect(link.rect.size, tester.getSize(find.byType(Image)));
          final List<SemanticsNode> above = _ancestorsOf(link).toList();
          expect(
            above.where(
              (SemanticsNode a) => a.getSemanticsData().flagsCollection.isLink,
            ),
            isEmpty,
          );
          if (isHeading) {
            expect(
              above.where(
                (SemanticsNode a) =>
                    a.getSemanticsData().flagsCollection.isHeader,
              ),
              isNotEmpty,
            );
          }
          if (cellRole != null) {
            expect(
              above.where(
                (SemanticsNode a) => a.getSemanticsData().role == cellRole,
              ),
              isNotEmpty,
            );
            expect(
              above.where(
                (SemanticsNode a) =>
                    a.getSemanticsData().flagsCollection.isHeader,
              ),
              isEmpty,
            );
          }
        });
      }

      // T13. Mutation: wrap only the first linked widget of a link (a tap
      // on the second image follows nothing).
      testWidgets('every widget of a link follows it and is a node inside '
          'the one link node in $view', (WidgetTester tester) async {
        final List<(String, String?)> taps = <(String, String?)>[];
        await pump(
          tester,
          view,
          '[![a]($_png) ![b]($_png)]($u)',
          options: _dataImages,
          delegates: recording(taps),
        );
        final SemanticsNode link = _spokenLinks(tester).single;
        expect(
          <String>[
            for (final SemanticsNode s in _widgetsInLinks(tester))
              s.getSemanticsData().label,
          ],
          <String>['a', 'b'],
        );
        for (final SemanticsNode s in _widgetsInLinks(tester)) {
          expect(_ancestorsOf(s), contains(link));
        }
        for (final Element image in find.byType(Image).evaluate()) {
          await tester.tapAt(tester.getCenter(find.byWidget(image.widget)));
          await tester.pump();
        }
        expect(taps, <(String, String?)>[(u, null), (u, null)]);

        await pump(
          tester,
          view,
          '[Visit ![icon]($_png) docs]($u)',
          options: _dataImages,
          delegates: recording(taps),
        );
        expect(
          _spokenLinks(tester).single,
          isSemantics(
            label: 'Visit icon docs',
            isLink: true,
            isFocusable: true,
            hasTapAction: true,
          ),
        );
        expect(
          _spokenLabelled(tester, 'icon'),
          isSemantics(isImage: false, isLink: false, isFocusable: false),
        );
      });

      // T14. Mutation: the picture case passes no link (the picture keeps
      // the image flag and no link node holds it).
      testWidgets('reference, HTML and picture links name their image in '
          '$view', (WidgetTester tester) async {
        final List<(String, String?)> taps = <(String, String?)>[];
        for (final String source in <String>[
          '[![logo][i]][l]\n\n[i]: $_png\n[l]: $u "Docs"\n',
          '<a href="$u"><img src="$_png" alt="logo"></a>',
          // A source of its own, so it stays a picture; a declared size, so
          // the remote image is a node while it loads.
          '<a href="$u"><picture><source media="(prefers-color-scheme: dark)" '
              'srcset="https://x.test/dark.png"><img src="$remote" alt="logo" '
              'width="20" height="20"></picture></a>',
        ]) {
          await pump(
            tester,
            view,
            source,
            options: htmlData,
            delegates: recording(taps),
          );
          final SemanticsNode node = _spokenWith(tester, 'logo');
          expect(node.getSemanticsData().label, 'logo', reason: source);
          expect(
            node,
            isSemantics(
              isLink: true,
              isImage: false,
              hasTapAction: true,
              isFocusable: true,
            ),
            reason: source,
          );
          expect(node.getSemanticsData().linkUrl, Uri.parse(u));
        }

        await pump(
          tester,
          view,
          '<https://example.com>',
          delegates: recording(taps),
        );
        expect(_spokenLinks(tester), hasLength(1));
        expect(
          _spokenLinks(tester).single.getSemanticsData().label,
          'https://example.com',
        );
      });

      // T15. Mutations: wrap the atom in a link node that does not merge
      // (shown failing for kbd and for built-in math); split a link at its
      // script or abbreviation (the scripts' and abbreviations' rows gain a
      // second link node).
      testWidgets('an atom in a link is one link node named by its words in '
          '$view', (WidgetTester tester) async {
        final List<(String, String?)> taps = <(String, String?)>[];
        const MarkdownOptions plain = MarkdownOptions();
        for (final (
              String source,
              String name,
              bool builtInMath,
              MarkdownOptions options,
            )
            row
            in <(String, String, bool, MarkdownOptions)>[
              ('[<kbd>Cmd</kbd>]($u)', 'Key Cmd', true, plain),
              ('[x^2^]($u)', 'x2', true, plain),
              ('[x<sup>2</sup>]($u)', 'x2', true, _html),
              (
                '[<abbr title="HyperText Markup Language">HTML</abbr>]($u)',
                'HTML',
                true,
                plain,
              ),
              (
                '[HTML]($u)\n\n*[HTML]: HyperText Markup Language\n',
                'HTML',
                true,
                plain,
              ),
              (
                r'[$x$]'
                    '($u)',
                'Math: x',
                false,
                plain,
              ),
            ]) {
          await pump(
            tester,
            view,
            row.$1,
            options: row.$4,
            delegates: recording(taps, enableBuiltInMath: row.$3),
          );
          // One link node and one Tab stop, whether the link is one atom or
          // text in the paragraph's run.
          final SemanticsNode node = _spokenLinks(tester).single;
          expect(node.getSemanticsData().label, row.$2, reason: row.$1);
          expect(
            node,
            isSemantics(isLink: true, hasTapAction: true, isFocusable: true),
            reason: row.$1,
          );
          if (row.$2 == 'HTML') {
            // An abbreviation is text in the link's run: a node inside the
            // link's node carries the abbreviation's title.
            final SemanticsNode abbr = _spokenNodes(tester).singleWhere(
              (SemanticsNode s) =>
                  s.getSemanticsData().tooltip == 'HyperText Markup Language',
            );
            expect(abbr.getSemanticsData().label, 'HTML', reason: row.$1);
            expect(_ancestorsOf(abbr), contains(node), reason: row.$1);
          }
        }

        // The math font loaded, so the formula has its size: an empty node is
        // no node a screen reader meets.
        await tester.runAsync(MarkdownBuiltInRenderers.warmUp);
        await pump(
          tester,
          view,
          r'[$x$]'
          '($u)',
          delegates: recording(taps),
        );
        final SemanticsNode math = tester.getSemantics(find.byType(TexMath));
        expect(
          math,
          isSemantics(isLink: true, hasTapAction: true, isFocusable: true),
        );
        expect(math.getSemanticsData().label, isNotEmpty);
        expect(_spokenLinks(tester), <SemanticsNode>[math]);
      });

      // T16. Mutation: key the image's link handling on isLink instead of
      // _enclosingLink (the image in the script keeps the image flag).
      testWidgets('an image in a script in a link names the link in $view', (
        WidgetTester tester,
      ) async {
        final List<(String, String?)> taps = <(String, String?)>[];
        await pump(
          tester,
          view,
          '[<sup>![logo]($_png)</sup>]($u)',
          options: htmlData,
          delegates: recording(taps),
        );
        final SemanticsNode node = _spokenWith(tester, 'logo');
        expect(node.getSemanticsData().label, 'logo');
        expect(
          node,
          isSemantics(isLink: true, isImage: false, hasTapAction: true),
        );
      });

      // Mutation: wrap a script in a merging _InlineLink widget (the footnote's
      // and the held-back button's own nodes fold into the link's node and lose
      // their own activation).
      testWidgets('a linked script keeps the nodes of the controls in it in '
          '$view', (WidgetTester tester) async {
        final List<(String, String?)> taps = <(String, String?)>[];
        await pump(
          tester,
          view,
          '[x<sup>[^1]</sup>]($u)\n\n[^1]: note\n',
          options: _html,
          delegates: recording(taps),
        );
        expect(
          _spokenWith(tester, 'x'),
          isSemantics(isLink: true, hasTapAction: true),
        );
        final SemanticsNode footnote = _spokenWith(tester, 'Footnote 1');
        expect(
          footnote,
          isSemantics(
            isLink: true,
            isButton: false,
            isFocusable: true,
            hasTapAction: true,
          ),
        );
        _activate(footnote);
        await tester.pump();
        expect(taps, isNot(contains((u, null))));
        expect(taps, <(String, String?)>[('#fn-1', null)]);

        int loads = 0;
        await pump(
          tester,
          view,
          '[<sup>![logo]($remote)</sup>]($u)',
          options: _html,
          delegates: recording(
            taps,
            imagePolicy: MarkdownImagePolicy.ask,
            onLoadRemoteImages: () => loads++,
          ),
        );
        expect(
          _spokenWith(tester, 'logo'),
          isSemantics(isLink: true, hasTapAction: true),
        );
        final SemanticsNode button = _spokenWith(tester, 'Load remote images');
        expect(button, isSemantics(isButton: true, hasTapAction: true));
        _activate(button);
        await tester.pump();
        expect(loads, 1);
        expect(taps, hasLength(1));

        // With only a footnote reference inside an inline linked script, the
        // surrounding paragraph text stays plain and the footnote keeps its
        // own link activation.
        taps.clear();
        await pump(
          tester,
          view,
          'see [<sup>[^1]</sup>]($u) here\n\n[^1]: note\n',
          options: _html,
          delegates: recording(taps),
        );
        expect(
          _spokenWith(tester, 'see'),
          isSemantics(isLink: false, hasTapAction: false, isFocusable: false),
        );
        final SemanticsNode bare = _spokenWith(tester, 'Footnote 1');
        expect(
          bare,
          isSemantics(
            isLink: true,
            isButton: false,
            isFocusable: true,
            hasTapAction: true,
          ),
        );
        // The note's back-link is the only other link: it is text in the
        // note's run with a link node of its own.
        expect(_spokenLinks(tester), <SemanticsNode>[
          bare,
          _spokenWith(tester, 'Back to footnote reference 1'),
        ]);
        _activate(bare);
        await tester.pump();
        expect(taps, <(String, String?)>[('#fn-1', null)]);

        // A linked image beside a footnote reference inside an inline script
        // is a node inside the link's piece before the reference, and the
        // reference is a link node beside that piece.
        await pump(
          tester,
          view,
          'see [<sup>![logo]($_png)[^1]</sup>]($u) here\n\n[^1]: note\n',
          options: htmlData,
          delegates: recording(taps),
        );
        final SemanticsNode named = _widgetsInLinks(tester).single;
        expect(named.getSemanticsData().label, 'logo');
        expect(named, isSemantics(isLink: false, isImage: false));
        final SemanticsNode namedLink = _ancestorsOf(named).firstWhere(
          (SemanticsNode a) => a.getSemanticsData().flagsCollection.isLink,
        );
        expect(
          namedLink,
          isSemantics(isLink: true, isFocusable: true, hasTapAction: true),
        );
        final SemanticsNode siblingFootnote = _spokenWith(tester, 'Footnote 1');
        expect(
          siblingFootnote,
          isSemantics(
            isLink: true,
            isButton: false,
            isFocusable: true,
            hasTapAction: true,
          ),
        );
        expect(_ancestorsOf(siblingFootnote), isNot(contains(namedLink)));
        expect(_spokenWith(tester, 'see'), isSemantics(isLink: false));

        // A request builder's widget in place of the held-back card merges
        // into one link node it names.
        Widget? container(BuildContext c, MarkdownImageRequest r) => Semantics(
          container: true,
          label: 'custom',
          child: const SizedBox(width: 20, height: 20),
        );
        await pump(
          tester,
          view,
          'see [<sup>![logo]($remote)</sup>]($u) here',
          options: _html,
          delegates: recording(
            taps,
            imagePolicy: MarkdownImagePolicy.ask,
            imageRequestBuilder: container,
          ),
        );
        expect(find.text('Load remote images'), findsNothing);
        final SemanticsNode custom = _spokenWith(tester, 'custom');
        expect(custom, isSemantics(isLink: true, hasTapAction: true));
        expect(custom.getSemanticsData().linkUrl, Uri.parse(u));
        expect(_spokenLinks(tester), <SemanticsNode>[custom]);

        // Text and a request-builder image inside a linked inline script are
        // one link node before the footnote reference, which is a link node
        // of its own beside it.
        await pump(
          tester,
          view,
          '[x<sup>![i]($_png)[^1]</sup>]($u)\n\n[^1]: note\n',
          options: htmlData,
          delegates: recording(taps, imageRequestBuilder: container),
        );
        final SemanticsNode xLink = _spokenLinks(tester).singleWhere(
          (SemanticsNode n) => n.getSemanticsData().label == 'x custom',
        );
        expect(xLink, isSemantics(isLink: true, hasTapAction: true));
        final SemanticsNode customImg = _spokenLabelled(tester, 'custom');
        expect(customImg, isSemantics(isLink: false, hasTapAction: false));
        expect(_ancestorsOf(customImg), contains(xLink));
        final SemanticsNode trailingFootnote = _spokenWith(
          tester,
          'Footnote 1',
        );
        expect(
          trailingFootnote,
          isSemantics(
            isLink: true,
            isButton: false,
            isFocusable: true,
            hasTapAction: true,
          ),
        );
        expect(_ancestorsOf(trailingFootnote), isNot(contains(xLink)));
      });

      // T18. Mutations: wrap refused links (the image gains a link node);
      // always set onTap on the link node (the action-free link gains a tap).
      testWidgets('a refused link and a link with no action in $view', (
        WidgetTester tester,
      ) async {
        final List<(String, String?)> taps = <(String, String?)>[];
        await pump(
          tester,
          view,
          '[![logo]($_png)]($u)',
          options: _dataImages,
          delegates: recording(taps, linkFilter: (String d) => false),
        );
        expect(_spokenLinks(tester), isEmpty);
        expect(
          _spokenWith(tester, 'logo'),
          isSemantics(isImage: true, isLink: false),
        );

        await pump(
          tester,
          view,
          '[![logo]($_png)](docs/a.md)',
          options: _dataImages,
        );
        expect(
          _spokenWith(tester, 'logo'),
          isSemantics(
            isLink: true,
            isImage: false,
            hasTapAction: false,
            isFocusable: false,
          ),
        );
      });

      // T19. Mutation: route every engine image through the linked drawing
      // (the image flag is gone outside links).
      testWidgets('an image outside a link is unchanged in $view', (
        WidgetTester tester,
      ) async {
        for (final String source in <String>[
          'see ![logo]($_png) here',
          '![logo]($_png)',
        ]) {
          await pump(tester, view, source, options: _dataImages);
          final SemanticsNode node = _spokenWith(tester, 'logo');
          expect(
            node,
            isSemantics(isImage: true, isLink: false),
            reason: source,
          );
          expect(
            _ancestorsOf(node).where(
              (SemanticsNode a) => a.getSemanticsData().flagsCollection.isLink,
            ),
            isEmpty,
            reason: source,
          );
        }
      });

      // T20. Mutations: (a) an image built under an open style tag inside
      // its link takes the unlinked path (the rows with a tag inside the
      // link lose their link node); (b) a link met under an open style tag
      // is drawn as its content alone (the rows with tags around the link
      // lose their link node).
      testWidgets('a linked image among inline HTML style tags is one link '
          'node in $view', (WidgetTester tester) async {
        const String html = '<a href="$u"><img src="$_png" alt="logo"></a>';
        for (final String source in <String>[
          '<b><i>$html</i></b>',
          '<a href="$u"><b><img src="$_png" alt="logo"></b></a>',
          '[<i>![logo]($_png)</i>]($u)',
          // Deep tags within maxHtmlInlineDepth, closed after the link.
          '${'<i>' * 63}$html${'</i>' * 63}',
          // Unclosed tags past maxHtmlInlineDepth around the link.
          '${'<b>' * 70}[![logo]($_png)]($u)',
          // Unclosed tags around the link and inside it.
          '${'<b>' * 40}[<i>![logo]($_png)]($u)',
        ]) {
          final List<(String, String?)> taps = <(String, String?)>[];
          await pump(
            tester,
            view,
            source,
            options: htmlData,
            delegates: recording(taps),
          );
          final SemanticsNode node = _spokenWith(tester, 'logo');
          expect(node.getSemanticsData().label, 'logo', reason: source);
          expect(
            node,
            isSemantics(
              isLink: true,
              isImage: false,
              hasTapAction: true,
              isFocusable: true,
            ),
            reason: source,
          );
          expect(node.getSemanticsData().linkUrl, Uri.parse(u), reason: source);
          _activate(node);
          expect(taps, <(String, String?)>[(u, null)], reason: source);
        }
      });
    }

    // T6, the view's own approval. Mutation: (a) of T6 (merged mode for the
    // held-back card leaves no button to activate).
    testWidgets('with no consumer approval the Load button approves in place', (
      WidgetTester tester,
    ) async {
      final List<(String, String?)> taps = <(String, String?)>[];
      // A declared size, so the image loading after approval is a node.
      await pump(
        tester,
        _View.scrollable,
        '<a href="$u"><img src="$remote" alt="logo" width="20" '
        'height="20"></a>',
        options: _html,
        delegates: recording(taps, imagePolicy: MarkdownImagePolicy.ask),
      );
      _activate(_spokenWith(tester, 'Load remote images'));
      await tester.pump();
      expect(find.text('Load remote images'), findsNothing);
      expect(find.byType(Image), findsOneWidget);
      expect(taps, isEmpty);
      expect(
        _spokenWith(tester, 'logo'),
        isSemantics(isLink: true, isImage: false),
      );
    });
  });
}
