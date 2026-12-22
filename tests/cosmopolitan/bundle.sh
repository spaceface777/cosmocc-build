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

# x86-64 programs run on Windows and macOS too, where %fs isn't the thread pointer: only the
# TLS helpers (tlsasm.S) and cosmo_dlopen() may use it. A libc built with the flags of the
# modes for Linux passes every test on Linux, and crashes there.
lib=$1/x86_64-linux-cosmo/lib
for mode in . tiny; do
  "$bin/x86_64-unknown-cosmo-objdump" -d "$lib/$mode/libcosmo.a" |
    awk '/file format/ { sub(/:.*/, ""); sub(/.*\(/, ""); sub(/\).*/, ""); f = $0; n++ }
    /%fs:/ && f != "tlsasm.o" && f != "dlopen.o" { bad[f] }
    /%fs:/ && f == "tlsasm.o" { seen = 1 }
    END {
      for (f in bad) { print "libcosmo.a: " f " reads the thread pointer from %fs"; rc = 1 }
      if (!seen) { print "libcosmo.a: no TLS helpers in " n " objects"; rc = 1 }
      exit rc
    }' || { echo "bundle.sh: mode $mode of the x86_64 libc isn't portable" >&2; exit 1; }
done
echo "ok: the x86_64 libc's thread-local storage is portable"
