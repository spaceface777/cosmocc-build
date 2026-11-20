#!/bin/sh
# The pico boards' C library: picolibc, built by the llvm job's clang for each bare-metal variant
# in its lib/clang-runtimes/multilib.yaml, into lib/clang-runtimes/<variant>/{include,lib}, where
# clang looks for it, as the Zephyr SDK's clang ships it. Firmware built by this toolchain is C
# only: no libc++ (NOTES.md, "picolibc for the pico boards").
ROOT=$(cd "$(dirname "$0")/.." && pwd)
. "$ROOT/lib.sh"

USES="picolibc"
NEEDS="llvm"  # ci.sh fetches the llvm job's output first, and this job's key covers its key

# The Zephyr SDK GCC's picolibc options (its picolibc.h), at -Oz, the size that Zephyr builds
# its own code at. Native objects only, not LTO's: a CONFIG_LTO firmware links the library as
# it is (NOTES.md, "picolibc for the pico boards").
OPTIONS="-Dmultilib=false -Dspecsdir=none -Dtests=false -Dincludedir=include -Dlibdir=lib
  -Dsysroot-install=false -Dsemihost=true -Dassert-verbose=false -Dfast-strcmp=true
  -Dformat-default=double -Dthread-local-storage=true -Dtls-model=local-exec"
CFLAGS_PICOLIBC="-Oz -g"

# variant <dir> <flag>...: build and install picolibc for one multilib.yaml variant, with the flags
# by which clang selects it
variant() {
  dir=$1
  shift
  w=$B/picolibc-$dir
  rm -rf "$w"
  mkdir -p "$w"
  {
    echo "[binaries]"
    printf "c = ['%s'" "$LLVM/bin/clang"
    for f; do printf ", '%s'" "$f"; done
    echo ", '-nostdlib']"
    echo "ar = '$LLVM/bin/llvm-ar'"
    echo "nm = '$LLVM/bin/llvm-nm'"
    echo "strip = '$LLVM/bin/llvm-strip'"
    echo "[host_machine]"
    echo "system = 'none'"
    echo "cpu_family = 'arm'"
    echo "cpu = 'arm'"
    echo "endian = 'little'"
    echo "[properties]"
    echo "skip_sanity_check = true"
  } >"$w/cross.txt"
  env -u CFLAGS -u CXXFLAGS -u CPPFLAGS -u LDFLAGS meson setup --cross-file "$w/cross.txt" \
    --prefix="$P/lib/clang-runtimes/$dir" --buildtype=plain -Dc_args="$CFLAGS_PICOLIBC" \
    -Dc_link_args=-fuse-ld=lld $OPTIONS "$w" "$SRC/picolibc"
  ninja -C "$w" install
}

build() {
  LLVM=$O/$ARCH/tools/llvm
  src picolibc
  # each variant's Dir and its Flags list ("Flags: [--target=..., -mfpu=...]")
  sed -n -e 's/^- Dir: //p' -e 's/^  Flags: \[\(.*\)\]$/\1/p' \
    "$LLVM/lib/clang-runtimes/multilib.yaml" | tr -d , | paste - - | while read -r dir flags; do
    log "picolibc $dir"
    variant "$dir" $flags
  done
}

# as tool(), with the llvm job's key too: a new clang rebuilds the library
T=picolibc
log "$T ($ARCH)"
job "$O/$ARCH/tools/$T" "$LIBC/.key" "$O/$ARCH/tools/llvm/.key"
