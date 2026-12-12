# Copyright (c) 2026 Artemis Kushner <hello@arxdeus.dev>
# xcross: https://github.com/arxdeus/xcross
# SPDX-License-Identifier: AGPL-3.0-only

# Run with Windows PowerShell or pwsh. No installer is run.
$ErrorActionPreference = 'Stop'
$MinLld = 19
$MinClang = 20
$clangMajor = 21
$root = Join-Path ([IO.Path]::GetTempPath()) ("xcross-linker-test-" + [guid]::NewGuid())

function Assert-Equal($Actual, $Expected, [string]$Label) {
  if ($Actual -cne $Expected) { throw "${Label}: expected '$Expected', got '$Actual'" }
}

function Get-Command($Name, $CommandType, [switch]$All, $ErrorAction) {
  if ($Name -eq 'ld64.lld') {
    if (-not $All -or $CommandType -ne 'Application') { throw 'Expected all native linkers' }
    foreach ($path in $pathLinkers) { [pscustomobject]@{ Source = $path } }
  }
}

function Test-Wanted($Name) { return $Name -eq 'llvm' }

function Invoke-Probe([string]$Path, [string[]]$Arguments) {
  if ($Arguments[0] -eq '--version') {
    $version = if ($Path -eq $old) { 'LLD 18.1.3' } else { 'LLD 23.1.0' }
    return @{ Code = 0; Output = $version }
  }
  Assert-Equal ($Arguments[0..7] -join ' ') '-arch arm64 -platform_version ios 13.0 13.0 -dylib -o' 'iOS probe arguments'
  $object = $Arguments[9]
  $scratchPaths.Add((Split-Path -Parent $object))
  Assert-Equal ([BitConverter]::ToString([IO.File]::ReadAllBytes($object))) `
    'CF-FA-ED-FE-0C-00-00-01-00-00-00-00-01-00-00-00-01-00-00-00-18-00-00-00-00-00-00-00-00-00-00-00-32-00-00-00-18-00-00-00-02-00-00-00-00-00-0D-00-00-00-0D-00-00-00-00-00' 'iOS probe object'
  if ($Path -eq $swift) {
    return @{ Code = 1; Output = 'This version of lld does not support linking for platform iOS' }
  }
  if ($Path -ne $noOutput) { [IO.File]::WriteAllText($Arguments[8], 'mock dylib') }
  return @{ Code = 0; Output = '' }
}

try {
  $programFiles = Join-Path $root 'Program Files'
  $localAppData = Join-Path $root 'Local AppData'
  $env:ProgramW6432 = $programFiles
  $env:ProgramFiles = $programFiles
  ${env:ProgramFiles(x86)} = $programFiles
  $env:LOCALAPPDATA = $localAppData
  $stock = Join-Path $localAppData 'Programs\LLVM\bin\ld64.lld.exe'
  $swift = Join-Path $root 'Swift/bin/ld64.lld.exe'
  $old = Join-Path $root 'Old LLVM/bin/ld64.lld.exe'
  $noOutput = Join-Path $root 'No output/bin/ld64.lld.exe'
  $working = Join-Path $root 'Working LLVM/bin/ld64.lld.exe'
  foreach ($path in @($swift, $old, $noOutput, $working, $stock)) {
    New-Item -ItemType Directory -Force -Path (Split-Path -Parent $path) | Out-Null
    [IO.File]::WriteAllText($path, '')
  }
  $scratchPaths = [Collections.Generic.List[string]]::new()
  $setupDir = Split-Path -Parent $PSScriptRoot
  $env:XCROSS_SETUP_RESULT = Join-Path $root 'setup result'
  $Hint = @{ Llvm = 'install LLVM' }
  foreach ($backend in 'direct', 'winget', 'choco', 'scoop') {
    $errors = $null
    $ast = [System.Management.Automation.Language.Parser]::ParseFile(
      (Join-Path $setupDir "$backend.ps1"), [ref]$null, [ref]$errors)
    if ($errors) { throw "${backend}: $errors" }
    $probe = $ast.Find({ param($node) $node -is [System.Management.Automation.Language.FunctionDefinitionAst] -and $node.Name -eq 'Find-IosLinker' }, $false)
    $gate = $ast.Find({
      param($node)
      $node -is [System.Management.Automation.Language.IfStatementAst] -and
        $node.Clauses[0].Item1.Extent.Text -match '\$clangMajor'
    }, $false).Clauses[0].Item1
    $result = $ast.Find({
      param($node)
      $node -is [System.Management.Automation.Language.IfStatementAst] -and
        $node.Clauses[0].Item1.Extent.Text -eq '$env:XCROSS_SETUP_RESULT'
    }, $false)
    $summary = $ast.Find({
      param($node)
      $node -is [System.Management.Automation.Language.IfStatementAst] -and
        $node.Clauses[0].Item1.Extent.Text -eq '-not $iosLinker'
    }, $false)
    . ([scriptblock]::Create($probe.Extent.Text))
    $needsInstall = [scriptblock]::Create($gate.Extent.Text)
    $writeResult = [scriptblock]::Create($result.Extent.Text)
    $checkSummary = [scriptblock]::Create($summary.Extent.Text)
    $requiredLlvmBin = $null

    $pathLinkers = @($swift)
    Assert-Equal (Find-IosLinker) $stock "$backend finds stock LLVM off PATH"
    Assert-Equal (& $needsInstall) $false "$backend skips installation with stock LLVM"
    Move-Item -LiteralPath $stock -Destination "$stock.disabled"
    Assert-Equal (& $needsInstall) $true "$backend installs with only Swift's linker"
    $iosLinker = Find-IosLinker
    $problems = @()
    . $checkSummary
    Assert-Equal $problems.Count 1 "$backend reports missing iOS capability"
    [IO.File]::WriteAllText($env:XCROSS_SETUP_RESULT, '')
    . $writeResult
    Assert-Equal ([IO.File]::ReadAllText($env:XCROSS_SETUP_RESULT)) '' "$backend does not persist Swift's linker as LLVM"
    $pathLinkers = @($swift, $old, $noOutput, $working)
    $iosLinker = Find-IosLinker
    Assert-Equal $iosLinker $working "$backend skips unsupported, old and no-output candidates"
    $problems = @()
    . $checkSummary
    Assert-Equal $problems.Count 0 "$backend reports a working iOS linker"
    . $writeResult
    Assert-Equal ([IO.File]::ReadAllText($env:XCROSS_SETUP_RESULT).Trim()) "llvm=$(Split-Path -Parent $working)" "$backend persists the working linker's directory"
    Assert-Equal (& $needsInstall) $false "$backend skips installation with working PATH fallback"
    if ($backend -eq 'direct') {
      $requiredLlvmBin = Join-Path $root 'Missing LLVM/bin'
      Assert-Equal (& $needsInstall) $true 'direct installs with a missing explicit root even when PATH has a working linker'
      $requiredLlvmBin = Split-Path -Parent $swift
      Assert-Equal (& $needsInstall) $true 'direct requires a working linker at the explicit root'
      $requiredLlvmBin = Split-Path -Parent $working
      Assert-Equal (& $needsInstall) $false 'direct reuses a working explicit root'
    }
    Move-Item -LiteralPath "$stock.disabled" -Destination $stock
  }
  foreach ($path in $scratchPaths) {
    Assert-Equal (Test-Path -LiteralPath $path) $false 'scratch directory removed'
  }
  Write-Host 'Windows setup linker regression tests passed (all four backends).'
} finally {
  Remove-Item -LiteralPath $root -Recurse -Force -ErrorAction SilentlyContinue
}
