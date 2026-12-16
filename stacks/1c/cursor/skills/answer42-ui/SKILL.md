---
name: answer42-ui
description: >-
  Управление живым UI 1С:Предприятия через Answer42 (клиент тестирования) —
  открыть форму, кликнуть, заполнить, прочитать таблицу, снять скриншот.
  Триггеры: /answer42-ui, «проверь в тонком клиенте», «прогони UI в 1С»,
  «открой форму в 1С и проверь», «сними скриншот 1С».
---

# UI 1С через Answer42

Роль: UI-driver для exploration / diagnostics / ad-hoc / fallback — живой
осмотр формы, HTML/DOM-интроспекция, доказательные скриншоты. Canonical
regression runner выбирает проект-потребитель (kit его не навязывает).

Канон и ограничения: [answer42.md](../../../docs/ai/answer42.md).
Эксплуатация сервиса: [tools/answer42/README.md](../../../tools/answer42/README.md).

## Предусловие

HTTP-сервер Answer42 поднят и доступен в `tools/mcp-call`:

```bash
bash tools/mcp-call/mcp-call.sh --server answer42 session_status
```

Перед прогоном полезно убедиться, что сборка не отстала:
`bash tools/answer42/answer42.sh check` (exit 1 — есть новее).

Нет ответа — поднять (Windows):

```powershell
powershell -NoProfile -ExecutionPolicy Bypass -File tools/answer42/answer42.ps1 start
```

Дальше — `--server answer42`. Тяжёлые вызовы (`start_session`, `stop_session`,
печать, экспорт) — с `--timeout 300`.

## Сессия: свой id на тред

Общий id (`ui`) — источник тихих ошибок: два треда делят одну сессию, а **зависшая чужая**
сессия с тем же id ловит открытия форм и даёт ложные `ErrorWindow` / «Неверно задана
навигационная ссылка» (живой случай 29.09.2026 — см. «Известные дефекты» в
[answer42.md](../../docs/ai/answer42.md)).

- **Бери уникальный id на тред**, например:
  `SID="ui-${BB_THREAD_ID#thr_}"` (в скрипте) — и подставляй его во **все** вызовы.
- **Перед стартом:** `sessions_list` — убедиться, что id свободен и нет чужой сессии на той же ИБ.
- **Если `start_session` ответил «already exists»** — не переиспользовать, а **взять новый id**
  (добавить суффикс) и повторить.
- **После старта:** `session_status` — убедиться, что сессия действительно ваша (`base_url` — нужная
  публикация, живой test-client). Это дешёвая защита от «работаю в чужой сессии».
- **В конце — всегда** `stop_session(clean_data=true)`.
- **Чужое не трогать:** если `sessions_list` показывает чужую активную сессию или висит чужой
  `1cv8c.exe` — не останавливать и не убивать, а сообщить оператору.

## Минимальный прогон

```bash
SID="ui-${BB_THREAD_ID#thr_}"          # свой id на тред, не общий ui

# 0. pre-flight: чем заняты id, нет ли живой/мёртвой сессии (только чтение).
# До 0.5.13 занятый id мёртвой сессии не освобождался сам, а чужая сессия
# с тем же id даёт ложные ошибки навигации.
bash tools/mcp-call/mcp-call.sh --server answer42 sessions_list

# 1. сессия на нужной ИБ (URL публикации); учётка берётся из credential-стора
bash tools/mcp-call/mcp-call.sh --server answer42 --timeout 300 \
  start_session "{\"session_id\":\"$SID\",\"base_url\":\"http://127.0.0.1/dev_db\",\"idle_timeout_minutes\":30}"
bash tools/mcp-call/mcp-call.sh --server answer42 session_status "{\"session_id\":\"$SID\"}"   # это точно моя сессия?

# 2. что открыто
bash tools/mcp-call/mcp-call.sh --server answer42 active_window "{\"session_id\":\"$SID\"}"

# 3. структура окна (по умолчанию компактный профиль navigation)
bash tools/mcp-call/mcp-call.sh --server answer42 ui_tree "{\"session_id\":\"$SID\"}"

# 4. открыть список и прочитать строки (только чтение)
bash tools/mcp-call/mcp-call.sh --server answer42 open_navigation_link \
  "{\"session_id\":\"$SID\",\"navigation_link\":\"e1cib/list/Документ.ЗаказПокупателя\"}"
bash tools/mcp-call/mcp-call.sh --server answer42 table_rows "{\"session_id\":\"$SID\",\"name\":\"Список\",\"columns\":[\"Номер\",\"Дата\",\"Контрагент\"]}"

# 5. завершить обязательно
bash tools/mcp-call/mcp-call.sh --server answer42 --timeout 120 \
  stop_session "{\"session_id\":\"$SID\",\"clean_data\":true}"
```

## Работа с формой

- Не угадывать технические имена элементов: сначала `ui_tree`, затем
  `find_object` или `ui_tree` с фильтром `name`/`title`/`type`.
- `ui_tree` по умолчанию отдаёт `outline` (строка на узел) — читать построчно;
  вложенные объекты: `format="json"`. `table_rows` — `columns`+`rows`;
  нужные колонки — параметр `columns`, длинные ячейки — `max_cell_chars`.
- Действия: `focus_object`, `set_field_value`, `click_button`, `save_form`,
  `close_form`; таблицы — `table_*`; динамические списки — `dynamic_list_*`.
- После действия проверять состояние: `form_state`, `field_value_text`,
  `table_rows`, `user_messages`, `current_error_info`.

## Доказательства

```bash
bash tools/mcp-call/mcp-call.sh --server answer42 screenshot "{\"session_id\":\"$SID\"}"
bash tools/mcp-call/mcp-call.sh --server answer42 recording_start "{\"session_id\":\"$SID\"}"
bash tools/mcp-call/mcp-call.sh --server answer42 recording_stop "{\"session_id\":\"$SID\"}"
```

Без состояния формы, скриншота или записи задачу выполненной не объявлять.

## Запрещено

- Передавать логин/пароль в `start_session` — только credential-стор.
- Включать `--dev-tools` (`dev_eval` = произвольный BSL).
- Записывать и проводить в боевой ИБ без явной задачи оператора.
- Оставлять сессию живой: `stop_session(clean_data=true)` в конце.
- Переиспользовать `session_id` между задачами и работать под общим id `ui`:
  только свой id на тред (см. «Сессия: свой id на тред»), иначе получите занятый
  id или чужую сессию.
- **Останавливать/убивать чужую сессию или чужой `1cv8c.exe`** — сообщить оператору, не трогать.
- Трактовать пустой текст ошибки tool-call как «сбой платформы»: он означает
  сборку старше 0.5.7 (проверить `bash tools/answer42/answer42.sh check` и
  обновить); для диагностики — `current_error_info`, `user_messages`, лог
  `.tmp/answer42/http.err.log`.
