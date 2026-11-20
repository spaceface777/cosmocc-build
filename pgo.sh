#!/bin/sh
# pgo.sh <command>: train the PGO profile of this architecture's LLVM, and build LLVM with it
# (NOTES.md, "LLVM's PGO profile"). The PGO pipeline (ci.sh, PIPELINE=pgo) runs each command in
# its own job, the workloads in parallel; `pgo.sh train` runs them all here, one after another.
#
#   pgo.sh instr                the instrumented LLVM: $O/$ARCH/tools/llvm-instr (tools/llvm.sh
#                               with LLVM_PGO_GENERATE)
#   pgo.sh tools <part> <tool>...  workload 1: the instrumented LLVM builds those tool jobs from
#                               scratch, as their compiler, linker and binutils (PGO_LLVM)
#   pgo.sh suite <part>...      workload 2: those parts of the quercus training suite (its
#                               train.sh), with the instrumented LLVM in the seed toolchain
#   pgo.sh merge                every part into $O/$ARCH/pgo/llvm-profile-$ARCH.profdata.xz
#   pgo.sh llvm                 LLVM optimized with it: $O/$ARCH/tools/llvm-pgo (tools/llvm.sh with
#                               LLVM_PGO_USE)
#   pgo.sh list tools|parts     the tool jobs of workload 1, or the suite parts of workload 2
#   pgo.sh train                all of the above (workload 1: every tool job but llvm and
#                               picolibc, as the part "tools"; workload 2: every suite part)
#
# Each workload's counts become one part, $O/$ARCH/pgo/parts/<part>.profdata, with the suite's
# weights applied; merge sums the parts. The suite is $PGO_SUITE, a checkout with its sources
# fetched (fetch.sh), or else the pinned commit below, cloned and fetched into $B.
set -eu
ROOT=$(cd "$(dirname "$0")" && pwd)
. "$ROOT/lib.sh"
USES="seed-$ARCH"

# The training suite: the workload that weights the profile, so part of what the profile means
SUITE_URL=https://gitlab.tue.nl/20223853/quercus-train-suite.git
SUITE_COMMIT=abbbccdeadddebbeecbf6b26b9dd0a8975bc9c8a
SUITE_PARTS="sim simlto world simnolto pico picolto pgo"
# The tool jobs of workload 1: all but llvm (too slow instrumented, and the suite covers clang's
# C++) and picolibc (it needs the llvm job's output)
PGO_TOOLS="cmake git python coreutils bsdtar ccache findutils bash diffutils grep sed patch gzip
  gawk file xz make ninja dash"

# The instrumented LLVM writes its counts here. The directory is in the binary (and so in its
# key), so that only LLVM's processes write there, not, say, Python's instrumented interpreter
# during its own PGO build. Nothing else may run in it while a workload does.
COUNTS=/tmp/llvm-pgo-counts
INSTR=$O/$ARCH/tools/llvm-instr
PARTS=$O/$ARCH/pgo/parts
PROFILE=$O/$ARCH/pgo/llvm-profile-$ARCH.profdata

# profdata <llvm-profdata argument>...: the seed release's llvm-profdata, as it is: not
# instrumented, and single-threaded (its libc predates patches 0039 and 0040, whose races crash
# LLVM's thread pools now and then)
profdata() {
  src "seed-$ARCH"
  "$SRC/seed-$ARCH/bin/ape-$ARCH.elf" "$SRC/seed-$ARCH/bin/llvm" llvm-profdata "$@"
}

# counts_clear: start a workload with no counts
counts_clear() {
  mkdir -p "$COUNTS"
  rm -f "$COUNTS"/*.profraw
}

# part <name> <phases dir>: merge each <phases dir>/<phase>/'s runs at its weight into the part
# <name>; print what went in
part() {
  set -- "$1" "$2" "$PARTS/$1.profdata"
  mkdir -p "$PARTS"
  log "part $1"
  printf '%-16s %5s %6s\n' phase runs weight
  args=
  for d in "$2"/*/; do
    d=${d%/}
    w=$(cat "$d/weight")
    n=0
    for f in "$d"/*.profraw; do
      args="$args -weighted-input=$w,$f"
      n=$((n + 1))
    done
    printf '%-16s %5s %6s\n' "${d##*/}" "$n" "$w"
  done
  [ -n "$args" ] || { echo "pgo.sh: part $1 has no counts" >&2; exit 1; }
  profdata merge --num-threads=1 -o "$3" $args
  rm -rf "$2"
  ls -l "$3"
}

instr() {
  LLVM_PGO_GENERATE=$COUNTS sh "$ROOT/tools/llvm.sh"
}

tools() {
  name=$1
  shift
  [ -x "$INSTR/bin/llvm" ] || { echo "pgo.sh: no instrumented LLVM in $INSTR" >&2; exit 1; }
  raw=$O/$ARCH/pgo/raw/$name
  rm -rf "$raw"
  mkdir -p "$raw/tools"
  echo 1 >"$raw/tools/weight"
  for t; do
    counts_clear
    # every tool is built from scratch: its output's key covers the instrumented LLVM, but not
    # this training
    rm -f "$O/$ARCH/tools/$t/.key"
    PGO_LLVM=$INSTR/bin/llvm sh "$ROOT/tools/$t.sh"
    for f in "$COUNTS"/*.profraw; do
      [ -f "$f" ] || { echo "pgo.sh: building $t wrote no counts to $COUNTS" >&2; exit 1; }
      mv "$f" "$raw/tools/$t-${f##*/}"
    done
  done
  part "$name" "$raw"
}

suite() {
  [ -x "$INSTR/bin/llvm" ] || { echo "pgo.sh: no instrumented LLVM in $INSTR" >&2; exit 1; }
  tc=$B/pgo-toolchain
  mkdir -p "$B"  # a fresh job's: no tool job made it
  PGO_LLVM=$INSTR/bin/llvm seed_toolchain "$tc"
  s=${PGO_SUITE:-}
  if [ -z "$s" ]; then
    # with the toolchain's git, which has HTTPS (the CI image has no git)
    s=$B/quercus-train-suite
    rm -rf "$s"
    "$tc/bin/git" init -q "$s"
    # by its commit, or else every branch (a server may refuse a commit that no ref names)
    "$tc/bin/git" -C "$s" fetch -q --depth 1 "$SUITE_URL" "$SUITE_COMMIT" ||
      "$tc/bin/git" -C "$s" fetch -q "$SUITE_URL" '+refs/heads/*:refs/remotes/origin/*'
    "$tc/bin/git" -C "$s" -c advice.detachedHead=false checkout -q "$SUITE_COMMIT"
    [ "$("$tc/bin/git" -C "$s" rev-parse HEAD)" = "$SUITE_COMMIT" ]
    PATH="$tc/bin:$PATH" sh "$s/fetch.sh"
  fi
  # this script's list of parts is the suite's: each CI job runs one
  if [ "$(sh "$s/train.sh" --parts)" != "$SUITE_PARTS" ]; then
    echo "pgo.sh: the suite's parts are '$(sh "$s/train.sh" --parts)', not '$SUITE_PARTS'" >&2
    exit 1
  fi
  for p; do
    counts_clear
    raw=$O/$ARCH/pgo/raw/$p
    rm -rf "$raw"
    PGO_TOOLCHAIN=$tc PGO_PROFILES=$COUNTS PGO_OUT=$raw WORK=$B/quercus sh "$s/train.sh" "$p"
    part "$p" "$raw"
  done
}

merge() {
  log "merge: $(ls "$PARTS")"
  profdata merge --num-threads=1 -o "$PROFILE" "$PARTS"/*.profdata
  profdata show "$PROFILE" | head -20
  xz -T0 -9 -kf "$PROFILE"
  log "$PROFILE.xz: $(sha256sum "$PROFILE.xz" | cut -d' ' -f1)"
}

# llvm: LLVM with the profile. IR PGO's own diagnostics come as -Wbackend-plugin warnings: a
# function whose code changed since the training (hash mismatch) loses its counts. There should be
# none, as the profile was trained on these sources.
llvm() {
  [ -f "$PROFILE" ] || xz -dk "$PROFILE.xz"
  mkdir -p "$B"
  rm -f "$B/llvm-pgo.rc"
  { LLVM_PGO_USE=$PROFILE sh "$ROOT/tools/llvm.sh"; echo $? >"$B/llvm-pgo.rc"; } 2>&1 |
    tee "$B/llvm-pgo.log"
  [ "$(cat "$B/llvm-pgo.rc")" = 0 ]
  log "IR PGO warnings in the build: $(grep -c 'hash mismatch' "$B/llvm-pgo.log") hash mismatches," \
    "$(grep -c 'Wbackend-plugin' "$B/llvm-pgo.log") in all"
}

train() {
  sh "$ROOT/libc.sh"
  instr
  tools tools $PGO_TOOLS
  suite $SUITE_PARTS
  merge
  llvm
}

usage() {
  echo "usage: $0 instr | tools <part> <tool>... | suite <part>... | merge | llvm | list tools|parts |" \
    "train" >&2
  exit 2
}

cmd=${1:-}
[ $# -eq 0 ] || shift
case $cmd in
  instr|merge|llvm|train) "$cmd" ;;
  list)
    case ${1:-} in
      tools) echo $PGO_TOOLS ;;
      parts) echo $SUITE_PARTS ;;
      *) usage ;;
    esac ;;
  tools) [ $# -ge 2 ] || usage; tools "$@" ;;
  suite) [ $# -ge 1 ] || usage; suite "$@" ;;
  *) usage ;;
esac
