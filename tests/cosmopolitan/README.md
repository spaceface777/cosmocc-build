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
| [0007](https://github.com/spaceface777/cosmopolitan/commit/febaadbebeecaffeeafab48a693aacf4e1ce7acf) | Run `exec-exit.c` directly from native PowerShell. |
| [0008](https://github.com/spaceface777/cosmopolitan/commit/badffbbcbddacffadfadaf68ebd1c03b9926da5d) | Run the same program with `exec` from native PowerShell. |
| [0009](https://github.com/spaceface777/cosmopolitan/commit/eceebefdeeadbdeceaaf53c52bf4aa69df0275e7) | Activate with `--path=replace` and build a program as in the Unix installer and POSIX smoke tests. |
| [0010](https://github.com/spaceface777/cosmopolitan/commit/affcceefcbbfbbbbaeaeb96ec3be98c76c552c1a) | Run the native loader fallback checks in [dist/test.sh](../../dist/test.sh). Use a clean home and an activated bundle. |
| [0011](https://github.com/spaceface777/cosmopolitan/commit/cdeaeeddaadafabcfaee125473a959d3e61480c7) | Run `unmapviewoffile2.c` on Windows. It must print `ok`. |
| [0012](https://github.com/spaceface777/cosmopolitan/commit/ebaaeacfbcfcbbaedaef1631418e805412cf8ddc) | On Windows and on Wine, run the `mmap`, `munmap`, `mprotect`, `mremap`, `posix_madvise` and `fork` tests. On Windows, also stress `fork` with shared and file mappings, for example redbean with parallel requests to a Lua page that uses `unix.mapshared` and SQLite. On Windows, `mmap_test` must also grow a shared file with adjacent `MAP_FIXED` views past 64 KiB, as `zipobj` does. |
| [0013](https://github.com/spaceface777/cosmopolitan/commit/efddfafebdafcaceeedc06c313d2c6bcd4a20b1c) | On Windows, use `CreateProcessW` with a quoted `C:/...` executable name as the first command-line word. The child must see the POSIX path in `argv[0]`. |
| [0014](https://github.com/spaceface777/cosmopolitan/commit/cdcdadbaecdbffdfadff3a9afd82c36c0724546f) | Run `shebang_test.c` on Windows with no physical `/bin`. |
| [0015](https://github.com/spaceface777/cosmopolitan/commit/bdbaadefdfecdaffbfab261d9061fbb086c738fa) | Run the orphan writable section case in [driver.sh](../driver.sh). Both driver paths must pass `pecheck`. |
| [0016](https://github.com/spaceface777/cosmopolitan/commit/cbcacbbbcfffbababedffd304c23bfb365d93961) | Run the POSIX path argument case in `shebang_test.c` on Windows. |
| [0017](https://github.com/spaceface777/cosmopolitan/commit/abcadfcccbeffccdddea857ade31ca5aadd22958) | Run the missing parent directory case in `shebang_test.c` on Windows. |
| [0018](https://github.com/spaceface777/cosmopolitan/commit/ffdcbfbafeecdcdbecbadd5da0e785b50501d8b4) | Run the Windows path checks in [CMake](../cmake/README.md), including the system drive. |
| [0019](https://github.com/spaceface777/cosmopolitan/commit/efcdbbcbfdabfddfeaba0cfbcf10d89288115a59) | Run `spawn_test.c` on Windows. The children must run their file actions and propagate exit status. |
| [0020](https://github.com/spaceface777/cosmopolitan/commit/efcebfcabdcadaaeecadd6c1658c9902df6b70bc) | Run `zipos-unlink.c` with the zip fixture in its header. |
| [0021](https://github.com/spaceface777/cosmopolitan/commit/dfcaefcebcbceffccaaf6a6d09db3f6e7a28f804) | Run `zoneinfo.c` against the generated zone list. |
| [0022](https://github.com/spaceface777/cosmopolitan/commit/abcfbfeadaaeeabaedea97111a171b215ac6cef2) | Run the quoted compiler command-line case in [driver.sh](../driver.sh) on Windows. |
| [0023](https://github.com/spaceface777/cosmopolitan/commit/ecfddfcafeccdbafefece378fef42284456ec8cb) | Run `environ_test.c` on Windows. |
| [0024](https://github.com/spaceface777/cosmopolitan/commit/acdfbbadaffebefcbcdfe09352de2b5ce68b6004) | Run `connect_test.c` on Windows. The loopback connection must succeed. |
| [0025](https://github.com/spaceface777/cosmopolitan/commit/ccefffecdfdfdfeefdec7ab3fb514de65c93a0d8) | Assemble `fixupobj-ifunc.s` for x86-64 ELF. Run fixupobj and use `llvm-readelf -r` to check that the call changes from `R_X86_64_PC32` to `R_X86_64_PLT32`. |
| [0026](https://github.com/spaceface777/cosmopolitan/commit/eeddbeeeaddffbdebfabcac81e3c43a7303064d2) | Use `llvm-readelf -lW` on the AArch64 ThinLTO TLS case in [driver.sh](../driver.sh). Expect RX, R, and RW loads and a `TLS` segment. |
| [0027](https://github.com/spaceface777/cosmopolitan/commit/bacbcefaeecabaaabacb683297b5cb5b1c605a33) | Run `rosetta-threads.c` under Rosetta. |
| [0028](https://github.com/spaceface777/cosmopolitan/commit/ccaaecbadddebdaefdeaee70395429948212ba38) | Run the ThinLTO APE link in [driver.sh](../driver.sh). apelink must locate the entry symbols and the result must run. |
| [0029](https://github.com/spaceface777/cosmopolitan/commit/dfbbcbcbccdedccbebcf9c632f08642528bc951a) | Inspect the address of the x86-64 ELF's `.data` start with `llvm-readelf -SW`. Its address must be divisible by 64. |
| [0030](https://github.com/spaceface777/cosmopolitan/commit/baaedafeddccacfcceadb463765faa324e2d563d) | Check the release host matrix. AArch64 links produce Linux and macOS APEs. The Windows PE image is x86-64. |
| [0031](https://github.com/spaceface777/cosmopolitan/commit/dcecdcfdfdccbfdeadbb4493d9d452b7da7dc146) | Run `thread-stack.c`. |
| [0032](https://github.com/spaceface777/cosmopolitan/commit/fecbafcffceaffaacfea5ae7f5c3a38963e1466c) | Run `apple-private-copy.sh COMPILER LOADER` on Apple Silicon. It checks the private copy and reruns a program after an in-place rewrite. |
| [0033](https://github.com/spaceface777/cosmopolitan/commit/bcbfdcbbcdecfeedffdf025adc1a27096c801761) | Run the arm64-only APE case in [driver.sh](../driver.sh). Expect the APE prologue and a runnable program. |
| [0034](https://github.com/spaceface777/cosmopolitan/commit/baefcebebefbbecbedad5f7c6fb926ce1f80463b) | Link the tiny-mode program in [driver.sh](../driver.sh). Its `.zip` section must lack `SHF_ALLOC` even when empty. |
| [0035](https://github.com/spaceface777/cosmopolitan/commit/bedfcdeeaceacccdcdfa7521f5ef332f509277e7) | Compile `wchar-minimums.c` with the distribution Clang and libc headers. |
| [0036](https://github.com/spaceface777/cosmopolitan/commit/cffddbadafaadefdacad13571558bd7a7299aedf) | Stress the nsync mutex handoff with concurrent unlock, reacquire, and destroy. A valid handoff must neither hang nor access a retired mutex. Scheduling affects reproduction. |
| [0037](https://github.com/spaceface777/cosmopolitan/commit/bafbbddcaaefbddbabdd688a2e4ffe38101a6ed1) | On Linux, run `thread-stack-mapping.c`. The middle of the new thread's stack must be mapped even before the thread touches it. |
| [0038](https://github.com/spaceface777/cosmopolitan/commit/ddcebbcbfaacbbffeace50e140bd4d7438cd4b59) | Run `closefrom-xnu.c` with a high open-file limit. Compare time and descriptor results. |
| [0039](https://github.com/spaceface777/cosmopolitan/commit/efeacbefcfdfffececda1545e8d439f5bd047b83) | Run `utimensat-xnu.c`. |
| [0040](https://github.com/spaceface777/cosmopolitan/commit/ddbabfcaabbfcefdffdc194d3191ff72f648e4a2) | On Linux, stress a moving `mremap` while other threads map freed addresses. Run `mremap-shrink.c` for the in-place case. Both cases must permit reuse of the old range. |
| [0041](https://github.com/spaceface777/cosmopolitan/commit/dcedfafcbdfafeceedfdc2a40701da05100429e4) | On Linux, run `main-stack-range.c` across several startup layouts. The reported stack range must contain a local variable. |
| [0042](https://github.com/spaceface777/cosmopolitan/commit/aecababdecdafcffdaddfb56ffe40304a3cefac1) | Inspect a packaged executable with `zipinfo -v`. Its assets must use the stored method when linked with `apelink -0`. |
| [0043](https://github.com/spaceface777/cosmopolitan/commit/ebdebddfadcebafdeefae0e945c6cedb9d8843f2) | Run `uname-aarch64.c` on Apple Silicon. |
| [0044](https://github.com/spaceface777/cosmopolitan/commit/ffacafdaddcaafdbdfba2ec01ac84d0ba2972115) | Link a tiny program with an empty `.zip` through apelink. Use the tiny-mode case in [driver.sh](../driver.sh). |
| [0045](https://github.com/spaceface777/cosmopolitan/commit/bcbfcceeeeabfaafcafba5a58802277217de2a1c) | Run `getauxval-pagesz.c`. |
| [0046](https://github.com/spaceface777/cosmopolitan/commit/effbeecbaecdababdeab3df025bf27f0ea922a34) | Run `clock-nanosleep-windows.c` on native Windows. |
| [0047](https://github.com/spaceface777/cosmopolitan/commit/bedbcedeebdcbfcfccbd407381cbd41307f0e0f5) | On macOS 26 Apple Silicon, compile `ape-fork.c` as a fixed-address APE. Run it under the loader. Repeat within a short time budget because different layouts can hide the collision. |
| [0048](https://github.com/spaceface777/cosmopolitan/commit/fcfcecbddcbacaececac92a94e0d48f9c70f6378) | Run the versioned-loader install and fallback checks in [dist/test.sh](../../dist/test.sh). |
| [0049](https://github.com/spaceface777/cosmopolitan/commit/dbcafabddfefbacdbbbf25ee9f5b58afb3f9a3fe) | Run `strtol-spaces.c`. |
| [0050](https://github.com/spaceface777/cosmopolitan/commit/aacebcafdbdcbacfaffc471be46ad09a48123d71) | On Apple Silicon, run the universal-loader checks in [dist/test.sh](../../dist/test.sh): a program installs `bin/ape.macho`'s universal loader, natively and under Rosetta. After the Rosetta install, a program must report `aarch64`. An x86-64 program from `ape.S` must install `bin/ape.macho` as `$TMPDIR/.ape-1.12` and leave itself unchanged. `build/bootstrap/ape-arm64.sh` must report the prebuilt loader reproducible. |
| [0051](https://github.com/spaceface777/cosmopolitan/commit/ddbdbfedfebdafcdcdfb0a91028b7913a7b9d5f9) | Run the process-name checks in [dist/test.sh](../../dist/test.sh): from a shell and from a cosmo program, `ps -o comm=` names the program, not the loader. A cosmo program must start `package.ape` three times in a row, also with a stale clone `.ape-1.12.d/package.ape`. |
| [0052](https://github.com/spaceface777/cosmopolitan/commit/edabbadacefeffabfcaafdb08a2c2a86cc7329b2) | Run `execve_test.c` on macOS. The zipos APE cases must exit with 42. |
| [0053](https://github.com/spaceface777/cosmopolitan/commit/feccebebeffdaedadcfb4e039e5ec5b7800939ed) | Link `kprintf_test` as a fat APE. Its PE must import what the build's APE imports (107 functions), and it must pass on Windows on ARM64, natively and with `COSMO_EMULATE`. |
| [0054](https://github.com/spaceface777/cosmopolitan/commit/cfadbadebbfeddcffbec1f7b9cf3dbb033b8b799) | Run a fat `makecontext_test` on x86-64 Linux with addr2line on PATH and no `.dbg` file. The crash log must name `itsatrap`, `runcontext` and `makecontext_backtrace`. |
| [0055](https://github.com/spaceface777/cosmopolitan/commit/babccaeefdabccbabcaf292a874f4769c13fca3d) | On Windows on ARM64, run `pending_signal_execve_test.c` as an x86-64 program under emulation, and the signal, wait, exec, spawn and fork tests natively and emulated. |
| [0056](https://github.com/spaceface777/cosmopolitan/commit/eccdecbbfcdaecaaaffbee0666625aff095be408) | Run `zipos_test` 1000 times on x86-64 Linux. None may fail. |
| [0057](https://github.com/spaceface777/cosmopolitan/commit/aefdbbefabebbadcbfbb8e79f16db5ffc1db202a) | Run `package.sh` and compare its output with cosmocc-4.0.2.zip: it must have every path and the same symlinks, and its other paths must come from the newer tree. |
| [0058](https://github.com/spaceface777/cosmopolitan/commit/cfbfbbadccfddecbdaad72af0f34bdb430a45c2e) | Build and run `test/libcxx/float16_test` on AArch64: it fails to compile without the change. |
| [0059](https://github.com/spaceface777/cosmopolitan/commit/bafacdbccffeffcdeffe759ab990c235e1fcde04) | Build and run `test/libcxx/errc17_test` (C++17) on AArch64: it fails to compile without the change; `errc_test` and `filesystem_test` still pass. |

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
