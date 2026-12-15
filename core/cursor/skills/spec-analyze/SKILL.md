---
name: spec-analyze
description: >-
  Semantic validation of a spec change BEFORE implementation: ambiguity,
  duplication, coverage gaps, inconsistency, governance conflicts. Advisory
  quality gate between propose and apply — checks requirements quality,
  not code. Triggers: /spec-analyze, «проанализируй спеку», «проверь
  требования», «analyze спеки».
---

Analyze change artifacts — валидация требований до implementation.
Advisory, experimental (пилот spec-quality-loop).

**Компаньоны**: если для стека `<s>` из `.kit.json stacks[]` существует
`.agents/skills/spec-analyze-<s>/SKILL.md` — прочти все такие компаньоны
до шага 1, в порядке `stacks:[]`.

Инструмент: `python harness/tools/kit-spec/kit_spec.py` (далее `kit_spec`).
Канон: `harness/core/docs/ai/spec-workflow.md`.

**Advisory, не гейт**: analyze проверяет качество требований, не
реализацию. Решение по findings — за оператором; apply/archive не
требуют analyze.

**Read-only**: файлы не мутировать. Read-only диагностика
(`kit_spec validate/status`, `kit_layout verify`, status-команды)
разрешена — фиксируй выполненные команды и результаты в отчёте.

**Input**: Optionally specify a change name. If omitted, infer from context;
if vague — prompt via `kit_spec list --json`.

## Steps

1. **Select the change** — как в spec-apply (infer → auto-select → prompt).
   Announce: "Using change: <name>". Зафиксируй версии артефактов
   (дата/hash или хотя бы список прочитанных файлов) — ссылки `file:line`
   в отчёте без версии могут устареть.

2. **Load artifacts**

   ```bash
   python harness/tools/kit-spec/kit_spec.py status "<name>" --json
   ```

   Read `proposal.md`, `design.md`, `tasks.md`, все `specs/<cap>/spec.md`
   дельты, `operator-checklist.md` и `implementation-notes.md` при наличии.
   Для каждой capability с MODIFIED/REMOVED requirements — baseline
   `specs/<cap>/spec.md` библиотеки (новая capability → `Not applicable`,
   недоступный — `Not verified`).

   **Governance-каноны** (читать всегда, если есть): in-force ADR
   (`docs/adr/`), `CONTEXT.md`, `ROLES.md`, `spec-rules-*` потребителя.
   **Tooling-входы для kit/process change** (когда change правит
   harness/kit/tools): `.kit.json`, `layout.json`, шаблоны
   `tools/kit-spec/templates/`, скиллы `spec-verify`/`spec-sync`.
   Прочитанные и недоступные каноны фиксируй в отчёте. Допустимый дайджест:
   секция «ADR-контекст» в `design.md` change — принимается вместо полного
   чтения ADR, но помечай это в отчёте («канон через дайджест design»).

   Предпочитай узкие явные пути; широкие рекурсивные glob по
   `harness/stacks/**`, `.agents/skills/**` — не предпочтительны (timeout).

3. **Scope** — default: текущий change + затронутые baseline capability.
   - Новая capability без baseline → baseline-проверки `Not applicable`.
   - Ожидаемый baseline недоступен → `Not verified`.
   - Optional mode **cross-change**: при пересечении active changes
     (одна capability в нескольких changes) — сверка дельт между собой.
   - Optional mode **library audit**: аудит всех нормативных specs —
     только явно, никогда не дефолтный гейт каждого change.

4. **Findings** — категории:

   | Категория | Что ловит |
   | --- | --- |
   | duplication | одно правило сформулировано дважды (внутри change или change↔baseline) |
   | ambiguity | формулировка допускает >1 разумной трактовки исполнителем |
   | underspecification | требуемое поведение не задано достаточно для реализации/проверки |
   | coverage gap | requirement без реализующей task |
   | orphan task | task не покрывает ни один requirement (инфраструктурные — норма, отмечай отдельно) |
   | inconsistency | противоречие между артефактами change или change↔baseline/статусы |
   | terminology drift | одно понятие под разными именами между артефактами |
   | governance conflict | расхождение с in-force ADR, канонами потребителя, spec-rules |
   | feasibility/pilot design flaw | дизайн/протокол невыполним в заявленных условиях |
   | missing operator decision point | развилка, которую должен решать оператор, не зафиксирована |

   Границы: **ambiguity vs underspecification** — ambiguity: написано, но
   двусмысленно; underspecification: не написано вообще. **coverage gap vs
   orphan task** — gap: requirement без task; orphan: task без requirement.
   Расхождения статусов артефактов (напр. `[x]` vs открытый checklist)
   фиксируй как `inconsistency` — реализацию НЕ верифицируй.

   | Severity | Значение |
   | --- | --- |
   | CRITICAL | исполнитель неизбежно реализует неверно/не то; блокер пилота |
   | WARNING | дефект/неоднозначность, способная дать дефект реализации |
   | SUGGESTION | улучшение ясности/полноты |

   Без уверенности → SUGGESTION, не CRITICAL.

5. **Coverage summary**

   ```markdown
   | Requirement | Has task? | Task IDs | Notes |
   ```

   + orphan tasks списком. Requirements с forward-only ID сверяются
   механически по `[<CAP>-REQ-<n>]` в tasks.md; для changes без bracket-
   ссылок (contract forward-only, старые changes) — fallback на inline-
   упоминания ID в тексте задачи, отсутствие — честный gap.

6. **Report**

```markdown
## Analyze: <change-name>

| ID | Category | Severity | Location | Summary | Recommendation |
| --- | --- | --- | --- | --- | --- |
| <CAP>-A-1 | ... | ... | file:line | ... | ... |

### Coverage Summary
| Requirement | Has task? | Task IDs | Notes |

### Metrics
- Requirements / Tasks / coverage %; Critical/Warning/Suggestion counts;
  tasks with ID / total; ambiguities needing operator decision

### Questions for operator
<decision points, рекомендуемый вариант ответа>

### Canons read / unavailable
<список>

### Commands run
<read-only команды + результат>

### Not verified / Friction / Limits
- что не удалось проверить и почему
- непонятные инструкции, входы, которые пришлось искать вручную
- где не хватило IDs/traceability
- лишние/слишком дорогие проверки
```

## Guardrails

- Analyze — чтение + read-only диагностика, не правка: артефакты и код не
  трогать (corrections — отдельным решением после triage).
- Не выдумывать coverage: «похоже покрыто» без file:line — `Not verified`.
- Реализацию не верифицировать — это работа `spec-verify`/`spec-converge`;
  расхождение статусов — `inconsistency`, не gap реализации.
- friction/limits блок обязателен — пилот калибрует правила по нему.
