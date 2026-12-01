# Use this cosmocc bundle in the current fish shell:
#
#   source /path/to/cosmocc/activate.fish [--path=replace]
#
# By default the bundle's directories come before the host's PATH; --path=replace keeps
# only the bundle's directories. cosmocc_deactivate restores the previous environment.
# (the program's output in a variable first: a pipe into source would hide its status)
set -l root (builtin realpath (dirname (status filename)))
set -l env
if test -x $root/bin/ape
    set env ($root/bin/ape $root/bin/cosmocc-env.exe activate fish $argv)
else
    set env ($root/bin/cosmocc-env.exe activate fish $argv)
end
or return 1
printf '%s\n' $env | source
