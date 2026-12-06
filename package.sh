#!/bin/sh
# Package libc and tool outputs as fat APEs or native APEs (--native), with both compilers or one
# (--flavor full, the default; gcc; clang).
ROOT=$(cd "$(dirname "$0")" && pwd)
. "$ROOT/lib.sh"
. "$ROOT/dist/integration.sh"

smoke_posix() (
  log "POSIX userland smoke test ($ARCH)"
  t=$(mktemp -d)
  trap 'rm -rf "$t"' EXIT
  cd "$t" || exit
  # shellcheck disable=SC2016
  "$OUT/posix/bin/sh" -ec '
    root=$1
    PATH=$root/posix/bin
    export PATH

    printf "hello\n" >before
    mv before after
    [ "$(ls after)" = after ]
    [ "$(sed s/hello/world/ after | grep -x world)" = world ]
    [ "$(awk "{ print \$1 }" after)" = hello ]
    [ "$(find . -name after | xargs cat)" = hello ]
    printf "world\n" >expected
    diff -u after expected >change || [ "$?" -eq 1 ]
    patch -s after <change
    cmp after expected
    gzip -c after >after.gz
    [ "$(zcat after.gz)" = world ]
    xz -c after >after.xz
    [ "$(xzcat after.xz)" = world ]
    unset MAGIC
    [ "$(HOME=$PWD file -b --mime-type after.gz)" = application/gzip ]

    # Invoke each driver with no host commands on PATH. The per-architecture
    # driver is a program. The fat driver is a script that uses the shipped mv.
    PATH=/nonexistent
    printf "int main(void) { return 0; }\n" >hello.c
    "$root/bin/$2-unknown-cosmo-cc" -o single.exe hello.c
    [ -s single.exe.dbg ]
    ./single.exe
    "$root/posix/bin/sh" "$root/bin/fatcosmocc" -o hello.exe hello.c
    [ -s hello.exe.com.dbg ]
    [ -s hello.exe.aarch64.elf ]
    ./hello.exe

    # An orphan section after .data can leave the PE image short.
    printf "__attribute__((section(\"mysec\"), used)) int tab[1] = {1};\n" >orphan.c
    printf "int main(void) { return tab[0] - 1; }\n" >>orphan.c
    "$root/bin/x86_64-unknown-cosmo-cc" -o orphan-x86_64.exe orphan.c
    "$root/posix/bin/sh" "$root/bin/fatcosmocc" -o orphan.exe orphan.c
    ./orphan.exe
    "$root/bin/pecheck" hello.exe orphan-x86_64.exe orphan.exe
  ' smoke "$OUT" "$ARCH"
)

# Test the embedded CMake CA bundle and overrides via SSL_CERT_FILE and SSL_CERT_DIR.
cmake_https() (
  log "CMake HTTPS downloads ($ARCH)"
  t=$(mktemp -d)
  trap 'rm -rf "$t"' EXIT
  cd "$t" || exit
  cat >dl.cmake <<'EOF'
file(DOWNLOAD https://github.com/ "${CMAKE_CURRENT_LIST_DIR}/index.html" STATUS st)
list(GET st 0 code)
if(NOT code EQUAL 0)
  message(FATAL_ERROR "download failed: ${st}")
endif()
EOF
  mkdir certs
  : >empty.pem
  env -u SSL_CERT_FILE -u SSL_CERT_DIR "$OUT/bin/cmake" -P dl.cmake
  env -u SSL_CERT_FILE SSL_CERT_DIR="$t/certs" "$OUT/bin/cmake" -P dl.cmake
  if env -u SSL_CERT_DIR SSL_CERT_FILE="$t/empty.pem" "$OUT/bin/cmake" -P dl.cmake 2>/dev/null; then
    echo "package: cmake ignores SSL_CERT_FILE" >&2
    exit 1
  fi
)

# tracing: one program of each kind (built by tools/*.sh, cosmo's own tools from libc.sh, the
# posix userland, cosmocc-env.exe) logs its system calls with --strace: the normal libc. (The
# tools have no --ftrace: no patchable function entries, lib.sh.)
tracing() (
  log "--strace ($ARCH)"
  t=$(mktemp -d)
  trap 'rm -rf "$t"' EXIT
  set -- "bin/cmake --version" "bin/ninja --version" "bin/make --version" "bin/git --version" \
    "bin/python --version" "bin/bash --version" "bin/apelink -h" "bin/zipobj -h" \
    "posix/bin/sh -c :" "bin/cosmocc-env.exe check"
  [ "$flavor" = gcc ] || set -- "$@" "bin/clang-format --version" "bin/clang --version"
  [ "$flavor" = clang ] || set -- "$@" "bin/$ARCH-linux-cosmo-gcc --version"
  for p; do
    set -- $p
    name=$1
    shift
    "$OUT/$name" --strace "$@" >"$t/strace" 2>&1 || true
    # kprintf colours its output even into a file
    if ! tr -d '\033' <"$t/strace" | grep -qE '^ *SYS '; then
      echo "package: $name --strace logs no system calls" >&2
      exit 1
    fi
    echo "ok: $name"
  done
)

# is_pe <file>: does an MZ header point to a PE header (an x86_64 slice)?
is_pe() {
  local pe
  [ "$(head -c2 "$1")" = MZ ] || return 1
  pe=$(od -An -tu4 -j60 -N4 "$1" | tr -d ' ')
  [ -n "$pe" ] && [ "$(od -An -c -j"$pe" -N4 "$1" | tr -d ' ')" = 'PE\0\0' ]
}

# check_pe <dir>: pecheck every PE image in <dir>. Among other things, each section's raw
# data must lie inside the file: Windows refuses a shorter one.
check_pe() (
  log "PE images ($1)"
  find "$1" -type f -perm -u+x | sort | while read -r f; do
    if is_pe "$f"; then
      "$OUT/bin/pecheck" "$f"
    fi
  done
)

# driver_test <toolchain>: tests/driver.sh, from a toolchain path with a space in it
driver_test() {
  local spaced
  log "per-architecture driver test ($ARCH)"
  spaced="${1%/*}/cosmocc driver test"
  rm -rf "$spaced"
  mv "$1" "$spaced"
  if ! sh "$ROOT/tests/driver.sh" "$spaced"; then
    mv "$spaced" "$1"
    exit 1
  fi
  mv "$spaced" "$1"
}

# install_aliases: create the manifest's aliases in $OUT, as the installer does
install_aliases() {
  "$OUT/bin/ape-$ARCH.elf" "$OUT/bin/cosmocc-env.exe" install --no-home-loader
  "$OUT/bin/ape-$ARCH.elf" "$OUT/bin/cosmocc-env.exe" check
}

# python_library: move the Python job's library into bin/python's zip, where the interpreter finds
# it as /zip/lib/python3.15. Run it after apelink. In a fat package the library has
# both slices' _sysconfigdata modules; the rest is the same. The library zip starts with the
# executable's own entries (the libc's time zone data, .cosmo, the symbol tables), and replaces
# the executable's zip: one zip, whose central directory zipcopy writes at the end.
python_library() {
  [ -d "$OUT/lib/python3.15" ] || return 0
  rm -f "$O/python-lib.zip"
  "$LIBC/bin/zipcopy" "$OUT/bin/python" "$O/python-lib.zip"
  python3 -I - "$OUT" "$O/python-lib.zip" <<'EOF'
import os, stat, sys, zipfile
root, out = sys.argv[1], sys.argv[2]
# stored, as apelink -0 stores the program's own assets: the archive's compressor gets them raw
with zipfile.ZipFile(out, "a", zipfile.ZIP_STORED) as z:
    for directory, dirs, files in os.walk(os.path.join(root, "lib", "python3.15")):
        dirs.sort()
        prefix = os.path.relpath(directory, root)
        # getpath checks the empty lib-dynload with isdir(). The fixed date, as for the files: the
        # directory's own time, the packaging time, made every packaging a different release
        info = zipfile.ZipInfo(prefix + "/", (1980, 1, 1, 0, 0, 0))
        info.external_attr = (stat.S_IFDIR | 0o755) << 16 | 0x10  # 0x10: MS-DOS directory
        z.writestr(info, b"", zipfile.ZIP_STORED)
        for name in sorted(files):
            info = zipfile.ZipInfo(os.path.join(prefix, name), (1980, 1, 1, 0, 0, 0))
            info.external_attr = (stat.S_IFREG | 0o644) << 16  # /zip reports this mode
            with open(os.path.join(directory, name), "rb") as f:
                z.writestr(info, f.read(), zipfile.ZIP_STORED)
EOF
  # Remove the old zip before appending the merged one. Replace the executable
  # atomically so older macOS loaders do not reuse a stale code signature.
  python3 -I -c '
import os, shutil, sys, zipfile
p = sys.argv[1]
with zipfile.ZipFile(p) as z:
    start = min(i.header_offset for i in z.infolist())
with open(p, "rb") as f, open(p + ".cut-tmp", "wb") as out:
    out.write(f.read(start))
shutil.copymode(p, p + ".cut-tmp")
os.replace(p + ".cut-tmp", p)
' "$OUT/bin/python"
  "$LIBC/bin/zipcopy" "$O/python-lib.zip" "$OUT/bin/python"
  rm -rf "$OUT/lib/python3.15" "$O/python-lib.zip"
}

# content_hash <directory>: a hash of <directory>/cosmocc without BUILD_INFO: every path, its
# type and mode, and each file's bytes. The archive is deterministic, given this tree, the tar
# and the xz. ci.sh release also hashes the unpacked archive, which must give the same.
content_hash() {
  python3 -I - "$1" <<'EOF'
import hashlib, os, stat, sys
root = sys.argv[1]
h = hashlib.sha256()
for d, dirs, files in os.walk(os.path.join(root, "cosmocc")):
    dirs.sort()
    for name in sorted(dirs + files):
        path = os.path.join(d, name)
        rel = os.path.relpath(path, root)
        if rel == os.path.join("cosmocc", "BUILD_INFO"):
            continue
        st = os.lstat(path)
        h.update(b"%s\0%o\0" % (rel.encode(), st.st_mode))
        if stat.S_ISREG(st.st_mode):
            with open(path, "rb") as f:
                h.update(hashlib.file_digest(f, "sha256").digest())
print(h.hexdigest())
EOF
}

variant=fat
flavor=full
EARLY_KIND=
EARLY_ARCH=
if [ "${1:-}" = --flavor ]; then
  flavor=${2:-}
  shift 2
  case $flavor in
    full|gcc|clang) ;;
    *) echo "package: --flavor full, gcc or clang" >&2; exit 2 ;;
  esac
fi
case "${1:-}" in
  --content-hash)
    content_hash "$(cd "$2" && pwd)"
    exit
    ;;
  --smoke-test)
    OUT=$(cd "$2" && pwd)
    install_aliases
    # the package's flavor, from its compilers
    if [ -e "$OUT/bin/x86_64-linux-cosmo-gcc" ]; then
      flavor=gcc
      [ ! -e "$OUT/bin/clang" ] || flavor=full
    else
      flavor=clang
    fi
    smoke_posix
    driver_test "$OUT"
    sh "$ROOT/tests/abi.sh" "$OUT"
    sh "$ROOT/tests/cosmopolitan/bundle.sh" "$OUT"
    "$OUT/bin/cmake" -P "$ROOT/tests/cmake/child.cmake"
    sh "$ROOT/tests/python/bundle.sh" "$OUT"
    cmake_https
    tracing
    exit
    ;;
  --early)
    EARLY_KIND=$2 EARLY_ARCH=$3
    flavor=full
    case $EARLY_KIND in libc|deps|gcc|llvm|userspace) ;; *) exit 2 ;; esac
    case $EARLY_ARCH in amd64|arm64) variant=native ;; fat) variant=fat ;; *) exit 2 ;; esac
    case $EARLY_KIND:$EARLY_ARCH in libc:fat|deps:fat) exit 2 ;; esac
    case $EARLY_ARCH:$ARCH in amd64:x86_64|arm64:aarch64|fat:aarch64) ;; *) exit 2 ;; esac
    ;;
  --native) variant=native ;;
  '') ;;
  *) echo "usage: $0 [--flavor full|gcc|clang] [--native | --smoke-test <directory> |" \
       "--content-hash <directory> | --early <producer> <host>]" >&2
     exit 2 ;;
esac

OUT=$O/cosmocc
# Store zip entries so ZipOS can map them and xz can compress the package as a whole.
APELINK=$LIBC/bin/apelink
rm -rf "$OUT"

# The macOS APE loader, one universal Mach-O: the x86_64 libc's loader and the Apple Silicon one
# that the fork prebuilds from ape-m1.c (build/bootstrap/ape-arm64.macho), as the x86_64 libc
# builds it for ape.S (ape/ape-universal.S). Every APE installs this file as
# $TMPDIR/.ape-<version>, and the installer as bin/ape and ~/.ape-<version>. xnu runs the slice
# for the CPU, and Rosetta the x86_64 one in a process that it translates. One CPU's loader
# there would start every later APE on that CPU.
MACOS_LOADER=$O/x86_64/libc/bin/ape.macho
# the release publishes dist/ape-arm64.macho too: it must be the one in that loader
if [ "$EARLY_KIND" != libc ] && [ "$EARLY_KIND" != deps ] &&
    ! cmp -s "$ROOT/dist/ape-arm64.macho" "$O/x86_64/libc/bin/ape-arm64.macho"; then
  echo "package: dist/ape-arm64.macho isn't the pinned fork's build/bootstrap/ape-arm64.macho" >&2
  exit 1
fi

# merge <arch> <tree>: <arch>'s libc and tool outputs, those of the flavor (LLVM for clang, the
# GCC jobs for gcc), into <tree>
merge() {
  local t
  mkdir -p "$2"
  for t in "$O/$1/libc" "$O/$1"/tools/*; do
    # Early builds link exactly the component's own executable slices. They do not need
    # unrelated compilers, the other target's libraries, or the final bundle's aliases.
    case $EARLY_KIND:${t##*/} in
      :*|gcc:gcc-x86_64|gcc:gcc-aarch64|llvm:llvm) ;;
      userspace:gcc-*|userspace:llvm*) continue ;;
      userspace:*) ;;
      *) continue ;;
    esac
    case $flavor:${t##*/} in
      *:deps) merge_deps "$1" "$t" "$2"; continue ;;
      *:llvm-*|gcc:llvm|clang:gcc-*) continue ;;  # (llvm-*: a local O's other LLVMs)
    esac
    cp -a "$t/." "$2/"
  done
  [ -n "$EARLY_KIND" ] || arch_names "$2"
}

# merge_deps <arch> <deps output> <tree> [libraries]: the deps job's libraries, for programs to
# link (the drivers search <arch>-linux-cosmo/lib and include, pkgconf its lib/pkgconfig), with
# headers of their own architecture (ffitarget.h, OpenSSL's configuration.h), and .pc files that
# find their prefix from where they are; and the curl program, unless only the libraries
merge_deps() {
  local d f p
  d=$3/$1-linux-cosmo
  mkdir -p "$d/lib/pkgconfig" "$d/include" "$3/bin"
  cp -a "$2"/lib/*.a "$d/lib/"
  cp -a "$2/include/." "$d/include/"
  for f in "$2"/lib/pkgconfig/*.pc; do
    p=$(sed -n 's/^prefix=//p' "$f")
    # and without the build's other directories (curl's -L of the job's own libraries)
    sed -e "s|$p|\${pcfiledir}/../..|g" -e 's| -[LI]/[^ ]*||g' "$f" >"$d/lib/pkgconfig/${f##*/}"
    if grep -q "$p" "$d/lib/pkgconfig/${f##*/}"; then
      echo "package: ${f##*/} still names $p" >&2
      exit 1
    fi
  done
  [ "${4:-}" = libraries ] || cp -a "$2/bin/curl" "$3/bin/"
  mkdir -p "$3/share/licenses"
  cp -a "$2/share/licenses/." "$3/share/licenses/"
}

# arch_names <tree>: the per-architecture compiler and binutils names, <arch>-unknown-cosmo-*.
# With GCC, its compilers' (cc, c++: bundle.sh builds dist/cosmocross.c, which runs GCC) and
# binutils (whose ar and nm have GCC's LTO plugin built in), as the compiler that the names
# select is GCC; clang's compilers as -clang and -clang++ beside them. Without GCC, clang's
# compilers and the llvm binutils, which find their tool and target by name.
arch_names() (
  cd "$1"
  for a in x86_64 aarch64; do
    if [ "$flavor" = clang ]; then
      names="cc:clang c++:clang++ ar:llvm-ar ranlib:llvm-ranlib nm:llvm-nm objcopy:llvm-objcopy
        objdump:llvm-objdump readelf:llvm-readelf strip:llvm-strip addr2line:llvm-addr2line
        c++filt:llvm-cxxfilt size:llvm-size ld:ld.lld"
    else
      g=$a-linux-cosmo
      names="ar:$g-ar ranlib:$g-ranlib nm:$g-nm objcopy:$g-objcopy objdump:$g-objdump
        readelf:$g-readelf strip:$g-strip addr2line:$g-addr2line c++filt:$g-c++filt size:$g-size
        ld:$g-ld.bfd gcc-ar:$g-gcc-ar gcc-nm:$g-gcc-nm gcc-ranlib:$g-gcc-ranlib"
    fi
    [ "$flavor" = gcc ] || names="$names clang:clang clang++:clang++"
    for n in $names; do
      rm -f "bin/$a-unknown-cosmo-${n%%:*}"
      ln -s "${n#*:}" "bin/$a-unknown-cosmo-${n%%:*}"
    done
  done
)

# is_exe <file>: is it an ELF executable (not an object file or library)?
is_exe() {
  [ "$(head -c4 "$1")" = "$(printf '\177ELF')" ] &&
    [ "$(od -An -tu2 -j16 -N2 "$1" | tr -d ' ')" = 2 ]
}

# is_slice <file>: an executable to join into a fat APE? (the APE loaders ship as they are)
is_slice() {
  case $1 in
    */bin/ape-*) return 1 ;;
  esac
  [ ! -L "$1" ] && is_exe "$1"
}

# Keep the stored symbol tables for --ftrace and backtraces. They are
# the archive compressor's to compress; the installers deflate them on the machine
# (dist/recompress.c). The fat package also collects them into
# symtabs.tar.xz, as symtabs/<file>/symtab.{amd64,arm64}, as when executables shipped without
# them (-s). The native packages link the same slices, so the archive covers their executables
# too.
SYMTABS=$O/symtabs

# save_symtabs <ape> <file>: save the .symtab.<arch> zip assets of <ape>, the APE of <file>
save_symtabs() {
  python3 -I -c '
import os, sys, zipfile
ape, out = sys.argv[1], sys.argv[2]
try:
    z = zipfile.ZipFile(ape)
except zipfile.BadZipFile:
    sys.exit()  # a program without the zip file system has no zip
with z:
    for arch in ("amd64", "arm64"):
        try:
            data = z.read(".symtab." + arch)
        except KeyError:
            continue  # apelink adds them only to programs that link the zip file system
        os.makedirs(out, exist_ok=True)
        with open(os.path.join(out, "symtab." + arch), "wb") as f:
            f.write(data)
' "$1" "$SYMTABS/$2"
}

# fat_or_copy <file>: apelink both slices of an executable, copy anything else
fat_or_copy() {
  local x a name
  x=$O/x86_64/merged/$1
  a=$O/aarch64/merged/$1
  mkdir -p "$OUT/${1%/*}"

  if ! is_slice "$a"; then
    cp -a "$a" "$OUT/$1"
  elif [ -f "$x" ]; then
    echo "apelink $1"
    name=${1#./}
    set -- -V linux+mac+windows -l "$O/x86_64/libc/bin/ape-x86_64.elf" \
      -l "$O/aarch64/libc/bin/ape-aarch64.elf" -l "$MACOS_LOADER" \
      -W "$O/aarch64/libc/bin/ape-arm64.exe"
    # with the symbol tables, which symtabs.tar.xz also gets
    "$APELINK" -0 "$@" -o "$OUT/$name" "$x" "$a"
    if [ -z "$EARLY_KIND" ] && { [ -z "${PACKAGE_PARTS:-}" ] || [ "$flavor" = full ]; }; then
      save_symtabs "$OUT/$name" "$name"
    fi
  else
    echo "package: no x86_64 slice for $1" >&2
    exit 1
  fi
}

package_fat() {
  local a d f
  rm -rf "$SYMTABS"
  for a in x86_64 aarch64; do
    rm -rf "$O/$a/merged"
    merge "$a" "$O/$a/merged"
  done

  # every directory, since the file loops skip empty ones (e.g. Python's lib-dynload landmark)
  for a in aarch64 x86_64; do
    (cd "$O/$a/merged" && find . -type d)
  done | sort -u | while read -r d; do
    mkdir -p "$OUT/$d"
  done

  (cd "$O/aarch64/merged" && find . -type f -o -type l) | sort | while read -r f; do
    fat_or_copy "$f"
  done

  # files that exist only on the x86_64 side (e.g. its APE loaders) must not be slices
  (cd "$O/x86_64/merged" && find . -type f -o -type l) | sort | while read -r f; do
    if [ -e "$OUT/$f" ] || [ -L "$OUT/$f" ]; then
      continue
    fi
    if is_slice "$O/x86_64/merged/$f"; then
      echo "package: no aarch64 slice for $f" >&2
      exit 1
    fi
    mkdir -p "$OUT/${f%/*}"
    cp -a "$O/x86_64/merged/$f" "$OUT/$f"
  done
}

package_native() {
  local target f loaders
  merge "$ARCH" "$OUT"
  loaders=$OUT
  [ -z "$EARLY_KIND" ] || loaders=$LIBC
  # The complete package's compilers build for both targets. Add the opposite target's link inputs: its C library,
  # and the libraries that the fat package has too (zlib, OpenSSL, ...).
  if [ -z "$EARLY_KIND" ]; then
    target=$other-linux-cosmo
    mkdir -p "$OUT/$target/lib"
    cp -a "$O/$other/libc/$target/lib/." "$OUT/$target/lib/"
    merge_deps "$other" "$O/$other/tools/deps" "$OUT" libraries
    cp -a "$O/$other/libc/bin/ape-$other.elf" "$OUT/bin/"
  fi

  find "$OUT" -type f | sort | while read -r f; do
    if is_slice "$f"; then
      # Windows on ARM64 runs an AArch64 APE through the loader that -W makes its PE image
      if [ "$ARCH" = aarch64 ]; then
        set -- -V linux+mac+windows -l "$loaders/bin/ape-$ARCH.elf" -l "$MACOS_LOADER" \
          -W "$loaders/bin/ape-arm64.exe"
      else
        set -- -V linux+mac+windows -l "$loaders/bin/ape-$ARCH.elf" -l "$MACOS_LOADER"
      fi
      echo "apelink ${f#"$OUT"/}"
      "$APELINK" -0 "$@" -o "$f.ape-tmp" "$f"
      mv "$f.ape-tmp" "$f"
    fi
  done
}

# -fopenmp reads libgomp.spec for its link flags: none, since the C library has the OpenMP
# runtime (LLVM's, which answers GCC's GOMP_ calls too), and libgomp.a is an empty stand-in.
gcc_openmp_spec() {
  mkdir -p "$OUT/lib/gcc"
  : >"$OUT/lib/gcc/libgomp.spec"
}

# Make candidate payloads as soon as their own producers finish. Only exact final tar records
# will be used; final alias resolution and compiler-dependent files remain in the tested package.
if [ -n "$EARLY_KIND" ]; then
  mkdir -p "$OUT"
  case $EARLY_KIND in
    libc)
      cp -a "$LIBC/include" "$LIBC/$ARCH-linux-cosmo" "$OUT/"
      ;;
    deps)
      merge_deps "$ARCH" "$O/$ARCH/tools/deps" "$OUT" libraries
      ;;
    *)
      if [ "$variant" = fat ]; then
        package_fat
      else
        case $ARCH in x86_64) other=aarch64 ;; aarch64) other=x86_64 ;; esac
        package_native
      fi
      case $EARLY_KIND in
        userspace)
          python_library
          # Exclude names final integration removes or replaces, before
          # canonicalizing aliases. Otherwise obsolete records reject a whole block.
          drop_early_aliases "$OUT"
          ;;
        gcc) gcc_openmp_spec ;;
      esac
      # Links are never archived. The full layout pass resolves aliases across components;
      # partial layout only canonicalizes equal regular executables within this component.
      sh "$ROOT/dist/layout.sh" "$OUT" --payload-only
      ;;
  esac
  rm -f "$OUT/.key"
  find "$OUT" -type l -delete
  tar -C "$O" --format=gnu --sort=name --owner=0 --group=0 --numeric-owner --mtime=@0 \
    --hard-dereference -cf "$O/early.tar" cosmocc
  exit
fi

# cosmocc[-<flavor>][-<arch>].tar.xz: the full flavor has no name of its own
f=-$flavor
[ "$flavor" != full ] || f=
archive=cosmocc$f.tar.xz
filters="--x86 --arm64"
if [ "$variant" = native ]; then
  case "$ARCH" in
    x86_64) archive=cosmocc$f-amd64.tar.xz; filters=--x86; other=aarch64 ;;
    aarch64) archive=cosmocc$f-arm64.tar.xz; filters=--arm64; other=x86_64 ;;
    *) echo "package: unsupported architecture $ARCH" >&2; exit 1 ;;
  esac
  package_native
else
  package_fat
fi

rm -f "$OUT/.key"
[ "$flavor" = gcc ] || clang_intrinsics "$OUT"
[ "$flavor" = clang ] || gcc_openmp_spec
python_library
python3 -I "$ROOT/dist/readme.py" "$OUT/README.md" "$flavor" "$ROOT/sources.txt"
cp "$MACOS_LOADER" "$OUT/bin/ape.macho"
chmod 755 "$OUT/bin/ape.macho"

# The installer program, the activation scripts and the alias manifest. The archive holds
# regular files only: the installer creates the aliases (dist/layout.sh).
cpus="x86_64 aarch64"
[ "$variant" != native ] || cpus=$ARCH
sh "$ROOT/dist/bundle.sh" "$OUT" "$flavor" "$cpus"

# The package's contents, without BUILD_INFO (content_hash). ci.sh release compares them with the
# latest release's, so that packages that differ only in BUILD_INFO publish nothing.
content_hash "$O" >"$O/$archive.content"

# BUILD_INFO (ci.sh package): the release that the package is, the commit and pipeline that
# built it, and the tool versions. cosmocc's own README.md is the drivers' --help. A local
# package.sh writes none.
if [ -n "${BUILD_INFO:-}" ]; then
  cp "$BUILD_INFO" "$OUT/BUILD_INFO"
fi

# Test the package before compressing it, which takes minutes (one xz thread): a copy, as
# installed, with its aliases, and whatever the tests write into it. The archive is the tree as it
# was, once the copy passed.
PKG=$OUT
OUT=$O/test/cosmocc
rm -rf "$O/test"
mkdir -p "$O/test"
cp -a "$PKG" "$OUT"
install_aliases
check_pe "$OUT"
smoke_posix
driver_test "$OUT"
sh "$ROOT/tests/abi.sh" "$OUT"
sh "$ROOT/tests/cosmopolitan/bundle.sh" "$OUT"
"$OUT/bin/cmake" -P "$ROOT/tests/cmake/child.cmake"
sh "$ROOT/tests/python/bundle.sh" "$OUT"

# Exercise LTO, PGO, and HTTPS with the packaged tools.
log "smoke test"
t=$(mktemp -d)
tools="make ninja ccache cmake git bash bsdtar"
[ "$flavor" = gcc ] || tools="$tools clang-format clang"
[ "$flavor" = clang ] || tools="$tools $ARCH-linux-cosmo-gcc"
for x in $tools; do
  "$OUT/bin/$x" --version | head -1
done
printf '#include <stdio.h>\nint main(void) { puts("hello from an APE"); }\n' >"$t/hello.c"
"$OUT/bin/fatcosmocc" -Os -flto -o "$t/hello" "$t/hello.c"
is_ape "$t/hello"
"$t/hello"
# PGO with clang: the fat program links both targets' profile runtimes (compiler-rt), and this
# runner's slice writes the profile that llvm-profdata indexes for clang
clang=$ARCH-unknown-cosmo-cc
[ "$flavor" != full ] || clang=$ARCH-unknown-cosmo-clang
[ "$flavor" = gcc ] || (
  cd "$t"
  m=
  [ "$flavor" != full ] || m=-mclang
  "$OUT/bin/fatcosmocc" $m -O2 -fprofile-generate -o hello-pgo hello.c
  LLVM_PROFILE_FILE=hello.profraw ./hello-pgo
  "$OUT/bin/llvm-profdata" merge -o hello.profdata hello.profraw
  "$OUT/bin/$clang" -O2 -fprofile-use=hello.profdata \
    -Werror=profile-instr-out-of-date -Werror=profile-instr-missing -c hello.c
  # source-based coverage, and its report (llvm-cov and llvm-profdata in one program)
  "$OUT/bin/$clang" -fprofile-instr-generate -fcoverage-mapping -o hello-cov.com hello.c
  LLVM_PROFILE_FILE=hello-cov.profraw ./hello-cov.com
  "$OUT/bin/llvm-profdata" merge -o hello-cov.profdata hello-cov.profraw
  "$OUT/bin/llvm-cov" report -instr-profile=hello-cov.profdata hello-cov.com.dbg
)
# PGO with GCC: GCC's profiling runtime (libgcov, which its driver links), the counts that the
# program writes beside its object, and a compile that uses them
[ "$flavor" = clang ] || (
  cd "$t"
  gcc=$OUT/bin/$ARCH-unknown-cosmo-cc
  "$gcc" -O2 -fprofile-generate -c -o hello-gcc.o hello.c
  "$gcc" -O2 -fprofile-generate -o hello-gcc.com hello-gcc.o
  ./hello-gcc.com
  [ -s hello-gcc.gcda ]
  "$gcc" -O2 -fprofile-use -Werror=missing-profile -c -o hello-gcc.o hello.c
)
"$OUT/bin/git" ls-remote https://github.com/git/git HEAD
# git's Nettle uses the CPU's AES where Linux lists it (patches/nettle/0001)
if [ "$ARCH" = aarch64 ] && grep -qw aes /proc/cpuinfo 2>/dev/null; then
  NETTLE_FAT_VERBOSE=1 "$OUT/bin/git" ls-remote https://github.com/git/git HEAD 2>&1 >/dev/null |
    grep -q 'cpu features: aes ' || { echo "git: Nettle finds no AES instructions" >&2; exit 1; }
fi
rm -rf "$t"
cmake_https
tracing
rm -rf "$O/test"
OUT=$PKG

# CI hands the exact tested tar records to independent compression jobs. Keep the local
# package.sh interface (a complete archive) unchanged.
if [ -n "${PACKAGE_PARTS:-}" ]; then
  tar -C "$O" --format=gnu --sort=name --owner=0 --group=0 --numeric-owner --mtime=@0 \
    -cf "$O/$archive.tar" cosmocc
  python3 -I "$ROOT/dist/package-parts.py" split "$O/$archive.tar" "$PACKAGE_VARIANT" "$PACKAGE_PARTS"
  rm "$O/$archive.tar"
else
  # BCJ filters for the architectures' code (about 7% smaller), one thread and a 256 MiB
  # dictionary to reach repeats between programs and the libc's modes. About 2.7 GB to
  # compress and 264 MB to decompress. Don't impose a memory limit that shrinks the dictionary.
  export XZ_OPT="-T1 $filters --lzma2=preset=9,dict=256MiB"
  tar -C "$O" --sort=name --owner=0 --group=0 --numeric-owner --mtime=@0 -cJf "$O/$archive" cosmocc
  if tar -tvf "$O/$archive" | grep '^[hl]'; then
    echo "package: the archive holds links" >&2
    exit 1
  fi
fi

# The symbol tables of the programs that the package still has. They are not code: no BCJ filter.
# One xz block (-T1), with one window over all the tables, e.g. a program's two slices; the
# zip assets were each DEFLATE-compressed on their own.
if [ "$variant" = fat ] && { [ -z "${PACKAGE_PARTS:-}" ] || [ "$flavor" = full ]; }; then
  find "$SYMTABS" -type f -name 'symtab.*' | while read -r f; do
    d=${f%/*}
    if [ ! -f "$OUT/${d#"$SYMTABS"/}" ]; then
      rm -f "$f"
    fi
  done
  find "$SYMTABS" -depth -type d -empty -delete
  for a in amd64 arm64; do
    if [ ! -f "$SYMTABS/bin/cmake/symtab.$a" ]; then
      echo "package: no $a symbol table for bin/cmake" >&2
      exit 1
    fi
  done
  XZ_OPT="-T1 --lzma2=preset=9e" tar -C "$O" --sort=name --owner=0 --group=0 --numeric-owner \
    --mtime=@0 -cJf "$O/symtabs.tar.xz" symtabs
fi


if [ "$variant" = fat ] && { [ -z "${PACKAGE_PARTS:-}" ] || [ "$flavor" = full ]; }; then
  cp "$OUT/bin/bsdtar" "$O/bsdtar"
  ls -l "$O/symtabs.tar.xz"
fi
[ -n "${PACKAGE_PARTS:-}" ] || ls -l "$O/$archive"
