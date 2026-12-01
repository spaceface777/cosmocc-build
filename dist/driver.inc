// driver.inc: what the compiler drivers fatcosmocc.c (fatcosmocc, fatcosmoc++) and
// cosmocross.c (<arch>-unknown-cosmo-cc and -c++ with GCC) share: finding
// their own directory and its programs, $BUILDLOG, starting programs with
// posix_spawn(), response files, and the command line's classification.
// Each driver includes it after the C library's headers, and sets prog and
// bin first thing in main().

// (not every driver uses every helper)
#pragma GCC diagnostic ignored "-Wunused-function"

char *GetProgramExecutableName(void);  // libc/cosmo.h
char *__get_tmpdir(void);              // libc/runtime/runtime.h

extern char **environ;

struct List {
  size_t n, c;
  const char **p;
};

static const char *prog;    // basename of argv[0], for messages
static char *bin;           // the directory of this program

__attribute__((__noreturn__)) static void Fatal(const char *msg) {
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
