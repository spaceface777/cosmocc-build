// Calls UnmapViewOfFile2() on Windows. Without the import from the memory API
// set (cosmopolitan change 0011), the program does not start: the loader stops with
// STATUS_ENTRYPOINT_NOT_FOUND (0xc0000139). With it, the program prints "ok".
#include <cosmo.h>
#include <libc/dce.h>
#include <libc/nt/enum/filemapflags.h>
#include <libc/nt/enum/pageflags.h>
#include <libc/nt/memory.h>
#include <stdint.h>
#include <stdio.h>

int32_t UnmapViewOfFile2(int64_t, const void *, uint32_t);

int main(void) {
  if (!IsWindows()) {
    puts("skipped: not windows");
    return 0;
  }
  int64_t h = CreateFileMapping(-1, 0, kNtPageReadwrite, 0, 65536, 0);
  char *p = h ? MapViewOfFileEx(h, kNtFileMapWrite, 0, 0, 65536, 0) : 0;
  if (!p) {
    puts("could not map a view");
    return 2;
  }
  if (!UnmapViewOfFile2(-1, p, 0)) {
    puts("UnmapViewOfFile2 failed");
    return 1;
  }
  puts("ok");
  return 0;
}
