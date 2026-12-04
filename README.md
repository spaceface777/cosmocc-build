# cosmocc-build

Builds a Cosmopolitan toolchain with GCC and binutils, Clang and lld, libc++, and the
Cosmopolitan C library.
The release includes CMake, Ninja, Make, Git, curl, pkg-config, Python with West, a POSIX
userland, and libraries to link: zlib, zstd, liblzma, bzip2, OpenSSL, libcurl, PCRE2, SQLite,
libffi, ncurses and libedit.
See [sources.txt](sources.txt) for the exact source versions and checksums.

| Host | x86-64 | AArch64 |
|---|---|---|
| Linux with glibc | Yes | Yes |
| macOS | Yes | Yes |
| Windows | Yes | Yes |

On Windows, the toolchain and the programs it builds need Windows 10 version 1803 or later.
Windows on ARM runs AArch64 programs natively, through the APE loader that they carry, and the
AArch64 half of fat programs too.

Each release has three flavors, each as a fat archive and two native archives:

| Flavor | Compilers | Fat | Native |
|---|---|---|---|
| full | GCC (the default) and Clang | `cosmocc.tar.xz` | `cosmocc-amd64.tar.xz`, `cosmocc-arm64.tar.xz` |
| gcc | GCC | `cosmocc-gcc.tar.xz` | `cosmocc-gcc-amd64.tar.xz`, `cosmocc-gcc-arm64.tar.xz` |
| clang | Clang | `cosmocc-clang.tar.xz` | `cosmocc-clang-amd64.tar.xz`, `cosmocc-clang-arm64.tar.xz` |

The fat archive contains executables for both architectures. Each native archive contains the
tools for one architecture. Both contain the libraries (the C library, zlib, OpenSSL, ...) for
both compiler targets. The full and clang flavors also provide C runtimes for the Raspberry Pi
Pico and Pico 2.

## Install and use

On Linux or macOS, install into `~/.local/share/cosmocc`:

```sh
curl -fsSL https://github.com/spaceface777/cosmocc-build/releases/latest/download/install.sh | sh
```

On Windows, install into `%LOCALAPPDATA%\cosmocc` from PowerShell:

```powershell
irm https://github.com/spaceface777/cosmocc-build/releases/latest/download/install.ps1 | iex
```

The installers download the native archive for the machine's CPU. To choose a flavor, or the fat
archive for an installation that machines of both CPUs share, set the variables for the
shell that runs the installer, after the pipe:

```sh
curl -fsSL .../install.sh | COSMOCC_FLAVOR=clang sh    # cosmocc-clang-<cpu>.tar.xz
curl -fsSL .../install.sh | COSMOCC_FAT=1 sh           # cosmocc.tar.xz
```

On Windows, set `$env:COSMOCC_FLAVOR` and `$env:COSMOCC_FAT` before you run `install.ps1`.

The installers unpack the release next to any earlier installation and set it up there. Then the
new `cc` compiles a program on the machine (`share/cosmocc/recompress.c`, with the bundled zlib),
which tests the toolchain. That program compresses the files embedded in the release's programs,
and the debug information of its libraries (zlib, with the bundle's objcopy): the archive keeps
them uncompressed, which makes the download smaller, and compressed they take about 140 MB less
disk. If a step fails, the earlier installation stays as it is, and nothing else
changes. Then the installer installs the APE loader as `~/.ape-<version>`.

Only shells and the bundle's own programs can start the bundle's commands: the kernel cannot
start an APE directly. On Linux, other programs, such as Python's `subprocess` or a venv's
scripts, fail with "Exec format error", or run a host command of the same name that comes later
on `PATH`. To fix this, run `sh DIR/share/cosmocc/binfmt.sh`. It installs the APE loader as
`/usr/bin/ape` and registers it with the kernel's binfmt_misc, also at boot with systemd. It
uses sudo. From a terminal, the installer asks whether to do this; `--binfmt` does it without
asking, and `--no-binfmt` doesn't ask. `binfmt.sh --remove` undoes it.

| Shell | Activate | Deactivate |
|---|---|---|
| bash, zsh, ksh93 | `. DIR/activate` | `cosmocc_deactivate` |
| Other POSIX shells | `eval "$(DIR/bin/ape DIR/bin/cosmocc-env.exe activate sh)"` | `cosmocc_deactivate` |
| fish | `source DIR/activate.fish` | `cosmocc_deactivate` |
| Command Prompt | `DIR\activate.bat` | `DIR\activate.bat deactivate` |
| PowerShell | `. DIR\activate.ps1` | `cosmocc_deactivate` |

Replace `DIR` with the installation directory. Activation puts the bundle first on `PATH`.
Pass `--path=replace` to use only the bundle's command directories.

The bundle has the usual generic names: `cc`, `c++`, `gcc` and `g++`, `clang` and `clang++`,
`ar`, `nm`, `as`, `ld` and the other binutils, `gcc-ar`, `gcc-nm`, `gcc-ranlib` and `gcov`,
and `tar` (`bsdtar`). After activation, they take
the place of the host's. Start with these. The compilers and binutils work for the CPU that they
run on. In a native package, every program is for its CPU, also where it runs under emulation
(the amd64 package on an ARM64 machine builds x86-64 programs). In the fat package, on a Mac, they
run as the CPU that starts them (`arch -x86_64 cc` builds x86-64 programs); on Windows on ARM64,
natively. The clang package has `cc`, `c++`, `clang`, `clang++` and the llvm tools under these names.

On Unix, compile and run an example:

```sh
cc -o hello hello.c
./hello
```

The generic compilers link Actually Portable Executables (APEs) for the CPU that they run on,
with `NAME.dbg` beside each, the ELF with its debug information. Programs are linked with their
debug information zlib-compressed, which halves it; `-gz=none` keeps it uncompressed. Name the
output `*.elf` for an ELF instead. On Windows, which starts only programs with an extension, a name without one gets
`.exe`, as with MinGW's GCC: `cc -o hello hello.c` writes `hello.exe`, which `hello` runs. To build
for a given architecture, use `x86_64-unknown-cosmo-cc` or `aarch64-unknown-cosmo-cc`, and the
matching `-c++` command for C++. They make an APE only for an output named `*.com` or `*.exe`, and
an ELF otherwise, as build systems expect of a cross compiler. The generic names also take Apple's
`-arch x86_64` or `-arch arm64` (or `amd64`, `aarch64`) and build APEs for that architecture. The
per-architecture commands and `cc` use GCC where the flavor has it. Pass `-mclang` to use Clang
instead, or run `x86_64-unknown-cosmo-clang` and `aarch64-unknown-cosmo-clang` (`-clang++` for C++).
In the clang flavor, every command uses Clang. `fatcosmocc` and `fatcosmoc++` (upstream's `cosmocc`)
link fat APEs, with both architectures' programs. A link to `foo` also leaves `foo.com.dbg` and
`foo.aarch64.elf`, the ELF programs. Each object has an AArch64 twin in `.aarch64/` beside it: make
archives of them with `cosmoar` and `cosmoranlib` (in CMake, set `CMAKE_AR` and `CMAKE_RANLIB` to
them). With `-MD` or `-MMD`, the dependency file lists both architectures' headers. Don't use ccache
with `fatcosmocc`: it keeps only the x86-64 object. On Windows, use the `.exe` aliases, or run
`fatcosmocc` from the bundle's `sh`. On Unix, use `#!/usr/bin/env COMMAND` to invoke an APE from a
script's shebang.

The compilers find the bundle's libraries without flags: link one with `-lNAME`, such as `cc -o
get get.c -lcurl -lssl -lcrypto -lzstd -lz`. `pkg-config` lists what each needs, for the CPU
that it runs on, and `x86_64-unknown-cosmo-pkg-config` and `aarch64-unknown-cosmo-pkg-config`
for a given architecture: `cc -o get get.c $(pkg-config --static --cflags --libs libcurl)`. It
never reads the host's `.pc` files. With `COSMOS` set, the compilers also search
`$COSMOS/include` and `$COSMOS/lib`, and `pkg-config` searches `$COSMOS/lib/pkgconfig` first:
install other libraries there, with `--prefix=$COSMOS`. If `PKG_CONFIG_PATH` or
`PKG_CONFIG_LIBDIR` is set, `pkg-config` also reads the `.pc` files there, the host's too. The
bundled `curl`, Git and Python verify HTTPS with Mozilla's CA certificates, which they carry.
`SSL_CERT_FILE` and `SSL_CERT_DIR` select others for `curl`, Python and CMake. Git uses GnuTLS,
not OpenSSL, which its GPLv2 license excludes: set `http.sslCAInfo` or `GIT_SSL_CAINFO` instead.

The bundle's CMake builds APEs by default. For a new build directory that names no toolchain
file, compiler (`CC`, `CXX`) or target system, it uses `share/cosmocc/toolchain.cmake`. That
file selects the bundle's default compiler for the host's architecture and names executables
`*.exe`.
`find_package` and the other `find_*` commands search `$COSMOS`, then the bundle's libraries for
the target, and then the host's directories. Other CMake versions can use it with
`--toolchain`. To build for the host instead, set `CC` and `CXX`, or pass
`-DCMAKE_TOOLCHAIN_FILE=`.

### Limits

- Programs are static. There are no shared libraries (`-shared` fails), and `dlopen` always
  fails, though configure scripts find it. `-fPIE` and `-pie` have no effect.
- `strip` and `objcopy` read an APE as the PE file that it also is. `strip` leaves an APE as it
  is: its debug information is in `NAME.dbg`. `objcopy` refuses an APE. Use `cc -s` to link
  without the symbol table.
- The bundled Python loads no extension modules. `pip` installs pure Python packages only:
  `sysconfig.get_platform()` is `cosmo-<cpu>`, which no binary wheel is for. Python ignores
  `PYTHONHOME` and the user's site-packages; it reads the other `PYTHON*` variables, such as
  `PYTHONPATH`. Activation unsets `PYTHONPATH` and `PYTHONHOME`.
- `tar` is bsdtar. It doesn't have GNU tar's `--sort`, `--transform` or `--format=gnu`.
- `--path=replace` doesn't make a sandbox. The bundle lacks Perl, m4, Autoconf, Automake,
  `which`, `getconf`, `locale`, `zip` and `unzip`, and `make` runs recipes with `/bin/sh`.

The Unix installer also accepts `--dir`, `--version`, `--flavor` (`full`, `gcc` or `clang`),
`--fat`, and `--archive`. If the system's tar
cannot unpack the release, the installer can download the release's `bsdtar`.
For an offline install, supply it with `--bsdtar FILE`.

## Build from source

Use a Debian or Ubuntu host for each architecture. Install `ca-certificates curl xz-utils
bzip2 unzip patch m4 make perl cmake python3 meson ninja-build g++`.
Run these commands from the repository root:

```sh
./gcc-boot.sh x86_64
./gcc-boot.sh aarch64
./libc.sh
./pgo.sh train
./tools/NAME.sh
./package.sh --flavor full --native
```

`gcc-boot.sh` builds our GCC for one target with the host's compiler. `libc.sh` builds the
runtime and APE tools with those GCCs and the pinned seed release's build tools. `pgo.sh train`
trains the native LLVM profile and builds LLVM with the pinned seed release's Clang.
Repeat the tool step for each recipe in `tools/` except `llvm.sh`, including `gcc-x86_64.sh`
and `gcc-aarch64.sh`, which build GCC for each target. Run `./tools/llvm.sh`
to rebuild LLVM from an existing profile.

The scripts use `o/` by default. Set `O` for a different output directory and `J` for
parallelism. A native package needs its host's tools and both architectures' libc outputs.
Run `./package.sh` with both complete builds to create `cosmocc.tar.xz`. `--flavor gcc` or
`--flavor clang` creates the flavor with one compiler.

## Repository layout

| Path | Contents |
|---|---|
| [sources.txt](sources.txt) | Source URLs, checksums, and seed release pins |
| [patches/](patches/) | Numbered source patches and build sidecars |
| [gcc-boot.sh](gcc-boot.sh), [libc.sh](libc.sh), [tools/](tools/), [pgo.sh](pgo.sh) | Bootstrap GCC, libc, tool, and profile build recipes |
| [ci.sh](ci.sh), [package.sh](package.sh) | CI planning, caching, packaging, and release |
| [dist/](dist/), [tests/](tests/) | Drivers, installers, and tests |

See [NOTES.md](NOTES.md) for CI options, patch maintenance, and platform test procedures.

## License

The repository is under the ISC license ([LICENSE](LICENSE)). The patches in `patches/` are
under the license of the project that they change. `LICENSE` lists the other exceptions. Each
release bundles software under its own licenses: its `README.md` (section "Legal") describes them
and says where the source is.
