#Requires -Version 5.1
<#
.SYNOPSIS
    Packages Mars for Windows (self-contained x64/arm64 portable & installer archive + SHA256SUMS).
#>
[CmdletBinding()]
param(
    [ValidateSet("x64", "arm64")]
    [string]$Arch = "x64",
    [string]$SignCertPath = "",
    [string]$SignCertPassword = ""
)

$ErrorActionPreference = "Stop"
$RepoRoot = Resolve-Path (Join-Path $PSScriptRoot "..")
Push-Location $RepoRoot

try {
    $Version = (Select-String -Path "Cargo.toml" -Pattern '^version\s*=\s*"([^"]+)"' | Select-Object -First 1).Matches[0].Groups[1].Value
    $OutDir = Join-Path $RepoRoot "target\windows-dist\Mars-$Version-win-$Arch"
    if (Test-Path $OutDir) { Remove-Item -Recurse -Force $OutDir }
    New-Item -ItemType Directory -Force -Path $OutDir | Out-Null

    & "$PSScriptRoot\windows.ps1" -Configuration Release -Arch $Arch

    $RustTarget = if ($Arch -eq "arm64") { "aarch64-pc-windows-msvc" } else { "x86_64-pc-windows-msvc" }
    Copy-Item -Force "target\$RustTarget\release\mars-core.exe" (Join-Path $OutDir "mars-core.exe")

    $WinPublishDir = Join-Path $RepoRoot "windows\Mars.App\bin\$Arch\Release\net8.0-windows10.0.19041.0\win-$Arch"
    if (Test-Path $WinPublishDir) {
        Copy-Item -Recurse -Force "$WinPublishDir\*" $OutDir
    }

    if ($SignCertPath -and (Test-Path $SignCertPath)) {
        Write-Host "==> Authenticode-signing executables..." -ForegroundColor Cyan
        Get-ChildItem -Path $OutDir -Filter "*.exe" | ForEach-Object {
            & signtool sign /fd SHA256 /tr http://timestamp.digicert.com /td SHA256 /f $SignCertPath /p $SignCertPassword $_.FullName
            if ($LASTEXITCODE -ne 0) { throw "signtool failed for $($_.Name)" }
        }
    }

    $ZipPath = Join-Path $RepoRoot "target\windows-dist\Mars-$Version-win-$Arch.zip"
    if (Test-Path $ZipPath) { Remove-Item -Force $ZipPath }
    Compress-Archive -Path "$OutDir\*" -DestinationPath $ZipPath -CompressionLevel Optimal

    $Hash = (Get-FileHash -Path $ZipPath -Algorithm SHA256).Hash.ToLowerInvariant()
    $SumLine = "$Hash  Mars-$Version-win-$Arch.zip"
    Set-Content -Path (Join-Path $RepoRoot "target\windows-dist\SHA256SUMS-win-$Arch.txt") -Value $SumLine -Encoding ASCII
    Write-Host "==> Packaged: $ZipPath ($Hash)" -ForegroundColor Green
}
finally {
    Pop-Location
}
