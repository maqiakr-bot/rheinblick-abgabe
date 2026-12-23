#!/usr/bin/env bash
# Zweck: Kontrolliertes Nginx-Update und Rollback
# Autor: skyeredstudent (mit KI-Unterstuetzung)
# Datum: 2026-12-19
# Voraussetzungen: Docker Compose, Git, curl, gueltiges Backup
# Beispiele:
#   ./skripte/06_update_rollback.sh precheck BACKUP_ORDNER
#   ./skripte/06_update_rollback.sh update BACKUP_ORDNER
#   ./skripte/06_update_rollback.sh rollback
#   ./skripte/06_update_rollback.sh status

set -euo pipefail

if [[ "${1:-}" == "--help" || "${1:-}" == "-h" ]]; then
    cat <<'HILFE'
Aufruf: ./skripte/06_update_rollback.sh
Befehle:
  precheck BACKUP_ORDNER
  update BACKUP_ORDNER
  rollback
  status
  --help
HILFE
    exit 0
fi
umask 077

cd "$(dirname "$0")/.."
ROOT="$PWD"

BASE="rheinblick/nginx-proxy:1.0"
TARGET="rheinblick/nginx-proxy:1.1"
BASE_REF="22a640b"
UPDATE_REF="92c4fb2"

DC=(docker compose -p rheinblick_portal -f "$ROOT/compose/docker-compose.yml")

EVIDENCE="$ROOT/textdateien/update_rollback_nachweis.txt"
MODE="${1:-}"
BACKUP="${2:-}"
TMP=""
RECOVERY=0

mkdir -p logs
LOG="$ROOT/logs/update_rollback_$(date +%Y%m%d-%H%M%S)_$$.txt"

exec > >(tee -a "$LOG") 2>&1

fail() {
    echo "FEHLER: $*"
    exit 2
}

cleanup() {
    RC=$?

    if [ "$RC" -ne 0 ] && [ "$RECOVERY" = "1" ]; then
        echo "===== AUTOMATISCHER SICHERHEITSROLLBACK ====="
        if "${DC[@]}" up -d --no-deps --no-build \
        --pull never --force-recreate --wait \
        --wait-timeout 90 reverse-proxy; then
            echo "Rueckfallversion gestartet"
        else
            echo "FEHLER: Manueller Rollback erforderlich"
        fi
    fi

    if [ -n "$TMP" ]; then
        rm -f -- "$TMP"
    fi

    echo "Protokoll: $LOG"
    echo "Exitcode: $RC"
    exit "$RC"
}

trap cleanup EXIT

echo "===== RHEINBLICK UPDATE UND ROLLBACK ====="
date -Iseconds
echo "Modus: $MODE"

case "$MODE" in
    precheck|update|rollback|status) ;;
    *) fail "Erlaubt: precheck, update, rollback, status" ;;
esac

test "$(git branch --show-current)" = "main" \
|| fail "Hauptbranch main erforderlich"

git diff --quiet "$BASE_REF" HEAD -- \
compose/docker-compose.yml compose/nginx \
|| fail "Ausgangskonfiguration veraendert"

test -z "$(git status --porcelain -- \
compose/docker-compose.yml compose/nginx)" \
|| fail "Nicht gespeicherte Compose-Aenderungen"

pin_image() {
    local IMAGE="$1"
    local KEY="$2"
    local EXPECTED
    local ACTUAL

    EXPECTED=$(sed -n "s/^${KEY}: //p" "$EVIDENCE" | tail -n 1)

    test -n "$EXPECTED" || fail "Image-Nachweis fehlt"

    ACTUAL=$(docker image inspect "$IMAGE" --format '{{.Id}}') \
    || fail "Image fehlt: $IMAGE"

    test "$EXPECTED" = "$ACTUAL" \
    || fail "Image-ID stimmt nicht ueberein: $IMAGE"

    echo "$IMAGE: Image-ID verifiziert"
}

check_status() {
    local EXPECTED="${1:-}"
    local ACTIVE
    local HEADERS
    local HTTP
    local REDIRECT

    ACTIVE=$(docker inspect rheinblick_portal-reverse-proxy-1 \
    --format '{{.Config.Image}}')

    echo "Aktives Image: $ACTIVE"

    if [ -n "$EXPECTED" ]; then
        test "$ACTIVE" = "$EXPECTED"
    fi

    case "$ACTIVE" in
        "$BASE")
            pin_image "$BASE" "Rueckfall-Image-ID"
            ;;
        "$TARGET")
            pin_image "$TARGET" "Update-Image-ID"
            ;;
        *)
            fail "Unbekannte aktive Version"
            ;;
    esac

    test "$(docker inspect rheinblick_portal-reverse-proxy-1 \
    --format '{{.Image}}')" = \
    "$(docker image inspect "$ACTIVE" --format '{{.Id}}')"

    for SERVICE in database portal reverse-proxy; do
        HEALTH=$(docker inspect "rheinblick_portal-${SERVICE}-1" \
        --format '{{.State.Health.Status}}')

        echo "$SERVICE: $HEALTH"
        test "$HEALTH" = "healthy"
    done

    HEADERS=$(curl -fsS --max-time 20 \
    --cacert zertifikate/ca/ca.crt \
    --resolve portal.rheinblick.test:443:127.0.0.1 \
    -D - -o /dev/null \
    https://portal.rheinblick.test/wp-login.php)

    HTTP=$(printf '%s\n' "$HEADERS" | awk 'NR==1 {print $2}')

    test "$HTTP" = "200"

    echo "HTTPS: $HTTP"

    REDIRECT=$(curl -sS --max-time 20 \
    --resolve portal.rheinblick.test:80:127.0.0.1 \
    -o /dev/null -w '%{http_code}' \
    http://portal.rheinblick.test/wp-login.php)

    test "$REDIRECT" = "301"

    echo "HTTP-Weiterleitung: $REDIRECT"

    if [ "$ACTIVE" = "$TARGET" ]; then
        printf '%s\n' "$HEADERS" | \
        grep -iE '^x-content-type-options:[[:space:]]*nosniff[[:space:]]*$' \
        >/dev/null

        echo "Sicherheitsheader: nosniff vorhanden"
    fi
}

precheck() {
    echo "===== VORPRUEFUNGEN ====="

    test -d "$BACKUP" || fail "Backup-Ordner fehlt"

    test -f "$BACKUP/COMPLETE" \
    || fail "Backup nicht vollstaendig"

    for FILE in datenbank.sql.gpg wordpress.tar.gz.gpg \
    konfiguration.tar.gz.gpg zertifikate.tar.gz.gpg SHA256SUMS; do
        test -s "$BACKUP/$FILE" \
        || fail "Backup-Datei fehlt: $FILE"
    done

    (
        cd "$BACKUP"
        sha256sum -c SHA256SUMS
    ) || fail "Backup-Pruefsummen fehlerhaft"

    FREE=$(df -Pm "$ROOT" | awk 'NR==2 {print $4}')

    test "$FREE" -ge 1024 \
    || fail "Nicht genug freier WSL-Speicher"

    echo "Freier WSL-Speicher: $FREE MiB"

    git log -1 --oneline

    pin_image "$BASE" "Rueckfall-Image-ID"
    pin_image "$TARGET" "Update-Image-ID"

    "${DC[@]}" config --quiet

    check_status "$BASE"

    echo "Vorpruefungen bestanden"
}

snapshot() {
    docker inspect rheinblick_portal-database-1 \
    --format '{{.Id}} {{.State.StartedAt}}' || return 1

    docker inspect rheinblick_portal-portal-1 \
    --format '{{.Id}} {{.State.StartedAt}}' || return 1

    docker exec --user 33:33 rheinblick_portal-portal-1 \
    sha256sum \
    /var/www/html/wp-content/uploads/2026/12/Testdatei_Zugriffsschutz.pdf
}

case "$MODE" in

    precheck)
        precheck
        ;;

    status)
        check_status
        ;;

    update)
        precheck

        read -r -p "Update bestaetigen (UPDATE): " CONFIRM
        test "$CONFIRM" = "UPDATE" || fail "Update abgebrochen"

        BEFORE=$(snapshot)

        TMP=$(mktemp "$ROOT/compose/.ap14.XXXXXX.tmp")

        git show "$UPDATE_REF:compose/docker-compose.yml" > "$TMP"

        CANDIDATE=(docker compose -p rheinblick_portal \
        --project-directory "$ROOT/compose" -f "$TMP")

        "${CANDIDATE[@]}" config --quiet

        RECOVERY=1

        echo "===== UPDATE INSTALLIEREN ====="

        "${CANDIDATE[@]}" up -d --no-deps --no-build \
        --pull never --force-recreate --wait \
        --wait-timeout 90 reverse-proxy

        check_status "$TARGET"

        AFTER=$(snapshot)

        test "$BEFORE" = "$AFTER"

        echo "Datenbank, WordPress und PDF unveraendert"

        RECOVERY=0

        echo "Update erfolgreich"
        ;;

    rollback)
        pin_image "$BASE" "Rueckfall-Image-ID"

        read -r -p "Rollback bestaetigen (ROLLBACK): " CONFIRM
        test "$CONFIRM" = "ROLLBACK" || fail "Rollback abgebrochen"

        BEFORE=$(snapshot)

        echo "===== ROLLBACK INSTALLIEREN ====="

        "${DC[@]}" up -d --no-deps --no-build \
        --pull never --force-recreate --wait \
        --wait-timeout 90 reverse-proxy

        check_status "$BASE"

        AFTER=$(snapshot)

        test "$BEFORE" = "$AFTER"

        echo "Datenbank, WordPress und PDF unveraendert"
        echo "Rollback erfolgreich"
        ;;
esac

echo "===== ALLE PRUEFUNGEN BESTANDEN ====="
