#!/usr/bin/env python3
"""End-to-end test of scripts/generate-project.sh and the pipeline package on a small repository.

Needs cue on the path (`mise run check` provides it).
Run with: python3 -m unittest discover -s scripts
"""
from __future__ import annotations

import json
import subprocess
import tempfile
import unittest
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
SCRIPT = ROOT / "scripts/generate-project.sh"

MODULE = """\
module: "github.com/pyrlyn/example/ci@v0"
language: version: "v0.18.0"
deps: {
	"cue.dev/x/githubactions@v0": {
		v:       "v0.12.0"
		default: true
	}
	"github.com/pyrlyn/ci@v0": v: "v0.1.0"
}
"""
LOCAL_MODULE = f"""\
deps: {{
	"cue.dev/x/githubactions@v0": {{}}
	"github.com/pyrlyn/ci@v0": replaceWith: "{ROOT}"
}}
"""
PROJECT = """\
package ci

import (
	"github.com/pyrlyn/ci/pipeline"
	shared "github.com/pyrlyn/ci/steps"
)

pipeline.#Project

pins: own: {repo: "example/action", sha: "0123456789abcdef0123456789abcdef01234567", tag: "v1.2.3"}

workflows: "ci-command": pipeline.#CommandWorkflow

workflows: ci: {
	name: "CI"
	on: pull_request: types: pipeline.#PullRequestTypes
	concurrency: pipeline.#Concurrency
	jobs: (pipeline.#Jobs & {
		#private: @PRIVATE@
		in: {
			lint: {
				if:        pipeline.#NotDraft
				"runs-on": "ubuntu-latest"
				steps: [shared.#Checkout, {uses: pins.own.ref}]
			}
			generated: pipeline.#Generated & {#stopRun: true}
			linux: {
				needs:     "lint"
				"runs-on": "ubuntu-latest"
				steps: [{run: "true"}]
			}
			"manual-result": pipeline.#ManualResult & {needs: ["lint", "generated", "linux"]}
		}
	}).out
}
"""
RAN = "needs.runner.outputs.started == 'true'"


class GenerateProjectTest(unittest.TestCase):
    def setUp(self) -> None:
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.root = Path(tmp.name)
        self.cue = self.root / "ci/cue"
        (self.cue / "cue.mod").mkdir(parents=True)
        (self.cue / "cue.mod/module.cue").write_text(MODULE)
        (self.cue / "cue.mod/local-module.cue").write_text(LOCAL_MODULE)
        subprocess.run(["git", "init", "-q", self.root], check=True)

    def write(self, private: bool = False) -> None:
        text = PROJECT.replace("@PRIVATE@", str(private).lower())
        (self.cue / "ci.cue").write_text(text)

    def generate(self, mode: str) -> subprocess.CompletedProcess[str]:
        return subprocess.run(
            ["bash", SCRIPT, mode, self.cue], capture_output=True, text=True, check=False
        )

    def jobs(self) -> dict:
        out = subprocess.run(
            ["cue", "export", ".", "-e", "workflows.ci.jobs", "--out", "json"],
            cwd=self.cue, capture_output=True, text=True, check=True,
        )
        return json.loads(out.stdout)

    def test_check_fails_until_the_yaml_matches_its_source(self) -> None:
        self.write()
        workflow = self.root / ".github/workflows/ci.yml"

        self.assertEqual(self.generate("check").returncode, 1)
        self.assertFalse(workflow.exists(), "check must not write files")

        generated = self.generate("gen")
        self.assertEqual(generated.returncode, 0, generated.stderr)
        self.assertEqual(self.generate("check").returncode, 0)
        text = workflow.read_text()
        self.assertIn("actions/checkout@", text)
        self.assertIn("example/action@0123456789abcdef0123456789abcdef01234567 # v1.2.3", text)
        command = (self.root / ".github/workflows/ci-command.yml").read_text()
        self.assertIn("  # jactionlint ignore=dangerous-triggers\n  issue_comment:\n", command)

        workflow.write_text(text.replace("name: CI", "name: Edited"))
        self.assertEqual(self.generate("check").returncode, 1)

    def test_a_pin_that_the_shared_module_has_is_refused(self) -> None:
        self.write()
        source = self.cue / "ci.cue"
        source.write_text(source.read_text().replace("own", "checkout"))
        result = self.generate("gen")
        self.assertNotEqual(result.returncode, 0)
        self.assertIn("checkout", result.stderr)

    def test_public_repository_keeps_its_jobs_as_they_are(self) -> None:
        self.write()
        jobs = self.jobs()
        self.assertEqual(list(jobs), ["lint", "generated", "linux", "manual-result"])
        self.assertEqual(jobs["linux"]["needs"], "lint")
        self.assertNotIn("if", jobs["linux"])
        self.assertEqual(jobs["generated"]["permissions"]["actions"], "write")
        self.assertEqual(jobs["generated"]["steps"][-1]["if"], "failure()")
        # A repository may require a newer mise than the shared one; the check must still run.
        self.assertEqual(jobs["generated"]["env"]["MISE_NO_CONFIG"], "1")

    def test_private_repository_runs_nothing_without_a_runner(self) -> None:
        self.write(private=True)
        jobs = self.jobs()
        self.assertTrue(jobs["runner"]["continue-on-error"])
        for name in ("lint", "linux", "manual-result"):
            self.assertEqual(jobs[name]["needs"][0], "runner")
            self.assertTrue(jobs[name]["if"].startswith(RAN), jobs[name]["if"])
        self.assertEqual(jobs["linux"]["needs"], ["runner", "lint"])
        # Every other condition is wrapped, so that an `||` in it cannot let a job through.
        self.assertIn(f"{RAN} && (github.event_name != 'pull_request' ||", jobs["lint"]["if"])
        self.assertIn(f"{RAN} && (always() &&", jobs["manual-result"]["if"])


if __name__ == "__main__":
    unittest.main()
