---
title: Build and Check
aliases:
  - Build
tags:
  - ci
  - guide
---

# Build and check

## Toolchain

| Tool | Version | Source |
| --- | --- | --- |
| mise | at least `2026.11.14` | `min_version` in `mise.toml` |
| CUE | `0.18.0` | `[tools]` in `mise.toml`; both modules declare language version `v0.18.0` |

The generator script also calls `bash`, `python3` and `git`, which `mise.toml` does not pin.

## Tasks

```sh
mise run check   # vet the module and the workflows, fail if the generated YAML is stale
mise run gen     # regenerate .github/workflows/*.yml after editing workflows/
```

Both tasks run [`scripts/cue-gen.sh`](../scripts/cue-gen.sh), with the argument `check` or
`gen`. What the script does is described in [[Architecture#Generation]].

There are no unit tests. The check is `cue vet` on both modules plus the comparison of the
regenerated YAML with the committed files.

> [!note]
> `mise run check` rewrites the files under `.github/workflows/` before it compares them. After
> a failed check the working tree holds the regenerated YAML, ready to commit.

## Changing things

- **A shared step or an action pin:** edit the files under `steps/`, then run `mise run gen`.
  This repository's workflows use the working tree of `steps`, so a pin change usually changes
  the generated YAML too.
- **This repository's workflows:** edit `workflows/workflows.cue`, then run `mise run gen` and
  commit the YAML together with the CUE. Do not edit the YAML by hand.
- **The default mise version:** `#DefaultMiseVersion` in `steps/mise.cue`; see the warning in
  [[Modules#scripts]].

## What CI runs

The `CI` workflow runs on pushes to `main`, on pull requests and on manual dispatch. Its single
job checks out the repository, installs the pinned tools with `jdx/mise-action` and runs
`mise run check`.

## Releasing

From the README:

1. Merge the change to `main` through a pull request.
2. Tag the merge commit: `git tag v0.1.1 <sha> && git push origin v0.1.1`.
3. The `Publish CUE module` workflow runs `cue mod publish` for the tag.

The workflow triggers on tags matching `v*.*.*`, runs `mise run check` first and publishes to
GHCR as `github.com/pyrlyn/ci`. The README adds that after the first publication the package on
GHCR has to be made public so that CI in other repositories can pull it without credentials.

Dependency updates come from Renovate, configured by `renovate.json`, which extends the shared
preset `local>pyrlyn/.github:renovate-config`.
