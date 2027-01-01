#!/usr/bin/env python3
"""Execute generated preview steps with synthetic git and API fixtures."""
from __future__ import annotations

import json
import os
from pathlib import Path
import subprocess
import tempfile
import unittest

WORKFLOW = Path(__file__).resolve().parents[1] / ".github/workflows/website-preview.yml"


def script(name: str) -> str:
    lines = WORKFLOW.read_text().splitlines()
    start = lines.index("      - name: " + name)
    first = lines.index("        run: |-", start) + 1
    end = next((i for i in range(first, len(lines)) if lines[i] and not lines[i].startswith("          ")), len(lines))
    return "\n".join(line[10:] for line in lines[first:end]) + "\n"


class PreviewTest(unittest.TestCase):
    def setUp(self) -> None:
        self.temp = tempfile.TemporaryDirectory()
        self.addCleanup(self.temp.cleanup)
        self.root = Path(self.temp.name)
        self.repo = self.root / "repo"
        self.repo.mkdir()
        self.env = {**os.environ, "RUNNER_TEMP": str(self.root),
                    "GITHUB_REPOSITORY": "pyrlyn/test", "GITHUB_OUTPUT": str(self.root / "out"),
                    "GITHUB_STEP_SUMMARY": str(self.root / "summary"),
                    "EXTRA_PATHS": "[]", "ACCOUNT_ID": "a" * 32, "ARTIFACT_ID": "123",
                    "GITHUB_EVENT_PATH": str(self.root / "event.json")}
        self.git("init", "-q")
        self.git("config", "user.name", "Fixture")
        self.git("config", "user.email", "fixture@example.invalid")
        self.write("website/site.json", '{"version":"v1.4.0"}')
        self.write("docs/home.md", "# Home")
        self.write("docs/ru/ignore.md", "# Ignore")
        self.write("src/main.txt", "source")
        self.write("README.md", "Readme")
        self.git("add", ".")
        self.git("commit", "-qm", "fixture")
        self.base = self.git("rev-parse", "HEAD")

    def git(self, *args: str) -> str:
        return subprocess.check_output(["git", *args], cwd=self.repo, text=True, stderr=subprocess.STDOUT).strip()

    def write(self, path: str, content: str) -> None:
        file = self.repo / path
        file.parent.mkdir(parents=True, exist_ok=True)
        file.write_text(content)

    def step(self, name: str) -> subprocess.CompletedProcess[str]:
        return subprocess.run(["bash", "-c", script(name)], cwd=self.repo, env=self.env, capture_output=True, text=True, timeout=45)

    def check_changes(self, expected: bool) -> None:
        self.git("add", "-A")
        self.git("commit", "-qm", "change")
        self.env.update(BASE=self.base, HEAD=self.git("rev-parse", "HEAD"))
        result = self.step("Detect website inputs")
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertIn(f"changed={str(expected).lower()}", (self.root / "out").read_text())

    def test_code_only(self) -> None:
        self.write("src/main.txt", "updated")
        self.check_changes(False)

    def test_docs_only(self) -> None:
        self.write("docs/home.md", "# Changed")
        self.check_changes(True)

    def test_website_only(self) -> None:
        self.write("website/build.mjs", "// Changed")
        self.check_changes(True)

    def test_pin(self) -> None:
        self.write("website/site.json", '{"version":"v1.4.1"}')
        self.check_changes(True)

    def test_delete(self) -> None:
        (self.repo / "docs/home.md").unlink()
        self.check_changes(True)

    def test_rename_outside_docs(self) -> None:
        self.git("mv", "docs/home.md", "src/home.md")
        self.check_changes(True)

    def test_ignored_docs(self) -> None:
        self.write("docs/ru/ignore.md", "Translated")
        self.check_changes(False)

    def test_root_readme(self) -> None:
        self.write("README.md", "New description")
        self.check_changes(True)

    def test_logo_default(self) -> None:
        self.write("assets/logo.svg", "<svg/>")
        self.check_changes(True)

    def test_logo_override(self) -> None:
        self.write("website/site.json", '{"version":"v1.4.0","logo":"branding/icon.svg"}')
        self.write("branding/icon.svg", "<svg/>")
        self.git("add", ".")
        self.git("commit", "-qm", "logo")
        self.base = self.git("rev-parse", "HEAD")
        self.write("branding/icon.svg", "<svg>changed</svg>")
        self.check_changes(True)

    def test_extra_dependency(self) -> None:
        self.env["EXTRA_PATHS"] = '["scripts/install.sh"]'
        self.write("scripts/install.sh", "#!/bin/sh")
        self.check_changes(True)

    def test_vault_presence(self) -> None:
        self.write(".obsidian/config.json", "{}")
        self.check_changes(True)

    def test_exact_artifact_identity(self) -> None:
        fixture = {"id": 123, "name": "pages-preview-" + "b"*40 + "-1",
                   "expired": False, "size_in_bytes": 10,
                   "workflow_run": {"id": 99, "head_sha": "b"*40,
                                    "repository_id": 42, "head_repository_id": 42}}
        tools = self.root / "bin"
        tools.mkdir()
        gh = tools / "gh"
        gh.write_text("#!/usr/bin/env python3\nimport os\nprint(os.environ['FIXTURE_ARTIFACT'])\n")
        gh.chmod(0o755)
        self.env.update(PATH=str(tools)+os.pathsep+self.env["PATH"],
                        HEAD="b"*40, GITHUB_RUN_ATTEMPT="1", GITHUB_RUN_ID="99", GITHUB_SHA="c"*40,
                        REPO_ID="42")
        self.env["FIXTURE_ARTIFACT"] = json.dumps({"total_count": 1, "artifacts": [fixture]})
        result = self.step("Verify same-run artifact identity")
        self.assertEqual(result.returncode, 0, result.stderr)
        for key, value in (("id", 124), ("name", "wrong"), ("expired", True), ("size_in_bytes", 0)):
            self.env["FIXTURE_ARTIFACT"] = json.dumps({"total_count": 1, "artifacts": [{**fixture, key: value}]})
            self.assertNotEqual(self.step("Verify same-run artifact identity").returncode, 0)
        for key, value in (("id", 100), ("head_sha", "c"*40), ("repository_id", 43),
                           ("head_repository_id", 43), ("repository_id", None), ("head_repository_id", None)):
            self.env["FIXTURE_ARTIFACT"] = json.dumps({"total_count": 1, "artifacts": [
                {**fixture, "workflow_run": {**fixture["workflow_run"], key: value}}]})
            self.assertNotEqual(self.step("Verify same-run artifact identity").returncode, 0)
        self.env["FIXTURE_ARTIFACT"] = json.dumps({"total_count": 2, "artifacts": [fixture, fixture]})
        self.assertNotEqual(self.step("Verify same-run artifact identity").returncode, 0)

    def test_static_assets_reject_executable_server_config(self) -> None:
        step = self.step("Prepare isolated static directory")
        self.assertEqual(step.returncode, 0, step.stderr)
        site = self.root / "pages-preview/site"
        site.mkdir()
        (site / "index.html").write_text("fixture")
        self.assertEqual(self.step("Validate static-only assets").returncode, 0)
        for bad in ("_worker.js", "_routes.json", "functions", "wrangler.toml", ".env"):
            with self.subTest(bad=bad):
                (site / bad).write_text("no")
                self.assertNotEqual(self.step("Validate static-only assets").returncode, 0)
                (site / bad).unlink()
        (site / "link").symlink_to(site / "index.html")
        self.assertNotEqual(self.step("Validate static-only assets").returncode, 0)

    def fixture_broker(self, *, wrong_head=False, wrong_html=False, invalid_asset=False, wrong_alias="", wrong_project=False, wrong_final_alias="", alias="test-pr7-r42.preview.pyrlyn.dev"):
        self.env.update(HEAD="b"*40, PR="7", REPO_ID="42",
                        FIXTURE_ALIAS=alias, FIXTURE_WRONG_ALIAS=wrong_alias, FIXTURE_WRONG_PROJECT=str(int(wrong_project)),
                        FIXTURE_WRONG_FINAL_ALIAS=wrong_final_alias,
                        ACTIONS_ID_TOKEN_REQUEST_URL="https://fixture-idp.invalid/token?api-version=1",
                        ACTIONS_ID_TOKEN_REQUEST_TOKEN="fixture-request",
                        FIXTURE_WRONG_HEAD=str(int(wrong_head)),
                        FIXTURE_WRONG_HTML=str(int(wrong_html)),
                        FIXTURE_BAD_ASSET=str(int(invalid_asset)),
                        FIXTURE_CALLS=str(self.root / "calls"))
        tools = self.root / "mock"
        tools.mkdir()
        self.env["PYTHONPATH"] = str(tools)
        (tools / "sitecustomize.py").write_text("""import io,json,os,urllib.request
class Opener:
    def open(self,request,timeout):
        url=request.full_url
        body=json.loads(request.data) if request.data else None
        with open(os.environ['FIXTURE_CALLS'],'a') as f:
            print(json.dumps({'url':url,'operation':body.get('operation') if isinstance(body,dict) else None}),file=f)
        if url.startswith('https://fixture-idp.invalid/token?'):
            assert 'audience=https%3A%2F%2Fpyrlyn-preview-broker.listepo.workers.dev' in url
            result={'value':'fixture-oidc'}
        elif url=='https://pyrlyn-preview-broker.listepo.workers.dev/v1/preview':
            assert request.headers['Authorization']=='Bearer fixture-oidc'
            assert body['pr']==7 and body['head']=='b'*40
            op=body['operation']
            if op=='prepare':
                result={'project':('pyrlyn-pr-r43-p7' if os.environ['FIXTURE_WRONG_PROJECT']=='1' else 'pyrlyn-pr-r42-p7'),'hostname':os.environ['FIXTURE_WRONG_ALIAS'] or os.environ['FIXTURE_ALIAS'],'lease':'fixture-lease','uploadToken':'fixture-upload'}
            elif op=='finalize':
                assert body['lease']=='fixture-lease' and '/index.html' in body['manifest']
                result={'status':'active','hostname':os.environ['FIXTURE_WRONG_FINAL_ALIAS'] or os.environ['FIXTURE_ALIAS'],'url':'https://abcd.pyrlyn-pr-r42-p7.pages.dev','head':('c' if os.environ['FIXTURE_WRONG_HEAD']=='1' else 'b')*40}
            elif op=='cleanup':
                result={'status':'deleted'}
            else: raise AssertionError(op)
        elif url.startswith('https://api.cloudflare.com/client/v4/pages/assets/'):
            assert request.headers['Authorization']=='Bearer fixture-upload'
            if url.endswith('/check-missing'):
                result={'success':True,'result':['bad'] if os.environ['FIXTURE_BAD_ASSET']=='1' else body['hashes']}
            elif url.endswith('/upload'):
                assert all(x['base64'] and x['metadata']['contentType'] for x in body)
                result={'success':True,'result':{'successful_key_count':len(body),'unsuccessful_keys':[]}}
            elif url.endswith('/upsert-hashes'):
                result={'success':True}
            else: raise AssertionError(url)
        elif url=='https://'+os.environ['FIXTURE_ALIAS']+'/':
            response=io.BytesIO(b'wrong' if os.environ['FIXTURE_WRONG_HTML']=='1' else b'fixture')
            response.status=200
            return response
        else: raise AssertionError("Unexpected network target: "+url)
        return io.BytesIO(json.dumps(result).encode())
urllib.request.build_opener=lambda *args:Opener()
""")
        (self.root / "pages-preview/site").mkdir(parents=True)
        (self.root / "pages-preview/site/index.html").write_text("fixture")

    def test_actual_generated_broker_upload_and_live_check(self):
        self.fixture_broker()
        result=self.step("Upload and publish via trusted broker")
        self.assertEqual(result.returncode,0,result.stderr)
        self.assertIn("alias=https://test-pr7-r42.preview.pyrlyn.dev",(self.root / "out").read_text())
        calls=(self.root / "calls").read_text()
        self.assertIn("check-missing",calls)
        self.assertIn("upsert-hashes",calls)
        self.assertIn("finalize",calls)

    def test_actual_generated_broker_accepts_linked_issue_alias(self):
        alias="test-issue123-pr7-r42.preview.pyrlyn.dev"
        self.fixture_broker(alias=alias)
        result=self.step("Upload and publish via trusted broker")
        self.assertEqual(result.returncode,0,result.stderr)
        self.assertIn("alias=https://"+alias,(self.root / "out").read_text())

    def test_actual_generated_cleanup_no_asset_upload(self):
        self.fixture_broker()
        result=self.step("Remove closed PR preview")
        self.assertEqual(result.returncode,0,result.stderr)
        self.assertIn("deleted",(self.root / "summary").read_text())
        calls=(self.root / "calls").read_text()
        self.assertIn("cleanup",calls)
        self.assertNotIn("/pages/assets",calls)

    def test_generated_uploader_rejects_bad_asset_result(self):
        self.fixture_broker(invalid_asset=True)
        self.assertNotEqual(self.step("Upload and publish via trusted broker").returncode,0)
        self.assertNotIn("finalize",(self.root / "calls").read_text())

    def test_generated_uploader_rejects_stale_head(self):
        self.fixture_broker(wrong_head=True)
        self.assertNotEqual(self.step("Upload and publish via trusted broker").returncode,0)
        self.assertFalse((self.root / "out").exists())

    def test_generated_uploader_rejects_wrong_live_bytes(self):
        self.fixture_broker(wrong_html=True)
        self.assertNotEqual(self.step("Upload and publish via trusted broker").returncode,0)
        self.assertFalse((self.root / "out").exists())

    def test_generated_uploader_rejects_first_level_alias_before_upload(self):
        self.fixture_broker(wrong_alias="test-pr7-r42.pyrlyn.dev")
        self.assertNotEqual(self.step("Upload and publish via trusted broker").returncode, 0)
        self.assertNotIn("/pages/assets", (self.root / "calls").read_text())

    def test_generated_uploader_rejects_wrong_project_before_upload(self):
        self.fixture_broker(wrong_project=True)
        self.assertNotEqual(self.step("Upload and publish via trusted broker").returncode, 0)
        self.assertNotIn("/pages/assets", (self.root / "calls").read_text())

    def test_generated_uploader_rejects_changed_alias_after_finalize(self):
        self.fixture_broker(wrong_final_alias="different-pr7-r42.preview.pyrlyn.dev")
        self.assertNotEqual(self.step("Upload and publish via trusted broker").returncode, 0)
        self.assertFalse((self.root / "out").exists())

    def test_no_privileged_checkout_or_fork(self) -> None:
        source = WORKFLOW.read_text()
        deploy = source.split("  deploy:", 1)[1]
        self.assertNotIn("actions/checkout@", deploy)
        self.assertNotIn("pull_request_target", source)
        self.assertIn("github.event.repository.visibility == 'public'", source)
        self.assertIn("github.event.pull_request.head.repo.id == github.event.repository.id", source)
        self.assertIn('"cancel-in-progress": false', (WORKFLOW.parents[2] / "templates/website-preview.cue.example").read_text())
        self.assertNotIn("CLOUDFLARE_API_TOKEN", source)
        self.assertNotIn("CLOUDFLARE_DNS_TOKEN", source)
        self.assertIn("github.event.action == 'closed'", source)
        self.assertIn("github.event.action != 'closed'", source)
        self.assertNotIn("secrets.", source.split("  deploy:", 1)[0])


if __name__ == "__main__":
    unittest.main()
