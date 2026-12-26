---
title: Overview
tags:
  - ci
  - overview
---

# Overview

`pyrlyn/ci` holds CI configuration that pyrlyn projects share. It is a
[CUE](https://cuelang.org) module, `github.com/pyrlyn/ci@v0`, whose `steps` package defines
reusable GitHub Actions step fragments and whose `pipeline` package defines the rules every CI
workflow follows. A project imports them into its own CUE workflow definitions and generates its
workflow YAML with `cue export`. The repository also holds the
reusable workflows and the action behind the shared pull request CI, see
[[Architecture#Shared pull request CI]].

The README names [rtok](https://github.com/pyrlyn/rtok), [kwa](https://github.com/pyrlyn/kwa),
[zbmk](https://github.com/pyrlyn/zbmk) and [zrust](https://github.com/pyrlyn/zrust) as the
projects it serves.

## Principles

These come from the README and are enforced by the code where noted.

- **CUE for workflows.** Workflows are written in CUE and validated against the
  `cue.dev/x/githubactions` schema. The YAML under `.github/workflows/` is generated and never
  edited by hand; CI fails when it is stale.
- **mise for tools.** Tools are pinned in `mise.toml` and installed with
  [mise](https://mise.jdx.dev) locally and in CI.
- **Pinned actions.** Every shared step refers to its action by a 40-character commit SHA. The
  release tag is recorded next to the SHA and written into the generated YAML as a comment.
- **Pull requests only.** Changes land through pull requests.

## What exists today

| Part | State |
| --- | --- |
| `steps` package: `#Checkout`, `#Cache`, `#MiseInstall`, action pins | Present. |
| `pipeline` package: triggers, concurrency, manual result, `/ci` command, billing skip | Present. |
| Generator for projects (`templates/gen.sh`, `scripts/generate-project.sh`) | Present. |
| Generator and stale-YAML check (`mise run gen`, `mise run check`) | Present. |
| This repository's own workflows | Present, generated from `workflows/`. |
| Reusable `ci-command` and `ci-report` workflows, `stop-run` action | Present; other repositories call them by commit SHA. |
| Published release on GHCR | The publish workflow exists. The repository has no version tag yet. |
| `matrix` (OS runner tables) and `jobs` (common test jobs) packages | Planned, per the README. |

> [!note]
> `workflows/cue.mod/module.cue` and the README example name version `v0.1.0` of the module.
> Inside this repository that version is overridden by a local replace, see
> [[Architecture#Two CUE modules]].

## Where to go next

- [[Usage]] to consume the module from a project.
- [[Architecture]] and [[Modules]] to change it.
- [[Build]] to run the checks.
