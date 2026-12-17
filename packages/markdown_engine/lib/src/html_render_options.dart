import 'package:meta/meta.dart';

import 'ast.dart';
import 'security.dart';

/// Which heading `id` attributes the HTML renderer writes.
///
/// An explicit `{#id}` exists only on a document parsed with
/// `MarkdownOptions.explicitHeadingIds`, and a slug exists only on a document
/// parsed with `MarkdownOptions.headingSlugs`, so a value that asks for either
/// emits nothing when the document holds none.
enum MarkdownHtmlHeadingIds {
  /// No `id` on Markdown headings, and no slug `id` injected on headings inside
  /// HTML blocks. An `id` the author wrote in HTML stays.
  none,

  /// Only an explicit `{#id}`.
  explicit,

  /// An explicit id, otherwise the heading slug, with or without
  /// `MarkdownOptions.resolveHtml`.
  all,
}

/// Replaces the HTML of a [CodeBlockNode]. Returns `null` to render the default
/// `<pre><code>`.
///
/// A non-null result is written verbatim: it is neither escaped nor sanitised,
/// so the caller owns its safety.
typedef MarkdownHtmlCodeBlockHook = String? Function(CodeBlockNode node);

/// Replaces the HTML of a math node. [latex] is the raw formula and [display]
/// is `true` for a block formula. Returns `null` to render the default span or
/// div.
///
/// A non-null result is written verbatim: it is neither escaped nor sanitised,
/// so the caller owns its safety.
typedef MarkdownHtmlMathHook =
    String? Function(String latex, {required bool display});

/// Per-call controls for `HtmlRenderer.renderWithResult`,
/// `HtmlRenderer.renderDocument` and `MarkdownDocument.toHtml`.
///
/// Every field defaults to the output of the document's `MarkdownOptions`
/// alone. The callbacks live here, not in `MarkdownOptions`, so they never
/// cross an isolate.
@immutable
final class MarkdownHtmlRenderOptions {
  /// Creates render options. A `null` field leaves the matching
  /// `MarkdownOptions` behaviour in place.
  const MarkdownHtmlRenderOptions({
    this.headingIds,
    this.idPrefix,
    this.linkFilter,
    this.codeBlockHtml,
    this.mathHtml,
    this.omissionText,
  });

  /// Which heading ids are written. `null` follows `MarkdownOptions`: an
  /// explicit `{#id}` when `explicitHeadingIds` is on, plus the slug under
  /// `resolveHtml` when `headingSlugs` is on.
  final MarkdownHtmlHeadingIds? headingIds;

  /// The namespace prefix of every id the renderer writes or rewrites:
  /// Markdown heading ids, aligned-block, link and inline-anchor `id` and
  /// `name`, ids in sanitised HTML blocks, and ids in inline phrasing tags
  /// under `resolveHtml`.
  ///
  /// An id that already starts with the prefix is not prefixed twice, and `''`
  /// leaves ids bare. `null` is `user-content-` under `resolveHtml` and `''`
  /// otherwise. Fragment hrefs (`#slug`) are never rewritten, and footnote ids
  /// (`fn-`, `fnref-`) are not namespaced. Raw HTML written verbatim, or by the
  /// sanitiser without `resolveHtml`, keeps its author ids.
  ///
  /// A standalone export uses `''` so `#slug` links resolve. Inline tag ids
  /// carry GitHub's `user-content-` prefix when parsed; a non-default prefix
  /// replaces that segment, so an author id that itself begins `user-content-`
  /// loses it there, while the same id in an HTML block keeps it after the new
  /// prefix.
  final String? idPrefix;

  /// Narrows the links that are emitted. It is called with the destination as
  /// the URL policy sees it: the authored string for Markdown links and
  /// autolinks, the trimmed and entity-decoded value for `href` in sanitised
  /// HTML.
  ///
  /// A `false` result emits the `<a>` without `href`. In bare-URL autolinks
  /// inside `resolveHtml` HTML blocks the URL stays plain text instead. It only
  /// narrows (a `true` result never admits what the URL policy blocks) and
  /// applies regardless of `sanitizeUrls`.
  ///
  /// It applies to Markdown links, autolinks, `<a href>` under `resolveHtml`,
  /// and `href` of raw HTML when `sanitizeHtml` is on. It does not apply to
  /// images, `cite`, `srcset`, or raw HTML emitted verbatim.
  final MarkdownLinkFilter? linkFilter;

  /// Replaces the HTML of every [CodeBlockNode], at any nesting depth. It is not
  /// called for `<pre>` inside an HTML block.
  final MarkdownHtmlCodeBlockHook? codeBlockHtml;

  /// Replaces the HTML of every inline and block math node, including a
  /// ```` ```math ```` fence under `MarkdownMathSyntax.github` or
  /// `MarkdownMathSyntax.both`.
  final MarkdownHtmlMathHook? mathHtml;

  /// Words the export's omission marker in place of
  /// [MarkdownOmission.notice].
  ///
  /// The export writes one marker, `<p class="markdown-omitted">` holding
  /// the escaped notice of a [MarkdownOmissionKind.documentRest] omission,
  /// after its last block when `MarkdownBudgets.maxBlocks` left the rest of
  /// the document out or `MarkdownBudgets.maxOutputBytes` cut the export.
  /// The returned text is escaped like any other text, and an empty string
  /// writes no marker. `null` writes the notice.
  final MarkdownOmissionText? omissionText;

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is MarkdownHtmlRenderOptions &&
          other.headingIds == headingIds &&
          other.idPrefix == idPrefix &&
          other.linkFilter == linkFilter &&
          other.codeBlockHtml == codeBlockHtml &&
          other.mathHtml == mathHtml &&
          other.omissionText == omissionText;

  @override
  int get hashCode => Object.hash(
    headingIds,
    idPrefix,
    linkFilter,
    codeBlockHtml,
    mathHtml,
    omissionText,
  );

  @override
  String toString() =>
      'MarkdownHtmlRenderOptions(headingIds: $headingIds, '
      'idPrefix: $idPrefix, linkFilter: ${linkFilter != null}, '
      'codeBlockHtml: ${codeBlockHtml != null}, '
      'mathHtml: ${mathHtml != null}, '
      'omissionText: ${omissionText != null})';
}

/// The HTML an `HtmlRenderer` wrote and whether the output budget cut it.
@immutable
final class MarkdownHtmlResult {
  /// Creates a result.
  const MarkdownHtmlResult({required this.html, required this.truncated});

  /// The rendered HTML.
  final String html;

  /// Whether `MarkdownBudgets.maxOutputBytes` stopped rendering while a block,
  /// list item, table row or inline node remained to be written.
  ///
  /// It covers the output budget only: raw-HTML byte-budget escaping and
  /// parse-time budget hits are not reported.
  final bool truncated;

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is MarkdownHtmlResult &&
          other.html == html &&
          other.truncated == truncated;

  @override
  int get hashCode => Object.hash(html, truncated);

  @override
  String toString() =>
      'MarkdownHtmlResult(html: ${html.length} chars, truncated: $truncated)';
}
