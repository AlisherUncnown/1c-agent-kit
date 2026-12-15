#!/usr/bin/env python3
"""Stdlib self-tests для baseline_diff.py.

Запуск: python harness/core/tools/baseline-diff/test_baseline_diff.py
(или из materialized tools/baseline-diff/).
"""

from __future__ import annotations

import importlib.util
import json
import sys
import tempfile
import unittest
from pathlib import Path

_ENGINE_PATH = Path(__file__).resolve().parent / "baseline_diff.py"
_spec = importlib.util.spec_from_file_location("baseline_diff", _ENGINE_PATH)
bd = importlib.util.module_from_spec(_spec)
_spec.loader.exec_module(bd)


def diag(path="conf/A/Ext/Module.bsl", line=10, column=1, severity="Error",
         code="C1", message="boom"):
    return {
        "path": path,
        "line": line,
        "column": column,
        "severity": severity,
        "code": code,
        "message": message,
    }


SCOPE = bd.canonical_scope("explicit-files", ["conf/A/Ext/Module.bsl"])
CONFIG = {"tool": "demo", "mode": "analyze"}


class TestNormalize(unittest.TestCase):
    def test_normalize_ws(self):
        self.assertEqual(bd.normalize_ws("  a\t b\n c  "), "a b c")
        self.assertEqual(bd.normalize_ws(None), "")

    def test_normalize_repo_path_windows_and_posix(self):
        root = Path(tempfile.mkdtemp())
        inside = root / "conf" / "A" / "Module.bsl"
        inside.parent.mkdir(parents=True)
        inside.write_text("x", encoding="utf-8")
        rel = bd.normalize_repo_path(inside, root)
        self.assertEqual(rel, "conf/A/Module.bsl")
        rel_from_string = bd.normalize_repo_path(str(inside), root)
        self.assertEqual(rel_from_string, "conf/A/Module.bsl")

    def test_normalize_repo_path_outside_root(self):
        root = Path(tempfile.mkdtemp())
        other = Path(tempfile.mkdtemp()) / "f.bsl"
        with self.assertRaises(bd.BaselineError):
            bd.normalize_repo_path(other, root)

    def test_stored_path_rejects_absolute(self):
        for bad in ("C:/x/y.bsl", "C:\\x\\y.bsl", "/tmp/y.bsl", "\\\\srv\\s\\y.bsl",
                    "../out.bsl"):
            with self.assertRaises(bd.BaselineError, msg=bad):
                bd._norm_stored_path(bad)

    def test_fingerprint_ignores_line_column(self):
        a = diag(line=10, column=1)
        b = diag(line=99, column=7)
        self.assertEqual(bd.diagnostic_fingerprint(a), bd.diagnostic_fingerprint(b))

    def test_fingerprint_message_sensitive(self):
        a = diag(message="boom")
        b = diag(message="booom")
        self.assertNotEqual(bd.diagnostic_fingerprint(a), bd.diagnostic_fingerprint(b))
        # whitespace normalization — одинаковый fingerprint
        c = diag(message="  boom\t ")
        self.assertEqual(bd.diagnostic_fingerprint(a), bd.diagnostic_fingerprint(c))

    def test_fingerprint_preserves_digits_objects_and_ids(self):
        """Normalization консервативна: только whitespace, не semantic tokens."""
        base = diag(message="REQ-10: объект яя_Абв, ставка 20%")
        self.assertEqual(
            bd.diagnostic_fingerprint(base),
            bd.diagnostic_fingerprint(
                diag(message="  REQ-10:\tобъект   яя_Абв, ставка 20%\n")
            ),
        )
        for changed in (
            "REQ-11: объект яя_Абв, ставка 20%",
            "REQ-10: объект яя_Абг, ставка 20%",
            "REQ-10: объект яя_Абв, ставка 21%",
        ):
            self.assertNotEqual(
                bd.diagnostic_fingerprint(base),
                bd.diagnostic_fingerprint(diag(message=changed)),
            )

    def test_canonical_scope_sorted_unique(self):
        scope = bd.canonical_scope(
            "explicit-files", ["b/Mod.bsl", "a/Mod.bsl", "b/Mod.bsl"]
        )
        self.assertEqual(scope["items"], ["a/Mod.bsl", "b/Mod.bsl"])
        self.assertEqual(
            scope["sha256"], bd._sha256_text(bd._canonical_json(
                {"kind": "explicit-files",
                 "items": ["a/Mod.bsl", "b/Mod.bsl"]}))
        )


class TestWriteLoad(unittest.TestCase):
    def setUp(self):
        self.dir = Path(tempfile.mkdtemp())
        self.file = self.dir / "sub" / "baseline.json"

    def _write(self, diagnostics, scope=SCOPE):
        return bd.write_baseline(
            self.file, tool="demo", tool_version="1.0", config=CONFIG,
            scope=scope, diagnostics=diagnostics,
        )

    def test_write_creates_dirs_and_schema(self):
        self._write([diag(), diag()])
        data = json.loads(self.file.read_text(encoding="utf-8"))
        self.assertEqual(data["schema"], 1)
        self.assertEqual(data["tool"], "demo")
        self.assertEqual(len(data["diagnostics"]), 2)  # duplicates сохранены

    def test_global_diagnostic_null_path(self):
        self._write([diag(path=None, line=None, column=None)])
        data = json.loads(self.file.read_text(encoding="utf-8"))
        self.assertIsNone(data["diagnostics"][0]["path"])
        self.assertIsNone(data["diagnostics"][0]["line"])

    def test_no_temp_or_absolute_paths(self):
        self._write([diag()])
        text = self.file.read_text(encoding="utf-8")
        self.assertNotIn("temp_directory", text)
        self.assertNotRegex(text, r"[A-Za-z]:\\\\")

    def test_atomic_write_no_tmp_left(self):
        self._write([diag()])
        leftovers = list(self.dir.rglob("*.tmp"))
        self.assertEqual(leftovers, [])

    def test_load_roundtrip(self):
        self._write([diag()])
        data = bd.load_baseline(
            self.file, expected_tool="demo", tool_version="1.0",
            config=CONFIG, scope=SCOPE,
        )
        self.assertEqual(len(data["diagnostics"]), 1)

    def test_missing_file(self):
        with self.assertRaises(bd.BaselineError):
            bd.load_baseline(
                self.dir / "nope.json", expected_tool="demo",
                tool_version="1.0", config=CONFIG, scope=SCOPE,
            )

    def test_corrupt_json(self):
        self.file.parent.mkdir(parents=True, exist_ok=True)
        self.file.write_text("{not json", encoding="utf-8")
        with self.assertRaises(bd.BaselineError):
            bd.load_baseline(
                self.file, expected_tool="demo", tool_version="1.0",
                config=CONFIG, scope=SCOPE,
            )

    def test_stale_tool_version(self):
        self._write([diag()])
        with self.assertRaises(bd.BaselineError):
            bd.load_baseline(
                self.file, expected_tool="demo", tool_version="2.0",
                config=CONFIG, scope=SCOPE,
            )

    def test_stale_tool(self):
        self._write([diag()])
        with self.assertRaises(bd.BaselineError):
            bd.load_baseline(
                self.file, expected_tool="other", tool_version="1.0",
                config=CONFIG, scope=SCOPE,
            )

    def test_stale_config(self):
        self._write([diag()])
        with self.assertRaises(bd.BaselineError):
            bd.load_baseline(
                self.file, expected_tool="demo", tool_version="1.0",
                config={"tool": "demo", "mode": "other"}, scope=SCOPE,
            )

    def test_scope_mismatch(self):
        self._write([diag()])
        other_scope = bd.canonical_scope(
            "explicit-files", ["conf/B/Ext/Module.bsl"]
        )
        with self.assertRaises(bd.BaselineError) as ctx:
            bd.load_baseline(
                self.file, expected_tool="demo", tool_version="1.0",
                config=CONFIG, scope=other_scope,
            )
        self.assertIn("scope", str(ctx.exception).lower())


class TestDiff(unittest.TestCase):
    def test_exact_existing(self):
        diff = bd.diff_diagnostics([diag()], [diag()])
        self.assertEqual(len(diff["existing"]), 1)
        self.assertEqual(diff["new"], [])
        self.assertEqual(diff["fixed"], [])
        self.assertEqual(diff["moved"], [])

    def test_moved_on_line_shift(self):
        diff = bd.diff_diagnostics([diag(line=10)], [diag(line=12)])
        self.assertEqual(len(diff["moved"]), 1)
        self.assertEqual(diff["new"], [])
        pair = diff["moved"][0]
        self.assertEqual(pair["baseline"]["line"], 10)
        self.assertEqual(pair["current"]["line"], 12)

    def test_new_and_fixed(self):
        diff = bd.diff_diagnostics([diag(code="OLD")], [diag(code="NEW1")])
        self.assertEqual(len(diff["new"]), 1)
        self.assertEqual(diff["new"][0]["code"], "NEW1")
        self.assertEqual(len(diff["fixed"]), 1)
        self.assertEqual(diff["fixed"][0]["code"], "OLD")

    def test_duplicates_multiset(self):
        """Две identical в baseline, одна в current: 1 existing + 1 fixed."""
        diff = bd.diff_diagnostics([diag(), diag()], [diag()])
        self.assertEqual(len(diff["existing"]), 1)
        self.assertEqual(len(diff["fixed"]), 1)
        self.assertEqual(diff["new"], [])

    def test_duplicates_fifo_moved(self):
        """baseline две F на 10 и 20; current F на 20 и 30 →
        exact на 20 (existing), затем FIFO moved 10→30."""
        diff = bd.diff_diagnostics(
            [diag(line=10), diag(line=20)], [diag(line=20), diag(line=30)]
        )
        self.assertEqual(len(diff["existing"]), 1)
        self.assertEqual(len(diff["moved"]), 1)
        self.assertEqual(diff["moved"][0]["baseline"]["line"], 10)
        self.assertEqual(diff["moved"][0]["current"]["line"], 30)

    def test_global_diagnostic(self):
        g = diag(path=None, line=None, column=None)
        diff = bd.diff_diagnostics([g], [g])
        self.assertEqual(len(diff["existing"]), 1)

    def test_empty(self):
        diff = bd.diff_diagnostics([], [])
        self.assertEqual(diff["new"], [])
        self.assertFalse(bd.has_new_errors(diff))


class TestOutput(unittest.TestCase):
    def test_has_new_errors_case_insensitive(self):
        diff = bd.diff_diagnostics([], [diag(severity="error")])
        self.assertTrue(bd.has_new_errors(diff))
        diff = bd.diff_diagnostics([], [diag(severity="Warning")])
        self.assertFalse(bd.has_new_errors(diff))

    def test_text_sections_present(self):
        diff = bd.diff_diagnostics([diag(code="OLD")], [diag(code="NEW1")])
        text = bd.render_text_diff(diff)
        for section in ("NEW", "FIXED", "MOVED", "EXISTING", "Summary"):
            self.assertIn(section, text)
        self.assertIn("new=1", text)

    def test_json_diff_fields(self):
        diff = bd.diff_diagnostics([], [diag()])
        payload = bd.build_json_diff(diff)
        for key in ("new", "fixed", "moved", "existing", "summary", "status"):
            self.assertIn(key, payload)
        self.assertEqual(payload["status"], "new-errors")
        self.assertEqual(payload["summary"]["new_errors"], 1)


if __name__ == "__main__":
    unittest.main(verbosity=1)
