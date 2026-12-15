---
name: spec-converge
description: >-
  Independent convergence verification of a change implementation against
  its spec artifacts with evidence discipline: checkbox ≠ evidence, gap
  types missing/partial/contradicts/unrequested, append-only convergence
  tasks after operator consent. Experimental parallel to spec-verify.
  Triggers: /spec-converge, «сверь реализацию», «convergence check».
---

Converge implementation к спеке — верификация реализации после apply.
Advisory, **experimental** (пилот spec-quality-loop): parallel вход к
`spec-verify`, не замена; канонический вход выбирается после пилота.

**Компаньоны**: если для стека `<s>` из `.kit.json stacks[]` существует
`.agents/skills/spec-converge-<s>/SKILL.md` — прочти все такие компаньоны
до шага 1, в порядке `stacks:[]`.

Инструмент: `python harness/tools/kit-spec/kit_spec.py` (далее `kit_spec`).
Канон: `harness/core/docs/ai/spec-workflow.md`.

**Advisory, не гейт**: решение по gaps — за оператором; archive не
требует converge.

**Read-only default**: файлы не мутировать. Append convergence tasks —
только после явного согласия оператора (см. Append-only mode).

**Input**: Optionally specify a change name. If omitted, infer from context;
if vague — prompt via `kit_spec list --json`.

## Steps

1. **Select the change** — как в spec-apply (infer → auto-select → prompt).
   Announce: "Using change: <name>".

2. **Load artifacts**

   ```bash
   python harness/tools/kit-spec/kit_spec.py status "<name>" --json
   ```

   Read `proposal.md`, `design.md`, `tasks.md`, все `specs/<cap>/spec.md`
   дельты, `operator-checklist.md` и `implementation-notes.md` при наличии.
   Затронутый baseline `specs/<cap>/spec.md` — как в `spec-verify`
   (REMOVED/RENAMED поведение только из baseline). Корень исходников —
   `source_root` из `.kit.json`; если ключа нет — правило корня даёт
   stack-компаньон.

3. **Verify current state — независимо от checkbox.**

   Checkbox `[x]` в tasks.md — **заявление, не evidence**. Каждая задача
   и каждый requirement проверяются по фактическому состоянию.

   **Evidence discipline**: каждый positive verdict обязан иметь evidence
   или быть `Not verified`. Evidence — один из уровней:
   - `file:line` / static artifact;
   - результат команды/проверки (validate, тесты, lint);
   - runtime/test/UI/MCP observation;
   - operator confirmation — явно помеченное как таковое.

   Статусы: **`Verified`** / **`Not verified`** (применимо, evidence нет —
   честная дыра, НЕ pass) / **`Not applicable`** (проверка не предусмотрена —
   исключить из оценки). Stack-уровни evidence (напр. 1C: `conf/` → dev-ИБ →
   executable → operator) — в компаньоне.

4. **Classify gaps**

   | Gap type | Значение |
   | --- | --- |
   | missing | требование/task заявлены, реализации нет |
   | partial | реализовано частично — укажи, что покрыто, что нет |
   | contradicts | реализация противоречит spec/design |
   | unrequested | реализация есть, requirement/task нет (не в спеке) |

   `unrequested` — не дефект автоматом: решение — убрать, оформить в spec
   или признать допустимым. Severity — рубрика spec-verify:
   CRITICAL / WARNING / SUGGESTION.

5. **Report**

```markdown
## Converge: <change-name>

| Requirement/Task | Status | Evidence | Gap |
| --- | --- | --- | --- |
| <CAP>-REQ-1 | Verified | file:line / command | — |
| <CAP>-REQ-2 | Not verified | — | missing? |
| task 3.2 | Verified | ... | — |

### Gaps
| ID | Type | Severity | Location | Evidence | Recommendation |

### Metrics
- Verified / Not verified / Not applicable counts
- gaps by type; proposed convergence tasks: n

### Not verified / Friction / Limits
<обязательный блок: что не проверено, непонятные инструкции, дорогие проверки>
```

6. **Append-only convergence tasks** (только с явного согласия оператора)

   Default — отчёт read-only. После явного «да» оператора append новый
   раздел в **конец** `tasks.md`:

   ```markdown
   ## N. Сходимость YYYY-MM-DD

   - [ ] N.1 [<CAP>-REQ-<n>] <что закрыть> (missing|partial|contradicts|unrequested)
   ```

   - Старые задачи не переписываются, старые отметки/evidence не трогаются.
   - `unrequested` код не удаляется автоматически.
   - Без согласия — gaps остаются только в отчёте.
   - Loop: `apply → converge → apply → converge`; стоп — оператор или
     отсутствие новых gaps; escalation при зацикливании — вопрос оператору.

## Guardrails

- «Проверил по tasks.md» ≠ verified: checkbox — claim.
- Частично читаемые артефакты/недоступный runtime ≠ verified — фиксируй
  причину и уровень evidence, который удалось получить.
- Baseline REMOVED никогда не брать из дельты — там только имя.
- Friction/limits блок обязателен — пилот калибрует правила по нему.
