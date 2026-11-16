#!/bin/sh
# GNU gzip
ROOT=$(cd "$(dirname "$0")/.." && pwd)
. "$ROOT/lib.sh"

USES="gzip"

build() {
  src gzip
  configure_ gzip "$SRC/gzip"
  # Use argv[0] to select gunzip or zcat when invoked through a link.
  make CPPFLAGS="$CPPFLAGS -DGNU_STANDARD=0"
  install -Dm755 -t "$P/posix/bin" gzip
  ln -s gzip "$P/posix/bin/gunzip"
  ln -s gzip "$P/posix/bin/zcat"
}

tool
