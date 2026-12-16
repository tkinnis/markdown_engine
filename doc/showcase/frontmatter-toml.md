+++
title = "TOML frontmatter"
draft = false
tags = ["a", "b"]

[owner]
name = "Test"
+++

# TOML frontmatter

A document whose frontmatter is TOML. `MarkdownOptions.github()` parses `+++` TOML frontmatter into a `FrontmatterNode`, unlike GitHub's file view ([the differences](../API_MANUAL.md#differences-from-github)).
