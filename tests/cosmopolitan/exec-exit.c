// Upstream reports the wrong exit status to a native Windows parent.
#include <stdio.h>
#include <string.h>
#include <unistd.h>

int main(int argc, char **argv) {
  if (argc == 1) return 37;
  if (argc != 2 || strcmp(argv[1], "exec")) return 2;
  execl(argv[0], argv[0], (char *)NULL);
  perror("execl");
  return 2;
}
