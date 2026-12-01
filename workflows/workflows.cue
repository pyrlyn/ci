// Workflows of pyrlyn/ci itself. .github/workflows/*.yml is generated from this package
// with `mise run gen`; never edit the YAML by hand. The `check` job fails when it is out of date.
package workflows

import (
	"cue.dev/x/githubactions"
	"github.com/pyrlyn/ci/steps"
)

_setUp: [steps.#Checkout, steps.#MiseInstall]

workflows: ci: githubactions.#Workflow & {
	name: "CI"
	on: {
		push: branches: ["main"]
		pull_request:      {}
		workflow_dispatch: {}
	}
	permissions: contents: "read"
	jobs: check: {
		name:      "Vet CUE and check generated YAML"
		"runs-on": "ubuntu-latest"
		steps: [
			for s in _setUp {s},
			{name: "Vet and check", run: "mise run check"},
		]
	}
}

// Publishes the module to GHCR as github.com/pyrlyn/ci@<tag> when a vX.Y.Z tag is pushed.
// Consumers resolve it with CUE_REGISTRY=github.com/pyrlyn=ghcr.io/pyrlyn,registry.cue.works.
workflows: publish: githubactions.#Workflow & {
	name: "Publish CUE module"
	on: push: tags: ["v*.*.*"]
	permissions: {
		contents: "read"
		packages: "write"
	}
	jobs: publish: {
		name:      "cue mod publish"
		"runs-on": "ubuntu-latest"
		steps: [
			for s in _setUp {s},
			{name: "Vet", run: "mise run check"},
			{
				name: "Log in to GHCR"
				env: TOKEN: "${{ secrets.GITHUB_TOKEN }}"
				run: "echo \"$TOKEN\" | docker login ghcr.io -u \"$GITHUB_ACTOR\" --password-stdin"
			},
			{
				name: "Publish"
				env: CUE_REGISTRY: "github.com/pyrlyn=ghcr.io/pyrlyn"
				run: "mise exec -- cue mod publish \"$GITHUB_REF_NAME\""
			},
		]
	}
}
