import 'package:meta/meta.dart';

import 'ast.dart';
import 'block_parser.dart';
import 'document.dart';
import 'inline_parser.dart';
import 'options.dart';

/// Stateless entry point for parsing Markdown text into a [MarkdownDocument]
/// and exporting HTML or plain text outputs.
@immutable
final class MarkdownEngine {
  /// Creates a [MarkdownEngine] with optional [defaultOptions].
  const MarkdownEngine({this.defaultOptions = const MarkdownOptions()});

  /// Default options applied when per-call options are omitted.
  final MarkdownOptions defaultOptions;

  /// Parses [source] into an immutable [MarkdownDocument].
  ///
  /// At most one leading `U+FEFF` byte-order mark at offset `0` is skipped
  /// before parsing, while [MarkdownDocument.source] and all offsets and
  /// [SourceSpan]s count it.
  MarkdownDocument parse(String source, {MarkdownOptions? options}) {
    final MarkdownOptions effective = options ?? defaultOptions;
    if (source.length > effective.maxInputLength) {
      throw RangeError.value(
        source.length,
        'source.length',
        'Input exceeds maxInputLength (${effective.maxInputLength}).',
      );
    }

    if (source.isEmpty) {
      return createFrozenDocument(
        source: source,
        options: effective,
        blocks: emptyFrozenBlockList,
        outline: const <MarkdownOutlineItem>[],
        footnotes: const <FootnoteDefinitionNode>[],
        remoteImageAddresses: const <String>[],
        normalizedSource: '',
        html: '',
        resumableBoundaries: emptyDocResumableBoundaries,
        omittedFrom: null,
      );
    }

    final Phase1Result phase1 = parseBlocks(
      source,
      effective,
      findGithubControlSite: true,
    );
    final Phase2Result phase2 = parseInlines(phase1, effective);

    return createFrozenDocument(
      source: source,
      options: effective,
      blocks: phase2.blocks,
      frontmatter: phase1.frontmatter?.frontmatter,
      knownNoHeadings: !phase1.hasHeading,
      headingCount: phase2.headingCount,
      footnotes: phase2.footnotes,
      undefinedFootnoteReferences: phase2.undefinedFootnoteReferences,
      linkDefinitions: phase1.linkDefinitions,
      abbreviations: phase1.abbreviations,
      normalizedSource: phase1.normalizedSource,
      idGeneration: 0,
      githubControlSite: phase1.githubControlSite,
      resumableBoundaries: phase1.resumableBoundaries,
      budgetHit: phase1.budgetExceeded || phase2.budgetTruncated,
      totalBlockCount: phase1.totalBlockCount,
      expandedOutputBytes: phase2.expandedOutputBytes,
      inlineTokenCount: phase2.totalTokens,
      omittedFrom: phase1.omittedFrom,
      markdownLayer: phase2.markdownLayer,
      runIndex: phase2.runIndex,
    );
  }

  /// Parses [source] and renders it directly to HTML.
  String renderToHtml(String source, {MarkdownOptions? options}) {
    return parse(source, options: options).toHtml();
  }

  /// Parses [source] and returns normalized plain text using [style].
  ///
  /// When [style] is [MarkdownTextStyle.rendered], leading [FrontmatterNode]
  /// blocks are included only when [showFrontmatter] is `true`. The omission
  /// notices, and [omissionText], are those of
  /// [MarkdownDocument.toPlainText].
  String toPlainText(
    String source, {
    MarkdownOptions? options,
    MarkdownTextStyle style = MarkdownTextStyle.source,
    bool showFrontmatter = true,
    MarkdownOmissionText? omissionText,
  }) {
    final MarkdownDocument doc = parse(source, options: options);
    return style == MarkdownTextStyle.rendered
        ? doc.toPlainText(
            style: MarkdownTextStyle.rendered,
            showFrontmatter: showFrontmatter,
            omissionText: omissionText,
          )
        : doc.toPlainText(omissionText: omissionText);
  }

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is MarkdownEngine && defaultOptions == other.defaultOptions;

  @override
  int get hashCode => defaultOptions.hashCode;
}
