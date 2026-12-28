# Copyright (c) 2026 Artemis Kushner <hello@arxdeus.dev>
# xcross: https://github.com/arxdeus/xcross
# SPDX-License-Identifier: AGPL-3.0-only

<#
.SYNOPSIS
  Checks the archives SignPath returned against the ones that were submitted.

.DESCRIPTION
  xcross.exe and xcrun.exe must carry an Authenticode signature, every other
  file must be unchanged and no file may appear or disappear. With
  -RequireTrusted the signature must also chain to a trusted root, which the
  certificate of a SignPath test policy does not.
#>
param(
  [Parameter(Mandatory)] [string] $Unsigned,
  [Parameter(Mandatory)] [string] $Signed,
  [switch] $RequireTrusted
)

$ErrorActionPreference = 'Stop'
$executables = @('bin/xcross.exe', 'bin/xcrun.exe')
$work = Join-Path ([IO.Path]::GetTempPath()) "xcross-signing-$([Guid]::NewGuid())"

function Get-Files([string] $Root) {
  $files = @{}
  Get-ChildItem $Root -File -Recurse | ForEach-Object {
    $name = [IO.Path]::GetRelativePath($Root, $_.FullName).Replace('\', '/')
    $files[$name] = $_.FullName
  }
  $files
}

try {
  foreach ($asset in 'xcross-windows-x64', 'xcross-windows-arm64') {
    $before = Join-Path $work "$asset/unsigned"
    $after = Join-Path $work "$asset/signed"
    Expand-Archive (Join-Path $Unsigned "$asset.zip") $before
    Expand-Archive (Join-Path $Signed "$asset.zip") $after
    $old = Get-Files $before
    $new = Get-Files $after
    $difference = Compare-Object @($old.Keys) @($new.Keys)
    if ($difference) {
      throw "${asset}: signing changed the file list: $($difference.InputObject)"
    }
    foreach ($name in $new.Keys | Sort-Object) {
      if ($name -notin $executables) {
        if ((Get-FileHash $old[$name]).Hash -ne (Get-FileHash $new[$name]).Hash) {
          throw "${asset}: signing changed $name"
        }
        continue
      }
      $signature = Get-AuthenticodeSignature $new[$name]
      if (-not $signature.SignerCertificate) {
        throw "${asset}: $name is not signed"
      }
      if ($signature.Status -eq 'HashMismatch') {
        throw "${asset}: $name does not match its signature"
      }
      if ($RequireTrusted -and $signature.Status -ne 'Valid') {
        throw "${asset}: $name signature is $($signature.Status)"
      }
      Write-Host "${asset}: $name $($signature.Status), $($signature.SignerCertificate.Subject)"
    }
  }

  # The runner is x64. A signed executable must still find its AOT snapshot.
  foreach ($name in $executables) {
    if (-not (Test-Path (Join-Path $work "xcross-windows-x64/signed/$name"))) {
      throw "xcross-windows-x64: $name is missing"
    }
  }
  & (Join-Path $work 'xcross-windows-x64/signed/bin/xcross.exe') --help | Out-Null
  if ($LASTEXITCODE -ne 0) { throw 'signed xcross.exe --help failed' }
} finally {
  Remove-Item -Recurse -Force $work -ErrorAction SilentlyContinue
}
