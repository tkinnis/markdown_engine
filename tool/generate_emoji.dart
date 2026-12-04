import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'src/cli_args.dart';
import 'src/gemoji_table.dart';
import 'src/sha256.dart';

/// Generates `packages/markdown_engine/lib/src/emoji_gemoji.dart` from a
/// pinned release of github/gemoji (MIT).
///
/// Usage: `dart run tool/generate_emoji.dart [--db=<path>] [--license=<path>]
/// [--out=<path>] [--check]`. Without `--db` and `--license` the pinned files
/// are fetched from raw.githubusercontent.com. Both files must match the
/// pinned SHA-256 digests. `--check` regenerates in memory and exits 1 when
/// the output file differs.
const String gemojiRepo = 'github/gemoji';
const String gemojiTag = 'v4.1.0';
const String gemojiCommit = '5476a66d2794e0d1551b1f96e449afc72e9f7bec';
const String gemojiDbSha256 =
    'b174ae2aeb321b52f64adb9ff412f966a7f338839d780784dd15dcad702c2dd6';
const String gemojiLicenseSha256 =
    '7ea1d1fd0602e6623b9a65e791499a0ea5a2f5f60f91bfad78cbaeee19da26e6';
const String _defaultOut = 'packages/markdown_engine/lib/src/emoji_gemoji.dart';

Future<Uint8List> _fetch(String file) async {
  final HttpClient client = HttpClient();
  try {
    final HttpClientRequest request = await client.getUrl(
      Uri.parse(
        'https://raw.githubusercontent.com/$gemojiRepo/$gemojiCommit/$file',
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

Future<void> main(List<String> args) async {
  if (args.contains('--help') || args.contains('-h')) {
    stdout.writeln(
      'Usage: dart run tool/generate_emoji.dart [--db=<path>] '
      '[--license=<path>] [--out=<path>] [--check]',
    );
    return;
  }
  final String? dbPath = parseStringFlag(args, 'db');
  final String? licensePath = parseStringFlag(args, 'license');
  final String out = parseStringFlag(args, 'out') ?? _defaultOut;
  final bool check = args.contains('--check');

  final List<int> dbBytes = dbPath != null
      ? File(dbPath).readAsBytesSync()
      : await _fetch('db/emoji.json');
  final List<int> licenseBytes = licensePath != null
      ? File(licensePath).readAsBytesSync()
      : await _fetch('LICENSE');
  final String dbSha = sha256Hex(dbBytes);
  final String licenseSha = sha256Hex(licenseBytes);
  if (dbSha != gemojiDbSha256) {
    stderr.writeln('db/emoji.json SHA-256 $dbSha != pinned $gemojiDbSha256');
    exit(1);
  }
  if (licenseSha != gemojiLicenseSha256) {
    stderr.writeln(
      'LICENSE SHA-256 $licenseSha != pinned $gemojiLicenseSha256',
    );
    exit(1);
  }
  final Map<String, String> table = parseGemojiDb(utf8.decode(dbBytes));
  final String source = renderGemojiDart(
    table,
    GemojiProvenance(
      repo: gemojiRepo,
      tag: gemojiTag,
      commit: gemojiCommit,
      dbSha256: dbSha,
      licenseSha256: licenseSha,
      licenseText: utf8.decode(licenseBytes).trimRight(),
      aliasCount: table.length,
      tableSha256: sha256Utf8(gemojiCanonicalText(table)),
    ),
  );
  final File file = File(out);
  if (check) {
    if (!file.existsSync() || file.readAsStringSync() != source) {
      stderr.writeln('$out differs from the generated table');
      exit(1);
    }
    stdout.writeln('$out matches (${table.length} aliases)');
    return;
  }
  file.writeAsStringSync(source);
  stdout.writeln('wrote $out (${table.length} aliases)');
}
