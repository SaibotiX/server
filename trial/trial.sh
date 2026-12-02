#!/usr/bin/env bash
# trial/trial.sh — tries the server's command (bin/server) on a machine that is NOT the server.
#
#   trial/trial.sh [--keep]
#
# It builds a stand-in for the account's home in a scratch folder: the server's own state, and two made-up
# projects, `alpha` (trusted: its rooms bring scripts) and `beta` (contained: containers only), each with a room
# inside a tunnel and a plain room. Then it drives the real command against it (SERVER_TRIAL) and looks at what
# came of it: the list, the networks, the hallway with its real Caddyfile and front page, the routes of both
# projects, the doors, what one project can reach of the other, the contract check as a gate, what a contained
# project's files, names and values cannot do, a contained room's test service, exec, logs, status. It prints
# PASS and FAIL lines and one RESULT line, and takes everything down again (--keep leaves it standing, to look
# at by hand).
#
# What it cannot show: the VPN, the kill switch, the post-rule, the egress fence, ufw, sshd, Tailscale and the
# units. The tunnel here is a stand-in that only answers the health probe (trial/tunnel.yaml), so the tunnel
# items of `test core` fail here by design; they are proven on the server (`server test core --full`).
#
# It needs Docker with the images python:3.14.8-alpine, caddy:2.11, curlimages/curl:8.22.0 and alpine:3 already
# there (it pulls nothing), the loopback ports 8080 to 8084 free, and no Docker network of the names it makes.
# Nothing here is private: every name, login and key is made up.
set -uo pipefail
REPO=$(cd "$(dirname "$(readlink -f "${BASH_SOURCE[0]}")")/.." && pwd)
HERE=$REPO/trial
KEEP=0; [[ ${1:-} == --keep ]] && KEEP=1
[[ ! -d /etc/server ]] || { echo "trial: this is the server; the trial is for another machine" >&2; exit 2; }
for img in python:3.14.8-alpine caddy:2.11 curlimages/curl:8.22.0 alpine:3; do
  docker image inspect "$img" >/dev/null 2>&1 || { echo "trial: the image $img is not here (docker pull $img once)" >&2; exit 2; }
done
for net in server alpha-plain beta-plain gamma-plain; do
  ! docker network inspect "$net" >/dev/null 2>&1 || { echo "trial: a Docker network named $net is here already; remove it first" >&2; exit 2; }
done
[[ -z $(docker ps -aq --filter label=com.docker.compose.project=alpha --filter label=com.docker.compose.project=beta) ]] || { echo "trial: containers of a project alpha or beta are here already" >&2; exit 2; }

T=$(mktemp -d "${TMPDIR:-/tmp}/server-trial.XXXXXX")
# containers of this machine that were running before the trial: the audit names them too, and they are not the trial's
OTHERS=$(docker ps --format '{{.Names}}' | sed 's/^/FAIL audit: the running container /; s/$/ belongs to no project of the list/')
LOGIN=operator@example.org
N_PASS=0; N_FAIL=0
pass() { echo "PASS trial $1"; N_PASS=$((N_PASS + 1)); }
fail() { echo "FAIL trial $1"; N_FAIL=$((N_FAIL + 1)); }
ok() { if "${@:2}" >/dev/null 2>&1; then pass "$1"; else fail "$1"; fi; }          # ok <what> <command...>
is() { if [[ $2 == "$3" ]]; then pass "$1"; else fail "$1 (got '${2:0:80}', want '$3')"; fi; }   # is <what> <got> <want>
srv() { SERVER_TRIAL=$T "$REPO/bin/server" "$@"; }
code() { curl -s -o /dev/null -w '%{http_code}' -m 10 "$@" 2>/dev/null || true; }
operator=(-H "Tailscale-User-Login: $LOGIN")

cleanup() {
  ((KEEP)) && { echo "trial: left standing in $T (SERVER_TRIAL=$T bin/server down; then remove the containers, the three networks and the folder)"; return; }
  SERVER_TRIAL=$T "$REPO/bin/server" down >/dev/null 2>&1 || true
  local ids; ids=$(for p in alpha beta gamma server; do docker ps -aq --filter "label=com.docker.compose.project=$p"; done)
  # shellcheck disable=SC2086  # container ids, one word each
  [[ -z $ids ]] || docker rm -f $ids >/dev/null 2>&1 || true
  docker network rm server alpha-plain beta-plain gamma-plain >/dev/null 2>&1 || true
  docker run --rm -v "$T:/t" alpine:3 sh -c 'rm -rf /t/server/data /t/alpha /t/beta /t/gamma' >/dev/null 2>&1 || true   # the hallway writes its state as root
  rm -rf "$T"
}
trap cleanup EXIT

# --- the stand-in home --------------------------------------------------------------------------------------------
uid=$(id -u); gid=$(id -g)
# each project's folder holds its checkout as live/, a repository as on the server. alpha is older than the layout
# in the list's words (state inside): its data, notes and .env lie inside live/. beta has them beside it.
mkdir -p "$T/server/notes" "$T/alpha/live" "$T/beta/live" "$T/beta/data" "$T/beta/notes"
cp -r "$HERE/alpha/." "$T/alpha/live/"; mkdir -p "$T/alpha/live/data" "$T/alpha/live/notes"
cp -r "$HERE/beta/." "$T/beta/live/"
printf 'data/\nnotes/\n.env\n.generated/\n' > "$T/alpha/live/.gitignore"
for p in alpha beta; do ( cd "$T/$p/live" && git init -q -b main . && git -c user.name=trial -c user.email=trial@example.org add -A && git -c user.name=trial -c user.email=trial@example.org commit -q -m "the made-up project $p" ) >/dev/null 2>&1; done
cp "$HERE/tunnel.yaml" "$T/tunnel.yaml"
cat > "$T/projects.json" <<JSON
[
  { "name": "alpha", "title": "Alpha", "purpose": "A made-up trusted project of the trial.", "kind": "trusted", "folder": ".", "state": "inside",
    "prefix": "", "doors": ["main", "documents"], "tunnels": { "tunnel": "172.29.1.12" },
    "plain": { "subnet": "172.29.4.0/24", "bridge": "br-alpha-plain" }, "user": "$uid:$gid", "slice": true,
    "alert": { "room": "alphaweb", "topic": "trial", "token": "ALPHAWEB_API_KEY" } },
  { "name": "beta", "title": "Beta", "purpose": "A made-up contained project of the trial.", "kind": "contained", "folder": "deploy", "state": "beside",
    "prefix": "beta", "doors": ["guest"], "tunnels": { "tunnel": "172.29.1.13" },
    "plain": { "subnet": "172.29.5.0/24", "bridge": "br-beta-plain" }, "user": "$uid:$gid", "images": ["python"], "slice": true }
]
JSON
# the VPN provider's check names a made-up address: a stand-in for a tunnel must fail that item too
printf 'TZ=Etc/UTC\nSERVER_HOST=trial.example.org\nTS_OPERATOR_LOGIN=%s\nWIREGUARD_ENDPOINT_PORT=51820\nVPN_CHECK_URL=https://vpn-check.example.org/json\nVPN_CHECK_FIELD=connected\nSERVER_PUBLIC_IP=192.0.2.7\n' "$LOGIN" > "$T/server/.env"; chmod 600 "$T/server/.env"
for p in alpha/live beta; do printf 'TUNNEL_WIREGUARD_PRIVATE_KEY=madeupkey\nTUNNEL_WIREGUARD_ADDRESSES=10.99.0.2/32\n' > "$T/$p/notes/inputs.env"; done

# --- the list, the secrets, the hallway ---------------------------------------------------------------------------
is "the list names both projects" "$(srv projects | cut -f1 | tr '\n' ' ')" "alpha beta "
ok "the server's static doctor is clean (the list, the hallway's and the tunnel's text)" srv doctor --static
is "... and it names the projects that were never started, as notes" "$(srv doctor --static 2>&1 | grep -c -E 'doctor: note: (alpha|beta): admitted, not started yet')" "2"
ok "secrets init writes the trusted project's .env" srv alpha secrets init
ok "secrets init writes the contained project's .env" srv beta secrets init
is "a project's .env holds what the server gives, its inputs and what was generated" "$(cut -d= -f1 "$T/beta/.env" | grep -v '^#' | LC_ALL=C sort | tr '\n' ' ')" "BETA_API_KEY PGID PUID SERVER_HOST TUNNEL_API_KEY TUNNEL_SERVER_COUNTRIES TUNNEL_WIREGUARD_ADDRESSES TUNNEL_WIREGUARD_PRIVATE_KEY TZ "
is "no project's .env holds the operator's login" "$(grep -l -F "$LOGIN" "$T/alpha/live/.env" "$T/beta/.env" 2>/dev/null | wc -l)" "0"
ok "the hallway comes up on the fenced network and both plain networks" srv hallway
is "the hallway stands in three networks" "$(docker inspect -f '{{len .NetworkSettings.Networks}}' server-hallway 2>/dev/null)" "3"
is "a plain network is internal" "$(docker network inspect beta-plain -f '{{.Internal}}' 2>/dev/null)" "true"

# --- up -----------------------------------------------------------------------------------------------------------
out=$(srv alpha up 2>&1); rc=$?
is "up of the trusted project ends without failures" "$rc $(grep -c '^FAIL' <<<"$out")" "0 0"
out=$(srv beta up 2>&1); rc=$?
is "up of the contained project ends without failures" "$rc $(grep -c '^FAIL' <<<"$out")" "0 0"
is "every container carries its project's name" "$(docker ps --format '{{.Names}}' | grep -E '^(alpha|beta)-' | LC_ALL=C sort | tr '\n' ' ')" "alpha-alphatun alpha-alphaweb alpha-tunnel beta-beta beta-beta-notes beta-tunnel "
is "every container of a project lives in the project's slice" "$(for c in alpha-alphaweb alpha-tunnel beta-beta beta-tunnel; do docker inspect -f '{{.HostConfig.CgroupParent}}' "$c"; done | tr '\n' ' ')" "alpha.slice alpha.slice beta.slice beta.slice "
is "a contained room's folders were made by the server, as the project's user" "$(stat -c '%u' "$T/beta/data/beta" "$T/beta/data/beta-notes.app" 2>/dev/null | tr '\n' ' ')" "$uid $uid "

# --- the doors ----------------------------------------------------------------------------------------------------
is "main door without identity is 403" "$(code http://127.0.0.1:8080/)" 403
is "main door with a wrong login is 403" "$(code -H 'Tailscale-User-Login: nobody@example.org' http://127.0.0.1:8080/)" 403
is "main door lets the operator in to the front page" "$(code "${operator[@]}" http://127.0.0.1:8080/)" 200
is "the front page's list has one section per project, in the list's order" "$(curl -s -m 10 "${operator[@]}" http://127.0.0.1:8080/rooms.json | jq -r '[.[] | "\(.project):\(.rooms | map(.name) | join(","))"] | join(" ")')" "alpha:alphatun,alphaweb beta:beta,beta-notes"
is "a trusted plain room answers on its door (main)" "$(curl -s -m 10 "${operator[@]}" http://127.0.0.1:8080/alphaweb/)" alphaweb
is "a trusted room inside its tunnel answers on its door (documents)" "$(curl -s -m 10 "${operator[@]}" http://127.0.0.1:8082/alphatun/)" alphatun
is "a contained room inside its tunnel answers on its door, on the same port number as the other project's" "$(curl -s -m 10 "${operator[@]}" http://127.0.0.1:8084/beta/)" beta
is "a contained plain room answers on its door" "$(curl -s -m 10 "${operator[@]}" http://127.0.0.1:8084/beta-notes/)" beta-notes
is "a room of the guest door is 404 on the main door" "$(code "${operator[@]}" http://127.0.0.1:8080/beta/)" 404
is "... and on the documents door" "$(code "${operator[@]}" http://127.0.0.1:8082/beta/)" 404
is "a room of the documents door is 404 on the guest door" "$(code "${operator[@]}" http://127.0.0.1:8084/alphatun/)" 404
is "a room turns a stranger away" "$(code http://127.0.0.1:8084/beta/)" 403
is "a request from another website is refused" "$(code "${operator[@]}" -X POST -H 'Sec-Fetch-Site: cross-site' -H 'Sec-Fetch-Mode: cors' http://127.0.0.1:8084/beta/)" 403
is "a trusted room is on the service door" "$(code http://127.0.0.1:8083/alphaweb/)" 200
is "a contained room is never on the service door" "$(code http://127.0.0.1:8083/beta/)" 404

# --- what one project can reach of the other ----------------------------------------------------------------------
probe() { docker run --rm --network "$1" curlimages/curl:8.22.0 -s -o /dev/null -w '%{http_code}' -m 4 "$2" 2>/dev/null || true; }
is "a plain room is reached inside its own project's network" "$(probe beta-plain http://beta-beta-notes:8200/beta-notes/)" 200
is "a container of one project cannot resolve a plain room of the other" "$(probe alpha-plain http://beta-beta-notes:8200/beta-notes/)" 000
addr=$(docker inspect -f '{{(index .NetworkSettings.Networks "beta-plain").IPAddress}}' beta-beta-notes 2>/dev/null)
is "... nor reach it by its address" "$(probe alpha-plain "http://$addr:8200/beta-notes/")" 000
is "a plain network has no way out" "$(probe beta-plain http://192.0.2.1/)" 000
is "a plain container that shows the operator's login to the hallway is turned away" "$(docker run --rm --network beta-plain curlimages/curl:8.22.0 -s -o /dev/null -w '%{http_code}' -m 4 "${operator[@]}" http://172.29.5.2:8084/beta/ 2>/dev/null || true)" 403

# --- tests, exec, logs, status --------------------------------------------------------------------------------------
# every room gets the server's own five checks (healthy; a stranger, a wrong identity, the operator, another website)
is "a trusted room's test: the server's own checks, then its test.sh" "$(srv alpha test alphaweb 2>&1 | tail -1)" "RESULT alphaweb pass=6 fail=0 skip=0"
is "a contained room's test: the server's own checks, then its test service" "$(srv beta test beta 2>&1 | tail -1)" "RESULT beta pass=6 fail=0 skip=0"
is "a contained room without a test service gets the server's checks alone" "$(srv beta test beta-notes 2>&1 | tail -1)" "RESULT beta-notes pass=5 fail=0 skip=1"
is "exec runs inside the room's own container, as the project's user" "$(srv beta exec beta -- id -u 2>&1)" "$uid"
is "what the command prints passes the server's filter (the operator's login)" "$(srv beta exec beta -- echo "$LOGIN" 2>&1)" "<operator>"
is "the filter leaves another web address alone" "$(srv beta exec beta -- echo https://example.org/page 2>&1)" "https://example.org/page"
ok "logs of a room can be asked for" srv beta logs beta --tail 5
ok "a project's status" srv beta status
ok "the server's status" srv status
ok "a project's doctor is clean" srv beta doctor
ok "config: the compose files and the routes of every project fit" srv alpha config
is "heal leaves a healthy project alone" "$(srv heal >/dev/null 2>&1; echo $?; docker ps --format '{{.Names}}' | grep -cE '^(alpha|beta)-')" "0"$'\n'"6"
ok "heal ran the trusted room's tick" test -s "$T/alpha/live/data/alphaweb/ticked"
TRIAL_FROM_CALLER=1 COMPOSE_FILE=/nonexistent/stray.yaml SERVER_TRIAL=$T "$REPO/bin/server" heal >/dev/null 2>&1
is "what the caller exported reaches no project (the command scrubs its environment)" "$(cat "$T/alpha/live/data/alphaweb/caller" 2>/dev/null)" "no"
ok "wire all runs every trusted room's wire.sh again" srv alpha wire all
docker stop -t 2 alpha-alphaweb >/dev/null 2>&1
is "heal leaves a stopped room stopped (down and sleep stay in effect)" "$(srv heal >/dev/null 2>&1; docker inspect -f '{{.State.Running}}' alpha-alphaweb)" "false"
ok "up brings the stopped room back" srv alpha up alphaweb
# the audit runs the leak tests too, and a stand-in for a tunnel fails those by design: here it must name nothing else
out=$(srv summary 2>&1)
is "the summary names both projects" "$(grep -c -E '^summary: alpha: .* \| beta: .*; audit: ' <<<"$out")" "1"
is "the audit names nothing but what a stand-in for a tunnel cannot pass" "$(grep 'FAIL audit: ' <<<"$out" | grep -v 'FAIL audit: core ' | grep -v -x -F -e "${OTHERS:-none}" -c)" "0"
docker run -d --rm --name trial-stranger alpine:3 sleep 60 >/dev/null 2>&1
out=$(srv summary 2>&1)
is "the audit names a running container that belongs to no project" "$(grep -c 'FAIL audit: the running container trial-stranger belongs to no project of the list' <<<"$out")" "1"
docker rm -f trial-stranger >/dev/null 2>&1

# --- the contract check as a gate ---------------------------------------------------------------------------------
route=$T/beta/live/deploy/rooms/beta/Caddyfile; cp "$route" "$T/route.keep"
printf '@beta path /beta /beta/*\nhandle @beta {\n\theader X-Leak {env.TS_OPERATOR_LOGIN}\n\treverse_proxy beta-tunnel:8100\n}\n' > "$route"
out=$(srv beta up 2>&1); rc=$?
is "up refuses a contained project whose route does more than pass requests on" "$rc $(grep -c 'do not keep the room contract' <<<"$out")" "1 1"
is "... and the hallway kept the route it had" "$(curl -s -m 10 "${operator[@]}" http://127.0.0.1:8084/beta/)" beta
ln -s /etc/passwd "$T/beta/live/deploy/rooms/beta/extra"
out=$(srv beta up 2>&1); rc=$?
is "up refuses a contained checkout that holds a link" "$rc $(grep -c 'plain files only' <<<"$out")" "1 1"
rm -f "$T/beta/live/deploy/rooms/beta/extra"; cp "$T/route.keep" "$route"
room=$T/beta/live/deploy/rooms/beta/room.json; cp "$room" "$T/room.keep"
jq '.links[0].path = "javascript:alert(1)"' "$T/room.keep" > "$room"
out=$(srv beta up 2>&1); rc=$?
is "up refuses a tile that links anywhere but to a path of the project" "$rc $(grep -c 'do not keep the room contract' <<<"$out")" "1 1"
cp "$T/room.keep" "$room"
# a folder inside one of the room's folders: what an earlier version of the room wrote there could be a link
comp=$T/beta/live/deploy/rooms/beta-notes/compose.yaml; cp "$comp" "$T/compose.keep"
sed -i 's#- \./data/beta-notes:/data#- ./data/beta-notes/inner:/data#' "$comp"
out=$(srv beta up 2>&1); rc=$?
is "up refuses a contained room that mounts a folder inside one of its folders" "$rc $(grep -c 'never a folder inside one' <<<"$out")" "1 1"
is "... and made no such folder" "$([[ -e $T/beta/data/beta-notes/inner ]] && echo there || echo none)" "none"
cp "$T/compose.keep" "$comp"
# a trusted project's route that Caddy cannot read: its up fails, and the other project's up is not touched by it
aroute=$T/alpha/live/rooms/alphaweb/Caddyfile; cp "$aroute" "$T/aroute.keep"
printf '@alphaweb path /alphaweb /alphaweb/*\nhandle @alphaweb {\n\tno_such_directive\n}\n' > "$aroute"
out=$(srv alpha up 2>&1); rc=$?
is "an up whose routes Caddy cannot read fails as a whole" "$rc $(grep -c 'do not fit together' <<<"$out")" "1 1"
is "... the hallway keeps the routes it had" "$(curl -s -m 10 "${operator[@]}" http://127.0.0.1:8080/alphaweb/)" alphaweb
out=$(srv beta up 2>&1); rc=$?
is "... and the other project's up does not meet the broken route" "$rc $(grep -c '^FAIL' <<<"$out")" "0 0"
cp "$T/aroute.keep" "$aroute"
ok "the mended project comes up again" srv alpha up

# --- a contained project is judged as it will run: what its files, its names and its values cannot do ---------------
# Each of these passes a reading of the lines. The judge is the model Compose builds from the files, with the
# project's real values, before every container.
bcomp=$T/beta/live/deploy/rooms/beta/compose.yaml; cp "$bcomp" "$T/bcomp.keep"
refused() { local out rc=0; out=$(srv beta up 2>&1) || rc=$?; is "up refuses $1" "$rc $(grep -c -- "$2" <<<"$out")" "1 1"; cp "$T/bcomp.keep" "$bcomp"; }   # refused <what> <words of the refusal>
printf '  "tunnel":\n    privileged: true\n    volumes:\n      - /:/host\n' >> "$bcomp"
refused "a room's file that changes its tunnel's service under a quoted key" "a room's file changes this service"
is "... and the tunnel is as it was" "$(docker inspect -f '{{.HostConfig.Privileged}} {{len .Mounts}}' beta-tunnel 2>/dev/null)" "false 0"
sed -i "s#^    container_name: beta-beta\$#&\n    \"env_file\": $T/alpha/live/.env#" "$bcomp"
refused "a quoted env_file that names another project's values" "sets env_file"
sed -i 's#^    container_name: beta-beta$#&\n    "profiles": [later]#' "$bcomp"
refused "a service that only a profile would start" "sets profiles"
printf '    stop_grace_period: 5s\xe2\x80\xa8networks: {default: {name: alpha-plain, external: true}}\n' >> "$bcomp"
refused "another project's network behind a line break that only Compose reads" "change what lies beneath the rooms"
cat >> "$bcomp" <<'YAML'
  alpha-alphaweb:
    image: python:3.14.8-alpine
    container_name: beta-alpha-alphaweb
    restart: "no"
    user: "${PUID}:${PGID}"
    command: ["true"]
    mem_limit: 64m
    pids_limit: 128
    cap_drop: [ALL]
    security_opt:
      - no-new-privileges:true
YAML
refused "a service named like a container of another project" "are named like its rooms"
# a variable whose made-up value passes and whose real value does not: another machine cannot know, the server does
cp "$T/beta/live/deploy/.env.example" "$T/example.keep"; cp "$T/beta/notes/inputs.env" "$T/inputs.keep"
sed -i 's#^TUNNEL_SERVER_COUNTRIES=Nowhere$#&\nBETA_STATE=./data/beta#' "$T/beta/live/deploy/.env.example"
sed -i 's#- \./data/beta:/data#- ${BETA_STATE}:/data#' "$bcomp"
echo 'BETA_STATE=/etc' >> "$T/beta/notes/inputs.env"
ok "(the project's own inputs give a variable its real value)" srv beta secrets init
is "another machine's look at such a file, with made-up values, finds nothing" "$("$REPO/kit/tools/contract.sh" --project beta --kind contained --doors guest --images python "$T/beta/live" 2>&1 | tail -1)" "contract: clean (2 room(s) of beta, contained)"
refused "a mount whose real value names a folder of the machine" "which lies outside the project's folder"
cp "$T/example.keep" "$T/beta/live/deploy/.env.example"; cp "$T/inputs.keep" "$T/beta/notes/inputs.env"
srv beta secrets init >/dev/null 2>&1
# the names in a contained project's .env are the project's to choose only inside its own prefix
sed -i 's#^BETA_API_KEY=$#&\nLD_PRELOAD=/tmp/planted.so#' "$T/beta/live/deploy/.env.example"
is "secrets init refuses a name that is not the project's (it would mean something to a tool)" "$(srv beta secrets init 2>&1 | grep -c "not this project's to name")" "1"
is "... the contract check names it" "$(srv beta doctor 2>&1 | grep -c "LD_PRELOAD is not this project's to name")" "1"
cp "$T/example.keep" "$T/beta/live/deploy/.env.example"
cp "$T/beta/.env" "$T/env.keep"; echo 'PATH=/nonexistent' >> "$T/beta/.env"
ok "... and a name that stands in such a .env all the same never reaches the command's own shell" srv beta status
is "... while doctor names it" "$(srv beta doctor 2>&1 | grep -c "holds PATH, which is not this project's to name")" "1"
cp "$T/env.keep" "$T/beta/.env"; chmod 600 "$T/beta/.env"
# a pull may have changed the files since the last up: a test container is judged like any other
sed -i 's#^    container_name: beta-beta-test$#&\n    privileged: true#' "$bcomp"
is "a contained room's test makes no container while the checkout does not keep the contract" "$(srv beta test beta 2>&1 | sort -u | grep -c -E '^FAIL beta test: the rooms of beta do not keep the room contract')" "1"
cp "$T/bcomp.keep" "$bcomp"
# every room of every contained project stands in one block of the guest door
broute=$T/beta/live/deploy/rooms/beta/Caddyfile; cp "$broute" "$T/broute.keep"
printf '@beta path /beta /beta/*\nhandle @beta-notes {\n\treverse_proxy beta-tunnel:8100\n}\n' > "$broute"
out=$(srv beta up 2>&1); rc=$?
is "up refuses a route whose handle names another room's matcher" "$rc $(grep -c 'handle with a matcher of this file' <<<"$out")" "1 1"
printf '@beta path /beta /beta/*\nrequest_body {\n\tmax_size 1KB\n}\nhandle @beta {\n\treverse_proxy beta-tunnel:8100\n}\n' > "$broute"
out=$(srv beta up 2>&1); rc=$?
is "... and a limit that would hold for every room of the door" "$rc $(grep -c 'max_size inside a handle' <<<"$out")" "1 1"
cp "$T/broute.keep" "$broute"
# the list: two projects never mean the same container, and a contained project's prefix is its name
cp "$T/projects.json" "$T/projects.keep"
jq '. + [(.[1] | .name = "beta-beta" | .title = "Beta two" | .prefix = "beta-beta" | .tunnels = {} | .plain = {subnet: "172.29.7.0/24", bridge: "br-bb-plain"})]' "$T/projects.keep" > "$T/projects.json"
is "a list in which two projects could name the same container is refused" "$(srv projects 2>&1 | grep -c 'could name the same container')" "1"
jq '.[1].prefix = "be"' "$T/projects.keep" > "$T/projects.json"
is "... and one whose contained project has a prefix other than its name" "$(srv projects 2>&1 | grep -c 'prefix is its own name')" "1"
cp "$T/projects.keep" "$T/projects.json"
out=$(srv beta up 2>&1); rc=$?
is "after all of it the contained project comes up as it was" "$rc $(grep -c '^FAIL' <<<"$out") $(curl -s -m 10 "${operator[@]}" http://127.0.0.1:8084/beta/)" "0 0 beta"

# --- the hardening's tests, as far as a stand-in can run them -------------------------------------------------------
out=$(srv test core --subset 2>&1)
is "test core runs through for the server and both projects" "$(grep -c '^RESULT core ' <<<"$out")" "1"
is "... a trusted room's own part in the leak tests is run" "$(grep -c '^PASS alphaweb its own part in the leak tests ran' <<<"$out")" "1"
is "... its door items pass" "$(grep -c -E '^PASS core 1[56]: (main door|.* door sets)' <<<"$out")" "8"
is "... a plain network reaches nothing (both projects)" "$(grep -c -E '^FAIL core 12: (alpha|beta)-plain' <<<"$out")" "0"
is "... and the stand-in tunnels fail the tunnel items, as a tunnel without a VPN must" "$(grep -E '^FAIL core (1|2): tunnel' <<<"$out" | wc -l)" "8"

# --- a third project comes and goes: admitted, pushed, pulled, started, taken off -----------------------------------
# gamma is contained and has no tunnel: one plain room, made here from the files of beta's plain room
G=$T/gamma-source; mkdir -p "$G/deploy/rooms"
cp -r "$HERE/beta/deploy/rooms/beta-notes" "$G/deploy/rooms/gamma"
find "$G" -type f -exec sed -i -e 's/beta-notes/gamma/g' -e 's/beta-gamma/gamma-gamma/g' -e "s/trial's made-up contained project/trial's third project/" {} +
printf '# .env.example of the third project of the trial.\n\n# Generated\nGAMMA_API_KEY=\n' > "$G/deploy/.env.example"
jq --arg u "$uid:$gid" '. + [{ "name": "gamma", "title": "Gamma", "purpose": "A third made-up project: it comes and goes.", "kind": "contained", "folder": "deploy", "state": "beside",
  "prefix": "gamma", "doors": ["guest"], "tunnels": {}, "plain": { "subnet": "172.29.6.0/24", "bridge": "br-gamma-plain" }, "user": $u, "images": ["python"], "slice": true }]' "$T/projects.json" > "$T/projects.new" && mv "$T/projects.new" "$T/projects.json"
out=$(srv doctor --static 2>&1); rc=$?
is "a project that is listed and not admitted yet is a note, not a fault" "$rc $(grep -c 'doctor: note: gamma: in the list, not admitted yet' <<<"$out")" "0 1"
is "... a verb for it says what comes first" "$(srv gamma status 2>&1 | grep -c 'not admitted yet: server admit gamma comes first')" "1"
is "... and the other projects' up is not disturbed by it" "$(srv beta up >/dev/null 2>&1; echo $?)" "0"
ok "a project that is in the list is admitted: its folder, its repository, its checkout, its network" srv admit gamma
is "... the checkout of a contained project takes no link from its repository" "$(git -C "$T/gamma/live" config core.symlinks)" "false"
# admitted and never started: nothing of it runs, so no verb for the whole server may trip over it (the timers run them)
out=$(srv doctor --static 2>&1); rc=$?
is "a project that is admitted and was never started is a note, not a fault" "$rc $(grep -c 'doctor: note: gamma: admitted, not started yet' <<<"$out")" "0 1"
is "... heal passes it by, and status names it" "$(srv heal >/dev/null 2>&1; echo $?) $(srv status 2>&1 | grep -c '== gamma: admitted, not started yet')" "0 1"
is "... and a verb that needs its files says what comes first" "$(srv gamma up 2>&1 | grep -c 'nothing was pulled into the checkout of gamma yet')" "1"
# its branch has a name of its own: the checkout on the server follows the one branch that was pushed
( cd "$G" && git init -q -b trunk . && git -c user.name=trial -c user.email=trial@example.org add -A && git -c user.name=trial -c user.email=trial@example.org commit -q -m "the third project" && git push -q "$T/gamma/repo.git" trunk ) >/dev/null 2>&1
ok "pull brings the checkout to what was pushed" srv gamma pull
ok "its secrets are made" srv gamma secrets init
ok "the hallway is made anew and joins the new project's network" srv hallway
is "... it stands in four networks now" "$(docker inspect -f '{{len .NetworkSettings.Networks}}' server-hallway 2>/dev/null)" "4"
out=$(srv gamma up 2>&1); rc=$?
is "up of a project without a tunnel ends without failures" "$rc $(grep -c '^FAIL' <<<"$out")" "0 0"
is "its room answers on its door" "$(curl -s -m 10 "${operator[@]}" http://127.0.0.1:8084/gamma/)" gamma
is "the front page lists three sections" "$(curl -s -m 10 "${operator[@]}" http://127.0.0.1:8080/rooms.json | jq -r 'map(.project) | join(" ")')" "alpha beta gamma"
is "the other projects' rooms answer as before" "$(curl -s -m 10 "${operator[@]}" http://127.0.0.1:8084/beta/)" beta
out=$(srv gamma test all 2>&1)
is "test all of a project without a tunnel: its plain network reaches nothing" "$(grep -c -E '^FAIL core 12: gamma-plain' <<<"$out") $(grep -c -E '^PASS core 12: gamma-plain' <<<"$out" | awk '{print ($1 > 5) ? "many" : "few"}')" "0 many"
ok "retire takes the project's containers, routes and network off" srv retire gamma
is "... its room is gone from the door" "$(code "${operator[@]}" http://127.0.0.1:8084/gamma/)" 404
is "... its network is gone" "$(docker network inspect gamma-plain >/dev/null 2>&1; echo $?)" "1"
is "... no container of it is left" "$(docker ps -aq --filter label=com.docker.compose.project=gamma | wc -l)" "0"
# its line is still in the list: until it leaves, nothing may bring the project back (a reboot runs boot)
is "... it counts as not admitted from then on, and status says so" "$(srv status 2>&1 | grep -c '== gamma: retired')" "1"
srv boot >/dev/null 2>&1 || true
is "... and a boot does not bring it back" "$(docker ps -aq --filter label=com.docker.compose.project=gamma | wc -l) $(docker network inspect gamma-plain >/dev/null 2>&1; echo $?)" "0 1"
is "forget refuses a project that was not retired" "$(srv forget beta 2>&1 | grep -c 'was not retired')" "1"
ok "forget takes back the machine's part of a retired project's admission (a trial has no such part)" srv forget gamma
is "... and deletes nothing of it" "$([[ -d $T/gamma/data && -d $T/gamma/live/.git ]] && echo kept || echo gone)" "kept"
is "... and the others answer as before" "$(curl -s -m 10 "${operator[@]}" http://127.0.0.1:8084/beta/) $(curl -s -m 10 "${operator[@]}" http://127.0.0.1:8080/alphaweb/)" "beta alphaweb"
jq 'map(select(.name != "gamma"))' "$T/projects.json" > "$T/projects.new" && mv "$T/projects.new" "$T/projects.json"
ok "after its line left the list, the hallway is made anew without it" srv hallway
is "... and the front page lists two sections again after the next up" "$(srv alpha up >/dev/null 2>&1; curl -s -m 10 "${operator[@]}" http://127.0.0.1:8080/rooms.json | jq -r 'map(.project) | join(" ")')" "alpha beta"

# --- the gate: what a contained project's key opens, tried with deliberate faults -----------------------------------
gate() { SSH_ORIGINAL_COMMAND=$2 SERVER_TRIAL=$T "$REPO/bin/gate" "$1" 2>&1; }      # gate <project of the key> <what was asked>
opens() { local out rc=0; out=$(gate beta "$2") || rc=$?; if ((rc == 0)); then pass "the gate passes on: $1"; else fail "the gate refused: $1 (${out:0:80})"; fi; }
shut() { local out rc=0; out=$(gate beta "$2") || rc=$?; if ((rc == 1)) && [[ $out == gate:* && $(wc -l <<<"$out") == 1 ]]; then pass "the gate refuses: $1"; else fail "the gate did not refuse: $1 (exit $rc, ${out:0:80})"; fi; }
opens "the server's command for the key's own project" "server beta status"
is "... and what it prints is the command's" "$(gate beta 'server beta exec beta -- id -u')" "$uid"
is "... a room's tests through the gate" "$(gate beta 'server beta test beta' | tail -1)" "RESULT beta pass=6 fail=0 skip=0"
is "... the operator's inputs arrive on standard input, unread" "$(printf 'TUNNEL_WIREGUARD_PRIVATE_KEY=madeupkey\nTUNNEL_WIREGUARD_ADDRESSES=10.99.0.2/32\n' | gate beta 'server beta inputs' | head -1)" "inputs: notes/inputs.env of beta written (2 value(s)); secrets init builds .env from it"
is "... and the command says by name whether the tunnel's two values are there" "$(printf 'TUNNEL_WIREGUARD_PRIVATE_KEY=madeupkey\n' | gate beta 'server beta inputs' | grep -c -E 'PRIVATE_KEY is there|ADDRESSES is NOT there')" "2"
printf 'TUNNEL_WIREGUARD_PRIVATE_KEY=madeupkey\nTUNNEL_WIREGUARD_ADDRESSES=10.99.0.2/32\n' | gate beta 'server beta inputs' >/dev/null
# a call whose input does not end must hold up nobody: the input is read before the server's one lock is taken
( sleep 8 | srv beta inputs >/dev/null 2>&1 ) & waiting=$!
sleep 1; t0=$SECONDS; srv beta secrets init >/dev/null 2>&1; took=$((SECONDS - t0))
is "inputs waits for its standard input without holding the server's lock" "$( ((took < 6)) && echo free || echo "held for $took s")" "free"
wait "$waiting" 2>/dev/null
shut "a login without a command (no shell)" ""
shut "a shell" "bash"
shut "a shell with a script" "bash -c id"
shut "another project" "server alpha status"
shut "a verb for the whole server" "server status"
shut "a verb that changes the machine" "server admit gamma"
shut "a second command behind a semicolon" "server beta status; id"
shut "a command substitution" 'server beta status $(id)'
shut "backticks" 'server beta status `id`'
shut "a pipe" "server beta status | cat"
shut "double quotes" 'server beta exec beta -- sh -c "id"'
shut "single quotes" "server beta exec beta -- sh -c 'id'"
shut "a second line" $'server beta status\nid'
shut "the passwords in clear" "server beta secrets show --reveal"
shut "a message on the alert path" "server beta notify hello world"
shut "a verb the command keeps for itself" "server beta _audit"
shut "a file copy" "scp -t notes/inputs.env"
shut "a look at a file" "cat /etc/passwd"
shut "another project's repository" "git-receive-pack 'alpha/repo.git'"
shut "a path that climbs out of its own repository" "git-upload-pack 'beta/repo.git/../../alpha/repo.git'"
shut "its own repository before the project was admitted" "git-upload-pack 'beta/repo.git'"
# git itself through the gate: a stand-in for ssh hands the gate what git asks for, with the key of gamma
cat > "$T/ssh-as-gamma" <<SSH
#!/bin/sh
# a stand-in for ssh in the trial: whatever git asks the far side for goes to the gate, as the key of gamma would
for last in "\$@"; do :; done
SSH_ORIGINAL_COMMAND="\$last" SERVER_TRIAL="$T" exec "$REPO/bin/gate" gamma
SSH
chmod +x "$T/ssh-as-gamma"
is "a fetch from the key's own repository passes the gate" "$(GIT_SSH="$T/ssh-as-gamma" GIT_SSH_VARIANT=simple git ls-remote trial:gamma/repo.git 2>/dev/null | grep -c 'refs/heads/trunk')" "1"
( cd "$G" && echo "a second commit" > deploy/note.txt && git -c user.name=trial -c user.email=trial@example.org add -A && git -c user.name=trial -c user.email=trial@example.org commit -q -m "a second commit" ) >/dev/null 2>&1
is "a push to the key's own repository passes the gate" "$(cd "$G" && GIT_SSH="$T/ssh-as-gamma" GIT_SSH_VARIANT=simple git push -q trial:gamma/repo.git trunk >/dev/null 2>&1; echo $?; git --git-dir="$T/gamma/repo.git" log --oneline trunk | wc -l)" "0"$'\n'"2"
is "a fetch from another project's repository does not" "$(GIT_SSH="$T/ssh-as-gamma" GIT_SSH_VARIANT=simple git ls-remote trial:beta/repo.git >/dev/null 2>&1; echo $?)" "128"

# --- down -----------------------------------------------------------------------------------------------------------
# the brake holds whatever the checkout says: a contained project is stopped by its containers' label
cp "$bcomp" "$T/bcomp.keep"; printf 'services: [\n' > "$bcomp"
ok "down stops a contained project's rooms and tunnels, also when its files cannot be read" srv beta down
is "... nothing of it runs" "$(docker ps --format '{{.Names}}' | grep -c '^beta-')" "0"
is "... and what Compose says about such files is not passed on" "$(srv beta logs beta 2>&1 | grep -c 'cannot be read as they are')" "1"
cp "$T/bcomp.keep" "$bcomp"
is "... and leaves the other project and the hallway alone" "$(docker ps --format '{{.Names}}' | grep -E '^(alpha-|server-hallway)' | wc -l)" "4"

# --- the weekly update: every started project in turn, its rooms up, its leak tests, its line in the log -------------
# (the pull itself is left out here: a trial pulls nothing; on the server it is one docker compose pull per service)
out=$(srv update 2>&1)
is "update walks every started project and brings its rooms up" "$(grep -c -E '^update: (alpha|beta): pull ok, up ok' <<<"$out")" "2"
is "... nothing runs twice or is missing afterwards" "$(docker ps --format '{{.Names}}' | grep -cE '^(alpha-|beta-|server-hallway)')" "7"
is "... and its log has a line for the server and for each project" "$(grep -c -E ' update (server|alpha|beta): ' "$T/server/data/ops/updates.log" 2>/dev/null)" "3"
is "... a room answers as before" "$(curl -s -m 10 "${operator[@]}" http://127.0.0.1:8084/beta/)" beta

ok "down stops everything" srv down
is "... nothing of the trial runs" "$(docker ps --format '{{.Names}}' | grep -cE '^(alpha-|beta-|server-hallway)')" "0"
out=$(srv boot 2>&1); rc=$?
is "boot brings the hallway and every project back" "$rc $(docker ps --format '{{.Names}}' | grep -cE '^(alpha-|beta-|server-hallway)')" "0 7"
is "... and a room answers again" "$(curl -s -m 10 "${operator[@]}" http://127.0.0.1:8084/beta/)" beta

echo "RESULT trial pass=$N_PASS fail=$N_FAIL"
((N_FAIL == 0))
