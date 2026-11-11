#!/bin/sh
# ninja
ROOT=$(cd "$(dirname "$0")/.." && pwd)
. "$ROOT/lib.sh"

USES="ninja"

build() {
  src ninja
  cmake_ "$SRC/ninja" -DBUILD_TESTING=OFF
  make install
}

tool
