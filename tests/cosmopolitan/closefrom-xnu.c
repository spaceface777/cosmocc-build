// Upstream scans up to the descriptor limit on macOS.
#include <errno.h>
#include <fcntl.h>
#include <stdio.h>
#include <sys/resource.h>
#include <time.h>
#include <unistd.h>

int main(void) {
  int fd = open("/dev/null", O_RDONLY);
  int high = fd == -1 ? -1 : fcntl(fd, F_DUPFD, 100);
  if (high < 100) return 2;

  struct rlimit limit;
  struct timespec before, after;
  if (getrlimit(RLIMIT_NOFILE, &limit) ||
      clock_gettime(CLOCK_MONOTONIC, &before)) return 2;
  closefrom(100);
  if (clock_gettime(CLOCK_MONOTONIC, &after)) return 2;

  long long ns = (after.tv_sec - before.tv_sec) * 1000000000LL +
                 after.tv_nsec - before.tv_nsec;
  printf("closefrom(100): %.3f ms at limit %llu\n", ns / 1000000.0,
         (unsigned long long)limit.rlim_cur);
  if (fcntl(fd, F_GETFD) == -1) return 1;
  close(fd);
  return fcntl(high, F_GETFD) != -1 || errno != EBADF;
}
