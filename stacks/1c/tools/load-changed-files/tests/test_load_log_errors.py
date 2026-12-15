#!/usr/bin/env python3
"""Регрессия ложного «УСПЕХ» загрузки (инцидент 09.12.2026).

ibcmd может вернуть rc=0 при проваленном импорте, а ошибки оставить только в
логе. Тест вырезает реальную функцию ibcmd_check_log_errors из движка и
проверяет: rc=0 + [ERROR]/«завершен с ошибкой» в логе → ненулевой код, а не
зелёный успех.

Запуск:
    python harness/stacks/1c/tools/load-changed-files/tests/test_load_log_errors.py
"""

from __future__ import annotations

import os
import shutil
import subprocess
import sys
import tempfile
from pathlib import Path

HERE = Path(__file__).resolve().parent
ENGINE = HERE.parent / "load-changed-files.sh"


def find_bash() -> str | None:
    """Git Bash на Windows, а не WSL-лаунчер System32/WindowsApps."""
    candidates: list[str] = []
    override = os.environ.get("HARNESS_BASH")
    if override:
        candidates.append(override)
    if os.name == "nt":
        for base in (
            os.environ.get("ProgramFiles", r"C:\Program Files"),
            os.environ.get("ProgramFiles(x86)", r"C:\Program Files (x86)"),
            os.environ.get("LOCALAPPDATA", ""),
        ):
            if not base:
                continue
            candidates.extend(
                str(Path(base) / rel)
                for rel in (
                    "Git/bin/bash.exe",
                    "Git/usr/bin/bash.exe",
                    "Programs/Git/bin/bash.exe",
                )
            )
        which = shutil.which("bash")
        if which and "system32" not in which.lower() and "windowsapps" not in which.lower():
            candidates.append(which)
    else:
        which = shutil.which("bash")
        if which:
            candidates.append(which)
    for candidate in candidates:
        if candidate and Path(candidate).is_file():
            return candidate
    return None


def extract_function(source: str, name: str) -> str:
    lines = source.splitlines()
    start = next(
        (i for i, line in enumerate(lines) if line.startswith(f"{name}()")),
        None,
    )
    if start is None:
        raise AssertionError(f"функция {name} не найдена в {ENGINE}")
    depth = 0
    out: list[str] = []
    for line in lines[start:]:
        out.append(line)
        depth += line.count("{") - line.count("}")
        if depth <= 0 and line.strip() == "}":
            break
    if depth != 0:
        raise AssertionError(f"не удалось вырезать функцию {name}")
    return "\n".join(out)


def main() -> int:
    bash = find_bash()
    if not bash:
        print("SKIP: bash не найден (нужен Git Bash на Windows или bash на *nix)")
        return 0
    source = ENGINE.read_text(encoding="utf-8")
    func = extract_function(source, "ibcmd_check_log_errors")
    failures = 0
    with tempfile.TemporaryDirectory(prefix="load-log-test-") as tmp:
        tmp_dir = Path(tmp)
        runner = tmp_dir / "runner.sh"
        runner.write_text(
            "#!/usr/bin/env bash\n"
            "log() { printf '%s:%s\\n' \"$1\" \"$2\"; }\n"
            "read_1c_log_text() { cat \"$1\"; }\n"
            f"{func}\n"
            "ibcmd_check_log_errors \"${1:-0}\" \"test-label\" \"$2\" \"${3:-true}\"\n",
            encoding="utf-8",
        )

        def case(
            name: str,
            rc: int,
            log_text: str,
            warn: str,
            expected_rc: int,
            expected_out: str | None = None,
            forbidden_out: str | None = None,
        ) -> None:
            nonlocal failures
            log_file = tmp_dir / f"{name}.log"
            log_file.write_text(log_text, encoding="utf-8")
            proc = subprocess.run(
                [bash, runner.as_posix(), str(rc), log_file.as_posix(), warn],
                capture_output=True,
                text=True,
                encoding="utf-8",
                errors="replace",
                timeout=30,
            )
            out = proc.stdout + proc.stderr
            ok = proc.returncode == expected_rc
            if expected_out is not None and expected_out not in out:
                ok = False
            if forbidden_out is not None and forbidden_out in out:
                ok = False
            if ok:
                print(f"ok   {name}")
            else:
                failures += 1
                print(
                    f"FAIL {name}: rc={proc.returncode} (ожидали {expected_rc}), "
                    f"out={out!r}"
                )

        case(
            "rc0_error_in_log_fails",
            0,
            "[ERROR] Неверный путь к данным\n",
            "true",
            1,
            "НЕУСПЕШЕН",
        )
        case(
            "rc0_completed_with_errors_fails",
            0,
            "Import completed with errors\n",
            "true",
            1,
            "НЕУСПЕШЕН",
        )
        case(
            "nonzero_rc_preserved",
            2,
            "Операция успешно завершена\n",
            "true",
            2,
        )
        case(
            "success_no_warning",
            0,
            "Операция успешно завершена\n",
            "true",
            0,
            forbidden_out="WARN",
        )
        case(
            "empty_log_designer_no_warn",
            0,
            "",
            "false",
            0,
            forbidden_out="WARN",
        )
        case(
            "empty_log_designer_no_warn_true",
            0,
            "",
            "true",
            0,
            forbidden_out="WARN",
        )
        case(
            "unrecognized_log_ibcmd_warns",
            0,
            "some output without confirmation\n",
            "true",
            0,
            "WARN",
        )
    print(f"\n{failures} failures")
    return 1 if failures else 0


if __name__ == "__main__":
    sys.exit(main())
