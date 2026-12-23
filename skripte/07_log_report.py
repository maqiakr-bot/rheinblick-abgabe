#!/usr/bin/env python3
# Zweck: Auswertung der exportierten Dienst- und Docker-Logs
# Autor: skyeredstudent (mit KI-Unterstuetzung)
# Datum: 2026-12-19
# Voraussetzungen: Python 3, exportierte Logdateien
# Beispiel: ./skripte/07_log_report.py LOG_ORDNER

import argparse
import os
import re
from collections import Counter
from datetime import datetime
from pathlib import Path


def classify(line):
    low = line.lower()

    match = re.search(
        r'"[A-Z]+ \S+ HTTP/\d(?:\.\d+)?"\s+(\d{3})',
        line
    )

    if match:
        code = int(match.group(1))
        if code >= 500:
            return "ERROR", f"HTTP {code}"
        if code >= 400:
            return "WARNING", f"HTTP {code}"
        return "INFO", f"HTTP {code}"

    patterns = [
        ("upstream timed out", "ERROR", "Backend-Timeout"),
        ("connection refused", "ERROR", "Verbindung verweigert"),
        ("access denied", "WARNING", "Zugriff verweigert"),
        ("permission denied", "ERROR", "Berechtigungsfehler"),
        ("unhealthy", "ERROR", "Healthcheck fehlgeschlagen"),
        ("fatal error", "ERROR", "Fataler Fehler"),
        ("error", "ERROR", "Sonstiger Fehler"),
        ("warning", "WARNING", "Sonstige Warnung"),
        (" health_status: healthy", "INFO", "Healthcheck OK"),
    ]

    for pattern, level, category in patterns:
        if pattern in low:
            return level, category

    return "INFO", "Sonstiges Ereignis"


def main():
    parser = argparse.ArgumentParser(
        description="Rheinblick Logauswertung"
    )
    parser.add_argument("logdir", type=Path)
    parser.add_argument("--marker", default="")
    parser.add_argument("--strict", action="store_true")
    args = parser.parse_args()

    os.umask(0o077)

    root = Path(__file__).resolve().parents[1]
    output = root / "logs"
    output.mkdir(exist_ok=True)

    sources = {
        "Nginx": "nginx.log",
        "WordPress": "wordpress.log",
        "MariaDB": "mariadb.log",
        "Docker": "docker.log",
    }

    totals = Counter()
    problems = Counter()
    markers = Counter()
    missing = []

    report = [
        "===== RHEINBLICK LOG REPORT =====",
        datetime.now().astimezone().isoformat(),
        "",
    ]

    for source, filename in sources.items():
        path = args.logdir / filename
        counts = Counter()

        try:
            with path.open(encoding="utf-8", errors="replace") as f:
                for line in f:
                    if not line.strip():
                        continue

                    level, category = classify(line)
                    counts[level] += 1
                    totals[level] += 1

                    if level in ("ERROR", "WARNING"):
                        problems[(source, category)] += 1

                    if args.marker and args.marker in line:
                        markers[(source, category)] += 1

        except OSError:
            missing.append(filename)
            report.append(f"FEHLER: {filename} nicht lesbar")
            continue

        report.append(
            f"{source}: INFO={counts['INFO']} "
            f"WARNING={counts['WARNING']} "
            f"ERROR={counts['ERROR']}"
        )

    report.append("\n===== GESAMTAUSWERTUNG =====")

    for level in ("INFO", "WARNING", "ERROR"):
        report.append(f"{level}: {totals[level]}")

    report.append("\n===== HAEUFIGSTE PROBLEME =====")

    for (source, category), count in problems.most_common(10):
        report.append(f"{source}: {category} = {count}")

    report.append("\n===== KONTROLLIERTE TESTEREIGNISSE =====")

    for (source, category), count in markers.items():
        report.append(f"{source}: {category} = {count}")

    report.append(f"Testereignisse insgesamt: {sum(markers.values())}")

    if missing:
        report.append("ERGEBNIS: Eingabedateien fehlen")
        rc = 2
    elif args.strict and totals["ERROR"]:
        report.append("ERGEBNIS: Fehlerereignisse gefunden")
        rc = 1
    else:
        report.append("ERGEBNIS: Logauswertung erfolgreich")
        rc = 0

    target = output / (
        datetime.now().strftime("log_report_%Y%m%d-%H%M%S")
        + f"_{os.getpid()}.txt"
    )

    result = "\n".join(report) + "\n"
    target.write_text(result, encoding="utf-8")

    print(result)
    print(f"Bericht gespeichert: {target}")

    return rc


if __name__ == "__main__":
    raise SystemExit(main())
