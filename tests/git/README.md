# Git

| Patch | Check |
|---|---|
| 0001 | Run `git --exec-path` from a relocated installation. Its path must refer to that installation. |
| 0002 | Build with `MULTICALL=YesPlease`. Run `git --version`, `scalar version`, and `git-upload-pack --stateless-rpc --advertise-refs EMPTY_REPO` through the installed aliases. Use `git init --bare EMPTY_REPO` for the fixture. |

Git links no OpenSSL (`tools/git.sh`). The job fails if the executable contains OpenSSL's version
string. The package test runs `git ls-remote https://github.com/git/git HEAD`, which verifies the
server's certificate through GnuTLS and the CA bundle in the executable.
