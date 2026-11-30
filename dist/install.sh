#!/bin/sh
# Install the cosmocc bundle for this user (Linux with glibc, or macOS):
#
#   curl -fsSL <release>/install.sh | sh
#   curl -fsSL <release>/install.sh | COSMOCC_FLAVOR=clang sh
#   curl -fsSL <release>/install.sh | sh -s -- --dir DIR --version VERSION
#   sh install.sh --archive cosmocc.tar.xz
#
# It installs the native archive for this machine's CPU, cosmocc[-FLAVOR]-amd64.tar.xz or
# -arm64.tar.xz: the tools for this CPU, and the libraries for both compiler targets. (On a Mac
# with Apple silicon, arm64's, also from a shell that runs under Rosetta.)
#
# Options:
#   --dir DIR          where to install (default: ~/.local/share/cosmocc)
#   --version VERSION  a release such as 2026.11.16-39 (default: the latest)
#   --flavor FLAVOR    full (the default: GCC, which cosmocc runs, and clang, with -mclang), gcc
#                      or clang; or set COSMOCC_FLAVOR
#   --fat              the fat archive, cosmocc[-FLAVOR].tar.xz, with the tools for both CPUs
#                      (for an installation that machines of either CPU share); or set
#                      COSMOCC_FAT=1
#   --archive FILE     install this archive instead of downloading one
#   --bsdtar FILE      unpack with this bsdtar (the release's asset) instead of the system's
#                      tar, which needs xz 5.4 or later for the archive
#   --no-home-loader   do not install the APE loader as ~/.ape-<version>
#   --force            replace files at alias locations that the installer did not make
# A variable before curl reaches curl, not sh: set COSMOCC_FLAVOR and COSMOCC_FAT for sh, after
# the pipe. Environment, all optional: COSMOCC_URL (where releases' assets are, by version),
# COSMOCC_API (the repository's GitHub API), and COSMOCC_TOKEN (a GitHub token, sent as a
# bearer token, for a private mirror). By default it downloads anonymously from the public
# repository.
#
# Running it again repairs an installation. Another version replaces it: the new release is
# unpacked and set up next to it, then takes its place.
set -eu

api=${COSMOCC_API:-https://api.github.com/repos/spaceface777/cosmocc-build}
url=${COSMOCC_URL:-https://github.com/spaceface777/cosmocc-build/releases/download}
dir=${HOME:?}/.local/share/cosmocc
version='' archive='' bsdtar='' opts='' flavor=${COSMOCC_FLAVOR:-full} fat=${COSMOCC_FAT:-0}

die() {
  echo "install.sh: $*" >&2
  exit 1
}

while [ $# -gt 0 ]; do
  case $1 in
    --dir) dir=${2:?--dir needs a directory}; shift ;;
    --version) version=${2:?--version needs a version}; shift ;;
    --flavor) flavor=${2:?--flavor needs full, gcc or clang}; shift ;;
    --fat) fat=1 ;;
    --archive) archive=${2:?--archive needs a file}; shift ;;
    --bsdtar) bsdtar=${2:?--bsdtar needs a file}; shift ;;
    --no-home-loader|--force) opts="$opts $1" ;;
    *) die "unknown option $1" ;;
  esac
  shift
done
case $flavor in
  full) name=cosmocc ;;
  gcc|clang) name=cosmocc-$flavor ;;
  *) die "--flavor or COSMOCC_FLAVOR: full, gcc or clang, not $flavor" ;;
esac
case $fat in
  0|'') ;;
  1) fat=1 ;;
  *) die "COSMOCC_FAT: 1 or 0, not $fat" ;;
esac

# Supported hosts: Linux with glibc, and macOS. musl's execvp() does not retry a file that the
# kernel cannot start through sh, so a native program's #!/usr/bin/env cannot start APE files.
os=$(uname -s)
case $(uname -m) in
  x86_64|amd64) arch=x86_64 ;;
  aarch64|arm64) arch=aarch64 ;;
  *) die "unsupported CPU: $(uname -m)" ;;
esac
case $os in
  Linux)
    if ! getconf GNU_LIBC_VERSION >/dev/null 2>&1 ||
       ldd --version 2>&1 | grep -qi musl; then
      die "unsupported system: Linux without glibc (musl, for example)"
    fi
    loader=ape-$arch.elf
    ;;
  Darwin)
    loader=ape.macho  # universal: x86_64 and arm64
    ;;
  MINGW*|MSYS*|CYGWIN*) die "on Windows, run install.ps1 in PowerShell" ;;
  *) die "unsupported system: $os" ;;
esac
# the CPU's archive: under Rosetta, uname -m says x86_64 on Apple silicon too
cpu=$arch
if [ "$os" = Darwin ] && [ "$(sysctl -n hw.optional.arm64 2>/dev/null)" = 1 ]; then
  cpu=aarch64
fi
case $fat:$cpu in
  1:*) name=$name.tar.xz ;;
  *:x86_64) name=$name-amd64.tar.xz ;;
  *:aarch64) name=$name-arm64.tar.xz ;;
esac

fetch() {  # fetch <url> <file>
  if command -v curl >/dev/null 2>&1; then
    curl -fL --retry 3 ${COSMOCC_TOKEN:+-H "Authorization: Bearer $COSMOCC_TOKEN"} -o "$2" "$1"
  elif command -v wget >/dev/null 2>&1; then
    wget -q ${COSMOCC_TOKEN:+--header="Authorization: Bearer $COSMOCC_TOKEN"} -O "$2" "$1"
  else
    die "needs curl or wget"
  fi
}

# Absolute, so that the paths stay valid after cd; the parent must exist.
case $dir in /*) ;; *) dir=$PWD/$dir ;; esac
dir=${dir%/}
mkdir -p "$(dirname "$dir")"
if [ -e "$dir" ] && [ ! -f "$dir/share/cosmocc/installed" ] &&
   [ -n "$(ls -A "$dir" 2>/dev/null)" ]; then
  die "$dir exists and is not a cosmocc installation"
fi

new=$dir.new.$$
old=$dir.old.$$
trap 'rm -rf "$new"' EXIT
mkdir "$new"

if [ -z "$archive" ]; then
  if [ -z "$version" ]; then
    fetch "$api/releases/latest" "$new/latest.json"
    version=$(sed -n 's/.*"tag_name": *"\([^"]*\)".*/\1/p' "$new/latest.json")
    [ -n "$version" ] || die "cannot find the latest release"
  fi
  archive=$new/$name
  echo "Downloading cosmocc $version: $name"
  fetch "$url/$version/$name" "$archive"
fi

# The archive uses xz's ARM64 filter (xz 5.4 or later; Ubuntu 22.04 has 5.2). Older unpackers
# can use the release's bsdtar, an APE program: given with --bsdtar, or downloaded. Start it
# through sh: where Wine or Mono claims MZ files through binfmt_misc, starting an APE directly
# runs it under them. Its shell prologue still finds itself with command -v, so it needs the
# execute bit: use a copy.
if [ -n "$bsdtar" ]; then
  cp "$bsdtar" "$new/bsdtar" || die "cannot copy $bsdtar"
elif ! tar -C "$new" -xJf "$archive" 2>"$new/tar.log"; then
  rm -rf "$new/cosmocc"
  if [ -z "$version" ]; then
    die "cannot unpack $archive: $(cat "$new/tar.log")
install.sh: the system's tar or xz is probably too old (the archive needs xz 5.4 or later):
install.sh: give the release's bsdtar with --bsdtar FILE"
  fi
  echo "The system's tar cannot unpack the archive; downloading bsdtar"
  fetch "$url/$version/bsdtar" "$new/bsdtar"
fi
if [ -f "$new/bsdtar" ]; then
  chmod +x "$new/bsdtar"
  sh "$new/bsdtar" -C "$new" -xf "$archive" || die "cannot unpack $archive with bsdtar"
fi
root=$new/cosmocc
[ -x "$root/bin/cosmocc-env.exe" ] || die "this release has no installer program (too old?)"
[ -x "$root/bin/$loader" ] || die "this release has no APE loader for this system ($loader)"

# The loader starts the installer program before any alias or loader is in place.
# shellcheck disable=SC2086
"$root/bin/$loader" "$root/bin/cosmocc-env.exe" install $opts

if [ -e "$dir" ]; then
  mv "$dir" "$old"
fi
if ! mv "$root" "$dir"; then
  [ ! -e "$old" ] || mv "$old" "$dir"
  die "cannot move the new release to $dir"
fi
rm -rf "$old"

q=$(printf '%s' "$dir" | sed "s/'/'\\\\''/g")
cat <<EOF
cosmocc is installed in $dir. To use it in a shell:
  bash, zsh:  . '$q/activate'
  fish:       source '$q/activate.fish'
  other sh:   eval "\$('$q/bin/ape' '$q/bin/cosmocc-env.exe' activate sh)"
EOF
