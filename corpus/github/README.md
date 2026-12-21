# GitHub Renderer Oracle Corpus (`corpus/github/`)

`corpus/github/` holds the recorded GitHub renderer fixture suite that serves as the parity oracle for GitHub repository file rendering (`file` mode, compared with `MarkdownOptions.github()`) and GitHub comment rendering (`gfm` mode, compared with `MarkdownOptions.githubComment()`).

Recordings and engine output are compared after `normalizeGithubHtmlForComparison` ([`tool/src/github_html_normalizer.dart`](../../tool/src/github_html_normalizer.dart)), whose dartdoc lists every presentation-chrome rule.

## Layout

| Path | Role |
| :--- | :--- |
| `corpus/github/manifest.json` | Authoritative fixture manifest listing every fixture ID, capture mode (`file` or `gfm`), `capturedMode`, authority (`github` or `preview`), mapped difference IDs, optional `recordedException`, capture date, `inputSha256`, and `expectedSha256`. |
| `corpus/github/inputs/<id>.md` | Raw Markdown input written to the capture repository for `file` fixtures or passed verbatim as `text` to `gh api markdown` for `gfm` fixtures. |
| `corpus/github/expected/<id>.html` | Verbatim HTML returned by GitHub's contents API (`Accept: application/vnd.github.html`) or `gh api markdown`, written by `tool/capture_github_corpus.dart` and verified by `tool/sync_reference.dart --verify --require-github-captured` and `tool/verify_spec.dart --github`. |

## Capture Modes (`file` and `gfm`)

`file` fixtures record GitHub's file view, read back through the contents API (`Accept: application/vnd.github.html`) from a capture repository that `tool/capture_github_corpus.dart` takes as `--capture-repo` or `MARKDOWN_ENGINE_CAPTURE_REPO`, and are compared with `MarkdownOptions.github()`.

`gfm` fixtures record `POST /markdown` with `mode=gfm` and are compared with `MarkdownOptions.githubComment()`; because `mode="gfm"` turns soft line breaks inside paragraphs into `<br>`, fixtures in `gfm` mode avoid soft line breaks inside paragraphs (keeping each paragraph on one line or separating blocks with blank lines) unless soft-break conversion itself is what the fixture tests or the fixture is the `-comment` twin of a `file` fixture, recording the same input.

Both the file view and `mode=gfm` read raw HTML as HTML5 and render alerts, math, and task-list checkboxes; they differ in Markdown-level traits (soft breaks, raw-HTML text autolinks, the final newline, `<video>`, and heading and fence decorations).

GitHub's file view parses leading YAML frontmatter and draws it as a table above the body, so the frontmatter fixtures are `file` fixtures; `POST /markdown` with `mode=gfm` does not parse frontmatter and renders leading `---` fences as `<hr>` and a Setext `<h2>`, while `MarkdownOptions.github()` parses a `FrontmatterNode`.

Six fixture groups record each input twice, as a `file` fixture `<id>` and a `gfm` fixture `<id>-comment` over the same input file: `html5-` fixtures pin HTML5 tree construction and sanitizing under both presets, `github-text-` fixtures pin GitHub's text rules for control characters and author ids, `html-tag-set-` fixtures pin the reach of the tag sets' `<figure>`, `<center>` and root images, `showcase-` fixtures record each section of `doc/SHOWCASE.md` as a slice of its text, `math-in-footnote` fixtures record math inside a footnote, and `list-nesting-` fixtures pin how GitHub draws a list inside ten lists of its own kind, as items of the tenth list right after their parent item, under both presets and through Markdown lists, raw HTML lists, quotes and a footnote, and three edges kept as recorded exceptions with the engine's HTML, each with its `-comment` twin, which the engine's tree cannot hold as GitHub draws them: `list-nesting-parent-tail` (the engine joins the parent item's paragraph after the over-deep list to the last item spliced in), `list-nesting-quote-host` (the engine keeps the over-deep list inside the quote as a list) and `list-nesting-html-top-in-item` (the engine keeps the raw list opening an HTML block inside its item).

The `fence-languages` fixture pins, fence by fence, which fenced code blocks the file view highlights (`div.highlight`), which it draws plain (a `<pre>` in the clipboard wrapper, with `lang` when the fence names a language), display math, and the diagram placeholders; `packages/markdown_engine/test/github_languages_test.dart` holds `githubHighlightsFence` to it.

The `rtl-dir-blocks`, `rtl-dir-author` and `rtl-dir-pre-auto` fixtures pin where the file view writes `dir="auto"` and where it keeps an author's `dir`: on Markdown and author blocks, on the wrappers it adds, on block parts and inline elements, and on a `pre`; `packages/markdown_engine/test/direction_roles_test.dart` holds the direction roles and the file-view wrapper table to them and to every other `file` fixture, block by block, and the normaliser compares a `dir="auto"` on any element outside the tags the file view marks.

## Capturing & Verifying

Capture missing or stale expected HTML outputs (whenever a fixture's live `inputSha256` or `mode` differs from `manifest.json`, or pass `--all` to refresh every fixture) using an authenticated GitHub CLI (`gh`) session, supplying `--capture-repo=<owner/name>` (or `MARKDOWN_ENGINE_CAPTURE_REPO`) when capturing `file` fixtures, which updates both `manifest.json` and [`REFERENCE.md`](../../REFERENCE.md) only for fixtures captured in that run:

```bash
dart run tool/capture_github_corpus.dart --capture-repo=<owner/name>
dart run tool/sync_reference.dart --verify --require-github-captured
dart run tool/verify_spec.dart --github
```

## Chrome Layout Fixtures

Where GitHub's HTML leaves the geometry to the browser, the Flutter tests compare the engine's layout with Chrome's. `tool/capture_chrome_layout.dart` renders synthetic snippets in headless Chrome with the Ahem font and writes each case set's measurements to `packages/markdown_engine_flutter/test/fixtures/chrome/`. `--set=<name>` picks the set, and `--check` measures again and compares with the set's fixture, ignoring the recorded Chrome version:

- `inline-image-valign`, the default set, writes `inline_image_valign_chrome.json`: an inline image's place on the line for each `align` value, under the tool's own minimal stylesheet, so it records no stylesheet checksum.
- `footnote-inline-block` writes `footnote_inline_block_chrome.json`: bullet lists inside footnotes in GitHub's footnote markup (a nested and an adjacent list with the back-link, a two-item list, a list inside a quote, and an item wider than the column). The page carries inline the github-markdown-css 5.8.1 rules these cases read, and the fixture records the stylesheet's name and the SHA-256 of that rule text (`stylesheetRulesSha256`), so a change to the rules shows in the fixture.
- `float-layout` writes `float_layout_chrome.json`: floated images (`img align="left|right"`) in GitHub's markup and the blocks beside and after them (a paragraph followed by a paragraph, list, quote and code block; a table, rule, heading and paragraph after a float; a float wider than a 300-px column; a right-to-left paragraph beside a left float; a mid-line anchor that does not fit beside its line; a float at a tight list item's start; three floats in one paragraph; GitHub's root image block; headings, list items, a tall alert, an open `details`, one- and two-paragraph quotes, a definition list, a footnote definition and an aligned block beside a float; inline-code tabs on a line a float narrows). Each case records the floats' image rectangles, each measured element's line boxes (leftmost glyph x, glyph top, rightmost glyph right), the boxes of the blocks beside the floats and single glyphs. The page carries inline the github-markdown-css 5.8.1 rules these cases read, and the fixture records the stylesheet's name and the SHA-256 of that rule text (`stylesheetRulesSha256`).

```bash
dart run tool/capture_chrome_layout.dart --check
dart run tool/capture_chrome_layout.dart --set=footnote-inline-block --check
dart run tool/capture_chrome_layout.dart --set=float-layout --check
```
