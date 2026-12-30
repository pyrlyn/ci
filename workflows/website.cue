package workflows

import "cue.dev/x/githubactions"

// Reusable website workflow. Other repositories call it by commit SHA:
//
//   uses: pyrlyn/ci/.github/workflows/website.yml@<sha>
//
// The caller owns the triggers and path filters. This workflow builds the
// project site with the pyrlyn/site-generator tag pinned in website/site.json.
// Pull requests only build, check, and, for pull requests from the same
// repository, publish a Cloudflare Pages preview. A push to the default branch
// or workflow_dispatch deploys GitHub Pages.
workflows: website: githubactions.#Workflow & {
	name: "Website (reusable)"
	on: workflow_call: {}
	permissions: {}
	jobs: website: {
		name:              "website"
		"runs-on":         "ubuntu-latest"
		"timeout-minutes": 15
		permissions: {
			contents:        "read"
			actions:         "read" // verify exact uploaded Pages artifact visibility
			pages:           "write"
			"id-token":      "write"
			"pull-requests": "write"
		}
		steps: [
			{
				name: "Check out the project"
				uses: "actions/checkout@3d3c42e5aac5ba805825da76410c181273ba90b1"
				with: {
					"persist-credentials": false
				}
			},
			{
				name:  "Read the pinned generator version"
				id:    "pin"
				shell: "bash"
				run: """
					set -euo pipefail
					version=$(node -e 'const p=require("./website/site.json"); process.stdout.write(String(p.version||""))')
					if [[ ! "$version" =~ ^v[0-9]+\\.[0-9]+\\.[0-9]+$ ]]; then
					  echo "website/site.json must pin an exact tag such as v1.0.0, got: $version" >&2
					  exit 1
					fi
					echo "version=$version" >> "$GITHUB_OUTPUT"
					echo "Generator pin: $version"
					"""
			},
			{
				name: "Check out pyrlyn/site-generator"
				uses: "actions/checkout@3d3c42e5aac5ba805825da76410c181273ba90b1"
				with: {
					repository:            "pyrlyn/site-generator"
					ref:                   "${{ steps.pin.outputs.version }}"
					path:                  ".site-generator"
					"persist-credentials": false
				}
			},
			{
				name: "Set up Node.js"
				uses: "actions/setup-node@8fccf151e3ba8038c300f83b40c8fd1e94f9c5ce"
				with: {
					"node-version": "22"
				}
			},
			{
				name:  "Build the site"
				shell: "bash"
				env: {
					PYRLYN_SITE_GENERATOR: "${{ github.workspace }}/.site-generator"
				}
				run: "node website/build.mjs"
			},
			{
				name:  "Check generated pages and local links"
				shell: "bash"
				run:   "node .site-generator/scripts/check-site.mjs website/dist"
			},
			{
				name: "Configure GitHub Pages"
				if:   "(github.event_name == 'push' && github.ref_name == github.event.repository.default_branch) || github.event_name == 'workflow_dispatch'"
				uses: "actions/configure-pages@45bfe0192ca1faeb007ade9deae92b16b8254a0d"
			},
			{
				name: "Upload GitHub Pages artifact"
				id:   "pages-artifact"
				if:   "(github.event_name == 'push' && github.ref_name == github.event.repository.default_branch) || github.event_name == 'workflow_dispatch'"
				uses: "actions/upload-pages-artifact@184611a949513b20f61dfa428290541c8711cfdf"
				with: {
					name: "github-pages-${{ github.run_attempt }}"
					path: "website/dist"
				}
			},
			{
				name:  "Wait for uploaded Pages artifact"
				if:    "(github.event_name == 'push' && github.ref_name == github.event.repository.default_branch) || github.event_name == 'workflow_dispatch'"
				shell: "bash"
				env: {
					GH_TOKEN:      "${{ github.token }}"
					ARTIFACT_ID:   "${{ steps.pages-artifact.outputs.artifact_id }}"
					ARTIFACT_NAME: "github-pages-${{ github.run_attempt }}"
				}
				run: #"""
					set -euo pipefail
					[[ "$ARTIFACT_ID" =~ ^[0-9]+$ && "$GITHUB_RUN_ID" =~ ^[0-9]+$ && "$GITHUB_RUN_ATTEMPT" =~ ^[0-9]+$ && "$ARTIFACT_NAME" == "github-pages-$GITHUB_RUN_ATTEMPT" ]] || {
					  echo "::error::Invalid Pages artifact identity"; exit 1;
					}
					[[ -n "$GH_TOKEN" && "$GITHUB_SHA" =~ ^[0-9a-f]{40}$ ]] || { echo "::error::Missing Pages readiness credentials or commit identity"; exit 1; }
					response=$(mktemp)
					trap 'rm -f "$response"' EXIT
					endpoint="$GITHUB_API_URL/repos/$GITHUB_REPOSITORY/actions/runs/$GITHUB_RUN_ID/artifacts?name=$ARTIFACT_NAME&per_page=100"
					for attempt in {1..8}; do
					  # Poll the supported REST API; never print the token or signed artifact URLs.
					  if status=$(printf 'Authorization: Bearer %s\n' "$GH_TOKEN" | curl --silent --show-error --max-time 8 --output "$response" --write-out '%{http_code}' --header @- --header 'Accept: application/vnd.github+json' "$endpoint"); then
					    case "$status" in
					      200)
					        if python3 - "$response" <<'PY'
					import json, os, sys
					with open(sys.argv[1]) as source:
					    data = json.load(source)
					artifacts = data["artifacts"]
					if data["total_count"] == 0 and not artifacts:
					    raise SystemExit(3)
					if len(artifacts) != 1 or data["total_count"] != 1:
					    print("::error::Expected exactly one Pages artifact for this attempt", file=sys.stderr)
					    raise SystemExit(1)
					artifact = artifacts[0]
					if (str(artifact.get("id")) != os.environ["ARTIFACT_ID"]
					    or artifact.get("name") != os.environ["ARTIFACT_NAME"]
					    or str(artifact.get("workflow_run", {}).get("id")) != os.environ["GITHUB_RUN_ID"]
					    or artifact.get("workflow_run", {}).get("head_sha") != os.environ["GITHUB_SHA"]
					    or artifact.get("expired") is not False or not artifact.get("size_in_bytes", 0) > 0):
					    print("::error::Pages artifact identity, run, expiry or size did not match", file=sys.stderr)
					    raise SystemExit(1)
					PY
					        then
					          echo "Pages artifact $ARTIFACT_ID is visible; allowing 10 seconds for deployment service propagation"
					          sleep 10
					          exit 0
					        else
					          [[ "$?" == 3 ]] || exit 1
					        fi
					        ;;
					      404|408|429|5??) ;;
					      *) echo "::error::Pages artifact readiness request failed (HTTP $status; requires actions: read)"; exit 1 ;;
					    esac
					  fi
					  if [[ "$attempt" != 8 ]]; then sleep 5; fi
					done
					echo "::error::Pages artifact $ARTIFACT_ID was not visible after 8 bounded checks"
					exit 1
					"""#
			},
			{
				name: "Deploy GitHub Pages"
				if:   "(github.event_name == 'push' && github.ref_name == github.event.repository.default_branch) || github.event_name == 'workflow_dispatch'"
				uses: "actions/deploy-pages@368f82528645a54fb793d4d04e342629a3f51346"
				with: artifact_name: "github-pages-${{ github.run_attempt }}"
			},
			{
				name:  "Publish Cloudflare Pages preview"
				if:    "github.event_name == 'pull_request' && github.event.pull_request.head.repo.full_name == github.repository"
				shell: "bash"
				env: {
					CLOUDFLARE_API_TOKEN:  "${{ secrets.CLOUDFLARE_API_TOKEN }}"
					CLOUDFLARE_ACCOUNT_ID: "${{ secrets.CLOUDFLARE_ACCOUNT_ID }}"
					PR_NUMBER:             "${{ github.event.pull_request.number }}"
					REPO_NAME:             "${{ github.event.repository.name }}"
					GH_TOKEN:              "${{ github.token }}"
				}
				run: """
					set -euo pipefail
					if [ -z "${CLOUDFLARE_API_TOKEN:-}" ] || [ -z "${CLOUDFLARE_ACCOUNT_ID:-}" ]; then
					  echo "::notice::Cloudflare preview skipped: CLOUDFLARE_API_TOKEN or CLOUDFLARE_ACCOUNT_ID is not available to this repository."
					  exit 0
					fi
					branch="${REPO_NAME}-pr-${PR_NUMBER}"
					npm install --no-audit --no-fund --ignore-scripts --prefix /tmp/wrangler wrangler@4.177.0
					/tmp/wrangler/node_modules/.bin/wrangler pages deploy website/dist --project-name=pyrlyn-previews --branch="$branch" | tee /tmp/wrangler-pages.log
					url=$(grep -Eo 'https://[a-zA-Z0-9.-]+\\.pages\\.dev' /tmp/wrangler-pages.log | tail -n 1 || true)
					if [ -z "$url" ]; then
					  echo "No pages.dev URL in wrangler output" >&2
					  exit 1
					fi
					body="Cloudflare Pages preview: $url"
					existing=$(gh api "repos/$GITHUB_REPOSITORY/issues/$PR_NUMBER/comments" --jq '.[] | select(.body | startswith("Cloudflare Pages preview:")) | .id' | head -n 1 || true)
					if [ -n "$existing" ]; then
					  gh api --silent -X PATCH "repos/$GITHUB_REPOSITORY/issues/comments/$existing" -f body="$body"
					else
					  gh api --silent -X POST "repos/$GITHUB_REPOSITORY/issues/$PR_NUMBER/comments" -f body="$body"
					fi
					"""
			},
		]
	}
}
