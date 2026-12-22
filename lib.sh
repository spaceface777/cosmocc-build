# Shared settings and helpers, sourced by every job script (libc.sh, tools/*.sh, package.sh) after
# it sets $ROOT.
#
# Every job builds the slice for the host architecture (ARCH=x86_64|aarch64) under $O, and
# skips its work when its output's .key file says it was built from identical inputs.
set -eu

ARCH=${ARCH:-$(uname -m)}
[ "$ARCH" != arm64 ] || ARCH=aarch64
O=${O:-$ROOT/o}
DL=$O/dl
SRC=$O/src
B=$O/$ARCH/build
LIBC=$O/$ARCH/libc  # the libc job's output: this pipeline's libc, headers and cosmo tools
SEED=$B/seed       # the tool jobs' compiler: the pinned seed release with $LIBC (seed_toolchain)
LTO="-flto=thin"   # tool objects are linked with ThinLTO
# The LLVM that compiles LLVM (tools/llvm.sh, its instrumented variant): the seed release's, or
# with BUILDER=boot the bootstrap's (ci.sh, FORCE=boot)
if [ "${BUILDER:-}" = boot ]; then
  LLVM_BUILDER=${LLVM_BUILDER-$O/$ARCH/tools/llvm-boot}
fi

# The tools support --strace (the default libc), not --ftrace: no patchable function entries,
# which the compilers add by default when not optimizing for size, and the tools' -O2 would.
# Keep DWARF uncompressed so xz can compress it across the archive.
GZFLAGS=-gz=none
TOOLFLAGS="-Os -mno-ftrace $GZFLAGS"
# The tools whose speed shows, built with -O2 after -Os: compression and hashing (xz, gzip, bsdtar,
# git, ccache), regular expressions (grep, sed, gawk), an interpreter (python) and the build
# tools' parsing (ninja, cmake, make). The others wait on system calls and other processes more
# than on themselves, and stay small. (llvm.sh and gcc.sh optimize their compilers themselves.)
SPEED_TOOLS="xz gzip bsdtar git ccache grep sed gawk python ninja cmake make deps"

# make -s: CI logs are capped at 4 MB, so show warnings, errors and progress, not every command.
# -k: a failed build goes on with what doesn't depend on the failure, so one run shows every
# error (.github/run.sh lists them at the end of the log)
export LC_ALL=C SOURCE_DATE_EPOCH=0 MAKEINFO=true
export MAKEFLAGS="-j${J:-$(nproc)} -s -k"

log() {
  printf '\033[1m== %s\033[0m\n' "$*"
}

# src <name>...: download, verify, unpack and patch sources into $SRC/<name> (once)
src() {
  local n source_key source_patch
  for n; do
    case " $USES " in
      *" $n "*) ;;
      *) echo "src: '$n' must be listed in USES (it's part of the cache key)" >&2; exit 1 ;;
    esac
    source_key=$(USES="$n" key)
    [ "$(cat "$SRC/$n/.source-key" 2>/dev/null)" != "$source_key" ] || continue

    set -- $(grep "^$n " "$ROOT/sources.txt")
    rm -rf "$SRC/$n.tmp"
    mkdir -p "$DL" "$SRC/$n.tmp"
    if ! echo "$3  $DL/$n" | sha256sum -c >/dev/null 2>&1; then
      # --retry-all-errors: GitHub's release downloads sometimes answer with a status that
      # isn't HTTP's (618, 2026-11-30), which --retry alone doesn't retry
      curl -fL --retry 5 --retry-all-errors --retry-delay 5 -o "$DL/$n.tmp" "$2" ||
        { echo "cannot download $2" >&2; return 1; }
      echo "$3  $DL/$n.tmp" | sha256sum -c
      mv "$DL/$n.tmp" "$DL/$n"
    fi
    echo "$3  $DL/$n" | sha256sum -c

    case $2 in
      *.zip) unzip -q -d "$SRC/$n.tmp" "$DL/$n" ;;
      *.pem) cp "$DL/$n" "$SRC/$n.tmp/${2##*/}" ;;
      *.profdata.xz) xz -dc "$DL/$n" >"$SRC/$n.tmp/llvm.profdata" ;;  # LLVM's PGO profile
      https://data.iana.org/*) tar -C "$SRC/$n.tmp" -xf "$DL/$n" ;;  # no top-level directory
      *) tar -C "$SRC/$n.tmp" --strip-components=1 -xf "$DL/$n" ;;
    esac
    for source_patch in "$ROOT/patches/$n"/*.patch; do
      if [ -f "$source_patch" ]; then
        patch -d "$SRC/$n.tmp" -p1 <"$source_patch"
      fi
    done
    echo "$source_key" >"$SRC/$n.tmp/.source-key"
    rm -rf "$SRC/$n"
    mv "$SRC/$n.tmp" "$SRC/$n"
  done
}

# key <file>...: hash of everything a job's output depends on: lib.sh (unless KEY_NOLIB=1), the
# given files, and the pins and the patch series and sidecars of every source in $USES
key() (
  key_input=$(mktemp)
  trap 'rm -f "$key_input"' EXIT
  if [ -z "${KEY_NOLIB:-}" ]; then
    cat "$ROOT/lib.sh" >"$key_input" || exit 1
  fi
  cat "$@" >>"$key_input" || exit 1
  for n in $USES; do
    grep "^$n " "$ROOT/sources.txt" >>"$key_input" || exit 1
    for source_file in "$ROOT/patches/$n"/*; do
      if [ -f "$source_file" ]; then
        cat "$source_file" >>"$key_input" || exit 1
      fi
    done
  done
  key_sum=$(sha256sum "$key_input") || exit 1
  printf '%s\n' "${key_sum%% *}"
)

# job <dir> [extra input file...]: (re)create <dir> with the calling script's build() (after
# $SETUP, if set), and the license files of the sources in $LICENSES (licenses), unless it was
# already built from identical inputs (see key). KEY_ONLY=1
# writes <dir>/.key and builds nothing (ci.sh plans the pipeline with it). With $WEAK, the hash
# of the output's weak inputs, the key is <hard>-<weak>: ci.sh can then find a stored output that
# differs from this one only in weak inputs (NOTES.md, "CI and releases").
job() {
  P=$1
  shift
  K=$(key "$0" "$@")${WEAK:+-$WEAK}
  if [ -n "${KEY_ONLY:-}" ]; then
    mkdir -p "$P"
    echo "$K" >"$P/.key"
    return
  fi
  if [ "$(cat "$P/.key" 2>/dev/null)" = "$K" ]; then
    log "$P is up to date"
    return
  fi

  rm -rf "$P"
  mkdir -p "$P"
  ${SETUP:-true}
  build
  licenses ${LICENSES:-}
  echo "$K" >"$P/.key"
}

# licenses <source>...: each source's license files, from the top of its tree in $SRC and those
# that license_files names, into $P/share/licenses/<source>/, which the packages keep
# (package.sh). The bundle's programs and libraries must carry the notices of what's in them:
# BSD, MIT and Apache-2.0 ask for that in binary form too. Sources that weren't unpacked (wheels,
# which carry their own) and files that aren't there are skipped.
licenses() {
  local n f d
  for n; do
    [ -d "$SRC/$n" ] || continue
    d=$P/share/licenses/$n
    for f in $(cd "$SRC/$n" && ls) $(license_files "$n"); do
      case ${f##*/} in
        COPYING*|LICENSE*|LICENCE*|NOTICE*|COPYRIGHT*|license.rst)
          if [ -f "$SRC/$n/$f" ]; then
            mkdir -p "$d/${f%"${f##*/}"}"
            cp -f "$SRC/$n/$f" "$d/$f"
          fi
          ;;
      esac
    done
  done
}

# license_files <source>: the license files below the top of its tree that licenses copies too
license_files() {
  case $1 in
    python) echo Doc/license.rst ;;  # the notices of the libraries in CPython's tree
    git) echo sha1dc/LICENSE.txt reftable/LICENSE ;;
  esac
}

# tool_pgo <train> <build> [name]: PGO within a tool's job, as CPython's --enable-optimizations
# does its own: <build> (a function that configures and makes) instrumented, <train> (a function
# that runs the instrumented build on its workload), then <build> again with the counts, in
# $B/pgo-<name> (by default the job's). The workload is in the tool's script, so in its key, and
# runs one thread, so that the counts, and the optimized build, are the same each time.
tool_pgo() {
  local tp_dir tp_c tp_cxx tp_ld
  tp_dir=$B/pgo-${3:-$T}
  rm -rf "$tp_dir"
  mkdir -p "$tp_dir"
  tp_c=$CFLAGS tp_cxx=$CXXFLAGS tp_ld=$LDFLAGS
  export CFLAGS="$tp_c -fprofile-generate=$tp_dir/raw" CXXFLAGS="$tp_cxx -fprofile-generate=$tp_dir/raw" \
    LDFLAGS="$tp_ld -fprofile-generate=$tp_dir/raw"
  "$2"
  rm -rf "$tp_dir/raw"  # the counts of what the build ran (configure's tests, generators)
  "$1"
  "$SEED/bin/llvm-profdata" merge -o "$tp_dir/merged.profdata" "$tp_dir"/raw/*.profraw
  export CFLAGS="$tp_c -fprofile-use=$tp_dir/merged.profdata" \
    CXXFLAGS="$tp_cxx -fprofile-use=$tp_dir/merged.profdata" \
    LDFLAGS="$tp_ld -fprofile-use=$tp_dir/merged.profdata"
  "$2"
  export CFLAGS="$tp_c" CXXFLAGS="$tp_cxx" LDFLAGS="$tp_ld"
}

# run_built <program> <arg>...: run a program that this job built (an APE, through the seed's
# loader)
run_built() {
  if is_ape "$1"; then
    "$SEED/bin/ape-$ARCH.elf" "$@"
  else
    "$@"
  fi
}

# pgo_corpus <dir> [source]: a training corpus in <dir>: code (24 MiB of the seed's bin/llvm) and
# text (a tar of $SRC/<source>, by default the job's first USES)
pgo_corpus() {
  mkdir -p "$1"
  head -c 25165824 "$SEED/bin/llvm" >"$1/code"
  tar -C "$SRC" -cf "$1/text" "${2:-${USES%% *}}"
}

# toolchain <dir>: use <dir>'s cosmocc for $ARCH as the host compiler
# --- warm caches ---------------------------------------------------------------------------------
# With $WARM set (ci.sh warm: a directory that the CI restores before a job and saves after it,
# even when the job fails), compiles go through ccache ($WARM/ccache) and ThinLTO links keep
# their native objects in lld's cache ($WARM/thinlto). Both are content-addressed, so neither
# can change an output: a hit is the object that compiling again would give. ccache knows a
# compiler by the string given (warm_compiler), not by its file's time, which a fresh job's
# copy of the toolchain changes; for clang, the string covers the headers that its driver
# includes without the command line saying so (warm_toolchain).

# warm_ccache: our ccache, the seed release's, made ELF (as seed_toolchain makes its programs),
# for the host: the libc job builds x86-64's macOS loaders with ARCH=x86_64 on AArch64 too. Its
# version keys its cache: a new seed with another ccache version starts the warm caches afresh
warm_ccache() {
  local wc_h wc_ccache
  wc_h=$(uname -m)
  [ "$wc_h" != arm64 ] || wc_h=aarch64
  # (not $B/ccache, the ccache job's build directory)
  wc_ccache=$O/$wc_h/build/warm-ccache/ccache
  if [ ! -f "$wc_ccache" ] || [ ! -x "$wc_ccache" ]; then
    # not in USES: a tool, which no output depends on, rather than a source
    (ARCH=$wc_h USES=seed-$wc_h; src seed-$wc_h) >&2
    mkdir -p "${wc_ccache%/*}"
    "$SRC/seed-$wc_h/bin/ape-$wc_h.elf" "$SRC/seed-$wc_h/bin/assimilate" -e -o "$wc_ccache" \
      "$SRC/seed-$wc_h/bin/ccache" >&2
    chmod +x "$wc_ccache"
  fi
  echo "$wc_ccache"
}

# warm_wrap <dir> <compiler>...: in <dir>, a script of each compiler's name that runs it through
# ccache by its own path, from which clang and GCC find their files and their target, with the
# compiler's ccache settings (warm_compiler, which comes first) in the script itself: cosmo's
# compile.ape keeps only some variables of the environment. (The variables here and in cosmo()
# have names of their own: sh has no local ones, and callers have t, d, f)
warm_wrap() {
  local ww_dir ww_ccache ww_cc ww_v
  ww_dir=$1
  shift
  ww_ccache=$(warm_ccache)  # (an assignment, so that set -e stops at its failure)
  mkdir -p "$ww_dir"
  for ww_cc; do
    { echo '#!/bin/sh'
      for ww_v in CCACHE_DIR CCACHE_COMPILERTYPE CCACHE_COMPILERCHECK CCACHE_MAXSIZE \
          CCACHE_SLOPPINESS; do
        eval "printf \"export %s='%s'\\n\" \"\$ww_v\" \"\$$ww_v\""
      done
      printf "exec '%s' '%s' \"\$@\"\n" "$ww_ccache" "$ww_cc"
    } >"$ww_dir/${ww_cc##*/}"
    chmod +x "$ww_dir/${ww_cc##*/}"
  done
}

# warm_compiler <type> <identity>: the compiler that the following compiles run, for ccache.
# Precompiled headers (CMake's build, and LLVM 23's for its libraries; with clang's
# -fno-pch-timestamp, which both pass): ccache
# caches the compiles that use one only with pch_defines and time_macros, as it can't see a
# #define or __TIME__ through one; and the build writes one just before the compiles that use
# it, whose direct mode ccache would otherwise skip as the header is too new to trust its time
# (include_file_mtime, _ctime).
# Not ccache's depend mode, though its misses cost less: clang 23's TokenKinds.def uses #embed,
# which makes ccache give up its direct mode for every compile that includes it (most of clang),
# and the depend mode then never finds a result. The direct mode falls back to the preprocessor.
warm_compiler() {
  export CCACHE_DIR="$WARM/ccache" CCACHE_COMPILERTYPE=$1 CCACHE_COMPILERCHECK="string:$2"
  export CCACHE_MAXSIZE=${CCACHE_MAXSIZE:-4G} \
    CCACHE_SLOPPINESS=time_macros,pch_defines,include_file_mtime,include_file_ctime
}

# warm_toolchain <dir>: with $WARM set, CC and CXX (toolchain) through ccache, for the toolchain
# in <dir> as it is now: after seed_toolchain, which overlays the job's compiler
warm_toolchain() {
  local wt_id
  [ -n "${WARM:-}" ] || return 0
  # clang is bin/llvm, the multicall program, which every compiler name links to. ccache
  # starts it with execv(), which can't start an APE without binfmt_misc: make it ELF (this
  # job's copy of the toolchain), as seed_toolchain does the rest
  if is_ape "$1/bin/llvm"; then
    "$1/bin/assimilate" -ec "$1/bin/llvm"
  fi
  # and the headers that it includes itself (-include libc/integral/normalize.inc, which includes
  # the rest of libc/integral): ccache sees only the command line, so it never hashes them
  wt_id=$(cat "$1/bin/llvm" $(find "$1/include/libc/integral" -type f | sort) | sha256sum)
  warm_compiler clang "${wt_id%% *}"  # (an assignment above: set -e stops the job without it)
  warm_wrap "$B/warm-bin" "$CC" "$CXX"
  export CC="$B/warm-bin/${CC##*/}" CXX="$B/warm-bin/${CXX##*/}"
}

toolchain() {
  export CC="$1/bin/$ARCH-unknown-cosmo-cc"
  export CXX="$1/bin/$ARCH-unknown-cosmo-c++"
  export AR="$1/bin/$ARCH-unknown-cosmo-ar"
  export NM="$1/bin/$ARCH-unknown-cosmo-nm"
  export RANLIB="$1/bin/$ARCH-unknown-cosmo-ranlib"
  export STRIP="$1/bin/$ARCH-unknown-cosmo-strip"
  export LD="$1/bin/$ARCH-unknown-cosmo-ld"  # libtool/gettext can't get it from the cosmocc wrapper
}

# is_ape <file>: is it an APE program?
is_ape() {  # (MZqFpD: an APE's PE header; a plain PE, as bin/ape-arm64.exe, isn't one)
  case "$(head -c6 "$1")" in
    MZqFpD|jartsr|APEDBG) return 0 ;;
    *) return 1 ;;
  esac
}

# Overlay this build's libc, headers and native tools on the pinned seed. Convert
# APE helpers to ELF so Linux posix_spawn works without binfmt_misc.
seed_toolchain() {
  local f
  src seed-$ARCH
  rm -rf "$1"
  cp -a "$SRC/seed-$ARCH" "$1"
  "$1/bin/ape-$ARCH.elf" "$1/bin/cosmocc-env.exe" install --no-home-loader
  "$1/bin/ape-$ARCH.elf" "$1/bin/assimilate" -o "$B/assimilate" "$1/bin/assimilate"
  find "$1" -type f -perm -u+x | sort | while read -r f; do
    if is_ape "$f"; then
      "$B/assimilate" -ec "$f"
    fi
  done
  # $COMPILER, an LLVM output (tools/llvm.sh: the llvm job's, the instrumented one, the
  # bootstrap's): its bin/llvm, which every compiler, linker and binutils name links to, its clang
  # headers, and its runtimes where it has them, in place of the release's
  if [ -n "${COMPILER:-}" ]; then
    cp -f "$COMPILER/bin/llvm" "$1/bin/llvm"
    # its runtimes, never the seed's: those may be of another ABI than this libc's. A bootstrap
    # has none, and builds its profile runtime (tool_setup)
    rm -rf "$1"/lib/clang/*/include "$1"/lib/clang/*/lib
    cp -a "$COMPILER/lib/clang/." "$1/lib/clang/"
    if [ -d "$COMPILER/lib/clang-runtimes" ]; then
      rm -rf "$1/lib/clang-runtimes"
      cp -a "$COMPILER/lib/clang-runtimes" "$1/lib/"
    fi
  fi
  # Optional override for just the LLVM multicall binary.
  if [ -n "${PGO_LLVM:-}" ]; then
    cp -f "$PGO_LLVM" "$1/bin/llvm"
  fi

  # the release's libraries for both targets: only this pipeline's, for $ARCH, are to link
  # (a NOLIBC job, which builds a native program, has none: it uses only the seed's build tools)
  rm -rf "$1/include" "$1"/*-linux-cosmo/lib
  if [ -z "${NOLIBC:-}" ]; then
    cp -a "$LIBC/include" "$1/"
    cp -a "$LIBC/$ARCH-linux-cosmo/." "$1/$ARCH-linux-cosmo/"
    # and its programs (cosmo's tools, the APE loader), but not upstream's wrapper scripts and
    # their links (cosmocc, cosmocross, <arch>-unknown-cosmo-cc -> cosmocross, ...), which run
    # GCC: the release's $ARCH compiler names become clang (seed_cpp_wrappers), and its cosmocc
    # (fatcosmocc in later releases) is the fat driver. package.sh's merge keeps them the same
    # way, as the tool jobs' files win there.
    for f in "$LIBC"/bin/*; do
      if [ ! -L "$f" ] && [ "$(head -c2 "$f")" != '#!' ]; then
        cp -f "$f" "$1/bin/"
      fi
    done
  fi
  seed_cpp_wrappers "$1"
  if [ -z "${NOLIBC:-}" ]; then  # (the libc's headers: none in a NOLIBC job's)
    clang_intrinsics "$1"
  fi
}

# profile_rt <bin> <sysroot> <resource dir> <builddir> <arch>...: compiler-rt's profile runtime
# (-fprofile-generate) for each cosmo target <arch>, built by <bin>/clang against <sysroot>'s C
# library, into clang's <resource dir> (tools/llvm.sh, runtimes; tool_setup, for a bootstrap)
profile_rt() {
  local bin sysroot res build a f
  bin=$1 sysroot=$2 res=$3 build=$4
  shift 4
  # The C library hides madvise() & co. without _GNU_SOURCE, which the runtime only sets itself
  # (as _DEFAULT_SOURCE) under __linux__, which cosmo's normalize.inc undefines. The target and
  # sysroot are in the flags too: CMake identifies the compiler with the flags alone, and only
  # adds its own --target and --sysroot once it knows it's clang; a cosmo target without the
  # sysroot has no normalize.inc, which it includes first, and CMake then gives up on clang
  for a; do
    f="--target=$a-unknown-linux-cosmo --sysroot=$sysroot"
    rt "profile-$a" -DCMAKE_SYSTEM_NAME=Linux -DCMAKE_SYSROOT="$sysroot" \
      -DCMAKE_C_COMPILER_TARGET=$a-unknown-linux-cosmo \
      -DCMAKE_CXX_COMPILER_TARGET=$a-unknown-linux-cosmo -DCMAKE_C_FLAGS="$f -D_GNU_SOURCE" \
      -DCMAKE_CXX_FLAGS="$f" -DCMAKE_ASM_FLAGS="$f" \
      -DCOMPILER_RT_BUILD_PROFILE=ON -DCOMPILER_RT_INSTALL_PATH="$res"
  done
}

# rt <name> <cmake args>...: build and install compiler-rt in <builddir>/rt-<name>, with nothing
# but what the arguments turn on, and the tool job's flags (for the seed's compiler) left out
rt() {
  local d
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

# Keep typedefs from normalize.inc out of preprocessor-only configure probes.
# Invoke Clang through the original target name to retain its target and mode.
seed_cpp_wrappers() {
  local n x
  mkdir -p "$1/libexec/cosmo-cpp"
  for n in cc:"" c++:'-isystem "$r/include/third_party/libcxx" '; do
    x=$ARCH-unknown-cosmo-${n%%:*}
    # and not the release's other names for the file that this replaces (since 2026.12.01-40,
    # GCC's driver, whose cc, gcc, g++, ... link to aarch64-unknown-cosmo-c++): through them, clang
    # would run itself as the gcc that it hands what it can't compile (configure's Ada check), and
    # so on without end
    find "$1/bin" -maxdepth 1 -type l -lname "$x" -exec rm -f {} +
    rm -f "$1/bin/$x"
    ln -sf ../../bin/llvm "$1/libexec/cosmo-cpp/$x"
    cat >"$1/bin/$x" <<EOF
#!/bin/sh
# lib.sh, seed_cpp_wrappers: preprocess without normalize.inc, as upstream's cosmocross did
r=\$(cd "\$(dirname "\$0")/.." && pwd)
for a; do
  case \$a in
    -E|-M|-MM) exec "\$r/libexec/cosmo-cpp/$x" -nostdlibinc ${n#*:}-isystem "\$r/include" "\$@" ;;
  esac
done
exec "\$r/libexec/cosmo-cpp/$x" "\$@"
EOF
    chmod 755 "$1/bin/$x"
  done
}

# clang_intrinsics <tree>: cosmo vendors an older clang's intrinsics headers
# (third_party/intel/clang, third_party/aarch64/clang), which its <immintrin.h> & co. include
# under __clang__. Give them <tree>'s clang's, with cosmo's rewrite of their #include <x.h> into
# #include "x.h" for the headers beside them.
clang_intrinsics() {
  python3 -I - "$1" <<'PY'
import glob, os, re, sys
out = sys.argv[1]
resource = glob.glob(os.path.join(out, "lib/clang/*/include"))
if len(resource) != 1:
    sys.exit("clang_intrinsics: no single clang resource directory: %r" % resource)
for arch in ("intel", "aarch64"):
    vendored = os.path.join(out, "include/third_party", arch, "clang")
    names = set(os.listdir(vendored))
    for name in sorted(names):
        new = os.path.join(resource[0], name)
        if not os.path.isfile(new):
            continue  # gone from clang (e.g. avx512er): keep the old one
        text = open(new, encoding="utf-8").read()
        text = re.sub(r'#(\s*)include <([^>]+)>',
                      lambda m: '#%sinclude "%s"' % (m.group(1), m.group(2))
                      if m.group(2) in names else m.group(0), text)
        with open(os.path.join(vendored, name), "w", encoding="utf-8") as f:
            f.write(text)
PY
}

# configure_ <name> <srcdir> [args...]: configure out of tree in a fresh $B/<name>, and cd there
configure_() {
  local s
  rm -rf "$B/$1"
  mkdir -p "$B/$1"
  cd "$B/$1"

  s=$2
  shift 2
  "$s/configure" --build=$ARCH-linux-gnu "$@"
}

# autotools <name> [configure args...]: configure, build and install source <name>
autotools() {
  local n
  n=$1
  shift

  src "$n"
  configure_ "$n" "$SRC/$n" "$@"
  make install
}

# cmake_ <srcdir> [args...]: configure a CMake project in a fresh $B/$T that installs into $P,
# and cd there
cmake_() {
  local s
  s=$1
  shift
  rm -rf "$B/$T"

  # find headers and libraries only in the tool jobs' toolchain and deps, never the host's
  cmake -S "$s" -B "$B/$T" -DCMAKE_INSTALL_PREFIX="$P" -DCMAKE_BUILD_TYPE= \
    -DBUILD_SHARED_LIBS=OFF -DCMAKE_FIND_ROOT_PATH="$SEED;$D" \
    -DCMAKE_FIND_ROOT_PATH_MODE_INCLUDE=ONLY -DCMAKE_FIND_ROOT_PATH_MODE_LIBRARY=ONLY \
    -DCMAKE_FIND_ROOT_PATH_MODE_PACKAGE=ONLY "$@"
  cd "$B/$T"
}

# --- cosmopolitan libc ------------------------------------------------------------------------

# cosmo <toolchain> <make target>...: run cosmopolitan's own build with <toolchain>'s compiler and
# the build helpers in its bin/ (the Makefile's $(COSMOCC)/bin: zipobj, ar.ape, ...), with
# $COSMO_MAKE, a seed release's make. V=0 prints one line per build step (full output on failure).
# Its make would import CFLAGS & co. from the environment, overriding cosmo's per-file flags.
cosmo() {
  local cosmo_tc cosmo_w cosmo_f cosmo_h
  cosmo_tc=$1
  shift
  if [ -n "${WARM:-}" ]; then  # its GCC through ccache, known by its compilers proper
    cosmo_w=$B/warm-cosmo
    if [ "$(cat "$cosmo_w/for" 2>/dev/null)" != "$cosmo_tc" ]; then
      rm -rf "$cosmo_w"
      mkdir -p "$cosmo_w/bin"
      for cosmo_f in "$cosmo_tc"/libexec/gcc/*/*/cc1 "$cosmo_tc"/libexec/gcc/*/*/cc1plus; do
        [ -f "$cosmo_f" ] || { echo "cosmo: no compiler $cosmo_f" >&2; exit 1; }
      done
      cat "$cosmo_tc"/libexec/gcc/*/*/cc1 "$cosmo_tc"/libexec/gcc/*/*/cc1plus | sha256sum |
        cut -d' ' -f1 >"$cosmo_w/id"
      warm_compiler gcc "$(cat "$cosmo_w/id")"
      for cosmo_f in "$cosmo_tc"/bin/*; do
        case ${cosmo_f##*/} in
          *-linux-cosmo-gcc|*-linux-cosmo-g++|*-linux-cosmo-c++|*-linux-cosmo-cc)
            # ccache starts the driver with execv(), which can't start an APE: make it ELF
            if [ ! -L "$cosmo_f" ] && is_ape "$cosmo_f"; then
              cosmo_h=$(uname -m)  # the host's loader, which ARCH=x86_64 on AArch64 isn't
              [ "$cosmo_h" != arm64 ] || cosmo_h=aarch64
              "$cosmo_tc/bin/ape-$cosmo_h.elf" "$cosmo_tc/bin/assimilate" -ec "$cosmo_f"
            fi
            warm_wrap "$cosmo_w/bin" "$cosmo_f" ;;
          *) ln -s "$cosmo_f" "$cosmo_w/bin/" ;;
        esac
      done
      echo "$cosmo_tc" >"$cosmo_w/for"
    fi
    warm_compiler gcc "$(cat "$cosmo_w/id")"
    cosmo_tc=$cosmo_w
  fi
  env -u CFLAGS -u CXXFLAGS -u CPPFLAGS -u LDFLAGS V=0 "${COSMO_MAKE:?}" -C "$SRC/cosmopolitan" \
    COSMOCC="$cosmo_tc" TOOLCHAIN="$cosmo_tc/bin/$ARCH-linux-cosmo-" CONFIG_TARGET_ARCH= TLSCC= \
    CCFLAGS="-Wno-error $GZFLAGS" "$@"
}

# libc_src: fresh cosmopolitan sources, with current time zone data
libc_src() {
  rm -rf "$SRC/cosmopolitan"
  src cosmopolitan
  tz_zoneinfo
}

# tz_zoneinfo: cosmopolitan's zone files, which programs embed as /zip/usr/share/zoneinfo, are a
# subset of the IANA data. Compile the pinned tzdata with its own release's zic, built by
# the host's cc (the Debian gcc that the jobs which run this install: zic only runs here),
# install every zone and link, and list them all for cosmo's build
# (cosmopolitan change 0021): third_party/tz/zoneinfo.mk embeds them, and zoneinfo.inc yoinks
# them into every program that uses localtime().
tz_zoneinfo() {
  local c
  src tzcode tzdata
  rm -rf "$B/tz"
  mkdir -p "$B/tz/out"
  cp -R "$SRC/tzcode/." "$SRC/tzdata/." "$B/tz/"
  # cosmo has mempcpy(), which tzcode would otherwise define itself
  make -C "$B/tz" CC=cc CFLAGS=-O2 CPPFLAGS= LDFLAGS= zic
  (cd "$B/tz" && ./zic -b slim -d out africa antarctica asia australasia europe northamerica \
    southamerica etcetera backward factory)

  c=$SRC/cosmopolitan
  rm -rf "$c/usr/share/zoneinfo"
  cp -RL "$B/tz/out" "$c/usr/share/zoneinfo"  # links as files: zip entries can't link
  { echo usr/share/zoneinfo/
    (cd "$c" && find usr/share/zoneinfo -mindepth 1 \( -type d -printf '%p/\n' -o -printf '%p\n' \)) |
      sort
  } >"$B/tz/list"
  { echo 'LIBC_TIME_ZONEINFOS := \'
    sed -e 's/^/\t/' -e '$!s/$/ \\/' "$B/tz/list"
  } >"$c/third_party/tz/zoneinfo.mk"
  sed 's/.*/__static_yoink("&");/' "$B/tz/list" >"$c/third_party/tz/zoneinfo.inc"
}

# libc_mode <toolchain> <dest> <mode> [fixupobj]: build one library mode ("" = default) and
# install it into <dest>/$ARCH-linux-cosmo/lib/<mode>. The toolchain's fixupobj has the
# x86-64 IFUNC relocation fix for lld (cosmopolitan change 0025).
libc_mode() {
  local m f x
  m=$ARCH${3:+-$3}
  f="libc/crt/crt.o libc/crt/crtfastmath.o third_party/libcxx/libcxx.a"
  if [ $ARCH = x86_64 ]; then
    f="$f ape/ape.lds ape/ape.o ape/ape-no-modify-self.o ape/ape-copy-self.o"
  else
    f="$f ape/aarch64.lds"
  fi

  log "cosmopolitan libc, ${3:-default} mode ($ARCH)"
  cosmo "$1" m=$m FIXUPOBJ="${4:-$1/bin/fixupobj}" o/$m/cosmopolitan.a $(for x in $f; do echo o/$m/$x; done)

  L=$2/$ARCH-linux-cosmo/lib/$3
  mkdir -p "$L"
  cp -f "$SRC/cosmopolitan/o/$m/cosmopolitan.a" "$L/libcosmo.a"
  for x in $f; do
    cp -f "$SRC/cosmopolitan/o/$m/$x" "$L/"
  done
}

# --- tools --------------------------------------------------------------------------------------

# tool: run a tools/<name>.sh job: its build() builds <name> with the seed toolchain into
# $P=$O/$ARCH/tools/<name> (cosmocc directory layout), with private dependencies in $D. Its
# compiler ($COMPILER, seed_toolchain) is the llvm job's output; LLVM's own is the seed release's
# ($LLVM_BUILDER, if set, in its place). The key covers the seed release (USES), the libc and the
# compiler's key: a new one of any of them rebuilds every tool. For LLVM the libc is a weak input
# ($LIBC_WEAK; job). A script's variants may name their own outputs ($TOOL, in place of <name>;
# tools/llvm.sh), and add the files their outputs also depend on to the key ($KEY_FILES). Their
# build directories stay <name>'s: the paths that a build compiles its sources at are the same in
# every variant.
tool() {
  local n libc_key tool_flags
  T=$(basename "$0" .sh)
  D=$B/deps-$T
  USES="$USES seed-$ARCH"
  if [ -z "${COMPILER+set}" ]; then
    if [ "$T" = llvm ]; then
      COMPILER=${LLVM_BUILDER:-}
    else
      COMPILER=$O/$ARCH/tools/llvm
    fi
  fi
  # the other tool jobs' outputs that this one builds with (NEEDS: ci.sh fetches them)
  for n in ${NEEDS:-}; do
    KEY_FILES="${KEY_FILES:-} $O/$ARCH/tools/$n/.key"
  done
  libc_key=$LIBC/.key
  if [ -n "${NOLIBC:-}" ]; then  # a native program (LLVM's bootstrap): no input of the libc's
    libc_key=
  elif [ -n "${LIBC_WEAK:-}" ]; then
    WEAK=$(cat "$LIBC/.key")
    libc_key=
  fi

  toolchain "$SEED"
  tool_flags=$TOOLFLAGS
  case " $SPEED_TOOLS " in *" $T "*) tool_flags="$tool_flags -O2" ;; esac
  # cosmo's errno, signal, poll, ... constants are variables, so C++'s brace initializers narrow
  # them (`pollfd pfd = { fd, POLLIN | POLLPRI, 0 }`, int to int16_t): GCC warns, clang refuses
  export CFLAGS="$tool_flags $LTO" CXXFLAGS="$tool_flags $LTO -Wno-c++11-narrowing"
  # lld's ThinLTO cache would keep up to 75% of the free disk: cap it. --icf=safe: lld folds
  # identical functions whose addresses no code compares (ThinLTO's objects say which), 2% of
  # CMake; not the C library's, which GCC builds without that table
  export LDFLAGS="$tool_flags $LTO -Wl,--icf=safe -L$D/lib${WARM:+ -Wl,--thinlto-cache-dir=$WARM/thinlto \
-Wl,--thinlto-cache-policy=cache_size_bytes=3g}"
  export CPPFLAGS="-I$D/include" PKG_CONFIG_PATH="$D/lib/pkgconfig" PKG_CONFIG_LIBDIR="$D/lib/pkgconfig"

  LICENSES=${LICENSES-${USES% seed-$ARCH}}
  log "${TOOL:-$T} ($ARCH)"
  # a tool built by another compiler (an instrumented one in PGO training) is another output
  SETUP=tool_setup job "$O/$ARCH/tools/${TOOL:-$T}" ${libc_key:+"$libc_key"} \
    ${COMPILER:+"$COMPILER/.key"} ${PGO_LLVM:+"$PGO_LLVM"} ${KEY_FILES:-}
}

# llvm_sources: the hash of what decides the code that an LLVM generates: its sources and patches
# and its build recipe (tools/llvm.sh). The profile's weak input, and in each release's notes
llvm_sources() (
  USES=llvm KEY_NOLIB=1
  key "$ROOT/tools/llvm.sh"
)

# seed_tools <dir>: the build tools of <dir>, a seed toolchain (seed_toolchain, which made them
# ELF), first on PATH, in $B/seed-tools: the release builds its successor with its own CMake,
# Ninja, make and Python, and its text tools, so a job also tests them. Not the shell, which
# configure scripts name themselves (/bin/sh), nor the seed's compiler names, which would hide the
# host's (cc, ld, ...) from the builds' own host tools. DOGFOOD=0: the host's tools.
SEED_TOOLS="bin/cmake bin/ninja bin/make bin/python posix/bin/sed posix/bin/grep posix/bin/gawk
  posix/bin/patch posix/bin/diff posix/bin/find posix/bin/xargs posix/bin/xz posix/bin/gzip"
seed_tools() {
  local st_t
  [ "${DOGFOOD:-1}" = 1 ] || return 0
  rm -rf "$B/seed-tools"
  mkdir -p "$B/seed-tools"
  for st_t in $SEED_TOOLS; do
    ln -s "$1/$st_t" "$B/seed-tools/${st_t##*/}"
  done
  ln -s python "$B/seed-tools/python3"
  ln -s gawk "$B/seed-tools/awk"
  ln -s make "$B/seed-tools/gmake"  # which CMake looks for first
  case ":$PATH:" in *":$B/seed-tools:"*) ;; *) export PATH="$B/seed-tools:$PATH" ;; esac
}

# tool_setup: what a tool job's build() starts from (job runs it first): the toolchain, its build
# tools, and an empty deps directory
tool_setup() {
  local ts_res
  rm -rf "$D"
  mkdir -p "$D"
  seed_toolchain "$SEED"
  seed_tools "$SEED"
  # a bootstrap compiler (tools/llvm.sh, LLVM_BOOT: a native program, without this libc) has no
  # runtimes of its own: its profile runtime, for -fprofile-generate, against this libc. (Its
  # LLVM sources are in the compiler's key)
  if [ -n "${COMPILER:-}" ] && [ -z "${NOLIBC:-}" ] && ! [ -d "$COMPILER"/lib/clang/*/lib ]; then
    (USES=llvm; src llvm)
    ts_res=$SEED/lib/clang/$("$SEED/bin/clang" -dumpversion | cut -d. -f1)
    profile_rt "$SEED/bin" "$SEED" "$ts_res" "$B" "$ARCH"
  fi
  [ -n "${NOLIBC:-}" ] || warm_toolchain "$SEED"
}

# deps_use: the libraries and headers of the deps job (tools/deps.sh), in this job's $D; for a
# tool that sets NEEDS="deps"
deps_use() {
  cp -R "$O/$ARCH/tools/deps/." "$D/"
  rm -f "$D/.key"
}

# dep_cacert: $D/cacert.o, which embeds Mozilla's CA bundle (as curl distributes it) as
# /zip/usr/share/ssl/cert.pem in every program it's linked into
dep_cacert() {
  src cacert
  # zipobj takes relative input paths (-N only names the entry): its default-mode build checks
  (cd "$SRC/cacert" && "$SEED/bin/zipobj" -a $ARCH -N usr/share/ssl/cert.pem -o "$D/cacert.o" *.pem)
}
