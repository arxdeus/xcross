# Copyright (c) 2026 Artemis Kushner <hello@arxdeus.dev>
# xcross: https://github.com/arxdeus/xcross
# SPDX-License-Identifier: AGPL-3.0-only

<#
.SYNOPSIS
  Windows half of the xcross CI driver (ci/xcross-ci.sh install-toolchain).

.DESCRIPTION
  Makes sure MSVC for the host architecture is present, then installs the
  pinned Swift toolchain and LLVM through `xcross setup --yes --manager
  direct` (setup/direct.ps1: Authenticode and SHA-256 checked installers).
  The installers register their directories in the persisted PATH, which the
  running job predates, so they are re-exported to $GITHUB_PATH, together with
  SDKROOT, which SwiftPM needs to compile Package.swift for the host.

  Inputs (environment):
    XCROSS_SWIFT_VERSION  Swift release, e.g. 6.4.0
    XCROSS_SWIFT_SHA256   optional installer digest (pinned for 6.4.0)
    XCROSS_LLVM_VERSION   optional LLVM release, e.g. 22.1.8
    XCROSS_LLVM_SHA256    optional installer digest
    XCROSS_CI_HOME        scratch directory
#>
param([Parameter(Mandatory = $true)][string]$Command)

$ErrorActionPreference = 'Stop'

# Digests of the Swift installers this driver pins by default.
$PinnedSwift = @{
  '6.4.0' = @{
    X64 = '76169A85BCBA82854A0CD8F9655FFB74B3758D60C35A245457510095F2823C03'
    ARM64 = 'F48E393634995CB589F547E40D64673BC641CA76B099697BA8227A8904BE4A49'
  }
}

function Get-RunnerArch {
  if ($env:RUNNER_ARCH) { return $env:RUNNER_ARCH }
  $arch = if ($env:PROCESSOR_ARCHITEW6432) { $env:PROCESSOR_ARCHITEW6432 } else { $env:PROCESSOR_ARCHITECTURE }
  switch ($arch) {
    'AMD64' { 'X64' }
    'ARM64' { 'ARM64' }
    default { throw "Unsupported Windows architecture: $arch" }
  }
}

function Add-CiPath([string]$Directory) {
  $env:Path = "$Directory;$env:Path"
  if ($env:GITHUB_PATH) { $Directory | Out-File $env:GITHUB_PATH -Encoding utf8 -Append }
  Write-Host "  PATH += $Directory"
}

function Set-CiEnv([string]$Name, [string]$Value) {
  Set-Item "Env:$Name" $Value
  if ($env:GITHUB_ENV) { "$Name=$Value" | Out-File $env:GITHUB_ENV -Encoding utf8 -Append }
  Write-Host "  $Name=$Value"
}

# Native Windows builds link with MSVC, resolved through vswhere. Add the
# component for this architecture when the image lacks it.
function Install-Msvc([string]$Arch) {
  $component = switch ($Arch) {
    'X64' { 'Microsoft.VisualStudio.Component.VC.Tools.x86.x64' }
    'ARM64' { 'Microsoft.VisualStudio.Component.VC.Tools.ARM64' }
  }
  $installerDir = "${env:ProgramFiles(x86)}\Microsoft Visual Studio\Installer"
  $vswhere = Join-Path $installerDir 'vswhere.exe'
  if (-not (Test-Path $vswhere)) {
    Write-Host 'No Visual Studio installer found; setup/direct.ps1 installs the Build Tools.'
    return
  }
  $installation = & $vswhere -latest -products '*' -requires $component -property installationPath
  if ($installation) {
    Write-Host "MSVC: $installation"
    return
  }
  $visualStudio = & $vswhere -latest -products '*' -property installationPath
  if (-not $visualStudio) { return }
  Write-Host "Adding $component to $visualStudio"
  $process = Start-Process (Join-Path $installerDir 'vs_installer.exe') `
    -ArgumentList 'modify', '--installPath', "`"$visualStudio`"", '--add', $component,
    '--quiet', '--norestart', '--nocache' -PassThru -Wait
  if ($process.ExitCode -notin 0, 3010) {
    throw "Visual Studio installer failed: $($process.ExitCode)"
  }
}

function Get-LlvmDirs([string]$Config) {
  if (-not (Test-Path $Config)) { return @() }
  $lines = Get-Content $Config
  $dirs = @()
  $inToolchains = $false
  $inList = $false
  foreach ($line in $lines) {
    if ($line -match '^toolchains:\s*$') { $inToolchains = $true; continue }
    if ($inToolchains -and $line -match '^\S') { $inToolchains = $false; $inList = $false }
    if (-not $inToolchains) { continue }
    if ($line -match '^\s+llvm:\s*(.*)$') {
      $rest = $Matches[1].Trim()
      if ($rest.StartsWith('[')) {
        $dirs += $rest.Trim('[', ']').Split(',') | ForEach-Object { $_.Trim().Trim("'", '"') } | Where-Object { $_ }
      } elseif ($rest) {
        $dirs += $rest.Trim("'", '"')
      } else {
        $inList = $true
      }
      continue
    }
    if ($inList -and $line -match '^\s+-\s+(.*)$') { $dirs += $Matches[1].Trim().Trim("'", '"'); continue }
    if ($inList -and $line -match '^\s+\w+:') { $inList = $false }
  }
  return $dirs
}

function Install-Toolchain {
  $arch = Get-RunnerArch
  $version = if ($env:XCROSS_SWIFT_VERSION) { $env:XCROSS_SWIFT_VERSION } else { '6.4.0' }
  $ciHome = if ($env:XCROSS_CI_HOME) { $env:XCROSS_CI_HOME } else { Join-Path $env:TEMP 'xcross-ci' }
  New-Item -ItemType Directory -Force $ciHome | Out-Null

  Install-Msvc $arch

  if (-not $env:XCROSS_SWIFT_SHA256 -and $PinnedSwift.ContainsKey($version)) {
    $env:XCROSS_SWIFT_SHA256 = $PinnedSwift[$version][$arch]
  }
  $env:XCROSS_SWIFT_VERSION = $version
  if (-not $env:XCROSS_LLVM_DIR) { $env:XCROSS_LLVM_DIR = Join-Path $ciHome 'llvm' }

  # A config file switches xcross into declarative mode, so the directories
  # setup records go to a scratch file. xcross only records into an existing
  # config, so initialize it before running setup.
  $setupConfig = Join-Path $ciHome 'setup-config.yaml'
  New-Item -ItemType Directory -Force -Path $ciHome | Out-Null
  $setupConfigText = if ($env:XCROSS_CI_WINDOWS_SETUP_MANIFEST) {
    $manifest = (Resolve-Path -LiteralPath $env:XCROSS_CI_WINDOWS_SETUP_MANIFEST).Path.Replace("'", "''")
    "setup_managers: '$manifest'"
  } else {
    '{}'
  }
  [IO.File]::WriteAllText($setupConfig, $setupConfigText)
  $env:XCROSS_CONFIG = $setupConfig
  # xcross runs the setup script with Windows PowerShell 5.1. Inheriting
  # pwsh's PSModulePath hides 5.1's built-in modules (Get-FileHash is not
  # found), so let the child rebuild its default module path.
  $savedModulePath = $env:PSModulePath
  Remove-Item Env:PSModulePath -ErrorAction SilentlyContinue
  try {
    & xcross setup --yes --manager direct
    if ($LASTEXITCODE -ne 0) { throw "xcross setup failed: $LASTEXITCODE" }
  } finally {
    $env:PSModulePath = $savedModulePath
    Remove-Item Env:XCROSS_CONFIG -ErrorAction SilentlyContinue
  }

  Write-Host 'Exporting toolchain directories'
  $llvmDirs = @(Get-LlvmDirs $setupConfig)
  $llvmDirs += Join-Path $env:XCROSS_LLVM_DIR 'bin'
  $llvmDirs += "$env:ProgramFiles\LLVM\bin"
  $llvmBin = $llvmDirs | Where-Object { $_ -and (Test-Path (Join-Path $_ 'ld64.lld.exe')) } | Select-Object -First 1
  if (-not $llvmBin) { throw 'No LLVM with ld64.lld.exe was installed' }

  # swift.exe cannot even start without the Runtimes DLLs (a bare exit code
  # 0xC0000135), so re-export every directory the installer registered.
  $swiftRoot = "$env:LOCALAPPDATA\Programs\Swift"
  $swiftDirs = @(
    [Environment]::GetEnvironmentVariable('Path', 'Machine')
    [Environment]::GetEnvironmentVariable('Path', 'User')
  ) -join ';' -split ';' |
    Where-Object { $_ } |
    ForEach-Object { $_.TrimEnd('\') } |
    Where-Object { $_ -like "$swiftRoot*" } |
    Select-Object -Unique
  $swift = Get-ChildItem "$swiftRoot\Toolchains" -Filter swift.exe -File -Recurse -ErrorAction SilentlyContinue |
    Select-Object -First 1
  $runtime = Get-ChildItem "$swiftRoot\Runtimes" -Filter swiftCore.dll -File -Recurse -ErrorAction SilentlyContinue |
    Select-Object -First 1
  if (-not $swift) { throw 'The Swift installer did not install swift.exe' }
  if (-not $runtime) { throw 'The Swift installer did not install swiftCore.dll' }
  $swiftDirs = @(@((Split-Path $runtime.FullName), (Split-Path $swift.FullName)) + $swiftDirs | Select-Object -Unique)
  # Same precedence as the repository's own Windows CI: each GITHUB_PATH line
  # is prepended, so the Swift directories (runtime first) win over LLVM.
  Add-CiPath $llvmBin
  [array]::Reverse($swiftDirs)
  foreach ($dir in $swiftDirs) { Add-CiPath $dir }

  $sdkRoot = @(
    [Environment]::GetEnvironmentVariable('SDKROOT', 'User')
    [Environment]::GetEnvironmentVariable('SDKROOT', 'Machine')
  ) | Where-Object { $_ } | Select-Object -First 1
  if (-not $sdkRoot) {
    $sdkRoot = Get-ChildItem "$swiftRoot\Platforms" -Filter Windows.sdk -Directory -Recurse -ErrorAction SilentlyContinue |
      Select-Object -First 1 -ExpandProperty FullName
  }
  if (-not $sdkRoot -or -not (Test-Path $sdkRoot)) { throw 'Swift did not install a Windows SDK (SDKROOT)' }
  Set-CiEnv SDKROOT $sdkRoot

  foreach ($tool in 'swift', 'clang', 'clang++', 'llvm-ar', 'ld64.lld') {
    if (-not (Get-Command $tool -ErrorAction SilentlyContinue)) { throw "Missing $tool after the toolchain install" }
  }
  $swiftVersion = (& swift --version 2>&1 | Out-String)
  if ($LASTEXITCODE -ne 0) { throw "swift --version failed with $LASTEXITCODE" }
  Write-Host $swiftVersion
  if (-not $swiftVersion.Contains("(swift-$($version -replace '\.0$')-RELEASE)")) {
    throw "swift on PATH is not the requested $version release"
  }
  $hostTriple = if ($arch -eq 'ARM64') { 'aarch64-unknown-windows-msvc' } else { 'x86_64-unknown-windows-msvc' }
  if ($swiftVersion -notmatch "Target:\s+$([regex]::Escape($hostTriple))") {
    throw "Swift is not the native $hostTriple toolchain"
  }
  # Neither command above loads the standard library; prove SDKROOT works.
  $probe = Join-Path $ciHome 'swift-probe.swift'
  Set-Content $probe 'print("ok")' -Encoding utf8
  & swiftc -typecheck $probe
  if ($LASTEXITCODE -ne 0) { throw "Host Swift stdlib unusable (SDKROOT=$env:SDKROOT)" }
}

switch ($Command) {
  'install-toolchain' { Install-Toolchain }
  default { throw "Unknown command: $Command" }
}
