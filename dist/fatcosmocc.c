// cosmocc, cosmoc++: the fat cosmocc compiler driver, for clang.
//
// It builds each input for x86-64 and for arm64 with the per-architecture
// compilers <arch>-unknown-cosmo-cc and -c++, which are clang (patches/llvm,
// NOTES.md), and links both into one Actually Portable Executable with
// apelink. As upstream's cosmocc script did: arm64's objects and archives are
// .aarch64/<name> beside x86-64's, -L<dir> is <dir>/.aarch64 for arm64, a link
// to foo also leaves foo.com.dbg and foo.aarch64.elf, and -Xx86_64<flags> and
// -Xaarch64<flags> are for one architecture. Everything else, such as the
// library modes, is the per-architecture compiler's. Every argument stays one
// array element, so paths with spaces work, and children start with
// posix_spawn(), without a shell. bundle.sh builds it.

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

static const char *prog;    // basename of argv[0], for messages
static char *bin;           // the directory of this program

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
// and the compiler is a toolchain. A command found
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

static void Exit(int rc) {
  exit(rc);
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


////////////////////////////////////////////////////////////////////////////
// the fat build

// <dir>/.aarch64/<name> for <path> = <dir>/<name>, creating the directory
static char *Mangle(const char *path) {
  const char *b = BaseName(path);
  char *dir = StrNDup(path, b - path);  // "" or "dir/"
  char *sub = Cat(dir, ".aarch64");
  struct stat st;
  if (stat(sub, &st) && mkdir(sub, 0755) && errno != EEXIST) {
    fprintf(stderr, "%s: %s: %s\n", prog, sub, strerror(errno));
    Exit(1);
  }
  return Cat3(sub, "/", b);
}

static bool IsLinkInput(const char *path) {
  return EndsWith(path, ".o") || EndsWith(path, ".a");
}

// Adds the words of <s> (as -Xx86_64"-mavx -mfma" gives them) to <l>
static void AddWords(struct List *l, const char *s) {
  while (*s) {
    while (*s == ' ')
      ++s;
    size_t n = strcspn(s, " ");
    if (n)
      Add(l, StrNDup(s, n));
    s += n;
  }
}

static char *TempFile(void) {
  const char *dir = __get_tmpdir();
  char *path = Cat3(dir && *dir ? dir : "/tmp/",
                    EndsWith(dir && *dir ? dir : "/", "/") ? "" : "/",
                    "fatcosmocc-XXXXXX");
  int fd = mkstemp(path);
  if (fd == -1) {
    perror(path);
    Exit(1);
  }
  close(fd);
  return path;
}

// Starts <cmd>, with its standard error in <errfile> unless that is null
static int Start(char **argv, const struct List *cmd, const char *errfile) {
  int pid, err;
  posix_spawnattr_t attr;
  posix_spawn_file_actions_t fa;
  LogCommand(argv, cmd);
  posix_spawnattr_init(&attr);
  posix_spawnattr_setflags(&attr, POSIX_SPAWN_USEVFORK);
  posix_spawn_file_actions_init(&fa);
  if (errfile)
    posix_spawn_file_actions_addopen(&fa, 2, errfile, O_WRONLY | O_TRUNC, 0644);
  err = posix_spawn(&pid, cmd->p[0], &fa, &attr, (char **)cmd->p, environ);
  posix_spawn_file_actions_destroy(&fa);
  posix_spawnattr_destroy(&attr);
  if (err) {
    fprintf(stderr, "%s: %s: %s\n", prog, cmd->p[0], strerror(err));
    return -1;
  }
  return pid;
}

static int Wait(int pid) {
  int ws;
  if (pid == -1)
    return 127;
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

// Runs the x86-64 and the arm64 command at once. Shows arm64's messages
// only if x86-64 succeeded and arm64 didn't, as the script did: the same
// warnings twice would be noise.
static int RunBoth(char **argv, const struct List *x86, const struct List *arm,
                   const char *what) {
  char *errfile = TempFile();
  int pid1 = Start(argv, x86, 0);
  int pid2 = Start(argv, arm, errfile);
  int rc1 = Wait(pid1);
  int rc2 = Wait(pid2);
  if (!rc1 && rc2) {
    fprintf(stderr, "%s: x86_64 succeeded but aarch64 failed to %s\n", prog,
            what);
    char *text = ReadFile(errfile);
    if (text)
      fputs(text, stderr);
  }
  unlink(errfile);
  return rc1 ? rc1 : rc2;
}

int main(int argc, char *argv[]) {
  const char *argv0 = argc > 0 && argv[0] ? argv[0] : "cosmocc";
  prog = BaseName(argv0);
  bin = FindBin(argv0);

  if (argc > 1 && !strcmp(argv[1], "--help"))
    Help();

  // cosmoc++ and unknown-unknown-cosmo-c++ build C++
  bool cplusplus = !!strstr(CommandName(argv0), "++");
  const char *x86cc = Tool(cplusplus ? "x86_64-unknown-cosmo-c++"
                                     : "x86_64-unknown-cosmo-cc");
  const char *armcc = Tool(cplusplus ? "aarch64-unknown-cosmo-c++"
                                     : "aarch64-unknown-cosmo-cc");

  struct List args = {0};
  for (int i = 1; i < argc; ++i)
    Add(&args, argv[i]);
  ExpandResponseFiles(&args);

  // flags for both architectures, the inputs, and what the command asks
  struct List common = {0}, x86only = {0}, armonly = {0}, inputs = {0};
  const char *output = 0, *depfile = 0, *vector = "linux+mac+windows";
  bool compile = false, preprocess = false, relocatable = false;
  bool strip = false, check_pe = true;
  for (size_t i = 0; i < args.n; ++i) {
    const char *a = args.p[i];
    if (TakesValue(a) && i + 1 < args.n) {
      const char *v = args.p[++i];
      if (!strcmp(a, "-o")) {
        output = v;
      } else if (!strcmp(a, "-MF")) {
        depfile = v;
      } else {
        Add(&common, a);
        Add(&common, v);
      }
      continue;
    }
    if ((a[0] != '-' || !a[1])) {  // an input, or - for stdin
      Add(&inputs, a);
      continue;
    }
    if (StartsWith(a, "-Xx86_64")) {
      AddWords(&x86only, a + 8);
    } else if (StartsWith(a, "-Xaarch64")) {
      AddWords(&armonly, a + 9);
    } else if (StartsWith(a, "-o")) {
      output = a + 2;
    } else if (StartsWith(a, "-MF")) {
      depfile = a + 3;
    } else if (!strcmp(a, "-s")) {
      strip = true;  // apelink strips; the .dbg and .elf keep their symbols
    } else if (!strcmp(a, "-save-temps")) {
      // both compilers would write the same temporary files
    } else if (!strcmp(a, "-march=native")) {
      Fatal("-march=native can't be used when building fat binaries");
    } else {
      if (!strcmp(a, "-c"))
        compile = true;
      else if (!strcmp(a, "-S"))
        Fatal("assembly generation only supported with ARCH-unknown-cosmo-cc "
              "compilers");
      else if (!strcmp(a, "-E") || !strcmp(a, "-M") || !strcmp(a, "-MM"))
        preprocess = true;
      else if (!strcmp(a, "-r"))
        relocatable = true;
      else if (!strcmp(a, "-msysv"))
        vector = "linux+mac", check_pe = false;
      else if (!strcmp(a, "-moptlinux") || !strcmp(a, "-mtinylinux"))
        vector = "linux", check_pe = false;
      Add(&common, a);
    }
  }
  Add(&common, "-D__FATCOSMOCC__");

  // a query or preprocessing: the x86-64 compiler's answer
  if (preprocess || !inputs.n) {
    struct List cmd = {0};
    Add(&cmd, x86cc);
    AddList(&cmd, &common);
    AddList(&cmd, &x86only);
    if (output) {
      Add(&cmd, "-o");
      Add(&cmd, output);
    }
    if (depfile) {
      Add(&cmd, "-MF");
      Add(&cmd, depfile);
    }
    AddList(&cmd, &inputs);
    Exit(Run(argv, &cmd));
  }

  // the commands for both architectures, without inputs and outputs yet
  struct List x86 = {0}, arm = {0};
  Add(&x86, x86cc);
  AddList(&x86, &common);
  AddList(&x86, &x86only);
  Add(&arm, armcc);
  for (size_t i = 0; i < common.n; ++i) {
    const char *a = common.p[i];
    if (!strcmp(a, "-L") && i + 1 < common.n) {
      Add(&arm, a);
      Add(&arm, Cat(common.p[++i], "/.aarch64"));
    } else if (StartsWith(a, "-L")) {
      Add(&arm, Cat(a, "/.aarch64"));
    } else {
      Add(&arm, a);
    }
  }
  AddList(&arm, &armonly);

  // objects: each source alone without -o, as the compilers name them
  if (compile) {
    if (!output && inputs.n > 1) {
      int rc = 0;
      for (size_t i = 0; i < inputs.n && !rc; ++i) {
        if (!IsSourceName(inputs.p[i]))
          continue;
        struct List a = {0}, b = {0};
        AddList(&a, &x86);
        AddList(&b, &arm);
        char *obj = ObjectName(inputs.p[i]);
        Add(&a, "-o"), Add(&a, obj), Add(&a, inputs.p[i]);
        Add(&b, "-o"), Add(&b, Mangle(obj)), Add(&b, inputs.p[i]);
        if (depfile)
          Fatal("-MF with several inputs and no -o");
        rc = RunBoth(argv, &a, &b, "build object");
      }
      Exit(rc);
    }
    const char *obj = output ? output : ObjectName(inputs.p[0]);
    Add(&x86, "-o"), Add(&x86, obj);
    Add(&arm, "-o"), Add(&arm, Mangle(obj));
    if (depfile) {
      Add(&x86, "-MF"), Add(&x86, depfile);
      Add(&arm, "-MF"), Add(&arm, Mangle(depfile));
    }
    AddList(&x86, &inputs);
    AddList(&arm, &inputs);
    Exit(RunBoth(argv, &x86, &arm, "build object"));
  }

  // a link: arm64 links arm64's objects and archives
  for (size_t i = 0; i < inputs.n; ++i) {
    const char *in = inputs.p[i];
    Add(&x86, in);
    if (IsLinkInput(in)) {
      char *m = Mangle(in);
      struct stat st;
      if (stat(m, &st)) {
        fprintf(stderr, "%s: fatal error: %s: linker input missing "
                "concomitant %s file\n", prog, in, m);
        Exit(1);
      }
      Add(&arm, m);
    } else {
      Add(&arm, in);
    }
  }
  if (depfile) {
    Add(&x86, "-MF"), Add(&x86, depfile);
    Add(&arm, "-MF"), Add(&arm, Mangle(depfile));
  }

  // a relocatable link: one object for each architecture
  if (relocatable) {
    if (!output)
      Fatal("-r needs -o");
    Add(&x86, "-o"), Add(&x86, output);
    Add(&arm, "-o"), Add(&arm, Mangle(output));
    Exit(RunBoth(argv, &x86, &arm, "link object"));
  }

  // an executable: foo.com.dbg and foo.aarch64.elf, then one APE
  if (!output)
    output = "a.out";
  char *base = StrNDup(output, strlen(output) - (EndsWith(output, ".com") ? 4 : 0));
  char *dbg = Cat(base, ".com.dbg"), *elf = Cat(base, ".aarch64.elf");
  Add(&x86, "-o"), Add(&x86, dbg);
  Add(&arm, "-o"), Add(&arm, elf);
  int rc = RunBoth(argv, &x86, &arm, "link executable");
  if (rc)
    Exit(rc);
  struct List ape = {0};
  Add(&ape, Tool("apelink"));
  Add(&ape, "-V"), Add(&ape, vector);
  Add(&ape, "-l"), Add(&ape, Tool("ape-x86_64.elf"));
  Add(&ape, "-l"), Add(&ape, Tool("ape-aarch64.elf"));
  Add(&ape, "-M"), Add(&ape, Tool("ape-m1.c"));
  Add(&ape, "-o"), Add(&ape, output);
  if (strip)
    Add(&ape, "-s");
  Add(&ape, dbg);
  Add(&ape, elf);
  if ((rc = Run(argv, &ape)))
    Exit(rc);
  if (check_pe) {
    struct List pe = {0};
    Add(&pe, Tool("pecheck"));
    Add(&pe, output);
    rc = Run(argv, &pe);
  }
  Exit(rc);
}
