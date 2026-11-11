#!/bin/sh
# GNU make
ROOT=$(cd "$(dirname "$0")/.." && pwd)
. "$ROOT/lib.sh"

USES="make"

build() {
  autotools make --prefix="$P" --disable-nls
}

tool
