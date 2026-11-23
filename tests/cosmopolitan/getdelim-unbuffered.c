// Upstream master fails with unbuffered stdin.
#define _POSIX_C_SOURCE 200809L
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

int main(void) {
  char *line = NULL;
  size_t size = 0;
  if (setvbuf(stdin, NULL, _IONBF, 0)) return 2;
  ssize_t n = getdelim(&line, &size, ':', stdin);
  printf("getdelim returned %zd\n", n);
  int failed = n != 2 || strcmp(line, "x:");
  free(line);
  return failed;
}
