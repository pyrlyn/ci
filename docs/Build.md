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
| mise | at least `min_version` | [`mise.toml`](../mise.toml) |
| CUE | pinned under `[tools]` | [`mise.toml`](../mise.toml); both `cue.mod/module.cue` files declare the language version |

The generator script also calls `bash`, `python3` and `git`, which `mise.toml` does not pin.

## Tasks

```sh
mise run check   # vet the module and the workflows, fail if the generated YAML is stale
mise run gen     # regenerate .github/workflows/*.yml after editing workflows/
```

Both tasks run [`scripts/cue-gen.sh`](../scripts/cue-gen.sh), with the argument `check` or
`gen`. What the script does is described in [[Architecture#Generation]].

The check is `cue vet` on both modules plus the comparison of the regenerated YAML with the
committed files, followed by the unit tests. To run only the tests:

```sh
python3 -m unittest discover -s scripts
```

> [!note]
> `mise run check` rewrites the files under `.github/workflows/` before it compares them. After
> a failed check the working tree holds the regenerated YAML, ready to commit.

## Changing things

- **A shared step or an action pin:** edit the files under `steps/`, then run `mise run gen`.
  This repository's workflows use the working tree of `steps`, so a pin change usually changes
  the generated YAML too.
- **A pipeline rule:** edit `pipeline/pipeline.cue`, run `mise run check`, and roll it out as in
  [[Usage#Change a rule for every project]]. A change to a reusable workflow or to `stop-run` also
  needs `#Revision` moved to its merge commit, in a second pull request.
- **This repository's workflows:** edit `workflows/workflows.cue`, or `workflows/shared.cue` for
  the reusable ones, then run `mise run gen` and commit the YAML together with the CUE. Do not
  edit the YAML by hand.
- **The default mise version:** `#DefaultMiseVersion` in `steps/mise.cue`, then `mise run gen`.

## What CI runs

The `CI` workflow runs on pushes to `main`, on manual dispatch, and once per pull request, when it
is opened, reopened or marked ready for review. Drafts and later pushes start nothing; comment
`/ci` or `run ci` on the pull request to run it for the last commit.

- `Vet CUE and check generated YAML` checks out the repository, installs the pinned tools with
  `jdx/mise-action` and runs `mise run check`.
- `manual result` runs only after a manual dispatch and copies its outcome to the commit.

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
