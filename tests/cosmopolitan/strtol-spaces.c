// Upstream master converts nothing after "\n", "\v", "\f", or "\r".
#include <stdio.h>
#include <stdlib.h>
#include <wchar.h>

int main(void) {
  const char *spaces = " \t\n\v\f\r";
  int failed = 0;
  for (const char *p = spaces; *p; p++) {
    char s[] = {*p, '5', 0};
    wchar_t w[] = {(unsigned char)*p, L'5', 0};
    char *e1, *e2, *e3;
    wchar_t *e4;
    long a = strtol(s, &e1, 10);
    unsigned long long b = strtoull(s, &e2, 10);
    long long c = strtoll(s, &e3, 0);
    long d = wcstol(w, &e4, 10);
    int ok = a == 5 && b == 5 && c == 5 && d == 5 && e1 == s + 2 && e2 == s + 2 &&
             e3 == s + 2 && e4 == w + 2;
    printf("0x%02x: %s\n", *p, ok ? "ok" : "not skipped");
    failed |= !ok;
  }
  char *end;
  const char *none = "\n x";
  strtoul(none, &end, 10);
  if (end != none) {
    printf("no conversion: endptr moved\n");
    failed = 1;
  }
  return failed;
}
