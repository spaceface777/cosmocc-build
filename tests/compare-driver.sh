#!/bin/sh
# compare-driver.sh <old cosmocross script> <new cosmocross program>
#
# Runs one command matrix through the old per-architecture driver script and the compiled
# driver, in a fake toolchain whose programs only log their arguments, and compares the
# commands that each driver starts. Cases in EXPECTED_DIFFERENT must differ (NOTES.md says
# why); every other case must start the same commands with the same arguments.
#
# The old script is upstream's tool/cosmocc/bin/cosmocross with patches 0003 and 0011 of
# commit ddcceeb (before the compiled driver replaced it).
set -eu

[ $# -eq 2 ] || { echo "usage: $0 <old cosmocross script> <new cosmocross program>" >&2; exit 2; }
old=$(cd "$(dirname "$1")" && pwd)/$(basename "$1")
new=$(cd "$(dirname "$2")" && pwd)/$(basename "$2")

# intended differences, by case name
EXPECTED_DIFFERENT="
compile-no-o           fixupobj also fixes the object that -c writes without -o
compile-two-no-o       the same, for each object
link-no-o              fixupobj also fixes a.out
q-version              --version: gcc's answer, not a fixed banner
q-dumpversion          -dumpversion: gcc's answer, not 14.1.0
q-v                    -v alone: gcc -v with the target flags, exit status 0
q-dumpmachine          -dumpmachine: no CRT or libraries on the command line
q-print-libgcc         -print-libgcc-file-name: answered instead of no input files
q-print-file-name      -print-file-name=: answered instead of no input files
q-ld-version           -Wl,--version: a query, with the link flags but no -include or CRT
pch-o                  a header with -o is a precompiled header (the -o value isn't an input)
x-none                 -x none resets the language (a header is then a precompiled header)
rsp-compile            @file: driver flags inside it are seen (the script passed it on unread)
rsp-link               @file: -o, -s and -mtiny inside it are seen
"

t=$(mktemp -d)
trap 'rm -rf "$t"' EXIT
root=$t/root  # the old script fails if the path has a space
mkdir -p "$root/bin" "$root/posix/bin" "$root/include" "$root/x86_64-linux-cosmo/lib" \
  "$root/aarch64-linux-cosmo/lib"
log=$t/log
export STUBLOG="$log"

# every program the drivers start logs its name and arguments, and creates the file
# after -o (or objcopy's last argument)
cat >"$t/stub" <<'EOF'
#!/bin/sh
{
  printf '%s' "${0##*/}"
  for a; do printf ' [%s]' "$a"; done
  printf '\n'
  case ${0##*/} in *-gcc|*-g++) printf 'PATH0 [%s]\n' "${PATH%%:*}" ;; esac
  for a; do
    case $a in @*) [ ! -f "${a#@}" ] || sed 's/^/  @ /' "${a#@}" ;; esac
  done
} >>"$STUBLOG"
out=
prev=
for a; do
  [ "$prev" != -o ] || out=$a
  case $a in -o?*) out=${a#-o} ;; esac
  prev=$a
done
case ${0##*/} in *-objcopy) out=$a ;; esac
[ -z "$out" ] || : >"$out"
EOF
chmod +x "$t/stub"
for a in x86_64 aarch64; do
  for x in gcc g++ objcopy strip; do
    cp "$t/stub" "$root/bin/$a-linux-cosmo-$x"
  done
  ln -s cosmocross "$root/bin/$a-unknown-cosmo-cc"
  ln -s cosmocross "$root/bin/$a-unknown-cosmo-c++"
done
for x in tlscc fixupobj zipcopy; do
  cp "$t/stub" "$root/bin/$x"
done

# name|program|arguments (one per line, | separates); runs in a fresh directory
cases='compile|cc|-c|a.c|-o|a.o
compile-no-o|cc|-c|a.c
compile-two-no-o|cc|-c|a.c|b.c
compile-O2|cc|-O2|-c|a.c|-o|a.o
compile-O3|cc|-O3|-c|a.c|-o|a.o
compile-Os-tiny|cc|-Os|-mtiny|-c|a.c|-o|a.o
compile-tiny|cc|-mtiny|-c|a.c|-o|a.o
compile-dbg|cc|-mdbg|-c|a.c|-o|a.o
compile-sysv|cc|-msysv|-c|a.c|-o|a.o
compile-optlinux|cc|-moptlinux|-c|a.c|-o|a.o
compile-tinylinux|cc|-mtinylinux|-c|a.c|-o|a.o
compile-joined-o|cc|-c|a.c|-oa.o
compile-include|cc|-include|h.h|-imacros|h.h|-isystem|inc dir|-I|inc dir|-c|a.c|-o|a b.o
compile-spaced-source|cc|-c|src dir/a.c|-o|obj dir/a.o
compile-cosmo|cc|-mcosmo|-c|a.c|-o|a.o
compile-drops|cc|-fPIC|-fpic|-fpie|-pie|-m64|-static-libgcc|-static-libstdc++|-c|a.c|-o|a.o
compile-omit-fp|cc|-fomit-frame-pointer|-c|a.c|-o|a.o
compile-fastmath|cc|-ffast-math|-c|a.c|-o|a.o
compile-x-cxx|cc|-x|c++|-c|b.cc|-o|b.o
compile-xc|c++|-xc|-c|a.c|-o|a.o
x-none|cc|-x|c|-x|none|h.h
compile-cxx|c++|-c|b.cc|-o|b.o
asm|cc|-S|a.c|-o|a.s
asm-tinylinux|cc|-mtinylinux|-S|a.c|-o|a.s
cpp|cc|-E|a.c
cpp-M|cc|-M|a.c
cpp-MM|cc|-MM|a.c
cpp-dM|cc|-dM|-E|-
link|cc|a.c|-o|prog
link-no-o|cc|a.c
link-com|cc|a.c|-o|prog.com
link-exe|cc|a.c|-o|prog.exe
link-s|cc|-s|a.c|-o|prog
link-s-com|cc|-s|a.c|-o|prog.com
link-cxx|c++|b.cc|-o|prog
link-gcov|cc|-fprofile-generate|a.c|-o|prog
link-gcov-dir|cc|-fprofile-generate=pgo|a.c|-o|prog
link-coverage|c++|--coverage|b.cc|-o|prog
link-fastmath|cc|-ffast-math|-O2|a.c|-o|prog
link-tiny|cc|-mtiny|-Os|a.c|-o|prog.com
link-r|cc|-r|a.o|-o|r.o
link-compile|cc|-include|h.h|a.c|-o|prog
pch|cc|h.h
pch-x|cc|-x|c-header|h.h|-o|h.gch
pch-o|cc|h.h|-o|h.h.gch
verbose-compile|cc|-v|-c|a.c|-o|a.o
q-version|cc|--version
q-dumpversion|cc|-dumpversion
q-v|cc|-v
q-dumpmachine|cc|-dumpmachine
q-print-libgcc|cc|-print-libgcc-file-name
q-print-file-name|cc|-print-file-name=libcosmo.a
q-ld-version|cc|-Wl,--version
no-input|cc|-O2
shared|cc|-shared|a.c|-o|a.so
rsp-compile|cc|@rsp
rsp-link|cc|@rsp|a.c'

run() {  # run <driver file> <arch> <case line>: append the case's log to $log
  driver=$1 arch=$2 line=$3
  cp "$driver" "$root/bin/cosmocross"
  chmod +x "$root/bin/cosmocross"
  rm -rf "$t/w"
  mkdir -p "$t/w/src dir" "$t/w/obj dir" "$t/w/inc dir"
  printf 'int x;\n' >"$t/w/a.c"
  printf 'int y;\n' >"$t/w/b.c"
  : >"$t/w/a.o"  # as if gcc had written them
  : >"$t/w/b.o"
  : >"$t/w/a.out"
  cp "$t/w/a.c" "$t/w/b.cc"
  cp "$t/w/a.c" "$t/w/src dir/a.c"
  printf '#define H 1\n' >"$t/w/h.h"
  printf -- "-c '-mtiny' -o 'r s.o' a.c\n" >"$t/w/rsp"
  case $line in rsp-link*) printf -- '-mtiny -s -o prog.com\n' >"$t/w/rsp" ;; esac
  name=${line%%|*}
  line=${line#*|}
  prog=$arch-unknown-cosmo-${line%%|*}
  line=${line#*|}
  set --
  while :; do
    case $line in
      *'|'*) set -- "$@" "${line%%|*}"; line=${line#*|} ;;
      *) set -- "$@" "$line"; break ;;
    esac
  done
  echo "== $name ($arch)" >>"$log"
  rc=0
  (cd "$t/w" && "$root/bin/$prog" "$@") >>"$log" 2>&1 </dev/null || rc=$?
  echo "exit $rc" >>"$log"
  # a response file the driver wrote has a random name and is gone: show its contents
  sed -e 's/@[^ ]*cosmocross-[A-Za-z0-9]*\]/@RSP]/' -e "s|$t|T|g" "$log" >"$log.tmp"
  mv "$log.tmp" "$log"
}

for a in x86_64 aarch64; do
  echo "$cases" | while IFS= read -r c; do
    name=${c%%|*}
    : >"$log"; run "$old" "$a" "$c"; mv "$log" "$t/old"
    : >"$log"; run "$new" "$a" "$c"; mv "$log" "$t/new"
    expected=same
    case "$EXPECTED_DIFFERENT" in *"
$name "*) expected=different ;; esac
    if cmp -s "$t/old" "$t/new"; then
      result=same
    else
      result=different
    fi
    if [ "$result" = "$expected" ]; then
      echo "ok   $name ($a): $result"
    else
      echo "FAIL $name ($a): $result, expected $expected"
      diff -u "$t/old" "$t/new" || :
      echo fail >>"$t/failed"
    fi
    if [ "$result" = different ] && [ -n "${VERBOSE:-}" ]; then
      diff -u "$t/old" "$t/new" || :
    fi
  done
done
if [ -e "$t/failed" ]; then
  echo "compare-driver: $(wc -l <"$t/failed") unexpected result(s)" >&2
  exit 1
fi
echo "compare-driver: all cases as expected"
