# The native ccache is a pinned upstream binary (sources.txt), not a seed program and not
# Debian's older ccache, which cannot safely cache #embed dependencies. Like warm_ccache,
# it is a build accelerator, not an input of the completed output's key.
warm_host_ccache() (
  hc_arch=$(uname -m)
  [ "$hc_arch" != arm64 ] || hc_arch=aarch64
  USES=host-ccache-$hc_arch KEY_NOLIB=1
  src "$USES" >&2
  [ -x "$SRC/$USES/ccache" ] || exit 1
  printf '%s\n' "$SRC/$USES/ccache"
)

# Native bootstrap compiles: use the native ccache, not the seed's compiler or ccache.
# Package versions cover the host compiler's shared libraries, implicit headers, assembler,
# linker, etc.; hash the actual drivers and GCC's compiler proper as well. A host update
# invalidates warm entries, even if the driver has the same name and version string.
warm_host() {
  local hc_type hc_cc hc_f hc_id
  HOST_CCACHE=$(warm_host_ccache)
  hc_type=$1
  shift
  hc_cc=$1
  hc_id=$B/host-cache-inputs
  mkdir -p "$B"
  dpkg-query -W -f='${binary:Package} ${Version}\n' >"$hc_id"
  LC_ALL=C sort -o "$hc_id" "$hc_id"
  for hc_f; do
    sha256sum "$hc_f" >>"$hc_id"
  done
  if [ "$hc_type" = gcc ]; then
    for hc_f in cc1 cc1plus; do
      sha256sum "$("$hc_cc" -print-prog-name="$hc_f")" >>"$hc_id"
    done
  fi
  HOST_CACHE_ID=$(sha256sum "$hc_id")
  HOST_CACHE_ID=${HOST_CACHE_ID%% *}
  export CCACHE_DIR="$WARM/ccache" CCACHE_COMPILERTYPE=$hc_type
  export CCACHE_COMPILERCHECK=content CCACHE_EXTRAFILES="$hc_id"
  export CCACHE_MAXSIZE=${CCACHE_MAXSIZE:-4G}
  # Don't inherit the Cosmopolitan compiler's PCH/time-macro sloppiness.
  export CCACHE_SLOPPINESS=
  export CCACHE_NODEPEND=1
}

# GCC/binutils use Autoconf, not CMake's compiler launcher. Keep the actual driver path
# in the wrapper (GCC looks for its compiler proper relative to it).
warm_host_wrap() {
  local hw_cc hw_dir
  hw_dir=$B/host-warm-bin
  mkdir -p "$hw_dir"
  for hw_cc; do
    printf '#!/bin/sh\nexec "%s" "%s" "$@"\n' "$HOST_CCACHE" "$hw_cc" >"$hw_dir/${hw_cc##*/}"
    chmod +x "$hw_dir/${hw_cc##*/}"
  done
  export CC="$hw_dir/${1##*/}" CXX="$hw_dir/${2##*/}"
}
