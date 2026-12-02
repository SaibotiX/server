#!/usr/bin/env bash
# rooms/alphaweb/tick.sh — the room's part on the machine with every heal: it leaves a mark (trial/trial.sh).
set -euo pipefail
cd "$(dirname "$0")/../.."
date +%s > data/alphaweb/ticked
# what the caller of the server's command exported must not arrive here (the trial sets TRIAL_FROM_CALLER)
if [[ -n ${TRIAL_FROM_CALLER:-} ]]; then echo yes > data/alphaweb/caller; else echo no > data/alphaweb/caller; fi
