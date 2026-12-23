#!/usr/bin/env bash
# Zweck: Datenimport in isolierte Rheinblick-Testinstanz
# Projektbearbeiter: Aqib Ak
# Datum: 19.12.2026
# Aufruf: ueber 04_restore.sh --import TEST_ORDNER

set -euo pipefail
umask 077

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
cd "$ROOT"

WORK=$(realpath -e "$1")

[[ "$WORK" == "$HOME/rheinblick-restore-tests/"* ]]

PROJECT=$(sed -n 's/^Projekt=//p' "$WORK/restore-info.txt")
SRC=$(sed -n 's/^Backup=//p' "$WORK/restore-info.txt")

[[ "$PROJECT" =~ ^rheinblick_restore_[0-9]{14}_[0-9]+$ ]]
[[ "$SRC" == "$HOME/rheinblick-sicherungen/"* ]]

test -f "$SRC/COMPLETE"

LOG="logs/restore_import_$(date +%Y%m%d-%H%M%S)_$$.txt"

exec > >(tee -a "$LOG") 2>&1

DC=(docker compose -p "$PROJECT"
    --project-directory "$WORK/compose"
    -f "$WORK/compose/docker-compose.yml")

DB="$PROJECT-database-1"
WP="$PROJECT-portal-1"
VOLUME="${PROJECT}_wordpress_data"

echo "===== RESTORE SICHERHEITSPRUEFUNG ====="

"${DC[@]}" config --format json |
python3 -c '
import json, sys
from pathlib import Path

cfg = json.load(sys.stdin)
root = Path(sys.argv[1]).resolve()
project = sys.argv[2]

assert cfg["name"] == project

for kind in ("volumes", "networks"):
    for name, item in cfg[kind].items():
        assert item["name"] == project + "_" + name
        assert not item.get("external")

for name, service in cfg["services"].items():
    assert not service.get("container_name")
    assert not service.get("network_mode")

    for mount in service.get("volumes", []):
        if mount["type"] == "bind":
            assert Path(mount["source"]).resolve().is_relative_to(root)

    ports = service.get("ports", [])
    if name == "reverse-proxy":
        assert len(ports) == 1
        assert ports[0]["host_ip"] == "127.0.0.1"
        assert int(ports[0]["published"]) == 8443
    else:
        assert not ports

print("Isolation OK")
' "$WORK" "$PROJECT"

test -z "$(docker ps -aq --filter label=com.docker.compose.project="$PROJECT")"
test -z "$(docker volume ls -q --filter label=com.docker.compose.project="$PROJECT")"

(
    cd "$SRC"
    sha256sum --strict -c SHA256SUMS
)

echo "===== IMPORT BESTAETIGEN ====="

read -r -p "Import in Testinstanz starten? Tippe IMPORT: " \
CONFIRM < /dev/tty

test "$CONFIRM" = "IMPORT"

read -rs -p "Backup-Passphrase: " PASS < /dev/tty
echo

trap 'unset PASS' EXIT

START=$(date +%s)

decrypt() {
    gpg --batch --pinentry-mode loopback \
    --passphrase-fd 3 --decrypt "$1" 3<<<"$PASS"
}

wp_summary() {
    docker exec --user 33:33 "$1" php -r '
    require "/var/www/html/wp-load.php";
    global $wpdb;

    if ((string)$wpdb->get_var("SELECT 1") !== "1") {
        exit(1);
    }

    $pages = $wpdb->get_results(
        $wpdb->prepare(
            "SELECT ID,post_title,post_content FROM {$wpdb->posts}
             WHERE post_type=%s AND post_status=%s ORDER BY ID",
            "page", "publish"
        ),
        ARRAY_A
    );

    if (!is_array($pages) || count($pages) === 0) {
        exit(1);
    }

    echo count($pages) . " " . hash("sha256", serialize($pages));
    '
}

uploads_digest() {
    docker exec --user 33:33 "$1" bash -o pipefail -c '
    cd /var/www/html/wp-content/uploads
    find . -type f -print0 |
    sort -z |
    xargs -0 -r sha256sum |
    sha256sum |
    cut -d" " -f1
    '
}

echo "===== HAUPTPORTAL REFERENZ ERMITTELN ====="

ORIGINAL="rheinblick_portal-portal-1"

PAGES_BEFORE=$(wp_summary "$ORIGINAL")
FILES_BEFORE=$(uploads_digest "$ORIGINAL")

PREFIX=$(docker exec --user 33:33 "$ORIGINAL" php -r '
require "/var/www/html/wp-load.php";
global $wpdb;
echo $wpdb->prefix;
')

[[ "$PREFIX" =~ ^[A-Za-z0-9_]+$ ]]

echo "Referenz der Seiten und Upload-Dateien ermittelt"

echo "===== TESTDATENBANK STARTEN ====="

"${DC[@]}" up -d --no-build --wait --wait-timeout 180 database

db_client() {
    docker exec -i --user 0 "$DB" sh -c '
    set -eu
    umask 077
    CFG=$(mktemp)

    cleanup() {
        rm -f "$CFG"
    }

    trap cleanup EXIT

    printf "[client]\nuser=root\npassword=%s\n" \
    "$(cat /run/secrets/db_root_password)" > "$CFG"

    mariadb --defaults-file="$CFG" \
    --protocol=TCP --host=127.0.0.1 "$@"
    ' sh "$@"
}

echo "===== DATENBANK IMPORTIEREN ====="

decrypt "$SRC/datenbank.sql.gpg" | db_client

echo "===== TEST-URL EINRICHTEN ====="

db_client --database=rheinblick_portal -e \
"UPDATE \`${PREFIX}options\`
 SET option_value='https://portal.rheinblick.test:8443'
 WHERE option_name IN ('home','siteurl');
 SELECT option_name, option_value
 FROM \`${PREFIX}options\`
 WHERE option_name IN ('home','siteurl');"

echo "===== TEST WORDPRESS VOLUME ERSTELLEN ====="

"${DC[@]}" create --no-build portal

LABEL=$(docker volume inspect --format \
'{{index .Labels "com.docker.compose.project"}}' "$VOLUME")

test "$LABEL" = "$PROJECT"

echo "===== WORDPRESS DATEIEN IMPORTIEREN ====="

decrypt "$SRC/wordpress.tar.gz.gpg" |
docker run --rm -i --pull never \
--network none --read-only \
--cpus 0.5 --memory 256m \
--mount "type=volume,source=$VOLUME,target=/var/www/html" \
--entrypoint tar wordpress:6.9.4-php8.3-apache \
-xzf - -C /var/www/html

unset PASS

echo "===== RESTORE STACK STARTEN ====="

"${DC[@]}" up -d --no-build --wait --wait-timeout 180

echo "===== WIEDERHERGESTELLTE DATEN PRUEFEN ====="

PAGES_AFTER=$(wp_summary "$WP")
FILES_AFTER=$(uploads_digest "$WP")

test "$PAGES_BEFORE" = "$PAGES_AFTER"
echo "Datenbankverbindung und Seiteninhalte OK"
echo "Veroeffentlichte Seiten: ${PAGES_AFTER%% *}"

test "$FILES_BEFORE" = "$FILES_AFTER"
echo "Upload-Dateiinhalte: Pruefsummen identisch"

echo "===== TEST HTTPS PORT 8443 ====="

CODE=$(curl -sS --max-time 20 \
--cacert "$WORK/zertifikate/ca/ca.crt" \
--resolve portal.rheinblick.test:8443:127.0.0.1 \
-o /dev/null -w "%{http_code}" \
https://portal.rheinblick.test:8443/wp-login.php)

echo "Restore HTTPS: $CODE"
test "$CODE" = "200"

echo "===== HAUPTPORTAL PORT 443 PRUEFEN ====="

CODE=$(curl -sS --max-time 20 \
--cacert "$ROOT/zertifikate/ca/ca.crt" \
--resolve portal.rheinblick.test:443:127.0.0.1 \
-o /dev/null -w "%{http_code}" \
https://portal.rheinblick.test/wp-login.php)

echo "Hauptportal HTTPS: $CODE"
test "$CODE" = "200"

echo "===== RESTORE CONTAINER STATUS ====="

"${DC[@]}" ps

echo "Importdauer: $(($(date +%s) - START)) Sekunden"
echo "===== TECHNISCHER RESTORE ERFOLGREICH ====="
echo "Testprojekt: $PROJECT"
echo "Protokoll: $LOG"
