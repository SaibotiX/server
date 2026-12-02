# server

Scripts and configuration for a hardened server that runs several projects side by side, each reaching the internet only through its own VPN tunnel, with the machine itself reachable only over [Tailscale](https://github.com/tailscale/tailscale).

## What it does

- Nothing is open to the internet. The server is reached only through your own Tailscale network (tailnet); there are no public ports and no Funnel.
- Every way out goes through a VPN. A service that needs the internet runs inside its project's own VPN tunnel ([gluetun](https://github.com/qdm12/gluetun) with [WireGuard](https://www.wireguard.com)) with the kill switch on. A service that does not need the internet gets no way out at all.
- An egress fence backs this up. Even if a tunnel's kill switch failed, the machine lets nothing leave a container except WireGuard traffic from the tunnels.
- Projects do not see each other. Each project has its own folder, tunnels, network and secrets.
- One command, `server`, starts, tests, heals, updates and audits every project the same way.

```text
your devices
     |  Tailscale (your tailnet only)
     v
+-- the server ------------------------------------------+
|  hallway: one web server (Caddy); only your login gets |
|  in. Doors: main, documents, guest, notify             |
|     |                                                  |
|  project A                    project B                |
|    services -> tunnel A -> VPN  services -> tunnel B -> VPN
|    offline services             offline services       |
|                                                        |
|  egress fence: nothing leaves except VPN traffic       |
+--------------------------------------------------------+
```

A project is one repository with its own folder on the server. Each of its services (a room) is served behind the hallway, a [Caddy](https://github.com/caddyserver/caddy) container, at `https://<host>/<room>` on one of the doors. There are two kinds of project, both listed in `config/projects.json`:

- trusted: its rooms may bring scripts that run on the machine itself (`init.sh`, `wire.sh`, `test.sh`, `tick.sh`, `core.sh`, `derive.sh`).
- contained: everything runs inside its containers, as a user of its own, on the guest door. Before any of its containers starts, its files are checked against the room contract (`kit/tools/contract.sh`).

The doors are separate browser origins:

| Door | Tailnet port | Loopback port | For |
| --- | --- | --- | --- |
| main | 443 | 8080 | the front page and the rooms of trusted projects |
| documents | 8444 | 8082 | rooms that render documents fetched from the internet |
| notify | 8443 | 8081 | the alert service of one project (no identity gate) |
| guest | 8445 | 8084 | the rooms of contained projects |
| service | none | 8083 | the machine only: the server's command and a trusted room's scripts |

Repository layout:

| Path | What it is |
| --- | --- |
| `bin/server` | the one command (`server help` lists every verb) |
| `bin/gate` | the only thing a contained project's SSH key can run |
| `config/projects.json` | the list of projects (two examples, `example` and `demo`; replace them with your own) |
| `config/server.env.example` | the server's own settings, documented |
| `machine/` | the hardening: bootstrap, firewall ([ufw](https://launchpad.net/ufw)), egress fence ([iptables](https://www.netfilter.org)), [OpenSSH](https://github.com/openssh/openssh-portable) sshd, journald, unattended-upgrades, systemd units, Tailscale policy |
| `hallway/`, `caddy/` | the hallway: its container and its configuration (doors and login gate) |
| `dashboard/` | the front page |
| `tunnel/` | the one fixed definition of a VPN tunnel and its post-rule |
| `kit/` | the room contract check and two starter templates for a project's rooms |
| `trial/` | runs the real command on another machine against made-up projects |

## Requirements

- A fresh machine with [Debian](https://www.debian.org) 13 (trixie), reachable as root over SSH with a key.
- A Tailscale account in which you are an admin of the tailnet.
- An account at a WireGuard VPN provider that gluetun supports, with one WireGuard configuration (private key and address) per tunnel.
- On your own computer: Bash, Git and jq; [Docker](https://github.com/moby/moby) with [Docker Compose](https://github.com/docker/compose) 5.3 or later for the contract check and the trial.

Everything the server needs is installed by the bootstrap, from pinned package sources only.

## Install

1. In the Tailscale admin console, paste `machine/tailscale-policy.hujson` into Access controls and create an auth key for `tag:server` (plain, pre-approved, single use).
2. From your computer, as root on the new machine:

   ```sh
   ssh root@<server> 'bash -s -- --stage root' < machine/bootstrap.sh
   ```

   This makes sshd key-only, creates the account `server` (uid 1000) with passwordless sudo and the bare repository `~/server/repo.git` in its home.
3. Push this repository there and clone it to `~/server/live`:

   ```sh
   git push server@<server>:server/repo.git main
   ssh server@<server> 'git clone -q ~/server/repo.git ~/server/live'
   ```

4. Copy `config/server.env.example` to `~/server/notes/inputs.env` on the server (mode 600) and fill it in (see Configuration).
5. On the server, as the account `server`:

   ```sh
   sudo timeout 1800 ~/server/live/machine/bootstrap.sh --stage host
   ```

   This sets the host name and time zone, installs the packages, journald limits, encrypted swap, unattended-upgrades, Docker, the egress fence, the systemd units, the `server` command on the path, and joins the tailnet. If the tailnet uses Tailnet Lock, it prints the line to sign on a signing device.
6. Once an SSH login over the tailnet name works, close the public side:

   ```sh
   sudo ~/server/live/machine/firewall.sh
   ```

7. The server's own secrets, then each project, then the boot unit and the timers:

   ```sh
   server secrets init
   server admit <project>                # for each project in config/projects.json
   git push server@<server>:<project>/repo.git main    # from the project's own repository
   server <project> pull
   ssh server@<server> 'server <project> inputs' < notes/inputs.env   # the project's WireGuard keys and other inputs
   server <project> secrets init
   server hallway
   server boot
   sudo systemctl enable server.service server-heal.timer server-disk.timer server-summary.timer server-update.timer
   ```

The comment at the top of `machine/bootstrap.sh` describes each stage in detail.

## Usage

On the server:

```sh
server status                   # everything at a glance
server doctor                   # check the hardening, the hallway, the tunnels and every project
server test core                # check the doors, the fence and every tunnel (--full also stops each VPN for a moment)
server <project> up             # start a project
server <project> test all       # PASS / FAIL / SKIP lines and one RESULT line
server <project> logs <room> -f
server help                     # every verb
```

A project's rooms live in `rooms/<room>/` of its deploy folder: `room.json` (name, title, door, namespace, ports, memory), `compose.yaml` (its services only) and `Caddyfile` (its route), plus the scripts of a trusted room. `kit/templates/trusted/` and `kit/templates/contained/` are starting points. Check a project's rooms before pushing:

```sh
kit/tools/contract.sh --project <name> --kind contained --doors guest <checkout>
```

A contained project gets an SSH key of its own, added to the account's `~/.ssh/authorized_keys` with `command="<home of server>/server/live/bin/gate <project>",restrict`. That key can push to and fetch from the project's own repository and run `server <project> <verb>` with these verbs only: `pull`, `up`, `down`, `test`, `doctor`, `status`, `config`, `logs`, `exec`, `wake`, `sleep`, `update`, `secrets` (without `--reveal`), `inputs`, `help`.

To try a change to `bin/server`, the hallway or the tunnel on another machine first:

```sh
trial/trial.sh                  # about 20 minutes, ends with one RESULT line
```

The trial builds a stand-in server in a scratch folder and runs the real command and hallway against made-up projects. It needs Docker with the images `python:3.14.8-alpine`, `caddy:2.11`, `curlimages/curl:8.22.0` and `alpine:3` already pulled, and the loopback ports 8080 to 8084 free. It cannot show the VPN, the egress fence, ufw, sshd or Tailscale.

## Configuration

The server's own settings live in `~/server/notes/inputs.env` (typed by you) and `~/server/.env` (written by `server secrets init`). `config/server.env.example` documents every key:

| Key | Default | Meaning |
| --- | --- | --- |
| `TZ` | `UTC` | time zone of the server; the timers below run in it |
| `SERVER_HOST` | placeholder | the server's name in the tailnet (`machine.<tailnet>.ts.net`) |
| `TS_OPERATOR_LOGIN` | empty | your Tailscale login; only requests with it pass the main, documents and guest doors |
| `WIREGUARD_ENDPOINT_PORT` | `51820` | the UDP port the egress fence lets out of the tunnels |
| `VPN_SERVICE_PROVIDER` | empty | the VPN provider as gluetun names it; required for tunnels |
| `VPN_DNS_ADDRESS` | empty | the provider's resolver inside the tunnel; required for tunnels |
| `VPN_CHECK_URL`, `VPN_CHECK_FIELD` | empty | optional: the provider's own connection check (JSON with `ip`, `country` and a field that is true through the VPN); without them leak test item 2 is skipped |
| `VPN_ISP_PATTERN` | empty | optional: comma-separated words found in the holder names of the provider's resolvers; without it leak test item 4 reports an unplaced resolver as SKIP |
| `TS_AUTH_KEY` | empty | the single-use auth key, read once by the bootstrap and then cleared |

`config/projects.json` holds one line per project: `name`, `title`, `purpose`, `kind` (`trusted` or `contained`), `folder` (its deploy folder in its repository), `state` (`beside` or `inside` the checkout), `prefix`, `doors`, `tunnels` (name and address in 172.29.1.8/29), `plain` (its internal network's subnet and bridge name), `user` (uid:gid), and optionally `images` (allowed image names), `memory_mb`, `cpus`, `disk_gb`, `slice`, `sealed`, `given` (extra values of the server's `.env` it is handed) and `alert` (the one project whose room carries the alert messages, an [ntfy](https://github.com/binwiederhier/ntfy) topic and token).

Fixed values:

- The account is `server` (uid 1000); its home is the one `useradd` gives it. The server's own folder is `~/server` (repository, checkout `live/`, state); each project's folder is `~/<project>`. `/etc/server` marks the machine as the server.
- Docker networks use 172.29.0.0/16: the fenced bridge `server` (`br-server`, 172.29.1.0/24) holds the hallway and every tunnel, and each project has one internal network.
- Timers, in the server's time zone: heal every 2 minutes, disk check every 15 minutes, summary and daily audit at 08:00, update on Sunday at 05:00; unattended-upgrades reboots at 04:30 when a package asks for it. Change them in `machine/systemd/*.timer` and `machine/apt/52server`.

The guest door is opened by the setup in three places: the tailnet policy, ufw (`machine/firewall.sh`) and `tailscale serve` (`machine/bootstrap.sh`). A server without contained projects can close it:

```sh
sudo ufw allow in on tailscale0 to any port 22,443,8443,8444 proto tcp
sudo ufw delete allow in on tailscale0 to any port 22,443,8443,8444,8445 proto tcp
sudo tailscale serve --https=8445 off
```

`server status` then shows the guest door as not opened; `server doctor` reports a half-open door as a fault.

## Third-party

| Name | Link | License |
| --- | --- | --- |
| Caddy | https://github.com/caddyserver/caddy | Apache-2.0 |
| Debian | https://www.debian.org | Various free licenses (https://www.debian.org/legal/licenses/) |
| Docker (Engine and Compose) | https://github.com/moby/moby | Apache-2.0 |
| gluetun | https://github.com/qdm12/gluetun | MIT |
| ipleak.net (used by the DNS leak test) | https://ipleak.net | No license published |
| iptables (netfilter) | https://www.netfilter.org | GPL-2.0-only |
| ntfy (the alert service a project's room runs) | https://github.com/binwiederhier/ntfy | Apache-2.0 OR GPL-2.0-only |
| OpenSSH | https://github.com/openssh/openssh-portable | SSH-OpenSSH |
| Tailscale | https://github.com/tailscale/tailscale | BSD-3-Clause (client); service: Proprietary (terms: https://tailscale.com/terms) |
| ufw | https://launchpad.net/ufw | GPL-3.0-only |
| WireGuard | https://www.wireguard.com | Specification (https://www.wireguard.com/protocol/) |

## AI-generated

Every line of code in this repository, except the third-party components listed above, was generated by AI.

## Disclaimer

This project is not maintained. Issues, pull requests and questions will not be answered, and no updates are planned.
It is provided as is, without warranty of any kind. You use it entirely at your own risk and are solely responsible for how you use it, including compliance with all laws, terms of service and licenses that apply to you. SaibotiX accepts no liability for any damage, loss or legal consequence arising from its use.
Names of third-party projects, products and services are used only to identify them. This project is not affiliated with or endorsed by any of them.

## License

MIT, see [LICENSE](LICENSE). Third-party components keep their own licenses as listed above.
