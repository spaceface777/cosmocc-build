# Git

| Patch | Check |
|---|---|
| 0001 | Run `git --exec-path` from a relocated installation. Its path must refer to that installation. |
| 0002 | Build with `MULTICALL=YesPlease`. Run `git --version`, `scalar version`, and `git-upload-pack --stateless-rpc --advertise-refs EMPTY_REPO` through the installed aliases. Use `git init --bare EMPTY_REPO` for the fixture. |
