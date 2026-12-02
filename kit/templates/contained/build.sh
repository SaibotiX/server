#!/bin/sh
# rooms/NAME/build.sh — what the room's one-shot build service runs (NAME-build
# in compose.yaml): it builds the program from the checkout (/src, read-only)
# into /out, which the room then mounts read-only. It runs in a container
# without a network: a build fetches nothing. Sources that are not in the
# repository are handed in by the operator, with a hash pinned in room.json.
set -eu
echo "build.sh: replace this with the project's own build" >&2
exit 1
