#!/usr/bin/env bash
# rooms/alphaweb/init.sh — before every up: the folder the room's compose file mounts (trial/trial.sh).
set -euo pipefail
cd "$(dirname "$0")/../.."
[[ ! -L data/alphaweb ]] || { echo "FAIL alphaweb data/alphaweb is a link" >&2; exit 1; }
mkdir -p data/alphaweb
