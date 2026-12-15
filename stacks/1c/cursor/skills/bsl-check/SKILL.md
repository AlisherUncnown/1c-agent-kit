---
name: bsl-check
description: >-
  Проверка BSL через bsl-language-server (check-bsl.py); см. AGENTS.md,
  docs/ai/code-standards.md
---

# Проверка BSL (bsl-language-server / BSLLS)

## Зачем

Статический анализ `.bsl` через обёртку
[`tools/bsl-check/check-bsl.py`](../../../tools/bsl-check/check-bsl.py) над
[BSL Language Server](https://github.com/1c-syntax/bsl-language-server).

Единый прогон всех проверок проекта — [`check-changed.sh`](../../../check-changed.sh) /
[`tools/check-all/`](../../../tools/check-all/README.md) (источник истины по чекам —
[`check_all.py`](../../../tools/check-all/check_all.py)).

После правок `.bsl` запускай проверку **перед финальным ответом** пользователю.
Это дешёвый чек по риску правки `.bsl`. Коммент/опечатка без кода — BSLLS не
гоняй, скажи что пропустил. XML метаданных / несколько типов файлов →
`check-changed.sh` по ним. Полный suite / load в ИБ — только риск или явная
просьба.

Код в `#Область яя_` должен проходить BSLLS или иметь комментарий о причине
отступления — см.
[`docs/ai/code-standards.md`](../../../docs/ai/code-standards.md).

## Команды (из корня репозитория)

Запуск прямой — `agent-sandbox` reserve/legacy, по умолчанию не нужен.

После правок файлов на диске:

```bash
python harness/stacks/1c/tools/bsl-check/check-bsl.py conf/.../Module.bsl
```

Канон на Windows-хосте — физический путь kit `harness/stacks/1c/tools/bsl-check/…`;
junction `tools/bsl-check` в reserve-sandbox может быть мёртвым. В Linux/слоте
`tools/bsl-check/check-bsl.py` тоже ок.

Проверка текста **без записи** в дерево (stdin):

```bash
python harness/stacks/1c/tools/bsl-check/check-bsl.py --stdin --path Module.bsl < file.bsl
```

Если известен логический путь модуля, передай его в `--path`, например
`conf/CommonModules/яя_Модуль/Ext/Module.bsl`.

Первичный прогон (только ошибки), затем полный режим:

```bash
python harness/stacks/1c/tools/bsl-check/check-bsl.py --min-severity Error conf/Path/To/Module.bsl
python harness/stacks/1c/tools/bsl-check/check-bsl.py conf/Path/To/Module.bsl
```

По умолчанию порог для кода возврата — `Warning`; см. `--min-severity` в
`python harness/stacks/1c/tools/bsl-check/check-bsl.py --help`.

## Обновление BSLLS (бинарь не в git)

Канон: [`tools/bsl-check/README.md`](../../../tools/bsl-check/README.md).

Runtime в **кэше хоста** (`KIT_BSLLS_ROOT/<пин>/`), не в каждом worktree.
`bootstrap-kit` не качает. Нет лаунчера → `check-bsl.py --which` (exit 2) и
рецепт; поставь **один раз на хост**:

```bash
# Общий кэш на хосте (User env, не repo .env):
# KIT_BSLLS_ROOT=D:\tools\bslls
bash harness/stacks/1c/tools/bsl-check/update-bsl-language-server.sh
python harness/stacks/1c/tools/bsl-check/check-bsl.py --which
```

Без `--latest` (бамп пина, не «как у всех»). Не качай в sidecar / worktree.
`--local` — только слот-сборка или авария.

Хост, **не** `sandbox/run.sh`. Нужны `unzip` + (`gh` или `curl`) + сеть GitHub.

**Бамп пина** (этот хост, потом commit `BSLLS_VERSION` в kit `harness/`):

```bash
bash harness/stacks/1c/tools/bsl-check/update-bsl-language-server.sh --version 1.1.0-rc.3
# GitHub Latest = stable, RC пропускает:
# bash harness/stacks/1c/tools/bsl-check/update-bsl-language-server.sh --latest
```

После — smoke на одном `.bsl` (не `--help` / `--which`: они BSLLS не запускают).

Reserve-sandbox на Windows: junction `tools/bsl-check` внутри контейнера —
битая ссылка на `/mnt/host/c/...`; это ещё одна причина использовать прямой
host Python.

Linux workspace: rebuild образа, linux-дерево копируется на `docker build`.

## Baseline evidence («0 новых ошибок»)

Приёмка оркестратора требует сравнения с baseline для pre-existing
ошибок модуля (протокол приёмки G1). Порядок:

```bash
# 1) snapshot ДО правок (тот же scope и --min-severity, что будет в diff)
python harness/stacks/1c/tools/bsl-check/check-bsl.py \
  --write-baseline .tmp/<change>/bsl-before.json conf/Path/Module.bsl

# 2) правки .bsl …

# 3) diff ПОСЛЕ правок — тот же explicit scope и тот же --min-severity
python harness/stacks/1c/tools/bsl-check/check-bsl.py \
  --baseline .tmp/<change>/bsl-before.json conf/Path/Module.bsl
```

- diff rc `0` = нет новых **errors** (new warnings не блокируют);
  секции `NEW`/`FIXED`/`MOVED`/`EXISTING` + summary — в отчёт как evidence
  (команда snapshot, команда diff, cwd, rc, counts, путь к baseline-файлу).
- rc `2` = scope/stale ошибка: другой набор входов, изменённый конфиг,
  missing baseline — пересними snapshot, не «проглатывай».
- **Strict scope**: только explicit `.bsl` paths (без discovery/`--stdin`);
  **newly-created** файл не добавляй в baseline scope — проверяй его
  отдельным plain mode (любая его diagnostic = новая). **Deleted** вход
  → rc `2` fail-closed.
- Engine и contract: `harness/core/tools/baseline-diff/README.md`.

## Коды возврата

- `0` — нет диагностик не ниже `--min-severity` (или baseline diff без
  new errors / успешный `--write-baseline`).
- `1` — есть диагностики не ниже `--min-severity` (или new errors в diff).
- `2` — ошибка запуска или конфигурации (в т.ч. missing/corrupt/stale
  baseline, scope mismatch).

## Инварианты для агента

- Чини **только** свои изменения. Чужой BSL не правь без запроса пользователя.
- Подавление замечаний: комментарии `// BSLLS:RuleKey-off` / `-on` (см. BSL LS).
- Параметр, меняющий поведение метода, должен читаться в теле — после правки
  проверь поиском по имени параметра (BSLLS не ловит неиспользуемый параметр;
  см. чек-лист корректности в [code-standards.md](../../../docs/ai/code-standards.md)).
