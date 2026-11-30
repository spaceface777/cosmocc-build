// multicall.c: the main of GCC's compilers proper as one program, cc1, cc1plus, lto1 and lto-dump
// (tools/gcc.sh, build_gcc_mc), which chooses the front end by the name that it runs as (with or
// without .exe; lto-dump's as <target>-lto-dump too).
//
// Each front end, linked with ld -r into one object, keeps all of its own names to itself but
// the ten that the shared code (the backend, the common libraries and GCC's main) takes from a
// front end, below. Their functions are renamed <front end>_<name>, and called here through
// pointers set to the chosen front end's. Their data, the shared code's and the front end's own
// references alike, are this file's one copy: each front end's definition is weak and named
// <front end>_<name> as well, which fills the copy before GCC's main runs (as a front end
// writes some, lang_hooks.name, that the backend reads). The sizes are each front end's, from
// the build (-D): MC_SIZE_<name> (the largest) and MC_SIZE_<front end>_<name>.
#include <stdio.h>
#include <string.h>
#include <strings.h>

// data: name
#define MC_DATA(X, fe) \
  X(fe, lang_hooks)    \
  X(fe, gt_ggc_rtab)   \
  X(fe, gt_ggc_deletable_rtab) \
  X(fe, gt_pch_scalar_rtab)

// functions: index, mangled name, return type, parameters, arguments
#define MC_FUNCS(X, fe)                                                              \
  X(fe, 0, _Z7convertP9tree_nodeS0_, void *, (void *a, void *b), (a, b))              \
  X(fe, 1, _Z15gt_clear_cachesv, void, (void), ())                                    \
  X(fe, 2, _Z24gt_ggc_mx_lang_tree_nodePv, void, (void *a), (a))                      \
  X(fe, 3, _Z24gt_pch_nx_lang_tree_nodePv, void, (void *a), (a))                      \
  X(fe, 4, _Z27gt_ggc_mx_language_functionPv, void, (void *a), (a))                   \
  X(fe, 5, _Z27gt_pch_nx_language_functionPv, void, (void *a), (a))

// front ends: symbol prefix, name, whether <anything>-<name> is the name too
#define MC_FRONT_ENDS(X) X(cc1, "cc1", 0) X(cc1plus, "cc1plus", 0) X(lto1, "lto1", 0) \
  X(lto_dump, "lto-dump", 1)

// the shared copies
#define DEFINE_DATA(fe, n) __attribute__((aligned(64))) char n[MC_SIZE_##n];
MC_DATA(DEFINE_DATA, )

// each front end's own
#define DECLARE_DATA(fe, n) extern const char fe##_##n[];
#define DECLARE_FUNC(fe, i, sym, ret, params, args) ret fe##_f##i params __asm__(#fe "_" #sym);
#define DECLARE(fe, name, suffix) MC_DATA(DECLARE_DATA, fe) MC_FUNCS(DECLARE_FUNC, fe)
MC_FRONT_ENDS(DECLARE)

// the shared code's calls, to the chosen front end's
#define TRAMPOLINE(fe, i, sym, ret, params, args)      \
  static ret(*mc_f##i) params;                         \
  ret mc_glue##i params __asm__(#sym);                 \
  ret mc_glue##i params { return mc_f##i args; }
MC_FUNCS(TRAMPOLINE, )

int gcc_toplev_main(int, char **);  // GCC's main (main.cc), renamed

// Does <s> (<n> bytes) name <name>: <name>, or with <suffix>, <anything>-<name>?
static int Names(const char *s, size_t n, const char *name, int suffix) {
  size_t m = strlen(name);
  return n == m ? !memcmp(s, name, m)
                : suffix && n > m && s[n - m - 1] == '-' && !memcmp(s + n - m, name, m);
}

int main(int argc, char **argv) {
  const char *b = argc ? argv[0] : "";
  for (const char *p = b; *p; ++p)
    if (*p == '/' || *p == '\\')
      b = p + 1;
  size_t n = strlen(b);
  if (n > 4 && !strcasecmp(b + n - 4, ".exe"))
    n -= 4;
#define FILL_DATA(fe, d) memcpy(d, fe##_##d, MC_SIZE_##fe##_##d);
#define SET_FUNC(fe, i, sym, ret, params, args) mc_f##i = fe##_f##i;
#define CHOOSE(fe, name, suffix)                           \
  if (Names(b, n, name, suffix)) {                         \
    MC_DATA(FILL_DATA, fe)                                 \
    MC_FUNCS(SET_FUNC, fe)                                 \
    return gcc_toplev_main(argc, argv);                    \
  }
  MC_FRONT_ENDS(CHOOSE)
  fprintf(stderr, "%.*s: GCC's compilers proper, as cc1, cc1plus, lto1 or lto-dump\n", (int)n, b);
  return 1;
}
