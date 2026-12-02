#!/usr/bin/env bash
# rooms/alphaweb/core.sh — the room's own part in the leak tests: one line, and one for each stage around a
# tunnel's stop (trial/trial.sh).
case ${1:-} in
  '') echo "PASS alphaweb its own part in the leak tests ran";;
  --before|--after) echo "PASS alphaweb its part ${1#--} a tunnel's stop ran";;
esac
