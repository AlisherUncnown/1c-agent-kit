#!/usr/bin/env python3
"""Self-tests check-bsl.py baseline-режима без запуска BSLLS.

Покрывает: parse версии launcher, process-кэш версии, reject --stdin +
baseline, reject пустого scope до no-files early-exit, missing/deleted
input rc 2, serialization без temp_directory.

Запуск: python harness/stacks/1c/tools/bsl-check/test_check_bsl.py
"""

from __future__ import annotations

import importlib.util
import sys
import unittest
from pathlib import Path
from unittest import mock

_SCRIPT = Path(__file__).resolve().parent / "check-bsl.py"
_spec = importlib.util.spec_from_file_location("check_bsl", _SCRIPT)
cb = importlib.util.module_from_spec(_spec)
sys.modules[_spec.name] = cb  # dataclasses на 3.14 требуют модуль в sys.modules
_spec.loader.exec_module(cb)


def _args(argv):
    return cb.parse_args(argv)


class TestLauncherVersion(unittest.TestCase):
    def setUp(self):
        cb._LAUNCHER_VERSION_CACHE = None

    def tearDown(self):
        cb._LAUNCHER_VERSION_CACHE = None

    def test_parse_version_with_java_warnings(self):
        text = (
            "WARNING: An illegal reflective access operation has occurred\n"
            "Picked up JAVA_TOOL_OPTIONS: -Xmx2g\n"
            "version: 1.1.0-rc.9\n"
        )
        self.assertEqual(cb.parse_launcher_version(text), "1.1.0-rc.9")

    def test_parse_version_missing(self):
        self.assertIsNone(cb.parse_launcher_version("no version here\n"))

    def test_version_cached_per_process(self):
        with mock.patch.object(
            cb, "_query_launcher_version", return_value="1.1.0-rc.9"
        ) as query, mock.patch.object(
            cb, "resolve_bsl_ls", return_value=Path("fake-launcher")
        ):
            args = _args(["--baseline", "b.json", "x.bsl"])
            v1 = cb.launcher_version(args)
            v2 = cb.launcher_version(args)
        self.assertEqual(v1, "1.1.0-rc.9")
        self.assertEqual(v2, "1.1.0-rc.9")
        query.assert_called_once()  # нет повторного spawn JVM

    def test_version_fallback_pin(self):
        with mock.patch.object(
            cb, "_query_launcher_version", return_value=None
        ), mock.patch.object(
            cb, "resolve_bsl_ls", return_value=Path("fake-launcher")
        ), mock.patch.object(
            cb, "read_bslls_pin", return_value="9.9.9"
        ):
            args = _args(["--baseline", "b.json", "x.bsl"])
            self.assertEqual(cb.launcher_version(args), "9.9.9")


class TestBaselineInvocationValidation(unittest.TestCase):
    def test_plain_mode_no_scope(self):
        args = _args([])
        self.assertIsNone(cb.validate_baseline_invocation(args))

    def test_reject_stdin_with_baseline(self):
        args = _args(["--stdin", "--baseline", "b.json"])
        with self.assertRaises(cb.BslCheckError):
            cb.validate_baseline_invocation(args)

    def test_reject_stdin_with_write_baseline(self):
        args = _args(["--stdin", "--write-baseline", "b.json"])
        with self.assertRaises(cb.BslCheckError):
            cb.validate_baseline_invocation(args)

    def test_reject_empty_scope_before_no_files_exit(self):
        """Пустой positional scope + baseline → BslCheckError (rc 2),
        а не 'no .bsl files' rc 0."""
        args = _args(["--baseline", "b.json"])
        with self.assertRaises(cb.BslCheckError):
            cb.validate_baseline_invocation(args)

    def test_reject_missing_input_fail_closed(self):
        args = _args(
            ["--baseline", "b.json", "conf/definitely/missing-file.bsl"]
        )
        with self.assertRaises(cb.BslCheckError) as ctx:
            cb.validate_baseline_invocation(args)
        self.assertIn("missing or deleted", str(ctx.exception))

    def test_reject_non_bsl_input(self):
        args = _args(["--baseline", "b.json", "readme.txt"])
        with self.assertRaises(cb.BslCheckError):
            cb.validate_baseline_invocation(args)

    def test_explicit_bsl_scope_canonical(self):
        """Существующий .bsl → sorted unique repo-relative items."""
        target = "conf/CommonModules/яя_конст/Ext/Module.bsl"
        if not (cb.REPO_ROOT / target).is_file():
            self.skipTest(f"fixture file not found: {target}")
        args = _args(["--baseline", "b.json", target, target])
        items = cb.validate_baseline_invocation(args)
        self.assertEqual(items, [target])

    def test_mutually_exclusive_flags(self):
        with self.assertRaises(SystemExit):
            _args(["--baseline", "a.json", "--write-baseline", "b.json",
                   "x.bsl"])


class TestDiagnosticSerialization(unittest.TestCase):
    def test_diagnostic_to_dict_schema_fields_only(self):
        item = cb.DiagnosticItem(
            path="conf/x/Module.bsl",
            line=10,
            column=2,
            severity="Error",
            code="C1",
            message="boom",
            root="conf",
        )
        data = cb.diagnostic_to_dict(item)
        self.assertEqual(
            set(data),
            {"path", "line", "column", "severity", "code", "message"},
        )
        # temp_directory и display root в baseline не попадают
        self.assertNotIn("temp_directory", data)
        self.assertNotIn("root", data)


if __name__ == "__main__":
    unittest.main(verbosity=1)
