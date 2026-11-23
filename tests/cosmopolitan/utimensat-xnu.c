// Upstream fails on macOS when setting symlink times relative to a dirfd.
#include <fcntl.h>
#include <stdio.h>
#include <stdlib.h>
#include <sys/stat.h>
#include <unistd.h>

int main(void) {
  char directory[] = "/tmp/utimensat-test.XXXXXX";
  if (!mkdtemp(directory)) return 2;
  int dirfd = open(directory, O_RDONLY | O_DIRECTORY);
  int result = 2;
  if (dirfd == -1 || symlinkat("missing", dirfd, "link")) goto done;

  const struct timespec times[2] = {{1234567890, 987654321}, {1234567891, 123456789}};
  if (utimensat(dirfd, "link", times, AT_SYMLINK_NOFOLLOW)) {
    perror("utimensat");
    result = 1;
  } else {
    struct stat st;
    if (!fstatat(dirfd, "link", &st, AT_SYMLINK_NOFOLLOW)) {
      printf("symlink mtime %lld.%09ld\n", (long long)st.st_mtim.tv_sec,
             st.st_mtim.tv_nsec);
      result = st.st_mtim.tv_sec != times[1].tv_sec ||
               st.st_mtim.tv_nsec != times[1].tv_nsec;
    }
  }
  unlinkat(dirfd, "link", 0);
done:
  if (dirfd != -1) close(dirfd);
  rmdir(directory);
  return result;
}
