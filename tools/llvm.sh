#!/bin/sh
# The packages' compilers: clang, lld and the llvm binutils as one multicall program, bin/llvm, with
# a link for each tool, for x86-64, AArch64 and ARM (NOTES.md, "Clang and lld instead of GCC and
# binutils"); clang's own headers; compiler-rt's profile runtime and the pico boards' builtins;
# and clang-format, installed as clang-format-<major> plus a clang-format link
ROOT=$(cd "$(dirname "$0")/.." && pwd)
. "$ROOT/lib.sh"

USES="llvm zlib zstd"

# PGO (NOTES.md, "LLVM's PGO profile"), IR PGO, one of:
# - LLVM_PGO_GENERATE=<dir>: instrumented, writing its counts to <dir> (pgo.sh, the training's
#   compiler), as the output llvm-instr
# - LLVM_PGO_USE=<profile>: optimized with that profile (pgo.sh, from a fresh training), as the
#   output llvm-pgo
# - otherwise sources.txt's profile for this architecture, when one is pinned
# Without any, ThinLTO alone. A profile from older sources only loses precision, so its mismatch
# warnings stay warnings.
PGO=
PGO_USE=
mkdir -p "$B"
if [ -n "${LLVM_PGO_GENERATE:-}" ]; then
  TOOL=llvm-instr
  PGO="-fprofile-generate=$LLVM_PGO_GENERATE"
  echo "$PGO" >"$B/llvm-instr.pgo"  # the directory is in the binary, so in its key
  KEY_FILES=$B/llvm-instr.pgo
elif [ -n "${LLVM_PGO_USE:-}" ]; then
  TOOL=llvm-pgo
  PGO_USE=$LLVM_PGO_USE
  KEY_FILES=$PGO_USE
elif grep -q "^llvm-profile-$ARCH " "$ROOT/sources.txt"; then
  USES="$USES llvm-profile-$ARCH"
  PGO_USE=$SRC/llvm-profile-$ARCH/llvm.profdata
fi
if [ -n "$PGO_USE" ]; then
  PGO="-fprofile-use=$PGO_USE -Wno-profile-instr-out-of-date"
  PGO="$PGO -Wno-profile-instr-unprofiled -Wno-profile-instr-missing"
fi

# pgo_paths <profile>: IR PGO names each file-local function (static, or in an anonymous
# namespace) by the path of its source file, as the compiler got it. A profile trained on LLVM's
# sources elsewhere than $SRC/llvm has none of their counts here: a third of its functions.
# Count them, and refuse a fresh profile (LLVM_PGO_USE) that has any.
pgo_paths() {
  "$SEED/bin/llvm-profdata" show --all-functions "$1" | sed -n 's/^  \(.*\);.*:$/\1/p' |
    sort | uniq -c | sort -rn >"$B/llvm-pgo-paths"
  total=$(awk '{ n += $1 } END { print n + 0 }' "$B/llvm-pgo-paths")
  other=$(grep -v " $SRC/llvm/" "$B/llvm-pgo-paths" | awk '{ n += $1 } END { print n + 0 }')
  log "profile: $total file-local functions, $other of them from sources elsewhere than $SRC/llvm"
  if [ "$other" -gt 0 ]; then
    grep -v " $SRC/llvm/" "$B/llvm-pgo-paths" | head -3
    if [ -n "${LLVM_PGO_USE:-}" ]; then
      echo "llvm.sh: the profile was trained on sources at another path" >&2
      exit 1
    fi
  fi
}

# LLVM's internal checks: they found -fportcosmo's unmarked variables while the move from GCC was
# new. Off, now that the C library, the tools and the pico firmware build with it.
ASSERTIONS=OFF

# ThinLTO, as every tool. GCC's whole-program link of bin/llvm ran out of memory on the arm64
# runner and out of time (4h) on the amd64 one (NOTES.md, "Clang and lld instead of GCC and
# binutils"); with the seed's clang and lld the whole job takes 40 minutes in an 8-CPU, 8 GB arm64
# container.
LTO="-flto=thin"

# multicall tools that the packages don't ship (Darwin, Windows and debuginfod tools, ...);
# lld's other flavours (lld-link, ld64.lld, wasm-ld) are lld itself
UNUSED_TOOLS="DSYMUTIL LLVM_CGDATA LLVM_DEBUGINFOD LLVM_DEBUGINFOD_FIND LLVM_DWP LLVM_GSYMUTIL
  LLVM_IFS LLVM_LIBTOOL_DARWIN LLVM_LIPO LLVM_ML LLVM_OFFLOAD_BINARY LLVM_RC SANCOV"

# the multicall program's tools that the packages ship, as links to bin/llvm
TOOLS="clang clang++ clang-cpp ld.lld llvm-ar llvm-ranlib llvm-nm llvm-objcopy llvm-strip
  llvm-objdump llvm-readobj llvm-readelf llvm-size llvm-symbolizer llvm-addr2line llvm-cxxfilt
  llvm-profdata"

# The bare-metal ABIs that ship compiler-rt's builtins, as <variant> <target> <flags>: the pico 2
# (Cortex-M33) without and with its FPU, and the pico (Cortex-M0+). clang picks the variant from
# its flags with lib/clang-runtimes/multilib.yaml, also for --target=arm-none-eabi -mcpu=..., as
# Zephyr calls it. Firmware gets its C library from Zephyr (picolibc), built from source.
BAREMETAL="thumbv8m.main_soft_nofp thumbv8m.main-unknown-none-eabi -mfloat-abi=soft
  thumbv8m.main_hard_fpv5_sp_d16 thumbv8m.main-unknown-none-eabihf -mfloat-abi=hard,-mfpu=fpv5-sp-d16
  thumbv6m_soft_nofp thumbv6m-unknown-none-eabi -mfloat-abi=soft"

# runtimes <bin> <sysroot> <prefix> <builddir>: compiler-rt, built by <bin>/clang: the profile
# runtime of both cosmo targets (-fprofile-generate, for PGO), against <sysroot>'s C library,
# into clang's resource directory under <prefix>, and the BAREMETAL builtins into
# <prefix>/lib/clang-runtimes. The archives are code for the targets, not for this host.
runtimes() {
  bin=$1 sysroot=$2 prefix=$3 build=$4
  res=$prefix/lib/clang/$("$bin/clang" -dumpversion | cut -d. -f1)

  # The C library hides madvise() & co. without _GNU_SOURCE, which the runtime only sets itself
  # (as _DEFAULT_SOURCE) under __linux__, which cosmo's normalize.inc undefines. The target and
  # sysroot are in the flags too: CMake identifies the compiler with the flags alone, and only
  # adds its own --target and --sysroot once it knows it's clang; a cosmo target without the
  # sysroot has no normalize.inc, which it includes first, and CMake then gives up on clang
  for a in x86_64 aarch64; do
    f="--target=$a-unknown-linux-cosmo --sysroot=$sysroot"
    rt "profile-$a" -DCMAKE_SYSTEM_NAME=Linux -DCMAKE_SYSROOT="$sysroot" \
      -DCMAKE_C_COMPILER_TARGET=$a-unknown-linux-cosmo \
      -DCMAKE_CXX_COMPILER_TARGET=$a-unknown-linux-cosmo -DCMAKE_C_FLAGS="$f -D_GNU_SOURCE" \
      -DCMAKE_CXX_FLAGS="$f" -DCMAKE_ASM_FLAGS="$f" \
      -DCOMPILER_RT_BUILD_PROFILE=ON -DCOMPILER_RT_INSTALL_PATH="$res"
  done

  mkdir -p "$prefix/lib/clang-runtimes"
  y=$prefix/lib/clang-runtimes/multilib.yaml
  printf 'MultilibVersion: 1.0\nVariants:\n' >"$y"
  echo $BAREMETAL | xargs -n 3 | while read -r dir target flags; do
    f=$(echo "$flags" | tr , ' ')
    # compiler-rt knows the M-profile architectures as armv8m.main & co., clang's multilib flags
    # (the effective triple) as thumbv8m.main & co.: the same code, as they only run Thumb
    t=arm${target#thumb}
    rt "builtins-$dir" -DCMAKE_SYSTEM_NAME=Generic -DCOMPILER_RT_BAREMETAL_BUILD=ON \
      -DCMAKE_C_COMPILER_TARGET=$t -DCMAKE_CXX_COMPILER_TARGET=$t -DCMAKE_ASM_COMPILER_TARGET=$t \
      -DCMAKE_C_FLAGS="--target=$t -mthumb $f" -DCMAKE_CXX_FLAGS="--target=$t -mthumb $f" \
      -DCMAKE_ASM_FLAGS="--target=$t -mthumb $f" -DCOMPILER_RT_BUILD_BUILTINS=ON \
      -DCOMPILER_RT_INSTALL_PATH="$build/rt-builtins-$dir/install"
    mkdir -p "$prefix/lib/clang-runtimes/$dir/lib"
    cp "$build/rt-builtins-$dir/install/lib/$t/libclang_rt.builtins.a" \
      "$prefix/lib/clang-runtimes/$dir/lib/"
    fpu=$(echo "$f" | sed -n 's/.*\(-mfpu=[^ ]*\).*/\1/p')
    printf -- '- Dir: %s\n  Flags: [--target=%s, %s]\n' "$dir" "$target" "${fpu:--mfpu=none}" >>"$y"
  done
}

# rt <name> <cmake args>...: build and install compiler-rt in <builddir>/rt-<name>, with nothing
# but what the arguments turn on, and the tool job's flags (for the seed's compiler) left out
rt() {
  d=$build/rt-$1
  shift
  rm -rf "$d"
  env -u CFLAGS -u CXXFLAGS -u CPPFLAGS -u LDFLAGS cmake -S "$SRC/llvm/compiler-rt" -B "$d" \
    -DCMAKE_BUILD_TYPE=Release -DCMAKE_C_COMPILER="$bin/clang" -DCMAKE_CXX_COMPILER="$bin/clang++" \
    -DCMAKE_ASM_COMPILER="$bin/clang" -DCMAKE_AR="$bin/llvm-ar" -DCMAKE_NM="$bin/llvm-nm" \
    -DCMAKE_RANLIB="$bin/llvm-ranlib" -DCMAKE_TRY_COMPILE_TARGET_TYPE=STATIC_LIBRARY \
    -DCMAKE_MAKE_PROGRAM="$(command -v make)" -DCMAKE_FIND_ROOT_PATH_MODE_PROGRAM=NEVER \
    -DCOMPILER_RT_DEFAULT_TARGET_ONLY=ON -DLLVM_ENABLE_PER_TARGET_RUNTIME_DIR=ON \
    -DCOMPILER_RT_BUILD_BUILTINS=OFF -DCOMPILER_RT_BUILD_CRT=OFF \
    -DCOMPILER_RT_BUILD_CTX_PROFILE=OFF -DCOMPILER_RT_BUILD_GWP_ASAN=OFF \
    -DCOMPILER_RT_BUILD_LIBFUZZER=OFF -DCOMPILER_RT_BUILD_MEMPROF=OFF \
    -DCOMPILER_RT_BUILD_ORC=OFF -DCOMPILER_RT_BUILD_PROFILE=OFF \
    -DCOMPILER_RT_BUILD_SANITIZERS=OFF -DCOMPILER_RT_BUILD_XRAY=OFF "$@"
  env -u CFLAGS -u CXXFLAGS -u CPPFLAGS -u LDFLAGS make -C "$d" install
}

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
  case " $USES " in
    *" llvm-profile-$ARCH "*) src "llvm-profile-$ARCH" ;;
  esac
  if [ -n "$PGO_USE" ]; then
    pgo_paths "$PGO_USE"
  fi
  # the compilers', not the runtimes' (rt() leaves these out) nor zlib's and zstd's
  export CFLAGS="$CFLAGS $PGO" CXXFLAGS="$CXXFLAGS $PGO" LDFLAGS="$LDFLAGS $PGO"
  # -O2, after the tool flags' -Os: the compilers' speed matters more than their size
  cmake_ "$SRC/llvm/llvm" -DCMAKE_BUILD_TYPE=Release -DCMAKE_C_FLAGS_RELEASE="-O2 -DNDEBUG" \
    -DCMAKE_CXX_FLAGS_RELEASE="-O2 -DNDEBUG" -DLLVM_ENABLE_PROJECTS="clang;lld" \
    -DLLVM_TARGETS_TO_BUILD="X86;AArch64;ARM" -DLLVM_TOOL_LLVM_DRIVER_BUILD=ON \
    -DLLVM_HOST_TRIPLE=$ARCH-unknown-linux-cosmo -DLLVM_DEFAULT_TARGET_TRIPLE=$ARCH-unknown-linux-cosmo \
    -DCLANG_DEFAULT_LINKER=lld \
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

  runtimes "$P/bin" "$SEED" "$P" "$B"
}

tool
