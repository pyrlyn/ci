package workflows

import "cue.dev/x/githubactions"

// Deploy only the checked same-run static artifact, never execute caller code.
workflows: "cloudflare-static": githubactions.#Workflow & {
	name: "cloudflare static (reusable)"
	on: workflow_call: {
		inputs: {
			worker_name: {type: "string", required: true}
			account_id:  {type: "string", required: true}
			mode:        {type: "string", required: true}
		}
		secrets: cloudflare_api_token: {required: true}
	}
	permissions: {}
	jobs: deploy: {
		if:                "github.ref == 'refs/heads/main' && github.event_name == 'workflow_dispatch'"
		"runs-on":         "ubuntu-latest"
		"timeout-minutes": 15
		permissions: actions: "read"
		steps: [
			{
				name:  "Validate deployment target"
				shell: "bash"
				env: {
					WORKER_NAME: "${{ inputs.worker_name }}"
					ACCOUNT_ID:  "${{ inputs.account_id }}"
					MODE:        "${{ inputs.mode }}"
				}
				run: #"""
					set -euo pipefail
					[[ "$WORKER_NAME" =~ ^[a-z0-9]([a-z0-9-]{0,61}[a-z0-9])?$ ]] || { echo "Invalid worker_name" >&2; exit 1; }
					[[ "$ACCOUNT_ID" =~ ^[a-f0-9]{32}$ ]] || { echo "Invalid account_id" >&2; exit 1; }
					[[ "$MODE" == preview || "$MODE" == production ]] || { echo "Invalid mode" >&2; exit 1; }
					mkdir "$RUNNER_TEMP/cloudflare-static"
					"""#
			},
			{
				name: "Download the checked static artifact"
				uses: "actions/download-artifact@9000827ccba6bdab643e8b6fd33ac0654aef8333"
				with: {
					name: "static-site-${{ github.sha }}"
					path: "${{ runner.temp }}/cloudflare-static/site"
				}
			},
			{
				name:  "Validate assets and write isolated configuration"
				shell: "bash"
				env: WORKER_NAME: "${{ inputs.worker_name }}"
				run: #"""
					set -euo pipefail
					cd "$RUNNER_TEMP/cloudflare-static"
					python3 - <<'PY'
					import json, os, pathlib, stat
					root = pathlib.Path("site")
					if not (root / "index.html").is_file():
					    raise SystemExit("Static build must contain index.html")
					count = 0
					for path in root.rglob("*"):
					    info = path.lstat()
					    if stat.S_ISDIR(info.st_mode):
					        continue
					    if not stat.S_ISREG(info.st_mode):
					        raise SystemExit(f"Non-regular asset: {path}")
					    if info.st_size > 25 * 1024 * 1024:
					        raise SystemExit(f"Asset exceeds 25 MiB: {path}")
					    if any(part.startswith(".") and part != ".well-known" for part in path.relative_to(root).parts):
					        raise SystemExit(f"Unexpected hidden file: {path}")
					    count += 1
					if count > 20000:
					    raise SystemExit("Asset count exceeds the free-plan limit")
					print(f"Checked {count} static assets")
					pathlib.Path("wrangler.json").write_text(json.dumps({
					    "name": os.environ["WORKER_NAME"],
					    "compatibility_date": "2026-12-30",
					    "assets": {
					        "directory": "./site",
					        "html_handling": "auto-trailing-slash",
					        "not_found_handling": "404-page",
					    },
					}))
					PY
					"""#
			},
			{
				name: "Set up Node.js"
				uses: "actions/setup-node@8fccf151e3ba8038c300f83b40c8fd1e94f9c5ce"
				with: "node-version": "22"
			},
			{
				name:  "Install pinned Wrangler"
				shell: "bash"
				run: #"""
					set -euo pipefail
					npm install --prefix "$RUNNER_TEMP/cloudflare-static/tools" --ignore-scripts --no-audit --no-fund --save-exact wrangler@4.177.0
					"$RUNNER_TEMP/cloudflare-static/tools/node_modules/.bin/wrangler" --version
					"""#
			},
			{
				name:  "Upload version; promote only in production mode"
				shell: "bash"
				env: {
					CLOUDFLARE_API_TOKEN:  "${{ secrets.cloudflare_api_token }}"
					CLOUDFLARE_ACCOUNT_ID: "${{ inputs.account_id }}"
					WORKER_NAME:           "${{ inputs.worker_name }}"
					MODE:                  "${{ inputs.mode }}"
					COMMIT:                "${{ github.sha }}"
					WRANGLER_SEND_METRICS: "false"
				}
				run: #"""
					set -euo pipefail
					[[ -n "$CLOUDFLARE_API_TOKEN" ]] || { echo "Missing Cloudflare deployment token" >&2; exit 1; }
					cd "$RUNNER_TEMP/cloudflare-static"
					wrangler="$PWD/tools/node_modules/.bin/wrangler"
					export WRANGLER_OUTPUT_FILE_PATH="$(mktemp)"
					trap 'rm -f "$WRANGLER_OUTPUT_FILE_PATH"' EXIT
					"$wrangler" versions upload --config wrangler.json --message "Git commit $COMMIT"
					version="$(python3 - <<'PY'
					import json, os, re
					with open(os.environ["WRANGLER_OUTPUT_FILE_PATH"]) as source:
					    records = [json.loads(line) for line in source if line.strip()]
					records = [record for record in records if record.get("type") == "version-upload"]
					if len(records) != 1 or records[0].get("worker_name") != os.environ["WORKER_NAME"]:
					    raise SystemExit("Unexpected version-upload result")
					version = records[0].get("version_id", "")
					if not re.fullmatch(r"[a-f0-9]{8}(?:-[a-f0-9]{4}){3}-[a-f0-9]{12}", version):
					    raise SystemExit("Invalid uploaded version ID")
					print(version)
					PY
					)"
					if [[ "$MODE" == production ]]; then
					  rm -f "$WRANGLER_OUTPUT_FILE_PATH"
					  "$wrangler" versions deploy "$version@100%" --yes --config wrangler.json --message "Git commit $COMMIT"
					fi
					printf 'Cloudflare %s: worker %s, version %s, commit %s\n' "$MODE" "$WORKER_NAME" "$version" "$COMMIT" >> "$GITHUB_STEP_SUMMARY"
					"""#
			},
		]
	}
}
