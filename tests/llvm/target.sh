#!/bin/sh
# Upstream Clang rejects run-time constants and uses native TLS registers.
set -eu
[ "$#" -eq 1 ] || { echo "usage: $0 TOOLCHAIN" >&2; exit 2; }
bin=$(cd "$1/bin" && pwd)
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
  cc=$bin/$arch-unknown-cosmo-cc
  "$cc" -O2 "$work/switch.c" "$work/constant.c" -o "$work/switch.com"
  if [ "$arch" = "$host" ]; then
    "$work/switch.com"
  fi

  "$cc" -O2 -S "$work/tls.c" -o "$work/tls.s"
  case $arch in
    x86_64) grep -Eq 'callq?[[:space:]]+__get_tls_' "$work/tls.s" ;;
    aarch64) grep -Eq 'mov[[:space:]]+x0, x28' "$work/tls.s" ;;
  esac
  printf 'ok: %s run-time constants and TLS\n' "$arch"
done
