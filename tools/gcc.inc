# tools/gcc.inc: GCC's configuration, sourced after lib.sh by the scripts that build a GCC: the
# shipped one (tools/gcc.sh) and the bootstrap that compiles the libc (gcc-boot.sh). Both build
# GCC with build_gcc, so they generate the same code. This file is in their keys, and gcc-boot.sh's
# key has no lib.sh (a change there would otherwise rebuild the bootstrap, before the libc).

COMMON="--disable-nls --disable-werror --disable-shared --enable-static"

# build_gcc <prefix> <target>: the C/C++ compiler only; cosmopolitan provides the runtime.
# --with-specs: since GCC 15, `= {0}` sets only the first member of a union, not the whole union
# as before. Cosmopolitan and the ports are written for the old rule: default to it, for every
# compile with this gcc, unless the command line chooses (NOTES.md, "Unions initialized with {0}").
build_gcc() {
  configure_ gcc-$2 "$SRC/gcc" $COMMON --prefix="$1" --target="$2" --without-headers \
    --with-specs='%{!fzero-init-padding-bits=*:-fzero-init-padding-bits=unions}' \
    --enable-languages=c,c++ --disable-bootstrap --disable-multilib --disable-libstdcxx \
    --disable-libsanitizer --disable-libgomp --disable-libatomic --disable-libssp \
    --disable-libquadmath --disable-libitm --disable-libvtv --disable-decimal-float \
    --disable-fixed-point --enable-initfini-array --enable-tls --with-gnu-as --with-gnu-ld \
    --enable-gnu-indirect-function --enable-link-serialization \
    --enable-linker-plugin-configure-flags=--disable-shared  # cosmo can't build liblto_plugin.so

  # gcc/configure enables the linker plugin only if it sees a (shared) liblto_plugin.la
  mkdir -p gcc
  echo "# placeholder: the plugin is linked into ld" >gcc/liblto_plugin.la

  make all-gcc
  make install-gcc
  cp gcc/liblto_plugin.la "$1/libexec/gcc/$2/$(cat "$SRC/gcc/gcc/BASE-VER")/liblto_plugin.so"
}

# build_libgcov <prefix> <target> <cc>: the profiling runtime only, in build_gcc's build directory,
# compiled by <cc>, a cosmocc driver for <target> with Cosmopolitan's headers. --without-headers
# compiles libgcov to nothing, unless INHIBIT_LIBC_CFLAGS is empty (NOTES.md, PGO).
build_libgcov() {
  cd "$B/gcc-$2"
  PATH="$1/bin:$PATH" make configure-target-libgcc
  # GCC's headers need C23. This flag overrides the wrapper's default.
  make -C "$2/libgcc" libgcov.a CC="$3 -std=gnu23" INHIBIT_LIBC_CFLAGS= \
    AR="$1/bin/$2-ar" RANLIB="$1/bin/$2-ranlib"
  cp "$2/libgcc/libgcov.a" "$1/$2/lib/"
}
