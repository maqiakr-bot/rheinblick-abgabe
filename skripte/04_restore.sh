#!/usr/bin/env bash
# Zweck: Wiederherstellung in getrennter Testinstanz
# Projektbearbeiter: Aqib Ak
# Datum: 19.12.2026
# Voraussetzungen: Docker Compose, GPG, Python 3
# Aufruf: ./skripte/04_restore.sh BACKUP_ORDNER

set -euo pipefail
umask 077

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$ROOT"

if [[ "${1:-}" == "--import" ]]; then
    [[ $# -eq 2 ]] || exit 2
    exec bash "$ROOT/skripte/lib/restore_import.sh" "$2"
fi

if [[ "${1:-}" == "--help" ]]; then
    echo "Aufruf: $0 BACKUP_ORDNER oder $0 --import TEST_ORDNER"
    exit 0
fi

mkdir -p logs

LOG="logs/restore_$(date +%Y%m%d-%H%M%S)_$$.txt"

exec > >(tee -a "$LOG") 2>&1

echo "===== RESTORE VORPRUEFUNGEN ====="

if [[ $# -ne 1 || ! -d "$1" ]]; then
    echo "FEHLER: Backup-Ordner fehlt"
    exit 2
fi

SRC=$(realpath "$1")

if [[ ! -f "$SRC/COMPLETE" || ! -f "$SRC/SHA256SUMS" ]]; then
    echo "FEHLER: Backup nicht vollstaendig"
    exit 2
fi

(
    cd "$SRC"
    sha256sum --strict -c SHA256SUMS
)

echo "===== RESTORE BESTAETIGEN ====="

read -r -p "Getrennte Testinstanz vorbereiten? Tippe RESTORE: " \
CONFIRM < /dev/tty

if [[ "$CONFIRM" != "RESTORE" ]]; then
    echo "Wiederherstellung abgebrochen"
    exit 2
fi

read -rs -p "Backup-Passphrase: " PASS < /dev/tty
echo

trap 'unset PASS' EXIT

decrypt() {
    gpg --batch --pinentry-mode loopback \
    --passphrase-fd 3 --decrypt "$1" 3<<<"$PASS"
}

echo "===== ENTSCHLUESSELUNG PRUEFEN ====="

decrypt "$SRC/datenbank.sql.gpg" > /dev/null

for ARCHIV in wordpress konfiguration zertifikate; do
    decrypt "$SRC/$ARCHIV.tar.gz.gpg" |
    tar -tzf - > /dev/null
    echo "$ARCHIV: OK"
done

echo "===== GETRENNTEN ARBEITSORDNER ERSTELLEN ====="

BASE="$HOME/rheinblick-restore-tests"

mkdir -p "$BASE"
chmod 700 "$BASE"

WORK=$(mktemp -d "$BASE/restore-$(date +%Y%m%d-%H%M%S).XXXXXX")

PROJECT="rheinblick_restore_$(date +%Y%m%d%H%M%S)_$$"

echo "Testprojekt: $PROJECT"
echo "Arbeitsordner: $WORK"

echo "===== KONFIGURATION WIEDERHERSTELLEN ====="

decrypt "$SRC/konfiguration.tar.gz.gpg" |
tar -xzf - --no-same-owner --same-permissions -C "$WORK"

decrypt "$SRC/zertifikate.tar.gz.gpg" |
tar -xzf - --no-same-owner --same-permissions -C "$WORK"

unset PASS

echo "===== SECRET BERECHTIGUNGEN ====="

chmod 600 "$WORK/compose/secrets/db_root_password.txt"

sudo chgrp 33 "$WORK/compose/secrets/db_user_password.txt"

chmod 440 "$WORK/compose/secrets/db_user_password.txt"

echo "===== TESTPORT KONFIGURIEREN ====="

python3 - "$WORK" <<'PY'
from pathlib import Path
import sys

root = Path(sys.argv[1])
p = root / "compose/docker-compose.yml"
s = p.read_text()

assert '      - "127.0.0.1:80:80"\n' in s
assert '127.0.0.1:443:443' in s

s = s.replace('      - "127.0.0.1:80:80"\n', '')
s = s.replace('127.0.0.1:443:443', '127.0.0.1:8443:443')

anchor = "      - ./certs:/etc/nginx/certs:ro\n"

assert anchor in s

s = s.replace(
    anchor,
    anchor + "      - ./nginx/conf.d/portal.conf:/etc/nginx/conf.d/portal.conf:ro\n",
    1
)

p.write_text(s)

conf = root / "compose/nginx/conf.d/portal.conf"
text = conf.read_text()
conf.write_text(text.replace(
    "proxy_set_header Host $host;",
    "proxy_set_header Host $http_host;"
))

print("Restore-Port 8443 eingerichtet")
PY

echo "===== TRENNUNG DER TESTUMGEBUNG PRUEFEN ====="

docker compose -p "$PROJECT" \
--project-directory "$WORK/compose" \
-f "$WORK/compose/docker-compose.yml" \
config --format json |
python3 -c '
import json
import sys
from pathlib import Path

cfg = json.load(sys.stdin)
root = Path(sys.argv[1]).resolve()
project = sys.argv[2]

assert cfg["name"] == project

for kind in ("volumes", "networks"):
    for name, item in cfg[kind].items():
        assert item["name"] == project + "_" + name
        assert not item.get("external")
        print(kind + ": " + item["name"])

for name, service in cfg["services"].items():
    assert not service.get("container_name")

    for mount in service.get("volumes", []):
        if mount["type"] == "bind":
            assert Path(mount["source"]).resolve().is_relative_to(root)

    ports = service.get("ports", [])
    if name == "reverse-proxy":
        assert len(ports) == 1
        assert ports[0]["host_ip"] == "127.0.0.1"
        assert int(ports[0]["published"]) == 8443
        assert int(ports[0]["target"]) == 443
    else:
        assert not ports

print("Netzwerke, Volumes, Bind-Mounts und Ports getrennt")
' "$WORK" "$PROJECT"

printf 'Projekt=%s\nBackup=%s\nArbeitsordner=%s\n' \
"$PROJECT" "$SRC" "$WORK" > "$WORK/restore-info.txt"

echo "===== RESTORE VORBEREITUNG ERFOLGREICH ====="

echo "Testprojekt: $PROJECT"
echo "Arbeitsordner: $WORK"
echo "Protokoll: $LOG"
