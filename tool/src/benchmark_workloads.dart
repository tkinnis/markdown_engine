import 'package:markdown_engine/markdown_engine.dart';

/// Budgets allowing the ~550 KB guide benchmark document to parse cleanly
/// above `MarkdownBudgets.defaultMaxInputLength` (`500000`).
const MarkdownBudgets guide550KbBudgets = MarkdownBudgets(
  maxInputLength: 2000000,
  maxBlocks: 100000,
  maxTokens: 2000000,
  maxOutputBytes: 8388608,
);

/// Synthetic K56 ~5,000-line document fixture paired with a top-of-document
/// single-character edit for suffix identity benchmarking.
final class K56EditFixture {
  /// Creates a [K56EditFixture].
  const K56EditFixture({
    required this.baseSource,
    required this.editedSource,
    required this.editStartOffset,
    required this.editOldEndOffset,
    required this.editNewEndOffset,
    required this.lineCount,
  });

  /// Initial ~5,000-line Markdown document.
  final String baseSource;

  /// Document after a 1-character insertion in section 1.
  final String editedSource;

  /// UTF-16 offset where the 1-character edit begins.
  final int editStartOffset;

  /// UTF-16 end offset in [baseSource].
  final int editOldEndOffset;

  /// UTF-16 end offset in [editedSource].
  final int editNewEndOffset;

  /// Total 1-based line count of [baseSource].
  final int lineCount;
}

/// Telemetry quantifying suffix block identity preservation after a top-of-doc
/// edit on the K56 5,000-line fixture.
final class SuffixIdentityTelemetry {
  /// Creates a [SuffixIdentityTelemetry] summary.
  const SuffixIdentityTelemetry({
    required this.totalBlocks,
    required this.suffixBlocks,
    required this.preservedBlockIds,
    required this.identicalInstances,
  });

  /// Total top-level blocks in the edited document.
  final int totalBlocks;

  /// Unchanged suffix blocks following the edited leading block.
  final int suffixBlocks;

  /// Suffix blocks whose `blockId` matched the previous document's block.
  final int preservedBlockIds;

  /// Suffix blocks whose Dart object identity (`identical(a, b)`) was reused.
  final int identicalInstances;

  /// Fraction of suffix blocks with preserved `blockId`s (`0.0` to `1.0`).
  double get preservedIdRatio =>
      suffixBlocks > 0 ? preservedBlockIds / suffixBlocks : 0.0;

  /// Fraction of suffix blocks with identical object instances (`0.0` to `1.0`).
  double get identicalInstanceRatio =>
      suffixBlocks > 0 ? identicalInstances / suffixBlocks : 0.0;

  /// Serializes this telemetry to JSON.
  Map<String, Object?> toJson() => <String, Object?>{
    'totalBlocks': totalBlocks,
    'suffixBlocks': suffixBlocks,
    'preservedBlockIds': preservedBlockIds,
    'identicalInstances': identicalInstances,
    'preservedIdRatio': _round4(preservedIdRatio),
    'identicalInstanceRatio': _round4(identicalInstanceRatio),
  };
}

/// Builds the ~25 KB multi-section README document with GFM pipe tables,
/// fenced code blocks, task lists, block quotes, and links.
String buildMediumReadmeDocument() {
  final StringBuffer out = StringBuffer()
    ..writeln('# Platform SDK Reference Manual')
    ..writeln()
    ..writeln(
      'A deterministic, pure-Dart **CommonMark 0.31.2** and **GitHub Flavored Markdown** '
      'pipeline designed for *high-throughput* document rendering, live editors, and '
      'streaming feeds without WebView overhead. Explore the '
      '[API docs](https://example.com/api), inspect https://example.com/status, '
      'or review ~~legacy DOM hooks~~ modern sliver rendering.',
    )
    ..writeln();

  for (int section = 1; section <= 19; section++) {
    out
      ..writeln('## $section. Subsystem Module $section')
      ..writeln()
      ..writeln(
        'Module **$section** validates incoming payloads against `MarkdownBudgets` '
        'and produces immutable `MarkdownBlockNode` trees. Every heading, list item, '
        'and table cell preserves its *1-based line span* and sanitizes unsafe URIs '
        'such as [safe docs](https://example.com/modules/$section "Module $section Docs") '
        'while keeping `inline_code_$section()` crisp.',
      )
      ..writeln()
      ..writeln('| Option | Default | Type | Behavior |')
      ..writeln('| :--- | :---: | :--- | ---: |')
      ..writeln(
        '| `gfmTables` | `true` | `bool` | Parses aligned pipe tables in section $section |',
      )
      ..writeln(
        '| `gfmStrikethrough` | `true` | `bool` | Resolves ~~deleted spans~~ into `<del>` |',
      )
      ..writeln(
        '| `sanitizeUrls` | `true` | `bool` | Enforces `MarkdownUrlPolicy` on links & images |',
      )
      ..writeln(
        '| `maxNestingDepth` | `64` | `int` | Caps nested blockquotes and emphasis runs |',
      )
      ..writeln()
      ..writeln('```dart')
      ..writeln('void runModule$section(MarkdownEngine engine, String input) {')
      ..writeln(
        '  final MarkdownDocument doc = engine.parse(input, options: const MarkdownOptions.gfm());',
      )
      ..writeln('  final String html = doc.toHtml();')
      ..writeln('  assert(html.isNotEmpty);')
      ..writeln('}')
      ..writeln('```')
      ..writeln()
      ..writeln(
        '- [x] Verified CommonMark phase-1 container closure ($section)',
      )
      ..writeln(
        '- [x] Verified phase-2 delimiter stack resolution with **nested *emphasis***',
      )
      ..writeln(
        '- [ ] Benchmark custom theme tokens for dark/light contrast ($section)',
      )
      ..writeln()
      ..writeln(
        '> Subsystem $section runs synchronously in memory with zero filesystem I/O and '
        'deterministic output across Dart VM and native AOT binaries.',
      )
      ..writeln();
  }

  return out.toString();
}

/// Builds an HTML-heavy ~19 KB README exercising `<div align>`, `<picture>`,
/// badge `<a href><img></a>`, HTML `<table>`, `<details>`, `<kbd>`, `<dl>`, and
/// `<figure>` blocks mixed with GFM prose.
String buildHtmlHeavyReadmeDocument() {
  final StringBuffer out = StringBuffer()
    ..writeln('<div align="center">')
    ..writeln()
    ..writeln('<picture>')
    ..writeln(
      '  <source media="(prefers-color-scheme: dark)" srcset="https://example.com/banner-dark.png">',
    )
    ..writeln(
      '  <source media="(prefers-color-scheme: light)" srcset="https://example.com/banner-light.png">',
    )
    ..writeln(
      '  <img alt="Project Banner" src="https://example.com/banner-light.png" width="80%" height="180">',
    )
    ..writeln('</picture>')
    ..writeln()
    ..writeln('# Cross-Platform Rendering Engine')
    ..writeln()
    ..writeln(
      '<a href="https://example.com/ci"><img src="https://example.com/badge-ci.svg" alt="CI"></a> '
      '<a href="https://example.com/pub"><img src="https://example.com/badge-pub.svg" alt="Pub"></a> '
      '<a href="https://example.com/cov"><img src="https://example.com/badge-cov.svg" alt="Coverage"></a>',
    )
    ..writeln()
    ..writeln('</div>')
    ..writeln();

  for (int i = 1; i <= 18; i++) {
    out
      ..writeln('## $i. Subsystem Overview & HTML Interop')
      ..writeln()
      ..writeln(
        'Press <kbd>Cmd</kbd>+<kbd>Shift</kbd>+<kbd>P</kbd> or follow '
        '<a href="https://example.com/docs/$i">Section $i Reference</a> to '
        'inspect <abbr title="Abstract Syntax Tree">AST</abbr> diagnostics '
        'and H<sub>2</sub>O / x<sup>$i</sup> formatting.',
      )
      ..writeln()
      ..writeln('<table>')
      ..writeln('  <thead>')
      ..writeln(
        '    <tr><th align="left">Component</th><th align="center">Mode</th><th align="right">Budget</th></tr>',
      )
      ..writeln('  </thead>')
      ..writeln('  <tbody>')
      ..writeln(
        '    <tr><td>Stage $i Parser</td><td align="center"><code>strict</code></td><td align="right">${i * 256} KB</td></tr>',
      )
      ..writeln(
        '    <tr><td>HTML Sanitizer</td><td align="center"><code>github</code></td><td align="right">${i * 64} nodes</td></tr>',
      )
      ..writeln('  </tbody>')
      ..writeln('</table>')
      ..writeln()
      ..writeln('<details${i.isEven ? ' open' : ''}>')
      ..writeln('<summary>Configuration Matrix $i</summary>')
      ..writeln()
      ..writeln('- Verify `MarkdownUrlPolicy` allowlist for module $i')
      ..writeln(
        '- Preserve `<picture>` dark and light `<source>` media queries',
      )
      ..writeln()
      ..writeln('</details>')
      ..writeln()
      ..writeln('<figure>')
      ..writeln(
        '  <img src="https://example.com/arch-$i.png" alt="Diagram $i" width="640" height="320">',
      )
      ..writeln(
        '  <figcaption>Figure $i: Deterministic block and inline pipeline.</figcaption>',
      )
      ..writeln('</figure>')
      ..writeln();
  }

  return out.toString();
}

/// Builds the ~25 KB medium README wrapped in a top-level `<div>` and `</div>`
/// separated by blank lines.
String buildDivWrappedReadmeDocument() {
  final String medium = buildMediumReadmeDocument().trimRight();
  return '<div>\n\n$medium\n\n</div>\n';
}

/// Builds a document with `- <table><tr><td>cell` as its first list item,
/// followed by a blank line and the ~25 KB medium README.
String buildUnclosedCellListDocument() {
  return '- <table><tr><td>cell\n\n${buildMediumReadmeDocument()}';
}

/// Builds a document with a standalone `<b>` HTML block line, a blank line,
/// and the ~25 KB medium README.
String buildStrayBoldBlockDocument() {
  return '<b>\n\n${buildMediumReadmeDocument()}';
}

/// Builds a `<div>`-wrapped document holding [paragraphs] one-line paragraphs
/// separated by blank lines, closed by a blank line and `</div>`.
String buildDivParagraphsDocument({int paragraphs = 1000}) {
  RangeError.checkNotNegative(paragraphs, 'paragraphs');
  final StringBuffer out = StringBuffer()
    ..writeln('<div>')
    ..writeln();
  for (int i = 1; i <= paragraphs; i++) {
    out
      ..writeln(
        'Paragraph $i exercises incremental updates inside an HTML '
        'container with **strong** text and `span_$i`.',
      )
      ..writeln();
  }
  out.writeln('</div>');
  return out.toString();
}

/// Builds the K56 ~5,000-line multi-feature Markdown document and a paired
/// top-of-document 1-character edit for suffix identity measurement.
K56EditFixture buildK56DocumentFixture() {
  const int sections = 264;
  final StringBuffer base = StringBuffer()
    ..writeln('# K56 Large Technical Specification')
    ..writeln();
  final StringBuffer edited = StringBuffer()..write(base.toString());

  int editStartOffset = 0;
  int editOldEndOffset = 0;
  int editNewEndOffset = 0;

  for (int i = 1; i <= sections; i++) {
    final String heading = '## $i. Architecture & Protocol Layer $i\n\n';
    base.write(heading);
    edited.write(heading);

    if (i == 1) {
      const String pBase =
          'Lead paragraph 1 anchors interactive editing latency and suffix '
          'identity stability across five thousand lines of Markdown';
      editStartOffset = base.length + pBase.length;
      base.write('$pBase.\n\n');
      edited.write('${pBase}s.\n\n');
      editOldEndOffset = editStartOffset;
      editNewEndOffset = editStartOffset + 1;
    } else {
      final String para =
          'Section **$i** combines *inline emphasis*, `code_span_$i`, '
          '[specification links](https://example.com/spec/$i), and inline math '
          r'$f(x) = x^2 + 1$ without quadratic backtracking.'
          '\n\n';
      base.write(para);
      edited.write(para);
    }

    final String body =
        '> [!NOTE]\n'
        '> Callout $i validates container closure and alert rendering.\n\n'
        '| Column A | Column B | Column C |\n'
        '| :--- | :---: | ---: |\n'
        '| `row_${i}_1` | ${i * 10} | `ok` |\n'
        '| `row_${i}_2` | ${i * 20} | `verified` |\n\n'
        '- [x] Primary check $i\n'
        '- [ ] Secondary check $i with nested `inline` token\n\n'
        '```dart\n'
        'int computeStage$i(int input) => (input * $i) ^ 0x5F3759DF;\n'
        '```\n\n';
    base.write(body);
    edited.write(body);
  }

  final String baseStr = base.toString();
  return K56EditFixture(
    baseSource: baseStr,
    editedSource: edited.toString(),
    editStartOffset: editStartOffset,
    editOldEndOffset: editOldEndOffset,
    editNewEndOffset: editNewEndOffset,
    lineCount: _countNewlineLines(baseStr),
  );
}

/// Builds a ~550 KB (`>= 563,200` bytes) user-guide Markdown document.
String buildGuide550KbDocument() {
  final StringBuffer out = StringBuffer()
    ..writeln('# Comprehensive Engineering & User Reference Guide')
    ..writeln()
    ..writeln(
      'This 550 KB handbook exercises full-document parsing throughput and '
      'memory locality across long chapters, tables, code blocks, and lists.',
    )
    ..writeln();

  int chapter = 0;
  while (out.length < 565000) {
    chapter++;
    out
      ..writeln('## Chapter $chapter: Subsystem Operations & Diagnostics')
      ..writeln()
      ..writeln(
        'Chapter **$chapter** documents the deterministic block phase, '
        'delimiter-stack inline resolution, URL policy enforcement, and sliver '
        'virtualization invariants for [module $chapter](https://example.com/guide/$chapter). '
        'Every paragraph keeps UTF-16 `SourceSpan` coordinates aligned with '
        'raw buffer offsets while avoiding intermediate DOM allocations.',
      )
      ..writeln()
      ..writeln('### $chapter.1 Configuration Parameters')
      ..writeln()
      ..writeln('| Parameter | Default | Scope | Description |')
      ..writeln('| :--- | :---: | :--- | :--- |')
      ..writeln(
        '| `gfmTables` | `true` | Block | Enables pipe table alignment and cell escaping in chapter $chapter |',
      )
      ..writeln(
        '| `gfmAutolinks` | `true` | Inline | Expands bare `https://` and `www.` links with trailing-punctuation trim |',
      )
      ..writeln(
        '| `sanitizeUrls` | `true` | Export | Applies `MarkdownUrlPolicy` before emitting `href` or `src` attributes |',
      )
      ..writeln()
      ..writeln('```dart')
      ..writeln('final class GuideChapter$chapter {')
      ..writeln('  const GuideChapter$chapter(this.engine);')
      ..writeln('  final MarkdownEngine engine;')
      ..writeln(
        '  MarkdownDocument load(String text) => engine.parse(text, options: const MarkdownOptions(budgets: guide550KbBudgets));',
      )
      ..writeln('}')
      ..writeln('```')
      ..writeln()
      ..writeln('1. Parse container blocks in a single forward line scan.')
      ..writeln(
        '2. Resolve link definitions and inline emphasis runs linearly.',
      )
      ..writeln(
        '3. Reuse unchanged AST subtrees across incremental edits in chapter $chapter.',
      )
      ..writeln();
  }

  return out.toString();
}

/// Runs a single incremental edit on [fixture] and computes suffix block
/// identity telemetry between the base and edited documents.
({IncrementalParseResult result, SuffixIdentityTelemetry telemetry})
measureSuffixIdentityEdit(
  K56EditFixture fixture, {
  MarkdownOptions options = const MarkdownOptions(),
}) {
  final MarkdownEngine engine = MarkdownEngine(defaultOptions: options);
  final IncrementalMarkdownParser inc = IncrementalMarkdownParser(
    engine: engine,
  );
  final MarkdownDocument prevDoc = engine.parse(
    fixture.baseSource,
    options: options,
  );
  final IncrementalParseResult res = inc.parseIncremental(
    fixture.editedSource,
    previousDocument: prevDoc,
    editStartOffset: fixture.editStartOffset,
    editOldEndOffset: fixture.editOldEndOffset,
    editNewEndOffset: fixture.editNewEndOffset,
    options: options,
  );

  final List<MarkdownBlockNode> oldBlocks = prevDoc.blocks;
  final List<MarkdownBlockNode> newBlocks = res.document.blocks;
  final int count = oldBlocks.length < newBlocks.length
      ? oldBlocks.length
      : newBlocks.length;
  // Blocks from index 2 onward follow the `# K56...` title and `## 1.` heading
  // + edited lead paragraph (index 2 is the edited paragraph).
  const int suffixStart = 3;
  int suffixTotal = 0;
  int preservedIds = 0;
  int identicalNodes = 0;
  for (int i = suffixStart; i < count; i++) {
    suffixTotal++;
    if (oldBlocks[i].blockId == newBlocks[i].blockId) {
      preservedIds++;
    }
    if (identical(oldBlocks[i], newBlocks[i])) {
      identicalNodes++;
    }
  }

  return (
    result: res,
    telemetry: SuffixIdentityTelemetry(
      totalBlocks: newBlocks.length,
      suffixBlocks: suffixTotal,
      preservedBlockIds: preservedIds,
      identicalInstances: identicalNodes,
    ),
  );
}

int _countNewlineLines(String text) {
  if (text.isEmpty) {
    return 0;
  }
  int count = 0;
  for (int i = 0; i < text.length; i++) {
    if (text.codeUnitAt(i) == 0x0A) {
      count++;
    }
  }
  return text.endsWith('\n') ? count : count + 1;
}

double _round4(double value) => (value * 10000.0).roundToDouble() / 10000.0;
