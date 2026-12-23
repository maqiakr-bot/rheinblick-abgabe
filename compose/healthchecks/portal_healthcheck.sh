#!/bin/sh
set -eu

CODE=$(curl -sS --max-time 4 \
-H "Host: portal.rheinblick.test" \
-H "X-Forwarded-Proto: https" \
-o /dev/null -w "%{http_code}" \
http://127.0.0.1/wp-login.php)

if [ "$CODE" != "200" ]; then
    echo "FEHLER: HTTP-Status $CODE"
    exit 1
fi

DB=$(php -r '
require "/var/www/html/wp-load.php";
global $wpdb;
if ((string)$wpdb->get_var("SELECT 1") !== "1") {
    exit(1);
}
echo "OK";
')

test "$DB" = "OK"

echo "WordPress: HTTP 200 und Datenbankverbindung OK"
