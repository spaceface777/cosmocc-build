#!/bin/sh
# GNU diffutils
ROOT=$(cd "$(dirname "$0")/.." && pwd)
. "$ROOT/lib.sh"

USES="diffutils"

build() {
  src diffutils
  configure_ diffutils "$SRC/diffutils" --disable-nls
  # make also builds gnulib-tests, gnulib's own tests, which nothing here runs or installs and
  # which aren't all ported to Cosmopolitan (diffutils 3.12's pthread-rwlock.c): leave them out
  make SUBDIRS="$(sed -n 's/^SUBDIRS = //p' Makefile | sed 's/ *gnulib-tests//')"
  install -Dm755 -t "$P/posix/bin" src/cmp src/diff src/diff3 src/sdiff
}

tool
