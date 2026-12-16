import 'package:meta/meta.dart';

import 'ast.dart';
import 'float_hosts.dart' show floatSideOf;
import 'options.dart';
import 'raw_inline_directive.dart';
import 'security.dart' show lowercasesAuthorIds;

/// Number of steps visited by [DrawnInline] and its lookahead in assert-enabled
/// builds.
@visibleForTesting
int debugDrawnInlineSteps = 0;

/// Whether UTF-16 [codeUnit] is collapsible inline white space under CSS Text 3
/// (`U+0020` space, `U+0009` tab, `U+000A` line feed, and `U+000D` carriage
/// return).
///
/// Form feed (`U+000C`), every other `Cc` control character, `U+00A0`
/// non-breaking space, and every other Unicode space stay ordinary text.
@pragma('vm:prefer-inline')
bool isCollapsibleInlineWhitespace(int codeUnit) =>
    codeUnit == 0x20 ||
    codeUnit == 0x09 ||
    codeUnit == 0x0A ||
    codeUnit == 0x0D;

/// Drawing class of one inline AST step.
enum InlineStepClass {
  /// Plain [TextNode] outside a preserve region.
  text,

  /// Raw `<code>` (or `<tt>` under `resolveHtml`) and text inside it or any
  /// descendant frame below it.
  preserveRegion,

  /// Non-empty [CodeSpanNode] whose literal is preserved verbatim.
  preserveAtom,

  /// Atomic inline box (non-floated `ImageNode`, non-floated
  /// `PictureInlineNode`, `MathInlineNode`, `FootnoteRefNode`, or
  /// [KbdInlineNode] below [maxVisualKbdDepth]) with its own formatting
  /// context.
  ownContextAtom,

  /// Inline container whose formatting-context white-space state threads in
  /// and out (`EmphasisNode`, `StrongNode`, `StrikethroughNode`,
  /// `HighlightNode`, `LinkNode`, `SubscriptNode`, `SuperscriptNode`,
  /// `AbbrInlineNode`, non-empty `AnchorInlineNode`, `KbdInlineNode` at or
  /// past [maxVisualKbdDepth], and recognised raw style or widget-pair tags).
  sharedContainer,

  /// Raw `<q>` pair, including one closed implicitly at its list end.
  quoteContainer,

  /// Explicit line break (`HardBreakNode`, `InlineBreakNode`, or
  /// `SoftBreakNode` when `softBreakAsHardBreak` is `true`).
  forcedBreak,

  /// [SoftBreakNode] when `softBreakAsHardBreak` is `false`.
  softBreak,

  /// Step that draws nothing and leaves white-space state unchanged (comments,
  /// processing instructions, declarations, CDATA, unrecognised or dropped raw
  /// tags, unmatched closing tags, empty `AnchorInlineNode`, raw `<a id>`, and
  /// empty `CodeSpanNode`).
  transparent,

  /// Out-of-flow floated media element ([ImageNode] or [PictureInlineNode]
  /// when `resolveHtml` is `true` and `floatSideOf(node.align) != null`).
  ///
  /// Leaves white-space state unchanged and never draws an inline line.
  outOfFlow,
}

/// How an [InlineStepClass] affects white-space collapsing in its formatting
/// context.
enum InlineWhitespaceEffect {
  /// Collapses runs of collapsible white space, trims at line start and before
  /// breaks or context end.
  collapse,

  /// Draws text verbatim and ends any outer collapsible space run when it
  /// holds a character.
  preserveRegion,

  /// Draws a preserved literal and ends any outer collapsible space run.
  preserveAtom,

  /// Trims leading and trailing collapsible white space inside its own context
  /// unless inside a preserve region, and acts as a non-space outside.
  ownContextAtom,

  /// Threads white-space state through both ways.
  shared,

  /// Threads white-space state through while drawing non-collapsible quote
  /// marks at its boundaries.
  quote,

  /// Ends the current line and suppresses trailing spaces before it.
  forcedBreak,

  /// Acts as one collapsible space, or as a forced break under
  /// `softBreakAsHardBreak`.
  softBreak,

  /// Leaves white-space state unchanged.
  none,
}

/// Whether an [InlineStepClass] causes its containing block to draw a line.
enum InlineLineDrawing {
  /// Always draws a line.
  always,

  /// Draws a line when the step emits at least one character.
  whenDrawsCharacter,

  /// Draws a line when its descendant content draws a line.
  whenContentDraws,

  /// Draws a line according to its active break class (`forcedBreak` under
  /// `softBreakAsHardBreak`, preserved space inside a preserve region,
  /// collapsible space otherwise).
  asSoftBreak,

  /// Never draws a line.
  never,
}

/// How a line may break around an [InlineStepClass].
enum InlineLineBreaking {
  /// Atomic inline box with break opportunities before and after, never inside.
  atomic,

  /// Out-of-flow floated media element that adds no line box and no break
  /// opportunity.
  outOfFlow,

  /// Inline run content that breaks only where the run's own text allows.
  inRun,
}

/// Kind of atomic inline or block range recorded in rendered text.
enum AtomKind {
  /// Non-atomic step.
  none,

  /// Keycap (`<kbd>`) below [maxVisualKbdDepth].
  kbd,

  /// Inline math formula ([MathInlineNode]).
  inlineMath,

  /// Non-floated inline image ([ImageNode]).
  image,

  /// Non-floated inline `<picture>` ([PictureInlineNode]).
  picture,

  /// Out-of-flow floated image or `<picture>`.
  floatedImage,

  /// Display math block ([MathBlockNode]).
  displayMath,

  /// Closed fenced or raw-HTML Mermaid diagram block.
  mermaidFence,

  /// Unclosed fenced Mermaid diagram block.
  unclosedMermaidFence,

  /// Quotation mark (`“` or `”`) emitted for a raw `<q>` element.
  quoteMark,
}

/// Returns the white-space collapsing rule for [step].
InlineWhitespaceEffect whitespaceEffectOf(InlineStepClass step) =>
    switch (step) {
      InlineStepClass.text => InlineWhitespaceEffect.collapse,
      InlineStepClass.preserveRegion => InlineWhitespaceEffect.preserveRegion,
      InlineStepClass.preserveAtom => InlineWhitespaceEffect.preserveAtom,
      InlineStepClass.ownContextAtom => InlineWhitespaceEffect.ownContextAtom,
      InlineStepClass.sharedContainer => InlineWhitespaceEffect.shared,
      InlineStepClass.quoteContainer => InlineWhitespaceEffect.quote,
      InlineStepClass.forcedBreak => InlineWhitespaceEffect.forcedBreak,
      InlineStepClass.softBreak => InlineWhitespaceEffect.softBreak,
      InlineStepClass.transparent => InlineWhitespaceEffect.none,
      InlineStepClass.outOfFlow => InlineWhitespaceEffect.none,
    };

/// Returns the line-drawing rule for [step].
InlineLineDrawing lineDrawingOf(InlineStepClass step) => switch (step) {
  InlineStepClass.text => InlineLineDrawing.whenDrawsCharacter,
  InlineStepClass.preserveRegion => InlineLineDrawing.whenDrawsCharacter,
  InlineStepClass.preserveAtom => InlineLineDrawing.always,
  InlineStepClass.ownContextAtom => InlineLineDrawing.always,
  InlineStepClass.sharedContainer => InlineLineDrawing.whenContentDraws,
  InlineStepClass.quoteContainer => InlineLineDrawing.always,
  InlineStepClass.forcedBreak => InlineLineDrawing.always,
  InlineStepClass.softBreak => InlineLineDrawing.asSoftBreak,
  InlineStepClass.transparent => InlineLineDrawing.never,
  InlineStepClass.outOfFlow => InlineLineDrawing.never,
};

/// Returns the line-breaking rule for [step] (and optional [node]).
///
/// [FootnoteRefNode] keeps [InlineStepClass.ownContextAtom] for white-space
/// and line-drawing rules while returning [InlineLineBreaking.inRun] so
/// footnote references wrap with their preceding word.
InlineLineBreaking lineBreakingOf(
  InlineStepClass step, [
  MarkdownInlineNode? node,
]) => switch (step) {
  InlineStepClass.ownContextAtom =>
    node is FootnoteRefNode
        ? InlineLineBreaking.inRun
        : InlineLineBreaking.atomic,
  InlineStepClass.outOfFlow => InlineLineBreaking.outOfFlow,
  InlineStepClass.text ||
  InlineStepClass.preserveRegion ||
  InlineStepClass.preserveAtom ||
  InlineStepClass.sharedContainer ||
  InlineStepClass.quoteContainer ||
  InlineStepClass.forcedBreak ||
  InlineStepClass.softBreak ||
  InlineStepClass.transparent => InlineLineBreaking.inRun,
};

/// Returns the [AtomKind] for [step] (and optional [node]).
///
/// [FootnoteRefNode] keeps [InlineStepClass.ownContextAtom] for white-space
/// and line-drawing rules while returning [AtomKind.none] because footnote
/// references sit in the inline run.
AtomKind atomKindOf(InlineStepClass step, [MarkdownInlineNode? node]) =>
    switch (step) {
      InlineStepClass.ownContextAtom => switch (node) {
        KbdInlineNode() => AtomKind.kbd,
        MathInlineNode() => AtomKind.inlineMath,
        ImageNode() => AtomKind.image,
        PictureInlineNode() => AtomKind.picture,
        _ => AtomKind.none,
      },
      InlineStepClass.outOfFlow => AtomKind.floatedImage,
      InlineStepClass.text ||
      InlineStepClass.preserveRegion ||
      InlineStepClass.preserveAtom ||
      InlineStepClass.sharedContainer ||
      InlineStepClass.quoteContainer ||
      InlineStepClass.forcedBreak ||
      InlineStepClass.softBreak ||
      InlineStepClass.transparent => AtomKind.none,
    };

/// Whether [node] is a Mermaid diagram block under [options].
///
/// Unfenced code blocks (including resolved `<pre>` HTML blocks) match only
/// exact lowercase `'mermaid'`. Fenced code blocks match exact lowercase
/// `'mermaid'` under GitHub presets (where [lowercasesAuthorIds] holds) and
/// match `'mermaid'` case-insensitively under other option sets.
bool isMermaidFence(CodeBlockNode node, {MarkdownOptions? options}) {
  final String? lang = node.language;
  if (lang == null) {
    return false;
  }
  if (!node.isFenced) {
    return lang == 'mermaid';
  }
  if (options != null && lowercasesAuthorIds(options)) {
    return lang == 'mermaid';
  }
  return lang.toLowerCase() == 'mermaid';
}

/// Classifies one inline AST [node] into its [InlineStepClass].
///
/// Accounts for [inPreserve], [resolveHtml], [softBreakAsHardBreak],
/// [kbdDepth] against [maxVisualKbdDepth], [inlineHtmlDepth] against
/// [maxInlineHtmlWidgetDepth], and whether a closing raw tag matches an open
/// tag in its sibling list ([isMatchedClose]).
InlineStepClass classify(
  MarkdownInlineNode node, {
  bool inPreserve = false,
  bool resolveHtml = false,
  bool softBreakAsHardBreak = false,
  int kbdDepth = 0,
  int inlineHtmlDepth = 0,
  bool isMatchedClose = true,
}) => switch (node) {
  TextNode() =>
    inPreserve ? InlineStepClass.preserveRegion : InlineStepClass.text,
  SoftBreakNode() =>
    softBreakAsHardBreak
        ? InlineStepClass.forcedBreak
        : InlineStepClass.softBreak,
  HardBreakNode() || InlineBreakNode() => InlineStepClass.forcedBreak,
  CodeSpanNode() =>
    node.literal.isEmpty
        ? InlineStepClass.transparent
        : InlineStepClass.preserveAtom,
  ImageNode(:final String? align) || PictureInlineNode(:final String? align) =>
    resolveHtml && floatSideOf(align) != null
        ? InlineStepClass.outOfFlow
        : InlineStepClass.ownContextAtom,
  MathInlineNode() || FootnoteRefNode() => InlineStepClass.ownContextAtom,
  KbdInlineNode() =>
    kbdDepth < maxVisualKbdDepth
        ? InlineStepClass.ownContextAtom
        : InlineStepClass.sharedContainer,
  EmphasisNode() ||
  StrongNode() ||
  StrikethroughNode() ||
  HighlightNode() ||
  SubscriptNode() ||
  SuperscriptNode() ||
  LinkNode() ||
  AbbrInlineNode() => InlineStepClass.sharedContainer,
  AnchorInlineNode() =>
    rawAnchorChildren(node).isEmpty
        ? InlineStepClass.transparent
        : InlineStepClass.sharedContainer,
  RawHtmlInlineNode() => _classifyRawDirective(
    parseRawInlineDirective(node.html, resolveHtml: resolveHtml).kind,
    inlineHtmlDepth: inlineHtmlDepth,
    isMatchedClose: isMatchedClose,
  ),
};

InlineStepClass _classifyRawDirective(
  RawInlineDirectiveKind kind, {
  required int inlineHtmlDepth,
  required bool isMatchedClose,
}) => switch (kind) {
  RawInlineDirectiveKind.openCode => InlineStepClass.preserveRegion,
  RawInlineDirectiveKind.closeCode =>
    isMatchedClose
        ? InlineStepClass.preserveRegion
        : InlineStepClass.transparent,
  RawInlineDirectiveKind.openQuote => InlineStepClass.quoteContainer,
  RawInlineDirectiveKind.closeQuote =>
    isMatchedClose
        ? InlineStepClass.quoteContainer
        : InlineStepClass.transparent,
  RawInlineDirectiveKind.openUnderline ||
  RawInlineDirectiveKind.openStrikethrough ||
  RawInlineDirectiveKind.openStrong ||
  RawInlineDirectiveKind.openEmphasis ||
  RawInlineDirectiveKind.openCite ||
  RawInlineDirectiveKind.openDfn ||
  RawInlineDirectiveKind.openSmall ||
  RawInlineDirectiveKind.openSamp ||
  RawInlineDirectiveKind.openVar ||
  RawInlineDirectiveKind.openHighlight => InlineStepClass.sharedContainer,
  RawInlineDirectiveKind.closeUnderline ||
  RawInlineDirectiveKind.closeStrikethrough ||
  RawInlineDirectiveKind.closeStrong ||
  RawInlineDirectiveKind.closeEmphasis ||
  RawInlineDirectiveKind.closeCite ||
  RawInlineDirectiveKind.closeDfn ||
  RawInlineDirectiveKind.closeSmall ||
  RawInlineDirectiveKind.closeSamp ||
  RawInlineDirectiveKind.closeVar ||
  RawInlineDirectiveKind.closeHighlight =>
    isMatchedClose
        ? InlineStepClass.sharedContainer
        : InlineStepClass.transparent,
  RawInlineDirectiveKind.openSubscript ||
  RawInlineDirectiveKind.openSuperscript ||
  RawInlineDirectiveKind.openAbbr =>
    inlineHtmlDepth < maxInlineHtmlWidgetDepth
        ? InlineStepClass.sharedContainer
        : InlineStepClass.transparent,
  RawInlineDirectiveKind.closeSubscript ||
  RawInlineDirectiveKind.closeSuperscript ||
  RawInlineDirectiveKind.closeAbbr =>
    isMatchedClose && inlineHtmlDepth < maxInlineHtmlWidgetDepth
        ? InlineStepClass.sharedContainer
        : InlineStepClass.transparent,
  RawInlineDirectiveKind.anchor ||
  RawInlineDirectiveKind.none => InlineStepClass.transparent,
};

enum _LookaheadResult { drawn, forcedBreak, contextEnd }

final class _DrawnFrame {
  _DrawnFrame({
    required this.nodes,
    required this.start,
    required this.end,
    required this.ownContext,
    required this.parentInPreserve,
    required this.inlineHtmlDepth,
    required this.kbdDepth,
    required Map<int, int>? widgetPairCloses,
  }) : _cursor = start - 1,
       _widgetPairCloses = widgetPairCloses;

  final List<MarkdownInlineNode> nodes;
  final int start;
  final int end;
  final bool ownContext;
  final bool parentInPreserve;
  final int inlineHtmlDepth;
  final int kbdDepth;

  int _cursor;
  bool drewContent = false;
  RawTagScope? _rawTags;
  Map<int, int>? _widgetPairCloses;
  int _openQuoteCount = 0;

  bool get inPreserve =>
      _rawTags?.inPreserve(parentInPreserve) ?? parentInPreserve;
}

/// Frame-stack inline walker that decides the drawn string of every
/// [TextNode], soft break, and forced break in document order.
///
/// Implements CSS Text 3 `white-space: normal` collapsing, inherited preserve
/// regions from raw `<code>` (and `<tt>` under [resolveHtml]), own-context
/// trimming for atomic boxes, phase-two space trimming before forced breaks or
/// formatting-context ends, and dangling forced-break suppression without
/// retroactive edits. Lookahead regions are disjoint, keeping the total walk
/// linear in the inline subtree.
///
/// Inside raw `<code>` (or `<tt>` under [resolveHtml]), a [SoftBreakNode]
/// draws `' '` unless [softBreakAsHardBreak] turns it into `'\n'`. This is an
/// intentional difference from GitHub's file view, which keeps the line feed
/// under `white-space: break-spaces`.
///
/// Inside raw `<code>` (or `<tt>` under [resolveHtml]), `<br>`
/// ([InlineBreakNode]) draws `'\n'`. This is an intentional difference from
/// GitHub's file view, which hides `<br>` inside `<code>` and `<tt>` with
/// `display: none`.
final class DrawnInline {
  /// Creates a [DrawnInline] walker under [resolveHtml] and
  /// [softBreakAsHardBreak].
  DrawnInline({this.resolveHtml = false, this.softBreakAsHardBreak = false});

  /// Whether raw tags are read under `MarkdownOptions.resolveHtml`.
  final bool resolveHtml;

  /// Whether [SoftBreakNode] acts as a forced line break.
  final bool softBreakAsHardBreak;

  final List<_DrawnFrame> _frames = <_DrawnFrame>[];
  bool _atLineStart = true;
  bool _afterCollapsibleSpace = false;
  _LookaheadResult? _tailResult;

  /// Drops every frame and returns the walker to the state of a new one, so
  /// one walker serves one inline list after another.
  void reset() {
    _frames.clear();
    _atLineStart = true;
    _afterCollapsibleSpace = false;
    _tailResult = null;
  }

  /// Whether the active frame is inside a preserve region (its own open raw
  /// `<code>`/`<tt>` or an ancestor frame's).
  bool get inPreserve => _frames.isNotEmpty && _frames.last.inPreserve;

  /// Whether the active frame has drawn any visible content or emitted a line
  /// break.
  ///
  /// A dangling forced break that [forcedBreak] suppresses (because nothing
  /// draws after it in its formatting context) draws no line feed and leaves
  /// `drewContent` `false`, unlike [inlinesDrawLine], which answers whether a
  /// line box exists.
  bool get drewContent => _frames.isNotEmpty && _frames.last.drewContent;

  /// Whether the active frame has any raw style, quote, or code tag still open.
  bool get hasOpenRawTags =>
      _frames.isNotEmpty && (_frames.last._rawTags?.hasOpenTags ?? false);

  /// Pushes a sibling-list frame covering `[start, end)` of [nodes].
  ///
  /// When [ownContext] is `true`, the frame starts a fresh formatting context
  /// for white-space collapsing while still inheriting [inPreserve] from its
  /// parent frame. [parentIndex] records the container's index in the active
  /// parent frame so lookahead climbs past it deterministically; `null` is
  /// allowed only at the root (when no frame is active) or when [nodes] is the
  /// active frame's own list (a same-list sub-range such as a raw widget pair,
  /// which advances the parent cursor to [end]).
  void enterList(
    List<MarkdownInlineNode> nodes,
    int start,
    int end, {
    required int? parentIndex,
    bool ownContext = false,
    int inlineHtmlDepth = 0,
    int kbdDepth = 0,
  }) {
    assert(() {
      debugDrawnInlineSteps++;
      return true;
    }());
    final bool hasParent = _frames.isNotEmpty;
    bool parentInPreserve = false;
    Map<int, int>? sharedCloses;
    if (hasParent) {
      final _DrawnFrame parent = _frames.last;
      parentInPreserve = parent.inPreserve;
      final bool sameList = identical(nodes, parent.nodes);
      assert(
        parentIndex != null || sameList,
        'enterList requires a non-null parentIndex when entering a child list.',
      );
      if (parentIndex != null) {
        parent._cursor = parentIndex;
      } else if (sameList) {
        parent._cursor = end;
      } else {
        parent._cursor = parent.end;
      }
      if (sameList && start >= parent.start && end <= parent.end) {
        sharedCloses = parent._widgetPairCloses;
      }
    }
    _frames.add(
      _DrawnFrame(
        nodes: nodes,
        start: start,
        end: end,
        ownContext: ownContext,
        parentInPreserve: parentInPreserve,
        inlineHtmlDepth: inlineHtmlDepth,
        kbdDepth: kbdDepth,
        widgetPairCloses: sharedCloses,
      ),
    );
    if (!hasParent || ownContext) {
      _atLineStart = true;
      _afterCollapsibleSpace = false;
      _tailResult = null;
    }
  }

  /// Pops the active frame and returns whether that frame drew content.
  ///
  /// An `ownContext` frame with a parent marks non-space content drawn in the
  /// parent formatting context; a shared container threads white-space state
  /// back to the parent and propagates `drewContent` only when it drew. A
  /// dangling forced break that [forcedBreak] suppresses draws no line feed and
  /// leaves `drewContent` `false`, unlike [inlinesDrawLine], which answers
  /// whether a line box exists.
  bool exitList() {
    final _DrawnFrame popped = _frames.removeLast();
    final bool drew = popped.drewContent;
    if (_frames.isEmpty) {
      return drew;
    }
    if (popped.ownContext) {
      _atLineStart = false;
      _afterCollapsibleSpace = false;
      _tailResult = null;
      _frames.last.drewContent = true;
    } else if (drew) {
      _frames.last.drewContent = true;
    }
    return drew;
  }

  /// Reads the raw inline directive of [rawHtml] under [resolveHtml].
  RawInlineDirective readRawTag(String rawHtml) =>
      parseRawInlineDirective(rawHtml, resolveHtml: resolveHtml);

  /// Pushes [directive] onto the active frame's [RawTagScope] when it opens a
  /// style, quote, or code tag, and returns the opened tag or `null`.
  ///
  /// Opening `<q>` draws its opening mark and marks non-space content drawn.
  RawOpenTag? pushRawTag(RawInlineDirective directive) {
    final _DrawnFrame frame = _frames.last;
    final RawTagScope scope = frame._rawTags ??= RawTagScope(
      resolveHtml: resolveHtml,
    );
    final RawOpenTag? opened = scope.push(directive);
    if (opened != null && opened.kind == RawInlineDirectiveKind.openQuote) {
      frame._openQuoteCount++;
      _markNonSpaceDrawn();
    }
    return opened;
  }

  /// Pops the most recent open tag matching [closeKind] from the active
  /// frame's [RawTagScope], returning the closed tag or `null`.
  ///
  /// Closing a matched `<q>` draws its closing mark and marks non-space
  /// content drawn.
  RawOpenTag? popRawTag(RawInlineDirectiveKind closeKind) {
    final _DrawnFrame frame = _frames.last;
    final RawTagScope? scope = frame._rawTags;
    if (scope == null) {
      return null;
    }
    final RawOpenTag? closed = scope.pop(closeKind);
    if (closed != null && closed.kind == RawInlineDirectiveKind.openQuote) {
      frame._openQuoteCount--;
      _markNonSpaceDrawn();
    }
    return closed;
  }

  /// Closes every tag still open in the active frame's [RawTagScope] (latest
  /// opened first) and returns them.
  ///
  /// If any implicitly closed tag is `<q>`, non-space content is marked drawn.
  List<RawOpenTag> closeOpenRawTags() {
    final _DrawnFrame frame = _frames.last;
    final RawTagScope? scope = frame._rawTags;
    if (scope == null || !scope.hasOpenTags) {
      return const <RawOpenTag>[];
    }
    final bool hadQuote = frame._openQuoteCount > 0;
    frame._openQuoteCount = 0;
    final List<RawOpenTag> closed = scope.closeAll();
    if (hadQuote) {
      _markNonSpaceDrawn();
    }
    return closed;
  }

  /// Returns the closing index for a raw `<sub>`, `<sup>`, or `<abbr>` open
  /// tag at [index] within the active frame, or `null` when unmatched or at or
  /// past [maxInlineHtmlWidgetDepth].
  int? widgetPairCloseAt(int index) {
    final _DrawnFrame frame = _frames.last;
    if (frame.inlineHtmlDepth >= maxInlineHtmlWidgetDepth) {
      return null;
    }
    final Map<int, int> closes = frame._widgetPairCloses ??=
        rawWidgetPairCloses(
          frame.nodes,
          frame.start,
          frame.end,
          resolveHtml: resolveHtml,
        );
    final int? closeIndex = closes[index];
    return closeIndex != null && closeIndex < frame.end ? closeIndex : null;
  }

  /// Returns the drawn text of the [TextNode] at [index] in [nodes].
  ///
  /// Inside a preserve region, returns `node.text` untouched (marking
  /// non-space content drawn when non-empty). Outside a preserve region,
  /// returns `node.text` itself with zero allocation whenever no code unit
  /// needs dropping or replacing.
  String text(List<MarkdownInlineNode> nodes, int index) {
    assert(() {
      debugDrawnInlineSteps++;
      return true;
    }());
    final _DrawnFrame frame = _frames.last;
    frame._cursor = index;
    final TextNode node = nodes[index] as TextNode;
    final String raw = node.text;
    final int len = raw.length;
    if (len == 0) {
      return raw;
    }
    if (whitespaceEffectOf(classify(node, inPreserve: frame.inPreserve)) ==
        InlineWhitespaceEffect.preserveRegion) {
      _markNonSpaceDrawn();
      return raw;
    }

    // Fast path: scan once to check whether raw can be returned unchanged.
    bool inSpace = _atLineStart || _afterCollapsibleSpace;
    bool needsRewrite = false;
    for (int i = 0; i < len; i++) {
      final int cu = raw.codeUnitAt(i);
      if (cu <= 0x20 && isCollapsibleInlineWhitespace(cu)) {
        if (inSpace || cu != 0x20) {
          needsRewrite = true;
          break;
        }
        inSpace = true;
      } else {
        inSpace = false;
      }
    }

    if (!needsRewrite) {
      if (!inSpace) {
        _markNonSpaceDrawn();
        return raw;
      }
      final _LookaheadResult next = _lookaheadAfter(index + 1);
      if (next == _LookaheadResult.drawn) {
        _atLineStart = false;
        _afterCollapsibleSpace = true;
        _tailResult = null;
        frame.drewContent = true;
        return raw;
      }
      if (len == 1) {
        _tailResult = next;
        return '';
      }
      _atLineStart = false;
      _afterCollapsibleSpace = false;
      frame.drewContent = true;
      _tailResult = next;
      return raw.substring(0, len - 1);
    }

    // Collapse collapsible runs to a single space, dropping leading runs at
    // line start or after a drawn collapsible space.
    StringBuffer? out;
    bool dropSpace = _atLineStart || _afterCollapsibleSpace;
    bool endsWithCollapsibleSpace = false;
    int copyStart = 0;
    for (int i = 0; i < len; i++) {
      final int cu = raw.codeUnitAt(i);
      if (cu <= 0x20 && isCollapsibleInlineWhitespace(cu)) {
        if (dropSpace) {
          if (i > copyStart) {
            (out ??= StringBuffer()).write(raw.substring(copyStart, i));
          }
          copyStart = i + 1;
        } else {
          if (cu != 0x20) {
            final StringBuffer buf = out ??= StringBuffer();
            if (i > copyStart) {
              buf.write(raw.substring(copyStart, i));
            }
            buf.writeCharCode(0x20);
            copyStart = i + 1;
          }
          dropSpace = true;
          endsWithCollapsibleSpace = true;
        }
      } else {
        dropSpace = false;
        endsWithCollapsibleSpace = false;
      }
    }

    final String collapsed;
    if (out == null) {
      collapsed = copyStart >= len ? '' : raw.substring(copyStart, len);
    } else {
      if (copyStart < len) {
        out.write(raw.substring(copyStart, len));
      }
      collapsed = out.toString();
    }

    if (collapsed.isEmpty) {
      return '';
    }
    if (!endsWithCollapsibleSpace) {
      _markNonSpaceDrawn();
      return collapsed;
    }
    final _LookaheadResult next = _lookaheadAfter(index + 1);
    if (next == _LookaheadResult.drawn) {
      _atLineStart = false;
      _afterCollapsibleSpace = true;
      _tailResult = null;
      frame.drewContent = true;
      return collapsed;
    }
    if (collapsed.length == 1) {
      _tailResult = next;
      return '';
    }
    _atLineStart = false;
    _afterCollapsibleSpace = false;
    frame.drewContent = true;
    _tailResult = next;
    return collapsed.substring(0, collapsed.length - 1);
  }

  /// Returns the drawn string (`' '`, `'\n'`, or `''`) of the [SoftBreakNode]
  /// at [index] in [nodes].
  String softBreak(List<MarkdownInlineNode> nodes, int index) {
    final _DrawnFrame frame = _frames.last;
    final InlineWhitespaceEffect effect = whitespaceEffectOf(
      classify(
        nodes[index],
        inPreserve: frame.inPreserve,
        softBreakAsHardBreak: softBreakAsHardBreak,
      ),
    );
    if (effect == InlineWhitespaceEffect.forcedBreak) {
      return forcedBreak(nodes, index) ? '\n' : '';
    }
    assert(() {
      debugDrawnInlineSteps++;
      return true;
    }());
    frame._cursor = index;
    if (frame.inPreserve) {
      _markNonSpaceDrawn();
      return ' ';
    }
    if (_atLineStart || _afterCollapsibleSpace) {
      return '';
    }
    final _LookaheadResult next = _lookaheadAfter(index + 1);
    if (next == _LookaheadResult.drawn) {
      _atLineStart = false;
      _afterCollapsibleSpace = true;
      _tailResult = null;
      frame.drewContent = true;
      return ' ';
    }
    _tailResult = next;
    return '';
  }

  /// Returns whether the forced break at [index] in [nodes] draws a line feed.
  ///
  /// Returns `true` and resets state to line start when drawn content or
  /// another forced break follows before the formatting-context end; returns
  /// `false` when only transparent steps and collapsible white space follow.
  bool forcedBreak(List<MarkdownInlineNode> nodes, int index) {
    assert(() {
      debugDrawnInlineSteps++;
      return true;
    }());
    final _DrawnFrame frame = _frames.last;
    frame._cursor = index;
    _tailResult = null;
    final _LookaheadResult next = _nextDrawn(index + 1);
    if (next == _LookaheadResult.contextEnd) {
      _tailResult = _LookaheadResult.contextEnd;
      return false;
    }
    _atLineStart = true;
    _afterCollapsibleSpace = false;
    frame.drewContent = true;
    return true;
  }

  /// Records a non-container atom (`CodeSpanNode`, non-floated `ImageNode`,
  /// non-floated `PictureInlineNode`, `MathInlineNode`, or `FootnoteRefNode`).
  ///
  /// Passing `nonEmpty: false` (for an empty `CodeSpanNode('')`) leaves the
  /// walker's state unchanged.
  void atom({bool nonEmpty = true}) {
    assert(() {
      debugDrawnInlineSteps++;
      return true;
    }());
    if (nonEmpty) {
      _markNonSpaceDrawn();
    }
  }

  /// Records a media element (`ImageNode` or `PictureInlineNode`).
  ///
  /// When [resolveHtml] is `true` and `floatSideOf(align)` is non-null, the
  /// element is out of flow and leaves white-space and line-drawing state
  /// unchanged; otherwise delegates to [atom].
  void mediaAtom(String? align) {
    if (resolveHtml && floatSideOf(align) != null) {
      assert(() {
        debugDrawnInlineSteps++;
        return true;
      }());
      return;
    }
    atom();
  }

  void _markNonSpaceDrawn() {
    _atLineStart = false;
    _afterCollapsibleSpace = false;
    _tailResult = null;
    if (_frames.isNotEmpty) {
      _frames.last.drewContent = true;
    }
  }

  _LookaheadResult _lookaheadAfter(int nextIndex) {
    final _LookaheadResult? cached = _tailResult;
    if (cached != null) {
      return cached;
    }
    return _nextDrawn(nextIndex);
  }

  _LookaheadResult _nextDrawn(int startIndex) {
    int frameIdx = _frames.length - 1;
    int scanFrom = startIndex;
    while (frameIdx >= 0) {
      final _DrawnFrame frame = _frames[frameIdx];
      final _LookaheadResult result = _scanNextDrawn(
        frame.nodes,
        scanFrom,
        frame.end,
        resolveHtml: resolveHtml,
        softBreakAsHardBreak: softBreakAsHardBreak,
        inPreserve: frame.parentInPreserve,
        inlineHtmlDepth: frame.inlineHtmlDepth,
        kbdDepth: frame.kbdDepth,
        openQuotes: frame._openQuoteCount,
        openPreserve: (frame._rawTags?.opensPreserve ?? false) ? 1 : 0,
        frame: frame,
      );
      if (result != _LookaheadResult.contextEnd) {
        return result;
      }
      if (frame.ownContext || frameIdx == 0) {
        return _LookaheadResult.contextEnd;
      }
      frameIdx--;
      scanFrom = _frames[frameIdx]._cursor + 1;
    }
    return _LookaheadResult.contextEnd;
  }
}

List<MarkdownInlineNode>? _rawContainerChildren(MarkdownInlineNode node) =>
    switch (node) {
      EmphasisNode() => rawEmphasisChildren(node),
      StrongNode() => rawStrongChildren(node),
      StrikethroughNode() => rawStrikethroughChildren(node),
      HighlightNode() => rawHighlightChildren(node),
      SubscriptNode() => rawSubscriptChildren(node),
      SuperscriptNode() => rawSuperscriptChildren(node),
      LinkNode() => rawLinkChildren(node),
      KbdInlineNode() => rawKbdChildren(node),
      AbbrInlineNode() => rawAbbrChildren(node),
      AnchorInlineNode() => rawAnchorChildren(node),
      TextNode() ||
      SoftBreakNode() ||
      HardBreakNode() ||
      InlineBreakNode() ||
      CodeSpanNode() ||
      ImageNode() ||
      PictureInlineNode() ||
      MathInlineNode() ||
      FootnoteRefNode() ||
      RawHtmlInlineNode() => null,
    };

bool _hasNonCollapsibleChar(String text) {
  final int len = text.length;
  for (int i = 0; i < len; i++) {
    final int cu = text.codeUnitAt(i);
    if (cu > 0x20 || !isCollapsibleInlineWhitespace(cu)) {
      return true;
    }
  }
  return false;
}

final class _StepScan {
  _StepScan({
    required this.resolveHtml,
    required this.softBreakAsHardBreak,
    required this.stopAtFirst,
  });

  final bool resolveHtml;
  final bool softBreakAsHardBreak;
  final bool stopAtFirst;

  bool lastWasBreak = false;
  _LookaheadResult? stopped;

  bool emitDrawn() {
    lastWasBreak = false;
    if (stopAtFirst) {
      stopped = _LookaheadResult.drawn;
      return true;
    }
    return false;
  }

  bool emitBreak() {
    lastWasBreak = true;
    if (stopAtFirst) {
      stopped = _LookaheadResult.forcedBreak;
      return true;
    }
    return false;
  }
}

void _scanSteps(
  _StepScan scan,
  List<MarkdownInlineNode> nodes,
  int start,
  int end, {
  required bool inPreserve,
  required int inlineHtmlDepth,
  required int kbdDepth,
  required int openQuotes,
  required int openPreserve,
  _DrawnFrame? frame,
  Map<int, int>? pairCloses,
  int pairStart = 0,
  int pairEnd = -1,
}) {
  int quotes = openQuotes;
  int preserve = openPreserve;
  Map<int, int>? closes = frame != null ? frame._widgetPairCloses : pairCloses;
  final int rangeStart = frame != null ? frame.start : pairStart;
  final int rangeEnd = frame != null
      ? frame.end
      : (pairEnd < 0 ? end : pairEnd);

  for (int i = start; i < end; i++) {
    assert(() {
      debugDrawnInlineSteps++;
      return true;
    }());
    final bool curPreserve = inPreserve || preserve > 0;
    final MarkdownInlineNode node = nodes[i];
    final InlineStepClass stepClass;
    RawInlineDirectiveKind? rawKind;

    if (node is RawHtmlInlineNode) {
      final RawInlineDirectiveKind kind = parseRawInlineDirective(
        node.html,
        resolveHtml: scan.resolveHtml,
      ).kind;
      rawKind = kind;
      final bool isMatchedClose = switch (kind) {
        RawInlineDirectiveKind.closeQuote => quotes > 0,
        RawInlineDirectiveKind.closeCode => preserve > 0,
        _ => true,
      };
      stepClass = _classifyRawDirective(
        kind,
        inlineHtmlDepth: inlineHtmlDepth,
        isMatchedClose: isMatchedClose,
      );
      if (kind == RawInlineDirectiveKind.openCode) {
        preserve++;
      } else if (kind == RawInlineDirectiveKind.closeCode) {
        if (preserve > 0) {
          preserve--;
        }
      } else if (kind == RawInlineDirectiveKind.openQuote) {
        quotes++;
      } else if (kind == RawInlineDirectiveKind.closeQuote) {
        if (quotes > 0) {
          quotes--;
        }
      }
    } else {
      stepClass = classify(
        node,
        inPreserve: curPreserve,
        resolveHtml: scan.resolveHtml,
        softBreakAsHardBreak: scan.softBreakAsHardBreak,
        kbdDepth: kbdDepth,
        inlineHtmlDepth: inlineHtmlDepth,
      );
    }

    switch (lineDrawingOf(stepClass)) {
      case InlineLineDrawing.always:
        if (stepClass == InlineStepClass.forcedBreak) {
          if (scan.emitBreak()) {
            return;
          }
        } else {
          if (scan.emitDrawn()) {
            return;
          }
        }
      case InlineLineDrawing.whenDrawsCharacter:
        if (node is TextNode) {
          final bool draws = stepClass == InlineStepClass.preserveRegion
              ? node.text.isNotEmpty
              : _hasNonCollapsibleChar(node.text);
          if (draws && scan.emitDrawn()) {
            return;
          }
        }
      case InlineLineDrawing.whenContentDraws:
        if (rawKind != null) {
          if (rawKind == RawInlineDirectiveKind.openSubscript ||
              rawKind == RawInlineDirectiveKind.openSuperscript ||
              rawKind == RawInlineDirectiveKind.openAbbr) {
            closes ??= rawWidgetPairCloses(
              nodes,
              rangeStart,
              rangeEnd,
              resolveHtml: scan.resolveHtml,
            );
            if (frame != null) {
              frame._widgetPairCloses = closes;
            }
            final int? closeIndex = closes[i];
            if (closeIndex != null && closeIndex < end) {
              if (i + 1 < closeIndex) {
                _scanSteps(
                  scan,
                  nodes,
                  i + 1,
                  closeIndex,
                  inPreserve: curPreserve,
                  inlineHtmlDepth: inlineHtmlDepth + 1,
                  kbdDepth: kbdDepth,
                  openQuotes: 0,
                  openPreserve: 0,
                  pairCloses: closes,
                  pairStart: rangeStart,
                  pairEnd: rangeEnd,
                );
                if (scan.stopped != null) {
                  return;
                }
              }
              i = closeIndex;
            }
          }
        } else {
          final List<MarkdownInlineNode>? children = _rawContainerChildren(
            node,
          );
          if (children != null && children.isNotEmpty) {
            final int nextKbdDepth = node is KbdInlineNode
                ? kbdDepth + 1
                : kbdDepth;
            final int nextInlineHtmlDepth =
                (node is SubscriptNode ||
                    node is SuperscriptNode ||
                    node is AbbrInlineNode)
                ? (inlineHtmlDepth < maxInlineHtmlWidgetDepth
                      ? inlineHtmlDepth + 1
                      : inlineHtmlDepth)
                : inlineHtmlDepth;
            _scanSteps(
              scan,
              children,
              0,
              children.length,
              inPreserve: curPreserve,
              inlineHtmlDepth: nextInlineHtmlDepth,
              kbdDepth: nextKbdDepth,
              openQuotes: 0,
              openPreserve: 0,
            );
            if (scan.stopped != null) {
              return;
            }
          }
        }
      case InlineLineDrawing.asSoftBreak:
        if (curPreserve && scan.emitDrawn()) {
          return;
        }
      case InlineLineDrawing.never:
        break;
    }
  }
  if (quotes > 0) {
    scan.emitDrawn();
  }
}

_LookaheadResult _scanNextDrawn(
  List<MarkdownInlineNode> nodes,
  int start,
  int end, {
  required bool resolveHtml,
  required bool softBreakAsHardBreak,
  required bool inPreserve,
  required int inlineHtmlDepth,
  required int kbdDepth,
  required int openQuotes,
  required int openPreserve,
  _DrawnFrame? frame,
}) {
  final _StepScan scan = _StepScan(
    resolveHtml: resolveHtml,
    softBreakAsHardBreak: softBreakAsHardBreak,
    stopAtFirst: true,
  );
  _scanSteps(
    scan,
    nodes,
    start,
    end,
    inPreserve: inPreserve,
    inlineHtmlDepth: inlineHtmlDepth,
    kbdDepth: kbdDepth,
    openQuotes: openQuotes,
    openPreserve: openPreserve,
    frame: frame,
  );
  return scan.stopped ?? _LookaheadResult.contextEnd;
}

/// Whether [nodes] draws at least one line box under [resolveHtml] and
/// [softBreakAsHardBreak].
///
/// Stops at the first step that draws a line (`forcedBreak`, `quoteContainer`,
/// `ownContextAtom`, non-empty `CodeSpanNode`, non-empty preserved `TextNode`,
/// or a non-collapsible character in a `TextNode`) and returns `false` when
/// only transparent steps and collapsible white space appear.
bool inlinesDrawLine(
  List<MarkdownInlineNode> nodes, {
  bool resolveHtml = false,
  bool softBreakAsHardBreak = false,
}) {
  if (nodes.isEmpty) {
    return false;
  }
  return _scanNextDrawn(
        nodes,
        0,
        nodes.length,
        resolveHtml: resolveHtml,
        softBreakAsHardBreak: softBreakAsHardBreak,
        inPreserve: false,
        inlineHtmlDepth: 0,
        kbdDepth: 0,
        openQuotes: 0,
        openPreserve: 0,
      ) !=
      _LookaheadResult.contextEnd;
}

/// Constant-time gate checking only the first step of [nodes] (and at most its
/// first code unit).
///
/// Returns `true` only when the first node unconditionally draws a line under
/// every option set; `false` does not imply [inlinesDrawLine] is `false`.
bool firstStepDraws(List<MarkdownInlineNode> nodes) {
  if (nodes.isEmpty) {
    return false;
  }
  final MarkdownInlineNode first = nodes[0];
  return switch (first) {
    TextNode() =>
      first.text.isNotEmpty &&
          !isCollapsibleInlineWhitespace(first.text.codeUnitAt(0)),
    CodeSpanNode() => first.literal.isNotEmpty,
    ImageNode(:final String? align) ||
    PictureInlineNode(:final String? align) => floatSideOf(align) == null,
    MathInlineNode() ||
    FootnoteRefNode() ||
    KbdInlineNode() ||
    HardBreakNode() ||
    InlineBreakNode() => true,
    SoftBreakNode() ||
    EmphasisNode() ||
    StrongNode() ||
    StrikethroughNode() ||
    HighlightNode() ||
    SubscriptNode() ||
    SuperscriptNode() ||
    LinkNode() ||
    AbbrInlineNode() ||
    AnchorInlineNode() ||
    RawHtmlInlineNode() => false,
  };
}

/// Whether the block formatting context of [nodes] ends in a dangling forced
/// break (a forced break followed only by transparent steps and collapsible
/// white space to the end of [nodes]).
bool blockEndOf(
  List<MarkdownInlineNode> nodes, {
  bool resolveHtml = false,
  bool softBreakAsHardBreak = false,
}) {
  if (nodes.isEmpty) {
    return false;
  }
  final _StepScan scan = _StepScan(
    resolveHtml: resolveHtml,
    softBreakAsHardBreak: softBreakAsHardBreak,
    stopAtFirst: false,
  );
  _scanSteps(
    scan,
    nodes,
    0,
    nodes.length,
    inPreserve: false,
    inlineHtmlDepth: 0,
    kbdDepth: 0,
    openQuotes: 0,
    openPreserve: 0,
  );
  return scan.lastWasBreak;
}
