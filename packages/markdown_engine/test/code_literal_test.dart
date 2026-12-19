// A fenced code block's literal is its lines, each followed by a line end,
// whether or not the source has a line feed after its last line.
//
// Each test names the mutation that fails it.
import 'package:markdown_engine/markdown_engine.dart';
import 'package:test/test.dart';

/// The literal of the one code block [source] parses to.
String _literal(String source) =>
    (const MarkdownEngine().parse(source).blocks.single as CodeBlockNode)
        .literal;

void main() {
  group('a fenced code block literal', () {
    // Mutation: copy the run through its last line without the line feed
    // after it (red: the literal loses its last line end).
    test('of a closed fence is its lines with their line ends', () {
      expect(_literal('```\none\ntwo\n```\n'), 'one\ntwo\n');
      expect(_literal('```\n\n```'), '\n');
      expect(_literal('~~~ dart\nx\n\ty\n~~~'), 'x\n\ty\n');
    });

    // Mutation: take the code unit after the run as its line end without
    // checking the source has one (red: a RangeError at the source's end).
    test('of a fence open to the end of a source with no final line feed '
        'still ends with a line end', () {
      expect(_literal('```\none\ntwo'), 'one\ntwo\n');
      expect(_literal('```\none\n'), 'one\n');
    });
  });
}
