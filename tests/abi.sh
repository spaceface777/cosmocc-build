#!/bin/sh
# abi.sh <toolchain>: test the Cosmopolitan object ABI marks and checks (binutils 0004, GCC 0011,
# LLVM 0020) with each compiler that the toolchain has, for both targets: the compilers predefine
# __COSMO_ABI__ as the libc's version (include/libc/elf/cosmoabi.h), the assemblers mark each
# object, LTO objects included, and the linkers refuse an object without the mark, or with
# another version, with a message that names it, but keep the marks through -r and leave them
# out of programs. Links ELF programs only: no program runs.
set -eu

[ $# -eq 1 ] || { echo "usage: $0 <toolchain>" >&2; exit 2; }
tc=$(cd "$1" && pwd)
bin=$tc/bin
h=$tc/include/libc/elf/cosmoabi.h

t=$(mktemp -d)
exec 3>&2 2>"$t/log"
set -x
trap 'rc=$?; set +x
  if [ $rc -ne 0 ]; then
    echo "abi.sh: failed ($rc); the last commands and their messages:" >&3
    tail -n 40 "$t/log" >&3
  fi
  rm -rf "$t"' EXIT
ok() { echo "ok: $*" >&3; }

if [ -e "$bin/llvm-objcopy" ]; then objcopy=$bin/llvm-objcopy; else objcopy=; fi

# version <object>: the version in its first .note.cosmo.abi note; nothing without one
version() {
  rm -f "$t/note"
  "$oc" --dump-section .note.cosmo.abi="$t/note" "$1" "$t/scratch.o" 2>/dev/null || return 0
  od -An -tu4 -j20 -N4 "$t/note" | tr -d ' '
}
# notes <object>: its number of notes
notes() {
  rm -f "$t/note"
  "$oc" --dump-section .note.cosmo.abi="$t/note" "$1" "$t/scratch.o" 2>/dev/null || { echo 0; return; }
  echo $(( $(wc -c <"$t/note") / 24 ))
}
# refused <message> <cc args...>: the link fails, and says <message>
refused() {
  local m
  m=$1
  shift
  if "$@" 2>"$t/err"; then
    echo "linked: $*" >&2
    return 1
  fi
  cat "$t/err" >&2
  grep -q "$m" "$t/err"
}

cat >"$t/main.c" <<'EOF'
int f(void);
int main(void) { return f() - 42; }
EOF
cat >"$t/f.c" <<'EOF'
int f(void) { return 42; }
EOF
cat >"$t/g.c" <<'EOF'
int g(void) { return 1; }
EOF

compilers=
[ ! -e "$bin/x86_64-linux-cosmo-gcc" ] || compilers=gcc
[ ! -e "$bin/clang" ] || compilers="$compilers clang"
for comp in $compilers; do
for a in x86_64 aarch64; do
  case $comp:$compilers in
    clang:gcc*) cc=$bin/$a-unknown-cosmo-clang ;;
    *) cc=$bin/$a-unknown-cosmo-cc ;;
  esac
  oc=${objcopy:-$bin/$a-linux-cosmo-objcopy}
  case $a in
    x86_64) want=$(sed -n 's/^#define COSMO_ABI_X86_64 *//p' "$h") ;;
    aarch64) want=$(sed -n 's/^#define COSMO_ABI_AARCH64 *//p' "$h") ;;
  esac
  [ -n "$want" ]
  o=$t/$comp-$a
  mkdir -p "$o"

  [ "$(echo __COSMO_ABI__ | "$cc" -E -P -x c - | tr -d ' ')" = "$want" ]
  ok "$comp $a: __COSMO_ABI__ is the libc's $want"

  "$cc" -O2 -c -o "$o/main.o" "$t/main.c"
  "$cc" -O2 -c -o "$o/f.o" "$t/f.c"
  "$cc" -O2 -c -o "$o/g.o" "$t/g.c"
  [ "$(version "$o/f.o")" = "$want" ]
  "$cc" -o "$o/prog.elf" "$o/main.o" "$o/f.o"
  [ "$(notes "$o/prog.elf")" = 0 ]
  ok "$comp $a: objects are marked, they link, and the program has no mark"

  "$cc" -nostdlib -r -o "$o/fg.o" "$o/f.o" "$o/g.o"
  [ "$(notes "$o/fg.o")" = 2 ]
  "$cc" -o "$o/prog-r.elf" "$o/main.o" "$o/fg.o"
  ok "$comp $a: -r keeps the marks, and its output links"

  "$oc" --remove-section .note.cosmo.abi "$o/f.o" "$o/f-none.o"
  refused "f-none.o: not an object of the Cosmopolitan ABI $want" \
    "$cc" -o "$o/bad.elf" "$o/main.o" "$o/f-none.o"
  "$cc" -Wl,-z,nocosmo-abi -o "$o/none.elf" "$o/main.o" "$o/f-none.o"
  ok "$comp $a: an object without the mark is refused, unless -z nocosmo-abi"

  "$oc" --dump-section .note.cosmo.abi="$o/note" "$o/f.o" "$t/scratch.o"
  { head -c 20 "$o/note"; printf '\143\0\0\0'; } >"$o/note99"  # little endian 99
  "$oc" --update-section .note.cosmo.abi="$o/note99" "$o/f.o" "$o/f-99.o"
  refused "f-99.o: object of the Cosmopolitan ABI 99" \
    "$cc" -o "$o/bad.elf" "$o/main.o" "$o/f-99.o"
  ok "$comp $a: an object of another version is refused"

  "$cc" -O2 -flto -c -o "$o/f-lto.o" "$t/f.c"
  "$cc" -O2 -flto -o "$o/lto.elf" "$o/main.o" "$o/f-lto.o"
  case $comp in
    gcc)  # GCC's LTO object is an ELF object, which gas marked
      [ "$(version "$o/f-lto.o")" = "$want" ]
      "$oc" --remove-section .note.cosmo.abi "$o/f-lto.o" "$o/f-lto-none.o" ;;
    clang)  # clang's bitcode has the module flag; another target's has none
      "$bin/clang" --target=$a-unknown-linux-gnu -O2 -flto -c -o "$o/f-lto-none.o" "$t/f.c" ;;
  esac
  refused "f-lto-none.o: not an object of the Cosmopolitan ABI $want" \
    "$cc" -O2 -flto -o "$o/bad.elf" "$o/main.o" "$o/f-lto-none.o"
  ok "$comp $a: LTO objects are marked and checked"
done
done
