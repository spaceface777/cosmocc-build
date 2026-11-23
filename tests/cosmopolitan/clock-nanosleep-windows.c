// Upstream can wake early on native Windows.
#include <stdio.h>
#include <time.h>

int main(void) {
  for (int i = 0; i < 64; ++i) {
    long milliseconds = 5 + i % 41;
    struct timespec delay = {0, milliseconds * 1000000L};
    struct timespec before, after;
    if (clock_gettime(CLOCK_MONOTONIC, &before)) return 2;
    if (clock_nanosleep(CLOCK_MONOTONIC, 0, &delay, NULL)) return 2;
    if (clock_gettime(CLOCK_MONOTONIC, &after)) return 2;
    long long elapsed = (after.tv_sec - before.tv_sec) * 1000000000LL +
                        after.tv_nsec - before.tv_nsec;
    if (elapsed < delay.tv_nsec) {
      printf("slept %.3f ms, requested %ld ms\n", elapsed / 1000000.0,
             milliseconds);
      return 1;
    }
  }
  puts("All sleeps lasted at least as long as requested");
  return 0;
}
