#!/usr/bin/env bash
# rooms/alphatun/wire.sh — after health: the room answers through the service door; then the marker (trial/trial.sh).
set -euo pipefail
cd "$(dirname "$0")/../.."
[[ $(curl -s -o /dev/null -w '%{http_code}' -m 10 http://127.0.0.1:8083/alphatun/) == 200 ]] || { echo "the room does not answer on the service door" >&2; exit 1; }
: > data/alphatun/.wired
