// Upstream can hang creating a thread under Rosetta.
#include <errno.h>
#include <pthread.h>
#include <stdio.h>

static void *run(void *arg) {
  return arg;
}

int main(void) {
  pthread_t thread;
  int error = pthread_create(&thread, NULL, run, NULL);
  if (!error) pthread_join(thread, NULL);
  printf("pthread_create: %d (ENOTSUP=%d)\n", error, ENOTSUP);
  return error != ENOTSUP;
}
