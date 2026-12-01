// multicall.c: the main of the packages' binutils, one program for both targets (tools/gcc.sh,
// build_binutils_mc): the tool by the name that it runs as (<target>-<tool>, <tool>,
// <target>/bin/<tool>, with or without .exe), and its target, which chooses the assembler (one
// for each) and ld's defaults, by that name or that directory, else the CPU that it runs on
// (the generic names, as, ld, ar..., as with native binutils). Each tool's own main is
// <tool>_main, renamed as crunchgen does. strip leaves an Actually Portable Executable as it is,
// and objcopy refuses one (Ape).
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

int addr2line_main(int, char **), ar_main(int, char **), ranlib_main(int, char **);
int nm_main(int, char **), objcopy_main(int, char **), strip_main(int, char **);
int objdump_main(int, char **), readelf_main(int, char **), size_main(int, char **);
int strings_main(int, char **), cxxfilt_main(int, char **), elfedit_main(int, char **);
int ld_main(int, char **), as_x86_64_main(int, char **), as_aarch64_main(int, char **);

static const struct {
  const char *name;
  int (*main)(int, char **);
} kTools[] = {
    {"addr2line", addr2line_main}, {"ar", ar_main},           {"ranlib", ranlib_main},
    {"nm", nm_main},               {"objcopy", objcopy_main}, {"strip", strip_main},
    {"objdump", objdump_main},     {"readelf", readelf_main}, {"size", size_main},
    {"strings", strings_main},     {"c++filt", cxxfilt_main}, {"elfedit", elfedit_main},
    {"ld.bfd", ld_main},           {"ld", ld_main},           {"as", 0},
};

// Is <path> an Actually Portable Executable? It is also a PE file, which is all that strip and
// objcopy would write of it: the program would run only on Windows. Its debug information is in
// the ELF beside it, NAME.dbg, and its symbols in its zip.
static int IsApe(const char *path) {
  char b[6];
  FILE *f = fopen(path, "rb");
  if (!f)
    return 0;
  size_t n = fread(b, 1, sizeof(b), f);
  fclose(f);
  return n == 6 && (!memcmp(b, "MZqFpD", 6) || !memcmp(b, "jartsr", 6) ||
                    !memcmp(b, "APEDBG", 6));
}

// Does option <a> of strip or objcopy take the next argument as its value?
static int TakesValue(const char *a) {
  static const char *const kOptions[] = {
      "-F", "-I", "-O", "-R", "-K", "-N", "-o", "-B", "-j", "-L", "-G", "-W", "-b", "-i",
      "--target", "--input-target", "--output-target", "--remove-section", "--keep-section",
      "--remove-relocations", "--keep-symbol", "--strip-symbol", "--only-section",
  };
  for (size_t i = 0; i < sizeof(kOptions) / sizeof(*kOptions); ++i)
    if (!strcmp(a, kOptions[i]))
      return 1;
  return 0;
}

// strip and objcopy with an Actually Portable Executable: strip leaves it, as it has nothing to
// strip, and strips the other files; objcopy refuses one as its input, and so does strip with
// -o. Returns -1 to run the tool with <argv> (without those files), else the exit status.
static int Ape(int *argc, char **argv, int strip) {
  int k = 1, files = 0, apes = 0, output = 0;
  for (int i = 1; i < *argc; ++i)
    if (!strcmp(argv[i], "-o"))
      output = 1;
  for (int i = 1; i < *argc; ++i) {
    const char *a = argv[i];
    if (a[0] == '-' && a[1]) {
      argv[k++] = argv[i];
      if (TakesValue(a) && i + 1 < *argc)
        argv[k++] = argv[++i];
      continue;
    }
    if (++files == 1 || strip) {
      if (IsApe(a)) {
        if (!strip || output) {
          fprintf(stderr, "%s: '%s': an Actually Portable Executable, of which this would keep "
                  "only the PE file; use %s.dbg, its ELF\n", strip ? "strip" : "objcopy", a, a);
          return 1;
        }
        ++apes;
        continue;
      }
    }
    argv[k++] = argv[i];
  }
  argv[k] = 0;
  *argc = k;
  return apes && apes == files ? 0 : -1;
}

// Does <s> name <tool>: <tool>, or <anything>-<tool>?
static int Names(const char *s, size_t n, const char *tool) {
  size_t m = strlen(tool);
  return n == m ? !memcmp(s, tool, m)
                : n > m && s[n - m - 1] == '-' && !memcmp(s + n - m, tool, m);
}

int main(int argc, char **argv) {
  const char *path = argc ? argv[0] : "";
  const char *base = path;
  for (const char *p = path; *p; ++p)
    if (*p == '/' || *p == '\\')
      base = p + 1;
  size_t n = strlen(base);
  if (n > 4 && !strcasecmp(base + n - 4, ".exe"))
    n -= 4;
  // the target: the name's prefix, else the <target>/bin directory's, else this CPU
  int aarch64 = !strncmp(base, "aarch64-", 8);
  if (strncmp(base, "x86_64-", 7) && !aarch64) {
    if (strstr(path, "aarch64-linux-cosmo/bin/") || strstr(path, "aarch64-linux-cosmo\\bin\\"))
      aarch64 = 1;
    else if (!strstr(path, "x86_64-linux-cosmo/bin/") && !strstr(path, "x86_64-linux-cosmo\\bin\\"))
#ifdef __aarch64__
      aarch64 = 1;
#else
      aarch64 = 0;
#endif
  }
  for (size_t i = 0; i < sizeof(kTools) / sizeof(*kTools); ++i) {
    if (!Names(base, n, kTools[i].name))
      continue;
    if (!kTools[i].main)  // as: one for each target
      return aarch64 ? as_aarch64_main(argc, argv) : as_x86_64_main(argc, argv);
    if (kTools[i].main == strip_main || kTools[i].main == objcopy_main) {
      int rc = Ape(&argc, argv, kTools[i].main == strip_main);
      if (rc >= 0)
        return rc;
    }
    if (kTools[i].main == ld_main && aarch64) {
      // ld is configured for x86-64, whose defaults an aarch64 ld lacks: -z separate-code
      // (which would add a segment before cosmo's linker script's first), and the default
      // emulation, unless -m chooses (GCC always does). Given first, the command overrides them.
      int m = 0;
      for (int j = 1; j < argc; ++j)
        if (!strncmp(argv[j], "-m", 2) && strncmp(argv[j], "-mllvm", 6))
          m = 1;
      char **v = malloc((argc + 4) * sizeof(*v));
      int k = 0;
      v[k++] = argv[0];
      v[k++] = "-z";
      v[k++] = "noseparate-code";
      if (!m)
        v[k++] = "-maarch64linux";
      memcpy(v + k, argv + 1, argc * sizeof(*v));  // (and the NULL)
      return ld_main(argc - 1 + k, v);
    }
    return kTools[i].main(argc, argv);
  }
  fprintf(stderr, "%.*s: binutils, as <target>-<tool> or <tool>:", (int)n, base);
  for (size_t i = 0; i < sizeof(kTools) / sizeof(*kTools); ++i)
    fprintf(stderr, " %s", kTools[i].name);
  fputc('\n', stderr);
  return 1;
}
