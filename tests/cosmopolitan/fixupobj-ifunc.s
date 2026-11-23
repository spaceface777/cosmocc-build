# Upstream fixupobj leaves a PC32 call to a local x86-64 IFUNC.
.text
.type resolve,@function
resolve:
  ret
.type dispatch,@gnu_indirect_function
.set dispatch, resolve
.globl probe
probe:
  .byte 0xe8
  .long 0
  .reloc probe+1, R_X86_64_PC32, dispatch-4
  ret
