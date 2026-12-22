# Patch tests

Use the package smoke test in [NOTES.md](../NOTES.md#tests-and-current-limits) for
integration coverage. The tables below identify what to exercise when you change
a patch. A manual or stress case needs its named platform. A build check tests
whether the patched source builds with the affected compiler and configuration.

- [Cosmopolitan](cosmopolitan/README.md)
- [LLVM and lld](llvm/README.md)
- [CMake](cmake/README.md)
- [Git](git/README.md)
- [CPython](python/README.md)
- [GNU awk](gawk/README.md)
- [GNU gzip](gzip/README.md)
- [xz](xz/README.md)

## Binutils

| Patch | Check |
|---|---|
| 0003 | Time a hello world's link with `-plugin` (GCC's LTO plugin, as collect2 gives it): on arm64, 62 ms, against 126 ms before and 58 ms without the plugin. `ld --stats` still reports. [driver.sh](driver.sh) links LTO objects through the plugin. |
| 0004 | Run [abi.sh](abi.sh): gas marks each object, GCC's LTO objects too, and ld refuses an object without the mark or with another version (`-z nocosmo-abi` links it), names it, keeps the marks through `-r` and leaves them out of programs. |

## GCC

| Patch | Check |
|---|---|
| 0001 | Run [driver.sh](driver.sh) (run-time constants as case labels): without jart's three fixes, g++ rejects `case AF_INET6:`, and `break NAME` in such a switch crashes cc1 or leaves the wrong statement. |
| 0011 | Run [abi.sh](abi.sh): `__COSMO_ABI__` is the libc's version (`include/libc/elf/cosmoabi.h`) for both targets. |
| 0012 | Run `tests/llvm/target.sh` and [driver.sh](driver.sh) (TLS): AArch64 code calls `__cosmo_tp_xN` for the thread pointer, at `-O2` and `-O0`, and never reads `tpidr_el0`. |

## GNU userland

| Series | Check |
|---|---|
| coreutils 0001 | On Windows, invoke the installed `cat.exe` through its full path. Its bytes must equal the input file. |
| coreutils 0002 | Build coreutils with its Cosmopolitan flags. Run `stty -a` on a terminal and check that it prints the mode table. |
| coreutils 0003 | Run `dd if=FILE iflag=count_bytes,skip_bytes skip=1 count=3 bs=1M` on `abcdef`: it must print `bcd` (the release test does). Before the patch, dd failed with EINVAL. |
| findutils 0001 | Build with Clang and the Cosmopolitan headers. The gnulib headers must compile. The package smoke test also uses `find`. |
| findutils 0002 | The findutils job must build with Clang: before the patch, gnulib stopped with "Please port gnulib getlocalename_l-unsafe.c". The programs don't call the function (only gnulib's own tests do), so the build is the check; the package smoke test also uses `find`. |
| patch 0001 | Build with Cosmopolitan's run-time `AT_FDCWD`. The POSIX smoke test applies a diff and reads the renamed file. |

## Nettle

| Patch | Check |
|---|---|
| 0001 | On AArch64, run `NETTLE_FAT_VERBOSE=1 git ls-remote https://github.com/git/git HEAD` (the release test does, where Linux lists `aes`). Its `cpu features:` line must list the AES, PMULL, SHA-1 and SHA-2 instructions on Linux and macOS. Before the patch, it was empty, and a 160 MiB HTTPS clone took 2.57 s of CPU against 1.10 s. |
