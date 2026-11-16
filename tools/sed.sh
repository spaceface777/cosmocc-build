#!/bin/sh
# GNU sed
ROOT=$(cd "$(dirname "$0")/.." && pwd)
. "$ROOT/lib.sh"

USES="sed"

build() {
  src sed
  configure_ sed "$SRC/sed" --disable-nls --disable-acl --without-selinux
  make
  install -Dm755 -t "$P/posix/bin" sed/sed
}

tool
