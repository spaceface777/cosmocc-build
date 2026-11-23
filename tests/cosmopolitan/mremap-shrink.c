// On Linux, upstream can still track the tail after an in-place shrink.
#define _GNU_SOURCE
#include <stdio.h>
#include <sys/mman.h>
#include <unistd.h>

extern int kisdangerous(const void *);

int main(void) {
  size_t page = getpagesize();
  char *map = mmap(NULL, 2 * page, PROT_READ | PROT_WRITE,
                   MAP_PRIVATE | MAP_ANONYMOUS, -1, 0);
  if (map == MAP_FAILED) return 2;
  map[0] = 'x';
  if (mremap(map, 2 * page, page, 0) != map || map[0] != 'x') return 1;
  if (!kisdangerous(map + page)) {
    fputs("libc still tracks the freed page\n", stderr);
    return 1;
  }

  void *tail = mmap(map + page, page, PROT_READ | PROT_WRITE,
                    MAP_PRIVATE | MAP_ANONYMOUS | MAP_FIXED_NOREPLACE, -1, 0);
  if (tail != map + page) {
    perror("map the freed page");
    return 1;
  }
  int result = munmap(tail, page) || munmap(map, page);
  return result != 0;
}
