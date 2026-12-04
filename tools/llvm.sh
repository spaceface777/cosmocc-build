#!/bin/sh
# Build the LLVM multicall program, Clang headers, runtimes, and clang-format.
ROOT=$(cd "$(dirname "$0")/.." && pwd)
. "$ROOT/lib.sh"
. "$ROOT/tools/picolibc.inc"

USES="llvm zlib zstd picolibc"

# Select the optimized, instrumented, bootstrap, or comparison build.
# - the llvm job's: optimized with this pipeline's profile ($O/$ARCH/pgo/profile, IR PGO), as
#   the output llvm. The libc is a weak input of its key (lib.sh, tool), and the profile's key
#   is a hard one
# - LLVM_PGO_GENERATE=<dir>: instrumented, writing its counts to <dir> (pgo.sh, the training's
#   compiler), as the output llvm-instr
# - LLVM_BOOT=1: the bootstrap, built by the host's clang as a native program (ci.sh, FORCE=boot),
#   as the output llvm-boot
# - LLVM_CHECK=repro|selfcheck: the llvm job's build again, as the output llvm-<check>, which ci.sh
#   compares with the stored llvm output and never stores
# - LLVM_TRAIN=<target>...: the llvm job's recipe (without its profile), building only those
#   targets, as PGO training (pgo.sh, with the instrumented LLVM as COMPILER): the output
#   llvm-train, which installs nothing. With LLVM_TRAIN_AFTER=<target>...: only what those
#   targets don't build (train_after), which another training job builds
# The seed release's LLVM compiles every variant but the bootstrap ($LLVM_BUILDER in its place:
# the bootstrap's, or for the self-check the llvm output itself; lib.sh, tool).
PGO=
PGO_USE=
mkdir -p "$B"
if [ -n "${LLVM_BOOT:-}" ]; then
  TOOL=llvm-boot
  COMPILER=  # the host's
  USES=llvm  # with the host's zlib and zstd
  NOLIBC=1   # and its libc: the job starts without this pipeline's (lib.sh, tool)
elif [ -n "${LLVM_TRAIN:-}" ]; then
  TOOL=llvm-train
  KEY_FILES=$ROOT/tools/picolibc.inc
elif [ -n "${LLVM_PGO_GENERATE:-}" ]; then
  TOOL=llvm-instr
  PGO="-fprofile-generate=$LLVM_PGO_GENERATE"
  echo "$PGO" >"$B/llvm-instr.pgo"  # the directory is in the binary, so in its key
  KEY_FILES="$B/llvm-instr.pgo $ROOT/tools/picolibc.inc"
else
  TOOL=llvm${LLVM_CHECK:+-$LLVM_CHECK}
  LIBC_WEAK=1
  PGO_USE=$O/$ARCH/pgo/profile/llvm.profdata
  KEY_FILES="$O/$ARCH/pgo/profile/.key $ROOT/tools/picolibc.inc"
  # comdat and weak functions' mismatches too, which clang leaves out by default: C++'s inline
  # functions and templates (build, the IR PGO summary)
  PGO="-fprofile-use=$PGO_USE -mllvm -no-pgo-warn-mismatch-comdat-weak=false"
  PGO="$PGO -Wno-profile-instr-out-of-date -Wno-profile-instr-unprofiled -Wno-profile-instr-missing"
fi

# pgo_paths <profile>: IR PGO names each file-local function (static, or in an anonymous
# namespace) by the path of its source file, as the compiler got it. A profile trained on LLVM's
# sources elsewhere than $SRC/llvm has none of their counts here: a third of its functions.
# Refuse a profile that has any.
pgo_paths() {
  local total other
  "$SEED/bin/llvm-profdata" show --all-functions "$1" | sed -n 's/^  \(.*\);.*:$/\1/p' |
    sort | uniq -c | sort -rn >"$B/llvm-pgo-paths"
  total=$(awk '{ n += $1 } END { print n + 0 }' "$B/llvm-pgo-paths")
  other=$(grep -v " $SRC/llvm/" "$B/llvm-pgo-paths" | awk '{ n += $1 } END { print n + 0 }')
  log "profile: $total file-local functions, $other of them from sources elsewhere than $SRC/llvm"
  if [ "$other" -gt 0 ]; then
    grep -v " $SRC/llvm/" "$B/llvm-pgo-paths" | head -3
    echo "llvm.sh: the profile was trained on sources at another path" >&2
    exit 1
  fi
}

# Fail if a compiler or linker crashed in a configure probe. Otherwise the probe
# can silently disable a feature.
no_crashes() {
  local crashes f
  crashes='PLEASE submit a bug report|Stack dump:|due to signal|Segmentation fault'
  for f; do
    if [ -f "$f" ] && grep -l -E "$crashes|Invalid memory address" "$f"; then
      echo "llvm.sh: a compiler or linker crashed in a configure probe (in the file above)" >&2
      exit 1
    fi
  done
}

# Use release builds without LLVM assertions.
ASSERTIONS=OFF

# ThinLTO limits link time and memory when building the multicall program.
LTO="-flto=thin"

# multicall tools that the packages don't ship (Darwin, Windows and debuginfod tools, ...);
# lld's other flavours (lld-link, ld64.lld, wasm-ld) are lld itself
UNUSED_TOOLS="DSYMUTIL LLVM_CGDATA LLVM_DEBUGINFOD LLVM_DEBUGINFOD_FIND LLVM_DWP LLVM_GSYMUTIL
  LLVM_IFS LLVM_LIBTOOL_DARWIN LLVM_LIPO LLVM_ML LLVM_OFFLOAD_BINARY LLVM_RC SANCOV"

# the multicall program's tools that the packages ship, as links to bin/llvm
TOOLS="clang clang++ clang-cpp ld.lld llvm-ar llvm-ranlib llvm-nm llvm-objcopy llvm-strip
  llvm-objdump llvm-readobj llvm-readelf llvm-size llvm-symbolizer llvm-addr2line llvm-cxxfilt
  llvm-profdata llvm-cov"

# The bare-metal ABIs that ship compiler-rt's builtins, as <variant> <target> <flags>: the pico 2
# (Cortex-M33) without and with its FPU, and the pico (Cortex-M0+). clang picks the variant from
# its flags with lib/clang-runtimes/multilib.yaml, also for --target=arm-none-eabi -mcpu=..., as
# Zephyr calls it. Their C library is picolibc (tools/picolibc.inc), built after the builtins.
BAREMETAL="thumbv8m.main_soft_nofp thumbv8m.main-unknown-none-eabi -mfloat-abi=soft
  thumbv8m.main_hard_fpv5_sp_d16 thumbv8m.main-unknown-none-eabihf -mfloat-abi=hard,-mfpu=fpv5-sp-d16
  thumbv6m_soft_nofp thumbv6m-unknown-none-eabi -mfloat-abi=soft"

# runtimes <bin> <sysroot> <prefix> <builddir>: compiler-rt, built by <bin>/clang: the profile
# runtime of both cosmo targets (-fprofile-generate, for PGO), against <sysroot>'s C library,
# into clang's resource directory under <prefix>, and the BAREMETAL builtins into
# <prefix>/lib/clang-runtimes. The archives are code for the targets, not for this host.
runtimes() {
  local bin sysroot prefix build res a f y dir target flags t fpu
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

# llvm_config <cmake command>...: run it with LLVM's configuration, the packages' LLVM's and the
# bootstrap's: clang and lld, the three targets, one multicall program targeting cosmo by default,
# no tests, docs or unused tools. Its revision (clang --version: "(cosmocc-<hash>)") is LLVM's
# source key: the pinned release and our patches, not this checkout's commit, which would make
# every build differ. LLVM's caches compare it: without one, lld's ThinLTO cache reused objects
# that an LLVM with other patches but the same version had generated (its key has the bitcode,
# the options, the version and the revision, not the compiler), as clang reuses precompiled
# headers and modules
llvm_config() {
  local rev
  rev=$(USES=llvm; KEY_NOLIB=1; key /dev/null)  # (key reads its files: none, but the sources)
  "$@" -DLLVM_FORCE_VC_REVISION="cosmocc-$(echo "$rev" | cut -c1-12)" -DCMAKE_BUILD_TYPE=Release -DCMAKE_C_FLAGS_RELEASE="-O2 -DNDEBUG" \
    -DCMAKE_CXX_FLAGS_RELEASE="-O2 -DNDEBUG" -DLLVM_ENABLE_PROJECTS="clang;lld" \
    -DLLVM_TARGETS_TO_BUILD="X86;AArch64;ARM" -DLLVM_TOOL_LLVM_DRIVER_BUILD=ON \
    -DLLVM_DEFAULT_TARGET_TRIPLE=$ARCH-unknown-linux-cosmo -DCLANG_DEFAULT_LINKER=lld \
    -DLLVM_ENABLE_ASSERTIONS=$ASSERTIONS -DLLVM_PARALLEL_LINK_JOBS=1 -DLLVM_INCLUDE_TESTS=OFF \
    -DLLVM_INCLUDE_BENCHMARKS=OFF -DLLVM_INCLUDE_EXAMPLES=OFF -DLLVM_INCLUDE_DOCS=OFF \
    -DCLANG_INCLUDE_TESTS=OFF -DCLANG_INCLUDE_DOCS=OFF -DLLVM_APPEND_VC_REV=OFF \
    -DLLVM_ENABLE_ZLIB=FORCE_ON -DLLVM_ENABLE_ZSTD=FORCE_ON -DLLVM_USE_STATIC_ZSTD=ON \
    -DLLVM_ENABLE_LIBXML2=OFF -DLLVM_ENABLE_LIBEDIT=OFF -DLLVM_ENABLE_LIBPFM=OFF \
    -DLLVM_ENABLE_CURL=OFF -DLLVM_ENABLE_HTTPLIB=OFF \
    -DCLANG_TOOL_CLANG_INSTALLAPI_BUILD=OFF -DCLANG_TOOL_CLANG_SCAN_DEPS_BUILD=OFF \
    -DCLANG_TOOL_OFFLOAD_ARCH_BUILD=OFF \
    $(for t in $UNUSED_TOOLS; do echo "-DLLVM_TOOL_${t}_BUILD=OFF"; done)
}

# build_boot: the bootstrap's LLVM: these sources and patches, built by Debian's clang 19 (the
# .boot job template installs it) with the host's libraries, as a native program: glibc, with
# libstdc++, zlib and zstd linked in, so that it runs in any job of the CI image. Its bin/llvm and
# clang headers compile llvm-instr and llvm in place of the seed release's LLVM (lib.sh,
# LLVM_BUILDER), whose runtimes they keep (seed_toolchain).
build_boot() {
  local h
  src llvm
  h=${LLVM_BOOT_HOST:-/usr/lib/llvm-19/bin}
  "$h/clang" --version
  rm -rf "$B/llvm"
  # the host's compiler and libraries: not the tool jobs' compiler, flags and search paths
  set -- env -u CC -u CXX -u AR -u NM -u RANLIB -u STRIP -u LD -u CFLAGS -u CXXFLAGS -u CPPFLAGS \
    -u LDFLAGS -u PKG_CONFIG_PATH -u PKG_CONFIG_LIBDIR
  llvm_config "$@" cmake -S "$SRC/llvm/llvm" -B "$B/llvm" -DCMAKE_INSTALL_PREFIX="$P" \
    -DCMAKE_C_COMPILER="$h/clang" -DCMAKE_CXX_COMPILER="$h/clang++" -DLLVM_USE_LINKER=lld \
    -DLLVM_STATIC_LINK_CXX_STDLIB=ON -DZLIB_USE_STATIC_LIBS=ON
  "$@" make -C "$B/llvm" install-llvm-driver install-clang-resource-headers
}

# seed_sources: the self-check (LLVM_CHECK=selfcheck) compares this LLVM with itself rebuilt by
# itself, which only matches if the seed that built it is from the same sources: the seed's
# release notes name them (ci.sh, notes)
seed_sources() {
  local s
  s=$(sed -n 's/^| LLVM | .*sources `\([0-9a-f]*\)`.*/\1/p' "$SRC/seed-$ARCH/BUILD_INFO" \
    2>/dev/null) || s=
  if [ "$s" != "$(llvm_sources)" ]; then
    echo "llvm.sh: the seed release's LLVM is from other sources (${s:-unknown}) than these" \
      "($(llvm_sources)): the self-check needs a seed built from these; bump the seed first" >&2
    exit 1
  fi
}

# train_after: the training's LLVM_TRAIN targets after LLVM_TRAIN_AFTER's, which another part of
# the training builds: only the libraries that LLVM_TRAIN's targets need and the other part's
# don't, each library's objects without its dependencies (as make <library>/fast, at once), once the
# headers that TableGen generates are there, and the precompiled headers that they reuse (LLVM's
# libraries reuse a dependency's). Everything else that this job compiles or links (the configure
# probes, zlib, zstd, the TableGen programs and what they generate, and the other part's
# precompiled headers) is the other part's workload: its counts go to $B/llvm-train-setup, which is
# deleted (build exported LLVM_PROFILE_FILE, which the instrumented LLVM writes to in place of its
# own directory). CMake's file API gives each target's type and dependencies, and each library's
# build.make the precompiled header that its objects need.
train_after() {
  cd "$B/llvm"
  mkdir -p .cmake/api/v1/query
  : >.cmake/api/v1/query/codemodel-v2
  cmake . >/dev/null
  python3 -I - "$LLVM_TRAIN" "$LLVM_TRAIN_AFTER" >"$B/llvm-train.mk" <<'PY'
import glob, json, os, re, sys
train, after = sys.argv[1].split(), sys.argv[2].split()
reply = ".cmake/api/v1/reply"
index = json.load(open(max(glob.glob(os.path.join(reply, "index-*.json")))))
model = json.load(open(os.path.join(reply, index["reply"]["codemodel-v2"]["jsonFile"])))
targets = {}  # name: (type, the targets that it depends on, its CMakeFiles/<name>.dir)
for t in model["configurations"][0]["targets"]:
    j = json.load(open(os.path.join(reply, t["jsonFile"])))
    d = j["paths"]["build"]
    targets[t["name"]] = (j["type"], [x["id"].split("::")[0] for x in j.get("dependencies", [])],
                          ("" if d == "." else d + "/") + "CMakeFiles/%s.dir" % t["name"])
def closure(names):
    seen, todo = set(), list(names)
    while todo:
        n = todo.pop()
        if n not in seen:
            seen.add(n)
            todo += targets[n][1]
    return seen
need = closure(train)
gens = sorted(n for n in need if targets[n][0] == "UTILITY")
libs = sorted(need - closure(after) - set(gens))
setup = closure(gens)
pch = {}  # library: the precompiled header that its objects need, as (its owner, its file)
for n in libs:
    if targets[n][0] not in ("STATIC_LIBRARY", "OBJECT_LIBRARY"):
        sys.exit("llvm.sh: %s, which only %s needs, is a %s, not a library" % (n, train, targets[n][0]))
    if n in setup:
        sys.exit("llvm.sh: generating the headers builds %s, which only %s needs" % (n, train))
    # (the rules that make an object wait for one, in paths from the top of the build)
    for f in set(re.findall(r"^\S+\.o: (\S+)/cmake_pch\.hxx\.pch$",
                            open(targets[n][2] + "/build.make").read(), re.M)):
        owner = [m for m in targets if targets[m][2] == f]
        if len(owner) != 1:
            sys.exit("llvm.sh: %s needs %s/cmake_pch.hxx.pch, of no target" % (n, f))
        if owner[0] != n:
            pch[n] = (owner[0], f)
def make_pch(owner, f):
    return "\t+$(MAKE) -f %s/build.make %s/cmake_pch.hxx.pch\n" % (f, f)
# gen: the headers, with what generates them (CMake's own rules, with each target's dependencies),
# and the other part's precompiled headers that these libraries reuse
print("gen:\n\t+$(MAKE) -f CMakeFiles/Makefile2 %s" % " ".join(targets[n][2] + "/all" for n in gens))
for o, f in sorted(set(pch.values())):
    if o not in libs:
        print(make_pch(o, f), end="")
# all: each library alone (what CMake's <library>/all runs, without its dependencies: depend
# generates the library's own sources, such as lld's VCSVersion.inc), after the object libraries
# whose objects it archives and the precompiled header that it reuses, which its owner builds first
print("all: %s" % " ".join(libs))
owners = sorted(set(o for o, f in pch.values() if o in libs))
for o in owners:
    print("pch.%s:\n%s" % (o, make_pch(o, targets[o][2])), end="")
for n in libs:
    pre = [d for d in targets[n][1] if d in libs and targets[d][0] == "OBJECT_LIBRARY"]
    pre += ["pch." + o for o in owners if o == n or pch.get(n, ("",))[0] == o]
    d = targets[n][2]
    print("%s: %s\n\t+$(MAKE) -f %s/build.make %s/depend\n\t+$(MAKE) -f %s/build.make %s/build"
          % (n, " ".join(pre), d, d, d, d))
print(".PHONY: gen all %s" % " ".join(libs + ["pch." + o for o in owners]))
sys.stderr.write("llvm.sh: %d libraries after %s, with %d generators and %d precompiled headers\n"
                 % (len(libs), " ".join(after), len(gens), len(set(pch.values()))))
PY
  make -f "$B/llvm-train.mk" gen
  unset LLVM_PROFILE_FILE
  rm -rf "$B/llvm-train-setup"
  make -f "$B/llvm-train.mk" all
}

build() {
  local tools f t v
  if [ -n "${LLVM_BOOT:-}" ]; then
    build_boot
    return
  fi
  if [ "${LLVM_CHECK:-}" = selfcheck ]; then
    seed_sources
  fi
  if [ -n "${LLVM_TRAIN_AFTER:-}" ]; then
    # (train_after: this job's own compiles and links are the other part's)
    export LLVM_PROFILE_FILE=$B/llvm-train-setup/default_%m.profraw
  fi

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
  if [ -n "$PGO_USE" ]; then
    pgo_paths "$PGO_USE"
  fi
  # the compilers', not the runtimes' (rt() leaves these out) nor zlib's and zstd's
  export CFLAGS="$CFLAGS $PGO" CXXFLAGS="$CXXFLAGS $PGO" LDFLAGS="$LDFLAGS $PGO"
  # -O2, after the tool flags' -Os: the compilers' speed matters more than their size
  llvm_config cmake_ "$SRC/llvm/llvm" -DLLVM_HOST_TRIPLE=$ARCH-unknown-linux-cosmo \
    -DLLVM_ENABLE_PIC=OFF
  no_crashes "$B/zlib/configure.log" "$B/llvm/CMakeFiles/CMakeConfigureLog.yaml"
  if [ -n "${LLVM_TRAIN_AFTER:-}" ]; then
    train_after
    return
  elif [ -n "${LLVM_TRAIN:-}" ]; then
    make $LLVM_TRAIN
    return
  fi
  # all of the build's output in a file, and in the job's log without IR PGO's warnings, which
  # alone could pass the CI's 4 MB log cap
  rm -f "$B/llvm-build.rc"
  { if make install-llvm-driver install-clang-resource-headers install-clang-format; then
      echo 0 >"$B/llvm-build.rc"
    else
      echo $? >"$B/llvm-build.rc"
    fi
  } 2>&1 | tee "$B/llvm-build.log" | grep -v -E 'Wbackend-plugin|warnings? generated' || true
  [ "$(cat "$B/llvm-build.rc")" = 0 ]
  # IR PGO's own warnings (-Wbackend-plugin): the functions whose code changed since the training
  # (a hash mismatch), which get no counts. A fresh profile has 2 (main in clang-tblgen and
  # clang-format: the profile's main is the multicall driver's), plus any comdat ones
  if [ -n "$PGO_USE" ]; then
    sed -n 's/.*(hash mismatch) \([^ ]*\) Hash = .*/\1/p' "$B/llvm-build.log" | sort -u \
      >"$B/llvm-pgo-mismatches"
    log "IR PGO: $(wc -l <"$B/llvm-pgo-mismatches") functions changed since the training" \
      "(hash mismatches), $(grep -c 'Wbackend-plugin' "$B/llvm-build.log") warnings in all"
    head -5 "$B/llvm-pgo-mismatches"
  fi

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
  no_crashes "$B"/rt-*/CMakeFiles/CMakeConfigureLog.yaml
  picolibc "$P"
}

tool
