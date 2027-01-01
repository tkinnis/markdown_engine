import 'dart:typed_data';

import 'package:meta/meta.dart' show visibleForTesting;

import 'ast.dart';
import 'ast_walkers.dart' show headingWithSlug, rebuildContainerBlock;
import 'block_direction.dart' show HtmlDirection, htmlDirectionOfCode;
import 'budgets.dart';
import 'entities.dart' show firstGithubControlSite;
import 'html_block_parser.dart';
import 'html_fold.dart' show HtmlFoldRunTree;
import 'html_parse_form.dart';
import 'html_render_options.dart';
import 'list_nesting.dart' show ListAncestry;
import 'options.dart';
import 'security.dart';
import 'url_utils.dart';

int _debugHtmlOutputChunkCount = 0;

/// Number of chunks the HTML writer moved out of its buffer at a top-level
/// block end, in assert-enabled builds, since the most recent
/// [debugResetHtmlOutputChunkCount] call.
@visibleForTesting
int get debugHtmlOutputChunkCount => _debugHtmlOutputChunkCount;

/// Resets [debugHtmlOutputChunkCount] to `0`.
@visibleForTesting
void debugResetHtmlOutputChunkCount() {
  _debugHtmlOutputChunkCount = 0;
}

// The writer's arms write each tag with its punctuation as one literal, so a
// tag costs one buffer part. The literals spell the tags
// `markdownBlockElementTagOf` and `markdownInlineElementTagOf` name.

/// Opening heading tags with no attribute, by [markdownHeadingTagIndexOf].
const List<String> _headingOpenTags = <String>[
  '<h1>',
  '<h2>',
  '<h3>',
  '<h4>',
  '<h5>',
  '<h6>',
];

/// Opening heading tags up to the value of their `id` attribute, by
/// [markdownHeadingTagIndexOf].
const List<String> _headingOpenWithIdTags = <String>[
  '<h1 id="',
  '<h2 id="',
  '<h3 id="',
  '<h4 id="',
  '<h5 id="',
  '<h6 id="',
];

/// Closing heading tags with their line feed, by [markdownHeadingTagIndexOf].
const List<String> _headingCloseTags = <String>[
  '</h1>\n',
  '</h2>\n',
  '</h3>\n',
  '</h4>\n',
  '</h5>\n',
  '</h6>\n',
];

/// Opening `<th>` tags of a one-column cell, by [TableAlignment.index].
const List<String> _thOpenTags = <String>[
  '<th>',
  '<th$tableAlignLeftAttr>',
  '<th$tableAlignCenterAttr>',
  '<th$tableAlignRightAttr>',
];

/// Opening `<td>` tags of a one-column cell, by [TableAlignment.index].
const List<String> _tdOpenTags = <String>[
  '<td>',
  '<td$tableAlignLeftAttr>',
  '<td$tableAlignCenterAttr>',
  '<td$tableAlignRightAttr>',
];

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
  ///
  /// When `MarkdownBudgets.maxOutputBytes` cuts the output, every open
  /// element is closed and the HTML ends with one omission marker:
  /// `<p class="markdown-omitted">` holding the escaped notice of a
  /// [MarkdownOmissionKind.documentRest] omission. [omittedRest] is the
  /// source `MarkdownBudgets.maxBlocks` left out of the document [blocks]
  /// come from (`MarkdownDocument.omittedRest`); when it is given, the HTML
  /// ends with that same marker, written once when the output budget cut
  /// the output too. A render of blocks alone carries no marker for the
  /// rest of its document unless the caller passes [omittedRest]. An empty
  /// [blocks] with no [omittedRest], as the empty source parses to, renders
  /// `''`.
  ///
  /// Resolved blocks rendered on their own under `resolveHtml` (with no
  /// run of the source to write from) write `align` on a `<div>` only when
  /// its source gave one and `dir` on the element that carries it; the
  /// blocks of an element with no node of its own are written inside a
  /// `<div>` that carries its `align` and `dir`.
  String render(List<MarkdownBlockNode> blocks, {SourceSpan? omittedRest}) {
    if (blocks.isEmpty && omittedRest == null) {
      return '';
    }
    final _HtmlRenderState state = _HtmlRenderState(
      options: options,
      budgets: options.effectiveBudgets,
      controlFree: _controlFree,
    );
    state.renderTop(blocks, restOmitted: omittedRest != null);
    return state.takeOutput();
  }

  /// Renders [blocks] like [render], shaped by the per-call [render] options,
  /// and reports whether `MarkdownBudgets.maxOutputBytes` cut the output.
  ///
  /// With `null` or a default [MarkdownHtmlRenderOptions] the HTML is identical
  /// to [render]. [omittedRest] and the omission marker are as in [render],
  /// and `MarkdownHtmlRenderOptions.omissionText` words the marker.
  MarkdownHtmlResult renderWithResult(
    List<MarkdownBlockNode> blocks, {
    MarkdownHtmlRenderOptions? render,
    SourceSpan? omittedRest,
  }) {
    if (blocks.isEmpty && omittedRest == null) {
      return const MarkdownHtmlResult(html: '', truncated: false);
    }
    final _HtmlRenderState state = _HtmlRenderState(
      options: options,
      budgets: options.effectiveBudgets,
      render: render,
      controlFree: _controlFree,
    );
    state.renderTop(blocks, restOmitted: omittedRest != null);
    return MarkdownHtmlResult(
      html: state.takeOutput(),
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
  /// The `truncated` flag covers the output budget only. [omittedRest] is
  /// as in [render]: the body ends with the omission marker when it is
  /// given.
  MarkdownHtmlResult renderDocumentWithResult(
    List<MarkdownBlockNode> blocks, {
    String title = '',
    String? stylesheet,
    String lang = 'en',
    MarkdownHtmlRenderOptions? render,
    SourceSpan? omittedRest,
  }) {
    final MarkdownHtmlResult body = renderWithResult(
      blocks,
      render: render,
      omittedRest: omittedRest,
    );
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
    SourceSpan? omittedRest,
  }) => renderDocumentWithResult(
    blocks,
    title: title,
    stylesheet: stylesheet,
    lang: lang,
    render: render,
    omittedRest: omittedRest,
  ).html;
}

/// The HTML of one open block that raw block elements split, or of one run
/// of the document stream, and the index of the block after it.
///
/// `startsParagraph` is whether the block is the paragraph a tight list item
/// starts with, which stands right after the item's start tag whatever block
/// its raw tags put first. `isHeading` is whether it is a heading, which ends
/// its own line in a tight item, as a paragraph doesn't. `holdsBackrefs` is
/// whether `html` holds the back references of the footnote definition the
/// run ends.
typedef _SplitBlockHtml = ({
  String html,
  int end,
  bool startsParagraph,
  bool isHeading,
  bool holdsBackrefs,
});

final class _HtmlRenderState {
  _HtmlRenderState({
    required this.options,
    required this.budgets,
    MarkdownHtmlRenderOptions? render,
    required bool controlFree,
  }) : _maxOutputBytes = budgets.maxOutputBytes,
       _controlFree = controlFree,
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
       _omissionText = render?.omissionText,
       _rebaseBakedIds =
           options.resolveHtml &&
           render?.idPrefix != null &&
           render!.idPrefix != userContentIdPrefix,
       _nestsLists = options.listNesting == MarkdownListNesting.github;

  _HtmlRenderState._subBuffer(
    _HtmlRenderState parent, {
    required int maxOutputBytes,
  }) : options = parent.options,
       budgets = parent.budgets,
       _maxOutputBytes = maxOutputBytes,
       _controlFree = parent._controlFree,
       _idPrefix = parent._idPrefix,
       _explicitIds = parent._explicitIds,
       _slugIds = parent._slugIds,
       _linkFilter = parent._linkFilter,
       _codeBlockHook = parent._codeBlockHook,
       _mathHook = parent._mathHook,
       _omissionText = parent._omissionText,
       _rebaseBakedIds = parent._rebaseBakedIds,
       _nestsLists = parent._nestsLists,
       _listAncestry = parent._listAncestry,
       _rawHtmlBytesEmitted = parent._rawHtmlBytesEmitted,
       _inStrong = parent._inStrong,
       _inAnchorElement = parent._inAnchorElement,
       _enclosingWrappers = parent._enclosingWrappers,
       _openLinkWrapperCount = parent._openLinkWrapperCount,
       _forceEscapeHtml = parent._forceEscapeHtml;

  final MarkdownOptions options;
  final MarkdownBudgets budgets;
  StringBuffer buffer = StringBuffer();
  final int _maxOutputBytes;

  /// The text [buffer] held at the top-level block ends where it reached
  /// [_outputChunkCodeUnits], oldest first.
  ///
  /// A [StringBuffer] keeps every string written to it in a list until it
  /// is read, so on a long document the strings of every block would live
  /// to the end of the render. Moving the text out at a top-level block end
  /// keeps that list to one chunk's strings.
  List<String>? _outputChunks;

  /// The code units in [_outputChunks].
  int _chunkedCodeUnits = 0;

  /// The top-level blocks [renderTop] writes, whose ends are the only places
  /// [buffer]'s text moves to [_outputChunks].
  List<MarkdownBlockNode>? _topBlocks;

  /// The code units [buffer] reaches before its text moves to
  /// [_outputChunks] at the next top-level block end.
  static const int _outputChunkCodeUnits = 65536;

  /// The code units written so far: [_outputChunks] and [buffer].
  int get _writtenCodeUnits => _chunkedCodeUnits + buffer.length;

  /// Moves [buffer]'s text to [_outputChunks] once it holds a chunk.
  @pragma('vm:prefer-inline')
  void _chunkAtTopLevelBlockEnd() {
    if (buffer.length < _outputChunkCodeUnits) {
      return;
    }
    final String chunk = buffer.toString();
    (_outputChunks ??= <String>[]).add(chunk);
    _chunkedCodeUnits += chunk.length;
    buffer.clear();
    assert(() {
      _debugHtmlOutputChunkCount++;
      return true;
    }());
  }

  /// The HTML written: [_outputChunks] followed by [buffer].
  String takeOutput() {
    final List<String>? chunks = _outputChunks;
    if (chunks == null) {
      return buffer.toString();
    }
    return (chunks..add(buffer.toString())).join();
  }

  /// See [HtmlRenderer._controlFree].
  final bool _controlFree;
  final String _idPrefix;
  final bool _explicitIds;
  final bool _slugIds;
  final MarkdownLinkFilter? _linkFilter;
  final MarkdownHtmlCodeBlockHook? _codeBlockHook;
  final MarkdownHtmlMathHook? _mathHook;

  /// See [MarkdownHtmlRenderOptions.omissionText].
  final MarkdownOmissionText? _omissionText;
  final bool _rebaseBakedIds;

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

  /// The block [_runAttachment] read last, and its [HtmlRunAttachment].
  MarkdownBlockNode? _attachmentBlock;
  HtmlRunAttachment? _attachment;

  /// The [HtmlRunAttachment] of [block]: `null` from the block's own bit
  /// when it has none, else read once for the block the export asks about
  /// last, since the open-block run check and the block's own writer ask
  /// for the same block's in turn, and a run's scan ends on the block the
  /// next check asks for.
  @pragma('vm:prefer-inline')
  HtmlRunAttachment? _runAttachment(MarkdownBlockNode block) {
    if (!hasHtmlRunAttachment(block)) {
      return null;
    }
    if (identical(block, _attachmentBlock)) {
      return _attachment;
    }
    _attachmentBlock = block;
    return _attachment = htmlRunAttachmentOf(block);
  }

  /// Lazily allocated stack of [HtmlWrapperEntry] elements currently open
  /// around the active sibling block list.
  ///
  /// Enforces two invariants without overhead on unwrapped renders:
  /// 1. Nested containers skip re-opening wrapper prefixes already open here.
  /// 2. Each root inline list consumes at most one pending entry per open
  ///    wrapper so the outer inline layer duplicated by the HTML block
  ///    converter is suppressed while authored inner elements of the same kind
  ///    render intact: a [LinkNode] whose `isBlocked`, `destination`, `title`,
  ///    `anchorId`, and `anchorName` match an open [HtmlWrapperKind.link]
  ///    entry; [StrongNode] for [HtmlWrapperKind.bold]; [EmphasisNode] for
  ///    [HtmlWrapperKind.italic]; [StrikethroughNode] for
  ///    [HtmlWrapperKind.strikethrough]; [KbdInlineNode] for
  ///    [HtmlWrapperKind.kbd]; [HighlightNode], [SubscriptNode], and
  ///    [SuperscriptNode] for matching [HtmlWrapperKind.other] tags (`mark`,
  ///    `sub`, `sup`); [AbbrInlineNode] for [HtmlWrapperKind.other] `'abbr'`
  ///    with equal `title`; and exact open/close [RawHtmlInlineNode] pairs for
  ///    [HtmlWrapperKind.underline] and phrasing [HtmlWrapperKind.other] tags
  ///    (`small`, `q`, `samp`, `var`, `code`, `tt`).
  List<HtmlWrapperEntry>? _enclosingWrappers;

  /// Count of currently open [HtmlWrapperKind.link] wrappers in
  /// [_enclosingWrappers].
  int _openLinkWrapperCount = 0;

  /// Nesting depth of active [renderInlines] calls while wrappers are open.
  int _inlineDepth = 0;

  /// Per-root-inline-list mutable copy of [_enclosingWrappers] whose entries
  /// are consumed once as duplicated outer inline wrappers are suppressed.
  List<HtmlWrapperEntry>? _pendingWrappers;

  /// Per-root-inline-list stack tracking whether each opening raw wrapper tag
  /// in [_isSuppressedRawWrapperTag] consumed a pending wrapper (`true`) or
  /// rendered (`false`), so matching closing tags pop and mirror the decision.
  List<bool>? _rawWrapperSuppressedStack;

  /// Whether HTML blocks rendered during a `maxHtmlBytes` fallback run must
  /// escape their literal HTML bytes even when nested inside Markdown blocks.
  bool _forceEscapeHtml = false;

  /// Whether the output budget stopped rendering with nodes remaining.
  bool truncated = false;

  bool get _outputBudgetReached {
    if (_writtenCodeUnits < _maxOutputBytes) {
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

  /// Returns the sanitized `href` for link wrapper [entry] under
  /// `options.resolveHtml`, or `null` when absent or rejected.
  String? _sanitizedLinkWrapperHref(HtmlWrapperEntry entry) {
    final String? dest = entry.destination;
    if (dest == null || entry.isBlocked) {
      return null;
    }
    return githubHtmlUrlAttributeValue(
      'a',
      'href',
      dest,
      sanitizeUrls: options.sanitizeUrls,
      urlPolicy: options.urlPolicy,
      imagePolicy: options.effectiveImageUrlPolicy,
      linkFilter: _linkFilter,
    );
  }

  /// Whether [entry] emits an element under the active options.
  ///
  /// Under `options.resolveHtml`, an [HtmlWrapperKind.link] wrapper with no
  /// sanitized `href`, `anchorId`, or `anchorName` is omitted.
  bool _shouldEmitWrapperEntry(HtmlWrapperEntry entry) {
    if (!options.resolveHtml || entry.kind != HtmlWrapperKind.link) {
      return true;
    }
    if ((entry.anchorId != null && entry.anchorId!.isNotEmpty) ||
        (entry.anchorName != null && entry.anchorName!.isNotEmpty)) {
      return true;
    }
    return _sanitizedLinkWrapperHref(entry) != null;
  }

  /// Whether [node]'s destination is refused during HTML export: already
  /// marked blocked at parse time, disallowed by [MarkdownOptions.urlPolicy]
  /// when [MarkdownOptions.sanitizeUrls] is true, or rejected by
  /// [_linkFilter]. An empty destination is not blocked.
  @pragma('vm:prefer-inline')
  bool _isLinkBlocked(LinkNode node) =>
      isBlockedLinkNode(node) ||
      (options.sanitizeUrls &&
          node.destination.isNotEmpty &&
          !options.urlPolicy.isAllowed(node.destination)) ||
      (_linkFilter != null &&
          node.destination.isNotEmpty &&
          !_linkFilter(node.destination));

  /// Whether a [LinkNode] emits an `<a>` element given its [blocked] state
  /// and anchor attributes [anchorId] and [anchorName].
  ///
  /// With `options.resolveHtml` off every [LinkNode] emits `<a>`. Under
  /// `options.resolveHtml`, a blocked link carrying neither a non-empty
  /// [anchorId] nor a non-empty [anchorName] writes its children without an
  /// `<a>` element or `title`.
  @pragma('vm:prefer-inline')
  bool _shouldEmitLinkElement({
    required bool blocked,
    required String? anchorId,
    required String? anchorName,
  }) =>
      !options.resolveHtml ||
      !blocked ||
      (anchorId != null && anchorId.isNotEmpty) ||
      (anchorName != null && anchorName.isNotEmpty);

  /// Consumes and returns `true` for one pending wrapper with [kind] in
  /// [_pendingWrappers], or returns `false` when none remains.
  bool _consumePendingWrapperKind(HtmlWrapperKind kind) {
    final List<HtmlWrapperEntry>? pending = _pendingWrappers;
    if (pending == null) {
      return false;
    }
    for (int i = pending.length - 1; i >= 0; i--) {
      if (pending[i].kind == kind) {
        pending.removeAt(i);
        return true;
      }
    }
    return false;
  }

  /// Consumes and returns `true` for one pending [HtmlWrapperKind.other]
  /// wrapper whose `tagName` equals [tagName], or returns `false` when none
  /// remains in [_pendingWrappers].
  bool _consumePendingOtherTag(String tagName) {
    final List<HtmlWrapperEntry>? pending = _pendingWrappers;
    if (pending == null) {
      return false;
    }
    for (int i = pending.length - 1; i >= 0; i--) {
      final HtmlWrapperEntry entry = pending[i];
      if (entry.kind == HtmlWrapperKind.other && entry.tagName == tagName) {
        pending.removeAt(i);
        return true;
      }
    }
    return false;
  }

  /// Consumes and returns `true` for one pending `'abbr'` wrapper matching
  /// [node]'s `title`, or returns `false` when none remains in
  /// [_pendingWrappers].
  bool _consumePendingAbbr(AbbrInlineNode node) {
    final List<HtmlWrapperEntry>? pending = _pendingWrappers;
    if (pending == null) {
      return false;
    }
    for (int i = pending.length - 1; i >= 0; i--) {
      final HtmlWrapperEntry entry = pending[i];
      if (entry.kind == HtmlWrapperKind.other &&
          entry.tagName == 'abbr' &&
          entry.title == node.title) {
        pending.removeAt(i);
        return true;
      }
    }
    return false;
  }

  /// Consumes and returns `true` for one pending [HtmlWrapperKind.link]
  /// wrapper matching [node]'s destination, blocked state, title, and anchor
  /// attributes, or returns `false` when none remains in [_pendingWrappers].
  bool _consumePendingLink(LinkNode node) {
    final List<HtmlWrapperEntry>? pending = _pendingWrappers;
    if (pending == null) {
      return false;
    }
    final bool blocked = isBlockedLinkNode(node);
    final String? anchorId = rawLinkAnchorId(node);
    final String? anchorName = rawLinkAnchorName(node);
    for (int i = pending.length - 1; i >= 0; i--) {
      final HtmlWrapperEntry entry = pending[i];
      if (entry.kind == HtmlWrapperKind.link &&
          entry.isBlocked == blocked &&
          (entry.destination ?? '') == node.destination &&
          entry.title == node.title &&
          entry.anchorId == anchorId &&
          entry.anchorName == anchorName) {
        pending.removeAt(i);
        return true;
      }
    }
    return false;
  }

  /// Whether [entry] is duplicated onto inline content as a raw `<tag>`/`</tag>`
  /// pair by the HTML block converter.
  static bool _wrapsAsRawInlineTag(HtmlWrapperEntry entry) =>
      entry.kind == HtmlWrapperKind.underline ||
      (entry.kind == HtmlWrapperKind.other &&
          (entry.tagName == 'small' ||
              entry.tagName == 'q' ||
              entry.tagName == 'samp' ||
              entry.tagName == 'var' ||
              entry.tagName == 'code' ||
              entry.tagName == 'tt'));

  /// Whether raw inline tag [html] is the exact `<tag>` or `</tag>` emitted by
  /// the converter for an open wrapper in [_enclosingWrappers].
  ///
  /// Opening tags of a raw-wrapped tag name consume at most one matching entry
  /// from [_pendingWrappers] and push the suppression flag onto
  /// [_rawWrapperSuppressedStack]; closing tags pop that stack so authored
  /// inner pairs render while the outer pair is suppressed.
  bool _isSuppressedRawWrapperTag(String html) {
    final List<HtmlWrapperEntry>? enclosing = _enclosingWrappers;
    if (enclosing == null || html.length < 3) {
      return false;
    }
    if (html.codeUnitAt(0) != 0x3C ||
        html.codeUnitAt(html.length - 1) != 0x3E) {
      return false;
    }
    final bool isClose = html.codeUnitAt(1) == 0x2F;
    final int nameStart = isClose ? 2 : 1;
    final int nameLen = html.length - nameStart - 1;
    if (nameLen <= 0) {
      return false;
    }
    bool matchesEnclosingRaw = false;
    for (int i = enclosing.length - 1; i >= 0; i--) {
      final HtmlWrapperEntry entry = enclosing[i];
      if (_wrapsAsRawInlineTag(entry) &&
          entry.tagName.length == nameLen &&
          html.startsWith(entry.tagName, nameStart)) {
        matchesEnclosingRaw = true;
        break;
      }
    }
    if (!matchesEnclosingRaw) {
      return false;
    }
    if (isClose) {
      final List<bool>? stack = _rawWrapperSuppressedStack;
      if (stack == null || stack.isEmpty) {
        return false;
      }
      return stack.removeLast();
    }
    bool consumed = false;
    final List<HtmlWrapperEntry>? pending = _pendingWrappers;
    if (pending != null) {
      for (int i = pending.length - 1; i >= 0; i--) {
        final HtmlWrapperEntry entry = pending[i];
        if (_wrapsAsRawInlineTag(entry) &&
            entry.tagName.length == nameLen &&
            html.startsWith(entry.tagName, nameStart)) {
          pending.removeAt(i);
          consumed = true;
          break;
        }
      }
    }
    (_rawWrapperSuppressedStack ??= <bool>[]).add(consumed);
    return consumed;
  }

  /// Returns the emitted [HtmlInheritedContext.wrappers] entries of [block]
  /// beyond the first [baseEnclosingLen] entries already open in
  /// [_enclosingWrappers], or `null` when none apply.
  List<HtmlWrapperEntry>? _siblingWrappersOf(
    MarkdownBlockNode block,
    int baseEnclosingLen,
  ) {
    final HtmlInheritedContext? ctx = htmlInheritedContextOf(block);
    if (ctx == null || ctx.wrappers.isEmpty) {
      return null;
    }
    List<HtmlWrapperEntry> wrappers = ctx.wrappers;
    if (options.resolveHtml) {
      List<HtmlWrapperEntry>? filtered;
      for (int i = 0; i < wrappers.length; i++) {
        final HtmlWrapperEntry entry = wrappers[i];
        if (!_shouldEmitWrapperEntry(entry)) {
          filtered ??= wrappers.sublist(0, i);
        } else if (filtered != null) {
          filtered.add(entry);
        }
      }
      if (filtered != null) {
        if (filtered.isEmpty) {
          return null;
        }
        wrappers = filtered;
      }
    }
    if (baseEnclosingLen == 0) {
      return wrappers;
    }
    final List<HtmlWrapperEntry> enclosing = _enclosingWrappers!;
    final int limit = baseEnclosingLen < wrappers.length
        ? baseEnclosingLen
        : wrappers.length;
    int prefix = 0;
    while (prefix < limit &&
        (identical(enclosing[prefix], wrappers[prefix]) ||
            enclosing[prefix] == wrappers[prefix])) {
      prefix++;
    }
    if (prefix == 0) {
      return wrappers;
    }
    if (prefix == wrappers.length) {
      return null;
    }
    return wrappers.sublist(prefix);
  }

  /// Returns the length of the longest common prefix of [open] and [target].
  int _commonWrapperPrefix(
    List<HtmlWrapperEntry> open,
    List<HtmlWrapperEntry>? target,
  ) {
    if (target == null || target.isEmpty || open.isEmpty) {
      return 0;
    }
    final int limit = open.length < target.length ? open.length : target.length;
    int prefix = 0;
    while (prefix < limit &&
        (identical(open[prefix], target[prefix]) ||
            open[prefix] == target[prefix])) {
      prefix++;
    }
    return prefix;
  }

  /// Writes the opening HTML tag for a distributed wrapper [entry], sanitizing
  /// link destinations and escaping `id`, `name`, and `title` attributes.
  void _writeOpenWrapperEntry(HtmlWrapperEntry entry) {
    buffer
      ..write('<')
      ..write(entry.tagName);
    if (entry.kind == HtmlWrapperKind.link) {
      final String? anchorId = entry.anchorId;
      if (anchorId != null && anchorId.isNotEmpty) {
        buffer.write(' id="');
        writeEscapedHtml(buffer, _prefixed(anchorId));
        buffer.write('"');
      }
      final String? anchorName = entry.anchorName;
      if (anchorName != null && anchorName.isNotEmpty) {
        buffer.write(' name="');
        writeEscapedHtml(buffer, _prefixed(anchorName));
        buffer.write('"');
      }
      final String? dest = entry.destination;
      if (dest != null && !entry.isBlocked) {
        if (options.resolveHtml) {
          final String? sanitized = _sanitizedLinkWrapperHref(entry);
          if (sanitized != null) {
            buffer.write(' href="');
            writeEscapedHtml(buffer, sanitized);
            buffer.write('"');
          }
        } else {
          final bool blocked =
              (options.sanitizeUrls &&
                  dest.isNotEmpty &&
                  !options.urlPolicy.isAllowed(dest)) ||
              (_linkFilter != null && dest.isNotEmpty && !_linkFilter(dest));
          if (!blocked) {
            buffer
              ..write(' href="')
              ..write(percentEncodeUrl(dest))
              ..write('"');
          }
        }
      }
      if (entry.title != null) {
        buffer.write(' title="');
        writeEscapedHtml(buffer, entry.title!);
        buffer.write('"');
      }
    } else if (entry.tagName == 'abbr' && entry.title != null) {
      buffer.write(' title="');
      writeEscapedHtml(buffer, entry.title!);
      buffer.write('"');
    }
    buffer.write('>');
  }

  /// Closes wrappers in [openWrappers] down to [keepCount] in reverse order.
  void _closeWrapperRange(List<HtmlWrapperEntry> openWrappers, int keepCount) {
    final List<HtmlWrapperEntry> enclosing = _enclosingWrappers!;
    while (openWrappers.length > keepCount) {
      final HtmlWrapperEntry entry = openWrappers.removeLast();
      enclosing.removeLast();
      if (entry.kind == HtmlWrapperKind.link) {
        _openLinkWrapperCount--;
      }
      buffer
        ..write('</')
        ..write(entry.tagName)
        ..write('>');
    }
  }

  /// Renders [block] into a temporary child buffer while wrappers are open so
  /// trailing newlines stay deferred until the next non-empty block or wrapper
  /// close.
  String _renderBlockToString(MarkdownBlockNode block) {
    final _HtmlRenderState sub = _openSubBuffer();
    sub.renderBlock(block);
    return _takeSubBuffer(sub);
  }

  /// Renders [blocks] into a temporary child buffer, as [renderBlocks]
  /// writes them, so a wrapper can add its attributes to the opening tag
  /// of the element they write.
  String _renderBlocksToString(List<MarkdownBlockNode> blocks) {
    final _HtmlRenderState sub = _openSubBuffer();
    sub.renderBlocks(blocks);
    return _takeSubBuffer(sub);
  }

  /// A child render state writing to its own buffer, with the output budget
  /// this state has left.
  _HtmlRenderState _openSubBuffer() {
    final int remaining = _maxOutputBytes - _writtenCodeUnits;
    return _HtmlRenderState._subBuffer(
      this,
      maxOutputBytes: remaining > 0 ? remaining : 0,
    );
  }

  /// The HTML [sub] ([_openSubBuffer]) wrote, after carrying its raw HTML
  /// byte count and its truncation back to this state.
  String _takeSubBuffer(_HtmlRenderState sub) {
    _rawHtmlBytesEmitted = sub._rawHtmlBytesEmitted;
    if (sub.truncated) {
      truncated = true;
    }
    return sub.buffer.toString();
  }

  /// The HTML of the blocks from [start] in [blocks] that one open block
  /// split by raw block elements made ([HtmlRunAttachment] ranges of one
  /// tree, consecutive in [blocks]), written as one range of that tree so
  /// the elements they share are written once, and the index after them.
  /// Null when `blocks[start]` is not the first of such blocks.
  ///
  _SplitBlockHtml? _splitOpenBlockRun(
    List<MarkdownBlockNode> blocks,
    int start,
  ) {
    final HtmlRunAttachment? first = _runAttachment(blocks[start]);
    final Object? tree = first?.runTree;
    if (tree is HtmlFoldRunTree && first!.startNodeIndex < first.endNodeIndex) {
      final ({String html, int end, bool holdsBackrefs}) run = _foldRun(
        blocks,
        start,
        first,
        tree,
      );
      return (
        html: run.html,
        end: run.end,
        startsParagraph: false,
        isHeading: false,
        holdsBackrefs: run.holdsBackrefs,
      );
    }
    if (first == null ||
        tree is! HtmlTree ||
        first.startNodeIndex >= first.endNodeIndex) {
      return null;
    }
    final HtmlElement container;
    final bool startsParagraph = isOpenBlockSplitListItemTree(tree);
    final bool isHeading = isOpenBlockHeadingGroupTree(tree);
    if (startsParagraph) {
      container = tree.root.children[0] as HtmlElement;
    } else if (isHeading || !isOpenBlockHtmlTree(tree)) {
      container = tree.root;
    } else {
      return null;
    }
    int endNode = first.endNodeIndex;
    List<({HtmlElement element, List<int> path})>? bindings =
        _withHeadingBindings(null, first, 0);
    int end = start + 1;
    while (end < blocks.length) {
      final HtmlRunAttachment? next = _runAttachment(blocks[end]);
      if (next == null ||
          !identical(next.runTree, tree) ||
          next.startNodeIndex != endNode) {
        break;
      }
      bindings = _withHeadingBindings(bindings, next, end - start);
      endNode = next.endNodeIndex;
      end++;
    }
    final String html = serializeResolvedHtmlChildrenRange(
      tree,
      container,
      first.startNodeIndex,
      endNode,
      options: options,
      blocks: start == 0 && end == blocks.length
          ? blocks
          : blocks.sublist(start, end),
      headingBindings:
          bindings ?? const <({HtmlElement element, List<int> path})>[],
      idPrefix: _idPrefix,
      linkFilter: _linkFilter,
      injectHeadingSlugIds: _slugIds,
      injectExplicitHeadingIds: _explicitIds,
      controlFree: _controlFree,
      inAnchor: _inAnchorElement || _openLinkWrapperCount > 0,
      writeMarkdownInline: _writeOpenBlockMarkdownInline,
    );
    return (
      html: html,
      end: end,
      startsParagraph: startsParagraph,
      isHeading: isHeading,
      holdsBackrefs: false,
    );
  }

  /// The HTML of the run of the document stream whose first fold-layer node
  /// is `blocks[start]`, with [first] its attachment and [firstTree] the
  /// run's tree, and the index after the run's nodes: the run is written
  /// once from its tree, the elements its nodes share written once, each
  /// Markdown leaf block it holds whole written as its own HTML.
  ///
  /// The run's nodes are those of one lineage ([HtmlFoldRunTree.lineage]):
  /// a stream's settled nodes carry the tree the run had when they
  /// settled, and a later tree of the run holds their closed subtrees at
  /// the same places, so the run is written from the tree of its last
  /// node, the latest, paired with that tree's own
  /// [HtmlFoldRunTree.headingBindings].
  ({String html, int end, bool holdsBackrefs}) _foldRun(
    List<MarkdownBlockNode> blocks,
    int start,
    HtmlRunAttachment first,
    HtmlFoldRunTree firstTree,
  ) {
    HtmlFoldRunTree runTree = firstTree;
    int endNode = first.endNodeIndex;
    int end = start + 1;
    while (end < blocks.length) {
      final HtmlRunAttachment? next = _runAttachment(blocks[end]);
      final Object? nextTree = next?.runTree;
      if (nextTree is! HtmlFoldRunTree ||
          !identical(nextTree.lineage, firstTree.lineage)) {
        break;
      }
      runTree = nextTree;
      if (next!.endNodeIndex > endNode) {
        endNode = next.endNodeIndex;
      }
      end++;
    }
    final List<({HtmlElement element, List<int> path})> headingBindings =
        runTree.headingBindings;
    final Map<int, HeadingNode>? headings = _foldRunHeadings(
      blocks,
      start,
      end,
      headingBindings,
    );
    final String html = serializeFoldRunChildren(
      runTree.tree,
      runTree.home,
      first.startNodeIndex,
      endNode,
      options: options,
      blocks: start == 0 && end == blocks.length
          ? blocks
          : blocks.sublist(start, end),
      headingBindings: headingBindings,
      idPrefix: _idPrefix,
      linkFilter: _linkFilter,
      injectHeadingSlugIds: _slugIds,
      injectExplicitHeadingIds: _explicitIds,
      controlFree: _controlFree,
      inAnchor: _inAnchorElement || _openLinkWrapperCount > 0,
      writeMarkdownInline: _writeOpenBlockMarkdownInline,
      writeKeptChildren: _writeFoldKeptChildren,
      writeMarkdownBlock: headings == null
          ? _writeFoldRunBlock
          : (StringBuffer out, MarkdownBlockNode block, bool bare) =>
                _writeFoldRunBlock(out, _withHeldSlugs(block, headings), bare),
    );
    return (
      html: html,
      end: end,
      holdsBackrefs: runTree.tree.elementKinds & HtmlTree.footnoteBackrefs != 0,
    );
  }

  /// [recorded], a block as a run's tree records it, with the slug each
  /// heading it is or holds has in [held] ([_foldRunHeadings]). It is stored
  /// [offsetDelta] before its place in the source, as a block an HTML block
  /// holds can be.
  static MarkdownBlockNode _withHeldSlugs(
    MarkdownBlockNode recorded,
    Map<int, HeadingNode> held, [
    int offsetDelta = 0,
  ]) {
    if (recorded is HeadingNode) {
      return _withHeldSlug(
        recorded,
        held[recorded.span.startOffset + offsetDelta],
      );
    }
    if (recorded is! HtmlBlockNode) {
      return rebuildContainerBlock(
        recorded,
        (MarkdownBlockNode child) => _withHeldSlugs(child, held, offsetDelta),
        raw: false,
      );
    }
    if (!htmlBlockHoldsHeadings(recorded)) {
      return recorded;
    }
    final ResolvedHtmlFragment fragment = rawPreResolvedHtmlFragment(recorded)!;
    final int childDelta = offsetDelta + rawHtmlChildOffsetDelta(recorded);
    return carryRunAttachment(
      recorded,
      rebindFrozenHtmlBlock(
        recorded,
        preResolved: withResolvedHtmlFragmentBlocks(
          fragment,
          freezeFreshList(<MarkdownBlockNode>[
            for (final MarkdownBlockNode child in fragment.blocks)
              _withHeldSlugs(child, held, childDelta),
          ]),
        ),
        contentIdentity: null,
      ),
    );
  }

  /// [recorded], a heading part as a run's tree records it, with the slug
  /// of [held], the heading the run holds for it. Its inline content, whose
  /// wrappers the tree writes itself, and the tree that content is written
  /// from are the recorded ones.
  static HeadingNode _withHeldSlug(HeadingNode recorded, HeadingNode? held) =>
      held == null
      ? recorded
      : carryRunAttachment(recorded, headingWithSlug(recorded, held.slug));

  /// The Markdown headings the run nodes `blocks[start .. end)` hold as
  /// parts, keyed by where each started when the run was folded: a node
  /// that stands for its heading whole, each heading its attachment's
  /// part-to-path index reaches, and each one an element took into its
  /// inline content ([HtmlRunAttachment.absorbedHeadings]). The tree records
  /// each part as the block it folded, whose wrappers the tree writes itself;
  /// a heading's slug is the one fact of a part that a rebuild after the fold
  /// changes (the slug recompute), so a heading is written with the slug the
  /// run holds.
  /// Null when the nodes hold no heading part.
  Map<int, HeadingNode>? _foldRunHeadings(
    List<MarkdownBlockNode> blocks,
    int start,
    int end,
    List<({HtmlElement element, List<int> path})> headingBindings,
  ) {
    Map<int, HeadingNode>? headings;
    int binding = 0;
    for (int i = start; i < end; i++) {
      final int rel = i - start;
      bool bindsHere = false;
      while (binding < headingBindings.length) {
        final List<int> path = headingBindings[binding].path;
        if (path.isNotEmpty && path[0] > rel) {
          break;
        }
        if (path.isNotEmpty && path[0] == rel) {
          bindsHere = true;
        }
        binding++;
      }
      final MarkdownBlockNode node = blocks[i];
      final HtmlRunAttachment? att = _runAttachment(node);
      if (att == null) {
        continue;
      }
      if (node is HeadingNode) {
        (headings ??= <int, HeadingNode>{})[node.span.startOffset -
                att.offsetDelta] =
            node;
      }
      for (final AbsorbedHeading held
          in att.absorbedHeadings ?? const <AbsorbedHeading>[]) {
        (headings ??= <int, HeadingNode>{})[held.startOffset] = held.heading;
      }
      // A part a heading the run converted holds, or one of its Markdown
      // headings, is found through the paths; with neither, none is walked.
      if (!bindsHere && !att.partsMayHoldHeadings) {
        continue;
      }
      final List<({SourceSpan span, List<int> path})>? paths = att.partToPath;
      if (paths == null) {
        continue;
      }
      for (final ({SourceSpan span, List<int> path}) part in paths) {
        final MarkdownBlockNode? held = foldPartAtPath(node, part.path);
        if (held is HeadingNode) {
          (headings ??= <int, HeadingNode>{})[part.span.startOffset] = held;
        }
      }
    }
    return headings;
  }

  /// Writes [block], a Markdown leaf block a run of the document stream
  /// holds whole, into [out]: as [renderBlock] writes it, or, [bare], the
  /// paragraph of a tight item, its inline content alone.
  void _writeFoldRunBlock(
    StringBuffer out,
    MarkdownBlockNode block,
    bool bare,
  ) {
    final _HtmlRenderState sub = _openSubBuffer();
    if (block is ListItemNode) {
      sub._renderListItem(block, tight: bare);
    } else if (bare && block is ParagraphNode) {
      sub.renderInlines(block.children);
    } else {
      sub.renderBlock(block);
    }
    final String html = _takeSubBuffer(sub);
    // The line feed after the block is the run tree's own text, as cmark-gfm
    // writes it for the surface.
    out.write(html.endsWith('\n') ? html.substring(0, html.length - 1) : html);
  }

  /// Writes the first [count] children of [container], the children a
  /// container's node keeps from before the run that starts inside it, into
  /// [out], as this renderer writes them inside the container: the nodes of
  /// an earlier run among them as that run, a [tight] item's paragraphs as
  /// their inline content, a task item's checkbox where the item starts.
  void _writeFoldKeptChildren(
    StringBuffer out,
    MarkdownBlockNode container,
    int count, {
    required bool tight,
  }) {
    final _HtmlRenderState sub = _openSubBuffer();
    if (container is ListNode) {
      final List<ListItemNode> items = rawListItems(container);
      for (int i = 0; i < count && !sub._outputBudgetReached; i++) {
        sub._renderListItem(items[i], tight: container.isItemTight(i));
      }
    } else {
      final List<MarkdownBlockNode> kept = childBlockListsOf(
        container,
      ).first.sublist(0, count);
      final bool? taskState = container is ListItemNode
          ? container.taskState
          : null;
      if (tight) {
        sub._renderTightKept(kept, taskState: taskState);
      } else if (taskState != null) {
        sub._renderLooseTaskChildren(kept, taskState);
      } else {
        sub.renderBlocks(kept);
      }
    }
    out.write(_takeSubBuffer(sub));
  }

  /// Writes [kept], the first children of a tight item, each ending its
  /// line: a run as a run, a paragraph as its inline content. The checkbox
  /// of a task item in [taskState] comes first, a space after it, since the
  /// item starts with a paragraph whatever its raw tags split that into.
  void _renderTightKept(
    List<MarkdownBlockNode> kept, {
    required bool? taskState,
  }) {
    if (taskState != null) {
      writeTaskCheckboxHtml(buffer, checked: taskState);
      buffer.write(' ');
    }
    int i = 0;
    while (i < kept.length && !_outputBudgetReached) {
      final _SplitBlockHtml? run = _splitOpenBlockRun(kept, i);
      if (run != null) {
        buffer.writeln(run.html);
        i = run.end;
        continue;
      }
      final MarkdownBlockNode child = kept[i];
      if (child is ParagraphNode) {
        _renderOpenBlockInlines(child, rawParagraphInlines(child));
        buffer.writeln();
      } else {
        renderBlock(child);
      }
      i++;
    }
  }

  /// [bindings] with the heading bindings of [attachment], the attachment of
  /// fragment [index] of a single open block split by its own raw HTML
  /// ([_splitOpenBlockRun]), added with their paths rooted at that fragment.
  static List<({HtmlElement element, List<int> path})>? _withHeadingBindings(
    List<({HtmlElement element, List<int> path})>? bindings,
    HtmlRunAttachment attachment,
    int index,
  ) {
    final List<({Object element, List<int> path})>? own =
        attachment.headingBindings;
    if (own == null) {
      return bindings;
    }
    for (final ({Object element, List<int> path}) entry in own) {
      final Object element = entry.element;
      if (element is! HtmlElement || entry.path.isEmpty) {
        continue;
      }
      (bindings ??= <({HtmlElement element, List<int> path})>[]).add((
        element: element,
        path: <int>[index, ...entry.path.skip(1)],
      ));
    }
    return bindings;
  }

  /// Whether `blocks[index + 1]` continues the [HtmlRunAttachment] range of
  /// `blocks[index]` in the same tree, so the two came from one open block
  /// split by raw block elements.
  bool _continuesOpenBlockRun(List<MarkdownBlockNode> blocks, int index) {
    if (index + 1 >= blocks.length) {
      return false;
    }
    final HtmlRunAttachment? own = _runAttachment(blocks[index]);
    final HtmlRunAttachment? next = _runAttachment(blocks[index + 1]);
    return own != null &&
        next != null &&
        own.runTree is HtmlTree &&
        identical(own.runTree, next.runTree) &&
        next.startNodeIndex == own.endNodeIndex;
  }

  /// Writes the top-level [blocks], then the one omission marker of the
  /// output: when the output budget cut [blocks] ([truncated]) or
  /// [restOmitted] says the document's rest was left out, the marker goes
  /// after every element has closed and after the footnote section, the
  /// last top-level block.
  void renderTop(List<MarkdownBlockNode> blocks, {required bool restOmitted}) {
    _topBlocks = blocks;
    renderBlocks(blocks);
    _topBlocks = null;
    if (truncated || restOmitted) {
      _writeRestMarker();
    }
  }

  /// Writes `<p class="markdown-omitted">`, the escaped words of a
  /// [MarkdownOmissionKind.documentRest] omission ([formatOmission]) and
  /// `</p>` on a line of their own, or nothing when those words are empty.
  /// It writes past the output budget, so the marker is never cut. Every
  /// block ends its output with a line feed, a block the budget cut too, so
  /// the marker starts a line.
  void _writeRestMarker() {
    final String? words = formatOmission(documentRestOmission, _omissionText);
    if (words == null) {
      return;
    }
    assert(
      _writtenCodeUnits == 0 ||
          (buffer.isEmpty ? _outputChunks!.last : buffer.toString()).endsWith(
            '\n',
          ),
      'every block ends its output with a line feed',
    );
    buffer.write('<p class="markdown-omitted">');
    writeEscapedHtml(buffer, words);
    buffer.write('</p>\n');
  }

  void renderBlocks(List<MarkdownBlockNode> blocks) {
    final int len = blocks.length;
    final List<HtmlWrapperEntry>? enclosing = _enclosingWrappers;
    if (enclosing == null || enclosing.isEmpty) {
      final bool topLevel = identical(blocks, _topBlocks);
      int i = 0;
      while (i < len) {
        if (topLevel) {
          _chunkAtTopLevelBlockEnd();
        }
        if (_outputBudgetReached) {
          return;
        }
        if (options.resolveHtml) {
          final _SplitBlockHtml? run = _splitOpenBlockRun(blocks, i);
          if (run != null) {
            buffer.write(run.html);
            if (run.html.isNotEmpty && !run.html.endsWith('\n')) {
              buffer.writeln();
            }
            i = run.end;
            continue;
          }
        }
        final MarkdownBlockNode block = blocks[i];
        final HtmlInheritedContext? ctx = htmlInheritedContextOf(block);
        if (ctx != null && ctx.wrappers.isNotEmpty) {
          _renderBlocksWithWrappers(blocks, i, 0);
          return;
        }
        renderBlock(block);
        i++;
      }
      return;
    }
    _renderBlocksWithWrappers(blocks, 0, enclosing.length);
  }

  /// Renders `blocks[startIndex..]` while sharing consecutive sibling
  /// [HtmlInheritedContext.wrappers] chains and keeping closing wrapper tags
  /// attached before the last non-empty block's trailing newline.
  void _renderBlocksWithWrappers(
    List<MarkdownBlockNode> blocks,
    int startIndex,
    int baseEnclosingLen,
  ) {
    final int len = blocks.length;
    List<HtmlWrapperEntry>? openWrappers;
    bool pendingNewline = false;
    for (int i = startIndex; i < len; i++) {
      if (truncated || _outputBudgetReached) {
        if (openWrappers != null && openWrappers.isNotEmpty) {
          _closeWrapperRange(openWrappers, 0);
        }
        if (pendingNewline) {
          buffer.writeln();
        }
        return;
      }
      final MarkdownBlockNode block = blocks[i];
      final List<HtmlWrapperEntry>? target = _siblingWrappersOf(
        block,
        baseEnclosingLen,
      );
      if ((openWrappers == null || openWrappers.isEmpty) && target == null) {
        if (pendingNewline) {
          buffer.writeln();
          pendingNewline = false;
        }
        renderBlock(block);
        continue;
      }
      openWrappers ??= <HtmlWrapperEntry>[];
      final int prefix = _commonWrapperPrefix(openWrappers, target);
      if (prefix < openWrappers.length) {
        _closeWrapperRange(openWrappers, prefix);
        if (openWrappers.isEmpty && pendingNewline) {
          buffer.writeln();
          pendingNewline = false;
        }
      }
      if (target != null && target.length > openWrappers.length) {
        if (pendingNewline) {
          buffer.writeln();
          pendingNewline = false;
        }
        final List<HtmlWrapperEntry> enclosing = _enclosingWrappers ??=
            <HtmlWrapperEntry>[];
        for (int w = openWrappers.length; w < target.length; w++) {
          final HtmlWrapperEntry entry = target[w];
          _writeOpenWrapperEntry(entry);
          openWrappers.add(entry);
          enclosing.add(entry);
          if (entry.kind == HtmlWrapperKind.link) {
            _openLinkWrapperCount++;
          }
        }
      }
      if (openWrappers.isEmpty) {
        renderBlock(block);
        continue;
      }
      final String blockHtml = _renderBlockToString(block);
      if (blockHtml.isEmpty) {
        continue;
      }
      if (pendingNewline) {
        buffer.writeln();
        pendingNewline = false;
      }
      if (blockHtml.endsWith('\n')) {
        buffer.write(blockHtml.substring(0, blockHtml.length - 1));
        pendingNewline = true;
      } else {
        buffer.write(blockHtml);
      }
    }
    if (openWrappers != null && openWrappers.isNotEmpty) {
      _closeWrapperRange(openWrappers, 0);
    }
    if (pendingNewline) {
      buffer.writeln();
    }
  }

  void _renderBlockFromInline(MarkdownBlockNode block) {
    final int savedDepth = _inlineDepth;
    final List<HtmlWrapperEntry>? savedPending = _pendingWrappers;
    final List<bool>? savedRawStack = _rawWrapperSuppressedStack;
    _inlineDepth = 0;
    _pendingWrappers = null;
    _rawWrapperSuppressedStack = null;
    try {
      renderBlock(block);
    } finally {
      _inlineDepth = savedDepth;
      _pendingWrappers = savedPending;
      _rawWrapperSuppressedStack = savedRawStack;
    }
  }

  void renderBlock(MarkdownBlockNode block) {
    if (_outputBudgetReached) {
      return;
    }
    if (_inlineDepth != 0) {
      _renderBlockFromInline(block);
      return;
    }
    switch (block) {
      case FrontmatterNode():
        return;
      case HeadingNode():
        final int rank = markdownHeadingTagIndexOf(block.level);
        final String? rawId = (_explicitIds && block.explicitId != null)
            ? block.explicitId
            : (_slugIds ? block.slug : null);
        if (rawId != null && rawId.isNotEmpty) {
          buffer.write(_headingOpenWithIdTags[rank]);
          writeEscapedHtml(buffer, _prefixed(rawId));
          buffer.write('">');
        } else {
          buffer.write(_headingOpenTags[rank]);
        }
        _renderOpenBlockInlines(block, rawHeadingInlines(block));
        buffer.write(_headingCloseTags[rank]);
      case ParagraphNode():
        if (isAnonymousParagraph(block)) {
          _renderOpenBlockInlines(block, rawParagraphInlines(block));
          buffer.writeln();
        } else {
          buffer.write('<p>');
          _renderOpenBlockInlines(block, rawParagraphInlines(block));
          buffer.write('</p>\n');
        }
      case CodeBlockNode():
        final MarkdownHtmlCodeBlockHook? codeHook = _codeBlockHook;
        if (codeHook != null) {
          final String? custom = codeHook(block);
          if (custom != null) {
            _writeHookBlock(custom);
            return;
          }
        }
        final String? lang = block.language;
        if (block.isFenced && lang != null && lang.isNotEmpty) {
          buffer.write('<pre><code class="language-');
          writeEscapedHtml(buffer, lang);
          buffer.write('">');
        } else {
          buffer.write('<pre><code>');
        }
        writeEscapedHtml(buffer, block.literal);
        buffer.write('</code></pre>\n');
      case BlockQuoteNode():
        buffer.write('<blockquote>\n');
        renderBlocks(rawBlockQuoteChildren(block));
        buffer.write('</blockquote>\n');
      case AlertNode():
        writeAlertStartHtml(buffer, block);
        renderBlocks(rawAlertChildren(block));
        buffer.write('</div>\n');
      case ListNode():
        if (!block.ordered) {
          buffer.write('<ul>\n');
        } else if (block.start == 1) {
          buffer.write('<ol>\n');
        } else {
          buffer
            ..write('<ol start="')
            ..write(block.start)
            ..write('">\n');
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
        buffer.write(block.ordered ? '</ol>\n' : '</ul>\n');
      case ListItemNode():
        _renderListItem(block, tight: block.tight ?? false);
      case TableNode():
        if (!tableHasRowspan(block) &&
            !tableHoldsBlocks(block) &&
            rawTableCaptions(block).isEmpty) {
          final GfmTableCellTrees? cellTrees = _gfmCellTreesOf(block);
          final List<TableCellNode> headers = rawTableHeaders(block);
          final List<List<TableCellNode>> rows = rawTableRows(block);
          final int bodyStart = headers.isEmpty ? 0 : 1;
          final Uint8List? rowDirections = _tableRowDirections(
            block,
            bodyStart + rows.length,
          );
          _writeWithDir(
            '<table>\n<thead>\n<tr>\n',
            '<table>\n<thead>\n<tr',
            _rowDirectionAt(rowDirections, headers.isEmpty ? -1 : 0),
          );
          forEachActiveTableCell(headers, (
            TableCellNode header,
            int col,
            int span,
          ) {
            final HtmlDirection direction = _exportedDirection(
              rawTableCellDirection(header),
            );
            if (span > 1) {
              buffer
                ..write('<th colspan="')
                ..write(span)
                ..write('"');
              writeTableAlignmentAttr(buffer, header.alignment);
              writeHtmlDirAttr(buffer, direction);
              buffer.write('>');
            } else if (direction == HtmlDirection.none) {
              buffer.write(_thOpenTags[header.alignment.index]);
            } else {
              buffer.write('<th');
              writeTableAlignmentAttr(buffer, header.alignment);
              writeHtmlDirAttr(buffer, direction);
              buffer.write('>');
            }
            final GfmTableCellTree? cellTree = cellTrees?.cellAt(0, col);
            if (cellTree != null) {
              _writeGfmCellTree(cellTree, header);
            } else {
              renderInlines(rawTableCellInlines(header));
            }
            buffer.write('</th>\n');
          });
          buffer.write('</tr>\n</thead>\n');
          if (rows.isNotEmpty) {
            buffer.write('<tbody>\n');
            for (int r = 0; r < rows.length; r++) {
              if (_outputBudgetReached) {
                break;
              }
              final List<TableCellNode> row = rows[r];
              _writeWithDir(
                '<tr>\n',
                '<tr',
                _rowDirectionAt(rowDirections, bodyStart + r),
              );
              forEachActiveTableCell(row, (
                TableCellNode cell,
                int col,
                int span,
              ) {
                final HtmlDirection direction = _exportedDirection(
                  rawTableCellDirection(cell),
                );
                if (span > 1) {
                  buffer
                    ..write('<td colspan="')
                    ..write(span)
                    ..write('"');
                  writeTableAlignmentAttr(buffer, cell.alignment);
                  writeHtmlDirAttr(buffer, direction);
                  buffer.write('>');
                } else if (direction == HtmlDirection.none) {
                  buffer.write(_tdOpenTags[cell.alignment.index]);
                } else {
                  buffer.write('<td');
                  writeTableAlignmentAttr(buffer, cell.alignment);
                  writeHtmlDirAttr(buffer, direction);
                  buffer.write('>');
                }
                final GfmTableCellTree? cellTree = cellTrees?.cellAt(
                  r + 1,
                  col,
                );
                if (cellTree != null) {
                  _writeGfmCellTree(cellTree, cell);
                } else {
                  renderInlines(rawTableCellInlines(cell));
                }
                buffer.write('</td>\n');
              });
              buffer.write('</tr>\n');
            }
            buffer.write('</tbody>\n');
          }
          buffer.write('</table>\n');
        } else {
          _renderRichTable(block);
        }
      case ThematicBreakNode():
        buffer.write('<hr />\n');
      case HtmlBlockNode():
        if (options.resolveHtml) {
          _writeGithubHtmlBlock(block);
        } else {
          _writeHtmlBlockSource(block, escapeHtml: false);
        }
      case DetailsBlockNode():
        buffer.write('<details');
        if (block.initiallyOpen) {
          buffer.write(' open');
        }
        final HtmlDirection summaryDirection = _exportedDirection(
          rawDetailsSummaryDirection(block),
        );
        if (!options.resolveHtml || rawDetailsHasSummaryElement(block)) {
          final List<MarkdownInlineNode> summaryInlines =
              rawDetailsSummaryInlines(block);
          _writeWithDir('>\n<summary>', '>\n<summary', summaryDirection);
          if (summaryInlines.isNotEmpty) {
            renderInlines(summaryInlines);
          } else {
            writeEscapedHtml(buffer, block.summary);
          }
          buffer.write('</summary>\n');
        } else {
          final ({
            List<MarkdownInlineNode> inlines,
            String? label,
            String semanticLabel,
          })
          summary = detailsSummaryOf(block, resolveHtml: options.resolveHtml);
          _writeWithDir('><summary>', '><summary', summaryDirection);
          if (summary.inlines.isNotEmpty) {
            renderInlines(summary.inlines);
          }
          if (summary.label != null) {
            writeEscapedHtml(buffer, summary.label!);
          }
          buffer.write('</summary>\n');
        }
        renderBlocks(rawDetailsChildren(block));
        buffer.write('</details>\n');
      case AlignedBlockNode():
        final bool isCenter = rawAlignedIsCenterTag(block);
        if (options.resolveHtml && !isCenter) {
          final AlignedBlockScope scope = rawAlignedScope(block);
          if (scope == AlignedBlockScope.presentation) {
            _renderPresentedBlock(block);
            return;
          }
          if (scope == AlignedBlockScope.container) {
            _renderContainerBlock(block);
            return;
          }
        }
        final String alignedTag = markdownAlignedTagOf(isCenter: isCenter);
        if (isCenter) {
          buffer.write('<center');
          if (rawAlignedHasExplicitAlign(block)) {
            buffer
              ..write(' align="')
              ..write(block.alignment.name)
              ..write('"');
          }
        } else if (!options.resolveHtml) {
          buffer
            ..write('<div align="')
            ..write(block.alignment.name)
            ..write('"');
        } else {
          buffer.write('<div');
          _writeAlignedAlignAttr(block);
        }
        if (options.resolveHtml) {
          writeHtmlDirAttr(buffer, rawAlignedDirection(block));
          final String? anchorId = rawAlignedAnchorId(block);
          if (anchorId != null && anchorId.isNotEmpty) {
            buffer.write(' id="');
            writeEscapedHtml(buffer, _prefixed(anchorId));
            buffer.write('"');
          }
        }
        buffer.write('>\n');
        renderBlocks(rawAlignedChildren(block));
        buffer
          ..write('</')
          ..write(alignedTag)
          ..write('>\n');
      case FigureBlockNode():
        buffer.write('<figure>\n');
        // The parts are written in source order: the children before
        // [FigureBlockNode.captionPosition], the caption, the rest.
        final List<MarkdownBlockNode> children = rawFigureChildren(block);
        final int split = block.captionPosition;
        for (int i = 0; i < split; i++) {
          renderBlock(children[i]);
        }
        if (block.hasCaption) {
          _writeWithDir(
            '<figcaption>',
            '<figcaption',
            _exportedDirection(rawFigureCaptionDirection(block)),
          );
          final List<MarkdownInlineNode> capInlines = rawFigureCaptionInlines(
            block,
          );
          if (capInlines.isNotEmpty) {
            renderInlines(capInlines);
          } else {
            writeEscapedHtml(buffer, block.caption ?? '');
          }
          buffer.write('</figcaption>\n');
        }
        for (int i = split; i < children.length; i++) {
          renderBlock(children[i]);
        }
        buffer.write('</figure>\n');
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
        buffer.write('\n\$\$</div>\n');
      case DefinitionListNode():
        buffer.write('<dl>\n');
        final List<DefinitionGroup> groups = rawDefinitionGroups(block);
        for (int i = 0; i < groups.length; i++) {
          if (_outputBudgetReached) {
            break;
          }
          final DefinitionGroup group = groups[i];
          _writeWithDir(
            '<dt>',
            '<dt',
            _exportedDirection(rawDefinitionTermDirection(group)),
          );
          renderInlines(rawDefinitionTerm(group));
          buffer.write('</dt>\n');
          final List<List<MarkdownBlockNode>> defs = rawDefinitionBodies(group);
          final Uint8List? defDirections = rawDefinitionDirections(group);
          for (int j = 0; j < defs.length; j++) {
            if (_outputBudgetReached) {
              break;
            }
            final List<MarkdownBlockNode> def = defs[j];
            final HtmlDirection defDirection =
                defDirections == null || j >= defDirections.length
                ? HtmlDirection.none
                : _exportedDirection(htmlDirectionOfCode(defDirections[j]));
            if (def.length == 1 && def.first is ParagraphNode) {
              final ParagraphNode p = def.first as ParagraphNode;
              _writeWithDir('<dd>', '<dd', defDirection);
              _renderOpenBlockInlines(p, rawParagraphInlines(p));
              buffer.write('</dd>\n');
            } else {
              _writeWithDir('<dd>\n', '<dd', defDirection);
              renderBlocks(def);
              buffer.write('</dd>\n');
            }
          }
        }
        buffer.write('</dl>\n');
      case FootnoteDefinitionNode():
        _renderFootnoteDefinition(block);
      case FootnoteSectionNode():
        buffer.write('<section class="footnotes" data-footnotes>\n<ol>\n');
        final List<FootnoteDefinitionNode> fnDefs = rawFootnoteSectionDefs(
          block,
        );
        for (int i = 0; i < fnDefs.length; i++) {
          if (_outputBudgetReached) {
            break;
          }
          _renderFootnoteDefinition(fnDefs[i]);
        }
        buffer.write('</ol>\n</section>\n');
    }
  }

  /// Writes the `align` attribute of the aligned block [block] when its
  /// source gave one (its explicit-align bit), and nothing otherwise.
  @pragma('vm:prefer-inline')
  void _writeAlignedAlignAttr(AlignedBlockNode block) {
    if (rawAlignedHasExplicitAlign(block)) {
      writeTableAlignmentAttr(buffer, block.alignment);
    }
  }

  /// The direction [home] gives the `dir` attribute of the element that
  /// holds it: [home] under `resolveHtml`, and none with it off, which
  /// writes no `dir`.
  @pragma('vm:prefer-inline')
  HtmlDirection _exportedDirection(HtmlDirection home) =>
      options.resolveHtml ? home : HtmlDirection.none;

  /// Writes [literal], an opening tag (with any text before it) whose name
  /// ends [open]'s text, with [direction]'s `dir` attribute added after the
  /// name when [direction] is not none.
  @pragma('vm:prefer-inline')
  void _writeWithDir(String literal, String open, HtmlDirection direction) {
    if (direction == HtmlDirection.none) {
      buffer.write(literal);
      return;
    }
    assert(literal.startsWith(open));
    buffer.write(open);
    writeHtmlDirAttr(buffer, direction);
    buffer.write(literal.substring(open.length));
  }

  /// The direction each of the first [rowCount] grid rows of [table] takes
  /// from its row scopes, as [HtmlDirection] codes (the header row, when
  /// there is one, is row `0`), the innermost scope covering a row winning;
  /// `null` when no row scope is recorded.
  static Uint8List? _tableRowDirections(TableNode table, int rowCount) {
    final Int32List? scopes = rawTableRowScopes(table);
    if (scopes == null) {
      return null;
    }
    final Uint8List directions = Uint8List(rowCount);
    // Scopes run in tree order, a row group's before its rows', so a later
    // scope is the inner one.
    for (int i = 0; i + 2 < scopes.length; i += 3) {
      final int first = scopes[i];
      final int end = first + scopes[i + 1];
      for (int r = first < 0 ? 0 : first; r < end && r < rowCount; r++) {
        directions[r] = scopes[i + 2];
      }
    }
    return directions;
  }

  /// The `dir` direction of grid row [row] from [directions]
  /// ([_tableRowDirections]): none for a row past them or a negative [row].
  @pragma('vm:prefer-inline')
  HtmlDirection _rowDirectionAt(Uint8List? directions, int row) =>
      directions == null || row < 0 || row >= directions.length
      ? HtmlDirection.none
      : _exportedDirection(htmlDirectionOfCode(directions[row]));

  /// Writes an [AlignedBlockScope.presentation] wrapper under `resolveHtml`:
  /// its one child's element, with the wrapper's `align` (when its source
  /// gave one) and `dir` on the child's own opening tag.
  void _renderPresentedBlock(AlignedBlockNode block) {
    final List<MarkdownBlockNode> children = rawAlignedChildren(block);
    _writeWithOpeningAttrs(
      _renderBlocksToString(children),
      children.length == 1 ? _renderedOpeningTagOf(children.first) : null,
      block,
    );
  }

  /// Writes an [AlignedBlockScope.container] wrapper with no `<center>` under
  /// `resolveHtml`: a kept element with no node of its own. The wrapper
  /// knows its blocks and not the element, so with neither an `align` its
  /// source gave nor a `dir` it writes its blocks with no element; a heading
  /// group (the wrapper's first block is a heading) carries them on the
  /// heading's opening tag; any other writes its blocks inside a `<div>`
  /// that carries them ([_writeWithOpeningAttrs]). A table caption list's
  /// wrapper is read by [_renderTableCaption], which writes its `dir` on
  /// `<caption>`.
  void _renderContainerBlock(AlignedBlockNode block) {
    final List<MarkdownBlockNode> children = rawAlignedChildren(block);
    if (!rawAlignedHasExplicitAlign(block) &&
        rawAlignedDirection(block) == HtmlDirection.none) {
      renderBlocks(children);
      return;
    }
    final MarkdownBlockNode? first = children.isEmpty ? null : children.first;
    _writeWithOpeningAttrs(
      _renderBlocksToString(children),
      first is HeadingNode ? markdownHeadingTagOf(first.level) : null,
      block,
    );
  }

  /// The name of the opening tag this renderer's arm for [block] writes
  /// first, or `null` when that arm writes no element of its own first (an
  /// anonymous paragraph, an HTML block, front matter) or writes a `dir` of
  /// its own on it (a list item, an aligned block).
  static String? _renderedOpeningTagOf(MarkdownBlockNode block) =>
      switch (block) {
        HeadingNode() => markdownHeadingTagOf(block.level),
        ParagraphNode() => isAnonymousParagraph(block) ? null : 'p',
        CodeBlockNode() => 'pre',
        MathBlockNode() => 'div',
        BlockQuoteNode() => 'blockquote',
        AlertNode() => 'div',
        ListNode() => markdownListTagOf(ordered: block.ordered),
        ListItemNode() => null,
        TableNode() => 'table',
        ThematicBreakNode() => 'hr',
        DetailsBlockNode() => 'details',
        FigureBlockNode() => 'figure',
        AlignedBlockNode() => null,
        DefinitionListNode() => 'dl',
        FootnoteSectionNode() => 'section',
        FootnoteDefinitionNode() => 'li',
        FrontmatterNode() => null,
        HtmlBlockNode() => null,
      };

  /// Writes [html], the renderer's output for the children of the wrapper
  /// [block], with [block]'s `align` (when its source gave one) and `dir`
  /// added after the name of the opening tag [tag] that [html] starts with.
  /// When [html] does not start with that tag (a hook wrote it, or [tag] is
  /// `null`), [html] is written inside a `<div>` that carries them, so the
  /// export keeps both facts; an empty [html] (the output budget cut it)
  /// writes nothing.
  void _writeWithOpeningAttrs(
    String html,
    String? tag,
    AlignedBlockNode block,
  ) {
    if (html.isEmpty) {
      return;
    }
    final int nameEnd = tag == null ? -1 : _leadingTagNameEnd(html, tag);
    if (nameEnd < 0) {
      buffer.write('<div');
      _writeAlignedAlignAttr(block);
      writeHtmlDirAttr(buffer, rawAlignedDirection(block));
      buffer
        ..write('>\n')
        ..write(html);
      if (!html.endsWith('\n')) {
        buffer.writeln();
      }
      buffer.write('</div>\n');
      return;
    }
    buffer.write(html.substring(0, nameEnd));
    _writeAlignedAlignAttr(block);
    writeHtmlDirAttr(buffer, rawAlignedDirection(block));
    buffer.write(html.substring(nameEnd));
  }

  /// The offset just past [tag] when [html] starts with an opening tag of
  /// that name (a `<`, [tag], then `>`, `/` or white space), or `-1`.
  static int _leadingTagNameEnd(String html, String tag) {
    final int end = tag.length + 1;
    if (html.length <= end ||
        html.codeUnitAt(0) != 0x3C ||
        !html.startsWith(tag, 1)) {
      return -1;
    }
    final int next = html.codeUnitAt(end);
    // `>`, `/`, space, tab or line feed.
    return next == 0x3E ||
            next == 0x2F ||
            next == 0x20 ||
            next == 0x09 ||
            next == 0x0A
        ? end
        : -1;
  }

  /// Renders a [TableNode] carrying captions, row spans, or block-holding
  /// cells using [htmlTableGrid] for exact 2D cell placement.
  void _renderRichTable(TableNode block) {
    final GfmTableCellTrees? cellTrees = _gfmCellTreesOf(block);
    buffer.write('<table>\n');
    final List<List<MarkdownBlockNode>> captions = rawTableCaptions(block);
    if (captions.isNotEmpty &&
        (!options.resolveHtml || keepsHtmlElement(options, 'caption'))) {
      for (int i = 0; i < captions.length; i++) {
        if (_outputBudgetReached) {
          break;
        }
        _renderTableCaption(captions[i]);
      }
    }
    final bool hasHeader = rawTableHeaders(block).isNotEmpty;
    final HtmlTableGrid<TableCellNode> grid = htmlTableGrid(block);
    final Uint8List? rowDirections = _tableRowDirections(block, grid.rowCount);
    if (hasHeader && grid.rowCount > 0) {
      _writeWithDir(
        '<thead>\n<tr>\n',
        '<thead>\n<tr',
        _rowDirectionAt(rowDirections, 0),
      );
      _renderPlacedTableRow(grid.rows[0], cellTrees, isHeaderRow: true);
      buffer.write('</tr>\n</thead>\n');
    }
    final int bodyStart = hasHeader ? 1 : 0;
    if (bodyStart < grid.rowCount) {
      buffer.write('<tbody>\n');
      for (int r = bodyStart; r < grid.rowCount; r++) {
        if (_outputBudgetReached) {
          break;
        }
        _writeWithDir('<tr>\n', '<tr', _rowDirectionAt(rowDirections, r));
        _renderPlacedTableRow(grid.rows[r], cellTrees, isHeaderRow: false);
        buffer.write('</tr>\n');
      }
      buffer.write('</tbody>\n');
    }
    buffer.write('</table>\n');
  }

  /// Writes one table caption block list inside `<caption>...</caption>`.
  ///
  /// Under `resolveHtml`, a caption with `dir` is a list of one
  /// [AlignedBlockScope.container] wrapper with no `<center>`: its `dir` is
  /// written on `<caption>` and its blocks inside it.
  void _renderTableCaption(List<MarkdownBlockNode> captionBlocks) {
    if (captionBlocks.isEmpty) {
      buffer.write('<caption></caption>\n');
      return;
    }
    HtmlDirection direction = HtmlDirection.none;
    MarkdownBlockNode first = captionBlocks.first;
    if (options.resolveHtml &&
        captionBlocks.length == 1 &&
        first is AlignedBlockNode &&
        rawAlignedScope(first) == AlignedBlockScope.container &&
        !rawAlignedIsCenterTag(first)) {
      direction = _exportedDirection(rawAlignedDirection(first));
      captionBlocks = rawAlignedChildren(first);
      if (captionBlocks.isEmpty) {
        _writeWithDir('<caption>', '<caption', direction);
        buffer.write('</caption>\n');
        return;
      }
      first = captionBlocks.first;
    }
    if (captionBlocks.length == 1 &&
        first is ParagraphNode &&
        htmlInheritedContextOf(first) == null) {
      _writeWithDir('<caption>', '<caption', direction);
      _renderOpenBlockInlines(first, rawParagraphInlines(first));
      buffer.write('</caption>\n');
      return;
    }
    _writeWithDir('<caption>\n', '<caption', direction);
    renderBlocks(captionBlocks);
    buffer.write('</caption>\n');
  }

  /// The resolved trees of the cells of the GFM pipe table [table] that
  /// hold raw HTML read under `resolveHtml`, read once per table:
  /// [GfmTableCellTrees.cellAt] gives the cell at a row (0 for the header
  /// row) and column.
  GfmTableCellTrees? _gfmCellTreesOf(TableNode table) {
    if (!options.resolveHtml) {
      return null;
    }
    final Object? trees = _runAttachment(table)?.runTree;
    return trees is GfmTableCellTrees ? trees : null;
  }

  /// Writes the content of the GFM pipe-table cell [cell] from [cellTree], its
  /// resolved tree.
  void _writeGfmCellTree(GfmTableCellTree cellTree, TableCellNode cell) {
    buffer.write(
      serializeResolvedHtmlChildren(
        cellTree.tree,
        cellTree.cell,
        options: options,
        blocks: rawTableCellBlocks(cell),
        headingBindings: cellTree.headingBindings,
        idPrefix: _idPrefix,
        linkFilter: _linkFilter,
        injectHeadingSlugIds: _slugIds,
        injectExplicitHeadingIds: _explicitIds,
        controlFree: _controlFree,
        inAnchor: _inAnchorElement || _openLinkWrapperCount > 0,
        writeMarkdownInline: _writeOpenBlockMarkdownInline,
      ),
    );
  }

  /// Writes placed cells of one row of a table from [htmlTableGrid], a
  /// cell [cellTrees], the table's [_gfmCellTreesOf], holds from its tree.
  void _renderPlacedTableRow(
    List<HtmlTablePlacedCell<TableCellNode>> placedRow,
    GfmTableCellTrees? cellTrees, {
    required bool isHeaderRow,
  }) {
    for (int i = 0; i < placedRow.length; i++) {
      if (_outputBudgetReached) {
        return;
      }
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
      writeHtmlDirAttr(buffer, _exportedDirection(rawTableCellDirection(cell)));
      final GfmTableCellTree? cellTree = cellTrees?.cellAt(
        placed.row,
        placed.col,
      );
      if (cellTree != null) {
        buffer.write('>');
        _writeGfmCellTree(cellTree, cell);
        buffer
          ..write('</')
          ..write(cellTag)
          ..write('>\n');
        continue;
      }
      final List<MarkdownBlockNode> cellBlocks = rawTableCellBlocks(cell);
      if (cellBlocks.isNotEmpty) {
        buffer.write('>\n');
        renderBlocks(cellBlocks);
        buffer
          ..write('</')
          ..write(cellTag)
          ..write('>\n');
      } else {
        buffer.write('>');
        renderInlines(rawTableCellInlines(cell));
        buffer
          ..write('</')
          ..write(cellTag)
          ..write('>\n');
      }
    }
  }

  void _renderListItem(ListItemNode item, {required bool tight}) {
    final List<MarkdownBlockNode> children = rawListItemChildren(item);
    final HtmlDirection direction = _exportedDirection(
      rawListItemDirection(item),
    );
    if (children.isEmpty) {
      if (item.taskState != null) {
        _writeWithDir('<li>', '<li', direction);
        writeTaskCheckboxHtml(buffer, checked: item.taskState!);
        buffer.write('</li>\n');
      } else {
        _writeWithDir('<li></li>\n', '<li', direction);
      }
      return;
    }

    if (tight) {
      // Whether the block before ends without a line feed, as a paragraph
      // does: the line feed is written once another block follows.
      bool lineOpen = false;
      int i = 0;
      while (i < children.length) {
        if (_outputBudgetReached) {
          break;
        }
        final MarkdownBlockNode child = children[i];
        final bool isFirst = i == 0;
        if (lineOpen) {
          buffer.writeln();
        }
        if (options.resolveHtml) {
          final _SplitBlockHtml? run = _splitOpenBlockRun(children, i);
          if (run != null) {
            if (isFirst &&
                child is! ParagraphNode &&
                !run.startsParagraph &&
                item.taskState == null) {
              // A run's tree leaves out the line feed after the item's
              // start tag, which the item writes as it does before any
              // first block other than the paragraph it starts with.
              _writeWithDir('<li>\n', '<li', direction);
            } else if (isFirst) {
              _writeWithDir('<li>', '<li', direction);
              if (item.taskState != null) {
                writeTaskCheckboxHtml(buffer, checked: item.taskState!);
                buffer.write(' ');
              }
            }
            buffer.write(run.html);
            lineOpen = !run.isHeading;
            if (!lineOpen) {
              buffer.writeln();
            }
            if (run.end == children.length) {
              buffer.write('</li>\n');
            }
            i = run.end;
            continue;
          }
        }
        final bool isLast = i == children.length - 1;
        if (child is ParagraphNode) {
          if (isFirst) {
            _writeWithDir('<li>', '<li', direction);
            if (item.taskState != null) {
              writeTaskCheckboxHtml(buffer, checked: item.taskState!);
              buffer.write(' ');
            }
          }
          _renderOpenBlockInlines(child, rawParagraphInlines(child));
          lineOpen = true;
          if (isLast) {
            buffer.write('</li>\n');
          }
        } else {
          if (isFirst) {
            _writeWithDir('<li>\n', '<li', direction);
            if (item.taskState != null) {
              writeTaskCheckboxHtml(buffer, checked: item.taskState!);
              buffer.writeln();
            }
          }
          renderBlock(child);
          lineOpen = false;
          if (isLast) {
            buffer.write('</li>\n');
          }
        }
        i++;
      }
      return;
    }

    // Loose list item.
    _writeWithDir('<li>\n', '<li', direction);
    final bool? taskState = item.taskState;
    if (taskState != null) {
      _renderLooseTaskChildren(children, taskState);
    } else {
      renderBlocks(children);
    }
    buffer.write('</li>\n');
  }

  /// Writes [children], the blocks a loose task item starts with, and the
  /// checkbox in [taskState]: first in the paragraph that starts the item,
  /// else before its first block.
  void _renderLooseTaskChildren(
    List<MarkdownBlockNode> children,
    bool taskState,
  ) {
    final MarkdownBlockNode first = children[0];
    if (first is! ParagraphNode) {
      writeTaskCheckboxHtml(buffer, checked: taskState);
      buffer.writeln();
      renderBlocks(children);
      return;
    }
    buffer.write('<p>');
    writeTaskCheckboxHtml(buffer, checked: taskState);
    buffer.write(' ');
    _renderOpenBlockInlines(first, rawParagraphInlines(first));
    // A paragraph split by a raw block element writes the rest of its
    // tree straight after its own element, as the run writer does.
    if (options.resolveHtml && _continuesOpenBlockRun(children, 0)) {
      buffer.write('</p>');
    } else {
      buffer.write('</p>\n');
    }
    if (children.length > 1) {
      renderBlocks(children.sublist(1));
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
      ..write('">\n');
    final List<MarkdownBlockNode> children = rawFootnoteDefChildren(def);

    if (children.isEmpty) {
      writeFootnoteBackrefsHtml(buffer, def, escapedLabel);
      buffer.write('\n</li>\n');
      return;
    }

    for (int i = 0; i < children.length; i++) {
      if (_outputBudgetReached) {
        break;
      }
      if (options.resolveHtml) {
        // The blocks a run of the document stream maps inside the
        // definition are written once, from the run's tree.
        final _SplitBlockHtml? run = _splitOpenBlockRun(children, i);
        if (run != null) {
          buffer.write(run.html);
          // A tree with the back references holds the line feeds after its
          // blocks too, wherever its raw tags put them.
          if (!run.holdsBackrefs) {
            if (run.html.isNotEmpty && !run.html.endsWith('\n')) {
              buffer.writeln();
            }
            if (run.end == children.length) {
              writeFootnoteBackrefsHtml(buffer, def, escapedLabel);
              buffer.writeln();
            }
          }
          i = run.end - 1;
          continue;
        }
      }
      final MarkdownBlockNode child = children[i];
      final bool isLast = i == children.length - 1;
      if (isLast && child is ParagraphNode) {
        buffer.write('<p>');
        _renderOpenBlockInlines(child, rawParagraphInlines(child));
        buffer.write(' ');
        writeFootnoteBackrefsHtml(buffer, def, escapedLabel);
        buffer.write('</p>\n');
      } else {
        renderBlock(child);
        if (isLast) {
          writeFootnoteBackrefsHtml(buffer, def, escapedLabel);
          buffer.writeln();
        }
      }
    }
    buffer.write('</li>\n');
  }

  /// Writes the inline content of an open Markdown block ([ParagraphNode] or
  /// [HeadingNode]): when [block] carries an open-block [HtmlRunAttachment],
  /// serializes its sanitized [HtmlTree] container's children directly so
  /// crossed formatting tags, raw HTML attributes, and past-limit skipped-tag
  /// markers match GitHub's export; otherwise falls back to [renderInlines].
  void _renderOpenBlockInlines(
    MarkdownBlockNode block,
    List<MarkdownInlineNode> fallbackInlines,
  ) {
    final HtmlRunAttachment? attachment = options.resolveHtml
        ? _runAttachment(block)
        : null;
    final Object? rawTree = attachment?.runTree;
    if (rawTree is! HtmlTree ||
        !isOpenBlockHtmlTree(rawTree) ||
        (_enclosingWrappers != null && _enclosingWrappers!.isNotEmpty)) {
      renderInlines(fallbackInlines);
      return;
    }
    final HtmlElement container = rawTree.root.children[0] as HtmlElement;
    final String output = serializeResolvedHtmlChildren(
      rawTree,
      container,
      options: options,
      idPrefix: _idPrefix,
      linkFilter: _linkFilter,
      controlFree: _controlFree,
      inAnchor: _inAnchorElement || _openLinkWrapperCount > 0,
      writeMarkdownInline: _writeOpenBlockMarkdownInline,
    );
    buffer.write(output);
  }

  /// Writes a Markdown-origin inline node carried inside an open-block
  /// [HtmlTree] into [out]. Atomic Markdown leaves pass a null [writeChildren]
  /// and delegate to [_renderInline]; Markdown containers wrap [writeChildren].
  void _writeOpenBlockMarkdownInline(
    StringBuffer out,
    MarkdownInlineNode node,
    void Function({bool inAnchor})? writeChildren,
  ) {
    if (writeChildren == null) {
      final StringBuffer saved = buffer;
      buffer = out;
      try {
        _renderInline(node);
      } finally {
        buffer = saved;
      }
      return;
    }
    switch (node) {
      case EmphasisNode():
        final bool prevStrong = _inStrong;
        _inStrong = false;
        out.write('<em>');
        writeChildren();
        out.write('</em>');
        _inStrong = prevStrong;
      case StrongNode():
        if (options.collapseNestedStrong && _inStrong) {
          writeChildren();
        } else {
          final bool prev = _inStrong;
          _inStrong = true;
          out.write('<strong>');
          writeChildren();
          out.write('</strong>');
          _inStrong = prev;
        }
      case StrikethroughNode():
        out.write('<del>');
        writeChildren();
        out.write('</del>');
      case HighlightNode():
        out.write('<mark>');
        writeChildren();
        out.write('</mark>');
      case SubscriptNode():
        out.write('<sub>');
        writeChildren();
        out.write('</sub>');
      case SuperscriptNode():
        out.write('<sup>');
        writeChildren();
        out.write('</sup>');
      case LinkNode():
        final bool blocked = _isLinkBlocked(node);
        final String? anchorId = rawLinkAnchorId(node);
        final String? anchorName = rawLinkAnchorName(node);
        if (!_shouldEmitLinkElement(
          blocked: blocked,
          anchorId: anchorId,
          anchorName: anchorName,
        )) {
          writeChildren();
          return;
        }
        out.write('<a');
        if (anchorId != null && anchorId.isNotEmpty) {
          out.write(' id="');
          writeEscapedHtml(out, _prefixed(anchorId));
          out.write('"');
        }
        if (anchorName != null && anchorName.isNotEmpty) {
          out.write(' name="');
          writeEscapedHtml(out, _prefixed(anchorName));
          out.write('"');
        }
        if (!blocked) {
          out
            ..write(' href="')
            ..write(percentEncodeUrl(node.destination))
            ..write('"');
        }
        if (node.title != null) {
          out.write(' title="');
          writeEscapedHtml(out, node.title!);
          out.write('"');
        }
        out.write('>');
        final bool outer = _inAnchorElement;
        _inAnchorElement = true;
        writeChildren(inAnchor: true);
        _inAnchorElement = outer;
        out.write('</a>');
      default:
        writeChildren();
    }
  }

  void renderInlines(List<MarkdownInlineNode> nodes) {
    final List<HtmlWrapperEntry>? enclosing = _enclosingWrappers;
    if (enclosing == null || enclosing.isEmpty) {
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
        _renderInlineAt(nodes, i);
      }
      return;
    }
    if (nodes.isEmpty) {
      return;
    }
    final bool isRoot = _inlineDepth == 0;
    final List<HtmlWrapperEntry>? savedPending = isRoot
        ? _pendingWrappers
        : null;
    final List<bool>? savedRawStack = isRoot
        ? _rawWrapperSuppressedStack
        : null;
    if (isRoot) {
      _pendingWrappers = List<HtmlWrapperEntry>.of(enclosing);
      _rawWrapperSuppressedStack = null;
    }
    _inlineDepth++;
    try {
      final int len = nodes.length;
      if (len == 1) {
        if (!_outputBudgetReached) {
          _renderInline(nodes[0]);
        }
      } else {
        for (int i = 0; i < len; i++) {
          if (_outputBudgetReached) {
            break;
          }
          _renderInlineAt(nodes, i);
        }
      }
    } finally {
      _inlineDepth--;
      if (isRoot) {
        _pendingWrappers = savedPending;
        _rawWrapperSuppressedStack = savedRawStack;
      }
    }
  }

  /// Writes `nodes[i]`. A keycap whose own start tag is the token before it
  /// ([_isOwnKeycapStartTag]), as the inline parser keeps a `<kbd>` with a
  /// valid `dir` under `resolveHtml: false`, writes its children alone: its
  /// tags, `dir` included, are the scope tokens around it, written as raw
  /// HTML.
  @pragma('vm:prefer-inline')
  void _renderInlineAt(List<MarkdownInlineNode> nodes, int i) {
    final MarkdownInlineNode node = nodes[i];
    if (node is KbdInlineNode &&
        i > 0 &&
        _isOwnKeycapStartTag(nodes[i - 1], node)) {
      renderInlines(node.children);
      return;
    }
    _renderInline(node);
  }

  /// Whether [token] is the start tag of [keycap] itself: a raw `kbd` start
  /// tag whose non-empty span starts where the keycap's span starts, which
  /// no other tag of a parsed source does.
  static bool _isOwnKeycapStartTag(
    MarkdownInlineNode token,
    KbdInlineNode keycap,
  ) {
    if (token is! RawHtmlInlineNode) {
      return false;
    }
    final SourceSpan span = token.span;
    final String html = token.html;
    return span.startOffset == keycap.span.startOffset &&
        span.endOffset > span.startOffset &&
        html.length > 4 &&
        (html.codeUnitAt(1) | 0x20) == 0x6B &&
        (html.codeUnitAt(2) | 0x20) == 0x62 &&
        (html.codeUnitAt(3) | 0x20) == 0x64;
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
          buffer.write('<br />\n');
        } else {
          buffer.writeln();
        }
      case HardBreakNode():
        buffer.write('<br />\n');
      case InlineBreakNode():
        buffer.write('<br />');
      case CodeSpanNode():
        buffer.write('<code>');
        writeEscapedHtml(buffer, node.literal);
        buffer.write('</code>');
      case EmphasisNode():
        if (_pendingWrappers != null &&
            _pendingWrappers!.isNotEmpty &&
            _consumePendingWrapperKind(HtmlWrapperKind.italic)) {
          renderInlines(node.children);
        } else {
          final bool prevStrong = _inStrong;
          _inStrong = false;
          buffer.write('<em>');
          renderInlines(node.children);
          buffer.write('</em>');
          _inStrong = prevStrong;
        }
      case StrongNode():
        if ((_pendingWrappers != null &&
                _pendingWrappers!.isNotEmpty &&
                _consumePendingWrapperKind(HtmlWrapperKind.bold)) ||
            (options.collapseNestedStrong && _inStrong)) {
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
        if (_pendingWrappers != null &&
            _pendingWrappers!.isNotEmpty &&
            _consumePendingWrapperKind(HtmlWrapperKind.strikethrough)) {
          renderInlines(node.children);
        } else {
          buffer.write('<del>');
          renderInlines(node.children);
          buffer.write('</del>');
        }
      case HighlightNode():
        if (_pendingWrappers != null &&
            _pendingWrappers!.isNotEmpty &&
            _consumePendingOtherTag('mark')) {
          renderInlines(node.children);
        } else {
          buffer.write('<mark>');
          renderInlines(node.children);
          buffer.write('</mark>');
        }
      case SubscriptNode():
        if (_pendingWrappers != null &&
            _pendingWrappers!.isNotEmpty &&
            _consumePendingOtherTag('sub')) {
          renderInlines(node.children);
        } else {
          buffer.write('<sub>');
          renderInlines(node.children);
          buffer.write('</sub>');
        }
      case SuperscriptNode():
        if (_pendingWrappers != null &&
            _pendingWrappers!.isNotEmpty &&
            _consumePendingOtherTag('sup')) {
          renderInlines(node.children);
        } else {
          buffer.write('<sup>');
          renderInlines(node.children);
          buffer.write('</sup>');
        }
      case LinkNode():
        if (_pendingWrappers != null &&
            _pendingWrappers!.isNotEmpty &&
            _consumePendingLink(node)) {
          if (options.resolveHtml) {
            _renderInsideAnchorElement(node.children);
          } else {
            renderInlines(node.children);
          }
          return;
        }
        final bool blocked = _isLinkBlocked(node);
        final bool resolveHtml = options.resolveHtml;
        final String? anchorId = resolveHtml ? rawLinkAnchorId(node) : null;
        final String? anchorName = resolveHtml ? rawLinkAnchorName(node) : null;
        if (!_shouldEmitLinkElement(
          blocked: blocked,
          anchorId: anchorId,
          anchorName: anchorName,
        )) {
          renderInlines(node.children);
          return;
        }
        buffer.write('<a');
        if (resolveHtml) {
          if (anchorId != null && anchorId.isNotEmpty) {
            buffer.write(' id="');
            writeEscapedHtml(buffer, _prefixed(anchorId));
            buffer.write('"');
          }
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
        if (_pendingWrappers != null &&
            _pendingWrappers!.isNotEmpty &&
            _consumePendingWrapperKind(HtmlWrapperKind.kbd)) {
          renderInlines(node.children);
        } else {
          buffer.write('<kbd>');
          renderInlines(node.children);
          buffer.write('</kbd>');
        }
      case AbbrInlineNode():
        if (_pendingWrappers != null &&
            _pendingWrappers!.isNotEmpty &&
            _consumePendingAbbr(node)) {
          renderInlines(node.children);
        } else {
          buffer.write('<abbr title="');
          writeEscapedHtml(buffer, node.title);
          buffer.write('">');
          renderInlines(node.children);
          buffer.write('</abbr>');
        }
      case AnchorInlineNode():
        if (anchorIdOnTag(node)) {
          // The raw start tag after it writes the id.
          return;
        }
        if (options.resolveHtml) {
          if (_inAnchorElement || _openLinkWrapperCount > 0) {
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
        buffer.write('></picture>');
      case RawHtmlInlineNode():
        if (_enclosingWrappers != null &&
            _enclosingWrappers!.isNotEmpty &&
            _isSuppressedRawWrapperTag(node.html)) {
          return;
        }
        _writeRawHtml(
          _rebaseBakedIds ? _rebaseInlineIds(node.html) : node.html,
          allowLineTermination: false,
        );
    }
  }

  /// Resolves a child-index [path] rooted at [rootBlocks] through
  /// [childBlockListsOf], returning `null` if any step is out of range.
  static MarkdownBlockNode? _resolveBlockAtPath(
    List<MarkdownBlockNode> rootBlocks,
    List<int> path,
  ) {
    if (path.isEmpty) {
      return null;
    }
    final int firstIndex = path[0];
    if (firstIndex < 0 || firstIndex >= rootBlocks.length) {
      return null;
    }
    MarkdownBlockNode current = rootBlocks[firstIndex];
    for (int depth = 1; depth < path.length; depth++) {
      final int targetIndex = path[depth];
      if (targetIndex < 0) {
        return null;
      }
      int remaining = targetIndex;
      MarkdownBlockNode? next;
      for (final List<MarkdownBlockNode> list in childBlockListsOf(current)) {
        if (remaining < list.length) {
          next = list[remaining];
          break;
        }
        remaining -= list.length;
      }
      if (next == null) {
        return null;
      }
      current = next;
    }
    return current;
  }

  /// Maps a normalized-source offset [srcOffset] back to the first position in
  /// a block literal of length [literalLength] whose source offset (under
  /// [baseOffset] and [literalMap]) is at least [srcOffset].
  static int _sourceOffsetToLiteralPosition(
    int srcOffset,
    int baseOffset,
    Int32List? literalMap,
    int literalLength,
  ) {
    if (literalMap == null || literalMap.isEmpty) {
      final int rel = srcOffset - baseOffset;
      if (rel <= 0) {
        return 0;
      }
      return rel < literalLength ? rel : literalLength;
    }
    final int pairCount = literalMap.length >> 1;
    int lo = 0;
    int hi = pairCount;
    while (lo < hi) {
      final int mid = (lo + hi) >>> 1;
      final int seg = mid << 1;
      final int textStart = literalMap[seg];
      final int nextTextStart = seg + 2 < literalMap.length
          ? literalMap[seg + 2]
          : literalLength;
      final int segEnd = nextTextStart < literalLength
          ? nextTextStart
          : literalLength;
      final int code = literalMap[seg + 1];
      final int maxSrcStart;
      if (code >= 0) {
        final int segLen = segEnd - textStart;
        maxSrcStart = baseOffset + code + (segLen > 0 ? segLen - 1 : 0);
      } else {
        maxSrcStart = baseOffset + ((-1 - code) >> 1);
      }
      if (maxSrcStart >= srcOffset) {
        hi = mid;
      } else {
        lo = mid + 1;
      }
    }
    if (lo >= pairCount) {
      return literalLength;
    }
    final int seg = lo << 1;
    final int textStart = literalMap[seg];
    final int code = literalMap[seg + 1];
    final int segSrcStart = code >= 0
        ? baseOffset + code
        : baseOffset + ((-1 - code) >> 1);
    if (srcOffset <= segSrcStart) {
      return textStart < literalLength ? textStart : literalLength;
    }
    final int pos = textStart + (srcOffset - segSrcStart);
    return pos < literalLength ? pos : literalLength;
  }

  /// Returns the total byte length of the literal HTML slices in [block]
  /// outside the Markdown part ranges recorded in [parts].
  static int _htmlSliceLengthOf(
    HtmlBlockNode block,
    HtmlRunAttachment att,
    List<({SourceSpan span, List<int> path})> parts,
  ) {
    final int rawLen = block.literal.length;
    final int baseOffset = block.span.startOffset;
    final Int32List? literalMap = htmlBlockLiteralMapOf(block);
    final int delta = att.offsetDelta;
    int cursor = 0;
    int htmlBytes = 0;
    for (int i = 0; i < parts.length; i++) {
      final SourceSpan span = parts[i].span;
      int partStart = _sourceOffsetToLiteralPosition(
        span.startOffset + delta,
        baseOffset,
        literalMap,
        rawLen,
      );
      int partEnd = _sourceOffsetToLiteralPosition(
        span.endOffset + delta,
        baseOffset,
        literalMap,
        rawLen,
      );
      if (partStart < cursor) {
        partStart = cursor;
      }
      if (partEnd < partStart) {
        partEnd = partStart;
      }
      htmlBytes += partStart - cursor;
      cursor = partEnd;
    }
    if (cursor < rawLen) {
      htmlBytes += rawLen - cursor;
    }
    return htmlBytes;
  }

  void _writeGithubHtmlBlock(HtmlBlockNode block) {
    final HtmlRunAttachment? att = _runAttachment(block);
    final List<({SourceSpan span, List<int> path})>? parts = att?.partToPath;
    final ResolvedHtmlFragment? pre = rawPreResolvedHtmlFragment(block);
    final bool hasParts =
        parts != null &&
        parts.isNotEmpty &&
        pre != null &&
        pre.blocks.isNotEmpty;
    final int htmlBytes = hasParts
        ? _htmlSliceLengthOf(block, att!, parts)
        : block.literal.length;
    if (_forceEscapeHtml ||
        _rawHtmlBytesEmitted + htmlBytes > budgets.maxHtmlBytes) {
      _writeHtmlBlockSource(block, escapeHtml: true);
      return;
    }
    if (hasParts) {
      _writeHtmlBlockSource(block, escapeHtml: false);
      return;
    }
    final ListAncestry effectiveAncestry = _nestsLists
        ? _listAncestry
        : ListAncestry.none;
    final bool wrapsRootImages = pre?.wrapsRootImages ?? true;
    ResolvedHtmlFragment fragment;
    if (pre != null &&
        pre.tree != null &&
        (!_nestsLists || pre.inheritedListAncestry == effectiveAncestry)) {
      fragment = pre;
    } else if (block.literal.trim().isEmpty) {
      return;
    } else {
      fragment = parseHtmlBlockFragment(
        block.literal,
        parentBlockId: block.blockId,
        options: options,
        inheritedListAncestry: effectiveAncestry,
        wrapsRootImages: wrapsRootImages,
        controlFree: _controlFree,
      );
    }
    final HtmlTree tree =
        fragment.tree ??
        resolveHtmlTree(
          block.literal,
          options,
          controlFree: _controlFree,
          inheritedListAncestry: effectiveAncestry,
          wrapsRootImages: wrapsRootImages,
        );
    final String output = serializeResolvedHtml(
      tree,
      options: options,
      blocks: fragment.blocks,
      headingBindings: fragment.headingBindings,
      idPrefix: _idPrefix,
      linkFilter: _linkFilter,
      injectHeadingSlugIds: _slugIds,
      injectExplicitHeadingIds: _explicitIds,
      controlFree: _controlFree,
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

  /// Writes one raw HTML slice of [HtmlBlockNode.literal] as escaped text when
  /// [escapeHtml] holds or the slice exceeds `maxHtmlBytes`, otherwise via
  /// [_writeRawHtml], returning whether the written text ended with `'\n'`.
  bool _writeHtmlSourceSlice(
    String slice, {
    required bool escapeHtml,
    required bool allowLineTermination,
  }) {
    if (escapeHtml ||
        _rawHtmlBytesEmitted + slice.length > budgets.maxHtmlBytes) {
      writeEscapedHtml(buffer, slice);
      if (allowLineTermination && !slice.endsWith('\n')) {
        buffer.writeln();
        return true;
      }
      return slice.endsWith('\n');
    }
    _writeRawHtml(slice, allowLineTermination: allowLineTermination);
    return allowLineTermination || slice.endsWith('\n');
  }

  /// Writes [block] when exporting without HTML resolution or past
  /// `MarkdownBudgets.maxHtmlBytes`: slices `block.literal` around the
  /// Markdown part ranges in `partToPath` so HTML slices write or escape
  /// literal HTML bytes (charging only HTML bytes against
  /// [_rawHtmlBytesEmitted]) while embedded Markdown parts render through
  /// their `pre.blocks` paths as normal Markdown HTML.
  void _writeHtmlBlockSource(HtmlBlockNode block, {required bool escapeHtml}) {
    final HtmlRunAttachment? att = _runAttachment(block);
    final List<({SourceSpan span, List<int> path})>? parts = att?.partToPath;
    final ResolvedHtmlFragment? pre = rawPreResolvedHtmlFragment(block);
    if (parts != null &&
        parts.isNotEmpty &&
        pre != null &&
        pre.blocks.isNotEmpty) {
      final String raw = block.literal;
      final int baseOffset = block.span.startOffset;
      final Int32List? literalMap = htmlBlockLiteralMapOf(block);
      final int delta = att!.offsetDelta;
      final bool forceEscape = escapeHtml || _forceEscapeHtml;
      final bool prevEscape = _forceEscapeHtml;
      if (escapeHtml) {
        _forceEscapeHtml = true;
      }
      try {
        int cursor = 0;
        bool endedWithNewline = true;
        for (int i = 0; i < parts.length; i++) {
          if (_outputBudgetReached) {
            break;
          }
          final ({SourceSpan span, List<int> path}) entry = parts[i];
          int partStart = _sourceOffsetToLiteralPosition(
            entry.span.startOffset + delta,
            baseOffset,
            literalMap,
            raw.length,
          );
          int partEnd = _sourceOffsetToLiteralPosition(
            entry.span.endOffset + delta,
            baseOffset,
            literalMap,
            raw.length,
          );
          if (partStart < cursor) {
            partStart = cursor;
          }
          if (partEnd < partStart) {
            partEnd = partStart;
          }
          if (partStart > cursor) {
            final String slice = raw.substring(cursor, partStart);
            endedWithNewline = _writeHtmlSourceSlice(
              slice,
              escapeHtml: forceEscape,
              allowLineTermination: false,
            );
          }
          final MarkdownBlockNode? partBlock = _resolveBlockAtPath(
            pre.blocks,
            entry.path,
          );
          if (partBlock != null) {
            final int before = buffer.length;
            renderBlock(partBlock);
            // A block that writes ends its output with a line feed.
            if (buffer.length > before) {
              endedWithNewline = true;
            }
          }
          cursor = partEnd;
        }
        if (cursor < raw.length && !_outputBudgetReached) {
          final String tail = raw.substring(cursor);
          endedWithNewline = _writeHtmlSourceSlice(
            tail,
            escapeHtml: forceEscape,
            allowLineTermination: true,
          );
        } else if (!endedWithNewline) {
          // A block ends its output with a line feed, where the output
          // budget stopped it too.
          buffer.writeln();
        }
      } finally {
        _forceEscapeHtml = prevEscape;
      }
      return;
    }
    final String raw = block.literal;
    if (escapeHtml ||
        _forceEscapeHtml ||
        _rawHtmlBytesEmitted + raw.length > budgets.maxHtmlBytes) {
      writeEscapedHtml(buffer, raw);
      if (!raw.endsWith('\n')) {
        buffer.writeln();
      }
      return;
    }
    _writeRawHtml(raw, allowLineTermination: true);
  }

  void _writeRawHtml(String raw, {required bool allowLineTermination}) {
    if (_forceEscapeHtml ||
        _rawHtmlBytesEmitted + raw.length > budgets.maxHtmlBytes) {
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
