#!/usr/bin/env python3
"""Exercise the generated CI reporter without credentials or network access."""

from __future__ import annotations

import json
import os
from pathlib import Path
import subprocess
import tempfile
import unittest


WORKFLOW = Path(__file__).resolve().parents[1] / ".github/workflows/ci-report.yml"


def reporter_script() -> str:
    """Extract the single generated run block, retaining its Bash indentation."""
    lines = WORKFLOW.read_text().splitlines()
    marker = "        run: |-"
    if lines.count(marker) != 1:
        raise AssertionError("Expected exactly one generated reporter run block")
    script: list[str] = []
    for line in lines[lines.index(marker) + 1 :]:
        if line and not line.startswith("          "):
            break
        script.append(line[10:])
    return "\n".join(script) + "\n"


class ReporterTest(unittest.TestCase):
    def report(self, needs: str, jobs: tuple[str, ...] = ("build", "test")) -> dict:
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            log = root / "statuses.jsonl"
            # Mock only gh; run the actual generated shell script and real jq.
            gh = root / "gh"
            gh.write_text(
                "#!/usr/bin/env python3\n"
                "import json, os, sys\n"
                "assert sys.argv[1:5] == ['api', '--silent', '-X', 'POST']\n"
                "assert sys.argv[5] == 'repos/example/ci/statuses/deadbeef'\n"
                "fields = sys.argv[6:]\n"
                "assert fields[::2] == ['-f'] * 4\n"
                "status = dict(field.split('=', 1) for field in fields[1::2])\n"
                "with open(os.environ['GH_CAPTURE'], 'a') as log:\n"
                "    log.write(json.dumps(status) + '\\n')\n"
            )
            gh.chmod(0o700)
            env = {
                "PATH": f"{root}{os.pathsep}{os.environ['PATH']}",
                "GH_CAPTURE": str(log),
                "REPO": "example/ci",
                "SHA": "deadbeef",
                "RUN_URL": "https://github.com/example/ci/actions/runs/1",
                "WORKFLOW_REF": "example/ci/.github/workflows/ci.yml@refs/heads/feature",
                "NEEDS": needs,
                "REQUIRED": "\n".join(f"required / {job}={job}" for job in jobs),
            }
            result = subprocess.run(
                ["bash", "-c", reporter_script()],
                env=env,
                capture_output=True,
                text=True,
                timeout=15,
            )
            self.assertEqual(result.returncode, 0, result.stderr)
            posts = [json.loads(line) for line in log.read_text().splitlines()]
            self.assertEqual(len(posts), 1 + len(jobs))
            self.assertTrue(all(post["target_url"] == env["RUN_URL"] for post in posts))
            return {post["context"]: post for post in posts}

    def assert_result(
        self, needs: str, overall: str, build: str, test: str, description: str
    ) -> None:
        posts = self.report(needs)
        self.assertEqual(posts["run ci / ci.yml"]["state"], overall)
        self.assertIn(description, posts["run ci / ci.yml"]["description"])
        self.assertEqual(posts["required / build"]["state"], build)
        self.assertEqual(posts["required / test"]["state"], test)

    def test_success_and_intentional_skip(self) -> None:
        for result in ("success", "skipped"):
            with self.subTest(result=result):
                self.assert_result(
                    json.dumps({"build": {"result": "success"}, "test": {"result": result}}),
                    "success", "success", "success", "passed",
                )

    def test_unsuccessful_and_unknown_jobs_never_report_success(self) -> None:
        for result in ("failure", "cancelled", "abandoned", "unexpected"):
            with self.subTest(result=result):
                self.assert_result(
                    json.dumps({"build": {"result": "success"}, "test": {"result": result}}),
                    "failure", "success", "failure", "test",
                )

    def test_skipped_required_check_after_failure_is_not_success(self) -> None:
        self.assert_result(
            '{"build":{"result":"failure"},"test":{"result":"skipped"}}',
            "failure", "failure", "failure", "build",
        )

    def test_all_skipped(self) -> None:
        self.assert_result(
            '{"build":{"result":"skipped"},"test":{"result":"skipped"}}',
            "failure", "failure", "failure", "No jobs passed",
        )

    def test_invalid_inputs_report_failure_for_every_required_check(self) -> None:
        for needs in (
            "{}",
            "",
            "not json",
            '{} {"build":{"result":"success"}}',
            '{"build":{"result":"success"},"":{"result":"abandoned"}}',
            "[]",
            "null",
            '{"build":{"result":"success"},"test":{}}',
            '{"build":{"result":"success"},"test":{"result":null}}',
            '{"build":{"result":"success"},"test":{"result":true}}',
            '{"build":{"result":"success"},"test":"skipped"}',
        ):
            with self.subTest(needs=needs):
                self.assert_result(
                    needs, "failure", "failure", "failure", "Invalid or empty"
                )


if __name__ == "__main__":
    unittest.main()
