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
failures=0

ok() { printf 'ok   %s\n' "$*"; }
fail() { printf 'FAIL %s\n' "$*"; failures=$((failures + 1)); }
check() {  # check <description> <command...>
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
check "loader installed as ~/.ape-1.11" test -x "$W/home/.ape-1.11"
check "no files left in TMPDIR" sh -c "[ -z \"\$(ls -A '$W/tmp')\" ]"
check "second run" clean sh "$DIST/install.sh" --archive "$archive" --dir "$I"
check "second run keeps ~/.ape-1.11" grep -q 'home_loader.*kept' "$I/share/cosmocc/installed"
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

# Cosmo callers without ~/.ape-1.11: execve() falls back to sh, which finds ape on PATH.
mv "$W/home/.ape-1.11" "$W/home/.ape-1.11.away"
check "cosmo callers without ~/.ape-1.11" clean bash -c '
  . "$1/activate"; sh -c "make --version" >/dev/null && [ ! -e "$HOME/.ape-1.11" ] &&
  [ ! -e "$TMPDIR/.ape-1.11" ]' sh "$I"
mv "$W/home/.ape-1.11.away" "$W/home/.ape-1.11"

# Relocation: the aliases are relative.
chmod u+w "$W/My Tools"
mv "$W/My Tools" "$W/Moved Tools"
J="$W/Moved Tools/cosmocc"
check "relocated installation passes check" clean "$J/bin/ape" "$J/bin/cosmocc-env.exe" check
check "relocated installation activates" clean bash -c '
  . "$1/activate"; [ "$COSMOCC_ACTIVE" = "$1" ] && cmake --version >/dev/null' sh "$J"

# The fat cosmocc driver cannot build from a toolchain path with spaces (the driver scripts'
# argument boundaries, a separate defect), so build from a path without them.
mv "$W/Moved Tools" "$W/tools"
K="$W/tools/cosmocc"
check "build with the activated bundle" clean bash -c '
  cd "$2" && . "$1/activate" && cosmocc -o hello hello.c && ./hello' sh "$K" "$W/work"
# macOS keeps enforcing a code signature made for a file's old contents for as long as anything
# else has the file open, so with a loader that signed the program itself, a program rebuilt in
# place was killed on its next run (patches/cosmopolitan/0054: the loader signs a private copy).
[ -n "$macos" ] && check "a program rebuilt in place while open still runs" clean bash -c '
  cd "$2" && . "$1/activate" && sed s/hello/HELLO/ hello.c >hello2.c && cosmocc -o hello2 hello2.c &&
  cp hello inplace && ./inplace && exec 3<inplace && cat hello2 >inplace && ./inplace' sh "$K" "$W/work"
# Two shells at once, each building.
for n in 1 2; do
  mkdir -p "$W/work/$n"
  cp "$W/work/hello.c" "$W/work/$n/"
  (cd "$W/work/$n" && clean bash -c '. "$1/activate"; for i in 1 2 3; do
     cosmocc -O -o hello hello.c && ./hello || exit; done' sh "$K" >"$W/work/$n/log" 2>&1
   echo $? >"$W/work/$n/status") &
done
wait
check "two activated shells at the same time" \
  sh -c "[ \"\$(cat '$W/work/1/status' '$W/work/2/status')\" = '0
0' ]"

echo "$failures failures"
[ "$failures" = 0 ]
