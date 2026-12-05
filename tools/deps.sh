#!/bin/sh
# The static libraries that several tool jobs link, built once for them (deps_use, in lib.sh):
# zlib (bsdtar, git, python), zstd (bsdtar, ccache), liblzma (bsdtar), OpenSSL (cmake, git,
# coreutils, python), PCRE2 (grep -P, git grep -P), and for Python's modules bzip2 (bz2), SQLite
# (sqlite3), libffi (ctypes), ncurses (curses) and libedit (readline: BSD-licensed, unlike GNU
# readline, and its readline interface), and libcurl (git) with its curl program. The packages
# have them all (package.sh), and the curl program.
# The seed's clang compiles them, as GCC, right after the libc and beside the LLVM chain (ci.sh's
# deps stage), with -O2 (SPEED_TOOLS) and PGO, each trained by its own program (tool_pgo). Not as
# LTO bitcode: lld's ThinLTO won't import a function between modules of two profiles (zlib's and
# zstd's in bsdtar, or the libraries' and Python's own), so the tools link native code, which
# GCC's links can also take.
ROOT=$(cd "$(dirname "$0")/.." && pwd)
. "$ROOT/lib.sh"

USES="zlib zstd xz openssl pcre2 bzip2 sqlite libffi ncurses libedit curl cacert"
# the seed's clang (needs, in ci.sh, leaves llvm out), or with BUILDER=boot the bootstrap's
# (LLVM_BUILDER, lib.sh): at an object ABI change, the seed's objects wouldn't link (binutils 0004)
COMPILER=${COMPILER-${LLVM_BUILDER:-}}

# zlib: minigzip, zlib's own gzip, compressing at its fastest, default and smallest levels
zlib_build() {
  configure_ zlib-build "$SRC/zlib" --static --prefix="$P"
  make libz.a minigzip
}
zlib_train() {
  local c f o
  c=$B/pgo-zlib/corpus
  pgo_corpus "$c" zlib
  for f in "$c/code" "$c/text"; do
    for o in -1 -6 -9; do
      run_built "$B/zlib-build/minigzip" $o -c "$f" >"$f.gz"
      run_built "$B/zlib-build/minigzip" -d -c "$f.gz" | cmp - "$f"
    done
  done
}

# zstd: its CLI at ccache's level (1), the default (3) and a high one (19). A copy of the
# sources for each build, which its make wouldn't rebuild for other flags. (No x86 assembly: it
# builds to an object without symbols under cosmo, which cosmocc rejects.)
zstd_build() {
  rm -rf "$B/zstd"
  cp -a "$SRC/zstd" "$B/zstd"
  make -C "$B/zstd/lib" ZSTD_NO_ASM=1 libzstd.a
  make -C "$B/zstd/programs" ZSTD_NO_ASM=1 zstd
}
zstd_train() {
  local c f o
  c=$B/pgo-zstd/corpus
  pgo_corpus "$c" zstd
  for f in "$c/code" "$c/text"; do
    for o in -1 -3 -19; do
      run_built "$B/zstd/programs/zstd" -q -T1 $o -c "$f" >"$f.zst"
      run_built "$B/zstd/programs/zstd" -q -d -c "$f.zst" | cmp - "$f"
    done
  done
}

# liblzma: the xz program, with the release archives' settings (package.sh) and the default preset.
# No sandbox: with cosmo's pledge(), the instrumented xz couldn't write its counts at exit.
xz_build() {
  configure_ xz "$SRC/xz" --prefix="$P" --disable-shared --disable-nls --disable-doc \
    --disable-sandbox --disable-scripts --disable-xzdec --disable-lzmadec --disable-lzmainfo --disable-lzma-links
  make
}
xz_train() {
  local c f o
  c=$B/pgo-xz/corpus
  pgo_corpus "$c" xz
  for f in "$c/code" "$c/text"; do
    for o in "--x86 --lzma2=preset=9,dict=256MiB" "--arm64 --lzma2=preset=9,dict=256MiB" -6; do
      run_built "$B/xz/src/xz/xz" -T1 $o -c "$f" >"$f.xz"
      run_built "$B/xz/src/xz/xz" -d -c "$f.xz" | cmp - "$f"
    done
  done
}

# OpenSSL, with its assembly on x86-64 (SHA-NI, AES-NI, AVX2..., chosen at run time: coreutils'
# sha*sum and md5sum hash with it), but not on AArch64, whose routines use x28, Cosmopolitan's
# thread pointer there, as a scratch register (sha1, sha512, chacha, bn...: a signal handler
# would see a wrong one): hashing and encrypting with the openssl program
# what HTTPS downloads do, with a fixed key, so that the counts are the same each time. Its default
# CA bundle is /zip/usr/share/ssl/cert.pem, inside each executable that embeds one (dep_cacert);
# $SSL_CERT_FILE and $SSL_CERT_DIR override it.
openssl_build() {
  rm -rf "$B/openssl"
  mkdir -p "$B/openssl"
  cd "$B/openssl"
  local asm=no-asm
  [ "$ARCH" != x86_64 ] || asm=
  "$SRC/openssl/Configure" linux-$ARCH no-shared $asm no-dso no-async no-secure-memory \
    no-tests no-docs --prefix="$P" --libdir=lib --openssldir=/zip/usr/share/ssl
  make
}
openssl_train() {
  local c o k f d e
  c=$B/pgo-openssl/corpus
  pgo_corpus "$c" openssl
  o=$B/openssl/apps/openssl
  k=000102030405060708090a0b0c0d0e0f101112131415161718191a1b1c1d1e1f
  for f in "$c/code" "$c/text"; do
    for d in -sha1 -sha256 -sha512; do
      run_built "$o" dgst $d "$f" >/dev/null
    done
    for e in "-aes-128-ctr -K ${k%????????????????????????????????} -iv ${k#????????????????????????????????}" \
      "-chacha20 -K $k -iv ${k#????????????????????????????????}"; do
      run_built "$o" enc $e -in "$f" -out "$f.enc"
      run_built "$o" enc -d $e -in "$f.enc" | cmp - "$f"
    done
  done
}

# PCRE2's 8-bit library, without its JIT (which writes code into memory that it maps: grep and
# git fall back to the interpreter without it): pcre2grep, as grep -P and git grep -P search,
# with Perl's classes, alternations, lookarounds and Unicode properties, in code and in text.
pcre2_build() {
  configure_ pcre2 "$SRC/pcre2" --prefix="$P" --disable-shared --enable-static --disable-jit
  make libpcre2-8.la pcre2grep
}
pcre2_train() {
  local c f p
  c=$B/pgo-pcre2/corpus
  pgo_corpus "$c" pcre2
  for f in "$c/code" "$c/text"; do
    for p in '\b(?:int|char|void)\s+\w+\s*\(' '(?i)error|warning|fatal' '\d{2,}\.\d+' \
      '^\s*#\s*define\s+([A-Z_]\w*)' '(?<=\()\w+(?=\))' '\p{Lu}\p{Ll}+'; do
      run_built "$B/pcre2/pcre2grep" -a -c "$p" "$f" >/dev/null || [ $? = 1 ]  # 1: no match
    done
  done
}

# bzip2: its Makefile (no configure), trained by the bzip2 program at its default level
bzip2_build() {
  rm -rf "$B/bzip2"
  cp -a "$SRC/bzip2" "$B/bzip2"
  make -C "$B/bzip2" CC="$CC" AR="$AR" RANLIB="$RANLIB" \
    CFLAGS="$CFLAGS -D_FILE_OFFSET_BITS=64" LDFLAGS="$LDFLAGS" libbz2.a bzip2
}
bzip2_train() {
  local c f
  c=$B/pgo-bzip2/corpus
  pgo_corpus "$c" bzip2
  for f in "$c/code" "$c/text"; do
    run_built "$B/bzip2/bzip2" -c "$f" >"$f.bz2"
    run_built "$B/bzip2/bzip2" -dc "$f.bz2" | cmp - "$f"
  done
}

# SQLite: its amalgamation, compiled directly (its configure, autosetup, needs a host C compiler),
# with FTS5, R*Tree and the math functions, as distributions build it; no extension loading (a
# static program loads no libraries). Trained by its shell inserting, indexing, querying and
# updating rows.
sqlite_flags='-DSQLITE_THREADSAFE=1 -DSQLITE_ENABLE_FTS5 -DSQLITE_ENABLE_RTREE
  -DSQLITE_ENABLE_MATH_FUNCTIONS -DSQLITE_OMIT_LOAD_EXTENSION -DSQLITE_DQS=0'
sqlite_build() {
  rm -rf "$B/sqlite"
  mkdir -p "$B/sqlite"
  cd "$B/sqlite"
  # shellcheck disable=SC2086
  $CC $CFLAGS $sqlite_flags -c -o sqlite3.o "$SRC/sqlite/sqlite3.c"
  $AR rcs libsqlite3.a sqlite3.o
  # shellcheck disable=SC2086
  $CC $CFLAGS $LDFLAGS $sqlite_flags -o sqlite3 "$SRC/sqlite/shell.c" sqlite3.o
}
sqlite_train() {
  run_built "$B/sqlite/sqlite3" :memory: <<'EOF' >/dev/null
CREATE TABLE t(id INTEGER PRIMARY KEY, k TEXT, v REAL, j TEXT);
WITH RECURSIVE n(i) AS (SELECT 1 UNION ALL SELECT i + 1 FROM n WHERE i < 200000)
INSERT INTO t(k, v, j) SELECT hex(randomblob(8)), random() / 1e12,
  json_object('i', i, 's', printf('%08d', i)) FROM n;
CREATE INDEX t_k ON t(k);
SELECT count(*), sum(v), max(json_extract(j, '$.i')) FROM t WHERE k LIKE 'A%';
SELECT k, v FROM t ORDER BY v DESC LIMIT 100;
UPDATE t SET v = v * 2 WHERE id % 7 = 0;
DELETE FROM t WHERE id % 11 = 0;
CREATE VIRTUAL TABLE f USING fts5(body);
INSERT INTO f SELECT j FROM t WHERE id < 50000;
SELECT count(*) FROM f WHERE f MATCH '"0001"*';
EOF
}

# libffi (ctypes): without Go closures on AArch64, whose static chain x18 Cosmopolitan reserves,
# with closures in memory of their own (patches/libffi), and without its static trampolines,
# which map its own executable's pages
libffi_build() {
  configure_ libffi "$SRC/libffi" --prefix="$P" --disable-shared --enable-static --disable-docs \
    --disable-multi-os-directory --disable-exec-static-tramp
  make
}

# ncurses (curses, libedit), wide-character, with no terminal database of its own: it reads the
# host's (/etc/terminfo, /lib/terminfo, /usr/share/terminfo)
ncurses_build() {
  configure_ ncurses "$SRC/ncurses" --prefix="$P" --without-shared --without-debug --without-ada \
    --without-cxx --without-cxx-binding --without-manpages --without-progs --without-tests \
    --enable-widec --enable-pc-files --disable-db-install --with-pkg-config-libdir="$P/lib/pkgconfig" \
    --with-terminfo-dirs=/etc/terminfo:/lib/terminfo:/usr/share/terminfo:/usr/lib/terminfo \
    --with-default-terminfo-dir=/usr/share/terminfo
  make
}

# libedit (Python's readline module, through its readline interface), on ncurses' terminfo
libedit_build() {
  configure_ libedit "$SRC/libedit" --prefix="$P" --disable-shared --enable-static \
    --disable-examples
  make
}

# libcurl and the curl program, on OpenSSL, zlib and zstd, with Mozilla's CA bundle (dep_cacert)
# in the program, as OpenSSL's default CA file; not in libcurl's flags (curl-config, libcurl.pc),
# whose programs embed their own. No threaded resolver, for Windows.
curl_build() {
  configure_ curl "$SRC/curl" --prefix="$P" --disable-shared --enable-static --with-openssl="$P" \
    --with-zlib="$P" --with-zstd="$P" --disable-threaded-resolver --without-ca-bundle \
    --without-ca-path --with-ca-fallback --without-libpsl --without-brotli --without-libssh2 \
    --without-nghttp2 --without-libidn2 --disable-ldap --disable-docs --disable-manual
  make LDFLAGS="$LDFLAGS $D/cacert.o"
}

# pc <name> <version> <description>: a .pc file for a library whose build makes none, lib<name>.a
pc() {
  mkdir -p "$P/lib/pkgconfig"
  cat >"$P/lib/pkgconfig/$1.pc" <<EOF
prefix=$P
libdir=\${prefix}/lib
includedir=\${prefix}/include

Name: $1
Description: $3
Version: $2
Libs: -L\${libdir} -l$1
Cflags: -I\${includedir}
EOF
}

build() {
  src zlib zstd xz openssl pcre2 bzip2 sqlite libffi ncurses libedit curl
  export CFLAGS="$CFLAGS -fno-lto" CXXFLAGS="$CXXFLAGS -fno-lto" LDFLAGS="$LDFLAGS -fno-lto"
  tool_pgo zlib_train zlib_build zlib
  make install
  tool_pgo zstd_train zstd_build zstd
  make -C "$B/zstd/lib" ZSTD_NO_ASM=1 PREFIX="$P" install-static install-includes install-pc
  tool_pgo xz_train xz_build xz
  make -C src/liblzma install
  tool_pgo openssl_train openssl_build openssl
  make install_sw
  tool_pgo pcre2_train pcre2_build pcre2
  make install-libLTLIBRARIES install-includeHEADERS install-nodist_includeHEADERS \
    install-pkgconfigDATA
  tool_pgo bzip2_train bzip2_build bzip2
  mkdir -p "$P/lib" "$P/include"
  cp "$B/bzip2/libbz2.a" "$P/lib/"
  cp "$B/bzip2/bzlib.h" "$P/include/"
  pc bz2 "$(sed -n 's/^#define BZ_VERSION *"\([0-9.]*\).*/\1/p' "$B/bzip2/bzlib_private.h")" \
    "bzip2's compression library"
  ln -sf bz2.pc "$P/lib/pkgconfig/bzip2.pc"  # the name that distributions (and Python) use
  tool_pgo sqlite_train sqlite_build sqlite
  cp "$B/sqlite/libsqlite3.a" "$P/lib/"
  cp "$SRC/sqlite/sqlite3.h" "$SRC/sqlite/sqlite3ext.h" "$P/include/"
  pc sqlite3 "$(sed -n 's/^#define SQLITE_VERSION *"\(.*\)"/\1/p' "$SRC/sqlite/sqlite3.h")" \
    "SQL database engine"
  libffi_build
  make install
  ncurses_build
  make install
  # its .pc files' Libs carry our LDFLAGS (the LTO and optimization flags): only -L and -l
  sed -i '/^Libs:/s/ -[^lL][^ ]*//g' "$P"/lib/pkgconfig/ncursesw.pc "$P"/lib/pkgconfig/formw.pc \
    "$P"/lib/pkgconfig/menuw.pc "$P"/lib/pkgconfig/panelw.pc
  # -lncurses too, as distributions have it: libedit's configure looks for that name
  ln -sf libncursesw.a "$P/lib/libncurses.a"
  export CPPFLAGS="${CPPFLAGS:-} -I$P/include -I$P/include/ncursesw" LDFLAGS="$LDFLAGS -L$P/lib"
  libedit_build
  make install
  dep_cacert
  curl_build
  make install
}

tool
