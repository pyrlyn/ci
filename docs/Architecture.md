---
title: Architecture
tags:
  - ci
  - architecture
---

# Architecture

The repository has five parts: a published CUE module with shared step fragments and
pipeline rules, a second CUE module with this repository's own workflows and the reusable ones,
generators that turn workflows into YAML, the generated YAML itself, and a composite action.

```mermaid
flowchart TD
    Steps["steps/ (package steps)<br/>module github.com/pyrlyn/ci@v0"]
    Pipeline["pipeline/ (package pipeline)<br/>same module"]
    ProjectGen["scripts/generate-project.sh"]
    Workflows["workflows/ (package workflows)<br/>module github.com/pyrlyn/ci/workflows@v0"]
    Schema["cue.dev/x/githubactions"]
    Gen["scripts/cue-gen.sh"]
    Annotate["scripts/annotate-action-pins.py"]
    Yaml[".github/workflows/*.yml"]
    Action[".github/actions/stop-run"]
    Registry["GHCR: github.com/pyrlyn/ci"]
    Projects["Project CUE modules"]

    Steps -->|local replace| Workflows
    Steps --> Pipeline
    Schema --> Pipeline
    Pipeline --> Workflows
    Pipeline -->|"checkout at `revision`"| Projects
    Projects -->|"ci/cue/gen.sh"| ProjectGen
    Schema --> Workflows
    Workflows -->|cue export| Gen
    Steps -->|"#Actions as JSON"| Gen
    Gen --> Annotate
    Annotate --> Yaml
    Steps -->|"tag vX.Y.Z: cue mod publish"| Registry
    Registry --> Projects
    Yaml -->|"reusable ci-command, ci-report (by commit SHA)"| Projects
    Action -->|"by commit SHA"| Projects
```

## Two CUE modules

| Module | Root | Published |
| --- | --- | --- |
| `github.com/pyrlyn/ci@v0` | repository root (`cue.mod/module.cue`) | Yes, from Git tags. |
| `github.com/pyrlyn/ci/workflows@v0` | `workflows/` (`workflows/cue.mod/module.cue`) | No. |

The root module declares `source: kind: "git"`, so `cue mod publish` takes the files committed
to Git at the tag.

The root module depends on `cue.dev/x/githubactions@v0` `v0.12.0`: `pipeline.#Project` checks every
workflow of a project against its `#Workflow` schema.

The `workflows` module depends on `cue.dev/x/githubactions@v0` `v0.12.0` and on
`github.com/pyrlyn/ci@v0`. `workflows/cue.mod/local-module.cue` replaces the second dependency
with `..`, the working tree. A change to a shared fragment is therefore checked by this
repository's own workflows in the same pull request, before any release.

## Action pins

`steps/actions.cue` defines `#Pin` (`repo`, `sha`, `tag` and the derived `ref`, which is
`<repo>@<sha>`) and the `#Actions` map with one pin per shared action. Step fragments set `uses`
to a pin's `ref`.

The tag is kept out of the `uses` string on purpose. A comment inside the CUE string would be
quoted by `cue export --out yaml`, and GitHub Actions would then read it as part of the ref. The
generator adds the comment after export instead, which gives lines of the form
`uses: <repo>@<sha> # <tag>`.

Bumping an action is one edit in `steps/actions.cue`. A project takes it with
`bash ci/cue/gen.sh update`. In this repository Renovate makes the edit (`renovate.json`); projects
extend the preset `renovate-cue.json`, which stops Renovate from editing their generated YAML.

## Generation

`scripts/cue-gen.sh` refuses an argument other than `gen` or `check` before it writes anything.
Then it does the following, in order:

1. `cue vet -c ./...` in the repository root.
2. `cue vet -c .` in `workflows/`.
3. Exports `#Actions` from `./steps` as JSON into the temporary file
   `scripts/.annotate-pins.json`, which is removed when the script exits.
4. For each workflow named in its loop: writes the two-line "generated, do not edit" header,
   appends the YAML that `cue export` gives for `workflows["<name>"]`, and runs
   `scripts/annotate-action-pins.py` on the result.
5. In `check` mode, runs `git diff --exit-code -- .github/workflows` and fails when the
   regenerated YAML differs from the committed files.

The workflow names are listed in the script. A new workflow in `workflows/` is generated only
after its name is added to that loop.

`scripts/generate-project.sh` does the same for a project, see [[Usage#Generate the YAML]]. It
builds the YAML in a temporary directory, so `check` changes nothing, and takes the workflow names
from the project's `workflows` field.

## Billing skip

When a payment failed or the spending limit is reached, GitHub starts no jobs in private
repositories. Such a job ends as failed with no steps and an annotation that names the billing
settings. A step or a composite action cannot catch that, because none runs.

`pipeline.#Jobs` with `#private: true` therefore adds the job `runner` with
`continue-on-error: true` and one step that sets the output `started`. All other jobs need it and
have `needs.runner.outputs.started == 'true'` in front of their own condition.

| | `runner` | Other jobs | Run |
| --- | --- | --- | --- |
| GitHub gives a runner | success | run | their result |
| GitHub refuses | failure | skipped | success |

Observed on a private repository with refused runners. Three details matter:

- The condition uses the output. `needs.runner.result` reads `success` for a refused job, because
  `continue-on-error` changes it.
- The own condition of a job is put in parentheses, so an `||` in it cannot start the job. Jobs
  with `always()`, such as the manual result, are skipped too.
- The run is not failed, but it is not a pass either: the red `runner` check and the skipped ones
  show on the commit, and the name of the red one says that CI did not run.

GitHub counts a skipped check as passed when a ruleset requires it. That is why the option is off
by default and must stay off in a repository with required checks.

After the payment works, run CI again with a `/ci` comment or "Re-run all jobs".

## Shared pull request CI

Besides the CUE fragments, other repositories use two reusable workflows and one action from
here, pinned by commit SHA:

- `ci-command.yml` is called from a repository's `issue_comment` workflow. When someone with
  write access comments `/ci`, `run ci` or `запусти ci`, it dispatches the CI workflow on the pull
  request's branch. It reads the pull request only through the API and never checks out or runs
  its code, because GitHub starts comment workflows with the rights of the default branch.
- `ci-report.yml` is the last job of a CI workflow. GitHub does not count dispatched runs on a
  pull request, so it copies the result to the commit as a status.
- The `stop-run` action cancels the run from a failed job, so jobs beside it stop too.

The order of the stages and the callers a repository needs are described in the
[README](../README.md#pull-request-ci-order-and-the-run-ci-comment).

## Release path

Pushing a tag that matches `v*.*.*` starts the `Publish CUE module` workflow. It runs the same
check, logs in to `ghcr.io` with the job token, and runs `cue mod publish` for the tag with
`CUE_REGISTRY=github.com/pyrlyn=ghcr.io/pyrlyn`. Projects then resolve
`github.com/pyrlyn/ci@v0` from GHCR; see [[Usage#Using a published release]].

Details of each part are in [[Modules]].
