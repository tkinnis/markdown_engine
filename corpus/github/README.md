# GitHub Renderer Oracle Corpus (`corpus/github/`)

`corpus/github/` holds the recorded GitHub `/markdown` API fixture suite that serves as the parity oracle for GitHub file rendering (`mode=markdown`) and GitHub comment rendering (`mode=gfm`).

Recordings and engine output are compared after `normalizeGithubHtmlForComparison` ([`tool/src/github_html_normalizer.dart`](../../tool/src/github_html_normalizer.dart)), whose dartdoc lists every presentation-chrome rule.

## Layout

| Path | Role |
| :--- | :--- |
| `corpus/github/manifest.json` | Authoritative fixture manifest listing every fixture ID, API mode (`markdown` or `gfm`), `capturedMode`, authority (`github` or `preview`), mapped difference IDs, optional `recordedException`, capture date, `inputSha256`, and `expectedSha256`. |
| `corpus/github/inputs/<id>.md` | Raw Markdown input passed verbatim as `text` to `gh api markdown`. |
| `corpus/github/expected/<id>.html` | Verbatim HTML fragment returned by `gh api markdown`, written by `tool/capture_github_corpus.dart` and verified by `tool/sync_reference.dart --verify --require-github-captured` and `tool/verify_spec.dart --github`. |

## API Modes (`markdown` vs `gfm`)

GitHub's `POST /markdown` REST endpoint exposes a narrower filter pipeline in `mode="markdown"` than `github.com` uses on repository file pages: in `mode="markdown"`, `[!NOTE]`/`[!TIP]`/`[!IMPORTANT]`/`[!WARNING]`/`[!CAUTION]` alerts return plain `<blockquote>` elements, `$...$`/`$$...$$`/`$`...`$`/` ```math ` expressions return literal dollar delimiters or plain code blocks without `<math-renderer>`, and `- [ ]` / `- [x]` items return literal bracket text without `<input type="checkbox" class="task-list-item-checkbox">`.

Fixtures exercising alerts, math, or GFM task checkboxes therefore set `"mode": "gfm"`, where `POST /markdown` activates GitHub's `markdown-alert`, `<math-renderer>`, and task-list filters alongside `hard_wrap` soft-break conversion.

Because `mode="gfm"` turns soft line breaks inside paragraphs into `<br>`, every fixture that uses `"mode": "gfm"` for alerts, math, or task checkboxes avoids soft line breaks inside paragraphs (keeping each paragraph on one line or separating blocks with blank lines) unless soft-break conversion itself is what the fixture tests.

Neither `mode="markdown"` nor `mode="gfm"` on `POST /markdown` strips YAML frontmatter, which `github.com` handles in its repository blob viewer layer above `/markdown` (so `/markdown` renders leading `---` fences as `<hr>` and Setext `<h2>`); frontmatter fixtures (`frontmatter-nested-yaml` and `copy-frontmatter-and-footnote-backlinks`) therefore stay in `mode="markdown"` and note that `/markdown` renders `---` delimiters as `<hr>` and `<h2>` while file previews parse `FrontmatterNode`.

## Capturing & Verifying

Capture missing or stale expected HTML outputs (whenever a fixture's live `inputSha256` or `mode` differs from `manifest.json`, or pass `--all` to refresh every fixture) using an authenticated GitHub CLI (`gh`) session, which updates both `manifest.json` and [`REFERENCE.md`](../../REFERENCE.md) only for fixtures captured in that run:

```bash
dart run tool/capture_github_corpus.dart
dart run tool/sync_reference.dart --verify --require-github-captured
dart run tool/verify_spec.dart --github
```
