#!/bin/sh
# gawk 5.3.2 reads a missing Makefile when extensions are disabled.
set -eu
[ "$#" -eq 1 ] || { echo "usage: $0 GAWK_SOURCE" >&2; exit 2; }
src=$(cd "$1" && pwd)
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
cd "$work"

awk '
  $0 == "if test \"$GCC\" = yes &&" { copying = 1 }
  copying { print }
  copying && /^fi$/ { exit }
' "$src/configure" > flags.sh
[ -s flags.sh ] || { echo "could not find the configure flag rewrite" >&2; exit 2; }

mkdir support
for mode in normal debug; do
  printf 'CFLAGS = -O2\n' > Makefile
  cp Makefile support/Makefile
  if [ "$mode" = debug ]; then
    echo debug > .developing
    expected='CFLAGS = ${DEBUG}'
  else
    expected='CFLAGS = -O3'
  fi
  if ! GCC=yes srcdir=. sh -e flags.sh; then
    exit 1
  fi
  grep -qF "$expected" Makefile
  grep -qF "$expected" support/Makefile
done
