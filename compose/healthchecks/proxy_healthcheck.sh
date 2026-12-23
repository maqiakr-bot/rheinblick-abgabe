#!/bin/sh
set -eu

nginx -t >/dev/null 2>&1

CODE=$(curl -sS --max-time 5 \
--cacert /etc/nginx/health-ca.crt \
--resolve portal.rheinblick.test:443:127.0.0.1 \
-o /dev/null -w "%{http_code}" \
https://portal.rheinblick.test/wp-login.php)

test "$CODE" = "200"

echo "Nginx: TLS und HTTPS-Backend OK"
