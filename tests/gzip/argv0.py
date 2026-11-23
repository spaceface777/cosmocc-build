"""Upstream gzip can miss gunzip in a Windows-style invocation path."""
import gzip
import subprocess
import sys

if len(sys.argv) != 2:
    raise SystemExit("usage: argv0.py GZIP_BINARY")

text = b"gzip probe\n"
result = subprocess.run(
    [r"C:\bundled\gunzip", "-c"], executable=sys.argv[1],
    input=gzip.compress(text), stdout=subprocess.PIPE, check=True,
)
if result.stdout != text:
    raise SystemExit("gunzip did not decompress its input")
