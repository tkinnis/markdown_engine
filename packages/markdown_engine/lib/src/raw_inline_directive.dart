import 'ast.dart';
import 'entities.dart';
import 'html_block_parser.dart';
import 'unicode.dart';

/// What a raw inline tag asks of the drawing: a style or quote it opens or
/// closes, a widget pair it opens or closes, an anchor, or nothing.
enum RawInlineDirectiveKind {
  /// The tag asks nothing: an unrecognised or self-closing tag.
  none,

  /// `<u>` or `<ins>`.
  openUnderline,

  /// `</u>` or `</ins>`.
  closeUnderline,

  /// `<del>`, `<s>` or `<strike>`.
  openStrikethrough,

  /// `</del>`, `</s>` or `</strike>`.
  closeStrikethrough,

  /// `<strong>` or `<b>`.
  openStrong,

  /// `</strong>` or `</b>`.
  closeStrong,

  /// `<em>` or `<i>`.
  openEmphasis,

  /// `</em>` or `</i>`.
  closeEmphasis,

  /// `<cite>`.
  openCite,

  /// `</cite>`.
  closeCite,

  /// `<dfn>`.
  openDfn,

  /// `</dfn>`.
  closeDfn,

  /// `<small>`.
  openSmall,

  /// `</small>`.
  closeSmall,

  /// `<q>`.
  openQuote,

  /// `</q>`.
  closeQuote,

  /// `<code>`, or `<tt>` under `resolveHtml`.
  openCode,

  /// `</code>`, or `</tt>` under `resolveHtml`.
  closeCode,

  /// `<samp>`.
  openSamp,

  /// `</samp>`.
  closeSamp,

  /// `<var>`.
  openVar,

  /// `</var>`.
  closeVar,

  /// `<mark>`.
  openHighlight,

  /// `</mark>`.
  closeHighlight,

  /// `<sub>`.
  openSubscript,

  /// `</sub>`.
  closeSubscript,

  /// `<sup>`.
  openSuperscript,

  /// `</sup>`.
  closeSuperscript,

  /// `<abbr>`, whose [RawInlineDirective.value] is its trimmed `title`, or
  /// `null` when it has none.
  openAbbr,

  /// `</abbr>`.
  closeAbbr,

  /// `<a>` with a non-empty `id` or `name`, which is its
  /// [RawInlineDirective.value].
  anchor,
}

/// A raw inline tag's [kind] and the [value] that kind carries.
final class RawInlineDirective {
  /// Creates a directive of [kind] carrying [value].
  const RawInlineDirective(this.kind, [this.value]);

  /// What the tag asks of the drawing.
  final RawInlineDirectiveKind kind;

  /// The title of [RawInlineDirectiveKind.openAbbr] or the name of
  /// [RawInlineDirectiveKind.anchor]; `null` for every other kind.
  final String? value;

  /// The directive of a tag that asks nothing.
  static const RawInlineDirective none = RawInlineDirective(
    RawInlineDirectiveKind.none,
  );
}

/// The deepest `<kbd>` nesting drawn as nested keycap boxes; a `<kbd>` at
/// this depth or deeper is drawn as styled text in the box around it.
///
/// This bound is a hostile-input bound, read by every drawing and by the
/// rendered text, so the two agree on which keycaps are boxes.
const int maxVisualKbdDepth = 2;

/// The deepest nesting of inline widgets that `<sub>`, `<sup>` and titled
/// `<abbr>` make, raw or parsed; one at this depth or deeper is drawn in
/// line with the text around it.
///
/// This bound is a hostile-input bound, read by every drawing and by the
/// rendered text, so the two agree on which runs are widgets.
const int maxInlineHtmlWidgetDepth = 32;

/// The tag reader for documents parsed without `resolveHtml`.
final HtmlTagCursor _unresolvedTag = HtmlTagCursor(
  htmlTokenProfileFor(resolveHtml: false),
);

/// The tag reader for documents parsed with `resolveHtml`.
final HtmlTagCursor _resolvedTag = HtmlTagCursor(
  htmlTokenProfileFor(resolveHtml: true),
);

/// What makes an `<a>` start tag an anchor: `id` or `name` at a word
/// boundary, then `=` and a non-empty quoted value, with no `>` before it.
/// The value of the last such attribute in the tag's text names the anchor.
///
/// This reads the tag's text, not its attributes as the tag reader reads
/// them: an unquoted value or a `>` in an earlier quoted value makes no
/// anchor, and `id` or `name` at the end of another attribute's name, or
/// inside another attribute's value, makes one.
final RegExp _anchorAttribute = RegExp(
  r'''^<a\b[^>]*\b(?:id|name)\s*=\s*(?:"([^"]+)"|'([^']+)')[^>]*>$''',
  caseSensitive: false,
);

/// Reads what the raw inline tag [rawHtml] asks of the drawing, in a
/// document parsed with `MarkdownOptions.resolveHtml` set to [resolveHtml].
///
/// The tag's name and attributes are read with the tokenizer's tag reader,
/// [HtmlTagCursor], under [htmlTokenProfileFor], and attribute values are
/// decoded by that profile, as the tokenizer decodes them. [rawHtml] is one
/// whole tag: it ends with `>`, its name is followed by white space, `/` or
/// that `>`, and an end tag holds only white space after its name. A start
/// tag other than `<a>` that ends with `/>` asks nothing under either
/// profile, whatever the profile reads the slash as. `<tt>` is code only
/// under [resolveHtml]. An `<abbr>` carries its first `title`, trimmed. An
/// `<a>` is an anchor when [_anchorAttribute] finds a value in its text,
/// named by that value decoded by the profile. Every other tag, `<span>`,
/// `<bdi>`, `<bdo>` and `<kbd>` among them, asks nothing.
RawInlineDirective parseRawInlineDirective(
  String rawHtml, {
  required bool resolveHtml,
}) {
  final int len = rawHtml.length;
  if (len < 3 || rawHtml.codeUnitAt(len - 1) != 0x3E) {
    return RawInlineDirective.none;
  }
  final HtmlTagCursor tag = resolveHtml ? _resolvedTag : _unresolvedTag;
  if (!tag.start(rawHtml, 0)) {
    return RawInlineDirective.none;
  }
  final bool isEnd = tag.isEnd;
  final RawInlineDirectiveKind open;
  final RawInlineDirectiveKind close;
  switch (tag.name) {
    case 'u':
    case 'ins':
      open = RawInlineDirectiveKind.openUnderline;
      close = RawInlineDirectiveKind.closeUnderline;
    case 'del':
    case 's':
    case 'strike':
      open = RawInlineDirectiveKind.openStrikethrough;
      close = RawInlineDirectiveKind.closeStrikethrough;
    case 'strong':
    case 'b':
      open = RawInlineDirectiveKind.openStrong;
      close = RawInlineDirectiveKind.closeStrong;
    case 'em':
    case 'i':
      open = RawInlineDirectiveKind.openEmphasis;
      close = RawInlineDirectiveKind.closeEmphasis;
    case 'cite':
      open = RawInlineDirectiveKind.openCite;
      close = RawInlineDirectiveKind.closeCite;
    case 'dfn':
      open = RawInlineDirectiveKind.openDfn;
      close = RawInlineDirectiveKind.closeDfn;
    case 'small':
      open = RawInlineDirectiveKind.openSmall;
      close = RawInlineDirectiveKind.closeSmall;
    case 'q':
      open = RawInlineDirectiveKind.openQuote;
      close = RawInlineDirectiveKind.closeQuote;
    case 'code':
      open = RawInlineDirectiveKind.openCode;
      close = RawInlineDirectiveKind.closeCode;
    case 'tt':
      if (!resolveHtml) {
        return RawInlineDirective.none;
      }
      open = RawInlineDirectiveKind.openCode;
      close = RawInlineDirectiveKind.closeCode;
    case 'samp':
      open = RawInlineDirectiveKind.openSamp;
      close = RawInlineDirectiveKind.closeSamp;
    case 'var':
      open = RawInlineDirectiveKind.openVar;
      close = RawInlineDirectiveKind.closeVar;
    case 'mark':
      open = RawInlineDirectiveKind.openHighlight;
      close = RawInlineDirectiveKind.closeHighlight;
    case 'sub':
      open = RawInlineDirectiveKind.openSubscript;
      close = RawInlineDirectiveKind.closeSubscript;
    case 'sup':
      open = RawInlineDirectiveKind.openSuperscript;
      close = RawInlineDirectiveKind.closeSuperscript;
    case 'abbr':
      open = RawInlineDirectiveKind.openAbbr;
      close = RawInlineDirectiveKind.closeAbbr;
    case 'a':
      open = RawInlineDirectiveKind.anchor;
      close = RawInlineDirectiveKind.none;
    default:
      return RawInlineDirective.none;
  }
  // The reader has placed the name's end before white space, `/`, `>` or
  // the end of the text, and every recognised name is ASCII.
  final int nameEnd = (isEnd ? 2 : 1) + tag.name.length;
  if (isEnd) {
    for (int i = nameEnd; i < len - 1; i++) {
      if (!isHtmlAsciiWhitespace(rawHtml.codeUnitAt(i))) {
        return RawInlineDirective.none;
      }
    }
    return close == RawInlineDirectiveKind.none
        ? RawInlineDirective.none
        : RawInlineDirective(close);
  }
  if (nameEnd < len - 1 && rawHtml.codeUnitAt(nameEnd) == 0x3E) {
    return RawInlineDirective.none;
  }
  if (open == RawInlineDirectiveKind.anchor) {
    final RegExpMatch? match = _anchorAttribute.firstMatch(rawHtml);
    if (match == null) {
      return RawInlineDirective.none;
    }
    return RawInlineDirective(
      open,
      decodeRawHtmlText(
        match.group(1) ?? match.group(2)!,
        tag.profile,
        attribute: true,
      ),
    );
  }
  if (rawHtml.codeUnitAt(len - 2) == 0x2F) {
    return RawInlineDirective.none;
  }
  return open == RawInlineDirectiveKind.openAbbr
      ? RawInlineDirective(open, _firstAttributeValue(tag, 'title'))
      : RawInlineDirective(open);
}

/// The first value of the attribute [lowerName] of the start tag [tag] is
/// placed on, trimmed, or `null` when the tag has none.
String? _firstAttributeValue(HtmlTagCursor tag, String lowerName) {
  while (tag.moveNextAttribute()) {
    if (tag.attributeNameIs(lowerName)) {
      final String value = tag.attributeValue.trim();
      tag.skipToEnd();
      return value;
    }
  }
  return null;
}

/// Pairs the raw `<sub>`, `<sup>` and `<abbr>` tags of [nodes] in
/// `[start, end)`, mapping the index of each opening tag that has a
/// matching closing tag of its name to the index of that closing tag.
///
/// Each name pairs on its own stack: a closing tag closes the innermost
/// open tag of its name and is skipped when there is none. A titled
/// `<abbr>` is drawn as a widget and an untitled one as its content, and
/// both pair, so the content of either ends at its closing tag. Tags are
/// read by [parseRawInlineDirective] under [resolveHtml].
Map<int, int> rawWidgetPairCloses(
  List<MarkdownInlineNode> nodes,
  int start,
  int end, {
  required bool resolveHtml,
}) {
  final Map<int, int> closeByOpen = <int, int>{};
  final List<int> subStack = <int>[];
  final List<int> supStack = <int>[];
  final List<int> abbrStack = <int>[];
  for (int i = start; i < end; i++) {
    final MarkdownInlineNode candidate = nodes[i];
    if (candidate is! RawHtmlInlineNode) {
      continue;
    }
    switch (parseRawInlineDirective(
      candidate.html,
      resolveHtml: resolveHtml,
    ).kind) {
      case RawInlineDirectiveKind.openSubscript:
        subStack.add(i);
      case RawInlineDirectiveKind.closeSubscript:
        if (subStack.isNotEmpty) {
          closeByOpen[subStack.removeLast()] = i;
        }
      case RawInlineDirectiveKind.openSuperscript:
        supStack.add(i);
      case RawInlineDirectiveKind.closeSuperscript:
        if (supStack.isNotEmpty) {
          closeByOpen[supStack.removeLast()] = i;
        }
      case RawInlineDirectiveKind.openAbbr:
        abbrStack.add(i);
      case RawInlineDirectiveKind.closeAbbr:
        if (abbrStack.isNotEmpty) {
          closeByOpen[abbrStack.removeLast()] = i;
        }
      default:
        break;
    }
  }
  return closeByOpen;
}
