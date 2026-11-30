#!/bin/sh
# GNU gzip
ROOT=$(cd "$(dirname "$0")/.." && pwd)
. "$ROOT/lib.sh"

USES="gzip"

build() {
  src gzip
  tool_pgo gzip_train gzip_build
  install -Dm755 -t "$P/posix/bin" gzip
  ln -s gzip "$P/posix/bin/gunzip"
  ln -s gzip "$P/posix/bin/zcat"
}

gzip_build() {
  configure_ gzip "$SRC/gzip"
  # Use argv[0] to select gunzip or zcat when invoked through a link.
  make CPPFLAGS="$CPPFLAGS -DGNU_STANDARD=0"
}

# compressing at -9 and the default -6, and decompressing
gzip_train() {
  local c f o
  c=$B/pgo-gzip/corpus
  pgo_corpus "$c"
  for f in "$c/code" "$c/text"; do
    for o in -9 -6; do
      run_built "$B/gzip/gzip" $o -c "$f" >"$f.gz"
      run_built "$B/gzip/gzip" -d -c "$f.gz" | cmp - "$f"
    done
  done
}

tool
