#!/bin/sh
# Package libc and tool outputs as fat APEs or native APEs (--native).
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

    # An orphan section after .data can leave the PE image short.
    printf "__attribute__((section(\"mysec\"), used)) int tab[1] = {1};\n" >orphan.c
    printf "int main(void) { return tab[0] - 1; }\n" >>orphan.c
    "$root/bin/x86_64-unknown-cosmo-cc" -o orphan-x86_64.exe orphan.c
    "$root/posix/bin/sh" "$root/bin/cosmocc" -o orphan.exe orphan.c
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
# posix userland, cosmocc-env.exe) logs its system calls with --strace, and with --ftrace its
# function calls, by name: the normal libc, patchable function entries and the embedded symbol
# table.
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
    sh "$ROOT/tests/cosmopolitan/bundle.sh" "$OUT"
    "$OUT/bin/cmake" -P "$ROOT/tests/cmake/child.cmake"
    sh "$ROOT/tests/python/bundle.sh" "$OUT"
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
# Store zip entries so ZipOS can map them and xz can compress the package as a whole.
APELINK=$LIBC/bin/apelink
rm -rf "$OUT"

# The macOS APE loader, one universal Mach-O: the x86_64 libc's loader and the prebuilt Apple
# Silicon one (CI has no Mac), which must come from the shipped ape-m1.c. Every APE installs this
# file as $TMPDIR/.ape-<version>, and the installer as bin/ape and ~/.ape-<version>. xnu runs the
# slice for the CPU, and Rosetta the x86_64 one in a process that it translates. One CPU's loader
# there would start every later APE on that CPU.
MACOS_LOADER=$O/ape.macho
sum=$(sha256sum "$O/aarch64/libc/bin/ape-m1.c" | cut -d' ' -f1)
if [ "$sum" != "$(cat "$ROOT/dist/ape-m1.c.sha256")" ]; then
  echo "package: ape-m1.c changed: rebuild dist/ape-arm64.macho on a Mac" \
    "(dist/ape-arm64.sh --update)" >&2
  exit 1
fi
python3 -I - "$O/x86_64/libc/bin/ape-x86_64.macho" "$ROOT/dist/ape-arm64.macho" \
  "$MACOS_LOADER" <<'EOF'
import struct, sys
# lipo's layout: the big-endian fat header, then each slice at its alignment (16 KiB for arm64)
*slices, out = sys.argv[1:]
header = struct.pack(">II", 0xCAFEBABE, len(slices))
body = b""
offset = 1 << 12
for path in slices:
    with open(path, "rb") as f:
        data = f.read()
    magic, cpu, sub = struct.unpack_from("<Iii", data)
    assert magic == 0xFEEDFACF, path + ": not a 64-bit Mach-O"
    align = 14 if cpu == 0x100000C else 12
    offset = -(-offset >> align) << align
    body = body.ljust(offset, b"\0") + data
    header += struct.pack(">iiIII", cpu, sub, offset, len(data), align)
    offset += len(data)
with open(out, "wb") as f:
    f.write(header + body[len(header):])
EOF

merge() {
  mkdir -p "$2"
  for t in "$O/$1/libc" "$O/$1"/tools/*; do
    cp -a "$t/." "$2/"
  done
  arch_names "$2"
}

# arch_names <tree>: the per-architecture compiler and binutils names, for clang and the llvm
# binutils, which find their tool and target by name.
arch_names() (
  cd "$1"
  for a in x86_64 aarch64; do
    for n in cc:clang c++:clang++ ar:llvm-ar ranlib:llvm-ranlib nm:llvm-nm objcopy:llvm-objcopy \
      objdump:llvm-objdump readelf:llvm-readelf strip:llvm-strip addr2line:llvm-addr2line \
      c++filt:llvm-cxxfilt size:llvm-size ld:ld.lld; do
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
# the archive compressor's to compress. The fat package also collects them into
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
    set -- -V linux+mac+windows -l "$O/x86_64/libc/bin/ape-x86_64.elf" \
      -l "$O/aarch64/libc/bin/ape-aarch64.elf" -l "$MACOS_LOADER"
    # with the symbol tables, which symtabs.tar.xz also gets
    "$APELINK" -0 "$@" -o "$OUT/$name" "$x" "$a"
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
  mkdir -p "$OUT/$target/lib"
  cp -a "$O/$other/libc/$target/lib/." "$OUT/$target/lib/"
  cp -a "$O/$other/libc/bin/ape-$other.elf" "$OUT/bin/"

  find "$OUT" -type f | sort | while read -r f; do
    if is_slice "$f"; then
      # the systems that the libc supports (patches/cosmopolitan/0030): no Windows on arm64
      if [ "$ARCH" = aarch64 ]; then
        set -- -V linux+mac -l "$OUT/bin/ape-$ARCH.elf" -l "$MACOS_LOADER"
      else
        set -- -V linux+mac+windows -l "$OUT/bin/ape-$ARCH.elf" -l "$MACOS_LOADER"
      fi
      echo "apelink ${f#"$OUT"/}"
      "$APELINK" -0 "$@" -o "$f.ape-tmp" "$f"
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
clang_intrinsics "$OUT"
python_library
cp "$MACOS_LOADER" "$OUT/bin/ape.macho"
chmod 755 "$OUT/bin/ape.macho"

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

# xz: BCJ filters for both architectures' code (about 7% smaller); one thread, so one block,
# with a 256 MiB dictionary, which reaches the repeats between programs and between the libc's
# modes: 7.8% smaller than -T0's 9e (64 MiB, 192 MiB blocks), in about twice the time, 2.7 GB
# to compress and 264 MB to decompress. No memory limit:
# xz would shrink the dictionary to meet one, and the archive would depend on the runner.
export XZ_OPT="-T1 $filters --lzma2=preset=9,dict=256MiB"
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
sh "$ROOT/tests/cosmopolitan/bundle.sh" "$OUT"
"$OUT/bin/cmake" -P "$ROOT/tests/cmake/child.cmake"
sh "$ROOT/tests/python/bundle.sh" "$OUT"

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
  # source-based coverage, and its report (llvm-cov and llvm-profdata in one program)
  "$OUT/bin/$ARCH-unknown-cosmo-cc" -fprofile-instr-generate -fcoverage-mapping -o hello-cov.com hello.c
  LLVM_PROFILE_FILE=hello-cov.profraw ./hello-cov.com
  "$OUT/bin/llvm-profdata" merge -o hello-cov.profdata hello-cov.profraw
  "$OUT/bin/llvm-cov" report -instr-profile=hello-cov.profdata hello-cov.com.dbg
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
