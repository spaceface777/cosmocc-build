#!/bin/sh
# GNU coreutils, built as a single multicall executable, hashing (md5sum, sha*sum, cksum -a)
# through the deps job's OpenSSL, as distributions build it: on x86-64, its SHA-NI code
ROOT=$(cd "$(dirname "$0")/.." && pwd)
. "$ROOT/lib.sh"

USES="coreutils"
NEEDS="deps"

build() {
  deps_use
  src coreutils
  export CPPFLAGS="${CPPFLAGS:-} -I$D/include" LDFLAGS="$LDFLAGS -L$D/lib"
  # The Debian CI image runs configure as root.
  FORCE_UNSAFE_CONFIGURE=1 configure_ coreutils "$SRC/coreutils" --prefix="$P/posix" --enable-single-binary=symlinks \
    --enable-no-install-program=hostid --disable-nls --disable-xattr --disable-acl --without-selinux \
    --with-openssl=yes
  make install-exec
}

tool
