# cosmocc-build

Reproducible build of a Cosmopolitan (`cosmocc`) toolchain from source: GCC 16 + binutils
with working LTO, cosmopolitan libc from master, and the tools below, all as fat APE binaries
that run on Linux, macOS, Windows and the BSDs, on x86_64 and arm64.

| what       | version          | notes |
|------------|------------------|-------|
| GCC        | 16.2.0           | + ahgamut's `-fportcosmo` (`patches/gcc.patch`), C/C++ for x86_64 + aarch64 |
| binutils   | 2.47             | GCC's LTO plugin linked in statically (`lto-plugin-static.c`) |
| libc       | cosmopolitan `aefad27c0` | standard cosmo build flags, all 6 library modes |
| GNU make   | 4.4.1            | |
| ninja      | 1.13.2           | |
| ccache     | 4.14.3           | |
| CMake      | 4.4.5            | libuv ported to its POSIX backend (`patches/cmake.patch`) |
| git        | 2.56.1           | with HTTPS (curl 8.23 + OpenSSL 4.1 + zlib 1.4) |
| clang-format | 22.1.8      | also installed as `clang-format-22`. cosmocc 4.0.2's `libexec/clang` (`-mclang`) is intentionally dropped |

Everything the toolchain builds is compiled with `-Os -flto=auto -ffat-lto-objects`.

## Usage

```sh
./build.sh seed          # bootstrap: cosmocc 4.0.2 -> GCC 16 (stage1) + cosmopolitan libc
./build.sh tool <name>   # gcc | make | ninja | ccache | cmake | git | llvm (= clang-format)
./build.sh package       # join both architectures into o/cosmocc.tar.xz
```

Each command builds the slice for the host architecture (`ARCH=x86_64|aarch64`, default
`uname -m`) under `o/` (override with `O=`, parallelism with `J=`). `package` needs the seed and
tool outputs of *both* architectures in `o/`. In CI (`.gitlab-ci.yml`) every seed/tool job runs
once on an amd64 and once on an arm64 runner, and `package` collects their artifacts.

Host requirements (Debian/Ubuntu): `ca-certificates curl xz-utils bzip2 unzip patch m4 make perl
cmake python3`. No host compiler is needed: the bootstrap is the pinned cosmocc 4.0.2 release.

## How it works

1. **seed**: cosmocc 4.0.2's GCC 14 first builds cosmopolitan master's libc ("tc0"), then
   binutils 2.47 + GCC 16 (stage1) against it. Stage1 then rebuilds cosmopolitan libc in all
   modes, with cosmo's vendored GCC intrinsics headers regenerated from GCC 16.
2. **tool**: every project, including GCC/binutils themselves (both targets), is built by the
   seed as an `$ARCH` ELF slice, installed in the cosmocc directory layout.
3. **package**: merges seed + tools per architecture, and `apelink`s every executable's two
   slices into one fat APE binary.

All sources are pinned by URL + sha256 at the top of `build.sh`. Patches live in `patches/<name>.patch`
and are applied automatically when a source is unpacked. See `NOTES.md` for the reasoning
behind every non-obvious step.
