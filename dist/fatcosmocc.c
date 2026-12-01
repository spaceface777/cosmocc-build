// fatcosmocc, fatcosmoc++: the fat compiler driver (upstream's cosmocc), for GCC and clang.
//
// It builds each input for x86-64 and for arm64 with the per-architecture
// compilers, then links both slices with apelink to produce one Actually
// Portable Executable. See tests/driver.sh. As upstream's cosmocc script did,
// it uses GCC (<arch>-unknown-cosmo-cc and -c++, cosmocross.c) where the
// toolchain has it, and clang (<arch>-unknown-cosmo-clang and -clang++) with
// -mclang or in a toolchain without GCC.
// As upstream's cosmocc script did: arm64's objects and archives are
// .aarch64/<name> beside x86-64's, -L<dir> is <dir>/.aarch64 for arm64, a link
// to foo also leaves foo.com.dbg and foo.aarch64.elf, and -Xx86_64<flags> and
// -Xaarch64<flags> are for one architecture. Everything else, such as the
// library modes, is the per-architecture compiler's. Beyond the script: the
// libraries and linker flags (-l, -Wl, -Xlinker) keep their places among the
// inputs, as a link needs, and with -MD or -MMD, the dependency file lists
// arm64's dependencies too, so that make and ninja see both objects'
// headers (arm64's own file stays beside its object). Every argument stays one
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

#include "driver.inc"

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

// The dependency file that -MD and -MMD write without -MF: the object's name
// with .d for its suffix, as GCC and clang name it
static char *DepFileName(const char *obj) {
  const char *dot = strrchr(BaseName(obj), '.');
  return Cat(StrNDup(obj, dot ? (size_t)(dot - obj) : strlen(obj)), ".d");
}

// Adds arm64's dependency rules to x86-64's file: make and ninja read only
// that one, and both objects depend on what either includes
static void MergeDepFiles(const char *x86dep, const char *armdep) {
  char *text = ReadFile(armdep);
  FILE *f;
  if (!text || !(f = fopen(x86dep, "a")) || fputs(text, f) < 0 || fclose(f)) {
    fprintf(stderr, "%s: %s: %s\n", prog, x86dep, strerror(errno));
    Exit(1);
  }
  free(text);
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
  const char *argv0 = argc > 0 && argv[0] ? argv[0] : "fatcosmocc";
  prog = BaseName(argv0);
  bin = FindBin(argv0);

  if (argc > 1 && !strcmp(argv[1], "--help"))
    Help();

  struct List all = {0}, args = {0};
  for (int i = 1; i < argc; ++i)
    Add(&all, argv[i]);
  ExpandResponseFiles(&all);

  // The compiler: GCC where the toolchain has it, else clang; -mclang and
  // -mgcc choose (the last one given). GCC's per-architecture drivers are
  // <arch>-unknown-cosmo-cc and -c++ (cosmocross.c), clang's
  // <arch>-unknown-cosmo-clang and -clang++, or -cc and -c++ in a toolchain
  // without GCC.
  bool gcc = !access(Tool("x86_64-linux-cosmo-gcc"), F_OK);
  bool has_gcc = gcc;
  for (size_t i = 0; i < all.n; ++i) {
    if (!strcmp(all.p[i], "-mclang"))
      gcc = false;
    else if (!strcmp(all.p[i], "-mgcc"))
      gcc = true;
    else
      Add(&args, all.p[i]);
  }
  if (gcc && !has_gcc)
    Fatal("-mgcc: this toolchain has no GCC");

  // fatcosmoc++ builds C++
  bool cplusplus = !!strstr(CommandName(argv0), "++");
  const char *suffix = gcc || !has_gcc ? (cplusplus ? "c++" : "cc")
                                       : (cplusplus ? "clang++" : "clang");
  const char *x86cc = Tool(Cat("x86_64-unknown-cosmo-", suffix));
  const char *armcc = Tool(Cat("aarch64-unknown-cosmo-", suffix));

  // flags for both architectures, the inputs, and what the command asks
  // (inputs: the files, and the link flags whose places among them matter)
  struct List common = {0}, x86only = {0}, armonly = {0}, inputs = {0};
  const char *output = 0, *depfile = 0, *vector = "linux+mac+windows";
  bool compile = false, preprocess = false, relocatable = false;
  bool strip = false, check_pe = true, deps = false, deptarget = false;
  size_t files = 0;
  for (size_t i = 0; i < args.n; ++i) {
    const char *a = args.p[i];
    if (TakesValue(a) && i + 1 < args.n) {
      const char *v = args.p[++i];
      if (!strcmp(a, "-o")) {
        output = v;
      } else if (!strcmp(a, "-MF")) {
        depfile = v;
      } else if (!strcmp(a, "-l") || !strcmp(a, "-Xlinker")) {
        Add(&inputs, a);
        Add(&inputs, v);
      } else {
        if (!strcmp(a, "-MT") || !strcmp(a, "-MQ"))
          deptarget = true;
        Add(&common, a);
        Add(&common, v);
      }
      continue;
    }
    if ((a[0] != '-' || !a[1])) {  // an input, or - for stdin
      Add(&inputs, a);
      ++files;
      continue;
    }
    if (StartsWith(a, "-l") || StartsWith(a, "-Wl,")) {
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
      else if (!strcmp(a, "-MD") || !strcmp(a, "-MMD"))
        deps = true;
      else if (StartsWith(a, "-MT") || StartsWith(a, "-MQ"))
        deptarget = true;
      else if (!strcmp(a, "-msysv"))
        vector = "linux+mac", check_pe = false;
      else if (!strcmp(a, "-moptlinux") || !strcmp(a, "-mtinylinux"))
        vector = "linux", check_pe = false;
      Add(&common, a);
    }
  }
  Add(&common, "-D__FATCOSMOCC__");

  // a query or preprocessing: the x86-64 compiler's answer
  if (preprocess || !files) {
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

  // objects: each source alone without -o, as the compilers name them. With
  // -MD or -MMD, arm64's rules name x86-64's object (unless -MT or -MQ name
  // the target), and go into x86-64's dependency file afterwards.
  if (compile) {
    if (!output && files > 1 && depfile)
      Fatal("-MF with several inputs and no -o");
    int rc = 0;
    for (size_t i = 0; i < inputs.n && !rc; ++i) {
      const char *in = inputs.p[i];
      if (in[0] == '-' && in[1]) {  // a link flag, which a compile ignores
        i += !strcmp(in, "-l") || !strcmp(in, "-Xlinker");
        continue;
      }
      if (!output && files > 1 && !IsSourceName(in))
        continue;
      struct List a = {0}, b = {0};
      AddList(&a, &x86);
      AddList(&b, &arm);
      const char *obj = output ? output : ObjectName(in);
      Add(&a, "-o"), Add(&a, obj);
      Add(&b, "-o"), Add(&b, Mangle(obj));
      char *x86dep = 0, *armdep = 0;
      if (depfile || deps) {
        x86dep = depfile ? (char *)depfile : DepFileName(obj);
        armdep = Mangle(x86dep);
        if (depfile)
          Add(&a, "-MF"), Add(&a, depfile);
        Add(&b, "-MF"), Add(&b, armdep);
        if (!deptarget)
          Add(&b, "-MQ"), Add(&b, obj);
      }
      if (output || files == 1)
        AddList(&a, &inputs), AddList(&b, &inputs);
      else
        Add(&a, in), Add(&b, in);
      rc = RunBoth(argv, &a, &b, "build object");
      if (!rc && deps)
        MergeDepFiles(x86dep, armdep);
      if (output || files == 1)
        break;
    }
    Exit(rc);
  }

  // a link: arm64 links arm64's objects and archives
  for (size_t i = 0; i < inputs.n; ++i) {
    const char *in = inputs.p[i];
    Add(&x86, in);
    if (in[0] == '-' && in[1]) {  // a link flag, and its value
      Add(&arm, in);
      if ((!strcmp(in, "-l") || !strcmp(in, "-Xlinker")) && i + 1 < inputs.n) {
        Add(&x86, inputs.p[++i]);
        Add(&arm, inputs.p[i]);
      }
    } else if (IsLinkInput(in)) {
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
  Add(&ape, "-l"), Add(&ape, Tool("ape.macho"));
  if (check_pe)  // Windows on ARM64 runs the AArch64 program through this loader
    Add(&ape, "-W"), Add(&ape, Tool("ape-arm64.exe"));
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
