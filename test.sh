#!/usr/bin/env sh
# Проверки канала: модульные, tests/NN-*.sh — каждая в своём процессе и песочнице.
# Локально: sh test.sh [фильтр ...] (например sh test.sh voice invite). В CI: sh test.sh.
set -eu
cd "$(dirname "$0")"
for f in tests/[0-9]*.sh; do
  if [ "$#" -gt 0 ]; then
    match=""
    for pat in "$@"; do
      case "$f" in *"$pat"*) match=1 ;; esac
    done
    [ -n "$match" ] || continue
  fi
  sh "$f"
done
printf '\n== OK\n'
