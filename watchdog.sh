#!/bin/bash
# muse-bridge watchdog (legacy file: NOT the one used by cron/boot anymore).
# FIX 2026-12-17: it used to spawn `node server.js` when a broken pgrep pattern missed, which put a
# manual server on 127.0.0.1:8797 and made muse-bridge.service crash-loop (EADDRINUSE).
# server is owned by systemd now; just delegate to the canonical watchdog.
exec /bin/bash /mnt/e/HERMES/system/profiles/pro-ai/scripts/muse-bridge-watchdog.sh "$@"
