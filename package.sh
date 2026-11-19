#!/bin/sh
# Package seed and tool outputs as fat APEs or native APEs (--native).
ROOT=$(cd "$(dirname "$0")" && pwd)
. "$ROOT/lib.sh"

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
    "$root/posix/bin/sh" "$root/bin/cosmocc" -o hello.exe hello.c
    [ -s hello.exe.com.dbg ]
    [ -s hello.exe.aarch64.elf ]
    ./hello.exe

    # A section after .data made PE images shorter than their headers (NOTES.md).
    printf "__attribute__((section(\"mysec\"), used)) int tab[1] = {1};\n" >orphan.c
    printf "int main(void) { return tab[0] - 1; }\n" >>orphan.c
    "$root/bin/x86_64-unknown-cosmo-cc" -o orphan-x86_64.exe orphan.c
    "$root/posix/bin/sh" "$root/bin/cosmocc" -o orphan.exe orphan.c
    ./orphan.exe
    "$root/bin/pecheck" hello.exe orphan-x86_64.exe orphan.exe
  ' smoke "$OUT" "$ARCH"
)

# cmake_https: CMake's HTTPS downloads trust the CA bundle embedded in it, with SSL_CERT_FILE and
# SSL_CERT_DIR unset, from a directory without a CA bundle, and with an empty SSL_CERT_DIR;
# SSL_CERT_FILE still overrides it. Release 46's default was a path on the build machine
# (NOTES.md, "CMake's CA bundle").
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

# tracing: one program of each kind (built by tools/*.sh, cosmo's own tools from the seed, the
# posix userland, cosmocc-env.exe) logs its system calls with --strace, and with --ftrace its
# function calls, by name: the normal libc, patchable function entries and the embedded symbol
# table (NOTES.md, "Tools with --strace and --ftrace").
tracing() (
  log "--strace and --ftrace ($ARCH)"
  t=$(mktemp -d)
  trap 'rm -rf "$t"' EXIT
  for p in "bin/cmake --version" "bin/ninja --version" "bin/make --version" "bin/git --version" \
    "bin/python --version" "bin/bash --version" "bin/clang-format --version" \
    "bin/clang --version" "bin/apelink -h" "bin/zipobj -h" "posix/bin/sh -c :" \
    "bin/cosmocc-env.exe check"; do
    set -- $p
    name=$1
    shift
    "$OUT/$name" --strace "$@" >"$t/strace" 2>&1 || true
    "$OUT/$name" --ftrace "$@" >"$t/ftrace" 2>&1 || true
    # kprintf colours its output even into a file
    if ! tr -d '\033' <"$t/strace" | grep -qE '^ *SYS '; then
      echo "package: $name --strace logs no system calls" >&2
      exit 1
    fi
    if ! tr -d '\033' <"$t/ftrace" | grep -qE '^ *FUN .*[[:space:]]main$'; then
      echo "package: $name --ftrace does not show main by name" >&2
      exit 1
    fi
    echo "ok: $name"
  done
)

# is_pe <file>: does an MZ header point to a PE header (an x86_64 slice)?
is_pe() {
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
# it as /zip/lib/python3.15 (NOTES.md). Run it after apelink. In a fat package the library has
# both slices' _sysconfigdata modules; the rest is the same. zipcopy writes the copied zip's central
# directory over the executable's, so that zip starts with the executable's own entries: the
# libc's time zone data and .cosmo.
python_library() {
  [ -d "$OUT/lib/python3.15" ] || return 0
  rm -f "$O/python-lib.zip"
  "$SEED/bin/zipcopy" "$OUT/bin/python" "$O/python-lib.zip"
  python3 -I - "$OUT" "$O/python-lib.zip" <<'EOF'
import os, stat, sys, zipfile
root, out = sys.argv[1], sys.argv[2]
with zipfile.ZipFile(out, "a", zipfile.ZIP_DEFLATED, compresslevel=9) as z:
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
                z.writestr(info, f.read(), zipfile.ZIP_DEFLATED)
EOF
  "$SEED/bin/zipcopy" "$O/python-lib.zip" "$OUT/bin/python"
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
case "${1:-}" in
  --content-hash)
    content_hash "$(cd "$2" && pwd)"
    exit
    ;;
  --smoke-test)
    OUT=$(cd "$2" && pwd)
    install_aliases
    smoke_posix
    driver_test "$OUT"
    sh "$ROOT/tests/python.sh" "$OUT"
    cmake_https
    tracing
    exit
    ;;
  --native) variant=native ;;
  '') ;;
  *) echo "usage: $0 [--native | --smoke-test <directory> | --content-hash <directory>]" >&2
     exit 2 ;;
esac

OUT=$O/cosmocc
APELINK=$SEED/bin/apelink
rm -rf "$OUT"

merge() {
  mkdir -p "$2"
  for t in "$O/$1/seed" "$O/$1"/tools/*; do
    cp -a "$t/." "$2/"
  done
  without_gcc "$2" "$O/$1/seed/.stage1"
}

# without_gcc <tree> <stage1 list>: the seed's GCC and binutils build the libc and the tools, but
# the packages' compilers are LLVM's (tools/llvm.sh; NOTES.md, "Clang and lld instead of GCC and
# binutils"). Remove GCC and binutils, with their pages, and give the per-architecture names to
# clang and the llvm binutils, which find their tool and target by name.
without_gcc() (
  cd "$1"
  while read -r f; do
    rm -f "$f"
  done <"$2"
  rm -f .stage1 bin/*-linux-cosmo-* bin/cosmocross bin/tlscc ./*-linux-cosmo/lib/libgcov.a
  rm -rf lib/gcc lib/bfd-plugins libexec/gcc ./*-linux-cosmo/bin ./*-linux-cosmo/lib/ldscripts
  rm -f share/man/man1/*-linux-cosmo-* share/man/man7/fsf-funding.7 share/man/man7/gfdl.7 \
    share/man/man7/gpl.7
  for i in as bfd binutils ctf-spec ld ldint sframe-spec; do
    rm -f "share/info/$i.info"
  done
  for a in x86_64 aarch64; do
    rm -f "bin/$a-unknown-cosmo-as"
    for n in cc:clang c++:clang++ ar:llvm-ar ranlib:llvm-ranlib nm:llvm-nm objcopy:llvm-objcopy \
      objdump:llvm-objdump readelf:llvm-readelf strip:llvm-strip addr2line:llvm-addr2line \
      c++filt:llvm-cxxfilt size:llvm-size ld:ld.lld; do
      rm -f "bin/$a-unknown-cosmo-${n%%:*}"
      ln -s "${n#*:}" "bin/$a-unknown-cosmo-${n%%:*}"
    done
  done
  # upstream's cosmoar, cosmoranlib and cosmoaddr2line run binutils' <arch>-linux-cosmo-*
  sed -i -E 's/-linux-cosmo-(ar|ranlib|addr2line)\b/-unknown-cosmo-\1/g' \
    bin/cosmoar bin/cosmoranlib bin/cosmoaddr2line
)

# clang_intrinsics: cosmo vendors an older clang's intrinsics headers (third_party/intel/clang,
# third_party/aarch64/clang), which its <immintrin.h> & co. include under __clang__. Give them
# the shipped clang's, with cosmo's rewrite of their #include <x.h> into #include "x.h" for the
# headers beside them; as seed.sh's gcc16_intrinsics does for GCC's.
clang_intrinsics() {
  python3 -I - "$OUT" <<'EOF'
import glob, os, re, sys
out = sys.argv[1]
resource = glob.glob(os.path.join(out, "lib/clang/*/include"))
if len(resource) != 1:
    sys.exit("package: no single clang resource directory: %r" % resource)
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
EOF
}

# lld_scripts: mark the linker scripts' .zip output section INFO (not loaded). Its symbol
# assignments keep it when it is empty, and lld gives an empty output section the previous one's
# flags: after .bss, when no input has debug sections (the tiny libc, -g0), it became an
# allocated section at address 0, below the image's 0x800000000 ("output file too large:
# 18446744039349864728 bytes"). ld.bfd kept it non-allocated (NOTES.md, "Clang and lld instead
# of GCC and binutils").
lld_scripts() {
  find "$OUT"/*-linux-cosmo/lib -name '*.lds' | sort | while read -r f; do
    sed -i 's/^\( *\.zip 0\) : {$/\1 (INFO) : {/' "$f"
    if ! grep -q '^ *\.zip 0 (INFO) : {$' "$f"; then
      echo "package: no .zip section to mark INFO in $f" >&2
      exit 1
    fi
  done
}

# is_exe <file>: is it an ELF executable (not an object file or library)?
is_exe() {
  [ "$(head -c4 "$1")" = "$(printf '\177ELF')" ] &&
    [ "$(od -An -tu2 -j16 -N2 "$1" | tr -d ' ')" = 2 ]
}

is_ape() {
  case "$(head -c6 "$1")" in
    MZ*|jartsr|APEDBG) return 0 ;;
    *) return 1 ;;
  esac
}

# is_slice <file>: an executable to join into a fat APE? (the APE loaders ship as they are)
is_slice() {
  case $1 in
    */bin/ape-*) return 1 ;;
  esac
  [ ! -L "$1" ] && is_exe "$1"
}

# Executables ship with apelink's symbol tables, for now: --ftrace and backtraces read them
# (NOTES.md, "Tools with --strace and --ftrace"). As zip assets, each DEFLATE-compressed on its
# own, they are about 15% of the fat archive. The fat package also collects them into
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
  x=$O/x86_64/merged/$1
  a=$O/aarch64/merged/$1
  mkdir -p "$OUT/${1%/*}"

  if ! is_slice "$a"; then
    cp -a "$a" "$OUT/$1"
  elif [ -f "$x" ]; then
    echo "apelink $1"
    name=${1#./}
    set -- -V linux+mac+windows -l "$O/x86_64/seed/bin/ape-x86_64.elf" \
      -l "$O/aarch64/seed/bin/ape-aarch64.elf" -M "$O/aarch64/seed/bin/ape-m1.c"
    # with the symbol tables, which symtabs.tar.xz also gets
    "$APELINK" "$@" -o "$OUT/$name" "$x" "$a"
    save_symtabs "$OUT/$name" "$name"
  else
    echo "package: no x86_64 slice for $1" >&2
    exit 1
  fi
}

package_fat() {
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
  merge "$ARCH" "$OUT"
  # clang builds for both targets. Add the opposite target's link inputs.
  target=$other-linux-cosmo
  other_build=$O/$other
  runtime=$other_build/seed/$target/lib
  mkdir -p "$OUT/$target/lib"
  for f in "$runtime"/*.a "$runtime"/*.o "$runtime"/*.lds "$runtime/tiny"; do
    cp -a "$f" "$OUT/$target/lib/"
  done
  cp -a "$other_build/tools/libc/$target/lib/." "$OUT/$target/lib/"
  rm -f "$OUT/$target/lib/libgcov.a"
  cp -a "$other_build/seed/bin/ape-$other.elf" "$OUT/bin/"

  find "$OUT" -type f | sort | while read -r f; do
    if is_slice "$f"; then
      # the systems that the libc supports (patches/cosmopolitan/0033): no Windows on arm64
      if [ "$ARCH" = aarch64 ]; then
        set -- -V linux+mac -l "$OUT/bin/ape-$ARCH.elf" -M "$OUT/bin/ape-m1.c"
      else
        set -- -V linux+mac+windows -l "$OUT/bin/ape-$ARCH.elf"
      fi
      echo "apelink ${f#"$OUT"/}"
      "$APELINK" "$@" -o "$f.ape-tmp" "$f"
      mv "$f.ape-tmp" "$f"
    fi
  done
}

archive=cosmocc.tar.xz
filters="--x86 --arm64"
if [ "$variant" = native ]; then
  case "$ARCH" in
    x86_64) archive=cosmocc-amd64.tar.xz; filters=--x86; other=aarch64 ;;
    aarch64) archive=cosmocc-arm64.tar.xz; filters=--arm64; other=x86_64 ;;
    *) echo "package: unsupported architecture $ARCH" >&2; exit 1 ;;
  esac
  package_native
else
  package_fat
fi

rm -f "$OUT/.key"
lld_scripts
clang_intrinsics
python_library

# The installer program, the activation scripts and the alias manifest. The archive holds
# regular files only: the installer creates the aliases (dist/layout.sh).
sh "$ROOT/dist/bundle.sh" "$OUT"

# The package's contents, without BUILD_INFO (content_hash). ci.sh release compares them with the
# latest release's, so that packages that differ only in BUILD_INFO publish nothing.
content_hash "$O" >"$O/$archive.content"

# BUILD_INFO (ci.sh package): the release that the package is, the commit and pipeline that
# built it, and the tool versions. cosmocc's own README.md is the drivers' --help. A local
# package.sh writes none.
if [ -n "${BUILD_INFO:-}" ]; then
  cp "$BUILD_INFO" "$OUT/BUILD_INFO"
fi

# xz: BCJ filters for both architectures' code (about 7% smaller); as many threads as fit in
# half the memory, since -9e needs several hundred MB each
export XZ_OPT="-T0 --memlimit-compress=50% $filters --lzma2=preset=9e"
tar -C "$O" --sort=name --owner=0 --group=0 --numeric-owner --mtime=@0 -cJf "$O/$archive" cosmocc
if tar -tvf "$O/$archive" | grep '^[hl]'; then
  echo "package: the archive holds links" >&2
  exit 1
fi

# The symbol tables of the programs that the package still has. They are not code: no BCJ filter.
# One xz block (-T1), with one window over all the tables, e.g. a program's two slices; the
# zip assets were each DEFLATE-compressed on their own.
if [ "$variant" = fat ]; then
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

# Test the archive's contents with their aliases, as installed.
install_aliases
check_pe "$OUT"
smoke_posix
driver_test "$OUT"
sh "$ROOT/tests/python.sh" "$OUT"

# Exercise LTO, PGO, and HTTPS with the packaged tools.
log "smoke test"
t=$(mktemp -d)
for x in make ninja ccache cmake git bash bsdtar clang-format clang; do
  "$OUT/bin/$x" --version | head -1
done
printf '#include <stdio.h>\nint main(void) { puts("hello from an APE"); }\n' >"$t/hello.c"
"$OUT/bin/cosmocc" -Os -flto -o "$t/hello" "$t/hello.c"
is_ape "$t/hello"
"$t/hello"
# PGO: the fat program links both targets' profile runtimes (compiler-rt), and this runner's
# slice writes the profile that llvm-profdata indexes for clang
(
  cd "$t"
  "$OUT/bin/cosmocc" -O2 -fprofile-generate -o hello-pgo hello.c
  LLVM_PROFILE_FILE=hello.profraw ./hello-pgo
  "$OUT/bin/llvm-profdata" merge -o hello.profdata hello.profraw
  "$OUT/bin/$ARCH-unknown-cosmo-cc" -O2 -fprofile-use=hello.profdata \
    -Werror=profile-instr-out-of-date -Werror=profile-instr-missing -c hello.c
)
"$OUT/bin/git" ls-remote https://github.com/git/git HEAD
rm -rf "$t"
cmake_https
tracing

if [ "$variant" = fat ]; then
  cp "$OUT/bin/bsdtar" "$O/bsdtar"
  ls -l "$O/symtabs.tar.xz"
fi
ls -l "$O/$archive"
