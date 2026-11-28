#!/bin/sh
# Exercise the portable libc probes with the packaged compiler and runtime.
set -eu
[ "$#" -eq 1 ] || { echo "usage: $0 TOOLCHAIN" >&2; exit 2; }
tests=$(cd "$(dirname "$0")" && pwd)
bin=$(cd "$1/bin" && pwd)
arch=$(uname -m)
[ "$arch" != arm64 ] || arch=aarch64
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT

cc=$bin/$arch-unknown-cosmo-cc
for test in getdelim-unbuffered getauxval-pagesz thread-stack zoneinfo strtol-spaces; do
  "$cc" -O2 "$tests/$test.c" -o "$work/$test.com"
  case $test in
    getdelim-unbuffered) printf 'x:y' | "$work/$test.com" ;;
    *) "$work/$test.com" ;;
  esac
done
