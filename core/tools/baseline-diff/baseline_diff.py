#!/usr/bin/env python3
"""baseline-diff — общий engine snapshot/diff diagnostics для статических проверок.

Schema v1 контракт: см. README.md в этом каталоге и
specs/changes/static-baseline-diff/design.md в потребителе.

Потребители: bsl-check (check-bsl.py, внутри harness) и spec-lint
(tools/spec-lint/spec_lint.py, materialized путь tools/baseline-diff/).
Stdlib only; каталог с дефисом — не package, загрузка через importlib.util.
"""

from __future__ import annotations

import hashlib
import json
import os
import re
import tempfile
from collections import defaultdict, deque
from datetime import datetime, timezone
from pathlib import Path, PurePosixPath
from typing import Any, Iterable, Mapping, TypedDict

SCHEMA_VERSION = 1
GLOBAL_PATH = "<global>"


class BaselineError(RuntimeError):
    """Operational/stale baseline failure. CLI-адаптеры мапят в exit 2."""


class Diagnostic(TypedDict, total=False):
    """Diagnostic record в schema v1 (все поля, кроме обязательных по смыслу)."""

    path: str | None
    line: int | None
    column: int | None
    severity: str
    code: str
    message: str


# ---------------------------------------------------------------------------
# Нормализация и canonical JSON
# ---------------------------------------------------------------------------


def normalize_ws(text: Any) -> str:
    """Схлопывание пробельных последовательностей до одиночных пробелов."""
    return " ".join(str(text or "").split())


_ABS_PATH_RE = re.compile(r"^([A-Za-z]:[/\\]|[/\\]{2})")


def _norm_stored_path(path: Any) -> str | None:
    """Repo-relative POSIX path или None (global diagnostic).

    Absolute host paths, drive letters, UNC и выход за корень ('..') —
    запрещены: BaselineError.
    """
    if path is None:
        return None
    raw = str(path).strip()
    if not raw:
        return None
    if raw.startswith("/") or _ABS_PATH_RE.match(raw):
        raise BaselineError(f"absolute path is not allowed in baseline: {path!r}")
    pure = PurePosixPath(raw.replace("\\", "/"))
    if ".." in pure.parts:
        raise BaselineError(f"path escapes repository root: {path!r}")
    return pure.as_posix()


def normalize_repo_path(path: Any, root: Any) -> str:
    """Файловый путь (abs или относительно cwd) → repo-relative POSIX.

    Путь за пределами root — BaselineError (strict scope не разрешает
    внешние пути в baseline v1).
    """
    p = Path(path)
    if not p.is_absolute():
        p = Path.cwd() / p
    resolved = p.resolve()
    try:
        rel = resolved.relative_to(Path(root).resolve())
    except ValueError as exc:
        raise BaselineError(f"path outside repository root: {path!r}") from exc
    return rel.as_posix()


def _canonical_json(obj: Any) -> str:
    return json.dumps(obj, ensure_ascii=False, sort_keys=True, separators=(",", ":"))


def _sha256_text(text: str) -> str:
    return hashlib.sha256(text.encode("utf-8")).hexdigest()


def config_sha256(config: Mapping[str, Any]) -> str:
    """sha256 canonical JSON config identity. None-значения сериализуются как null."""
    return _sha256_text(_canonical_json(dict(config)))


def canonical_scope(kind: str, items: Iterable[str]) -> dict:
    """Canonical scope: sorted unique repo-relative items + sha256."""
    norm_items = {_norm_stored_path(item) for item in items}
    if any(item is None for item in norm_items):
        raise BaselineError("scope items must be repo-relative paths, not null")
    norm = sorted(norm_items)
    digest = _sha256_text(_canonical_json({"kind": kind, "items": norm}))
    return {"kind": kind, "items": norm, "sha256": digest}


# ---------------------------------------------------------------------------
# Diagnostics: нормализация, fingerprint, ordering
# ---------------------------------------------------------------------------


def _norm_diag(item: Mapping[str, Any]) -> dict:
    line = item.get("line")
    column = item.get("column")
    return {
        "path": _norm_stored_path(item.get("path")),
        "line": int(line) if line is not None else None,
        "column": int(column) if column is not None else None,
        "severity": str(item.get("severity") or ""),
        "code": str(item.get("code") or ""),
        "message": str(item.get("message") or ""),
    }


def _diag_sort_key(diag: Mapping[str, Any]) -> tuple:
    return (
        diag.get("path") or "",
        diag.get("line") or 0,
        diag.get("column") or 0,
        str(diag.get("severity") or ""),
        str(diag.get("code") or ""),
        normalize_ws(diag.get("message")),
    )


def diagnostic_fingerprint(item: Mapping[str, Any]) -> tuple:
    """Fingerprint без line/column: (path|<global>, code, severity.lower, ws-normalized message).

    Чувствителен к тексту message: изменение текста diagnostic = другой
    fingerprint (documented limitation v1).
    """
    path = item.get("path")
    return (
        path if path is not None else GLOBAL_PATH,
        str(item.get("code") or ""),
        str(item.get("severity") or "").lower(),
        normalize_ws(item.get("message")),
    )


# ---------------------------------------------------------------------------
# Snapshot
# ---------------------------------------------------------------------------


def write_baseline(
    path: Any,
    *,
    tool: str,
    tool_version: str,
    config: Mapping[str, Any],
    scope: Mapping[str, Any],
    diagnostics: Iterable[Mapping[str, Any]],
) -> Path:
    """Записать baseline JSON schema v1 атомарно (temp sibling + replace).

    scope — dict из canonical_scope() (kind/items/sha256); если sha256 нет —
    пересчитывается через canonical_scope(scope["kind"], scope["items"]).
    """
    if "sha256" in scope:
        canonical = dict(scope)
    else:
        canonical = canonical_scope(str(scope["kind"]), scope["items"])

    norm_diags = sorted(
        (_norm_diag(item) for item in diagnostics), key=_diag_sort_key
    )
    payload = {
        "schema": SCHEMA_VERSION,
        "tool": str(tool),
        "tool_version": str(tool_version),
        "config_sha256": config_sha256(config),
        # informational-only: не участвует в stale-проверке.
        "created_utc": datetime.now(timezone.utc)
        .isoformat(timespec="seconds")
        .replace("+00:00", "Z"),
        "scope": canonical,
        "diagnostics": norm_diags,
    }

    target = Path(path)
    target.parent.mkdir(parents=True, exist_ok=True)
    fd, tmp_name = tempfile.mkstemp(
        prefix=target.name + ".", suffix=".tmp", dir=str(target.parent)
    )
    try:
        with os.fdopen(fd, "w", encoding="utf-8") as handle:
            json.dump(payload, handle, ensure_ascii=False, indent=2)
            handle.write("\n")
        os.replace(tmp_name, target)
    except BaseException:
        try:
            os.unlink(tmp_name)
        except OSError:
            pass
        raise
    return target


# ---------------------------------------------------------------------------
# Загрузка и strict validation
# ---------------------------------------------------------------------------


def load_baseline(
    path: Any,
    *,
    expected_tool: str,
    tool_version: str,
    config: Mapping[str, Any],
    scope: Mapping[str, Any],
) -> dict:
    """Загрузить baseline и проверить совместимость. Любой mismatch → BaselineError.

    Stale-случаи: missing/corrupt файл, другой schema, tool, tool_version,
    config_sha256, scope.sha256. Bypass-флага нет (v1).
    """
    target = Path(path)
    if not target.is_file():
        raise BaselineError(f"baseline file not found: {path}")
    try:
        data = json.loads(target.read_text(encoding="utf-8"))
    except (OSError, UnicodeDecodeError, json.JSONDecodeError) as exc:
        raise BaselineError(f"baseline is corrupt (not valid JSON): {path}: {exc}") from exc
    if not isinstance(data, dict):
        raise BaselineError(f"baseline is corrupt (not a JSON object): {path}")

    if data.get("schema") != SCHEMA_VERSION:
        raise BaselineError(
            f"baseline schema mismatch: expected {SCHEMA_VERSION}, "
            f"got {data.get('schema')!r} — пересними baseline"
        )
    if data.get("tool") != expected_tool:
        raise BaselineError(
            f"baseline tool mismatch: expected {expected_tool!r}, "
            f"got {data.get('tool')!r} — baseline другого инструмента не используется"
        )
    if data.get("tool_version") != tool_version:
        raise BaselineError(
            f"baseline tool_version mismatch: expected {tool_version!r}, "
            f"got {data.get('tool_version')!r} — инструмент изменился, "
            "пересними baseline"
        )
    if "sha256" in scope:
        canonical = dict(scope)
    else:
        canonical = canonical_scope(str(scope["kind"]), scope["items"])
    stored_scope = data.get("scope")
    if not isinstance(stored_scope, dict):
        raise BaselineError(f"baseline is corrupt (scope): {path}")
    if stored_scope.get("sha256") != canonical["sha256"] or (
        stored_scope.get("items") != canonical["items"]
    ):
        raise BaselineError(
            "baseline scope mismatch — strict scope v1 требует тот же набор "
            "входов. Если появился newly-created файл — проверь его отдельным "
            "plain mode или пересними baseline; молча исключать лишние пути "
            "запрещено"
        )
    expected_config_hash = config_sha256(config)
    if data.get("config_sha256") != expected_config_hash:
        raise BaselineError(
            "baseline config identity mismatch — конфиг/режим инструмента "
            "изменились, baseline stale; пересними baseline с теми же параметрами"
        )
    if not isinstance(data.get("diagnostics"), list):
        raise BaselineError(f"baseline is corrupt (diagnostics): {path}")
    return data


# ---------------------------------------------------------------------------
# Diff
# ---------------------------------------------------------------------------


def diff_diagnostics(
    baseline_items: Iterable[Mapping[str, Any]],
    current_items: Iterable[Mapping[str, Any]],
) -> dict:
    """Двухуровневый multiset-safe diff.

    1. exact match по (fingerprint, line, column) → existing;
    2. residual FIFO по fingerprint → moved;
    3. residual current → new; residual baseline → fixed.

    Возвращает {"new", "fixed", "moved", "existing"}; existing/moved —
    пары {"baseline": diag, "current": diag}, new/fixed — одиночные diag.
    """
    base = [_norm_diag(item) for item in baseline_items]
    cur = [_norm_diag(item) for item in current_items]

    def position_key(diag: Mapping[str, Any]) -> tuple:
        return (
            diagnostic_fingerprint(diag),
            diag.get("line"),
            diag.get("column"),
        )

    base_by_position: dict[tuple, deque] = defaultdict(deque)
    for diag in base:
        base_by_position[position_key(diag)].append(diag)

    existing: list[dict] = []
    residual_cur: list[dict] = []
    for diag in cur:
        queue = base_by_position.get(position_key(diag))
        if queue:
            existing.append({"baseline": queue.popleft(), "current": diag})
        else:
            residual_cur.append(diag)

    base_by_fp: dict[tuple, deque] = defaultdict(deque)
    for queue in base_by_position.values():
        for diag in queue:
            base_by_fp[diagnostic_fingerprint(diag)].append(diag)

    moved: list[dict] = []
    new: list[dict] = []
    for diag in residual_cur:
        queue = base_by_fp.get(diagnostic_fingerprint(diag))
        if queue:
            moved.append({"baseline": queue.popleft(), "current": diag})
        else:
            new.append(diag)

    fixed: list[dict] = []
    for queue in base_by_fp.values():
        fixed.extend(queue)

    return {"new": new, "fixed": fixed, "moved": moved, "existing": existing}


def _is_error(diag: Mapping[str, Any]) -> bool:
    return str(diag.get("severity") or "").lower() == "error"


def has_new_errors(diff: Mapping[str, Any]) -> bool:
    """True, если среди new diagnostics есть severity=error (case-insensitive)."""
    return any(_is_error(diag) for diag in diff.get("new", ()))


def build_json_diff(diff: Mapping[str, Any]) -> dict:
    """Machine-readable diff: new/fixed/moved/existing + summary + status."""
    new = sorted((_diag_public(d) for d in diff["new"]), key=_diag_sort_key)
    fixed = sorted((_diag_public(d) for d in diff["fixed"]), key=_diag_sort_key)
    existing = sorted(
        (_diag_public(pair["current"]) for pair in diff["existing"]),
        key=_diag_sort_key,
    )
    moved = sorted(
        (
            {
                "diagnostic": _diag_public(pair["current"]),
                "baseline": {
                    "line": pair["baseline"].get("line"),
                    "column": pair["baseline"].get("column"),
                },
                "current": {
                    "line": pair["current"].get("line"),
                    "column": pair["current"].get("column"),
                },
            }
            for pair in diff["moved"]
        ),
        key=lambda entry: _diag_sort_key(entry["diagnostic"]),
    )
    new_errors = sum(1 for d in diff["new"] if _is_error(d))
    summary = {
        "new": len(new),
        "new_errors": new_errors,
        "fixed": len(fixed),
        "moved": len(moved),
        "existing": len(existing),
        "baseline_total": len(fixed) + len(moved) + len(existing),
        "current_total": len(new) + len(moved) + len(existing),
    }
    if new_errors:
        status = "new-errors"
    elif new:
        status = "new-diagnostics"
    else:
        status = "clean"
    return {
        "status": status,
        "summary": summary,
        "new": new,
        "fixed": fixed,
        "moved": moved,
        "existing": existing,
    }


def _diag_public(diag: Mapping[str, Any]) -> dict:
    return {
        "path": diag.get("path"),
        "line": diag.get("line"),
        "column": diag.get("column"),
        "severity": diag.get("severity"),
        "code": diag.get("code"),
        "message": diag.get("message"),
    }


def _fmt_diag(diag: Mapping[str, Any]) -> str:
    path = diag.get("path")
    if path:
        loc = f"{path}:{diag.get('line') or 0}:{diag.get('column') or 0}"
    else:
        loc = GLOBAL_PATH
    return (
        f"{loc} {diag.get('severity')} {diag.get('code')}: "
        f"{normalize_ws(diag.get('message'))}"
    )


def render_text_diff(diff: Mapping[str, Any]) -> str:
    """Human-readable diff: секции NEW/FIXED/MOVED/EXISTING + summary."""
    payload = build_json_diff(diff)
    lines: list[str] = []

    lines.append(f"NEW ({payload['summary']['new']}):")
    for diag in payload["new"]:
        lines.append(f"  {_fmt_diag(diag)}")

    lines.append(f"FIXED ({payload['summary']['fixed']}):")
    for diag in payload["fixed"]:
        lines.append(f"  {_fmt_diag(diag)}")

    lines.append(f"MOVED ({payload['summary']['moved']}):")
    for entry in payload["moved"]:
        diag = entry["diagnostic"]
        bpos = entry["baseline"]
        cpos = entry["current"]
        lines.append(
            f"  {_fmt_diag(diag)} "
            f"[{bpos.get('line')}:{bpos.get('column')} -> "
            f"{cpos.get('line')}:{cpos.get('column')}]"
        )

    lines.append(f"EXISTING ({payload['summary']['existing']}):")
    for diag in payload["existing"]:
        lines.append(f"  {_fmt_diag(diag)}")

    s = payload["summary"]
    lines.append(
        "Summary: "
        f"new={s['new']} (errors={s['new_errors']}) "
        f"fixed={s['fixed']} moved={s['moved']} existing={s['existing']}"
    )
    lines.append(f"Status: {payload['status']}")
    return "\n".join(lines)
