# Install the cosmocc bundle for this user (Windows):
#
#   irm <release>/install.ps1 | iex
#
# It installs the native archive for this machine's CPU, cosmocc[-FLAVOR]-amd64.tar.xz or
# -arm64.tar.xz: the tools for this CPU, and the libraries for both compiler targets. (On Windows
# on ARM, arm64's, also from a PowerShell that runs as an x64 program.)
#
# irm | iex passes no arguments. Set these variables first to change the defaults:
#   $env:COSMOCC_DIR      where to install (default: %LOCALAPPDATA%\cosmocc)
#   $env:COSMOCC_VERSION  a release such as 2026.11.16-39 (default: the latest)
#   $env:COSMOCC_FLAVOR   full (the default: GCC, which cosmocc runs, and clang, with -mclang),
#                         gcc or clang
#   $env:COSMOCC_FAT      1: the fat archive, cosmocc[-FLAVOR].tar.xz, with the tools for both CPUs
#   $env:COSMOCC_ARCHIVE  install this archive instead of downloading one
#   $env:COSMOCC_BSDTAR   use this bsdtar.exe instead of downloading the release's
#   $env:COSMOCC_FORCE    1: replace files at alias locations that the installer did not make
#   $env:COSMOCC_URL, $env:COSMOCC_API, $env:COSMOCC_TOKEN (optional, as for install.sh;
#   by default it downloads anonymously from the public project)
#
# Running it again repairs an installation. Another version replaces it: the new release is
# unpacked and set up next to it, then takes its place. Before that, the new toolchain compiles
# a program (share\cosmocc\recompress.c, with zlib) on this machine, which tests it, and that
# program compresses the files embedded in the release's programs, which the archive keeps
# uncompressed so that xz compresses them better. If either step fails, nothing changes.
$ErrorActionPreference = 'Stop'
$ProgressPreference = 'SilentlyContinue'

function Fail($message) { throw "install.ps1: $message" }

if ($env:OS -ne 'Windows_NT') { Fail 'on Linux and macOS, run install.sh' }
[Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls12

$api = if ($env:COSMOCC_API) { $env:COSMOCC_API } else { 'https://api.github.com/repos/spaceface777/cosmocc-build' }
$url = if ($env:COSMOCC_URL) { $env:COSMOCC_URL } else { 'https://github.com/spaceface777/cosmocc-build/releases/download' }
$dir = if ($env:COSMOCC_DIR) { $env:COSMOCC_DIR } else { Join-Path $env:LOCALAPPDATA 'cosmocc' }
$dir = [IO.Path]::GetFullPath($dir).TrimEnd('\')
$headers = @{}
if ($env:COSMOCC_TOKEN) { $headers['Authorization'] = "Bearer $env:COSMOCC_TOKEN" }
$force = $env:COSMOCC_FORCE -eq '1'
$flavor = if ($env:COSMOCC_FLAVOR) { $env:COSMOCC_FLAVOR } else { 'full' }
$name = switch ($flavor) {
    'full' { 'cosmocc' }
    'gcc' { 'cosmocc-gcc' }
    'clang' { 'cosmocc-clang' }
    default { Fail "COSMOCC_FLAVOR: full, gcc or clang, not $flavor" }
}
# the machine's CPU: the system's own PROCESSOR_ARCHITECTURE, which an emulated x64 process's
# environment says is AMD64 on ARM64 too
$cpu = (Get-ItemProperty 'HKLM:\SYSTEM\CurrentControlSet\Control\Session Manager\Environment').PROCESSOR_ARCHITECTURE
$native = switch ($cpu) {
    'AMD64' { 'amd64' }
    'ARM64' { 'arm64' }
    default { Fail "unsupported CPU: $cpu" }
}
if ($env:COSMOCC_FAT -eq '1') { $name = "$name.tar.xz" }
elseif (-not $env:COSMOCC_FAT -or $env:COSMOCC_FAT -eq '0') { $name = "$name-$native.tar.xz" }
else { Fail "COSMOCC_FAT: 1 or 0, not $env:COSMOCC_FAT" }

function Fetch($from, $to) {
    Invoke-WebRequest -UseBasicParsing -Headers $headers -Uri $from -OutFile $to
}

# Step: start the next step's line; its end (ok, or a result) follows
$steps = 4  # 5 with the download
$step = 0
function Step($what) {
    $script:step++
    Write-Host -NoNewline "[$script:step/$steps] $what"
}
# Native: run a program with its output in a log; its exit code. (Windows PowerShell stops at a
# native program's stderr when it's redirected and errors stop the script.)
function Native($log, $program, [string[]]$arguments) {
    $saved = $ErrorActionPreference
    $ErrorActionPreference = 'Continue'
    try { & $program @arguments *> $log } finally { $ErrorActionPreference = $saved }
    return $LASTEXITCODE
}
# StepFailed: end the step's line, show what the step printed, and stop
function StepFailed($log, $message) {
    Write-Host ' failed'
    Get-Content $log | ForEach-Object { Write-Host "    $_" }
    Fail "$message; nothing was changed"
}

if ((Test-Path $dir) -and -not (Test-Path (Join-Path $dir 'share\cosmocc\installed')) -and
    (Get-ChildItem -Force $dir | Select-Object -First 1)) {
    Fail "$dir exists and is not a cosmocc installation"
}
$parent = Split-Path -Parent $dir
New-Item -ItemType Directory -Force $parent | Out-Null
$new = "$dir.new.$PID"
$old = "$dir.old.$PID"
New-Item -ItemType Directory $new | Out-Null
try {
    $version = $env:COSMOCC_VERSION
    $archive = $env:COSMOCC_ARCHIVE
    if (-not $archive) {
        if (-not $version) {
            $version = (Invoke-RestMethod -Headers $headers -Uri "$api/releases/latest").tag_name
        }
        $archive = Join-Path $new $name
        $steps = 5
        Write-Host "Installing cosmocc $version ($name) in $dir"
        Step 'Downloading...'
        Fetch "$url/$version/$name" $archive
        Write-Host ' done'
    } else {
        Write-Host "Installing $(Split-Path -Leaf $archive) in $dir"
    }

    # The release's bsdtar unpacks the archive, with its xz ARM64 filter, on every Windows.
    $bsdtar = $env:COSMOCC_BSDTAR
    if (-not $bsdtar) {
        if (-not $version) { Fail 'set COSMOCC_BSDTAR or COSMOCC_VERSION to unpack a local archive' }
        $bsdtar = Join-Path $new 'bsdtar.exe'
        Fetch "$url/$version/bsdtar" $bsdtar
    }
    Step 'Unpacking...'
    $log = Join-Path $new 'tar.log'
    if ((Native $log $bsdtar @('-C', $new, '-xf', $archive)) -ne 0) { StepFailed $log "cannot unpack $archive" }
    Write-Host ' done'

    $root = Join-Path $new 'cosmocc'
    $program = Join-Path $root 'bin\cosmocc-env.exe'
    if (-not (Test-Path $program)) { Fail 'this release has no installer program (too old?)' }
    $options = @('install')
    if ($force) { $options += '--force' }
    Step 'Setting up commands...'
    $log = Join-Path $new 'setup.log'
    if ((Native $log $program $options) -ne 0) { StepFailed $log 'cannot set up the release' }
    $said = @(Get-Content $log)
    $aliases = $said | Where-Object { $_ -match '^cosmocc-env: (\d+) aliases in ' } |
        ForEach-Object { $Matches[1] }
    if ($aliases) { Write-Host " $aliases commands" } else { Write-Host ' done' }
    # the rest of what it said (warnings), indented under the step
    $said | Where-Object { $_ -notmatch '^cosmocc-env: \d+ aliases in ' } |
        ForEach-Object { Write-Host "    $_" }

    # The toolchain on this machine: cc compiles recompress.c with the release's zlib, as an
    # APE, which then runs and compresses the programs' embedded files and the libraries' debug
    # information. (A release without it: skip.)
    $source = Join-Path $root 'share\cosmocc\recompress.c'
    if (Test-Path $source) {
        Step 'Testing the toolchain: compiling a program with cc...'
        $log = Join-Path $new 'cc.log'
        $recompress = Join-Path $new 'recompress.exe'
        if ((Native $log $program @('run', '--', 'cc', '-O2', '-o', $recompress, $source, '-lz')) -ne 0) {
            StepFailed $log 'the new toolchain cannot compile a program on this machine'
        }
        Write-Host ' ok'
        Step 'Testing that program, and optimizing: compressing embedded files and debug info...'
        $log = Join-Path $new 'recompress.log'
        if ((Native $log $recompress @($root)) -ne 0) {
            StepFailed $log 'the program that the new toolchain compiled failed'
        }
        Write-Host " $((Get-Content $log) -join ' ')"
    } else {
        Step 'Testing the toolchain:'
        Write-Host ' skipped (this release has no test program)'
        Step 'Optimizing:'
        Write-Host ' skipped'
    }

    if (Test-Path $dir) { Move-Item $dir $old }
    try {
        Move-Item $root $dir
    } catch {
        if (Test-Path $old) { Move-Item $old $dir }
        Fail "cannot move the new release to $dir (is a program from it still running?)"
    }
    if (Test-Path $old) { Remove-Item -Recurse -Force $old }
} finally {
    # Windows can hold a program that just exited (recompress.exe under x64 emulation) a moment
    # longer: retry, and at worst leave the staging directory behind
    for ($i = 0; (Test-Path $new) -and $i -lt 20; $i++) {
        try { Remove-Item -Recurse -Force $new } catch { Start-Sleep -Milliseconds 500 }
    }
    if (Test-Path $new) { Write-Warning "cannot remove $new; remove it later" }
}

Write-Host "Done: cosmocc is installed in $dir. To use it:"
Write-Host "  cmd:        `"$dir\activate.bat`""
Write-Host "  PowerShell: . `"$dir\activate.ps1`""
