// `MarkdownGithubSurface` re-export from `markdown_engine_flutter`.
//
// Mutation: drop `MarkdownGithubSurface` from the `show` list in
// `packages/markdown_engine_flutter/lib/markdown_engine_flutter.dart`
// (compile error).
import 'package:flutter_test/flutter_test.dart';
import 'package:markdown_engine_flutter/markdown_engine_flutter.dart';

void main() {
  test('re-exports MarkdownGithubSurface from markdown_engine_flutter', () {
    const MarkdownGithubSurface surface = MarkdownGithubSurface.comment;
    const MarkdownOptions options = MarkdownOptions(githubSurface: surface);
    expect(options.githubSurface, MarkdownGithubSurface.comment);
    expect(
      const MarkdownOptions.github().githubSurface,
      MarkdownGithubSurface.fileView,
    );
    expect(
      const MarkdownOptions.githubComment().githubSurface,
      MarkdownGithubSurface.comment,
    );
  });
}
