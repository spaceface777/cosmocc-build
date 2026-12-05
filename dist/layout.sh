#!/bin/sh
# layout.sh <tree> [--payload-only]: replace the package tree's links with the alias manifest
# share/cosmocc/aliases, which the installer (cosmocc-env.exe install) reads.
#
# The archive then holds only regular files. Aliases come from:
# - symbolic links (an alias of the regular file that the link ends at);
# - hard links and byte-identical executables in the same directory (one stays the file);
# - on Windows, a <name>.exe for every APE program in bin/ and posix/bin/.
# A manifest line is "<alias><TAB><target><TAB><all|unix|windows>", relative to the tree.
# --payload-only does only the regular executable deduplication for a producer's partial
# tree. Its links may refer to other producers; final layout resolves those after merging.
set -eu
cd "$1"
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
mkdir -p share/cosmocc
manifest=share/cosmocc/aliases

# Programs that stay the file in a group of identical names. Otherwise the first name stays.
preferred=' coreutils gzip xz gawk '

# The directories whose APE programs get .exe names, for Windows' own shells. The payloads
# keep their build names, which cosmo's lookups use on every system (exec by name doesn't
# add .exe). To store foo.exe instead, swap the payload and alias names of these entries.
exe_dirs='bin posix/bin'

is_ape() {
  case "$(head -c6 "$1")" in
    MZqFpD*|jartsr*|APEDBG*) return 0 ;;
    *) return 1 ;;
  esac
}

# normalize <path>: remove . and .. components
normalize() {
  printf '%s\n' "$1" | awk -F/ '{
    n = 0
    for (i = 1; i <= NF; i++) {
      if ($i == "" || $i == ".") continue
      if ($i == "..") { if (n) n--; else { print "layout: path leaves the tree: " $0 > "/dev/stderr"; exit 1 } }
      else p[++n] = $i
    }
    s = p[1]; for (i = 2; i <= n; i++) s = s "/" p[i]; print s
  }'
}

# resolve <symlink>: the regular file that it ends at
resolve() {
  local p n l
  p=$1
  n=0
  while [ -L "$p" ]; do
    l=$(readlink "$p")
    case $l in
      /*) echo "layout: $1 is an absolute symbolic link" >&2; exit 1 ;;
    esac
    p=$(normalize "$(dirname "$p")/$l")
    n=$((n + 1))
    [ "$n" -lt 40 ] || { echo "layout: $1: symbolic link loop" >&2; exit 1; }
  done
  [ -f "$p" ] || { echo "layout: $1 ends at $p, not at a file" >&2; exit 1; }
  printf '%s\n' "$p"
}

# 1. Group the programs by directory and content. Each group keeps one file; the
#    others become aliases of it. The canonical name is a preferred program, else the first.
find . -type f -perm -u+x | sed 's|^\./||' | LC_ALL=C sort >"$tmp/exes"
while read -r f; do
  is_ape "$f" || [ "$(head -c2 "$f")" = '#!' ] || continue  # programs, not data
  printf '%s\t%s\t%s\n' "$(dirname "$f")" "$(cksum <"$f" | tr ' ' '-')" "$f"
done <"$tmp/exes" | LC_ALL=C sort -t "$(printf '\t')" -k1,1 -k2,2 -k3,3 >"$tmp/keyed"
awk -F'\t' -v pref="$preferred" '
  function flush(   i, c, b) {
    if (!n) return
    c = g[1]
    for (i = 1; i <= n; i++) { b = g[i]; sub(".*/", "", b); if (index(pref, " " b " ")) { c = g[i]; break } }
    for (i = 1; i <= n; i++) if (g[i] != c) print g[i] "\t" c
    n = 0
  }
  { k = $1 "\t" $2; if (k != last) { flush(); last = k } g[++n] = $3 }
  END { flush() }' "$tmp/keyed" >"$tmp/dups"
: >"$tmp/aliases"
while IFS="$(printf '\t')" read -r alias target; do
  cmp -s "$alias" "$target" || continue  # a checksum collision
  printf '%s\t%s\n' "$alias" "$target" >>"$tmp/aliases"
done <"$tmp/dups"

if [ "${2:-}" = --payload-only ]; then
  cut -f1 "$tmp/aliases" | while read -r f; do
    rm -f "$f"
  done
  find . -type l -delete
  exit
fi

# 2. Symbolic links are aliases of the file they end at (or of that file's canonical name).
find . -type l | sed 's|^\./||' | LC_ALL=C sort | while read -r f; do
  t=$(resolve "$f")
  c=$(awk -F'\t' -v t="$t" '$1 == t { print $2 }' "$tmp/aliases")
  printf '%s\t%s\n' "$f" "${c:-$t}"
done >"$tmp/links"
cat "$tmp/links" >>"$tmp/aliases"

# 3. Windows' .exe names, for payloads and aliases alike.
{
  awk -F'\t' '{ print $1 "\tall\t" $2 }' "$tmp/aliases"
  for d in $exe_dirs; do
    [ -d "$d" ] || continue
    for f in "$d"/* ; do
      case $f in *.exe) continue ;; esac
      [ -f "$f" ] || [ -L "$f" ] || continue
      t=$(awk -F'\t' -v f="$f" '$1 == f { print $2 }' "$tmp/aliases")
      t=${t:-$f}
      if [ -f "$t" ] && [ ! -L "$t" ] && is_ape "$t"; then
        if [ -e "$f.exe" ] || [ -L "$f.exe" ]; then
          echo "layout: $f.exe exists; it would be an alias" >&2
          exit 1
        fi
        printf '%s.exe\twindows\t%s\n' "$f" "$t"
      fi
    done
  done
} >"$tmp/m0"
LC_ALL=C sort -u "$tmp/m0" | awk -F'\t' 'BEGIN { OFS = "\t" } { print $1, $3, $2 }' >"$tmp/manifest"

# 4. Remove the aliases from the tree. Break the remaining hard links (other directories).
cut -f1 "$tmp/aliases" | while read -r f; do
  rm -f "$f"
done
find . -type f -links +1 | while read -r f; do
  cp -p "$f" "$f.layout-tmp"
  mv -f "$f.layout-tmp" "$f"
done

{
  echo "# <alias><TAB><target><TAB><system: all, unix or windows>, relative to the bundle root."
  echo "# cosmocc-env.exe install creates them: symbolic links on Unix, hard links or copies"
  echo "# on Windows."
  cat "$tmp/manifest"
} >"$manifest"

if [ -n "$(find . -type l)" ] || [ -n "$(find . -type f -links +1)" ]; then
  echo "layout: links remain" >&2
  exit 1
fi
awk -F'\t' '!/^#/ { print $2 }' "$manifest" | sort -u | while read -r t; do
  [ -f "$t" ] || { echo "layout: alias target $t is not a file" >&2; exit 1; }
done
echo "layout: $(grep -vc '^#' "$manifest") aliases in $manifest"
