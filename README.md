# pyrlyn/ci

The central place for CI/CD configuration and tooling shared across pyrlyn projects: [rtok](https://github.com/pyrlyn/rtok), [kwa](https://github.com/pyrlyn/kwa), [zbmk](https://github.com/pyrlyn/zbmk) and [zrust](https://github.com/pyrlyn/zrust).

Documentation: [`docs/Home.md`](docs/Home.md) (an Obsidian vault; the repository root is the vault).

## Principles

- **CUE for workflows.** GitHub Actions workflows are defined in [CUE](https://cuelang.org) and validated against the official `cue.dev/x/githubactions` schema. YAML in each repository is generated with `cue export` and is never edited by hand.
- **mise for tools.** Every runtime and dependency (Rust, JDK, Zig, CUE, wasm tools and so on) is pinned in `mise.toml` and installed with [mise](https://mise.jdx.dev), both locally and in CI.
- **Pull requests only.** Every change lands through a pull request; nothing is pushed directly to `main`.

## Layout

```
cue.mod/module.cue      # CUE module github.com/pyrlyn/ci@v0 (published from Git tags)
steps/actions.cue       # #Pin and #Actions: shared action pins (commit SHA + tag)
steps/checkout.cue      # #Checkout
steps/cache.cue         # #Cache
steps/mise.cue          # #MiseInstall, the shared mise setup step
workflows/              # this repository's own workflows (a separate CUE module, not published)
.github/workflows/*.yml # generated from workflows/ with `mise run gen`
mise.toml               # pins cue; tasks `gen` and `check`
```

Generated YAML is `uses: <action>@<sha> # <tag>` (the tag comes from `#Pin.tag` in `steps/actions.cue`; the generator adds the comment after `cue export`). `#MiseInstall` pins the mise binary with `with.version` (default `2026.11.14`). A project can still set `name` or other `with` fields. Bumping an action is one change in `steps/actions.cue` plus a new release.

Planned packages: `matrix` (OS runner tables) and `jobs` (common test jobs).

## Using it from a project

Add the module as a dependency of the project's CUE module and import the package:

```cue
// ci/cue/cue.mod/module.cue
module: "github.com/pyrlyn/rtok/ci@v0"
language: version: "v0.18.0"
deps: "github.com/pyrlyn/ci@v0": v: "v0.1.0"
```

```cue
import "github.com/pyrlyn/ci/steps"

jobs: test: steps: [steps.#Checkout, steps.#MiseInstall, {run: "mise run test"}]
```

CUE fetches dependencies from an OCI registry, not from GitHub. Releases are published to GHCR by the `Publish CUE module` workflow when a `vX.Y.Z` tag is pushed, so a project resolves the module with:

```sh
export CUE_REGISTRY='github.com/pyrlyn=ghcr.io/pyrlyn,registry.cue.works'
```

(for example in the `[env]` table of the project's `mise.toml`). The first time a version is published, make the `github.com/pyrlyn/ci` package on GHCR public so CI can pull it without credentials.

Before a release exists, or to try an unreleased change, a project can point the dependency at a checkout with a module replace in `cue.mod/local-module.cue` (CUE v0.17+):

```cue
deps: "github.com/pyrlyn/ci@v0": replaceWith: "./.deps/pyrlyn-ci"
```

## Releasing

1. Merge the change to `main` through a pull request.
2. Tag the merge commit: `git tag v0.1.1 <sha> && git push origin v0.1.1`.
3. The `Publish CUE module` workflow runs `cue mod publish` for the tag.

## Checking changes

```sh
mise run check   # vet the module and the workflows, fail if the generated YAML is stale
mise run gen     # regenerate .github/workflows/*.yml after editing workflows/
```
