#!/usr/bin/env bash
# kit/tools/contract.sh — the room contract's static half, for one project.
#
# It reads the rooms in a project's deploy folder and says what in them breaks the
# contract, before anything is pushed. It starts nothing, changes nothing and needs no
# server. The server's own check is the judge; this is the same look, earlier.
#
#   contract.sh --project NAME [options] <checkout>
#
#   --project NAME   the project's name on the server
#   --kind KIND      trusted | contained                      (default: contained)
#   --folder PATH    the deploy folder inside the checkout    (default: deploy; . = root)
#   --state WHERE    beside | inside: where the state lies    (default: beside)
#   --prefix TEXT    what room names and paths begin with     (default: the project's name)
#   --doors LIST     the doors its rooms may be on            (default: documents)
#   --tunnels LIST   its tunnels                              (default: tunnel)
#   --images LIST    a contained project: the images it may run, by name (default: any)
#   --memory MB      its memory budget                        (default: not checked)
#   --base FILE      a compose file that stands for what the server adds beneath the
#                    rooms (default: a stand-in made here)
#   --sealed LIST    folders under data/ that are root's on the server and may hold other
#                    mounts' sources (the operator's)
#   --as-run DIR     the server's own call for a contained project: the model is judged as
#                    Docker will be handed it, read against the project's folder DIR, with
#                    the values of the .env there (default: a made-up folder and made-up
#                    values, which is all another machine has)
#
# The values are those of the project's line in the list of projects (config/projects.json); lists
# are separated by commas. Output: one "contract: FAIL <room>: <what>" line per problem,
# then "contract: clean" or the count. It ends with 1 on a problem, 2 on wrong use and 3
# when a tool is missing (jq, docker compose).
#
# Nothing here is secret and nothing is read but the checkout: .env.example gives the
# variables' names, and a made-up value stands in for each. Only with --as-run are the
# project's real values read, and by Compose alone: no line this tool prints shows one.
#
# The lines of a file are read first: they say early and plainly what is wrong. The judge
# is the model Compose builds from the files, with every profile switched on: a key can be
# spelled in ways no line-reader sees, and what Compose would start is what counts.
# shellcheck disable=SC2016  # $c, $t, $ok and their kin are jq's variables, not the shell's
set -uo pipefail

# What a room's service may set. Any other key is the operator's to allow first.
SERVICE_KEYS='["cap_add","cap_drop","command","container_name","depends_on","entrypoint","environment","healthcheck","image","mem_limit","memswap_limit","network_mode","networks","pids_limit","restart","security_opt","stop_grace_period","tmpfs","user","volumes","working_dir"]'
# The capabilities a room may add back: what an image's own start needs to become its user.
ROOM_CAPS='["CHOWN","DAC_OVERRIDE","FOWNER","SETGID","SETUID","KILL"]'
# The values the server gives every project; they need no line in .env.example.
SHARED=(TZ PUID PGID SERVER_HOST)
# The scripts that run on the machine itself: a contained room has none of them.
HOST_SCRIPTS=(init.sh wire.sh test.sh tick.sh core.sh derive.sh)
# Names no room and no service may take.
RESERVED=(rooms dashboard ops workshop server hallway caddy)

PROJECT='' KIND=contained FOLDER=deploy STATE=beside PREFIX='' PREFIX_SET=0
DOORS=documents TUNNELS=tunnel IMAGES='' MEMORY='' BASE='' SEALED='' CHECKOUT='' ASRUN=''
FAILS=0
MASK=()                                      # with --as-run: the values of the project's own .env, which no line here may show

usage() { sed -n '2,39p' "${BASH_SOURCE[0]}" | sed 's/^# \{0,1\}//'; }
die() { echo "contract: $*" >&2; exit 2; }
fail() {                                     # fail <what>: one problem; a value of the project's own .env is never shown
  local m="$*" v
  for v in "${MASK[@]+"${MASK[@]}"}"; do m=${m//"$v"/<a value>}; done
  echo "contract: FAIL $m"; FAILS=$((FAILS + 1))
}
note() { echo "contract: note: $*"; }
in_list() { local x=$1; shift; local i; for i in "$@"; do [[ $i == "$x" ]] && return 0; done; return 1; }

while (($#)); do
  case $1 in
    --project|--kind|--folder|--state|--prefix|--doors|--tunnels|--images|--memory|--base|--sealed|--as-run)
      (($# >= 2)) || die "$1 needs a value"
      case $1 in
        --project) PROJECT=$2;; --kind) KIND=$2;; --folder) FOLDER=$2;; --state) STATE=$2;;
        --prefix) PREFIX=$2; PREFIX_SET=1;; --doors) DOORS=$2;; --tunnels) TUNNELS=$2;;
        --images) IMAGES=$2;; --memory) MEMORY=$2;; --base) BASE=$2;; --sealed) SEALED=$2;; --as-run) ASRUN=$2;;
      esac
      shift 2;;
    -h|--help) usage; exit 0;;
    --*) die "unknown option $1 (--help lists them)";;
    *) [[ -z $CHECKOUT ]] || die "one checkout at a time"; CHECKOUT=$1; shift;;
  esac
done
[[ -n $PROJECT && -n $CHECKOUT ]] || { usage >&2; exit 2; }
[[ $PROJECT =~ ^[a-z][a-z0-9-]*$ ]] || die "--project: lowercase letters, digits and dashes"
in_list "$KIND" trusted contained || die "--kind: trusted or contained"
in_list "$STATE" beside inside || die "--state: beside or inside"
[[ -z $MEMORY || $MEMORY =~ ^[0-9]+$ ]] || die "--memory: megabytes, as a number"
((PREFIX_SET)) || PREFIX=$PROJECT
[[ -d $CHECKOUT ]] || die "no folder $CHECKOUT"
CHECKOUT=$(cd "$CHECKOUT" && pwd)
FOLDER=${FOLDER%/}; [[ -n $FOLDER ]] || FOLDER=.
if [[ $FOLDER == . ]]; then DEPLOY=$CHECKOUT; else DEPLOY=$CHECKOUT/$FOLDER; fi
ROOMS=$DEPLOY/rooms
EXAMPLE=$DEPLOY/.env.example
[[ -d $ROOMS ]] || die "no rooms folder at $ROOMS (is --folder right?)"
IFS=, read -r -a DOOR_LIST <<<"$DOORS"
IFS=, read -r -a TUNNEL_LIST <<<"$TUNNELS"
IFS=, read -r -a IMAGE_LIST <<<"$IMAGES"
IFS=, read -r -a SEALED_LIST <<<"$SEALED"
command -v jq >/dev/null 2>&1 || { echo "contract: jq is missing: nothing was checked" >&2; exit 3; }
if [[ -n $ASRUN ]]; then
  [[ -d $ASRUN ]] || die "--as-run: no folder $ASRUN"
  ASRUN=$(cd "$ASRUN" && pwd)
  # what no line here may show: every value of the project's own .env that is long enough to be one
  if [[ -f $ASRUN/.env && ! -L $ASRUN/.env ]]; then
    while IFS= read -r line; do v=${line#*=}; ((${#v} >= 6)) && MASK+=("$v"); done < <(grep -E '^[A-Z][A-Z0-9_]*=' "$ASRUN/.env" || true)
  fi
fi

# rooms ------------------------------------------------------------------------
all_rooms() {
  local d
  for d in "$ROOMS"/*/; do
    [[ -d $d ]] || continue
    d=${d%/}; d=${d##*/}
    [[ $d == _template ]] || echo "$d"
  done
}
rj() { jq -r "$2" "$ROOMS/$1/room.json" 2>/dev/null; }          # rj <room> <jq filter>
room_services() {                                               # the services a room's file defines: keys two spaces under services:
  awk '/^services:/{s=1;next} s&&/^[^ #]/{s=0} s&&/^  [A-Za-z0-9_-]+:/{sub(/:.*/,"");sub(/^  /,"");print}' "$ROOMS/$1/compose.yaml" 2>/dev/null
}
room_of_service() {
  local svc=$1 r
  for r in "${ROOM_LIST[@]+"${ROOM_LIST[@]}"}"; do room_services "$r" | grep -qx -- "$svc" && { echo "$r"; return 0; }; done
  return 1
}
documented() { in_list "$1" "${SHARED[@]}" || { [[ -f $EXAMPLE ]] && grep -qE "^$1=" "$EXAMPLE"; }; }
has_prefix() { [[ -z $PREFIX || $1 == "$PREFIX" || $1 == "$PREFIX"-* ]]; }
# a tunnel's own variables, as the server names them: tunnel -> TUNNEL_..., word-tunnel -> WORD_... and WORD_TUNNEL_API_KEY
tunnel_vars() {                                                 # tunnel_vars <tunnel>: its key, its address, its countries, its control key
  local wg=${1%tunnel} kv=${1^^}; wg=${wg%-}; wg=${wg:-tunnel}; wg=${wg^^}; wg=${wg//-/_}
  printf '%s\n' "${wg}_WIREGUARD_PRIVATE_KEY" "${wg}_WIREGUARD_ADDRESSES" "${wg}_SERVER_COUNTRIES" "${kv//-/_}_API_KEY"
}
# own_name <NAME>: whether a contained project may give a variable this name: what the server gives every project,
# its tunnels' own names, and names that begin with its prefix in capitals (EXAMPLE_...). Compose reads the
# project's .env by itself, and there a name such as COMPOSE_FILE or DOCKER_HOST would be an instruction to it.
own_name() {
  local n=$1 t up=${PREFIX^^}; up=${up//-/_}
  in_list "$n" "${SHARED[@]}" && return 0
  [[ -n $up && $n == "$up"_* ]] && return 0
  for t in "${TUNNEL_LIST[@]+"${TUNNEL_LIST[@]}"}"; do tunnel_vars "$t" | grep -qx -- "$n" && return 0; done
  return 1
}

mapfile -t ROOM_LIST < <(all_rooms)
((${#ROOM_LIST[@]})) || note "no room in $ROOMS yet"

# A contained project's checkout holds plain files and folders, nothing else. The server reads the deploy folder
# and mounts folders of the checkout into the project's containers: a link there could name any file of the
# server. (On the server a link in the repository arrives as a small plain file, so nothing may depend on one.)
if [[ $KIND == contained ]]; then
  odd=$(find "$CHECKOUT" -path "$CHECKOUT/.git" -prune -o \( -type l -o -type p -o -type s -o -type b -o -type c \) -print 2>/dev/null | wc -l)
  ((odd == 0)) || fail "the checkout holds $odd link(s) or special file(s); a contained project's checkout holds plain files and folders only"
fi

# the example file: every line a name and a value in the character set ----------
if [[ -f $EXAMPLE ]]; then
  lno=0
  while IFS= read -r line || [[ -n $line ]]; do
    lno=$((lno + 1))
    [[ -z $line || $line == '#'* ]] && continue
    if [[ ! $line =~ ^[A-Z][A-Z0-9_]*= ]]; then fail ".env.example: line $lno is not NAME=value"
    elif [[ ! ${line#*=} =~ ^[A-Za-z0-9._:@+/=,-]*$ ]]; then fail ".env.example: the value of ${line%%=*} is outside the character set"
    elif [[ $KIND == contained ]] && ! own_name "${line%%=*}"; then
      fail ".env.example: the variable ${line%%=*} is not this project's to name: a contained project's variables begin with its prefix in capitals, its tunnel's own names apart"
    fi
  done < "$EXAMPLE"
else
  fail ".env.example is missing in the deploy folder ($FOLDER)"
fi

# each room, by its own files ---------------------------------------------------
for r in "${ROOM_LIST[@]+"${ROOM_LIST[@]}"}"; do
  dir=$ROOMS/$r
  [[ $r =~ ^[a-z][a-z0-9-]*$ ]] || fail "$r: a room's name is lowercase letters, digits and dashes"
  in_list "$r" "${RESERVED[@]}" "${TUNNEL_LIST[@]}" && fail "$r: this name is the server's"
  has_prefix "$r" || fail "$r: a room's name begins with its project's prefix ($PREFIX, or $PREFIX-...)"
  for f in room.json compose.yaml Caddyfile; do [[ -f $dir/$f ]] || fail "$r: $f is missing"; done
  if [[ $KIND == contained ]]; then
    for f in "${HOST_SCRIPTS[@]}"; do
      [[ ! -e $dir/$f ]] || fail "$r: $f would run on the machine itself; a contained room has no such script (a one-shot service, a test service does that work)"
    done
    [[ ! -e $dir/seed ]] || fail "$r: seed/ is rendered by a script on the machine; a contained room configures itself inside its containers"
  else
    [[ -f $dir/test.sh ]] || fail "$r: test.sh is missing"
  fi
  [[ -f $dir/room.json ]] || continue
  jq -e . "$dir/room.json" >/dev/null 2>&1 || { fail "$r: room.json is not valid JSON"; continue; }
  [[ $(rj "$r" '.name') == "$r" ]] || fail "$r: room.json name differs from the folder"
  ns=$(rj "$r" '.namespace // ""')
  in_list "$ns" plain "${TUNNEL_LIST[@]}" || fail "$r: room.json namespace is '$ns'; it is plain or one of the project's tunnels (${TUNNELS//,/, })"
  door=$(rj "$r" '.door // ""')
  in_list "$door" "${DOOR_LIST[@]}" || fail "$r: room.json door is '$door'; the project's doors are ${DOORS//,/, }"
  jq -e '(.ports | type) == "object" and ([.ports[] | type == "number"] | all)' "$dir/room.json" >/dev/null 2>&1 || fail "$r: room.json ports names every port by service, as numbers"
  jq -e '(.ram_mb | type) == "number"' "$dir/room.json" >/dev/null 2>&1 || fail "$r: room.json ram_mb is a number"
  jq -e '(.title | type) == "string" and (.description | type) == "string"' "$dir/room.json" >/dev/null 2>&1 || fail "$r: room.json needs a title and a description for the front page"
  free=$(rj "$r" '.unthrottled // ""')
  if [[ -n $free ]]; then
    [[ $free =~ ^[0-9]{4}-[0-9]{2}-[0-9]{2}$ ]] || fail "$r: room.json unthrottled is the day the measuring phase began (YYYY-MM-DD)"
    [[ $(rj "$r" '.ram_mb') == 0 ]] || fail "$r: room.json says unthrottled, so ram_mb is 0 until the phase ends"
    note "$r runs without a memory or process limit since $free: only by the operator's word"
  fi
  for n in $(rj "$r" '.needs[]?'); do
    [[ -f $ROOMS/$n/room.json ]] || fail "$r: needs '$n', which is no room of this project"
  done
  # a tile on the front page links to a plain path of the project's own rooms, never anywhere else: the front
  # page is the main door's, and a link is followed there
  jq -e '(.links // []) | type == "array" and all(.[]; (type == "object") and (.title | type == "string") and (.path | type == "string"))' "$dir/room.json" >/dev/null 2>&1 ||
    fail "$r: room.json links is a list of tiles, each with a title and a path"
  while IFS= read -r link; do
    [[ -n $link ]] || continue
    seg=${link#/}; seg=${seg%%/*}
    if [[ ! $link =~ ^/[A-Za-z0-9._~/-]*$ || $link == //* ]]; then fail "$r: room.json links holds a path that is no plain path of this server (letters, digits and . _ ~ / - after one slash)"
    elif ! has_prefix "$seg"; then fail "$r: room.json links to $link; a path of this project begins with /$PREFIX"; fi
  done < <(rj "$r" '.links[]?.path // empty')
  secs=$(rj "$r" '.tick_seconds // empty')
  if [[ -n $secs ]]; then
    [[ $secs =~ ^[0-9]+$ ]] && ((secs >= 1 && secs <= 480)) || fail "$r: room.json tick_seconds is a number of seconds, 480 at most"
    [[ $KIND == trusted ]] || fail "$r: room.json tick_seconds is for a trusted room's tick.sh; a contained room has none"
  fi
  for v in $(rj "$r" '.rotate.env[]?, .rotate.password[]?'); do
    if [[ ! $v =~ ^[A-Z][A-Z0-9_]*$ ]] || ! { [[ -f $EXAMPLE ]] && grep -qE "^$v=" "$EXAMPLE"; }; then
      fail "$r: room.json rotate names $v, which is no upper-case variable documented in .env.example"
    fi
  done
  pinned=$(rj "$r" '.pinned // ""')
  if [[ $pinned =~ ^[0-9]{4}-[0-9]{2}-[0-9]{2}$ ]] && pinned_at=$(date -d "$pinned" +%s 2>/dev/null) && (( $(date +%s) - pinned_at > 90 * 86400 )); then
    note "$r was pinned on $pinned, more than 90 days ago"
  fi

  # the route
  if [[ -f $dir/Caddyfile ]]; then
    grep -qE '^[[:space:]]*log([[:space:]]|$)' "$dir/Caddyfile" && fail "$r: Caddyfile has a log directive (no door keeps an access log)"
    grep -qE '^[[:space:]]*(root|file_server|import|bind|tls|forward_auth|php_fastcgi)([[:space:]]|$)' "$dir/Caddyfile" &&
      fail "$r: Caddyfile serves, imports or binds something of the hallway's own; a route only passes requests on to its room"
    mapfile -t own_services < <(room_services "$r")
    while IFS= read -r target; do
      if [[ ! $target =~ ^([a-z][a-z0-9-]*):([0-9]+)$ ]]; then
        fail "$r: Caddyfile passes on to '$target'; an upstream is one container and one port"; continue
      fi
      host=${BASH_REMATCH[1]}; port=${BASH_REMATCH[2]}
      rj "$r" '.ports[]?' | grep -qx -- "$port" || fail "$r: Caddyfile passes on to port $port, which room.json does not list"
      if [[ $ns == plain ]]; then
        want=''
        for s in "${own_services[@]+"${own_services[@]}"}"; do [[ $host == "$PROJECT-$s" ]] && want=$s; done
        [[ -n $want ]] || fail "$r: Caddyfile passes on to '$host'; a plain room is reached by its container's name ($PROJECT-<service>), never by a service's name"
      else
        [[ $host == "$PROJECT-$ns" ]] || fail "$r: Caddyfile passes on to '$host'; a room inside a tunnel is reached at $PROJECT-$ns, the tunnel's container, never by a service's name"
      fi
    done < <(sed -nE 's/^[[:space:]]*reverse_proxy[[:space:]]+([^[:space:]{]+).*/\1/p' "$dir/Caddyfile")
    grep -qE '^[[:space:]]*reverse_proxy[[:space:]]*(\{|$)' "$dir/Caddyfile" && fail "$r: Caddyfile names its upstream inside a block; write it on the reverse_proxy line"
    if [[ $KIND == contained ]]; then
      # A contained room's route is written in a few fixed forms and nothing else. Its text is loaded into the
      # hallway, which holds the operator's login and every other project's routes: a directive that reads the
      # hallway's environment or files, rewrites a path or sets a header would act there. What a program needs
      # beyond these forms (headers, limits of its own) it does itself.
      # Every room of every contained project stands in one block of the guest door. So a matcher is named like
      # its room (two rooms' matchers never meet), a handle names a matcher of this very file, and what would act
      # on the whole door if it stood alone (reverse_proxy, request_body) stands inside a handle.
      depth=0; lno=0; odd_lines=''; own_matchers=()
      rp='/'"$r"                                                   # the room's own path
      while IFS= read -r rline || [[ -n $rline ]]; do
        lno=$((lno + 1))
        rline=${rline#"${rline%%[![:space:]]*}"}; rline=${rline%"${rline##*[![:space:]]}"}
        [[ -z $rline || $rline == '#'* ]] && continue
        if [[ $rline =~ ^@($r([_-][a-z0-9_-]*)?)\ path(\ $rp(/\*|/[a-z0-9][a-z0-9/_.-]*(/\*)?)?)+$ ]]; then own_matchers+=("${BASH_REMATCH[1]}")
        elif [[ $rline =~ ^handle\ @([a-z][a-z0-9_-]*)\ \{$ ]]; then
          in_list "${BASH_REMATCH[1]}" "${own_matchers[@]+"${own_matchers[@]}"}" || odd_lines+=" $lno"
          depth=$((depth + 1))
        elif [[ $rline == "handle_path $rp/* {" ]]; then depth=$((depth + 1))
        elif [[ $rline == 'request_body {' ]]; then ((depth >= 1)) || odd_lines+=" $lno"; depth=$((depth + 1))
        elif [[ $rline == '}' ]]; then depth=$((depth - 1)); ((depth >= 0)) || odd_lines+=" $lno"
        elif [[ $rline == "redir $rp $rp/" ]]; then :
        elif [[ $rline =~ ^reverse_proxy\ [a-z][a-z0-9-]*:[0-9]+$ ]]; then ((depth >= 1)) || odd_lines+=" $lno"
        elif [[ $rline =~ ^max_size\ [0-9]+(KB|MB|GB)$ ]]; then ((depth >= 2)) || odd_lines+=" $lno"
        else odd_lines+=" $lno"; fi
      done < "$dir/Caddyfile"
      ((depth == 0)) || odd_lines+=" (a block is not closed)"
      [[ -z $odd_lines ]] || fail "$r: Caddyfile line(s)$odd_lines: a contained room's route is written in the forms kit/templates/contained/Caddyfile shows and nothing else (a matcher named like the room for /$r and /$r/*, handle with a matcher of this file or handle_path, redir /$r /$r/, reverse_proxy to its own container inside a handle, request_body with max_size inside a handle)"
    fi
    # a room that is no page to visit has a route file with no route in it: no fault
    if [[ -n $PREFIX ]]; then
      while IFS= read -r word; do
        seg=${word#/}; seg=${seg%%/*}; seg=${seg%%\**}
        has_prefix "$seg" || fail "$r: Caddyfile claims the path $word; a path of this project begins with /$PREFIX"
      done < <(grep -vE '^[[:space:]]*#' "$dir/Caddyfile" |
        grep -E '^[[:space:]]*(@[A-Za-z0-9_-]+[[:space:]]+)?(not[[:space:]]+)?(path|path_regexp|handle|handle_path|redir|route|rewrite)([[:space:]]|$)' |
        tr -s '[:space:]' '\n' | grep -E '^/' || true)
    fi
  fi

  # the containers, as the file is written
  cf=$dir/compose.yaml
  if [[ -f $cf ]]; then
    [[ $(grep -E '^[^[:space:]#]' "$cf" || true) == services: ]] || fail "$r: compose.yaml has a top-level key other than services: (the project's name, networks and tunnel are the server's)"
    grep -qE '^[[:space:]]*ports:' "$cf" && fail "$r: compose.yaml publishes ports (only the hallway does)"
    grep -qE '^[[:space:]]+build[[:space:]]*:' "$cf" && fail "$r: compose.yaml builds an image; a room runs a pinned image (a build is a one-shot service)"
    grep -qE 'DOCKER_MODS|INSTALL_PACKAGES|custom-cont-init\.d|custom-services\.d|docker\.sock' "$cf" && fail "$r: compose.yaml carries DOCKER_MODS, INSTALL_PACKAGES, a custom init or the Docker socket"
    grep -qE '(^|[[:space:],{])env_file[[:space:]]*:' "$cf" && fail "$r: compose.yaml has an env_file (it hands a container a whole file of values; name each variable under environment:)"
    if [[ $KIND == contained ]]; then
      grep -vE '^[[:space:]]*#' "$cf" | grep -qE "(^|[[:space:],{\"'])(extends|profiles|label_file)[\"']?[[:space:]]*:" &&
        fail "$r: compose.yaml has extends, profiles or label_file: a contained room's file says by itself, and in full, what Compose starts"
    fi
    keyfiles=("$cf"); [[ -d $dir/seed ]] && keyfiles+=("$dir/seed")
    grep -rqE '\$\{?[A-Z0-9_]*(WIREGUARD_PRIVATE_KEY|WIREGUARD_ADDRESSES|TUNNEL_API_KEY)([^A-Z0-9_]|$)' "${keyfiles[@]}" 2>/dev/null &&
      fail "$r: names a tunnel's key (it belongs to the tunnel alone, and the tunnel is the server's)"
    room_services "$r" | grep -qx -- "$r" || fail "$r: no service is named like the room (up starts that one, and what it depends on)"
    for s in $(room_services "$r"); do
      in_list "$s" "${RESERVED[@]}" "${TUNNEL_LIST[@]}" && fail "$r: defines the service '$s'; tunnels and the hallway are the server's and are never written in a room"
    done
  fi
done

# across the rooms ----------------------------------------------------------------
dup=$(for r in "${ROOM_LIST[@]+"${ROOM_LIST[@]}"}"; do room_services "$r"; done | sort | uniq -d | tr '\n' ' ')
[[ -z $dup ]] || fail "service name(s) used by more than one room: $dup"
for t in "${TUNNEL_LIST[@]}"; do
  dup=$(for r in "${ROOM_LIST[@]+"${ROOM_LIST[@]}"}"; do [[ $(rj "$r" '.namespace') == "$t" ]] && rj "$r" '.ports[]?'; done | sort | uniq -d | tr '\n' ' ')
  [[ -z $dup ]] || fail "port(s) used twice inside the tunnel $t (its rooms share one loopback): $dup"
done
varfiles=()
for r in "${ROOM_LIST[@]+"${ROOM_LIST[@]}"}"; do
  [[ -f $ROOMS/$r/compose.yaml ]] && varfiles+=("$ROOMS/$r/compose.yaml")
  [[ -d $ROOMS/$r/seed ]] && while IFS= read -r f; do varfiles+=("$f"); done < <(find "$ROOMS/$r/seed" -type f ! -name README.md 2>/dev/null)
done
if ((${#varfiles[@]})); then
  for v in $(grep -ohE '\$\{[A-Z][A-Z0-9_]*' "${varfiles[@]}" 2>/dev/null | tr -d '${' | sort -u); do
    documented "$v" || fail "the variable $v is used but not documented in .env.example"
  done
fi

# the compose model: what Docker would be handed ----------------------------------
finish() {
  if ((FAILS)); then echo "contract: $FAILS problem(s)"; exit 1; fi
  echo "contract: clean (${#ROOM_LIST[@]} room(s) of $PROJECT, $KIND)"
  exit 0
}
((${#ROOM_LIST[@]})) || finish
if ! docker compose version >/dev/null 2>&1; then
  echo "contract: docker compose is missing: the files were read, the model was not checked ($FAILS problem(s) so far)" >&2
  exit 3
fi
# (an env_file must stay in the model, where it is refused, and must not be read: an older Compose cannot do that)
if ! docker compose config --help 2>/dev/null | grep -q -- '--no-env-resolution'; then
  echo "contract: docker compose is too old for this check (config --no-env-resolution): the files were read, the model was not checked ($FAILS problem(s) so far)" >&2
  exit 3
fi
T=$(mktemp -d) || die "no temporary folder"
trap 'rm -rf "$T"' EXIT
{
  echo "TZ=Etc/UTC"; echo "PUID=1000"; echo "PGID=1000"; echo "SERVER_HOST=server.example.org"
  [[ -f $EXAMPLE ]] && grep -E '^[A-Z][A-Z0-9_]*=' "$EXAMPLE" | while IFS= read -r line; do
    in_list "${line%%=*}" "${SHARED[@]}" && continue
    if [[ -n ${line#*=} ]]; then echo "$line"; else echo "${line%%=*}=standin"; fi
  done
} > "$T/env"
# The project's folder, against which a room's paths are read. In the layout "beside" it
# is a made-up empty folder: ./data and ./live need not exist to be compared. With
# --as-run it is the project's real folder, as it is for Docker.
if [[ -n $ASRUN ]]; then PROJDIR=$ASRUN; elif [[ $STATE == beside ]]; then PROJDIR=$T/project; mkdir "$PROJDIR"; else PROJDIR=$DEPLOY; fi
if [[ -n $BASE ]]; then
  [[ -f $BASE ]] || die "--base: no file $BASE"
  base=$(cd "$(dirname "$BASE")" && pwd)/$(basename "$BASE")
else
  base=$T/base.yaml
  {
    echo "name: $PROJECT"
    echo "networks:"
    echo "  default: {name: $PROJECT-plain, internal: true, enable_ipv6: false}"
    echo "  fenced: {name: fenced-standin, enable_ipv6: false}"
    ((${#TUNNEL_LIST[@]} == 0)) || echo "services:"         # a project without a tunnel: the rooms bring every service
    for t in "${TUNNEL_LIST[@]+"${TUNNEL_LIST[@]}"}"; do
      echo "  $t:"
      echo "    image: standin.example.org/tunnel:0"
      echo "    container_name: $PROJECT-$t"
      echo "    networks: {fenced: {}}"
      echo '    healthcheck: {test: ["CMD", "true"]}'
    done
  } > "$base"
fi
# What Compose says when it cannot read the files. For a contained project everything it quotes is left out: a
# quoted piece can be a line of a file that a room's file named, anywhere on the machine.
compose_err() {
  local t; t=$(grep -v '^time=' "$T/err" | tr '\n' ' ' | sed "s#$T#<project>#g; s#$CHECKOUT#<checkout>#g")
  [[ -z $ASRUN ]] || t=${t//"$ASRUN"/<project>}
  [[ $KIND != contained ]] || t=$(sed -E "s/\"[^\"]*\"/\"...\"/g; s/'[^']*'/'...'/g; s/\`[^\`]*\`/.../g" <<<"$t")
  printf '%s' "${t:0:400}"
}
# Every profile is switched on: a service that only a profile starts is a service all the same (up starts it when
# it is named). An env_file is not resolved: it stays in the model as a key, where it is refused, and is not read.
compose=(docker compose --profile '*' -p "$PROJECT" --project-directory "$PROJDIR")
# With --as-run the values are the real ones: Compose reads the project's own .env in its folder by itself, as it
# does when the server starts the rooms. Otherwise the made-up values stand in.
if [[ -n $ASRUN ]]; then cd "$ASRUN" || die "--as-run: $ASRUN cannot be entered"; else compose+=(--env-file "$T/env"); fi
compose+=(-f "$base")
CONFIG=(config --no-env-resolution --format json)
# What lies beneath the rooms, as Compose reads it alone. A made-up service stands beside it, so that the model
# keeps every network the base declares (Compose leaves out a network that no service uses).
printf 'services:\n  contract-probe:\n    image: standin.example.org/probe:0\n' > "$T/probe.yaml"
under=$("${compose[@]}" -f "$T/probe.yaml" "${CONFIG[@]}" 2>"$T/err") || { fail "what lies beneath the rooms cannot be read: $(compose_err)"; finish; }
printf '%s' "$under" > "$T/under.json"
# the services that are the server's: the stand-in's tunnels, or whatever a given base defines
mapfile -t BASE_SVCS < <(jq -r '.services // {} | keys[] | select(. != "contract-probe")' <<<"$under")
for r in "${ROOM_LIST[@]}"; do [[ -f $ROOMS/$r/compose.yaml ]] && compose+=(-f "$ROOMS/$r/compose.yaml"); done
json=$("${compose[@]}" "${CONFIG[@]}" 2>"$T/err") || { fail "docker compose cannot read the rooms' files: $(compose_err)"; finish; }

# What lies beneath the rooms is the server's: a room's file adds services and changes nothing else. The lines
# were read for that above; here the model itself is asked, because a file can spell a key in ways that no
# line-reader sees (a quoted key, a line break that is none to grep).
for svc in "${BASE_SVCS[@]+"${BASE_SVCS[@]}"}"; do
  [[ $(jq -cS --arg s "$svc" '.services[$s]' <<<"$json") == "$(jq -cS --arg s "$svc" '.services[$s]' <<<"$under")" ]] ||
    fail "$svc: a room's file changes this service; it is the server's, and no room writes or changes it, in whatever spelling"
done
jq -e --slurpfile u "$T/under.json" '($u[0]) as $b | (.name == $b.name) and ([keys[] | select(. != "name" and . != "networks" and . != "services")] | length == 0) and ((.networks // {}) | to_entries | all(.[]; $b.networks[.key] == .value))' <<<"$json" >/dev/null 2>&1 ||
  fail "the rooms' files change what lies beneath the rooms (the project's name, a network, a volume, a secret): a room's file holds services and nothing else"
for r in "${ROOM_LIST[@]}"; do
  for s in $(room_services "$r"); do
    jq -e --arg s "$s" '.services | has($s)' <<<"$json" >/dev/null 2>&1 || fail "$r: the service $s stands in compose.yaml and is not in what Compose would start"
  done
done

msvc=(); msrc=(); mro=()                      # service, source and read-only flag of every bind mount
total_mem=0
for svc in $(jq -r '.services | keys[]' <<<"$json"); do
  in_list "$svc" "${BASE_SVCS[@]+"${BASE_SVCS[@]}"}" && continue
  s=$(jq -c --arg s "$svc" '.services[$s]' <<<"$json")
  room=$(room_of_service "$svc" || true)
  [[ -n $room ]] || { fail "$svc: no room's compose.yaml defines it as a key two spaces under services:"; continue; }
  in_list "$svc" "${RESERVED[@]}" "${TUNNEL_LIST[@]}" && continue      # named above: it is the server's, not a room's
  # Docker gives every service's name to the hallway as a name to look up: it must never be a name of another project's
  [[ $KIND != contained ]] || has_prefix "$svc" || fail "$room: the service $svc: a contained project's services are named like its rooms, beginning with its prefix ($PREFIX)"
  q() { jq -e "$@" <<<"$s" >/dev/null 2>&1; }                   # q <jq args>: true when the filter holds for this service
  q --arg c "$PROJECT-$svc" '.container_name == $c' || fail "$room: $svc: container_name is not $PROJECT-$svc"
  image=$(jq -r '.image // ""' <<<"$s")
  tag=${image##*/}
  [[ $tag == *:* && $image != *:latest && $image != *:latest@* ]] || fail "$room: $svc: the image carries no exact tag ($image)"
  if [[ $KIND == contained && -n $IMAGES ]]; then
    name=${image%%@*}; name=${name%:*}
    in_list "$name" "${IMAGE_LIST[@]}" || fail "$room: $svc: the image $name is not one the list of projects names for this project (a new one is the operator's yes)"
  fi
  q '.ports // [] | length == 0' || fail "$room: $svc publishes ports"
  q '(.privileged // false) == false and (.pid // "") == "" and (.ipc // "") == "" and ((.network_mode // "") != "host")' || fail "$room: $svc: privileged, or a namespace of the machine (pid, ipc, host network)"
  q '[.security_opt // [] | .[] | select(. != "no-new-privileges:true")] | length == 0' || fail "$room: $svc: security_opt holds something other than no-new-privileges:true"
  q '.security_opt // [] | index("no-new-privileges:true") != null' || fail "$room: $svc: no-new-privileges:true is missing"
  free=$(rj "$room" '.unthrottled // ""')
  if [[ -n $free ]]; then
    q '(has("mem_limit") or has("memswap_limit") or has("pids_limit")) | not' || fail "$room: $svc: room.json says unthrottled, but compose.yaml sets a limit"
  else
    q 'has("mem_limit") and has("pids_limit")' || fail "$room: $svc: mem_limit or pids_limit is missing"
    bytes=$(jq -r '(.mem_limit // 0) | tostring' <<<"$s")
    [[ $bytes =~ ^[0-9]+$ ]] && total_mem=$((total_mem + bytes))
  fi
  extra=$(jq -r --argjson ok "$SERVICE_KEYS" '[to_entries[] | select(.value != null and .value != false and .value != "" and .value != [] and .value != {}) | .key] - $ok | join(", ")' <<<"$s")
  [[ -z $extra ]] || fail "$room: $svc sets $extra; a service sets only the keys the contract lists (SERVICE_KEYS in kit/tools/contract.sh), any other is the operator's to allow first"
  q '[.volumes // [] | .[] | select(.type != "bind")] | length == 0' || fail "$room: $svc: a volume that is no bind mount (state lies under ./data; scratch space is tmpfs:)"
  while IFS=$'\t' read -r src ro; do
    [[ -n $src ]] || continue
    src=${src%/}
    rel=${src#"$PROJDIR"/}
    if [[ $rel == "$src" ]]; then
      fail "$room: $svc mounts ${src/#"$CHECKOUT"/<checkout>}, which lies outside the project's folder"; continue
    fi
    msvc+=("$svc"); msrc+=("$rel"); mro+=("$ro")
    case $rel in
      data/*)
        if [[ $KIND == contained ]]; then
          own=${rel#data/}; own=${own%%/*}
          [[ $own == "$room" || $own == "$room".* ]] || fail "$room: $svc mounts ./$rel; a contained room mounts only its own folders (./data/$room and ./data/$room.<what>)"
          # the folder itself, nothing below it: what an earlier version of the room wrote into the folder is
          # still there, and a link among it would become a mount of any folder of the server
          [[ $rel == "data/$own" ]] || fail "$room: $svc mounts ./$rel; a contained room mounts its folders themselves (./data/$room, ./data/$room.<what>), never a folder inside one"
        else
          first=${rel#data/}; first=${first%%/*}
          in_list "$first" caddy ops "${TUNNEL_LIST[@]}" && fail "$room: $svc mounts ./$rel, which is the server's or a tunnel's own state"
        fi ;;
      live|live/*)
        if [[ $STATE == beside ]]; then [[ $ro == true ]] || fail "$room: $svc mounts ./$rel read-write; the checkout is mounted read-only"
        else fail "$room: $svc mounts ./$rel, which is outside ./data and ./rooms/$room"; fi ;;
      rooms/"$room"|rooms/"$room"/*)
        if [[ $STATE == inside ]]; then [[ $ro == true ]] || fail "$room: $svc mounts ./$rel read-write; the checkout is mounted read-only"
        else fail "$room: $svc mounts ./$rel; in this layout the checkout is ./live"; fi ;;
      *) fail "$room: $svc mounts ./$rel, which is neither state (./data) nor the room's own files" ;;
    esac
  done < <(jq -r '.volumes // [] | .[] | select(.type == "bind") | "\(.source)\t\(.read_only // false)"' <<<"$s")

  ns=$(rj "$room" '.namespace // ""')
  nm=$(jq -r '.network_mode // ""' <<<"$s")
  oneshot=0; q '.restart == "no"' && oneshot=1
  case $nm in
    service:*)
      t=${nm#service:}
      in_list "$t" "${TUNNEL_LIST[@]}" || fail "$room: $svc: network_mode $nm names no tunnel of this project"
      q '(.networks // null) == null and (.hostname // "") == ""' || fail "$room: $svc: a service inside a tunnel names a network or a hostname"
      q --arg t "$t" '.depends_on[$t].restart == true and .depends_on[$t].condition == "service_healthy"' || fail "$room: $svc: depends_on $t needs condition: service_healthy and restart: true"
      if ((oneshot == 0)) && ! q '.healthcheck.test | tostring | test("127\\.0\\.0\\.1:9999")'; then
        grep -qiE 'neither .?curl.? nor .?wget' "$ROOMS/$room/compose.yaml" 2>/dev/null ||
          fail "$room: $svc: the healthcheck does not ask the tunnel's probe (127.0.0.1:9999) first"
      fi ;;
    '')
      q '(.networks // {"default": null}) == {"default": null} and (.hostname // "") == ""' || fail "$room: $svc names a network, an alias, an address or a hostname" ;;
    *) fail "$room: $svc: network_mode $nm" ;;
  esac
  # every service of a room lives where room.json says the room lives; only a one-shot
  # service may stay plain inside a tunnelled room (a build that fetches nothing)
  if [[ $ns == plain ]]; then want=''; else want=service:$ns; fi
  if [[ $nm != "$want" ]] && ! { [[ -z $nm ]] && ((oneshot)); }; then
    fail "$room: $svc: network_mode '${nm:-none}' differs from the room's namespace in room.json ('${want:-none}')"
  fi
  q '.cap_drop // [] | index("ALL") != null' || fail "$room: $svc: cap_drop [ALL] is missing"
  q --argjson ok "$ROOM_CAPS" '(.cap_add // []) - $ok | length == 0' || fail "$room: $svc: cap_add names a capability a room may not add back"
  q '(.devices // [] | length) == 0 and (.sysctls // {} | length) == 0' || fail "$room: $svc: devices or sysctls"
  q '(.environment // {} | has("PUID") and has("PGID")) or ((.user // "") != "")' || fail "$room: $svc: neither PUID and PGID nor user:"
  q '(.user // "") | test("^(0|root)(:|$)") | not' || fail "$room: $svc: user: names root"
  q '.environment // {} | has("DOCKER_MODS") or has("INSTALL_PACKAGES") | not' || fail "$room: $svc: DOCKER_MODS or INSTALL_PACKAGES"
  if [[ $svc == "$room" && -z $free ]]; then
    ram=$(rj "$room" '.ram_mb // 0'); pids=$(rj "$room" '.pids // 512')
    q --argjson mb "$ram" '((.mem_limit // 0) | tostring | ascii_downcase) as $m | ($m == ($mb * 1048576 | tostring)) or ($m == "\($mb)m") or ($m == "\($mb)mb")' || fail "$room: $svc: mem_limit differs from room.json ram_mb ($ram)"
    q --argjson p "$pids" '.pids_limit == $p' || fail "$room: $svc: pids_limit differs from room.json pids ($pids)"
  fi
  if [[ $svc == "$room"-test ]]; then
    ((oneshot)) || fail "$room: $svc: a test service has restart: \"no\""
    jq -e --arg t "$svc" '[.services[] | (.depends_on // {}) | has($t)] | any' <<<"$json" >/dev/null 2>&1 && fail "$room: $svc: nothing depends on a test service (the server runs it for test)"
  fi
done

# With the real values at hand: no room's service is handed its tunnel's key or control key, however the file
# spells the name. (The value travels to jq in its environment, never on its command line.)
if [[ -n $ASRUN && -f $ASRUN/.env && ! -L $ASRUN/.env ]]; then
  for t in "${TUNNEL_LIST[@]+"${TUNNEL_LIST[@]}"}"; do
    for var in $(tunnel_vars "$t" | grep -E '_(WIREGUARD_PRIVATE_KEY|API_KEY)$'); do
      val=$(grep -E "^$var=" "$ASRUN/.env" | tail -n 1 | cut -d= -f2- || true)
      ((${#val} >= 8)) || continue
      SECRET=$val jq -e --slurpfile u "$T/under.json" '[.services | to_entries[] | select(.key as $k | ($u[0].services | has($k)) | not) | .value | .. | strings | select(contains(env.SECRET))] | length == 0' <<<"$json" >/dev/null 2>&1 ||
        fail "a room's service is handed the value of $var: a tunnel's key is for the tunnel alone"
    done
  done
fi

# No mount's source lies inside a folder a container can write: that container could swap
# the inner folder for a link, and Docker would mount whatever the link names. Only a
# sealed folder (root's on the server) may hold another mount's source, all the way down.
declare -A nested=()
for ((i = 0; i < ${#msrc[@]}; i++)); do
  [[ ${mro[i]} == true ]] && continue
  outer=${msrc[i]}
  for ((j = 0; j < ${#msrc[@]}; j++)); do
    inner=${msrc[j]}
    [[ $inner == "$outer"/* ]] || continue
    d=${inner%/*}
    while :; do
      if ! in_list "$d" "${SEALED_LIST[@]+"${SEALED_LIST[@]}"}"; then
        [[ -n ${nested["$inner in $d"]:-} ]] || fail "${msvc[j]} mounts ./$inner, which lies inside ./$d, a folder ${msvc[i]} can write: mount it from beside (./data/<room>.<what>)"
        nested["$inner in $d"]=1
        break
      fi
      [[ $d == "$outer" ]] && break
      d=${d%/*}
    done
  done
done
if [[ -n $MEMORY ]] && (( total_mem > MEMORY * 1048576 )); then
  fail "the rooms' memory limits add up to $((total_mem / 1048576)) MB, more than the project's budget of $MEMORY MB"
fi
finish
