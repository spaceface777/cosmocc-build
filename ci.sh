#!/bin/sh
# CI driver (.gitlab-ci.yml). Each job output is stored once, in this project's generic package
# registry as build-cache/<key>/<output>.tar.xz, where <key> is the output's .key (lib.sh). Keys
# depend only on the repository, so the plan job computes all of them first. It then starts a
# child pipeline with only the jobs whose outputs are missing. If every output is stored, the
# child pipeline has one placeholder job: GitLab refuses an empty one.
#
# Outputs are named by their path under o/, and their jobs by jobname:
#   <arch>/libc, <arch>/tools/<tool>  libc.sh and tools/<tool>.sh (arch x86_64 or aarch64), in
#                                     jobs libc-amd64 and tool-amd64: [<tool>] (or arm64)
#   pkg/amd64, pkg/arm64, pkg/fat     package.sh --native on each runner, and package.sh, in
#                                     jobs package-amd64, package-arm64 and package-fat
#   release                           the tag of the release that has these packages' files
# and, in the PGO pipeline (PIPELINE=pgo, pgo.sh):
#   <arch>/tools/llvm-instr           the instrumented LLVM, in job pgo-instr-<amd64|arm64>
#   <arch>/pgo/<part>                 one workload's counts (tools-<n>, or a suite part), in
#                                     jobs pgo-<amd64|arm64>: [<part>]: artifacts, not stored
#   <arch>/pgo/profile                their merged profile, in job pgo-merge-<amd64|arm64>
#   <arch>/tools/llvm-pgo             LLVM built with it, in job pgo-llvm-<amd64|arm64>
#
# Each package archive has a BUILD_INFO: the release's name, commit, pipeline and tool versions
# (notes). Its pipeline is the one that built the packages. A release whose contents, without
# BUILD_INFO, equal the latest release's publishes nothing.
#
#   ci.sh plan              write the child pipeline, o/child.yml
#   ci.sh build <output>    build a libc or a tool and store it
#   ci.sh package <output>  build a package from the stored libcs and tools, and store it
#   ci.sh release           smoke-test the fat package. With PUBLISH set, also publish all
#                           packages, unless the latest release has identical files.
#   ci.sh prune             delete old releases and stale build-cache entries
#   ci.sh pgo-train <output>  run one workload of the PGO pipeline (<arch>/pgo/<part>)
#   ci.sh pgo-merge <output>  merge its parts, and upload the profile (<arch>/pgo/profile)
#   ci.sh pgo-llvm <output>   build LLVM with that profile, and upload it (<arch>/tools/llvm-pgo)
ROOT=$(cd "$(dirname "$0")" && pwd)
. "$ROOT/lib.sh"

# Each runner takes 4 jobs at a time, in this order (LPT-scheduled), once its libc job is done.
TOOLS="llvm cmake git python coreutils bsdtar ccache findutils bash
  diffutils grep sed patch gzip gawk file xz make ninja dash picolibc"
KEEP_RELEASES=2  # prune deletes older releases and their packages, except the seed release
CACHE_DAYS=3     # prune keeps unused build-cache entries this long (branches, reverts)

API=$CI_API_V4_URL/projects/$CI_PROJECT_ID
PKG=$API/packages/generic
CACHE=$PKG/build-cache  # use a new name if the stored format changes

api() {  # api [curl option...] <url>: a GitLab API request with this job's token
  curl -fsS --retry 3 -H "JOB-TOKEN: $CI_JOB_TOKEN" "$@"
}

# jobname <output>: the name of <output>'s job. GitLab shows the jobs that differ only in a
# trailing [...] as one group, so each runner's tools form one group in the build stage.
jobname() {
  case $1 in
    x86_64/*) a=amd64 ;;
    aarch64/*) a=arm64 ;;
    pkg/*) echo "package-${1#pkg/}"; return ;;
    *) echo "$1"; return ;;
  esac
  case $1 in
    */libc) echo "libc-$a" ;;
    */tools/llvm-instr) echo "pgo-instr-$a" ;;
    */tools/llvm-pgo) echo "pgo-llvm-$a" ;;
    */tools/*) echo "tool-$a: [${1##*/}]" ;;
    */pgo/profile) echo "pgo-merge-$a" ;;
    */pgo/*) echo "pgo-$a: [${1##*/}]" ;;
  esac
}

runner() {  # runner <output>: the tag of the runner that runs <output>'s job
  case $1 in
    x86_64/*|pkg/amd64|pkg/fat) echo image-build ;;
    *) echo image-build-arm64 ;;
  esac
}

needs() {  # needs <tool>: the other tools whose outputs <tool>'s job builds with (its NEEDS)
  sed -n 's/^NEEDS="\(.*\)".*/\1/p' "$ROOT/tools/$1.sh"
}

inputs() {  # inputs pkg/<amd64|arm64|fat>: the outputs that the package is made from
  for a in x86_64 aarch64; do
    echo $a/libc  # a native package's other target's runtime, too
    case $1:$a in
      pkg/amd64:aarch64|pkg/arm64:x86_64) ;;
      *) for t in $TOOLS; do echo $a/tools/$t; done ;;
    esac
  done
}

# keys: write each output's .key without building anything. The libc and tool keys come from
# their own scripts (KEY_ONLY, lib.sh). A package's key covers package.sh, dist/, tests/ and the
# keys of its inputs. The release key is a hash of the three package keys.
keys() (
  # Planning stamps live separately from completed build outputs.
  export O="$O/plan"
  for a in x86_64 aarch64; do
    KEY_ONLY=1 ARCH=$a sh "$ROOT/libc.sh" >/dev/null
    for t in $TOOLS; do
      KEY_ONLY=1 ARCH=$a sh "$ROOT/tools/$t.sh" >/dev/null
    done
    KEY_ONLY=1 ARCH=$a sh "$ROOT/pgo.sh" instr >/dev/null  # llvm-instr
  done
  USES=
  for v in amd64 arm64 fat; do
    mkdir -p "$O/pkg/$v"
    key "$ROOT/package.sh" $(find "$ROOT/dist" "$ROOT/tests" -type f | sort) \
      $(for i in $(inputs pkg/$v); do echo "$O/$i/.key"; done) >"$O/pkg/$v/.key"
  done
  mkdir -p "$O/release"
  cat "$O"/pkg/*/.key | sha256sum | cut -d' ' -f1 >"$O/release/.key"
)

url() {  # url <output>: where the build cache stores <output>
  echo "$CACHE/$(cat "$O/plan/$1/.key")/$(echo "$1" | tr / -).tar.xz"
}

stored() {  # stored <output>: is <output> in the build cache?
  c=$(curl -sS --retry 3 -o /dev/null -w '%{http_code}' -I -H "JOB-TOKEN: $CI_JOB_TOKEN" "$(url "$1")")
  case $c in
    2??|3??) return 0 ;;
    404) return 1 ;;
    *) echo "ci.sh: HEAD $(url "$1"): HTTP $c" >&2; exit 1 ;;
  esac
}

fetch() {  # fetch <output>...: replace o/<output> with its stored copy
  for x; do
    log "fetch $x"
    u=$(url "$x")
    rm -rf "${O:?}/$x"
    mkdir -p "$O/$x"
    api -L -o "$O/fetch.tar.xz" "$u"
    tar -C "$O/$x" -xJf "$O/fetch.tar.xz"
    rm "$O/fetch.tar.xz"
  done
}

store() {  # store <output>: upload o/<output>, with its .key, to the build cache
  log "store $1"
  XZ_OPT=-T0 tar -C "$O/$1" -cJf "$O/store.tar.xz" .
  api -o /dev/null --upload-file "$O/store.tar.xz" "$(url "$1")"
  rm "$O/store.tar.xz"
}

# --- plan ---------------------------------------------------------------------------------------

planned() {  # planned <output>: is <output>'s job in the child pipeline?
  case $JOBS in
    *"|$1|"*) return 0 ;;
    *) return 1 ;;
  esac
}

# emit <output> <template> <output>...: add <output>'s job, which needs the jobs of those given
# outputs that are planned
emit() {
  x=$1 t=$2
  shift 2
  n=
  for d; do
    if planned "$d"; then
      n="$n${n:+, }\"$(jobname "$d")\""
    fi
  done
  printf '"%s":\n  extends: %s\n  tags: [%s]\n  needs: [%s]\n  variables: {OUTPUT: "%s"}\n' \
    "$(jobname "$x")" "$t" "$(runner "$x")" "$n" "$x" >>"$O/child.yml"
  JOBS="$JOBS|$x|"
}

want() {  # want <output> <template> <output>...: emit <output>'s job unless <output> is stored
  if ! stored "$1"; then
    emit "$@"
  fi
}

plan() {
  if [ "${PIPELINE:-}" = pgo ]; then
    pgo_plan
    return
  fi
  keys
  seed_release >/dev/null  # a pin that prune couldn't keep stops the pipeline here
  : >"$O/child.yml"
  JOBS=
  for a in x86_64 aarch64; do
    want $a/libc .libc
    for t in $TOOLS; do
      want $a/tools/$t .tool $a/libc $(for n in $(needs $t); do echo $a/tools/$n; done)
    done
  done
  # All three packages or none: each names the pipeline that built it in its BUILD_INFO, and a
  # release must not mix packages of two pipelines (one that stored some and then failed).
  all=
  for v in amd64 arm64 fat; do
    stored pkg/$v || all=1
  done
  if [ -n "$all" ]; then
    for v in amd64 arm64 fat; do
      emit pkg/$v .package $(inputs pkg/$v)
    done
  fi
  # The default branch publishes each new set of packages once. Other branches smoke-test
  # each new fat package.
  if [ "$CI_COMMIT_BRANCH" = "$CI_DEFAULT_BRANCH" ]; then
    want release .publish pkg/amd64 pkg/arm64 pkg/fat
    if [ -n "$JOBS" ]; then
      emit prune .prune release
    fi
  elif planned pkg/fat; then
    emit release .release pkg/fat
  fi
  if [ -z "$JOBS" ]; then
    emit "up to date" .up-to-date
  fi
  cat "$O/child.yml"
}

# --- jobs ---------------------------------------------------------------------------------------

build() {  # build <arch>/libc | <arch>/tools/<tool>, for this runner's architecture
  keys
  case $1 in
    "$ARCH"/libc) sh "$ROOT/libc.sh" ;;
    "$ARCH"/tools/llvm-instr)
      fetch "$ARCH/libc"
      sh "$ROOT/pgo.sh" instr
      ;;
    "$ARCH"/tools/*)
      fetch "$ARCH/libc" $(for n in $(needs "${1##*/}"); do echo "$ARCH/tools/$n"; done)
      sh "$ROOT/tools/${1##*/}.sh"
      ;;
    *) echo "ci.sh: cannot build $1 on $ARCH" >&2; exit 1 ;;
  esac
  store "$1"
}

# release_version: the release's tag, the same in every job of a pipeline: the day the parent
# pipeline started (UTC) and its number. This child pipeline has its own.
release_version() {
  d=${PARENT_PIPELINE_CREATED_AT%%T*}
  echo "$(echo "$d" | tr - .)-$PARENT_PIPELINE_IID"
}

package() {  # package pkg/<amd64|arm64|fat>
  v=${1#pkg/}
  keys
  fetch $(inputs "$1")
  # The archive's BUILD_INFO, and the hash of its other contents (package.sh), are kept beside
  # it as dot files, which are not release assets
  mkdir -p "$O/pkg/$v"
  { echo "# cosmocc $(release_version)"; echo; notes; } >"$O/pkg/$v/.build-info"
  export BUILD_INFO="$O/pkg/$v/.build-info"
  if [ "$v" = fat ]; then
    sh "$ROOT/package.sh"
    set -- cosmocc.tar.xz bsdtar symtabs.tar.xz
  else
    sh "$ROOT/package.sh" --native
    set -- "cosmocc-$v.tar.xz"
  fi
  mv "$O/$1.content" "$O/pkg/$v/.content"
  for f; do
    mv "$O/$f" "$O/pkg/$v/"
  done
  store "pkg/$v"
}

mark() {  # mark <tag>: record that release <tag> has the current packages' files
  mkdir -p "$O/release"
  echo "$1" >"$O/release/tag"
  store release
}

release() {
  keys
  fetch pkg/amd64 pkg/arm64 pkg/fat
  d=$O/publish
  rm -rf "$d"
  mkdir -p "$d"
  cp "$O"/pkg/*/* "$ROOT/dist/install.sh" "$ROOT/dist/install.ps1" "$ROOT/dist/ape-arm64.macho" "$d/"
  (cd "$d" && sha256sum -- *) >"$O/SHA256SUMS"
  mv "$O/SHA256SUMS" "$d/"

  # The packages name their release: the tag and the description come from their BUILD_INFO.
  r=$O/pkg/fat/.build-info
  for v in amd64 arm64; do
    if ! cmp -s "$r" "$O/pkg/$v/.build-info"; then
      echo "ci.sh: pkg/$v and pkg/fat name different releases:" >&2
      head -1 "$O/pkg/$v/.build-info" "$r" >&2
      exit 1
    fi
  done
  V=$(sed -n '1s/^# cosmocc //p' "$r")
  tail -n +3 "$r" >"$O/notes.md"

  # CONTENT: what the release has, without BUILD_INFO: each archive's content hash
  # (package.sh) and the other assets' sha256. If the latest release has the same, publish
  # nothing: packages built again differ from it only in BUILD_INFO.
  { for v in amd64 arm64 fat; do
      a=cosmocc-$v.tar.xz
      [ "$v" != fat ] || a=cosmocc.tar.xz
      printf '%s  %s (without BUILD_INFO)\n' "$(cat "$O/pkg/$v/.content")" "$a"
    done
    (cd "$d" && sha256sum -- symtabs.tar.xz bsdtar ape-arm64.macho install.sh install.ps1)
  } >"$O/CONTENT"
  if [ -n "${PUBLISH:-}" ]; then
    latest=$(api -L "$API/releases/permalink/latest" 2>/dev/null |
      sed -n 's/.*"tag_name": *"\([^"]*\)".*/\1/p')
    if [ -n "$latest" ] &&
       api -L "$PKG/cosmocc/$latest/CONTENT" 2>/dev/null | cmp -s - "$O/CONTENT"; then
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
  if [ "$(sh "$ROOT/package.sh" --content-hash "$O")" != "$(cat "$O/pkg/fat/.content")" ]; then
    echo "ci.sh: cosmocc.tar.xz unpacks to other contents than package.sh hashed" >&2
    exit 1
  fi
  sh "$ROOT/package.sh" --smoke-test "$O/cosmocc"
  if [ -z "${PUBLISH:-}" ]; then
    return
  fi

  set -- cosmocc.tar.xz cosmocc-amd64.tar.xz cosmocc-arm64.tar.xz symtabs.tar.xz bsdtar \
    ape-arm64.macho install.sh install.ps1 SHA256SUMS
  for f; do
    api -o /dev/null --upload-file "$d/$f" "$PKG/cosmocc/$V/$f"
  done
  # for the next release's comparison; stored with the assets, but not one of them
  api -o /dev/null --upload-file "$O/CONTENT" "$PKG/cosmocc/$V/CONTENT"
  python3 -I - "$V" "$PKG/cosmocc/$V" "$O/notes.md" "$@" >"$O/release.json" <<'EOF'
import json, os, sys
tag, url, notes, assets = sys.argv[1], sys.argv[2], sys.argv[3], sys.argv[4:]
# direct_asset_path: each asset is also at .../-/releases/permalink/latest/downloads/<name>
links = [{"name": f, "url": f"{url}/{f}", "link_type": "package", "direct_asset_path": f"/{f}"}
         for f in assets]
with open(notes) as f:
    description = f.read()
json.dump({"tag_name": tag, "ref": os.environ["CI_COMMIT_SHA"], "name": f"cosmocc {tag} (pre-release)",
           "description": description, "assets": {"links": links}}, sys.stdout)
EOF
  api -o /dev/null -H "Content-Type: application/json" --data-binary @"$O/release.json" "$API/releases"
  mark "$V"
}

version() {  # version <source>: the version in its sources.txt URL
  set -- $(grep "^$1 " "$ROOT/sources.txt")
  echo "${2##*/}" | sed -E 's/(\.src)?\.(tar\.[a-z0-9]+|zip)$//; s/.*[^0-9.]//'
}

# notes: the release description, in GitLab Markdown, also in each package's BUILD_INFO. A commit
# hash as a link target and a link relative to the repository (-/blob/<ref>/) both resolve in
# whichever project has the release; in BUILD_INFO they are only text.
notes() {
  title=$(printf '%s' "$CI_COMMIT_TITLE" | sed 's/[][\\]/\\&/g')
  pipeline=$PARENT_PIPELINE_ID
  cosmo=$(grep '^cosmopolitan ' "$ROOT/sources.txt" | sed 's|.*/archive/\([0-9a-f]*\)\..*|\1|')
  cat <<EOF
Built from commit [$CI_COMMIT_SHORT_SHA: $title]($CI_COMMIT_SHA) by pipeline [#$pipeline](../../pipelines/$pipeline).

| tool | version |
|---|---|
| Cosmopolitan libc | [\`$(echo "$cosmo" | cut -c1-9)\`](https://github.com/jart/cosmopolitan/commit/$cosmo) |
| LLVM | $(version llvm) |
| CMake | $(version cmake) |
| Ninja | $(version ninja) |
| GNU Make | $(version make) |
| Git | $(version git) |
| Python | $(version python) |
EOF
}

pages() {  # pages <url>: every page of a GitLab list, as a stream of JSON arrays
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
  r=$(sed -n 's|^seed-[a-z0-9_]* .*/packages/generic/cosmocc/\([^/]*\)/.*|\1|p' "$ROOT/sources.txt" |
    sort -u)
  if [ -z "$r" ] || [ "$(echo "$r" | wc -l)" -ne 1 ]; then
    echo "ci.sh: sources.txt must pin one seed release, not: $r" >&2
    exit 1
  fi
  echo "$r"
}

# prune: keep the latest $KEEP_RELEASES releases, the seed release, and their cosmocc package
# versions. Keep each build-cache entry that the current keys use or that is younger than
# $CACHE_DAYS days.
prune() {
  keys
  seed=$(seed_release)
  find "$O" -name .key -exec cat {} + | sort -u >"$O/current"
  pages "$API/releases?per_page=100" | jq -r '.[].tag_name' >"$O/tags"
  { head -n "$KEEP_RELEASES" "$O/tags"; echo "$seed"; } >"$O/keep"
  tail -n +"$((KEEP_RELEASES + 1))" "$O/tags" | while read -r t; do
    [ "$t" != "$seed" ] || continue
    log "delete release $t"
    api -o /dev/null -X DELETE "$API/releases/$t"
  done

  cutoff=$(date -u -d "$CACHE_DAYS days ago" +%Y-%m-%dT%H:%M:%S)
  pages "$API/packages?package_type=generic&per_page=100" |
    jq -r --arg c "$cutoff" '.[] | [.id, .name, .version, .created_at < $c] | @tsv' >"$O/packages"
  while read -r id name version old; do
    case $name in
      cosmocc) ! grep -qxF "$version" "$O/keep" ;;
      build-cache) [ "$old" = true ] && ! grep -qxF "$version" "$O/current" ;;
      *) false ;;
    esac || continue
    log "delete $name $version"
    api -o /dev/null -X DELETE "$API/packages/$id"
  done <"$O/packages"
}

# --- the PGO pipeline ---------------------------------------------------------------------------
# Run by hand only, with the variable PIPELINE=pgo (on a web or API run; NOTES.md, "LLVM's PGO
# profile"): for each architecture, the instrumented LLVM (stored like any output, so a rerun
# reuses it), then the workloads in parallel, each keeping only its counts (pgo.sh), then their
# merge into the profile, then LLVM built with it. The profile and that LLVM are uploaded as
# llvm-profile/<version> and llvm-pgo/<version>.

PGO_TOOL_JOBS=4  # workload 1's tool jobs, split round robin (in $TOOLS' longest-first order)

pgo_tools() {  # pgo_tools <n>: the tool jobs of the workload-1 job tools-<n>
  i=0
  for t in $(sh "$ROOT/pgo.sh" list tools); do
    [ $((i % PGO_TOOL_JOBS + 1)) -ne "$1" ] || echo "$t"
    i=$((i + 1))
  done
}

pgo_plan() {
  keys
  : >"$O/child.yml"
  JOBS=
  for a in x86_64 aarch64; do
    want $a/libc .libc
    want $a/tools/llvm-instr .pgo-instr $a/libc
    parts=
    i=0
    while [ $i -lt $PGO_TOOL_JOBS ]; do
      i=$((i + 1))
      parts="$parts $a/pgo/tools-$i"
    done
    for p in $(sh "$ROOT/pgo.sh" list parts); do
      parts="$parts $a/pgo/$p"
    done
    for p in $parts; do
      emit $p .pgo-train $a/libc $a/tools/llvm-instr
    done
    emit $a/pgo/profile .pgo-merge $parts
    emit $a/tools/llvm-pgo .pgo-llvm $a/libc $a/pgo/profile
  done
  cat "$O/child.yml"
}

# pgo_version: the uploads' version, the same in every job of a pipeline: LLVM's version, the
# day the parent pipeline started (UTC) and its number
pgo_version() {
  d=${PARENT_PIPELINE_CREATED_AT%%T*}
  echo "$(version llvm)-$(echo "$d" | tr -d -)-$PARENT_PIPELINE_IID"
}

# upload <file> <package> <version>: upload <file> as <package>/<version>/<its name>, check the
# registry's SHA-256, then download it anonymously and check it again; print its URL
upload() {
  u=$PKG/$2/$3/${1##*/}
  sum=$(sha256sum "$1" | cut -d' ' -f1)
  log "upload $1 ($sum) to $u"
  api -o "$O/upload.json" --upload-file "$1" "$u?select=package_file"
  grep -q "\"file_sha256\":\"$sum\"" "$O/upload.json" || {
    echo "ci.sh: the registry has another SHA-256 for $u: $(cat "$O/upload.json")" >&2
    exit 1
  }
  curl -fsSL --retry 3 -o "$O/download" "$u"
  echo "$sum  $O/download" | sha256sum -c
  rm "$O/download"
}

pgo_train() {  # pgo_train <arch>/pgo/<part>
  keys
  fetch "$ARCH/libc" "$ARCH/tools/llvm-instr"
  p=${1##*/}
  case $p in
    tools-*) sh "$ROOT/pgo.sh" tools "$p" $(pgo_tools "${p#tools-}") ;;
    *) sh "$ROOT/pgo.sh" suite "$p" ;;
  esac
}

pgo_merge() {  # pgo_merge <arch>/pgo/profile: the parts are the workload jobs' artifacts
  sh "$ROOT/pgo.sh" merge
  f=$O/$ARCH/pgo/llvm-profile-$ARCH.profdata.xz
  upload "$f" llvm-profile "$(pgo_version)"
  log "sources.txt:"
  echo "llvm-profile-$ARCH $PKG/llvm-profile/$(pgo_version)/${f##*/} $(sha256sum "$f" | cut -d' ' -f1)"
}

pgo_llvm() {  # pgo_llvm <arch>/tools/llvm-pgo: the profile is the merge job's artifact
  keys
  fetch "$ARCH/libc"
  sh "$ROOT/pgo.sh" llvm
  f=$O/llvm-pgo-$ARCH.tar.xz
  XZ_OPT=-T0 tar -C "$O/$ARCH/tools/llvm-pgo" -cJf "$f" .
  upload "$f" llvm-pgo "$(pgo_version)"
}

case ${1:-} in
  plan) plan ;;
  build) build "$2" ;;
  package) package "$2" ;;
  release) release ;;
  prune) prune ;;
  pgo-train) pgo_train "$2" ;;
  pgo-merge) pgo_merge "$2" ;;
  pgo-llvm) pgo_llvm "$2" ;;
  *) echo "usage: $0 plan | build <output> | package <output> | release | prune |" \
    "pgo-train|pgo-merge|pgo-llvm <output>" >&2; exit 2 ;;
esac
