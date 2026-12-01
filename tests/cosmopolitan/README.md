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
| [0025](https://github.com/spaceface777/cosmopolitan/commit/ccefffecdfdfdfeefdec7ab3fb514de65c93a0d8) | Assemble `fixupobj-ifunc.s` for x86-64 ELF. Run fixupobj and use `llvm-readelf -r` to check that the call changes from `R_X86_64_PC32` to `R_X86_64_PLT32`. (0115 removes this pass: the libc applies the IRELATIVE relocations, and `irelative_test` calls a local ifunc through `R_X86_64_PC32`.) |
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
| [0060](https://github.com/spaceface777/cosmopolitan/commit/fddcacabbdcdefedefacf325980cf97cb7b16306) | On Windows on ARM64, run `sig_test` natively: it moves a thread with `SetThreadContext()` through the ARM64 registers. |
| [0061](https://github.com/spaceface777/cosmopolitan/commit/aefabbafafbfdfcdbdfe261682c2dbce82015faa) | On Windows on ARM64, run the AArch64 tests natively (the `thin` set, [run 46522376452](https://github.com/spaceface777/cosmopolitan/actions/runs/46522376452)). |
| [0062](https://github.com/spaceface777/cosmopolitan/commit/dcbadefbebbccacfbeabf87a09318e47dae8c7c4) | On Windows on ARM64, run the AArch64 tests natively (the `thin` set, [run 46522376452](https://github.com/spaceface777/cosmopolitan/actions/runs/46522376452)). |
| [0063](https://github.com/spaceface777/cosmopolitan/commit/fbacfcafbacccdbbddcc54827cc46890a6d94f9a) | Build the AArch64 libc: the Windows sources compile for AArch64, and the x86-64 build is unchanged. |
| [0064](https://github.com/spaceface777/cosmopolitan/commit/daaeefaffedbecdeadee10a526b840e5ced4813a) | On Windows on ARM64, run the AArch64 tests natively (the `thin` set, [run 46522376452](https://github.com/spaceface777/cosmopolitan/actions/runs/46522376452)). |
| [0065](https://github.com/spaceface777/cosmopolitan/commit/daabcbaceffebedbcabf85664cc658f9702641c8) | On Windows on ARM64, run the AArch64 tests natively (the `thin` set, [run 46522376452](https://github.com/spaceface777/cosmopolitan/actions/runs/46522376452)). |
| [0066](https://github.com/spaceface777/cosmopolitan/commit/adccceeedffbdbbccdbc4a42938abb6a16f29c6d) | Run `libc/nt/master.sh`: the generated import stubs must not change. |
| [0067](https://github.com/spaceface777/cosmopolitan/commit/acedfbdcbdfdafedeeed174d8bd24c172dce4d85) | On Windows on ARM64, run `kprintf_test` natively. |
| [0068](https://github.com/spaceface777/cosmopolitan/commit/eebfffcaaabbbcbefffafb0e6e3462f649147794) | On Windows on ARM64, run the AArch64 tests natively (the `thin` set, [run 46522376452](https://github.com/spaceface777/cosmopolitan/actions/runs/46522376452)). |
| [0069](https://github.com/spaceface777/cosmopolitan/commit/eaaabeeaacdbebcdedece3370425a3963236525d) | On Windows on ARM64, run the AArch64 tests natively (the `thin` set, [run 46522376452](https://github.com/spaceface777/cosmopolitan/actions/runs/46522376452)). |
| [0070](https://github.com/spaceface777/cosmopolitan/commit/cfbbddccccbfdaeeeedc9cf623090419446f35e8) | On Windows on ARM64, run the AArch64 tests natively (the `thin` set, [run 46522376452](https://github.com/spaceface777/cosmopolitan/actions/runs/46522376452)). |
| [0071](https://github.com/spaceface777/cosmopolitan/commit/cfffbbeabaecfdcffeeb7482c70d79ce9b0cf93e) | On Windows on ARM64, run the AArch64 tests natively (the `thin` set, [run 46522376452](https://github.com/spaceface777/cosmopolitan/actions/runs/46522376452)). |
| [0072](https://github.com/spaceface777/cosmopolitan/commit/ececcbffedebbceafcbcfd8e2b14b4c72f27b4c9) | On Windows on ARM64, run the AArch64 tests natively (the `thin` set, [run 46522376452](https://github.com/spaceface777/cosmopolitan/actions/runs/46522376452)). |
| [0073](https://github.com/spaceface777/cosmopolitan/commit/ddeabafdcaabcfcbdffa3b031446a7b9a39eebb2) | On Windows on ARM64, run the AArch64 tests natively (the `thin` set, [run 46522376452](https://github.com/spaceface777/cosmopolitan/actions/runs/46522376452)). |
| [0074](https://github.com/spaceface777/cosmopolitan/commit/aadacccafcbeaededbccbcbd2429d470e5a9e1df) | On Windows on ARM64, run the AArch64 tests natively (the `thin` set, [run 46522376452](https://github.com/spaceface777/cosmopolitan/actions/runs/46522376452)). |
| [0075](https://github.com/spaceface777/cosmopolitan/commit/adfafcedcdfffbafbbce229a69977daf4b96af22) | On Windows on ARM64, run the AArch64 tests natively (the `thin` set, [run 46522376452](https://github.com/spaceface777/cosmopolitan/actions/runs/46522376452)). |
| [0076](https://github.com/spaceface777/cosmopolitan/commit/edaafafcfedbdccadafec5b958a9023a670601a6) | On Windows on ARM64, run the AArch64 tests natively (the `thin` set, [run 46522376452](https://github.com/spaceface777/cosmopolitan/actions/runs/46522376452)). |
| [0077](https://github.com/spaceface777/cosmopolitan/commit/bbaacecbefebbccbdbcbfd50cf8bd7866d89496f) | On Windows on ARM64, run the AArch64 tests natively (the `thin` set, [run 46522376452](https://github.com/spaceface777/cosmopolitan/actions/runs/46522376452)). |
| [0078](https://github.com/spaceface777/cosmopolitan/commit/cbfbcffadbcfefbdfdcafb57b222da146b0e2810) | On Windows on ARM64, run the AArch64 tests natively (the `thin` set, [run 46522376452](https://github.com/spaceface777/cosmopolitan/actions/runs/46522376452)). |
| [0079](https://github.com/spaceface777/cosmopolitan/commit/dbcaecdcbbbfadbccadd524d8bb2d3a760b9be48) | On Windows on ARM64, run the AArch64 tests natively (the `thin` set, [run 46522376452](https://github.com/spaceface777/cosmopolitan/actions/runs/46522376452)). |
| [0080](https://github.com/spaceface777/cosmopolitan/commit/accdcdbddebbfbdebbff6c10043a1ab504611106) | On Windows on ARM64, run the AArch64 tests natively (the `thin` set, [run 46522376452](https://github.com/spaceface777/cosmopolitan/actions/runs/46522376452)). |
| [0081](https://github.com/spaceface777/cosmopolitan/commit/dfbadeeecbbccfeadade03272fdc34ce59e3aa53) | On Windows on ARM64, run the AArch64 tests natively (the `thin` set, [run 46522376452](https://github.com/spaceface777/cosmopolitan/actions/runs/46522376452)). |
| [0082](https://github.com/spaceface777/cosmopolitan/commit/ffffbbdaeebacedfbffac3f5dd99b74ccb9add26) | On Windows on ARM64, run the AArch64 tests natively (the `thin` set, [run 46522376452](https://github.com/spaceface777/cosmopolitan/actions/runs/46522376452)). |
| [0083](https://github.com/spaceface777/cosmopolitan/commit/becbfabdaadfafedeabd9e982c62cdf48ea48fe1) | On Windows on ARM64, run the AArch64 tests natively (the `thin` set, [run 46522376452](https://github.com/spaceface777/cosmopolitan/actions/runs/46522376452)). |
| [0084](https://github.com/spaceface777/cosmopolitan/commit/bcbeffccacaddefabfdf62908eb7a98cd652cbc4) | Run `libc/nt/master.sh`: the generated import stubs must not change. |
| [0085](https://github.com/spaceface777/cosmopolitan/commit/cfeedebdbdaddbdccfcda8a2c6715c15ecc7d910) | On Windows on ARM64, run the `fork` tests natively, with shared and file mappings ([run 46522376452](https://github.com/spaceface777/cosmopolitan/actions/runs/46522376452)). |
| [0086](https://github.com/spaceface777/cosmopolitan/commit/cdbeeedaacfeecbbaadb29897e9b83ae03a48c7c) | On Windows on ARM64, run a program through `ape-arm64.exe PROGRAM` 10000 times, and with a test build that fails the reservation (`APE_TEST_RETRY`): it starts again and the program runs, with its exit code. |
| [0087](https://github.com/spaceface777/cosmopolitan/commit/acbfcfadeddafaebdcae9065253a8a8be55742f0) | Link a fat and an AArch64-only APE with `apelink -W`. `pecheck` must pass for both. The fat one must have `.ape/ape-arm64.exe` in its zip. |
| [0088](https://github.com/spaceface777/cosmopolitan/commit/bbfafceeecabeafedffd41cd3a225006a14b1043) | On Windows on ARM64, run the fat tests (the `fat` set, [run 46522376452](https://github.com/spaceface777/cosmopolitan/actions/runs/46522376452)): their AArch64 programs run natively. |
| [0089](https://github.com/spaceface777/cosmopolitan/commit/ffdbabebfddbdabeeabee5503aa850b418a48ad1) | On Windows on ARM64, spawn a fat APE from a native program (`spawn`, `posix_spawn` and `execve` tests in the `fat` set, [run 46522376452](https://github.com/spaceface777/cosmopolitan/actions/runs/46522376452)). |
| [0090](https://github.com/spaceface777/cosmopolitan/commit/ffeabebffcdcbdfbceeafb4e11531bda37ea7ee2) | Run `tool/cosmocc/package.sh`: `bin/ape-arm64.exe` must be in the package. |
| [0091](https://github.com/spaceface777/cosmopolitan/commit/ddaefacdbcccafdfabdcd6b7ba08c72c6fd649b7) | On Windows on ARM64, run `ape-arm64.exe hello.elf` with an AArch64 ELF program. It must print `hello world`. |
| [0092](https://github.com/spaceface777/cosmopolitan/commit/bedcfccffdefaaafbffd83bad5748846cdc0b6ae) | On Windows, start Python with stderr on a pipe that it can't read, as OpenSSH gives one. `fstat` must not report a directory, and Python must start. |
| [0093](https://github.com/spaceface777/cosmopolitan/commit/bfcacdcffdfeacfbfddb74a84dc41ee7f37620e3) | On Windows, `getuid()` must return the same value in two processes of one user. |
| [0094](https://github.com/spaceface777/cosmopolitan/commit/edafbceedaafdbebccffc797db9e895e2f6527af) | On Windows, with `USERNAME` set and `USER` unset, a program must see `$USER`. |
| [0095](https://github.com/spaceface777/cosmopolitan/commit/abadfabcaeaffcaeeeec76865371d2ebad6900a0) | On Windows, run `fork_test`. |
| [0096](https://github.com/spaceface777/cosmopolitan/commit/feadaefdbabfaccebecd2d3664e754660c022814) | Run `vfork_test` on AArch64 Linux and on Windows. `errno` must keep the parent's value after the child. |
| [0097](https://github.com/spaceface777/cosmopolitan/commit/cddefaccededceeffddb300e9c2398d85b64537d) | Run `utimensat_test` on macOS. |
| [0098](https://github.com/spaceface777/cosmopolitan/commit/ddcaeeedbbdfbfdddbba55b6a55d06afcf0cb138) | On Windows, run `sigaltstack_test`. |
| [0099](https://github.com/spaceface777/cosmopolitan/commit/dadfcaadabefcabceedc8ff1e560d3d040c6ac1a) | On Windows, with the temporary directory under an 8.3 short name (`RUNNER~1` on GitHub's runners), run `fchdir_test`. |
| [0100](https://github.com/spaceface777/cosmopolitan/commit/edddecffadeddffabfbd948671726d2bd1621fcb) | On Windows, `write()` a file from a buffer shorter than the size. It must fail with `EFAULT`, not `EMSGSIZE`. |
| [0101](https://github.com/spaceface777/cosmopolitan/commit/adcefaaadeadeeebbdfeabc22099b852763964f8) | On Windows, run `stackoverflow1_test` to `stackoverflow3_test` and `sigaltstack_test`. |
| [0102](https://github.com/spaceface777/cosmopolitan/commit/decfaabbecaceffaaeaf873ea1240044d74cbeee) | Run the long double tests on Windows on ARM64 under x86-64 emulation. They must be skipped there and pass natively on x86-64. |
| [0103](https://github.com/spaceface777/cosmopolitan/commit/fecdaaabccfebacdadfe875338af378ccabbf442) | Link the tests as fat APEs: tests that embed programs must find them under `/zip/ARCH/` ([run 46522376452](https://github.com/spaceface777/cosmopolitan/actions/runs/46522376452)). |
| [0104](https://github.com/spaceface777/cosmopolitan/commit/eacfeffcaafdfeaceadee0eab57ef24519612eba) | Run `signal_alarm_race_test` under load, for example with every core busy. |
| [0105](https://github.com/spaceface777/cosmopolitan/commit/aebfeaeefaffccbbefec26c6ad2fca7de551d0ed) | On Linux, build the tree with Landlock: `make` must find the cosmocc that it uses. |
| [0106](https://github.com/spaceface777/cosmopolitan/commit/adfeabbcddabededefcb31345c92732ce1d6dc35) | On Windows on ARM64, rebuild a program that just ran under emulation. `unlink` must succeed after XtaCache lets go of it. |
| [0107](https://github.com/spaceface777/cosmopolitan/commit/eeacfffaeafecfbaebab937c90109c65cfcbf3ad) | Run `access_test`. It must leave no directory behind. |
| [0108](https://github.com/spaceface777/cosmopolitan/commit/febfabbabbdbbbecaeaadcd107417563908d61c4) | Run `signal_race_edge_cases_test` 100 times under load. |
| [0109](https://github.com/spaceface777/cosmopolitan/commit/cdceeeabedacfdfacadfb2fb686afa0b6570f01a) | Push to the fork's `winarm64` branch: `.github/workflows/test.yml` runs the tests on every GitHub-hosted runner ([run 46522376452](https://github.com/spaceface777/cosmopolitan/actions/runs/46522376452)). |
| [0110](https://github.com/spaceface777/cosmopolitan/commit/bbbfaaabdacebebecaef58e8401b7680ce06f2a0) | Run `sem_reopen_test`, which opens a semaphore from processes other than its creator's. With the release's libc, the QA reports' `sem_reopen.c` reopens 100 as 0 or 122, and Python's `multiprocessing` pools hang with `spawn`. |
| [0111](https://github.com/spaceface777/cosmopolitan/commit/dfafbfaabbcfdbcdbceeab157fad0e52894d6dad) | Run `buffering_test`. On Linux, under strace, a program makes one `write` to a pipe or a file, one a line on a terminal (`script`) and under GNU `stdbuf -oL`, and none buffered under `stdbuf -o0`. On Windows on ARM64, its output reaches pipes named like mintty's line by line, and another pipe all at once. |
| [0112](https://github.com/spaceface777/cosmopolitan/commit/daddfebecccebfbffbee525d117e5c521903f8de) | Run `buffering_test`. Under strace, `uniq FILE` with stdin on `/dev/null` reads FILE in blocks: 12 reads for 44,000 bytes, against 44,001. |
| [0113](https://github.com/spaceface777/cosmopolitan/commit/cbdcfcbedbecadfffbaf8637b87ce6b2a3296f93) | Run `iso10646_test`: `__STDC_ISO_10646__` is defined, a `wchar_t` is 32 bits, and in `C.UTF-8` `mbrtowc` decodes U+1F600 and U+00E9 to their code points. libedit builds without defining it itself. |
| [0114](https://github.com/spaceface777/cosmopolitan/commit/ffaafcafccbecdffdadc10e68dab1b93b6f5772f) | On AArch64, `objdump -d o/aarch64/third_party/openmp/openmp.a` shows no `mrs Xn, tpidr_el0`: 6 before, all now reads of x28. |
| [0115](https://github.com/spaceface777/cosmopolitan/commit/dffbedaeddeffceccdca3a7f2fb8f51f86541b59) | Run `irelative_test` on x86-64: global, local and address-taken `__target_clones__` functions, through the IRELATIVE relocations that the program now applies. With the libc rebuilt, `test/libc/{str,runtime,intrin}` pass on x86-64 Linux, Windows on ARM's emulation and Rosetta (where threads and fixed mappings also fail before), and on AArch64 Linux, macOS and Windows. A GCC program with `__target_clones__` linked without fixupobj, by lld or ld.bfd, runs. |
| [0116](https://github.com/spaceface777/cosmopolitan/commit/afefbafcfefcfbfdadaeacf93ffac6c54370e521) | Make an APE with apelink and start it with `ape - PROG custom-name`: the program's `argv[0]` is `custom-name` (it was the program's path), on Linux and macOS, and `GetProgramExecutableName()` and its `/zip` assets still work. |
| [0117](https://github.com/spaceface777/cosmopolitan/commit/fcbeaeedaefcadddcead0072d500edcb8564ceac) | Link a program with a `zipobj` asset by lld alone, then `zipcopy -f` it: identical to fixupobj's output but for its two ELF header bits, and it reads `/zip/asset.txt`, as an AArch64 APE on Linux, macOS and Windows and an x86-64 APE on Linux, Windows' emulation and Rosetta. Run `zipos_test` and `blake2_test`. |
| [0118](https://github.com/spaceface777/cosmopolitan/commit/cdbefcfaccefdaebdaeba74df89061e86f2e218b) | Run `mb_cur_max_test`: `MB_CUR_MAX` is 1 in the C and POSIX locales and 4 in C.UTF-8, also through `uselocale`, on Linux, macOS (and Rosetta) and Windows (ARM64 and x64). `LC_ALL=C grep -P` runs (it failed with "supports only unibyte and UTF-8 locales"). |
| [0119](https://github.com/spaceface777/cosmopolitan/commit/dbbddecfcabcebcfebac2a1566c20d1453722f81) | Run `memchr_test`, which checks every alignment, length up to 600 and match position against a byte loop, ending at an unreadable page: on Linux x86-64 (AVX2), Rosetta (no AVX2: the SSE2 version), AArch64, macOS and Windows (ARM64 and x64). Time 4 GiB of searches of 256 KiB that end at the last byte on x86-64: about half the time (188 -> 81 ms on an N100). |
| [0120](https://github.com/spaceface777/cosmopolitan/commit/efefddccfcdfbedaedce9524d78cfc9879ebfc97) | Run `getc_unlocked_test` and the other stdio tests on Linux (x86-64, AArch64), macOS (arm64; Rosetta, but for the tests that need threads) and Windows (ARM64, x64). A loop of `getc_unlocked` compiled with `-O2` calls `fgetc_unlocked` only to fill the buffer; reading 64 MiB takes 63 ms, against 109 ms with the call. |
| [0121](https://github.com/spaceface777/cosmopolitan/commit/ddebcbbbadacddabeafafce739bbccedd2d6df5c) | Relink 46 test programs (stdio, memchr, fork, signals, threads and others) with `ld.lld --icf=safe`: it folds only empty `.text` sections, and they pass on Linux x86-64, Windows' x64 emulation and Rosetta. Without the change, it folds identical `.sort.rodata.syscon.*` values (the programs crash at startup on Linux) and DLL import terminators (`fread_test.exe` exits with 0xC0000139 on Windows). |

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
