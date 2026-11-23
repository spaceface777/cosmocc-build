// Tests posix_spawn() without POSIX_SPAWN_USEVFORK, which takes the
// vfork() path on Windows (the cosmopolitan patch "Always spawn with
// vfork on Windows"). File actions and attributes must reach the child
// and must leave the parent as it was. Run it in a writable directory:
//
//     cosmocc -o spawn_test spawn_test.c
//     ./spawn_test
//
// It works in a new directory below the current one. Prints one line
// per check, and exits 1 if any check fails.
#include <cosmo.h>
#include <errno.h>
#include <fcntl.h>
#include <signal.h>
#include <spawn.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/stat.h>
#include <sys/wait.h>
#include <unistd.h>

#define KEEP 7  // a parent fd that a file action closes in the child

static int failures;
static char *self;

static void expect(int ok, const char *what) {
  printf("%s %s\n", ok ? "ok  " : "FAIL", what);
  failures += !ok;
}

static const char *disposition(int sig) {
  struct sigaction sa;
  sigaction(sig, 0, &sa);
  return sa.sa_handler == SIG_DFL ? "dfl" : sa.sa_handler == SIG_IGN ? "ign" : "fn";
}

// as the child: report what we got
static int child(void) {
  char cwd[PATH_MAX];
  sigset_t mask;
  sigprocmask(SIG_SETMASK, 0, &mask);
  printf("cwd=%s keep=%d fd3=%d int=%d hup=%d usr1=%s usr2=%s\n",
         strrchr(getcwd(cwd, sizeof(cwd)), '/') + 1, fcntl(KEEP, F_GETFD) != -1,
         fcntl(3, F_GETFD) != -1, sigismember(&mask, SIGINT),
         sigismember(&mask, SIGHUP), disposition(SIGUSR1), disposition(SIGUSR2));
  return 0;
}

static void on_usr1(int sig) {
}

static int spawn(posix_spawn_file_actions_t *fa, posix_spawnattr_t *sa,
                 char *arg) {
  int pid, ws, err;
  char *argv[] = {self, arg, 0};
  if ((err = posix_spawn(&pid, self, fa, sa, argv, environ))) {
    printf("posix_spawn: %s\n", strerror(err));
    return -1;
  }
  if (waitpid(pid, &ws, 0) == -1)
    return -1;
  return WIFEXITED(ws) ? WEXITSTATUS(ws) : 128 + WTERMSIG(ws);
}

static void slurp(const char *path, char *buf, size_t size) {
  int fd = open(path, O_RDONLY);
  ssize_t n = fd == -1 ? -1 : read(fd, buf, size - 1);
  buf[n > 0 ? n : 0] = 0;
  close(fd);
}

int main(int argc, char *argv[]) {
  if (argc > 1 && !strcmp(argv[1], "child"))
    return child();
  if (argc > 1 && !strcmp(argv[1], "echo"))
    return argv[2] && printf("%s\n", argv[2]) < 0;
  setvbuf(stdout, 0, _IOLBF, 0);
  self = GetProgramExecutableName();

  char dir[] = "spawn-test.XXXXXX", cwd[PATH_MAX], want[PATH_MAX], buf[512];
  if (!mkdtemp(dir) || chdir(dir) || mkdir("sub", 0755) ||
      !getcwd(cwd, sizeof(cwd)))
    return perror("setup"), 2;

  // parent state that the child must not inherit or change
  sigset_t block;
  sigemptyset(&block);
  sigaddset(&block, SIGHUP);
  sigprocmask(SIG_BLOCK, &block, 0);
  signal(SIGUSR1, on_usr1);
  signal(SIGUSR2, SIG_IGN);
  if (dup2(open("keep", O_CREAT | O_RDWR, 0644), KEEP) != KEEP)
    return perror("keep"), 2;

  // file actions: open, dup2, close, chdir; attributes: mask, defaults
  posix_spawn_file_actions_t fa;
  posix_spawn_file_actions_init(&fa);
  posix_spawn_file_actions_addopen(&fa, 3, "sub/out", O_WRONLY | O_CREAT | O_TRUNC,
                                   0644);
  posix_spawn_file_actions_adddup2(&fa, 3, 1);
  posix_spawn_file_actions_addclose(&fa, 3);
  posix_spawn_file_actions_addclose(&fa, KEEP);
  posix_spawn_file_actions_addchdir_np(&fa, "sub");
  posix_spawnattr_t sa;
  posix_spawnattr_init(&sa);
  sigset_t mask, dfl;
  sigemptyset(&mask);
  sigaddset(&mask, SIGINT);
  sigemptyset(&dfl);
  sigaddset(&dfl, SIGUSR2);
  posix_spawnattr_setsigmask(&sa, &mask);
  posix_spawnattr_setsigdefault(&sa, &dfl);
  posix_spawnattr_setflags(&sa, POSIX_SPAWN_SETSIGMASK | POSIX_SPAWN_SETSIGDEF);
  expect(!spawn(&fa, &sa, "child"), "spawn with file actions and attributes");
  slurp("sub/out", buf, sizeof(buf));
  expect(!strcmp(buf, "cwd=sub keep=0 fd3=0 int=1 hup=0 usr1=dfl usr2=dfl\n"),
         "child got open, dup2, close, chdir, sigmask, sigdefault");
  printf("  child: %s", buf);

  // without attributes the child inherits the mask and ignored signals
  posix_spawnattr_setflags(&sa, 0);
  expect(!spawn(&fa, &sa, "child"), "spawn without attributes");
  slurp("sub/out", buf, sizeof(buf));
  expect(!strcmp(buf, "cwd=sub keep=0 fd3=0 int=0 hup=1 usr1=dfl usr2=ign\n"),
         "child inherited the mask and SIG_IGN, not the handler");
  printf("  child: %s", buf);

  // the parent is unchanged
  sigset_t now;
  sigprocmask(SIG_SETMASK, 0, &now);
  expect(getcwd(want, sizeof(want)) && !strcmp(cwd, want), "parent cwd kept");
  expect(fcntl(KEEP, F_GETFD) != -1, "parent fd kept");
  expect(!strcmp(disposition(SIGUSR1), "fn") &&
             !strcmp(disposition(SIGUSR2), "ign"),
         "parent signal dispositions kept");
  expect(sigismember(&now, SIGHUP) && !sigismember(&now, SIGINT),
         "parent signal mask kept");

  // process group and session flags
  posix_spawnattr_setflags(&sa, POSIX_SPAWN_SETPGROUP);
  posix_spawnattr_setpgroup(&sa, 0);
  expect(!spawn(0, &sa, "echo"), "spawn with POSIX_SPAWN_SETPGROUP");
  posix_spawnattr_setflags(&sa, POSIX_SPAWN_SETSID);
  expect(!spawn(0, &sa, "echo"), "spawn with POSIX_SPAWN_SETSID");

  // many children, each read to end of file through a pipe
  int bad = 0;
  for (int i = 0; i < 200 && !bad; ++i) {
    int p[2], pid, ws, n = 0;
    ssize_t got;
    char num[16], out[64];
    snprintf(num, sizeof(num), "%d", i);
    pipe(p);
    posix_spawn_file_actions_t pa;
    posix_spawn_file_actions_init(&pa);
    posix_spawn_file_actions_adddup2(&pa, p[1], 1);
    posix_spawn_file_actions_addclose(&pa, p[0]);
    posix_spawn_file_actions_addclose(&pa, p[1]);
    if (posix_spawn(&pid, self, &pa, 0, (char *[]){self, "echo", num, 0},
                    environ))
      bad = 1;
    posix_spawn_file_actions_destroy(&pa);
    close(p[1]);
    while ((got = read(p[0], out + n, sizeof(out) - 1 - n)) > 0)
      n += got;
    out[n] = 0;
    close(p[0]);
    if (bad || waitpid(pid, &ws, 0) == -1 || ws || atoi(out) != i)
      bad = 1;
  }
  expect(!bad, "200 spawns, each read to end of file");

  printf("%s\n", failures ? "FAILED" : "PASSED");
  return !!failures;
}
