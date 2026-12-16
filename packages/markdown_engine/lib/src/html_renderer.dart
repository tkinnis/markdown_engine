import 'ast.dart';
import 'budgets.dart';
import 'entities.dart' show firstGithubControlSite;
import 'html_block_parser.dart';
import 'html_render_options.dart';
import 'list_nesting.dart' show ListAncestry;
import 'options.dart';
import 'security.dart';
import 'url_utils.dart';

/// An [HtmlRenderer] for [options] that writes the blocks of one parsed
/// document, whose normalized source has no control site
/// ([firstGithubControlSite]) when [controlFree] holds: its raw HTML blocks
/// are then written with no control replacement to run, which changes no
/// output.
@pragma('vm:prefer-inline')
HtmlRenderer documentHtmlRenderer(
  MarkdownOptions options, {
  required bool controlFree,
}) => HtmlRenderer._(options, controlFree);

/// Renders parsed [MarkdownBlockNode]s into CommonMark `0.31.2` and
/// `cmark-gfm 0.29.0.gfm.13` compliant HTML.
final class HtmlRenderer {
  /// Creates an [HtmlRenderer] configured with [options].
  const HtmlRenderer({this.options = const MarkdownOptions()})
    : _controlFree = false;

  const HtmlRenderer._(this.options, this._controlFree);

  /// Options controlling tagfilter, sanitization, and rendering behavior.
  final MarkdownOptions options;

  /// Whether the blocks rendered come from one document whose normalized
  /// source has no control site (see [documentHtmlRenderer]).
  final bool _controlFree;

  /// Renders [blocks] to an HTML string.
  String render(List<MarkdownBlockNode> blocks) {
    if (blocks.isEmpty) {
      return '';
    }
    final _HtmlRenderState state = _HtmlRenderState(
      options: options,
      budgets: options.effectiveBudgets,
      controlFree: _controlFree,
    );
    state.renderBlocks(blocks);
    return state.buffer.toString();
  }

  /// Renders [blocks] like [render], shaped by the per-call [render] options,
  /// and reports whether `MarkdownBudgets.maxOutputBytes` cut the output.
  ///
  /// With `null` or a default [MarkdownHtmlRenderOptions] the HTML is identical
  /// to [render].
  MarkdownHtmlResult renderWithResult(
    List<MarkdownBlockNode> blocks, {
    MarkdownHtmlRenderOptions? render,
  }) {
    if (blocks.isEmpty) {
      return const MarkdownHtmlResult(html: '', truncated: false);
    }
    final _HtmlRenderState state = _HtmlRenderState(
      options: options,
      budgets: options.effectiveBudgets,
      render: render,
      controlFree: _controlFree,
    );
    state.renderBlocks(blocks);
    return MarkdownHtmlResult(
      html: state.buffer.toString(),
      truncated: state.truncated,
    );
  }

  /// Renders [blocks] as a standalone HTML document and reports whether the
  /// output budget cut the body.
  ///
  /// The layout is fixed: a `<!DOCTYPE html>` document with a UTF-8 charset, a
  /// viewport meta, the escaped [title], and a `<style>` element holding
  /// [stylesheet] when it is not null or empty. No script, external resource or
  /// `<meta http-equiv>` is written. Any `</style` in [stylesheet] is written
  /// as `<\/style` so the CSS cannot close its element. The body is exactly
  /// what [renderWithResult] writes, so raw HTML in the source is governed by
  /// [options] and [render].
  ///
  /// The `truncated` flag covers the output budget only.
  MarkdownHtmlResult renderDocumentWithResult(
    List<MarkdownBlockNode> blocks, {
    String title = '',
    String? stylesheet,
    String lang = 'en',
    MarkdownHtmlRenderOptions? render,
  }) {
    final MarkdownHtmlResult body = renderWithResult(blocks, render: render);
    final StringBuffer out = StringBuffer('<!DOCTYPE html>\n<html lang="');
    writeEscapedHtml(out, lang);
    out.write(
      '">\n<head>\n<meta charset="utf-8">\n'
      '<meta name="viewport" content="width=device-width, initial-scale=1">\n'
      '<title>',
    );
    writeEscapedHtml(out, title);
    out.write('</title>\n');
    if (stylesheet != null && stylesheet.isNotEmpty) {
      out
        ..write('<style>\n')
        ..write(
          stylesheet.replaceAllMapped(
            RegExp('</style', caseSensitive: false),
            (Match m) => '<\\/${m.group(0)!.substring(2)}',
          ),
        )
        ..write('\n</style>\n');
    }
    out
      ..write('</head>\n<body>\n')
      ..write(body.html)
      ..write('</body>\n</html>\n');
    return MarkdownHtmlResult(html: out.toString(), truncated: body.truncated);
  }

  /// Renders [blocks] as a standalone HTML document. See
  /// [renderDocumentWithResult] for the layout.
  String renderDocument(
    List<MarkdownBlockNode> blocks, {
    String title = '',
    String? stylesheet,
    String lang = 'en',
    MarkdownHtmlRenderOptions? render,
  }) => renderDocumentWithResult(
    blocks,
    title: title,
    stylesheet: stylesheet,
    lang: lang,
    render: render,
  ).html;
}

final class _HtmlRenderState {
  _HtmlRenderState({
    required this.options,
    required this.budgets,
    MarkdownHtmlRenderOptions? render,
    required bool controlFree,
  }) : _controlFree = controlFree,
       _idPrefix =
           render?.idPrefix ?? (options.resolveHtml ? userContentIdPrefix : ''),
       _explicitIds = switch (render?.headingIds) {
         null => options.explicitHeadingIds,
         MarkdownHtmlHeadingIds.none => false,
         MarkdownHtmlHeadingIds.explicit || MarkdownHtmlHeadingIds.all => true,
       },
       _slugIds = switch (render?.headingIds) {
         null => options.resolveHtml && options.headingSlugs,
         MarkdownHtmlHeadingIds.none ||
         MarkdownHtmlHeadingIds.explicit => false,
         MarkdownHtmlHeadingIds.all => true,
       },
       _linkFilter = render?.linkFilter,
       _codeBlockHook = render?.codeBlockHtml,
       _mathHook = render?.mathHtml,
       _nestsLists = options.listNesting == MarkdownListNesting.github {
    _rebaseBakedIds = options.resolveHtml && _idPrefix != userContentIdPrefix;
  }

  final MarkdownOptions options;
  final MarkdownBudgets budgets;
  final StringBuffer buffer = StringBuffer();

  /// See [HtmlRenderer._controlFree].
  final bool _controlFree;
  final String _idPrefix;
  final bool _explicitIds;
  final bool _slugIds;
  final MarkdownLinkFilter? _linkFilter;
  final MarkdownHtmlCodeBlockHook? _codeBlockHook;
  final MarkdownHtmlMathHook? _mathHook;
  late final bool _rebaseBakedIds;

  /// Whether the export of a raw HTML block applies GitHub's list nesting
  /// ([MarkdownListNesting.github]), reading [_listAncestry].
  final bool _nestsLists;

  /// The lists around the block being written, kept under [_nestsLists]
  /// only: each list enters it, and a footnote definition starts at
  /// [ListAncestry.footnote].
  ListAncestry _listAncestry = ListAncestry.none;
  int _rawHtmlBytesEmitted = 0;
  bool _inStrong = false;

  /// Whether the inlines being written are inside an `<a>` element written
  /// under `resolveHtml`, where an anchor is written as a `<span>`.
  bool _inAnchorElement = false;

  /// Whether the output budget stopped rendering with nodes remaining.
  bool truncated = false;

  bool get _outputBudgetReached {
    if (buffer.length < budgets.maxOutputBytes) {
      return false;
    }
    truncated = true;
    return true;
  }

  String _prefixed(String id) => ensureIdPrefix(id, _idPrefix);

  /// Writes a hook result verbatim, ending it with a newline.
  void _writeHookBlock(String html) {
    buffer.write(html);
    if (!html.endsWith('\n')) {
      buffer.writeln();
    }
  }

  void renderBlocks(List<MarkdownBlockNode> blocks) {
    final int len = blocks.length;
    for (int i = 0; i < len; i++) {
      if (_outputBudgetReached) {
        return;
      }
      renderBlock(blocks[i]);
    }
  }

  void renderBlock(MarkdownBlockNode block) {
    if (_outputBudgetReached) {
      return;
    }
    switch (block) {
      case FrontmatterNode():
        return;
      case HeadingNode():
        final String tag = 'h${block.level}';
        buffer
          ..write('<')
          ..write(tag);
        final String? rawId = (_explicitIds && block.explicitId != null)
            ? block.explicitId
            : (_slugIds ? block.slug : null);
        if (rawId != null && rawId.isNotEmpty) {
          buffer.write(' id="');
          writeEscapedHtml(buffer, _prefixed(rawId));
          buffer.write('"');
        }
        buffer.write('>');
        renderInlines(rawHeadingInlines(block));
        buffer
          ..write('</')
          ..write(tag)
          ..writeln('>');
      case ParagraphNode():
        buffer.write('<p>');
        renderInlines(rawParagraphInlines(block));
        buffer.writeln('</p>');
      case CodeBlockNode():
        final MarkdownHtmlCodeBlockHook? codeHook = _codeBlockHook;
        if (codeHook != null) {
          final String? custom = codeHook(block);
          if (custom != null) {
            _writeHookBlock(custom);
            return;
          }
        }
        buffer.write('<pre><code');
        final String? lang = block.language;
        if (block.isFenced && lang != null && lang.isNotEmpty) {
          buffer.write(' class="language-');
          writeEscapedHtml(buffer, lang);
          buffer.write('"');
        }
        buffer.write('>');
        writeEscapedHtml(buffer, block.literal);
        buffer.writeln('</code></pre>');
      case BlockQuoteNode():
        buffer.writeln('<blockquote>');
        renderBlocks(rawBlockQuoteChildren(block));
        buffer.writeln('</blockquote>');
      case AlertNode():
        buffer
          ..write('<div class="markdown-alert markdown-alert-')
          ..write(block.kind.name)
          ..writeln('">')
          ..write('<p class="markdown-alert-title">');
        writeEscapedHtml(buffer, block.title);
        buffer.writeln('</p>');
        renderBlocks(rawAlertChildren(block));
        buffer.writeln('</div>');
      case ListNode():
        if (block.ordered) {
          if (block.start == 1) {
            buffer.writeln('<ol>');
          } else {
            buffer
              ..write('<ol start="')
              ..write(block.start)
              ..writeln('">');
          }
        } else {
          buffer.writeln('<ul>');
        }
        final List<ListItemNode> listItems = rawListItems(block);
        final ListAncestry around = _listAncestry;
        if (_nestsLists) {
          _listAncestry = around.enter(ordered: block.ordered);
        }
        for (int i = 0; i < listItems.length; i++) {
          if (_outputBudgetReached) {
            break;
          }
          _renderListItem(listItems[i], tight: block.isItemTight(i));
        }
        _listAncestry = around;
        buffer.writeln(block.ordered ? '</ol>' : '</ul>');
      case ListItemNode():
        _renderListItem(block, tight: block.tight ?? false);
      case TableNode():
        buffer
          ..writeln('<table>')
          ..writeln('<thead>')
          ..writeln('<tr>');
        final List<TableCellNode> headers = rawTableHeaders(block);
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
          _writeAlignmentAttr(header.alignment);
          buffer.write('>');
          renderInlines(rawTableCellInlines(header));
          buffer.writeln('</th>');
        });
        buffer
          ..writeln('</tr>')
          ..writeln('</thead>');
        final List<List<TableCellNode>> rows = rawTableRows(block);
        if (rows.isNotEmpty) {
          buffer.writeln('<tbody>');
          for (int r = 0; r < rows.length; r++) {
            if (_outputBudgetReached) {
              break;
            }
            final List<TableCellNode> row = rows[r];
            buffer.writeln('<tr>');
            forEachActiveTableCell(row, (
              TableCellNode cell,
              int col,
              int span,
            ) {
              buffer.write('<td');
              if (span > 1) {
                buffer
                  ..write(' colspan="')
                  ..write(span)
                  ..write('"');
              }
              _writeAlignmentAttr(cell.alignment);
              buffer.write('>');
              renderInlines(rawTableCellInlines(cell));
              buffer.writeln('</td>');
            });
            buffer.writeln('</tr>');
          }
          buffer.writeln('</tbody>');
        }
        buffer.writeln('</table>');
      case ThematicBreakNode():
        buffer.writeln('<hr />');
      case HtmlBlockNode():
        if (options.resolveHtml) {
          _writeGithubHtmlBlock(block);
        } else {
          _writeRawHtml(block.literal, allowLineTermination: true);
        }
      case DetailsBlockNode():
        buffer.write('<details');
        if (block.initiallyOpen) {
          buffer.write(' open');
        }
        buffer.writeln('>');
        if (!options.resolveHtml || rawDetailsHasSummaryElement(block)) {
          buffer.write('<summary>');
          final List<MarkdownInlineNode> summaryInlines =
              rawDetailsSummaryInlines(block);
          if (summaryInlines.isNotEmpty) {
            renderInlines(summaryInlines);
          } else {
            writeEscapedHtml(buffer, block.summary);
          }
          buffer.writeln('</summary>');
        }
        renderBlocks(rawDetailsChildren(block));
        buffer.writeln('</details>');
      case AlignedBlockNode():
        final bool isCenter = rawAlignedIsCenterTag(block);
        if (isCenter) {
          buffer.write('<center');
          if (rawAlignedHasExplicitAlign(block)) {
            buffer
              ..write(' align="')
              ..write(block.alignment.name)
              ..write('"');
          }
        } else {
          buffer
            ..write('<div align="')
            ..write(block.alignment.name)
            ..write('"');
        }
        if (options.resolveHtml) {
          final String? anchorId = rawAlignedAnchorId(block);
          if (anchorId != null && anchorId.isNotEmpty) {
            buffer.write(' id="');
            writeEscapedHtml(buffer, _prefixed(anchorId));
            buffer.write('"');
          }
        }
        buffer.writeln('>');
        renderBlocks(rawAlignedChildren(block));
        buffer.writeln(isCenter ? '</center>' : '</div>');
      case FigureBlockNode():
        buffer.writeln('<figure>');
        // The parts are written in source order: the children before
        // [FigureBlockNode.captionPosition], the caption, the rest.
        final List<MarkdownBlockNode> children = rawFigureChildren(block);
        final int split = block.captionPosition;
        for (int i = 0; i < split; i++) {
          renderBlock(children[i]);
        }
        if (block.hasCaption) {
          buffer.write('<figcaption>');
          final List<MarkdownInlineNode> capInlines = rawFigureCaptionInlines(
            block,
          );
          if (capInlines.isNotEmpty) {
            renderInlines(capInlines);
          } else {
            writeEscapedHtml(buffer, block.caption ?? '');
          }
          buffer.writeln('</figcaption>');
        }
        for (int i = split; i < children.length; i++) {
          renderBlock(children[i]);
        }
        buffer.writeln('</figure>');
      case MathBlockNode():
        final MarkdownHtmlMathHook? mathHook = _mathHook;
        if (mathHook != null) {
          final String? custom = mathHook(block.latex, display: true);
          if (custom != null) {
            _writeHookBlock(custom);
            return;
          }
        }
        buffer
          ..write(r'<div class="math math-display">')
          ..write('\$\$\n');
        writeEscapedHtml(buffer, block.latex);
        buffer.writeln('\n\$\$</div>');
      case DefinitionListNode():
        buffer.writeln('<dl>');
        final List<DefinitionGroup> groups = rawDefinitionGroups(block);
        for (int i = 0; i < groups.length; i++) {
          if (_outputBudgetReached) {
            break;
          }
          final DefinitionGroup group = groups[i];
          buffer.write('<dt>');
          renderInlines(rawDefinitionTerm(group));
          buffer.writeln('</dt>');
          final List<List<MarkdownBlockNode>> defs = rawDefinitionBodies(group);
          for (int j = 0; j < defs.length; j++) {
            if (_outputBudgetReached) {
              break;
            }
            final List<MarkdownBlockNode> def = defs[j];
            if (def.length == 1 && def.first is ParagraphNode) {
              buffer.write('<dd>');
              renderInlines(rawParagraphInlines(def.first as ParagraphNode));
              buffer.writeln('</dd>');
            } else {
              buffer.writeln('<dd>');
              renderBlocks(def);
              buffer.writeln('</dd>');
            }
          }
        }
        buffer.writeln('</dl>');
      case FootnoteDefinitionNode():
        _renderFootnoteDefinition(block);
      case FootnoteSectionNode():
        buffer
          ..writeln('<section class="footnotes" data-footnotes>')
          ..writeln('<ol>');
        final List<FootnoteDefinitionNode> fnDefs = rawFootnoteSectionDefs(
          block,
        );
        for (int i = 0; i < fnDefs.length; i++) {
          if (_outputBudgetReached) {
            break;
          }
          _renderFootnoteDefinition(fnDefs[i]);
        }
        buffer
          ..writeln('</ol>')
          ..writeln('</section>');
    }
  }

  void _renderListItem(ListItemNode item, {required bool tight}) {
    final List<MarkdownBlockNode> children = rawListItemChildren(item);
    if (children.isEmpty) {
      if (item.taskState != null) {
        buffer.write('<li>');
        _writeTaskCheckbox(item.taskState!);
        buffer.writeln('</li>');
      } else {
        buffer.writeln('<li></li>');
      }
      return;
    }

    if (tight) {
      for (int i = 0; i < children.length; i++) {
        if (_outputBudgetReached) {
          break;
        }
        final MarkdownBlockNode child = children[i];
        final bool isFirst = i == 0;
        final bool isLast = i == children.length - 1;
        if (child is ParagraphNode) {
          if (isFirst) {
            buffer.write('<li>');
            if (item.taskState != null) {
              _writeTaskCheckbox(item.taskState!);
              buffer.write(' ');
            }
          } else if (children[i - 1] is ParagraphNode) {
            buffer.writeln();
          }
          renderInlines(rawParagraphInlines(child));
          if (isLast) {
            buffer.writeln('</li>');
          } else if (children[i + 1] is! ParagraphNode) {
            buffer.writeln();
          }
        } else {
          if (isFirst) {
            buffer.writeln('<li>');
            if (item.taskState != null) {
              _writeTaskCheckbox(item.taskState!);
              buffer.writeln();
            }
          }
          renderBlock(child);
          if (isLast) {
            buffer.writeln('</li>');
          }
        }
      }
      return;
    }

    // Loose list item.
    buffer.writeln('<li>');
    for (int i = 0; i < children.length; i++) {
      if (_outputBudgetReached) {
        break;
      }
      final MarkdownBlockNode child = children[i];
      if (i == 0 && item.taskState != null && child is ParagraphNode) {
        buffer.write('<p>');
        _writeTaskCheckbox(item.taskState!);
        buffer.write(' ');
        renderInlines(rawParagraphInlines(child));
        buffer.writeln('</p>');
      } else {
        if (i == 0 && item.taskState != null) {
          _writeTaskCheckbox(item.taskState!);
          buffer.writeln();
        }
        renderBlock(child);
      }
    }
    buffer.writeln('</li>');
  }

  void _writeTaskCheckbox(bool checked) {
    if (checked) {
      buffer.write('<input type="checkbox" checked="" disabled="" />');
    } else {
      buffer.write('<input type="checkbox" disabled="" />');
    }
  }

  void _renderFootnoteDefinition(FootnoteDefinitionNode def) {
    final ListAncestry around = _listAncestry;
    if (_nestsLists) {
      _listAncestry = ListAncestry.footnote;
    }
    _writeFootnoteDefinition(def);
    _listAncestry = around;
  }

  void _writeFootnoteDefinition(FootnoteDefinitionNode def) {
    final String escapedLabel = percentEncodeHrefFragment(def.label);
    buffer
      ..write('<li id="fn-')
      ..write(escapedLabel)
      ..writeln('">');
    final List<MarkdownBlockNode> children = rawFootnoteDefChildren(def);
    final String backrefs = _buildFootnoteBackrefs(def, escapedLabel);

    if (children.isEmpty) {
      buffer
        ..writeln(backrefs)
        ..writeln('</li>');
      return;
    }

    for (int i = 0; i < children.length; i++) {
      if (_outputBudgetReached) {
        break;
      }
      final MarkdownBlockNode child = children[i];
      final bool isLast = i == children.length - 1;
      if (isLast && child is ParagraphNode) {
        buffer.write('<p>');
        renderInlines(rawParagraphInlines(child));
        buffer
          ..write(' ')
          ..write(backrefs)
          ..writeln('</p>');
      } else {
        renderBlock(child);
        if (isLast) {
          buffer.writeln(backrefs);
        }
      }
    }
    buffer.writeln('</li>');
  }

  String _buildFootnoteBackrefs(
    FootnoteDefinitionNode def,
    String escapedLabel,
  ) {
    final int count = def.referenceCount > 0 ? def.referenceCount : 1;
    final List<String> parts = <String>[];
    for (int occ = 1; occ <= count; occ++) {
      final String idSuffix = occ > 1 ? '-$occ' : '';
      final String idxAttr = occ > 1 ? '${def.index}-$occ' : '${def.index}';
      final String supPart = occ > 1
          ? '<sup class="footnote-ref">$occ</sup>'
          : '';
      parts.add(
        '<a href="#fnref-$escapedLabel$idSuffix" '
        'class="footnote-backref" '
        'data-footnote-backref '
        'data-footnote-backref-idx="$idxAttr" '
        'aria-label="Back to reference $idxAttr">↩$supPart</a>',
      );
    }
    return parts.join(' ');
  }

  void _writeAlignmentAttr(TableAlignment alignment) {
    switch (alignment) {
      case TableAlignment.none:
        return;
      case TableAlignment.left:
        buffer.write(' align="left"');
      case TableAlignment.center:
        buffer.write(' align="center"');
      case TableAlignment.right:
        buffer.write(' align="right"');
    }
  }

  void renderInlines(List<MarkdownInlineNode> nodes) {
    final int len = nodes.length;
    if (len == 1) {
      if (!_outputBudgetReached) {
        _renderInline(nodes[0]);
      }
      return;
    }
    for (int i = 0; i < len; i++) {
      if (_outputBudgetReached) {
        return;
      }
      _renderInline(nodes[i]);
    }
  }

  /// Writes [children] as the content of an `<a>` element written under
  /// `resolveHtml`. An `<a>` cannot hold another (a browser closes the outer
  /// one at the inner one), so an anchor among them is written as a
  /// `<span>` ([_writeAnchorSpan]).
  void _renderInsideAnchorElement(List<MarkdownInlineNode> children) {
    final bool outer = _inAnchorElement;
    _inAnchorElement = true;
    renderInlines(children);
    _inAnchorElement = outer;
  }

  /// Writes [anchor], inside an `<a>` element, as a `<span>` whose `id` is
  /// the anchor's explicit id, or its name when it has none: the same
  /// fragment target an `<a id>` gives outside a link.
  void _writeAnchorSpan(AnchorInlineNode anchor) {
    final String? name = anchor.name;
    final String target = rawAnchorHasExplicitId(anchor) && anchor.id.isNotEmpty
        ? anchor.id
        : (name ?? '');
    buffer.write('<span');
    if (target.isNotEmpty) {
      buffer.write(' id="');
      writeEscapedHtml(buffer, _prefixed(target));
      buffer.write('"');
    }
    buffer.write('>');
    renderInlines(rawAnchorChildren(anchor));
    buffer.write('</span>');
  }

  void _renderInline(MarkdownInlineNode node) {
    if (_outputBudgetReached) {
      return;
    }
    switch (node) {
      case TextNode():
        writeEscapedHtml(buffer, node.text);
      case SoftBreakNode():
        if (options.softBreakAsHardBreak) {
          buffer.writeln('<br />');
        } else {
          buffer.writeln();
        }
      case HardBreakNode():
        buffer.writeln('<br />');
      case InlineBreakNode():
        buffer.write('<br />');
      case CodeSpanNode():
        buffer.write('<code>');
        writeEscapedHtml(buffer, node.literal);
        buffer.write('</code>');
      case EmphasisNode():
        final bool prevStrong = _inStrong;
        _inStrong = false;
        buffer.write('<em>');
        renderInlines(node.children);
        buffer.write('</em>');
        _inStrong = prevStrong;
      case StrongNode():
        if (options.collapseNestedStrong && _inStrong) {
          renderInlines(node.children);
        } else {
          final bool prev = _inStrong;
          _inStrong = true;
          buffer.write('<strong>');
          renderInlines(node.children);
          buffer.write('</strong>');
          _inStrong = prev;
        }
      case StrikethroughNode():
        buffer.write('<del>');
        renderInlines(node.children);
        buffer.write('</del>');
      case HighlightNode():
        buffer.write('<mark>');
        renderInlines(node.children);
        buffer.write('</mark>');
      case SubscriptNode():
        buffer.write('<sub>');
        renderInlines(node.children);
        buffer.write('</sub>');
      case SuperscriptNode():
        buffer.write('<sup>');
        renderInlines(node.children);
        buffer.write('</sup>');
      case LinkNode():
        final bool blocked =
            isBlockedLinkNode(node) ||
            (options.sanitizeUrls &&
                node.destination.isNotEmpty &&
                !options.urlPolicy.isAllowed(node.destination)) ||
            (_linkFilter != null &&
                node.destination.isNotEmpty &&
                !_linkFilter(node.destination));
        buffer.write('<a');
        final bool resolveHtml = options.resolveHtml;
        if (resolveHtml) {
          final String? anchorId = rawLinkAnchorId(node);
          if (anchorId != null && anchorId.isNotEmpty) {
            buffer.write(' id="');
            writeEscapedHtml(buffer, _prefixed(anchorId));
            buffer.write('"');
          }
          final String? anchorName = rawLinkAnchorName(node);
          if (anchorName != null && anchorName.isNotEmpty) {
            buffer.write(' name="');
            writeEscapedHtml(buffer, _prefixed(anchorName));
            buffer.write('"');
          }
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
        if (resolveHtml) {
          _renderInsideAnchorElement(node.children);
        } else {
          renderInlines(node.children);
        }
        buffer.write('</a>');
      case ImageNode():
        final bool blocked =
            isBlockedImageNode(node) ||
            (options.sanitizeUrls &&
                node.destination.isNotEmpty &&
                !options.effectiveImageUrlPolicy.isAllowed(node.destination));
        buffer.write('<img');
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
        if (options.resolveHtml) {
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
        } else {
          if (node.width != null) {
            buffer
              ..write(' width="')
              ..write(node.width)
              ..write('"');
          }
          if (node.height != null) {
            buffer
              ..write(' height="')
              ..write(node.height)
              ..write('"');
          }
        }
        buffer.write(' />');
      case MathInlineNode():
        final MarkdownHtmlMathHook? mathHook = _mathHook;
        if (mathHook != null) {
          final String? custom = mathHook(node.latex, display: false);
          if (custom != null) {
            buffer.write(custom);
            return;
          }
        }
        buffer.write(r'<span class="math math-inline">$');
        writeEscapedHtml(buffer, node.latex);
        buffer.write(r'$</span>');
      case FootnoteRefNode():
        final String escaped = percentEncodeHrefFragment(node.label);
        final String occSuffix = node.occurrenceIndex > 1
            ? '-${node.occurrenceIndex}'
            : '';
        buffer
          ..write('<sup class="footnote-ref"><a href="#fn-')
          ..write(escaped)
          ..write('" id="fnref-')
          ..write(escaped)
          ..write(occSuffix)
          ..write('" data-footnote-ref>')
          ..write(node.index)
          ..write('</a></sup>');
      case KbdInlineNode():
        buffer.write('<kbd>');
        renderInlines(node.children);
        buffer.write('</kbd>');
      case AbbrInlineNode():
        buffer.write('<abbr title="');
        writeEscapedHtml(buffer, node.title);
        buffer.write('">');
        renderInlines(node.children);
        buffer.write('</abbr>');
      case AnchorInlineNode():
        if (options.resolveHtml) {
          if (_inAnchorElement) {
            _writeAnchorSpan(node);
            return;
          }
          buffer.write('<a');
          if (rawAnchorHasExplicitId(node) && node.id.isNotEmpty) {
            buffer.write(' id="');
            writeEscapedHtml(buffer, _prefixed(node.id));
            buffer.write('"');
          }
          if (node.name != null && node.name!.isNotEmpty) {
            buffer.write(' name="');
            writeEscapedHtml(buffer, _prefixed(node.name!));
            buffer.write('"');
          }
          buffer.write('>');
          _renderInsideAnchorElement(rawAnchorChildren(node));
          buffer.write('</a>');
        } else {
          buffer.write('<a id="');
          writeEscapedHtml(buffer, _prefixed(node.id));
          buffer.write('"></a>');
        }
      case PictureInlineNode():
        final String light = options.sanitizeUrls
            ? options.effectiveImageUrlPolicy.sanitize(node.lightSource)
            : node.lightSource;
        final String dark = options.sanitizeUrls
            ? sanitizeSrcset(node.darkSource, options.effectiveImageUrlPolicy)
            : node.darkSource;
        final List<SrcsetCandidate> darkCandidates = dark.isEmpty
            ? const <SrcsetCandidate>[]
            : parseSrcsetCandidates(dark);
        buffer.write('<picture>');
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
        if (options.resolveHtml && node.lightSourceSet.isNotEmpty) {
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
        if (options.resolveHtml) {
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
        }
        buffer.write('>');
        buffer.write('</picture>');
      case RawHtmlInlineNode():
        _writeRawHtml(
          _rebaseBakedIds ? _rebaseInlineIds(node.html) : node.html,
          allowLineTermination: false,
        );
    }
  }

  void _writeGithubHtmlBlock(HtmlBlockNode block) {
    final String raw = block.literal;
    if (_rawHtmlBytesEmitted + raw.length > budgets.maxHtmlBytes) {
      writeEscapedHtml(buffer, raw);
      if (!raw.endsWith('\n')) {
        buffer.writeln();
      }
      return;
    }
    final String output = sanitizeGithubHtmlFragment(
      raw,
      options: options,
      headingSlugs: collectResolvedHtmlHeadingSlugs(
        rawPreResolvedHtmlFragment(block),
      ),
      idPrefix: _idPrefix,
      linkFilter: _linkFilter,
      injectHeadingSlugIds: _slugIds,
      controlFree: _controlFree,
      inherited: _listAncestry,
    );
    if (output.isEmpty) {
      return;
    }
    _rawHtmlBytesEmitted += output.length;
    buffer.write(output);
    if (!output.endsWith('\n')) {
      buffer.writeln();
    }
  }

  void _writeRawHtml(String raw, {required bool allowLineTermination}) {
    if (_rawHtmlBytesEmitted + raw.length > budgets.maxHtmlBytes) {
      writeEscapedHtml(buffer, raw);
      if (allowLineTermination && !raw.endsWith('\n')) {
        buffer.writeln();
      }
      return;
    }

    String output = raw;
    if (options.sanitizeHtml) {
      output = sanitizeRawHtml(
        output,
        options.urlPolicy,
        imageUrlPolicy: options.effectiveImageUrlPolicy,
        linkFilter: _linkFilter,
      );
      if (output.isEmpty) {
        return;
      }
    } else if (options.gfmTagFilter) {
      output = applyGfmTagFilter(output);
    }
    _rawHtmlBytesEmitted += output.length;
    buffer.write(output);
    if (allowLineTermination && !output.endsWith('\n')) {
      buffer.writeln();
    }
  }

  /// Swaps the `user-content-` segment that parse-time inline tag sanitising
  /// bakes into ` id="` for [_idPrefix].
  String _rebaseInlineIds(String html) =>
      html.replaceAll(' id="$userContentIdPrefix', ' id="$_idPrefix');
}
