---
title: Modules
tags:
  - ci
  - module
---

# Modules

## steps

Path: [`steps/`](../steps). CUE package `steps` in the module `github.com/pyrlyn/ci@v0`. This is
imported by projects and by `pipeline`. It imports nothing.

| Definition | File | Purpose |
| --- | --- | --- |
| `#Pin` | `steps/actions.cue` | An action pinned to a commit SHA: `repo`, `sha` (40 hex characters), `tag`, and `ref` = `<repo>@<sha>`. |
| `#Actions` | `steps/actions.cue` | The shared pins, by short name (`checkout`, `mise`, `uploadArtifact`, `setupGradle` and others). |
| `#With` | `steps/actions.cue` | Inputs of a `uses:` step: string keys with string, number or bool values. |
| `#Checkout` | `steps/checkout.cue` | Checkout step. Optional `name` and `with` (for example `repository`, `ref`, `path`). |
| `#Cache` | `steps/cache.cue` | Cache step. `with.path` and `with.key` are required, `with."restore-keys"` is optional. |
| `#MiseActionRef` | `steps/mise.cue` | The `ref` of the `mise` pin. |
| `#DefaultMiseVersion` | `steps/mise.cue` | Default version of the mise binary. |
| `#MiseInstall` | `steps/mise.cue` | Installs the tools pinned in the project's `mise.toml`. `with.version` defaults to `#DefaultMiseVersion`; `with.install` and `with.cache` are optional bools. |

An action that more than one repository uses belongs in `#Actions`; the commit SHAs and tags are in
[`steps/actions.cue`](../steps/actions.cue). An action of one repository goes into `pins` of that
repository.

## pipeline

Path: [`pipeline/`](../pipeline). CUE package `pipeline` in the same module.

| Definition | Purpose |
| --- | --- |
| `#Project` | Shape of a project's `ci/cue` package: `workflows` (checked against the schema) and `pins`. |
| `#Revision`, `#Uses` | The commit of this repository whose reusable workflows and action are called, and their full references. |
| `#PullRequestTypes` | Events that start CI on a pull request: opened, reopened, ready for review. |
| `#NotDraft` | Condition that skips drafts. |
| `#Concurrency` | One group for a pull request and the manual runs of its branch. `#push` picks what a push does. |
| `#StopRun`, `#StopPermissions` | Last step of a job that has others beside it, and the permissions it needs. |
| `#ManualResult` | Last job: copies the result of a manual run to the commit. |
| `#CommandWorkflow` | The whole `ci-command.yml`. |
| `#Generated` | First-stage job that fails when the YAML differs from the CUE. `#stopRun: true` adds the stop-run step. |
| `#Jobs` | Job map of a workflow; adds the [[Architecture#Billing skip]] with `#private: true`. |

## workflows

Path: [`workflows/`](../workflows). CUE package `workflows` in its own module,
`github.com/pyrlyn/ci/workflows@v0`, which is not published. It depends on
`cue.dev/x/githubactions` for the `#Workflow` schema and on the `steps` package through a local
replace (see [[Architecture#Two CUE modules]]).

[`workflows/workflows.cue`](../workflows/workflows.cue) defines the workflows that this repository
runs:

| Field | Workflow | Triggers | Jobs |
| --- | --- | --- | --- |
| `workflows.ci` | `CI` | push to `main`, pull request opened, reopened or ready for review, `workflow_dispatch` | `check`: `mise run check`; `manual-result`: reports a dispatched run |
| `workflows."ci-comment"` | `CI command` | `issue_comment` | `command`: calls `ci-command.yml` |
| `workflows.publish` | `Publish CUE module` | push of a tag matching `v*.*.*` | `publish`: `mise run check`, log in to GHCR, `cue mod publish` |

`check` and `publish` start with the same two steps, `steps.#Checkout` and `steps.#MiseInstall`.

[`workflows/shared.cue`](../workflows/shared.cue) defines the reusable workflows that other
repositories call (see [[Architecture#Shared pull request CI]]):

| Field | Inputs | Purpose |
| --- | --- | --- |
| `workflows."ci-command"` | `workflows`, `runner` | Starts the named CI workflows for the last commit of a pull request after a comment. |
| `workflows."ci-report"` | `needs`, `required`, `runner` | Copies the result of a dispatched run to the commit. |

## stop-run

Path: [`.github/actions/stop-run`](../.github/actions/stop-run). A composite action, written by
hand, that cancels the workflow run. It is the last step of a job, with `if: failure()`, and the
job needs `actions: write`. With a read-only token, as on a pull request from a fork, it only
warns.

## scripts

Path: [`scripts/`](../scripts).

- [`scripts/cue-gen.sh`](../scripts/cue-gen.sh): the generator. Takes `gen` (default) or
  `check`; any other argument prints the usage line and exits with status 2. The steps are listed
  in [[Architecture#Generation]]. It expects `cue`, `python3` and `git` on the path and is meant
  to be run through mise so that the pinned `cue` is used.
- [`scripts/generate-project.sh`](../scripts/generate-project.sh): the generator for projects,
  started by their `ci/cue/gen.sh` ([`templates/gen.sh`](../templates/gen.sh)). Arguments: `gen` or
  `check`, and the project's `ci/cue` directory. It uses the `cue` version pinned here and installs
  it with mise when another one is on the path.
- [`scripts/annotate-action-pins.py`](../scripts/annotate-action-pins.py): rewrites one
  generated YAML file in place. Arguments: the pins JSON file and the workflow file. For every
  `uses: <repo>@<sha>` line whose SHA is in the pin map it appends ` # <tag>`; a quoted
  `'<repo>@<sha> # <tag>'` value is unquoted into a real comment; a line that already has a
  comment is left alone. It also puts any unquoted dotted version on a `version:` line in double
  quotes. Lines inside block scalars, such as `run: |` scripts, are never changed.
- [`scripts/test_annotate_action_pins.py`](../scripts/test_annotate_action_pins.py): its unit
  tests, and [`scripts/test_cue_gen.py`](../scripts/test_cue_gen.py), the test of the generator's
  argument check, and [`scripts/test_generate_project.py`](../scripts/test_generate_project.py), which
  generates a small project and checks the `pipeline` package; see [[Build#Tasks]].

## Generated files

Every file in [`.github/workflows/`](../.github/workflows) is output. They carry a "generated, do
not edit" header; change the CUE in `workflows/` and run `mise run gen` instead. See [[Build]].

## Maven signature verification helper

The source-pinned, credential-free OpenPGP boundary lives in
[[maven-signature-verifier]]. Product repositories retain their own Maven
coordinates, release orchestration, stage/download and consumer receipts.
