<h1><picture><source media="(prefers-color-scheme: dark)" srcset="assets/logo-dark.svg"><img src="assets/logo.svg" width="32" height="32" align="absmiddle" alt=""></picture> pyrlyn/ci</h1>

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
pipeline/pipeline.cue   # triggers, concurrency, manual result, `/ci` command, billing skip
workflows/              # this repository's own workflows and the reusable ones (a separate CUE module, not published)
templates/gen.sh        # generator entry point that a project copies to ci/cue/gen.sh
renovate-cue.json       # Renovate preset for projects with generated workflows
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

The `pipeline` package writes both callers: `#CommandWorkflow` is the whole `ci-command.yml` and `#ManualResult` is the last job of a CI workflow. The YAML they produce is:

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

## When GitHub refuses to start runners

GitHub starts no jobs in a private repository when a payment failed or the spending limit is reached. It marks each of them as failed without running a step, so nothing inside the job can react. With `#private: true`, `pipeline.#Jobs` adds one small `runner` job that all others need:

- GitHub gives a runner: the job passes and CI runs as usual.
- GitHub refuses: only the `runner` job is red, every other job is skipped, and the run itself does not fail. The name of the red job says that CI did not run.

Do not set it in a repository with required checks: GitHub counts a skipped check as passed, so untested code could be merged. Public repositories do not need it, because standard runners are free there.

Planned packages: `matrix` (OS runner tables) and `jobs` (common test jobs).

## Using it from a project

A project keeps its workflows in `ci/cue` and generates `.github/workflows/*.yml` from them:

```
ci/cue/ci.cue            # the project's jobs
ci/cue/cue.mod/*.cue     # the CUE module and its dependencies
ci/cue/revision          # commit of pyrlyn/ci in use
ci/cue/gen.sh            # copy of templates/gen.sh
```

```cue
package ci

import (
	"github.com/pyrlyn/ci/pipeline"
	shared "github.com/pyrlyn/ci/steps"
)

pipeline.#Project

workflows: "ci-command": pipeline.#CommandWorkflow

workflows: ci: {
	name: "CI"
	on: {
		pull_request: types: pipeline.#PullRequestTypes
		workflow_dispatch: {}
	}
	permissions: contents: "read"
	concurrency: pipeline.#Concurrency
	jobs: (pipeline.#Jobs & {in: {
		test: {
			if:        pipeline.#NotDraft
			"runs-on": "ubuntu-latest"
			steps: [shared.#Checkout, shared.#MiseInstall, {run: "mise run test"}]
		}
		"manual-result": pipeline.#ManualResult & {needs: ["test"]}
	}}).out
}
```

```sh
bash ci/cue/gen.sh          # write .github/workflows/*.yml
bash ci/cue/gen.sh check    # fail when they differ from the CUE
bash ci/cue/gen.sh update   # take the newest pyrlyn/ci, then write them
```

The full setup is in [docs/Usage.md](docs/Usage.md). A release is not needed: `gen.sh` uses a checkout of this repository at `revision`. Once a version is published to GHCR, a project can depend on it instead, with `CUE_REGISTRY='github.com/pyrlyn=ghcr.io/pyrlyn,registry.cue.works'`. The first time a version is published, make the `github.com/pyrlyn/ci` package on GHCR public so CI can pull it without credentials.

## Releasing

1. Merge the change to `main` through a pull request.
2. Tag the merge commit: `git tag v0.1.1 <sha> && git push origin v0.1.1`.
3. The `Publish CUE module` workflow runs `cue mod publish` for the tag.

## Checking changes

```sh
mise run check   # vet the module and the workflows, fail if the generated YAML is stale
mise run gen     # regenerate .github/workflows/*.yml after editing workflows/
```

## Project websites

.github/workflows/website.yml is a reusable workflow for the static sites in website/. A project calls it from its own .github/workflows/website.yml and pins this repository by commit SHA, the same way the other reusable workflows are pinned. There is no release tag yet, so do not use @main.

The caller decides when the workflow runs. Use push to the default branch, pull_request, and workflow_dispatch, and limit push and pull_request to website/**, docs/**, README.md, and .github/workflows/website.yml. The generator reads the root README.md for the home-page summary, so a README change should rebuild the site.

The generator version is not chosen by the workflow. It comes from website/site.json, which must name an exact tag of pyrlyn/site-generator, currently v1.0.0.

On a pull request the workflow builds the site and checks generated pages and local links. It does not deploy GitHub Pages. If the pull request comes from the same repository and the organization secrets CLOUDFLARE_API_TOKEN and CLOUDFLARE_ACCOUNT_ID are available, it uploads website/dist to the shared Cloudflare Pages project pyrlyn-previews with branch <repo>-pr-<number> and comments the preview URL on the pull request. Fork pull requests skip that upload. If the secrets are missing, the preview step is skipped and the build check still runs.

On a push to the default branch, or on workflow_dispatch, the workflow deploys the built site to GitHub Pages. That deploy happens only after the change is on the default branch. Cloudflare Pages is only for pull request previews.

The caller must pass secrets: inherit and grant contents: read, pages: write, id-token: write, and pull-requests: write.

## GitHub Pages deployment reliability

The separate reusable `website.yml` workflow uses a different artifact name on
each run attempt and checks that the exact uploaded artifact is visible in the
current run before deploying. Callers updating to this revision must grant
`actions: read` in the caller's website job, in addition to its existing
permissions; the reusable workflow cannot increase the caller's permissions.
The eight bounded read checks fail closed on wrong identity, duplicate result or
permanent API error. A short grace period after visibility allows the Pages
deployment service to catch up; it cannot guarantee cross-service propagation.
Do not blindly retry the whole deployment on a failure.

## Opt-in public PR previews

The [website preview workflow](docs/website-preview.md) builds exact public
same-repository PR heads only when website inputs change. A separate OIDC
broker owns a temporary Pages project and stable custom hostname per PR,
refreshes its checked static assets on updates, and removes only that project's
verified DNS/domain/project on close or merge. Persistent Cloudflare tokens
never reach GitHub callers. Existing production website workflows are unchanged.
