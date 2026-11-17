# Use this cosmocc bundle in the current PowerShell session (Windows):
#
#   . \path\to\cosmocc\activate.ps1 [--path=replace]
#
# By default the bundle's directories come before the host's PATH; --path=replace keeps
# only the bundle's directories. cosmocc_deactivate restores the previous environment.
$cosmoccEncoding = [Console]::OutputEncoding
try {
    [Console]::OutputEncoding = [Text.Encoding]::UTF8  # the program prints UTF-8
    & (Join-Path $PSScriptRoot 'bin\cosmocc-env.exe') activate pwsh @args |
        Out-String | Invoke-Expression
} finally {
    [Console]::OutputEncoding = $cosmoccEncoding
    Remove-Variable cosmoccEncoding
}
