#!/bin/sh
set -eu

healthcheck.sh --connect --innodb_initialized

echo "MariaDB: Verbindung und InnoDB OK"
