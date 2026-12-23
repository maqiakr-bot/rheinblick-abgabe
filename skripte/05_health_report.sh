#!/usr/bin/env bash
# Zweck: Health- und Betriebsstatus des Rheinblick-Portals
# Autor: skyeredstudent (mit KI-Unterstuetzung)
# Datum: 2026-12-19
# Voraussetzungen: Docker Compose, curl, gueltiges CA-Zertifikat
# Beispiel: ./skripte/05_health_report.sh

set -uo pipefail
umask 077

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)" || exit 2
cd "$ROOT" || exit 2

PORT=443

case "${1:-}" in
    --help|-h)
        echo "Aufruf: $0 [--https-port PORT]"
        echo "Exitcodes: 0=OK, 1=Warnung/Fehler, 2=Vorpruefung fehlgeschlagen"
        exit 0
        ;;
    --https-port)
        if [[ $# -ne 2 || ! "$2" =~ ^[1-9][0-9]{0,4}$ ]]; then
            echo "Ungueltiger Port"
            exit 2
        fi
        PORT="$2"
        if (( PORT > 65535 )); then
            echo "Ungueltiger HTTPS-Port: $PORT (erlaubt: 1-65535)" >&2
            exit 2
        fi
        ;;
    "")
        ;;
    *)
        echo "Unbekannte Option. Verwende --help"
        exit 2
        ;;
esac

mkdir -p logs || exit 2

REPORT="logs/health_report_$(date +%Y%m%d-%H%M%S)_$$.txt"

DC=(docker compose -p rheinblick_portal -f compose/docker-compose.yml)

CONTAINER=(
    rheinblick_portal-reverse-proxy-1
    rheinblick_portal-portal-1
    rheinblick_portal-database-1
)

run_report() {
    RC=0

    echo "===== RHEINBLICK HEALTH REPORT ====="
    date -Iseconds

    echo "===== VORPRUEFUNGEN ====="

    for PROGRAMM in docker curl df; do
        if ! command -v "$PROGRAMM" >/dev/null; then
            echo "FEHLER: $PROGRAMM fehlt"
            return 2
        fi
    done

    if ! docker info >/dev/null 2>&1; then
        echo "FEHLER: Docker nicht erreichbar"
        return 2
    fi

    if ! "${DC[@]}" config --quiet; then
        echo "FEHLER: Compose-Konfiguration"
        return 2
    fi

    echo "===== SERVICE STATUS ====="

    "${DC[@]}" ps -a || RC=1

    echo "===== HEALTH STATUS ====="

    for NAME in "${CONTAINER[@]}"; do
        if STATUS=$(docker inspect --format \
        '{{.State.Status}} {{if .State.Health}}{{.State.Health.Status}}{{else}}none{{end}}' \
        "$NAME" 2>/dev/null); then

            echo "$NAME: $STATUS"

            if [[ "$STATUS" != "running healthy" ]]; then
                RC=1
            fi
        else
            echo "FEHLER: $NAME fehlt"
            RC=1
        fi
    done

    echo "===== CPU UND RAM ====="

    docker stats --no-stream \
    --format 'table {{.Name}}\t{{.CPUPerc}}\t{{.MemUsage}}' \
    "${CONTAINER[@]}" || RC=1

    echo "===== SPEICHERPLATZ ====="

    df -h "$ROOT" || RC=1

    USED=$(df -P "$ROOT" | awk 'NR==2 {gsub(/%/,"",$5); print $5}')

    if [[ "$USED" =~ ^[0-9]+$ ]]; then
        if (( USED >= 90 )); then
            echo "KRITISCH: Speicherbelegung ab 90 Prozent"
            RC=1
        elif (( USED >= 80 )); then
            echo "WARNUNG: Speicherbelegung ab 80 Prozent"
            RC=1
        fi
    else
        RC=1
    fi

    echo "===== VOLUMES ====="

    docker volume ls \
    --filter label=com.docker.compose.project=rheinblick_portal || RC=1

    echo "===== HTTPS ERREICHBARKEIT ====="

    if CODE=$(curl -sS --max-time 10 \
    --cacert zertifikate/ca/ca.crt \
    --resolve "portal.rheinblick.test:$PORT:127.0.0.1" \
    -o /dev/null -w "%{http_code}" \
    "https://portal.rheinblick.test:$PORT/wp-login.php"); then

        echo "HTTP-Status: $CODE"

        if [[ "$CODE" != "200" ]]; then
            RC=1
        fi
    else
        echo "FEHLER: HTTPS nicht erreichbar"
        RC=1
    fi

    echo "===== GESAMTERGEBNIS ====="

    if (( RC == 0 )); then
        echo "OK: Alle Pruefungen bestanden"
    else
        echo "WARNUNG: Mindestens eine Pruefung fehlgeschlagen"
    fi

    return "$RC"
}

run_report 2>&1 | tee "$REPORT"

RESULT=("${PIPESTATUS[@]}")

echo "Bericht gespeichert: $REPORT"

if (( RESULT[1] != 0 )); then
    exit 2
fi

exit "${RESULT[0]}"
