import 'package:flutter_test/flutter_test.dart';
import 'package:markdown_engine/markdown_engine.dart' show ParagraphNode;
import 'package:markdown_engine_flutter/markdown_engine_flutter.dart';

final class _RemoteCase {
  const _RemoteCase(this.label, this.address, {required this.expected});

  final String label;
  final String address;
  final bool expected;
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

void main() {
  const MarkdownEngine engine = MarkdownEngine();

  group('Unified remote-image rule & shared normaliser', () {
    test('collector, delegate, and policy agree across URL forms', () {
      // Mutation: restore a separate remote-image predicate or normaliser in ast_walkers.dart, security.dart, or delegates.dart, or misclassify C:/, C:\, or x://host.
      const List<_RemoteCase> rows = <_RemoteCase>[
        _RemoteCase('http', 'http://example.com/a.png', expected: true),
        _RemoteCase('https', 'https://example.com/a.png', expected: true),
        _RemoteCase('HTTP', 'HTTP://EXAMPLE.COM/A.PNG', expected: true),
        _RemoteCase(
          'mixed-case Https',
          'HtTpS://Example.Com/a.png',
          expected: true,
        ),
        _RemoteCase('ftp', 'ftp://files.example.com/a.png', expected: true),
        _RemoteCase('smb', 'smb://nas.local/share/a.png', expected: true),
        _RemoteCase(
          'file:/// with C:/ drive',
          'file:///C:/Users/alice/a.png',
          expected: true,
        ),
        _RemoteCase(
          'file:/// with C:\\ backslash drive',
          r'file:///C:\Users\alice\a.png',
          expected: true,
        ),
        _RemoteCase(
          'mixed-case FILE:/// URL',
          'FiLe:///d:/Assets/Banner.PNG',
          expected: true,
        ),
        _RemoteCase(
          'file:// UNC server share',
          'file://server/share/a.png',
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
        _RemoteCase(
          '1-letter backslash x:\\\\host',
          r'x:\\evil.example.com\img.png',
          expected: true,
        ),
        _RemoteCase('mailto', 'mailto:security@example.com', expected: true),
        _RemoteCase('javascript', 'javascript:alert(1)', expected: true),
        _RemoteCase('vbscript', 'vbscript:msgbox(1)', expected: true),
        _RemoteCase(
          'blob scheme',
          'blob:https://example.com/550e8400',
          expected: true,
        ),
        _RemoteCase(
          'custom RFC 3986 scheme',
          'custom+v1.2://icons/logo.png',
          expected: true,
        ),
        _RemoteCase('proto-rel', '//cdn.example.com/a.png', expected: true),
        _RemoteCase('UNC', r'\\server\share\a.png', expected: true),
        _RemoteCase(
          'mixed authority /\\server/share',
          r'/\server/share/a.png',
          expected: true,
        ),
        _RemoteCase(
          'mixed authority \\/server\\share',
          r'\/server\share\a.png',
          expected: true,
        ),
        _RemoteCase('angle-UNC', r'<\\server\share\a.png>', expected: true),
        _RemoteCase(
          'angle-proto-rel',
          '<//cdn.example.com/a.png>',
          expected: true,
        ),
        _RemoteCase(
          'double-angle-proto-rel',
          '<<//cdn.example.com/a.png>>',
          expected: true,
        ),
        _RemoteCase('angle-js', '<javascript:alert(1)>', expected: true),
        _RemoteCase(
          'angle-bracketed https URL',
          '<https://cdn.example.com/a.png>',
          expected: true,
        ),
        _RemoteCase(
          'control/zero-width obfuscated https',
          ' \u200Bht\ttps://cdn.example.com/a.png\n ',
          expected: true,
        ),
        _RemoteCase(
          'data:image/png base64',
          'data:image/png;base64,iVBORw0KGgo=',
          expected: false,
        ),
        _RemoteCase(
          'mixed-case Data:image/svg+xml',
          'DaTa:image/svg+xml;utf8,<svg></svg>',
          expected: false,
        ),
        _RemoteCase('C:/', 'C:/Users/alice/a.png', expected: false),
        _RemoteCase(r'C:\', r'C:\Users\alice\a.png', expected: false),
        _RemoteCase('c:/', 'c:/users/alice/a.png', expected: false),
        _RemoteCase(r'D:\', r'D:\Workspace\Docs\a.png', expected: false),
        _RemoteCase(
          'angle-bracketed C:/ path',
          '<C:/Workspace/Docs/a.png>',
          expected: false,
        ),
        _RemoteCase(
          'angle-bracketed C:\\ path',
          r'<C:\Workspace\Docs\a.png>',
          expected: false,
        ),
        _RemoteCase('dot-rel', './images/a.png', expected: false),
        _RemoteCase('parent-rel', '../images/a.png', expected: false),
        _RemoteCase('bare-rel', 'images/a.png', expected: false),
        _RemoteCase('root-rel', '/images/a.png', expected: false),
        _RemoteCase('backslash-rel', r'\images\a.png', expected: false),
        _RemoteCase('fragment', '#figure-1', expected: false),
        _RemoteCase('empty', '', expected: false),
        _RemoteCase('empty-angles', '<>', expected: false),
        _RemoteCase('whitespace-only', ' \t\u200B ', expected: false),
      ];

      for (final _RemoteCase row in rows) {
        final String addr = row.address;
        final String encoded = _encodeHtmlAttr(addr);

        final MarkdownDocument rawDoc = engine.parse(
          'See <img src="$encoded" alt="x">.',
          options: const MarkdownOptions(sanitizeUrls: false),
        );
        final ParagraphNode rawPara = rawDoc.blocks.single as ParagraphNode;
        final ImageNode rawImg = rawPara.children[1] as ImageNode;
        expect(rawImg.destination, equals(addr), reason: row.label);

        final bool fromCore = rawDoc.remoteImageAddresses.isNotEmpty;
        final bool fromUi = MarkdownBuilderDelegates.isRemoteImageUrl(addr);
        final bool fromPredicate = isRemoteImageAddress(addr);

        expect(
          fromCore,
          equals(fromUi),
          reason: 'Collector vs delegate mismatch on ${row.label}',
        );
        expect(
          fromUi,
          equals(fromPredicate),
          reason: 'Delegate vs predicate mismatch on ${row.label}',
        );
        expect(
          fromPredicate,
          equals(row.expected),
          reason: 'Unexpected verdict on ${row.label}',
        );

        final MarkdownDocument sanDoc = engine.parse(
          'See <img src="$encoded" alt="x">.',
        );
        final ParagraphNode sanPara = sanDoc.blocks.single as ParagraphNode;
        final ImageNode sanImg = sanPara.children[1] as ImageNode;
        final bool sanUi = MarkdownBuilderDelegates.isRemoteImageUrl(
          sanImg.destination,
        );
        final bool sanPred = isRemoteImageAddress(sanImg.destination);
        expect(
          sanDoc.remoteImageAddresses.isNotEmpty,
          equals(sanUi),
          reason: 'Sanitized delegate mismatch on ${row.label}',
        );
        expect(
          sanDoc.remoteImageAddresses.isNotEmpty,
          equals(sanPred),
          reason: 'Sanitized predicate mismatch on ${row.label}',
        );
      }
    });
  });
}
