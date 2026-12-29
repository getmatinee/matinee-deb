#!/usr/bin/env bash
# Copyright (C) 2024-2026 Swissmakers GmbH
# Author: Michael André Reber
# License: AGPL-3.0-or-later
# https://github.com/getmatinee/matinee
#
# Installs built DEBs in fresh systemd containers as the README describes and plays media, once on SQLite and once on PostgreSQL. Needs root

set -euo pipefail
cd "$(dirname "$0")/.."

suite="${1:-}"
packages="$(cd "${2:-out}" && pwd)"
case "$suite" in
    bookworm | trixie) base=docker.io/library/debian:$suite ;;
    noble) base=docker.io/library/ubuntu:24.04 ;;
    *) echo "usage: $0 bookworm|trixie|noble [directory with the DEBs]" >&2; exit 1 ;;
esac

name="matinee-install-$suite"
image="localhost/matinee-install-test:$suite"
podman build -q -t "$image" - >/dev/null <<CONTAINERFILE
FROM $base
RUN apt-get update -qq && DEBIAN_FRONTEND=noninteractive apt-get install -y -qq systemd systemd-sysv && rm -f /usr/sbin/policy-rc.d
CONTAINERFILE
trap 'podman rm -f "$name" >/dev/null 2>&1' EXIT
in_container() { podman exec -e DEBIAN_FRONTEND=noninteractive "$name" bash -euc "$1"; }

# The first seconds after the boot have no systemd to ask, and the package timers would hold the lock
wait_for_boot() {
    for _ in $(seq 60); do
        case "$(podman exec "$name" systemctl is-system-running 2>/dev/null || true)" in
            running | degraded)
                podman exec "$name" systemctl stop apt-daily.timer apt-daily-upgrade.timer apt-daily.service apt-daily-upgrade.service
                return
                ;;
        esac
        sleep 1
    done
    echo "error: the container did not finish its boot" >&2
    return 1
}

for database in sqlite postgres; do
    echo "== $suite on $database"
    podman rm -f "$name" >/dev/null 2>&1 || true
    podman run -d --name "$name" --privileged --systemd=always \
        -v "$packages:/packages:ro" -v "$PWD/tests:/tests:ro" "$image" /sbin/init >/dev/null
    wait_for_boot
    in_container 'apt-get update -qq
        apt-get install -y -qq $(find /packages -name "matinee-*.deb") >/dev/null
        mkdir -p /srv/media
        sed -i "s|^MEDIA_PATH=.*|MEDIA_PATH=/srv/media|" /etc/matinee/matinee.conf'
    [ "$database" != postgres ] || in_container 'apt-get install -y -qq postgresql >/dev/null; matinee-db-setup'
    in_container 'systemctl enable --now matinee-server matinee-web'
    in_container '/usr/libexec/matinee/node /tests/install.mjs /usr/lib/matinee/ffmpeg/bin /srv/media' || {
        in_container 'journalctl --no-pager -u matinee-server -u matinee-web | tail -n 60' >&2
        exit 1
    }
    in_container 'journalctl --no-pager -u matinee-server | grep -m1 "Database: '"$database"'" >/dev/null' || {
        echo "error: the server did not run on $database" >&2
        exit 1
    }
done
