// On Linux, an unlucky vDSO address can invalidate the main stack range.
#define _GNU_SOURCE
#include <pthread.h>
#include <stdint.h>
#include <stdio.h>

int main(void) {
  pthread_attr_t attr;
  void *base;
  size_t size;
  if (pthread_getattr_np(pthread_self(), &attr)) return 2;
  int error = pthread_attr_getstack(&attr, &base, &size);
  pthread_attr_destroy(&attr);
  if (error) return 2;

  uintptr_t local = (uintptr_t)&size;
  if (local < (uintptr_t)base || local - (uintptr_t)base >= size) {
    fputs("a local variable lies outside the reported stack\n", stderr);
    return 1;
  }
  return 0;
}
