import 'package:meta/meta.dart';

import 'entities.dart';
import 'html_block_parser.dart'
    show
        HtmlAttribute,
        HtmlAttributeBuffer,
        HtmlElement,
        HtmlNamespace,
        HtmlNode,
        HtmlTagCursor,
        HtmlTagNames,
        HtmlText,
        HtmlTokenProfile,
        HtmlTree,
        copyHtmlSkippedTag,
        htmlSkippedTagOf,
        htmlCellCloseStopTags,
        htmlCellCloseTargets,
        htmlRowCloseStopTags,
        htmlRowCloseTargets,
        htmlTableSectionCloseTargets,
        htmlTagClosesOpenCaption,
        htmlTagClosesOpenParagraph,
        htmlMarkupDeclarationEnd,
        htmlModelTagIdOf,
        htmlTokenProfileOf,
        htmlUnwrapCanMoveNodes,
        isHtmlModelTagId,
        isVoidHtmlElement,
        joinHtmlTexts,
        opensEmptyElement;
import 'list_nesting.dart' show ListAncestry, ListPlacement, placementOf;
import 'options.dart';
import 'slugs.dart' show MarkdownSlugStyle;
import 'unicode.dart';
import 'url_utils.dart';

/// Returns whether a link destination may be emitted. It can only narrow what
/// [MarkdownUrlPolicy] allows: a `true` result never admits a destination the
/// policy blocks.
typedef MarkdownLinkFilter = bool Function(String destination);

/// Policy governing allowed and blocked URI schemes and hosts for links and
/// images when URL sanitization is enabled.
@immutable
final class MarkdownUrlPolicy {
  /// Creates a [MarkdownUrlPolicy].
  const MarkdownUrlPolicy({
    this.blockedSchemes = defaultBlockedSchemes,
    this.allowedSchemes,
    this.allowedHosts,
    this.allowRelative = true,
    this.allowFragments = true,
    this.allowSafeImageDataUrls = false,
    this.allowProtocolRelative = false,
    this.allowUserInfo = false,
    this.allowDriveLetterPaths = false,
  });

  /// Creates a strict allowlist [MarkdownUrlPolicy] permitting only `http`,
  /// `https`, and `mailto` schemes (plus relative/fragment URLs when enabled),
  /// while rejecting protocol-relative (`//`) and userinfo (`@`) authority URLs.
  const MarkdownUrlPolicy.strict({
    this.allowedSchemes = defaultStrictSchemes,
    this.blockedSchemes = defaultBlockedSchemes,
    this.allowedHosts,
    this.allowRelative = true,
    this.allowFragments = true,
    this.allowSafeImageDataUrls = false,
    this.allowProtocolRelative = false,
    this.allowUserInfo = false,
    this.allowDriveLetterPaths = false,
  });

  /// Default blocked URI schemes (`javascript`, `vbscript`, `data`).
  static const Set<String> defaultBlockedSchemes = <String>{
    'javascript',
    'vbscript',
    'data',
  };

  /// Strict default allowlisted URI schemes (`http`, `https`, `mailto`).
  static const Set<String> defaultStrictSchemes = <String>{
    'http',
    'https',
    'mailto',
  };

  /// Schemes explicitly rejected (matched lowercase after stripping control and
  /// whitespace characters).
  final Set<String> blockedSchemes;

  /// Optional allowlist of schemes. When non-null, only these schemes (plus
  /// relative/fragment URLs if enabled) are permitted.
  final Set<String>? allowedSchemes;

  /// Optional allowlist of hosts for URLs containing an authority (`//host`).
  final Set<String>? allowedHosts;

  /// Whether relative paths without an explicit scheme are allowed.
  final bool allowRelative;

  /// Whether `#fragment` links are allowed.
  final bool allowFragments;

  /// Whether non-SVG raster image `data:` URLs (`png`, `jpeg`, `jpg`, `gif`,
  /// `webp`) are allowed even when `data` is in [blockedSchemes].
  final bool allowSafeImageDataUrls;

  /// Whether protocol-relative authority URLs (`//host/path`) are allowed.
  final bool allowProtocolRelative;

  /// Whether authority userinfo (`user:pass@host`) is allowed.
  final bool allowUserInfo;

  /// Whether local Windows drive-letter paths (`C:/...` and `C:\...`, with a
  /// single separator after `:`) are explicitly admitted.
  final bool allowDriveLetterPaths;

  static final RegExp _safeImageDataPattern = RegExp(
    r'^data:image/(?:png|jpe?g|gif|webp);base64,[A-Za-z0-9+/=]+$',
    caseSensitive: false,
  );

  /// Returns whether [url] is permitted by this policy.
  bool isAllowed(String url) {
    final int rawLen = url.length;
    if (rawLen >= 8 &&
        url.codeUnitAt(0) == 0x68 &&
        url.codeUnitAt(1) == 0x74 &&
        url.codeUnitAt(2) == 0x74 &&
        url.codeUnitAt(3) == 0x70 &&
        allowedHosts == null &&
        !allowUserInfo &&
        (identical(allowedSchemes, defaultStrictSchemes) ||
            (allowedSchemes == null &&
                identical(blockedSchemes, defaultBlockedSchemes)))) {
      int authStart = 0;
      if (url.codeUnitAt(4) == 0x73 &&
          url.codeUnitAt(5) == 0x3A &&
          url.codeUnitAt(6) == 0x2F &&
          url.codeUnitAt(7) == 0x2F) {
        authStart = 8;
      } else if (url.codeUnitAt(4) == 0x3A &&
          url.codeUnitAt(5) == 0x2F &&
          url.codeUnitAt(6) == 0x2F) {
        authStart = 7;
      }
      if (authStart != 0) {
        bool inAuthority = true;
        bool clean = true;
        for (int i = authStart; i < rawLen; i++) {
          final int cu = url.codeUnitAt(i);
          if (cu <= 0x20 || cu >= 0x7F || cu == 0x5C) {
            clean = false;
            break;
          }
          if (inAuthority) {
            if (cu == 0x40) {
              return false;
            }
            if (cu == 0x2F || cu == 0x3F || cu == 0x23) {
              inAuthority = false;
            }
          }
        }
        if (clean) {
          return true;
        }
      }
    } else if (rawLen > 0) {
      final int c0 = url.codeUnitAt(0);
      if (c0 == 0x23) {
        if (allowFragments) {
          bool clean = true;
          for (int i = 1; i < rawLen; i++) {
            final int cu = url.codeUnitAt(i);
            if (cu <= 0x20 || cu >= 0x7F) {
              clean = false;
              break;
            }
          }
          if (clean) {
            return true;
          }
        }
      } else if (c0 > 0x20 &&
          c0 < 0x7F &&
          c0 != 0x5C &&
          allowRelative &&
          allowedHosts == null &&
          !(c0 == 0x2F && rawLen > 1 && url.codeUnitAt(1) == 0x2F)) {
        bool cleanRelative = true;
        for (int i = 0; i < rawLen; i++) {
          final int cu = url.codeUnitAt(i);
          if (cu <= 0x20 || cu >= 0x7F || cu == 0x3A || cu == 0x5C) {
            cleanRelative = false;
            break;
          }
        }
        if (cleanRelative) {
          return true;
        }
      }
    }

    return _isAllowedSlow(url);
  }

  @pragma('vm:never-inline')
  bool _isAllowedSlow(String url) {
    final String cleaned = stripControlAndWhitespaceForUrl(url);
    final int len = cleaned.length;
    if (len == 0) {
      return allowRelative;
    }
    if (cleaned.codeUnitAt(0) == 0x23) {
      return allowFragments;
    }
    if (allowDriveLetterPaths && _isDriveLetterPath(cleaned)) {
      return true;
    }

    final int colonIndex = _schemeColonIndex(cleaned);
    if (colonIndex < 0) {
      if (!allowRelative) {
        return false;
      }
      if (_startsWithAuthorityPrefix(cleaned)) {
        if (!allowProtocolRelative) {
          return false;
        }
        if (!allowUserInfo && _authorityHasUserInfoFrom(cleaned, 2)) {
          return false;
        }
        if (allowedHosts != null) {
          return _isAllowedHost(cleaned.substring(2));
        }
        return true;
      }
      return true;
    }

    if (colonIndex == 4 &&
        allowSafeImageDataUrls &&
        _equalsAsciiLowerLiteral(cleaned, 4, 'data') &&
        _safeImageDataPattern.hasMatch(cleaned)) {
      return true;
    }

    final Set<String>? allowed = allowedSchemes;
    if (allowed != null) {
      bool found = false;
      if (identical(allowed, defaultStrictSchemes)) {
        found =
            (colonIndex == 4 && _equalsAsciiLowerLiteral(cleaned, 4, 'http')) ||
            (colonIndex == 5 &&
                _equalsAsciiLowerLiteral(cleaned, 5, 'https')) ||
            (colonIndex == 6 && _equalsAsciiLowerLiteral(cleaned, 6, 'mailto'));
      } else {
        for (final String entry in allowed) {
          if (_equalsAsciiIgnoreCasePrefix(cleaned, colonIndex, entry)) {
            found = true;
            break;
          }
        }
      }
      if (!found) {
        return false;
      }
    } else {
      if (identical(blockedSchemes, defaultBlockedSchemes)) {
        final bool blocked =
            (colonIndex == 4 && _equalsAsciiLowerLiteral(cleaned, 4, 'data')) ||
            (colonIndex == 8 &&
                _equalsAsciiLowerLiteral(cleaned, 8, 'vbscript')) ||
            (colonIndex == 10 &&
                _equalsAsciiLowerLiteral(cleaned, 10, 'javascript'));
        if (blocked) {
          return false;
        }
      } else {
        for (final String entry in blockedSchemes) {
          if (_equalsAsciiIgnoreCasePrefix(cleaned, colonIndex, entry)) {
            return false;
          }
        }
      }
    }

    final int afterStart = colonIndex + 1;
    if (afterStart < len) {
      final int c0 = cleaned.codeUnitAt(afterStart);
      // Reject backslash authority differentials such as `https:\\evil` or
      // `https:/\evil` which browsers normalize to `https://evil`.
      if (c0 == 0x5C ||
          (c0 == 0x2F &&
              afterStart + 1 < len &&
              cleaned.codeUnitAt(afterStart + 1) == 0x5C)) {
        return false;
      }
      if (c0 == 0x2F &&
          afterStart + 1 < len &&
          cleaned.codeUnitAt(afterStart + 1) == 0x2F) {
        final int authStart = afterStart + 2;
        if (!allowUserInfo && _authorityHasUserInfoFrom(cleaned, authStart)) {
          return false;
        }
        if (allowedHosts != null) {
          return _isAllowedHost(cleaned.substring(authStart));
        }
      }
    }
    return true;
  }

  /// Returns [url] if permitted by this policy, or [fallback] otherwise.
  String sanitize(String url, {String fallback = ''}) {
    return isAllowed(url) ? url : fallback;
  }

  bool _authorityHasUserInfoFrom(String cleaned, int start) {
    for (int i = start; i < cleaned.length; i++) {
      final int cu = cleaned.codeUnitAt(i);
      if (cu == 0x40) {
        return true;
      }
      if (cu == 0x2F || cu == 0x5C || cu == 0x3F || cu == 0x23) {
        return false;
      }
    }
    return false;
  }

  bool _isAllowedHost(String authorityAndRest) {
    final Set<String>? hosts = allowedHosts;
    if (hosts == null) {
      return true;
    }
    int end = authorityAndRest.length;
    for (int i = 0; i < authorityAndRest.length; i++) {
      final int cu = authorityAndRest.codeUnitAt(i);
      if (cu == 0x2F || cu == 0x5C || cu == 0x3F || cu == 0x23) {
        end = i;
        break;
      }
    }
    String authority = authorityAndRest.substring(0, end);
    final int atIndex = authority.lastIndexOf('@');
    if (atIndex >= 0) {
      if (!allowUserInfo) {
        return false;
      }
      authority = authority.substring(atIndex + 1);
    }
    if (authority.startsWith('[')) {
      final int closeBracket = authority.indexOf(']');
      if (closeBracket > 0) {
        authority = authority.substring(0, closeBracket + 1);
      }
    } else {
      final int portColon = authority.indexOf(':');
      if (portColon >= 0) {
        authority = authority.substring(0, portColon);
      }
    }
    if (authority.isEmpty) {
      return false;
    }
    final String normalizedHost = authority.toLowerCase();
    for (final String allowed in hosts) {
      if (allowed.toLowerCase() == normalizedHost) {
        return true;
      }
    }
    return false;
  }

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is MarkdownUrlPolicy &&
          _normalizedSetEquals(blockedSchemes, other.blockedSchemes) &&
          _nullableNormalizedSetEquals(allowedSchemes, other.allowedSchemes) &&
          _nullableNormalizedSetEquals(allowedHosts, other.allowedHosts) &&
          allowRelative == other.allowRelative &&
          allowFragments == other.allowFragments &&
          allowSafeImageDataUrls == other.allowSafeImageDataUrls &&
          allowProtocolRelative == other.allowProtocolRelative &&
          allowUserInfo == other.allowUserInfo &&
          allowDriveLetterPaths == other.allowDriveLetterPaths;

  @override
  int get hashCode => Object.hash(
    _normalizedSetHash(blockedSchemes),
    allowedSchemes == null ? null : _normalizedSetHash(allowedSchemes!),
    allowedHosts == null ? null : _normalizedSetHash(allowedHosts!),
    allowRelative,
    allowFragments,
    allowSafeImageDataUrls,
    allowProtocolRelative,
    allowUserInfo,
    allowDriveLetterPaths,
  );

  /// Names every field [operator ==] compares, in the order it compares them.
  @override
  String toString() =>
      'MarkdownUrlPolicy('
      'blockedSchemes: $blockedSchemes, '
      'allowedSchemes: $allowedSchemes, '
      'allowedHosts: $allowedHosts, '
      'allowRelative: $allowRelative, '
      'allowFragments: $allowFragments, '
      'allowSafeImageDataUrls: $allowSafeImageDataUrls, '
      'allowProtocolRelative: $allowProtocolRelative, '
      'allowUserInfo: $allowUserInfo, '
      'allowDriveLetterPaths: $allowDriveLetterPaths)';
}

/// Returns whether [address] targets a remote or external URI destination
/// rather than an inline `data:` resource, `#fragment`, relative path, or
/// local Windows drive-letter path (`C:/...` or `C:\...` with a single
/// separator after `:`).
///
/// Strips ASCII/Unicode control, whitespace, and zero-width obfuscation
/// characters using the same normalisation as [MarkdownUrlPolicy] before
/// inspecting authority prefixes (`//`, `\\`, `/\`, `\/`) and RFC 3986 URI
/// schemes (`http:`, `https:`, `ftp:`, `smb:`, `file:`, single-letter
/// authority URIs such as `x://host`, and other non-`data:` schemes).
bool isRemoteImageAddress(String address) =>
    isStrippedRemoteImageAddress(stripControlAndWhitespaceForUrl(address));

/// [isRemoteImageAddress] for an address that
/// [stripControlAndWhitespaceForUrl] has already normalised.
///
/// The strip removes every code unit it matches in one pass and keeps the
/// rest, so stripping its own output returns that output unchanged; a caller
/// holding the stripped string skips the second scan.
bool isStrippedRemoteImageAddress(String normalized) {
  if (normalized.isEmpty || normalized.codeUnitAt(0) == 0x23) {
    return false;
  }
  if (_isDriveLetterPath(normalized)) {
    return false;
  }
  if (_startsWithAuthorityPrefix(normalized)) {
    return true;
  }
  final int colonIndex = _schemeColonIndex(normalized);
  if (colonIndex < 0) {
    return false;
  }
  if (colonIndex == 4 && _equalsAsciiLowerLiteral(normalized, 4, 'data')) {
    return false;
  }
  return true;
}

bool _isDriveLetterPath(String cleaned) {
  if (cleaned.length < 3 ||
      !_isAsciiAlpha(cleaned.codeUnitAt(0)) ||
      cleaned.codeUnitAt(1) != 0x3A) {
    return false;
  }
  final int sep = cleaned.codeUnitAt(2);
  if (sep != 0x2F && sep != 0x5C) {
    return false;
  }
  if (cleaned.length >= 4) {
    final int next = cleaned.codeUnitAt(3);
    if (next == 0x2F || next == 0x5C) {
      return false;
    }
  }
  return true;
}

/// Strips ASCII/Unicode control, whitespace, and invisible zero-width/bidi
/// format characters from [input] prior to URI scheme/authority inspection.
String stripControlAndWhitespaceForUrl(String input) {
  StringBuffer? out;
  int last = 0;
  for (int i = 0; i < input.length; i++) {
    final int cu = input.codeUnitAt(i);
    if (cu > 0x20 && cu < 0x7F) {
      continue;
    }
    if (_isStrippedUrlChar(cu)) {
      out ??= StringBuffer();
      if (i > last) {
        out.write(input.substring(last, i));
      }
      last = i + 1;
    }
  }
  if (out == null) {
    return input;
  }
  if (last < input.length) {
    out.write(input.substring(last));
  }
  return out.toString();
}

bool _isStrippedUrlChar(int cu) {
  if (cu <= 0x20 || cu == 0x7F) {
    return true;
  }
  if (cu < 0x80) {
    return false;
  }
  if ((cu >= 0x80 && cu <= 0x9F) ||
      cu == 0x00A0 ||
      cu == 0x00AD ||
      cu == 0x034F ||
      cu == 0x061C ||
      cu == 0x1680 ||
      cu == 0x180E ||
      (cu >= 0x2000 && cu <= 0x200F) ||
      (cu >= 0x2028 && cu <= 0x202F) ||
      cu == 0x205F ||
      (cu >= 0x2060 && cu <= 0x206F) ||
      cu == 0x3000 ||
      cu == 0xFEFF) {
    return true;
  }
  return false;
}

bool _startsWithAuthorityPrefix(String cleaned) {
  if (cleaned.length < 2) {
    return false;
  }
  final int c0 = cleaned.codeUnitAt(0);
  final int c1 = cleaned.codeUnitAt(1);
  return (c0 == 0x2F || c0 == 0x5C) && (c1 == 0x2F || c1 == 0x5C);
}

int _schemeColonIndex(String cleaned) {
  if (cleaned.isEmpty) {
    return -1;
  }
  final int first = cleaned.codeUnitAt(0);
  if (!_isAsciiAlpha(first)) {
    return -1;
  }
  for (int i = 1; i < cleaned.length; i++) {
    final int cu = cleaned.codeUnitAt(i);
    if (cu == 0x3A) {
      return i;
    }
    if (cu == 0x2F || cu == 0x5C || cu == 0x3F || cu == 0x23) {
      return -1;
    }
    if (!(_isAsciiAlpha(cu) ||
        (cu >= 0x30 && cu <= 0x39) ||
        cu == 0x2B ||
        cu == 0x2D ||
        cu == 0x2E)) {
      return -1;
    }
  }
  return -1;
}

bool _equalsAsciiLowerLiteral(String s, int prefixLen, String lowerLiteral) {
  for (int i = 0; i < prefixLen; i++) {
    int cu = s.codeUnitAt(i);
    if (cu >= 0x41 && cu <= 0x5A) {
      cu += 0x20;
    }
    if (cu != lowerLiteral.codeUnitAt(i)) {
      return false;
    }
  }
  return true;
}

bool _equalsAsciiIgnoreCasePrefix(String s, int prefixLen, String target) {
  if (target.length != prefixLen) {
    return false;
  }
  for (int i = 0; i < prefixLen; i++) {
    int a = s.codeUnitAt(i);
    if (a >= 0x41 && a <= 0x5A) {
      a += 0x20;
    }
    int b = target.codeUnitAt(i);
    if (b >= 0x41 && b <= 0x5A) {
      b += 0x20;
    }
    if (a != b) {
      return false;
    }
  }
  return true;
}

bool _isAsciiAlpha(int cu) =>
    (cu >= 0x41 && cu <= 0x5A) || (cu >= 0x61 && cu <= 0x7A);

bool _isAsciiAlnum(int cu) => _isAsciiAlpha(cu) || (cu >= 0x30 && cu <= 0x39);

bool _normalizedSetEquals(Set<String> a, Set<String> b) {
  if (identical(a, b)) {
    return true;
  }
  if (a.isEmpty && b.isEmpty) {
    return true;
  }
  final Set<String> normA = a.map((String e) => e.toLowerCase()).toSet();
  final Set<String> normB = b.map((String e) => e.toLowerCase()).toSet();
  if (normA.length != normB.length) {
    return false;
  }
  return normA.containsAll(normB);
}

bool _nullableNormalizedSetEquals(Set<String>? a, Set<String>? b) {
  if (a == null && b == null) {
    return true;
  }
  if (a == null || b == null) {
    return false;
  }
  return _normalizedSetEquals(a, b);
}

int _normalizedSetHash(Set<String> set) {
  return Object.hashAllUnordered(set.map((String e) => e.toLowerCase()));
}

/// Lowercase tag names escaped by the GFM `tagfilter` extension.
///
/// Every name is made of the ASCII letters `a` to `z`, which is what lets
/// [applyGfmTagFilter] and [applyResolvedGfmTagFilter] compare a name in
/// place by folding only `A` to `Z`.
const Set<String> gfmTagFilterNames = <String>{
  'title',
  'textarea',
  'style',
  'xmp',
  'iframe',
  'noembed',
  'noframes',
  'script',
  'plaintext',
};

/// Whether [codeUnit] terminates a GFM `tagfilter` tag name: a code unit up
/// to U+0020, `/` or `>`. The end of the text terminates a name as well.
bool isGfmTagFilterBoundaryCodeUnit(int codeUnit) =>
    codeUnit <= 0x20 || codeUnit == 0x2F || codeUnit == 0x3E;

/// [gfmTagFilterNames] grouped by first letter, `a` at index 0, so a scan
/// compares at one position only the names that start with its letter.
final List<List<String>> _gfmTagFilterNamesByInitial =
    _groupGfmTagFilterNames();

List<List<String>> _groupGfmTagFilterNames() {
  final List<List<String>> groups = List<List<String>>.generate(
    26,
    (_) => <String>[],
  );
  for (final String name in gfmTagFilterNames) {
    assert(
      name.isNotEmpty &&
          name.codeUnits.every((int c) => c >= 0x61 && c <= 0x7A),
      'a tag filter name is made of the ASCII letters a to z',
    );
    groups[name.codeUnitAt(0) - 0x61].add(name);
  }
  return groups;
}

/// Escapes GFM disallowed raw HTML opening tags (`<script`, `<style`, `<iframe`,
/// etc.) by replacing the leading `<` with `&lt;`.
///
/// A `<` is escaped when a name of [gfmTagFilterNames] follows it directly,
/// compared without regard to ASCII case (only `A` to `Z` fold, to `a` to
/// `z`), and that name ends the text or is followed by a code unit
/// [isGfmTagFilterBoundaryCodeUnit] accepts. Returns [html] itself when no
/// `<` is escaped.
String applyGfmTagFilter(String html) =>
    _escapeGfmFilteredTags(html, closingTags: false);

/// Escapes both opening and closing GFM disallowed raw HTML tags (`<script`,
/// `</script`, `<iframe`, `</iframe`, etc.) by replacing the leading `<` with
/// `&lt;` for resolved HTML blocks.
///
/// The rule is [applyGfmTagFilter]'s, with one `/` allowed between the `<`
/// and the name. Returns [html] itself when no `<` is escaped.
String applyResolvedGfmTagFilter(String html) =>
    _escapeGfmFilteredTags(html, closingTags: true);

/// The one scan behind [applyGfmTagFilter] and [applyResolvedGfmTagFilter]:
/// finds each `<`, skips one `/` after it when [closingTags] is set, and
/// escapes the `<` when [_startsGfmFilteredTagName] holds at the name. The
/// text is copied only from the first escaped `<` on.
String _escapeGfmFilteredTags(String html, {required bool closingTags}) {
  int lt = html.indexOf('<');
  if (lt < 0) {
    return html;
  }
  final int length = html.length;
  final List<List<String>> namesByInitial = _gfmTagFilterNamesByInitial;
  StringBuffer? out;
  int copied = 0;
  while (lt >= 0) {
    int nameStart = lt + 1;
    if (closingTags &&
        nameStart < length &&
        html.codeUnitAt(nameStart) == 0x2F) {
      nameStart++;
    }
    if (_startsGfmFilteredTagName(html, nameStart, namesByInitial)) {
      out ??= StringBuffer();
      if (lt > copied) {
        out.write(html.substring(copied, lt));
      }
      out.write('&lt;');
      copied = lt + 1;
    }
    lt = html.indexOf('<', lt + 1);
  }
  if (out == null) {
    return html;
  }
  if (copied < length) {
    out.write(html.substring(copied));
  }
  return out.toString();
}

/// Whether a name of [gfmTagFilterNames] starts at [start] in [html], by
/// the rule [applyGfmTagFilter] states: the one test of a filtered name,
/// which the export's filter and the HTML tokenizer read.
bool startsGfmFilteredTagName(String html, int start) =>
    _startsGfmFilteredTagName(html, start, _gfmTagFilterNamesByInitial);

/// Whether a filtered tag name starts at [start] in [html], by the rule
/// [applyGfmTagFilter] states.
///
/// `cu | 0x20` equals a lowercase ASCII letter only when `cu` is that letter
/// or its uppercase form, so no other code unit folds.
bool _startsGfmFilteredTagName(
  String html,
  int start,
  List<List<String>> namesByInitial,
) {
  final int length = html.length;
  if (start >= length) {
    return false;
  }
  final int initial = (html.codeUnitAt(start) | 0x20) - 0x61;
  if (initial < 0 || initial >= 26) {
    return false;
  }
  for (final String name in namesByInitial[initial]) {
    final int nameLength = name.length;
    final int end = start + nameLength;
    if (end > length) {
      continue;
    }
    int k = 1;
    while (k < nameLength &&
        (html.codeUnitAt(start + k) | 0x20) == name.codeUnitAt(k)) {
      k++;
    }
    if (k == nameLength &&
        (end == length ||
            isGfmTagFilterBoundaryCodeUnit(html.codeUnitAt(end)))) {
      return true;
    }
  }
  return false;
}

const Set<String> _allowedHtmlTags = <String>{
  'a',
  'abbr',
  'acronym',
  'address',
  'article',
  'aside',
  'b',
  'bdi',
  'bdo',
  'big',
  'blockquote',
  'br',
  'caption',
  'center',
  'cite',
  'code',
  'col',
  'colgroup',
  'data',
  'dd',
  'del',
  'details',
  'dfn',
  'dir',
  'div',
  'dl',
  'dt',
  'em',
  'figcaption',
  'figure',
  'font',
  'footer',
  'h1',
  'h2',
  'h3',
  'h4',
  'h5',
  'h6',
  'header',
  'hgroup',
  'hr',
  'i',
  'img',
  'ins',
  'kbd',
  'li',
  'main',
  'mark',
  'menu',
  'nav',
  'ol',
  'p',
  'picture',
  'pre',
  'q',
  'rp',
  'rt',
  'ruby',
  's',
  'samp',
  'search',
  'section',
  'small',
  'source',
  'span',
  'strike',
  'strong',
  'sub',
  'summary',
  'sup',
  'table',
  'tbody',
  'td',
  'tfoot',
  'th',
  'thead',
  'time',
  'tr',
  'tt',
  'u',
  'ul',
  'var',
  'wbr',
};

const Set<String> _rawTextSubtreeStripElements = <String>{
  'script',
  'style',
  'iframe',
  'noembed',
  'noframes',
  'noscript',
  'title',
  'textarea',
  'xmp',
};

const Set<String> _containerSubtreeStripElements = <String>{
  'svg',
  'math',
  'template',
  'object',
  'applet',
  'form',
  'frameset',
};

const Set<String> _singleUrlAttributes = <String>{
  'href',
  'src',
  'background',
  'cite',
  'longdesc',
  'poster',
  'action',
  'formaction',
  'xlink:href',
};

const Set<String> _blockedAttributes = <String>{
  'srcdoc',
  'http-equiv',
  'formaction',
  'dynsrc',
  'lowsrc',
  'xmlns',
};

/// Sanitizes raw HTML strings in linear time using an HTML5-style state-machine
/// tokenizer and strict allowlist, stripping unsafe elements/subtrees
/// (`<script>`, `<style>`, `<iframe>`, `<object>`, `<embed>`, `<svg>`, `<math>`,
/// `<noscript>`, `<template>`, `<form>`, `<meta>`, etc.), `on*` event handlers,
/// `srcdoc`, unsafe CSS `url(...)`/`expression(...)`, and disallowed URI
/// attributes according to [urlPolicy] (and [imageUrlPolicy] on `<img>` and
/// `<source>` elements when provided).
String sanitizeRawHtml(
  String html,
  MarkdownUrlPolicy urlPolicy, {
  MarkdownUrlPolicy? imageUrlPolicy,
  MarkdownLinkFilter? linkFilter,
}) {
  if (html.isEmpty || !html.contains('<')) {
    return html;
  }
  final MarkdownUrlPolicy effectiveImagePolicy = imageUrlPolicy ?? urlPolicy;

  final StringBuffer out = StringBuffer();
  final int len = html.length;
  int i = 0;

  while (i < len) {
    final int lt = html.indexOf('<', i);
    if (lt == -1) {
      out.write(html.substring(i));
      break;
    }
    if (lt > i) {
      out.write(html.substring(i, lt));
    }

    if (lt + 1 >= len) {
      out.write('&lt;');
      break;
    }

    final int nextCu = html.codeUnitAt(lt + 1);

    // 1. HTML comments `<!-- ... -->` (plus short `<!-->`, `<!--->`) and
    // declarations `<!...>`.
    if (nextCu == 0x21) {
      if (html.startsWith('<!--', lt)) {
        if (html.startsWith('<!-->', lt)) {
          i = lt + 5;
          continue;
        }
        if (html.startsWith('<!--->', lt)) {
          i = lt + 6;
          continue;
        }
        final int end = html.indexOf('-->', lt + 4);
        if (end == -1) {
          i = len;
        } else {
          i = end + 3;
        }
        continue;
      }
      if (html.startsWith('<![CDATA[', lt)) {
        final int end = html.indexOf(']]>', lt + 9);
        i = end == -1 ? len : end + 3;
        continue;
      }
      final int end = html.indexOf('>', lt + 2);
      i = end == -1 ? len : end + 1;
      continue;
    }

    // 2. Processing instructions `<? ... ?>`.
    if (nextCu == 0x3F) {
      final int end = html.indexOf('?>', lt + 2);
      i = end == -1 ? len : end + 2;
      continue;
    }

    // 3. Closing tag `</tagname ...>`.
    if (nextCu == 0x2F) {
      if (lt + 2 >= len || !_isAsciiAlpha(html.codeUnitAt(lt + 2))) {
        out.write('&lt;');
        i = lt + 1;
        continue;
      }
      int pos = lt + 2;
      while (pos < len && _isTagNameChar(html.codeUnitAt(pos))) {
        pos++;
      }
      final String lowerTag = html.substring(lt + 2, pos).toLowerCase();
      final _ParsedTagTail? tail = _scanTagAttributesToClose(
        html,
        pos,
        collectAttrs: false,
      );
      if (tail == null) {
        // Unclosed tag at EOF: drop safely in O(1) without rescanning.
        i = len;
        continue;
      }
      if (_allowedHtmlTags.contains(lowerTag)) {
        out
          ..write('</')
          ..write(lowerTag)
          ..write('>');
      }
      i = tail.nextIndex;
      continue;
    }

    // 4. Opening tag `<tagname ...>`.
    if (!_isAsciiAlpha(nextCu)) {
      out.write('&lt;');
      i = lt + 1;
      continue;
    }

    int pos = lt + 1;
    while (pos < len && _isTagNameChar(html.codeUnitAt(pos))) {
      pos++;
    }
    final String lowerTag = html.substring(lt + 1, pos).toLowerCase();
    final bool isAllowedTag = _allowedHtmlTags.contains(lowerTag);
    final _ParsedTagTail? tail = _scanTagAttributesToClose(
      html,
      pos,
      collectAttrs: isAllowedTag,
    );
    if (tail == null) {
      // Unclosed tag at EOF: drop safely.
      i = len;
      continue;
    }
    i = tail.nextIndex;

    if (lowerTag == 'plaintext') {
      // `<plaintext>` consumes everything until EOF.
      i = len;
      continue;
    }
    if (_rawTextSubtreeStripElements.contains(lowerTag)) {
      i = _skipUntilRawTextClose(html, i, lowerTag);
      continue;
    }
    if (_containerSubtreeStripElements.contains(lowerTag)) {
      if (!(tail.selfClosing && (lowerTag == 'svg' || lowerTag == 'math'))) {
        i = _skipUntilContainerClose(html, i, lowerTag);
      }
      continue;
    }
    if (!isAllowedTag) {
      // Strip non-allowlisted tags (e.g. <meta>, <base>, <link>, <embed>).
      continue;
    }

    out
      ..write('<')
      ..write(lowerTag);

    if (tail.attrs.isNotEmpty) {
      final Set<String> seenAttrs = <String>{};
      for (final _RawHtmlAttr attr in tail.attrs) {
        final String lowerName = attr.name.toLowerCase();
        if (!seenAttrs.add(lowerName)) {
          continue;
        }
        if (lowerName.startsWith('on') ||
            _blockedAttributes.contains(lowerName)) {
          continue;
        }
        if (!_isSafeAttrName(lowerName)) {
          continue;
        }
        final String? rawValue = attr.value;
        if (rawValue == null) {
          out
            ..write(' ')
            ..write(lowerName);
          continue;
        }
        final String decoded = decodeRawHtmlEntities(
          rawValue,
          HtmlTokenProfile.legacy,
          attribute: true,
        );
        if (lowerName == 'style') {
          if (!_isSafeInlineStyle(decoded, urlPolicy)) {
            continue;
          }
        } else if (_singleUrlAttributes.contains(lowerName)) {
          final MarkdownUrlPolicy attrPolicy =
              (lowerTag == 'img' || lowerTag == 'source') &&
                  (lowerName == 'src' || lowerName == 'longdesc')
              ? effectiveImagePolicy
              : urlPolicy;
          if (decoded.trim().isEmpty ||
              !attrPolicy.isAllowed(decoded) ||
              (lowerName == 'href' &&
                  linkFilter != null &&
                  !linkFilter(decoded.trim()))) {
            continue;
          }
        } else if (lowerName == 'srcset') {
          final MarkdownUrlPolicy srcsetPolicy =
              (lowerTag == 'img' || lowerTag == 'source')
              ? effectiveImagePolicy
              : urlPolicy;
          if (!isAllowedSrcset(decoded, srcsetPolicy)) {
            continue;
          }
        } else if (lowerName == 'ping') {
          if (!_isAllowedPing(decoded, urlPolicy)) {
            continue;
          }
        }
        out
          ..write(' ')
          ..write(lowerName)
          ..write('="');
        writeEscapedHtml(out, decoded);
        out.write('"');
      }
    }

    out.write(tail.selfClosing ? ' />' : '>');
  }

  return out.toString();
}

/// Ensures [id] carries GitHub's `user-content-` anchor prefix without
/// duplicating an existing prefix.
String ensureUserContentPrefix(String id) =>
    ensureIdPrefix(id, userContentIdPrefix);

/// GitHub's anchor namespace prefix.
const String userContentIdPrefix = 'user-content-';

/// Ensures [id] starts with [prefix] without duplicating an existing prefix.
/// An empty [prefix] leaves [id] unchanged.
String ensureIdPrefix(String id, String prefix) =>
    id.startsWith(prefix) ? id : '$prefix$id';

/// Whether author `id` and `name` values are lowercased for [resolveHtml] and
/// [headingSlugStyle]: raw HTML is resolved and anchors use
/// [MarkdownSlugStyle.github].
///
/// Every other combination keeps an author id's case.
bool lowercasesAuthorIdsFor({
  required bool resolveHtml,
  required MarkdownSlugStyle headingSlugStyle,
}) => resolveHtml && headingSlugStyle == MarkdownSlugStyle.github;

/// Whether [o] lowercases author `id` and `name` values, as GitHub writes
/// them: raw HTML is resolved ([MarkdownOptions.resolveHtml]) and anchors
/// are named as GitHub names them ([MarkdownSlugStyle.github]), which
/// [MarkdownOptions.github] and [MarkdownOptions.githubComment] both set.
///
/// Every other option set keeps an author id's case.
bool lowercasesAuthorIds(MarkdownOptions o) => lowercasesAuthorIdsFor(
  resolveHtml: o.resolveHtml,
  headingSlugStyle: o.headingSlugStyle,
);

/// The anchor an author `id` or `name` attribute [value] names under
/// `resolveHtml`, before any id prefix is added.
///
/// [value] is the attribute value as the tag reader gives it, already
/// decoded; it is not decoded again. Each control character is written as
/// [replaceGithubControlCharacters] writes it, ASCII whitespace is trimmed
/// from both ends, and, when [lowercase] holds (see
/// [lowercasesAuthorIds]), the value is lowercased with full Unicode case
/// mapping that gives the same result on every platform: U+0130 becomes
/// U+0069 U+0307 and U+03A3 becomes U+03C3 in every position, with no
/// final-sigma form, as GitHub writes them. With [controlFree], [value] comes
/// from a document whose normalized source has no control site
/// ([firstGithubControlSite]), so it holds no character to replace and the
/// replacement is not run.
String githubAuthorIdOf(
  String value, {
  required bool lowercase,
  bool controlFree = false,
}) {
  final String trimmed = _trimAsciiWhitespace(
    controlFree ? value : replaceGithubControlCharacters(value),
  );
  return lowercase ? _githubLowercase(trimmed) : trimmed;
}

String _trimAsciiWhitespace(String s) {
  int start = 0;
  int end = s.length;
  while (start < end && isHtmlAsciiWhitespace(s.codeUnitAt(start))) {
    start++;
  }
  while (end > start && isHtmlAsciiWhitespace(s.codeUnitAt(end - 1))) {
    end--;
  }
  return start == 0 && end == s.length ? s : s.substring(start, end);
}

/// [s] lowercased with full Unicode case mapping. `String.toLowerCase`
/// differs by platform on two characters, so they are mapped first: the VM
/// maps U+0130 to `i` alone, and the web gives U+03A3 its final form at the
/// end of a word.
String _githubLowercase(String s) {
  String mapped = s;
  if (mapped.contains('İ')) {
    mapped = mapped.replaceAll('İ', 'i̇');
  }
  if (mapped.contains('Σ')) {
    mapped = mapped.replaceAll('Σ', 'σ');
  }
  return mapped.toLowerCase();
}

/// Whether an `<img>` whose decoded `src` is [decodedSrc] keeps `src` with
/// an empty value, as GitHub writes it: a `src` holding a tab (U+0009) gives
/// no image address, while a tab in `href` is kept.
bool githubDropsImageSource(String decodedSrc) => decodedSrc.contains('\t');

/// Whether an attribute named [name] (lowercase) holds a URL, whose value
/// [githubHtmlUrlAttributeValue] filters.
bool isGithubHtmlUrlAttribute(String name) => switch (name) {
  'href' || 'cite' || 'src' || 'longdesc' || 'poster' || 'srcset' => true,
  _ => false,
};

/// The value a URL attribute named [name] (lowercase, one for which
/// [isGithubHtmlUrlAttribute] holds) of an element named [tag] keeps after
/// GitHub's sanitizer, from its decoded value [decoded], or `null` when the
/// attribute is dropped: the one rule the HTML export and the tree
/// sanitizer both read.
///
/// The value is kept as written, white space included, and an empty value
/// is kept (`<a href="">`). Under [sanitizeUrls], `href` and `cite` go
/// through [urlPolicy] and the image attributes (`src`, `longdesc`,
/// `poster`) through [imagePolicy], a `srcset` candidate by candidate
/// ([isAllowedSrcset]), and a value whose scheme reads only once white space
/// or control characters are stripped from it (` https://e.com`,
/// `java\tscript:x`) is dropped, as GitHub reads a scheme as written. An
/// `href` that [linkFilter] refuses is dropped whatever [sanitizeUrls]
/// says; the filter reads the value with its white space trimmed, the
/// address a browser resolves. An `img`'s `src` that is kept loses its
/// leading ASCII white space, and keeps the attribute with an empty value
/// when it is then empty or holds a tab ([githubDropsImageSource]), as
/// GitHub writes `src=""`.
String? githubHtmlUrlAttributeValue(
  String tag,
  String name,
  String decoded, {
  required bool sanitizeUrls,
  required MarkdownUrlPolicy urlPolicy,
  required MarkdownUrlPolicy imagePolicy,
  MarkdownLinkFilter? linkFilter,
}) {
  if (sanitizeUrls) {
    final bool allowed = switch (name) {
      'href' || 'cite' => urlPolicy.isAllowed(decoded),
      'srcset' => isAllowedSrcset(decoded, imagePolicy),
      _ => imagePolicy.isAllowed(decoded),
    };
    if (!allowed ||
        (name != 'srcset' && _githubSchemeReadsOnlyStripped(decoded))) {
      return null;
    }
  }
  if (name == 'href' && linkFilter != null && !linkFilter(decoded.trim())) {
    return null;
  }
  if (tag == 'img' && name == 'src') {
    final String src = _trimLeadingAsciiWhitespace(decoded);
    return src.isEmpty || githubDropsImageSource(src) ? '' : src;
  }
  return decoded;
}

/// Whether [value] has a URI scheme only once white space and control
/// characters are stripped from it ([stripControlAndWhitespaceForUrl]), as
/// ` https://e.com` and `java\tscript:x` do: GitHub reads the scheme of a
/// URL attribute as written, so such a value names no scheme it allows.
bool _githubSchemeReadsOnlyStripped(String value) =>
    _schemeColonIndex(value) < 0 &&
    _schemeColonIndex(stripControlAndWhitespaceForUrl(value)) >= 0;

String _trimLeadingAsciiWhitespace(String s) {
  int start = 0;
  while (start < s.length && isHtmlAsciiWhitespace(s.codeUnitAt(start))) {
    start++;
  }
  return start == 0 ? s : s.substring(start);
}

const Set<String> _githubAllowedHtmlTags = <String>{
  'h1',
  'h2',
  'h3',
  'h4',
  'h5',
  'h6',
  'br',
  'b',
  'i',
  'strong',
  'em',
  'a',
  'pre',
  'code',
  'img',
  'tt',
  'div',
  'ins',
  'del',
  'sup',
  'sub',
  'p',
  'ol',
  'ul',
  'table',
  'thead',
  'tbody',
  'tfoot',
  'blockquote',
  'dl',
  'dt',
  'dd',
  'kbd',
  'q',
  'samp',
  'var',
  'hr',
  'ruby',
  'rt',
  'rp',
  'li',
  'tr',
  'td',
  'th',
  's',
  'strike',
  'summary',
  'details',
  'span',
  'picture',
  'source',
};

/// Phrasing tags [MarkdownHtmlTagSet.engine] keeps beyond GitHub's tag
/// allowlist: in paragraphs, headings and table cells, in resolved HTML
/// blocks, and in the HTML export.
const Set<String> engineHtmlPhrasingTags = <String>{
  'abbr',
  'cite',
  'dfn',
  'mark',
  'small',
  'u',
};

/// Block tags [MarkdownHtmlTagSet.engine] keeps beyond GitHub's tag
/// allowlist, in resolved HTML blocks and in the HTML export.
const Set<String> engineHtmlBlockTags = <String>{
  'caption',
  'center',
  'figure',
  'figcaption',
};

/// Tags the HTML export keeps under [MarkdownHtmlTagSet.engine].
const Set<String> _engineResolvedHtmlTags = <String>{
  ..._githubAllowedHtmlTags,
  ...engineHtmlPhrasingTags,
  ...engineHtmlBlockTags,
};

/// Returns the allowed lowercase HTML tag set for [tagSet] under `resolveHtml`.
Set<String> resolvedHtmlAllowedTags(MarkdownHtmlTagSet tagSet) =>
    tagSet == MarkdownHtmlTagSet.engine
    ? _engineResolvedHtmlTags
    : _githubAllowedHtmlTags;

/// Whether [lowerTag] is kept by the active resolved-HTML tag allowlist for
/// [tagSet].
bool isResolvedHtmlTagAllowed(String lowerTag, MarkdownHtmlTagSet tagSet) =>
    resolvedHtmlAllowedTags(tagSet).contains(lowerTag);

/// Whether [o] keeps the element [tag] (lowercase) when it builds the AST
/// from raw HTML.
///
/// With [MarkdownOptions.resolveHtml] off every element is kept. With it on,
/// the tag set's allowlist decides ([isResolvedHtmlTagAllowed]), the rule the
/// HTML export filters by, so the AST and the export keep the same elements:
/// under [MarkdownHtmlTagSet.github] a `<figure>`, `<figcaption>` or
/// `<center>` is dropped and its content kept in its place, with the
/// element's attributes, `align` included, dropped with it.
bool keepsHtmlElement(MarkdownOptions o, String tag) =>
    !o.resolveHtml || isResolvedHtmlTagAllowed(tag, o.htmlTagSet);

/// Whether the block parser folds Markdown written between `<figure>` and
/// `</figure>` lines into a figure.
///
/// With [MarkdownOptions.resolveHtml] on the tag set decides
/// ([keepsHtmlElement]) and [MarkdownOptions.figureBlocks] has no effect; with
/// it off [MarkdownOptions.figureBlocks] decides.
bool foldsFigureContainers(MarkdownOptions o) =>
    o.resolveHtml ? keepsHtmlElement(o, 'figure') : o.figureBlocks;

/// The HTML facts that separate the GitHub surfaces, one row per
/// [MarkdownGithubSurface]; the only code that reads the enum.
///
/// - `autolinksRawHtmlText`: whether GFM extended autolinks are linked in the
///   text of raw HTML when [MarkdownOptions.gfmAutolinks] is `true`.
/// - `feedsFinalNewline`: whether the final newline of the rendered Markdown
///   reaches the HTML stage. Nothing reads it yet.
/// - `removesVideo`: whether a `<video>` element is removed together with
///   its content, as the file view removes it; the comment surface keeps
///   it, with its fallback content. [htmlRemovesWithContent] reads it.
@pragma('vm:prefer-inline')
({bool autolinksRawHtmlText, bool feedsFinalNewline, bool removesVideo})
githubSurfaceFacts(MarkdownGithubSurface surface) => switch (surface) {
  MarkdownGithubSurface.fileView => const (
    autolinksRawHtmlText: true,
    feedsFinalNewline: true,
    removesVideo: true,
  ),
  MarkdownGithubSurface.comment => const (
    autolinksRawHtmlText: false,
    feedsFinalNewline: false,
    removesVideo: false,
  ),
};

/// The tag ids of the elements removed together with their content under
/// every surface: the GFM tag filter's names ([gfmTagFilterNames]), which
/// GitHub always escapes and which reach the tree only with the filter off.
final Set<int> _removedWithContentTagIds = <int>{
  for (final String name in gfmTagFilterNames) htmlModelTagIdOf(name),
};

/// The tag id of `video`, which the file view removes together with its
/// content (`removesVideo` of [githubSurfaceFacts]).
final int _videoTagId = htmlModelTagIdOf('video');

/// Whether the element whose tag id is [tagId] is removed together with its
/// content, under [surface] or, when it is `null`, where no surface
/// applies: the one answer the HTML tree builder reads for an element past
/// a depth bound.
///
/// The set, by member:
/// - `script`, `style`, `iframe`, `title`, `textarea`, `xmp`, `noembed`,
///   `noframes`, `plaintext`: the GFM tag filter's names, which GitHub
///   always escapes, removed with their content when the filter is off;
/// - `video`: removed with its content by the file view (`removesVideo`).
///
/// No other element is: GitHub drops `applet`, `audio`, `button`, `form`,
/// `noscript`, `object`, `option`, `select`, `svg` and `template` as tags and
/// keeps their content, under both surfaces.
///
/// [tagId] names the element in any namespace: an SVG or MathML element
/// named like a member (an SVG `script`, `style` or `title`) is removed with
/// its content too, as the tag filter, which matches names, escapes it, and
/// as a browser runs an SVG `script`.
bool htmlRemovesWithContent(int tagId, MarkdownGithubSurface? surface) =>
    _removedWithContentTagIds.contains(tagId) ||
    (tagId == _videoTagId &&
        surface != null &&
        githubSurfaceFacts(surface).removesVideo);

/// [tree] filtered in place as GitHub's sanitizer filters the tree its
/// HTML parser builds, under [tagSet]'s allowlist and [surface]: the tree
/// returned holds [tree]'s root and nodes, and its
/// [HtmlTree.filteredElements] says whether an element was unwrapped or
/// removed, its [HtmlTree.replayCanChange] whether one was where a second
/// reading of the tree can place a node elsewhere.
///
/// - An element [htmlRemovesWithContent] names under [surface] is removed
///   with its content.
/// - An element outside [resolvedHtmlAllowedTags] of [tagSet] is unwrapped:
///   its children take its place. A `template`'s children are its contents,
///   so they stay in its place too. Under [MarkdownGithubSurface.comment] a
///   `video` is kept (the file view removes it), with its `src` and
///   `controls` attributes alone.
/// - Under [joinTexts], two texts a removal or an unwrap brings together
///   are joined into the first ([joinHtmlTexts]), as the builder joins a
///   run to the text before it when it reads the tree again. Without it
///   they stay two texts, as GitHub's sanitizer leaves the last tree: the
///   filter after a second reading takes `false`.
/// - Attributes are filtered after the tree is built, through
///   [isGithubAllowedHtmlAttr], so a `class` or `style` is gone before any
///   reader sees the tree. A URL attribute ([isGithubHtmlUrlAttribute]) takes
///   the value [githubHtmlUrlAttributeValue] gives its decoded value under
///   [options]' URL policies, the rule the HTML export reads too, and is
///   dropped where that gives none. An `id` or `name` stays as read: its
///   value is converted where it is read, and its prefix written by the
///   export. An element whose attributes all stay keeps its list.
/// - An `a` left with none of `href`, `name` and `id` is unwrapped, as
///   GitHub keeps `<a id>` and unwraps `<a title>`.
/// - The marker of a tag met past an HTML depth bound is filtered as an
///   element of its tag: dropped where its tag is unwrapped, its attributes
///   filtered by the same rules otherwise.
///
/// [options] is read for its URL policies alone ([MarkdownOptions.sanitizeUrls],
/// [MarkdownOptions.urlPolicy], [MarkdownOptions.effectiveImageUrlPolicy]).
/// Sanitizing is idempotent: sanitizing a tree this returns changes
/// nothing.
HtmlTree sanitizeHtmlTree(
  HtmlTree tree, {
  required MarkdownHtmlTagSet tagSet,
  required MarkdownGithubSurface surface,
  required MarkdownOptions options,
  bool joinTexts = true,
}) {
  final _HtmlTreeSanitizer sanitizer = _HtmlTreeSanitizer(
    tree.names,
    allowedTags: resolvedHtmlAllowedTags(tagSet),
    allowedModelTags: _allowedModelTagsOf(tagSet),
    surface: surface,
    joinTexts: joinTexts,
    options: options,
  );
  final HtmlElement root = tree.root;
  sanitizer.filterChildren(root);
  return HtmlTree.derived(
    root,
    tree.names,
    repairs: tree.repairs,
    filteredElements: sanitizer.filtered,
    replayCanChange: sanitizer.replayCanChange,
  );
}

/// [element] with no children and [attrs] in place of its attributes, at
/// its offsets and lines.
HtmlElement _copyOfElement(HtmlElement element, List<HtmlAttribute> attrs) =>
    HtmlElement(
      element.tagId,
      attrs,
      namespace: element.namespace,
      literalStart: element.literalStart,
      literalEnd: element.literalEnd,
      startLineDelta: element.startLineDelta,
      endLineDelta: element.endLineDelta,
    );

/// Whether [tagSet] allows each element of the element model, by tag id
/// ([isHtmlModelTagId]): the answers of [resolvedHtmlAllowedTags] the
/// sanitizer reads in place of a lookup of the element's name.
List<bool> _allowedModelTagsOf(MarkdownHtmlTagSet tagSet) =>
    tagSet == MarkdownHtmlTagSet.engine
    ? _engineAllowedModelTags
    : _githubAllowedModelTags;

final List<bool> _engineAllowedModelTags = _allowedModelTags(
  MarkdownHtmlTagSet.engine,
);
final List<bool> _githubAllowedModelTags = _allowedModelTags(
  MarkdownHtmlTagSet.github,
);

List<bool> _allowedModelTags(MarkdownHtmlTagSet tagSet) {
  final Set<String> allowed = resolvedHtmlAllowedTags(tagSet);
  final HtmlTagNames names = HtmlTagNames();
  final List<bool> table = <bool>[];
  for (int tagId = 0; isHtmlModelTagId(tagId); tagId++) {
    table.add(allowed.contains(names.nameOf(tagId)));
  }
  return List<bool>.unmodifiable(table);
}

/// [name] lowercased as [String.toLowerCase] lowercases it, read without a
/// copy when it holds no ASCII capital and no code unit past ASCII, as the
/// names the tokenizer reads into an HTML element do.
String _lowercased(String name) {
  for (int i = 0; i < name.length; i++) {
    final int cu = name.codeUnitAt(i);
    if (cu >= 0x80 || (cu >= 0x41 && cu <= 0x5A)) {
      return name.toLowerCase();
    }
  }
  return name;
}

/// One run of [sanitizeHtmlTree].
final class _HtmlTreeSanitizer {
  _HtmlTreeSanitizer(
    this.names, {
    required this.allowedTags,
    required this.allowedModelTags,
    required this.surface,
    required this.joinTexts,
    required MarkdownOptions options,
  }) : sanitizeUrls = options.sanitizeUrls,
       urlPolicy = options.urlPolicy,
       imagePolicy = options.effectiveImageUrlPolicy;

  final HtmlTagNames names;
  final Set<String> allowedTags;

  /// [allowedTags]' answer for each element of the element model, by tag
  /// id.
  final List<bool> allowedModelTags;
  final MarkdownGithubSurface surface;

  /// Whether texts a filter brings together are joined
  /// ([sanitizeHtmlTree]'s `joinTexts`).
  final bool joinTexts;
  final bool sanitizeUrls;
  final MarkdownUrlPolicy urlPolicy;
  final MarkdownUrlPolicy imagePolicy;

  /// Whether an element was unwrapped or removed, or a marker dropped.
  bool filtered = false;

  /// Whether a filter can change where a second reading of the tree places
  /// a node ([HtmlTree.replayCanChange]).
  bool replayCanChange = false;

  /// Filters the children of [parent] in place: each node kept stays, a
  /// removed one goes, an unwrapped one gives way to its filtered children,
  /// and texts brought together are joined under [joinTexts]. The list is rewritten only
  /// when a node goes or gives way.
  void filterChildren(HtmlElement parent) {
    final List<HtmlNode> nodes = parent.children;
    List<HtmlNode>? out;
    for (int i = 0; i < nodes.length; i++) {
      final HtmlNode node = nodes[i];
      switch (node) {
        case HtmlText():
          if (out != null) {
            _keep(out, node);
          }
        case HtmlElement():
          final int tagId = node.tagId;
          if (htmlRemovesWithContent(tagId, surface)) {
            filtered = true;
            out ??= nodes.sublist(0, i);
            continue;
          }
          final String tag = _lowerNameOf(tagId);
          if (_keeps(tagId, tag)) {
            final List<HtmlAttribute> attrs = _attributes(tag, node.attrs);
            if (tag != 'a' || _holdsAnchorAttribute(attrs)) {
              node.attrs = attrs;
              filterChildren(node);
              if (out != null) {
                out.add(node);
              }
              continue;
            }
            // An `a` is a formatting element: the builder reconstructs
            // and adopts it, so its absence can move what follows.
            replayCanChange = true;
          }
          filtered = true;
          filterChildren(node);
          if (!replayCanChange && htmlUnwrapCanMoveNodes(node, parent)) {
            replayCanChange = true;
          }
          out ??= nodes.sublist(0, i);
          for (final HtmlNode child in node.children) {
            _keep(out, child);
          }
        default:
          final ({bool isEnd, int tagId, List<HtmlAttribute> attrs}) marker =
              htmlSkippedTagOf(node)!;
          final int tagId = marker.tagId;
          final String tag = _lowerNameOf(tagId);
          if (htmlRemovesWithContent(tagId, surface) || !_keeps(tagId, tag)) {
            filtered = true;
            replayCanChange = true;
            out ??= nodes.sublist(0, i);
            continue;
          }
          final List<HtmlAttribute> attrs = marker.isEnd
              ? (marker.attrs.isEmpty ? marker.attrs : const <HtmlAttribute>[])
              : _attributes(tag, marker.attrs);
          final HtmlNode kept = identical(attrs, marker.attrs)
              ? node
              : copyHtmlSkippedTag(node, attrs);
          if (out != null) {
            out.add(kept);
          } else if (!identical(kept, node)) {
            nodes[i] = kept;
          }
      }
    }
    if (out != null) {
      nodes
        ..clear()
        ..addAll(out);
    }
  }

  /// Appends [node] to [out], joined to the text before it when both are
  /// texts and [joinTexts] holds.
  void _keep(List<HtmlNode> out, HtmlNode node) {
    if (joinTexts && node is HtmlText && out.isNotEmpty) {
      final HtmlNode last = out.last;
      if (last is HtmlText) {
        joinHtmlTexts(last, node);
        return;
      }
    }
    out.add(node);
  }

  /// The name of the element of [tagId], lowercased as the allowlists are
  /// written (an SVG element's adjusted name, `foreignObject`, among them).
  String _lowerNameOf(int tagId) => isHtmlModelTagId(tagId)
      ? names.nameOf(tagId)
      : _lowercased(names.nameOf(tagId));

  /// Whether an element of [tagId], named [tag], that is not removed stays:
  /// the tag set allows it, or it is a `video`, which only the file view
  /// removes.
  bool _keeps(int tagId, String tag) =>
      (isHtmlModelTagId(tagId)
          ? allowedModelTags[tagId]
          : allowedTags.contains(tag)) ||
      tagId == _videoTagId;

  /// Whether [attrs], an `a`'s filtered attributes, hold an `href`, a
  /// `name` or an `id`, which keep the `a` in GitHub's tree.
  static bool _holdsAnchorAttribute(List<HtmlAttribute> attrs) {
    for (final HtmlAttribute attribute in attrs) {
      if (attribute.name == 'href' ||
          attribute.name == 'name' ||
          attribute.name == 'id') {
        return true;
      }
    }
    return false;
  }

  /// [attrs] of an element named [tag], filtered: the allowed ones, each
  /// URL through its policy; [attrs] itself when every one stays as it is.
  List<HtmlAttribute> _attributes(String tag, List<HtmlAttribute> attrs) {
    if (attrs.isEmpty) {
      return attrs;
    }
    List<HtmlAttribute>? kept;
    for (int i = 0; i < attrs.length; i++) {
      final HtmlAttribute attribute = attrs[i];
      final HtmlAttribute? filtered = _attribute(tag, attribute);
      if (kept == null) {
        if (identical(filtered, attribute)) {
          continue;
        }
        kept = attrs.sublist(0, i);
      }
      if (filtered != null) {
        kept.add(filtered);
      }
    }
    if (kept == null) {
      return attrs;
    }
    return kept.isEmpty
        ? const <HtmlAttribute>[]
        : List<HtmlAttribute>.unmodifiable(kept);
  }

  /// [attribute] of an element named [tag] as the filter keeps it: itself,
  /// a URL attribute with its value through its policy, or `null` when it
  /// is dropped.
  HtmlAttribute? _attribute(String tag, HtmlAttribute attribute) {
    final String name = _lowercased(attribute.name);
    final bool allowed = tag == 'video'
        ? name == 'src' || name == 'controls'
        : isGithubAllowedHtmlAttr(tag, name);
    if (!allowed) {
      return null;
    }
    if (!attribute.hasValue || !isGithubHtmlUrlAttribute(name)) {
      return attribute;
    }
    final String? url = githubHtmlUrlAttributeValue(
      tag,
      name,
      attribute.value,
      sanitizeUrls: sanitizeUrls,
      urlPolicy: urlPolicy,
      imagePolicy: imagePolicy,
    );
    if (url == null) {
      return null;
    }
    return url == attribute.value
        ? attribute
        : HtmlAttribute(attribute.name, url);
  }
}

/// The tag ids of `img` and `p`, which [wrapRootImagesInParagraphs] reads.
final int _imgTagId = htmlModelTagIdOf('img');
final int _paragraphTagId = htmlModelTagIdOf('p');

/// [tree] with every `img` whose parent is the root moved into a new `p`
/// element of its own at its place, at the image's offsets and lines, as
/// GitHub's pipeline wraps an image left at the top level after its tag
/// filter: the last step of the resolved-HTML pipeline, under every tag
/// set.
///
/// Text beside such an image stays bare, and two images give two
/// paragraphs. An image whose parent is any element is not wrapped: one
/// inside a kept container, a linked image (`a > img`) and an image in a
/// `picture`. [tree] itself is returned when it has no root image.
HtmlTree wrapRootImagesInParagraphs(HtmlTree tree) {
  final List<HtmlNode> children = tree.root.children;
  bool any = false;
  for (final HtmlNode node in children) {
    if (_isHtmlImage(node)) {
      any = true;
      break;
    }
  }
  if (!any) {
    return tree;
  }
  final HtmlElement root = _copyOfElement(tree.root, tree.root.attrs);
  for (final HtmlNode node in children) {
    if (_isHtmlImage(node)) {
      final HtmlElement paragraph = HtmlElement(
        _paragraphTagId,
        const <HtmlAttribute>[],
        literalStart: node.literalStart,
        literalEnd: node.literalEnd,
        startLineDelta: node.startLineDelta,
        endLineDelta: node.endLineDelta,
      );
      paragraph.children.add(node);
      root.children.add(paragraph);
    } else {
      root.children.add(node);
    }
  }
  return HtmlTree.derived(
    root,
    tree.names,
    repairs: tree.repairs,
    filteredElements: tree.filteredElements,
    replayCanChange: tree.replayCanChange,
  );
}

bool _isHtmlImage(HtmlNode node) =>
    node is HtmlElement &&
    node.tagId == _imgTagId &&
    node.namespace == HtmlNamespace.html;

const Set<String> _githubBooleanHtmlAttrs = <String>{
  'checked',
  'compact',
  'disabled',
  'ismap',
  'multiple',
  'nohref',
  'noshade',
  'nowrap',
  'open',
  'readonly',
  'reversed',
  'selected',
};

const Set<String> _githubGlobalAllowedAttrs = <String>{
  'abbr',
  'accept',
  'accept-charset',
  'accesskey',
  'align',
  'alt',
  'aria-describedby',
  'aria-hidden',
  'aria-label',
  'aria-labelledby',
  'axis',
  'border',
  'cellpadding',
  'cellspacing',
  'char',
  'charoff',
  'charset',
  'checked',
  'clear',
  'cols',
  'colspan',
  'color',
  'compact',
  'coords',
  'datetime',
  'dir',
  'disabled',
  'enctype',
  'for',
  'frame',
  'headers',
  'height',
  'hreflang',
  'hspace',
  'id',
  'ismap',
  'itemprop',
  'label',
  'lang',
  'maxlength',
  'media',
  'method',
  'multiple',
  'name',
  'nohref',
  'noshade',
  'nowrap',
  'open',
  'progress',
  'prompt',
  'readonly',
  'rel',
  'rev',
  'reversed',
  'role',
  'rows',
  'rowspan',
  'rules',
  'scope',
  'selected',
  'shape',
  'size',
  'sizes',
  'span',
  'start',
  'summary',
  'tabindex',
  'title',
  'type',
  'usemap',
  'valign',
  'value',
  'vspace',
  'width',
};

/// Package-internal HTML elements whose descendants suppress raw-HTML extended
/// autolinking and raw-HTML dollar math.
const Set<String> githubAutolinkSkipTags = <String>{
  'a',
  'code',
  'pre',
  'tt',
  'kbd',
  'samp',
  'var',
};

const Set<String> _githubImplicitParagraphClosers = <String>{
  'blockquote',
  'details',
  'div',
  'dl',
  'figure',
  'h1',
  'h2',
  'h3',
  'h4',
  'h5',
  'h6',
  'hr',
  'ol',
  'p',
  'pre',
  'summary',
  'table',
  'ul',
};

const Set<String> _githubHeadingTags = <String>{
  'h1',
  'h2',
  'h3',
  'h4',
  'h5',
  'h6',
};

const Set<String> _githubTableBoundaryTags = <String>{
  'table',
  'thead',
  'tbody',
  'tfoot',
  'tr',
  'th',
  'td',
};

/// Package-internal check for GitHub's HTML attribute allowlist on [lowerTag].
bool isGithubAllowedHtmlAttr(String lowerTag, String lowerAttr) {
  if (lowerAttr.startsWith('on') ||
      lowerAttr == 'class' ||
      lowerAttr == 'style' ||
      lowerAttr.startsWith('data-') ||
      _blockedAttributes.contains(lowerAttr)) {
    return false;
  }
  if (_githubGlobalAllowedAttrs.contains(lowerAttr)) {
    return true;
  }
  switch (lowerTag) {
    case 'a':
      return lowerAttr == 'href';
    case 'img':
      return lowerAttr == 'src' ||
          lowerAttr == 'longdesc' ||
          lowerAttr == 'srcset';
    case 'source':
      return lowerAttr == 'srcset';
    case 'blockquote':
    case 'q':
    case 'del':
    case 'ins':
      return lowerAttr == 'cite';
    default:
      return false;
  }
}

/// Package-internal GFM autolink match within plain text.
typedef TextAutolinkMatch = ({int start, int end, String href, String label});

final RegExp _githubTextAutolinkPattern = RegExp(
  r'(?:https?://[^\s<]+|www\.[a-zA-Z0-9_-]+(?:\.[a-zA-Z0-9_-]+)+[^\s<]*|[a-zA-Z0-9._+-]+@[a-zA-Z0-9-]+(?:\.[a-zA-Z0-9-]+)+)',
);

/// Finds GFM extended autolinks (`http://`, `https://`, `www.`, email) in
/// plain [text] following GFM trailing-punctuation trimming rules.
///
/// When [keepTrailingEntityReference] is `true`, trailing `&name;` character
/// references are preserved as part of the matched URL (matching GitHub's
/// file-view raw-HTML autolinker on escaped text).
List<TextAutolinkMatch> findGithubTextAutolinks(
  String text, {
  required bool sanitizeUrls,
  required MarkdownUrlPolicy urlPolicy,
  MarkdownLinkFilter? linkFilter,
  bool keepTrailingEntityReference = false,
}) {
  if (!text.contains('://') && !text.contains('www.') && !text.contains('@')) {
    return const <TextAutolinkMatch>[];
  }
  final List<TextAutolinkMatch> matches = <TextAutolinkMatch>[];
  for (final RegExpMatch m in _githubTextAutolinkPattern.allMatches(text)) {
    final int start = m.start;
    if (start > 0) {
      final int prev = text.codeUnitAt(start - 1);
      if (_isAutolinkWordChar(prev)) {
        continue;
      }
    }
    String raw = m.group(0)!;
    final bool isEmail =
        !raw.startsWith('http://') &&
        !raw.startsWith('https://') &&
        !raw.startsWith('www.');
    if (isEmail) {
      while (raw.endsWith('.') ||
          raw.endsWith('-') ||
          raw.endsWith('_') ||
          raw.endsWith(',')) {
        raw = raw.substring(0, raw.length - 1);
      }
      if (raw.isEmpty || !raw.contains('@')) {
        continue;
      }
      final String href = 'mailto:$raw';
      if ((sanitizeUrls && !urlPolicy.isAllowed(href)) ||
          (linkFilter != null && !linkFilter(href))) {
        continue;
      }
      matches.add((
        start: start,
        end: start + raw.length,
        href: href,
        label: raw,
      ));
      continue;
    }

    raw = _trimGfmAutolinkTrailing(
      raw,
      keepTrailingEntityReference: keepTrailingEntityReference,
    );
    if (raw.isEmpty) {
      continue;
    }
    final String href = raw.startsWith('www.') ? 'http://$raw' : raw;
    if ((sanitizeUrls && !urlPolicy.isAllowed(href)) ||
        (linkFilter != null && !linkFilter(href))) {
      continue;
    }
    matches.add((
      start: start,
      end: start + raw.length,
      href: href,
      label: raw,
    ));
  }
  return matches;
}

/// Finds GFM extended autolinks in decoded raw-HTML [decodedText] by running
/// [findGithubTextAutolinks] over its HTML-escaped text form (`&`, `<`, `>`)
/// with `keepTrailingEntityReference: true`, mapping bounds back to
/// [decodedText] offsets and validating the decoded destination against
/// [urlPolicy] and [linkFilter].
///
/// No-break space (`U+00A0`, whether literal or decoded from `&nbsp;`) stays
/// literal in the escaped form rather than becoming `&nbsp;`, so the autolink
/// match ends at it.
List<TextAutolinkMatch> findGithubRawHtmlTextAutolinks(
  String decodedText, {
  required bool sanitizeUrls,
  required MarkdownUrlPolicy urlPolicy,
  MarkdownLinkFilter? linkFilter,
}) {
  if (!decodedText.contains('://') &&
      !decodedText.contains('www.') &&
      !decodedText.contains('@')) {
    return const <TextAutolinkMatch>[];
  }
  bool needsEscape = false;
  for (int i = 0; i < decodedText.length; i++) {
    final int cu = decodedText.codeUnitAt(i);
    if (cu == 0x26 || cu == 0x3C || cu == 0x3E) {
      needsEscape = true;
      break;
    }
  }
  if (!needsEscape) {
    return findGithubTextAutolinks(
      decodedText,
      sanitizeUrls: sanitizeUrls,
      urlPolicy: urlPolicy,
      linkFilter: linkFilter,
      keepTrailingEntityReference: true,
    );
  }

  final StringBuffer escapedBuf = StringBuffer();
  final List<int> escToDec = <int>[];
  for (int i = 0; i < decodedText.length; i++) {
    final int cu = decodedText.codeUnitAt(i);
    if (cu == 0x26) {
      escapedBuf.write('&amp;');
      escToDec.add(i);
      escToDec.add(i);
      escToDec.add(i);
      escToDec.add(i);
      escToDec.add(i);
    } else if (cu == 0x3C) {
      escapedBuf.write('&lt;');
      escToDec.add(i);
      escToDec.add(i);
      escToDec.add(i);
      escToDec.add(i);
    } else if (cu == 0x3E) {
      escapedBuf.write('&gt;');
      escToDec.add(i);
      escToDec.add(i);
      escToDec.add(i);
      escToDec.add(i);
    } else {
      escapedBuf.writeCharCode(cu);
      escToDec.add(i);
    }
  }
  escToDec.add(decodedText.length);
  final String escaped = escapedBuf.toString();

  final List<TextAutolinkMatch> rawMatches = findGithubTextAutolinks(
    escaped,
    sanitizeUrls: false,
    urlPolicy: urlPolicy,
    keepTrailingEntityReference: true,
  );
  if (rawMatches.isEmpty) {
    return const <TextAutolinkMatch>[];
  }

  final List<TextAutolinkMatch> out = <TextAutolinkMatch>[];
  for (final TextAutolinkMatch m in rawMatches) {
    final int dStart = escToDec[m.start];
    final int dEnd = escToDec[m.end];
    if (dEnd <= dStart) {
      continue;
    }
    final String label = decodedText.substring(dStart, dEnd);
    final String href = m.href.startsWith('mailto:')
        ? 'mailto:$label'
        : (label.startsWith('www.') ? 'http://$label' : label);
    if ((sanitizeUrls && !urlPolicy.isAllowed(href)) ||
        (linkFilter != null && !linkFilter(href))) {
      continue;
    }
    out.add((start: dStart, end: dEnd, href: href, label: label));
  }
  return out;
}

bool _isAutolinkWordChar(int cu) =>
    (cu >= 0x30 && cu <= 0x39) ||
    (cu >= 0x41 && cu <= 0x5A) ||
    (cu >= 0x61 && cu <= 0x7A) ||
    cu == 0x5F;

String _trimGfmAutolinkTrailing(
  String raw, {
  bool keepTrailingEntityReference = false,
}) {
  String s = raw;
  while (s.isNotEmpty) {
    final int last = s.codeUnitAt(s.length - 1);
    if (last == 0x3F || // ?
        last == 0x21 || // !
        last == 0x2E || // .
        last == 0x2C || // ,
        last == 0x3A || // :
        last == 0x2A || // *
        last == 0x5F || // _
        last == 0x7E || // ~
        last == 0x27 || // '
        last == 0x22) {
      // "
      s = s.substring(0, s.length - 1);
      continue;
    }
    if (last == 0x29) {
      int openCount = 0;
      int closeCount = 0;
      for (int i = 0; i < s.length; i++) {
        final int c = s.codeUnitAt(i);
        if (c == 0x28) {
          openCount++;
        } else if (c == 0x29) {
          closeCount++;
        }
      }
      if (closeCount > openCount) {
        s = s.substring(0, s.length - 1);
        continue;
      }
    }
    if (!keepTrailingEntityReference && last == 0x3B) {
      final int amp = s.lastIndexOf('&');
      if (amp != -1 && amp + 1 < s.length - 1) {
        bool allAlnum = true;
        for (int i = amp + 1; i < s.length - 1; i++) {
          final int c = s.codeUnitAt(i);
          if (!_isAsciiAlpha(c) && !(c >= 0x30 && c <= 0x39)) {
            allAlnum = false;
            break;
          }
        }
        if (allAlnum) {
          s = s.substring(0, amp);
          continue;
        }
      }
    }
    break;
  }
  return s;
}

final class _GithubSanitizeFrame {
  _GithubSanitizeFrame(
    this.tag, {
    required this.out,
    this.foster,
    this.implicit = false,
    this.silent = false,
  });

  final String tag;
  final StringBuffer out;
  final StringBuffer? foster;
  final bool implicit;

  /// A frame that writes neither its opening nor its closing tag, whose
  /// content stays in the frame below it: a table section, row or cell the
  /// HTML tree builder opens inside an open `<caption>`, whose content the
  /// AST keeps in the caption, or an over-deep `ul` or `ol` spliced into the
  /// list that holds its parent item under GitHub's list nesting.
  final bool silent;
  bool needsDivLeadingNewline = false;

  /// Whether this list frame holds the tail of an item a spliced list
  /// closed: the item is still open in the tree as written, so a list
  /// opening here has that item as its parent.
  bool holdsSplicedItemTail = false;

  /// Number of headings seen inside table cells or kept captions within this
  /// table frame whose slots in `headingSlugs` are consumed when the table
  /// closes, after any headings foster-parented before the table.
  int deferredCellHeadings = 0;
}

/// Sanitizes an HTML block fragment under the tag allowlist
/// `options.htmlTagSet` selects, GitHub's `html-pipeline` attribute
/// allowlist, `user-content-` anchor prefixing, heading slug injection,
/// `<tbody>` wrapping, `<caption>` foster-parenting (or, under
/// [MarkdownHtmlTagSet.engine], a `<caption>` kept where the export's frames
/// make it the table's caption by the HTML tree builder's rules; see
/// [_captionTableIndex]), nested `<a>` closing, and GFM autolinking.
///
/// Each control character GitHub writes as another character, literal or a
/// numeric reference, is written as [replaceGithubControlCharacters] writes
/// it in text and attribute values, unless [controlFree] says [html] comes
/// from a document whose normalized source has no control site
/// ([firstGithubControlSite]), which leaves none to write.
///
/// The export of a raw HTML block applies GitHub's list nesting here under
/// [MarkdownListNesting.github], with [inherited] the lists around the
/// block: a `ul` or `ol` opening inside ten lists of its own kind, counting
/// [inherited] and the list frames open in the fragment, is over-deep. One
/// whose parent frame is an `li` ([ListPlacement.spliceIntoParentList])
/// opens as a silent frame and writes neither of its tags; an `li` opening
/// inside it closes the parent `li`, which pops the silent frame, and is
/// written into the list that holds the parent, so the spliced list owes
/// one end tag of its kind. The next `</ul>` or `</ol>` of that kind with no
/// silent frame open above the nearest written list of its kind pays the
/// debt and writes nothing, so the parent's later content lands bare in
/// that list, as GitHub writes it. The parent stays open in the tree as
/// written until its own `</li>` or the next `<li>` of that list, so an
/// over-deep list opening in its tail is spliced the same way. Any other
/// over-deep list keeps its tags
/// ([ListPlacement.keepAsHost]). Under [MarkdownListNesting.asWritten] no
/// list is over-deep.
String sanitizeGithubHtmlFragment(
  String html, {
  required MarkdownOptions options,
  List<String?> headingSlugs = const <String?>[],
  String idPrefix = userContentIdPrefix,
  MarkdownLinkFilter? linkFilter,
  bool injectHeadingSlugIds = true,
  bool controlFree = false,
  ListAncestry inherited = ListAncestry.none,
}) {
  if (html.isEmpty) {
    return '';
  }
  final String source = options.gfmTagFilter
      ? applyResolvedGfmTagFilter(html)
      : html;
  final MarkdownUrlPolicy urlPolicy = options.urlPolicy;
  final MarkdownUrlPolicy imagePolicy = options.effectiveImageUrlPolicy;
  final HtmlTokenProfile profile = htmlTokenProfileOf(options);
  final bool lowercaseIds = lowercasesAuthorIds(options);

  final bool engineSet = options.htmlTagSet == MarkdownHtmlTagSet.engine;
  final Set<String> allowedTags = resolvedHtmlAllowedTags(options.htmlTagSet);
  final bool captionKept = engineSet && engineHtmlBlockTags.contains('caption');

  final StringBuffer rootOut = StringBuffer();
  final List<_GithubSanitizeFrame> stack = <_GithubSanitizeFrame>[
    _GithubSanitizeFrame('#root', out: rootOut),
  ];
  int tableCellDepth = 0;
  int autolinkSkipDepth = 0;
  int headingCursor = 0;

  // GitHub's list nesting: the `ul` and `ol` frames open, silent ones
  // included, and the end tags the spliced lists owe, by kind.
  final bool nestsLists = options.listNesting == MarkdownListNesting.github;
  int openUl = 0;
  int openOl = 0;
  int owedUl = 0;
  int owedOl = 0;

  // Under `captionKept`, one entry per open table frame (`false`) and kept
  // caption frame (`true`), innermost last, so the last entry says whether
  // the innermost of them is a caption.
  final List<bool>? captionScopes = captionKept ? <bool>[] : null;

  bool insideKeptCaption() =>
      captionScopes != null && captionScopes.isNotEmpty && captionScopes.last;

  StringBuffer currentBuffer({bool isInlineContent = false}) {
    final _GithubSanitizeFrame top = stack.last;
    if (isInlineContent && top.tag == 'table' && top.foster != null) {
      return top.foster!;
    }
    return top.out;
  }

  // Pops the top frame, writing its end tag unless it is silent. A silent
  // list popped by anything but its own end tag ([ownEndTag]) owes that end
  // tag.
  void popTop({bool ownEndTag = false}) {
    if (stack.length <= 1) {
      return;
    }
    final _GithubSanitizeFrame popped = stack.removeLast();
    if (popped.tag == 'ul' || popped.tag == 'ol') {
      final bool ordered = popped.tag == 'ol';
      if (ordered) {
        openOl--;
      } else {
        openUl--;
      }
      if (popped.silent) {
        if (!ownEndTag) {
          if (ordered) {
            owedOl++;
          } else {
            owedUl++;
          }
        }
        return;
      }
    }
    if (captionKept) {
      if (popped.silent) {
        return;
      }
      if (popped.tag == 'caption') {
        tableCellDepth--;
        captionScopes!.removeLast();
      } else if (popped.tag == 'table') {
        captionScopes!.removeLast();
      }
    }
    if (popped.tag == 'td' || popped.tag == 'th') {
      tableCellDepth--;
    }
    if (githubAutolinkSkipTags.contains(popped.tag)) {
      autolinkSkipDepth--;
    }
    if (popped.tag == 'table') {
      final StringBuffer parentBuf = stack.last.out;
      final String fosterStr = popped.foster?.toString() ?? '';
      if (fosterStr.isNotEmpty) {
        parentBuf.write(fosterStr);
      }
      parentBuf
        ..write(popped.out.toString())
        ..write('</table>');
      headingCursor += popped.deferredCellHeadings;
    } else {
      popped.out
        ..write('</')
        ..write(popped.tag)
        ..write('>');
    }
  }

  void popDownTo(int targetIndex) {
    while (stack.length - 1 >= targetIndex && stack.length > 1) {
      popTop();
    }
  }

  // [passSilentLists] lets the search pass a silent list frame, which
  // stands for no element of the tree GitHub writes.
  void closeIfOpenWithin(
    Set<String> targets, {
    Set<String> stopAt = _githubTableBoundaryTags,
    bool passSilentLists = false,
  }) {
    for (int i = stack.length - 1; i >= 1; i--) {
      final _GithubSanitizeFrame frame = stack[i];
      final String t = frame.tag;
      if (targets.contains(t)) {
        popDownTo(i);
        return;
      }
      if (stopAt.contains(t) &&
          !(passSilentLists && frame.silent && (t == 'ul' || t == 'ol'))) {
        return;
      }
    }
  }

  // Closes the list a `</ul>` or `</ol>` ([kind]) ends under GitHub's list
  // nesting: a silent list's own end tag pops it and writes nothing; with
  // the nearest list of [kind] written and no silent frame above it, an end
  // tag a spliced list owes is paid and writes nothing, and the list on top
  // then holds the tail of the item the spliced list closed; otherwise the
  // nearest list of [kind] closes.
  void closeNestedList(String kind) {
    final bool ordered = kind == 'ol';
    bool silentAbove = false;
    for (int i = stack.length - 1; i >= 1; i--) {
      final _GithubSanitizeFrame frame = stack[i];
      final String t = frame.tag;
      if (t == kind) {
        if (frame.silent) {
          popDownTo(i + 1);
          popTop(ownEndTag: true);
          return;
        }
        if (!silentAbove && (ordered ? owedOl : owedUl) > 0) {
          break;
        }
        popDownTo(i);
        return;
      }
      if (t == 'table' || t == 'td' || t == 'th' || t == 'dl') {
        break;
      }
      if (frame.silent) {
        silentAbove = true;
      }
    }
    if (silentAbove) {
      return;
    }
    final int owed = ordered ? owedOl : owedUl;
    if (owed == 0) {
      return;
    }
    if (ordered) {
      owedOl--;
    } else {
      owedUl--;
    }
    final _GithubSanitizeFrame top = stack.last;
    if (!top.silent && (top.tag == 'ul' || top.tag == 'ol')) {
      top.holdsSplicedItemTail = true;
    }
  }

  void writeText(String text) {
    if (text.isEmpty) {
      return;
    }
    final String rawText = controlFree
        ? text
        : replaceGithubControlCharactersInRawHtml(text);
    final _GithubSanitizeFrame top = stack.last;
    final bool isWsOnly = _isAllHtmlWs(rawText);
    if (top.needsDivLeadingNewline) {
      if (!rawText.startsWith('\n') && !isWsOnly) {
        top.needsDivLeadingNewline = false;
      } else if (rawText.startsWith('\n')) {
        top.needsDivLeadingNewline = false;
      }
    }
    final StringBuffer target = (top.tag == 'table' && top.foster != null)
        ? (isWsOnly ? top.out : top.foster!)
        : top.out;
    if (!options.gfmAutolinks ||
        !githubSurfaceFacts(options.githubSurface).autolinksRawHtmlText ||
        autolinkSkipDepth > 0 ||
        isWsOnly) {
      target.write(rawText);
      return;
    }
    final List<TextAutolinkMatch> links = findGithubTextAutolinks(
      rawText,
      sanitizeUrls: options.sanitizeUrls,
      urlPolicy: urlPolicy,
      linkFilter: linkFilter,
    );
    if (links.isEmpty) {
      target.write(rawText);
      return;
    }
    int cursor = 0;
    for (final TextAutolinkMatch link in links) {
      if (link.start > cursor) {
        target.write(rawText.substring(cursor, link.start));
      }
      target.write('<a href="');
      writeEscapedHtml(target, link.href);
      target.write('">');
      target.write(link.label);
      target.write('</a>');
      cursor = link.end;
    }
    if (cursor < rawText.length) {
      target.write(rawText.substring(cursor));
    }
  }

  final int len = source.length;
  int i = 0;
  // One cursor reads every tag, and one buffer holds the attributes each
  // allowed start tag keeps.
  final HtmlTagCursor tag = HtmlTagCursor(profile)..controlFree = controlFree;
  final HtmlAttributeBuffer attrs = HtmlAttributeBuffer();

  while (i < len) {
    final int lt = source.indexOf('<', i);
    if (lt == -1) {
      writeText(source.substring(i));
      break;
    }
    if (lt > i) {
      writeText(source.substring(i, lt));
    }
    if (lt + 1 >= len) {
      writeText('&lt;');
      break;
    }

    final int nextCu = source.codeUnitAt(lt + 1);

    // 1. Comments, CDATA sections, processing instructions and
    // declarations, each skipped to its end as the profile reads it.
    if (nextCu == 0x21 || nextCu == 0x3F) {
      i = htmlMarkupDeclarationEnd(source, lt, profile);
      continue;
    }

    // 2. A `<` that starts no tag is text; a tag with no `>` ends the
    // fragment.
    if (!tag.start(source, lt)) {
      writeText('&lt;');
      i = lt + 1;
      continue;
    }
    final String lowerTag = tag.name;

    // 3. Closing tag, read to its end by the cursor.
    if (tag.isEnd) {
      if (tag.end < 0) {
        i = len;
        continue;
      }
      i = tag.end;
      if (!allowedTags.contains(lowerTag) || isVoidHtmlElement(lowerTag)) {
        if (captionKept && lowerTag == 'colgroup') {
          // Only a `<colgroup>` opened inside a caption has a frame.
          closeIfOpenWithin(
            const <String>{'colgroup'},
            stopAt: const <String>{'table'},
          );
        }
        continue;
      }
      if (lowerTag == 'table') {
        for (int sIdx = stack.length - 1; sIdx >= 1; sIdx--) {
          if (stack[sIdx].tag == 'table') {
            popDownTo(sIdx);
            break;
          }
        }
      } else if (lowerTag == 'thead' ||
          lowerTag == 'tbody' ||
          lowerTag == 'tfoot' ||
          (captionKept && lowerTag == 'caption')) {
        closeIfOpenWithin(<String>{lowerTag}, stopAt: const <String>{'table'});
      } else if (lowerTag == 'tr') {
        closeIfOpenWithin(
          const <String>{'tr'},
          stopAt: const <String>{'thead', 'tbody', 'tfoot', 'table'},
        );
      } else if (lowerTag == 'td' || lowerTag == 'th') {
        closeIfOpenWithin(
          <String>{lowerTag},
          stopAt: const <String>{'tr', 'table'},
        );
      } else if (lowerTag == 'ul' || lowerTag == 'ol') {
        if (nestsLists) {
          closeNestedList(lowerTag);
        } else {
          closeIfOpenWithin(
            <String>{lowerTag},
            stopAt: const <String>{'table', 'td', 'th', 'dl'},
          );
        }
      } else if (lowerTag == 'li') {
        // The `</li>` of an item whose tail a list holds ends that item.
        if (stack.last.holdsSplicedItemTail) {
          stack.last.holdsSplicedItemTail = false;
        } else {
          closeIfOpenWithin(
            const <String>{'li'},
            stopAt: const <String>{'ul', 'ol', 'table', 'td', 'th'},
          );
        }
      } else if (lowerTag == 'dl') {
        closeIfOpenWithin(
          const <String>{'dl'},
          stopAt: const <String>{'table', 'td', 'th', 'ul', 'ol'},
        );
      } else if (lowerTag == 'dt' || lowerTag == 'dd') {
        closeIfOpenWithin(
          <String>{lowerTag},
          stopAt: const <String>{'dl', 'table', 'td', 'th'},
        );
      } else {
        closeIfOpenWithin(<String>{lowerTag}, stopAt: _githubTableBoundaryTags);
      }
      continue;
    }

    // 4. Opening tag. A dropped tag's attributes are read past; an allowed
    // tag keeps the attributes GitHub's attribute allowlist keeps.
    final bool isAllowed = allowedTags.contains(lowerTag);
    if (isAllowed) {
      tag.readAttributes(attrs, isGithubAllowedHtmlAttr);
    } else {
      tag.skipToEnd();
    }
    if (tag.end < 0) {
      i = len;
      continue;
    }
    i = tag.end;
    final bool isVoid = opensEmptyElement(
      lowerTag,
      tag.selfClosingSlash,
      profile,
    );

    if (lowerTag == 'plaintext') {
      i = len;
      continue;
    }
    if (!options.gfmTagFilter &&
        _rawTextSubtreeStripElements.contains(lowerTag)) {
      i = _skipUntilRawTextClose(source, i, lowerTag);
      continue;
    }
    // Inside a kept caption the export follows the HTML tree builder's
    // frames, so the caption ends where the AST's caption ends: a table
    // section opener closes the nearest open section, row, cell or caption,
    // and every section, row or cell opened inside the caption is silent.
    bool silent = false;
    if (captionKept &&
        insideKeptCaption() &&
        htmlTableSectionCloseTargets.contains(lowerTag)) {
      if (htmlTagClosesOpenCaption(lowerTag)) {
        final int scopes = captionScopes!.length;
        closeIfOpenWithin(
          htmlTableSectionCloseTargets,
          stopAt: const <String>{'table'},
        );
        if (captionScopes.length == scopes) {
          if (!isVoid) {
            stack.add(
              _GithubSanitizeFrame(lowerTag, out: stack.last.out, silent: true),
            );
          }
          continue;
        }
      } else {
        // A row or cell opener's closings below are the tree builder's, and
        // never close the caption.
        silent = true;
      }
    }
    if (!isAllowed) {
      // GitHub builds the HTML tree before it filters tags, so a dropped tag
      // that closes an open `<p>` in the tree builder still closes it, by
      // the tree builder's own rule, as the AST does.
      if (htmlTagClosesOpenParagraph(lowerTag)) {
        closeIfOpenWithin(const <String>{'p'});
      }
      continue;
    }

    // Implicit closures.
    bool keptCaption = false;
    if (lowerTag == 'a') {
      closeIfOpenWithin(const <String>{'a'});
    } else if (lowerTag == 'li') {
      closeIfOpenWithin(
        const <String>{'li'},
        stopAt: const <String>{'ul', 'ol', 'table', 'td', 'th', 'dl'},
        passSilentLists: true,
      );
      // An `<li>` in the list that holds an item's tail ends that item.
      stack.last.holdsSplicedItemTail = false;
    } else if (lowerTag == 'dt' || lowerTag == 'dd') {
      closeIfOpenWithin(
        const <String>{'dt', 'dd'},
        stopAt: const <String>{'dl', 'table', 'td', 'th', 'ul', 'ol'},
      );
    } else if (lowerTag == 'td' || lowerTag == 'th') {
      closeIfOpenWithin(htmlCellCloseTargets, stopAt: htmlCellCloseStopTags);
    } else if (lowerTag == 'tr') {
      closeIfOpenWithin(htmlRowCloseTargets, stopAt: htmlRowCloseStopTags);
      if (stack.last.tag == 'table') {
        final StringBuffer tBuf = stack.last.out;
        tBuf.write('<tbody>');
        stack.add(_GithubSanitizeFrame('tbody', out: tBuf, implicit: true));
      }
    } else if (lowerTag == 'thead' ||
        lowerTag == 'tbody' ||
        lowerTag == 'tfoot') {
      closeIfOpenWithin(
        const <String>{'thead', 'tbody', 'tfoot', 'tr', 'td', 'th'},
        stopAt: const <String>{'table'},
      );
    } else if (_githubImplicitParagraphClosers.contains(lowerTag)) {
      closeIfOpenWithin(const <String>{'p'});
      if (_githubHeadingTags.contains(lowerTag)) {
        closeIfOpenWithin(_githubHeadingTags);
      }
    } else if (engineSet) {
      if (captionKept && lowerTag == 'caption') {
        final int tableIndex = _captionTableIndex(stack);
        if (tableIndex < 0) {
          // The tree builder does not make this caption the table's, so the
          // AST does not read it as one: the tag is dropped, its content
          // kept, as under GitHub's tag set.
          continue;
        }
        popDownTo(tableIndex + 1);
        keptCaption = true;
      } else if (engineHtmlBlockTags.contains(lowerTag) &&
          htmlTagClosesOpenParagraph(lowerTag)) {
        closeIfOpenWithin(const <String>{'p'});
      }
    }
    if (silent) {
      if (!isVoid) {
        stack.add(
          _GithubSanitizeFrame(lowerTag, out: stack.last.out, silent: true),
        );
      }
      continue;
    }
    if (nestsLists && (lowerTag == 'ul' || lowerTag == 'ol')) {
      final bool ordered = lowerTag == 'ol';
      if (ListAncestry(
            inherited.ul + openUl,
            inherited.ol + openOl,
          ).overDeep(ordered: ordered) &&
          placementOf(
                parentIsItem:
                    stack.last.tag == 'li' || stack.last.holdsSplicedItemTail,
              ) ==
              ListPlacement.spliceIntoParentList) {
        stack.add(
          _GithubSanitizeFrame(lowerTag, out: stack.last.out, silent: true),
        );
        if (ordered) {
          openOl++;
        } else {
          openUl++;
        }
        continue;
      }
    }

    // Emit leading newline after `<div>` when immediately followed by a child
    // element.
    if (stack.last.needsDivLeadingNewline) {
      stack.last.out.write('\n');
      stack.last.needsDivLeadingNewline = false;
    }

    final bool isTableTag = lowerTag == 'table';
    final bool isTableStructural =
        lowerTag == 'thead' ||
        lowerTag == 'tbody' ||
        lowerTag == 'tfoot' ||
        lowerTag == 'tr' ||
        lowerTag == 'td' ||
        lowerTag == 'th' ||
        keptCaption;

    final StringBuffer target;
    _GithubSanitizeFrame? newTableFrame;
    if (isTableTag) {
      final StringBuffer tBuf = StringBuffer();
      final StringBuffer foster = StringBuffer();
      newTableFrame = _GithubSanitizeFrame('table', out: tBuf, foster: foster);
      target = tBuf;
    } else {
      target = currentBuffer(isInlineContent: !isTableStructural);
    }

    target
      ..write('<')
      ..write(lowerTag);

    bool emittedIdAttr = false;
    if (!attrs.isEmpty) {
      for (int a = 0; a < attrs.length; a++) {
        final String lowerName = attrs.nameAt(a);
        if (!attrs.hasValueAt(a)) {
          if (_githubBooleanHtmlAttrs.contains(lowerName)) {
            target
              ..write(' ')
              ..write(lowerName)
              ..write('=""');
          } else {
            target
              ..write(' ')
              ..write(lowerName);
          }
          continue;
        }
        final String decoded = attrs.valueAt(a);
        if (isGithubHtmlUrlAttribute(lowerName)) {
          final String? url = githubHtmlUrlAttributeValue(
            lowerTag,
            lowerName,
            decoded,
            sanitizeUrls: options.sanitizeUrls,
            urlPolicy: urlPolicy,
            imagePolicy: imagePolicy,
            linkFilter: linkFilter,
          );
          if (url == null) {
            continue;
          }
          target
            ..write(' ')
            ..write(lowerName)
            ..write('="');
          writeEscapedHtml(target, url);
          target.write('"');
          continue;
        }
        if (lowerName == 'id' || lowerName == 'name') {
          final String cleanedId = githubAuthorIdOf(
            decoded,
            lowercase: lowercaseIds,
            controlFree: controlFree,
          );
          if (cleanedId.isEmpty || keptCaption) {
            // A caption's id has no anchor target in the AST.
            continue;
          }
          final String prefixed = ensureIdPrefix(cleanedId, idPrefix);
          target
            ..write(' ')
            ..write(lowerName)
            ..write('="');
          writeEscapedHtml(target, prefixed);
          target.write('"');
          if (lowerName == 'id') {
            emittedIdAttr = true;
          }
          continue;
        }
        target
          ..write(' ')
          ..write(lowerName)
          ..write('="');
        writeEscapedHtml(target, decoded);
        target.write('"');
      }
    }

    if (_githubHeadingTags.contains(lowerTag)) {
      if (tableCellDepth == 0) {
        final String? slug = headingCursor < headingSlugs.length
            ? headingSlugs[headingCursor]
            : null;
        headingCursor++;
        if (!emittedIdAttr &&
            options.headingSlugs &&
            injectHeadingSlugIds &&
            slug != null &&
            slug.isNotEmpty) {
          target.write(' id="');
          writeEscapedHtml(target, ensureIdPrefix(slug, idPrefix));
          target.write('"');
        }
      } else {
        // Headings inside table cells and kept captions emit no id attribute
        // in the export while still occupying slots in `headingSlugs` under
        // their enclosing `TableNode` (after any headings fostered before it).
        _GithubSanitizeFrame? outerTable;
        for (int s = 1; s < stack.length; s++) {
          if (stack[s].tag == 'table' && !stack[s].silent) {
            outerTable = stack[s];
            break;
          }
        }
        if (outerTable != null) {
          outerTable.deferredCellHeadings++;
        } else {
          headingCursor++;
        }
      }
    }

    target.write('>');

    if (keptCaption && isVoid) {
      target.write('</caption>');
      continue;
    }
    if (!isVoid) {
      if (newTableFrame != null) {
        stack.add(newTableFrame);
        captionScopes?.add(false);
      } else {
        final _GithubSanitizeFrame frame = _GithubSanitizeFrame(
          lowerTag,
          out: target,
        );
        if (lowerTag == 'div') {
          frame.needsDivLeadingNewline = true;
        } else if (lowerTag == 'ul') {
          openUl++;
        } else if (lowerTag == 'ol') {
          openOl++;
        }
        stack.add(frame);
        if (lowerTag == 'td' || lowerTag == 'th') {
          tableCellDepth++;
        } else if (keptCaption) {
          // A caption counts as a cell: a heading inside it emits no id
          // attribute, while still consuming its slug slot when the table
          // closes.
          tableCellDepth++;
          captionScopes!.add(true);
        }
        if (githubAutolinkSkipTags.contains(lowerTag)) {
          autolinkSkipDepth++;
        }
      }
    }
  }

  while (stack.length > 1) {
    popTop();
  }

  final String result = rootOut.toString();
  return _isAllHtmlWs(result) ? '' : result;
}

/// The index of the table frame in [stack] that a `<caption>` opening now
/// would be a direct child of after the HTML tree builder's closings, read
/// on the export's frames, or -1 when it would not be.
///
/// The tree builder closes the nearest open frame of
/// [htmlTableSectionCloseTargets] below a `table`; the caption is the table's
/// when the frame below that one, or the top frame if none is open, is the
/// table. Implicit `tbody` frames, which the tree builder never opens, are
/// skipped. The export opens no frame for a tag outside the active allowlist,
/// so a caption inside such an element opened directly in a table
/// (`<table><section><caption>`) reads as the table's here, matching
/// `_convertTable`'s bounded traversal of disallowed wrapper elements, whereas
/// an allowed wrapper (`<table><div><caption>`) pushes a frame so this returns
/// -1 and foster-parents its content.
int _captionTableIndex(List<_GithubSanitizeFrame> stack) {
  int k = stack.length - 1;
  for (int j = k; j >= 1; j--) {
    final _GithubSanitizeFrame frame = stack[j];
    if (frame.implicit) {
      continue;
    }
    if (frame.tag == 'table') {
      break;
    }
    if (htmlTableSectionCloseTargets.contains(frame.tag)) {
      k = j - 1;
      break;
    }
  }
  while (k >= 1 && stack[k].implicit) {
    k--;
  }
  return k >= 1 && stack[k].tag == 'table' && !stack[k].silent ? k : -1;
}

bool _isAllHtmlWs(String s) {
  for (int i = 0; i < s.length; i++) {
    if (!isHtmlAsciiWhitespace(s.codeUnitAt(i))) {
      return false;
    }
  }
  return true;
}

final class _RawHtmlAttr {
  const _RawHtmlAttr(this.name, this.value);

  final String name;
  final String? value;
}

final class _ParsedTagTail {
  const _ParsedTagTail({
    required this.nextIndex,
    required this.selfClosing,
    required this.attrs,
  });

  final int nextIndex;
  final bool selfClosing;
  final List<_RawHtmlAttr> attrs;
}

_ParsedTagTail? _scanTagAttributesToClose(
  String html,
  int start, {
  required bool collectAttrs,
}) {
  final int len = html.length;
  int pos = start;
  bool selfClosing = false;
  final List<_RawHtmlAttr> attrs = collectAttrs
      ? <_RawHtmlAttr>[]
      : const <_RawHtmlAttr>[];

  while (pos < len) {
    final int cu = html.codeUnitAt(pos);
    if (isHtmlAsciiWhitespace(cu)) {
      pos++;
      continue;
    }
    if (cu == 0x3E) {
      return _ParsedTagTail(
        nextIndex: pos + 1,
        selfClosing: selfClosing,
        attrs: attrs,
      );
    }
    if (cu == 0x2F) {
      selfClosing = true;
      pos++;
      continue;
    }

    // Any attribute name after `/` clears `selfClosing` per HTML5.
    selfClosing = false;
    final int nameStart = pos;
    while (pos < len) {
      final int ncu = html.codeUnitAt(pos);
      if (isHtmlAsciiWhitespace(ncu) ||
          ncu == 0x3D ||
          ncu == 0x2F ||
          ncu == 0x3E) {
        break;
      }
      pos++;
    }
    final String attrName = html.substring(nameStart, pos);

    while (pos < len && isHtmlAsciiWhitespace(html.codeUnitAt(pos))) {
      pos++;
    }

    String? attrValue;
    if (pos < len && html.codeUnitAt(pos) == 0x3D) {
      pos++; // consume '='
      while (pos < len && isHtmlAsciiWhitespace(html.codeUnitAt(pos))) {
        pos++;
      }
      if (pos >= len) {
        return null;
      }
      final int q = html.codeUnitAt(pos);
      if (q == 0x22 || q == 0x27) {
        pos++;
        final int closeQ = html.indexOf(q == 0x22 ? '"' : "'", pos);
        if (closeQ == -1) {
          return null;
        }
        if (collectAttrs) {
          attrValue = html.substring(pos, closeQ);
        }
        pos = closeQ + 1;
      } else {
        final int valStart = pos;
        while (pos < len) {
          final int vcu = html.codeUnitAt(pos);
          if (isHtmlAsciiWhitespace(vcu) || vcu == 0x3E) {
            break;
          }
          pos++;
        }
        if (pos >= len) {
          return null;
        }
        if (collectAttrs) {
          attrValue = html.substring(valStart, pos);
        }
      }
    }

    if (collectAttrs && attrName.isNotEmpty) {
      attrs.add(_RawHtmlAttr(attrName, attrValue));
    }
  }
  return null;
}

int _skipUntilRawTextClose(String html, int start, String lowerTag) {
  final int len = html.length;
  final int tagLen = lowerTag.length;
  int i = start;
  while (i < len) {
    final int lt = html.indexOf('<', i);
    if (lt == -1) {
      return len;
    }
    if (lt + 2 + tagLen <= len && html.codeUnitAt(lt + 1) == 0x2F) {
      if (_equalsLowerAt(html, lt + 2, lowerTag)) {
        final int after = lt + 2 + tagLen;
        if (after < len) {
          final int c = html.codeUnitAt(after);
          if (c == 0x3E) {
            return after + 1;
          }
          if (isHtmlAsciiWhitespace(c) || c == 0x2F) {
            final int gt = html.indexOf('>', after);
            return gt == -1 ? len : gt + 1;
          }
        }
      }
    }
    i = lt + 1;
  }
  return len;
}

int _skipUntilContainerClose(String html, int start, String lowerTag) {
  final int len = html.length;
  final int tagLen = lowerTag.length;
  int depth = 1;
  int i = start;
  while (i < len && depth > 0) {
    final int lt = html.indexOf('<', i);
    if (lt == -1) {
      return len;
    }
    if (lt + 2 + tagLen <= len && html.codeUnitAt(lt + 1) == 0x2F) {
      if (_equalsLowerAt(html, lt + 2, lowerTag)) {
        final int after = lt + 2 + tagLen;
        if (after < len) {
          final int c = html.codeUnitAt(after);
          if (c == 0x3E) {
            depth--;
            i = after + 1;
            continue;
          }
          if (isHtmlAsciiWhitespace(c) || c == 0x2F) {
            final _ParsedTagTail? tail = _scanTagAttributesToClose(
              html,
              after,
              collectAttrs: false,
            );
            if (tail == null) {
              return len;
            }
            depth--;
            i = tail.nextIndex;
            continue;
          }
        }
      }
    } else if (lt + 1 + tagLen <= len &&
        _equalsLowerAt(html, lt + 1, lowerTag)) {
      final int after = lt + 1 + tagLen;
      if (after < len) {
        final int c = html.codeUnitAt(after);
        if (c == 0x3E) {
          depth++;
          i = after + 1;
          continue;
        }
        if (isHtmlAsciiWhitespace(c) || c == 0x2F) {
          final _ParsedTagTail? tail = _scanTagAttributesToClose(
            html,
            after,
            collectAttrs: false,
          );
          if (tail == null) {
            return len;
          }
          if (!(tail.selfClosing &&
              (lowerTag == 'svg' || lowerTag == 'math'))) {
            depth++;
          }
          i = tail.nextIndex;
          continue;
        }
      }
    }
    i = lt + 1;
  }
  return i;
}

bool _equalsLowerAt(String haystack, int start, String lowerNeedle) {
  if (start + lowerNeedle.length > haystack.length) {
    return false;
  }
  for (int i = 0; i < lowerNeedle.length; i++) {
    int a = haystack.codeUnitAt(start + i);
    if (a >= 0x41 && a <= 0x5A) {
      a += 0x20;
    }
    if (a != lowerNeedle.codeUnitAt(i)) {
      return false;
    }
  }
  return true;
}

bool _isTagNameChar(int cu) => _isAsciiAlnum(cu) || cu == 0x2D;

bool _isSafeAttrName(String lowerName) {
  if (lowerName.isEmpty) {
    return false;
  }
  final int c0 = lowerName.codeUnitAt(0);
  if (!(c0 >= 0x61 && c0 <= 0x7A) && c0 != 0x5F && c0 != 0x3A) {
    return false;
  }
  for (int i = 1; i < lowerName.length; i++) {
    final int cu = lowerName.codeUnitAt(i);
    if (!((cu >= 0x61 && cu <= 0x7A) ||
        (cu >= 0x30 && cu <= 0x39) ||
        cu == 0x5F ||
        cu == 0x2E ||
        cu == 0x3A ||
        cu == 0x2D)) {
      return false;
    }
  }
  return true;
}

/// Single parsed `(url, descriptor)` image candidate from an HTML `srcset`
/// attribute.
typedef SrcsetCandidate = ({String url, String descriptor});

/// Parses an HTML `srcset` attribute into comma-separated `(url, descriptor)`
/// candidates.
List<SrcsetCandidate> parseSrcsetCandidates(String srcset) {
  final String trimmed = srcset.trim();
  if (trimmed.isEmpty) {
    return const <SrcsetCandidate>[];
  }
  final List<SrcsetCandidate> candidates = <SrcsetCandidate>[];
  int i = 0;
  final int len = trimmed.length;
  while (i < len) {
    while (i < len &&
        (isAsciiWhitespace(trimmed.codeUnitAt(i)) ||
            trimmed.codeUnitAt(i) == 0x2C)) {
      i++;
    }
    if (i >= len) {
      break;
    }
    final int urlStart = i;
    // Handle `data:...` candidate which contains one comma after metadata.
    if (_equalsLowerAt(trimmed, i, 'data:')) {
      bool sawDataComma = false;
      while (i < len && !isAsciiWhitespace(trimmed.codeUnitAt(i))) {
        if (trimmed.codeUnitAt(i) == 0x2C) {
          if (sawDataComma) {
            break;
          }
          sawDataComma = true;
        }
        i++;
      }
    } else {
      while (i < len &&
          !isAsciiWhitespace(trimmed.codeUnitAt(i)) &&
          trimmed.codeUnitAt(i) != 0x2C) {
        i++;
      }
    }
    final String candidateUrl = trimmed.substring(urlStart, i);
    while (i < len && isAsciiWhitespace(trimmed.codeUnitAt(i))) {
      i++;
    }
    final int descStart = i;
    int parenDepth = 0;
    while (i < len) {
      final int cu = trimmed.codeUnitAt(i);
      if (cu == 0x28) {
        parenDepth++;
      } else if (cu == 0x29 && parenDepth > 0) {
        parenDepth--;
      } else if (cu == 0x2C && parenDepth == 0) {
        break;
      }
      i++;
    }
    final String descriptor = trimmed.substring(descStart, i).trim();
    if (candidateUrl.isNotEmpty) {
      candidates.add((url: candidateUrl, descriptor: descriptor));
    }
    if (i < len && trimmed.codeUnitAt(i) == 0x2C) {
      i++;
    }
  }
  return candidates;
}

/// Returns whether [srcset] contains at least one candidate and every
/// candidate URL and descriptor satisfies [urlPolicy].
bool isAllowedSrcset(String srcset, MarkdownUrlPolicy urlPolicy) {
  final List<SrcsetCandidate> candidates = parseSrcsetCandidates(srcset);
  if (candidates.isEmpty) {
    return false;
  }
  for (int i = 0; i < candidates.length; i++) {
    final SrcsetCandidate candidate = candidates[i];
    if (!_isValidSrcsetDescriptor(candidate.descriptor) ||
        !urlPolicy.isAllowed(candidate.url)) {
      return false;
    }
  }
  return true;
}

/// Returns [srcset] if every candidate URL is permitted by [urlPolicy], or
/// [fallback] otherwise.
String sanitizeSrcset(
  String srcset,
  MarkdownUrlPolicy urlPolicy, {
  String fallback = '',
}) {
  return isAllowedSrcset(srcset, urlPolicy) ? srcset : fallback;
}

bool _isValidSrcsetDescriptor(String descriptor) {
  if (descriptor.isEmpty) {
    return true;
  }
  for (int i = 0; i < descriptor.length; i++) {
    final int cu = descriptor.codeUnitAt(i);
    if (isAsciiWhitespace(cu) ||
        cu == 0x3A ||
        cu == 0x2F ||
        cu == 0x5C ||
        cu == 0x3C ||
        cu == 0x3E ||
        cu == 0x22 ||
        cu == 0x27) {
      return false;
    }
  }
  return true;
}

bool _isAllowedPing(String ping, MarkdownUrlPolicy urlPolicy) {
  final String trimmed = ping.trim();
  if (trimmed.isEmpty) {
    return false;
  }
  int i = 0;
  bool foundAny = false;
  while (i < trimmed.length) {
    while (i < trimmed.length && isAsciiWhitespace(trimmed.codeUnitAt(i))) {
      i++;
    }
    if (i >= trimmed.length) {
      break;
    }
    final int start = i;
    while (i < trimmed.length && !isAsciiWhitespace(trimmed.codeUnitAt(i))) {
      i++;
    }
    final String url = trimmed.substring(start, i);
    if (!urlPolicy.isAllowed(url)) {
      return false;
    }
    foundAny = true;
  }
  return foundAny;
}

bool _isSafeInlineStyle(String decodedStyle, MarkdownUrlPolicy urlPolicy) {
  // Strip CSS /* ... */ comments and decode CSS backslash escapes (`\6a `,
  // `\6a`, `\a`) before checking dangerous tokens or `url(...)` arguments.
  final String normalizedCss = _decodeCssEscapesAndStripComments(decodedStyle);
  final String compactLower = stripControlAndWhitespaceForUrl(
    normalizedCss,
  ).toLowerCase();

  if (compactLower.contains('javascript:') ||
      compactLower.contains('vbscript:') ||
      compactLower.contains('livescript:') ||
      compactLower.contains('mocha:') ||
      compactLower.contains('expression(') ||
      compactLower.contains('behavior:') ||
      compactLower.contains('-moz-binding:') ||
      compactLower.contains('-o-link') ||
      compactLower.contains('@import')) {
    return false;
  }

  // Validate every `url(...)` value in the decoded CSS.
  final String lowerCss = normalizedCss.toLowerCase();
  int search = 0;
  while (search < lowerCss.length) {
    final int urlIdx = lowerCss.indexOf('url(', search);
    if (urlIdx == -1) {
      break;
    }
    int valStart = urlIdx + 4;
    while (valStart < normalizedCss.length &&
        isAsciiWhitespace(normalizedCss.codeUnitAt(valStart))) {
      valStart++;
    }
    if (valStart >= normalizedCss.length) {
      return false;
    }
    String extracted;
    int afterClose;
    final int firstCu = normalizedCss.codeUnitAt(valStart);
    if (firstCu == 0x22 || firstCu == 0x27) {
      final int closeQ = normalizedCss.indexOf(
        firstCu == 0x22 ? '"' : "'",
        valStart + 1,
      );
      if (closeQ == -1) {
        return false;
      }
      extracted = normalizedCss.substring(valStart + 1, closeQ);
      int p = closeQ + 1;
      while (p < normalizedCss.length &&
          isAsciiWhitespace(normalizedCss.codeUnitAt(p))) {
        p++;
      }
      if (p >= normalizedCss.length || normalizedCss.codeUnitAt(p) != 0x29) {
        return false;
      }
      afterClose = p + 1;
    } else {
      final int closeParen = normalizedCss.indexOf(')', valStart);
      if (closeParen == -1) {
        return false;
      }
      extracted = normalizedCss.substring(valStart, closeParen).trim();
      afterClose = closeParen + 1;
    }
    if (!urlPolicy.isAllowed(extracted)) {
      return false;
    }
    search = afterClose;
  }

  return true;
}

String _decodeCssEscapesAndStripComments(String css) {
  if (!css.contains(r'\') && !css.contains('/*')) {
    return css;
  }
  final StringBuffer out = StringBuffer();
  int i = 0;
  final int len = css.length;
  while (i < len) {
    final int cu = css.codeUnitAt(i);
    if (cu == 0x2F && i + 1 < len && css.codeUnitAt(i + 1) == 0x2A) {
      final int endComment = css.indexOf('*/', i + 2);
      if (endComment == -1) {
        break;
      }
      i = endComment + 2;
      continue;
    }
    if (cu == 0x5C && i + 1 < len) {
      final int next = css.codeUnitAt(i + 1);
      if (next == 0x0A || next == 0x0D || next == 0x0C) {
        i += 2;
        if (next == 0x0D && i < len && css.codeUnitAt(i) == 0x0A) {
          i++;
        }
        continue;
      }
      final int firstHex = hexDigitValue(next);
      if (firstHex >= 0) {
        int val = 0;
        int digits = 0;
        int j = i + 1;
        while (j < len && digits < 6) {
          final int h = hexDigitValue(css.codeUnitAt(j));
          if (h < 0) {
            break;
          }
          val = (val << 4) | h;
          digits++;
          j++;
        }
        // Optional single whitespace after CSS hex escape.
        if (j < len && isHtmlAsciiWhitespace(css.codeUnitAt(j))) {
          j++;
        }
        final int cp = (val == 0 || val > 0x10FFFF) ? 0xFFFD : val;
        out.writeCharCode(cp);
        i = j;
        continue;
      }
      out.writeCharCode(next);
      i += 2;
      continue;
    }
    out.writeCharCode(cu);
    i++;
  }
  return out.toString();
}
