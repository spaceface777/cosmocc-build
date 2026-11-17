#!/bin/sh
# Reproducer for 0002-give-drive-letter-paths-one-spelling-on-windows.patch.
#
#   sh test-drive-paths.sh <dir> <cmake> <ninja> <gcc> <ar>
#
# <dir> is a work directory, in the C library's spelling (/D/x on Windows). <gcc> and
# <ar> are a compiler and archiver that run on this host, for example cosmocc's
# bin/x86_64-linux-cosmo-gcc and -ar: the test project builds a static library only,
# so it needs no C library.
#
# Run it with the bundle's sh. On Windows (or Wine) it configures and builds one small
# project with the source directory given as D:/x, as D:\x (the C library converts a whole
# argument of that form, so it also passes -SD:\x, which only CMake converts), through the
# current directory, as a drive-relative D:x, and with spaces. Each build tree must contain
# only the C library's spelling (/D/x, or /x on the system drive), one header must reach
# the build through two spellings and be one file, and a second Ninja run must do no work.
# First it runs a script (cmake -P) with the commands that take a path and with -D values.
# Set UNC=//server/share/path to a UNC name of <dir> to test UNC paths in the script, and
# UNC_BUILD=1 to configure and build there too.
# Set SCRIPT_ONLY=1 to stop after the script: under Wine 10, a build never ends, because
# dash's fork() and exec() never give the reader of a pipe its end-of-file (NOTES.md).
# On other systems, D:/x is a relative path, and the test checks that nothing converts it.
#
# The script uses no command substitution of external commands and no pipes: under
# Wine, dash then waits forever (NOTES.md, "POSIX userland").
set -eu

[ $# -eq 5 ] || { echo "usage: $0 <dir> <cmake> <ninja> <gcc> <ar>" >&2; exit 2; }
mkdir -p "$1"
cd "$1"
W=$PWD
CMAKE=$2 NINJA=$3 CC=$4 AR=$5
T=$W/.tmp
fails=0

ok() { echo "ok: $*"; }
fail() { echo "FAIL: $*"; fails=$((fails + 1)); }

# count <file> <grep args...>: N=the number of matching lines
count() {
  f=$1
  shift
  grep -c "$@" "$f" >"$T" || true
  read -r N <"$T"
}

# win <dir>: WIN=the Windows spelling (D:/x) of a directory in the C library's spelling
win() {
  case $1 in
    /[A-Za-z]|/[A-Za-z]/*) d=${1#/}; WIN="${d%%/*}:/${d#?/}" ;;
    *) WIN="${SYSTEMDRIVE:-C:}$1" ;;
  esac
}

# backslash <path>: BS=<path> with backslashes
backslash() {
  BS= r=$1
  while :; do
    case $r in
      */*) BS="$BS${r%%/*}\\"; r=${r#*/} ;;
      *) BS="$BS$r"; break ;;
    esac
  done
}

# project <dir>: write the test project
project() {
  mkdir -p "$1/inc"
  cat >"$1/CMakeLists.txt" <<'EOF'
cmake_minimum_required(VERSION 3.20)
project(drivepaths C)
# gen.h.in arrives as an untyped -D value, so only DEPENDS makes it a path.
add_custom_command(OUTPUT gen.h
  COMMAND "${CMAKE_COMMAND}" -E copy "${GEN_IN}" gen.h DEPENDS "${GEN_IN}")
add_library(t STATIC a.c ${EXTRA_SRC} gen.h)
# inc twice: once relative, once as EXTRA_INC in another spelling
target_include_directories(t PRIVATE inc ${EXTRA_INC} "${CMAKE_CURRENT_BINARY_DIR}")
# A command that starts with an absolute program path and has a colon (see check)
add_custom_command(OUTPUT colon.txt
  COMMAND "${CMAKE_COMMAND}" -DV=x:y -P "${CMAKE_CURRENT_SOURCE_DIR}/write.cmake")
add_custom_target(colon DEPENDS colon.txt)
EOF
  printf 'file(WRITE colon.txt "${V}")\n' >"$1/write.cmake"
  printf '#include "x.h"\n#include "gen.h"\nint a(void) { return X + G; }\n' >"$1/a.c"
  printf '#include "x.h"\nint b(void) { return X; }\n' >"$1/b.c"
  printf '#define X 1\n' >"$1/inc/x.h"
  printf '#define G 2\n' >"$1/gen.h.in"
}

# build <name> <source spelling> <cmake args...>: configure and build into $W/<name> from
# the current directory, with the untyped, FILEPATH and PATH values in <source spelling>
build() {
  n=$1 s=$2
  shift 2
  log=$W/$n.log
  # CMAKE_SYSTEM_NAME as cosmocc toolchain files set it: on Windows, CMake would otherwise
  # load its Windows-GNU platform files.
  if ! "$CMAKE" "$@" -G Ninja -DCMAKE_MAKE_PROGRAM="$NINJA" -DCMAKE_C_COMPILER="$CC" \
       -DCMAKE_SYSTEM_NAME=Linux \
       -DCMAKE_AR="$AR" -DCMAKE_TRY_COMPILE_TARGET_TYPE=STATIC_LIBRARY \
       -DCMAKE_EXPORT_COMPILE_COMMANDS=ON -DGEN_IN="${GEN:-$s}/gen.h.in" \
       -DEXTRA_SRC:FILEPATH="$s/b.c" -DEXTRA_INC:PATH="$s/inc" >"$log" 2>&1 ||
     ! "$NINJA" -C "$W/$n" >>"$log" 2>&1; then
    fail "$n: configure or build failed, see $log"
    return 1
  fi
  "$NINJA" -C "$W/$n" >"$T" 2>&1 || true
  if grep -q 'no work to do' "$T"; then
    ok "$n: a second ninja run does no work"
  else
    fail "$n: a second ninja run does work"
    cat "$T"
  fi
}

# check <name> <source dir>: the build tree spells every path the C library's way
check() {
  b=$W/$1
  # a drive letter that does not end a word ("http://" has none)
  if grep -arlE '(^|[^A-Za-z0-9_])[A-Za-z]:[/\\]' "$b" >"$T"; then
    fail "$1: drive-letter spellings in:"
    cat "$T"
  else
    ok "$1: no drive-letter spellings in the build tree"
  fi
  for f in build.ninja compile_commands.json CMakeCache.txt; do
    if grep -qF "$2/a.c" "$b/$f"; then ok "$1: $f names $2/a.c"; else fail "$1: $f lacks $2/a.c"; fi
  done
  # inc arrived as "inc" and as EXTRA_INC: one include directory, one header in the deps
  if grep -qF -- "-I$2/inc -I$2/inc" "$b/build.ninja"; then
    fail "$1: the include directory twice"
  else
    ok "$1: the include directory once"
  fi
  "$NINJA" -C "$b" -t deps >"$T.deps"
  count "$T.deps" -xF "    $2/inc/x.h"
  [ "$N" -eq 2 ] && ok "$1: a.o and b.o depend on $2/inc/x.h" ||
    fail "$1: $N dependencies on $2/inc/x.h"
  # Known failure on Windows while CMake's own path is /D/...: the libc's mkntcmdline()
  # rewrites the whole "sh -c" command as a path list (':' to ';'), so the shell runs
  # "cmake -DV=x" and "y". Not counted until the libc keeps a cosmo child's arguments.
  if "$NINJA" -C "$b" colon >"$T" 2>&1 && grep -qx 'x:y' "$b/colon.txt"; then
    ok "$1: a /D/... command keeps its colon"
  else
    echo "known failure: $1: a /D/... command lost its colon (libc mkntcmdline)"
  fi
}

uname -s >"$T"
read -r os <"$T"
case $os in
  Windows*) ;;
  *)
    # D:/x is relative here: the source tree is ./D:/src, and nothing converts it.
    project "$W/D:/src"
    if build linux "$W/D:/src" -S D:/src -B linux; then
      grep -qxF "CMAKE_HOME_DIRECTORY:INTERNAL=$W/D:/src" "$W/linux/CMakeCache.txt" &&
        ok "linux: -S D:/src is $W/D:/src" || fail "linux: -S D:/src was converted"
      # Ninja escapes the colon.
      grep -qF 'D$:/src/a.c' "$W/linux/build.ninja" &&
        ok "linux: build.ninja names D:/src/a.c" || fail "linux: build.ninja lacks D:/src/a.c"
    fi
    # upstream's results on Unix: KWSys keeps a "D:/" root, and ':' separates the list
    printf '%s\n' 'cmake_path(SET p "D:/x")' 'get_filename_component(q "D:\\x" ABSOLUTE)' \
      'file(TO_CMAKE_PATH "D:/x" r)' 'message("${p}|${q}|${r}|${X}")' >"$W/linux.cmake"
    "$CMAKE" -DX:PATH=D:/y -P "$W/linux.cmake" >"$T" 2>&1 || true
    if grep -qxF "D:/x|D:/x|D;/x|D:/y" "$T"; then
      ok "linux: cmake_path, get_filename_component, file(TO_CMAKE_PATH), -D keep D:/x"
    else
      fail "linux: script mode converted D:/x:"
      cat "$T"
    fi
    echo "$fails failure(s)"
    exit $((fails != 0))
    ;;
esac
S=$W/src
project "$S"
win "$S"; WS=$WIN              # D:/x
backslash "$WS"; BS_S=$BS      # D:\x
win "$W"; WW=$WIN
backslash "$WW"; BS_W=$BS
drive=${WS%%:*}

# Script mode starts no process, so it also runs where configuring cannot (Wine, see
# NOTES.md): the commands that take a path, and -D values of each type.
cat >"$W/paths.cmake" <<'EOF'
function(expect what got want)
  if(got STREQUAL want)
    message("ok: ${what}")
  else()
    message("FAIL: ${what}: ${got}, not ${want}")
  endif()
endfunction()
string(REPLACE "/" "\\" back "${WIN}")
expect("-D X:PATH=D:\\x" "${TYPED}" "${CANON}/a")
expect("-D X:FILEPATH=D:/x;D:\\y" "${TYPEDLIST}" "${CANON}/a;${CANON}/b")
expect("-D X=D:/x (untyped, not converted)" "${UNTYPED}" "${WIN}/a")
expect("-P D:/x" "${CMAKE_SCRIPT_MODE_FILE}" "${CANONW}/paths.cmake")
file(TO_CMAKE_PATH "${back}\\a;${WIN}/b" l)
expect("file(TO_CMAKE_PATH) of a Windows list" "${l}" "${CANON}/a;${CANON}/b")
file(TO_CMAKE_PATH "${CANON}/a:${CANON}/b" l)
expect("file(TO_CMAKE_PATH) of a colon list" "${l}" "${CANON}/a;${CANON}/b")
file(TO_NATIVE_PATH "${WIN}/a" l)
expect("file(TO_NATIVE_PATH)" "${l}" "${CANON}/a")
cmake_path(SET p "${WIN}/a")
expect("cmake_path(SET)" "${p}" "${CANON}/a")
cmake_path(SET p "${back}\\a")
expect("cmake_path(SET) with backslashes" "${p}" "${CANON}/a")
cmake_path(ABSOLUTE_PATH p BASE_DIRECTORY "${WIN}" OUTPUT_VARIABLE q)
expect("cmake_path(ABSOLUTE_PATH)" "${q}" "${CANON}/a")
cmake_path(IS_ABSOLUTE WIN a)
expect("cmake_path(IS_ABSOLUTE)" "${a}" "ON")
get_filename_component(p "${back}\\a" ABSOLUTE)
expect("get_filename_component(ABSOLUTE)" "${p}" "${CANON}/a")
get_filename_component(p "${WIN}/a/../b" REALPATH)
expect("get_filename_component(REALPATH)" "${p}" "${CANON}/b")
file(REAL_PATH "${WIN}" p)
expect("file(REAL_PATH)" "${p}" "${CANON}")
if(IS_ABSOLUTE "${WIN}/a")
  message("ok: IS_ABSOLUTE")
else()
  message("FAIL: IS_ABSOLUTE ${WIN}/a")
endif()
# The current directory is ${CANONW}, on drive ${DRIVE}.
get_filename_component(p "${DRIVE}:a" ABSOLUTE)
expect("drive-relative ${DRIVE}:a" "${p}" "${CANONW}/a")
get_filename_component(p "${DRIVE}:" ABSOLUTE)
expect("drive-relative ${DRIVE}:" "${p}" "${CANONW}")
# The system drive is "/", except before a one-letter name, which would read as a drive.
cmake_path(SET p "${SYSDRIVE}/Users/x")
expect("${SYSDRIVE}/Users/x" "${p}" "/Users/x")
cmake_path(SET p "${SYSDRIVE}\\")
expect("${SYSDRIVE}\\" "${p}" "/")
string(TOLOWER "${SYSDRIVE}" c)
string(REPLACE ":" "" c "${c}")
cmake_path(SET p "/${c}/Users/x")
expect("/${c}/Users/x" "${p}" "/Users/x")
cmake_path(SET p "${SYSDRIVE}/q/x")
string(REPLACE ":" "" C "${SYSDRIVE}")
expect("${SYSDRIVE}/q/x" "${p}" "/${C}/q/x")
cmake_path(SET p "//?/${WIN}/a")
expect("//?/${WIN}/a" "${p}" "${CANON}/a")
if(UNC)
  string(REPLACE "/" "\\" ubs "${UNC}")
  get_filename_component(p "${ubs}\\x\\..\\a" ABSOLUTE)
  expect("get_filename_component(ABSOLUTE) of ${ubs}\\x\\..\\a" "${p}" "${UNC}/a")
  file(REAL_PATH "${UNC}" p)
  expect("file(REAL_PATH) of ${UNC}" "${p}" "${UNC}")
  file(TO_CMAKE_PATH "${ubs}\\a" p)
  expect("file(TO_CMAKE_PATH) of ${ubs}\\a" "${p}" "${UNC}/a")
endif()
EOF
cd "$W"
"$CMAKE" -DTYPED:PATH="$BS_S\\a" -DTYPEDLIST:FILEPATH="$WS/a;$BS_S\\b" -DUNTYPED="$WS/a" \
  -DWIN="$WS" -DCANON="$S" -DCANONW="$W" -DDRIVE="$drive" \
  -DSYSDRIVE="${SYSTEMDRIVE:-C:}" -DUNC="${UNC:-}" -P "$WW/paths.cmake" >"$W/paths.log" 2>&1 || true
cat "$W/paths.log"
count "$W/paths.log" '^FAIL'
fails=$((fails + N))
count "$W/paths.log" '^ok'
[ "$N" -gt 0 ] || fail "paths.cmake did not run, see $W/paths.log"

if [ -n "${SCRIPT_ONLY:-}" ]; then
  echo "skip: configure and build (SCRIPT_ONLY)"
  echo "$fails failure(s)"
  exit $((fails != 0))
fi

build fwd "$WS" -S "$WS" -B "$WW/fwd" && check fwd "$S"
build back "$BS_S" -S "$BS_S" -B "$BS_W\\back" && check back "$S"
build back2 "$BS_S" "-S$BS_S" "-B$BS_W\\back2" && check back2 "$S"
cd "$S"
build cwd "$WS" -S . -B ../cwd && check cwd "$S"
# drive-relative: D:x is relative to the current directory of drive D
build rel "$drive:." -S "$drive:." -B "$drive:../rel" && check rel "$S"
cd "$W"

# spaces in the source and build paths
SP="$W/with space/src"
project "$SP"
win "$SP"
build "with space/b" "$WIN" -S "$WIN" -B "$WIN/../b" && check "with space/b" "$SP"

if [ -n "${UNC:-}" ] && [ -n "${UNC_BUILD:-}" ]; then
  build unc "$UNC/src" -S "$UNC/src" -B "$UNC/unc" && check unc "$UNC/src"
else
  echo "skip: a build on a UNC path (set UNC and UNC_BUILD; Wine cannot start a process there)"
fi

echo "$fails failure(s)"
exit $((fails != 0))
