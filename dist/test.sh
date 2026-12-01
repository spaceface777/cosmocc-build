#!/bin/sh
# test.sh <cosmocc.tar.xz> [<older cosmocc.tar.xz>]: installation and activation tests on a
# Unix host (Linux with glibc, or macOS). With an older release, install that first: the test
# then upgrades it. Uses a fresh HOME and TMPDIR, no APE loader on PATH, and (on macOS) no developer
# tools. The installation's path contains spaces.
set -u
DIST=$(cd "$(dirname "$0")" && pwd)
archive=$(cd "$(dirname "$1")" && pwd)/${1##*/}
# TMPDIR without spaces: the cosmocc driver refuses one. The installation's path has spaces.
W=$(mktemp -d "${TEST_TMPDIR:-/tmp}/cosmocc-test.XXXXXX")
trap 'chmod -R u+w "$W" 2>/dev/null; rm -rf "$W"' EXIT
mkdir -p "$W/home" "$W/tmp" "$W/work"
FAILURES=0

ok() { printf 'ok   %s\n' "$*"; }
fail() { printf 'FAIL %s\n' "$*"; FAILURES=$((FAILURES + 1)); }
check() {  # check <description> <command...>
  local d
  d=$1
  shift
  if "$@" >"$W/out" 2>&1; then ok "$d"; else fail "$d"; sed 's/^/     /' "$W/out" | tail -20; fi
}
# A clean host environment: no loader or bundle on PATH, and no developer tools on macOS.
clean() {
  env -i HOME="$W/home" TMPDIR="$W/tmp" PATH=/usr/bin:/bin USER="${USER:-test}" \
    LANG=C.UTF-8 ${macos:+DEVELOPER_DIR=/nonexistent} "$@"
}
macos=
[ "$(uname -s)" = Darwin ] && macos=1

I="$W/My Tools/cosmocc"

check "archive holds no hard or symbolic links" \
  sh -c "! tar -tvf '$archive' | grep -q '^[hl]'"
if [ -n "${2:-}" ]; then
  older=$(cd "$(dirname "$2")" && pwd)/${2##*/}
  check "older release in a path with spaces" \
    clean sh "$DIST/install.sh" --archive "$older" --dir "$I"
  printf 'alias\tbin/from-older-release\tsymlink\n' >>"$I/share/cosmocc/installed"
  ln -s cmake "$I/bin/from-older-release"
  check "upgrade" clean sh "$DIST/install.sh" --archive "$archive" --dir "$I"
  check "upgrade drops the older release's aliases" test ! -L "$I/bin/from-older-release"
else
  check "fresh installation in a path with spaces" \
    clean sh "$DIST/install.sh" --archive "$archive" --dir "$I"
fi
check "aliases match the manifest" clean "$I/bin/ape" "$I/bin/cosmocc-env.exe" check
check "loader installed as ~/.ape-1.12" test -x "$W/home/.ape-1.12"
# The loader's private program copies and its clones named after programs (ape-m1.c) may stay.
check "no installer files left in TMPDIR" sh -c '
  [ -z "$(find "$1" -mindepth 1 -maxdepth 1 ! -name ".ape-1.12-copy-*" ! -name .ape-1.12.d \
    -print)" ]' sh "$W/tmp"
check "second run" clean sh "$DIST/install.sh" --archive "$archive" --dir "$I"
check "second run keeps ~/.ape-1.12" grep -q 'home_loader.*kept' "$I/share/cosmocc/installed"
check "no staging directories left" sh -c "[ \"\$(ls '$W/My Tools')\" = cosmocc ]"

# An unrelated directory is never replaced.
mkdir -p "$W/other"
echo data >"$W/other/file"
check "refuses a directory that is not an installation" \
  sh -c "! sh '$DIST/install.sh' --archive '$archive' --dir '$W/other' 2>&1 &&
         [ \"\$(cat '$W/other/file')\" = data ]"

# A system whose xz is older than 5.4 (Ubuntu 22.04) cannot unpack the archive. --archive then
# needs --bsdtar: the release's bsdtar, here without its execute bit, as a download has it.
mkdir -p "$W/old-xz" "$W/bsdtar"
printf '#!/bin/sh\necho "xz: (stdin): Unsupported options" >&2\nexit 2\n' >"$W/old-xz/tar"
chmod +x "$W/old-xz/tar"
tar -C "$W/bsdtar" -xJf "$archive" cosmocc/bin/bsdtar
chmod a-x "$W/bsdtar/cosmocc/bin/bsdtar"
# On macOS (whose tar has no such problem) an APE needs a loader on PATH, or developer tools to
# build one: here the installed release's.
old_xz() { clean env PATH="$W/old-xz:${macos:+$I/bin:}/usr/bin:/bin" "$@"; }
O="$W/Old xz/cosmocc"
names_bsdtar() {
  ! old_xz sh "$DIST/install.sh" --archive "$archive" --dir "$O" --no-home-loader \
    >"$W/old-xz/log" 2>&1 && grep -q -- '--bsdtar FILE' "$W/old-xz/log"
}
check "--archive with a too old xz fails and names --bsdtar" names_bsdtar
check "--bsdtar unpacks it" old_xz sh "$DIST/install.sh" --archive "$archive" \
  --bsdtar "$W/bsdtar/cosmocc/bin/bsdtar" --dir "$O" --no-home-loader
check "the --bsdtar installation passes check" clean "$O/bin/ape" "$O/bin/cosmocc-env.exe" check
rm -rf "$W/Old xz" "$W/old-xz" "$W/bsdtar"

# install itself: conflicts, repair and an earlier manifest's aliases, in a copy.
C="$W/copy/cosmocc"
mkdir -p "$W/copy"
cp -R "$I" "$C"
env="$C/bin/cosmocc-env.exe"
rm "$C/posix/bin/ls"
check "check notices a missing alias" sh -c "! '$C/bin/ape' '$env' check"
printf 'alias\tbin/stale-alias\tsymlink\n' >>"$C/share/cosmocc/installed"
ln -s cmake "$C/bin/stale-alias"
rm "$C/posix/bin/cat"
echo unrelated >"$C/posix/bin/cat"
check "an unrelated file at an alias stops install" \
  sh -c "! clean_out=\$('$C/bin/ape' '$env' install --no-home-loader 2>&1); [ ! -e '$C/posix/bin/ls' ] && [ \"\$(cat '$C/posix/bin/cat')\" = unrelated ]"
check "install --force replaces it" "$C/bin/ape" "$env" install --no-home-loader --force
check "the repaired copy passes check" "$C/bin/ape" "$env" check
check "an earlier manifest's alias is removed" sh -c "[ ! -e '$C/bin/stale-alias' ] && [ ! -L '$C/bin/stale-alias' ]"
rm -rf "$W/copy"

# From here on, the installation is read-only.
chmod -R a-w "$I"
cat >"$W/work/hello.c" <<'EOF'
#include <stdio.h>
int main(void) { puts("hello"); }
EOF

# What each shell runs after activation: public commands by name, from the host's shell.
probe='cmake --version | head -1; ninja --version; make --version | head -1
git --version; ls --version | head -1; printf "%s\n" "$COSMOCC_TOOLCHAIN_PATH"; echo probe-done'
for sh in bash zsh ksh93 dash fish; do
  command -v $sh >/dev/null 2>&1 || { printf 'skip %s (not installed)\n' "$sh"; continue; }
  shp=$(command -v $sh)
  case $sh in
    fish)
      script='set root $argv[2]
source "$root/activate.fish"
set p1 "$PATH"; source "$root/activate.fish"; set p2 "$PATH"
test "$p1" = "$p2"; or echo "repeated activation changed PATH"
test "$PATH" = "$root/bin:$root/posix/bin:/usr/bin:/bin"; or echo "PATH: $PATH"
test "$PYTHONNOUSERSITE" = 1; or echo PYTHONNOUSERSITE
set -q PYTHONHOME; and echo "PYTHONHOME is set"
sh -c $argv[3]
cosmocc_deactivate
test "$PATH" = /usr/bin:/bin; or echo "deactivated PATH: $PATH"
test "$PYTHONHOME" = /python/home; or echo "PYTHONHOME not restored"
set -q COSMOCC_TOOLCHAIN_PATH; and echo "COSMOCC_TOOLCHAIN_PATH left"
true' ;;
    dash)
      script='eval "$("$1/bin/ape" "$1/bin/cosmocc-env.exe" activate sh)"
p1=$PATH; eval "$("$1/bin/ape" "$1/bin/cosmocc-env.exe" activate sh)"
[ "$p1" = "$PATH" ] || echo "repeated activation changed PATH"
case $PATH in "$1/bin:$1/posix/bin:/usr/bin:/bin") ;; *) echo "PATH: $PATH" ;; esac
[ "${PYTHONNOUSERSITE:-}" = 1 ] || echo PYTHONNOUSERSITE
[ -z "${PYTHONHOME+x}" ] || echo "PYTHONHOME is set"
eval "$2"
cosmocc_deactivate
[ "$PATH" = /usr/bin:/bin ] || echo "deactivated PATH: $PATH"
[ "$PYTHONHOME" = /python/home ] || echo "PYTHONHOME not restored"
[ -z "${COSMOCC_TOOLCHAIN_PATH+x}" ] || echo "COSMOCC_TOOLCHAIN_PATH left"' ;;
    *)
      script='. "$1/activate"
p1=$PATH; . "$1/activate"
[ "$p1" = "$PATH" ] || echo "repeated activation changed PATH"
case $PATH in "$1/bin:$1/posix/bin:/usr/bin:/bin") ;; *) echo "PATH: $PATH" ;; esac
[ "${PYTHONNOUSERSITE:-}" = 1 ] || echo PYTHONNOUSERSITE
[ -z "${PYTHONHOME+x}" ] || echo "PYTHONHOME is set"
eval "$2"
cosmocc_deactivate
[ "$PATH" = /usr/bin:/bin ] || echo "deactivated PATH: $PATH"
[ "$PYTHONHOME" = /python/home ] || echo "PYTHONHOME not restored"
[ -z "${COSMOCC_TOOLCHAIN_PATH+x}" ] || echo "COSMOCC_TOOLCHAIN_PATH left"' ;;
  esac
  out=$(cd "$W/work" && clean PYTHONHOME=/python/home "$shp" -c "$script" "$sh" "$I" "$probe" 2>&1)
  case $out in
    *"repeated activation"*|*"PATH: "*|*PYTHON*|*COSMOCC_TOOLCHAIN_PATH\ left*|*rror*|*"not found"*)
      fail "$sh: activate, use, repeat, deactivate"; printf '%s\n' "$out" | sed 's/^/     /' ;;
    *probe-done*) ok "$sh: activate, use, repeat, deactivate ($(printf '%s\n' "$out" | head -1))" ;;
    *) fail "$sh: no output from the bundle's commands"; printf '%s\n' "$out" | sed 's/^/     /' ;;
  esac
done

# A failed activation fails: sourced, through eval (dash's route), and in fish
check "a failed activation fails" clean bash -c '
  ! . "$1/activate" --path=bad && [ "$PATH" = /usr/bin:/bin ] &&
  ! eval "$("$1/bin/ape" "$1/bin/cosmocc-env.exe" activate sh --path=bad)"' sh "$I"
if command -v fish >/dev/null 2>&1; then
  check "a failed activation fails in fish" clean "$(command -v fish)" -c '
    source $argv[1]/activate.fish --path=bad; and exit 1
    test "$PATH" = /usr/bin:/bin' "$I"
fi
check "--path=replace leaves only the bundle" clean bash -c '
  . "$1/activate" --path=replace
  [ "$PATH" = "$1/bin:$1/posix/bin" ] && uname -s && cosmocc_deactivate && [ "$PATH" = /usr/bin:/bin ]' sh "$I"
# cmd's for /f in activate.bat splits --path=replace at the "=" (test-wine.sh runs cmd)
check "--path replace, as two words" clean bash -c '
  . "$1/activate" --path replace
  [ "$PATH" = "$1/bin:$1/posix/bin" ] && cosmocc_deactivate && [ "$PATH" = /usr/bin:/bin ] &&
  [ "$("$1/bin/ape" "$1/bin/cosmocc-env.exe" run --path replace sh -c "echo \$PATH")" = \
    "$1/bin:$1/posix/bin" ]' sh "$I"
check "cmd activation ends with the line that activate.bat checks" clean sh -c '
  "$1/bin/ape" "$1/bin/cosmocc-env.exe" activate cmd --path replace >"$2" &&
  [ "$(tail -1 "$2")" = "set \"_COSMOCC_ACTIVATED=1\"" ] &&
  ! "$1/bin/ape" "$1/bin/cosmocc-env.exe" activate cmd --path >"$2" 2>/dev/null && [ ! -s "$2" ] &&
  ! "$1/bin/ape" "$1/bin/cosmocc-env.exe" activate cmd --bogus >"$2" 2>/dev/null && [ ! -s "$2" ]' \
  sh "$I" "$W/cmd-out"
check "run sets the environment for one command" clean sh -c '
  out=$("$1/bin/ape" "$1/bin/cosmocc-env.exe" run --path=replace sh -c "echo \$PATH \$COSMOCC_ACTIVE")
  [ "$out" = "$1/bin:$1/posix/bin $1" ] && [ -z "${COSMOCC_ACTIVE:-}" ]' sh "$I"
check "a cosmo program starts APE programs by name" clean sh -c '
  "$1/bin/ape" "$1/bin/cosmocc-env.exe" run --path=replace sh -c "make --version && sed --version" >/dev/null' sh "$I"
check "#!/usr/bin/env scripts with bundle interpreters" clean bash -c '
  . "$1/activate"; printf "#!/usr/bin/env bash\necho \$BASH_VERSION\n" >"$2/envbash"; chmod +x "$2/envbash"
  case $("$2/envbash") in 5.*) ;; *) exit 1 ;; esac' sh "$I" "$W/work"

# Cosmo callers without ~/.ape-1.12: execve() falls back to sh, which finds ape on PATH.
mv "$W/home/.ape-1.12" "$W/home/.ape-1.12.away"
check "cosmo callers without ~/.ape-1.12" clean bash -c '
  . "$1/activate"; sh -c "make --version" >/dev/null && [ ! -e "$HOME/.ape-1.12" ] &&
  [ ! -e "$TMPDIR/.ape-1.12" ]' sh "$I"
mv "$W/home/.ape-1.12.away" "$W/home/.ape-1.12"

# Relocation: the aliases are relative.
chmod u+w "$W/My Tools"
mv "$W/My Tools" "$W/Moved Tools"
J="$W/Moved Tools/cosmocc"
check "relocated installation passes check" clean "$J/bin/ape" "$J/bin/cosmocc-env.exe" check
check "relocated installation activates" clean bash -c '
  . "$1/activate"; [ "$COSMOCC_ACTIVE" = "$1" ] && cmake --version >/dev/null' sh "$J"

# Build again after moving the installation to a path without spaces.
mv "$W/Moved Tools" "$W/tools"
K="$W/tools/cosmocc"
check "build with the activated bundle" clean bash -c '
  cd "$2" && . "$1/activate" && cc -o hello hello.c && ./hello && [ -s hello.dbg ] &&
  [ "$(head -c6 hello)" = MZqFpD ] && cc -o hello.elf hello.c &&
  [ "$(head -c4 hello.elf)" = "$(printf "\177ELF")" ] &&
  fatcosmocc -o hello-fat hello.c && ./hello-fat' sh "$K" "$W/work"
# The bundled libraries: by name alone, and through pkg-config, which never reads the host's
# .pc files; curl. Python's extension modules: ctypes with a callback (libffi's closures),
# sqlite3, ssl with its CA certificates, readline (libedit); and a venv, which gets pip.
cat >"$W/work/libs.c" <<'EOF'
#include <curl/curl.h>
#include <stdio.h>
#include <zlib.h>
int main(void) {
  printf("%s %s\n", zlibVersion(), curl_version());
  return 0;
}
EOF
check "the bundled libraries link, through pkg-config too" clean bash -c '
  cd "$2" && . "$1/activate" && cc -o libz libs.c -lcurl -lssl -lcrypto -lzstd -lz &&
  ./libz | grep -q OpenSSL && pkg-config --exists libcurl libedit sqlite3 bzip2 ncursesw &&
  cc -o libpc libs.c $(pkg-config --static --cflags --libs libcurl zlib) && ./libpc &&
  ! pkg-config --variable pc_path pkg-config | grep -q /usr/ &&
  curl --version | grep -q "OpenSSL.*zstd"' sh "$K" "$W/work"
# Commands that packaging and scripts run: strip and install -s leave an APE that still runs
# (they would keep only its PE file), dd counts and skips bytes, grep -P works in the C locale,
# and cosmocc-env run exits as a shell would for a command that isn't there.
check "strip and install -s leave a program that runs" clean bash -c '
  cd "$2" && . "$1/activate" && cc -o strip-me hello.c && strip strip-me && ./strip-me &&
  install -s strip-me installed-me && ./installed-me' sh "$K" "$W/work"
check "dd counts and skips bytes" clean bash -c '
  cd "$2" && . "$1/activate" && printf abcdef >bytes &&
  [ "$(dd if=bytes iflag=count_bytes,skip_bytes skip=1 count=3 bs=1M status=none)" = bcd ]' \
  sh "$K" "$W/work"
check "grep -P in the C locale" clean bash -c '
  . "$1/activate" && [ "$(printf "ab\n" | LC_ALL=C grep -P "a(?=b)")" = ab ]' sh "$K"
check "run exits 127 for a command that isn't there" clean sh -c '
  "$1/bin/ape" "$1/bin/cosmocc-env.exe" run -- no-such-command-anywhere 2>/dev/null
  [ $? -eq 127 ]' sh "$K"
# The installer compresses the libraries' debug information too (recompress.c, with objcopy):
# programs still link with it, with -g too.
check "libraries' debug information compressed; still linked" clean bash -c '
  cd "$2" && . "$1/activate" &&
  readelf -S -W "$1/x86_64-linux-cosmo/lib/libcosmo.a" | grep -m1 " \.debug_info " | grep -q " C " &&
  cc -g -o hello-g hello.c && ./hello-g' sh "$K" "$W/work"
# The installer compresses the files embedded in the programs (share/cosmocc/recompress.c, which
# the new toolchain compiles), except Python's compiled modules, and they still read them:
# Python's library sources and the time zones in its own zip.
check "embedded files compressed, but not *.pyc; still read" clean bash -c '
  cd "$2" && . "$1/activate" && TZ=Asia/Tokyo python -c "
import inspect, json, sys, time, zipfile
m = {i.filename: i.compress_type for i in zipfile.ZipFile(sys.executable).infolist()}
assert [t for n, t in m.items() if n.endswith(\"/json/__init__.py\")] == [zipfile.ZIP_DEFLATED]
assert {t for n, t in m.items() if n.endswith(\".pyc\")} == {zipfile.ZIP_STORED}
assert \"def dumps\" in inspect.getsource(json)
assert time.strftime(\"%Z\") == \"JST\", time.strftime(\"%Z\")
"' sh "$K" "$W/work"
check "Python's extension modules and a venv with pip" clean bash -c '
  cd "$2" && . "$1/activate" && python -c "
import ctypes, sqlite3, ssl, readline, bz2, curses, decimal
f = ctypes.CFUNCTYPE(ctypes.c_int, ctypes.c_int)(lambda x: x * 2)
assert f(21) == 42
assert sqlite3.connect(\":memory:\").execute(\"select sqrt(16)\").fetchone() == (4.0,)
assert ssl.create_default_context().get_ca_certs()
assert readline.backend == \"editline\"
" && python -m venv venv && venv/bin/python -m pip --version | grep -q "venv"' sh "$K" "$W/work"
# The bundle's CMake builds APEs by default (share/cosmocc/toolchain.cmake): with no toolchain
# file, compiler or target system, and on every host, programs that it builds and runs, with the
# bundle's libraries (find_package). A project that sets its own target system keeps it, as
# Zephyr does.
mkdir -p "$W/work/cm" "$W/work/own"
cat >"$W/work/cm/CMakeLists.txt" <<'EOF'
cmake_minimum_required(VERSION 3.20)
project(hello C)
include(CheckCSourceRuns)
check_c_source_runs("int main(void) { return 0; }" RUNS)
if(NOT RUNS)
  message(FATAL_ERROR "try_run failed")
endif()
# the bundle's zlib, for the target, not the host's
find_package(ZLIB REQUIRED)
get_filename_component(root "${CMAKE_C_COMPILER}/../.." ABSOLUTE)
if(NOT ZLIB_LIBRARIES MATCHES "^${root}/" OR NOT ZLIB_INCLUDE_DIRS MATCHES "^${root}/")
  message(FATAL_ERROR "not the bundle's zlib: ${ZLIB_INCLUDE_DIRS} ${ZLIB_LIBRARIES}")
endif()
add_executable(hello ../hello.c)
target_link_libraries(hello ZLIB::ZLIB)
enable_testing()
add_test(NAME hello COMMAND hello)
EOF
printf 'cmake_minimum_required(VERSION 3.20)\nset(CMAKE_SYSTEM_NAME Generic)\nproject(own NONE)\nmessage(STATUS "system: ${CMAKE_SYSTEM_NAME}")\n' \
  >"$W/work/own/CMakeLists.txt"
check "the bundle's CMake builds APEs by default" clean bash -c '
  cd "$2/cm" && . "$1/activate" && cmake -S . -B build -G Ninja && cmake --build build &&
  ./build/hello.exe && ctest --test-dir build && cmake --build build | grep -q "no work to do"' \
  sh "$K" "$W/work"
check "a project's own target system wins" clean bash -c '
  cd "$2/own" && . "$1/activate" && cmake -S . -B build | grep -q "system: Generic"' sh "$K" "$W/work"
# A program rebuilt in place must run even while the original file handle is open.
[ -n "$macos" ] && check "a program rebuilt in place while open still runs" clean bash -c '
  cd "$2" && . "$1/activate" && sed s/hello/HELLO/ hello.c >hello2.c && fatcosmocc -o hello2 hello2.c &&
  cp hello inplace && ./inplace && exec 3<inplace && cat hello2 >inplace && ./inplace' sh "$K" "$W/work"
# macOS: one universal loader for every CPU. A program with a fresh TMPDIR and HOME, and no ape
# on PATH, installs it itself, natively and under Rosetta, and then a program runs natively. A
# process is named after its program. An x86-64 program from the per-architecture driver (ape.S)
# installs the same universal loader, which it carries too.
if [ -n "$macos" ]; then
  universal() { file "$1" | grep -q 'universal binary with 2 architectures'; }
  check "bin/ape.macho is universal" universal "$K/bin/ape.macho"
  check "~/.ape-1.12 is bin/ape.macho" cmp "$K/bin/ape.macho" "$W/home/.ape-1.12"
  printf '#include <unistd.h>\nint main(void) { sleep(2); }\n' >"$W/work/sleeper.c"
  printf '#include <stdio.h>\n#include <sys/utsname.h>\nint main(void) {\n  struct utsname u;\n  return uname(&u) || puts(u.machine) < 0;\n}\n' \
    >"$W/work/machine.c"
  check "build programs that sleep and that print the CPU" clean bash -c '
    cd "$2" && . "$1/activate" && fatcosmocc -o sleeper sleeper.c && fatcosmocc -o machine machine.c &&
    x86_64-unknown-cosmo-cc -o machine-x86.com machine.c' sh "$K" "$W/work"
  mkdir "$W/fresh"
  u='file "$2/.ape-1.12" | grep -q "universal binary with 2 architectures"'
  check "a program installs the universal loader" clean bash -c '
    cd "$1" && export TMPDIR="$2" HOME="$2" && ./sleeper && eval "$3"' sh "$W/work" "$W/fresh" "$u"
  check "a program's process is named after it" clean bash -c '
    cd "$1" && export TMPDIR="$2" HOME="$2" && [ -x "$2/.ape-1.12.d/sleeper" ] &&
    { ./sleeper & sleep 1; ps -o comm= -p $!; } | grep -q "/sleeper$"' sh "$W/work" "$W/fresh"
  check "a cosmo program starts it under its name" clean bash -c '
    cd "$2" && export TMPDIR="$3" HOME="$3" &&
    "$1/posix/bin/sh" -c "./sleeper & sleep 1; ps -o comm= -p \$!" | grep -q "/sleeper$"' \
    sh "$K" "$W/work" "$W/fresh"
  if arch -x86_64 /usr/bin/true 2>/dev/null; then
    rm -rf "$W/fresh" && mkdir "$W/fresh"
    check "an x86-64 program from ape.S installs bin/ape.macho" clean bash -c '
      cd "$1" && export TMPDIR="$2" HOME="$2" && cp machine-x86.com before.com &&
      arch -x86_64 /bin/sh ./machine-x86.com && cmp "$3" "$2/.ape-1.12" &&
      cmp before.com machine-x86.com' sh "$W/work" "$W/fresh" "$K/bin/ape.macho"
    [ "$(uname -m)" = arm64 ] && check "after it, a program runs natively" clean bash -c '
      cd "$1" && export TMPDIR="$2" HOME="$2" && [ "$(./machine)" = aarch64 ]' sh "$W/work" "$W/fresh"
    rm -rf "$W/fresh" && mkdir "$W/fresh"
    check "under Rosetta, a program installs the universal loader too" clean bash -c '
      cd "$1" && export TMPDIR="$2" HOME="$2" && arch -x86_64 /bin/sh ./sleeper && eval "$3"' \
      sh "$W/work" "$W/fresh" "$u"
    [ "$(uname -m)" = arm64 ] && check "then a program runs natively" clean bash -c '
      cd "$1" && export TMPDIR="$2" HOME="$2" && [ "$(./machine)" = aarch64 ]' sh "$W/work" "$W/fresh"
  fi
  rm -rf "$W/fresh"
fi

# Two shells at once, each building.
for n in 1 2; do
  mkdir -p "$W/work/$n"
  cp "$W/work/hello.c" "$W/work/$n/"
  (cd "$W/work/$n" && clean bash -c '. "$1/activate"; for i in 1 2 3; do
     cc -O -o hello hello.c && ./hello || exit; done' sh "$K" >"$W/work/$n/log" 2>&1
   echo $? >"$W/work/$n/status") &
done
wait
check "two activated shells at the same time" \
  sh -c "[ \"\$(cat '$W/work/1/status' '$W/work/2/status')\" = '0
0' ]"

echo "$FAILURES failures"
[ "$FAILURES" = 0 ]
