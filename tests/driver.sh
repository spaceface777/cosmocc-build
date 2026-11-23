#!/bin/sh
# driver.sh <toolchain>: test the per-architecture compilers (<arch>-unknown-cosmo-cc, -c++, which
# are clang) and the fat cosmocc with spaces in the source, build and include paths. Give it a
# toolchain whose own path has a space to test that too (package.sh does).
#
# Runs the programs it builds for the host architecture. Checks every x86_64 output with
# pecheck: each PE section's raw data must lie inside the file.
set -eu

[ $# -eq 1 ] || { echo "usage: $0 <toolchain>" >&2; exit 2; }
tc=$(cd "$1" && pwd)
bin=$tc/bin
host=$(uname -m)
[ "$host" != arm64 ] || host=aarch64
host_os=$(uname -s)

t=$(mktemp -d)
trap 'rm -rf "$t"' EXIT
export LLVM_PROFILE_FILE="$t/%m-%p.profraw"
d="$t/source dir"
o="$t/build dir"
mkdir -p "$d/inc dir" "$d/sys dir" "$o"

cat >"$d/inc dir/pre.h" <<'EOF'
#define PRE 40
EOF
cat >"$d/inc dir/mac.h" <<'EOF'
#define MAC 2
EOF
cat >"$d/sys dir/sys.h" <<'EOF'
static inline int sys(void) { return PRE + MAC; }
EOF
cat >"$d/main.c" <<'EOF'
#include <stdio.h>
#include <sys.h>
int main(void) { printf("%d\n", sys()); return sys() != 42; }
EOF
cp "$d/main.c" "$d/main.cc"
# An orphan writable section after .data tests PE padding.
cat >"$d/orphan.c" <<'EOF'
#include <stdio.h>
__attribute__((section("mysec"), used)) int tab[3] = {1, 2, 3};
int main(void) { printf("%d\n", tab[1]); return tab[1] != 2; }
EOF
# The compiler and assembler must preserve these section names.
cat >"$d/sections.c" <<'EOF'
#include <stdio.h>
__attribute__((section(".x." __FILE__ ".1"), used)) int x = 1;
__attribute__((section(".y. a,b;c#d\"e\\f"), used)) int y = 2;
int main(void) { printf("%d\n", x + y); return x + y != 3; }
EOF
# Check that {0} clears the whole union. dirty() fills its former stack slot.
cat >"$d/unions.c" <<'EOF'
#include <stdio.h>
union u { unsigned short first; long align; char bytes[128]; };
__attribute__((noinline)) void dirty(void) {
  volatile char x[1024];
  for (int i = 0; i < 1024; ++i) x[i] = 0x5a;
}
__attribute__((noinline)) int count(const union u *p) {
  int n = 0;
  for (int i = sizeof(p->first); i < sizeof(*p); ++i) n += p->bytes[i] != 0;
  return n;
}
__attribute__((noinline)) int init(void) {
  union u v = {0};
  v.first = 2;
  return count(&v);
}
int main(void) { dirty(); int n = init(); printf("%d\n", n); return n != 0; }
EOF
cat >"$d/args.rsp" <<EOF
-include '$d/inc dir/pre.h'
"-imacros" "$d/inc dir/mac.h"
-isystem $(printf '%s' "$d/sys dir" | sed 's/ /\\ /g') -mtiny
EOF

ok() {
  echo "ok: $*"
}

# check <program> <arch> [output]: check the PE image of an x86_64 APE (an arm64 one has none),
# and run it if it is for this host
check() {
  case $2$(head -c2 "$1") in
    x86_64MZ) "$bin/pecheck" "$1" ;;
  esac
  if [ "$2" = "$host" ]; then
    if [ "$host_os" = Darwin ] && [ "$(head -c4 "$1")" = "$(printf '\177ELF')" ]; then
      case $host in
        aarch64) loader=$bin/ape-arm64.macho ;;
        x86_64) loader=$bin/ape-x86_64.macho ;;
      esac
      [ "$("$loader" "$1")" = "${3:-42}" ]
    else
      [ "$("$1")" = "${3:-42}" ]
    fi
  fi
}

for a in x86_64 aarch64; do
  cc=$bin/$a-unknown-cosmo-cc
  cxx=$bin/$a-unknown-cosmo-c++

  # compile and link in one call
  "$cc" -include "$d/inc dir/pre.h" -imacros "$d/inc dir/mac.h" -isystem "$d/sys dir" \
    -O2 -o "$o/one $a" "$d/main.c"
  check "$o/one $a" "$a"
  ok "$a: compile and link in one call"

  # separately, with an APE output
  "$cc" -include "$d/inc dir/pre.h" -imacros "$d/inc dir/mac.h" -isystem "$d/sys dir" \
    -c -o "$o/main $a.o" "$d/main.c"
  "$cc" -o "$o/two $a.com" "$o/main $a.o"
  [ -s "$o/two $a.com.dbg" ]
  [ "$(head -c6 "$o/two $a.com")" = MZqFpD ]
  check "$o/two $a.com" "$a"
  ok "$a: compile, then link an APE"

  # -pthread links quietly: threads are part of the C library
  "$cc" -pthread -o "$o/pthread $a.com" "$o/main $a.o" 2>"$o/pthread $a.err"
  [ ! -s "$o/pthread $a.err" ]
  ok "$a: -pthread"

  # --coverage links the profile runtime, and the program writes its .gcda, which llvm-cov reads
  "$cc" --coverage -include "$d/inc dir/pre.h" -imacros "$d/inc dir/mac.h" -isystem "$d/sys dir" \
    -c -o "$o/cov $a.o" "$d/main.c"
  "$cc" --coverage -o "$o/cov $a.com" "$o/cov $a.o"
  if [ "$a" = "$host" ]; then
    check "$o/cov $a.com" "$a"
    [ -s "$o/cov $a.gcda" ]
    (cd "$o" && "$bin/llvm-cov" gcov -o "cov $a.o" "$d/main.c" >/dev/null)
  fi
  ok "$a: --coverage"

  # C++, with LTO
  "$cxx" -include "$d/inc dir/pre.h" -imacros "$d/inc dir/mac.h" -isystem "$d/sys dir" \
    -Os -flto -o "$o/cxx $a.com" "$d/main.cc"
  check "$o/cxx $a.com" "$a"
  ok "$a: C++ with LTO"

  # ThinLTO, with code generation in parallel in the linker: the TLS code and the thread pointer
  # must survive LLVM code generation in lld.
  for n in 1 2 3; do
    printf '__attribute__((noinline)) int f%d(int x) { return x + %d; }\n' $n $n >"$d/part$n.c"
    "$cc" -O2 -flto=thin -c -o "$o/part$n $a.o" "$d/part$n.c"
  done
  cat >"$d/parts.c" <<'EOF'
#include <stdio.h>
_Thread_local int t = 3;
int f1(int), f2(int), f3(int);
int main(int argc, char **argv) { printf("%d\n", f1(argc) + f2(argc) + f3(t - 2)); }
EOF
  "$cc" -O2 -flto=thin -c -o "$o/parts $a.o" "$d/parts.c"
  "$cc" -O2 -flto=thin -Wl,--thinlto-jobs=4 -o "$o/parts $a.com" \
    "$o/parts $a.o" "$o/part1 $a.o" "$o/part2 $a.o" "$o/part3 $a.o"
  check "$o/parts $a.com" "$a" 9
  ok "$a: ThinLTO link with parallel code generation, and TLS"

  # section names with a space (from __FILE__, as Zephyr builds them) and other characters
  # that need quoting when LLVM emits assembly or uses its integrated assembler.
  for lto in "" -flto; do
    "$cc" -O2 $lto -c -o "$o/sections$lto $a.o" "$d/sections.c"
    "$cc" -O2 $lto -o "$o/sections$lto $a.com" "$o/sections$lto $a.o"
    check "$o/sections$lto $a.com" "$a" 3
  done
  "$bin/$a-unknown-cosmo-objdump" -h "$o/sections $a.o" >"$o/sections.txt"
  grep -qF ".x.$d/sections.c.1" "$o/sections.txt"
  grep -qF '.y. a,b;c#d"e\f' "$o/sections.txt"
  ok "$a: section names with blanks, commas, quotes and comment characters"

  # double quotes reach the compiler, also from sh -c with \" in its command, as ninja starts
  # one. Windows serializes arguments into a command line.
  "$cc" '-DX="1"' -DY -E -dM - </dev/null >"$o/defines $a"
  sh -c '"$0" -DZ=\"2\" -DW -E -dM - </dev/null' "$cc" >>"$o/defines $a"
  for m in '#define X "1"' '#define Y 1' '#define Z "2"' '#define W 1'; do
    grep -qxF "$m" "$o/defines $a"
  done
  ok "$a: arguments with double quotes"

  # -c without -o writes main.o into the current directory
  (cd "$o" && "$cc" @"$d/args.rsp" -c "$d/main.c" && [ -s main.o ] && rm main.o)
  ok "$a: -c without -o, flags with spaces in a response file"

  # the response file for the whole link
  "$cc" @"$d/args.rsp" -o "$o/rsp $a.com" "$d/main.c"
  check "$o/rsp $a.com" "$a"
  ok "$a: link through a response file"

  # a section after .data
  "$cc" -o "$o/orphan $a.com" "$d/orphan.c"
  check "$o/orphan $a.com" "$a" 2
  ok "$a: section after .data"

  # The toolchain must zero every byte of a union initialized with {0}.
  "$cc" -O2 -o "$o/unions $a.com" "$d/unions.c"
  check "$o/unions $a.com" "$a" 0
  ok "$a: {0} zeroes whole unions"

  # questions
  [ "$("$cc" -dumpmachine)" = "$a-unknown-linux-cosmo" ]
  [ "$("$cc" -dumpversion)" = "$("$bin/clang" -dumpversion)" ]
  [ -f "$("$cc" -print-file-name=libcosmo.a)" ]
  "$cc" --version >/dev/null
  "$cc" -v 2>/dev/null
  ok "$a: -dumpmachine, -dumpversion, -print-file-name, --version, -v"
done

# the fat cosmocc and cosmoc++, from the same paths: objects beside .aarch64/ ones, then one APE
"$bin/cosmocc" -include "$d/inc dir/pre.h" -imacros "$d/inc dir/mac.h" -isystem "$d/sys dir" \
  -MD -MF "$o/fat main.d" -c -o "$o/fat main.o" "$d/main.c"
[ -s "$o/.aarch64/fat main.o" ] && [ -s "$o/.aarch64/fat main.d" ]
"$bin/cosmocc" -o "$o/fat.com" "$o/fat main.o"
[ -s "$o/fat.com.dbg" ] && [ -s "$o/fat.aarch64.elf" ]
"$bin/pecheck" "$o/fat.com"
[ "$("$o/fat.com")" = 42 ]
"$bin/cosmoc++" -include "$d/inc dir/pre.h" -imacros "$d/inc dir/mac.h" -isystem "$d/sys dir" \
  -Os -o "$o/fat cxx.com" "$d/main.cc"
[ "$("$o/fat cxx.com")" = 42 ]
ok "fat: cosmocc objects, link and run, cosmoc++"

sh "$(dirname "$0")/llvm/target.sh" "$tc"
