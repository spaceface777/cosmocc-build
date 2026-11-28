# cosmocc-build

Builds a Cosmopolitan toolchain with Clang, lld, libc++, and the Cosmopolitan C library.
The release includes CMake, Ninja, Make, Git, Python with West, and a POSIX userland.
See [sources.txt](sources.txt) for the exact source versions and checksums.

| Host | x86-64 | AArch64 |
|---|---|---|
| Linux with glibc | Yes | Yes |
| macOS | Yes | Yes |
| Windows | Yes | |

On Windows, the toolchain and the programs it builds need Windows 10 version 1803 or later.

The fat archive contains executables for both architectures. Each native archive contains
the tools for one architecture and the libraries for both compiler targets. The toolchain
also provides C runtimes for the Raspberry Pi Pico and Pico 2.

## Install and use

On Linux or macOS, install into `~/.local/share/cosmocc`:

```sh
curl -fsSL https://gitlab.tue.nl/20223853/cosmopolitan-distribution-builder-test/-/releases/permalink/latest/downloads/install.sh | sh
```

On Windows, install into `%LOCALAPPDATA%\cosmocc` from PowerShell:

```powershell
irm https://gitlab.tue.nl/20223853/cosmopolitan-distribution-builder-test/-/releases/permalink/latest/downloads/install.ps1 | iex
```

| Shell | Activate | Deactivate |
|---|---|---|
| bash, zsh, ksh93 | `. DIR/activate` | `cosmocc_deactivate` |
| Other POSIX shells | `eval "$(DIR/bin/ape DIR/bin/cosmocc-env.exe activate sh)"` | `cosmocc_deactivate` |
| fish | `source DIR/activate.fish` | `cosmocc_deactivate` |
| Command Prompt | `DIR\activate.bat` | `DIR\activate.bat deactivate` |
| PowerShell | `. DIR\activate.ps1` | `cosmocc_deactivate` |

Replace `DIR` with the installation directory. Activation puts the bundle first on `PATH`.
Pass `--path=replace` to use only the bundle's command directories.

On Unix, compile and run an example:

```sh
cosmocc -o hello.com hello.c
./hello.com
```

`cosmocc` and `cosmoc++` link fat Actually Portable Executables (APEs). For one
architecture, use `x86_64-unknown-cosmo-cc` or `aarch64-unknown-cosmo-cc`. Use the
corresponding `-c++` command for C++. On Windows, use the `.exe` alias for a
per-architecture compiler, or run the fat driver from the bundle's `sh`.
On Unix, use `#!/usr/bin/env COMMAND` to invoke an APE from a script's shebang.

The bundle's CMake builds APEs by default. For a new build directory that names no toolchain
file, compiler (`CC`, `CXX`) or target system, it uses `share/cosmocc/toolchain.cmake`. That
file selects the bundle's clang for the host's architecture and names executables `*.exe`.
Other CMake versions can use it with `--toolchain`. To build for the host instead, set `CC`
and `CXX`, or pass `-DCMAKE_TOOLCHAIN_FILE=`.

The Unix installer accepts `--dir`, `--version`, and `--archive`. If the system's tar
cannot unpack the release, the installer can download the release's `bsdtar`.
For an offline install, supply it with `--bsdtar FILE`.

## Build from source

Use a Debian or Ubuntu host for each architecture. Install `ca-certificates curl xz-utils
bzip2 unzip patch m4 make perl cmake python3 meson ninja-build`.
Run these commands from the repository root:

```sh
./libc.sh
./pgo.sh train
./tools/NAME.sh
./package.sh --native
```

`libc.sh` builds the runtime and APE tools with GCC from cosmocc 4.0.2. `pgo.sh train`
trains the native LLVM profile and builds LLVM with the pinned seed release's Clang.
Repeat the tool step for each recipe in `tools/` except `llvm.sh`. Run `./tools/llvm.sh`
to rebuild LLVM from an existing profile.

The scripts use `o/` by default. Set `O` for a different output directory and `J` for
parallelism. A native package needs its host's tools and both architectures' libc outputs.
Run `./package.sh` with both complete builds to create `cosmocc.tar.xz`.

## Repository layout

| Path | Contents |
|---|---|
| [sources.txt](sources.txt) | Source URLs, checksums, and seed release pins |
| [patches/](patches/) | Numbered source patches and build sidecars |
| [libc.sh](libc.sh), [tools/](tools/), [pgo.sh](pgo.sh) | Libc, tool, and profile build recipes |
| [ci.sh](ci.sh), [package.sh](package.sh) | CI planning, caching, packaging, and release |
| [dist/](dist/), [tests/](tests/) | Drivers, installers, and tests |

See [NOTES.md](NOTES.md) for CI options, patch maintenance, and platform test procedures.
