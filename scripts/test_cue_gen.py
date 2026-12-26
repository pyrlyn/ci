#!/usr/bin/env python3
"""Regression tests for scripts/cue-gen.sh. They need no cue: a stub stands in for it.

Run with: python3 -m unittest discover -s scripts
"""
from __future__ import annotations

import os
import shutil
import subprocess
import tempfile
import unittest
from pathlib import Path

SCRIPT = Path(__file__).with_name("cue-gen.sh")
USAGE_EXIT_CODE = 2
COMMITTED = "name: committed\n"


class CueGenTest(unittest.TestCase):
    def test_unknown_mode_is_refused_before_anything_is_generated(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            for folder in ("scripts", "steps", "workflows", ".github/workflows", "bin"):
                (root / folder).mkdir(parents=True)
            script = shutil.copy(SCRIPT, root / "scripts")
            shutil.copy(SCRIPT.with_name("annotate-action-pins.py"), root / "scripts")
            workflow = root / ".github/workflows/ci.yml"
            workflow.write_text(COMMITTED)
            called = root / "cue-called"
            cue = root / "bin/cue"
            cue.write_text(f'#!/bin/sh\ntouch "{called}"\necho "{{}}"\n')
            cue.chmod(0o755)

            result = subprocess.run(
                ["bash", str(script), "bogus"],
                env={**os.environ, "PATH": f"{root / 'bin'}{os.pathsep}{os.environ['PATH']}"},
                capture_output=True,
                text=True,
            )

            self.assertEqual(result.returncode, USAGE_EXIT_CODE)
            self.assertIn("usage:", result.stderr)
            self.assertFalse(called.exists())
            self.assertEqual(workflow.read_text(), COMMITTED)


if __name__ == "__main__":
    unittest.main()
