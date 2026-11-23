# cosmocc-build

Reproducible build of a Cosmopolitan (`cosmocc`) toolchain from source: clang and lld 22 with a
Cosmopolitan target, cosmopolitan libc from master, and the tools below, all as fat APE binaries
that run on Linux, macOS and Windows, on x86_64 and arm64.

| what       | version          | notes |
|------------|------------------|-------|
| LLVM       | 22.1.8           | one multicall program, `bin/llvm`: clang, lld, `llvm-profdata` and the llvm binutils, with links named after each; targets x86_64, aarch64 (`<arch>-unknown-linux-cosmo`, `patches/llvm/`) and ARM. compiler-rt's profile runtime for both cosmo targets (PGO), and its builtins for the pico boards (Cortex-M33 with and without FPU, Cortex-M0+) |
| libc       | cosmopolitan `aefad27c0` | standard cosmo build flags with uncompressed debug information, 5 library modes (not `dbg`); for Linux, macOS and Windows only (`patches/cosmopolitan/0033`) |
| GNU make   | 4.4.1            | |
| ninja      | 1.13.2           | |
| ccache     | 4.14.3           | |
| CMake      | 4.4.5            | libuv ported to its POSIX backend; on Windows, drive-letter paths get the libc's `/D/...` spelling; `cmake`, `ctest` and `cpack` are one program (`patches/cmake/`) |
| git        | 2.56.1           | with HTTPS (curl 8.23 + OpenSSL 4.1 + zlib 1.4); git and its helper programs are one program (`patches/git/0002`) |
| bash       | 5.3              | |
| Python     | 3.15.2           | static, its library in `bin/python`'s zip; the packages that `west build -b native_sim` imports (west 1.5.0, jsonschema, PyYAML, pyelftools, …), pure Python; `bin/west` launcher (`patches/python/`) |
| bsdtar     | libarchive 3.8.11 | with xz, gzip and zstd; also a release asset, to unpack the tarball where the system's unpacker is too old |
| POSIX userland | | GNU coreutils 9.4, dash 0.5.12, sed 4.9, grep 3.11, gawk 5.3.2, diffutils 3.10, findutils 4.10.0, patch 2.8, gzip 1.13, xz 5.8.4, file 5.46 |
| clang-format | 22.1.8      | also installed as `clang-format-22` |
| picolibc   | 1.8.12           | the pico boards' C library, built by the shipped clang for the same three variants, in `lib/clang-runtimes/<variant>`; C only, no libc++ |

LLVM is built by the LLVM of a pinned earlier release, the *seed* (`sources.txt`, `seed-<arch>`),
with ThinLTO and a PGO profile that CI trains when its inputs change; every other tool is built
by that LLVM. Tool builds are against this build's libc, with `-Os -flto=thin` and patchable
function entries (`-fpatchable-function-entry=18,16` on x86-64, `7,6` on AArch64) and
Cosmopolitan's normal libc, not tiny mode's: every tool has `--strace` and `--ftrace`, without
debug information. cosmocc 4.0.2's GCC 14 builds the libc and cosmo's own tools (`apelink`,
`zipobj`, …), in its default mode; apelink leaves their debug information out of the packages.
Cosmopolitan builds the shipped runtime libraries with its own per-mode flags, without LTO.
The default-mode libraries retain debug information, uncompressed (`-gz=none`, as in every tool
build): xz packs it far better than zlib. There is no `dbg` mode: `-mdbg` links the default
libraries, with a warning. Fat APE binaries combine architecture slices and are independent of the fat/slim LTO
object format.
The executables carry their symbol tables, which name the functions in backtraces and in
`--ftrace` output. Their zip assets (the symbol tables, the time zone data, Python's library) are
stored uncompressed (`apelink -0`), which the archive's xz compresses far better than DEFLATE. The release asset `symtabs.tar.xz` also has them for all three archives, as
`symtabs/<file>/symtab.{amd64,arm64}`: the `.symtab.<arch>` zip assets that apelink embeds.

## Usage

```sh
./libc.sh           # the libc in every mode, headers and cosmo's tools (cosmocc 4.0.2's GCC)
./pgo.sh train      # train LLVM's PGO profile here, and build LLVM with it (clang, lld,
                    # compiler-rt and picolibc, by the seed's clang); ./tools/llvm.sh rebuilds LLVM
./tools/<name>.sh   # build one tool job (see tools/), with tools/llvm.sh's clang and libc.sh's libc
./package.sh        # join both architectures into o/cosmocc.tar.xz (and o/bsdtar)
./package.sh --native  # package the host architecture as cosmocc-amd64.tar.xz or cosmocc-arm64.tar.xz
```

Each script builds the slice for the host architecture (`ARCH=x86_64|aarch64`, default
`uname -m`) under `o/` (override with `O=`, parallelism with `J=`). The default package
uses full build outputs from both architectures. The native package uses its host's tool
outputs and imports the other target's runtime files for linking.

In CI, a `plan` job computes every output's key (see **Caching**) and starts a child pipeline
with only the jobs whose outputs are not stored yet (`ci.sh`). Its stages: `libc` (one job per
architecture); when the PGO profile's key isn't stored, `instr` (the instrumented LLVM), `train`
(the training workloads, in parallel) and `profile` (their merge); then `tool` (LLVM first, the
other tools with it), `package` and `release`. Each native package waits for its host's tools and both architectures' libc. The fat package waits for both builds. If one
package is missing, all three are built again. The release job tests the fat archive on arm64.
On the default branch, it publishes all three archives, `symtabs.tar.xz`, one fat `bsdtar`
extractor and `SHA256SUMS`, under the tag that the packages name. If the latest release has the
same contents (apart from `BUILD_INFO`), it publishes nothing. A `prune` job keeps the latest
two releases and the seed release. Release tags do not start another pipeline.

The libc is a *weak* input of LLVM, and LLVM's sources are one of the profile (NOTES.md, "One
pipeline: the seed builds LLVM"): on a branch, a change of one reuses the stored LLVM or profile
built from the older one; on the default branch it rebuilds, unless a maintainer vouches for the
stored one. Pipeline variables (push options `-o ci.variable="..."`, or a run by hand) that the
plan reads:

| variable | effect |
|---|---|
| `VOUCH=llvm`, `profile` or `llvm,profile` | on the default branch, reuse the stored LLVM or profile whose only changed input is weak; recorded in the build cache (delete `build-cache/<key>/<output>.vouch` to undo) and in the release notes |
| `NO_VOUCH=1` | every input counts: a clean release; on the default branch, with the self-check |
| `FORCE=llvm` | build LLVM again and compare it with the stored one |
| `FORCE=selfcheck` | build LLVM again with itself and compare (needs a seed from the same LLVM sources) |
| `FORCE=boot` | build LLVM with a bootstrap from Debian's clang 19 instead of the seed's |

For example:

```sh
git push -o ci.variable="VOUCH=llvm"
glab ci run -b main --variables NO_VOUCH:1
```

To train the profile again with nothing else changed, bump `PROFILE_REV` in `pgo.sh`.

Each archive has a `BUILD_INFO` file: the release that it is (`# cosmocc 2026.11.18-47`: the
day its pipeline started and the pipeline's number), the commit and pipeline that built it, and
the tool versions and how its LLVM was built (the builder, the build cache keys of LLVM and its
profile, any reused weak input, the checks), as in the release description. A local
`package.sh` writes none.

Host requirements (Debian/Ubuntu): `ca-certificates curl xz-utils bzip2 unzip patch m4 make perl
cmake python3 meson ninja-build` (meson and ninja for picolibc). No host compiler is needed: the
libc's compiler is the pinned cosmocc 4.0.2 release, LLVM's the pinned seed release, and the
other tools' that LLVM.

## Layout

| file | |
|---|---|
| `sources.txt` | every source: name, URL, sha256 |
| `patches/<name>.*` | single-source patches and build sidecars |
| `patches/<name>/NNNN-*.patch` | ordered changes applied when the source is unpacked |
| `lib.sh` | shared settings and helpers (download, configure, cache keys, libc recipes, the seed toolchain) |
| `libc.sh`, `tools/*.sh`, `package.sh` | one per CI job |
| `pgo.sh` | LLVM's PGO training: the instrumented LLVM, the workloads, their merge into the profile |
| `ci.sh` | CI driver: plans the pipeline, stores and fetches outputs, releases, prunes |
| `tests/` | driver tests that `package.sh` runs |

| `dist/` | the fat compiler driver, installers, activation scripts, the installer program, the alias manifest generator, the prebuilt Apple Silicon APE loader, and their tests |

## How it works

1. **libc**: cosmocc 4.0.2's GCC 14 (the compiler that cosmopolitan master expects) builds our
   patched `fixupobj`, then the libc in five modes (default, tiny, sysv, optlinux, tinylinux;
   not dbg) with the pinned time zone data, the headers and cosmo's own tools.
2. **tool**: the seed release's clang, with the libc job's libc, headers and tools in place of
   its own, builds LLVM (with the PGO profile, which the instrumented LLVM's training jobs make
   when its inputs change), and then compiler-rt with it; that LLVM builds every other tool, as
   `$ARCH` ELF slices (normal libc, patchable function entries). One clang targets everything,
   so each runner builds LLVM once.
3. **package**: merges libc + tools per architecture. It uses `apelink` to combine
   executable slices into fat APE binaries. Native packages contain one host slice per tool.
   Both compiler targets are included. `cosmocc` and `cosmoc++` produce fat APEs in every
   package.
   The native arm64 package supports Linux and macOS. The Windows PE slice is x86_64.
   Packaging links the per-architecture tool names (`<arch>-unknown-cosmo-cc`, `-ar`, ...) to
   the llvm tools, refreshes cosmo's vendored clang
   intrinsics headers (`third_party/{intel,aarch64}/clang`) from clang's own, replaces symbolic and hard links
   with the alias manifest (`dist/layout.sh`), and adds the fat driver, the installer program
   and the activation scripts (`dist/bundle.sh`).

**Caching**: each job's output carries a `.key`, a hash of `lib.sh`, its own script, and the
`sources.txt` lines and patches of every source in its `USES` list (tools also include the
libc's key, the seed release's `sources.txt` line and the `llvm` job's key; LLVM the profile's). A package's key covers `package.sh`,
`dist/`, `tests/` and its inputs' keys. Keys depend only on the repository, so CI computes them
all before it runs anything. It stores each output once, in the project's package registry, as
`build-cache/<key>/<output>.tar.xz`. A job runs only if its output is missing. `src` refuses
sources missing from `USES`, so the key can't silently go stale.

**CA certificates**: OpenSSL (in cmake and git) defaults to Mozilla's CA bundle, embedded in
the programs that need it (`/zip/usr/share/ssl/cert.pem`, from `sources.txt`'s `cacert`).
`SSL_CERT_FILE`/`SSL_CERT_DIR` override it.

**PGO**: `-fprofile-generate` links compiler-rt's profile runtime, and the program writes its
profile when it exits (`default_<n>.profraw`, or `$LLVM_PROFILE_FILE`). `llvm-profdata merge -o
prog.profdata *.profraw` indexes the profiles, and `-fprofile-use=prog.profdata` compiles with
them. A training run only profiles the slice that ran, so train on both architectures (with
separate profiles) to optimize both. Tool jobs build Python this way, and LLVM itself (`pgo.sh`).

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
as `~/.ape-1.11` (Unix). A second run repairs an installation; another version replaces it.
On Apple silicon the loader runs each program from a private copy in `$TMPDIR` (a free clone
on APFS, else a copy), so that rebuilding a program in place can't get its next run killed.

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
