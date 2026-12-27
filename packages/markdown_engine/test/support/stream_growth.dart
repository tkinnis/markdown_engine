import 'package:markdown_engine/markdown_engine.dart';

import 'growth.dart';

/// Prints the growth of a stream's cost with its number of chunks.
///
/// It runs in a process of its own, without assertions, whose own cost grows
/// with the square of the number of chunks.
void main() {
  StreamingMarkdownController streamOf(int chunks) {
    final StreamingMarkdownController stream = StreamingMarkdownController(
      options: const MarkdownOptions.gfm(),
    );
    for (int i = 0; i < chunks; i++) {
      stream.append(
        '## Section $i\n\n```dart\n[0]: inside fence\n```\n\n${'word ' * 12}\n\n',
      );
    }
    return stream;
  }

  print(
    measureGrowth(
      small: () => streamOf(50).finish(),
      large: () => streamOf(50 * growthFactor).finish(),
    ),
  );
}
