#!/usr/bin/env python3
"""Exercise the generated Pages artifact readiness gate without network or sleeps."""
from __future__ import annotations

import json
import os
import subprocess
import tempfile
import unittest
from pathlib import Path

WORKFLOW = Path(__file__).resolve().parents[1] / ".github/workflows/website.yml"
SHA = "a" * 40


def readiness_script() -> str:
    lines = WORKFLOW.read_text().splitlines()
    start = lines.index("      - name: Wait for uploaded Pages artifact")
    run = lines.index("        run: |-", start) + 1
    end = next(i for i in range(run, len(lines)) if lines[i].startswith("      - name:"))
    return "\n".join(line[10:] for line in lines[run:end]) + "\n"


def artifact(**changes: object) -> dict:
    return {
        "id": 41, "name": "github-pages-2",
        "size_in_bytes": 100, "expired": False,
        "workflow_run": {"id": 20, "head_sha": SHA},
        **changes,
    }


class PagesArtifactTest(unittest.TestCase):
    def invoke(self, responses: list[dict], **overrides: str) -> tuple[subprocess.CompletedProcess[str], list[str], list[str]]:
        with tempfile.TemporaryDirectory() as temp:
            root = Path(temp)
            (root / "responses.json").write_text(json.dumps(responses))
            curl = root / "curl"
            curl.write_text("""#!/usr/bin/env python3
import json, os, pathlib, sys
root = pathlib.Path(os.environ["FIXTURE_ROOT"])
arg = sys.argv[1:]
assert "--header" in arg and "@-" in arg
assert sys.stdin.read() == "Authorization: Bearer fixture-token\\n"
assert arg[-1] == "https://api.github.com/repos/pyrlyn/test/actions/runs/20/artifacts?name=github-pages-2&per_page=100"
calls = root / "calls"
with calls.open("a") as log: log.write("GET\\n")
responses = json.loads((root / "responses.json").read_text())
record = responses.pop(0)
(root / "responses.json").write_text(json.dumps(responses))
if record.get("transport_error"): raise SystemExit(28)
pathlib.Path(arg[arg.index("--output")+1]).write_text(json.dumps(record.get("body", {})))
print(record["status"], end="")
""")
            curl.chmod(0o755)
            sleep = root / "sleep"
            sleep.write_text('#!/bin/sh\nprintf "%s\\n" "$1" >> "$FIXTURE_ROOT/sleeps"\n')
            sleep.chmod(0o755)
            env = {**os.environ, "PATH": f"{root}{os.pathsep}{os.environ['PATH']}",
                   "FIXTURE_ROOT": str(root), "GH_TOKEN": "fixture-token",
                   "ARTIFACT_ID": "41", "ARTIFACT_NAME": "github-pages-2",
                   "GITHUB_RUN_ID": "20", "GITHUB_RUN_ATTEMPT": "2", "GITHUB_SHA": SHA,
                   "GITHUB_API_URL": "https://api.github.com", "GITHUB_REPOSITORY": "pyrlyn/test",
                   **overrides}
            result = subprocess.run(["bash", "-c", readiness_script()], env=env, text=True, capture_output=True)
            calls = (root / "calls").read_text().splitlines() if (root / "calls").exists() else []
            sleeps = (root / "sleeps").read_text().splitlines() if (root / "sleeps").exists() else []
            self.assertNotIn("fixture-token", result.stdout + result.stderr)
            return result, calls, sleeps

    @staticmethod
    def found(*items: dict) -> dict:
        return {"status": 200, "body": {"total_count": len(items), "artifacts": items}}

    def test_eventual_visibility_and_grace(self) -> None:
        result, calls, sleeps = self.invoke([
            {"status": 404}, {"transport_error": True}, self.found(),
            {"status": 429}, {"status": 502}, self.found(artifact())])
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual(len(calls), 6)
        self.assertEqual(sleeps, ["5"] * 5 + ["10"])

    def test_wrong_duplicate_expired_or_wrong_commit_fail_closed(self) -> None:
        cases = [self.found(artifact(id=42)), self.found(artifact(name="github-pages-1")),
                 self.found(artifact(), artifact(id=42)), self.found(artifact(expired=True)),
                 self.found(artifact(size_in_bytes=0)),
                 self.found(artifact(workflow_run={"id": 21, "head_sha": SHA})),
                 self.found(artifact(workflow_run={"id": 20, "head_sha": "b"*40}))]
        for response in cases:
            with self.subTest(response=response):
                result, calls, sleeps = self.invoke([response])
                self.assertNotEqual(result.returncode, 0)
                self.assertEqual(len(calls), 1)
                self.assertEqual(sleeps, [])

    def test_permission_denied_and_timeout(self) -> None:
        for status in (401,403):
            result, calls, sleeps = self.invoke([{"status": status}])
            self.assertNotEqual(result.returncode, 0)
            self.assertEqual(len(calls), 1)
            self.assertEqual(sleeps, [])
        result, calls, sleeps = self.invoke([self.found()] * 8)
        self.assertNotEqual(result.returncode, 0)
        self.assertEqual(len(calls), 8)
        self.assertEqual(sleeps, ["5"] * 7)

    def test_invalid_identity_never_calls_api(self) -> None:
        for overrides in ({"ARTIFACT_ID": ""}, {"ARTIFACT_NAME": "github-pages-1"},
                          {"GH_TOKEN": ""}, {"GITHUB_SHA": "bad"}):
            result, calls, sleeps = self.invoke([], **overrides)
            self.assertNotEqual(result.returncode, 0)
            self.assertEqual(calls, [])
            self.assertEqual(sleeps, [])

    def test_upload_wait_and_deploy_share_attempt_name(self) -> None:
        yaml = WORKFLOW.read_text()
        self.assertIn('name: github-pages-${{ github.run_attempt }}', yaml)
        self.assertIn('ARTIFACT_NAME: github-pages-${{ github.run_attempt }}', yaml)
        self.assertIn('artifact_name: github-pages-${{ github.run_attempt }}', yaml)
        self.assertIn('ARTIFACT_ID: ${{ steps.pages-artifact.outputs.artifact_id }}', yaml)
        self.assertIn('actions: read', yaml)


if __name__ == "__main__":
    unittest.main()
