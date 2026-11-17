#!/bin/sh
# Build the library modes beyond default and tiny, which the seed provides.
ROOT=$(cd "$(dirname "$0")/.." && pwd)
. "$ROOT/lib.sh"

USES="cosmocc cosmopolitan tzcode tzdata"

build() {
  src cosmocc  # its make drives cosmo's build
  libc_src
  cp -R "$SEED/include/third_party/aarch64" "$SEED/include/third_party/intel" \
    "$SRC/cosmopolitan/third_party/"  # GCC 16's intrinsics headers, see seed.sh
  for mode in sysv dbg optlinux tinylinux; do
    libc_mode "$SEED" "$P" "$mode"
  done
}

job "$O/$ARCH/tools/libc" "$SEED/.key"
