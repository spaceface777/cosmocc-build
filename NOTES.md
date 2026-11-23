# Development log

Running notes on problems hit and how they were fixed. These get condensed into the
README once the build is stable.

## Sources / patches
- Each source's patches are a numbered series in `patches/<name>/`, applied in name order.
  Upstream work comes first, then one patch per change of ours. Other files in these
  directories are sidecars that a job uses by name; the cache key includes them.
  The drive-letter patch is one file: the binutils entry (0002) is a symbolic link to GCC's
  0004.
- `patches/gcc/0001`: ahgamut/gcc `portcosmo-14.1` (8 commits on top of
  `releases/gcc-14.1.0`) cherry-picked onto `releases/gcc-16.2.0`, minus its README, as one
  patch. Keep it a plain copy of that branch; put our own GCC changes in later patches.
  Conflicts were trivial:
  - include lists in c-common.cc, c-opts.cc, constexpr.cc and decl.cc: kept both sides.
  - `C_COMMON_OBJS` in gcc/Makefile.in: kept the new `c-type-mismatch.o` plus `$(PORTCOSMO_OBJS)`.
  - cp/module.cc: dropped `INCLUDE_STRING` (the intent of the "remove INCLUDE_STRING" commit).
  - cp/decl.cc `finish_function`: GCC 16 moved `maybe_save_constexpr_fundef` after the
    PRE_GENERICIZE plugin callback. The `portcosmo_pre_genericize` hook stays next to
    that callback, so it now runs before the constexpr save, like plugins do.
  - To regenerate: clone ahgamut/gcc, fetch tag `releases/gcc-16.2.0`, then
    `git cherry-pick releases/gcc-14.1.0..portcosmo-14.1`, and
    `git diff releases/gcc-16.2.0 -- . ':!README.md'`.
- `patches/binutils/0001`: of superconfigure's 51-line `minimal.diff`, only one
  config.sub line (accept `linux-cosmo`) is still needed for 2.47. The opcodes sigsetjmp
  and peicode.h hunks were dropped; re-add them only if the build or tests show they are needed.

## Build host
- Per-arch cosmo outputs (`$ARCH-unknown-cosmo-cc`) are plain Linux ELF, and macOS can't
  exec them. GCC's configure and driver run them constantly, so the arm64 column builds
  in a `debian:trixie-slim` arm64 container (Docker Desktop on the Mac), which matches
  the CI runners. Host deps: ca-certificates curl xz-utils bzip2 unzip patch m4 make git.
- Fat APE files from cosmocc 4.0.2 run in the container without binfmt_misc (shell fallback).
- cosmopolitan's Makefile pins its own `.cosmocc/3.9.2`. Overriding `COSMOCC=`,
  `TOOLCHAIN=` on the make command line works without patches.
- MiniPC (amd64 column): user isn't in the docker group, so builds run natively on Ubuntu 26.04.
  m4 is missing there and GMP needs it, so m4 1.4.21 was built into ~/cosmo-work/host
  (1.4.20 doesn't compile against glibc 2.43's C23 headers).

## Stage1 GCC
- Passing `--enable-lto` to GCC's top-level configure leaks into MPFR's configure, which then
  tries to *build itself* with -flto and fails. LTO is on by default, so the flag is omitted.
- Stage1 GCC 16.2.0 builds cleanly with cosmocc 4.0.2 (GCC 14.1) on the first try, portcosmo
  patch included. Binutils 2.47 builds without superconfigure's sigsetjmp/peicode hunks.

## Cosmopolitan libc with GCC 16
- cosmo vendors GCC's intrinsics headers (third_party/{aarch64,intel}), which are tied to the
  compiler version. GCC 16 removed builtins like `__builtin_aarch64_vget_hi_halfv8bf`. Fix:
  regenerate them from GCC 16's gcc/config/{aarch64,i386} sources like cosmo's own upgrade.sh
  does (rewrite includes, add an arch guard), plus `#pragma GCC system_header` instead of the
  script's per-file warning fixups. Gotcha: only rewrite `.h` names on `#include` lines, never in
  `#pragma GCC aarch64 "arm_neon.h"`, which registers the NEON builtins. cosmo's hand-edited
  mm_malloc is kept.
- libc++ 19 uses GCC's type-transform builtins (`__decay`, `__add_pointer`, `__remove_extent`, ...)
  in alias templates whenever `__has_builtin()` says so. GCC 16 provides them but can't mangle them
  in function signatures ("use of built-in trait in function signature; use library traits
  instead"). The libc++ type traits patch adds `&& !defined(_LIBCPP_COMPILER_GCC)` to those guards.
  GCC then uses the portable versions, as it does for remove_cvref.
  Not remove_reference.h: it has no fallback (#error), and it didn't break.
- GCC has no `exclude_from_explicit_instantiation` attribute, so libc++'s `__config` falls back to
  `always_inline` for it. `_LIBCPP_HIDE_FROM_ABI` uses that macro, so under GCC nearly all of
  libc++ is force-inlined at every call site, even at -O0 and -Os. The libc++ inlining patch
  defines the macro to nothing instead. Measured in the quercus simulator (N100, LTO, no PGO):
  clean build 211 -> 158 s, core LTO link 100 -> 57 s, router world 4.90 -> 4.16 MB, about 2 %
  more instructions at -O3. ninja (-Os -mtiny, LTO): compiles 22 % faster, 6.6 % smaller, same
  test results. No `_LIBCPP_DISABLE_EXTERN_TEMPLATE` and no new libc++ exports are needed.
  That was measured with patched headers against the unpatched libcosmo.a; a libc built from the
  patched source, and cmake, ccache and clang-format, haven't been built with it yet.
- New GCC 16 warnings (e.g. -Wdangling-pointer false positives in libc++ streambuf) trip cosmo's
  -Werror. cosmo's unused user hook `CCFLAGS=-Wno-error` lands after -Werror.
- The 4.0.2 release had `$ARCH-unknown-cosmo-{ar,nm,strip,...}` symlinks that aren't in
  tool/cosmocc/bin, so the libc step recreates them.

## LTO
- Tool builds explicitly use `-flto=auto -fno-fat-lto-objects`. Their intermediate objects and
  private dependencies feed LTO links into executables. Fat objects add native code that these
  links do not use. LTO itself remains enabled, including GCC's expensive serialized links.
  The seed builds GCC with `-Os` without LTO. Removing fat objects alone does not promise
  seed-like build times.
- No current release artifact requires fat LTO. Cosmopolitan's libc does not support LTO
  (see the failures below). Its makefiles also build the CRT and APE objects separately from
  the shared tool flags. libc++ is the only theoretical runtime candidate for fat LTO,
  and its build also uses Cosmopolitan's makefiles. `libgcov.a` needs no LTO IR to work
  with LTO applications. Empty compatibility archives contain no code.
- Packaging removes `lib/bfd-plugins/libdep.a` and both targets' installed
  `libexec/gcc/<target>/<version>/liblto_plugin.a`. These static plugin archives have no
  runtime role in this toolchain. Binutils contains the GCC LTO plugin, and its placeholder
  files remain in the release.
- Without a linker plugin, collect2 does run lto-wrapper on fat objects named on the command line,
  but lto1 gets no symbol resolution, so nothing is internalized (e.g. a small helper isn't inlined
  away). The plugin is needed even for plain objects, not just for archives.
- liblto_plugin builds only as a static .a on cosmo, and lto-plugin/Makefile then refuses to copy
  it into gcc/ ("is static, not copying"), so gcc/configure sets HAVE_LTO_PLUGIN=0. Fix: create
  the `gcc/liblto_plugin.la` marker that configure tests for, and placeholder liblto_plugin.so
  files for the driver (libexec) and bfd (lib/bfd-plugins).
- patches/binutils/builtin-lto-plugin.c #includes gcc/lto-plugin/lto-plugin.c and overrides libc's dlopen stubs.
  It must not be named lto-plugin.c: its quoted #include would then find the file itself.
  It's linked into all binutils via make-time LDFLAGS, after `make configure-host`, so configure
  tests never see it. Its libiberty refs are satisfied by binutils' own libiberty.
- With the plugin in place, lto1 failed with "invalid line in the resolution file". Cause: a
  cosmocc 4.0.2 libc bug. After an fread(), `fscanf("%u %lx %26s %*[^\n]\n")` parses all
  fields but returns -1. cosmo master is fine (verified with a 10-line repro built against each).
  So stage1 must not link 4.0.2's libc. The seed now first builds cosmo master's libc (tiny mode
  only) with 4.0.2's GCC 14, which is the compiler master expects. That forms "tc0" = 4.0.2
  compilers + new libc, and stage1 is built with it. Then all 6 libc modes are rebuilt with
  stage1 GCC 16. This costs about 3 extra minutes, versus a whole extra GCC build.
- GCC ICE "in add_symbol_to_partition_1, at lto/lto-partition.cc:248" in a partitioned
  relocatable link (`-r -flinker-output=nolto-rel` with `-flto-partition=balanced|max|cache`),
  found in the quercus simulator's core prelink. Not cosmo's: Ubuntu's GCC 15.2 does it too.
  Reproducer (compile with `-O3 -flto`, link with `-r -flto -flinker-output=nolto-rel
  -flto-partition=max`):

      struct Box { long a; };
      template<int N> __attribute__((noinline)) long scan(const Box& b, long x) { return b.a ^ x; }
      template<int N> __attribute__((noinline)) long run(long x) { Box b={x}; return scan<N>(b,x); }
      extern "C" long f(long x) { return run<0>(x); }
      extern "C" long g(long x) { return run<0>(x+1); }

  Cause: only in such a link do prevailing COMDATs keep their comdat groups up to partitioning
  (a final link dissolves them; the later link may still pick another copy here). They are
  SYMBOL_DUPLICATE: every partition that uses one gets a copy of it and of its group. But a
  group can also hold local symbols, which were SYMBOL_PARTITION (one partition only), so the
  second partition that wanted the group hit the assert. Local symbols get into groups two ways:
  the ipa-comdats pass moves a local symbol into the group of its only user (`.isra`,
  `.constprop`, `.part` clones, the `._assume` functions of `[[assume]]`), and clones of
  functions that call comdat-local symbols join their origin's group (decloned constructors at
  -Os). So `-fno-ipa-sra -fno-partial-inlining` isn't enough, and neither is
  `-fdisable-ipa-comdats` (it fixes the first way only, and prints a note per lto1).
  Fix (patches/gcc/0002, symtab_node::get_partitioning_class): a local symbol in a comdat group
  is SYMBOL_DUPLICATE if a public symbol of its group is, so it's copied along with its group,
  like on the non-LTO path, where every object carries its own copy.
  Tested on the MiniPC (x86_64): the reproducers above pass with max and balanced at -O3 and
  -Os, and their `-flto-partition=none` output is unchanged. The simulator's core prelink with
  `balanced` takes 47 s instead of ~100 s, has the same comdat groups, undefined symbols and
  exported symbols as the serial one, and its 464 tests pass.
  Unrelated to the fix, and still the user's job: a partitioned `-r` output exports the statics
  that GCC promoted across partitions as hidden GLOBAL symbols (`*.lto_priv.N`, 262 in the
  simulator's core). Two such objects can clash in a later link, so localize them first: hidden
  symbols with GLOBAL binding only, never the WEAK ones (those are COMDAT members). Worth
  sending upstream.
- x86_64 tools from LTO links crashed on macOS x86_64 (Intel and Rosetta), e.g. `as --version`
  and `cc1 -E`: SIGSEGV on `movq %fs:0x0, %rbx` at address 0, at the first thread-local access in
  main(). Only Linux and the BSDs let a program set %fs. Cosmo x86_64 code instead calls libc's
  `__get_tls_<reg>`/`__add_tls_<reg>` helpers, which pick the segment register for the host OS at
  run time, and this libc no longer rewrites %fs code when it starts (no `__morph_tls`). The
  calls came only from tlscc, which rewrites the compiler's assembly text, and an LTO link
  generates code in lto1, which hands its assembly straight to `as`. So every binutils program,
  cc1, cc1plus and lto1 kept 370-540 raw `%fs:0` reads; programs without thread-locals (the
  drivers, readelf, the small tools) had none and worked. Windows reaches the same code (its %fs
  base is 0 too).
  Fix (patches/gcc/0003, config/i386): for the cosmo target, 64-bit code with
  `-mno-tls-direct-seg-refs` and no red zone (exactly when cosmo's build and the cosmocc wrapper
  use tlscc) gets the helper calls from GCC itself, so every path is covered. The new
  `load_tp_cosmo` insn also declares the flags clobber, which tlscc's textual swap of a `mov`
  can't (the getters run a `test`); `*load_tp`/`*add_tp` emit the calls instead of splitting into
  %fs memory operands. Code with direct segment references (the Linux-only modes) is unchanged.
  tlscc still runs and finds nothing of GCC's to rewrite; it still handles inline assembly (only
  `__get_tls()` in libc/thread/tls.h, which libc compiles without LTO).
  Tested on the MiniPC with a patched x86_64-linux-cosmo cc1/lto1: a threaded TLS test gets only
  helper calls, both compiled normally and through an LTO link (even one without the TLS flags,
  since they are saved per function), and passes against helpers that clobber the flags; with
  the red zone or direct segment references it keeps %fs.

## Cosmopolitan libc with GCC 16 (cont.)
- "privileged code referenced unprivileged symbol memcpy/memset" (siginfo2cosmo.o, aarch64):
  NOT a cosmo/GCC 16 problem. seed() exported CFLAGS=-Os for stage1, and cosmo's make imported
  it from the environment, so privileged files built at -Os. At -Os GCC's aarch64 backend inlines
  copies only up to 64 bytes (siginfo is 128). Fix: unset CFLAGS & co. before cosmo's make (no patch).
- libc uses cosmo's standard build flags (no -O3/LTO overrides; tried, see below). Never pass
  flags via env CFLAGS: cosmo's make imports them after its per-file pins and overrides them.
- libc is NOT built with LTO bytecode. With a working plugin, GCC always loads it and LTO-links
  every IR-carrying archive member, even without -flto, so fat libc objects affect every user.
  Cosmo isn't LTO-safe: global register variables (libc/sysv/sysv.c: "global register variable
  follows a function definition") and function/variable symbol aliasing (pthread_cancel.c:
  "systemfive_cancellable redeclared as variable") both fail in lto1 merging. Fixing that would
  need per-file -fno-lto patches across cosmo's BUILD.mk files.

## Tool builds (arm64 first)
- General: tools get CFLAGS/CXXFLAGS/LDFLAGS="-Os -mtiny -flto=auto -fno-fat-lto-objects"
  (LDFLAGS also includes the private dependency library path). Cross-archive
  LTO verified (a helper in a static lib is inlined and an unused function dropped).
- libtool/gettext probe `$CC -print-prog-name=ld`, which the cosmocc wrapper can't answer, so
  `LD` is exported. With a GNU ld visible, though, libtool decides it can build shared libs. GCC
  forces `--enable-shared` on its lto-plugin dir, which then tries `cc -shared` (MiniPC hit this
  even without LD, via the host's /usr/bin/ld). Fix: GCC's own hook
  `--enable-linker-plugin-configure-flags=--disable-shared`.
- GCC stage2 with LTO: lto1 was OOM-killed (8 GB Docker VM) with the big links running in
  parallel. Fix: `--enable-link-serialization`.
- Debug info: cosmo's default libc mode is built with -g, so unstripped tool slices are ~4x their
  code size. apelink only copies loadable segments (upstream's fat make is 1.6 MB), so slices
  stay unstripped.
- CMake projects: cmake's find_path/find_library search host /usr/include and /usr/lib, never the
  compiler's -isystem. libarchive's iconv check failed that way, and on a CI image with -dev
  packages it would silently pick up glibc bits. cmake_() re-roots all finds to "$SEED;$D" with
  CMAKE_FIND_ROOT_PATH + mode ONLY.
- ccache: cosmo ships one include dir for both arches, so `cpuid.h` exists (x86-guarded) on
  aarch64 and ccache's HAVE_CPUID_H check passes. Fix: pre-seed -DHAVE_CPUID_H=0 on aarch64.
- CMake: bundled libuv has no cosmo port (also superconfigure issue #49). cosmo has no epoll,
  inotify or eventfd, so libuv's Linux backend is out. patches/cmake/0001 (~60 lines) uses
  libuv's generic POSIX poll backend for cosmo (CMakeLists + uv/unix.h), and adds cosmo to the
  existing platform guards for source-specific multicast, if_nametoindex and if_indextoname. The
  signal-name `switch` hunks from the issue's patch aren't needed (portcosmo handles them). The
  errno-enum hunk isn't either: since Nov 2025 cosmo master's errnos are constants (commit
  5ddb5c2ad). Smoke-tested: configure+build+ctest of a C project, `cmake -E tar`, `-E sha256sum`.
- CMake starts processes through libuv, which forks. On Windows, fork() is an emulation that
  copies the process, and under Wine its pipes never reach end-of-file. `patches/cmake/0003`
  uses libuv's `posix_spawn` path (written for macOS) on cosmo, with `POSIX_SPAWN_USEVFORK`:
  without that flag, cosmo's `posix_spawn` forks on Windows. `posix_spawn_file_actions_addchdir_np`
  and `POSIX_SPAWN_SETSID` exist in cosmo. Missing: `POSIX_SPAWN_CLOEXEC_DEFAULT` (the child
  inherits descriptors without FD_CLOEXEC, as with fork) and `addinherit_np` (a descriptor kept
  in place gets its FD_CLOEXEC cleared by a round trip through a spare number, as the fork path
  does). setuid/setgid requests return ENOSYS and use the fork path, as on macOS. It applies on
  every host. Tested: `execute_process` under Wine (hung before), and the Linux reproducer
  (configure, try_compile, build). Only `exec_program()` (kwsys `ProcessUNIX.c`) still forks;
  `execute_process`, try_compile, `cmake --build`, ctest and cpack use libuv.
- git 2.56: Makefile knobs only: NO_REGEX=NeedsStartEnd (cosmo regex lacks REG_STARTEND),
  HAVE_SYNC_FILE_RANGE=, FSMONITOR_DAEMON_BACKEND= FSMONITOR_OS_SETTINGS= (Linux fsmonitor needs
  inotify), NO_RUST=1 (Rust becomes mandatory in Git 3.0: future maintenance item),
  RUNTIME_PREFIX=YesPlease (relocatable). Deps zlib, OpenSSL 4.1 and curl 8.23 are built static
  per job.
- cosmo master regression: setvbuf(_IONBF) now drops the buffer (size=0), but getdelim() still
  calls read(fd, buf, f->size), so it reads 0 bytes and reports EOF. This broke git's protocol v2
  (transport-helper reads the helper with getline on an unbuffered stream; v0/v1 worked).
  10-line repro: getline after setvbuf(_IONBF) returns -1 on master, works on 4.0.2.
  The getdelim patch adds a byte-at-a-time path for unbuffered streams. Worth upstreaming.
- x86_64 libc build: "the call requires 'ifunc', which is not supported by this target"
  (libc/intrin/memmove.c target_clones). GCC needs --enable-gnu-indirect-function, which
  superconfigure passes (cosmocc 4.0.2's `gcc -v` shows it). Only affects x86_64 targets.
- Ops gotcha: `pkill -f "build.sh seed"` over ssh, or a /proc kill loop matching "build.sh", also
  matches the calling shell's own command line. Use a `[b]uild.sh` pattern.
- ccache (x86_64): its downloaded zstd adds huf_decompress_amd64.S, which assembles to an empty
  object under cosmo, and cosmocc's fixupobj rejects that ("missing elf symbol table").
  -DZSTD_HAS_NOEXECSTACK=OFF makes zstd skip the .S file and define ZSTD_DISABLE_ASM.
- cosmo's libc/integral/normalize.inc (force-included by cosmocc for compiles, but NOT with -E)
  #undefs __linux__/__linux, so code sees an unknown "unix". Don't test platform macros with -E.
- clang-format 22.1.8 only (user decision: drop libexec/clang). patches/llvm/0001 (~40 lines):
  bit.h endian.h for cosmo, Path.inc statvfs f_flag and "is local" (reusing the z/OS
  conservative branch), and one `error_code != errc` that's ambiguous with cosmo's libc++
  (made explicit with make_error_condition). Needs python3 on the host. Installed as
  clang-format-22, plus a clang-format symlink.

## CI
- Pipeline #1 (first CI run): both seeds ~20-25 min, gcc ~40 min, llvm ~30, cmake 20-30,
  git ~20, ninja/make 1-3 (TOOL matrix is ordered by this, longest first). The ~750 MB seed
  artifacts uploaded fine. ccache failed on both arches:
  - arm64: ccache's CMake enables dev mode (-Werror) whenever $CI is set, and libc++'s string
    trips -Werror=null-dereference. Fix: -DCCACHE_DEV_MODE=OFF.
  - amd64: zstd sets ZSTD_HAS_NOEXECSTACK as a normal variable, so a -D cache entry can't
    override it. Fix: build zstd 1.5.7 ourselves with ZSTD_NO_ASM=1 (ccache finds it in $D).
- Artifacts: executables are `strip --strip-debug`ped before upload (apelink uses only PT_LOAD
  segments, the symbol table and the .zip section; the APE loaders are left alone).
- Caching: per-job GitLab cache of the job's own output + .key (see README).
- Planned pipelines (replace the per-job caches): with every output cached, pipeline #45 took
  17 min. 48 build jobs each spent 30-140 s on a pod, apt-get and a 133 MB seed download, only
  to find its key unchanged. The packages were always rebuilt, and every pipeline uploaded
  1.4 GB of artifacts. Every key depends on the repository only, so `ci.sh plan` computes all
  of them up front (`KEY_ONLY`, lib.sh). It runs only the jobs whose output is missing from
  the generic package `build-cache`. GitLab refuses an empty child pipeline, so an up-to-date
  pipeline runs one placeholder job.
  - Two keys can be equal: both seeds, and gcc-aarch64/gcc-x86_64, have the same inputs. Each
    stored file name includes the output's path.
  - Packaging is byte-reproducible: releases 1500/1506, 1508/1509 and 1511/1514 have identical
    archives. So a release whose SHA256SUMS match the latest release's publishes nothing.
- Pipeline #2: logs are capped at 4 MB per job. The seed blew through it during its first libc
  build, both seeds then failed out of sight (cause unknown, the log was already cut). Fixes:
  `make -s` everywhere (warnings, errors and progress stay), cosmo's terse `V=0` mode (one line
  per build step, full output on failure), and the five non-default libc modes moved into their
  own `libc` jobs (~600 KB of log each; only `package` needs them, so they run beside the tools).
- `.exe`: cosmo itself runs MZ files without the suffix, and inside the toolchain everything is
  found by its plain name (the gcc driver's cc1/as/ld/collect2, git's libexec helpers). So the
  plain names stay real files. Releases up to 39 added `.exe` hard links; the installer now
  creates them (see "Distribution").
- CA certificates: OpenSSL's --openssldir is /zip/usr/share/ssl, i.e. a cosmo binary's own zip.
  cacert.o (zipobj of curl's dated cacert-*.pem) is linked into just the programs that use TLS:
  git's curl users (via CURL_LDFLAGS) and cmake/ctest/cpack. curl is built without a CA path
  (--with-ca-fallback = OpenSSL's default); cmake checks $SSL_CERT_FILE, then $SSL_CERT_DIR, then
  uses curl's default (see "CMake's CA bundle"). Verified: a cosmocc program linked with a zipobj object reads
  /zip/<name>, also with LTO, and apelink carries zip assets into the fat APE.
- bsdtar instead of 7-Zip as the "can unpack anything" tool: superconfigure's 7-Zip port is a
  710-line patch over ~30 files, its libarchive port 23 lines (and maybe not needed anymore).
- bash 5.3 (official bash53-001..020 patches not applied yet).
- Pipelines #3-#4: the debug-stripping step tried to strip the seed's own `strip` while it ran
  (text file busy), which is probably also what killed pipeline #2's seeds. Then superseded:
- -mtiny everywhere instead of stripping: all debug info came from linking cosmo's default-mode
  libraries (built with -g -ggdb); our own code never had -g. Tiny mode is -Os, no -g, DWARFLESS,
  -DTINY. Costs: cosmo's minimal crash handler instead of symbolized backtraces, no --strace or
  --ftrace in our tools, and a few slower string fast paths (x86 small memmove, word-wise strcmp,
  AVX variants). Thread stacks still get guard pages (tiny just skips a Linux-only vm-saving
  allocator). tc0 builds only the tiny libc, stage1 links -mtiny, and its *_FOR_BUILD flags are
  tiny too. tc0's 4.0.2 libraries are deleted, so nothing can link them with master's headers.
  The seed builds default + tiny modes, cosmo's own tools come from tiny mode, and the shipped
  default libraries keep -g like upstream. make: 2.5 MB unstripped -> 977 KB stripped -> 730 KB.
- Pod evictions (Kubernetes "EvictionByEvictionAPI") show up as runner system failures:
  default retry covers those.
- Stage1 must pass -mtiny as part of CC/CXX: GMP checks CC_FOR_BUILD without CFLAGS_FOR_BUILD,
  and with tc0's 4.0.2 default-mode libraries deleted, a plain link fails (by design).

## PGO
- cosmocc 4.0.2 had no working PGO: it ships gcov/gcov-tool/gcov-dump but no libgcov.a, so
  `-fprofile-generate` fails to link (`cannot find -lgcov`; verified with pipeline #10's build too).
  Cosmo's libc has weak no-op `__gcov_*` stubs (libc/intrin/gcov.S) "to unbreak build if GCOV flags
  are passed".
- GCC's LINK_COMMAND_SPEC adds `-lgcov` even with -nostdlib, but after %o, i.e. after the
  wrapper's -lcosmo: the stubs would satisfy every reference and libgcov would never be pulled in.
  The profile runtime patch makes cosmocc/cosmocross put -lgcov before -lcosmo when they see a
  profiling flag (libgcov's own libc references then resolve from the -lcosmo after it).
- libgcov.a: with --without-headers, gcc's configure sets inhibit_libc, which compiles libgcov to
  nothing. Each `gcc-<target>` job configures libgcc and builds `libgcov.a` with
  `INHIBIT_LIBC_CFLAGS=`. The host build uses the seed driver. The cross build uses the new
  compiler with the seed's headers, driver, tlscc, and fixupobj. Cosmopolitan supplies the
  rest of the compiler runtime.
- The seed builds `libgcov.a` too (`build_libgcov` in `lib.sh`, after `install_cosmo`, with the
  seed's own driver), so that the tool jobs can link `-fprofile-generate` builds: without it the
  Python job's instrumented link fails with "cannot find -lgcov". The packages still take each
  target's `libgcov.a` from its `gcc-<target>` job, whose output is copied over the seed's.
- Not buildable on the Mac: configure runs the seed's test programs, which are plain aarch64 ELF.
- Pipeline #12: x86_64 libgcov failed with "unknown type name 'bool'" (i386.h): the wrapper forces
  -std=gnu17, while GCC 16 builds libgcc as C23. Fix: CC="... -std=gnu23" (later flag wins).
- tlscc (which every x86_64 compile goes through) compiles to $TMPDIR/tlscc-<random>.s, so GCC
  named the .gcda files (and other auxiliary outputs: -save-temps, -gsplit-dwarf) after that
  temporary file, i.e. x86_64 PGO could never find its profiles. The auxiliary output patch makes
  tlscc pass `-dumpdir "" -dumpbase <output> -dumpbase-ext <its extension>` (unless -dumpdir or
  -dumpbase are given; not for clang), which gives exactly GCC's own names (obj/p.o ->
  $PWD/obj/p.gcda). Without the empty -dumpdir, an output without a directory (`-c hello.c`)
  still got the temporary .s file's directory: pipeline #14's smoke test caught that.
- Then verified both runtimes: the Mac ran the fat binary's aarch64 slice (.aarch64/hello.gcda),
  MiniPC its x86_64 slice (hello.gcda, with GCOV_PREFIX since the build path was the Mac's).
- Tested on the Mac with pipeline #10's toolchain + patched wrappers/tlscc + pipeline #12's
  aarch64 libgcov.a: aarch64 binary (run through ape-m1) wrote obj/.aarch64/p.gcda with counts,
  and `-fprofile-use -Werror=missing-profile -Werror=coverage-mismatch` read it. x86_64 is
  covered by package.sh's smoke test on the amd64 runner.

## readdir() on macOS + OpenZFS
- Found while testing PGO: `nm` and `ar rcs` hung (100% CPU) on macOS arm64 for any object, on
  the ZFS volume /Volumes/Shared; fine on Linux, and `nm --target=elf64-littleaarch64` worked.
  Sampling + the slice's symbols: bfd's plugin search (build_plugin_list, inlined into
  try_load_plugin) looping over lib/bfd-plugins. Cause: cosmo's readdir() on XNU uses the legacy
  getdirentries() (syscall 196), which on OpenZFS returns a buffer of zeroed records
  (d_reclen 0), so readdir() returns empty names forever. Same with cosmocc 4.0.2's libc; APFS is
  fine either way. Affects anything that lists a directory on such a file system (make's
  wildcards, cmake globs, git, ...), not just binutils.
- The XNU directory patch uses getdirentries64() (syscall 344, what Apple's libc
  uses; same four arguments) and its 64-bit `struct direntry` records. Tested on the Mac by
  linking the patched dirstream.c + sys_getdents.S into test programs (aarch64): correct
  entries on ZFS and APFS, and 602/602 entries for a 600-file directory (many buffer refills).
  Same for x86_64 under Rosetta (`arch -x86_64 bin/ape-x86_64.macho test.elf`), where the old
  libc loops too.
  Worth sending upstream.


## Exit statuses on Windows (jart/cosmopolitan#1521)
- Cosmo programs gave Windows their POSIX wait status as the exit code: exit(1) was 256,
  exit(42) was 10752. Native callers (cmd, PowerShell, CMake, Ninja) saw those numbers, and
  callers that read only the low byte (MSYS2, Git Bash) saw 0 for every failure. A signal death
  passed the raw signal number. The wait side returned the Windows code unchanged as the wait
  status, so it needed the shifted form, and a native child's `exit 1` read as "killed by SIGHUP".
- The Windows exit status patch changes both sides:
  - `__nt_exit_code(rc, sig)` in libc/nt/runtime.h is the only encoder. An exit gives
    `rc & 255`. A signal gives the NTSTATUS that Windows itself uses for the event, for SIGINT
    (0xC000013A), SIGILL, SIGTRAP, SIGBUS, SIGFPE and SIGSEGV (0xC0000005), and otherwise
    `0x2B000080 | sig`. The low byte of that tag is 128 + sig, which is what shells report, so a
    signal death is never 0 to a low-byte reader. It avoids the `0x23xxxxxx` codes of execve().
    Every place that ends a process with a status calls it: `_Exit()`, `__sig_terminate()`, the
    early crash handler in winmain, the three `RaiseSignal()` fallbacks, the CPU limit, fork's
    abort paths, `kill()`, and tool/build/killall.c.
  - `__proc_wstatus()` in libc/proc/wait4-nt.c is the only decoder. Its NTSTATUS table is
    unchanged. Codes 0-255 are exit statuses, the tag is a signal, and nonzero multiples of 256
    up to 0xff00 are the wait status of an older cosmo child. Any other code is an exit with its
    low byte, or 255 if that byte is 0, so a foreign failure is never a success. Stop statuses
    no longer go through the decoder. proc.c uses it for SIGCHLD's CLD_KILLED/CLD_EXITED.
  - execve() relays the child's Windows code unchanged, so it needed no change for this, and the
    `0x23000000 | handle` handoff and the 0xc9af3d51 stand-in for 259 are untouched. The
    kNtStillActive check in `_Exit()` is now dead code (as it was before: a shifted status is
    never 259). It stays, to keep the patch small.
  - exit(256) is now 0 on Windows too, like on other systems. Before, a cosmo parent saw 256.
- Second bug, found with the tests, in the same patch (one line in libc/proc/execve-nt.c): with a
  native parent, execve() exited with `0x23000000 | handle` instead of waiting for the new
  program. cmd got ERRORLEVEL=587202680 for every `execer child`, whatever the child returned,
  and did not wait for it. Cause: `sys_getppid_nt_win32()` falls back to the real parent's pid,
  so execve() treats any parent that it can open as a cosmo parent. cosmocc 4.0.2 used only the
  pid from `_COSMO_PPID` and lingered correctly (tested). The fix uses `pib->ppid_win32`, which
  only fork, vfork and a cosmo parent's `_COSMO_PPID` set. With a native parent, execve() now
  waits and relays the code. This affects `exec` in a script that a native program starts
  (cosmocc has several). Drop that hunk if it's unwanted: the rest doesn't depend on it.
- Mixed versions, which can't be solved:
  - Old child, new parent: exits decode correctly. An old child that dies of a signal passes the
    raw number, which now reads as a failed exit with that number (SIGSEGV: "exited 11"), unless
    the new parent killed it with `kill(pid, SIGKILL)`.
  - New child, old parent: exit(n) reads as "killed by signal n" (127: "stopped", 255: neither),
    so an old make or bash still sees a failure, with the wrong description. Signal deaths read
    as the correct signal, with the core flag set for the tagged ones. exit(0) is always 0.
- Tested on the MiniPC under Wine 10 (x86_64, default mode libc built from the patched source
  with the release's GCC 16; "old" = programs linked with release 2026.11.14-24's libc). A cosmo
  parent decodes exit codes 0, 1, 2, 42, 127, 255 and signal deaths (SIGTERM, SIGKILL, SIGINT,
  SIGHUP, SIGQUIT, SIGUSR1, SIGPIPE, abort, segfault, SIGFPE, SIGILL, by raise() and by kill())
  correctly through posix_spawn, fork, vfork, system() and one or two execve() steps: 83 cases,
  3 runs. cmd shows ERRORLEVEL 1, 42, 255 for those exits (256, 10752, 65280 before). Native
  children: `cmd /c exit N` gives exited N for 0-255 (before: signaled N), 65536 gives exited 255,
  0xC0000005 gives SIGSEGV.
- Not tested: real Windows, arm64 Windows (cosmo's Windows code is x86_64 only), a real Ctrl-C
  (only raise and kill of SIGINT), the tiny and aarch64 library modes (not even compiled),
  cosmopolitan's own tests, and make and bash themselves (built with the patched libc, not run).
- Wine 10 needs `-Wl,--defsym=ape_stack_vaddr=0x500000000000` on every test program. Cosmo puts
  the stack at 0x700000000000 and maps memory right below it, where Wine loads its DLLs, and
  mmap() then retries forever. Released tools can't run under Wine for this reason.
- Seen on the way, not fixed: wait() never returns for a native child that exits with 259.
  `kill()` with any signal but SIGKILL does nothing to a native child and returns 0 (the parent
  made a signal file for it). A native child that exits with a `0x23xxxxxx` code is taken for
  an execve() handoff. SIGCHLD handlers always get si_code SI_KERNEL. `vfork` + `execve` hangs
  in the parent about once in 60 runs under Wine, with the old libc too.
  test/libc/proc/fork_test.c expected `42 << 8` from GetExitCodeProcess: the patch changes it.

## POSIX userland

- Compiler scripts use commands such as `mv` and `rm` during a link. On Windows,
  Cosmopolitan cannot use Git's MSYS tools as replacements for those commands.
  The release places its commands in `posix/bin`. The drivers add this directory to their own
  `PATH` so applications that add `bin` to `PATH` still use their system utilities.
  The seed applies the driver patches. The drivers add the directory only if it exists.
  The xz job patches a private source copy so bsdtar keeps the same upstream xz sources.
- Both drivers run under POSIX `sh`. On Windows, the scripts change a drive-letter prefix
  such as `D:/` into `/D/` before they construct `PATH` and GCC's paths.
  The use of `less` for terminal help requires a discoverable `less`. The scripts use
  `cat` if the pager is absent.
- Coreutils builds one executable and generates the list of applet links. Packaging merges the
  executable's two slices before it creates the hard links. The dispatcher accepts the
  `.exe` suffix and Windows path separators. Gzip and xz also accept Windows path separators
  when they select a mode from the command name. Gzip enables its built-in name dispatch
  so `gunzip` and `zcat` can be executable links.
- The coreutils job permits configure to run as root in the Debian CI image. The coreutils
  job uses `make install-exec` to generate gnulib's headers and install the applets.
  The job omits `hostid` because Cosmopolitan has no `gethostid`.
  The `stty` control table uses an `int` for the default character.
  This preserves deferred constants such as `_POSIX_VDISABLE` until `fixupobj` resolves them.
  In findutils, Cosmopolitan's empty `__STDC_LIMIT_MACROS` makes an unused expression fail.
  GNU patch computes its invalid file descriptor at run time because `AT_FDCWD` varies by OS.
- These jobs use static builds. Grep uses GNU regular expressions. Gawk disables MPFR and
  dynamic extensions. Its configure script must skip the extension Makefile in this mode.
  Xz disables OS-specific sandbox setup. Findutils ships `find`, `locate`, and `xargs`.
  `locate` reads a database supplied by the caller.
- The `file` job uses its own build of `file -C` to compile the matching magic database.
  The final link embeds `magic.mgc` at `/zip/usr/share/misc/magic.mgc`.
  Libmagic uses that database by default and still accepts an explicit `MAGIC` or `-m` path.
- Fat packaging runs the smoke test on x86_64. The release job extracts the same archive and
  runs the userland test on arm64. Both runs link executables with the host commands removed
  from `PATH`.
- Wine 10 ran dash and the coreutils dispatch checks with the alternate stack address.
  With the release 27 libc, an external command in a dash command substitution timed out.
  A standalone `fork` + `exec` pipe test reproduced the timeout after it received the output.
  Native Windows still needs a full compiler smoke test.

## Native packages and CI

- `libc` comes first in the tool matrix and builds four library variants in one job per
  architecture. It is the only cross-architecture input of the native packages, so a runner
  starts it at once instead of queueing it behind longer jobs. Each native package needs its
  host's tools, the other target's `libc` job, and both seeds. Fat packaging needs both builds
  (`inputs` in ci.sh, which also lists them in the package keys).
- Native packages keep both compiler targets. Each tool executable runs on the package's
  host architecture. Packaging imports the other target's libraries, startup files, APE
  loader for fat links. It takes both compiler executables and both profiling libraries from
  the host's GCC jobs. The native package tests PGO through the fat driver.
- Native packaging runs `apelink` on executable ELF slices and keeps existing APEs. On
  arm64 it also embeds `ape-m1.c`. The default support vector gives the pinned APE loader
  a header it can read. With `linux+mac+bsd` alone, `apelink` writes an unquoted `jartsr=`
  header.

## Cosmopolitan patch series

- Git history and this log define the order in `patches/cosmopolitan/`. Each numbered patch
  describes one change. The tlscc dump-directory fix is part of its auxiliary output patch.
  The prebuilt dlopen helper follow-up is part of the Linux dlopen patch.
- The first ten patches reproduce the previous patch on the pinned upstream tree. The final
  patch moves the POSIX path setup into the seed.
- The cache key includes the ordered series. This migration changes the seed key and requires
  one rebuild of its dependent jobs.
- The APE bootstrap uses absolute system tool paths. On a fresh Mac, bundled commands
  on `PATH` can otherwise try to extract the same loader recursively. This applies to
  both `apelink` output and the shell stub in `ape.S`.

## Time zone data

- Cosmopolitan's 352 zone files (`usr/share/zoneinfo`, listed in `third_party/tz/BUILD.mk` and
  embedded as `/zip/usr/share/zoneinfo`) were last updated in March 2022 ("Update tzdata"), and
  its `TZDIR` is `/zip/usr/share/zoneinfo`: programs never read the host's data, not on Linux
  either. Rules that changed since then (Mexico, Egypt, ...) gave wrong local times now, not only
  history. CPython's `test_datetime` caught Asia/Tehran's 1978 transition.
- `libc_src` (`lib.sh`) runs `tz_zoneinfo`: tzcode's Makefile builds `zic` of the pinned release
  with the bootstrap compiler (`-DHAVE_MEMPCPY=1`: cosmo has it; tzcode would define its own), and
  `zic -b slim` compiles the pinned tzdata. Its whole output replaces cosmo's `usr/share/zoneinfo`:
  every zone and every link name (links as copies; zip entries can't link). TZif is binary, so
  this can't be a patch. iana's tarballs have no top-level directory; `src()` unpacks them
  without `--strip-components`. The signatures weren't checked (no key here); the hashes are
  pinned.
- A zic of the same release as the data, rather than the host's (Debian's comes from glibc
  2.41), so that new data never meets an older zic, and no host compiler is needed.
- Cosmo embedded only the zones that `third_party/tz/localtime.c` yoinks: 99 by default (about
  one per country; Asia/Tehran, but not Europe/Amsterdam), the rest only with
  `EMBED_EVERY_TIME_ZONE`, which can't link (it yoinks `America/Yakuatt`). Its 352 files also had
  no link names (Amsterdam, Oslo, Stockholm, Luxembourg, ... are links since tzdata 2022b). A
  missing zone falls back to UTC without an error.
- 0023 (two lines) lets the build list the zones: `third_party/tz/BUILD.mk` `-include`s
  `zoneinfo.mk`, which replaces `LIBC_TIME_ZONEINFOS`, and `localtime.c` includes
  `zoneinfo.inc` (`__has_include`), which yoinks every entry. `tz_zoneinfo` writes both from
  zic's output, so a new tzdata needs no edits. Without them 0023 changes nothing.
- 2026f: 619 entries (598 zones and links, 21 directories), 347 KB. A program that uses
  `localtime()` grows by about 415 KB (a test program: 1.58 MB with cosmo's 99 zones, 1.99 MB).
  The entries are stored, not deflated.
- Python's `zoneinfo` module reads the same files: `--with-tzpath=/zip/usr/share/zoneinfo` (it
  was `/zip/share/zoneinfo`, which didn't exist).
- Tested (aarch64, in the container): Asia/Tehran equals Debian's 2026f transitions;
  `test_datetime` passes in the Python job's PGO run; on 2026-07-01 12:00 UTC, `localtime()`
  gives CEST for Europe/Amsterdam, Brussels, Oslo, Luxembourg and Stockholm, EDT for
  America/Indiana/Indianapolis, PDT for US/Pacific, +03:30 for Tehran (no DST since 2022), and
  the packaged Python gives UTC-6 for Mexico City (no DST since 2022) and EEST for Cairo (DST
  again since 2023). Not tested: x86_64, Windows.

## unlink under /zip

- `unlinkat()` raised EROFS for every /zip path. Linux's `do_unlinkat()` looks up the parent
  directory, then checks for a read-only mount, then looks up the name: a missing or
  non-directory parent raises ENOENT or ENOTDIR, and any name in an existing directory raises
  EROFS, whether it exists or not. 0022 does the same with the parent's zipos entry
  (`_weaken`ed, as in `fstatat()`). Paths relative to a zip dirfd keep EROFS: `fstatat()` can't
  resolve them yet. `unlink()` and `rmdir()` go through `unlinkat()`.
- `tests/zipos/unlink_test.c`: 12 cases, the same results as Linux on a read-only tmpfs
  (checked in a privileged container). Before 0022, the 7 parent cases fail with EROFS.
  Tested on aarch64 in the container: with `unlinkat.o` built by cosmo's make, then with the
  rebuilt seed's libc (12 of 12); `test_pickle` passes in the Python job. Not tested: Windows,
  x86_64.

## File mappings at page-aligned offsets on Windows
- Cosmo's mmap() rejected a file offset that is not a multiple of the allocation granularity
  (64 KiB on Windows), but getpagesize() and sysconf(_SC_PAGESIZE) report 4 KiB. POSIX programs
  align offsets to the reported page size. `lto1` ("Cannot map libcore.a") and bfd (abort in
  `elf_mmap_section_contents` during `ld -r`) both failed this way on a Windows host.
- The mmap patch accepts such an offset for MAP_PRIVATE on Windows. It allocates plain memory
  and copies the file content through a temporary view. POSIX leaves unspecified whether a
  private mapping sees later changes to the file. Fork already leaves a child's private file
  mappings in this state, so munmap(), mprotect() and fork() need no change.
- MAP_SHARED at such an offset still gives EINVAL. An offset that is not page-aligned gives
  EINVAL on every system.
- Known limits: the full range is read and committed at once. The temporary view gets an
  address from Windows, so a concurrent MAP_FIXED mapping in another thread can fail with
  ENOMEM. msync() on the mapping probably fails, as it does for private file mappings in a
  forked child.
- Not compiled and not tested. The patch adds `fileOffset_pageAligned` to cosmo's
  `mmap_test.c`. Run that test and the fork tests on real Windows before a release uses it.
- binutils is also configured with `--without-mmap`, so `ld`, `ar`, `strip` and the other bfd
  tools read sections instead and do not depend on the mmap patch. This option only removes
  bfd's `USE_MMAP` path; every use has a read fallback. It applies on every host. The cost on
  LTO link time is not measured.
- GCC keeps file mapping, so `lto1` depends on the mmap patch.
  `gcc_cv_func_mmap_file=no` is not an alternative: it also changes precompiled headers
  to a fallback that fails with "PCH allocation failure" on every host. GCC's C++ module writer
  maps MAP_SHARED at page-size offsets, which this patch cannot fix. Not verified on Windows.

## Drive-letter paths from native Windows tools
- Native tools such as CMake and Ninja pass `D:/...` paths. Cosmo's file functions open them,
  and at startup the libc rewrites an argument that starts with `D:\` into `/D/...`. It leaves
  `D:/` alone, because an ordinary argument such as the sed script `s:/a/:b:` has that shape.
- Superseded: this section first kept native paths as they are, because native Ninja would
  not match GCC's `/D/...` depfile entries to its `D:/` files. The bundle now replaces native
  CMake and Ninja (handoff decisions 1 and 2), and the bundled CMake writes one spelling, the
  libc's (see "One spelling of drive-letter paths in CMake"). GCC's tolerance below stays.
- GCC and binutils treated `D:/x` as relative, because `include/filenames.h` uses the Unix
  rules on a cosmo host. cpplib then opened `./D:/x` for `-include`, `-imacros` and
  `#include "D:/x"`. The `filenames.h` patch makes `IS_ABSOLUTE_PATH` accept a drive letter
  followed by a slash, on Windows only. `__hostos & 4` is the libc's `IsWindows()`; the
  compiler does not define `_COSMO_SOURCE`, so `libc/dce.h` is not usable there.
  On other systems `D:/x` stays relative, as it is for the kernel.
- `IS_DIR_SEPARATOR`, `HAVE_DOS_BASED_FILE_SYSTEM` and file name comparison stay Unix.
  A drive-relative path (`D:x`) stays relative; the libc rejects it.
- The same hunk applies to both trees. `patches/binutils/` holds a symbolic link to the file
  in `patches/gcc/`, so the two copies cannot differ.
- A driver started as `D:/.../gcc.exe` did not find `ld`. This is a different fault. The driver
  put `D:/a:D:/b:D:/c` in `COMPILER_PATH`. The libc rewrites only the first entry of such a
  variable, and `collect2` splits the others at each colon. The `argv[0]` patch rewrites a
  program name that starts with `D:/`, as the libc already did for `D:\`. A program name is
  always a path. `-B D:/x` still gives a list that `collect2` cannot split.
- Known: a path that the libc rewrote (`D:\...` arguments, and GCC's own headers through
  `argv[0]`) appears as `/D/...` in depfiles.
- Tested under Wine 10 on the MiniPC: the three include forms find their files and the depfile
  keeps `Z:/`; a program started as `Z:/.../x.exe` sees `/Z/.../x.exe`; the same `cc1` on Linux
  keeps `D:/x.h` relative. Only `files.o` and `macro.o` of cpplib were built with the header.
  Not tested: a full GCC and binutils build with it, the driver's `ld` lookup with the new libc,
  real Windows.

## One spelling of drive-letter paths in CMake
- The released `cmake` on Windows treated `D:/x` as relative: `-S D:/t0/src` became
  `/D/t0/D:/t0/src`, because `cmPathResolver` (`ToNormalizedPathOnDisk`) and the
  "prefix it if `FileIsFullPath` says relative" pattern use the Unix rules. Ninja compares paths
  as text, so even a CMake that kept `D:/x` would give one file two names next to the current
  directory's `/D/...`.
- The CMake patch converts at the points where CMake knows that a value is a path, and keeps the
  Unix rules after that. `SystemTools::ConvertToCosmoPath` (KWSys) does the conversion. It does
  nothing unless `__hostos & 4`, so the same executable keeps `D:/x` relative on other systems.
  Callers: `ConvertToUnixSlashes`, `CollapseFullPath` (path and base), `cmPathResolver`
  (`ToNormalizedPathOnDisk`, real paths), `cmCMakePath` (`cmake_path`, `find_*` results),
  `PATH`/`FILEPATH` entries read from an older `CMakeCache.txt`, and `file(TO_NATIVE_PATH)`.
  `FileIsFullPath` accepts `D:/x`, `D:\x`, `D:x` and `\x` on Windows, like GCC's
  `IS_ABSOLUTE_PATH`, so that no caller prefixes them with a directory before they reach one of
  the conversions.
- The one spelling is the libc's `getcwd()` (`__mkunixpath`), not always `/D/...`: the system
  drive (`$COSMOSDRIVE`, else `$SYSTEMDRIVE`, else `C:`) is `/`, so `C:\x` is `/x`, except
  before a one-letter name (`C:\d\x` is `/C/d/x`, because `/d/x` is drive D). The libc's own
  startup conversion of arguments and environment values writes `/C/x`. The patch therefore
  also rewrites `/c/x` to `/x` and `/d/x` to `/D/x`; on Windows a one-letter first component is
  always a drive for the libc. Drive letters become upper case, as `GetCurrentDirectory`
  normally reports them. `//?/D:/x` and `//./D:/x` lose their prefix.
- `D:x` is relative to the working directory of drive D, as on Windows: the current directory
  if it is on D, else the `=D:` variable that cmd.exe passes on, else `D:\`. `A::B` is a target
  name and stays. The libc itself rejects `D:x` (ENOTSUP).
- UNC paths: the libc opens `//server/share/x` (and `\\server\share\x`) as network paths, and
  `getcwd()` reports them so. CMake's path resolver collapsed `//` to `/`, which the libc reads
  as the system drive, so the patch gives the resolver its Windows network root on Windows.
  `cmake_path(... NORMALIZE)` (libc++ `std::filesystem`) still collapses `//`.
- Lists: `file(TO_CMAKE_PATH)` split at `:` only, so `D:/a` gave `D;/a`. On Windows it now
  splits at `;` and at a `:` that is not the colon of `D:/` or `D:\`, so both `/D/a:/D/b` and
  `D:\a;D:\b` work. Environment values need no CMake change: at startup the libc converts each
  variable whose value starts with `D:\` or `D:/` (also each `;D:/` entry), and turns `;` into
  `:`. It converts only the first entry of a `:` list (`D:/a:D:/b`), and values that do not
  start with a drive, such as preset `environment` entries that CMake sets itself.
- Not converted: an untyped `-D X=D:/x` that the project never declares as a path, and string
  literals in scripts. CMake does not know that they are paths. `set(X ... CACHE PATH)`,
  `find_*` and `DEPENDS` convert such a value when they first use it as a path.
- `patches/cmake/test-drive-paths.sh` is the reproducer. Under Wine 10 on the MiniPC (x86_64
  slice of the patched CMake, release 39 tools): its script part passes on a drive (D:, mapped
  to a directory) and on the system drive (C:): typed and untyped `-D` values, `-P D:/x`,
  `file(TO_CMAKE_PATH)` with both list forms, `file(TO_NATIVE_PATH)`, `cmake_path`,
  `get_filename_component`, `file(REAL_PATH)`, `IS_ABSOLUTE`, `D:a` and `D:`, the system drive
  spellings, `//?/D:/x`, and a UNC share (`dosdevices/unc/srv/share`). The released CMake fails
  at once (`Not a file: /D/t2/D:/t2/paths.cmake`). On Linux, the patched and released CMake give
  the same results: `-S D:/src` is `./D:/src`, and a second Ninja run does no work.
- Not tested: the configure and build part of the reproducer (source as `D:/x`, `D:\x`, the
  current directory, `D:x`, spaces and UNC, then only `/D/...` in `build.ninja`,
  `compile_commands.json`, `CMakeCache.txt` and `.ninja_deps`, and a second Ninja run). Under
  Wine 10, after `fork()` and `execve()`, the parent never reads end-of-file from the child's
  pipe (a 30-line probe reads `Windows\n`, then waits forever; without a pipe, SIGCHLD and
  `waitpid()` work). The released CMake therefore stops at `ninja --version`, and dash's `$(...)`
  waits the same way. With the libuv patch below, configure gets to `try_compile`, whose Ninja
  starts dash, which starts the compiler with `fork()`: that build never ends. Real Windows was
  not available; CI runs the reproducer there.
- The reproducer also builds a custom command `cmake -DV=x:y -P ...`. It is a known failure on
  Windows while the libc rewrites `/D/...` commands (below): it is reported, not counted.
- Seen on the way, outside CMake:
  - The libc's `mkntcmdline()` rewrites any argument that starts with `/D/` as a path list
    (`:` to `;`, `/` to `\`), if it is shorter than 1024 bytes. Ninja and make start
    `/bin/sh -c "<command>"`, so a command that starts with an absolute `/D/...` program, as
    CMake writes compiler commands, loses its colons: under Wine, cosmo Ninja ran
    `/D/t/printf "%s|" x:y` as `x` and `y`. The child is a cosmo program and would read `/D/...`
    as it is.
  - On Windows, `/bin/sh` is `C:\bin\sh`, so cosmo Ninja and make start no command without
    item 2's interpreter lookup (the Wine tests used a copy of dash there).
  - Cosmo Ninja's `CanonicalizePath` drops the second slash of `//server/share` outside `_WIN32`.
  - Coreutils' `mkdir -p D:/x` fails with "Not supported": it creates `D:` first, a drive-relative
    path for the libc.

## mmap beneath memory the libc does not track (Windows)
- On Windows, mmap() picks the address below its highest mapping, first the stack at
  0x700000000000. When other memory was there, it removed its reservation and picked the same
  address again, without end. Wine 10 loads its DLLs there, so no released tool ran under Wine.
- The retry patch asks Windows (`VirtualQuery`) where the occupied allocation starts, and
  retries in the free space below it. It keeps no state and adds nothing to the mapping tree,
  so fork(), munmap() and mprotect() need no change. Each later mmap() can fail once and
  search again. MAP_FIXED and MAP_FIXED_NOREPLACE behave as before.
- Tested under Wine 10: a program with the default stack address did malloc() of 1 MiB and
  64 MiB and a fork(). If this holds, the `ape_stack_vaddr` override is not necessary.
  Not tested: cosmo's mmap and fork tests, real Windows.

## Programs in /bin and #! interpreters on Windows
- Windows has no `/bin`. The libc maps `/bin/sh` to `C:\bin\sh` on the `$COSMOSDRIVE` drive,
  which does not exist. So `#!/bin/sh` and `#!/usr/bin/env` scripts failed with ENOENT, and a
  program that starts `/bin/sh` by its path (ninja, make, CMake, git) failed with ENOTDIR.
  This broke the compiler drivers, git's script commands and generated wrappers.
  The libc had no special case for `/bin/sh` on Windows. `system()` and `popen()` do not use it:
  they run the libc's built-in `cocmd` shell in a forked child. `cocmd` starts other commands
  with `execvpe()`, so a command line that names `/bin/sh` failed the same way.
- Every start on Windows goes through `ntspawn2()` in `libc/calls/ntspawn.c`: `execve()`,
  `posix_spawn()` (with and without `POSIX_SPAWN_USEVFORK`), `posix_spawnp()`, `system()` and
  `popen()`. The `/bin` patch changes only that function. A program or `#!` interpreter
  directly in `/bin/` or `/usr/bin/` that is absent is looked up by its name on `$PATH`, with
  `commandv()`, as `execvp()` does. `/bin/x/y` is not directly in `/bin/`. Absent means that
  `GetFileAttributes()` fails with `ERROR_FILE_NOT_FOUND` or `ERROR_PATH_NOT_FOUND`. An existing
  file, a directory, and any other error keep the old path, so the old error stays. Paths
  outside the two directories are never looked up, and a missing one stays an error.
  A prefix rule, not a list of names: Zephyr has `#!/bin/bash` scripts, and the bundle ships bash.
- `$PATH` is the caller's `environ`, not the new program's `envp`, as for cosmo's `execvpe()`
  and `posix_spawnp()`. `commandv()` is safe after `vfork()` and in signal handlers.
  In a cosmo process `$PATH` is already `/C/x:/D/y`: the libc converts it at startup when the
  Windows value starts with a drive letter (`FixPath()` in `getdosenviron.c`), and converts it
  back for a child (`mkntenvblock()`). A Windows `PATH` whose first entry is not a drive-letter
  path keeps its `;` separators, and neither this lookup nor `posix_spawnp()` can use it. Not
  changed.
- The lookup tries only the plain name, like `commandv()`. CreateProcess runs a PE file without
  an extension when it gets the full path. Trying `name.exe` too would make `#!/bin/python3`
  find `python3.exe` while `#!/usr/bin/env python3` and `posix_spawnp("python3")` do not.
  Item 8 of the handoff supplies the plain names, and the release already has them.
- `ntspawn()` allocates its buffers once with `HeapAlloc()`. The libc's `access()` and `stat()`
  reject such memory with EFAULT (`kisdangerous()` knows only memory from its own `mmap()`), so
  the lookup uses a `PATH_MAX` buffer on the stack and copies the result into that block.
  It allocates nothing.
- argv: the interpreter's `argv[0]` stays as the `#!` line writes it (`/bin/sh`), as on Linux.
  `GetProgramExecutableName()` reads `GetModuleFileName()` on Windows, so programs still find
  their real path. A started program gets the caller's argv. When the program itself was found
  on `$PATH` and is a `#!` script, its interpreter gets the found path as the script argument.
- The rest of the `#!` line stays one argument. New: trailing spaces, tabs and CRs are dropped
  from the line. Linux drops trailing spaces and tabs. Before, a CRLF line gave `/bin/sh\r`,
  which the path conversion rejects with EILSEQ. Linux rejects a CRLF `#!` line ("bad
  interpreter"); here it works, because scripts made on Windows can have CRLF line endings.
  The patch does not change the script body, and sh still fails on CR in the commands.
- `#!/usr/bin/env -S sh -e` gives `env` the arguments `-S sh -e`, the script path and the
  script's arguments. The real `env` splits `-S` itself.
- Not supported: an interpreter that is itself a `#!` script. CreateProcess gets a text file,
  and the start fails with ENOEXEC, as before. Linux allows this, macOS does not.
  `#!/usr/bin/env <script>` works, because `env` starts the script.
- When a program's directory did not exist, a start failed with ENOTDIR on Windows, not
  ENOENT: `ntspawn2()` returned `__winerr()` after CreateFile without `__fix_enotdir()`.
  Python then raised `NotADirectoryError` where scripts catch `FileNotFoundError`. The
  ENOENT patch adds that call, as the CreateProcess path already has it. A missing `#!`
  interpreter gives ENOENT, and an absent program in `/bin` that is not on `$PATH` too.
- Seen under Wine, not changed: after a `fork()` child that had a pipe's write end exits, a
  read from the pipe in the parent may not see end of file. The test waits for the child, then
  reads without blocking. `posix_spawn()` without `POSIX_SPAWN_USEVFORK` uses the emulated
  `fork()` on Windows, not `vfork()`.
- The reproducer is `tests/shebang/shebang_test.c`. It writes its scripts at run time, so
  their bytes (CRLF, modes) do not depend on a checkout. Run it with the release's `posix/bin`
  and `bin` on `PATH`; it exits 1 if a case fails. It writes only below its own directory.
  With `SHEBANG_TEST_WRITE_BIN=1` on Windows, it also creates and removes
  `C:\bin\shebang-echo-*` (and `C:\bin` if it was absent) for the cases with a program in
  `C:\bin`; without it, it reports those cases as skipped.
- Tested on the MiniPC under Wine 10 with release `2026.11.16-39`, its `sh`, `bash` and `env`,
  and `ntspawn.o` built from the patched source with cosmo's make. The test was linked with
  `x86_64-unknown-cosmo-cc`. With `SHEBANG_TEST_WRITE_BIN=1`, 93 of 93 cases pass, in
  3 runs; without it, 84 pass and the 9 `C:\bin` cases are skipped. The same program without
  the patched `ntspawn.o` fails 63 of the 93: every `/bin/sh`, `#!/bin/sh`, `#!/bin/bash`,
  `#!/usr/bin/env` and CRLF case, and a missing `/usr/bin` program (ENOTDIR).
  Cases: `#!/bin/sh`, `#!/bin/bash`, `#!/usr/bin/env sh`, `#!/usr/bin/env -S sh -e`, `/bin/sh -c` and `/usr/bin/env sh -c` started directly, through
  `posix_spawn()` with fork and with vfork, `fork()` + `execve()`, `system()`, `popen()` and
  `posix_spawnp()`, by absolute path and by a relative path with a space. Also: the exact
  argv that a `/usr/bin` interpreter on `$PATH` and `env -S` give a program; a CRLF `#!` line;
  missing interpreters outside the two directories, below them, and in them but not on `$PATH`
  (ENOENT); an interpreter at its literal path in `C:\bin` and outside `/bin` (used as is);
  a directory at `/bin/x` (its error, no lookup); a nested interpreter (ENOEXEC). The portable
  cases also pass on Linux x86_64 (59 cases).
- Not tested: real Windows, arm64 Windows (the Windows code is x86_64 only), permission errors
  (ACLs), a full libc or toolchain build with the patch, cosmopolitan's own tests, and ninja,
  make, git and the compiler drivers with the patched libc.

## Drive paths in the command line of cosmo children (Windows)
- `mkntcmdline()` treats every argument that starts with `/X/` and is shorter than 1024
  bytes as a path list for a Windows program (`mungentpath()`): each `:` that is not
  followed by `\` becomes `;`, `/X/` at the start and after a `;` becomes `X:`, and every
  `/` becomes `\`. A cosmo child converts back only an argument that starts with `X:\`
  (`/X/` and `/` again), so `;` and backslashes are lost. Ninja and make run
  `/bin/sh -c "<command>"`, and with one spelling (`/D/...`) the command starts with
  `/D/...`. `printf "%s|" x:y "a\\b"` after `/D/t/` ran `x`, then `y: not found`.
- The command-line patch converts such arguments only for a program that is not an APE.
  `ntspawn2()` already reads the program's first bytes for `#!`. A program whose image
  starts with `MZqFpD='` (`IsApeMagic()`, used by `fexecve()` too) gets its arguments as
  they are. For a `#!` script, the interpreter's first 8 bytes decide, read after the
  interpreter path is resolved. A native program (`cmd.exe`) still gets `D:\x\y`.
  Fat APEs and the x86_64 APEs of the per-arch driver both start with that magic. A PE
  that `assimilate` made from an APE has no magic, and gets the old conversion.
  `mkntcmdline()` keeps its signature (its test calls it); `__mkntcmdline()` takes the flag.
- The environment block has the same conversion (`mkntenvblock()`), for any value that
  starts with `/X/`. The child's startup reverses it for a value that starts with `X:\`
  or `X:/` (`FixPath()`): `\` to `/`, `;` to `:`, `X:/` to `/X/`. So `PATH=/C/a:/D/b`
  survives, but a `;` or `\` in such a value comes back as `:` or `/`. Not changed: no
  failure was seen, and native children need the conversion of `PATH`.

## posix_spawn() and vfork() on Windows
- Since cosmopolitan 5ddb5c2a (Nov 2025, "Implement true vfork() on Windows"),
  `posix_spawn()` takes the `vfork()` path only with `POSIX_SPAWN_USEVFORK`, on every
  system, and otherwise `fork()` (`sys_fork()` on Unix). Before, `USEVFORK` was 0, Unix
  used `vfork()` unless `POSIX_SPAWN_USEFORK`, and Windows had its own `CreateProcess()`
  path. The commit gives no reason for the new default, and the comment above the
  function still says that Windows "avoids fork() entirely".
- Ninja (`subprocess-posix.cc`) and GNU make (`job.c`) set `POSIX_SPAWN_USEVFORK` when the
  header defines it, so they already take the `vfork()` path. CPython's `os.posix_spawn()`
  cannot set it, and a libuv that uses `posix_spawn()` does not.
- `vfork()` on Windows runs the child in the calling thread until `execve()` or `_Exit()`,
  on a copy of the process block (`__get_pib()` returns `tib_vfork`): its own fd table
  (`close()` keeps the parent's handles; descriptors opened in the child are closed after
  it), its own current directory (`chdir()` sets `pib->cwd`; the libc's
  `SetCurrentDirectory()` does not call Windows), signal dispositions, `setsid()` creation
  flags and resource limits. `setpgid()` does nothing on Windows. `sigaction()` refuses a
  handler in a `vfork()` child, and `posix_spawn()` sets only `SIG_DFL`. The signal mask is
  per thread, and `posix_spawn()` restores it. So every file action and attribute behaves
  as on the `fork()` path. One difference: a `vfork()` child cannot open `/zip/` files or
  start a `/zip/` program (ENOTSUP), which `fork()` can.
- The vfork patch makes `posix_spawn()` take the `vfork()` path on Windows always, except
  when the program or an open file action's path starts with `/zip/`. This avoids the
  emulated `fork()` (item 6 of the handoff) for every other caller.
- `fork()` + `execve()` under Wine: the parent may never see end of file on a pipe after
  the child exits, also when `execve()` fails and the forked child calls `_Exit()`. The
  emulated `fork()` starts the child with `CreateProcess(bInheritHandles=TRUE)`, so the
  child gets every inheritable handle of the parent, but that does not explain the case
  without a grandchild. Not investigated further. The `vfork()` path makes no
  intermediate process, which is why ninja and make do not hang; dash's `$(cmd)`, git's
  run-command and CPython's `subprocess` use `fork()`.

## One spelling for the system drive (Windows)
- `__mkunixpath()` wrote a path on the `$COSMOSDRIVE` drive without its letter:
  `C:\Users\x` became `/Users/x`, but `C:\d\x` became `/C/d/x` (`/d/x` would mean `D:\x`).
  Startup writes `/C/Users/x` for the same file in argv and the environment, so one process
  saw two spellings. The callers are `getcwd()` (and `realpath()` through it), the
  libc's `SetCurrentDirectory()` (`pib->cwd`), `GetProgramExecutableName()`, the temporary
  directory, `readlink()` of a Windows symbolic link, `opendir()`, and `AF_UNIX` socket
  names.
- The system-drive patch keeps the letter, except for the drive's root: `C:\` is still
  `/`, because `/` names that root on input and `opendir("/")` lists the drives
  (`dirstream.c`, `pib->cwd` checks in `open-nt.c` and `mkntpath.c`). Input is unchanged:
  `/Users/x` still opens `C:\Users\x`.
- Visible changes: `getcwd()`, `realpath()`, `$TMPDIR`'s default, the program's own path and
  `getsockname()` of an `AF_UNIX` socket that was bound as `/tmp/x` now say `/C/...`.
  `$HOME` and `PATH` already did. `/zip/` paths do not go through this function.
- The other direction (startup writes the short form) would put `/Users/x` into argv and
  the environment. `mkntcmdline()` and `mkntenvblock()` convert only `/X/...` for native
  children, so `PATH` entries on the system drive would reach them unconverted.

## Tests of these patches
- `tests/shebang/shebang_test.c` gained: `sh -c` with a command line that starts with a
  `/X/` path and words with `:` and `\`; `/D/` words with `:`, `;`, `\`, a blank and
  quotes, given to `sh -c` and to a `#!/bin/sh` script; `cmd.exe /c echo /D/x/y`, which
  must print `D:\x\y`; `getcwd()` in `C:\windows`, which must keep its drive letter; and
  ENOENT for a program whose directory is missing.
- `tests/spawn/spawn_test.c` runs `posix_spawn()` without `POSIX_SPAWN_USEVFORK`: open,
  dup2, close and chdir file actions, a signal mask, signal defaults, process group and
  session flags, the parent's state afterwards, and 200 children each read to end of file
  through a pipe.
- Tested on the MiniPC under Wine 10 with release `2026.11.16-39`, linked with the patched
  `ntspawn.o`, `mkntcmdline.o`, `mkunixpath.o` and `posix_spawn.o` built by cosmo's make:
  `shebang_test` passes 92 cases (the `C:\bin` cases skipped), and `spawn_test` passes.
  `spawn_test` without the patched `posix_spawn.o` passes the attribute checks, then hangs
  in the loop of 200 (the `fork()` pipe problem above). Both pass on Linux x86_64, where
  the patches change nothing. Not tested: real Windows, a full libc build, and ninja, make,
  CMake and Python with these patches.

## Compiled per-architecture driver
- `x86_64-unknown-cosmo-cc`, `x86_64-unknown-cosmo-c++`, `aarch64-unknown-cosmo-cc` and
  `aarch64-unknown-cosmo-c++` are symbolic links to `cosmocross`; no other name leads to it
  (`unknown-unknown-cosmo-*` and `cosmoc++` are the fat `cosmocc`). Now that the target is an
  APE, `package.sh`'s `.exe` loop also gives these four names `.exe` hard links. Upstream's
  `cosmocross` is a `sh` script that keeps its flags in strings with spaces between them and
  expands them unquoted. A toolchain path with a space broke every compile (`tlscc: too many
  input arguments`), and Windows needed `sh.exe` to start the drivers.
- `patches/cosmopolitan/cosmocross.c` replaces the script. The seed copies it into
  cosmopolitan's `tool/build/`, whose makefile builds every `*.c` there, and installs it with
  the other cosmo tools over the script. The symbolic links stay. Patches 0003 and 0011 no
  longer change the script; their hunks are in the program. Patch 0006 never changed it: the
  script's link line already has the target flags.
- Arguments stay one array element from the command line to the child. Children start with
  `posix_spawn()` and `POSIX_SPAWN_USEVFORK`, with no shell.
  Without that flag, cosmo's `posix_spawn()` calls its emulated `fork()` on Windows
  (`libc/proc/posix_spawn.c` lines 183-199: no flag → `use_vfork = false` →
  `else if (IsWindows()) child = fork();`), whatever its comment says. With the flag it
  calls `vfork()`, which on Windows is `sys_vfork_nt` (`libc/proc/vfork.S` lines 42-60):
  the child shares the parent's memory until it starts the program, so nothing is copied.
  `tlscc` uses `vfork()` itself, so it takes the same path.
- Its directory is the directory of `argv[0]` when that has a slash, as in the script, so a
  directory of symbolic links to the driver and the compilers is a toolchain (`tools/gcc.sh`
  makes one). A command found through `PATH` has no directory in `argv[0]`; the program then
  uses `GetProgramExecutableName()`. A `D:/` prefix becomes `/D/`. The target comes from the
  command name without a `.exe` suffix, else from the executable's name. One function,
  `Tool()`, finds every helper as `bin/<name>` or `bin/<name>.exe`.
- `posix/bin` goes in front of `PATH` for the children, as in the script. The driver itself
  no longer needs it: `mv` became `rename()`.
- Response files: `@file` is expanded with libiberty's rules (quotes, backslashes, nested
  files, 2000 at most, an unreadable file stays an argument), so flags in it are seen and
  the driver's own flags (`-mtiny`, `-s`, ...) come out. When the command had a response
  file, gcc gets the remaining arguments in a new temporary one, with each argument in single
  quotes. The command line stays short, and gcc then also gives its own children response
  files (`at_file_supplied` in `gcc/gcc.cc`). The file is removed at exit and on SIGINT,
  SIGTERM, SIGHUP and SIGQUIT. `tlscc` reads no response files, so an x86_64 compile gets
  them expanded on the command line.
- Intended differences from the script (`tests/compare-driver.sh` lists the same cases):
  - `--version`, `-dumpversion`, `-dumpmachine`, `-dumpspecs`, `-print-*`, `--print-*`,
    `-v`, `-Wl,--version` and `-Wl,-v` without input files go to gcc with the target flags
    (without `-include`, the CRT objects, the libraries and the `-Wl,` link flags, which gcc
    counts as linker inputs) and return gcc's status. The script printed a fixed banner and
    `14.1.0`, ran `gcc -v` and exited with 1, and stopped `-print-*` with "no input files".
    `-v` with input files is an ordinary verbose compile. The script took `-v` as the last
    argument for a query.
  - Option values are not inputs. A header with `-o x.h.gch` is a precompiled header; the
    script saw `x.h.gch` as an input, linked, and ran `fixupobj` on the header.
  - `-c` without `-o` runs `fixupobj` on each object gcc writes (`foo.c` → `./foo.o`), and a
    link without `-o` on `a.out`. The script skipped both.
  - `-x none` resets the language, as in gcc.
  - `--help` still shows `README.md`.
  - `$BUILDLOG` lines quote arguments for `sh`.
  - Known, kept: `-E` gets neither `-std` nor `normalize.inc`.
- Item 5 of the handoff: the step after the link pads a short PE image (next section).
- `tests/compare-driver.sh <old script> <new program>` runs 57 commands for each target through
  both drivers in a toolchain of stubs that log their arguments. 101 of 114 runs start the
  same commands; the 13 cases it lists differ on purpose. Run on the Mac with the release
  39 libc (the program built by that release's `cosmocc`).
- `tests/driver.sh <toolchain>`: both targets, with spaces in the source, build and include
  paths: `-include`, `-imacros` and `-isystem` in a compile and link in one call, separate
  compile and APE link, C++ with LTO, `-c` without `-o`, a response file with spaced paths,
  a section after `.data`, and the queries. `package.sh` runs it from a toolchain directory
  renamed to `cosmocc driver test`; the fat `cosmocc` script still rejects spaces.
- Tested with release 39's toolchain and this driver:
  - `tests/driver.sh` passes on the MiniPC (x86_64 Linux) from a toolchain directory named
    `cosmo cc`, running the x86_64 outputs, and in the arm64 Debian container through a
    symbolic link named `spaced tc`, running the aarch64 outputs. Both `pecheck` the x86_64
    outputs. In the container it passes with the driver built by cosmo's make (`-Werror`,
    GCC 16, tiny mode, as the seed builds it) and with a fat APE built by `cosmocc`.
  - With the old script, `tests/driver.sh` fails at the first compile
    (`normalize.inc: No such file or directory`).
  - On the Mac (arm64), the fat APE compiled and linked both targets with spaced paths and
    answered the queries; nothing it built ran there. Under Wine 10 (MiniPC), the driver as
  `x86_64-unknown-cosmo-cc.exe` in `tc dir/bin`, with stub programs, kept spaced source,
  output, include and response-file paths intact through tlscc, gcc, `fixupobj.exe` (found by
  the `.exe` fallback), objcopy and zipcopy, renamed `p.com` to `p.com.dbg`, and passed a
  response file's contents to tlscc.
- The driver compiles with GCC 14 (cosmocc 4.0.2, which builds it for tc0) and GCC 16.
- Not tested: a seed and tool build with the driver (configure scripts now get gcc's answers
  to `--version`, `-dumpversion` and `-print-prog-name=ld`), `package.sh` itself, a real
  compile under Wine, macOS x86_64, and real Windows.

## Short PE images
- Reproducer: one writable section that `ape.lds` doesn't name, e.g.
  `__attribute__((section("mysec"))) int tab[3] = {1, 2, 3};`. Zephyr's sections after `.data`
  do the same. ld puts it after `.data`, before the `ALIGN(COMMONPAGESIZE)` in front of
  `.bss`. The PE header's `.data` raw size is `ADDR(.bss) - ADDR(.eh_frame)`, so it ends at
  the page boundary; the file data end with `mysec` (0x5800c instead of 0x59000).
- Per-architecture driver, `-o foo.com`: `objcopy -O binary` stops at the end of `mysec`, and
  `zipcopy` appends the zip there. The file is 4084 bytes shorter than the header says.
  Wine 10 (MiniPC) refuses it ("Bad EXE format"); padded, it runs.
- `apelink` (the fat `cosmocc`, `package.sh`): it checks the PE header against the end of the
  last PT_LOAD's file data, dies with "PE SizeOfRawData overlaps end of image" and writes
  nothing.
- Fixes, at the stage that writes the file:
  - the driver pads its `objcopy` output with zeros up to the end of the last PE section
    before `zipcopy`;
  - patch 0017 makes `apelink` check against that end and write the zeros after the image.
  - Both pad at most 65535 bytes. The gap is below the `COMMONPAGESIZE` of the `ALIGN` before
    `.bss`, and ld keeps the common page size at or below the maximum page size (16 KiB from
    the drivers; 64 KiB at most with other flags). The PE file and section alignment is 4096.
    A larger gap is a broken header, which `pecheck` (and Windows) still reports.
- Why not `ape.lds`: tested with release 39 and a changed copy of the script. An output
  section after `.data` that only aligns the location counter (`.data.pad : { . =
  ALIGN(COMMONPAGESIZE); }`) lands after the orphan, but ld makes it NOBITS, so the file
  stays short. With a `BYTE(0)` in it, it is PROGBITS, but every program whose `.data`
  already ends on a page gets a page larger. ld also moved the orphan `.rela.dyn` (empty,
  before `.data` until then) behind the pad, so `.bss` lost its page alignment and `pecheck`
  reported "SizeOfRawData should be multiple of FileAlignment". Orphan placement follows
  ld's heuristics, so a linker script can't keep every such section ahead of a pad.
- Tested: release 39's `apelink` rejects the reproducer's x86_64 slice; the patched one
  (built by cosmo's make) writes a fat APE that `pecheck` accepts, that runs on arm64 Linux,
  x86_64 Linux and Wine 10, as does an x86_64-only one. For a program without such a section
  its output is byte for byte the same as before. The driver's padded `.com` runs under Wine;
  the short one doesn't. The `package.sh` check finds 482 PE images in release 39, all valid,
  and rejects the short reproducer. Not tested: real Windows, a whole package with the patch.
- `package.sh` runs `pecheck` on every executable file of the package that has a PE header
  (MZ, and `e_lfanew` pointing to `PE\0\0`; native arm64 APEs have no PE header), and on the
  smoke test's outputs, including the reproducer from both drivers. `pecheck` also checks the
  rest of the header and the import table.

## Distribution: installer, aliases and activation
- Release 39's archive had 350 hard-link entries (`.exe` names and `posix/bin` applets) and 29
  symbolic links (`<arch>-unknown-cosmo-*`, `cosmoc++`, `clang-format`). Windows unpackers
  handle neither well. The archive now holds regular files only. `dist/layout.sh` turns the
  links into `share/cosmocc/aliases`, and `cosmocc-env.exe install` creates them: relative
  symbolic links on Unix, hard links on Windows, copies where `link()` fails. `package.sh`
  fails if the archive holds a link.
- The archive keeps the build's names (`cmake`, not `cmake.exe`). Cosmo's `commandv()` (used by
  `execvp` and `posix_spawnp`) checks the name as given and never adds `.exe`; `cmd` and
  PowerShell need it. Tested under Wine 10: cosmo dash finds `make` only as `make`, `cmd` only
  as `make.exe`. Every APE program in `bin/` and `posix/bin/` (238 names in release 39) gets a
  `.exe` alias on Windows. Storing `foo.exe` instead costs the same on Windows (both names exist
  either way), adds about 240 Unix symbolic links, and leaves nothing runnable on Unix before the
  installer runs. To switch, swap the payload and alias names of the `windows` entries in
  `layout.sh`.
- Copy fallback (no hard links, for example FAT or some network drives): about 1.1 GiB more for
  a full release, mostly coreutils (3.3 MB for each of 105 applet names, twice). The installer
  prints the amount. Wine: a reduced bundle with 218 aliases took 673 MiB as copies.
- Byte-identical programs in one directory become aliases too (`ld.bfd`, `<arch>-g++`, git's
  `*-pack` and `git-remote-*`; 11 files, 70 MiB installed). xz already stores those almost
  free. Identical programs in different directories are not merged (git's are links since its
  multicall build, "Multicall programs"; RUNTIME_PREFIX strips `bin` and `libexec/git-core`
  alike, so a link and a Windows hard link find the same prefix): 25 files, 82 MiB installed
  and about 27 MB of the 246 MB archive (they are more than xz's 64 MiB window apart), e.g.
  `<triple>/bin/as` and `bin/<triple>-as`, `libexec/git-core/git` and `bin/git`. A symbolic
  link changes how such a program finds its files: GCC's and bfd's `make_relative_prefix`
  resolve links (bfd looks for `lib/bfd-plugins` relative to its own path), and git's
  RUNTIME_PREFIX strips `bin` or `libexec/git-core` from its path. A Windows hard link would not
  change it, so the two systems would differ. Test that before merging them.
- `cosmocc-env.exe` (`dist/cosmocc-env.c`) is the one program that writes. `install` looks before
  it writes: a file at an alias's place that the previous install did not make, in the form its
  stamp `share/cosmocc/installed` records, stops it (`--force` replaces it). It removes aliases
  of an earlier manifest and writes the stamp last. The installers unpack a new release next to
  the old one, run `install` there, then swap the directories, so an upgrade leaves exactly the
  new manifest's aliases and never mixes releases. They refuse a non-empty directory without a
  stamp. Activation and builds write nothing in the bundle.
- Activation keeps the replaced values in `_COSMOCC_OLD_<name>` (and `_COSMOCC_SAVED`) once, so a
  second activation computes from the original environment and deactivation restores it. The
  variable list is a table in `cosmocc-env.c`. The deactivation function is generated at
  activation time with the original values.
- `activate` is sourced, and POSIX `sh` cannot tell a sourced file where it is. bash
  (`BASH_SOURCE`), zsh (`%x`) and ksh93 (`.sh.file`) can; other shells use the `eval` form that
  the README shows. Nothing is rewritten at installation, so a moved installation still works.
- On Windows the libc rewrites inherited variables whose value starts with `X:\` or `X:/` into
  its own `/X/...:/Y/...` form. For `cmd` and PowerShell the program reads the exact values with
  `GetEnvironmentVariable` and prints Windows paths. Under Wine, `realpath()` fails with
  ERROR_NOT_A_REPARSE_POINT (4390), so the program uses the libc's absolute program name then.
- `install.ps1` unpacks with the release's `bsdtar.exe`, not Windows' `tar.exe`. The archive
  uses xz's ARM64 filter, which needs liblzma 5.4. A Windows 11 `tar --version` reportedly lists
  liblzma 5.2.5, and Windows 10's has no liblzma; neither was checked on real Windows.
  `install.sh` tries the system's `tar -xJ` first and falls back to the `bsdtar` asset.
- The release's GitLab project is public: the installers download anonymously.
  `COSMOCC_TOKEN` (with `COSMOCC_URL` and `COSMOCC_API`) only serves a private mirror. The
  README's URLs use the release permalink with the assets' `direct_asset_path`, so they work
  from the first release that publishes the installers.
- Unsupported hosts: `install.sh` stops on Linux without glibc (`getconf GNU_LIBC_VERSION`; musl's
  `execvp` does not retry through `sh`), on MSYS/Cygwin (use `install.ps1`) and on the BSDs.

## APE loader lookups (macOS, and Linux without binfmt_misc)
- Two lookups exist. The shell prologue (a native shell starts an APE file) runs `ape` from
  `PATH`, then `${TMPDIR:-${HOME:-.}}/.ape-1.10`, then extracts or compiles a loader there.
  Cosmo's `execve()` (`sys_execve_fallback`) tries `/usr/local/bin/ape` (Apple Silicon) or
  `/usr/bin/ape`, then `.ape-1.10` in `$TMPDIR`, `$HOME` and `.`, then runs `/bin/sh prog`, i.e.
  the prologue. `HOME` and `TMPDIR` are read once at startup. The version comes from
  `ape/ape.h` (1.10 at the pinned revision, 1.11 with patches/cosmopolitan/0052; `APE_VERSION`
  in `cosmocc-env.c` must follow it). The measurements below were made with 1.10.
- So the installer's `bin/ape` (a relative link to the host's loader) satisfies both: on the
  activated `PATH` the prologue finds it, and `execve()`'s `/bin/sh` fallback reaches the prologue.
  Measured on an M-series Mac, 21 starts from the bundle's dash: 0.40 s with only `bin/ape`,
  0.26 s with `~/.ape-1.10`, 0.20 s with `$TMPDIR/.ape-1.10`, about 7 ms more per start through the
  shell. The installer therefore also copies the loader to `~/.ape-<version>` if absent, never
  replacing one (any loader of that version works), records that in the stamp, and skips it with
  `--no-home-loader`. On macOS `TMPDIR` is always set, so the prologue never reads `~/.ape-1.10`:
  activation starts `cosmocc-env.exe` through `bin/ape` explicitly.
- Tested on macOS 27.2.1 (Apple Silicon) with a fresh `HOME` and `TMPDIR`, and with
  `DEVELOPER_DIR=/nonexistent` for a Mac without developer tools: zsh 5.9, `/bin/bash` 3.2,
  bash 5.3, `/bin/dash`, `/bin/sh` and fish 4.9.3 all start APE files with `ape` on `PATH` and
  write nothing; without it, every one fails (`/usr/bin/cc` always exists as an `xcrun` stub,
  so the prologue's `-x /usr/bin/cc` test passes and the compile fails).
- fish runs files without `#!` through `/bin/sh` since 3.3.0 (its changelog, issue 7802).
- `#!/usr/bin/env name` works with an APE `name` from every caller (macOS `env` uses `execvp`,
  which retries through `sh` after ENOEXEC). **Never name an APE file in a `#!` line on Unix.**
  The kernel cannot use it as an interpreter. zsh then reports "bad interpreter", but bash,
  fish and even cosmo's own `execve()` fallback run the script with `/bin/sh` instead, silently.
- The prebuilt Apple Silicon loader `dist/ape-arm64.macho` ships as `bin/ape-arm64.macho` and as
  a release asset. CI builds on Linux only, so it is checked in. `dist/ape-arm64.sh` rebuilds it
  from `ape-m1.c` and compares; `dist/ape-m1.c.sha256` records its source, and `bundle.sh` fails
  when the shipped `bin/ape-m1.c` differs. Built on macOS 27.2.1 with Apple clang 21.0.0
  (clang-2100.4.1.1), ld-27106.1, SDK 27.2:
  `cd <tmp> && /usr/bin/cc -w -O -mmacosx-version-min=11.0 -o ape-arm64.macho ape-m1.c`.
  Without the minimum version the binary needs macOS 27.2. The linker signs it ad hoc
  (`flags=0x20002(adhoc,linker-signed)`); an unsigned arm64 binary is killed on start. The build
  is byte-identical when repeated with the same compiler, but the output depends on the output
  file's name and the directory form, hence the fixed names.
- Not taken, for later: `rcodesign` 0.22 (apple-codesign, open source) ad-hoc signed an unsigned
  build on the Mac, and the result ran, so signing on Linux works. Building on Linux would still
  need macOS headers and libSystem stubs: the SDK's license is the problem, and `zig cc -target
  aarch64-macos` (its own Darwin headers and stubs, signs ad hoc) was not tried.
- Tests: `dist/test.sh <archive> [<older archive>]` (Unix: install, second run, upgrade, conflicts,
  read-only bundle, bash/zsh/ksh93/dash/fish activation, repeat and deactivate, `--path=replace`,
  `run`, cosmo callers, `#!/usr/bin/env`, two shells at once, relocation) and
  `dist/test-wine.sh` (Windows side under Wine: hard links, the copy fallback, conflicts, cmd
  activation, relocation). Passed on macOS 27.2.1 (Apple Silicon), in `debian:trixie-slim` arm64
  (Docker), and under Wine 10 on the MiniPC, with a bundle made from release 39 by
  `bundle.sh` (the manifest was the same on macOS and Linux). `install.sh` stops in
  `alpine:3`. Not tested: real Windows, PowerShell (`activate.ps1`, `install.ps1`), x86-64 macOS
  and Linux, and `package.sh` itself in CI. An anonymous download and latest-release lookup
  worked on macOS (release 39 has no installer program, so it stopped there).
- Under Wine 10, a pipeline in the bundle's dash (`make --version | sed 1q`) can hang: the
  reader waits after the writer exited (also seen with release 27, under "POSIX userland").
- The fat `cosmocc` driver fails when the toolchain's path has spaces (`tlscc: fatal error: too
  many input arguments`) or `TMPDIR` has spaces (it refuses). That is the driver scripts'
  argument-boundary defect, not the installer's; `test.sh` builds from a path without spaces.

## Python
- What it is for: the simulator's workflow only (qbuild, `west build -b native_sim`, `qsim build`
  and the simulator's tests). CPython 3.15.2: Zephyr v4.5.0 needs at least 3.12
  (`cmake/modules/python.cmake`), and the pinned packages are pure Python. 3.12.16 before; the
  patch series applied to 3.15 unchanged, and 3.15 needed 0003 and the seed's libgcov.
- 3.15 has no bundled libmpdec any more, so `decimal` is the pure-Python `_pydecimal` (configure:
  "no system libmpdec found"). Nothing in the workflow uses it in a hot path.
- The package set comes from an import log (a `sitecustomize` that wrote `sys.modules` at exit)
  over the simulator's whole CI (145 Python processes), and from `uv pip compile` for Linux,
  macOS and Windows, which agree. jsonschema is required: `list_boards.py`, `list_hardware.py`,
  `list_shields.py`, `snippets.py` and west's `domains.py` import it, and board selection always
  runs them. Not imported: psutil, the flashing and SBOM packages, requests, tzdata. docopt is
  pykwalify's declared dependency, 20 KB, never imported.
- rpds-py (Rust) is jsonschema's and referencing's only compiled dependency.
  `patches/python/rpds.py` has its whole API (HashTrieMap, HashTrieSet, List, Queue, Stack) as
  copy-on-write wrappers around dict, frozenset and tuple: an update is O(n), not O(log n), which
  doesn't show at a registry's size. rpds-py's own tests (132) pass, and jsonschema's (7288 passed,
  527 skipped) and referencing's (503 passed, 132 xfailed) give the same results as with rpds-py.
- PyYAML ships its pure-Python `lib/yaml`; ruamel.yaml 0.19 no longer needs its C part. libyaml is
  deferred. Per process, 4 parallel configures on 3 CPUs: `gen_driver_kconfig_dts.py` 1.2 s with
  the C loader, 12.3 s pure (host Python), 8.8 s pure (this Python); `list_boards.py` 3.2, 5.1 and
  3.5 s. That is about 8 s of CPU per application configure, and nothing in an incremental
  build. PyYAML's sdist has only `_yaml.pyx`, so linking libyaml also needs Cython at build time.
- Every module is static (`MODULE_BUILDTYPE=static`): the interpreter can't load shared objects.
  Absent: `_ctypes` (no libffi), `_ssl`/`_hashlib` (hashlib uses its built-in hashes), sqlite3,
  bz2, lzma, readline, curses, `_uuid`. The scripts only probe those in `try` blocks; the
  simulator's `test_worlds.py` must import ctypes where it uses it.
- The prefix is `/zip`, and `package.sh` puts the library into `bin/python`'s zip. getpath then
  finds `/zip/lib/python3.15/os.py` with no patch, and the empty `lib-dynload` directory entry
  is its exec_prefix landmark. Bytecode uses `--invalidation-mode unchecked-hash`: zip
  timestamps don't match the sources', and checked bytecode would be compiled again in memory on
  every start. `compileall -f`: the interpreter that runs it first imports ~45 modules from the
  on-disk library (encodings, re, enum, ...), which writes timestamp bytecode with the job's
  time, and compileall without `-f` keeps it as up to date. Releases 2026.11.21-102 and -110
  differed in those 45 headers alone, beside `bin/python`'s code: upstream's PGO trains on a
  test suite run, whose timing makes every build's profile, and so its code, differ (accepted;
  every other tool and file of the two packages is byte-identical). The `.py` files stay, for
  source lines in tracebacks: the zip is 8.8 MB, about
  3 MB of it sources, and deflate makes no difference to the xz of the archive's other files.
- `0001`: a cosmo `main()` sets `use_environment = 0` and `user_site_directory = 0` (`-E -s`) in
  the interpreter itself, so that PYTHONPATH, PYTHONHOME and the user's site-packages never
  reach the bundle's scripts, and its child Pythons, whatever the caller's environment. The
  script's directory stays first on `sys.path`; Zephyr's scripts import their neighbours.
  `sys.executable` is `GetProgramExecutableName()`, because argv[0] can be a bare name.
- `0002`: CPython 3.12 starts children with `posix_spawn()` only on macOS and glibc, and only
  without `cwd`, `close_fds`, `start_new_session` and others, which the scripts all use. The
  rest goes through `_posixsubprocess`, which uses `vfork()` only under `__linux__`, which cosmocc
  undefines; so every start was `fork()`, which Windows emulates (item 6 of the handoff). Cosmo's
  `vfork()` on Windows (`sys_vfork_nt`) runs the child in the parent's address space with its
  own descriptor table, directory, creation flags and signal state until exec; on Linux it is
  vfork, on macOS fork. The patch enables the vfork path under `__COSMOPOLITAN__`, and closes
  descriptors with `closefrom()`, because the fallback used `opendir()`, which allocates.
  `posix_spawn()` without `POSIX_SPAWN_USEVFORK` forks on Windows too, and CPython can't pass the
  flag. Signals: `os.killpg()` on Windows reaches the child itself (the shared-memory signal for
  a cosmo child, TerminateProcess for SIGKILL); there are no process groups.
- `0001` pre-initializes with `Py_PreInitializeFromBytesArgs()` and `use_environment = 0`, because
  `Py_InitializeFromConfig()` pre-initializes without the command line: `-X dev`, `-X utf8`, `-I`
  were lost (`sys.flags.dev_mode` stayed 0; test_str's `test_check_encoding_errors` caught it),
  and PYTHONMALLOC, PYTHONUTF8 and PYTHONDEVMODE still applied. `tests/python.sh` checks both.
- `0003`: Cosmopolitan's default thread stack is 80 KiB (160 KiB in some modes;
  `GetStackSize()`). From 3.14, CPython checks the C stack against the thread's real bounds,
  and a default-stack thread failed `collections.namedtuple()` with "MemoryError: Parser stack
  overflowed" (threads with `threading.stack_size(1 << 20)` worked). 0003 sets
  `THREAD_STACK_SIZE` to 8 MiB, glibc's usual default, as CPython does for FreeBSD and Android.
- `zipcopy` copies a zip to the end of the executable and writes that zip's central directory, so
  the executable's own entries (the libc's time zone data, `.cosmo`, apelink's `.symtab.*`) were
  unreachable: the packaged Python ran in UTC in every zone. `package.sh` first copies them into
  the library zip (`zipcopy bin/python python-lib.zip`), and appends the library to it. apelink
  does keep the libc's zip. Not tested: a fat package, whose apelink joins two slices' zips.
- The zip's file entries need a mode: `zipfile.ZipInfo` leaves `external_attr` 0 and marks the
  entry as made on Unix, so `/zip` reported mode 0, `S_ISREG()` failed, and getpath and
  importlib saw only the directories ("possible namespace for .../encodings", then "failed to
  get the Python codec of the filesystem encoding"). `package.sh` sets `S_IFREG | 0644`.
- PGO: `--enable-optimizations` with upstream's whole task (`-m test --pgo`, 43 test files), and
  LTO from the tool flags (`--with-lto` adds `-ffat-lto-objects` for GCC). 3.13 made a failing
  task fatal (gh-110276). `PROFILE_TASK` tees regrtest's output to `pgo-task.log` and passes with
  at most 3 failing tests: unique `FAIL:`/`ERROR:` lines (one test can report an ERROR from
  several cleanups), and only with regrtest's "Total tests:" summary, which a crashed
  interpreter doesn't print. regrtest's own "failures=" leaves out errors. Raise the limit only
  with a known reason here. Known failures, all of Cosmopolitan's or of the bundle's, none of
  the build's; the 3 left:
  - `test_datetime` `IranTest_*.test_system_transitions` failed with Cosmopolitan's zone data
    from 2022 (Asia/Tehran's return to +03:30 on 1978-12-31, not 1978-11-10). Fixed by the
    tzdata refresh (see "Time zone data").
  - `test_re` `test_locale_caching`, `test_locale_compiled`: no Latin-1 locale.
  - `test_pickle` `test_unpickle_module_race` (3 classes): its cleanup unlinks
    `/zip/lib/python315.zip/locker.pyc` and ignores only ENOENT; Cosmopolitan raised EROFS for
    every /zip path. Fixed by cosmopolitan 0022 (see "unlink under /zip"), from the next seed.
  - `test_fstring` `test_filename_in_syntaxerror`: sets PYTHONIOENCODING, which 0001 ignores.
- `os.sysconf("SC_SEM_NSEMS_MAX")` fails with EINVAL, so `ProcessPoolExecutor` (and compileall
  `-j`) don't work. The build compiles without `-j`; the workflow uses threads only.
- `MACHDEP=cosmo` makes `sys.platform` "cosmo" on every system, as in cosmo's own python.com, so
  that the standard library's Linux-only paths (shutil's sendfile copy, for example) stay off
  macOS and Windows, and a script can tell that this Python starts APE files itself.
  configure still sees a Linux system. The identity:

  | | Linux | macOS | Windows |
  |---|---|---|---|
  | `os.name` | posix | posix | posix |
  | `sys.platform` | cosmo | cosmo | cosmo |
  | `platform.system()` | Linux | Darwin | Windows |
  | `platform.machine()` | x86_64, aarch64 | arm64, x86_64 | x86_64 (also on Arm) |

  `platform.system()` is the real host (cosmo's `uname()`). Paths are POSIX everywhere.
- `bin/west` is `patches/python/launcher.c`: it finds the module by its argv[0] (without `.exe`)
  in a table, and replaces itself with `python -P -m west` from its own directory. execv() keeps
  argument boundaries and exit statuses; on Windows cosmo's execve hands the child to a cosmo
  parent, or waits for it under a native one. `-P` keeps the current directory off `sys.path`.
  The interpreter itself must not be the alias: through a link or a copy `sys.executable` names
  the link, and west passes `sys.executable` to CMake as Zephyr's Python.
- The scripts that start APE files through `/bin/sh` or `sh.exe` for a native Python need a
  `sys.platform != "cosmo"` test to start them directly from this one:
  `patches/consumers/simulator.patch` and `q_sdk.patch` (proposals; not applied anywhere).
- Tested: the simulator's whole CI (configure, build, 47 of 47 tests) with this Python and the
  consumer patches on Linux arm64, in the container; `tests/python.sh` there. With `MACHDEP`
  still linux, the smoke test passed on macOS arm64, Linux x86-64 and under Wine 10, including
  `cwd`, sessions, `killpg` with SIGINT and SIGKILL, and 100 starts from 4 threads. Not tested:
  real Windows, a fat APE, `package.sh`'s `python_library` (the same zip and `zipcopy` steps
  were tested by hand).

## CMake's CA bundle
- Release 46's CMake failed every HTTPS download (`file(DOWNLOAD)`, `FetchContent`) with
  status 77, "Problem with the SSL CA cert", unless `SSL_CERT_FILE`, `SSL_CERT_DIR` or
  `CMAKE_TLS_CAINFO` named a bundle: curl's compiled-in CA file was
  `/builds/.../o/<arch>/build/openssl/none`. On macOS, and also on Linux with the
  distribution's bundle installed (Debian's `ca-certificates`, checked in the container).
- Cause: `tools/cmake.sh` passed `-DCURL_CA_BUNDLE=none -DCURL_CA_PATH=none
  -DCURL_CA_FALLBACK=ON` without a type. CMake's own build declares them in
  `Source/Modules/CMakeBuildUtilities.cmake` as `FILEPATH` and `PATH` cache entries, and CMake
  then makes an untyped relative value absolute against the current directory: `$B/openssl`,
  where `dep_openssl` left `cmake_`. cmcurl's handling of `none` and `auto`, and its
  `CURL_CA_FALLBACK`, are inside an `if(0) # XXX(cmake)` block in CMake's build: `none` was
  never special, and the fallback never reached `curl_config.h`. So `-DCURL_CA_BUNDLE:STRING=none`
  would have compiled in the relative file name `none`.
- `cmCurl.cxx` checks the Linux system bundles only if `CURL_CA_BUNDLE` and `CURL_CA_PATH` are
  not defined (`CMAKE_FIND_CAFILE`); with either one defined, that code is not compiled. The
  old README and these notes said cmake prefers the system bundles: it never did.
- Fix: `-DCURL_CA_BUNDLE:FILEPATH=/zip/usr/share/ssl/cert.pem`, the bundle that `cacert.o`
  embeds and OpenSSL's default too. `cmCurlSetCAInfo()` still tries `TLS_CAINFO` and
  `CMAKE_TLS_CAINFO`, then `SSL_CERT_FILE`, then `SSL_CERT_DIR` (as `CURLOPT_CAPATH`, with the
  embedded file still the CA file), before curl's default. git's curl already used the embedded
  bundle (OpenSSL's default, `--with-ca-fallback`), so both now behave the same.
- Test: `package.sh` (`cmake_https`, also in `--smoke-test`) downloads from GitHub with
  `SSL_CERT_FILE` and `SSL_CERT_DIR` unset, and with an empty `SSL_CERT_DIR`, from a directory
  with no bundle, and checks that an empty `SSL_CERT_FILE` makes it fail. Release 46 fails the
  first case on macOS and in the Linux container; CMake built with the fix (by the release 46
  toolchain, in the arm64 container) passes all three on Linux, and on macOS as an APE.

## install.sh --bsdtar
- On Ubuntu 22.04 (xz 5.2), `sh install.sh --archive cosmocc.tar.xz` stopped with
  `xz: (stdin): Unsupported options`: the archive uses xz's ARM64 filter (xz 5.4). The fallback
  to the release's `bsdtar` downloaded it by version, so it ran only when the installer had
  downloaded the archive itself.
- `--bsdtar FILE` unpacks with the given `bsdtar` and skips the system's `tar`, as
  `COSMOCC_BSDTAR` does for `install.ps1`. `--archive` without it, where the system's `tar`
  fails, names the option in its error.
- `bsdtar` starts through `sh`: on a Linux host where Wine or Mono claims MZ files through
  `binfmt_misc`, starting an APE directly runs it under them. The APE's shell prologue still
  finds its own path with `command -v`, which needs the execute bit, so the installer runs a
  copy in its staging directory (`chmod +x`), also of a downloaded one.
- On macOS without developer tools an APE needs a loader on `PATH` or in `$TMPDIR`; neither
  exists before the installation. macOS's `tar` unpacks the archive, so only `--bsdtar` there
  would need one.
- `dist/test.sh` puts a `tar` that fails as xz 5.2 does first on `PATH`: `--archive` alone
  must fail and name `--bsdtar FILE`, and with `--bsdtar` (the archive's `bin/bsdtar`, without
  its execute bit) the installation must pass `check`. Passes on macOS 27.2 (with the installed
  loader on `PATH`).

## activate.bat options and failures
- From cmd, `call activate.bat --path=replace` printed `cosmocc-env: unknown option --path`
  and left the window unactivated: a build then used the host's tools without a word.
  `activate.bat` runs the program in `for /f`, whose command cmd splits at `=`, `,` and `;`, so
  the program got `--path` and `replace`. Quoting the argument breaks the `for /f` command line
  instead. Seen on real Windows (the simulator's CI); Wine's cmd keeps the `=`.
- `cosmocc-env.exe` reads `--path MODE` as `--path=MODE`, for every shell and for `run`; the
  POSIX `activate` script too. fish and PowerShell pass their arguments on as they are.
- `for /f` also hides the program's exit status. The cmd activation's last line now sets
  `_COSMOCC_ACTIVATED`; `activate.bat` clears it first, and without it after the loop exits
  with status 1 (the program has printed why), then clears it.
- Tests: `dist/test.sh` checks `--path replace` in `activate` and `run`, that a cmd activation
  ends with that line, and that `--bogus` or a `--path` without a mode prints nothing to stdout
  and fails. `dist/test-wine.sh` runs `activate.bat --path replace` and `--bogus` in cmd: the
  second must leave `PATH` as it was and set `ERRORLEVEL` 1. Under Wine 10 (Debian trixie
  amd64 container on the Mac, through Rosetta) the new files pass; release 46's fail both cases.
- Wine's `for /f` finds `cmd.exe` on `PATH`, so after `--path=replace` the next `activate.bat`
  call cannot run its program there. The Wine test restores `PATH` before it goes on. Not
  checked on Windows, whose cmd should start `%COMSPEC%`.

## Backslashes before a quote in Windows command lines
- On Windows, the bundle's Ninja ran `sh -c "<compiler> -DAPP_VERSION=\"1.0.0\" -D_COSMO_SOURCE
  ..."`, and GCC got one argument, `-DAPP_VERSION=\1.0.0 -D_COSMO_SOURCE` or similar. Linux and
  macOS were fine. Every start of a program on Windows writes its arguments into one command line
  (`__mkntcmdline()`), which a cosmo child splits again (`GetDosArgv()`).
- `__mkntcmdline()` wrote a `"` inside a quoted argument as `"""`, which `GetDosArgv()` reads
  back as one `"`, but it held back the backslashes before the `"` and wrote them after it:
  `\"1` became `"""\1`. So sh got `-DAPP_VERSION="\1.0.0"\ -D_COSMO_SOURCE`, whose `\ ` joins
  the next word. Any argument with `\"` was changed; `-DX="1"` alone survived. A Python model of
  both functions (20000 random argument lists of `a`, `b`, blanks, `\` and `"`) found 3901 that
  came back changed, none after the fix.
- `patches/cosmopolitan/0024` writes n backslashes before a `"` as 2n+1 backslashes and the
  `"`: Microsoft's documented rule, which `GetDosArgv()` reads back the same way. `"""` inside
  quotes relies on undocumented behaviour that differs between msvcrt versions (not tested
  here); it mattered only for native children. The parser is
  unchanged. Response files that the driver writes use single quotes, which libiberty's
  `buildargv()` reads verbatim (no backslash rules inside them): not affected.
- Tests: `tests/shebang/shebang_test.c` gives an APE `-DX="1"`, `-DZ=\"2\" -DY`, `a\\"b`, `c\`,
  `"`, `\\` and `""` (APE to APE, also through `fork()` + `execve()`); gives `sh -c` a command
  with `-DX=\"1\"` that starts an APE (as Ninja does); and checks the command line that a native
  child (`cmd.exe /c echo`) gets. `tests/driver.sh` compiles with `'-DX="1"'` and through `sh -c`
  with `-DZ=\"2\"`, and checks the macros. Under Wine 10 (amd64 container on the Mac), with
  release 46's toolchain and the patched objects built by cosmo's make linked in, the shebang
  test passes, all of it; with release 46's libc the 7 new cases fail.

## Environment variable names on Windows
- On Windows every Zephyr configure failed in Kconfig (`$srctree, which is unset or blank`):
  Zephyr runs `cmake -E env srctree=<dir> ... python kconfig.py`, and Kconfiglib reads
  `os.getenv("srctree")`. A cosmo program's startup imports the Windows environment with
  `GetDosEnviron()`, whose `Recode16to8()` upper-cased every name, so Python saw `SRCTREE`. No
  POSIX program found a lower-case variable that its parent set (`srctree`, `http_proxy`,
  `no_proxy`, ...).
- Keeping every name as Windows gives it would break more than it fixes: Windows spells the
  search path `Path`, and dash, bash and Python keep variables by exact name, so they would lose
  `PATH`. Cygwin keeps case too and upper-cases a fixed list of names. `patches/cosmopolitan/0025`
  does the same: names keep their case, except `COMSPEC`, `HOMEDRIVE`, `HOMEPATH`, `PATH`,
  `PATHEXT`, `SYSTEMDRIVE`, `SYSTEMROOT`, `TEMP`, `TMP`, `USERNAME`, `USERPROFILE` and `WINDIR`
  in any case, which become upper case: the names that POSIX programs and the libc look up, and
  that Windows spells otherwise (`Path`, `SystemRoot`, `windir`, ...).
- On Windows, `__getenv()` (under `getenv()`, `setenv()` and `putenv()`) and `unsetenv()` match
  names without regard to ASCII case, as Windows does, so a C program still finds
  `PROGRAMFILES` as `ProgramFiles`, and `setenv("SRCTREE")` replaces `srctree`. Programs that
  keep their own tables (shells, Python's `os.environ`) see the names as they are, as under
  Cygwin. `mkntenvblock()` compared names with their case, for sorting and for removing
  duplicates (not without case, as the handoff assumed): with every name upper case that made no
  difference. It now folds case, as Windows sorts the block, and keeps one of `srctree` and
  `SRCTREE`, the later one.
- Test: `tests/environ/environ_test.c` sets `srctree` and `Mixed_Case` and starts itself
  (`posix_spawn()`, `fork()` + `execve()`) and `sh`; the child must see both names as set. On
  Windows also: `getenv("SRCTREE")` finds `srctree`, `setenv()` and `unsetenv()` in another
  case act on it, and a `Path` in the parent is `PATH` in the child. Under Wine 10 (amd64
  container) with release 46's libc every case fails; with the patched objects (built by cosmo's
  make) all pass except `sh`, which is release 46's dash with the old startup code: every program
  in a release needs the patch. Started from cmd (`set lower_x=1`) under CrossOver on the Mac,
  release 46's child shows `LOWER_X`.

## Parallel LTRANS from a toolchain path with a space
- For a parallel LTO link (`-flto=auto`, `-flto=N`) with more than one partition,
  `lto-wrapper` writes a makefile with one rule per partition and runs `make -f` on it. GCC
  16.2 quoted every argument of the rule's command in single quotes, but not the program, the
  compiler driver's path. A toolchain in `/tmp/cosmo cc` failed:
  `make: /tmp/cosmo: No such file or directory`, then `lto-wrapper: fatal error: make returned 2`.
  On Windows the default installation directory, `%LOCALAPPDATA%\cosmocc`, has the user name
  in it, which often has a space. An upstream GCC bug.
- `patches/gcc/0005` quotes the program like the arguments, and quotes all of them correctly:
  `'` as `'\''` for the shell, and `$` as `$$` for make, which expands the command before the
  shell sees it. A candidate for upstream.
- Still open: the rules' targets and prerequisites are temporary files in `TMPDIR`, and make
  splits a target name at a space, so a `TMPDIR` with a space still breaks the link. The fat
  `cosmocc` script already refuses such a `TMPDIR`; the per-architecture drivers do not.
- `lto-wrapper` links serially, without the makefile, when `make --version` does not run
  (`make_exists()`). So the test puts the bundle's `bin` first on `PATH`: `tests/driver.sh`
  links three partitions with `-flto=4 -flto-partition=max`, from the toolchain directory with a
  space that `package.sh` gives it. Release 46 fails it on both targets. GCC for both targets
  built with the patches (by the release 46 toolchain, in the arm64 container) and put into a
  copy of release 46 in `/work/cosmo cc47` passes the whole of `tests/driver.sh`.

## Section names with spaces
- The simulator's applet link failed when Zephyr or the application was in a directory with a
  space: `Error: junk at end of line, first unrecognized character is 's'` from the LTRANS
  step. Zephyr's `include/zephyr/toolchain/gcc.h` builds section names from `__FILE__`
  (`___in_section_unique`). GCC wrote `.section <name>,...` without quotes, and GAS ends an
  unquoted name at a blank, `,` or `;`; a comment character (`#` on x86) ends the line. GAS
  reads a quoted name as a C string. Without LTO the compile fails the same way, on both
  targets (checked with release 46), in the assembler.
- `patches/gcc/0006` makes `default_elf_asm_named_section()` (the hook of both cosmo targets,
  through `elfos.h`) quote a name that has a character other than letters, digits, `.`, `_`,
  `$` and `-`, with GCC's `output_quoted_string()`: `"` and `\` escaped, other unprintable
  bytes in octal. Also in the short form that switches back to a declared section. Names that
  GCC makes itself (`.text.foo`, `.rodata.str1.1`, `.gnu.lto_*`) stay as they were. The
  object file gets the name unchanged, so linker scripts match it as before. Not changed:
  x86's `__mcount_loc` with a user-given `-mrecord-mcount` section, and the Solaris hooks. An
  upstream GCC bug; a candidate for upstream.
- `tests/driver.sh` compiles a file in its spaced source directory with
  `section(".x." __FILE__ ".1")` and `section(".y. a,b;c#d\"e\\f")`, without and with `-flto`,
  links and runs both, and checks both names in the object with `objdump -h`. Release 46
  fails it on both targets; with the patch both pass, x86_64 too, whose compiles go through
  `tlscc`'s rewrite of the assembly (the same toolchain as in "Parallel LTRANS ...").
- Not checked: whether Zephyr's `-fmacro-prefix-map=<dir>=ZEPHYR_BASE` reaches GCC whole.
  It should remove the directory from `__FILE__` for Zephyr's own files, so a space that still
  reaches the section name suggests the option is split on its way (a Zephyr or q_sdk matter).
  With this patch the build no longer depends on it. The next failure to expect with spaced
  paths is the native simulator's makefile, which uses those paths as make targets (q_sdk).

## git's curl on Windows (untested)
- On `windows-2025` and `windows-11-vs2026-arm`, the bundle's `git clone https://github.com/...`
  failed with `Failed to connect to github.com:443 after 33 ms: Could not connect to server`;
  it works on Linux and macOS. The bundle's CMake downloads over HTTPS on x86-64 Windows. (On
  Windows on Arm, where the x64 bundle runs emulated, CMake fails too, with a garbage local
  address: not addressed here.)
- CMake's curl (cmcurl 8.20) and git's (curl 8.23, `tools/git.sh`) are configured alike for
  sockets: `poll`, `fcntl(O_NONBLOCK)` and `SOCK_NONBLOCK`, IPv6, `getaddrinfo`, a pipe for
  wakeups, and the same handling of `EINPROGRESS`/`EWOULDBLOCK` after `connect()`. The
  difference: git's curl resolves names on a thread (`USE_RESOLV_THREADED`, curl's configure
  default), and CMake's does it synchronously. curl's `configure` also enables Unix sockets,
  which an HTTPS URL does not use.
- Change: `--disable-threaded-resolver`, as in cmcurl. The cost: a name lookup cannot be
  interrupted by curl's timeouts (it uses `alarm()` instead).
- Untested on Windows, and not known to fix the failure: the only Windows here was Wine.
  Under CrossOver (Wine on macOS, through Rosetta) cosmo programs hang in `posix_spawn()`;
  under Wine 10 in an amd64 Debian container on the Mac (also Rosetta), release 46's git dies
  with `rosetta error: invalid gdt selector index 5` (likely when it starts a thread), and
  CMake's synchronous lookups fail (`Could not resolve hostname`), so neither git build could
  connect there. Tested on Linux: git built this way (arm64 container, release 46 toolchain)
  runs `git ls-remote https://github.com/git/git HEAD`.
- Test: `dist/test-wine.sh` runs that `git ls-remote` under Wine when its bundle has `bin/git`
  (the handoff's reproducer was curl on Windows); `package.sh` runs it on Linux. Check it on
  real Windows, from PowerShell after activation, before relying on this change.

## BUILD_INFO: the release in each package
- The bundle did not record which release it is: a consumer could only test for a feature
  (the simulator looked for `bin/cosmocc-env.exe` and `bin/python`), not for "release 46 or
  later". `share/cosmocc/installed` is the alias manifest's stamp, not the release.
- Each package archive (`cosmocc.tar.xz`, `cosmocc-amd64.tar.xz`, `cosmocc-arm64.tar.xz`) now
  has `cosmocc/BUILD_INFO`: a `# cosmocc <tag>` line, then the release description (`notes` in
  `ci.sh`): the commit and pipeline that built it, and the tool versions. `ci.sh package`
  writes it and gives it to `package.sh` (`BUILD_INFO`), which copies it into the tree just
  before `tar`. The seed, tool and libc outputs, `symtabs.tar.xz` and `bsdtar` do not get it.
  Not `README.md`: that is cosmocc's own, which the drivers' `--help` show. A local
  `package.sh` writes none.
- The tag was the release job's date and the parent pipeline's number, but the packages are
  built hours earlier, possibly the day before. The tag is now the day the parent pipeline
  started (`PARENT_PIPELINE_CREATED_AT`, passed to the child pipeline) and its number, the same
  in every job. The release job takes the tag and the description from the packages'
  `BUILD_INFO` (kept beside each archive as `.build-info` in the build cache), and checks that
  the fat archive has it.
- Only the package and release jobs are affected: seed and tool keys cover `lib.sh`, their
  own script and their sources, and package keys cover `package.sh`, `dist/` and `tests/`.
  As before, no package job runs when no package key changed, and no release job either.
- Packages built again (a package key changed, e.g. a test) differ from the latest release's
  only in `BUILD_INFO` if nothing else changed. So the release compares contents without it:
  `package.sh` hashes the tree it archives, every path with its mode and each file's bytes,
  without `BUILD_INFO` (`.content` beside the archive). The release job writes `CONTENT`:
  those three hashes and the sha256 of `symtabs.tar.xz`, `bsdtar`, `ape-arm64.macho`,
  `install.sh` and `install.ps1`. If the latest release's `CONTENT` is the same, it publishes
  nothing; else it uploads `CONTENT` with the assets (not as a release link). Release 46 has
  none, so the next release publishes. This replaces the comparison of `SHA256SUMS`, which
  now always differ. What users unpack decides, not the compressed bytes: a new `tar` or `xz`
  on the runner that changes only the archive's bytes makes no release.
- The release job checks that hash against the archive: it unpacks `cosmocc.tar.xz` (with
  `bsdtar -p`, so that the modes are the stored ones, not the umask's) and hashes the result
  with `package.sh --content-hash`, which must equal the fat package's `.content`. The same
  function (`content_hash` in `package.sh`) makes both hashes.
- Packages of two pipelines: if pipeline A stores the amd64 package and its fat package job
  then fails, pipeline B (the same commit, or one that changes no key) would build only the
  missing packages, and the release would mix archives that name A and B. So the plan job
  builds all three packages again if one is missing, and the release job refuses packages
  whose `BUILD_INFO` differ. A package built on another branch with the same keys is published
  from the default branch as it is: its `BUILD_INFO` names the branch's commit and pipeline,
  which built it.
- Tested without CI: the content hash ignores `BUILD_INFO` and changes with a file's bytes or
  mode, a name, or an empty directory; CMake's tool output (4245 entries, with a 700 and a 664
  file), archived with `package.sh`'s tar options and xz with the ARM64 filter, and unpacked by
  release 46's `bsdtar -p`, as root and as a user with umask 077, gives the same hash (without
  `-p`, as that user, it does not); with made-up CI variables, two pipelines with the same
  contents give the same `CONTENT` and different tags (`2026.11.18-47`, `2026.11.19-48` for a
  pipeline started at 23:59:59 UTC), and packages with different `BUILD_INFO` stop the release.
  Not run in CI yet.

## Unions initialized with {0}
- Since GCC 15, "`{0}` initializer in C or C++ for unions no longer guarantees clearing of the
  whole union (except for static storage duration initialization), it just initializes the first
  union member to zero" (gcc-15/changes.html, Caveats). Cosmopolitan and the ports were written
  for GCC 14, which zeroed the whole union. This toolchain is GCC 16.
- The bug it caused: on Windows, `connect()` on an unbound socket failed now and then with
  "Address not available" or "Address already in use" (win32 error 10022 or 10049, local
  address garbage such as `0.112.0.0:32000`): CMake's downloads in the simulator's CI, every
  download under Windows on Arm, and every one with `STRACE=1`. Winsock needs a bound socket,
  so `sys_connect_nt()` binds it first to `struct sockaddr_storage ss = {0}` with the target's
  family. `sockaddr_storage` is a union whose first member is the two-byte `ss_family`, so the
  port and address of that bind were what the stack held: release 54's `connect-nt.o` stores two
  bytes and calls `sys_bind_nt(f, &ss, 128)`. It depended on the stack, so on the process:
  roughly 1 in 5 FetchContent downloads on windows-2022, none on windows-2025, all under the
  emulation of Windows on Arm, and all when strace's deeper calls had filled the stack. Releases
  up to 54 have it. `getsockname()`, `accept4()` and `recvfrom()` have the same `= {0}`: the
  garbage after what Windows writes reached the caller (the `0.112.0.0:32000`).
- `lib.sh` configures every gcc with `--with-specs=%{!fzero-init-padding-bits=*:-fzero-init-padding-bits=unions}`,
  GCC's documented way to change a default without changing its source ("--with-specs" in
  gcc/doc/install.texi). It applies to every compile with that gcc: the libc (cosmo's make runs
  the bare `$ARCH-linux-cosmo-gcc`), the tools, and users' code through the drivers. An explicit
  `-fzero-init-padding-bits=` wins. `unions` is GCC 14's rule; `all` would also zero struct
  padding, which GCC 14 did not promise. `patches/cosmopolitan/0026` also writes `= {}` (which
  zeroes the whole union in C23 and C++) at the four `sockaddr_storage` sites, so that they do
  not depend on the default.
- Tests:
  - `tests/driver.sh`: a union initialized with `{0}` over a stack of nonzero bytes, at `-O2`,
    must have no nonzero byte after its first member (release 54: 126 of 128 bytes nonzero);
    `-Q --help=common` of the bare gcc must show `unions`, and `standard` when asked.
  - `tests/socket/connect_test.c` connects to a listener on 127.0.0.1 from an unbound socket,
    blocking and non-blocking, 10 times each, over a stack of nonzero bytes; the local address
    must be 127.0.0.1. No network needed.
- Found with the simulator's CI and a diagnostic workflow (branch `diag-winsock` of the
  simulator's GitHub mirror): a CMake built with release 54's toolchain and its normal libc
  (`STRACE=1`) showed `connect(6, 140.82.112.4:443) → -1 EADDRNOTAVAIL` with no bind in the
  trace; a 60-line C program then failed 20 of 20 times on windows-2022 without a DNS lookup,
  and never with an explicit `bind()` first.

## Replaced operators new and delete
- GCC 15 added `-fassume-sane-operators-new-delete`, on by default: C++ code may be optimized on
  the assumption that the replaceable global `operator new`/`delete` (and the array forms)
  "don't read or write visible global state" (gcc/c-family/c.opt). gcc-15/changes.html: a program
  whose replacements read or modify global state "might need to be compiled with
  `-fno-assume-sane-operators-new-delete`". GCC 14 assumed nothing.
- `patches/gcc/0007` makes the option off by default (`Init(0)`), GCC 14's behaviour. Not with
  `--with-specs`: the option is C++-only, and on a C compile it warns ("valid for C++/ObjC++ but
  not for C"), an error under `-Werror`. `-fassume-sane-operators-new-delete` still turns it on.
  The cost is optimizations around `new` and `delete` calls in C++.
- Test: `tests/driver.sh` checks that `g++ -Q --help=optimizers` shows it `[disabled]`.
- Other GCC 15 and 16 changes that could change what existing code does were checked against
  this build (gcc-15/porting_to.html, gcc-15/changes.html, gcc-16/porting_to.html,
  gcc-16/changes.html): the default C dialect (`gnu23` in GCC 15) and C++ dialect (`gnu++20` in
  GCC 16) do not apply, the drivers pass `-std=gnu17` and `-std=gnu++17` before the user's
  options and the libc builds with its own `-std=gnu23`/`gnu++23`; libstdc++'s changes do not
  apply (`--disable-libstdcxx`, cosmo's libc++); `-mfentry` by default (GCC 16) is only for
  `x86_64-*-*gnu*` targets. Not handled: more vectorization at `-O2` (unknown trip counts in GCC
  15, uncounted and early-break loops in GCC 16), which can expose undefined behaviour such as
  reading past a buffer's end; AArch64's first scheduling pass is off at `-O2` (GCC 15).

## Tools with --strace and --ftrace
- The tools were built with `-Os -mtiny`, whose libc leaves out `--strace` (no `-DSYSDEBUG`),
  and at `-Os` the driver adds no patchable function entries, which `--ftrace` needs
  (`cosmocross.c`: "support --ftrace unless optimizing for size"). The executables also shipped
  without symbol tables (`apelink -s`), so `--ftrace` and backtraces could not name functions.
  Diagnosing the Windows connect failure (above) took a CMake rebuilt with the normal libc.
- `lib.sh` now builds every tool with `-Os` and the normal libc, plus
  `-fpatchable-function-entry=18,16` (x86-64) or `7,6` (AArch64), the driver's own values. Not
  `-fno-inline-functions-called-once`, which the driver adds with them: it keeps functions that
  have one caller out of line, so that they show in traces, at a cost in size and speed; a
  function inlined into its caller is traced as part of it. cosmo's own tools (`apelink`,
  `zipobj`, ctags, ...) are built in cosmo's default mode, which has both. It builds with `-g`,
  but `apelink` takes only the loadable segments, the zip and the symbol tables into the APE
  (hello world: a 1.35 MB ELF with debug sections, a 308 KB APE, the same with or without `-g`),
  so no debug information ships. `objcopy --strip-debug` must not be used on these ELF files: it
  moved the zip's end record more than 64 KB from the end of the file, where apelink looks
  ("zip eocd not found in last 64kb of elf"), in pipeline 200155. Also, the default mode keeps
  the tools' assertions, which tiny mode compiled out: `zipobj` then refused the absolute input
  path that `dep_cacert` gave it. Stage 0's stay tiny, as no package ships
  them, and the seed compilers, which `tools/gcc*.sh` replace, are built for speed instead
(below). `cosmocc-env.exe` gets the
  same flags through the fat `cosmocc`'s `-Xx86_64`/`-Xaarch64`.
- The executables ship with their symbol tables, for now; `symtabs.tar.xz` is still made, from
  the same apelink output. apelink embeds them only into programs that link the zip file system
  (`__zipos_get`), which the normal libc does: a hello world built `-Os` without `-mtiny` has
  `.symtab.arm64` and `--ftrace` shows `main`.
- Sizes, x86-64, measured on release 54: the normal libc adds about 190 KB to an executable
  (hello world 225 KB → 414 KB); patchable entries add 18 bytes per function on x86-64 and 28 on
  AArch64 (CMake has about 50,800 symbols: ≤ 0.9 and 1.4 MB); CMake's symbol tables are 6.5 MB
  raw per slice, about 1.0 MB each DEFLATEd in its zip, and all 93 shipped executables' about
  39 MB. Fat CMake goes from 23.9 MB to roughly 28.5 MB.
- Test: `package.sh` (`tracing`, also in `--smoke-test`) runs one program of each kind (CMake,
  ninja, make, git, Python, bash, clang-format, gcc, apelink, zipobj, dash, cosmocc-env.exe) with
  `--strace`, which must log system calls, and `--ftrace`, which must show `main` by name.
  Release 54's `cosmocc-env.exe` fails both; one built with these flags passes (46 system calls).

## Stage 1 with -O3 and the optlinux libc
- The stage1 compilers (`seed.sh`) compile every tool, including GCC and LLVM, so their speed is
  most of the pipeline's. They were built `-Os -mtiny`. Now stage 0 builds cosmopolitan's
  optlinux libc (`-O3`, no support for other systems, no tracing) and cosmo's tools in that mode,
  and stage1's binutils and GCC are built `-O3 -moptlinux`: Linux ELF programs, which only CI's
  Linux hosts run. On x86-64 cosmo builds optlinux with `-mavx` (`build/config.mk`), so the
  stage1 compilers there need a CPU with AVX.
- No package may ship them: `package.sh` merged the seed's tree under the tools' outputs, so a
  stage1 program that no tool replaces would ship, and with optlinux fail on every other system.
  `seed.sh` lists stage1's programs in `.stage1`, and `merge()` fails if a tool does not replace
  one. `tools/gcc-*.sh` build the same files with the same `build_binutils` and `build_gcc`. Tested
  with a made-up tree: an unreplaced `bin/as` stops the merge; replaced, `.stage1` is not shipped.

## Python's library zip and the release comparison
- Pipeline 200181 (only `package.sh` changed, in a message) published release 66 although
  nothing that ships had changed: `cosmocc.tar.xz`'s content hash differed from release 64's,
  the native archives' did not. The one differing file was `bin/python`: of the 2580 entries of
  its library zip, the 204 directories carried the packaging time (18:35 against 19:31).
  `python_library` wrote the files with a fixed date, but the directories with
  `ZipFile.write(directory)`, which takes the directory's own time. Any packaging of the fat
  archive thus made a new release; until now one always came with real changes.
- The directories are now written like the files: 1980-01-01, stored, with the attributes that
  `write()` gave them (`0x41ed0010`, a 0755 directory and the MS-DOS directory flag). Tested:
  two runs over trees whose directories have different times give the same zip, and the entries
  match release 64's but for the date. The next packaging publishes once more, as `bin/python`
  changes; after that, packaging without changes publishes nothing.

## Clang and lld instead of GCC and binutils (branch llvm-toolchain, in progress)
- Decision (2026-11-19): the packages ship one LLVM, as a `LLVM_TOOL_LLVM_DRIVER_BUILD`
  multicall program (clang, lld, clang-format, the llvm binutils), for X86, AArch64 and ARM
  (the pico boards too), instead of GCC and binutils for each target. The seed GCC stays: it
  still builds the libc and every tool (superseded 2026-11-20: no GCC of ours at all, see "The
  pinned seed release"). Only ld.lld ships; ld.bfd-only problems don't matter.
  Not done yet: the final LLVM build (decided 2026-11-19: assertions off and `-O2`, which the llvm
  job does now, then ThinLTO, built by a cosmo clang, with PGO from a profile trained outside
  CI), Windows tests.
- `tools/llvm.sh` builds `bin/llvm` (`LLVM_TOOL_LLVM_DRIVER_BUILD`) with the links that the
  packages ship (`TOOLS`; the driver build's install target links every tool in `bin/llvm`,
  clang-cl, lld-link, wasm-ld and llvm-otool too, and the job removes the others), clang's
  resource headers, and clang-format, which LLVM 22 doesn't build into the multicall program.
  llvm-profdata is in it (0010): clang's PGO reads only the indexed profiles that it makes.
  `Release` at `-O2` (after the tool jobs' `-Os`) without assertions, since 2026-11-19; until then
  `MinSizeRel` with `LLVM_ENABLE_ASSERTIONS`, which found 0003's unmarked variables (`ASSERTIONS`,
  a constant: cache keys cover only the repository). The host
  and default triple are `$ARCH-unknown-linux-cosmo`. zlib (lld reads the x86-64 libc's compressed
  debug sections) and zstd are static dependencies, as in git's and ccache's jobs. Off: Darwin,
  Windows, offload and debuginfod tools, sancov (`UNUSED_TOOLS`); lld's COFF, Mach-O and wasm
  flavours stay, as lld can't leave them out.
- `tools/llvm.sh` builds without LTO (`LTO=`), unlike the other tools. With `-flto=auto`, the
  first CI run (pipeline 200231) compiled all 2,905 sources in about an hour on both runners, then
  spent 12-15 minutes in ld.bfd loading the LTO objects. GCC's whole-program stage was then
  OOM-killed on arm64 within a minute, and was still running on amd64 when the job hit its 4h
  limit, 2h38m later. LLVM's own `-ffunction-sections`/`--gc-sections` still drop unused code.
- `patches/llvm` (22.1.8), in order: 0001 our Support port (clang-format); 0002 the rest of
  superconfigure's (`GetProgramExecutableName()` for the executable path, from which clang finds
  its resources and lld, `sysconf` cores, no `dladdr`); 0003 superconfigure's `-fportcosmo`
  rebased from 20.1.8 (see the patch for the API changes); 0004 the `cosmo` triple environment;
  0005 aarch64 TLS in x28; 0006 x86-64 TLS through `__get_tls_<reg>`; 0007 the clang toolchain;
  0008 GCC's compiler names (`x86_64-unknown-cosmo-cc`, ...) run clang in the multicall program;
  0009 lld accepts a PC-relative relocation within one non-allocated section; 0010 llvm-profdata
  in the multicall program; 0011 compiler-rt's profile runtime for cosmo; 0012 llvm-objcopy keeps
  COMDAT groups whose signature was already local; 0013 lld doesn't report its symbol table as
  an orphan section; 0014 lld follows PROVIDE chains after extracting libcall definitions.
- 0002's executable path (`GetProgramExecutableName()`) resolves symlinks, as the other
  platforms' do. clang re-runs the binary that its path
  names with "clang" as the first argument when it isn't `clang` itself (`PrependArg`): with
  `bin/clang` unresolved, the multicall program took `clang` as an input file, and every compile
  through the `bin/clang` link failed ("unknown argument: '-cc1'"). Found 2026-11-19 with the CI
  bundle; the earlier tests ran a native macOS build, whose path macOS resolves. (Code for the
  cosmo target never sees `__linux__`, with either compiler: `normalize.inc` undefines it.)
- 0009: lld warned "has non-ABS relocation R_X86_64_PC32 against symbol 'zip+lfile:.cosmo'" on
  every link against the libc. zipobj relocates a zip central directory record's offset to its
  local file header PC-relatively (`.zip.cdir` to `.zip.file`, both in the linker scripts' `.zip`,
  which isn't loaded), and fixupobj's `RelinkZipFiles` makes it a file offset. lld resolves it
  as GNU ld does, as if the section were at address 0: the distance in the file, as intended. It
  stays silent now when the symbol is in the same output section.
- The triple: `<arch>-unknown-linux-cosmo`; `<arch>-unknown-cosmo` (the compiler names'
  prefix) normalizes to it. Not glibc, so the x86 stack protector is no `%fs:0x28` read; the C
  library has no `__stack_chk_*` at all, so `-fstack-protector` fails to link instead. x18 and
  x28 are reserved. `ifunc`/`target_clones` are rejected: no loader applies IRELATIVE, and
  fixupobj's init fragments are for GCC's objects.
- Why in the compiler, not fixupobj and tlscc: an LTO link generates its code inside the
  linker, after those rewrite objects (`fixupobj` also rejects bitcode, "not an elf64 binary").
  Measured before: clang's LTO output kept 2 and 9 raw `%fs:0` reads (the C and C++ tests),
  which crash on macOS x86-64; after 0006, none in any mode. LLVM already emits the 2-byte
  `--ftrace` entry nop as one `66 90`, so `CoalesceNops` has nothing to do for clang's code.
  What only the executable has (APE flags, the zip's central directory, no IFUNC relocations)
  stays a fixupobj run after the link.
- 0007 links with `-z norelro`, as upstream's `cosmocc` script does: no loader applies a static
  executable's PT_GNU_RELRO, and `-fprofile-generate`'s `__llvm_prf_*` sections, which the linker
  scripts don't place, broke lld's relro region in `aarch64.lds` ("section: .tdata is not
  contiguous with other relro sections").
- 0007 (`clang/lib/Driver/ToolChains/Cosmo.cpp`): cosmocross's behaviour, plus `-mftrace` and
  `-mno-ftrace` (patch areas for `--ftrace` on or off for every architecture; by default off at
  `-Os`/`-Oz` and in the tiny and Linux-only modes). Header order: libc++, the bundle's
  `include/`, then clang's resource headers. Clang's first broke C++: its `stddef.h` and the C
  library's both define `max_align_t`, differently. The bundle's intrinsics headers select
  cosmo's vendored copy of clang's under `__clang__` (`third_party/{intel,aarch64}/clang/`),
  from an older clang: packaging replaces it with 22.1.8's (`package.sh`, `clang_intrinsics`), as
  `gcc16_intrinsics` does for GCC. `-E` now gets `normalize.inc` too.
  Tail calls stay on in every mode (decided 2026-11-19). Cosmo's `BACKTRACES` flags
  (`-fno-optimize-sibling-calls -mno-omit-leaf-frame-pointer`) keep every frame for backtraces
  and `--ftrace`; upstream's fat `cosmocc` applies them in the normal mode except at `-Os`, but
  its `cosmocross`, which the per-architecture compilers ran, tests `${MODE%tiny}` the wrong way
  round and applied them only in the tiny mode, and `cosmocross.c` and 0007 had copied that. The
  frame records are complete anyway (`-mframe-pointer=all`, leaf functions too); only a
  tail-calling function's frame goes missing, as at `-O2` anywhere, and tail calls save stack
  and code. `-fno-optimize-sibling-calls` gets them back where a backtrace needs every frame.
- lld and the IFUNCs of `__target_clones__` (x86-64 libc): fixupobj's init fragment stores
  each resolver's result through `f@GOTPCREL`. ld.bfd gives that the PLT's `.igot.plt` slot.
  lld does too (`gotInIgot`) unless the IFUNC also has a direct reference, and the wrappers'
  `call __strlen` is `R_X86_64_PC32` (gas uses PC32 for local symbols): lld then gives the GOT
  entry a slot of its own, nothing fills the PLT's, and the first `strlen()` jumps to 0.
  `patches/cosmopolitan/0027` makes fixupobj relocate calls and jumps to an IFUNC as `PLT32`
  (3 call sites in libcosmo.a); tested on a copy of release 66's x86-64 libcosmo.a. But cosmo's
  own build runs its prebuilt `build/bootstrap/fixupobj` on every object, not ours: the CI-built
  libc kept the PC32 calls, and every lld-linked x86-64 program crashed in its first `strlen()`
  (`__maps_init`), `hello` included. `libc_mode` passes the toolchain's own fixupobj as
  `FIXUPOBJ`; the seed's libc gets stage 0's, built from the patched source.
- lld's segments on macOS arm64: lld put the read-only `.eh_frame` (after
  `DATA_SEGMENT_ALIGN`) in the read-only segment and started the writable one on the same
  page, and its headers' segment shared a page with the code; the APE loader refuses that
  ("ELF segments overlap each others virtual memory"), Linux doesn't. `patches/cosmopolitan/0029`
  aligns `.tdata` to `MAXPAGESIZE` in `aarch64.lds`; the toolchain links with `--no-rosegment`.
- lld and the empty `.zip` output section: the linker scripts' `.zip 0 : { ... }` has symbol
  assignments (`__zip_cdir_start`), so lld keeps it when it is empty, and lld gives an empty
  output section the flags of the one before it. That is a non-allocated `.debug_*` section
  when any input has debug info. In an aarch64 `-mtiny` link nothing has any (tiny crt.o and
  libcosmo.a), so `.zip` followed `.bss`, became allocated at address 0 in the segment at
  0x800000000, and lld failed with "output file too large: 18446744039349864728 bytes" (−32 GiB)
  (`tests/driver.sh`, "link through a response file"). ld.bfd kept it non-allocated. x86-64
  passed only because of what comes before `.zip` in `ape.lds`. `patches/cosmopolitan/0037`
  marks `.zip` `(INFO)` in both scripts. ld.bfd's output is byte-identical with it (the seed's
  GCC, default and tiny modes). Until the seeds were rebuilt anyway, `package.sh` made the same
  change to the shipped scripts, so that only the package keys changed.
- `patches/cosmopolitan/0028`: zipcopy pads a short PE image (see "Short PE images"), which
  cosmocross did itself; a compiler driver can only run programs.
- The x86-64 libcosmo.a's debug sections are zlib-compressed (aarch64's aren't): the shipped
  lld needs zlib (`LLVM_ENABLE_ZLIB`, and zstd), which `tools/llvm.sh` turns on.
- Tested with a native macOS build of the series (assertions on, which found 0003's unmarked
  variables) against release 66's headers and libraries (x86-64 libcosmo.a with 0027's change
  applied and its debug sections decompressed, aarch64.lds with 0029's): C (TLS, threads,
  errno, `{0}` unions, run-time constants), C++ (libc++, exceptions, `thread_local`,
  `std::thread`), `/zip` with time zones, `switch` on `AF_INET6` with no flags, from a source
  directory with a space, without LTO, ThinLTO and full LTO: all pass on arm64 macOS
  (`bin/ape`) and as x86-64 `.com` APEs on Linux (MiniPC). macOS x86-64 (Rosetta): TLS,
  `-fportcosmo` and `/zip` pass, LTO included; the threaded tests spin at 100% CPU and ignore
  SIGTERM, as release 66's own GCC-built ones do there. The CI-built clang (pipeline 200256)
  found the two bugs above (0002's path, the libc's fixupobj). Not tested yet: Windows.
- compiler-rt (`runtimes` in `tools/llvm.sh`), built by the clang just built: the profile
  runtime for both cosmo targets against the seed's C library, in clang's resource directory
  (`lib/clang/22/lib/<arch>-unknown-linux-cosmo/libclang_rt.profile.a`, where the toolchain
  looks), and the builtins of the pico boards' three ABIs. Zephyr runs clang as
  `--target=arm-none-eabi -mcpu=...`, and the bare-metal toolchain looks for the builtins under
  that triple, the same for all three; `lib/clang-runtimes/multilib.yaml` picks a variant
  (`thumbv8m.main_soft_nofp`, `thumbv8m.main_hard_fpv5_sp_d16`, `thumbv6m_soft_nofp`) from the
  effective flags, and `-print-libgcc-file-name` names that variant's library. The target (and,
  for cosmo, the sysroot) are in the CMake flags as well as `CMAKE_<LANG>_COMPILER_TARGET`: CMake
  identifies the compiler with the flags alone, and only adds its own `--target` and `--sysroot`
  once it knows that it's clang. The cosmo clang's default target includes the sysroot's
  `normalize.inc` first, so without them the identification failed ("The C compiler
  identification is unknown") and CMake gave up. Found with the arm64 llvm built in Docker; a
  macOS-hosted clang, whose default target is macOS, hid it.
- `-fprofile-generate` (tested 2026-11-19 with a C++ program on both targets, then
  `llvm-profdata merge` and `-fprofile-use` with `-Werror=profile-instr-out-of-date`): the
  runtime needed 0011 (`normalize.inc` undefines `__linux__`, so it built the fallback for
  systems without `__start_`/`__stop_` symbols, which doesn't compile; no build ID notes) and
  `-D_GNU_SOURCE` (the C library hides `madvise()` without it, and the runtime only asks for it
  under `__linux__`). Then the programs wrote no `.profraw`: nothing referenced
  `__llvm_profile_runtime`, so the archive member that registers the atexit writer stayed out;
  0007 passes `-u` for it, as clang's Linux toolchain does. Then they crashed at start in a null
  `malloc()`: 0003, from superconfigure, gave every C++ dynamic initializer priority 0, before
  the C library's own constructors (dlmalloc's `init_mparams` is a priority-49 constructor); it
  gives C's (all `-fportcosmo`'s) priority 0 now, as GCC does, and C++'s the default.
- `patches/gcc/0008`: GCC 16's `-fext-dce`, on at `-O2` and `-Os`, miscompiled LLVM's
  `ARMLoadStoreOptimizer.cpp` for aarch64 at `-Os` (a 32-bit spill reloaded as 64 bits), and the
  CI-built arm64 clang crashed compiling picolibc for the pico 2 (`regcomp.c`, `hash.c`). Found
  with the CI binary's debug ELF under gdb in an arm64 Linux container. The seed builds every
  tool, so the pass is off unless asked for, as before GCC 15. Not reported upstream yet.
- 0012: GNU as names a group that no symbol names (`.section ...,"aG",@progbits,kernel32,comdat`,
  cosmo's DLL imports in `ape/idata.internal.h`) by a local symbol, and llvm-objcopy dropped
  `GRP_COMDAT` from every group with a local signature on any rewrite, assuming that
  `--localize-symbol` made it local. The linkers then keep one copy of each DLL's import
  descriptor per object: a fat hello linked against a copied libc (`objcopy
  --decompress-debug-sections`, for a host lld without zlib) had 85 descriptors instead of 6,
  apelink skewed the ILT and IAT once per copy, and pecheck and Wine failed. The bundle's
  `objcopy` is llvm-objcopy, so a build system that rewrites objects would hit it too. llvm-objcopy
  now drops the flag only if it made the signature local itself.
- `patches/cosmopolitan/0033`: the libc supports Linux, macOS and Windows only (x86-64), Linux and
  macOS (arm64; it had no Windows before either): bare metal (BIOS) and the BSDs are gone from the
  default support vector, from System Five mode, and from the APE loaders, and apelink gets the
  same vector (`-V`). The x86-64 `ape.lds` chose the PE subsystem from `DEFINED(EfiMain)`: lld,
  unlike ld.bfd, extracts the archive member that defines a symbol the script names, so every
  lld-linked program became an EFI application (subsystem 10) and apelink refused it without
  Metal in its vector (Windows refuses to run one). Without Metal, the script no longer names
  `EfiMain`: the PE entry is `WinMain`, and the subsystem the console's (or the GUI's).
  The arm64 native package's `-V linux+mac` then hit an apelink bug (pipeline 200395): with
  neither Windows nor bare metal, apelink began the file with an unquoted `jartsr=`, which no
  loader (nor binfmt_misc) recognizes, so `bin/x86_64-unknown-cosmo-cc` (bin/llvm) failed with
  "ape error: didn't embed ELF magic". `patches/cosmopolitan/0036` writes the quoted `jartsr='`
  with the DOS stub, as for bare metal. Tested with the CI seed's apelink and loader, patched, on
  arm64 Linux and macOS.
- The fat driver (`dist/fatcosmocc.c`, built by `dist/bundle.sh` for both targets and joined by
  apelink) replaces upstream's `cosmocc` script: it runs `<arch>-unknown-cosmo-cc` (clang) for
  each target, the aarch64 outputs in `.aarch64/`, then apelink and pecheck.
- Packaging (`without_gcc` in `package.sh`) removes the seed's GCC and binutils, and links GCC's
  tool names (`<arch>-unknown-cosmo-cc`, `-ar`, `-objcopy`, ...) to the llvm tools.
- BOLT on an APE (tested 2026-11-19 with BOLT 20 on MiniPC, perf with LBR): apelink and pecheck
  accept BOLT's output, but it isn't usable. BOLT needs the real-mode functions of `.head` and
  cosmo's `.init` fragment chains skipped, which rules out `-use-old-text`; its default layout
  adds a 2 MiB-aligned segment that the PE header doesn't map, keeps the old code, and writes a
  new `.eh_frame` there, which cosmo's unwinder doesn't see (C++ exceptions went uncaught on
  Linux). Code layout comes from PGO with lld's call-graph ordering instead; Propeller, which
  works in clang and lld and keeps `ape.lds`'s layout, is the option to evaluate (x86-64 only).
- `patches/cosmopolitan/0034`: threads get an 8 MiB stack by default instead of 80 KiB (160 KiB
  in `MODE=dbg`). ld.lld crashed (SIGSEGV or SIGILL) on every ThinLTO link for ARM, which is how
  Zephyr builds `CONFIG_LTO` with clang: its first backend thread overflowed its stack on entry
  to `ARMAsmPrinter::emitAttributes()`, whose frame is about 490 KB. Full LTO, which generates
  code on the main thread, worked. LLVM requests 8 MiB itself only on Darwin and AIX; ported code
  in general assumes glibc's 8 MiB, so the default changed rather than LLVM. Linux maps a stack to
  grow on demand and macOS lazily; Windows commits it, which charges each thread 8 MiB of commit.
  Tested by relinking the arm64 llvm against a libc with the change: ThinLTO links pass.
- 0013: Zephyr links with `--orphan-handling=warn`, and lld warned that its own `.symtab`,
  `.strtab` and `.shstrtab` ("<internal>") were "being placed" on every link stage, as Zephyr's
  linker script doesn't name them; the Zephyr SDK's clang 19 does the same. GNU ld creates them
  outside the script and never reports them. lld now skips them, as it does `.relro_padding`;
  real orphans still warn, and `--orphan-handling=error` (`CONFIG_LINKER_ORPHAN_SECTION_ERROR`)
  works with lld now.

## picolibc for the pico boards
- `tools/llvm.sh` builds picolibc (`tools/picolibc.inc`) right after LLVM, with the LLVM it has
  just built, into every LLVM output but the bootstrap: picolibc 1.8.12, the latest release (the
  Zephyr SDK ships 1.8.10; Zephyr's module pins upstream's main between 1.8.10 and 1.8.11), for
  each variant of its `lib/clang-runtimes/multilib.yaml`, with the flags that select it, into
  `lib/clang-runtimes/<variant>/{include,lib}`, where clang's bare-metal toolchain finds the
  headers, `crt0.o` and `-lc` (as the Zephyr SDK's clang ships it, which is Arm's embedded
  toolchain layout). meson and ninja come from Debian, as cmake does.
- It was its own tool job until 2026-11-21, so that the llvm key didn't cover it. It takes about
  a minute per architecture, beside LLVM's 60-90, and the separate job needed care that folding
  it in removes: the instrumented LLVM had no picolibc, so the training's toolchain lost the
  seed's when `seed_toolchain` put the LLVM's `lib/clang-runtimes` in place of the seed's (the
  `pico` parts failed in pipeline #100). Now every LLVM output is complete. The cost: a change to
  picolibc's pin or `tools/picolibc.inc` rebuilds LLVM (the llvm and llvm-instr keys cover both).
  The recipe is a file of its own so that it isn't one of LLVM's sources (`llvm_sources`): such
  a change trains no new profile.
- Options: the Zephyr SDK GCC's picolibc (its `picolibc.h`): semihosting, no verbose asserts,
  fast `strcmp`, `double` printf by default (Zephyr picks the variant at link time), TLS with
  the local-exec model. `-Oz`, as Zephyr compiles. 1.8.12 has no nano-malloc option. The SDK's
  clang ships a picolibc built with the full malloc and verbose asserts, which is 3.8-4.5 KB
  larger in the samples than the module's.
- C only: no libc++, libc++abi or libunwind, which the SDK's clang ships (with and without
  exceptions); firmware built by this toolchain is C (decided 2026-11-19).
- Native objects only. Built fat (`-flto=thin -ffat-lto-objects`), the library's bitcode would
  join a firmware's LTO when its link has `-ffat-lto-objects` (clang passes lld
  `--fat-lto-objects`). That made every such LTO link fail with "picolibc.ld:413: symbol not
  found: __end": lld extracts the archive members that define libcalls in bitcode after it has
  followed the linker script's PROVIDE chains, and one of them pulled in `sbrk()`, whose
  `__heap_start` picolibc.ld provides as `__end`, another PROVIDE that nothing referenced yet
  (`--trace-symbol=__end` hid it, by adding the symbol early). 0014 follows the chains again
  after the libcalls; it stays, as any LTO link against such a library needs it. Then Zephyr's
  pre-link failed with `undefined symbol: __device_dts_ord_64`: the eager libcall extraction
  pulls in members (and what they need) that nothing calls, through them Zephyr's POSIX
  `getentropy()`, which references an entropy device that the board doesn't enable. Without
  the library's bitcode, `CONFIG_LTO` builds and saves about 3 KB in cdc_acm (56 KB, against
  59.1 KB without LTO), so the bitcode isn't worth its cost (decided 2026-11-19): `libc.a` is
  3.7 MB fat, against about 1.2 MB native.
- Firmware (pico2, `-Oz`, measured 2026-11-19 without ccache): with our prebuilt
  picolibc, hello_world is 19,616 B of flash and cdc_acm 59,132 B; with Zephyr's picolibc
  module, 18,744 and 58,260; the Zephyr SDK's GCC 17,848 and 56,848 (prebuilt) and its clang 19
  23,000 and 65,024 (prebuilt). RAM is within 100 B of each other. Our prebuilt library is
  about 870 B larger than the module (GCC's is 488 B smaller than its module): not traced yet.
- Timing: each variant builds in 100-145 s on an M-series Mac. A Cortex-M0+ build that took an
  hour, and a Cortex-M33 one of half an hour, were the Mac swapping (Docker's VM and the
  desktop apps), not the compiler.

## APE programs' memory on Apple Silicon
- The APE loader for arm64 macOS (`ape-m1.c`) copied a program's segments into anonymous memory
  rather than mapping the file: an APE clang has a physical footprint of about 112 MB of private
  memory for any compile (`bin/llvm`'s code is 108 MB), where a native clang's 47 MB of code is
  shared between processes. Ten parallel compiles take about 1.1 GB more than a native clang's.
  On Linux, and with the x86-64 macOS loader, the pages are mapped from the file and shared.
  Every compile also reads the 108 MB first: `clang --version` takes about 0.6 s through the
  loader, 0.03 s natively.
- Why (`ape-m1.c`, since a12ad1729 "Get APE Loader working on MacOS with SIP enabled", Nov 2023):
  with SIP, `mmap(PROT_EXEC)` of an unsigned file fails with EPERM, and the loader's comment adds
  that an executable mapping makes the system hash and scan the whole file once, "literally
  minutes for executables holding big data" (llamafile's weights). `SIP_DISABLED` builds map from
  the file. Tested 2026-11-19 (macOS 27, SIP on, a non-hardened ad-hoc process like the loader):
  - `fcntl(F_ADDFILESIGS_RETURN)` with an ad-hoc CodeDirectory (SHA-256 page hashes, generated by
    a 60-line script) makes `mmap(PROT_EXEC)` from the file work, also for a non-Mach-O file and
    for a range in the middle of one: `fs_file_start` is the range's offset, and the blob's offset
    is relative to it. The kernel checks each page (a changed byte got the process killed).
  - The first executable mapping of a new 2 GiB file took 18 s (syspolicyd's scan of the whole
    file, Justine's "phone home"), later ones 15 ms: cached per file (on ZFS only with
    `atime=off`, as the OpenZFS port bumps ctime on mmap).
  - Patching a mapped code page (mprotect RW, write, RX), as `--ftrace` does, works.
  - A quarantined file (`com.apple.quarantine`, e.g. unpacked from a browser download) is refused
    with EPERM after a Gatekeeper assessment of 1.3-3.3 s, every time.
  - `F_ADDSIGS` attaches a detached signature from memory just as well: the file needn't change.
- `patches/cosmopolitan/0035` (and the prebuilt `dist/ape-arm64.macho`): the loader maps each
  executable segment from the file. If that fails (no signature attached yet), it hashes the
  segment (SHA-256 per 4 KiB page) into an ad-hoc CodeDirectory, attaches it with `F_ADDSIGS`
  and maps again; the kernel keeps it on the file while it caches the file, so later runs map
  directly. Quarantined files and any failure are copied as before; `SIP_DISABLED` is gone. The
  first mapping of a new file costs about 2 s for `bin/llvm` (hashing and the system's scan);
  the scan's result is cached by the signature, i.e. by the code's contents (a copy of
  `bin/llvm` mapped at once). `--ftrace` (patching code), threads, C++ exceptions and a
  quarantined program work. Measured on an M1 (8 cores, 16 GB), the same `bin/llvm` with the
  stock and the new loader, and the Zephyr SDK's native clang 19 for comparison:

  | | native clang 19 | stock loader | new loader |
  |---|---:|---:|---:|
  | `clang --version` | 10.1 ms | 25.6 ms | 7.9 ms |
  | small compile | 20.4 ms | 40.1 ms | 19.0 ms |
  | 7,500-line compile (CPU-bound) | 1.20 s | 1.25 s | 1.23 s |
  | 160 small compiles, 8 at a time | 0.73 s | 2.41 s | 0.62 s |
  | 16 large compiles, 8 at a time | 4.52 s | 5.73 s | 4.96 s |
  | small compile: max RSS / footprint | 37 / 6 MiB | 115 / 115 MiB | 42 / 6 MiB |
  | large compile: max RSS / footprint | 136 / 104 MiB | 184 / 184 MiB | 112 / 74 MiB |
  | 8 large compiles at once, combined | 325 MB | 1,075 MB | 206 MB |
  | pico2 hello_world, prebuilt picolibc: clean / touched | 13.2 / 0.8 s | 39.4 / 4.3 s | 12.8 / 0.8 s |
  | pico2 cdc_acm, prebuilt picolibc: clean / touched | 14.2 / 1.1 s | 44.6 / 5.0 s | 14.2 / 1.2 s |
  | pico2 cdc_acm, picolibc module: clean | 28.1 s | 291.9 s | 28.7 s |

  (Footprint: memory private to the process. The stock loader's whole `bin/llvm` code is
  private; the new loader's, as a native program's, is shared and read on demand. Firmware
  builds without ccache; the stock loader's builds also ran lld through it.)
- A program written over in place got SIGKILLed on its next start (2026-11-20, `apelink -o` over
  an earlier output on /Volumes/Shared). The mapping succeeding was taken as proof that the
  attached signature is the file's, and on OpenZFS it isn't: tested with a native program
  (`../tmp/apesig/sigexp.c`), APFS drops a file's signatures when it is written (mapping then
  fails with EPERM and the loader signs again), OpenZFS keeps them, so the code maps under the old
  one and its pages fail validation; F_ADDSIGS with the right signature returns 0 and keeps the
  old one, until the kernel stops caching the file. `patches/cosmopolitan/0043`: the loader
  records the file it signed (inode, size, mtime in nanoseconds) in the xattr
  `com.cosmo.ape.sig` and, on file systems other than APFS and HFS+, maps from the file only if
  it is still that one; otherwise it copies. A file that the loader can't write the xattr to is
  copied on such file systems; so is one signed by the 0035 loader, until the kernel drops it.
  Tested with the prebuilt loader: rewritten in place on OpenZFS, killed before and runs now; on
  APFS no xattr, as before; a fresh `bin/llvm` copy on OpenZFS still maps (2.6 MB footprint).
  **Wrong premise, superseded by 0054** (2026-11-23): no file system drops signatures on a
  write. macOS keeps enforcing them while anything else has the file open, on APFS too; the
  difference here was Docker's file sharing holding files under `/Volumes/Shared`. See
  "Programs rebuilt in place were killed" below.
- Installing a new loader means replacing every copy that a lookup can reach first: the
  installer's `bin/ape` (shells, through `PATH`), and for programs that cosmo programs start
  (make, ninja, cmake: `execve()`'s fallback) `/usr/local/bin/ape`, then `$TMPDIR/.ape-1.10`, then
  `~/.ape-1.10`. On this Mac `$TMPDIR/.ape-1.10` was one the APE prologue had compiled from an
  APE's embedded `ape-m1.c` (`cc -w -O`, 38 KB, ad-hoc identifier `.ape-1.10.<pid>`), so the
  builds' compilers ran through that copy, not `~/.ape-1.10`; any 1.10 loader is taken as is.

## Threads under Rosetta (x86-64 programs on Apple silicon)
- Symptom: an x86-64 program that starts a thread, run on an arm64 Mac under Rosetta
  (`arch -x86_64 bin/ape-x86_64.macho prog.com`), never returns from `pthread_create()`: one
  core at 100%, SIGTERM ignored, only SIGKILL ends it. Release 66's own GCC-built programs do
  it, so it is the C library's, not the compiler's. Reproducer: `pthread_create()` of an empty
  function. Real Intel Macs are fine: the simulator's whole suite, with native_sim's pthreads,
  passes on `macos-15-intel` and `macos-26-intel` (47 of 47, run 44375419708).
- `--strace` stops after the new stack's `mprotect`; `--ftrace` after `__clone` →
  `sys_bsdthread_register`; `sample` shows the main thread inside that system call
  (`clone.c:201`) and Rosetta's exception server thread busy the whole time.
- Cause: `CloneXnu()` registers its thread entry with XNU's `bsdthread_register` and zeros for
  every other argument. Under Rosetta, that system call faults (SIGSEGV) unless its fourth
  argument points to a `pthread_registration_data`, which Apple's libpthread always passes;
  with one, it returns EINVAL (Rosetta has registered its own entry already). `pthread_create()`
  blocks all signals around `clone()`, and a fault while SIGSEGV is blocked makes Rosetta's
  exception server retry for ever: hence the spin and the ignored SIGTERM. Raw tests: the
  call alone kills the process with SIGSEGV; with all signals blocked first, it spins; with the
  registration data, a thread from `bsdthread_create(PTHREAD_START_CUSTOM)` still crashes the
  process, as Rosetta starts threads its own way.
- So cosmo can't create threads under Rosetta with XNU's raw interface. Apple silicon runs a
  fat APE's arm64 slice natively; only `arch -x86_64`, an x86-64-only APE, or the x86-64
  loader reach this. Upstream has no issue about threads under Rosetta; worth reporting.
- `patches/cosmopolitan/0030`: `CloneXnu()` asks `sysctl.proc_translated` once (through
  `sysctl()`'s name-to-OID lookup, `{0, 3}`: `sysctlbyname()` needs the arm64 loader's
  `__syslib`), and under Rosetta returns ENOTSUP without calling `bsdthread_register`.
  `pthread_create()` already unwinds a failed clone. Intel Macs answer 0, or ENOENT before
  macOS 11, and keep the old path. Tested with the patched `clone.c` compiled by release 66's
  GCC and linked before `libcosmo.a`: under Rosetta, `pthread_create()` returns 95 ("Not
  supported") at once; on Linux x86-64 (MiniPC) the thread runs and joins. Not tested on an
  Intel Mac: the simulator's `macos-*-intel` jobs will, with a release that has the patch.

## The pinned seed release
- Since 2026-11-21 the seed's LLVM builds only LLVM; every other tool compiles with the llvm
  job's output, over the seed's layout ("One pipeline: the seed builds LLVM").
- Decision (2026-11-20): no GCC or binutils of ours anymore. Until now the seed job built
  binutils 2.47 + GCC 16 (stage1) with cosmocc 4.0.2, for two reasons that are gone: the packages
  shipped them until the switch to LLVM (most of `patches/gcc` and `patches/binutils` were for
  shipping them: Windows paths, LTRANS quoting, gas section names, replaced `new`/`delete`, the
  `-fext-dce` miscompile), and they gave the tool jobs a current compiler with LTO and `libgcov`
  for PGO. Now:
  - `libc.sh` (the `libc` stage, one job per architecture) builds the libc in all its modes, the
    headers, the time zone data and cosmo's tools with cosmocc 4.0.2's GCC 14, the compiler that
    cosmopolitan master expects (it pins `.cosmocc/3.9.2`, also GCC 14.1, whose vendored
    intrinsics headers master has; `gcc16_intrinsics` is gone). The old seed's "tc0" step already
    built our patched libc this way, in the optlinux mode, on both architectures. Our GCC patches
    weren't needed for it: 0001 (`-fportcosmo`) is the portcosmo-14.1 branch that 4.0.2's GCC
    comes from, 0003 (x86-64 TLS helpers) is for LTO output, and the libc isn't built with LTO
    (`fixupobj` rewrites its TLS accesses). The former `tools/libc.sh` pseudo-tool is gone: one
    serial job builds all modes before the tool jobs start, simpler than splitting them, for a
    few minutes more.
  - The tool jobs (the `tool` stage) build with the clang of a pinned earlier release, the seed:
    `sources.txt`'s `seed-x86_64` and `seed-aarch64`, that release's native packages, by sha256.
    `lib.sh`'s `seed_toolchain` unpacks it, creates its aliases with its installer, assimilates
    its APE programs into ELF executables (posix_spawn(), as ninja and cmake use, has no shell
    fallback for an APE's script), and puts the libc job's libc, headers and tools in place of
    its own, with clang's intrinsics headers (`clang_intrinsics`, also in package.sh). The tool
    keys cover the seed's `sources.txt` line and the libc's key.
  - `ci.sh prune` always keeps the seed release (and checks, already in `plan`, that both lines
    pin one release): releases are the project's history, and the releases that were seeds are
    its checkpoints. Bumping the seed is rare: when a driver change (patches/llvm/0007: sysroot
    layout, header order, link flags) no longer fits the pinned clang, or to build with a faster
    compiler (ThinLTO, PGO, Propeller) once a release has one.
  - Recovery without any seed: any host C++ compiler builds our patched LLVM natively (as the
    first macOS tests did), and cosmocc 4.0.2 builds the libc; that clang then builds an APE seed.
  - Also gone: `patches/cosmopolitan/cosmocross.c` and `tests/compare-driver.sh` (clang's
    toolchain replaced that driver), `0004` (tlscc, which no package ships) and `0006` (upstream's
    `cosmocc` script, which `dist/fatcosmocc.c` replaces). `0001` and `0008` (libc++ under GCC)
    stay: GCC 14 still compiles the libc's `libcxx.a`.
  - Tested 2026-11-20 on arm64 only, in a container as CI runs it: the libc job, then every tool
    but llvm and picolibc, build and work (`CLANG-PORT.md`: per-tool status, checks, open items).
    The fixes it took follow. Not tested yet: amd64, llvm and picolibc with the seed, packaging.
- `seed_toolchain` takes the libc job's headers, libraries and programs, but not its `bin/`
  wrapper scripts and their links (upstream's `cosmocc`, `cosmocross`, `<arch>-unknown-cosmo-cc ->
  cosmocross`). Copied over the release, they replaced its installer's aliases to clang with
  scripts that run GCC, and every configure failed ("aarch64-linux-cosmo-gcc: not found").
  package.sh's merge keeps them out the same way, as the tool jobs' files win there.
- `-Wno-c++11-narrowing` in the tool jobs' `CXXFLAGS`: cosmo's errno, signal and poll constants
  are variables, and `pollfd pfd = { fd, POLLIN | POLLPRI, 0 }` (ninja) narrows one at run time,
  which GCC only warns about and clang refuses. Worth putting in 0007 for every cosmo C++ compile,
  with the `-E` fix of the next entry.
- The seed's clang driver (0007) includes `libc/integral/normalize.inc` under `-E`, `-M` and `-MM`
  too; upstream's `cosmocross` leaves `$PREDEF` out when its intent is `cpp`. `c.inc`'s typedefs
  then appear in preprocessor output that build systems read as text: gnulib's configure pastes
  `$CC -E` output into every compile command as warning flags (make failed with "syntax error near
  unexpected token `}'"), and dash's mkbuiltins made builtins of them. Until a seed has the fix
  in 0007 (no `-include normalize.inc` when the job only preprocesses), `seed_cpp_wrappers`
  makes the seed's `<arch>-unknown-cosmo-cc`/`-c++` wrapper scripts that preprocess with
  `-nostdlibinc` and the bundle's include directories given back (`-isystem`), and run clang
  under its own name from `libexec/cosmo-cpp/` otherwise. Scripts with `#!` are fine for
  posix_spawn(); only APEs needed assimilating.

## LLVM's PGO profile
- Decisions (2026-11-20, revised 2026-11-21): `tools/llvm.sh` builds with ThinLTO and IR PGO,
  one profile per architecture. The profile is an output of the pipeline like any other (since
  2026-11-21; before, a separate PGO pipeline uploaded it and `sources.txt` pinned it): "One
  pipeline: the seed builds LLVM" has the keys, the weak inputs and the checks.
- The profiles are trained in CI, in the pipeline of any push whose profile key isn't stored
  (`ci.sh plan`), per architecture: the instrumented LLVM (`llvm-instr`, `pgo.sh instr`: the
  llvm job with `LLVM_PGO_GENERATE`), stored in the build cache; then the workloads in parallel
  jobs (`train-<arch>: [<part>]`), each keeping only its counts, merged and weighted into one
  part (`<arch>/pgo/parts/<part>.profdata.xz`, an artifact kept for a day); then their merge into
  the profile (`profile-<arch>`, `pgo.sh profile`), stored in the build cache as the output
  `<arch>/pgo/profile`; then the llvm job builds with it. `pgo.sh train` runs the same steps one
  after another, outside CI. On the MiniPC (4 Intel N100 cores, at most 3 for this) the
  instrumented LLVM alone was going to take hours; on the runners the llvm job takes 76-88
  minutes (amd64) and 60 (arm64), and the workloads run side by side.
- The instrumented LLVM writes its counts to `/tmp/llvm-pgo-counts` (`-fprofile-generate=<dir>`:
  the directory is in the binary, and its key, so that only LLVM's processes write there, not,
  say, Python's instrumented interpreter during its own PGO build). Each workload starts with it
  empty. The merges use the seed release's `llvm-profdata` as it is (not instrumented, and of
  the LLVM that built the instrumented one, so of the counts' format), with one thread: the
  seed's libc may predate 0039/0040.
- Workload 1: the tool jobs but llvm (too slow instrumented; the suite covers clang's C++) and
  picolibc (it needs the llvm job's output), built from scratch with the instrumented LLVM as
  the seed toolchain's compiler (`COMPILER`), split round robin over 4 jobs (`tools-<n>`), at
  weight 1. Workload 2: the quercus suite's parts, one job each (below). `pgo.sh` pins the
  suite's commit and lists its parts; a suite whose `train.sh --parts` differs stops the job.
- The workload that weights the profile is the quercus training suite (its `train.sh`): clean
  builds of the airport simulator and its test applets, and of the router application for
  native_sim and the pico 2, weighted so that the code built most often in daily work dominates,
  not Zephyr's kernel nor the tool jobs' third-party sources. arm64 code generation is the hot
  path; x86-64 (cross builds) is cold; the pico boards are in between.
- Weights, not repetitions: a clean rebuild of the same sources makes the compiler do the same
  work, so one run's counts times a weight (`llvm-profdata merge -weighted-input`) stand in for
  that many runs. No weight is above 5, though: a phase that weighs 20 runs 4 times at 5, so that
  the small differences between runs (ThinLTO partitions, hash orders, addresses) reach the
  profile, not one run's paths scaled up. Code that no run executes is cold either way; a varied
  workload, not repetition, is what covers it. The totals are the first arm64 profile's
  repetitions (3 simulator builds, 20 of each router step, 30 world links). The suite's parts,
  one job each: `sim` (1 run x 3), `simlto`, `simnolto`, `pico`, `picolto` (a pristine build x 1,
  then 4 runs x 5 of the clean compile and of the clean compile with the relink), `world` (6 x 5,
  after an uncounted setup: the simulator and the router image), `pgo` (the firmware PGO
  workflow, x 1).
- File-local functions need the same source path in training and use. IR PGO names a `static`
  function, or one in an anonymous namespace, by the path of its source file as the compiler got
  it (`<path>;<name>`); a profile trained on sources elsewhere has no counts for them. The first
  arm64 profile was trained by `pgo-train.sh` (since replaced by `pgo.sh`) in its own output
  tree (`/o/pgo-train/src/llvm`), and is used at `<checkout>/o/src/llvm`: all 55,889 of its
  file-local functions, 32% of its 176,902, never apply (a test file trained in one directory and
  compiled in another: "no profile data available for function f"). Its arm64 gains (below)
  came without them. CI builds `llvm-instr` and `llvm` from the same `$O/src` in the same build
  directory (lib.sh: `$TOOL` names a variant's output, not its build directory), and
  `tools/llvm.sh` refuses a profile with file-local functions from other paths. The path is
  `$CI_PROJECT_DIR/o/src/llvm`: a renamed project or another runner layout needs a new
  training (bump `PROFILE_REV` in `pgo.sh`).
- The earlier profiles (`22.1.8-20261120`, `pgo-train.sh`; `22.1.8-20261120-96`, the PGO
  pipeline's first run) and that run's LLVMs (`llvm-pgo/22.1.8-20261120-96`) are the generic
  packages `llvm-profile` and `llvm-pgo`. Nothing uses them any more; `ci.sh prune` deletes only
  `cosmocc` and `build-cache` packages, so they stay until deleted by hand.
- The suite is its own repository, gitlab.tue.nl/20223853/quercus-train-suite (public since
  2026-11-20; `main` at `edeabfa` trained the first arm64 profile; `abbbccd` splits `train.sh`
  into weighted parts, one CI job each): the Quercus sources and their port commits, and
  `fetch.sh`, which adds Zephyr, its modules and the simulator's dependencies at pinned commits
  and SHA-256s, with q_sdk's patches. Fetched, it is identical, file for file, to the tree that
  trained the profile. A new run trains the same workload, not the same bytes.
- Checking that a build uses the profile: `-Wno-profile-instr-*` are clang's frontend-PGO
  warnings and say nothing about IR PGO. The IR profile's own diagnostics come from LLVM's
  `PGOInstrumentationUse` as `-Wbackend-plugin`: hash mismatches by default (but not those of
  comdat and weak functions, C++'s inline functions and templates, without
  `-mllvm -no-pgo-warn-mismatch-comdat-weak=false`, which the llvm job passes), and functions
  without counts with `-mllvm -pgo-warn-missing-function`. The llvm job's log ends with the number
  of functions whose hash mismatched (its full output is in `$B/llvm-build.log`, the job's log
  leaves IR PGO's warnings out). For the first pinned profile: 0 mismatches in
  ScalarEvolution.cpp, InstructionSimplify.cpp and ValueTracking.cpp; their 81-117 functions
  without counts are code the workload never ran (a file outside the profile warns, so the check
  works).
- Result (arm64, 2026-11-20): PGO+ThinLTO LLVM over ThinLTO alone, on the quercus builds, all
  three toolchains generating identical code: clean single-file compiles 15% faster
  (ScalarEvolution.cpp at -O2), the simulator's clean build 12-13%, the router's 18 objects
  9-12% (native macOS, where the spread is a few percent; the Docker numbers agree, noisier).
  With Python's spawns fixed (0041), the LTO links gain 3-5% too; 12% over all steps of the
  native benchmark. The front end is 20-23% faster. CLANG-PORT.md, "PGO LLVM: tests and
  benchmarks", has the method and the tables.
- C compiles with `-g` were the exception, as slow as with the seed's GCC-built LLVM: clang
  compiles `SourceManager::getFileIDLocal`'s binary search into conditional selects, so every
  probe waits for the previous probe's load, where GCC's branch lets the processor speculate.
  The table has an entry per macro expansion (1.24 million, 4.9 MB, for the router's act.c) and
  `-g` looks up a location per expression (132 million probes against 17 million without).
  `patches/llvm/0015` keeps it a branch (an empty asm statement in one arm): the debug
  information's IR generation took 283 ms instead of 487 (the seed's: 314), the whole `-g`
  compile 1.22 s instead of 1.45. Found with `sample` on the Mac and the CI's symbol tables; how
  in CLANG-PORT.md, "Why C with -g was slow".
- Context-sensitive PGO (a second instrumented round, after inlining) can come later, if it
  measurably beats IR PGO on that workload. BOLT doesn't work on APEs ("BOLT on an APE");
  Propeller is x86-64 only for us (it needs LBR; Apple's cores have no branch records).

## One pipeline: the seed builds LLVM (2026-11-21)
- Decision: one pipeline. Every push plans the whole chain, per architecture `libc` ->
  [`llvm-instr` -> `train-*` -> `profile`] -> `llvm` -> the other tools -> packages -> release,
  and each step runs only when its output's key isn't stored (`ci.sh`). The separate PGO
  pipeline (`PIPELINE=pgo`) and the `sources.txt` pins of profiles and LLVMs are gone. Most
  pushes change neither the profile's inputs nor LLVM's, and build neither.
- The seed release's LLVM builds LLVM: the instrumented one and the optimized one, so the
  profile's instrumentation and its use run the same compiler's passes (IR PGO hashes each
  function after the builder's pre-inliner), and the seed's `llvm-profdata` reads the counts.
  Every other tool, picolibc and the packages' compiler is the `llvm` job's output
  (`seed_toolchain` with `COMPILER`: its `bin/llvm`, clang headers and runtimes over the seed's
  layout). The seed is the pinned stage 0, as Rust's and Go's bootstrap compilers are: bump it
  after a release that changes LLVM or carries a libc fix that LLVM needs, which is also how
  libc fixes reach the compiler that builds LLVM.
- Keys, all computed from the repository at plan time:

  | output | key | not in it |
  |---|---|---|
  | `llvm-instr` | `lib.sh`, `tools/llvm.sh`, the llvm, zlib, zstd and seed pins and patches, the libc | |
  | profile | `pgo.sh` (the workload, `PROFILE_REV`), the seed pin; weak: LLVM's sources, patches and `tools/llvm.sh` | `lib.sh`, the libc, the tools' sources (incidental to the training) |
  | `llvm` | as `llvm-instr`, and the profile's key; weak: the libc | |
  | each tool | as before, and the `llvm` key in place of the seed's LLVM | |

  An output with a weak input has the key `<hard>-<weak>` (lib.sh, `job`), so that the plan can
  find a stored one that differs from it in the weak inputs alone. `PROFILE_REV` (`pgo.sh`)
  trains again with nothing else changed.
- Weak inputs: where `llvm` or the profile isn't stored, the plan takes the newest stored one
  with the same hard part (it lists `build-cache`'s versions):
  - on a branch other than the default one, always: the branch's LLVM lags its libc, and its
    profile lags LLVM's sources. A burst of libc patches, or of LLVM patches under debugging, on
    a branch rebuilds the tools (and LLVM for LLVM patches), not the training, and asks for
    nothing. Branches don't publish.
  - on the default branch, only where a maintainer vouched for it, with the push option
    `ci.variable="VOUCH=llvm"` (or `profile`, or `llvm,profile`): the plan stores
    `build-cache/<key>/<output>.vouch` (the key it stands for, who, which pipeline and commit,
    when), which later plans follow; delete it to undo. Without one it rebuilds, and its log names
    the push option that would have saved that.
  - with `NO_VOUCH=1`, never: every input counts.

  The plan hands its choices to every job (`RESOLVED`), the release notes list them, and a
  release without any is clean.
- A package job replaces a stored copy of its package, with a build warning. A package names the
  pipeline that built it (BUILD_INFO), and the plan builds all three packages again when one is
  missing, but `store` used to keep any stored output, which is right only where the key fixes
  the contents. Pipeline #102 stored the fat package and failed in the native ones; #104 built
  all three, kept #102's fat package, and its release stopped: the packages named releases -102
  and -104. Now `store` deletes the stored package (the job token may delete packages, as prune
  does) and uploads its own, and the release job warns where the packages still name different
  releases (left from before this, or two pipelines at once) and takes the fat package's name.
  A warning (`warn`) lets the job go on and end with exit status 3, which the package and
  release jobs allow, so GitLab shows them as passed with warnings.
- Release notes are for people. The release description (also each package's BUILD_INFO;
  `ci.sh`, `notes`) is read by end users first: short, friendly, nothing to decode. Data for tools
  (build cache keys, full hashes, IR PGO mismatch counts and names) belongs in the build logs,
  which stay visible. The little that tools read back from a release, the build cache keys that
  `prune` keeps and the LLVM sources hash that `tools/llvm.sh` (`seed_sources`) reads from a
  seed's BUILD_INFO, is in an HTML comment at the end, which GitLab doesn't show, in the line
  formats those tools already parse. Hashes in the text are their first 8 hex digits. The text:
  the commit and pipeline, the tool versions (LLVM's as "22.1.8 (build <hash>)", the hash of its
  sources, patches and recipe, `llvm_sources`), then, only where there are any, the vouches (each with what it reused for what, its `VOUCH_MESSAGE`, who and
  when, and for a profile the verdict: ✅ 0 functions changed since training, ⚠️ N functions
  changed since training, ❔ nothing to compare with) and the checks that the release waited
  for. A vouch needs `VOUCH_MESSAGE` (the plan stops without one): it is the vouch's commit
  message.
- Vouches for the profile check themselves. Each llvm job stores the functions whose IR PGO hash
  mismatched (they get no counts; `tools/llvm.sh`) beside its output, as
  `<arch>-tools-llvm.mismatches`, and, when it used the profile's own key, beside the profile too,
  as its reference (`<arch>-pgo-profile.mismatches`, the first such build's). With a profile that
  resolve took, the llvm job compares the two lists by name, not their lengths (`pgo_verdict`):
  ✅ when there are no newly changed functions since the training (each mismatch now also
  mismatched in the reference build), ⚠️ with their number otherwise (the job's log lists the
  first 20), which for a
  vouch is a build warning (the job ends with exit status 3, allowed: it shows as failed with a
  warning, and the pipeline goes on); a branch's lag only logs it. Without either list the vouch
  is "unverified". The release notes give each such profile its verdict. Strict on purpose: a
  vouch across an LLVM source change loses the counts of the functions it changed, and the notes
  say how many. The profiles that 2026.11.21-110 vouched for have no reference (their own builds,
  in pipeline #102, predate this): 175 and 174 mismatches then and with the new seed, by the logs.
- The plan's job variables (`RESOLVED`, `CHECKS`, `BUILDER`) are kept out of the builds'
  environment (`ci.sh` unexports them at its top; `BUILDER` stays exported when it is `boot`,
  because `lib.sh` reads it). The first default-branch pipeline with them (#98) failed both libc
  jobs on their first compile with `compile.ape: Arg list too long`. GNU make exports a variable
  that it found in its environment, also when the Makefile then defines it. Cosmopolitan's
  Makefile defines `CHECKS` as every check target, 223 KB (measured with the pinned sources). That
  is over Linux's 128 KiB limit for one argument or environment string (`MAX_ARG_STRLEN`), so
  every `execve()` failed with E2BIG. macOS has no such limit, so the bug doesn't show there.
- The `pico` parts' failure in pipeline #100 (the instrumented LLVM's `lib/clang-runtimes` had
  no picolibc) had a workaround in `ci.sh train` until picolibc moved into the LLVM build
  ("picolibc for the pico boards").
- Checks, which build `llvm` again from the same inputs, compare every file and store nothing:
  `FORCE=llvm` with the seed (reproducibility), `FORCE=selfcheck` with the `llvm` output itself
  as the compiler: a compiler that reproduces itself bit for bit, which a miscompile or
  nondeterminism in it would break. The self-check is sound only when the seed was built from
  the same LLVM sources, patches and recipe (`llvm_sources`, in every release's notes since this
  change): it stops with "bump the seed first" otherwise. A `NO_VOUCH=1` pipeline of the default
  branch runs it, and the release waits for it. A check implies `NO_VOUCH=1`. The release notes
  name the checks only when that pipeline built the packages (they are BUILD_INFO): run
  `NO_VOUCH=1` with a change that rebuilds them, such as the seed bump.
- Bootstrap, only when forced (`FORCE=boot`): Debian trixie's own `clang-19`/`lld-19` (no extra
  repository or key; LLVM 22 needs Clang 5 or later) build our LLVM as a native glibc program
  (`llvm-boot`, with clang's headers from our sources), which then builds that pipeline's
  `llvm-instr` and `llvm` instead of the seed's (its key is in theirs, so the profile is trained
  again). Pin that pipeline's release as the seed, and the chain is self-hosting again. Nothing
  bootstraps by deleting anything: prune always keeps the seed.
- The seed's lld is the one in 2026.11.19-90, linked before 0039, 0040 and 0044: it crashes now
  and then in threaded links and fails ~0.6% of renames with EFAULT ("lld's intermittent
  crashes", "lld's 'Invalid memory address'"). A crash in a configure probe only turns a
  feature off. `tools/llvm.sh` therefore fails when a configure log (zlib's, LLVM's and
  compiler-rt's `CMakeConfigureLog.yaml`) shows a crash (LLVM's crash handler, a linker that
  "failed due to signal", "Segmentation fault", "Invalid memory address"), so a silently
  misconfigured LLVM is never stored; a crash in a compile or a link fails the build anyway.
  The check stays for any future seed. The tools are compiled by the `llvm` output, whose
  libc is the pipeline's. The first release built this way becomes the seed (see the migration
  below), after which the builder's lld has the fixes too: since 2026-11-21 the seed is
  2026.11.21-102, since 2026-11-23 2026.11.23-132.
- The libc in the shipped `bin/llvm` may lag the release's on a vouch (accepted: libc fixes that
  matter to LLVM are rare, and the notes say so); on the default branch the default is a rebuild.
  `llvm_config` sets `LLVM_APPEND_VC_REV=OFF`: the sources sit inside this checkout, whose commit
  would otherwise be in clang's version wherever git is on the PATH.
- Traceability: each release's notes (and every package's BUILD_INFO) name the LLVM sources'
  hash, the builder (the seed release, or the bootstrap), the build cache keys of each
  architecture's `llvm` and profile, any lag or vouch, and the checks that ran. `ci.sh prune`
  keeps every key that a kept release's notes name, besides the current keys, the keys that a
  vouch stands for, and anything younger than 3 days; the instrumented LLVM goes 3 days after
  its last use. The training's parts are compressed artifacts kept for a day, and are also
  stored (about 6.5 MB each, 11 per architecture) as `build-cache/parts-<profile key>`, which
  prune deletes after 3 days like the instrumented LLVM. A pipeline that fails during the training
  (#100: two parts of 22) then trains only the missing parts in the next one, and skips the
  instrumented LLVM if none is missing; the profile job fetches the stored parts that no job of
  its own pipeline made.
- Cost, per architecture: the llvm job 54-88 minutes, the instrumented LLVM 55-80, the training
  about 110 runner-minutes (11 jobs, 2-30 minutes each). A libc change on the default branch
  costs one LLVM build per architecture (or a vouch), on a branch none; a change of LLVM's
  sources costs one LLVM build per push on a branch, and the training plus one LLVM build when it
  reaches the default branch; a seed bump the same. Stored: about 40 MB per `llvm` output and
  6 MB per profile.
- Migration (2026-11-21, branch `unified-pipeline`): the first pipelines bootstrap nothing; the
  seed builds LLVM with the crash check. Once the default branch has published a release built
  this way (its LLVM linked against the libc with 0039, 0040 and 0044, and its notes naming
  `llvm_sources`), bump the seed to it, pushed with `NO_VOUCH=1`: that pipeline trains again (the
  seed is in the profile's key), rebuilds LLVM with the new seed, self-checks it, and publishes a
  clean release that says so. Before relying on `FORCE=boot`, run it once on a branch and
  cancel the pipeline once its boot jobs pass.
  Done otherwise (2026-11-21): the seed is 2026.11.21-102, the first release built this way,
  and the profile was not trained again. The old seed (2026.11.19-90) and the new one are LLVM
  22.1.8 whose sources differ only in clang's front end (patches/llvm/0001, the file ID lookup),
  beside their build configuration: none of it is in the passes after which IR PGO hashes each
  function. A maintainer's vouch file per architecture (`build-cache/<new profile key>/<arch>-
  pgo-profile.vouch`, which the plan follows whatever key it names) took the stored profiles, and
  the llvm jobs' hash mismatch counts ("IR PGO: N functions changed since the training") check
  that against those of pipeline #102. The self-check waits for the next seed bump: moving
  picolibc into `tools/llvm.sh` changed `llvm_sources` since 2026.11.21-102.
  Bumped again (2026-11-23) to 2026.11.23-132, for its fixes and to stop prune keeping -102's
  packages (amd64 155 MB, arm64 146 MB; -132's are 90 and 83 MB). Pushed with `NO_VOUCH=1`:
  the seed is a hard input of `llvm-instr`, the profile and `llvm` alike, so no `VOUCH` can take
  a stored one (only hand-made vouch files under the new keys could). That pipeline trains
  again, rebuilds LLVM with -132's, and runs the first self-check: -132's `llvm_sources`
  (`06001988`) is the repository's.

## lld's intermittent crashes: two libc races (2026-11-20)
- The seed's lld, and every lld that our pipeline links, crashed with SIGSEGV now and then: twice in
  about 40 tool builds, then 15 times in three tools' configure link probes with the instrumented
  LLVM (each turned a configure answer wrong: findutils lost `opendir`). Reproduced with a
  configure-sized ThinLTO link, 8 at a time: 20 of 480 crashed. Cores read with gdb in the
  container (`set osabi GNU/Linux` first: cosmo ELFs don't say Linux, and gdb then fails on the
  core). Two Cosmopolitan Libc bugs, upstream at our pin:
  - `patches/cosmopolitan/0039`: `pthread_mutex_unlock()` stored the nsync fast path in
    `mutex->_unlock` after `nsync_mu_unlock()` had released the mutex. LLVM's parallel task
    groups wait on a mutex and a condition variable on the stack: the waiter woke, destroyed them
    and called on, and the worker's late store landed on a saved register (x21) of its next
    frames, which a later `std::mutex` destructor then used as `this`
    (`&pthread_mutex_unlock_nsync`). 1 of 480 crashed after it.
  - `patches/cosmopolitan/0040`: thread stacks were mapped one `MAP_GROWSDOWN` page deep
    (`slackmap()`), the rest only reserved in cosmo's memory tracker. Mappings that bypass the
    tracker (dlmalloc's rseq slabs: `__sys_mmap(0, ...)`) landed in that range, within the kernel's
    1 MiB stack guard gap, and the stack then couldn't grow: workers crashed a few pages deep, in
    function prologues. Every stack is now one plain mapping (Linux commits only touched pages).
    0 of 2,880 links crashed with both (lld relinked against the fixed libc).
  - 0034's 8 MiB default stays; its "Linux maps a stack to grow on demand" now means the kernel's
    lazy commit of a plain mapping, not MAP_GROWSDOWN.

## lld's "Invalid memory address": mremap()'s late unmark (2026-11-21)
- Found testing the PGO pipeline's first amd64 LLVM (`llvm-pgo/22.1.8-20261120-96`) on the
  MiniPC: the simulator's ctest failed `applet.conveyor.timeout` once, lld reporting "failed to
  write output '.../world.exe.dbg': Invalid memory address". Intermittent: 3 of 510 applet world
  links, 11 of 680 under strace, none with cosmo's own `--strace` in lld. strace showed no
  system call failing with EFAULT, so the libc raised it itself.
- The cause: `kisdangerous()` answers from a lock-free bitmap of the pages the memory manager
  knows to be mapped, and the wrappers that check their pointers with it (rename(), open(),
  read(), write(), ...) raise EFAULT for anything else, without making the call. `munmap()`
  clears an interval's bits under the lock before the kernel frees it; `cosmo_mremap()` cleared
  the old interval's bits after mremap() returned, unlocked. By then the kernel may have given
  those pages to another thread, which marked them alive (mmap() marks after its call, and so do
  dlmalloc's rseq slabs, mapped with `__sys_mmap()` for allocations under 256 bytes); the late
  unmark erased its bits, and the live memory stayed "dangerous" for good. lld's output name
  (`TempFile`'s `std::string`, passed to rename() as it is by `toNullTerminatedStringRef`) is
  such a small allocation, and lld grows a buffer with realloc(), which dlmalloc does with a
  moving mremap() (one per world link, strace).
- `patches/cosmopolitan/0044` clears the old interval before the system call, marks the result
  after it, and restores the old bits if mremap() fails (an in-place shrink also stops leaving its
  freed tail marked). Reproducer (`../tmp/minipc/efault/mremaprace.c`): one thread grows blocks
  with realloc() while two rename() small allocations, expecting ENOENT; under strace (which
  widens the window) 6470 EFAULTs in 8 two-second rounds before, 0 after; alternated, 125/1252/321
  against 0/0/0. Without strace the window is too narrow to hit in 20 seconds. Every other
  unmark either precedes the free or concerns the caller's own memory.
- Not the vDSO arithmetic in `__get_main_stack()` (`bot += vdso + pagesz * 2` should be `bot =`):
  that branch needs the vDSO between the stack's bottom and argv, and the kernel maps it far below
  the stack; a rename() of stack buffers at the top and 2 MiB deeper got ENOENT in 5000 of 5000
  runs. A bug, but not this one: had it run, the stack's registered interval would have been
  nonsense and every stack buffer "unmapped" to kisdangerous(). `patches/cosmopolitan/0045`
  fixes the assignment; untested, as no host we have maps the vDSO there.
- The profiles trained by that pipeline don't depend on the libc; its two `llvm-pgo` builds do:
  they were linked before 0044.

## macOS: what the native benchmark found (2026-11-20)
- Python's subprocesses cost 140 ms each to start on macOS (2 ms with Apple's python3): one
  no-op `qbuild sim` spent 4.0 of its 5.85 s starting 29, which is why the router's relinks
  took 6 s on the Mac and under 2 s in Docker. CPython's child (patches/python/0002) calls the
  libc's `closefrom()`, which on XNU (no closefrom or close_range system call) closed every number
  below `RLIMIT_NOFILE`: 1048576 in a login shell here. `patches/cosmopolitan/0041` lists
  `/dev/fd` instead, as Apple's libc does, with system calls and a stack buffer (a vfork() child
  calls it); zip files' descriptors hold a kernel descriptor too, so they are listed as well.
  Tested on the M1 (`../tmp/closefrom/`): `closefrom(6)` in a forked child with descriptors 5, 7,
  900 and 20000 open takes 137.5 ms before, under 1 ms after, and leaves only 5 (also on Linux,
  which uses close_range); 500 rounds without a miss. The python job rebuilt with it (its PGO
  workload: 9,370 tests, the 3 known failures): 2.3 ms per subprocess, a no-op `qbuild sim`
  1.5 s instead of 5.7-8.1 s, a native_sim LTO relink 3.8-4.4 s instead of 7.9-12.9 s.
  (XNU caps descriptors at `kern.maxfilesperproc`, 61440 here, whatever `RLIMIT_NOFILE` says.)
- The coreutils' `cp -a` and `touch -h` failed on a symlink on macOS, on APFS and ZFS alike:
  `utimensat(AT_FDCWD, path, ts, AT_SYMLINK_NOFOLLOW)` returned EINVAL ("preserving times for
  ...: Invalid argument"). XNU has no utimensat() system call; cosmo emulated it with utimes()
  and futimes(), so any flag gave EINVAL and any dirfd ENOTSUP. Patch 0042 does what Apple's
  libc does (read from its disassembly): setattrlistat() and fsetattrlist() with FSOPT_NOFOLLOW,
  and the private FSOPT_UTIMES_NULL (0x400) when both times are now, so that write access
  suffices as for `utimes(path, 0)`. Nanoseconds are kept too. Tested on the M1 with
  `../tmp/utimensat/test/utimensat_test.c` and `perm_test.c`, linked with the patched
  utimens.o, utimensat-xnu.o and syscall stubs (`cosmocc` with `.aarch64/` objects): arm64
  natively and x86_64 under Rosetta, on /tmp (APFS) and /Volumes/Shared (ZFS), 13 failures
  before and none after; on /dev/null, NULL times now succeed and explicit times fail with
  EACCES, as with Apple's libc. The same tests in the arm64 Linux container give the same
  results before and after. Not yet tested: the coreutils relinked against a rebuilt libc.
- The seed release (2026.11.19-90) as installed lacks what the pipeline overlays in
  `seed_toolchain`: 0038's `__WCHAR_MIN__` (Zephyr's cbprintf fails to compile), and the `-E`
  wrappers (`seed_cpp_wrappers`; a preprocessed linker script gets normalize.inc's typedefs). The
  benchmark's macOS trees got both; the next release has 0038. Whether the newly built driver
  still needs the wrappers (patches/llvm/0007) is untested.
- Open: the toolchain's `find` (bfs) fails `-exec touch {} +` with "Exec format error": macOS
  can't execve() an APE, shells and execvp() retry through /bin/sh and cosmo's execve() has its
  fallback, but the path bfs spawns through doesn't. Seen once; not yet investigated.

## Uncompressed debug information (2026-11-21)
- Measured on release 2026.11.21-110 (`../tmp/size-audit/`): the libc (`libcosmo.a` and
  `libcxx.a`, both targets, 6 modes) was 531 MB unpacked and about 70 MB of each archive's xz
  stream, 215 MB (fat), 155 MB (amd64) and 146 MB (arm64). Stripping the debug information
  left 22 MB: debug information was about 48 MB of every archive, all of it in the default and
  dbg modes.
- Most of that is DWARF that is already compressed: cosmocc 4.0.2's GCC compresses debug sections
  by default (`SHF_COMPRESSED`, zlib per section; clang doesn't), and xz can't shrink zlib's
  output. The relocations of those sections are not compressed, and xz shrinks them well.
  `-gz=none` keeps them uncompressed (tested: GCC 14's `-g -c` gives `.debug_info` flag `C`
  without it, none with it, on both targets). With `llvm-objcopy --decompress-debug-sections`
  on the release's libraries, the libc's share of the archive was 55 MB instead of 70 (80 MB
  more unpacked, which a compressing file system wins back).
- `lib.sh` passes `-gz=none` (`GZFLAGS`) to cosmopolitan's build (`cosmo`, `CCFLAGS`, which its
  make uses for .c, .cc and .S files) and to every tool build (`TOOLFLAGS`). The tools ship no
  DWARF (apelink keeps only the loadable segments, the zip and the symbol tables), and clang
  doesn't compress, so for them it only keeps that explicit. The one file cosmopolitan
  assembles with `as` directly, `libc/empty.s`, is empty.
- No dbg mode: nothing used it. In the training suite (quercus-train-suite) and in this
  pipeline, the default mode builds the simulator, its tests, the native_sim builds and every
  tool, and the tiny mode the simulator's world link (`qsim.py`, `-mtiny`) and
  `tests/driver.sh`; sanitizer builds of the simulator need the host compiler. sysv, optlinux
  and tinylinux aren't used either, but they share most of their code with the default and tiny
  modes and cost only about 6 MB together. dbg cost about 33 MB. clang's `-mdbg` only chooses
  the library directory (patches/llvm/0007), and the link takes the mode's linker script and
  crt.o from there by path, so without `lib/dbg` it failed. 0007 now falls back to `lib/` for a
  mode that the bundle lacks, and warns: "'dbg' libc not found in '<lib>', falling back to the
  default libc" (`-Wno-cosmo-library-mode`). All modes but dbg, uncompressed: 30 MB of each archive instead
  of 70.
- The simulator's crash reports read DWARF (libbacktrace, `<exe>.dbg`), but only the
  application's own: its crash tests run in the world, linked `-mtiny`, which has no libc DWARF
  at all.

## Zip assets stored uncompressed (2026-11-21)
- The programs' zip assets were DEFLATE-compressed, each on its own: apelink's symbol tables
  (`.symtab.<arch>`), the libc's time zone data and `.cosmo` (zipobj), Python's library
  (`package.sh`). xz can't compress DEFLATE's output any further, nor see that the ~30 copies of
  the time zone data are the same. Release 2026.11.21-110: the symbol tables were 22.6 MB of the
  fat archive as deflated assets and 9.5 MB as xz'd raw tables (`symtabs.tar.xz`); the time zone
  data 5.7 MB and Python's library 10.4 MB deflated.
- `apelink -0` (patches/cosmopolitan/0046) stores them: the symbol table raw, and each deflated
  asset of the inputs inflated (checked against its size and crc) before the duplicate check, so
  the two slices' identical assets still become one. `package.sh` and `dist/bundle.sh` pass it,
  and Python's library zip is `ZIP_STORED`. Programs that users build are as before: the drivers
  don't pass it, and nothing changes the libc's zipobj. The zip file system maps a stored asset
  in place (`__zipos_load`), with nothing to inflate.
- Tested on coreutils' aarch64 slice (`../tmp/apelink0/`): all 621 assets stored, every crc
  right; `TZ=Europe/Amsterdam date -d @0` gives CET from the stored time zone data, `--ftrace`
  names functions from the stored symbol table. 2.37 MB -> 2.87 MB on disk, 932 KB -> 851 KB
  xz'd alone. Python with its library stored (2,579 entries, 44.7 MB instead of 21.7 MB on disk)
  passes `tests/python.sh`.
- The installer program `cosmocc-env.exe` is linked by the fat driver, which doesn't pass `-0`: its
  assets stay deflated (about 0.3 MB).

## Multicall programs (2026-11-21)
- cmake, ctest and cpack were three programs over nearly the same code (CTestLib and CPackLib
  build on CMakeLib, each linked whole): 109 MB in the fat package, about 20 MB of its xz stream
  (they're neighbours in the tar, so xz already shared some). patches/cmake/0004 adds
  `CMake_MULTICALL`: one cmake, whose main() runs ctest's or cpack's when its name (without a
  directory, `.exe` or `.com`) is ctest or cpack. `tools/cmake.sh` links ctest and cpack to it,
  which become aliases (`layout.sh`). FindCMakeResources() takes the running program's
  directory, where all three names are.
- git already is one program for its built-ins; the dozen programs beside it each linked most of
  libgit (the curl ones curl and TLS too): 72 MB in `libexec/git-core` of the fat package, and
  `bin/git`, `bin/scalar` and `bin/git-shell` were copies of `libexec/git-core`'s, more than
  xz's window apart (4.6 MB of the fat archive). patches/git/0002 adds `MULTICALL`: each
  program's object is compiled with its cmd_main() renamed (`-Dcmd_main=<program>_main`, per
  object), `multicall.c` runs the one that the file name names and git's own otherwise, and the
  programs are links to git. `tools/git.sh` makes `bin/`'s copies links to
  `libexec/git-core/git`. RUNTIME_PREFIX strips `bin` or `libexec/git-core` alike.

## Release compression (2026-11-21)
- Measured natively on the M1 (`../tmp/compress-bench/`, `bench.sh`), on a fat tar that applies
  this round's changes by hand to release 2026.11.21-110 (`scripts/emulate.sh`: no dbg libc, its
  debug sections uncompressed, every zip asset stored, one cmake and one git, Python's dead zip
  gone; 967 MB). It predicted release 2026.11.21-120's fat archive within 0.8% (138.2 MB against
  139.3 MB, with -120's settings). At most 4 threads, as the runners have. One run each.

  | settings | MB | compress | compress RAM | decompress | decompress RAM |
  |---|---|---|---|---|---|
  | xz 9e, 64 MiB, 192 MiB blocks, -T4 (-120's) | 138.2 | 156 s | 2.7 GB | 2.7 s | 1.4 GB |
  | xz 9e, 64 MiB, 384 MiB blocks, -T4 | 136.6 | 168 s | 2.6 GB | 4.0 s | 1.3 GB |
  | xz 9e, 64 MiB, -T1 | 134.3 | 352 s | 0.7 GB | 7.7 s | 66 MB |
  | xz 9e, 128 MiB, 384 MiB blocks, -T3 | 133.6 | 212 s | 3.2 GB | 3.6 s | 1.5 GB |
  | xz 9e, 128 MiB, 512 MiB blocks, -T2 | 129.7 | 233 s | 2.9 GB | 4.9 s | 1.3 GB |
  | **xz 9, 256 MiB, -T1 (now)** | **127.4** | **304 s** | **2.7 GB** | **7.8 s** | **264 MB** |
  | xz 9e, 256 MiB, -T1 | 126.0 | 393 s | 2.6 GB | 7.4 s | 264 MB |
  | zstd 19 --long=27, -T4 | 145.8 | 90 s | 1.0 GB | 0.7 s | 136 MB |
  | zstd 22 --long=27, -T4 | 142.5 | 214 s | 2.0 GB | 0.8 s | 136 MB |
  | zstd 19, -T4 | 184.8 | 90 s | 0.6 GB | 0.8 s | 13 MB |

- The limits: under 6 GB to compress, 2 GB to decompress, at most about twice -120's compression
  time. The dictionary decides: 256 MiB reaches the repeats between programs and between the
  libc's modes, which 64 MiB (and -T0's 192 MiB blocks, each with an empty dictionary) miss. 9e
  with it took 2.5x; 9, 1.95x. Two threads with 192 or 256 MiB don't fit in 6 GB: xz dropped to
  one under `--memlimit-compress=6GiB` (wall time = CPU time, 2.7 GB peak). One block also
  decompresses on one thread, in 264 MB.
- On the old contents (release -110: deflated assets, compressed DWARF) zstd 19 --long=27 was
  2% smaller than xz -T0 and won everywhere; on the new ones xz is 5.5% smaller: raw DWARF and
  stored assets suit LZMA, and the BCJ filters help with the code. zstd unpacks 4-10x faster.
  --long=27 is zstd's default decoder limit (128 MiB); a larger window needs `--long=N` or
  `--memory` on every decompressor, plain `tar -x` included.
- No `--memlimit-compress`: with one thread it can only shrink the dictionary, which would make
  the archive depend on the runner's memory. The same runners link LLVM with ThinLTO.

## What the simulator's port to 122 needed (2026-11-22)
- The airport simulator (q_simulator_rewritten, branch cosmocc-clang; its NOTES.md) moved to
  release 122 with no Zephyr patch: stock Zephyr's `host/llvm` with the bundle's clang. What it
  still carried for the toolchain, and the fixes here:
  - arm64 `.exe`/`.com` outputs were stripped ELF, which macOS can't start: the simulator ran
    apelink itself after every link. 0007 now runs `apelink -l ape-aarch64.elf -M ape-m1.c` for
    them, as the fat cosmocc does (the Linux-only modes keep the stripped ELF). x86-64 outputs
    were APEs already.
  - `--coverage` failed to link (`llvm_gcda_*` undefined): 0007 asked only `needsProfileRT()`,
    which upstream keeps apart from `needsGCovInstrumentation()` (Linux's toolchain asks both).
    Linked, the programs then crashed at start: the GCOV pass registers `__llvm_gcov_init` at
    constructor priority 0, before the libc's malloc is set up (the same trap as 0003's C++
    initializers). 0017 uses GCC's priority, 100, for the cosmo triple. Now the program writes its
    .gcda and `llvm-cov gcov` reads it (tests/driver.sh).
  - apelink stopped on every arm64 `-mtiny` program ("zip eocd not found ... even though a .zip
    section exists"): the linker scripts always emit `.zip`, empty in tiny mode. 0048 ignores an
    empty one. The fat cosmocc had the same bug in tiny mode; 0007's arm64 APEs made it common.
  - `-pthread` at a link warned "argument unused": 0007 claims it.
  - No coverage reports: 0016 builds llvm-cov into the multicall program (source-based reports,
    and `llvm-cov gcov`), shipped as `bin/llvm-cov`. Its first run aborted: "Option
    'debug-file-directory' registered more than once": llvm-profdata (0010) declared that one
    option globally, unlike its others, which belong to subcommands; 0010 now scopes it to merge,
    the only subcommand that reads it. package.sh's smoke test makes a source-based coverage
    report.
  - CMake (and every program) saw `arm64` on Apple silicon from uname(), which Zephyr's posix arch
    takes for 32-bit Arm: cosmopolitan 0047 reports `aarch64`, as Linux does. Python's
    `platform.machine()` changes with it on macOS. CMake's CMAKE_HOST_SYSTEM_PROCESSOR comes
    from the first `uname` program on PATH, not from its own uname(): the bundle's coreutils,
    once activated. With coreutils and cmake rebuilt on the libc (container, COMPILER= for the
    seed's clang, as tools/llvm here has no key), CMake says "Darwin aarch64"; macOS's own
    /usr/bin/uname still says arm64 to an unactivated shell.
- tests/driver.sh's check() ran pecheck on every output that starts with "MZ": an arm64 APE does
  too, and has no PE image. Only x86_64 outputs are checked now, as its header said.
- Tested on macOS arm64 (2026-11-22): a native build of LLVM with 0001-0017 (o/host-llvm), in a
  copy of release 122 with the new libc's aarch64 libraries and apelink (container libc job,
  attempt 11); the APE helpers that the native clang spawns (fixupobj, zipcopy, apelink, pecheck)
  started through `bin/ape` by shell wrappers, since macOS's posix_spawn can't start an APE. All
  27 driver.sh checks pass, except that the plain-ELF outputs aren't run (next item); a program
  on the new libc prints `Darwin aarch64`. The 17 patch files, applied to 22.1.8 in a scratch
  index, give exactly the tested tree. The airport simulator's whole suite (47/47) passes on
  this toolchain with its apelink and NATIVE_TARGET_HOST code removed. The native test LLVM has
  no zlib, so it can't read 122's compressed raw profiles; the shipped LLVM has zlib. Not tested: x86_64 (needs a Linux or Rosetta run of
  this LLVM), the fat cosmocc's tiny mode.
- OPEN, found here, also in release 122: an arm64 ELF that ld.lld writes (not .com/.exe) is
  SIGKILLed (status 137, no log line) when `bin/ape` starts it in place on macOS; any copy of
  the same bytes (cp, cat, the libc's cp) runs. Not lld's mmap output (`--no-mmap-output-file`
  too), not fixupobj, not the rename. driver.sh runs ELF outputs only on Linux, so CI never saw
  it; APE outputs are new files from apelink or objcopy and run.
- Not changed: `-x c -E` of a linker script gets normalize.inc's typedefs (the simulator passes
  `-nostdinc`, which is right for a linker script anyway). `-E` must keep it: C preprocessed on
  its own must see the same macros and types as when it's compiled.

## Python crashed at start on macOS x86-64 and Windows (2026-11-23)

- Found with the simulator's CI on release 124: `west init` (bin/python) segfaulted on the
  macos-15-intel and macos-26-intel runners, and exited 0xC0000005 on all four Windows runners
  (silently, as exit 1, in cmd). Release 64 (GCC) passed there. Linux x86-64 and arm64 were fine.
- Cause: CPython's mimalloc takes its thread id from `__builtin_thread_pointer()` (prim.h: no
  `__GLIBC__` or `__APPLE__` under cosmo, clang >= 14 on x86-64, so MI_USE_BUILTIN_THREAD_POINTER).
  clang lowered llvm.thread.pointer to a raw `movq %fs:0` for every ELF target; patches/llvm/0006
  only sent TLS variable accesses through `__get_tls_<reg>`. Off Linux, %fs isn't the thread
  pointer: the first malloc, in mimalloc's `mi_process_attach` -> `mi_heap_main_init`
  constructor, faulted (`--ftrace` on the runner and under Rosetta). GCC's raw %fs reads went
  through fixupobj's rewrites; clang's code never does.
- 0006 now lowers the intrinsic to COSMO_THREAD_POINTER under the same condition (one
  `useCosmoThreadPointer()` for both). Tested with the native macOS LLVM build (o/host-llvm):
  `__builtin_thread_pointer()` compiles to `call __get_tls_rax`, and a program that printed it
  segfaulted under Rosetta before and runs after.
- Only Python is affected: in the release's x86-64 programs, raw `%fs:0x0` reads appear in
  bin/python only (13), all others have just the libc's `%fs:0x30` accesses, which it rewrites at
  start.
- Rosetta reproduces it (`arch -x86_64 bin/ape-x86_64.macho bin/python -S -c pass` -> 139). Wine
  does not: there %fs is Linux's.

## clang crashed on <chrono> on macOS x86-64 and Windows (2026-11-23)

- Found with the simulator's CI on release 126 (Python now runs): clang segfaulted on Intel
  macOS and Windows while it parsed `<chrono>`. Under Rosetta with release 124:
  `x86_64-unknown-cosmo-c++ -std=gnu++23 -c` of `#include <chrono>` -> SIGSEGV
  (`-fno-integrated-cc1` passed by luck of the memory layout).
- `--strace`: the last call maps `__chrono/formatter.h`, 40,960 bytes (10 pages), then the fault.
  LLVM's `Process::getPageSize()` uses `getauxval(AT_PAGESZ)` under HAVE_GETAUXVAL. Cosmo returned
  0 for it on XNU x86-64 (getpagesize() 4096), because that system passes no auxiliary vector
  (arm64 macOS: ape-m1 makes one, 16384; Linux: 4096). With a page size of 0, MemoryBuffer's
  `shouldUseMmap` never sees that a file ends on a page boundary, maps it, and reads its
  terminating null one byte past the mapping. Windows has no auxiliary vector either.
- patches/cosmopolitan/0049: getauxval(AT_PAGESZ) falls back to `__pagesize`. LLVM must be
  linked again; its profile is kept (VOUCH=profile).
- Tested on the Mac under Rosetta with LLVM's own code (../tmp/pagesz): LLVMSupport from o/src/llvm
  built for x86_64 cosmo with release 124, and a program that opens a 40,960-byte file through
  `MemoryBuffer::getFile(..., RequiresNullTerminator=true)` and reads the terminator. Against
  124's libcosmo.a: `getPageSize() = 0`, exit 139. Against a copy whose getauxval.o is the patched
  source, compiled as the libc build compiles it (`-std=gnu23 -D_COSMO_SOURCE`):
  `getPageSize() = 4096`, the file is read rather than mapped, exit 0. The container can't build
  the x86-64 libc on the arm64 Mac: Docker's Rosetta refuses one of its x86-64 build tools
  ("first load segment not at file offset 0"). Windows was not tested locally (no auxiliary
  vector there either; Wine needs the MiniPC and the stack address of "Wine" above).

## A sleep on Windows ended before its deadline (2026-11-23)

- Found with the simulator's CI on release 128 (windows-2022): `std::this_thread::sleep_for(30ms)`
  returned after 22 ms of `std::chrono::steady_clock` (CLOCK_MONOTONIC), in one of the four
  Windows jobs.
- sys_clock_nanosleep_nt() turns the deadline on the requested clock into one on the wall clock
  once, parks on an absolute waitable timer for it, and returns when that fires. The wall clock can
  step forward during the sleep (time synchronization on a new VM), and the timer can fire up to a
  tick early, so the monotonic deadline need not have been reached; POSIX says it must be.
- patches/cosmopolitan/0050: park again until the requested clock reaches the deadline. Compiles
  against the cosmopolitan source; not run locally (no Windows here), the simulator's Windows CI
  jobs test it. Pipeline 201138 reuses the stored LLVM (VOUCH=llvm): clang does not depend on
  it, only programs linked with the new libcosmo.a do.

## Fork children spun forever on macOS 26: the loader mapped over malloc (2026-11-23)

- Found with the simulator's CI: `cosmocc (macos-26, bash)` hung in every run since release 126
  (ctest's applet.build, 3600 s): a CMake test link's clang driver had a child at 100% CPU that
  never left `fork()`, `sample`: `fork` → `libSystem_atfork_child` → `_objc_atfork_child` →
  `_xzm_free` → `_platform_memset`. Not a regression in 126: release 124 hung 1 of 2 diagnostic
  runs. macos-15 and xcode-27 (macOS 27) are arm64 runners too and never hung.
- Cause, measured on the runners (throwaway branch `diag-macos26-forkhang` of the simulator;
  journal and raw captures in `../tmp/macos26-fork-hang/`, FINDINGS.md):
  - The arm64 macOS loader (`ape/ape-m1.c`, which has mapped this way since its first version,
    1422e96b4, 2023-05; 4.0.2 and master 6d26dd25c have the same file) is a Mach-O program, so
    libSystem initializes before it maps the APE program, and it maps every segment with
    `MAP_FIXED` at the linked address (0x800000000 on aarch64, from 78d3b86ec "Fix Android
    support"). 0035 only changed how the text is filled.
  - macOS 26's xzone malloc reserves 24 GiB at a random place (seen 0x42e000000-0xe76000000),
    covering 0x800000000 in ~70% of launches, and puts two 4 MiB segments inside. In 8 of 1000
    launches of the 110 MiB LLVM image the program replaced a live segment (15.8.2: malloc at
    0x11c800000-0x15c000000; 27.0.1: 0x7182000000-0x7d78000000; 0 of 1000 each).
  - That segment holds objc's @synchronized records (SyncData), made by libSystem's own
    initializer (`_libxpc_initializer` → `_xpc_collect_images` → +initialize →
    `_objc_sync_enter_kind`; 11 on 26, 10 on 27). Every fork child frees them in
    `_objc_atfork_child`; xzm's zero-on-free memset writes them, now in program text: a
    permission fault (lldb: EXC_BAD_ACCESS code=2, esr 0x9200004f, the node's "next" read as two
    arm64 instructions of clang). Cosmo's fork() blocks every signal around libSystem's fork()
    (it holds all libc locks), and XNU does not force a blocked synchronous signal as Linux does:
    it retries the store forever (19.4 s system, 2.9 s user, 16.9 M faults in 24 s).
  - Proven both ways: a loader that re-runs instead of replacing live memory: 3/3 qbuilds and
    2400 links clean; one that re-runs until it does replace a malloc segment: 30/30 links hung
    (30/30 `clang --version` fine: no fork, no symptom). Natural rate: 8 hangs in 1200 links.
  - A second hazard of the same mistake: malloc does not remap inside its reservation, it uses
    it; a mapping put there received 704-3960 malloc'd blocks and was overwritten (5/5 runs).
- Not taken:
  - A loader segment that claims the range at exec (zero cost, closes both): each kernel has its
    own rules. 15.8.2 kills any image with a hole (detached segment, or `__TEXT` above
    0x100000000); 26.7.2 kills any image reaching its shared region (0x180000000-0x300000000);
    27 accepts both and moves its shared cache. No single layout covers 15 and 26, and a wrong
    one kills every APE program at exec.
  - PIE programs: cosmocc refuses -fpie (jart/cosmopolitan#1126); 36 libc uses of image
    addresses, and relocated pointers would make shared pages private. Another fixed base:
    whack-a-mole across releases (and below 512 GiB for 39-bit Linux).
  - Unblocking SIGSEGV/SIGBUS in fork(): fork() holds every libc lock; the root cause is fixed.
  - Steering malloc with environment variables: none turns xzone off (`MallocSecureAllocator=0`,
    `MallocSpaceEfficient=1` even give the 24 GiB reservation on 27).
- patches/cosmopolitan/0051: before mapping an ET_EXEC program, ape-m1.c checks each segment's
  range (`mach_vm_region_recurse`); free is unmapped or the inaccessible tail of a submap (27's
  shared region). Otherwise it runs itself again (its `executable_path`, the original argv and
  envp, plus `_APE_RETRY=n`, which it strips again with the apple[] strings moving down), and
  stops after 100 with "the program's addresses are in use". Then it claims the ranges with
  PROT_NONE before mapping. Local tests (forced conflicts): argv, environment, open fds, the
  `ape -` and `prog.ape` forms as before.
  - Inside a submap the walk goes on from the range's start: the kernel answers with the
    submap's start (0x180000000), and a first version walked every shared-cache mapping up to
    0x800000000 on 27, 18 ms per launch instead of 4.5. Now 0051 and the stock loader both take
    4.9-5.3 ms for `clang --version` on 27.2.1 (2 × 100, alternating). A test build that maps a
    page into clang's text or bss range first stops with "the program's addresses are in use"
    after 100 re-runs (370 ms); one outside the range runs.
  - macOS 26.7.2: 2/2 qbuilds and 2400 links clean; 2.2 re-runs per launch (1076 in 500 launches);
    `clang --version` 4-9 ms → 8-19 ms. 15.8.2 and 27.0.1: 0 re-runs.
  - Reproducer (`../tmp/diag-macos26/diag/forkhang.c`: 256 MiB of constant data, one fork, a 3 s
    wait) built with upstream cosmocc 4.0.2 on macOS 26: 3/300 launches hung with its own loader,
    2/300 with master's ape-m1.c, 0/300 with 0051; built with upstream's nightly cosmocc (run
    45113273419, master 6d26dd25c; its artifact stores symlinks as files, which
    `diag/relink-artifact.sh` restores): 5/600 with its own loader, 0/300 with 0051; macOS 15
    and 27: 0/200.
  - Not tested: macOS 11-14 (GitHub no longer has arm64 runners for them: "macos-14-arm64 is not
    supported"). Expected to behave like 15 (xzone malloc's placement is what 26 changed), not
    measured; the new code uses only Mach calls that macOS 11 has.
- patches/cosmopolitan/0052: APE Loader v1.11 (`ape/ape.h`, the silicon loader's banner,
  `apeuninstall.sh`, the cosmocc README), as upstream's 81949f038 minted 1.10: a cached
  `.ape-1.10` would otherwise keep old programs and new ones on the unfixed loader forever.
  `dist/cosmocc-env.c`'s `APE_VERSION`, `dist/test.sh` and README follow. `dist/ape-arm64.macho`
  rebuilt from the patched ape-m1.c (`dist/ape-arm64.sh --update`, Apple clang 21.0.0,
  reproducible; banner "silicon 1.11").
- patches/cosmopolitan/0053: `ape/aarch64.lds` gets PHDRS like `ape.lds`: code and headers RX,
  `.rodata` ... `.gcc_except_table` R, variables RW from `.eh_frame` on (GNU ld makes cosmo's
  `.eh_frame` writable and already put it there; a first try that started RW at `.tdata` left it
  in R sharing a page with data, which apelink refuses). Before, constant data was executable
  (a call into a const array ran, Linux and macOS). Tested with the release's lld and the
  upstream nightly's GNU ld (its installed script edited the same way, `../tmp/macos26-fork-hang/nx/`):
  exceptions unwind, a jump into constant data faults (Linux aarch64 SIGSEGV, macOS SIGBUS via
  the stock and the 0051 loader), writes fault as before; with GNU ld the RW segment is unchanged
  and the old RX segment split in two. Programs must be linked again; LLVM's code is the same,
  and the profile's key has no libc input (`llvm_sources`, KEY_NOLIB), so it is kept without a
  vouch. A VOUCH=llvm would be wrong here: it would keep the llvm linked with the old libc.
  With PHDRS the linkers make no PT_TLS themselves: the first version failed pipeline 201259 in
  the arm64 LLVM link (`ld.lld: error: ... has an STT_TLS symbol but doesn't have a PT_TLS
  segment`), so `.tdata` and `.tbss` are also assigned to `Tls PT_TLS`, as in `ape.lds`.
  `../tmp/macos26-fork-hang/probe-src/tlstest.cc` (initialized and zero thread-locals, main
  thread and a new one) passes with lld, lld ThinLTO and GNU ld, on macOS through both loaders
  and on Linux; with GNU ld the RW and TLS segments are identical to the stock script's.

## Programs rebuilt in place were killed: macOS enforces a signature until the file's last user goes (2026-11-23)

- Symptom: an APE that the loader had run, then rewritten in place (same inode: `cat new >prog`,
  `cp`, a linker writing its output in place) was SIGKILLed on its next run ("Code Signature
  Invalid", namespace CODESIGNING, "Invalid Page"); first seen with `apelink -o` on
  `/Volumes/Shared` (see 0043 above), which pinned it on OpenZFS. It isn't OpenZFS.
- Cause, from macOS 27.2.1's kernelcache (26B131; the fileset keeps symbol tables for the kernel
  and AMFI) and xnu-12377 source:
  - AMFI's `mpo_vnode_notify_open` is `if (acc_flags & FWRITE) csvnode_invalidate_flags(vp);`
    (`_vnode_notify_open`, its stub resolving to the kernel's `_csvnode_invalidate_flags`): a
    write-open only marks the vnode's signatures invalid (clears CS_VALID, sets UI_CSBLOBINVALID).
  - XNU frees marked signatures only at the vnode's last release (`vnode_rele_ext` /
    `vnode_put_locked` -> `ubc_cs_free_and_vnode_unlock`).
  - Until then they are still used: `cs_validate_hash` walks all blobs and checks no flag, and
    the VM object stays `code_signed`, so every user fault on the file is validated whatever the
    protection (`vm_fault_cs_need_validation`), and a tainted page is a violation by itself
    (`vm_fault_cs_check_violation`): read-only mappings of changed pages are killed too.
  - `F_ADDSIGS` silently skips (returns 0) when a blob already covers `fs_file_start`.
- So it depends only on whether anything else holds the file when it is written. Measured with
  `../tmp/macos26-fork-hang/zfssig/zsig.c` (one step per argument), the same on OpenZFS, APFS
  and HFS+: open for writing and close, nothing written: signature dropped; `truncate(2)` (no
  open): kept; writer's fd still open: kept and valid; another fd open anywhere (`exec 3<f`):
  kept, readers killed 3/3; a dying child's mapping: kept 40-80% (a race); a write through a
  shared mapping: readers killed. Docker Desktop's file sharing keeps every file the Linux VM has
  looked up open in `com.apple.Virtualization.VirtualMachine`, and this repository's parent is
  the container's `/w`: one `stat` in the container, then a rewrite on macOS, killed readers 4/4,
  still after 5 s (0/2 without the `stat`). That is why it looked like OpenZFS.
- Reproducer (APFS, release 2026.11.23-132): `cp v1 p; ./p; exec 3<p; cat v2 >p; ./p` with v1
  and v2 the same program but one string: killed 5/5, 0/5 without `exec 3<p`. Upstream's loader
  never signs, so this is a defect of 0035 (and 0043 didn't fix it), not upstream's.
- Not taken: signing only on APFS and HFS+ (they keep signatures just the same); checking the
  signature's file before mapping (no check sees a marked blob; other programs mapping the file
  die too); not signing at all (back to 25 ms starts and private code). Reporting it to Apple
  changes nothing here: every shipped macOS behaves this way.
- `patches/cosmopolitan/0054`: the loader never signs or maps the program's file, but a private
  copy that nothing else writes: `$TMPDIR/.ape-1.11-copy-<dev>-<ino>` (`$TMPDIR` as the APE
  prologue uses it; without it, no copy: `confstr(_CS_DARWIN_USER_TEMP_DIR)`, which asks
  `_dirhelper`, costs 1.0-1.15 ms on its first call in a process), an APFS clone
  (`fclonefileat`, free) or else a copy (`fcopyfile`), made under a temporary name and renamed
  into place only if the program's stat didn't change meanwhile. The xattr `com.cosmo.ape.copy`
  holds the program's size, mtime and ctime; when they differ, a new copy replaces it. No
  cleanup code: macOS empties `$TMPDIR` at boot and of files older than three days (dirhelper),
  after which the next run makes the copy again (free on APFS; `bin/llvm` from OpenZFS, 291 MB,
  3.5 s). The copy drops a quarantine: a clone would keep it, and Gatekeeper then assessed each
  run for 2-6 s and refused the ad-hoc code (measured); the program keeps its own, and APE
  programs never went through Gatekeeper anyway (the shell runs the prologue, which starts the
  installed loader: a quarantined `./prog` ran in 125 ms). If no copy can be made or `$TMPDIR` is
  unset, the code is copied into memory. Chrome solves its variant the same way
  (`chrome/browser/mac/code_sign_clone_manager.mm`: a clone of the app so that a staged update
  doesn't invalidate the running browser's signature). A first version kept copies in the cache
  directory with its own cleanup (path records, ages, sparse copies; branch
  `backup/0054-cache-dir`): three times the code for what `$TMPDIR` already does.
- Tested (macOS 27.2.1, the 0054 loader and the rebuilt `dist/ape-arm64.macho`): the reproducer
  runs 5/5, also through an APE's own prologue; 16 concurrent first runs share one copy, no
  temporaries left; a rebuilt program's copy is replaced; a quarantined program runs from an
  unquarantined copy (40 ms; the program stays quarantined); envcheck's argv, environment and
  descriptors are identical; peak footprint unchanged (5.6 MB; 119 MB with the
  code copied into memory). `dist/test.sh` gained "a program rebuilt in place while open still
  runs" (macOS), which fails with release 132's loader. Launch cost (AC power, Docker quit, 6
  rotated rounds of 100): `clang --version` median 4.07 ms with 0054, 4.10 ms with 0051 alone,
  4.01 ms with release 132. Measured inside the loader (main to the jump, 30 runs each): 0051
  211 us, 0054 244 us, of which the copy's lookup is 54 us; mapping from the copy is no slower.
  A version that asked confstr() for the directory took 1.2 ms more per launch.
- Programs carry the new ape-m1.c, so everything is linked again; LLVM's code is unchanged and
  the profile's key has no libc input, so no vouch: pipeline 201302 (pushed without one) built
  llvm again and trained nothing.
