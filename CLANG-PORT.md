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

### Second native run: after the libc fixes, and the relinked PGO LLVM (2026-11-20)

`pgo2`: the PGO LLVM relinked in its warm build tree against the libc with 0041-0043
(`../tmp/clang-port/relink-llvm.sh`): only `libcosmo.a` replaced, headers untouched, the seed's
own llvm in the sysroot again (a python job with `PGO_LLVM` had swapped it), CMake's `link.txt`
run by hand (`make` wanted to recompile 1,256 files after that job refreshed the sysroot's
headers). The link took 492 s; the 2,000 largest functions have the same sizes as before; the
rehearsal and 47/47 tests pass. All four trees got the rebuilt Python (0041) and the 0043
loader, so only `bin/llvm` differs. 6 rounds, the first discarded as warm-up (round 1 of the
first run was 0-79% slow); Docker quit, AC power. Paired per round, median of rounds 2-6, with
bootstrap 95% intervals (`bench/analyze2.py`):

| step | seed (s) | pgo vs thinlto | thinlto vs seed | pgo2 vs pgo |
|---|---:|---|---|---|
| sim | 22.78 | -14.4% [-19.6, -13.3] | -4.2% | +2.2% |
| simlto-cc | 1.96 | -13.6% [-18.5, -9.3] | +10.7% | +2.3% |
| simlto-link | 2.12 | -5.0% [-9.4, -3.3] | -1.1% | +4.8% |
| simnolto-cc | 2.14 | -11.7% [-14.0, -6.8] | +6.8% | +2.0% |
| simnolto-link | 1.48 | -3.9% [-5.9, -1.1] | +0.7% | +4.7% |
| pico-cc | 2.09 | -13.5% [-13.8, -9.3] | +10.0% | +0.9% |
| pico-link | 1.27 | -1.8% [-2.3, +1.5] | +1.3% | +0.9% |
| picolto-cc | 1.90 | -11.9% [-16.3, -9.7] | +8.5% | -0.6% |
| picolto-link | 2.13 | -3.4% [-5.1, -1.8] | -0.3% | -1.7% |
| world | 0.42 | -3.2% [-7.5, +0.7] | -0.5% | 0.0% |
| tu | 9.02 | -14.2% [-15.1, -13.7] | -5.0% | +1.3% |
| total | 47.30 | -12.3% [-15.0, -11.4] | -2.1% | +1.6% [+0.3, +8.8] |

- The links now measure the linker: Python's 140 ms spawns gone, native_sim relinks take 2.1 and
  1.5 s instead of 6.4 and 5.8 s, the world link 0.42 s instead of 1.25 (Docker: 0.49). PGO now
  shows there too, most in the LTO links (-3 to -5%: lld's ThinLTO backend is LLVM's optimizer).
- `pgo2` vs `pgo`: no difference that the noise resolves (single-file compiles below: -0.5 to
  -2%); none was expected, LLVM's processes spawn nothing. The relink was for the libc fixes.
- Noise: rounds 3, 5 and 6 each had a step 22-88% off, round 6 ran 4% slow overall (something
  else on the Mac); hence pairing by round and medians.

Single-file compiles (`bench/fe-bench.py`, single-threaded, median of 5-7, ms), splitting
clang's stages: `syntax` = `-fsyntax-only` (front end); `act.c` is the router's largest file with
its pico 2 (Thumb, `-Os -flto=thin`) or native_sim (AArch64, `-Os`) command, both with Zephyr's
`-g`; scev is ScalarEvolution.cpp (C++, AArch64, no `-g`):

| | seed | thinlto | pgo |
|---|---:|---:|---:|
| act.c pico: syntax / build (-Os -flto=thin) | 695 / 1315 | 686 / 1499 | 553 / 1307 |
| act.c native_sim: syntax / O0 / -Os | 577 / 1330 / 1367 | 558 / 1485 / 1542 | 449 / 1335 / 1334 |
| act.c native_sim O0: -g / -g0 | 1438 / 897 | 1489 / 883 | 1363 / 743 |
| scev: syntax / O0 / O2 | 2040 / 3472 / 9321 | 1963 / 3241 / 8886 | 1575 / 2727 / 7606 |
| scev O0: no -g / -g | 3351 / 4272 | 3277 / 4164 | 2721 / 3541 |

- The front end: thinlto = seed (-1 to -4%), pgo 20-23% faster on both languages.
- Why our ThinLTO-only LLVM compiles the router's C 7-14% slower than the seed's, though it is
  faster on scev: not the front end, not the Thumb backend (native_sim's AArch64 does the same),
  but debug information. Without `-g`, act.c compiles as fast as with the seed (-1.6%); `-g`
  costs 540 ms of the seed's 1438 (38% of the compile), 606 with thinlto (+12%) and 619 with
  pgo (+15%), while PGO speeds up the rest by 17%. For C++ (scev) `-g` costs 921, 887 and 821.
  So the PGO LLVM's weakest spot is C debug information, which the training builds did have
  (Zephyr's `-g`). Which part (DIBuilder, DwarfDebug) is for a profiler; untested so far. The
  seed's O0 time moved 8% between two sessions (1330, 1438), so read +12/+15% as indicative.
- The link line has `-Os` after `-O2` (the tool flags come again in LDFLAGS): harmless, clang
  passes `-Os` to the LTO backend as O2, and the objects' functions are not optsize (the compile
  lines end in `-O2`).
- Correctness: in each of the four toolchains the 36 router objects were identical in all 6
  rounds, and identical (disassembly) across the four.

### Why C with -g was slow (2026-11-20)

Tools in `../tmp/dbgprof/`: `run.sh` (act.c's native_sim command with any toolchain),
`prof.py` (macOS `sample` at 1 ms on the APE process, its code addresses symbolized with the
ELF's symbols: our builds' `bin/llvm`, the seed's from the CI build cache's pre-apelink ELF,
package 1739, `aarch64-tools-llvm.tar.xz`, whose 150,407 shared symbols have the release
symtab's addresses), `phases.py` (samples split into front end, IR generation, backend by their
stacks), `annotate.py` (samples per instruction), `bsearch.c`, `relink-branchy*.sh`.

- `-ftime-report`, act.c at -O0 (user s, median of 5): IR generation with `-g` 0.347 (seed),
  0.527 (thinlto), 0.498 (pgo); with `-g0` 0.049, 0.045, 0.036. So debug information's IR
  generation took 298, 482, 462 ms: 1.6 times the seed's in both our builds, PGO or not.
- Samples per compile: seed 520 front end, 333 IR generation, 405 backend; pgo 376, 481, 323.
  IR generation's samples are the location lookups of `ApplyDebugLocation`/`EmitLocation`:
  `SourceManager::getFileIDLocal` (the seed's 175; ours inlined into `ApplyDebugLocation`, 212),
  `getFileLocSlowCase`, `getPresumedLoc`.
- The instructions: the seed's (GCC) binary search branches (`ldr; cmp; b.hs`); ours (clang,
  thinlto and pgo alike) selects (`ldr; cmp; csel; csinc`), the hottest instruction (95 samples)
  being the load that waits for the previous probe. `-print-stats`: 1,236,695 SLocEntries,
  132.6 million binary probes with `-g`, 16.8 million without.
- A synthetic search over such a table (`bsearch.c`, uniform or clustered lookups) showed selects
  0-23% slower per probe and noisy (efficiency cores): too little to explain it. So the real test:
  relink the PGO LLVM with only SourceManager.cpp changed. Compiling it natively with
  `-mllvm -aarch64-enable-early-ifcvt=false -mllvm -two-entry-phi-node-folding-threshold=0`
  kept the selects (`pgo3`: the same speed as pgo, so the inlining into ApplyDebugLocation isn't
  it either). An empty asm statement in the taken arm, compiled as before (ThinLTO bitcode, the
  profile, the source at its own path, as IR PGO names file-local functions by it), made all five
  inlined copies branch (`pgo4`).
- act.c, -O0, median of 7, interleaved (user s; wall for the whole compile):

  | | seed | pgo | pgo3 (not inlined) | pgo4 (branch) |
  |---|---:|---:|---:|---:|
  | `-g`: front end | 0.577 | 0.442 | 0.443 | 0.415 |
  | `-g`: IR generation | 0.366 | 0.527 | 0.528 | 0.323 |
  | `-g`: machine code | 0.417 | 0.362 | 0.362 | 0.364 |
  | `-g`: wall | 1.500 | 1.449 | 1.449 | 1.218 |
  | `-g0`: wall | 1.021 | 0.837 | 0.846 | 0.819 |

  The real compile gains far more than the synthetic search: its lookups aren't random, so the
  branch predicts well and its speculative loads hide most of the latency. `patches/llvm/0015`
  makes it permanent; the llvm job's next build has it (its key changes), and the profile still
  fits (the asm adds no block).

## x86-64 PGO on the MiniPC, then the PGO pipeline (2026-11-20)
Raw logs: `~/cosmo-work/pgo/tmp/clang-port/logs/` on the MiniPC (Intel N100, 4 cores, at most 3
for this work: every job under `taskset -c 1-3`).
- libc: 763 s. The suite's one-repetition rehearsal with the seed toolchain (`pgotest.sh`):
  attempts 2 and 3 died of the seed lld's SIGSEGV in two different `-r` links (the conveyor
  applet's `zephyr_pre0` link, the router's `linked.o`); the same link reran 5 times without a
  crash, so the libc races, not the suite. Attempt 4, with a copy of the seed whose `ld.lld` runs
  `--threads=1 --thinlto-jobs=1` (rehearsal only): every step passes, ctest 47/47 (`world.gui`
  skips without a display, as on arm64). The suite needed no change for x86-64.
- The seed's `bin/llvm` with symbols: the build cache's `x86_64-tools-llvm.tar.xz` (package
  1739) is the release's: all 162,496 symbols it shares with the release's `symtab.amd64` have
  the same address; GCC 16.2.0 built it.
- `pgo-train.sh` attempt 1: libc again (its own output tree), then the instrumented LLVM, at
  37% after about 50 minutes, sharing the 3 CPUs with the rehearsal; stopped by hand. Hours per
  stage on the MiniPC, where the runners take 76-88 minutes for the whole llvm job: the training
  moves to CI (NOTES.md, "LLVM's PGO profile").
- Found on the way: the arm64 profile's file-local functions (55,889 of 176,902) are named by the
  training's source path, `/o/pgo-train/src/llvm/...`, never the build's (NOTES.md). A test file
  trained in one directory and compiled from another: "no profile data available for function
  f". So the arm64 gains above came from two thirds of the profile.
- `llvm-profdata merge -weighted-input=5,<run>` twice and `=1,<run>` once of the same run: block
  counts 1,000,000 and 100,000, and 1,100,000 summed (the seed's llvm-profdata through
  `ape-x86_64.elf`, one thread): the pipeline's weights work as repetitions would.

## The PGO pipeline's first runs (2026-11-20/21)
- Pipeline 200610 (child 200611): libcs 9 and 8 min, the instrumented LLVMs 80 min (amd64) and
  55 min (arm64; `bin/llvm` has `/tmp/llvm-pgo-counts/default_%m.profraw` built in and 77,685
  `__profc_` counters); every suite part failed at once (`$B` didn't exist yet in a fresh job,
  `ffdefbe`), the tool parts worked. Cancelled.
- Pipeline 200621 (child 200622), with the libcs and instrumented LLVMs from the cache: all 26
  jobs passed. Workloads 2-9 min per suite part, 7-30 min per tool part; merges 1 min; the
  optimized LLVMs 54 min (arm64) and 75 min (amd64).

  | | arm64 | amd64 |
  |---|---:|---:|
  | profile functions | 176,902 | 177,230 |
  | file-local functions from another path | 0 of 55,889 | 0 of 55,842 |
  | IR PGO hash mismatches in the build | 2 | 2 |
  | profile `.profdata.xz` sha256 | `84fc07e6...` | `6cbcad0f...` |
  | `llvm-pgo` tarball sha256 | `8424bcd5...` | `c5be433a...` |

  Version `22.1.8-20261120-96`; every upload matched the registry's SHA-256 and an anonymous
  download's. The two mismatches are `main` in clang-tblgen and clang-format: the profile's one
  `main` record is the multicall driver's, the only `main` the training runs.
- The new arm64 profile against the first: 44,868 functions ran against 44,871, file-local ones
  9,450 against 9,449, so the weighted parts train what the repetitions did; its file-local names
  are now the build's (`/builds/.../o/src/llvm/`).
- Tests: arm64 natively on macOS (the `llvm-pgo` ELF apelinked, in a copy of `tc-pgo`): every
  suite part, then ctest 47/47 (969 s). amd64 on the MiniPC (dev toolchain, `bin/llvm`
  byte-identical to the upload): every suite part, then ctest 46/47, `applet.conveyor.timeout`
  failing in lld with "Invalid memory address": the mremap() race of NOTES.md (`0044`). Rerun:
  20 of 20 and 47/47 twice.

## One pipeline instead of the PGO pipeline (2026-11-21)
- The phase-2 plan (promoted LLVM pinned in `sources.txt`, a bootstrap from apt.llvm.org's clang
  22, keys on builder hashes and a fixed point reached over several pipelines) went through an
  adversarial review: keys that the plan can't compute, races in the registry, a stale-profile
  loop, and the boot-to-cosmo comparison crossing C libraries. Its simplified replacement is
  NOTES.md, "One pipeline: the seed builds LLVM" (branch `unified-pipeline`, from `efaadbd`;
  `pgo-pipeline` keeps the superseded commits).
- Tested without CI (`../tmp/unified-pipeline/`): `dash -n` on every script; `ci.sh plan`
  simulated with a fake registry (`bin/curl`: HEAD, GET, upload and the package list over a
  directory), `scenarios.sh`, results in `results.txt`:

  | change | jobs | LLVM builds | training |
  |---|---:|---:|---:|
  | none (all stored) | 1 (up to date) | 0 | 0 |
  | libc, default branch | 49 | 2 (log names the vouch) | 0 |
  | libc, branch | 46 | 0 (lags) | 0 |
  | libc, `VOUCH=llvm`, then a rerun | 47, 47 | 0 (vouch stored, then followed) | 0 |
  | libc, `NO_VOUCH=1` | 51 | 2, + 2 self-checks before the release | 0 |
  | `tools/llvm.sh`, default branch | 73 | 2 | 22 + 2 instr |
  | `tools/llvm.sh`, branch | 46 | 2 | 0 (profile lags) |
  | `lib.sh` | 49 | 2 | 0 |
  | `PROFILE_REV` | 71 | 2 | 22 |
  | `FORCE=boot` | 75 | 2 + 2 boot | 22 + 2 instr |
  | `FORCE=llvm`, `FORCE=selfcheck` | 3 each | 2 checks | 0 |
  | `FORCE=profile` | refused | | |

  A job's keys, recomputed from the plan's `RESOLVED`, equal the plan's. The release notes render
  with the builder, keys, vouches and checks. The self-check's seed comparison passes for a seed
  whose notes name these sources and stops otherwise. A read-only plan against the real registry
  (anonymous HEADs and the package list, 213 versions over 3 pages) plans 74 jobs on a branch.
- Not tested, CI only: the jobs themselves (the profile job, the overlay of the llvm output in
  the tool jobs, the crash check on real configure logs, the checks' rebuilds, the bootstrap
  with Debian's clang 19), uploads of vouches, and prune.
