# Формат ADR

ADR фиксирует архитектурное решение и причину выбора.

## Где хранить

- Каталог: `docs/adr/` у **потребителя** (не в kit).
- Создавать каталог лениво: только при первом ADR.
- Индекс: `docs/adr/README.md` — генерируемая таблица между маркерами
  `<!-- adr-index:start -->` / `<!-- adr-index:end -->`
  (`adr index --write`). Шаблон:
  [templates/docs/adr/README.md](../../../templates/docs/adr/README.md).

## Именование и ID

Ритм как у версии печатных форм `YYMMDD.XX` (если потребитель их ведёт), но для ADR:

- **ID (ссылка):** `ADR-YYMMDD-XX` — например `ADR-260616-01`
- **Файл:** `YYMMDD-XX-slug.md` — slug латиницей
- `YYMMDD` — дата **создания** решения (не дата каждой правки файла)
- `XX` — порядковый номер ADR за этот день, с `01` по `99`
- ID **стабилен**: правки текста номер не поднимают (иначе битые ссылки).
  Новое решение = новый ID + `Supersedes:` на старый.

Следующий ID: `python tools/adr/next_id.py --slug <slug>`.

В коде и specs ссылаться так: `ADR-260616-01` (не «ADR Имя YYMMDD»,
не `ADR-000N`).

## Минимальный шаблон

```md
# {Short title of the decision}

**ID:** ADR-YYMMDD-XX
**Status:** proposed | accepted | deprecated
**Supersedes:** ADR-YYMMDD-XX   <!-- опционально: этот ADR отменяет указанный -->

{1-3 sentences: what's the context, what did we decide, and why.}
```

Этого достаточно: ADR может быть одним абзацем.

## Иммутабельность и supersession

- **Принятый ADR не редактируется** (любой статус ≠ `proposed` в HEAD —
  файл заморожен, включая статусную строку). Проверка: `ADR005` в
  `check.py --diff` (FAIL).
- Отмена решения — **только** новый ADR с полем `Supersedes:`. Старый
  файл не трогаем.
- **In-force** (действующие) — derived-множество:
  `accepted` минус цели всех `Supersedes` от accepted ADR.
  Ребро от `proposed` ADR неактивно: цель остаётся in-force до принятия
  источника. Список: `python tools/adr/adr.py in-force`.
- Статус старого файла остаётся `accepted` — derived-статус
  `superseded by …` виден в индексе README и `adr graph`.

**Legacy:** `Status: superseded by ADR-X` в старых файлах читается
тулзой как ребро `X → этот` (WARN ADR008). Новые файлы так не писать —
источник истины один: `Supersedes:` в новом ADR.

## In-force гейт design

Перед `design.md` любого spec-change:

1. `python tools/adr/adr.py in-force` — действующее множество
   (нет `docs/adr/` — шаг пропустить).
2. Прочитать только in-force ADR — они ограничивают дизайн. Superseded
   и proposed-ребра — контекст, не обязательство.
3. Diverge (design идёт против in-force ADR) — не игнорировать и не
   править старый файл: пометка в `## Open Questions` design.md + новый
   ADR с `Supersedes:`.
4. Заполнить секцию `## ADR-контекст` в design.md (манифест: какие
   in-force просмотрены, diverge, новые ADR). Обязательна, если есть
   `docs/adr/` или change создаёт ADR. Проверка машинная: `kit_spec.py
   validate` выдаёт WARN, `archive` блокирует дефектную секцию; новые ADR
   к archive должны быть `accepted`.

## Формальная верификация

Модель — **deterministic-first**:

1. corpus lint (`check.py`) — схема, ссылки, supersession-граф, индекс,
   freeze accepted;
2. process lint (`kit_spec.py`) — `## ADR-контекст` в design, archive-гейты;
3. scoped deterministic verification (`verify.py`) — assertions из
   `docs/adr/verification.json`;
4. semantic review — LLM/человек только для остатка, который не сводится к
   deterministic проверке;
5. runtime evidence — operator-checklist/MCP/UI/тесты, вне базового lint.

`verification.json` — отдельный машиночитаемый реестр рядом с ADR, а не
frontmatter внутри файлов: accepted ADR остаются иммутабельными. Реестр
декларирует `affects`, deterministic `assertions`, а также необходимость
`semantic`/`runtime` evidence. LLM не «утверждает» соответствие: он обязан
вернуть `complies`, `violates` или `unknown` со ссылками на evidence;
`unknown`/low-confidence маршрутизируется человеку. Нет evidence ≠ complies.

## Опциональные секции

Добавлять только если есть реальная ценность:

- `Considered options`
- `Consequences`

## Когда предлагать ADR

Только если одновременно выполнены все условия:

1. Решение дорого откатывать.
2. Без контекста решение будет неочевидным.
3. Был реальный trade-off и выбор из альтернатив.

Если хотя бы одно условие не выполнено, ADR не нужен.

## Статус и spec-change

- Пока change в работе — часто `proposed`.
- При archive change, который опирался на ADR, — поднять `proposed` до
  `accepted` (заморозка начинается с момента `accepted`; правка
  `proposed`-файла не нарушает иммутабельность).

## Проверка

```bash
python tools/adr/check.py --strict --verify  # corpus + registry + assertions
python tools/adr/verify.py                   # только deterministic assertions
python tools/adr/check.py --diff             # freeze accepted против git HEAD
```

Схема: `Status` строго `proposed | accepted | deprecated` (legacy
`superseded by` — переходное исключение ADR008), обязательны `**ID:**`, H1
и непустое тело; дата `YYMMDD` должна быть валидной, slug — ASCII kebab-case.

Error-severity блокирует через `check-changed.sh --strict-errors` /
pre-commit: ADR005–007, ADR013–016, ADR020, ADR022. Warning-severity
не блокирует коммит. Тулзы и коды:
[tools/adr/README.md](../../tools/adr/README.md).

## Копирайт

Адаптировано из
[mattpocock/skills — ADR-FORMAT.md](https://github.com/mattpocock/skills/blob/main/skills/engineering/grill-with-docs/ADR-FORMAT.md)
(MIT). Supersession-модель — по
[intent-driven-template](https://github.com/intent-driven-dev/intent-driven-template)
(MIT). Навык: [/explore](../../cursor/skills/explore/SKILL.md).
Раскладка папок: [docs-layout.md](docs-layout.md).
