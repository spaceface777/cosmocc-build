// The stock zone list omits America/Coyhaique.
#include <stdio.h>
#include <sys/stat.h>
#include <time.h>

int main(void) {
  time_t now = time(NULL);
  struct stat zone;
  if (!localtime(&now)) return 2;
  if (stat("/zip/usr/share/zoneinfo/America/Coyhaique", &zone)) {
    perror("America/Coyhaique");
    return 1;
  }
  return zone.st_size == 0;
}
