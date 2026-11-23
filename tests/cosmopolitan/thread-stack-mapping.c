// On Linux, upstream can leave most of a new thread's stack unmapped.
#define _GNU_SOURCE
#include <pthread.h>
#include <stdio.h>
#include <sys/mman.h>
#include <unistd.h>

static void *check_stack(void *arg) {
  int *result = arg;
  pthread_attr_t attr;
  void *base;
  size_t size;
  if (pthread_getattr_np(pthread_self(), &attr)) return NULL;
  int error = pthread_attr_getstack(&attr, &base, &size);
  pthread_attr_destroy(&attr);
  if (error) return NULL;

  size_t page = getpagesize();
  char *middle = (char *)base + size / page / 2 * page;
  unsigned char state;
  *result = mincore(middle, page, &state) != 0;
  if (*result) perror("mincore in the middle of the stack");
  return NULL;
}

int main(void) {
  pthread_attr_t attr;
  pthread_t thread;
  int result = 2;
  if (pthread_attr_init(&attr) ||
      pthread_attr_setstacksize(&attr, 1024 * 1024) ||
      pthread_create(&thread, &attr, check_stack, &result)) return 2;
  pthread_attr_destroy(&attr);
  if (pthread_join(thread, NULL)) return 2;
  return result;
}
