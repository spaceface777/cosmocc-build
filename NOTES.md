# Maintainer notes

## Sources and patches

`sources.txt` pins each archive and its SHA-256. `src` in `lib.sh` checks the hash,
unpacks the archive, and applies `patches/<source>/*.patch` in filename order.
Files alongside the patches can be build inputs. For example, the Python recipe uses
the West launcher and the pure-Python replacement for `rpds`.
The xz recipe applies its CLI patch in a private copy so bsdtar uses the shared,
unmodified xz sources.

Cosmopolitan has no patch directory. Its changes are commits on the `fork` branch of
[spaceface777/cosmopolitan](https://github.com/spaceface777/cosmopolitan), on top of
upstream `master`. `sources.txt` pins the archive of one commit of that branch. To change
the libc, commit to the fork, tag the commit `pin-<first 12 hex digits>`, push the branch
and the tag, and put the commit's archive URL and SHA-256 in `sources.txt`. The tag keeps a
pinned commit downloadable after the branch is rebased. The same rules apply to its commits
as to patches: one logical change each, in dependency order, and corrections folded into
the commit they repair (with a rebase). [tests/cosmopolitan](tests/cosmopolitan/README.md)
gives each commit a number that it keeps, and lists the check for each.

Keep one logical change per patch. Fold follow-up corrections into the patch they repair.
Keep unrelated fixes separate even when they touch the same file. Preserve the series order
where it makes dependencies clear. Number each series consecutively from `0001`.

A patch named `NNNN-OFFICIAL-<upstream name>.patch` is an upstream maintainer's own published fix,
not a change of ours: bash's `bash53-NNN` series. Its header names the upstream file and its
SHA-256. Only the form differs: upstream's `-p0` context diff, rewritten as a `-p1` unified diff
with the files in upstream's order (bash's `configure.ac` before `configure`). Applying the
series must give the same tree as upstream's files.

Check the license of a new source, and of what it links. Git is GPL-2.0-only: it must not link
Apache-2.0 code such as OpenSSL, so its libcurl uses GnuTLS (`tools/git.sh`). The libc's nsync
(Apache-2.0) is in every program, which is an upstream problem.

Use a subject, a short account of the failure and fix, and a unified diff without
timestamps. Preserve attribution for borrowed code. If a patch only serves the
distribution, state the build or packaging rule that requires it.
See [tests/](tests/README.md) for the check associated with each patch.

### Upstream submissions

For Cosmopolitan, build the same small reproducer three times with GCC from the official
cosmocc 4.0.2 release. First use its bundled libc. Then use an unmodified build of the
current upstream `master`. Finally cherry-pick only the candidate commit onto that same commit, rebuild
libc, and relink the reproducer. Record the commit, platform, commands, output, and exit
status. The first two runs must show the bug. The third must show the expected result.
Include the smallest reproducer and both results in the submission. List any patch
dependency and open maintainer question.

For other projects, use the corresponding official release and upstream branch. Keep the
test independent of this distribution where the defect is independent. If upstream has
fixed the bug, keep the patch as a backport while the pin still needs it.

Useful inputs for submission preparation:

| Change | Reproducer or test |
|---|---|
| Cosmopolitan `getauxval(AT_PAGESZ)` | [Page size probe](tests/cosmopolitan/getauxval-pagesz.c), for Windows or x86-64 macOS |
| Cosmopolitan `getdelim` with unbuffered input | [Unbuffered input probe](tests/cosmopolitan/getdelim-unbuffered.c) |
| Cosmopolitan XNU directory enumeration | [Directory enumeration probe](tests/cosmopolitan/readdir-xnu.c), on an OpenZFS volume |
| Cosmopolitan ZipOS parent lookup | [unlink and rmdir checks](tests/cosmopolitan/zipos-unlink.c) |
| LLVM ELF COMDAT with a local signature | The objcopy patch includes a lit test |
| lld ELF relocations, internal sections, and `PROVIDE` | [ELF linker reproducers](tests/llvm/README.md) |

## Seed and PGO

`gcc-boot.sh` builds our GCC and binutils for each target with the host's g++, as programs
for the host. It uses the same sources, patches and `build_gcc` configuration
(`tools/gcc.inc`) as the shipped GCC, so both generate the same code. Each runner builds it
for both targets, because each libc job also builds the other target's loaders. Its key has
no `lib.sh` and no seed: only a change to GCC or binutils rebuilds it.

`libc.sh` builds libc and the APE tools with those GCCs and the seed release's `make`, in
two stages. The first stage uses the seed's build helpers (`zipobj`, `ar.ape`, ...) to build
the tree's own helpers and `fixupobj`. The second stage builds every library mode from a
fresh tree with those programs. The pinned native seed release supplies
Clang to build LLVM. CI uses the new LLVM to build the other tools against this checkout's
libc. The seed overlay replaces headers, libraries, and native helpers while retaining
the seed's Clang drivers. On Linux, it converts the helper APEs to ELF for callers that
use `posix_spawn`.

The overlay has wrappers for preprocessor-only calls. Some configure scripts parse
preprocessor output as text, and the typedefs from `normalize.inc` break those probes.
For linker scripts, pass `-nostdinc` explicitly.

LLVM's IR profile includes source paths in its names for file-local functions.
Use the same LLVM source path for training and the optimized build. Train each architecture
separately. CI stores the training parts and merges them with `llvm-profdata`.
Bump `PROFILE_REV` in `pgo.sh` to retrain with the same inputs.

CI runs each training part in its own job (`pgo.sh list tools`, and `suite` for all the
suite's parts). The parts are measured groups that each take 10 to 15 minutes on either
architecture. `deps`, `python` and `git` are one tool job each. `TOOL_PARTS` must name each
tool job once; the plan job checks this. The LLVM self-training has two parts with the
same counts as one: `llvm-front` builds LLVM's IR and analysis libraries and clang's AST,
and `llvm-back` builds only the libraries that `lldELF` needs in addition
(`LLVM_TRAIN_AFTER`, `train_after` in `tools/llvm.sh`). `llvm-back` also generates the
TableGen headers and precompiled headers that it needs, but it deletes their counts.

GCC also has an IR profile from the seed's Clang. `pgo-gcc.sh` trains the GCC for each target
on that target's own architecture: the instrumented GCC builds C and C++ projects through the
GCC driver, so configure scripts can run their test programs. Both architectures' builds of
that GCC use the profile. Binutils is one program for both targets, so it uses both targets'
profiles merged, and each GCC job fetches both. The profile's key covers GCC's sources and
recipe, the workload, the driver, and the seed, but not `lib.sh`. Bump `PROFILE_REV` in
`pgo-gcc.sh` to retrain it.

## CI and releases

CI runs on GitHub's hosted runners: `.github/workflows/ci.yml` runs `ci.sh` through
`.github/run.sh`, in a `debian:trixie-slim` container, on `ubuntu-24.04` for x86-64 and
`ubuntu-24.04-arm` for AArch64. The plan job computes job keys. It then lists, for each stage
of the workflow, the jobs whose outputs are missing; a stage without jobs is skipped.
Source keys include patch descriptions and sidecars. Changing `lib.sh` also changes
the build keys that use it. Package keys include `dist/`, `tests/`, and the input keys.

The scripts call one another's functions, and shell variables are global. A function must
declare each lowercase variable that it sets `local`. UPPERCASE names are globals: use them
for a value that a function gives back to its caller. The plan job runs `tests/lint-sh.py`
first, which fails on an undeclared lowercase variable. `dist/install.sh` is exempt, as it
runs on users' shells.
The build cache is the container package `ghcr.io/spaceface777/cosmocc-build-cache`: each
result is the tag `<output>.<key>`, with each hash of the key shortened to 40 hex digits. The
package must be public, as GitHub stores private packages only up to a small quota; the plan
warns otherwise. Public, it distributes the GPL programs in it too, so each artifact's
`org.opencontainers.image.source` and `.revision` annotations name the repository and the
commit that built it: its `sources.txt`, `patches/` and the `sources` mirror are the source.

The bootstraps also keep warm caches, separately for every host and target, in the same GHCR
`warm.<output>` tags as the other builds. They use the pinned native ccache binaries in
`sources.txt`, not the seed's ccache (Debian's ccache 4.11 lacks safe `#embed` handling).
The ccache key includes the native package inventory, driver contents and, for GCC, `cc1`
and `cc1plus`. The LLVM bootstrap uses `-O2` and ThinLTO: the extra optimization benefits
both LLVM builds and the GCC builds that follow it. Its lld cache is capped at 3 GiB and
partitioned by the host compiler/linker identity. The host lld lacks LLVM patch 0019, so
configure probes don't use the cache and a failed link discards its cache before another
link can use it. The ccache cache is still saved after a failed build. LLVM bootstrap PCHs
use ccache's depend mode, which avoids false preprocessor-mode hits and bypasses unsupported
`#embed` compiles. The PGO training and explicit checks still build without warm caches.

The completed bootstrap output keys still describe the repository's recipe and sources,
not the rolling Debian image's installed package versions (the plan computes keys on one
architecture without the native compilers). A change in the host packages invalidates
warm-cache hits, not already stored completed bootstrap outputs. For fully pinned native
build inputs, pin the container digest and an APT snapshot in a separate change.

The PGO training clones the training suite from the university's GitLab with a read-only
deploy token: the repository secret `SUITE_AUTH`, as `<username>:<token>`.

Libc is a weak input of LLVM. LLVM's sources are a weak input of its PGO profile. The driver
(`dist/cosmocross.c`) and binutils are weak inputs of GCC's PGO profile.
Branch builds can reuse a previous result when only a weak input changes. On the default
branch, the plan rebuilds in that case unless a maintainer explicitly vouches for reuse.

A run by hand takes these inputs, as in `gh workflow run ci.yml -r main -f vouch=llvm
-f vouch_message='...'`:

| Workflow input | Effect |
|---|---|
| `vouch=llvm`, `profile`, `gcc`, or a list such as `llvm,profile` | Reuse a result whose weak input changed: LLVM, its profile, or GCC's profile. Supply `vouch_message` with the reason. |
| `no_vouch=1` | Require all inputs to match, without requesting any checks. |
| `force=llvm` | Rebuild LLVM with the same builder and compare. |
| `force=selfcheck` | Build LLVM with itself and compare. The seed must have the same LLVM sources. |
| `force=boot` | Build LLVM with Debian's Clang 19, then build LLVM, GCC and the deps job's libraries with that bootstrap instead of the seed. Use it when the libc's ABI changes. |

Both `force=llvm` and `force=selfcheck` imply `no_vouch=1`. When LLVM's sources change,
use `no_vouch=1` to build a release from the new inputs, pin that release as the seed, then
request `force=selfcheck`.

### Object ABI

The compilers and the libc agree on more than the psABI: how code finds the thread pointer,
and which registers it leaves alone. Each architecture has a version of this object ABI, in the
fork's `libc/elf/cosmoabi.h`. The toolchain enforces it (binutils 0004, GCC 0011, LLVM 0020):

- The compilers predefine `__COSMO_ABI__`. The libc's `libc/elf/cosmoabi.c` fails its build
  with a compiler of another version.
- gas and LLVM's assembler put a `.note.cosmo.abi` note with the version in each object. The
  fork's zipobj writes it too. `ld -r` keeps it. Programs don't have it.
- ld.bfd for a cosmo target, and lld with `-z cosmo-abi` (the cosmo clang passes it), refuse an
  object without the note, or with another version. Unmarked raw-data objects (e.g.
  `objcopy -I binary`) are exempt if they contain only plain data, empty assembler bookkeeping,
  ELF tables and untyped/section symbols. Relocations, TLS and LTO are not exempt. A present
  note must be valid and match even for data-only objects. lld reads clang's bitcode module flag
  `cosmo-abi` instead. `-z nocosmo-abi` turns the check off. The libc job's stage 1 uses it:
  the seed's zipobj marks its data objects with the seed's version.

To change the ABI of an architecture, bump its number in the fork's `cosmoabi.h`, in binutils
0004 (`include/elf/common.h`), GCC 0011 and LLVM 0020 (`getCosmoABI` in `ELF.h`), in one
commit with the change, and run CI with `force=boot`. Nothing keeps the old version working:
every ABI-marked object must be rebuilt; unmarked ABI-neutral data need not be. [tests/abi.sh](tests/abi.sh) checks that the compilers agree
with the libc's header.

Code gets the thread pointer from the libc, since no one register holds it on every system:
x86-64 code calls `__get_tls_<reg>` (GCC 0003, LLVM 0005), and AArch64 code calls
`__get_tls_xN`, the accessor of the register that receives it (GCC 0012, LLVM 0021). Both
leave every other register and the flags alone. On AArch64 the call itself changes x30, and
x16 and x17 if the linker needs a veneer. The accessors have upstream's names since AArch64's
ABI 2; in ABI 1 they were `__cosmo_tp_xN`. Both reserve x28, which the libc still sets to the
thread pointer for old code, but stops reading once a program has started.

CI starts expensive XZ compression in independent producer-local runners, not after the
nine packages have finished. Each libc's target libraries and headers, and each deps job's
link inputs, can compress as soon as its producer is stored. Native GCC, LLVM and userspace
jobs depend only on their host's corresponding producers and the libc APE linker/loaders
(the x86_64 libc's universal macOS loader is also needed by arm64). Fat components wait
for their two slices, not for unrelated compilers. The 13 early caches are keyed by just
those inputs and the packaging code, so unchanged components survive other tools' changes.
`package.sh --early` uses the ordinary package's APE linking and Python zip preparation,
but only canonicalizes regular executable duplicates within the partial tree. Early userspace
excludes the upstream compiler/archiver wrappers and generic aliases using the same names
as final integration; GCC creates its empty libgomp.spec in both paths. No complete alias
manifest or flavor-specific driver build is attempted until final integration.

Each host's userspace, GCC (including libgcov and its man pages) and LLVM payload is one solid
XZ block. These records are already available together and are cached as a producer, so extra
size- or directory-based blocks only lose compression history. Keep each libc's target
libraries and auxiliary objects together, separate from common headers and flavor-dependent
intrinsics. Use the target's BCJ filter for target libraries and no BCJ for header-only blocks.
Defer the small dependency header trees to the shared-base residual job so both targets' nearly
identical headers can share a dictionary; the large dependency libraries still compress early.
The base job needs only libc and deps candidates, not GCC or LLVM candidates.

CI still prepares and smoke-tests the nine complete trees (full, GCC and Clang, each for
amd64, arm64 and fat). Clang-only preparation does not wait for GCC. The fat trees are built
on AArch64, and the release job smoke-tests the assembled full-fat archive on x86-64.
The preparation jobs upload fast zstd handoffs of deterministic GNU tar records (three-day
retention). Thirteen residual jobs receive these: one target-library/header group for both
architectures, and userspace, GCC, LLVM and metadata groups for each host variant. Each
compares the complete tar records, including mode and path, against its early candidates.
A precompressed block is reused only when every one of its records exactly matches and
none was already selected. A block that changed (e.g. clang's intrinsics or an alias choice
made by final layout) is not used; the remaining records are compressed once per exact
variant subset. The early and residual GitHub job summaries (also in the logs, prefixed
`package-metrics:`) report adoption per variant, raw and compressed bytes per emitted block,
and separate elapsed times for XZ compression and `xz -t`. Residual totals count each shared
block once, not once per package. Empty variants report n/a; zero late blocks means no XZ
compression at all. Skipped candidates are logged with their sizes and exact-record counts,
distinguishing record mismatches from harmless overlaps and listing missing/changed paths.
Zstd unpack, record hashing, matching, and total Python-stage timings help distinguish
compression from handoff overhead.
These timings are diagnostic only and never enter a cache manifest or release asset. Use
workflow step/job times for runner startup, artifact transfer and end-to-end critical paths;
cache-hit jobs are skipped and have no fresh timing report. This preserves the original tested trees without forcing their integration to wait for early
compression. The temporary raw handoffs and repeat preparation are retained intentionally
as a correctness baseline; the early cache hit rate and residual time should be monitored.

Each large fragment uses one xz thread, the BCJ filters and a 256 MiB dictionary. Early and
residual groups are cached in GHCR as raw tar layers, not recompressed. Early caches also
carry their record manifest as a small separate OCI layer, which the residual jobs fetch
instead of downloading the compressed payloads. Residual manifests refer to early blocks
by name and SHA-256, without duplicating them in the cache. The
package metadata stores the original record-set fingerprints, content hash and BUILD_INFO
record. The release validates the fingerprints and referenced compressed-block hashes,
then copies the compressed blocks into a single XZ stream with a rebuilt index and a single
tar terminator. BUILD_INFO is compressed separately with the terminator. The public archive
names, extraction and installation are unchanged. `package.sh` without the CI's
PACKAGE_PARTS still emits a complete archive as before. If a residual job retry outlives
its handoffs, rerun the preparation jobs (or the workflow).
On the default branch, it publishes changed package contents, `symtabs.tar.xz`, `bsdtar`, and
`SHA256SUMS`, as a GitHub release that it makes the latest. `BUILD_INFO` records tool versions,
build keys, vouches, and checks. Pruning keeps every release (`KEEP_RELEASES` in `ci.sh`). It
deletes build-cache entries older than `CACHE_DAYS` that neither the current keys nor a release use.

Before it publishes, the release job uploads every pinned source that the release `sources`
lacks (`ci.sh mirror`), as the file that its URL names, and checks the SHA-256 of those that it
has. The release notes and `BUILD_INFO` point there and to the commit's `sources.txt` and
`patches/`. This is the source offer of the GPL programs in the packages: GPLv2 (Git) wants the
source from the same place as the programs, and GPLv3 wants it available as long as the programs
are. Never delete an asset of `sources` or a `pin-` tag of the fork while a release that uses it
is published. The mirror skips the seed, native ccache and cosmocc 4.0.2, which are programs, not sources.

## Packaging and loaders

GCC's programs are multicall programs, as BSD's crunchgen makes them (`tools/gcc.sh`). The
name that a program runs as selects the tool:
- `bin/cosmo-binutils` holds binutils for both targets: about 13 MiB, against 50 MiB for
  each target as separate programs. The name or the `<target>/bin` directory selects the
  target. `patches/binutils/multicall.c` dispatches.
- `libexec/gcc/<target>/<version>/cc1` holds `cc1`, `cc1plus`, `lto1` and `lto-dump`: about
  67 MiB, against 235 MiB. The backend links once, and GCC's make links no front end
  (`patches/gcc/0009`). `patches/gcc/multicall.c` binds the ten names that the backend takes
  from a front end. If a new GCC changes those names, the job fails. Update the lists in
  `multicall.c` and `build_gcc_mc`.

The release stores program zip assets without DEFLATE so xz can compress related files
together within each shared component. The default runtime libraries keep uncompressed
debug information.
Executables retain symbols for backtraces and tracing. The bundle has no debug build of the
C library: `-mdbg` fails at once, saying so, in both drivers, as does AddressSanitizer, whose
runtime Cosmopolitan removed. `dist/readme.py` takes `-mdbg` out of the README that the
drivers print for `--help`, and names the bundle's compilers' versions.

The generic names (`cc`, `gcc`, `ar`, `as`, `ld`, `tar`, ...) are links that `dist/bundle.sh`
adds. A fat installation serves both CPUs, so no link can name an architecture. Instead,
`dist/cosmocross.c`, the binutils multicall (`patches/binutils/multicall.c`) and clang each
take the running CPU when their name has no architecture. `dist/bundle.sh` builds its programs
(the GCC drivers, `fatcosmocc`, `cosmocc-env.exe`) for the package's CPUs, as the rest: a fat
APE in a native package would run natively, on another CPU than its compilers and libraries.

The archive carries an alias manifest. Installation creates aliases and selects a native
APE loader. The version in Cosmopolitan's `ape/ape.h` must agree with the installer.
Cached loaders can outlive a release, so a loader version bump changes the cache name.
A bump also renames each `.ape-<version>` name that `ape/ape-m1.c` spells out itself.

Windows on ARM64 has an APE loader of its own, `ape/ape-arm64.exe`, a native ARM64 PE that
maps a program's AArch64 image at its link address, as the Apple Silicon loader does. `apelink
-W` makes it the PE image of an AArch64 APE, and stores it in a fat APE, whose x86-64 program
starts it from a copy in `%LOCALAPPDATA%\cosmo` on an ARM64 machine. Both libc jobs build it
(`libc.sh`), and every apelink here passes it: `package.sh`, `dist/bundle.sh`,
`dist/fatcosmocc.c`, `dist/cosmocross.c` and clang's driver (`patches/llvm/0006`).

The macOS loader is one universal Mach-O, `bin/ape.macho`: the x86-64 libc's loader and the
Apple Silicon one that the fork prebuilds, `build/bootstrap/ape-arm64.macho`. The x86-64 libc
build makes it (`ape/ape-universal.S`), and `libc.sh` installs it. Every APE embeds it and
installs it as `$TMPDIR/.ape-<version>`, and the installer as `bin/ape` and
`~/.ape-<version>`. XNU runs the slice for the CPU, and Rosetta the x86-64 slice in a process
that it translates. A loader for one CPU at that shared path would start every later APE on
that CPU: release 142 could leave an x86-64 one after a Rosetta run, and then lld aborted on
every native link. The x86-64 prologue (`ape.S`) carries the universal loader too, gzipped,
and extracts it on macOS. The arm64 clang driver also links `bin/ape.macho` into its APEs
(`patches/llvm/0006`).

XNU names a process after the file that it executes, which for an APE is the loader. The Apple
Silicon loader therefore clones itself as `$TMPDIR/.ape-<version>.d/NAME` when it runs a
program under another name. The APE prologue and cosmo's `execve()` run that clone first.
The x86-64 loader makes no clones, so programs under Rosetta and on Intel Macs keep the
loader's name.

The Apple Silicon loader checks that fixed-address program segments fit in its address
space. It maps executable pages from a signed private clone or copy in `$TMPDIR`.
A direct mapping of the original can retain a stale signature while another process has
the file open. That can kill the next run after an in-place rebuild.

If `ape/ape-m1.c` changes, run `build/bootstrap/ape-arm64.sh --update` in the fork on Apple
Silicon, in the same commit: it rebuilds `build/bootstrap/ape-arm64.macho` and records the
hash of its source, which `libc.sh` checks. The release publishes that file as
`ape-arm64.macho` from `dist/ape-arm64.macho`, which must be a copy of it: `package.sh` checks.

## Tests and current limits

- `python3 -I tests/package-parts.py` tests all nine archive compositions and XZ index assembly
  with small fixtures; the plan runs it.
- `package.sh --smoke-test DIR` checks a packaged toolchain, including the compiler,
  Python, HTTPS, tracing, and coverage. The package build also checks PE images.
- `dist/test.sh` checks installation and activation on Unix, including a Mac test for
  rebuilding a program while its file is open. `dist/test-wine.sh` covers the Wine path.
- `tools/python.sh` allows three failures in CPython's PGO task. Two locale checks
  need a Latin-1 locale. One f-string check expects `PYTHONIOENCODING` to take effect.
- The seed's C++ flags suppress narrowing diagnostics for Cosmopolitan constants that
  become available at run time. Keep that flag until the affected code or ABI changes.
- Distinguish Wine results from native Windows results. Windows timer behavior and
  scheduler-dependent failures need tests on real Windows.

Git history holds the retired GCC 16 and binutils port, earlier loader designs, and
the detailed Clang and PGO experiments. The last checkout with the full journals is
`cdedffaeedccdeacebfab5558c3f5caeed6c65c8`.
