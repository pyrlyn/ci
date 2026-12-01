# pyrlyn/ci

The central place for CI/CD configuration and tooling shared across pyrlyn projects: [rtok](https://github.com/pyrlyn/rtok), [kwa](https://github.com/pyrlyn/kwa), [zbmk](https://github.com/pyrlyn/zbmk) and [zrust](https://github.com/pyrlyn/zrust).

## Principles

- **CUE for workflows.** GitHub Actions workflows are defined in [CUE](https://cuelang.org) and validated against the official `cue.dev/x/githubactions` schema. YAML in each repository is generated with `cue export` and is never edited by hand.
- **mise for tools.** Every runtime and dependency (Rust, JDK, Zig, CUE, wasm tools and so on) is pinned in `mise.toml` and installed with [mise](https://mise.jdx.dev), both locally and in CI.
- **Pull requests only.** Every change lands through a pull request; nothing is pushed directly to `main`.

## Layout

```
cue.mod/module.cue   # CUE module github.com/pyrlyn/ci@v0
steps/mise.cue       # package steps: #MiseInstall, the shared mise setup step
```

Planned packages: `matrix` (OS runner tables), `cache` (cargo, Gradle, Konan caches) and `jobs` (common test jobs).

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

jobs: test: steps: [steps.#MiseInstall, {run: "mise run test"}]
```

Versions are published as Git tags and as CUE module releases (`cue mod publish v0.1.0`) to an OCI registry selected with `CUE_REGISTRY`. Until the first release, projects can vendor this repository.

## Checking changes

```sh
mise exec cue -- cue vet ./...
```
