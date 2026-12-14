# tools/arch-rules — каталог архитектурных правил

Валидатор и генератор отчёта для машинного каталога архитектурных правил
потребителя (`docs/architecture/rules.json`). Монтируется как
`tools/arch-rules/` (kit-layout, `core-tools`).

Исполнительная спецификация формата — `check.py` и
[test_arch_rules.py](test_arch_rules.py). Этот README описывает контракт.

## Модель

- **Каталог** — consumer-owned JSON с нормами, source trace, readiness,
  coverage, limitations и implementation/test references.
- **Validator** — generic kit tool, проверяет каталог и актуальность
  generated `docs/architecture/coverage.md`.
- Каталог **не является enforcement-конфигом**: `check-all` не берёт из него
  severity/запуск/blocking правил. Блокируется только валидность самого
  каталога как артефакта.

## Команды

Из корня репозитория потребителя:

```bash
python tools/arch-rules/check.py                 # catalog + freshness report
python tools/arch-rules/check.py --no-report     # только catalog
python tools/arch-rules/check.py --write-report  # перегенерировать coverage.md
python tools/arch-rules/check.py --json          # machine-readable findings+summary
python tools/arch-rules/check.py --root PATH --catalog PATH --report PATH
python tools/arch-rules/test_arch_rules.py       # регрессионные тесты
```

`--write-report` сначала валидирует каталог; при ошибках report не меняется.
Успешная запись идёт через temporary file + `os.replace`. `--no-report` и
`--write-report` взаимоисключаемы (usage error → exit 2).

## Коды и exit

Формат находки: `<path>:<line>: error ARC<code>: <message>`.

| Код | Что |
| --- | --- |
| ARC001 | файл не читается, invalid JSON, duplicate JSON key, root не object, wrong `schema_version` |
| ARC002 | schema: missing/unknown key, wrong type/format, invalid path/id/date/duplicate rule id |
| ARC003 | unknown enum/category/method/kind/verification |
| ARC004 | source kind/url/revision/quote/hash/local quote mismatch |
| ARC005 | readiness/coverage/implementation/verification consistency |
| ARC006 | unresolved check/artifact/test/diagnostic reference |
| ARC007 | coverage report missing/stale |

Line: точная строка обещается только для JSON parse error; для schema/
consistency errors используется fallback `1`, в `message` — machine path
вида `rules[3].check.readiness`.

`--json` выводит объект `{findings, summary}`; `summary` содержит
`rules_total`, `findings_total`, `findings_by_code`, `by_readiness`,
`by_coverage` (ключи отсортированы).

Exit codes: `0` — находок нет; `1` — есть findings (включая unreadable/
invalid catalog); `2` — argparse/CLI usage error.

## Schema catalog v1

Закрытая схема (`additionalProperties=false`), duplicate keys на любом уровне —
ошибка. Корневые ключи: `schema_version` (int `1`), `id`
(`^[a-z0-9][a-z0-9-]*$`), `version` (`YYYY-MM-DD`), `categories`, `methods`,
`readiness`, `coverage` (непустые object ID → непустая строка), `rules`.

Rule: `id` (`^[A-Z0-9][A-Z0-9-]*$`, уникален), `category`, `title`, `severity`,
`statement`, `source`, `check`, `owner_decisions`.

Enum v1:

- `severity`: `critical`, `high`, `medium`, `low`;
- `readiness`: `ready`, `partial`, `review_only`, `planned`,
  `not_reproducible`;
- `coverage`: `full`, `scoped`, `indirect`, `none`;
- `verification`: `positive_negative`, `positive_only`, `none`;
- implementation `kind`: `check-all`, `tool`, `process`, `review`.

Пути в каталоге — нормализованные относительные POSIX: `/` разделитель, без
`\`, leading `./`, duplicate `//`, `.`/`..` segments, absolute paths и Windows
drive. Local source/artifacts/tests — repo-relative и должны существовать
внутри root; external source.path — upstream-relative locator.

## Implementation kind matrix

| kind | check | diagnostics | artifacts |
| --- | --- | --- | --- |
| `check-all` | non-empty | non-empty | non-empty |
| `tool` | null | может быть empty | non-empty |
| `process` | null | empty | может быть empty |
| `review` | null | empty | может быть empty |

Consistency:

- `verification=positive_negative|positive_only` требует непустого `tests`;
  `verification=none` требует пустого `tests`;
- `readiness=ready` требует implementation `check-all|tool` с непустыми
  `artifacts` и либо `verification=positive_negative` с tests, либо непустым
  `test_exemption_reason`;
- `coverage=full` требует `readiness=ready` и пустого `limitations`;
- `coverage=scoped|indirect` требует непустого `limitations`;
- `kind=process` с `verification=positive_negative` обязан назвать exact
  positive/negative pair в `notes`.

## Source trace

`source` = `{kind, path, anchor, url, revision, quote, quote_sha256}`.

- `quote` непустой, canonical LF (без `\r`), без trailing newline;
- `quote_sha256 = lowercase hex SHA-256 от quote.encode("utf-8")` после JSON
  decoding, без `strip`/normalization;
- `kind=local`: `url` и `revision` = `null`, файл существует, exact quote
  найден после нормализации CRLF/CR→LF;
- `kind=external`: `url` — `https://`, `revision` — 40 lowercase hex commit;
  network не вызывается; `quote_sha256` защищает целостность JSON-снапшота,
  но не доказывает неизменность upstream.

`anchor` в v1 informational и не валидируется.

## Reference validation

- Реестр `CHECKS` читается через `ast.parse` `tools/check-all/check_all.py`
  (первый positional string constant у вызовов `Check(...)`), consumer module
  не импортируется.
- `artifacts`/`tests` должны существовать внутри root.
- `diagnostic` обязан встречаться в artifacts или `check_all.py`; при
  `verification != none` — также в tests: exact literal или simple
  module-level assignment `NAME = "DIAGNOSTIC"` в Python artifact, и `NAME`
  найден в tests как отдельный идентификатор.
- **Limitation:** это лексическая проверка presence и формы ссылок; она не
  доказывает semantic quality тестов и фактическое исполнение проверок.

## Generated coverage report

`coverage.md` рендерится только из каталога: шапка + HTML-comment
`GENERATED`, id/version без timestamp, counts by readiness/coverage/category,
таблица всех правил, раздел неполного покрытия с limitations, фиксированное
предупреждение о лексической reference validation. Ordering rules by `id`,
counts by key; render пишет LF + final newline.

Freshness сравнивает canonical LF render с текстом report после CRLF/CR→LF
нормализации. Ручная правка содержимого даёт ARC007.
