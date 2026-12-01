# CPython

Run `sh tests/python/bundle.sh DIR` against the packaged interpreter.

| Patch | Check |
|---|---|
| 0001 | The bundle test checks PYTHONPATH, isolation from PYTHONHOME and the user site, embedded libraries, and `sys.executable` through an alias. |
| 0002 | The same test starts children, redirects pipes, and checks sessions. Run on Windows too. |
| 0003 | Run the CPython PGO task, including threaded imports. A thread must complete a parser workload that overflows the old default stack. |
| 0004 | The bundle test checks that `sysconfig.get_platform()` is `cosmo-<machine>`. |
