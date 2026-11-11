#!/bin/sh
# Package job: merge each architecture's seed and tool outputs (later ones override the seed's
# stage1 compiler), join every executable's x86_64 and aarch64 slices into one fat APE binary,
# and pack the result as o/cosmocc.tar.xz.
ROOT=$(cd "$(dirname "$0")" && pwd)
. "$ROOT/lib.sh"

OUT=$O/cosmocc
APELINK=$SEED/bin/apelink  # the host's slice
rm -rf "$OUT" "$O"/*/merged

for a in x86_64 aarch64; do
  mkdir -p "$O/$a/merged"
  for t in "$O/$a/seed" "$O/$a"/tools/*; do
    cp -a "$t/." "$O/$a/merged/"
  done
done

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

tar -C "$O" --sort=name --owner=0 --group=0 --numeric-owner --mtime=@0 -cJvf "$O/cosmocc.tar.xz" cosmocc
