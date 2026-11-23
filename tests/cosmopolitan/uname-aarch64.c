// Upstream reports arm64 on Apple Silicon.
#include <stdio.h>
#include <string.h>
#include <sys/utsname.h>

int main(void) {
  struct utsname host;
  if (uname(&host)) return 2;
  puts(host.machine);
  return strcmp(host.machine, "aarch64") != 0;
}
