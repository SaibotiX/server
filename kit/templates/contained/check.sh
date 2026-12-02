#!/bin/sh
# rooms/NAME/check.sh — the room's own tests, run inside the room's test
# service (NAME-test in compose.yaml) by the server's command: beside the
# room, in the same namespace, never on the machine. It prints PASS, FAIL and
# SKIP lines only and ends non-zero when one failed; a failing check never
# stops the script. Test what protects something: the key accepted, a wrong key refused. The
# server itself checks that the room is healthy and that its door turns a
# stranger away. Never print the key.
fail=0
pass() { echo "PASS NAME $1"; }
failed() { echo "FAIL NAME $1"; fail=1; }
base=http://127.0.0.1:PORT/NAME

code=$(wget -q -S -O /dev/null --header "X-Api-Key: $NAME_API_KEY" "$base/api/status" 2>&1 | awk '/^  HTTP/{c=$2} END{print c}')
[ "$code" = 200 ] && pass "the API answers with the room's key" || failed "the API with the room's key: HTTP ${code:-none}"
code=$(wget -q -S -O /dev/null --header "X-Api-Key: wrong" "$base/api/status" 2>&1 | awk '/^  HTTP/{c=$2} END{print c}')
[ "$code" = 401 ] && pass "the API refuses a wrong key" || failed "the API with a wrong key: HTTP ${code:-none} (want 401)"
exit $fail
