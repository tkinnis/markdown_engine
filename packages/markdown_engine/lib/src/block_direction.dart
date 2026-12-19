/// The meaning of the HTML `dir` and `align` attribute values: one reading
/// of each, shared by every converter path that maps an element to a node,
/// and the inline direction scopes a paragraph's tags open.
library;

import 'package:meta/meta.dart';

import 'ast.dart';
import 'html_block_parser.dart'
    show
        HtmlAttribute,
        HtmlTagCursor,
        HtmlTagRead,
        HtmlTokenProfile,
        htmlTokenProfileFor,
        opensEmptyElement,
        readHtmlTag;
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
