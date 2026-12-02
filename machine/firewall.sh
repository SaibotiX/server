#!/usr/bin/env bash
# machine/firewall.sh — closes the door to the internet (the last step of the
# setup). Run as root over the tailnet, AFTER an SSH login over the tailnet
# name has been proven to work, because it closes public port 22:
#   ufw: deny everything incoming, allow outgoing, allow in on tailscale0
#   only, for 22 (sshd), 443 (main door), 8443 (notify door), 8444
#   (documents door) and 8445 (guest door); no rule on the public interface and none for
#   41641/udp (tailscaled opens that port by itself, see below);
#   ufw logging off. Then PermitRootLogin becomes `no` in the sshd drop-in.
# What these rules do not decide: tailscaled
# keeps a chain of its own, ts-input, in front of ufw's, and it lets in every
# packet that arrives on tailscale0 and its own 41641/udp from anywhere. So:
#   - on the tailnet the ports are limited to the five by the tailnet policy
#     (machine/tailscale-policy.hujson) alone; the tailscale0 rule here would
#     count only with tailscaled's own rules switched off (`tailscale set
#     --netfilter-mode=nodivert`, which this setup does not do);
#   - 41641/udp is open, opened by tailscaled itself: that is what lets a
#     device behind carrier-grade NAT connect directly instead of through a
#     relay. Nothing but tailscaled answers there.
# What ufw does decide: every other interface. The public one gets nothing
# in, and no container reaches sshd or anything else of the host through a
# bridge. `doctor` and the daily audit check that nothing but sshd and
# tailscaled listens beyond the loopback, so a mistake in the tailnet policy
# would have nothing more to show.
# Idempotent: ufw skips rules that exist, the sed is a no-op the second time.
# ufw's default MANAGE_BUILTINS=no means `ufw disable` (a last resort)
# leaves the egress fence in DOCKER-USER alone.
set -Eeuo pipefail
trap 'echo "firewall: FAIL at line $LINENO" >&2' ERR
[[ $EUID -eq 0 ]] || { echo "firewall: run as root" >&2; exit 1; }

ufw default deny incoming
ufw default allow outgoing
ufw allow in on tailscale0 to any port 22,443,8443,8444,8445 proto tcp
ufw logging off
ufw --force enable

drop_in=/etc/ssh/sshd_config.d/00-server.conf
if grep -q '^PermitRootLogin ' "$drop_in"; then
  sed -i 's/^PermitRootLogin .*/PermitRootLogin no/' "$drop_in"
else
  echo 'PermitRootLogin no' >> "$drop_in"
fi
sshd -t
systemctl reload ssh
echo "firewall: ufw enabled (tailscale0 only), root login off"
