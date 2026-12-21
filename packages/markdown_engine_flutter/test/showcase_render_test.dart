// The whole showcase, `doc/SHOWCASE.md`, drawn in the view under thirteen
// configurations: widths 320, 420, 900 and 1440, each light and dark; 420
// light at text scales 1.3 and 2.0; 900 light under an ambient right-to-left
// direction; a live switch from light to dark at 900; and 900 light under
// plain `MarkdownOptions.github()`. Every configuration but the last reads
// the showcase's own options. A last case draws the showcase under
// `MarkdownOptions.githubComment()`.
//
// Each configuration draws the whole document once in a view that does not
// scroll, opens every closed disclosure by tapping its summary, and checks
// the engine's documented contracts: no exception and no overflow, one
// heading node per outline entry, and Select All copying the document's
// rendered text with the disclosures closed and open. The configurations
// that read the showcase's options also drive the default scrolling view
// through a controller: Tab from its start through section 17's links and
// Enter on the last of them, find, the jump targets, the Copy control of a
// code block, the tooltips of a link title, an image title and the
// abbreviations, and the diagram viewer.
//
// Each check names the mutation that fails it.
//
// The file takes about 14 s of wall time, 12 s of it running the tests after
// the compile, measured at load averages 1.93 1.82 1.75 (`uptime`).
import 'dart:io';

import 'package:flutter/gestures.dart' show PointerDeviceKind;
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:markdown_engine_flutter/markdown_engine_flutter.dart';
// ignore: implementation_imports
import 'package:markdown_engine_flutter/src/built_in_mermaid.dart'
    show BuiltInMermaidDiagram, debugExpandedMermaidSurfaceKey;
// ignore: implementation_imports
import 'package:markdown_engine_flutter/src/diagram_view.dart'
    show MarkdownDiagramViewport;
// ignore: implementation_imports
import 'package:markdown_engine_flutter/src/fast_text.dart'
    show FastMarkdownText, MarkdownFlowText, MarkdownTextLeaf;
// ignore: implementation_imports
import 'package:markdown_engine_flutter/src/flow_padding.dart'
    show MarkdownFlowPadding;
// ignore: implementation_imports
import 'package:markdown_engine_flutter/src/inline_renderer.dart'
    show MarkdownInteractiveAction;
// ignore: implementation_imports
import 'package:markdown_engine_flutter/src/row_repaint.dart'
    show FirstChildBaselineColumn;

import '../../markdown_engine/test/support/showcase.dart';

/// One way of drawing the showcase.
typedef _Configuration = ({
  String name,
  double width,
  bool dark,
  double textScale,
  bool rtl,
  bool themeSwitch,
  MarkdownOptions options,
});

_Configuration _configuration(
  String name, {
  required double width,
  bool dark = false,
  double textScale = 1.0,
  bool rtl = false,
  bool themeSwitch = false,
  MarkdownOptions? options,
}) => (
  name: name,
  width: width,
  dark: dark,
  textScale: textScale,
  rtl: rtl,
  themeSwitch: themeSwitch,
  options: options ?? showcaseOptions,
);

final List<_Configuration> _configurations = <_Configuration>[
  for (final double width in <double>[320, 420, 900, 1440])
    for (final bool dark in <bool>[false, true])
      _configuration(
        '${width.toInt()} ${dark ? 'dark' : 'light'}',
        width: width,
        dark: dark,
      ),
  _configuration('420 light at text scale 1.3', width: 420, textScale: 1.3),
  _configuration('420 light at text scale 2.0', width: 420, textScale: 2.0),
  _configuration('900 light under an ambient rtl', width: 900, rtl: true),
  _configuration(
    '900 switched from light to dark',
    width: 900,
    themeSwitch: true,
  ),
  _configuration(
    '900 light under .github()',
    width: 900,
    options: const MarkdownOptions.github(),
  ),
];

/// The path of [relative], a path under the repository root, from this
/// package's directory, where `flutter test` runs: the core support's
/// package lookup is not available under `flutter test`.
String _repoPath(String relative) => '../../$relative';

/// The showcase's text, read once.
final String _source = File(_repoPath(showcaseMainPath)).readAsStringSync();

const MarkdownRenderOptions _rendered = MarkdownRenderOptions(
  copyTextStyle: MarkdownTextStyle.rendered,
);

/// The showcase figures' images and captions under GitHub's tag set, in
/// source order: an image by its alt text, a caption by a part of its text
/// no other leaf holds.
const List<({String? image, String? caption})> _showcaseParts =
    <({String? image, String? caption})>[
      (image: 'Figure image', caption: null),
      (image: null, caption: 'A caption written last.'),
      (image: null, caption: 'A caption written first'),
      (image: 'Figure with the caption first', caption: null),
      (image: 'Before the caption', caption: null),
      (image: null, caption: 'A caption written between two images.'),
      (image: 'After the caption', caption: null),
      (image: 'Figure without a caption', caption: null),
      (image: 'Markdown image in a figure', caption: null),
      (image: null, caption: 'A caption after Markdown content.'),
    ];

/// The section-17 jump targets, in source order.
const List<String> _jumpTargets = <String>[
  '4-links',
  'custom-id',
  'anchor-here',
  'named-anchor',
  'a-heading-inside-a-closed-disclosure',
];

// --- Harness: fonts, renderers, images, diagrams, clipboard. --------------

bool _fontsLoaded = false;

/// Loads the fonts the golden harness draws with: Roboto from the SDK's
/// material fonts (under the families the engine's styles name) and the
/// bundled math font.
Future<void> _loadFonts(WidgetTester tester) async {
  if (_fontsLoaded) {
    return;
  }
  await tester.runAsync(() async {
    final FontLoader math = FontLoader('NewCMMath')
      ..addFont(
        rootBundle.load(
          'packages/tex_math_flutter/assets/fonts/NewCMMath-Regular.otf',
        ),
      );
    await math.load();
    final Directory? fonts = _materialFontsDirectory();
    if (fonts == null) {
      return;
    }
    Future<ByteData>? read(String name) {
      final File file = File('${fonts.path}/$name');
      return file.existsSync()
          ? file.readAsBytes().then(
              (Uint8List bytes) => ByteData.sublistView(bytes),
            )
          : null;
    }

    for (final (String family, bool variants) in <(String, bool)>[
      ('Roboto', true),
      ('Helvetica', true),
      ('Menlo', false),
      ('monospace', false),
    ]) {
      final FontLoader loader = FontLoader(family);
      for (final String name in <String>[
        'Roboto-Regular.ttf',
        if (variants) ...<String>[
          'Roboto-Bold.ttf',
          'Roboto-Italic.ttf',
          'Roboto-BoldItalic.ttf',
        ],
      ]) {
        final Future<ByteData>? bytes = read(name);
        if (bytes != null) {
          loader.addFont(bytes);
        }
      }
      await loader.load();
    }
  });
  _fontsLoaded = true;
}

Directory? _materialFontsDirectory() {
  final String? root = Platform.environment['FLUTTER_ROOT'];
  if (root != null && root.isNotEmpty) {
    final Directory candidate = Directory(
      '$root/bin/cache/artifacts/material_fonts',
    );
    if (candidate.existsSync()) {
      return candidate;
    }
  }
  Directory current = File(Platform.resolvedExecutable).parent;
  for (int i = 0; i < 10; i++) {
    for (final String path in <String>[
      '${current.path}/bin/cache/artifacts/material_fonts',
      '${current.path}/cache/artifacts/material_fonts',
    ]) {
      if (Directory(path).existsSync()) {
        return Directory(path);
      }
    }
    if (current.parent.path == current.path) {
      break;
    }
    current = current.parent;
  }
  return null;
}

/// The bytes of each showcase image file, by its path under `doc/`, or
/// `null` for a file that is missing or that Flutter's codecs do not decode.
final Map<String, Uint8List?> _imageFiles = <String, Uint8List?>{};

Uint8List? _imageFile(String destination) => _imageFiles.putIfAbsent(
  destination,
  () {
    if (!destination.startsWith('showcase/') || destination.endsWith('.svg')) {
      return null;
    }
    final File file = File(_repoPath('doc/$destination'));
    return file.existsSync() ? file.readAsBytesSync() : null;
  },
);

/// The destination of the last image request for each alt text.
final Map<String, String> _requests = <String, String>{};

/// Draws each showcase image the engine would draw from its file under
/// `doc/showcase/`, and a fixed box keyed by its alt text for an SVG or a
/// missing file; a refused image (a remote one under the default policy)
/// and a data image are left to the engine.
///
/// One object serves every view, so a theme switch changes only the theme.
final MarkdownBuilderDelegates _delegates = MarkdownBuilderDelegates(
  imageRequestBuilder: (BuildContext context, MarkdownImageRequest r) {
    _requests[r.node.alt] = r.destination;
    if (r.refusal != null || r.destination.startsWith('data:')) {
      return null;
    }
    final Uint8List? bytes = _imageFile(r.destination);
    final Key key = ValueKey<String>(r.node.alt);
    return sizeMarkdownImage(
      r.node,
      bytes == null
          ? SizedBox(key: key, width: 120, height: 60)
          : Image.memory(
              bytes,
              key: key,
              fit: markdownImageFit(r.node),
              excludeFromSemantics: true,
            ),
      theme: MarkdownTheme.of(context),
    );
  },
);

/// Decodes every image drawn from a file, as the golden harness does.
Future<void> _decodeImages(WidgetTester tester) async {
  final List<(ImageProvider, BuildContext)> images =
      <(ImageProvider, BuildContext)>[
        for (final Element element in find.byType(Image).evaluate())
          ((element.widget as Image).image, element),
      ];
  await tester.runAsync(() async {
    for (final (ImageProvider provider, BuildContext context) in images) {
      await precacheImage(
        provider,
        context,
        onError: (Object _, StackTrace? _) {},
      );
    }
  });
  await _settle(tester);
}

/// Whether every built diagram has drawn: none shows its loading card, and
/// each diagram viewport holds its decoded vector picture.
bool _diagramsDrawn(WidgetTester tester) {
  final bool loading = find
      .descendant(
        of: find.byType(BuiltInMermaidDiagram),
        matching: find.byWidgetPredicate(
          (Widget w) =>
              w is Semantics && w.properties.label == 'Mermaid diagram preview',
        ),
      )
      .evaluate()
      .isNotEmpty;
  if (loading) {
    return false;
  }
  for (final Element viewport
      in find.byType(MarkdownDiagramViewport).evaluate()) {
    bool drawn = false;
    void visit(RenderObject node) {
      if (node.runtimeType.toString().endsWith('VectorGraphic')) {
        drawn = true;
      }
      if (!drawn) {
        node.visitChildren(visit);
      }
    }

    visit(viewport.renderObject!);
    if (!drawn) {
      return false;
    }
  }
  return true;
}

/// Pumps until every built diagram has drawn, yielding to the renderers'
/// real futures between frames; at most 100 rounds.
Future<void> _drawDiagrams(WidgetTester tester) async {
  for (int round = 0; round < 100; round++) {
    if (_diagramsDrawn(tester)) {
      return;
    }
    await tester.runAsync(() => Future<void>.delayed(Duration.zero));
    await _settle(tester);
  }
  fail('a diagram did not draw within 100 rounds');
}

/// Settles the frames and checks that none threw or overflowed.
Future<void> _settle(WidgetTester tester) async {
  await tester.pumpAndSettle();
  expect(tester.takeException(), isNull);
}

String? _copied;

void _mockClipboard() {
  TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
      .setMockMethodCallHandler(SystemChannels.platform, (
        MethodCall call,
      ) async {
        if (call.method == 'Clipboard.setData') {
          _copied =
              (call.arguments as Map<Object?, Object?>)['text'] as String?;
        }
        return null;
      });
  addTearDown(() {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(SystemChannels.platform, null);
  });
}

Future<String> _selectAllCopy(WidgetTester tester, FocusNode focus) async {
  focus.requestFocus();
  await tester.pump();
  Actions.invoke(
    focus.context!,
    const SelectAllTextIntent(SelectionChangedCause.keyboard),
  );
  await tester.pump();
  _copied = null;
  Actions.invoke(focus.context!, CopySelectionTextIntent.copy);
  await tester.pump();
  return _copied ?? '';
}

MarkdownThemeData _theme({required bool dark}) =>
    dark ? const MarkdownThemeData.dark() : const MarkdownThemeData.light();

/// Pumps the showcase in [configuration], its theme dark when [dark]. The
/// app around the view takes the configuration's own brightness, so a theme
/// switch changes the view's theme alone.
Future<void> _pumpView(
  WidgetTester tester,
  _Configuration configuration, {
  required bool dark,
  required bool scrollable,
  FocusNode? focus,
  MarkdownController? controller,
  MarkdownOptions? options,
}) async {
  final MarkdownThemeData theme = _theme(dark: dark);
  Widget view = MarkdownView(
    _source,
    options: options ?? configuration.options,
    theme: theme,
    scrollable: scrollable,
    renderOptions: _rendered,
    focusNode: focus,
    controller: controller,
    delegates: _delegates,
  );
  if (!scrollable) {
    view = SingleChildScrollView(child: view);
  }
  if (configuration.rtl) {
    view = Directionality(textDirection: TextDirection.rtl, child: view);
  }
  await tester.pumpWidget(
    MaterialApp(
      theme: ThemeData(
        brightness: configuration.dark ? Brightness.dark : Brightness.light,
        fontFamily: 'Roboto',
        fontFamilyFallback: const <String>['NewCMMath'],
      ),
      builder: (BuildContext context, Widget? child) => MediaQuery(
        data: MediaQuery.of(context)
            .copyWith(textScaler: TextScaler.linear(configuration.textScale)),
        child: child!,
      ),
      home: Scaffold(body: view),
    ),
  );
  await _settle(tester);
  await _drawDiagrams(tester);
  await _decodeImages(tester);
}

Future<void> _prepare(WidgetTester tester, double width) async {
  tester.view.physicalSize = Size(width, 900);
  tester.view.devicePixelRatio = 1.0;
  addTearDown(tester.view.reset);
  await _loadFonts(tester);
  await tester.runAsync(MarkdownBuiltInRenderers.warmUp);
  addTearDown(MarkdownBuiltInRenderers.clearCaches);
  _mockClipboard();
  _requests.clear();
}

// --- Finders and readers. ---------------------------------------------------

/// A figure card: the bordered box, as wide as its column, whose column
/// centres the figure's parts.
Finder _figureCard() => find.byWidgetPredicate(
  (Widget w) =>
      w is MarkdownFlowPadding &&
      w.decoration?.border != null &&
      w.expandWidth &&
      w.child is FirstChildBaselineColumn &&
      (w.child! as FirstChildBaselineColumn).crossAxisAlignment ==
          CrossAxisAlignment.center,
);

/// The text a leaf widget draws, or `null` for a widget that is not one.
String? _leafText(Widget w) => switch (w) {
  FastMarkdownText() => w.plainText,
  RichText() => w.text.toPlainText(),
  Text() => w.textSpan?.toPlainText() ?? w.data,
  MarkdownFlowText() => w.span.toPlainText(),
  _ => null,
};

/// The colour a leaf widget draws its first glyph in.
Color? _leafColour(Widget w) {
  Color? first(InlineSpan span, Color? inherited) {
    final Color? colour = span.style?.color ?? inherited;
    if (span is TextSpan) {
      if (span.text != null && span.text!.isNotEmpty) {
        return colour;
      }
      for (final InlineSpan child in span.children ?? const <InlineSpan>[]) {
        final Color? found = first(child, colour);
        if (found != null) {
          return found;
        }
      }
    }
    return null;
  }

  return switch (w) {
    FastMarkdownText() => w.effectiveStyle.color,
    RichText() => first(w.text, null),
    Text() =>
      w.textSpan == null ? w.style?.color : first(w.textSpan!, w.style?.color),
    MarkdownFlowText() => first(w.span, null),
    _ => null,
  };
}

/// The leaves whose text contains [text].
Finder _leafContaining(String text) =>
    find.byWidgetPredicate((Widget w) => _leafText(w)?.contains(text) ?? false);

/// [text] with every run of white space written as one space.
String _spaced(String text) => text.replaceAll(RegExp(r'\s+'), ' ').trim();

/// The leaves that draw exactly [text], white space aside.
Finder _leafDrawing(String text) => find.byWidgetPredicate((Widget w) {
  final String? drawn = _leafText(w);
  return drawn != null && _spaced(drawn) == _spaced(text);
});

/// The root of the view's semantics tree.
SemanticsNode _semanticsRoot() => RendererBinding
    .instance
    .renderViews
    .first
    .owner!
    .semanticsOwner!
    .rootSemanticsNode!;

/// The heading levels of the semantics nodes with a heading level, in
/// traversal order.
List<int> _headingLevels(WidgetTester tester) {
  final List<int> levels = <int>[];
  void walk(SemanticsNode node) {
    final int level = node.getSemanticsData().headingLevel;
    if (level > 0) {
      levels.add(level);
    }
    for (final SemanticsNode child in node.debugListChildrenInOrder(
      DebugSemanticsDumpOrder.traversalOrder,
    )) {
      walk(child);
    }
  }

  walk(_semanticsRoot());
  return levels;
}

/// Every tooltip in the semantics tree.
Set<String> _tooltips(WidgetTester tester) {
  final Set<String> tooltips = <String>{};
  void walk(SemanticsNode node) {
    final String tooltip = node.getSemanticsData().tooltip;
    if (tooltip.isNotEmpty) {
      tooltips.add(tooltip);
    }
    node.visitChildren((SemanticsNode child) {
      walk(child);
      return true;
    });
  }

  walk(_semanticsRoot());
  return tooltips;
}

/// Scrolls the scrolling view down until [finder] finds a built widget, at
/// most 100 steps, and then reveals the first one.
Future<void> _scrollTo(WidgetTester tester, Finder finder) async {
  for (int step = 0; step < 100 && finder.evaluate().isEmpty; step++) {
    await tester.drag(find.byType(Scrollable).first, const Offset(0, -200));
    await _settle(tester);
  }
  expect(finder, findsWidgets);
  await tester.ensureVisible(finder.first);
  await _settle(tester);
}

/// Taps the summary of every closed disclosure until none is closed.
Future<void> _openDisclosures(WidgetTester tester) async {
  for (int round = 0; round < 20; round++) {
    final Finder closed = find.byWidgetPredicate(
      (Widget w) => w is MarkdownInteractiveAction && w.expanded == false,
    );
    if (closed.evaluate().isEmpty) {
      return;
    }
    await tester.ensureVisible(closed.first);
    await _settle(tester);
    await tester.tap(closed.first);
    await _settle(tester);
  }
  fail('a disclosure stayed closed');
}

/// Checks the figures of section 10 under GitHub's tag set: no card, and
/// each image and caption below the one written before it.
void _expectGithubFigures(WidgetTester tester) {
  expect(_figureCard(), findsNothing);
  Rect? previous;
  String previousName = '';
  for (final ({String? image, String? caption}) part in _showcaseParts) {
    final String name = part.image ?? part.caption!;
    final Rect rect = tester.getRect(
      part.image != null
          ? find.byKey(ValueKey<String>(part.image!)).first
          : _leafContaining(part.caption!).first,
    );
    if (previous != null) {
      expect(
        rect.top,
        greaterThanOrEqualTo(previous.bottom),
        reason: '"$name" is drawn below "$previousName"',
      );
    }
    previous = rect;
    previousName = name;
  }
}

// --- The checks. ------------------------------------------------------------

/// The view that does not scroll: the whole document, its disclosures as
/// written and then opened.
Future<void> _checkWholeDocument(
  WidgetTester tester,
  _Configuration configuration,
) async {
  final MarkdownDocument document = const MarkdownEngine().parse(
    _source,
    options: configuration.options,
  );
  final String rendered = document.toPlainText(
    style: MarkdownTextStyle.rendered,
  );
  final FocusNode focus = FocusNode();
  addTearDown(focus.dispose);
  await _pumpView(
    tester,
    configuration,
    dark: configuration.dark,
    scrollable: false,
    focus: focus,
  );

  // Mutation: draw a `<picture>`'s light source whatever the brightness.
  expect(
    _requests['Picture element'],
    configuration.dark ? 'showcase/blue.png' : 'showcase/gradient.png',
  );

  // A closed disclosure's body is copied (render_options.dart, the rendered
  // copy contract).
  final String closedCopy = await _selectAllCopy(tester, focus);
  await _openDisclosures(tester);
  final String openCopy = await _selectAllCopy(tester, focus);
  expect(openCopy, rendered);
  expect(closedCopy, openCopy);

  // Mutation: count the nodes whose role is a column header, as a table's
  // header cells are, with the nodes that have a heading level (red on the
  // tables of sections 6, 7 and 10).
  expect(_headingLevels(tester), <int>[
    for (final MarkdownOutlineItem item in document.outline) item.level,
  ]);

  if (configuration.options == showcaseOptions && configuration.width == 900) {
    if (!configuration.dark && !configuration.rtl) {
      // The engine tag set draws the five figures of section 10 as cards.
      expect(_figureCard(), findsNWidgets(5));
    }
  }
  if (configuration.options != showcaseOptions) {
    // Mutations: build a figure card under `.github()` (put `figure` and
    // `figcaption` back in GitHub's tag set); draw an HTML block's blocks
    // out of their source order (a caption lands after the images written
    // after it).
    _expectGithubFigures(tester);
  }

  if (configuration.themeSwitch) {
    await _pumpView(
      tester,
      configuration,
      dark: true,
      scrollable: false,
      focus: focus,
    );
    // Mutation: keep a block's light text style across a theme change.
    final Color? dark = _theme(dark: true).headingTextStyle(2).color;
    for (final MarkdownOutlineItem item in document.outline.where(
      (MarkdownOutlineItem item) => item.level == 2,
    )) {
      final Iterable<Widget> leaves = tester.widgetList(
        _leafDrawing(item.text),
      );
      expect(leaves, isNotEmpty, reason: item.text);
      for (final Widget leaf in leaves) {
        expect(_leafColour(leaf), dark, reason: item.text);
      }
    }
    expect(_requests['Picture element'], 'showcase/blue.png');
    expect(await _selectAllCopy(tester, focus), openCopy);
  }
}

/// The focus name of the section-17 link to [target].
String _jumpLinkFocus(String target) => 'link:#$target\u0000:0';

/// Tab from the start of the scrolling view, [configuration]'s, reaches the
/// section-17 links in source order, one stop per link, through the rows the
/// view has not built yet, and Enter on the last one scrolls its target, a
/// heading inside a closed disclosure, into the view and opens it.
///
/// Mutation: make the link focus skip the links inside list items (the walk
/// misses section 17).
Future<void> _checkTabWalk(
  WidgetTester tester,
  _Configuration configuration,
) async {
  final List<String> wanted = <String>[
    for (final String target in _jumpTargets) _jumpLinkFocus(target),
  ];
  final List<String?> stops = <String?>[];
  for (int press = 0; press < 1000 && !stops.contains(wanted.last); press++) {
    await tester.sendKeyEvent(LogicalKeyboardKey.tab);
    await _settle(tester);
    final String? name = FocusManager.instance.primaryFocus?.debugLabel;
    if (stops.isNotEmpty && name == stops.first) {
      break;
    }
    stops.add(name);
  }
  final int first = stops.indexOf(wanted.first);
  expect(first, isNot(-1), reason: 'the stops reached: $stops');
  expect(stops.sublist(first), wanted);

  await tester.sendKeyEvent(LogicalKeyboardKey.enter);
  await _settle(tester);
  await _drawDiagrams(tester);
  final Finder heading = _leafDrawing('A heading inside a closed disclosure');
  expect(heading, findsOneWidget);
  final Rect view = tester.getRect(find.byType(MarkdownView));
  final Rect target = tester.getRect(heading);
  expect(view.top <= target.top && target.bottom <= view.bottom, isTrue);
}

/// The default scrolling view, driven through a controller.
Future<void> _checkScrollingView(
  WidgetTester tester,
  _Configuration configuration,
) async {
  final MarkdownDocument document = const MarkdownEngine().parse(
    _source,
    options: configuration.options,
  );
  final MarkdownController controller = MarkdownController();
  addTearDown(controller.dispose);
  await tester.pumpWidget(const SizedBox());
  await _pumpView(
    tester,
    configuration,
    dark: configuration.dark,
    scrollable: true,
    controller: controller,
  );

  await _checkTabWalk(tester, configuration);
  await tester.pumpWidget(const SizedBox());
  await _pumpView(
    tester,
    configuration,
    dark: configuration.dark,
    scrollable: true,
    controller: controller,
  );

  // Find matches each section heading's text, written as find's text writes
  // it: a soft break is a space.
  for (final MarkdownOutlineItem item in document.outline.where(
    (MarkdownOutlineItem item) => item.level == 2,
  )) {
    expect(
      controller.find(item.text.replaceAll('\n', ' ')),
      isNotEmpty,
      reason: item.text,
    );
  }

  // Mutations: stop registering `<a name>` anchors (the named anchor answers
  // false); skip revealCollapsed for an HTML `<details>` (the last target's
  // disclosure stays closed).
  for (final String target in _jumpTargets) {
    final Future<bool> jumped = controller.scrollToAnchor(
      target,
      revealCollapsed: true,
      duration: Duration.zero,
    );
    await _settle(tester);
    expect(await jumped, isTrue, reason: target);
  }
  await _drawDiagrams(tester);
  expect(_leafDrawing('A heading inside a closed disclosure'), findsOneWidget);

  // The tooltips of the link title of section 4, the image title of
  // section 9 and the abbreviations of section 12. Mutations: record no
  // titled range for a link with no action (the link's title is absent);
  // draw an image without its title.
  final Set<String> tooltips = <String>{};
  for (final (String anchor, String text) in <(String, String)>[
    ('4-links', 'link with title'),
    ('9-images', 'A local image with a title'),
    ('12-definition-lists-abbreviations-and-emoji', 'maintained by the W3C'),
  ]) {
    final Future<bool> toSection = controller.scrollToAnchor(
      anchor,
      duration: Duration.zero,
    );
    await _settle(tester);
    expect(await toSection, isTrue, reason: anchor);
    await _scrollTo(tester, _leafContaining(text));
    await _decodeImages(tester);
    tooltips.addAll(_tooltips(tester));
  }
  expect(
    tooltips,
    containsAll(<String>[
      'The title',
      'A title',
      'HyperText Markup Language',
      'World Wide Web Consortium',
    ]),
  );

  // The Copy control of the code block inside the alert of section 6
  // copies the fence's source.
  final Future<bool> toAlerts = controller.scrollToAnchor(
    '6-block-quotes-and-alerts',
    duration: Duration.zero,
  );
  await _settle(tester);
  expect(await toAlerts, isTrue);
  final Finder alertTitle = _leafContaining('An alert holding display math');
  await _scrollTo(tester, alertTitle);
  await _drawDiagrams(tester);
  final double alertTop = tester.getRect(alertTitle.first).top;
  final MarkdownTextLeaf code =
      (Set<RenderObject>.identity()..addAll(tester.allRenderObjects))
          .whereType<MarkdownTextLeaf>()
          .where(
            (MarkdownTextLeaf leaf) =>
                leaf.leafText.contains('void main() {}') &&
                (leaf as RenderBox).localToGlobal(Offset.zero).dy > alertTop,
          )
          .reduce(
            (MarkdownTextLeaf a, MarkdownTextLeaf b) =>
                (a as RenderBox).localToGlobal(Offset.zero).dy <=
                    (b as RenderBox).localToGlobal(Offset.zero).dy
                ? a
                : b,
          );
  final double codeTop = (code as RenderBox).localToGlobal(Offset.zero).dy;
  final Finder copy = find.byWidgetPredicate(
    (Widget w) =>
        w is MarkdownInteractiveAction && w.semanticLabel == 'Copy code',
  );
  Element? nearest;
  for (final Element element in copy.evaluate()) {
    final double top = tester.getRect(find.byWidget(element.widget)).top;
    if (top < codeTop &&
        top > alertTop &&
        (nearest == null ||
            top > tester.getRect(find.byWidget(nearest.widget)).top)) {
      nearest = element;
    }
  }
  expect(nearest, isNotNull);
  _copied = null;
  await tester.tap(find.byWidget(nearest!.widget));
  await tester.pump();
  expect(_copied, 'void main() {}\n');
  await tester.pump(
    _theme(dark: configuration.dark).chromeMetrics.codeCopyFeedbackDuration,
  );
  await _settle(tester);

  // Mutation: set `diagramViewer: false` in the harness (no Expand control).
  for (final String marker in <String>['N[Alert]', 'A[One]']) {
    final Finder diagram = find.byWidgetPredicate(
      (Widget w) =>
          w is BuiltInMermaidDiagram && w.node.literal.contains(marker),
    );
    await _scrollTo(tester, diagram);
    await _drawDiagrams(tester);
    final TestGesture mouse = await tester.createGesture(
      kind: PointerDeviceKind.mouse,
    );
    await mouse.addPointer(location: Offset.zero);
    final Rect card = tester.getRect(diagram);
    await mouse.moveTo(card.center);
    await tester.pump();
    final Finder expand = find.descendant(
      of: diagram,
      matching: find.bySemanticsLabel('Expand diagram'),
    );
    expect(expand, findsOneWidget, reason: marker);
    await tester.tap(expand);
    await _settle(tester);
    expect(find.byKey(debugExpandedMermaidSurfaceKey), findsOneWidget);
    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await _settle(tester);
    expect(find.byKey(debugExpandedMermaidSurfaceKey), findsNothing);
    await mouse.removePointer();
  }
}

void main() {
  for (final _Configuration configuration in _configurations) {
    testWidgets('the showcase at ${configuration.name}', (
      WidgetTester tester,
    ) async {
      await _prepare(tester, configuration.width);
      await _checkWholeDocument(tester, configuration);
      if (configuration.options == showcaseOptions) {
        await _checkScrollingView(tester, configuration);
      }
    });
  }

  testWidgets('the showcase under .githubComment() draws no figure card and '
      'each figure part below the one written before it', (
    WidgetTester tester,
  ) async {
    await _prepare(tester, 900);
    await _pumpView(
      tester,
      _configuration('900 light', width: 900),
      dark: false,
      scrollable: false,
      options: const MarkdownOptions.githubComment(),
    );
    _expectGithubFigures(tester);
  });
}
