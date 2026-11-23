# XZ Utils

Upstream can treat a Windows directory name as an xz alias. From Command Prompt,
copy the built `xz.exe` into a directory called `xzcat-test`. Run these commands
with a short plain-text file called `input.txt`:

```bat
xzcat-test\xz.exe -c input.txt > input.xz
xzcat-test\xz.exe -dc input.xz > actual.txt
fc /b input.txt actual.txt
```

The first command must compress its input. The round trip must preserve the bytes.

On a host that can run the xz binary directly, `python3 tests/xz/argv0.py /path/to/xz`
sets a Windows-style argv[0] and checks the same round trip.

The argv[0] probe failed on unmodified 5.8.4 and upstream
[`c308e9f27201`](https://github.com/tukaani-project/xz/commit/c308e9f27201300fd042d3e7324a21e55c25852f).
It passed on both after rebuilding with the CLI patch.
