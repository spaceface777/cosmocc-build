#!/bin/sh
# git, with https support through its own static libcurl on GnuTLS, and grep -P through the deps
# job's PCRE2. Git is GPL-2.0-only, which OpenSSL's Apache-2.0 license is incompatible with, so
# git links no OpenSSL, directly or through libcurl: its libcurl is built here on GnuTLS
# (LGPL-2.1+), Nettle and GMP (LGPL-3+ or GPL-2+) and libtasn1 (LGPL-2.1+), as Debian's git links
# libcurl-gnutls. The deps job's libcurl, on OpenSSL, stays the packages' library and curl program.
ROOT=$(cd "$(dirname "$0")/.." && pwd)
. "$ROOT/lib.sh"

USES="git cacert curl gmp nettle libtasn1 gnutls"
NEEDS="deps pkgconf"

# tls_deps: GMP, Nettle, libtasn1 and GnuTLS, static, into $D, as the deps job builds its libraries
# (native code, no LTO). GMP without its assembly: TLS does a few public-key operations per
# connection. Nettle picks its AES, GHASH and SHA code by the CPU at run time (its fat build, the
# default; on AArch64 by getauxval, patches/nettle/0001); its AArch64 assembly leaves x18 and x28
# alone. GnuTLS's own AArch64 SHA assembly (cryptogams', as OpenSSL's) uses x28, Cosmopolitan's
# thread pointer there: without it on AArch64.
# Its system trust store is the CA bundle that the executable embeds (dep_cacert).
tls_deps() {
  local hw=
  [ "$ARCH" = x86_64 ] || hw=--disable-hardware-acceleration
  configure_ gmp "$SRC/gmp" --prefix="$D" --disable-shared --enable-static --disable-assembly
  make
  make install
  configure_ nettle "$SRC/nettle" --prefix="$D" --libdir="$D/lib" --disable-shared \
    --disable-documentation --disable-openssl --with-include-path="$D/include" \
    --with-lib-path="$D/lib"
  make
  make install
  configure_ libtasn1 "$SRC/libtasn1" --prefix="$D" --disable-shared --enable-static \
    --disable-doc --disable-valgrind-tests
  make
  make install
  configure_ gnutls "$SRC/gnutls" --prefix="$D" --disable-shared --enable-static --disable-doc \
    --disable-tools --disable-tests --disable-cxx --disable-nls --without-p11-kit --without-tpm \
    --without-tpm2 --without-idn --without-brotli --without-zstd --with-included-unistring \
    --with-default-trust-store-file=/zip/usr/share/ssl/cert.pem $hw
  make
  make install
}

# git_curl: libcurl for git alone, on GnuTLS, as the deps job's but for its TLS library. Its default
# CA file is the bundle in the executable (curl's CA fallback is OpenSSL's alone); http.sslCAInfo
# and GIT_SSL_CAINFO override it. (OpenSSL's $SSL_CERT_FILE and $SSL_CERT_DIR no longer do.)
# Its own build directory, not the deps job's. No memset_explicit: GnuTLS's gnulib defines one,
# which curl's configure finds by linking, but no header declares it.
git_curl() {
  ac_cv_func_memset_explicit=no configure_ git-curl "$SRC/curl" --prefix="$D" --disable-shared \
    --enable-static --with-gnutls --without-openssl --with-zlib="$D" --with-zstd="$D" \
    --disable-threaded-resolver --with-ca-bundle=/zip/usr/share/ssl/cert.pem --without-ca-path \
    --without-libpsl --without-brotli --without-libssh2 --without-nghttp2 --without-libidn2 \
    --disable-ldap --disable-docs --disable-manual
  make -C lib
  make -C lib install
  make -C include install
  make install-binSCRIPTS install-pkgconfigDATA
}

build() {
  local f
  deps_use
  # the deps job's OpenSSL and libcurl out of $D, so that nothing here can link them
  rm -rf "$D/include/openssl" "$D/include/curl" "$D/bin/curl" "$D/bin/curl-config" \
    "$D/lib/libssl.a" "$D/lib/libcrypto.a" "$D/lib/libcurl.a" "$D/lib/pkgconfig/openssl.pc" \
    "$D/lib/pkgconfig/libssl.pc" "$D/lib/pkgconfig/libcrypto.pc" "$D/lib/pkgconfig/libcurl.pc"
  dep_cacert
  src gmp nettle libtasn1 gnutls curl
  (
    # GnuTLS and curl find their libraries with our pkgconf, statically, as Python's build does:
    # in $D, where the .pc files are (--define-prefix), not the deps job's output, which has
    # OpenSSL
    export CFLAGS="$CFLAGS -fno-lto" CXXFLAGS="$CXXFLAGS -fno-lto" LDFLAGS="$LDFLAGS -fno-lto" \
      PKG_CONFIG="$O/$ARCH/tools/pkgconf/bin/pkgconf --static --define-prefix"
    tls_deps
    git_curl
  )

  # git builds in-tree, configured by make variables. Things cosmo lacks: REG_STARTEND,
  # sync_file_range, inotify (fsmonitor). RUNTIME_PREFIX makes it relocatable. MULTICALL
  # (patches/git/0002): git and its helper programs are one executable, so CURL_LDFLAGS, with
  # the CA bundle, applies to it. NO_OPENSSL: imap-send uses libcurl, and SHA-1 and SHA-256 are
  # git's own (sha1dc, block-sha256), as they were with OpenSSL.
  src git
  rm -rf "$B/git"
  cp -R "$SRC/git" "$B/git"
  cd "$B/git"
  make prefix="$P" CC="$CC" AR="$AR" CFLAGS="$CFLAGS $CPPFLAGS" LDFLAGS="$LDFLAGS" \
    uname_S=Linux RUNTIME_PREFIX=YesPlease MULTICALL=YesPlease gitexecdir=libexec/git-core \
    SKIP_DASHED_BUILT_INS=YesPlease NO_GETTEXT=1 NO_TCLTK=1 NO_PERL=1 NO_PYTHON=1 NO_EXPAT=1 \
    NO_RUST=1 NO_REGEX=NeedsStartEnd HAVE_SYNC_FILE_RANGE= FSMONITOR_DAEMON_BACKEND= \
    FSMONITOR_OS_SETTINGS= CSPRNG_METHOD=getrandom CURL_CONFIG="$D/bin/curl-config" \
    CURL_LDFLAGS="$("$D/bin/curl-config" --static-libs) $D/cacert.o" NO_OPENSSL=YesPlease \
    ZLIB_PATH="$D" USE_LIBPCRE2=YesPlease LIBPCREDIR="$D" install

  # no OpenSSL in the executable (its version string, which libcrypto always has)
  if grep -aq 'OpenSSL [0-9]' "$P/libexec/git-core/git"; then
    echo "git: the executable links OpenSSL" >&2
    exit 1
  fi

  # bin/'s copies of the executable become links to libexec/git-core/git, aliases in the package
  # (layout.sh). RUNTIME_PREFIX strips bin or libexec/git-core from the path alike.
  for f in "$P"/bin/*; do
    if [ -f "$f" ] && [ ! -L "$f" ] && cmp -s "$f" "$P/libexec/git-core/git"; then
      ln -sf ../libexec/git-core/git "$f"
    fi
  done
}

tool
