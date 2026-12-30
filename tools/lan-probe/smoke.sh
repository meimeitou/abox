#!/bin/sh
set -eu
cd "$(dirname "$0")"
probe=target/debug/abox-lan-probe
logs=$(mktemp -d)
trap 'cat "$logs/a" "$logs/b"; rm -f "$logs/a" "$logs/b"; rmdir "$logs"' EXIT
"$probe" >"$logs/a" 2>&1 &
a=$!
"$probe" >"$logs/b" 2>&1 &
b=$!
status=0
wait "$a" || status=1
wait "$b" || status=1
test "$status" = 0
for pair in "a b" "b a"; do
    set -- $pair
    id=$(sed -n 's/^local=\([^ ]*\) .*/\1/p' "$logs/$1")
    test -n "$id"
    grep -Fqx "discovered=$id" "$logs/$2"
    grep -q '^PASS ' "$logs/$2"
done
