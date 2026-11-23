// Upstream fails on x86-64 macOS and Windows.
#include <stdio.h>
#include <sys/auxv.h>
#include <unistd.h>

int main(void) {
  unsigned long aux = getauxval(AT_PAGESZ);
  int page = getpagesize();
  printf("getauxval(AT_PAGESZ)=%lu getpagesize()=%d\n", aux, page);
  return aux != (unsigned long)page;
}
