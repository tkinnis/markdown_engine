import 'dart:convert' show ascii, base64Encode;
import 'dart:io' show zlib;

/// A PNG data URL of [width] by [height] pixels of the one colour ([r], [g],
/// [b]) at [alpha], 8-bit RGBA.
String pngDataUrl(
  int r,
  int g,
  int b, {
  int alpha = 0xff,
  int width = 1,
  int height = 1,
}) {
  final List<int> pixels = <int>[
    for (int y = 0; y < height; y++) ...<int>[
      0,
      for (int x = 0; x < width; x++) ...<int>[r, g, b, alpha],
    ],
  ];
  final List<int> png = <int>[
    0x89, 0x50, 0x4e, 0x47, 0x0d, 0x0a, 0x1a, 0x0a, //
    ..._chunk('IHDR', <int>[
      ..._bigEndian(width),
      ..._bigEndian(height),
      8,
      6,
      0,
      0,
      0,
    ]),
    ..._chunk('IDAT', zlib.encode(pixels)),
    ..._chunk('IEND', const <int>[]),
  ];
  return 'data:image/png;base64,${base64Encode(png)}';
}

List<int> _bigEndian(int value) => <int>[
  (value >> 24) & 0xff,
  (value >> 16) & 0xff,
  (value >> 8) & 0xff,
  value & 0xff,
];

/// The PNG chunk [type] holding [data]: its length, type, data and CRC-32.
List<int> _chunk(String type, List<int> data) {
  final List<int> body = <int>[...ascii.encode(type), ...data];
  int crc = 0xffffffff;
  for (final int byte in body) {
    crc ^= byte;
    for (int k = 0; k < 8; k++) {
      crc = (crc & 1) != 0 ? (crc >> 1) ^ 0xedb88320 : crc >> 1;
    }
  }
  return <int>[
    ..._bigEndian(data.length),
    ...body,
    ..._bigEndian(crc ^ 0xffffffff),
  ];
}
