#!/usr/bin/env bash
# rooms/alphatun/test.sh — the room's own test: it answers its name through the service door (trial/trial.sh).
set -uo pipefail
cd "$(dirname "$0")/../.." || exit 1
[[ -z ${1:-} ]] || exit 0
body=$(curl -s -m 10 http://127.0.0.1:8083/alphatun/ || true)
if [[ $body == alphatun ]]; then echo "PASS alphatun answers its name through the service door"; else echo "FAIL alphatun did not answer its name"; exit 1; fi
