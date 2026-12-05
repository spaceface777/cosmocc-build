#!/bin/sh
# libc job: this architecture's Cosmopolitan libc, in all of its library modes, with its headers,
# time zone data, APE loaders and cosmo's own tools, into $LIBC (cosmocc layout, no compilers).
# The bootstrap GCC (gcc-boot.sh: our GCC, built by the host's compiler) compiles it, for both
# targets, as each libc has loaders of the other target. The tool jobs then build with the pinned
# seed release's clang against this libc (lib.sh, seed_toolchain).
ROOT=$(cd "$(dirname "$0")" && pwd)
. "$ROOT/lib.sh"

USES="cosmopolitan tzcode tzdata seed-$ARCH"
LICENSES="cosmopolitan tzdata"  # what the output holds: not the compiler, nor tzcode's zic

# The programs that cosmo's make runs from $(COSMOCC)/bin (its Makefile's BOOTSTRAP): the seed
# release's first, then the tree's own (build)
HELPERS="ar chmod compile cp echo gzip mkdir package rm touch objbincopy pecheck zipcopy zipobj"

# The shipped library modes. The empty mode is the default.
MODES=" tiny sysv optlinux tinylinux"

# cosmopolitan's host tools, installed into bin/ as in its tool/cosmocc/package.sh
COSMO_TOOLS="apelink assimilate fixupobj mkdeps mktemper march-native objbincopy pecheck resymbol
  zipcopy zipobj cocmd tlscc ar chmod compile cp echo gzip mkdir package rm sha256sum touch"

# Install headers, wrappers, loaders, and tools. Use the default mode for
# shipped tools so they support tracing. apelink leaves DWARF in the build tree.
# Each build names the toolchain's fixupobj: the Makefile's default, the tree's prebuilt
# build/bootstrap/fixupobj, breaks x86-64 programs with ifuncs (cp, echo, assimilate: see stage 1).
install_cosmo() {
  local t dest m d x f
  t=$1 dest=$2 m=$3
  d=$ARCH
  f=FIXUPOBJ=$t/bin/fixupobj
  cosmo "$t" m=$d "$f" o/cosmocc.h.txt o/$d/ape/ape.elf
  # macOS's loaders, for either architecture's libc: the arm64 clang driver links bin/ape.macho
  # into its APEs (patches/llvm/0006), as the tool jobs' toolchain does on AArch64 too
  (ARCH=x86_64; cosmo "$t" m=x86_64 "$f" o/x86_64/ape/ape.macho o/x86_64/ape/ape.universal)
  # Windows on ARM64's loader, for either architecture's libc: apelink -W makes it the PE image of
  # an AArch64 APE, and stores it in a fat one for the x86-64 program to start it with
  (ARCH=aarch64; cosmo "$t" m=aarch64 "$f" o/aarch64/ape/ape-arm64.exe)
  cosmo "$t" m=$m "$f" o/$m/third_party/ctags/ctags.dbg \
    $(for x in $COSMO_TOOLS; do echo o/$m/tool/build/$x.dbg; done)
  cd "$SRC/cosmopolitan"

  # headers
  rm -rf "$dest/include"
  mkdir -p "$dest/include/libc/integral"
  cp -R libc/isystem/* "$dest/include/"
  cp libc/integral/* "$dest/include/libc/integral/"
  for x in $(cat o/cosmocc.h.txt); do
    mkdir -p "$dest/include/${x%/*}"
    cp -f $x "$dest/include/${x%/*}/"
  done

  # wrapper scripts, loaders and tools
  mkdir -p "$dest/bin"
  cp tool/cosmocc/README.md tool/cosmocc/LICENSE.* "$dest/"
  cp -af tool/cosmocc/bin/* ape/ape-m1.c "$dest/bin/"
  cp -f o/$d/ape/ape.elf "$dest/bin/ape-$ARCH.elf"
  # macOS: the x86_64 loader, the prebuilt Apple Silicon one, and both in the universal loader
  # that ape.S embeds (ape/ape-universal.S), which the packages install as bin/ape.macho
  if [ "$(sha256sum ape/ape-m1.c | cut -d' ' -f1)" != \
      "$(cat build/bootstrap/ape-arm64.macho.sha256)" ]; then
    echo "libc: ape/ape-m1.c changed: rebuild build/bootstrap/ape-arm64.macho on a Mac" \
      "(build/bootstrap/ape-arm64.sh --update in the fork)" >&2
    exit 1
  fi
  cp -f o/x86_64/ape/ape.macho "$dest/bin/ape-x86_64.macho"
  cp -f build/bootstrap/ape-arm64.macho "$dest/bin/ape-arm64.macho"
  cp -f o/x86_64/ape/ape.universal "$dest/bin/ape.macho"
  cp -f o/aarch64/ape/ape-arm64.exe "$dest/bin/ape-arm64.exe"
  for x in $COSMO_TOOLS; do
    cp -f o/$m/tool/build/$x.dbg "$dest/bin/$(helper $x)"
  done
  cp -f o/$m/third_party/ctags/ctags.dbg "$dest/bin/ctags"
  # upstream's cosmoar, cosmoranlib and cosmoaddr2line run binutils' <arch>-linux-cosmo-*; the
  # packages have llvm's tools under the <arch>-unknown-cosmo-* names
  sed -i -E 's/-linux-cosmo-(ar|ranlib|addr2line)\b/-unknown-cosmo-\1/g' \
    "$dest/bin/cosmoar" "$dest/bin/cosmoranlib" "$dest/bin/cosmoaddr2line"

  # empty stand-ins for libraries that build systems commonly ask for
  for x in c dl gcc_s m crypt pthread resolv rt unwind gomp stdc++; do
    printf '!<arch>\n' >"$dest/$ARCH-linux-cosmo/lib/lib$x.a"
  done
}

# helper <name>: a helper's name in bin/, as cosmo's tool/cosmocc/package.sh names it
helper() {
  case $1 in
    ar|chmod|compile|cp|echo|gzip|mkdir|package|rm|sha256sum|touch) echo "$1.ape" ;;
    *) echo "$1" ;;
  esac
}

build() {
  local mode t x
  # the bootstrap GCC for both targets, with the seed release's make and build helpers
  TC=$B/gcc
  rm -rf "$TC"
  mkdir -p "$TC"
  for t in x86_64 aarch64; do
    cp -a "$O/$ARCH/tools/gcc-$t-boot/." "$TC/"
  done
  rm -f "$TC/.key"
  src seed-$ARCH
  COSMO_MAKE=$SRC/seed-$ARCH/bin/make
  for x in $HELPERS; do
    cp -f "$SRC/seed-$ARCH/bin/$(helper $x)" "$TC/bin/"
  done

  # Stage 1: the tree's own helpers, and our fixupobj, which then post-processes every library
  # mode: the source tree's bootstrap fixupobj still writes x86-64 ifunc code and hides the
  # IRELATIVE relocations that the libc now applies (cosmopolitan change 0115). Stage 2, a fresh
  # source tree with them, builds what the job installs: nothing of it comes from the seed's
  # helpers, or from an object that the bootstrap fixupobj processed. Stage 1 links without the
  # check of the object ABI (binutils' patch 0004): the seed's zipobj marks its objects, which
  # hold data alone, with the seed's version, or none.
  # Nor does it check the packages (PKG): the seed's package counts AArch64's thread pointer
  # accessors, in .privileged.* sections, as unprivileged (fixed in the fork's eeefaecec).
  libc_src
  printf '#!/bin/sh\nwhile [ $# -gt 1 ] && [ "$1" != -o ]; do shift; done\n: >"$2"\n' \
    >"$B/nopackage"
  chmod +x "$B/nopackage"
  cosmo "$TC" m=$ARCH-optlinux FIXUPOBJ=build/bootstrap/fixupobj LDFLAGS="-z nocosmo-abi" \
    PKG="$B/nopackage" \
    $(for x in fixupobj $HELPERS; do echo o/$ARCH-optlinux/tool/build/$x.dbg; done)
  cp -f "$SRC/cosmopolitan/o/$ARCH-optlinux/tool/build/fixupobj.dbg" "$TC/bin/fixupobj"
  for x in $HELPERS; do
    cp -f "$SRC/cosmopolitan/o/$ARCH-optlinux/tool/build/$x.dbg" "$TC/bin/$(helper $x)"
  done

  libc_src
  for mode in "" $MODES; do
    libc_mode "$TC" "$P" "$mode"
  done
  install_cosmo "$TC" "$P" $ARCH
}

job "$LIBC" "$O/$ARCH/tools/gcc-x86_64-boot/.key" "$O/$ARCH/tools/gcc-aarch64-boot/.key"
