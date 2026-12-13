// Which images float, and to which side.
import 'html_block_parser.dart' show htmlImgAlignOf;

/// The edge of its column an image floats to.
enum MarkdownFloatSide {
  /// The image floats to the left edge, and what follows wraps on its right.
  left,

  /// The image floats to the right edge, and what follows wraps on its left.
  right,
}

/// The side an image whose `align` attribute is [align] floats to, or `null`
/// when it does not float.
///
/// This is the one answer to whether an image floats: it floats when
/// [htmlImgAlignOf] reads [align] as `left` or `right`, in any ASCII case.
MarkdownFloatSide? floatSideOf(String? align) =>
    switch (htmlImgAlignOf(align)) {
      'left' => MarkdownFloatSide.left,
      'right' => MarkdownFloatSide.right,
      _ => null,
    };
