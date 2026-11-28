# GitHub Renderer Oracle Corpus (`corpus/github/`)

`corpus/github/` holds the recorded GitHub `/markdown` API fixture suite that serves as the parity oracle for GitHub file rendering (`mode=markdown`) and GitHub comment rendering (`mode=gfm`).

## Layout

| Path | Role |
| :--- | :--- |
| `corpus/github/manifest.json` | Authoritative fixture manifest listing every fixture ID, API mode (`markdown` or `gfm`), authority (`github` or `preview`), mapped difference IDs, optional `recordedException`, capture date, and SHA-256 digests. |
| `corpus/github/inputs/<id>.md` | Raw Markdown input passed verbatim as `text` to `gh api markdown`. |
| `corpus/github/expected/<id>.html` | Verbatim HTML fragment returned by `gh api markdown`, written by `tool/capture_github_corpus.dart` and verified by `tool/sync_reference.dart --verify` and `tool/verify_spec.dart --github`. |

## Capturing & Verifying

Capture missing expected HTML outputs (or pass `--all` to refresh every fixture) using an authenticated GitHub CLI (`gh`) session, which also updates [`REFERENCE.md`](../../REFERENCE.md) with capture dates and SHA-256 digests:

```bash
dart run tool/capture_github_corpus.dart
dart run tool/sync_reference.dart --verify --require-github-captured
dart run tool/verify_spec.dart --github
```
