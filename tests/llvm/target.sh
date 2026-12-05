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
# identical TLS code in many functions, which the machine outliner (-Oz) would share
cat >"$work/tlsoz.c" <<'C'
_Thread_local int t[8];
#define F(n) __attribute__((noinline)) int f##n(int x) { t[n] += x; t[(n + 1) & 7] ^= x; return t[n] * 3 + t[(n + 1) & 7]; }
F(0) F(1) F(2) F(3) F(4) F(5) F(6) F(7)
int main(void) {
  int s = f0(1) + f1(2) + f2(3) + f3(4) + f4(5) + f5(6) + f6(7) + f7(8);
  return s != 229;
}
C

for arch in x86_64 aarch64; do
  cc=$bin/$arch-unknown-cosmo-$name
  "$cc" -O2 "$work/switch.c" "$work/constant.c" -o "$work/switch.com"
  if [ "$arch" = "$host" ]; then
    "$work/switch.com"
  fi

  "$cc" -O2 -S "$work/tls.c" -o "$work/tls.s"
  "$cc" -Oz "$work/tlsoz.c" -o "$work/tlsoz.com"
  if [ "$arch" = "$host" ]; then
    "$work/tlsoz.com"
  fi
  case $arch in
    x86_64) grep -Eq 'callq?[[:space:]]+__get_tls_' "$work/tls.s" ;;
    # in the object, as both compilers emit it: a call to the libc's accessor for the register
    # (patches/gcc 0012, patches/llvm 0021), and no tpidr_el0, at -O0 (GlobalISel's fallback) too
    aarch64)
      for opt in -O2 -O0; do
        "$cc" $opt -c "$work/tls.c" -o "$work/tls.o"
        "$bin/$arch-unknown-cosmo-objdump" -dr "$work/tls.o" >"$work/tls.dis"
        grep -Eq 'CALL26[[:space:]]+__cosmo_tp_x[0-9]+' "$work/tls.dis"
        ! grep -q tpidr_el0 "$work/tls.dis"
      done ;;
  esac
  printf 'ok: %s run-time constants and TLS\n' "$arch"
done
