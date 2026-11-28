import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

const List<int> _initialHash = <int>[
  0x6a09e667,
  0xbb67ae85,
  0x3c6ef372,
  0xa54ff53a,
  0x510e527f,
  0x9b05688c,
  0x1f83d9ab,
  0x5be0cd19,
];

const List<int> _roundConstants = <int>[
  0x428a2f98,
  0x71374491,
  0xb5c0fbcf,
  0xe9b5dba5,
  0x3956c25b,
  0x59f111f1,
  0x923f82a4,
  0xab1c5ed5,
  0xd807aa98,
  0x12835b01,
  0x243185be,
  0x550c7dc3,
  0x72be5d74,
  0x80deb1fe,
  0x9bdc06a7,
  0xc19bf174,
  0xe49b69c1,
  0xefbe4786,
  0x0fc19dc6,
  0x240ca1cc,
  0x2de92c6f,
  0x4a7484aa,
  0x5cb0a9dc,
  0x76f988da,
  0x983e5152,
  0xa831c66d,
  0xb00327c8,
  0xbf597fc7,
  0xc6e00bf3,
  0xd5a79147,
  0x06ca6351,
  0x14292967,
  0x27b70a85,
  0x2e1b2138,
  0x4d2c6dfc,
  0x53380d13,
  0x650a7354,
  0x766a0abb,
  0x81c2c92e,
  0x92722c85,
  0xa2bfe8a1,
  0xa81a664b,
  0xc24b8b70,
  0xc76c51a3,
  0xd192e819,
  0xd6990624,
  0xf40e3585,
  0x106aa070,
  0x19a4c116,
  0x1e376c08,
  0x2748774c,
  0x34b0bcb5,
  0x391c0cb3,
  0x4ed8aa4a,
  0x5b9cca4f,
  0x682e6ff3,
  0x748f82ee,
  0x78a5636f,
  0x84c87814,
  0x8cc70208,
  0x90befffa,
  0xa4506ceb,
  0xbef9a3f7,
  0xc67178f2,
];

/// Computes the 32-byte FIPS 180-4 SHA-256 digest of [bytes].
Uint8List sha256Bytes(List<int> bytes) {
  final int messageLength = bytes.length;
  final int bitLength = messageLength * 8;
  final int remainder = (messageLength + 1) % 64;
  final int zeroPad = remainder <= 56 ? 56 - remainder : 120 - remainder;
  final int paddedLength = messageLength + 1 + zeroPad + 8;

  final Uint8List padded = Uint8List(paddedLength);
  for (int i = 0; i < messageLength; i++) {
    padded[i] = bytes[i] & 0xff;
  }
  padded[messageLength] = 0x80;

  for (int i = 0; i < 8; i++) {
    padded[paddedLength - 1 - i] = (bitLength >>> (i * 8)) & 0xff;
  }

  int h0 = _initialHash[0];
  int h1 = _initialHash[1];
  int h2 = _initialHash[2];
  int h3 = _initialHash[3];
  int h4 = _initialHash[4];
  int h5 = _initialHash[5];
  int h6 = _initialHash[6];
  int h7 = _initialHash[7];

  final Uint32List w = Uint32List(64);

  for (int chunkOffset = 0; chunkOffset < paddedLength; chunkOffset += 64) {
    for (int i = 0; i < 16; i++) {
      final int j = chunkOffset + i * 4;
      w[i] =
          ((padded[j] << 24) |
              (padded[j + 1] << 16) |
              (padded[j + 2] << 8) |
              padded[j + 3]) &
          0xffffffff;
    }

    for (int i = 16; i < 64; i++) {
      final int x15 = w[i - 15];
      final int s0 = _rotr32(x15, 7) ^ _rotr32(x15, 18) ^ (x15 >>> 3);
      final int x2 = w[i - 2];
      final int s1 = _rotr32(x2, 17) ^ _rotr32(x2, 19) ^ (x2 >>> 10);
      w[i] = (w[i - 16] + s0 + w[i - 7] + s1) & 0xffffffff;
    }

    int a = h0;
    int b = h1;
    int c = h2;
    int d = h3;
    int e = h4;
    int f = h5;
    int g = h6;
    int h = h7;

    for (int i = 0; i < 64; i++) {
      final int sum1 = _rotr32(e, 6) ^ _rotr32(e, 11) ^ _rotr32(e, 25);
      final int ch = (e & f) ^ ((~e & 0xffffffff) & g);
      final int temp1 =
          (h + sum1 + ch + _roundConstants[i] + w[i]) & 0xffffffff;
      final int sum0 = _rotr32(a, 2) ^ _rotr32(a, 13) ^ _rotr32(a, 22);
      final int maj = (a & b) ^ (a & c) ^ (b & c);
      final int temp2 = (sum0 + maj) & 0xffffffff;

      h = g;
      g = f;
      f = e;
      e = (d + temp1) & 0xffffffff;
      d = c;
      c = b;
      b = a;
      a = (temp1 + temp2) & 0xffffffff;
    }

    h0 = (h0 + a) & 0xffffffff;
    h1 = (h1 + b) & 0xffffffff;
    h2 = (h2 + c) & 0xffffffff;
    h3 = (h3 + d) & 0xffffffff;
    h4 = (h4 + e) & 0xffffffff;
    h5 = (h5 + f) & 0xffffffff;
    h6 = (h6 + g) & 0xffffffff;
    h7 = (h7 + h) & 0xffffffff;
  }

  final Uint8List digest = Uint8List(32);
  final List<int> words = <int>[h0, h1, h2, h3, h4, h5, h6, h7];
  for (int i = 0; i < 8; i++) {
    final int word = words[i];
    digest[i * 4] = (word >>> 24) & 0xff;
    digest[i * 4 + 1] = (word >>> 16) & 0xff;
    digest[i * 4 + 2] = (word >>> 8) & 0xff;
    digest[i * 4 + 3] = word & 0xff;
  }
  return digest;
}

/// Computes the lowercase 64-character hexadecimal SHA-256 digest of [bytes].
String sha256Hex(List<int> bytes) {
  const String hexDigits = '0123456789abcdef';
  final Uint8List digest = sha256Bytes(bytes);
  final StringBuffer out = StringBuffer();
  for (int i = 0; i < digest.length; i++) {
    final int b = digest[i];
    out
      ..write(hexDigits[(b >>> 4) & 0x0f])
      ..write(hexDigits[b & 0x0f]);
  }
  return out.toString();
}

/// Computes the lowercase 64-character hexadecimal SHA-256 digest of UTF-8 [text].
String sha256Utf8(String text) => sha256Hex(utf8.encode(text));

/// Computes the lowercase SHA-256 digest of the file at [path], or `null` if
/// reading fails.
String? computeFileSha256(String path) {
  try {
    final File file = File(path);
    if (!file.existsSync()) {
      return null;
    }
    return sha256Hex(file.readAsBytesSync());
  } on FileSystemException {
    return null;
  }
}

int _rotr32(int value, int shift) {
  final int masked = value & 0xffffffff;
  return ((masked >>> shift) | (masked << (32 - shift))) & 0xffffffff;
}
