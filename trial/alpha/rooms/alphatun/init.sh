#!/usr/bin/env bash
# rooms/alphatun/init.sh — before every up: the folder the room's compose file mounts (trial/trial.sh).
set -euo pipefail
cd "$(dirname "$0")/../.."
[[ ! -L data/alphatun ]] || { echo "FAIL alphatun data/alphatun is a link" >&2; exit 1; }
mkdir -p data/alphatun
