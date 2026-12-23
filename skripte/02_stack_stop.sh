#!/usr/bin/env bash
# Zweck: Kontrolliertes Stoppen des Rheinblick-Portals
# Autor: skyeredstudent (mit KI-Unterstuetzung)
# Datum: 2026-12-19
# Voraussetzungen: Docker Compose und Git
# Beispiele:
#   ./skripte/02_stack_stop.sh stop
#   ./skripte/02_stack_stop.sh down

set -euo pipefail

if [[ "${1:-}" == "--help" || "${1:-}" == "-h" ]]; then
    cat <<'HILFE'
Aufruf: ./skripte/02_stack_stop.sh [stop|down]
Optionen: --help
Volumes und Images bleiben erhalten.
HILFE
    exit 0
fi
umask 077

cd "$(dirname "$0")/.."

PROJECT="rheinblick_portal"

DC=(docker compose -p "$PROJECT" -f compose/docker-compose.yml)

mkdir -p logs

LOG="logs/stack_stop_$(date +%Y%m%d-%H%M%S)_$$.txt"

exec > >(tee -a "$LOG") 2>&1

trap 'RC=$?; echo "Protokoll: $LOG"; echo "Exitcode: $RC"; exit "$RC"' EXIT

fail() {
    echo "FEHLER: $*"
    exit 2
}

MODE="${1:-stop}"

echo "===== RHEINBLICK STACK STOP ====="
date -Iseconds
echo "Modus: $MODE"

test "$#" -le 1 || fail "Zu viele Parameter"

case "$MODE" in
    stop|down) ;;
    *) fail "Erlaubte Betriebsarten: stop oder down" ;;
esac

echo "===== VORAUSSETZUNGEN PRUEFEN ====="

docker info >/dev/null 2>&1 \
|| fail "Docker nicht erreichbar"

test "$(git branch --show-current)" = "main" \
|| fail "Hauptbranch main erforderlich"

"${DC[@]}" config --quiet

echo "===== VOLUMES VORHER ====="

VOLUMES_BEFORE=$(docker volume ls \
--filter "label=com.docker.compose.project=$PROJECT" \
--format '{{.Name}}' | sort)

for VOLUME in mariadb_data wordpress_data nginx_logs; do
    docker volume inspect "${PROJECT}_${VOLUME}" >/dev/null \
    || fail "Volume fehlt: $VOLUME"
done

printf '%s\n' "$VOLUMES_BEFORE"

echo "===== AUSGANGSSTATUS ====="

"${DC[@]}" ps -a

case "$MODE" in
    stop)
        read -r -p "Stack stoppen? Tippe STOP: " CONFIRM

        test "$CONFIRM" = "STOP" \
        || fail "Vorgang abgebrochen"

        echo "===== CONTAINER STOPPEN ====="

        "${DC[@]}" stop --timeout 30
        ;;

    down)
        read -r -p "Container entfernen, Volumes behalten? Tippe DOWN: " CONFIRM

        test "$CONFIRM" = "DOWN" \
        || fail "Vorgang abgebrochen"

        echo "===== STACK OHNE VOLUME-LOESCHUNG ENTFERNEN ====="

        "${DC[@]}" down --timeout 30
        ;;
esac

echo "===== CONTAINER STATUS PRUEFEN ====="

"${DC[@]}" ps -a

RUNNING=$(docker ps \
--filter "label=com.docker.compose.project=$PROJECT" \
--format '{{.Names}}')

test -z "$RUNNING" \
|| fail "Mindestens ein Container laeuft noch"

echo "Keine laufenden Hauptportal-Container"

if [ "$MODE" = "down" ]; then
    REMAINING=$(docker ps -a \
    --filter "label=com.docker.compose.project=$PROJECT" \
    --format '{{.Names}}')

    test -z "$REMAINING" \
    || fail "Mindestens ein Container ist noch vorhanden"

    echo "Stack-Container entfernt"
fi

echo "===== VOLUMES NACHHER ====="

VOLUMES_AFTER=$(docker volume ls \
--filter "label=com.docker.compose.project=$PROJECT" \
--format '{{.Name}}' | sort)

test "$VOLUMES_BEFORE" = "$VOLUMES_AFTER" \
|| fail "Volume-Bestand veraendert"

printf '%s\n' "$VOLUMES_AFTER"

echo "Alle Projekt-Volumes weiterhin vorhanden"

echo "===== IMAGES PRUEFEN ====="

for IMAGE in \
mariadb:11.4.12 \
wordpress:6.9.4-php8.3-apache \
rheinblick/nginx-proxy:1.0; do

    docker image inspect "$IMAGE" >/dev/null \
    || fail "Image fehlt: $IMAGE"

    echo "Image vorhanden: $IMAGE"
done

echo "===== STACK STOP ERFOLGREICH ====="
