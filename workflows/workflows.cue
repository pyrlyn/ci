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
		// No `synchronize`: later pushes do not start CI. Comment `/ci` to run it again.
		pull_request: types: ["opened", "reopened", "ready_for_review"]
		workflow_dispatch: {}
	}
	permissions: contents: "read"
	jobs: sonar: {
		if:                "${{ github.event_name != 'pull_request' || (github.event.pull_request.head.repo.full_name == github.repository && github.actor != 'dependabot[bot]' && github.event.pull_request.user.login != 'dependabot[bot]') }}"
		needs:             ["check"]
		"runs-on":         "ubuntu-latest"
		"timeout-minutes": 15
		steps: [
			{uses: "actions/checkout@3d3c42e5aac5ba805825da76410c181273ba90b1", with: {"persist-credentials": false, "fetch-depth": 0}},
			{uses: "SonarSource/sonarqube-scan-action@df8fcbf68e4d0aa897a60b23717c13dec6bfe079", env: SONAR_TOKEN: "${{ secrets.SONAR_TOKEN }}"},
		]
	}
	jobs: check: {
		name:      "Vet CUE and check generated YAML"
		if:        "github.event_name != 'pull_request' || !github.event.pull_request.draft"
		"runs-on": "ubuntu-latest"
		steps: [
			for s in _setUp {s},
			{name: "Vet and check", run: "mise run check"},
		]
	}
	jobs: "manual-result": {
		name: "manual result"
		needs: ["check"]
		if: "always() && github.event_name == 'workflow_dispatch'"
		permissions: statuses: "write"
		uses: "./.github/workflows/ci-report.yml"
		with: needs: "${{ toJSON(needs) }}"
	}
}

// Starts the CI workflow above when someone comments `/ci`, `run ci` or `запусти ci` on a pull request.
workflows: "ci-comment": githubactions.#Workflow & {
	name: "CI command"
	on: issue_comment: types: ["created"]
	permissions: {}
	jobs: command: {
		permissions: {
			actions:         "write"
			contents:        "read"
			"pull-requests": "write"
			statuses:        "write"
		}
		uses: "./.github/workflows/ci-command.yml"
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
