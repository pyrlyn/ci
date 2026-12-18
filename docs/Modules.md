---
title: Modules
tags:
  - ci
  - module
---

# Modules

## steps

Path: [`steps/`](../steps). CUE package `steps` in the module `github.com/pyrlyn/ci@v0`. This is
what projects import. It has no dependencies.

| Definition | File | Purpose |
| --- | --- | --- |
| `#Pin` | `steps/actions.cue` | An action pinned to a commit SHA: `repo`, `sha` (40 hex characters), `tag`, and `ref` = `<repo>@<sha>`. |
| `#Actions` | `steps/actions.cue` | The shared pins: `checkout`, `cache`, `mise`. |
| `#With` | `steps/actions.cue` | Inputs of a `uses:` step: string keys with string, number or bool values. |
| `#Checkout` | `steps/checkout.cue` | Checkout step. Optional `name` and `with` (for example `repository`, `ref`, `path`). |
| `#Cache` | `steps/cache.cue` | Cache step. `with.path` and `with.key` are required, `with."restore-keys"` is optional. |
| `#MiseActionRef` | `steps/mise.cue` | The `ref` of the `mise` pin. |
| `#DefaultMiseVersion` | `steps/mise.cue` | Default version of the mise binary, `2026.11.14`. |
| `#MiseInstall` | `steps/mise.cue` | Installs the tools pinned in the project's `mise.toml`. `with.version` defaults to `#DefaultMiseVersion`; `with.install` and `with.cache` are optional bools. |

Current pins in `#Actions`:

| Key | Action | Tag |
| --- | --- | --- |
| `checkout` | `actions/checkout` | `v7.0.1` |
| `cache` | `actions/cache` | `v6.1.0` |
| `mise` | `jdx/mise-action` | `v5.4.0` |

The commit SHAs are in [`steps/actions.cue`](../steps/actions.cue).

## workflows

Path: [`workflows/`](../workflows). CUE package `workflows` in its own module,
`github.com/pyrlyn/ci/workflows@v0`, which is not published. It depends on
`cue.dev/x/githubactions` for the `#Workflow` schema and on the `steps` package through a local
replace (see [[Architecture#Two CUE modules]]).

[`workflows/workflows.cue`](../workflows/workflows.cue) defines two workflows. Both start with
the same two steps, `steps.#Checkout` and `steps.#MiseInstall`.

| Field | Workflow | Triggers | Permissions | Job |
| --- | --- | --- | --- | --- |
| `workflows.ci` | `CI` | push to `main`, `pull_request`, `workflow_dispatch` | `contents: read` | `check`: `mise run check` |
| `workflows.publish` | `Publish CUE module` | push of a tag matching `v*.*.*` | `contents: read`, `packages: write` | `publish`: `mise run check`, log in to GHCR, `cue mod publish` |

## scripts

Path: [`scripts/`](../scripts).

- [`scripts/cue-gen.sh`](../scripts/cue-gen.sh): the generator. Takes `gen` (default) or
  `check`; any other argument prints the usage line and exits with status 2. The steps are listed
  in [[Architecture#Generation]]. It expects `cue`, `python3` and `git` on the path and is meant
  to be run through mise so that the pinned `cue` is used.
- [`scripts/annotate-action-pins.py`](../scripts/annotate-action-pins.py): rewrites one
  generated YAML file in place. Arguments: the pins JSON file and the workflow file. For every
  `uses: <repo>@<sha>` line whose SHA is in the pin map it appends ` # <tag>`; a quoted
  `'<repo>@<sha> # <tag>'` value is unquoted into a real comment; a line that already has a
  comment is left alone. It also puts the mise version back in double quotes on `version:`
  lines.

> [!warning]
> The version re-quoting in `annotate-action-pins.py` matches the literal `2026.11.14`. When
> `#DefaultMiseVersion` changes, that pattern has to change with it.

## Generated files

`.github/workflows/ci.yml` and `.github/workflows/publish.yml` are output. They carry a
"generated, do not edit" header; change `workflows/workflows.cue` and run `mise run gen`
instead. See [[Build]].
