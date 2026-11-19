#!/bin/sh
# The packages' compilers: clang, lld and the llvm binutils as one multicall program, bin/llvm, with
# a link for each tool, for x86-64, AArch64 and ARM (NOTES.md, "Clang and lld instead of GCC and
# binutils"); clang's own headers; and clang-format, installed as clang-format-<major> plus a
# clang-format link
ROOT=$(cd "$(dirname "$0")/.." && pwd)
. "$ROOT/lib.sh"

USES="llvm zlib zstd"

# LLVM's internal checks, while the move from GCC is new: they found -fportcosmo's unmarked
# variables, which a build without them ignores. OFF once the simulator and firmware build with it.
ASSERTIONS=ON

# no LTO: GCC's whole-program link of bin/llvm ran out of memory on the arm64 runner and out of
# time (4h) on the amd64 one (NOTES.md, "Clang and lld instead of GCC and binutils")
LTO=

# multicall tools that the packages don't ship (Darwin, Windows and debuginfod tools, ...);
# lld's other flavours (lld-link, ld64.lld, wasm-ld) are lld itself
UNUSED_TOOLS="DSYMUTIL LLVM_CGDATA LLVM_DEBUGINFOD LLVM_DEBUGINFOD_FIND LLVM_DWP LLVM_GSYMUTIL
  LLVM_IFS LLVM_LIBTOOL_DARWIN LLVM_LIPO LLVM_ML LLVM_OFFLOAD_BINARY LLVM_RC SANCOV"

# the multicall program's tools that the packages ship, as links to bin/llvm
TOOLS="clang clang++ clang-cpp ld.lld llvm-ar llvm-ranlib llvm-nm llvm-objcopy llvm-strip
  llvm-objdump llvm-readobj llvm-readelf llvm-size llvm-symbolizer llvm-addr2line llvm-cxxfilt"

build() {
  # lld reads the x86-64 libc's debug sections, which are zlib-compressed
  src zlib
  rm -rf "$B/zlib"
  mkdir -p "$B/zlib"
  cd "$B/zlib"
  "$SRC/zlib/configure" --static --prefix="$D"
  make install

  # zstd's x86 assembly builds to an object without symbols under cosmo, which cosmocc rejects
  src zstd
  cd "$SRC/zstd/lib"
  make ZSTD_NO_ASM=1 PREFIX="$D" install-static install-includes

  src llvm
  cmake_ "$SRC/llvm/llvm" -DCMAKE_BUILD_TYPE=MinSizeRel -DLLVM_ENABLE_PROJECTS="clang;lld" \
    -DLLVM_TARGETS_TO_BUILD="X86;AArch64;ARM" -DLLVM_TOOL_LLVM_DRIVER_BUILD=ON \
    -DLLVM_HOST_TRIPLE=$ARCH-unknown-linux-cosmo -DLLVM_DEFAULT_TARGET_TRIPLE=$ARCH-unknown-linux-cosmo \
    -DLLVM_ENABLE_ASSERTIONS=$ASSERTIONS -DLLVM_PARALLEL_LINK_JOBS=1 -DLLVM_INCLUDE_TESTS=OFF \
    -DLLVM_INCLUDE_BENCHMARKS=OFF -DLLVM_INCLUDE_EXAMPLES=OFF -DLLVM_INCLUDE_DOCS=OFF \
    -DCLANG_INCLUDE_TESTS=OFF -DCLANG_INCLUDE_DOCS=OFF \
    -DLLVM_ENABLE_ZLIB=FORCE_ON -DLLVM_ENABLE_ZSTD=FORCE_ON -DLLVM_USE_STATIC_ZSTD=ON \
    -DLLVM_ENABLE_LIBXML2=OFF -DLLVM_ENABLE_LIBEDIT=OFF -DLLVM_ENABLE_LIBPFM=OFF \
    -DLLVM_ENABLE_CURL=OFF -DLLVM_ENABLE_HTTPLIB=OFF -DLLVM_ENABLE_PIC=OFF \
    -DCLANG_TOOL_CLANG_INSTALLAPI_BUILD=OFF -DCLANG_TOOL_CLANG_SCAN_DEPS_BUILD=OFF \
    -DCLANG_TOOL_OFFLOAD_ARCH_BUILD=OFF \
    $(for t in $UNUSED_TOOLS; do echo "-DLLVM_TOOL_${t}_BUILD=OFF"; done)
  make install-llvm-driver install-clang-resource-headers install-clang-format

  # install-llvm-driver links every tool in bin/llvm (clang-cl, lld-link, wasm-ld, ...): keep
  # only the packages' tools
  tools=" $(echo $TOOLS) "
  for f in "$P"/bin/*; do
    [ -L "$f" ] || continue
    case $(readlink "$f") in
      llvm | */llvm) [ "${tools#* ${f##*/} }" != "$tools" ] || rm "$f" ;;
    esac
  done
  for t in $TOOLS; do
    [ -e "$P/bin/$t" ] || ln -s llvm "$P/bin/$t"
  done

  v=$(sed -n 's/.*set(LLVM_VERSION_MAJOR \([0-9]*\)).*/\1/p' "$SRC/llvm/cmake/Modules/LLVMVersion.cmake")
  mv "$P/bin/clang-format" "$P/bin/clang-format-$v"
  ln -s "clang-format-$v" "$P/bin/clang-format"
}

tool
