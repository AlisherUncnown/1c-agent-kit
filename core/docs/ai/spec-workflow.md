# Spec-workflow kit (spec-propose → spec-apply → spec-archive)

Легковесный флоу спек изменений: Markdown-конвенция `specs/` + инструмент
`tools/kit-spec/kit_spec.py` (stdlib, внутри harness — без host-deps).
Заменяет openspec CLI: ценность — конвенция и дисциплина; переплата
(npm-пакет, init-ловушка, artifact-graph) — убрана.

## Каталог

```text
specs/
├── .kit-spec.json                 # маркер {"spec_format": 1}
├── <cap>/spec.md                  # библиотека слитых спек (capability dirs)
└── changes/
    ├── <id>/                      # активный change (kebab-case)
    │   ├── proposal.md  design.md  tasks.md
    │   ├── operator-checklist.md  # опц.: ручные проверки оператора
    │   ├── implementation-notes.md# опц.: журнал отклонений (не архивируется)
    │   ├── executor-task.md       # опц.: контракт для слабой модели
    │   └── specs/<cap>/spec.md    # дельты (зеркалит путь библиотеки)
    └── archive/YYYY-MM-DD-<id>/   # завершённые
```

Зарезервированные дети `specs/`: `changes`, `README.md`,
`rules.local.json`. Дети `.*` — service. `project.md` —
tolerated-легаси (migrate-root переносит без WARN; каноном не является —
дом ему в docs/ проекта).
Легаси-корень `openspec/` — read-only (list/status/validate), миграция:
`kit_spec.py migrate-root --apply` (переносит в `specs/` и оставляет
junction-shim: `openspec/changes` → `specs/changes` и точечные
`openspec/specs/<cap>` → `specs/<cap>` для мигрированных capability — старые
ссылки продолжают работать;
shim в `.gitignore`).
Нестандартные `openspec/<dir>` миграция не переносит: остаются на месте
под shim для истории (список — `openspec/.kit-spec-keep`; WARN на каждой
команде до разбора оператором). Осознанный перенос такого каталога:
`migrate-root --apply --include-dir <name>` → `specs/<name>`.

## Инструмент

```bash
python harness/tools/kit-spec/kit_spec.py init            # scaffold specs/
python harness/tools/kit-spec/kit_spec.py new <id>        # scaffold change
python harness/tools/kit-spec/kit_spec.py instructions tasks --change <id>  # правила+шаблон (JSON)
python harness/tools/kit-spec/kit_spec.py list            # активные + прогресс
python harness/tools/kit-spec/kit_spec.py status <id>     # артефакты/задачи/блокеры
python harness/tools/kit-spec/kit_spec.py validate <id>   # структура (--all, --archive)
python harness/tools/kit-spec/kit_spec.py archive <id>    # гейты + move
python harness/tools/kit-spec/kit_spec.py migrate-root    # openspec/ -> specs/
python harness/tools/kit-spec/kit_spec.py clean-legacy    # rm .openspec.yaml (dry-run, --apply)
```

`archive` и `migrate-root --apply` сами удаляют `.openspec.yaml`
(мёртвый маркер openspec CLI) из затрагиваемых changes — `clean-legacy`
нужен только для уже-мигрированных деревьев с остатком.

Посторонние файлы в change — WARN validate (kit-семейство
`executor-*.md` тихо); на уровне library — WARN «файл не в
capability-каталоге» / «каталог без spec.md». Легитимные конвенции
потребителя глушатся через `specs/rules.local.json` (коммитится в репо
проекта; действует и на `changes/<id>/`, и на детей `specs/`):

```json
{"tolerated_files": ["review-*.md", "notes-*.md"],
 "tolerated_dirs": ["probe*"]}
```

Ad-hoc эксперименты (`build_probe.py`, `load-list.txt`) лучше чистить,
а не терпеть — но решение за проектом.

Проектные правила спека (роли артефактов, mental test, чек-листы
постановщика) — не в `rules.json`: это конвенции для модели, дом им —
`docs/ai/` потребителя (напр. `spec-rules-<proj>.md`) со ссылкой из
AGENTS.md. `rules.json` — kit-owned структурная схема артефактов;
consumer-overlay ограничен whitelist'ом файлов выше.

`instructions <artifact>` — единственный канал выдачи правил артефакту
(источник: `tools/kit-spec/templates/rules.json`; этот документ — канон-
пересказ для человека).

## Флоу

1. **propose** (скилл `spec-propose`): `kit_spec.py new <id>` → артефакты в
   порядке proposal → design → tasks → (дельты). Правила каждого — через
   `instructions`.
   **Поэтапный режим**: propose пишет только proposal, дальше скилл
   `spec-continue` — один артефакт за вызов, advisory commit-gate между
   артефактами. Триггеры: явный запрос, preset specialist/executive,
   `proposal_first=on`. Handoff между ролями — через git + имя change
   (`spec-continue <id>` в сессии следующего оператора):

   | Артефакт | Рекомендуемая роль |
   | --- | --- |
   | proposal | постановщик / любой preset |
   | design | аналитик / developer |
   | tasks | developer |
   | apply | developer |

   Роли advisory, не гейт.
2. **apply** (скилл `spec-apply`): реализация по чекбоксам `tasks.md`,
   прогресс — `status`. Дрифт требований по ходу — фиксировать (см. скилл).
3. **sync** (скилл `spec-sync`, проза): merge дельт в `specs/<cap>/`.
   Автоматизации нет — scope контролирует агент.
4. **archive** (скилл `spec-archive` → `kit_spec.py archive`): гейты →
   move в `changes/archive/YYYY-MM-DD-<id>`.

**Гейты качества (advisory, не блокеры):**

- **Adversarial authoring** (в propose, opt-in) — дорогие/архитектурные
  артефакты пишутся раундом author→reviewer→примирение + `*.council.md`
  audit trail. Триггер — явный запрос оператора, не дефолт.
  Механика — в скилле `spec-propose`.
- **spec-analyze** (experimental, между propose и apply) — **валидация
  требований**: семантическая проверка артефактов change до реализации
  (ambiguity, duplication, coverage gaps, governance conflicts и др.).
  Не проверяет код и реализацию. Скилл `spec-analyze`.
- **spec-verify** (между apply и archive) — семантическая сверка
  реализации с артефактами: completeness (tasks + spec coverage),
  correctness (инвертированные REMOVED/RENAMED-чеки по baseline
  `specs/<cap>/spec.md`), coherence (design/паттерны). Отчёт advisory —
  archive его не требует. Скилл `spec-verify`.
- **spec-converge** (experimental, после apply) — **верификация
  реализации** с evidence discipline: checkbox ≠ evidence, gap types,
  append-only convergence tasks только после согласия оператора.
  Experimental parallel пилот к `spec-verify`; канонический вход
  выбирается после пилота. Скилл `spec-converge`.
- **Preflight в apply** — незакоммиченные артефакты change → warn
  (apply от незафиксированной версии).

Различие фаз: **validation** требований (`spec-analyze`, до apply) — «правильно
ли написана спека»; **verification** реализации (`spec-verify`/`spec-converge`,
после apply) — «код соответствует спеке». Не смешивать критерии в одну
проверку.

Все semantic-проверки — **manual/advisory**: вызываются только явно, не
блокируют `spec-apply`, `spec-archive` или оркестратор. Hard gate — только
отдельным решением оператора после пилота.

### Requirement IDs (forward-only, optional contract)

Минимальная трассировка требование→task для analyze/converge:

- Новые/изменённые requirements в дельте могут получать стабильный ID
  `<CAP>-REQ-<n>`; `<CAP>` — короткий uppercase-префикс capability,
  зафиксированный в change (пример: `SPCM` для sale-price-currency-matrix).
  Совместимость с сопоставлением `spec-verify`/`spec-sync`: для новых
  requirements допустим префикс `<CAP>-REQ-<n> — <name>`; для
  MODIFIED/REMOVED существующего baseline имя после `Requirement:` совпадает
  с baseline.
- Task, **реализующая** requirement, ссылается на ID в квадратных скобках:
  `[<CAP>-REQ-<n>]`. Инфраструктурные и проверочные tasks могут быть без ID.
- Opt-out для конкретного change фиксируется явно в `proposal.md`.
- Без mass migration старых specs, без registry/graph. Полная
  traceability-система — отдельный design thread.

### spec-quality-checklist (optional, reviewer-owned)

Шаблон `tools/kit-spec/templates/spec-quality-checklist.md` — проверка
**качества требований**, не выполнения реализации: `[x]` = «требование
ясное/полное/проверяемое», не «код работает». Unchecked items advisory.
Копировать в рискованные changes вручную; триггеры: неоднозначная
постановка, новая бизнес-логика, документы/проведение/печать/права,
несколько actors/ролей.

Доктрина **dissolve**: содержимое change по мере реализации максимально
переносится в кодовую базу (анкеры code-as-spec, комментарии, ADR, docs/).
Архив — bookkeeping, ценность уже в коде; для docs-only репо библиотека и
архив остаются основным носителем.

## Правила артефактов

### proposal.md

- Секция **«Артефакты»** обязательна: оглавление со ссылками на `design.md`,
  `tasks.md` и каждый `specs/<cap>/spec.md`; относительные пути
  (Obsidian-совместимые). Если proposal писался раньше остальных — обновить
  секцию перед финальным статусом.
- Проблема — факты и контекст. Цель — проверяемое состояние «после».
- Ссылки на смежные changes/ADR/docs — только ссылки.

### design.md

- Секция **«Логирование»** обязательна при логируемых границах (интеграции,
  фоновые задания, обработка ошибок, многошаговые сценарии) — таблица
  событие/уровень/поля/точка по [ldd.md](ldd.md), стеко-нейтрально.
  Нет границ — секцию не добавлять. Triage gate (прочтение логов прогона) —
  чекбокс в `operator-checklist.md`.
- Решения — с причиной («почему так, а не иначе»).
- **ADR-гейт**: при наличии `docs/adr/` у потребителя перед дизайном —
  `python tools/adr/adr.py in-force`; дизайн согласован с
  действующими ADR, расхождение — через `Open Questions` + новый ADR с
  `Supersedes:`. Секция **«ADR-контекст»** — манифест просмотренных
  in-force, diverge и новых ADR (обязательна при `docs/adr/` или когда
  change создаёт ADR; при ревью — проверка соблюдения гейта, при
  archive — повод поднять `proposed` → `accepted`). Машинно: `validate`
  выдаёт WARN за отсутствие/дефект секции, `archive` блокирует дефект;
  все ID в строке «Новые ADR» должны существовать и быть `accepted`.
  Канон: [ADR-FORMAT.md](ADR-FORMAT.md) §In-force гейт design.

### tasks.md

- Конкретика **ЧТО/ГДЕ/КАК**: какие файлы/методы менять — исполнитель может
  быть слабой моделью. Каждый шаг — проверяемый чекбокс `- [ ]`.
- **Без git-шагов**: коммит, staging, push, ветка, PR — не задачи change.
- **Только агентские задачи.** Ручное тестирование, проверки в целевом
  runtime, задачи оператора — в `operator-checklist.md` (заголовок
  `# Оператор: ручная проверка`, чекбоксы `- [ ]`). Не входит в прогресс
  tasks.md и archive не блокирует (WARN; оператор проверяет после).
- code-as-spec: если change затрагивает код продукта — шаги на анкеры
  REQUIREMENT/MODULE_CONTRACT/VERIFIED-BY (см. [code-as-spec.md](code-as-spec.md)
  и binding стека).

### Дельты (`changes/<id>/specs/<cap>/spec.md`)

- Секции строго `## ADDED / MODIFIED / REMOVED / RENAMED Requirements`.
- Требование: `#### Requirement: <name>` + SHALL-тело + `##### Scenario:`
  (GIVEN/WHEN/THEN). REMOVED — без Scenario.
- Дельта — только изменения, не полная спека. Merge в библиотеку — на
  archive через `spec-sync` (проза, не автоматика).
- `<!-- code-as-spec: render -->` — capability рендерится из анкеров кода
  на archive (binding стека), а не мерджится прозой.

## Гейты archive

| Условие | Результат |
| --- | --- |
| `implementation-notes.md` существует | жёсткий отказ (review + delete; `--force` не обходит) |
| незакрытые `- [ ]` в `tasks.md` | отказ, `--force` обходит |
| незакрытый `operator-checklist.md` | WARN, не блокирует (проверки оператора после) |
| `validate` FAIL | отказ, `--force` обходит |
| дефект `## ADR-контекст` или новый ADR не `accepted` | отказ (process gate) |
| цель `archive/YYYY-MM-DD-<id>` есть | отказ |
| дельта без `specs/<cap>/` в библиотеке | WARN «sync?» (не блок) |

## См. также

| Документ | Что |
| --- | --- |
| [code-as-spec.md](code-as-spec.md) | анкеры требований в коде (рамка) |
| [ldd.md](ldd.md) | проектирование логов в design.md |
| `tools/kit-spec/templates/` | шаблоны + `rules.json` (источник `instructions`) |
| `specs/README.md` у потребителя | указатель сюда |
