import 'dart:io';
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart' show RenderRepaintBoundary;
import 'package:flutter/services.dart'
    show FontLoader, LogicalKeyboardKey, PhysicalKeyboardKey, rootBundle;
import 'package:flutter_test/flutter_test.dart';
import 'package:markdown_engine/markdown_engine.dart'
    show BlockQuoteNode, ListNode, MarkdownDocument;
import 'package:markdown_engine_flutter/markdown_engine_flutter.dart';
import 'package:markdown_engine_flutter/src/block_anchor_registry.dart'
    show MarkdownBlockAnchor, MarkdownRowDecorationAnchor;
import 'package:markdown_engine_flutter/src/built_in_mermaid.dart'
    show BuiltInMermaidDiagram, debugExpandedMermaidSurfaceKey;
import 'package:markdown_engine_flutter/src/table_span_layout.dart'
    show MarkdownTable, MarkdownTableUnit;
import 'package:tex_math_flutter/tex_math_flutter.dart'
    show TexMath, TexMathErrorWidget;
import 'package:vector_graphics/vector_graphics.dart' show VectorGraphic;

import 'support/png_data_url.dart';

bool _goldenFontsLoaded = false;

Future<void> _ensureGoldenFontsLoaded(WidgetTester tester) async {
  if (_goldenFontsLoaded) {
    return;
  }
  await tester.runAsync(() async {
    final ByteData mathFontBytes = await rootBundle.load(
      'packages/tex_math_flutter/assets/fonts/NewCMMath-Regular.otf',
    );
    final FontLoader mathFontLoader = FontLoader('NewCMMath')
      ..addFont(Future<ByteData>.value(mathFontBytes));
    await mathFontLoader.load();

    final Directory? materialFontsDir = _locateFlutterMaterialFontsDir();
    if (materialFontsDir != null) {
      Future<ByteData?> readFontBytes(String fileName) async {
        final File file = File('${materialFontsDir.path}/$fileName');
        if (!file.existsSync()) {
          return null;
        }
        final Uint8List bytes = await file.readAsBytes();
        return ByteData.sublistView(bytes);
      }

      final ByteData? regular = await readFontBytes('Roboto-Regular.ttf');
      final ByteData? bold = await readFontBytes('Roboto-Bold.ttf');
      final ByteData? italic = await readFontBytes('Roboto-Italic.ttf');
      final ByteData? boldItalic = await readFontBytes('Roboto-BoldItalic.ttf');

      Future<void> loadFamily(
        String family, {
        bool includeVariants = true,
      }) async {
        final FontLoader loader = FontLoader(family);
        if (regular != null) {
          loader.addFont(Future<ByteData>.value(regular));
        }
        if (includeVariants) {
          if (bold != null) {
            loader.addFont(Future<ByteData>.value(bold));
          }
          if (italic != null) {
            loader.addFont(Future<ByteData>.value(italic));
          }
          if (boldItalic != null) {
            loader.addFont(Future<ByteData>.value(boldItalic));
          }
        }
        await loader.load();
      }

      if (regular != null) {
        await loadFamily('Roboto');
        await loadFamily('Helvetica');
        await loadFamily('Menlo', includeVariants: false);
        await loadFamily('monospace', includeVariants: false);
      }
    }
  });
  _goldenFontsLoaded = true;
}

Directory? _locateFlutterMaterialFontsDir() {
  final String? envRoot = Platform.environment['FLUTTER_ROOT'];
  if (envRoot != null && envRoot.isNotEmpty) {
    final Directory candidate = Directory(
      '$envRoot/bin/cache/artifacts/material_fonts',
    );
    if (candidate.existsSync()) {
      return candidate;
    }
  }

  Directory current = File(Platform.resolvedExecutable).parent;
  for (int i = 0; i < 10; i++) {
    final Directory candidate = Directory(
      '${current.path}/bin/cache/artifacts/material_fonts',
    );
    if (candidate.existsSync()) {
      return candidate;
    }
    final Directory directCandidate = Directory(
      '${current.path}/cache/artifacts/material_fonts',
    );
    if (directCandidate.existsSync()) {
      return directCandidate;
    }
    final Directory parent = current.parent;
    if (parent.path == current.path) {
      break;
    }
    current = parent;
  }
  return null;
}

Future<void> _expectGolden(
  Finder finder,
  String goldenPath, {
  double? precisionTolerance,
}) async {
  final double tolerance =
      precisionTolerance ?? (Platform.isMacOS ? 0.02 : 0.06);
  final GoldenFileComparator previous = goldenFileComparator;
  if (previous is! LocalFileComparator) {
    await expectLater(finder, matchesGoldenFile(goldenPath));
    return;
  }
  goldenFileComparator = _TolerantGoldenFileComparator(
    previous.basedir.resolve('golden_rendering_test.dart'),
    precisionTolerance: tolerance,
  );
  try {
    await expectLater(finder, matchesGoldenFile(goldenPath));
  } finally {
    goldenFileComparator = previous;
  }
}

Future<void> _pumpGoldenDocument(
  WidgetTester tester, {
  required String markdown,
  required Size viewportSize,
  required bool isDark,
  MarkdownOptions options = const MarkdownOptions.extended(),
  TextDirection textDirection = TextDirection.ltr,
  MarkdownController? controller,
  MarkdownRenderOptions renderOptions = const MarkdownRenderOptions(),
  MarkdownBlockDecorations? blockDecorations,
  EdgeInsetsGeometry padding = const EdgeInsets.all(20.0),
  MarkdownDocument? document,
  String? codeFontFamily,
}) async {
  tester.view.physicalSize = viewportSize;
  tester.view.devicePixelRatio = 1.0;
  addTearDown(tester.view.reset);

  await _ensureGoldenFontsLoaded(tester);
  await tester.runAsync(MarkdownBuiltInRenderers.warmUp);

  final Color canvasColor = isDark
      ? const Color(0xFF0B1120)
      : const Color(0xFFFFFFFF);
  final MarkdownThemeData mdTheme = isDark
      ? MarkdownThemeData.dark(
          fontSize: 15.0,
          blockSpacing: 10.0,
          codeFontFamily: codeFontFamily,
        )
      : MarkdownThemeData.light(
          fontSize: 15.0,
          blockSpacing: 10.0,
          codeFontFamily: codeFontFamily,
        );

  Widget body = RepaintBoundary(
    key: const Key('golden-root'),
    child: Container(
      width: viewportSize.width,
      height: viewportSize.height,
      color: canvasColor,
      child: DefaultTextStyle(
        style: TextStyle(
          fontFamily: 'Roboto',
          fontFamilyFallback: const <String>['NewCMMath'],
          fontSize: mdTheme.fontSize,
          color: mdTheme.foreground,
        ),
        child: MarkdownTheme(
          data: mdTheme,
          child: document != null
              ? MarkdownView.document(
                  document: document,
                  controller: controller,
                  renderOptions: renderOptions,
                  selectable: false,
                  padding: padding,
                  blockDecorations: blockDecorations,
                )
              : MarkdownView(
                  markdown,
                  options: options,
                  controller: controller,
                  renderOptions: renderOptions,
                  selectable: false,
                  padding: padding,
                  blockDecorations: blockDecorations,
                  delegates: const MarkdownBuilderDelegates(
                    imagePolicy: MarkdownImagePolicy.ask,
                  ),
                ),
        ),
      ),
    ),
  );
  if (textDirection == TextDirection.rtl) {
    body = Directionality(textDirection: textDirection, child: body);
  }

  await tester.pumpWidget(
    MaterialApp(
      debugShowCheckedModeBanner: false,
      theme: ThemeData(
        brightness: isDark ? Brightness.dark : Brightness.light,
        fontFamily: 'Roboto',
        fontFamilyFallback: const <String>['NewCMMath'],
        platform: TargetPlatform.macOS,
        useMaterial3: true,
      ),
      home: Scaffold(backgroundColor: canvasColor, body: body),
    ),
  );
  await tester.pumpAndSettle();
  expect(tester.takeException(), isNull);
}

/// A bar three pixels wide in the start padding, beside each decorated
/// block.
void _gutterBar(Canvas canvas, MarkdownBlockDecorationDetails d) {
  final double x = d.textDirection == TextDirection.ltr
      ? d.rowStart - 8.0
      : d.rowStart + 5.0;
  canvas.drawRect(
    Rect.fromLTRB(x, d.rect.top, x + 3.0, d.rect.bottom),
    Paint()..color = const Color(0xFF3B82F6),
  );
}

const String _gutterGoldenMarkdown = '''
A top-level paragraph with a bar beside it, long enough to wrap onto a second line.

> A quoted paragraph without a bar.
>
> A second quoted paragraph with a bar.

- First item
- Second item with a bar
- Third item
''';

const String _wrappedBlocksGoldenMarkdown = r'''
<h1 align="center">

First line of the heading

Second line of the heading

</h1>

<a href="https://example.com">

First paragraph of the link

Second paragraph of the link

```dart
final String what = 'code in the link';
```

$$
a^2 + b^2 = c^2
$$

| Link | Table |
| - | - |
| A cell | Another |

</a>

<b>

First bold paragraph

- A bold list item

```dart
final String what = 'code in the bold element';
```

$$
a^2 + b^2 = c^2
$$

| Bold element | Table |
| - | - |
| A cell | Another |

</b>

> <a href="https://example.com">
>
> First paragraph of the quoted link
>
> Second paragraph of the quoted link
>
> ```dart
> final String what = 'code in the quoted link';
> ```
>
> </a>

- <h3>

  First line of the item's heading

  Second line of the item's heading

  </h3>

Plain text after them.
''';

const String _headingRoundParagraphsGoldenMarkdown = r'''
Text above the heading.

<h2>

First line of the heading

Second line of the heading

</h2>

Text below its rule.

<h2>A lead line

Second line after the lead

</h2>

> <h2>
>
> First line in the quote
>
> Second line in the quote
>
> </h2>

- <h2>

  First line in the item

  Second line in the item

  </h2>

An empty heading keeps its rule.

<h2></h2>

A note[^note].

[^note]:
    <h2>

    First line in the note

    Second line in the note

    </h2>
''';

const String _wrappedFootnoteBlocksGoldenMarkdown = r'''
Notes that end in a heading[^heading][^heading], a link[^link], a bold element[^bold], centred text[^centre] and plain text[^plain].

[^heading]:
    <h3>

    First line of the note's heading

    Second line of the note's heading

    </h3>

[^link]:
    <a href="https://example.com">

    First paragraph of the note's link

    Second paragraph of the note's link

    </a>

[^bold]:
    <b>

    First bold paragraph of the note

    Second bold paragraph of the note

    </b>

[^centre]:
    <div align="center">

    First centred paragraph

    Second centred paragraph

    </div>

[^plain]:
    First plain paragraph

    Second plain paragraph
''';

const String _kitchenSinkGoldenMarkdown = r'''
---
title: Kitchen Sink Parity Suite
version: 0.1.0
tags: [commonmark, gfm, math, mermaid]
---

# Kitchen Sink H1 with Inline Math $E = mc^2$ {#top}

## Heading H2 · ### H3 · Styling

Prose with *emphasis*, **strong**, ~~strike~~, ==highlight==, H~2~O, 2^10^, <kbd>Cmd</kbd>+<kbd>K</kbd>, inline `code`, <u>underline</u>, <small>small</small>, <q>quoted</q>, and AST abbreviation.

Inline math $e^{i\pi}+1=0$ and \(\frac{a+b}{2}\) align cleanly on the baseline[^1].

$$
\int_{-\infty}^{\infty} e^{-x^2}\,dx = \sqrt{\pi}
$$

```mermaid
flowchart LR
  Source["Markdown"] --> Parser["Pure-Dart AST"]
  Parser --> Math["TexMath"]
  Parser --> Diagram["VectorGraphic"]
```

| Module | Inline Math | Link | Role |
| :--- | :---: | :---: | ---: |
| `tex_math_flutter` | $\sum_{k=1}^n k$ | [Top](#top) | **OpenType** |
| `pele_dart` | $O(\|V\|+\|E\|)$ | [Docs](https://dart.dev) | *Vector* |

> Quoted checklist with nested lists:
> 1. Ordered parent item
>    - [x] Checked nested task item
>    - [ ] Unchecked nested task item

---

> [!NOTE]
> Informational callout block.

> [!TIP]
> Helpful keyboard hint: <kbd>Cmd</kbd>+<kbd>C</kbd>.

> [!WARNING]
> Check `SourceSpan` ranges before editing.

<details open>
<summary>Open `<details open>` block with math $\alpha + \beta$</summary>

Nested Markdown inside an expanded disclosure block.

</details>

<details>
<summary>Closed `<details>` disclosure block</summary>

Hidden body content.

</details>

<div align="center">

### Centered Alignment Block (`AlignedBlockNode`)

</div>

<figure>

```dart
final doc = const MarkdownEngine().parse(r'Hello $x^2$');
```

<figcaption>Figure 1: Code block inside <code>&lt;figure&gt;</code> container.</figcaption>
</figure>

`Definition Term`
: Structured definition list item rendered via `DefinitionListNode`.

Security links: [Allowed HTTPS](https://dart.dev) · [Blocked JS](javascript:alert(1))

![Remote Diagram Preview](https://example.com/diagram.png)

*[AST]: Abstract Syntax Tree

[^1]: Footnote definition linked from prose.
''';

const String _tablesAlertsDetailsGoldenMarkdown = r'''
# Tables, Alerts & Disclosure Blocks

This view verifies **GFM table column alignments**, **all five GitHub alerts**, nested lists inside blockquotes, and open/closed `<details>` containers.

## Aligned GFM Table

| Component | Alignment & Formula | Link Target | Status |
| :--- | :---: | :---: | ---: |
| **Parser Core** | $O(N)$ linear pass | [Spec](https://commonmark.org) | `100%` |
| **Math Layout** | $x = \frac{-b \pm \sqrt{b^2-4ac}}{2a}$ | [Top](#tables-alerts--disclosure-blocks) | **Active** |
| **URL Gate** | ~~`javascript:`~~ blocked | [Blocked](javascript:alert(1)) | Safe |

## All Five GitHub Alert Callouts

> [!NOTE]
> Contextual note callout with inline `code` and subtle accent border.

> [!TIP]
> Press <kbd>Cmd</kbd>+<kbd>K</kbd> to jump quickly between sections.

> [!IMPORTANT]
> Required architectural invariant: keep pure-Dart core free of `dart:ui`.

> [!WARNING]
> Remote images remain gated under `MarkdownImagePolicy.ask` until approved.

> [!CAUTION]
> Untrusted URI schemes like `vbscript:` or `data:` are non-interactive.

## Nested Blockquote Lists & Collapsible Details

> Review checklist inside a blockquote:
> 1. Verify header alignment and zebra striping
>    - [x] Left, center, and right aligned cells
>    - [ ] Optional theme override verification

<details open>
<summary>Expanded `<details open>` container</summary>

Supports **nested formatting**, ==highlighted spans==, and inline math $\alpha^2 + \beta^2 = \gamma^2$ seamlessly.

</details>

<details>
<summary>Collapsed `<details>` container</summary>

Hidden until expanded.

</details>
''';

const String _mathAndMermaidGoldenMarkdown = r'''
# OpenType Math & Mermaid Showcase

## Inline Baseline Alignment with $E = mc^2$ in Heading

Prose with inline dollar math $e^{i\pi} + 1 = 0$, parenthesis math \(x = \frac{-b \pm \sqrt{b^2 - 4ac}}{2a}\), and summations $\sum_{k=1}^{n} k = \frac{n(n+1)}{2}$ aligned to the alphabetic baseline.

| Expression | Inline Formula | Meaning |
| :--- | :---: | ---: |
| Gaussian | $\int_{-\infty}^{\infty} e^{-x^2}\,dx = \sqrt{\pi}$ | Normalizing constant |
| Taylor | $e^x = \sum_{n=0}^{\infty} \frac{x^n}{n!}$ | Exponential series |

## Display Equations (Integrals, Fractions & Matrices)

$$
\int_{0}^{\infty} \frac{x^3}{e^x - 1}\,dx = \frac{\pi^4}{15}, \qquad R(\theta) = \begin{pmatrix} \cos\theta & -\sin\theta \\ \sin\theta & \cos\theta \end{pmatrix}
$$

## Vector Mermaid Diagrams (`pele_dart` + `vector_graphics`)

```mermaid
flowchart LR
  Input["TeX & Markdown"] --> AST["Immutable AST"]
  AST --> Math["NewCMMath Paths"]
  AST --> SVG["VectorGraphic"]
```

```mermaid
sequenceDiagram
  participant User
  participant Engine
  participant Canvas
  User->>Engine: Markdown + LaTeX
  Engine-->>Canvas: DisplayList + Vector
```

## Graceful Invalid LaTeX & Mermaid Fallbacks

Broken inline $\frac{1}{$ recovers cleanly alongside prose.

$$
\unknowncommandxyz{1}
$$

```mermaid
invalid_diagram_header
  A --> B
```
''';

Future<void> _decodeGoldenImages(WidgetTester tester) async {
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
  await tester.pumpAndSettle();
}

String _buildInlineImagesVAlignGoldenMarkdown() {
  final String ref = pngDataUrl(0x3B, 0x82, 0xF6);
  final String accent = pngDataUrl(0xEF, 0x44, 0x44);
  final String teal = pngDataUrl(0x14, 0xB8, 0xA6);
  return '''
# Inline Image Vertical Alignment

baseline & bottom: <img src="$accent" width="20" height="20" align="baseline" alt="baseline"> <img src="$teal" width="20" height="20" align="bottom" alt="bottom"> <img src="$ref" width="56" height="56" alt="ref"> text

texttop: <img src="$accent" width="16" height="16" align="texttop" alt="texttop"> <img src="$ref" width="56" height="56" alt="ref"> text

middle & center: <img src="$accent" width="20" height="20" align="middle" alt="middle"> <img src="$teal" width="20" height="20" align="center" alt="center"> <img src="$ref" width="56" height="56" alt="ref"> text

absmiddle & abscenter: <img src="$accent" width="20" height="20" align="absmiddle" alt="absmiddle"> <img src="$teal" width="20" height="20" align="abscenter" alt="abscenter"> <img src="$ref" width="56" height="56" alt="ref"> text

top & absbottom: <img src="$accent" width="20" height="20" align="top" alt="top"> <img src="$teal" width="20" height="20" align="absbottom" alt="absbottom"> <img src="$ref" width="56" height="56" alt="ref"> text

top then absbottom: <img src="$accent" width="56" height="56" align="top" alt="top80"> <img src="$teal" width="84" height="84" align="absbottom" alt="bot120"> text

absbottom then top: <img src="$teal" width="84" height="84" align="absbottom" alt="bot120"> <img src="$accent" width="56" height="56" align="top" alt="top80"> text
''';
}

/// One paragraph in a narrow column whose scripts, footnote references and
/// abbreviations are text in its run, so its lines break between words only.
const String _inlineTextRunGoldenMarkdown = '''
Water is H<sub>2</sub>O and energy is mc<sup>2</sup>, written H~2~O and x^2^ in the extended syntax, while <abbr title="HyperText Markup Language">HTML</abbr> and the AST abbreviation are dotted text that wraps with its neighbours[^1] across a narrow column[^note].

*[AST]: Abstract Syntax Tree

[^1]: First note.

[^note]: Second note with a raised x<sup>2</sup> inside.
''';

String _buildFootnoteImageLastGoldenMarkdown() {
  final String image = pngDataUrl(0x3B, 0x82, 0xF6, width: 48, height: 32);
  return '''
# Footnote Back-Links

An image-only note[^img] cited twice[^img], a note ending in code[^code], and an empty note[^empty].

[^img]: ![]($image)

[^code]: The note ends in a code block.

    ```text
    code
    ```

[^empty]:
''';
}

/// Bullet lists inside footnotes, which draw as inline blocks: a nested list
/// on its parent item's line beside an adjacent list with the back-link after
/// them, a two-item list with the back-link on its last line, a list inside a
/// quote, an ordered list that stays a block, and a list as wide as the
/// column.
const String _footnoteInlineBlockListsGoldenMarkdown = '''
# Footnote Lists

Nested and adjacent[^nested], two items[^two], a quote[^quote], an ordered list[^ordered] and a wide item[^wide].

[^nested]: - first
      - nested

    * beside

[^two]: - one
    - two

[^quote]: > - quoted

[^ordered]: 1. ordered one
    2. ordered two

[^wide]: - a long item that is wide enough to take the whole column and wrap onto a second line
''';

const String _rtlDirectionalGoldenMarkdown = r'''
# RTL Directional Layout Showcase

## Blockquotes, Alerts & Lists

> Single-paragraph blockquote bar mirrors to the right edge.

> Multi-block blockquote paragraph one.
>
> Multi-block blockquote paragraph two.

> [!IMPORTANT]
> Callout accent border and trailing corner radii mirror in RTL.

99. Ninety-nine ordered item
100. One hundred ordered item

- Unordered bullet item
  - Nested unordered bullet item

- [x] Completed task item
- [ ] Incomplete task item

| Left | Unaligned | Centered | Right |
| :--- | --- | :---: | ---: |
| L | U | C | R |
| Wide left | Wide unaligned | Wide center | Wide right |

<details>
<summary>Closed disclosure uses left-pointing chevron</summary>

Hidden body.

</details>

<details open>
<summary>Open disclosure uses down-pointing chevron</summary>

Visible disclosure body.

</details>

Term Label
: Definition body indented from the right edge[^1].

[^1]: Footnote definition with right-side gutter and inline back-link.
''';

const String _mermaidViewerMultiRankMarkdown = '''
```mermaid
flowchart LR
  R0A[A0] --> R0B[B0] --> R0C[C0] --> R0D[D0] --> R0E[E0]
  R1A[A1] --> R1B[B1] --> R1C[C1] --> R1D[D1] --> R1E[E1]
  R2A[A2] --> R2B[B2] --> R2C[C2] --> R2D[D2] --> R2E[E2]
```
''';

const String _mermaidViewerCompactMarkdown = '''
```mermaid
flowchart LR
  N0 --> N1 --> N2 --> N3 --> N4 --> N5 --> N6 --> N7 --> N8 --> N9
```
''';

const String _htmlTablesAndListsGoldenMarkdown = '''
# HTML Tables, Captions & Mixed-Tightness Lists

<table>
  <caption>Quarterly feature rollout summary</caption>
  <thead>
    <tr>
      <th>Track</th>
      <th colspan="2">Deliverables</th>
      <th>Status</th>
    </tr>
  </thead>
  <tbody>
    <tr>
      <td rowspan="2">Core Layout</td>
      <td colspan="2">
        <p>Automatic column widths with multi-row cells.</p>
        <ul>
          <li>Two-pass row height distribution</li>
          <li>Starting-row slot fill without interior borders</li>
        </ul>
      </td>
      <td>Ready</td>
    </tr>
    <tr>
      <td>Block Cells</td>
      <td><pre><code>tableOverflowBox(shrinkToFit)</code></pre></td>
      <td>Verified</td>
    </tr>
    <tr>
      <td>Captions</td>
      <td colspan="2">Centred inside the table unit directly above the grid.</td>
      <td>Active</td>
    </tr>
  </tbody>
</table>

## Mixed-Tightness HTML List

<ul>
  <li><p>First loose paragraph item with paragraph spacing.</p></li>
  <li>Second tight bare item directly below the loose item.</li>
  <li>Third tight bare item spaced tightly from the second.</li>
  <li><p>Fourth loose paragraph item restoring paragraph spacing.</p></li>
</ul>
''';

Future<void> _expectMermaidViewerGolden(
  WidgetTester tester, {
  required bool isDark,
  required String goldenPath,
}) async {
  tester.view.devicePixelRatio = 1.0;
  addTearDown(tester.view.reset);

  FocusManager.instance.highlightStrategy =
      FocusHighlightStrategy.alwaysTraditional;
  addTearDown(() {
    FocusManager.instance.highlightStrategy = FocusHighlightStrategy.automatic;
  });

  await _ensureGoldenFontsLoaded(tester);
  await tester.runAsync(MarkdownBuiltInRenderers.warmUp);

  final Color canvasColor = isDark
      ? const Color(0xFF0B1120)
      : const Color(0xFFFFFFFF);
  final MarkdownThemeData mdTheme = isDark
      ? const MarkdownThemeData.dark(
          fontSize: 15.0,
          blockSpacing: 10.0,
          fontFamily: 'Roboto',
        )
      : const MarkdownThemeData.light(
          fontSize: 15.0,
          blockSpacing: 10.0,
          fontFamily: 'Roboto',
        );

  ThemeData appTheme() => ThemeData(
    brightness: isDark ? Brightness.dark : Brightness.light,
    fontFamily: 'Roboto',
    fontFamilyFallback: const <String>['NewCMMath'],
    platform: TargetPlatform.macOS,
    useMaterial3: true,
  );

  bool hasFocusInside(Finder finder) {
    final FocusNode? primary = FocusManager.instance.primaryFocus;
    if (primary == null || primary.context == null) {
      return false;
    }
    final Element target = tester.element(finder);
    if (primary.context == target) {
      return true;
    }
    bool found = false;
    primary.context!.visitAncestorElements((Element ancestor) {
      if (ancestor == target) {
        found = true;
        return false;
      }
      return true;
    });
    return found;
  }

  Future<void> focusDiagramByTab() async {
    final Finder diagram = find.byType(BuiltInMermaidDiagram);
    for (int i = 0; i < 3 && !hasFocusInside(diagram); i++) {
      await tester.sendKeyEvent(LogicalKeyboardKey.tab);
      await tester.pump();
    }
    expect(hasFocusInside(diagram), isTrue);
  }

  Future<ui.Image> captureBoundary(Key key) async {
    final RenderRepaintBoundary boundary = tester
        .renderObject<RenderRepaintBoundary>(find.byKey(key));
    final ui.Image? image = await tester.runAsync<ui.Image>(
      () => boundary.toImage(pixelRatio: 1.0),
    );
    expect(image, isNotNull);
    addTearDown(image!.dispose);
    return image;
  }

  // Scene 1 (420x300): focused inline wide flowchart, zoomed two steps and
  // panned right, showing focus ring and full layout (top-end [Expand, Copy]
  // plus bottom-end 3x3 pad).
  const Key scene1Key = Key('mermaid-viewer-scene-1');
  tester.view.physicalSize = const Size(420.0, 300.0);
  await tester.pumpWidget(
    MaterialApp(
      debugShowCheckedModeBanner: false,
      theme: appTheme(),
      home: Scaffold(
        backgroundColor: canvasColor,
        body: RepaintBoundary(
          key: scene1Key,
          child: Container(
            width: 420.0,
            height: 300.0,
            color: canvasColor,
            child: DefaultTextStyle(
              style: TextStyle(
                fontFamily: 'Roboto',
                fontFamilyFallback: const <String>['NewCMMath'],
                fontSize: mdTheme.fontSize,
                color: mdTheme.foreground,
              ),
              child: MarkdownTheme(
                data: mdTheme,
                child: const MarkdownView(
                  _mermaidViewerMultiRankMarkdown,
                  selectable: false,
                  scrollable: false,
                  padding: EdgeInsets.all(16.0),
                ),
              ),
            ),
          ),
        ),
      ),
    ),
  );
  await tester.pumpAndSettle();
  await focusDiagramByTab();
  await tester.sendKeyEvent(
    LogicalKeyboardKey.add,
    physicalKey: PhysicalKeyboardKey.equal,
  );
  await tester.pump();
  await tester.sendKeyEvent(
    LogicalKeyboardKey.add,
    physicalKey: PhysicalKeyboardKey.equal,
  );
  await tester.pump();
  await tester.sendKeyEvent(LogicalKeyboardKey.arrowRight);
  await tester.pump();
  expect(
    tester.getRect(find.bySemanticsLabel('Pan down')).top,
    greaterThan(tester.getRect(find.bySemanticsLabel('Expand diagram')).bottom),
  );
  final ui.Image scene1 = await captureBoundary(scene1Key);

  // Scene 2 (420x140): focused short-wide single-row flowchart in compact
  // top-end layout with focus ring.
  const Key scene2Key = Key('mermaid-viewer-scene-2');
  tester.view.physicalSize = const Size(420.0, 140.0);
  await tester.pumpWidget(
    MaterialApp(
      debugShowCheckedModeBanner: false,
      theme: appTheme(),
      home: Scaffold(
        backgroundColor: canvasColor,
        body: RepaintBoundary(
          key: scene2Key,
          child: Container(
            width: 420.0,
            height: 140.0,
            color: canvasColor,
            child: DefaultTextStyle(
              style: TextStyle(
                fontFamily: 'Roboto',
                fontFamilyFallback: const <String>['NewCMMath'],
                fontSize: mdTheme.fontSize,
                color: mdTheme.foreground,
              ),
              child: MarkdownTheme(
                data: mdTheme,
                child: const MarkdownView(
                  _mermaidViewerCompactMarkdown,
                  selectable: false,
                  scrollable: false,
                  padding: EdgeInsets.all(16.0),
                ),
              ),
            ),
          ),
        ),
      ),
    ),
  );
  await tester.pumpAndSettle();
  await focusDiagramByTab();
  expect(
    tester.getRect(find.bySemanticsLabel('Zoom in')).top,
    closeTo(tester.getRect(find.bySemanticsLabel('Expand diagram')).top, 0.5),
  );
  final ui.Image scene2 = await captureBoundary(scene2Key);

  // Scene 3 (800x600): expanded modal viewer open over the themed page
  // background barrier, showing the 24 px inset surface, header (muted label,
  // Copy, Close), fitHeight diagram, and bottom-end 3x3 pad.
  const Key scene3Key = Key('mermaid-viewer-scene-3');
  tester.view.physicalSize = const Size(800.0, 600.0);
  await tester.pumpWidget(
    RepaintBoundary(
      key: scene3Key,
      child: MaterialApp(
        debugShowCheckedModeBanner: false,
        theme: appTheme(),
        home: Scaffold(
          backgroundColor: canvasColor,
          body: DefaultTextStyle(
            style: TextStyle(
              fontFamily: 'Roboto',
              fontFamilyFallback: const <String>['NewCMMath'],
              fontSize: mdTheme.fontSize,
              color: mdTheme.foreground,
            ),
            child: MarkdownTheme(
              data: mdTheme,
              child: const MarkdownView(
                _mermaidViewerMultiRankMarkdown,
                selectable: false,
                padding: EdgeInsets.all(20.0),
              ),
            ),
          ),
        ),
      ),
    ),
  );
  await tester.pumpAndSettle();
  await focusDiagramByTab();
  await tester.sendKeyEvent(LogicalKeyboardKey.enter);
  await tester.pumpAndSettle();
  expect(find.byKey(debugExpandedMermaidSurfaceKey), findsOneWidget);
  expect(
    find.descendant(
      of: find.byKey(debugExpandedMermaidSurfaceKey),
      matching: find.bySemanticsLabel('Close diagram'),
    ),
    findsOneWidget,
  );
  final ui.Image scene3 = await captureBoundary(scene3Key);

  // Stack the three scenes vertically (800x1040, left-aligned on canvasColor).
  tester.view.physicalSize = const Size(800.0, 1040.0);
  await tester.pumpWidget(
    Directionality(
      textDirection: TextDirection.ltr,
      child: RepaintBoundary(
        key: const Key('golden-root'),
        child: Container(
          width: 800.0,
          height: 1040.0,
          color: canvasColor,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: <Widget>[
              RawImage(image: scene1, width: 420.0, height: 300.0),
              RawImage(image: scene2, width: 420.0, height: 140.0),
              RawImage(image: scene3, width: 800.0, height: 600.0),
            ],
          ),
        ),
      ),
    ),
  );
  await tester.pump();
  expect(tester.takeException(), isNull);
  await _expectGolden(find.byKey(const Key('golden-root')), goldenPath);
  await tester.pumpWidget(const SizedBox.shrink());
}

void main() {
  setUp(() {
    MarkdownBuiltInRenderers.clearCaches();
    MarkdownBuiltInRenderers.debugForceAsyncMermaidInTests = false;
  });

  tearDown(() async {
    MarkdownBuiltInRenderers.clearCaches();
    await MarkdownBuiltInRenderers.dispose();
  });

  group('Golden pixel rendering suite', () {
    testWidgets('kitchen_sink_light', (WidgetTester tester) async {
      addTearDown(MarkdownBuiltInRenderers.clearCaches);
      addTearDown(MarkdownBuiltInRenderers.dispose);

      await _pumpGoldenDocument(
        tester,
        markdown: _kitchenSinkGoldenMarkdown,
        viewportSize: const Size(920.0, 1740.0),
        isDark: false,
      );

      expect(find.byType(TexMath), findsWidgets);
      expect(find.byType(VectorGraphic), findsOneWidget);
      await _expectGolden(
        find.byKey(const Key('golden-root')),
        'goldens/kitchen_sink_light.png',
      );
    });

    testWidgets('kitchen_sink_dark', (WidgetTester tester) async {
      addTearDown(MarkdownBuiltInRenderers.clearCaches);
      addTearDown(MarkdownBuiltInRenderers.dispose);

      await _pumpGoldenDocument(
        tester,
        markdown: _kitchenSinkGoldenMarkdown,
        viewportSize: const Size(920.0, 1740.0),
        isDark: true,
      );

      expect(find.byType(TexMath), findsWidgets);
      expect(find.byType(VectorGraphic), findsOneWidget);
      await _expectGolden(
        find.byKey(const Key('golden-root')),
        'goldens/kitchen_sink_dark.png',
      );
    });

    testWidgets('tables_alerts_details_light', (WidgetTester tester) async {
      addTearDown(MarkdownBuiltInRenderers.clearCaches);
      addTearDown(MarkdownBuiltInRenderers.dispose);

      await _pumpGoldenDocument(
        tester,
        markdown: _tablesAlertsDetailsGoldenMarkdown,
        viewportSize: const Size(860.0, 1180.0),
        isDark: false,
      );

      expect(find.byType(TexMath), findsWidgets);
      await _expectGolden(
        find.byKey(const Key('golden-root')),
        'goldens/tables_alerts_details_light.png',
      );
    });

    testWidgets('tables_alerts_details_dark', (WidgetTester tester) async {
      addTearDown(MarkdownBuiltInRenderers.clearCaches);
      addTearDown(MarkdownBuiltInRenderers.dispose);

      await _pumpGoldenDocument(
        tester,
        markdown: _tablesAlertsDetailsGoldenMarkdown,
        viewportSize: const Size(860.0, 1180.0),
        isDark: true,
      );

      expect(find.byType(TexMath), findsWidgets);
      await _expectGolden(
        find.byKey(const Key('golden-root')),
        'goldens/tables_alerts_details_dark.png',
      );
    });

    testWidgets('math_and_mermaid_showcase_light', (WidgetTester tester) async {
      addTearDown(MarkdownBuiltInRenderers.clearCaches);
      addTearDown(MarkdownBuiltInRenderers.dispose);

      await _pumpGoldenDocument(
        tester,
        markdown: _mathAndMermaidGoldenMarkdown,
        viewportSize: const Size(900.0, 1340.0),
        isDark: false,
      );

      expect(find.byType(TexMath), findsWidgets);
      expect(find.byType(TexMathErrorWidget), findsNWidgets(2));
      expect(find.byType(VectorGraphic), findsNWidgets(2));
      await _expectGolden(
        find.byKey(const Key('golden-root')),
        'goldens/math_and_mermaid_showcase_light.png',
      );
    });

    testWidgets('math_and_mermaid_showcase_dark', (WidgetTester tester) async {
      addTearDown(MarkdownBuiltInRenderers.clearCaches);
      addTearDown(MarkdownBuiltInRenderers.dispose);

      await _pumpGoldenDocument(
        tester,
        markdown: _mathAndMermaidGoldenMarkdown,
        viewportSize: const Size(900.0, 1340.0),
        isDark: true,
      );

      expect(find.byType(TexMath), findsWidgets);
      expect(find.byType(TexMathErrorWidget), findsNWidgets(2));
      expect(find.byType(VectorGraphic), findsNWidgets(2));
      await _expectGolden(
        find.byKey(const Key('golden-root')),
        'goldens/math_and_mermaid_showcase_dark.png',
      );
    });

    testWidgets('rtl_directional_light', (WidgetTester tester) async {
      addTearDown(MarkdownBuiltInRenderers.clearCaches);
      addTearDown(MarkdownBuiltInRenderers.dispose);

      await _pumpGoldenDocument(
        tester,
        markdown: _rtlDirectionalGoldenMarkdown,
        viewportSize: const Size(860.0, 1280.0),
        isDark: false,
        textDirection: TextDirection.rtl,
      );

      expect(find.text('◂'), findsOneWidget);
      expect(find.text('▾'), findsOneWidget);
      expect(
        tester.getRect(find.byType(MarkdownTable)).right,
        closeTo(860.0 - 20.0, 1e-6),
      );
      await _expectGolden(
        find.byKey(const Key('golden-root')),
        'goldens/rtl_directional_light.png',
      );
    });

    testWidgets('rtl_directional_dark', (WidgetTester tester) async {
      addTearDown(MarkdownBuiltInRenderers.clearCaches);
      addTearDown(MarkdownBuiltInRenderers.dispose);

      await _pumpGoldenDocument(
        tester,
        markdown: _rtlDirectionalGoldenMarkdown,
        viewportSize: const Size(860.0, 1280.0),
        isDark: true,
        textDirection: TextDirection.rtl,
      );

      expect(find.text('◂'), findsOneWidget);
      expect(find.text('▾'), findsOneWidget);
      expect(
        tester.getRect(find.byType(MarkdownTable)).right,
        closeTo(860.0 - 20.0, 1e-6),
      );
      await _expectGolden(
        find.byKey(const Key('golden-root')),
        'goldens/rtl_directional_dark.png',
      );
    });

    testWidgets('inline_images_valign_light', (WidgetTester tester) async {
      addTearDown(MarkdownBuiltInRenderers.clearCaches);
      addTearDown(MarkdownBuiltInRenderers.dispose);

      await _pumpGoldenDocument(
        tester,
        markdown: _buildInlineImagesVAlignGoldenMarkdown(),
        viewportSize: const Size(760.0, 680.0),
        isDark: false,
        options: const MarkdownOptions(
          resolveHtml: true,
          urlPolicy: MarkdownUrlPolicy.strict(allowSafeImageDataUrls: true),
        ),
      );
      await _decodeGoldenImages(tester);
      await _expectGolden(
        find.byKey(const Key('golden-root')),
        'goldens/inline_images_valign_light.png',
      );
    });

    testWidgets('inline_images_valign_dark', (WidgetTester tester) async {
      addTearDown(MarkdownBuiltInRenderers.clearCaches);
      addTearDown(MarkdownBuiltInRenderers.dispose);

      await _pumpGoldenDocument(
        tester,
        markdown: _buildInlineImagesVAlignGoldenMarkdown(),
        viewportSize: const Size(760.0, 680.0),
        isDark: true,
        options: const MarkdownOptions(
          resolveHtml: true,
          urlPolicy: MarkdownUrlPolicy.strict(allowSafeImageDataUrls: true),
        ),
      );
      await _decodeGoldenImages(tester);
      await _expectGolden(
        find.byKey(const Key('golden-root')),
        'goldens/inline_images_valign_dark.png',
      );
    });

    // Mutation that must redden these goldens: restore the standalone-media
    // exception (the image-only note's back-links then leave the image's
    // line), keep a gap widget before each back-link, or draw the arrow in
    // the body family.
    for (final bool isDark in <bool>[false, true]) {
      final String name = 'footnote_image_last_${isDark ? 'dark' : 'light'}';
      testWidgets(name, (WidgetTester tester) async {
        addTearDown(MarkdownBuiltInRenderers.clearCaches);
        addTearDown(MarkdownBuiltInRenderers.dispose);

        await _pumpGoldenDocument(
          tester,
          markdown: _buildFootnoteImageLastGoldenMarkdown(),
          viewportSize: const Size(640.0, 360.0),
          isDark: isDark,
          options: const MarkdownOptions(
            urlPolicy: MarkdownUrlPolicy.strict(allowSafeImageDataUrls: true),
          ),
        );
        await _decodeGoldenImages(tester);
        await _expectGolden(
          find.byKey(const Key('golden-root')),
          'goldens/$name.png',
        );
      });
    }

    // Mutations that must redden these goldens: build a bullet list in a
    // footnote as a block, report the first baseline from the inline block,
    // or drop the separating spaces.
    for (final bool isDark in <bool>[false, true]) {
      final String name =
          'footnote_inline_block_lists_${isDark ? 'dark' : 'light'}';
      testWidgets(name, (WidgetTester tester) async {
        addTearDown(MarkdownBuiltInRenderers.clearCaches);
        addTearDown(MarkdownBuiltInRenderers.dispose);

        await _pumpGoldenDocument(
          tester,
          markdown: _footnoteInlineBlockListsGoldenMarkdown,
          viewportSize: const Size(560.0, 600.0),
          isDark: isDark,
        );
        await _expectGolden(
          find.byKey(const Key('golden-root')),
          'goldens/$name.png',
        );
      });
    }

    // These goldens record how the run draws: raised and lowered text, dotted
    // abbreviations and the focus ring around the focused reference's line
    // box. A change confined to a few raised glyphs or an underline can stay
    // within the suite's tolerance, so the widget tests in
    // inline_controls_test.dart and shifted_runs_test.dart pin each of those
    // behaviours.
    for (final bool isDark in <bool>[false, true]) {
      final String name = 'inline_text_run_${isDark ? 'dark' : 'light'}';
      testWidgets(name, (WidgetTester tester) async {
        addTearDown(MarkdownBuiltInRenderers.clearCaches);
        addTearDown(MarkdownBuiltInRenderers.dispose);

        await _pumpGoldenDocument(
          tester,
          markdown: _inlineTextRunGoldenMarkdown,
          viewportSize: const Size(360.0, 420.0),
          isDark: isDark,
        );
        // Tab focuses the first footnote reference, whose ring is drawn
        // around its raised line box.
        await tester.sendKeyEvent(LogicalKeyboardKey.tab);
        await tester.pumpAndSettle();
        await _expectGolden(
          find.byKey(const Key('golden-root')),
          'goldens/$name.png',
        );
      });
    }

    testWidgets('mermaid_viewer_light', (WidgetTester tester) async {
      // Mutation that must redden this golden: omit the expanded modal route
      // barrier, drop compact top-end layout on short diagrams, or hide the
      // keyboard focus ring.
      addTearDown(MarkdownBuiltInRenderers.clearCaches);
      addTearDown(MarkdownBuiltInRenderers.dispose);

      await _expectMermaidViewerGolden(
        tester,
        isDark: false,
        goldenPath: 'goldens/mermaid_viewer_light.png',
      );
    });

    testWidgets('mermaid_viewer_dark', (WidgetTester tester) async {
      // Mutation that must redden this golden: hardcode light barrier or
      // control colours in dark mode, or drop the expanded modal layout.
      addTearDown(MarkdownBuiltInRenderers.clearCaches);
      addTearDown(MarkdownBuiltInRenderers.dispose);

      await _expectMermaidViewerGolden(
        tester,
        isDark: true,
        goldenPath: 'goldens/mermaid_viewer_dark.png',
      );
    });
  });

  group('the same pixels with nested blocks aligned', () {
    final Map<String, (String, Size, TextDirection)> cases =
        <String, (String, Size, TextDirection)>{
          'kitchen_sink_light': (
            _kitchenSinkGoldenMarkdown,
            const Size(920.0, 1740.0),
            TextDirection.ltr,
          ),
          'tables_alerts_details_light': (
            _tablesAlertsDetailsGoldenMarkdown,
            const Size(860.0, 1180.0),
            TextDirection.ltr,
          ),
          'rtl_directional_light': (
            _rtlDirectionalGoldenMarkdown,
            const Size(860.0, 1280.0),
            TextDirection.rtl,
          ),
        };
    for (final MapEntry<String, (String, Size, TextDirection)> entry
        in cases.entries) {
      testWidgets(entry.key, (WidgetTester tester) async {
        addTearDown(MarkdownBuiltInRenderers.clearCaches);
        addTearDown(MarkdownBuiltInRenderers.dispose);
        final MarkdownController controller = MarkdownController();
        addTearDown(controller.dispose);
        final (String markdown, Size size, TextDirection direction) =
            entry.value;
        await _pumpGoldenDocument(
          tester,
          markdown: markdown,
          viewportSize: size,
          isDark: false,
          textDirection: direction,
          controller: controller,
          renderOptions: const MarkdownRenderOptions(alignNestedBlocks: true),
        );
        expect(find.byType(MarkdownBlockAnchor), findsWidgets);
        await _expectGolden(
          find.byKey(const Key('golden-root')),
          'goldens/${entry.key}.png',
        );
        // Mutation that fails this test: a general quote path whose insets
        // differ from the fast path's (the lone RTL quote paragraph moves).
      });
    }
  });

  group('the same pixels with an empty decoration set', () {
    final Map<String, (String, Size, TextDirection)> cases =
        <String, (String, Size, TextDirection)>{
          'kitchen_sink_light': (
            _kitchenSinkGoldenMarkdown,
            const Size(920.0, 1740.0),
            TextDirection.ltr,
          ),
          'tables_alerts_details_light': (
            _tablesAlertsDetailsGoldenMarkdown,
            const Size(860.0, 1180.0),
            TextDirection.ltr,
          ),
          'rtl_directional_light': (
            _rtlDirectionalGoldenMarkdown,
            const Size(860.0, 1280.0),
            TextDirection.rtl,
          ),
        };
    for (final MapEntry<String, (String, Size, TextDirection)> entry
        in cases.entries) {
      testWidgets(entry.key, (WidgetTester tester) async {
        addTearDown(MarkdownBuiltInRenderers.clearCaches);
        addTearDown(MarkdownBuiltInRenderers.dispose);
        final ValueNotifier<Set<String>> ids = ValueNotifier<Set<String>>(
          const <String>{},
        );
        addTearDown(ids.dispose);
        final (String markdown, Size size, TextDirection direction) =
            entry.value;
        await _pumpGoldenDocument(
          tester,
          markdown: markdown,
          viewportSize: size,
          isDark: false,
          textDirection: direction,
          blockDecorations: MarkdownBlockDecorations(
            blockIds: ids,
            painter: _gutterBar,
          ),
        );
        expect(find.byType(MarkdownRowDecorationAnchor), findsWidgets);
        await _expectGolden(
          find.byKey(const Key('golden-root')),
          'goldens/${entry.key}.png',
        );
        // Mutation that fails this test: a row anchor that adds padding of
        // its own (every block moves).
      });
    }
  });

  group('a gutter bar beside decorated blocks', () {
    for (final TextDirection direction in TextDirection.values) {
      final String name = 'block_decoration_gutter_${direction.name}';
      testWidgets(name, (WidgetTester tester) async {
        addTearDown(MarkdownBuiltInRenderers.clearCaches);
        addTearDown(MarkdownBuiltInRenderers.dispose);
        final MarkdownDocument doc = const MarkdownEngine().parse(
          _gutterGoldenMarkdown,
          options: const MarkdownOptions.extended(),
        );
        final BlockQuoteNode quote = doc.blocks
            .whereType<BlockQuoteNode>()
            .single;
        final ListNode list = doc.blocks.whereType<ListNode>().single;
        final ValueNotifier<Set<String>> ids = ValueNotifier<Set<String>>(
          <String>{
            doc.blocks.first.blockId,
            quote.children.last.blockId,
            list.items[1].blockId,
          },
        );
        addTearDown(ids.dispose);
        await _pumpGoldenDocument(
          tester,
          markdown: _gutterGoldenMarkdown,
          viewportSize: const Size(480.0, 360.0),
          isDark: false,
          textDirection: direction,
          padding: const EdgeInsetsDirectional.fromSTEB(12.0, 16.0, 16.0, 16.0),
          blockDecorations: MarkdownBlockDecorations(
            blockIds: ids,
            painter: _gutterBar,
          ),
        );
        await _expectGolden(
          find.byKey(const Key('golden-root')),
          'goldens/$name.png',
        );
        // Mutation that fails this test: a row anchor that adds padding of
        // its own (every block moves). The bars are too few pixels for the
        // comparator's tolerance; their place and direction are checked
        // pixel by pixel in block_decorations_test.dart.
      });
    }
  });

  // A document `MarkdownDocumentReader` parses in a background isolate, whose
  // HTML elements hold several blocks each.
  //
  // Mutation that must redden these goldens: lose a block's inherited
  // context on the way from the other isolate (the headings are body text,
  // the formula in the link has the text's colour, and the code in the bold
  // element is not bold). The other text of the link and of the bold element
  // holds its style itself and is drawn the same. Losing only the link moves
  // 284 pixels, 0.05% of the image, which the tolerance on macOS is below;
  // on the other platforms `background_parse_view_test.dart` holds each.
  group('HTML elements round blocks, read in the background', () {
    for (final bool isDark in <bool>[false, true]) {
      final String name =
          'html_round_blocks_background_${isDark ? 'dark' : 'light'}';
      testWidgets(name, (WidgetTester tester) async {
        addTearDown(MarkdownBuiltInRenderers.clearCaches);
        addTearDown(MarkdownBuiltInRenderers.dispose);
        final String source =
            '$_wrappedBlocksGoldenMarkdown\n<!-- ${'filler ' * 700}-->\n';
        final MarkdownDocumentReader reader = MarkdownDocumentReader();
        addTearDown(reader.dispose);
        await tester.runAsync(
          () => reader.update(source, options: const MarkdownOptions.github()),
        );
        expect(reader.backgroundParseCount, 1);
        await _pumpGoldenDocument(
          tester,
          markdown: source,
          document: reader.document,
          viewportSize: const Size(560.0, 1000.0),
          isDark: isDark,
          // The code font of the other goldens is loaded without its bold.
          codeFontFamily: 'Roboto',
        );
        await _expectGolden(
          find.byKey(const Key('golden-root')),
          'goldens/$name.png',
          precisionTolerance: Platform.isMacOS ? 0.0002 : 0.06,
        );
      });
    }
  });

  // HTML elements round the paragraphs of a footnote, the last of which the
  // back-links follow.
  //
  // Mutation that must redden these goldens: build that last paragraph with
  // the context of its column in place of the one its inherited context
  // resolves to (the heading's second line is body text).
  group('HTML elements round the paragraphs of a footnote', () {
    for (final bool isDark in <bool>[false, true]) {
      final String name =
          'html_round_footnote_blocks_${isDark ? 'dark' : 'light'}';
      testWidgets(name, (WidgetTester tester) async {
        addTearDown(MarkdownBuiltInRenderers.clearCaches);
        addTearDown(MarkdownBuiltInRenderers.dispose);
        await _pumpGoldenDocument(
          tester,
          markdown: _wrappedFootnoteBlocksGoldenMarkdown,
          viewportSize: const Size(560.0, 520.0),
          isDark: isDark,
          options: const MarkdownOptions.github(),
        );
        await _expectGolden(
          find.byKey(const Key('golden-root')),
          'goldens/$name.png',
        );
      });
    }
  });

  // An `<h2>` round two paragraphs, at the top level and in each container,
  // with one rule below its last line, and an empty one with a rule of its own.
  //
  // Mutation that must redden these goldens: draw the rule of a heading that
  // leads a group in `_buildHeading` (a rule above each first line).
  group('an HTML heading round two paragraphs', () {
    for (final bool isDark in <bool>[false, true]) {
      final String name =
          'html_heading_round_paragraphs_${isDark ? 'dark' : 'light'}';
      testWidgets(name, (WidgetTester tester) async {
        addTearDown(MarkdownBuiltInRenderers.clearCaches);
        addTearDown(MarkdownBuiltInRenderers.dispose);
        await _pumpGoldenDocument(
          tester,
          markdown: _headingRoundParagraphsGoldenMarkdown,
          viewportSize: const Size(560.0, 760.0),
          isDark: isDark,
          options: const MarkdownOptions.github(),
        );
        await _expectGolden(
          find.byKey(const Key('golden-root')),
          'goldens/$name.png',
        );
      });
    }
  });

  // Floated images (`img align="left|right"` under `resolveHtml`): the text
  // and blocks after each float wrap around it, and a quote's or an alert's
  // decoration is painted outside the float's image, so it shows in the gap
  // between the image and the text.
  //
  // Mutations that must redden these goldens: end a float at its host (the
  // blocks after it run under the image), stack floats vertically, keep the
  // single-image `Align` branch for a floated image, or paint a decoration
  // over the float's image.
  group('floated images', () {
    for (final bool isDark in <bool>[false, true]) {
      for (final double width in <double>[900.0, 420.0]) {
        final String name =
            'float_flow_${isDark ? 'dark' : 'light'}_${width.round()}';
        testWidgets(name, (WidgetTester tester) async {
          addTearDown(MarkdownBuiltInRenderers.clearCaches);
          addTearDown(MarkdownBuiltInRenderers.dispose);
          await _pumpFloatFlowGolden(tester, width: width, isDark: isDark);
          await _decodeGoldenImages(tester);
          await _expectGolden(
            find.byKey(const Key('golden-root')),
            'goldens/$name.png',
          );
        });
      }
    }
  });

  group('HTML tables with rowspan, block cells, captions, and mixed-tightness '
      'lists', () {
    const MarkdownOptions github = MarkdownOptions.github();
    final MarkdownOptions options = github.copyWith(
      htmlTagSet: MarkdownHtmlTagSet.engine,
    );

    testWidgets('html_tables_and_lists_light', (WidgetTester tester) async {
      // Mutation that must redden this golden: omit rowspan slot fill or
      // interior border suppression, flatten block cells, detach the caption
      // from MarkdownTableUnit, or apply uniform list-level spacing to the
      // mixed-tightness HTML list.
      addTearDown(MarkdownBuiltInRenderers.clearCaches);
      addTearDown(MarkdownBuiltInRenderers.dispose);

      await _pumpGoldenDocument(
        tester,
        markdown: _htmlTablesAndListsGoldenMarkdown,
        viewportSize: const Size(860.0, 980.0),
        isDark: false,
        options: options,
      );

      expect(find.byType(MarkdownTableUnit), findsOneWidget);
      expect(find.byType(MarkdownTable), findsOneWidget);
      await _expectGolden(
        find.byKey(const Key('golden-root')),
        'goldens/html_tables_and_lists_light.png',
      );
    });

    testWidgets('html_tables_and_lists_dark', (WidgetTester tester) async {
      // Mutation that must redden this golden: omit rowspan slot fill or
      // interior border suppression, flatten block cells, detach the caption
      // from MarkdownTableUnit, or apply uniform list-level spacing to the
      // mixed-tightness HTML list.
      addTearDown(MarkdownBuiltInRenderers.clearCaches);
      addTearDown(MarkdownBuiltInRenderers.dispose);

      await _pumpGoldenDocument(
        tester,
        markdown: _htmlTablesAndListsGoldenMarkdown,
        viewportSize: const Size(860.0, 980.0),
        isDark: true,
        options: options,
      );

      expect(find.byType(MarkdownTableUnit), findsOneWidget);
      expect(find.byType(MarkdownTable), findsOneWidget);
      await _expectGolden(
        find.byKey(const Key('golden-root')),
        'goldens/html_tables_and_lists_dark.png',
      );
    });
  });
}

/// A floated image of [width] by [height] in one colour, on [side], whose
/// picture has that shape, so its box is the same before and after it
/// decodes.
String _floatImg(String side, int width, int height, int r, int g, int b) =>
    '<img align="$side" width="$width" height="$height" alt="" '
    'src="${pngDataUrl(r, g, b, width: width, height: height)}">';

/// The float cases the goldens draw, each its own flow: the blocks after a
/// float (A), the boxes that avoid it (B), a float at a tight list item's
/// start (E), three floats on one line (G), a root `<img align>` block (H), a
/// tall alert beside a short float, and a two-paragraph quote after a float.
List<String> _floatFlowGoldenCases() => <String>[
  '${_floatImg('left', 100, 120, 0x2F, 0x81, 0xF7)}First paragraph text that '
      'is short.\n\nSecond paragraph.\n\n- List item one\n\n> Quote text\n\n'
      '```\ncode\n```\n\nAfter.\n',
  '${_floatImg('left', 100, 120, 0x1A, 0x7F, 0x37)}Text.\n\n| H |\n| --- |\n'
      '| cell one two three |\n\n---\n\n## Heading\n\nAfter heading.\n',
  '- ${_floatImg('left', 100, 120, 0x82, 0x50, 0xDF)}Item A\n- Item B\n\n'
      'After list.\n',
  '${_floatImg('left', 100, 40, 0xD2, 0x99, 0x22)}'
      '${_floatImg('left', 100, 60, 0xCF, 0x22, 0x2E)}'
      '${_floatImg('right', 100, 80, 0x0E, 0x8A, 0x8A)}Three floats, two on '
      'the left and one on the right, with the text between them.\n',
  '${_floatImg('right', 100, 120, 0x2F, 0x81, 0xF7)}\n\nText beside the root '
      'float that is long enough to wrap onto more than one line here, and on '
      'past the image.\n',
  '${_floatImg('left', 100, 40, 0x1A, 0x7F, 0x37)}Before.\n\n> [!NOTE]\n> '
      'Alert body text long enough to wrap onto several lines beside and '
      'below the float here, and on for another line or two.\n',
  '${_floatImg('left', 100, 120, 0x82, 0x50, 0xDF)}Before.\n\n> First quote '
      'paragraph.\n>\n> Second quote paragraph that wraps below the float, '
      'with words enough to run on to the column\'s end.\n',
];

/// Pumps the float cases, each a view of its own, one below the other in a
/// column [width] wide.
Future<void> _pumpFloatFlowGolden(
  WidgetTester tester, {
  required double width,
  required bool isDark,
}) async {
  final Size viewportSize = Size(width, width > 600.0 ? 1240.0 : 1320.0);
  tester.view.physicalSize = viewportSize;
  tester.view.devicePixelRatio = 1.0;
  addTearDown(tester.view.reset);
  await _ensureGoldenFontsLoaded(tester);
  final Color canvasColor = isDark
      ? const Color(0xFF0B1120)
      : const Color(0xFFFFFFFF);
  final MarkdownThemeData mdTheme = isDark
      ? const MarkdownThemeData.dark(fontSize: 15.0, blockSpacing: 10.0)
      : const MarkdownThemeData.light(fontSize: 15.0, blockSpacing: 10.0);
  const MarkdownOptions options = MarkdownOptions.github(
    urlPolicy: MarkdownUrlPolicy.strict(allowSafeImageDataUrls: true),
  );
  await tester.pumpWidget(
    MaterialApp(
      debugShowCheckedModeBanner: false,
      theme: ThemeData(
        brightness: isDark ? Brightness.dark : Brightness.light,
        fontFamily: 'Roboto',
        platform: TargetPlatform.macOS,
        useMaterial3: true,
      ),
      home: Scaffold(
        backgroundColor: canvasColor,
        body: RepaintBoundary(
          key: const Key('golden-root'),
          child: Container(
            width: viewportSize.width,
            height: viewportSize.height,
            color: canvasColor,
            alignment: Alignment.topLeft,
            child: DefaultTextStyle(
              style: TextStyle(
                fontFamily: 'Roboto',
                fontSize: mdTheme.fontSize,
                color: mdTheme.foreground,
              ),
              child: MarkdownTheme(
                data: mdTheme,
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: <Widget>[
                    for (final String markdown in _floatFlowGoldenCases())
                      MarkdownView(
                        markdown,
                        options: options,
                        scrollable: false,
                        selectable: false,
                        padding: const EdgeInsets.all(12.0),
                        delegates: const MarkdownBuilderDelegates(
                          imagePolicy: MarkdownImagePolicy.ask,
                        ),
                      ),
                  ],
                ),
              ),
            ),
          ),
        ),
      ),
    ),
  );
  await tester.pumpAndSettle();
  expect(tester.takeException(), isNull);
}

final class _TolerantGoldenFileComparator extends LocalFileComparator {
  _TolerantGoldenFileComparator(
    super.testFile, {
    required double precisionTolerance,
  }) : assert(
         0 <= precisionTolerance && precisionTolerance <= 1,
         'precisionTolerance must be between 0 and 1',
       ),
       _precisionTolerance = precisionTolerance;

  final double _precisionTolerance;

  @override
  Future<bool> compare(Uint8List imageBytes, Uri golden) async {
    final ComparisonResult result = await GoldenFileComparator.compareLists(
      imageBytes,
      await getGoldenBytes(golden),
    );
    final bool passed =
        result.passed || result.diffPercent <= _precisionTolerance;
    if (passed) {
      result.dispose();
      return true;
    }
    final String error = await generateFailureOutput(result, golden, basedir);
    result.dispose();
    throw FlutterError(error);
  }
}
