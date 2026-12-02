#!/usr/bin/env bash
# rooms/NAME/test.sh — smoke tests through Caddy. `--e2e` runs the long test.
# Prints PASS/FAIL/SKIP lines only (no addresses, titles or secrets) and
# exits non-zero if anything failed. A failing check never stops the script.
set -euo pipefail
cd "$(dirname "$0")/../.."
set -a
# shellcheck disable=SC1091
. ./.env
set +a
service="http://127.0.0.1:8083/NAME"     # service door: API and wiring checks
door="http://127.0.0.1:8080/NAME"        # the room's own door on the host loopback: 8080 main, 8082 documents, 8081 notify
fail=0
pass() { echo "PASS NAME $1"; }
failed() { echo "FAIL NAME $1: $2"; fail=1; }
skip() { echo "SKIP NAME $1: $2"; }
http() { curl -s -o /dev/null -w '%{http_code}' -m 20 "$@" || true; }   # never aborts; 000 = no connection; -m: a hung app never hangs the test
expect() {                                # expect <check> <got> <want>
  if [[ "$2" == "$3" ]]; then pass "$1"; else failed "$1" "HTTP $2 (want $3)"; fi
}

# `test.sh --login`: only the checks that prove the room's own login with the
# .env values (right password accepted, wrong one refused), for
# `server PROJECT secrets check`. A room without a login prints one SKIP line.
if [[ "${1:-}" == "--login" ]]; then
  skip "login" "this room has no login"
  # Credentials reach curl as a -K config on stdin (printf is a builtin), never
  # on a command line:
  # expect "login accepted" "$(printf 'user = "%s:%s"\n' "$NAME_USER" "$NAME_PASSWORD" | http -K - "$service/api/me")" "200"
  # expect "wrong password refused" "$(printf 'user = "%s:%s"\n' "$NAME_USER" "wrong" | http -K - "$service/api/me")" "401"
  exit $fail
fi

# `test.sh --e2e`: only the long end-to-end test (the server's command runs the smoke
# tests first). A room without one prints one SKIP line.
if [[ "${1:-}" == "--e2e" ]]; then
  skip "e2e" "not defined for this room"
  exit $fail
fi

# The service door answers (the route exists; 200 or the app's known first
# redirect, adjust the wanted code per room).
expect "service door" "$(http "$service/")" "200"

# The room's door (main and documents doors): 403 without the operator's
# identity and with a wrong one, 200 with it. This proves the route, the gate
# and the publication after wiring. The value is never printed. On the notify
# door there is no identity gate: replace the two 403 checks with an
# unauthenticated publish that must be refused.
expect "door refuses without identity" "$(http "$door/")" "403"
expect "door refuses a wrong identity" "$(http -H "Tailscale-User-Login: nobody@example.org" "$door/")" "403"
expect "door with identity" "$(http -H "Tailscale-User-Login: ${TS_OPERATOR_LOGIN}" "$door/")" "200"

# The API answers with the room's key (through the service door):
# expect "api" "$(http -H @<(printf 'X-Api-Key: %s\n' "$NAME_API_KEY") "$service/api/v3/system/status")" "200"

# Then: wiring objects exist; a login is required where the room's own rules say
# so (a login page where data was expected is a FAIL); the telemetry switch is
# in the effective config; for a tunnelled room the exit IP differs from
# SERVER_PUBLIC_IP and 172.29.1.2:8080 is unreachable from the namespace.
# Inside the namespace, prefer the image's own curl where it ships one (docker
# exec); otherwise use the one test helper
# image, never another image or tag:
# in_ns() { docker exec PROJECT-NAME curl "$@" 2>/dev/null || true; }                   # the image ships curl
# curl_image="curlimages/curl:8.22.0"   # the one test helper image
# in_ns() { docker run --rm --network container:PROJECT-tunnel "$curl_image" "$@" 2>/dev/null || true; }   # PROJECT-browser-tunnel in the browser namespace
# exit_ip=$(in_ns -fsS -m 25 "$VPN_CHECK_URL" | jq -r '.ip // empty' 2>/dev/null || true)   # the server's VPN_CHECK_URL, handed over by "given" in the project's line
# [[ -n $exit_ip && $exit_ip != "${SERVER_PUBLIC_IP:-}" ]] && pass "namespace exit differs from the server address" || failed "namespace exit" "unknown or equal to the server address"
# [[ $(in_ns -s -o /dev/null -w '%{http_code}' -m 5 http://172.29.1.2:8080/) == 000 ]] && pass "namespace cannot open a connection to Caddy" || failed "namespace to Caddy" "connection was possible"

exit $fail
