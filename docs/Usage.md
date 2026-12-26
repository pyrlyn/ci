---
title: Usage
tags:
  - ci
  - guide
---

# Usage

How a project uses the shared steps. The module examples are the ones in the README.

## Add the dependency

Add `github.com/pyrlyn/ci@v0` to the `deps` of the project's CUE module:

```cue
// ci/cue/cue.mod/module.cue
module: "github.com/pyrlyn/rtok/ci@v0"
language: version: "v0.18.0"
deps: "github.com/pyrlyn/ci@v0": v: "v0.1.0"
```

## Import the steps

```cue
import "github.com/pyrlyn/ci/steps"

jobs: test: steps: [steps.#Checkout, steps.#MiseInstall, {run: "mise run test"}]
```

This repository's own workflows are a complete example: see
[`workflows/workflows.cue`](../workflows/workflows.cue), which validates each workflow against
`githubactions.#Workflow` and reuses a shared list of set-up steps.

## Step fragments

All definitions are listed in [[Modules#steps]]. In short:

- `steps.#Checkout`: checks out the current repository. Set `with` to check out another one.
- `steps.#MiseInstall`: installs the tools from the project's `mise.toml`. `with.version` pins
  the mise binary and defaults to `#DefaultMiseVersion`. A project can set `name`,
  `with.install`, `with.cache` or another version.
- `steps.#Cache`: caches a path. `with.path` and `with.key` must be set by the project.
- `steps.#Actions.<name>.ref`: the pinned `<repo>@<sha>` of a shared action, for a step that the
  package does not wrap.

A fragment is a CUE definition, so a project narrows it by unification:

```cue
steps.#MiseInstall & {with: cache: false}
```

## Resolving the module

CUE fetches dependencies from an OCI registry, not from GitHub. Releases of this module are
published to GHCR, so a project sets:

```sh
export CUE_REGISTRY='github.com/pyrlyn=ghcr.io/pyrlyn,registry.cue.works'
```

The README suggests the `[env]` table of the project's `mise.toml` for this.

> [!note]
> This repository has no version tag yet, so nothing has been published from it. Until a release
> exists, use the local replace below.

## Using an unreleased checkout

A project can point the dependency at a checkout of this repository with a module replace in
`cue.mod/local-module.cue` (CUE v0.17 or newer):

```cue
deps: "github.com/pyrlyn/ci@v0": replaceWith: "./.deps/pyrlyn-ci"
```

## Tag comments in generated YAML

`cue export` produces `uses: <repo>@<sha>` without the tag. To get `uses: <repo>@<sha> # <tag>`
in a project's YAML, the project's generator has to run the same post-processing as this
repository's: export `#Actions` as JSON and pass it with each YAML file to
[`scripts/annotate-action-pins.py`](../scripts/annotate-action-pins.py). See
[[Architecture#Generation]].
