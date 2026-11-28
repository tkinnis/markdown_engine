import 'package:markdown_engine/markdown_engine.dart';
import 'package:test/test.dart';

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

List<T> _inlinesOf<T>(ParagraphNode paragraph) =>
    paragraph.children.whereType<T>().toList();

void main() {
  const MarkdownEngine engine = MarkdownEngine();

  group('MarkdownUrlPolicy.allowDriveLetterPaths & Windows forms', () {
    test(
      'defaults allowDriveLetterPaths to false and rejects drive-letter paths',
      () {
        // Mutation: default allowDriveLetterPaths to true or admit [A-Za-z]:/ when false.
        const MarkdownUrlPolicy strict = MarkdownUrlPolicy.strict();
        const MarkdownUrlPolicy blocklist = MarkdownUrlPolicy();

        expect(strict.allowDriveLetterPaths, isFalse);
        expect(blocklist.allowDriveLetterPaths, isFalse);

        expect(strict.isAllowed('C:/Users/alice/diagram.png'), isFalse);
        expect(strict.isAllowed(r'C:\Users\alice\diagram.png'), isFalse);
        expect(strict.isAllowed('c:/lower/diagram.png'), isFalse);
        expect(strict.isAllowed(r'd:\Mixed\Diagram.PNG'), isFalse);

        expect(blocklist.isAllowed(r'C:\Users\alice\diagram.png'), isFalse);
        expect(blocklist.isAllowed(r'd:\Mixed\Diagram.PNG'), isFalse);
      },
    );

    test(
      'admits C:/ and C:\\ drive-letter paths across mixed case when enabled while blocking non-drive schemes',
      () {
        // Mutation: accept only '/' or only uppercase letters, or bypass scheme checks for non-drive URIs.
        const MarkdownUrlPolicy policy = MarkdownUrlPolicy(
          allowedSchemes: <String>{'https'},
          allowRelative: false,
          allowFragments: false,
          allowDriveLetterPaths: true,
        );

        expect(policy.isAllowed('C:/Users/alice/diagram.png'), isTrue);
        expect(policy.isAllowed(r'C:\Users\alice\diagram.png'), isTrue);
        expect(policy.isAllowed('c:/lower/diagram.png'), isTrue);
        expect(policy.isAllowed(r'z:\Mixed\Case\Image.PNG'), isTrue);
        expect(policy.isAllowed('A:/'), isTrue);
        expect(policy.isAllowed(r'Z:\'), isTrue);
        expect(policy.isAllowed(' \tC:/padded/diagram.png\n '), isTrue);

        expect(policy.isAllowed('C:relative-without-slash.png'), isFalse);
        expect(policy.isAllowed('1:/not-a-drive.png'), isFalse);
        expect(policy.isAllowed('ab:/two-letter-scheme.png'), isFalse);
        expect(policy.isAllowed('javascript:alert(1)'), isFalse);
        expect(policy.isAllowed('vbscript:msgbox(1)'), isFalse);
        expect(policy.isAllowed('data:text/html;base64,PHNjcmlwdD4='), isFalse);
        expect(policy.isAllowed(r'https:\\evil.example.com\a.png'), isFalse);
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

    test('includes allowDriveLetterPaths in MarkdownUrlPolicy equality', () {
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
    });
  });

  group('MarkdownOptions.imageUrlPolicy', () {
    test(
      'defaults imageUrlPolicy to null and falls back to urlPolicy across presets and copyWith',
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
        final MarkdownOptions updated = const MarkdownOptions().copyWith(
          imageUrlPolicy: imageOnly,
        );
        expect(updated.imageUrlPolicy, equals(imageOnly));
        expect(updated.effectiveImageUrlPolicy, equals(imageOnly));
        expect(updated, isNot(equals(const MarkdownOptions())));

        final MarkdownOptions preserved = updated.copyWith(gfmTables: false);
        expect(preserved.imageUrlPolicy, equals(imageOnly));
        expect(
          updated.hashCode,
          equals(const MarkdownOptions(imageUrlPolicy: imageOnly).hashCode),
        );
      },
    );

    test(
      'applies imageUrlPolicy in inline parser for Markdown images, reference images, inline <img>, and <picture> while links keep urlPolicy',
      () {
        // Mutation: consult options.urlPolicy instead of options.effectiveImageUrlPolicy in _makeImageNode or _sanitizeDestination.
        const MarkdownOptions options = MarkdownOptions(
          urlPolicy: MarkdownUrlPolicy(
            allowedSchemes: <String>{'https'},
            allowRelative: false,
            allowFragments: false,
          ),
          imageUrlPolicy: MarkdownUrlPolicy(
            blockedSchemes: <String>{'javascript', 'vbscript'},
            allowDriveLetterPaths: true,
          ),
        );

        const String source =
            '[shared]: C:/shots/ref.png\n\n'
            r'![win](C:\shots\pic.png) '
            '![data](data:image/svg+xml;utf8,<svg/>) '
            '![ref-img][shared] '
            '[ref-link][shared] '
            '[bad-link](data:image/svg+xml;utf8,<svg/>) '
            '[ok-link](https://example.com) '
            '<img src="file:///C:/shots/inline.png" alt="inline"> '
            '<picture>'
            '<source media="(prefers-color-scheme: dark)" srcset="C:/shots/dark.png">'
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
            'data:image/svg+xml;utf8,<svg/>',
            'C:/shots/ref.png',
            'file:///C:/shots/inline.png',
          ]),
        );
        expect(
          links.map((LinkNode n) => n.destination).toList(),
          equals(<String>['', '', 'https://example.com']),
        );
        expect(pictures, hasLength(2));
        expect(pictures[0].darkSource, equals('C:/shots/dark.png'));
        expect(pictures[0].lightSource, equals(r'C:\shots\light.png'));
        expect(pictures[1].darkSource, isEmpty);
        expect(pictures[1].lightSource, isEmpty);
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
            '<img src="javascript:alert(1)" srcset="javascript:alert(1) 1x" alt="bad">'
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
        final String strictImgHtml = engine.renderToHtml(
          '[http-link](http://example.com) ![http-img](http://example.com/a.png)\n\n'
          '<div><img src="http://example.com/raw.png" alt="raw"></div>\n',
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

  group('isRemoteImageAddress & core collector agreement', () {
    test(
      'agrees between isRemoteImageAddress and MarkdownDocument.remoteImageAddresses across schemes and Windows forms',
      () {
        // Mutation: keep http/https///-only matching in ast_walkers.dart or misclassify C:/ and C:\ as remote schemes.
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
            r'\/server\share\img.png',
            expected: true,
          ),
          _RemoteCase(
            'angle-bracketed https',
            '<https://cdn.example.com/img.png>',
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
            'uppercase DATA URI',
            'DATA:image/svg+xml;utf8,<svg/>',
            expected: false,
          ),
          _RemoteCase('C:/', 'C:/Users/alice/img.png', expected: false),
          _RemoteCase(r'C:\', r'C:\Users\alice\img.png', expected: false),
          _RemoteCase('c:/', 'c:/users/alice/img.png', expected: false),
          _RemoteCase(r'd:\', r'd:\Assets\Logo.png', expected: false),
          _RemoteCase('dot-rel', './assets/img.png', expected: false),
          _RemoteCase('bare-rel', 'assets/img.png', expected: false),
          _RemoteCase('root-rel', '/assets/img.png', expected: false),
          _RemoteCase('colon-after-slash', 'a/v1:2/img.png', expected: false),
          _RemoteCase('fragment', '#diagram', expected: false),
          _RemoteCase('empty', '', expected: false),
          _RemoteCase('whitespace-only', '   \t\n ', expected: false),
        ];

        for (final _RemoteCase row in cases) {
          final bool predicateResult = isRemoteImageAddress(row.address);
          final String encoded = _encodeHtmlAttr(row.address);
          final MarkdownDocument doc = engine.parse(
            'See <img src="$encoded" alt="x">.',
            options: const MarkdownOptions(sanitizeUrls: false),
          );
          final ParagraphNode para = doc.blocks.single as ParagraphNode;
          final ImageNode img = para.children[1] as ImageNode;
          expect(img.destination, equals(row.address), reason: row.label);

          final bool collectorResult = doc.remoteImageAddresses.isNotEmpty;
          expect(
            collectorResult,
            equals(predicateResult),
            reason: 'Collector mismatch on ${row.label}',
          );
          expect(
            predicateResult,
            equals(row.expected),
            reason: 'Unexpected verdict on ${row.label}',
          );
        }
      },
    );
  });
}
