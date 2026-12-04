// recompress DIR: deflates the zip assets that the programs under DIR store
// uncompressed, and the debug information of its libraries, in place.
//
// The release archive keeps the programs' /zip assets (their symbol tables,
// time zone data, Python's library, ...) uncompressed, so that xz compresses
// them across the whole archive, which makes a smaller download. Installed,
// they take more disk than they need: the installers build this program with
// the toolchain that they just unpacked (cc and the zlib that it comes with),
// which tests that toolchain on the machine, and run it over the new tree.
//
// Each stored entry is deflated at the best level, unless that saves nothing,
// except Python's compiled modules (*.pyc), which imports read and which stay
// as fast to load as they are stored, and what the runtime reads without the
// zip file system (.ape/, the Windows on ARM64 loader of a fat APE). Only the
// zip at the end of a file changes: the program before it stays as it is.
// A zip that this doesn't understand completely (zip64, data descriptors,
// encryption, anything between its records) is left alone. The files are
// rewritten in place, so that hard links (Windows' aliases) keep sharing
// them, and each file once, whatever its number of names; the installers do
// this in a staging directory, before the new tree replaces the old one.
// Every deflated entry is inflated again and checked against its CRC before
// anything is written.
//
// The libraries (lib*.a) likewise come with their debug information
// uncompressed, which xz compresses better than zlib can. Each gets it
// zlib-compressed by the bundle's objcopy (llvm-objcopy where the bundle has
// it, which is faster; GNU's otherwise), which GCC's ld and lld read
// (zlib: the bundle's binutils don't read zstd). A library that objcopy
// can't handle (another target's, as the Pico runtimes' for GNU's objcopy)
// stays as it is.
//
// It prints one line: how much smaller the tree became.

#include <errno.h>
#include <fcntl.h>
#include <ftw.h>
#include <pthread.h>
#include <spawn.h>
#include <stdbool.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/stat.h>
#include <sys/wait.h>
#include <time.h>
#include <unistd.h>
#include <zlib.h>

#define LFILE_MAGIC 0x04034b50
#define CFILE_MAGIC 0x02014b50
#define EOCD_MAGIC  0x06054b50
#define LFILE_SIZE  30
#define CFILE_SIZE  46
#define EOCD_SIZE   22
#define STORED      0
#define DEFLATED    8

static unsigned R16(const unsigned char *p) {
  return p[0] | p[1] << 8;
}
static uint32_t R32(const unsigned char *p) {
  return p[0] | p[1] << 8 | p[2] << 16 | (uint32_t)p[3] << 24;
}
static void W16(unsigned char *p, unsigned x) {
  p[0] = x;
  p[1] = x >> 8;
}
static void W32(unsigned char *p, uint32_t x) {
  p[0] = x;
  p[1] = x >> 8;
  p[2] = x >> 16;
  p[3] = x >> 24;
}

extern char **environ;

static const char *prog = "recompress";

// the files to look at, which the threads take in turn
struct file {
  char *path;
  dev_t dev;
  ino_t ino;
};
static struct file *paths;
static size_t npaths, cpaths;
static size_t next_path, end_path;  // the workers take paths[next_path..end_path)
static pthread_mutex_t lock;
static long long total_before, total_after;
static size_t changed_files, changed_libraries;
static const char *objcopy;  // for the libraries' debug information
static bool failed;

static void *xrealloc(void *p, size_t n) {
  if (!(p = realloc(p, n ? n : 1))) {
    fprintf(stderr, "%s: out of memory\n", prog);
    exit(1);
  }
  return p;
}

static int add_path(const char *path, const struct stat *st, int type,
                    struct FTW *ftw) {
  (void)ftw;
  if (type == FTW_F && S_ISREG(st->st_mode) && st->st_size >= EOCD_SIZE) {
    if (npaths == cpaths)
      paths = xrealloc(paths, (cpaths = cpaths * 2 + 64) * sizeof(*paths));
    paths[npaths++] = (struct file){strdup(path), st->st_dev, st->st_ino};
  }
  return 0;
}

static bool is_library(const char *path) {
  size_t n = strlen(path);
  return n > 2 && !strcmp(path + n - 2, ".a");
}

// the libraries first: they take longest, each in its own objcopy
static int libraries_first(const void *a, const void *b) {
  const struct file *x = a, *y = b;
  return is_library(y->path) - is_library(x->path);
}

static int by_inode(const void *a, const void *b) {
  const struct file *x = a, *y = b;
  if (x->dev != y->dev)
    return x->dev < y->dev ? -1 : 1;
  return x->ino < y->ino ? -1 : x->ino > y->ino;
}

static bool keep_stored(const unsigned char *name, size_t n) {
  return (n >= 4 && !memcmp(name + n - 4, ".pyc", 4)) ||
         (n >= 5 && !memcmp(name, ".ape/", 5));
}

// deflates data at the best level, raw (as zip has it); 0 if that's no smaller
static unsigned char *deflate_raw(const unsigned char *data, size_t size,
                                  size_t *out_size) {
  z_stream zs = {0};
  if (deflateInit2(&zs, Z_BEST_COMPRESSION, Z_DEFLATED, -MAX_WBITS, 9,
                   Z_DEFAULT_STRATEGY) != Z_OK)
    return 0;
  size_t cap = deflateBound(&zs, size);
  unsigned char *out = xrealloc(0, cap);
  zs.next_in = (unsigned char *)data;
  zs.avail_in = size;
  zs.next_out = out;
  zs.avail_out = cap;
  int rc = deflate(&zs, Z_FINISH);
  deflateEnd(&zs);
  if (rc != Z_STREAM_END || zs.total_out >= size) {
    free(out);
    return 0;
  }
  *out_size = zs.total_out;
  return out;
}

// inflates a deflated entry again and checks it against the entry's CRC
static bool check(const unsigned char *data, size_t size, size_t usize,
                  uint32_t crc) {
  z_stream zs = {0};
  if (inflateInit2(&zs, -MAX_WBITS) != Z_OK)
    return false;
  unsigned char *out = xrealloc(0, usize);
  zs.next_in = (unsigned char *)data;
  zs.avail_in = size;
  zs.next_out = out;
  zs.avail_out = usize;
  int rc = inflate(&zs, Z_FINISH);
  bool ok = rc == Z_STREAM_END && zs.total_out == usize &&
            crc32(0, out, usize) == crc;
  inflateEnd(&zs);
  free(out);
  return ok;
}

struct entry {
  unsigned char *cfile;  // its central directory record, in the copy
  size_t cfile_size;
  uint32_t lfile;  // its local file record's offset
  unsigned char *data;  // what goes in its place: 0 for the same
  size_t data_size;
};

static int by_offset(const void *a, const void *b) {
  uint32_t x = ((const struct entry *)a)->lfile;
  uint32_t y = ((const struct entry *)b)->lfile;
  return x < y ? -1 : x > y;
}

// compresses one library's debug information: 1 if it became smaller, else 0
// (objcopy couldn't, or it saved nothing), -1 on error
static int compress_debug(const char *path, long long *before, long long *after) {
  int rc = 0, pid, ws, fd = -1, out = -1;
  struct stat st, nst;
  char *tmp = xrealloc(0, strlen(path) + 16), *buf = 0;
  strcpy(stpcpy(tmp, path), ".recompress");
  char *argv[] = {(char *)objcopy, "--compress-debug-sections=zlib", (char *)path, tmp, 0};
  posix_spawn_file_actions_t fa;
  posix_spawn_file_actions_init(&fa);
  posix_spawn_file_actions_addopen(&fa, 1, "/dev/null", O_WRONLY, 0);
  posix_spawn_file_actions_addopen(&fa, 2, "/dev/null", O_WRONLY, 0);
  int err = posix_spawn(&pid, objcopy, &fa, 0, argv, environ);
  posix_spawn_file_actions_destroy(&fa);
  if (err || waitpid(pid, &ws, 0) == -1 || !WIFEXITED(ws) || WEXITSTATUS(ws) ||
      stat(path, &st) || stat(tmp, &nst) || nst.st_size >= st.st_size)
    goto done;
  // the smaller library in place of the old one's contents, which keeps its
  // links, as for the programs
  buf = xrealloc(0, nst.st_size);
  if ((fd = open(tmp, O_RDONLY)) == -1 ||
      pread(fd, buf, nst.st_size, 0) != nst.st_size ||
      (out = open(path, O_WRONLY)) == -1 ||
      pwrite(out, buf, nst.st_size, 0) != nst.st_size ||
      ftruncate(out, nst.st_size)) {
    fprintf(stderr, "%s: %s: %s\n", prog, path, strerror(errno));
    rc = -1;
    goto done;
  }
  *before = st.st_size;
  *after = nst.st_size;
  rc = 1;
done:
  if (fd != -1)
    close(fd);
  if (out != -1 && close(out) && rc > 0) {
    fprintf(stderr, "%s: %s: %s\n", prog, path, strerror(errno));
    rc = -1;
  }
  unlink(tmp);
  free(buf);
  free(tmp);
  return rc;
}

// recompresses one file: 1 if it changed, 0 if it didn't need to, -1 on error
static int recompress(const char *path, long long *before, long long *after) {
  int rc = 0, fd;
  struct stat st;
  unsigned char tail[EOCD_SIZE + 65535], *eocd = 0, *zip = 0, *out = 0;
  struct entry *e = 0;
  size_t n = 0, i;
  // read-only until there's something to write: a running program, such as
  // the APE loader that runs this one, can't be opened for writing
  if ((fd = open(path, O_RDONLY)) == -1 || fstat(fd, &st)) {
    fprintf(stderr, "%s: %s: %s\n", prog, path, strerror(errno));
    if (fd != -1)
      close(fd);
    return -1;
  }
  // the end record, with the comment (if any) that runs to the end of the file
  size_t size = st.st_size;
  size_t t = size < sizeof(tail) ? size : sizeof(tail);
  if (pread(fd, tail, t, size - t) != (ssize_t)t)
    goto ioerror;
  for (size_t j = t - EOCD_SIZE + 1; j-- > 0;) {
    if (R32(tail + j) == EOCD_MAGIC && j + EOCD_SIZE + R16(tail + j + 20) == t) {
      eocd = tail + j;
      break;
    }
  }
  if (!eocd)
    goto done;  // no zip
  size_t eocd_off = size - t + (eocd - tail);
  size_t records = R16(eocd + 10);
  uint32_t cd_size = R32(eocd + 12), cd_off = R32(eocd + 16);
  if (R16(eocd + 4) || R16(eocd + 6) || R16(eocd + 8) != records ||
      records == 0xffff || cd_off == 0xffffffff ||
      (uint64_t)cd_off + cd_size != eocd_off)
    goto done;  // a split, zip64 or otherwise unusual archive
  // read the central directory, then everything from the first local file on
  unsigned char *cd = xrealloc(0, cd_size);
  if (pread(fd, cd, cd_size, cd_off) != (ssize_t)cd_size) {
    free(cd);
    goto ioerror;
  }
  e = xrealloc(0, (records ? records : 1) * sizeof(*e));
  uint32_t first = cd_off;
  bool any = false;
  for (size_t p = 0; n < records; ++n) {
    if (p + CFILE_SIZE > cd_size || R32(cd + p) != CFILE_MAGIC)
      goto unusual;
    unsigned char *c = cd + p;
    size_t len = CFILE_SIZE + R16(c + 28) + R16(c + 30) + R16(c + 32);
    if (p + len > cd_size || (R16(c + 8) & 9))  // encrypted, or a descriptor
      goto unusual;
    if (R32(c + 20) == 0xffffffff || R32(c + 24) == 0xffffffff ||
        R32(c + 42) == 0xffffffff)
      goto unusual;  // zip64
    e[n] = (struct entry){.cfile = c, .cfile_size = len, .lfile = R32(c + 42)};
    if (e[n].lfile < first)
      first = e[n].lfile;
    if (R16(c + 10) == STORED && R32(c + 24) &&
        !keep_stored(c + CFILE_SIZE, R16(c + 28)))
      any = true;
    p += len;
  }
  if (!any)
    goto freecd;  // nothing to compress (an earlier run, or all kept)
  zip = xrealloc(0, cd_off - first);
  if (pread(fd, zip, cd_off - first, first) != (ssize_t)(cd_off - first))
    goto ioerrorcd;
  // the local files must fill [first, cd_off) exactly, in some order
  struct entry *s = xrealloc(0, n * sizeof(*s));
  memcpy(s, e, n * sizeof(*s));
  qsort(s, n, sizeof(*s), by_offset);
  uint32_t at = first;
  for (i = 0; i < n; ++i) {
    unsigned char *l = zip + (s[i].lfile - first);
    if (s[i].lfile != at || at + LFILE_SIZE > cd_off ||
        R32(l) != LFILE_MAGIC ||
        R32(s[i].cfile + 20) != R32(l + 18) ||  // compressed size
        R16(s[i].cfile + 10) != R16(l + 8)) {   // method
      free(s);
      goto unusual;
    }
    at += LFILE_SIZE + R16(l + 26) + R16(l + 28) + R32(l + 18);
    if (at > cd_off) {
      free(s);
      goto unusual;
    }
  }
  free(s);
  if (at != cd_off)
    goto unusual;
  // compress, and check each result
  bool smaller = false;
  for (i = 0; i < n; ++i) {
    unsigned char *c = e[i].cfile;
    if (R16(c + 10) != STORED || !R32(c + 24) ||
        keep_stored(c + CFILE_SIZE, R16(c + 28)))
      continue;
    unsigned char *l = zip + (e[i].lfile - first);
    unsigned char *data = l + LFILE_SIZE + R16(l + 26) + R16(l + 28);
    size_t usize = R32(c + 24);
    e[i].data = deflate_raw(data, usize, &e[i].data_size);
    if (e[i].data && !check(e[i].data, e[i].data_size, usize, R32(c + 16))) {
      fprintf(stderr, "%s: %s: %.*s: deflate failed its check\n", prog, path,
              (int)R16(c + 28), c + CFILE_SIZE);
      rc = -1;
      goto freeall;
    }
    smaller |= !!e[i].data;
  }
  if (!smaller)
    goto freeall;  // already as small as deflate makes it
  // the new zip: the local files in their old order, then the directory
  qsort(e, n, sizeof(*e), by_offset);
  size_t cap = (cd_off - first) + cd_size + (size - eocd_off), o = 0;
  out = xrealloc(0, cap);
  for (i = 0; i < n; ++i) {
    unsigned char *l = zip + (e[i].lfile - first);
    size_t head = LFILE_SIZE + R16(l + 26) + R16(l + 28);
    size_t csize = e[i].data ? e[i].data_size : R32(l + 18);
    memcpy(out + o, l, head);
    W32(e[i].cfile + 42, first + o);
    if (e[i].data) {
      W16(out + o + 4, 20);  // version needed: deflate
      W16(out + o + 8, DEFLATED);
      W32(out + o + 18, csize);
      W16(e[i].cfile + 6, 20);
      W16(e[i].cfile + 10, DEFLATED);
      W32(e[i].cfile + 20, csize);
      memcpy(out + o + head, e[i].data, csize);
    } else {
      memcpy(out + o + head, l + head, csize);
    }
    o += head + csize;
  }
  uint32_t new_cd = first + o;
  memcpy(out + o, cd, cd_size);  // the records, changed in place above
  o += cd_size;
  memcpy(out + o, eocd, size - eocd_off);  // and the end record, with its comment
  W32(out + o + 16, new_cd);
  o += size - eocd_off;
  // write it over the old zip, and cut what's left
  int wfd = open(path, O_RDWR);
  if (wfd == -1)
    goto ioerrorall;
  if (pwrite(wfd, out, o, first) != (ssize_t)o || ftruncate(wfd, first + o)) {
    close(wfd);
    goto ioerrorall;
  }
  if (close(wfd))
    goto ioerrorall;
  *before += size - first;
  *after += o;
  rc = 1;
  goto freeall;
ioerrorall:
  rc = -1;
  fprintf(stderr, "%s: %s: %s\n", prog, path, strerror(errno));
freeall:
  for (i = 0; i < n; ++i)
    free(e[i].data);
  free(out);
  free(zip);
  goto freecd;
unusual:
  rc = 0;  // leave it alone
  goto freecd;
ioerrorcd:
  rc = -1;
  fprintf(stderr, "%s: %s: %s\n", prog, path, strerror(errno));
freecd:
  free(cd);
  free(e);
  goto done;
ioerror:
  rc = -1;
  fprintf(stderr, "%s: %s: %s\n", prog, path, strerror(errno));
done:
  close(fd);
  return rc;
}

static void *worker(void *arg) {
  (void)arg;
  for (;;) {
    pthread_mutex_lock(&lock);
    size_t i = next_path < end_path ? next_path++ : end_path;
    pthread_mutex_unlock(&lock);
    if (i >= end_path)
      return 0;
    long long before = 0, after = 0;
    bool library = is_library(paths[i].path);
    int rc = !library    ? recompress(paths[i].path, &before, &after)
             : objcopy ? compress_debug(paths[i].path, &before, &after)
                       : 0;
    pthread_mutex_lock(&lock);
    if (rc < 0)
      failed = true;
    if (rc > 0) {
      ++*(library ? &changed_libraries : &changed_files);
      total_before += before;
      total_after += after;
    }
    pthread_mutex_unlock(&lock);
  }
}

// runs the workers over paths[next_path..end) and waits for them
static void run_workers(size_t end) {
  long cpus = sysconf(_SC_NPROCESSORS_ONLN);
  int nthreads = cpus < 1 ? 1 : cpus > 16 ? 16 : cpus;
  pthread_t th[16];
  end_path = end;
  for (int i = 0; i < nthreads; ++i)
    if (pthread_create(th + i, 0, worker, 0)) {
      nthreads = i;
      break;
    }
  if (!nthreads)
    worker(0);
  for (int i = 0; i < nthreads; ++i)
    pthread_join(th[i], 0);
}

int main(int argc, char *argv[]) {
  if (argc != 2) {
    fprintf(stderr, "usage: %s DIR\n", argc ? argv[0] : prog);
    return 2;
  }
  struct timespec t0, t1;
  pthread_mutex_init(&lock, 0);
  clock_gettime(CLOCK_MONOTONIC, &t0);
  if (nftw(argv[1], add_path, 64, FTW_PHYS)) {
    fprintf(stderr, "%s: %s: %s\n", prog, argv[1], strerror(errno));
    return 1;
  }
  // one name for each file: hard links are the same file
  qsort(paths, npaths, sizeof(*paths), by_inode);
  size_t k = 0;
  for (size_t i = 0; i < npaths; ++i)
    if (!k || by_inode(paths + k - 1, paths + i))
      paths[k++] = paths[i];
  npaths = k;
  qsort(paths, npaths, sizeof(*paths), libraries_first);
  // the bundle's objcopy: DIR/bin/llvm-objcopy, else objcopy (.exe on Windows)
  static const char *const kObjcopy[] = {"llvm-objcopy.exe", "llvm-objcopy",
                                         "objcopy.exe", "objcopy"};
  for (size_t i = 0; i < sizeof(kObjcopy) / sizeof(*kObjcopy) && !objcopy; ++i) {
    char *f = xrealloc(0, strlen(argv[1]) + 32);
    strcpy(stpcpy(stpcpy(f, argv[1]), "/bin/"), kObjcopy[i]);
    if (!access(f, X_OK))
      objcopy = f;
    else
      free(f);
  }
  // the libraries, then the programs: objcopy is one of the programs (a name of the bundle's
  // multicall binutils or llvm), and Windows can't write a program while it runs
  size_t nlibraries = 0;
  while (nlibraries < npaths && is_library(paths[nlibraries].path))
    ++nlibraries;
  run_workers(nlibraries);
  run_workers(npaths);
  clock_gettime(CLOCK_MONOTONIC, &t1);
  if (failed)
    return 1;
  double secs = (t1.tv_sec - t0.tv_sec) + (t1.tv_nsec - t0.tv_nsec) / 1e9;
  if (changed_files || changed_libraries)
    printf("%.0f MB saved (%zu programs, %zu libraries, %.1f s)\n",
           (total_before - total_after) / 1e6, changed_files, changed_libraries, secs);
  else
    printf("nothing to compress\n");
  return 0;
}
