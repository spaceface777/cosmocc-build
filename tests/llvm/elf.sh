#!/bin/sh
set -eu
[ "$#" -eq 1 ] || { echo "usage: $0 reloc|orphans|provide|comdat|relocatable|ltocache" >&2; exit 2; }
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
cd "$work"

case $1 in
  reloc)
    # Upstream lld warns about the relocation in an ELF section without SHF_ALLOC.
    cat > input.s <<'ASM'
.globl _start
.text
_start:
  ret
.section .meta.record,"",@progbits
.long payload - .
.section .meta.payload,"",@progbits
payload:
.long 0
ASM
    cat > layout.ld <<'LDS'
SECTIONS {
  .text : { *(.text) }
  .meta 0 : { *(.meta.record) *(.meta.payload) }
}
LDS
    llvm-mc -triple=x86_64-linux-gnu -filetype=obj input.s -o input.o
    ld.lld --fatal-warnings -T layout.ld input.o -o result.elf
    llvm-objdump -s -j .meta result.elf > contents
    grep -F '04000000 00000000' contents
    ;;
  relocatable)
    # LLVM 23's lld fails a relocatable link of an AArch64 branch in a non-allocated section, as
    # in Cosmopolitan's .yoink, which it must keep.
    cat > input.s <<'ASM'
.globl _start, kept
.text
_start:
  ret
kept:
  ret
.section .yoink,"",@progbits
  b kept
ASM
    llvm-mc -triple=aarch64-linux-gnu -filetype=obj input.s -o input.o
    ld.lld -r input.o -o result.o
    llvm-readobj -r result.o > relocs
    grep -F 'R_AARCH64_JUMP26 kept' relocs
    ;;
  orphans)
    # Upstream lld reports linker-created ELF symbol and string tables.
    printf '.text\n.globl _start\n_start: ret\n' > input.s
    echo 'SECTIONS { .text : { *(.text) } }' > layout.ld
    llvm-mc -triple=x86_64-linux-gnu -filetype=obj input.s -o input.o
    ld.lld --orphan-handling=warn -T layout.ld input.o -o result.elf 2> warnings
    if grep -E 'being placed.*[.](symtab|strtab|shstrtab)' warnings; then
      exit 1
    fi
    ;;
  provide)
    # Upstream lld misses the second PROVIDE after extracting an LTO libcall.
    cat > start.c <<'C'
__attribute__((used))
void _start(void *dst, const void *src, unsigned long size) {
  __builtin_memcpy(dst, src, size);
}
C
    cat > lib.c <<'C'
extern char first;
char *volatile observed;

void *memcpy(void *dst, const void *src, unsigned long size) {
  observed = &first;
  return dst;
}
C
    cat > layout.ld <<'LDS'
ENTRY(_start)
SECTIONS {
  .text : { *(.text .text.*) }
  .bss : { *(.bss .bss.*) }
  PROVIDE(first = second);
  PROVIDE(second = .);
}
LDS
    for file in start lib; do
      clang --target=x86_64-linux-gnu -ffreestanding -flto -O2 -c "$file.c" -o "$file.o"
    done
    llvm-ar rc lib.a lib.o
    ld.lld -T layout.ld start.o lib.a -o result.elf
    llvm-nm result.elf > symbols
    grep -E '[[:space:]]first$' symbols
    grep -E '[[:space:]]second$' symbols
    ;;
  comdat)
    # Upstream llvm-objcopy drops COMDAT when the ELF signature was already local.
    cat > input.s <<'ASM'
.section .text.member,"axG",@progbits,signature,comdat
.byte 0
ASM
    llvm-mc -triple=x86_64-linux-gnu -filetype=obj input.s -o input.o
    llvm-objcopy input.o output.o
    llvm-readelf --section-groups output.o > groups
    grep -F 'COMDAT group section' groups
    ;;
  ltocache)
    # Upstream lld keeps in its ThinLTO cache the object of a code generation that failed (an
    # inline asm instruction the target doesn't know, as configure tests try): the same link
    # again takes it from there and succeeds without the instruction.
    printf 'int main(void) { __asm__ volatile("fmove.l %%fpcr,%%d0"); return 0; }\n' > input.c
    clang --target=x86_64-linux-gnu -O2 -flto=thin -c input.c -o input.o
    for n in 1 2; do
      if ld.lld -e main --thinlto-cache-dir=cache input.o -o result.elf; then
        echo "link $n succeeded" >&2
        exit 1
      fi
    done
    ;;
  *) echo "unknown ELF test: $1" >&2; exit 2 ;;
esac
