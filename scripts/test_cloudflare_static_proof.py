"""Exercise the actual identity parser and pair guard embedded in shared CUE."""
from copy import deepcopy
from datetime import datetime, timedelta, timezone
import json
import os
from pathlib import Path
import re
import subprocess
import sys
import tempfile
import textwrap
import unittest

WORKFLOW = Path(__file__).resolve().parents[1] / ".github/workflows/cloudflare-static.yml"

def block(marker):
    data = WORKFLOW.read_text(encoding="utf-8")
    matches = re.findall(rf"(?m)^[ \t]*# {marker}_BEGIN\n([\s\S]*?)^[ \t]*# {marker}_END\n", data)
    assert len(matches) == 1, f"expected exactly one {marker} block"
    return textwrap.dedent(matches[0])

class ArtifactProofTests(unittest.TestCase):
    def setUp(self):
        self.commit = "a" * 40
        self.environ = dict(os.environ, GITHUB_SHA=self.commit, GITHUB_RUN_ID="200",
                            GITHUB_RUN_ATTEMPT="3", REPOSITORY_ID="100",
                            STATIC_ARTIFACT_ID="300", PROOF_ARTIFACT_ID="301")
        now = datetime.now(timezone.utc)
        self.started = now - timedelta(minutes=3)
        self.attempt = {"id": 200, "run_attempt": 3, "head_sha": self.commit,
                        "head_branch": "main", "event": "workflow_dispatch",
                        "repository": {"id": 100}, "head_repository": {"id": 100},
                        "run_started_at": self.started.isoformat()}
        self.static = self.artifact(300, "static-site", now)
        self.proof = self.artifact(301, "landing-proof", now)

    def artifact(self, artifact_id, prefix, now):
        return {"id": artifact_id, "name": f"{prefix}-{self.commit}-200-3",
                "expired": False, "expires_at": (now+timedelta(days=1)).isoformat(),
                "created_at": now.isoformat(), "size_in_bytes": 100,
                "digest": "sha256:" + "b"*64,
                "workflow_run": {"id": 200, "repository_id": 100,
                                 "head_repository_id": 100,
                                 "head_branch": "main", "head_sha": self.commit}}

    def evaluate(self, attempt=None, static=None, proof=None, env=None):
        with tempfile.TemporaryDirectory() as directory:
            for name, value in (("attempt.json", self.attempt if attempt is None else attempt),
                                ("static.json", self.static if static is None else static),
                                ("proof.json", self.proof if proof is None else proof)):
                (Path(directory)/name).write_text(json.dumps(value), encoding="utf-8")
            return subprocess.run([sys.executable, "-c", block("LANDING_ARTIFACT_IDENTITY")],
                                  cwd=directory, env=self.environ if env is None else env,
                                  capture_output=True, text=True)

    def test_valid_same_attempt_pair(self):
        self.assertEqual(self.evaluate().returncode, 0)

    def test_reject_wrong_run_repository_source_or_attempt(self):
        for key, replacement in [("id", 201), ("run_attempt", 2), ("head_sha", "c"*40),
                                 ("head_branch", "dev"), ("event", "pull_request"),
                                 ("repository", {"id": 101}), ("head_repository", {"id": 101})]:
            with self.subTest(field=key):
                value = deepcopy(self.attempt)
                value[key] = replacement
                self.assertNotEqual(self.evaluate(attempt=value).returncode, 0)

    def test_reject_wrong_artifact_name_id_expiry_digest_or_created_time(self):
        for key, replacement in [("id", 302), ("name", f"landing-proof-{self.commit}-200-2"),
                                 ("expired", True), ("expires_at", self.started.isoformat()),
                                 ("created_at", (self.started-timedelta(seconds=1)).isoformat()),
                                 ("created_at", "bad-date"), ("size_in_bytes", 0),
                                 ("digest", "sha256:incomplete")]:
            with self.subTest(field=key):
                value = deepcopy(self.proof)
                value[key] = replacement
                self.assertNotEqual(self.evaluate(proof=value).returncode, 0)

    def test_reject_wrong_artifact_source_identity(self):
        for key, replacement in [("id", 201), ("repository_id", 101), ("head_repository_id", 101),
                                 ("head_sha", "c"*40), ("head_branch", "dev")]:
            with self.subTest(field=key):
                value = deepcopy(self.static)
                value["workflow_run"][key] = replacement
                self.assertNotEqual(self.evaluate(static=value).returncode, 0)

    def test_reject_missing_metadata_fields(self):
        for field in ["digest", "workflow_run", "expires_at", "created_at"]:
            with self.subTest(field=field):
                value = deepcopy(self.proof)
                del value[field]
                self.assertNotEqual(self.evaluate(proof=value).returncode, 0)

    def test_reject_duplicate_or_malformed_ids(self):
        for invalid in ["300", "", "0", "3,4", "-1", "00", "$HOME", "1"*20]:
            with self.subTest(invalid=invalid):
                env = dict(self.environ, PROOF_ARTIFACT_ID=invalid)
                self.assertNotEqual(self.evaluate(env=env).returncode, 0)

    def pair(self, required, static, proof):
        result = subprocess.run(["bash", "-eu", "-c", block("LANDING_PROOF_PAIR")],
                                env=dict(os.environ, PROOF_REQUIRED=required,
                                         STATIC_ARTIFACT_ID=static, PROOF_ARTIFACT_ID=proof),
                                capture_output=True, text=True)
        return result.returncode == 0

    def test_legacy_and_explicit_proof_mode_only(self):
        self.assertTrue(self.pair("false", "", ""))
        self.assertTrue(self.pair("true", "300", "301"))
        for values in [("true", "", ""), ("true", "300", ""), ("true", "", "301"),
                       ("true", "300", "300"), ("true", "3,4", "301"),
                       ("false", "300", "301"), ("false", "", "301"),
                       ("invalid", "", "")]:
            with self.subTest(values=values):
                self.assertFalse(self.pair(*values))

    def test_legacy_omitted_inputs_and_explicit_empty_mode(self):
        env = dict(os.environ)
        for key in ["PROOF_REQUIRED", "STATIC_ARTIFACT_ID", "PROOF_ARTIFACT_ID"]:
            env.pop(key, None)
        self.assertEqual(subprocess.run(["bash", "-eu", "-c", block("LANDING_PROOF_PAIR")],
                                        env=env, capture_output=True).returncode, 0)
        self.assertFalse(self.pair("", "", ""))

    def test_proof_artifact_only_single_regular_bounded_file(self):
        for scenario in ["valid", "empty", "extra", "wrong-name", "directory", "symlink", "oversized", "root-symlink"]:
            with self.subTest(scenario=scenario), tempfile.TemporaryDirectory() as directory:
                root = Path(directory) / "proof"
                if scenario == "root-symlink":
                    other = Path(directory) / "other"
                    other.mkdir()
                    root.symlink_to(other, target_is_directory=True)
                else:
                    root.mkdir()
                    path = root / "landing-proof.json"
                    if scenario == "directory":
                        path.mkdir()
                    elif scenario == "symlink":
                        target = Path(directory) / "target"
                        target.write_text("{}")
                        path.symlink_to(target)
                    elif scenario == "oversized":
                        with path.open("wb") as handle:
                            handle.truncate(16 * 1024 * 1024 + 1)
                    elif scenario == "wrong-name":
                        (root/"other.json").write_text("{}")
                    elif scenario == "empty":
                        path.touch()
                    else:
                        path.write_text("{}")
                        if scenario == "extra":
                            (root/"another.txt").write_text("unexpected")
                result = subprocess.run([sys.executable, "-c", block("LANDING_PROOF_FILE")],
                                        cwd=directory, capture_output=True)
                self.assertEqual(result.returncode == 0, scenario == "valid")

    def test_workflow_gates_and_trusted_verifier_order(self):
        text = WORKFLOW.read_text(encoding="utf-8")
        self.assertLess(text.index("Validate exact landing artifact identities"), text.index("Download the exact checked landing artifact"))
        self.assertLess(text.index("Verify landing proof against the exact downloaded asset tree"), text.index("Upload version; promote only in production mode"))
        self.assertIn("https://github.com/pyrlyn/landing-kit.git", text)
        self.assertNotIn("uses: actions/checkout@", text)
        self.assertIn("GIT_TERMINAL_PROMPT=0", text)
        self.assertIn("GIT_CONFIG_GLOBAL=/dev/null", text)
        self.assertIn("-c credential.helper=", text)
        self.assertIn("--no-tags --no-recurse-submodules", text)
        self.assertIn("rev-parse 'HEAD^{tree}'", text)
        self.assertIn("bin/landing-kit.mjs", text)
        self.assertIn("digest-mismatch: error", text)
        self.assertIn("permissions:\n      actions: read", text)

if __name__ == "__main__":
    unittest.main()
