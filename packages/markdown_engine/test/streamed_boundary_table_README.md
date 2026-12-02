# Streamed boundary table tests

`streamed_boundary_table_repro_test.dart` holds named cases and `streamed_boundary_table_oracle_test.dart` the generated oracles, both for the boundary table `StreamingMarkdownController.finish()` attaches and for the streamed document it belongs to. The generators live in `support/streamed_table_oracle.dart`.

## Mutation record

Each mutant below was applied to `lib/src` on its own, both test files were run at their default scale, and `lib/src` was restored. Every mutant fails at least one test.

| Mutant | What it changes | Tests that fail |
|---|---|---|
| Open-state flag | `_tbCheck` ignores the close log's open definition list or HTML container flag | the white-box test with the settle deferral off |
| First-record blocks-before | `_tbTake` leaves the first copied record's blocks-before at the parser's value instead of the close log's | both oracles, the list settle cases, the table and fallback cases |
| Table kept on `replaceText` | `replaceText` leaves the table valid | the block oracle, the `replaceText` fallback and re-check cases |
| Horizon | tail parses record boundaries at and before the horizon | both oracles, the list settle cases, the table and fallback cases |
| Post-pass total check | `_tbCheck` ignores a post-pass that adds blocks after the last close | the block oracle, the definition-list post-pass case |
| `_sawNormalization` ordering | `replaceText` records normalization before the clear that resets it, and nothing else | the case that a replaced CRLF text caches no raw source |
| Records written twice | `_tbTake` copies every record twice | both oracles, the list settle cases, the table and fallback cases |
| Totals against the budget | `finish()` attaches a table when the totals reach a budget limit | both oracles, the totals-at-a-budget case |
| Heading list reused | `_clearParsingState` clears the settled-heading list instead of replacing it, so its slug memo outlives `reset()` | the outlines-across-`reset()` case |
| Unclosed frontmatter check | `_tbCheck` ignores an unclosed frontmatter opener at the document start | both oracles, the unclosed frontmatter case |
| List settle rule | a list settles whenever the next block is not a list | both oracles, the list settle cases |
| List settle rule, digits | an unterminated line of digits never holds a list open | both oracles, the list settle cases |
| List settle rule, bullets | an unterminated bullet thematic break never holds a list open | the list settle cases |
| `replaceText` re-check | `replaceText` keeps a settled trailing list | the `replaceText` re-check cases |
| `replaceText` re-check, line | unsettling a trailing list keeps the settled line after the list | the `replaceText` re-check cases (top-level lines) |
| `replaceText` re-check, offset | unsettling a trailing list keeps the settled offset after the list | the `replaceText` re-check cases |
| `replaceText` re-check, headings | unsettling a trailing list keeps its headings in the settled-heading list | the `replaceText` re-check case with headings |
