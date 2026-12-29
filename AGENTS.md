# AGENTS.md

Before changes, read the current
[Pyrlyn organization policy](https://github.com/pyrlyn/.github/blob/main/docs/Home.md),
including the Markdown filename rule. Apply only
[engineering profiles](https://github.com/pyrlyn/.github/blob/main/docs/profiles/index.md)
relevant to this repository.

Follow more-specific project and nested agent instructions without silently waiving
mandatory organization safety or owner-approval rules. If applicable instructions conflict
or the canonical policy is unavailable for a policy-sensitive change, ask the maintainer.

If an AGENTS.md or CLAUDE.md exists higher in the tree, follow it too; on conflict, ask the creator.

## What this repo is

Shared CI configuration for pyrlyn projects. The CUE module `github.com/pyrlyn/ci@v0` provides
the `steps` package with GitHub Actions step fragments pinned by commit SHA and the `pipeline`
package with the shared rules of a CI workflow; projects import them
and generate their workflow YAML with `cue export`. This repository's own workflows are written
in `workflows/` and generated into `.github/workflows/` with `mise run gen`; the YAML is never
edited by hand and `mise run check` fails when it is stale.

| Path | Role |
| --- | --- |
| `steps/` | Published package: action pins and step fragments. |
| `pipeline/` | Published package: triggers, concurrency, manual result, `/ci` command, billing skip. |
| `templates/` | `gen.sh`, which every project copies to `ci/cue/`. |
| `workflows/` | This repository's workflows and the reusable ones, a separate unpublished CUE module. |
| `scripts/` | Generators (this repository and projects) and the helper that adds tag comments to pinned actions. |
| `.github/workflows/` | Generated YAML. |
| `.github/actions/stop-run/` | Composite action that cancels a run from a failed job. |

## Documentation

The repository root is the Obsidian vault (`.obsidian/`); notes live in `docs/` and start
from `docs/Home.md`. This vault uses internal wiki-links and embeds; use
Markdown links for external URLs and source files.
Follow the [organization Markdown vault rules](https://github.com/pyrlyn/.github/blob/main/docs/markdown-vault.md).
