#!/usr/bin/env python3
"""Regression tests for scripts/annotate-action-pins.py.

Run with: python3 -m unittest discover -s scripts
"""
from __future__ import annotations

import importlib.util
import unittest
from pathlib import Path

_SPEC = importlib.util.spec_from_file_location(
    "annotate_action_pins", Path(__file__).with_name("annotate-action-pins.py")
)
assert _SPEC is not None and _SPEC.loader is not None
annotate_action_pins = importlib.util.module_from_spec(_SPEC)
_SPEC.loader.exec_module(annotate_action_pins)

CHECKOUT_SHA = "3d3c42e5aac5ba805825da76410c181273ba90b1"
MISE_SHA = "3277a0f272901982804abc53abd93520db809be4"
PINS = {
    "checkout": {"repo": "actions/checkout", "sha": CHECKOUT_SHA, "tag": "v7.0.1"},
    "mise": {"repo": "jdx/mise-action", "sha": MISE_SHA, "tag": "v5.4.0"},
}


def annotate(text: str) -> str:
    return annotate_action_pins.annotate(text, PINS)


class AnnotateUsesTest(unittest.TestCase):
    def test_bare_uses_gets_tag_comment(self) -> None:
        src = f"      - uses: actions/checkout@{CHECKOUT_SHA}\n"
        want = f"      - uses: actions/checkout@{CHECKOUT_SHA} # v7.0.1\n"
        self.assertEqual(annotate(src), want)

    def test_quoted_uses_with_tag_is_unquoted(self) -> None:
        src = f"      - uses: 'actions/checkout@{CHECKOUT_SHA} # v7.0.1'\n"
        self.assertEqual(annotate(src), f"      - uses: actions/checkout@{CHECKOUT_SHA} # v7.0.1\n")

    def test_crlf_line_endings_are_kept(self) -> None:
        src = f"      - uses: actions/checkout@{CHECKOUT_SHA}\r\n"
        want = f"      - uses: actions/checkout@{CHECKOUT_SHA} # v7.0.1\r\n"
        self.assertEqual(annotate(src), want)

    def test_uses_line_inside_run_block_scalar_is_literal(self) -> None:
        src = (
            "      - run: |-\n"
            "          cat > x.yml <<'X'\n"
            f"          - uses: actions/checkout@{CHECKOUT_SHA}\n"
            "          X\n"
            f"      - uses: jdx/mise-action@{MISE_SHA}\n"
        )
        want = (
            "      - run: |-\n"
            "          cat > x.yml <<'X'\n"
            f"          - uses: actions/checkout@{CHECKOUT_SHA}\n"
            "          X\n"
            f"      - uses: jdx/mise-action@{MISE_SHA} # v5.4.0\n"
        )
        self.assertEqual(annotate(src), want)

    def test_uses_line_inside_mapping_block_scalar_is_literal(self) -> None:
        src = (
            "        run: |\n"
            f"          uses: actions/checkout@{CHECKOUT_SHA}\n"
            "        shell: bash\n"
        )
        self.assertEqual(annotate(src), src)


class MiseVersionTest(unittest.TestCase):
    def test_default_version_is_quoted(self) -> None:
        self.assertEqual(
            annotate("          version: 2026.11.14\n"), '          version: "2026.11.14"\n'
        )

    def test_other_dotted_versions_are_quoted(self) -> None:
        self.assertEqual(
            annotate("          version: 2026.12.4\n"), '          version: "2026.12.4"\n'
        )
        # YAML 1.1 reads an unquoted 2026.11 as the float 2026.11.
        self.assertEqual(annotate("          version: 2026.11\n"), '          version: "2026.11"\n')

    def test_non_numeric_version_is_unchanged(self) -> None:
        self.assertEqual(annotate("          version: latest\n"), "          version: latest\n")

    def test_already_quoted_version_is_unchanged(self) -> None:
        src = '          version: "2026.11.14"\n'
        self.assertEqual(annotate(src), src)

    def test_final_newline_is_kept(self) -> None:
        self.assertEqual(
            annotate("        with:\n          version: 2026.11.14\n"),
            '        with:\n          version: "2026.11.14"\n',
        )

    def test_missing_final_newline_is_kept_missing(self) -> None:
        self.assertEqual(
            annotate("          version: 2026.11.14"), '          version: "2026.11.14"'
        )

    def test_blank_line_after_version_is_kept(self) -> None:
        self.assertEqual(
            annotate("          version: 2026.11.14\n\njobs: {}\n"),
            '          version: "2026.11.14"\n\njobs: {}\n',
        )

    def test_version_line_inside_run_block_scalar_is_literal(self) -> None:
        src = (
            "      - run: |-\n"
            "          cat <<X\n"
            "            version: 2026.11.14\n"
            "          X\n"
            "      - uses: jdx/mise-action@" + MISE_SHA + "\n"
            "        with:\n"
            "          version: 2026.11.14\n"
        )
        want = (
            "      - run: |-\n"
            "          cat <<X\n"
            "            version: 2026.11.14\n"
            "          X\n"
            "      - uses: jdx/mise-action@" + MISE_SHA + " # v5.4.0\n"
            "        with:\n"
            '          version: "2026.11.14"\n'
        )
        self.assertEqual(annotate(src), want)

    def test_blank_line_does_not_end_block_scalar(self) -> None:
        src = "      - run: |\n          echo a\n\n          version: 2026.11.14\n      - x: y\n"
        self.assertEqual(annotate(src), src)

    def test_sibling_key_after_list_item_block_scalar_is_rewritten(self) -> None:
        src = (
            "      - if: >-\n"
            "          github.event_name == 'push'\n"
            f"        uses: jdx/mise-action@{MISE_SHA}\n"
            "        with:\n"
            "          version: 2026.11\n"
        )
        want = (
            "      - if: >-\n"
            "          github.event_name == 'push'\n"
            f"        uses: jdx/mise-action@{MISE_SHA} # v5.4.0\n"
            "        with:\n"
            '          version: "2026.11"\n'
        )
        self.assertEqual(annotate(src), want)

    def test_scalar_ending_with_pipe_does_not_open_block(self) -> None:
        src = (
            "      - name: ends with pipe |\n"
            f"        run: \"true\"\n"
            f"      - uses: actions/checkout@{CHECKOUT_SHA}\n"
        )
        want = (
            "      - name: ends with pipe |\n"
            f"        run: \"true\"\n"
            f"      - uses: actions/checkout@{CHECKOUT_SHA} # v7.0.1\n"
        )
        self.assertEqual(annotate(src), want)


if __name__ == "__main__":
    unittest.main()
