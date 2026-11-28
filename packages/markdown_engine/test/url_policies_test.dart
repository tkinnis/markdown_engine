import 'package:markdown_engine/markdown_engine.dart';
import 'package:markdown_engine/src/url_utils.dart' show percentEncodeUrl;
import 'package:test/test.dart';

final class _RemoteCase {
  const _RemoteCase(this.label, this.address, {required this.expected});

  final String label;
  final String address;
  final bool expected;
}

final class _ParityRow {
  const _ParityRow(this.label, this.url);

  final String label;
  final String url;
}

final class _NamedPolicy {
  const _NamedPolicy(this.name, this.policy);

  final String name;
  final MarkdownUrlPolicy policy;
}

final class _NamedOptions {
  const _NamedOptions(this.name, this.options);

  final String name;
  final MarkdownOptions options;
}

String _encodeHtmlAttr(String value) {
  final StringBuffer buffer = StringBuffer();
  for (int i = 0; i < value.length; i++) {
    final int cu = value.codeUnitAt(i);
    switch (cu) {
      case 0x26:
        buffer.write('&amp;');
      case 0x22:
        buffer.write('&quot;');
      case 0x3C:
        buffer.write('&lt;');
      case 0x3E:
        buffer.write('&gt;');
      case 0x0A:
        buffer.write('&#10;');
      case 0x0D:
        buffer.write('&#13;');
      default:
        buffer.writeCharCode(cu);
    }
  }
  return buffer.toString();
}

String _escapeBackslashesForMarkdown(String url) => url.replaceAll(r'\', r'\\');

List<T> _inlinesOf<T>(ParagraphNode paragraph) =>
    paragraph.children.whereType<T>().toList();

// Exact 0.2.1 URL policy reference implementation from origin/main
// (`packages/markdown_engine/lib/src/security.dart`), plus optional `<...>`
// unwrapping from 0.2.1 `MarkdownBuilderDelegates.normalizeUrlDestination`.
final RegExp _safeImageDataPattern021 = RegExp(
  r'^data:image/(?:png|jpe?g|gif|webp);base64,[A-Za-z0-9+/=]+$',
  caseSensitive: false,
);

String _stripControlAndWhitespace021(String input) {
  final StringBuffer out = StringBuffer();
  for (int i = 0; i < input.length; i++) {
    final int cu = input.codeUnitAt(i);
    if (cu <= 0x20 ||
        cu == 0x7F ||
        (cu >= 0x80 && cu <= 0x9F) ||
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
      continue;
    }
    out.writeCharCode(cu);
  }
  return out.toString();
}

String _unwrapAngleBrackets021(String input) {
  final String stripped = _stripControlAndWhitespace021(input);
  int start = 0;
  int end = stripped.length;
  while (end - start >= 2 &&
      stripped.codeUnitAt(start) == 0x3C &&
      stripped.codeUnitAt(end - 1) == 0x3E) {
    start++;
    end--;
  }
  return start == 0 ? stripped : stripped.substring(start, end);
}

bool _isAsciiAlpha021(int cu) =>
    (cu >= 0x41 && cu <= 0x5A) || (cu >= 0x61 && cu <= 0x7A);

bool _startsWithAuthorityPrefix021(String cleaned) {
  if (cleaned.length < 2) {
    return false;
  }
  final int c0 = cleaned.codeUnitAt(0);
  final int c1 = cleaned.codeUnitAt(1);
  return (c0 == 0x2F || c0 == 0x5C) && (c1 == 0x2F || c1 == 0x5C);
}

int _schemeColonIndex021(String cleaned) {
  if (cleaned.isEmpty || !_isAsciiAlpha021(cleaned.codeUnitAt(0))) {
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
    if (!(_isAsciiAlpha021(cu) ||
        (cu >= 0x30 && cu <= 0x39) ||
        cu == 0x2B ||
        cu == 0x2D ||
        cu == 0x2E)) {
      return -1;
    }
  }
  return -1;
}

bool _authorityHasUserInfoFrom021(String cleaned, int start) {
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

bool _isAllowedHost021(MarkdownUrlPolicy policy, String authorityAndRest) {
  final Set<String>? hosts = policy.allowedHosts;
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
    if (!policy.allowUserInfo) {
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
  return hosts.any((String h) => h.toLowerCase() == normalizedHost);
}

bool _isAllowed021(
  MarkdownUrlPolicy policy,
  String url, {
  bool unwrapAngles = false,
}) {
  final String cleaned = unwrapAngles
      ? _unwrapAngleBrackets021(url)
      : _stripControlAndWhitespace021(url);
  final int len = cleaned.length;
  if (len == 0) {
    return policy.allowRelative;
  }
  if (cleaned.codeUnitAt(0) == 0x23) {
    return policy.allowFragments;
  }
  final int colonIndex = _schemeColonIndex021(cleaned);
  if (colonIndex < 0) {
    if (!policy.allowRelative) {
      return false;
    }
    if (_startsWithAuthorityPrefix021(cleaned)) {
      if (!policy.allowProtocolRelative) {
        return false;
      }
      if (!policy.allowUserInfo && _authorityHasUserInfoFrom021(cleaned, 2)) {
        return false;
      }
      if (policy.allowedHosts != null) {
        return _isAllowedHost021(policy, cleaned.substring(2));
      }
      return true;
    }
    return true;
  }
  final String scheme = cleaned.substring(0, colonIndex).toLowerCase();
  if (colonIndex == 4 &&
      policy.allowSafeImageDataUrls &&
      scheme == 'data' &&
      _safeImageDataPattern021.hasMatch(cleaned)) {
    return true;
  }
  final Set<String>? allowed = policy.allowedSchemes;
  if (allowed != null) {
    if (!allowed.any((String s) => s.toLowerCase() == scheme)) {
      return false;
    }
  } else {
    if (policy.blockedSchemes.any((String s) => s.toLowerCase() == scheme)) {
      return false;
    }
  }
  final int afterStart = colonIndex + 1;
  if (afterStart < len) {
    final int c0 = cleaned.codeUnitAt(afterStart);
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
      if (!policy.allowUserInfo &&
          _authorityHasUserInfoFrom021(cleaned, authStart)) {
        return false;
      }
      if (policy.allowedHosts != null) {
        return _isAllowedHost021(policy, cleaned.substring(authStart));
      }
    }
  }
  return true;
}

String _expected021LinkAndImageHtml(MarkdownOptions options, String url) {
  final bool policyOk = _isAllowed021(
    options.urlPolicy,
    url,
    unwrapAngles: true,
  );
  final bool allowed = !options.sanitizeUrls || policyOk;
  final String linkOpen;
  final String imgTag;
  if (url.isEmpty && allowed) {
    linkOpen = '<a href="">';
    imgTag = '<img src="" alt="i" />';
  } else if (allowed && url.isNotEmpty) {
    final String encoded = percentEncodeUrl(url);
    linkOpen = '<a href="$encoded">';
    imgTag = '<img src="$encoded" alt="i" />';
  } else {
    linkOpen = '<a>';
    imgTag = '<img alt="i" />';
  }
  return '<p>${linkOpen}l</a> $imgTag</p>\n';
}

void main() {
  const MarkdownEngine engine = MarkdownEngine();

  group('0.2.1 baseline parity with defaults', () {
    test(
      'matches 0.2.1 URL decisions and rendered HTML byte-for-byte across drive letters, UNC, file:, x://host, <...>-wrapped, and mixed case',
      () {
        // Mutation: alter default allowDriveLetterPaths/imageUrlPolicy or short-circuit _isDriveLetterPath to false when allowDriveLetterPaths is false.
        const List<_ParityRow> table = <_ParityRow>[
          _ParityRow('C:/ drive path', 'C:/Users/alice/diagram.png'),
          _ParityRow('c:/ lowercase drive path', 'c:/lower/diagram.png'),
          _ParityRow(r'C:\ backslash drive', r'C:\Users\alice\diagram.png'),
          _ParityRow(r'd:\ lowercase drive', r'd:\Mixed\Diagram.PNG'),
          _ParityRow('root C:/', 'A:/'),
          _ParityRow(r'root Z:\', r'Z:\'),
          _ParityRow('UNC backslash authority', r'\\server\share\a.png'),
          _ParityRow('UNC mixed-case host', r'\\Files.Internal\Share\A.PNG'),
          _ParityRow('protocol-relative //', '//cdn.example.com/a.png'),
          _ParityRow(r'mixed-slash /\ authority', r'/\server/share/a.png'),
          _ParityRow(r'mixed-slash \/ authority', r'\/server\share\a.png'),
          _ParityRow('file:/// drive URL', 'file:///C:/Users/alice/a.png'),
          _ParityRow('FILE:/// uppercase URL', 'FILE:///D:/Assets/a.png'),
          _ParityRow('FiLe:// UNC host URL', 'FiLe://server/share/a.png'),
          _ParityRow('1-letter authority x://host', 'x://host/path/a.png'),
          _ParityRow('uppercase X://Host', 'X://Host.Example/Path.PNG'),
          _ParityRow('1-letter userinfo', 'x://user:pass@host/a.png'),
          _ParityRow(r'1-letter mixed-slash c:/\host', r'c:/\host/a.png'),
          _ParityRow(r'1-letter backslash x:\\host', r'x:\\host\a.png'),
          _ParityRow('https URL', 'https://cdn.example.com/a.png'),
          _ParityRow('mixed-case HtTpS URL', 'HtTpS://Example.COM/a.png'),
          _ParityRow('mailto scheme', 'mailto:ops@example.com'),
          _ParityRow('javascript scheme', 'javascript:alert(1)'),
          _ParityRow('mixed-case JaVaScRiPt', 'JaVaScRiPt:alert(1)'),
          _ParityRow('vbscript scheme', 'vbscript:msgbox(1)'),
          _ParityRow('safe png data', 'data:image/png;base64,iVBORw0KGgo='),
          _ParityRow('svg data URL', 'data:image/svg+xml;base64,PHN2Zz4='),
          _ParityRow('relative path', './assets/diagram.png'),
          _ParityRow('fragment', '#section-1'),
          _ParityRow('empty', ''),
        ];

        const List<_NamedPolicy> policies = <_NamedPolicy>[
          _NamedPolicy('default blocklist', MarkdownUrlPolicy()),
          _NamedPolicy('strict default', MarkdownUrlPolicy.strict()),
          _NamedPolicy(
            'strict no-relative',
            MarkdownUrlPolicy.strict(
              allowRelative: false,
              allowFragments: false,
            ),
          ),
          _NamedPolicy(
            'protocol-relative + host allowlist',
            MarkdownUrlPolicy(
              allowProtocolRelative: true,
              allowedHosts: <String>{
                'server',
                'files.internal',
                'cdn.example.com',
                'host',
              },
            ),
          ),
          _NamedPolicy(
            'safe data + file + x allowlist',
            MarkdownUrlPolicy(
              allowedSchemes: <String>{'https', 'file', 'x'},
              allowSafeImageDataUrls: true,
            ),
          ),
          _NamedPolicy(
            'userinfo permitted',
            MarkdownUrlPolicy(allowUserInfo: true),
          ),
        ];

        for (final _NamedPolicy entry in policies) {
          final String policyName = entry.name;
          final MarkdownUrlPolicy policy = entry.policy;
          for (final _ParityRow row in table) {
            expect(
              policy.isAllowed(row.url),
              equals(_isAllowed021(policy, row.url)),
              reason: '$policyName unwrapped mismatch on ${row.label}',
            );
            final String wrapped = '<${row.url}>';
            expect(
              policy.isAllowed(wrapped),
              equals(_isAllowed021(policy, wrapped, unwrapAngles: true)),
              reason: '$policyName <...>-wrapped mismatch on ${row.label}',
            );
          }
        }

        const List<_NamedOptions> presets = <_NamedOptions>[
          _NamedOptions('MarkdownOptions()', MarkdownOptions()),
          _NamedOptions(
            'MarkdownOptions.commonMark()',
            MarkdownOptions.commonMark(),
          ),
          _NamedOptions('MarkdownOptions.gfm()', MarkdownOptions.gfm()),
          _NamedOptions(
            'MarkdownOptions.extended()',
            MarkdownOptions.extended(),
          ),
        ];

        for (final _NamedOptions preset in presets) {
          final String presetName = preset.name;
          final MarkdownOptions opts = preset.options;
          for (final _ParityRow row in table) {
            final String escaped = _escapeBackslashesForMarkdown(row.url);
            final String wrappedMd = '[l](<$escaped>) ![i](<$escaped>)';
            expect(
              engine.renderToHtml(wrappedMd, options: opts),
              equals(_expected021LinkAndImageHtml(opts, row.url)),
              reason: '$presetName wrapped HTML mismatch on ${row.label}',
            );

            if (row.url.isNotEmpty) {
              final String bareMd = '[l]($escaped) ![i]($escaped)';
              expect(
                engine.renderToHtml(bareMd, options: opts),
                equals(_expected021LinkAndImageHtml(opts, row.url)),
                reason: '$presetName bare HTML mismatch on ${row.label}',
              );
            }
          }
        }
      },
    );
  });

  group('MarkdownUrlPolicy.allowDriveLetterPaths & Windows forms', () {
    test(
      'takes 0.2.1 path when allowDriveLetterPaths is false and admits C:/, C:\\, and lowercase letters when true',
      () {
        // Mutation: return allowDriveLetterPaths unconditionally on _isDriveLetterPath (breaking blocklist C:/) or fail to admit C:/, c:/, C:\, or d:\ when true.
        const MarkdownUrlPolicy strictOff = MarkdownUrlPolicy.strict();
        const MarkdownUrlPolicy blocklistOff = MarkdownUrlPolicy();
        const MarkdownUrlPolicy strictOn = MarkdownUrlPolicy.strict(
          allowDriveLetterPaths: true,
        );
        const MarkdownUrlPolicy blocklistOn = MarkdownUrlPolicy(
          allowDriveLetterPaths: true,
        );
        const MarkdownUrlPolicy explicitBlockC = MarkdownUrlPolicy(
          blockedSchemes: <String>{'c', 'd'},
          allowRelative: false,
        );
        const MarkdownUrlPolicy explicitBlockCWithDrive = MarkdownUrlPolicy(
          blockedSchemes: <String>{'c', 'd'},
          allowRelative: false,
          allowDriveLetterPaths: true,
        );

        expect(strictOff.allowDriveLetterPaths, isFalse);
        expect(blocklistOff.allowDriveLetterPaths, isFalse);

        // Option off on strict allowlist: all four forms rejected (0.2.1 path).
        expect(strictOff.isAllowed('C:/Users/alice/diagram.png'), isFalse);
        expect(strictOff.isAllowed('c:/lower/diagram.png'), isFalse);
        expect(strictOff.isAllowed(r'C:\Users\alice\diagram.png'), isFalse);
        expect(strictOff.isAllowed(r'd:\Mixed\Diagram.PNG'), isFalse);

        // Option off on blocklist: forward-slash C:/ and c:/ pass as 1-letter
        // scheme (0.2.1 path), while backslash C:\ and d:\ hit the backslash
        // guard (0.2.1 path).
        expect(blocklistOff.isAllowed('C:/Users/alice/diagram.png'), isTrue);
        expect(blocklistOff.isAllowed('c:/lower/diagram.png'), isTrue);
        expect(blocklistOff.isAllowed(r'C:\Users\alice\diagram.png'), isFalse);
        expect(blocklistOff.isAllowed(r'd:\Mixed\Diagram.PNG'), isFalse);
        expect(
          engine.renderToHtml(
            '![x](C:/Users/alice/diagram.png)',
            options: const MarkdownOptions.gfm(),
          ),
          equals('<p><img src="C:/Users/alice/diagram.png" alt="x" /></p>\n'),
        );
        expect(
          engine.renderToHtml(
            r'![x](C:\Users\alice\diagram.png)',
            options: const MarkdownOptions.gfm(),
          ),
          equals('<p><img alt="x" /></p>\n'),
        );

        // Explicit scheme blocklist rejects C:/ when off, admits when on.
        expect(explicitBlockC.isAllowed('C:/Users/alice/diagram.png'), isFalse);
        expect(explicitBlockC.isAllowed('c:/lower/diagram.png'), isFalse);
        expect(
          explicitBlockCWithDrive.isAllowed('C:/Users/alice/diagram.png'),
          isTrue,
        );
        expect(
          explicitBlockCWithDrive.isAllowed('c:/lower/diagram.png'),
          isTrue,
        );

        // Option on: both strict and blocklist admit C:/, c:/, C:\, and d:\.
        for (final MarkdownUrlPolicy onPolicy in <MarkdownUrlPolicy>[
          strictOn,
          blocklistOn,
          explicitBlockCWithDrive,
        ]) {
          expect(onPolicy.isAllowed('C:/Users/alice/diagram.png'), isTrue);
          expect(onPolicy.isAllowed('c:/lower/diagram.png'), isTrue);
          expect(onPolicy.isAllowed(r'C:\Users\alice\diagram.png'), isTrue);
          expect(onPolicy.isAllowed(r'd:\Mixed\Diagram.PNG'), isTrue);
          expect(onPolicy.isAllowed('A:/'), isTrue);
          expect(onPolicy.isAllowed(r'z:\'), isTrue);
          expect(onPolicy.isAllowed(' \tC:/padded/diagram.png\n '), isTrue);
        }
      },
    );

    test(
      'rejects 1-letter authority URIs (x://host, x:\\\\host, c:/\\host, c:\\/host) as drive-letter paths',
      () {
        // Mutation: omit the 4th-character separator check (`/` or `\`) in _isDriveLetterPath.
        const MarkdownUrlPolicy strictWithDrive = MarkdownUrlPolicy.strict(
          allowedSchemes: <String>{'https'},
          allowedHosts: <String>{'cdn.trusted.com'},
          allowRelative: false,
          allowFragments: false,
          allowUserInfo: false,
          allowDriveLetterPaths: true,
        );

        expect(
          strictWithDrive.isAllowed('x://user:pass@evil.example.com/img.png'),
          isFalse,
        );
        expect(
          strictWithDrive.isAllowed('x://cdn.trusted.com/img.png'),
          isFalse,
        );
        expect(
          strictWithDrive.isAllowed('C://evil.example.com/img.png'),
          isFalse,
        );
        expect(
          strictWithDrive.isAllowed(r'x:\\evil.example.com\img.png'),
          isFalse,
        );
        expect(
          strictWithDrive.isAllowed(r'c:/\evil.example.com/img.png'),
          isFalse,
        );
        expect(
          strictWithDrive.isAllowed(r'c:\/evil.example.com/img.png'),
          isFalse,
        );

        // When scheme 'x' is explicitly allowlisted, authority host, userinfo,
        // and backslash-authority checks still apply to x:// URIs.
        const MarkdownUrlPolicy xSchemePolicy = MarkdownUrlPolicy(
          allowedSchemes: <String>{'x'},
          allowedHosts: <String>{'cdn.trusted.com'},
          allowUserInfo: false,
          allowDriveLetterPaths: true,
        );
        expect(xSchemePolicy.isAllowed('x://cdn.trusted.com/img.png'), isTrue);
        expect(
          xSchemePolicy.isAllowed('x://evil.example.com/img.png'),
          isFalse,
        );
        expect(
          xSchemePolicy.isAllowed('x://user:pass@cdn.trusted.com/img.png'),
          isFalse,
        );
        expect(
          xSchemePolicy.isAllowed(r'x:/\cdn.trusted.com/img.png'),
          isFalse,
        );
        expect(
          xSchemePolicy.isAllowed(r'x:\\cdn.trusted.com\img.png'),
          isFalse,
        );

        expect(
          strictWithDrive.isAllowed('C:relative-without-slash.png'),
          isFalse,
        );
        expect(strictWithDrive.isAllowed('1:/not-a-drive.png'), isFalse);
        expect(strictWithDrive.isAllowed('ab:/two-letter-scheme.png'), isFalse);
        expect(strictWithDrive.isAllowed('javascript:alert(1)'), isFalse);
        expect(strictWithDrive.isAllowed('vbscript:msgbox(1)'), isFalse);
        expect(
          strictWithDrive.isAllowed('data:text/html;base64,PHNjcmlwdD4='),
          isFalse,
        );

        // isRemoteImageAddress classifies 1-letter authority URIs as remote.
        expect(isRemoteImageAddress('x://cdn.example.com/img.png'), isTrue);
        expect(isRemoteImageAddress('X://CDN.EXAMPLE.COM/img.png'), isTrue);
        expect(isRemoteImageAddress(r'x:\\evil.example.com\img.png'), isTrue);
        expect(isRemoteImageAddress(r'c:/\evil.example.com/img.png'), isTrue);
        expect(isRemoteImageAddress(r'c:\/evil.example.com/img.png'), isTrue);
      },
    );

    test(
      'enforces authority, host, and case-insensitive scheme rules on UNC and file: URLs',
      () {
        // Mutation: treat UNC paths as local relative paths, ignore userinfo/hosts, or match schemes case-sensitively.
        const MarkdownUrlPolicy defaultStrict = MarkdownUrlPolicy.strict();
        expect(defaultStrict.isAllowed(r'\\server\share\a.png'), isFalse);
        expect(defaultStrict.isAllowed('//server/share/a.png'), isFalse);
        expect(defaultStrict.isAllowed(r'/\server/share/a.png'), isFalse);
        expect(defaultStrict.isAllowed(r'\/server\share\a.png'), isFalse);

        const MarkdownUrlPolicy uncAllowed = MarkdownUrlPolicy(
          allowProtocolRelative: true,
          allowedHosts: <String>{'files.internal'},
        );
        expect(uncAllowed.isAllowed(r'\\files.internal\share\a.png'), isTrue);
        expect(uncAllowed.isAllowed('//FILES.INTERNAL/share/a.png'), isTrue);
        expect(uncAllowed.isAllowed(r'/\files.internal/share/a.png'), isTrue);
        expect(uncAllowed.isAllowed(r'\/files.internal\share\a.png'), isTrue);
        expect(uncAllowed.isAllowed(r'\\other.internal\share\a.png'), isFalse);
        expect(
          uncAllowed.isAllowed(r'\\user@files.internal\share\a.png'),
          isFalse,
        );

        const MarkdownUrlPolicy filePolicy = MarkdownUrlPolicy(
          allowedSchemes: <String>{'https', 'file'},
        );
        expect(filePolicy.isAllowed('file:///C:/Users/alice/a.png'), isTrue);
        expect(filePolicy.isAllowed('FILE:///C:/Users/alice/a.png'), isTrue);
        expect(filePolicy.isAllowed('FiLe:///d:/Assets/a.png'), isTrue);
        expect(filePolicy.isAllowed('file://server/share/a.png'), isTrue);
        expect(filePolicy.isAllowed('file://user@server/share/a.png'), isFalse);
        expect(filePolicy.isAllowed(r'file:\\server\share\a.png'), isFalse);
        expect(filePolicy.isAllowed('HtTpS://Example.COM/a.png'), isTrue);
      },
    );

    test(
      'includes allowDriveLetterPaths in MarkdownUrlPolicy equality and hashCode',
      () {
        // Mutation: omit allowDriveLetterPaths from operator == or hashCode.
        const MarkdownUrlPolicy base = MarkdownUrlPolicy.strict();
        const MarkdownUrlPolicy withDrive = MarkdownUrlPolicy.strict(
          allowDriveLetterPaths: true,
        );
        const MarkdownUrlPolicy withDriveCopy = MarkdownUrlPolicy.strict(
          allowDriveLetterPaths: true,
        );

        expect(base, isNot(equals(withDrive)));
        expect(withDrive, equals(withDriveCopy));
        expect(withDrive.hashCode, equals(withDriveCopy.hashCode));
        expect(withDrive.hashCode, isNot(equals(base.hashCode)));
      },
    );
  });

  group('MarkdownOptions.imageUrlPolicy & <picture> srcset validation', () {
    test(
      'defaults imageUrlPolicy to null and falls back to urlPolicy across presets, copyWith, ==, and hashCode',
      () {
        // Mutation: default imageUrlPolicy to a fixed constant or omit it from copyWith, ==, or hashCode.
        const List<MarkdownOptions> presets = <MarkdownOptions>[
          MarkdownOptions(),
          MarkdownOptions.commonMark(),
          MarkdownOptions.gfm(),
          MarkdownOptions.extended(),
        ];
        for (final MarkdownOptions preset in presets) {
          expect(preset.imageUrlPolicy, isNull);
          expect(
            identical(preset.effectiveImageUrlPolicy, preset.urlPolicy),
            isTrue,
          );
        }

        const MarkdownUrlPolicy imageOnly = MarkdownUrlPolicy.strict(
          allowDriveLetterPaths: true,
          allowSafeImageDataUrls: true,
        );
        const MarkdownOptions defaultOptions = MarkdownOptions();
        final MarkdownOptions updated = defaultOptions.copyWith(
          imageUrlPolicy: imageOnly,
        );
        expect(updated.imageUrlPolicy, equals(imageOnly));
        expect(updated.effectiveImageUrlPolicy, equals(imageOnly));
        expect(updated, isNot(equals(defaultOptions)));

        final MarkdownOptions preserved = updated.copyWith(gfmTables: false);
        expect(preserved.imageUrlPolicy, equals(imageOnly));
        expect(
          updated.hashCode,
          equals(const MarkdownOptions(imageUrlPolicy: imageOnly).hashCode),
        );
        expect(updated.hashCode, isNot(equals(defaultOptions.hashCode)));
      },
    );

    test(
      'applies allowlist imageUrlPolicy in inline parser for Markdown images, reference images, inline <img>, and <picture> while links keep urlPolicy',
      () {
        // Mutation: consult options.urlPolicy instead of options.effectiveImageUrlPolicy in _makeImageNode/_sanitizeDestination/_sanitizeSrcset, or ignore allowDriveLetterPaths on C:/ and c:/.
        const MarkdownOptions options = MarkdownOptions(
          urlPolicy: MarkdownUrlPolicy(
            allowedSchemes: <String>{'https'},
            allowRelative: false,
            allowFragments: false,
          ),
          imageUrlPolicy: MarkdownUrlPolicy(
            allowedSchemes: <String>{'https', 'file'},
            allowRelative: false,
            allowFragments: false,
            allowSafeImageDataUrls: true,
            allowDriveLetterPaths: true,
          ),
        );

        const String source =
            '[shared]: C:/shots/ref.png\n'
            '[shared-lower]: c:/shots/lower.png\n\n'
            r'![win](C:\shots\pic.png) '
            '![data](data:image/png;base64,iVBORw0KGgo=) '
            '![ref-img][shared] '
            '![ref-lower][shared-lower] '
            '[ref-link][shared] '
            '[ref-lower-link][shared-lower] '
            '[bad-link](data:image/png;base64,iVBORw0KGgo=) '
            '[ok-link](https://example.com) '
            '<img src="file:///C:/shots/inline.png" alt="inline"> '
            '<picture>'
            '<source media="(prefers-color-scheme: dark)" srcset="C:/shots/dark.png 1x, c:/shots/dark-2x.png 2x">'
            r'<img src="C:\shots\light.png" alt="theme">'
            '</picture> '
            '<picture>'
            '<source media="(prefers-color-scheme: dark)" srcset="javascript:alert(1)">'
            '<img src="vbscript:msgbox(1)" alt="blocked-pic">'
            '</picture>';

        final MarkdownDocument doc = engine.parse(source, options: options);
        final ParagraphNode para = doc.blocks.single as ParagraphNode;
        final List<ImageNode> images = _inlinesOf<ImageNode>(para);
        final List<LinkNode> links = _inlinesOf<LinkNode>(para);
        final List<PictureInlineNode> pictures = _inlinesOf<PictureInlineNode>(
          para,
        );

        expect(
          images.map((ImageNode n) => n.destination).toList(),
          equals(<String>[
            r'C:\shots\pic.png',
            'data:image/png;base64,iVBORw0KGgo=',
            'C:/shots/ref.png',
            'c:/shots/lower.png',
            'file:///C:/shots/inline.png',
          ]),
        );
        expect(
          links.map((LinkNode n) => n.destination).toList(),
          equals(<String>['', '', '', 'https://example.com']),
        );
        expect(pictures, hasLength(2));
        expect(
          pictures[0].darkSource,
          equals('C:/shots/dark.png 1x, c:/shots/dark-2x.png 2x'),
        );
        expect(pictures[0].lightSource, equals(r'C:\shots\light.png'));
        expect(pictures[1].darkSource, isEmpty);
        expect(pictures[1].lightSource, isEmpty);

        // Verify C:/ and c:/ fail under the same allowlist when allowDriveLetterPaths is false.
        final MarkdownDocument offDoc = engine.parse(
          source,
          options: options.copyWith(
            imageUrlPolicy: const MarkdownUrlPolicy(
              allowedSchemes: <String>{'https', 'file'},
              allowRelative: false,
              allowFragments: false,
              allowSafeImageDataUrls: true,
              allowDriveLetterPaths: false,
            ),
          ),
        );
        final ParagraphNode offPara = offDoc.blocks.single as ParagraphNode;
        final List<ImageNode> offImgs = _inlinesOf<ImageNode>(offPara);
        expect(
          offImgs.map((ImageNode n) => n.destination).toList(),
          equals(<String>[
            '',
            'data:image/png;base64,iVBORw0KGgo=',
            '',
            '',
            'file:///C:/shots/inline.png',
          ]),
        );
        final List<PictureInlineNode> offPics = _inlinesOf<PictureInlineNode>(
          offPara,
        );
        expect(offPics[0].darkSource, isEmpty);
        expect(offPics[0].lightSource, isEmpty);
      },
    );

    test(
      'parses <picture> <source srcset> per candidate and rejects mixed allowed and blocked srcsets across parse, HTML, and collector',
      () {
        // Mutation: validate <picture> srcset as one URL via sanitize(url) or push concatenated srcset text into remoteImageAddresses.
        const MarkdownUrlPolicy trustedCdnPolicy = MarkdownUrlPolicy(
          allowedSchemes: <String>{'https'},
          allowedHosts: <String>{'cdn.example.com'},
          allowRelative: false,
          allowFragments: false,
        );
        const MarkdownOptions options = MarkdownOptions(
          urlPolicy: trustedCdnPolicy,
          imageUrlPolicy: trustedCdnPolicy,
        );

        // Mixed allowed + blocked without space after comma (review reproducer).
        const String mixedNoSpace =
            'See <picture>'
            '<source media="(prefers-color-scheme: dark)" srcset="https://cdn.example.com/dark-1x.png,http://evil.example.com/dark-2x.png">'
            '<img src="https://cdn.example.com/light.png" alt="t">'
            '</picture>';
        final MarkdownDocument mDoc1 = engine.parse(
          mixedNoSpace,
          options: options,
        );
        final ParagraphNode mPara1 = mDoc1.blocks.single as ParagraphNode;
        final PictureInlineNode mixedPic1 =
            mPara1.children[1] as PictureInlineNode;
        expect(mixedPic1.darkSource, isEmpty);
        expect(
          mixedPic1.lightSource,
          equals('https://cdn.example.com/light.png'),
        );
        expect(
          mDoc1.toHtml(),
          equals(
            '<p>See <picture><img src="https://cdn.example.com/light.png" alt="t"></picture></p>\n',
          ),
        );
        expect(
          mDoc1.remoteImageAddresses,
          equals(<String>['https://cdn.example.com/light.png']),
        );

        // Mixed allowed + blocked with density/width descriptors.
        const String mixedWithDescriptors =
            'See <picture>'
            '<source media="(prefers-color-scheme: dark)" srcset="https://cdn.example.com/dark-1x.png 1x, https://evil.example.com/dark-2x.png 2x">'
            '<img src="https://cdn.example.com/light.png" alt="t">'
            '</picture>';
        final MarkdownDocument mixedDescDoc = engine.parse(
          mixedWithDescriptors,
          options: options,
        );
        expect(mixedDescDoc.toHtml(), isNot(contains('evil.example.com')));
        expect(mixedDescDoc.toHtml(), isNot(contains('srcset=')));
        expect(
          mixedDescDoc.remoteImageAddresses,
          equals(<String>['https://cdn.example.com/light.png']),
        );

        // Multi-candidate srcset where every candidate is allowed: preserves
        // descriptors in HTML and records each candidate URL individually.
        const String allAllowed =
            'See <picture>'
            '<source media="(prefers-color-scheme: dark)" srcset="https://cdn.example.com/dark-1x.png 1x, https://cdn.example.com/dark-2x.png 2x">'
            '<img src="https://cdn.example.com/light.png" alt="t">'
            '</picture>';
        final MarkdownDocument allowedDoc = engine.parse(
          allAllowed,
          options: options,
        );
        const String expectedAllowedHtml =
            '<p>See <picture>'
            '<source media="(prefers-color-scheme: dark)" srcset="https://cdn.example.com/dark-1x.png 1x, https://cdn.example.com/dark-2x.png 2x">'
            '<img src="https://cdn.example.com/light.png" alt="t">'
            '</picture></p>\n';
        expect(allowedDoc.toHtml(), equals(expectedAllowedHtml));
        expect(
          allowedDoc.remoteImageAddresses,
          equals(<String>[
            'https://cdn.example.com/light.png',
            'https://cdn.example.com/dark-1x.png',
            'https://cdn.example.com/dark-2x.png',
          ]),
        );

        // Direct HtmlRenderer defense-in-depth on manually constructed AST node.
        const String mixedSrcset =
            'https://cdn.example.com/dark-1x.png 1x, '
            'http://evil.example.com/dark-2x.png 2x';
        const HtmlRenderer renderer = HtmlRenderer(options: options);
        final String renderedAst = renderer.render(<MarkdownBlockNode>[
          const ParagraphNode(
            blockId: 'b-1',
            children: <MarkdownInlineNode>[
              PictureInlineNode(
                lightSource: 'https://cdn.example.com/light.png',
                darkSource: mixedSrcset,
                alt: 't',
              ),
            ],
          ),
        ]);
        expect(
          renderedAst,
          equals(
            '<p><picture><img src="https://cdn.example.com/light.png" alt="t"></picture></p>\n',
          ),
        );
      },
    );

    test(
      'applies imageUrlPolicy in HtmlRenderer across ImageNode, PictureInlineNode, and sanitized raw HTML <img>/<source>',
      () {
        // Mutation: consult options.urlPolicy in HtmlRenderer (ImageNode, PictureInlineNode, or sanitizeRawHtml).
        const MarkdownOptions options = MarkdownOptions(
          sanitizeHtml: true,
          urlPolicy: MarkdownUrlPolicy(
            allowedSchemes: <String>{'https'},
            allowRelative: false,
            allowFragments: false,
          ),
          imageUrlPolicy: MarkdownUrlPolicy(
            allowedSchemes: <String>{'https', 'file'},
            allowRelative: false,
            allowDriveLetterPaths: true,
          ),
        );

        const HtmlRenderer renderer = HtmlRenderer(options: options);
        final String astHtml = renderer.render(<MarkdownBlockNode>[
          ParagraphNode(
            blockId: 'b-1',
            children: <MarkdownInlineNode>[
              ImageNode(destination: r'C:\shots\pic.png', alt: 'win'),
              const ImageNode(destination: 'javascript:alert(1)', alt: 'xss'),
              const PictureInlineNode(
                lightSource: 'file:///C:/light.png',
                darkSource: 'javascript:alert(1)',
                alt: 'pic',
              ),
              LinkNode(
                destination: 'file:///C:/light.png',
                children: const <MarkdownInlineNode>[TextNode('file-link')],
              ),
            ],
          ),
        ]);

        expect(
          astHtml,
          contains('<img src="C:%5Cshots%5Cpic.png" alt="win" />'),
        );
        expect(astHtml, contains('<img alt="xss" />'));
        expect(
          astHtml,
          contains(
            '<picture><img src="file:///C:/light.png" alt="pic"></picture>',
          ),
        );
        expect(astHtml, contains('<a>file-link</a>'));

        const String rawHtmlDoc =
            '<div>'
            '<a href="file:///C:/doc.md">doc</a>'
            '<img src="file:///C:/img.png" srcset="C:/img-1x.png 1x, C:/img-2x.png 2x" alt="ok">'
            '<img src="javascript:alert(1)" srcset="C:/img-1x.png 1x, javascript:alert(1) 2x" alt="bad">'
            '</div>\n\n'
            '<picture>\n'
            '<source media="(prefers-color-scheme: dark)" srcset="file:///C:/dark.png 2x">\n'
            r'<img src="C:\light.png" alt="themed">'
            '\n</picture>\n';

        final String sanitized = engine.renderToHtml(
          rawHtmlDoc,
          options: options,
        );
        expect(sanitized, contains('<a>doc</a>'));
        expect(
          sanitized,
          contains(
            '<img src="file:///C:/img.png" srcset="C:/img-1x.png 1x, C:/img-2x.png 2x" alt="ok">',
          ),
        );
        expect(sanitized, contains('<img alt="bad">'));
        expect(
          sanitized,
          contains(
            '<source media="(prefers-color-scheme: dark)" srcset="file:///C:/dark.png 2x">',
          ),
        );
        expect(sanitized, contains(r'<img src="C:\light.png" alt="themed">'));

        // Also verify when imageUrlPolicy is stricter than urlPolicy.
        const MarkdownOptions stricterImages = MarkdownOptions(
          sanitizeHtml: true,
          urlPolicy: MarkdownUrlPolicy(
            allowedSchemes: <String>{'http', 'https'},
          ),
          imageUrlPolicy: MarkdownUrlPolicy(allowedSchemes: <String>{'https'}),
        );
        const String strictImgDoc =
            '[http-link](http://example.com) '
            '![http-img](http://example.com/a.png)\n\n'
            '<div><img src="http://example.com/raw.png" alt="raw"></div>\n';
        final String strictImgHtml = engine.renderToHtml(
          strictImgDoc,
          options: stricterImages,
        );
        expect(
          strictImgHtml,
          contains('<a href="http://example.com">http-link</a>'),
        );
        expect(strictImgHtml, contains('<img alt="http-img" />'));
        expect(strictImgHtml, contains('<img alt="raw">'));
      },
    );

    test(
      'collects remoteImageAddresses using imageUrlPolicy across full and incremental parses',
      () {
        // Mutation: filter remoteImageAddresses with options.urlPolicy instead of options.effectiveImageUrlPolicy.
        const MarkdownOptions options = MarkdownOptions(
          urlPolicy: MarkdownUrlPolicy(
            allowedSchemes: <String>{'https'},
            allowedHosts: <String>{'links.example.com'},
            allowRelative: false,
          ),
          imageUrlPolicy: MarkdownUrlPolicy(
            allowedSchemes: <String>{'https', 'ftp', 'file'},
            allowProtocolRelative: true,
            allowDriveLetterPaths: true,
          ),
        );

        const String initial =
            '![https](https://cdn.example.com/a.png)\n\n'
            '![ftp](ftp://files.example.com/b.png)\n\n'
            '![file](file:///C:/Users/alice/c.png)\n\n'
            '![proto](//cdn.example.com/d.png)\n\n'
            r'![unc-html](<\\\\server\\share\\e.png>)'
            '\n\n'
            '![local-drive](C:/Users/alice/local.png)\n\n'
            '![blocked-http](http://cdn.example.com/blocked.png)\n';

        final MarkdownDocument fullDoc = engine.parse(
          initial,
          options: options,
        );
        expect(
          fullDoc.remoteImageAddresses,
          equals(<String>[
            'https://cdn.example.com/a.png',
            'ftp://files.example.com/b.png',
            'file:///C:/Users/alice/c.png',
            '//cdn.example.com/d.png',
            r'\\server\share\e.png',
          ]),
        );

        const IncrementalMarkdownParser incremental =
            IncrementalMarkdownParser();
        final IncrementalParseResult v1 = incremental.parseIncremental(
          initial,
          options: options,
        );
        expect(
          v1.document.remoteImageAddresses,
          equals(fullDoc.remoteImageAddresses),
        );

        const String edited = '$initial\n![added](FILE:///D:/Archive/f.png)\n';
        final IncrementalParseResult v2 = incremental.parseIncremental(
          edited,
          previousResult: v1,
          options: options,
        );
        expect(
          v2.document.remoteImageAddresses,
          equals(<String>[
            ...fullDoc.remoteImageAddresses,
            'FILE:///D:/Archive/f.png',
          ]),
        );
      },
    );
  });

  group('Shared normaliser & remote-image agreement', () {
    test(
      'unwraps <...> identically across MarkdownUrlPolicy and isRemoteImageAddress',
      () {
        // Mutation: omit <...> unwrapping from MarkdownUrlPolicy._isAllowedSlow or omit c0 != 0x3C from the ASCII fast path.
        const MarkdownUrlPolicy defaultStrict = MarkdownUrlPolicy.strict();
        expect(defaultStrict.isAllowed('<//cdn.example.com/a.png>'), isFalse);
        expect(defaultStrict.isAllowed('<<//cdn.example.com/a.png>>'), isFalse);
        expect(defaultStrict.isAllowed('<javascript:alert(1)>'), isFalse);
        expect(
          defaultStrict.isAllowed(' < \tjavascript:alert(1)\n > '),
          isFalse,
        );

        const MarkdownUrlPolicy noRelDrivePolicy = MarkdownUrlPolicy(
          allowedSchemes: <String>{'https'},
          allowRelative: false,
          allowFragments: false,
          allowDriveLetterPaths: true,
        );
        expect(
          noRelDrivePolicy.isAllowed('<https://cdn.example.com/a.png>'),
          isTrue,
        );
        expect(
          noRelDrivePolicy.isAllowed(r'<C:\Workspace\Docs\a.png>'),
          isTrue,
        );
        expect(noRelDrivePolicy.isAllowed('<c:/workspace/docs/a.png>'), isTrue);

        final MarkdownDocument protoDoc = engine.parse(
          'See <img src="&lt;//cdn.example.com/a.png&gt;" alt="x">.',
        );
        final ParagraphNode protoPara = protoDoc.blocks.single as ParagraphNode;
        final ImageNode protoImg = protoPara.children[1] as ImageNode;
        expect(protoImg.destination, isEmpty);
        expect(isRemoteImageAddress(protoImg.destination), isFalse);
        expect(protoDoc.remoteImageAddresses, isEmpty);

        final MarkdownDocument jsDoc = engine.parse(
          'See <img src="&lt;javascript:alert(1)&gt;" alt="x">.',
        );
        final ParagraphNode jsPara = jsDoc.blocks.single as ParagraphNode;
        final ImageNode jsImg = jsPara.children[1] as ImageNode;
        expect(jsImg.destination, isEmpty);
        expect(jsDoc.remoteImageAddresses, isEmpty);
      },
    );

    test(
      'agrees between MarkdownUrlPolicy, isRemoteImageAddress, and MarkdownDocument.remoteImageAddresses across schemes, Windows forms, and <...>-wrapped forms',
      () {
        // Mutation: normalise <...> differently between MarkdownUrlPolicy and isRemoteImageAddress, keep http/https///-only matching in ast_walkers.dart, or misclassify C:/, C:\, or x://host.
        const List<_RemoteCase> cases = <_RemoteCase>[
          _RemoteCase(
            'https URL',
            'https://cdn.example.com/img.png',
            expected: true,
          ),
          _RemoteCase('http', 'http://cdn.example.com/img.png', expected: true),
          _RemoteCase(
            'mixed-case HTTPS',
            'HtTpS://Example.COM/img.png',
            expected: true,
          ),
          _RemoteCase(
            'ftp URL',
            'ftp://files.example.com/img.png',
            expected: true,
          ),
          _RemoteCase(
            'smb URL',
            'smb://nas.local/share/img.png',
            expected: true,
          ),
          _RemoteCase(
            'file URL with drive letter',
            'file:///C:/Users/alice/img.png',
            expected: true,
          ),
          _RemoteCase(
            'uppercase FILE URL',
            'FILE:///D:/Assets/img.png',
            expected: true,
          ),
          _RemoteCase(
            'file URL with UNC host',
            'file://server/share/img.png',
            expected: true,
          ),
          _RemoteCase(
            '1-letter authority x://host',
            'x://cdn.example.com/img.png',
            expected: true,
          ),
          _RemoteCase(
            '1-letter mixed-slash c:/\\host',
            r'c:/\evil.example.com/img.png',
            expected: true,
          ),
          _RemoteCase('mailto', 'mailto:ops@example.com', expected: true),
          _RemoteCase(
            'custom RFC 3986 scheme',
            'app+asset-v2.0://bundle/img.png',
            expected: true,
          ),
          _RemoteCase(
            'protocol-relative //',
            '//cdn.example.com/img.png',
            expected: true,
          ),
          _RemoteCase('UNC', r'\\server\share\img.png', expected: true),
          _RemoteCase(
            'mixed slash authority /\\',
            r'/\server/share/img.png',
            expected: true,
          ),
          _RemoteCase(
            'mixed slash authority \\/',
            r'\/server\share/img.png',
            expected: true,
          ),
          _RemoteCase(
            'angle-bracketed https',
            '<https://cdn.example.com/img.png>',
            expected: true,
          ),
          _RemoteCase(
            'double-angle-bracketed https',
            '<<https://cdn.example.com/img.png>>',
            expected: true,
          ),
          _RemoteCase(
            'angle-bracketed protocol-relative //',
            '<//cdn.example.com/img.png>',
            expected: true,
          ),
          _RemoteCase(
            'angle-bracketed UNC',
            r'<\\server\share\img.png>',
            expected: true,
          ),
          _RemoteCase(
            'angle-bracketed javascript',
            '<javascript:alert(1)>',
            expected: true,
          ),
          _RemoteCase(
            'angle-bracketed x://host',
            '<x://cdn.example.com/img.png>',
            expected: true,
          ),
          _RemoteCase(
            'whitespace-obfuscated http',
            ' \tht\ntp://cdn.example.com/img.png ',
            expected: true,
          ),
          _RemoteCase(
            'base64 data URI',
            'data:image/png;base64,iVBORw0KGgo=',
            expected: false,
          ),
          _RemoteCase(
            'angle-bracketed base64 data URI',
            '<data:image/png;base64,iVBORw0KGgo=>',
            expected: false,
          ),
          _RemoteCase(
            'uppercase DATA URI',
            'DATA:image/svg+xml;utf8,<svg/>',
            expected: false,
          ),
          _RemoteCase('C:/', 'C:/Users/alice/img.png', expected: false),
          _RemoteCase(r'C:\', r'C:\Users\alice\img.png', expected: false),
          _RemoteCase('c:/', 'c:/users/alice/img.png', expected: false),
          _RemoteCase(r'd:\', r'd:\Assets\Logo.png', expected: false),
          _RemoteCase(
            'angle-bracketed C:/',
            '<C:/Users/alice/img.png>',
            expected: false,
          ),
          _RemoteCase(
            r'angle-bracketed C:\',
            r'<C:\Users\alice\img.png>',
            expected: false,
          ),
          _RemoteCase('dot-rel', './assets/img.png', expected: false),
          _RemoteCase(
            'angle-bracketed dot-rel',
            '<./assets/img.png>',
            expected: false,
          ),
          _RemoteCase('bare-rel', 'assets/img.png', expected: false),
          _RemoteCase('root-rel', '/assets/img.png', expected: false),
          _RemoteCase('colon-after-slash', 'a/v1:2/img.png', expected: false),
          _RemoteCase('fragment', '#diagram', expected: false),
          _RemoteCase('angle-frag', '<#diagram>', expected: false),
          _RemoteCase('empty', '', expected: false),
          _RemoteCase('empty angle brackets', '<>', expected: false),
          _RemoteCase('whitespace-only', '   \t\n ', expected: false),
        ];

        const List<_NamedOptions> configs = <_NamedOptions>[
          _NamedOptions('default strict', MarkdownOptions()),
          _NamedOptions(
            'drive+proto+data strict',
            MarkdownOptions(
              imageUrlPolicy: MarkdownUrlPolicy.strict(
                allowRelative: false,
                allowDriveLetterPaths: true,
                allowProtocolRelative: true,
                allowSafeImageDataUrls: true,
              ),
            ),
          ),
        ];

        for (final _RemoteCase row in cases) {
          final bool predicateResult = isRemoteImageAddress(row.address);
          expect(
            isRemoteImageAddress('<${row.address}>'),
            equals(predicateResult),
            reason: 'isRemoteImageAddress wrapping invariance on ${row.label}',
          );

          final String encoded = _encodeHtmlAttr(row.address);

          final MarkdownDocument rawDoc = engine.parse(
            'See <img src="$encoded" alt="x">.',
            options: const MarkdownOptions(sanitizeUrls: false),
          );
          final ParagraphNode rawPara = rawDoc.blocks.single as ParagraphNode;
          final ImageNode rawImg = rawPara.children[1] as ImageNode;
          expect(rawImg.destination, equals(row.address), reason: row.label);
          expect(
            rawDoc.remoteImageAddresses.isNotEmpty,
            equals(predicateResult),
            reason: 'Unsanitized collector mismatch on ${row.label}',
          );
          expect(
            predicateResult,
            equals(row.expected),
            reason: 'Unexpected verdict on ${row.label}',
          );

          for (final _NamedOptions cfg in configs) {
            final String cfgName = cfg.name;
            final MarkdownOptions opts = cfg.options;
            final MarkdownUrlPolicy imgPolicy = opts.effectiveImageUrlPolicy;
            expect(
              imgPolicy.isAllowed('<${row.address}>'),
              equals(imgPolicy.isAllowed(row.address)),
              reason: '$cfgName policy wrapping invariance on ${row.label}',
            );

            final MarkdownDocument sanDoc = engine.parse(
              'See <img src="$encoded" alt="x">.',
              options: opts,
            );
            final ParagraphNode sanPara = sanDoc.blocks.single as ParagraphNode;
            final ImageNode sanImg = sanPara.children[1] as ImageNode;
            final bool sanPred = isRemoteImageAddress(sanImg.destination);
            expect(
              sanDoc.remoteImageAddresses.isNotEmpty,
              equals(sanPred),
              reason: '$cfgName collector vs predicate on ${row.label}',
            );
            expect(
              sanDoc.remoteImageAddresses.isNotEmpty,
              equals(imgPolicy.isAllowed(row.address) && predicateResult),
              reason: '$cfgName collector vs policy&&predicate on ${row.label}',
            );
          }
        }
      },
    );
  });
}
