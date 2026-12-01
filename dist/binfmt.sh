#!/bin/sh
# binfmt.sh [--remove]: let every program on this Linux machine start APE programs, such as the
# bundle's commands. Without it, only shells (and Cosmopolitan programs) can: the kernel itself
# can't start an APE, so a program that starts one directly, such as Python's subprocess, fails, or
# runs a host command of the same name further on PATH. This installs the bundle's APE loader as
# /usr/bin/ape and registers it with binfmt_misc, now and, with systemd, at every boot
# (/etc/binfmt.d/ape.conf), as upstream's ape/apeinstall.sh does. --remove undoes it. Runs sudo
# unless it runs as root. install.sh offers it.
set -eu
root=$(cd "$(dirname "$0")/../.." && pwd)

die() {
  echo "binfmt.sh: $*" >&2
  exit 1
}

[ "$(uname -s)" = Linux ] || die "only Linux has binfmt_misc"
case $(uname -m) in
  x86_64|amd64) loader=$root/bin/ape-x86_64.elf ;;
  aarch64|arm64) loader=$root/bin/ape-aarch64.elf ;;
  *) die "unsupported CPU: $(uname -m)" ;;
esac
if [ "$(id -u)" -eq 0 ]; then
  sudo=
elif command -v sudo >/dev/null 2>&1; then
  sudo=sudo
elif command -v doas >/dev/null 2>&1; then
  sudo=doas
else
  die "needs root, sudo or doas"
fi
m=/proc/sys/fs/binfmt_misc
# F: the kernel opens the loader now, so that it serves containers and chroots too. P (Linux 5.12
# and later): the program gets the name that it was started by, as a multicall program needs.
flags=F
if printf '%s\n%s\n' 5.12 "$(uname -r)" | sort -CV; then
  flags=FP
fi
conf=":APE:M::MZqFpD::/usr/bin/ape:$flags
:APE-jart:M::jartsr::/usr/bin/ape:$flags"

# shellcheck disable=SC2016
$sudo sh -eu -c '
  m=$1 loader=$2 conf=$3 remove=$4
  if [ ! -e "$m/register" ]; then
    [ -e "$m" ] || modprobe binfmt_misc
    mount -t binfmt_misc binfmt_misc "$m"
  fi
  for e in APE APE-jart; do
    [ ! -e "$m/$e" ] || echo -1 >"$m/$e"
  done
  if [ "$remove" = 1 ]; then
    rm -f /etc/binfmt.d/ape.conf /usr/bin/ape
    exit
  fi
  install -m 755 "$loader" /usr/bin/.ape.$$  # (a new file: the old one may be running)
  mv -f /usr/bin/.ape.$$ /usr/bin/ape
  printf "%s\n" "$conf" | while read -r line; do printf "%s\n" "$line" >"$m/register"; done
  [ "$(cat "$m/status")" = enabled ] || echo 1 >"$m/status"
  if [ -d /etc/binfmt.d ] || [ -d /run/systemd/system ]; then
    mkdir -p /etc/binfmt.d
    printf "# APE programs (Actually Portable Executables), by the cosmocc bundle'"'"'s binfmt.sh\n%s\n" \
      "$conf" >/etc/binfmt.d/ape.conf
  fi
' sh "$m" "$loader" "$conf" "$([ "${1:-}" = --remove ] && echo 1 || echo 0)"
