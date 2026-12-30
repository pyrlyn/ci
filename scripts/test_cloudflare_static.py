#!/usr/bin/env python3
"""Test generated reusable deployment shell blocks without Cloudflare credentials."""
from __future__ import annotations

import json
import os
from pathlib import Path
import subprocess
import tempfile
import unittest

WORKFLOW = Path(__file__).resolve().parents[1] / ".github/workflows/cloudflare-static.yml"
VERSION = "00000000-1111-2222-3333-444444444444"


def script(name: str) -> str:
    lines = WORKFLOW.read_text().splitlines()
    start = lines.index("      - name: " + name)
    run = lines.index("        run: |-", start) + 1
    end = next((i for i in range(run, len(lines)) if lines[i] and not lines[i].startswith("          ")), len(lines))
    return "\n".join(line[10:] for line in lines[run:end]) + "\n"


class CloudflareStaticTest(unittest.TestCase):
    def setUp(self) -> None:
        self.temp = tempfile.TemporaryDirectory()
        self.addCleanup(self.temp.cleanup)
        self.root = Path(self.temp.name)
        self.env = {**os.environ, "RUNNER_TEMP": str(self.root), "WORKER_NAME": "test-site",
                    "ACCOUNT_ID": "a" * 32, "MODE": "preview", "GITHUB_STEP_SUMMARY": str(self.root / "summary"),
                    "COMMIT": "b" * 40, "CLOUDFLARE_API_TOKEN": "fixture-not-secret"}

    def run_step(self, name: str) -> subprocess.CompletedProcess[str]:
        return subprocess.run(["bash", "-c", script(name)], env=self.env, text=True, capture_output=True)

    def make_site(self) -> Path:
        self.assertEqual(self.run_step("Validate deployment target").returncode, 0)
        site = self.root / "cloudflare-static" / "site"
        site.mkdir()
        (site / "index.html").write_text("test")
        return site

    def test_invalid_target(self) -> None:
        for key, value in (("MODE", "other"), ("WORKER_NAME", "bad/name"), ("ACCOUNT_ID", "bad")):
            with self.subTest(key=key):
                previous = self.env[key]
                self.env[key] = value
                self.assertNotEqual(self.run_step("Validate deployment target").returncode, 0)
                self.env[key] = previous

    def test_static_config_and_asset_validation(self) -> None:
        site = self.make_site()
        self.assertEqual(self.run_step("Validate assets and write isolated configuration").returncode, 0)
        config = json.loads((site.parent / "wrangler.json").read_text())
        self.assertEqual(config["assets"]["not_found_handling"], "404-page")
        self.assertEqual(config["assets"]["html_handling"], "auto-trailing-slash")
        self.assertNotIn("main", config)
        self.assertNotIn("routes", config)
        (site / ".env").write_text("not deployable")
        self.assertNotEqual(self.run_step("Validate assets and write isolated configuration").returncode, 0)
        (site / ".env").unlink()
        (site / "link").symlink_to(site / "index.html")
        self.assertNotEqual(self.run_step("Validate assets and write isolated configuration").returncode, 0)

    def test_preview_and_production(self) -> None:
        site = self.make_site()
        bin_dir = site.parent / "tools/node_modules/.bin"
        bin_dir.mkdir(parents=True)
        wrangler = bin_dir / "wrangler"
        log = self.root / "wrangler-log"
        self.env["TEST_LOG"] = str(log)
        wrangler.write_text("#!/bin/bash\nset -eu\nprintf '%s\\n' \"$*\" >> \"$TEST_LOG\"\n"
                            "if [[ $2 == upload ]]; then\n"
                            f"printf '%s\\n' '{json.dumps({'type': 'version-upload', 'worker_name': 'test-site', 'version_id': VERSION})}' > \"$WRANGLER_OUTPUT_FILE_PATH\"\nfi\n")
        wrangler.chmod(0o755)
        step = "Upload version; promote only in production mode"
        self.assertEqual(self.run_step(step).returncode, 0)
        self.assertEqual(len(log.read_text().splitlines()), 1)
        self.env["MODE"] = "production"
        self.assertEqual(self.run_step(step).returncode, 0)
        self.assertIn(f"versions deploy {VERSION}@100% --yes", log.read_text())


if __name__ == "__main__":
    unittest.main()
