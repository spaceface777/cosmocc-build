// GCC's LTO linker plugin, statically linked into binutils (see build_binutils_mc in tools/gcc.sh).
//
// Cosmopolitan binaries can't dlopen() shared objects, so ld/ar/nm can't load
// liblto_plugin.so. Instead this file compiles GCC's lto-plugin.c into binutils and
// overrides libc's dlopen() stubs: opening any path ending in "liblto_plugin.so"
// returns the built-in plugin, and dlsym(handle, "onload") returns its entry point.
#define HAVE_STDINT_H 1
#define HAVE_SYS_WAIT_H 1
#define HAVE_PTHREAD_LOCKING 1
#include "lto-plugin.c"  // from gcc/lto-plugin; needs libiberty, which binutils links

#include <dlfcn.h>

static char builtin_plugin;

void *dlopen(const char *path, int mode) {
  const char *name = "liblto_plugin.so";
  size_t n = strlen(path), k = strlen(name);
  return n >= k && !strcmp(path + n - k, name) ? &builtin_plugin : NULL;
}
void *dlsym(void *handle, const char *sym) {
  return handle == &builtin_plugin && !strcmp(sym, "onload") ? (void *)onload : NULL;
}
int dlclose(void *handle) { return 0; }
char *dlerror(void) { return "only the built-in liblto_plugin.so can be loaded"; }
