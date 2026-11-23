# GNU gzip

| Patch | Check |
|---|---|
| 0001 | Run `python3 tests/gzip/argv0.py GZIP_BINARY` to supply a Windows-style argv[0]. It must dispatch as gunzip and preserve the bytes. On Windows, also invoke the installed `gunzip.exe -c INPUT.gz` by its full path. |

Build with `make CPPFLAGS=-DGNU_STANDARD=0` to enable alias dispatch. The
synthetic argv[0] test failed on unmodified 1.13 and passed after the patch.
