#!/usr/bin/env python3
"""Валидатор машинного каталога архитектурных правил и генератор coverage report.

Каталог — consumer-owned JSON (`docs/architecture/rules.json`), validator —
generic kit tool. Проверяет:

- строгую закрытую схему catalog v1 (duplicate/unknown/missing keys, типы,
  форматы, enum, normalized POSIX пути);
- source trace: exact quote + sha256, local quote в файле, external требует
  https URL и pinned revision (network не используется);
- consistency readiness/coverage/implementation/verification;
- reference validation: check-all registry, artifacts/tests файлы,
  diagnostic в artifact + test evidence (literal или simple constant);
- freshness generated `docs/architecture/coverage.md` после нормализации
  переводов строк.

Формат находки (все находки — error):

    <path>:<line>: error ARC<code>: <message>

Коды:
    ARC001 — файл не читается / invalid JSON / duplicate JSON key / root не
             object / wrong schema_version
    ARC002 — schema: missing/unknown key, wrong type/format, invalid path/id/
             date/duplicate rule id
    ARC003 — unknown enum/category/method/kind/verification
    ARC004 — source kind/url/revision/quote/hash/local quote mismatch
    ARC005 — readiness/coverage/implementation/verification consistency
    ARC006 — unresolved check/artifact/test/diagnostic reference
    ARC007 — coverage report missing/stale

Exit codes:
    0 — находок нет
    1 — есть находки (включая unreadable/invalid catalog)
    2 — argparse/CLI usage error

Limitation: reference/test presence проверяется лексически и не доказывает
semantic quality тестов или фактическое исполнение проверок.

Запуск:
    python tools/arch-rules/check.py
    python tools/arch-rules/check.py --write-report
    python tools/arch-rules/check.py --no-report
    python tools/arch-rules/check.py --json
    python tools/arch-rules/check.py --root PATH --catalog PATH --report PATH
"""

from __future__ import annotations

import argparse
import ast
import datetime
import hashlib
import json
import os
import re
import sys
import tempfile
from dataclasses import dataclass, field
from pathlib import Path

CATALOG_REL = "docs/architecture/rules.json"
REPORT_REL = "docs/architecture/coverage.md"
CHECK_ALL_REL = "tools/check-all/check_all.py"

READINESS_ENUM = (
    "ready",
    "partial",
    "review_only",
    "planned",
    "not_reproducible",
)
COVERAGE_ENUM = ("full", "scoped", "indirect", "none")
SEVERITY_ENUM = ("critical", "high", "medium", "low")
VERIFICATION_ENUM = ("positive_negative", "positive_only", "none")
KIND_ENUM = ("check-all", "tool", "process", "review")
SOURCE_KIND_ENUM = ("local", "external")

TOP_KEYS = (
    "schema_version",
    "id",
    "version",
    "categories",
    "methods",
    "readiness",
    "coverage",
    "rules",
)
RULE_KEYS = (
    "id",
    "category",
    "title",
    "severity",
    "statement",
    "source",
    "check",
    "owner_decisions",
)
SOURCE_KEYS = (
    "kind",
    "path",
    "anchor",
    "url",
    "revision",
    "quote",
    "quote_sha256",
)
CHECK_KEYS = (
    "methods",
    "how",
    "readiness",
    "coverage",
    "limitations",
    "implementation",
)
IMPL_KEYS = (
    "kind",
    "check",
    "diagnostics",
    "artifacts",
    "tests",
    "verification",
    "test_exemption_reason",
    "notes",
)
OWNER_DECISION_KEYS = ("id", "date", "authority", "decision")

CATALOG_ID_RE = re.compile(r"^[a-z0-9][a-z0-9-]*$")
RULE_ID_RE = re.compile(r"^[A-Z0-9][A-Z0-9-]*$")
DATE_RE = re.compile(r"^\d{4}-\d{2}-\d{2}$")
SHA256_RE = re.compile(r"^[0-9a-f]{64}$")
REVISION_RE = re.compile(r"^[0-9a-f]{40}$")


@dataclass(frozen=True)
class Finding:
    path: str
    line: int
    code: str
    message: str

    def render(self) -> str:
        return f"{self.path}:{self.line}: error {self.code}: {self.message}"


class DuplicateKeyError(ValueError):
    def __init__(self, key: str) -> None:
        super().__init__(key)
        self.key = key


def _pairs_no_duplicates(pairs: list[tuple[str, object]]) -> dict:
    data: dict = {}
    for key, value in pairs:
        if key in data:
            raise DuplicateKeyError(key)
        data[key] = value
    return data


def _norm(path: str) -> str:
    return path.replace("\\", "/")


def display_path(path: Path, root: Path) -> str:
    """Repo-relative POSIX, если путь внутри root; иначе normalized input."""
    try:
        return path.resolve().relative_to(root.resolve()).as_posix()
    except ValueError:
        return _norm(path.as_posix())


def normalize_newlines(text: str) -> str:
    return text.replace("\r\n", "\n").replace("\r", "\n")


def is_normalized_repo_path(value: object) -> bool:
    """Нормализованный относительный POSIX путь без escape/backslash/absolute."""
    if not isinstance(value, str) or not value:
        return False
    if value != value.strip():
        return False
    if "\\" in value:
        return False
    if value.startswith("/") or value.startswith("./"):
        return False
    if re.match(r"^[A-Za-z]:", value):
        return False
    if "//" in value:
        return False
    parts = value.split("/")
    if any(part in ("", ".", "..") for part in parts):
        return False
    return True


@dataclass
class Validator:
    root: Path
    catalog_path: Path
    report_path: Path
    catalog_display: str
    report_display: str
    findings: list[Finding] = field(default_factory=list)
    _check_registry: set[str] | None = None
    _check_all_text: str | None = None

    def add(self, code: str, message: str, *, path: str | None = None,
            line: int = 1) -> None:
        self.findings.append(
            Finding(path or self.catalog_display, line, code, message)
        )

    def check_registry(self) -> set[str]:
        if self._check_registry is None:
            self._check_registry = self._load_check_registry()
        return self._check_registry

    def _load_check_registry(self) -> set[str]:
        path = self.root / CHECK_ALL_REL
        names: set[str] = set()
        try:
            source = path.read_text(encoding="utf-8")
        except OSError:
            return names
        try:
            tree = ast.parse(source)
        except SyntaxError:
            return names
        for node in ast.walk(tree):
            if not isinstance(node, ast.Call):
                continue
            func = node.func
            if not (isinstance(func, ast.Name) and func.id == "Check"):
                continue
            if not node.args:
                continue
            first = node.args[0]
            if isinstance(first, ast.Constant) and isinstance(first.value, str):
                names.add(first.value)
        return names

    def check_all_text(self) -> str:
        if self._check_all_text is None:
            path = self.root / CHECK_ALL_REL
            try:
                self._check_all_text = path.read_text(encoding="utf-8")
            except OSError:
                self._check_all_text = ""
        return self._check_all_text


def _is_int(value: object) -> bool:
    return isinstance(value, int) and not isinstance(value, bool)


def _is_nonempty_str(value: object) -> bool:
    return isinstance(value, str) and value != ""


def _is_valid_date(value: object) -> bool:
    if not isinstance(value, str) or not DATE_RE.match(value):
        return False
    try:
        datetime.date.fromisoformat(value)
    except ValueError:
        return False
    return True


def _check_exact_keys(v: Validator, obj: dict, keys: tuple[str, ...],
                      ctx: str, code: str = "ARC002") -> None:
    present = set(obj.keys())
    expected = set(keys)
    for missing in sorted(expected - present):
        v.add(code, f"{ctx}: отсутствует ключ `{missing}`")
    for unknown in sorted(present - expected):
        v.add(code, f"{ctx}: неизвестный ключ `{unknown}`")


def _check_string_list(v: Validator, value: object, ctx: str, *,
                       allow_empty: bool, label: str = "") -> list[str] | None:
    if not isinstance(value, list):
        v.add("ARC002", f"{ctx}: ожидается список строк")
        return None
    if not allow_empty and not value:
        v.add("ARC002", f"{ctx}: список не должен быть пустым")
    result: list[str] = []
    for index, item in enumerate(value):
        if not _is_nonempty_str(item):
            v.add("ARC002", f"{ctx}[{index}]: ожидается непустая строка")
            continue
        result.append(item)
    return result


def _check_path_list(v: Validator, value: object, ctx: str, *,
                     allow_empty: bool) -> list[str] | None:
    items = _check_string_list(v, value, ctx, allow_empty=allow_empty)
    if items is None:
        return None
    for index, item in enumerate(value):
        if isinstance(item, str) and not is_normalized_repo_path(item):
            v.add("ARC002",
                  f"{ctx}[{index}]: путь не нормализован (POSIX repo-relative): "
                  f"{item!r}")
    return items


def _load_catalog(v: Validator) -> dict | None:
    try:
        text = v.catalog_path.read_text(encoding="utf-8")
    except OSError as exc:
        v.add("ARC001", f"файл каталога не читается: {exc}")
        return None
    try:
        data = json.loads(text, object_pairs_hook=_pairs_no_duplicates)
    except DuplicateKeyError as exc:
        v.add("ARC001", f"duplicate JSON key: `{exc.key}`")
        return None
    except json.JSONDecodeError as exc:
        v.add("ARC001", f"invalid JSON: {exc.msg}", line=exc.lineno)
        return None
    if not isinstance(data, dict):
        v.add("ARC001", "корневой JSON обязан быть object")
        return None
    return data


def validate_catalog(v: Validator) -> dict | None:
    data = _load_catalog(v)
    if data is None:
        return None

    # schema_version: отсутствие — обычный missing key (ARC002), неверное
    # значение — ARC001 по контракту кодов.
    if "schema_version" in data:
        sv = data["schema_version"]
        if not _is_int(sv) or sv != 1:
            v.add("ARC001", f"schema_version: ожидается 1, получено {sv!r}")
            return None

    _check_exact_keys(v, data, TOP_KEYS, "catalog")

    if "id" in data:
        cid = data["id"]
        if not (_is_nonempty_str(cid) and CATALOG_ID_RE.match(cid)):
            v.add("ARC002", "id: невалидный catalog id (нужен ^[a-z0-9][a-z0-9-]*$)")
    if "version" in data and not _is_valid_date(data["version"]):
        v.add("ARC002", "version: ожидается дата YYYY-MM-DD")

    for dict_key in ("categories", "methods", "readiness", "coverage"):
        if dict_key not in data:
            continue
        value = data[dict_key]
        if not isinstance(value, dict) or not value:
            v.add("ARC002", f"{dict_key}: ожидается непустой object ID -> строка")
            continue
        for key in sorted(value.keys()):
            if not _is_nonempty_str(key):
                v.add("ARC002", f"{dict_key}: пустой ключ")
                continue
            if not _is_nonempty_str(value[key]):
                v.add("ARC002", f"{dict_key}.{key}: ожидается непустая строка")
            if dict_key == "readiness" and key not in READINESS_ENUM:
                v.add("ARC003", f"{dict_key}.{key}: неизвестный enum readiness")
            if dict_key == "coverage" and key not in COVERAGE_ENUM:
                v.add("ARC003", f"{dict_key}.{key}: неизвестный enum coverage")

    rules = data.get("rules")
    if not isinstance(rules, list):
        if "rules" in data:
            v.add("ARC002", "rules: ожидается список")
        return data

    categories = data.get("categories") if isinstance(data.get("categories"), dict) else {}
    methods = data.get("methods") if isinstance(data.get("methods"), dict) else {}

    seen_rule_ids: set[str] = set()
    for index, rule in enumerate(rules):
        ctx = f"rules[{index}]"
        if not isinstance(rule, dict):
            v.add("ARC002", f"{ctx}: ожидается object")
            continue
        _check_exact_keys(v, rule, RULE_KEYS, ctx)

        rid = rule.get("id")
        if "id" in rule:
            if not (_is_nonempty_str(rid) and RULE_ID_RE.match(rid)):
                v.add("ARC002",
                      f"{ctx}.id: невалидный id (нужен ^[A-Z0-9][A-Z0-9-]*$)")
            elif rid in seen_rule_ids:
                v.add("ARC002", f"{ctx}.id: duplicate rule id `{rid}`")
            else:
                seen_rule_ids.add(rid)

        for key in ("title", "statement"):
            if key in rule and not _is_nonempty_str(rule[key]):
                v.add("ARC002", f"{ctx}.{key}: ожидается непустая строка")

        if "category" in rule:
            cat = rule["category"]
            if not _is_nonempty_str(cat):
                v.add("ARC002", f"{ctx}.category: ожидается непустая строка")
            elif cat not in categories:
                v.add("ARC003", f"{ctx}.category: неизвестная категория `{cat}`")

        if "severity" in rule:
            sev = rule["severity"]
            if not isinstance(sev, str):
                v.add("ARC002", f"{ctx}.severity: ожидается строка")
            elif sev not in SEVERITY_ENUM:
                v.add("ARC003", f"{ctx}.severity: неизвестный enum `{sev}`")

        source_valid = False
        if "source" in rule:
            source_valid = _validate_source(v, rule["source"], ctx + ".source")
        check_ctx = ctx + ".check"
        if "check" in rule:
            _validate_check(v, rule["check"], check_ctx, methods,
                            source_valid=source_valid)
        if "owner_decisions" in rule:
            _validate_owner_decisions(v, rule["owner_decisions"],
                                      ctx + ".owner_decisions")
    return data


def _validate_source(v: Validator, source: object, ctx: str) -> bool:
    if not isinstance(source, dict):
        v.add("ARC002", f"{ctx}: ожидается object")
        return False
    _check_exact_keys(v, source, SOURCE_KEYS, ctx)
    kind = source.get("kind")
    kind_ok = isinstance(kind, str) and kind in SOURCE_KIND_ENUM
    if "kind" in source and not kind_ok:
        v.add("ARC004", f"{ctx}.kind: ожидается local|external, получено {kind!r}")

    path_value = source.get("path")
    path_ok = isinstance(path_value, str) and is_normalized_repo_path(path_value)
    if "path" in source:
        if not isinstance(path_value, str) or not path_value:
            v.add("ARC002", f"{ctx}.path: ожидается непустая строка")
        elif not path_ok:
            v.add("ARC002",
                  f"{ctx}.path: путь не нормализован (POSIX relative): "
                  f"{path_value!r}")

    if "anchor" in source:
        anchor = source["anchor"]
        if anchor is not None and not _is_nonempty_str(anchor):
            v.add("ARC002", f"{ctx}.anchor: ожидается непустая строка или null")

    quote = source.get("quote")
    quote_ok = _is_nonempty_str(quote)
    if "quote" in source:
        if not quote_ok:
            v.add("ARC004", f"{ctx}.quote: ожидается непустая строка")
        else:
            if "\r" in quote:
                v.add("ARC004", f"{ctx}.quote: содержит CR; нужен canonical LF")
            if quote.endswith("\n"):
                v.add("ARC004", f"{ctx}.quote: не должен заканчиваться переводом строки")

    quote_hash = source.get("quote_sha256")
    hash_ok = isinstance(quote_hash, str) and bool(SHA256_RE.match(quote_hash))
    if "quote_sha256" in source:
        if not hash_ok:
            v.add("ARC002",
                  f"{ctx}.quote_sha256: ожидается 64 lowercase hex")
        elif quote_ok:
            actual = hashlib.sha256(quote.encode("utf-8")).hexdigest()
            if actual != quote_hash:
                v.add("ARC004",
                      f"{ctx}.quote_sha256: hash не совпадает с quote "
                      f"(ожидается {actual})")

    if kind == "external":
        url = source.get("url")
        if not (isinstance(url, str) and url.startswith("https://")):
            v.add("ARC004", f"{ctx}.url: для external требуется https URL")
        revision = source.get("revision")
        if not isinstance(revision, str):
            v.add("ARC004", f"{ctx}.revision: для external обязателен 40-hex commit")
        elif not REVISION_RE.match(revision):
            v.add("ARC004",
                  f"{ctx}.revision: ожидается 40 lowercase hex commit, "
                  f"получено {revision!r}")
    elif kind == "local":
        if source.get("url") is not None:
            v.add("ARC004", f"{ctx}.url: для local source ожидается null")
        if source.get("revision") is not None:
            v.add("ARC004", f"{ctx}.revision: для local source ожидается null")
        if path_ok:
            target = v.root / path_value
            try:
                if not target.resolve().is_relative_to(v.root.resolve()):
                    path_ok = False
                    v.add("ARC004", f"{ctx}.path: путь выходит за пределы root")
            except OSError:
                path_ok = False
            if path_ok and not target.is_file():
                v.add("ARC004", f"{ctx}.path: local source файл не найден: {path_value}")
            elif path_ok and quote_ok:
                try:
                    text = normalize_newlines(target.read_text(encoding="utf-8"))
                except (OSError, UnicodeDecodeError) as exc:
                    v.add("ARC004", f"{ctx}.path: файл не читается: {exc}")
                else:
                    if quote not in text:
                        v.add("ARC004",
                              f"{ctx}.quote: exact quote не найден в {path_value}")

    return kind_ok and path_ok and quote_ok and hash_ok


def _validate_owner_decisions(v: Validator, value: object, ctx: str) -> None:
    if not isinstance(value, list):
        v.add("ARC002", f"{ctx}: ожидается список")
        return
    seen: set[str] = set()
    for index, item in enumerate(value):
        item_ctx = f"{ctx}[{index}]"
        if not isinstance(item, dict):
            v.add("ARC002", f"{item_ctx}: ожидается object")
            continue
        _check_exact_keys(v, item, OWNER_DECISION_KEYS, item_ctx)
        if "id" in item:
            oid = item["id"]
            if not _is_nonempty_str(oid):
                v.add("ARC002", f"{item_ctx}.id: ожидается непустая строка")
            elif oid in seen:
                v.add("ARC002", f"{item_ctx}.id: duplicate owner decision id `{oid}`")
            else:
                seen.add(oid)
        if "date" in item and not _is_valid_date(item["date"]):
            v.add("ARC002", f"{item_ctx}.date: ожидается дата YYYY-MM-DD")
        for key in ("authority", "decision"):
            if key in item and not _is_nonempty_str(item[key]):
                v.add("ARC002", f"{item_ctx}.{key}: ожидается непустая строка")


def _validate_check(v: Validator, check: object, ctx: str,
                    methods: dict, *, source_valid: bool) -> None:
    if not isinstance(check, dict):
        v.add("ARC002", f"{ctx}: ожидается object")
        return
    _check_exact_keys(v, check, CHECK_KEYS, ctx)

    method_keys: list[str] | None = None
    if "methods" in check:
        method_keys = _check_string_list(
            v, check["methods"], ctx + ".methods", allow_empty=False
        )
        if method_keys is not None:
            for index, method in enumerate(check["methods"]):
                if isinstance(method, str) and method and method not in methods:
                    v.add("ARC003",
                          f"{ctx}.methods[{index}]: неизвестный method `{method}`")

    if "how" in check and not _is_nonempty_str(check["how"]):
        v.add("ARC002", f"{ctx}.how: ожидается непустая строка")

    readiness_ok = False
    if "readiness" in check:
        readiness = check["readiness"]
        if not isinstance(readiness, str):
            v.add("ARC002", f"{ctx}.readiness: ожидается строка")
        elif readiness not in READINESS_ENUM:
            v.add("ARC003", f"{ctx}.readiness: неизвестный enum `{readiness}`")
        else:
            readiness_ok = True

    coverage_ok = False
    if "coverage" in check:
        coverage = check["coverage"]
        if not isinstance(coverage, str):
            v.add("ARC002", f"{ctx}.coverage: ожидается строка")
        elif coverage not in COVERAGE_ENUM:
            v.add("ARC003", f"{ctx}.coverage: неизвестный enum `{coverage}`")
        else:
            coverage_ok = True

    limitations: list[str] | None = None
    if "limitations" in check:
        limitations = _check_string_list(
            v, check["limitations"], ctx + ".limitations", allow_empty=True
        )

    impl_states: list[dict] = []
    if "implementation" in check:
        raw_impl = check["implementation"]
        if not isinstance(raw_impl, list):
            v.add("ARC002", f"{ctx}.implementation: ожидается список")
        else:
            for index, entry in enumerate(raw_impl):
                state = _validate_implementation(
                    v, entry, f"{ctx}.implementation[{index}]",
                    registry=v.check_registry(),
                    check_all_text=v.check_all_text(),
                )
                if state is not None:
                    impl_states.append(state)

    # Consistency at rule/check level.
    if readiness_ok and check.get("readiness") == "ready":
        if not _has_ready_evidence(impl_states):
            v.add("ARC005",
                  f"{ctx}.readiness: `ready` требует implementation kind "
                  "check-all|tool с непустыми artifacts и либо "
                  "verification=positive_negative с tests, либо непустым "
                  "test_exemption_reason")

    if coverage_ok and readiness_ok:
        coverage = check.get("coverage")
        readiness = check.get("readiness")
        lims = limitations if limitations is not None else []
        if coverage == "full":
            if readiness != "ready":
                v.add("ARC005",
                      f"{ctx}.coverage: `full` требует readiness=ready")
            if lims:
                v.add("ARC005",
                      f"{ctx}.coverage: `full` требует пустого limitations")
        elif coverage in ("scoped", "indirect") and not lims:
            v.add("ARC005",
                  f"{ctx}.coverage: `{coverage}` требует непустого limitations")


def _has_ready_evidence(impl_states: list[dict]) -> bool:
    for state in impl_states:
        if state.get("kind") not in ("check-all", "tool"):
            continue
        if not state.get("artifacts"):
            continue
        if (state.get("verification") == "positive_negative"
                and state.get("tests")):
            return True
        if state.get("test_exemption_reason"):
            return True
    return False


def _validate_implementation(v: Validator, entry: object, ctx: str, *,
                             registry: set[str],
                             check_all_text: str) -> dict | None:
    if not isinstance(entry, dict):
        v.add("ARC002", f"{ctx}: ожидается object")
        return None
    _check_exact_keys(v, entry, IMPL_KEYS, ctx)

    kind = entry.get("kind")
    kind_ok = isinstance(kind, str) and kind in KIND_ENUM
    if "kind" in entry and not kind_ok:
        v.add("ARC003", f"{ctx}.kind: неизвестный enum `{kind!r}`")

    check_name = entry.get("check")
    check_ok = check_name is None or _is_nonempty_str(check_name)
    if "check" in entry and not check_ok:
        v.add("ARC002", f"{ctx}.check: ожидается непустая строка или null")

    diagnostics: list[str] | None = None
    if "diagnostics" in entry:
        diagnostics = _check_string_list(
            v, entry["diagnostics"], ctx + ".diagnostics", allow_empty=True
        )

    artifacts: list[str] | None = None
    if "artifacts" in entry:
        artifacts = _check_path_list(
            v, entry["artifacts"], ctx + ".artifacts", allow_empty=True
        )
    tests: list[str] | None = None
    if "tests" in entry:
        tests = _check_path_list(v, entry["tests"], ctx + ".tests", allow_empty=True)

    verification = entry.get("verification")
    verification_ok = isinstance(verification, str) and verification in VERIFICATION_ENUM
    if "verification" in entry and not verification_ok:
        v.add("ARC003", f"{ctx}.verification: неизвестный enum `{verification!r}`")

    exemption = entry.get("test_exemption_reason")
    if "test_exemption_reason" in entry:
        if exemption is not None and not _is_nonempty_str(exemption):
            v.add("ARC002",
                  f"{ctx}.test_exemption_reason: ожидается непустая строка или null")

    notes = entry.get("notes")
    notes_ok = notes is None or _is_nonempty_str(notes)
    if "notes" in entry and not notes_ok:
        v.add("ARC002", f"{ctx}.notes: ожидается непустая строка или null")

    # Implementation kind matrix.
    if kind_ok:
        diags = diagnostics or []
        arts = artifacts or []
        if kind == "check-all":
            if not _is_nonempty_str(check_name):
                v.add("ARC005", f"{ctx}.check: kind=check-all требует непустой check")
            if not diags:
                v.add("ARC005",
                      f"{ctx}.diagnostics: kind=check-all требует непустой diagnostics")
            if not arts:
                v.add("ARC005",
                      f"{ctx}.artifacts: kind=check-all требует непустой artifacts")
        elif kind == "tool":
            if check_name is not None:
                v.add("ARC005", f"{ctx}.check: kind=tool требует null")
            if not arts:
                v.add("ARC005", f"{ctx}.artifacts: kind=tool требует непустой artifacts")
        elif kind in ("process", "review"):
            if check_name is not None:
                v.add("ARC005", f"{ctx}.check: kind={kind} требует null")
            if diags:
                v.add("ARC005", f"{ctx}.diagnostics: kind={kind} требует пустой diagnostics")

    # verification/tests consistency.
    if verification_ok:
        tlist = tests or []
        if verification in ("positive_negative", "positive_only") and not tlist:
            v.add("ARC005",
                  f"{ctx}.verification: `{verification}` требует непустого tests")
        if verification == "none" and tlist:
            v.add("ARC005",
                  f"{ctx}.verification: `none` требует пустого tests")
        if kind == "process" and verification == "positive_negative":
            if not _is_nonempty_str(notes):
                v.add("ARC005",
                      f"{ctx}.notes: process positive_negative обязан назвать "
                      "exact positive/negative pair")

    # Reference validation: artifacts/tests файлы.
    for label, paths in (("artifacts", artifacts), ("tests", tests)):
        if paths is None:
            continue
        for index, rel in enumerate(paths):
            if not is_normalized_repo_path(rel):
                continue  # уже ARC002
            target = v.root / rel
            try:
                inside = target.resolve().is_relative_to(v.root.resolve())
            except OSError:
                inside = False
            if not inside:
                v.add("ARC006", f"{ctx}.{label}[{index}]: путь вне root: {rel}")
            elif not target.is_file():
                v.add("ARC006", f"{ctx}.{label}[{index}]: файл не найден: {rel}")

    # check-all registry.
    if kind == "check-all" and _is_nonempty_str(check_name):
        if check_name not in registry:
            v.add("ARC006",
                  f"{ctx}.check: check `{check_name}` не найден в CHECKS "
                  f"({CHECK_ALL_REL})")

    # Diagnostic presence + test evidence.
    if diagnostics:
        artifact_texts: list[str] = []
        artifact_paths: list[Path] = []
        for rel in artifacts or []:
            if not is_normalized_repo_path(rel):
                continue
            path = v.root / rel
            if path.is_file():
                artifact_paths.append(path)
                try:
                    artifact_texts.append(path.read_text(encoding="utf-8"))
                except (OSError, UnicodeDecodeError):
                    pass
        evidence_bank = "\n".join(artifact_texts) + "\n" + check_all_text
        for diag_index, diag in enumerate(diagnostics):
            if diag not in evidence_bank:
                v.add("ARC006",
                      f"{ctx}.diagnostics[{diag_index}]: diagnostic `{diag}` не "
                      "найден в implementation artifacts или check_all.py")
            if verification_ok and verification in ("positive_negative", "positive_only"):
                if not _diagnostic_in_tests(diag, tests or [], artifact_paths, v.root):
                    v.add("ARC006",
                          f"{ctx}.diagnostics[{diag_index}]: diagnostic `{diag}` "
                          "не представлен в tests ни literal, ни constant name")

    return {
        "kind": kind if kind_ok else None,
        "artifacts": [rel for rel in (artifacts or []) if _is_nonempty_str(rel)],
        "tests": [rel for rel in (tests or []) if _is_nonempty_str(rel)],
        "verification": verification if verification_ok else None,
        "test_exemption_reason": exemption if _is_nonempty_str(exemption) else None,
    }


def _diagnostic_in_tests(diagnostic: str, tests: list[str],
                         artifact_paths: list[Path], root: Path) -> bool:
    test_texts: list[str] = []
    for rel in tests:
        if not is_normalized_repo_path(rel):
            continue
        path = root / rel
        if not path.is_file():
            continue
        try:
            test_texts.append(path.read_text(encoding="utf-8"))
        except (OSError, UnicodeDecodeError):
            continue
    for text in test_texts:
        if diagnostic in text:
            return True
    constant_names: set[str] = set()
    for path in artifact_paths:
        if path.suffix.lower() != ".py":
            continue
        try:
            tree = ast.parse(path.read_text(encoding="utf-8"))
        except (OSError, UnicodeDecodeError, SyntaxError):
            continue
        for node in tree.body:
            if not isinstance(node, ast.Assign):
                continue
            if len(node.targets) != 1 or not isinstance(node.targets[0], ast.Name):
                continue
            value = node.value
            if (isinstance(value, ast.Constant) and isinstance(value.value, str)
                    and value.value == diagnostic):
                constant_names.add(node.targets[0].id)
    for name in sorted(constant_names):
        pattern = re.compile(rf"(?<![A-Za-z0-9_]){re.escape(name)}(?![A-Za-z0-9_])")
        for text in test_texts:
            if pattern.search(text):
                return True
    return False


def summarize(catalog: dict | None) -> dict:
    rules = []
    if isinstance(catalog, dict) and isinstance(catalog.get("rules"), list):
        rules = [r for r in catalog["rules"] if isinstance(r, dict)]
    findings_by_code: dict[str, int] = {}
    by_readiness: dict[str, int] = {}
    by_coverage: dict[str, int] = {}
    for rule in rules:
        check = rule.get("check")
        if not isinstance(check, dict):
            continue
        readiness = check.get("readiness")
        if isinstance(readiness, str):
            by_readiness[readiness] = by_readiness.get(readiness, 0) + 1
        coverage = check.get("coverage")
        if isinstance(coverage, str):
            by_coverage[coverage] = by_coverage.get(coverage, 0) + 1
    return {
        "rules_total": len(rules),
        "by_readiness": {k: by_readiness[k] for k in sorted(by_readiness)},
        "by_coverage": {k: by_coverage[k] for k in sorted(by_coverage)},
    }


def _stable_cell(value: object) -> str:
    text = str(value).replace("\n", " ").replace("|", "\\|")
    return text


def _counts_by(rules: list[dict], getter, keys: list[str]) -> dict[str, int]:
    counts = {key: 0 for key in keys}
    for rule in rules:
        value = getter(rule)
        if isinstance(value, str):
            counts[value] = counts.get(value, 0) + 1
    return {key: counts[key] for key in sorted(counts)}


def render_report(catalog: dict) -> str:
    rules = sorted(
        (r for r in catalog.get("rules", []) if isinstance(r, dict)),
        key=lambda r: str(r.get("id", "")),
    )
    readiness_keys = [
        k for k in catalog.get("readiness", {}) if isinstance(k, str)
    ] or list(READINESS_ENUM)
    coverage_keys = [
        k for k in catalog.get("coverage", {}) if isinstance(k, str)
    ] or list(COVERAGE_ENUM)
    category_keys = [
        k for k in catalog.get("categories", {}) if isinstance(k, str)
    ] or sorted({str(r.get("category", "")) for r in rules})

    readiness_counts = _counts_by(
        rules, lambda r: (r.get("check") or {}).get("readiness"), readiness_keys
    )
    coverage_counts = _counts_by(
        rules, lambda r: (r.get("check") or {}).get("coverage"), coverage_keys
    )
    category_counts = _counts_by(rules, lambda r: r.get("category"), category_keys)

    lines: list[str] = [
        "# Coverage архитектурных правил",
        "",
        "<!-- GENERATED by tools/arch-rules/check.py; не править руками -->",
        "",
        f"- Каталог: `{catalog.get('id', '')}`",
        f"- Версия: `{catalog.get('version', '')}`",
        "",
        "## Сводка",
        "",
        "### По readiness",
        "",
    ]
    for key in sorted(readiness_counts):
        lines.append(f"- `{key}`: {readiness_counts[key]}")
    lines += ["", "### По coverage", ""]
    for key in sorted(coverage_counts):
        lines.append(f"- `{key}`: {coverage_counts[key]}")
    lines += ["", "### По категориям", ""]
    for key in sorted(category_counts):
        lines.append(f"- `{key}`: {category_counts[key]}")

    lines += [
        "",
        "## Правила",
        "",
        "| ID | Категория | Severity | Readiness | Coverage | Methods | "
        "Implementation checks | Ограничений |",
        "| --- | --- | --- | --- | --- | --- | --- | --- |",
    ]
    for rule in rules:
        check = rule.get("check") if isinstance(rule.get("check"), dict) else {}
        methods = check.get("methods") if isinstance(check.get("methods"), list) else []
        methods_text = ", ".join(f"`{_stable_cell(m)}`" for m in methods) or "нет"
        impls = check.get("implementation")
        impl_parts: list[str] = []
        if isinstance(impls, list):
            for impl in impls:
                if not isinstance(impl, dict):
                    continue
                kind = impl.get("kind") or "?"
                name = impl.get("check")
                impl_parts.append(
                    f"`{_stable_cell(kind)}:{_stable_cell(name)}`"
                    if isinstance(name, str) and name
                    else f"`{_stable_cell(kind)}`"
                )
        impl_text = ", ".join(impl_parts) or "нет"
        limitations = check.get("limitations")
        lim_count = len(limitations) if isinstance(limitations, list) else 0
        lines.append(
            "| "
            + " | ".join(
                [
                    f"`{_stable_cell(rule.get('id', ''))}`",
                    _stable_cell(rule.get("category", "")),
                    _stable_cell(rule.get("severity", "")),
                    _stable_cell(check.get("readiness", "")),
                    _stable_cell(check.get("coverage", "")),
                    methods_text,
                    impl_text,
                    str(lim_count),
                ]
            )
            + " |"
        )

    lines += ["", "## Неполное покрытие", ""]
    incomplete = [
        r for r in rules
        if (r.get("check") or {}).get("coverage") != "full"
        or (r.get("check") or {}).get("readiness") != "ready"
    ]
    if not incomplete:
        lines.append("Правил с неполным покрытием нет.")
    for rule in incomplete:
        check = rule.get("check") if isinstance(rule.get("check"), dict) else {}
        lines += [
            f"### `{rule.get('id', '')}`",
            "",
            f"- readiness: `{check.get('readiness', '')}`",
            f"- coverage: `{check.get('coverage', '')}`",
            "- limitations:",
        ]
        limitations = check.get("limitations")
        if isinstance(limitations, list) and limitations:
            for item in limitations:
                lines.append(f"  - {_stable_cell(item)}")
        else:
            lines.append("  - нет")

    lines += [
        "",
        "## Ограничение",
        "",
        "Reference/test presence проверяется лексически и не доказывает "
        "semantic quality или фактическое исполнение проверок.",
        "",
    ]
    return "\n".join(lines)


def check_report_freshness(v: Validator, catalog: dict) -> None:
    canonical = render_report(catalog)
    if not v.report_path.is_file():
        v.add("ARC007", f"coverage report отсутствует: {v.report_display}",
              path=v.report_display)
        return
    try:
        actual = v.report_path.read_text(encoding="utf-8")
    except OSError as exc:
        v.add("ARC007", f"coverage report не читается: {exc}",
              path=v.report_display)
        return
    if normalize_newlines(actual) != canonical:
        v.add("ARC007",
              f"coverage report устарел — запустите check.py --write-report",
              path=v.report_display)


def write_report(v: Validator, catalog: dict) -> None:
    canonical = render_report(catalog)
    v.report_path.parent.mkdir(parents=True, exist_ok=True)
    handle = tempfile.NamedTemporaryFile(
        mode="w",
        encoding="utf-8",
        newline="\n",
        dir=str(v.report_path.parent),
        prefix=".coverage.",
        suffix=".tmp",
        delete=False,
    )
    tmp_path = Path(handle.name)
    try:
        handle.write(canonical)
        handle.close()
        os.replace(tmp_path, v.report_path)
    except BaseException:
        try:
            handle.close()
        except OSError:
            pass
        try:
            tmp_path.unlink()
        except OSError:
            pass
        raise


def _findings_payload(findings: list[Finding]) -> list[dict]:
    ordered = sorted(findings, key=lambda f: (f.path, f.line, f.code, f.message))
    return [
        {
            "path": f.path,
            "line": f.line,
            "severity": "error",
            "code": f.code,
            "message": f.message,
        }
        for f in ordered
    ]


def output_result(findings: list[Finding], catalog: dict | None,
                  as_json: bool) -> None:
    ordered = sorted(findings, key=lambda f: (f.path, f.line, f.code, f.message))
    if as_json:
        summary = summarize(catalog)
        by_code: dict[str, int] = {}
        for finding in ordered:
            by_code[finding.code] = by_code.get(finding.code, 0) + 1
        payload = {
            "findings": _findings_payload(ordered),
            "summary": {
                "rules_total": summary["rules_total"],
                "findings_total": len(ordered),
                "findings_by_code": {k: by_code[k] for k in sorted(by_code)},
                "by_readiness": summary["by_readiness"],
                "by_coverage": summary["by_coverage"],
            },
        }
        print(json.dumps(payload, ensure_ascii=False, indent=2))
        return
    for finding in ordered:
        print(finding.render())


def build_parser() -> argparse.ArgumentParser:
    parser = argparse.ArgumentParser(
        description="Валидатор машинного каталога архитектурных правил"
    )
    parser.add_argument("--root", help="корень репозитория (по умолчанию cwd)")
    parser.add_argument("--catalog", help="путь к rules.json (относительно root)")
    parser.add_argument("--report", help="путь к coverage.md (относительно root)")
    group = parser.add_mutually_exclusive_group()
    group.add_argument(
        "--write-report",
        action="store_true",
        help="перегенерировать report после успешной валидации catalog",
    )
    group.add_argument(
        "--no-report",
        action="store_true",
        help="не проверять наличие/актуальность report",
    )
    parser.add_argument(
        "--json",
        action="store_true",
        help="machine-readable вывод (findings + summary)",
    )
    return parser


def resolve_path(root: Path, raw: str | None, default_rel: str) -> Path:
    if raw is None:
        return root / default_rel
    path = Path(raw)
    if not path.is_absolute():
        path = root / path
    return path


def main(argv: list[str] | None = None) -> int:
    for stream in (sys.stdout, sys.stderr):
        try:
            stream.reconfigure(encoding="utf-8", errors="replace")
        except (AttributeError, ValueError):
            pass
    args = build_parser().parse_args(argv)
    root = Path(args.root).resolve() if args.root else Path.cwd().resolve()
    catalog_path = resolve_path(root, args.catalog, CATALOG_REL)
    report_path = resolve_path(root, args.report, REPORT_REL)

    def new_validator() -> Validator:
        return Validator(
            root=root,
            catalog_path=catalog_path,
            report_path=report_path,
            catalog_display=display_path(catalog_path, root),
            report_display=display_path(report_path, root),
        )

    if args.write_report:
        v = new_validator()
        catalog = validate_catalog(v)
        if v.findings or catalog is None:
            output_result(v.findings, catalog, args.json)
            return 1
        write_report(v, catalog)
        v2 = new_validator()
        catalog2 = validate_catalog(v2)
        if not v2.findings and catalog2 is not None:
            check_report_freshness(v2, catalog2)
        output_result(v2.findings, catalog2, args.json)
        return 1 if v2.findings else 0

    v = new_validator()
    catalog = validate_catalog(v)
    if not v.findings and catalog is not None and not args.no_report:
        check_report_freshness(v, catalog)
    output_result(v.findings, catalog, args.json)
    return 1 if v.findings else 0


if __name__ == "__main__":
    raise SystemExit(main())
