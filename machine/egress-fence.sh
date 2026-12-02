#!/usr/bin/env bash
# machine/egress-fence.sh — the egress fence, the third layer under the tunnels'
# own kill switch and their post-rule.
#
# Writes the DOCKER-USER chain so that a packet leaving any container may go
# only (a) into a Docker bridge (container to container, and replies) or
# (b) as WireGuard UDP from the reserved tunnel-exit block to the internet.
# Everything else leaving a container for any other interface (the public
# interface, tailscale0, anything future) is logged and rejected, so a room
# that forgot its tunnel fails fast instead of leaking.
#
# It runs as server-fence.service (Before=docker.service; ExecStart and
# ExecReload are both this script). Idempotent and order-safe: it creates the
# chain when it is absent (dockerd creates it only when missing and never
# flushes it) and replaces its rules 1 to 5 plus Docker's own trailing
# `-j RETURN`; then it makes `-j DOCKER-USER` the first and only DOCKER-USER
# jump of FORWARD (order_jump below). After a WIREGUARD_ENDPOINT_PORT change
# run `sudo systemctl reload server-fence`, never `restart` (Requires=
# propagation would restart Docker too).
#
# Every change is one step for the kernel (`iptables-restore --noflush`, which
# touches nothing but what its lines name): the chain is never empty while its
# rules are replaced, the jump is never missing while it is moved, and when a
# step cannot be taken nothing is changed at all. The rule list exists once
# (rules4, rules6): what --print shows is what is loaded.
#
#   --print   print the rule list in `iptables -S DOCKER-USER` form; doctor,
#             the daily audit and `test core` item 14 diff it against the
#             live chain (this mode needs no root).
#   --order   only the jump: wait up to 60 s for tailscaled's ts-forward jump,
#             then put `-j DOCKER-USER` back as FORWARD's first rule, without
#             touching the chain's rules. tailscaled inserts ts-forward (accept
#             everything out tailscale0) at position 1 every time it starts,
#             ahead of the fence; server-fence-order.service runs this mode
#             after every tailscaled start.
#
# The only value read from the server's own .env (beside the checkout, in
# ~/server) is WIREGUARD_ENDPOINT_PORT (default 51820), taken by pattern; the
# file is never sourced.
set -Eeuo pipefail
trap 'echo "egress-fence: FAIL at line $LINENO" >&2' ERR

REPO=$(cd "$(dirname "$(readlink -f "${BASH_SOURCE[0]}")")/.." && pwd)
ENV_FILE="$(dirname "$REPO")/.env"   # the server's state lies beside its checkout
EXITS=172.29.1.8/29        # reserved block of tunnel exits: every project's tunnels sit here (the list of projects gives each its address)
BRIDGE=br-server         # the fenced bridge (Docker network `server`)
WG_PORT=51820
if [[ -r "$ENV_FILE" ]]; then
  port=$(grep -E '^WIREGUARD_ENDPOINT_PORT=[0-9]{1,5}$' "$ENV_FILE" | tail -n 1 | cut -d= -f2 || true)
  [[ -n "${port:-}" ]] && WG_PORT=$port
fi
PUB=""
need_pub() {   # the public interface, needed by the rule list only (--order needs none)
  # the word after `dev` of the default route, wherever it stands in the line
  PUB=$(ip -4 route show default | awk '{for (i = 1; i < NF; i++) if ($i == "dev") {print $(i + 1); exit}}')
  [[ -n "$PUB" ]] || { echo "egress-fence: no default route, cannot name the public interface" >&2; exit 1; }
  [[ $PUB =~ ^[A-Za-z0-9._@-]{1,15}$ ]] || { echo "egress-fence: the default route names no usable interface" >&2; exit 1; }
  # rules 3 and 4 let every packet into a Docker bridge pass: a public interface
  # that carries a bridge's name would open the whole fence
  if [[ $PUB == br-* || $PUB == docker0 ]]; then
    echo "egress-fence: the public interface is named like a Docker bridge ($PUB); the fence cannot tell them apart" >&2; exit 1
  fi
}

# The rule list, once, in `iptables -S DOCKER-USER` form:
#   1. a tunnel namespace never opens a connection to the bridge
#   2. the only traffic a tunnel exit may send to the internet: WireGuard
#   3. container-to-container and replies into any bridge continue to Docker's chains
#   4. and 5. everything else is logged (rate-limited) and rejected
#   last: Docker's own trailing rule, so dockerd never appends a second one
rules4() {
  need_pub
  cat <<EOF
-N DOCKER-USER
-A DOCKER-USER -s $EXITS -o $BRIDGE -m conntrack --ctstate NEW -j DROP
-A DOCKER-USER -s $EXITS -o $PUB -p udp -m udp --dport $WG_PORT -j RETURN
-A DOCKER-USER -o br-+ -j RETURN
-A DOCKER-USER -o docker0 -j RETURN
-A DOCKER-USER -m limit --limit 6/min -j LOG --log-prefix "server-fence: "
-A DOCKER-USER -j REJECT --reject-with icmp-admin-prohibited
-A DOCKER-USER -j RETURN
EOF
}
rules6() {   # Docker IPv6 is off (machine/daemon.json); this chain is belt and braces
  cat <<'EOF'
-N DOCKER-USER
-A DOCKER-USER -j REJECT --reject-with icmp6-port-unreachable
-A DOCKER-USER -j RETURN
EOF
}

# load <iptables|ip6tables> <rule list>: the chain holds exactly that list
# afterwards. `:DOCKER-USER -` makes the chain when it is absent and empties
# it when it is there; the rules follow in the same step.
load() {
  local cmd=$1 list=$2
  [[ $list == '-N DOCKER-USER'$'\n'* ]] || { echo "egress-fence: the rule list does not begin with its chain" >&2; return 1; }
  printf '%s\n' '*filter' ":DOCKER-USER - [0:0]" "${list#*$'\n'}" COMMIT | "$cmd-restore" --noflush
}

has_jump() { "$1" -S FORWARD 2>/dev/null | grep -xF -- "-A FORWARD -j $2" >/dev/null; }   # has_jump <iptables|ip6tables> <chain>

# order_jump <iptables|ip6tables>: `-j DOCKER-USER` is FORWARD's first rule and
# its only DOCKER-USER jump. tailscaled puts its ts-forward jump at position 1
# when it starts, so the fence's jump must be put back.
# One step: every jump that is there is taken out and one is put in at
# position 1. No rule is named by its number (a number moves when dockerd or
# tailscaled add a rule in the same instant). When FORWARD changed between the
# look and the step, the step fails as a whole and is tried again. Nothing to
# do while the chain does not exist (at boot the fence unit makes it before
# dockerd adds its own jump).
order_jump() {
  local cmd=$1 forward copies i batch
  "$cmd" -S DOCKER-USER >/dev/null 2>&1 || return 0
  for _ in 1 2 3; do
    forward=$("$cmd" -S FORWARD)
    copies=$(grep -cxF -- '-A FORWARD -j DOCKER-USER' <<<"$forward" || true)
    if [[ $(sed -n 2p <<<"$forward") == '-A FORWARD -j DOCKER-USER' && $copies == 1 ]]; then return 0; fi
    batch='*filter'$'\n'
    for ((i = 0; i < copies; i++)); do batch+='-D FORWARD -j DOCKER-USER'$'\n'; done
    batch+='-I FORWARD 1 -j DOCKER-USER'$'\n''COMMIT'
    if "$cmd-restore" --noflush <<<"$batch" 2>/dev/null; then
      echo "egress-fence: $cmd FORWARD jumps to DOCKER-USER first"
      return 0
    fi
    sleep 1
  done
  echo "egress-fence: $cmd FORWARD could not be ordered (it kept changing); DOCKER-USER is not its first rule" >&2
  return 1
}

order6() {   # Docker IPv6 is off (machine/daemon.json): order a jump dockerd made, add none
  if has_jump ip6tables DOCKER-USER; then order_jump ip6tables; fi
}

wait_ts() {  # wait_ts <iptables|ip6tables> <seconds>: tailscaled adds ts-forward a moment after its start
  local cmd=$1 i
  for ((i = 0; i < $2; i++)); do
    if has_jump "$cmd" ts-forward; then return 0; fi
    sleep 1
  done
  echo "egress-fence: no $cmd ts-forward jump after $2 s; ordering anyway" >&2
}

case "${1:-}" in
  --print) rules4 ;;
  "")
    [[ $EUID -eq 0 ]] || { echo "egress-fence: run as root (or use --print)" >&2; exit 1; }
    list4=$(rules4)
    load iptables "$list4"
    load ip6tables "$(rules6)"
    order_jump iptables
    order6
    ;;
  --order)
    [[ $EUID -eq 0 ]] || { echo "egress-fence: run as root (or use --print)" >&2; exit 1; }
    wait_ts iptables 60
    order_jump iptables
    # tailscaled writes its IPv6 rules right after the IPv4 ones: a short second wait
    if has_jump ip6tables DOCKER-USER; then wait_ts ip6tables 10; order_jump ip6tables; fi
    ;;
  *) echo "usage: $0 [--print|--order]" >&2; exit 2 ;;
esac
