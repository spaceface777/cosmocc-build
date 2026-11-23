"""Upstream treats an xzcat directory in a Windows argv[0] as the command."""
import subprocess
import sys

if len(sys.argv) != 2:
    raise SystemExit("usage: argv0.py XZ_BINARY")

xz = sys.argv[1]
text = b"hello from xz\n"
compressed = subprocess.run(
    [r"C:\xzcat-test\xz.exe", "-c"], executable=xz, input=text,
    stdout=subprocess.PIPE, check=True,
).stdout
plain = subprocess.run(
    [r"C:\xz-test\xzcat.exe"], executable=xz, input=compressed,
    stdout=subprocess.PIPE, check=True,
).stdout
if plain != text:
    raise SystemExit("xz round trip changed the input")
