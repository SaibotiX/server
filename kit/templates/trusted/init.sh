#!/usr/bin/env bash
# rooms/NAME/init.sh — runs before every `up`, as the server's account.
# Idempotent: creates the directories this room's compose file binds and
# renders seed files only if they are missing. data/ is written by the
# containers, so every path in it is treated as hostile.
# The exception: a seed the app reads at every start (a login rendered from
# .env) is re-rendered on every up and
# replaced only when its content changed; every other seed renders only when missing.
set -euo pipefail
cd "$(dirname "$0")/../.."          # repository root
set -a
# shellcheck disable=SC1091
. ./.env
set +a

# Every bind-mount source, helper directories included (Docker would create
# a missing one as root). No chown: the account owns what it makes.
mkdir -p "data/NAME"

# Seed pattern: render only when the target neither exists nor is a symlink,
# into a temporary file next to it, then move it into place. envsubst gets
# the explicit list of variables it may replace, nothing else.
seed() {                            # seed <template> <target> '<${VAR} ${VAR2}>'
  local src=$1 dst=$2 vars=$3 tmp
  [[ ! -e "$dst" && ! -L "$dst" ]] || return 0
  tmp=$(mktemp -p "$(dirname "$dst")")
  envsubst "$vars" < "$src" > "$tmp"
  mv -T "$tmp" "$dst"
}
# seed rooms/NAME/seed/config.ini data/NAME/config.ini '${NAME_API_KEY} ${SERVER_HOST}'
