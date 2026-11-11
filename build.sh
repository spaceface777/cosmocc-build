#!/bin/sh
# Build a GCC 16 Cosmopolitan toolchain and tools, one architecture slice at a time.
#
#   ./build.sh seed           # stage1 compiler (built by cosmocc 4.0.2) + cosmopolitan libc
#   ./build.sh tool <name>    # build <name> with the seed, as an $ARCH slice
#   ./build.sh package        # join both slices into fat APE binaries + tarball
#
# ARCH defaults to the host (aarch64|x86_64); all output goes to $O (default ./o).
set -eu

# --- pinned sources: name url sha256 (unpacked into $SRC/<name>) ------------
GCC_V=16.2.0  # also used for install paths
GNU=https://ftp.gnu.org/gnu GH=https://github.com
SOURCES="
cosmocc       $GH/jart/cosmopolitan/releases/download/4.0.2/cosmocc-4.0.2.zip                       85b8c37a406d862e656ad4ec14be9f6ce474c1b436b9615e91a55208aced3f44
cosmopolitan  $GH/jart/cosmopolitan/archive/aefad27c09ffda64c6ac64bd69f758e9f9c7b91d.tar.gz         2ad113d1735280479183fee0a6b65159ca1999005a69b6d06cd5ec945e3fa32c
gcc           $GNU/gcc/gcc-$GCC_V/gcc-$GCC_V.tar.xz                                                 e6738e29597f733270731aa90600f37ffdc045079dfc27ec7e8192cc81085c3e
gmp           https://gcc.gnu.org/pub/gcc/infrastructure/gmp-6.3.0.tar.bz2                          ac28211a7cfb609bae2e2c8d6058d66c8fe96434f740cf6fe2e47b000d1c20cb
mpfr          https://gcc.gnu.org/pub/gcc/infrastructure/mpfr-4.2.2.tar.bz2                         9ad62c7dc910303cd384ff8f1f4767a655124980bb6d8650fe62c815a231bb7b
mpc           https://gcc.gnu.org/pub/gcc/infrastructure/mpc-1.3.1.tar.gz                           ab642492f5cf882b74aa0cb730cd410a81edcdbec895183ce930e706c1c759b8
binutils      $GNU/binutils/binutils-2.47.tar.xz                                                    154ab23b60070e8f27013c22977f1129425d67d1e8acd6e13010e617811e4cff
make          $GNU/make/make-4.4.1.tar.gz                                                           dd16fb1d67bfab79a72f5e8390735c49e3e8e70b4945a15ab1f81ddb78658fb3
ninja         $GH/ninja-build/ninja/archive/refs/tags/v1.13.2.tar.gz                                974d6b2f4eeefa25625d34da3cb36bdcebe7fbce40f4c16ac0835fd1c0cbae17
ccache        $GH/ccache/ccache/releases/download/v4.14.3/ccache-4.14.3.tar.xz                      e1999132cf7dbce48de7d946b767f3e26ea09adcb5daa4a7103a8fa09ee0637d
cmake         $GH/Kitware/CMake/releases/download/v4.4.5/cmake-4.4.5.tar.gz                         a0c54c88abb8078dd8eccadb717fc6bb194bf18e7d44c86309910288886e04e2
git           https://mirrors.edge.kernel.org/pub/software/scm/git/git-2.56.1.tar.xz                f0b0bf89264b9bd2e1c640363e7529643989da76281600473c50745cd34a607f
zlib          $GH/madler/zlib/releases/download/v1.4/zlib-1.4.tar.xz                                4f11c512053d7bab8d9e9b89bde3575add3e4c50a383b42ef6cb837035fc5a7c
openssl       $GH/openssl/openssl/releases/download/openssl-4.1.0/openssl-4.1.0.tar.gz              50c17baf54cb008f6ce42d50deb4b28050a1aad711636cabd4b241c7e90cc2fd
curl          $GH/curl/curl/releases/download/curl-8_23_0/curl-8.23.0.tar.xz                        8dadd7d2536a314f982ad05a651b713f426bf7d02cc2c76cffb9796f2218e6c5
llvm          $GH/llvm/llvm-project/releases/download/llvmorg-22.1.8/llvm-project-22.1.8.src.tar.xz 922f1817a0df7b1489272d18134ee0087a8b068828f87ac63b9861b1a9965888
"

# --- environment -------------------------------------------------------------
ROOT=$(cd "$(dirname "$0")" && pwd)
ARCH=${ARCH:-$(uname -m)}; [ "$ARCH" = arm64 ] && ARCH=aarch64
O=${O:-$ROOT/o}; DL=$O/dl; SRC=$O/src; B=$O/$ARCH/build
BOOT=$SRC/cosmocc               # bootstrap toolchain: cosmocc 4.0.2 (fat APE, runs anywhere)
SEED=$O/$ARCH/seed              # stage1 toolchain: GCC 16 + new libc, cosmocc layout
J=${J:-$(nproc)}
export LC_ALL=C SOURCE_DATE_EPOCH=0 MAKEINFO=true
LTO="-flto=auto -ffat-lto-objects"  # fat objects: LTO is optional for whoever links them
log() { printf '\033[1m== %s\033[0m\n' "$*" >&2; }

src() { # src <name>...: download, verify and unpack sources into $SRC/<name> (once)
  for n; do
    [ -d "$SRC/$n" ] && continue
    set -- $(echo "$SOURCES" | grep "^$n ")
    mkdir -p "$DL" "$SRC/$n.tmp"
    [ -f "$DL/$n" ] || curl -fsSL --retry 3 -o "$DL/$n" "$2"
    echo "$3  $DL/$n" | sha256sum -c --quiet
    case $2 in *.zip) unzip -q -d "$SRC/$n.tmp" "$DL/$n";;
                   *) tar -C "$SRC/$n.tmp" --strip-components=1 -xf "$DL/$n";; esac
    [ ! -f "$ROOT/patches/$n.patch" ] || patch -s -d "$SRC/$n.tmp" -p1 <"$ROOT/patches/$n.patch"
    mv "$SRC/$n.tmp" "$SRC/$n"
  done
}

src_gcc() { # gcc (with in-tree gmp/mpfr/mpc) and binutils
  src gcc gmp mpfr mpc binutils; for p in gmp mpfr mpc; do ln -sfn ../$p "$SRC/gcc/$p"; done
}

# out-of-tree autotools helpers; logs stay in $B/<name>
configure_() { # configure_ <name> <srcdir> [args...]: fresh configure, then cd into the build dir
  rm -rf "$B/$1"; mkdir -p "$B/$1"; cd "$B/$1"; s=$2; shift 2
  "$s/configure" "$@" >configure.log 2>&1 || { tail -50 configure.log; exit 1; }
}
make_() { make -j"$J" "$@" >>make.log 2>&1 || { tail -40 make.log; exit 1; }; }

toolchain_flags() { # $1 = toolchain dir; configure a cosmo-hosted build for $ARCH
  export CC="$1/bin/$ARCH-unknown-cosmo-cc" CXX="$1/bin/$ARCH-unknown-cosmo-c++" \
    AR="$1/bin/$ARCH-unknown-cosmo-ar" NM="$1/bin/$ARCH-unknown-cosmo-nm" \
    RANLIB="$1/bin/$ARCH-linux-cosmo-ranlib" STRIP="$1/bin/$ARCH-unknown-cosmo-strip" \
    LD="$1/bin/$ARCH-linux-cosmo-ld"  # libtool/gettext can't get it from the cosmocc wrapper
}

COMMON="--build=$ARCH-linux-gnu --disable-nls --disable-werror --disable-shared --enable-static"

build_binutils() { # build_binutils <prefix> <target>, with GCC's LTO plugin linked in statically
  configure_ binutils-$2 "$SRC/binutils" $COMMON --prefix="$1" --target="$2" \
    --enable-deterministic-archives --enable-plugins --disable-gdb --disable-gdbserver \
    --disable-sim --disable-gprof --disable-gprofng
  "$CC" $CFLAGS -c -o lto-plugin-static.o -DBASE_VERSION=\"$GCC_V\" -I"$SRC/gcc/lto-plugin" \
    -I"$SRC/gcc/include" "$ROOT/lto-plugin-static.c"
  make_ configure-host  # so the plugin object below never reaches configure tests
  make_ LDFLAGS="${LDFLAGS:-} $PWD/lto-plugin-static.o" all; make_ install
  mkdir -p "$1/lib/bfd-plugins"; echo "built into ld, ar and nm" >"$1/lib/bfd-plugins/liblto_plugin.so"
}

build_gcc() { # build_gcc <prefix> <target>
  configure_ gcc-$2 "$SRC/gcc" $COMMON --prefix="$1" --target="$2" --without-headers \
    --enable-languages=c,c++ --disable-bootstrap --disable-multilib --disable-libstdcxx \
    --disable-libsanitizer --disable-libgomp --disable-libatomic --disable-libssp \
    --disable-libquadmath --disable-libitm --disable-libvtv --disable-decimal-float \
    --disable-fixed-point --enable-initfini-array --enable-tls --with-gnu-as --with-gnu-ld \
    --enable-link-serialization --enable-gnu-indirect-function \
    --enable-linker-plugin-configure-flags=--disable-shared  # cosmo can't build liblto_plugin.so
  # gcc/configure enables the linker plugin only if it sees a (shared) liblto_plugin.la
  mkdir -p gcc; echo "# placeholder: the plugin is linked into ld" >gcc/liblto_plugin.la
  make_ all-gcc; make_ install-gcc
  cp gcc/liblto_plugin.la "$1/libexec/gcc/$2/$GCC_V/liblto_plugin.so"
}

seed() {
  src cosmocc cosmopolitan; src_gcc
  # cosmocc 4.0.2's own libc has bugs that break GCC 16 (e.g. its fscanf misreads lto1's
  # linker resolution file), so stage1 is linked against cosmopolitan master's libc, built
  # first by the GCC 14 that master expects ("tc0" = cosmocc 4.0.2 compilers + new libc).
  TC0=$O/$ARCH/tc0; rm -rf "$TC0" "$SEED"; mkdir -p "$O/$ARCH"; cp -a "$BOOT" "$TC0"
  log "cosmopolitan libc, built by cosmocc 4.0.2 ($ARCH)"; libc "$TC0" ""
  toolchain_flags "$TC0"; export CFLAGS="-Os" CXXFLAGS="-Os"
  log "stage1 binutils ($ARCH)"; build_binutils "$SEED" $ARCH-linux-cosmo
  log "stage1 gcc $GCC_V ($ARCH)"; build_gcc "$SEED" $ARCH-linux-cosmo
  log "cosmopolitan libc, built by gcc $GCC_V ($ARCH)"; libc "$SEED" "" tiny sysv dbg optlinux tinylinux
}

COSMO_TOOLS="apelink assimilate fixupobj mkdeps mktemper march-native objbincopy pecheck resymbol
  tlscc zipcopy zipobj cocmd ar chmod compile cp echo gzip mkdir package rm sha256sum touch"

libc() { # libc <toolchain> <mode>...: build cosmopolitan with <toolchain>'s compiler, install into it
  T=$1; shift; rm -rf "$SRC/cosmopolitan"; src cosmopolitan; cd "$SRC/cosmopolitan"
  # cosmopolitan vendors GCC's intrinsics headers, which must match the compiler version:
  # refresh them from GCC 16 (like third_party/*/upgrade.sh), except cosmo's own mm_malloc.
  g=$SRC/gcc/gcc/config
  [ "$T" = "${TC0:-}" ] || for f in $g/aarch64/arm_*.h $g/i386/*intrin.h $g/i386/cpuid.h $g/i386/mm3dnow.h; do
    case $f in */aarch64/*) d=aarch64 a=__aarch64__;; *) d=intel a=__x86_64__;; esac
    { echo "#if defined($a) && !(__ASSEMBLER__ + __LINKER__ + 0)"; echo '#pragma GCC system_header'
      sed -e 's/#  *include/#include/' -e '/#include .std/d' -e '/#include/s!\.h[>"]$!.internal.h"!' \
        -e "s!#include [<\"]!#include \"third_party/$d/!" "$f"; echo '#endif'
    } >third_party/$d/$(basename "$f" .h).internal.h
  done
  unset CFLAGS CXXFLAGS CPPFLAGS LDFLAGS  # cosmo's make would import them from the environment
  L=$T/$ARCH-linux-cosmo/lib
  f="libc/crt/crt.o libc/crt/crtfastmath.o third_party/libcxx/libcxx.a"
  [ $ARCH = x86_64 ] && f="$f ape/ape.lds ape/ape.o ape/ape-no-modify-self.o ape/ape-copy-self.o" || f="$f ape/aarch64.lds"
  for v; do
    m=$ARCH${v:+-$v}
    "$BOOT/bin/make" -j"$J" COSMOCC="$BOOT" TOOLCHAIN="$T/bin/$ARCH-linux-cosmo-" CONFIG_TARGET_ARCH= \
      CCFLAGS=-Wno-error m=$m o/$m/cosmopolitan.a $(for x in $f; do echo o/$m/$x; done) \
      $([ -n "$v" ] || echo o/cosmocc.h.txt o/$m/ape/ape.elf o/$m/third_party/ctags/ctags.dbg \
        $(for x in $COSMO_TOOLS; do echo o/$m/tool/build/$x.dbg; done)) \
      $([ "$v$ARCH" != x86_64 ] || echo o/$m/ape/ape.macho) >make.log 2>&1 || { tail -30 make.log; exit 1; }
    mkdir -p "$L/$v"; cp -f o/$m/cosmopolitan.a "$L/$v/libcosmo.a"
    for x in $f; do cp -f o/$m/$x "$L/$v/"; done
  done
  # headers, wrapper scripts, loaders, tools and stub libraries, as in tool/cosmocc/package.sh
  rm -rf "$T/include"; mkdir -p "$T/include/libc/integral" "$T/bin" "$T/lib/gcc"
  cp -R libc/isystem/* "$T/include/"; cp libc/integral/* "$T/include/libc/integral/"
  for x in $(cat o/cosmocc.h.txt); do mkdir -p "$T/include/${x%/*}"; cp -f $x "$T/include/${x%/*}/"; done
  cp tool/cosmocc/README.md tool/cosmocc/LICENSE.* "$T/"; cp -af tool/cosmocc/bin/* ape/ape-m1.c "$T/bin/"
  cp -f o/$ARCH/ape/ape.elf "$T/bin/ape-$ARCH.elf"
  [ $ARCH != x86_64 ] || cp -f o/$ARCH/ape/ape.macho "$T/bin/ape-x86_64.macho"
  for x in $COSMO_TOOLS; do
    case $x in ar|chmod|compile|cp|echo|gzip|mkdir|package|rm|sha256sum|touch) y=$x.ape;; *) y=$x;; esac
    cp -f o/$ARCH/tool/build/$x.dbg "$T/bin/$y"
  done
  cp -f o/$ARCH/third_party/ctags/ctags.dbg "$T/bin/ctags"
  for x in c dl gcc_s m crypt pthread resolv rt unwind gomp stdc++; do printf '!<arch>\n' >"$L/lib$x.a"; done
  touch "$T/lib/gcc/libgomp.spec"
  for a in aarch64 x86_64; do for x in addr2line ar as c++filt nm objcopy objdump readelf strip; do
    ln -sf $a-linux-cosmo-$x "$T/bin/$a-unknown-cosmo-$x"; done; done
}

# --- tools: each job builds one project (plus private deps) with the seed toolchain,
# installed into $P=$O/$ARCH/tools/<name> using the cosmocc directory layout
tool() { # tool <name>
  P=$O/$ARCH/tools/$1 D=$B/deps-$1; rm -rf "$P" "$D"; mkdir -p "$P" "$D"
  toolchain_flags "$SEED"
  export CFLAGS="-Os $LTO" CXXFLAGS="-Os $LTO" LDFLAGS="-Os $LTO" CPPFLAGS="-I$D/include" \
    PKG_CONFIG_PATH="$D/lib/pkgconfig" PKG_CONFIG_LIBDIR="$D/lib/pkgconfig"
  LDFLAGS="$LDFLAGS -L$D/lib"
  log "$1 ($ARCH)"; tool_$1
}

autotools() { # autotools <name> [configure args...]: configure, make, make install
  n=$1; shift; src $n; configure_ $n "$SRC/$n" --build=$ARCH-linux-gnu "$@"; make_; make_ install
}

cmake_() { # cmake_ <name> <srcdir> [cmake args...]: configure, build, install into $P
  n=$1 s=$2; shift 2; rm -rf "$B/$n"; mkdir -p "$B/$n"; cd "$B/$n"
  # find headers/libraries only in the seed toolchain and the job's private deps, never the host
  cmake -S "$s" -B . -DCMAKE_INSTALL_PREFIX="$P" -DCMAKE_BUILD_TYPE= -DBUILD_SHARED_LIBS=OFF \
    -DCMAKE_FIND_ROOT_PATH="$SEED;$D" -DCMAKE_FIND_ROOT_PATH_MODE_INCLUDE=ONLY \
    -DCMAKE_FIND_ROOT_PATH_MODE_LIBRARY=ONLY -DCMAKE_FIND_ROOT_PATH_MODE_PACKAGE=ONLY "$@" \
    >configure.log 2>&1 || { tail -50 configure.log; exit 1; }
  [ -n "${TARGET:-}" ] && make_ "$TARGET" || { make_; make_ install; }
}

tool_gcc() { # binutils + gcc for both targets (gcc's configure needs its target's as/ld)
  src_gcc
  for t in aarch64 x86_64; do build_binutils "$P" $t-linux-cosmo; build_gcc "$P" $t-linux-cosmo; done
}
tool_make() { autotools make --prefix="$P" --disable-nls; }
tool_ninja() { src ninja; cmake_ ninja "$SRC/ninja" -DBUILD_TESTING=OFF; }
tool_ccache() { # zstd's x86 asm assembles to nothing under cosmo, so it's skipped via
  # ZSTD_HAS_NOEXECSTACK; cosmo has an (x86-only) cpuid.h on all arches, hence HAVE_CPUID_H
  src ccache; cmake_ ccache "$SRC/ccache" -DENABLE_TESTING=OFF -DENABLE_DOCUMENTATION=OFF \
    -DREDIS_STORAGE_BACKEND=OFF -DHTTP_STORAGE_BACKEND=OFF -DDEPS=DOWNLOAD \
    -DZSTD_HAS_NOEXECSTACK=OFF $([ $ARCH = x86_64 ] || echo -DHAVE_CPUID_H=0)
}

tool_cmake() {
  dep_openssl; src cmake
  cmake_ cmake "$SRC/cmake" -DBUILD_TESTING=OFF -DCMAKE_USE_OPENSSL=ON -DOPENSSL_ROOT_DIR="$D"
}
tool_git() {
  dep_openssl; dep_zlib; dep_curl; src git
  rm -rf "$B/git"; cp -R "$SRC/git" "$B/git"; cd "$B/git"  # git builds in-tree
  make_ prefix="$P" CC="$CC" AR="$AR" CFLAGS="$CFLAGS $CPPFLAGS" LDFLAGS="$LDFLAGS" \
    uname_S=Linux RUNTIME_PREFIX=YesPlease gitexecdir=libexec/git-core SKIP_DASHED_BUILT_INS=YesPlease \
    NO_GETTEXT=1 NO_TCLTK=1 NO_PERL=1 NO_PYTHON=1 NO_EXPAT=1 NO_RUST=1 NO_REGEX=NeedsStartEnd HAVE_SYNC_FILE_RANGE= \
    FSMONITOR_DAEMON_BACKEND= FSMONITOR_OS_SETTINGS= CSPRNG_METHOD=getrandom \
    CURL_CONFIG="$D/bin/curl-config" OPENSSLDIR="$D" ZLIB_PATH="$D" all install
}

tool_llvm() { # clang-format only, also installed under its versioned name
  src llvm; TARGET=clang-format cmake_ llvm "$SRC/llvm/llvm" -DCMAKE_BUILD_TYPE=MinSizeRel \
    -DLLVM_ENABLE_PROJECTS=clang -DLLVM_TARGETS_TO_BUILD=AArch64 -DLLVM_PARALLEL_LINK_JOBS=1 \
    -DLLVM_INCLUDE_TESTS=OFF -DLLVM_INCLUDE_BENCHMARKS=OFF -DLLVM_INCLUDE_EXAMPLES=OFF \
    -DCLANG_INCLUDE_TESTS=OFF -DLLVM_ENABLE_ZLIB=OFF -DLLVM_ENABLE_ZSTD=OFF \
    -DLLVM_ENABLE_LIBXML2=OFF -DLLVM_ENABLE_LIBEDIT=OFF -DLLVM_ENABLE_LIBPFM=OFF -DLLVM_ENABLE_PIC=OFF
  v=$(sed -n 's/.*set(LLVM_VERSION_MAJOR \([0-9]*\)).*/\1/p' "$SRC/llvm/cmake/Modules/LLVMVersion.cmake")
  mkdir -p "$P/bin"; cp bin/clang-format "$P/bin/clang-format-$v"; ln -sf "clang-format-$v" "$P/bin/clang-format"
}

# private (static) dependencies, installed into $D
dep_zlib() {
  src zlib; rm -rf "$B/zlib"; mkdir -p "$B/zlib"; cd "$B/zlib"
  "$SRC/zlib/configure" --static --prefix="$D" >configure.log 2>&1; make_; make_ install
}
dep_openssl() {
  src openssl; rm -rf "$B/openssl"; mkdir -p "$B/openssl"; cd "$B/openssl"
  "$SRC/openssl/Configure" linux-$ARCH no-shared no-asm no-dso no-async no-secure-memory no-tests \
    no-docs --prefix="$D" --libdir=lib >configure.log 2>&1 || { tail -30 configure.log; exit 1; }
  make_; make_ install_sw
}
dep_curl() {
  autotools curl --prefix="$D" --disable-shared --with-openssl="$D" --with-zlib="$D" \
    --without-libpsl --without-brotli --without-zstd --without-libssh2 --without-nghttp2 \
    --without-libidn2 --disable-ldap --disable-docs --disable-manual
}

# --- package: merge the per-arch seed + tool slices and join them into fat APE binaries
is_exe() { # ELF executable (not an object file or library)?
  [ "$(head -c4 "$1")" = "$(printf '\177ELF')" ] && [ "$(od -An -tu2 -j16 -N2 "$1" | tr -d ' ')" = 2 ]
}
package() {
  H=$O/$ARCH/seed/bin; OUT=$O/cosmocc; rm -rf "$OUT" "$O"/*/merged
  for a in x86_64 aarch64; do  # tool slices override the stage1 compiler from the seed
    mkdir -p "$O/$a/merged"; for t in "$O/$a/seed" "$O/$a"/tools/*; do cp -a "$t/." "$O/$a/merged/"; done
  done
  (cd "$O/aarch64/merged" && find . -type f -o -type l) | sort | while read -r f; do
    x=$O/x86_64/merged/$f a=$O/aarch64/merged/$f; mkdir -p "$OUT/${f%/*}"
    if [ ! -L "$a" ] && is_exe "$a"; then
      [ -f "$x" ] || { echo "package: no x86_64 slice for $f" >&2; exit 1; }
      "$H/apelink" -l "$O/x86_64/seed/bin/ape-x86_64.elf" -l "$O/aarch64/seed/bin/ape-aarch64.elf" \
        -M "$O/aarch64/seed/bin/ape-m1.c" -o "$OUT/$f" "$x" "$a"
    else cp -a "$a" "$OUT/$f"; fi
  done
  (cd "$O/x86_64/merged" && find . -type f -o -type l) | while read -r f; do  # x86_64-only files
    [ -e "$OUT/$f" ] || [ -L "$OUT/$f" ] && continue
    [ -L "$O/x86_64/merged/$f" ] || ! is_exe "$O/x86_64/merged/$f" || { echo "package: no aarch64 slice for $f" >&2; exit 1; }
    mkdir -p "$OUT/${f%/*}"; cp -a "$O/x86_64/merged/$f" "$OUT/$f"
  done
  rm -f "$OUT"/bin/*-gcc-$GCC_V "$OUT"/bin/*-cpp "$OUT"/bin/*-strings "$OUT"/bin/*-gprof
  tar -C "$O" --sort=name --owner=0 --group=0 --numeric-owner --mtime=@0 -cJf "$O/cosmocc.tar.xz" cosmocc
}

cmd=${1:?usage: $0 seed|tool <name>|package}; shift; "$cmd" "$@"; exit # one line: safe to edit while running
