// cosmocc-env: installs a cosmocc bundle's command aliases and APE loader, and prints the
// environment that activates the bundle in sh, fish, cmd or PowerShell.
//
//   cosmocc-env.exe install [--force] [--no-home-loader] [--copy]
//   cosmocc-env.exe check
//   cosmocc-env.exe activate sh|fish|cmd|pwsh [--path=prepend|replace]
//   cosmocc-env.exe deactivate sh|fish|cmd|pwsh
//   cosmocc-env.exe run [--path=prepend|replace] [--] command [argument...]
//
// --path MODE (two words) is the same as --path=MODE: cmd's for /f, which activate.bat runs the
// program in, splits an argument at "=".
//
// The bundle root is the parent of this program's directory. `install` is the only command
// that writes. It writes the aliases of share/cosmocc/aliases, bin/ape (Unix), the user's
// $HOME/.ape-<version> if absent (Unix), and the stamp share/cosmocc/installed.
#include <cosmo.h>
#include <libc/dce.h>
#include <errno.h>
#include <fcntl.h>
#include <limits.h>
#include <stdarg.h>
#include <stdbool.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/stat.h>
#include <unistd.h>
#ifdef __x86_64__
#include <libc/nt/process.h>
#endif

#define MANIFEST     "share/cosmocc/aliases"
#define STAMP        "share/cosmocc/installed"
#define APE_VERSION  "1.12"      // the loader name that cosmo's execve() tries (ape/ape.h)
#define DEFAULT_MODE "prepend"   // interactive PATH policy; CI passes --path=replace

// The environment that activation changes. A variable is set to the bundle root, to the
// computed PATH, or to a fixed value, or it is unset.
enum how { ROOT, SEARCH_PATH, VALUE, UNSET };
static const struct var {
  const char *name;
  enum how how;
  const char *value;
} kVars[] = {
    {"PATH", SEARCH_PATH},
    {"COSMOCC_ACTIVE", ROOT},
    {"COSMOCC_TOOLCHAIN_PATH", ROOT},
    {"PYTHONNOUSERSITE", VALUE, "1"},  // the curated Python's isolation
    {"PYTHONHOME", UNSET},
    {"PYTHONPATH", UNSET},
};
#define NVARS (sizeof(kVars) / sizeof(kVars[0]))

// Bookkeeping: _COSMOCC_SAVED marks an active environment, _COSMOCC_OLD_<name> keeps a value
// that activation replaced, and _COSMOCC_UNSET lists the names that were unset before it.
#define SAVED_MARK "_COSMOCC_SAVED"
#define OLD_PREFIX "_COSMOCC_OLD_"
#define UNSET_LIST "_COSMOCC_UNSET"
// The last line of a cmd activation sets it: for /f hides the program's exit status, so
// activate.bat tells a failed activation by its absence, and then unsets it.
#define CMD_DONE "_COSMOCC_ACTIVATED"

static const char *prog = "cosmocc-env";
static char root[PATH_MAX];
// what a failed activation prints for the shell that runs its output: sh's eval
// "$(cosmocc-env activate sh)" can't see the program's exit status
static const char *failed_code = "";

__attribute__((__noreturn__)) static void die(const char *fmt, ...) {
  va_list va;
  va_start(va, fmt);
  fprintf(stderr, "%s: ", prog);
  vfprintf(stderr, fmt, va);
  fputc('\n', stderr);
  va_end(va);
  fputs(failed_code, stdout);
  exit(1);
}

static void *xmalloc(size_t n) {
  void *p = malloc(n ? n : 1);
  if (!p)
    die("out of memory");
  return p;
}

static char *xstrdup(const char *s) {
  return strcpy(xmalloc(strlen(s) + 1), s);
}

static char *cat(const char *a, const char *b, const char *c) {
  size_t n = strlen(a), m = strlen(b), k = strlen(c);
  char *s = xmalloc(n + m + k + 1);
  memcpy(s, a, n);
  memcpy(s + n, b, m);
  memcpy(s + n + m, c, k + 1);
  return s;
}

static char *at_root(const char *rel) {
  return cat(root, "/", rel);
}

static void find_root(void) {
  char *exe = GetProgramExecutableName();
  char *r, *s;
  if (!exe || !*exe)
    die("cannot find my own path");
  // realpath() fails under Wine (ERROR_NOT_A_REPARSE_POINT); the libc's name is absolute.
  if (!(r = realpath(exe, 0))) {
    if (*exe != '/')
      die("%s: %s", exe, strerror(errno));
    r = xstrdup(exe);
  }
  for (int i = 0; i < 2; ++i) {  // strip /cosmocc-env.exe and /bin
    if (!(s = strrchr(r, '/')))
      die("unexpected location %s", r);
    *s = 0;
  }
  if (!*r)
    strcpy(r, "/");
  if (strlen(r) >= sizeof(root))
    die("path too long");
  strcpy(root, r);
  free(r);
}

////////////////////////////////////////////////////////////////////////////////
// install and check

struct alias {
  char *path;    // bundle-relative
  char *target;  // bundle-relative, or the loader's basename for bin/ape
  char *method;  // what exists or was made: symlink, hardlink, copy
};

struct list {
  struct alias *p;
  size_t n, c;
};

static void push(struct list *l, const char *path, const char *target) {
  if (l->n == l->c) {
    l->c = l->c ? l->c * 2 : 64;
    if (!(l->p = realloc(l->p, l->c * sizeof(*l->p))))
      die("out of memory");
  }
  l->p[l->n].path = xstrdup(path);
  l->p[l->n].target = target ? xstrdup(target) : 0;
  l->p[l->n].method = 0;
  l->n++;
}

static struct alias *lookup(struct list *l, const char *path) {
  for (size_t i = 0; i < l->n; ++i)
    if (!strcmp(l->p[i].path, path))
      return l->p + i;
  return 0;
}

static char *slurp(const char *path, size_t *n) {
  FILE *f;
  char *s;
  long size;
  if (!(f = fopen(path, "rb")))
    return 0;
  if (fseek(f, 0, SEEK_END) || (size = ftell(f)) < 0 || fseek(f, 0, SEEK_SET))
    die("%s: %s", path, strerror(errno));
  s = xmalloc(size + 1);
  if (fread(s, 1, size, f) != (size_t)size)
    die("%s: read error", path);
  s[size] = 0;
  fclose(f);
  if (n)
    *n = size;
  return s;
}

// FNV-1a, to notice a changed manifest in the stamp.
static unsigned long long fnv(const char *s, size_t n) {
  unsigned long long h = 0xcbf29ce484222325ull;
  while (n--)
    h = (h ^ (unsigned char)*s++) * 0x100000001b3ull;
  return h;
}

static unsigned long long manifest_sum;

// Reads the aliases of this host: lines of "alias<TAB>target<TAB>all|unix|windows".
static void read_manifest(struct list *l) {
  size_t n;
  char *path = at_root(MANIFEST);
  char *s = slurp(path, &n), *line, *next, *f[3];
  if (!s)
    die("%s: %s", path, strerror(errno));
  manifest_sum = fnv(s, n);
  for (line = s; *line; line = next) {
    int k = 0;
    if ((next = strchr(line, '\n')))
      *next++ = 0;
    else
      next = line + strlen(line);
    if (!*line || *line == '#')
      continue;
    for (char *p = line; k < 3; ++k) {
      f[k] = p;
      if ((p = strchr(p, '\t')))
        *p++ = 0;
      else if (k < 2)
        die("%s: bad line: %s", path, line);
      else
        break;
    }
    if (!strcmp(f[2], "all") || !strcmp(f[2], IsWindows() ? "windows" : "unix"))
      push(l, f[0], f[1]);
    else if (strcmp(f[2], "unix") && strcmp(f[2], "windows"))
      die("%s: bad system '%s'", path, f[2]);
  }
  free(s);
  free(path);
}

// Reads the aliases that an earlier install made, from its stamp.
static void read_stamp(struct list *l) {
  char *path = at_root(STAMP), *s, *line, *next;
  if (!(s = slurp(path, 0))) {
    free(path);
    return;
  }
  for (line = s; *line; line = next) {
    if ((next = strchr(line, '\n')))
      *next++ = 0;
    else
      next = line + strlen(line);
    if (!strncmp(line, "alias\t", 6)) {
      char *a = line + 6, *m = strchr(a, '\t');
      if (m)
        *m++ = 0;
      push(l, a, m ? m : "");  // the target field holds the method here
    }
  }
  free(s);
  free(path);
}

// The relative path from the directory of `from` to `to`, both bundle-relative.
static char *relative(const char *from, const char *to) {
  size_t i = 0, common = 0;
  for (; from[i] && from[i] == to[i]; ++i)
    if (from[i] == '/')
      common = i + 1;
  size_t ups = 0;
  for (const char *p = from + common; *p; ++p)
    ups += *p == '/';
  char *r = xmalloc(ups * 3 + strlen(to + common) + 1), *p = r;
  while (ups--)
    p = stpcpy(p, "../");
  strcpy(p, to + common);
  return r;
}

static bool same_content(const char *a, const char *b) {
  bool same = false;
  int x = open(a, O_RDONLY), y = open(b, O_RDONLY);
  if (x != -1 && y != -1) {
    static char p[65536], q[65536];
    for (;;) {
      ssize_t n = read(x, p, sizeof(p)), m = n > 0 ? read(y, q, n) : read(y, q, 1);
      if (n < 0 || m != (n > 0 ? n : 0))
        break;
      if (!n) {
        same = true;
        break;
      }
      if (memcmp(p, q, n))
        break;
    }
  }
  if (x != -1)
    close(x);
  if (y != -1)
    close(y);
  return same;
}

static int copy_file(const char *from, const char *to, mode_t mode) {
  static char buf[65536];
  char *tmp = cat(to, ".cosmocc-tmp", "");
  int x, y, rc = -1;
  ssize_t n;
  if ((x = open(from, O_RDONLY)) == -1)
    goto done;
  if ((y = open(tmp, O_WRONLY | O_CREAT | O_TRUNC, mode)) == -1) {
    close(x);
    goto done;
  }
  while ((n = read(x, buf, sizeof(buf))) > 0)
    if (write(y, buf, n) != n) {
      n = -1;
      break;
    }
  close(x);
  if (close(y) || n < 0 || chmod(tmp, mode) || rename(tmp, to)) {
    unlink(tmp);
    goto done;
  }
  rc = 0;
done:
  free(tmp);
  return rc;
}

// Did an earlier install make what is at this alias's place? Only if it still has the form
// that the stamp records: a file that replaced a symbolic link, say, is someone else's.
static bool ours(struct list *old, const char *rel) {
  struct alias *o = lookup(old, rel);
  struct stat st;
  char *path;
  bool r = false;
  if (!o)
    return false;
  path = at_root(rel);
  if (!lstat(path, &st)) {
    if (!strcmp(o->target, "symlink"))
      r = S_ISLNK(st.st_mode);
    else if (!strcmp(o->target, "hardlink"))
      r = S_ISREG(st.st_mode) && st.st_nlink > 1;
    else if (!strcmp(o->target, "copy"))
      r = S_ISREG(st.st_mode);
  }
  free(path);
  return r;
}

enum state { MISSING, CORRECT, WRONG };

// Is the alias there as it should be? Sets a->method to what is there.
static enum state examine(struct alias *a, bool loader) {
  struct stat st, tt;
  char *path = at_root(a->path), *target, *want;
  enum state s = WRONG;
  target = loader ? cat(root, "/bin/", a->target) : at_root(a->target);
  want = loader ? xstrdup(a->target) : relative(a->path, a->target);
  if (lstat(path, &st)) {
    s = errno == ENOENT ? MISSING : WRONG;
  } else if (S_ISLNK(st.st_mode)) {
    char buf[PATH_MAX];
    ssize_t n = readlink(path, buf, sizeof(buf) - 1);
    if (n >= 0) {
      buf[n] = 0;
      if (!strcmp(buf, want) && !IsWindows()) {
        s = CORRECT;
        a->method = "symlink";
      }
    }
  } else if (S_ISREG(st.st_mode) && IsWindows() && !stat(target, &tt)) {
    if (st.st_dev == tt.st_dev && st.st_ino == tt.st_ino) {
      s = CORRECT;
      a->method = "hardlink";
    } else if (same_content(path, target)) {
      s = CORRECT;
      a->method = "copy";
    }
  }
  free(path);
  free(target);
  free(want);
  return s;
}

static long long copied_bytes;
static size_t copied_files;

static void make_alias(struct alias *a, bool loader, bool force_copy) {
  struct stat st;
  char *path = at_root(a->path);
  char *target = loader ? cat(root, "/bin/", a->target) : at_root(a->target);
  if (unlink(path) && errno != ENOENT)
    die("%s: %s", path, strerror(errno));
  if (!IsWindows()) {
    char *rel = loader ? xstrdup(a->target) : relative(a->path, a->target);
    if (symlink(rel, path))
      die("%s: %s", path, strerror(errno));
    free(rel);
    a->method = "symlink";
  } else if (!force_copy && !link(target, path)) {
    a->method = "hardlink";
  } else {
    if (stat(target, &st) || copy_file(target, path, st.st_mode & 0777))
      die("%s: cannot link or copy %s: %s", path, target, strerror(errno));
    copied_bytes += st.st_size;
    copied_files++;
    a->method = "copy";
  }
  free(path);
  free(target);
}

// The host's APE loader in bin/, for bin/ape and $HOME/.ape-<version>. On macOS the universal
// one: Rosetta can run this program, and a native program finds the same file.
static const char *host_loader(void) {
  if (IsXnu())
    return "ape.macho";
#ifdef __aarch64__
  return "ape-aarch64.elf";
#else
  return "ape-x86_64.elf";
#endif
}

static int install(int argc, char **argv, bool check_only) {
  bool force = false, home_loader = !check_only, force_copy = false;
  struct list want = {0}, old = {0};
  size_t conflicts = 0, missing = 0;
  for (int i = 0; i < argc; ++i) {
    if (!strcmp(argv[i], "--force"))
      force = true;
    else if (!strcmp(argv[i], "--no-home-loader"))
      home_loader = false;
    else if (!strcmp(argv[i], "--copy"))
      force_copy = true;  // test the copy fallback
    else
      die("unknown option %s", argv[i]);
  }

  read_manifest(&want);
  size_t naliases = want.n;
  if (!IsWindows()) {
    char *src = cat(root, "/bin/", host_loader());
    if (access(src, X_OK))
      die("%s: %s (the release has no APE loader for this system)", src, strerror(errno));
    free(src);
    push(&want, "bin/ape", host_loader());
  }
  read_stamp(&old);

  // Look first, then write: an unrelated file at an alias's place stops the installation.
  for (size_t i = 0; i < want.n; ++i) {
    struct alias *a = want.p + i;
    bool loader = i >= naliases;
    struct stat st;
    char *target = loader ? cat(root, "/bin/", a->target) : at_root(a->target);
    if (lstat(target, &st) || !S_ISREG(st.st_mode))
      die("%s: the manifest's target is not a file", target);
    free(target);
    switch (examine(a, loader)) {
      case CORRECT:
        break;
      case MISSING:
        missing++;
        if (check_only)
          fprintf(stderr, "%s: missing: %s\n", prog, a->path);
        break;
      case WRONG:
        if (check_only) {
          fprintf(stderr, "%s: wrong: %s\n", prog, a->path);
          missing++;
        } else if (!force && !ours(&old, a->path)) {
          fprintf(stderr, "%s: conflict: %s/%s is not an alias that %s made\n", prog, root,
                  a->path, prog);
          conflicts++;
        }
        break;
    }
  }
  if (check_only) {
    if (missing)
      die("%zu aliases are missing or wrong; run install", missing);
    return 0;
  }
  if (conflicts)
    die("%zu conflicts; move those files away, or use --force to replace them", conflicts);

  for (size_t i = 0; i < want.n; ++i) {
    struct alias *a = want.p + i;
    bool loader = i >= naliases;
    if (examine(a, loader) != CORRECT)
      make_alias(a, loader, force_copy);
  }

  // Remove the aliases of an earlier manifest.
  for (size_t i = 0; i < old.n; ++i) {
    if (!lookup(&want, old.p[i].path) && ours(&old, old.p[i].path)) {
      char *path = at_root(old.p[i].path);
      if (unlink(path) && errno != ENOENT)
        fprintf(stderr, "%s: warning: %s: %s\n", prog, path, strerror(errno));
      free(path);
    }
  }

  // Cosmo's execve() tries $HOME/.ape-<version> before it falls back to a shell. Never replace
  // an existing one: any loader of that version works.
  const char *home = getenv("HOME");
  char *home_path = 0;
  const char *home_state = "skipped";
  if (!IsWindows() && home_loader && home && *home) {
    struct stat st;
    home_path = cat(home, "/.ape-", APE_VERSION);
    if (!lstat(home_path, &st)) {
      home_state = "kept";
    } else {
      char *src = cat(root, "/bin/", host_loader());
      char *tmp = cat(home_path, ".cosmocc-tmp", "");
      if (copy_file(src, tmp, 0755) || link(tmp, home_path)) {
        fprintf(stderr, "%s: warning: %s: %s\n", prog, home_path, strerror(errno));
        home_state = "failed";
      } else {
        home_state = "created";
      }
      unlink(tmp);
      free(src);
      free(tmp);
    }
  }

  char *stamp = at_root(STAMP), *tmp = cat(stamp, ".tmp", "");
  FILE *f = fopen(tmp, "w");
  if (!f)
    die("%s: %s", tmp, strerror(errno));
  fprintf(f, "# written by %s install; the aliases it made, for the next install\n", prog);
  fprintf(f, "manifest\t%016llx\n", manifest_sum);
  fprintf(f, "system\t%s\n", IsWindows() ? "windows" : IsXnu() ? "xnu" : "unix");
  for (size_t i = 0; i < want.n; ++i)
    fprintf(f, "alias\t%s\t%s\n", want.p[i].path, want.p[i].method);
  if (home_path)
    fprintf(f, "home_loader\t%s\t%s\n", home_path, home_state);
  if (fclose(f) || rename(tmp, stamp))
    die("%s: %s", stamp, strerror(errno));

  printf("%s: %zu aliases in %s\n", prog, want.n, root);
  if (home_path && !strcmp(home_state, "created"))
    printf("%s: installed the APE loader as %s\n", prog, home_path);
  if (copied_files)
    fprintf(stderr,
            "%s: warning: no hard links here: %zu aliases are copies "
            "(%.0f MiB more)\n",
            prog, copied_files, copied_bytes / 1048576.);
  return 0;
}

////////////////////////////////////////////////////////////////////////////////
// activate, deactivate and run

enum shell { SH, FISH, CMD, PWSH, RUN };

static enum shell parse_shell(const char *s) {
  if (!strcmp(s, "sh"))
    return SH;
  if (!strcmp(s, "fish"))
    return FISH;
  if (!strcmp(s, "cmd"))
    return CMD;
  if (!strcmp(s, "pwsh"))
    return PWSH;
  die("unknown shell '%s' (sh, fish, cmd or pwsh)", s);
}

static bool native;  // print Windows paths for cmd and PowerShell

// The current value of a variable. In cmd and PowerShell, the exact Windows value: the libc
// gives this program Windows paths in its own spelling (/C/x:/C/y).
static char *get(const char *name) {
#ifdef __x86_64__
  if (native && IsWindows()) {
    char16_t wname[256], wval[32767];
    size_t i;
    for (i = 0; name[i] && i < 255; ++i)
      wname[i] = name[i];
    wname[i] = 0;
    uint32_t n = GetEnvironmentVariable(wname, wval, 32767);
    if (!n || n >= 32767)
      return 0;
    char *s = xmalloc(n * 3 + 1), *p = s;
    for (i = 0; i < n; ++i) {
      unsigned c = wval[i];
      if (c >= 0xd800 && c < 0xdc00 && i + 1 < n) {
        c = 0x10000 + ((c - 0xd800) << 10) + (wval[++i] - 0xdc00);
      }
      if (c < 0x80) {
        *p++ = c;
      } else if (c < 0x800) {
        *p++ = 0xc0 | c >> 6;
        *p++ = 0x80 | (c & 63);
      } else if (c < 0x10000) {
        *p++ = 0xe0 | c >> 12;
        *p++ = 0x80 | (c >> 6 & 63);
        *p++ = 0x80 | (c & 63);
      } else {
        *p++ = 0xf0 | c >> 18;
        *p++ = 0x80 | (c >> 12 & 63);
        *p++ = 0x80 | (c >> 6 & 63);
        *p++ = 0x80 | (c & 63);
      }
    }
    *p = 0;
    return s;
  }
#endif
  const char *v = getenv(name);
  return v ? xstrdup(v) : 0;
}

// A path in the shell's spelling: /C/x becomes C:\x for cmd and PowerShell.
static char *spell(const char *path) {
  char *s = xstrdup(path);
  if (native) {
    if (s[0] == '/' && s[1] && s[2] == '/' &&
        ((s[1] | 32) >= 'a' && (s[1] | 32) <= 'z')) {
      s[0] = s[1];
      s[1] = ':';
    }
    for (char *p = s; *p; ++p)
      if (*p == '/')
        *p = '\\';
  }
  return s;
}

static char sep(void) {
  return native ? ';' : ':';
}

struct env {
  char *value[NVARS];  // NULL: unset
};

// The environment before activation: the saved one if this shell is already active.
static void original(struct env *o, bool *active) {
  char *unset = get(UNSET_LIST);
  char *saved = get(SAVED_MARK);
  *active = saved && *saved;
  for (size_t i = 0; i < NVARS; ++i) {
    if (*active) {
      char *old = cat(OLD_PREFIX, kVars[i].name, "");
      o->value[i] = get(old);
      free(old);
    } else {
      o->value[i] = get(kVars[i].name);
    }
  }
  free(unset);
  free(saved);
}

static void activated(const struct env *o, struct env *n, bool replace) {
  char *r = spell(root);
  for (size_t i = 0; i < NVARS; ++i) {
    switch (kVars[i].how) {
      case ROOT:
        n->value[i] = xstrdup(r);
        break;
      case VALUE:
        n->value[i] = xstrdup(kVars[i].value);
        break;
      case UNSET:
        n->value[i] = 0;
        break;
      case SEARCH_PATH: {
        char *bin = spell(cat(root, "/bin", ""));
        char *posix = spell(cat(root, "/posix/bin", ""));
        char s[2] = {sep(), 0};
        char *dirs = cat(bin, s, posix);
        if (!replace && o->value[i] && *o->value[i])
          n->value[i] = cat(dirs, s, o->value[i]);
        else
          n->value[i] = dirs;
        break;
      }
    }
  }
  free(r);
}

static void quote(enum shell sh, const char *s) {
  switch (sh) {
    case SH:
      putchar('\'');
      for (; *s; ++s)
        if (*s == '\'')
          fputs("'\\''", stdout);
        else
          putchar(*s);
      putchar('\'');
      break;
    case FISH:
      putchar('\'');
      for (; *s; ++s) {
        if (*s == '\'' || *s == '\\')
          putchar('\\');
        putchar(*s);
      }
      putchar('\'');
      break;
    case PWSH:
      putchar('\'');
      for (; *s; ++s) {
        if (*s == '\'')
          putchar('\'');
        putchar(*s);
      }
      putchar('\'');
      break;
    default:
      fputs(s, stdout);
      break;
  }
}

static void set(enum shell sh, const char *name, const char *value) {
  if (sh == RUN) {
    if (value ? setenv(name, value, 1) : unsetenv(name))
      die("%s: %s", name, strerror(errno));
    return;
  }
  if (!value) {
    switch (sh) {
      case SH:
        printf("unset %s\n", name);
        break;
      case FISH:
        printf("set -e %s\n", name);
        break;
      case CMD:
        printf("set \"%s=\"\n", name);
        break;
      case PWSH:
        printf("Remove-Item -ErrorAction SilentlyContinue Env:%s\n", name);
        break;
      default:
        break;
    }
    return;
  }
  switch (sh) {
    case SH:
      printf("%s=", name);
      quote(sh, value);
      printf("; export %s\n", name);
      break;
    case FISH:
      printf("set -gx %s", name);
      if (!strcmp(name, "PATH")) {  // a list in fish
        char *s = xstrdup(value), *p, *q;
        for (p = s; p; p = q) {
          if ((q = strchr(p, ':')))
            *q++ = 0;
          putchar(' ');
          quote(sh, p);
        }
        free(s);
      } else {
        putchar(' ');
        quote(sh, value);
      }
      putchar('\n');
      break;
    case CMD:
      printf("set \"%s=%s\"\n", name, value);
      break;
    case PWSH:
      printf("$env:%s = ", name);
      quote(sh, value);
      putchar('\n');
      break;
    default:
      break;
  }
}

// Statements that restore the environment before activation.
static void restore(enum shell sh, const struct env *o) {
  for (size_t i = 0; i < NVARS; ++i)
    set(sh, kVars[i].name, o->value[i]);
  for (size_t i = 0; i < NVARS; ++i) {
    char *old = cat(OLD_PREFIX, kVars[i].name, "");
    set(sh, old, 0);
    free(old);
  }
  set(sh, UNSET_LIST, 0);
  set(sh, SAVED_MARK, 0);
}

static void deactivate_function(enum shell sh, const struct env *o) {
  switch (sh) {
    case SH:
      printf("cosmocc_deactivate() {\n");
      restore(sh, o);
      printf("unset -f cosmocc_deactivate\n}\n");
      break;
    case FISH:
      printf("function cosmocc_deactivate\n");
      restore(sh, o);
      printf("functions -e cosmocc_deactivate\nend\n");
      break;
    case PWSH:
      printf("function global:cosmocc_deactivate {\n");
      restore(sh, o);
      printf("Remove-Item -ErrorAction SilentlyContinue Function:cosmocc_deactivate\n}\n");
      break;
    default:  // cmd has no functions: run activate.bat deactivate
      break;
  }
}

static int activate(enum shell sh, int argc, char **argv) {
  const char *mode = DEFAULT_MODE;
  int i;
  if (sh == SH || sh == FISH)
    failed_code = "false\n";
  for (i = 0; i < argc; ++i) {
    if (!strncmp(argv[i], "--path=", 7)) {
      mode = argv[i] + 7;
    } else if (!strcmp(argv[i], "--path") && i + 1 < argc) {
      mode = argv[++i];
    } else if (sh == RUN) {  // the command starts here
      i += !strcmp(argv[i], "--");
      break;
    } else {
      die("unknown option %s", argv[i]);
    }
  }
  if (strcmp(mode, "prepend") && strcmp(mode, "replace"))
    die("unknown PATH mode '%s' (prepend or replace)", mode);
  if (sh == RUN && i >= argc)
    die("usage: %s run [--path=prepend|replace] [--] command [argument...]", prog);

  native = sh == CMD || sh == PWSH;
  bool active;
  struct env o, n;
  original(&o, &active);
  activated(&o, &n, !strcmp(mode, "replace"));

  if (!active) {  // remember what activation changes, once
    char *unset = xstrdup("");
    for (size_t k = 0; k < NVARS; ++k) {
      char *old = cat(OLD_PREFIX, kVars[k].name, "");
      set(sh, old, o.value[k]);
      if (!o.value[k]) {
        char *u = *unset ? cat(unset, " ", kVars[k].name) : xstrdup(kVars[k].name);
        free(unset);
        unset = u;
      }
      free(old);
    }
    set(sh, UNSET_LIST, unset);
    set(sh, SAVED_MARK, "1");
  }
  for (size_t k = 0; k < NVARS; ++k)
    set(sh, kVars[k].name, n.value[k]);

  if (sh == RUN) {
    execvp(argv[i], argv + i);
    // as a shell exits: 127 for a command that isn't there, 126 for one that can't start
    fprintf(stderr, "%s: %s: %s\n", prog, argv[i], strerror(errno));
    exit(errno == ENOENT ? 127 : 126);
  }
  deactivate_function(sh, &o);
  if (sh == CMD)
    set(sh, CMD_DONE, "1");
  return 0;
}

static int deactivate(enum shell sh) {
  native = sh == CMD || sh == PWSH;
  bool active;
  struct env o;
  original(&o, &active);
  if (!active)
    return 0;
  restore(sh, &o);
  if (sh == SH)
    printf("unset -f cosmocc_deactivate 2>/dev/null\n");
  else if (sh == FISH)
    printf("functions -e cosmocc_deactivate\n");
  else if (sh == PWSH)
    printf("Remove-Item -ErrorAction SilentlyContinue Function:cosmocc_deactivate\n");
  return 0;
}

__attribute__((__noreturn__)) static void usage(void) {
  fprintf(stderr,
          "usage: %s install [--force] [--no-home-loader] [--copy]\n"
          "       %s check\n"
          "       %s activate sh|fish|cmd|pwsh [--path=prepend|replace]\n"
          "       %s deactivate sh|fish|cmd|pwsh\n"
          "       %s run [--path=prepend|replace] [--] command [argument...]\n",
          prog, prog, prog, prog, prog);
  exit(2);
}

int main(int argc, char **argv) {
  if (argc < 2)
    usage();
  find_root();
  if (!strcmp(argv[1], "install"))
    return install(argc - 2, argv + 2, false);
  if (!strcmp(argv[1], "check"))
    return install(argc - 2, argv + 2, true);
  if (!strcmp(argv[1], "activate") && argc >= 3)
    return activate(parse_shell(argv[2]), argc - 3, argv + 3);
  if (!strcmp(argv[1], "deactivate") && argc == 3)
    return deactivate(parse_shell(argv[2]));
  if (!strcmp(argv[1], "run"))
    return activate(RUN, argc - 2, argv + 2);
  usage();
}
