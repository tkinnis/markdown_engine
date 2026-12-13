import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'src/cli_args.dart';
import 'src/linguist_languages.dart';
import 'src/sha256.dart';

/// Upstream repository of the pinned language data.
const String linguistRepo = 'github-linguist/linguist';

/// Release tag of the pinned language data.
const String linguistTag = 'v9.8.2';

/// Commit [linguistTag] points at.
const String linguistCommit = 'ebda35ed17a8c60935e25f0a9845507b1417e479';

/// SHA-256 of `lib/linguist/languages.yml` at [linguistCommit].
const String linguistLanguagesSha256 =
    'bd94f41e98cbba24ccd0aa4349fa785a908e0a00dafdca878b14ba3d14f2b0ef';

/// SHA-256 of `LICENSE` (MIT) at [linguistCommit].
const String linguistLicenseSha256 =
    '7717070c5a8c85440ff2312930bb30dd19002ab5bc235c9800042767f6f5242f';

const String _defaultOut =
    'packages/markdown_engine/lib/src/github_languages.dart';

Future<Uint8List> _fetch(String file) async {
  final HttpClient client = HttpClient();
  try {
    final HttpClientRequest request = await client.getUrl(
      Uri.parse(
        'https://raw.githubusercontent.com/$linguistRepo/$linguistCommit/$file',
      ),
    );
    final HttpClientResponse response = await request.close();
    if (response.statusCode != 200) {
      throw HttpException('GET $file returned ${response.statusCode}');
    }
    final BytesBuilder bytes = BytesBuilder();
    await for (final List<int> chunk in response) {
      bytes.add(chunk);
    }
    return bytes.takeBytes();
  } finally {
    client.close();
  }
}

/// Generates `packages/markdown_engine/lib/src/github_languages.dart`, the
/// fence languages GitHub highlights, from a pinned release of
/// github-linguist/linguist (MIT).
///
/// Usage: `dart run tool/generate_github_languages.dart
/// [--languages=<path>] [--license=<path>] [--out=<path>] [--check]`.
/// Without `--languages` and `--license` the pinned commit's
/// `lib/linguist/languages.yml` and `LICENSE` are fetched from
/// raw.githubusercontent.com. Both files must match the pinned SHA-256
/// digests: it names each file that does not and exits 1 without writing.
/// `--check` regenerates in memory and exits 1 when the output file differs.
Future<void> main(List<String> args) async {
  if (args.contains('--help') || args.contains('-h')) {
    stdout.writeln(
      'Usage: dart run tool/generate_github_languages.dart '
      '[--languages=<path>] [--license=<path>] [--out=<path>] [--check]',
    );
    return;
  }
  final String? languagesPath = parseStringFlag(args, 'languages');
  final String? licensePath = parseStringFlag(args, 'license');
  final String out = parseStringFlag(args, 'out') ?? _defaultOut;
  final bool check = args.contains('--check');

  final List<int> languagesBytes = languagesPath != null
      ? File(languagesPath).readAsBytesSync()
      : await _fetch('lib/linguist/languages.yml');
  final List<int> licenseBytes = licensePath != null
      ? File(licensePath).readAsBytesSync()
      : await _fetch('LICENSE');
  final String languagesSha = sha256Hex(languagesBytes);
  final String licenseSha = sha256Hex(licenseBytes);
  final List<String> mismatches = <String>[
    if (languagesSha != linguistLanguagesSha256)
      'lib/linguist/languages.yml SHA-256 $languagesSha != pinned '
          '$linguistLanguagesSha256',
    if (licenseSha != linguistLicenseSha256)
      'LICENSE SHA-256 $licenseSha != pinned $linguistLicenseSha256',
  ];
  if (mismatches.isNotEmpty) {
    mismatches.forEach(stderr.writeln);
    exit(1);
  }
  final GithubLanguageSets sets = githubLanguageSetsOf(
    parseLinguistLanguages(utf8.decode(languagesBytes)),
  );
  final String source = renderGithubLanguagesDart(
    sets,
    LinguistProvenance(
      repo: linguistRepo,
      tag: linguistTag,
      commit: linguistCommit,
      languagesSha256: languagesSha,
      licenseSha256: licenseSha,
      licenseText: utf8.decode(licenseBytes).trimRight(),
      highlightedAliasCount: sets.highlightedAliases.length,
      plainAliasCount: sets.plainAliases.length,
      highlightedExtensionCount: sets.highlightedExtensions.length,
      keyBytes: githubLanguageKeyBytes(sets),
      tableSha256: sha256Utf8(githubLanguagesCanonicalText(sets)),
    ),
  );
  final String counts =
      '${sets.highlightedAliases.length} highlighted aliases, '
      '${sets.plainAliases.length} plain aliases, '
      '${sets.highlightedExtensions.length} highlighted extensions';
  final File file = File(out);
  if (check) {
    if (!file.existsSync() ||
        !generatedFileMatches(file.readAsStringSync(), source)) {
      stderr.writeln('$out differs from the generated sets');
      exit(1);
    }
    stdout.writeln('$out matches ($counts)');
    return;
  }
  file.writeAsStringSync(source);
  stdout.writeln('wrote $out ($counts)');
}
