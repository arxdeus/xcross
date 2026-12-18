# Copyright (c) 2026 Artemis Kushner <hello@arxdeus.dev>
# xcross: https://github.com/arxdeus/xcross
# SPDX-License-Identifier: AGPL-3.0-only

# Exercise the LLVM install branch without running any vendor installers.
$ErrorActionPreference = 'Stop'
$MinClang = 20
$errors = $null
$scriptPath = Join-Path (Split-Path -Parent $PSScriptRoot) 'direct.ps1'
$ast = [System.Management.Automation.Language.Parser]::ParseFile($scriptPath, [ref]$null, [ref]$errors)
if ($errors) { throw "$errors" }
foreach ($statement in $ast.EndBlock.Statements) {
  if ($statement -is [System.Management.Automation.Language.FunctionDefinitionAst]) {
    . ([scriptblock]::Create($statement.Extent.Text))
  } elseif ($statement.Extent.Text.StartsWith("if ((Test-Wanted 'llvm')")) {
    $install = [scriptblock]::Create($statement.Extent.Text)
  }
}

function New-Release($Version, $Arch, $Hash, $Prerelease = $false) {
  $name = "LLVM-$Version-$Arch.msi"
  [pscustomobject]@{
    tag_name = "llvmorg-$Version"; prerelease = $Prerelease; draft = $false
    assets = @([pscustomobject]@{ name = $name; digest = "sha256:$Hash"; browser_download_url = "https://example.invalid/$name" })
  }
}

$latest = New-Release '23.1.8' 'woa64' ('a' * 64)
$previous = New-Release '23.1.7' 'win64' ('b' * 64)
$draft = New-Release '23.1.9' 'win64' ('f' * 64)
$draft.draft = $true
$recent = @(
  $latest
  $draft
  New-Release '24.0.0' 'win64' ('c' * 64) $true
  New-Release '23.1.7' 'win64' ''
  New-Release '19.1.0' 'win64' ('f' * 64)
  $previous
)
function Invoke-RestMethod([string]$Uri, [switch]$UseBasicParsing, $Headers) {
  switch ($Uri.Split('/')[-1]) {
    'latest' { return $latest }
    'llvmorg-23.1.8' { return $latest }
    'releases?per_page=10' { return ,$recent }
    default { throw "Unexpected API request: $Uri" }
  }
}
function Test-Wanted { return $true }
function Install-SignedInstaller($Name, $Url, $What, $Arguments, $Sha256) {
  $script:selected = "$([IO.Path]::GetFileName($Url)) $Sha256"
  return $false
}
function Assert-Installer($isArm64, $LlvmPin, $LlvmPinSha, $Expected) {
  $script:selected = 'none'
  & $install
  if ($script:selected -cne $Expected) { throw "Expected '$Expected', got '$script:selected'" }
}

Assert-Installer $false '' '' "LLVM-23.1.7-win64.msi $('b' * 64)"
Assert-Installer $true '' '' "LLVM-23.1.8-woa64.msi $('a' * 64)"
Assert-Installer $false '23.1.8' '' 'none'
Assert-Installer $false '' ('d' * 64) 'none'
Assert-Installer $false '22.1.8' ('e' * 64) "LLVM-22.1.8-win64.exe $('e' * 64)"
$recent = @($latest)
Assert-Installer $false '' '' 'none'
Write-Host 'Windows LLVM installer regression tests passed.'
