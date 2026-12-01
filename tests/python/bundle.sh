#!/bin/sh
# bundle.sh <toolchain>: test the bundled Python: its identity, the pinned packages, PYTHONPATH,
# isolation from PYTHONHOME and the user site, subprocess (cwd, sessions, pipes, killpg),
# sys.executable through an alias, and the west launcher's argument boundaries, from a directory
# whose path has spaces.
set -eu

[ $# -eq 1 ] || { echo "usage: $0 <toolchain>" >&2; exit 2; }
tc=$(cd "$1" && pwd)
py=$tc/bin/python

t=$(mktemp -d)
trap 'rm -rf "$t"' EXIT
d="$t/work dir"
mkdir -p "$d/bin dir" "$d/user site" "$d/env path"
# PYTHONPATH's module, and one that shadows the standard library, if the user site were used
printf 'FROM = "PYTHONPATH"\n' >"$d/env path/envmod.py"
mkdir -p "$d/user site/.local/lib/python3.15/site-packages"
printf 'raise SystemExit("imported the wrong json")\n' \
  >"$d/user site/.local/lib/python3.15/site-packages/json.py"

ok() {
  echo "ok: $*"
}

cat >"$d/test.py" <<'EOF'
import importlib, os, platform, signal, subprocess, sys, tempfile, time

assert (os.name, sys.platform) == ("posix", "cosmo"), (os.name, sys.platform)
assert platform.system() in ("Linux", "Darwin", "Windows"), platform.system()
assert not sys.flags.ignore_environment and sys.flags.no_user_site, sys.flags
assert sys.path[0] == os.path.dirname(os.path.abspath(__file__)), sys.path
import json  # the standard library's, not the user site's
import envmod  # PYTHONPATH's
assert envmod.FROM == "PYTHONPATH"
import sysconfig
assert sysconfig.get_platform() == f"cosmo-{os.uname().machine}", sysconfig.get_platform()
print(f"ok: identity {os.name} {sys.platform} {platform.system()} {platform.machine()}, "
      f"PYTHONPATH, no PYTHONHOME or user site, {sysconfig.get_platform()}")

for name in ["argparse", "concurrent.futures", "csv", "dataclasses", "decimal", "hashlib", "pathlib",
             "shlex", "shutil", "statistics", "tomllib", "zipfile", "zlib", "colorama",
             "dateutil.parser", "elftools.elf.elffile", "jsonschema", "packaging.version",
             "pykwalify.core", "referencing", "rpds", "ruamel.yaml", "west.app.main", "west.manifest",
             "yaml"]:
    importlib.import_module(name)
import jsonschema, tomllib, yaml
schema = {"type": "object", "required": ["name"], "properties": {"name": {"type": "string"}}}
assert not list(jsonschema.Draft202012Validator(schema).iter_errors(yaml.safe_load("name: x")))
assert list(jsonschema.Draft202012Validator(schema).iter_errors({}))
assert tomllib.loads("a = 1") == {"a": 1}
print("ok: pinned packages")

with tempfile.TemporaryDirectory() as scratch:
    out = subprocess.run([sys.executable, "-c", "import os; print(os.getcwd())"], cwd=scratch,
                         capture_output=True, text=True, check=True).stdout.strip()
    assert os.path.samefile(out, scratch), (out, scratch)
    assert not os.path.samefile(os.getcwd(), scratch)
r = subprocess.run(["sh", "-c", "echo out; echo err >&2; exit 3"], stdout=subprocess.PIPE,
                   stderr=subprocess.STDOUT, text=True)
assert r.returncode == 3 and r.stdout.split() == ["out", "err"], r
r = subprocess.run([sys.executable, "-c", "print(1)"], start_new_session=True, capture_output=True, text=True)
assert r.returncode == 0 and r.stdout == "1\n", r
for args, kwargs in [(["no-such-command-anywhere"], {}), (["true"], {"cwd": "/nonexistent-dir"})]:
    try:
        subprocess.run(args, **kwargs)
        raise AssertionError(f"{args} {kwargs} ran")
    except FileNotFoundError:
        pass
# CI can start us with SIGINT ignored, which the child would inherit through exec
signal.signal(signal.SIGINT, signal.SIG_DFL)
for sig in (signal.SIGINT, signal.SIGKILL):
    p = subprocess.Popen(["sleep", "30"], start_new_session=True)
    time.sleep(0.5)
    os.killpg(p.pid, sig)
    assert p.wait(timeout=10) == -sig, p.returncode
print("ok: subprocess cwd, pipes, sessions, missing programs, killpg")

r = subprocess.run([sys.executable, "-c", "import sys; print(sys.path)"], capture_output=True, text=True,
                   env={**os.environ, "PYTHONHOME": "/nonexistent"})
assert r.returncode == 0, r
print("ok: a child ignores PYTHONHOME")
EOF

cd "$d"
PATH="$tc/posix/bin:$PATH" PYTHONPATH="$d/env path" PYTHONHOME=/nonexistent HOME="$d/user site" \
  "$py" "$d/test.py"

# getpath finds its prefix and exec_prefix landmarks, so it prints no warnings
w=$("$py" -c pass 2>&1)
[ -z "$w" ] || { echo "$w" >&2; exit 1; }
ok "starts without warnings"

# options of the pre-initialization work (-X dev), and so do its environment variables
f=$(PYTHONDEVMODE=1 PYTHONUTF8=0 "$py" -c 'import sys
print(int(sys.flags.dev_mode), sys.flags.utf8_mode)')
[ "$f" = "1 0" ]
[ "$("$py" -c 'import sys; print(int(sys.flags.dev_mode), sys.flags.utf8_mode)')" = "0 1" ]
[ "$("$py" -X dev -X utf8=0 -c 'import sys; print(int(sys.flags.dev_mode), sys.flags.utf8_mode)')" = "1 0" ]
ok "-X dev and -X utf8, PYTHONDEVMODE and PYTHONUTF8"

# sys.executable through an alias names a program that starts this interpreter
ln -s "$py" "$d/bin dir/python3"
v=$("$d/bin dir/python3" -c 'import subprocess, sys; print(subprocess.run([sys.executable, "-c",
  "import sys; print(sys.version)"], capture_output=True, text=True, check=True).stdout.strip())')
[ "$v" = "$("$py" -c 'import sys; print(sys.version)')" ]
ok "sys.executable through an alias: $("$d/bin dir/python3" -c 'import sys; print(sys.executable)')"

# west: a file in the current directory doesn't shadow it (-P)
printf 'raise SystemExit("imported ./west.py")\n' >"$d/west.py"
"$tc/bin/west" --version
ok "west --version"

# The launcher runs the python next to it, with -P -m west and the same argument boundaries.
# This python records its arguments and then runs the real one.
cp "$tc/bin/west" "$d/bin dir/west"
cat >"$d/bin dir/python" <<EOF
#!/bin/sh
for a; do printf '[%s]\n' "\$a"; done >"$d/args"
exec "$py" "\$@"
EOF
chmod +x "$d/bin dir/python"
"$d/bin dir/west" --version >/dev/null
status=0
"$d/bin dir/west" "no such command" "a  b" "" 2>/dev/null || status=$?
[ "$status" -ne 0 ]
[ "$(cat "$d/args")" = "$(printf '[-P]\n[-m]\n[west]\n[no such command]\n[a  b]\n[]')" ]
ok "launcher argument boundaries and exit status $status"
