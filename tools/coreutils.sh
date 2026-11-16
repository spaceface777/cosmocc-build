#!/bin/sh
# GNU coreutils, built as a single multicall executable
ROOT=$(cd "$(dirname "$0")/.." && pwd)
. "$ROOT/lib.sh"

USES="coreutils"

build() {
  src coreutils
  # The Debian CI image runs configure as root.
  FORCE_UNSAFE_CONFIGURE=1 configure_ coreutils "$SRC/coreutils" --prefix="$P/posix" --enable-single-binary=symlinks \
    --enable-no-install-program=hostid --disable-nls --disable-xattr --disable-acl --without-selinux
  make install-exec
}

tool
