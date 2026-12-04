#!/bin/sh
# GNU sed
ROOT=$(cd "$(dirname "$0")/.." && pwd)
. "$ROOT/lib.sh"

USES="sed"

build() {
  src sed
  configure_ sed "$SRC/sed" --disable-nls --disable-acl --without-selinux
  # make also builds gnulib-tests, gnulib's own tests, which nothing here runs or installs and
  # which aren't all ported to Cosmopolitan (sed 4.10's getlocalename_l-unsafe.c): leave them out
  make SUBDIRS="$(sed -n 's/^SUBDIRS = //p' Makefile | sed 's/ *gnulib-tests//')"
  install -Dm755 -t "$P/posix/bin" sed/sed
}

tool
