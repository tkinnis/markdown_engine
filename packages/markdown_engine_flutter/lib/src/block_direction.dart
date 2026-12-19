/// The direction text gives the views: the first strong direction inside
/// one inline direction scope.
library;

import 'package:markdown_engine/markdown_engine.dart';
// ignore: implementation_imports
import 'package:markdown_engine/src/block_direction.dart'
    show
        DirectionScopeCloses,
        HtmlDirection,
        InlineDirectionScope,
        directionScopeCloses;
// ignore: implementation_imports
import 'package:markdown_engine/src/unicode_bidi.dart'
    show firstStrongDirection;

/// The first strong direction inside the inline direction scope that [open]
/// opens in the paragraph [inlines]: +1 for left-to-right, -1 for
/// right-to-left, or 0 when its content holds no strong character.
///
/// The scope runs from [open] to the token that closes it
/// ([directionScopeCloses], read under [resolveHtml], the reading the
/// paragraph was parsed with), or to the paragraph's end. Text, code spans
/// and the text of links, emphasis, keycaps and abbreviations count; the
/// alternative text of an image and a footnote reference do not, and a
/// formula is neutral. A scope nested inside is skipped from its start to the
/// token that closes it, as HTML's `dir=auto` scan skips an element with a
/// valid `dir` and every `bdi`; a `bdo` with no valid `dir` is read through.
int scopeFirstStrong(
  List<MarkdownInlineNode> inlines,
  RawHtmlInlineNode open, {
  required bool resolveHtml,
}) {
  final DirectionScopeCloses closes = directionScopeCloses(
    inlines,
    resolveHtml: resolveHtml,
  );
  final List<MarkdownInlineNode> flat = closes.flat;
  final int end = closes.closeIndexOf(open);
  for (int i = closes.openIndexOf(open) + 1; i < end; i++) {
    final MarkdownInlineNode node = flat[i];
    final int direction = switch (node) {
      TextNode() => firstStrongDirectionIn(node.text),
      CodeSpanNode() => firstStrongDirectionIn(node.literal),
      _ => 0,
    };
    if (direction != 0) {
      return direction;
    }
    if (node is RawHtmlInlineNode && _skipsNestedScope(closes.scopeOf(node))) {
      // The nested scope's close is at or before this scope's own close.
      i = closes.closeIndexOf(node);
    }
  }
  return 0;
}

/// Whether the scan of an enclosing scope skips the content of [scope], a
/// scope nested in it: every scope with a direction of its own. A `bdo`
/// with no valid `dir` ([HtmlDirection.none]) is read through, as HTML's
/// `dir=auto` scan skips only a `bdi` and an element with a valid `dir`.
bool _skipsNestedScope(InlineDirectionScope? scope) =>
    scope != null && scope.direction != HtmlDirection.none;

/// The direction of the first strong character in [text]: +1 for
/// left-to-right, -1 for right-to-left, or 0 when it holds none.
int firstStrongDirectionIn(String text) {
  for (int i = 0; i < text.length; i++) {
    int cp = text.codeUnitAt(i);
    if (cp >= 0xD800 && cp <= 0xDBFF && i + 1 < text.length) {
      final int low = text.codeUnitAt(i + 1);
      if (low >= 0xDC00 && low <= 0xDFFF) {
        cp = 0x10000 + ((cp - 0xD800) << 10) + (low - 0xDC00);
        i++;
      }
    }
    final int direction = firstStrongDirection(cp);
    if (direction != 0) {
      return direction;
    }
  }
  return 0;
}
