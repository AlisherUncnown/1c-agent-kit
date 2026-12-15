# <capability> — delta

<!-- Формат: секции ## ADDED / MODIFIED / REMOVED / RENAMED Requirements.
Каждое требование: #### Requirement: <name> + SHALL-тело + ##### Scenario:.
REMOVED — без Scenario. После merge попадает в specs/<cap>/spec.md библиотеки.
Requirement IDs (optional, forward-only): новым requirements можно давать
стабильный ID <CAP>-REQ-<n> (<CAP> — короткий uppercase-префикс capability,
зафиксированный в change), напр. «#### Requirement: SPCM-REQ-1 — Параметры
матрицы». Для MODIFIED/REMOVED имя после «Requirement:» совпадает с baseline —
ID-префикс не добавлять. Opt-out фиксируется в proposal.md. -->

## ADDED Requirements

#### Requirement: <name>

<Система SHALL ...>

##### Scenario: <name>

- **GIVEN** <состояние>
- **WHEN** <действие>
- **THEN** <результат>
