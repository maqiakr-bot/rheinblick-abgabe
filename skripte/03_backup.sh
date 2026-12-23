#!/usr/bin/env bash
# Zweck: Verschluesseltes Backup des Rheinblick-Stacks
# Projektbearbeiter: Aqib Ak
# Datum: 19.12.2026
# Voraussetzungen: Docker Compose, GPG, Bash, curl
# Aufruf: ./skripte/03_backup.sh

set -euo pipefail
umask 077

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$ROOT"

MIN_FREE=1024

case "${1:-}" in
    --help|-h)
        echo "Aufruf: $0 [--min-free-mib MIB]"
        exit 0
        ;;
    --min-free-mib)
        if [[ $# -ne 2 || ! "$2" =~ ^[1-9][0-9]{0,8}$ ]]; then
            echo "Ungueltige Speicheranforderung"
            exit 2
        fi
        MIN_FREE="$2"
        ;;
    "")
        ;;
    *)
        echo "Unbekannte Option"
        exit 2
        ;;
esac

BASE="$HOME/rheinblick-sicherungen"

mkdir -p "$BASE" logs
chmod 700 "$BASE"

LOG="logs/backup_$(date +%Y%m%d-%H%M%S)_$$.txt"

exec > >(tee -a "$LOG") 2>&1

DC=(docker compose -p rheinblick_portal -f compose/docker-compose.yml)

DB="rheinblick_portal-database-1"
WP="rheinblick_portal-portal-1"
PROXY="rheinblick_portal-reverse-proxy-1"

NEED_START=0
HELPER=""
PASS=""
PASS2=""

cleanup() {
    RC=$?
    trap - EXIT
    unset PASS PASS2

    if [[ -n "${HELPER:-}" ]]; then
        docker stop -t 2 "$HELPER" >/dev/null 2>&1 || true
    fi

    if (( NEED_START == 1 )); then
        echo "Sicherheitsfunktion: Portal wieder starten"
        "${DC[@]}" start portal || RC=1
    fi

    if (( RC != 0 )); then
        echo "Backup fehlgeschlagen: Exitcode $RC"
    fi

    exit "$RC"
}

trap cleanup EXIT
trap 'exit 130' INT
trap 'exit 143' TERM

echo "===== RHEINBLICK BACKUP ====="
date -Iseconds

echo "===== VORPRUEFUNGEN ====="

for PROGRAMM in docker gpg sha256sum curl; do
    command -v "$PROGRAMM" >/dev/null || exit 2
done

docker info >/dev/null 2>&1 || exit 2
"${DC[@]}" config --quiet || exit 2

FREE=$(df -Pk "$BASE" | awk 'NR==2 {print $4}')

if (( FREE < MIN_FREE * 1024 )); then
    echo "FEHLER: Nicht genug freier Speicher"
    exit 2
fi

echo "Freier Speicher ausreichend"

for NAME in "$DB" "$WP" "$PROXY"; do
    STATUS=$(docker inspect --format \
    '{{.State.Status}} {{.State.Health.Status}}' "$NAME")

    if [[ "$STATUS" != "running healthy" ]]; then
        echo "FEHLER: $NAME nicht betriebsbereit"
        exit 2
    fi
done

VOLUME=$(docker inspect --format \
'{{range .Mounts}}{{if eq .Destination "/var/www/html"}}{{.Name}}{{end}}{{end}}' \
"$WP")

test "$VOLUME" = "rheinblick_portal_wordpress_data"

IMAGE=$(docker inspect --format '{{.Config.Image}}' "$WP")

docker image inspect "$IMAGE" >/dev/null

echo "===== BACKUP PASSPHRASE ====="

read -rs -p "Sichere Backup-Passphrase: " PASS < /dev/tty
echo

read -rs -p "Passphrase wiederholen: " PASS2 < /dev/tty
echo

if [[ "$PASS" != "$PASS2" || ${#PASS} -lt 12 ]]; then
    echo "FEHLER: Passphrase ungleich oder zu kurz"
    exit 2
fi

unset PASS2

OUT=$(mktemp -d "$BASE/backup-$(date +%Y%m%d-%H%M%S).XXXXXX")

encrypt() {
    gpg --batch --pinentry-mode loopback \
    --passphrase-fd 3 \
    --symmetric --cipher-algo AES256 \
    --output "$1" 3<<<"$PASS"
}

decrypt() {
    gpg --batch --pinentry-mode loopback \
    --passphrase-fd 3 --decrypt "$1" 3<<<"$PASS"
}

echo "===== PORTAL FUER BACKUP STOPPEN ====="

NEED_START=1
"${DC[@]}" stop portal

echo "===== DATENBANK SICHERN ====="

docker exec -i --user 0 "$DB" sh -s <<'SQL' | encrypt "$OUT/datenbank.sql.gpg"
set -eu
umask 077

CFG=$(mktemp)
trap 'rm -f "$CFG"' EXIT

printf '[client]\nuser=root\npassword=%s\n' \
"$(cat /run/secrets/db_root_password)" > "$CFG"

mariadb-dump --defaults-file="$CFG" \
--protocol=TCP --host=127.0.0.1 \
--single-transaction --quick \
--databases rheinblick_portal
SQL

echo "===== WORDPRESS VOLUME SICHERN ====="

HELPER=$(docker run -d --rm --pull never \
--network none --read-only \
--cpus 0.5 --memory 256m \
--mount "type=volume,source=$VOLUME,target=/var/www/html,readonly" \
--entrypoint /bin/sh "$IMAGE" -c 'exec sleep 600')

docker exec "$HELPER" tar -czf - -C /var/www/html . |
gpg --batch --pinentry-mode loopback \
--passphrase-fd 3 --symmetric --cipher-algo AES256 \
--output "$OUT/wordpress.tar.gz.gpg" 3<<<"$PASS"

docker stop -t 2 "$HELPER" >/dev/null
HELPER=""

echo "===== PORTAL WIEDER STARTEN ====="

"${DC[@]}" start portal

for i in $(seq 1 36); do
    STATUS=$(docker inspect --format '{{.State.Health.Status}}' "$WP")
    [[ "$STATUS" == "healthy" ]] && break
    sleep 5
done

test "$STATUS" = "healthy"

NEED_START=0

echo "===== KONFIGURATION SICHERN ====="

tar -czf - compose .gitignore |
encrypt "$OUT/konfiguration.tar.gz.gpg"

echo "===== ZERTIFIKATE SICHERN ====="

tar -czf - zertifikate |
encrypt "$OUT/zertifikate.tar.gz.gpg"

echo "===== PRUEFSUMMEN ERSTELLEN ====="

(
    cd "$OUT"
    sha256sum *.gpg > SHA256SUMS
    sha256sum -c SHA256SUMS
)

echo "===== ENTSCHLUESSELUNG PRUEFEN ====="

decrypt "$OUT/datenbank.sql.gpg" > /dev/null

for ARCHIV in wordpress konfiguration zertifikate; do
    decrypt "$OUT/$ARCHIV.tar.gz.gpg" | tar -tzf - > /dev/null
    echo "$ARCHIV: OK"
done

echo "===== HTTPS NACHTEST ====="

CODE=$(curl -sS --max-time 15 \
--cacert zertifikate/ca/ca.crt \
--resolve portal.rheinblick.test:443:127.0.0.1 \
-o /dev/null -w "%{http_code}" \
https://portal.rheinblick.test/wp-login.php)

echo "HTTP-Status: $CODE"
test "$CODE" = "200"

date -Iseconds > "$OUT/COMPLETE"

echo "===== BACKUP ERFOLGREICH ====="

ls -lh "$OUT"

echo "Speicherort: $OUT"
echo "Protokoll: $LOG"
