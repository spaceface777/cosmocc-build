#!/bin/sh
# GNU grep
ROOT=$(cd "$(dirname "$0")/.." && pwd)
. "$ROOT/lib.sh"

USES="grep"

build() {
  src grep
  configure_ grep "$SRC/grep" --disable-nls --disable-perl-regexp
  make
  install -Dm755 -t "$P/posix/bin" src/grep
}

tool
