import 'package:flutter_test/flutter_test.dart';
import 'package:markdown_engine_flutter/markdown_engine_flutter.dart';
import 'package:markdown_engine_flutter/src/inline_renderer.dart'
    show tryParseHtmlImageTag;

void main() {
  test(
    'tryParseHtmlImageTag uses the html5 character-reference profile when '
    'resolveHtml is true and the legacy profile when resolveHtml is false',
    () {
      // Mutation: pass HtmlTokenProfile.legacy in tryParseHtmlImageTag.
      const String rawTag =
          '<img src="https://example.org/?q=&copy" alt="&copy &#x80;">';

      final ImageNode? resolved = tryParseHtmlImageTag(
        rawTag,
        resolveHtml: true,
      );
      expect(resolved, isNotNull);
      expect(resolved!.alt, '\u00A9 \u20AC');
      expect(resolved.destination, 'https://example.org/?q=\u00A9');
      expect(resolved.destination, endsWith('\u00A9'));

      final ImageNode? explicitLegacy = tryParseHtmlImageTag(
        rawTag,
        resolveHtml: false,
      );
      expect(explicitLegacy, isNotNull);
      expect(explicitLegacy!.alt, '&copy \u0080');
      expect(explicitLegacy.destination, 'https://example.org/?q=&copy');

      final ImageNode? defaultLegacy = tryParseHtmlImageTag(rawTag);
      expect(defaultLegacy, isNotNull);
      expect(defaultLegacy!.alt, '&copy \u0080');
      expect(defaultLegacy.destination, 'https://example.org/?q=&copy');
    },
  );
}
