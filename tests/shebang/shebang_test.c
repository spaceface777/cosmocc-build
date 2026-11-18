// Tests programs in /bin and /usr/bin, and #! scripts, started by cosmo
// programs, mainly on Windows.
//
// On Windows, a program or #! interpreter directly in /bin/ or /usr/bin/
// that does not exist is looked up by its name on $PATH (the cosmopolitan
// patch "Find missing /bin programs on PATH on Windows"; NOTES.md has the
// details). Build with the toolchain under test, and run it in a writable
// directory with the release's posix/bin and bin on $PATH:
//
//     cosmocc -o shebang_test shebang_test.c
//     PATH="$COSMOCC/posix/bin:$COSMOCC/bin" ./shebang_test
//
// It writes its scripts to a new directory under the current directory,
// so that their bytes (CRLF, modes) don't depend on a checkout. Programs
// are started with posix_spawn() (its fork and vfork paths),
// posix_spawnp(), fork() + execve(), system() and popen(), by absolute
// and relative path, from a directory whose name has a space. It writes
// nothing outside that directory, unless SHEBANG_TEST_WRITE_BIN=1 is set:
// then, on Windows, it also creates and removes C:\bin\shebang-* (and
// C:\bin if it was absent), to check that a program that exists at its
// literal path in /bin is used. Without it, those cases are skipped.
// Prints one line per case, and exits 1 if any case fails.
#include <cosmo.h>
#include <errno.h>
#include <fcntl.h>
#include <spawn.h>
#include <stdarg.h>
#include <stdio.h>
#include <stdlib.h>
#include <ctype.h>
#include <string.h>
#include <sys/stat.h>
#include <sys/wait.h>
#include <unistd.h>

#define ECHO    "shebang-echo"
#define ANY_ERR -1  // any errno but ENOENT

enum How { SPAWN, VSPAWN, SPAWNP, EXECVE, SYSTEM, POPEN, NHOW };
static const char *const kHow[] = {
    "posix_spawn", "posix_spawn+USEVFORK", "posix_spawnp",
    "fork+execve", "system",               "popen",
};

struct Result {
  int err;     // errno if the start failed, else 0
  int status;  // wait status
  char out[8192];
};

static int failures;
static char root[PATH_MAX];  // absolute path of our directory
static char sdir[PATH_MAX];  // scripts: root/"with space"
static char pdir[PATH_MAX];  // on $PATH: root/path
static char ldir[PATH_MAX];  // literal interpreters: root/lit
static char echo[64];        // our name as an interpreter
static const char *self;

// as an interpreter, print what we got
static int echo_main(int argc, char *argv[]) {
  printf("exe=%s\n", GetProgramExecutableName());
  for (int i = 0; i < argc; ++i)
    printf("argv[%d]=%s\n", i, argv[i]);
  return 0;
}

static void die(const char *what) {
  perror(what);
  exit(2);
}

static void xfmt(char *buf, size_t size, const char *fmt, ...) {
  va_list va;
  va_start(va, fmt);
  if (vsnprintf(buf, size, fmt, va) >= size) {
    fprintf(stderr, "too long: %s\n", fmt);
    exit(2);
  }
  va_end(va);
}

static void write_file(const char *path, const char *data, int mode) {
  int fd = open(path, O_WRONLY | O_CREAT | O_TRUNC, mode);
  if (fd == -1 || write(fd, data, strlen(data)) != strlen(data) || close(fd))
    die(path);
}

static void script(const char *name, const char *text) {
  char path[PATH_MAX];
  xfmt(path, sizeof(path), "%s/%s", sdir, name);
  write_file(path, text, 0755);
}

static int copy_file(const char *src, const char *dst) {
  static char buf[65536];
  ssize_t n;
  int in = open(src, O_RDONLY), out;
  if (in == -1)
    return -1;
  if ((out = open(dst, O_WRONLY | O_CREAT | O_TRUNC, 0755)) == -1) {
    close(in);
    return -1;
  }
  while ((n = read(in, buf, sizeof(buf))) > 0)
    if (write(out, buf, n) != n)
      die(dst);
  close(in);
  return close(out) || n;
}

static void drain(int fd, struct Result *r) {
  size_t i = 0;
  ssize_t n;
  while ((n = read(fd, r->out + i, sizeof(r->out) - 1 - i)) > 0)
    i += n;
  r->out[i] = 0;
}

// a command line for system() and popen()
static void quote(char *cmd, size_t size, char *const argv[], const char *out) {
  size_t n = 0;
  for (int i = 0; argv[i]; ++i)
    n += snprintf(cmd + n, n < size ? size - n : 0, "%s'%s'", i ? " " : "",
                  argv[i]);
  if (out)
    n += snprintf(cmd + n, n < size ? size - n : 0, " >'%s'", out);
  if (n >= size)
    die("command too long");
}

static void run(enum How how, const char *path, char *const argv[],
                struct Result *r) {
  int p[2], pid;
  char cmd[PATH_MAX * 4];
  memset(r, 0, sizeof(*r));
  fflush(stdout);
  if (how == SYSTEM) {
    char out[PATH_MAX];
    xfmt(out, sizeof(out), "%s/system.out", root);
    quote(cmd, sizeof(cmd), argv, out);
    r->status = system(cmd);
    if ((p[0] = open(out, O_RDONLY)) == -1)
      die(out);
    drain(p[0], r);
    close(p[0]);
    unlink(out);
    return;
  }
  if (how == POPEN) {
    FILE *f;
    quote(cmd, sizeof(cmd), argv, 0);
    if (!(f = popen(cmd, "r")))
      die("popen");
    drain(fileno(f), r);
    r->status = pclose(f);
    return;
  }
  if (pipe(p))
    die("pipe");
  if (how == EXECVE) {
    if ((pid = fork()) == -1)
      die("fork");
    if (!pid) {
      dup2(p[1], 1);
      close(p[0]);
      close(p[1]);
      execve(path, argv, environ);
      printf("errno=%d\n", errno);
      fflush(stdout);
      _Exit(127);
    }
  } else {
    posix_spawnattr_t sa;
    posix_spawn_file_actions_t fa;
    posix_spawnattr_init(&sa);
    if (how == VSPAWN)
      posix_spawnattr_setflags(&sa, POSIX_SPAWN_USEVFORK);
    posix_spawn_file_actions_init(&fa);
    posix_spawn_file_actions_adddup2(&fa, p[1], 1);
    posix_spawn_file_actions_addclose(&fa, p[0]);
    posix_spawn_file_actions_addclose(&fa, p[1]);
    r->err = (how == SPAWNP ? posix_spawnp : posix_spawn)(&pid, path, &fa, &sa,
                                                          argv, environ);
    posix_spawn_file_actions_destroy(&fa);
    posix_spawnattr_destroy(&sa);
  }
  close(p[1]);
  // wait first and then read what's there: under wine, a pipe whose
  // write end went to a fork()ed child may never report end of file
  // (NOTES.md, "POSIX userland"). the outputs fit in the pipe's buffer
  if (!r->err) {
    if (waitpid(pid, &r->status, 0) == -1)
      die("waitpid");
    fcntl(p[0], F_SETFL, O_NONBLOCK);
    drain(p[0], r);
  }
  close(p[0]);
  if (how == EXECVE && sscanf(r->out, "errno=%d", &r->err) == 1)
    r->status = 0;
}

static void check(const char *name, enum How how, const char *path,
                  char *const argv[], int want_err, int want_exit,
                  const char *want_out) {
  struct Result r;
  run(how, path, argv, &r);
  int ok = (want_err == ANY_ERR ? r.err && r.err != ENOENT : r.err == want_err) &&
           (want_err || (WIFEXITED(r.status) &&
                         WEXITSTATUS(r.status) == want_exit &&
                         !strcmp(r.out, want_out)));
  printf("%s %s via %s (%s)\n", ok ? "ok  " : "FAIL", name, kHow[how], path);
  if (!ok) {
    ++failures;
    printf("  want errno %d (%s), exit %d, output:\n%s", want_err,
           strerror(want_err), want_exit, want_out);
    printf("  got errno %d (%s), status %#x, output:\n%s", r.err,
           strerror(r.err), r.status, r.out);
  }
}

// runs `path 'a b' c` every way, by absolute and relative path
static void check_all(const char *name, const char *text, int want_exit,
                      const char *fmt) {
  char path[PATH_MAX], want[1024];
  script(name, text);
  xfmt(path, sizeof(path), "%s/%s", sdir, name);
  xfmt(want, sizeof(want), fmt, path);
  char *argv[] = {path, "a b", "c", 0};
  for (enum How how = 0; how < NHOW; ++how)
    if (how != SPAWNP)
      check(name, how, path, argv, 0, want_exit, want);
  // relative to the current directory, which is root
  xfmt(path, sizeof(path), "with space/%s", name);
  xfmt(want, sizeof(want), fmt, path);
  check(name, SPAWN, path, argv, 0, want_exit, want);
  check(name, VSPAWN, path, argv, 0, want_exit, want);
  check(name, EXECVE, path, argv, 0, want_exit, want);
}

static void check_err(const char *name, const char *path, int want_err) {
  char *argv[] = {(char *)path, 0};
  check(name, SPAWN, path, argv, want_err, 0, "");
  check(name, VSPAWN, path, argv, want_err, 0, "");
  check(name, EXECVE, path, argv, want_err, 0, "");
}

static void check_script_err(const char *name, const char *text,
                             int want_err) {
  char path[PATH_MAX];
  script(name, text);
  xfmt(path, sizeof(path), "%s/%s", sdir, name);
  check_err(name, path, want_err);
}

// runs a script whose interpreter is echo_main(), as `path 'a b' c`
static void check_echo(const char *name, const char *text, const char *exe,
                       const char *arg0, const char *arg1) {
  char path[PATH_MAX], want[2048];
  script(name, text);
  xfmt(path, sizeof(path), "%s/%s", sdir, name);
  if (arg1)
    xfmt(want, sizeof(want),
         "exe=%s\nargv[0]=%s\nargv[1]=%s\nargv[2]=%s\nargv[3]=a b\n"
         "argv[4]=c\n",
         exe, arg0, arg1, path);
  else
    xfmt(want, sizeof(want),
         "exe=%s\nargv[0]=%s\nargv[1]=%s\nargv[2]=a b\nargv[3]=c\n", exe, arg0,
         path);
  char *argv[] = {path, "a b", "c", 0};
  check(name, SPAWN, path, argv, 0, 0, want);
  check(name, VSPAWN, path, argv, 0, 0, want);
  check(name, EXECVE, path, argv, 0, 0, want);
}

int main(int argc, char *argv[]) {
  char text[PATH_MAX * 2], path[PATH_MAX], want[2048], exe[PATH_MAX];
  const char *base = strrchr(argv[0], '/') ? strrchr(argv[0], '/') + 1 : argv[0];
  if (!strncmp(base, ECHO, strlen(ECHO)))
    return echo_main(argc, argv);
  setvbuf(stdout, 0, _IOLBF, 0);
  self = GetProgramExecutableName();
  xfmt(echo, sizeof(echo), ECHO "-%d", getpid());

  // root/{with space,path,lit}, with root/path first on $PATH
  char tmpl[] = "shebang-test.XXXXXX";
  if (!mkdtemp(tmpl) || chdir(tmpl) || !getcwd(root, sizeof(root)))
    die("mkdtemp");
  xfmt(sdir, sizeof(sdir), "%s/with space", root);
  xfmt(pdir, sizeof(pdir), "%s/path", root);
  xfmt(ldir, sizeof(ldir), "%s/lit", root);
  if (mkdir(sdir, 0755) || mkdir(pdir, 0755) || mkdir(ldir, 0755))
    die("mkdir");
  xfmt(text, sizeof(text), "%s:%s", pdir, getenv("PATH") ? getenv("PATH") : "");
  setenv("PATH", text, 1);
  xfmt(path, sizeof(path), "%s/%s", pdir, echo);
  if (copy_file(self, path))
    die(path);

  // the shell by its absolute path, as ninja, make and cmake start it
  const char *args = "printf \"%s|\" \"$0\" \"$@\"; echo";  // no '
  char *shc[] = {"/bin/sh", "-c", (char *)args, "x", "a b", 0};
  for (enum How how = 0; how < NHOW; ++how)
    if (how != SPAWNP)
      check("sh-c", how, "/bin/sh", shc, 0, 0, "x|a b|\n");
  char *envsh[] = {"/usr/bin/env", "sh", "-c", (char *)args, "x", "a b", 0};
  check("env-sh-c", SPAWN, "/usr/bin/env", envsh, 0, 0, "x|a b|\n");
  check("env-sh-c", VSPAWN, "/usr/bin/env", envsh, 0, 0, "x|a b|\n");
  check("env-sh-c", EXECVE, "/usr/bin/env", envsh, 0, 0, "x|a b|\n");

  // scripts with the interpreters that build scripts use
  xfmt(text, sizeof(text), "#!/bin/sh\n%s\n", args);
  check_all("sh", text, 0, "%s|a b|c|\n");
  xfmt(text, sizeof(text), "#!/bin/bash\nprintf %%s \"${BASH_VERSION:+bash-}\"\n%s\n",
       args);
  check_all("bash", text, 0, "bash-%s|a b|c|\n");
  xfmt(text, sizeof(text), "#!/usr/bin/env sh\n%s\n", args);
  check_all("env-sh", text, 0, "%s|a b|c|\n");
  xfmt(text, sizeof(text), "#!/usr/bin/env -S sh -e\n%s\nfalse\necho reached\n",
       args);
  check_all("env-S-sh-e", text, 1, "%s|a b|c|\n");

  // found on $PATH by posix_spawnp(), then its interpreter on $PATH too
  xfmt(text, sizeof(text), "#!/bin/sh\n%s\n", args);
  xfmt(path, sizeof(path), "%s/%s-script", pdir, echo);
  write_file(path, text, 0755);
  xfmt(want, sizeof(want), "%s|a b|c|\n", path);
  xfmt(path, sizeof(path), "%s-script", echo);
  char *spawnp[] = {path, "a b", "c", 0};
  check("spawnp", SPAWNP, path, spawnp, 0, 0, want);

  // double quotes and backslashes reach a cosmo child intact. on windows,
  // each start writes the arguments into a command line (mkntcmdline),
  // which the child parses (GetDosArgv); backslashes before a quote came
  // out after it. one step at a time: an APE starts an APE...
  xfmt(path, sizeof(path), "%s/%s", pdir, echo);
  char *quoted[] = {path, "-DX=\"1\"", "-DZ=\\\"2\\\" -DY", "a\\\\\"b",
                    "c\\", "\"", "\\\\", "\"\"", 0};
  xfmt(want, sizeof(want),
       "exe=%s\nargv[0]=%s\nargv[1]=-DX=\"1\"\nargv[2]=-DZ=\\\"2\\\" -DY\n"
       "argv[3]=a\\\\\"b\nargv[4]=c\\\nargv[5]=\"\nargv[6]=\\\\\nargv[7]=\"\"\n",
       path, path);
  check("quotes", SPAWN, path, quoted, 0, 0, want);
  check("quotes", VSPAWN, path, quoted, 0, 0, want);
  check("quotes", EXECVE, path, quoted, 0, 0, want);
  // ...sh gets a command with \" in it, as ninja and make start a compiler
  // with -DX=\"1\", and starts an APE
  xfmt(text, sizeof(text), "'%s' -DX=\\\"1\\\" -DY", path);
  char *shquoted[] = {"/bin/sh", "-c", text, 0};
  xfmt(want, sizeof(want), "exe=%s\nargv[0]=%s\nargv[1]=-DX=\"1\"\nargv[2]=-DY\n",
       path, path);
  for (enum How how = 0; how < NHOW; ++how)
    if (how != SPAWNP && how != SYSTEM && how != POPEN)
      check("sh-quotes", how, "/bin/sh", shquoted, 0, 0, want);

  // a missing program or interpreter is an error, except directly in
  // /bin or /usr/bin, where it's then an error if it's not on $PATH
  check_err("missing-dir", "/no-such-dir/sh", ENOENT);
  check_err("missing-subdir", "/bin/no-such-dir/sh", ENOENT);
  check_err("missing-name", "/usr/bin/no-such-program-x", ENOENT);
  check_script_err("missing-dir", "#!/no-such-dir/sh\n", ENOENT);
  check_script_err("missing-subdir", "#!/bin/no-such-dir/sh\n", ENOENT);
  check_script_err("missing-name", "#!/usr/bin/no-such-interpreter-x\n",
                   ENOENT);

  // the rest needs windows: our PE image as an interpreter, no /bin/foo
  if (!IsWindows()) {
    printf("skip windows-only cases\n");
    goto done;
  }

  // env runs the program that -S names, with the arguments it splits
  xfmt(path, sizeof(path), "%s/%s", pdir, echo);
  xfmt(text, sizeof(text), "#!/usr/bin/env -S %s 'two words' x\n", echo);
  script("env-S-echo", text);
  xfmt(text, sizeof(text), "%s/env-S-echo", sdir);
  xfmt(want, sizeof(want),
       "exe=%s\nargv[0]=%s\nargv[1]=two words\nargv[2]=x\nargv[3]=%s\n"
       "argv[4]=a b\nargv[5]=c\n",
       path, path, text);
  char *envS[] = {text, "a b", "c", 0};
  check("env-S-echo", SPAWN, text, envS, 0, 0, want);
  check("env-S-echo", VSPAWN, text, envS, 0, 0, want);
  check("env-S-echo", EXECVE, text, envS, 0, 0, want);

  // a /bin program found on $PATH that's a script gets its real path
  xfmt(path, sizeof(path), "/bin/%s-script", echo);
  xfmt(want, sizeof(want), "%s/%s-script|a b|c|\n", pdir, echo);
  char *binscript[] = {path, "a b", "c", 0};
  check("bin-script", SPAWN, path, binscript, 0, 0, want);
  check("bin-script", EXECVE, path, binscript, 0, 0, want);

  // a name directly in /usr/bin that's only on $PATH: one argument
  // with blanks in it, trailing blanks dropped, and argv[0] as written
  xfmt(path, sizeof(path), "%s/%s", pdir, echo);
  xfmt(text, sizeof(text), "#!/usr/bin/%s  one  arg \n", echo);
  xfmt(exe, sizeof(exe), "/usr/bin/%s", echo);
  check_echo("usr-bin-echo", text, path, exe, "one  arg");

  // crlf line ending on the #! line
  xfmt(text, sizeof(text), "#!/bin/%s x\r\n", echo);
  xfmt(exe, sizeof(exe), "/bin/%s", echo);
  check_echo("crlf-echo", text, path, exe, "x");
  check_all("crlf-sh", "#!/bin/sh\r\necho crlf\n", 0, "crlf\n");

  // an interpreter outside /bin is used as is
  xfmt(exe, sizeof(exe), "%s/%s", ldir, echo);
  if (strpbrk(exe, " \t")) {
    printf("skip lit-echo: %s has a blank\n", exe);
  } else {
    if (copy_file(self, exe))
      die(exe);
    xfmt(text, sizeof(text), "#!%s\n", exe);
    check_echo("lit-echo", text, exe, exe, 0);
  }

  // a cosmo child gets `/c/...` arguments as they are: `sh -c` command
  // lines (as ninja and make run them), and words with `:`, `;`, `\`,
  // blanks and quotes. a #! script's interpreter is the child here
  xfmt(path, sizeof(path), "%s/%s", pdir, echo);
  xfmt(text, sizeof(text), "'%s' x:y 'a\\b'", path);
  char *shcmd[] = {"/bin/sh", "-c", text, 0};
  xfmt(want, sizeof(want), "exe=%s\nargv[0]=%s\nargv[1]=x:y\nargv[2]=a\\b\n",
       path, path);
  check("drive-sh-c", SPAWN, "/bin/sh", shcmd, 0, 0, want);
  check("drive-sh-c", VSPAWN, "/bin/sh", shcmd, 0, 0, want);
  check("drive-sh-c", EXECVE, "/bin/sh", shcmd, 0, 0, want);
  const char *words = "[/D/x:y][/D/a\\b][/D/c;d e\"f'g]\n";
  char *wordv[] = {"/bin/sh", "-c",
                   "for a; do printf \"[%s]\" \"$a\"; done; echo", "sh",
                   "/D/x:y", "/D/a\\b", "/D/c;d e\"f'g", 0};
  check("drive-words", SPAWN, "/bin/sh", wordv, 0, 0, words);
  check("drive-words", EXECVE, "/bin/sh", wordv, 0, 0, words);
  script("drive-words",
         "#!/bin/sh\nfor a; do printf \"[%s]\" \"$a\"; done; echo\n");
  xfmt(path, sizeof(path), "%s/drive-words", sdir);
  char *wordv2[] = {path, "/D/x:y", "/D/a\\b", "/D/c;d e\"f'g", 0};
  check("drive-words-script", SPAWN, path, wordv2, 0, 0, words);
  // a native child still gets `c:\...`
  char *cmd[] = {"/C/Windows/System32/cmd.exe", "/c", "echo", "/D/x/y", 0};
  check("drive-native", SPAWN, cmd[0], cmd, 0, 0, "D:\\x\\y\r\n");
  // ...and an APE starts a native program: cmd's echo shows the command
  // line, which every msvcrt reads back as `-DX="1"` and `a\"b`
  char *cmdq[] = {"/C/Windows/System32/cmd.exe", "/c", "echo", "-DX=\"1\"",
                  "a\\\"b", 0};
  check("quotes-native", SPAWN, cmdq[0], cmdq, 0, 0,
        "\"-DX=\\\"1\\\"\" \"a\\\\\\\"b\"\r\n");

  // getcwd() keeps the drive letter of the system drive, as argv does
  char cwd[PATH_MAX];
  if (!chdir("/") && !chdir("windows") && getcwd(cwd, sizeof(cwd))) {
    int ok = cwd[0] == '/' && isalpha(cwd[1]) && cwd[2] == '/' &&
             !strcasecmp(cwd + 3, "windows");
    printf("%s getcwd() in C:\\windows is %s\n", ok ? "ok  " : "FAIL", cwd);
    failures += !ok;
  } else {
    printf("FAIL chdir to C:\\windows: %s\n", strerror(errno));
    ++failures;
  }
  if (chdir(root))
    die(root);

  // a script as the interpreter isn't supported (linux allows nesting)
  xfmt(path, sizeof(path), "%s/%s-script", pdir, echo);
  if (!strpbrk(path, " \t")) {
    xfmt(text, sizeof(text), "#!%s\n", path);
    check_script_err("nested", text, ENOEXEC);
  }

  // a program that exists in /bin is used as is, and an error that
  // doesn't mean absence (here: a directory) isn't replaced by a lookup
  if (!getenv("SHEBANG_TEST_WRITE_BIN")) {
    printf("skip /bin cases: set SHEBANG_TEST_WRITE_BIN=1 to write C:\\bin\n");
    goto done;
  }
  if (mkdir("/bin", 0755) && errno != EEXIST) {
    printf("skip /bin cases: mkdir /bin: %s\n", strerror(errno));
    goto done;
  }
  char lit[PATH_MAX], dir[PATH_MAX];
  xfmt(lit, sizeof(lit), "/bin/%s", echo);
  xfmt(dir, sizeof(dir), "/bin/%s-dir", echo);
  if (copy_file(self, lit) || mkdir(dir, 0755)) {
    printf("skip /bin cases: %s\n", strerror(errno));
  } else {
    xfmt(text, sizeof(text), "#!%s\n", lit);
    char *real = realpath(lit, 0);
    check_echo("bin-echo", text, real ? real : lit, lit, 0);
    free(real);
    xfmt(path, sizeof(path), "%s/%s-dir", pdir, echo);
    if (copy_file(self, path))
      die(path);
    xfmt(text, sizeof(text), "#!%s\n", dir);
    check_script_err("bin-dir", text, ANY_ERR);
    check_err("bin-dir", dir, ANY_ERR);
  }
  unlink(lit);
  rmdir(dir);
  rmdir("/bin");  // only if we made it and it's empty

done:
  printf("%s\n", failures ? "FAILED" : "PASSED");
  return !!failures;
}
