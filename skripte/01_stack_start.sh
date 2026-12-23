#!/usr/bin/env bash
# Zweck: Gepruefter Start des Rheinblick-Portals
# Autor: skyeredstudent (mit KI-Unterstuetzung)
# Datum: 2026-12-19
# Voraussetzungen: Docker Compose, Git, curl, ss
# Beispiele:
#   ./skripte/01_stack_start.sh
#   ./skripte/01_stack_start.sh --check-only
#   ./skripte/01_stack_start.sh --min-free-mib 2048

set -euo pipefail

if [[ "${1:-}" == "--help" || "${1:-}" == "-h" ]]; then
    cat <<'HILFE'
Aufruf: ./skripte/01_stack_start.sh
Optionen: --check-only | --min-free-mib MIB | --help
HILFE
    exit 0
fi
umask 077

cd "$(dirname "$0")/.."

DC=(docker compose -p rheinblick_portal -f compose/docker-compose.yml)

mkdir -p logs

LOG="logs/stack_start_$(date +%Y%m%d-%H%M%S)_$$.txt"

exec > >(tee -a "$LOG") 2>&1

trap 'RC=$?; echo "Protokoll: $LOG"; echo "Exitcode: $RC"; exit "$RC"' EXIT

fail() {
    echo "FEHLER: $*"
    exit 2
}

CHECK_ONLY=0
MIN_FREE=1024

while [ "$#" -gt 0 ]; do
    case "$1" in
        --check-only)
            CHECK_ONLY=1
            ;;
        --min-free-mib)
            [[ $# -ge 2 && $2 =~ ^[0-9]+$ ]] \
            || fail "Ungueltige Speicherangabe"
            MIN_FREE="$2"
            shift
            ;;
        *)
            fail "Unbekannter Parameter: $1"
            ;;
    esac
    shift
done

echo "===== RHEINBLICK STACK START ====="
date -Iseconds

echo "===== VORAUSSETZUNGEN PRUEFEN ====="

for CMD in docker git curl ss; do
    command -v "$CMD" >/dev/null \
    || fail "Programm fehlt: $CMD"
done

docker info >/dev/null 2>&1 \
|| fail "Docker nicht erreichbar"

docker compose version

test "$(git branch --show-current)" = "main" \
|| fail "Hauptbranch main erforderlich"

echo "===== FREIEN SPEICHER PRUEFEN ====="

FREE=$(df -Pm "$PWD" | awk 'NR==2 {print $4}')

test "$FREE" -ge "$MIN_FREE" \
|| fail "Nicht genug freier WSL-Speicher"

echo "Freier WSL-Speicher: $FREE MiB"

echo "===== DATEIEN UND SECRETS PRUEFEN ====="

for FILE in \
compose/docker-compose.yml \
compose/secrets/db_root_password.txt \
compose/secrets/db_user_password.txt \
compose/certs/portal.crt \
compose/certs/portal.key \
zertifikate/ca/ca.crt \
compose/healthchecks/database_healthcheck.sh \
compose/healthchecks/portal_healthcheck.sh \
compose/healthchecks/proxy_healthcheck.sh \
compose/wordpress/.htaccess \
compose/wordpress/protected-download.php; do

    test -s "$FILE" || fail "Datei fehlt oder leer: $FILE"
    echo "Vorhanden: $FILE"
done

echo "===== COMPOSE KONFIGURATION PRUEFEN ====="

"${DC[@]}" config --quiet

echo "Compose-Konfiguration OK"

echo "===== LOKALE IMAGES PRUEFEN ====="

IMAGES=$("${DC[@]}" config --images)

test -n "$IMAGES" || fail "Keine Images gefunden"

while IFS= read -r IMAGE; do
    docker image inspect "$IMAGE" >/dev/null \
    || fail "Lokales Image fehlt: $IMAGE"

    echo "Image vorhanden: $IMAGE"
done <<< "$IMAGES"

echo "===== PORTS 80 UND 443 PRUEFEN ====="

PORTS=$(docker ps --format '{{.Names}} {{.Ports}}')

if printf '%s\n' "$PORTS" | \
awk '$1 != "rheinblick_portal-reverse-proxy-1"' | \
grep -Eq ':(80|443)->'; then
    fail "Portkonflikt mit anderem Docker-Container"
fi

PROXY_STATE=$(docker inspect rheinblick_portal-reverse-proxy-1 \
--format '{{.State.Running}} {{.Config.Image}}' 2>/dev/null || true)

if [[ "$PROXY_STATE" == true* ]]; then
    test "$PROXY_STATE" = "true rheinblick/nginx-proxy:1.0" \
    || fail "Unerwartete aktive Proxy-Version"

    echo "Ports werden bereits vom eigenen Proxy verwendet"
else
    LISTENERS=$(ss -H -ltn '( sport = :80 or sport = :443 )')

    test -z "$LISTENERS" \
    || fail "Port 80 oder 443 bereits im WSL-System belegt"

    echo "Keine lokalen Portkonflikte festgestellt"
fi

if [ "$CHECK_ONLY" = "1" ]; then
    echo "===== VORPRUEFUNGEN BESTANDEN ====="
    exit 0
fi

echo "===== STACK STARTEN ====="

"${DC[@]}" up -d --no-build --pull never \
--wait --wait-timeout 180

echo "===== CONTAINER STATUS ====="

"${DC[@]}" ps

for SERVICE in database portal reverse-proxy; do
    HEALTH=$(docker inspect "rheinblick_portal-${SERVICE}-1" \
    --format '{{.State.Health.Status}}')

    echo "$SERVICE: $HEALTH"
    test "$HEALTH" = "healthy"
done

echo "===== HTTPS FUNKTIONSTEST ====="

HTTP=$(curl -fsS --max-time 20 \
--cacert zertifikate/ca/ca.crt \
--resolve portal.rheinblick.test:443:127.0.0.1 \
-o /dev/null -w '%{http_code}' \
https://portal.rheinblick.test/wp-login.php)

test "$HTTP" = "200"

echo "HTTP-Status: $HTTP"

echo "===== STACK START ERFOLGREICH ====="
