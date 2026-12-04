# GNU awk

| Patch | Check |
|---|---|
| 0001 | The gawk job must link: before the patch, lld reported `duplicate symbol: err` (gawk's `msg.o` and the libc's `err.o`). Then `gawk 'BEGIN { print "x" \| "cat" }'` must print `x`, and `gawk 'BEGIN { print 1/0 }'` must print gawk's `fatal: division by zero attempted`, which goes through the renamed function. |

gawk 5.4.2 links `popen()` on every Unix (`do_dump_node`), and Cosmopolitan's `popen()`
links its built-in shell's `sed`, which calls BSD's `err()`. gawk 5.3.2 compiled `popen()`
only for simulated pipes, VMS and MinGW, so it never linked `err.o`.
