#!/usr/bin/env bash
# machine/bootstrap.sh — turns a fresh Debian 13 (trixie) machine into the
# server (README.md). Idempotent: every stage may run twice.
# Nothing in this file is secret; it reads the server's notes/inputs.env
# itself and never prints a value from it. It is for a new machine only: a
# living server is never bootstrapped again.
#
#   --stage root         as root over the public address, piped through SSH
#                        before the repository exists on the server:
#                          ssh root@<server> 'bash -s -- --stage root' < machine/bootstrap.sh
#                        key-only sshd, the server's one account with sudo,
#                        the base packages, and the server's own bare
#                        repository ~/server/repo.git. After it: push this
#                        repository there, clone it to ~/server/live, and
#                        copy the server's inputs to ~/server/notes/inputs.env.
#   --stage host         sudo ~/server/live/machine/bootstrap.sh --stage host
#                        hostname, time, packages, journald, encrypted swap,
#                        unattended-upgrades, Docker CE, /etc/server,
#                        the egress fence, the server's data/ mount, the
#                        units, the command on the path, and Tailscale last
#                        (a refused key leaves the rest done). Unattended;
#                        run with `timeout 1800`. Exits 1 after any FAIL
#                        line and repeats them at the end. After it:
#                        `server secrets init`, then for every project of
#                        the list `server admit <project>`, a push to its
#                        repository, `server <project> pull`, its
#                        `secrets init`; then `server boot`, and the units
#                        are enabled (server.service and the four timers).
set -Eeuo pipefail
umask 022
STAGE=${2:-}
trap 'echo "bootstrap: FAIL at line $LINENO (stage ${STAGE:-?})" >&2' ERR

ACCOUNT=server                      # the server's one account
HOME_DIR='' SRV='' REPO='' INPUTS=''  # set by paths() once the account exists
ETC=/etc/server                     # its presence tells the server's command that this machine is the server
export DEBIAN_FRONTEND=noninteractive
APT_OPTS=(-y -q -o Dpkg::Options::=--force-confdef -o Dpkg::Options::=--force-confold)

# Pinned apt key fingerprints.
DOCKER_KEY_FPR=9DC858229FC7DD38854AE2D88D81803C0EBFCD88
TAILSCALE_KEY_FPR=2596A99EAAB33821893C0A79458CA832957F5868

die() { echo "bootstrap: $*" >&2; exit 1; }
# paths: the account's home as the machine knows it (useradd's default), and what lies in it
paths() {
  HOME_DIR=$(getent passwd "$ACCOUNT" | cut -d: -f6 || true)
  [[ -n $HOME_DIR ]] || die "the account $ACCOUNT is not there (the root stage makes it)"
  SRV=$HOME_DIR/server                # the server's own folder: its repository, its checkout, its state
  REPO=$SRV/live                      # the checkout that runs
  INPUTS=$SRV/notes/inputs.env
}
# fail <text>: print a FAIL line, remember it, carry on; the host stage repeats
# them at its end and exits 1
HOST_FAILS=()
fail() { echo "FAIL $*"; HOST_FAILS+=("FAIL $*"); }
# apt_quiet <apt-get args>: apt's output names the mirror hosts (which can
# identify the hosting provider), so it goes to a root-only log on the server,
# never onto the terminal; the summary lines after the calls stay the only output.
APT_LOG=/var/log/server-bootstrap-apt.log
apt_quiet() {
  [[ -e $APT_LOG ]] || install -m 600 -o root -g root /dev/null "$APT_LOG"
  apt-get "$@" >>"$APT_LOG" 2>&1 || die "apt-get $* failed; details in $APT_LOG (root-only)"
}
need_root() { [[ $EUID -eq 0 ]] || die "run as root (sudo)"; }
need_trixie() {
  local codename
  # shellcheck disable=SC1091
  codename=$(. /etc/os-release && echo "${VERSION_CODENAME:-}")
  [[ $codename == trixie ]] || die "not Debian 13 (trixie): reinstall first"
}
# input VAR: the value of VAR in notes/inputs.env (last line wins; callers
# never print it). Empty when the line is missing.
input() { grep -E "^$1=" "$INPUTS" 2>/dev/null | tail -n 1 | cut -d= -f2- || true; }
need_inputs() {
  [[ -s $INPUTS ]] || die "$INPUTS is missing or empty"
  local bad
  bad=$(grep -nvE '^(#.*|[[:space:]]*|[A-Z][A-Z0-9_]*=[A-Za-z0-9._:@+/=,-]*)$' "$INPUTS" | cut -d: -f1 | tr '\n' ' ' || true)
  [[ -z $bad ]] || die "notes/inputs.env: a value outside the character set A-Z a-z 0-9 . _ : @ + / = , - on line(s) $bad"
}
# keyring_ok <file> <fingerprint>: <file> holds exactly one primary key, with
# that fingerprint (an appended extra key would otherwise be trusted by apt)
keyring_ok() {
  local out
  out=$(gpg --show-keys --with-colons "$1" 2>/dev/null) || return 1
  [[ $(grep -c '^pub:' <<<"$out" || true) -eq 1 ]] || return 1
  [[ $(awk -F: '/^fpr:/ {print $10; exit}' <<<"$out") == "$2" ]]
}
# install_if_changed <src> <dst> [mode]: copy a file only when it differs
install_if_changed() {
  local src=$1 dst=$2 mode=${3:-644}
  if [[ ! -e $dst ]] || ! cmp -s "$src" "$dst"; then install -m "$mode" -o root -g root "$src" "$dst"; echo "installed $dst"; fi
}

# ---------------------------------------------------------------------------
# --stage root
# ---------------------------------------------------------------------------
stage_root() {
  need_root; need_trixie
  # key-only sshd; the same lines as machine/sshd/00-server.conf (the host
  # stage checks that both copies agree). Written only when absent, so a later
  # `PermitRootLogin no` from machine/firewall.sh survives a re-run.
  local drop_in=/etc/ssh/sshd_config.d/00-server.conf
  [[ -s /root/.ssh/authorized_keys ]] || die "/root/.ssh/authorized_keys is empty: import the key first, or key-only sshd would lock you out"
  if [[ ! -e $drop_in ]]; then
    install -d -m 755 /etc/ssh/sshd_config.d
    cat > "$drop_in" <<'EOF'
PermitRootLogin prohibit-password
PasswordAuthentication no
KbdInteractiveAuthentication no
PubkeyAuthentication yes
MaxAuthTries 3
X11Forwarding no
EOF
  fi
  grep -qE '^Include /etc/ssh/sshd_config.d/\*\.conf' /etc/ssh/sshd_config || die "sshd_config has no Include of sshd_config.d"
  sshd -t
  systemctl reload ssh
  echo "sshd: key-only drop-in in place"

  apt_quiet update -q
  apt_quiet "${APT_OPTS[@]}" full-upgrade
  apt_quiet "${APT_OPTS[@]}" install sudo git curl ca-certificates
  echo "packages: upgraded; sudo git curl ca-certificates installed"

  # the account (after apt: the sudo package ships visudo and /etc/sudoers.d): uid 1000 (PUID), root's authorized key, passwordless sudo
  if ! id -u "$ACCOUNT" >/dev/null 2>&1; then
    getent passwd 1000 >/dev/null && die "uid 1000 is taken by another account; $ACCOUNT must be uid 1000"
    useradd --uid 1000 --user-group --create-home --shell /bin/bash "$ACCOUNT"
  fi
  paths
  install -d -m 700 -o "$ACCOUNT" -g "$ACCOUNT" "$HOME_DIR/.ssh"
  install -m 600 -o "$ACCOUNT" -g "$ACCOUNT" /root/.ssh/authorized_keys "$HOME_DIR/.ssh/authorized_keys"
  echo "$ACCOUNT ALL=(ALL) NOPASSWD:ALL" > /etc/sudoers.d/.server.tmp
  visudo -cf /etc/sudoers.d/.server.tmp >/dev/null
  install -m 440 -o root -g root /etc/sudoers.d/.server.tmp /etc/sudoers.d/server
  rm -f /etc/sudoers.d/.server.tmp
  echo "account: $ACCOUNT uid $(id -u "$ACCOUNT"), sudo without password"

  install -d -m 755 -o "$ACCOUNT" -g "$ACCOUNT" "$SRV"
  install -d -m 700 -o "$ACCOUNT" -g "$ACCOUNT" "$SRV/notes"
  [[ -d $SRV/repo.git ]] || runuser -u "$ACCOUNT" -- git init -q --bare "$SRV/repo.git"
  echo "the server's own bare repository: ~/server/repo.git (push there, then clone it to ~/server/live)"
  echo "root stage done"
}

# ---------------------------------------------------------------------------
# --stage host
# ---------------------------------------------------------------------------
stage_host() {
  need_root; need_trixie; paths; need_inputs
  [[ -d $REPO/.git ]] || die "$REPO is not the checkout (push the server's own repository to ~/server/repo.git and clone it there first)"
  local server_host tz short
  server_host=$(input SERVER_HOST); tz=$(input TZ)
  [[ -n $server_host ]] || die "SERVER_HOST is empty in the server's notes/inputs.env"
  [[ -n $tz && -e /usr/share/zoneinfo/$tz ]] || die "TZ is empty or unknown in notes/inputs.env"
  short=${server_host%%.*}

  # hostname (a cloud image resets it at boot: preserve_hostname), time
  hostnamectl set-hostname "$short"
  if grep -qE '^127\.0\.1\.1[[:space:]]' /etc/hosts; then
    sed -i -E "s/^127\.0\.1\.1[[:space:]].*/127.0.1.1 $short/" /etc/hosts
  else
    echo "127.0.1.1 $short" >> /etc/hosts
  fi
  if [[ -d /etc/cloud ]]; then
    install -d -m 755 /etc/cloud/cloud.cfg.d
    printf 'preserve_hostname: true\nmanage_etc_hosts: false\n' > /etc/cloud/cloud.cfg.d/99-server.cfg
  fi
  if [[ $(hostname) == "$short" ]]; then echo hostname-ok; else fail hostname; fi
  timedatectl set-timezone "$tz"
  apt_quiet update -q
  if dpkg -s chrony >/dev/null 2>&1; then apt_quiet "${APT_OPTS[@]}" purge chrony; fi
  apt_quiet "${APT_OPTS[@]}" install systemd-timesyncd
  systemctl enable --now systemd-timesyncd >/dev/null 2>&1
  apt_quiet "${APT_OPTS[@]}" install jq curl ufw unattended-upgrades gettext-base \
    cryptsetup systemd-cryptsetup iptables gnupg
  echo "packages installed"

  # the sshd drop-in of the root stage must match the committed copy (apart
  # from PermitRootLogin, which machine/firewall.sh sets to no)
  if ! diff -q <(grep -v '^#' "$REPO/machine/sshd/00-server.conf" | grep -v '^PermitRootLogin') \
               <(grep -v '^#' /etc/ssh/sshd_config.d/00-server.conf | grep -v '^PermitRootLogin') >/dev/null; then
    echo "WARN sshd drop-in differs from machine/sshd/00-server.conf"
  fi

  # journald (and no rsyslog)
  if dpkg -s rsyslog >/dev/null 2>&1; then apt_quiet "${APT_OPTS[@]}" purge rsyslog; fi
  install -d -m 755 /etc/systemd/journald.conf.d
  if [[ ! -e /etc/systemd/journald.conf.d/server.conf ]] || ! cmp -s "$REPO/machine/journald/server.conf" /etc/systemd/journald.conf.d/server.conf; then
    install -m 644 "$REPO/machine/journald/server.conf" /etc/systemd/journald.conf.d/server.conf
    systemctl restart systemd-journald
  fi
  echo "journald: $(journalctl --disk-usage | tr -d '\n')"

  # encrypted swap (random key at every boot; the kernel shows it as /dev/dm-N)
  if [[ ! -e /swapfile ]]; then fallocate -l 4G /swapfile; fi
  chmod 600 /swapfile
  grep -q '^cryptswap ' /etc/crypttab 2>/dev/null || echo 'cryptswap /swapfile /dev/urandom swap,cipher=aes-xts-plain64,size=512' >> /etc/crypttab
  grep -q '^/dev/mapper/cryptswap ' /etc/fstab || echo '/dev/mapper/cryptswap none swap sw 0 0' >> /etc/fstab
  echo 'vm.swappiness=10' > /etc/sysctl.d/99-server.conf
  sysctl -q -p /etc/sysctl.d/99-server.conf
  systemctl daemon-reload
  if ! grep -q "^$(readlink -f /dev/mapper/cryptswap 2>/dev/null || echo /dev/mapper/cryptswap) " /proc/swaps; then
    systemctl start systemd-cryptsetup@cryptswap.service
    swapon /dev/mapper/cryptswap 2>/dev/null || true      # "device busy" = the .swap unit already did it
  fi
  if grep -q "^$(readlink -f /dev/mapper/cryptswap) " /proc/swaps; then echo "swap: encrypted 4G active"; else fail "swap not active"; fi

  # unattended-upgrades
  install_if_changed "$REPO/machine/apt/52server" /etc/apt/apt.conf.d/52server
  echo "unattended-upgrades: drop-in in place"

  # Docker CE from Docker's repository, daemon.json before the package
  install -d -m 755 /etc/apt/keyrings
  if [[ ! -s /etc/apt/keyrings/docker.asc ]]; then
    curl -fsSL https://download.docker.com/linux/debian/gpg -o /etc/apt/keyrings/docker.asc
  fi
  keyring_ok /etc/apt/keyrings/docker.asc "$DOCKER_KEY_FPR" || { rm -f /etc/apt/keyrings/docker.asc; die "Docker apt key fingerprint mismatch; key deleted"; }
  chmod 644 /etc/apt/keyrings/docker.asc
  cat > /etc/apt/sources.list.d/docker.sources <<'EOF'
Types: deb
URIs: https://download.docker.com/linux/debian
Suites: trixie
Components: stable
Signed-By: /etc/apt/keyrings/docker.asc
EOF
  install -d -m 755 /etc/docker
  local daemon_changed=0
  cmp -s "$REPO/machine/daemon.json" /etc/docker/daemon.json 2>/dev/null || daemon_changed=1
  install_if_changed "$REPO/machine/daemon.json" /etc/docker/daemon.json
  if ! dpkg -s docker-ce >/dev/null 2>&1; then
    apt_quiet update -q
    apt_quiet "${APT_OPTS[@]}" install docker-ce docker-ce-cli containerd.io docker-buildx-plugin docker-compose-plugin
  elif ((daemon_changed)); then
    systemctl restart docker          # a changed daemon.json on a re-run (live-restore keeps containers up)
    echo "docker: restarted for the new daemon.json"
  fi
  systemctl enable --now docker >/dev/null 2>&1
  usermod -aG docker "$ACCOUNT"
  echo "docker: $(docker info --format '{{.LoggingDriver}} live-restore={{.LiveRestoreEnabled}}' 2>/dev/null) compose=$(docker compose version --short 2>/dev/null)"

  # /etc/server: its presence tells the server's command that it runs on the server; and the command
  # itself on the path, as a link to the checkout
  install -d -m 700 -o "$ACCOUNT" -g "$ACCOUNT" "$ETC"
  ln -sfn "$REPO/bin/server" /usr/local/bin/server

  # the server's own data/ (the hallway's state) bound onto itself nosuid,nodev, before the units, so that
  # nothing ever starts on an unbound data/. Each project's data/ gets the same with `server admit <project>`.
  install -d -m 755 -o "$ACCOUNT" -g "$ACCOUNT" "$SRV/data"
  local fstab_line="$SRV/data $SRV/data none bind,nosuid,nodev 0 0"
  grep -qxF "$fstab_line" /etc/fstab || echo "$fstab_line" >> /etc/fstab
  systemctl daemon-reload
  if ! findmnt -no OPTIONS "$SRV/data" 2>/dev/null | grep -q nosuid; then mount "$SRV/data"; fi
  echo "data/: mounted $(findmnt -no OPTIONS "$SRV/data" | tr -d '\n')"

  # units: the fence (enabled now, Before=docker.service) and its order unit
  # (enabled after the Tailscale block below), the rest installed but not enabled.
  # Their paths are written with @SRV@, the server's own folder, filled in here.
  local u changed=0 unit_tmp dst
  unit_tmp=$(mktemp)
  for u in "$REPO"/machine/systemd/*.service "$REPO"/machine/systemd/*.timer; do
    dst=/etc/systemd/system/$(basename "$u")
    sed "s|@SRV@|$SRV|g" "$u" > "$unit_tmp"
    if [[ ! -e $dst ]] || ! cmp -s "$unit_tmp" "$dst"; then
      install -m 644 -o root -g root "$unit_tmp" "$dst"; changed=1
    fi
  done
  rm -f "$unit_tmp"
  [[ $changed -eq 0 ]] || systemctl daemon-reload
  systemctl enable server-fence.service >/dev/null 2>&1
  # never `restart`: docker.service requires the fence, so an explicit restart
  # would restart Docker too. `start` runs the oneshot
  # when it is inactive or failed, `reload` re-applies the rules when it is.
  if systemctl is-active --quiet server-fence.service; then systemctl reload server-fence.service; else systemctl start server-fence.service; fi
  if diff -q <(iptables -S DOCKER-USER) <("$REPO/machine/egress-fence.sh" --print) >/dev/null; then echo "fence: DOCKER-USER matches --print"; else fail "fence differs from --print"; fi
  # the jump must be FORWARD's first rule: a rule before it (tailscaled's
  # ts-forward accepts everything out tailscale0) would bypass the fence;
  # the script's own order step and server-fence-order.service keep it
  # there, and the check runs at the end of the Tailscale block below
  # traffic between two containers on one bridge (br-server) passes FORWARD,
  # and so fence rule 1, only with br_netfilter and bridge-nf-call-iptables=1
  #; both persist: the module at boot, the sysctl after it
  echo br_netfilter > /etc/modules-load.d/server.conf
  modprobe br_netfilter
  echo 'net.bridge.bridge-nf-call-iptables=1' > /etc/sysctl.d/99-server-bridge.conf
  sysctl -q -p /etc/sysctl.d/99-server-bridge.conf
  if [[ $(cat /proc/sys/net/bridge/bridge-nf-call-iptables 2>/dev/null) == 1 ]]; then echo "fence: bridged traffic passes iptables"; else fail "bridge-nf-call-iptables is not 1"; fi

  # Tailscale, last: a refused key leaves everything above done
  install -d -m 755 /usr/share/keyrings
  if [[ ! -s /usr/share/keyrings/tailscale-archive-keyring.gpg ]]; then
    curl -fsSL https://pkgs.tailscale.com/stable/debian/trixie.noarmor.gpg -o /usr/share/keyrings/tailscale-archive-keyring.gpg
  fi
  keyring_ok /usr/share/keyrings/tailscale-archive-keyring.gpg "$TAILSCALE_KEY_FPR" || { rm -f /usr/share/keyrings/tailscale-archive-keyring.gpg; die "Tailscale apt key fingerprint mismatch; key deleted"; }
  echo 'deb [signed-by=/usr/share/keyrings/tailscale-archive-keyring.gpg] https://pkgs.tailscale.com/stable/debian trixie main' > /etc/apt/sources.list.d/tailscale.list
  if ! dpkg -s tailscale >/dev/null 2>&1; then
    apt_quiet update -q
    apt_quiet "${APT_OPTS[@]}" install tailscale
  fi
  touch /etc/default/tailscaled
  if ! grep -q '^TS_NO_LOGS_NO_SUPPORT=true$' /etc/default/tailscaled; then
    echo 'TS_NO_LOGS_NO_SUPPORT=true' >> /etc/default/tailscaled
    systemctl restart tailscaled
  fi
  systemctl enable --now tailscaled >/dev/null 2>&1
  sleep 2
  local state
  state=$(tailscale status --peers=false --json 2>/dev/null | jq -r '.BackendState // empty' || true)
  if [[ $state != Running ]]; then
    local key keyfile=/run/server-authkey
    key=$(input TS_AUTH_KEY)
    [[ -n $key ]] || die "TS_AUTH_KEY is empty in the server's notes/inputs.env (a plain, pre-approved, tagged key)"
    trap 'rm -f /run/server-authkey' EXIT
    (umask 077; printf '%s\n' "$key" > "$keyfile"; : > /run/server-up.err)
    unset key
    local rc=0
    timeout 180 tailscale up --auth-key="file:$keyfile" --hostname="$short" --advertise-tags=tag:server --accept-dns=false >/dev/null 2>/run/server-up.err </dev/null || rc=$?
    rm -f "$keyfile"
    trap - EXIT
    if ((rc == 0)); then
      echo "tailscale: joined"
      sed -i 's/^TS_AUTH_KEY=.*/TS_AUTH_KEY=/' "$INPUTS"     # single-use key, consumed
      rm -f /run/server-up.err
    else
      # the error text can echo the flags, machine name included: it stays in the root-only file
      fail "tailscale up (exit $rc, $(wc -l < /run/server-up.err) stderr line(s) in /run/server-up.err, root-only)"
    fi
  else
    echo "tailscale: already running"
  fi
  # locked out under Tailnet Lock until a signing device runs this line (two public keys):
  tailscale lock status 2>/dev/null | grep -E 'tailscale lock sign nodekey:' | sed 's/^[[:space:]]*/SIGN THIS ON A SIGNING DEVICE: /' || echo "tailscale: no signing line (already signed, or not registered)"
  tailscale set --auto-update=false --accept-dns=false >/dev/null 2>&1 || echo "WARN tailscale set failed"
  local tsport hostport ok=1
  while read -r tsport hostport; do
    tailscale serve --bg --https="$tsport" "http://127.0.0.1:$hostport" >/dev/null 2>&1 </dev/null || { ok=0; fail "tailscale serve $tsport"; }
  done <<'EOF'
443 8080
8444 8082
8443 8081
8445 8084
EOF
  [[ $ok -eq 0 ]] || echo "tailscale: four doors served"
  local dnsname
  dnsname=$(tailscale status --peers=false --json 2>/dev/null | jq -r '.Self.DNSName // "" | rtrimstr(".")' || true)
  if [[ $dnsname == "$server_host" ]]; then echo tailscale-name-ok; else fail "tailscale name"; fi
  # the fence's order unit: after every tailscaled start it puts the fence's
  # jump back as FORWARD's first rule; started once here,
  # which also repairs the order now (the unit requires nothing, so it never
  # restarts Docker, the fence unit or tailscaled)
  systemctl enable server-fence-order.service >/dev/null 2>&1
  if systemctl start server-fence-order.service; then echo "fence: order unit enabled (runs after every tailscaled start)"; else fail "server-fence-order.service failed (journalctl -u server-fence-order)"; fi
  if [[ $(iptables -S FORWARD 2>/dev/null | sed -n 2p) == '-A FORWARD -j DOCKER-USER' ]]; then echo "fence: FORWARD's first rule jumps to DOCKER-USER"; else fail "DOCKER-USER is not the first rule of FORWARD"; fi
  if ((${#HOST_FAILS[@]})); then
    printf '%s\n' '--- failures ---' "${HOST_FAILS[@]}"
    echo "host stage NOT done: ${#HOST_FAILS[@]} FAIL line(s); fix the cause and re-run (idempotent)"
    return 1
  fi
  echo "host stage done"
}

case "${1:-}" in
  --stage)
    case "$STAGE" in
      root) stage_root ;;
      host) stage_host ;;
      *) die "unknown stage '$STAGE' (root|host)" ;;
    esac ;;
  *) echo "usage: $0 --stage root|host" >&2; exit 2 ;;
esac
