# cosmocc-build

Reproducible build of a Cosmopolitan (`cosmocc`) toolchain from source: clang and lld 22 with a
Cosmopolitan target, cosmopolitan libc from master, and the tools below, all as fat APE binaries
that run on Linux, macOS and Windows, on x86_64 and arm64.

| what       | version          | notes |
|------------|------------------|-------|
| LLVM       | 22.1.8           | one multicall program, `bin/llvm`: clang, lld, `llvm-profdata` and the llvm binutils, with links named after each; targets x86_64, aarch64 (`<arch>-unknown-linux-cosmo`, `patches/llvm/`) and ARM. compiler-rt's profile runtime for both cosmo targets (PGO), and its builtins for the pico boards (Cortex-M33 with and without FPU, Cortex-M0+) |
| libc       | cosmopolitan `aefad27c0` | standard cosmo build flags, all 6 library modes; for Linux, macOS and Windows only (`patches/cosmopolitan/0033`) |
| GNU make   | 4.4.1            | |
| ninja      | 1.13.2           | |
| ccache     | 4.14.3           | |
| CMake      | 4.4.5            | libuv ported to its POSIX backend; on Windows, drive-letter paths get the libc's `/D/...` spelling (`patches/cmake/`) |
| git        | 2.56.1           | with HTTPS (curl 8.23 + OpenSSL 4.1 + zlib 1.4) |
| bash       | 5.3              | |
| Python     | 3.15.2           | static, its library in `bin/python`'s zip; the packages that `west build -b native_sim` imports (west 1.5.0, jsonschema, PyYAML, pyelftools, …), pure Python; `bin/west` launcher (`patches/python/`) |
| bsdtar     | libarchive 3.8.11 | also a release asset, to unpack the tarball where the system's unpacker is too old |
| POSIX userland | | GNU coreutils 9.4, dash 0.5.12, sed 4.9, grep 3.11, gawk 5.3.2, diffutils 3.10, findutils 4.10.0, patch 2.8, gzip 1.13, xz 5.8.4, file 5.46 |
| clang-format | 22.1.8      | also installed as `clang-format-22` |
| picolibc   | 1.8.12           | the pico boards' C library, built by the shipped clang for the same three variants, in `lib/clang-runtimes/<variant>`; C only, no libc++ |

Tool builds use the seed's GCC 16 (C/C++, with ahgamut's `-fportcosmo`), which no package ships,
and `-Os -flto=auto -fno-fat-lto-objects` (LLVM without LTO) with patchable function entries
(`-fpatchable-function-entry=18,16` on x86-64, `7,6` on AArch64) and Cosmopolitan's normal
libc, not tiny mode's: every tool has `--strace` and `--ftrace`, without debug information.
cosmo's own tools (`apelink`, `zipobj`, …) are built in its default mode; apelink leaves its
debug information out of the packages. The seed compiler build, which no package ships, uses `-Os -mtiny`
without LTO.
Cosmopolitan builds the shipped runtime libraries with its own per-mode flags, without LTO.
The default-mode libraries retain debug information. Fat APE binaries combine architecture
slices and are independent of the fat/slim LTO object format.
The executables carry their symbol tables, which name the functions in backtraces and in
`--ftrace` output. The release asset `symtabs.tar.xz` also has them for all three archives, as
`symtabs/<file>/symtab.{amd64,arm64}`: the `.symtab.<arch>` zip assets that apelink embeds.

## Usage

```sh
./seed.sh           # bootstrap: cosmocc 4.0.2 -> GCC 16 (stage1) + libc (default + tiny modes)
./tools/llvm.sh     # clang, lld and compiler-rt (seed GCC)
./tools/libc.sh     # build sysv, dbg, optlinux, and tinylinux
./tools/picolibc.sh # picolibc for the pico boards (with tools/llvm.sh's clang)
./tools/<name>.sh   # build one tool job (see tools/)
./package.sh        # join both architectures into o/cosmocc.tar.xz (and o/bsdtar)
./package.sh --native  # package the host architecture as cosmocc-amd64.tar.xz or cosmocc-arm64.tar.xz
```

Each script builds the slice for the host architecture (`ARCH=x86_64|aarch64`, default
`uname -m`) under `o/` (override with `O=`, parallelism with `J=`). The default package
uses full build outputs from both architectures. The native package uses its host's tool
outputs and imports the other target's runtime files for linking.

In CI, a `plan` job computes every output's key (see **Caching**) and starts a child pipeline
with only the jobs whose outputs are not stored yet (`ci.sh`). Each tool job needs its
architecture's seed, and each runner starts `libc` first. Each native package waits for its
host's tools and both targets' runtime outputs. The fat package waits for both builds. If one
package is missing, all three are built again. The release job tests the fat archive on arm64.
On the default branch, it publishes all three archives, `symtabs.tar.xz`, one fat `bsdtar`
extractor and `SHA256SUMS`, under the tag that the packages name. If the latest release has the
same contents (apart from `BUILD_INFO`), it publishes nothing. A `prune` job keeps the latest
two releases. Release tags do not start another pipeline.

Each archive has a `BUILD_INFO` file: the release that it is (`# cosmocc 2026.11.18-47`: the
day its pipeline started and the pipeline's number), the commit and pipeline that built it, and
the tool versions, as in the release description. A local `package.sh` writes none.

Host requirements (Debian/Ubuntu): `ca-certificates curl xz-utils bzip2 unzip patch m4 make perl
cmake python3 meson ninja-build` (meson and ninja for picolibc). No host compiler is needed: the
bootstrap is the pinned cosmocc 4.0.2 release.

## Layout

| file | |
|---|---|
| `sources.txt` | every source: name, URL, sha256 |
| `patches/<name>.*` | single-source patches and build sidecars |
| `patches/<name>/NNNN-*.patch` | ordered changes applied when the source is unpacked |
| `lib.sh` | shared settings and helpers (download, configure, cache keys, libc and seed GCC recipes) |
| `seed.sh`, `tools/*.sh`, `package.sh` | one per CI job |
| `ci.sh` | CI driver: plans the pipeline, stores and fetches outputs, releases, prunes |
| `tests/` | driver tests that `package.sh` runs, and a comparison with the old driver script |

| `dist/` | the fat compiler driver, installers, activation scripts, the installer program, the alias manifest generator, the prebuilt Apple Silicon APE loader, and their tests |

## How it works

1. **seed**: cosmocc 4.0.2's GCC 14 first builds cosmopolitan master's libc in tiny mode
   ("tc0"), then binutils 2.47 + GCC 16 (stage1) against it. Stage1 then rebuilds the libc's
   default and tiny modes, with cosmo's vendored GCC intrinsics headers regenerated from GCC 16.
2. **tools**: `libc` builds the four remaining library modes. The seed builds the other tools,
   including LLVM, as `$ARCH` ELF slices (normal libc, patchable function entries). One clang
   targets everything, so each runner builds LLVM once, and then compiler-rt with it.
3. **package**: merges seed + libc modes + tools per architecture. It uses `apelink` to combine
   executable slices into fat APE binaries. Native packages contain one host slice per tool.
   Both compiler targets are included. `cosmocc` and `cosmoc++` produce fat APEs in every
   package.
   The native arm64 package supports Linux and macOS. The Windows PE slice is x86_64.
   Packaging removes the seed's GCC and binutils, links GCC's tool names
   (`<arch>-unknown-cosmo-cc`, `-ar`, ...) to the llvm tools, refreshes cosmo's vendored clang
   intrinsics headers (`third_party/{intel,aarch64}/clang`) from clang's own, replaces symbolic and hard links
   with the alias manifest (`dist/layout.sh`), and adds the fat driver, the installer program
   and the activation scripts (`dist/bundle.sh`).

**Caching**: each job's output carries a `.key`, a hash of `lib.sh`, its own script, and the
`sources.txt` lines and patches of every source in its `USES` list (tools also include the
seed's key). A package's key covers `package.sh`, `dist/`, `tests/` and its inputs' keys. Keys
depend only on the repository, so CI computes them all before it runs anything. It stores each
output once, in the project's package registry, as `build-cache/<key>/<output>.tar.xz`. A job
runs only if its output is missing. `src` refuses sources missing from `USES`, so the key can't
silently go stale.

**CA certificates**: OpenSSL (in cmake and git) defaults to Mozilla's CA bundle, embedded in
the programs that need it (`/zip/usr/share/ssl/cert.pem`, from `sources.txt`'s `cacert`).
`SSL_CERT_FILE`/`SSL_CERT_DIR` override it.

**PGO**: `-fprofile-generate` links compiler-rt's profile runtime, and the program writes its
profile when it exits (`default_<n>.profraw`, or `$LLVM_PROFILE_FILE`). `llvm-profdata merge -o
prog.profdata *.profraw` indexes the profiles, and `-fprofile-use=prog.profdata` compiles with
them. A training run only profiles the slice that ran, so train on both architectures (with
separate profiles) to optimize both. The seed's GCC still has `libgcov`, so that tool jobs can
build with GCC's PGO (Python).

`clang` takes its target from its name: `x86_64-unknown-cosmo-cc` and `aarch64-unknown-cosmo-cc`
(and `-c++`) are links to it, and clang's Cosmopolitan toolchain (`patches/llvm/0007`) links
with lld and the libc's linker scripts, then runs `fixupobj` and, for `.com`/`.exe` outputs,
makes an APE. The fat `cosmocc` and `cosmoc++` are a compiled program (`dist/fatcosmocc.c`) that
runs both, then `apelink`. Arguments keep their boundaries, so paths with spaces work, also in
the toolchain's own path.

On Windows, from the release directory in Command Prompt, run
`bin\x86_64-unknown-cosmo-cc.exe -o hello.exe hello.c`, or the fat driver with
`posix\bin\sh.exe bin/cosmocc -o hello.exe hello.c`.

## Installation and activation

The installer puts the release in a directory of your own. It needs no administrator rights.

```sh
# Linux (glibc) and macOS: installs in ~/.local/share/cosmocc
curl -fsSL https://gitlab.tue.nl/20223853/cosmopolitan-distribution-builder-test/-/releases/permalink/latest/downloads/install.sh | sh
# another directory or release
curl -fsSL https://gitlab.tue.nl/20223853/cosmopolitan-distribution-builder-test/-/releases/permalink/latest/downloads/install.sh | sh -s -- --dir DIR --version VERSION
```

```powershell
# Windows: installs in %LOCALAPPDATA%\cosmocc
irm https://gitlab.tue.nl/20223853/cosmopolitan-distribution-builder-test/-/releases/permalink/latest/downloads/install.ps1 | iex
```

The installers download anonymously from the public project. `install.ps1` reads
`COSMOCC_DIR`, `COSMOCC_VERSION` and the other variables that its first lines list. For a
private mirror, set `COSMOCC_URL` and `COSMOCC_API`, and `COSMOCC_TOKEN` (a GitLab token).
Linux with musl and other systems are not supported: the installer stops.
The archive needs xz 5.4 or later (Ubuntu 22.04 has 5.2). Where the system's `tar` cannot unpack
it, `install.sh` downloads the release's `bsdtar` asset and uses that. With `--archive`, give it
yourself: `sh install.sh --archive cosmocc.tar.xz --bsdtar bsdtar`.

The archive holds regular files only. The installer creates the command aliases that
`share/cosmocc/aliases` lists: coreutils applets, `<arch>-unknown-cosmo-*` names, identical
programs, and on Windows a `<name>.exe` for each program in `bin/` and `posix/bin/`. On Unix
they are relative symbolic links, on Windows hard links, or copies where the file system has
no hard links. The installer also installs the host's APE loader as `bin/ape` and, if absent,
as `~/.ape-1.10` (Unix). A second run repairs an installation; another version replaces it.

Activation only sets environment variables. After it, the bundle's commands run from the
host's own shell:

| shell | activate | deactivate |
|---|---|---|
| bash, zsh, ksh93 | `. DIR/activate` | `cosmocc_deactivate` |
| other POSIX shells | `eval "$(DIR/bin/ape DIR/bin/cosmocc-env.exe activate sh)"` | `cosmocc_deactivate` |
| fish | `source DIR/activate.fish` | `cosmocc_deactivate` |
| cmd | `DIR\activate.bat` | `DIR\activate.bat deactivate` |
| PowerShell | `. DIR\activate.ps1` | `cosmocc_deactivate` |

By default the bundle's `bin` and `posix/bin` come before the host's `PATH`. With
`--path=replace` (or `--path replace`), `PATH` holds only the bundle's directories (CI uses
this). In cmd, a failed activation changes nothing and `activate.bat` exits with status 1. Activation also
sets `COSMOCC_ACTIVE` and `COSMOCC_TOOLCHAIN_PATH` to the bundle, sets `PYTHONNOUSERSITE=1`, and
unsets `PYTHONHOME` and `PYTHONPATH`. `DIR/bin/cosmocc-env.exe run [--path=...] command ...`
sets the same environment for one command.

The compiler drivers add `posix/bin` to the front of their own `PATH`. The directory contains
dash as `sh`, and `bin/` contains bash.

On Unix, never name an APE program in a `#!` line: use `#!/usr/bin/env <name>`.

See `NOTES.md` for the reasoning behind every non-obvious step.
