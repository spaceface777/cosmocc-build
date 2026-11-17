# Use this cosmocc bundle in the current fish shell:
#
#   source /path/to/cosmocc/activate.fish [--path=replace]
#
# By default the bundle's directories come before the host's PATH; --path=replace keeps
# only the bundle's directories. cosmocc_deactivate restores the previous environment.
set -l root (builtin realpath (dirname (status filename)))
if test -x $root/bin/ape
    $root/bin/ape $root/bin/cosmocc-env.exe activate fish $argv | source
else
    $root/bin/cosmocc-env.exe activate fish $argv | source
end
