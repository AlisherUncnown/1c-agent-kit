#!/usr/bin/env python3
"""Regression tests for harness/tools/adr.

Run:  python tools/adr/test_adr.py
"""
import contextlib
import importlib.util
import io
import sys
import tempfile
import unittest
from pathlib import Path

HERE = Path(__file__).resolve().parent


def load(name):
    spec = importlib.util.spec_from_file_location(name, HERE / f"{name}.py")
    module = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(module)
    return module


sys.path.insert(0, str(HERE))
adr = load("adr")
check = load("check")
verify = load("verify")


def write_adr(root: Path, name: str, body: str) -> Path:
    d = root / "docs" / "adr"
    d.mkdir(parents=True, exist_ok=True)
    p = d / name
    m = adr.FILENAME_RE.match(name)
    if m:
        body = body.replace("PLACEHOLDER", f"ADR-{m.group(1)}-{m.group(2)}")
    p.write_text(body, encoding="utf-8")
    return p


def hdr(status="accepted", supersedes=None, title="T"):
    lines = [f"# {title}", "", "**ID:** PLACEHOLDER", f"**Status:** {status}"]
    if supersedes:
        lines.append(f"**Supersedes:** {supersedes}")
    lines += ["", "Body.", ""]
    return "\n".join(lines)


class Fixture(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        self.root = Path(self.tmp.name)
        # A accepted; B accepted supersede A; C accepted; D proposed supersede C
        write_adr(self.root, "260101-01-first.md", hdr(title="First"))
        write_adr(self.root, "260102-01-second.md", hdr("accepted", "ADR-260101-01", "Second"))
        write_adr(self.root, "260103-01-third.md", hdr(title="Third"))
        write_adr(self.root, "260104-01-fourth.md", hdr("proposed", "ADR-260103-01", "Fourth"))

    def tearDown(self):
        self.tmp.cleanup()


class TestGraph(Fixture):
    def test_in_force(self):
        live = {r.id for r in adr.in_force(adr.load(self.root / "docs" / "adr"))}
        # 260101 убит принятым 260102; 260103 жив — источник ребра proposed
        self.assertEqual(live, {"260102-01", "260103-01"})

    def test_edges(self):
        g = adr.edges(adr.load(self.root / "docs" / "adr"))
        self.assertEqual(g["260102-01"], ["260101-01"])
        self.assertEqual(g["260104-01"], ["260103-01"])

    def test_legacy_superseded_by(self):
        write_adr(self.root, "260105-01-old.md",
                  hdr("superseded by ADR-260102-01", title="Old"))
        g = adr.edges(adr.load(self.root / "docs" / "adr"))
        self.assertIn("260105-01", g["260102-01"])


class TestCheck(Fixture):
    def run_check(self, *argv):
        check._findings.clear()
        buf = io.StringIO()
        with contextlib.redirect_stdout(buf):
            rc = check.main(list(argv) + ["--adr-dir", str(self.root / "docs" / "adr"),
                                          "--root", str(self.root)])
        return rc, buf.getvalue()

    def test_clean_no_errors(self):
        rc, out = self.run_check()
        self.assertNotIn("error ADR006", out)
        self.assertNotIn("error ADR007", out)

    def test_broken_supersedes(self):
        write_adr(self.root, "260106-01-bad.md", hdr("accepted", "ADR-999999-99", "Bad"))
        _, out = self.run_check()
        self.assertIn("error ADR006", out)

    def test_double_supersede(self):
        write_adr(self.root, "260107-01-dup.md", hdr("accepted", "ADR-260101-01", "Dup"))
        _, out = self.run_check()
        self.assertIn("error ADR007", out)

    def test_cycle(self):
        write_adr(self.root, "260108-01-cyc.md", hdr("accepted", "ADR-260102-01", "Cyc"))
        p = self.root / "docs" / "adr" / "260102-01-second.md"
        p.write_text(hdr("accepted", "ADR-260101-01 ADR-260108-01", "Second"), encoding="utf-8")
        _, out = self.run_check()
        self.assertIn("error ADR007", out)

    def test_legacy_status(self):
        write_adr(self.root, "260109-01-leg.md",
                  hdr("superseded by ADR-260102-01", title="Leg"))
        _, out = self.run_check()
        self.assertIn("ADR008", out)

    def test_legacy_plus_explicit_no_double(self):
        """legacy-ребро + встречный Supersedes = одно ребро, не ADR007."""
        write_adr(self.root, "260109-01-leg.md",
                  hdr("superseded by ADR-260110-01", title="Leg"))
        write_adr(self.root, "260110-01-new.md",
                  hdr("accepted", "ADR-260109-01", "New"))
        _, out = self.run_check()
        self.assertNotIn("error ADR007", out)

    def test_double_supersede_proposed(self):
        """Два proposed supersede одну цель — тоже конфликт."""
        write_adr(self.root, "260111-01-p1.md",
                  hdr("proposed", "ADR-260103-01", "P1"))
        # фикстурный 260104-01 (proposed) уже supersede 260103-01
        _, out = self.run_check()
        self.assertIn("error ADR007", out)

    def test_self_supersede_single_finding(self):
        write_adr(self.root, "260112-01-self.md",
                  hdr("accepted", "ADR-260112-01", "Self"))
        _, out = self.run_check()
        self.assertEqual(out.count("на самого себя"), 1)
        self.assertNotIn("цикл", out)

    def test_supersedes_declared_unparsed(self):
        write_adr(self.root, "260113-01-empty.md",
                  hdr("accepted", "список ниже", "Empty"))
        _, out = self.run_check()
        self.assertIn("ADR011", out)

    def test_id_mismatch(self):
        write_adr(self.root, "260114-01-mis.md",
                  hdr(title="Mis").replace("PLACEHOLDER", "ADR-999999-99"))
        _, out = self.run_check()
        self.assertIn("ADR012", out)


class TestHeader(unittest.TestCase):
    """Строгая шапка: тело и нестандартные формы не парсятся."""

    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        self.root = Path(self.tmp.name)

    def tearDown(self):
        self.tmp.cleanup()

    def test_body_status_not_parsed(self):
        """`**Status:**` в теле/код-блоке не переопределяет шапку."""
        body = hdr(title="Real") + "\n```md\n**Status:** proposed\n```\n"
        body = body.replace("PLACEHOLDER", "ADR-260101-01")
        write_adr(self.root, "260101-01-real.md", body)
        live = {r.id for r in adr.in_force(adr.load(self.root / "docs" / "adr"))}
        self.assertIn("260101-01", live)

    def test_body_supersedes_no_edge(self):
        body = hdr(title="Real") + "\n```\n**Supersedes:** ADR-260102-01\n```\n"
        body = body.replace("PLACEHOLDER", "ADR-260101-01")
        write_adr(self.root, "260101-01-real.md", body)
        g = adr.edges(adr.load(self.root / "docs" / "adr"))
        self.assertNotIn("260102-01", g.get("260101-01", []))

    def test_bullet_status_undeclared(self):
        """`- **Status:**` (список) — не шапка → статус undeclared → ADR010."""
        body = "# T\n\n- **Status:** accepted\n\nBody.\n"
        body = body.replace("PLACEHOLDER", "ADR-260101-01")
        write_adr(self.root, "260101-01-real.md", body)
        r = adr.load(self.root / "docs" / "adr")[0]
        self.assertFalse(r.status_declared)
        self.assertEqual(r.status, "proposed")

    def test_duplicate_supersedes_accumulated(self):
        body = ("# T\n\n**ID:** ADR-260101-01\n**Status:** accepted\n"
                "**Supersedes:** ADR-260102-01\n**Supersedes:** ADR-260103-01\n")
        write_adr(self.root, "260101-01-dup.md", body)
        r = adr.load(self.root / "docs" / "adr")[0]
        self.assertEqual(sorted(r.supersedes), ["260102-01", "260103-01"])

    def test_legacy_accepted_killed_in_force(self):
        """`accepted, superseded by X` (accepted-источник) — уходит из in-force."""
        write_adr(self.root, "260101-01-old.md",
                  hdr("accepted, superseded by ADR-260102-01", title="Old"))
        write_adr(self.root, "260102-01-new.md", hdr(title="New"))
        live = {r.id for r in adr.in_force(adr.load(self.root / "docs" / "adr"))}
        self.assertEqual(live, {"260102-01"})


class TestIndex(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        self.root = Path(self.tmp.name)

    def tearDown(self):
        self.tmp.cleanup()

    def test_index_write_creates_dir(self):
        """index --write на отсутствующем docs/adr — создаёт, не падает."""
        rc = adr.cmd_index(self.root, write=True)
        self.assertEqual(rc, 0)
        self.assertTrue((self.root / "docs" / "adr" / "README.md").is_file())

    def test_index_write_partial_marker(self):
        d = self.root / "docs" / "adr"
        d.mkdir(parents=True)
        readme = d / "README.md"
        readme.write_text(f"# ADR\n\n{adr.INDEX_START}\n", encoding="utf-8")
        rc = adr.cmd_index(self.root, write=True)
        text = readme.read_text(encoding="utf-8")
        self.assertEqual(rc, 0)
        self.assertEqual(text.count(adr.INDEX_START), 1)
        self.assertEqual(text.count(adr.INDEX_END), 1)


class TestDiff(unittest.TestCase):
    """--diff по git: frozen-файл в HEAD не-proposed."""

    def setUp(self):
        import subprocess
        self.tmp = tempfile.TemporaryDirectory()
        self.root = Path(self.tmp.name)
        self.git = lambda *a: subprocess.run(
            ["git", *a], cwd=self.root, capture_output=True, text=True)
        self.git("init")
        self.git("-c", "core.quotepath=false", "add", ".")  # noqa - пустой
        write_adr(self.root, "260101-01-acc.md", hdr(title="Acc"))
        write_adr(self.root, "260102-01-prop.md", hdr("proposed", title="Prop"))
        self.git("add", "docs")
        self.git("-c", "user.email=t@t", "-c", "user.name=t",
                 "commit", "-m", "init")

    def tearDown(self):
        self.tmp.cleanup()

    def run_check(self):
        check._findings.clear()
        buf = io.StringIO()
        with contextlib.redirect_stdout(buf):
            check.main(["--diff", "--adr-dir", str(self.root / "docs" / "adr"),
                        "--root", str(self.root)])
        return buf.getvalue()

    def test_modified_accepted_flagged(self):
        p = self.root / "docs" / "adr" / "260101-01-acc.md"
        p.write_text(p.read_text() + "\nedit\n", encoding="utf-8")
        self.assertIn("error ADR005", self.run_check())

    def test_modified_proposed_ok(self):
        """Регрессия: '**Status:**' не должно парситься как '** proposed'."""
        p = self.root / "docs" / "adr" / "260102-01-prop.md"
        p.write_text(p.read_text() + "\nedit\n", encoding="utf-8")
        self.assertNotIn("ADR005", self.run_check())

    def test_deleted_accepted_flagged(self):
        (self.root / "docs" / "adr" / "260101-01-acc.md").unlink()
        self.assertIn("error ADR005", self.run_check())


class TestSchema(Fixture):
    def run_check(self, *argv):
        check._findings.clear()
        buf = io.StringIO()
        with contextlib.redirect_stdout(buf):
            rc = check.main(list(argv) + ["--adr-dir", str(self.root / "docs" / "adr"),
                                          "--root", str(self.root)])
        return rc, buf.getvalue()

    def test_invalid_status(self):
        write_adr(self.root, "260115-01-stat.md", hdr("done", title="Stat"))
        _, out = self.run_check()
        self.assertIn("error ADR013", out)

    def test_missing_id(self):
        body = hdr(title="NoId").replace("**ID:** PLACEHOLDER\n", "")
        write_adr(self.root, "260116-01-noid.md", body)
        _, out = self.run_check()
        self.assertIn("error ADR014", out)

    def test_bad_date_and_slug(self):
        write_adr(self.root, "261332-01-BadSlug.md", hdr(title="Bad"))
        _, out = self.run_check()
        self.assertIn("невалидная календарная дата", out)
        self.assertIn("не ASCII kebab-case", out)
        self.assertIn("error ADR015", out)

    def test_no_h1_and_empty_body(self):
        write_adr(self.root, "260117-01-empty.md",
                  "**ID:** ADR-260117-01\n**Status:** accepted\n")
        _, out = self.run_check()
        self.assertIn("error ADR016", out)

    def test_duplicate_header_fields(self):
        body = ("# Dup\n\n**ID:** ADR-260118-01\n**Status:** accepted\n"
                "**Status:** accepted\n\nBody.\n")
        write_adr(self.root, "260118-01-dup.md", body)
        _, out = self.run_check()
        self.assertIn("warning ADR017", out)


class TestVerificationRegistry(Fixture):
    def write_registry(self, text):
        p = self.root / "docs" / "adr" / "verification.json"
        p.write_text(text, encoding="utf-8")
        return p

    def run_check(self, *argv):
        check._findings.clear()
        buf = io.StringIO()
        with contextlib.redirect_stdout(buf):
            rc = check.main(list(argv) + ["--adr-dir", str(self.root / "docs" / "adr"),
                                          "--root", str(self.root)])
        return rc, buf.getvalue()

    def valid_registry(self, assertions="[]"):
        return ('{"version": 1, "records": {"ADR-260102-01": '
                '{"assertions": ' + assertions + '}}}')

    def test_valid_registry_passes(self):
        self.write_registry(self.valid_registry())
        rc, out = self.run_check("--verify", "--strict")
        self.assertEqual(rc, 0, out)
        self.assertNotIn("ADR020", out)

    def test_broken_registry_json(self):
        self.write_registry('{broken')
        rc, out = self.run_check("--strict")
        self.assertEqual(rc, 1)
        self.assertIn("error ADR020", out)

    def test_unknown_target_warns(self):
        self.write_registry('{"version": 1, "records": {"ADR-999999-99": {"semantic": {"required": true}}}}')
        rc, out = self.run_check("--strict")
        self.assertEqual(rc, 0, out)
        self.assertIn("warning ADR021", out)

    def test_path_absent_assertion_passes(self):
        assertions = '[{"id":"x-absent","type":"path_absent","path":"x","because":"b"}]'
        self.write_registry(self.valid_registry(assertions))
        rc, out = self.run_check("--verify", "--strict")
        self.assertEqual(rc, 0, out)
        self.assertNotIn("ADR022", out)

    def test_path_absent_assertion_fails(self):
        (self.root / "x").mkdir()
        assertions = '[{"id":"x-absent","type":"path_absent","path":"x","because":"b"}]'
        self.write_registry(self.valid_registry(assertions))
        rc, out = self.run_check("--verify", "--strict")
        self.assertEqual(rc, 1)
        self.assertIn("error ADR022", out)

    def test_regex_assertions(self):
        target = self.root / "target.txt"
        target.write_text("alpha\nbeta\n", encoding="utf-8")
        assertions = ('[{"id":"rx-present","type":"regex_present","path":"target.txt","pattern":"^beta$"},'
                      '{"id":"rx-absent","type":"regex_absent","path":"target.txt","pattern":"gamma"}]')
        self.write_registry(self.valid_registry(assertions))
        rc, out = self.run_check("--verify", "--strict")
        self.assertEqual(rc, 0, out)

    def test_verify_validate_only_does_not_execute(self):
        (self.root / "x").mkdir()
        assertions = '[{"id":"x-absent","type":"path_absent","path":"x"}]'
        self.write_registry(self.valid_registry(assertions))
        buf = io.StringIO()
        with contextlib.redirect_stdout(buf):
            rc = verify.main(["--root", str(self.root), "--validate-only"])
        self.assertEqual(rc, 0)
        self.assertNotIn("ADR022", buf.getvalue())


if __name__ == "__main__":
    unittest.main()
