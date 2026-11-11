#!/bin/sh
# libc job: build one of cosmopolitan's other library modes (sysv, dbg, optlinux, tinylinux;
# the seed builds the default and tiny ones) with the seed compiler, into $O/$ARCH/libc/<mode>.
# Only the package needs these, so they build in parallel with the tools.
ROOT=$(cd "$(dirname "$0")" && pwd)
. "$ROOT/lib.sh"

MODE=${1:?usage: $0 <mode>}
USES="cosmocc cosmopolitan"

build() {
  src cosmocc  # its make drives cosmo's build
  libc_src
  cp -R "$SEED/include/third_party/aarch64" "$SEED/include/third_party/intel" \
    "$SRC/cosmopolitan/third_party/"  # GCC 16's intrinsics headers, see seed.sh
  libc_mode "$SEED" "$P" "$MODE"
}

job "$O/$ARCH/libc/$MODE" "$SEED/.key"
