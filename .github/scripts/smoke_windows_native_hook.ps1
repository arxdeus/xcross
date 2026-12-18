# SPDX-License-Identifier: AGPL-3.0-only
# Run in its own pwsh process so PATH and LOCALAPPDATA never escape the step.
$ErrorActionPreference = 'Stop'
$version = '3.50.3'
$revision = '493b58a7f990b9f69491a0116208c713946ece77'
$abi = switch ($env:RUNNER_ARCH) {
    'X64' { 'windows_x64' }
    'ARM64' { 'windows_arm64' }
    default { throw "Unsupported Windows runner: $env:RUNNER_ARCH" }
}
$root = Join-Path $env:RUNNER_TEMP (New-Guid).ToString('N').Substring(0, 10)
if ($root -match '\s') { throw 'Regression Flutter SDK needs a space-free RUNNER_TEMP' }
New-Item -ItemType Directory -Path $root | Out-Null
$xcross = Join-Path $env:RUNNER_TEMP 'xcross-bundle\bin\xcross.exe'
$app = Join-Path $root 'probe'
Copy-Item -Recurse -LiteralPath "$PSScriptRoot\..\fixtures\flutter_native_hook" -Destination $app
foreach ($dir in 'build', '.dart_tool') {
    if (Test-Path -LiteralPath (Join-Path $app $dir)) { throw "Unexpected fixture state: $dir" }
}
Set-Location -LiteralPath $app
$maxAttempts = 3
for ($attempt = 1; $attempt -le $maxAttempts; $attempt++) {
    $env:FLUTTER_ROOT = Join-Path $root "flutter$attempt"
    git clone --config core.autocrlf=false --config core.eol=lf --depth 1 `
        --branch $version https://github.com/flutter/flutter.git $env:FLUTTER_ROOT
    if ($LASTEXITCODE -eq 0) { break }
    if ($attempt -lt $maxAttempts) {
        Write-Warning "Regression SDK clone attempt $attempt failed, retrying in 5 seconds"
        Start-Sleep -Seconds 5
    }
}
if ($LASTEXITCODE -ne 0) { throw "Regression SDK clone failed after $maxAttempts attempts" }
$env:PATH = "$env:FLUTTER_ROOT\bin;$env:PATH"
$flutter = Join-Path $env:FLUTTER_ROOT 'bin\flutter.bat'
# First launch bootstraps flutter_tools and can print pub output before JSON.
& $flutter --version
if ($LASTEXITCODE -ne 0) { throw 'Flutter bootstrap failed' }
$machine = & $flutter --version --machine
if ($LASTEXITCODE -ne 0) { throw 'Flutter fingerprint failed' }
$machine | Write-Host
$info = $machine | ConvertFrom-Json
if ($info.frameworkVersion -ne $version -or $info.frameworkRevision -ne $revision) {
    throw 'Unexpected Flutter version or revision'
}
& $flutter pub get --enforce-lockfile
if ($LASTEXITCODE -ne 0) { throw 'Native hook lockfile rejected' }
& $flutter precache --ios
if ($LASTEXITCODE -ne 0) { throw 'iOS precache failed' }

# Preserve APPDATA (Darwin SDK) and use a fresh workspace for this build only.
$env:LOCALAPPDATA = Join-Path $root 'Example User\AppData\Local'
New-Item -ItemType Directory -Path $env:LOCALAPPDATA | Out-Null
& $xcross --verbose flutter build --debug --no-pub
if ($LASTEXITCODE -ne 0) { throw 'Windows native hook build failed' }
python "$PSScriptRoot\windows_native_hook.py" $app $env:LOCALAPPDATA $abi
if ($LASTEXITCODE -ne 0) { throw 'Windows native hook verification failed' }
