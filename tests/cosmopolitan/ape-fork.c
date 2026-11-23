// A fixed-address APE can hang in fork on Apple Silicon macOS 26.
#include <sys/wait.h>
#include <unistd.h>

int main(void) {
  pid_t child = fork();
  if (child == 0) _exit(0);
  if (child < 0) return 2;
  int status;
  if (waitpid(child, &status, 0) != child) return 2;
  return !WIFEXITED(status) || WEXITSTATUS(status) != 0;
}
