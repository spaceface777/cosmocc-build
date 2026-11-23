// Upstream fails on macOS with OpenZFS.
#include <dirent.h>
#include <errno.h>
#include <stdio.h>
#include <string.h>

int main(int argc, char **argv) {
  if (argc != 2) return 2;
  DIR *dir = opendir(argv[1]);
  if (!dir) {
    perror("opendir");
    return 2;
  }
  int found = 0;
  errno = 0;
  struct dirent *entry;
  while ((entry = readdir(dir))) {
    if (!strcmp(entry->d_name, ".") || !strcmp(entry->d_name, "..")) continue;
    if (strcmp(entry->d_name, "entry")) {
      puts("unexpected directory entry");
      closedir(dir);
      return 1;
    }
    ++found;
  }
  int read_error = errno;
  closedir(dir);
  printf("entries named entry: %d\n", found);
  return read_error || found != 1;
}
