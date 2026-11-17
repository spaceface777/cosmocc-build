// cosmocross: the per-architecture cosmocc compiler driver.
//
// It runs as <arch>-unknown-cosmo-cc and <arch>-unknown-cosmo-c++ (also
// with a .exe suffix) and replaces upstream's tool/cosmocc/bin/cosmocross
// shell script. Every argument stays one array element from the command
// line to the child, so paths with spaces work, and children start with
// posix_spawn(), without a shell. NOTES.md lists the differences from the
// script. seed.sh copies this file into cosmopolitan's tool/build/.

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
#include <sys/wait.h>
#include <unistd.h>

char *GetProgramExecutableName(void);  // libc/cosmo.h
char *__get_tmpdir(void);              // libc/runtime/runtime.h

extern char **environ;

struct List {
  size_t n, c;
  const char **p;
};

enum Intent { kLink, kCompile, kAssembly, kPreprocess, kHeader };

static const char *prog;    // basename of argv[0], for messages
static char *bin;           // the directory of this program
static char *tmp_rsp;       // response file to delete when we exit
static const char *arch;    // x86_64 or aarch64

static void Fatal(const char *msg) {
  fprintf(stderr, "%s: fatal error: %s\ncompilation terminated.\n", prog,
          msg);
  exit(1);
}

static void DieOom(void) {
  Fatal("out of memory");
}

static void *Malloc(size_t n) {
  void *p;
  if (!(p = malloc(n)))
    DieOom();
  return p;
}

static char *Cat3(const char *a, const char *b, const char *c) {
  size_t x = strlen(a), y = strlen(b), z = strlen(c);
  char *p = Malloc(x + y + z + 1);
  memcpy(p, a, x);
  memcpy(p + x, b, y);
  memcpy(p + x + y, c, z + 1);
  return p;
}

static char *Cat(const char *a, const char *b) {
  return Cat3(a, b, "");
}

static char *StrNDup(const char *s, size_t n) {
  char *p = Malloc(n + 1);
  memcpy(p, s, n);
  p[n] = 0;
  return p;
}

static void Add(struct List *l, const char *s) {
  if (l->n + 1 >= l->c) {
    l->c = l->c ? l->c * 2 : 16;
    if (!(l->p = realloc(l->p, l->c * sizeof(*l->p))))
      DieOom();
  }
  l->p[l->n++] = s;
  l->p[l->n] = 0;
}

static void AddList(struct List *l, const struct List *m) {
  for (size_t i = 0; i < m->n; ++i)
    Add(l, m->p[i]);
}

static bool StartsWith(const char *s, const char *prefix) {
  return !strncmp(s, prefix, strlen(prefix));
}

static bool EndsWith(const char *s, const char *suffix) {
  size_t n = strlen(s), m = strlen(suffix);
  return n >= m && !memcmp(s + n - m, suffix, m);
}

static const char *BaseName(const char *path) {
  const char *s = strrchr(path, '/');
  return s ? s + 1 : path;
}

// The command name that selects the target: the basename, without a
// Windows .exe suffix.
static char *CommandName(const char *path) {
  const char *b = BaseName(path);
  size_t n = strlen(b);
  if (n > 4 && b[n - 4] == '.' && (b[n - 3] | 32) == 'e' &&
      (b[n - 2] | 32) == 'x' && (b[n - 1] | 32) == 'e')
    n -= 4;
  return StrNDup(b, n);
}

// The directory of this program: the directory of argv[0] if that is a
// path, as in the script, so a directory of symbolic links to the driver
// and the compiler is a toolchain (tools/gcc.sh makes one). A command found
// through $PATH has no directory in argv[0]; its executable's own path is
// the answer then. A D:/ prefix becomes /D/, as in the script.
static char *FindBin(const char *argv0) {
  const char *path = argv0;
  if (!strchr(argv0, '/')) {
    const char *exe = GetProgramExecutableName();
    if (exe && *exe)
      path = exe;
  }
  char *s;
  if (((path[0] | 32) >= 'a' && (path[0] | 32) <= 'z') && path[1] == ':' &&
      path[2] == '/') {
    char drive[4] = {'/', path[0], 0};
    s = Cat(drive, path + 2);
  } else {
    s = StrNDup(path, strlen(path));
  }
  char *slash = strrchr(s, '/');
  if (!slash)
    return ".";
  *slash = 0;
  return s;
}

// The path of the toolchain program <name>. This is the one place that
// finds helper programs: they are in our own directory, under their plain
// name or with a .exe suffix.
static char *Tool(const char *name) {
  char *path = Cat3(bin, "/", name);
  if (access(path, F_OK)) {
    char *exe = Cat(path, ".exe");
    if (!access(exe, F_OK))
      return exe;
    free(exe);
  }
  return path;
}

// Appends the shell-quoted <s> to the log line in <f>.
static void LogArg(FILE *f, const char *s) {
  if (*s && !s[strcspn(s, " \t\n'\"\\$`*?[]#~=&;|<>(){}!")]) {
    fputs(s, f);
    return;
  }
  fputc('\'', f);
  for (; *s; ++s) {
    if (*s == '\'')
      fputs("'\\''", f);
    else
      fputc(*s, f);
  }
  fputc('\'', f);
}

// Appends the original command and <cmd> to the file named by $BUILDLOG.
static void LogCommand(char **argv, const struct List *cmd) {
  const char *log;
  FILE *f;
  char cwd[4096];
  if (!(log = getenv("BUILDLOG")) || !*log)
    return;
  if (!(f = fopen(log, "a")))
    return;
  fputs("# ", f);
  for (int i = 0; argv[i]; ++i) {
    if (i)
      fputc(' ', f);
    LogArg(f, argv[i]);
  }
  fprintf(f, "\n(cd %s; ", getcwd(cwd, sizeof(cwd)) ? cwd : ".");
  for (size_t i = 0; i < cmd->n; ++i) {
    if (i)
      fputc(' ', f);
    LogArg(f, cmd->p[i]);
  }
  fputs(")\n", f);
  fclose(f);
}

// Runs <cmd> and returns its exit status, as a shell reports it.
static int Spawn(const struct List *cmd, bool search) {
  int pid, ws, err;
  posix_spawnattr_t attr;
  posix_spawnattr_init(&attr);
  // without this flag, cosmo's posix_spawn() uses its emulated fork() on
  // Windows; with it, Windows starts the child without copying our memory
  posix_spawnattr_setflags(&attr, POSIX_SPAWN_USEVFORK);
  if (search)
    err = posix_spawnp(&pid, cmd->p[0], 0, &attr, (char **)cmd->p, environ);
  else
    err = posix_spawn(&pid, cmd->p[0], 0, &attr, (char **)cmd->p, environ);
  posix_spawnattr_destroy(&attr);
  if (err) {
    errno = err;
    if (!search)
      fprintf(stderr, "%s: %s: %s\n", prog, cmd->p[0], strerror(err));
    return 127;
  }
  while (waitpid(pid, &ws, 0) == -1) {
    if (errno != EINTR) {
      perror(prog);
      return 127;
    }
  }
  if (WIFEXITED(ws))
    return WEXITSTATUS(ws);
  return 128 + WTERMSIG(ws);
}

static int Run(char **argv, const struct List *cmd) {
  LogCommand(argv, cmd);
  return Spawn(cmd, false);
}

static void RemoveResponseFile(void) {
  if (tmp_rsp)
    unlink(tmp_rsp);
}

static void OnTerminatingSignal(int sig) {
  RemoveResponseFile();
  signal(sig, SIG_DFL);
  raise(sig);
}

static void Exit(int rc) {
  exit(rc);  // RemoveResponseFile() runs through atexit()
}

// --help shows the toolchain's README, through less on a terminal
static void Help(void) {
  char *readme = Cat(bin, "/../README.md");
  if (isatty(1)) {
    struct List cmd = {0};
    Add(&cmd, "less");
    Add(&cmd, readme);
    int rc = Spawn(&cmd, true);
    if (rc != 127)
      Exit(rc);
  }
  FILE *f;
  char buf[4096];
  size_t n;
  if (!(f = fopen(readme, "rb"))) {
    fprintf(stderr, "%s: %s: %s\n", prog, readme, strerror(errno));
    Exit(1);
  }
  while ((n = fread(buf, 1, sizeof(buf), f)))
    fwrite(buf, 1, n, stdout);
  fclose(f);
  Exit(0);
}

////////////////////////////////////////////////////////////////////////////
// response files, with the rules of GCC's libiberty (expandargv)

static bool IsSpace(int c) {
  return c == ' ' || c == '\t' || c == '\n' || c == '\v' || c == '\f' ||
         c == '\r';
}

// Splits <s> into arguments, as libiberty's buildargv() does.
static void SplitResponseFile(struct List *out, const char *s) {
  char *buf = Malloc(strlen(s) + 1);
  bool squote = false, dquote = false, bsquote = false;
  do {
    while (IsSpace(*s))
      ++s;
    if (*s) {
      char *arg = buf;
      for (; *s; ++s) {
        if (IsSpace(*s) && !squote && !dquote && !bsquote)
          break;
        if (bsquote) {
          bsquote = false;
          if (*s != '\n')
            *arg++ = *s;
        } else if (*s == '\\' && !squote &&
                   (!dquote || (s[1] && strchr("$`\"\\\n", s[1])))) {
          bsquote = true;
        } else if (squote) {
          if (*s == '\'')
            squote = false;
          else
            *arg++ = *s;
        } else if (dquote) {
          if (*s == '"')
            dquote = false;
          else
            *arg++ = *s;
        } else if (*s == '\'') {
          squote = true;
        } else if (*s == '"') {
          dquote = true;
        } else {
          *arg++ = *s;
        }
      }
      Add(out, StrNDup(buf, arg - buf));
    }
    while (IsSpace(*s))
      ++s;
  } while (*s);
  free(buf);
}

static char *ReadFile(const char *path) {
  FILE *f;
  char *p = 0;
  size_t n = 0, c = 0, got;
  if (!(f = fopen(path, "rb")))
    return 0;
  for (;;) {
    if (n + 4096 + 1 > c) {
      c = c ? c * 2 : 8192;
      if (!(p = realloc(p, c)))
        DieOom();
    }
    if (!(got = fread(p + n, 1, c - n - 1, f)))
      break;
    n += got;
  }
  bool bad = ferror(f);
  fclose(f);
  if (bad) {
    free(p);
    return 0;
  }
  p[n] = 0;
  return p;
}

// Replaces each readable @file in <args> with its contents, also in
// nested files. Returns true if it expanded any.
static bool ExpandResponseFiles(struct List *args) {
  bool expanded = false;
  unsigned limit = 2000;
  for (size_t i = 0; i < args->n;) {
    const char *a = args->p[i];
    struct stat st;
    char *text;
    if (a[0] != '@') {
      ++i;
      continue;
    }
    if (!--limit)
      Fatal("too many @-files encountered");
    if (stat(a + 1, &st)) {
      ++i;
      continue;
    }
    if (S_ISDIR(st.st_mode))
      Fatal("@-file refers to a directory");
    if (!(text = ReadFile(a + 1))) {
      ++i;
      continue;
    }
    struct List file = {0};
    SplitResponseFile(&file, text);
    free(text);
    struct List rest = {0};
    for (size_t j = 0; j < i; ++j)
      Add(&rest, args->p[j]);
    AddList(&rest, &file);
    for (size_t j = i + 1; j < args->n; ++j)
      Add(&rest, args->p[j]);
    free(args->p);
    free(file.p);
    *args = rest;
    expanded = true;  // and look at position i again: files may nest
  }
  return expanded;
}

// Writes <args> to a new temporary response file and returns its name.
// Each argument is in single quotes, which libiberty reads back verbatim.
static char *WriteResponseFile(const struct List *args) {
  const char *dir = __get_tmpdir();
  char *path = Cat3(dir && *dir ? dir : "/tmp/",
                    EndsWith(dir && *dir ? dir : "/", "/") ? "" : "/",
                    "cosmocross-XXXXXX");
  int fd = mkstemp(path);
  if (fd == -1) {
    perror(path);
    Exit(1);
  }
  tmp_rsp = path;
  FILE *f = fdopen(fd, "w");
  if (!f) {
    perror(path);
    Exit(1);
  }
  for (size_t i = 0; i < args->n; ++i) {
    fputc('\'', f);
    for (const char *s = args->p[i]; *s; ++s) {
      if (*s == '\'')
        fputs("'\\''", f);
      else
        fputc(*s, f);
    }
    fputs("'\n", f);
  }
  if (fclose(f)) {
    perror(path);
    Exit(1);
  }
  return path;
}

////////////////////////////////////////////////////////////////////////////
// command line classification

// GCC options that take their value as the next argument
static bool TakesValue(const char *a) {
  static const char *const kOptions[] = {
      "--param",     "--sysroot",     "-A",             "-B",
      "-D",          "-I",            "-L",             "-MF",
      "-MQ",         "-MT",           "-T",             "-U",
      "-Xassembler", "-Xlinker",      "-Xpreprocessor", "-aux-info",
      "-dumpbase",   "-dumpbase-ext", "-dumpdir",       "-e",
      "-idirafter",  "-imacros",      "-imultilib",     "-include",
      "-iprefix",    "-iquote",       "-isysroot",      "-isystem",
      "-iwithprefix", "-iwithprefixbefore", "-l",       "-o",
      "-u",          "-wrapper",      "-x",             "-z",
  };
  for (size_t i = 0; i < sizeof(kOptions) / sizeof(*kOptions); ++i)
    if (!strcmp(a, kOptions[i]))
      return true;
  return false;
}

// Options that only ask the compiler something. Without input files the
// driver passes them to gcc (with the target flags) instead of stopping
// with "no input files".
static bool IsQuery(const char *a) {
  return !strcmp(a, "-v") || !strcmp(a, "--version") ||
         !strcmp(a, "-dumpversion") || !strcmp(a, "-dumpfullversion") ||
         !strcmp(a, "-dumpmachine") || !strcmp(a, "-dumpspecs") ||
         StartsWith(a, "-print-") || StartsWith(a, "--print-") ||
         !strcmp(a, "-Wl,--version") || !strcmp(a, "-Wl,-v");
}

// Does gcc -c compile an input of this name (rather than ignore it)?
static bool IsSourceName(const char *path) {
  static const char *const kSuffixes[] = {
      ".c",   ".i",   ".ii", ".cc", ".cp", ".cxx", ".cpp", ".CPP",
      ".c++", ".C",   ".s",  ".S",  ".sx",
  };
  for (size_t i = 0; i < sizeof(kSuffixes) / sizeof(*kSuffixes); ++i)
    if (EndsWith(path, kSuffixes[i]))
      return true;
  return false;
}

// The object that gcc -c writes for <input> without -o: its basename,
// with the suffix replaced by .o
static char *ObjectName(const char *input) {
  const char *b = BaseName(input);
  const char *dot = strrchr(b, '.');
  return Cat(dot ? StrNDup(b, dot - b) : (char *)b, ".o");
}

// Makes a PE image as long as its section table says. objcopy -O binary
// stops at the end of the last section with contents, but the PE header
// extends .data to the page-aligned start of .bss. That differs when a
// section follows .data, e.g. an orphan section, and Windows then refuses
// the short file. Returns 0 on success, or if <path> isn't a PE image.
static int PadPeImage(const char *path) {
  unsigned char mz[64], pe[24], sh[40];
  struct stat st;
  int fd, rc = -1;
  if ((fd = open(path, O_RDWR)) == -1)
    return -1;
  if (fstat(fd, &st))
    goto Done;
  rc = 0;
  if (pread(fd, mz, sizeof(mz), 0) != sizeof(mz) || mz[0] != 'M' ||
      mz[1] != 'Z')
    goto Done;
  uint32_t lfanew = mz[60] | mz[61] << 8 | mz[62] << 16 | (uint32_t)mz[63] << 24;
  if (pread(fd, pe, sizeof(pe), lfanew) != sizeof(pe) ||
      memcmp(pe, "PE\0\0", 4))
    goto Done;
  unsigned nsections = pe[6] | pe[7] << 8;
  unsigned optsize = pe[20] | pe[21] << 8;
  uint64_t end = 0;
  for (unsigned i = 0; i < nsections; ++i) {
    if (pread(fd, sh, sizeof(sh), lfanew + 24 + optsize + i * 40ull) !=
        sizeof(sh)) {
      rc = -1;
      goto Done;
    }
    uint32_t size = sh[16] | sh[17] << 8 | sh[18] << 16 | (uint32_t)sh[19] << 24;
    uint32_t offset = sh[20] | sh[21] << 8 | sh[22] << 16 | (uint32_t)sh[23] << 24;
    if (size && offset + (uint64_t)size > end)
      end = offset + (uint64_t)size;
  }
  // the gap is less than ld's page size; a larger one is a broken header,
  // which pecheck and Windows report
  if (end > (uint64_t)st.st_size && end - st.st_size < 65536) {
    static const char zeros[4096];
    for (uint64_t off = st.st_size; off < end;) {
      size_t n = end - off < sizeof(zeros) ? end - off : sizeof(zeros);
      ssize_t got = pwrite(fd, zeros, n, off);
      if (got <= 0) {
        rc = -1;
        goto Done;
      }
      off += got;
    }
  }
Done:
  if (close(fd))
    rc = -1;
  return rc;
}

static bool IsFile(const char *path) {
  struct stat st;
  return !stat(path, &st) && S_ISREG(st.st_mode);
}

int main(int argc, char *argv[]) {
  const char *argv0 = argc > 0 && argv[0] ? argv[0] : "cosmocross";
  prog = BaseName(argv0);
  bin = FindBin(argv0);
  atexit(RemoveResponseFile);

  // use the utilities shipped alongside this compiler (mv & co. for
  // build systems; lto-wrapper looks for make)
  char *posixbin = Cat(bin, "/../posix/bin");
  struct stat st;
  if (!stat(posixbin, &st) && S_ISDIR(st.st_mode)) {
    const char *path = getenv("PATH");
    if (setenv("PATH", path && *path ? Cat3(posixbin, ":", path) : posixbin,
               1))
      DieOom();
  }

  if (argc > 1 && !strcmp(argv[1], "--help"))
    Help();

  // <arch>-unknown-cosmo-cc or <arch>-unknown-cosmo-c++
  char *name = CommandName(argv0);
  if (!strchr(name, '-')) {
    const char *exe = GetProgramExecutableName();
    if (exe && *exe)
      name = CommandName(exe);
  }
  char *dash = strchr(name, '-');
  if (!dash)
    Fatal("cosmocross must be run via cross compiler");
  arch = StrNDup(name, dash - name);
  if (strcmp(arch, "x86_64") && strcmp(arch, "aarch64"))
    Fatal(Cat(arch, ": unsupported architecture"));
  bool x86 = !strcmp(arch, "x86_64");

  struct List args = {0};
  for (int i = 1; i < argc; ++i)
    Add(&args, argv[i]);
  bool atfile = ExpandResponseFiles(&args);

  // look at the arguments and remove the ones that gcc doesn't know
  const char *mode = "";        // library mode: tiny, dbg, sysv, ...
  const char *lang = "";        // the last -x
  const char *output = 0;       // -o
  const char *opt = "";         // the last -O
  const char *crt = "crt";      // crt or crtfastmath
  enum Intent intent = kLink;
  bool sflag = false, relocatable = false, mcosmo = false, gcov = false;
  bool query = false;
  struct List inputs = {0};     // input files
  struct List objects = {0};    // what -c writes without -o
  struct List user = {0};       // the arguments for gcc
  for (size_t i = 0; i < args.n; ++i) {
    const char *a = args.p[i];
    if (TakesValue(a) && i + 1 < args.n) {
      const char *v = args.p[++i];
      if (!strcmp(a, "-o"))
        output = v;
      else if (!strcmp(a, "-x"))
        lang = v;
      Add(&user, a);
      Add(&user, v);
      continue;
    }
    if (a[0] != '-' || !a[1]) {  // an input file, or - for stdin
      Add(&inputs, a);
      if (strcmp(a, "-") && ((*lang && strcmp(lang, "none")) || IsSourceName(a)))
        Add(&objects, ObjectName(a));
      Add(&user, a);
      continue;
    }
    if (!strcmp(a, "-mtiny")) {
      mode = "tiny";
      continue;
    } else if (!strcmp(a, "-msysv")) {
      mode = "sysv";
      continue;
    } else if (!strcmp(a, "-mdbg")) {
      mode = "dbg";
      continue;
    } else if (!strcmp(a, "-moptlinux")) {
      mode = "optlinux";
      continue;
    } else if (!strcmp(a, "-mtinylinux")) {
      mode = "tinylinux";
      continue;
    } else if (!strcmp(a, "-mcosmo")) {
      mcosmo = true;
      continue;
    } else if (!strcmp(a, "-m64") || !strcmp(a, "-static-libstdc++") ||
               !strcmp(a, "-static-libgcc") || !strcmp(a, "-fpic") ||
               !strcmp(a, "-fPIC") || !strcmp(a, "-fpie") ||
               !strcmp(a, "-pie")) {
      // -fpie & co.: no position independent executables
      // https://github.com/jart/cosmopolitan/issues/1126
      continue;
    } else if (!strcmp(a, "-s")) {
      sflag = true;
      continue;
    } else if (!strcmp(a, "-shared") || !strcmp(a, "-nostdlib") ||
               !strcmp(a, "-mred-zone") || !strcmp(a, "-fsanitize=thread")) {
      fprintf(stderr, "%s: %s not supported\n", prog, a);
      Exit(1);
    } else if (!strcmp(a, "-fomit-frame-pointer")) {
      // Quoth Apple "The frame pointer register must always address a
      // valid frame record. Some functions — such as leaf functions or
      // tail calls — may opt not to create an entry in this list. As a
      // result, stack traces are always meaningful, even without debug
      // information."
      Add(&user, "-momit-leaf-frame-pointer");
      Add(&user, "-foptimize-sibling-calls");
      continue;
    }
    if (StartsWith(a, "-x")) {
      lang = a + 2;
    } else if (StartsWith(a, "-O")) {
      opt = a;
    } else if (StartsWith(a, "-o")) {
      output = a + 2;
    } else if (!strcmp(a, "-c")) {
      intent = kCompile;
    } else if (!strcmp(a, "-S")) {
      intent = kAssembly;
    } else if (!strcmp(a, "-E") || !strcmp(a, "-M") || !strcmp(a, "-MM")) {
      intent = kPreprocess;
    } else if (!strcmp(a, "-r")) {
      relocatable = true;
    } else if (!strcmp(a, "-ffast-math") ||
               !strcmp(a, "-funsafe-math-optimizations")) {
      crt = "crtfastmath";
    } else if (!strcmp(a, "-fprofile-arcs") ||
               StartsWith(a, "-fprofile-generate") ||
               !strcmp(a, "--coverage") || !strcmp(a, "-fcondition-coverage") ||
               !strcmp(a, "-fpath-coverage")) {
      // GCC's driver appends -lgcov after -lcosmo, whose no-op __gcov_*
      // stubs would win: link it first
      gcov = true;
    }
    if (IsQuery(a))
      query = true;
    Add(&user, a);
  }
  if (!strcmp(lang, "none"))
    lang = "";
  bool linux_only = !strcmp(mode, "optlinux") || !strcmp(mode, "tinylinux");
  bool cplusplus = !strcmp(lang, "c++") || !strcmp(lang, "c++-header") ||
                   (strcmp(lang, "c") && strcmp(lang, "c-header") &&
                    EndsWith(name, "++"));

  if (!inputs.n && !query)
    Fatal("no input files");

  // precompiled header mode
  if (inputs.n && intent != kPreprocess) {
    if (!*lang) {
      bool only_headers = true;
      for (size_t i = 0; i < inputs.n; ++i)
        if (!EndsWith(inputs.p[i], ".h") && !EndsWith(inputs.p[i], ".hpp"))
          only_headers = false;
      if (only_headers)
        intent = kHeader;
    } else if (!strcmp(lang, "c-header") || !strcmp(lang, "c++-header")) {
      intent = kHeader;
    }
  }

  // the flags of the script, in its order
  char *inc = Cat(bin, "/../include");
  char *lib = Cat3(bin, "/../", Cat(arch, "-linux-cosmo/lib"));
  char *modelib = *mode ? Cat3(lib, "/", mode) : lib;
  const char *cosmos = getenv("COSMOS");
  if (cosmos && !*cosmos)
    cosmos = 0;
  struct List platform = {0}, predef = {0}, cflags = {0}, cppflags = {0},
              ldflags = {0}, ldlibs = {0}, crts = {0}, precious = {0};
  Add(&platform, "-D__COSMOPOLITAN__");
  Add(&platform, "-D__COSMOCC__");
  Add(&predef, "-include");
  Add(&predef, "libc/integral/normalize.inc");
  Add(&cflags, "-fportcosmo");
  Add(&cflags, "-fno-semantic-interposition");
  if (cplusplus) {
    Add(&cppflags, "-isystem");
    Add(&cppflags, Cat(inc, "/third_party/libcxx"));
  }
  Add(&cppflags, "-fno-pie");
  Add(&cppflags, "-nostdinc");
  Add(&cppflags, "-isystem");
  Add(&cppflags, inc);
  if (cosmos)
    Add(&cppflags, Cat3("-I", cosmos, "/include"));
  Add(&ldflags, "-static");
  Add(&ldflags, "-no-pie");
  Add(&ldflags, "-nostdlib");
  Add(&ldflags, "-fuse-ld=bfd");
  Add(&ldflags, "-Wl,-z,noexecstack");
  if (cosmos)
    Add(&ldflags, Cat3("-L", cosmos, "/lib"));
  Add(&ldflags, Cat("-L", modelib));
  Add(&ldflags, Cat("-L", lib));
  if (gcov)
    Add(&ldlibs, "-lgcov");
  if (cplusplus) {
    Add(&cflags, "-std=gnu++17");
    Add(&ldlibs, "-lcxx");
  } else {
    Add(&cflags, "-std=gnu17");
    Add(&cflags, "-Wno-implicit-int");
  }
  Add(&ldlibs, "-lcosmo");
  if (x86) {
    Add(&crts, Cat(modelib, "/ape-no-modify-self.o"));
    if (!linux_only)
      Add(&cflags, "-mno-tls-direct-seg-refs");
    Add(&ldflags, Cat3("-Wl,-T,", modelib, "/ape.lds"));
    if (!linux_only)
      Add(&cppflags, "-mno-red-zone");
  } else {
    Add(&cppflags, "-fsigned-char");
    Add(&cflags, "-ffixed-x18");
    Add(&cflags, "-ffixed-x28");
    Add(&ldflags, Cat3("-Wl,-T,", modelib, "/aarch64.lds"));
  }
  Add(&crts, Cat3(modelib, "/", Cat(crt, ".o")));
  Add(&ldflags, x86 ? "-Wl,-z,common-page-size=4096"
                    : "-Wl,-z,common-page-size=16384");
  Add(&ldflags, "-Wl,-z,max-page-size=16384");
  if (relocatable)
    Add(&ldflags, "-r");
  if (mcosmo)
    Add(&cppflags, "-D_COSMO_SOURCE");
  // support --ftrace unless optimizing for size
  if (strcmp(opt, "-Os") && !linux_only && strcmp(mode, "tiny")) {
    Add(&cflags, x86 ? "-fpatchable-function-entry=18,16"
                     : "-fpatchable-function-entry=7,6");
    Add(&cflags, "-fno-inline-functions-called-once");
  }
  // maximize frame pointers unless optimizing for size
  if (strcmp(opt, "-Os") && !strcmp(mode, "tiny")) {
    Add(&cflags, "-fno-optimize-sibling-calls");
    Add(&cflags, "-mno-omit-leaf-frame-pointer");
  }
  if (strcmp(opt, "-O3") && !linux_only)
    Add(&cflags, "-fno-schedule-insns2");
  Add(&precious, "-fno-omit-frame-pointer");

  // x86_64 compiles go through tlscc, which rewrites %fs accesses
  bool tlscc = x86 && !linux_only && inputs.n &&
               (intent == kCompile || intent == kAssembly);

  // gcc gets the user's arguments through a response file if they came
  // in one, which keeps the command line short (Windows has a limit) and
  // makes gcc use response files for its own children too. tlscc reads
  // no response files, so it gets them expanded.
  struct List userargs = {0};
  if (atfile && !tlscc) {
    signal(SIGINT, OnTerminatingSignal);
    signal(SIGTERM, OnTerminatingSignal);
    signal(SIGHUP, OnTerminatingSignal);
    signal(SIGQUIT, OnTerminatingSignal);
    Add(&userargs, Cat("@", WriteResponseFile(&user)));
  } else {
    userargs = user;
  }

  const char *cc = Tool(Cat(arch, cplusplus ? "-linux-cosmo-g++"
                                             : "-linux-cosmo-gcc"));
  struct List cmd = {0};
  if (tlscc)
    Add(&cmd, Tool("tlscc"));
  Add(&cmd, cc);
  if (!inputs.n) {
    // a query: gcc answers with the flags that select our target. The
    // -Wl, flags stay out: gcc counts them as linker inputs, and would
    // then link after -v.
    AddList(&cmd, &platform);
    AddList(&cmd, &cflags);
    AddList(&cmd, &cppflags);
    AddList(&cmd, &userargs);
    for (size_t i = 0; i < ldflags.n; ++i)
      if (!StartsWith(ldflags.p[i], "-Wl,"))
        Add(&cmd, ldflags.p[i]);
    Exit(Run(argv, &cmd));
  } else if (intent == kPreprocess) {
    AddList(&cmd, &platform);
    AddList(&cmd, &cppflags);
    AddList(&cmd, &userargs);
  } else if (intent != kLink) {
    AddList(&cmd, &platform);
    AddList(&cmd, &predef);
    AddList(&cmd, &cflags);
    AddList(&cmd, &cppflags);
    AddList(&cmd, &userargs);
    AddList(&cmd, &precious);
  } else {
    AddList(&cmd, &platform);
    AddList(&cmd, &predef);
    AddList(&cmd, &cflags);
    AddList(&cmd, &cppflags);
    AddList(&cmd, &crts);
    AddList(&cmd, &userargs);
    AddList(&cmd, &ldflags);
    AddList(&cmd, &ldlibs);
    AddList(&cmd, &precious);
  }
  int rc;
  if ((rc = Run(argv, &cmd)))
    Exit(rc);

  // fix up what the compiler or linker wrote
  if (intent != kCompile && intent != kLink)
    Exit(0);
  struct List outputs = {0};
  if (output)
    Add(&outputs, output);
  else if (intent == kCompile)
    outputs = objects;
  else
    Add(&outputs, "a.out");
  for (size_t i = 0; i < outputs.n; ++i) {
    const char *out = outputs.p[i];
    if (!IsFile(out))
      continue;
    struct List fixup = {0};
    Add(&fixup, Tool("fixupobj"));
    Add(&fixup, out);
    if ((rc = Run(argv, &fixup)))
      Exit(rc);
    if (intent != kLink)
      continue;
    if (EndsWith(out, ".com") || EndsWith(out, ".exe")) {
      // cosmocc -o foo.com ...
      // -> foo.com (ape)
      // -> foo.com.dbg (elf)
      char *dbg = Cat(out, ".dbg");
      if (rename(out, dbg)) {
        fprintf(stderr, "%s: rename %s to %s: %s\n", prog, out, dbg,
                strerror(errno));
        Exit(1);
      }
      struct List objcopy = {0};
      Add(&objcopy, Tool(Cat(arch, "-linux-cosmo-objcopy")));
      Add(&objcopy, "-S");
      if (x86) {
        Add(&objcopy, "-O");
        Add(&objcopy, "binary");
      }
      Add(&objcopy, dbg);
      Add(&objcopy, out);
      if ((rc = Run(argv, &objcopy)))
        Exit(rc);
      if (x86 && PadPeImage(out)) {
        fprintf(stderr, "%s: %s: %s\n", prog, out, strerror(errno));
        Exit(1);
      }
      struct List zipcopy = {0};
      Add(&zipcopy, Tool("zipcopy"));
      Add(&zipcopy, dbg);
      Add(&zipcopy, out);
      if ((rc = Run(argv, &zipcopy)))
        Exit(rc);
    } else if (sflag) {
      struct List strip = {0};
      Add(&strip, Tool(Cat(arch, "-linux-cosmo-strip")));
      Add(&strip, out);
      if ((rc = Run(argv, &strip)))
        Exit(rc);
    }
  }
  Exit(0);
}
