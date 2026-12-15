# bsl-check / BSL Language Server

Статический анализ `.bsl`: обёртка [`check-bsl.py`](check-bsl.py) над
[BSL Language Server](https://github.com/1c-syntax/bsl-language-server).

Навык агента: [`bsl-check`](../../cursor/skills/bsl-check/SKILL.md).

## Бинарник не в git

В kit коммитятся только скрипт, пин, JSON-конфиг. Runtime (~500 МБ win+nix)
живёт в **кэше хоста**, не в worktree. Скачивает
[`update-bsl-language-server.sh`](update-bsl-language-server.sh).
`bootstrap-kit` / `init-kit-deps` **не** качают.

| Файл/каталог | В git? |
| --- | --- |
| `check-bsl.py`, `update-bsl-language-server.sh`, `bsl-language-server.json` | да |
| [`BSLLS_VERSION`](BSLLS_VERSION) (пин тега без `v`) | да |
| runtime в `$KIT_BSLLS_ROOT/<пин>/` | нет |
| sidecar `exe` / `app/` / `runtime/` / `bsl-language-server-linux/` | нет (fallback) |

Junction потребителя: `tools/bsl-check` → `harness/stacks/1c/tools/bsl-check` (скрипты).

## Кэш и резолвер

Порядок в `check-bsl.py`: `BSL_LANGUAGE_SERVER` / `--bsl-ls` →
`$KIT_BSLLS_ROOT/<пин>/` → sidecar рядом со скриптом.

- Без `KIT_BSLLS_ROOT`: `%LOCALAPPDATA%/1c-agent-kit/bslls` (Win),
  `~/.cache/1c-agent-kit/bslls` (Linux).
- SRV01 (несколько worktree): User env
  `KIT_BSLLS_ROOT=D:\tools\bslls` (не `.env` репо).
- Layout пина: `bsl-language-server.exe`, `app/`, `runtime/`,
  `bsl-language-server-linux/`.
- Чужой подкаталог кэша (другой пин) **не** подставляется.

Печать пути без запуска BSLLS:

```bash
python harness/stacks/1c/tools/bsl-check/check-bsl.py --which
```

Нет лаунчера → exit 2 и рецепт. Sidecar — последний fallback; **новые**
установки туда не класть (только `--local`).

## Новый хост / другой ПК

После clone + `git submodule update --init` + `bootstrap-kit`:

```bash
# один раз на (хост × пин), не на каждый worktree
bash harness/stacks/1c/tools/bsl-check/update-bsl-language-server.sh
```

Без флагов = версия из `BSLLS_VERSION` **в кэш**. **Не** передавай `--latest`
на чужом хосте: это бамп пина, не «поставить как у всех».

Sidecar (слот-сборка образа / аварийно):

```bash
bash harness/stacks/1c/tools/bsl-check/update-bsl-language-server.sh --local
```

Нужно на **хосте** (не через `sandbox/run.sh`):

- `unzip` (Git for Windows; Linux: `apt install unzip`)
- `gh` или `curl`
- сеть до GitHub (`1c-syntax/bsl-language-server` releases)

Allowlist Cursor (чтобы агент не ждал approve):

```json
"Bash(bash tools/bsl-check/update-bsl-language-server.sh:*)"
```

## Бамп версии (менять пин)

Релизы: <https://github.com/1c-syntax/bsl-language-server/releases>

```bash
# конкретный тег, в т.ч. pre-release (RC)
bash harness/stacks/1c/tools/bsl-check/update-bsl-language-server.sh --version 1.1.0-rc.3

# GitHub Latest = stable, RC пропускает
bash harness/stacks/1c/tools/bsl-check/update-bsl-language-server.sh --latest
```

Потом:

1. Smoke (см. ниже).
2. Commit в **kit** (`harness/`): только `BSLLS_VERSION` (+ скрипт/дока). Не
   бинарники.
3. В потребителе: bump gitlink `harness`.
4. Другие хосты: `git pull` → снова скрипт **без** флагов (докачает новый пин
   в кэш).
5. Linux workspace: образ `COPY` linux-дерево на **build**. После бампа — rebuild
   слотов. До follow-up Dockerfile: `--local` или sidecar на машине сборки.

## Проверка что работает

```bash
python harness/stacks/1c/tools/bsl-check/check-bsl.py --which
python harness/stacks/1c/tools/bsl-check/check-bsl.py --min-severity Error conf/path/Module.bsl
```

`--help` и `--which` не запускают BSLLS. Нужен прогон по `.bsl`. В слоте
в Linux workspace: `python3 tools/bsl-check/check-bsl.py …` напрямую
(`BSL_LANGUAGE_SERVER` в образе).

**Windows + Docker sandbox:** `tools/bsl-check` — junction с абсолютным
Windows-путём. Docker Desktop превращает его в `/mnt/host/c/...`, этого mount
в `agent-sandbox` нет → `can't open file '.../tools/bsl-check/check-bsl.py'`.
Обход: путь `harness/stacks/1c/tools/bsl-check/check-bsl.py`. `check-all.py` уже
предпочитает его. Кэш вне bind-mount sandbox не видит — тогда
`BSL_LANGUAGE_SERVER` в контейнер или sidecar `--local`. На 42 sandbox не
гоняют: `python harness/stacks/1c/tools/bsl-check/check-bsl.py` на хосте.

## Baseline (snapshot/diff)

`--write-baseline FILE` и `--baseline FILE` — native флаги поверх общего
engine [`harness/core/tools/baseline-diff/`](../../../../core/tools/baseline-diff/README.md)
(schema v1). Доказательство «0 новых ошибок» без ручного сравнения вывода:
pre-existing diagnostics подавляются по fingerprint, сдвиг строк → `moved`.

```bash
# snapshot до правок (записывает exit 0 даже при diagnostics)
python harness/stacks/1c/tools/bsl-check/check-bsl.py \
  --min-severity Warning \
  --write-baseline .tmp/<change>/bsl-before.json \
  conf/CommonModules/яя_конст/Ext/Module.bsl

# после правок — тот же scope и тот же --min-severity
python harness/stacks/1c/tools/bsl-check/check-bsl.py \
  --min-severity Warning \
  --baseline .tmp/<change>/bsl-before.json \
  conf/CommonModules/яя_конст/Ext/Module.bsl
```

Правила v1:

- **Strict explicit scope**: только positional `.bsl` paths; changed-files
  discovery и `--stdin` с baseline-флагами запрещены; валидация до
  `prepare_sources()` и до `no .bsl files` early-exit.
- Snapshot и diff — с **одинаковым `--min-severity`**; mismatch делает
  baseline stale через config identity (вместе с hash
  `bsl-language-server.json` и mode `analyze`).
- **Exit codes**: write → `0` при успехе записи, `2` при ошибке; diff →
  `1` только при **new errors**, `0` при new warnings/existing/fixed/moved,
  `2` при missing/corrupt/stale baseline или scope mismatch. Exit `0` — это
  «0 new errors», не обязательно «0 new diagnostics»; evidence разделяет
  `summary.new` и `summary.new_errors`.
- **Shared checkout**: diff сравнивает состояние scope, а не авторство агента;
  чужие правки между snapshot и diff могут дать `new`.
- **Newly-created / deleted файлы**: новый файл в scope → rc `2`
  (проверяй его отдельным plain mode); удалённый вход → rc `2` fail-closed.
- Text diff — секции `NEW`/`FIXED`/`MOVED`/`EXISTING` + summary; JSON —
  machine contract (`status`, `summary`, списки).
- Fingerprint **чувствителен к тексту `message`** diagnostic: смена текста
  правилом = `fixed`+`new`, не `existing`.
- `tool_version` — фактический `version:` из `launcher --version`
  (fallback `BSLLS_VERSION`); результат кэшируется в пределах процесса —
  JVM не спавнится повторно в одном invocation.

## Конфиг правил

[`bsl-language-server.json`](bsl-language-server.json). Схема:
<https://1c-syntax.github.io/bsl-language-server/configuration/schema.json>
