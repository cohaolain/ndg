#!/bin/sh
# Host test for ndg_aa_native's wireless link fixes (AA_LINK_FIX: ping clock / timeout, receive timeout). Needs gcc.
H=$(cd "$(dirname "$0")" && pwd); T=$(mktemp -d /tmp/ndg_linkfix.XXXXXX); trap 'rm -rf "$T"' EXIT
gcc -std=gnu99 -O1 -w -shared -fPIC -o "$T/liblinux-head-unit.so" "$H/link_fix_fake.c" || exit 2
gcc -std=gnu99 -O1 -w -o "$T/t" "$H/link_fix_test.c" -ldl -lpthread || exit 2
timeout 20 "$T/t" "$T/liblinux-head-unit.so" && timeout 20 "$T/t" "$T/liblinux-head-unit.so" lazy
