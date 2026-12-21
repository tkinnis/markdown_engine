/// The meaning of the HTML `dir` and `align` attribute values: one reading
/// of each, shared by every converter path that maps an element to a node,
/// the inline direction scopes a paragraph's tags open, and each block's
/// direction role as GitHub's file view gives it.
library;

import 'package:meta/meta.dart';

import 'ast.dart';
import 'drawn_inline.dart' show isMermaidFence;
import 'github_languages.dart' show githubHighlightsFence;
import 'html_block_parser.dart'
    show
        HtmlAttribute,
        HtmlTagCursor,
        HtmlTagRead,
        HtmlTokenProfile,
        htmlTokenProfileFor,
        opensEmptyElement,
        readHtmlTag;
import 'html_parse_form.dart' show markdownBlockElementTagOf;
import 'options.dart';
import 'security.dart' show falseModeScopeTags;

/// The direction an HTML element's `dir` attribute gives it.
///
/// [none] stands for an element with no `dir`, or with a value that is not a
/// direction keyword. [index] is the two-bit code a packed node field stores,
/// so [none] is `0` and a node that carries no direction stores no bits.
enum HtmlDirection {
  /// No valid `dir`: the element takes its direction from its parent.
  none,

  /// `dir="ltr"`.
  ltr,

  /// `dir="rtl"`.
  rtl,

  /// `dir="auto"`: the element's first strong character decides.
  auto,
}

/// The [HtmlDirection] whose two-bit code is the low two bits of [code].
@pragma('vm:prefer-inline')
HtmlDirection htmlDirectionOfCode(int code) => HtmlDirection.values[code & 3];

/// Reads an HTML `dir` attribute value.
///
/// `ltr`, `rtl` and `auto` match in any ASCII case and with nothing around
/// them; every other value, including one with surrounding white space,
/// gives [HtmlDirection.none].
HtmlDirection parseHtmlDirValue(String raw) {
  switch (raw.length) {
    case 3:
      if (_asciiLowerEquals(raw, 'ltr')) {
        return HtmlDirection.ltr;
      }
      if (_asciiLowerEquals(raw, 'rtl')) {
        return HtmlDirection.rtl;
      }
      return HtmlDirection.none;
    case 4:
      return _asciiLowerEquals(raw, 'auto')
          ? HtmlDirection.auto
          : HtmlDirection.none;
    default:
      return HtmlDirection.none;
  }
}

/// The direction the first `dir` attribute of the start tag whose `<` is at
/// [offset] of [html] gives ([parseHtmlDirValue]), read in place by a tag
/// cursor under [profile]: none when the tag has no valid `dir`, or when no
/// start tag is there. [controlFree] says the source holds no control site,
/// as [HtmlTagCursor.controlFree] reads it.
HtmlDirection htmlStartTagDirection(
  String html,
  int offset,
  HtmlTokenProfile profile, {
  required bool controlFree,
}) {
  final HtmlTagCursor tag = HtmlTagCursor(profile)..controlFree = controlFree;
  if (!tag.start(html, offset) || tag.isEnd) {
    return HtmlDirection.none;
  }
  while (tag.moveNextAttribute()) {
    if (tag.attributeNameIs('dir')) {
      return parseHtmlDirValue(tag.attributeValue);
    }
  }
  return HtmlDirection.none;
}

/// Reads an HTML `align` attribute value, or a CSS `text-align` value.
///
/// The value is trimmed and lowercased; `center` gives
/// [TableAlignment.center], `right` and `end` give [TableAlignment.right],
/// `left` and `start` give [TableAlignment.left], and every other value gives
/// `null`.
TableAlignment? parseHtmlAlignValue(String raw) {
  switch (raw.trim().toLowerCase()) {
    case 'center':
      return TableAlignment.center;
    case 'right':
    case 'end':
      return TableAlignment.right;
    case 'left':
    case 'start':
      return TableAlignment.left;
    default:
      return null;
  }
}

/// Whether [raw] equals the lowercase ASCII keyword [lower] when its ASCII
/// capitals are lowered; [raw] has [lower]'s length.
bool _asciiLowerEquals(String raw, String lower) {
  for (int i = 0; i < lower.length; i++) {
    int c = raw.codeUnitAt(i);
    if (c >= 0x41 && c <= 0x5A) {
      c += 0x20;
    }
    if (c != lower.codeUnitAt(i)) {
      return false;
    }
  }
  return true;
}

/// How an inline direction scope draws its content.
enum InlineDirectionScopeKind {
  /// The content is isolated (`unicode-bidi: isolate`): a `bdi`, or an
  /// inline element with a valid `dir`.
  isolate,

  /// The content is isolated and every character in it takes the scope's
  /// direction (`unicode-bidi: isolate-override`): a `bdo`.
  isolateOverride,
}

/// An inline direction scope: what a `bdi`, a `bdo` or an inline element
/// with a valid `dir` makes of its content.
@immutable
final class InlineDirectionScope {
  const InlineDirectionScope._(this.kind, this.direction);

  /// Whether the scope isolates its content or also overrides it.
  final InlineDirectionScopeKind kind;

  /// The scope's direction: [HtmlDirection.ltr] or [HtmlDirection.rtl] as
  /// written, [HtmlDirection.auto] for the first strong character of its
  /// content, or [HtmlDirection.none] for the direction around it, which only
  /// a `bdo` with no valid `dir` has.
  final HtmlDirection direction;

  @override
  bool operator ==(Object other) =>
      other is InlineDirectionScope &&
      other.kind == kind &&
      other.direction == direction;

  @override
  int get hashCode => Object.hash(kind, direction);

  @override
  String toString() => 'InlineDirectionScope(${kind.name}, ${direction.name})';
}

/// Every [InlineDirectionScope], by `kind.index * 4 + direction.index`.
const List<InlineDirectionScope>
_inlineDirectionScopes = <InlineDirectionScope>[
  InlineDirectionScope._(InlineDirectionScopeKind.isolate, HtmlDirection.none),
  InlineDirectionScope._(InlineDirectionScopeKind.isolate, HtmlDirection.ltr),
  InlineDirectionScope._(InlineDirectionScopeKind.isolate, HtmlDirection.rtl),
  InlineDirectionScope._(InlineDirectionScopeKind.isolate, HtmlDirection.auto),
  InlineDirectionScope._(
    InlineDirectionScopeKind.isolateOverride,
    HtmlDirection.none,
  ),
  InlineDirectionScope._(
    InlineDirectionScopeKind.isolateOverride,
    HtmlDirection.ltr,
  ),
  InlineDirectionScope._(
    InlineDirectionScopeKind.isolateOverride,
    HtmlDirection.rtl,
  ),
  InlineDirectionScope._(
    InlineDirectionScopeKind.isolateOverride,
    HtmlDirection.auto,
  ),
];

/// The inline direction scope an element named [tag] (lowercase) opens when
/// its `dir` attribute is [dir] (`null` when it has none), or `null` when it
/// opens none.
///
/// A `bdi` isolates its content in the direction [dir] gives
/// ([parseHtmlDirValue]), or by its first strong character when [dir] gives
/// none. A `bdo` isolates and overrides its content in the direction [dir]
/// gives, or in the direction around it when [dir] gives none; with `auto`
/// the override takes the content's first strong character. Any other tag
/// isolates its content when [dir] is a valid direction, and opens no scope
/// otherwise. Which tags may open a scope at all is the reader's rule
/// ([inlineDirectionScopeOfToken]).
InlineDirectionScope? inlineDirectionScopeOf(String tag, String? dir) {
  final HtmlDirection direction = dir == null
      ? HtmlDirection.none
      : parseHtmlDirValue(dir);
  switch (tag) {
    case 'bdi':
      return _inlineDirectionScopes[direction == HtmlDirection.none
          ? HtmlDirection.auto.index
          : direction.index];
    case 'bdo':
      return _inlineDirectionScopes[4 + direction.index];
    default:
      return direction == HtmlDirection.none
          ? null
          : _inlineDirectionScopes[direction.index];
  }
}

/// The inline direction scope the raw inline HTML token [html] opens, read
/// under the tag profile `resolveHtml` selects, or `null` when it opens none.
///
/// One rule for both `resolveHtml` modes: a start tag opens a scope when its
/// tag is `bdi` or `bdo`, or is one of [falseModeScopeTags] and carries a
/// valid `dir` ([inlineDirectionScopeOf]), and the element it opens holds
/// content ([opensEmptyElement]). Its attributes are read
/// ([readHtmlTag]) only when its tag is `bdi` or `bdo` or the token contains
/// `dir` in any ASCII case.
InlineDirectionScope? inlineDirectionScopeOfToken(
  String html, {
  required bool resolveHtml,
}) {
  if (!_mayOpenDirectionScope(html)) {
    return null;
  }
  final HtmlTagRead? tag = readHtmlTag(
    html,
    0,
    htmlTokenProfileFor(resolveHtml: resolveHtml),
  );
  if (tag == null || tag.isEnd) {
    return null;
  }
  return _scopeOfStartTag(tag, resolveHtml: resolveHtml);
}

/// The scope the start tag [tag] opens under [inlineDirectionScopeOfToken]'s
/// rule.
InlineDirectionScope? _scopeOfStartTag(
  HtmlTagRead tag, {
  required bool resolveHtml,
}) {
  final String name = tag.name;
  if (!falseModeScopeTags.contains(name) ||
      opensEmptyElement(
        name,
        tag.selfClosingSlash,
        htmlTokenProfileFor(resolveHtml: resolveHtml),
      )) {
    return null;
  }
  String? dir;
  for (final HtmlAttribute attribute in tag.attributes) {
    if (attribute.name == 'dir') {
      dir = attribute.value;
      break;
    }
  }
  return inlineDirectionScopeOf(name, dir);
}

/// The cost guard of [inlineDirectionScopeOfToken]: whether [html] is a
/// start tag whose name begins with `bdi` or `bdo`, or a token that contains
/// `dir` in any ASCII case.
bool _mayOpenDirectionScope(String html) {
  final int length = html.length;
  if (length < 4 || html.codeUnitAt(0) != 0x3C) {
    return false;
  }
  final int first = html.codeUnitAt(1) | 0x20;
  if (first < 0x61 || first > 0x7A) {
    return false;
  }
  if (first == 0x62 &&
      length >= 5 &&
      (html.codeUnitAt(2) | 0x20) == 0x64 &&
      ((html.codeUnitAt(3) | 0x20) == 0x69 ||
          (html.codeUnitAt(3) | 0x20) == 0x6F)) {
    return true;
  }
  for (int i = 2; i + 2 < length; i++) {
    if ((html.codeUnitAt(i) | 0x20) == 0x64 &&
        (html.codeUnitAt(i + 1) | 0x20) == 0x69 &&
        (html.codeUnitAt(i + 2) | 0x20) == 0x72) {
      return true;
    }
  }
  return false;
}

/// Where each inline direction scope of one paragraph opens and closes, as
/// [directionScopeCloses] pairs them.
final class DirectionScopeCloses {
  DirectionScopeCloses._(this.resolveHtml, this.flat, this._scopes);

  /// The `resolveHtml` mode the tokens were read under.
  final bool resolveHtml;

  /// The paragraph's inline nodes in document order: each node, then the
  /// nodes inside it, an image's alternative text left out.
  final List<MarkdownInlineNode> flat;

  /// Each scope by the token that opens it, by identity.
  final Map<RawHtmlInlineNode, _DirectionScopeRecord> _scopes;

  /// Whether the paragraph holds no scope.
  bool get isEmpty => _scopes.isEmpty;

  /// The scope [token] opens, or `null` when it opens none.
  InlineDirectionScope? scopeOf(RawHtmlInlineNode token) =>
      _scopes[token]?.scope;

  /// The token that closes the scope [open] opens, or `null` when the scope
  /// closes at the paragraph's end. [open] opens a scope ([scopeOf]).
  RawHtmlInlineNode? closeOf(RawHtmlInlineNode open) => _scopes[open]!.close;

  /// The index in [flat] of [open], a token that opens a scope.
  int openIndexOf(RawHtmlInlineNode open) => _scopes[open]!.openIndex;

  /// The index in [flat] of the token that closes the scope [open] opens,
  /// or the length of [flat] when it closes at the paragraph's end.
  int closeIndexOf(RawHtmlInlineNode open) => _scopes[open]!.closeIndex;
}

/// One scope of a [DirectionScopeCloses].
final class _DirectionScopeRecord {
  _DirectionScopeRecord(this.scope, this.openIndex, this.closeIndex);

  final InlineDirectionScope scope;
  final int openIndex;
  int closeIndex;
  RawHtmlInlineNode? close;
}

/// One element open while [directionScopeCloses] reads a paragraph: a tag
/// of [falseModeScopeTags], with the scope it opens when it opens one.
final class _OpenScopeTag {
  _OpenScopeTag(this.name, this.record);

  final String name;
  final _DirectionScopeRecord? record;
}

/// The cache of [directionScopeCloses], by inline list identity.
final Expando<DirectionScopeCloses> _directionScopeClosesCache =
    Expando<DirectionScopeCloses>('directionScopeCloses');

int _debugDirectionScopeClosesCalls = 0;

/// The number of [directionScopeCloses] calls, in assert-enabled builds,
/// since the most recent [debugResetDirectionScopeClosesCalls] call.
@visibleForTesting
int get debugDirectionScopeClosesCalls => _debugDirectionScopeClosesCalls;

/// Resets [debugDirectionScopeClosesCalls] to `0`.
@visibleForTesting
void debugResetDirectionScopeClosesCalls() {
  _debugDirectionScopeClosesCalls = 0;
}

/// Pairs each inline direction scope of the paragraph [inlines] with the
/// token that closes it: the one owner of where a scope ends, which the
/// paragraph's drawing and the scope scan read.
///
/// The tokens are read in document order over the paragraph's flattened
/// nodes ([DirectionScopeCloses.flat]), as HTML's "any other end tag" rule
/// reads them: every start tag of [falseModeScopeTags] that holds content
/// opens an element, a scope when [inlineDirectionScopeOfToken]'s rule makes
/// it one, and an end tag closes the innermost open element of its tag and
/// every element opened after it, at its own position, even inside a nested
/// emphasis. A scope with no end tag closes at the paragraph's end. Under
/// `resolveHtml` the converter writes balanced tokens, and the pairing is
/// the same.
///
/// The result is cached per [inlines] identity and [resolveHtml]; a caller
/// computes it only once a paragraph holds a token that opens a scope.
DirectionScopeCloses directionScopeCloses(
  List<MarkdownInlineNode> inlines, {
  required bool resolveHtml,
}) {
  assert(() {
    _debugDirectionScopeClosesCalls++;
    return true;
  }());
  final DirectionScopeCloses? cached = _directionScopeClosesCache[inlines];
  if (cached != null && cached.resolveHtml == resolveHtml) {
    return cached;
  }
  final List<MarkdownInlineNode> flat = <MarkdownInlineNode>[];
  _flattenInlines(inlines, flat);
  final Map<RawHtmlInlineNode, _DirectionScopeRecord> scopes =
      Map<RawHtmlInlineNode, _DirectionScopeRecord>.identity();
  final HtmlTokenProfile profile = htmlTokenProfileFor(
    resolveHtml: resolveHtml,
  );
  final HtmlTagCursor cursor = HtmlTagCursor(profile);
  final List<_OpenScopeTag> open = <_OpenScopeTag>[];
  for (int i = 0; i < flat.length; i++) {
    final MarkdownInlineNode node = flat[i];
    if (node is! RawHtmlInlineNode) {
      continue;
    }
    final String html = node.html;
    if (!cursor.start(html, 0)) {
      continue;
    }
    if (cursor.isEnd) {
      if (open.isEmpty) {
        continue;
      }
      final String name = cursor.name;
      int at = open.length - 1;
      while (at >= 0 && open[at].name != name) {
        at--;
      }
      if (at < 0) {
        continue;
      }
      while (open.length > at) {
        final _DirectionScopeRecord? record = open.removeLast().record;
        if (record != null) {
          record
            ..close = node
            ..closeIndex = i;
        }
      }
      continue;
    }
    final String name = cursor.name;
    if (!falseModeScopeTags.contains(name)) {
      continue;
    }
    final InlineDirectionScope? scope;
    if (_mayOpenDirectionScope(html)) {
      final HtmlTagRead? tag = readHtmlTag(html, 0, profile);
      if (tag == null ||
          opensEmptyElement(name, tag.selfClosingSlash, profile)) {
        continue;
      }
      scope = _scopeOfStartTag(tag, resolveHtml: resolveHtml);
    } else {
      cursor.skipToEnd();
      if (cursor.end < 0 ||
          opensEmptyElement(name, cursor.selfClosingSlash, profile)) {
        continue;
      }
      scope = null;
    }
    _DirectionScopeRecord? record;
    if (scope != null) {
      record = scopes[node] = _DirectionScopeRecord(scope, i, flat.length);
    }
    open.add(_OpenScopeTag(name, record));
  }
  final DirectionScopeCloses closes = DirectionScopeCloses._(
    resolveHtml,
    flat,
    scopes,
  );
  _directionScopeClosesCache[inlines] = closes;
  return closes;
}

/// Adds [nodes] to [out] in document order, each node before the nodes
/// inside it; an image's alternative text is not drawn as text and is left
/// out.
void _flattenInlines(
  List<MarkdownInlineNode> nodes,
  List<MarkdownInlineNode> out,
) {
  for (int i = 0; i < nodes.length; i++) {
    final MarkdownInlineNode node = nodes[i];
    out.add(node);
    final List<MarkdownInlineNode>? children = switch (node) {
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
    if (children != null && children.isNotEmpty) {
      _flattenInlines(children, out);
    }
  }
}

/// The `dir` GitHub's file view writes on an element it draws.
enum GithubDirectionMark {
  /// `dir="auto"`, whatever the element's tag.
  auto,

  /// No `dir`.
  none,

  /// `dir="auto"` when the element's tag is one of
  /// [githubAutoDirectionTags], and no `dir` otherwise.
  byTag;

  /// Whether an element named [tag] (lowercase) with this mark carries
  /// `dir="auto"`, when it has no `dir` of its own.
  bool marksAuto(String tag) => switch (this) {
    GithubDirectionMark.auto => true,
    GithubDirectionMark.none => false,
    GithubDirectionMark.byTag => githubAutoDirectionTags.contains(tag),
  };
}

/// The element tags GitHub's file view marks `dir="auto"` when the element
/// has no `dir` of its own, whether Markdown or the author wrote it.
///
/// The corpus normaliser strips `dir="auto"` from these tags only, so a mark
/// on any other element is compared.
const Set<String> githubAutoDirectionTags = <String>{
  'p',
  'h1',
  'h2',
  'h3',
  'h4',
  'h5',
  'h6',
  'ul',
  'ol',
  'div',
};

/// One element of a [GithubFileViewWrapper]: its tag, its first class
/// (`null` when it has none) and the mark the file view gives it.
typedef GithubFileViewElement = ({
  String tag,
  String? className,
  GithubDirectionMark mark,
});

/// The wrappers GitHub's file view adds around a block, or draws in place of
/// the element the parse form writes for it, each with the `dir` it carries.
///
/// The marks are the recorded ones. The corpus normaliser removes each
/// wrapper with the rule that names it and reads [githubAutoDirectionTags]
/// for the marks it strips.
enum GithubFileViewWrapper {
  /// `div.markdown-heading` around a heading.
  heading(
    tag: 'div',
    className: 'markdown-heading',
    mark: GithubDirectionMark.auto,
  ),

  /// `div.highlight` around a fence GitHub highlights
  /// ([githubHighlightsFence]).
  highlightedFence(
    tag: 'div',
    className: 'highlight',
    mark: GithubDirectionMark.auto,
  ),

  /// `div.snippet-clipboard-content` around any other fence and around
  /// indented code, outside a footnote.
  plainFence(
    tag: 'div',
    className: 'snippet-clipboard-content',
    mark: GithubDirectionMark.none,
  ),

  /// `div.markdown-alert` in place of an alert's `blockquote`.
  alert(
    tag: 'div',
    className: 'markdown-alert',
    mark: GithubDirectionMark.auto,
  ),

  /// `markdown-accessiblity-table` around a table no block quote, alert,
  /// list item or footnote holds, around a table an HTML element wrote, and
  /// around frontmatter's table.
  table(
    tag: 'markdown-accessiblity-table',
    className: null,
    mark: GithubDirectionMark.none,
  ),

  /// The enrichment `section` in place of a fence drawn as a diagram, whose
  /// two `div`s hold the fence's source.
  enrichedFence(
    tag: 'section',
    className: 'js-render-needs-enrichment',
    mark: GithubDirectionMark.none,
    inner: <GithubFileViewElement>[
      (
        tag: 'div',
        className: 'js-render-enrichment-target',
        mark: GithubDirectionMark.auto,
      ),
      (
        tag: 'div',
        className: 'render-plaintext-hidden',
        mark: GithubDirectionMark.auto,
      ),
    ],
  ),

  /// `section.footnotes`, holding the screen-reader heading and the list of
  /// footnotes.
  footnoteSection(
    tag: 'section',
    className: 'footnotes',
    mark: GithubDirectionMark.none,
    inner: <GithubFileViewElement>[
      (tag: 'h2', className: 'sr-only', mark: GithubDirectionMark.auto),
      (tag: 'ol', className: null, mark: GithubDirectionMark.auto),
    ],
  ),

  /// `math-renderer.js-display-math` in place of a math fence.
  fencedMath(
    tag: 'math-renderer',
    className: 'js-display-math',
    mark: GithubDirectionMark.none,
  );

  const GithubFileViewWrapper({
    required this.tag,
    required this.className,
    required this.mark,
    this.inner = const <GithubFileViewElement>[],
  });

  /// The wrapper's tag.
  final String tag;

  /// The wrapper's first class, or `null` when it has none.
  final String? className;

  /// The `dir` the file view gives the wrapper.
  final GithubDirectionMark mark;

  /// The elements the wrapper holds in place of the block's own content, in
  /// order, for a wrapper that holds such elements.
  final List<GithubFileViewElement> inner;
}

/// Every [GithubFileViewWrapper], in the order the table lists them.
const List<GithubFileViewWrapper> githubFileViewWrappers =
    GithubFileViewWrapper.values;

/// The outermost element that carries a block's content in GitHub's file
/// view ([githubDrawnElementOf]).
@immutable
final class GithubDrawnElement {
  const GithubDrawnElement._(this.tag, this.mark, [this.wrapper]);

  /// The element's tag.
  final String tag;

  /// The `dir` the file view gives the element.
  final GithubDirectionMark mark;

  /// The wrapper the element belongs to, or `null` when the element is the
  /// one the parse form writes.
  final GithubFileViewWrapper? wrapper;

  /// Whether the file view marks the element `dir="auto"`, when it has no
  /// `dir` of its own.
  bool get marksAuto => mark.marksAuto(tag);

  @override
  bool operator ==(Object other) =>
      other is GithubDrawnElement &&
      other.tag == tag &&
      other.mark == mark &&
      other.wrapper == wrapper;

  @override
  int get hashCode => Object.hash(tag, mark, wrapper);

  @override
  String toString() =>
      'GithubDrawnElement($tag, ${mark.name}, '
      '${wrapper?.name})';
}

/// The element [wrapper] draws: the wrapper itself, or the footnotes list
/// inside the footnotes section.
GithubDrawnElement _wrapperElement(GithubFileViewWrapper wrapper) {
  if (wrapper == GithubFileViewWrapper.footnoteSection) {
    final GithubFileViewElement list = wrapper.inner.last;
    return GithubDrawnElement._(list.tag, list.mark, wrapper);
  }
  return GithubDrawnElement._(wrapper.tag, wrapper.mark, wrapper);
}

/// An element the parse form writes, marked by its tag.
GithubDrawnElement _byTag(String tag) =>
    GithubDrawnElement._(tag, GithubDirectionMark.byTag);

/// Where a block sits among the Markdown containers that hold it, as GitHub's
/// file view reads it for the table and fence wrappers it adds.
enum GithubBlockPlacement {
  /// In no block quote, alert, list item or footnote.
  topLevel,

  /// Inside a block quote, an alert or a list item, and in no footnote.
  nested,

  /// Inside a footnote.
  footnote;

  /// The placement of a block that [parent] holds, when [parent] sits in
  /// this placement.
  ///
  /// A footnote, and the footnote section, place what they hold in
  /// [footnote]; a block quote, an alert and a list item place it in
  /// [nested] unless it is in a footnote already; every other block holds
  /// its blocks where it sits itself.
  GithubBlockPlacement within(MarkdownBlockNode parent) => switch (parent) {
    FootnoteSectionNode() || FootnoteDefinitionNode() => footnote,
    BlockQuoteNode() ||
    AlertNode() ||
    ListItemNode() when this == topLevel => nested,
    _ => this,
  };
}

/// The outermost element that carries [block]'s own content in GitHub's
/// file view, read under [options] for a block sitting in [placement].
///
/// It is the wrapper of [githubFileViewWrappers] that the file view adds
/// around the block or draws in its place (the footnotes list for a footnote
/// section); otherwise the element the parse form writes
/// ([markdownBlockElementTagOf]) for a Markdown block; and for a node an
/// HTML element wrote, that element: `div` (or `center`) for a `div`
/// scope, the kept element for a `container` scope, and its one child's
/// element for a `presentation` scope.
///
/// A paragraph and `$$` display math draw a `p` wherever they sit: whether
/// GitHub writes that `p` is [directionRoleOf]'s bare rule. A Markdown
/// definition list, which GitHub draws as paragraphs, draws a `p`; an HTML
/// block draws the first element its source opens, `#text` when it opens
/// none. A fence draws the diagram placeholder only when the engine draws it
/// as a diagram under [options] ([isMermaidFence]); a fence GitHub would
/// enrich that the engine draws as code is a highlighted fence. A list
/// holding a task item draws its `ul` or `ol` with no `dir`, as the file
/// view writes a task list. A Markdown table that a block quote, an alert, a
/// list item or a footnote holds draws a bare `table`, and a table an HTML
/// element wrote draws in the wrapper wherever it sits. A fence or indented
/// code that would draw in the snippet wrapper draws a bare `pre` inside a
/// footnote. A bare `table` and a bare `pre` carry no `dir`, as their
/// wrappers carry none, so the mark of the result does not depend on
/// [placement]. The result is never `null`.
GithubDrawnElement githubDrawnElementOf(
  MarkdownBlockNode block, {
  required MarkdownOptions options,
  GithubBlockPlacement placement = GithubBlockPlacement.topLevel,
}) => switch (block) {
  HeadingNode() => _wrapperElement(GithubFileViewWrapper.heading),
  AlertNode() => _wrapperElement(GithubFileViewWrapper.alert),
  TableNode()
      when placement != GithubBlockPlacement.topLevel &&
          !rawTableIsHtml(block) =>
    _byTag('table'),
  TableNode() ||
  FrontmatterNode() => _wrapperElement(GithubFileViewWrapper.table),
  FootnoteSectionNode() => _wrapperElement(
    GithubFileViewWrapper.footnoteSection,
  ),
  CodeBlockNode() => _codeBlockElement(block, options, placement),
  MathBlockNode() =>
    rawMathBlockIsFenced(block)
        ? _wrapperElement(GithubFileViewWrapper.fencedMath)
        : _byTag('p'),
  ParagraphNode() => _byTag('p'),
  DefinitionListNode() => _byTag(rawDefinitionListFromHtml(block) ? 'dl' : 'p'),
  AlignedBlockNode() => _alignedElement(block, options, placement),
  HtmlBlockNode() => _byTag(_firstStartTagOf(block.literal)),
  ListNode() => _listElement(block),
  BlockQuoteNode() ||
  ListItemNode() ||
  ThematicBreakNode() ||
  DetailsBlockNode() ||
  FigureBlockNode() ||
  FootnoteDefinitionNode() => _byTag(markdownBlockElementTagOf(block)!),
};

/// The element a list draws: its `ul` or `ol`, which the file view marks
/// by its tag, except a list holding a task item, which it writes as a
/// `contains-task-list` list with no `dir`.
GithubDrawnElement _listElement(ListNode block) {
  final String tag = markdownBlockElementTagOf(block)!;
  for (final ListItemNode item in rawListItems(block)) {
    if (item.isTaskItem) {
      return GithubDrawnElement._(tag, GithubDirectionMark.none);
    }
  }
  return _byTag(tag);
}

/// The element a code block sitting in [placement] draws: an HTML `pre`
/// holding no `code` as itself, a fence the engine draws as a diagram in the
/// enrichment wrapper, a fence GitHub highlights in the highlight wrapper,
/// and every other fence, indented code and an HTML `pre` holding `code` in
/// the snippet wrapper, or as a bare `pre` inside a footnote, where the file
/// view adds no snippet wrapper.
GithubDrawnElement _codeBlockElement(
  CodeBlockNode block,
  MarkdownOptions options,
  GithubBlockPlacement placement,
) {
  if (rawCodeBlockIsBarePre(block)) {
    return _byTag('pre');
  }
  if (block.isFenced && isMermaidFence(block, options: options)) {
    return _wrapperElement(GithubFileViewWrapper.enrichedFence);
  }
  if (githubHighlightsFence(block)) {
    return _wrapperElement(GithubFileViewWrapper.highlightedFence);
  }
  return placement == GithubBlockPlacement.footnote
      ? _byTag('pre')
      : _wrapperElement(GithubFileViewWrapper.plainFence);
}

/// The element an [AlignedBlockNode] draws, by its scope.
///
/// A `container` scope's kept element is read from the node: a `<center>`
/// for the centre tag, a heading for a heading group (its first block is
/// the heading, or its blocks carry the group's heading level), and a `p`
/// otherwise. A `container` with a `dir` may also stand for a list or
/// definition list holding no item or a table caption; its role is the
/// `dir`'s whatever its element.
GithubDrawnElement _alignedElement(
  AlignedBlockNode block,
  MarkdownOptions options,
  GithubBlockPlacement placement,
) {
  final List<MarkdownBlockNode> children = block.children;
  switch (rawAlignedScope(block)) {
    case AlignedBlockScope.div:
      return _byTag(markdownBlockElementTagOf(block)!);
    case AlignedBlockScope.presentation:
      // The converter gives a `presentation` scope exactly one child; a
      // wrapper over several converted blocks is a `container`.
      return githubDrawnElementOf(
        children.single,
        options: options,
        placement: placement,
      );
    case AlignedBlockScope.container:
      if (rawAlignedIsCenterTag(block)) {
        return _byTag('center');
      }
      if (children.isNotEmpty &&
          (children.first is HeadingNode ||
              htmlInheritedContextOf(children.first)?.headingLevel != null)) {
        return _wrapperElement(GithubFileViewWrapper.heading);
      }
      return _byTag('p');
  }
}

/// The lowercase name of the first start tag in [literal], or `#text` when
/// it holds none.
String _firstStartTagOf(String literal) {
  for (int i = literal.indexOf('<'); i >= 0; i = literal.indexOf('<', i + 1)) {
    int end = i + 1;
    while (end < literal.length && _isTagNameUnit(literal.codeUnitAt(end))) {
      end++;
    }
    if (end > i + 1 && _isAsciiLetter(literal.codeUnitAt(i + 1))) {
      return literal.substring(i + 1, end).toLowerCase();
    }
  }
  return '#text';
}

bool _isAsciiLetter(int c) => (c | 0x20) >= 0x61 && (c | 0x20) <= 0x7A;

bool _isTagNameUnit(int c) =>
    _isAsciiLetter(c) || (c >= 0x30 && c <= 0x39) || c == 0x2D;

/// What a [DirectionRole] says about a block's or part's base direction.
enum DirectionRoleKind {
  /// The block's own `dir`, or the `dir` of an element around it, sets its
  /// direction ([DirectionRole.direction]).
  explicit,

  /// The block takes its direction from its own first strong character, as
  /// GitHub's `dir="auto"` does.
  own,

  /// The block takes the direction of the block that holds it.
  parent,

  /// The block draws no element of its own: the blocks or units inside it
  /// carry the roles.
  transparent,
}

/// A block's or part's direction role ([directionRoleOf],
/// [directionRoleOfPart]).
@immutable
final class DirectionRole {
  const DirectionRole._(this.kind, this.direction);

  /// [DirectionRoleKind.explicit] with [direction], which is not
  /// [HtmlDirection.none].
  factory DirectionRole.explicit(HtmlDirection direction) {
    assert(direction != HtmlDirection.none);
    return _explicitRoles[direction.index];
  }

  /// [DirectionRoleKind.own].
  static const DirectionRole own = DirectionRole._(
    DirectionRoleKind.own,
    HtmlDirection.none,
  );

  /// [DirectionRoleKind.parent].
  static const DirectionRole parent = DirectionRole._(
    DirectionRoleKind.parent,
    HtmlDirection.none,
  );

  /// [DirectionRoleKind.transparent].
  static const DirectionRole transparent = DirectionRole._(
    DirectionRoleKind.transparent,
    HtmlDirection.none,
  );

  /// The role's kind.
  final DirectionRoleKind kind;

  /// The direction an explicit role sets, [HtmlDirection.auto] for an
  /// element that scans its own text; [HtmlDirection.none] for every other
  /// kind.
  final HtmlDirection direction;

  @override
  bool operator ==(Object other) =>
      other is DirectionRole &&
      other.kind == kind &&
      other.direction == direction;

  @override
  int get hashCode => Object.hash(kind, direction);

  @override
  String toString() => kind == DirectionRoleKind.explicit
      ? 'explicit(${direction.name})'
      : kind.name;
}

/// The explicit roles by [HtmlDirection.index]; index 0 is unused.
const List<DirectionRole> _explicitRoles = <DirectionRole>[
  DirectionRole._(DirectionRoleKind.explicit, HtmlDirection.none),
  DirectionRole._(DirectionRoleKind.explicit, HtmlDirection.ltr),
  DirectionRole._(DirectionRoleKind.explicit, HtmlDirection.rtl),
  DirectionRole._(DirectionRoleKind.explicit, HtmlDirection.auto),
];

/// What only a walk of the tree knows about where a block or part sits,
/// read by [directionRoleOf] and [directionRoleOfPart].
@immutable
final class DirectionSlot {
  /// Creates a slot.
  const DirectionSlot({
    this.presented = HtmlDirection.none,
    this.scoped = HtmlDirection.none,
    this.inTightItem = false,
    this.inMarkdownDefinitionGroup = false,
  });

  /// The slot of a top-level block.
  static const DirectionSlot root = DirectionSlot();

  /// The direction of the `presentation` wrapper whose one child the block
  /// is, [HtmlDirection.none] when it has none.
  final HtmlDirection presented;

  /// The direction of the `(first, count, direction)` triple of a table's
  /// row scopes or a definition list's div scopes that covers the part,
  /// [HtmlDirection.none] when none covers it.
  ///
  /// Only [directionRoleOfPart] reads it. A walk leaves it out of the slot
  /// of the blocks inside the part: GitHub marks an element such as a `p`
  /// there `dir="auto"` whatever the scope says, and a bare block there takes
  /// the part's direction as its parent's.
  final HtmlDirection scoped;

  /// Whether the block sits in a list item that its list calls tight
  /// ([ListNode.isItemTight]).
  final bool inTightItem;

  /// Whether the block sits in a group of a Markdown definition list.
  final bool inMarkdownDefinitionGroup;

  @override
  bool operator ==(Object other) =>
      other is DirectionSlot &&
      other.presented == presented &&
      other.scoped == scoped &&
      other.inTightItem == inTightItem &&
      other.inMarkdownDefinitionGroup == inMarkdownDefinitionGroup;

  @override
  int get hashCode =>
      Object.hash(presented, scoped, inTightItem, inMarkdownDefinitionGroup);
}

/// A part of a block: an element GitHub draws inside a block that is not a
/// block of its own.
enum DirectionPart {
  /// An `li`.
  listItem,

  /// A `tr`.
  tableRow,

  /// A `td` or a `th`.
  tableCell,

  /// A `summary`.
  summary,

  /// A `dt`.
  term,

  /// A `dd`.
  definition,

  /// A `figcaption`.
  figureCaption,

  /// An alert's title, which GitHub draws as a `p`.
  alertTitle,

  /// A group of a Markdown definition list, which GitHub draws as one
  /// paragraph.
  definitionGroup,
}

/// The direction role of a [part] whose own `dir` reads [home], sitting in
/// [slot].
///
/// A part with a direction of its own is explicit, and so is a part a
/// direction scope covers ([DirectionSlot.scoped]). Otherwise an alert's
/// title and a Markdown definition group, which GitHub draws as paragraphs,
/// take their own direction, and every other part takes its parent's.
DirectionRole directionRoleOfPart(
  DirectionPart part,
  HtmlDirection home, {
  DirectionSlot slot = DirectionSlot.root,
}) {
  if (home != HtmlDirection.none) {
    return DirectionRole.explicit(home);
  }
  if (slot.scoped != HtmlDirection.none) {
    return DirectionRole.explicit(slot.scoped);
  }
  return switch (part) {
    DirectionPart.alertTitle ||
    DirectionPart.definitionGroup => DirectionRole.own,
    DirectionPart.listItem ||
    DirectionPart.tableRow ||
    DirectionPart.tableCell ||
    DirectionPart.summary ||
    DirectionPart.term ||
    DirectionPart.definition ||
    DirectionPart.figureCaption => DirectionRole.parent,
  };
}

/// The direction role of [node] sitting in [slot], read under [options].
///
/// - A list item and a footnote are parts ([directionRoleOfPart]).
/// - Explicit, nearest first: the node's own `dir` (an
///   [AlignedBlockNode]'s), the `dir` of the `presentation` wrapper around
///   it ([DirectionSlot.presented]), and the innermost distributed inline
///   wrapper with a `dir` in its [HtmlInheritedContext]. A direction scope
///   ([DirectionSlot.scoped]) covers parts, not the blocks inside them.
/// - Transparent: an [HtmlBlockNode], whose resolved blocks stand for
///   themselves; a `presentation` wrapper with no `dir`; and a Markdown
///   [DefinitionListNode], whose groups each act as one paragraph
///   ([DirectionPart.definitionGroup]).
/// - Parent for a bare block, which GitHub writes with no element of its
///   own: an anonymous paragraph, and a paragraph or `$$` display math in a
///   tight item or a Markdown definition group.
/// - Otherwise own when GitHub marks the element the block draws
///   ([githubDrawnElementOf], whose mark is the same in every
///   [GithubBlockPlacement]) `dir="auto"`, and parent when it does not:
///   plain fences, fences drawn as diagrams, math fences, task lists,
///   quotes, tables, details and the rest.
DirectionRole directionRoleOf(
  MarkdownBlockNode node,
  DirectionSlot slot, {
  required MarkdownOptions options,
}) {
  switch (node) {
    case ListItemNode():
      return directionRoleOfPart(
        DirectionPart.listItem,
        rawListItemDirection(node),
        slot: slot,
      );
    case FootnoteDefinitionNode():
      return directionRoleOfPart(
        DirectionPart.listItem,
        HtmlDirection.none,
        slot: slot,
      );
    case HtmlBlockNode():
      return DirectionRole.transparent;
    case DefinitionListNode() when !rawDefinitionListFromHtml(node):
      return DirectionRole.transparent;
    case AlignedBlockNode():
      final HtmlDirection home = rawAlignedDirection(node);
      if (home != HtmlDirection.none) {
        return DirectionRole.explicit(home);
      }
      if (rawAlignedScope(node) == AlignedBlockScope.presentation) {
        return DirectionRole.transparent;
      }
    default:
      break;
  }
  if (slot.presented != HtmlDirection.none) {
    return DirectionRole.explicit(slot.presented);
  }
  final HtmlDirection inherited = _distributedDirectionOf(node);
  if (inherited != HtmlDirection.none) {
    return DirectionRole.explicit(inherited);
  }
  if (_isBare(node, slot)) {
    return DirectionRole.parent;
  }
  return githubDrawnElementOf(node, options: options).marksAuto
      ? DirectionRole.own
      : DirectionRole.parent;
}

/// The direction of the innermost inline wrapper with a `dir` distributed
/// over [node], [HtmlDirection.none] when none is.
HtmlDirection _distributedDirectionOf(MarkdownBlockNode node) {
  final List<HtmlWrapperEntry>? wrappers = htmlInheritedContextOf(
    node,
  )?.wrappers;
  if (wrappers == null) {
    return HtmlDirection.none;
  }
  for (int i = wrappers.length - 1; i >= 0; i--) {
    final HtmlDirection direction = wrappers[i].direction;
    if (direction != HtmlDirection.none) {
      return direction;
    }
  }
  return HtmlDirection.none;
}

/// Whether GitHub writes [node], sitting in [slot], with no element of its
/// own.
bool _isBare(MarkdownBlockNode node, DirectionSlot slot) => switch (node) {
  ParagraphNode() =>
    isAnonymousParagraph(node) ||
        slot.inTightItem ||
        slot.inMarkdownDefinitionGroup,
  MathBlockNode() =>
    !rawMathBlockIsFenced(node) &&
        (slot.inTightItem || slot.inMarkdownDefinitionGroup),
  _ => false,
};
