#!/bin/bash

# Kit load engine — consumer root ищется подъёмом от каталога движка до маркера
# (см. _resolve_consumer_root): после миграции на слои движок лежит в
# harness/stacks/1c/tools/load-changed-files, до неё — в harness/tools/load-changed-files.

# ==============================================================================
# Скрипт для загрузки измененных файлов конфигурации 1С из git
# ==============================================================================
#
# ОПИСАНИЕ:
#   Загружает в конфигурацию 1С файлы из git (предпочтительно) или из явного списка
#   (--list-file, фолбэк). По умолчанию — git: working-tree (staged/unstaged/untracked)
#   плюс committed-изменения с маркера последней загрузки (merge из других веток)
#   в conf/ и cfe.xml/, без удалённых.
#   --list-file — только если нужных файлов нет среди git-изменений (dirty worktree,
#   resync без diff, изоляция перечня). Полностью заменяет git-discovery, не union.
#
# ПЕРВИЧНАЯ НАСТРОЙКА:
#   1. cp .env.example .env
#   2. Настроить пути в .env файле
#   3. Запустить: ./load-changed-files.sh
#
# ИМЯ БАЗЫ В СТАРТЕРЕ 1С (IBName):
# Конфигуратор из стартера в командной строке даёт /IBName"слот", не /F"каталог".
# Скрипт матчит каталог ИБ и имена слотов из ibases.v8i (Connect=File= / Srvr=+Ref=).
# Переименование слота в стартере не ломает автозакрытие. Явный .v8i: IBASES_V8I.
#
# НАСТРОЙКИ ПРОЕКТА:
#   Все настройки скриптов проекта хранятся в .env файле.
#   Для получения шаблона: cp .env.example .env
#   Затем отредактируйте .env файл с своими путями.
#
# ИСПОЛЬЗОВАНИЕ:
#   ./load-changed-files.sh [ОПЦИИ]
#
# ПАРАМЕТРЫ:
#   -c, --config-path PATH      Путь к папке conf (по умолчанию: conf)
#   -e, --extensions-path PATH  Путь к папке расширений (по умолчанию: cfe.xml)
#   -g, --git-path PATH         Путь к git репозиторию (по умолчанию: .)
#   -i, --ib-connection CONN    Строка подключения к ИБ (по умолчанию: /F"C:/base/proj")
#   -d, --designer-path PATH    Путь к 1cv8.exe
#   -n, --no-close              Запретить автозакрытие конфигуратора
#       --allow-close-designer  Явно разрешить автозакрытие конфигуратора.
#                               Автозакрытие — ТОЛЬКО явное: -H/-C/--refresh-variants
#                               его больше не включают (убитый процесс оставляет
#                               в ИБ висячий сеанс «Конфигуратор» на ibsrv).
#       --reopen-designer       Открыть конфигуратор после загрузки
#   -H, --human-mode            Старый режим: подробный лог + переоткрыть конфигуратор.
#                               Файловая ИБ эксклюзивна: перед запуском узел ibsrv
#                               и зависший ibcmd на этой базе останавливаются,
#                               /S на локальный узел конвертируется в /F"<IBSRV_DB_PATH>".
#                               Узел не нужен вовсе: при LOAD_ENGINE=ibcmd + /S на
#                               локальный узел движок сам заменяется на designer по /F
#                               (мёртвый ibsrv — не отказ).
#   -C, --open-client           Быстрый тест: загрузить, обновить БД (-U) и открыть
#                               тонкий клиент 1С (1cv8c.exe). Закрытие конфигуратора/
#                               клиента — только явное (--allow-close-designer /
#                               AUTO_CLOSE_CLIENT=true).
#       --client-keys KEYS      Дополнительные ключи запуска тонкого клиента (строка целиком),
#                               напр. --client-keys '/C"ЗапуститьОбновлениеИнформационнойБазы"'
#       --refresh-variants      После загрузки актуализировать варианты отчётов: клиент с ключом
#                               БСП ЗапуститьОбновлениеИнформационнойБазы (нужен, если добавлен
#                               или изменён settingsVariant — иначе варианта нет в списке на форме).
#                               Закрытие чужих процессов не включает.
#   -u, --auto-unsupport        Автоматически снимать с поддержки загружаемые объекты
#   -U, --update-db             Обновить конфигурацию базы данных после загрузки
#       --list-file PATH        Фолбэк: явный список (заменяет git); PATH=- для stdin
#       --no-extensions         Только conf, без cfe.xml (если агент не менял расширения —
#                               иначе git подтянет чужие правки cfe.xml и загрузка упадёт)
#       --reset-marker          Сбросить маркер HEAD последней загрузки (rebase/force-push/resync)
#                               При чистом дереве + merge НЕ заливает файлы (см. infer merge-marker).
#   -F, --full-resync           Полная загрузка conf/ целиком (без partial) + reset-marker
#                               + авто-UpdateDBCfg; лечит «Неверный путь к данным»/
#                               «Неизвестный объект» после merge/rebase, когда ИБ отстала
#                               от диска. Без --list-file.
#       --force-partial         Форсировать --partial даже при Configuration.xml в списке.
#                               Без флага список с корневым файлом грузится changeset-режимом
#                               (без -partial): так грузятся свойства корня и добавление/
#                               удаление объектов. В --partial ibcmd корневой файл отвергает.
#       --force-sessions        При ошибке /UpdateDBCfg из-за HTTP-клиентов повторить его
#                               с -Dynamic- -SessionTerminate force (сеансы завершаются
#                               принудительно). Экв. UPDATE_DB_FORCE_SESSIONS=true.
#       --no-force-sessions     Запретить принудительное завершение сеансов (экв. env=false)
#       --drop-designer-sessions  Явно разрешить снятие висячих сеансов «Конфигуратор»
#                               в ИБ через ibcmd session terminate (узел не перезапускается).
#                               Экв. IB_LOAD_DROP_DESIGNER_SESSIONS=true.
#       --verbose               Подробный вывод (по умолчанию — краткий для агентов)
#   -h, --help                  Показать эту справку
#
# ФАЙЛЫ НАСТРОЕК:
#   README.md                 Общая документация проекта
#   .env.example              Пример файла настроек (скопируйте в .env)
#   .env                      Файл с настройками (читается автоматически, игнорируется git)
#
# ПЕРЕМЕННЫЕ ОКРУЖЕНИЯ:
#   CONFIG_PATH               Путь к папке conf
#   EXTENSIONS_PATH           Путь к папке расширений (по умолчанию: cfe.xml)
#   GIT_PATH                  Путь к git репозиторию
#   IB_CONNECTION             Строка подключения к ИБ
#   DESIGNER_PATH             Путь к 1cv8.exe
#   AUTO_CLOSE_DESIGNER       Автоматически закрывать конфигуратор (true/false, по умолчанию: false)
#   REOPEN_DESIGNER_AFTER_LOAD Открывать конфигуратор после загрузки (true/false, по умолчанию: false)
#   AUTO_UNSUPPORT_OBJECTS    Автоматически снимать с поддержки загружаемые объекты (true/false, по умолчанию: false)
#   PARENT_CONFIG_PY          Путь к parent_config.py для preflight поддержки
#                             (по умолчанию: scripts/parent_config.py потребителя, иначе канон в kit)
#   UPDATE_DB                 Обновить конфигурацию базы данных после загрузки (true/false, по умолчанию: false)
#   UPDATE_DB_FORCE_SESSIONS  true (по умолчанию; false автоматически, если задан IBSRV_PID_FILE)
#                             — если /UpdateDBCfg упал из-за активных сеансов (HTTP-клиенты,
#                             исключительная блокировка), повторить обновление с
#                             -Dynamic- -SessionTerminate force. Пользователи отключаются
#                             принудительно, в лог пишется WARN. На базах на автономном
#                             сервере (ibsrv) force роняет сервер в mdmp — там false.
#   XML_LINT                  true (по умолчанию) — preflight линтера метаданных потребителя
#                             (tools/metadata-xml-lint/check.py): XML дельты conf/ + каталоги
#                             изменённых расширений, список — файлом (--list-file).
#                             Стоп до импорта только на коде 1 ([ERROR]); коды 2/3/4 — WARN.
#                             Нет тулзы — пропуск с WARN.
#   METADATA_LINT_PY          Путь к check.py линтера (по умолчанию tools/metadata-xml-lint/check.py)
#   APACHE_SERVICE_NAME       Имя службы Apache (например, Apache2.4). Если задано и UPDATE_DB=true —
#                             служба останавливается перед /UpdateDBCfg и запускается после.
#                             Освобождает lock файловой ИБ и пересоздаёт worker httpd.exe с wsap24.dll
#                             (см. docs/ai/load-config-to-dev.md). Пусто = Apache не трогаем.
#   SKIP_EXTENSIONS           true — только conf, без расширений (то же, что --no-extensions)
#   RESET_LOAD_MARKER         true — то же, что --reset-marker
#   FULL_RESYNC               true — то же, что --full-resync
#   FORCE_PARTIAL             true — то же, что --force-partial (оставить --partial
#                             даже при Configuration.xml в списке; ibcmd его отвергнет)
#   LOAD_HIDE_FILES           «;»-список путей относительно корня репо: на время
#                             LoadConfigFromFiles переименовать в *.hidden-for-load
#                             (типовая битая форма УНФ при -F / Configuration.xml).
#                             Спрятанные пути не проверяются preflight-линтом
#   LOAD_VERBOSE              true — то же, что --verbose
#   LOG_FILE_LIST_THRESHOLD   Порог поименного вывода файлов в -H/-C/--verbose (по умолчанию: 100)
#   IB_LOAD_STRICT            true — защиты «ворктри» и «чужая грязь conf/» дают жёсткий
#                             отказ (exit) вместо WARN (по умолчанию: false)
#   IB_LOAD_FROM_WORKTREE     true — осознанное разрешение грузить из ворктри
#                             (гасит защиту «ворктри», по умолчанию: false)
#   IB_LOAD_DROP_DESIGNER_SESSIONS  true — то же, что --drop-designer-sessions
#   AUTO_CLOSE_CLIENT         Автоматически закрывать тонкий клиент перед загрузкой
#                             (true/false, по умолчанию: false)
#
# ЖУРНАЛ ЗАГРУЗОК:
#   .tmp/load-history.jsonl — append-only JSONL, одна строка = одна попытка:
#   движок/флаги/argv, время, exit-код, поколение конфигурации до/после,
#   висячие сеансы, причина остановки. Не в git.
#
# ПРИМЕРЫ:
#   ./load-changed-files.sh                           # Использует настройки из .env
#   ./load-changed-files.sh -c "conf" -g "."          # Переопределение через параметры
#   export IB_CONNECTION="/S server/base" && ./load-changed-files.sh  # Через переменные окружения
#   DESIGNER_PATH="/path/to/1cv8.exe" ./load-changed-files.sh         # Переопределение пути
#   ./load-changed-files.sh -n                        # Запретить автозакрытие конфигуратора
#   ./load-changed-files.sh --allow-close-designer    # Явно разрешить автозакрытие
#   ./load-changed-files.sh --reopen-designer         # Открыть конфигуратор после загрузки
#   ./load-changed-files.sh -H                        # Старый режим (закрыть + переоткрыть)
#   ./load-changed-files.sh -C                        # Загрузить, обновить БД, открыть клиент
#   ./load-changed-files.sh -u                        # Снять с поддержки и загрузить автоматически
#   ./load-changed-files.sh -U                        # Загрузить и обновить базу данных
#   ./load-changed-files.sh -U --list-file .tmp/agent-load.txt  # Фолбэк, если нет в git
#   ./load-changed-files.sh -U --no-extensions                  # Только conf, без расширений
#
# АЛГОРИТМ РАБОТЫ:
#   1. Список файлов: git (working-tree + committed с маркера) ИЛИ --list-file (фолбэк)
#   2. Создание списка измененных файлов основной конфигурации в UTF-8 файле
#   3. Запуск 1С:Предприятие с командой 1cv8.exe CONFIG /LoadConfigFromFiles -listfile
#      для основной конфигурации (partial) и отдельные вызовы /LoadConfigFromFiles
#      -Extension для каждого изменённого расширения (целиком)
#
# ==============================================================================

# Цвета для вывода
RED='\033[0;31m'
GREEN='\033[0;32m'
YELLOW='\033[1;33m'
BLUE='\033[94m'
NC='\033[0m' # No Color

# Краткий вывод по умолчанию (агенты); --verbose или -H/-C — полный лог
VERBOSE="${LOAD_VERBOSE:-false}"
# Журнал загрузок (.tmp/load-history.jsonl): сырой argv и время старта —
# до парсинга аргументов (парсер сдвигает $@).
LOAD_ARGV="$0${*:+ $*}"
LOAD_TS_START=$(date +%s)
LOAD_TS_START_ISO=$(date '+%Y-%m-%dT%H:%M:%S%z')
for _preload_arg in "$@"; do
    case "$_preload_arg" in
        --verbose) VERBOSE=true ;;
        -H|--human-mode|-C|--open-client) VERBOSE=true ;;
    esac
done

# Функция для логирования
log() {
    local level="$1"
    local message="$2"
    if [[ "$level" == "INFO" && "$VERBOSE" != "true" ]]; then
        return 0
    fi
    local timestamp=$(date '+%Y-%m-%d %H:%M:%S')
    case "$level" in
        "ERROR")
            echo -e "${RED}[$timestamp] ОШИБКА: $message${NC}" >&2
            ;;
        "WARN")
            echo -e "${YELLOW}[$timestamp] ПРЕДУПРЕЖДЕНИЕ: $message${NC}"
            ;;
        "INFO")
            echo "[$timestamp] ИНФО: $message"
            ;;
        "SUCCESS")
            echo -e "${GREEN}[$timestamp] УСПЕХ: $message${NC}"
            ;;
        *)
            echo "[$timestamp] $message"
            ;;
    esac
}

# Краткая строка в тихом режиме (без списка файлов и таймингов этапов)
log_quiet() {
    [[ "$VERBOSE" == "true" ]] && return 0
    echo "[$(date '+%Y-%m-%d %H:%M:%S')] $1"
}

# ponytail: при большом partial-списке поименный log в -H/-C/--verbose тормозит терминал
LOG_FILE_LIST_THRESHOLD="${LOG_FILE_LIST_THRESHOLD:-100}"

log_file_list() {
    local header="$1"
    local list_file="$2"
    local detail_hint="${3:-}"
    local count line

    [[ -f "$list_file" && -s "$list_file" ]] || return 0
    count=$(wc -l < "$list_file" | tr -d ' ')
    log "INFO" "$header"
    if [[ "$count" -gt "$LOG_FILE_LIST_THRESHOLD" ]]; then
        log "INFO" "  $count элементов (порог $LOG_FILE_LIST_THRESHOLD, без поименного вывода${detail_hint:+; $detail_hint})"
        return 0
    fi
    while IFS= read -r line || [[ -n "$line" ]]; do
        [[ -z "$line" ]] && continue
        log "INFO" "  $line"
    done < "$list_file"
}

# Тайминг этапов: wall-clock через date +%s (не $SECONDS — в Git Bash/MSYS не тикает во время долгих git).
TIMING_SCRIPT_START=""
TIMING_LAST_MARK=""
TIMING_ACTIVE=false

timing_now() {
    date +%s
}

timing_format_duration() {
    local total_sec="$1"
    if [[ "$total_sec" -ge 3600 ]]; then
        printf '%dh %02dm %02ds' $((total_sec / 3600)) $(((total_sec % 3600) / 60)) $((total_sec % 60))
    elif [[ "$total_sec" -ge 60 ]]; then
        printf '%dm %02ds' $((total_sec / 60)) $((total_sec % 60))
    else
        printf '%ds' "$total_sec"
    fi
}

timing_reset() {
    TIMING_SCRIPT_START=$(timing_now)
    TIMING_LAST_MARK=$TIMING_SCRIPT_START
    TIMING_ACTIVE=true
}

timing_mark() {
    local label="$1"
    [[ "$VERBOSE" != "true" ]] && return 0
    if [[ "$TIMING_ACTIVE" != "true" ]]; then
        timing_reset
    fi
    local now delta_sec total_sec
    now=$(timing_now)
    delta_sec=$((now - TIMING_LAST_MARK))
    total_sec=$((now - TIMING_SCRIPT_START))
    [[ "$delta_sec" -lt 0 ]] && delta_sec=0
    [[ "$total_sec" -lt 0 ]] && total_sec=0
    log "INFO" "[время] ${label}: +$(timing_format_duration "$delta_sec") (с начала: $(timing_format_duration "$total_sec"))"
    TIMING_LAST_MARK=$now
}

timing_summary() {
    local extra="${1:-}"
    if [[ "$TIMING_ACTIVE" != "true" ]]; then
        return 0
    fi
    local now total_sec
    now=$(timing_now)
    total_sec=$((now - TIMING_SCRIPT_START))
    [[ "$total_sec" -lt 0 ]] && total_sec=0
    local duration
    duration=$(timing_format_duration "$total_sec")
    if [[ "$VERBOSE" != "true" ]]; then
        if [[ -n "$extra" ]]; then
            echo "[$(date '+%Y-%m-%d %H:%M:%S')] Итого: ${duration} | $extra"
        else
            echo "[$(date '+%Y-%m-%d %H:%M:%S')] Итого: ${duration}"
        fi
        return 0
    fi
    if [[ -n "$extra" ]]; then
        log "INFO" "[время] Итого: ${duration} | $extra"
    else
        log "INFO" "[время] Итого: ${duration}"
    fi
}


# OS-абстракция (generic: tools/os/ у потребителя)
_KIT_LOAD_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# Корень потребителя — не арифметикой "../../..", а по маркеру: жёсткая глубина
# ломается при смене раскладки kit (core/stacks vs legacy), а также когда движок
# зовут через линк tools/load-changed-files. Маркер корня: tools/load-project-env.sh
# (его source'ит движок) + load-changed-files.sh или .kit.json рядом — так корень
# не спутать с harness/ (в нём ни того, ни другого нет).
_resolve_consumer_root() {
    local dir="$1"
    while [[ -n "$dir" && "$dir" != "/" && "$dir" != "." ]]; do
        if [[ -f "$dir/tools/load-project-env.sh" ]] \
            && { [[ -f "$dir/load-changed-files.sh" ]] || [[ -f "$dir/.kit.json" ]]; }; then
            printf '%s\n' "$dir"
            return 0
        fi
        dir="$(dirname "$dir")"
    done
    return 1
}
if ! _CONSUMER_ROOT="$(_resolve_consumer_root "$_KIT_LOAD_DIR")"; then
    # Последний резерв — историческая глубина legacy-раскладки
    # (<root>/harness/tools/load-changed-files → ../../..).
    _CONSUMER_ROOT="$(cd "${_KIT_LOAD_DIR}/../../.." && pwd)"
fi
# shellcheck source=tools/load-project-env.sh
source "${_CONSUMER_ROOT}/tools/load-project-env.sh"
load_project_env "${_CONSUMER_ROOT}"
# Слот: .env в worktree (/work), не в каталоге kit
for _env_root in "${WORKTREE:-}" "/work" "$(pwd)"; do
    [[ -z "${_env_root}" || ! -f "${_env_root}/.env" ]] && continue
    _env_root="$(cd "${_env_root}" && pwd)"
    [[ "${_env_root}" == "${_CONSUMER_ROOT}" ]] && break
    load_project_env "${_env_root}"
    break
done
# shellcheck source=tools/os/detect.sh
source "${_CONSUMER_ROOT}/tools/os/detect.sh"
source "${_CONSUMER_ROOT}/tools/os/paths.sh"
source "${_CONSUMER_ROOT}/tools/os/apache.sh"
source "${_CONSUMER_ROOT}/tools/os/process-1c.sh"

# WSL-баш + виндовые пути/localhost — тихие падения («No such file», пустой
# ответ по сети): WSL и MSYS/Windows различаются путями и loopback.
# Детект inline с семантикой kit_is_wsl (harness/scripts/_link-common.sh) —
# engine standalone, _link-common не sourced. Docker-на-WSL — не WSL-сессия.
_is_wsl_session() {
    [[ -f /.dockerenv ]] && return 1
    [[ -n "${WSL_DISTRO_NAME:-}${WSL_INTEROP:-}" ]] && return 0
    [[ -r /proc/version ]] && grep -qi microsoft /proc/version 2>/dev/null && return 0
    return 1
}

preflight_wsl_mismatch() {
    _is_wsl_session || return 0
    local haystack="$* ${IB_CONNECTION:-} ${DESIGNER_PATH:-} ${IBCMD_PATH:-}"
    haystack="$haystack ${IBSRV_PATH:-} ${CONFIG_PATH:-} ${EXTENSIONS_PATH:-}"
    haystack="$haystack ${VENDOR_CONFIG_PATH:-} ${GIT_PATH:-}"
    if [[ " $haystack" =~ [\ \"\'=][A-Za-z]:[/\\] ]]; then
        log "ERROR" "Похоже, вы в WSL-баше (bash = C:/Windows/system32/bash — WSL-лаунчер)."
        log "ERROR" "Зовите MSYS-баш: /usr/bin/bash $0 $*"
        log "ERROR" "WSL и MSYS различаются путями и localhost."
        exit 25
    fi
    # localhost/127.0.0.1 в WSL — не тот loopback, что у Windows-хоста.
    # WSL2-mirrored/portproxy — легальные кейсы, поэтому WARN, не отказ.
    if [[ "$haystack" =~ (localhost|127\.0\.0\.1) ]]; then
        log "WARN" "WSL-сессия + localhost/127.0.0.1 в настройках: loopback WSL != Windows."
        log "WARN" "Если ответ пустой или ECONNREFUSED: /usr/bin/bash $0 $*"
    fi
    return 0
}
preflight_wsl_mismatch "$@"

run_1c_command() {
    if [[ "${PROJECT_OS}" == "linux" ]]; then
        local cmd="$1"
        # SSH-сессии не наследуют Docker ENV → при POSIX locale конфигуратор
        # не находит XML-файлы с кириллическими путями (fopen falls back to ASCII).
        # BSL загружается через lookup по имени объекта — ему locale не важен.
        export LANG="${LANG:-ru_RU.UTF-8}"
        export LC_ALL="${LC_ALL:-ru_RU.UTF-8}"
        if [[ "${USE_XVFB:-}" != "false" ]] && command -v xvfb-run >/dev/null 2>&1; then
            xvfb-run -a bash -c "$cmd"
        else
            eval "$cmd"
        fi
    else
        MSYS_NO_PATHCONV=1 MSYS2_ARG_CONV_EXCL="*" eval "$@"
    fi
}

# ==============================================================================
# Движок ibcmd (альтернатива конфигуратору 1cv8.exe CONFIG)
# ==============================================================================
# ibcmd работает с ИБ напрямую (без конфигуратора). Соответствия:
#   /LoadConfigFromFiles -partial -listFile  → infobase config import files --base-dir --partial <файлы>
#   /LoadConfigFromFiles -listFile           → infobase config import files --base-dir <файлы>
#                                             (changeset: единственный режим, где грузится
#                                             Configuration.xml; в --partial он отвергается)
#   /LoadConfigFromFiles -Extension          → infobase config import --extension <дир>
#   /UpdateDBCfg                             → infobase config apply [--extension] --force
# Подключение к файловой ИБ: --db-path (из /F"..."); серверной — IBCMD_DBMS/IBCMD_DB_*.

# Путь к ibcmd.exe по умолчанию — рядом с DESIGNER_PATH (bin платформы)
resolve_ibcmd_default() {
    local dir
    dir=$(dirname "$(win_to_unix_path "$DESIGNER_PATH")")
    if [[ "${PROJECT_OS}" == "linux" ]]; then
        echo "$dir/ibcmd"
    else
        echo "$dir/ibcmd.exe"
    fi
}

# PID процесса автономного сервера (ibsrv): из IBSRV_PID_FILE,
# дефолт .tmp/ibsrv/ibsrv.pid (пишет скилл db-server).
ibcmd_remote_pid() {
    local pid_file="${IBSRV_PID_FILE:-.tmp/ibsrv/ibsrv.pid}"
    local pid root="${repo_path:-}"
    # Функция вызывается до вычисления repo_path — считаем корень сами.
    if [[ -z "$root" ]]; then
        root=$(git rev-parse --show-toplevel 2>/dev/null) || root=$(pwd)
    fi
    # Относительный путь — от корня потребителя, не от CWD вызова.
    if [[ "$pid_file" != /* && ! "$pid_file" =~ ^[A-Za-z]: ]]; then
        pid_file="$root/$pid_file"
    fi
    [[ -f "$pid_file" ]] || return 1
    pid=$(tr -d '[:space:]' < "$pid_file")
    [[ "$pid" =~ ^[0-9]+$ ]] || return 1
    printf '%s' "$pid"
}

# Аргументы подключения к ИБ для ibcmd (--db-path для файловой, --dbms/... для серверной)
build_ibcmd_db_args() {
    IBCMD_DB_ARGS=""
    local conn="$IB_CONNECTION" p
    # Автономный сервер (ibsrv): работа через шлюз администрирования `--pid`.
    # Файловую ИБ держит сервер — монопольный доступ не нужен, /UpdateDBCfg
    # конфигуратором через /S на автономном сервере рвёт сеанс.
    if [[ -n "${IBSRV_PID_FILE:-}" ]]; then
        if ! p=$(ibcmd_remote_pid); then
            log "ERROR" "ibcmd (автономный сервер): нет PID в IBSRV_PID_FILE=${IBSRV_PID_FILE}"
            log "ERROR" "Поднимите узел: python .agents/skills/db-server/scripts/db-server.py -Action start"
            return 1
        fi
        IBCMD_DB_ARGS="--pid=$p"
        log "INFO" "ibcmd: автономный сервер, шлюз администрирования --pid=$p"
        return 0
    fi
    if [[ "$conn" =~ ^[[:space:]]*/[Ff] ]]; then
        p=$(echo "$conn" | sed -E 's|^[[:space:]]*/[Ff][[:space:]]*||' | tr -d '"')
        if [[ "${PROJECT_OS}" == "linux" ]]; then
            p=$(win_to_unix_path "$p")
        else
            p=$(unix_to_win_path "$(win_to_unix_path "$p")")
        fi
        IBCMD_DB_ARGS="--db-path=\"$p\""
    elif [[ "$conn" =~ ^[[:space:]]*/[Ss] ]]; then
        if [[ -z "${IBCMD_DBMS:-}" || -z "${IBCMD_DB_SERVER:-}" || -z "${IBCMD_DB_NAME:-}" ]]; then
            log "ERROR" "Движок ibcmd с серверной ИБ ($conn) требует IBCMD_DBMS, IBCMD_DB_SERVER, IBCMD_DB_NAME в .env"
            return 1
        fi
        IBCMD_DB_ARGS="--dbms=$IBCMD_DBMS --db-server=\"$IBCMD_DB_SERVER\" --db-name=\"$IBCMD_DB_NAME\""
        [[ -n "${IBCMD_DB_USER:-}" ]] && IBCMD_DB_ARGS+=" --db-user=\"$IBCMD_DB_USER\""
        [[ -n "${IBCMD_DB_PWD:-}" ]] && IBCMD_DB_ARGS+=" --db-pwd=\"$IBCMD_DB_PWD\""
    else
        log "ERROR" "Не удалось разобрать IB_CONNECTION для ibcmd: $conn"
        return 1
    fi
    return 0
}

# ── Каталог данных сервера ibcmd (--data) ──────────────────────────────────────
# У ibcmd каталог данных сервера один на учётку Windows (`%LOCALAPPDATA%\1C\1cv8\
# standalone-server`) и защищён файлом `lock.pid`: два параллельных ibcmd — даже на
# РАЗНЫХ базах и из разных воркспейсов — не работают одновременно. Второй падает
# «Ошибка блокировки каталога данных сервера. Рабочий каталог заблокирован
# процессом: <pid>» (код 127) и НЕ ждёт. Поэтому по умолчанию у каждого воркспейса
# свой каталог: `<корень>/.tmp/ibcmd-data` (IBCMD_DATA переопределяет путь).
# `IBCMD_DATA=shared` — вернуть общий каталог платформы (осознанное «сериализуем
# загрузки всего хоста»). Каталог обязан быть один и тот же у import и apply,
# иначе импорт не переносится в базу; и не должен лежать внутри каталога базы.
ibcmd_data_args() {
    local data="${IBCMD_DATA:-}" root="${repo_path:-}" abs
    [[ -z "$root" ]] && { root=$(git rev-parse --show-toplevel 2>/dev/null) || root=$(pwd); }
    case "$data" in
        shared|off|default|platform)
            log "WARN" "ibcmd: IBCMD_DATA=$data — общий каталог данных учётки (межпроектный мьютекс)."
            log "WARN" "Параллельный ibcmd из другого воркспейса упадёт: «Ошибка блокировки каталога данных сервера»."
            return 0
            ;;
        "") data="$root/.tmp/ibcmd-data" ;;
    esac
    # Относительный путь — от корня воркспейса, не от CWD вызова.
    if [[ "$data" != /* && ! "$data" =~ ^[A-Za-z]:[\\/] ]]; then
        data="$root/$data"
    fi
    if ! mkdir -p "$data" 2>/dev/null; then
        log "ERROR" "ibcmd: не удалось создать каталог данных сервера: $data"
        log "ERROR" "Задайте IBCMD_DATA в .env (абсолютный путь вне каталога базы)."
        return 1
    fi
    if [[ "${PROJECT_OS}" == "linux" ]]; then
        abs="$data"
    else
        abs=$(unix_to_win_path "$data")
    fi
    # --data принимается и в режиме --pid (проверено на 8.5.1.1302): изоляция нужна всем режимам.
    IBCMD_DATA_ARGS="--data=\"$abs\""
    IBCMD_DB_ARGS+=" $IBCMD_DATA_ARGS"
    log "INFO" "ibcmd: каталог данных сервера --data=\"$abs\""
    return 0
}

# ── Файловая ИБ vs автономный сервер (ibsrv) ──────────────────────────────────
# Файловая база эксклюзивна: пока её держит ibsrv (или зависший ibcmd --db-path),
# вход по /F падает с «Ошибка разделения доступа к базе данных …1Cv8.1CD».
# Поэтому перед запуском конфигуратора/клиента на файловой ИБ (-H, -C,
# --reopen-designer) и перед движком designer на /F держателей глушим.

_ibsrv_pid_file_abs() {
    local f="${IBSRV_PID_FILE:-.tmp/ibsrv/ibsrv.pid}" root="${repo_path:-}"
    [[ -z "$root" ]] && { root=$(git rev-parse --show-toplevel 2>/dev/null) || root=$(pwd); }
    [[ "$f" != /* && ! "$f" =~ ^[A-Za-z]: ]] && f="$root/$f"
    printf '%s\n' "$f"
}

# hold-файл watchdog'а: db-server.py пишет его в <корень>/.tmp/ibsrv/.hold.
_ibsrv_hold_file_abs() {
    local root="${repo_path:-}"
    [[ -z "$root" ]] && { root=$(git rev-parse --show-toplevel 2>/dev/null) || root=$(pwd); }
    printf '%s\n' "$root/.tmp/ibsrv/.hold"
}

# pid живого узла ibsrv: pid-файл + проверка имени процесса (защита от reuse PID).
ibsrv_running_pid() {
    local pid
    pid=$(ibcmd_remote_pid) || return 1
    if [[ "${PROJECT_OS}" == "linux" ]]; then
        kill -0 "$pid" 2>/dev/null || return 1
        ps -p "$pid" -o comm= 2>/dev/null | grep -qi ibsrv || return 1
    else
        MSYS_NO_PATHCONV=1 MSYS_ARG_CONV_EXCL="*" tasklist /FI "PID eq $pid" /NH /FO CSV 2>/dev/null \
            | grep -qi '"ibsrv' || return 1
    fi
    printf '%s\n' "$pid"
}

# ASCII-lower + слэши: та же нормализация, что _ib_norm_path в tools/os/process-1c.sh
_load_norm_db_path() {
    printf '%s' "$1" | tr '\\' '/' | sed 's|/*$||' | LC_ALL=C tr '[:upper:]' '[:lower:]'
}

# Остановка узла ibsrv: канон — db-server.py -Action stop (taskkill + снятие
# pid-файла); фолбэк — kill по pid. Протухший pid-файл снимаем всегда —
# иначе следующий прогон считает узел живым (ibcmd --pid → код 127).
# Жив ли процесс ibsrv с этим pid (по процессу, а не по pid-файлу).
_pid_is_ibsrv() {
    local pid="$1"
    [[ -n "$pid" ]] || return 1
    if [[ "${PROJECT_OS}" == "linux" ]]; then
        kill -0 "$pid" 2>/dev/null || return 1
        ps -p "$pid" -o comm= 2>/dev/null | grep -qi ibsrv || return 1
    else
        MSYS_NO_PATHCONV=1 MSYS_ARG_CONV_EXCL="*" tasklist /FI "PID eq $pid" /NH /FO CSV 2>/dev/null \
            | grep -qi '"ibsrv' || return 1
    fi
    return 0
}

# Диагностика «узел не погасился». Молчаливое продолжение здесь дороже: дальше
# конфигуратор по /F падает с «Ошибка блокировки информационной базы для
# конфигурирования», и человек ищет причину в базе вместо прав/сессии.
_ibsrv_stop_failed_block() {
    local pid="$1" rc="$2" pid_file stop_file
    pid_file=$(_ibsrv_pid_file_abs)
    stop_file=".tmp/ibsrv/.stop"
    log "ERROR" "──────────────────────────────────────────────────────────────"
    log "ERROR" "НЕ УДАЛОСЬ остановить узел ibsrv (pid $pid) — база осталась занятой."
    log "ERROR" "Следующий шаг (конфигуратор по /F) не выполняется: он упал бы с «Ошибка"
    log "ERROR" "блокировки информационной базы для конфигурирования» и это выглядело бы"
    log "ERROR" "как проблема базы. Скрипт завершается с кодом 32."
    log "ERROR" "Код db-server.py -Action stop: ${rc:-неизвестен}."
    log "ERROR" ""
    log "ERROR" "Причина: узел запущен из более привилегированной сессии (bb-агент или"
    log "ERROR" "задача \\ibsrv\\ibsrv-nodes-start с RunLevel Highest). Из обычного шелла taskkill"
    log "ERROR" "получает «Отказано в доступе»: процесс жив, файловая ИБ заблокирована."
    log "ERROR" ""
    log "ERROR" "Как освободить базу (любой вариант):"
    log "ERROR" "  1) без прав администратора — попросить задачу погасить узел:"
    log "ERROR" "       test -f $stop_file || : > $stop_file"
    log "ERROR" "       MSYS_NO_PATHCONV=1 schtasks /Run /TN '\\ibsrv\\ibsrv-nodes-start'"
    log "ERROR" "     задача остановит узел по .stop и поставит .hold; затем повторите загрузку;"
    log "ERROR" "  2) из шелла «от имени администратора»:  taskkill /PID $pid /F"
    log "ERROR" "  3) штатно: python .agents/skills/db-server/scripts/db-server.py -Action status|stop|start"
    log "ERROR" ""
    log "ERROR" "Метаданные базы в порядке — это не «битая база», а права на завершение процесса."
    log "ERROR" "pid-файл оставлен намеренно ($pid_file): по нему видно живой узел."
    log "ERROR" "──────────────────────────────────────────────────────────────"
}

stop_ibsrv_node() {
    local pid="$1" sk="" c rc=0 i
    for c in .agents/skills/db-server/scripts/db-server.py; do
        [[ -f "$c" ]] && { sk="$c"; break; }
    done
    if [[ -n "$sk" ]]; then
        # --offline (kind=offline, ttl 45 мин или IBSRV_HOLD_TTL) — намеренно, а не
        # голый stop: hold защищает оффлайн-цикл от чужого `-Action start`, и его же
        # снимает сам движок в конце прогона (release_ibsrv_hold). Голый stop ставил
        # kind=pause с ttl 4 ч, и документированный возврат узла `-Action start` из
        # другого треда/шела получал rc=4 — база лежала до истечения ttl (2026-11-12).
        local -a _stop_args=(-Action stop --offline)
        [[ -n "${IBSRV_HOLD_TTL:-}" ]] && _stop_args+=(--ttl "$IBSRV_HOLD_TTL")
        MSYS_NO_PATHCONV=1 MSYS_ARG_CONV_EXCL="*" run_python "$sk" "${_stop_args[@]}"
        rc=$?
        if [[ -f "$(_ibsrv_hold_file_abs)" ]]; then
            _IBSRV_HOLD_PLACED=true
        fi
    elif declare -F _kill_pids >/dev/null 2>&1; then
        _kill_pids "Узел ibsrv" "$pid"
        rc=$?
    else
        log "WARN" "Не смог остановить узел ibsrv (нет db-server.py и _kill_pids)"
        rc=1
    fi
    # Проверяем по факту: db-server.py мог отчитаться успехом, а процесс жив
    # (taskkill из непривилегированного шелла — «Отказано в доступе»).
    # pid-файл снимаем только тогда, когда процесса действительно нет.
    for i in 1 2 3 4 5 6 7 8 9 10; do
        if ! _pid_is_ibsrv "$pid"; then
            rm -f "$(_ibsrv_pid_file_abs)" 2>/dev/null || true
            log "INFO" "Узел ibsrv (pid $pid) остановлен (проверено: процесса нет)"
            return 0
        fi
        sleep 1
    done
    _ibsrv_stop_failed_block "$pid" "$rc"
    return 1
}

# Hold, поставленный движком на оффлайн-цикл, снимаем сами в конце прогона:
# иначе документированный возврат узла `-Action start` из другого треда/шела
# упирается в свой же hold (rc=4) до истечения ttl. Чужой hold снять нельзя:
# db-server сверяет owner_thread (rc=4), а движок работает под тем же BB_THREAD_ID.
_IBSRV_HOLD_PLACED=false
# База осталась за запущенным движком конфигуратором/клиентом — hold не снимаем.
_IBSRV_HOLD_KEEP=false
release_ibsrv_hold() {
    [[ "${_IBSRV_HOLD_PLACED:-false}" == "true" ]] || return 0
    _IBSRV_HOLD_PLACED=false
    if [[ "${_IBSRV_HOLD_KEEP:-false}" == "true" ]]; then
        log "INFO" "hold узла ibsrv оставлен: база за запущенным конфигуратором/клиентом ($(_ibsrv_hold_file_abs))"
        log "INFO" "  снять после работы: python .agents/skills/db-server/scripts/db-server.py -Action hold-release"
        return 0
    fi
    local sk="" c
    for c in .agents/skills/db-server/scripts/db-server.py; do
        [[ -f "$c" ]] && { sk="$c"; break; }
    done
    if [[ -z "$sk" ]]; then
        log "WARN" "hold узла ibsrv не снят: нет db-server.py (см. $(_ibsrv_hold_file_abs))"
        return 0
    fi
    if MSYS_NO_PATHCONV=1 MSYS_ARG_CONV_EXCL="*" run_python "$sk" -Action hold-release; then
        log "INFO" "hold узла ibsrv снят: оффлайн-цикл загрузки завершён — узел можно поднимать (-Action start)"
    else
        log "WARN" "hold узла ibsrv снять не удалось (см. выше): база поднимется после ttl или -Action start --force"
    fi
}

# Зависшие ibcmd с этой базой в командной строке (--db-path держит файловую ИБ
# монопольно). Читающие подкоманды не исключаем — они тоже держат базу,
# а их прогон короткий; зависший ibcmd без признаков базы не трогаем.
kill_ibcmd_on_db_path() {
    local db_path="$1" tok pids=""
    tok=$(basename "$db_path")
    [[ -n "$tok" ]] || return 0
    case "${PROJECT_OS}" in
        linux)
            command -v pgrep >/dev/null 2>&1 || return 0
            pids=$(pgrep -af "ibcmd" 2>/dev/null | grep -F -- "$tok" | awk '{print $1}' || true)
            ;;
        windows)
            command -v powershell.exe >/dev/null 2>&1 || return 0
            declare -F _ib_win_path >/dev/null 2>&1 || return 0
            local tf tf_win ps_cmd
            tf=$(mktemp) || return 0
            printf '%s\n' "$tok" > "$tf"
            tf_win=$(_ib_win_path "$tf")
            ps_cmd="[Console]::OutputEncoding = [System.Text.Encoding]::UTF8; \$tok = Get-Content -LiteralPath '$tf_win' -Encoding UTF8 | Select-Object -First 1; if ([string]::IsNullOrWhiteSpace(\$tok)) { return }; Get-CimInstance Win32_Process | Where-Object { \$_.Name -eq 'ibcmd.exe' -and \$_.CommandLine -and \$_.CommandLine -like ('*' + \$tok + '*') } | Select-Object -ExpandProperty ProcessId"
            pids=$(MSYS_NO_PATHCONV=1 MSYS_ARG_CONV_EXCL="*" powershell.exe -NoProfile -Command "$ps_cmd" 2>/dev/null | tr -d '\r' | tr '\n' ' ' || true)
            rm -f "$tf"
            ;;
        *)
            return 0
            ;;
    esac
    pids=$(echo "$pids" | tr -s ' \n' ' ' | sed 's/^[[:space:]]*//; s/[[:space:]]*$//')
    [[ -z "${pids// /}" ]] && return 0
    log "WARN" "Завершаю зависший ibcmd на этой ИБ (PID ${pids}): --db-path держит файловую базу монопольно"
    declare -F _kill_pids >/dev/null 2>&1 && _kill_pids "ibcmd" $pids
}

# Освобождение файловой ИБ перед запуском 1cv8 по /F: узел ibsrv + зависшие ibcmd.
# Узел, обслуживающий ДРУГУЮ базу (IBSRV_DB_PATH задан и не совпадает), не трогаем.
free_file_base() {
    local db_path="$1" pid
    if pid=$(ibsrv_running_pid); then
        if [[ -n "${IBSRV_DB_PATH:-}" ]] \
            && [[ "$(_load_norm_db_path "$(win_to_unix_path "$IBSRV_DB_PATH")")" \
                  != "$(_load_norm_db_path "$(win_to_unix_path "$db_path")")" ]]; then
            log "WARN" "Узел ibsrv (pid $pid) обслуживает другую базу ($IBSRV_DB_PATH) — не останавливаю"
        else
            log "WARN" "Останавливаю узел ibsrv (pid $pid): файловая ИБ эксклюзивна, иначе запуск по /F упадёт с «Ошибка разделения доступа»"
            if ! stop_ibsrv_node "$pid"; then
                return 1
            fi
            log "WARN" "MCP/веб на узле недоступны, пока он остановлен. Вернуть после работы:"
            log "WARN" "  MSYS_NO_PATHCONV=1 python .agents/skills/db-server/scripts/db-server.py -Action start"
            log "WARN" "  (hold движка снимается сам в конце прогона; если конфигуратор/клиент запущен —"
            log "WARN" "   после работы: -Action hold-release, иначе start из другого треда даст rc=4)"
        fi
    else
        rm -f "$(_ibsrv_pid_file_abs)" 2>/dev/null || true
    fi
    kill_ibcmd_on_db_path "$db_path"
    return 0
}

# Строка подключения для запуска конфигуратора/клиента после загрузки (-H/-C).
# /F — как есть. /S на локальный узел ibsrv + designer → /F"<IBSRV_DB_PATH>":
# конфигуратору нужен файловый вход, живой узел держит его монопольно.
# Клиент (-C) по /S не конвертируем — тонкий клиент через узел работает.
# Результат — LAUNCH_CONNECTION; файловая база при необходимости освобождается.
prepare_launch_connection() {
    local kind="$1" conn="$IB_CONNECTION" db_path=""
    LAUNCH_CONNECTION="$conn"
    if [[ "$conn" =~ ^[[:space:]]*/[Ff] ]]; then
        db_path=$(printf '%s' "$conn" | sed -E 's|^[[:space:]]*/[Ff][[:space:]]*||' | tr -d '"')
    elif [[ "$kind" == "designer" && "$conn" =~ ^[[:space:]]*/[Ss] \
            && -n "${IBSRV_DB_PATH:-}" && -n "${IBSRV_NAME:-}" \
            && "$conn" == *"$IBSRV_NAME"* ]]; then
        db_path="$IBSRV_DB_PATH"
        LAUNCH_CONNECTION="/F\"$(unix_to_win_path "$(win_to_unix_path "$db_path")")\""
        log "INFO" "Конфигуратор — на файловой ИБ: $LAUNCH_CONNECTION"
    fi
    [[ -n "$db_path" ]] || return 0
    free_file_base "$db_path"
    local _rc=$?
    # Конфигуратор/клиент запускается прямо сейчас — база остаётся за ним,
    # hold движка не снимаем (иначе watchdog поднимет ibsrv посреди сеанса).
    if [[ "${_IBSRV_HOLD_PLACED:-false}" == "true" ]]; then
        _IBSRV_HOLD_KEEP=true
    fi
    return $_rc
}

# Аутентификация пользователя ИБ для ibcmd (-u/-P), источники как у ib_config_auth_suffix
build_ibcmd_auth() {
    local u p
    u="${IB_USER:-${IBSRV_USER:-${WEB_TEST_USER:-}}}"
    p="${IB_PASSWORD:-${IBSRV_PASSWORD:-${WEB_TEST_PASSWORD:-}}}"
    IBCMD_AUTH=""
    if [[ -n "$u" ]]; then
        IBCMD_AUTH="-u \"$u\""
        [[ -n "$p" ]] && IBCMD_AUTH+=" -P \"$p\""
    fi
}

# Запуск ibcmd с перенаправлением вывода в LOAD_LOG_FILE (у ibcmd нет /Out)
ibcmd_run() {
    local label="$1"; shift
    local cmd="\"$IBCMD_CMD\" $* > \"$LOAD_LOG_FILE\" 2>&1"
    log "INFO" "Выполнение команды (ibcmd, $label): $cmd"
    : > "$LOAD_LOG_FILE"
    run_1c_command "$cmd"
    local _rc=$?
    ibcmd_check_log_errors "$_rc" "$label"
    return $?
}

# true, если в списке conf есть Configuration.xml и partial не форсирован:
# тогда загрузка идёт changeset-режимом (files/-listFile БЕЗ --partial).
# В true-partial ibcmd мапит каждый файл списка на объект метаданных и
# отвергает корневой файл («URL ... не может быть преобразован в полное имя
# объекта метаданных»). Без --partial корневой файл грузится: применяются его
# свойства, добавление объектов (ChildObjects + файлы объектов в списке) и
# УДАЛЕНИЕ (объекты, отсутствующие в ChildObjects, удаляются из ИБ — список
# зеркалит состав конфигурации). Цена — проверка всей конфигурации при загрузке
# (минуты на больших; битые типовые формы ловятся только LOAD_HIDE_FILES —
# --no-check их НЕ глушит, это не post-check а load-time валидация).
conf_changeset_mode() {
    [[ "$FORCE_PARTIAL" == "true" ]] && return 1
    grep -qx 'Configuration.xml' temp_changed_files.txt 2>/dev/null
}

# Частичный импорт conf: список файлов подаётся ibcmd через stdin
# (документированный способ: type fileList.lst | ibcmd infobase config import files --base-dir ...).
# Пути в списке — ОТНОСИТЕЛЬНЫЕ --base-dir (полные пути платформа ищет в корне загрузки).
# Без лимита длины командной строки.
ibcmd_import_conf() {
    local base_dir_cmd="$1"
    local base_dir_unix="$2"   # unix-путь base-dir (для проверки существования файлов)
    local no_check="" listfile rel full
    [[ "$IBCMD_NO_CHECK" == "true" ]] && no_check="--no-check"

    local partial_sw="--partial"
    conf_changeset_mode && partial_sw=""

    # Кварк ibcmd: одиночный stdin-элемент Configuration.xml отвергается тем же
    # «не может быть преобразован» даже без --partial; argv-форма и список
    # из ≥2 файлов работают. Поэтому один файл всегда идёт через argv.
    local entries
    entries=$(grep -c . temp_changed_files.txt 2>/dev/null || echo 0)
    if [[ "$entries" -eq 1 ]]; then
        local single
        single=$(head -1 temp_changed_files.txt)
        local cmd="\"$IBCMD_CMD\" infobase config import files $IBCMD_DB_ARGS $IBCMD_AUTH $no_check --base-dir=\"$base_dir_cmd\" $partial_sw \"$single\" > \"$LOAD_LOG_FILE\" 2>&1"
        log "INFO" "Выполнение команды (ibcmd, импорт conf, один файл через argv): $cmd"
        : > "$LOAD_LOG_FILE"
        run_1c_command "$cmd"
        local _rc=$?
        ibcmd_check_log_errors "$_rc" "импорт conf (один файл)"
        return $?
    fi

    # Уникальный на прогон список: общий .tmp/ibcmd-filelist.lst перетирался
    # параллельными загрузчиками — ibcmd получал чужую дельту и откатывал импорт.
    listfile="$repo_path/.tmp/ibcmd-filelist.${LOAD_TS_START:-0}.$$.lst"
    _IBCMD_LISTFILE="$listfile"
    # ibcmd читает список путей из stdin как Windows ANSI (CP1251), не UTF-8 —
    # кириллицу в путях конвертируем UTF-8 → CP1251 (см. docs/ai/load-config-to-dev.md)
    local listfile_src="${listfile}.utf8"
    : > "$listfile_src"
    while IFS= read -r rel || [[ -n "$rel" ]]; do
        [[ -z "$rel" ]] && continue
        printf '%s\n' "$rel" >> "$listfile_src"
    done < temp_changed_files.txt
    if [[ "${PROJECT_OS}" == "linux" ]]; then
        mv "$listfile_src" "$listfile"
    else
        if ! iconv -f UTF-8 -t CP1251 "$listfile_src" > "$listfile" 2>/dev/null; then
            log "ERROR" "ibcmd: не удалось преобразовать список файлов в CP1251: $listfile_src"
            rm -f -- "$listfile" "$listfile_src"
            _IBCMD_LISTFILE=""
            return 1
        fi
        rm -f -- "$listfile_src"
    fi

    local listfile_cmd
    if [[ "${PROJECT_OS}" == "linux" ]]; then
        listfile_cmd="$listfile"
    else
        listfile_cmd=$(unix_to_win_path "$listfile")
    fi

    # Редирект stdin вместо `cat ... | ibcmd`: с pipefail=off код cat терялся,
    # а без pipefail отказ cat мог выглядеть как пустой список.
    local cmd="\"$IBCMD_CMD\" infobase config import files $IBCMD_DB_ARGS $IBCMD_AUTH $no_check --base-dir=\"$base_dir_cmd\" $partial_sw < \"$listfile_cmd\" > \"$LOAD_LOG_FILE\" 2>&1"
    log "INFO" "Выполнение команды (ibcmd, импорт conf по списку через stdin): $cmd"
    : > "$LOAD_LOG_FILE"
    run_1c_command "$cmd"
    local _rc=$?
    rm -f -- "$listfile" "$listfile_src"
    _IBCMD_LISTFILE=""
    ibcmd_check_log_errors "$_rc" "импорт conf"
    return $?
}

# /N и опционально /P для пакетного CONFIG в Linux-среде.
ib_config_auth_suffix() {
    local u p
    u="${IB_USER:-${IBSRV_USER:-${WEB_TEST_USER:-}}}"
    p="${IB_PASSWORD:-${IBSRV_PASSWORD:-${WEB_TEST_PASSWORD:-}}}"
    IB_CONFIG_AUTH=""
    if [[ -n "$u" ]]; then
        IB_CONFIG_AUTH="/N${u}"
        [[ -n "$p" ]] && IB_CONFIG_AUTH+=" /P${p}"
    fi
}

# Linux: /F без литеральных кавычек в argv.
normalize_ib_connection_linux() {
    if [[ "${PROJECT_OS}" != "linux" ]]; then
        return 0
    fi
    IB_CONNECTION="${IB_CONNECTION//\"/}"
    IB_CONNECTION="${IB_CONNECTION//\\}"
}

# Функция для проверки наличия команды
check_command() {
    local cmd="$1"
    if ! command -v "$cmd" >/dev/null 2>&1; then
        log "ERROR" "Команда '$cmd' не найдена. Установите $cmd и добавьте в PATH"
        exit 1
    fi
}

# Читает лог 1С (`/Out`) и печатает текст в UTF-8.
# designer пишет UTF-16 LE|BE с BOM (или UTF-8); ibcmd при перенаправлении — CP866/CP1251.
read_1c_log_text() {
    local log_file="$1" head_hex has_nul
    [[ -f "$log_file" && -s "$log_file" ]] || return 0
    head_hex=$(head -c 3 "$log_file" 2>/dev/null | od -An -tx1 | tr -d ' \n')
    case "$head_hex" in
        fffe*) iconv -f UTF-16LE -t UTF-8 "$log_file" 2>/dev/null; return 0 ;;
        feff*) iconv -f UTF-16BE -t UTF-8 "$log_file" 2>/dev/null; return 0 ;;
        efbbbf) tail -c +4 "$log_file"; return 0 ;;
    esac
    # BOM-less UTF-16 (реже): NUL-байты в начале файла
    has_nul=$(head -c 4096 "$log_file" 2>/dev/null | tr -cd '\000' | wc -c | tr -d ' ')
    if [[ "${has_nul:-0}" -gt 0 ]]; then
        iconv -f UTF-16LE -t UTF-8 "$log_file" 2>/dev/null \
            || iconv -f UTF-16BE -t UTF-8 "$log_file" 2>/dev/null
        return 0
    fi
    if iconv -f UTF-8 -t UTF-8 "$log_file" >/dev/null 2>&1; then
        cat "$log_file"
    elif iconv -f CP1251 -t UTF-8 "$log_file" >/dev/null 2>&1; then
        iconv -f CP1251 -t UTF-8 "$log_file"
    elif iconv -f CP866 -t UTF-8 "$log_file" >/dev/null 2>&1; then
        iconv -f CP866 -t UTF-8 "$log_file"
    else
        cat "$log_file"
    fi
}

# ibcmd может вернуть код 0 даже при проваленном импорте/apply: ошибки видны
# только в логе (`[ERROR] ...`, «... завершен с ошибкой»). Считать такой прогон
# успешным нельзя — иначе скрипт пишет ложный «УСПЕХ» и кэш хешей, а ИБ остаётся
# на старой конфигурации.
# Возвращает код исходной команды, а при rc=0 и ошибках в логе — 1.
ibcmd_check_log_errors() {
    local rc="$1" label="${2:-ibcmd}" log_file="${3:-$LOAD_LOG_FILE}"
    local warn_no_success="${4:-true}"
    local text err_lines err_count
    [[ $rc -ne 0 ]] && return $rc
    [[ -f "$log_file" && -s "$log_file" ]] || return 0
    text=$(read_1c_log_text "$log_file" 2>/dev/null || true)
    err_lines=$(printf '%s\n' "$text" \
        | grep -iE '\[ERROR[[:space:]]*\]|\[FATAL[[:space:]]*\]|заверш[её]н[оаы]?[[:space:]]+с[[:space:]]+ошибкой|завершил[а-я]*[[:space:]]+с[[:space:]]+ошибкой|completed with errors?|finished with errors?' \
        | head -10 || true)
    if [[ -n "$err_lines" ]]; then
        err_count=$(printf '%s\n' "$err_lines" | grep -c . || true)
        log "ERROR" "$label: код возврата 0, но в логе есть ошибки ($err_count) — прогон НЕУСПЕШЕН"
        while IFS= read -r err_line; do
            [[ -n "$err_line" ]] && log "ERROR" "  $err_line"
        done <<< "$err_lines"
        return 1
    fi
    # Нет ни ошибок, ни подтверждения успеха (лог пуст/оборван/незнакомый формат):
    # не валим вслепую (другие версии/локали платформы), но громко предупреждаем.
    if [[ "$warn_no_success" == "true" ]] && ! printf '%s\n' "$text" \
        | grep -qE 'успешно заверш[её]н|не требуется|successfully completed|not required'; then
        log "WARN" "$label: код возврата 0, но в логе нет подтверждения успеха — проверьте $log_file"
    fi
    return 0
}

# Причина конфликта сеансов, найденная `log_has_http_clients`:
#   http — ИБ публикует ещё одна служба Apache (клиенты работают по HTTP);
#   lock — базу держат активные сеансы / исключительная блокировка (force может не
#          помочь и рвёт пользователей);
#   пусто — признаков не найдено.
LOG_CONFLICT_KIND=""

# true, если лог UpdateDB содержит признак конфликта сеансов:
# HTTP-клиенты (вторая публикация ИБ) ИЛИ исключительная блокировка / активные сеансы.
# Пробуем все кодировки: UTF-16LE-декодирование произвольных байт «успешно»,
# но осмысленную фразу даст только верная кодировка.
log_has_http_clients() {
    local log_file="$1" enc text
    LOG_CONFLICT_KIND=""
    [[ -f "$log_file" && -s "$log_file" ]] || return 1
    for enc in UTF-8 UTF-16LE UTF-16BE CP1251 CP866; do
        text=$(iconv -f "$enc" -t UTF-8 "$log_file" 2>/dev/null | tr -d '\000') || continue
        [[ -n "$text" ]] || continue
        if grep -qiE 'работающие по HTTP|по HTTP|HTTP[ -]?клиент|HTTP clients' <<< "$text"; then
            LOG_CONFLICT_KIND="http"
            return 0
        fi
        if grep -qiE 'исключительн[а-я]* блокировк|активн[а-я]* сеанс|exclusive lock|active sessions' <<< "$text"; then
            LOG_CONFLICT_KIND="lock"
            return 0
        fi
    done
    return 1
}

# Вывод содержимого лога 1С (`/Out`) после ошибки.
dump_load_log() {
    local log_file="$1"

    if [[ ! -f "$log_file" ]]; then
        log "WARN" "Файл лога 1С не найден: $log_file"
        return 0
    fi

    if [[ ! -s "$log_file" ]]; then
        log "WARN" "Файл лога 1С пуст: $log_file"
        return 0
    fi

    local log_text
    log_text=$(read_1c_log_text "$log_file")

    if [[ -z "$log_text" ]]; then
        log "WARN" "Лог 1С не удалось прочитать: $log_file"
        return 0
    fi

    log "ERROR" "Содержимое лога 1С ($log_file):"
    echo "$log_text" | while IFS= read -r log_line; do
        # Пропускаем пустые строки в выводе
        [[ -z "${log_line//[[:space:]]/}" ]] && continue
        log "ERROR" "  $log_line"
    done
}

# Анализ лога 1С после неудачной partial-загрузки: классифицирует ошибки,
# отличает блокирующие (ИБ отстаёт от диска / нет метаданных владельца) от шума
# (предупреждения по справке типовой УНФ) и выдаёт диагноз с рекомендациями.
# ponytail: эвристика по строкам лога 1С; потолок — не различает «объект новый»
# vs «структура изменилась», для обоих даёт одинаковый совет. Апгрейд —
# сверка списка с метаданными в ИБ через MCP dev_dt.
diagnose_load_failure() {
    local log_file="$1"
    [[ -f "$log_file" && -s "$log_file" ]] || return 0

    local log_text=""
    if iconv -f UTF-8 -t UTF-8 "$log_file" >/dev/null 2>&1; then
        log_text=$(sed '1s/^\xEF\xBB\xBF//' "$log_file")
    elif iconv -f UTF-16LE -t UTF-8 "$log_file" >/dev/null 2>&1; then
        log_text=$(iconv -f UTF-16LE -t UTF-8 "$log_file" | sed '1s/^\xEF\xBB\xBF//')
    elif iconv -f UTF-16BE -t UTF-8 "$log_file" >/dev/null 2>&1; then
        log_text=$(iconv -f UTF-16BE -t UTF-8 "$log_file" | sed '1s/^\xEF\xBB\xBF//')
    elif iconv -f CP1251 -t UTF-8 "$log_file" >/dev/null 2>&1; then
        log_text=$(iconv -f CP1251 -t UTF-8 "$log_file")
    else
        log_text=$(cat "$log_file")
    fi
    [[ -z "$log_text" ]] && return 0

    local err_datalink=0 err_unknown=0 err_cmd=0 warn_help=0 err_root=0
    while IFS= read -r line; do
        case "$line" in
            *"Неверный путь к данным"*)                err_datalink=$((err_datalink+1)) ;;
            *"Неизвестный объект метаданных"*)         err_unknown=$((err_unknown+1)) ;;
            *"не может быть преобразован в полное имя объекта метаданных"*) err_root=$((err_root+1)) ;;
            *"Неверное имя команды элемента формы"*)   err_cmd=$((err_cmd+1)) ;;
            *"Возможно неверная ссылка"*"внутри справки"*) warn_help=$((warn_help+1)) ;;
        esac
    done <<< "$log_text"

    local blocking=$((err_datalink + err_unknown + err_cmd + err_root))
    [[ $blocking -eq 0 && $warn_help -eq 0 ]] && return 0

    log "ERROR" "── Диагноз ──────────────────────────────────────────────────"
    [[ $err_root      -gt 0 ]] && log "ERROR" "  • Файл «не может быть преобразован в полное имя объекта метаданных»: $err_root — Configuration.xml попал в --partial-список (ibcmd files его отвергает). Уберите --force-partial; корневой файл грузится changeset-режимом (без --partial)."
    [[ $err_unknown   -gt 0 ]] && log "ERROR" "  • Неизвестный объект метаданных: $err_unknown — объект есть в Configuration.xml, но отсутствует в ИБ и/или в partial-списке."
    [[ $err_datalink  -gt 0 ]] && log "ERROR" "  • Неверный путь к данным: $err_datalink — формы ссылаются на реквизиты/ТЧ, которых нет в ИБ."
    [[ $err_cmd       -gt 0 ]] && log "ERROR" "  • Неверное имя команды элемента формы: $err_cmd — команды ТЧ, которых нет в ИБ."
    [[ $warn_help     -gt 0 ]] && log "WARN"  "  • Предупреждения по справке (битые ссылки в ru.html): $warn_help — шум типовой УНФ, не блокирующие."

    if [[ $blocking -gt 0 ]]; then
        log "ERROR" "Причина: partial load не смог разрешить ссылки — ИБ отстаёт от диска,"
        log "ERROR" "либо в partial-сете нет метаданных объектов-владельцев форм."
        log "ERROR" "Часто возникает после merge/rebase/force-push или ручной правки в конфигураторе."
        log "ERROR" "Рекомендации:"
        log "ERROR" "  1. Полная загрузка (не --reset-marker при чистом дереве — это только UpdateDB):"
        log "ERROR" "       ./load-changed-files.sh -F -U"
        log "ERROR" "     Битую типовую форму прячет LOAD_HIDE_FILES (см. .env.example)."
        log "ERROR" "  2. Если объект новый и ИБ почти синхронна — корневой XML в --list-file"
        log "ERROR" "       (напр. CommonForms/Имя.xml), не только форму; без Configuration.xml,"
        log "ERROR" "       если можно обойтись."
        log "ERROR" "  3. Список с Configuration.xml грузится changeset-режимом (без -partial),"
        log "ERROR" "       с проверкой всей конфигурации; при сбое на типовой битой форме —"
        log "ERROR" "       LOAD_HIDE_FILES (--no-check её не глушит), либо -F -U."
    elif [[ $warn_help -gt 0 ]]; then
        log "WARN" "Блокирующих ошибок нет — только предупреждения по справке типовой УНФ."
        log "WARN" "Если 1С всё равно вернула ненулевой код, проверьте полный лог выше."
    fi
    log "ERROR" "──────────────────────────────────────────────────────────────"
}

# Управление Apache и процессами 1С — tools/os/apache.sh, tools/os/process-1c.sh

# ИБ на сервере (`/S`): файловую базу держит Apache (wsap24), серверную — нет.
# Для /S публикацию останавливать не нужно (ни -U, ни движку ibcmd).
ib_connection_is_file() {
    [[ "${IB_CONNECTION:-}" =~ ^[[:space:]]*/[Ff] ]]
}

# Windows: помимо APACHE_SERVICE_NAME ИБ могут публиковать другие службы Apache/httpd
# (вторая публикация держит HTTP-сеансы и мешает эксклюзивному /UpdateDBCfg).
# apache.sh потребителя управляет только одной службой — предупреждаем заранее.
warn_other_apache_services() {
    [[ "${PROJECT_OS}" == "windows" ]] || return 0
    [[ -n "${APACHE_SERVICE_NAME:-}" ]] || return 0
    command -v powershell.exe >/dev/null 2>&1 || return 0
    local ps names
    ps="Get-Service -ErrorAction SilentlyContinue | Where-Object { \$_.Name -ne '$APACHE_SERVICE_NAME' -and \$_.Status -eq 'Running' -and (\$_.Name -like 'Apache24*' -or \$_.Name -like '*httpd*') } | Select-Object -ExpandProperty Name"
    names=$(powershell.exe -NoProfile -Command "$ps" 2>/dev/null | tr -d '\r' | sed '/^[[:space:]]*$/d')
    [[ -n "$names" ]] || return 0
    log "WARN" "Кроме $APACHE_SERVICE_NAME запущены другие службы Apache/httpd:"
    while IFS= read -r n; do
        [[ -n "$n" ]] && log "WARN" "  • $n"
    done <<< "$names"
    log "WARN" "Они тоже публикуют ИБ и держат HTTP-сеансы — /UpdateDBCfg может упасть"
    log "WARN" "на «обнаружены клиенты, работающие по HTTP» (см. UPDATE_DB_FORCE_SESSIONS)."
}

# Канонизация пути ворктри для сравнения (git worktree list ↔ rev-parse --show-toplevel).
# Windows/MSYS: cygpath -u + ASCII-lower (регистр буквы диска/пути). Linux: realpath -m.
normalize_worktree_path() {
    local p="$1"
    case "${PROJECT_OS}" in
        linux)
            realpath -m "$p" 2>/dev/null || printf '%s\n' "$p"
            ;;
        windows)
            if command -v cygpath >/dev/null 2>&1; then
                p=$(cygpath -u "$p" 2>/dev/null || printf '%s\n' "$p")
            fi
            printf '%s' "$p" | tr '\\' '/' | sed 's|/*$||' | tr '[:upper:]' '[:lower:]'
            ;;
        *)
            printf '%s' "$p" | tr '\\' '/' | sed 's|/*$||'
            ;;
    esac
}

# Значение флага — истина: true/1/yes/on (регистронезависимо). Сообщение защиты 1
# говорит «IB_LOAD_FROM_WORKTREE=1», поэтому принимаем и 1, и true.
flag_is_true() {
    case "${1:-}" in
        true|1|yes|on|TRUE|True|YES|ON) return 0 ;;
        *) return 1 ;;
    esac
}

# ── Защита 1: запуск не из главного чекаута ────────────────────────────────────
# Загрузка из ворктри делает конфигурацию ИБ равной дампу ЭТОГО ворктри: объекты
# других ворктри исчезают из метаданных. Главный = первая запись
# `git worktree list --porcelain`. Нет git / отвязанный HEAD — тихо пропускаем.
guard_load_from_worktree() {
    local wt_main wt_cur main_norm cur_norm
    wt_main=$(git worktree list --porcelain 2>/dev/null | awk '/^worktree /{ sub(/^worktree /,""); print; exit }')
    [[ -n "$wt_main" ]] || return 0
    wt_cur=$(git rev-parse --show-toplevel 2>/dev/null) || return 0
    [[ -n "$wt_cur" ]] || return 0
    main_norm=$(normalize_worktree_path "$wt_main")
    cur_norm=$(normalize_worktree_path "$wt_cur")
    [[ -n "$main_norm" && -n "$cur_norm" ]] || return 0
    [[ "$main_norm" == "$cur_norm" ]] && return 0
    flag_is_true "$IB_LOAD_FROM_WORKTREE" && return 0

    local msg="загрузка из ворктри подменит конфигурацию ИБ дампом этого ворктри; закоммить и грузи из главного чекаута, либо IB_LOAD_FROM_WORKTREE=1"
    if flag_is_true "$IB_LOAD_STRICT"; then
        log "ERROR" "$msg"
        log "ERROR" "Главный чекаут: $wt_main"
        log "ERROR" "Текущий ворктри: $wt_cur"
        exit 21
    fi
    log "WARN" "$msg"
    log "WARN" "Главный чекаут: $wt_main"
    log "WARN" "Текущий ворктри: $wt_cur"
}

# ── Защита 2: чужая незакоммиченная грязь conf/ в других ворктри ───────────────
# Полная загрузка (-F) вытесняет чужую грязь из метаданных ИБ; частичная — только
# перечисленное. Ошибки git при обходе — best-effort, загрузку не ломают.
guard_foreign_dirty_conf() {
    local wt_cur cur_norm line path norm wt_dirty rel
    local -a paths=()
    wt_cur=$(git rev-parse --show-toplevel 2>/dev/null) || return 0
    cur_norm=$(normalize_worktree_path "$wt_cur")
    [[ -n "$cur_norm" ]] || return 0

    while IFS= read -r line; do
        path="${line#worktree }"
        [[ "$path" == "$line" || -z "$path" ]] && continue
        norm=$(normalize_worktree_path "$path")
        [[ -n "$norm" && "$norm" != "$cur_norm" ]] || continue
        wt_dirty=$(git -C "$path" status --porcelain -- conf/ 2>/dev/null || true)
        [[ -n "$wt_dirty" ]] || continue
        while IFS= read -r rel || [[ -n "$rel" ]]; do
            [[ -z "$rel" ]] && continue
            [[ ${#paths[@]} -ge 10 ]] && break
            [[ -z "${rel:3}" ]] && continue
            paths+=("${rel:3}")
        done <<< "$wt_dirty"
        [[ ${#paths[@]} -ge 10 ]] && break
    done < <(git worktree list --porcelain 2>/dev/null | grep '^worktree ' || true)

    [[ ${#paths[@]} -eq 0 ]] && return 0

    local p
    if [[ "$FULL_RESYNC" == "true" ]] && flag_is_true "$IB_LOAD_STRICT"; then
        log "ERROR" "в другом ворктри есть незакоммиченные правки conf/ — полная загрузка (-F) вытеснит их из метаданных ИБ; сначала сведи их в main"
        for p in "${paths[@]}"; do log "ERROR" "  • $p"; done
        exit 22
    fi
    if [[ "$FULL_RESYNC" == "true" ]]; then
        log "WARN" "в другом ворктри есть незакоммиченные правки conf/ — полная загрузка (-F) вытеснит их из метаданных ИБ; сначала сведи их в main"
    else
        log "WARN" "в другом ворктри есть незакоммиченные правки conf/ — частичная загрузка вытесняет лишь перечисленное, но полезно их видеть"
    fi
    for p in "${paths[@]}"; do log "WARN" "  • $p"; done
}

# ── Защита 3: похоже, загрузка уже идёт по НАШЕЙ ИБ ─────────────────────────────
# Замка нет: параллельная загрузка сломает состояние. Сужаем по базе из IB_CONNECTION
# (basename через extract_base_dirname), чтобы не шуметь на чужих базах/агентах.
# Читающие подкоманды ibcmd (list/export/dump/help) исключаем — они не пишут.
# Жёсткий отказ не делаем даже при IB_LOAD_STRICT — велик риск ложных срабатываний
# (открытый конфигуратор/клиент).
guard_load_already_running() {
    local base_token pids=""
    base_token=$(extract_base_dirname "${IB_CONNECTION:-}" 2>/dev/null || true)
    # Путь ИБ не распознали — тихо пропускаем (лучше не шуметь не по делу).
    [[ -n "$base_token" ]] || return 0

    case "${PROJECT_OS}" in
        linux)
            command -v pgrep >/dev/null 2>&1 || return 0
            pids=$(pgrep -af "1cv8|ibcmd" 2>/dev/null \
                | grep -F -- "$base_token" \
                | grep -Ev '(^|[[:space:]])(list|export|dump|help)([[:space:]]|$)' \
                | awk '{print $1}' \
                | grep -vx "$$" \
                | tr '\n' ' ' || true)
            ;;
        windows)
            command -v powershell.exe >/dev/null 2>&1 || return 0
            local tf tf_win ps_cmd
            tf=$(mktemp) || return 0
            printf '%s\n' "$base_token" > "$tf"
            tf_win=$(_ib_win_path "$tf")
            ps_cmd="[Console]::OutputEncoding = [System.Text.Encoding]::UTF8; \$tok = Get-Content -LiteralPath '$tf_win' -Encoding UTF8 | Select-Object -First 1; if ([string]::IsNullOrWhiteSpace(\$tok)) { return }; Get-CimInstance Win32_Process | Where-Object { (\$_.Name -eq '1cv8.exe' -and \$_.CommandLine -and \$_.CommandLine -like ('*' + \$tok + '*') -and \$_.CommandLine -like '*CONFIG*') -or (\$_.Name -eq 'ibcmd.exe' -and \$_.CommandLine -and \$_.CommandLine -like ('*' + \$tok + '*') -and \$_.CommandLine -notmatch '(^|\s)(list|export|dump|help)(\s|$)') } | Select-Object -ExpandProperty ProcessId"
            pids=$(MSYS_NO_PATHCONV=1 MSYS_ARG_CONV_EXCL="*" powershell.exe -NoProfile -Command "$ps_cmd" 2>/dev/null | tr -d '\r' | tr '\n' ' ' || true)
            rm -f "$tf"
            ;;
        *)
            return 0
            ;;
    esac
    pids=$(echo "$pids" | tr -s ' ' | sed 's/^[[:space:]]*//; s/[[:space:]]*$//')
    [[ -z "${pids// /}" ]] && return 0
    log "WARN" "похоже, загрузка уже выполняется (PID ${pids}): замка нет, вторая загрузка сломает состояние — дождись или убедись, что процесс не загрузочный"
}

# ── Защита 4: висячий сеанс «Конфигуратор» в ИБ (автономный сервер ibsrv) ────
# Прерванный прогон (убитый ibcmd/конфигуратор через шлюз --pid) оставляет в ИБ
# сеанс «Конфигуратор»: процесса давно нет, а конфигурирование заблокировано —
# следующий импорт/apply отвечает «уже работает конфигуратор: компьютер …,
# начат …» или висит на блокировке. Проба — `ibcmd session list --pid=<узел>`
# (функции в tools/os/process-1c.sh потребителя); нет пробы — тихо пропускаем.
# Отказ жёсткий (exit 23): дешевле стоп, чем ведж загрузки. Автоочистка —
# только явным --drop-designer-sessions (точечный session terminate; рестарт
# узла молча никогда не делаем).
guard_ib_designer_session() {
    # Проверяем при -F и при движке ibcmd — оба обязательно пишут в ИБ через
    # конфигураторную блокировку. На ibsrv (IBSRV_PID_FILE) проверяем всегда:
    # висячий сеанс ломает и обычную partial-загрузку.
    if [[ "$FULL_RESYNC" != "true" && "$LOAD_ENGINE" != "ibcmd" && -z "${IBSRV_PID_FILE:-}" ]]; then
        return 0
    fi
    declare -F list_ib_designer_sessions >/dev/null 2>&1 || return 0
    local lines rc
    lines=$(list_ib_designer_sessions); rc=$?
    if [[ $rc -ne 0 ]]; then
        LOAD_HISTORY_SESSIONS="${LOAD_HISTORY_SESSIONS:-probe-unavailable}"
        # Маршрут через живой узел (--pid): без узла загрузка всё равно упадёт (ibcmd код 127,
        # «Процесс с указанным идентификатором не найден»). Поэтому провал пробы здесь —
        # жёсткий стоп с диагнозом, а не «продолжаем без проверки»: 05–06.10.2026 узел
        # умирал молча, прогон шёл дальше и падал через минуту.
        if [[ "${IBCMD_DB_ARGS:-}" == *"--pid="* ]]; then
            LOAD_HISTORY_REASON="узел ibsrv не отвечает (маршрут --pid), проба сеансов недоступна"
            log "ERROR" "Защита: проба сеансов недоступна, а загрузка идёт через узел (--pid) — узел не отвечает."
            log "ERROR" "Загрузку не начинаю: без узла ibcmd упадёт на «Процесс с указанным идентификатором не найден»."
            log "ERROR" "Поднимите узел: python .agents/skills/db-server/scripts/db-server.py -Action start"
            exit 24
        fi
        log "WARN" "Защита «висячий сеанс конфигуратора»: пробу снять не удалось (узел/ibcmd/креды) — загрузка идёт БЕЗ проверки висячего сеанса"
        return 0
    fi
    if [[ -z "$lines" ]]; then
        LOAD_HISTORY_SESSIONS="none"
        return 0
    fi
    if flag_is_true "$IB_LOAD_DROP_DESIGNER_SESSIONS" \
        && declare -F drop_ib_designer_sessions >/dev/null 2>&1; then
        log "WARN" "В ИБ висят сеансы «Конфигуратор» — снимаю точечно (--drop-designer-sessions):"
        while IFS= read -r l; do [[ -n "$l" ]] && log "WARN" "  $l"; done <<< "$lines"
        drop_ib_designer_sessions || true
        lines=$(list_ib_designer_sessions 2>/dev/null || true)
        if [[ -z "$lines" ]]; then
            LOAD_HISTORY_SESSIONS="dropped"
            log "INFO" "Висячие сеансы конфигуратора сняты"
            return 0
        fi
        LOAD_HISTORY_SESSIONS="drop-failed"
        log "ERROR" "session terminate не снял все сеансы — осталось:"
    else
        LOAD_HISTORY_SESSIONS="hang-refused"
        log "ERROR" "В ИБ найден сеанс «Конфигуратор» (ibcmd session list --pid=<узел>):"
        log "ERROR" "конфигурирование заблокировано («уже работает конфигуратор…»),"
        log "ERROR" "загрузка встанет или упадёт на блокировке. Это след прерванного прогона."
    fi
    while IFS= read -r l; do [[ -n "$l" ]] && log "ERROR" "  $l"; done <<< "$lines"
    declare -F ib_designer_session_hint >/dev/null 2>&1 && ib_designer_session_hint
    log "ERROR" "Автоснятие: повторите с --drop-designer-sessions (ibcmd session terminate)."
    LOAD_HISTORY_REASON="висячий сеанс «Конфигуратор» в ИБ"
    exit 23
}

# ── Защита 5: частичная загрузка прав ролей ───────────────────────────────
# `Ext/Rights.xml` в частичном listFile молча меняет состав прав роли. Такой
# импорт нельзя выполнять как обычный changed-file load: в git-диффе он часто
# оказывается без контекста соседних ролей/объектов, а откат означает re-import
# всей роли. Full-resync (-F) сюда не входит: он грузит конфигурацию целиком без
# listFile и остаётся штатным осознанным сценарием.
guard_forbidden_conf_paths() {
    [[ "$FULL_RESYNC" == "true" ]] && return 0
    [[ -f temp_changed_files.txt ]] || return 0
    if flag_is_true "$IB_LOAD_ALLOW_RIGHTS_XML"; then
        log "WARN" "IB_LOAD_ALLOW_RIGHTS_XML=1: guard Ext/Rights.xml отключён осознанно"
        return 0
    fi

    local rel lower
    local -a hits=()
    while IFS= read -r rel; do
        [[ -n "$rel" ]] || continue
        lower="${rel,,}"
        case "$lower" in
            rights.xml|*/rights.xml)
                [[ ${#hits[@]} -lt 20 ]] && hits+=("$rel")
                ;;
        esac
    done < temp_changed_files.txt

    [[ ${#hits[@]} -eq 0 ]] && return 0

    LOAD_HISTORY_REASON="частичная загрузка Rights.xml запрещена"
    log "ERROR" "В списке частичной загрузки найден файл прав роли (Ext/Rights.xml):"
    for rel in "${hits[@]}"; do log "ERROR" "  • $rel"; done
    log "ERROR" "Частичный import Rights.xml может молча изменить роли и права в ИБ."
    log "ERROR" "Уберите Rights.xml из списка либо выполните осознанный full-resync (-F)."
    log "ERROR" "Аварийный обход только с пониманием риска: IB_LOAD_ALLOW_RIGHTS_XML=1."
    exit 27
}

# ── Защиты движка: ворктри, чужая грязь, параллельные загрузки ─────────────────
# Вызываются перед началом загрузки (после --help и раннего выхода
# «нет файлов к загрузке»). Проверка 3 — всегда WARN (ложные срабатывания).
run_load_guards() {
    guard_load_from_worktree
    guard_foreign_dirty_conf
    guard_load_already_running
    guard_ib_designer_session
    guard_forbidden_conf_paths
}

# ── Python: isolated-режим (`-P`/`-E`) и каталог скрипта в sys.path ───────────
# У `python` из окружения bb-харнесса рядом с `python.exe` лежит `python312._pth`
# (C:\bb-tools\python\3.12.10). Наличие `._pth` включает isolated-режим:
# `sys.flags.safe_path=True` (как `-P`) и `sys.flags.ignore_environment=1`
# (как `-E`). Под `-P` каталог скрипта НЕ добавляется в sys.path, `PYTHONPATH`
# игнорируется — и любой инструмент, импортирующий СОСЕДНИЙ модуль
# (`tools/metadata-xml-lint/check.py` → `loadconfig_xml`), падает
# ModuleNotFoundError. Опаснее всего то, что код возврата 1 неотличим от
# «есть [ERROR]-находки»: preflight линтера останавливал загрузку сообщением
# «XML метаданных не в формате дампа», и её гоняли с обходом --no-xml-lint.
#
# Лечение: если интерпретатор стартует с safe_path, запускаем `.py` через runpy,
# явно положив sys.path[0] = каталог скрипта — ровно то, что делает штатный
# `python script.py` на обычном CPython. На обычном CPython (safe_path=False)
# поведение не меняется вовсе: та же команда без обёртки.
_PY_CMD=()
_PY_SAFE_PATH=""
_py_resolve() {
    [[ ${#_PY_CMD[@]} -gt 0 ]] && return 0
    if command -v python >/dev/null 2>&1; then
        _PY_CMD=(python)
    elif command -v python3 >/dev/null 2>&1; then
        _PY_CMD=(python3)
    elif command -v py >/dev/null 2>&1; then
        _PY_CMD=(py -3)
    else
        return 1
    fi
}

# true, если интерпретатор стартует с safe_path (`-P`); определяем один раз.
_py_isolated() {
    _py_resolve || return 1
    if [[ -z "$_PY_SAFE_PATH" ]]; then
        _PY_SAFE_PATH=$("${_PY_CMD[@]}" -c 'import sys; sys.stdout.write("1" if sys.flags.safe_path else "0")' 2>/dev/null) || _PY_SAFE_PATH=0
        [[ "$_PY_SAFE_PATH" == "1" ]] || _PY_SAFE_PATH=0
    fi
    [[ "$_PY_SAFE_PATH" == "1" ]]
}

# _py_run <аргументы python…>; первый аргумент — существующий `.py` → с P-совместимостью.
_py_run() {
    _py_resolve || return 127
    if [[ $# -gt 0 && "$1" == *.py && -f "$1" ]] && _py_isolated; then
        local _script="$1"
        shift
        "${_PY_CMD[@]}" -c '
import os, runpy, sys
_path = os.path.abspath(sys.argv[1])
sys.path.insert(0, os.path.dirname(_path))
sys.argv = [_path] + sys.argv[2:]
runpy.run_path(_path, run_name="__main__")
' "$_script" "$@"
    else
        "${_PY_CMD[@]}" "$@"
    fi
}

# Запуск Python с fallback на py -3
run_python() {
    if ! _py_resolve; then
        log "ERROR" "Не найден Python (python, python3 или py -3). Установите Python и повторите попытку"
        exit 1
    fi
    _py_run "$@"
}

# Мягкий запуск Python для необязательных проверок: нет интерпретатора → код 4 и
# строка-причина в stdout. Отдельный код нужен потому, что код 1 у линтера
# означает «есть [ERROR]-находки» — вернуть из $(…) 1 значило бы остановить
# загрузку из-за отсутствия Python.
LINT_NO_PYTHON_CODE=4
# PYTHONIOENCODING=utf-8: сообщения линтера — кириллица; без этого на Windows
# stdout питона уходит в cp1251/legacy-кодировку консоли и в лог попадает
# мохнатый мусор вместо «[ERROR] child-объект Template определён inline».
run_python_soft() {
    if ! _py_resolve; then
        printf '%s\n' "нет интерпретатора Python (python/python3/py -3)"
        return $LINT_NO_PYTHON_CODE
    fi
    PYTHONIOENCODING=utf-8 _py_run "$@"
}

# ── Журнал загрузок: .tmp/load-history.jsonl (append-only, JSONL) ───────────
# Одна строка = одна попытка: движок/флаги/argv, время старта/конца и
# длительность, exit-код, поколение конфигурации до/после, что грузилось,
# висячие сеансы и что с ними сделали, причина остановки. Пишется из
# EXIT-трапа (через cleanup_temp_files) и явно в конце — не ломает обычный
# вывод загрузчика (всё в subshell, stderr съеден, ошибки молча гасятся).
LOAD_HISTORY_REASON="${LOAD_HISTORY_REASON:-}"
LOAD_HISTORY_SESSIONS="${LOAD_HISTORY_SESSIONS:-}"
_LOAD_HISTORY_WRITTEN="false"
_LOAD_EXIT_CODE=""

_lh_json_str() {
    local s="${1:-}"
    s="${s//\\/\\\\}"
    s="${s//\"/\\\"}"
    s="${s//$'\n'/\\n}"
    s="${s//$'\r'/\\r}"
    s="${s//$'\t'/\\t}"
    # сырые control-символы (<0x20) JSON запрещает — вырезаем
    s=$(printf '%s' "$s" | tr -d '\000-\010\013\014\016-\037')
    printf '"%s"' "$s"
}
_lh_json_num() { [[ "${1:-}" =~ ^-?[0-9]+$ ]] && printf '%s' "$1" || printf 'null'; }
_lh_json_bool() { [[ "${1:-}" == "true" ]] && printf 'true' || printf 'false'; }

load_history_write() {
    [[ "$_LOAD_HISTORY_WRITTEN" == "true" ]] && return 0
    _LOAD_HISTORY_WRITTEN="true"
    (
        local root="${repo_path:-}"
        [[ -n "$root" ]] || root=$(git -C "${GIT_PATH:-.}" rev-parse --show-toplevel 2>/dev/null)
        [[ -n "$root" && -d "$root" ]] || exit 0
        mkdir -p "$root/.tmp" || exit 0
        local f="$root/.tmp/load-history.jsonl"

        local ts_end now dur="null" ec="${_LOAD_EXIT_CODE:-0}"
        ts_end=$(date '+%Y-%m-%dT%H:%M:%S%z')
        now=$(date +%s)
        [[ "${LOAD_TS_START:-}" =~ ^[0-9]+$ ]] && dur=$((now - LOAD_TS_START))

        local result="ok"
        if [[ "$ec" != "0" ]]; then
            case "$ec" in
                20|21|22|23) result="refused" ;;
                2) result="aborted" ;;
                *) result="error" ;;
            esac
        elif [[ "${nothing_to_load:-false}" == "true" && "${UPDATE_DB:-false}" != "true" ]]; then
            result="skipped"
        fi
        local reason="${LOAD_HISTORY_REASON:-}"
        [[ -z "$reason" && "$ec" != "0" ]] && reason="exit $ec"

        # Поколение «после» — строка «Создано поколение конфигурации: <hash>»
        # в логе 1С; «до» — config_gen_after последней записи этого журнала.
        local gen_after="" gen_before=""
        if [[ -n "${LOAD_LOG_FILE:-}" && -f "$LOAD_LOG_FILE" ]]; then
            gen_after=$(read_1c_log_text "$LOAD_LOG_FILE" 2>/dev/null \
                | grep -oE 'Создано поколение конфигурации.{0,80}' | tail -1 \
                | grep -oE '[0-9a-fA-F]{16,}' | head -1)
        fi
        gen_before=$(grep -oE '"config_gen_after": ?"[0-9a-fA-F]{16,}"' "$f" 2>/dev/null \
            | tail -1 | grep -oE '[0-9a-fA-F]{16,}' | head -1)

        local branch head cwd
        cwd=$(pwd)
        branch=$(git -C "$root" rev-parse --abbrev-ref HEAD 2>/dev/null)
        head=$(git -C "$root" rev-parse --short HEAD 2>/dev/null)

        # Списки — из рабочих temp-файлов, пока они ещё живы (writer вызывается
        # до их снятия в cleanup_temp_files и до финального rm). Cap 50 строк.
        local conf_list="" ext_list="" tail_line=""
        [[ -f "$cwd/temp_changed_files.txt" ]] \
            && conf_list=$(head -50 "$cwd/temp_changed_files.txt" | paste -sd';' - 2>/dev/null)
        [[ -f "$cwd/temp_changed_extensions.txt" ]] \
            && ext_list=$(head -50 "$cwd/temp_changed_extensions.txt" | paste -sd';' - 2>/dev/null)
        if [[ -n "${LOAD_LOG_FILE:-}" && -f "$LOAD_LOG_FILE" ]]; then
            tail_line=$(read_1c_log_text "$LOAD_LOG_FILE" 2>/dev/null \
                | grep -v '^[[:space:]]*$' | tail -1 | head -c 300)
        fi

        local sess="${LOAD_HISTORY_SESSIONS:-${DESIGNER_SESSION_STATUS:-unchecked}}"
        local ib_name
        ib_name=$(extract_base_dirname "${IB_CONNECTION:-}" 2>/dev/null)

        {
            printf '{'
            printf '"ts_start":%s' "$(_lh_json_str "${LOAD_TS_START_ISO:-}")"
            printf ',"ts_end":%s' "$(_lh_json_str "$ts_end")"
            printf ',"duration_sec":%s' "$(_lh_json_num "$dur")"
            printf ',"argv":%s' "$(_lh_json_str "${LOAD_ARGV:-}")"
            printf ',"engine":%s' "$(_lh_json_str "${LOAD_ENGINE:-}")"
            printf ',"flags":{"full_resync":%s,"update_db":%s,"list_file":%s,"no_extensions":%s,"reset_marker":%s,"force_partial":%s,"auto_close_designer":%s,"auto_close_client":%s,"reopen_client":%s,"reopen_designer":%s,"drop_designer_sessions":%s}' \
                "$(_lh_json_bool "${FULL_RESYNC:-}")" "$(_lh_json_bool "${UPDATE_DB:-}")" \
                "$(_lh_json_bool "$([[ -n "${LIST_FILE:-}" ]] && echo true || echo false)")" \
                "$(_lh_json_bool "${SKIP_EXTENSIONS:-}")" "$(_lh_json_bool "${RESET_LOAD_MARKER:-}")" \
                "$(_lh_json_bool "${FORCE_PARTIAL:-}")" "$(_lh_json_bool "${AUTO_CLOSE_DESIGNER:-}")" \
                "$(_lh_json_bool "${AUTO_CLOSE_CLIENT:-}")" "$(_lh_json_bool "${REOPEN_CLIENT_AFTER_LOAD:-}")" \
                "$(_lh_json_bool "${REOPEN_DESIGNER_AFTER_LOAD:-}")" \
                "$(_lh_json_bool "${IB_LOAD_DROP_DESIGNER_SESSIONS:-}")"
            printf ',"result":%s' "$(_lh_json_str "$result")"
            printf ',"exit_code":%s' "$(_lh_json_num "$ec")"
            printf ',"reason":%s' "$(_lh_json_str "$reason")"
            printf ',"ib":%s' "$(_lh_json_str "$ib_name")"
            printf ',"git":{"branch":%s,"head":%s,"worktree":%s}' \
                "$(_lh_json_str "$branch")" "$(_lh_json_str "$head")" "$(_lh_json_str "$root")"
            if [[ "${file_count:-0}" == "all" ]]; then
                printf ',"files_conf":"all"'
            else
                printf ',"files_conf":%s' "$(_lh_json_num "${file_count:-0}")"
            fi
            printf ',"files_ext":%s' "$(_lh_json_num "${ext_count:-0}")"
            printf ',"conf_files":%s' "$(_lh_json_str "$conf_list")"
            printf ',"extensions":%s' "$(_lh_json_str "$ext_list")"
            printf ',"designer_sessions":%s' "$(_lh_json_str "$sess")"
            printf ',"config_gen_before":%s' "$(_lh_json_str "$gen_before")"
            printf ',"config_gen_after":%s' "$(_lh_json_str "$gen_after")"
            printf ',"log_tail":%s' "$(_lh_json_str "$tail_line")"
            printf '}\n'
        } >> "$f"
    ) >/dev/null 2>&1 || true
    return 0
}

# Список изменённых файлов для -listFile: пишется в .tmp/ потребителя и снимается
# на любом выходе (успех/ошибка/Ctrl+C), чтобы не оставлять незаигноренный
# артефакт в корне репозитория.
_LIST_OUTPUT_FILE=""
_IBCMD_LISTFILE=""
cleanup_changed_files_list() {
    if [[ -n "${_LIST_OUTPUT_FILE:-}" ]]; then
        rm -f -- "$_LIST_OUTPUT_FILE"
        _LIST_OUTPUT_FILE=""
    fi
}

# Рабочие temp-файлы движка в корне рабочего дерева (temp_changed_files.txt и др.)
# снимаются на любом выходе, чтобы не оставлять untracked-мусор в git status
# потребителя при ошибке/Ctrl+C (раньше чистились только на успешном пути).
cleanup_temp_files() {
    # Hold узла ibsrv, поставленный движком на оффлайн-цикл, снимаем здесь:
    # cleanup вызывается на любом выходе (успех/ошибка/Ctrl+C).
    release_ibsrv_hold
    # Журнал загрузок пишем ДО снятия temp-файлов (списки читаются из них).
    load_history_write
    if [[ -n "${_IBCMD_LISTFILE:-}" ]]; then
        rm -f -- "$_IBCMD_LISTFILE" "${_IBCMD_LISTFILE}.utf8" 2>/dev/null || true
        _IBCMD_LISTFILE=""
    fi
    local d
    for d in "$PWD" "${repo_path:-$PWD}"; do
        [[ -n "$d" && -d "$d" ]] || continue
        rm -f -- \
            "$d"/temp_changed_files.txt "$d"/temp_changed_files.txt.* \
            "$d"/temp_changed_extensions.txt "$d"/temp_changed_extensions.txt.* \
            "$d"/temp_forced_form_metas.txt "$d"/temp_forced_form_metas.txt.* \
            "$d"/temp_rewritten_form_modules.txt \
            "$d"/temp_cache_update_list.txt "$d"/temp_cache_update_list.txt.* \
            "$d"/temp_full_resync_cache_seed.txt "$d"/temp_full_resync_cache_seed.txt.* \
            "$d"/.tmp/"$LINT_OUTPUT_FILE" \
            2>/dev/null || true
    done
}

# Функция для извлечения имени конечного каталога базы из строки IB_CONNECTION.
# Работает для файловых баз (/F"путь") и серверных (/S сервер\база).
# Пример: /F"C:\bases\org_proj.dev.dt" → org_proj.dev.dt
extract_base_dirname() {
    local ib_conn="$1"
    # Убираем кавычки и ключевое слово /F или /S
    local path
    path=$(echo "$ib_conn" | tr -d '"' | sed -E 's|^[[:space:]]*/[FfSs][[:space:]]*||')
    # Берём последний компонент пути (работает с \ и /)
    echo "$path" | sed -E 's|.*[/\\]([^/\\]+)[/\\]?$|\1|' | xargs
}

# close_1c_* / find_1c_* — tools/os/process-1c.sh

# Функция для преобразования Windows пути в Unix путь
win_to_unix_path() {
    local path="$1"
    echo "$path" | sed 's|\\|/|g' | sed 's/^"\(.*\)"$/\1/'
}

# Функция для преобразования Unix пути в Windows путь
unix_to_win_path() {
    local path="$1"
    echo "$path" | sed 's|/|\\|g'
}

# win_to_unix_path / unix_to_win_path — дубли tools/os/paths.sh для обратной совместимости

# Безопасный фрагмент имени файла кэша (кириллица в base_id → _)
sanitize_cache_token() {
    echo "$1" | sed 's/[^a-zA-Z0-9._-]/_/g'
}

# SHA-256 содержимого файла (hex, одна строка)
file_content_hash() {
    sha256sum "$1" | awk '{print $1}'
}

# Разбор строки sha256sum: «hash  path» или «hash *path» (не-ASCII и спецсимволы)
_parse_sha256sum_line() {
    local line="$1"
    _PARSE_SHA256_HASH="${line%%[[:space:]]*}"
    local rest="${line#"${_PARSE_SHA256_HASH}"}"
    rest="${rest#"${rest%%[![:space:]]*}"}"
    if [[ "$rest" == \** ]]; then
        _PARSE_SHA256_PATH="${rest:1}"
    else
        _PARSE_SHA256_PATH="$rest"
    fi
}

# Пакетный SHA-256: paths_file (abs, по строке) → out_file (rel<TAB>hash)
# ponytail: чанки из-за ARG_MAX; один sha256sum на чанк вместо fork на каждый файл
batch_sha256_conf_files() {
    local paths_file="$1"
    local config_dir_abs="$2"
    local out_file="$3"
    local batch_size="${BATCH_HASH_SIZE:-48}"
    local -a batch=()
    local file_path hash_line

    config_dir_abs="${config_dir_abs%/}"

    _flush_sha256_batch() {
        [[ ${#batch[@]} -eq 0 ]] && return 0
        while IFS= read -r hash_line; do
            [[ -z "$hash_line" ]] && continue
            _parse_sha256sum_line "$hash_line"
            printf '%s\t%s\n' "${_PARSE_SHA256_PATH#"$config_dir_abs"/}" "$_PARSE_SHA256_HASH"
        done < <(sha256sum "${batch[@]}" 2>/dev/null) >> "$out_file"
        batch=()
    }

    : > "$out_file"
    while IFS= read -r file_path || [[ -n "$file_path" ]]; do
        [[ -z "$file_path" ]] && continue
        batch+=("$file_path")
        if [[ ${#batch[@]} -ge $batch_size ]]; then
            _flush_sha256_batch
        fi
    done < "$paths_file"
    _flush_sha256_batch
}

# Манифест кэша хешей файлов conf (относительный_путь<TAB>sha256)
conf_files_cache_manifest_path() {
    local repo_root="$1"
    local config_dir_abs="$2"
    local base_id config_slug
    base_id=$(sanitize_cache_token "$(extract_base_dirname "$IB_CONNECTION")")
    config_slug=$(sanitize_cache_token "$(basename "$config_dir_abs")")
    echo "$repo_root/.tmp/load-cache/files-${base_id}-${config_slug}.manifest"
}

# Маркер HEAD последней успешной загрузки committed-изменений (per ИБ)
loaded_marker_path() {
    local repo_root="$1"
    local base_id
    base_id=$(sanitize_cache_token "$(extract_base_dirname "$IB_CONNECTION")")
    echo "$repo_root/.tmp/load-cache/loaded-head-${base_id}.sha"
}

read_loaded_marker() {
    local marker_file="$1"
    [[ -f "$marker_file" ]] || return 0
    local sha
    sha=$(tr -d '[:space:]' < "$marker_file")
    [[ -n "$sha" ]] || return 0
    if git rev-parse --verify "$sha^{commit}" >/dev/null 2>&1; then
        printf '%s\n' "$sha"
        return 0
    fi
    log "WARN" "Маркер $sha не найден в репо (rebase/reset?) — игнорирую"
    return 0
}

write_loaded_marker() {
    local marker_file="$1"
    local head_sha
    head_sha=$(git rev-parse HEAD 2>/dev/null) || return 0
    [[ -n "$head_sha" ]] || return 0
    mkdir -p "$(dirname "$marker_file")"
    printf '%s\n' "$head_sha" > "$marker_file"
    log "INFO" "Маркер загрузки обновлён: $head_sha"
}

# HEAD — merge-коммит (есть второй родитель).
head_is_merge() {
    git rev-parse --verify --quiet HEAD^2 >/dev/null 2>&1
}

# Предупреждение, если в marker..HEAD есть merge-коммиты: после merge ИБ могла
# получить большой объём изменений, partial load рискован. ponytail: дёшево по
# rev-list --merges; потолок — не отличает «merge затронул conf» от «нет»,
# возможен ложный warn. Апгрейд — фильтр по pathspec conf/.
warn_if_merge_in_range() {
    local marker_sha="$1"
    [[ -n "$marker_sha" ]] || return 0
    local merge_count
    merge_count=$(git_nq rev-list --merges --count "$marker_sha..HEAD" 2>/dev/null)
    [[ -z "$merge_count" || "$merge_count" -eq 0 ]] && return 0
    log "WARN" "В диапазоне marker..HEAD найдено merge-коммитов: $merge_count."
    log "WARN" "После merge ИБ могла отстать от диска — при ошибках разрешения ссылок"
    log "WARN" "(«Неизвестный объект» / «Неверный путь») канон: ./load-changed-files.sh -F -U"
    log "WARN" "Не используйте --reset-marker на чистом дереве: это 0 файлов + только UpdateDB."
}

# Нет маркера + HEAD merge → граница committed-diff = первый родитель (наша ветка до merge).
# Иначе git-discovery видит только working-tree и при чистом дереве делает ложный UpdateDB.
# Пишет RESOLVED_LOAD_MARKER (не echo: log WARN идёт в stdout).
resolve_loaded_marker() {
    local marker_file marker_sha parent
    marker_file=$(loaded_marker_path "$repo_path")
    marker_sha=$(read_loaded_marker "$marker_file")
    if [[ -n "$marker_sha" ]]; then
        RESOLVED_LOAD_MARKER="$marker_sha"
        return 0
    fi
    if head_is_merge; then
        parent=$(git rev-parse HEAD^1)
        log "WARN" "Маркер загрузки отсутствует, HEAD — merge."
        log "WARN" "Беру первый родитель ${parent:0:8} как границу committed-diff (дельта merge)."
        log "WARN" "Не пишите в маркер текущий HEAD до успешной загрузки файлов."
        RESOLVED_LOAD_MARKER="$parent"
        return 0
    fi
    RESOLVED_LOAD_MARKER=""
    return 0
}

# Индекс знает файл, на диске его нет (NTFS: delete lowercase-дубля стирает канонический путь).
# Без restore discover пропускает путь (-f) → пустой список → ложный UpdateDB.
restore_missing_worktree_from_index() {
    local prefix="$1"
    local tmp n
    [[ -n "$prefix" ]] || return 0
    tmp=$(mktemp) || return 1
    git_nq ls-files -d -- "$prefix" > "$tmp" 2>/dev/null || true
    if [[ ! -s "$tmp" ]]; then
        rm -f "$tmp"
        return 0
    fi
    n=$(wc -l < "$tmp" | tr -d ' ')
    log "WARN" "Worktree: $n путей под $prefix есть в индексе и отсутствуют на диске"
    log "WARN" "(часто NTFS case-fold после merge). Восстанавливаю из индекса."
    if ! git_nq restore --worktree --pathspec-from-file="$tmp"; then
        log "ERROR" "git restore --worktree не удался для $prefix — загрузка отменена."
        log "ERROR" "Иначе эти файлы не попадут в listFile, а -U сделает вид, что ИБ синхронна."
        rm -f "$tmp"
        return 1
    fi
    rm -f "$tmp"
    return 0
}

HIDDEN_LOAD_FILES=()
_load_hide_applied="false"   # хайдинг уже сделан (раньше импорта — ради preflight-линта)

restore_load_hide_files() {
    local f
    for f in "${HIDDEN_LOAD_FILES[@]+"${HIDDEN_LOAD_FILES[@]}"}"; do
        if [[ -f "${f}.hidden-for-load" ]]; then
            mv -f "${f}.hidden-for-load" "$f"
            log "INFO" "LOAD_HIDE_FILES: возвращён $f"
        fi
    done
    HIDDEN_LOAD_FILES=()
}

# На время LoadConfigFromFiles спрятать файлы из LOAD_HIDE_FILES («;» / перевод строки).
apply_load_hide_files() {
    local spec item rel abs
    spec="${LOAD_HIDE_FILES:-}"
    [[ -n "$spec" ]] || return 0
    HIDDEN_LOAD_FILES=()
    local IFS=$';\n'
    for item in $spec; do
        item="${item#"${item%%[![:space:]]*}"}"
        item="${item%"${item##*[![:space:]]}"}"
        [[ -z "$item" ]] && continue
        rel="${item#./}"
        abs="$repo_path/$rel"
        if [[ ! -f "$abs" ]]; then
            log "WARN" "LOAD_HIDE_FILES: нет файла $rel — пропуск"
            continue
        fi
        mv "$abs" "${abs}.hidden-for-load"
        HIDDEN_LOAD_FILES+=("$abs")
        log "INFO" "LOAD_HIDE_FILES: спрятан $rel → *.hidden-for-load"
    done
    if [[ ${#HIDDEN_LOAD_FILES[@]} -gt 0 ]]; then
        _LOAD_HIDE_PREV_TRAP=$(trap -p EXIT 2>/dev/null || true)
        trap '_LOAD_EXIT_CODE=$?; restore_load_hide_files; cleanup_temp_files; cleanup_changed_files_list; eval "${_LOAD_HIDE_PREV_TRAP:-true}"' EXIT
    fi
}

# Configuration.xml в списке после merge → changeset-режим (без -partial/--partial):
# платформа проверяет всю конфигурацию (минуты) и применяет удаления из ChildObjects —
# это и есть ресинк ИБ к диску. Warn, не abort: changeset — штатный путь для
# добавления/удаления объектов. Канон при сбое — -F -U.
warn_merge_changeset_load() {
    local marker_sha="$1"
    local list_file="temp_changed_files.txt"
    [[ "$FULL_RESYNC" == "true" ]] && return 0
    [[ -n "$LIST_FILE" ]] && return 0
    [[ -s "$list_file" ]] || return 0
    grep -qx 'Configuration.xml' "$list_file" || return 0
    local merge_here=false
    if head_is_merge; then
        merge_here=true
    elif [[ -n "$marker_sha" ]]; then
        local mc
        mc=$(git_nq rev-list --merges --count "$marker_sha..HEAD" 2>/dev/null || echo 0)
        [[ "${mc:-0}" -gt 0 ]] && merge_here=true
    fi
    [[ "$merge_here" == "true" ]] || return 0
    if [[ -z "$marker_sha" ]]; then
        marker_sha=$(git rev-parse HEAD^1)
    fi
    local n added
    n=$(wc -l < "$list_file" | tr -d ' ')
    added=$(git_nq diff --name-only --diff-filter=A "$marker_sha"..HEAD -- \
        "$CONFIG_GIT_PREFIX/Catalogs/" "$CONFIG_GIT_PREFIX/Documents/" \
        "$CONFIG_GIT_PREFIX/DataProcessors/" "$CONFIG_GIT_PREFIX/Reports/" \
        "$CONFIG_GIT_PREFIX/CommonModules/" "$CONFIG_GIT_PREFIX/CommonForms/" \
        "$CONFIG_GIT_PREFIX/InformationRegisters/" "$CONFIG_GIT_PREFIX/Enums/" \
        2>/dev/null | grep -E '/[^/]+\.xml$' | grep -v '/Ext/' | wc -l | tr -d ' ')
    added="${added:-0}"
    if [[ "$FORCE_PARTIAL" == "true" ]]; then
        log "WARN" "--force-partial + Configuration.xml после merge ($n файлов conf,"
        log "WARN" "новых корневых XML объектов: $added) — doomed partial:"
        log "WARN" "ibcmd отвергнет корневой файл, designer валидирует весь dump и"
        log "WARN" "типично падает («Неизвестный объект метаданных» / «Неверный путь»)."
    else
        log "WARN" "Список с Configuration.xml после merge ($n файлов conf,"
        log "WARN" "новых корневых XML объектов: $added) → changeset-режим без -partial:"
        log "WARN" "проверка всей конфигурации + применение удалений из ChildObjects."
        log "WARN" "При сбое (битая типовая форма, отставшая ИБ): ./load-changed-files.sh -F -U"
        log "WARN" "  (LOAD_HIDE_FILES — спрятать битую форму; --no-check её НЕ глушит)."
    fi
    return 0
}

# Merge тронул conf/cfe, список пуст (не кэш) — не делать вид, что UpdateDB = синхронизация.
abort_empty_load_after_merge() {
    local marker_sha="$1"
    [[ "$FULL_RESYNC" == "true" ]] && return 0
    [[ -n "$LIST_FILE" ]] && return 0
    local base="${marker_sha}"
    if [[ -z "$base" ]] && head_is_merge; then
        base=$(git rev-parse HEAD^1)
    fi
    [[ -n "$base" ]] || return 0
    head_is_merge || return 0
    local changed
    changed=$(git_nq diff --name-only --diff-filter=ACMR "$base"..HEAD -- \
        "$CONFIG_GIT_PREFIX" "$EXTENSIONS_GIT_PREFIX" 2>/dev/null || true)
    [[ -n "$changed" ]] || return 0
    log "ERROR" "HEAD — merge, в ${base:0:8}..HEAD есть изменения $CONFIG_PATH/ или $EXTENSIONS_PATH/,"
    log "ERROR" "но список загрузки пуст. -U сделал бы только UpdateDB — ИБ осталась бы старой."
    log "ERROR" "Частые причины: маркер уже записан на merge-HEAD до загрузки файлов;"
    log "ERROR" "файлы есть в git, но нет на диске (NTFS case-fold)."
    log "ERROR" "Канон: ./load-changed-files.sh -F -U"
    log "ERROR" "Или сдвиньте маркер на первый родитель: git rev-parse HEAD^1 > .tmp/load-cache/loaded-head-<ИБ>.sha"
    return 1
}

# Кириллица в путях conf/: при core.quotepath=true git diff оборачивает пути в кавычки+octal,
# case "$file" in conf/*) в discover_changed_files_from_git не матчит.
git_nq() {
    git -c core.quotepath=false "$@"
}

# true, если marker..HEAD содержит хотя бы один путь
committed_range_has_changes() {
    local marker_sha="$1"
    [[ -n "$marker_sha" ]] || return 1
    git_nq diff --name-only --diff-filter=ACMR "$marker_sha..HEAD" 2>/dev/null | grep -q .
}

# Git-пути: committed (marker..HEAD) + working tree
git_all_changed_paths() {
    local marker_sha="$1"
    if [[ -n "$marker_sha" ]]; then
        git_nq diff --name-only --diff-filter=ACMR "$marker_sha..HEAD" 2>/dev/null
    fi
    git_nq diff --cached --name-only --diff-filter=ACMR 2>/dev/null
    git_nq diff --name-only --diff-filter=ACMR 2>/dev/null
    git_nq ls-files --others --exclude-standard 2>/dev/null
}

# Старый кэш только Configuration.xml (миграция в manifest)
legacy_configuration_cache_path() {
    local repo_root="$1"
    local config_dir_abs="$2"
    local base_id config_slug
    base_id=$(sanitize_cache_token "$(extract_base_dirname "$IB_CONNECTION")")
    config_slug=$(sanitize_cache_token "$(basename "$config_dir_abs")")
    echo "$repo_root/.tmp/load-cache/configuration-${base_id}-${config_slug}.sha256"
}

# Перенести configuration-*.sha256 в manifest (однократно)
migrate_legacy_configuration_cache() {
    local repo_root="$1"
    local config_dir_abs="$2"
    local manifest="$3"
    local legacy cached_hash config_xml

    [[ -f "$manifest" ]] && return 0

    legacy=$(legacy_configuration_cache_path "$repo_root" "$config_dir_abs")
    [[ -f "$legacy" ]] || return 0

    cached_hash=$(tr -d '[:space:]' < "$legacy")
    [[ -n "$cached_hash" ]] || return 0

    config_xml="$config_dir_abs/Configuration.xml"
    [[ -f "$config_xml" ]] || return 0

    mkdir -p "$(dirname "$manifest")"
    printf 'Configuration.xml\t%s\n' "$cached_hash" > "$manifest"
    log "INFO" "Миграция кэша Configuration.xml → $manifest"
}

# Баг платформы (8.3.x): partial -listFile не грузит Forms/.../Ext/Form/Module.bsl —
# ошибка «Неизвестный объект метаданных …Form.…Ext». Обход: грузить родительский
# Forms/Имя.xml (или CommonForms/Имя.xml) — платформа подтягивает Ext целиком.
# https://forum.infostart.ru/forum9/topic147863/
# Пишет forced-пути (родительские XML) в $2. В $3 (опц.) — исходные Module.bsl
# для кэша хешей. Forced возвращаются после фильтра только если Module.bsl или
# Forms/*.xml отличаются от кэша (иначе ИБ уже синхронна с диском).
rewrite_form_module_paths_in_list() {
    local list_file="$1"
    local forced_file="$2"
    local modules_file="${3:-}"
    local out rel parent rewritten=0
    out="${list_file}.formrewrite"
    : > "$out"
    : > "$forced_file"
    [[ -n "$modules_file" ]] && : > "$modules_file"

    while IFS= read -r rel || [[ -n "$rel" ]]; do
        [[ -z "$rel" ]] && continue
        case "$rel" in
            */Forms/*/Ext/Form/Module.bsl|CommonForms/*/Ext/Form/Module.bsl)
                parent="${rel%/Ext/Form/Module.bsl}.xml"
                if [[ -f "$CONFIG_PATH_ABS/$parent" ]]; then
                    printf '%s\n' "$parent" >> "$out"
                    printf '%s\n' "$parent" >> "$forced_file"
                    [[ -n "$modules_file" ]] && printf '%s\n' "$rel" >> "$modules_file"
                    rewritten=$((rewritten + 1))
                    log "INFO" "listFile: $rel → $parent (обход бага Module.bsl)"
                else
                    log "WARN" "Нет $parent для $rel — оставляю Module.bsl (загрузка может упасть)"
                    printf '%s\n' "$rel" >> "$out"
                fi
                ;;
            *)
                printf '%s\n' "$rel" >> "$out"
                ;;
        esac
    done < "$list_file"

    awk '!seen[$0]++' "$out" > "${list_file}.tmp" && mv "${list_file}.tmp" "$list_file"
    awk '!seen[$0]++' "$forced_file" > "${forced_file}.tmp" && mv "${forced_file}.tmp" "$forced_file"
    if [[ -n "$modules_file" && -f "$modules_file" ]]; then
        awk '!seen[$0]++' "$modules_file" > "${modules_file}.tmp" && mv "${modules_file}.tmp" "$modules_file"
    fi
    rm -f "$out"
    [[ $rewritten -gt 0 ]] && log_quiet "listFile: $rewritten Form/Module.bsl → родительский Forms/*.xml"
}

# Родительский Forms/*.xml / CommonForms/*.xml → Ext/Form/Module.bsl
form_meta_xml_to_module_bsl() {
    local parent="$1"
    case "$parent" in
        CommonForms/*.xml|*/Forms/*.xml)
            printf '%s\n' "${parent%.xml}/Ext/Form/Module.bsl"
            ;;
    esac
}

# 0 — rel_path есть в manifest и SHA-256 совпадает с диском
conf_rel_matches_cache() {
    local repo_root="$1"
    local config_dir_abs="$2"
    local rel_path="$3"
    local manifest cached_hash current_hash file_path

    [[ "$SKIP_CONFIGURATION_CACHE" == "true" ]] && return 1
    [[ -z "$rel_path" ]] && return 1
    file_path="$config_dir_abs/$rel_path"
    [[ -f "$file_path" ]] || return 1
    manifest=$(conf_files_cache_manifest_path "$repo_root" "$config_dir_abs")
    [[ -f "$manifest" ]] || return 1
    cached_hash=$(awk -F'\t' -v p="$rel_path" '$1 == p { print $2; exit }' "$manifest")
    [[ -n "$cached_hash" ]] || return 1
    current_hash=$(sha256sum "$file_path" 2>/dev/null | awk '{ print $1 }')
    [[ -n "$current_hash" && "$current_hash" == "$cached_hash" ]]
}

# Вернуть forced Forms/*.xml, если кэш не подтверждает синхронность Module.bsl+Forms
readd_forced_conf_paths() {
    local list_file="$1"
    local forced_file="$2"
    local repo_root="${3:-}"
    local config_dir_abs="${4:-$CONFIG_PATH_ABS}"
    local rel module_bsl added=0 skipped_cache=0
    [[ -s "$forced_file" ]] || return 0
    while IFS= read -r rel || [[ -n "$rel" ]]; do
        [[ -z "$rel" ]] && continue
        [[ -f "$CONFIG_PATH_ABS/$rel" ]] || continue
        if [[ -n "$repo_root" ]]; then
            module_bsl=$(form_meta_xml_to_module_bsl "$rel")
            if [[ -n "$module_bsl" ]] \
                && conf_rel_matches_cache "$repo_root" "$config_dir_abs" "$rel" \
                && conf_rel_matches_cache "$repo_root" "$config_dir_abs" "$module_bsl"; then
                skipped_cache=$((skipped_cache + 1))
                continue
            fi
        fi
        if ! grep -Fxq -- "$rel" "$list_file" 2>/dev/null; then
            printf '%s\n' "$rel" >> "$list_file"
            added=$((added + 1))
        fi
    done < "$forced_file"
    if [[ $skipped_cache -gt 0 ]]; then
        log "INFO" "Кэш conf: пропущено $skipped_cache forced Forms/*.xml (Module.bsl+Forms без изменений)"
        log_quiet "Кэш: forced skip $skipped_cache (Module.bsl совпал)"
    fi
    if [[ $added -gt 0 ]]; then
        log "INFO" "Кэш conf: принудительно оставлены $added родительских Forms/*.xml (Module.bsl)"
        log_quiet "Кэш: forced +$added Forms/*.xml из Module.bsl"
    fi
}

# Убрать из listfile файлы, чей хеш совпадает с кэшем последней успешной загрузки
filter_unchanged_conf_files() {
    local list_file="$1"
    local repo_root="$2"
    local config_dir_abs="$3"

    if [[ "$SKIP_CONFIGURATION_CACHE" == "true" ]]; then
        return 0
    fi

    local manifest kept_file rel_path file_path current_hash cached_hash
    local verify_paths_file verify_rel_file hash_results_file
    local -A cached_hashes=()
    local -A current_hashes=()
    local -A verify_rels=()
    local skipped=0 kept=0 total=0
    local skipped_file="${list_file}.skipped"
    : > "$skipped_file"

    manifest=$(conf_files_cache_manifest_path "$repo_root" "$config_dir_abs")
    migrate_legacy_configuration_cache "$repo_root" "$config_dir_abs" "$manifest"
    log "INFO" "Кэш хешей conf: $manifest"

    if [[ -f "$manifest" ]]; then
        while IFS=$'\t' read -r rel_path cached_hash _rest; do
            [[ -n "$rel_path" && -n "$cached_hash" ]] && cached_hashes["$rel_path"]="$cached_hash"
        done < "$manifest"
    fi

    kept_file="${list_file}.filtered"
    verify_paths_file="${list_file}.verify_paths"
    verify_rel_file="${list_file}.verify_rel"
    hash_results_file="${list_file}.hashes"
    : > "$kept_file"
    : > "$verify_paths_file"
    : > "$verify_rel_file"

    while IFS= read -r rel_path || [[ -n "$rel_path" ]]; do
        [[ -z "$rel_path" ]] && continue
        total=$((total + 1))

        if [[ "$rel_path" == "Configuration.xml" && "$FORCE_CONFIGURATION" == "true" ]]; then
            printf '%s\n' "$rel_path" >> "$kept_file"
            kept=$((kept + 1))
            continue
        fi

        file_path="$config_dir_abs/$rel_path"
        if [[ ! -f "$file_path" ]]; then
            printf '%s\n' "$rel_path" >> "$kept_file"
            kept=$((kept + 1))
            continue
        fi

        cached_hash="${cached_hashes[$rel_path]:-}"
        if [[ -z "$cached_hash" ]]; then
            printf '%s\n' "$rel_path" >> "$kept_file"
            kept=$((kept + 1))
            continue
        fi

        verify_rels["$rel_path"]=1
        printf '%s\n' "$file_path" >> "$verify_paths_file"
        printf '%s\n' "$rel_path" >> "$verify_rel_file"
    done < "$list_file"

    if [[ -s "$verify_paths_file" ]]; then
        batch_sha256_conf_files "$verify_paths_file" "$config_dir_abs" "$hash_results_file"
        while IFS=$'\t' read -r rel_path current_hash; do
            [[ -n "$rel_path" && -n "$current_hash" ]] && current_hashes["$rel_path"]="$current_hash"
        done < "$hash_results_file"

        while IFS= read -r rel_path || [[ -n "$rel_path" ]]; do
            [[ -z "$rel_path" ]] && continue
            [[ -z "${verify_rels[$rel_path]:-}" ]] && continue

            cached_hash="${cached_hashes[$rel_path]}"
            current_hash="${current_hashes[$rel_path]:-}"
            if [[ -n "$current_hash" && "$current_hash" == "$cached_hash" ]]; then
                skipped=$((skipped + 1))
                printf '%s\n' "$rel_path" >> "$skipped_file"
            else
                printf '%s\n' "$rel_path" >> "$kept_file"
                kept=$((kept + 1))
            fi
        done < "$verify_rel_file"
    fi

    mv "$kept_file" "$list_file"
    rm -f "$verify_paths_file" "$verify_rel_file" "$hash_results_file"

    if [[ $skipped -gt 0 ]]; then
        log "INFO" "Кэш conf: пропущено $skipped из $total файлов (останется $kept)"
        # Имена пропущенных файлов — чтобы «тихий пропуск» был виден в отчёте.
        # Неверная запись манифеста самоподдерживается (пропуск → перезапись того же хеша),
        # лечение: SKIP_CONFIGURATION_CACHE=true (см. docs/ai/load-config-to-dev.md).
        local skipped_name skipped_list=""
        while IFS= read -r skipped_name; do
            [[ -z "$skipped_name" ]] && continue
            skipped_list+="${skipped_list:+, }$skipped_name"
        done < <(head -n 10 "$skipped_file")
        [[ -n "$skipped_list" ]] && log "INFO" "Кэш conf, пропущены: $skipped_list$( [[ $skipped -gt 10 ]] && echo ', …' )"
        log_quiet "Кэш: пропущено $skipped неизменённых файлов conf"
    fi
    rm -f "$skipped_file"
}

# Обновить кэш хешей загруженных файлов conf
update_conf_files_cache() {
    local list_file="$1"
    local repo_root="$2"
    local config_dir_abs="$3"

    if [[ "$SKIP_CONFIGURATION_CACHE" == "true" ]]; then
        return 0
    fi

    [[ -s "$list_file" ]] || return 0

    local manifest new_manifest rel_path file_path file_hash
    local -A update_paths=()

    manifest=$(conf_files_cache_manifest_path "$repo_root" "$config_dir_abs")
    mkdir -p "$(dirname "$manifest")"
    new_manifest="${manifest}.tmp.$$"

    while IFS= read -r rel_path || [[ -n "$rel_path" ]]; do
        [[ -n "$rel_path" ]] && update_paths["$rel_path"]=1
    done < "$list_file"

    if [[ -f "$manifest" ]]; then
        while IFS=$'\t' read -r rel_path file_hash; do
            [[ -z "$rel_path" ]] && continue
            [[ -n "${update_paths[$rel_path]:-}" ]] && continue
            printf '%s\t%s\n' "$rel_path" "$file_hash"
        done < "$manifest" > "$new_manifest"
    else
        : > "$new_manifest"
    fi

    local paths_to_hash="${list_file}.hashpaths"
    local hash_results="${list_file}.hashes"
    : > "$paths_to_hash"
    while IFS= read -r rel_path || [[ -n "$rel_path" ]]; do
        [[ -z "$rel_path" ]] && continue
        file_path="$config_dir_abs/$rel_path"
        [[ -f "$file_path" ]] || continue
        printf '%s\n' "$file_path" >> "$paths_to_hash"
    done < "$list_file"

    if [[ -s "$paths_to_hash" ]]; then
        batch_sha256_conf_files "$paths_to_hash" "$config_dir_abs" "$hash_results"
        while IFS=$'\t' read -r rel_path file_hash; do
            [[ -n "$rel_path" && -n "$file_hash" ]] || continue
            printf '%s\t%s\n' "$rel_path" "$file_hash" >> "$new_manifest"
        done < "$hash_results"
    fi
    rm -f "$paths_to_hash" "$hash_results"

    mv "$new_manifest" "$manifest"
    log "INFO" "Кэш хешей conf обновлён: $manifest"
}

# После full-resync: список dirty conf (working-tree) + оба ключа Form/Module.bsl↔Forms/*.xml
# для seed кэша хешей (следующий partial не перезальёт уже загруженное).
build_conf_cache_seed_from_git_dirty() {
    local out_file="$1"
    local file relative_path parent
    local seed_raw="${out_file}.raw"

    : > "$seed_raw"
    # Маркер после -F сброшен → только working-tree (как следующий -C после записи HEAD).
    git_all_changed_paths "" | while IFS= read -r file; do
        [[ -z "$file" ]] && continue
        file="${file#./}"
        case "$file" in
            "$CONFIG_GIT_PREFIX"/*)
                relative_path="${file#"$CONFIG_GIT_PREFIX"/}"
                if [[ -n "$relative_path" && -f "$repo_path/$file" ]]; then
                    printf '%s\n' "$relative_path"
                fi
                ;;
        esac
    done | awk '!seen[$0]++' > "$seed_raw"

    : > "$out_file"
    while IFS= read -r relative_path || [[ -n "$relative_path" ]]; do
        [[ -z "$relative_path" ]] && continue
        printf '%s\n' "$relative_path" >> "$out_file"
        case "$relative_path" in
            */Forms/*/Ext/Form/Module.bsl|CommonForms/*/Ext/Form/Module.bsl)
                parent="${relative_path%/Ext/Form/Module.bsl}.xml"
                if [[ -f "$CONFIG_PATH_ABS/$parent" ]]; then
                    printf '%s\n' "$parent" >> "$out_file"
                fi
                ;;
        esac
    done < "$seed_raw"
    awk '!seen[$0]++' "$out_file" > "${out_file}.uniq" && mv "${out_file}.uniq" "$out_file"
    rm -f "$seed_raw"
}

# Читает строки из файла списка или stdin (-); пропускает пустые и #-комментарии
read_list_file_lines() {
    local list_file="$1"

    filter_list_lines() {
        sed '1s/^\xEF\xBB\xBF//' | while IFS= read -r line || [[ -n "$line" ]]; do
            line="${line#"${line%%[![:space:]]*}"}"
            line="${line%"${line##*[![:space:]]}"}"
            [[ -z "$line" ]] && continue
            [[ "$line" == \#* ]] && continue
            printf '%s\n' "$line"
        done
    }

    if [[ "$list_file" == "-" ]]; then
        filter_list_lines
    else
        if [[ ! -f "$list_file" ]]; then
            log "ERROR" "Файл списка не найден: $list_file"
            exit 1
        fi
        filter_list_lines < "$list_file"
    fi
}

# Классифицирует путь: echo "conf:<относительно conf>" или "ext:<имя расширения>"
classify_explicit_entry() {
    local raw="$1"
    local entry config_base ext_base entry_abs ext_rel first_part

    entry="$raw"
    entry="${entry#"${entry%%[![:space:]]*}"}"
    entry="${entry%"${entry##*[![:space:]]}"}"
    entry="${entry#./}"
    [[ -z "$entry" ]] && return 1

    config_base=$(basename "$CONFIG_PATH_ABS")
    ext_base=$(basename "$EXTENSIONS_PATH_ABS")

    # Абсолютный путь
    if [[ "$entry" = /* || "$entry" =~ ^[A-Za-z]:[/\\] ]]; then
        entry_abs=$(win_to_unix_path "$entry")
        if [[ ! -f "$entry_abs" ]]; then
            log "ERROR" "Файл не найден: $raw"
            return 1
        fi
        if [[ "$entry_abs" == "$CONFIG_PATH_ABS"/* ]]; then
            printf 'conf:%s\n' "${entry_abs#$CONFIG_PATH_ABS/}"
            return 0
        fi
        if [[ -d "$EXTENSIONS_PATH_ABS" && "$entry_abs" == "$EXTENSIONS_PATH_ABS"/* ]]; then
            ext_rel="${entry_abs#$EXTENSIONS_PATH_ABS/}"
            printf 'ext:%s\n' "${ext_rel%%/*}"
            return 0
        fi
        log "ERROR" "Путь вне $CONFIG_PATH/ и $EXTENSIONS_PATH/: $raw"
        return 1
    fi

    # Префикс git-пути расширений
    if [[ -n "$EXTENSIONS_GIT_PREFIX" && "$entry" == "$EXTENSIONS_GIT_PREFIX"/* ]]; then
        ext_rel="${entry#"$EXTENSIONS_GIT_PREFIX"/}"
        first_part="${ext_rel%%/*}"
        if [[ -z "$first_part" || ! -f "$EXTENSIONS_PATH_ABS/$ext_rel" ]]; then
            log "ERROR" "Файл расширения не найден: $raw"
            return 1
        fi
        printf 'ext:%s\n' "$first_part"
        return 0
    fi

    # Префикс git-пути conf
    if [[ -n "$CONFIG_GIT_PREFIX" && "$entry" == "$CONFIG_GIT_PREFIX"/* ]]; then
        entry="${entry#"$CONFIG_GIT_PREFIX"/}"
        if [[ ! -f "$CONFIG_PATH_ABS/$entry" ]]; then
            log "ERROR" "Файл conf не найден: $raw"
            return 1
        fi
        printf 'conf:%s\n' "$entry"
        return 0
    fi

    # Префикс basename каталога (cfe.xml/..., conf/...)
    if [[ -d "$EXTENSIONS_PATH_ABS" && "$entry" == "$ext_base"/* ]]; then
        ext_rel="${entry#"$ext_base"/}"
        first_part="${ext_rel%%/*}"
        if [[ -z "$first_part" || ! -f "$EXTENSIONS_PATH_ABS/$ext_rel" ]]; then
            log "ERROR" "Файл расширения не найден: $raw"
            return 1
        fi
        printf 'ext:%s\n' "$first_part"
        return 0
    fi

    if [[ "$entry" == "$config_base"/* ]]; then
        entry="${entry#"$config_base"/}"
        if [[ ! -f "$CONFIG_PATH_ABS/$entry" ]]; then
            log "ERROR" "Файл conf не найден: $raw"
            return 1
        fi
        printf 'conf:%s\n' "$entry"
        return 0
    fi

    # Относительный путь без префикса — сначала conf
    if [[ -f "$CONFIG_PATH_ABS/$entry" ]]; then
        printf 'conf:%s\n' "$entry"
        return 0
    fi

    # Путь вида <Расширение>/... без префикса cfe.xml
    if [[ -d "$EXTENSIONS_PATH_ABS" ]]; then
        first_part="${entry%%/*}"
        if [[ -n "$first_part" && -d "$EXTENSIONS_PATH_ABS/$first_part" && -f "$EXTENSIONS_PATH_ABS/$entry" ]]; then
            printf 'ext:%s\n' "$first_part"
            return 0
        fi
    fi

    log "ERROR" "Файл не найден или путь неоднозначен: $raw"
    return 1
}

discover_changed_files_from_git() {
    local marker_sha marker_short
    resolve_loaded_marker
    marker_sha="$RESOLVED_LOAD_MARKER"
    COMMITTED_CHANGES_PRESENT=false
    if committed_range_has_changes "$marker_sha"; then
        COMMITTED_CHANGES_PRESENT=true
        marker_short="${marker_sha:0:8}"
        log "INFO" "Committed-изменения с маркера ${marker_short}..HEAD"
    elif [[ -n "$marker_sha" ]]; then
        marker_short="${marker_sha:0:8}"
        log "INFO" "Нет committed-изменений с маркера ${marker_short}..HEAD"
    else
        log "INFO" "Маркер загрузки отсутствует — только working-tree"
    fi

    timing_mark "git: diff/ls-files conf"
    git_all_changed_paths "$marker_sha" | while IFS= read -r file; do
        [[ -z "$file" ]] && continue
        file="${file#./}"
        case "$file" in
            "$CONFIG_GIT_PREFIX"/*)
                relative_path="${file#"$CONFIG_GIT_PREFIX"/}"
                if [[ -n "$relative_path" && -f "$repo_path/$file" ]]; then
                    printf '%s\n' "$relative_path"
                fi
                ;;
        esac
    done | awk '!seen[$0]++' > temp_changed_files.txt
    conf_list_lines=$(wc -l < temp_changed_files.txt | tr -d ' ')
    timing_mark "git: список conf (${conf_list_lines} в списке)"

    if [[ "$SKIP_EXTENSIONS" == "true" ]]; then
        : > temp_changed_extensions.txt
    elif [[ -d "$EXTENSIONS_PATH_ABS" ]]; then
        timing_mark "git: diff/ls-files расширения"
        git_all_changed_paths "$marker_sha" | while IFS= read -r file; do
            [[ -z "$file" ]] && continue
            file="${file#./}"
            case "$file" in
                "$EXTENSIONS_GIT_PREFIX"/*)
                    ext_relative="${file#"$EXTENSIONS_GIT_PREFIX"/}"
                    ext_name="${ext_relative%%/*}"
                    if [[ -n "$ext_name" && -d "$repo_path/$EXTENSIONS_GIT_PREFIX/$ext_name" ]]; then
                        printf '%s\n' "$ext_name"
                    fi
                    ;;
            esac
        done | awk '!seen[$0]++' > temp_changed_extensions.txt
        ext_list_lines=$(wc -l < temp_changed_extensions.txt | tr -d ' ')
        timing_mark "git: список расширений (${ext_list_lines} в списке)"
    else
        : > temp_changed_extensions.txt
    fi
}

discover_changed_files_from_list() {
    local list_file="$1"
    local line classified kind value

    rm -f temp_changed_files.txt temp_changed_extensions.txt
    : > temp_changed_files.txt
    : > temp_changed_extensions.txt

    timing_mark "явный список: чтение $list_file"
    while IFS= read -r line; do
        [[ -z "$line" ]] && continue
        if ! classified=$(classify_explicit_entry "$line"); then
            exit 1
        fi
        kind="${classified%%:*}"
        value="${classified#*:}"
        case "$kind" in
            conf)
                printf '%s\n' "$value" >> temp_changed_files.txt
                ;;
            ext)
                if [[ "$SKIP_EXTENSIONS" != "true" ]]; then
                    printf '%s\n' "$value" >> temp_changed_extensions.txt
                fi
                ;;
        esac
    done < <(read_list_file_lines "$list_file")

    awk '!seen[$0]++' temp_changed_files.txt > temp_changed_files.txt.tmp && mv temp_changed_files.txt.tmp temp_changed_files.txt
    awk '!seen[$0]++' temp_changed_extensions.txt > temp_changed_extensions.txt.tmp && mv temp_changed_extensions.txt.tmp temp_changed_extensions.txt

    conf_list_lines=$(wc -l < temp_changed_files.txt | tr -d ' ')
    ext_list_lines=$(wc -l < temp_changed_extensions.txt | tr -d ' ')
    timing_mark "явный список: conf (${conf_list_lines}), расширений (${ext_list_lines})"
}

# Загрузка настроек из .env (повторный source — если файл появился позже; иначе уже .env.example)
if [[ -f ".env" ]]; then
    log "INFO" "Загрузка настроек из файла .env"
    # shellcheck disable=SC1091
    source ".env"
fi

# Настройки по умолчанию (если не установлены в .env или переменных окружения)
CONFIG_PATH="${CONFIG_PATH:-conf}"
EXTENSIONS_PATH="${EXTENSIONS_PATH:-cfe.xml}"
GIT_PATH="${GIT_PATH:-.}"
OUTPUT_FILE="changed_files.txt"  # Фиксированное имя файла
LINT_OUTPUT_FILE="xml_lint_files.txt"  # Список целей preflight-линта (--list-file), в .tmp/
IB_CONNECTION="${IB_CONNECTION:-"/F\"C:/base/proj\""}"
DESIGNER_PATH="${DESIGNER_PATH:-$(resolve_designer_default)}"
AUTO_CLOSE_DESIGNER="${AUTO_CLOSE_DESIGNER:-false}"  # Автоматически закрывать конфигуратор
AUTO_UNSUPPORT_OBJECTS="${AUTO_UNSUPPORT_OBJECTS:-false}"
UPDATE_DB="${UPDATE_DB:-false}"
# Авто-retry UpdateDB при конфликте сеансов (HTTP-клиенты / исключительная блокировка).
# true по умолчанию, НО на базе автономного сервера (IBSRV_PID_FILE) — false:
# -SessionTerminate force роняет ibsrv.exe в mdmp (04.11.2026).
# «Не задано» проверяем через `-z "${VAR:-}"`: `${VAR+set}` считает явным значением
# и ПУСТУЮ строку (`UPDATE_DB_FORCE_SESSIONS=` из .env) → на ibsrv это давало
# ровно тот force, из-за которого падает mdmp.
if [[ -z "${UPDATE_DB_FORCE_SESSIONS:-}" && -n "${IBSRV_PID_FILE:-}" ]]; then
    UPDATE_DB_FORCE_SESSIONS="false"
fi
UPDATE_DB_FORCE_SESSIONS="${UPDATE_DB_FORCE_SESSIONS:-true}"
# Preflight линтера метаданных потребителя (объект «не в формате дампа» → mdmp/вис).
XML_LINT="${XML_LINT:-true}"
METADATA_LINT_PY="${METADATA_LINT_PY:-}"
REOPEN_DESIGNER_AFTER_LOAD="${REOPEN_DESIGNER_AFTER_LOAD:-false}"
AUTO_CLOSE_CLIENT="${AUTO_CLOSE_CLIENT:-false}"
REOPEN_CLIENT_AFTER_LOAD="${REOPEN_CLIENT_AFTER_LOAD:-false}"
CLIENT_LAUNCH_KEYS="${CLIENT_LAUNCH_KEYS:-}"
APACHE_SERVICE_NAME="${APACHE_SERVICE_NAME:-}"  # Пусто = не управлять Apache
SKIP_CONFIGURATION_CACHE="${SKIP_CONFIGURATION_CACHE:-false}"
FORCE_CONFIGURATION="${FORCE_CONFIGURATION:-false}"
SKIP_EXTENSIONS="${SKIP_EXTENSIONS:-false}"
LOAD_ENGINE="${LOAD_ENGINE:-designer}"   # designer (1cv8.exe CONFIG) | ibcmd
IBCMD_PATH="${IBCMD_PATH:-}"             # пусто = рядом с DESIGNER_PATH
IBCMD_NO_CHECK="${IBCMD_NO_CHECK:-false}"  # true — --no-check у import files (быстро, без проверки метаданных)
# Каталог данных сервера ibcmd (--data): пусто = <корень>/.tmp/ibcmd-data (свой на воркспейс),
# shared = общий каталог учётки. См. ibcmd_data_args: общий каталог = межпроектный мьютекс.
IBCMD_DATA="${IBCMD_DATA:-}"
IBCMD_DATA_ARGS=""
LIST_FILE=""
RESET_LOAD_MARKER="${RESET_LOAD_MARKER:-false}"
FULL_RESYNC="${FULL_RESYNC:-false}"   # полная загрузка conf/ целиком (без partial) + reset-marker
FORCE_PARTIAL="${FORCE_PARTIAL:-false}"
LOAD_HIDE_FILES="${LOAD_HIDE_FILES:-}"
RESOLVED_LOAD_MARKER=""
COMMITTED_CHANGES_PRESENT=false
IB_LOAD_STRICT="${IB_LOAD_STRICT:-false}"               # true — защиты 1/2 → жёсткий отказ вместо WARN
IB_LOAD_FROM_WORKTREE="${IB_LOAD_FROM_WORKTREE:-false}" # true — осознанно грузим из ворктри (гасит защиту 1)
IB_LOAD_DROP_DESIGNER_SESSIONS="${IB_LOAD_DROP_DESIGNER_SESSIONS:-false}" # true — снимать висячие сеансы «Конфигуратор» сами
IB_LOAD_ALLOW_RIGHTS_XML="${IB_LOAD_ALLOW_RIGHTS_XML:-false}"       # true — аварийно разрешить partial Rights.xml

# Парсинг аргументов командной строки
while [[ $# -gt 0 ]]; do
    case $1 in
        -c|--config-path)
            CONFIG_PATH="$2"
            shift 2
            ;;
        -e|--extensions-path)
            EXTENSIONS_PATH="$2"
            shift 2
            ;;
        -g|--git-path)
            GIT_PATH="$2"
            shift 2
            ;;
        -i|--ib-connection)
            IB_CONNECTION="$2"
            shift 2
            ;;
        -d|--designer-path)
            DESIGNER_PATH="$2"
            shift 2
            ;;
        -n|--no-close)
            AUTO_CLOSE_DESIGNER="false"
            shift
            ;;
        --allow-close-designer)
            AUTO_CLOSE_DESIGNER="true"
            shift
            ;;
        -H|--human-mode)
            REOPEN_DESIGNER_AFTER_LOAD="true"
            VERBOSE=true
            shift
            ;;
        -C|--open-client)
            UPDATE_DB="true"
            REOPEN_CLIENT_AFTER_LOAD="true"
            VERBOSE=true
            shift
            ;;
        --client-keys)
            CLIENT_LAUNCH_KEYS="${2:-}"
            if [[ -z "$CLIENT_LAUNCH_KEYS" ]]; then
                log "ERROR" "--client-keys требует строку ключей запуска клиента"
                exit 1
            fi
            shift 2
            ;;
        --refresh-variants)
            UPDATE_DB="true"
            REOPEN_CLIENT_AFTER_LOAD="true"
            CLIENT_LAUNCH_KEYS='/C"ЗапуститьОбновлениеИнформационнойБазы" /DisableStartupDialogs /DisableStartupMessages'
            VERBOSE=true
            shift
            ;;
        -u|--auto-unsupport)
            AUTO_UNSUPPORT_OBJECTS="true"
            shift
            ;;
        -U|--update-db)
            UPDATE_DB="true"
            shift
            ;;
        --force-sessions)
            UPDATE_DB_FORCE_SESSIONS="true"
            shift
            ;;
        --no-force-sessions)
            UPDATE_DB_FORCE_SESSIONS="false"
            shift
            ;;
        --no-xml-lint)
            XML_LINT="false"
            shift
            ;;
        --drop-designer-sessions)
            IB_LOAD_DROP_DESIGNER_SESSIONS="true"
            shift
            ;;
        --reopen-designer)
            REOPEN_DESIGNER_AFTER_LOAD="true"
            shift
            ;;
        --force-configuration)
            FORCE_CONFIGURATION="true"
            shift
            ;;
        --list-file)
            LIST_FILE="$2"
            shift 2
            ;;
        --no-extensions)
            SKIP_EXTENSIONS="true"
            shift
            ;;
        --reset-marker)
            RESET_LOAD_MARKER="true"
            shift
            ;;
        --force-partial)
            FORCE_PARTIAL="true"
            shift
            ;;
        -F|--full-resync)
            FULL_RESYNC="true"
            RESET_LOAD_MARKER="true"
            UPDATE_DB="true"
            shift
            ;;
        --engine)
            LOAD_ENGINE="$2"
            shift 2
            ;;
        --ibcmd)
            LOAD_ENGINE="ibcmd"
            shift
            ;;
        --ibcmd-path)
            IBCMD_PATH="$2"
            shift 2
            ;;
        --ibcmd-data)
            IBCMD_DATA="$2"
            shift 2
            ;;
        --ibcmd-no-check)
            IBCMD_NO_CHECK="true"
            shift
            ;;
        --verbose)
            VERBOSE=true
            shift
            ;;
        -h|--help)
            echo "Использование: $0 [ОПЦИИ]"
            echo ""
            echo "Опции:"
            echo "  -c, --config-path PATH      Путь к папке conf (по умолчанию: conf)"
            echo "  -e, --extensions-path PATH  Путь к папке расширений (по умолчанию: cfe.xml)"
            echo "  -g, --git-path PATH         Путь к git репозиторию (по умолчанию: .)"
            echo "  -i, --ib-connection CONN    Строка подключения к ИБ (по умолчанию: /F\"C:/base/proj\")"
            echo "  -d, --designer-path PATH    Путь к 1cv8.exe (по умолчанию: DESIGNER_PATH из .env / .env.example)"
            echo "  -n, --no-close              Запретить автозакрытие конфигуратора"
            echo "      --allow-close-designer  Явно разрешить автозакрытие конфигуратора (единственный способ)"
            echo "  -H, --human-mode            Подробный лог + переоткрыть конфигуратор после загрузки"
            echo "                              (файловая ИБ за локальным узлом → designer по /F, узел не нужен)"
            echo "  -C, --open-client           Загрузить, обновить БД и открыть тонкий клиент (1cv8c.exe)"
            echo "                              (закрытие процессов не включает — только --allow-close-designer/AUTO_CLOSE_CLIENT)"
            echo "      --client-keys KEYS      Дополнительные ключи запуска клиента (строка целиком)"
            echo "      --refresh-variants      Актуализировать варианты отчётов (ключ БСП ЗапуститьОбновлениеИнформационнойБазы);"
            echo "                              автозакрытие процессов не включает"
            echo "  -u, --auto-unsupport        Автоматически снимать с поддержки загружаемые объекты"
            echo "  -U, --update-db             Обновить конфигурацию базы данных после загрузки"
            echo "      --reopen-designer       Открыть конфигуратор после загрузки"
            echo "                              (на файловой ИБ узел ibsrv/зависший ibcmd глушатся,"
            echo "                              /S на локальный узел → /F\"<IBSRV_DB_PATH>\")"
            echo "      --force-configuration   Всегда загружать Configuration.xml (игнорировать кэш для этого файла)"
            echo "      --list-file PATH        Фолбэк: явный список (заменяет git); PATH=- для stdin"
            echo "      --no-extensions         Загружать только conf, без расширений (cfe.xml)"
            echo "      --reset-marker          Сбросить маркер HEAD последней загрузки committed-изменений"
            echo "      --force-partial         Форсировать --partial даже при Configuration.xml в списке"
            echo "  -F, --full-resync           Полная загрузка conf/ целиком (без partial) + reset-marker + авто-UpdateDBCfg"
            echo "      --engine ENGINE         Движок загрузки: designer (по умолчанию) | ibcmd"
            echo "      --ibcmd                 Сокращение для --engine ibcmd"
            echo "      --ibcmd-path PATH       Путь к ibcmd.exe (по умолчанию рядом с DESIGNER_PATH)"
            echo "      --ibcmd-no-check        ibcmd: --no-check у import files (быстро, без проверки метаданных)"
            echo "      --force-sessions        При ошибке UpdateDB из-за конфликта сеансов (HTTP-клиенты второй публикации /"
            echo "                              исключительная блокировка, активные сеансы) повторить с -Dynamic- -SessionTerminate force"
            echo "      --no-force-sessions     Запретить принудительное завершение сеансов (переопределяет UPDATE_DB_FORCE_SESSIONS)"
            echo "      --no-xml-lint           Не проверять XML метаданных перед импортом (preflight линтера по XML дельты"
            echo "                              conf/ и каталогам изменённых расширений)"
            echo "      --drop-designer-sessions  Снять висячие сеансы «Конфигуратор» в ИБ (ibcmd session terminate;"
            echo "                              узел не перезапускается). Иначе при таком сеансе — отказ с подсказкой"
            echo "      --verbose               Подробный вывод (по умолчанию краткий; -H/-C — подробный)"
            echo "  -h, --help                  Показать эту справку"
            echo ""
            echo "Переменные окружения:"
            echo "  CONFIG_PATH               Путь к папке основной конфигурации"
            echo "  EXTENSIONS_PATH           Путь к папке расширений"
            echo "  GIT_PATH                  Путь к git репозиторию"
            echo "  IB_CONNECTION             Строка подключения к ИБ"
            echo "  DESIGNER_PATH             Путь к 1cv8.exe"
            echo "  AUTO_CLOSE_DESIGNER       Автоматически закрывать конфигуратор"
            echo "  AUTO_UNSUPPORT_OBJECTS    Автоматически снимать с поддержки загружаемые объекты"
            echo "  PARENT_CONFIG_PY          Путь к parent_config.py для preflight (default: scripts/ потребителя, иначе kit)"
            echo "  UPDATE_DB                 Обновить конфигурацию базы данных после загрузки"
            echo "  UPDATE_DB_FORCE_SESSIONS  true (default; false при IBSRV_PID_FILE) — авто-retry UpdateDB с -Dynamic- -SessionTerminate force"
            echo "                            при активных сеансах / исключительной блокировке ИБ; false — не завершать сеансы."
            echo "                            Пустое значение = не задано (на ibsrv всё равно false)"
            echo "  XML_LINT                  true (default) — preflight линтера XML: дельта conf/ + каталоги изменённых расширений,"
            echo "                            список — файлом (--list-file); стоп только на коде 1, коды 2/3/4 — WARN"
            echo "  METADATA_LINT_PY          Путь к check.py линтера (по умолчанию <корень>/tools/metadata-xml-lint/check.py)"
            echo "  REOPEN_DESIGNER_AFTER_LOAD Открывать конфигуратор после загрузки"
            echo "  APACHE_SERVICE_NAME       Имя службы Apache для остановки/запуска при UPDATE_DB"
            echo "                            (пусто = не управлять; пример: Apache2.4)"
            echo "  SKIP_CONFIGURATION_CACHE  true — не пропускать и не обновлять кэш хешей conf"
            echo "  FORCE_CONFIGURATION       true — то же, что --force-configuration (только Configuration.xml)"
            echo "  SKIP_EXTENSIONS           true — то же, что --no-extensions"
            echo "  RESET_LOAD_MARKER         true — то же, что --reset-marker"
            echo "  FORCE_PARTIAL             true — то же, что --force-partial (оставить --partial при Configuration.xml)"
            echo "  FULL_RESYNC               true — то же, что --full-resync"
            echo "  LOAD_HIDE_FILES           «;»-список путей (спрятать на время LoadConfigFromFiles)"
            echo "  LOAD_ENGINE               designer | ibcmd (по умолчанию designer)"
            echo "  IBCMD_PATH                Путь к ibcmd.exe (по умолчанию рядом с DESIGNER_PATH)"
            echo "  IBCMD_NO_CHECK            true — то же, что --ibcmd-no-check"
            echo "  IBCMD_DATA                Каталог данных сервера ibcmd (--data). Пусто = <воркспейс>/.tmp/ibcmd-data;"
            echo "                            shared = общий каталог учётки (загрузки всех проектов сериализуются," 
            echo "                            второй ibcmd падает с «Ошибка блокировки каталога данных сервера»)"
            echo "  --ibcmd-data PATH|shared  то же, что IBCMD_DATA (сильнее .env)"
            echo "  IBCMD_DBMS/IBCMD_DB_SERVER/IBCMD_DB_NAME/IBCMD_DB_USER/IBCMD_DB_PWD"
            echo "                            Параметры серверной ИБ для движка ibcmd (для /S подключений)"
            echo "  LOAD_VERBOSE              true — то же, что --verbose"
            echo "  LOG_FILE_LIST_THRESHOLD   Порог поименного вывода в -H/-C/--verbose (default: 100)"
            echo "  IB_LOAD_STRICT            true — защиты ворктри/чужой грязи conf/ → отказ (exit) вместо WARN"
            echo "  IB_LOAD_FROM_WORKTREE     true — осознанно разрешить загрузку из ворктри"
            echo "  IB_LOAD_DROP_DESIGNER_SESSIONS  true — то же, что --drop-designer-sessions"
            echo "  IB_LOAD_ALLOW_RIGHTS_XML    true — аварийно разрешить partial Ext/Rights.xml"
            echo "  AUTO_CLOSE_CLIENT         true — автозакрытие тонкого клиента (только явно)"
            echo ""
            echo "Журнал загрузок: .tmp/load-history.jsonl (append-only JSONL — движок/флаги,"
            echo "время, exit-код, поколение конфигурации, сеансы, причина остановки)"
            exit 0
            ;;
        *)
            log "ERROR" "Неизвестный параметр: $1"
            echo "Используйте $0 --help для справки"
            exit 1
            ;;
    esac
done

if [[ "$REOPEN_DESIGNER_AFTER_LOAD" == "true" && "$REOPEN_CLIENT_AFTER_LOAD" == "true" ]]; then
    log "ERROR" "Нельзя одновременно использовать -H (--human-mode) и -C (--open-client)"
    exit 1
fi

# Журнал загрузок пишется на любом выходе после парсинга аргументов
# (запись — в load_history_write из cleanup_temp_files / финального вызова).
trap '_LOAD_EXIT_CODE=$?; cleanup_temp_files' EXIT

# Linux-слот: путь 1cv8 из платформы, если в .env остался Windows-путь
if [[ "${PROJECT_OS}" == "linux" ]]; then
    _designer_unix=$(win_to_unix_path "$DESIGNER_PATH")
    if [[ ! -x "$_designer_unix" ]]; then
        _linux_default=$(resolve_designer_default)
        if [[ -n "$_linux_default" && -x "$_linux_default" ]]; then
            DESIGNER_PATH="$_linux_default"
            log "INFO" "DESIGNER_PATH (Linux): $DESIGNER_PATH"
        fi
    fi
fi

ib_config_auth_suffix
normalize_ib_connection_linux

# -H на файловой ИБ за локальным узлом ibsrv: движок ibcmd требует живой узел,
# а финал -H всё равно гасит узел и открывает конфигуратор на /F — сразу идём
# конфигуратором по /F, поднимать узел не нужно (мёртвый PID ≠ отказ).
if [[ "$REOPEN_DESIGNER_AFTER_LOAD" == "true" && "$LOAD_ENGINE" == "ibcmd" \
      && -n "${IBSRV_PID_FILE:-}" && -n "${IBSRV_DB_PATH:-}" && -n "${IBSRV_NAME:-}" \
      && "$IB_CONNECTION" == *"$IBSRV_NAME"* ]]; then
    LOAD_ENGINE="designer"
    IB_CONNECTION="/F\"$(unix_to_win_path "$(win_to_unix_path "$IBSRV_DB_PATH")")\""
    log "INFO" "-H: файловая ИБ за узлом ibsrv — движок designer по $IB_CONNECTION (узел не нужен)"
fi

# Полный путь к 1cv8 (до LoadConfigFromFiles / UpdateDBCfg / -H/-C)
if [[ "${PROJECT_OS}" == "linux" ]]; then
    DESIGNER_CMD="$DESIGNER_PATH"
else
    DESIGNER_PATH=$(unix_to_win_path "$DESIGNER_PATH")
    DESIGNER_CMD="$DESIGNER_PATH"
fi

if [[ ! -x "$DESIGNER_CMD" && ! -f "$DESIGNER_CMD" ]]; then
    log "ERROR" "1С:Предприятие не найден по пути: $DESIGNER_PATH"
    log "ERROR" "Укажите DESIGNER_PATH в .env или опцию -d"
    exit 1
fi

# Движок загрузки: designer (1cv8.exe CONFIG) или ibcmd
if [[ "$LOAD_ENGINE" != "designer" && "$LOAD_ENGINE" != "ibcmd" ]]; then
    log "ERROR" "Неизвестный движок: $LOAD_ENGINE (допустимо: designer | ibcmd)"
    exit 1
fi

if [[ "$LOAD_ENGINE" == "ibcmd" ]]; then
    [[ -z "$IBCMD_PATH" ]] && IBCMD_PATH=$(resolve_ibcmd_default)
    if [[ "${PROJECT_OS}" == "linux" ]]; then
        IBCMD_CMD="$IBCMD_PATH"
    else
        IBCMD_CMD=$(unix_to_win_path "$(win_to_unix_path "$IBCMD_PATH")")
    fi
    if [[ ! -x "$IBCMD_CMD" && ! -f "$IBCMD_CMD" ]]; then
        log "ERROR" "ibcmd не найден по пути: $IBCMD_PATH"
        log "ERROR" "Укажите IBCMD_PATH в .env или опцию --ibcmd-path"
        exit 1
    fi
    if ! build_ibcmd_db_args; then
        exit 1
    fi
    if ! ibcmd_data_args; then
        exit 1
    fi
    build_ibcmd_auth
    log "INFO" "Движок загрузки: ibcmd ($IBCMD_CMD)"
fi

# Начало выполнения
log "INFO" "Начало выполнения скрипта загрузки измененных файлов"
timing_reset
timing_mark "старт"

# Проверяем наличие необходимых команд
check_command git

# Преобразуем пути
CONFIG_PATH=$(win_to_unix_path "$CONFIG_PATH")
EXTENSIONS_PATH=$(win_to_unix_path "$EXTENSIONS_PATH")
GIT_PATH=$(win_to_unix_path "$GIT_PATH")

# Переходим в директорию репозитория
if [[ ! -d "$GIT_PATH" ]]; then
    log "ERROR" "Директория git репозитория не найдена: $GIT_PATH"
    exit 1
fi

cd "$GIT_PATH" || {
    log "ERROR" "Не удалось перейти в директорию: $GIT_PATH"
    exit 1
}

log "INFO" "Рабочая директория: $(pwd)"

# Получаем изменения в основной конфигурации и расширениях
if [[ -n "$LIST_FILE" ]]; then
    log "INFO" "Фолбэк: явный список (--list-file $LIST_FILE), git-discovery отключён"
else
    log "INFO" "Получение списка изменений из git..."
fi

# Очищаем временные файлы
rm -f temp_changed_files.txt temp_changed_extensions.txt

# Получаем полный путь к репозиторию
repo_path=$(git rev-parse --show-toplevel 2>/dev/null)
if [[ -z "$repo_path" ]]; then
    repo_path=$(pwd)
fi

# Ранний EXIT-trap: temp-файлы не остаются даже при exit до основного trap.
trap '_LOAD_EXIT_CODE=$?; cleanup_temp_files' EXIT

# Нормализация пути основной конфигурации
if [[ "$CONFIG_PATH" = /* || "$CONFIG_PATH" =~ ^[A-Za-z]:/ ]]; then
    CONFIG_PATH_ABS="$CONFIG_PATH"
else
    CONFIG_PATH_ABS="$repo_path/$CONFIG_PATH"
fi
CONFIG_PATH_ABS=$(win_to_unix_path "$CONFIG_PATH_ABS")

if [[ ! -d "$CONFIG_PATH_ABS" ]]; then
    log "ERROR" "Папка конфигурации не найдена: $CONFIG_PATH_ABS"
    exit 1
fi

if [[ "$CONFIG_PATH_ABS" != "$repo_path"* ]]; then
    log "ERROR" "Папка конфигурации должна находиться внутри git-репозитория: $CONFIG_PATH_ABS"
    exit 1
fi

CONFIG_GIT_PREFIX="${CONFIG_PATH_ABS#$repo_path/}"
CONFIG_GIT_PREFIX="${CONFIG_GIT_PREFIX#/}"
CONFIG_GIT_PREFIX="${CONFIG_GIT_PREFIX%/}"

# Нормализация пути расширений
if [[ "$EXTENSIONS_PATH" = /* || "$EXTENSIONS_PATH" =~ ^[A-Za-z]:/ ]]; then
    EXTENSIONS_PATH_ABS="$EXTENSIONS_PATH"
else
    EXTENSIONS_PATH_ABS="$repo_path/$EXTENSIONS_PATH"
fi
EXTENSIONS_PATH_ABS=$(win_to_unix_path "$EXTENSIONS_PATH_ABS")

EXTENSIONS_GIT_PREFIX="${EXTENSIONS_PATH_ABS#$repo_path/}"
EXTENSIONS_GIT_PREFIX="${EXTENSIONS_GIT_PREFIX#/}"
EXTENSIONS_GIT_PREFIX="${EXTENSIONS_GIT_PREFIX%/}"

timing_mark "подготовка (cd, пути)"

if [[ "$RESET_LOAD_MARKER" == "true" ]]; then
    rm -f "$(loaded_marker_path "$repo_path")" 2>/dev/null || true
    log "INFO" "Маркер загрузки сброшен (--reset-marker)"
    if [[ "$FULL_RESYNC" != "true" ]] && head_is_merge; then
        log "WARN" "--reset-marker при merge не заменяет -F: при чистом дереве без fallback"
        log "WARN" "был бы пустой список. Ниже маркер выводится из HEAD^1."
    fi
fi

if [[ "$FULL_RESYNC" != "true" && -z "$LIST_FILE" ]]; then
    restore_missing_worktree_from_index "$CONFIG_GIT_PREFIX" || exit 21
    if [[ "$SKIP_EXTENSIONS" != "true" && -n "$EXTENSIONS_GIT_PREFIX" ]]; then
        restore_missing_worktree_from_index "$EXTENSIONS_GIT_PREFIX" || exit 21
    fi
fi

if [[ "$FULL_RESYNC" == "true" ]]; then
    log "INFO" "Режим --full-resync: полная загрузка $CONFIG_PATH/ целиком (без partial), git-discovery отключён"
    : > temp_changed_files.txt
elif [[ -n "$LIST_FILE" ]]; then
    discover_changed_files_from_list "$LIST_FILE"
else
    discover_changed_files_from_git
    warn_if_merge_in_range "${RESOLVED_LOAD_MARKER:-}"
    warn_merge_changeset_load "${RESOLVED_LOAD_MARKER:-}"
fi

if [[ "$SKIP_EXTENSIONS" == "true" ]]; then
    : > temp_changed_extensions.txt
    log "INFO" "Режим --no-extensions: расширения ($EXTENSIONS_PATH/) не загружаются"
fi

# При full-resync грузим все расширения целиком (список = все каталоги cfe.xml/)
if [[ "$FULL_RESYNC" == "true" && "$SKIP_EXTENSIONS" != "true" && -d "$EXTENSIONS_PATH_ABS" ]]; then
    : > temp_changed_extensions.txt
    for d in "$EXTENSIONS_PATH_ABS"/*/; do
        [[ -d "$d" ]] || continue
        printf '%s\n' "$(basename "$d")" >> temp_changed_extensions.txt
    done
    ext_count=$(wc -l < temp_changed_extensions.txt | tr -d ' ')
    log "INFO" "Full-resync: все расширения ($ext_count шт.)"
fi

conf_list_before_cache=0
: > temp_rewritten_form_modules.txt
if [[ -s temp_changed_files.txt ]]; then
    timing_mark "rewrite Form/Module.bsl → Forms/*.xml"
    rewrite_form_module_paths_in_list temp_changed_files.txt temp_forced_form_metas.txt temp_rewritten_form_modules.txt
    conf_list_before_cache=$(wc -l < temp_changed_files.txt | tr -d ' ')
    timing_mark "фильтр кэша conf"
    filter_unchanged_conf_files temp_changed_files.txt "$repo_path" "$CONFIG_PATH_ABS"
    readd_forced_conf_paths temp_changed_files.txt temp_forced_form_metas.txt "$repo_path" "$CONFIG_PATH_ABS"
    conf_list_lines=$(wc -l < temp_changed_files.txt | tr -d ' ')
    timing_mark "после фильтра conf (${conf_list_lines} в списке)"
fi
rm -f temp_forced_form_metas.txt

has_conf_changes="false"
has_extension_changes="false"
if [[ "$FULL_RESYNC" == "true" ]]; then
    has_conf_changes="true"
fi
if [[ -s temp_changed_files.txt ]]; then
    has_conf_changes="true"
fi
if [[ -s temp_changed_extensions.txt ]]; then
    has_extension_changes="true"
fi

nothing_to_load="false"
if [[ "$has_conf_changes" == "false" && "$has_extension_changes" == "false" ]]; then
    nothing_to_load="true"
    if [[ "$conf_list_before_cache" -gt 0 ]]; then
        log "WARN" "Нет файлов к загрузке: все $conf_list_before_cache файлов conf пропущены кэшем (содержимое не изменилось)"
        log_quiet "Загрузка пропущена: кэш conf, 0 файлов к загрузке"
    elif [[ -n "$LIST_FILE" ]]; then
        if [[ "$SKIP_EXTENSIONS" == "true" ]]; then
            log "WARN" "Явный список пуст или не содержит валидных путей в $CONFIG_PATH/"
        else
            log "WARN" "Явный список пуст или не содержит валидных путей в $CONFIG_PATH/ и $EXTENSIONS_PATH/"
        fi
    elif [[ "$SKIP_EXTENSIONS" == "true" ]]; then
        log "WARN" "Изменений в папке $CONFIG_PATH/ не найдено (--no-extensions)"
    else
        log "WARN" "Изменений в папках $CONFIG_PATH/ и $EXTENSIONS_PATH/ не найдено"
    fi
    timing_mark "изменений нет"
    if [[ "${conf_list_before_cache:-0}" -eq 0 ]]; then
        abort_empty_load_after_merge "${RESOLVED_LOAD_MARKER:-}" || {
            LOAD_HISTORY_REASON="пустая загрузка после merge (exit 21)"
            rm -f temp_changed_files.txt temp_changed_extensions.txt
            exit 21
        }
    fi
    if [[ "$REOPEN_CLIENT_AFTER_LOAD" != "true" && "$REOPEN_DESIGNER_AFTER_LOAD" != "true" && "$UPDATE_DB" != "true" ]]; then
        timing_summary "conf: 0 файлов | расширения: 0"
        LOAD_HISTORY_REASON="нечего грузить"
        rm -f temp_changed_files.txt temp_changed_extensions.txt
        exit 0
    fi
    if [[ "$UPDATE_DB" == "true" ]]; then
        log "INFO" "Загрузка пропущена; продолжаем для UpdateDB (-U/-C)"
    else
        log "INFO" "Загрузка пропущена; продолжаем для -H/-C (запуск конфигуратора/клиента)"
    fi
fi

file_count=0
ext_count=0
if [[ "$nothing_to_load" != "true" ]]; then
    if [[ "$has_conf_changes" == "true" ]]; then
    if [[ "$FULL_RESYNC" != "true" ]]; then
    file_count=$(wc -l < temp_changed_files.txt)
    log "INFO" "Найдено $file_count измененных файлов в $CONFIG_PATH/"

    # Создаем итоговый файл со списком измененных файлов в UTF-8 with BOM (только основная конфигурация).
    # Пишем во временный каталог потребителя (.tmp/, рядом с логом загрузки) и снимаем
    # на любом выходе через EXIT-trap — артефакт не остаётся в корне репозитория.
    mkdir -p "$repo_path/.tmp"
    full_output_file="$repo_path/.tmp/$OUTPUT_FILE"
    _LIST_OUTPUT_FILE="$full_output_file"
    trap '_LOAD_EXIT_CODE=$?; cleanup_temp_files; cleanup_changed_files_list' EXIT
    {
        printf '\xEF\xBB\xBF'
        cat temp_changed_files.txt
    } > "$full_output_file"

    log_file_list "Содержимое файла $OUTPUT_FILE:" temp_changed_files.txt "полный список в $OUTPUT_FILE"
    else
    file_count="all"
    log "INFO" "Full-resync: загрузка $CONFIG_PATH/ целиком (без listFile)"
    fi
    fi

    if [[ "$has_extension_changes" == "true" ]]; then
    ext_count=$(wc -l < temp_changed_extensions.txt)
    log "INFO" "Найдено $ext_count измененных расширений в $EXTENSIONS_PATH/"
    log_file_list "Будут загружены расширения целиком:" temp_changed_extensions.txt
    fi

    timing_mark "итог списка (conf: ${file_count} файлов, расширений: ${ext_count})"

    quiet_plan_parts=()
    [[ "$has_conf_changes" == "true" ]] && quiet_plan_parts+=("conf: ${file_count} файлов")
    [[ "$has_extension_changes" == "true" ]] && quiet_plan_parts+=("расширений: ${ext_count}")
    [[ "$UPDATE_DB" == "true" ]] && quiet_plan_parts+=("UpdateDB")
    quiet_plan_joined=$(IFS=' | '; echo "${quiet_plan_parts[*]}")
    log_quiet "Загрузка: ${quiet_plan_joined}"

    log "INFO" "Загрузка файлов в конфигурацию 1С..."
else
    if [[ "$UPDATE_DB" == "true" ]]; then
        log_quiet "Загрузка пропущена; только UpdateDB"
    else
        log_quiet "Загрузка пропущена (нечего грузить)"
    fi
fi

# Закрытие клиента перед загрузкой (режим -C)
if [[ "$AUTO_CLOSE_CLIENT" == "true" ]]; then
    close_1c_enterprise
    if [[ $? -ne 0 ]]; then
        log "ERROR" "Не удалось закрыть клиент. Выполнение прервано."
        LOAD_HISTORY_REASON="не удалось закрыть клиент"
        rm -f temp_changed_files.txt temp_changed_extensions.txt
        exit 1
    fi
fi

# Обработка активного конфигуратора перед загрузкой
if [[ "$AUTO_CLOSE_DESIGNER" == "true" ]]; then
    close_1c_designer
    if [[ $? -ne 0 ]]; then
        log "ERROR" "Не удалось закрыть конфигуратор. Выполнение прервано."
        LOAD_HISTORY_REASON="конфигуратор не закрыт или его сеанс в ИБ не освободился"
        rm -f temp_changed_files.txt temp_changed_extensions.txt
        exit 1
    fi
else
    designer_pids=$(find_1c_designer_pids)
    if [[ -n "$designer_pids" ]]; then
        log "WARN" "Обнаружен запущенный конфигуратор для базы: $IB_CONNECTION"
        log "WARN" "Автозакрытие отключено. Закройте конфигуратор вручную или разрешите автозакрытие ключом --allow-close-designer"
        if [[ -t 0 ]]; then
            read -r -p "Закрыть конфигуратор автоматически сейчас? [y/N]: " close_now
            if [[ "$close_now" =~ ^[Yy]$ ]]; then
                close_1c_designer
                if [[ $? -ne 0 ]]; then
                    log "ERROR" "Не удалось закрыть конфигуратор. Выполнение прервано."
                    LOAD_HISTORY_REASON="конфигуратор не закрыт или его сеанс в ИБ не освободился"
                    rm -f temp_changed_files.txt temp_changed_extensions.txt
                    exit 1
                fi
            else
                log "ERROR" "Загрузка прервана пользователем: активный конфигуратор не закрыт"
                LOAD_HISTORY_REASON="активный конфигуратор не закрыт (отказ пользователя)"
                rm -f temp_changed_files.txt temp_changed_extensions.txt
                exit 2
            fi
        else
            log "ERROR" "Загрузка прервана: активный конфигуратор не закрыт, а stdin неинтерактивный"
            log "ERROR" "Закройте конфигуратор вручную или запустите скрипт с --allow-close-designer"
            LOAD_HISTORY_REASON="активный конфигуратор не закрыт (stdin неинтерактивный)"
            rm -f temp_changed_files.txt temp_changed_extensions.txt
            exit 2
        fi
    fi
fi

if [[ "$nothing_to_load" != "true" || "$UPDATE_DB" == "true" ]]; then

# Движок designer на файловой ИБ: живой узел ibsrv / зависший ibcmd держат базу
# монопольно — любой запуск 1cv8 CONFIG по /F упадёт на «разделении доступа».
# Освобождаем до импорта/UpdateDBCfg (движку ibcmd через --pid узел нужен живой —
# там сюда не заходим).
if [[ "$LOAD_ENGINE" == "designer" ]] && ib_connection_is_file; then
    _file_base_path=$(printf '%s' "$IB_CONNECTION" | sed -E 's|^[[:space:]]*/[Ff][[:space:]]*||' | tr -d '"')
    if ! free_file_base "$_file_base_path"; then
        log "ERROR" "Загрузка отменена: файловая ИБ занята, конфигуратор по /F с ней не запустится."
        log "ERROR" "Освободите узел (см. рецепт выше) и запустите скрипт снова."
        LOAD_HISTORY_REASON="узел ibsrv не остановлен: нет прав на завершение процесса"
        rm -f temp_changed_files.txt temp_changed_extensions.txt
        exit 32
    fi
    unset _file_base_path
fi

if [[ "$nothing_to_load" != "true" ]]; then
timing_mark "подготовка конфигуратора"

# Файловая ИБ слота: agent в группе www-data, но lock-файлы могут быть 640 после root batch.
if [[ "${PROJECT_OS}" == "linux" && "${IB_CONNECTION:-}" == *"/srv/ib"* ]]; then
    sudo -n chmod -R g+rwX /srv/ib 2>/dev/null || chmod -R g+rwX /srv/ib 2>/dev/null || true
fi

# Apache держит файловую ИБ (worker httpd.exe через wsisapi/wsap24):
#  - Linux-слот — и на LoadConfigFromFiles, и на UpdateDBCfg;
#  - движок ibcmd — на любом ОС: `config import` требует **монопольного**
#    доступа (в отличие от конфигуратора), поэтому стоп нужен ДО импорта
#    (иначе «Ошибка исключительной блокировки информационной базы»);
#  - Windows + конфигуратор — достаточно стопа перед UpdateDBCfg (блок ниже).
_slot_apache_was_running="false"
if { [[ "${PROJECT_OS}" == "linux" && "${IB_CONNECTION:-}" == *"/srv/ib"* ]] || [[ "$LOAD_ENGINE" == "ibcmd" ]]; } \
    && ib_connection_is_file && apache_is_running; then
    if ! apache_stop; then
        log "ERROR" "Stop Apache не удался — загрузка отменена"
        LOAD_HISTORY_REASON="не удалось остановить Apache перед импортом"
        rm -f temp_changed_files.txt temp_changed_extensions.txt
        exit 30
    fi
    _slot_apache_was_running="true"
    trap '_LOAD_EXIT_CODE=$?; log "WARN" "Аварийный выход — пробую поднять Apache"; apache_start || true; cleanup_temp_files; cleanup_changed_files_list' EXIT
fi
else
_slot_apache_was_running="false"
timing_mark "подготовка UpdateDB (загрузка файлов не требуется)"
fi

# ── Защиты движка (ворктри / чужая грязь / параллельная загрузка) ──────────────
# Перед preflight и загрузкой; --help и ранний выход «нет файлов к загрузке»
# выполняются раньше и сюда не доходят.
run_load_guards

# Preflight по поддержке объектов
PARENT_CONFIG_BIN="$CONFIG_PATH_ABS/Ext/ParentConfigurations.bin"
PARENT_CONFIG_JSON="$repo_path/ParentConfigurations.json"
CONFIG_DUMP_INFO_PATH="$CONFIG_PATH_ABS/ConfigDumpInfo.xml"
# parent_config.py для preflight: явный PARENT_CONFIG_PY → скрипт потребителя → канон в kit.
if [[ -z "${PARENT_CONFIG_PY:-}" ]]; then
    if [[ -f "$repo_path/scripts/parent_config.py" ]]; then
        PARENT_CONFIG_PY="$repo_path/scripts/parent_config.py"
    else
        PARENT_CONFIG_PY="$_KIT_LOAD_DIR/parent_config.py"
    fi
fi

if [[ "$has_conf_changes" == "true" && -f "$PARENT_CONFIG_BIN" && "$FULL_RESYNC" != "true" ]]; then
    if [[ ! -f "$PARENT_CONFIG_PY" ]]; then
        log "WARN" "Preflight по поддержке пропущен: не найден parent_config.py"
        log "WARN" "Ожидался PARENT_CONFIG_PY, $repo_path/scripts/parent_config.py или $_KIT_LOAD_DIR/parent_config.py; либо запустите с -F (full-resync без preflight)"
        timing_mark "preflight поддержки (пропущен)"
    else
        PREFLIGHT_ARGS=(
            "$PARENT_CONFIG_PY"
            "preflight-load"
            "--config-dir" "$CONFIG_PATH_ABS"
            "--list-file" "$full_output_file"
            "--bin" "$PARENT_CONFIG_BIN"
            "--json" "$PARENT_CONFIG_JSON"
        )

        if [[ -f "$CONFIG_DUMP_INFO_PATH" ]]; then
            PREFLIGHT_ARGS+=("--configdump" "$CONFIG_DUMP_INFO_PATH")
        fi

        if [[ "$AUTO_UNSUPPORT_OBJECTS" == "true" ]]; then
            PREFLIGHT_ARGS+=("--auto-unsupport")
            log "INFO" "Включен режим автоматического снятия с поддержки (--auto-unsupport)"
        fi

        run_python "${PREFLIGHT_ARGS[@]}"
        preflight_exit_code=$?
        if [[ $preflight_exit_code -eq 20 ]]; then
            log "ERROR" "Загрузка остановлена: нужно снять объекты с поддержки или запустить скрипт с --auto-unsupport"
            LOAD_HISTORY_REASON="preflight поддержки: объекты на поддержке (exit 20)"
            rm -f temp_changed_files.txt
            exit 20
        elif [[ $preflight_exit_code -ne 0 ]]; then
            log "ERROR" "Preflight по поддержке завершился с ошибкой (код: $preflight_exit_code)"
            LOAD_HISTORY_REASON="preflight поддержки: exit $preflight_exit_code"
            rm -f temp_changed_files.txt
            exit $preflight_exit_code
        fi
        timing_mark "preflight поддержки"
    fi
fi

if [[ "$has_conf_changes" == "true" && "$FULL_RESYNC" == "true" && -f "$PARENT_CONFIG_BIN" ]]; then
    log "WARN" "Full-resync: preflight по поддержке пропущен (грузим conf/ целиком, без list-file). Проверьте поддержку объектов вручную, если есть сомнения."
fi

# ── Preflight линтера метаданных (тулза потребителя) ─────────────────────────
# Объект «не в формате дампа» (inline-шаблон, нет Templates/<Имя>.xml,
# TemplateType не по содержимому) роняет LoadConfigFromFiles/ibcmd import нативно
# (mdmp) без внятного сообщения — дешевле стоп до импорта, чем 25 минут виса.
# Линтер живёт в репозитории потребителя: нет его — пропускаем с WARN.
#
# Контракт кодов возврата линтера (tools/metadata-xml-lint/README.md § «Контракт
# кодов выхода»): 0 — находок нет; 1 — есть [ERROR] — единственный повод стоп;
# 2 — ошибка использования; 3 — линтер не смог проверить (среда) → WARN и
# загрузка продолжается. Код 4 — локальный: нет интерпретатора Python
# (run_python_soft), тоже WARN (иначе отсутствие python выглядело бы находками).
#
# Цели передаются ФАЙЛОМ (`--list-file`), а не argv: на большой дельте argv даёт
# E2BIG (400 путей × ~75 симв. → «Argument list too long», rc=126) — защита молча
# исчезала ровно на больших merge/changeset. Пути в списке — от корня репозитория.
#
# ⚠ НЕ добавляйте `set -e` в этот скрипт: `lint_rc=$?` после `lint_out=$(…)`
#   с ненулевым кодом линтера убьёт скрипт ДО разбора кода возврата, и «стоп
#   только по 1» превратится в «стоп по любому коду». `set -u` безопасен.
if [[ "$XML_LINT" == "true" && "$nothing_to_load" != "true" \
      && ( "$has_conf_changes" == "true" || "$has_extension_changes" == "true" ) ]]; then
    lint_py="${METADATA_LINT_PY:-$repo_path/tools/metadata-xml-lint/check.py}"
    if [[ ! -f "$lint_py" ]]; then
        log "WARN" "Preflight XML-метаданных пропущен: нет линтера $lint_py (ключ --no-xml-lint, XML_LINT=false)"
        timing_mark "preflight XML-метаданных (пропущен)"
    else
        # LOAD_HIDE_FILES: спрятанный файл не должен проверяться — иначе
        # документированный обход «спрятать битую типовую форму» перестаёт работать,
        # а сообщение врёт про формат XML. В partial хватает вычитания отсутствующих
        # файлов из списка; в -F линтуется каталог целиком, поэтому прячем ДО линта
        # (восстановление — в restore_load_hide_files после импорта и на EXIT-trap).
        if [[ "$has_conf_changes" == "true" && -n "${LOAD_HIDE_FILES:-}" && "$_load_hide_applied" != "true" ]]; then
            apply_load_hide_files
            _load_hide_applied="true"
        fi

        mkdir -p "$repo_path/.tmp"
        _LINT_LIST_FILE="$repo_path/.tmp/$LINT_OUTPUT_FILE"
        : > "$_LINT_LIST_FILE"
        lint_skipped=0
        if [[ "$has_conf_changes" == "true" ]]; then
            if [[ "$FULL_RESYNC" == "true" ]]; then
                printf '%s\n' "$CONFIG_GIT_PREFIX" >> "$_LINT_LIST_FILE"
                log "WARN" "Preflight XML-метаданных на -F проверяет ВЕСЬ $CONFIG_PATH/ (десятки тысяч XML;"
                log "WARN" "замер 12.11.2026 — 4 м 04 с на 47277 файлов): несколько минут тишины — это норма."
            else
                while IFS= read -r rel; do
                    [[ -n "$rel" ]] || continue
                    case "$rel" in
                        *.xml) ;;
                        *) continue ;;
                    esac
                    if [[ ! -f "$CONFIG_PATH_ABS/$rel" ]]; then
                        # спрятано LOAD_HIDE_FILES или уже исчезло из ворктри
                        lint_skipped=$((lint_skipped + 1))
                        continue
                    fi
                    printf '%s\n' "${CONFIG_GIT_PREFIX:+$CONFIG_GIT_PREFIX/}$rel" >> "$_LINT_LIST_FILE"
                done < temp_changed_files.txt
            fi
        fi
        if [[ "$has_extension_changes" == "true" ]]; then
            ext_lint_dirs=0
            while IFS= read -r ext_name; do
                [[ -n "$ext_name" ]] || continue
                [[ -d "$EXTENSIONS_PATH_ABS/$ext_name" ]] || continue
                printf '%s\n' "${EXTENSIONS_GIT_PREFIX:+$EXTENSIONS_GIT_PREFIX/}$ext_name" >> "$_LINT_LIST_FILE"
                ext_lint_dirs=$((ext_lint_dirs + 1))
            done < temp_changed_extensions.txt
            log "INFO" "Preflight XML-метаданных: каталоги изменённых расширений — $ext_lint_dirs"
        fi
        if [[ $lint_skipped -gt 0 ]]; then
            log "INFO" "Preflight XML-метаданных: пропущено отсутствующих/спрятанных (LOAD_HIDE_FILES): $lint_skipped"
        fi

        lint_goals=$(grep -c . "$_LINT_LIST_FILE" 2>/dev/null)
        lint_goals="${lint_goals:-0}"
        if [[ "$lint_goals" -eq 0 ]]; then
            rm -f "$_LINT_LIST_FILE"
            timing_mark "preflight XML-метаданных (нет целей)"
        else
            log "INFO" "Preflight XML-метаданных: $lint_goals цел(ей), список — файлом (--list-file)"
            lint_out=$(run_python_soft "$lint_py" -q --list-file "$_LINT_LIST_FILE" 2>&1)
            lint_rc=$?
            rm -f "$_LINT_LIST_FILE"
            if [[ $lint_rc -eq 1 ]]; then
                while IFS= read -r lint_line; do
                    [[ -n "$lint_line" ]] && log "ERROR" "lint: $lint_line"
                done <<< "$lint_out"
                log "ERROR" "Загрузка остановлена: XML метаданных не в формате дампа (см. выше)"
                log "ERROR" "Линтер: $lint_py; обход (осознанно): --no-xml-lint или XML_LINT=false"
                LOAD_HISTORY_REASON="preflight XML-метаданных: ошибки линтера"
                rm -f temp_changed_files.txt temp_changed_extensions.txt
                exit 26
            elif [[ $lint_rc -eq 0 ]]; then
                : # находок нет (WARN-ы линтера в -q не печатаются)
            else
                # 2 — ошибка использования, 3 — среда, 4 — нет Python: это НЕ находки,
                # отказывать потребителю по ним нельзя — только «проверка не выполнена».
                lint_reason=$(printf '%s\n' "$lint_out" | grep -v '^[[:space:]]*$' | head -1)
                if [[ $lint_rc -eq $LINT_NO_PYTHON_CODE ]]; then
                    log "WARN" "Preflight XML-метаданных НЕ выполнен (код $lint_rc): ${lint_reason:-нет интерпретатора Python}"
                else
                    log "WARN" "Preflight XML-метаданных НЕ выполнен (код $lint_rc): ${lint_reason:-причина не сообщена}"
                fi
                log "WARN" "Загрузка продолжается без проверки XML. Линтер: $lint_py"
                while IFS= read -r lint_line; do
                    [[ -n "$lint_line" ]] && log "WARN" "lint: $lint_line"
                done <<< "$lint_out"
            fi
            timing_mark "preflight XML-метаданных"
        fi
    fi
fi

# Преобразуем пути для командной строки 1С
mkdir -p "$repo_path/.tmp"
LOAD_LOG_FILE="$repo_path/.tmp/load-changed-files.log"
if [[ "${PROJECT_OS}" == "linux" ]]; then
    CONFIG_PATH_CMD="$CONFIG_PATH_ABS"
    LOAD_LOG_FILE_CMD="$LOAD_LOG_FILE"
else
    CONFIG_PATH_CMD=$(unix_to_win_path "$CONFIG_PATH_ABS")
    LOAD_LOG_FILE_CMD=$(unix_to_win_path "$LOAD_LOG_FILE")
fi

if [[ "$nothing_to_load" != "true" ]]; then
# Выполняем загрузку измененных файлов основной конфигурации (partial + listFile)
if [[ "$has_conf_changes" == "true" ]]; then
    [[ "$_load_hide_applied" == "true" ]] || apply_load_hide_files   # прятали уже до preflight-линта
    if [[ "$FULL_RESYNC" != "true" ]]; then
        if conf_changeset_mode; then
            log "INFO" "В списке Configuration.xml → changeset-режим (без -partial/--partial):"
            log "INFO" "  корневой файл грузится, платформа проверяет всю конфигурацию"
            log "INFO" "  (медленнее partial; удалённые из ChildObjects объекты удалятся из ИБ)."
            log "INFO" "  Обход: --force-partial. При сбое на битой типовой форме: -F -U / LOAD_HIDE_FILES."
        fi
        if [[ "${PROJECT_OS}" == "linux" ]]; then
            OUTPUT_FILE_CMD="$full_output_file"
        else
            OUTPUT_FILE_CMD=$(unix_to_win_path "$full_output_file")
        fi
        if [[ "$LOAD_ENGINE" == "ibcmd" ]]; then
            ibcmd_import_conf "$CONFIG_PATH_CMD" "$CONFIG_PATH_ABS"
            load_exit_code=$?
        else
            # Configuration.xml в списке → changeset (-listFile без -partial):
            # корневой файл грузится только так; с -partial designer валидирует
            # весь dump и типично падает («doomed partial»).
            partial_sw="-partial"
            conf_changeset_mode && partial_sw=""
            LOAD_COMMAND="/LoadConfigFromFiles \"$CONFIG_PATH_CMD\" -listFile \"$OUTPUT_FILE_CMD\" -Format Hierarchical $partial_sw -updateConfigDumpInfo"

            LOAD_COMMAND="$LOAD_COMMAND /Out \"$LOAD_LOG_FILE_CMD\" /DisableStartupDialogs"
            COMMAND="\"$DESIGNER_CMD\" CONFIG $IB_CONNECTION $IB_CONFIG_AUTH $LOAD_COMMAND"
            log "INFO" "Выполнение команды (основная конфигурация): $COMMAND"
            : > "$LOAD_LOG_FILE"
            run_1c_command "$COMMAND"
            load_exit_code=$?
            ibcmd_check_log_errors "$load_exit_code" "загрузка conf (designer)" "$LOAD_LOG_FILE" "false" \
                || load_exit_code=$?
        fi
    else
        # Full-resync: полная загрузка conf/ целиком, без -partial и -listFile.
        # Лечит «Неверный путь к данным»/«Неизвестный объект» после merge/rebase.
        if [[ "$LOAD_ENGINE" == "ibcmd" ]]; then
            # ibcmd: полный импорт конфигурации из XML — команда `import` (БЕЗ `files`),
            # каталог передаётся позиционным аргументом. Вариант `import files`
            # (только с `--base-dir=` и списком файлов) — это частичный импорт.
            # `--no-check` поддерживает только `import files`, поэтому здесь не передаём.
            ibcmd_run "полная загрузка conf" infobase config import $IBCMD_DB_ARGS $IBCMD_AUTH "\"$CONFIG_PATH_CMD\""
            load_exit_code=$?
        else
            LOAD_COMMAND="/LoadConfigFromFiles \"$CONFIG_PATH_CMD\" -Format Hierarchical -updateConfigDumpInfo"
            LOAD_COMMAND="$LOAD_COMMAND /Out \"$LOAD_LOG_FILE_CMD\" /DisableStartupDialogs"
            COMMAND="\"$DESIGNER_CMD\" CONFIG $IB_CONNECTION $IB_CONFIG_AUTH $LOAD_COMMAND"
            log "INFO" "Выполнение команды (основная конфигурация, полная загрузка): $COMMAND"
            : > "$LOAD_LOG_FILE"
            run_1c_command "$COMMAND"
            load_exit_code=$?
            ibcmd_check_log_errors "$load_exit_code" "полная загрузка conf (designer)" "$LOAD_LOG_FILE" "false" \
                || load_exit_code=$?
        fi
    fi
    restore_load_hide_files
    if [[ -n "${_LOAD_HIDE_PREV_TRAP:-}" ]]; then
        eval "$_LOAD_HIDE_PREV_TRAP"
    fi
    if [[ $load_exit_code -ne 0 ]]; then
        log "ERROR" "Загрузка $CONFIG_PATH/ завершилась с ошибкой (код: $load_exit_code)"
        dump_load_log "$LOAD_LOG_FILE"
        diagnose_load_failure "$LOAD_LOG_FILE"
        LOAD_HISTORY_REASON="загрузка conf: exit $load_exit_code"
        rm -f temp_changed_files.txt temp_changed_extensions.txt
        exit $load_exit_code
    fi
    # Кэш хешей conf обновляем ТОЛЬКО после успешного apply (или успешной
    # загрузки designer без -U — там конфигурация уже в ИБ). Готовим список
    # сейчас, а запись откладываем до конца UpdateDB (см. _CONF_CACHE_PENDING).
    _CONF_CACHE_PENDING=""
    if [[ "$FULL_RESYNC" == "true" ]]; then
        timing_mark "кэш conf после full-resync"
        if [[ "$LOAD_ENGINE" == "ibcmd" && "$UPDATE_DB" != "true" ]]; then
            log "WARN" "Кэш хешей conf не обновляется: full-resync без -U (ibcmd не применял конфигурацию)."
            log "WARN" "Иначе файлы, чей импорт не доехал до базы, будут пропускаться следующими запусками."
        else
            build_conf_cache_seed_from_git_dirty temp_full_resync_cache_seed.txt
            if [[ -s temp_full_resync_cache_seed.txt ]]; then
                _CONF_CACHE_PENDING="full"
            else
                log "INFO" "Full-resync: dirty conf нет — seed кэша хешей пропущен"
            fi
        fi
    else
        : > temp_cache_update_list.txt
        if [[ -s temp_changed_files.txt ]]; then
            cat temp_changed_files.txt >> temp_cache_update_list.txt
        fi
        if [[ -s temp_rewritten_form_modules.txt ]]; then
            cat temp_rewritten_form_modules.txt >> temp_cache_update_list.txt
        fi
        if [[ -s temp_cache_update_list.txt ]]; then
            awk '!seen[$0]++' temp_cache_update_list.txt > temp_cache_update_list.uniq \
                && mv temp_cache_update_list.uniq temp_cache_update_list.txt
            # Загрузка без -U (только импорт) не доказывает, что файлы доехали до базы:
            # у ibcmd на автономном сервере импорт без apply НЕ персистится (узел вернёт старое).
            # Записанный в кэш хеш потом навсегда скрывает эти файлы из загрузки
            # («Кэш conf: пропущено N из M») — так метаданные так и не появляются в базе.
            if [[ "$LOAD_ENGINE" == "ibcmd" && "$UPDATE_DB" != "true" ]]; then
                log "WARN" "Кэш хешей conf не обновляется: загрузка без -U (ibcmd не применял конфигурацию)."
                log "WARN" "Иначе файлы, чей импорт не доехал до базы, будут пропускаться следующими запусками."
            else
                _CONF_CACHE_PENDING="list"
            fi
        fi
    fi
    timing_mark "загрузка conf (${file_count} файлов)"
fi

# Выполняем загрузку измененных расширений целиком (без listFile)
if [[ "$has_extension_changes" == "true" ]]; then
    while IFS= read -r extension_name; do
        [[ -z "$extension_name" ]] && continue
        extension_path="$EXTENSIONS_PATH_ABS/$extension_name"
        if [[ "${PROJECT_OS}" == "linux" ]]; then
            extension_path_cmd="$extension_path"
        else
            extension_path_cmd=$(unix_to_win_path "$extension_path")
        fi

        if [[ "$LOAD_ENGINE" == "ibcmd" ]]; then
            ibcmd_run "импорт расширения $extension_name" infobase config import $IBCMD_DB_ARGS $IBCMD_AUTH --extension="\"$extension_name\"" "\"$extension_path_cmd\""
            load_exit_code=$?
        else
            EXT_LOAD_COMMAND="/LoadConfigFromFiles \"$extension_path_cmd\" -Extension \"$extension_name\" -Format Hierarchical /Out \"$LOAD_LOG_FILE_CMD\" /DisableStartupDialogs"
            COMMAND="\"$DESIGNER_CMD\" CONFIG $IB_CONNECTION $IB_CONFIG_AUTH $EXT_LOAD_COMMAND"
            log "INFO" "Выполнение команды (расширение $extension_name): $COMMAND"
            : > "$LOAD_LOG_FILE"
            run_1c_command "$COMMAND"
            load_exit_code=$?
            ibcmd_check_log_errors "$load_exit_code" "загрузка расширения $extension_name (designer)" \
                "$LOAD_LOG_FILE" "false" || load_exit_code=$?
        fi
        if [[ $load_exit_code -ne 0 ]]; then
            log "ERROR" "Загрузка расширения $extension_name завершилась с ошибкой (код: $load_exit_code)"
            dump_load_log "$LOAD_LOG_FILE"
            diagnose_load_failure "$LOAD_LOG_FILE"
            LOAD_HISTORY_REASON="загрузка расширения $extension_name: exit $load_exit_code"
            rm -f temp_changed_files.txt temp_changed_extensions.txt
            exit $load_exit_code
        fi
    done < temp_changed_extensions.txt
    timing_mark "загрузка расширений (${ext_count} шт.)"
fi
fi

# Отдельный шаг обновления расширений в базе данных (после загрузки расширений)
if [[ "$UPDATE_DB" == "true" ]]; then
    warn_other_apache_services
    # Освобождаем lock файловой ИБ: останавливаем Apache (worker httpd.exe держит файл ИБ
    # через wsap24.dll). Без этого /UpdateDBCfg упрётся в «база занята».
    # trap гарантирует Start даже при сбое /UpdateDBCfg или Ctrl+C.
    apache_was_running="false"
    if ib_connection_is_file && apache_is_running; then
        apache_was_running="true"
        if ! apache_stop; then
            log "ERROR" "Stop Apache не удался — обновление БД отменено"
            LOAD_HISTORY_REASON="не удалось остановить Apache перед UpdateDB"
            rm -f temp_changed_files.txt temp_changed_extensions.txt
            exit 30
        fi
        trap '_LOAD_EXIT_CODE=$?; log "WARN" "Аварийный выход — пробую поднять Apache"; apache_start || true; cleanup_temp_files; cleanup_changed_files_list' EXIT
    fi

    if [[ "$has_extension_changes" == "true" ]]; then
        while IFS= read -r extension_name; do
            [[ -z "$extension_name" ]] && continue
            if [[ "$LOAD_ENGINE" == "ibcmd" ]]; then
                ibcmd_run "apply расширения $extension_name" infobase config apply $IBCMD_DB_ARGS $IBCMD_AUTH --extension="\"$extension_name\"" --force
                update_db_exit_code=$?
            else
                EXT_DB_UPDATE_COMMAND="/UpdateDBCfg -Extension \"$extension_name\" /Out \"$LOAD_LOG_FILE_CMD\" /DisableStartupDialogs"
                COMMAND="\"$DESIGNER_CMD\" CONFIG $IB_CONNECTION $IB_CONFIG_AUTH $EXT_DB_UPDATE_COMMAND"
                log "INFO" "Выполнение команды (обновление расширения в БД $extension_name): $COMMAND"
                : > "$LOAD_LOG_FILE"
                run_1c_command "$COMMAND"
                update_db_exit_code=$?
                ibcmd_check_log_errors "$update_db_exit_code" "UpdateDB расширения $extension_name (designer)" \
                    "$LOAD_LOG_FILE" "false" || update_db_exit_code=$?
            fi
            if [[ $update_db_exit_code -ne 0 ]]; then
                log "ERROR" "Обновление расширения $extension_name в БД завершилось с ошибкой (код: $update_db_exit_code)"
                dump_load_log "$LOAD_LOG_FILE"
                LOAD_HISTORY_REASON="UpdateDB расширения $extension_name: exit $update_db_exit_code"
                rm -f temp_changed_files.txt temp_changed_extensions.txt
                exit $update_db_exit_code
            fi
        done < temp_changed_extensions.txt
    fi

    # Отдельный шаг обновления основной конфигурации базы данных
    # ponytail: при -U/-C и кэше файлов (nothing_to_load) конфигуратор уже актуален — БД всё равно обновляем
    if [[ "$has_conf_changes" == "true" || "$nothing_to_load" == "true" ]]; then
        if [[ "$LOAD_ENGINE" == "ibcmd" ]]; then
            ibcmd_run "apply основной конфигурации" infobase config apply $IBCMD_DB_ARGS $IBCMD_AUTH --force
            update_db_exit_code=$?
        else
            DB_UPDATE_COMMAND="/UpdateDBCfg /Out \"$LOAD_LOG_FILE_CMD\" /DisableStartupDialogs"
            COMMAND="\"$DESIGNER_CMD\" CONFIG $IB_CONNECTION $IB_CONFIG_AUTH $DB_UPDATE_COMMAND"
            log "INFO" "Выполнение команды (обновление основной конфигурации БД): $COMMAND"
            : > "$LOAD_LOG_FILE"
            run_1c_command "$COMMAND"
            update_db_exit_code=$?
            ibcmd_check_log_errors "$update_db_exit_code" "UpdateDB основной конфигурации (designer)" \
                "$LOAD_LOG_FILE" "false" || update_db_exit_code=$?
        fi
        if [[ $update_db_exit_code -ne 0 ]] && log_has_http_clients "$LOAD_LOG_FILE"; then
            # Два разных повода, общей у них только реакция (force-retry):
            # HTTP-клиенты (вторая публикация) и активные сеансы/исключительная блокировка.
            UPDATE_DB_CONFLICT_KIND="${LOG_CONFLICT_KIND:-unknown}"
            if [[ "$UPDATE_DB_CONFLICT_KIND" == "http" ]]; then
                log "WARN" "UpdateDB: обнаружены клиенты, работающие по HTTP — ИБ публикует ещё одна служба Apache."
                log "WARN" "Сеансы держит вторая публикация (своя служба ${APACHE_SERVICE_NAME:-Apache} движком уже остановлена)."
            else
                log "WARN" "UpdateDB: база удерживается активными сеансами / исключительной блокировкой"
                log "WARN" "(в логе — «Ошибка исключительной блокировки информационной базы … Активные сеансы»)."
                log "WARN" "Это не только HTTP: держать базу может конфигуратор, ibcmd или длинная транзакция;"
                log "WARN" "завершение сеансов такую блокировку снимает не всегда."
            fi
            if [[ "$UPDATE_DB_FORCE_SESSIONS" == "true" ]]; then
                log "WARN" "Повторяю обновление с ПРИНУДИТЕЛЬНЫМ завершением сеансов: -Dynamic- -SessionTerminate force."
                log "WARN" "ВНИМАНИЕ: активные сеансы пользователей будут прерваны."
                if [[ "$LOAD_ENGINE" == "ibcmd" ]]; then
                    ibcmd_run "apply основной конфигурации (force sessions)" infobase config apply $IBCMD_DB_ARGS $IBCMD_AUTH --force --dynamic=disable --session-terminate=force
                    update_db_exit_code=$?
                else
                    DB_UPDATE_COMMAND="/UpdateDBCfg -Dynamic- -SessionTerminate force /Out \"$LOAD_LOG_FILE_CMD\" /DisableStartupDialogs"
                    COMMAND="\"$DESIGNER_CMD\" CONFIG $IB_CONNECTION $IB_CONFIG_AUTH $DB_UPDATE_COMMAND"
                    log "INFO" "Выполнение команды (обновление основной конфигурации БД, force sessions): $COMMAND"
                    : > "$LOAD_LOG_FILE"
                    run_1c_command "$COMMAND"
                    update_db_exit_code=$?
                    ibcmd_check_log_errors "$update_db_exit_code" "UpdateDB основной конфигурации (designer, force)" \
                        "$LOAD_LOG_FILE" "false" || update_db_exit_code=$?
                fi
                [[ $update_db_exit_code -eq 0 ]] && log "SUCCESS" "UpdateDB с принудительным завершением сеансов прошёл"
            else
                log "WARN" "UpdateDB упёрся в конфликт сеансов (${UPDATE_DB_CONFLICT_KIND}), но UPDATE_DB_FORCE_SESSIONS=false."
                log "WARN" "Принудительное завершение сеансов выключено. Запустите с --force-sessions"
                log "WARN" "(или UPDATE_DB_FORCE_SESSIONS=true), чтобы повторить как -Dynamic- -SessionTerminate force."
            fi
        fi
        if [[ $update_db_exit_code -ne 0 ]]; then
            log "ERROR" "Обновление основной конфигурации базы данных завершилось с ошибкой (код: $update_db_exit_code)"
            dump_load_log "$LOAD_LOG_FILE"
            _conflict_note=""
            case "${UPDATE_DB_CONFLICT_KIND:-}" in
                http) _conflict_note=" (конфликт сеансов: HTTP-клиенты второй публикации)" ;;
                lock) _conflict_note=" (конфликт сеансов: активные сеансы/исключительная блокировка)" ;;
            esac
            if [[ -n "$_conflict_note" && "$UPDATE_DB_FORCE_SESSIONS" == "true" ]]; then
                _conflict_note="$_conflict_note, force-терминация не помогла"
            fi
            LOAD_HISTORY_REASON="UpdateDB основной конфигурации: exit $update_db_exit_code$_conflict_note"
            rm -f temp_changed_files.txt temp_changed_extensions.txt
            exit $update_db_exit_code
        fi
        # Дешёвая проба ложного успеха: после импорта изменённых файлов conf
        # apply обязан применить конфигурацию. «Не требуется» здесь — признак
        # того, что импорт мог откатиться (раньше это давало зелёный лог).
        if [[ "$LOAD_ENGINE" == "ibcmd" && "$has_conf_changes" == "true" ]] \
            && read_1c_log_text "$LOAD_LOG_FILE" 2>/dev/null \
                | grep -q 'Обновление конфигурации базы данных не требуется'; then
            log "WARN" "apply основной конфигурации ответил «не требуется» после импорта conf ($file_count файлов) —"
            log "WARN" "возможно, импорт не применился; проверьте фактическое состояние ИБ/поколение конфигурации."
        fi
    fi

    # Файловая ИБ слота: load под root ломает владельца temp-файлов для www-data.
    # До apache_start — иначе Apache видит root-owned temp (узкое окно 500 на MCP/web).
    if [[ "${PROJECT_OS}" == "linux" && "${IB_CONNECTION:-}" == *"/srv/ib"* ]]; then
        log "INFO" "chown www-data на /srv/ib после UpdateDBCfg (до старта Apache)"
        sudo -n chown -R www-data:www-data /srv/ib 2>/dev/null \
            || chown -R www-data:www-data /srv/ib 2>/dev/null \
            || log "WARN" "chown /srv/ib не удался"
        sudo -n chmod -R g+rwX /srv/ib 2>/dev/null || chmod -R g+rwX /srv/ib 2>/dev/null || true
    fi

    # Успех — снимаем аварийный trap и явно поднимаем Apache, если останавливали
    if [[ "$apache_was_running" == "true" ]]; then
        cleanup_changed_files_list
        trap - EXIT
        if ! apache_start; then
            log "WARN" "Обновление БД прошло, но Apache не стартовал — запустите вручную"
        fi
    fi
    timing_mark "UpdateDBCfg"
fi

# Запись кэша хешей conf — только после успешного apply/загрузки. Если выше
# был exit на ошибке, сюда не доходим; откатившийся import не оставит ложных
# отметок, из-за которых файлы навсегда пропускаются следующими загрузками.
if [[ "${_CONF_CACHE_PENDING:-}" == "full" ]]; then
    if [[ -s temp_full_resync_cache_seed.txt ]]; then
        seed_count=$(wc -l < temp_full_resync_cache_seed.txt | tr -d ' ')
        log "INFO" "Full-resync: запись кэша хешей для $seed_count dirty conf путей (Module.bsl+Forms)"
        update_conf_files_cache temp_full_resync_cache_seed.txt "$repo_path" "$CONFIG_PATH_ABS"
    fi
elif [[ "${_CONF_CACHE_PENDING:-}" == "list" ]]; then
    if [[ -s temp_cache_update_list.txt ]]; then
        update_conf_files_cache temp_cache_update_list.txt "$repo_path" "$CONFIG_PATH_ABS"
    fi
fi
_CONF_CACHE_PENDING=""
rm -f temp_rewritten_form_modules.txt temp_full_resync_cache_seed.txt \
    temp_cache_update_list.txt temp_cache_update_list.uniq

# Поднимаем Apache, если останавливали до LoadConfigFromFiles.
# При UPDATE_DB=true chown уже выполнен в блоке UpdateDBCfg; без UpdateDB — делаем здесь.
if [[ "$_slot_apache_was_running" == "true" ]]; then
    if [[ "$UPDATE_DB" != "true" && "${IB_CONNECTION:-}" == *"/srv/ib"* ]]; then
        log "INFO" "chown www-data на /srv/ib после load (до старта Apache)"
        sudo -n chown -R www-data:www-data /srv/ib 2>/dev/null \
            || chown -R www-data:www-data /srv/ib 2>/dev/null \
            || log "WARN" "chown /srv/ib не удался"
        sudo -n chmod -R g+rwX /srv/ib 2>/dev/null || chmod -R g+rwX /srv/ib 2>/dev/null || true
    fi
    cleanup_changed_files_list
    trap - EXIT
    if ! apache_start; then
        log "WARN" "Загрузка прошла, но Apache не стартовал — запустите вручную"
    fi
fi

if [[ "$UPDATE_DB" == "true" ]]; then
    if [[ "$nothing_to_load" == "true" ]]; then
        log "SUCCESS" "Обновление конфигурации базы данных завершено (загрузка файлов не требовалась)"
    else
        log "SUCCESS" "Загрузка и обновление конфигурации/расширений базы данных завершены успешно"
    fi
else
    log "SUCCESS" "Файлы успешно загружены в конфигурацию"
fi
fi

if [[ "$nothing_to_load" == "true" && "$UPDATE_DB" != "true" ]]; then
    log "SUCCESS" "Загрузка не требовалась (нечего грузить)"
fi

# Маркер: после загрузки или если committed-diff целиком закрыт кэшем хешей.
# При full-resync discover пропущен → COMMITTED_CHANGES_PRESENT=false, но маркер
# всё равно надо записать (ИБ только что полностью синхронизирована с диском).
# --no-extensions маркеру не мешает, КРОМЕ случая, когда в диапазоне есть
# реальная дельта cfe.xml: запись HEAD навсегда потеряла бы её — тогда маркер
# остаётся на старой границе + WARN. При -F поведение как раньше (WARN ниже).
skip_marker=false
if [[ "$SKIP_EXTENSIONS" == "true" ]]; then
    if [[ "$FULL_RESYNC" == "true" ]]; then
        skip_marker=true
    elif [[ -z "$LIST_FILE" && -n "$EXTENSIONS_GIT_PREFIX" ]] \
        && git_all_changed_paths "${RESOLVED_LOAD_MARKER:-}" \
            | grep -q "^${EXTENSIONS_GIT_PREFIX}/"; then
        skip_marker=true
        log "WARN" "--no-extensions: в диапазоне маркера есть изменения $EXTENSIONS_PATH/ —"
        log "WARN" "маркер НЕ обновлён, иначе committed-дельта расширений потерялась бы."
        log "WARN" "Догрузка: ./load-changed-files.sh -U   # без --no-extensions"
    fi
fi
if [[ "$skip_marker" != "true" && -z "$LIST_FILE" \
      && ( "$COMMITTED_CHANGES_PRESENT" == "true" || "$FULL_RESYNC" == "true" ) ]]; then
    if [[ "$nothing_to_load" != "true" ]] \
        || { [[ "${conf_list_before_cache:-0}" -gt 0 ]] && [[ "$has_conf_changes" == "false" ]]; }; then
        write_loaded_marker "$(loaded_marker_path "$repo_path")"
    fi
fi
if [[ "$FULL_RESYNC" == "true" && "$SKIP_EXTENSIONS" == "true" ]]; then
    log "WARN" "Full-resync с --no-extensions: маркер HEAD не обновлён (нужен для последующей заливки cfe.xml)."
    log "WARN" "Дальше: ./load-changed-files.sh -U   # без --no-extensions; conf возьмёт кэш/маркер-fallback"
fi

# Опциональный запуск конфигуратора или клиента после загрузки
if [[ "$REOPEN_CLIENT_AFTER_LOAD" == "true" ]]; then
    THIN_CLIENT_CMD_UNIX=$(win_to_unix_path "$DESIGNER_CMD")
    THIN_CLIENT_CMD_UNIX="${THIN_CLIENT_CMD_UNIX%/*}/1cv8c.exe"
    THIN_CLIENT_CMD=$(unix_to_win_path "$THIN_CLIENT_CMD_UNIX")
    if [[ ! -f "$THIN_CLIENT_CMD_UNIX" && ! -f "$THIN_CLIENT_CMD" ]]; then
        log "ERROR" "Тонкий клиент 1С не найден: $THIN_CLIENT_CMD"
        log "ERROR" "Для режима -C нужен 1cv8c.exe рядом с DESIGNER_PATH. Толстый клиент 1cv8.exe не запускаю."
        LOAD_HISTORY_REASON="тонкий клиент не найден рядом с DESIGNER_PATH"
        rm -f temp_changed_files.txt temp_changed_extensions.txt
        exit 1
    fi
    if ! prepare_launch_connection client; then
        log "ERROR" "Загрузка прошла, но клиент не запущен: файловая ИБ осталась за узлом."
        LOAD_HISTORY_REASON="узел ibsrv не остановлен перед запуском клиента"
        rm -f temp_changed_files.txt temp_changed_extensions.txt
        exit 32
    fi
    log "INFO" "Запуск тонкого клиента 1С:Предприятие: $THIN_CLIENT_CMD ${CLIENT_LAUNCH_KEYS:-}"
    run_1c_command "\"$THIN_CLIENT_CMD\" ENTERPRISE $LAUNCH_CONNECTION ${CLIENT_LAUNCH_KEYS:-}" &
elif [[ "$REOPEN_DESIGNER_AFTER_LOAD" == "true" ]]; then
    if ! prepare_launch_connection designer; then
        log "ERROR" "Загрузка прошла, но конфигуратор не запущен: файловая ИБ осталась за узлом."
        LOAD_HISTORY_REASON="узел ibsrv не остановлен перед запуском конфигуратора"
        rm -f temp_changed_files.txt temp_changed_extensions.txt
        exit 32
    fi
    log "INFO" "Запуск конфигуратора для проверки..."
    run_1c_command "\"$DESIGNER_CMD\" CONFIG $LAUNCH_CONNECTION" &
else
    log "INFO" "Перезапуск конфигуратора/клиента отключен"
fi

timing_mark "завершение"
update_db_label="нет"
[[ "$UPDATE_DB" == "true" ]] && update_db_label="да"
timing_summary "conf: ${file_count} файлов | расширения: ${ext_count} | UpdateDB: ${update_db_label}"


# Журнал загрузок: явная запись на успешном пути (ветки с apache_start снимают
# EXIT-trap через `trap - EXIT` — там cleanup не вызывается). Пишем до rm
# temp-файлов — списки файлов читаются из них.
_LOAD_EXIT_CODE=0
load_history_write

rm -f temp_changed_files.txt temp_changed_extensions.txt
# Ветки с apache_start снимают EXIT-trap (`trap - EXIT`) — cleanup не вызовется,
# а hold оффлайн-цикла снять надо (иначе start из другого треда → rc=4).
release_ibsrv_hold
