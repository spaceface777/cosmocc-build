// Public commands for Python modules in the bundle, such as west. Every command name is an
// alias of this program. It finds its module by the name it was started as (argv[0] without a
// directory or .exe), and replaces itself with the python next to it: python -P -m <module>
// <arguments>. -P keeps the current directory off sys.path, so that a file there can't shadow
// the module. The python's sys.executable then names the interpreter, not the command, which
// matters because west passes sys.executable to CMake for Zephyr's scripts.
//
// execv() keeps argument boundaries, exit statuses and signals: on Unix it replaces the
// process; on Windows Cosmopolitan gives the child to a Cosmopolitan parent, or waits for it
// and exits with its status if the parent is a native program.
#include <cosmo.h>
#include <errno.h>
#include <limits.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <strings.h>
#include <unistd.h>

static const struct {
  const char *command;  // the alias, without .exe
  const char *module;   // what python -m runs
} kCommands[] = {
    {"west", "west"},
};

// module <path>: the module for the command that <path> names, or NULL
static const char *module(const char *path) {
  const char *name = path;
  for (const char *p = path; *p; ++p)
    if (*p == '/' || *p == '\\')
      name = p + 1;
  size_t n = strlen(name);
  if (n > 4 && !strcasecmp(name + n - 4, ".exe"))
    n -= 4;
  for (size_t i = 0; i < sizeof(kCommands) / sizeof(*kCommands); ++i)
    if (strlen(kCommands[i].command) == n &&
        !(IsWindows() ? strncasecmp : strncmp)(name, kCommands[i].command, n))
      return kCommands[i].module;
  return 0;
}

int main(int argc, char *argv[]) {
  const char *self = GetProgramExecutableName();
  const char *m = argc ? module(argv[0]) : 0;
  if (!m)
    m = module(self);  // started under another argv[0]
  if (!m) {
    fprintf(stderr, "%s: not a Python command name\n", argc ? argv[0] : self);
    return 127;
  }

  char python[PATH_MAX];
  const char *slash = strrchr(self, '/');
  int dir = slash ? (int)(slash - self) : 1;
  if (snprintf(python, sizeof(python), "%.*s/python", dir, slash ? self : ".") >=
      (int)sizeof(python)) {
    fprintf(stderr, "%s: path too long\n", self);
    return 127;
  }

  char **args = malloc((argc + 4) * sizeof(*args));
  if (!args)
    return 127;
  args[0] = python;
  args[1] = "-P";
  args[2] = "-m";
  args[3] = (char *)m;
  for (int i = 1; i < argc; ++i)
    args[i + 3] = argv[i];
  args[argc + 3] = 0;
  execv(python, args);
  fprintf(stderr, "%s: cannot run %s: %s\n", argc ? argv[0] : self, python, strerror(errno));
  return 127;
}
