# Clang port: the libc with cosmocc 4.0.2, every tool with the pinned seed's clang (arm64)

First test of branch `pinned-seed` (NOTES.md, "The pinned seed release"), 2026-11-20, in an
arm64 Linux container as CI runs it (`debian:trixie-slim`, CI's apt packages; Docker on Apple
silicon: 8 CPUs, 8 GB; `O` on a named volume). Seed: release `2026.11.19-90`, `seed-aarch64`.
Raw build logs, one file per attempt: `../tmp/clang-port/logs/<job>/attempt-N.log`.

## Summary

| Job | Status | Time | Notes |
|---|---|---|---|
| libc | fixed | 3m26s | `$B` missing on a fresh `O` |
| dash | fixed | 10s | seed toolchain setup; `-E` wrapper |
| ninja | fixed | 12s | `-Wno-c++11-narrowing` |
| make | fixed | 7s | `-E` wrapper (gnulib) |
| xz | ok | 9s | |
| file | ok (flake) | 8s | lld SIGSEGV in attempt 1 (see "lld crashes") |
| gawk | ok | 10s | |
| gzip | ok | 14s | |
| patch | ok | 19s | |
| sed | ok | 22s | |
| grep | ok | 23s | |
| diffutils | ok (flake) | 22s | lld SIGSEGV in the final run (see "lld crashes") |
| bash | ok | 33s | |
| findutils | ok | 38s | |
| ccache | ok (stats bug) | 33s | statistics stay 0: pre-existing, the GCC-built seed's too |
| bsdtar | ok | 34s | |
| coreutils | fixed | 53s | patch 0003: `bool` operand of `ckd_add` |
| python | ok | 3m24s | PGO task: 9,370 tests, the 3 known failures; tests/python.sh passes |
| git | ok | 3m52s | HTTPS clone (OpenSSL, CA bundle in `/zip`) |
| cmake | ok | 7m31s | C and C++ projects with Ninja and Make, ctest, HTTPS download |

Times are whole jobs (the passing attempt), seed toolchain setup included. All 19 tools build
and work; 125 checks pass (`../tmp/clang-port/logs/verify/final-summary.txt`), plus
tests/python.sh. Open items: the ccache
statistics bug (pre-existing), and the driver fixes for the next seed (findings 2 and 3). Fixes:
3 to lib.sh and libc.sh, 1 patch (coreutils); no libc source change. lib.sh is in the libc job's
key, though: at the final commit CI rebuilds the libc (same content) and so every tool. A full
rebuild at the final commit was started and stopped part way (diffutils hit the lld crash,
python was interrupted); it is to run again later as part of LLVM's PGO training.

## Toolchain-wide findings (affect every tool)

1. **`seed_toolchain` replaced clang with GCC wrapper scripts.** It copied all of `$LIBC` over the
   release, `bin/` included; the libc's `bin/` has upstream's `cosmocc`, `cosmocross` and
   `<arch>-unknown-cosmo-cc -> cosmocross`, which run `aarch64-linux-cosmo-gcc` ("not found").
   Fixed: take the libc's headers, libraries and programs only (no scripts, no links), as
   package.sh's merge ends up with.
2. **The seed's clang preprocesses with `normalize.inc`.** patches/llvm/0007 adds
   `-include libc/integral/normalize.inc` under `-E`/`-M`/`-MM` too; upstream's cosmocross
   doesn't (`$INTENT = cpp`). `c.inc`'s typedefs land in preprocessor output that build systems
   parse: gnulib's warning-flag probe (every gnulib tool), dash's mkbuiltins. Stopgap:
   `seed_cpp_wrappers` (lib.sh). **Real fix for the next seed: in 0007, skip the include when
   the job only preprocesses**, then drop the wrappers.
3. **C++ narrowing of cosmo's run-time constants** (`POLLIN`, errno, signals) in brace
   initializers: GCC warns, clang errors. `-Wno-c++11-narrowing` in the tool jobs' CXXFLAGS.
   Candidate for 0007 as well.

## libc

- Status: fixed. 3m26s for all six modes, headers, tzdata and tools (cosmocc 4.0.2's GCC 14).
- Fresh `O`: `libc.sh` copied 4.0.2 into `$B/gcc` before anything created `$B` (the old seed job
  did). Fixed: `mkdir -p "$B"`.
- Checked: `libcosmo.a` in all six modes, `crt.o`, `aarch64.lds`, `libcxx.a`, 160 header
  entries, the tools (`fixupobj` & co. are ELF `.dbg` slices, so need no assimilating).

## dash

- Status: fixed (toolchain findings 1 and 2). `.comment`: clang 22.1.8, LLD 22.1.8.
- Verified: `-c` with arithmetic, loops, `case`, functions on stdin, exit status; `--strace`,
  `--ftrace`.

## ninja

- Status: fixed (finding 3: `subprocess-posix.cc`, `pollfd pfd = { fd, POLLIN | POLLPRI, 0 }`).
- Verified: `--version` (1.13.2); a real build.ninja that compiles and links with the seed's
  clang (posix_spawn of the compiler), no-op rebuild, `-t clean`; `--strace`, `--ftrace`.

## make

- Status: fixed (finding 2: gnulib's warning flags came from `$CC -E`).
- Verified: `--version` (4.4.1); a Makefile with dependencies at `-j4`, no-op rerun; `--strace`,
  `--ftrace`.

## Verification method (all tools below)

`../tmp/clang-port/verify.sh <tool>` (script `verify-inner.sh` beside it) runs real uses of each
tool's programs in the container and `--strace`/`--ftrace` on one program (a `SYS` and a `FUN`
line each); full output in `../tmp/clang-port/logs/verify/<tool>.log`.

## xz

- Status: ok, first attempt. Verified: roundtrip at `-9`, `xzdec`, `--format=lzma` with
  `lzmadec` and `lzmainfo`, `-t`; tracing on `xz`.

## file

- Status: ok after a retry. Attempt 1: the final relink (with `magic.o`, the compiled database as
  a zip object) failed with `ld.lld command failed due to signal` (SIGSEGV), no backtrace, no
  core. Not reproduced in 68 more links of the same command (20 serial, 48 eight at a time), nor
  the rebuild. Open: an intermittent lld crash, with ThinLTO (its backend threads?). If it
  recurs, run the link with `-v` and the ld.lld command under `--strace`/gdb.
- Verified: text, gzip, ELF (`ARM aarch64`), `--mime-type`, shell script detection, i.e. the
  database embedded in `/zip`; tracing.

## gawk, gzip, patch, sed, grep, diffutils

- Status: ok, first attempt each.
- gawk: sums, associative arrays with regex, `printf` with `atan2`, `gensub`, `strftime`.
- gzip: roundtrip, `-t`, `-lN`, in place compress/decompress.
- patch: apply and `-R` of a `diff -u`, rejected `--dry-run` on the wrong file.
- sed: `s`, `-E` backreferences, `-i`, ranges.
- grep: `-c`, `-Ex`, `-r`, `-vF`, exit status 1 on no match.
- diffutils: `diff` exit statuses, `-u`, `cmp`, `diff3`, `sdiff`.
- Tracing on gawk, gzip, patch, sed, grep, diff.

## bash, findutils, bsdtar

- Status: ok, first attempt each.
- bash: arrays, associative arrays, `[[ =~ ]]`, command and process substitution, exit status.
- findutils: `-name`, `-type -exec +`, `-prune`, `xargs -n1`, `-print0 | xargs -0`.
- bsdtar: tar roundtrip, gzip, xz and zip archives.
- Tracing on bash, find, bsdtar.

## ccache

- Status: ok, with an open, pre-existing statistics bug.
- Verified: a repeated compile with the seed's clang is a `direct_cache_hit` (debug log), the
  objects are identical; `-z`, `-C`; tracing.
- Bug: every statistics counter stays 0 (`-s`, `--print-stats`; the stats files are written,
  all zeros), so the hit isn't counted. The seed release's GCC-built ccache 4.14.3 does the
  same, so it is not from clang. Not investigated further (out of scope for the port); the
  caching itself works.

## coreutils

- Status: fixed. gnulib's `posixtm.c` passes a `bool` to `ckd_add` (`__builtin_add_overflow` in
  cosmo's `<stdckdint.h>`), which clang rejects, as C23 does; `patches/coreutils/0003` makes it
  an `int`. The only one of its 117 `ckd_*` uses that clang refused.
- Verified: `ls`, `sort -rn`, `wc`, `cp`/`mv`/`rm`, `sha256sum`, `base64`, `date` with a zone
  from `/zip`, `stat`/`du`/`df`, `expr`, `tr`, `touch -t ...60` (the patched leap second);
  tracing on `ls`. 105 programs in the multicall binary.

## python

- Status: ok, first attempt, 3m24s with upstream's PGO build (instrumented interpreter, the PGO
  task, the seed's `llvm-profdata`, rebuild with the profile).
- PGO task: `Total tests: run=9,370 failures=3 skipped=556`; the 3 are the known ones (NOTES.md,
  "Python"): `test_re` `test_locale_caching` and `test_locale_compiled` (no Latin-1 locale),
  `test_fstring` `test_filename_in_syntaxerror` (sets PYTHONIOENCODING, which 0001 ignores).
- `tests/python.sh` against a package-like copy (`../tmp/clang-port/pytest-inner.sh`: the library
  zipped into `bin/python` as package.sh's `python_library` does): all checks ok (identity,
  isolation, pinned packages, subprocess, alias, west and its launcher).
- Tracing on `python -c pass`. No `_ssl`, as in the GCC-built seed's python (no OpenSSL in the
  job).

## git

- Status: ok, first attempt, 3m52s (OpenSSL, curl and zlib as private deps).
- Verified: init/add/commit/log/diff, branch and merge, a local clone, `ls-remote` and a
  `--depth 1` clone over HTTPS from github.com (TLS with the CA bundle in `/zip`), `scalar
  version`; tracing on `git`.

## cmake

- Status: ok, first attempt, 7m31s.
- Verified: `cmake`, `ctest`, `cpack --version`; a C and C++ (libc++ `std::vector`) project
  configured with the seed's clang and built with our ninja (`-G Ninja`) and our make (`Unix
  Makefiles`), `ctest` 100% passed; `file(DOWNLOAD https://...)` with `TLS_VERIFY ON`;
  `cmake -E sha256sum`, `cmake -E tar`; tracing on `cmake`.

## Attempts (raw logs: `../tmp/clang-port/logs/<job>/`)

| Job | Attempts | Failed attempts |
|---|---|---|
| libc | 2 | `$B` missing |
| dash | 4 | GCC scripts over clang; `-E` typedefs; (own workaround, later replaced) |
| ninja | 3 | narrowing; rebuilt after lib.sh changes |
| make | 2 | `-E` typedefs (gnulib) |
| file | 2 | lld SIGSEGV (not reproduced) |
| coreutils | 2 | `bool` in `ckd_add` |
| the other 13 | 1 | |

The first attempts of libc, dash, ninja and make predate the log runner: only the last of those
survived (`salvaged-before-runner.log`); the earlier errors are quoted above.

## lld crashes (resolved: two libc races, patches/cosmopolitan/0039 and 0040; NOTES.md)

The seed's `ld.lld` crashed with SIGSEGV twice, each time in the final ThinLTO link of a program,
with no backtrace (cosmo programs print crash reports only when asked) and no core:

- file, attempt 1: relinking `file` with `magic.o`. 68 reruns of that link (48 eight at a time)
  didn't crash.
- diffutils, final run (`attempt-2.log`): linking `diff3`, while make linked `diff`, `cmp` and
  `sdiff` in parallel (each ThinLTO link runs its own backend threads).

Rare, intermittent, with ThinLTO, under parallel load: a race or a stack overflow in lld's
backend threads seem likelier than a bad input. It matters most for the LLVM build itself, whose
ThinLTO link is by far the largest. Next steps: catch one with a backtrace (run ld.lld with
`--strace`, or set `ShowCrashReports` through a wrapper, or under gdb with the seed's debug
symbols), and check whether the seed's libc has patches/cosmopolitan/0034 (8 MiB thread stacks).

Root cause (later the same night): not lld. With the instrumented LLVM the crashes became
frequent (15 in three tools' configure link probes, turning configure answers wrong), and a
configure-sized ThinLTO link reproduced them (20 of 480, 8 at a time). Cores showed two
Cosmopolitan Libc bugs: a store into a mutex after unlocking it (0039), and thread stacks mapped
one MAP_GROWSDOWN page deep, which other mappings then blocked from growing (0040). With both,
0 of 2,880 links crashed. NOTES.md, "lld's intermittent crashes: two libc races".

## PGO LLVM: tests and benchmarks (arm64, 2026-11-20)

The profile: `llvm-profile-aarch64` (`dbbaedc`), attempt 3 of `pgo-train.sh` (6214 s; attempt 1
had the lld crashes above, attempt 2 lost power). `llvm-profdata show`: IR, 176902 functions.

Build: `llvm` attempt 2, 2451 s (ThinLTO alone took 2408 s), key `f1a7651c...`, `bin/llvm`
166.4 MB (ThinLTO alone: 159.6 MB). CMakeCache has `-fprofile-use=.../llvm.profdata`, -O2 after
the tool flags, `-flto=thin`, `LLVM_ENABLE_ASSERTIONS=OFF`. Recompiling three hot files with
`-mllvm -pgo-warn-missing-function`: no hash mismatches (NOTES.md, "LLVM's PGO profile").

Tests (`../tmp/clang-port/pgotest.sh`, `logs/pgotest/`): the suite's one-repetition rehearsal
with the seed toolchain around the new `bin/llvm` (simulator, router for native_sim and the
pico 2 with and without LTO, the world link, the firmware PGO cycle), then the simulator's
ctest: 47/47, 285 s.

Benchmark (`../tmp/clang-port/bench.sh`, results in `../tmp/clang-port/bench/`): toolchains
identical but for `bin/llvm`: the seed release's (`seed`), ThinLTO alone (`thinlto`), PGO+ThinLTO
(`pgo`). Each has its own work copy of the fetched suite, set up untimed; then 5 rounds, the
toolchains in an order that rotates per round. Steps: the simulator's clean build (`sim`); per
router configuration, its 18 objects recompiled (`-cc`) and then the relink alone (`-link`);
the 18-module world link; one -O2 compile of ScalarEvolution.cpp (`tu`, single-threaded).
Medians, with (max-min)/median:

Native macOS (M1, 8 cores, 16 GB; on AC power, Docker stopped; `tmp/bench-mac/`, the release's
arm64 package installed by its `install.sh`, `bin/llvm` replaced by an `apelink -V linux+mac`
APE, 0038 and `seed_cpp_wrappers`/`clang_intrinsics` applied to all of them):

| step | seed | thinlto | pgo | pgo vs thinlto |
|---|---|---|---|---|
| sim | 22.06 (9%) | 21.10 (18%) | 18.49 (11%) | -12.3% |
| simlto-cc | 1.96 | 2.10 (4%) | 1.86 (15%) | -11.3% |
| simnolto-cc | 2.06 (14%) | 2.18 (6%) | 1.99 (8%) | -8.6% |
| pico-cc | 2.05 (14%) | 2.16 (6%) | 1.95 (8%) | -9.7% |
| picolto-cc | 1.82 (13%) | 1.95 (6%) | 1.72 (5%) | -11.9% |
| simlto-link | 6.46 (3%) | 6.36 (4%) | 6.31 (3%) | -0.7% |
| simnolto-link | 5.86 (3%) | 5.80 (2%) | 5.83 (3%) | +0.5% |
| pico-link | 2.11 (3%) | 2.09 (2%) | 2.09 (7%) | +0.3% |
| picolto-link | 2.93 (6%) | 2.88 (3%) | 2.83 (3%) | -1.8% |
| world | 1.25 (3%) | 1.25 (7%) | 1.26 (3%) | +0.9% |
| tu | 9.03 (8%) | 8.51 (4%) | 7.25 (4%) | -14.8% |
| sum | 57.58 | 56.35 | 51.58 | -8.5% |

Docker (`cosmo-build`, 8 CPUs, 8 GiB, the Mac under memory pressure; spreads of 5-40%): sum of
medians seed 54.98, thinlto 54.53, pgo 47.60 s (-12.7%); tu 10.01, 9.37, 7.88 s (-15.9%); sim
27.63, 27.57, 23.99 s (-13.0%); links -1 to -11%, within the noise.

- The links are flat because lld is a small part of them on macOS: a no-op `qbuild sim` takes
  5.85 s, 4.0 s of it Python starting 29 subprocesses (NOTES.md, "macOS: what the native
  benchmark found").
- The fat package's seed (`seedfat`, 270 MB `llvm`) against its arm64 package: sum 55.87 vs
  57.58 s, every step within the noise. Both start in 15 ms (`clang --version` from zsh,
  through the shell prologue) with a 2.7 MB footprint: the loader maps them from the file (0035).
- Correctness: within each toolchain the router's 36 objects (native_sim without LTO, pico 2)
  were identical in every round, and all toolchains' disassemblies were identical, in Docker and
  on the Mac.
