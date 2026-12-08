#!/usr/bin/env bash
# Запуск PostgreSQL в Docker и применение скриптов из init/

set -euo pipefail

CONTAINER_NAME="sport-store-db"
IMAGE="postgres:16"
DB_NAME="sportstore"
DB_USER="postgres"
DB_PASSWORD="postgres"
PORT="5432"
VOLUME_NAME="sport-store-data"

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
INIT_DIR="${SCRIPT_DIR}/init"
PROCEDURES_DIR="${SCRIPT_DIR}/procedures"
TRIGGERS_DIR="${SCRIPT_DIR}/triggers"

usage() {
    cat <<EOF
Использование: $0 [OPTIONS]

Опции:
  --reset          Удалить существующий контейнер и volume перед запуском
  --no-procedures  Не запускать скрипты из procedures/
  --no-triggers    Не запускать скрипты из triggers/
  --help           Показать эту справку
EOF
}

RESET=false
RUN_PROCEDURES=true
RUN_TRIGGERS=true

while [[ $# -gt 0 ]]; do
    case $1 in
        --reset) RESET=true; shift ;;
        --no-procedures) RUN_PROCEDURES=false; shift ;;
        --no-triggers) RUN_TRIGGERS=false; shift ;;
        --help) usage; exit 0 ;;
        *) echo "Неизвестный аргумент: $1"; usage; exit 1 ;;
    esac
done

if ! command -v docker &>/dev/null; then
    echo "Docker не установлен"
    exit 1
fi

if [[ "$RESET" == true ]]; then
    echo "Удаление существующего контейнера и volume..."
    docker rm -f "$CONTAINER_NAME" 2>/dev/null || true
    docker volume rm "$VOLUME_NAME" 2>/dev/null || true
fi

if docker ps -a --format '{{.Names}}' | grep -q "^${CONTAINER_NAME}$"; then
    if docker ps --format '{{.Names}}' | grep -q "^${CONTAINER_NAME}$"; then
        echo "Контейнер $CONTAINER_NAME уже запущен"
    else
        echo "Запуск существующего контейнера $CONTAINER_NAME..."
        docker start "$CONTAINER_NAME"
    fi
else
    echo "Создание и запуск контейнера $CONTAINER_NAME..."
    docker run -d \
        --name "$CONTAINER_NAME" \
        -e POSTGRES_PASSWORD="$DB_PASSWORD" \
        -e POSTGRES_DB="$DB_NAME" \
        -p "${PORT}:5432" \
        -v "${VOLUME_NAME}:/var/lib/postgresql/data" \
        "$IMAGE"
fi

echo "Ожидание готовности PostgreSQL..."
for i in {1..30}; do
    if docker exec "$CONTAINER_NAME" pg_isready -U "$DB_USER" -d "$DB_NAME" &>/dev/null; then
        echo "PostgreSQL готов"
        break
    fi
    if [[ $i -eq 30 ]]; then
        echo "Таймаут ожидания PostgreSQL"
        exit 1
    fi
    sleep 1
done

run_sql_file() {
    local file="$1"
    echo "Выполнение $(basename "$file")..."
    docker exec -i "$CONTAINER_NAME" psql -U "$DB_USER" -d "$DB_NAME" < "$file"
}

if [[ -d "$INIT_DIR" ]]; then
    for f in "$INIT_DIR"/*.sql; do
        [[ -f "$f" ]] || continue
        run_sql_file "$f"
    done
else
    echo "Директория init/ не найдена"
    exit 1
fi

if [[ "$RUN_PROCEDURES" == true && -d "$PROCEDURES_DIR" ]]; then
    echo "Выполнение процедур..."
    for f in "$PROCEDURES_DIR"/*.sql; do
        [[ -f "$f" ]] || continue
        if [[ "$(basename "$f")" == test_* ]]; then
            continue
        fi
        run_sql_file "$f"
    done
fi

if [[ "$RUN_TRIGGERS" == true && -d "$TRIGGERS_DIR" ]]; then
    echo "Выполнение триггеров..."
    for f in "$TRIGGERS_DIR"/*.sql; do
        [[ -f "$f" ]] || continue
        if [[ "$(basename "$f")" == test_* ]]; then
            continue
        fi
        run_sql_file "$f"
    done
fi

echo ""
echo "База данных готова."
echo "Подключение: psql -h localhost -p $PORT -U $DB_USER -d $DB_NAME"
echo "Пароль: $DB_PASSWORD"
echo "Контейнер: $CONTAINER_NAME"
