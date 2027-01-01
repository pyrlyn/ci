package workflows

import "cue.dev/x/githubactions"

// Reviewed, immutable public dependency for the trusted proof verifier.
_landingKitRevision: "92cca391cb8a4245d6b8b5965f68759a28b4a005"
_landingKitTree: "24ba43068e96f7f843760a560031ed71d13b320f"

// Legacy callers use the existing same-run name. Astro callers explicitly require
// the immutable artifact/proof pair, with same-repository/run/attempt/commit validation.
// Never execute code supplied by caller or artifact.
workflows: "cloudflare-static": githubactions.#Workflow & {
	name: "cloudflare static (reusable)"
	on: workflow_call: {
		inputs: {
			worker_name: {type: "string", required: true}
			account_id:  {type: "string", required: true}
			mode:        {type: "string", required: true}
			require_landing_proof: {type: "boolean", required: false, default: false}
			static_artifact_id: {type: "string", required: false, default: ""}
			proof_artifact_id: {type: "string", required: false, default: ""}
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
					PROOF_REQUIRED: "${{ inputs.require_landing_proof }}"
					STATIC_ARTIFACT_ID: "${{ inputs.static_artifact_id }}"
					PROOF_ARTIFACT_ID: "${{ inputs.proof_artifact_id }}"
				}
				run: #"""
					set -euo pipefail
					[[ "$WORKER_NAME" =~ ^[a-z0-9]([a-z0-9-]{0,61}[a-z0-9])?$ ]] || { echo "Invalid worker_name" >&2; exit 1; }
					[[ "$ACCOUNT_ID" =~ ^[a-f0-9]{32}$ ]] || { echo "Invalid account_id" >&2; exit 1; }
					[[ "$MODE" == preview || "$MODE" == production ]] || { echo "Invalid mode" >&2; exit 1; }
					# LANDING_PROOF_PAIR_BEGIN
					PROOF_REQUIRED="${PROOF_REQUIRED-false}"
					STATIC_ARTIFACT_ID="${STATIC_ARTIFACT_ID-}"
					PROOF_ARTIFACT_ID="${PROOF_ARTIFACT_ID-}"
					case "$PROOF_REQUIRED" in
					  true)
					    [[ "$STATIC_ARTIFACT_ID" =~ ^[1-9][0-9]{0,18}$ && "$PROOF_ARTIFACT_ID" =~ ^[1-9][0-9]{0,18}$ && "$STATIC_ARTIFACT_ID" != "$PROOF_ARTIFACT_ID" ]] || { echo "Required distinct immutable artifact IDs missing or invalid" >&2; exit 1; }
					    ;;
					  false)
					    [[ -z "$STATIC_ARTIFACT_ID" && -z "$PROOF_ARTIFACT_ID" ]] || { echo "Artifact IDs require explicit proof mode" >&2; exit 1; }
					    ;;
					  *) echo "Invalid proof mode" >&2; exit 1 ;;
					esac
					# LANDING_PROOF_PAIR_END
					mkdir "$RUNNER_TEMP/cloudflare-static"
					"""#
			},
			{
				name: "Validate exact landing artifact identities"
				if: "inputs.require_landing_proof == true"
				shell: "bash"
				env: {
					GH_TOKEN: "${{ github.token }}"
					REPOSITORY_ID: "${{ github.repository_id }}"
					STATIC_ARTIFACT_ID: "${{ inputs.static_artifact_id }}"
					PROOF_ARTIFACT_ID: "${{ inputs.proof_artifact_id }}"
				}
				run: #"""
					set -euo pipefail
					cd "$RUNNER_TEMP/cloudflare-static"
					gh api -H 'Accept: application/vnd.github+json' "repos/$GITHUB_REPOSITORY/actions/runs/$GITHUB_RUN_ID/attempts/$GITHUB_RUN_ATTEMPT" > attempt.json
					gh api -H 'Accept: application/vnd.github+json' "repos/$GITHUB_REPOSITORY/actions/artifacts/$STATIC_ARTIFACT_ID" > static.json
					gh api -H 'Accept: application/vnd.github+json' "repos/$GITHUB_REPOSITORY/actions/artifacts/$PROOF_ARTIFACT_ID" > proof.json
					python3 - <<'PYTHON'
					# LANDING_ARTIFACT_IDENTITY_BEGIN
					from datetime import datetime, timezone
					import json, os, re
					from pathlib import Path

					def require(condition, message):
					    if not condition:
					        raise SystemExit(message)

					def positive_id(name):
					    value = os.environ.get(name, "")
					    require(re.fullmatch(r"[1-9][0-9]{0,18}", value), "Invalid identity input")
					    return int(value)

					def timestamp(value):
					    require(isinstance(value, str), "Invalid metadata timestamp")
					    try:
					        result = datetime.fromisoformat(value.replace("Z", "+00:00"))
					    except ValueError:
					        raise SystemExit("Invalid metadata timestamp")
					    require(result.tzinfo is not None, "Timestamp has no timezone")
					    return result

					def load(name):
					    return json.loads(Path(name).read_text(encoding="utf-8"))

					def equal_int(value, expected):
					    return type(value) is int and value == expected

					commit = os.environ.get("GITHUB_SHA", "")
					require(re.fullmatch(r"[a-f0-9]{40}", commit), "Invalid commit identity")
					repo = positive_id("REPOSITORY_ID")
					run = positive_id("GITHUB_RUN_ID")
					attempt = positive_id("GITHUB_RUN_ATTEMPT")
					static_id = positive_id("STATIC_ARTIFACT_ID")
					proof_id = positive_id("PROOF_ARTIFACT_ID")
					require(static_id != proof_id, "Artifact IDs must be distinct")
					meta = load("attempt.json")
					require(equal_int(meta["id"], run) and equal_int(meta["run_attempt"], attempt), "Wrong run attempt")
					require(equal_int(meta["repository"]["id"], repo) and equal_int(meta["head_repository"]["id"], repo), "Wrong run repository")
					require(meta["head_sha"] == commit and meta["head_branch"] == "main" and meta["event"] == "workflow_dispatch", "Wrong run source")
					started = timestamp(meta["run_started_at"])
					for file, prefix, artifact_id in [("static.json", "static-site", static_id), ("proof.json", "landing-proof", proof_id)]:
					    artifact = load(file)
					    expected_name = f"{prefix}-{commit}-{run}-{attempt}"
					    require(equal_int(artifact["id"], artifact_id) and artifact["name"] == expected_name, "Wrong immutable artifact ID or name")
					    require(artifact["expired"] is False and timestamp(artifact["expires_at"]) > datetime.now(timezone.utc), "Expired artifact")
					    require(timestamp(artifact["created_at"]) >= started, "Artifact predates the current run attempt")
					    require(type(artifact["size_in_bytes"]) is int and artifact["size_in_bytes"] > 0, "Empty artifact")
					    require(re.fullmatch(r"sha256:[a-f0-9]{64}", artifact["digest"]), "Missing artifact digest")
					    identity = artifact["workflow_run"]
					    require(equal_int(identity["id"], run) and equal_int(identity["repository_id"], repo) and equal_int(identity["head_repository_id"], repo), "Artifact from another run or repository")
					    require(identity["head_sha"] == commit and identity["head_branch"] == "main", "Artifact from another commit or branch")
					print("Verified immutable landing artifact pair")
					# LANDING_ARTIFACT_IDENTITY_END
					PYTHON
					"""#
			},
			{
				name: "Download the checked legacy static artifact"
				if: "inputs.require_landing_proof == false"
				uses: "actions/download-artifact@9000827ccba6bdab643e8b6fd33ac0654aef8333"
				with: {
					name: "static-site-${{ github.sha }}"
					path: "${{ runner.temp }}/cloudflare-static/site"
				}
			},
			{
				name: "Download the exact checked landing artifact"
				if: "inputs.require_landing_proof == true"
				uses: "actions/download-artifact@9000827ccba6bdab643e8b6fd33ac0654aef8333"
				with: {
					"artifact-ids": "${{ inputs.static_artifact_id }}"
					path: "${{ runner.temp }}/cloudflare-static/site"
					"github-token": "${{ github.token }}"
					repository: "${{ github.repository }}"
					"run-id": "${{ github.run_id }}"
					"digest-mismatch": "error"
				}
			},
			{
				name: "Download the exact landing proof artifact"
				if: "inputs.require_landing_proof == true"
				uses: "actions/download-artifact@9000827ccba6bdab643e8b6fd33ac0654aef8333"
				with: {
					"artifact-ids": "${{ inputs.proof_artifact_id }}"
					path: "${{ runner.temp }}/cloudflare-static/proof"
					"github-token": "${{ github.token }}"
					repository: "${{ github.repository }}"
					"run-id": "${{ github.run_id }}"
					"digest-mismatch": "error"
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
				with: "node-version": "${{ inputs.require_landing_proof && '24.24.0' || '22' }}"
			},
			{
				name: "Fetch only the reviewed public landing-kit verifier anonymously"
				if: "inputs.require_landing_proof == true"
				shell: "bash"
				env: {LANDING_KIT_REVISION: _landingKitRevision, LANDING_KIT_TREE: _landingKitTree}
				run: #"""
					set -euo pipefail
					# LANDING_KIT_FETCH_BEGIN
					[[ "$LANDING_KIT_REVISION" =~ ^[a-f0-9]{40}$ && "$LANDING_KIT_TREE" =~ ^[a-f0-9]{40}$ ]]
					export GIT_TERMINAL_PROMPT=0 GIT_ASKPASS=/bin/false SSH_ASKPASS=/bin/false
					export GIT_CONFIG_NOSYSTEM=1 GIT_CONFIG_GLOBAL=/dev/null
					unset GIT_CONFIG_COUNT GIT_CONFIG_PARAMETERS
					kit="$RUNNER_TEMP/cloudflare-static/trusted-kit"
					mkdir "$kit"
					git -C "$kit" init --quiet --template=
					git -C "$kit" -c credential.helper= -c core.hooksPath=/dev/null -c protocol.allow=never -c protocol.https.allow=always fetch --quiet --depth=1 --no-tags --no-recurse-submodules https://github.com/pyrlyn/landing-kit.git "$LANDING_KIT_REVISION"
					git -C "$kit" -c core.hooksPath=/dev/null checkout --quiet --detach FETCH_HEAD
					[[ "$(git -C "$kit" rev-parse HEAD)" == "$LANDING_KIT_REVISION" ]]
					[[ "$(git -C "$kit" rev-parse 'HEAD^{tree}')" == "$LANDING_KIT_TREE" ]]
					# LANDING_KIT_FETCH_END
					"""#
			},
			{
				name: "Verify landing proof against the exact downloaded asset tree"
				if: "inputs.require_landing_proof == true"
				shell: "bash"
				env: {LANDING_KIT_REVISION: _landingKitRevision, LANDING_KIT_TREE: _landingKitTree}
				run: #"""
					set -euo pipefail
					[[ "$LANDING_KIT_REVISION" =~ ^[a-f0-9]{40}$ && "$LANDING_KIT_TREE" =~ ^[a-f0-9]{40}$ ]]
					kit="$RUNNER_TEMP/cloudflare-static/trusted-kit"
					[[ "$(git -C "$kit" rev-parse HEAD)" == "$LANDING_KIT_REVISION" ]]
					[[ "$(git -C "$kit" rev-parse 'HEAD^{tree}')" == "$LANDING_KIT_TREE" ]]
					cd "$RUNNER_TEMP/cloudflare-static"
					python3 - <<'PYTHON'
					# LANDING_PROOF_FILE_BEGIN
					from pathlib import Path
					import stat
					root = Path("proof")
					if not stat.S_ISDIR(root.lstat().st_mode):
					    raise SystemExit("Invalid proof directory")
					entries = list(root.iterdir())
					if len(entries) != 1 or entries[0].name != "landing-proof.json":
					    raise SystemExit("Unexpected proof artifact content")
					info = entries[0].lstat()
					if not stat.S_ISREG(info.st_mode) or not 0 < info.st_size <= 16 * 1024 * 1024:
					    raise SystemExit("Invalid proof file")
					# LANDING_PROOF_FILE_END
					PYTHON
					node "$kit/bin/landing-kit.mjs" verify --dir site --manifest proof/landing-proof.json --commit "$GITHUB_SHA"
					"""#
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
