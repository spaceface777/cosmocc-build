#!/bin/sh
# CI driver for .github/workflows/ci.yml (through .github/run.sh). Each job output is stored
# once, in the build cache: the container package ghcr.io/<owner>/cosmocc-build-cache, as the tag
# <output>.<key> (ctag) of an OCI artifact whose one layer is the output's .tar.xz (or a raw
# tar of already-compressed parts), where <key> is the output's .key (lib.sh). Keys depend
# only on the repository, so the plan job computes
# all of them first. It then lists, for each stage of the workflow, only the jobs whose outputs
# are missing; a stage with none is skipped.
#
# Outputs are named by their path under o/, and their jobs by jobname (arch x86_64 or aarch64,
# jobs for amd64 or arm64):
#   <arch>/tools/gcc-<target>-boot    the bootstrap GCC for <target> (gcc-boot.sh), which
#                                     compiles the libc, in job gccboot-amd64: [<target>]
#   <arch>/libc, <arch>/tools/<tool>  libc.sh and tools/<tool>.sh, in jobs libc-amd64 and
#                                     tool-amd64: [<tool>]. The llvm job's LLVM, built by the seed
#                                     release's, compiles every other tool
#   <arch>/tools/llvm-instr           the instrumented LLVM (pgo.sh instr), in job instr-amd64
#   <arch>/pgo/<part>                 the training's counts: a part of workload 1 (pgo.sh list
#                                     tools), or suite, every suite part's, in jobs train-amd64:
#                                     [<part>]: for the profile job, stored as parts-<the
#                                     profile's key> until prune deletes them (after CACHE_DAYS)
#   <arch>/pgo/profile                their merged profile (pgo.sh profile), in job profile-amd64
#   <arch>/tools/llvm-boot            with FORCE=boot, the bootstrap (tools/llvm.sh), in job
#                                     boot-amd64: it builds llvm-instr, llvm and the GCCs instead
#                                     of the seed
#   <arch>/check/<check>              with FORCE=llvm or selfcheck, llvm built again and compared,
#                                     in job check-amd64: [<check>]: not stored
#   pkg/<flavor>-<amd64|arm64|fat>    package.sh --flavor <flavor> [--native]: each flavor (full,
#                                     both compilers; gcc; clang) natively on each runner, and fat,
#                                     in jobs package-<flavor>-<variant>
#   early-<producer>-<variant>       producer-local compressed tar records and their manifests
#   part-<class>[-<variant>]          compressed shared tar records and their manifests
#   release                           the tag of the release that has these packages' files
# The training jobs run only when the profile's key isn't stored, and only for the parts that
# aren't stored: a pipeline that failed in the training trains only what it lacked.
#
# The keys of llvm, of its profile and of GCC's are <hard>-<weak> (lib.sh, job): the libc is
# llvm's weak input, LLVM's sources the profile's, and the driver and binutils GCC's profile's
# (pgo-gcc.sh). Where one isn't stored, the plan takes the newest stored one with the same hard
# inputs: on a branch other than the default one always (it lags), on the default branch where a
# maintainer vouched for it (a run of the workflow by hand with the inputs vouch=llvm, profile,
# gcc, or a list of them such as llvm,profile, and vouch_message=<why>: the plan stores the
# tag <output>.<key>.vouch, which later plans follow and the release notes show; delete it to
# undo). no_vouch=1 takes neither: every input counts.
#
# FORCE (a workflow input, a comma-separated list) adds: boot (the bootstrap, which then builds
# LLVM: a new profile and llvm), llvm (build llvm again and compare it with the stored one) and
# selfcheck (build llvm again with itself, and compare). The release waits for the requested
# checks. A check implies NO_VOUCH=1, but NO_VOUCH=1 alone requests no checks.
#
# Each package archive has a BUILD_INFO: the release's name, commit, pipeline, tool versions and
# how its LLVM was built (notes). Its pipeline is the one that built the packages. A release
# whose contents, without BUILD_INFO, equal the latest release's publishes nothing.
#
#   ci.sh plan              write each stage's jobs and the plan's variables, o/plan.out
#   ci.sh build <output>    build a libc, a tool, llvm-instr or the profile, and store it
#   ci.sh train <output>    run one workload of the training (<arch>/pgo/<part>)
#   ci.sh check <output>    build llvm again and compare it with the stored one (<arch>/check/*)
#   ci.sh package <output>  prepare and test a package, then split its tar records
#   ci.sh early <output>    prepare and compress one independent producer group
#   ci.sh compress <group>  match early blocks and compress residual records per exact subset
#   ci.sh release           assemble the archives, smoke-test the fat package and, with PUBLISH,
#                           publish all packages unless the latest release has identical files.
#   ci.sh mirror            upload the pinned sources that the release $MIRROR lacks (mirror;
#                           release does it before it publishes)
#   ci.sh prune             delete old releases and stale build-cache tags
ROOT=$(cd "$(dirname "$0")" && pwd)
. "$ROOT/lib.sh"
. "$ROOT/tools/host-cache.inc"

# Each runner takes 4 jobs at a time, in this order (LPT-scheduled), once its libc job is done.
# A tool comes after the tools it NEEDS, as keys computes their keys in this order (llvm's first).
TOOLS="pkgconf deps llvm gcc-x86_64 gcc-aarch64 cmake git python coreutils bsdtar ccache findutils
  bash diffutils grep sed patch gzip gawk file xz make ninja dash"
# the packages, <flavor>-<variant>: full (GCC and clang), gcc and clang, each native (amd64, arm64)
# and fat. All or none of them (plan), and the release has every one
PACKAGES="full-amd64 full-arm64 full-fat gcc-amd64 gcc-arm64 gcc-fat clang-amd64 clang-arm64
  clang-fat"
EARLY="early-libc-amd64 early-libc-arm64 early-deps-amd64 early-deps-arm64"
for a in amd64 arm64 fat; do
  for k in gcc llvm userspace; do
    EARLY="$EARLY early-$k-$a"
  done
done
PARTS="part-base"
for a in amd64 arm64 fat; do
  for k in metadata userspace gcc llvm; do
    PARTS="$PARTS part-$k-$a"
  done
done

# pkg_archive <flavor>-<variant>: its archive, as package.sh names it: cosmocc[-<flavor>][-<arch>]
# .tar.xz, the full flavor without a name of its own, the fat variant without an architecture
pkg_archive() {
  local pa_f
  pa_f=-${1%-*}
  [ "$pa_f" != -full ] || pa_f=
  case ${1##*-} in
    fat) echo "cosmocc$pa_f.tar.xz" ;;
    *) echo "cosmocc$pa_f-${1##*-}.tar.xz" ;;
  esac
}
KEEP_RELEASES=999999  # prune deletes older releases and their packages, except the seed release - TODO REMOVE absolutely no need to purge old releases published on github
CACHE_DAYS=7     # prune keeps unused build-cache entries this long (branches, reverts)

# The plan's variables, which every job gets (plan, run.sh), are for this script alone: keep
# them out of the builds' environment. make exports a variable from its environment, so a
# Makefile that defines the same name exports its own value: cosmopolitan's CHECKS, every check
# target (220 KB), is over Linux's 128 KiB limit for one string, and every command make runs then
# fails with E2BIG. lib.sh reads BUILDER, so it stays exported when set.
c=${CHECKS-} r=${RESOLVED-}
unset CHECKS RESOLVED
CHECKS=$c RESOLVED=$r
if [ -z "${BUILDER:-}" ]; then
  unset BUILDER
fi

# GitHub: the API, this repository, and the run (GitHub Actions' environment; DEFAULT_BRANCH,
# COMMIT_TITLE and RELEASE_VERSION come from the workflow and the plan)
GH=${GITHUB_API_URL:-https://api.github.com}
SERVER=${GITHUB_SERVER_URL:-https://github.com}
REPO=${GITHUB_REPOSITORY:-}
OWNER=${GITHUB_REPOSITORY_OWNER:-${REPO%%/*}}
BRANCH=${GITHUB_REF_NAME:-}
DEFAULT_BRANCH=${DEFAULT_BRANCH:-main}
CACHE_PKG=cosmocc-build-cache  # use a new name if the stored format changes
REG=https://ghcr.io
IMG=$(echo "$OWNER/$CACHE_PKG" | tr '[:upper:]' '[:lower:]')

# api [curl option...] <url>: a GitHub API request with this job's token. Every curl here retries
# on any error (.github/.curlrc); a request that may well be a 404 says --no-retry-all-errors.
api() {
  curl -fsS --retry 3 -H "Authorization: Bearer $GITHUB_TOKEN" \
    -H "Accept: application/vnd.github+json" -H "X-GitHub-Api-Version: 2022-11-28" "$@"
}

# --- the build cache: tags of ghcr.io/$IMG --------------------------------------------------------

# ctag <name> <key> [<suffix>]: the tag of <name> (an output with - for /) stored by <key>. A tag
# has at most 128 characters, so each 64-hex-digit hash in the key keeps its first 40 (160 bits);
# the manifest has the whole key (cache.key)
ctag() {
  echo "$1.$(echo "$2" | sed -E 's/([0-9a-f]{40})[0-9a-f]{24}/\1/g')${3:+.$3}"
}

reg_token() {  # a registry token for this job: pull, and push where the job may write packages
  curl -fsS --retry 3 -u "${GITHUB_ACTOR:-ci}:$GITHUB_TOKEN" \
    "$REG/token?service=ghcr.io&scope=repository:$IMG:pull,push" | jq -r .token
}

has() {  # has <tag>: is it stored?
  local has_c
  has_c=$(curl -sS --retry 3 -o /dev/null -w '%{http_code}' -I \
    -H "Authorization: Bearer $(reg_token)" \
    -H "Accept: application/vnd.oci.image.manifest.v1+json" "$REG/v2/$IMG/manifests/$1")
  case $has_c in
    200) return 0 ;;
    404) return 1 ;;
    *) echo "ci.sh: HEAD $1: HTTP $has_c" >&2; exit 1 ;;
  esac
}

blob() {  # blob <token> <file>: upload <file> as a blob, unless it's there; prints its digest
  local blob_d blob_c blob_loc
  blob_d=sha256:$(sha256sum "$2" | cut -d' ' -f1)
  blob_c=$(curl -sS --retry 3 -o /dev/null -w '%{http_code}' -I -H "Authorization: Bearer $1" \
    "$REG/v2/$IMG/blobs/$blob_d")
  if [ "$blob_c" != 200 ]; then
    blob_loc=$(curl -fsS --retry 3 -X POST -H "Authorization: Bearer $1" -D - -o /dev/null \
      "$REG/v2/$IMG/blobs/uploads/" | tr -d '\r' | sed -n 's/^[Ll]ocation: *//p')
    case $blob_loc in /*) blob_loc=$REG$blob_loc ;; esac
    case $blob_loc in
      *\?*) blob_loc="$blob_loc&digest=$blob_d" ;;
      *) blob_loc="$blob_loc?digest=$blob_d" ;;
    esac
    curl -fsS --retry 3 -o /dev/null -X PUT -H "Authorization: Bearer $1" \
      -H "Content-Type: application/octet-stream" -T "$2" "$blob_loc"
  fi
  echo "$blob_d"
}

# put <tag> <file> <key> [manifest-file]: store <file> as <tag>, the artifact of <key>.
# An early compression cache has a second, small layer for its record manifest. The cache is public, so
# each artifact names its source: the repository and the commit that built it (OCI's standard
# annotations, which ghcr links), whose sources.txt and patches/ it was built from.
put() {
  local put_t put_e put_d put_layers
  put_t=$(reg_token)
  printf '{}' >"$O/empty.json"
  put_e=$(blob "$put_t" "$O/empty.json")
  put_d=$(blob "$put_t" "$2")
  put_layers=$(jq -cn --arg d "$put_d" --argjson s "$(wc -c <"$2")" \
    '[{mediaType: "application/octet-stream", digest: $d, size: $s}]')
  if [ "$#" -eq 4 ]; then
    put_d=$(blob "$put_t" "$4")
    put_layers=$(printf '%s' "$put_layers" | jq -c --arg d "$put_d" --argjson s "$(wc -c <"$4")" \
      '. + [{mediaType: "application/octet-stream", digest: $d, size: $s}]')
  fi
  jq -n --arg t "$1" --arg k "$3" --argjson layers "$put_layers" --arg e "$put_e" \
    --arg src "$SERVER/$REPO" --arg rev "${GITHUB_SHA:-}" '{
    schemaVersion: 2, mediaType: "application/vnd.oci.image.manifest.v1+json",
    artifactType: "application/vnd.cosmocc-build.cache.v1",
    config: {mediaType: "application/vnd.oci.empty.v1+json", digest: $e, size: 2},
    layers: $layers,
    annotations: {"cache.tag": $t, "cache.key": $k, "org.opencontainers.image.source": $src,
      "org.opencontainers.image.revision": $rev}}' >"$O/manifest.json"
  curl -fsS --retry 3 -o /dev/null -X PUT -H "Authorization: Bearer $put_t" \
    -H "Content-Type: application/vnd.oci.image.manifest.v1+json" \
    --data-binary @"$O/manifest.json" "$REG/v2/$IMG/manifests/$1"
}

manifest() {  # manifest <token> <tag>: its manifest, into $O/manifest.json
  curl -fsS --retry 3 -H "Authorization: Bearer $1" \
    -H "Accept: application/vnd.oci.image.manifest.v1+json" -o "$O/manifest.json" \
    "$REG/v2/$IMG/manifests/$2"
}

get() {  # get <tag> <file> [layer-index]: fetch a layer of the stored tag (default: payload)
  local get_t get_d
  get_t=$(reg_token)
  manifest "$get_t" "$1"
  get_d=$(jq -er --argjson i "${3:-0}" '.layers[$i].digest' "$O/manifest.json")
  # the registry redirects to its storage, where curl doesn't send the token
  curl -fsS --retry 5 --retry-all-errors --retry-delay 5 -L -H "Authorization: Bearer $get_t" \
    -o "$2" "$REG/v2/$IMG/blobs/$get_d"
  [ "sha256:$(sha256sum "$2" | cut -d' ' -f1)" = "$get_d" ] ||
    { echo "ci.sh: $1: the download isn't its blob $get_d" >&2; exit 1; }
}

text() {  # text <tag>: the stored small file <tag>, or nothing if it isn't stored
  if has "$1"; then
    get "$1" "$O/text"
    cat "$O/text"
  fi
}

keyof() {  # keyof <tag>: the whole key that <tag> was stored by (its manifest's cache.key)
  manifest "$(reg_token)" "$1"
  jq -r '.annotations["cache.key"]' "$O/manifest.json"
}

# versions: every stored tag, newest first, as "<version id> <created at> <tag>" lines (none
# before the first store)
versions() {
  if [ ! -f "$O/versions" ]; then
    pages "$GH/users/$OWNER/packages/container/$CACHE_PKG/versions?per_page=100" 2>/dev/null |
      jq -r '.[] | .id as $i | .created_at as $c | .metadata.container.tags[] | "\($i) \($c) \(.)"' \
      >"$O/versions" || :
  fi
  cat "$O/versions"
}

drop() {  # drop <tag>: delete it (the package version that has it)
  local id
  for id in $(versions | awk -v t="$1" '$3 == t {print $1}'); do
    api -o /dev/null -X DELETE "$GH/users/$OWNER/packages/container/$CACHE_PKG/versions/$id"
  done
  rm -f "$O/versions"
}

# jobname <output>: the name of <output>'s job, as GitHub shows it (each runner's tools are one
# group of a stage's jobs, tool-amd64: [<tool>], ...)
jobname() {
  local a
  case $1 in
    x86_64/*) a=amd64 ;;
    aarch64/*) a=arm64 ;;
    pkg/*) echo "package-${1#pkg/}"; return ;;
    part-*) echo "compress-${1#part-}"; return ;;
    early-*) echo "compress-${1#early-}-early"; return ;;
    *) echo "$1"; return ;;
  esac
  case $1 in
    */libc) echo "libc-$a" ;;
    */tools/llvm-boot) echo "boot-$a" ;;
    */tools/gcc-*-boot) echo "gccboot-$a: [$(echo "${1##*/}" | sed 's/^gcc-//; s/-boot$//')]" ;;
    */tools/llvm-instr) echo "instr-$a" ;;
    */tools/gcc-*-instr) echo "gccinstr-$a" ;;
    */pgo/gcc) echo "gcctrain-$a" ;;
    */tools/*) echo "tool-$a: [${1##*/}]" ;;
    */pgo/profile) echo "profile-$a" ;;
    */pgo/*) echo "train-$a: [${1##*/}]" ;;
    */check/*) echo "check-$a: [${1##*/}]" ;;
  esac
}

# runner <output>: the GitHub-hosted runner that runs <output>'s job. Each architecture's
# outputs on its own; the rest on the arm runners, which do more per minute, except the
# release: it smoke-tests the fat package on x86-64, whose packaging job ran its arm64 half
runner() {
  case $1 in
    x86_64/*|pkg/*-amd64|part-*-amd64|early-*-amd64|release|prune) echo ubuntu-24.04 ;;
    *) echo ubuntu-24.04-arm ;;
  esac
}

needs() {  # needs <tool>: the other tools whose outputs <tool>'s job builds with: llvm, its
  local n
  # compiler (but llvm's own, and GCC's, which the seed's clang compiles), and its NEEDS
  case $1 in llvm | gcc-* | deps | pkgconf) ;; *) echo llvm ;; esac
  for n in $(sed -n 's/^NEEDS="\(.*\)".*/\1/p' "$ROOT/tools/$1.sh"); do
    [ "$n" = llvm ] || echo "$n"
  done
}

gcc_profile() {  # gcc_profile <tool>: for a GCC job, the profiles that it uses: both targets'
  case $1 in      # (its GCC, its target's; binutils, one program for both, both merged)
    gcc-*) echo "x86_64/pgo/gcc aarch64/pgo/gcc" ;;
  esac
}

forced() {  # forced <step>: is <step> in $FORCE?
  case ",${FORCE:-}," in
    *",$1,"*) return 0 ;;
  esac
  return 1
}

inputs() {  # inputs pkg/<flavor>-<amd64|arm64|fat>: the outputs that the package is made from
  local a t
  for a in x86_64 aarch64; do
    echo $a/libc  # a native package's other target's runtime and libraries, too
    case $1:$a in
      pkg/*-amd64:aarch64|pkg/*-arm64:x86_64) echo $a/tools/deps ;;
      *) for t in $TOOLS; do
           case ${1#pkg/}:$t in gcc-*:llvm|clang-*:gcc-*) continue ;; esac
           echo $a/tools/$t
         done ;;
    esac
  done
}

# early_inputs <early-kind-arch>: just the component producer(s) and the APE loaders it
# actually needs. Target libraries and dependency libraries need no APE linker at all.
early_inputs() {
  local kind host a t
  kind=${1#early-}; kind=${kind%-*}
  host=${1##*-}
  case $host in
    amd64) set -- x86_64 ;;
    arm64) set -- aarch64 ;;
    fat) set -- x86_64 aarch64 ;;
  esac
  for a; do
    case $kind in
      libc) echo "$a/libc" ;;
      deps) echo "$a/tools/deps" ;;
      gcc|llvm|userspace)
        echo "$a/libc"
        for t in $TOOLS; do
          case $kind:$t in
            gcc:gcc-*|llvm:llvm) echo "$a/tools/$t" ;;
            userspace:gcc-*|userspace:llvm) ;;
            userspace:*) echo "$a/tools/$t" ;;
          esac
        done ;;
    esac
  done
  # Every APE embeds the x86_64 libc's universal macOS loader (even an arm64-native APE).
  case $kind:$host in gcc:arm64|llvm:arm64|userspace:arm64) echo x86_64/libc ;; esac
}

# early_groups <part-group>: caches whose blocks may be adopted by a final compression job.
early_groups() {
  local g
  case $1 in
    part-base) for g in $EARLY; do case $g in early-libc-*|early-deps-*) echo "$g" ;; esac; done ;;
    part-gcc-*|part-llvm-*|part-userspace-*) echo "early-${1#part-}" ;;
  esac
}

# keys: write each output's .key under $O/plan without building anything. The libc, tool and
# training keys come from their own scripts (KEY_ONLY, lib.sh), in the order in which they use
# each other's keys, the profile's and llvm's settled first (settle). A package's key covers
# package.sh, dist/, tests/ and the keys of its inputs. The release key includes the package
# and compressed-group keys.
keys() {
  local a p t v g i
  PLAN=$O/plan
  # the bootstraps first: the libc's GCC, and with BUILDER=boot the LLVM that builds LLVM and GCC
  for a in x86_64 aarch64; do
    for t in x86_64 aarch64; do
      O=$PLAN KEY_ONLY=1 ARCH=$a sh "$ROOT/gcc-boot.sh" $t >/dev/null
    done
    if [ "${BUILDER:-}" = boot ]; then
      O=$PLAN KEY_ONLY=1 ARCH=$a LLVM_BOOT=1 sh "$ROOT/tools/llvm.sh" >/dev/null
    fi
  done
  # each target's GCC profile, which both architectures' GCC jobs for it use
  for a in x86_64 aarch64; do
    O=$PLAN KEY_ONLY=1 ARCH=$a sh "$ROOT/libc.sh" >/dev/null
    O=$PLAN KEY_ONLY=1 ARCH=$a sh "$ROOT/pgo-gcc.sh" instr >/dev/null
    O=$PLAN KEY_ONLY=1 ARCH=$a sh "$ROOT/pgo-gcc.sh" profile >/dev/null
    settle $a/pgo/gcc
  done
  for a in x86_64 aarch64; do
    O=$PLAN KEY_ONLY=1 ARCH=$a sh "$ROOT/libc.sh" >/dev/null
    O=$PLAN KEY_ONLY=1 ARCH=$a sh "$ROOT/pgo.sh" instr >/dev/null
    O=$PLAN KEY_ONLY=1 ARCH=$a sh "$ROOT/pgo.sh" profile >/dev/null
    # a part's key: its profile's own, as a build-cache version of its own that prune doesn't keep
    for p in $(parts $a); do
      mkdir -p "$PLAN/$p"
      echo "parts-$(cat "$PLAN/$a/pgo/profile/.key")" >"$PLAN/$p/.key"
    done
    settle $a/pgo/profile
    O=$PLAN KEY_ONLY=1 ARCH=$a sh "$ROOT/tools/llvm.sh" >/dev/null  # the other tools use its key
    settle $a/tools/llvm
    for t in $TOOLS; do
      [ "$t" = llvm ] || O=$PLAN KEY_ONLY=1 ARCH=$a sh "$ROOT/tools/$t.sh" >/dev/null
    done
  done
  USES=
  for v in $PACKAGES; do
    mkdir -p "$PLAN/pkg/$v"
    key "$ROOT/package.sh" $(find "$ROOT/dist" "$ROOT/tests" -type f | sort) \
      $(for i in $(inputs pkg/$v); do echo "$PLAN/$i/.key"; done) >"$PLAN/pkg/$v/.key"
  done
  # Early caches have no package, release, or unrelated compiler keys. Changes to a single
  # producer invalidate just its corresponding candidates. The final groups also depend on
  # those candidate keys, because their manifests reference the immutable compressed blocks.
  for g in $EARLY; do
    mkdir -p "$PLAN/$g"
    { echo "early-v1:$g"; key "$ROOT/package.sh" "$ROOT/dist/package-parts.py" "$ROOT/dist/layout.sh" \
        "$ROOT/dist/integration.sh" \
        $(for i in $(early_inputs "$g"); do echo "$PLAN/$i/.key"; done); } |
      sha256sum | cut -d' ' -f1 >"$PLAN/$g/.key"
  done
  # Every group depends on the package trees it can receive. The release-specific BUILD_INFO
  # record is stored separately, with the package metadata.
  for g in $PARTS; do
    mkdir -p "$PLAN/$g"
    { echo "$g"; for v in $PACKAGES; do
        case $g:$v in part-base:*|*-amd64:*-amd64|*-arm64:*-arm64|*-fat:*-fat)
          cat "$PLAN/pkg/$v/.key" ;;
        esac
      done
      for i in $(early_groups "$g"); do cat "$PLAN/$i/.key"; done
    } | sha256sum | cut -d' ' -f1 >"$PLAN/$g/.key"
  done
  mkdir -p "$PLAN/release"
  cat "$PLAN"/pkg/*/.key $(for g in $PARTS; do echo "$PLAN/$g/.key"; done) |
    sha256sum | cut -d' ' -f1 >"$PLAN/release/.key"
}

# settle <output>: the key that <output> is fetched by, in place of its own where the plan took
# another (resolve; $RESOLVED, which the plan gives every job, lists them as <output>=<key>:<how>).
# The key it stands for goes to .wanted, which prune keeps too.
settle() {
  local r
  case " ${RESOLVED:-} " in
    *" $1="*)
      r=${RESOLVED#*"$1="}
      r=${r%% *}
      cp "$PLAN/$1/.key" "$PLAN/$1/.wanted"
      echo "${r%:*}" >"$PLAN/$1/.key"
      ;;
    *) if [ -n "${PLANNING:-}" ]; then resolve "$1"; fi ;;
  esac
}

# resolve <output>: in the plan, when <output> (llvm or a profile) isn't stored, take the stored
# one that only its weak inputs differ from, if a vouch or a branch says so (see the top)
resolve() {
  local k n v alt
  if stored "$1" || [ -n "${NO_VOUCH:-}" ]; then
    return 0
  fi
  k=$(cat "$PLAN/$1/.key")
  n=$(echo "$1" | tr / -)
  v=$(text "$(ctag "$n" "$k" vouch)" | sed -n 1p)
  if [ -n "$v" ]; then
    take "$1" "$v" vouch
    return 0
  fi
  alt=$(latest "$1" "${k%-*}")
  if [ -z "$alt" ]; then
    log "$1 is built again: nothing is stored with its hard inputs (${k%-*}-*)"
    return 0
  elif [ "$BRANCH" != "$DEFAULT_BRANCH" ]; then
    take "$1" "$alt" lag
  elif case ",${VOUCH:-}," in *",${1##*/},"*) true ;; *) false ;; esac; then
    # a vouch file: the key it stands for, who vouched, when, where, and why (VOUCH_MESSAGE),
    # which the release notes show (vouch_notes)
    { echo "$alt"
      echo "$GITHUB_ACTOR"
      date -u '+%Y-%m-%d %H:%M UTC'
      echo "run $GITHUB_RUN_ID, commit $GITHUB_SHA"
      printf '%s\n' "$VOUCH_MESSAGE"
    } >"$O/vouch"
    put "$(ctag "$n" "$k" vouch)" "$O/vouch" "$k"
    take "$1" "$alt" vouch
  else
    log "$1 is built again: only its weak inputs changed since $alt." \
      "To reuse it, vouch for it as described in NOTES.md:" \
      "gh workflow run ci.yml -r $BRANCH -f vouch=${1##*/}" \
      "-f vouch_message='<why it still fits, for the release notes>'"
  fi
}

take() {  # take <output> <key> <how>: <output> is fetched by <key> (resolve)
  cp "$PLAN/$1/.key" "$PLAN/$1/.wanted"
  echo "$2" >"$PLAN/$1/.key"
  if ! stored "$1"; then
    echo "ci.sh: $1: $2 ($3) isn't stored" >&2
    exit 1
  fi
  RESOLVED="${RESOLVED:+$RESOLVED }$1=$2:$3"
  log "$1: $2 ($3) for $(cat "$PLAN/$1/.wanted")"
}

# latest <output> <hard>: the newest stored key of <output> whose hard part is <hard>, or the
# key that a vouch stored under such a key names
latest() {
  local n p t v
  n=$(echo "$1" | tr / -)
  p=$(ctag "$n" "$2")-
  versions | awk -v p="$p" 'index($3, p) == 1 {print $3}' | while read -r t; do
    case $t in
      *.vouch)
        # a tag with only a vouch (one made by hand) stands for the build that its vouch names
        v=$(text "$t" | sed -n 1p)
        if [ -n "$v" ] && has "$(ctag "$n" "$v")"; then
          echo "$v"
          break
        fi
        ;;
      *.mismatches) ;;
      *)
        keyof "$t"
        break
        ;;
    esac
  done
}

ref() {  # ref <output>: its tag in the build cache
  ctag "$(echo "$1" | tr / -)" "$(cat "$O/plan/$1/.key")"
}

stored() {  # stored <output>: is <output> in the build cache?
  has "$(ref "$1")"
}

fetch() {  # fetch <output>...: replace o/<output> with its stored copy
  local x
  for x; do
    log "fetch $x"
    rm -rf "${O:?}/$x"
    mkdir -p "$O/$x"
    case $x in
      part-*|early-*)
        get "$(ref "$x")" "$O/fetch.tar"
        tar -C "$O/$x" -xf "$O/fetch.tar"
        rm "$O/fetch.tar" ;;
      *)
        get "$(ref "$x")" "$O/fetch.tar.xz"
        tar -C "$O/$x" -xJf "$O/fetch.tar.xz"
        rm "$O/fetch.tar.xz" ;;
    esac
  done
}

# store <output>: upload o/<output>, with its .key, to the build cache, unless a pipeline that
# ran beside this one stored it first: the first stays, and the jobs after this one fetch it
store() {
  local file
  if stored "$1"; then
    case $1 in
      pkg/*|part-*) ;;
      *) log "$1 is stored already: $(ref "$1")"; return ;;
    esac
    # The plan rebuilds the package set together. Replace an earlier pipeline's copy; the
    # release checks every group's record fingerprint against its package metadata.
    warn "$1 was stored already, by another pipeline: replacing it with this one's"
    unstore "$1"
  fi
  log "store $1"
  case $1 in
    # The expensive XZ compression has already happened; store its blocks as they are.
    part-*|early-*) file=$O/store.tar; tar -C "$O/$1" -cf "$file" . ;;
    *) file=$O/store.tar.xz; XZ_OPT=-T0 tar -C "$O/$1" -cJf "$file" . ;;
  esac
  case $1 in
    early-*) put "$(ref "$1")" "$file" "$(cat "$O/plan/$1/.key")" "$O/$1/manifest.json" ;;
    *) put "$(ref "$1")" "$file" "$(cat "$O/plan/$1/.key")" ;;
  esac
  rm "$file"
}

# --- warm caches (lib.sh: ccache and lld's ThinLTO cache) ---------------------------------------
# Each job's are one tag, warm.<output>, by the job and not by any key: what they hold is
# content-addressed. A job restores them first (warm_get), and ci.yml saves them after it, also
# after a failure (warm_put). The checks build without them, to build afresh, and so does the PGO
# training, whose compiles and links must all run the instrumented compiler.

# warm_tag <output> [branch]: its job's warm caches on the default branch, or on [branch]: its own,
# as a job saves only what it used, which on another branch would drop the default branch's
warm_tag() {
  echo "warm.$(echo "$1" | tr / -)${2:+.$(printf %s "$2" | tr -c 'A-Za-z0-9_-' - | cut -c1-40)}"
}

warm_branch() {  # the branch whose own warm caches a job uses: none on the default branch
  [ "$BRANCH" = "$DEFAULT_BRANCH" ] || echo "$BRANCH"
}

# Native bootstrap caches use the pinned host ccache, including in the warm-put container.
warm_cache_program() {
  case $1 in
    */tools/llvm-boot|*/tools/gcc-*-boot) warm_host_ccache ;;
    *) warm_ccache ;;
  esac
}

warm_get() {  # warm_get <output>: its job's last warm caches into $O/warm, and use them
  local t c
  t=$(warm_tag "$1" "$(warm_branch)")
  # a branch's first run starts with the default branch's
  has "$t" || t=$(warm_tag "$1")
  rm -f "$O/warm.start"
  rm -rf "${O:?}/warm"
  mkdir -p "$O/warm"
  if has "$t"; then
    log "warm caches: $t"
    get "$t" "$O/warm.tar.zst"
    zstd -dcq "$O/warm.tar.zst" | tar -C "$O/warm" -xf -
    rm "$O/warm.tar.zst"
  fi
  export WARM=$O/warm
  # as unused, until this job uses them (warm_put): dated an hour before the job, not much
  # earlier, as every ThinLTO link prunes lld's cache of the entries that nothing read for a week
  # (its default prune_after): dated 1970, the job's first link deleted them all
  find "$O/warm" -type f -exec touch -d "@$(($(date +%s) - 3600))" {} +
  # ccache keeps its statistics in the cache: this job's only, from here
  if [ -d "$O/warm/ccache" ]; then
    c=$(warm_cache_program "$1")
    CCACHE_DIR=$O/warm/ccache "$c" --zero-stats >/dev/null
  fi
  date +%s >"$O/warm.start"
}

# warm_put <output> <status>: save the warm caches that its job used, if any. A job that failed
# (<status> isn't success) may have stopped before it used them: it keeps the ones it didn't use too
warm_put() {
  local start c t
  [ -f "$O/warm.start" ] && [ -d "$O/warm" ] || return 0
  # only what this job used: ccache sets the modification time of the entries that it hits
  # or stores, and lld the access time of its ThinLTO objects (warm_get dated both before the job)
  start=$(($(cat "$O/warm.start") - 1))
  if [ -d "$O/warm/ccache" ]; then
    c=$(warm_cache_program "$1")
    CCACHE_DIR=$O/warm/ccache "$c" --show-stats || :
    if [ "$2" = success ]; then
      CCACHE_DIR=$O/warm/ccache "$c" --evict-older-than "$(($(date +%s) - start))s" >/dev/null
    fi
  fi
  if [ -d "$O/warm/thinlto" ]; then
    # An interrupted native link can leave objects in an unfinished cache transaction.
    if [ "${1##*/}" = llvm-boot ]; then
      for t in "$O/warm/thinlto"/*; do
        [ ! -f "$t/.link-in-progress" ] || rm -rf "$t"
      done
    fi
    # hits: restored objects that lld read; misses: the ones that it wrote
    log "ThinLTO cache: $(find "$O/warm/thinlto" -type f ! -newermt "@$start" -newerat "@$start" |
      wc -l) hits, $(find "$O/warm/thinlto" -type f -newermt "@$start" | wc -l) misses"
    if [ "$2" = success ]; then
      find "$O/warm/thinlto" -type f ! -newerat "@$start" -delete
    fi
  fi
  tar -C "$O/warm" -cf - . | zstd -T0 -3 -q >"$O/warm.tar.zst"
  t=$(warm_tag "$1" "$(warm_branch)")
  log "save warm caches: $t, $(du -h "$O/warm.tar.zst" | cut -f1)"
  put "$t" "$O/warm.tar.zst" warm
  rm "$O/warm.tar.zst"
}

# --- plan ---------------------------------------------------------------------------------------

unstore() {  # unstore <output>: delete <output>'s build-cache tag
  drop "$(ref "$1")"
}

# warn <message>: a build warning: the job goes on, and ends with exit status 3, which run.sh
# turns into a warning annotation on a job that passed
warn() {
  printf '\033[1;33mWARNING: %s\033[0m\n' "$*" >&2
  WARNED=1
}

planned() {  # planned <output>: is <output>'s job planned?
  case $JOBS in
    *"|$1|"*) return 0 ;;
    *) return 1 ;;
  esac
}

# stage <template> <output>: the workflow's job that builds <output> with <template>: its stage,
# and for an architecture's output, the architecture (each has its own jobs, ci.yml)
stage() {
  local g
  case $1:$2 in
    .tool:*/tools/llvm) g=llvm ;;
    .tool:*/tools/gcc-*) g=gcc ;;  # after the libc, beside the LLVM chain
    .tool:*/tools/deps) g=deps ;;
    .tool:*/tools/pkgconf) g=pkgconf ;;  # independent of deps; only some tools need it
    .tool:*) g=tools ;;
    .publish:*) g=release ;;
    *) g=${1#.} ;;
  esac
  case $2 in
    pkg/*) echo "package_$(echo "${2#pkg/}" | tr - _)" ;;
    early-*) echo "$(echo "$2" | tr - _)" ;;
    part-*) echo "compress_$(echo "${2#part-}" | tr - _)" ;;
    x86_64/*) echo "${g}_amd64" ;;
    aarch64/*) echo "${g}_arm64" ;;
    *) echo "$g" ;;
  esac
}

STAGES="gccboot libc gccinstr gcctrain gcc deps pkgconf boot instr train profile llvm tools check"  # each architecture's, in this order

# emit <output> <template> <output>...: add <output>'s job to its stage. The outputs after
# <template> are the ones it needs, which come from the stages before its own (ci.yml)
emit() {
  local x t
  x=$1 t=$2
  jq -cn --arg o "$x" --arg n "$(jobname "$x")" --arg r "$(runner "$x")" \
    --arg p "$([ "$t" = .publish ] && echo 1)" '{output: $o, name: $n, runner: $r, publish: $p}' \
    >>"$O/stage-$(stage "$t" "$x")"
  JOBS="$JOBS|$x|"
}

want() {  # want <output> <template> <output>...: emit <output>'s job unless <output> is stored
  if ! stored "$1"; then
    emit "$@"
  fi
}

plan() {
  local f checks a boot missing p t c all v g
  # the scripts' functions keep their variables to themselves (tests/lint-sh.py)
  python3 -I "$ROOT/tests/lint-sh.py" || { echo "ci.sh: declare these variables local" >&2; exit 1; }
  python3 -I "$ROOT/tests/package-parts.py"
  # the training builds each tool job once (pgo.sh): all but llvm (in parts of its own), GCC's
  # (which the seed's clang builds) and pkgconf (which python and git NEED, and build first)
  if [ "$(sh "$ROOT/pgo.sh" list jobs | tr ' ' '\n' | sort)" != \
      "$(for t in $TOOLS; do case $t in llvm|gcc-*|pkgconf) ;; *) echo "$t" ;; esac; done | sort)" ]
  then
    echo "ci.sh: pgo.sh's TOOL_PARTS must have each tool job of TOOLS once" >&2
    exit 1
  fi
  if [ -n "${VOUCH:-}" ] && [ -z "${VOUCH_MESSAGE:-}" ]; then
    echo "ci.sh: VOUCH needs VOUCH_MESSAGE, why the reused build still fits, which the release" \
      "notes show: git push -o ci.variable=\"VOUCH=$VOUCH\" -o ci.variable=\"VOUCH_MESSAGE=...\"" >&2
    exit 1
  fi
  for f in $(echo "${FORCE:-}" | tr , ' '); do
    case $f in
      boot|llvm|selfcheck) ;;
      *) echo "ci.sh: FORCE: no step '$f' (boot, llvm, selfcheck)" >&2; exit 1 ;;
    esac
  done
  if forced boot; then
    export BUILDER=boot
  fi
  # the checks: llvm built again by its builder (FORCE=llvm), or by itself (FORCE=selfcheck);
  # the release waits for them
  CHECKS=
  if forced llvm; then
    CHECKS=repro
  fi
  if forced selfcheck; then
    CHECKS="${CHECKS:+$CHECKS }selfcheck"
  fi
  # a check builds llvm from this pipeline's inputs, so llvm must be built from them too
  if [ -n "$CHECKS" ]; then
    NO_VOUCH=1
  fi
  PLANNING=1 RESOLVED=
  keys
  seed_release >/dev/null  # a pin that prune couldn't keep stops the pipeline here
  rm -f "$O"/stage-*
  JOBS=
  checks=
  for a in x86_64 aarch64; do
    for t in x86_64 aarch64; do
      want $a/tools/gcc-$t-boot .gccboot  # the host's compiler: nothing of this pipeline's
    done
    want $a/libc .libc $a/tools/gcc-x86_64-boot $a/tools/gcc-aarch64-boot
    boot=
    if [ "${BUILDER:-}" = boot ]; then
      boot=$a/tools/llvm-boot
      want $boot .boot  # the host's clang and libraries: nothing of this pipeline's
    fi
    # GCC's training on this architecture, for its target, when the profile isn't stored
    if ! stored $a/pgo/gcc; then
      want $a/tools/gcc-$a-instr .gccinstr $a/libc $boot
      emit $a/pgo/gcc .gcctrain $a/libc $a/tools/gcc-$a-instr $boot
    fi
    # the training, when the profile's key isn't stored
    # (the parts that aren't stored yet, with the instrumented LLVM if any is missing)
    if ! stored $a/pgo/profile; then
      missing=
      for p in $(parts $a); do
        if ! stored $p; then
          missing="$missing $p"
        fi
      done
      if [ -n "$missing" ]; then
        want $a/tools/llvm-instr .instr $a/libc $boot
      fi
      for p in $missing; do
        t=
        case ${p##*/} in deps|llvm-*|suite) ;; *) t=$a/tools/deps ;; esac  # which they link (train)
        emit $p .train $a/libc $a/tools/llvm-instr $t
      done
      emit $a/pgo/profile .profile $missing $boot
    fi
    want $a/tools/llvm .tool $a/libc $a/pgo/profile $boot
    for t in $TOOLS; do
      [ "$t" = llvm ] ||
        want $a/tools/$t .tool $a/libc $(for n in $(needs $t); do echo $a/tools/$n; done) \
          $(gcc_profile $t) $(case $t in gcc-*|deps|pkgconf) echo $boot ;; esac)
    done
    for c in $CHECKS; do
      emit $a/check/$c .check $a/libc $a/pgo/profile $a/tools/llvm $boot
      checks="$checks $a/check/$c"
    done
  done
  # Package handoffs are rebuilt together on a final-group miss. Early candidates have
  # independent keys and are built only on a cache miss, in parallel with unrelated producers.
  # A missing early cache also refreshes references, rather than trusting a rebuilt block.
  all=
  for v in $PACKAGES; do
    stored pkg/$v || all=1
  done
  for g in $PARTS $EARLY; do
    stored "$g" || all=1
  done
  if [ -n "$all" ]; then
    for g in $EARLY; do
      want "$g" .early $(early_inputs "$g")
    done
    for v in $PACKAGES; do
      emit pkg/$v .package $(inputs pkg/$v)
    done
    for g in $PARTS; do
      emit "$g" .compress $(early_groups "$g")
    done
  fi
  # The default branch publishes each new set of packages once. Other branches smoke-test
  # each new fat package.
  if [ "$BRANCH" = "$DEFAULT_BRANCH" ]; then
    # a recorded release whose assets didn't all upload (its job failed) is published again
    if stored release; then
      fetch release
      published "$(cat "$O/release/tag")" || unstore release
    fi
    want release .publish $(for v in $PACKAGES; do echo pkg/$v; done) $PARTS $checks
    if [ -n "$JOBS" ]; then
      emit prune .prune release
    fi
  elif planned pkg/full-fat; then
    emit release .release pkg/full-fat $PARTS
  fi
  if [ -z "$JOBS" ]; then
    log "Every output is stored already."
  fi
  # o/plan.out, for GitHub's step outputs: each stage's jobs, and what every job needs to know
  # of the plan (vars, base64 KEY=VALUE lines for run.sh): the keys depend on BUILDER and
  # RESOLVED, the notes on all of them. A release's tag is the day this run started (UTC) and
  # its number, the same in every job (release_version)
  { for g in $(for s in $STAGES; do echo ${s}_amd64 ${s}_arm64; done) \
        $(for v in $PACKAGES; do stage .package pkg/$v; done) \
        $(for v in $EARLY $PARTS; do stage .compress "$v"; done) release prune; do
      echo "$g=$(if [ -f "$O/stage-$g" ]; then jq -sc . "$O/stage-$g"; else echo '[]'; fi)"
    done
    printf 'vars=%s\n' "$(printf 'BUILDER=%s\nRESOLVED=%s\nCHECKS=%s\nRELEASE_VERSION=%s\n' \
      "${BUILDER:-}" "$RESOLVED" "$CHECKS" "$(date -u +%Y.%m.%d)-${GITHUB_RUN_NUMBER:-0}" |
      base64 | tr -d '\n')"
  } >"$O/plan.out"
  grep -v '^vars=' "$O/plan.out"
  visibility
}

# visibility: the build cache must be public: GitHub stores private packages only up to a small
# quota, and the installers' users need nothing of it, but its size would bill
visibility() {
  local v
  v=$(api --no-retry-all-errors "$GH/users/$OWNER/packages/container/$CACHE_PKG" 2>/dev/null |
    jq -r .visibility) || v=
  case $v in
    public|'') ;;
    *) warn "the build cache ghcr.io/$IMG is $v: make it public in its package settings" \
         "($SERVER/users/$OWNER/packages/container/package/$CACHE_PKG/settings)" ;;
  esac
}

# --- jobs ---------------------------------------------------------------------------------------

# boot: the bootstrap's output, which builds LLVM in place of the seed's (BUILDER=boot), if any
boot() {
  if [ "${BUILDER:-}" = boot ]; then
    echo "$ARCH/tools/llvm-boot"
  fi
}

# build <arch>/libc | <arch>/tools/<tool> | <arch>/pgo/profile, for this runner's architecture
build() {
  local t p
  keys
  case $1 in
    */pgo/profile) ;;  # no compiles
    */pgo/gcc) ;;  # the training must run its every compile
    *) warm_get "$1" ;;
  esac
  case $1 in
    "$ARCH"/tools/gcc-*-boot)
      t=${1##*/gcc-}
      sh "$ROOT/gcc-boot.sh" "${t%-boot}"
      ;;
    "$ARCH"/libc)
      fetch "$ARCH/tools/gcc-x86_64-boot" "$ARCH/tools/gcc-aarch64-boot"
      sh "$ROOT/libc.sh"
      ;;
    "$ARCH"/tools/llvm-boot)
      LLVM_BOOT=1 sh "$ROOT/tools/llvm.sh"
      ;;
    "$ARCH"/tools/llvm-instr)
      fetch "$ARCH/libc" $(boot)
      sh "$ROOT/pgo.sh" instr
      ;;
    "$ARCH"/tools/llvm)
      fetch "$ARCH/libc" "$ARCH/pgo/profile" $(boot)
      sh "$ROOT/tools/llvm.sh"
      ;;
    "$ARCH/tools/gcc-$ARCH-instr")
      fetch "$ARCH/libc" $(boot)
      sh "$ROOT/pgo-gcc.sh" instr
      ;;
    "$ARCH"/pgo/gcc)
      fetch "$ARCH/libc" "$ARCH/tools/gcc-$ARCH-instr" $(boot)
      sh "$ROOT/pgo-gcc.sh" profile
      ;;
    "$ARCH"/tools/gcc-*)  # with the profiles, which each target's architecture trained
      t=${1##*/}
      fetch "$ARCH/libc" $(gcc_profile "$t") $(boot)
      sh "$ROOT/tools/$t.sh"
      ;;
    "$ARCH"/tools/*)  # deps and pkgconf with the bootstrap's LLVM, if any (tools/deps.sh)
      fetch "$ARCH/libc" $(for n in $(needs "${1##*/}"); do echo "$ARCH/tools/$n"; done) \
        $(case ${1##*/} in deps|pkgconf) boot ;; esac)
      sh "$ROOT/tools/${1##*/}.sh"
      ;;
    "$ARCH"/pgo/profile)  # the parts that the training jobs stored
      fetch $(boot)
      mkdir -p "$O/$ARCH/pgo/parts"
      for p in $(parts "$ARCH"); do
        fetch "$p"
        cp "$O/$p"/*.profdata.xz "$O/$ARCH/pgo/parts/"
      done
      sh "$ROOT/pgo.sh" profile
      ;;
    *) echo "ci.sh: cannot build $1 on $ARCH" >&2; exit 1 ;;
  esac
  store "$1"
  if [ "$1" = "$ARCH/tools/llvm" ]; then
    pgo_record
  fi
}

# pgo_record: after an llvm build with a profile, store the functions whose IR PGO hash mismatched
# (tools/llvm.sh: they got no counts) beside the llvm output, and beside the profile where this was
# its own build (its own key, not one that resolve took): the reference that pgo_verdict checks
# later builds against. With a profile that resolve took, check it (a build warning for a vouch)
pgo_record() {
  local m k r verdict ok u
  m=$B/llvm-pgo-mismatches
  [ -f "$m" ] || return 0
  k=$(cat "$O/plan/$ARCH/tools/llvm/.key")
  put "$(ctag "$ARCH-tools-llvm" "$k" mismatches)" "$m" "$k"
  case " ${RESOLVED:-} " in
    *" $ARCH/pgo/profile="*)
      r=${RESOLVED#*"$ARCH/pgo/profile="}
      r=${r%% *}
      verdict=$(pgo_verdict "$ARCH") && ok=1 || ok=
      if [ -f "$O/pgo-ref.mismatches" ] && [ -f "$O/pgo-llvm.mismatches" ]; then
        log "IR PGO hash mismatches: $(wc -l <"$O/pgo-llvm.mismatches") in this build," \
          "$(wc -l <"$O/pgo-ref.mismatches") in the profile's own build"
      fi
      if [ -n "$ok" ]; then
        log "$ARCH/pgo/profile (${r##*:}): $verdict"
      else
        if [ "${r##*:}" = vouch ]; then
          warn "$ARCH/pgo/profile, vouched for: $verdict"
        else
          log "$ARCH/pgo/profile (${r##*:}): $verdict"
        fi
        head -20 "$O/pgo-new.mismatches"  # the newly changed functions, mangled
      fi
      ;;
    *)
      k=$(cat "$O/plan/$ARCH/pgo/profile/.key")
      u=$(ctag "$ARCH-pgo-profile" "$k" mismatches)
      if ! has "$u"; then
        put "$u" "$m" "$k"
      fi
      ;;
  esac
}

# pgo_verdict <arch>: whether the profile that <arch>'s llvm took from an earlier pipeline (resolve)
# lost counts there: the functions newly changed since the training, whose hash mismatched in that
# llvm's build but not in the profile's own build (pgo_record), as sets of names, not counts. Exit
# status 1 if there are any; their names are in $O/pgo-new.mismatches.
pgo_verdict() (
  p=$(ctag "$1-pgo-profile" "$(cat "$O/plan/$1/pgo/profile/.key")" mismatches)
  l=$(ctag "$1-tools-llvm" "$(cat "$O/plan/$1/tools/llvm/.key")" mismatches)
  if ! has "$p" || ! get "$p" "$O/pgo-ref.mismatches"; then
    echo "❔ not verified: no record of the profile's own build to compare with"
  elif ! has "$l" || ! get "$l" "$O/pgo-llvm.mismatches"; then
    echo "❔ not verified: no record of this LLVM's build to compare with"
  else
    comm -13 "$O/pgo-ref.mismatches" "$O/pgo-llvm.mismatches" >"$O/pgo-new.mismatches"
    n=$(wc -l <"$O/pgo-new.mismatches")
    if [ "$n" -eq 0 ]; then
      echo "✅ 0 functions changed since training"
    else
      [ "$n" -eq 1 ] && f=function || f=functions
      echo "⚠️ verification failed: $n $f changed since training"
      exit 1
    fi
  fi
)

# release_version: the release's tag, the same in every job of a run: the day the plan ran (UTC)
# and the run's number (plan)
release_version() {
  echo "${RELEASE_VERSION:?the plan sets RELEASE_VERSION}"
}

package() {  # package pkg/<flavor>-<amd64|arm64|fat>: prepare and test, no slow XZ yet
  local v f archive
  keys
  v=${1#pkg/}
  fetch $(inputs "$1")
  rm -rf "$O/pkg/$v"
  mkdir -p "$O/pkg/$v"
  { echo "# cosmocc $(release_version)"; echo; notes; } >"$O/pkg/$v/.build-info"
  export BUILD_INFO="$O/pkg/$v/.build-info"
  export PACKAGE_VARIANT="$v" PACKAGE_PARTS="$O/raw"
  archive=$(pkg_archive "$v")
  case $v in
    full-fat) sh "$ROOT/package.sh" --flavor full; set -- bsdtar symtabs.tar.xz ;;
    *-fat) sh "$ROOT/package.sh" --flavor "${v%-*}"; set -- ;;
    *) sh "$ROOT/package.sh" --flavor "${v%-*}" --native; set -- ;;
  esac
  mv "$O/$archive.content" "$O/pkg/$v/.content"
  mv "$O/raw/build-info.tarpart" "$O/pkg/$v/.build-info.tarpart"
  mv "$O/raw/parts.json" "$O/pkg/$v/.parts.json"
  for f; do
    mv "$O/$f" "$O/pkg/$v/"
  done
  # Only metadata and the full-fat auxiliary assets are stored here. The workflow uploads
  # the zstd handoffs separately, one artifact per class, for the compression matrix.
  store "pkg/$v"
}

early() {  # early early-<producer>-<host>: no dependency on a final package
  local kind host
  keys
  fetch $(early_inputs "$1")
  kind=${1#early-}; kind=${kind%-*}; host=${1##*-}
  sh "$ROOT/package.sh" --early "$kind" "$host"
  rm -rf "$O/$1"
  python3 -I "$ROOT/dist/package-parts.py" early "$O/early.tar" "$kind" "$host" "$O/$1"
  store "$1"
}

compress() {  # compress part-<class>[-<variant>]: only unmatched final records
  local g
  keys
  # Only the small record manifest is needed for matching. Release fetches the blocks.
  for g in $(early_groups "$1"); do
    mkdir -p "$O/$g"
    get "$(ref "$g")" "$O/$g/manifest.json" 1
  done
  rm -rf "$O/$1"
  python3 -I "$ROOT/dist/package-parts.py" compress "$1" "$O/raw" "$O/$1" --early-root "$O"
  store "$1"
}

published() {  # published <tag>: has GitHub release <tag> every asset? (SHA256SUMS is the last)
  api "$GH/repos/$REPO/releases/tags/$1" 2>/dev/null |
    jq -e '[.assets[].name] | index("SHA256SUMS")' >/dev/null
}

mark() {  # mark <tag>: record that release <tag> has the current packages' files
  mkdir -p "$O/release"
  echo "$1" >"$O/release/tag"
  store release
}

release() {
  local d r v latest id up f x
  keys
  fetch $(for v in $PACKAGES; do echo pkg/$v; done) $PARTS $EARLY
  d=$O/publish
  rm -rf "$d"
  mkdir -p "$d"
  cp "$O/pkg/full-fat/bsdtar" "$O/pkg/full-fat/symtabs.tar.xz" \
    "$ROOT/dist/install.sh" "$ROOT/dist/install.ps1" "$ROOT/dist/ape-arm64.macho" "$d/"
  for v in $PACKAGES; do
    python3 -I "$ROOT/dist/package-parts.py" assemble "$O" "$v" "$d/$(pkg_archive "$v")"
  done
  (cd "$d" && sha256sum -- *) >"$O/SHA256SUMS"
  mv "$O/SHA256SUMS" "$d/"

  # The packages name their release: the tag and the description come from their BUILD_INFO,
  # the full fat package's. Packages of two pipelines (stored before store replaced a stored
  # package, or by two pipelines at once) have the same contents, by their keys, but name
  # different ones
  r=$O/pkg/full-fat/.build-info
  for v in $PACKAGES; do
    if ! cmp -s "$r" "$O/pkg/$v/.build-info"; then
      warn "pkg/$v names another release than pkg/full-fat, whose name the release takes:" \
        "$(head -1 "$O/pkg/$v/.build-info") and $(head -1 "$r")"
    fi
  done
  V=$(sed -n '1s/^# cosmocc //p' "$r")
  tail -n +3 "$r" >"$O/notes.md"

  # CONTENT: what the release has, without BUILD_INFO: each archive's content hash
  # (package.sh) and the other assets' sha256. If the latest release has the same, publish
  # nothing: packages built again differ from it only in BUILD_INFO.
  { for v in $PACKAGES; do
      printf '%s  %s (without BUILD_INFO)\n' "$(cat "$O/pkg/$v/.content")" "$(pkg_archive "$v")"
    done
    (cd "$d" && sha256sum -- symtabs.tar.xz bsdtar ape-arm64.macho install.sh install.ps1)
  } >"$O/CONTENT"
  if [ -n "${PUBLISH:-}" ]; then
    latest=$(api --no-retry-all-errors "$GH/repos/$REPO/releases/latest" 2>/dev/null |
      jq -r '.tag_name // empty') ||
      latest=
    if [ -n "$latest" ] && published "$latest" &&
      text "release-content.$latest" | cmp -s - "$O/CONTENT"; then
      log "release $latest has the same contents"
      mark "$latest"
      return
    fi
  fi

  # -p: the modes as stored, which the content hash covers
  sh "$d/bsdtar" -C "$O" -pxf "$d/cosmocc.tar.xz"
  if ! cmp -s "$O/cosmocc/BUILD_INFO" "$r"; then
    echo "ci.sh: cosmocc.tar.xz has no BUILD_INFO for $V" >&2
    exit 1
  fi
  # The comparison with the latest release trusts the hash of the tree that package.sh archived:
  # the unpacked archive must give the same.
  if [ "$(sh "$ROOT/package.sh" --content-hash "$O")" != "$(cat "$O/pkg/full-fat/.content")" ]; then
    echo "ci.sh: cosmocc.tar.xz unpacks to other contents than package.sh hashed" >&2
    exit 1
  fi
  sh "$ROOT/package.sh" --smoke-test "$O/cosmocc"
  if [ -z "${PUBLISH:-}" ]; then
    return
  fi

  mirror  # first: the release's notes point to it
  # the release, made the latest: each asset is also at .../releases/latest/download/<name>
  jq -n --arg t "$V" --arg c "$GITHUB_SHA" --rawfile b "$O/notes.md" \
    '{tag_name: $t, target_commitish: $c, name: "cosmocc \($t) (pre-release)", body: $b,
      make_latest: "true"}' >"$O/release.json"
  # or, if a job that failed while uploading made it (the packages name their release), the same
  # release again, without the assets that it has
  if api --no-retry-all-errors "$GH/repos/$REPO/releases/tags/$V" >"$O/created.json" \
      2>/dev/null; then
    log "release $V exists: finish it"
    id=$(jq -r .id "$O/created.json")
    api -o /dev/null -X PATCH -H "Content-Type: application/json" --data-binary @"$O/release.json" \
      "$GH/repos/$REPO/releases/$id"
  else
    api -H "Content-Type: application/json" --data-binary @"$O/release.json" \
      "$GH/repos/$REPO/releases" >"$O/created.json"
  fi
  up=$(jq -r '.upload_url' "$O/created.json" | sed 's/{.*//')
  for f in $(for v in $PACKAGES; do pkg_archive "$v"; done) symtabs.tar.xz bsdtar \
      ape-arm64.macho install.sh install.ps1 SHA256SUMS; do
    for x in $(jq -r --arg f "$f" '.assets[] | select(.name == $f) | .id' "$O/created.json"); do
      api -o /dev/null -X DELETE "$GH/repos/$REPO/releases/assets/$x"  # a partial upload
    done
    api -o /dev/null -X POST -H "Content-Type: application/octet-stream" -T "$d/$f" "$up?name=$f"
  done
  # for the next release's comparison, once every asset is up: in the build cache, not one of
  # the release's assets
  put "release-content.$V" "$O/CONTENT" "$(cat "$O/plan/release/.key")"
  mark "$V"
}

# mirror: the release $MIRROR has every upstream source that sources.txt pins, as the file that
# its URL names, verified by its sha256: the source of what the
# packages hold, beside them, as the GPL asks (GPLv2's "from the same place"), however long
# upstream keeps it. Only the files that it lacks are downloaded and uploaded, so a release
# transfers only the sources of new pins. Never pruned: older releases point to it too. Not the
# programs that build the packages, rather than sources: the seed and the native ccache.
MIRROR=sources
mirror_name() {  # mirror_name <source> <url>: its file in the mirror: the URL's, with the name
  set -- "$1" "${2##*/}"
  case $2 in
    "$1"*) echo "$2" ;;
    *) echo "$1-$2" ;;  # e.g. cosmopolitan's archive, <commit>.tar.gz
  esac
}
mirror() {
  local n u s f have up
  mkdir -p "$O/mirror"
  if ! api --no-retry-all-errors "$GH/repos/$REPO/releases/tags/$MIRROR" >"$O/mirror.json" \
      2>/dev/null; then
    jq -n --arg t "$MIRROR" --arg c "$GITHUB_SHA" '{tag_name: $t, target_commitish: $c,
      name: "Pinned sources", make_latest: "false", body: "Every upstream source that a release
of cosmocc pins in its sources.txt, as the file that its URL names (prefixed by the source name
where the file name lacks it). Each release names the commit that built it, whose sources.txt
gives these files and their SHA-256, and whose patches/ and scripts build them into the release."}' \
      >"$O/mirror-new.json"
    api -H "Content-Type: application/json" --data-binary @"$O/mirror-new.json" \
      "$GH/repos/$REPO/releases" >"$O/mirror.json"
  fi
  up=$(jq -r '.upload_url' "$O/mirror.json" | sed 's/{.*//')
  pages "$GH/repos/$REPO/releases/$(jq -r .id "$O/mirror.json")/assets?per_page=100" |
    jq -r '.[] | "\(.name) \(.digest // "")"' >"$O/mirror.have"
  grep -v -e '^#' -e '^seed-' -e '^host-ccache-' -e '^ *$' "$ROOT/sources.txt" | while read -r n u s; do
    f=$(mirror_name "$n" "$u")
    have=$(sed -n "s|^$f ||p" "$O/mirror.have")
    if [ -n "$have" ]; then
      if [ "$have" != "sha256:$s" ]; then
        echo "ci.sh: the mirror's $f is not $s: $have" >&2
        exit 1
      fi
      continue
    fi
    log "mirror $f"
    curl -fL --retry 5 --retry-all-errors --retry-delay 5 -o "$O/mirror/$f" "$u"
    echo "$s  $O/mirror/$f" | sha256sum -c
    api -o /dev/null -X POST -H "Content-Type: application/octet-stream" -T "$O/mirror/$f" \
      "$up?name=$f"
    rm -f "$O/mirror/$f"
  done
}

version() {  # version <source>: the version in its sources.txt URL
  set -- $(grep "^$1 " "$ROOT/sources.txt")
  echo "${2##*/}" | sed -E 's/(\.src)?\.(tar\.[a-z0-9]+|zip)$//; s/.*[^0-9.]//'
}

# Generate the release text and BUILD_INFO. Keep machine-readable data in the
# hidden comment from notes_data. Use eight hex digits for displayed hashes.
notes() {
  local title cosmo
  title=$(printf '%s' "${COMMIT_TITLE:-}" | sed 's/[][\\]/\\&/g')
  cosmo=$(grep '^cosmopolitan ' "$ROOT/sources.txt" | sed 's|.*/archive/\([0-9a-f]*\)\..*|\1|')
  cat <<EOF
Built from commit [$(short "$GITHUB_SHA"): $title]($SERVER/$REPO/commit/$GITHUB_SHA) by run [#$GITHUB_RUN_NUMBER]($SERVER/$REPO/actions/runs/$GITHUB_RUN_ID).

| tool | version |
|---|---|
| Cosmopolitan libc | [\`$(short "$cosmo")\`](https://github.com/spaceface777/cosmopolitan/commit/$cosmo) |
| LLVM | $(version llvm) (build \`$(short "$(llvm_sources)")\`) |
| CMake | $(version cmake) |
| Ninja | $(version ninja) |
| GNU Make | $(version make) |
| Git | $(version git) |
| Python | $(version python) |

Source: the commit above, whose [\`sources.txt\`]($SERVER/$REPO/blob/$GITHUB_SHA/sources.txt) pins each upstream source by URL and SHA-256 (each is also in the release [\`$MIRROR\`]($SERVER/$REPO/releases/tag/$MIRROR)), and whose \`patches/\` and scripts build them into these packages.
EOF
  vouch_notes
  check_notes
  notes_data
}

short() {  # short <hash>: its first 8 hex digits, as the release notes show hashes
  echo "$1" | cut -c1-8
}

# vouch_notes: each output that this release reuses from an earlier pipeline (resolve): who vouched
# for it, when and why, and for a profile whether the llvm build showed it fits (pgo_verdict). A
# branch's lag has no vouch; branches don't publish, but their packages' BUILD_INFO says so.
vouch_notes() {
  local r o k how w why
  [ -n "${RESOLVED:-}" ] || return 0
  printf '\n---\n\nVouches in this release:\n'
  for r in $RESOLVED; do
    o=${r%%=*} k=${r#*=}
    how=${k##*:} k=${k%:*}
    w=$(cat "$O/plan/$o/.wanted")
    echo
    if [ "$how" = vouch ]; then
      text "$(ctag "$(echo "$o" | tr / -)" "$w" vouch)" >"$O/vouch.txt"
      if [ ! -s "$O/vouch.txt" ] || sed -n 2p "$O/vouch.txt" | grep -q '^build-cache/'; then
        why="(no message recorded)"  # before VOUCH_MESSAGE
      else
        why="$(sed -n '5,$p' "$O/vouch.txt" | tr '\n' ' ' | sed 's/ *$//') by"
        why="$why @$(sed -n 2p "$O/vouch.txt") at $(sed -n 3p "$O/vouch.txt")"
      fi
      echo "- $o: reused $(short "$k") for $(short "$w"): $why"
    else
      echo "- $o: reused $(short "$k") for $(short "$w"): this branch's newer inputs, not vouched for"
    fi
    case $o in
      */pgo/profile) echo "    - $(pgo_verdict "${o%%/*}" || true)" ;;
    esac
  done
}

check_notes() {  # check_notes: the checks that this release waited for (CHECKS)
  local c
  [ -n "${CHECKS:-}" ] || return 0
  printf '\n---\n\nChecks in this release:\n\n'
  for c in $CHECKS; do
    case $c in
      repro) echo "- ✅ LLVM built again is identical, file for file" ;;
      selfcheck) echo "- ✅ LLVM built again by itself is identical, file for file" ;;
    esac
  done
}

# notes_data: what tools read back from a release, in an HTML comment that GitHub doesn't show:
# ci.sh prune keeps the build cache keys that a kept release names, and tools/llvm.sh
# (seed_sources) reads the seed's LLVM sources hash from its "| LLVM | ...sources `<hash>`" line
notes_data() {
  local a x
  echo
  echo "<!-- For tools, not people (ci.sh notes_data):"
  echo "| LLVM | sources \`$(llvm_sources)\`"
  for a in x86_64 aarch64; do
    for x in tools/llvm pgo/profile pgo/gcc; do
      echo "| $a ${x#*/} | \`$(cat "$O/plan/$a/$x/.key")\`"
    done
  done
  echo "-->"
}

pages() {  # pages <url>: every page of a GitHub list, as a stream of JSON arrays
  local p
  p=1
  while :; do
    api "$1&page=$p" >"$O/page.json"
    [ "$(jq length "$O/page.json")" -gt 0 ] || break
    cat "$O/page.json"
    p=$((p + 1))
  done
}

# seed_release: the release that sources.txt's seed-<arch> lines pin (the tool jobs' compiler);
# both name the same one
seed_release() {
  local r
  r=$(sed -n 's|^seed-[a-z0-9_]* .*/releases/download/\([^/]*\)/.*|\1|p' "$ROOT/sources.txt" |
    sort -u)
  if [ -z "$r" ] || [ "$(echo "$r" | wc -l)" -ne 1 ]; then
    echo "ci.sh: sources.txt must pin one seed release, not: $r" >&2
    exit 1
  fi
  echo "$r"
}

# prune: keep the latest $KEEP_RELEASES releases and the seed release. Keep each build-cache tag
# that the current keys use, that a kept release's notes name, that a kept release's contents
# are (release-content.<tag>), or that is younger than $CACHE_DAYS days.
prune() {
  local seed t id cutoff created k
  keys
  seed=$(seed_release)
  # the current keys, and those that a vouch stands for (.wanted), but not the instrumented
  # LLVM's and GCCs', the bootstrap's and the training parts' (only the training, FORCE=boot and
  # the profile job use them, soon after they're built); the profiles' (LLVM's, GCC's), yes; and
  # every key that a kept release's notes name (its LLVM and profiles, to rebuild them). As tags:
  # ctag shortens them
  find "$O/plan" \( -name .key -o -name .wanted \) ! -path '*/llvm-instr/*' \
    ! -path '*/gcc-*-instr/*' ! -path '*/llvm-boot/*' \
    \( ! -path '*/pgo/*' -o -path '*/pgo/profile/*' -o -path '*/pgo/gcc/*' \) \
    -exec cat {} + >"$O/current"
  pages "$GH/repos/$REPO/releases?per_page=100" >"$O/releases.json"
  jq -r '.[].tag_name' "$O/releases.json" >"$O/tags"
  { head -n "$KEEP_RELEASES" "$O/tags"; echo "$seed"; } >"$O/keep"
  jq -r --rawfile keep "$O/keep" '.[] | select(.tag_name as $t | $keep | split("\n") | index($t))
    | .body' "$O/releases.json" | grep -oE '[0-9a-f]{64}(-[0-9a-f]{64})?' >>"$O/current" ||
    true
  ctag x "$(cat "$O/current")" | sed 's/^x\.//' | sort -u >"$O/current.tags"
  tail -n +"$((KEEP_RELEASES + 1))" "$O/tags" | while read -r t; do
    [ "$t" != "$seed" ] && [ "$t" != "$MIRROR" ] || continue
    log "delete release $t"
    id=$(jq -r --arg t "$t" '.[] | select(.tag_name == $t) | .id' "$O/releases.json")
    api -o /dev/null -X DELETE "$GH/repos/$REPO/releases/$id"
  done

  cutoff=$(date -u -d "$CACHE_DAYS days ago" +%Y-%m-%dT%H:%M:%S)
  versions | while read -r id created t; do
    case $t in
      warm.*-pgo-*) true ;;  # the training's, which no longer has any (train)
      warm.*) expr "$created" \< "$cutoff" >/dev/null ;;  # not saved again: no job uses it
      release-content.*) ! grep -qxF "${t#release-content.}" "$O/keep" ;;
      *)
        k=${t#*.}
        k=${k%.vouch}
        k=${k%.mismatches}
        expr "$created" \< "$cutoff" >/dev/null && ! grep -qxF "$k" "$O/current.tags"
        ;;
    esac || continue
    log "delete $t"
    api -o /dev/null -X DELETE "$GH/users/$OWNER/packages/container/$CACHE_PKG/versions/$id"
  done
  # versions without tags: what a tag held before it was stored again (warm caches, packages)
  pages "$GH/users/$OWNER/packages/container/$CACHE_PKG/versions?per_page=100" |
    jq -r '.[] | select((.metadata.container.tags | length) == 0) | "\(.id) \(.created_at)"' |
    while read -r id created; do
      if expr "$created" \< "$(date -u -d '1 day ago' +%Y-%m-%dT%H:%M:%S)" >/dev/null; then
        log "delete untagged version $id"
        api -o /dev/null -X DELETE "$GH/users/$OWNER/packages/container/$CACHE_PKG/versions/$id"
      fi
    done
}

# --- training and checks -----------------------------------------------------------------------

# parts <arch>: the training's jobs, as outputs: each part of workload 1 (pgo.sh list tools), and
# the suite's parts in one, suite, as they share its setup: the toolchain, the suite's checkout
parts() (
  for p in $(sh "$ROOT/pgo.sh" list tools) suite; do
    echo "$1/pgo/$p"
  done
)

# train <arch>/pgo/<part>: its counts, one file for each of pgo.sh's parts that it ran, stored for
# the profile job
train() {
  local p
  keys
  # no warm caches: a ccache or ThinLTO cache hit would skip the instrumented compiler's run,
  # and the profile would lose its counts
  fetch "$ARCH/libc" "$ARCH/tools/llvm-instr"
  p=${1##*/}
  case $p in
    deps|llvm-*|suite) ;;
    *) fetch "$ARCH/tools/deps" ;;  # which they link
  esac
  rm -rf "${O:?}/$ARCH/pgo/parts"
  case $p in
    suite) sh "$ROOT/pgo.sh" suite $(sh "$ROOT/pgo.sh" list parts) ;;
    *) sh "$ROOT/pgo.sh" tools "$p" ;;
  esac
  rm -rf "${O:?}/$1"
  mkdir -p "$O/$1"
  cp "$O/$ARCH/pgo/parts/"*.profdata.xz "$O/$1/"
  store "$1"
}

# check <arch>/check/<repro|selfcheck>: build llvm again, with the LLVM that built it (repro) or
# with itself (selfcheck), and compare every file with the stored output's. Nothing is stored
check() {
  local c d
  keys
  c=${1##*/}
  fetch "$ARCH/libc" "$ARCH/pgo/profile" "$ARCH/tools/llvm" $(boot)
  if [ "$c" = selfcheck ]; then
    LLVM_BUILDER=$O/$ARCH/tools/llvm LLVM_CHECK=$c sh "$ROOT/tools/llvm.sh"
  else
    LLVM_CHECK=$c sh "$ROOT/tools/llvm.sh"
  fi
  for d in llvm "llvm-$c"; do
    (cd "$O/$ARCH/tools/$d" && find . -type f ! -name '.*' | sort | xargs sha256sum) >"$O/$d.sums"
  done
  if ! diff "$O/llvm.sums" "$O/llvm-$c.sums"; then
    echo "ci.sh: $c: llvm built again differs from the stored one," \
      "build-cache/$(cat "$O/plan/$ARCH/tools/llvm/.key")" >&2
    exit 1
  fi
  log "$c: llvm built again is identical, file for file ($(wc -l <"$O/llvm.sums") files)"
}

case ${1:-} in
  plan) plan ;;
  build) build "$2" ;;
  package) package "$2" ;;
  early) early "$2" ;;
  compress) compress "$2" ;;
  release) release ;;
  mirror) mirror ;;
  prune) prune ;;
  train) train "$2" ;;
  check) check "$2" ;;
  warm-put) warm_put "$2" "$3" ;;
  *) echo "usage: $0 plan | build|train|check|package|early|compress <output> | warm-put <output> <status> |" \
       "release | mirror | prune" >&2
     exit 2 ;;
esac
if [ -n "${WARNED:-}" ]; then
  exit 3
fi
