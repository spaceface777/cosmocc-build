// Upstream's default thread stack is smaller than the distribution's 8 MiB.
#include <pthread.h>
#include <stdio.h>

int main(void) {
  pthread_attr_t attr;
  size_t size;
  if (pthread_attr_init(&attr)) return 2;
  if (pthread_attr_getstacksize(&attr, &size)) return 2;
  pthread_attr_destroy(&attr);
  printf("default thread stack: %zu bytes\n", size);
  return size != 8 * 1024 * 1024;
}
