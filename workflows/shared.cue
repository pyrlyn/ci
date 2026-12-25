package workflows

import "cue.dev/x/githubactions"

// Reusable workflows that other repositories call by commit SHA:
//
//   ci-command  starts CI for the last commit of a pull request when someone with write
//               access comments `/ci`, `run ci` or `запусти ci` on it.
//   ci-report   copies the result of a manually started run to that commit.
//
// GitHub starts issue_comment workflows from the default branch, so ci-command never checks
// out or runs code from the pull request: it only reads the pull request through the API and
// dispatches the CI workflow on the branch. A dispatched run belongs to the branch head, but
// GitHub does not count its checks on the pull request, so ci-report writes commit statuses.

_runnerInput: {
	description: "Runner label for this small job"
	type:        "string"
	default:     "ubuntu-latest"
}

workflows: "ci-command": githubactions.#Workflow & {
	name: "CI command (reusable)"
	on: workflow_call: inputs: {
		workflows: {
			description: "CI workflow files to start, separated by spaces"
			type:        "string"
			default:     "ci.yml"
		}
		runner: _runnerInput
	}
	permissions: {}
	jobs: start: {
		name: "start CI"
		// A cheap filter, so that ordinary comments do not take a runner. The script checks the
		// exact text and the author's access.
		if: """
			github.event_name == 'issue_comment' && github.event.issue.pull_request && github.event.issue.state == 'open' && github.event.comment.user.type != 'Bot' && (contains(github.event.comment.body, '/ci') || contains(github.event.comment.body, 'run ci') || contains(github.event.comment.body, 'запусти ci') || contains(github.event.comment.body, 'Запусти ci'))
			"""
		"runs-on":         "${{ inputs.runner }}"
		"timeout-minutes": 5
		permissions: {
			actions:         "write" // start the CI workflow
			contents:        "read"
			"pull-requests": "write" // read the pull request, react to the comment
			statuses:        "write" // show the pending run on the pull request
		}
		steps: [{
			name:  "Start CI for the last commit"
			shell: "bash"
			env: {
				GH_TOKEN:   "${{ github.token }}"
				REPO:       "${{ github.repository }}"
				SERVER:     "${{ github.server_url }}"
				PR:         "${{ github.event.issue.number }}"
				COMMENT_ID: "${{ github.event.comment.id }}"
				COMMENTER:  "${{ github.event.comment.user.login }}"
				BODY:       "${{ github.event.comment.body }}"
				WORKFLOWS:  "${{ inputs.workflows }}"
			}
			run: #"""
				set -euo pipefail
				react() {
				  gh api --silent -X POST "repos/$REPO/issues/comments/$COMMENT_ID/reactions" -f content="$1" || true
				}
				status() { # workflow file, state, description
				  gh api --silent -X POST "repos/$REPO/statuses/$sha" -f context="run ci / $1" \
				    -f state="$2" -f description="$3" -f target_url="$SERVER/$REPO/actions/workflows/$1"
				}

				# The command has to be a line of its own.
				found=false
				while IFS= read -r line; do
				  if [[ "${line,,}" =~ ^[[:space:]]*(/ci|run[[:space:]]ci|запусти[[:space:]]ci)[[:space:].!]*$ ]]; then
				    found=true
				  fi
				done <<<"${BODY//$'\r'/}"
				if [ "$found" != true ]; then
				  echo "No CI command in this comment."
				  exit 0
				fi

				# Ask for the access the author has now; the event only knows a rough association.
				permission=$(gh api "repos/$REPO/collaborators/$COMMENTER/permission" --jq .permission || echo none)
				case "$permission" in
				  admin | write) ;;
				  *)
				    react "-1"
				    echo "::notice::Only people with write access can start CI."
				    exit 0
				    ;;
				esac

				pull=$(gh api "repos/$REPO/pulls/$PR")
				sha=$(jq -r .head.sha <<<"$pull")
				branch=$(jq -r .head.ref <<<"$pull")
				read -ra files <<<"$WORKFLOWS"

				# A dispatched run may read secrets, so it never starts for code from a fork.
				if [ "$(jq -r '.head.repo.full_name // ""' <<<"$pull")" != "$REPO" ]; then
				  react confused
				  for file in "${files[@]}"; do
				    status "$file" error "Pull request from a fork: close and reopen it to run CI on the last commit"
				  done
				  exit 0
				fi

				failed=false
				for file in "${files[@]}"; do
				  # Pending goes first, so that it can never overwrite the result of a quick run.
				  status "$file" pending "Started by a comment"
				  if ! gh api --silent -X POST "repos/$REPO/actions/workflows/$file/dispatches" -f ref="$branch"; then
				    status "$file" error "Could not start: merge the default branch into this branch, then try again"
				    failed=true
				  fi
				done
				if [ "$failed" = true ]; then
				  react confused
				  exit 1
				fi
				react rocket
				"""#
		}]
	}
}

workflows: "ci-report": githubactions.#Workflow & {
	name: "CI report (reusable)"
	on: workflow_call: inputs: {
		needs: {
			description: "toJSON(needs) of the calling job; list every CI job in its needs"
			type:        "string"
			required:    true
		}
		required: {
			description: "Required checks to report too, one `check name=job id` per line"
			type:        "string"
			default:     ""
		}
		runner: _runnerInput
	}
	permissions: {}
	jobs: report: {
		name: "report"
		// always(): a failed or cancelled run has to be reported too. Runs on the default branch
		// need no copy: their checks count there.
		if:                "always() && github.event_name == 'workflow_dispatch' && github.ref_name != github.event.repository.default_branch"
		"runs-on":         "${{ inputs.runner }}"
		"timeout-minutes": 5
		permissions: statuses: "write"
		steps: [{
			name:  "Copy the result to the commit"
			shell: "bash"
			env: {
				GH_TOKEN:     "${{ github.token }}"
				REPO:         "${{ github.repository }}"
				SHA:          "${{ github.sha }}"
				RUN_URL:      "${{ github.server_url }}/${{ github.repository }}/actions/runs/${{ github.run_id }}"
				WORKFLOW_REF: "${{ github.workflow_ref }}"
				NEEDS:        "${{ inputs.needs }}"
				REQUIRED:     "${{ inputs.required }}"
			}
			run: #"""
				set -euo pipefail
				status() { # context, state, description
				  gh api --silent -X POST "repos/$REPO/statuses/$SHA" -f context="$1" \
				    -f state="$2" -f description="$3" -f target_url="$RUN_URL"
				}

				# Only known successful or intentionally skipped jobs are acceptable.
				# Require at least one successful job, and fail closed on missing or unknown results.
				overall=failure
				description="Invalid or empty job results"
				valid=false
				if jq -es 'length == 1 and (.[0] | type == "object" and length > 0 and all(to_entries[]; (.key | length > 0) and (.value | type == "object" and (.result | type == "string"))))' <<<"$NEEDS" >/dev/null 2>&1; then
				  valid=true
				  bad=$(jq -r '[to_entries[] | select(.value.result != "success" and .value.result != "skipped") | .key] | join(", ")' <<<"$NEEDS")
				  if [ -n "$bad" ]; then
				    description="Unsuccessful jobs: ${bad:0:100}"
				  elif jq -e 'any(.[]; .result == "success")' <<<"$NEEDS" >/dev/null; then
				    overall=success
				    description="All executed jobs passed"
				  else
				    description="No jobs passed"
				  fi
				fi

				file=${WORKFLOW_REF%%@*}
				file=${file##*/}
				status "run ci / $file" "$overall" "$description"

				while IFS= read -r line; do
				  [ -n "$line" ] || continue
				  check=${line%=*}
				  job=${line##*=}
				  result=missing
				  if [ "$valid" = true ]; then
				    result=$(jq -r --arg job "$job" '.[$job].result // "missing"' <<<"$NEEDS")
				  fi
				  state=failure
				  if [ "$result" = success ] || { [ "$result" = skipped ] && [ "$overall" = success ]; }; then
				    state=success
				  fi
				  status "$check" "$state" "Manual run, job $job: $result"
				done <<<"$REQUIRED"
				"""#
		}]
	}
}
