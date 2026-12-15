[CmdletBinding()]
param(
    [switch]$IncludeAndroid,
    [switch]$SkipWindows,
    [switch]$NoPub,
    [string]$StagingRoot = (Join-Path ([Environment]::GetFolderPath('Desktop')) 'AniTube-Test'),
    [string]$EnvFile = '.env'
)

$ErrorActionPreference = 'Stop'

$repoRoot = Split-Path -Parent $PSScriptRoot
Push-Location $repoRoot
try {
    $envPath = if ([System.IO.Path]::IsPathRooted($EnvFile)) {
        $EnvFile
    } else {
        Join-Path $repoRoot $EnvFile
    }
    if (-not (Test-Path -LiteralPath $envPath)) {
        throw "Environment file not found: $envPath"
    }

    if (-not (Test-Path -LiteralPath $StagingRoot)) {
        New-Item -ItemType Directory -Path $StagingRoot -Force | Out-Null
    }

    $pubFlag = if ($NoPub) { '--no-pub' } else { $null }

    if (-not $SkipWindows) {
        Write-Host '==> Building Windows release...' -ForegroundColor Cyan
        $winArgs = @('build', 'windows', '--release', "--dart-define-from-file=$envPath")
        if ($pubFlag) { $winArgs += $pubFlag }
        & flutter @winArgs
        if ($LASTEXITCODE -ne 0) {
            throw "flutter build windows failed with exit code $LASTEXITCODE"
        }

        $releaseCandidates = @(
            (Join-Path $repoRoot 'build\windows\x64\runner\Release'),
            (Join-Path $repoRoot 'build\windows\runner\Release')
        )
        $releaseDir = $releaseCandidates | Where-Object { Test-Path -LiteralPath $_ } | Select-Object -First 1
        if (-not $releaseDir) {
            throw "Windows Release output directory not found under build\windows."
        }

        $windowsDest = Join-Path $StagingRoot 'Windows'
        if (Test-Path -LiteralPath $windowsDest) {
            Remove-Item -LiteralPath $windowsDest -Recurse -Force
        }
        New-Item -ItemType Directory -Path $windowsDest -Force | Out-Null

        Write-Host "==> Copying Windows release to $windowsDest..." -ForegroundColor Cyan
        Copy-Item -Path (Join-Path $releaseDir '*') -Destination $windowsDest -Recurse -Force

        $exePath = Join-Path $windowsDest 'anitube.exe'
        if (-not (Test-Path -LiteralPath $exePath)) {
            throw "Expected executable not found after staging: $exePath"
        }
        Write-Host "Windows test build staged: $exePath" -ForegroundColor Green
    }

    if ($IncludeAndroid) {
        Write-Host '==> Building Android arm64 release APK...' -ForegroundColor Cyan
        $apkArgs = @('build', 'apk', '--release', '--split-per-abi', "--dart-define-from-file=$envPath")
        if ($pubFlag) { $apkArgs += $pubFlag }
        & flutter @apkArgs
        if ($LASTEXITCODE -ne 0) {
            throw "flutter build apk failed with exit code $LASTEXITCODE"
        }

        $apkSource = Join-Path $repoRoot 'build\app\outputs\flutter-apk\app-arm64-v8a-release.apk'
        if (-not (Test-Path -LiteralPath $apkSource)) {
            throw "Expected arm64 APK not found: $apkSource"
        }

        $apkDest = Join-Path $StagingRoot 'AniTube-test-android-arm64.apk'
        Copy-Item -LiteralPath $apkSource -Destination $apkDest -Force
        Write-Host "Android arm64 APK staged: $apkDest" -ForegroundColor Green
    }
} finally {
    Pop-Location
}
