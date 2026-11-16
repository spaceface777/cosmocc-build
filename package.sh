#!/bin/sh
# Package job: merge each architecture's seed, libc and tool outputs (tools override the seed's
# stage1 compiler), join every executable's x86_64 and aarch64 slices into one fat APE binary,
# smoke-test the result, and pack it as o/cosmocc.tar.xz (plus o/bsdtar, to unpack it with).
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
    mv.exe before after
    [ "$(ls after)" = after ]
    [ "$(sed s/hello/world/ after | grep -x world)" = world ]
    [ "$(awk "{ print \$1 }" after)" = hello ]
    [ "$(find . -name after | xargs cat)" = hello ]
    printf "world\n" >expected
    diff -u after expected >change || [ "$?" -eq 1 ]
    patch -s after <change
    cmp after expected
    gzip -c after >after.gz
    [ "$(zcat.exe after.gz)" = world ]
    xz -c after >after.xz
    [ "$(xzcat.exe after.xz)" = world ]
    unset MAGIC
    [ "$(HOME=$PWD file -b --mime-type after.gz)" = application/gzip ]

    # Invoke each driver with no host commands on PATH. The single-arch .exe link
    # requires mv before objcopy, and the fat link uses mv for both debug slices.
    PATH=/nonexistent
    printf "int main(void) { return 0; }\n" >hello.c
    "$root/posix/bin/sh" "$root/bin/$2-unknown-cosmo-cc" -o single.exe hello.c
    [ -s single.exe.dbg ]
    ./single.exe
    "$root/posix/bin/sh" "$root/bin/cosmocc" -o hello.exe hello.c
    [ -s hello.exe.com.dbg ]
    [ -s hello.exe.aarch64.elf ]
    ./hello.exe
  ' smoke "$OUT" "$ARCH"
)

if [ "${1:-}" = --smoke-test ]; then
  OUT=$(cd "$2" && pwd)
  smoke_posix
  exit
fi

OUT=$O/cosmocc
APELINK=$SEED/bin/apelink  # the host's slice
rm -rf "$OUT" "$O"/*/merged

for a in x86_64 aarch64; do
  mkdir -p "$O/$a/merged"
  for t in "$O/$a/seed" "$O/$a"/libc/* "$O/$a"/tools/*; do
    cp -a "$t/." "$O/$a/merged/"
  done
done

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

# fat_or_copy <file>: apelink both slices of an executable, copy anything else
fat_or_copy() {
  x=$O/x86_64/merged/$1
  a=$O/aarch64/merged/$1
  mkdir -p "$OUT/${1%/*}"

  if ! is_slice "$a"; then
    cp -a "$a" "$OUT/$1"
  elif [ -f "$x" ]; then
    echo "apelink $1"
    "$APELINK" -l "$O/x86_64/seed/bin/ape-x86_64.elf" -l "$O/aarch64/seed/bin/ape-aarch64.elf" \
      -M "$O/aarch64/seed/bin/ape-m1.c" -o "$OUT/$1" "$x" "$a"
  else
    echo "package: no x86_64 slice for $1" >&2
    exit 1
  fi
}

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

# drop duplicates and tools that upstream cosmocc doesn't ship either, plus the cache keys
rm -f "$OUT"/bin/*-gcc-[0-9]* "$OUT"/bin/*-cpp "$OUT"/bin/*-strings "$OUT"/bin/*-gprof "$OUT/.key"

# Binutils contains the GCC LTO plugin. These static plugin archives have no runtime role.
rm -f "$OUT/lib/bfd-plugins/libdep.a" "$OUT"/libexec/gcc/*/*/liblto_plugin.a

# Apply the release-only PATH changes after copying the cached compiler drivers.
patch -d "$OUT" -p1 <"$ROOT/patches/driver-userland.patch"

# A coreutils applet or other userland alias is a relative symlink in the build.
# Convert it after apelink so all command names share the same fat executable.
for f in "$OUT"/posix/bin/*; do
  if [ -L "$f" ]; then
    target=${f%/*}/$(readlink "$f")
    rm "$f"
    ln "$target" "$f"
  fi
done

# Add *.exe hard links so Windows can launch the packaged executables.
# (free in the tarball; unpackers that can't make hard links store a copy)
for f in "$OUT"/bin/* "$OUT"/posix/bin/*; do
  if [ "$(head -c2 "$f")" = MZ ]; then
    ln -L "$f" "$f.exe"
  fi
done

smoke_posix

# smoke test on this runner: fat binaries, both compilers with LTO, PGO, and https (CA bundle)
log "smoke test"
t=$(mktemp -d)
for x in make ninja ccache cmake git bash bsdtar clang-format; do
  "$OUT/bin/$x" --version | head -1
done
printf '#include <stdio.h>\nint main(void) { puts("hello from a fat APE"); }\n' >"$t/hello.c"
"$OUT/bin/cosmocc" -Os -flto=auto -o "$t/hello" "$t/hello.c"
"$t/hello"
(
  cd "$t"
  "$OUT/bin/cosmocc" -O2 -fprofile-generate -c hello.c
  "$OUT/bin/cosmocc" -fprofile-generate -o hello hello.o
  ./hello
  ls hello.gcda  # x86_64 profile; this runner ran that slice
  "$OUT/bin/cosmocc" -O2 -fprofile-use -c hello.c
)
"$OUT/bin/git" ls-remote https://github.com/git/git HEAD
rm -rf "$t"

# xz: BCJ filters for both architectures' code (about 7% smaller); as many threads as fit in
# half the memory, since -9e needs several hundred MB each
export XZ_OPT="-T0 --memlimit-compress=50% --x86 --arm64 --lzma2=preset=9e"
tar -C "$O" --sort=name --owner=0 --group=0 --numeric-owner --mtime=@0 -cJf "$O/cosmocc.tar.xz" cosmocc
cp "$OUT/bin/bsdtar" "$O/bsdtar"
ls -l "$O/cosmocc.tar.xz" "$O/bsdtar"
