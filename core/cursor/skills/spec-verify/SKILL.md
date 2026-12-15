---
name: spec-verify
description: Verify that a change implementation matches its spec artifacts (completeness/correctness/coherence) before archive. Use when the user wants to check implementation coverage, or as an advisory step before spec-archive. Triggers: /spec-verify, «проверь реализацию», «верификация change», «перед архивом проверь».
---

Verify implementation against change artifacts — advisory-отчёт до archive.

**Компаньоны**: если для стека `<s>` из `.kit.json stacks[]` существует
`.agents/skills/spec-verify-<s>/SKILL.md` — прочти все такие компаньоны
до шага 1, в порядке `stacks:[]`.

Инструмент: `python harness/tools/kit-spec/kit_spec.py` (далее `kit_spec`).
Канон: `harness/core/docs/ai/spec-workflow.md`.

**Advisory, не гейт**: verify ловит семантику, archive — структуру.
Решение по находкам — за оператором, archive не требует verify.

**Note**: `spec-converge` — experimental parallel пилот (evidence
discipline, gap types, append-only tasks). Поведение `spec-verify` не
меняется; канонический вход выбирается после пилота — канон
`harness/core/docs/ai/spec-workflow.md`.

**Input**: Optionally specify a change name. If omitted, infer from context;
if vague — prompt via `kit_spec list --json`.

## Steps

1. **Select the change** — как в spec-apply (infer → auto-select → prompt).
   Announce: "Using change: <name>".

2. **Load artifacts**

   ```bash
   python harness/tools/kit-spec/kit_spec.py status "<name>" --json
   ```

   Read `proposal.md`, `design.md`, `tasks.md`, `implementation-notes.md`
   (если есть), все `specs/<cap>/spec.md` дельты. Корень исходников —
   `source_root` из `.kit.json`; если ключа нет, правило корня даёт stack-specific компаньон.

3. **Report skeleton** — 3 измерения, каждый issue с severity:

   | Severity | Значение |
   | --- | --- |
   | CRITICAL | ломает поведение/данные, требование не реализовано, старое поведение не удалено |
   | WARNING | дефект/неоднозначность, частичное покрытие |
   | SUGGESTION | улучшение |

   Статусы проверок: **`Not applicable`** — проверка не предусмотрена
   (нет дельт, нет task-tracking, опциональный артефакт осознанно
   пропущен) — исключить из оценки. **`Not verified`** — применимо, но
   доказательств нет (baseline не читается, grep невозможен) — честная
   дыра, НЕ pass. «Проверил по tasks.md» ≠ verified.

4. **Completeness**
   - Tasks: `status.tasks` — `done < total` → CRITICAL на каждую
     незакрытую («Complete task: <desc>»).
   - Spec coverage: для каждой ADDED/MODIFIED requirement из дельт —
     поиск в `source_root` по ключевым словам требования (имена объектов,
     методов, реквизитов из SHALL-тела). Не найдено → CRITICAL
     «Requirement not found: <name>».
   - Нет `specs/` дельт → spec-проверки = `Not applicable`.

5. **Correctness — инвертированные проверки**
   - **REMOVED**: requirement в дельте несёт только имя — поведение бери
     из baseline `specs/<cap>/spec.md` библиотеки (точное имя после
     `Requirement:`, case-sensitive). Baseline пуст/не найден →
     `Not verified`, СТОП для этого пункта — непроверенное удаление не
     засчитывать. Ищи поведение baseline в коде; совпадения в
     `specs/`/`docs/` — не доказательство. Нашёл реализацию → CRITICAL
     «Removed requirement still implemented: <name>» + Migration note
     из дельты как рекомендация. Не нашёл — ожидаемый pass.
   - **RENAMED** (`FROM:`/`TO:`): поведение TO-requirement должно жить —
     baseline по FROM (или TO, если FROM уже синкнут). Имен символов не
     требовать — ренейм не меняет поведение. Не найдено → CRITICAL.
   - **MODIFIED**: проверяй текст в дельте (новую формулировку), не
     старую в baseline.

6. **Coherence**
   - Реализация следует design.md (выбранные решения vs фактический код).
   - Паттерны проекта: конвенции соседних файлов, префиксы объектов
     (`.env` `PROJECT_PREFIX`), каноны docs/ai. Расхождение → WARNING.

7. **Report**

```markdown
## Verify: <change-name>

| Измерение | Verified | Not verified | Not applicable |
| --- | --- | --- | --- |
| Completeness | n | n | n |
| Correctness | n | n | n |
| Coherence | n | n | n |

### Issues
- [CRITICAL] <что> — <file:line> — <рекомендация>
- [WARNING] ...
- [SUGGESTION] ...

### Вывод
<готов к archive / есть дыры — перечень; Not verified перечислить явно>
```

## Guardrails

- Verify — чтение, не правка: код и tasks.md не трогать (исправления —
  отдельным решением).
- Не выдумывать coverage: «похоже реализовано» без file:line — это
  `Not verified`.
- Частично читаемые артефакты ≠ verified — фиксируй причину.
- Baseline REMOVED никогда не брать из самой дельты — там только имя.
