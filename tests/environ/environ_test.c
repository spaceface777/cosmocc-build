// Tests that environment variable names keep their case in a child, mainly
// on Windows, where the libc made every inherited name upper case: Zephyr's
// Kconfig never found `srctree` (NOTES.md, "Environment variable names on
// Windows"). Build with the toolchain under test, and run it with the
// release's posix/bin on $PATH (for sh):
//
//     cosmocc -o environ_test environ_test.c
//     PATH="$COSMOCC/posix/bin:$PATH" ./environ_test
//
// The parent sets variables and starts itself as a child, which prints
// what it finds. On Windows it also checks that names match without
// regard to case, as Windows does, and that `Path` becomes `PATH`.
// Prints one line per case, and exits 1 if any case fails.
#include <cosmo.h>
#include <errno.h>
#include <fcntl.h>
#include <spawn.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <strings.h>
#include <sys/wait.h>
#include <unistd.h>

static int failures;
static const char *self;

static void die(const char *what) {
  perror(what);
  exit(2);
}

static void report(int ok, const char *name, const char *want,
                   const char *got) {
  printf("%s %s\n", ok ? "ok  " : "FAIL", name);
  if (!ok) {
    ++failures;
    printf("  want:\n%s  got:\n%s%s", want, got,
           *got && got[strlen(got) - 1] == '\n' ? "" : "\n");
  }
}

// child: for each name, its value and every name in environ that equals
// it without regard to case
static int child(int argc, char *argv[]) {
  for (int i = 2; i < argc; ++i) {
    const char *v = getenv(argv[i]);
    printf("%s=%s:", argv[i], v ? v : "(unset)");
    size_t n = strlen(argv[i]);
    for (char **e = environ; *e; ++e)
      if (!strncasecmp(*e, argv[i], n) && (*e)[n] == '=')
        printf(" %.*s", (int)n, *e);
    printf("\n");
  }
  return 0;
}

// runs argv with posix_spawn() (fork == 0) or fork() + execve(), and
// returns its output
static const char *run(char *const argv[], int use_fork) {
  static char out[4096];
  int p[2], pid, status;
  size_t i = 0;
  ssize_t n;
  fflush(stdout);
  if (pipe(p))
    die("pipe");
  if (use_fork) {
    if ((pid = fork()) == -1)
      die("fork");
    if (!pid) {
      dup2(p[1], 1);
      close(p[0]);
      close(p[1]);
      execve(argv[0], argv, environ);
      _Exit(127);
    }
  } else {
    posix_spawn_file_actions_t fa;
    posix_spawn_file_actions_init(&fa);
    posix_spawn_file_actions_adddup2(&fa, p[1], 1);
    posix_spawn_file_actions_addclose(&fa, p[0]);
    posix_spawn_file_actions_addclose(&fa, p[1]);
    if ((errno = posix_spawn(&pid, argv[0], &fa, 0, argv, environ)))
      die(argv[0]);
    posix_spawn_file_actions_destroy(&fa);
  }
  close(p[1]);
  // wait first and then read what's there: under wine, a pipe whose write
  // end went to a fork()ed child may never report end of file (as in
  // tests/shebang). the outputs fit in the pipe's buffer
  if (waitpid(pid, &status, 0) == -1)
    die("waitpid");
  fcntl(p[0], F_SETFL, O_NONBLOCK);
  while ((n = read(p[0], out + i, sizeof(out) - 1 - i)) > 0)
    i += n;
  out[i] = 0;
  close(p[0]);
  return out;
}

static void check_child(const char *name, char *const names[],
                        const char *want) {
  char *argv[16] = {(char *)self, "child"};
  int n = 2;
  for (int i = 0; names[i]; ++i)
    argv[n++] = names[i];
  argv[n] = 0;
  for (int use_fork = 0; use_fork < 2; ++use_fork) {
    char what[128];
    const char *out = run(argv, use_fork);
    snprintf(what, sizeof(what), "%s via %s", name,
             use_fork ? "fork+execve" : "posix_spawn");
    report(!strcmp(out, want), what, want, out);
  }
}

int main(int argc, char *argv[]) {
  if (argc > 1 && !strcmp(argv[1], "child"))
    return child(argc, argv);
  setvbuf(stdout, 0, _IOLBF, 0);
  self = GetProgramExecutableName();

  // lower and mixed case names, as `cmake -E env srctree=...` sets them
  if (setenv("srctree", "x", 1) || setenv("Mixed_Case", "y", 1))
    die("setenv");
  char *names[] = {"srctree", "Mixed_Case", 0};
  check_child("lower-case names", names,
              "srctree=x: srctree\nMixed_Case=y: Mixed_Case\n");

  // sh keeps variables by their exact names
  char *sh[] = {"/bin/sh", "-c", "printf '%s|%s\\n' \"$srctree\" \"$Mixed_Case\"",
                0};
  const char *out = run(sh, 0);
  report(!strcmp(out, "x|y\n"), "lower-case names in sh", "x|y\n", out);

  if (!IsWindows()) {
    const char *v = getenv("SRCTREE");
    report(!v, "names match with their case", "(unset)\n", v ? v : "(unset)\n");
    printf("skip windows-only cases\n");
    goto done;
  }

  // windows: one variable whatever the case of its name, in getenv(),
  // setenv() and unsetenv(), and in the child
  const char *v = getenv("SRCTREE");
  report(v && !strcmp(v, "x"), "getenv() without regard to case", "x\n",
         v ? v : "(unset)\n");
  if (setenv("SRCTREE", "z", 1))
    die("setenv");
  char *upper[] = {"srctree", 0};
  check_child("setenv() replaces a name in another case", upper,
              "srctree=z: SRCTREE\n");
  if (unsetenv("srctree"))
    die("unsetenv");
  v = getenv("SRCTREE");
  report(!v, "unsetenv() without regard to case", "(unset)\n",
         v ? v : "(unset)\n");

  // Windows spells it Path: a POSIX program finds PATH
  if (!(v = getenv("PATH")))
    die("PATH");
  char *path = strdup(v);
  unsetenv("PATH");
  if (setenv("Path", path, 1))
    die("setenv");
  char *pathchild[] = {(char *)self, "child", "PATH", 0};
  out = run(pathchild, 0);
  const char *colon = strrchr(out, ':');
  report(colon && !strcmp(colon, ": PATH\n"), "Path becomes PATH in a child",
         "PATH=...: PATH\n", out);
  unsetenv("Path");
  setenv("PATH", path, 1);
  free(path);

done:
  printf("%s\n", failures ? "FAILED" : "PASSED");
  return !!failures;
}
