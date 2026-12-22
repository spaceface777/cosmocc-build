# LLVM reproducers

Run `sh tests/llvm/elf.sh CASE` with the LLVM tools under test on `PATH`.
Each case works on a small ELF object and requires no Cosmopolitan sysroot.

| Case | Expected result |
|---|---|
| `reloc` | lld links a PC-relative relocation inside one non-allocated section. The section contains `04000000 00000000`. |
| `orphans` | lld reports no orphan warning for its internal symbol or string tables. |
| `provide` | lld defines both linker-script symbols after it extracts a libcall for LTO. |
| `comdat` | llvm-objcopy preserves a COMDAT group whose signature starts out local. |
| `relocatable` | A relocatable lld link keeps an AArch64 branch in a non-allocated section, with its R_AARCH64_JUMP26. |
| `ltocache` | A ThinLTO link whose code generation fails (bad inline asm) fails again with the same cache: lld keeps nothing of it there. Needs `clang`. |

Run `sh tests/llvm/target.sh DIR` against the installed bundle. Clang must
accept run-time constants where Cosmopolitan needs them and lower thread pointers
to the Cosmopolitan ABI for both targets.

## Verified upstream matrix

All four ELF cases failed with the unmodified LLVM 22.1.8 and 23.1.6 Homebrew builds.
They also failed on LLVM main at
[`d43a02f14d69`](https://github.com/llvm/llvm-project/commit/d43a02f14d69c04b776c6b2790da8dc70857eadc).
Each case passed after rebuilding the affected tool with only its patch on that commit.

| Patch | Unmodified result |
|---|---|
| 0008 | `has non-ABS relocation R_X86_64_PC32` |
| 0011 | The output section group lacks COMDAT. |
| 0012 | lld reports its internal symbol and string tables as orphans. |
| 0013 | `symbol not found: second` |
| 0017 | Not yet run on its own. LLVM 23.1.6's lld, in CI run 46333504681, failed the training suite's AArch64 prelink with `unknown relocation (282) against symbol cosmo_demangle`; LLVM 22.1.8's linked it. |
| 0019 | `elf.sh ltocache`: LLVM 23.1.6's lld (the seed release's, 0001-0018) failed the first link and linked the second, from the cache. LLVM main's `codegen` (`LTOBackend.cpp`, 2026-12-04) commits the same way. With 0019 on 23.1.6 (a native lld, X86 only), both links fail and the cache stays empty; a good module still caches. |
| 0018 | Run "strip and objcopy leave an APE as it is" in [driver.sh](../driver.sh) with `llvm-strip` and `llvm-objcopy`. Before the patch, `llvm-strip` wrote the PE file alone (on x86-64 Linux, it crashed). |

Build the ELF linker and objcopy in a clean llvm-project checkout:

```sh
cmake -S llvm -B build -G Ninja -DLLVM_ENABLE_PROJECTS=lld \
  -DLLVM_TARGETS_TO_BUILD=X86 -DLLVM_INCLUDE_TESTS=OFF
cmake --build build --target lld llvm-objcopy
```

Put `build/bin` first on PATH. Use the release's Clang and object tools for the
other commands in `elf.sh`. Repeat after applying each patch on its own.

## Patch checks

| Patch | Check |
|---|---|
| 0001 | Build LLVM on Cosmopolitan. Invoke Clang through a symlink and check `-print-resource-dir`. The resource directory must be relative to the real bundle. |
| 0002 | Run `target.sh` to exercise run-time constants in static initializers and switch labels, and [driver.sh](../driver.sh) (run-time constants as case labels). LLVM 23.1.6 with the earlier patch (release 2026.12.06-97) gave wrong results for an ordinary switch inside such a switch, and for `break NAME` out of a loop around one. It crashed on `break NAME` out of the switch, and rejected the labels in C++. A local `static const` array of such constants read as zeros. |
| 0003 | The target queries in [driver.sh](../driver.sh) must print the Cosmopolitan triples. |
| 0004 | Run `target.sh`. AArch64 must keep `x28` free (0021 reads the thread pointer). |
| 0005 | Run `target.sh`. x86-64 must call a TLS helper for the thread pointer. |
| 0006 | Run [driver.sh](../driver.sh) for APE links, library modes, options, and sysroot paths. |
| 0007 | Run the per-architecture `cc` and `c++` aliases in [driver.sh](../driver.sh). |
| 0008 | Run `elf.sh reloc`. |
| 0009 | Run the profile merge in the package smoke test with the multicall `llvm-profdata`. |
| 0010 | Run an instrumented APE from the package smoke test. The profile runtime must write its raw profile. |
| 0011 | Run `elf.sh comdat` or the included upstream lit test. |
| 0012 | Run `elf.sh orphans`. |
| 0013 | Run `elf.sh provide`. |
| 0014 | On Apple Silicon, compile a macro-heavy C translation unit with `-g`. Compare code generation for `SourceManager::getFileIDLocal` and measure compile time across repeated runs. |
| 0015 | Run both source-based coverage in the package smoke test and the gcov case in [driver.sh](../driver.sh). |
| 0016 | Run the `--coverage` program in [driver.sh](../driver.sh). Its constructors and main must run, and it must produce a `.gcda`. |
| 0019 | Run `elf.sh ltocache`, and "a failed ThinLTO codegen leaves nothing in the cache" in [driver.sh](../driver.sh). |
| 0020 | Run [abi.sh](../abi.sh): clang predefines `__COSMO_ABI__`, MC marks each object, bitcode has the module flag `cosmo-abi`, and lld (`-z cosmo-abi`, which clang's cosmo toolchain passes) refuses an object or bitcode without it, or with another version. |
| 0021 | Run `target.sh` and [driver.sh](../driver.sh) (TLS): AArch64 calls `__cosmo_tp_xN`, the accessor of the register that holds the result, at `-O2` and `-O0` (GlobalISel's fallback), and never reads `tpidr_el0`. A `-Oz` program, whose identical TLS code the machine outliner would share, runs. |
