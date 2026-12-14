#!/usr/bin/env python3
"""Deterministic verification ADR по docs/adr/verification.json.

Registry v1 декларирует scope решения и проверяемые assertions, не требуя
правки accepted ADR. Runner сознательно узкий: path/regex assertions только
как evidence-слой; предметные проверки кода остаются в профильных validators.

Запуск из корня репозитория:

    python tools/adr/verify.py
    python tools/adr/verify.py --json
    python tools/adr/verify.py --validate-only
"""

from __future__ import annotations

import argparse
import json
import re
import sys
from dataclasses import dataclass
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))
import adr  # noqa: E402

ASSERTION_TYPES = {"path_exists", "path_absent", "regex_present", "regex_absent"}
RECORD_KEYS = {"affects", "assertions", "semantic", "runtime"}
AFFECT_KEYS = {"paths", "modules", "metadata"}


@dataclass
class RegistryIssue:
    severity: str
    code: str
    message: str


@dataclass
class AssertionResult:
    adr_id: str
    assertion_id: str
    type: str
    path: str
    passed: bool
    message: str
    because: str = ""


def registry_path(root: Path) -> Path:
    return root / "docs" / "adr" / "verification.json"


def _is_str_list(value) -> bool:
    return isinstance(value, list) and all(isinstance(x, str) and x for x in value)


def _clean_rel_path(value: str) -> bool:
    p = value.replace("\\", "/")
    return bool(p) and not p.startswith(("/", "~")) and ":" not in p and ".." not in p.split("/")


def validate_registry_data(data, known_ids: set[str], in_force_ids: set[str]) -> list[RegistryIssue]:
    """Схемная валидация registry. ADR020 error; ADR021 warning."""
    issues: list[RegistryIssue] = []

    def err(msg: str) -> None:
        issues.append(RegistryIssue("error", "ADR020", msg))

    def warn(msg: str) -> None:
        issues.append(RegistryIssue("warning", "ADR021", msg))

    if not isinstance(data, dict):
        return [RegistryIssue("error", "ADR020", "registry не JSON-объект")]
    if data.get("version") != 1:
        err(f"version должен быть 1, получено {data.get('version')!r}")
    records = data.get("records")
    if not isinstance(records, dict):
        err("records отсутствует или не объект")
        return issues

    for raw_id, record in records.items():
        m = re.fullmatch(r"ADR-(\d{6})-(\d{2})", str(raw_id))
        if not m:
            err(f"records key {raw_id!r} не канонический ADR-YYMMDD-XX")
            continue
        short = f"{m.group(1)}-{m.group(2)}"
        if short not in in_force_ids:
            if short in known_ids:
                warn(f"ADR-{short}: запись не для in-force ADR")
            else:
                warn(f"ADR-{short}: нет такого ADR в docs/adr")
        if not isinstance(record, dict):
            err(f"ADR-{short}: record не объект")
            continue
        unknown = sorted(set(record) - RECORD_KEYS)
        if unknown:
            err(f"ADR-{short}: неизвестные поля record: {', '.join(unknown)}")
        if not any(k in record for k in ("assertions", "semantic", "runtime")):
            err(f"ADR-{short}: нет ни assertions, ни semantic, ни runtime")

        affects = record.get("affects")
        if affects is not None:
            if not isinstance(affects, dict):
                err(f"ADR-{short}: affects не объект")
            else:
                unknown_aff = sorted(set(affects) - AFFECT_KEYS)
                if unknown_aff:
                    err(f"ADR-{short}: неизвестные affects-поля: {', '.join(unknown_aff)}")
                for key in sorted(set(affects) & AFFECT_KEYS):
                    if not _is_str_list(affects[key]):
                        err(f"ADR-{short}: affects.{key} не список непустых строк")

        assertions = record.get("assertions")
        if assertions is not None:
            if not isinstance(assertions, list):
                err(f"ADR-{short}: assertions не список")
            else:
                seen = set()
                for idx, item in enumerate(assertions, 1):
                    where = f"ADR-{short} assertion[{idx}]"
                    if not isinstance(item, dict):
                        err(f"{where}: не объект")
                        continue
                    allowed = {"id", "type", "path", "pattern", "because"}
                    extra = sorted(set(item) - allowed)
                    if extra:
                        err(f"{where}: неизвестные поля: {', '.join(extra)}")
                    aid = item.get("id")
                    if not isinstance(aid, str) or not re.fullmatch(r"[a-z0-9]+(-[a-z0-9]+)*", aid):
                        err(f"{where}: id отсутствует или не kebab-case")
                    elif aid in seen:
                        err(f"{where}: duplicate assertion id {aid!r}")
                    else:
                        seen.add(aid)
                    typ = item.get("type")
                    if typ not in ASSERTION_TYPES:
                        err(f"{where}: type не один из {sorted(ASSERTION_TYPES)}")
                    path = item.get("path")
                    if not isinstance(path, str) or not _clean_rel_path(path):
                        err(f"{where}: path отсутствует/небезопасен")
                    pattern = item.get("pattern")
                    if typ in {"regex_present", "regex_absent"}:
                        if not isinstance(pattern, str) or not pattern:
                            err(f"{where}: regex assertion без pattern")
                        else:
                            try:
                                re.compile(pattern)
                            except re.error as exc:
                                err(f"{where}: битый regex: {exc}")
                    if "because" in item and not isinstance(item.get("because"), str):
                        err(f"{where}: because не строка")

        for key in ("semantic", "runtime"):
            value = record.get(key)
            if value is not None and not isinstance(value, dict):
                err(f"ADR-{short}: {key} не объект")
            elif isinstance(value, dict):
                if "required" in value and not isinstance(value["required"], bool):
                    err(f"ADR-{short}: {key}.required не boolean")
                if key == "semantic" and "focus" in value and not _is_str_list(value["focus"]):
                    err(f"ADR-{short}: semantic.focus не список строк")
                if key == "runtime" and "notes" in value and not isinstance(value["notes"], str):
                    err(f"ADR-{short}: runtime.notes не строка")
    return issues


def load_registry(root: Path) -> tuple[dict | None, list[RegistryIssue]]:
    path = registry_path(root)
    if not path.is_file():
        return None, []
    try:
        data = json.loads(path.read_text(encoding="utf-8"))
    except (OSError, ValueError) as exc:
        return None, [RegistryIssue("error", "ADR020", f"не прочитать/распарсить JSON: {exc}")]
    records = adr.load(root / "docs" / "adr")
    known = {r.id for r in records}
    live = {r.id for r in adr.in_force(records)}
    return data, validate_registry_data(data, known, live)


def _target_path(root: Path, rel: str) -> Path:
    return root / Path(rel)


def run_assertion(root: Path, adr_id: str, item: dict) -> AssertionResult:
    typ = item["type"]
    rel = item["path"]
    aid = item["id"]
    because = item.get("because", "")
    path = _target_path(root, rel)
    exists = path.exists()

    if typ == "path_exists":
        ok = exists
        msg = "path exists" if ok else "path missing"
    elif typ == "path_absent":
        ok = not exists
        msg = "path absent" if ok else "path still exists"
    else:
        if not exists or not path.is_file():
            return AssertionResult(adr_id, aid, typ, rel, False,
                                   "target file missing", because)
        try:
            text = path.read_text(encoding="utf-8")
        except (OSError, UnicodeDecodeError) as exc:
            return AssertionResult(adr_id, aid, typ, rel, False,
                                   f"target file unreadable: {exc}", because)
        found = re.search(item["pattern"], text, re.MULTILINE) is not None
        if typ == "regex_present":
            ok = found
            msg = "regex found" if ok else "regex not found"
        else:
            ok = not found
            msg = "regex absent" if ok else "forbidden regex found"
    return AssertionResult(adr_id, aid, typ, rel, ok, msg, because)


def verification_targets(root: Path, include_all: bool = False) -> list[adr.Adr]:
    records = adr.load(root / "docs" / "adr")
    return records if include_all else adr.in_force(records)


def collect_results(root: Path, include_all: bool = False) -> tuple[list[AssertionResult], list[RegistryIssue]]:
    """-> (results, registry issues)."""
    data, issues = load_registry(root)
    if data is None:
        return [], issues
    target_ids = {r.id for r in verification_targets(root, include_all)}
    results: list[AssertionResult] = []
    records = data.get("records", {}) if isinstance(data, dict) else {}
    for raw_id, record in records.items():
        m = re.fullmatch(r"ADR-(\d{6})-(\d{2})", str(raw_id))
        if not m:
            continue
        short = f"{m.group(1)}-{m.group(2)}"
        if short not in target_ids:
            continue
        assertions = record.get("assertions") if isinstance(record, dict) else None
        if not isinstance(assertions, list):
            continue
        for item in assertions:
            if not isinstance(item, dict):
                continue
            if item.get("type") not in ASSERTION_TYPES:
                continue
            if not isinstance(item.get("id"), str) or not isinstance(item.get("path"), str):
                continue
            if item.get("type") in {"regex_present", "regex_absent"} and not isinstance(item.get("pattern"), str):
                continue
            try:
                results.append(run_assertion(root, short, item))
            except (OSError, re.error) as exc:
                results.append(AssertionResult(short, str(item.get("id")), str(item.get("type")),
                                               str(item.get("path")), False,
                                               f"assertion execution error: {exc}",
                                               item.get("because", "")))
    return results, issues


def text_report(results: list[AssertionResult], issues: list[RegistryIssue]) -> None:
    for issue in issues:
        print(f"docs/adr/verification.json: {issue.severity} {issue.code}: {issue.message}")
    for r in results:
        if not r.passed:
            tail = f" — {r.because}" if r.because else ""
            print(f"docs/adr/verification.json: error ADR022: "
                  f"ADR-{r.adr_id}/{r.assertion_id}: {r.message} ({r.type} {r.path}){tail}")
    if not issues and not any(not r.passed for r in results):
        print(f"verify: OK ({len(results)} assertions)")


def json_report(results: list[AssertionResult], issues: list[RegistryIssue]) -> None:
    payload = {
        "issues": [issue.__dict__ for issue in issues],
        "results": [r.__dict__ for r in results],
        "summary": {
            "assertions": len(results),
            "failed": sum(1 for r in results if not r.passed),
            "errors": sum(1 for i in issues if i.severity == "error"),
            "warnings": sum(1 for i in issues if i.severity == "warning"),
        },
    }
    print(json.dumps(payload, ensure_ascii=False, indent=2))


def main(argv: list[str] | None = None) -> int:
    for stream in (sys.stdout, sys.stderr):
        try:
            stream.reconfigure(encoding="utf-8", errors="replace")
        except (AttributeError, ValueError):
            pass
    parser = argparse.ArgumentParser(description="Deterministic verification ADR")
    parser.add_argument("--root", help="корень репозитория")
    parser.add_argument("--all", action="store_true",
                        help="все ADR из registry, не только in-force accepted")
    parser.add_argument("--validate-only", action="store_true",
                        help="только схемная валидация registry, без assertions")
    parser.add_argument("--json", action="store_true", help="machine-readable output")
    args = parser.parse_args(argv)

    root = Path(args.root).resolve() if args.root else (adr.find_root() or Path.cwd())
    if args.validate_only:
        _data, issues = load_registry(root)
        results = []
    else:
        results, issues = collect_results(root, include_all=args.all)
    if args.json:
        json_report(results, issues)
    else:
        text_report(results, issues)
    failed = sum(1 for r in results if not r.passed)
    errors = sum(1 for i in issues if i.severity == "error")
    return 1 if failed or errors else 0


if __name__ == "__main__":
    raise SystemExit(main())
