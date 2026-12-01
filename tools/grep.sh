#!/bin/sh
# GNU grep, with -P through the deps job's static PCRE2
ROOT=$(cd "$(dirname "$0")/.." && pwd)
. "$ROOT/lib.sh"

USES="grep"
NEEDS="deps"

build() {
  deps_use
  src grep
  export PCRE_CFLAGS="-I$D/include" PCRE_LIBS="$D/lib/libpcre2-8.a"
  configure_ grep "$SRC/grep" --disable-nls --enable-perl-regexp
  make
  install -Dm755 -t "$P/posix/bin" src/grep
}

tool
