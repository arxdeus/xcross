# Copyright (c) 2026 Artemis Kushner <hello@arxdeus.dev>
# xcross: https://github.com/arxdeus/xcross
# SPDX-License-Identifier: AGPL-3.0-only

#Requires -Version 5.1
<#
.SYNOPSIS
  Installs the xcross host requirements on Windows without a package manager.

.DESCRIPTION
  Used by `xcross setup` when neither winget, Scoop nor Chocolatey is
  installed (or with `xcross setup --manager direct`). Downloads each vendor
  installer itself:

    1. Visual Studio 2022 Build Tools (MSVC + Windows SDK, which Swift links
       against) from https://aka.ms/vs/17/release/vs_BuildTools.exe, run only
       with a valid Microsoft Authenticode signature.
    2. Swift 6.4+ from download.swift.org (latest release, or
       XCROSS_SWIFT_VERSION), run only with a valid Apple signature and, when
       XCROSS_SWIFT_SHA256 is set, a matching SHA-256.
    3. LLVM 20+ from llvm/llvm-project (latest with a native installer, or
       XCROSS_LLVM_VERSION), checked against GitHub's recorded asset digest
       or XCROSS_LLVM_SHA256. XCROSS_LLVM_DIR picks the install root.
    4. Python 3.13 from python.org (latest 3.13.x, or XCROSS_PYTHON_VERSION),
       checked against python.org's published SHA-256 and the Python Software
       Foundation signature.
    5. pymobiledevice3 into the user site-packages.

  XCROSS_SETUP_ONLY=vs,swift,llvm,python installs just that subset and
  skips pymobiledevice3 and the final check (CI uses it for pinned
  toolchains).

  Every installer is announced with its URL and needs a "y" before it runs.
  -Yes (or XCROSS_SETUP_ASSUME_YES=1, which `xcross setup --yes` sets)
  accepts those prompts up front. Installers that need elevation raise their
  own UAC prompt.

  Flutter stays manual: https://docs.flutter.dev/get-started/install/windows

.PARAMETER Yes
  Install everything without asking.

.EXAMPLE
  powershell -NoProfile -ExecutionPolicy Bypass -File direct.ps1
#>
[CmdletBinding()]
param(
  [Alias('y')]
  [switch]$Yes
)

$ErrorActionPreference = 'Stop'
# Windows PowerShell 5.1 may still default to TLS 1.0.
[Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls12
$AssumeYes = $Yes.IsPresent -or ($env:XCROSS_SETUP_ASSUME_YES -eq '1')

$MinClang = 20
$MinLld = 19
$MinSwift = [version]'6.4'

function Write-Info([string]$Message) { Write-Host "==> $Message" }
function Write-Warn([string]$Message) { Write-Warning $Message }

$CanPrompt = [Environment]::UserInteractive -and -not [Console]::IsInputRedirected

# Ask before installing third-party software. Returns $true to proceed.
function Confirm-Install([string]$Name, [string]$Url, [string]$What) {
  Write-Host ''
  Write-Host "xcross setup wants to install $Name"
  Write-Host "  from: $Url"
  Write-Host "  what: $What"
  if ($AssumeYes) {
    Write-Host 'Proceeding (-Yes).'
    return $true
  }
  if (-not $CanPrompt) {
    Write-Warn "No terminal to confirm $Name; skipping it (re-run with -Yes to accept)."
    return $false
  }
  $answer = Read-Host "Install $Name? [y/N]"
  if ($answer -match '^(y|yes)$') { return $true }
  Write-Host "Skipped $Name."
  return $false
}

# Re-read PATH and SDKROOT from the registry so newly installed tools resolve
# in this session without a new terminal.
function Update-SessionEnvironment {
  $machine = [Environment]::GetEnvironmentVariable('Path', 'Machine')
  $user = [Environment]::GetEnvironmentVariable('Path', 'User')
  $session = @($env:Path -split ';' | Where-Object { $_ })
  $registered = @(@($machine, $user) -join ';' -split ';' | Where-Object { $_ -and $session -notcontains $_ })
  $env:Path = (@($session) + $registered | Select-Object -Unique) -join ';'
  foreach ($scope in 'User', 'Machine') {
    $sdk = [Environment]::GetEnvironmentVariable('SDKROOT', $scope)
    if ($sdk) { $env:SDKROOT = $sdk; break }
  }
}

function Add-UserPath([string]$Directory) {
  $user = [Environment]::GetEnvironmentVariable('Path', 'User')
  $entries = @($user -split ';' | Where-Object { $_ })
  if ($entries -notcontains $Directory) {
    [Environment]::SetEnvironmentVariable('Path', (($entries + $Directory) -join ';'), 'User')
    Write-Info "Added $Directory to the user PATH"
  }
  if ((@($env:Path -split ';') -notcontains $Directory)) {
    $env:Path = "$Directory;$env:Path"
  }
}

# Run a native command, returning its combined output and exit code. Windows
# PowerShell 5.1 turns redirected native stderr into terminating errors under
# ErrorActionPreference=Stop, so probes relax it locally.
function Invoke-Probe([string]$Path, [string[]]$Arguments) {
  $ErrorActionPreference = 'Continue'
  $output = (& $Path @Arguments 2>&1 | Out-String)
  return @{ Output = $output; Code = $LASTEXITCODE }
}

# Run a native command with its output on the console; returns the exit code.
# Output goes to the host, not the pipeline, or callers would receive the
# command's stdout as part of the return value.
function Invoke-Native([string]$Path, [string[]]$Arguments) {
  Write-Info "$Path $($Arguments -join ' ')"
  $ErrorActionPreference = 'Continue'
  & $Path @Arguments | Out-Host
  return $LASTEXITCODE
}

function Get-ToolMajor([string]$Command, [string]$Pattern) {
  $tool = Get-Command $Command -ErrorAction SilentlyContinue
  if (-not $tool) { return $null }
  $text = (Invoke-Probe $tool.Source @('--version')).Output
  if ($text -match $Pattern) { return [int]$Matches[1] }
  return $null
}

function Get-SwiftVersion {
  $swift = Get-Command swift -ErrorAction SilentlyContinue
  if (-not $swift) { return $null }
  $text = (Invoke-Probe $swift.Source @('--version')).Output
  if ($text -match 'Swift version (\d+\.\d+)') { return [version]$Matches[1] }
  return $null
}

# The LLVM installer does not touch PATH; xcross finds these directories on
# its own, but PATH makes clang usable everywhere.
function Find-LlvmBin {
  foreach ($root in @($env:ProgramW6432, $env:ProgramFiles, ${env:ProgramFiles(x86)})) {
    if (-not $root) { continue }
    $bin = Join-Path $root 'LLVM\bin'
    if (Test-Path (Join-Path $bin 'clang.exe')) { return $bin }
  }
  return $null
}

# Keep this probe in sync across the standalone Windows setup scripts and
# with DarwinToolchainResolver. No clang or Darwin SDK is needed to run it.
function Find-IosLinker([string]$RequiredBin) {
  $candidates = if ($RequiredBin) {
    Join-Path $RequiredBin 'ld64.lld.exe'
  } else {
    foreach ($root in @($env:ProgramW6432, $env:ProgramFiles, ${env:ProgramFiles(x86)})) {
      if ($root) { Join-Path $root 'LLVM\bin\ld64.lld.exe' }
    }
    if ($env:LOCALAPPDATA) {
      Join-Path $env:LOCALAPPDATA 'Programs\LLVM\bin\ld64.lld.exe'
    }
    Get-Command ld64.lld -CommandType Application -All -ErrorAction SilentlyContinue |
      ForEach-Object { $_.Source }
  }
  $candidates = @($candidates | Select-Object -Unique | Where-Object {
    Test-Path -LiteralPath $_ -PathType Leaf
  })
  if (-not $candidates.Count) { return }

  # Empty arm64 Mach-O object with LC_BUILD_VERSION for iOS 13.
  $words = @(0xfeedfacfL, 0x0100000c, 0, 1, 1, 24, 0, 0,
    0x32, 24, 2, 0x000d0000, 0x000d0000, 0)
  $bytes = [byte[]]@($words | ForEach-Object { [BitConverter]::GetBytes([uint32]$_) })
  $dir = Join-Path ([IO.Path]::GetTempPath()) ("xcross-ld64-probe-" + [guid]::NewGuid())
  try {
    New-Item -ItemType Directory -Path $dir | Out-Null
    $object = Join-Path $dir 'probe.o'
    [IO.File]::WriteAllBytes($object, $bytes)
    foreach ($lld in $candidates) {
      Remove-Item -LiteralPath "$object.dylib" -Force -ErrorAction SilentlyContinue
      $probe = Invoke-Probe $lld @(
        '-arch', 'arm64', '-platform_version', 'ios', '13.0', '13.0',
        '-dylib', '-o', "$object.dylib", $object
      )
      if ($probe.Code -ne 0 -or -not (Test-Path -LiteralPath "$object.dylib" -PathType Leaf)) { continue }
      $version = Invoke-Probe $lld @('--version')
      if ($version.Output -match '\bLLD (\d+)\.' -and [int]$Matches[1] -lt $MinLld) { continue }
      return $lld
    }
  } finally {
    Remove-Item -LiteralPath $dir -Recurse -Force -ErrorAction SilentlyContinue
  }
}

# The Microsoft Store "python.exe" alias is a stub that only opens the Store.
function Find-Python {
  foreach ($candidate in @(
      @{ Command = 'py'; Args = @('-3') },
      @{ Command = 'python'; Args = @() },
      @{ Command = 'python3'; Args = @() })) {
    $cmd = Get-Command $candidate.Command -ErrorAction SilentlyContinue
    if (-not $cmd -or $cmd.Source -like '*\WindowsApps\*') { continue }
    $probeArgs = $candidate.Args + @('-c', 'import sys; assert sys.version_info >= (3, 9)')
    if ((Invoke-Probe $cmd.Source $probeArgs).Code -eq 0) { return @{ Path = $cmd.Source; Args = $candidate.Args } }
  }
  return $null
}

# Native architecture, even from an emulated x64 PowerShell on ARM64.
$arch = $env:PROCESSOR_ARCHITEW6432
if (-not $arch) { $arch = $env:PROCESSOR_ARCHITECTURE }
$isArm64 = $arch -eq 'ARM64'

# MSVC + Windows SDK components Swift for Windows links against.
$vcComponent = if ($isArm64) {
  'Microsoft.VisualStudio.Component.VC.Tools.ARM64'
} else {
  'Microsoft.VisualStudio.Component.VC.Tools.x86.x64'
}
$vsComponents = @(
  'Microsoft.VisualStudio.Component.Windows11SDK.22621',
  'Microsoft.VisualStudio.Component.VC.Tools.x86.x64'
)
if ($isArm64) { $vsComponents += 'Microsoft.VisualStudio.Component.VC.Tools.ARM64' }
$vsAdd = @($vsComponents | ForEach-Object { '--add'; $_ })

function Test-Msvc {
  $programFilesX86 = if (${env:ProgramFiles(x86)}) { ${env:ProgramFiles(x86)} } else { $env:ProgramFiles }
  if (-not $programFilesX86) { return $false }
  $vswhere = Join-Path $programFilesX86 'Microsoft Visual Studio\Installer\vswhere.exe'
  if (-not (Test-Path $vswhere)) { return $false }
  $found = Invoke-Probe $vswhere @('-latest', '-products', '*', '-requires', $vcComponent, '-property', 'installationPath')
  return $found.Code -eq 0 -and [bool]$found.Output.Trim()
}

function Test-Elevated {
  try {
    $identity = [Security.Principal.WindowsIdentity]::GetCurrent()
  } catch {
    return $false # Not Windows.
  }
  return ([Security.Principal.WindowsPrincipal]$identity).IsInRole(
    [Security.Principal.WindowsBuiltInRole]::Administrator)
}

# Download a vendor installer, check it against $Sha256 and/or a valid
# Authenticode signature from $Signer (at least one is required), then run it.
function Install-SignedInstaller {
  param(
    [string]$Name, [string]$Url, [string]$What,
    [string[]]$Arguments, [string]$Signer, [string]$Sha256,
    [int[]]$OkCodes = @(0, 3010)
  )
  if (-not $Signer -and -not $Sha256) { throw "No way to verify the $Name installer." }
  if ($Signer -and -not (Get-Command Get-AuthenticodeSignature -ErrorAction SilentlyContinue)) {
    Write-Warn "Cannot verify the $Name installer signature here; install it manually from $Url."
    return $false
  }
  if (-not (Confirm-Install "$Name (official installer)" $Url $What)) { return $false }
  $file = Join-Path ([IO.Path]::GetTempPath()) ("xcross-" + [IO.Path]::GetFileName(([uri]$Url).AbsolutePath))
  try {
    Write-Info "Downloading $Url"
    $ProgressPreference = 'SilentlyContinue'
    Invoke-WebRequest -Uri $Url -OutFile $file -UseBasicParsing
    if ($Sha256) {
      $hash = (Get-FileHash -LiteralPath $file -Algorithm SHA256).Hash
      if ($hash -ne $Sha256.Trim().ToUpperInvariant()) {
        Write-Warn "Refusing to run ${Name}: SHA-256 $hash, expected $Sha256."
        return $false
      }
      Write-Info "SHA-256 $hash"
    }
    if ($Signer) {
      $signature = Get-AuthenticodeSignature -FilePath $file
      $subject = if ($signature.SignerCertificate) { $signature.SignerCertificate.Subject } else { '<unsigned>' }
      if ($signature.Status -ne 'Valid' -or $subject -notlike "*$Signer*") {
        Write-Warn "Refusing to run ${Name}: signature $($signature.Status), signer $subject."
        return $false
      }
      Write-Info "Signed by $subject"
    }
    $process = if ($file -like '*.msi') {
      Start-Process -FilePath 'msiexec.exe' -ArgumentList (@('/i', "`"$file`"") + $Arguments) -Wait -PassThru
    } else {
      Start-Process -FilePath $file -ArgumentList $Arguments -Wait -PassThru
    }
    Update-SessionEnvironment
    if ($process.ExitCode -eq 3010) { Write-Warn "$Name asks for a reboot to finish installing." }
    if ($OkCodes -notcontains $process.ExitCode) {
      Write-Warn "$Name installer failed with exit code $($process.ExitCode)."
      return $false
    }
    return $true
  } finally {
    Remove-Item -LiteralPath $file -Force -ErrorAction SilentlyContinue
  }
}

# Invoke-RestMethod writes a top-level JSON array to the pipeline as a single
# object in Windows PowerShell 5.1; enumerate it so filters see each element.
function Get-JsonArray([string]$Url) {
  Invoke-RestMethod -UseBasicParsing -Headers @{ 'User-Agent' = 'xcross-setup' } $Url | ForEach-Object { $_ }
}

# ---------------------------------------------------------------------------
# Direct vendor downloads
# ---------------------------------------------------------------------------

# Latest releases unless pinned. A pin with a SHA-256 is checked against it;
# otherwise the GitHub/python.org published digest is used, and the
# Authenticode signer is checked for vendors that sign their installers.
$SwiftPin = $env:XCROSS_SWIFT_VERSION         # e.g. 6.4.0
$SwiftPinSha = $env:XCROSS_SWIFT_SHA256
$LlvmPin = $env:XCROSS_LLVM_VERSION           # e.g. 22.1.8
$LlvmPinSha = $env:XCROSS_LLVM_SHA256
$LlvmDir = $env:XCROSS_LLVM_DIR               # install root, default Program Files\LLVM
$PythonPin = $env:XCROSS_PYTHON_VERSION       # e.g. 3.13.16
# Comma-separated subset of vs,swift,llvm,python to install (default: all).
$Only = @(($env:XCROSS_SETUP_ONLY -split ',') | ForEach-Object { $_.Trim().ToLowerInvariant() } | Where-Object { $_ })
function Test-Wanted([string]$Component) { $Only.Count -eq 0 -or $Only -contains $Component }

# Anonymous GitHub API calls share a 60/hour limit per IP, which CI runners
# exhaust quickly; send a token when one is available.
function Get-LlvmReleases([string]$Path) {
  $api = 'https://api.github.com/repos/llvm/llvm-project/releases' + $Path
  $headers = @{ 'User-Agent' = 'xcross-setup'; 'Accept' = 'application/vnd.github+json' }
  $token = if ($env:GITHUB_TOKEN) { $env:GITHUB_TOKEN } elseif ($env:GH_TOKEN) { $env:GH_TOKEN }
  if ($token) { $headers['Authorization'] = "Bearer $token" }
  return Invoke-RestMethod -UseBasicParsing -Headers $headers $api
}

function Find-LlvmInstaller($Release, [string]$Suffix) {
  # LLVM 22 ships NSIS .exe installers, LLVM 23+ ships .msi.
  $version = [regex]::Escape(($Release.tag_name -replace '^llvmorg-', ''))
  return $Release.assets | Where-Object { $_.name -match "^LLVM-$version-$Suffix\.(exe|msi)$" } | Select-Object -First 1
}

# A pinned version with a pinned SHA-256 needs no API lookup: the asset URL is
# predictable and the digest comes from the pin.
function Get-PinnedLlvmRelease([string]$Version, [string]$Suffix) {
  $major = [int]($Version -split '\.')[0]
  # LLVM 22 ships NSIS .exe installers, LLVM 23+ ships .msi.
  $ext = if ($major -ge 23) { 'msi' } else { 'exe' }
  $name = "LLVM-$Version-$Suffix.$ext"
  return [pscustomobject]@{
    tag_name = "llvmorg-$Version"
    assets = @([pscustomobject]@{
        name = $name
        browser_download_url = "https://github.com/llvm/llvm-project/releases/download/llvmorg-$Version/$name"
        digest = $null
      })
  }
}

# Visual Studio Build Tools: Microsoft's bootstrapper, Microsoft-signed.
if ((Test-Wanted 'vs') -and -not (Test-Msvc)) {
  [void](Install-SignedInstaller -Name 'Visual Studio 2022 Build Tools' `
      -Url 'https://aka.ms/vs/17/release/vs_BuildTools.exe' `
      -What 'the MSVC compiler and Windows SDK that Swift for Windows links against (several GB)' `
      -Arguments (@('--passive', '--wait', '--norestart') + $vsAdd) `
      -Signer 'O=Microsoft Corporation')
}

# Swift: swift.org release installer, Apple-signed.
$swiftVersion = Get-SwiftVersion
if ((Test-Wanted 'swift') -and (-not $swiftVersion -or $swiftVersion -lt $MinSwift)) {
  $tag = if ($SwiftPin) {
    "swift-$SwiftPin-RELEASE"
  } else {
    @(Get-JsonArray 'https://www.swift.org/api/v1/install/releases.json')[-1].tag
  }
  $platform = if ($isArm64) { 'windows10-arm64' } else { 'windows10' }
  [void](Install-SignedInstaller -Name ($tag -replace '-RELEASE$' -replace '^swift-', 'Swift ') `
      -Url "https://download.swift.org/$($tag.ToLowerInvariant())/$platform/$tag/$tag-$platform.exe" `
      -What "the Swift $MinSwift+ compiler, runtime and SwiftPM" `
      -Arguments @('/passive', '/norestart') `
      -Signer 'O=Apple Inc.' -Sha256 $SwiftPinSha)
}

# LLVM: GitHub release installer, checked against the digest GitHub records
# for the asset (or the pinned SHA-256).
$llvmBin = if ($LlvmDir) { Join-Path $LlvmDir 'bin' } else { Find-LlvmBin }
if ($llvmBin -and (Test-Path (Join-Path $llvmBin 'clang.exe'))) { Add-UserPath $llvmBin }
$clangMajor = Get-ToolMajor 'clang' 'clang version (\d+)'
$requiredLlvmBin = if ($LlvmDir) { Join-Path $LlvmDir 'bin' }
if ((Test-Wanted 'llvm') -and (-not $clangMajor -or $clangMajor -lt $MinClang -or -not (Find-IosLinker $requiredLlvmBin))) {
  $suffix = if ($isArm64) { 'woa64' } else { 'win64' }
  $release = if ($LlvmPin -and $LlvmPinSha) {
    Get-PinnedLlvmRelease $LlvmPin $suffix
  } elseif ($LlvmPin) {
    Get-LlvmReleases "/tags/llvmorg-$LlvmPin"
  } else {
    Get-LlvmReleases '/latest'
  }
  $asset = Find-LlvmInstaller $release $suffix
  # Windows installers are published independently. For example, 23.1.8
  # shipped woa64 before win64. Never substitute a version or digest pin.
  if (-not $asset -and -not $LlvmPin -and -not $LlvmPinSha) {
    foreach ($candidate in (Get-LlvmReleases '?per_page=10')) {
      if ($candidate.draft -or $candidate.prerelease -or $candidate.tag_name -notmatch '^llvmorg-(\d+)\.\d+\.\d+$') { continue }
      if ([int]$Matches[1] -lt $MinClang) { continue }
      $installer = Find-LlvmInstaller $candidate $suffix
      if ($installer.digest -notmatch '^sha256:[0-9a-f]{64}$') { continue }
      Write-Info "No $suffix installer in $($release.tag_name); using $($candidate.tag_name)."
      $release = $candidate
      $asset = $installer
      break
    }
  }
  if (-not $asset) {
    Write-Warn "No Windows $suffix installer in LLVM release $($release.tag_name)."
  } else {
    $sha = if ($LlvmPinSha) { $LlvmPinSha } elseif ($asset.digest -like 'sha256:*') { $asset.digest.Substring(7) }
    $arguments = if ($asset.name -like '*.msi') {
      @('/passive', '/norestart') + $(if ($LlvmDir) { @("INSTALL_ROOT=`"$LlvmDir`"") } else { @() })
    } else {
      @('/S') + $(if ($LlvmDir) { @("/D=$LlvmDir") } else { @() })
    }
    if (Install-SignedInstaller -Name "LLVM $($release.tag_name -replace '^llvmorg-')" `
        -Url $asset.browser_download_url `
        -What "clang/clang++ $MinClang+, llvm-ar and ld64.lld for compiling and linking iOS binaries" `
        -Arguments $arguments -Sha256 $sha) {
      $llvmBin = if ($LlvmDir) { Join-Path $LlvmDir 'bin' } else { Find-LlvmBin }
      if ($llvmBin) { Add-UserPath $llvmBin }
    }
  }
}

# Python: python.org installer, checked against python.org's published
# SHA-256 and signed by the Python Software Foundation.
$python = Find-Python
if ((Test-Wanted 'python') -and -not $python) {
  # Invoke-RestMethod emits a JSON array as one object; Get-JsonArray unrolls it.
  $releases = @(Get-JsonArray 'https://www.python.org/api/v2/downloads/release/?is_published=true&pre_release=false')
  $wanted = if ($PythonPin) { "Python $PythonPin" } else { $null }
  $release = $releases |
    Where-Object { if ($wanted) { $_.name -eq $wanted } else { $_.name -like 'Python 3.13.*' } } |
    Sort-Object release_date | Select-Object -Last 1
  $id = ($release.resource_uri -split '/' | Where-Object { $_ })[-1]
  $label = if ($isArm64) { 'Windows installer (ARM64)' } else { 'Windows installer (64-bit)' }
  $file = @(Get-JsonArray "https://www.python.org/api/v2/downloads/release_file/?release=$id") |
    Where-Object { $_.release -eq $release.resource_uri -and $_.name -eq $label } | Select-Object -First 1
  if (-not $file) {
    Write-Warn "No $label for $($release.name)."
  } elseif (Install-SignedInstaller -Name $release.name -Url $file.url `
      -What 'the Python runtime that hosts pymobiledevice3' `
      -Arguments @('/passive', 'InstallAllUsers=0', 'PrependPath=1', 'Include_launcher=1') `
      -Sha256 $file.sha256_sum -Signer 'O=Python Software Foundation') {
    $python = Find-Python
  }
}

$Hint = @{
  Swift  = 'https://www.swift.org/install/windows/'
  Llvm   = 'https://github.com/llvm/llvm-project/releases'
  Python = 'https://www.python.org/downloads/windows/'
}

# ---------------------------------------------------------------------------
# pymobiledevice3 and summary
# ---------------------------------------------------------------------------

if ($python -and $Only.Count -eq 0) {
  Write-Info 'Installing pymobiledevice3 with pip (user site-packages)'
  $pipCode = Invoke-Native $python.Path ($python.Args + @('-m', 'pip', 'install', '--user', '--upgrade', '--prefer-binary', 'pymobiledevice3'))
  $ErrorActionPreference = 'Stop'
  if ($pipCode -ne 0) { Write-Warn 'pip could not install pymobiledevice3.' }
  # pip --user puts console scripts in a per-version Scripts directory.
  $scripts = Invoke-Probe $python.Path ($python.Args + @('-c', "import sysconfig; print(sysconfig.get_path('scripts', 'nt_user'))"))
  $scriptsDir = ($scripts.Output -split "`r?`n" | Where-Object { $_.Trim() } | Select-Object -Last 1)
  if ($scripts.Code -eq 0 -and $scriptsDir) { Add-UserPath $scriptsDir.Trim() }
}

# Tell xcross where the tools landed so it can record them in its config,
# even when PATH changes only reach new terminals.
$iosLinker = Find-IosLinker $requiredLlvmBin
if ($env:XCROSS_SETUP_RESULT) {
  $resultLines = @()
  if ($iosLinker) { $resultLines += "llvm=$(Split-Path -Parent $iosLinker)" }
  $resultSwift = Get-Command swift -ErrorAction SilentlyContinue
  if ($resultSwift) { $resultLines += "swift=$(Split-Path -Parent $resultSwift.Source)" }
  if ($resultLines) {
    [IO.File]::AppendAllText($env:XCROSS_SETUP_RESULT, (($resultLines -join "`n") + "`n"), (New-Object Text.UTF8Encoding $false))
  }
}

# Partial runs (XCROSS_SETUP_ONLY) stop here: the summary below checks the
# whole host, including parts this run was told to skip.
if ($Only.Count -gt 0) {
  if ((Test-Wanted 'llvm') -and -not $iosLinker) {
    Write-Warn "No ld64.lld $MinLld+ that can link for iOS in the requested LLVM setup."
    exit 1
  }
  Write-Info "Installed requested components: $($Only -join ', ')"
  exit 0
}

$problems = @()
$swiftVersion = Get-SwiftVersion
if (-not $swiftVersion) {
  $problems += 'swift is not on PATH (open a new terminal after installing, or see https://www.swift.org/install/windows/)'
} elseif ($swiftVersion -lt $MinSwift) {
  $problems += "Swift $swiftVersion is older than $MinSwift ($($Hint.Swift))"
}
$clangMajor = Get-ToolMajor 'clang' 'clang version (\d+)'
if (-not $clangMajor -or $clangMajor -lt $MinClang) {
  $problems += "clang on PATH is $(if ($clangMajor) { $clangMajor } else { 'missing' }); Clang $MinClang+ is required ($($Hint.Llvm))"
}
if (-not $iosLinker) {
  $problems += "No ld64.lld $MinLld+ that can link for iOS ($($Hint.Llvm), then add LLVM's bin directory to PATH)"
}
if (-not (Get-Command llvm-ar -ErrorAction SilentlyContinue)) {
  $problems += 'llvm-ar is not on PATH'
}
if (-not $python) {
  $problems += "Python 3 was not found ($($Hint.Python))"
} elseif ((Invoke-Probe $python.Path ($python.Args + @('-c', 'import pymobiledevice3'))).Code -ne 0) {
  $problems += 'pymobiledevice3 is not importable'
}
if (-not (Get-Command flutter -ErrorAction SilentlyContinue)) {
  Write-Warn 'Flutter is not on PATH; install it from https://docs.flutter.dev/get-started/install/windows for `xcross flutter`.'
}

if ($problems.Count -gt 0) {
  Write-Host ''
  Write-Host 'Setup finished with problems:' -ForegroundColor Yellow
  $problems | ForEach-Object { Write-Host "  - $_" }
  exit 1
}
Write-Info 'xcross requirements installed. Open a new terminal so PATH changes take effect.'
exit 0
