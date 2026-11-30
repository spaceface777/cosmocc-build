#!/bin/sh
# Upstream Clang rejects run-time constants and uses native TLS registers. target.sh TOOLCHAIN
# [NAME]: with the compilers <arch>-unknown-cosmo-<NAME> (cc: clang, or GCC in a toolchain that
# has it; clang there), as upstream GCC does too without cosmo's patches (patches/gcc 0001, 0003).
set -eu
[ "$#" -ge 1 ] && [ "$#" -le 2 ] || { echo "usage: $0 TOOLCHAIN [NAME]" >&2; exit 2; }
bin=$(cd "$1/bin" && pwd)
name=${2:-cc}
host=$(uname -m)
[ "$host" != arm64 ] || host=aarch64
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT

cat >"$work/switch.c" <<'C'
extern const int platform_constant;
static int table[] = {platform_constant};

int main(int argc, char **argv) {
  switch (argc + 6) {
    case platform_constant: return table[0] != 7;
    default: return 1;
  }
}
C
printf 'const int platform_constant = 7;\n' >"$work/constant.c"
printf 'void *pointer(void) { return __builtin_thread_pointer(); }\n' >"$work/tls.c"

for arch in x86_64 aarch64; do
  cc=$bin/$arch-unknown-cosmo-$name
  "$cc" -O2 "$work/switch.c" "$work/constant.c" -o "$work/switch.com"
  if [ "$arch" = "$host" ]; then
    "$work/switch.com"
  fi

  "$cc" -O2 -S "$work/tls.c" -o "$work/tls.s"
  case $arch in
    x86_64) grep -Eq 'callq?[[:space:]]+__get_tls_' "$work/tls.s" ;;
    # in the object: GCC reads tpidr_el0, which fixupobj rewrites to x28 (clang reads x28)
    aarch64)
      "$cc" -O2 -c "$work/tls.c" -o "$work/tls.o"
      "$bin/$arch-unknown-cosmo-objdump" -d "$work/tls.o" | grep -Eq 'mov[[:space:]]+x0, x28' ;;
  esac
  printf 'ok: %s run-time constants and TLS\n' "$arch"
done
