---
title: Usage
tags:
  - ci
  - guide
---

# Usage

How a project describes its CI with the shared packages.

## Set up a project

Create `ci/cue` with four parts:

1. `gen.sh`: a copy of [`templates/gen.sh`](../templates/gen.sh).
2. `revision`: one line, the full SHA of the commit of `pyrlyn/ci` to use.
3. `cue.mod/module.cue` and `cue.mod/local-module.cue`:

    ```cue
    // module.cue
    module: "github.com/pyrlyn/<repository>/ci@v0"
    language: version: "v0.18.0"
    deps: {
    	"cue.dev/x/githubactions@v0": {
    		v:       "v0.12.0"
    		default: true
    	}
    	"github.com/pyrlyn/ci@v0": v: "v0.1.0"
    }
    ```

    ```cue
    // local-module.cue: gen.sh checks pyrlyn/ci out into .deps at `revision`.
    deps: {
    	"cue.dev/x/githubactions@v0": {}
    	"github.com/pyrlyn/ci@v0": replaceWith: "./.deps/pyrlyn-ci"
    }
    ```

4. One or more `.cue` files with `package ci`. The [README](../README.md#using-it-from-a-project)
   has a complete example.

Add `ci/cue/.deps/` to `.gitignore`. If the project uses Renovate, add
`"local>pyrlyn/ci:renovate-cue"` to `extends`, so that it leaves the generated YAML alone.

## Generate the YAML

```sh
bash ci/cue/gen.sh          # write .github/workflows/*.yml
bash ci/cue/gen.sh check    # fail when they differ from the CUE; writes nothing
bash ci/cue/gen.sh update   # take the newest pyrlyn/ci, then write them
```

It needs `git`, `python3` and either the `cue` version pinned in this repository or mise. In CI the
job `pipeline.#Generated` runs the check.

## Change a rule for every project

1. Change it here, in `pipeline/` or `steps/`, through a pull request.
2. In each project run `bash ci/cue/gen.sh update` and commit `revision` with the YAML.

A project keeps its behaviour until step 2, so a change here cannot break it by surprise.

## Write the workflows

The package embeds `pipeline.#Project`. Every field of `workflows` becomes
`.github/workflows/<name>.yml`, and `pins` holds the actions that only this project uses. All
definitions are listed in [[Modules#pipeline]] and [[Modules#steps]].

A fragment is a CUE definition, so a project narrows it by unification:

```cue
shared.#MiseInstall & {with: cache: false}
pipeline.#Concurrency & {#push: "sha"}
pipeline.#ManualResult & {needs: ["lint", "linux"]}
```

For an action that has no fragment, use its pin: `uses: shared.#Actions.uploadArtifact.ref`.

> [!warning]
> Import the steps package under another name, as in `shared "github.com/pyrlyn/ci/steps"`. Inside
> a job the field `steps` hides an import of the same name, and CUE reports the import as unused.

## Private repositories

Set `#private: true` on `pipeline.#Jobs` and `pipeline.#CommandWorkflow`. CI is then skipped, not
failed, while GitHub refuses to start runners. See [[Architecture#Billing skip]] for what a skipped
run looks like and why the option must stay off where checks are required.

## Using a published release

Releases of this module are published to GHCR. A project can then drop `revision` and
`local-module.cue` and resolve the module from the registry:

```sh
export CUE_REGISTRY='github.com/pyrlyn=ghcr.io/pyrlyn,registry.cue.works'
```

> [!note]
> This repository has no version tag yet, so nothing has been published from it.

## Project websites

See the project websites section in the repository README. Call .github/workflows/website.yml by commit SHA, and pin the generator in website/site.json.
