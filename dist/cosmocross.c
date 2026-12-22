// <arch>-unknown-cosmo-cc, <arch>-unknown-cosmo-c++: the per-architecture
// compiler drivers for GCC (also as cc, c++, gcc and g++, for the CPU that
// they run on), as upstream's cosmocross script was, in C so
// that no shell runs between make and the compiler, on Windows too. They
// run <arch>-linux-cosmo-gcc and -g++ with Cosmopolitan's flags, headers,
// startup files and libraries (bin/../include, bin/../<arch>-linux-cosmo/lib
// and its library modes), and zipcopy -f on every program, which finishes its
// zip assets (GCC itself gets the thread pointer and the rest right, patches/gcc
// 0003 and 0010); a program named *.com or *.exe,
// or any program that cc, c++, gcc or g++ link, unless it's named *.elf or *.dbg, is an APE,
// beside NAME.dbg, the ELF with its debug information (zlib-compressed, unless
// -gz or --compress-debug-sections says otherwise). -mclang runs the clang
// of the same kind of name instead (clang and clang++, or
// <arch>-unknown-cosmo-clang and -clang++), with the rest of the command line;
// -mgcc changes nothing. -r is a partial link, of the objects alone. As gcc-ar,
// gcc-nm, gcc-ranlib, gcov, gcov-dump and gcov-tool, it runs this CPU's
// <arch>-linux-cosmo-NAME. As clang's driver
// does (llvm patch 0006), an arm64 *.com or *.exe is an APE, of the ELF and
// the loaders, except in the Linux-only modes. See tests/driver.sh.
// Beyond the script: --version and -dumpversion are GCC's own, programs
// written to a.out get zipcopy -f too, and queries
// without inputs (-print-*, -dump*, -v) go to GCC.

#include <errno.h>
#include <fcntl.h>
#include <signal.h>
#include <spawn.h>
#include <stdbool.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/stat.h>
#include <sys/utsname.h>
#include <sys/wait.h>
#include <unistd.h>

#include "driver.inc"

// Runs <cmd> and exits with its status if it failed.
static void Must(char **argv, const struct List *cmd) {
  int rc = Run(argv, cmd);
  if (rc)
    Exit(rc);
}

// a linked program's zip assets, if it has any (zipobj): their offsets and
// the end record that zip readers, its own zip file system and apelink need
static void FinishZip(char **argv, const char *file) {
  struct List cmd = {0};
  Add(&cmd, Tool("zipcopy"));
  Add(&cmd, "-f");
  Add(&cmd, file);
  Must(argv, &cmd);
}

// Windows starts only programs whose names have an extension, such as .exe
static bool OnWindows(void) {
  struct utsname u;
  return !uname(&u) && !strcmp(u.sysname, "Windows");
}

static bool IsMode(const char *a) {
  return !strcmp(a, "-mtiny") || !strcmp(a, "-msysv") ||
         !strcmp(a, "-moptlinux") || !strcmp(a, "-mtinylinux");
}

// -fsanitize=LIST names AddressSanitizer, whose runtime Cosmopolitan
// removed
static bool WantsAsan(const char *a) {
  if (!StartsWith(a, "-fsanitize="))
    return false;
  for (const char *p = a + 11; *p;) {
    size_t n = strcspn(p, ",");
    if ((n == 7 && !strncmp(p, "address", n)) ||
        (n == 14 && !strncmp(p, "kernel-address", n)) ||
        (n == 9 && !strncmp(p, "hwaddress", n)) ||
        (n == 16 && !strncmp(p, "kernel-hwaddress", n)))
      return true;
    p += n + !!p[n];
  }
  return false;
}

// -arch's names for our two targets: Apple's and the GNU triples' spellings
static const char *ArchName(const char *a) {
  if (!strcmp(a, "arm64") || !strcmp(a, "aarch64"))
    return "aarch64";
  if (!strcmp(a, "x86_64") || !strcmp(a, "amd64"))
    return "x86_64";
  Fatal(Cat3("-arch ", a,
             ": the targets are arm64 (aarch64) and x86_64 (amd64)"));
  return 0;
}

// Takes the -arch flags out of argv, and returns the target that they name:
// the generic names' (cc, gcc, ...) choice, or else the driver's own <arch>.
// One target per compiler: fatcosmocc builds both.
static const char *ArchFlags(int *argc, char **argv, const char *arch,
                             bool generic) {
  const char *want = 0;
  int n = 1;
  for (int i = 1; i < *argc; ++i) {
    if (strcmp(argv[i], "-arch")) {
      argv[n++] = argv[i];
      continue;
    }
    if (i + 1 == *argc)
      Fatal("-arch needs a target: arm64 or x86_64");
    const char *a = ArchName(argv[++i]);
    if (want && strcmp(want, a))
      Fatal("one -arch per compiler: fatcosmocc builds programs for both");
    want = a;
  }
  argv[n] = 0;
  *argc = n;
  if (!want)
    return arch;
  if (!generic && strcmp(want, arch))
    Fatal(Cat3(Cat3("this compiler builds ", arch, " programs: for -arch "),
               want, ", run cc or its <arch>-unknown-cosmo- name"));
  return want;
}

int main(int argc, char *argv[]) {
  const char *argv0 = argc > 0 && argv[0] ? argv[0] : "cosmocross";
  prog = BaseName(argv0);
  bin = FindBin(argv0);
  // the command line with its response files' contents, which may hold the
  // flags that we act on (a library mode); $BUILDLOG gets it as it was
  char **orig = argv;
  struct List all = {0};
  Add(&all, argv0);
  for (int i = 1; i < argc; ++i)
    Add(&all, argv[i]);
  ExpandResponseFiles(&all);
  argc = all.n;
  argv = (char **)all.p;
  char *name = CommandName(argv0);
  // the generic names are for the CPU that this runs on, as with a native
  // compiler (a fat installation serves either)
#ifdef __aarch64__
  const char *native = "aarch64";
#else
  const char *native = "x86_64";
#endif
  // GCC's helpers under their generic names: this CPU's <arch>-linux-cosmo-NAME
  static const char *const kHelpers[] = {"gcc-ar", "gcc-nm",    "gcc-ranlib",
                                         "gcov",   "gcov-dump", "gcov-tool"};
  for (size_t i = 0; i < sizeof(kHelpers) / sizeof(kHelpers[0]); ++i) {
    if (!strcmp(name, kHelpers[i])) {
      struct List cmd = {0};
      Add(&cmd, Tool(Cat3(native, "-linux-cosmo-", name)));
      for (int j = 1; j < argc; ++j)
        Add(&cmd, argv[j]);
      Exit(Run(orig, &cmd));
    }
  }
  char *dash = strchr(name, '-');
  const char *arch;
  bool generic = !dash;  // cc, c++, gcc, g++: programs are APEs by default
  if (dash) {
    arch = StrNDup(name, dash - name);
  } else if (!strcmp(name, "cc") || !strcmp(name, "c++") ||
             !strcmp(name, "gcc") || !strcmp(name, "g++")) {
    arch = native;
  } else {
    Fatal("run this as <arch>-unknown-cosmo-cc or -c++, or as cc, c++, gcc "
          "or g++");
  }
  if (strcmp(arch, "x86_64") && strcmp(arch, "aarch64"))
    Fatal("unsupported architecture");
  bool cplusplus = EndsWith(name, "++");

  // -mclang: the same command with clang, by the same kind of name (clang's
  // generic names also make APEs by default)
  for (int i = 1; i < argc; ++i) {
    if (!strcmp(argv[i], "-mclang")) {
      struct List cmd = {0};
      const char *driver = cplusplus ? "clang++" : "clang";
      char *clang = Tool(generic ? driver : Cat3(arch, "-unknown-cosmo-", driver));
      if (access(clang, F_OK))
        Fatal("-mclang: this toolchain has no clang");
      Add(&cmd, clang);
      for (int j = 1; j < argc; ++j)
        if (strcmp(argv[j], "-mclang") && strcmp(argv[j], "-mgcc"))
          Add(&cmd, argv[j]);
      Exit(Run(orig, &cmd));
    }
  }

  if (argc > 1 && !strcmp(argv[1], "--help"))
    Help();

  // -arch ARCH, as Apple's compilers spell the target (CMake passes it on a
  // Mac): the generic names build for it, the others check it's theirs
  arch = ArchFlags(&argc, argv, arch, generic);
  bool x86 = !strcmp(arch, "x86_64");

  // the library mode, the language and the startup file
  const char *mode = "", *x = 0, *crt = "crt";
  bool startfiles = true;
  for (int i = 1; i < argc; ++i) {
    const char *a = argv[i];
    if (!strcmp(a, "-x") && i + 1 < argc)
      x = argv[++i];
    else if (StartsWith(a, "-x") && a[2])
      x = a + 2;
    else if (!strcmp(a, "-mdbg"))
      Fatal("-mdbg isn't supported: this toolchain has no debug build of "
            "the C library");
    else if (WantsAsan(a))
      Fatal("AddressSanitizer isn't supported, sorry: Cosmopolitan "
            "removed its runtime. If you need it, please ask at "
            "https://github.com/spaceface777/cosmocc-build/issues");
    else if (!strcmp(a, "-nostartfiles"))
      startfiles = false;  // the program has its own _start
    else if (IsMode(a))
      mode = a + 2;
    else if (!strcmp(a, "-ffast-math") ||
             !strcmp(a, "-funsafe-math-optimizations"))
      crt = "crtfastmath";
  }
  if (!startfiles && x86)
    Fatal("-nostartfiles isn't supported for x86-64: its APE header starts the "
          "program through the C library's startup code (crt.o)");
  bool linuxonly = !strcmp(mode, "optlinux") || !strcmp(mode, "tinylinux");
  bool tiny = EndsWith(mode, "tiny");
  if (x && strcmp(x, "none"))  // -x none: by the file names, and the command
    cplusplus = StartsWith(x, "c++");
  char *libroot = Cat3(bin, "/../", Cat(arch, "-linux-cosmo/lib"));
  char *lib = *mode ? Cat3(libroot, "/", mode) : libroot;
  char *cc = Tool(Cat3(arch, "-linux-cosmo-", cplusplus ? "g++" : "gcc"));

  // GCC's own answers
  if (argc > 1 && (!strcmp(argv[1], "--version") ||
                   !strcmp(argv[1], "-dumpversion"))) {
    struct List cmd = {0};
    Add(&cmd, cc);
    Add(&cmd, argv[1]);
    Exit(Run(orig, &cmd));
  }

  struct List platform = {0}, cflags = {0}, cppflags = {0}, ldflags = {0};
  struct List ldlibs = {0}, crts = {0}, args = {0}, inputs = {0};
  AddWords(&platform, "-D__COSMOPOLITAN__ -D__COSMOCC__");
  AddWords(&cflags, "-fportcosmo -fno-semantic-interposition");
  if (cplusplus) {
    Add(&cppflags, "-isystem");
    Add(&cppflags, Cat(bin, "/../include/third_party/libcxx"));
  }
  AddWords(&cppflags, "-fno-pie -nostdinc");
  Add(&cppflags, "-isystem");
  Add(&cppflags, Cat(bin, "/../include"));
  // the libraries that the toolchain comes with (zlib, OpenSSL, ...), whose
  // headers differ by architecture, beside their lib*.a in libroot
  Add(&cppflags, "-isystem");
  Add(&cppflags, Cat3(bin, "/../", Cat(arch, "-linux-cosmo/include")));
  AddWords(&ldflags, "-static -no-pie -nostdlib -fuse-ld=bfd "
                     "-Wl,-z,noexecstack");
  const char *cosmos = getenv("COSMOS");
  if (cosmos && *cosmos) {
    Add(&ldflags, Cat3("-L", cosmos, "/lib"));
    Add(&cppflags, Cat3("-I", cosmos, "/include"));
  }
  Add(&ldflags, Cat("-L", lib));
  Add(&ldflags, Cat("-L", libroot));
  if (cplusplus)
    Add(&ldlibs, "-lcxx");
  Add(&ldlibs, "-lcosmo");
  if (x86) {
    Add(&crts, Cat(lib, "/ape-no-modify-self.o"));
    if (!linuxonly) {
      Add(&cflags, "-mno-tls-direct-seg-refs");
      Add(&cppflags, "-mno-red-zone");
    }
    // the tiny C library is built without the x87, which changes long
    // double's ABI. the preprocessor defines LDBL_* by it
    if (!strcmp(mode, "tiny"))
      Add(&cppflags, "-mlong-double-64");
    Add(&ldflags, Cat3("-Wl,-T,", lib, "/ape.lds"));
    Add(&ldflags, "-Wl,-z,common-page-size=4096");
  } else {
    Add(&cppflags, "-fsigned-char");
    AddWords(&cflags, "-ffixed-x18 -ffixed-x28");
    Add(&ldflags, Cat3("-Wl,-T,", lib, "/aarch64.lds"));
    Add(&ldflags, "-Wl,-z,common-page-size=16384");
  }
  Add(&ldflags, "-Wl,-z,max-page-size=16384");
  if (startfiles)
    Add(&crts, Cat3(lib, "/", Cat(crt, ".o")));

  // the command line: what it asks, its output, and the flags we replace
  enum { LD, CC, S, CPP, H } intent = LD;
  const char *output = 0, *opt = "";
  bool strip = false, query = false, gcov = false, relocatable = false;
  bool nostdlib = false;
  int ftrace = -1;  // -mftrace, -mno-ftrace: 1, 0; else by the mode and -O
  bool entries = false;  // -fpatchable-function-entry= given
  for (int i = 1; i < argc; ++i) {
    const char *a = argv[i];
    if (TakesValue(a) && i + 1 < argc) {
      if (!strcmp(a, "-o"))
        output = argv[i + 1];
      Add(&args, a);
      Add(&args, argv[++i]);
      continue;
    }
    if (a[0] != '-' || !a[1]) {
      Add(&inputs, a);  // and in args, where it was: a link's order matters
    } else if (!strcmp(a, "-static-libstdc++") ||
               !strcmp(a, "-static-libgcc") || !strcmp(a, "-m64") ||
               !strcmp(a, "-mgcc") || IsMode(a) || !strcmp(a, "-fpic") ||
               !strcmp(a, "-fPIC") || !strcmp(a, "-fpie") ||
               !strcmp(a, "-pie")) {
      continue;  // no shared objects, nor position independent programs
    } else if (!strcmp(a, "-s")) {
      strip = true;
      continue;
    } else if (!strcmp(a, "-mftrace") || !strcmp(a, "-mno-ftrace")) {
      ftrace = !strcmp(a, "-mftrace");
      continue;
    } else if (!strcmp(a, "-mcosmo")) {
      Add(&cppflags, "-D_COSMO_SOURCE");
      continue;
    } else if (!strcmp(a, "-nostdlib")) {
      nostdlib = true;  // only for a partial link, which has no libraries
      continue;
    } else if (!strcmp(a, "-shared") || !strcmp(a, "-mred-zone") ||
               !strcmp(a, "-fsanitize=thread")) {
      fprintf(stderr, "%s: %s not supported\n", prog, a);
      Exit(1);
    } else if (!strcmp(a, "-fomit-frame-pointer")) {
      // Apple: "The frame pointer register must always address a valid
      // frame record": leaf functions and tail calls may go without one
      AddWords(&args, "-momit-leaf-frame-pointer -foptimize-sibling-calls");
      continue;
    } else if (StartsWith(a, "-O")) {
      opt = a;
    } else if (StartsWith(a, "-fpatchable-function-entry=")) {
      entries = true;
    } else if (!strcmp(a, "--coverage") || !strcmp(a, "-fprofile-arcs") ||
               StartsWith(a, "-fprofile-generate")) {
      gcov = true;  // GCC's profiling runtime, which -nostdlib leaves out
    } else if (!strcmp(a, "-c")) {
      intent = CC;
    } else if (!strcmp(a, "-S")) {
      intent = S;
    } else if (!strcmp(a, "-E") || !strcmp(a, "-M") || !strcmp(a, "-MM")) {
      intent = CPP;
    } else if (!strcmp(a, "-r")) {
      relocatable = true;
    } else if (StartsWith(a, "-o")) {
      output = a + 2;
    } else if (!strcmp(a, "-Wl,--version") || !strcmp(a, "-dumpmachine") ||
               StartsWith(a, "-print-") || StartsWith(a, "-dump") ||
               !strcmp(a, "-v") || !strcmp(a, "-###")) {
      query = true;
    }
    Add(&args, a);
  }
  // a program's debug information (its NAME.dbg) zlib-compressed, which halves
  // it, unless the command says how (-gz, --compress-debug-sections): zlib,
  // which the bundle's binutils read too (addr2line, objdump), unlike zstd
  bool gz = false;
  for (int i = 1; i < argc; ++i)
    if (StartsWith(argv[i], "-gz") || strstr(argv[i], "compress-debug-sections"))
      gz = true;
  if (!gz)
    Add(&ldflags, "-Wl,--compress-debug-sections=zlib");
  if (nostdlib && !relocatable) {
    fprintf(stderr, "%s: -nostdlib not supported, except with -r\n", prog);
    Exit(1);
  }
  // a query without inputs runs GCC as it is
  query = query && !inputs.n;
  if (!inputs.n && !query)
    Fatal("no input files");

  // precompiled headers: only headers as inputs, or -x c-header, c++-header
  if (intent != CPP) {
    if (x) {
      if (EndsWith(x, "-header"))
        intent = H;
    } else if (inputs.n) {
      bool headers = true;
      for (size_t i = 0; i < inputs.n; ++i)
        if (!EndsWith(inputs.p[i], ".h") && !EndsWith(inputs.p[i], ".hpp"))
          headers = false;
      if (headers)
        intent = H;
    }
  }

  // --ftrace's patchable function entries, unless optimizing for size or in
  // the tiny and Linux-only modes (-mftrace, -mno-ftrace decide, as for
  // clang); frame pointers everywhere in the tiny modes, unless optimizing
  // for size
  bool small = !strcmp(opt, "-Os") || !strcmp(opt, "-Oz");
  if (ftrace < 0)
    ftrace = !small && !linuxonly && !tiny;
  if (ftrace && !entries)
    AddWords(&cflags, x86 ? "-fpatchable-function-entry=18,16 "
                            "-fno-inline-functions-called-once"
                          : "-fpatchable-function-entry=7,6 "
                            "-fno-inline-functions-called-once");
  if (!small && !linuxonly && tiny)
    AddWords(&cflags, "-fno-optimize-sibling-calls "
                      "-mno-omit-leaf-frame-pointer");
  if (strcmp(opt, "-O3") && !linuxonly)
    Add(&cflags, "-fno-schedule-insns2");

  // (not through tlscc, as the script was: our GCC calls the TLS helpers itself, patches/gcc 0003,
  // and tlscc's temporary output named the compile's other outputs, such as a --coverage .gcda)
  struct List cmd = {0};
  Add(&cmd, cc);
  AddList(&cmd, &platform);
  if (intent == CPP) {
    AddList(&cmd, &cppflags);
    AddList(&cmd, &args);
  } else {
    AddWords(&cmd, "-include libc/integral/normalize.inc");
    AddList(&cmd, &cflags);
    AddList(&cmd, &cppflags);
    // a partial link (-r) joins the objects alone: no startup files,
    // libraries or linker script
    if (intent == LD && !query && !relocatable)
      AddList(&cmd, &crts);
    AddList(&cmd, &args);
    if (intent == LD && !query && relocatable) {
      AddWords(&cmd, "-nostdlib -fuse-ld=bfd");
    } else if (intent == LD && !query) {
      AddList(&cmd, &ldflags);
      if (gcov)
        Add(&cmd, "-lgcov");
      AddList(&cmd, &ldlibs);
    }
    Add(&cmd, "-fno-omit-frame-pointer");
  }
  Must(orig, &cmd);
  if (query)
    Exit(0);

  if (intent == LD) {
    if (!output)
      output = "a.out";
    if (access(output, F_OK))
      Exit(0);
    if (!relocatable)
      FinishZip(orig, output);
    // an APE: by its name, or by default for the generic names, unless the
    // name says ELF; never a relocatable object, nor what isn't a regular
    // file (configure's -o /dev/null)
    struct stat st;
    bool ape = EndsWith(output, ".com") || EndsWith(output, ".exe") ||
               (generic && !EndsWith(output, ".elf") &&
                !EndsWith(output, ".dbg"));
    if (ape && !relocatable && !stat(output, &st) && S_ISREG(st.st_mode)) {
      // foo.com: the program, and foo.com.dbg: the ELF it is made from (foo
      // and foo.dbg for the generic names' default). On Windows, which
      // starts no program without an extension, the generic names add .exe
      // to such a name, as MinGW's and Cygwin's GCC do: foo.exe, foo.exe.dbg
      const char *ld = output;
      if (generic && !strchr(BaseName(output), '.') && OnWindows())
        output = Cat(output, ".exe");
      char *dbg = Cat(output, ".dbg");
      if (rename(ld, dbg)) {
        fprintf(stderr, "%s: %s: %s\n", prog, dbg, strerror(errno));
        Exit(1);
      }
      if (!x86 && !linuxonly) {
        // arm64 programs start through the APE loader on Linux, macOS and
        // Windows on ARM64 (whose loader -W makes the PE image): apelink
        // joins the ELF with the loaders, as clang's driver does
        struct List apelink = {0};
        Add(&apelink, Tool("apelink"));
        Add(&apelink, "-l");
        Add(&apelink, Tool("ape-aarch64.elf"));
        Add(&apelink, "-l");
        Add(&apelink, Tool("ape.macho"));
        Add(&apelink, "-W");
        Add(&apelink, Tool("ape-arm64.exe"));
        Add(&apelink, "-o");
        Add(&apelink, output);
        Add(&apelink, dbg);
        Must(orig, &apelink);
        Exit(0);
      }
      // the x86-64 APE is the ELF's image, and a Linux-only program the
      // stripped ELF, either followed by its zip
      struct List objcopy = {0}, zipcopy = {0};
      Add(&objcopy, Tool(Cat(arch, "-linux-cosmo-objcopy")));
      AddWords(&objcopy, x86 ? "-S -O binary" : "-S");
      Add(&objcopy, dbg);
      Add(&objcopy, output);
      Must(orig, &objcopy);
      Add(&zipcopy, Tool("zipcopy"));
      Add(&zipcopy, dbg);
      Add(&zipcopy, output);
      Must(orig, &zipcopy);
    } else if (strip) {
      struct List s = {0};
      Add(&s, Tool(Cat(arch, "-linux-cosmo-strip")));
      Add(&s, output);
      Must(orig, &s);
    }
  }
  Exit(0);
}
