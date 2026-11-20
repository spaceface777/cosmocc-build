#!/bin/sh
# pgo-train.sh [workload...]: train the PGO profile of this architecture's LLVM (tools/llvm.sh),
# outside CI, in its own output tree ($O/pgo-train). Run it where CI runs the llvm job: in the CI
# image (.gitlab-ci.yml) on a machine of that architecture.
#
# It builds the libc and an LLVM instrumented to write its counts into $O/pgo-train/profiles
# (LLVM_PGO_GENERATE), then rebuilds every other tool with that LLVM as the tool jobs' compiler,
# linker and binutils (PGO_LLVM), then runs each workload script with the same toolchain first on
# PATH and in $PGO_TOOLCHAIN. The counts are merged into llvm-profile-$ARCH.profdata.xz, to upload
# and pin in sources.txt as llvm-profile-$ARCH, with which tools/llvm.sh then builds.
set -eu
ROOT=$(cd "$(dirname "$0")" && pwd)
export O=${O:-$ROOT/o}/pgo-train
mkdir -p "$O"
ln -sfn ../dl "$O/dl"  # the same pinned downloads
. "$ROOT/lib.sh"

PROF=$O/profiles
mkdir -p "$PROF"
"$ROOT/libc.sh"
LLVM_PGO_GENERATE=$PROF "$ROOT/tools/llvm.sh"
# only the training's counts: LLVM's build ran its instrumented tablegen programs, and an earlier
# training left its own
rm -f "$PROF"/*.profraw

# workload 1: the toolchain builds its own tools, from scratch each time
export PGO_LLVM=$O/$ARCH/tools/llvm/bin/llvm
for t in "$ROOT"/tools/*.sh; do
  case ${t##*/} in
    llvm.sh|picolibc.sh) continue ;;
  esac
  rm -f "$O/$ARCH/tools/$(basename "$t" .sh)/.key"
  "$t"
done

# then the caller's workloads, with the instrumented toolchain (as the last tool job set it up)
export PGO_TOOLCHAIN=$SEED
for w; do
  PATH=$PGO_TOOLCHAIN/bin:$PATH "$w"
done

out=$O/llvm-profile-$ARCH.profdata
# llvm-profdata is the instrumented LLVM too: its own counts go elsewhere, not into the pool file
# that it reads
LLVM_PROFILE_FILE=$B/profdata-merge.profraw \
  "$PGO_TOOLCHAIN/bin/llvm-profdata" merge -o "$out" "$PROF"/*.profraw
xz -T0 -9 -f "$out"
log "$out.xz: upload it, then pin it in sources.txt as"
echo "llvm-profile-$ARCH <url> $(sha256sum "$out.xz" | cut -d' ' -f1)"
