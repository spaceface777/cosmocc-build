# GNU awk

| Patch | Check |
|---|---|
| 0001 | Run `sh tests/gawk/no-extensions.sh SOURCE` against gawk 5.3.2. Both configure flag rewrites must skip the missing extension Makefile. |

The short test and full configure check both reported a missing Makefile before
the patch and passed after it.

The patch changes the generated configure script in the pinned release.
An upstream submission would also need the corresponding change in its source.
