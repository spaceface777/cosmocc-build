#!/bin/sh
# driver.sh <toolchain>: test the per-architecture compilers and the fat cosmocc with spaces in the
# source, build and include paths. Give it a toolchain whose own path has a space to test that too
# (package.sh does). The per-architecture compilers are GCC's (<arch>-unknown-cosmo-cc, -c++:
# dist/cosmocross.c) and clang's (<arch>-unknown-cosmo-clang, -clang++), whichever the toolchain
# has; in a toolchain without GCC, clang's are also -cc and -c++.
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
# the commands, with their messages, in a log: shown when one fails, which set -e otherwise
# leaves without a word
exec 3>&2 2>"$t/log"
set -x
trap 'rc=$?; set +x
  if [ $rc -ne 0 ]; then
    echo "driver.sh: failed ($rc); the last commands and their messages:" >&3
    tail -n 40 "$t/log" >&3
  fi
  rm -rf "$t"' EXIT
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
# Case labels that are constants only at run time, which -fportcosmo rewrites into ifs: around an
# ordinary switch, in C++, in a function that is nothing but the switch, in a template, and with C2y
# breaks that name the switch or a loop around it.
cat >"$d/cases.cc" <<'EOF'
#include <stdio.h>
#include <sys/mman.h>
#include <sys/socket.h>
__attribute__((noinline)) int only(int x) {
  switch (x) {
    case AF_INET6: return 30;
    default: return 1;
  }
}
__attribute__((noinline)) int more(int x) {
  int r = 0;
  switch (x) {
    case MAP_ANONYMOUS: r = 10; break;
    default: r = 1;
  }
  return r;
}
template <class T>
__attribute__((noinline)) int tmpl(T x) {
  switch (x) {
    case AF_INET6: return -1;
    default: return 1;
  }
}
int main() {
  printf("%d\n", only(AF_INET6) + only(-5) + more(MAP_ANONYMOUS) + more(-5) + tmpl(AF_INET6) +
                     tmpl(-5L));
}
EOF
cat >"$d/cases.c" <<'EOF'
#include <stdio.h>
#include <sys/socket.h>
__attribute__((noinline)) int f(int x) {
  int r = 0;
sw:
  switch (x) {
    case AF_INET6:
      for (;;) {
        r = 41;
        break sw;
      }
      r = 99;
      break;
    default:
      r = 1;
  }
  return r;
}
__attribute__((noinline)) int g(int x) {
  int r = 0;
loop:
  for (;;) {
    switch (x) {
      case AF_INET6:
        r = -1;
        break loop;
      default:
        r = 0;
    }
    r += 1;
    break;
  }
  return r;
}
__attribute__((noinline)) int h(int x, int y) {
  int r = 0;
  switch (x) {
    case AF_INET6:
      switch (y) {
        case 1: r = 10; break;
        case 2: r = 20; break;
        default: r = 30;
      }
      r += 1;
      break;
    default:
      r = 5;
  }
  return r;
}
// a local table of them, which is filled in when the function first runs
__attribute__((noinline)) int table(int i) {
  static const int t[] = {5, AF_INET6};
  return t[i];
}
int main(void) {
  if (table(0) != 5 || table(1) != AF_INET6)
    return 1;
  if (h(AF_INET6, 1) != 11 || h(AF_INET6, 2) != 21 || h(AF_INET6, 3) != 31 || h(1, 1) != 5)
    return 1;
  printf("%d\n", f(AF_INET6) + f(-5) + g(AF_INET6) + g(-5));
}
EOF
# A zip asset (zipobj), which the program reads from its own /zip: the drivers finish the zip
# after linking (zipcopy -f), for the program, zipcopy and apelink.
printf '42\n' >"$d/asset.txt"
cat >"$d/zipped.c" <<'EOF'
#include <stdio.h>
int main(void) {
  char b[8] = {0};
  FILE *f = fopen("/zip/asset.txt", "r");
  if (!f || !fgets(b, sizeof(b), f)) return 1;
  fputs(b, stdout);
  return 0;
}
EOF
cat >"$d/args.rsp" <<EOF
-include '$d/inc dir/pre.h'
"-imacros" "$d/inc dir/mac.h"
-isystem $(printf '%s' "$d/sys dir" | sed 's/ /\\ /g') -mtiny
EOF

ok() {
  echo "ok: $*"
}

# check <program> <arch> [output]: check the PE image of an APE (an arm64 one's is Windows on
# ARM64's loader), and run it if it is for this host
check() {
  case $(head -c2 "$1") in
    MZ) "$bin/pecheck" "$1" ;;
  esac
  if [ "$2" = "$host" ]; then
    if [ "$host_os" = Darwin ] && [ "$(head -c4 "$1")" = "$(printf '\177ELF')" ]; then
      [ "$("$bin/ape.macho" "$1")" = "${3:-42}" ]
    else
      [ "$("$1")" = "${3:-42}" ]
    fi
  fi
}

compilers=
[ ! -e "$bin/x86_64-linux-cosmo-gcc" ] || compilers=gcc
[ ! -e "$bin/clang" ] || compilers="$compilers clang"
for comp in $compilers; do
o="$t/build dir/$comp"
mkdir -p "$o"
for a in x86_64 aarch64; do
  case $comp:$compilers in
    clang:gcc*) cc=$bin/$a-unknown-cosmo-clang cxx=$bin/$a-unknown-cosmo-clang++ ;;
    *) cc=$bin/$a-unknown-cosmo-cc cxx=$bin/$a-unknown-cosmo-c++ ;;
  esac

  # compile and link in one call
  "$cc" -include "$d/inc dir/pre.h" -imacros "$d/inc dir/mac.h" -isystem "$d/sys dir" \
    -O2 -o "$o/one $a" "$d/main.c"
  check "$o/one $a" "$a"
  ok "$comp $a: compile and link in one call"

  # separately, with an APE output
  "$cc" -include "$d/inc dir/pre.h" -imacros "$d/inc dir/mac.h" -isystem "$d/sys dir" \
    -c -o "$o/main $a.o" "$d/main.c"
  "$cc" -o "$o/two $a.com" "$o/main $a.o"
  [ -s "$o/two $a.com.dbg" ]
  [ "$(head -c6 "$o/two $a.com")" = MZqFpD ]
  check "$o/two $a.com" "$a"
  ok "$comp $a: compile, then link an APE"

  # a program's debug information zlib-compressed (half the .dbg), which addr2line reads; -gz=none
  # keeps it as it is
  "$cc" -g -c -o "$o/gz $a.o" -include "$d/inc dir/pre.h" -imacros "$d/inc dir/mac.h" \
    -isystem "$d/sys dir" "$d/main.c"
  "$cc" -g -o "$o/gz $a.com" "$o/gz $a.o"
  "$cc" -g -gz=none -o "$o/gz-none $a.com" "$o/gz $a.o"
  "$bin/$a-unknown-cosmo-readelf" -S -W "$o/gz $a.com.dbg" | grep ' \.debug_info ' | grep -q ' C '
  if "$bin/$a-unknown-cosmo-readelf" -S -W "$o/gz-none $a.com.dbg" | grep ' \.debug_info ' |
    grep -q ' C '; then exit 1; fi
  [ "$(wc -c <"$o/gz $a.com.dbg")" -lt "$(wc -c <"$o/gz-none $a.com.dbg")" ]
  main=$("$bin/$a-unknown-cosmo-nm" "$o/gz $a.com.dbg" | awk '$3 == "main" { print $1 }')
  "$bin/$a-unknown-cosmo-addr2line" -e "$o/gz $a.com.dbg" "$main" | grep -q 'main\.c:[0-9]'
  check "$o/gz $a.com" "$a"
  ok "$comp $a: -g links compressed debug information, which addr2line reads; -gz=none doesn't"

  # strip leaves an APE as it is (install -s, cmake --install --strip), and objcopy refuses one:
  # they would keep only its PE file. An ELF still strips.
  for s in "$bin/$a-unknown-cosmo-strip" "$bin/llvm-strip"; do
    [ -e "$s" ] || continue
    cp "$o/two $a.com" "$o/strip $a.com"
    "$s" "$o/strip $a.com"
    cmp "$o/two $a.com" "$o/strip $a.com"
    "$s" -o "$o/strip $a.elf" "$o/two $a.com.dbg"
    [ "$(wc -c <"$o/strip $a.elf")" -lt "$(wc -c <"$o/two $a.com.dbg")" ]
  done
  for s in "$bin/$a-unknown-cosmo-objcopy" "$bin/llvm-objcopy"; do
    [ -e "$s" ] || continue
    if "$s" "$o/two $a.com" "$o/objcopy $a.com" 2>"$o/objcopy $a.err"; then exit 1; fi
    grep -q "Actually Portable Executable" "$o/objcopy $a.err"
  done
  ok "$comp $a: strip and objcopy leave an APE as it is"

  # -r: a partial link, of the objects alone (no startup files or C library)
  printf 'int r1(void) { return 1; }\n' >"$o/r1 $a.c"
  printf 'int r2(void) { return 2; }\n' >"$o/r2 $a.c"
  "$cc" -c -o "$o/r1 $a.o" "$o/r1 $a.c"
  "$cc" -c -o "$o/r2 $a.o" "$o/r2 $a.c"
  "$cc" -r -o "$o/r $a.o" "$o/r1 $a.o" "$o/r2 $a.o"
  "$bin/$a-unknown-cosmo-nm" "$o/r $a.o" >"$o/r $a.txt"
  grep -q ' T r1$' "$o/r $a.txt" && grep -q ' T r2$' "$o/r $a.txt"
  if grep -qwE '_start|main|exit' "$o/r $a.txt"; then exit 1; fi
  ok "$comp $a: -r links the objects alone"

  # the bundle's libraries, for each target, in a native package too: by name, and pkg-config's
  printf '#include <curl/curl.h>\n#include <stdio.h>\n#include <zlib.h>\n%s\n' \
    'int main(void) { printf("%d\n", 40 + !!zlibVersion() + !!curl_version()); }' >"$o/libs $a.c"
  "$cc" -o "$o/libs $a.com" "$o/libs $a.c" -lcurl -lssl -lcrypto -lzstd -lz
  check "$o/libs $a.com" "$a"
  "$bin/$a-unknown-cosmo-pkg-config" --exists zlib libcurl openssl sqlite3 libffi
  ok "$comp $a: the bundle's libraries"

  # -pthread links quietly: threads are part of the C library
  "$cc" -pthread -o "$o/pthread $a.com" "$o/main $a.o" 2>"$o/pthread $a.err"
  [ ! -s "$o/pthread $a.err" ]
  ok "$comp $a: -pthread"

  # --coverage links the profile runtime, and the program writes its .gcda, which llvm-cov (or
  # GCC's gcov) reads
  "$cc" --coverage -include "$d/inc dir/pre.h" -imacros "$d/inc dir/mac.h" -isystem "$d/sys dir" \
    -c -o "$o/cov $a.o" "$d/main.c"
  "$cc" --coverage -o "$o/cov $a.com" "$o/cov $a.o"
  if [ "$a" = "$host" ]; then
    check "$o/cov $a.com" "$a"
    [ -s "$o/cov $a.gcda" ]
    if [ "$comp" = gcc ]; then
      (cd "$o" && "$bin/$a-linux-cosmo-gcov" -o "cov $a.o" "$d/main.c" >/dev/null)
    else
      (cd "$o" && "$bin/llvm-cov" gcov -o "cov $a.o" "$d/main.c" >/dev/null)
    fi
  fi
  ok "$comp $a: --coverage"

  # C++, with LTO
  "$cxx" -include "$d/inc dir/pre.h" -imacros "$d/inc dir/mac.h" -isystem "$d/sys dir" \
    -Os -flto -o "$o/cxx $a.com" "$d/main.cc"
  check "$o/cxx $a.com" "$a"
  ok "$comp $a: C++ with LTO"

  # ThinLTO, with code generation in parallel in the linker: the TLS code and the thread pointer
  # must survive LLVM code generation in lld. GCC's LTO likewise, in parallel partitions
  # (lto-wrapper's make)
  case $comp in
    gcc) lto=-flto=4 ltolink="-flto=4 -flto-partition=max" ;;
    *) lto=-flto=thin ltolink="-flto=thin -Wl,--thinlto-jobs=4" ;;
  esac
  for n in 1 2 3; do
    printf '__attribute__((noinline)) int f%d(int x) { return x + %d; }\n' $n $n >"$d/part$n.c"
    "$cc" -O2 $lto -c -o "$o/part$n $a.o" "$d/part$n.c"
  done
  cat >"$d/parts.c" <<'EOF'
#include <stdio.h>
_Thread_local int t = 3;
int f1(int), f2(int), f3(int);
int main(int argc, char **argv) { printf("%d\n", f1(argc) + f2(argc) + f3(t - 2)); }
EOF
  "$cc" -O2 $lto -c -o "$o/parts $a.o" "$d/parts.c"
  "$cc" -O2 $ltolink -o "$o/parts $a.com" \
    "$o/parts $a.o" "$o/part1 $a.o" "$o/part2 $a.o" "$o/part3 $a.o"
  check "$o/parts $a.com" "$a" 9
  ok "$comp $a: LTO link with parallel code generation, and TLS"

  # LTO objects link without -flto too, through GCC's LTO plugin, which ld runs for every link
  # (binutils 0003 keeps its cost low): from an archive that -l finds, a thin one, and one that
  # only the linker's flags name
  if [ "$comp" = gcc ]; then
    "$bin/$a-unknown-cosmo-ar" rcs "$o/libparts$a.a" "$o/part1 $a.o" "$o/part2 $a.o" \
      "$o/part3 $a.o"
    "$cc" -O2 -o "$o/parts-l $a.com" "$o/parts $a.o" -L"$o" -lparts$a
    check "$o/parts-l $a.com" "$a" 9
    "$bin/$a-unknown-cosmo-ar" rcsT "$o/libthin$a.a" "$o/part1 $a.o" "$o/part2 $a.o" \
      "$o/part3 $a.o"
    "$cc" -O2 -o "$o/parts-thin $a.com" "$o/parts $a.o" -L"$o" -lthin$a
    check "$o/parts-thin $a.com" "$a" 9
    "$cc" -O2 -o "$o/parts-wl $a.com" "$o/parts $a.o" "-Wl,$o/libparts$a.a"
    check "$o/parts-wl $a.com" "$a" 9
    ok "$comp $a: LTO objects without -flto, from archives"
  fi

  # a failed ThinLTO code generation (an instruction the target doesn't know, in inline asm, as
  # configure tests try) leaves nothing in lld's cache, from which the same link again would
  # succeed without it (llvm 0019)
  if [ "$comp" = clang ]; then
    printf 'int main(void) { __asm__ volatile("fmove.l %%fpcr,%%d0"); }\n' >"$d/badasm.c"
    "$cc" -O2 -flto=thin -c -o "$o/badasm $a.o" "$d/badasm.c"
    for n in 1 2; do
      if "$cc" -O2 -flto=thin "-Wl,--thinlto-cache-dir=$o/ltocache $a" -o "$o/badasm $a.com" \
          "$o/badasm $a.o"; then
        exit 1
      fi
    done
    ok "$comp $a: a failed ThinLTO codegen leaves nothing in the cache"
  fi

  # case labels that are constants only at run time (gcc 0001, llvm 0002)
  for opt in -O0 -O2; do
    "$cxx" $opt -o "$o/casesxx$opt $a.com" "$d/cases.cc"
    check "$o/casesxx$opt $a.com" "$a"
    "$cc" $opt -std=c2y -o "$o/cases$opt $a.com" "$d/cases.c"
    check "$o/cases$opt $a.com" "$a"
  done
  ok "$comp $a: run-time constants as case labels, around a switch, in C++, with labeled breaks"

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
  ok "$comp $a: section names with blanks, commas, quotes and comment characters"

  # double quotes reach the compiler, also from sh -c with \" in its command, as ninja starts
  # one. Windows serializes arguments into a command line.
  "$cc" '-DX="1"' -DY -E -dM - </dev/null >"$o/defines $a"
  sh -c '"$0" -DZ=\"2\" -DW -E -dM - </dev/null' "$cc" >>"$o/defines $a"
  for m in '#define X "1"' '#define Y 1' '#define Z "2"' '#define W 1'; do
    grep -qxF "$m" "$o/defines $a"
  done
  ok "$comp $a: arguments with double quotes"

  # -c without -o writes main.o into the current directory
  (cd "$o" && "$cc" @"$d/args.rsp" -c "$d/main.c" && [ -s main.o ] && rm main.o)
  ok "$comp $a: -c without -o, flags with spaces in a response file"

  # the response file for the whole link
  "$cc" @"$d/args.rsp" -o "$o/rsp $a.com" "$d/main.c"
  check "$o/rsp $a.com" "$a"
  ok "$comp $a: link through a response file"

  # a section after .data
  "$cc" -o "$o/orphan $a.com" "$d/orphan.c"
  check "$o/orphan $a.com" "$a" 2
  ok "$comp $a: section after .data"

  # The toolchain must zero every byte of a union initialized with {0}.
  "$cc" -O2 -o "$o/unions $a.com" "$d/unions.c"
  check "$o/unions $a.com" "$a" 0
  ok "$comp $a: {0} zeroes whole unions"

  # the libc's vendored intrinsic headers must be the compiler's: GCC 14's call builtins that
  # GCC 16 lacks
  case $a in
    x86_64) printf '%s\n' '#include <immintrin.h>' \
      '__attribute__((target("avx2"))) int f(int x) {' \
      '  __m256i v = _mm256_set1_epi32(x); return _mm256_extract_epi32(_mm256_add_epi32(v, v), 0);' \
      '}' >"$o/intrin $a.c" ;;
    *) printf '%s\n' '#include <arm_neon.h>' \
      'int f(int x) { int32x4_t v = vdupq_n_s32(x); return vgetq_lane_s32(vaddq_s32(v, v), 0); }' \
      'bfloat16x4_t g(bfloat16x8_t v) { return vget_low_bf16(v); }' >"$o/intrin $a.c" ;;
  esac
  "$cc" -O2 -c -o "$o/intrin $a.o" "$o/intrin $a.c"
  ok "$comp $a: intrinsics"

  # what the bundle lacks fails at once, saying why: -mdbg's debug C library, and
  # AddressSanitizer's runtime ("if": set -e doesn't stop at a successful "! cmd")
  if "$cc" -mdbg -o "$o/dbg $a" "$d/main.c" 2>"$o/dbg $a.err"; then exit 1; fi
  grep -q "no debug build of the C library" "$o/dbg $a.err"
  if "$cc" -fsanitize=undefined,address -o "$o/asan $a" "$d/main.c" 2>"$o/asan $a.err"; then
    exit 1
  fi
  grep -q "AddressSanitizer isn't supported" "$o/asan $a.err"
  ok "$comp $a: -mdbg and AddressSanitizer fail at once"

  # -arch, as Apple's compilers (and CMake on macOS) spell the target: the generic name builds
  # for it, an APE by default; a per-architecture name takes only its own
  case $comp:$compilers in
    clang:gcc*) gen=$bin/clang ;;
    *) gen=$bin/cc ;;
  esac
  case $a in x86_64) mine=x86_64 other=arm64 ;; *) mine=arm64 other=x86_64 ;; esac
  "$gen" -arch "$mine" -o "$o/arch $a" "$d/main.c" -include "$d/inc dir/pre.h" \
    -imacros "$d/inc dir/mac.h" -isystem "$d/sys dir"
  [ "$(head -c6 "$o/arch $a")" = MZqFpD ]
  check "$o/arch $a" "$a"
  "$cc" -arch "$mine" -arch "$a" -c -o "$o/arch $a.o" "$d/main.c" -include "$d/inc dir/pre.h" \
    -imacros "$d/inc dir/mac.h" -isystem "$d/sys dir"
  if "$cc" -arch "$other" -c -o "$o/arch other $a.o" "$d/main.c" 2>/dev/null; then exit 1; fi
  if "$gen" -arch i386 -c -o "$o/arch i386 $a.o" "$d/main.c" 2>/dev/null; then exit 1; fi
  ok "$comp $a: -arch"

  # -E alone leaves normalize.inc out, as upstream's cosmocross did: build systems read its
  # output as text, which its typedefs broke (gnulib's configure, dash's mkbuiltins). A compile
  # includes it, also -save-temps', whose preprocessed file then compiles without it.
  if "$cc" -E - </dev/null | grep -q typedef; then exit 1; fi
  "$cc" -include "$d/inc dir/pre.h" -imacros "$d/inc dir/mac.h" -isystem "$d/sys dir" \
    -save-temps=obj -o "$o/temps $a.com" "$d/main.c"
  check "$o/temps $a.com" "$a"
  ok "$comp $a: -E without normalize.inc, and -save-temps"

  # -mtiny: its C library is built without the x87, so long double is a double on x86-64
  case $a in x86_64) mant=53 ld='%.0Lf\n' v=x ;; *) mant=113 ld='%d\n' v='(int)x' ;; esac
  printf '%s\n' '#include <float.h>' '#include <stdio.h>' \
    "_Static_assert(LDBL_MANT_DIG == $mant, \"long double\");" \
    "long double x = 42; int main(void) { printf(\"$ld\", $v); }" >"$o/ld $a.c"
  "$cc" -mtiny -O2 -o "$o/ld $a.com" "$o/ld $a.c"
  check "$o/ld $a.com" "$a"
  ok "$comp $a: -mtiny's long double"

  # OpenMP: the C library's runtime (GCC's -fopenmp reads an empty libgomp.spec)
  printf '%s\n' '#include <omp.h>' '#include <stdio.h>' \
    'int main(void) { int n = 0;' '#pragma omp parallel reduction(+:n)' '  n++;' \
    '  printf("%d\n", n > 0 ? 42 : 0); return n < 1; }' >"$o/omp $a.c"
  "$cc" -fopenmp -O2 -o "$o/omp $a.com" "$o/omp $a.c"
  check "$o/omp $a.com" "$a"
  ok "$comp $a: -fopenmp"

  # the compilers' own code is right, before any fixupobj: TLS through cosmo's thread pointer
  # (the __cosmo_tp_xN accessors on aarch64, the __get_tls helpers on x86-64), and GCC's nested
  # functions, whose static chain must not be x18, which macOS and Windows keep (called
  # directly: a trampoline, for a nested function's address, would need an executable stack)
  printf '%s\n' '#include <stdio.h>' '_Thread_local int tv = 40;' 'int *tvp(void) { return &tv; }' \
    '#ifdef __clang__' 'int nested(int k) { return k; }' '#else' \
    'int nested(int k) { __attribute__((noinline)) int in(int x) { return x + k; }' \
    '  return in(0); }' '#endif' \
    'int main(void) { printf("%d\n", *tvp() + nested(2)); }' >"$o/tls $a.c"
  "$cc" -O2 -S -o "$o/tls $a.s" "$o/tls $a.c"
  if [ "$a" = aarch64 ]; then
    ! grep -q tpidr_el0 "$o/tls $a.s"
    grep -Eq 'bl[[:space:]]+__cosmo_tp_x[0-9]+' "$o/tls $a.s"
    ! grep -qwE 'x18|w18' "$o/tls $a.s"
  else
    ! grep -q '%fs:' "$o/tls $a.s"
  fi
  "$cc" -O2 -o "$o/tls $a.com" "$o/tls $a.c"
  check "$o/tls $a.com" "$a"
  ok "$comp $a: TLS and nested functions, as the compiler emits them"

  # zip assets: the program finds its own, as an APE and as an ELF
  (cd "$d" && "$bin/zipobj" -a "$a" -o "$o/asset $a.zip.o" asset.txt)
  "$cc" -O2 -o "$o/zipped $a.com" "$d/zipped.c" "$o/asset $a.zip.o"
  check "$o/zipped $a.com" "$a"
  "$cc" -O2 -o "$o/zipped $a.elf" "$d/zipped.c" "$o/asset $a.zip.o"
  [ "$a" != "$host" ] || [ "$host_os" != Linux ] || [ "$("$o/zipped $a.elf")" = 42 ]
  ok "$comp $a: zip assets, in an APE and an ELF"

  if [ "$comp" = gcc ]; then
    # -x none: by the file names, and C++ by the command's name
    "$cxx" -include "$d/inc dir/pre.h" -imacros "$d/inc dir/mac.h" -isystem "$d/sys dir" \
      -x none -o "$o/xnone $a.com" "$d/main.cc"
    check "$o/xnone $a.com" "$a"
    # -nostartfiles: the program's own _start, and no crt.o, which would need a main; x86-64's
    # APE header needs crt.o, so the driver refuses it there
    printf 'void _start(void) { for (;;); }\n' >"$o/start $a.c"
    if [ "$a" = aarch64 ]; then
      "$cc" -nostartfiles -o "$o/start $a" "$o/start $a.c"
      if "$bin/$a-unknown-cosmo-nm" "$o/start $a" | grep -q ' main$'; then exit 1; fi
    elif "$cc" -nostartfiles -o "$o/start $a" "$o/start $a.c" 2>"$o/start $a.err"; then
      exit 1
    else
      grep -q "nostartfiles isn't supported for x86-64" "$o/start $a.err"
    fi
    ok "$comp $a: -x none, -nostartfiles"
  fi
  # questions
  # (GCC's configured target, clang's normalized triple)
  if [ "$comp" = gcc ]; then
    [ "$("$cc" -dumpmachine)" = "$a-linux-cosmo" ]
  else
    [ "$("$cc" -dumpmachine)" = "$a-unknown-linux-cosmo" ]
  fi
  if [ "$comp" = gcc ]; then
    [ "$("$cc" -dumpversion)" = "$("$bin/$a-linux-cosmo-gcc" -dumpversion)" ]
  else
    [ "$("$cc" -dumpversion)" = "$("$bin/clang" -dumpversion)" ]
  fi
  [ -f "$("$cc" -print-file-name=libcosmo.a)" ]
  "$cc" --version >/dev/null
  "$cc" -v 2>/dev/null
  ok "$comp $a: -dumpmachine, -dumpversion, -print-file-name, --version, -v"
done
case $comp:$compilers in
  clang:gcc*) sh "$(dirname "$0")/llvm/target.sh" "$tc" clang ;;
  *) sh "$(dirname "$0")/llvm/target.sh" "$tc" ;;
esac
ok "$comp: run-time constants and the thread pointer"
done
o="$t/build dir"

# the fat driver, fatcosmocc and fatcosmoc++, from the same paths: objects beside .aarch64/ ones,
# then one APE
"$bin/fatcosmocc" -include "$d/inc dir/pre.h" -imacros "$d/inc dir/mac.h" -isystem "$d/sys dir" \
  -MD -MF "$o/fat main.d" -c -o "$o/fat main.o" "$d/main.c"
[ -s "$o/.aarch64/fat main.o" ] && [ -s "$o/.aarch64/fat main.d" ]
"$bin/fatcosmocc" -o "$o/fat.com" "$o/fat main.o"
[ -s "$o/fat.com.dbg" ] && [ -s "$o/fat.aarch64.elf" ]
"$bin/pecheck" "$o/fat.com"
[ "$("$o/fat.com")" = 42 ]
"$bin/fatcosmoc++" -include "$d/inc dir/pre.h" -imacros "$d/inc dir/mac.h" -isystem "$d/sys dir" \
  -Os -o "$o/fat cxx.com" "$d/main.cc"
[ "$("$o/fat cxx.com")" = 42 ]
ok "fat: fatcosmocc objects, link and run, fatcosmoc++"
# the other compiler, where the toolchain has both
case $compilers in
  "gcc clang")
    "$bin/fatcosmocc" -mclang -include "$d/inc dir/pre.h" -imacros "$d/inc dir/mac.h" \
      -isystem "$d/sys dir" -O2 -o "$o/fat clang.com" "$d/main.c"
    [ "$("$o/fat clang.com")" = 42 ]
    "$bin/x86_64-unknown-cosmo-cc" -mclang -dumpversion >"$o/v"
    [ "$(cat "$o/v")" = "$("$bin/clang" -dumpversion)" ]
    # cc -mclang runs clang's generic name, which makes an APE too
    "$bin/cc" -mclang -o "$o/generic clang" "$d/main.c" -include "$d/inc dir/pre.h" \
      -imacros "$d/inc dir/mac.h" -isystem "$d/sys dir"
    [ "$(head -c6 "$o/generic clang")" = MZqFpD ] && [ -s "$o/generic clang.dbg" ]
    ok "fat: fatcosmocc -mclang, and -mclang for GCC's driver" ;;
esac

# A library from fatcosmocc and cosmoar, linked by -l after the inputs (GCC's order), from paths
# with spaces. The dependency file lists both architectures' headers, so that make and ninja
# rebuild both objects when either changes.
printf '#ifdef __aarch64__\n#include "arm.h"\n#else\n#include "x86.h"\n#endif\nint lib42(void) { return V; }\n' \
  >"$d/lib.c"
printf '#define V 42\n' >"$d/inc dir/arm.h"
printf '#define V 42\n' >"$d/inc dir/x86.h"
"$bin/fatcosmocc" -I"$d/inc dir" -MMD -MP -c -o "$o/fat lib.o" "$d/lib.c"
grep -q 'arm\.h' "$o/fat lib.d" && grep -q 'x86\.h' "$o/fat lib.d"
"$bin/cosmoar" rcs "$o/libfat42.a" "$o/fat lib.o"
[ -s "$o/.aarch64/libfat42.a" ]
"$bin/cosmoranlib" "$o/libfat42.a"
printf '#include <stdio.h>\nint lib42(void);\nint main(void) { printf("%%d\\n", lib42()); }\n' \
  >"$d/uselib.c"
"$bin/fatcosmocc" -o "$o/uselib.com" "$d/uselib.c" -L"$o" -lfat42
[ "$("$o/uselib.com")" = 42 ]
ok "fat: cosmoar, -l after the inputs, both architectures' dependencies"
