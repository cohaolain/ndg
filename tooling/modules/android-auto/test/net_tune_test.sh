#!/bin/sh
# Host test for ndg_aa_native's :5288 socket tuning (net_tune). Needs gcc. Builds into a temp dir.
H=$(cd "$(dirname "$0")" && pwd); T=$(mktemp -d /tmp/ndg_nettune.XXXXXX); trap 'rm -rf "$T"' EXIT
gcc -std=gnu99 -O1 -w -o "$T/t" "$H/net_tune_test.c" -ldl -lpthread && timeout 20 "$T/t"
