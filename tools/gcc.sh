#!/bin/sh
# GCC for one target, i.e. half of the toolchain, and binutils for both, built by the seed's clang
# with LTO and linked with this pipeline's libc. Run it as gcc-aarch64.sh or gcc-x86_64.sh (symlinks
# to this file), so that the two targets are separate, parallel jobs. (gcc's configure needs its
# target's as/ld, so those can't be split: each job builds binutils, whose two are the same.)
ROOT=$(cd "$(dirname "$0")/.." && pwd)
. "$ROOT/lib.sh"
. "$ROOT/tools/gcc.inc"

USES="gcc gmp mpfr mpc binutils"
# compiled by the seed's clang, not this pipeline's LLVM: the gcc stage builds it right after the
# libc, beside the LLVM chain (ci.sh). With BUILDER=boot, by the bootstrap's (LLVM_BUILDER, lib.sh),
# as LLVM is: the seed's clang may generate code for another ABI than this libc's
COMPILER=${COMPILER-${LLVM_BUILDER:-}}

# Select the instrumented or the optimized build (IR PGO with the seed's clang, as tools/llvm.sh's):
# - GCC_PGO_GENERATE=<dir>: instrumented, writing its counts to <dir> (pgo-gcc.sh, the training's
#   compiler), as the output gcc-<target>-instr
# - else optimized with the profile that pgo-gcc.sh trained on the target's own architecture,
#   $O/<target>/pgo/gcc, for this host's build too. Where a function's code differs between hosts
#   (GCC's host configuration), it has no counts. Binutils, one program for both targets
#   (build_binutils_mc), with both targets' profiles merged: the same program from either
#   target's job. Both profiles are hard inputs of the key.
target=$(basename "$0" .sh)
target=${target#gcc-}
mkdir -p "$B"
if [ -n "${GCC_PGO_GENERATE:-}" ]; then
  TOOL=gcc-$target-instr
  GCC_PGO="-fprofile-generate=$GCC_PGO_GENERATE"
  echo "$GCC_PGO" >"$B/gcc-$target-instr.pgo"  # the directory is in the binary, so in its key
  KEY_FILES="$B/gcc-$target-instr.pgo $ROOT/tools/gcc.inc"
else
  GCC_PGO="-fprofile-use=$O/$target/pgo/gcc/gcc.profdata -Wno-profile-instr-out-of-date"
  GCC_PGO="$GCC_PGO -Wno-profile-instr-unprofiled -Wno-profile-instr-missing"
  KEY_FILES="$O/x86_64/pgo/gcc/.key $O/aarch64/pgo/gcc/.key $ROOT/tools/gcc.inc"
fi

# build_binutils_mc <prefix>: binutils for both targets as one program, bin/cosmo-binutils, and
# every tool's names for both (bin/<target>-<tool>, <target>/bin/<tool>), as links to it. The
# tools but the assembler are built once for both targets (--enable-targets); an assembler is a
# target's throughout, so aarch64's is a second configuration's. As BSD's crunchgen makes one
# program: each tool's own objects (from its make -n link line) are linked with ld -r into one
# object (lld runs their LTO), its main renamed <tool>_main and every other symbol made local, so
# that no two tools' names clash; the libraries (bfd, opcodes, ...) and the builtin LTO plugin
# come once, and patches/binutils/multicall.c chooses the tool by its name. About 13 MiB for what
# was 50 MiB for each target.
build_binutils_mc() {
  local bu w x id d objs a bt n
  configure_ binutils "$SRC/binutils" $COMMON --prefix="$1" --target=x86_64-linux-cosmo \
    --enable-targets=x86_64-linux-cosmo,aarch64-linux-cosmo --enable-deterministic-archives \
    --enable-plugins --disable-gdb --disable-gdbserver --disable-sim --disable-gprof \
    --disable-gprofng \
    --without-mmap  # bfd maps sections at page-size offsets, which fails on Windows (NOTES.md)
  # cosmo binaries can't dlopen(), see patches/binutils/builtin-lto-plugin.c
  $CC $CFLAGS -c -o lto-plugin.o -DBASE_VERSION=\"$(cat "$SRC/gcc/gcc/BASE-VER")\" \
    -I"$SRC/gcc/lto-plugin" -I"$SRC/gcc/include" "$ROOT/patches/binutils/builtin-lto-plugin.c"
  make configure-host  # first, so that the plugin object never reaches configure tests
  make LDFLAGS="${LDFLAGS:-} $PWD/lto-plugin.o"
  bu=$B/binutils
  configure_ binutils-as-aarch64 "$SRC/binutils" $COMMON --target=aarch64-linux-cosmo \
    --enable-deterministic-archives --disable-gdb --disable-gdbserver --disable-sim \
    --disable-gprof --disable-gprofng --without-mmap
  make configure-host
  make all-gas

  w=$B/binutils-mc
  rm -rf "$w"
  mkdir -p "$w"
  for x in addr2line:binutils:addr2line:addr2line.c ar:binutils:ar:ar.c ranlib:binutils:ranlib:ar.c \
      nm:binutils:nm-new:nm.c objcopy:binutils:objcopy:objcopy.c strip:binutils:strip-new:objcopy.c \
      objdump:binutils:objdump:objdump.c readelf:binutils:readelf:readelf.c size:binutils:size:size.c \
      strings:binutils:strings:strings.c cxxfilt:binutils:cxxfilt:cxxfilt.c \
      elfedit:binutils:elfedit:elfedit.c ld:ld:ld-new:ldmain.c as_x86_64:gas:as-new:as.c \
      as_aarch64:as-aarch64/gas:as-new:as.c; do
    id=${x%%:*} x=${x#*:}
    d=${x%%:*} x=${x#*:}
    case $d in
      as-aarch64/*) d=$B/binutils-${d%%/*}/${d#*/} ;;
      *) d=$bu/$d ;;
    esac
    objs=
    for a in $(cd "$d" && make -n -W "${x#*:}" V=1 "${x%%:*}" | grep -- '--mode=link' | tail -1); do
      case $a in
        *lto-plugin.o) ;;  # (once, below)
        *.o) objs="$objs $d/$a" ;;
      esac
    done
    [ -n "$objs" ] || { echo "gcc.sh: no objects for binutils' ${x%%:*}" >&2; exit 1; }
    "$SEED/bin/ld.lld" -r -o "$w/$id.o" $objs
    "$SEED/bin/llvm-objcopy" --redefine-sym main=${id}_main "$w/$id.o"
    "$SEED/bin/llvm-objcopy" --keep-global-symbol=${id}_main "$w/$id.o"
  done
  mkdir -p "$1/bin" "$1/lib/bfd-plugins"
  $CC $CFLAGS $LDFLAGS -o "$1/bin/cosmo-binutils" "$ROOT/patches/binutils/multicall.c" "$w"/*.o \
    "$bu/lto-plugin.o" "$bu/bfd/.libs/libbfd.a" "$bu/opcodes/.libs/libopcodes.a" \
    "$bu/libctf/.libs/libctf.a" "$bu/libsframe/.libs/libsframe.a" "$bu/libiberty/libiberty.a" \
    "$bu/zlib/libz.a"
  for bt in x86_64-linux-cosmo aarch64-linux-cosmo; do  # (not t: build()'s target)
    mkdir -p "$1/$bt/bin"
    for n in addr2line ar ranlib nm objcopy strip objdump readelf size strings c++filt elfedit ld \
        ld.bfd as; do
      ln -sf cosmo-binutils "$1/bin/$bt-$n"
    done
    for n in ar as ld ld.bfd nm objcopy objdump ranlib readelf strip; do
      ln -sf "../../bin/$bt-$n" "$1/$bt/bin/$n"
    done
  done
  # placeholder for bfd's plugin search (ar, nm), which finds the program through its links
  echo "built into ld, ar and nm" >"$1/lib/bfd-plugins/liblto_plugin.so"
}

# build_gcc_mc <prefix> <target>: GCC's compilers proper, cc1, cc1plus, lto1 and lto-dump, as one
# program, libexec/gcc/<target>/<version>/cc1, with the other names (lto-dump's bin/<target>-lto-dump)
# as links to it: about 67 MiB for what were four of 55 to 63, each with all of the backend.
# GCC's make links none of them (GCC_FRONTEND_LINKER, patches/gcc 0009, a stub): this is the only
# link of the backend. The program goes in GCC's build directory too, where the self-tests run it
# and libgcc's configure uses it. As build_binutils_mc makes binutils one program: each front
# end's own objects (GCC's own lists of them, which a makefile that includes GCC's prints) are
# linked with ld -r into one object, and the shared code (BACKEND,
# the libraries, the objects that every front end links) comes once. The shared code takes ten
# names from a front end, which patches/gcc/multicall.c binds to the chosen one's (by the name
# that the program runs as); every other front-end name is made local. GCC's main, in main.o,
# is renamed gcc_toplev_main, which multicall.c's main calls. The job fails if the ten names
# change (a new GCC): multicall.c lists them.
build_gcc_mc() {
  local mc_p mc_t g w fe shared shared_objs pids p sizes o ren keep n type size sec m x l d
  mc_p=$1 mc_t=$2  # (set -- below)
  g=$B/gcc-$2/gcc
  w=$B/gcc-$2-mc
  rm -rf "$w"
  mkdir -p "$w"
  printf '%s\n' 'include Makefile' 'mc-lists:' \
    '	@echo "cc1 $(C_OBJS) cc1-checksum.o"' \
    '	@echo "cc1plus $(CXX_OBJS) cc1plus-checksum.o"' \
    '	@echo "lto1 $(LTO_OBJS)"' \
    '	@echo "lto_dump $(LTO_DUMP_OBJS)"' \
    '	@echo "shared $(BACKEND) $(CODYLIB) $(BACKENDLIBS) $(LIBS)"' \
    '	@echo "link $(LINKER) $(ALL_LINKERFLAGS) $(LDFLAGS)"' >"$w/lists.mk"  # (LLINKER: the stub)
  (cd "$g" && make -s -f "$w/lists.mk" mc-lists) >"$w/lists"
  mc_list() { sed -n "s/^$1 //p" "$w/lists" | tr ' ' '\n' | sed '/^$/d'; }
  for fe in cc1 cc1plus lto1 lto_dump; do
    mc_list $fe | LC_ALL=C sort -u >"$w/$fe.list"
  done
  LC_ALL=C comm -12 "$w/cc1.list" "$w/cc1plus.list" | LC_ALL=C comm -12 - "$w/lto1.list" |
    LC_ALL=C comm -12 - "$w/lto_dump.list" >"$w/common"
  shared="$(mc_list shared | grep -vx main.o | tr '\n' ' ') $(tr '\n' ' ' <"$w/common")"
  shared_objs=$(printf '%s\n' $shared | grep -E '[.][oa]$')

  # the names that the shared code takes from elsewhere
  (cd "$g" && "$SEED/bin/llvm-nm" -u --no-sort $shared_objs) |
    awk 'NF >= 2 && ($(NF-1) == "U" || $(NF-1) == "w" || $(NF-1) == "v") { print $NF }' |
    LC_ALL=C sort -u >"$w/undef"
  (cd "$g" && "$SEED/bin/llvm-nm" -g --defined-only --no-sort $shared_objs) |
    awk 'NF == 3 { print $3 }' | LC_ALL=C sort -u >"$w/def"
  LC_ALL=C comm -23 "$w/undef" "$w/def" >"$w/wanted"
  # multicall.c's (MC_DATA, MC_FUNCS)
  printf '%s\n' lang_hooks gt_ggc_rtab gt_ggc_deletable_rtab gt_pch_scalar_rtab \
    _Z7convertP9tree_nodeS0_ _Z15gt_clear_cachesv _Z24gt_ggc_mx_lang_tree_nodePv \
    _Z24gt_pch_nx_lang_tree_nodePv _Z27gt_ggc_mx_language_functionPv \
    _Z27gt_pch_nx_language_functionPv | LC_ALL=C sort >"$w/expected"

  # each front end's LTO, all at once (lto1's and lto-dump's have few modules)
  pids=
  for fe in cc1 cc1plus lto1 lto_dump; do
    (cd "$g" && "$SEED/bin/ld.lld" -r -o "$w/$fe.o" $(LC_ALL=C comm -23 "$w/$fe.list" "$w/common")) &
    pids="$pids $!"
  done
  for p in $pids; do
    wait "$p"
  done
  sizes=
  for fe in cc1 cc1plus lto1 lto_dump; do
    o=$w/$fe.o
    [ -s "$o" ] || { echo "gcc.sh: no $o" >&2; exit 1; }
    "$SEED/bin/llvm-nm" -g --defined-only -S "$o" | awk 'NF == 4 { print $4, $3, $2 }' |
      LC_ALL=C sort -k1,1 >"$w/$fe.syms"
    LC_ALL=C join "$w/$fe.syms" "$w/wanted" >"$w/$fe.iface"
    if ! cut -d' ' -f1 "$w/$fe.iface" | cmp -s - "$w/expected"; then
      echo "gcc.sh: $fe's names for the shared code are not multicall.c's:" >&2
      cut -d' ' -f1 "$w/$fe.iface" | diff "$w/expected" - >&2 || :
      exit 1
    fi
    "$SEED/bin/llvm-readelf" -SW "$o" |
      sed -n 's/^ *\[ *\([0-9][0-9]*\)\] *\([^ ]*\).*/\1 \2/p' >"$w/$fe.secs"
    "$SEED/bin/llvm-readelf" -sW "$o" | awk 'NF >= 8 { print $8, $7, $2 }' >"$w/$fe.where"
    ren= keep=
    while read -r n type size; do
      keep="$keep --keep-global-symbol=${fe}_$n"
      case $type in
        T|t) ren="$ren --redefine-sym $n=${fe}_$n" ;;
        *)
          # data: the definition weak, under the name too (multicall.c's copy is the strong one)
          set -- $(awk -v n="$n" '$1 == n && $2 ~ /^[0-9]+$/ { print $2, $3 }' "$w/$fe.where")
          sec=$(awk -v i="$1" '$1 == i { print $2 }' "$w/$fe.secs")
          [ "$(awk -v s="$sec" '$2 == s' "$w/$fe.secs" | wc -l)" -eq 1 ] || {
            echo "gcc.sh: $fe's $n is in $sec, which is no one section" >&2
            exit 1
          }
          ren="$ren --weaken-symbol=$n --add-symbol=${fe}_$n=$sec:0x$2,global,object"
          keep="$keep --keep-global-symbol=$n"
          sizes="$sizes -DMC_SIZE_${fe}_$n=$((0x$size))"
          ;;
      esac
    done <"$w/$fe.iface"
    "$SEED/bin/llvm-objcopy" $ren "$o"
    "$SEED/bin/llvm-objcopy" $keep "$o"
  done
  for n in lang_hooks gt_ggc_rtab gt_ggc_deletable_rtab gt_pch_scalar_rtab; do
    m=0
    for fe in cc1 cc1plus lto1 lto_dump; do
      x=$(awk -v n="$n" '$1 == n { print $3 }' "$w/$fe.iface")
      [ $((0x$x)) -le "$m" ] || m=$((0x$x))
    done
    sizes="$sizes -DMC_SIZE_$n=$m"
  done
  "$SEED/bin/ld.lld" -r -o "$w/main.o" "$g/main.o"
  "$SEED/bin/llvm-objcopy" --redefine-sym main=gcc_toplev_main "$w/main.o"
  $CC $CFLAGS $sizes -c -o "$w/multicall.o" "$ROOT/patches/gcc/multicall.c"
  (cd "$g" && $(sed -n 's/^link //p' "$w/lists") -o "$w/cc1" "$w/multicall.o" "$w/main.o" \
    "$w/cc1.o" "$w/cc1plus.o" "$w/lto1.o" "$w/lto_dump.o" $shared)
  [ "$(head -c2 "$w/cc1")" != '#!' ] || { echo "gcc.sh: the multicall link wrote a stub" >&2; exit 1; }

  l=libexec/gcc/$mc_t/$(cat "$SRC/gcc/gcc/BASE-VER")
  for d in "$g" "$mc_p/$l"; do
    rm -f "$d/cc1" "$d/cc1plus" "$d/lto1"
    cp "$w/cc1" "$d/cc1"
    ln -s cc1 "$d/cc1plus"
    ln -s cc1 "$d/lto1"
  done
  rm -f "$g/lto-dump" "$mc_p/bin/$mc_t-lto-dump"
  ln -s cc1 "$g/lto-dump"
  ln -s "../$l/cc1" "$mc_p/bin/$mc_t-lto-dump"
  (cd "$g" && make selftest-c selftest-c++ selftest-lto)  # (0009 left them to this)
}

build() {
  local gcc_c gcc_cxx gcc_ld bu_pgo p t tc x profile_cc
  # -O2, after the tool flags' -Os, as for LLVM: a compiler's speed matters more than its size.
  # (GCC's configure would use -O2 itself, but takes CFLAGS and CXXFLAGS in its place)
  gcc_c=$CFLAGS gcc_cxx=$CXXFLAGS gcc_ld=$LDFLAGS
  if [ -n "${GCC_PGO_GENERATE:-}" ]; then
    bu_pgo=$GCC_PGO
  else
    "$SEED/bin/llvm-profdata" merge --num-threads=1 -o "$B/binutils.profdata" \
      "$O/x86_64/pgo/gcc/gcc.profdata" "$O/aarch64/pgo/gcc/gcc.profdata"
    bu_pgo="-fprofile-use=$B/binutils.profdata ${GCC_PGO#* }"  # (and GCC_PGO's -Wno-*)
  fi
  export CFLAGS="$gcc_c -O2 $bu_pgo" CXXFLAGS="$gcc_cxx -O2 $bu_pgo" LDFLAGS="$gcc_ld $bu_pgo"
  src gcc gmp mpfr mpc binutils
  for p in gmp mpfr mpc; do
    ln -sfn ../$p "$SRC/gcc/$p"
  done

  t=${T#gcc-}-linux-cosmo
  build_binutils_mc "$P"
  export CFLAGS="$gcc_c -O2 $GCC_PGO" CXXFLAGS="$gcc_cxx -O2 $GCC_PGO" LDFLAGS="$gcc_ld $GCC_PGO"
  # the front ends: one program (build_gcc_mc), so GCC's make only writes stubs for them
  # (patches/gcc 0009), which fail if run (a stub's file is new, as make may write it again).
  # The variable is the environment's, for every make below: the top-level make passes on no
  # command-line variable, and makes all of gcc again before libgcc (build_libgcov). The
  # instrumented compiler, which only trains, stays separate programs.
  if [ -z "${GCC_PGO_GENERATE:-}" ]; then
    cat >"$B/gcc-frontend-stub.sh" <<'STUB'
#!/bin/sh
# GCC's link of a front end (GCC_FRONTEND_LINKER): only its file, as tools/gcc.sh links them
while [ $# -gt 0 ]; do
  [ "$1" != -o ] || o=$2
  shift
done
rm -f "$o"
printf '#!/bin/sh\necho "%s: not linked (tools/gcc.sh, build_gcc_mc)" >&2\nexit 1\n' "${o##*/}" >"$o"
chmod +x "$o"
STUB
    export GCC_FRONTEND_LINKER="sh $B/gcc-frontend-stub.sh"
  fi
  build_gcc "$P" "$t"
  [ -x "$P/bin/$t-gcc" ] || { echo "gcc.sh: no $t-gcc in $P/bin" >&2; exit 1; }
  [ -n "${GCC_PGO_GENERATE:-}" ] || build_gcc_mc "$P" "$t"
  # libgcov: GCC's own, no PGO, and through upstream's driver, which knows no -mno-ftrace (and
  # adds no patchable entries at -Os), and GCC's ld, no --icf
  export CFLAGS="$(echo "$gcc_c" | sed 's/ -mno-ftrace//')" CXXFLAGS="$gcc_cxx" \
    LDFLAGS="$(echo "$gcc_ld" | sed 's/ -Wl,--icf=safe//')"

  # GCC's profiling runtime (-fprofile-generate), compiled by this GCC with this pipeline's libc
  # headers, through upstream's driver (cosmocross: tlscc, then fixupobj), as cosmocc compiles
  tc=$D/libgcov-toolchain
  rm -rf "$tc"
  mkdir -p "$tc/bin"
  ln -s "$P/lib" "$P/libexec" "$P/$t" "$LIBC/include" "$tc/"
  ln -s "$P/bin/$t-"* "$tc/bin/"
  for x in cosmocross tlscc fixupobj; do
    cp "$LIBC/bin/$x" "$tc/bin/"
  done
  profile_cc=$tc/bin/${t%-linux-cosmo}-unknown-cosmo-cc
  ln -s cosmocross "$profile_cc"
  mkdir -p "$P/$t/lib"  # (binutils' make install made it)
  build_libgcov "$P" "$t" "$profile_cc"
}

case $0 in
  *gcc-*.sh) ;;
  *) echo "run this as tools/gcc-<target>.sh" >&2; exit 1 ;;
esac

tool
