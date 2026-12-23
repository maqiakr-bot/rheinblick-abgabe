#!/usr/bin/env bash
# Zweck: Wiederanlauf nach Windows-Anmeldung
# Autor: skyredstudent (mit KI-Unterstuetzung)
# Datum: 2026-12-19
# Voraussetzung: Docker-Desktop-Autostart und WSL-Integration
# Beispiel: ./skripte/lib/host_autostart.sh

set -euo pipefail
umask 077

cd "$(dirname "$0")/../.."

mkdir -p logs

LOG="logs/host_autostart_$(date +%Y%m%d-%H%M%S)_$$.txt"

exec > >(tee -a "$LOG") 2>&1

trap 'RC=$?; echo "Protokoll: $LOG"; echo "Exitcode: $RC"; exit "$RC"' EXIT

echo "===== RHEINBLICK HOST AUTOSTART ====="
date -Iseconds

test "$(git branch --show-current)" = "main"

test -z "$(git status --porcelain -- \
compose/docker-compose.yml compose/nginx)"

echo "===== AUF DOCKER ENGINE WARTEN ====="

ENGINE_READY=0

for I in $(seq 1 90); do
    if docker info >/dev/null 2>&1; then
        ENGINE_READY=1
        break
    fi
    sleep 2
done

test "$ENGINE_READY" = "1"

echo "Docker Engine erreichbar"

sleep 20

echo "===== CONTAINER UND BIND-MOUNTS PRUEFEN ====="

for I in $(seq 1 36); do
    READY=1
    MOUNT_FAILURE=0
    STOPPED=0
    OTHER_FAILURE=0

    for SERVICE in database portal reverse-proxy; do
        NAME="rheinblick_portal-${SERVICE}-1"

        if ! docker inspect "$NAME" >/dev/null 2>&1; then
            echo "Container fehlt: $NAME"
            echo "Kein automatisches Erstellen eines entfernten Stacks"
            exit 0
        fi

        case "$SERVICE" in
            database) EXPECTED="mariadb:11.4.12" ;;
            portal) EXPECTED="wordpress:6.9.4-php8.3-apache" ;;
            reverse-proxy) EXPECTED="rheinblick/nginx-proxy:1.0" ;;
        esac

        ACTIVE=$(docker inspect "$NAME" --format '{{.Config.Image}}')

        test "$ACTIVE" = "$EXPECTED" || {
            echo "Unerwartete Version: $ACTIVE"
            exit 2
        }

        STATUS=$(docker inspect "$NAME" \
        --format '{{.State.Status}}')

        CODE=$(docker inspect "$NAME" \
        --format '{{.State.ExitCode}}')

        ERROR=$(docker inspect "$NAME" \
        --format '{{.State.Error}}')

        HEALTH=$(docker inspect "$NAME" \
        --format '{{if .State.Health}}{{.State.Health.Status}}{{end}}')

        echo "$SERVICE: $STATUS $HEALTH | Exitcode: $CODE"

        if [ "$STATUS" != "running" ] || [ "$HEALTH" != "healthy" ]; then
            READY=0
        fi

        if [ "$STATUS" = "exited" ]; then
            if [ "$CODE" = "127" ] && \
            [[ "$ERROR" == *docker-desktop-bind-mounts* ]]; then
                MOUNT_FAILURE=1
            elif [ "$CODE" = "0" ] && [ -z "$ERROR" ]; then
                STOPPED=1
            else
                OTHER_FAILURE=1
            fi
        fi
    done

    if [ "$READY" = "1" ]; then
        echo "Alle Container bereits healthy"
        ./skripte/05_health_report.sh
        exit 0
    fi

    if [ "$STOPPED" = "1" ]; then
        echo "Gestoppter Container erkannt"
        echo "Kein automatischer Start"
        exit 0
    fi

    if [ "$MOUNT_FAILURE" = "1" ] && [ "$OTHER_FAILURE" = "0" ]; then
        echo "===== BEKANNTER WSL-MOUNT-FEHLER ERKANNT ====="

        ./skripte/01_stack_start.sh --check-only

        docker compose -p rheinblick_portal \
        -f compose/docker-compose.yml up -d \
        --no-build --pull never --force-recreate \
        --wait --wait-timeout 180

        ./skripte/05_health_report.sh

        echo "===== AUTOMATISCHE WIEDERHERSTELLUNG ERFOLGREICH ====="
        exit 0
    fi

    sleep 5
done

echo "FEHLER: Automatischer Wiederanlauf nicht erfolgreich"
exit 2
