# tools/adr — инструментарий ADR

Работа с Architecture Decision Records у потребителя (`docs/adr/`).
Формат файлов: [ADR-FORMAT.md](../../docs/ai/ADR-FORMAT.md).
Монтируется потребителю как `tools/adr/` (kit-layout, core-tools).

## Модель supersession

Принятый ADR иммутабелен. Отмена решения — новый ADR с полем
`**Supersedes:** ADR-YYMMDD-XX`. Действующее множество (in-force)
выводится обходом графа: `accepted` минус цели `Supersedes` от accepted
ADR. Legacy `Status: superseded by ADR-X` читается как ребро `X → этот`.

## Команды

Из корня репозитория потребителя (корень = ближайший `docs/adr/` вверх
от cwd или `--root`):

```bash
python tools/adr/adr.py in-force       # действующие ADR (для гейта design)
python tools/adr/adr.py graph          # цепочки supersession
python tools/adr/adr.py index --write  # регенерация таблицы в docs/adr/README.md
python tools/adr/next_id.py --slug x   # следующий ADR-YYMMDD-XX
python tools/adr/check.py              # corpus + schema lint
python tools/adr/check.py --diff       # + freeze принятых ADR против git HEAD
python tools/adr/check.py --strict --verify
                                       # error-severity exit + assertions registry
python tools/adr/verify.py             # deterministic assertions verification.json
python tools/adr/verify.py --json      # machine-readable evidence
python tools/adr/test_adr.py           # регрессионные тесты
```

## verification.json

`docs/adr/verification.json` — машиночитаемый реестр верификации поверх
иммутабельных ADR. Version 1:

```json
{
  "version": 1,
  "records": {
    "ADR-YYMMDD-XX": {
      "affects": {"paths": ["conf/"], "modules": [], "metadata": []},
      "assertions": [
        {"id": "x-absent", "type": "path_absent", "path": "x", "because": "why"}
      ],
      "semantic": {"required": true, "focus": ["что проверить"]},
      "runtime": {"required": false, "notes": "какое runtime evidence нужно"}
    }
  }
}
```

Assertion types v1 сознательно минимальны: `path_exists`, `path_absent`,
`regex_present`, `regex_absent` (regex — по конкретному UTF-8 файлу).
`verify.py` по умолчанию исполняет assertions только для in-force accepted
ADR; `--all` — для всех записей, `--validate-only` — только схема.

## Коды check.py / verify.py

| Код | Severity | Что |
| --- | --- | --- |
| ADR001 | warning | имя файла не `YYMMDD-XX-slug.md` |
| ADR002 | warning | дубликат ID |
| ADR003 | warning | ссылка `ADR-YYMMDD-XX` без файла |
| ADR004 | warning | legacy id (`ADR-000N`, `docs/adr/000N-…`) |
| ADR005 | error | правка принятого ADR (HEAD status ≠ proposed), только `--diff` |
| ADR006 | error | `Supersedes:` на несуществующий ID |
| ADR007 | error | цикл Supersedes / два ADR supersede одну цель / self-supersede |
| ADR008 | warning | legacy `Status: superseded by` — перенести в `Supersedes:` нового |
| ADR009 | warning | индекс README рассинхронизирован / битые маркеры (`adr index --write`) |
| ADR010 | warning | файл не читается или нет `**Status:**` в шапке — freeze-защита не работает |
| ADR011 | warning | `**Supersedes:**` объявлен, но ADR-YYMMDD-XX не распознан — ребро потеряно |
| ADR012 | warning | `**ID:**` в шапке не совпадает с именем файла |
| ADR013 | error | `Status` вне enum `proposed\|accepted\|deprecated` (кроме legacy superseded-by) |
| ADR014 | error | нет `**ID:**` в шапке |
| ADR015 | error | невалидная календарная дата `YYMMDD` или slug не ASCII kebab-case |
| ADR016 | error | нет H1 или пустое тело решения |
| ADR017 | warning | дублируются поля `ID/Status/Supersedes` в шапке |
| ADR020 | error | `verification.json` битый или невалиден по схеме |
| ADR021 | warning | registry ссылается на ADR вне in-force / несуществующий ADR |
| ADR022 | error | deterministic assertion failed |

Exit code: `1` с `--diff` или `--strict` при наличии error-находок.
`verify.py` возвращает `1` при failed assertion или error-схеме registry.

## Индекс README

Таблица генерируется между маркерами `<!-- adr-index:start -->` /
`<!-- adr-index:end -->`. Колонка Status — derived (вычисленная), не
копия поля файла.
