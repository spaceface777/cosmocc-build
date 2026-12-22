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

The fork's `fork` branch holds these changes as commits on upstream `master` (5.1.0 and
later), grouped by topic. A number is the name of a change, for example "cosmopolitan change
0026". It stays when a rebase moves the change, so the numbers don't follow the branch's order.
A new change gets the next one. These are retired, as upstream has the change or replaced what
it changed: 0011, 0024, 0025, 0056, 0057, 0058 and 0097.

| Change | Check |
|---|---|
| [0001](https://github.com/spaceface777/cosmopolitan/commit/eeeebeaaadfefbefeeeb98ac45dc4b010c701f4c) | Build a libc++ template signature using `std::decay_t<T>` with GCC 16. GCC must emit a symbol for the specialization. |
| [0002](https://github.com/spaceface777/cosmopolitan/commit/abbdbfbbcbcefffbadbb670474d6b21635bb1ca1) | Run `getdelim-unbuffered.c` with unbuffered stdin. |
| [0003](https://github.com/spaceface777/cosmopolitan/commit/fffefcbdbcaaefcbaaaa9f3c42d6572660a7ef7c) | Link a GCC profiling program with libgcov. Run it and check that it writes a nonempty `.gcda`. The compatibility wrapper needs a libgcov installation. |
| [0004](https://github.com/spaceface777/cosmopolitan/commit/aadfdecfdbfffaebffcee92ae2795326e62f0f73) | Run `readdir-xnu.c` on OpenZFS. |
| [0005](https://github.com/spaceface777/cosmopolitan/commit/acbeccabaddcdeceedff69c661a55d9d00a04eb8) | On Linux, set `COSMO_DLOPEN_HELPER` to a prebuilt helper and remove the host compiler from PATH. Load a shared library and call one function. |
| [0006](https://github.com/spaceface777/cosmopolitan/commit/acedabefcceeeeadceff77149e3ef56763e12ebf) | Build a libc++ function with GCC at `-O0`. Inspect disassembly for a call when the ordinary inline fallback applies. |
| [0007](https://github.com/spaceface777/cosmopolitan/commit/bacfcbbefeffffdfaabf601771f9a140f7ef680f) | Run `exec-exit.c` directly from native PowerShell. |
| [0008](https://github.com/spaceface777/cosmopolitan/commit/cacaacecddcabebeffcef8e4aede2d809f82de35) | Run the same program with `exec` from native PowerShell. |
| [0009](https://github.com/spaceface777/cosmopolitan/commit/eadeebaaccbabefadfedebeaf3e2221fb76a2911) | Activate with `--path=replace` and build a program as in the Unix installer and POSIX smoke tests. |
| [0010](https://github.com/spaceface777/cosmopolitan/commit/badcaabcfcfcbbfcfcaf1b69f500d520123bb7c2) | Run the native loader fallback checks in [dist/test.sh](../../dist/test.sh). Use a clean home and an activated bundle. |
| [0012](https://github.com/spaceface777/cosmopolitan/commit/bcdfddddbfcbffbadeab937a40a4bea0201883ab) | On Windows and on Wine, run the `mmap`, `munmap`, `mprotect`, `mremap`, `posix_madvise` and `fork` tests. On Windows, also stress `fork` with shared and file mappings, for example redbean with parallel requests to a Lua page that uses `unix.mapshared` and SQLite. On Windows, `mmap_test` must also grow a shared file with adjacent `MAP_FIXED` views past 64 KiB, as `zipobj` does. |
| [0013](https://github.com/spaceface777/cosmopolitan/commit/bffdadcecdceaacbbbdb7b3319101e7cdeda9383) | On Windows, use `CreateProcessW` with a quoted `C:/...` executable name as the first command-line word. The child must see the POSIX path in `argv[0]`. |
| [0014](https://github.com/spaceface777/cosmopolitan/commit/ecefdcdbccbaddbeabef967b30ec6ade4f0e78fc) | Run `shebang_test.c` on Windows with no physical `/bin`. |
| [0015](https://github.com/spaceface777/cosmopolitan/commit/ebcfdbafddedfcdbcbaa5613a56ea595fa01b37e) | Run the orphan writable section case in [driver.sh](../driver.sh). Both driver paths must pass `pecheck`. |
| [0016](https://github.com/spaceface777/cosmopolitan/commit/eacfabaeacbddafdacfbe72a95d5fcd95d0c5008) | Run the POSIX path argument case in `shebang_test.c` on Windows. |
| [0017](https://github.com/spaceface777/cosmopolitan/commit/cfaedbfffacfbbfffaccbb06f6795e3b58a44713) | Run the missing parent directory case in `shebang_test.c` on Windows. |
| [0018](https://github.com/spaceface777/cosmopolitan/commit/bddddecccffdceeddbebbe3dd05434b24228b4c1) | Run the Windows path checks in [CMake](../cmake/README.md), including the system drive. |
| [0019](https://github.com/spaceface777/cosmopolitan/commit/dfecbbccecaccabbbdbba150043bf2928855ce48) | Run `spawn_test.c` on Windows, also with a `/zip` program. The children must run their file actions and propagate exit status. |
| [0020](https://github.com/spaceface777/cosmopolitan/commit/ffedaccadfbeebecbdfd535891a9a5dd86e24cbc) | Run `zipos-unlink.c` with the zip fixture in its header. |
| [0021](https://github.com/spaceface777/cosmopolitan/commit/aeaedcdecaefdbaaacdab493fb47e12ed138a9e3) | Run `zoneinfo.c` against the generated zone list. |
| [0022](https://github.com/spaceface777/cosmopolitan/commit/bdbbcefccefacccbbadbdd9a610b5ab85bd8dcde) | Run the quoted compiler command-line case in [driver.sh](../driver.sh) on Windows. |
| [0023](https://github.com/spaceface777/cosmopolitan/commit/aaacefacecacdaacadea7e8a2e77c74b4e3f3b99) | Run `environ_test.c` on Windows. |
| [0026](https://github.com/spaceface777/cosmopolitan/commit/adddbbcabdfdeeedafada365ba1e541d3e7f6396) | Use `llvm-readelf -lW` on the AArch64 ThinLTO TLS case in [driver.sh](../driver.sh). Expect RX, R, and RW loads and a `TLS` segment. |
| [0027](https://github.com/spaceface777/cosmopolitan/commit/fabfdeeeccddffcfcbedfced419517b6b4679862) | Run `rosetta-threads.c` under Rosetta. |
| [0028](https://github.com/spaceface777/cosmopolitan/commit/fdddcdfeaeeedeffbdae59606a78c627af2af9b6) | Run the ThinLTO APE link in [driver.sh](../driver.sh). apelink must locate the entry symbols and the result must run. |
| [0029](https://github.com/spaceface777/cosmopolitan/commit/cdafbabbdecbddacdfafd0c98e823edfb1037c56) | Inspect the address of the x86-64 ELF's `.data` start with `llvm-readelf -SW`. Its address must be divisible by 64. |
| [0030](https://github.com/spaceface777/cosmopolitan/commit/ffededdbdbcbfbaeeafcd965238524115a1618d9) | Check the release host matrix. AArch64 links produce Linux and macOS APEs. The Windows PE image is x86-64. |
| [0031](https://github.com/spaceface777/cosmopolitan/commit/aaecebfddebcbcbafffc2565afa4885fe507ee05) | Run `thread-stack.c`. |
| [0032](https://github.com/spaceface777/cosmopolitan/commit/acdadfbacbebeaaacafd6fa8b31b03a19218560f) | Run `apple-private-copy.sh COMPILER LOADER` on Apple Silicon. It checks the private copy and reruns a program after an in-place rewrite. |
| [0033](https://github.com/spaceface777/cosmopolitan/commit/dcbfbecedefadeaceafbbfc3b5732cb282810805) | Run the arm64-only APE case in [driver.sh](../driver.sh). Expect the APE prologue and a runnable program. |
| [0034](https://github.com/spaceface777/cosmopolitan/commit/ddfaccfbacdddadbbdda203ebf46100b316bbc3b) | Link the tiny-mode program in [driver.sh](../driver.sh). Its `.zip` section must lack `SHF_ALLOC` even when empty. |
| [0035](https://github.com/spaceface777/cosmopolitan/commit/cbbdbadacaedecabafbe5697ede628d392a77b42) | Compile `wchar-minimums.c` with the distribution Clang and libc headers. |
| [0036](https://github.com/spaceface777/cosmopolitan/commit/ddebcbebbdaeaebdbbcb9aaed8e3f7b79fabfbd2) | Stress the nsync mutex handoff with concurrent unlock, reacquire, and destroy. A valid handoff must neither hang nor access a retired mutex. Scheduling affects reproduction. |
| [0037](https://github.com/spaceface777/cosmopolitan/commit/edfdcfdcceefafddcfbd86aa692c0248293c04a8) | On Linux, run `thread-stack-mapping.c`. The middle of the new thread's stack must be mapped even before the thread touches it. |
| [0038](https://github.com/spaceface777/cosmopolitan/commit/ccdcabadfbbacedceedd90eb2639e8dc2ba5a963) | Run `closefrom-xnu.c` with a high open-file limit. Compare time and descriptor results. |
| [0039](https://github.com/spaceface777/cosmopolitan/commit/befceaaafecfbecedcff79754b24fba6fb949f93) | Run `utimensat-xnu.c`. |
| [0040](https://github.com/spaceface777/cosmopolitan/commit/cafdbefaadfebedeabfe91196741a379bbd1c084) | On Linux, stress a moving `mremap` while other threads map freed addresses. Run `mremap-shrink.c` for the in-place case. Both cases must permit reuse of the old range. |
| [0041](https://github.com/spaceface777/cosmopolitan/commit/acacafcbbaabbefecfba884e646f7f2771ad9b9a) | On Linux, run `main-stack-range.c` across several startup layouts. The reported stack range must contain a local variable. |
| [0042](https://github.com/spaceface777/cosmopolitan/commit/aeecbdcbfffaadffbdee21a77d3f45a980858db5) | Inspect a packaged executable with `zipinfo -v`. Its assets must use the stored method when linked with `apelink -0`. |
| [0043](https://github.com/spaceface777/cosmopolitan/commit/adecbeebfeadedafdefa0ea022f86fac319e2e3f) | Run `uname-aarch64.c` on Apple Silicon. |
| [0044](https://github.com/spaceface777/cosmopolitan/commit/fbfeddfaefeccdafaafbaf1e0ae1914e619c6353) | Link a tiny program with an empty `.zip` through apelink. Use the tiny-mode case in [driver.sh](../driver.sh). |
| [0045](https://github.com/spaceface777/cosmopolitan/commit/fecfcfadfeddcaedfbea112199b62c33110894ff) | Run `getauxval-pagesz.c`. |
| [0046](https://github.com/spaceface777/cosmopolitan/commit/aceefbddffeecdeebeafacf5307c33d7105a6451) | Run `clock-nanosleep-windows.c` on native Windows. |
| [0047](https://github.com/spaceface777/cosmopolitan/commit/cbdfdcbfeacadabfceecaf0d51cc3e80d86ac4e1) | On macOS 26 Apple Silicon, compile `ape-fork.c` as a fixed-address APE. Run it under the loader. Repeat within a short time budget because different layouts can hide the collision. |
| [0048](https://github.com/spaceface777/cosmopolitan/commit/ceedcbecceaffdfdcbbd09fd140b8c04cab17dd8) | Run the versioned-loader install and fallback checks in [dist/test.sh](../../dist/test.sh). |
| [0049](https://github.com/spaceface777/cosmopolitan/commit/cfbcafafdeaeeaaeacbe8895df4841dbe21973d6) | Run `strtol-spaces.c`. |
| [0050](https://github.com/spaceface777/cosmopolitan/commit/eaeccedfacbcadeeefaf6d1d8c801c162bd21014) | On Apple Silicon, run the universal-loader checks in [dist/test.sh](../../dist/test.sh): a program installs `bin/ape.macho`'s universal loader, natively and under Rosetta. After the Rosetta install, a program must report `aarch64`. An x86-64 program from `ape.S` must install `bin/ape.macho` as `$TMPDIR/.ape-1.12` and leave itself unchanged. `build/bootstrap/ape-arm64.sh` must report the prebuilt loader reproducible. |
| [0051](https://github.com/spaceface777/cosmopolitan/commit/acecfbcafdcbddabacde8333b6bd5cad17fb7d2d) | Run the process-name checks in [dist/test.sh](../../dist/test.sh): from a shell and from a cosmo program, `ps -o comm=` names the program, not the loader. A cosmo program must start `package.ape` three times in a row, also with a stale clone `.ape-1.12.d/package.ape`. |
| [0052](https://github.com/spaceface777/cosmopolitan/commit/fddfcbbcadfbbacdeefe82ba2e97e8081c75b8f5) | Run `execve_test.c` on macOS. The zipos APE cases must exit with 42. |
| [0053](https://github.com/spaceface777/cosmopolitan/commit/cefbfbcefcebaeedbdbffe3ec1d6a8d307283e00) | Link `kprintf_test` as a fat APE. Its PE must import what the build's APE imports (107 functions), and it must pass on Windows on ARM64, natively and with `COSMO_EMULATE`. |
| [0054](https://github.com/spaceface777/cosmopolitan/commit/dddbbfecdbebbfacffeb4501e9df4405674f05ca) | Run a fat `makecontext_test` on x86-64 Linux with addr2line on PATH and no `.dbg` file. The crash log must name `itsatrap`, `runcontext` and `makecontext_backtrace`. |
| [0055](https://github.com/spaceface777/cosmopolitan/commit/fccfbccceccecfffafab5eb8129c5bd49467eb48) | On Windows on ARM64, run `pending_signal_execve_test.c` as an x86-64 program under emulation, and the signal, wait, exec, spawn and fork tests natively and emulated. |
| [0059](https://github.com/spaceface777/cosmopolitan/commit/fcafafbddddbeefedefc754040380fb76e95fa1d) | Build and run `test/libcxx/errc17_test` (C++17) on AArch64: it fails to compile without the change; `errc_test` and `filesystem_test` still pass. |
| [0060](https://github.com/spaceface777/cosmopolitan/commit/becbcfafffefbfcfeafd8555ae123a23c1809496) | On Windows on ARM64, run `sig_test` natively: it moves a thread with `SetThreadContext()` through the ARM64 registers. |
| [0061](https://github.com/spaceface777/cosmopolitan/commit/abfcffdccedccdaabdff57b3b26fd3ccd7c3fc25) | On Windows on ARM64, run the AArch64 tests natively (the `thin` set, [run 46522376452](https://github.com/spaceface777/cosmopolitan/actions/runs/46522376452)). |
| [0062](https://github.com/spaceface777/cosmopolitan/commit/dacdcadadcdcabcfabce91ce1d944f81f2421083) | On Windows on ARM64, run the AArch64 tests natively (the `thin` set, [run 46522376452](https://github.com/spaceface777/cosmopolitan/actions/runs/46522376452)). |
| [0063](https://github.com/spaceface777/cosmopolitan/commit/addbdebfbdbbefcddcdaa2b3931b0fd0edc0da44) | Build the AArch64 libc: the Windows sources compile for AArch64, and the x86-64 build is unchanged. |
| [0064](https://github.com/spaceface777/cosmopolitan/commit/aabfefcfafabfaaaeded6e969b5668a5d358698e) | On Windows on ARM64, run the AArch64 tests natively (the `thin` set, [run 46522376452](https://github.com/spaceface777/cosmopolitan/actions/runs/46522376452)). |
| [0065](https://github.com/spaceface777/cosmopolitan/commit/baafaeeeffaccdfcdede510eff66a402caf6fb81) | On Windows on ARM64, run the AArch64 tests natively (the `thin` set, [run 46522376452](https://github.com/spaceface777/cosmopolitan/actions/runs/46522376452)). |
| [0066](https://github.com/spaceface777/cosmopolitan/commit/afeeeabfddccacaafcdb080fc1594dc3afc99d2c) | Run `libc/nt/master.sh`: the generated import stubs must not change. |
| [0067](https://github.com/spaceface777/cosmopolitan/commit/ffabddcedfeabeddeddea40282a810055c54500a) | On Windows on ARM64, run `kprintf_test` natively. |
| [0068](https://github.com/spaceface777/cosmopolitan/commit/cbcacbecafdceebddfbbf204215d21132dd34cc6) | On Windows on ARM64, run the AArch64 tests natively (the `thin` set, [run 46522376452](https://github.com/spaceface777/cosmopolitan/actions/runs/46522376452)). |
| [0069](https://github.com/spaceface777/cosmopolitan/commit/bbbedabdffbdddebeccd60eeb5ded23106241f6f) | On Windows on ARM64, run the AArch64 tests natively (the `thin` set, [run 46522376452](https://github.com/spaceface777/cosmopolitan/actions/runs/46522376452)). |
| [0070](https://github.com/spaceface777/cosmopolitan/commit/fddafbeabfbbecefbdac4a54a48e41068ddca9e3) | On Windows on ARM64, run the AArch64 tests natively (the `thin` set, [run 46522376452](https://github.com/spaceface777/cosmopolitan/actions/runs/46522376452)). |
| [0071](https://github.com/spaceface777/cosmopolitan/commit/cddacecfaadbadaeeeae68cce18acef530602b95) | On Windows on ARM64, run the AArch64 tests natively (the `thin` set, [run 46522376452](https://github.com/spaceface777/cosmopolitan/actions/runs/46522376452)). |
| [0072](https://github.com/spaceface777/cosmopolitan/commit/cbbbbbcdcaacebecbebd079426e14b5fe15962e4) | On Windows on ARM64, run the AArch64 tests natively (the `thin` set, [run 46522376452](https://github.com/spaceface777/cosmopolitan/actions/runs/46522376452)). |
| [0073](https://github.com/spaceface777/cosmopolitan/commit/fcbdcfadafeeadebafea873606df0f4c25dab4dd) | On Windows on ARM64, run the AArch64 tests natively (the `thin` set, [run 46522376452](https://github.com/spaceface777/cosmopolitan/actions/runs/46522376452)). |
| [0074](https://github.com/spaceface777/cosmopolitan/commit/affccccbedaeddceeddf2977c159e36560322f6f) | On Windows on ARM64, run the AArch64 tests natively (the `thin` set, [run 46522376452](https://github.com/spaceface777/cosmopolitan/actions/runs/46522376452)). |
| [0075](https://github.com/spaceface777/cosmopolitan/commit/abdbabdeacfbcafbfddfc86a0d2e53d7ee4cb5c2) | On Windows on ARM64, run the AArch64 tests natively (the `thin` set, [run 46522376452](https://github.com/spaceface777/cosmopolitan/actions/runs/46522376452)). |
| [0076](https://github.com/spaceface777/cosmopolitan/commit/ffeeacaefaddcbfaceff5c67b375b0fde0e3fb09) | On Windows on ARM64, run the AArch64 tests natively (the `thin` set, [run 46522376452](https://github.com/spaceface777/cosmopolitan/actions/runs/46522376452)). |
| [0077](https://github.com/spaceface777/cosmopolitan/commit/accecfecdccfdaecdaccd2f41b43768be2387138) | On Windows on ARM64, run the AArch64 tests natively (the `thin` set, [run 46522376452](https://github.com/spaceface777/cosmopolitan/actions/runs/46522376452)). |
| [0078](https://github.com/spaceface777/cosmopolitan/commit/cbaebdecceacdffffcfafa864ff0bd9f38175e5d) | On Windows on ARM64, run the AArch64 tests natively (the `thin` set, [run 46522376452](https://github.com/spaceface777/cosmopolitan/actions/runs/46522376452)). |
| [0079](https://github.com/spaceface777/cosmopolitan/commit/cfbddbafeddfdedfbbcd57f54c5af3631fde66cb) | On Windows on ARM64, run the AArch64 tests natively (the `thin` set, [run 46522376452](https://github.com/spaceface777/cosmopolitan/actions/runs/46522376452)). |
| [0080](https://github.com/spaceface777/cosmopolitan/commit/ebefcdcfcabebdeddefe804cf723704ae1c7bed8) | On Windows on ARM64, run the AArch64 tests natively (the `thin` set, [run 46522376452](https://github.com/spaceface777/cosmopolitan/actions/runs/46522376452)). |
| [0081](https://github.com/spaceface777/cosmopolitan/commit/bebeececebdedbbdbccb5e8b13e4d3c157f64ac7) | On Windows on ARM64, run the AArch64 tests natively (the `thin` set, [run 46522376452](https://github.com/spaceface777/cosmopolitan/actions/runs/46522376452)). |
| [0082](https://github.com/spaceface777/cosmopolitan/commit/fbfdaaacadddfadfaddb7625a7212c3ebadea4d9) | On Windows on ARM64, run the AArch64 tests natively (the `thin` set, [run 46522376452](https://github.com/spaceface777/cosmopolitan/actions/runs/46522376452)). |
| [0083](https://github.com/spaceface777/cosmopolitan/commit/cccdcdaffdbdfbbdebeeb14a139c56840887c397) | On Windows on ARM64, run the AArch64 tests natively (the `thin` set, [run 46522376452](https://github.com/spaceface777/cosmopolitan/actions/runs/46522376452)). |
| [0084](https://github.com/spaceface777/cosmopolitan/commit/adfffbbfeadbebbbecdf5565363f8a53876428b6) | Run `libc/nt/master.sh`: the generated import stubs must not change. |
| [0085](https://github.com/spaceface777/cosmopolitan/commit/aadbffacfadacdbaeead2c60db5d99d9bc72fd82) | On Windows on ARM64, run the `fork` tests natively, with shared and file mappings ([run 46522376452](https://github.com/spaceface777/cosmopolitan/actions/runs/46522376452)). |
| [0086](https://github.com/spaceface777/cosmopolitan/commit/ffbeeaedbdefcdefbecd807eafe430899cf4f40e) | On Windows on ARM64, run a program through `ape-arm64.exe PROGRAM` 10000 times, and with a test build that fails the reservation (`APE_TEST_RETRY`): it starts again and the program runs, with its exit code. |
| [0087](https://github.com/spaceface777/cosmopolitan/commit/deeecabbaccdaadfeacb28a89745a802cde29031) | Link a fat and an AArch64-only APE with `apelink -W`. `pecheck` must pass for both. The fat one must have `.ape/ape-arm64.exe` in its zip. |
| [0088](https://github.com/spaceface777/cosmopolitan/commit/faebdbbbbccadeeeebbb6c1759af9d23bab390fe) | On Windows on ARM64, run the fat tests (the `fat` set, [run 46522376452](https://github.com/spaceface777/cosmopolitan/actions/runs/46522376452)): their AArch64 programs run natively. |
| [0089](https://github.com/spaceface777/cosmopolitan/commit/bfeacfffaedcfdccffcfa90b241c57bac4c3dbb6) | On Windows on ARM64, spawn a fat APE from a native program (`spawn`, `posix_spawn` and `execve` tests in the `fat` set, [run 46522376452](https://github.com/spaceface777/cosmopolitan/actions/runs/46522376452)). |
| [0090](https://github.com/spaceface777/cosmopolitan/commit/cccaebeabdfcfbdfacead99b9277be9edcb8ea95) | Run `tool/cosmocc/package.sh`: `bin/ape-arm64.exe` must be in the package. |
| [0091](https://github.com/spaceface777/cosmopolitan/commit/acffecbeffaecfeaccea60144171e86e9f236bc4) | On Windows on ARM64, run `ape-arm64.exe hello.elf` with an AArch64 ELF program. It must print `hello world`. |
| [0092](https://github.com/spaceface777/cosmopolitan/commit/eebcaffdecfeafcdadbeeff4b90e4fd5ea2f0f7f) | On Windows, start Python with stderr on a pipe that it can't read, as OpenSSH gives one. `fstat` must not report a directory, and Python must start. |
| [0093](https://github.com/spaceface777/cosmopolitan/commit/bedecffdfafadebdeccf841551a6c1f0cfad5646) | On Windows, `getuid()` must return the same value in two processes of one user. |
| [0094](https://github.com/spaceface777/cosmopolitan/commit/aebaefeadbaeffedccfdc6b2e9da35bd0937f180) | On Windows, with `USERNAME` set and `USER` unset, a program must see `$USER`. |
| [0095](https://github.com/spaceface777/cosmopolitan/commit/eabeaefaeabacbceabdbf8e7ff49c8896fb3fecb) | On Windows, run `fork_test`. |
| [0096](https://github.com/spaceface777/cosmopolitan/commit/feceaebbadcaefbeefba3b256e8dc1442fea4baf) | Run `vfork_test` on Windows. `errno` must keep the parent's value after the child. |
| [0098](https://github.com/spaceface777/cosmopolitan/commit/cfeebabbccaefcfafdfd8fbe54bcb39035b248a3) | On Windows, run `sigaltstack_test`. |
| [0099](https://github.com/spaceface777/cosmopolitan/commit/bcbbedaeffbcacacfede1dca13be33df6f927648) | On Windows, with the temporary directory under an 8.3 short name (`RUNNER~1` on GitHub's runners), run `fchdir_test`. |
| [0100](https://github.com/spaceface777/cosmopolitan/commit/bcfdaaaacfdbfcdaffdb94e3499c6a342257385b) | On Windows, `write()` a file from a buffer shorter than the size. It must fail with `EFAULT`, not `EMSGSIZE`. |
| [0101](https://github.com/spaceface777/cosmopolitan/commit/bcdebbabbbedbdaaaecc019a277755fb71d18b36) | On Windows, run `stackoverflow1_test` to `stackoverflow3_test` and `sigaltstack_test`. |
| [0102](https://github.com/spaceface777/cosmopolitan/commit/fedaefecfeccddefadba8890f3ea123fb5377746) | Run the long double tests on Windows on ARM64 under x86-64 emulation. They must be skipped there and pass natively on x86-64. |
| [0103](https://github.com/spaceface777/cosmopolitan/commit/bfdfbddbfbfcdfcfbcfbed266912bc7e8c1ae463) | Link the tests as fat APEs: tests that embed programs must find them under `/zip/ARCH/` ([run 46522376452](https://github.com/spaceface777/cosmopolitan/actions/runs/46522376452)). |
| [0104](https://github.com/spaceface777/cosmopolitan/commit/cfecfecebafcfcaebffe92d127b0fa7db04f27ea) | Run `signal_alarm_race_test` under load, for example with every core busy. |
| [0105](https://github.com/spaceface777/cosmopolitan/commit/aecaaecffdfcdbebfbdef62efe1ca004b6e6b170) | On Linux, build the tree with Landlock: `make` must find the cosmocc that it uses. |
| [0106](https://github.com/spaceface777/cosmopolitan/commit/eaaeceefaddbdbdceacda7341950b2ffe8bc3b94) | On Windows on ARM64, rebuild a program that just ran under emulation. `unlink` must succeed after XtaCache lets go of it. |
| [0107](https://github.com/spaceface777/cosmopolitan/commit/deabdafbefbedfcfabebe9d2bd9b6db74ebdc1a6) | Run `access_test`. It must leave no directory behind. |
| [0108](https://github.com/spaceface777/cosmopolitan/commit/eeececffdabcdecafdbea82c4db66363fbc03bd0) | Run `signal_race_edge_cases_test` 100 times under load. |
| [0109](https://github.com/spaceface777/cosmopolitan/commit/ccfcdbbaadfcbfdbaefded566a5557b6025a2c00) | Push to the fork's `winarm64` branch: `.github/workflows/test.yml` runs the tests on every GitHub-hosted runner ([run 46522376452](https://github.com/spaceface777/cosmopolitan/actions/runs/46522376452)). |
| [0110](https://github.com/spaceface777/cosmopolitan/commit/aaebfffefebdfccccfba04e7525b9392b2bb0227) | Run `sem_reopen_test`, which opens a semaphore from processes other than its creator's. With the release's libc, the QA reports' `sem_reopen.c` reopens 100 as 0 or 122, and Python's `multiprocessing` pools hang with `spawn`. |
| [0111](https://github.com/spaceface777/cosmopolitan/commit/fbcddbabdabdeaaeebefee7b9c08887723764aab) | Run `buffering_test`. On Linux, under strace, a program makes one `write` to a pipe or a file, one a line on a terminal (`script`) and under GNU `stdbuf -oL`, and none buffered under `stdbuf -o0`. On Windows on ARM64, its output reaches pipes named like mintty's line by line, and another pipe all at once. |
| [0112](https://github.com/spaceface777/cosmopolitan/commit/cbfaaedcdaefccacfdefb21128886e387f3e3adf) | Run `buffering_test`. Under strace, `uniq FILE` with stdin on `/dev/null` reads FILE in blocks: 12 reads for 44,000 bytes, against 44,001. |
| [0113](https://github.com/spaceface777/cosmopolitan/commit/fcaedbcfcadffaefaeeb1b25982342b9342fcd74) | Run `iso10646_test`: `__STDC_ISO_10646__` is defined, a `wchar_t` is 32 bits, and in `C.UTF-8` `mbrtowc` decodes U+1F600 and U+00E9 to their code points. libedit builds without defining it itself. |
| [0114](https://github.com/spaceface777/cosmopolitan/commit/bccafeabdfbebedbdddaddbe2949217610b53084) | On AArch64, `objdump -d o/aarch64/third_party/openmp/openmp.a` shows no `mrs Xn, tpidr_el0`: 6 before, all now reads of x28. |
| [0115](https://github.com/spaceface777/cosmopolitan/commit/daadccedebcedcbcbbfa4c7faa0ece2f27d5d8fa) | Run `irelative_test` on x86-64: global, local and address-taken `__target_clones__` functions, through the IRELATIVE relocations that the program now applies. With the libc rebuilt, `test/libc/{str,runtime,intrin}` pass on x86-64 Linux, Windows on ARM's emulation and Rosetta (where threads and fixed mappings also fail before), and on AArch64 Linux, macOS and Windows. A GCC program with `__target_clones__` linked without fixupobj, by lld or ld.bfd, runs. |
| [0116](https://github.com/spaceface777/cosmopolitan/commit/afbdcdbedcceeddeafbb3b9c4530a13ec128b714) | Make an APE with apelink and start it with `ape - PROG custom-name`: the program's `argv[0]` is `custom-name` (it was the program's path), on Linux and macOS, and `GetProgramExecutableName()` and its `/zip` assets still work. |
| [0117](https://github.com/spaceface777/cosmopolitan/commit/adeafbeadccecfabfddd3e26bfc6a1a7be096d8f) | Link a program with a `zipobj` asset by lld alone, then `zipcopy -f` it: identical to fixupobj's output but for its two ELF header bits, and it reads `/zip/asset.txt`, as an AArch64 APE on Linux, macOS and Windows and an x86-64 APE on Linux, Windows' emulation and Rosetta. Run `zipos_test` and `blake2_test`. |
| [0118](https://github.com/spaceface777/cosmopolitan/commit/fbacbddefeadecceeacec983606b0c5a3bee5bfe) | Run `mb_cur_max_test`: `MB_CUR_MAX` is 1 in the C and POSIX locales and 4 in C.UTF-8, also through `uselocale`, on Linux, macOS (and Rosetta) and Windows (ARM64 and x64). `LC_ALL=C grep -P` runs (it failed with "supports only unibyte and UTF-8 locales"). |
| [0119](https://github.com/spaceface777/cosmopolitan/commit/ebfdaadacccfbddccefc339cb909e6409084cbb5) | Run `memchr_test`, which checks every alignment, length up to 600 and match position against a byte loop, ending at an unreadable page: on Linux x86-64 (AVX2), Rosetta (no AVX2: the SSE2 version), AArch64, macOS and Windows (ARM64 and x64). Time 4 GiB of searches of 256 KiB that end at the last byte on x86-64: about half the time (188 -> 81 ms on an N100). |
| [0120](https://github.com/spaceface777/cosmopolitan/commit/fbbaabefcdceefbbbbbead852c413b904aa4bb50) | Run `getc_unlocked_test` and the other stdio tests on Linux (x86-64, AArch64), macOS (arm64; Rosetta, but for the tests that need threads) and Windows (ARM64, x64). A loop of `getc_unlocked` compiled with `-O2` calls `fgetc_unlocked` only to fill the buffer; reading 64 MiB takes 63 ms, against 109 ms with the call. |
| [0121](https://github.com/spaceface777/cosmopolitan/commit/bcbbbaecdadecbfcfabdee3c00d773dfd278c012) | Relink 46 test programs (stdio, memchr, fork, signals, threads and others) with `ld.lld --icf=safe`: it folds only empty `.text` sections, and they pass on Linux x86-64, Windows' x64 emulation and Rosetta. Without the change, it folds identical `.sort.rodata.syscon.*` values (the programs crash at startup on Linux) and DLL import terminators (`fread_test.exe` exits with 0xC0000139 on Windows). |
| [0122](https://github.com/spaceface777/cosmopolitan/commit/cbfbabdcdfddaececaaf32ed81093d131227e0cd) | Run `dltramp_test` on Windows on ARM64 and on Linux and macOS. |
| [0123](https://github.com/spaceface777/cosmopolitan/commit/ecafbeaadcdbefcdeeba9eea8309698cbf3b5256) | Link a program with `ld.lld` without bare metal support. Its PE subsystem must not be EFI. |
| [0124](https://github.com/spaceface777/cosmopolitan/commit/bbdefafbacdddeceabbcc0f61e002a41de185014) | Build the AArch64 libc: `package` must accept calls from privileged code to `__get_tls_xN`. |
| [0125](https://github.com/spaceface777/cosmopolitan/commit/cedbdbcfdefbcfbdafbd842e35db0cd32b1490d2) | Run `get_tls_test` and `x28_test` on AArch64 Linux, macOS and Windows. |
| [0126](https://github.com/spaceface777/cosmopolitan/commit/afbcdbebaafebbbfcecb7cd1fe24085e43bd8c84) | On Apple Silicon, run `dlopen_tls_test` under a loader older than Cosmopolitan 5.1.0. |
| [0127](https://github.com/spaceface777/cosmopolitan/commit/cbfdfaefbebbecdbeabf2eed02bb25c89d9d8929) | Run `dltramp_test` on AArch64 Linux: a new thread calls host code straight from its start function. |
| [0128](https://github.com/spaceface777/cosmopolitan/commit/fecabfbccdcdeecbbaddee828e488d32f8be7730) | Run `dlopen_tls_test` on AArch64 Linux, macOS and Windows. |
| [0129](https://github.com/spaceface777/cosmopolitan/commit/aceaecaedababceababbecb5a8c75010062b93f0) | On Linux with glibc and musl, run `foreign_tls_test` and `foreign_malloc_test` 20 times. None may crash. |
| [0130](https://github.com/spaceface777/cosmopolitan/commit/bfefcddbfccaddfbffdb14f361fb1bc5a2c1685b) | Run `foreign_malloc_test` on Linux and macOS. |
| [0131](https://github.com/spaceface777/cosmopolitan/commit/bfbadeabdfbffbceffbda93ebca697978fe3aa45) | Run [abi.sh](../abi.sh). |
| [0132](https://github.com/spaceface777/cosmopolitan/commit/caebfcefccbcbdceefddc1e023e6778390e3c65d) | Run `x28_test` on AArch64 Linux, macOS and Windows. |
| [0133](https://github.com/spaceface777/cosmopolitan/commit/cfeeeedaababcffbbcfe527a4894288a54898ed9) | Run `system_test`: output that is pending when `system()` runs `tr` must appear once. |
| [0134](https://github.com/spaceface777/cosmopolitan/commit/adfdeedfeffdbbffdafa8299bff9ceb8cfa0d411) | Run `buffering_test`, and a program under GNU `stdbuf -oL` and `stdbuf -o0`. |
| [0135](https://github.com/spaceface777/cosmopolitan/commit/faefaeaeacdeadbceaaaf10ae100f6212f78140f) | Run `initorder_test`. |
| [0136](https://github.com/spaceface777/cosmopolitan/commit/feaccbdbabaaacdeaadf1db53799e8da273a016e) | Run the fork's test workflow, which builds the tests with a release of this project. |
| [0137](https://github.com/spaceface777/cosmopolitan/commit/dbbabbcbddcdafaceced6805d8d4c11d0ed17628) | The `selfhost` jobs of that workflow on Windows on ARM64. |
| [0138](https://github.com/spaceface777/cosmopolitan/commit/abcdebdcfeaebddcabfdf0583758e42fcb76ddff) | The thread-local storage check of [bundle.sh](bundle.sh): only `tlsasm.o` and `dlopen.o` may use `%fs`. On Windows and Intel Macs, run `tls_dtor_test`. |
| [0139](https://github.com/spaceface777/cosmopolitan/commit/aaebdeacffedcbedbdfbecd5450b0d0155960424) | Run `clodhash_test` on Linux. |
| [0140](https://github.com/spaceface777/cosmopolitan/commit/aecbeecfaaabdfdeacefd3f9ce6557ceafa5874c) | Rebuild the tree on Apple Silicon (the `selfhost` jobs). |
| [0141](https://github.com/spaceface777/cosmopolitan/commit/deebbfcfcebedbdfebebadaa4712ae7d82b938d1) | The `selfhost` jobs on Windows: recipes must not end with status 159. |
| [0142](https://github.com/spaceface777/cosmopolitan/commit/ceaeefceffdcfbbdfbafdcd50efc065a1f9a8d9c) | On Windows, run `pending_signal_execve_test` in a loop. On ARM64, none of 15,936 runs failed; before, 4 of 42,782 hung. |
| [0143](https://github.com/spaceface777/cosmopolitan/commit/cbedceddfcbcaadfbaaa2c96ebed049bb2ae0320) | On Windows, run `setitimer_test`, and `signal_alarm_race_test` under load: 0 of 425 failed, 42 of 476 before. |
| [0144](https://github.com/spaceface777/cosmopolitan/commit/bddacbfcadadeefedace2f2db74628efc643f52f) | On Windows, run `scandirat_test`, and the tree's `make` in a loop: 0 of 122 crashed, 3 of 211 before. |
| [0145](https://github.com/spaceface777/cosmopolitan/commit/eddbaaebadbbcdcacaedfa7e098c14e4880b566a) | On Windows, run `sqlite_test` in a loop: 0 of 327 failed, 5 of 472 before. |
| [0146](https://github.com/spaceface777/cosmopolitan/commit/bfaddefcbbfeaabedeec58fc6284f475e2be0cf2) | The Windows on ARM64 jobs of the test workflow must install `cosmocc-gcc-arm64.tar.xz`. |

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
