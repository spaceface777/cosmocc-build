# Cosmopolitan reproducers

Use GCC from cosmocc 4.0.2 and the three libc builds in
[the maintainer notes](../../NOTES.md#upstream-submissions).

- `getauxval-pagesz.c` prints two page sizes. They must match. On Apple Silicon,
  run the x86-64 program with `arch -x86_64 COSMOCC/bin/ape-x86_64.macho ./probe.com`.
- Pipe `printf 'x:y'` into `getdelim-unbuffered.c`. It must read `x:` and exit 0.
- Run `readdir-xnu.c` on a new OpenZFS directory with one file called `entry`.
  It must print `entries named entry: 1` and exit 0.
- Run `unmapviewoffile2.c` on Windows. It must print `ok` and exit 0. If the
  import is wrong, it does not start (exit status 0xc0000139).
- Run `clock-nanosleep-windows.c` on native Windows. Every sleep must last at least
  as long as requested. An unpatched run can pass if none of its timers fire early.
- Run `utimensat-xnu.c` on macOS. It must preserve the specified nanoseconds on the
  symlink itself.
- Run `closefrom-xnu.c` on macOS with a high open-file limit. The timing is diagnostic.
  Descriptors below 100 must stay open. Descriptors at or above 100 must close.
- Run `thread-stack.c` against the distribution's libc. The default must be 8 MiB.
- Run `uname-aarch64.c` on Apple Silicon. It must print `aarch64`.
- Run `exec-exit.c` from native PowerShell with no arguments and again with `exec`.
  In both cases, `$LASTEXITCODE` must be 37.
- Run `rosetta-threads.c` as an x86-64 program on Apple Silicon, with a five-second
  process timeout. `pthread_create` must return `ENOTSUP`.
- Run `zoneinfo.c` against the built distribution. It must find the generated
  `America/Coyhaique` zone after linking `localtime`.
- Run `strtol-spaces.c`. Every white-space character must print `ok`.

## Change checks

The fork's `fork` branch holds these changes as commits on upstream `master`, in this
order. Elsewhere in this repository a change is named by its number, for example
"cosmopolitan change 0025".

| Change | Check |
|---|---|
| [0001](https://github.com/spaceface777/cosmopolitan/commit/becfaadeafedfdfbbacaacaf343628efab8aa209) | Build a libc++ template signature using `std::decay_t<T>` with GCC 16. GCC must emit a symbol for the specialization. |
| [0002](https://github.com/spaceface777/cosmopolitan/commit/fbdcbbfeebffeebacbedeacfc06332203a4ad976) | Run `getdelim-unbuffered.c` with unbuffered stdin. |
| [0003](https://github.com/spaceface777/cosmopolitan/commit/bffabcbffeccafdccdddce23ceb9215cb14e9ce7) | Link a GCC profiling program with libgcov. Run it and check that it writes a nonempty `.gcda`. The compatibility wrapper needs a libgcov installation. |
| [0004](https://github.com/spaceface777/cosmopolitan/commit/ebbbdcbaafaeeecacfddb69cafa2f4ffc4125c8f) | Run `readdir-xnu.c` on OpenZFS. |
| [0005](https://github.com/spaceface777/cosmopolitan/commit/adebeadfcdbdcfeebfaf4cc8614124436f71b48b) | On Linux, set `COSMO_DLOPEN_HELPER` to a prebuilt helper and remove the host compiler from PATH. Load a shared library and call one function. |
| [0006](https://github.com/spaceface777/cosmopolitan/commit/daacacbeeedccbbebdfc85d16b8202244337cf04) | Build a libc++ function with GCC at `-O0`. Inspect disassembly for a call when the ordinary inline fallback applies. |
| [0007](https://github.com/spaceface777/cosmopolitan/commit/fccfcddfeacfcbbfaede1b5f72bae6941e3c3a91) | Run `exec-exit.c` directly from native PowerShell. |
| [0008](https://github.com/spaceface777/cosmopolitan/commit/fbbbbbbfdfeebcbdfafba6fada9caff5db0af1db) | Run the same program with `exec` from native PowerShell. |
| [0009](https://github.com/spaceface777/cosmopolitan/commit/feaaabccefaecfafcbcd518c86a66002b83370f9) | Activate with `--path=replace` and build a program as in the Unix installer and POSIX smoke tests. |
| [0010](https://github.com/spaceface777/cosmopolitan/commit/dbdcffefdbefafcfdfcad6c9c84b681a413e60e6) | Run the native loader fallback checks in [dist/test.sh](../../dist/test.sh). Use a clean home and an activated bundle. |
| [0011](https://github.com/spaceface777/cosmopolitan/commit/cdaddfeecaddbaadecebaece50af5f27d79d32a6) | Run `unmapviewoffile2.c` on Windows. It must print `ok`. |
| [0012](https://github.com/spaceface777/cosmopolitan/commit/baeeaedbbeeebcbebaee41303c152f58e6dd5f37) | On Windows and on Wine, run the `mmap`, `munmap`, `mprotect`, `mremap`, `posix_madvise` and `fork` tests. On Windows, also stress `fork` with shared and file mappings, for example redbean with parallel requests to a Lua page that uses `unix.mapshared` and SQLite. |
| [0013](https://github.com/spaceface777/cosmopolitan/commit/ebedafaeebdbcfceebdd974cd423f88cfe1158a8) | On Windows, use `CreateProcessW` with a quoted `C:/...` executable name as the first command-line word. The child must see the POSIX path in `argv[0]`. |
| [0014](https://github.com/spaceface777/cosmopolitan/commit/eabcefdeadfededdaeea4ce9dd05048ef0c4d220) | Run `shebang_test.c` on Windows with no physical `/bin`. |
| [0015](https://github.com/spaceface777/cosmopolitan/commit/fecdbbddeffccfcdfbfaffba0fbda70a36a17b19) | Run the orphan writable section case in [driver.sh](../driver.sh). Both driver paths must pass `pecheck`. |
| [0016](https://github.com/spaceface777/cosmopolitan/commit/bfabcadbdcaabeefbabb9b959b893f0275180576) | Run the POSIX path argument case in `shebang_test.c` on Windows. |
| [0017](https://github.com/spaceface777/cosmopolitan/commit/acddcebcfeffecebdbbd6e3a104c1af641377224) | Run the missing parent directory case in `shebang_test.c` on Windows. |
| [0018](https://github.com/spaceface777/cosmopolitan/commit/eabffadcacdccebbbeaa78278fd3baae1bdf4741) | Run the Windows path checks in [CMake](../cmake/README.md), including the system drive. |
| [0019](https://github.com/spaceface777/cosmopolitan/commit/dcfbbaceafdfefccdfaa5275f16829b185f9f7a0) | Run `spawn_test.c` on Windows. The children must run their file actions and propagate exit status. |
| [0020](https://github.com/spaceface777/cosmopolitan/commit/cbfcacfddbfcabebcffbfb065dbcc799edfa3848) | Run `zipos-unlink.c` with the zip fixture in its header. |
| [0021](https://github.com/spaceface777/cosmopolitan/commit/febeaaeeeffeaecfeccfaa4904925e2f0f62b963) | Run `zoneinfo.c` against the generated zone list. |
| [0022](https://github.com/spaceface777/cosmopolitan/commit/ffaaeffedddafcacfaaad21aa9c6c35a976212a3) | Run the quoted compiler command-line case in [driver.sh](../driver.sh) on Windows. |
| [0023](https://github.com/spaceface777/cosmopolitan/commit/afddcffeebdcadddbaaf55677eff7d310a3bcfc4) | Run `environ_test.c` on Windows. |
| [0024](https://github.com/spaceface777/cosmopolitan/commit/befebbdfccbdcbbdfeda3e1f855676731fdc4cad) | Run `connect_test.c` on Windows. The loopback connection must succeed. |
| [0025](https://github.com/spaceface777/cosmopolitan/commit/afbaecdefbfdbdceafdbcd7c14f609c1c39d7240) | Assemble `fixupobj-ifunc.s` for x86-64 ELF. Run fixupobj and use `llvm-readelf -r` to check that the call changes from `R_X86_64_PC32` to `R_X86_64_PLT32`. |
| [0026](https://github.com/spaceface777/cosmopolitan/commit/ecbbaadfaeeaadfadfaf4bc9b204f7255d5a5bbd) | Use `llvm-readelf -lW` on the AArch64 ThinLTO TLS case in [driver.sh](../driver.sh). Expect RX, R, and RW loads and a `TLS` segment. |
| [0027](https://github.com/spaceface777/cosmopolitan/commit/fcebeabffbafbcdaacef0119c6fea9b106fb0284) | Run `rosetta-threads.c` under Rosetta. |
| [0028](https://github.com/spaceface777/cosmopolitan/commit/ccdcafbddfeaecfbeebc4e0e1f20dfe9cc4081d9) | Run the ThinLTO APE link in [driver.sh](../driver.sh). apelink must locate the entry symbols and the result must run. |
| [0029](https://github.com/spaceface777/cosmopolitan/commit/dfcacaffcbbfafffbced8590531b7f5169cd1545) | Inspect the address of the x86-64 ELF's `.data` start with `llvm-readelf -SW`. Its address must be divisible by 64. |
| [0030](https://github.com/spaceface777/cosmopolitan/commit/ffaebaddebeabfcbbbabc193dce9db163c0a2ae3) | Check the release host matrix. AArch64 links produce Linux and macOS APEs. The Windows PE image is x86-64. |
| [0031](https://github.com/spaceface777/cosmopolitan/commit/effbbebfecefeeadaacadbe5ab51233ffdba3366) | Run `thread-stack.c`. |
| [0032](https://github.com/spaceface777/cosmopolitan/commit/dabecbfdbfcbdbaabebb66916fd5bfc8095c77e4) | Run `apple-private-copy.sh COMPILER LOADER` on Apple Silicon. It checks the private copy and reruns a program after an in-place rewrite. |
| [0033](https://github.com/spaceface777/cosmopolitan/commit/dfacdfdadacabfccdecd8759426f3fed3b79912d) | Run the arm64-only APE case in [driver.sh](../driver.sh). Expect the APE prologue and a runnable program. |
| [0034](https://github.com/spaceface777/cosmopolitan/commit/ecdbebaaeebaabbbabffcb7da4336c9b998ae4f4) | Link the tiny-mode program in [driver.sh](../driver.sh). Its `.zip` section must lack `SHF_ALLOC` even when empty. |
| [0035](https://github.com/spaceface777/cosmopolitan/commit/feacbacbbbfabffdfdad2922ddcb20dc95db5d65) | Compile `wchar-minimums.c` with the distribution Clang and libc headers. |
| [0036](https://github.com/spaceface777/cosmopolitan/commit/cefbfbeeaedfcdbcdacd956dbaeb6cf60718f1cc) | Stress the nsync mutex handoff with concurrent unlock, reacquire, and destroy. A valid handoff must neither hang nor access a retired mutex. Scheduling affects reproduction. |
| [0037](https://github.com/spaceface777/cosmopolitan/commit/feecdaecfcdbdffdebdaf7a07f85402476e1405b) | On Linux, run `thread-stack-mapping.c`. The middle of the new thread's stack must be mapped even before the thread touches it. |
| [0038](https://github.com/spaceface777/cosmopolitan/commit/aabecfbdeeaaaabacaab380081e9e4e15ea652ac) | Run `closefrom-xnu.c` with a high open-file limit. Compare time and descriptor results. |
| [0039](https://github.com/spaceface777/cosmopolitan/commit/bafbfebabbfefaefcaae8eed220cd81443a9fc6f) | Run `utimensat-xnu.c`. |
| [0040](https://github.com/spaceface777/cosmopolitan/commit/ddbeafdbcbdcdeaedfedd656816f06f2d19cc24a) | On Linux, stress a moving `mremap` while other threads map freed addresses. Run `mremap-shrink.c` for the in-place case. Both cases must permit reuse of the old range. |
| [0041](https://github.com/spaceface777/cosmopolitan/commit/ffcdedcdaddddbcdcaea2d7a08d69975d51f0573) | On Linux, run `main-stack-range.c` across several startup layouts. The reported stack range must contain a local variable. |
| [0042](https://github.com/spaceface777/cosmopolitan/commit/abeaffddecfefacfbfdec5aba12edf9ce6b10ce7) | Inspect a packaged executable with `zipinfo -v`. Its assets must use the stored method when linked with `apelink -0`. |
| [0043](https://github.com/spaceface777/cosmopolitan/commit/baebefaadfebfadeafbd7a804ef78f9e71500980) | Run `uname-aarch64.c` on Apple Silicon. |
| [0044](https://github.com/spaceface777/cosmopolitan/commit/ebcccaccabddaafdfffa795654e19b44c135ea4f) | Link a tiny program with an empty `.zip` through apelink. Use the tiny-mode case in [driver.sh](../driver.sh). |
| [0045](https://github.com/spaceface777/cosmopolitan/commit/ceeaccfaffefddacfdee3a2283b1fb97d6202df1) | Run `getauxval-pagesz.c`. |
| [0046](https://github.com/spaceface777/cosmopolitan/commit/efdcafeacbbdccbcebec70c84ad2762ff0e20505) | Run `clock-nanosleep-windows.c` on native Windows. |
| [0047](https://github.com/spaceface777/cosmopolitan/commit/fecaebedcdbcdfbbcecb5d9e1a9bb7576491fd4c) | On macOS 26 Apple Silicon, compile `ape-fork.c` as a fixed-address APE. Run it under the loader. Repeat within a short time budget because different layouts can hide the collision. |
| [0048](https://github.com/spaceface777/cosmopolitan/commit/cbdabddbedfbadbdbecf1066e76a30b704de1c81) | Run the versioned-loader install and fallback checks in [dist/test.sh](../../dist/test.sh). |
| [0049](https://github.com/spaceface777/cosmopolitan/commit/eafcecfffbefbabbebccfaef18de009e73d7d433) | Run `strtol-spaces.c`. |
| [0050](https://github.com/spaceface777/cosmopolitan/commit/effebffafaedbaddbffb7f3c5d9141fa9a560211) | On Apple Silicon, run the universal-loader checks in [dist/test.sh](../../dist/test.sh): a program installs `bin/ape.macho`'s universal loader, natively and under Rosetta. After the Rosetta install, a program must report `aarch64`. An x86-64 program from `ape.S` must leave `$TMPDIR/.ape-1.12` absent and itself unchanged. |
| [0051](https://github.com/spaceface777/cosmopolitan/commit/abdedbeafeadaafbaced480b184dd11dac892dea) | Run the process-name checks in [dist/test.sh](../../dist/test.sh): from a shell and from a cosmo program, `ps -o comm=` names the program, not the loader. |
| [0052](https://github.com/spaceface777/cosmopolitan/commit/bfabcddaeffceddedccacf3cad00a2beaa72bc55) | Run `execve_test.c` on macOS. The zipos APE cases must exit with 42. |

## Verified upstream matrix

GCC 14.1.0 from the checksum-verified cosmocc 4.0.2 archive compiled all probes
on Apple Silicon. The x86-64 Mach-O APE loader ran them under Rosetta on macOS 27.2.1.
The unmodified source baseline was
[`6d26dd25c8a0`](https://github.com/jart/cosmopolitan/commit/6d26dd25c8a03c32661c4cb5545b96aa69e7af2d).
Each patched run rebuilt `cosmopolitan.a` with only its own patch, then rebuilt
and relinked the same probe.

| Probe | 4.0.2 libc | Upstream master | Master with patch |
|---|---|---|---|
| Page size | 0 vs 4096 | 0 vs 4096 | 4096 vs 4096 |
| OpenZFS directory | unexpected entry | unexpected entry | one entry named `entry` |
| Symlink timestamp | operation unsupported | operation unsupported | `1234567891.123456789` |
| Unbuffered `getdelim` | returned 2 | returned −1 | returned 2 |
| Default stack size | 81920 | 81920 | 8388608 |

The page-size, OpenZFS, and timestamp failures met the three-build rule.
`getdelim` is a regression on master relative to 4.0.2. The stack-size change
is distribution policy. The Windows deadline test still needs native Windows.

For the release leg, use the official driver's headers and libraries:

```sh
"$STOCK/bin/x86_64-unknown-cosmo-cc" -O2 "$PROBE" -o probe.com
arch -x86_64 "$STOCK/bin/ape-x86_64.macho" ./probe.com
```

For the other two legs, build in the upstream source directory. Set `STOCK`
and `PROBE` to absolute paths. On Apple Silicon, set `ZIPOBJ` in the make
command to a wrapper that runs the official zipobj through the x86-64 loader.
The native Arm slice of the 4.0.2 zipobj could not map its output on this Mac.

```sh
export STOCK
cat > zipobj-x86_64 <<'SH'
#!/bin/sh
exec arch -x86_64 "$STOCK/bin/ape-x86_64.macho" "$STOCK/bin/zipobj" "$@"
SH
chmod +x zipobj-x86_64
out=o/x86_64
sh "$STOCK/bin/make" -j6 m=x86_64 COSMOCC="$STOCK" \
  TOOLCHAIN="$STOCK/bin/x86_64-linux-cosmo-" \
  ZIPOBJ="$PWD/zipobj-x86_64" \
  "$out/cosmopolitan.a" "$out/ape/ape.lds" "$out/libc/crt/crt.o" \
  "$out/ape/ape-no-modify-self.o"
"$STOCK/bin/x86_64-unknown-cosmo-cc" -O2 -I "$PWD/libc/isystem" \
  -I "$PWD" -c "$PROBE" -o probe.o
sh "$STOCK/bin/x86_64-linux-cosmo-gcc" -static -no-pie -nostdlib -fuse-ld=bfd \
  -Wl,--gc-sections,-z,common-page-size=4096,-z,max-page-size=16384 \
  -Wl,-T,"$out/ape/ape.lds" "$out/ape/ape-no-modify-self.o" \
  "$out/libc/crt/crt.o" probe.o "$out/cosmopolitan.a" -o probe.elf
arch -x86_64 "$STOCK/bin/ape-x86_64.macho" ./probe.elf
```
