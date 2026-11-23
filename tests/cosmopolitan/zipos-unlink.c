// Tests unlink() and rmdir() under /zip (the cosmopolitan patch "Look up
// the parent of a /zip path in unlinkat"). Like Linux on a read-only
// filesystem, a path whose parent is missing raises ENOENT, a parent that
// is a file raises ENOTDIR, and a name in an existing directory raises
// EROFS, whether the name exists or not. The binary's zip must hold a
// directory d/ and a file d/f:
//
//     cosmocc -o unlink_test unlink_test.c
//     mkdir d && echo x >d/f && zip -r test.zip d   # or any zip tool
//     zipcopy test.zip unlink_test
//     ./unlink_test
//
// Prints one line per check, and exits 1 if any check fails.
#include <errno.h>
#include <stdio.h>
#include <string.h>
#include <sys/stat.h>
#include <unistd.h>

static int failures;

static void expect(int rc, int want, const char *call, const char *path) {
  int got = rc == -1 ? errno : 0;
  int ok = rc == -1 && got == want;
  char got_text[64], want_text[64];  // strerror() may reuse one buffer
  snprintf(got_text, sizeof(got_text), "%s", got ? strerror(got) : "success");
  snprintf(want_text, sizeof(want_text), "%s", strerror(want));
  printf("%s %s(\"%s\") -> %s (want %s)\n", ok ? "ok  " : "FAIL", call, path,
         got_text, want_text);
  failures += !ok;
}

static void check_unlink(const char *path, int want) {
  errno = 0;
  expect(unlink(path), want, "unlink", path);
}

static void check_rmdir(const char *path, int want) {
  errno = 0;
  expect(rmdir(path), want, "rmdir", path);
}

int main(void) {
  struct stat st;
  if (stat("/zip/d/f", &st) || !S_ISREG(st.st_mode) || stat("/zip/d", &st) ||
      !S_ISDIR(st.st_mode)) {
    fprintf(stderr, "the zip needs d/ and d/f (see the comment at the top)\n");
    return 2;
  }

  // a name in an existing directory: read-only, whether it exists or not
  check_unlink("/zip/d/f", EROFS);
  check_unlink("/zip/d/missing", EROFS);
  check_unlink("/zip/top-level-missing", EROFS);
  check_rmdir("/zip/d", EROFS);
  check_rmdir("/zip/d/", EROFS);

  // the parent doesn't exist, or isn't a directory
  check_unlink("/zip/missing/f", ENOENT);
  check_unlink("/zip/missing/f/", ENOENT);
  check_unlink("/zip/d/missing/f", ENOENT);
  check_unlink("/zip//missing//f", ENOENT);
  check_rmdir("/zip/missing/sub", ENOENT);
  check_unlink("/zip/d/f/x", ENOTDIR);

  // Python's import cleanup, which ignores only ENOENT
  check_unlink("/zip/lib/python315.zip/locker.pyc", ENOENT);

  return failures ? 1 : 0;
}
