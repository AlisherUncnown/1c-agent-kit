#!/usr/bin/env python3
"""Regression tests for harness/core/tools/arch-rules.

Run:  python tools/arch-rules/test_arch_rules.py
"""

from __future__ import annotations

import contextlib
import copy
import hashlib
import importlib.util
import io
import json
import sys
import tempfile
import unittest
from pathlib import Path

HERE = Path(__file__).resolve().parent


def load(name: str):
    spec = importlib.util.spec_from_file_location(f"arch_rules_{name}", HERE / f"{name}.py")
    module = importlib.util.module_from_spec(spec)
    sys.modules[spec.name] = module
    spec.loader.exec_module(module)
    return module


check = load("check")

QUOTE = "Local rule text."
QUOTE_SHA = hashlib.sha256(QUOTE.encode("utf-8")).hexdigest()


def make_rule() -> dict:
    return {
        "id": "DIAG-Y",
        "category": "BSL",
        "title": "Test rule",
        "severity": "high",
        "statement": "Rule statement.",
        "source": {
            "kind": "local",
            "path": "docs/ai/source.md",
            "anchor": None,
            "url": None,
            "revision": None,
            "quote": QUOTE,
            "quote_sha256": QUOTE_SHA,
        },
        "check": {
            "methods": ["lexical_bsl"],
            "how": "lexical check",
            "readiness": "ready",
            "coverage": "scoped",
            "limitations": ["limitation one"],
            "implementation": [
                {
                    "kind": "check-all",
                    "check": "multi-line-check",
                    "diagnostics": ["DIAG-Y"],
                    "artifacts": ["tools/lint/check.py"],
                    "tests": ["tools/lint/tests/test_check.py"],
                    "verification": "positive_negative",
                    "test_exemption_reason": None,
                    "notes": None,
                }
            ],
        },
        "owner_decisions": [],
    }


def make_catalog() -> dict:
    return {
        "schema_version": 1,
        "id": "test-catalog",
        "version": "2026-12-14",
        "categories": {"BSL": "BSL quality"},
        "methods": {"lexical_bsl": "lexical BSL"},
        "readiness": {key: key for key in check.READINESS_ENUM},
        "coverage": {key: key for key in check.COVERAGE_ENUM},
        "rules": [make_rule()],
    }


class Fixture(unittest.TestCase):
    def setUp(self) -> None:
        self.tmp = tempfile.TemporaryDirectory()
        self.root = Path(self.tmp.name)
        self.write("docs/ai/source.md", "Header\n\nLocal rule text.\n")
        self.write("tools/lint/check.py", 'CODE_Y = "DIAG-Y"\n')
        self.write(
            "tools/lint/tests/test_check.py",
            "from check import CODE_Y\n\nassert CODE_Y == 'DIAG-Y'\n",
        )
        self.write(
            "tools/check-all/check_all.py",
            "from dataclasses import dataclass\n\n"
            "@dataclass\nclass Check:\n    name: str\n\n"
            "def one(files):\n    return []\n\n"
            "CHECKS = [\n"
            '    Check("one-line-check", one, one, one),\n'
            "    Check(\n"
            '        "multi-line-check",\n'
            "        one,\n"
            "        one,\n"
            "        one,\n"
            "    ),\n"
            "]\n",
        )
        self.write_catalog(make_catalog())

    def tearDown(self) -> None:
        self.tmp.cleanup()

    def write(self, rel: str, text: str) -> Path:
        path = self.root / rel
        path.parent.mkdir(parents=True, exist_ok=True)
        path.write_text(text, encoding="utf-8")
        return path

    def write_catalog(self, data: dict) -> None:
        self.write(
            "docs/architecture/rules.json",
            json.dumps(data, ensure_ascii=False, indent=2) + "\n",
        )

    def run_cli(self, *args: str) -> tuple[int, str, str]:
        out, err = io.StringIO(), io.StringIO()
        with contextlib.redirect_stdout(out), contextlib.redirect_stderr(err):
            rc = check.main(["--root", str(self.root), *args])
        return rc, out.getvalue(), err.getvalue()

    def summary(self, data: dict | None = None) -> dict:
        return check.summarize(data if data is not None else make_catalog())

    def assert_clean(self, *args: str) -> None:
        rc, out, err = self.run_cli(*args)
        self.assertEqual(rc, 0, f"stdout={out!r} stderr={err!r}")
        self.assertEqual(out, "", f"unexpected output: {out!r}")


class TestPositive(Fixture):
    def test_valid_catalog_no_report(self) -> None:
        self.assert_clean("--no-report")

    def test_valid_catalog_write_report_then_default(self) -> None:
        rc, out, err = self.run_cli("--write-report")
        self.assertEqual(rc, 0, f"stdout={out!r} stderr={err!r}")
        self.assertTrue((self.root / "docs/architecture/coverage.md").is_file())
        self.assert_clean()

    def test_json_valid_summary(self) -> None:
        rc, out, _ = self.run_cli("--no-report", "--json")
        self.assertEqual(rc, 0)
        payload = json.loads(out)
        self.assertEqual(payload["findings"], [])
        summary = payload["summary"]
        for key in (
            "rules_total",
            "findings_total",
            "findings_by_code",
            "by_readiness",
            "by_coverage",
        ):
            self.assertIn(key, summary)
        self.assertEqual(summary["rules_total"], 1)
        self.assertEqual(summary["findings_total"], 0)
        self.assertEqual(summary["by_readiness"], {"ready": 1})
        self.assertEqual(summary["by_coverage"], {"scoped": 1})

    def test_multiline_check_registry_resolved(self) -> None:
        self.assert_clean("--no-report")

    def test_literal_diagnostic_in_tests(self) -> None:
        self.write(
            "tools/lint/tests/test_check.py",
            'print("DIAG-Y")\n',
        )
        self.assert_clean("--no-report")

    def test_external_source_valid(self) -> None:
        data = make_catalog()
        data["rules"][0]["source"] = {
            "kind": "external",
            "path": "skills/catalog/DIAG-Y.md",
            "anchor": None,
            "url": "https://example.com/repo/blob/" + "a" * 40 + "/card.md",
            "revision": "a" * 40,
            "quote": QUOTE,
            "quote_sha256": QUOTE_SHA,
        }
        self.write_catalog(data)
        self.assert_clean("--no-report")


class TestSchemaNegative(Fixture):
    def assert_code(self, code: str, *args: str) -> None:
        rc, out, _ = self.run_cli("--no-report", *args)
        self.assertEqual(rc, 1, f"expected rc=1, output={out!r}")
        self.assertIn(f"error {code}:", out, out)

    def test_duplicate_json_key(self) -> None:
        text = json.dumps(make_catalog(), ensure_ascii=False, indent=2)
        text = text.replace(
            '"schema_version": 1,',
            '"schema_version": 1,\n  "schema_version": 1,',
            1,
        )
        self.write("docs/architecture/rules.json", text + "\n")
        rc, out, _ = self.run_cli("--no-report")
        self.assertEqual(rc, 1)
        self.assertIn("error ARC001:", out)
        self.assertIn("duplicate JSON key", out)

    def test_unknown_top_key(self) -> None:
        data = make_catalog()
        data["extra"] = 1
        self.write_catalog(data)
        self.assert_code("ARC002")

    def test_missing_top_key(self) -> None:
        data = make_catalog()
        del data["version"]
        self.write_catalog(data)
        self.assert_code("ARC002")

    def test_wrong_schema_version(self) -> None:
        data = make_catalog()
        data["schema_version"] = 2
        self.write_catalog(data)
        self.assert_code("ARC001")

    def test_malformed_version(self) -> None:
        data = make_catalog()
        data["version"] = "2026/12/14"
        self.write_catalog(data)
        self.assert_code("ARC002")

    def test_malformed_catalog_id(self) -> None:
        data = make_catalog()
        data["id"] = "Bad_ID"
        self.write_catalog(data)
        self.assert_code("ARC002")

    def test_malformed_rule_id(self) -> None:
        data = make_catalog()
        data["rules"][0]["id"] = "bad_id"
        self.write_catalog(data)
        self.assert_code("ARC002")

    def test_empty_title_statement(self) -> None:
        data = make_catalog()
        data["rules"][0]["title"] = ""
        data["rules"][0]["statement"] = ""
        self.write_catalog(data)
        self.assert_code("ARC002")

    def test_empty_methods(self) -> None:
        data = make_catalog()
        data["rules"][0]["check"]["methods"] = []
        self.write_catalog(data)
        self.assert_code("ARC002")

    def test_duplicate_rule_id(self) -> None:
        data = make_catalog()
        data["rules"].append(copy.deepcopy(data["rules"][0]))
        self.write_catalog(data)
        self.assert_code("ARC002")

    def test_unknown_category_method_enum(self) -> None:
        data = make_catalog()
        rule = data["rules"][0]
        rule["category"] = "NOPE"
        rule["severity"] = "urgent"
        rule["check"]["methods"] = ["nope"]
        rule["check"]["readiness"] = "done"
        rule["check"]["coverage"] = "almost"
        rule["check"]["implementation"][0]["kind"] = "weird"
        rule["check"]["implementation"][0]["verification"] = "maybe"
        self.write_catalog(data)
        self.assert_code("ARC003")

    def test_bad_path_traversal_absolute_backslash(self) -> None:
        for bad in ("../escape.md", "/abs/path.md", "docs\\ai\\source.md"):
            with self.subTest(path=bad):
                data = make_catalog()
                data["rules"][0]["source"]["path"] = bad
                self.write_catalog(data)
                self.assert_code("ARC002")

    def test_malformed_hash_format(self) -> None:
        data = make_catalog()
        data["rules"][0]["source"]["quote_sha256"] = "zzz"
        self.write_catalog(data)
        self.assert_code("ARC002")

    def test_owner_decision_schema(self) -> None:
        data = make_catalog()
        data["rules"][0]["owner_decisions"] = [
            {
                "id": "OD-001",
                "date": "2026-12-14",
                "authority": "architect",
                "decision": "interpretation",
                "extra": True,
            }
        ]
        self.write_catalog(data)
        self.assert_code("ARC002")


class TestConsistencyNegative(Fixture):
    def assert_code(self, code: str) -> None:
        rc, out, _ = self.run_cli("--no-report")
        self.assertEqual(rc, 1, f"expected rc=1, output={out!r}")
        self.assertIn(f"error {code}:", out, out)

    def test_ready_without_implementation(self) -> None:
        data = make_catalog()
        data["rules"][0]["check"]["implementation"] = []
        self.write_catalog(data)
        self.assert_code("ARC005")

    def test_ready_without_positive_negative_or_exemption(self) -> None:
        data = make_catalog()
        impl = data["rules"][0]["check"]["implementation"][0]
        impl["verification"] = "positive_only"
        self.write_catalog(data)
        self.assert_code("ARC005")

    def test_positive_negative_without_tests(self) -> None:
        data = make_catalog()
        impl = data["rules"][0]["check"]["implementation"][0]
        impl["tests"] = []
        self.write_catalog(data)
        self.assert_code("ARC005")

    def test_verification_none_with_tests(self) -> None:
        data = make_catalog()
        impl = data["rules"][0]["check"]["implementation"][0]
        impl["verification"] = "none"
        self.write_catalog(data)
        self.assert_code("ARC005")

    def test_scoped_without_limitations(self) -> None:
        data = make_catalog()
        data["rules"][0]["check"]["limitations"] = []
        self.write_catalog(data)
        self.assert_code("ARC005")

    def test_indirect_without_limitations(self) -> None:
        data = make_catalog()
        data["rules"][0]["check"]["coverage"] = "indirect"
        data["rules"][0]["check"]["limitations"] = []
        self.write_catalog(data)
        self.assert_code("ARC005")

    def test_full_with_limitations(self) -> None:
        data = make_catalog()
        data["rules"][0]["check"]["coverage"] = "full"
        self.write_catalog(data)
        self.assert_code("ARC005")

    def test_full_not_ready(self) -> None:
        data = make_catalog()
        check_cfg = data["rules"][0]["check"]
        check_cfg["coverage"] = "full"
        check_cfg["limitations"] = []
        check_cfg["readiness"] = "partial"
        self.write_catalog(data)
        self.assert_code("ARC005")

    def test_kind_matrix_check_all_requires_check(self) -> None:
        data = make_catalog()
        data["rules"][0]["check"]["implementation"][0]["check"] = None
        self.write_catalog(data)
        self.assert_code("ARC005")

    def test_kind_matrix_check_all_requires_diagnostics(self) -> None:
        data = make_catalog()
        data["rules"][0]["check"]["implementation"][0]["diagnostics"] = []
        self.write_catalog(data)
        self.assert_code("ARC005")

    def test_kind_matrix_check_all_requires_artifacts(self) -> None:
        data = make_catalog()
        data["rules"][0]["check"]["implementation"][0]["artifacts"] = []
        self.write_catalog(data)
        self.assert_code("ARC005")

    def test_kind_matrix_tool_check_must_be_null(self) -> None:
        data = make_catalog()
        impl = data["rules"][0]["check"]["implementation"][0]
        impl["kind"] = "tool"
        impl["check"] = "some-check"
        self.write_catalog(data)
        self.assert_code("ARC005")

    def test_kind_matrix_process_rejects_diagnostics(self) -> None:
        data = make_catalog()
        impl = data["rules"][0]["check"]["implementation"][0]
        impl["kind"] = "process"
        impl["check"] = None
        self.write_catalog(data)
        self.assert_code("ARC005")

    def test_process_positive_negative_requires_notes(self) -> None:
        data = make_catalog()
        impl = data["rules"][0]["check"]["implementation"][0]
        impl["kind"] = "process"
        impl["check"] = None
        impl["diagnostics"] = []
        data["rules"][0]["check"]["readiness"] = "partial"
        data["rules"][0]["check"]["coverage"] = "indirect"
        self.write_catalog(data)
        self.assert_code("ARC005")


class TestSourceNegative(Fixture):
    def assert_code(self, code: str) -> None:
        rc, out, _ = self.run_cli("--no-report")
        self.assertEqual(rc, 1, f"expected rc=1, output={out!r}")
        self.assertIn(f"error {code}:", out, out)

    def test_bad_quote_hash(self) -> None:
        data = make_catalog()
        data["rules"][0]["source"]["quote_sha256"] = "0" * 64
        self.write_catalog(data)
        self.assert_code("ARC004")

    def test_quote_with_cr(self) -> None:
        data = make_catalog()
        data["rules"][0]["source"]["quote"] = "Local\rrule text."
        data["rules"][0]["source"]["quote_sha256"] = hashlib.sha256(
            b"Local\rrule text."
        ).hexdigest()
        self.write_catalog(data)
        self.assert_code("ARC004")

    def test_quote_trailing_newline(self) -> None:
        data = make_catalog()
        quote = QUOTE + "\n"
        data["rules"][0]["source"]["quote"] = quote
        data["rules"][0]["source"]["quote_sha256"] = hashlib.sha256(
            quote.encode("utf-8")
        ).hexdigest()
        self.write_catalog(data)
        self.assert_code("ARC004")

    def test_local_quote_absent(self) -> None:
        data = make_catalog()
        quote = "Absent text."
        data["rules"][0]["source"]["quote"] = quote
        data["rules"][0]["source"]["quote_sha256"] = hashlib.sha256(
            quote.encode("utf-8")
        ).hexdigest()
        self.write_catalog(data)
        self.assert_code("ARC004")

    def test_local_file_missing(self) -> None:
        data = make_catalog()
        data["rules"][0]["source"]["path"] = "docs/ai/missing.md"
        self.write_catalog(data)
        self.assert_code("ARC004")

    def test_external_non_https_url(self) -> None:
        data = make_catalog()
        source = data["rules"][0]["source"]
        source.update(
            {
                "kind": "external",
                "path": "card.md",
                "url": "http://example.com/card.md",
                "revision": "a" * 40,
            }
        )
        self.write_catalog(data)
        self.assert_code("ARC004")

    def test_external_missing_or_invalid_revision(self) -> None:
        for revision in (None, "abc", "A" * 40):
            with self.subTest(revision=revision):
                data = make_catalog()
                source = data["rules"][0]["source"]
                source.update(
                    {
                        "kind": "external",
                        "path": "card.md",
                        "url": "https://example.com/card.md",
                        "revision": revision,
                    }
                )
                self.write_catalog(data)
                self.assert_code("ARC004")


class TestReferenceNegative(Fixture):
    def assert_code(self, code: str) -> None:
        rc, out, _ = self.run_cli("--no-report")
        self.assertEqual(rc, 1, f"expected rc=1, output={out!r}")
        self.assertIn(f"error {code}:", out, out)

    def test_missing_artifact_file(self) -> None:
        data = make_catalog()
        data["rules"][0]["check"]["implementation"][0]["artifacts"] = [
            "tools/lint/missing.py"
        ]
        self.write_catalog(data)
        self.assert_code("ARC006")

    def test_missing_test_file(self) -> None:
        data = make_catalog()
        data["rules"][0]["check"]["implementation"][0]["tests"] = [
            "tools/lint/tests/missing.py"
        ]
        self.write_catalog(data)
        self.assert_code("ARC006")

    def test_unknown_check_all_check(self) -> None:
        data = make_catalog()
        data["rules"][0]["check"]["implementation"][0]["check"] = "nope"
        self.write_catalog(data)
        self.assert_code("ARC006")

    def test_diagnostic_absent_in_artifacts_and_check_all(self) -> None:
        data = make_catalog()
        data["rules"][0]["check"]["implementation"][0]["diagnostics"] = [
            "DIAG-ABSENT"
        ]
        self.write_catalog(data)
        self.assert_code("ARC006")

    def test_diagnostic_not_in_tests(self) -> None:
        self.write(
            "tools/lint/tests/test_check.py",
            "print('unrelated')\n",
        )
        self.assert_code("ARC006")


class TestExemption(Fixture):
    def test_ready_with_exemption(self) -> None:
        data = make_catalog()
        impl = data["rules"][0]["check"]["implementation"][0]
        impl["verification"] = "none"
        impl["tests"] = []
        impl["test_exemption_reason"] = (
            "positive/negative test не имеет смысла для этого механизма"
        )
        self.write_catalog(data)
        self.assert_clean("--no-report")

    def test_empty_exemption_rejected(self) -> None:
        data = make_catalog()
        impl = data["rules"][0]["check"]["implementation"][0]
        impl["verification"] = "none"
        impl["tests"] = []
        impl["test_exemption_reason"] = ""
        self.write_catalog(data)
        rc, out, _ = self.run_cli("--no-report")
        self.assertEqual(rc, 1)
        self.assertIn("error ARC002:", out)


class TestReport(Fixture):
    def report_path(self) -> Path:
        return self.root / "docs/architecture/coverage.md"

    def test_missing_report_arc007(self) -> None:
        rc, out, _ = self.run_cli()
        self.assertEqual(rc, 1)
        self.assertIn("error ARC007:", out)
        self.assertIn("docs/architecture/coverage.md", out)

    def test_manual_edit_stale_arc007(self) -> None:
        self.assertEqual(self.run_cli("--write-report")[0], 0)
        self.write("docs/architecture/coverage.md", "# edited\n")
        rc, out, _ = self.run_cli()
        self.assertEqual(rc, 1)
        self.assertIn("error ARC007:", out)

    def test_crlf_copy_not_stale(self) -> None:
        self.assertEqual(self.run_cli("--write-report")[0], 0)
        canonical = self.report_path().read_text(encoding="utf-8")
        self.report_path().write_bytes(
            canonical.replace("\n", "\r\n").encode("utf-8")
        )
        self.assert_clean()

    def test_no_report_disables_check(self) -> None:
        self.assert_clean("--no-report")

    def test_write_report_broken_catalog_keeps_existing(self) -> None:
        self.assertEqual(self.run_cli("--write-report")[0], 0)
        before = self.report_path().read_bytes()
        data = make_catalog()
        data["rules"][0]["id"] = "bad_id"
        self.write_catalog(data)
        rc, out, _ = self.run_cli("--write-report")
        self.assertEqual(rc, 1)
        self.assertIn("error ARC002:", out)
        self.assertEqual(self.report_path().read_bytes(), before)

    def test_write_report_twice_byte_identical_lf(self) -> None:
        self.assertEqual(self.run_cli("--write-report")[0], 0)
        first = self.report_path().read_bytes()
        self.assertEqual(self.run_cli("--write-report")[0], 0)
        second = self.report_path().read_bytes()
        self.assertEqual(first, second)
        self.assertNotIn(b"\r\n", first)
        self.assertTrue(first.endswith(b"\n"))


class TestExitCodes(Fixture):
    def test_clean_exit_zero(self) -> None:
        rc, _, _ = self.run_cli("--no-report")
        self.assertEqual(rc, 0)

    def test_invalid_json_exit_one_exact(self) -> None:
        self.write("docs/architecture/rules.json", "{broken\n")
        rc, out, _ = self.run_cli("--no-report")
        self.assertEqual(rc, 1)
        self.assertIn("error ARC001:", out)

    def test_validation_finding_exit_one(self) -> None:
        data = make_catalog()
        data["rules"][0]["title"] = ""
        self.write_catalog(data)
        rc, _, _ = self.run_cli("--no-report")
        self.assertEqual(rc, 1)

    def test_argparse_usage_error_exit_two(self) -> None:
        with self.assertRaises(SystemExit) as ctx:
            self.run_cli("--definitely-unknown")
        self.assertEqual(ctx.exception.code, 2)

    def test_mutually_exclusive_report_flags_exit_two(self) -> None:
        with self.assertRaises(SystemExit) as ctx:
            self.run_cli("--write-report", "--no-report")
        self.assertEqual(ctx.exception.code, 2)

    def test_json_invalid_catalog_outputs_json_only(self) -> None:
        self.write("docs/architecture/rules.json", "{broken\n")
        rc, out, _ = self.run_cli("--no-report", "--json")
        self.assertEqual(rc, 1)
        payload = json.loads(out)
        self.assertEqual(payload["summary"]["findings_total"], 1)
        self.assertEqual(payload["summary"]["findings_by_code"], {"ARC001": 1})
        self.assertEqual(payload["findings"][0]["code"], "ARC001")
        self.assertEqual(payload["findings"][0]["severity"], "error")


if __name__ == "__main__":
    unittest.main()
