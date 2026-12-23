import 'ast.dart';
import 'block_direction.dart' show HtmlDirection;
import 'html_block_parser.dart' show foldFeedInlinesOf;
import 'options.dart';
import 'security.dart';
import 'url_utils.dart';

const List<String> _headingTags = <String>['h1', 'h2', 'h3', 'h4', 'h5', 'h6'];

/// Returns the index of [level]'s heading tag in `h1`..`h6` (`0..5`), with
/// [level] clamped to `1..6`.
@pragma('vm:prefer-inline')
int markdownHeadingTagIndexOf(int level) =>
    level < 1 ? 0 : (level > 6 ? 5 : level - 1);

/// Returns the lowercase HTML heading element tag (`'h1'`..`'h6'`) for [level],
/// clamped to `1..6`.
@pragma('vm:prefer-inline')
String markdownHeadingTagOf(int level) =>
    _headingTags[markdownHeadingTagIndexOf(level)];

/// Returns the lowercase HTML list element tag (`'ol'` or `'ul'`) for
/// [ordered].
@pragma('vm:prefer-inline')
String markdownListTagOf({required bool ordered}) => ordered ? 'ol' : 'ul';

/// Returns the lowercase HTML element tag (`'center'` or `'div'`) for an
/// [AlignedBlockNode] based on [isCenter].
@pragma('vm:prefer-inline')
String markdownAlignedTagOf({required bool isCenter}) =>
    isCenter ? 'center' : 'div';

/// Complete set of lowercase outer HTML element tags emitted for Markdown block
/// and inline AST nodes in pre-filter cmark-gfm parse form.
const Set<String> markdownElementTags = <String>{
  'h1',
  'h2',
  'h3',
  'h4',
  'h5',
  'h6',
  'p',
  'pre',
  'blockquote',
  'ol',
  'ul',
  'li',
  'table',
  'hr',
  'details',
  'figure',
  'center',
  'div',
  'dl',
  'section',
  'br',
  'code',
  'em',
  'strong',
  'del',
  'mark',
  'sub',
  'sup',
  'a',
  'img',
  'math-renderer',
  'kbd',
  'abbr',
  'picture',
};

/// Markdown-emitted inline element tags that belong to HTML5's active
/// formatting category, excluding `'a'` (which atomic-feed checks separately).
const Set<String> markdownFormattingInlineTags = <String>{
  'em',
  'strong',
  'code',
};

/// Returns the outer HTML element tag cmark-gfm emits for [block] before
/// post-filters, or `null` when [block] emits no Markdown wrapper element.
///
/// Set [tightItemParagraph] to `true` when [block] is a [ParagraphNode] inside
/// a tight list item, where cmark-gfm emits inline content bare without `<p>`.
@pragma('vm:prefer-inline')
String? markdownBlockElementTagOf(
  MarkdownBlockNode block, {
  bool tightItemParagraph = false,
}) => switch (block) {
  HeadingNode() => markdownHeadingTagOf(block.level),
  ParagraphNode() =>
    (tightItemParagraph || isAnonymousParagraph(block)) ? null : 'p',
  CodeBlockNode() => 'pre',
  MathBlockNode() => 'p',
  BlockQuoteNode() => 'blockquote',
  AlertNode() => 'blockquote',
  ListNode() => markdownListTagOf(ordered: block.ordered),
  ListItemNode() => 'li',
  TableNode() => 'table',
  ThematicBreakNode() => 'hr',
  DetailsBlockNode() => 'details',
  FigureBlockNode() => 'figure',
  AlignedBlockNode() => markdownAlignedTagOf(
    isCenter: rawAlignedIsCenterTag(block),
  ),
  DefinitionListNode() => 'dl',
  FootnoteSectionNode() => 'section',
  FootnoteDefinitionNode() => 'li',
  FrontmatterNode() => null,
  HtmlBlockNode() => null,
};

/// Returns the outer HTML element tag cmark-gfm emits for [node] before
/// post-filters, or `null` for plain text, raw HTML, or newline soft breaks.
@pragma('vm:prefer-inline')
String? markdownInlineElementTagOf(
  MarkdownInlineNode node, {
  bool softBreakAsHardBreak = false,
}) => switch (node) {
  TextNode() => null,
  SoftBreakNode() => softBreakAsHardBreak ? 'br' : null,
  HardBreakNode() => 'br',
  InlineBreakNode() => 'br',
  CodeSpanNode() => 'code',
  EmphasisNode() => 'em',
  StrongNode() => 'strong',
  StrikethroughNode() => 'del',
  HighlightNode() => 'mark',
  SubscriptNode() => 'sub',
  SuperscriptNode() => 'sup',
  LinkNode() => 'a',
  ImageNode() => 'img',
  MathInlineNode() => 'math-renderer',
  FootnoteRefNode() => 'sup',
  KbdInlineNode() => 'kbd',
  AbbrInlineNode() => 'abbr',
  AnchorInlineNode() => 'a',
  PictureInlineNode() => 'picture',
  RawHtmlInlineNode() => null,
};

/// Writes a disabled GFM task-list checkbox `<input>` element to [buffer].
@pragma('vm:prefer-inline')
void writeTaskCheckboxHtml(StringBuffer buffer, {required bool checked}) {
  if (checked) {
    buffer.write('<input type="checkbox" checked="" disabled="" />');
  } else {
    buffer.write('<input type="checkbox" disabled="" />');
  }
}

/// The HTML `align` attribute of a [TableAlignment.left] table cell.
const String tableAlignLeftAttr = ' align="left"';

/// The HTML `align` attribute of a [TableAlignment.center] table cell.
const String tableAlignCenterAttr = ' align="center"';

/// The HTML `align` attribute of a [TableAlignment.right] table cell.
const String tableAlignRightAttr = ' align="right"';

/// Writes an HTML `align` attribute for [alignment] to [buffer], or nothing
/// for [TableAlignment.none].
@pragma('vm:prefer-inline')
void writeTableAlignmentAttr(StringBuffer buffer, TableAlignment alignment) {
  switch (alignment) {
    case TableAlignment.none:
      return;
    case TableAlignment.left:
      buffer.write(tableAlignLeftAttr);
    case TableAlignment.center:
      buffer.write(tableAlignCenterAttr);
    case TableAlignment.right:
      buffer.write(tableAlignRightAttr);
  }
}

/// Writes an HTML `dir` attribute for [direction] to [buffer], with the
/// keyword in lower case, or nothing for [HtmlDirection.none].
@pragma('vm:prefer-inline')
void writeHtmlDirAttr(StringBuffer buffer, HtmlDirection direction) {
  switch (direction) {
    case HtmlDirection.none:
      return;
    case HtmlDirection.ltr:
      buffer.write(' dir="ltr"');
    case HtmlDirection.rtl:
      buffer.write(' dir="rtl"');
    case HtmlDirection.auto:
      buffer.write(' dir="auto"');
  }
}

/// Writes the GFM footnote back-reference link(s) for [def] with
/// percent-encoded [escapedLabel] directly to [buffer].
void writeFootnoteBackrefsHtml(
  StringBuffer buffer,
  FootnoteDefinitionNode def,
  String escapedLabel,
) {
  final int count = footnoteBackrefCount(def);
  for (int occ = 1; occ <= count; occ++) {
    if (occ > 1) {
      buffer.write(' ');
    }
    writeFootnoteBackrefHtml(buffer, def, escapedLabel, occ);
  }
}

/// How many back references [def] has: one for each reference to it, and
/// one when nothing refers to it.
int footnoteBackrefCount(FootnoteDefinitionNode def) =>
    def.referenceCount > 0 ? def.referenceCount : 1;

/// Writes the back reference of [def] to its reference number [occ], from 1,
/// with percent-encoded [escapedLabel] directly to [buffer].
void writeFootnoteBackrefHtml(
  StringBuffer buffer,
  FootnoteDefinitionNode def,
  String escapedLabel,
  int occ,
) {
  buffer
    ..write('<a href="#fnref-')
    ..write(escapedLabel);
  if (occ > 1) {
    buffer
      ..write('-')
      ..write(occ);
  }
  buffer
    ..write('" class="footnote-backref" data-footnote-backref ')
    ..write('data-footnote-backref-idx="')
    ..write(def.index);
  if (occ > 1) {
    buffer
      ..write('-')
      ..write(occ);
  }
  buffer
    ..write('" aria-label="Back to reference ')
    ..write(def.index);
  if (occ > 1) {
    buffer
      ..write('-')
      ..write(occ);
  }
  buffer.write('">↩');
  if (occ > 1) {
    buffer
      ..write('<sup class="footnote-ref">')
      ..write(occ)
      ..write('</sup>');
  }
  buffer.write('</a>');
}

bool _emitsNothingInParseForm(MarkdownBlockNode block) =>
    block is FrontmatterNode ||
    (block is HtmlBlockNode && block.literal.isEmpty);

/// Emits pre-filter cmark-gfm parse-form HTML for Markdown blocks and inline
/// subtrees under [options], suitable for feeding into `HtmlTreeBuilder`.
///
/// Kept separate from `HtmlRenderer`'s string writer so the default `toHtml`
/// path remains monomorphic. Both write the tags [markdownBlockElementTagOf]
/// and [markdownInlineElementTagOf] name, the writer as one literal per tag,
/// and both share the tag and fragment writers in this library.
final class HtmlParseFormEmitter {
  /// Creates an [HtmlParseFormEmitter] configured with [options].
  const HtmlParseFormEmitter({this.options = const MarkdownOptions()});

  /// Options controlling surface final-newline handling, soft breaks, and
  /// Markdown-level HTML choices.
  final MarkdownOptions options;

  /// Emits pre-filter cmark-gfm parse-form HTML for a top-level [blocks] list.
  ///
  /// Writes `'\n'` after each emitted block except after the final emitted
  /// block when [MarkdownOptions.githubSurface] omits the final newline
  /// (`!githubSurfaceFacts(options.githubSurface).feedsFinalNewline`). Trailing
  /// [FrontmatterNode]s and empty-literal [HtmlBlockNode]s are skipped when
  /// finding the final emitted block.
  String emitBlocks(List<MarkdownBlockNode> blocks) {
    if (blocks.isEmpty) {
      return '';
    }
    int lastEmitted = blocks.length - 1;
    while (lastEmitted >= 0 && _emitsNothingInParseForm(blocks[lastEmitted])) {
      lastEmitted--;
    }
    if (lastEmitted < 0) {
      return '';
    }
    final bool feedsFinalNewline = githubSurfaceFacts(
      options.githubSurface,
    ).feedsFinalNewline;
    final _HtmlParseFormWriter writer = _HtmlParseFormWriter(options: options);
    for (int i = 0; i <= lastEmitted; i++) {
      writer.emitBlock(
        blocks[i],
        trailingNewline: i < lastEmitted || feedsFinalNewline,
      );
    }
    return writer.buffer.toString();
  }

  /// Emits pre-filter cmark-gfm parse-form HTML for a single [block].
  ///
  /// When [includeTrailingNewline] is `false`, omits the trailing `'\n'` after
  /// [block]. Set [tightItemParagraph] to `true` when [block] is a
  /// [ParagraphNode] inside a tight list item so its inline content is emitted
  /// bare without `<p>`.
  String emitBlock(
    MarkdownBlockNode block, {
    bool includeTrailingNewline = true,
    bool tightItemParagraph = false,
  }) {
    final _HtmlParseFormWriter writer = _HtmlParseFormWriter(options: options);
    writer.emitBlock(
      block,
      trailingNewline: includeTrailingNewline,
      tightItemParagraph: tightItemParagraph,
    );
    return writer.buffer.toString();
  }

  /// Emits pre-filter cmark-gfm parse-form HTML for a list of [inlines].
  String emitInlines(List<MarkdownInlineNode> inlines) {
    if (inlines.isEmpty) {
      return '';
    }
    final _HtmlParseFormWriter writer = _HtmlParseFormWriter(options: options);
    writer.emitInlines(inlines);
    return writer.buffer.toString();
  }
}

final class _HtmlParseFormWriter {
  _HtmlParseFormWriter({required this.options});

  final MarkdownOptions options;
  final StringBuffer buffer = StringBuffer();
  bool _inStrong = false;

  void _emitNestedBlocks(List<MarkdownBlockNode> blocks) {
    for (int i = 0; i < blocks.length; i++) {
      emitBlock(blocks[i], trailingNewline: true);
    }
  }

  void emitBlock(
    MarkdownBlockNode block, {
    required bool trailingNewline,
    bool tightItemParagraph = false,
  }) {
    switch (block) {
      case FrontmatterNode():
        return;
      case HeadingNode():
        final String tag = markdownBlockElementTagOf(block)!;
        buffer
          ..write('<')
          ..write(tag)
          ..write('>');
        emitInlines(rawHeadingInlines(block));
        buffer
          ..write('</')
          ..write(tag)
          ..write('>');
        if (trailingNewline) {
          buffer.writeln();
        }
      case ParagraphNode():
        final String? tag = markdownBlockElementTagOf(
          block,
          tightItemParagraph: tightItemParagraph,
        );
        if (tag != null) {
          buffer
            ..write('<')
            ..write(tag)
            ..write('>');
          emitInlines(rawParagraphInlines(block));
          buffer
            ..write('</')
            ..write(tag)
            ..write('>');
        } else {
          emitInlines(rawParagraphInlines(block));
        }
        if (trailingNewline) {
          buffer.writeln();
        }
      case CodeBlockNode():
        final String tag = markdownBlockElementTagOf(block)!;
        buffer
          ..write('<')
          ..write(tag)
          ..write('><code');
        final String? lang = block.language;
        if (block.isFenced && lang != null && lang.isNotEmpty) {
          buffer.write(' class="language-');
          writeEscapedHtml(buffer, lang);
          buffer.write('"');
        }
        buffer.write('>');
        writeEscapedHtml(buffer, block.literal);
        buffer
          ..write('</code></')
          ..write(tag)
          ..write('>');
        if (trailingNewline) {
          buffer.writeln();
        }
      case MathBlockNode():
        final String tag = markdownBlockElementTagOf(block)!;
        buffer
          ..write('<')
          ..write(tag)
          ..write('><math-renderer class="js-display-math">\$\$\n');
        writeEscapedHtml(buffer, block.latex);
        buffer
          ..write('\n\$\$</math-renderer></')
          ..write(tag)
          ..write('>');
        if (trailingNewline) {
          buffer.writeln();
        }
      case BlockQuoteNode():
        final String tag = markdownBlockElementTagOf(block)!;
        buffer
          ..write('<')
          ..write(tag)
          ..writeln('>');
        _emitNestedBlocks(rawBlockQuoteChildren(block));
        buffer
          ..write('</')
          ..write(tag)
          ..write('>');
        if (trailingNewline) {
          buffer.writeln();
        }
      case AlertNode():
        final String tag = markdownBlockElementTagOf(block)!;
        buffer
          ..write('<')
          ..write(tag)
          ..writeln('>');
        _emitNestedBlocks(rawAlertChildren(block));
        buffer
          ..write('</')
          ..write(tag)
          ..write('>');
        if (trailingNewline) {
          buffer.writeln();
        }
      case ListNode():
        final String tag = markdownBlockElementTagOf(block)!;
        if (block.ordered && block.start != 1) {
          buffer
            ..write('<')
            ..write(tag)
            ..write(' start="')
            ..write(block.start)
            ..writeln('">');
        } else {
          buffer
            ..write('<')
            ..write(tag)
            ..writeln('>');
        }
        final List<ListItemNode> items = rawListItems(block);
        for (int i = 0; i < items.length; i++) {
          _emitListItem(
            items[i],
            tight: block.isItemTight(i),
            trailingNewline: true,
          );
        }
        buffer
          ..write('</')
          ..write(tag)
          ..write('>');
        if (trailingNewline) {
          buffer.writeln();
        }
      case ListItemNode():
        _emitListItem(
          block,
          tight: block.tight ?? false,
          trailingNewline: trailingNewline,
        );
      case TableNode():
        _emitTable(block, trailingNewline: trailingNewline);
      case ThematicBreakNode():
        final String tag = markdownBlockElementTagOf(block)!;
        buffer
          ..write('<')
          ..write(tag)
          ..write(' />');
        if (trailingNewline) {
          buffer.writeln();
        }
      case HtmlBlockNode():
        final String raw = block.literal;
        if (raw.isEmpty) {
          return;
        }
        if (trailingNewline) {
          buffer.write(raw);
          if (!raw.endsWith('\n')) {
            buffer.writeln();
          }
        } else if (raw.endsWith('\n')) {
          buffer.write(raw.substring(0, raw.length - 1));
        } else {
          buffer.write(raw);
        }
      case DetailsBlockNode():
        final String tag = markdownBlockElementTagOf(block)!;
        buffer
          ..write('<')
          ..write(tag);
        if (block.initiallyOpen) {
          buffer.write(' open');
        }
        buffer.writeln('>');
        if (!options.resolveHtml || rawDetailsHasSummaryElement(block)) {
          buffer.write('<summary>');
          final List<MarkdownInlineNode> summaryInlines =
              rawDetailsSummaryInlines(block);
          if (summaryInlines.isNotEmpty) {
            emitInlines(summaryInlines);
          } else {
            writeEscapedHtml(buffer, block.summary);
          }
          buffer.writeln('</summary>');
        }
        _emitNestedBlocks(rawDetailsChildren(block));
        buffer
          ..write('</')
          ..write(tag)
          ..write('>');
        if (trailingNewline) {
          buffer.writeln();
        }
      case AlignedBlockNode():
        final bool isCenter = rawAlignedIsCenterTag(block);
        final String tag = markdownBlockElementTagOf(block)!;
        buffer
          ..write('<')
          ..write(tag);
        if (rawAlignedHasExplicitAlign(block) ||
            (!isCenter && block.alignment != TableAlignment.none)) {
          buffer
            ..write(' align="')
            ..write(block.alignment.name)
            ..write('"');
        }
        final String? anchorId = rawAlignedAnchorId(block);
        if (anchorId != null && anchorId.isNotEmpty) {
          buffer.write(' id="');
          writeEscapedHtml(buffer, anchorId);
          buffer.write('"');
        }
        buffer.writeln('>');
        _emitNestedBlocks(rawAlignedChildren(block));
        buffer
          ..write('</')
          ..write(tag)
          ..write('>');
        if (trailingNewline) {
          buffer.writeln();
        }
      case FigureBlockNode():
        final String tag = markdownBlockElementTagOf(block)!;
        buffer
          ..write('<')
          ..write(tag)
          ..writeln('>');
        final List<MarkdownBlockNode> children = rawFigureChildren(block);
        final int split = block.captionPosition;
        for (int i = 0; i < split; i++) {
          emitBlock(children[i], trailingNewline: true);
        }
        if (block.hasCaption) {
          buffer.write('<figcaption>');
          final List<MarkdownInlineNode> capInlines = rawFigureCaptionInlines(
            block,
          );
          if (capInlines.isNotEmpty) {
            emitInlines(capInlines);
          } else {
            writeEscapedHtml(buffer, block.caption ?? '');
          }
          buffer.writeln('</figcaption>');
        }
        for (int i = split; i < children.length; i++) {
          emitBlock(children[i], trailingNewline: true);
        }
        buffer
          ..write('</')
          ..write(tag)
          ..write('>');
        if (trailingNewline) {
          buffer.writeln();
        }
      case DefinitionListNode():
        final String tag = markdownBlockElementTagOf(block)!;
        buffer
          ..write('<')
          ..write(tag)
          ..writeln('>');
        final List<DefinitionGroup> groups = rawDefinitionGroups(block);
        for (int i = 0; i < groups.length; i++) {
          final DefinitionGroup group = groups[i];
          buffer.write('<dt>');
          emitInlines(rawDefinitionTerm(group));
          buffer.writeln('</dt>');
          final List<List<MarkdownBlockNode>> defs = rawDefinitionBodies(group);
          for (int j = 0; j < defs.length; j++) {
            final List<MarkdownBlockNode> def = defs[j];
            if (def.length == 1 && def.first is ParagraphNode) {
              buffer.write('<dd>');
              emitInlines(rawParagraphInlines(def.first as ParagraphNode));
              buffer.writeln('</dd>');
            } else {
              buffer.writeln('<dd>');
              _emitNestedBlocks(def);
              buffer.writeln('</dd>');
            }
          }
        }
        buffer
          ..write('</')
          ..write(tag)
          ..write('>');
        if (trailingNewline) {
          buffer.writeln();
        }
      case FootnoteDefinitionNode():
        _emitFootnoteDefinition(block, trailingNewline: trailingNewline);
      case FootnoteSectionNode():
        final String tag = markdownBlockElementTagOf(block)!;
        buffer
          ..write('<')
          ..write(tag)
          ..writeln(' class="footnotes" data-footnotes>')
          ..writeln('<ol>');
        final List<FootnoteDefinitionNode> defs = rawFootnoteSectionDefs(block);
        for (int i = 0; i < defs.length; i++) {
          _emitFootnoteDefinition(defs[i], trailingNewline: true);
        }
        buffer
          ..writeln('</ol>')
          ..write('</')
          ..write(tag)
          ..write('>');
        if (trailingNewline) {
          buffer.writeln();
        }
    }
  }

  void _emitTable(TableNode block, {required bool trailingNewline}) {
    final String tableTag = markdownBlockElementTagOf(block)!;
    buffer
      ..write('<')
      ..write(tableTag)
      ..writeln('>');
    final List<List<MarkdownBlockNode>> captions = rawTableCaptions(block);
    if (captions.isNotEmpty &&
        (!options.resolveHtml || keepsHtmlElement(options, 'caption'))) {
      for (int i = 0; i < captions.length; i++) {
        final List<MarkdownBlockNode> caption = captions[i];
        if (caption.isEmpty) {
          buffer.writeln('<caption></caption>');
        } else if (caption.length == 1 && caption.first is ParagraphNode) {
          buffer.write('<caption>');
          emitInlines(rawParagraphInlines(caption.first as ParagraphNode));
          buffer.writeln('</caption>');
        } else {
          buffer.writeln('<caption>');
          _emitNestedBlocks(caption);
          buffer.writeln('</caption>');
        }
      }
    }
    final List<TableCellNode> headers = rawTableHeaders(block);
    final bool hasHeader = headers.isNotEmpty;
    if (!tableHasRowspan(block) && !tableHoldsBlocks(block)) {
      if (hasHeader) {
        buffer
          ..writeln('<thead>')
          ..writeln('<tr>');
        forEachActiveTableCell(headers, (
          TableCellNode header,
          int col,
          int span,
        ) {
          buffer.write('<th');
          if (span > 1) {
            buffer
              ..write(' colspan="')
              ..write(span)
              ..write('"');
          }
          writeTableAlignmentAttr(buffer, header.alignment);
          buffer.write('>');
          emitInlines(rawTableCellInlines(header));
          buffer.writeln('</th>');
        });
        buffer
          ..writeln('</tr>')
          ..writeln('</thead>');
      }
      final List<List<TableCellNode>> rows = rawTableRows(block);
      if (rows.isNotEmpty) {
        buffer.writeln('<tbody>');
        for (int r = 0; r < rows.length; r++) {
          buffer.writeln('<tr>');
          forEachActiveTableCell(rows[r], (
            TableCellNode cell,
            int col,
            int span,
          ) {
            final String cellTag = rawTableCellIsHtmlHeader(cell) ? 'th' : 'td';
            buffer
              ..write('<')
              ..write(cellTag);
            if (span > 1) {
              buffer
                ..write(' colspan="')
                ..write(span)
                ..write('"');
            }
            writeTableAlignmentAttr(buffer, cell.alignment);
            buffer.write('>');
            emitInlines(rawTableCellInlines(cell));
            buffer
              ..write('</')
              ..write(cellTag)
              ..writeln('>');
          });
          buffer.writeln('</tr>');
        }
        buffer.writeln('</tbody>');
      }
    } else {
      final HtmlTableGrid<TableCellNode> grid = htmlTableGrid(block);
      if (hasHeader) {
        buffer
          ..writeln('<thead>')
          ..writeln('<tr>');
        _emitPlacedTableRow(grid.rows[0], isHeaderRow: true);
        buffer
          ..writeln('</tr>')
          ..writeln('</thead>');
      }
      final int bodyStart = hasHeader ? 1 : 0;
      if (bodyStart < grid.rowCount) {
        buffer.writeln('<tbody>');
        for (int r = bodyStart; r < grid.rowCount; r++) {
          buffer.writeln('<tr>');
          _emitPlacedTableRow(grid.rows[r], isHeaderRow: false);
          buffer.writeln('</tr>');
        }
        buffer.writeln('</tbody>');
      }
    }
    buffer
      ..write('</')
      ..write(tableTag)
      ..write('>');
    if (trailingNewline) {
      buffer.writeln();
    }
  }

  void _emitPlacedTableRow(
    List<HtmlTablePlacedCell<TableCellNode>> placedRow, {
    required bool isHeaderRow,
  }) {
    for (int i = 0; i < placedRow.length; i++) {
      final HtmlTablePlacedCell<TableCellNode> placed = placedRow[i];
      final TableCellNode cell = placed.cell;
      final String cellTag = isHeaderRow || rawTableCellIsHtmlHeader(cell)
          ? 'th'
          : 'td';
      buffer
        ..write('<')
        ..write(cellTag);
      writeTableAlignmentAttr(buffer, cell.alignment);
      if (placed.colspan > 1) {
        buffer
          ..write(' colspan="')
          ..write(placed.colspan)
          ..write('"');
      }
      if (placed.rowspan > 1) {
        buffer
          ..write(' rowspan="')
          ..write(placed.rowspan)
          ..write('"');
      }
      final List<MarkdownBlockNode> cellBlocks = rawTableCellBlocks(cell);
      if (cellBlocks.isNotEmpty) {
        buffer.writeln('>');
        _emitNestedBlocks(cellBlocks);
        buffer
          ..write('</')
          ..write(cellTag)
          ..writeln('>');
      } else {
        buffer.write('>');
        emitInlines(rawTableCellInlines(cell));
        buffer
          ..write('</')
          ..write(cellTag)
          ..writeln('>');
      }
    }
  }

  void _emitListItem(
    ListItemNode item, {
    required bool tight,
    required bool trailingNewline,
  }) {
    final String itemTag = markdownBlockElementTagOf(item)!;
    final List<MarkdownBlockNode> children = rawListItemChildren(item);
    if (children.isEmpty) {
      if (item.taskState != null) {
        buffer
          ..write('<')
          ..write(itemTag)
          ..write('>');
        writeTaskCheckboxHtml(buffer, checked: item.taskState!);
        buffer
          ..write('</')
          ..write(itemTag)
          ..write('>');
      } else {
        buffer
          ..write('<')
          ..write(itemTag)
          ..write('></')
          ..write(itemTag)
          ..write('>');
      }
      if (trailingNewline) {
        buffer.writeln();
      }
      return;
    }

    if (tight) {
      for (int i = 0; i < children.length; i++) {
        final MarkdownBlockNode child = children[i];
        final bool isFirst = i == 0;
        final bool isLast = i == children.length - 1;
        if (child is ParagraphNode) {
          if (isFirst) {
            buffer
              ..write('<')
              ..write(itemTag)
              ..write('>');
            if (item.taskState != null) {
              writeTaskCheckboxHtml(buffer, checked: item.taskState!);
              buffer.write(' ');
            }
          } else if (children[i - 1] is ParagraphNode) {
            buffer.writeln();
          }
          emitInlines(rawParagraphInlines(child));
          if (isLast) {
            buffer
              ..write('</')
              ..write(itemTag)
              ..write('>');
            if (trailingNewline) {
              buffer.writeln();
            }
          } else if (children[i + 1] is! ParagraphNode) {
            buffer.writeln();
          }
        } else {
          if (isFirst) {
            buffer
              ..write('<')
              ..write(itemTag)
              ..writeln('>');
            if (item.taskState != null) {
              writeTaskCheckboxHtml(buffer, checked: item.taskState!);
              buffer.writeln();
            }
          }
          emitBlock(child, trailingNewline: true);
          if (isLast) {
            buffer
              ..write('</')
              ..write(itemTag)
              ..write('>');
            if (trailingNewline) {
              buffer.writeln();
            }
          }
        }
      }
      return;
    }

    buffer
      ..write('<')
      ..write(itemTag)
      ..writeln('>');
    for (int i = 0; i < children.length; i++) {
      final MarkdownBlockNode child = children[i];
      if (i == 0 && item.taskState != null && child is ParagraphNode) {
        if (isAnonymousParagraph(child)) {
          writeTaskCheckboxHtml(buffer, checked: item.taskState!);
          buffer.write(' ');
          emitInlines(rawParagraphInlines(child));
          buffer.writeln();
        } else {
          buffer.write('<p>');
          writeTaskCheckboxHtml(buffer, checked: item.taskState!);
          buffer.write(' ');
          emitInlines(rawParagraphInlines(child));
          buffer.writeln('</p>');
        }
      } else {
        if (i == 0 && item.taskState != null) {
          writeTaskCheckboxHtml(buffer, checked: item.taskState!);
          buffer.writeln();
        }
        emitBlock(child, trailingNewline: true);
      }
    }
    buffer
      ..write('</')
      ..write(itemTag)
      ..write('>');
    if (trailingNewline) {
      buffer.writeln();
    }
  }

  void _emitFootnoteDefinition(
    FootnoteDefinitionNode def, {
    required bool trailingNewline,
  }) {
    final String defTag = markdownBlockElementTagOf(def)!;
    final String escapedLabel = percentEncodeHrefFragment(def.label);
    buffer
      ..write('<')
      ..write(defTag)
      ..write(' id="fn-')
      ..write(escapedLabel)
      ..writeln('">');
    final List<MarkdownBlockNode> children = rawFootnoteDefChildren(def);
    if (children.isEmpty) {
      writeFootnoteBackrefsHtml(buffer, def, escapedLabel);
      buffer
        ..writeln()
        ..write('</')
        ..write(defTag)
        ..write('>');
      if (trailingNewline) {
        buffer.writeln();
      }
      return;
    }
    for (int i = 0; i < children.length; i++) {
      final MarkdownBlockNode child = children[i];
      final bool isLast = i == children.length - 1;
      if (isLast && child is ParagraphNode && !isAnonymousParagraph(child)) {
        buffer.write('<p>');
        emitInlines(rawParagraphInlines(child));
        buffer.write(' ');
        writeFootnoteBackrefsHtml(buffer, def, escapedLabel);
        buffer.writeln('</p>');
      } else {
        emitBlock(child, trailingNewline: true);
        if (isLast) {
          writeFootnoteBackrefsHtml(buffer, def, escapedLabel);
          buffer.writeln();
        }
      }
    }
    buffer
      ..write('</')
      ..write(defTag)
      ..write('>');
    if (trailingNewline) {
      buffer.writeln();
    }
  }

  /// Writes [nodes] with their raw tags as the source writes them
  /// ([foldFeedInlinesOf]): the end tag of a raw-text element that an
  /// earlier block opened belongs to no pair of its own block.
  void emitInlines(List<MarkdownInlineNode> nodes) {
    final List<MarkdownInlineNode> written = foldFeedInlinesOf(nodes);
    for (int i = 0; i < written.length; i++) {
      _emitInline(written[i]);
    }
  }

  void _emitInline(MarkdownInlineNode node) {
    switch (node) {
      case TextNode():
        writeEscapedHtml(buffer, node.text);
      case SoftBreakNode():
        final String? tag = markdownInlineElementTagOf(
          node,
          softBreakAsHardBreak: options.softBreakAsHardBreak,
        );
        if (tag != null) {
          buffer
            ..write('<')
            ..write(tag)
            ..writeln('>');
        } else {
          buffer.writeln();
        }
      case HardBreakNode():
        final String tag = markdownInlineElementTagOf(node)!;
        buffer
          ..write('<')
          ..write(tag)
          ..writeln('>');
      case InlineBreakNode():
        final String tag = markdownInlineElementTagOf(node)!;
        buffer
          ..write('<')
          ..write(tag)
          ..write('>');
      case CodeSpanNode():
        final String tag = markdownInlineElementTagOf(node)!;
        buffer
          ..write('<')
          ..write(tag)
          ..write('>');
        writeEscapedHtml(buffer, node.literal);
        buffer
          ..write('</')
          ..write(tag)
          ..write('>');
      case EmphasisNode():
        final String tag = markdownInlineElementTagOf(node)!;
        final bool prevStrong = _inStrong;
        _inStrong = false;
        buffer
          ..write('<')
          ..write(tag)
          ..write('>');
        emitInlines(rawEmphasisChildren(node));
        buffer
          ..write('</')
          ..write(tag)
          ..write('>');
        _inStrong = prevStrong;
      case StrongNode():
        if (options.collapseNestedStrong && _inStrong) {
          emitInlines(rawStrongChildren(node));
        } else {
          final String tag = markdownInlineElementTagOf(node)!;
          final bool prev = _inStrong;
          _inStrong = true;
          buffer
            ..write('<')
            ..write(tag)
            ..write('>');
          emitInlines(rawStrongChildren(node));
          buffer
            ..write('</')
            ..write(tag)
            ..write('>');
          _inStrong = prev;
        }
      case StrikethroughNode():
        final String tag = markdownInlineElementTagOf(node)!;
        buffer
          ..write('<')
          ..write(tag)
          ..write('>');
        emitInlines(rawStrikethroughChildren(node));
        buffer
          ..write('</')
          ..write(tag)
          ..write('>');
      case HighlightNode():
        final String tag = markdownInlineElementTagOf(node)!;
        buffer
          ..write('<')
          ..write(tag)
          ..write('>');
        emitInlines(rawHighlightChildren(node));
        buffer
          ..write('</')
          ..write(tag)
          ..write('>');
      case SubscriptNode():
        final String tag = markdownInlineElementTagOf(node)!;
        buffer
          ..write('<')
          ..write(tag)
          ..write('>');
        emitInlines(rawSubscriptChildren(node));
        buffer
          ..write('</')
          ..write(tag)
          ..write('>');
      case SuperscriptNode():
        final String tag = markdownInlineElementTagOf(node)!;
        buffer
          ..write('<')
          ..write(tag)
          ..write('>');
        emitInlines(rawSuperscriptChildren(node));
        buffer
          ..write('</')
          ..write(tag)
          ..write('>');
      case LinkNode():
        final String tag = markdownInlineElementTagOf(node)!;
        final bool blocked =
            isBlockedLinkNode(node) ||
            (options.sanitizeUrls &&
                node.destination.isNotEmpty &&
                !options.urlPolicy.isAllowed(node.destination));
        buffer
          ..write('<')
          ..write(tag);
        final String? anchorId = rawLinkAnchorId(node);
        if (anchorId != null && anchorId.isNotEmpty) {
          buffer.write(' id="');
          writeEscapedHtml(buffer, anchorId);
          buffer.write('"');
        }
        final String? anchorName = rawLinkAnchorName(node);
        if (anchorName != null && anchorName.isNotEmpty) {
          buffer.write(' name="');
          writeEscapedHtml(buffer, anchorName);
          buffer.write('"');
        }
        if (!blocked) {
          buffer
            ..write(' href="')
            ..write(percentEncodeUrl(node.destination))
            ..write('"');
        }
        if (node.title != null) {
          buffer.write(' title="');
          writeEscapedHtml(buffer, node.title!);
          buffer.write('"');
        }
        buffer.write('>');
        emitInlines(rawLinkChildren(node));
        buffer
          ..write('</')
          ..write(tag)
          ..write('>');
      case ImageNode():
        final String tag = markdownInlineElementTagOf(node)!;
        final bool blocked =
            isBlockedImageNode(node) ||
            (options.sanitizeUrls &&
                node.destination.isNotEmpty &&
                !options.effectiveImageUrlPolicy.isAllowed(node.destination));
        buffer
          ..write('<')
          ..write(tag);
        if (!blocked) {
          buffer
            ..write(' src="')
            ..write(percentEncodeUrl(node.destination))
            ..write('"');
        }
        buffer.write(' alt="');
        writeEscapedHtml(buffer, node.alt);
        buffer.write('"');
        if (node.title != null) {
          buffer.write(' title="');
          writeEscapedHtml(buffer, node.title!);
          buffer.write('"');
        }
        final String? widthStr = node.widthText ?? node.width?.toString();
        if (widthStr != null && widthStr.isNotEmpty) {
          buffer.write(' width="');
          writeEscapedHtml(buffer, widthStr);
          buffer.write('"');
        }
        final String? heightStr = node.heightText ?? node.height?.toString();
        if (heightStr != null && heightStr.isNotEmpty) {
          buffer.write(' height="');
          writeEscapedHtml(buffer, heightStr);
          buffer.write('"');
        }
        if (node.align != null) {
          buffer.write(' align="');
          writeEscapedHtml(buffer, node.align!);
          buffer.write('"');
        }
        buffer.write(' />');
      case MathInlineNode():
        final String tag = markdownInlineElementTagOf(node)!;
        buffer
          ..write('<')
          ..write(tag)
          ..write(r' class="js-inline-math">$');
        writeEscapedHtml(buffer, node.latex);
        buffer
          ..write(r'$</')
          ..write(tag)
          ..write('>');
      case FootnoteRefNode():
        final String tag = markdownInlineElementTagOf(node)!;
        final String escaped = percentEncodeHrefFragment(node.label);
        final String occSuffix = node.occurrenceIndex > 1
            ? '-${node.occurrenceIndex}'
            : '';
        buffer
          ..write('<')
          ..write(tag)
          ..write(' class="footnote-ref"><a href="#fn-')
          ..write(escaped)
          ..write('" id="fnref-')
          ..write(escaped)
          ..write(occSuffix)
          ..write('" data-footnote-ref>')
          ..write(node.index)
          ..write('</a></')
          ..write(tag)
          ..write('>');
      case KbdInlineNode():
        final String tag = markdownInlineElementTagOf(node)!;
        buffer
          ..write('<')
          ..write(tag)
          ..write('>');
        emitInlines(rawKbdChildren(node));
        buffer
          ..write('</')
          ..write(tag)
          ..write('>');
      case AbbrInlineNode():
        final String tag = markdownInlineElementTagOf(node)!;
        buffer
          ..write('<')
          ..write(tag)
          ..write(' title="');
        writeEscapedHtml(buffer, node.title);
        buffer.write('">');
        emitInlines(rawAbbrChildren(node));
        buffer
          ..write('</')
          ..write(tag)
          ..write('>');
      case AnchorInlineNode():
        final String tag = markdownInlineElementTagOf(node)!;
        buffer
          ..write('<')
          ..write(tag);
        if (rawAnchorHasExplicitId(node) && node.id.isNotEmpty) {
          buffer.write(' id="');
          writeEscapedHtml(buffer, node.id);
          buffer.write('"');
        }
        if (node.name != null && node.name!.isNotEmpty) {
          buffer.write(' name="');
          writeEscapedHtml(buffer, node.name!);
          buffer.write('"');
        }
        buffer.write('>');
        emitInlines(rawAnchorChildren(node));
        buffer
          ..write('</')
          ..write(tag)
          ..write('>');
      case PictureInlineNode():
        final String tag = markdownInlineElementTagOf(node)!;
        final String light = options.sanitizeUrls
            ? options.effectiveImageUrlPolicy.sanitize(node.lightSource)
            : node.lightSource;
        final String dark = options.sanitizeUrls
            ? sanitizeSrcset(node.darkSource, options.effectiveImageUrlPolicy)
            : node.darkSource;
        final List<SrcsetCandidate> darkCandidates = dark.isEmpty
            ? const <SrcsetCandidate>[]
            : parseSrcsetCandidates(dark);
        buffer
          ..write('<')
          ..write(tag)
          ..write('>');
        if (darkCandidates.isNotEmpty) {
          buffer.write('<source media="(prefers-color-scheme: dark)" srcset="');
          for (int i = 0; i < darkCandidates.length; i++) {
            if (i > 0) {
              buffer.write(', ');
            }
            final SrcsetCandidate candidate = darkCandidates[i];
            buffer.write(percentEncodeUrl(candidate.url));
            if (candidate.descriptor.isNotEmpty) {
              buffer.write(' ');
              writeEscapedHtml(buffer, candidate.descriptor);
            }
          }
          buffer.write('">');
        }
        if (node.lightSourceSet.isNotEmpty) {
          final String lightSet = options.sanitizeUrls
              ? sanitizeSrcset(
                  node.lightSourceSet,
                  options.effectiveImageUrlPolicy,
                )
              : node.lightSourceSet;
          final List<SrcsetCandidate> lightCandidates = lightSet.isEmpty
              ? const <SrcsetCandidate>[]
              : parseSrcsetCandidates(lightSet);
          if (lightCandidates.isNotEmpty) {
            buffer.write(
              '<source media="(prefers-color-scheme: light)" srcset="',
            );
            for (int i = 0; i < lightCandidates.length; i++) {
              if (i > 0) {
                buffer.write(', ');
              }
              final SrcsetCandidate candidate = lightCandidates[i];
              buffer.write(percentEncodeUrl(candidate.url));
              if (candidate.descriptor.isNotEmpty) {
                buffer.write(' ');
                writeEscapedHtml(buffer, candidate.descriptor);
              }
            }
            buffer.write('">');
          }
        }
        buffer.write('<img');
        if (light.isNotEmpty) {
          buffer
            ..write(' src="')
            ..write(percentEncodeUrl(light))
            ..write('"');
        }
        buffer.write(' alt="');
        writeEscapedHtml(buffer, node.alt);
        buffer.write('"');
        if (node.title != null) {
          buffer.write(' title="');
          writeEscapedHtml(buffer, node.title!);
          buffer.write('"');
        }
        final String? widthStr = node.widthText ?? node.width?.toString();
        if (widthStr != null && widthStr.isNotEmpty) {
          buffer.write(' width="');
          writeEscapedHtml(buffer, widthStr);
          buffer.write('"');
        }
        final String? heightStr = node.heightText ?? node.height?.toString();
        if (heightStr != null && heightStr.isNotEmpty) {
          buffer.write(' height="');
          writeEscapedHtml(buffer, heightStr);
          buffer.write('"');
        }
        if (node.align != null) {
          buffer.write(' align="');
          writeEscapedHtml(buffer, node.align!);
          buffer.write('"');
        }
        buffer
          ..write('></')
          ..write(tag)
          ..write('>');
      case RawHtmlInlineNode():
        buffer.write(node.html);
    }
  }
}
