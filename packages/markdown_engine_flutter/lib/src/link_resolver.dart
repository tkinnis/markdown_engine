import 'package:markdown_engine/markdown_engine.dart' show MarkdownUrlPolicy;

import 'delegates.dart' show MarkdownLinkFilter;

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
