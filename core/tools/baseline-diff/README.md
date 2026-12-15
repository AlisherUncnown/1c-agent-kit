# baseline-diff

Общий engine snapshot/diff diagnostics для статических проверок
(`bsl-check`, `spec-lint`). Однофайловый модуль
[`baseline_diff.py`](baseline_diff.py), stdlib only.

Каталог с дефисом — не Python package. Потребители грузят explicit loader
через `importlib.util` (lazily, только в baseline-branch): `bsl-check` —
из `harness/core/tools/baseline-diff/`, `spec-lint` — из materialized
`tools/baseline-diff/` (kit-layout, resource `core-tools`).

## Baseline schema v1

```json
{
  "schema": 1,
  "tool": "bsl-check",
  "tool_version": "1.1.0-rc.9",
  "config_sha256": "<sha256 canonical config identity>",
  "created_utc": "informational-only",
  "scope": {
    "kind": "explicit-files",
    "items": ["conf/CommonModules/яя_конст/Ext/Module.bsl"],
    "sha256": "<sha256 canonical scope>"
  },
  "diagnostics": [
    {
      "path": "conf/CommonModules/яя_конст/Ext/Module.bsl",
      "line": 425,
      "column": 2,
      "severity": "Error",
      "code": "UnreachableCode",
      "message": "..."
    }
  ]
}
```

Правила:

- `schema` — integer `1`; несовпадение → stale/error.
- `tool` — `bsl-check` | `spec-lint`; чужой baseline не используется.
- `tool_version`, `config_sha256` — определяются инструментом; mismatch →
  stale.
- `scope.items` — canonical sorted unique repo-relative POSIX paths;
  `scope.sha256` — sha256 canonical JSON `{"kind", "items"}`.
- `path: null` — global diagnostics вне конкретного файла;
  `line`/`column` могут быть `null`.
- `created_utc` — informational-only, в stale-проверке не участвует.
- Запрещены absolute/host/temp пути (`temp_directory`, drive letters, UNC,
  `..`) — `BaselineError` на записи и нормализации.
- Canonical JSON для хэшей: UTF-8, `sort_keys`, compact separators,
  `ensure_ascii=False`. Пути не lower-case (git case-sensitive).
- Запись атомарная: parent dirs создаются, temp sibling + `os.replace`.
- Duplicate diagnostics сохраняются как отдельные occurrences (multiset).

## Fingerprint и matching

```text
fingerprint = (path или <global>, code, lowercase(severity), normalize_ws(message))
```

`line`/`column` в fingerprint не входят — хранятся для positional matching
и отображения. **Чувствительность к тексту `message`**: если инструмент
изменил текст diagnostic, fingerprint меняется → старая `fixed` + новая
`new` (documented limitation v1).

Normalization консервативная: `normalize_ws` схлопывает только whitespace.
Цифры, имена объектов, идентификаторы, регистр и пунктуация в `message`
сохраняются и различают fingerprint; path separators и repo-root в stored
diagnostics уже канонизированы до fingerprint.

Алгоритм `diff_diagnostics` — двухуровневый, multiset-safe:

1. multisets по `(fingerprint, line, column)`; совпавшие occurrence → `existing`;
2. residual по `fingerprint`, FIFO-пары baseline/current → `moved`;
3. residual current → `new`; residual baseline → `fixed`.

Сдвиг строки → `moved`, не `new`. Если одна из двух identical diagnostics
исчезла — вторая `existing`/`moved`, одна occurrence уходит в `fixed`.

Ограничение эвристики: старая diagnostic удалена + новая с тем же
fingerprint в другом месте того же файла — engine не доказывает, что это
разные случаи, и может классифицировать пару как `moved`/`existing`.
Совпадение после line shift — state matching, а не доказательство авторства
или semantic identity конкретного нарушения. Принято в v1.

## Strict scope v1

Baseline валиден только для того же canonical scope:

- `bsl-check`: `kind="explicit-files"`; обязательны explicit `.bsl` paths,
  changed-files discovery и `--stdin` запрещены.
- `spec-lint`: `kind="scan-roots"`; canonical `--path` или default scan roots.

Scope mismatch — operational/stale error (exit `2`), не пустой diff.
Newly-created/extra input не исключается молча — rc `2` с подсказкой;
новый файл проверяется отдельным plain mode. Удалённый explicit input —
fail-closed rc `2` до diff.

Scope identity описывает входные roots, но не доказывает transitive input
closure (ambient inputs `spec-lint` — глобальный id-index, specs, ADR —
могут легально менять diagnostics без смены scope hash).

Baseline diff сравнивает **состояние scope между snapshot и current run**, но
не авторство агента. В dirty shared checkout чужие правки между snapshot и
diff могут легально дать `new`; evidence обязан фиксировать scope, base/HEAD
и dirty-state контекст, а не читать diff как «все new создал этот агент».

## Exit semantics (адаптеры)

- `--write-baseline FILE` — analysis → запись; успех → exit `0` даже при
  diagnostics; ошибка write/scope → exit `2`.
- `--baseline FILE` — analysis → diff; exit `1` только при new
  severity=`error` (case-insensitive, `has_new_errors`); exit `0` при
  new warnings/existing/fixed/moved; exit `2` при missing/corrupt/stale
  baseline или scope mismatch.
- JSON diff — machine contract (`status`, `summary`, `new`, `fixed`,
  `moved`, `existing`); text diff — секции `NEW`, `FIXED`, `MOVED`,
  `EXISTING` + summary counts.
- `status` в JSON: `new-errors` | `new-diagnostics` | `clean`.
- Exit `0` у diff означает только «0 **new errors**», а не «0 **new
  diagnostics**»: new warnings не блокируют. Evidence обязан разделять
  `summary.new` и `summary.new_errors`; формулировка «0 new diagnostics»
  допустима только при `summary.new = 0`.

## Ограничения v1

- Diff сравнивает diagnostics, не семантику кода: подавляет diagnostic с
  тем же fingerprint, но не доказывает semantic equivalence изменённого
  блока. Context hash REQUIREMENT/MODULE_CONTRACT — future change.
- Schema v1 не имеет structured `related`/`semantic_key`. Агрегированные
  global diagnostics обязаны кодировать identity в `message`; для
  `spec-lint duplicate-scen-id` это deterministic file multiset без line
  numbers. Остаточная неоднозначность внутри одного file multiset и общий
  structured contract — v1.1 candidate.
- Нет git-aware scope, scope union, directory-root scanning для
  `bsl-check`.
- Нет bypass-флага для stale (`--allow-stale` не существует).

## API

`normalize_ws`, `normalize_repo_path`, `diagnostic_fingerprint`,
`canonical_scope`, `config_sha256`, `write_baseline`, `load_baseline`,
`diff_diagnostics`, `build_json_diff`, `render_text_diff`,
`has_new_errors`. Ошибки — `BaselineError` (CLI-адаптеры → exit `2`).

## Тесты

```bash
python harness/core/tools/baseline-diff/test_baseline_diff.py
```
