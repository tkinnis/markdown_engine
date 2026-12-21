import 'package:meta/meta.dart';

/// Complexity and resource limits enforced while parsing untrusted Markdown.
@immutable
final class MarkdownBudgets {
  /// Creates a [MarkdownBudgets] configuration.
  const MarkdownBudgets({
    this.maxInputLength = defaultMaxInputLength,
    this.maxNestingDepth = defaultMaxNestingDepth,
    this.maxBlocks = defaultMaxBlocks,
    this.maxTableColumns = defaultMaxTableColumns,
    this.maxTableRows = defaultMaxTableRows,
    this.maxHtmlBytes = defaultMaxHtmlBytes,
    this.maxTokens = defaultMaxTokens,
    this.maxOutputBytes = defaultMaxOutputBytes,
    this.maxHtmlBlockDepth = defaultMaxHtmlBlockDepth,
    this.maxHtmlTableRows = defaultMaxHtmlTableRows,
    this.maxHtmlTableColumns = defaultMaxHtmlTableColumns,
    this.maxHtmlColspan = defaultMaxHtmlColspan,
    this.maxHtmlListItems = defaultMaxHtmlListItems,
    this.maxHtmlBlocks = defaultMaxHtmlBlocks,
    this.maxHtmlInlines = defaultMaxHtmlInlines,
    this.maxHtmlInlineDepth = defaultMaxHtmlInlineDepth,
  }) : assert(maxInputLength >= 0, 'maxInputLength must be non-negative'),
       assert(maxNestingDepth >= 0, 'maxNestingDepth must be non-negative'),
       assert(maxBlocks >= 0, 'maxBlocks must be non-negative'),
       assert(maxTableColumns >= 0, 'maxTableColumns must be non-negative'),
       assert(maxTableRows >= 0, 'maxTableRows must be non-negative'),
       assert(maxHtmlBytes >= 0, 'maxHtmlBytes must be non-negative'),
       assert(maxTokens >= 0, 'maxTokens must be non-negative'),
       assert(maxOutputBytes >= 0, 'maxOutputBytes must be non-negative'),
       assert(maxHtmlBlockDepth >= 0, 'maxHtmlBlockDepth must be non-negative'),
       assert(maxHtmlTableRows >= 0, 'maxHtmlTableRows must be non-negative'),
       assert(
         maxHtmlTableColumns >= 0,
         'maxHtmlTableColumns must be non-negative',
       ),
       assert(maxHtmlColspan >= 0, 'maxHtmlColspan must be non-negative'),
       assert(maxHtmlListItems >= 0, 'maxHtmlListItems must be non-negative'),
       assert(maxHtmlBlocks >= 0, 'maxHtmlBlocks must be non-negative'),
       assert(maxHtmlInlines >= 0, 'maxHtmlInlines must be non-negative'),
       assert(
         maxHtmlInlineDepth >= 0,
         'maxHtmlInlineDepth must be non-negative',
       );

  /// Default maximum input document length in UTF-16 code units (`500000`).
  static const int defaultMaxInputLength = 500000;

  /// Default maximum block or inline container nesting depth (`64`).
  static const int defaultMaxNestingDepth = 64;

  /// Default maximum number of block AST nodes emitted for a document
  /// (`50000`).
  static const int defaultMaxBlocks = 50000;

  /// Default maximum number of columns parsed in a single GFM table (`128`).
  static const int defaultMaxTableColumns = 128;

  /// Default maximum number of body rows parsed in a single GFM table
  /// (`10000`).
  static const int defaultMaxTableRows = 10000;

  /// Default maximum total raw HTML byte/code-unit output budget (`250000`).
  static const int defaultMaxHtmlBytes = 250000;

  /// Default maximum inline token / delimiter budget (`500000`).
  static const int defaultMaxTokens = 500000;

  /// Default maximum rendered output and reference expansion budget
  /// (`4194304`).
  static const int defaultMaxOutputBytes = 4 * 1024 * 1024;

  /// Default maximum HTML element nesting depth inside an HTML block (`32`).
  static const int defaultMaxHtmlBlockDepth = 32;

  /// Default maximum rows emitted for a single HTML `<table>` (`1000`).
  static const int defaultMaxHtmlTableRows = 1000;

  /// Default maximum columns emitted for a single HTML `<table>` row (`64`).
  static const int defaultMaxHtmlTableColumns = 64;

  /// Default maximum `colspan` expansion on a single `<td>` or `<th>` (`16`).
  static const int defaultMaxHtmlColspan = 16;

  /// Default maximum `<li>` items emitted across an HTML block (`1000`).
  static const int defaultMaxHtmlListItems = 1000;

  /// Default maximum block AST nodes emitted across an HTML block (`1000`).
  static const int defaultMaxHtmlBlocks = 1000;

  /// Default maximum inline AST nodes emitted across an HTML block (`4000`).
  static const int defaultMaxHtmlInlines = 4000;

  /// Default maximum nesting depth of inline HTML elements in a paragraph
  /// (`64`).
  static const int defaultMaxHtmlInlineDepth = 64;

  /// Maximum accepted Markdown input length in UTF-16 code units.
  final int maxInputLength;

  /// Maximum allowed block and inline container nesting depth.
  final int maxNestingDepth;

  /// Maximum number of block nodes permitted during parsing.
  final int maxBlocks;

  /// Maximum number of columns permitted per table.
  final int maxTableColumns;

  /// Maximum number of body rows permitted per table.
  final int maxTableRows;

  /// Maximum cumulative raw HTML size allowed before escaping/truncation.
  final int maxHtmlBytes;

  /// Maximum inline scanner/delimiter budget per document.
  final int maxTokens;

  /// Maximum cumulative rendered HTML and reference expansion budget.
  final int maxOutputBytes;

  /// Maximum HTML element nesting depth permitted when resolving HTML blocks.
  final int maxHtmlBlockDepth;

  /// Maximum total rows emitted for a single HTML `<table>`.
  final int maxHtmlTableRows;

  /// Maximum columns emitted for a single HTML `<table>` row.
  final int maxHtmlTableColumns;

  /// Maximum `colspan` expansion permitted on a single HTML `<td>` or `<th>`.
  final int maxHtmlColspan;

  /// Maximum `<li>` items emitted when resolving an HTML block fragment.
  final int maxHtmlListItems;

  /// Maximum block AST nodes emitted when resolving an HTML block fragment.
  final int maxHtmlBlocks;

  /// Maximum inline AST nodes emitted when resolving an HTML block fragment.
  final int maxHtmlInlines;

  /// Maximum nesting depth of the inline HTML elements that raw HTML tags
  /// open in an HTML block, and in a paragraph, heading or table cell under
  /// `MarkdownOptions.resolveHtml`.
  ///
  /// Every `<a>`, `<kbd>` and phrasing element that
  /// `MarkdownOptions.htmlTagSet` keeps (`<b>`, `<i>`, `<mark>`, `<sub>`,
  /// `<span>` and
  /// the rest, and `<abbr>`, `<cite>`, `<dfn>`, `<small>` and `<u>`
  /// under `MarkdownHtmlTagSet.engine`) that is open counts one level, whether
  /// or not its closing tag follows. An opening tag that would open an element
  /// deeper than this creates no element: a skipped-tag marker stands in its
  /// place, which the views do not draw and the HTML export writes as its
  /// sanitized tag, the text after it joins the deepest open element, and a
  /// closing tag pairs with the nearest open element of its name as it does
  /// below the limit. A tag that closes itself (`<a id="x"/>`, `<kbd/>`,
  /// `<i/>`) holds nothing, so it is read at any depth and adds at most one
  /// leaf level.
  /// Markdown emphasis, links and other Markdown containers count against
  /// [maxNestingDepth] instead, and the HTML elements that are not phrasing
  /// content against [maxHtmlBlockDepth].
  final int maxHtmlInlineDepth;

  /// Returns a copy of these budgets with the specified fields replaced.
  MarkdownBudgets copyWith({
    int? maxInputLength,
    int? maxNestingDepth,
    int? maxBlocks,
    int? maxTableColumns,
    int? maxTableRows,
    int? maxHtmlBytes,
    int? maxTokens,
    int? maxOutputBytes,
    int? maxHtmlBlockDepth,
    int? maxHtmlTableRows,
    int? maxHtmlTableColumns,
    int? maxHtmlColspan,
    int? maxHtmlListItems,
    int? maxHtmlBlocks,
    int? maxHtmlInlines,
    int? maxHtmlInlineDepth,
  }) {
    return MarkdownBudgets(
      maxInputLength: maxInputLength ?? this.maxInputLength,
      maxNestingDepth: maxNestingDepth ?? this.maxNestingDepth,
      maxBlocks: maxBlocks ?? this.maxBlocks,
      maxTableColumns: maxTableColumns ?? this.maxTableColumns,
      maxTableRows: maxTableRows ?? this.maxTableRows,
      maxHtmlBytes: maxHtmlBytes ?? this.maxHtmlBytes,
      maxTokens: maxTokens ?? this.maxTokens,
      maxOutputBytes: maxOutputBytes ?? this.maxOutputBytes,
      maxHtmlBlockDepth: maxHtmlBlockDepth ?? this.maxHtmlBlockDepth,
      maxHtmlTableRows: maxHtmlTableRows ?? this.maxHtmlTableRows,
      maxHtmlTableColumns: maxHtmlTableColumns ?? this.maxHtmlTableColumns,
      maxHtmlColspan: maxHtmlColspan ?? this.maxHtmlColspan,
      maxHtmlListItems: maxHtmlListItems ?? this.maxHtmlListItems,
      maxHtmlBlocks: maxHtmlBlocks ?? this.maxHtmlBlocks,
      maxHtmlInlines: maxHtmlInlines ?? this.maxHtmlInlines,
      maxHtmlInlineDepth: maxHtmlInlineDepth ?? this.maxHtmlInlineDepth,
    );
  }

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is MarkdownBudgets &&
          maxInputLength == other.maxInputLength &&
          maxNestingDepth == other.maxNestingDepth &&
          maxBlocks == other.maxBlocks &&
          maxTableColumns == other.maxTableColumns &&
          maxTableRows == other.maxTableRows &&
          maxHtmlBytes == other.maxHtmlBytes &&
          maxTokens == other.maxTokens &&
          maxOutputBytes == other.maxOutputBytes &&
          maxHtmlBlockDepth == other.maxHtmlBlockDepth &&
          maxHtmlTableRows == other.maxHtmlTableRows &&
          maxHtmlTableColumns == other.maxHtmlTableColumns &&
          maxHtmlColspan == other.maxHtmlColspan &&
          maxHtmlListItems == other.maxHtmlListItems &&
          maxHtmlBlocks == other.maxHtmlBlocks &&
          maxHtmlInlines == other.maxHtmlInlines &&
          maxHtmlInlineDepth == other.maxHtmlInlineDepth;

  @override
  int get hashCode => Object.hash(
    maxInputLength,
    maxNestingDepth,
    maxBlocks,
    maxTableColumns,
    maxTableRows,
    maxHtmlBytes,
    maxTokens,
    maxOutputBytes,
    maxHtmlBlockDepth,
    maxHtmlTableRows,
    maxHtmlTableColumns,
    maxHtmlColspan,
    maxHtmlListItems,
    maxHtmlBlocks,
    maxHtmlInlines,
    maxHtmlInlineDepth,
  );

  @override
  String toString() =>
      'MarkdownBudgets('
      'maxInputLength: $maxInputLength, '
      'maxNestingDepth: $maxNestingDepth, '
      'maxBlocks: $maxBlocks, '
      'maxTableColumns: $maxTableColumns, '
      'maxTableRows: $maxTableRows, '
      'maxHtmlBytes: $maxHtmlBytes, '
      'maxTokens: $maxTokens, '
      'maxOutputBytes: $maxOutputBytes, '
      'maxHtmlBlockDepth: $maxHtmlBlockDepth, '
      'maxHtmlTableRows: $maxHtmlTableRows, '
      'maxHtmlTableColumns: $maxHtmlTableColumns, '
      'maxHtmlColspan: $maxHtmlColspan, '
      'maxHtmlListItems: $maxHtmlListItems, '
      'maxHtmlBlocks: $maxHtmlBlocks, '
      'maxHtmlInlines: $maxHtmlInlines, '
      'maxHtmlInlineDepth: $maxHtmlInlineDepth)';
}
