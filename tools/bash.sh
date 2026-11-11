#!/bin/sh
# GNU bash, with its bundled readline and termcap
ROOT=$(cd "$(dirname "$0")/.." && pwd)
. "$ROOT/lib.sh"

USES="bash"

build() {
  src bash
  configure_ bash "$SRC/bash" --prefix="$P" --without-bash-malloc --disable-nls
  make
  mkdir -p "$P/bin"
  cp bash "$P/bin/"
}

tool
