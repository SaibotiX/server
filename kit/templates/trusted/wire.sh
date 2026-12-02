#!/usr/bin/env bash
# rooms/NAME/wire.sh — runs after every `up`, once the room is healthy.
# Idempotent: creates the first user, applies keys and passwords from .env,
# upserts the objects the project owns in the rooms this one needs, all through
# the service door (no identity header). Never prints a secret.
set -euo pipefail
cd "$(dirname "$0")/../.."
set -a
# shellcheck disable=SC1091
. ./.env
set +a
base="http://127.0.0.1:8083/NAME"
marker="data/NAME/.wired"

# `wire.sh --rotate`: apply the new password(s) the server's command hands over in the
# environment as NEW_<VARIABLE> (room.json "rotate.password"), then exit 0;
# exit 3 if the password can only be changed in the app's UI (then the
# operator changes it there first, then in .env). Nothing else runs in this mode.
if [[ "${1:-}" == "--rotate" ]]; then
  # A secret never goes on a command line: keys as header
  # files (-H @<(...)), bodies built by jq from env.* and read from a file.
  # curl -fsS -m 60 -X PUT "$base/api/..." -H @<(printf 'X-Api-Key: %s\n' "$NAME_API_KEY") \
  #   -H 'Content-Type: application/json' --data-binary @<(jq -cn '{password: env.NEW_NAME_PASSWORD}')
  exit 3
fi

# Wait until the room answers through Caddy (max 120 s), then fail loudly.
# A 2xx, a 3xx or the app's own 401 counts as an answer; 000, Caddy's 5xx
# (room not up) and its fallback 404 (route not loaded) do not. A room whose
# root answers another code by design changes the pattern here. Every curl
# call carries a time limit (-m): Caddy waits on an upstream without one, so a
# hung app would otherwise hang the verb while it holds the lock.
answers() { code=$(curl -s -o /dev/null -w '%{http_code}' -m 10 "$base/" || true); [[ $code =~ ^([23][0-9][0-9]|401)$ ]]; }
for _ in $(seq 1 60); do
  answers && break
  sleep 2
done
answers || { echo "FAIL NAME not reachable through Caddy after 120 s" >&2; exit 1; }

# First admin (rooms with a first-run endpoint): without the marker, an
# "already set up" answer means someone else created the first user.
# if [[ ! -e "$marker" ]]; then
#   curl -fsS -m 60 -X POST "$base/api/first-run" -H 'Content-Type: application/json' -d "{...}" \
#     || { echo "FAIL NAME someone else created the first user: wipe data/NAME and re-run" >&2; exit 1; }
# fi

# Upsert rule: match by name; absent → POST; present → GET,
# replace only the fields the project owns, PUT the full body plus id back
# only if something differs. Create-once objects: GET, skip if present, POST.
# existing=$(curl -fsS -m 60 -H @<(printf 'X-Api-Key: %s\n' "$NAME_API_KEY") "$base/api/v1/clients" | jq -c '.[] | select(.name == "NAME")')

# One line per login, consumed by `server PROJECT secrets show` (no values):
# The URL uses the literal placeholder <host> (never ${SERVER_HOST}), with
# :8444 or :8443 for rooms on the documents or notify door.
# echo "CREDENTIAL NAME https://<host>/NAME/ ${NAME_USER} NAME_PASSWORD"

# Reached only when everything above succeeded (set -e).
if [[ -L $marker ]]; then rm -f "$marker"; fi   # data/ is hostile: never touch through a symlink
touch "$marker"
