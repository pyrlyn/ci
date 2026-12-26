// Package pipeline holds the parts of a GitHub Actions workflow that every pyrlyn repository
// shares: when CI starts, how runs replace each other, how a failed job stops the rest, how a
// manual run reports its result, and how a private repository skips CI while GitHub refuses to
// start runners. A repository describes its own jobs and takes the rest from here, so a change
// to a rule is one edit in this package.
package pipeline

import (
	"strings"

	"cue.dev/x/githubactions"
	shared "github.com/pyrlyn/ci/steps"
)

// #Project is the shape of a repository's ci/cue package; embed it at the top of the file.
// scripts/generate-project.sh writes one .github/workflows/<name>.yml per field of workflows.
#Project: {
	// Action pins that only this repository uses. The shared ones are #Actions of package steps.
	pins: [string]: shared.#Pin

	workflows: [string]: githubactions.#Workflow
}

// #Revision is the commit of pyrlyn/ci whose reusable workflows and stop-run action are called.
// It is a commit of main, because a workflow file cannot name the commit that contains it.
#Revision: "6ef9d2e4bb1b1e1bcd3b33fad962d0de7e29d106"

#Uses: {
	command: "pyrlyn/ci/.github/workflows/ci-command.yml@\(#Revision)"
	report:  "pyrlyn/ci/.github/workflows/ci-report.yml@\(#Revision)"
	stopRun: "pyrlyn/ci/.github/actions/stop-run@\(#Revision)"
}

// A pull request starts CI once: when it is opened or marked ready for review. There is no
// `synchronize`, so later pushes start nothing; a comment does (#CommandWorkflow).
#PullRequestTypes: ["opened", "reopened", "ready_for_review"]

// #NotDraft is the condition of the first jobs: drafts skip CI until they are marked ready.
#NotDraft: "github.event_name != 'pull_request' || !github.event.pull_request.draft"

// #Concurrency puts a pull request and the manual runs of its branch into one group, so a new
// run replaces the old one. #push says what a push does:
//   "none"  the same as a manual run of that branch
//   "ref"   its own group per branch or tag
//   "sha"   its own group per commit, so no commit of main loses its run
#Concurrency: {
	#prefix: string | *"ci"
	#push:   *"none" | "ref" | "sha"

	_branch: "github.event.pull_request.head.label || format('{0}:{1}', github.repository_owner, github.ref_name)"
	_key: {
		none: _branch
		ref:  "github.event_name == 'push' && github.ref || \(_branch)"
		sha:  "github.event_name == 'push' && github.sha || \(_branch)"
	}
	group: "\(#prefix)-${{ \(_key[#push]) }}"

	"cancel-in-progress": bool | string | *true
}

// #StopRun is the last step of a job that has others beside it: a failure cancels the whole run.
// The job needs #StopPermissions.
#StopRun: {
	name?: string
	if:    "failure()"
	uses:  #Uses.stopRun
}

#StopPermissions: {
	contents: "read"
	actions:  "write"
}

// #ManualResult is the last job of a CI workflow. GitHub does not count a manual run on the pull
// request, so this copies its result to the commit. needs has to list every other job.
#ManualResult: {
	name:  string | *"manual result"
	needs: [string, ...string]
	if:    string | *"always() && github.event_name == 'workflow_dispatch'"
	permissions: statuses: "write"
	uses: #Uses.report
	with: {
		needs: "${{ toJSON(needs) }}"
		// Required checks to report too, one `check name=job id` per line.
		required?: string
		runner?:   string
	}
}

// #CommandWorkflow is the whole ci-command.yml: a comment `/ci`, `run ci` or `запусти ci` on a
// pull request runs CI for its last commit. GitHub starts it from the default branch.
#CommandWorkflow: {
	#private: bool | *false

	// CI workflow files to start, separated by spaces. ci.yml when not set.
	#workflows?: string

	name: "CI command"
	on: issue_comment: types: ["created"]
	permissions: {}
	// One group per comment, so that a later comment never drops the command.
	concurrency: {
		group:                "ci-command-${{ github.event.comment.id }}"
		"cancel-in-progress": true
	}

	let private = #private
	_jobs: #Jobs & {
		#private:  private
		#runnerIf: "github.event.issue.pull_request && github.event.issue.state == 'open' && github.event.comment.user.type != 'Bot' && (contains(github.event.comment.body, '/ci') || contains(github.event.comment.body, 'run ci') || contains(github.event.comment.body, 'запусти ci') || contains(github.event.comment.body, 'Запусти ci'))"
		in: command: {
			permissions: {
				actions:         "write"
				contents:        "read"
				"pull-requests": "write"
				statuses:        "write"
			}
			uses: #Uses.command
			if #workflows != _|_ {with: workflows: #workflows}
		}
	}
	jobs: _jobs.out
}

// #Generated is the job that fails when a workflow file differs from the repository's CUE. It
// belongs to the first stage, with the linters. Set #stopRun when other jobs run beside it.
#Generated: {
	#stopRun: bool | *false

	name:              string | *"Workflows match their CUE source"
	if:                string | *#NotDraft
	"runs-on":         string | *"ubuntu-latest"
	"timeout-minutes": int | *5
	if #stopRun {permissions: #StopPermissions}

	// The job needs only cue. Without this a repository's `min_version` above the shared mise
	// version would stop it.
	env: MISE_NO_CONFIG: "1"
	steps: [
		shared.#Checkout & {with: "persist-credentials": false},
		shared.#MiseInstall & {with: install: false},
		{name: "Check the generated workflows", run: "bash ci/cue/gen.sh check"},
		if #stopRun {#StopRun},
	]
}

// #Jobs is the job map of a workflow. In a public repository `out` is `in` as it stands.
//
// In a private one (#private: true) CI is skipped while GitHub refuses to start runners, which it
// does when a payment failed or the spending limit is reached. A refused job never runs a step
// and counts as failed, so no step can catch it from the inside. The `runner` job finds out
// instead: every other job needs it and runs only if its step really ran. When GitHub refuses
// it, that job alone is red, all others are skipped, and the run does not fail. The job's name says
// why nothing ran, so a skipped run does not read as a tested one.
//
// Never set it in a repository with required checks: GitHub counts a skipped check as passed, so
// untested code could be merged. Public repositories do not need it, standard runners are free there.
#Jobs: {
	#private: bool | *false

	// Condition of the runner job, so that it does not take a runner for a draft or for nothing.
	#runnerIf: string | *#NotDraft

	// Label of the runner job. ubuntu-slim is the cheapest hosted runner.
	#runner: string | *"ubuntu-slim"

	in: [!="runner"]: {
		if?:    !~"\\$\\{\\{" // a bare expression, so that it can be combined
		needs?: string | [...string]
		...
	}

	out: {
		if !#private {in}
		if #private {
			runner: {
				name:                "GitHub gave a runner (red: CI did not run)"
				if:                  #runnerIf
				"runs-on":           #runner
				"timeout-minutes":   5
				"continue-on-error": true
				permissions:         {}
				// Not needs.runner.result: with continue-on-error it reads `success` for a refused job too.
				outputs: started: "${{ steps.started.outputs.started }}"
				steps: [{
					id:  "started"
					run: "echo started=true >> \"$GITHUB_OUTPUT\""
				}]
			}
			for name, job in in {
				(name): {
					for key, value in job if key != "needs" && key != "if" {(key): value}
					needs: ["runner", for need in _needs[name] {need}]
					if:    strings.Join(["needs.runner.outputs.started == 'true'", for c in [job.if] if job.if != _|_ {"(\(c))"}], " && ")
				}
			}
		}
	}
	_needs: {
		for name, job in in {
			(name): [
				if job.needs == _|_ {[]},
				if (job.needs & string) != _|_ {[job.needs]},
				job.needs,
			][0]
		}
	}
}
