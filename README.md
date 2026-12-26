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
workflows/              # this repository's own workflows and the reusable ones (a separate CUE module, not published)
.github/actions/stop-run # action that cancels a run from a failed job
.github/workflows/*.yml # generated from workflows/ with `mise run gen`
mise.toml               # pins cue; tasks `gen` and `check`
```

Generated YAML is `uses: <action>@<sha> # <tag>` (the tag comes from `#Pin.tag` in `steps/actions.cue`; the generator adds the comment after `cue export`). `#MiseInstall` pins the mise binary with `with.version` (default `2026.11.14`). A project can still set `name` or other `with` fields. Bumping an action is one change in `steps/actions.cue` plus a new release.

## Pull request CI: order and the `run ci` comment

Every pyrlyn repository runs its CI in the same order. Each stage needs all jobs of the one before it, and a failed job cancels the rest of the run:

1. linters and other checks
2. tests on Linux
3. macOS, Windows, benchmarks, Sonar and everything else

CI starts by itself once, when a pull request is opened, reopened or marked ready for review. Drafts and later pushes start nothing. To run it again for the last commit, comment `/ci`, `run ci` or `запусти ci` on a line of its own, in any letter case; this needs write access to the repository. Two reusable workflows and an action do this:

- `ci-command.yml` checks the comment and its author, then starts the CI workflow on the pull request's branch. It never runs code from the pull request.
- `ci-report.yml` copies the result to the commit as the status `run ci / <workflow file>`, because GitHub does not show dispatched runs on a pull request. `required` also reports the checks that a ruleset requires.
- `.github/actions/stop-run` cancels the run from a failed job. Add it as the last step of a job that has other jobs running beside it, with `if: failure()` and the job permission `actions: write`. Jobs of later stages are skipped by `needs`, and `fail-fast` stops the rest of a matrix, so neither needs it.

A repository adds a caller:

```yaml
# .github/workflows/ci-command.yml
name: CI command
on:
  issue_comment:
    types: [created]
permissions: {}
jobs:
  command:
    permissions: {actions: write, contents: read, pull-requests: write, statuses: write}
    uses: pyrlyn/ci/.github/workflows/ci-command.yml@<sha>
```

and a last job in its CI workflow, which needs a `workflow_dispatch` trigger:

```yaml
  manual-result:
    needs: [lint, linux, desktop]  # every CI job
    if: always() && github.event_name == 'workflow_dispatch'
    permissions:
      statuses: write
    uses: pyrlyn/ci/.github/workflows/ci-report.yml@<sha>
    with:
      needs: ${{ toJSON(needs) }}
```

GitHub starts comment workflows from the default branch, so the comment works once the caller is merged there. A branch made before that needs the default branch merged into it first. For a pull request from a fork, close and reopen it instead: a dispatched run could read secrets.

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
