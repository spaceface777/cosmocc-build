#!/bin/sh
# Train LLVM on this architecture. CI runs workloads in parallel when it needs
# a new profile. pgo.sh train runs them in order and builds LLVM with the result.
#
#   pgo.sh instr                the instrumented LLVM: $O/$ARCH/tools/llvm-instr (tools/llvm.sh
#                               with LLVM_PGO_GENERATE)
#   pgo.sh tools <part>...      workload 1: those parts (TOOL_PARTS, deps, and LLVM's two): the
#                               instrumented LLVM builds their tool jobs from scratch, as their
#                               compiler, linker and binutils (COMPILER), linking the deps job's
#                               output ($O/$ARCH/tools/deps), which the part deps (the tool deps)
#                               builds itself, for its counts
#   pgo.sh suite <part>...      workload 2: those parts of the quercus training suite (its
#                               train.sh), with the instrumented LLVM in the seed toolchain
#   pgo.sh profile              every part merged into the profile, the output
#                               $O/$ARCH/pgo/profile (llvm.profdata)
#   pgo.sh list tools|parts|jobs  the parts of workload 1, or of workload 2 (the suite's), or
#                               the tool jobs that workload 1's parts build (but their NEEDS)
#   pgo.sh train                all of the above (every part of both workloads), then
#                               tools/llvm.sh
#
# Each workload's counts become one part, $O/$ARCH/pgo/parts/<part>.profdata.xz, with the suite's
# weights applied; the profile sums the parts. The suite is $PGO_SUITE, a checkout with its
# sources fetched (fetch.sh), or else the pinned commit below, cloned and fetched into $B.
#
# The profile's key: this script (the workload) and the seed release, whose LLVM builds the
# instrumented one (or the bootstrap's, BUILDER=boot), but not lib.sh nor the libc (incidental to
# the training). LLVM's sources and recipe are its weak input (llvm_sources; lib.sh, job): on a
# branch, a profile from older ones does (ci.sh). To train again with nothing else changed, bump
# PROFILE_REV.
set -eu
ROOT=$(cd "$(dirname "$0")" && pwd)
. "$ROOT/lib.sh"
USES="seed-$ARCH"
PROFILE_REV=1

# The training suite: the workload that weights the profile, so part of what the profile means
SUITE_URL=https://gitlab.tue.nl/20223853/quercus-train-suite.git
SUITE_COMMIT=cdaafebfebcedeadfdcb909cdc2f826f13128294
SUITE_PARTS="sim simlto world simnolto pico picolto pgo"
# Workload 1's parts but deps and LLVM's, as <part>:<tool>,...: every tool job but llvm, which is
# too slow instrumented to build whole, grouped so that each part takes about as long as one of
# LLVM's on either architecture (CI runs each part in a job of its own): the interpreter (with
# pkgconf, which it NEEDS), git (the same), the build tools and archivers, and the POSIX userland.
# A part builds a tool's NEEDS first, once in the part, so python's and git's both train pkgconf.
TOOL_PARTS="python:python git:git build:cmake,ninja,make,ccache,bsdtar,xz,gzip
  posix:coreutils,findutils,grep,sed,gawk,diffutils,patch,bash,dash,file"
# Workload 1's parts llvm-front and llvm-back: these targets of the llvm job, with its recipe
# (tools/llvm.sh, LLVM_TRAIN), so that the profile also covers what rebuilding LLVM itself takes:
# LLVM's and clang's C++, their precompiled headers, and with the TableGen programs that they need
# first, ThinLTO links by lld. (About a quarter of the llvm job's compiles.) llvm-front is LLVM's
# IR and analyses and clang's AST (and the TableGen programs); llvm-back is what lld's ELF linker
# needs beyond them: the three targets' code generators, LTO and lld, each library's objects alone
# (LLVM_TRAIN_AFTER). The two take about as long, and together build what the targets build.
LLVM_FRONT="LLVMSupport LLVMCore LLVMAnalysis clangAST"
LLVM_BACK="lldELF"

# The instrumented LLVM writes its counts here. The directory is in the binary (and so in its
# key), so that only LLVM's processes write there, not, say, Python's instrumented interpreter
# during its own PGO build. Nothing else may run in it while a workload does.
COUNTS=/tmp/llvm-pgo-counts
INSTR=$O/$ARCH/tools/llvm-instr
PARTS=$O/$ARCH/pgo/parts
PROFILE=$O/$ARCH/pgo/profile/llvm.profdata

# profdata <llvm-profdata argument>...: the seed release's llvm-profdata, as it is: not
# instrumented, of the LLVM that wrote the counts' format (it built the instrumented one), and
# single-threaded (the seed's libc may predate cosmopolitan changes 0039 and 0040, whose races crash LLVM's
# thread pools now and then)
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
  local args d w n f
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
  xz -T0 -f "$3"  # a CI artifact until the profile job: 5-10 times smaller
  ls -l "$3.xz"
}

instr() {
  LLVM_PGO_GENERATE=$COUNTS sh "$ROOT/tools/llvm.sh"
}

# part_tools <part>: the tool jobs that workload 1's part <part> builds: deps's and LLVM's parts
# are one each, of their own name
part_tools() {
  local g
  case $1 in
    deps|llvm-front|llvm-back) echo "$1"; return ;;
  esac
  for g in $TOOL_PARTS; do
    if [ "${g%%:*}" = "$1" ]; then
      echo "${g#*:}" | tr , ' '
    fi
  done
}

tools() {
  local name raw f t n built
  [ -x "$INSTR/bin/llvm" ] || { echo "pgo.sh: no instrumented LLVM in $INSTR" >&2; exit 1; }
  for name; do
    if [ -z "$(part_tools "$name")" ]; then
      echo "pgo.sh: workload 1 has no part '$name' ($(list_tools))" >&2
      exit 1
    fi
  done
  for name; do
    raw=$O/$ARCH/pgo/raw/$name
    rm -rf "$raw"
    mkdir -p "$raw/tools"
    echo 1 >"$raw/tools/weight"
    # the deps job's libraries, which the tool jobs link: the part deps compiles them, once, and
    # the other parts link the deps job's output (CI fetches it), as the tool jobs do
    case $name in
      llvm-* | deps) ;;
      *) [ -f "$O/$ARCH/tools/deps/.key" ] ||
           { echo "pgo.sh: $name links the deps job's output, and $O/$ARCH/tools/deps has none" >&2
             exit 1; } ;;
    esac
    built=
    for t in $(part_tools "$name"); do
      counts_clear
      # the other tools that it NEEDS (python: pkgconf), which this part builds first unless an
      # earlier tool of the part needed them too, as it builds deps for all: their counts count
      # with the tool's
      case $t in
        llvm-*) ;;
        *)
          for n in $(sed -n 's/^NEEDS="\(.*\)".*/\1/p' "$ROOT/tools/$t.sh"); do
            case " deps llvm $built " in *" $n "*) continue ;; esac
            rm -f "$O/$ARCH/tools/$n/.key"
            COMPILER=$INSTR sh "$ROOT/tools/$n.sh"
            built="$built $n"
          done
          ;;
      esac
      # every tool is built from scratch: its output's key covers the instrumented LLVM, but not
      # this training
      case $t in
        llvm-*) rm -f "$O/$ARCH/tools/llvm-train/.key" ;;
        *) rm -f "$O/$ARCH/tools/$t/.key" ;;
      esac
      case $t in
        llvm-front) COMPILER=$INSTR LLVM_TRAIN=$LLVM_FRONT sh "$ROOT/tools/llvm.sh" ;;
        llvm-back)
          COMPILER=$INSTR LLVM_TRAIN=$LLVM_BACK LLVM_TRAIN_AFTER=$LLVM_FRONT \
            sh "$ROOT/tools/llvm.sh"
          ;;
        *) COMPILER=$INSTR sh "$ROOT/tools/$t.sh" ;;
      esac
      for f in "$COUNTS"/*.profraw; do
        [ -f "$f" ] || { echo "pgo.sh: building $t wrote no counts to $COUNTS" >&2; exit 1; }
        mv "$f" "$raw/tools/$t-${f##*/}"
      done
    done
    part "$name" "$raw"
  done
}

# list_tools: workload 1's parts, deps first: the others link its output
list_tools() {
  local g
  echo deps $(for g in $TOOL_PARTS; do echo "${g%%:*}"; done) llvm-front llvm-back
}

suite() {
  local tc s h p raw
  [ -x "$INSTR/bin/llvm" ] || { echo "pgo.sh: no instrumented LLVM in $INSTR" >&2; exit 1; }
  tc=$B/pgo-toolchain
  mkdir -p "$B"  # a fresh job's: no tool job made it
  COMPILER=$INSTR seed_toolchain "$tc"
  s=${PGO_SUITE:-}
  if [ -z "$s" ]; then
    # with the toolchain's git, which has HTTPS (the CI image has no git)
    s=$B/quercus-train-suite
    rm -rf "$s"
    "$tc/bin/git" init -q "$s"
    # SUITE_AUTH, user:token (the CI's GitLab deploy token, a secret), authenticates the fetch:
    # as a header, which neither the URL nor the checkout's config keeps
    h=
    if [ -n "${SUITE_AUTH:-}" ]; then
      h="http.extraHeader=Authorization: Basic $(printf %s "$SUITE_AUTH" | base64 | tr -d '\n')"
    fi
    # by its commit, or else every branch (a server may refuse a commit that no ref names)
    "$tc/bin/git" ${h:+-c "$h"} -C "$s" fetch -q --depth 1 "$SUITE_URL" "$SUITE_COMMIT" ||
      "$tc/bin/git" ${h:+-c "$h"} -C "$s" fetch -q "$SUITE_URL" '+refs/heads/*:refs/remotes/origin/*'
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

# profile: the profile job (lib.sh, job): the parts merged, with their weights
profile() {
  WEAK=$(llvm_sources)
  KEY_NOLIB=1 job "$O/$ARCH/pgo/profile" ${LLVM_BUILDER:+"$LLVM_BUILDER/.key"}
}

build() {
  local f
  log "merge: $(ls "$PARTS")"
  rm -rf "$B/parts"
  mkdir -p "$B/parts"
  for f in "$PARTS"/*.profdata.xz; do
    xz -dc "$f" >"$B/parts/$(basename "$f" .xz)"
  done
  profdata merge --num-threads=1 -o "$PROFILE" "$B/parts"/*.profdata
  profdata show "$PROFILE" | head -20
}

train() {
  sh "$ROOT/libc.sh"
  instr
  tools $(list_tools)
  suite $SUITE_PARTS
  profile
  sh "$ROOT/tools/llvm.sh"
}

usage() {
  echo "usage: $0 instr | tools <part>... | suite <part>... | profile | list tools|parts |" \
    "train" >&2
  exit 2
}

cmd=${1:-}
[ $# -eq 0 ] || shift
case $cmd in
  instr|profile|train) "$cmd" ;;
  list)
    case ${1:-} in
      tools) list_tools ;;
      parts) echo $SUITE_PARTS ;;
      jobs) for t in $(list_tools); do part_tools "$t"; done | grep -v '^llvm-' ;;
      *) usage ;;
    esac ;;
  tools) [ $# -ge 1 ] || usage; tools "$@" ;;
  suite) [ $# -ge 1 ] || usage; suite "$@" ;;
  *) usage ;;
esac
