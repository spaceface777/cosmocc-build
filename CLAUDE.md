# Working on cosmocc-build

A Cosmopolitan libc + LLVM toolchain whose tools ship as APE programs (Linux, macOS, Windows).
`README.md` is for users, `NOTES.md` explains every non-obvious decision, `CLANG-PORT.md` is the
experiment journal (attempts, measurements, dead ends). Read the relevant sections before
changing code; read the actual source and host state rather than trusting older summaries.

## How to work
- Work proactively and make real progress; ask only for decisions that are genuinely the
  user's. Ask first before anything outward-facing: pushes, uploads, new repositories,
  publishing. Never push without explicit permission.
- Prove, don't claim: tests that reproduce real use, verified checksums, flags read back from
  the build (CMakeCache, keys), uploads re-downloaded anonymously. Compiling is not proof.
  Report failures and regressions as plainly as successes.
- Keep raw output out of the conversation. Long jobs run in the background through the logging
  helpers below, with completion notices instead of polling; read only summaries, tails and the
  lines you need. Raw logs stay on disk, never only in the chat.

## Commits and patches
- Small, conceptual commits whose messages explain why. Unpublished history may be rewritten
  to stay clean (keep a backup branch); `CLANG-PORT.md` keeps the chronology instead.
- Upstream fixes are numbered patches in `patches/<source>/NNNN-<subject>.patch`: a `Subject:`
  line, a paragraph on the cause and why the fix is right, then a plain unified diff (no
  timestamps). Record the finding in `NOTES.md`. When parallel sessions add patches to the same
  series, agree on numbers first.
- Changing `lib.sh`, `sources.txt`, a patch or the libc changes job keys and rebuilds
  downstream jobs: know which before you change it.

## Build environment (arm64, on the Mac)
- Docker container `cosmo-build` (debian trixie-slim, the CI image's packages): this checkout at
  `/w/cosmocc-build`, outputs in the `cosmo-o` volume at `/o` (`/o/aarch64`, downloads `/o/dl`).
  The container can't create directories on the `/w` bind mount: create them from macOS.
- Helpers and logs live outside the repo in `../tmp/clang-port/`: `run.sh <job>` (log to
  `logs/<job>/attempt-N.log`, appended to `logs/current.log`, one summary line out),
  `batch.sh`, `verify.sh`, `devtc.sh <dir>` (a seed toolchain with this libc; `PGO_LLVM=` swaps
  `bin/llvm`), `pgotest.sh`, `bench.sh` + `bench/analyze.py`. Use them, and add new ones there.
- Scratch work goes in fixed directories under `../tmp/<topic>/` (macOS) or `/o/<topic>` (the
  volume). Never `rm -rf` a variable or mktemp path in an ad-hoc command; delete literal paths.
- Before measuring anything natively on the Mac: quit Docker Desktop entirely (its VM starves
  the 16 GB machine) and run on AC power. Interleave the variants in rotating order over several
  rounds, report medians with their spread, and check the outputs are identical.

## Disk space
- Disk is scarce on both the Mac (`/Volumes/Shared`) and Docker's VM disk (the `cosmo-o`
  volume, the container's `/tmp`). Check `df` before large work.
- Don't copy toolchains, releases or source trees per experiment: use one shared location
  (`/o/src`, `/o/dl`, one installed release per version) and point scripts at it. Make a copy
  only when the experiment must modify it.
- Every scratch directory you create gets a `README.scratch` first: date, session, purpose,
  what in it is a result worth keeping, and what can be regenerated (and how).
- When you're done with a scratch directory, ask the user, e.g. "I'm done with
  `../tmp/foo` (2.3 GB, last modified …): delete it, keeping `results.csv`?". Delete only
  after a yes. Keep scripts, logs and results that NOTES.md or CLANG-PORT.md cite.

## Boundaries
- CI runs on shared university runners: don't change runner or pod settings; keep jobs,
  transfers and stored bytes low.
- The original Quercus working trees (`/Volumes/Shared/Projects/quercus/`) are read-only. The
  training suite is its own repository (`../quercus-train-suite`, NOTES.md "LLVM's PGO profile").

## macOS gotchas
- The installed seed release lacks what `seed_toolchain` overlays in the container (libc
  headers such as 0038, the `-E` wrappers); NOTES.md "macOS: what the native benchmark found".
