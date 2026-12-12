import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'src/bidi_class_table.dart';
import 'src/cli_args.dart';
import 'src/sha256.dart';

/// Unicode version of the pinned bidi class data.
const String bidiUnicodeVersion = '16.0.0';

/// URL of the pinned `DerivedBidiClass.txt`.
const String bidiUcdUrl =
    'https://www.unicode.org/Public/16.0.0/ucd/extracted/DerivedBidiClass.txt';

/// SHA-256 of the pinned `DerivedBidiClass.txt`.
const String bidiUcdSha256 =
    '71ed943a49c58568d8d92e80ecc2ba2f06e62aee9c8ebb0e6e8bd2c3ed8b180e';

/// URL of the Unicode License v3 text, from the Unicode tools repository at
/// the commit tagged for the Unicode 16.0 release.
const String bidiLicenseUrl =
    'https://raw.githubusercontent.com/unicode-org/unicodetools/'
    'addf0c992050b10a0bfe8647f90fcc8fdbfe71fc/LICENSE';

/// SHA-256 of the pinned licence text.
const String bidiLicenseSha256 =
    'fe5c62b543e287981db198f2acfa0ca732d12591a1024536dc8fd85dacd77104';

const String _defaultOut = 'packages/markdown_engine/lib/src/unicode_bidi.dart';

Future<Uint8List> _fetch(String url) async {
  final HttpClient client = HttpClient();
  try {
    final HttpClientRequest request = await client.getUrl(Uri.parse(url));
    final HttpClientResponse response = await request.close();
    if (response.statusCode != 200) {
      throw HttpException('GET $url returned ${response.statusCode}');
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

/// Generates `packages/markdown_engine/lib/src/unicode_bidi.dart` from the
/// pinned Unicode Character Database `DerivedBidiClass.txt` (Unicode License
/// v3).
///
/// Usage: `dart run tool/generate_bidi_classes.dart [--ucd=<path>]
/// [--license=<path>] [--out=<path>] [--check]`. Without `--ucd` and
/// `--license` the pinned files are fetched from their URLs. Both files must
/// match the pinned SHA-256 digests: it names each file that does not and
/// exits 1 without writing. `--check` regenerates in memory and exits 1 when
/// the output file differs.
Future<void> main(List<String> args) async {
  if (args.contains('--help') || args.contains('-h')) {
    stdout.writeln(
      'Usage: dart run tool/generate_bidi_classes.dart [--ucd=<path>] '
      '[--license=<path>] [--out=<path>] [--check]',
    );
    return;
  }
  final String? ucdPath = parseStringFlag(args, 'ucd');
  final String? licensePath = parseStringFlag(args, 'license');
  final String out = parseStringFlag(args, 'out') ?? _defaultOut;
  final bool check = args.contains('--check');

  final List<int> ucdBytes = ucdPath != null
      ? File(ucdPath).readAsBytesSync()
      : await _fetch(bidiUcdUrl);
  final List<int> licenseBytes = licensePath != null
      ? File(licensePath).readAsBytesSync()
      : await _fetch(bidiLicenseUrl);
  final String ucdSha = sha256Hex(ucdBytes);
  final String licenseSha = sha256Hex(licenseBytes);
  final List<String> mismatches = <String>[
    if (ucdSha != bidiUcdSha256)
      'DerivedBidiClass.txt SHA-256 $ucdSha != pinned $bidiUcdSha256',
    if (licenseSha != bidiLicenseSha256)
      'Unicode License v3 text SHA-256 $licenseSha != pinned '
          '$bidiLicenseSha256',
  ];
  if (mismatches.isNotEmpty) {
    mismatches.forEach(stderr.writeln);
    exit(1);
  }
  final List<BidiRun> runs = parseDerivedBidiClass(utf8.decode(ucdBytes));
  final String source = renderBidiDart(
    runs,
    BidiProvenance(
      unicodeVersion: bidiUnicodeVersion,
      sourceUrl: bidiUcdUrl,
      sourceSha256: ucdSha,
      licenseUrl: bidiLicenseUrl,
      licenseSha256: licenseSha,
      licenseText: utf8.decode(licenseBytes).trimRight(),
      runCount: runs.length,
      tableByteSize: runs.length * Int32List.bytesPerElement,
      tableSha256: sha256Utf8(bidiCanonicalText(runs)),
    ),
  );
  final File file = File(out);
  if (check) {
    if (!file.existsSync() ||
        !generatedFileMatches(file.readAsStringSync(), source)) {
      stderr.writeln('$out differs from the generated table');
      exit(1);
    }
    stdout.writeln('$out matches (${runs.length} runs)');
    return;
  }
  file.writeAsStringSync(source);
  stdout.writeln('wrote $out (${runs.length} runs)');
}
