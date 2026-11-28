# Reference Specification & Upstream Pins

This document is the **single source of truth** for the upstream CommonMark and GitHub Flavored Markdown (`cmark-gfm`) specifications, the recorded GitHub `/markdown` renderer corpus, fixture counts, and SHA-256 digests that **`markdown_engine`** targets and verifies via `tool/sync_reference.dart`, `tool/capture_github_corpus.dart`, and `tool/verify_spec.dart`.

---

## Pinned Versions & Integrity

| Component | Version / Value | Notes |
| :--- | :--- | :--- |
| `markdown_engine` | See `packages/markdown_engine/pubspec.yaml` | Authoritative lockstep pure-Dart core package version (synchronized with `packages/markdown_engine/CHANGELOG.md` via `tool/check_versions.dart`). |
| `markdown_engine_flutter` | See `packages/markdown_engine_flutter/pubspec.yaml` | Authoritative lockstep Flutter rendering package version (synchronized with `packages/markdown_engine_flutter/CHANGELOG.md` via `tool/check_versions.dart`). |
| `commonmark` | `0.31.2` | Pinned CommonMark specification (`https://spec.commonmark.org/0.31.2/spec.json`, `652` official examples). |
| `cmark-gfm` | `0.29.0.gfm.13` | Pinned GitHub Flavored Markdown reference (`github/cmark-gfm` tag `0.29.0.gfm.13`, `test/spec.txt` `672` examples + `test/extensions.txt` `30` examples). |

---

## Vendored Spec Fixtures & SHA-256 Digests

`tool/sync_reference.dart --verify` computes the SHA-256 digest of every vendored file under `corpus/spec/` and enforces an exact match against the hashes recorded below:

| File | Upstream Source | Examples | SHA-256 Digest |
| :--- | :--- | ---: | :--- |
| `corpus/spec/commonmark_0.31.2.json` | `https://spec.commonmark.org/0.31.2/spec.json` | 652 | `d431b29d97b6f73e69d547109cf5081578fac931e72afe95639ebe766c1b2a20` |
| `corpus/spec/gfm_0.29.0_spec.txt` | `github/cmark-gfm` (`0.29.0.gfm.13`) `test/spec.txt` | 672 | `7d8e5814befec287ac116786d81ff14e0adc9b13295b4494649e995408fd871c` |
| `corpus/spec/gfm_0.29.0_extensions.txt` | `github/cmark-gfm` (`0.29.0.gfm.13`) `test/extensions.txt` | 30 | `a2a45e98be9fca95f564f927265a0f63beea6cae5369d1cf4bde44caa51b2a3a` |

---

## Specification Breakdown & Extension Scope

### CommonMark `0.31.2` (`652` Examples)

The official CommonMark 0.31.2 JSON test suite covers:

* **Leaf Blocks**: Tabs, thematic breaks, ATX and setext headings, indented and fenced code blocks, HTML blocks, paragraphs, and blank lines.
* **Container Blocks**: Block quotes, list items, and ordered or bullet lists.
* **Inlines**: Backslash escapes, entity and numeric character references, code spans, emphasis and strong emphasis, links, images, autolinks, raw HTML, hard and soft line breaks, and textual content.
* **References**: Link reference definitions and reference-link resolution across all 652 official examples.

### GitHub Flavored Markdown `0.29.0.gfm.13`

* **`test/spec.txt` (672 examples)**: 648 core CommonMark 0.29 examples, 22 inline GFM extension examples (8 `table`, 2 `strikethrough`, 11 `autolink`, 1 `tagfilter`), and 2 `disabled` task-list examples.
* **`test/extensions.txt` (30 examples)**: Dedicated GFM extension and interoperability suite covering tables, strikethrough, autolinks (including 1 `<IGNORE>` crash-regression fixture), HTML `tagfilter`, footnotes, and task lists.

### Additional Corpus & Engine Suites

| Suite | Path | Scope |
| :--- | :--- | :--- |
| **GitHub Renderer** | `corpus/github/` | `95` recorded GitHub `/markdown` REST API fixtures (`mode=markdown` and `mode=gfm`) captured via `tool/capture_github_corpus.dart` and evaluated via `tool/verify_spec.dart --github`. |
| **Extensions** | `corpus/extensions/` | GitHub alerts, YAML/TOML frontmatter, footnotes, definition lists, inline/display math, subscript/superscript/highlight/emoji/smartypants formatting, heading slugs, and HTML blocks. |
| **Security** | `corpus/security/` | XSS HTML injection vectors, unsafe URL schemes (`javascript:`, `vbscript:`, `data:`), deep nesting stress tests, and large table bounds. |
| **Streaming** | `corpus/streaming/` | Chunked streaming response sequences and incremental editor diff updates. |

---

## GitHub Renderer Corpus (`corpus/github/`)

`tool/capture_github_corpus.dart` records verbatim HTML from `gh api markdown` (`X-GitHub-Api-Version: 2022-11-28`) across `95` fixtures (`95` captured, `0` pending), and `tool/sync_reference.dart --verify --require-github-captured` validates every captured digest below:

| Fixture ID | Mode | Authority | Capture Date | Expected HTML SHA-256 |
| :--- | :--- | :--- | :--- | :--- |
| `inline-html-a-href-paragraph` | `markdown` | `github` | `2026-11-28` | `96b60924934a7c491f33d3dcd575528ef834405be49768e41abc7764d688363a` |
| `inline-html-a-href-containers` | `markdown` | `github` | `2026-11-28` | `88e9febc1b081968a2d7df11e4ed220fb42f93da5e4fd309c0eaa6934e45446d` |
| `nested-links-html-block` | `markdown` | `github` | `2026-11-28` | `1234245a9443031fc3ba2964bc4dca5d8fbe3d9abc9ec23e1a34f52f59c37830` |
| `nested-links-inline-and-markdown` | `markdown` | `github` | `2026-11-28` | `027394d6b3935c517ad15092efd133f9a9f3c1d3e9c01bc46345fdad28da325e` |
| `inline-unknown-tags-dropped` | `markdown` | `github` | `2026-11-28` | `69e54a67fe02c45c5f6f0038046cb2333203caa3acfd9d93825194adabe9066a` |
| `inline-pi-decl-cdata` | `markdown` | `github` | `2026-11-28` | `3569b7e11cc1ca15bc49e00d79ccc681f9be553d0c0b1061ee87db7da00baf49` |
| `inline-unclosed-formatting-tag` | `markdown` | `github` | `2026-11-28` | `ef77f6beca0efc9f9e2b11daf1f128baf8741a931e7b925d3e7c82733cef80e0` |
| `inline-crossed-formatting-tags` | `markdown` | `github` | `2026-11-28` | `14e2b08efbe6edd62ea12a42422c75b4b64f42cb8eb8c6eb7cf1b84afef4a1b6` |
| `inline-cite-dfn-tt` | `markdown` | `github` | `2026-11-28` | `36be8337d20ed15950d1999bac0bedc8eeef5c83fbad624f4d6980d76775eb9a` |
| `inline-kbd-bare-vs-attributed` | `markdown` | `github` | `2026-11-28` | `292034fdc8fd8321aaec943d17afefb943a18f19076a6903c69c94099054c15a` |
| `inline-abbr-tooltip` | `markdown` | `github` | `2026-11-28` | `30c8ceec245779395067e98814fe058d4910c3820e733a3f480eb644673fc8c0` |
| `inline-widget-span-runs` | `markdown` | `preview` | `2026-11-28` | `eacc902baa166cd25376fdaa1817dbd0673a7e10b16f28bb56e3cd1428475b63` |
| `linked-image-focus` | `markdown` | `github` | `2026-11-28` | `502cfa0c579883dafe2bbf8ae72824da4a722504cd0b7b17015b18c0a16bc56d` |
| `math-inline-double-dollar` | `markdown` | `github` | `2026-11-28` | `d059e7bdc99b353cce12af4d33c5dfc50646ff786b0f63f0e3cc3ee59d9d73b0` |
| `math-escaped-parens-brackets` | `markdown` | `github` | `2026-11-28` | `86800c8653cb0c5daee3283217668ba168304cff0b0d40f719aca1ee976179e8` |
| `math-dollar-currency-probe` | `markdown` | `github` | `2026-11-28` | `f7dd4d7584bda39e291eab6532a4f483365ffb73091a70f49a4f1c883773f5b5` |
| `math-dollar-spacing-rules` | `markdown` | `github` | `2026-11-28` | `23ce469c6c57ae188ee764052785f339fd4cb6bb438ba991d391e17850e306d5` |
| `math-backtick-inline` | `markdown` | `github` | `2026-11-28` | `bdd4504fa93672d8a7d5ab3c6d7a2ac15279a5f2572a36d951761d51209eec56` |
| `math-fenced-code-block` | `markdown` | `github` | `2026-11-28` | `99c930fe55a0dfa49a5157adc68c7d6bc275764672c6c8686d52d615d95a6e17` |
| `tilde-spaced-strikethrough` | `markdown` | `github` | `2026-11-28` | `0fbd68baf267cba4d7df143585a98399ac5c107c2aaf1a7541497e0add9d0e82` |
| `tilde-tight-subscript-vs-strike` | `markdown` | `github` | `2026-11-28` | `68bd7de3ea4ae6858c26ebcbefdaee60b4349c3949e299bf308a5d8b9765b511` |
| `superscript-spaces-and-brackets` | `markdown` | `github` | `2026-11-28` | `07c36631d2234f72d38b97e6e7f16b9053a0978ad86d8b196b55a9cc64594cc3` |
| `emoji-gemoji-sparkles` | `markdown` | `github` | `2026-11-28` | `d9d2ef62df4c4e8ea19b9138de9bd83b56638657a7413c93e6617579316fd479` |
| `emoji-image-only-octocat` | `markdown` | `github` | `2026-11-28` | `6dc5662f1563f053f0dfe8f875ae29f540662be1d26beee1ec02233d4e2a244e` |
| `alert-lowercase-marker` | `markdown` | `github` | `2026-11-28` | `8c40e0c5159ae8ca79907b367e676ec2aed6648b72dff37049dd24c73bfa9fe4` |
| `alert-text-on-marker-line` | `markdown` | `github` | `2026-11-28` | `ea44e08447e126c6edc0657a95e4c6657fa2d43f08213075af736a71641917c7` |
| `alert-nested-in-list` | `markdown` | `github` | `2026-11-28` | `61d0f7527add1cc94b27bdbfe2fea048dc6ad9ba09065cbdcf280f64c539828d` |
| `alert-nested-in-blockquote` | `markdown` | `github` | `2026-11-28` | `118d9d1abde3fb4ce1f8f2736e1a2c0c84dcd88fc11561074acb3348dcf1e157` |
| `footnote-case-insensitive-label` | `markdown` | `github` | `2026-11-28` | `0e011b7df1ab6cdc8054c3ddd62e2211bc485c5742a3c2e41305787c8fcd8e24` |
| `footnote-undefined-reference` | `markdown` | `github` | `2026-11-28` | `e90af04d1962fb66dcba848b1dd07d2f8b1b5411afbe6ceeaebe00d9f5569ed3` |
| `container-nesting-cap` | `markdown` | `github` | `2026-11-28` | `c7cc2a1191dd63887bdb164b48cf4f59a9973748072718ba5398b0dfaf56a0a3` |
| `heading-explicit-id-atx` | `markdown` | `github` | `2026-11-28` | `d6364a23ad55e9ef268e046273f00bc5bba00ea30a62c9ad3a44bf1d2a38c6dc` |
| `heading-explicit-id-setext-nested-charset` | `markdown` | `github` | `2026-11-28` | `11923745d520982fcda8f27cb3f954e04c148d5b65a467f5cf66e010bec89bf4` |
| `heading-slug-underscore-and-spaces` | `markdown` | `github` | `2026-11-28` | `e27bbe889304518c3a985467e945d8076e842fd36311697d8df6de3d65dcf356` |
| `heading-slug-strasse` | `markdown` | `github` | `2026-11-28` | `f90e139cef1f29e4eac2e6506ca4963042f6831eafdca5b0c459206bf397b9b5` |
| `heading-slug-emoji` | `markdown` | `github` | `2026-11-28` | `fee5264122dc7d2013796bf00c84e1d63b1cf2aa8e8104655133cd4cf332c3d7` |
| `heading-slug-tab` | `markdown` | `github` | `2026-11-28` | `9b925469ea378129ca496859bc473cf5735dad73304f4d21ecaaa6c02fa90b10` |
| `heading-slug-empty` | `markdown` | `github` | `2026-11-28` | `0348a692675f0de1e7b6e3e95daaebb2d066b01de1e8186ed59b567406feff4a` |
| `heading-slug-duplicate-dedup` | `markdown` | `github` | `2026-11-28` | `fb34bc64085bf8e81fc5335193bd457535bccc44762b1fbe0d7708073c50bfc9` |
| `smart-punctuation-literal` | `markdown` | `github` | `2026-11-28` | `8ada27970ccb148af76ba6446535b612c8c6c3f557411a44985b54d51e680d43` |
| `abbreviations-literal` | `markdown` | `github` | `2026-11-28` | `65e888c00b471d342ae3f128e60f9614f26bf1a7c48e26905c9dc74b6a22619a` |
| `highlight-and-deflist-literal` | `markdown` | `github` | `2026-11-28` | `15b92d3b9feb56882bb3cf423686ed26a10bc54df6db788ecd3ddd049a790145` |
| `html-type6-no-markdown` | `markdown` | `github` | `2026-11-28` | `c72e59190289ca1528d237d52bbf376199e19cf424333ac68506c9630f0affc1` |
| `html-td-and-li-no-markdown` | `markdown` | `github` | `2026-11-28` | `38f8b1ceb48a217750bcd5be6e52b2d33227be81b6794fd1439fb1fcf7ac4995` |
| `html-div-align-blank-lines` | `markdown` | `github` | `2026-11-28` | `27f6e2ca348f16830940d3ff2a40cfe7c6eb17c48b1839649d80814d7ba363f5` |
| `html-multi-attr-align-blank-lines` | `markdown` | `github` | `2026-11-28` | `ac80a5d48c5d1bb45fd06c587166dbeba53e59199839f7aa1038b07f651db1f1` |
| `html-containers-in-list-and-quote` | `markdown` | `github` | `2026-11-28` | `36fbb9bebba5c4e68ab62cc81617fdf5ea3dc4bc163463caf4a9d0df5baba1f3` |
| `html-unknown-block-elements` | `markdown` | `github` | `2026-11-28` | `80ce2acf44294975953737800f22c52ec8f023f0c4ac68bbfb6a05670b819ff6` |
| `html-svg-stripped` | `markdown` | `github` | `2026-11-28` | `09613e18984dd2d3e7da8cebac059d612aa45a36b36b0af41fb88c70579a4f24` |
| `html-inline-script-and-style` | `markdown` | `github` | `2026-11-28` | `47f0a19c3ff95499204963032d225875daee449df03776d3cc117bfd819a012c` |
| `html-fieldset-and-label` | `markdown` | `github` | `2026-11-28` | `b03c02e37610064208c193490efcc29679db5d7c3e194df4ff42c5f9c23e22ff` |
| `html-headings-anchors-and-dedup` | `markdown` | `github` | `2026-11-28` | `3847da8609517ece4992e8f6a48dfc71fe02556586c8cc0f99563d399a618e08` |
| `html-block-anchor-id` | `markdown` | `github` | `2026-11-28` | `9b28a5a9cc48de8c3b4d16dfeb5f609e41c485da1b30e9171a888d12d15a359c` |
| `html-inline-anchor-name` | `markdown` | `github` | `2026-11-28` | `cc07d935e7df3313488fcc6eaaf6384ee207291aabd2c6153a236666aab915c9` |
| `html-pre-leading-newline` | `markdown` | `github` | `2026-11-28` | `a2faaeb67215671e9d85070ade06f3af9bf9cd66b726cc14f5d7596b010fe073` |
| `html-named-entities-full` | `markdown` | `github` | `2026-11-28` | `2924362a4d511aa1454404c39ef086b70d720bb6da21430b814b4f34f0e1dd1c` |
| `html-img-percent-width` | `markdown` | `github` | `2026-11-28` | `e4d12136ea20e504139adee989b8ce16a36d4da93e5473003ffebd5912fbe7d8` |
| `html-img-align-attribute` | `markdown` | `github` | `2026-11-28` | `0314f61da49b49088c2e5a9a968673904db5ad78d1ae1b38232e2e5837658a3e` |
| `html-picture-prefers-color-scheme` | `markdown` | `github` | `2026-11-28` | `eeb2b777049884ec5d821f676ee428c2123fc69f5be4261658f0ce055784525d` |
| `html-table-structure-and-rows` | `markdown` | `github` | `2026-11-28` | `03b8004440f091d617ddeb4fac1118dfb99de51eee76894127150c803d7f6e24` |
| `html-ol-start-leading-digits` | `markdown` | `github` | `2026-11-28` | `a5b4295fc13adde95b50fc742ea9850fc7316458aa7d80869f1018c497a9b6f0` |
| `html-details-no-summary` | `markdown` | `github` | `2026-11-28` | `d15ada9c4062ecd4c49ae7b6828bccf69c4f90f9907be506e8c023ab402c49f0` |
| `html-details-open-attribute` | `markdown` | `github` | `2026-11-28` | `ca981e6fe56f18b3cf7503d3df9a70886676a30f6cc42202236b6d1a2c1e5d72` |
| `html-img-control-and-bidi-attrs` | `markdown` | `github` | `2026-11-28` | `c82ac14dfc969f143343d6e6ed83d10b7384b50ff6b63ac5de7bb4d5b2aeb783` |
| `html-deep-fragment-cap` | `markdown` | `github` | `2026-11-28` | `17422ae3a40918095d44aa4df2657eb258a22f8d1857c9cf1fea20cddd3c8772` |
| `mailto-links-live` | `markdown` | `github` | `2026-11-28` | `cb28d0c24d44ed61e974a1f362e3151db28e4bd7d6d3626347639c782225f9b5` |
| `comment-soft-break-br` | `gfm` | `github` | `2026-11-28` | `a5cf790d705e375b9450b4c2ed869bb3ec15b59585f8f6aa4edae251394addaf` |
| `comment-headings-no-anchors` | `gfm` | `github` | `2026-11-28` | `b40fbc867cc8823121ec8c857a012edaf6c9106f7d988cea1dd6453bf1c74ac9` |
| `comment-extensions-alerts-math-details-kbd` | `gfm` | `github` | `2026-11-28` | `3ff6e7f4ee46c961826c9167a8ab62dae669f79110682141e562f063b0f0c639` |
| `comment-frontmatter-not-stripped` | `gfm` | `github` | `2026-11-28` | `87f96958dd49ee22fbe80c56ef4c5537242c0755b22d3dddaeb9595e37a56d14` |
| `comment-inline-html-a-href` | `gfm` | `github` | `2026-11-28` | `3b23c21777a817200056bf3045712ce9761cf9808651f7f7859fd398a42e189e` |
| `look-task-checkbox-sizing` | `markdown` | `preview` | `2026-11-28` | `f9acf687f579cadeef558e6fef0ccd455f93143963531e71b2261d0a9147cf21` |
| `look-list-marker-alignment` | `markdown` | `preview` | `2026-11-28` | `6e627b982d698286565d6f0f12396a6f10970fa40ebdb16070e554d4562dd365` |
| `heading-weight` | `markdown` | `github` | `2026-11-28` | `00f881f2d990be5eb26151512926d5dc80b1cc749230989a8b4c3874a56289bc` |
| `look-inline-code-run-colour` | `markdown` | `preview` | `2026-11-28` | `a97a8257b9d9e0e0108ffd8adfcc13766f24dd6eb0e89824814ee23acbd92bb4` |
| `look-footnote-section-muted-gutter` | `markdown` | `preview` | `2026-11-28` | `899f106232554c09ea6e6cd482b44d27af1524c66011f182f4b0055c10ddd88d` |
| `rtl-blockquote-bar` | `markdown` | `preview` | `2026-11-28` | `c75b051144fef5056bca66c9782727a435e2bd002295c8120a07b23e73f66d9f` |
| `rtl-alert-bar-and-corners` | `markdown` | `preview` | `2026-11-28` | `e45d9ab6e8816cdc3bc2bde108c67f8d219036a978e3f91eff1fe0ce1f2129b1` |
| `rtl-definition-list-indent` | `markdown` | `preview` | `2026-11-28` | `6b2732e9b8047a8bcdac5138cfe523e58b1cf17954c15284fc9beceb107ee109` |
| `rtl-footnote-backlink-gap` | `markdown` | `preview` | `2026-11-28` | `ed5c4b53a1096548f821964ad6b9835e1dcab64f8a5c505f2bf7037106e0664c` |
| `rtl-unaligned-table-cells` | `markdown` | `preview` | `2026-11-28` | `313f4fa1ca1402201c003d629b3e2af308e073e56a16ece6ce3d184fcbd366a5` |
| `copy-soft-break-as-space` | `markdown` | `preview` | `2026-11-28` | `219df0dd66ce057988d63b94ed80fc05acdf1ef0292ba39e7b4a9fb4f35c0d25` |
| `copy-alert-title-and-list-markers` | `markdown` | `preview` | `2026-11-28` | `dbda84cf4d735bcf749892ce2ca445b47fef599b24acd531b33a8ac400415f65` |
| `copy-frontmatter-and-footnote-backlinks` | `markdown` | `preview` | `2026-11-28` | `83df90d1ad1f2f6fe3a7561e95f10178fd658e8b33c882545063e8d60f32e15b` |
| `copy-keyboard-extend-unbuilt` | `markdown` | `preview` | `2026-11-28` | `64ad8613b43c6b65f9c8e92adbfedc69e45939b416b824b08734248cbef3e35e` |
| `nav-anchor-case-sensitivity` | `markdown` | `github` | `2026-11-28` | `754c3cd3f3867b7badfa6a94a261c265218ac194643f975eddc96da0b77f605d` |
| `nav-footnote-anchor-namespace` | `markdown` | `github` | `2026-11-28` | `a59649a4be4b4ddbf8fbf200a174cdc302ccca09974713a13be81ca4e0d64e96` |
| `nav-jump-to-place-fraction` | `markdown` | `preview` | `2026-11-28` | `f243ed0d55fcc318c9d2610555ac2b01f43716f042095ad22a4f733e27b07e11` |
| `nav-details-closed-anchor-reveal` | `markdown` | `preview` | `2026-11-28` | `cdc41969c96f00915f9d038da8e42471eb4fb4bfe5de9134c67ab1f39ee9a58a` |
| `outline-nested-headings-quotes-lists` | `markdown` | `github` | `2026-11-28` | `301734081889ee73904ff2e59769e8d4055ad801c904e8e3d083185fdff0e58d` |
| `outline-cr-normalisation-lines` | `markdown` | `preview` | `2026-11-28` | `50cd401396ed813142c229dc94c90955a7232db4110cad2e4e98e1e0fb901acf` |
| `frontmatter-nested-yaml` | `markdown` | `github` | `2026-11-28` | `aeffc3b37ea6cce7bb3ca8d66f39ba124a548c233f714a09728f10609f0b5be8` |
| `perf-keystroke-suffix-identity` | `markdown` | `preview` | `2026-11-28` | `cdc0d4fb2e269f9237c54dd1fb2d2c02c851396a78f42321d2b90eccea41927b` |
| `perf-virtualization-and-selection-containers` | `markdown` | `preview` | `2026-11-28` | `4c0611f62d883189fcf6f22264e2502009469f2330d013fcc5c8cb779ebfeb1f` |
| `perf-heading-semantics-platform` | `markdown` | `preview` | `2026-11-28` | `1568b373fce67d005752479cc5f99c63e87147793209aaf9b1564aa3b588bf5c` |
