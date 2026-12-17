import 'dart:async' show unawaited;

import 'package:flutter/widgets.dart' show VoidCallback;
import 'package:markdown_engine/markdown_engine.dart' show MarkdownUrlPolicy;

import 'controller.dart' show MarkdownController;
import 'delegates.dart'
    show MarkdownBuilderDelegates, MarkdownLinkFilter, MarkdownWebLinkCallback;

/// Returns whether a link to [destination] is live.
///
/// The one rule for every link the renderer draws: the destination is not
/// empty, [policy] allows it, and [filter] (when set) accepts it. [filter] can
/// only narrow what [policy] allows.
bool isMarkdownLinkAllowed(
  String destination,
  MarkdownUrlPolicy policy,
  MarkdownLinkFilter? filter,
) =>
    destination.isNotEmpty &&
    policy.isAllowed(destination) &&
    (filter == null || filter(destination));

/// Returns [destination] as a web [Uri] when it is an `http` or `https` URL
/// with an authority, else `null`.
Uri? markdownWebUri(String destination) {
  final Uri? parsed = Uri.tryParse(destination);
  if (parsed != null &&
      (parsed.scheme == 'http' || parsed.scheme == 'https') &&
      parsed.hasAuthority) {
    return parsed;
  }
  return null;
}

/// Activates a Markdown link to [destination] through [delegates], [urlPolicy],
/// and optional [controller].
///
/// Trims [destination], enforces [isMarkdownLinkAllowed], scrolls to
/// `#fragment` targets when [MarkdownBuilderDelegates.autoScrollToAnchors] and
/// [controller] are active, invokes [MarkdownBuilderDelegates.onTapLink], and
/// dispatches `http`/`https` destinations to
/// [MarkdownBuilderDelegates.onOpenWebLink].
void activateMarkdownLink({
  required String destination,
  String? title,
  required MarkdownBuilderDelegates delegates,
  required MarkdownUrlPolicy urlPolicy,
  required MarkdownController? controller,
}) {
  final String trimmed = destination.trim();
  if (!isMarkdownLinkAllowed(trimmed, urlPolicy, delegates.linkFilter)) {
    return;
  }
  final bool isFragment = trimmed.startsWith('#') && trimmed.length > 1;
  if (isFragment && delegates.autoScrollToAnchors && controller != null) {
    unawaited(
      controller.scrollToAnchor(trimmed.substring(1), revealCollapsed: true),
    );
  }
  delegates.onTapLink?.call(trimmed, title);
  final MarkdownWebLinkCallback? onOpenWebLink = delegates.onOpenWebLink;
  if (onOpenWebLink != null) {
    final Uri? webUri = markdownWebUri(trimmed);
    if (webUri != null) {
      onOpenWebLink(webUri);
    }
  }
}

/// Resolves [destination] against [urlPolicy] and [delegates].
///
/// Returns `null` when [isBlocked] is `true`, [destination] is `null`, or
/// [isMarkdownLinkAllowed] rejects the trimmed destination. Otherwise returns
/// the trimmed destination and an optional tap action when at least one link
/// handler applies.
({String destination, VoidCallback? onTap})? resolveMarkdownLink({
  required String? destination,
  String? title,
  required bool isBlocked,
  required MarkdownBuilderDelegates delegates,
  required MarkdownUrlPolicy urlPolicy,
  required MarkdownController? controller,
}) {
  if (isBlocked || destination == null) {
    return null;
  }
  final String trimmed = destination.trim();
  if (!isMarkdownLinkAllowed(trimmed, urlPolicy, delegates.linkFilter)) {
    return null;
  }
  final bool isFragment = trimmed.startsWith('#') && trimmed.length > 1;
  final bool canScrollFragment =
      isFragment && delegates.autoScrollToAnchors && controller != null;
  final Uri? webUri = markdownWebUri(trimmed);
  final VoidCallback? onTap =
      delegates.onTapLink == null &&
          !canScrollFragment &&
          (delegates.onOpenWebLink == null || webUri == null)
      ? null
      : () {
          activateMarkdownLink(
            destination: trimmed,
            title: title,
            delegates: delegates,
            urlPolicy: urlPolicy,
            controller: controller,
          );
        };
  return (destination: trimmed, onTap: onTap);
}

/// Resolves a tap callback for a link to [destination], or `null` when
/// [isBlocked] is `true`, [destination] is rejected by [urlPolicy] or
/// [MarkdownBuilderDelegates.linkFilter], or no link action handler applies.
VoidCallback? resolveMarkdownLinkTapAction({
  required String destination,
  String? title,
  required bool isBlocked,
  required MarkdownBuilderDelegates delegates,
  required MarkdownUrlPolicy urlPolicy,
  required MarkdownController? controller,
}) => resolveMarkdownLink(
  destination: destination,
  title: title,
  isBlocked: isBlocked,
  delegates: delegates,
  urlPolicy: urlPolicy,
  controller: controller,
)?.onTap;
