#!/bin/sh
# git, with https support through static zlib, OpenSSL and curl
ROOT=$(cd "$(dirname "$0")/.." && pwd)
. "$ROOT/lib.sh"

USES="git zlib openssl curl cacert"

build() {
  src zlib
  rm -rf "$B/zlib"
  mkdir -p "$B/zlib"
  cd "$B/zlib"
  "$SRC/zlib/configure" --static --prefix="$D"
  make install

  dep_openssl
  dep_cacert

  # no CA path from the build host: use OpenSSL's default, the bundle embedded by cacert.o.
  # No threaded resolver: CMake's curl has none and connects on Windows, this one did not
  # (NOTES.md, "git's curl on Windows"; untested on Windows).
  autotools curl --prefix="$D" --disable-shared --with-openssl="$D" --with-zlib="$D" \
    --disable-threaded-resolver \
    --without-ca-bundle --without-ca-path --with-ca-fallback --without-libpsl --without-brotli \
    --without-zstd --without-libssh2 --without-nghttp2 --without-libidn2 --disable-ldap \
    --disable-docs --disable-manual

  # git builds in-tree, configured by make variables. Things cosmo lacks: REG_STARTEND,
  # sync_file_range, inotify (fsmonitor). RUNTIME_PREFIX makes it relocatable. MULTICALL
  # (patches/git/0002): git and its helper programs are one executable, so CURL_LDFLAGS, with
  # the CA bundle, applies to it.
  src git
  rm -rf "$B/git"
  cp -R "$SRC/git" "$B/git"
  cd "$B/git"
  make prefix="$P" CC="$CC" AR="$AR" CFLAGS="$CFLAGS $CPPFLAGS" LDFLAGS="$LDFLAGS" \
    uname_S=Linux RUNTIME_PREFIX=YesPlease MULTICALL=YesPlease gitexecdir=libexec/git-core \
    SKIP_DASHED_BUILT_INS=YesPlease NO_GETTEXT=1 NO_TCLTK=1 NO_PERL=1 NO_PYTHON=1 NO_EXPAT=1 \
    NO_RUST=1 NO_REGEX=NeedsStartEnd HAVE_SYNC_FILE_RANGE= FSMONITOR_DAEMON_BACKEND= \
    FSMONITOR_OS_SETTINGS= CSPRNG_METHOD=getrandom CURL_CONFIG="$D/bin/curl-config" \
    CURL_LDFLAGS="$("$D/bin/curl-config" --static-libs) $D/cacert.o" OPENSSLDIR="$D" \
    ZLIB_PATH="$D" install

  # bin/'s copies of the executable become links to libexec/git-core/git, aliases in the package
  # (layout.sh). RUNTIME_PREFIX strips bin or libexec/git-core from the path alike.
  for f in "$P"/bin/*; do
    if [ -f "$f" ] && [ ! -L "$f" ] && cmp -s "$f" "$P/libexec/git-core/git"; then
      ln -sf ../libexec/git-core/git "$f"
    fi
  done
}

tool
