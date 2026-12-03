# Copyright (c) 2026 Artemis Kushner <hello@arxdeus.dev>
# xcross: https://github.com/arxdeus/xcross
# SPDX-License-Identifier: AGPL-3.0-only

#Requires -Version 5.1
<#
.SYNOPSIS
  Installs xcross on Windows from a prebuilt GitHub release.

.DESCRIPTION
  What this script does, in order:

    1. Picks the published release matching this machine (x64 or ARM64).
    2. Downloads the release zip into a temp directory.
    3. Extracts it and checks the archive contains what we expect.
    4. Replaces any previous installation with the new one.
    5. Runs `xcross --help` to prove the install works.
    6. Puts the bin directory on the user PATH.
    7. Lists any prerequisite toolchains that are missing.

  No Dart toolchain is required: the release ships an ahead-of-time compiled
  executable together with the native DLLs it loads at runtime.

.PARAMETER XCROSS_VERSION
  Environment variable. Release tag to install, e.g. 'v1.2.3'. Default: latest.

.PARAMETER XCROSS_INSTALL_DIR
  Environment variable. Installation root. Default: %LOCALAPPDATA%\xcross.

.EXAMPLE
  irm https://raw.githubusercontent.com/arxdeus/xcross/main/install.ps1 | iex

.EXAMPLE
  # Pin a version and install elsewhere:
  $env:XCROSS_VERSION = 'v1.2.3'
  $env:XCROSS_INSTALL_DIR = 'D:\tools\xcross'
  irm https://raw.githubusercontent.com/arxdeus/xcross/main/install.ps1 | iex
#>

# Turn non-terminating errors (a failed download, a failed copy) into
# terminating ones, so the script stops instead of continuing with bad state.
$ErrorActionPreference = 'Stop'

# Windows PowerShell 5.1 may still default to TLS 1.0, which github.com rejects.
# Force TLS 1.2 before the first web request.
[Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls12

# ---------------------------------------------------------------------------
# Configuration
# ---------------------------------------------------------------------------

# GitHub repository that publishes the releases.
$Repo = 'arxdeus/xcross'

# Windows assets published per release, keyed by native CPU architecture. The
# one to download is picked by the architecture check below.
$Assets = @{
  'AMD64' = 'xcross-windows-x64.zip'
  'ARM64' = 'xcross-windows-arm64.zip'
}

# Release to install: a tag such as 'v1.2.3', or 'latest'.
$Version = if ($env:XCROSS_VERSION) { $env:XCROSS_VERSION } else { 'latest' }

# Installation root. Defaults to a per-user location so the script never needs
# Administrator rights.
$InstallDir = if ($env:XCROSS_INSTALL_DIR) {
  $env:XCROSS_INSTALL_DIR
} else {
  Join-Path $env:LOCALAPPDATA 'xcross'
}

# Directories shipped inside the zip. They are wiped before extraction so an
# upgrade cannot leave stale files from an older release behind.
# studio: 050 — libexec\sim is the simulator (P7-S-1): replaced as a whole, so
# nothing of the user's lives there (its data is in %LOCALAPPDATA%\xcross\sim).
$PayloadDirs = @('bin', 'lib', 'libexec', 'THIRD_PARTY_LICENSES')

# studio: 050 — the simulator payload's own file list (path, size, SHA-256).
$SimManifest = 'libexec\sim\sim-manifest.json'

# ---------------------------------------------------------------------------
# Install layout
# ---------------------------------------------------------------------------
#
# The archive keeps the layout produced by `dart build cli`:
#
#   $InstallDir\
#     bin\xcross.exe            the AOT-compiled executable
#     lib\OpenAppleMacrosServer.exe
#                               Swift macro plugin server, with the Swift
#                               runtime DLLs it loads from lib\
#     libexec\sim\              the simulator (window, engine program, guest
#                               libraries) with sim-manifest.json; optional
#     THIRD_PARTY_LICENSES\     notices for bundled third-party code
#
# At runtime xcross.exe resolves its native libraries relative to itself, as
# `..\lib`. That is why the whole tree is copied verbatim instead of flattening
# the executable into $InstallDir.

# ---------------------------------------------------------------------------
# Output helpers
# ---------------------------------------------------------------------------

# Print a progress step.
function Info([string]$Message) { Write-Host "==> $Message" -ForegroundColor Cyan }

# Print an error and abort the installation.
function Fail([string]$Message) { Write-Error "error: $Message"; exit 1 }

# ---------------------------------------------------------------------------
# Step 1 — check that this machine can run a prebuilt release
# ---------------------------------------------------------------------------

# PROCESSOR_ARCHITECTURE reports the architecture of the current *process*, not
# of the machine. On ARM64 Windows an x64 (emulated) or x86 PowerShell sees
# AMD64 or x86 there, so it alone would install the emulated build. Collect
# every source that can reveal the native architecture instead:
#
#   PROCESSOR_ARCHITEW6432   set for emulated processes to the native machine
#   Machine-scope variable   read from the registry, which is not redirected
#   OSArchitecture           .NET's view of the OS, where the runtime has it
#   PROCESSOR_ARCHITECTURE   the process itself, as the last resort
#
# ARM64 wins whenever any source reports it; otherwise x64 must be reported.
$osArch = $null
try {
  $osArch = [System.Runtime.InteropServices.RuntimeInformation]::OSArchitecture.ToString()
} catch {
  # Older .NET Framework builds lack RuntimeInformation; the other sources
  # still decide.
}
$archSources = @(
  $env:PROCESSOR_ARCHITEW6432
  [Environment]::GetEnvironmentVariable('PROCESSOR_ARCHITECTURE', 'Machine')
  $osArch
  $env:PROCESSOR_ARCHITECTURE
) | Where-Object { $_ } | ForEach-Object {
  switch ($_.ToUpperInvariant()) {
    'X64' { 'AMD64' }
    default { $_ }
  }
}
$arch = if ($archSources -contains 'ARM64') {
  'ARM64'
} elseif ($archSources -contains 'AMD64') {
  'AMD64'
} else {
  $null
}
if (-not $arch) {
  $seen = ($archSources | Select-Object -Unique) -join ', '
  Fail "prebuilt Windows releases are x64 and ARM64 only (got: $seen); build from source"
}
$Asset = $Assets[$arch]
Info "Detected: Windows/$arch -> $Asset"

# ---------------------------------------------------------------------------
# Step 2 — resolve the download URL
# ---------------------------------------------------------------------------

# GitHub exposes the newest release under a stable '/latest/download/' path,
# while pinned versions live under '/download/<tag>/'.
$url = if ($Version -eq 'latest') {
  "https://github.com/$Repo/releases/latest/download/$Asset"
} else {
  "https://github.com/$Repo/releases/download/$Version/$Asset"
}

# ---------------------------------------------------------------------------
# Steps 3 and 4 — download, extract, install
# ---------------------------------------------------------------------------

# Stage everything in a uniquely named temp directory so concurrent or failed
# runs cannot collide; the `finally` block below always cleans it up.
$tmp = Join-Path ([IO.Path]::GetTempPath()) "xcross-install-$([Guid]::NewGuid())"
New-Item -ItemType Directory -Path $tmp | Out-Null
try {
  $zip = Join-Path $tmp $Asset
  Info "Downloading $Version $Asset..."

  # -UseBasicParsing keeps this working on machines where Internet Explorer's
  # engine (the default HTML parser in PowerShell 5.1) is unavailable.
  Invoke-WebRequest -UseBasicParsing -Uri $url -OutFile $zip

  # Guard against a proxy or mirror returning an empty body with a 200 status.
  if (-not (Test-Path $zip) -or (Get-Item $zip).Length -eq 0) {
    Fail "download failed or empty file: $url"
  }

  # Extract to a staging folder first and verify both halves of the bundle are
  # present, so a malformed release cannot overwrite a working installation.
  $staged = Join-Path $tmp 'staged'
  Expand-Archive -Path $zip -DestinationPath $staged
  if (-not (Test-Path (Join-Path $staged 'bin\xcross.exe'))) {
    Fail 'archive missing bin\xcross.exe'
  }
  if (-not (Test-Path (Join-Path $staged 'bin\xcrun.exe'))) {
    Fail 'archive missing bin\xcrun.exe'
  }

  # studio: 050 — the simulator is optional; when the archive has libexec\,
  # every file of libexec\sim must match sim-manifest.json and nothing else
  # may be there.
  $stagedLibexec = Join-Path $staged 'libexec'
  if (Test-Path $stagedLibexec) {
    foreach ($required in @('libexec\sim\sim-window2.exe', 'libexec\sim\engine\build\engrun.exe', $SimManifest)) {
      if (-not (Test-Path (Join-Path $staged $required))) { Fail "archive missing $required" }
    }
    $simRoot = Join-Path $staged 'libexec\sim'
    $manifest = Get-Content -Raw (Join-Path $staged $SimManifest) | ConvertFrom-Json
    if ($manifest.format -ne 1) { Fail "$SimManifest is not a format 1 manifest" }
    $listed = @{}
    foreach ($entry in $manifest.files) {
      $rel = [string]$entry.path
      if (-not $rel -or $rel -match '(^|/)\.\.?(/|$)|^/|:|\\') { Fail "$SimManifest names an unsafe path: $rel" }
      $listed[$rel.ToLowerInvariant()] = $true
      $file = Join-Path $simRoot ($rel -replace '/', '\')
      if (-not (Test-Path -LiteralPath $file -PathType Leaf)) { Fail "archive missing libexec\sim\$rel" }
      $item = Get-Item -LiteralPath $file
      if ($item.Length -ne [long]$entry.size) { Fail "libexec\sim\$rel has the wrong size" }
      if ((Get-FileHash -Algorithm SHA256 -LiteralPath $file).Hash.ToLowerInvariant() -ne ([string]$entry.sha256).ToLowerInvariant()) {
        Fail "libexec\sim\$rel does not match $SimManifest"
      }
    }
    foreach ($item in Get-ChildItem -LiteralPath $stagedLibexec -Recurse -File) {
      $rel = $item.FullName.Substring($simRoot.Length).TrimStart('\') -replace '\\', '/'
      if (-not $item.FullName.StartsWith($simRoot + '\') -or
          ($rel -ne 'sim-manifest.json' -and -not $listed.ContainsKey($rel.ToLowerInvariant()))) {
        Fail "archive has an unexpected simulator file: $($item.FullName.Substring($staged.Length + 1))"
      }
    }
  }

  Info "Installing to $InstallDir"
  New-Item -ItemType Directory -Force -Path $InstallDir | Out-Null

  # studio: 050 — the old simulator folder is renamed aside before anything
  # is removed. Windows allows that while the simulator runs (measured: its
  # programs are mapped with delete sharing; the running session keeps its
  # files) and refuses only while a file inside is held open; then nothing
  # has been removed yet and the old install still works. The parked folder
  # is deleted at the end, or left for the next install when still in use.
  foreach ($old in Get-ChildItem -LiteralPath $InstallDir -Directory -Filter '.libexec.old-*' -Force -ErrorAction SilentlyContinue) {
    Remove-Item -Recurse -Force -LiteralPath $old.FullName -ErrorAction SilentlyContinue
  }
  $oldLibexec = Join-Path $InstallDir 'libexec'
  $parkedLibexec = $null
  if (Test-Path $oldLibexec) {
    $parkedLibexec = Join-Path $InstallDir ".libexec.old-$([Guid]::NewGuid().ToString('N'))"
    try {
      Rename-Item -LiteralPath $oldLibexec -NewName (Split-Path -Leaf $parkedLibexec)
    } catch {
      Fail 'the simulator is in use; close its window (Stop in Studio), then run the installer again'
    }
  }

  # Remove the previous payload before copying: a plain overwrite would keep
  # files that no longer exist in the new release.
  foreach ($dir in $PayloadDirs) {
    $dst = Join-Path $InstallDir $dir
    if (Test-Path $dst) { Remove-Item -Recurse -Force $dst }
  }
  if ($parkedLibexec) {
    Remove-Item -Recurse -Force -LiteralPath $parkedLibexec -ErrorAction SilentlyContinue
  }

  # Copy the staged tree verbatim, preserving the bin\ + lib\ layout.
  Copy-Item -Recurse -Force (Join-Path $staged '*') $InstallDir
} finally {
  # Best effort: a leftover temp directory is not worth failing the install for.
  Remove-Item -Recurse -Force $tmp -ErrorAction SilentlyContinue
}

# ---------------------------------------------------------------------------
# Step 5 — verify the installed executable actually runs
# ---------------------------------------------------------------------------

# '--help' exercises startup, which includes loading the native DLLs. If the
# lib\ layout were wrong, this is where it would surface.
# '*> $null' discards every output stream, including stderr.
$exe = Join-Path $InstallDir 'bin\xcross.exe'
& $exe --help *> $null
if ($LASTEXITCODE -ne 0) { Fail 'installed xcross failed verification' }
Info "Installed and verified: $exe"

# ---------------------------------------------------------------------------
# Step 6 — put bin\ on the PATH
# ---------------------------------------------------------------------------

$binDir = Join-Path $InstallDir 'bin'

# The persistent user PATH lives in the registry and is what new terminals
# inherit. Appending only when the entry is missing keeps repeated installs
# from growing it without bound. `Where-Object { $_ }` drops the empty strings
# produced by trailing or doubled semicolons.
$userPath = [Environment]::GetEnvironmentVariable('Path', 'User')
$onPath = ($userPath -split ';' | Where-Object { $_ }) -contains $binDir
if (-not $onPath) {
  $newPath = if ($userPath) { "$userPath;$binDir" } else { $binDir }
  [Environment]::SetEnvironmentVariable('Path', $newPath, 'User')
  Info "Added $binDir to the user PATH (new terminals pick it up)"
}

# The registry change does not affect the already-running process, so patch the
# current session's PATH too — otherwise `xcross` would not resolve until the
# user opens a new terminal.
if (($env:Path -split ';' | Where-Object { $_ }) -notcontains $binDir) {
  $env:Path = "$env:Path;$binDir"
}

# ---------------------------------------------------------------------------
# Step 7 — report missing prerequisites
# ---------------------------------------------------------------------------
#
# xcross drives external toolchains; `xcross setup` installs them. These are
# hints only — a missing tool is not an installation failure, because you may
# only need the subset relevant to your workflow.

$missing = @()

# Compiles Swift sources when building iOS/macOS targets.
if (-not (Get-Command swift -ErrorAction SilentlyContinue)) {
  $missing += 'Swift toolchain:  xcross setup, or https://www.swift.org/install/windows/'
}

# clang compiles the C/ObjC side; ld64.lld is the Mach-O linker used to produce
# Apple-format binaries off-platform. Both come from LLVM, so they are reported
# as one item.
$clangCommand = Get-Command clang -ErrorAction SilentlyContinue
$clangMajor = $null
if ($clangCommand) {
  $clangVersion = & $clangCommand.Source --version 2>$null | Select-Object -First 1
  if ($clangVersion -match 'version\s+(\d+)') {
    $clangMajor = [int]$Matches[1]
  }
}
if (-not $clangMajor -or $clangMajor -lt 20 -or
    -not (Get-Command ld64.lld -ErrorAction SilentlyContinue)) {
  $missing += 'LLVM (Clang 20+): xcross setup, or https://github.com/llvm/llvm-project/releases'
}

# Needed for `xcross flutter ...`.
if (-not (Get-Command flutter -ErrorAction SilentlyContinue)) {
  $missing += 'Flutter:          https://flutter.dev/docs/get-started/install/windows'
}

# Hosts pymobiledevice3, which talks to physical iOS devices. Either the `py`
# launcher or a `python` on PATH is enough.
if (-not (Get-Command py -ErrorAction SilentlyContinue) -and
    -not (Get-Command python -ErrorAction SilentlyContinue)) {
  $missing += 'Python 3:         xcross setup, or https://www.python.org/downloads/windows/'
}

if ($missing.Count -gt 0) {
  Write-Host ''
  Write-Host 'Missing prerequisites (`xcross setup` runs the setup script for your package manager):' `
    -ForegroundColor Yellow
  $missing | ForEach-Object { Write-Host "  $_" }
}

# ---------------------------------------------------------------------------
# Done — tell the user what to run next
# ---------------------------------------------------------------------------

Write-Host ''
Write-Host 'Next steps:' -ForegroundColor Green
Write-Host '  xcross setup                              # host setup script (Swift, LLVM, Python, pymobiledevice3)'
Write-Host '  xcross sdk install C:\Downloads\Xcode.xip # once'
Write-Host '  xcross auth --apple-id you@example.com'
Write-Host '  xcross tunnel                             # Administrator PowerShell, per reconnect'
Write-Host '  xcross flutter run'
