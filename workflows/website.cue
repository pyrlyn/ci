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
		name: "website"
		"runs-on": "ubuntu-latest"
		"timeout-minutes": 15
		permissions: {
			contents:        "read"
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
				name: "Read the pinned generator version"
				id:   "pin"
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
					repository: "pyrlyn/site-generator"
					ref:        "${{ steps.pin.outputs.version }}"
					path:       ".site-generator"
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
				name: "Build the site"
				shell: "bash"
				env: {
					PYRLYN_SITE_GENERATOR: "${{ github.workspace }}/.site-generator"
				}
				run: "node website/build.mjs"
			},
			{
				name: "Check generated pages and local links"
				shell: "bash"
				run: "node .site-generator/scripts/check-site.mjs website/dist"
			},
			{
				name: "Configure GitHub Pages"
				if:   "(github.event_name == 'push' && github.ref_name == github.event.repository.default_branch) || github.event_name == 'workflow_dispatch'"
				uses: "actions/configure-pages@45bfe0192ca1faeb007ade9deae92b16b8254a0d"
			},
			{
				name: "Upload GitHub Pages artifact"
				if:   "(github.event_name == 'push' && github.ref_name == github.event.repository.default_branch) || github.event_name == 'workflow_dispatch'"
				uses: "actions/upload-pages-artifact@184611a949513b20f61dfa428290541c8711cfdf"
				with: {
					path: "website/dist"
				}
			},
			{
				name: "Deploy GitHub Pages"
				if:   "(github.event_name == 'push' && github.ref_name == github.event.repository.default_branch) || github.event_name == 'workflow_dispatch'"
				uses: "actions/deploy-pages@368f82528645a54fb793d4d04e342629a3f51346"
			},
			{
				name: "Publish Cloudflare Pages preview"
				if:   "github.event_name == 'pull_request' && github.event.pull_request.head.repo.full_name == github.repository"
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
