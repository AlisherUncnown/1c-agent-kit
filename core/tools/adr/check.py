#!/usr/bin/env python3
"""Проверка ссылок, имён и supersession-графа ADR.

Проверяет:
- имена файлов в docs/adr/ (кроме README.md) → YYMMDD-XX-slug.md     ADR001 warn
- дубликаты YYMMDD-XX                                                 ADR002 warn
- ссылки ADR-YYMMDD-XX резолвятся в docs/adr/                         ADR003 warn
- legacy id: ADR-000N, «ADR Имя YYMMDD», docs/adr/000N-…              ADR004 warn
- правка принятого ADR в git-диффе (только --diff)                    ADR005 FAIL
- Supersedes: → несуществующий ID                                     ADR006 FAIL
- цикл / два ADR supersede одну цель / self-supersede                 ADR007 FAIL
- legacy `Status: superseded by` (перенести в Supersedes: нового)     ADR008 warn
- рассинхрон/битые маркеры индекса docs/adr/README.md                 ADR009 warn
- файл не читается или нет `**Status:**` — статус неизвестен          ADR010 warn
- `**Supersedes:**` объявлен, но ID не распознан                      ADR011 warn
- `**ID:**` в шапке не совпадает с именем файла                       ADR012 warn
- статус вне enum proposed|accepted|deprecated                         ADR013 FAIL
- нет `**ID:**` в шапке                                                ADR014 FAIL
- невалидная дата YYMMDD или slug не ASCII kebab-case                  ADR015 FAIL
- нет H1 или пустое тело решения                                       ADR016 FAIL
- дубли полей ID/Status/Supersedes в шапке                             ADR017 warn
- verification.json битый/невалиден по схеме                           ADR020 FAIL
- verification.json ссылается на ADR вне in-force                      ADR021 warn
- deterministic assertion verification.json failed (только --verify)   ADR022 FAIL

Вывод (одна находка — строка):

    path:line: warning CODE: message
    path:line: error CODE: message

Корень: ищется docs/adr/ вверх от cwd или --root/--adr-dir.
--diff: сверка с git HEAD (правки принятых ADR), exit != 0 при error.
--strict: exit != 0 при любой error-severity находке; --verify: assertions.

Запуск:

    python tools/adr/check.py
    python tools/adr/check.py src/... docs/...
    python tools/adr/check.py --diff
    python tools/adr/check.py --strict --verify
"""

from __future__ import annotations

import argparse
import datetime
import re
import subprocess
import sys
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))
import adr  # noqa: E402
import verify  # noqa: E402

FILENAME_RE = adr.FILENAME_RE
CANON_REF_RE = re.compile(r"\bADR-(\d{6})-(\d{2})\b")
LEGACY_NUM_RE = re.compile(r"\bADR-0*(\d{1,3})\b")
LEGACY_NAME_RE = re.compile(r"ADR\s+\S+\s+(\d{6})\b")
LEGACY_PATH_RE = re.compile(r"docs/adr/0+\d+-")

SKIP_SCAN_PREFIXES = (
    "specs/changes/archive/",
    "openspec/changes/archive/",
)
_extra_skip: tuple[str, ...] = ()

SEVERITY = {
    "ADR005": "error",
    "ADR006": "error",
    "ADR007": "error",
    "ADR013": "error",
    "ADR014": "error",
    "ADR015": "error",
    "ADR016": "error",
    "ADR020": "error",
    "ADR022": "error",
}

SLUG_RE = re.compile(r"^[a-z0-9]+(-[a-z0-9]+)*$")
STATUS_ENUM = {"proposed", "accepted", "deprecated"}
HEADER_KEY_RE = re.compile(r"^\s*\*\*\s*(ID|Status|Supersedes)\s*:\s*\*\*", re.IGNORECASE)

_findings: list[str] = []


def emit(path: str, line: int | None, code: str, message: str) -> None:
    loc = f"{path}:{line}" if line is not None else path
    sev = SEVERITY.get(code, "warning")
    line_out = f"{loc}: {sev} {code}: {message}"
    _findings.append(line_out)
    print(line_out)


def _norm(path: str) -> str:
    return path.replace("\\", "/")


def _rel(path: Path, root: Path) -> str:
    try:
        return _norm(str(path.relative_to(root)))
    except ValueError:
        return _norm(str(path))


def load_catalog(adr_dir: Path, root: Path) -> dict[str, list[Path]]:
    """ID short (YYMMDD-XX) → список файлов. Сайд-эффект: ADR001/002."""
    by_id: dict[str, list[Path]] = {}
    if not adr_dir.is_dir():
        return by_id
    for path in sorted(adr_dir.iterdir()):
        if not path.is_file() or path.name == "README.md":
            continue
        if path.suffix.lower() != ".md":
            continue
        match = FILENAME_RE.match(path.name)
        if not match:
            emit(_rel(path, root), None, "ADR001", "имя не YYMMDD-XX-slug.md")
            continue
        short = f"{match.group(1)}-{match.group(2)}"
        by_id.setdefault(short, []).append(path)
    for short, paths in sorted(by_id.items()):
        if len(paths) > 1:
            names = ", ".join(p.name for p in paths)
            emit(_rel(adr_dir, root), None, "ADR002", f"дубликат ID {short}: {names}")
    return by_id


def should_scan(path: str) -> bool:
    p = _norm(path)
    if any(p.startswith(prefix) for prefix in (*SKIP_SCAN_PREFIXES, *_extra_skip)):
        return False
    return p.endswith((".md", ".bsl", ".txt"))


def scan_file(path: Path, root: Path, catalog: dict[str, list[Path]]) -> None:
    rel = _rel(path, root)
    if not should_scan(rel):
        return
    try:
        text = path.read_text(encoding="utf-8")
    except OSError as exc:
        emit(rel, None, "ADR003", f"не прочитать файл: {exc}")
        return

    for line_no, line in enumerate(text.splitlines(), start=1):
        for match in CANON_REF_RE.finditer(line):
            short = f"{match.group(1)}-{match.group(2)}"
            if short not in catalog:
                emit(rel, line_no, "ADR003",
                     f"нет файла docs/adr/{short}-*.md для ADR-{short}")

        if re.search(r"\bFormerly\b", line, re.IGNORECASE):
            continue

        for match in LEGACY_NUM_RE.finditer(line):
            raw = match.group(0)
            if re.fullmatch(r"ADR-\d{6}-\d{2}", raw):
                continue
            emit(rel, line_no, "ADR004",
                 f"legacy id {raw!r} — замените на ADR-YYMMDD-XX")

        for match in LEGACY_NAME_RE.finditer(line):
            emit(rel, line_no, "ADR004",
                 f"legacy «ADR <имя> {match.group(1)}» — замените на ADR-{match.group(1)}-XX")

        if LEGACY_PATH_RE.search(line):
            emit(rel, line_no, "ADR004",
                 "legacy путь docs/adr/000N-… — используйте YYMMDD-XX-slug.md")


def check_schema(records: list[adr.Adr], root: Path) -> None:
    """Строгая схема шапки/минимального тела: ADR013–017."""
    for r in records:
        rel = _rel(r.path, root)
        if r.unreadable:
            continue
        try:
            lines = r.path.read_text(encoding="utf-8").splitlines()
        except OSError:
            continue

        status = (r.status or "").strip().lower()
        legacy = r.legacy_superseded_by is not None
        if r.status_declared and status not in STATUS_ENUM and not legacy:
            emit(rel, None, "ADR013",
                 f"Status {r.status!r} вне enum proposed|accepted|deprecated")
        if not r.id_field:
            emit(rel, None, "ADR014", "нет `**ID:**` в шапке")

        try:
            datetime.datetime.strptime(r.id.split("-", 1)[0], "%y%m%d")
        except ValueError:
            emit(rel, None, "ADR015", f"невалидная календарная дата в ID ADR-{r.id}")
        if not SLUG_RE.fullmatch(r.slug):
            emit(rel, None, "ADR015",
                 f"slug {r.slug!r} не ASCII kebab-case ([a-z0-9-])")

        if not r.title:
            emit(rel, None, "ADR016", "нет H1 `# …` в шапке")
        meaningful = []
        for line in lines:
            stripped = line.strip()
            if not stripped or stripped.startswith("# ") or stripped == "---":
                continue
            if adr.ANY_FIELD_RE.match(line):
                continue
            if stripped.startswith("<!--") or stripped.endswith("-->"):
                continue
            meaningful.append(stripped)
        if not meaningful:
            emit(rel, None, "ADR016", "пустое тело решения после шапки")

        counts: dict[str, int] = {}
        for line in lines[: adr.HEADER_SCAN_LINES]:
            stripped = line.strip()
            if not stripped or stripped.startswith("# "):
                continue
            m = HEADER_KEY_RE.match(line)
            if m:
                key = m.group(1).lower()
                counts[key] = counts.get(key, 0) + 1
                continue
            if adr.ANY_FIELD_RE.match(line):
                continue
            break
        duplicated = sorted(k for k, n in counts.items() if n > 1)
        if duplicated:
            emit(rel, None, "ADR017",
                 "дублируются поля шапки: " + ", ".join(duplicated))


def check_registry(root: Path, run_assertions: bool = False) -> None:
    """Verification registry: schema ADR020/021; assertions ADR022."""
    data, issues = verify.load_registry(root)
    for issue in issues:
        emit("docs/adr/verification.json", None, issue.code, issue.message)
    if data is None or not run_assertions:
        return
    results, _ = verify.collect_results(root)
    for result in results:
        if result.passed:
            continue
        tail = f" — {result.because}" if result.because else ""
        emit("docs/adr/verification.json", None, "ADR022",
             f"ADR-{result.adr_id}/{result.assertion_id}: {result.message} "
             f"({result.type} {result.path}){tail}")


def check_graph(records: list[adr.Adr], root: Path) -> None:
    """Граф + шапки: ADR006/007 (FAIL), ADR008/010/011/012 (WARN)."""
    by_id = {r.id: r for r in records}
    graph = adr.edges(records)
    reverse: dict[str, list[str]] = {}
    for src, targets in graph.items():
        for t in targets:
            reverse.setdefault(t, []).append(src)

    for r in records:
        rel = _rel(r.path, root)
        if r.unreadable:
            emit(rel, None, "ADR010",
                 "файл не читается — статус неизвестен, freeze-защита не работает")
            continue
        if not r.status_declared:
            emit(rel, None, "ADR010",
                 "нет `**Status:**` в шапке — статус считается proposed, "
                 "freeze-защита не работает")
        if r.supersedes_declared and not r.supersedes:
            emit(rel, None, "ADR011",
                 "`**Supersedes:**` объявлен, но ADR-YYMMDD-XX не распознан — "
                 "ребро потеряно")
        if r.id_field and r.id_field != r.id:
            emit(rel, None, "ADR012",
                 f"`**ID:**` ({r.id_field}) ≠ имени файла (ADR-{r.id})")
        if r.legacy_superseded_by:
            src = by_id.get(r.legacy_superseded_by)
            if src is None:
                emit(rel, None, "ADR006",
                     f"legacy `superseded by ADR-{r.legacy_superseded_by}` — "
                     "нет такого файла")
            elif r.id not in src.supersedes:
                emit(rel, None, "ADR008",
                     f"legacy `Status: superseded by ADR-{r.legacy_superseded_by}` — "
                     f"зафиксируйте `Supersedes: ADR-{r.id}` в ADR-{r.legacy_superseded_by} "
                     f"(разовая нормализация, по согласованию)")
        for t in r.supersedes:
            if t not in by_id:
                emit(rel, None, "ADR006", f"Supersedes: ADR-{t} — нет такого файла")
            if t == r.id:
                emit(rel, None, "ADR007", "Supersedes: на самого себя")

    for target, srcs in reverse.items():
        uniq = sorted(set(srcs))
        if len(uniq) > 1:
            emit(_rel(by_id[target].path, root) if target in by_id else f"ADR-{target}",
                 None, "ADR007",
                 f"несколько ADR supersede ADR-{target}: "
                 + ", ".join(f"ADR-{s}" for s in uniq))

    # Циклы через Supersedes (self-loop уже отловлен выше).
    for start in graph:
        seen, stack, cur = set(), [start], start
        while stack:
            cur = stack.pop()
            for nxt in graph.get(cur, []):
                if nxt == cur:
                    continue
                if nxt == start:
                    emit(_rel(by_id[start].path, root) if start in by_id else f"ADR-{start}",
                         None, "ADR007", f"цикл Supersedes через ADR-{start}")
                    stack.clear()
                    break
                if nxt not in seen and nxt in by_id:
                    seen.add(nxt)
                    stack.append(nxt)


def check_index(adr_dir: Path, root: Path) -> None:
    """ADR009: индекс README рассинхронизирован с файлами."""
    readme = adr_dir / "README.md"
    if not readme.is_file():
        return
    try:
        text = readme.read_text(encoding="utf-8")
    except OSError as exc:
        emit(_rel(readme, root), None, "ADR009", f"не прочитать README: {exc}")
        return
    n_start, n_end = text.count(adr.INDEX_START), text.count(adr.INDEX_END)
    if n_start != 1 or n_end != 1:
        emit(_rel(readme, root), None, "ADR009",
             f"маркеры adr-index: start×{n_start}, end×{n_end} (нужно по одному) — "
             "обновите шаблон или запустите `adr index --write`")
        return
    have = text.split(adr.INDEX_START, 1)[1].split(adr.INDEX_END, 1)[0].strip()
    want = adr.index_table(adr.load(adr_dir), adr._existing_kratko(text)).strip()
    if have != want:
        emit(_rel(readme, root), None, "ADR009",
             "таблица индекса устарела — `adr index --write`")


def _has_real_git_change(root: Path, path: str) -> bool:
    """Есть ли фактический diff по пути (stat-dirty статус не считается правкой)."""
    checks = (
        ["git", "diff", "--quiet", "HEAD", "--", path],
        ["git", "diff", "--cached", "--quiet", "HEAD", "--", path],
    )
    for cmd in checks:
        try:
            proc = subprocess.run(cmd, cwd=root, capture_output=True)
        except OSError:
            return True
        if proc.returncode == 1:
            return True
    return False


def check_diff(root: Path, a_dir: Path) -> None:
    """ADR005: правка/удаление/ренейм принятого ADR.

    Frozen = любой HEAD-статус ≠ proposed. Видит только незакоммиченное
    (pre-commit гейт), не историю — коммитнутое не проверяется."""
    try:
        rel_dir = _norm(str(a_dir.relative_to(root))) + "/"
    except ValueError:
        rel_dir = _norm(str(a_dir)) + "/"
    try:
        out = subprocess.run(
            ["git", "-c", "core.quotepath=false", "status", "--porcelain",
             "--", rel_dir],
            cwd=root, capture_output=True, text=True, encoding="utf-8",
            errors="replace", check=True,
        ).stdout
    except (OSError, subprocess.CalledProcessError) as exc:
        emit(rel_dir, None, "ADR005", f"git status недоступен: {exc}")
        return
    for line in out.splitlines():
        if len(line) < 4:
            continue
        status, raw_path = line[:2], line[3:].strip()
        if status == "??" or not any(c in status for c in "MDR"):
            continue
        # Ренейм: 'R  old -> new' — замороженным мог быть старый путь.
        path = raw_path.split(" -> ")[0].strip('"')
        if path.endswith("README.md") or not path.endswith(".md"):
            continue
        try:
            head = subprocess.run(
                ["git", "show", f"HEAD:{path}"],
                cwd=root, capture_output=True, text=True, encoding="utf-8",
                errors="replace", check=True,
            ).stdout
        except subprocess.CalledProcessError:
            continue
        if not _has_real_git_change(root, path):
            continue
        # Та же модель шапки, что у adr.py — иначе freeze-парсер расходится.
        h = adr.parse_header(head.splitlines())
        head_status = (h["status"] or "proposed").lower()
        if not h["status_declared"]:
            emit(_norm(path), None, "ADR005",
                 f"правка ADR со статусом без `**Status:**` в HEAD шапке — "
                 "замороженность не определить")
        elif not head_status.startswith("proposed"):
            emit(_norm(path), None, "ADR005",
                 f"правка принятого ADR (HEAD status: {head_status}) — файл заморожен; "
                 "отмена только новым ADR с Supersedes:")


def main(argv: list[str] | None = None) -> int:
    for stream in (sys.stdout, sys.stderr):
        try:
            stream.reconfigure(encoding="utf-8", errors="replace")
        except (AttributeError, ValueError):
            pass
    parser = argparse.ArgumentParser(description="Проверка ADR")
    parser.add_argument("files", nargs="*",
                        help="Файлы для сканирования ссылок (по умолчанию — только docs/adr)")
    parser.add_argument("--root", help="корень репозитория")
    parser.add_argument("--adr-dir", help="путь к каталогу ADR (иначе <root>/docs/adr)")
    parser.add_argument("--diff", action="store_true",
                        help="сверка с git HEAD: правки принятых ADR → error, exit!=0")
    parser.add_argument("--skip-prefix", action="append", default=[],
                        help="префикс пути для пропуска сканирования (repeatable)")
    parser.add_argument("--strict", action="store_true",
                        help="exit 1 при любой error-severity находке")
    parser.add_argument("--verify", action="store_true",
                        help="выполнить deterministic assertions verification.json")
    args = parser.parse_args(argv)

    global _extra_skip
    _extra_skip = tuple(_norm(p) for p in args.skip_prefix)

    root = Path(args.root).resolve() if args.root else adr.find_root()
    if not root:
        root = Path.cwd()
    a_dir = Path(args.adr_dir).resolve() if args.adr_dir else root / "docs" / "adr"

    catalog = load_catalog(a_dir, root)

    records = adr.load(a_dir)
    check_schema(records, root)
    check_graph(records, root)
    check_index(a_dir, root)
    check_registry(root, run_assertions=args.verify)
    if args.diff:
        check_diff(root, a_dir)

    targets: list[Path] = []
    if args.files:
        for raw in args.files:
            p = Path(raw)
            if not p.is_absolute():
                p = root / p
            if p.is_file():
                targets.append(p)
    elif a_dir.is_dir():
        targets.extend(
            p for p in sorted(a_dir.iterdir()) if p.is_file() and p.suffix.lower() == ".md"
        )

    for p in targets:
        scan_file(p, root, catalog)

    has_error = any(": error " in f for f in _findings)
    return 1 if (args.diff or args.strict) and has_error else 0


if __name__ == "__main__":
    raise SystemExit(main())
