#!/bin/sh
# abi.sh <toolchain>: test the Cosmopolitan object ABI marks and checks (binutils 0004, GCC 0011,
# LLVM 0020) with each compiler that the toolchain has, for both targets: the compilers predefine
# __COSMO_ABI__ as the libc's version (include/libc/elf/cosmoabi.h), the assemblers mark each
# object, LTO objects included, and the linkers refuse an object without the mark (unless it
# is raw data), or with another version, with a message that names it, but keep the marks through -r and leave them
# out of programs. Links ELF programs only: no program runs.
set -eu

[ $# -eq 1 ] || { echo "usage: $0 <toolchain>" >&2; exit 2; }
tc=$(cd "$1" && pwd)
bin=$tc/bin
h=$tc/include/libc/elf/cosmoabi.h

t=$(mktemp -d)
exec 3>&2 2>"$t/log"
set -x
trap 'rc=$?; set +x
  if [ $rc -ne 0 ]; then
    echo "abi.sh: failed ($rc); the last commands and their messages:" >&3
    tail -n 40 "$t/log" >&3
  fi
  rm -rf "$t"' EXIT
ok() { echo "ok: $*" >&3; }

if [ -e "$bin/llvm-objcopy" ]; then objcopy=$bin/llvm-objcopy; else objcopy=; fi

# version <object>: the version in its first .note.cosmo.abi note; nothing without one
version() {
  rm -f "$t/note"
  "$oc" --dump-section .note.cosmo.abi="$t/note" "$1" "$t/scratch.o" 2>/dev/null || return 0
  [ -f "$t/note" ] || return 0
  od -An -tu4 -j20 -N4 "$t/note" | tr -d ' '
}
# notes <object>: its number of notes
notes() {
  rm -f "$t/note"
  "$oc" --dump-section .note.cosmo.abi="$t/note" "$1" "$t/scratch.o" 2>/dev/null || { echo 0; return; }
  [ -f "$t/note" ] || { echo 0; return; }
  echo $(( $(wc -c <"$t/note") / 24 ))
}
# unmark_data <input> <output>: isolate the data/section checks from the
# GNU property notes gas may generate even for assembly without instructions.
unmark_data() {
  "$oc" --remove-section .note.cosmo.abi --remove-section .note.gnu.property "$1" "$2"
}
# refused <message> <cc args...>: the link fails, and says <message>
refused() {
  local m
  m=$1
  shift
  if "$@" 2>"$t/err"; then
    echo "linked: $*" >&2
    return 1
  fi
  cat "$t/err" >&2
  grep -q "$m" "$t/err"
}

cat >"$t/main.c" <<'EOF'
int f(void);
int main(void) { return f() - 42; }
EOF
cat >"$t/f.c" <<'EOF'
int f(void) { return 42; }
EOF
cat >"$t/g.c" <<'EOF'
int g(void) { return 1; }
EOF

compilers=
[ ! -e "$bin/x86_64-linux-cosmo-gcc" ] || compilers=gcc
[ ! -e "$bin/clang" ] || compilers="$compilers clang"
for comp in $compilers; do
for a in x86_64 aarch64; do
  case $comp:$compilers in
    clang:gcc*) cc=$bin/$a-unknown-cosmo-clang ;;
    *) cc=$bin/$a-unknown-cosmo-cc ;;
  esac
  oc=${objcopy:-$bin/$a-linux-cosmo-objcopy}
  case $a in
    x86_64) want=$(sed -n 's/^#define COSMO_ABI_X86_64 *//p' "$h") ;;
    aarch64) want=$(sed -n 's/^#define COSMO_ABI_AARCH64 *//p' "$h") ;;
  esac
  [ -n "$want" ]
  o=$t/$comp-$a
  mkdir -p "$o"

  [ "$(echo __COSMO_ABI__ | "$cc" -E -P -x c - | tr -d ' ')" = "$want" ]
  ok "$comp $a: __COSMO_ABI__ is the libc's $want"

  "$cc" -O2 -c -o "$o/main.o" "$t/main.c"
  "$cc" -O2 -c -o "$o/f.o" "$t/f.c"
  "$cc" -O2 -c -o "$o/g.o" "$t/g.c"
  [ "$(version "$o/f.o")" = "$want" ]
  "$cc" -o "$o/prog.elf" "$o/main.o" "$o/f.o"
  [ "$(notes "$o/prog.elf")" = 0 ]
  ok "$comp $a: objects are marked, they link, and the program has no mark"

  "$cc" -nostdlib -r -o "$o/fg.o" "$o/f.o" "$o/g.o"
  [ "$(notes "$o/fg.o")" = 2 ]
  "$cc" -o "$o/prog-r.elf" "$o/main.o" "$o/fg.o"
  ok "$comp $a: -r keeps the marks, and its output links"

  "$oc" --remove-section .note.cosmo.abi "$o/f.o" "$o/f-none.o"
  refused "f-none.o: not an object of the Cosmopolitan ABI $want" \
    "$cc" -o "$o/bad.elf" "$o/main.o" "$o/f-none.o"
  "$cc" -Wl,-z,nocosmo-abi -o "$o/none.elf" "$o/main.o" "$o/f-none.o"
  ok "$comp $a: an object without the mark is refused, unless -z nocosmo-abi"

  "$oc" --dump-section .note.cosmo.abi="$o/note" "$o/f.o" "$t/scratch.o"
  { head -c 20 "$o/note"; printf '\143\0\0\0'; } >"$o/note99"  # little endian 99
  "$oc" --update-section .note.cosmo.abi="$o/note99" "$o/f.o" "$o/f-99.o"
  refused "f-99.o: object of the Cosmopolitan ABI 99" \
    "$cc" -o "$o/bad.elf" "$o/main.o" "$o/f-99.o"
  ok "$comp $a: an object of another version is refused"

  # Quercus-style binary embedding: both writable and read-only objects are
  # ABI-neutral. Test the actual objcopy format, not a stamped assembly proxy.
  case $a in
    x86_64) fmt=elf64-x86-64; mach=i386:x86-64 ;;
    aarch64) fmt=elf64-littleaarch64; mach=aarch64 ;;
  esac
  (
    cd "$o"
    printf 'firmware data\n' >blob
    "$oc" -I binary -O "$fmt" -B "$mach" blob blob-rw.o
    "$oc" -I binary -O "$fmt" -B "$mach" \
      --rename-section .data=.rodata,alloc,load,readonly,data,contents blob blob-ro.o
  )
  for blob in blob-rw blob-ro; do
    [ "$(notes "$o/$blob.o")" = 0 ]
    "$cc" -o "$o/$blob.elf" "$o/main.o" "$o/f.o" "$o/$blob.o"
  done
  "$cc" -nostdlib -r -o "$o/blob-r.o" "$o/blob-ro.o"
  "$cc" -o "$o/blob-r.elf" "$o/main.o" "$o/f.o" "$o/blob-r.o"
  "$cc" -nostdlib -r -o "$o/blob-f.o" "$o/blob-ro.o" "$o/f.o"
  [ "$(version "$o/blob-f.o")" = "$want" ]
  "$cc" -o "$o/blob-f.elf" "$o/main.o" "$o/blob-f.o"
  ar=$bin/$a-unknown-cosmo-ar
  "$ar" crs "$o/blob.a" "$o/blob-ro.o"
  "$cc" -Wl,-u,_binary_blob_start -o "$o/blob-a.elf" "$o/main.o" "$o/f.o" "$o/blob.a"
  ok "$comp $a: unmarked binary embeddings link directly, through -r and from archives"

  # A marked data-only object is still subject to the version check.
  cat >"$o/data.s" <<'EOF'
.section .rodata,"a",%progbits
.globl data_byte
data_byte:
.byte 42
.section .note.GNU-stack,"",%progbits
EOF
  "$cc" -c -o "$o/data.o" "$o/data.s"
  [ "$(version "$o/data.o")" = "$want" ]
  "$cc" -nostdlib -r -o "$o/data-r.o" "$o/data.o"
  "$oc" --update-section .note.cosmo.abi="$o/note99" "$o/data.o" "$o/data-99.o"
  refused "data-99.o: object of the Cosmopolitan ABI 99" \
    "$cc" -nostdlib -r -o "$o/bad.o" "$o/data-99.o"
  cat "$o/note" "$o/note99" >"$o/note-conflict"
  "$oc" --update-section .note.cosmo.abi="$o/note-conflict" "$o/data.o" "$o/data-conflict.o"
  refused 'data-conflict.o: object of the Cosmopolitan ABI 99' \
    "$cc" -nostdlib -r -o "$o/bad.o" "$o/data-conflict.o"
  { printf '\0\0\0\0'; tail -c 20 "$o/note99"; } >"$o/note-bad"
  "$oc" --update-section .note.cosmo.abi="$o/note-bad" "$o/data.o" "$o/data-bad.o"
  refused 'data-bad.o: not an object of the Cosmopolitan ABI' \
    "$cc" -nostdlib -r -o "$o/bad.o" "$o/data-bad.o"
  # A GNU property note is target metadata, not plain data. If gas emitted
  # one, verify it is not itself exempt from the ABI check.
  "$oc" --remove-section .note.cosmo.abi "$o/data.o" "$o/data-property.o"
  if "$bin/$a-unknown-cosmo-readelf" -W -S "$o/data-property.o" | grep -q ' \.note\.gnu\.property '; then
    refused 'data-property.o: not an object of the Cosmopolitan ABI' \
      "$cc" -nostdlib -r -o "$o/bad.o" "$o/data-property.o"
  fi
  unmark_data "$o/data.o" "$o/data-none.o"
  if ! "$cc" -nostdlib -r -o "$o/data-none-r.o" "$o/data-none.o"; then
    # The failure log otherwise loses the input when the EXIT trap runs.
    "$bin/$a-unknown-cosmo-readelf" -W -S -s "$o/data-none.o" >&3 || :
    exit 1
  fi
  ok "$comp $a: explicit wrong or malformed notes on data are refused"

  # Newer GNU binutils (including 2.47) can use SHT_NOTE for .note.GNU-stack, while
  # older gas and LLVM commonly use SHT_PROGBITS. Both empty, unflagged
  # forms are ABI-neutral. Do not exempt executable or nonempty markers.
  for stack in progbits note; do
    sed "/^\.section \.note.GNU-stack,/s/%progbits$/%$stack/" "$o/data.s" >"$o/stack-$stack.s"
    "$cc" -c -o "$o/stack-$stack.o" "$o/stack-$stack.s"
    unmark_data "$o/stack-$stack.o" "$o/stack-$stack-none.o"
    "$cc" -nostdlib -r -Wl,-z,noexecstack -o "$o/stack-$stack-r.o" "$o/stack-$stack-none.o"
    "$cc" -o "$o/stack-$stack.elf" "$o/main.o" "$o/f.o" "$o/stack-$stack-r.o"
    sed 's/\.note.GNU-stack,""/\.note.GNU-stack,"x"/' "$o/stack-$stack.s" >"$o/stack-$stack-exec.s"
    "$cc" -c -o "$o/stack-$stack-exec.o" "$o/stack-$stack-exec.s"
    unmark_data "$o/stack-$stack-exec.o" "$o/stack-$stack-exec-none.o"
    refused "stack-$stack-exec-none.o: not an object of the Cosmopolitan ABI $want" \
      "$cc" -nostdlib -r -o "$o/bad.o" "$o/stack-$stack-exec-none.o"
    # A complete, nonempty ELF note also works as arbitrary PROGBITS.
    { cat "$o/stack-$stack.s"; printf '.balign 4\n.long 5,4,0x1234\n.asciz "Test"\n.balign 4\n.long 0\n'; } >"$o/stack-$stack-full.s"
    "$cc" -c -o "$o/stack-$stack-full.o" "$o/stack-$stack-full.s"
    unmark_data "$o/stack-$stack-full.o" "$o/stack-$stack-full-none.o"
    refused "stack-$stack-full-none.o: not an object of the Cosmopolitan ABI $want" \
      "$cc" -nostdlib -r -o "$o/bad.o" "$o/stack-$stack-full-none.o"
  done
  ok "$comp $a: both unmarked stack marker types link, executable or nonempty markers are refused"

  # Absence of code is not enough: TLS, relocations and typed data may
  # depend on the ABI. These inputs deliberately have no executable bytes.
  for kind in tls reloc typed; do
    case $kind in
      tls) printf '.section .tdata,"awT",%%progbits\n.quad 1\n' ;;
      reloc) printf '.data\n.quad external_symbol\n' ;;
      typed) printf '.data\n.globl typed_data\n.type typed_data,%%object\ntyped_data:\n.quad 1\n.size typed_data,8\n' ;;
    esac >"$o/$kind.s"
    "$cc" -c -o "$o/$kind.o" "$o/$kind.s"
    unmark_data "$o/$kind.o" "$o/$kind-none.o"
    refused "$kind-none.o: not an object of the Cosmopolitan ABI $want" \
      "$cc" -nostdlib -r -o "$o/bad.o" "$o/$kind-none.o"
  done
  ok "$comp $a: unmarked TLS, relocated and typed data objects are refused"

  "$cc" -O2 -flto -c -o "$o/f-lto.o" "$t/f.c"
  "$cc" -O2 -flto -o "$o/lto.elf" "$o/main.o" "$o/f-lto.o"
  case $comp in
    gcc)  # GCC's LTO object is an ELF object, which gas marked
      [ "$(version "$o/f-lto.o")" = "$want" ]
      "$oc" --remove-section .note.cosmo.abi "$o/f-lto.o" "$o/f-lto-none.o" ;;
    clang)  # clang's bitcode has the module flag; another target's has none
      "$bin/clang" --target=$a-unknown-linux-gnu -O2 -flto -c -o "$o/f-lto-none.o" "$t/f.c" ;;
  esac
  refused "f-lto-none.o: not an object of the Cosmopolitan ABI $want" \
    "$cc" -O2 -flto -o "$o/bad.elf" "$o/main.o" "$o/f-lto-none.o"
  ok "$comp $a: LTO objects are marked and checked"
done
done
