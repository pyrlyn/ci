---
title: ci
tags:
  - ci
  - moc
---

# ci

Map of the documentation for `pyrlyn/ci`, the shared CI configuration of pyrlyn projects.

## Start here

- [[Overview]]: what the repository provides and what state it is in.
- [[Usage]]: how a project imports the shared steps and resolves the module.

## How it works

- [[Architecture]]: the two CUE modules, the generator and the release path.
- [[Modules]]: every package and script, with its definitions and entry points.

## Working on it

- [[Build]]: toolchain, the `gen` and `check` tasks, what CI runs and how a release is cut.
- [[cloudflare-static]]: portable static assets, manual preview and production deployment.
- [[website-preview]]: opt-in public website pull request previews.
- [[remaining-work]]: open tasks by priority.

## Root files

- [README](../README.md): principles, layout and the short usage guide.
- [AGENTS.md](../AGENTS.md): rules for working in this repository.
- [mise.toml](../mise.toml): pinned tools and tasks.

## Review notes

- [[2026-12-27-review-notes]]: findings of the Dec 27 review that are not bugs
