#!/usr/bin/env bash
# rooms/alphaweb/test.sh — the room's own test: it answers its name through the service door (trial/trial.sh).
set -uo pipefail
cd "$(dirname "$0")/../.." || exit 1
[[ -z ${1:-} ]] || exit 0
body=$(curl -s -m 10 http://127.0.0.1:8083/alphaweb/ || true)
if [[ $body == alphaweb ]]; then echo "PASS alphaweb answers its name through the service door"; else echo "FAIL alphaweb did not answer its name"; exit 1; fi
