# GNU gzip

| Patch | Check |
|---|---|
| 0001 | Run `python3 tests/gzip/argv0.py GZIP_BINARY` to supply a Windows-style argv[0]. It must dispatch as gunzip and preserve the bytes. On Windows, also invoke the installed `gunzip.exe -c INPUT.gz` by its full path. |
| 0002 | Build gzip 1.15 with Clang: before the patch, `ATDIR_SET_ERROR`'s enum was "not an integer constant expression". Then `gzip -r DIR` and `gzip -dr DIR` on a directory with a subdirectory must compress and restore each file (the `atdir_set` path). |

Build with `make CPPFLAGS=-DGNU_STANDARD=0` to enable alias dispatch. The
synthetic argv[0] test failed on unmodified 1.13 and passed after the patch.
