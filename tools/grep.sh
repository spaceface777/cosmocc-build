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
  # make also builds gnulib-tests, gnulib's own tests, which nothing here runs or installs and
  # which aren't all ported to Cosmopolitan (grep 3.12's getlocalename_l-unsafe.c): leave them out
  make SUBDIRS="$(sed -n 's/^SUBDIRS = //p' Makefile | sed 's/ *gnulib-tests//')"
  install -Dm755 -t "$P/posix/bin" src/grep
}

tool
