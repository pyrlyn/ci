package workflows

import "cue.dev/x/githubactions"

// Opt-in public PR previews. Keep the existing production website workflow separate.
_previewTrust: "github.event_name == 'pull_request' && github.repository_owner == 'pyrlyn' && github.event.repository.private == false && github.event.repository.visibility == 'public' && github.event.pull_request.head.repo.id == github.event.repository.id && github.event.pull_request.base.repo.id == github.event.repository.id"
_previewOpen: _previewTrust + " && github.event.action != 'closed'"

workflows: "website-preview": githubactions.#Workflow & {
	name: "website preview (reusable)"
	on: workflow_call: {
		inputs: {
			extra_paths: {type: "string", default: "[]"}
		}
	}
	permissions: {}
	jobs: {
		build: {
			if: _previewOpen
			"runs-on": "ubuntu-latest"
			"timeout-minutes": 15
			permissions: contents: "read"
			outputs: {
				changed: "${{ steps.changes.outputs.changed }}"
				artifact_id: "${{ steps.artifact.outputs.artifact-id }}"
			}
			steps: [
				{
					name: "Check out exact PR head"
					uses: "actions/checkout@3d3c42e5aac5ba805825da76410c181273ba90b1"
					with: {
						ref: "${{ github.event.pull_request.head.sha }}"
						"fetch-depth": 0
						"persist-credentials": false
					}
				},
				{
					name: "Detect website inputs"
					id: "changes"
					shell: "bash"
					env: {
						BASE: "${{ github.event.pull_request.base.sha }}"
						HEAD: "${{ github.event.pull_request.head.sha }}"
						EXTRA_PATHS: "${{ inputs.extra_paths }}"
					}
					run: #"""
						set -euo pipefail
						python3 - <<'PY'
						import json, os, pathlib, posixpath, re, subprocess
						def git(*args):
						    return subprocess.check_output(["git", *args])
						base, head = os.environ["BASE"], os.environ["HEAD"]
						if not all(re.fullmatch(r"[0-9a-f]{40}", value) for value in (base, head)):
						    raise SystemExit("Invalid PR commit identity")
						if git("rev-parse", "HEAD").decode().strip() != head:
						    raise SystemExit("Checkout differs from PR head")
						merge_base = git("merge-base", base, head).decode().strip()
						paths = git("diff", "--name-only", "-z", "--no-renames", merge_base, head).decode("utf-8", "surrogateescape").split("\0")
						# Read configuration as data, never execute the PR during detection.
						def show(rev, name):
						    result = subprocess.run(["git", "show", f"{rev}:{name}"], capture_output=True)
						    return result.stdout if result.returncode == 0 else None
						def logos(rev):
						    raw = show(rev, "website/site.json")
						    if raw is None:
						        return set()
						    logo = json.loads(raw).get("logo")
						    values = [logo] if isinstance(logo, str) else list(logo.values()) if isinstance(logo, dict) else []
						    return {posixpath.normpath(v.replace("\\", "/")) for v in values if isinstance(v, str)}
						logo_paths = logos(merge_base) | logos(head) | {"assets/logo.svg", "assets/logo-dark.svg"}
						extra = json.loads(os.environ["EXTRA_PATHS"])
						if not isinstance(extra, list) or not all(isinstance(p, str) and p and not p.startswith("/") and ".." not in p.split("/") and "\\" not in p for p in extra):
						    raise SystemExit("extra_paths must be a JSON array of repository-relative paths or directory prefixes")
						extensions = {".md", ".png", ".jpg", ".jpeg", ".gif", ".webp", ".svg", ".avif"}
						skip_dirs = {"ru", "uk", "screenshots", ".git", "node_modules", "build", "dist", ".obsidian"}
						def affects_site(p):
						    if not p:
						        return False
						    if p.startswith("website/") or p.lower() == "readme.md" or p in logo_paths:
						        return True
						    if p in {".github/workflows/website.yml", ".github/workflows/website-preview.yml", "ci/cue/website.cue", "ci/cue/website-preview.cue"}:
						        return True
						    if any(p == x.rstrip("/") or p.startswith(x.rstrip("/") + "/") for x in extra):
						        return True
						    if not p.startswith("docs/"):
						        return False
						    parts = p.split("/")[1:]
						    return bool(parts) and not any(x.startswith(".") for x in parts) and not any(x.lower() in skip_dirs for x in parts[:-1]) and pathlib.PurePosixPath(p).suffix.lower() in extensions
						def vault_present(rev):
						    return subprocess.run(["git", "cat-file", "-e", f"{rev}:.obsidian"], capture_output=True).returncode == 0
						changed = any(affects_site(p) for p in paths) or vault_present(merge_base) != vault_present(head)
						with open(os.environ["GITHUB_OUTPUT"], "a") as out:
						    print(f"changed={str(changed).lower()}", file=out)
						with open(os.environ["GITHUB_STEP_SUMMARY"], "a") as out:
						    print("Website input changes detected." if changed else "Preview skipped: no website inputs changed.", file=out)
						PY
						"""#
				},
				{
					name: "Read generator pin"
					id: "pin"
					if: "steps.changes.outputs.changed == 'true'"
					shell: "bash"
					run: #"""
						set -euo pipefail
						version=$(node -e 'process.stdout.write(require("./website/site.json").version || "")')
						[[ "$version" =~ ^v[0-9]+\.[0-9]+\.[0-9]+$ ]] || { echo "Invalid exact generator tag" >&2; exit 1; }
						echo "version=$version" >> "$GITHUB_OUTPUT"
						"""#
				},
				{
					name: "Check out pinned generator"
					if: "steps.changes.outputs.changed == 'true'"
					uses: "actions/checkout@3d3c42e5aac5ba805825da76410c181273ba90b1"
					with: {
						repository: "pyrlyn/site-generator"
						ref: "${{ steps.pin.outputs.version }}"
						path: ".site-generator"
						"persist-credentials": false
					}
				},
				{
					name: "Set up Node.js"
					if: "steps.changes.outputs.changed == 'true'"
					uses: "actions/setup-node@8fccf151e3ba8038c300f83b40c8fd1e94f9c5ce"
					with: "node-version": "22"
				},
				{
					name: "Build and check static preview"
					if: "steps.changes.outputs.changed == 'true'"
					shell: "bash"
					env: PYRLYN_SITE_GENERATOR: "${{ github.workspace }}/.site-generator"
					run: #"""
						set -euo pipefail
						node website/build.mjs
						node .site-generator/scripts/check-site.mjs website/dist
						"""#
				},
				{
					name: "Upload checked preview artifact"
					id: "artifact"
					if: "steps.changes.outputs.changed == 'true'"
					uses: "actions/upload-artifact@cf430e030ddbb5b0abf93d22962f4752f3646cd9"
					with: {
						name: "pages-preview-${{ github.event.pull_request.head.sha }}-${{ github.run_attempt }}"
						path: "website/dist"
						"if-no-files-found": "error"
						"retention-days": 1
						"include-hidden-files": true
					}
				},
			]
		}
		deploy: {
			if: _previewOpen + " && needs.build.outputs.changed == 'true'"
			needs: ["build"]
			"runs-on": "ubuntu-latest"
			"timeout-minutes": 15
			permissions: {
				actions: "read"
				"pull-requests": "read"
				"id-token": "write"
			}
			outputs: {
				alias: "${{ steps.publish.outputs.alias }}"
				url: "${{ steps.publish.outputs.url }}"
			}
			steps: [
				{
					name: "Prepare isolated static directory"
					shell: "bash"
					run: #"""
						set -euo pipefail
						mkdir "$RUNNER_TEMP/pages-preview"
						"""#
				},
				{
					name: "Verify same-run artifact identity"
					shell: "bash"
					env: {
						GH_TOKEN: "${{ github.token }}"
						ARTIFACT_ID: "${{ needs.build.outputs.artifact_id }}"
						HEAD: "${{ github.event.pull_request.head.sha }}"
						REPO_ID: "${{ github.event.repository.id }}"
					}
					run: #"""
						set -euo pipefail
						python3 - <<'PY'
						import json, os, re, subprocess, time
						# The PR run/artifact head is the event head, not the synthetic merge GITHUB_SHA.
						if not re.fullmatch(r"[0-9a-f]{40}", os.environ["HEAD"]) or not all(
						    re.fullmatch(r"[1-9][0-9]*", os.environ[key])
						    for key in ("ARTIFACT_ID", "REPO_ID", "GITHUB_RUN_ID", "GITHUB_RUN_ATTEMPT")):
						    raise SystemExit("Invalid preview artifact identity input")
						name = f"pages-preview-{os.environ['HEAD']}-{os.environ['GITHUB_RUN_ATTEMPT']}"
						endpoint = f"repos/{os.environ['GITHUB_REPOSITORY']}/actions/runs/{os.environ['GITHUB_RUN_ID']}/artifacts?name={name}&per_page=100"
						for attempt in range(8):
						    result = json.loads(subprocess.check_output(["gh", "api", endpoint]))
						    if result["total_count"] == 0 and not result["artifacts"]:
						        time.sleep(5)
						        continue
						    if result["total_count"] != 1 or len(result["artifacts"]) != 1:
						        raise SystemExit("Duplicate or invalid preview artifacts")
						    artifact = result["artifacts"][0]
						    run = artifact.get("workflow_run", {})
						    if (str(artifact.get("id")) != os.environ["ARTIFACT_ID"] or artifact.get("name") != name
						        or str(run.get("id")) != os.environ["GITHUB_RUN_ID"] or run.get("head_sha") != os.environ["HEAD"]
						        or str(run.get("repository_id")) != os.environ["REPO_ID"] or str(run.get("head_repository_id")) != os.environ["REPO_ID"]
						        or artifact.get("expired") is not False or not artifact.get("size_in_bytes", 0) > 0):
						        raise SystemExit("Unexpected preview artifact identity")
						    break
						else:
						    raise SystemExit("Preview artifact not visible; retry the complete workflow")
						PY
						"""#
				},
				{
					name: "Download same-run artifact by ID"
					uses: "actions/download-artifact@9000827ccba6bdab643e8b6fd33ac0654aef8333"
					with: {
						"artifact-ids": "${{ needs.build.outputs.artifact_id }}"
						path: "${{ runner.temp }}/pages-preview/site"
						"merge-multiple": true
					}
				},
				{
					name: "Validate static-only assets"
					shell: "bash"
					run: #"""
						set -euo pipefail
						python3 - <<'PY'
						import os, pathlib, stat
						root = pathlib.Path(os.environ["RUNNER_TEMP"]) / "pages-preview" / "site"
						if not (root / "index.html").is_file():
						    raise SystemExit("Static preview must contain index.html")
						count = total = 0
						for path in root.rglob("*"):
						    parts = path.relative_to(root).parts
						    for part in parts:
						        name = part.lower()
						        if (name in {"_worker.js", "_routes.json", "_headers", "_redirects", "functions", "wrangler.toml", "wrangler.json", "wrangler.jsonc"}
						            or (part.startswith(".") and part not in {".nojekyll", ".well-known"})):
						            raise SystemExit("Non-static or hidden preview asset")
						    info = path.lstat()
						    if stat.S_ISDIR(info.st_mode):
						        continue
						    if not stat.S_ISREG(info.st_mode) or info.st_size > 25 * 1024 * 1024:
						        raise SystemExit("Invalid or oversized preview asset")
						    count += 1
						    total += info.st_size
						if count > 10000 or total > 200 * 1024 * 1024:
						    raise SystemExit("Preview exceeds static preview size limits")
						print(f"Validated {count} static assets")
						PY
						"""#
				},
				{
					name: "Upload and publish via trusted broker"
					id: "publish"
					shell: "bash"
					env: {
						HEAD: "${{ github.event.pull_request.head.sha }}"
						PR: "${{ github.event.pull_request.number }}"
						REPO_ID: "${{ github.event.repository.id }}"
					}
					run: #"""
						set -euo pipefail
						cd "$RUNNER_TEMP/pages-preview"
						python3 - <<'PY'
						import base64, hashlib, json, mimetypes, os, pathlib, re, time, urllib.parse, urllib.request
						class NoRedirect(urllib.request.HTTPRedirectHandler):
						    def redirect_request(self, *_args, **_kwargs):
						        raise RuntimeError("Unexpected HTTP redirect")
						opener = urllib.request.build_opener(NoRedirect())
						broker = "https://pyrlyn-preview-broker.listepo.workers.dev/v1/preview"
						api = "https://api.cloudflare.com/client/v4/pages/assets"
						head, pr, repo_id = os.environ["HEAD"], int(os.environ["PR"]), int(os.environ["REPO_ID"])
						project = f"pyrlyn-pr-r{repo_id}-p{pr}"
						def valid_hostname(name):
						    return (isinstance(name, str) and len(name.split(".")[0]) <= 63
						            and re.fullmatch(rf"[a-z0-9][a-z0-9-]*-pr{pr}-r{repo_id}\.preview\.pyrlyn\.dev", name))
						def request(url, token, body=None):
						    headers = {"Authorization": "Bearer " + token, "Accept": "application/json"}
						    data = None
						    if body is not None:
						        headers["Content-Type"] = "application/json"
						        data = json.dumps(body, separators=(",", ":")).encode()
						    with opener.open(urllib.request.Request(url, data=data, headers=headers), timeout=60) as response:
						        return json.load(response)
						def broker_call(operation, **extra):
						    oidc_url = os.environ["ACTIONS_ID_TOKEN_REQUEST_URL"] + "&audience=" + urllib.parse.quote("https://pyrlyn-preview-broker.listepo.workers.dev", safe="")
						    jwt = request(oidc_url, os.environ["ACTIONS_ID_TOKEN_REQUEST_TOKEN"])["value"]
						    print("::add-mask::" + jwt, flush=True)
						    return request(broker, jwt, {"operation":operation, "head":head, "pr":pr, **extra})
						def asset_call(path, token, body):
						    result = request(api + path, token, body)
						    if result.get("success") is not True:
						        raise SystemExit("Pages asset operation failed")
						    return result.get("result")
						prepared = broker_call("prepare")
						if prepared.get("status") == "active":
						    result = prepared
						else:
						    token = prepared["uploadToken"]
						    print("::add-mask::" + token, flush=True)
						    if prepared["project"] != project or not valid_hostname(prepared.get("hostname")):
						        raise SystemExit("Invalid preview project")
						    manifest, files = {}, {}
						    for path in sorted(pathlib.Path("site").rglob("*")):
						        if not path.is_file():
						            continue
						        # 128-bit lowercase asset ID. Include extension to avoid MIME collisions.
						        raw = path.read_bytes()
						        encoded = base64.b64encode(raw)
						        key = hashlib.sha256(encoded + path.suffix.lstrip(".").encode()).hexdigest()[:32]
						        manifest["/" + path.relative_to("site").as_posix()] = key
						        files[key] = path
						    if "/index.html" not in manifest or len(files) > 10000:
						        raise SystemExit("Invalid static manifest")
						    hashes = list(files)
						    for offset in range(0, len(hashes), 500):
						        batch = hashes[offset:offset+500]
						        missing = asset_call("/check-missing", token, {"hashes":batch})
						        if not isinstance(missing, list) or not set(missing).issubset(batch):
						            raise SystemExit("Unexpected missing asset response")
						        payload, payload_size = [], 0
						        def upload(items):
						            if not items:
						                return
						            result = asset_call("/upload", token, items)
						            if result.get("successful_key_count") != len(items) or result.get("unsuccessful_keys"):
						                raise SystemExit("Incomplete static asset upload")
						        for key in missing:
						            path = files[key]
						            value = base64.b64encode(path.read_bytes()).decode("ascii")
						            if payload and payload_size + len(value) > 8*1024*1024:
						                upload(payload)
						                payload, payload_size = [], 0
						            payload.append({"key":key,"value":value,"base64":True,"metadata":{"contentType":mimetypes.guess_type(path.name)[0] or "application/octet-stream"}})
						            payload_size += len(value)
						        upload(payload)
						        asset_call("/upsert-hashes", token, {"hashes":batch})
						    for attempt in range(18):
						        result = broker_call("finalize", lease=prepared["lease"], manifest=manifest)
						        if result.get("status") == "active":
						            break
						        if result.get("status") != "pending":
						            raise SystemExit("Unexpected broker result")
						        time.sleep(10)
						    else:
						        raise SystemExit("Preview deployment or TLS pending; no live link asserted")
						hostname, url = result["hostname"], result["url"]
						if (result.get("head") != head or hostname != prepared.get("hostname") or not valid_hostname(hostname)
						    or not re.fullmatch(r"https://[a-z0-9]+\." + re.escape(project) + r"\.pages\.dev", url)):
						    raise SystemExit("Unexpected verified preview identity")
						alias = "https://" + hostname
						# Only report once the custom HTTPS origin actually serves the expected HTML.
						expected = pathlib.Path("site/index.html").read_bytes()
						with opener.open(urllib.request.Request(alias+"/", headers={"Cache-Control":"no-cache","Accept-Encoding":"identity"}), timeout=30) as response:
						    if response.status != 200 or response.read() != expected:
						        raise SystemExit("Preview custom hostname is not serving this checked artifact")
						with open(os.environ["GITHUB_OUTPUT"], "a") as out:
						    print(f"alias={alias}\nurl={url}", file=out)
						with open(os.environ["GITHUB_STEP_SUMMARY"], "a") as out:
						    print(f"Preview for commit `{head}`: {alias}\n\nImmutable deployment: {url}", file=out)
						PY
						"""#
				},
			]
		}
		cleanup: {
			if: _previewTrust + " && github.event.action == 'closed'"
			"runs-on": "ubuntu-latest"
			"timeout-minutes": 10
			permissions: "id-token": "write"
			steps: [{
				name: "Remove closed PR preview"
				shell: "bash"
				env: {
					HEAD: "${{ github.event.pull_request.head.sha }}"
					PR: "${{ github.event.pull_request.number }}"
				}
				run: #"""
					set -euo pipefail
					python3 - <<'PY'
					import json, os, urllib.parse, urllib.request
					class NoRedirect(urllib.request.HTTPRedirectHandler):
					    def redirect_request(self, *_args, **_kwargs):
					        raise RuntimeError("Unexpected redirect")
					opener = urllib.request.build_opener(NoRedirect())
					oidc_url = os.environ["ACTIONS_ID_TOKEN_REQUEST_URL"] + "&audience=" + urllib.parse.quote("https://pyrlyn-preview-broker.listepo.workers.dev", safe="")
					with opener.open(urllib.request.Request(oidc_url, headers={"Authorization":"Bearer "+os.environ["ACTIONS_ID_TOKEN_REQUEST_TOKEN"]}), timeout=20) as response:
					    jwt = json.load(response)["value"]
					print("::add-mask::" + jwt, flush=True)
					body = {"operation":"cleanup","head":os.environ["HEAD"],"pr":int(os.environ["PR"])}
					request = urllib.request.Request("https://pyrlyn-preview-broker.listepo.workers.dev/v1/preview", data=json.dumps(body).encode(), headers={"Authorization":"Bearer "+jwt,"Content-Type":"application/json"})
					with opener.open(request,timeout=90) as response:
					    result=json.load(response)
					if result.get("status") not in {"deleted","absent"}:
					    raise SystemExit("Preview cleanup was not confirmed")
					with open(os.environ["GITHUB_STEP_SUMMARY"],"a") as out:
					    print("Closed PR preview cleanup: " + result["status"], file=out)
					PY
					"""#
			}]
		}

		comment: {
			if: _previewOpen + " && needs.deploy.outputs.alias != ''"
			needs: ["deploy"]
			"runs-on": "ubuntu-latest"
			"timeout-minutes": 5
			permissions: "pull-requests": "write"
			steps: [{
				name: "Update preview link"
				shell: "bash"
				env: {
					GH_TOKEN: "${{ github.token }}"
					HEAD: "${{ github.event.pull_request.head.sha }}"
					PR: "${{ github.event.pull_request.number }}"
					REPO_ID: "${{ github.event.repository.id }}"
					ALIAS: "${{ needs.deploy.outputs.alias }}"
					URL: "${{ needs.deploy.outputs.url }}"
				}
				run: #"""
					set -euo pipefail
					[[ "$PR" =~ ^[1-9][0-9]*$ && "$REPO_ID" =~ ^[1-9][0-9]*$ && "$HEAD" =~ ^[a-f0-9]{40}$ && "$GITHUB_REPOSITORY" =~ ^pyrlyn/[a-zA-Z0-9._-]+$ ]] || exit 1
					[[ "$ALIAS" =~ ^https://([a-z0-9][a-z0-9-]*-pr${PR}-r${REPO_ID})\.preview\.pyrlyn\.dev$ ]] || exit 1
					[[ ${#BASH_REMATCH[1]} -le 63 ]] || exit 1
					[[ "$URL" =~ ^https://[a-z0-9]+\.pyrlyn-pr-r${REPO_ID}-p${PR}\.pages\.dev$ ]] || exit 1
					current_pr() {
					  current=$(gh api "repos/$GITHUB_REPOSITORY/pulls/$PR") || exit 1
					  jq -e --arg head "$HEAD" --arg repo "$GITHUB_REPOSITORY" --argjson pr "$PR" --argjson id "$REPO_ID" '
					    .number == $pr and .state == "open" and .head.sha == $head and
					    .head.repo.id == $id and .base.repo.id == $id and .base.repo.full_name == $repo and
					    .base.repo.private == false and .base.repo.visibility == "public"
					  ' <<<"$current" >/dev/null || { result=$?; [[ "$result" == 1 ]] && exit 0; exit "$result"; }
					}
					current_pr
					marker='<!-- pyrlyn-pages-preview -->'
					body=$(printf '%s\nCloudflare Pages preview: %s\n\nCommit: `%s` · [immutable deployment](%s)' "$marker" "$ALIAS" "$HEAD" "$URL")
					existing=$(gh api --paginate "repos/$GITHUB_REPOSITORY/issues/$PR/comments?per_page=100" --jq '.[] | select(.user.login == "github-actions[bot]" and (.body | startswith("<!-- pyrlyn-pages-preview -->"))) | .id' )
					existing=${existing%%$'\n'*}
					[[ -z "$existing" || "$existing" =~ ^[1-9][0-9]*$ ]] || exit 1
					current_pr
					if [[ -n "$existing" ]]; then
					  gh api --silent -X PATCH "repos/$GITHUB_REPOSITORY/issues/comments/$existing" -f body="$body"
					else
					  gh api --silent -X POST "repos/$GITHUB_REPOSITORY/issues/$PR/comments" -f body="$body"
					fi
					"""#
			}]
		}
	}
}
